//! Live weapon introspection JSON exporter (`<game_dir>/bf1bot_weapons_live.json`).
//!
//! Uses a declarative compile-time field specification table to serialize pre-tuning
//! vanilla weapon values and capabilities into a caller-provided stack/BSS buffer
//! with zero heap allocation.

const std = @import("std");
const w = @import("../../win32.zig");
const mem = @import("../../mem.zig");
const config = @import("config.zig");
const reflect = @import("reflect.zig");
const Addr = mem.Addr;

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

const OrigRoot = enum { wfd, ffd, proj, expl, custom, alt_ffd, alt_proj };

const OrigFloatSpec = struct {
    root: OrigRoot,
    key: []const u8,
    path: []const u8,
    fallback_path: ?[]const u8 = null,
    alt_mod_path: ?[]const u8 = null,
};

/// Declarative list of direct scalar TypeInfo fields exported under `weapon.orig`.
/// Fields that also drive capability flags (`caps`) or require custom array reads
/// are emitted separately below so they are never read twice.
const ORIG_FLOAT_SPECS = [_]OrigFloatSpec{
    .{ .root = .ffd, .key = "rof", .path = "FireLogic.RateOfFire" },
    .{ .root = .ffd, .key = "mag", .path = "Ammo.MagazineCapacity" },
    .{ .root = .ffd, .key = "mags", .path = "Ammo.NumberOfMagazines" },
    .{ .root = .ffd, .key = "heat_drop", .path = "OverHeat.HeatDropPerSecond" },
    .{ .root = .ffd, .key = "heat_delay", .path = "OverHeat.OverHeatDropDelay" },
    .{ .root = .ffd, .key = "auto_replenish", .path = "Ammo.AutoReplenishDelay" },
    .{ .root = .proj, .key = "gravity", .path = "Gravity" },
    .{ .root = .proj, .key = "drag", .path = "Drag" },
    .{ .root = .ffd, .key = "pellets", .path = "Shot.NumberOfBulletsPerShell" },
    .{ .root = .proj, .key = "ttl", .path = "TimeToLive" },
    .{ .root = .proj, .key = "max_count", .path = "MaxCount" },
    .{ .root = .proj, .key = "veh_det_radius", .path = "VehicleDetonationRadius" },
    .{ .root = .proj, .key = "bounce", .path = "CollisionSpeedMultiplier" },
    .{ .root = .expl, .key = "blast_impulse", .path = "BlastImpulse" },
    .{ .root = .proj, .key = "start_damage", .path = "StartDamage" },
    .{ .root = .proj, .key = "end_damage", .path = "EndDamage" },
    .{ .root = .proj, .key = "falloff_start", .path = "DamageFalloffStartDistance" },
    .{ .root = .proj, .key = "falloff_end", .path = "DamageFalloffEndDistance" },
    .{ .root = .wfd, .key = "deploy_time", .path = "DeployTime" },
    .{ .root = .proj, .key = "flame_ttl", .path = "ImpactFlame.TimeToLive" },
    .{ .root = .proj, .key = "flame_aoe_radius", .path = "ImpactFlame.DamageOverTime.AoERadius" },
    .{ .root = .proj, .key = "flame_aoe_dur", .path = "ImpactFlame.DamageOverTime.AoEDuration" },
    .{ .root = .proj, .key = "flame_dot_dmg", .path = "ImpactFlame.DamageOverTime.DamageOverTime.DoTTickDamage" },
    .{ .root = .custom, .key = "flame_probe_interval", .path = "FlameProbeInterval" },
    .{ .root = .proj, .key = "med_radius", .path = "SupplyData.Healing.Radius", .fallback_path = "Healer.Radius" },
    .{ .root = .proj, .key = "med_speed", .path = "SupplyData.Healing.SupplyIncSpeed", .fallback_path = "Healer.HealthIncSpeed" },
    .{ .root = .proj, .key = "ammo_radius", .path = "SupplyData.Ammo.Radius" },
    .{ .root = .proj, .key = "ammo_speed", .path = "SupplyData.Ammo.SupplyIncSpeed" },
    .{ .root = .custom, .key = "melee_impulse", .path = "KillingBlowImpulse" },
    .{ .root = .custom, .key = "defib_cd", .path = "DefibActionCooldownTime" },
    .{ .root = .custom, .key = "defib_atk", .path = "AttackTime" },
    .{ .root = .custom, .key = "repair_recharge", .path = "RechargeSpeed" },
    .{ .root = .custom, .key = "periscope_spot_time", .path = "TimeObjectIsSpotted" },
    .{ .root = .alt_ffd, .key = "alt_rof", .path = "FireLogic.RateOfFire", .alt_mod_path = "RateOfFire" },
    .{ .root = .alt_ffd, .key = "alt_mag", .path = "Ammo.MagazineCapacity", .alt_mod_path = "MagazineCapacity" },
    .{ .root = .alt_ffd, .key = "alt_bolt", .path = "FireLogic.BoltAction.BoltActionTime", .alt_mod_path = "AltBoltActionTime" },
    .{ .root = .alt_proj, .key = "alt_gravity", .path = "Gravity" },
    .{ .root = .alt_proj, .key = "alt_start_damage", .path = "StartDamage" },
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
    if ((out.ads orelse 0.0) == 0.0 and (out.hip orelse 0.0) == 0.0 and (out.inc orelse 0.0) == 0.0) {
        return .{};
    }
    return out;
}

fn readOrigAltModF32(reg: *const config.WeaponReg, path: []const u8) ?f32 {
    for (reg.alt_mods[0..reg.alt_mod_count]) |mod_ptr| {
        if (reflect.readOrigF32Path(mod_ptr, path)) |v| return v;
    }
    return null;
}

