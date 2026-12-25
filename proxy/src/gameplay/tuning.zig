//! Phase 1 + Phase B Runtime Numerical Tuning Engine for `bf1_no_drm.exe` (build 5161504).
//!
//! Features:
//! - Per-weapon (variant or family) and global tuning hot-reloaded from `<game_dir>/bf1bot_tuning.cfg`
//! - Human vs Bot isolated Damage (`a5Hit`) & Explosion radius/damage/impulse (`ServerExplosionEntity::detonate`)
//! - Arbitrary Frostbite `fb::TypeInfo` field overrides with automatic original-value backup & instant lossless restore
//! - Dual-mode / dual-magazine `WeaponModifierData[]` traversal, `SecondaryProjectileData`, `CustomWeaponType`, and `CloneWeapon` slot discovery
//! - Throttled atomic live weapon introspection export (`<game_dir>/bf1bot_weapons_live.json`)
//! - Dual-side sync for `UseDedicatedServer=0` (Solo) and `UseDedicatedServer=1` (local dual-launch via `bf1bot_panel.shm`)
//! - Lock-free double-buffered RCU pointer hash + atomic bypass mask in hot combat hooks

const std = @import("std");
const protocol = @import("protocol");
const shm = @import("shm");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const ini = @import("../ini.zig");
const state = @import("state.zig");
const elites = @import("elites.zig");
const priority = @import("priority.zig");
const server = @import("server.zig");
const sight = @import("sight.zig");
const reflect = @import("tuning_reflect.zig");
const shadow = @import("tuning_shadow.zig");
const Addr = mem.Addr;

pub const MAX_REG: usize = 512;
pub const MAX_ALT_MODS: usize = 16;
const RULEMAP_CAP: usize = 2048;
const RULEMAP_MASK: usize = RULEMAP_CAP - 1;

pub const ActiveBit = struct {
    pub const DAMAGE: u32 = 1 << 0;
    pub const EXPLOSION: u32 = 1 << 1;
    pub const EBX: u32 = 1 << 2;
    pub const FIELDS: u32 = 1 << 3;
};

fn FixedStr(comptime cap: usize) type {
    return struct {
        buf: [cap]u8 = @splat(0),
        len: u16 = 0,

        pub fn set(self: *@This(), src: []const u8) void {
            const n = @min(src.len, cap - 1);
            @memcpy(self.buf[0..n], src[0..n]);
            self.buf[n] = 0;
            self.len = @intCast(n);
        }

        pub fn slice(self: *const @This()) []const u8 {
            return self.buf[0..self.len];
        }

        pub fn isEmpty(self: *const @This()) bool {
            return self.len == 0;
        }
    };
}

pub const WeaponRule = struct {
    target: FixedStr(64) = .{},
    apply_to: protocol.TuningApplyTo = .both,
    combat: protocol.CombatMults = std.mem.zeroes(protocol.CombatMults),
    ebx: protocol.EbxMults = std.mem.zeroes(protocol.EbxMults),
    bot_ebx: protocol.ShadowEbxMults = .{},
};

pub const FieldRule = struct {
    target: FixedStr(64) = .{},
    root_obj: protocol.TuningRoot = .weapon_firing_data,
    op: protocol.TuningFieldOp = .set,
    path: FixedStr(128) = .{},
    value: f64 = 0.0,
};

pub const TuningConfig = struct {
    enabled: bool = false,
    global_weapon_apply_to: protocol.TuningApplyTo = .both,
    global_combat: protocol.CombatMults = .{},
    global_ebx: protocol.EbxMults = .{},
    global_bot_ebx: protocol.ShadowEbxMults = .{},
    weapons: [protocol.TUNING_MAX_WEAPONS]WeaponRule = @splat(.{}),
    weapon_count: usize = 0,
    fields: [protocol.TUNING_MAX_FIELDS]FieldRule = @splat(.{}),
    field_count: usize = 0,

    pub fn activeMask(self: *const TuningConfig) u32 {
        if (!self.enabled) return 0;
        var mask: u32 = 0;
        if (self.global_combat.hasDamage()) mask |= ActiveBit.DAMAGE;
        if (self.global_combat.hasExplosion()) mask |= ActiveBit.EXPLOSION;
        if (self.global_ebx.anyActive() or self.global_bot_ebx.anyActive()) mask |= ActiveBit.EBX;
        for (self.weapons[0..self.weapon_count]) |*r| {
            if (r.combat.hasDamage()) mask |= ActiveBit.DAMAGE;
            if (r.combat.hasExplosion()) mask |= ActiveBit.EXPLOSION;
            if (r.ebx.anyActive() or r.bot_ebx.anyActive()) mask |= ActiveBit.EBX;
        }
        if (self.field_count > 0) mask |= ActiveBit.FIELDS;
        return mask;
    }
};

pub const WeaponReg = struct {
    path: FixedStr(192) = .{},
    leaf: FixedStr(64) = .{},
    family: FixedStr(64) = .{},
    custom_type: FixedStr(48) = .{},
    proj_type: FixedStr(48) = .{},
    alt_proj_type: FixedStr(48) = .{},
    unlock_asset: Addr = 0,
    sw_data: Addr = 0,
    wfd: Addr = 0,
    ffd: Addr = 0,
    sway: Addr = 0,
    proj: Addr = 0,
    expl: Addr = 0,
    custom_weapon: Addr = 0,
    secondary_proj: Addr = 0,
    secondary_expl: Addr = 0,
    alt_wfd: Addr = 0,
    alt_ffd: Addr = 0,
    alt_sway: Addr = 0,
    alt_proj: Addr = 0,
    alt_expl: Addr = 0,
    alt_mods: [MAX_ALT_MODS]Addr = @splat(0),
    alt_mod_count: u8 = 0,
    modifier_groups: u8 = 0,
    is_clone_slot: bool = false,
    sub_scanned: bool = false,

    pub fn rootObj(self: *const WeaponReg, root: protocol.TuningRoot) Addr {
        return switch (root) {
            .weapon_firing_data => self.wfd,
            .firing_function_data => self.ffd,
            .gun_sway_data => self.sway,
            .bullet_entity_data => self.proj,
            .explosion_entity_data => self.expl,
            .soldier_weapon_data => self.sw_data,
            .custom_weapon_data => self.custom_weapon,
            .secondary_projectile_data => self.secondary_proj,
            .alt_firing_function_data => self.alt_ffd,
            .alt_projectile_data => if (self.alt_proj != 0) self.alt_proj else self.secondary_proj,
            .weapon_modifier => 0,
        };
    }

    pub fn addAltMod(self: *WeaponReg, ptr: Addr) void {
        if (ptr == 0 or self.alt_mod_count >= MAX_ALT_MODS) return;
        for (self.alt_mods[0..self.alt_mod_count]) |existing| {
            if (existing == ptr) return;
        }
        self.alt_mods[self.alt_mod_count] = ptr;
        self.alt_mod_count += 1;
    }
};

const RuleMapSlot = struct {
    key: Addr = 0,
    combat: protocol.CombatMults = std.mem.zeroes(protocol.CombatMults),
};

const RuleMap = struct {
    fallback: protocol.CombatMults = std.mem.zeroes(protocol.CombatMults),
    slots: [RULEMAP_CAP]RuleMapSlot = @splat(.{}),

    fn hashKey(k: Addr) usize {
        var x: u64 = k;
        x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
        x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
        return @intCast((x ^ (x >> 31)) & RULEMAP_MASK);
    }

    fn put(self: *RuleMap, key: Addr, combat: protocol.CombatMults) void {
        if (key == 0) return;
        const start = hashKey(key);
        for (0..RULEMAP_CAP) |step| {
            const s = &self.slots[(start + step) & RULEMAP_MASK];
            if (s.key == 0 or s.key == key) {
                s.* = .{ .key = key, .combat = combat };
                return;
            }
        }
    }

    fn lookup(self: *const RuleMap, key1: Addr, key2: Addr) protocol.CombatMults {
        for ([2]Addr{ key1, key2 }) |k| {
            if (k == 0) continue;
            const h = hashKey(k);
            for (0..32) |step| {
                const s = &self.slots[(h + step) & RULEMAP_MASK];
                if (s.key == 0) break;
                if (s.key == k) return s.combat;
            }
        }
        return self.fallback;
    }
};

const ExplosionCtx = struct {
    entity: Addr = 0,
    owner_player: Addr = 0,
    unlock_asset: Addr = 0,
};

var tuning_lock: w.SRWLOCK = .{};
var tuning_path: [4096]w.WCHAR = @splat(0);
var live_json_path: [4096]w.WCHAR = @splat(0);
var live_json_tmp_path: [4096]w.WCHAR = @splat(0);
var live_json_buf: [256 * 1024]u8 = undefined;
var live_export_dirty: bool = false;
var live_export_next_ms: u64 = 0;
var tuning_mtime: w.FILETIME = .{};
var tuning_file_present: bool = false;
var tuning_next_poll: u64 = 0;
var tuning_initialized: bool = false;
var tuning_cfg: TuningConfig = std.mem.zeroes(TuningConfig);
var weapon_reg: [MAX_REG]WeaponReg = @splat(.{});
var weapon_reg_count: usize = 0;
var tuning_host: Addr = 0;
var client_host_base: Addr = 0;
var client_last_level: Addr = 0;
var last_host_tick_ms: u64 = 0;
var client_tick_ready: bool = false;
var orig_client_tick_get: ?*const fn () callconv(.c) Addr = null;
var client_next_sync_ms: u64 = 0;
var client_next_shm_open_ms: u64 = 0;
var client_panel_view: ?*const shm.T5Panel = null;
var client_last_shm_ver: i32 = -1;
var client_was_remote: bool = false;
var client_tick_logged: bool = false;
var get_local_client_player: ?*const fn () callconv(.c) Addr = null;

pub fn noteHostTick(now: u64) void {
    @atomicStore(u64, &last_host_tick_ms, now, .release);
}

/// True when this process is acting purely as a client connected to a dedicated/LAN server
/// (either explicitly via `-Client.ServerIp` or because the main game process stopped its local
/// solo server tick after spawning `UseDedicatedServer=1`).
fn isRemoteClientMode(now: u64) bool {
    if (state.alpha_server) return false;
    if (state.alpha_client) return true;
    const last = @atomicLoad(u64, &last_host_tick_ms, .acquire);
    return last == 0 or (now -| last) > 1500;
}

// Double-buffered lock-free rule map for hot hooks (RCU style, kept in .bss).
var rule_maps: [2]RuleMap = .{ .{}, .{} };
var rule_map_idx: i32 = 0;
var active_mask: u32 = 0;
var tuning_ver_local: i32 = 0;
var tuning_applied_count: u32 = 0;

threadlocal var exp_ctx: ExplosionCtx = .{};

pub var orig_detonate: ?*const fn (Addr) callconv(.c) void = null;
pub var detonate_hook_ready: bool = false;
pub var client_weapon_ready: bool = false;

pub inline fn isInitialized() bool {
    return tuning_initialized;
}

pub inline fn isDamageActive() bool {
    return (@atomicLoad(u32, &active_mask, .acquire) & ActiveBit.DAMAGE) != 0;
}

// ---- Path Matching & Pure-Zig Config Parser (Unit-Tested on Linux) ----

pub const PathParts = struct {
    leaf: []const u8,
    family: []const u8,
};

/// Extract leaf and parent folder (family) from an EBX weapon path.
pub fn splitWeaponPath(path: []const u8) PathParts {
    if (path.len == 0) return .{ .leaf = "", .family = "" };
    const slash = std.mem.findScalarLast(u8, path, '/');
    const leaf = if (slash) |s| path[s + 1 ..] else path;
    var family: []const u8 = "";
    if (slash) |s| {
        if (s > 0) {
            const prev = std.mem.findScalarLast(u8, path[0..s], '/');
            family = if (prev) |p| path[p + 1 .. s] else path[0..s];
        }
    }
    return .{ .leaf = leaf, .family = family };
}

fn normalizeWeaponId(src: []const u8, out: []u8) []const u8 {
    var s = src;
    if (s.len > 2 and std.ascii.startsWithIgnoreCase(s, "U_")) s = s[2..];
    var pos: usize = 0;
    var i: usize = 0;
    while (i < s.len and pos < out.len) {
        if (i + 5 <= s.len and std.ascii.eqlIgnoreCase(s[i .. i + 5], "_Wep_")) {
            out[pos] = '_';
            pos += 1;
            i += 5;
        } else {
            out[pos] = std.ascii.toLower(s[i]);
            pos += 1;
            i += 1;
        }
    }
    return out[0..pos];
}

/// Returns match specificity: `0` = no match, `1` = wildcard `"*"`, `2` = family match, `3` = exact variant match.
/// Normalizes `"U_"` prefixes and `"_Wep_"` DLC infixes so client `SoldierWeaponBlueprint` names
/// (`MP18_Factory` / `BrowningM1917_Suppression`) match server `UnlockAsset` names (`U_MP18_Factory` / `U_BrowningM1917_Wep_Suppression`).
pub fn weaponMatchRank(leaf: []const u8, family: []const u8, target: []const u8) u8 {
    if (target.len == 0) return 0;
    if (std.mem.eql(u8, target, "*")) return 1;
    if (leaf.len > 0) {
        if (std.ascii.eqlIgnoreCase(leaf, target)) return 3;
        var norm_leaf: [96]u8 = undefined;
        var norm_target: [96]u8 = undefined;
        if (std.mem.eql(u8, normalizeWeaponId(leaf, &norm_leaf), normalizeWeaponId(target, &norm_target))) {
            return 3;
        }
    }
    if (family.len > 0 and std.ascii.eqlIgnoreCase(family, target)) return 2;
    return 0;
}

fn parseFloatClamped(s: []const u8, lo: f32, hi: f32) f32 {
    const trimmed = std.mem.trim(u8, s, " \t");
    const v = std.fmt.parseFloat(f32, trimmed) catch return 1.0;
    return protocol.clampF32(v, lo, hi, 1.0);
}

