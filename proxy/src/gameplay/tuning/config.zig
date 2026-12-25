//! Pure-Zig configuration model, weapon path matching, `bf1bot_tuning.cfg` parser
//! (v1/v2/v3 backward-compatible), and rule evaluators. Zero Win32 dependencies.

const std = @import("std");
const protocol = @import("protocol");
const mem = @import("../../mem.zig");
const Addr = mem.Addr;

pub const MAX_REG: usize = 512;
pub const MAX_ALT_MODS: usize = 16;

pub const ActiveBit = struct {
    pub const DAMAGE: u32 = 1 << 0;
    pub const EXPLOSION: u32 = 1 << 1;
    pub const EBX: u32 = 1 << 2;
    pub const FIELDS: u32 = 1 << 3;
    pub const VEHICLE_DMG: u32 = 1 << 4;
    pub const BALLISTICS: u32 = 1 << 5;
    pub const MOBILITY: u32 = 1 << 6;
    pub const SURVIVAL: u32 = 1 << 7;
    pub const MAX_HEALTH: u32 = 1 << 8;
};

pub fn FixedStr(comptime cap: usize) type {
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

pub const MobilityRule = struct {
    target: FixedStr(64) = .{},
    mults: protocol.MobilityMults = .{},
};

pub const TuningConfig = struct {
    enabled: bool = false,
    global_weapon_apply_to: protocol.TuningApplyTo = .both,
    global_combat: protocol.CombatMults = .{},
    global_ebx: protocol.EbxMults = .{},
    global_bot_ebx: protocol.ShadowEbxMults = .{},
    global_phase3: protocol.Phase3Globals = .{},
    weapons: [protocol.TUNING_MAX_WEAPONS]WeaponRule = @splat(.{}),
    weapon_count: usize = 0,
    fields: [protocol.TUNING_MAX_FIELDS]FieldRule = @splat(.{}),
    field_count: usize = 0,
    mobility: [protocol.TUNING_MAX_MOBILITY]MobilityRule = @splat(.{}),
    mobility_count: usize = 0,

    pub fn activeMask(self: *const TuningConfig) u32 {
        if (!self.enabled) return 0;
        var mask: u32 = 0;
        if (self.global_combat.hasDamage()) mask |= ActiveBit.DAMAGE | ActiveBit.VEHICLE_DMG;
        if (self.global_combat.hasExplosion()) mask |= ActiveBit.EXPLOSION;
        if (self.global_ebx.anyActive() or self.global_bot_ebx.anyActive()) mask |= ActiveBit.EBX;
        if (self.global_phase3.hasVehicleDamage()) mask |= ActiveBit.VEHICLE_DMG;
        if (self.global_phase3.hasMobility()) mask |= ActiveBit.MOBILITY;
        if (self.global_phase3.hasSurvivalDamage()) mask |= ActiveBit.SURVIVAL;
        if (self.global_phase3.hasMaxHealth()) mask |= ActiveBit.MAX_HEALTH;
        for (self.weapons[0..self.weapon_count]) |*r| {
            if (r.combat.hasDamage()) mask |= ActiveBit.DAMAGE | ActiveBit.VEHICLE_DMG;
            if (r.combat.hasExplosion()) mask |= ActiveBit.EXPLOSION;
            if (r.ebx.anyActive() or r.bot_ebx.anyActive()) mask |= ActiveBit.EBX;
        }
        if (self.field_count > 0) mask |= ActiveBit.FIELDS;
        for (self.mobility[0..self.mobility_count]) |*mr| {
            if (mr.mults.anyActive()) mask |= ActiveBit.MOBILITY;
        }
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

    pub fn uniqueProjs(self: *const WeaponReg) [3]Addr {
        return .{
            self.proj,
            if (self.alt_proj != self.proj) self.alt_proj else 0,
            if (self.secondary_proj != self.proj and self.secondary_proj != self.alt_proj) self.secondary_proj else 0,
        };
    }
};

// ---- Path Matching & Rule Parsing ----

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

fn splitPipeCols(comptime N: usize, line: []const u8, out: *[N][]const u8) usize {
    var nc: usize = 0;
    var it = std.mem.splitScalar(u8, line, '|');
    while (it.next()) |col| {
        if (nc >= N) break;
        out[nc] = col;
        nc += 1;
    }
    return nc;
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
        6 => bot_ebx.speed = val,
        7 => bot_ebx.grav = val,
        8 => bot_ebx.drag = val,
        else => {},
    }
}

fn setPhase3GlobalValue(p3: *protocol.Phase3Globals, idx: usize, val: f32) void {
    switch (idx) {
        0 => p3.veh_dmg_h = val,
        1 => p3.veh_dmg_b = val,
        2 => p3.mobility.move_h = val,
        3 => p3.mobility.move_b = val,
        4 => p3.mobility.sprint_h = val,
        5 => p3.mobility.sprint_b = val,
        6 => p3.mobility.jump_h = val,
        7 => p3.mobility.jump_b = val,
        else => {},
    }
}

fn setMobilityChannelValue(m: *protocol.MobilityMults, idx: usize, val: f32) void {
    switch (idx) {
        0 => m.move_h = val,
        1 => m.move_b = val,
        2 => m.sprint_h = val,
        3 => m.sprint_b = val,
        4 => m.jump_h = val,
        5 => m.jump_b = val,
        else => {},
    }
}

fn setSurvivalBoolValue(s: *protocol.SurvivalConfig, idx: usize, val: bool) void {
    switch (idx) {
        0 => s.god_h = val,
        1 => s.god_b = val,
        2 => s.no_fall_h = val,
        3 => s.no_fall_b = val,
        else => {},
    }
}

fn setSurvivalFloatValue(s: *protocol.SurvivalConfig, idx: usize, val: f32) void {
    switch (idx) {
        0 => s.dmg_taken_h = val,
        1 => s.dmg_taken_b = val,
        2 => s.max_hp_h = val,
        3 => s.max_hp_b = val,
        else => {},
    }
}

/// Pure-Zig parser for `bf1bot_tuning.cfg` (backward-compatible with v1, v2, and v3).
/// Missing/empty input yields disabled defaults.
pub fn parseTuningConfig(raw_in: []const u8) TuningConfig {
    var out: TuningConfig = .{};
    var data = raw_in;
    if (data.len >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF) {
        data = data[3..];
    }

    var has_global_bot_handling = false;
    var has_global_bot_ballistics = false;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;

        if (std.mem.startsWith(u8, line, "weapon|")) {
            if (out.weapon_count >= protocol.TUNING_MAX_WEAPONS) continue;
            var cols: [32][]const u8 = undefined;
            const nc = splitPipeCols(32, line, &cols);
            if (nc < protocol.TUNING_WEAPON_COLS or cols[1].len == 0) continue;

            var rule: WeaponRule = .{ .combat = .{}, .ebx = .{}, .bot_ebx = .{} };
            rule.target.set(cols[1]);
            rule.apply_to = protocol.TuningApplyTo.parse(cols[2]);
            for (protocol.TUNING_CHANNELS, 0..) |ch, idx| {
                setChannelValue(&rule.combat, &rule.ebx, idx, parseFloatClamped(cols[3 + idx], ch.min, ch.max));
            }
            if (nc >= protocol.TUNING_WEAPON_COLS_V3) {
                for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, idx| {
                    setBotEbxChannelValue(&rule.bot_ebx, idx, parseFloatClamped(cols[protocol.TUNING_WEAPON_COLS + idx], ch.min, ch.max));
                }
            } else if (nc >= protocol.TUNING_WEAPON_COLS_V2) {
                for (protocol.TUNING_BOT_EBX_CHANNELS[0..6], 0..) |ch, idx| {
                    setBotEbxChannelValue(&rule.bot_ebx, idx, parseFloatClamped(cols[protocol.TUNING_WEAPON_COLS + idx], ch.min, ch.max));
                }
                if (rule.apply_to != .human_only) {
                    rule.bot_ebx.speed = rule.ebx.speed;
                    rule.bot_ebx.grav = rule.ebx.grav;
                    rule.bot_ebx.drag = rule.ebx.drag;
                }
            } else if (rule.apply_to == .both or rule.apply_to == .bot_only) {
                rule.bot_ebx = rule.ebx.toShadow();
            }
            out.weapons[out.weapon_count] = rule;
            out.weapon_count += 1;
            continue;
        }

        if (std.mem.startsWith(u8, line, "mobility|")) {
            if (out.mobility_count >= protocol.TUNING_MAX_MOBILITY) continue;
            var cols: [10][]const u8 = undefined;
            const nc = splitPipeCols(10, line, &cols);
            if (nc < protocol.TUNING_MOBILITY_COLS or cols[1].len == 0) continue;

            var mr: MobilityRule = .{};
            mr.target.set(cols[1]);
            for (protocol.TUNING_MOBILITY_CHANNELS, 0..) |ch, idx| {
                setMobilityChannelValue(&mr.mults, idx, parseFloatClamped(cols[2 + idx], ch.min, ch.max));
            }
            out.mobility[out.mobility_count] = mr;
            out.mobility_count += 1;
            continue;
        }

        if (std.mem.startsWith(u8, line, "field|")) {
            if (out.field_count >= protocol.TUNING_MAX_FIELDS) continue;
            var cols: [8][]const u8 = undefined;
            const nc = splitPipeCols(8, line, &cols);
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
                            if (idx < 6) has_global_bot_handling = true else has_global_bot_ballistics = true;
                            matched = true;
                            break;
                        }
                    }
                }
                if (!matched) {
                    for (protocol.TUNING_PHASE3_GLOBALS, 0..) |ch, idx| {
                        if (std.ascii.eqlIgnoreCase(gk, ch.global_key)) {
                            setPhase3GlobalValue(&out.global_phase3, idx, parseFloatClamped(v, ch.min, ch.max));
                            matched = true;
                            break;
                        }
                    }
                }
                if (!matched) {
                    for (protocol.TUNING_SURVIVAL_BOOLS, 0..) |key, idx| {
                        if (std.ascii.eqlIgnoreCase(gk, key)) {
                            setSurvivalBoolValue(&out.global_phase3.survival, idx, protocol.parseBoolFlag(v, false));
                            matched = true;
                            break;
                        }
                    }
                }
                if (!matched) {
                    for (protocol.TUNING_SURVIVAL_FLOATS, 0..) |ch, idx| {
                        if (std.ascii.eqlIgnoreCase(gk, ch.global_key)) {
                            setSurvivalFloatValue(&out.global_phase3.survival, idx, parseFloatClamped(v, ch.min, ch.max));
                            break;
                        }
                    }
                }
            }
        }
    }

    if (!has_global_bot_handling and out.global_weapon_apply_to == .both) {
        out.global_bot_ebx.rof = out.global_ebx.rof;
        out.global_bot_ebx.mag = out.global_ebx.mag;
        out.global_bot_ebx.reload = out.global_ebx.reload;
        out.global_bot_ebx.overheat = out.global_ebx.overheat;
        out.global_bot_ebx.recoil = out.global_ebx.recoil;
        out.global_bot_ebx.spread = out.global_ebx.spread;
    }
    if (!has_global_bot_ballistics and (out.global_weapon_apply_to == .both or out.global_weapon_apply_to == .split)) {
        out.global_bot_ebx.speed = out.global_ebx.speed;
        out.global_bot_ebx.grav = out.global_ebx.grav;
        out.global_bot_ebx.drag = out.global_ebx.drag;
    }
    return out;
}

