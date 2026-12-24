//! Phase 1 Runtime Numerical Tuning Engine for `bf1_no_drm.exe` (build 5161504).
//!
//! Features:
//! - Per-weapon (variant or family) and global tuning hot-reloaded from `<game_dir>/bf1bot_tuning.cfg`
//! - Human vs Bot isolated Damage (`a5Hit`) & Explosion radius/damage/impulse (`ServerExplosionEntity::detonate`)
//! - Arbitrary Frostbite `fb::TypeInfo` field overrides with automatic original-value backup & instant lossless restore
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
const Addr = mem.Addr;

pub const MAX_REG: usize = 512;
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
    global_combat: protocol.CombatMults = .{},
    global_ebx: protocol.EbxMults = .{},
    weapons: [protocol.TUNING_MAX_WEAPONS]WeaponRule = @splat(.{}),
    weapon_count: usize = 0,
    fields: [protocol.TUNING_MAX_FIELDS]FieldRule = @splat(.{}),
    field_count: usize = 0,

    pub fn activeMask(self: *const TuningConfig) u32 {
        if (!self.enabled) return 0;
        var mask: u32 = 0;
        if (self.global_combat.hasDamage()) mask |= ActiveBit.DAMAGE;
        if (self.global_combat.hasExplosion()) mask |= ActiveBit.EXPLOSION;
        if (self.global_ebx.anyActive()) mask |= ActiveBit.EBX;
        for (self.weapons[0..self.weapon_count]) |*r| {
            if (r.combat.hasDamage()) mask |= ActiveBit.DAMAGE;
            if (r.combat.hasExplosion()) mask |= ActiveBit.EXPLOSION;
            if (r.ebx.anyActive()) mask |= ActiveBit.EBX;
        }
        if (self.field_count > 0) mask |= ActiveBit.FIELDS;
        return mask;
    }
};