fn setChannelValue(combat: *protocol.CombatMults, ebx: *protocol.EbxMults, idx: usize, val: f32) void {
    switch (idx) {
        0 => combat.dmg_h = val,
        1 => combat.dmg_b = val,
        2 => combat.br_h = val,
        3 => combat.br_b = val,
        4 => combat.bd_h = val,
        5 => combat.bd_b = val,
        6 => combat.bi_h = val,
        7 => combat.bi_b = val,
        8 => ebx.rof = val,
        9 => ebx.mag = val,
        10 => ebx.reload = val,
        11 => ebx.overheat = val,
        12 => ebx.recoil = val,
        13 => ebx.spread = val,
        14 => ebx.speed = val,
        15 => ebx.grav = val,
        16 => ebx.drag = val,
        else => {},
    }
}

fn setBotEbxChannelValue(bot_ebx: *protocol.ShadowEbxMults, idx: usize, val: f32) void {
    switch (idx) {
        0 => bot_ebx.rof = val,
        1 => bot_ebx.mag = val,
        2 => bot_ebx.reload = val,
        3 => bot_ebx.overheat = val,
        4 => bot_ebx.recoil = val,
        5 => bot_ebx.spread = val,
        else => {},
    }
}

/// Pure-Zig parser for `bf1bot_tuning.cfg`. Missing/empty input yields disabled defaults.
pub fn parseTuningConfig(raw_in: []const u8) TuningConfig {
    var out: TuningConfig = .{};
    var data = raw_in;
    if (data.len >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF) {
        data = data[3..];
    }

    var has_global_bot_key = false;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;

        if (std.mem.startsWith(u8, line, "weapon|")) {
            if (out.weapon_count >= protocol.TUNING_MAX_WEAPONS) continue;
            var cols: [32][]const u8 = undefined;
            var nc: usize = 0;
            var it = std.mem.splitScalar(u8, line, '|');
            while (it.next()) |col| {
                if (nc >= cols.len) break;
                cols[nc] = col;
                nc += 1;
            }
            if (nc < protocol.TUNING_WEAPON_COLS or cols[1].len == 0) continue;
            var rule: WeaponRule = .{
                .combat = .{},
                .ebx = .{},
                .bot_ebx = .{},
            };
            rule.target.set(cols[1]);
            rule.apply_to = protocol.TuningApplyTo.parse(cols[2]);
            for (protocol.TUNING_CHANNELS, 0..) |ch, idx| {
                const v = parseFloatClamped(cols[3 + idx], ch.min, ch.max);
                setChannelValue(&rule.combat, &rule.ebx, idx, v);
            }
            if (nc >= protocol.TUNING_WEAPON_COLS_V2) {
                for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, idx| {
                    const v = parseFloatClamped(cols[protocol.TUNING_WEAPON_COLS + idx], ch.min, ch.max);
                    setBotEbxChannelValue(&rule.bot_ebx, idx, v);
                }
            } else if (rule.apply_to == .both or rule.apply_to == .bot_only) {
                rule.bot_ebx = rule.ebx.toShadow();
            }
            out.weapons[out.weapon_count] = rule;
            out.weapon_count += 1;
            continue;
        }

        if (std.mem.startsWith(u8, line, "field|")) {
            if (out.field_count >= protocol.TUNING_MAX_FIELDS) continue;
            var cols: [8][]const u8 = undefined;
            var nc: usize = 0;
            var it = std.mem.splitScalar(u8, line, '|');
            while (it.next()) |col| {
                if (nc >= cols.len) break;
                cols[nc] = col;
                nc += 1;
            }
            if (nc < 6 or cols[1].len == 0 or cols[3].len == 0) continue;
            const root = protocol.TuningRoot.parse(cols[2]) orelse continue;
            const val = std.fmt.parseFloat(f64, std.mem.trim(u8, cols[5], " \t")) catch continue;
            if (!std.math.isFinite(val)) continue;
            var fr: FieldRule = .{};
            fr.target.set(cols[1]);
            fr.root_obj = root;
            fr.path.set(cols[3]);
            fr.op = protocol.TuningFieldOp.parse(cols[4]);
            fr.value = val;
            out.fields[out.field_count] = fr;
            out.field_count += 1;
            continue;
        }

        const eq = std.mem.findScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, line[0..eq], " \t");
        const v = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(k, "enabled")) {
            out.enabled = protocol.parseBoolFlag(v, false);
        } else if (std.ascii.startsWithIgnoreCase(k, "global.")) {
            const gk = k[7..];
            if (std.ascii.eqlIgnoreCase(gk, "weapon_apply_to")) {
                out.global_weapon_apply_to = protocol.TuningApplyTo.parse(v);
            } else {
                var matched = false;
                for (protocol.TUNING_CHANNELS, 0..) |ch, idx| {
                    if (std.ascii.eqlIgnoreCase(gk, ch.global_key)) {
                        setChannelValue(&out.global_combat, &out.global_ebx, idx, parseFloatClamped(v, ch.min, ch.max));
                        matched = true;
                        break;
                    }
                }
                if (!matched) {
                    for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, idx| {
                        if (std.ascii.eqlIgnoreCase(gk, ch.global_key)) {
                            setBotEbxChannelValue(&out.global_bot_ebx, idx, parseFloatClamped(v, ch.min, ch.max));
                            has_global_bot_key = true;
                            break;
                        }
                    }
                }
            }
        }
    }
    if (!has_global_bot_key and out.global_weapon_apply_to == .both) {
        out.global_bot_ebx = out.global_ebx.toShadow();
    }
    return out;
}

fn findBestWeaponRule(cfg: *const TuningConfig, reg: *const WeaponReg) ?*const WeaponRule {
    var best: ?*const WeaponRule = null;
    var best_rank: u8 = 0;
    for (cfg.weapons[0..cfg.weapon_count]) |*r| {
        const rank = weaponMatchRank(reg.leaf.slice(), reg.family.slice(), r.target.slice());
        if (rank > best_rank) {
            best_rank = rank;
            best = r;
        }
    }
    return best;
}

fn computeWeaponCombat(cfg: *const TuningConfig, reg: *const WeaponReg) protocol.CombatMults {
    return if (findBestWeaponRule(cfg, reg)) |b| cfg.global_combat.mul(b.combat) else cfg.global_combat;
}

pub fn computeWeaponShadowSides(cfg: *const TuningConfig, reg: *const WeaponReg) protocol.ResolvedShadowSides {
    if (findBestWeaponRule(cfg, reg)) |b| {
        return protocol.resolveEffectiveShadowSides(
            cfg.global_weapon_apply_to,
            cfg.global_ebx.toShadow(),
            cfg.global_bot_ebx,
            b.apply_to,
            b.ebx.toShadow(),
            b.bot_ebx,
        );
    }
    return protocol.resolveEffectiveShadowSides(
        cfg.global_weapon_apply_to,
        cfg.global_ebx.toShadow(),
        cfg.global_bot_ebx,
        null,
        .{},
        .{},
    );
}

fn computeWeaponSharedBallistics(cfg: *const TuningConfig, reg: *const WeaponReg) struct { speed: f32, grav: f32, drag: f32 } {
    if (findBestWeaponRule(cfg, reg)) |b| {
        return .{
            .speed = cfg.global_ebx.speed * b.ebx.speed,
            .grav = cfg.global_ebx.grav * b.ebx.grav,
            .drag = cfg.global_ebx.drag * b.ebx.drag,
        };
    }
    return .{
        .speed = cfg.global_ebx.speed,
        .grav = cfg.global_ebx.grav,
        .drag = cfg.global_ebx.drag,
    };
}

// ---- RCU RuleMap & EBX Patch Engine ----

fn rebuildRuleMapLocked() void {
    const next_idx: usize = @intCast((@atomicLoad(i32, &rule_map_idx, .monotonic) + 1) & 1);
    const m = &rule_maps[next_idx];
    m.* = .{ .fallback = .{} };
    if (tuning_cfg.enabled) {
        m.fallback = tuning_cfg.global_combat;
        for (weapon_reg[0..weapon_reg_count]) |*reg| {
            const cm = computeWeaponCombat(&tuning_cfg, reg);
            if (reg.unlock_asset != 0) m.put(reg.unlock_asset, cm);
            if (reg.sw_data != 0) m.put(reg.sw_data, cm);
            if (reg.expl != 0) m.put(reg.expl, cm);
            if (reg.alt_expl != 0) m.put(reg.alt_expl, cm);
            if (reg.secondary_expl != 0) m.put(reg.secondary_expl, cm);
        }
    }
    @atomicStore(i32, &rule_map_idx, @intCast(next_idx), .release);
}

fn ruleMapLookup(key1: Addr, key2: Addr) protocol.CombatMults {
    const idx: usize = @intCast(@atomicLoad(i32, &rule_map_idx, .acquire) & 1);
    return rule_maps[idx].lookup(key1, key2);
}

fn applyFfdEbxMode(comptime direct: bool, ffd: Addr, ebx: protocol.EbxMults) u32 {
    if (ffd == 0) return 0;
    const patchPathFn = if (direct) reflect.patchPathDirect else reflect.patchPath;
    const patchFloatFn = if (direct) reflect.patchFloatAddrDirect else reflect.patchFloatAddr;
    var applied: u32 = 0;
    if (!protocol.nearOne(ebx.rof)) {
        if (patchPathFn(ffd, "FireLogic.RateOfFire", true, ebx.rof)) applied += 1;
        if (patchPathFn(ffd, "FireLogic.RateOfFireForBurst", true, ebx.rof)) applied += 1;
        if (patchPathFn(ffd, "FireLogic.BurstsPerMinute", true, ebx.rof)) applied += 1;
        if (ebx.rof > 0.0 and patchPathFn(ffd, "FireLogic.BoltAction.BoltActionTime", true, 1.0 / @as(f64, ebx.rof))) applied += 1;
    }
    if (!protocol.nearOne(ebx.mag)) {
        if (patchPathFn(ffd, "Ammo.MagazineCapacity", true, ebx.mag)) applied += 1;
        if (patchPathFn(ffd, "Ammo.NumberOfMagazines", true, ebx.mag)) applied += 1;
    }
    if (!protocol.nearOne(ebx.reload)) {
        // BF1 stores reload durations in FireLogic.ReloadInfoArray (ffd+0x1C0+0x90 = ffd+0x250), stride 0x30.
        const rarr = mem.spotPtr(ffd + 0x250);
        if (mem.spotPrefixedCount(rarr, 1, 16)) |rcnt| {
            for (0..rcnt) |i| {
                const elem = rarr + i * 0x30;
                applied += patchFloatFn(elem + 0x10, ebx.reload); // ReloadDelay
                applied += patchFloatFn(elem + 0x14, ebx.reload); // BridgeDelay
                applied += patchFloatFn(elem + 0x18, ebx.reload); // ReloadTime
                applied += patchFloatFn(elem + 0x1C, ebx.reload); // ReloadTimeBulletsLeft
                applied += patchFloatFn(elem + 0x20, ebx.reload); // PostReloadDelay
            }
        }
    }
    if (!protocol.nearOne(ebx.overheat)) {
        if (patchPathFn(ffd, "OverHeat.HeatPerBullet", true, ebx.overheat)) applied += 1;
        if (patchPathFn(ffd, "OverHeat.OverHeatPenaltyTime", true, ebx.overheat)) applied += 1;
    }
    if (!protocol.nearOne(ebx.speed)) {
        // ShotConfigData.InitialSpeed is Vec3 at ffd+0x80+0x20 = ffd+0xA0 (x, y, z).
        applied += patchFloatFn(ffd + 0xA0, ebx.speed);
        applied += patchFloatFn(ffd + 0xA4, ebx.speed);
        applied += patchFloatFn(ffd + 0xA8, ebx.speed);
    }
    return applied;
}

/// Scales the compiled runtime recoil (`GunSwayData+0x18`, 6x `GunSwayRecoilData` stride `0x18`)
/// and dispersion (`GunSwayData+0x10`, 24x `GunSwayDispersionData` stride `0x18`) arrays consumed
/// directly by `GunSway` (`0x1413bf800` / `0x1413c4997`), plus suppression modifiers when present.
/// Does NOT double-multiply `FirstShot*Multiplier` or waste snapshot slots on unused editor structs.
fn applySwayEbxMode(comptime direct: bool, sway: Addr, ebx: protocol.EbxMults) u32 {
    if (sway == 0) return 0;
    const patchFloatFn = if (direct) reflect.patchFloatAddrDirect else reflect.patchFloatAddr;
    var applied: u32 = 0;
    if (!protocol.nearOne(ebx.recoil)) {
        const rec_arr = mem.spotPtr(sway + 0x18);
        if (mem.spotPrefixedCount(rec_arr, 1, 32)) |rcnt| {
            for (0..rcnt) |i| {
                const e = rec_arr + i * 0x18;
                applied += patchFloatFn(e + 0x00, ebx.recoil); // RecoilAmplitudeMax
                applied += patchFloatFn(e + 0x04, ebx.recoil); // RecoilAmplitudeIncPerShot
                applied += patchFloatFn(e + 0x08, ebx.recoil); // HorizontalRecoilAmplitudeIncPerShotMin
                applied += patchFloatFn(e + 0x0C, ebx.recoil); // HorizontalRecoilAmplitudeIncPerShotMax
                applied += patchFloatFn(e + 0x10, ebx.recoil); // HorizontalRecoilAmplitudeMax
            }
        }
        // SuppressionRecoilModifiers (+0x30, stride 0x14: 5 additive suppression recoil floats, verified 0x1413c4a0e).
        if (!direct) {
            const sup_rec = mem.spotPtr(sway + 0x30);
            if (mem.spotPrefixedCount(sup_rec, 1, 8)) |scnt| {
                for (0..scnt) |i| {
                    const e = sup_rec + i * 0x14;
                    applied += patchFloatFn(e + 0x00, ebx.recoil);
                    applied += patchFloatFn(e + 0x04, ebx.recoil);
                    applied += patchFloatFn(e + 0x08, ebx.recoil);
                    applied += patchFloatFn(e + 0x0C, ebx.recoil);
                    applied += patchFloatFn(e + 0x10, ebx.recoil);
                }
            }
        }
    }
    if (!protocol.nearOne(ebx.spread)) {
        const disp_arr = mem.spotPtr(sway + 0x10);
        if (mem.spotPrefixedCount(disp_arr, 1, 64)) |dcnt| {
            for (0..dcnt) |i| {
                const e = disp_arr + i * 0x18;
                applied += patchFloatFn(e + 0x00, ebx.spread); // MinAngle
                applied += patchFloatFn(e + 0x04, ebx.spread); // MaxAngle
                applied += patchFloatFn(e + 0x08, ebx.spread); // IncreasePerShot
            }
        }
        // SuppressionDispersionModifiers (+0x28, stride 0x18: Min/Max/Inc suppression spread floats).
        if (!direct) {
            const sup_disp = mem.spotPtr(sway + 0x28);
            if (mem.spotPrefixedCount(sup_disp, 1, 16)) |scnt| {
                for (0..scnt) |i| {
                    const e = sup_disp + i * 0x18;
                    applied += patchFloatFn(e + 0x00, ebx.spread);
                    applied += patchFloatFn(e + 0x04, ebx.spread);
                    applied += patchFloatFn(e + 0x08, ebx.spread);
                }
            }
        }
    }
    return applied;
}