// ---- Rule Evaluators ----

pub fn findBestWeaponRule(cfg: *const TuningConfig, reg: *const WeaponReg) ?*const WeaponRule {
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

pub fn computeWeaponCombat(cfg: *const TuningConfig, reg: *const WeaponReg) protocol.CombatMults {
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

pub fn computeSoldierMobility(cfg: *const TuningConfig, reg_opt: ?*const WeaponReg, is_human: bool) [3]f32 {
    var m = cfg.global_phase3.mobility;
    if (cfg.mobility_count > 0) {
        var best: ?*const MobilityRule = null;
        var best_rank: u8 = 0;
        const leaf: []const u8 = if (reg_opt) |r| r.leaf.slice() else "";
        const fam: []const u8 = if (reg_opt) |r| r.family.slice() else "";
        for (cfg.mobility[0..cfg.mobility_count]) |*mr| {
            const rank = weaponMatchRank(leaf, fam, mr.target.slice());
            if (rank > best_rank) {
                best_rank = rank;
                best = mr;
            }
        }
        if (best) |b| m = m.mul(b.mults);
    }
    return m.forSide(is_human);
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
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), sides_mp18.bot.rof, 0.0001);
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

    // Shared boolean semantics with panel (`enabled=true` and `enabled=2`).
    try std.testing.expect(parseTuningConfig("enabled=true\n").enabled);
    try std.testing.expect(parseTuningConfig("enabled=2\n").enabled);
    try std.testing.expect(!parseTuningConfig("enabled=false\n").enabled);
}