fn rootAddrForSpec(reg: *const config.WeaponReg, root: OrigRoot) Addr {
    return switch (root) {
        .wfd => reg.wfd,
        .ffd => reg.ffd,
        .proj => reg.proj,
        .expl => reg.expl,
        .custom => reg.custom_weapon,
        .alt_ffd => reg.alt_ffd,
        .alt_proj => if (reg.alt_proj != 0) reg.alt_proj else reg.secondary_proj,
    };
}

pub fn formatLiveWeaponsJson(
    buf: []u8,
    side: []const u8,
    now_ms: u64,
    regs: []const config.WeaponReg,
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

        // Read capability-driving fields once up front.
        const orig_bolt: ?f32 = if (read_live_orig and reg.ffd != 0) reflect.readOrigF32Path(reg.ffd, "FireLogic.BoltAction.BoltActionTime") else null;
        const orig_heat: ?f32 = if (read_live_orig and reg.ffd != 0) reflect.readOrigF32Path(reg.ffd, "OverHeat.HeatPerBullet") else null;
        const orig_br: ?f32 = if (read_live_orig and reg.expl != 0) reflect.readOrigF32Path(reg.expl, "BlastRadius") else null;
        const orig_bd: ?f32 = if (read_live_orig and reg.expl != 0) reflect.readOrigF32Path(reg.expl, "BlastDamage") else null;
        const orig_flame_r: ?f32 = if (read_live_orig and reg.proj != 0) reflect.readOrigF32Path(reg.proj, "ImpactFlame.ExclusiveRadius") else null;
        const orig_flare_range: ?f32 = if (read_live_orig and reg.proj != 0) reflect.readOrigF32Path(reg.proj, "FlareRange") else null;
        const orig_support_req: ?bool = if (read_live_orig and reg.sw_data != 0) reflect.readOrigBoolPath(reg.sw_data, "SupportIsRequiredForShooting") else null;
        const orig_recoil: OrigRecoil = if (read_live_orig and reg.sway != 0) readOrigRecoil(reg.sway) else .{};
        const orig_spread: OrigSpread = if (read_live_orig and reg.sway != 0) readOrigSpread(reg.sway) else .{};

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
            orig_recoil.vertical != null or orig_recoil.horizontal != null or orig_spread.ads != null or orig_spread.hip != null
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

        if (read_live_orig) {
            var first_orig = true;
            // Pre-read capability & structured array values.
            j.optFloatField(&first_orig, "reload", readOrigReload(reg.ffd));
            j.optFloatField(&first_orig, "bolt_time", orig_bolt);
            j.optFloatField(&first_orig, "heat_per_bullet", orig_heat);
            j.optFloatField(&first_orig, "recoil_v", orig_recoil.vertical);
            j.optFloatField(&first_orig, "recoil_h", orig_recoil.horizontal);
            j.optFloatField(&first_orig, "spread_ads", orig_spread.ads);
            j.optFloatField(&first_orig, "spread_hip", orig_spread.hip);
            j.optFloatField(&first_orig, "spread_inc", orig_spread.inc);
            j.optFloatField(&first_orig, "speed", readOrigSpeedMag(reg.ffd));
            j.optFloatField(&first_orig, "alt_speed", readOrigSpeedMag(reg.alt_ffd));
            j.optFloatField(&first_orig, "blast_radius", orig_br);
            j.optFloatField(&first_orig, "blast_damage", orig_bd);
            j.optFloatField(&first_orig, "flame_radius", orig_flame_r);
            j.optFloatField(&first_orig, "flare_range", orig_flare_range);
            j.optBoolField(&first_orig, "support_req", orig_support_req);
            if (reg.proj != 0) {
                j.optBoolField(&first_orig, "instant_hit", reflect.readOrigBoolPath(reg.proj, "InstantHit"));
            }
            if (reg.custom_weapon != 0) {
                if (reflect.readOrigF32Path(reg.custom_weapon, "Range")) |custom_range| {
                    j.optFloatField(&first_orig, "detonate_range", custom_range);
                    j.optFloatField(&first_orig, "periscope_range", custom_range);
                }
            }

            // Declarative scalar reflection table.
            for (ORIG_FLOAT_SPECS) |spec| {
                const root_addr = rootAddrForSpec(reg, spec.root);
                var val: ?f32 = if (root_addr != 0) reflect.readOrigF32Path(root_addr, spec.path) else null;
                if (val == null) {
                    if (spec.fallback_path) |fb| {
                        if (root_addr != 0) val = reflect.readOrigF32Path(root_addr, fb);
                    }
                }
                if (val == null and has_alt) {
                    if (spec.alt_mod_path) |mp| val = readOrigAltModF32(reg, mp);
                }
                j.optFloatField(&first_orig, spec.key, val);
            }
        }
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

pub fn writeAtomicFileW(path: [*:0]const w.WCHAR, tmp_path: [*:0]const w.WCHAR, payload: []const u8) void {
    if (payload.len == 0) return;
    const h = w.CreateFileW(
        tmp_path,
        w.GENERIC_WRITE,
        w.FILE_SHARE_READ,
        null,
        w.CREATE_ALWAYS,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h == w.INVALID_HANDLE_VALUE) return;
    var written: w.DWORD = 0;
    const ok = w.WriteFile(h, payload.ptr, @intCast(payload.len), &written, null) != 0 and
        written == payload.len;
    _ = w.CloseHandle(h);
    if (ok) {
        _ = w.MoveFileExW(tmp_path, path, w.MOVEFILE_REPLACE_EXISTING);
    }
}

// ---- Host Unit Tests ----

test "formatLiveWeaponsJson emits valid JSON with shared asset counts and modifier metadata" {
    var regs: [2]config.WeaponReg = .{ .{}, .{} };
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