fn isShadowRoot(root: protocol.TuningRoot) bool {
    return root == .weapon_firing_data or root == .firing_function_data or root == .gun_sway_data;
}

fn hasMatchingShadowFields(cfg: *const TuningConfig, reg: *const WeaponReg) bool {
    for (cfg.fields[0..cfg.field_count]) |*fr| {
        if (!isShadowRoot(fr.root_obj)) continue;
        if (weaponMatchRank(reg.leaf.slice(), reg.family.slice(), fr.target.slice()) != 0) return true;
    }
    return false;
}

fn applyShadowFieldsDirect(bundle: *const shadow.ShadowBundle, reg: *const WeaponReg, cfg: *const TuningConfig) u32 {
    var applied: u32 = 0;
    for ([3]u8{ 1, 2, 3 }) |rank| {
        for (cfg.fields[0..cfg.field_count]) |*fr| {
            if (!isShadowRoot(fr.root_obj)) continue;
            if (weaponMatchRank(reg.leaf.slice(), reg.family.slice(), fr.target.slice()) != rank) continue;
            const root_addr: Addr = switch (fr.root_obj) {
                .weapon_firing_data => bundle.wfdAddr(),
                .firing_function_data => bundle.ffdAddr(),
                .gun_sway_data => if (bundle.hasSway()) bundle.swayAddr() else 0,
                else => 0,
            };
            if (root_addr != 0 and reflect.patchPathDirect(root_addr, fr.path.slice(), fr.op == .mul, fr.value)) {
                applied += 1;
            }
        }
    }
    return applied;
}

fn applyShadowSide(
    orig_wfd: Addr,
    orig_ffd: Addr,
    orig_sway: Addr,
    side_mults: protocol.ShadowEbxMults,
    shared_speed: f32,
    apply_fields: bool,
    reg: *const WeaponReg,
    cfg: *const TuningConfig,
    is_human: bool,
) u32 {
    const need_bundle = side_mults.anyActive() or apply_fields or !protocol.nearOne(shared_speed);
    if (!need_bundle) {
        shadow.deactivateShadowSide(orig_wfd, is_human);
        return 0;
    }
    const bundle = shadow.populateShadowFromVanilla(orig_wfd, orig_ffd, orig_sway, is_human) orelse return 0;
    var applied: u32 = 0;
    const ebx = side_mults.withSharedBallistics(shared_speed, 1.0, 1.0);
    applied += applyFfdEbxMode(true, bundle.ffdAddr(), ebx);
    if (bundle.hasSway()) {
        applied += applySwayEbxMode(true, bundle.swayAddr(), ebx);
    }
    if (apply_fields) {
        applied += applyShadowFieldsDirect(bundle, reg, cfg);
    }
    return applied;
}

fn applyProjEbx(proj: Addr, ebx: protocol.EbxMults) u32 {
    if (proj == 0) return 0;
    var applied: u32 = 0;
    if (!protocol.nearOne(ebx.grav) and reflect.patchPath(proj, "Gravity", true, ebx.grav)) applied += 1;
    if (!protocol.nearOne(ebx.drag) and reflect.patchPath(proj, "Drag", true, ebx.drag)) applied += 1;
    return applied;
}

fn applyModifierEbx(mod_ptr: Addr, ebx: protocol.EbxMults) u32 {
    if (mod_ptr == 0) return 0;
    var applied: u32 = 0;
    if (!protocol.nearOne(ebx.rof)) {
        if (reflect.patchPath(mod_ptr, "RateOfFire", true, ebx.rof)) applied += 1;
        if (reflect.patchPath(mod_ptr, "RateOfFireForBurst", true, ebx.rof)) applied += 1;
        if (ebx.rof > 0.0 and reflect.patchPath(mod_ptr, "AltBoltActionTime", true, 1.0 / @as(f64, ebx.rof))) applied += 1;
    }
    if (!protocol.nearOne(ebx.mag)) {
        if (reflect.patchPath(mod_ptr, "MagazineCapacity", true, ebx.mag)) applied += 1;
        if (reflect.patchPath(mod_ptr, "NumberOfMagazines", true, ebx.mag)) applied += 1;
    }
    if (!protocol.nearOne(ebx.reload)) {
        if (reflect.patchPath(mod_ptr, "AltReloadInfo.ReloadTime", true, ebx.reload)) applied += 1;
        if (reflect.patchPath(mod_ptr, "AltReloadInfo.ReloadTimeBulletsLeft", true, ebx.reload)) applied += 1;
        if (reflect.patchPath(mod_ptr, "AltReloadInfo.PostReloadDelay", true, ebx.reload)) applied += 1;
    }
    if (!protocol.nearOne(ebx.spread)) {
        if (reflect.patchPath(mod_ptr, "HorizontalModifier", true, ebx.spread)) applied += 1;
        if (reflect.patchPath(mod_ptr, "VerticalModifier", true, ebx.spread)) applied += 1;
    }
    if (!protocol.nearOne(ebx.speed)) {
        if (reflect.patchPath(mod_ptr, "InitialSpeed.x", true, ebx.speed)) applied += 1;
        if (reflect.patchPath(mod_ptr, "InitialSpeed.y", true, ebx.speed)) applied += 1;
        if (reflect.patchPath(mod_ptr, "InitialSpeed.z", true, ebx.speed)) applied += 1;
    }
    return applied;
}

fn applyWeaponEbxLocked(cfg: *const TuningConfig, reg: *const WeaponReg) u32 {
    if (!cfg.enabled) return 0;
    var applied: u32 = 0;

    const best_rule = findBestWeaponRule(cfg, reg);
    const sides = computeWeaponShadowSides(cfg, reg);
    const ball = computeWeaponSharedBallistics(cfg, reg);
    const field_scope: protocol.TuningApplyTo = if (best_rule) |b| b.apply_to else cfg.global_weapon_apply_to;
    const has_shadow_fields = hasMatchingShadowFields(cfg, reg);
    const scoped_shadow_fields = has_shadow_fields and (field_scope == .human_only or field_scope == .bot_only);
    const use_shadow = reg.wfd != 0 and reg.ffd != 0 and (sides.isSplit() or scoped_shadow_fields);

    if (use_shadow) {
        const apply_fields_h = has_shadow_fields and field_scope != .bot_only;
        const apply_fields_b = has_shadow_fields and field_scope != .human_only;
        applied += applyShadowSide(reg.wfd, reg.ffd, reg.sway, sides.human, ball.speed, apply_fields_h, reg, cfg, true);
        applied += applyShadowSide(reg.wfd, reg.ffd, reg.sway, sides.bot, ball.speed, apply_fields_b, reg, cfg, false);

        if (reg.alt_wfd != 0 and reg.alt_ffd != 0 and reg.alt_wfd != reg.wfd) {
            applied += applyShadowSide(reg.alt_wfd, reg.alt_ffd, reg.alt_sway, sides.human, ball.speed, false, reg, cfg, true);
            applied += applyShadowSide(reg.alt_wfd, reg.alt_ffd, reg.alt_sway, sides.bot, ball.speed, false, reg, cfg, false);
        }

        // Apply shared ballistics (speed/grav/drag) to shared projectile/FFD containers.
        const ball_ebx: protocol.EbxMults = .{ .speed = ball.speed, .grav = ball.grav, .drag = ball.drag };
        if (ball_ebx.anyActive()) {
            applied += applyFfdEbxMode(false, reg.ffd, ball_ebx);
            if (reg.alt_ffd != 0 and reg.alt_ffd != reg.ffd) {
                applied += applyFfdEbxMode(false, reg.alt_ffd, ball_ebx);
            }
            applied += applyProjEbx(reg.proj, ball_ebx);
            if (reg.alt_proj != 0 and reg.alt_proj != reg.proj) {
                applied += applyProjEbx(reg.alt_proj, ball_ebx);
            }
            if (reg.secondary_proj != 0 and reg.secondary_proj != reg.proj and reg.secondary_proj != reg.alt_proj) {
                applied += applyProjEbx(reg.secondary_proj, ball_ebx);
            }
        }
    } else {
        if (reg.wfd != 0) {
            shadow.deactivateShadowSide(reg.wfd, true);
            shadow.deactivateShadowSide(reg.wfd, false);
        }
        if (reg.alt_wfd != 0 and reg.alt_wfd != reg.wfd) {
            shadow.deactivateShadowSide(reg.alt_wfd, true);
            shadow.deactivateShadowSide(reg.alt_wfd, false);
        }
        const ebx = sides.human.withSharedBallistics(ball.speed, ball.grav, ball.drag);
        if (ebx.anyActive()) {
            applied += applyFfdEbxMode(false, reg.ffd, ebx);
            if (reg.alt_ffd != 0 and reg.alt_ffd != reg.ffd) {
                applied += applyFfdEbxMode(false, reg.alt_ffd, ebx);
            }
            applied += applySwayEbxMode(false, reg.sway, ebx);
            if (reg.alt_sway != 0 and reg.alt_sway != reg.sway) {
                applied += applySwayEbxMode(false, reg.alt_sway, ebx);
            }
            applied += applyProjEbx(reg.proj, ebx);
            if (reg.alt_proj != 0 and reg.alt_proj != reg.proj) {
                applied += applyProjEbx(reg.alt_proj, ebx);
            }
            if (reg.secondary_proj != 0 and reg.secondary_proj != reg.proj and reg.secondary_proj != reg.alt_proj) {
                applied += applyProjEbx(reg.secondary_proj, ebx);
            }
            for (reg.alt_mods[0..reg.alt_mod_count]) |mod_ptr| {
                applied += applyModifierEbx(mod_ptr, ebx);
            }
        }
    }

    // Arbitrary Frostbite TypeInfo field rules: wildcard first, then family, then exact variant.
    // When `use_shadow` is active, WFD/FFD/GunSway rules were already applied per-side onto ShadowBundles.
    for ([3]u8{ 1, 2, 3 }) |rank| {
        for (cfg.fields[0..cfg.field_count]) |*fr| {
            if (use_shadow and isShadowRoot(fr.root_obj)) continue;
            if (weaponMatchRank(reg.leaf.slice(), reg.family.slice(), fr.target.slice()) != rank) continue;
            if (fr.root_obj == .weapon_modifier) {
                for (reg.alt_mods[0..reg.alt_mod_count]) |mod_ptr| {
                    if (reflect.patchPath(mod_ptr, fr.path.slice(), fr.op == .mul, fr.value)) {
                        applied += 1;
                    }
                }
            } else {
                const root = reg.rootObj(fr.root_obj);
                if (root != 0 and reflect.patchPath(root, fr.path.slice(), fr.op == .mul, fr.value)) {
                    applied += 1;
                }
            }
        }
    }
    return applied;
}

fn publishShm() void {
    const panel = server.t5_panel orelse return;
    const flags: u32 = (if (tuning_cfg.enabled) protocol.TuningFlag.ENABLED else 0) |
        (if (tuning_cfg.weapon_count > 0) protocol.TuningFlag.HAS_WEAPONS else 0) |
        (if (tuning_cfg.field_count > 0) protocol.TuningFlag.HAS_FIELDS else 0) |
        (if (shadow.activeShadowCount() > 0) protocol.TuningFlag.HAS_SHADOWS else 0);
    panel.publishTuning(
        @atomicLoad(i32, &tuning_ver_local, .monotonic),
        flags,
        tuning_applied_count,
        reflect.snapshots.count,
        @intCast(weapon_reg_count),
    );
}

fn reapplyAllLocked() void {
    const ver = @atomicRmw(i32, &tuning_ver_local, .Add, 1, .acq_rel) + 1;
    const mask = tuning_cfg.activeMask();
    @atomicStore(u32, &active_mask, mask, .release);

    const restored = reflect.snapshots.restoreAllLive();
    var applied: u32 = 0;
    var rebound: u32 = 0;

    if (!tuning_cfg.enabled) {
        if (tuning_host != 0) {
            rebound = shadow.restoreAllBindings(tuning_host, ver);
        }
        shadow.deactivateAllShadows();
    } else {
        if ((mask & (ActiveBit.EBX | ActiveBit.FIELDS)) != 0) {
            for (weapon_reg[0..weapon_reg_count]) |*reg| {
                applied += applyWeaponEbxLocked(&tuning_cfg, reg);
            }
        } else {
            shadow.deactivateAllShadows();
        }
        if (tuning_host != 0) {
            rebound = shadow.resyncAllBindings(tuning_host, ver);
        }
    }

    tuning_applied_count = applied;
    rebuildRuleMapLocked();
    if (state.alpha_server) publishShm();
    const now = w.GetTickCount64();
    const side: []const u8 = if (state.alpha_server) "server" else if (isRemoteClientMode(now)) "client" else "solo";
    log.plog(
        "test5 tuning side={s} ver={d} enabled={d} mask=0x{x} weapons={d} rules={d} fields={d} restored={d} applied={d} snapshots={d} shadows={d} bindings={d}",
        .{
            side,
            ver,
            @intFromBool(tuning_cfg.enabled),
            mask,
            weapon_reg_count,
            tuning_cfg.weapon_count,
            tuning_cfg.field_count,
            restored,
            applied,
            reflect.snapshots.count,
            shadow.activeShadowCount(),
            rebound,
        },
    );
}