test "parseTuningConfig v3 Phase 3 vehicle dmg, ballistics isolation, and per-weapon mobility" {
    const v3_sample =
        "version=3\n" ++
        "enabled=1\n" ++
        "global.weapon_apply_to=split\n" ++
        "global.vehicle_damage_human=2.5\n" ++
        "global.vehicle_damage_bot=0.4\n" ++
        "global.move_speed_human=1.3\n" ++
        "global.move_speed_bot=0.9\n" ++
        "global.sprint_speed_human=1.5\n" ++
        "global.jump_height_human=2.0\n" ++
        "global.speed_mult=1.5\n" ++
        "global.speed_mult_bot=0.8\n" ++
        "global.gravity_mult=0.5\n" ++
        "global.gravity_mult_bot=1.2\n" ++
        "global.drag_mult=0.2\n" ++
        "global.drag_mult_bot=1.0\n" ++
        "weapon|U_MP18_Factory|split|1|1|1|1|1|1|1|1|1|1|1|1|1|1|2|0.5|0.5|1|1|1|1|1|1|0.75|1.5|2.0\n" ++
        "mobility|MP18|1.2|0.8|1.1|1|1.5|1\n";

    const cfg = parseTuningConfig(v3_sample);
    try std.testing.expect(cfg.enabled);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), cfg.global_phase3.veh_dmg_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), cfg.global_phase3.veh_dmg_b, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.3), cfg.global_phase3.mobility.move_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), cfg.global_phase3.mobility.move_b, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), cfg.global_phase3.mobility.sprint_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), cfg.global_phase3.mobility.jump_h, 0.0001);

    const mask = cfg.activeMask();
    try std.testing.expect((mask & ActiveBit.VEHICLE_DMG) != 0);
    try std.testing.expect((mask & ActiveBit.MOBILITY) != 0);
    try std.testing.expect((mask & ActiveBit.EBX) != 0);

    var reg_mp18: WeaponReg = .{};
    reg_mp18.leaf.set("U_MP18_Factory");
    reg_mp18.family.set("MP18");
    const sides = computeWeaponShadowSides(&cfg, &reg_mp18);
    try std.testing.expect(sides.isHandlingSplit());
    try std.testing.expect(sides.isBallisticsSplit());
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), sides.human.speed, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), sides.bot.speed, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), sides.human.grav, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.8), sides.bot.grav, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), sides.human.drag, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), sides.bot.drag, 0.0001);

    // Held-weapon mobility linkage multiplies cleanly with global mobility
    const mh = computeSoldierMobility(&cfg, &reg_mp18, true);
    const mb = computeSoldierMobility(&cfg, &reg_mp18, false);
    try std.testing.expectApproxEqAbs(@as(f32, 1.3 * 1.2), mh[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5 * 1.1), mh[1], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0 * 1.5), mh[2], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9 * 0.8), mb[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), mb[1], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), mb[2], 0.0001);

    // Unmatched weapon falls back to global mobility
    var reg_other: WeaponReg = .{};
    reg_other.leaf.set("U_LewisGun_LowWeight");
    reg_other.family.set("LewisGun");
    const mh_other = computeSoldierMobility(&cfg, &reg_other, true);
    try std.testing.expectApproxEqAbs(@as(f32, 1.3), mh_other[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), mh_other[2], 0.0001);

    // Character survival config parsing & ActiveBit flags
    const surv_sample =
        "version=3\n" ++
        "enabled=1\n" ++
        "global.god_mode_human=1\n" ++
        "global.god_mode_bot=0\n" ++
        "global.no_fall_damage_human=true\n" ++
        "global.no_fall_damage_bot=yes\n" ++
        "global.damage_taken_human=0.25\n" ++
        "global.damage_taken_bot=2.5\n" ++
        "global.max_health_human=3.0\n" ++
        "global.max_health_bot=0.5\n";
    const surv_cfg = parseTuningConfig(surv_sample);
    try std.testing.expect(surv_cfg.global_phase3.survival.god_h);
    try std.testing.expect(!surv_cfg.global_phase3.survival.god_b);
    try std.testing.expect(surv_cfg.global_phase3.survival.no_fall_h);
    try std.testing.expect(surv_cfg.global_phase3.survival.no_fall_b);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), surv_cfg.global_phase3.survival.dmg_taken_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), surv_cfg.global_phase3.survival.dmg_taken_b, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), surv_cfg.global_phase3.survival.max_hp_h, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), surv_cfg.global_phase3.survival.max_hp_b, 0.0001);
    const surv_mask = surv_cfg.activeMask();
    try std.testing.expect((surv_mask & ActiveBit.SURVIVAL) != 0);
    try std.testing.expect((surv_mask & ActiveBit.MAX_HEALTH) != 0);
    try std.testing.expect((surv_mask & ActiveBit.DAMAGE) == 0);
}