pub const WeaponReg = struct {
    path: FixedStr(192) = .{},
    leaf: FixedStr(64) = .{},
    family: FixedStr(64) = .{},
    unlock_asset: Addr = 0,
    sw_data: Addr = 0,
    wfd: Addr = 0,
    ffd: Addr = 0,
    sway: Addr = 0,
    proj: Addr = 0,
    expl: Addr = 0,

    pub fn rootObj(self: *const WeaponReg, root: protocol.TuningRoot) Addr {
        return switch (root) {
            .weapon_firing_data => self.wfd,
            .firing_function_data => self.ffd,
            .gun_sway_data => self.sway,
            .bullet_entity_data => self.proj,
            .explosion_entity_data => self.expl,
            .soldier_weapon_data => self.sw_data,
        };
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
var tuning_mtime: w.FILETIME = .{};
var tuning_next_poll: u64 = 0;
var tuning_initialized: bool = false;
var tuning_cfg: TuningConfig = std.mem.zeroes(TuningConfig);
var weapon_reg: [MAX_REG]WeaponReg = @splat(.{});
var weapon_reg_count: usize = 0;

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

/// Returns match specificity: `0` = no match, `1` = wildcard `"*"`, `2` = family match, `3` = exact variant match.
/// Normalizes `"U_"` prefixes so client `SoldierWeaponBlueprint` names (`MP18_Factory`) match `U_MP18_Factory`.
pub fn weaponMatchRank(leaf: []const u8, family: []const u8, target: []const u8) u8 {
    if (target.len == 0) return 0;
    if (std.mem.eql(u8, target, "*")) return 1;
    if (leaf.len > 0) {
        if (std.ascii.eqlIgnoreCase(leaf, target)) return 3;
        if (target.len > 2 and std.ascii.startsWithIgnoreCase(target, "U_") and
            std.ascii.eqlIgnoreCase(leaf, target[2..])) return 3;
        if (leaf.len > 2 and std.ascii.startsWithIgnoreCase(leaf, "U_") and
            std.ascii.eqlIgnoreCase(leaf[2..], target)) return 3;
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

/// Pure-Zig parser for `bf1bot_tuning.cfg`. Missing/empty input yields disabled defaults.
pub fn parseTuningConfig(raw_in: []const u8) TuningConfig {
    var out: TuningConfig = .{};
    var data = raw_in;
    if (data.len >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF) {
        data = data[3..];
    }

    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;

        if (std.mem.startsWith(u8, line, "weapon|")) {
            if (out.weapon_count >= protocol.TUNING_MAX_WEAPONS) continue;
            var cols: [24][]const u8 = undefined;
            var nc: usize = 0;
            var it = std.mem.splitScalar(u8, line, '|');
            while (it.next()) |col| {
                if (nc >= cols.len) break;
                cols[nc] = col;
                nc += 1;
            }
            if (nc < 20 or cols[1].len == 0) continue;
            var rule: WeaponRule = .{
                .combat = .{},
                .ebx = .{},
            };
            rule.target.set(cols[1]);
            rule.apply_to = protocol.TuningApplyTo.parse(cols[2]);
            for (protocol.TUNING_CHANNELS, 0..) |ch, idx| {
                const v = parseFloatClamped(cols[3 + idx], ch.min, ch.max);
                setChannelValue(&rule.combat, &rule.ebx, idx, v);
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
            out.enabled = (std.fmt.parseInt(i32, v, 10) catch 0) != 0;
        } else if (std.ascii.startsWithIgnoreCase(k, "global.")) {
            const gk = k[7..];
            for (protocol.TUNING_CHANNELS, 0..) |ch, idx| {
                if (std.ascii.eqlIgnoreCase(gk, ch.global_key)) {
                    setChannelValue(&out.global_combat, &out.global_ebx, idx, parseFloatClamped(v, ch.min, ch.max));
                    break;
                }
            }
        }
    }
    return out;
}

fn computeWeaponCombat(cfg: *const TuningConfig, reg: *const WeaponReg) protocol.CombatMults {
    var best: ?*const WeaponRule = null;
    var best_rank: u8 = 0;
    for (cfg.weapons[0..cfg.weapon_count]) |*r| {
        const rank = weaponMatchRank(reg.leaf.slice(), reg.family.slice(), r.target.slice());
        if (rank > best_rank) {
            best_rank = rank;
            best = r;
        }
    }
    return if (best) |b| cfg.global_combat.mul(b.combat) else cfg.global_combat;
}

fn computeWeaponEbx(cfg: *const TuningConfig, reg: *const WeaponReg) protocol.EbxMults {
    var best: ?*const WeaponRule = null;
    var best_rank: u8 = 0;
    for (cfg.weapons[0..cfg.weapon_count]) |*r| {
        const rank = weaponMatchRank(reg.leaf.slice(), reg.family.slice(), r.target.slice());
        if (rank > best_rank) {
            best_rank = rank;
            best = r;
        }
    }
    return if (best) |b| cfg.global_ebx.mul(b.ebx) else cfg.global_ebx;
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
        }
    }
    @atomicStore(i32, &rule_map_idx, @intCast(next_idx), .release);
}

fn ruleMapLookup(key1: Addr, key2: Addr) protocol.CombatMults {
    const idx: usize = @intCast(@atomicLoad(i32, &rule_map_idx, .acquire) & 1);
    return rule_maps[idx].lookup(key1, key2);
}

const RECOIL_PATHS = [_][]const u8{
    "FirstShotRecoilMultiplier",
    "Stand.NoZoom.Recoil.RecoilAmplitudeMax",
    "Stand.NoZoom.Recoil.RecoilAmplitudeIncPerShot",
    "Stand.NoZoom.Recoil.HorizontalRecoilAmplitudeIncPerShotMin",
    "Stand.NoZoom.Recoil.HorizontalRecoilAmplitudeIncPerShotMax",
    "Stand.NoZoom.Recoil.HorizontalRecoilAmplitudeMax",
    "Stand.Zoom.Recoil.RecoilAmplitudeMax",
    "Stand.Zoom.Recoil.RecoilAmplitudeIncPerShot",
    "Stand.Zoom.Recoil.HorizontalRecoilAmplitudeIncPerShotMin",
    "Stand.Zoom.Recoil.HorizontalRecoilAmplitudeIncPerShotMax",
    "Stand.Zoom.Recoil.HorizontalRecoilAmplitudeMax",
    "Crouch.NoZoom.Recoil.RecoilAmplitudeMax",
    "Crouch.NoZoom.Recoil.RecoilAmplitudeIncPerShot",
    "Crouch.Zoom.Recoil.RecoilAmplitudeMax",
    "Crouch.Zoom.Recoil.RecoilAmplitudeIncPerShot",
    "Prone.NoZoom.Recoil.RecoilAmplitudeMax",
    "Prone.NoZoom.Recoil.RecoilAmplitudeIncPerShot",
    "Prone.Zoom.Recoil.RecoilAmplitudeMax",
    "Prone.Zoom.Recoil.RecoilAmplitudeIncPerShot",
};

const SPREAD_PATHS = [_][]const u8{
    "FirstShotNoZoomDispersionMultiplier",
    "FirstShotZoomDispersionMultiplier",
    "Stand.NoZoom.BaseValue.MinAngle",
    "Stand.NoZoom.BaseValue.MaxAngle",
    "Stand.NoZoom.BaseValue.IncreasePerShot",
    "Stand.NoZoom.Moving.MinAngle",
    "Stand.NoZoom.Moving.MaxAngle",
    "Stand.NoZoom.Moving.IncreasePerShot",
    "Stand.Zoom.BaseValue.MinAngle",
    "Stand.Zoom.BaseValue.MaxAngle",
    "Stand.Zoom.BaseValue.IncreasePerShot",
    "Stand.Zoom.Moving.MinAngle",
    "Stand.Zoom.Moving.MaxAngle",
    "Stand.Zoom.Moving.IncreasePerShot",
    "Crouch.NoZoom.BaseValue.MinAngle",
    "Crouch.NoZoom.BaseValue.MaxAngle",
    "Crouch.NoZoom.BaseValue.IncreasePerShot",
    "Crouch.Zoom.BaseValue.MinAngle",
    "Crouch.Zoom.BaseValue.MaxAngle",
    "Crouch.Zoom.BaseValue.IncreasePerShot",
    "Prone.NoZoom.BaseValue.MinAngle",
    "Prone.NoZoom.BaseValue.MaxAngle",
    "Prone.NoZoom.BaseValue.IncreasePerShot",
    "Prone.Zoom.BaseValue.MinAngle",
    "Prone.Zoom.BaseValue.MaxAngle",
    "Prone.Zoom.BaseValue.IncreasePerShot",
};

fn applyWeaponEbxLocked(cfg: *const TuningConfig, reg: *const WeaponReg) u32 {
    if (!cfg.enabled) return 0;
    var applied: u32 = 0;
    const ebx = computeWeaponEbx(cfg, reg);

    if (reg.ffd != 0) {
        if (!protocol.nearOne(ebx.rof)) {
            if (reflect.patchPath(reg.ffd, "FireLogic.RateOfFire", true, ebx.rof)) applied += 1;
            if (reflect.patchPath(reg.ffd, "FireLogic.RateOfFireForBurst", true, ebx.rof)) applied += 1;
            if (reflect.patchPath(reg.ffd, "FireLogic.BurstsPerMinute", true, ebx.rof)) applied += 1;
            if (reflect.patchPath(reg.ffd, "FireLogic.BoltAction.BoltActionTime", true, 1.0 / @as(f64, ebx.rof))) applied += 1;
        }
        if (!protocol.nearOne(ebx.mag)) {
            if (reflect.patchPath(reg.ffd, "Ammo.MagazineCapacity", true, ebx.mag)) applied += 1;
            if (reflect.patchPath(reg.ffd, "Ammo.NumberOfMagazines", true, ebx.mag)) applied += 1;
        }
        if (!protocol.nearOne(ebx.reload)) {
            // BF1 stores reload durations in FireLogic.ReloadInfoArray (ffd+0x1C0+0x90 = ffd+0x250), stride 0x30.
            const rarr = mem.spotPtr(reg.ffd + 0x250);
            if (mem.spotPrefixedCount(rarr, 1, 16)) |rcnt| {
                for (0..rcnt) |i| {
                    const elem = rarr + i * 0x30;
                    applied += reflect.patchFloatAddr(elem + 0x18, ebx.reload); // ReloadTime
                    applied += reflect.patchFloatAddr(elem + 0x1C, ebx.reload); // ReloadTimeBulletsLeft
                    applied += reflect.patchFloatAddr(elem + 0x20, ebx.reload); // PostReloadDelay
                }
            }
        }
        if (!protocol.nearOne(ebx.overheat)) {
            if (reflect.patchPath(reg.ffd, "OverHeat.HeatPerBullet", true, ebx.overheat)) applied += 1;
            if (reflect.patchPath(reg.ffd, "OverHeat.OverHeatPenaltyTime", true, ebx.overheat)) applied += 1;
        }
        if (!protocol.nearOne(ebx.speed)) {
            // ShotConfigData.InitialSpeed is Vec3 at ffd+0x80+0x20 = ffd+0xA0 (x, y, z).
            applied += reflect.patchFloatAddr(reg.ffd + 0xA0, ebx.speed);
            applied += reflect.patchFloatAddr(reg.ffd + 0xA4, ebx.speed);
            applied += reflect.patchFloatAddr(reg.ffd + 0xA8, ebx.speed);
        }
    }

    if (reg.sway != 0) {
        if (!protocol.nearOne(ebx.recoil)) {
            for (RECOIL_PATHS) |p| {
                if (reflect.patchPath(reg.sway, p, true, ebx.recoil)) applied += 1;
            }
            // Also scale GunSwayData.Recoil array (+0x18, GunSwayRecoilData stride 0x18) when present.
            const rec_arr = mem.spotPtr(reg.sway + 0x18);
            if (mem.spotPrefixedCount(rec_arr, 1, 32)) |rcnt| {
                for (0..rcnt) |i| {
                    const e = rec_arr + i * 0x18;
                    applied += reflect.patchFloatAddr(e + 0x00, ebx.recoil);
                    applied += reflect.patchFloatAddr(e + 0x04, ebx.recoil);
                    applied += reflect.patchFloatAddr(e + 0x08, ebx.recoil);
                    applied += reflect.patchFloatAddr(e + 0x0C, ebx.recoil);
                    applied += reflect.patchFloatAddr(e + 0x10, ebx.recoil);
                }
            }
        }
        if (!protocol.nearOne(ebx.spread)) {
            for (SPREAD_PATHS) |p| {
                if (reflect.patchPath(reg.sway, p, true, ebx.spread)) applied += 1;
            }
            // Also scale GunSwayData.Dispersion array (+0x10, GunSwayDispersionData stride 0x18) when present.
            const disp_arr = mem.spotPtr(reg.sway + 0x10);
            if (mem.spotPrefixedCount(disp_arr, 1, 64)) |dcnt| {
                for (0..dcnt) |i| {
                    const e = disp_arr + i * 0x18;
                    applied += reflect.patchFloatAddr(e + 0x00, ebx.spread);
                    applied += reflect.patchFloatAddr(e + 0x04, ebx.spread);
                    applied += reflect.patchFloatAddr(e + 0x08, ebx.spread);
                }
            }
        }
    }

    if (reg.proj != 0) {
        if (!protocol.nearOne(ebx.grav) and reflect.patchPath(reg.proj, "Gravity", true, ebx.grav)) applied += 1;
        if (!protocol.nearOne(ebx.drag) and reflect.patchPath(reg.proj, "Drag", true, ebx.drag)) applied += 1;
    }

    // Arbitrary Frostbite TypeInfo field rules: wildcard first, then family, then exact variant.
    for ([3]u8{ 1, 2, 3 }) |rank| {
        for (cfg.fields[0..cfg.field_count]) |*fr| {
            if (weaponMatchRank(reg.leaf.slice(), reg.family.slice(), fr.target.slice()) != rank) continue;
            const root = reg.rootObj(fr.root_obj);
            if (root != 0 and reflect.patchPath(root, fr.path.slice(), fr.op == .mul, fr.value)) {
                applied += 1;
            }
        }
    }
    return applied;
}

fn publishShm() void {
    const panel = server.t5_panel orelse return;
    const flags: u32 = (if (tuning_cfg.enabled) protocol.TuningFlag.ENABLED else 0) |
        (if (tuning_cfg.weapon_count > 0) protocol.TuningFlag.HAS_WEAPONS else 0) |
        (if (tuning_cfg.field_count > 0) protocol.TuningFlag.HAS_FIELDS else 0);
    panel.publishTuning(
        @atomicLoad(i32, &tuning_ver_local, .monotonic),
        flags,
        tuning_applied_count,
        reflect.snapshots.count,
        @intCast(weapon_reg_count),
    );
}

fn reapplyAllLocked() void {
    const restored = reflect.snapshots.restoreAllLive();
    var applied: u32 = 0;
    const mask = tuning_cfg.activeMask();
    @atomicStore(u32, &active_mask, mask, .release);

    if (tuning_cfg.enabled and (mask & (ActiveBit.EBX | ActiveBit.FIELDS)) != 0) {
        for (weapon_reg[0..weapon_reg_count]) |*reg| {
            applied += applyWeaponEbxLocked(&tuning_cfg, reg);
        }
    }
    tuning_applied_count = applied;
    rebuildRuleMapLocked();
    const ver = @atomicRmw(i32, &tuning_ver_local, .Add, 1, .acq_rel) + 1;
    if (state.alpha_server) publishShm();
    const side: []const u8 = if (state.alpha_client) "client" else if (state.alpha_server) "server" else "solo";
    log.plog(
        "test5 tuning side={s} ver={d} enabled={d} mask=0x{x} weapons={d} rules={d} fields={d} restored={d} applied={d} snapshots={d}",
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
        },
    );
}

fn readTuningFile(path: [*:0]const w.WCHAR) TuningConfig {
    const h = w.CreateFileW(
        path,
        w.GENERIC_READ,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
        null,
        w.OPEN_EXISTING,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h == w.INVALID_HANDLE_VALUE) return .{};
    defer _ = w.CloseHandle(h);

    var fsize: i64 = 0;
    if (w.GetFileSizeEx(h, &fsize) == 0 or fsize <= 0) return .{};
    const map_len: usize = @intCast(@min(fsize, 512 * 1024));
    const mapping = w.CreateFileMappingW(h, null, w.PAGE_READONLY, 0, 0, null) orelse return .{};
    defer _ = w.CloseHandle(mapping);
    const view = w.MapViewOfFile(mapping, w.FILE_MAP_READ, 0, 0, map_len) orelse return .{};
    defer _ = w.UnmapViewOfFile(view);
    const slice: []const u8 = @as([*]const u8, @ptrCast(view))[0..map_len];
    return parseTuningConfig(slice);
}

pub fn init(host: Addr) void {
    if (tuning_initialized) return;
    reflect.init(host);
    tuning_cfg = .{};
    rule_maps[0] = .{ .fallback = .{} };
    rule_maps[1] = .{ .fallback = .{} };
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L(protocol.TUNING_FILENAME), &tuning_path)) {
        tuning_path[0] = 0;
    }
    tuning_initialized = true;
}