const TuningReadResult = union(enum) {
    loaded: TuningConfig,
    missing,
    io_error,
};

fn readTuningFile(path: [*:0]const w.WCHAR) TuningReadResult {
    const h = w.CreateFileW(
        path,
        w.GENERIC_READ,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
        null,
        w.OPEN_EXISTING,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h == w.INVALID_HANDLE_VALUE) {
        const err = w.GetLastError();
        if (err == w.ERROR_FILE_NOT_FOUND or err == w.ERROR_PATH_NOT_FOUND) return .missing;
        return .io_error;
    }
    defer _ = w.CloseHandle(h);

    var fsize: i64 = 0;
    if (w.GetFileSizeEx(h, &fsize) == 0) return .io_error;
    if (fsize <= 0) return .{ .loaded = .{} };
    const map_len: usize = @intCast(@min(fsize, 512 * 1024));
    const mapping = w.CreateFileMappingW(h, null, w.PAGE_READONLY, 0, 0, null) orelse return .io_error;
    defer _ = w.CloseHandle(mapping);
    const view = w.MapViewOfFile(mapping, w.FILE_MAP_READ, 0, 0, map_len) orelse return .io_error;
    defer _ = w.UnmapViewOfFile(view);
    const slice: []const u8 = @as([*]const u8, @ptrCast(view))[0..map_len];
    return .{ .loaded = parseTuningConfig(slice) };
}

pub fn init(host: Addr) void {
    if (tuning_initialized) return;
    tuning_host = host;
    reflect.init(host);
    if (mem.spotBytes(host + 0x6e3d60, "\x40\x57\x48\x83\xec\x30\x48\xc7")) {
        get_local_client_player = @ptrFromInt(host + 0x6e3d60);
    }
    tuning_cfg = .{};
    rule_maps[0] = .{ .fallback = .{} };
    rule_maps[1] = .{ .fallback = .{} };
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L(protocol.TUNING_FILENAME), &tuning_path)) {
        tuning_path[0] = 0;
    }
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L(protocol.WEAPONS_LIVE_FILENAME), &live_json_path)) {
        live_json_path[0] = 0;
    }
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L(protocol.WEAPONS_LIVE_FILENAME ++ ".tmp"), &live_json_tmp_path)) {
        live_json_tmp_path[0] = 0;
    }
    tuning_initialized = true;
}

// ---- Live Weapon Introspection JSON Export (`bf1bot_weapons_live.json`) ----

const JsonBuf = struct {
    buf: []u8,
    pos: usize = 0,
    overflow: bool = false,

    fn raw(self: *JsonBuf, s: []const u8) void {
        if (self.overflow or self.pos + s.len > self.buf.len) {
            self.overflow = true;
            return;
        }
        @memcpy(self.buf[self.pos .. self.pos + s.len], s);
        self.pos += s.len;
    }

    fn byte(self: *JsonBuf, c: u8) void {
        if (self.overflow or self.pos + 1 > self.buf.len) {
            self.overflow = true;
            return;
        }
        self.buf[self.pos] = c;
        self.pos += 1;
    }

    fn str(self: *JsonBuf, s: []const u8) void {
        self.byte('"');
        for (s) |c| {
            switch (c) {
                '"' => self.raw("\\\""),
                '\\' => self.raw("\\\\"),
                '\n' => self.raw("\\n"),
                '\r' => self.raw("\\r"),
                '\t' => self.raw("\\t"),
                else => if (c >= 0x20 and c < 0x7F) self.byte(c) else self.byte('?'),
            }
        }
        self.byte('"');
    }

    fn uint(self: *JsonBuf, v: u64) void {
        var tmp: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "{d}", .{v}) catch return;
        self.raw(s);
    }

    fn boolean(self: *JsonBuf, v: bool) void {
        self.raw(if (v) "true" else "false");
    }

    fn floatVal(self: *JsonBuf, v_in: f32) void {
        if (!std.math.isFinite(v_in)) {
            self.raw("0");
            return;
        }
        const v: f32 = if (v_in == 0.0) 0.0 else v_in;
        var tmp: [48]u8 = undefined;
        const raw_s = std.fmt.bufPrint(&tmp, "{d:.4}", .{v}) catch return;
        var end = raw_s.len;
        if (std.mem.findScalar(u8, raw_s, '.') != null) {
            while (end > 0 and raw_s[end - 1] == '0') end -= 1;
            if (end > 0 and raw_s[end - 1] == '.') end -= 1;
        }
        const slice = if (end == 0 or std.mem.eql(u8, raw_s[0..end], "-0")) "0" else raw_s[0..end];
        self.raw(slice);
    }

    fn optFloatField(self: *JsonBuf, first: *bool, key: []const u8, val: ?f32) void {
        const v = val orelse return;
        if (!std.math.isFinite(v)) return;
        if (!first.*) self.byte(',');
        first.* = false;
        self.str(key);
        self.byte(':');
        self.floatVal(v);
    }

    fn optBoolField(self: *JsonBuf, first: *bool, key: []const u8, val: ?bool) void {
        const v = val orelse return;
        if (!first.*) self.byte(',');
        first.* = false;
        self.str(key);
        self.byte(':');
        self.boolean(v);
    }
};

fn readOrigSpeedMag(ffd: Addr) ?f32 {
    if (ffd == 0) return null;
    const x = reflect.readOrigFloatAddr(ffd + 0xA0) orelse 0.0;
    const y = reflect.readOrigFloatAddr(ffd + 0xA4) orelse 0.0;
    const z = reflect.readOrigFloatAddr(ffd + 0xA8) orelse 0.0;
    const mag = @sqrt(x * x + y * y + z * z);
    return if (std.math.isFinite(mag) and mag > 0.001) mag else null;
}

fn readOrigReload(ffd: Addr) ?f32 {
    if (ffd == 0) return null;
    const rarr = mem.spotPtr(ffd + 0x250);
    const rcnt = mem.spotPrefixedCount(rarr, 1, 16) orelse return null;
    if (rcnt == 0) return null;
    const v = reflect.readOrigFloatAddr(rarr + 0x18) orelse return null;
    return if (v > 0.0) v else null;
}

const OrigRecoil = struct {
    vertical: ?f32 = null,
    horizontal: ?f32 = null,
};

/// Reads original per-shot vertical & horizontal recoil from `GunSwayData.Recoil[]` (`+0x18`, stride `0x18`).
/// Prefers Stand Zoom (`[1]`), falling back to Stand NoZoom (`[0]`) when `[1]` is absent or zero.
fn readOrigRecoil(sway: Addr) OrigRecoil {
    if (sway == 0) return .{};
    const rec_arr = mem.spotPtr(sway + 0x18);
    const rcnt = mem.spotPrefixedCount(rec_arr, 1, 32) orelse return .{};
    var idx: usize = if (rcnt > 1) 1 else 0;
    var e = rec_arr + idx * 0x18;
    var v = reflect.readOrigFloatAddr(e + 0x04) orelse 0.0;
    var hmin = @abs(reflect.readOrigFloatAddr(e + 0x08) orelse 0.0);
    var hmax = @abs(reflect.readOrigFloatAddr(e + 0x0C) orelse 0.0);
    if (idx == 1 and v == 0.0 and hmin == 0.0 and hmax == 0.0) {
        idx = 0;
        e = rec_arr;
        v = reflect.readOrigFloatAddr(e + 0x04) orelse 0.0;
        hmin = @abs(reflect.readOrigFloatAddr(e + 0x08) orelse 0.0);
        hmax = @abs(reflect.readOrigFloatAddr(e + 0x0C) orelse 0.0);
    }
    const h = @max(hmin, hmax);
    if (v <= 0.0 and h <= 0.0) return .{};
    return .{
        .vertical = if (v > 0.0) v else null,
        .horizontal = if (h > 0.0) h else null,
    };
}

const OrigSpread = struct {
    ads: ?f32 = null,
    hip: ?f32 = null,
    inc: ?f32 = null,
};

/// Reads original standing ADS (`[4]`) and Hip (`[0]`) MinAngle + IncreasePerShot from `GunSwayData.Dispersion[]` (`+0x10`, stride `0x18`).
fn readOrigSpread(sway: Addr) OrigSpread {
    if (sway == 0) return .{};
    const disp_arr = mem.spotPtr(sway + 0x10);
    const dcnt = mem.spotPrefixedCount(disp_arr, 1, 64) orelse return .{};
    var out: OrigSpread = .{};
    if (reflect.readOrigFloatAddr(disp_arr + 0x00)) |hip| {
        if (hip >= 0.0) out.hip = hip;
    }
    if (dcnt > 4) {
        const ads_e = disp_arr + 4 * 0x18;
        if (reflect.readOrigFloatAddr(ads_e + 0x00)) |ads| {
            if (ads >= 0.0) out.ads = ads;
        }
        if (reflect.readOrigFloatAddr(ads_e + 0x08)) |inc| {
            if (inc > 0.0) out.inc = inc;
        }
    } else if (reflect.readOrigFloatAddr(disp_arr + 0x08)) |inc| {
        if (inc > 0.0) out.inc = inc;
    }
    // If all angles are literally 0 (e.g. melee/gadget placeholder), treat as absent.
    if ((out.ads orelse 0.0) == 0.0 and (out.hip orelse 0.0) == 0.0 and (out.inc orelse 0.0) == 0.0) {
        return .{};
    }
    return out;
}

fn readOrigAltModF32(reg: *const WeaponReg, path: []const u8) ?f32 {
    for (reg.alt_mods[0..reg.alt_mod_count]) |mod_ptr| {
        if (reflect.readOrigF32Path(mod_ptr, path)) |v| return v;
    }
    return null;
}

pub fn formatLiveWeaponsJson(
    buf: []u8,
    side: []const u8,
    now_ms: u64,
    regs: []const WeaponReg,
    comptime read_live_orig: bool,
) []const u8 {
    var j = JsonBuf{ .buf = buf };
    j.raw("{\"available\":true,\"version\":1,\"side\":");
    j.str(side);
    j.raw(",\"updated_ms\":");
    j.uint(now_ms);
    j.raw(",\"weapons\":[");

    var exported_count: usize = 0;
    var truncated = false;
    for (regs, 0..) |*reg, idx| {
        if (j.pos + 1024 > j.buf.len) {
            truncated = true;
            break;
        }
        if (idx != 0) j.byte(',');
        exported_count += 1;

        // Count how many registered weapons share the same projectile or explosion DataContainer.
        var shared_proj: u32 = 0;
        var shared_expl: u32 = 0;
        if (reg.proj != 0) {
            for (regs) |*other| {
                if (other.proj == reg.proj) shared_proj += 1;
            }
        }
        if (reg.expl != 0) {
            for (regs) |*other| {
                if (other.expl == reg.expl) shared_expl += 1;
            }
        }

        const has_alt = reg.alt_ffd != 0 or reg.alt_proj != 0 or reg.secondary_proj != 0;
        const alt_proj_ptr = if (reg.alt_proj != 0) reg.alt_proj else reg.secondary_proj;

        var orig_rof: ?f32 = null;
        var orig_mag: ?f32 = null;
        var orig_mags: ?f32 = null;
        var orig_reload: ?f32 = null;
        var orig_bolt: ?f32 = null;
        var orig_heat: ?f32 = null;
        var orig_heat_drop: ?f32 = null;
        var orig_heat_delay: ?f32 = null;
        var orig_auto_repl: ?f32 = null;
        var orig_recoil_v: ?f32 = null;
        var orig_recoil_h: ?f32 = null;
        var orig_spread_ads: ?f32 = null;
        var orig_spread_hip: ?f32 = null;
        var orig_spread_inc: ?f32 = null;
        var orig_speed: ?f32 = null;
        var orig_grav: ?f32 = null;
        var orig_drag: ?f32 = null;
        var orig_pellets: ?f32 = null;
        var orig_ttl: ?f32 = null;
        var orig_max_count: ?f32 = null;
        var orig_veh_det_r: ?f32 = null;
        var orig_instant_hit: ?bool = null;
        var orig_bounce: ?f32 = null;
        var orig_br: ?f32 = null;
        var orig_bd: ?f32 = null;
        var orig_bi: ?f32 = null;
        var orig_start_dmg: ?f32 = null;
        var orig_end_dmg: ?f32 = null;
        var orig_falloff_s: ?f32 = null;
        var orig_falloff_e: ?f32 = null;
        var orig_deploy: ?f32 = null;
        var orig_support_req: ?bool = null;
        var orig_flame_r: ?f32 = null;
        var orig_flame_ttl: ?f32 = null;
        var orig_flame_aoe_r: ?f32 = null;
        var orig_flame_aoe_d: ?f32 = null;
        var orig_flame_dot: ?f32 = null;
        var orig_flame_probe: ?f32 = null;
        var orig_flare_range: ?f32 = null;
        var orig_det_range: ?f32 = null;
        var orig_med_r: ?f32 = null;
        var orig_med_spd: ?f32 = null;
        var orig_ammo_r: ?f32 = null;
        var orig_ammo_spd: ?f32 = null;
        var orig_melee_imp: ?f32 = null;
        var orig_defib_cd: ?f32 = null;
        var orig_defib_atk: ?f32 = null;
        var orig_repair_rech: ?f32 = null;
        var orig_peri_range: ?f32 = null;
        var orig_peri_spot: ?f32 = null;
        var orig_alt_rof: ?f32 = null;
        var orig_alt_mag: ?f32 = null;
        var orig_alt_bolt: ?f32 = null;
        var orig_alt_speed: ?f32 = null;
        var orig_alt_grav: ?f32 = null;
        var orig_alt_dmg: ?f32 = null;

        if (read_live_orig) {
            if (reg.wfd != 0) {
                orig_deploy = reflect.readOrigF32Path(reg.wfd, "DeployTime");
            }
            if (reg.sw_data != 0) {
                orig_support_req = reflect.readOrigBoolPath(reg.sw_data, "SupportIsRequiredForShooting");
            }
            if (reg.ffd != 0) {
                orig_rof = reflect.readOrigF32Path(reg.ffd, "FireLogic.RateOfFire");
                orig_mag = reflect.readOrigF32Path(reg.ffd, "Ammo.MagazineCapacity");
                orig_mags = reflect.readOrigF32Path(reg.ffd, "Ammo.NumberOfMagazines");
                orig_reload = readOrigReload(reg.ffd);
                orig_bolt = reflect.readOrigF32Path(reg.ffd, "FireLogic.BoltAction.BoltActionTime");
                orig_heat = reflect.readOrigF32Path(reg.ffd, "OverHeat.HeatPerBullet");
                orig_heat_drop = reflect.readOrigF32Path(reg.ffd, "OverHeat.HeatDropPerSecond");
                orig_heat_delay = reflect.readOrigF32Path(reg.ffd, "OverHeat.OverHeatDropDelay");
                orig_auto_repl = reflect.readOrigF32Path(reg.ffd, "Ammo.AutoReplenishDelay");
                orig_speed = readOrigSpeedMag(reg.ffd);
                orig_pellets = reflect.readOrigF32Path(reg.ffd, "Shot.NumberOfBulletsPerShell");
            }
            if (reg.sway != 0) {
                const rec = readOrigRecoil(reg.sway);
                orig_recoil_v = rec.vertical;
                orig_recoil_h = rec.horizontal;
                const sp = readOrigSpread(reg.sway);
                orig_spread_ads = sp.ads;
                orig_spread_hip = sp.hip;
                orig_spread_inc = sp.inc;
            }
            if (reg.proj != 0) {
                orig_grav = reflect.readOrigF32Path(reg.proj, "Gravity");
                orig_drag = reflect.readOrigF32Path(reg.proj, "Drag");
                orig_ttl = reflect.readOrigF32Path(reg.proj, "TimeToLive");
                orig_max_count = reflect.readOrigF32Path(reg.proj, "MaxCount");
                orig_veh_det_r = reflect.readOrigF32Path(reg.proj, "VehicleDetonationRadius");
                orig_instant_hit = reflect.readOrigBoolPath(reg.proj, "InstantHit");
                orig_bounce = reflect.readOrigF32Path(reg.proj, "CollisionSpeedMultiplier");
                orig_start_dmg = reflect.readOrigF32Path(reg.proj, "StartDamage");
                orig_end_dmg = reflect.readOrigF32Path(reg.proj, "EndDamage");
                orig_falloff_s = reflect.readOrigF32Path(reg.proj, "DamageFalloffStartDistance");
                orig_falloff_e = reflect.readOrigF32Path(reg.proj, "DamageFalloffEndDistance");
                orig_flame_r = reflect.readOrigF32Path(reg.proj, "ImpactFlame.ExclusiveRadius");
                orig_flame_ttl = reflect.readOrigF32Path(reg.proj, "ImpactFlame.TimeToLive");
                orig_flame_aoe_r = reflect.readOrigF32Path(reg.proj, "ImpactFlame.DamageOverTime.AoERadius");
                orig_flame_aoe_d = reflect.readOrigF32Path(reg.proj, "ImpactFlame.DamageOverTime.AoEDuration");
                orig_flame_dot = reflect.readOrigF32Path(reg.proj, "ImpactFlame.DamageOverTime.DamageOverTime.DoTTickDamage");
                orig_flare_range = reflect.readOrigF32Path(reg.proj, "FlareRange");
                orig_med_r = reflect.readOrigF32Path(reg.proj, "SupplyData.Healing.Radius") orelse
                    reflect.readOrigF32Path(reg.proj, "Healer.Radius");
                orig_med_spd = reflect.readOrigF32Path(reg.proj, "SupplyData.Healing.SupplyIncSpeed") orelse
                    reflect.readOrigF32Path(reg.proj, "Healer.HealthIncSpeed");
                orig_ammo_r = reflect.readOrigF32Path(reg.proj, "SupplyData.Ammo.Radius");
                orig_ammo_spd = reflect.readOrigF32Path(reg.proj, "SupplyData.Ammo.SupplyIncSpeed");
            }
            if (reg.expl != 0) {
                orig_br = reflect.readOrigF32Path(reg.expl, "BlastRadius");
                orig_bd = reflect.readOrigF32Path(reg.expl, "BlastDamage");
                orig_bi = reflect.readOrigF32Path(reg.expl, "BlastImpulse");
            }
            if (reg.custom_weapon != 0) {
                orig_flame_probe = reflect.readOrigF32Path(reg.custom_weapon, "FlameProbeInterval");
                orig_det_range = reflect.readOrigF32Path(reg.custom_weapon, "Range");
                orig_melee_imp = reflect.readOrigF32Path(reg.custom_weapon, "KillingBlowImpulse");
                orig_defib_cd = reflect.readOrigF32Path(reg.custom_weapon, "DefibActionCooldownTime");
                orig_defib_atk = reflect.readOrigF32Path(reg.custom_weapon, "AttackTime");
                orig_repair_rech = reflect.readOrigF32Path(reg.custom_weapon, "RechargeSpeed");
                orig_peri_range = reflect.readOrigF32Path(reg.custom_weapon, "Range");
                orig_peri_spot = reflect.readOrigF32Path(reg.custom_weapon, "TimeObjectIsSpotted");
            }
            if (reg.alt_ffd != 0) {
                orig_alt_rof = reflect.readOrigF32Path(reg.alt_ffd, "FireLogic.RateOfFire");
                orig_alt_mag = reflect.readOrigF32Path(reg.alt_ffd, "Ammo.MagazineCapacity");
                orig_alt_bolt = reflect.readOrigF32Path(reg.alt_ffd, "FireLogic.BoltAction.BoltActionTime");
                orig_alt_speed = readOrigSpeedMag(reg.alt_ffd);
            }
            if (has_alt) {
                if (orig_alt_rof == null) orig_alt_rof = readOrigAltModF32(reg, "RateOfFire");
                if (orig_alt_mag == null) orig_alt_mag = readOrigAltModF32(reg, "MagazineCapacity");
                if (orig_alt_bolt == null) orig_alt_bolt = readOrigAltModF32(reg, "AltBoltActionTime");
            }
            if (alt_proj_ptr != 0) {
                orig_alt_grav = reflect.readOrigF32Path(alt_proj_ptr, "Gravity");
                orig_alt_dmg = reflect.readOrigF32Path(alt_proj_ptr, "StartDamage");
            }
        }

        const has_expl = if (read_live_orig)
            (reg.expl != 0 and ((orig_bd orelse 0.0) > 0.01 or (orig_br orelse 0.0) > 0.5)) or
                reg.alt_expl != 0 or reg.secondary_expl != 0
        else
            reg.expl != 0 or reg.alt_expl != 0 or reg.secondary_expl != 0;
        const has_overheat = (orig_heat != null and orig_heat.? > 0.0) or
            std.ascii.findIgnoreCase(reg.proj_type.slice(), "Flame") != null;
        const has_bolt = orig_bolt != null and orig_bolt.? > 0.01;
        const has_impact_flame = orig_flame_r != null or
            std.ascii.findIgnoreCase(reg.proj_type.slice(), "Flame") != null;
        const has_flare = orig_flare_range != null or
            std.ascii.findIgnoreCase(reg.proj_type.slice(), "Flare") != null;
        const has_sway = if (read_live_orig)
            orig_recoil_v != null or orig_recoil_h != null or orig_spread_ads != null or orig_spread_hip != null
        else
            reg.sway != 0;

        j.raw("{\"id\":");
        j.str(reg.leaf.slice());
        j.raw(",\"family\":");
        j.str(reg.family.slice());
        j.raw(",\"path\":");
        j.str(reg.path.slice());
        j.raw(",\"custom_type\":");
        j.str(reg.custom_type.slice());
        j.raw(",\"proj_type\":");
        j.str(reg.proj_type.slice());
        j.raw(",\"alt_proj_type\":");
        j.str(reg.alt_proj_type.slice());
        j.raw(",\"clone\":");
        j.boolean(reg.is_clone_slot);
        j.raw(",\"mods\":");
        j.uint(reg.alt_mod_count);
        j.raw(",\"mod_groups\":");
        j.uint(reg.modifier_groups);
        j.raw(",\"shared_proj\":");
        j.uint(shared_proj);
        j.raw(",\"shared_expl\":");
        j.uint(shared_expl);
        j.raw(",\"caps\":{\"has_expl\":");
        j.boolean(has_expl);
        j.raw(",\"has_overheat\":");
        j.boolean(has_overheat);
        j.raw(",\"has_bolt\":");
        j.boolean(has_bolt);
        j.raw(",\"has_alt\":");
        j.boolean(has_alt);
        j.raw(",\"has_secondary_proj\":");
        j.boolean(reg.secondary_proj != 0);
        j.raw(",\"has_impact_flame\":");
        j.boolean(has_impact_flame);
        j.raw(",\"has_flare\":");
        j.boolean(has_flare);
        j.raw(",\"has_support_req\":");
        j.boolean(orig_support_req orelse false);
        j.raw(",\"has_sway\":");
        j.boolean(has_sway);
        j.raw("},\"orig\":{");

        var first_orig = true;
        j.optFloatField(&first_orig, "rof", orig_rof);
        j.optFloatField(&first_orig, "mag", orig_mag);
        j.optFloatField(&first_orig, "mags", orig_mags);
        j.optFloatField(&first_orig, "reload", orig_reload);
        j.optFloatField(&first_orig, "bolt_time", orig_bolt);
        j.optFloatField(&first_orig, "heat_per_bullet", orig_heat);
        j.optFloatField(&first_orig, "heat_drop", orig_heat_drop);
        j.optFloatField(&first_orig, "heat_delay", orig_heat_delay);
        j.optFloatField(&first_orig, "auto_replenish", orig_auto_repl);
        j.optFloatField(&first_orig, "recoil_v", orig_recoil_v);
        j.optFloatField(&first_orig, "recoil_h", orig_recoil_h);
        j.optFloatField(&first_orig, "spread_ads", orig_spread_ads);
        j.optFloatField(&first_orig, "spread_hip", orig_spread_hip);
        j.optFloatField(&first_orig, "spread_inc", orig_spread_inc);
        j.optFloatField(&first_orig, "speed", orig_speed);
        j.optFloatField(&first_orig, "gravity", orig_grav);
        j.optFloatField(&first_orig, "drag", orig_drag);
        j.optFloatField(&first_orig, "pellets", orig_pellets);
        j.optFloatField(&first_orig, "ttl", orig_ttl);
        j.optFloatField(&first_orig, "max_count", orig_max_count);
        j.optFloatField(&first_orig, "veh_det_radius", orig_veh_det_r);
        j.optBoolField(&first_orig, "instant_hit", orig_instant_hit);
        j.optFloatField(&first_orig, "bounce", orig_bounce);
        j.optFloatField(&first_orig, "blast_radius", orig_br);
        j.optFloatField(&first_orig, "blast_damage", orig_bd);
        j.optFloatField(&first_orig, "blast_impulse", orig_bi);
        j.optFloatField(&first_orig, "start_damage", orig_start_dmg);
        j.optFloatField(&first_orig, "end_damage", orig_end_dmg);
        j.optFloatField(&first_orig, "falloff_start", orig_falloff_s);
        j.optFloatField(&first_orig, "falloff_end", orig_falloff_e);
        j.optFloatField(&first_orig, "deploy_time", orig_deploy);
        j.optBoolField(&first_orig, "support_req", orig_support_req);
        j.optFloatField(&first_orig, "flame_radius", orig_flame_r);
        j.optFloatField(&first_orig, "flame_ttl", orig_flame_ttl);
        j.optFloatField(&first_orig, "flame_aoe_radius", orig_flame_aoe_r);
        j.optFloatField(&first_orig, "flame_aoe_dur", orig_flame_aoe_d);
        j.optFloatField(&first_orig, "flame_dot_dmg", orig_flame_dot);
        j.optFloatField(&first_orig, "flame_probe_interval", orig_flame_probe);
        j.optFloatField(&first_orig, "flare_range", orig_flare_range);
        j.optFloatField(&first_orig, "detonate_range", orig_det_range);
        j.optFloatField(&first_orig, "med_radius", orig_med_r);
        j.optFloatField(&first_orig, "med_speed", orig_med_spd);
        j.optFloatField(&first_orig, "ammo_radius", orig_ammo_r);
        j.optFloatField(&first_orig, "ammo_speed", orig_ammo_spd);
        j.optFloatField(&first_orig, "melee_impulse", orig_melee_imp);
        j.optFloatField(&first_orig, "defib_cd", orig_defib_cd);
        j.optFloatField(&first_orig, "defib_atk", orig_defib_atk);
        j.optFloatField(&first_orig, "repair_recharge", orig_repair_rech);
        j.optFloatField(&first_orig, "periscope_range", orig_peri_range);
        j.optFloatField(&first_orig, "periscope_spot_time", orig_peri_spot);
        j.optFloatField(&first_orig, "alt_rof", orig_alt_rof);
        j.optFloatField(&first_orig, "alt_mag", orig_alt_mag);
        j.optFloatField(&first_orig, "alt_bolt", orig_alt_bolt);
        j.optFloatField(&first_orig, "alt_speed", orig_alt_speed);
        j.optFloatField(&first_orig, "alt_gravity", orig_alt_grav);
        j.optFloatField(&first_orig, "alt_start_damage", orig_alt_dmg);
        j.raw("}}");
    }

    j.raw("],\"count\":");
    j.uint(exported_count);
    j.raw(",\"truncated\":");
    j.boolean(truncated);
    j.byte('}');
    if (j.overflow) return &.{};
    return j.buf[0..j.pos];
}