pub fn poll(now: u64, force: bool) void {
    if (!tuning_initialized or tuning_path[0] == 0) return;
    if (!force and now < tuning_next_poll) return;
    tuning_next_poll = now + 500;

    var attr: w.WIN32_FILE_ATTRIBUTE_DATA = .{};
    var cur_ft: w.FILETIME = .{};
    if (w.GetFileAttributesExW(@ptrCast(&tuning_path), w.GetFileExInfoStandard, &attr) != 0) {
        cur_ft = attr.ftLastWriteTime;
    }
    if (!force and w.CompareFileTime(&cur_ft, &tuning_mtime) == 0) return;

    const next_cfg = readTuningFile(@ptrCast(&tuning_path));
    w.AcquireSRWLockExclusive(&tuning_lock);
    defer w.ReleaseSRWLockExclusive(&tuning_lock);
    tuning_mtime = cur_ft;
    tuning_cfg = next_cfg;
    reapplyAllLocked();
}

pub fn worldReset() void {
    if (!tuning_initialized) return;
    w.AcquireSRWLockExclusive(&tuning_lock);
    defer w.ReleaseSRWLockExclusive(&tuning_lock);
    reflect.snapshots.resetWorld();
    weapon_reg_count = 0;
    tuning_applied_count = 0;
    rebuildRuleMapLocked();
    if (state.alpha_server) publishShm();
}