fn flushLiveWeaponsExport(now: u64, force: bool) void {
    if (isRemoteClientMode(now) or live_json_path[0] == 0 or live_json_tmp_path[0] == 0) return;
    if (!@atomicLoad(bool, &live_export_dirty, .acquire)) return;
    if (!force and now < live_export_next_ms) return;
    @atomicStore(bool, &live_export_dirty, false, .release);
    live_export_next_ms = now + 1500;

    const side: []const u8 = if (state.alpha_server) "server" else "solo";
    var payload_len: usize = 0;
    {
        w.AcquireSRWLockShared(&tuning_lock);
        defer w.ReleaseSRWLockShared(&tuning_lock);
        const out = formatLiveWeaponsJson(&live_json_buf, side, now, weapon_reg[0..weapon_reg_count], true);
        payload_len = out.len;
    }
    if (payload_len == 0) return;

    const h = w.CreateFileW(
        @ptrCast(&live_json_tmp_path),
        w.GENERIC_WRITE,
        w.FILE_SHARE_READ,
        null,
        w.CREATE_ALWAYS,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h == w.INVALID_HANDLE_VALUE) return;
    var written: w.DWORD = 0;
    const ok = w.WriteFile(h, live_json_buf[0..payload_len].ptr, @intCast(payload_len), &written, null) != 0 and
        written == payload_len;
    _ = w.CloseHandle(h);
    if (ok) {
        _ = w.MoveFileExW(@ptrCast(&live_json_tmp_path), @ptrCast(&live_json_path), w.MOVEFILE_REPLACE_EXISTING);
    }
}

inline fn currentClientLevel() Addr {
    const host = @atomicLoad(Addr, &client_host_base, .acquire);
    if (host == 0) return 0;
    const ctx = mem.spotPtr(host + 0x37f4758);
    return if (ctx != 0) mem.spotPtr(ctx + 0x30) else 0;
}

/// Synchronizes client-side world generation under `tuning_lock` (exclusive).
/// Ensures that whether `clientWeaponCreated` or `clientSyncThread` observes a map change first,
/// the old map's snapshots are cleared BEFORE any new-map weapon registers its stock values.
fn syncClientWorldLocked() ?Addr {
    if (!isRemoteClientMode(w.GetTickCount64())) return null;
    const level = currentClientLevel();
    if (level == @atomicLoad(Addr, &client_last_level, .acquire)) return null;
    @atomicStore(Addr, &client_last_level, level, .release);
    shadow.resetWorld();
    reflect.snapshots.resetWorld();
    weapon_reg_count = 0;
    tuning_applied_count = 0;
    rebuildRuleMapLocked();
    return level;
}

fn checkClientWorldChange() bool {
    if (!tuning_initialized or !isRemoteClientMode(w.GetTickCount64())) return false;
    if (currentClientLevel() == @atomicLoad(Addr, &client_last_level, .acquire)) return false;
    var changed_level: ?Addr = null;
    {
        w.AcquireSRWLockExclusive(&tuning_lock);
        defer w.ReleaseSRWLockExclusive(&tuning_lock);
        changed_level = syncClientWorldLocked();
    }
    if (changed_level) |lvl| {
        log.plog("test5 tuning client world_reset level=0x{x}", .{lvl});
        return true;
    }
    return false;
}

pub fn poll(now: u64, force: bool) void {
    if (!tuning_initialized or tuning_path[0] == 0) return;
    if (!force and now < tuning_next_poll) return;
    tuning_next_poll = now + 500;

    var attr: w.WIN32_FILE_ATTRIBUTE_DATA = .{};
    var cur_ft: w.FILETIME = .{};
    var exists = false;
    if (w.GetFileAttributesExW(@ptrCast(&tuning_path), w.GetFileExInfoStandard, &attr) != 0) {
        cur_ft = attr.ftLastWriteTime;
        exists = true;
    } else {
        const err = w.GetLastError();
        if (err != w.ERROR_FILE_NOT_FOUND and err != w.ERROR_PATH_NOT_FOUND) {
            // Transient I/O error: keep last good config & mtime so next poll retries.
            flushLiveWeaponsExport(now, force);
            return;
        }
    }

    const changed = force or (exists != tuning_file_present) or (exists and w.CompareFileTime(&cur_ft, &tuning_mtime) != 0);
    if (changed) {
        var next_cfg: TuningConfig = .{};
        var next_present = exists;
        if (exists) {
            switch (readTuningFile(@ptrCast(&tuning_path))) {
                .loaded => |cfg| next_cfg = cfg,
                .missing => {
                    next_present = false;
                    cur_ft = .{};
                },
                .io_error => {
                    // Transient read error: keep current config and retry on next poll.
                    flushLiveWeaponsExport(now, force);
                    return;
                },
            }
        }
        var client_reset_lvl: ?Addr = null;
        w.AcquireSRWLockExclusive(&tuning_lock);
        client_reset_lvl = syncClientWorldLocked();
        tuning_mtime = cur_ft;
        tuning_file_present = next_present;
        tuning_cfg = next_cfg;
        reapplyAllLocked();
        w.ReleaseSRWLockExclusive(&tuning_lock);
        if (client_reset_lvl) |lvl| {
            log.plog("test5 tuning client world_reset level=0x{x}", .{lvl});
        }
        @atomicStore(bool, &live_export_dirty, true, .release);
    }

    flushLiveWeaponsExport(now, force);
}

pub fn worldReset() void {
    if (!tuning_initialized) return;
    @atomicStore(Addr, &client_last_level, currentClientLevel(), .release);
    w.AcquireSRWLockExclusive(&tuning_lock);
    shadow.resetWorld();
    reflect.snapshots.resetWorld();
    weapon_reg_count = 0;
    tuning_applied_count = 0;
    rebuildRuleMapLocked();
    if (state.alpha_server) publishShm();
    w.ReleaseSRWLockExclusive(&tuning_lock);
    @atomicStore(bool, &live_export_dirty, true, .release);
    flushLiveWeaponsExport(w.GetTickCount64(), true);
}

fn discoverWeaponSubObjects(reg: *WeaponReg) void {
    var tbuf: [48]u8 = undefined;

    if (reg.proj != 0 and reg.proj_type.isEmpty()) {
        if (reflect.getObjectTypeName(reg.proj, &tbuf)) |tn| reg.proj_type.set(tn);
    }

    if (reg.ffd != 0 and reg.secondary_proj == 0) {
        const sp = mem.spotPtr(reg.ffd + 0xE8);
        if (sp != 0 and reflect.getObjectClassInfo(sp) != null) {
            reg.secondary_proj = sp;
            reg.secondary_expl = mem.spotPtr(sp + 0xB8);
        }
    }

    if (reg.sw_data != 0) {
        if (reg.custom_weapon == 0) {
            var cw = reflect.resolveClassPtr(reg.sw_data, "CustomWeaponType");
            if (cw == 0) {
                const raw_cw = mem.spotPtr(reg.sw_data + 0x98);
                if (raw_cw != 0 and reflect.getObjectClassInfo(raw_cw) != null) cw = raw_cw;
            }
            if (cw != 0) {
                reg.custom_weapon = cw;
                if (reflect.getObjectTypeName(cw, &tbuf)) |tn| reg.custom_type.set(tn);
            }
        }

        if (!reg.sub_scanned) {
            reg.sub_scanned = true;
            const mod_off: usize = reflect.findArrayFieldOffset(reg.sw_data, "WeaponModifierData") orelse 0x190;
            const mod_arr = mem.spotPtr(reg.sw_data + mod_off);
            if (mem.spotPrefixedCount(mod_arr, 1, 32)) |group_cnt| {
                reg.modifier_groups = @intCast(group_cnt);
                for (0..group_cnt) |gi| {
                    const elem = mod_arr + gi * 0x18;
                    const mods_arr = mem.spotPtr(elem + 0x10);
                    const mcnt = mem.spotPrefixedCount(mods_arr, 1, 32) orelse continue;
                    for (0..mcnt) |mi| {
                        const mod_ptr = mem.spotPtr(mods_arr + mi * 8);
                        const tname = reflect.getObjectTypeName(mod_ptr, &tbuf) orelse continue;
                        reg.addAltMod(mod_ptr);
                        if (std.ascii.eqlIgnoreCase(tname, "WeaponFiringDataModifier")) {
                            const aw = reflect.resolveClassPtr(mod_ptr, "WeaponFiring");
                            if (aw != 0) {
                                reg.alt_wfd = aw;
                                reg.alt_ffd = mem.spotPtr(aw + 0x10);
                                reg.alt_sway = mem.spotPtr(aw + 0x38);
                            }
                        } else if (std.ascii.eqlIgnoreCase(tname, "WeaponProjectileModifier")) {
                            const ap = reflect.resolveClassPtr(mod_ptr, "ProjectileData");
                            if (ap != 0) {
                                reg.alt_proj = ap;
                                reg.alt_expl = mem.spotPtr(ap + 0xB8);
                            }
                        }
                    }
                }
            }
            if (reg.alt_proj == 0 and reg.alt_ffd != 0) {
                const ap = mem.spotPtr(reg.alt_ffd + 0xE0);
                if (ap != 0 and reflect.getObjectClassInfo(ap) != null) {
                    reg.alt_proj = ap;
                    reg.alt_expl = mem.spotPtr(ap + 0xB8);
                }
            }
        }
    }

    if (reg.alt_proj_type.isEmpty()) {
        const ap = if (reg.alt_proj != 0) reg.alt_proj else reg.secondary_proj;
        if (ap != 0) {
            if (reflect.getObjectTypeName(ap, &tbuf)) |tn| reg.alt_proj_type.set(tn);
        }
    }
}

/// Register a weapon's live EBX DataContainers (deduplicated by `wfd` / `sw_data`).
/// If tuning is active, immediately applies matching EBX rules and updates the lock-free rule map.
pub fn registerWeapon(path_opt: ?[]const u8, unlock_asset: Addr, sw_data: Addr, wfd_in: Addr) void {
    registerWeaponSlot(path_opt, unlock_asset, sw_data, wfd_in, false);
}

pub fn registerWeaponSlot(path_opt: ?[]const u8, unlock_asset: Addr, sw_data: Addr, wfd_raw: Addr, is_clone_slot: bool) void {
    const wfd_in: Addr = if (shadow.isKnownShadowWfd(wfd_raw)) 0 else wfd_raw;
    if (!tuning_initialized or (wfd_in == 0 and sw_data == 0 and unlock_asset == 0)) return;

    // Fast path: check deduplication BEFORE issuing ReadProcessMemory calls for sub-objects or weapon names.
    const client_world_same = !isRemoteClientMode(w.GetTickCount64()) or
        currentClientLevel() == @atomicLoad(Addr, &client_last_level, .acquire);
    if (client_world_same and (wfd_in != 0 or sw_data != 0)) {
        w.AcquireSRWLockShared(&tuning_lock);
        for (weapon_reg[0..weapon_reg_count]) |*e| {
            if ((wfd_in != 0 and e.wfd == wfd_in) or (sw_data != 0 and e.sw_data == sw_data)) {
                const needs_enrich = (unlock_asset != 0 and e.unlock_asset == 0) or
                    (sw_data != 0 and (e.sw_data == 0 or !e.sub_scanned)) or
                    (wfd_in != 0 and e.wfd == 0) or
                    (is_clone_slot and !e.is_clone_slot);
                if (!needs_enrich) {
                    w.ReleaseSRWLockShared(&tuning_lock);
                    return;
                }
                break;
            }
        }
        w.ReleaseSRWLockShared(&tuning_lock);
    }

    const wfd: Addr = if (wfd_in != 0) wfd_in else if (sw_data != 0) mem.spotPtr(sw_data + 0x90) else 0;
    const ffd: Addr = if (wfd != 0) mem.spotPtr(wfd + 0x10) else 0;
    const sway: Addr = if (wfd != 0) mem.spotPtr(wfd + 0x38) else 0;
    const proj: Addr = if (ffd != 0) mem.spotPtr(ffd + 0xE0) else 0;
    const expl: Addr = if (proj != 0) mem.spotPtr(proj + 0xB8) else 0;

    var resolved_buf: [192]u8 = undefined;
    var resolved: ?[]const u8 = null;
    if (path_opt) |p| {
        if (p.len > 0) resolved = p;
    }
    if (resolved == null and unlock_asset != 0) {
        resolved = elites.eliteReadName(unlock_asset, &resolved_buf);
    }
    if (resolved == null and sw_data != 0) {
        const bp = mem.spotPtr(sw_data + 0x1D0);
        if (bp != 0) resolved = elites.eliteReadName(bp, &resolved_buf);
        if (resolved == null) {
            const dmg_name = mem.spotPtr(sw_data + 0x180);
            if (dmg_name != 0) resolved = mem.readGameString(dmg_name, &resolved_buf);
        }
    }
    const path_slice = resolved orelse return;
    if (path_slice.len == 0) return;

    var client_reset_lvl: ?Addr = null;
    {
        w.AcquireSRWLockExclusive(&tuning_lock);
        defer w.ReleaseSRWLockExclusive(&tuning_lock);

        client_reset_lvl = syncClientWorldLocked();

        var slot: ?*WeaponReg = null;
        var is_new = false;
        for (weapon_reg[0..weapon_reg_count]) |*e| {
            if ((wfd != 0 and e.wfd == wfd) or (sw_data != 0 and e.sw_data == sw_data)) {
                slot = e;
                break;
            }
        }
        if (slot == null) {
            if (weapon_reg_count >= MAX_REG) return;
            slot = &weapon_reg[weapon_reg_count];
            slot.?.* = .{};
            weapon_reg_count += 1;
            is_new = true;
        }
        const target = slot.?;
        if (is_new or (target.unlock_asset == 0 and unlock_asset != 0)) {
            target.path.set(path_slice);
            const parts = splitWeaponPath(target.path.slice());
            target.leaf.set(parts.leaf);
            target.family.set(parts.family);
        }
        if (unlock_asset != 0) target.unlock_asset = unlock_asset;
        if (sw_data != 0) target.sw_data = sw_data;
        if (wfd != 0) target.wfd = wfd;
        if (ffd != 0) target.ffd = ffd;
        if (sway != 0) target.sway = sway;
        if (proj != 0) target.proj = proj;
        if (expl != 0) target.expl = expl;
        if (is_clone_slot) target.is_clone_slot = true;

        discoverWeaponSubObjects(target);

        if (tuning_cfg.enabled) {
            tuning_applied_count += applyWeaponEbxLocked(&tuning_cfg, target);
            rebuildRuleMapLocked();
        }
        if (state.alpha_server) publishShm();
        @atomicStore(bool, &live_export_dirty, true, .release);
    }
    if (client_reset_lvl) |lvl| {
        log.plog("test5 tuning client world_reset level=0x{x}", .{lvl});
    }
}

/// Binds a live `WeaponFiring*` (`vtable 0x2dfbcc8`) on either Server or Client to the proper
/// Human/Bot Shadow Copy (or vanilla stock) and refreshes cached ROF/overheat/ammo state.
pub fn syncWeaponInstance(wf: Addr, sw_data: Addr, is_human: bool) void {
    if (!tuning_initialized or tuning_host == 0 or wf == 0) return;

    const ver = @atomicLoad(i32, &tuning_ver_local, .acquire);
    var orig_wfd: Addr = 0;
    var orig_ffd: Addr = 0;
    var orig_sway: Addr = 0;
    {
        w.AcquireSRWLockShared(&tuning_lock);
        defer w.ReleaseSRWLockShared(&tuning_lock);
        for (weapon_reg[0..weapon_reg_count]) |*e| {
            if (sw_data != 0 and e.sw_data == sw_data) {
                orig_wfd = e.wfd;
                orig_ffd = e.ffd;
                orig_sway = e.sway;
                break;
            }
        }
        if (orig_wfd != 0 and orig_ffd != 0 and
            shadow.isBindingUpToDate(wf, orig_wfd, orig_ffd, orig_sway, is_human, ver))
        {
            return;
        }
    }
    if (orig_wfd == 0 and sw_data != 0) {
        orig_wfd = mem.spotPtr(sw_data + 0x90);
        if (orig_wfd != 0) {
            orig_ffd = mem.spotPtr(orig_wfd + 0x10);
            orig_sway = mem.spotPtr(orig_wfd + 0x38);
        }
    }
    if (orig_wfd == 0 or orig_ffd == 0) return;

    const now = w.GetTickCount64();
    w.AcquireSRWLockExclusive(&tuning_lock);
    defer w.ReleaseSRWLockExclusive(&tuning_lock);
    shadow.syncWeaponFiring(tuning_host, wf, sw_data, orig_wfd, orig_ffd, orig_sway, is_human, ver, now);
}

/// Rebinds a standalone `GunSway*` (e.g. `ClientSoldierWeapon+0x4A38 -> +0x1D8`) for `is_human`.
fn syncStandaloneGunSway(gun_sway: Addr, sw_data: Addr, is_human: bool) void {
    if (!tuning_initialized or tuning_host == 0 or gun_sway == 0 or sw_data == 0) return;
    w.AcquireSRWLockShared(&tuning_lock);
    defer w.ReleaseSRWLockShared(&tuning_lock);
    for (weapon_reg[0..weapon_reg_count]) |*e| {
        if (e.sw_data == sw_data and e.wfd != 0 and e.sway != 0) {
            const target = shadow.resolveTarget(e.wfd, e.ffd, e.sway, is_human);
            shadow.bindGunSway(tuning_host, gun_sway, e.sway, target.sway);
            return;
        }
    }
}

/// Scans the local client player's `ClientSoldierWeaponsComponent+0x8A8..0x8B0` and binds every
/// `ClientSoldierWeapon`'s `m_predictedFiring (+0x4A48)`, `m_correctedFiring (+0x4A50)`, and
/// `ReplicatedFiring->GunSway (+0x4A38 -> +0x1D8)` to the Human Shadow Copy (Solo & Remote Client).
/// MUST only be called from Frostbite's main thread (`host+0x37fc180`) or a registered Frostbite
/// job thread (e.g. `a5Tick`): calling `0x6e3d60` from an external `CreateThread` triggers
/// `0x140b44930 -> 0x140b44280 -> 0x140b7ebf0` infinite recursion stack overflow!
pub fn syncLocalClientWeapons() void {
    if (!tuning_initialized or tuning_host == 0) return;
    const get_local = get_local_client_player orelse return;
    // Wait until Client::init (`0x140b39808`) has recorded `main_thread_id` at `host+0x37fc180`.
    if (mem.spotInt(tuning_host + 0x37fc180) == 0) return;
    const ctx = mem.spotPtr(tuning_host + 0x37f4758);
    if (ctx == 0 or mem.spotPtr(ctx + 0x30) == 0 or mem.spotPtr(ctx + 0x68) == 0) return;

    const local_player = get_local();
    if (local_player < 0x10000) return;
    // ClientPlayer::getControllable (0xb7a250): WeakPtr at +0x1D28 -> *p - 8
    const weak_holder = mem.spotPtr(local_player + 0x1D28);
    if (weak_holder < 0x10000) return;
    const inner = mem.spotPtr(weak_holder);
    if (inner < 0x10008) return;
    const soldier = inner - 8;

    const comp = mem.spotPtr(soldier + 0x698);
    if (comp == 0 or mem.spotPtr(comp) != tuning_host + 0x2c72958) return;
    var bounds: [2]Addr = .{ 0, 0 };
    if (!mem.spotRead(comp + 0x8A8, std.mem.asBytes(&bounds)) or
        bounds[0] == 0 or bounds[1] <= bounds[0] or
        ((bounds[1] - bounds[0]) % 8) != 0 or bounds[1] - bounds[0] > 64 * 8) return;

    const wcount: usize = (bounds[1] - bounds[0]) / 8;
    for (0..wcount) |i| {
        const csw = mem.spotPtr(bounds[0] + i * 8);
        if (csw == 0 or mem.spotPtr(csw) != tuning_host + 0x2c72710) continue;
        const sw_data = mem.spotPtr(csw + 0x30);
        if (sw_data == 0) continue;
        registerWeapon(null, 0, sw_data, 0);

        const wf_pred = mem.spotPtr(csw + 0x4A48);
        if (wf_pred != 0) syncWeaponInstance(wf_pred, sw_data, true);

        const wf_corr = mem.spotPtr(csw + 0x4A50);
        if (wf_corr != 0 and wf_corr != wf_pred) syncWeaponInstance(wf_corr, sw_data, true);

        const rep_firing = mem.spotPtr(csw + 0x4A38);
        if (rep_firing != 0) {
            const rep_sway = mem.spotPtr(rep_firing + 0x1D8);
            if (rep_sway != 0) syncStandaloneGunSway(rep_sway, sw_data, true);
        }
    }
}

// ---- Hot-Path Helpers (Zero ReadProcessMemory, Zero SRWLOCK, Zero String Compares) ----

inline fn fastIsHuman(player: Addr) bool {
    if (player < 0x10000) return false;
    if (!state.alpha_server) return player == priority.t5_human;
    const id = @as(*const u64, @ptrFromInt(player + 0x38)).*;
    return id != 0 and (id & ~@as(u64, 255)) != priority.T5_BOT_BASE;
}

inline fn fastWeakPlayer(weak_ptr: Addr) Addr {
    if (weak_ptr < 0x10000) return 0;
    const holder = @as(*const Addr, @ptrFromInt(weak_ptr + 8)).*;
    if (holder < 0x10000) return 0;
    const inner = @as(*const Addr, @ptrFromInt(holder)).*;
    return if (inner >= 0x10008) inner - 8 else 0;
}

/// Called from `rules.t5Damage` (`a5Hit`) when `ActiveBit.DAMAGE` is set.
/// Returns additional per-weapon / human-vs-bot multiplier (`1.0` if unaffected).
pub fn damageMult(hit: [*]const u8, attacker: Addr, attacker_is_human: bool) f32 {
    if (!isDamageActive()) return 1.0;
    var key1: Addr = 0;
    @memcpy(std.mem.asBytes(&key1), hit[0xB8 .. 0xB8 + 8]);
    var key2: Addr = 0;
    if (attacker >= 0x10000) {
        const soldier = @as(*const Addr, @ptrFromInt(attacker + 0x1D18)).*;
        if (soldier >= 0x10000) {
            if (sight.a5_held_opt) |held_fn| {
                const held = held_fn(soldier);
                if (held >= 0x10000) key2 = @as(*const Addr, @ptrFromInt(held + 0x30)).*;
            }
        }
    }
    const cm = ruleMapLookup(key1, key2);
    return if (attacker_is_human) cm.dmg_h else cm.dmg_b;
}

/// Called from `sight.detonate` (`0xD2E4D9`) to capture explosion ownership before `0xD2E697`.
pub fn captureExplosion(entity: Addr, owner_weak: Addr, unlock_asset: Addr) void {
    exp_ctx = .{
        .entity = entity,
        .owner_player = fastWeakPlayer(owner_weak),
        .unlock_asset = unlock_asset,
    };
}

/// Hook at `0xD2E697` wrapping `ServerExplosionEntity::detonate` (`0xD31DF0`).
/// Isolates Human vs Bot & per-weapon explosion radius/damage/impulse via 16-byte aligned stack copy.
pub fn detonateExec(entity: Addr) callconv(.c) void {
    const orig_fn = orig_detonate orelse return;
    if ((@atomicLoad(u32, &active_mask, .acquire) & ActiveBit.EXPLOSION) == 0 or entity < 0x10000) {
        orig_fn(entity);
        return;
    }

    var owner: Addr = 0;
    var unlock: Addr = 0;
    if (exp_ctx.entity == entity) {
        owner = exp_ctx.owner_player;
        unlock = exp_ctx.unlock_asset;
        exp_ctx.entity = 0;
    }

    const data_slot: *Addr = @ptrFromInt(entity + 0x28);
    const orig_data = data_slot.*;
    if (orig_data < 0x10000) {
        orig_fn(entity);
        return;
    }

    const is_human = owner != 0 and fastIsHuman(owner);
    const cm = ruleMapLookup(unlock, orig_data);
    const br = if (is_human) cm.br_h else cm.br_b;
    const bd = if (is_human) cm.bd_h else cm.bd_b;
    const bi = if (is_human) cm.bi_h else cm.bi_b;

    if (protocol.nearOne(br) and protocol.nearOne(bd) and protocol.nearOne(bi)) {
        orig_fn(entity);
        return;
    }

    var copy: [0xE0]u8 align(16) = undefined;
    const src: [*]const u8 = @ptrFromInt(orig_data);
    @memcpy(&copy, src[0..0xE0]);

    const scaleAt = struct {
        inline fn apply(buf: *[0xE0]u8, off: usize, mult: f32) void {
            var v: f32 = undefined;
            @memcpy(std.mem.asBytes(&v), buf[off .. off + 4]);
            if (std.math.isFinite(v)) {
                v *= mult;
                if (std.math.isFinite(v)) @memcpy(buf[off .. off + 4], std.mem.asBytes(&v));
            }
        }
    }.apply;

    if (!protocol.nearOne(br)) {
        scaleAt(&copy, 0x9C, br); // InnerBlastRadius
        scaleAt(&copy, 0xA4, br); // BlastRadius
        scaleAt(&copy, 0xB0, br); // ShockwaveRadius
    }
    if (!protocol.nearOne(bd)) {
        scaleAt(&copy, 0xA0, bd); // BlastDamage
        scaleAt(&copy, 0xAC, bd); // ShockwaveDamage
    }
    if (!protocol.nearOne(bi)) {
        scaleAt(&copy, 0xA8, bi); // BlastImpulse
        scaleAt(&copy, 0xB4, bi); // ShockwaveImpulse
    }

    data_slot.* = @intFromPtr(&copy);
    defer data_slot.* = orig_data;
    orig_fn(entity);
}

// ---- Client-Side Registration & Local Dual-Launch Sync (`ALPHA_CLIENT` & Solo) ----

fn clientWeaponCreated(_: Addr, sw_data: Addr) callconv(.c) void {
    if (!tuning_initialized or sw_data == 0) return;
    registerWeapon(null, 0, sw_data, 0);
}

pub fn installClientWeaponHook(host: Addr) bool {
    if (client_weapon_ready) return true;
    const expect = "\x48\x8d\x05\xd9\x89\x8a\x01\x48\x89\x03";
    if (!mem.spotBytes(host + 0x13c9d30, expect)) return false;
    var hooks = [_]mem.GameplayHook{.{
        .rva = 0x13c9d30,
        .len = 10,
        .expect = expect,
        .veneer = mem.veneer("a5_client_weapon"),
        .fn_addr = @intFromPtr(&clientWeaponCreated),
        .continuation = .{ 0x13c9d3a, 0x2c72710, 0 },
    }};
    const ok = mem.gameplayInstall(host, 1, &hooks, "alpha5 client weapon");
    client_weapon_ready = ok;
    return ok;
}

fn closeClientPanelView() void {
    if (client_panel_view) |pv| {
        _ = w.UnmapViewOfFile(@ptrCast(pv));
        client_panel_view = null;
        client_last_shm_ver = -1;
    }
}