/// Register a weapon's live EBX DataContainers (deduplicated by `wfd` / `sw_data`).
/// If tuning is active, immediately applies matching EBX rules and updates the lock-free rule map.
pub fn registerWeapon(path_opt: ?[]const u8, unlock_asset: Addr, sw_data: Addr, wfd_in: Addr) void {
    if (!tuning_initialized or (wfd_in == 0 and sw_data == 0 and unlock_asset == 0)) return;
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

    // Quick shared-lock check to skip already-registered identical weapons with minimal contention.
    w.AcquireSRWLockShared(&tuning_lock);
    for (weapon_reg[0..weapon_reg_count]) |*e| {
        if ((wfd != 0 and e.wfd == wfd) or (sw_data != 0 and e.sw_data == sw_data)) {
            const needs_enrich = (unlock_asset != 0 and e.unlock_asset == 0) or
                (sw_data != 0 and e.sw_data == 0) or
                (wfd != 0 and e.wfd == 0) or
                (expl != 0 and e.expl == 0);
            if (!needs_enrich) {
                w.ReleaseSRWLockShared(&tuning_lock);
                return;
            }
            break;
        }
    }
    w.ReleaseSRWLockShared(&tuning_lock);

    w.AcquireSRWLockExclusive(&tuning_lock);
    defer w.ReleaseSRWLockExclusive(&tuning_lock);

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

    if (tuning_cfg.enabled) {
        tuning_applied_count += applyWeaponEbxLocked(&tuning_cfg, target);
        rebuildRuleMapLocked();
    }
    if (state.alpha_server) publishShm();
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

/// Lightweight sync thread for `UseDedicatedServer=1` local client (`ALPHA_CLIENT`).
/// Watches `bf1bot_panel.shm::tuning_version`, `bf1bot_tuning.cfg` mtime, and `ClientGameContext->level`.
fn clientSyncThread(arg: ?*anyopaque) callconv(.winapi) w.DWORD {
    const host: Addr = @intFromPtr(arg);
    var last_level: Addr = 0;
    var last_shm_ver: i32 = -1;
    var panel_view: ?*const shm.T5Panel = null;

    log.plog("alpha5 client tuning sync active", .{});
    poll(w.GetTickCount64(), true);

    while (true) {
        if (panel_view == null) {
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
                            panel_view = @ptrCast(@alignCast(v));
                        }
                        _ = w.CloseHandle(m);
                    }
                }
            }
        }

        // Detect client map change via ClientGameContext (host + 0x37f4758) -> level (+0x30).
        const ctx = mem.spotPtr(host + 0x37f4758);
        const level = if (ctx != 0) mem.spotPtr(ctx + 0x30) else 0;
        if (level != last_level) {
            last_level = level;
            worldReset();
            log.plog("test5 tuning client world_reset level=0x{x}", .{level});
        }

        var force = false;
        if (panel_view) |p| {
            if (@atomicLoad(u32, &p.signature, .acquire) == shm.SHM_SIGNATURE) {
                const ver = @atomicLoad(i32, &p.tuning_version, .acquire);
                if (ver != last_shm_ver) {
                    last_shm_ver = ver;
                    force = true;
                }
            }
        }
        poll(w.GetTickCount64(), force);
        w.Sleep(250);
    }
}

pub fn clientStart(host: Addr) void {
    init(host);
    const hooked = installClientWeaponHook(host);
    const th = w.CreateThread(null, 0, clientSyncThread, @ptrFromInt(host), 0, null);
    if (th) |h| _ = w.CloseHandle(h);
    log.plog("alpha5 client tuning ready weapon_hook={d} sync_thread={d}", .{
        @intFromBool(hooked),
        @intFromBool(th != null),
    });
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
}