/// Runs directly on Frostbite's Client main thread via `Main::updateClient` (`0x2f14fe`),
/// throttled to 250ms. Zero extra threads, zero cross-thread UAF with `ClientSoldierWeapon`,
/// and passes `0x140b44930`'s `GetCurrentThreadId() == main_thread_id` check cleanly.
fn clientFrameStep(now: u64) void {
    if (!client_tick_logged) {
        client_tick_logged = true;
        log.plog("alpha5 client tuning tick active tid={d} alpha_client={d}", .{
            w.GetCurrentThreadId(),
            @intFromBool(state.alpha_client),
        });
    }

    const host = tuning_host;
    if (host == 0) return;
    const ctx = mem.spotPtr(host + 0x37f4758);
    if (ctx == 0 or mem.spotPtr(ctx + 0x30) == 0 or mem.spotPtr(ctx + 0x68) == 0) {
        // Still booting or mid-loading screen; clear remote edge so joining triggers a fresh poll.
        client_was_remote = false;
        return;
    }

    if (!isRemoteClientMode(now)) {
        // Local solo/menu server (`a5Tick`) owns tuning polling & world resets right now.
        // Release any prior dedicated-server SHM mapping so the next match opens the fresh file.
        closeClientPanelView();
        client_was_remote = false;
        return;
    }

    // Synchronize client map change (coordinated with `clientWeaponCreated` via `client_last_level`).
    if (checkClientWorldChange()) {
        // Reopen SHM on level transitions in case the dedicated server restarted.
        closeClientPanelView();
    }

    if (client_panel_view == null and now >= client_next_shm_open_ms) {
        client_next_shm_open_ms = now + 500;
        if (server.panelPath()) |spath| {
            const disk = w.CreateFileW(
                spath,
                w.GENERIC_READ,
                w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
                null,
                w.OPEN_EXISTING,
                w.FILE_ATTRIBUTE_NORMAL,
                null,
            );
            if (disk != w.INVALID_HANDLE_VALUE) {
                const map = w.CreateFileMappingW(disk, null, w.PAGE_READONLY, 0, shm.SHM_SIZE, null);
                _ = w.CloseHandle(disk);
                if (map) |m| {
                    if (w.MapViewOfFile(m, w.FILE_MAP_READ, 0, 0, shm.SHM_SIZE)) |v| {
                        client_panel_view = @ptrCast(@alignCast(v));
                    }
                    _ = w.CloseHandle(m);
                }
            }
        }
    }

    var force = !client_was_remote;
    client_was_remote = true;
    if (client_panel_view) |p| {
        if (@atomicLoad(u32, &p.signature, .acquire) == shm.SHM_SIGNATURE) {
            const ver = @atomicLoad(i32, &p.tuning_version, .acquire);
            if (ver != client_last_shm_ver) {
                client_last_shm_ver = ver;
                force = true;
            }
        }
    }
    poll(now, force);

    // Strictly verify we are on Frostbite's recorded main thread before calling `0x6e3d60`.
    const main_tid: u32 = @bitCast(mem.spotInt(host + 0x37fc180));
    if (main_tid != 0 and w.GetCurrentThreadId() == main_tid) {
        syncLocalClientWeapons();
    }
}

fn clientFrameTick() callconv(.c) Addr {
    const now = w.GetTickCount64();
    if (tuning_initialized and now >= client_next_sync_ms) {
        client_next_sync_ms = now + 250;
        clientFrameStep(now);
    }
    return if (orig_client_tick_get) |f| f() else tuning_host + 0x347a488;
}

pub fn installClientTickHook(host: Addr) bool {
    if (client_tick_ready) return true;
    const expect = "\xe8\x1d\x97\x02\x00";
    if (!mem.spotBytes(host + 0x2f14fe, expect) or
        !mem.spotBytes(host + 0x31ac20, "\x48\x8d\x05\x61\xf8\x15\x03\xc3"))
    {
        return false;
    }
    orig_client_tick_get = @ptrFromInt(host + 0x31ac20);
    var hooks = [_]mem.GameplayHook{.{
        .rva = 0x2f14fe,
        .len = 5,
        .expect = expect,
        .veneer = mem.veneer("p1_call"),
        .fn_addr = @intFromPtr(&clientFrameTick),
        .continuation = .{ 0x2f1503, 0, 0 },
    }};
    const ok = mem.gameplayInstall(host, 1, &hooks, "alpha5 client tick");
    client_tick_ready = ok;
    return ok;
}

/// Installs the client weapon hook and client main-thread frame tick hook (safe to call once per non-server process).
pub fn startClientSync(host: Addr) void {
    init(host);
    @atomicStore(Addr, &client_host_base, host, .release);
    @atomicStore(Addr, &client_last_level, currentClientLevel(), .release);
    const hooked = installClientWeaponHook(host);
    const ticked = installClientTickHook(host);
    log.plog("alpha5 client tuning ready weapon_hook={d} tick_hook={d}", .{
        @intFromBool(hooked),
        @intFromBool(ticked),
    });
}

pub fn clientStart(host: Addr) void {
    startClientSync(host);
}

// ---- Host Unit Tests ----

test "splitWeaponPath and weaponMatchRank precedence + U_ normalization" {
    const p1 = splitWeaponPath("Gameplay/Weapons/SMGs/MP18/U_MP18_Factory");
    try std.testing.expectEqualStrings("U_MP18_Factory", p1.leaf);
    try std.testing.expectEqualStrings("MP18", p1.family);

    const p2 = splitWeaponPath("Gameplay/Weapons/SMGs/MP18/MP18_Factory");
    try std.testing.expectEqualStrings("MP18_Factory", p2.leaf);
    try std.testing.expectEqualStrings("MP18", p2.family);

    try std.testing.expectEqual(@as(u8, 3), weaponMatchRank(p1.leaf, p1.family, "U_MP18_Factory"));
    try std.testing.expectEqual(@as(u8, 3), weaponMatchRank(p2.leaf, p2.family, "U_MP18_Factory"));
    try std.testing.expectEqual(@as(u8, 3), weaponMatchRank(p1.leaf, p1.family, "MP18_Factory"));
    try std.testing.expectEqual(@as(u8, 3), weaponMatchRank("BrowningM1917_Suppression", "BrowningM1917", "U_BrowningM1917_Wep_Suppression"));
    try std.testing.expectEqual(@as(u8, 2), weaponMatchRank(p1.leaf, p1.family, "MP18"));
    try std.testing.expectEqual(@as(u8, 1), weaponMatchRank(p1.leaf, p1.family, "*"));
    try std.testing.expectEqual(@as(u8, 0), weaponMatchRank(p1.leaf, p1.family, "Hellriegel"));
}

test "parseTuningConfig parses global, weapon, and field rules cleanly with clamping" {
    const sample =
        "\xEF\xBB\xBF# comment\n" ++
        "version=1\n" ++
        "enabled=1\n" ++
        "global.damage_human=2.5\n" ++
        "global.damage_bot=0.5\n" ++
        "global.blast_radius_human=3.0\n" ++
        "global.rof_mult=1.4\n" ++
        "weapon|U_MP18_Factory|human_only|3|1|2|1|1.5|1|4|1|1.5|2|0.5|0.2|0.3|0.4|1.8|0.5|0.1\n" ++
        "field|*|FiringFunctionData|Ammo.MagazineCapacity|mul|2.0\n" ++
        "field|MP18|BulletEntityData|Gravity|set|-4.9\n";

    const cfg = parseTuningConfig(sample);
    try std.testing.expect(cfg.enabled);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), cfg.global_combat.dmg_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), cfg.global_combat.dmg_b, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), cfg.global_combat.br_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.4), cfg.global_ebx.rof, 0.0001);

    try std.testing.expectEqual(@as(usize, 1), cfg.weapon_count);
    const w0 = cfg.weapons[0];
    try std.testing.expectEqualStrings("U_MP18_Factory", w0.target.slice());
    try std.testing.expectEqual(protocol.TuningApplyTo.human_only, w0.apply_to);
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), w0.combat.dmg_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 4.0), w0.combat.bi_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), w0.ebx.drag, 0.0001);

    try std.testing.expectEqual(@as(usize, 2), cfg.field_count);
    try std.testing.expectEqual(protocol.TuningRoot.firing_function_data, cfg.fields[0].root_obj);
    try std.testing.expectEqual(protocol.TuningFieldOp.mul, cfg.fields[0].op);
    try std.testing.expectEqual(protocol.TuningRoot.bullet_entity_data, cfg.fields[1].root_obj);
    try std.testing.expectEqual(protocol.TuningFieldOp.set, cfg.fields[1].op);
    try std.testing.expectApproxEqAbs(@as(f64, -4.9), cfg.fields[1].value, 0.0001);

    const mask = cfg.activeMask();
    try std.testing.expect((mask & ActiveBit.DAMAGE) != 0);
    try std.testing.expect((mask & ActiveBit.EXPLOSION) != 0);
    try std.testing.expect((mask & ActiveBit.EBX) != 0);
    try std.testing.expect((mask & ActiveBit.FIELDS) != 0);

    // Phase 2 v2 26-column split & global.weapon_apply_to parsing
    const v2_sample =
        "version=2\n" ++
        "enabled=1\n" ++
        "global.weapon_apply_to=human_only\n" ++
        "global.rof_mult=1.25\n" ++
        "global.mag_mult_bot=0.5\n" ++
        "weapon|U_MP18_Factory|split|1|1|1|1|1|1|1|1|2|3|0.5|0.4|0.2|0.3|1|1|1|0.6|0.8|1.5|1.2|1.8|1.4\n" ++
        "weapon|U_LewisGun_LowWeight|bot_only|1|1|1|1|1|1|1|1|0.7|0.5|1.3|1|1|1|1|1|1\n";
    const cfg2 = parseTuningConfig(v2_sample);
    try std.testing.expectEqual(protocol.TuningApplyTo.human_only, cfg2.global_weapon_apply_to);
    try std.testing.expectEqual(@as(usize, 2), cfg2.weapon_count);

    var reg_mp18: WeaponReg = .{};
    reg_mp18.leaf.set("U_MP18_Factory");
    reg_mp18.family.set("MP18");
    const sides_mp18 = computeWeaponShadowSides(&cfg2, &reg_mp18);
    try std.testing.expect(sides_mp18.isSplit());
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), sides_mp18.human.rof, 0.0001); // 1.25 * 2
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), sides_mp18.human.mag, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), sides_mp18.human.recoil, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), sides_mp18.bot.rof, 0.0001); // global human_only -> bot gets 1.0 * 0.6
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), sides_mp18.bot.mag, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.8), sides_mp18.bot.recoil, 0.0001);

    // Legacy 20-col bot_only rule copies primary 6 channels to bot_ebx automatically
    var reg_lewis: WeaponReg = .{};
    reg_lewis.leaf.set("U_LewisGun_LowWeight");
    reg_lewis.family.set("LewisGun");
    const sides_lewis = computeWeaponShadowSides(&cfg2, &reg_lewis);
    try std.testing.expect(sides_lewis.isSplit());
    try std.testing.expectApproxEqAbs(@as(f32, 1.25), sides_lewis.human.rof, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), sides_lewis.human.mag, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), sides_lewis.bot.rof, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), sides_lewis.bot.mag, 0.0001);
}

test "formatLiveWeaponsJson emits valid JSON with shared asset counts and modifier metadata" {
    var regs: [2]WeaponReg = .{ .{}, .{} };
    regs[0].path.set("Gameplay/Weapons/Gadgets/FlameThrower/U_FlameThrower");
    regs[0].leaf.set("U_FlameThrower");
    regs[0].family.set("FlameThrower");
    regs[0].custom_type.set("FlameThrowerWeaponData");
    regs[0].proj_type.set("FlameProjectileEntityData");
    regs[0].proj = 0x1000;
    regs[0].custom_weapon = 0x2000;

    regs[1].path.set("Gameplay/Weapons/LMGs/BurtonLMR/U_WinchesterBurton_Wep_Trench");
    regs[1].leaf.set("U_WinchesterBurton_Wep_Trench");
    regs[1].family.set("BurtonLMR");
    regs[1].proj_type.set("BulletEntityData");
    regs[1].alt_proj_type.set("BulletEntityData");
    regs[1].proj = 0x1000;
    regs[1].alt_proj = 0x3000;
    regs[1].modifier_groups = 1;
    regs[1].addAltMod(0x4000);
    regs[1].addAltMod(0x4000); // dedup check
    regs[1].addAltMod(0x5000);

    try std.testing.expectEqual(@as(u8, 2), regs[1].alt_mod_count);
    try std.testing.expectEqual(@as(Addr, 0x2000), regs[0].rootObj(.custom_weapon_data));
    try std.testing.expectEqual(@as(Addr, 0x3000), regs[1].rootObj(.alt_projectile_data));

    var buf: [4096]u8 = undefined;
    const json_str = formatLiveWeaponsJson(&buf, "server", 42000, &regs, false);
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, json_str, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    try std.testing.expect(root.get("available").?.bool);
    try std.testing.expectEqual(@as(i64, 2), root.get("count").?.integer);
    const arr = root.get("weapons").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), arr.len);
    try std.testing.expectEqualStrings("U_FlameThrower", arr[0].object.get("id").?.string);
    try std.testing.expectEqual(@as(i64, 2), arr[0].object.get("shared_proj").?.integer);
    try std.testing.expect(arr[0].object.get("caps").?.object.get("has_impact_flame").?.bool);
    try std.testing.expect(arr[1].object.get("caps").?.object.get("has_alt").?.bool);
    try std.testing.expectEqual(@as(i64, 2), arr[1].object.get("mods").?.integer);
    try std.testing.expect(!root.get("truncated").?.bool);

    // Shared boolean semantics with panel (`enabled=true` and `enabled=2`).
    try std.testing.expect(parseTuningConfig("enabled=true\n").enabled);
    try std.testing.expect(parseTuningConfig("enabled=2\n").enabled);
    try std.testing.expect(!parseTuningConfig("enabled=false\n").enabled);

    // Small buffer truncation: count matches actual exported array length and JSON remains valid.
    var small_buf: [1400]u8 = undefined;
    const trunc_str = formatLiveWeaponsJson(&small_buf, "server", 42000, &regs, false);
    const trunc_parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, trunc_str, .{});
    defer trunc_parsed.deinit();
    const troot = trunc_parsed.value.object;
    try std.testing.expect(troot.get("truncated").?.bool);
    try std.testing.expectEqual(
        @as(i64, @intCast(troot.get("weapons").?.array.items.len)),
        troot.get("count").?.integer,
    );

    // Tiny overflow buffer returns empty slice instead of broken JSON.
    var tiny_buf: [32]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), formatLiveWeaponsJson(&tiny_buf, "server", 1, &regs, false).len);
}
