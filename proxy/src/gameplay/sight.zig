//! Smoke cloud occlusion, shotgun reaction delay, aim tracking boost, and trigger suppression.

const std = @import("std");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const mod_layout = @import("../mod_layout.zig");
const state = @import("state.zig");
const priority = @import("priority.zig");
const loadout = @import("loadout.zig");
const rules = @import("rules.zig");
const cavalry = @import("cavalry.zig");
const tuning = @import("tuning.zig");
const Addr = mem.Addr;

pub var sight_reaction_ms: u32 = 0;
pub var sight_smoke: bool = false;
pub var a5_smoke_ready: bool = false;

pub const SightCloud = struct {
    pos: state.SpotVec = .{},
    from: u64 = 0,
    until: u64 = 0,
};

pub var sight_lock: w.SRWLOCK = .{};
pub var sight_clouds: [32]SightCloud = @splat(.{});
var sight_next: usize = 0;
pub var sight_live_until: u64 = 0;

pub var a5_position: *const fn (Addr, *state.SpotVec) callconv(.c) u8 = undefined;
pub var a5_held: *const fn (Addr) callconv(.c) Addr = undefined;
pub var a5_held_opt: ?*const fn (Addr) callconv(.c) Addr = null;
pub var a5_read_action: *const fn (Addr, u32) callconv(.c) f32 = undefined;
pub var a5_write_axis: *const fn (Addr, u32, f32) callconv(.c) void = undefined;
pub var a5_write_button: *const fn (Addr, u32, u8) callconv(.c) void = undefined;
pub var a5_write_yaw: *const fn (Addr, f32) callconv(.c) void = undefined;

const A5_FIRE: u32 = 0x3CAF8530;

const Reason = enum(usize) {
    clear = 0,
    smoke = 1,
    first = 2,
    pause = 3,
    shotgun = 4,
    rider = 5,
};

const A5_REASONS: usize = 6;

var a5_pressed: i32 = 0;
var a5_stopped: [A5_REASONS]i32 = @splat(0);
var a5_failed: i32 = 0;
var a5_clouds: i32 = 0;
var a5_crossings: i32 = 0;

const SmokeType = struct {
    projectile: Addr = 0,
    explosion: Addr = 0,
};

var a5_types: [16]SmokeType = @splat(.{});
pub var a5_type_count: usize = 0;

const A5Track = struct {
    soldier: Addr = 0,
    target: Addr = 0,
    primary: Addr = 0,
    world: u32 = 0,
    revision: i32 = 0,
    last: u64 = 0,
    acquired: u64 = 0,
    hidden_until: u64 = 0,
    started: u64 = 0,
    last_shot: u64 = 0,
    yaw: f32 = 0,
    pitch: f32 = 0,
    aimed: bool = false,
    shotgun: bool = false,
    tracking: bool = false,
};

var a5_tracks: [254]A5Track = @splat(.{});

pub fn assetContains(asset: Addr, part: []const u8) bool {
    var buf: [192]u8 = undefined;
    const s = mem.readGameString(mem.spotPtr(asset + 0x10), &buf) orelse return false;
    if (part.len == 0) return false;
    return std.ascii.findIgnoreCase(s, part) != null;
}

pub fn cloudAt(pos: state.SpotVec, now: u64, delay: u32) void {
    w.AcquireSRWLockExclusive(&sight_lock);
    defer w.ReleaseSRWLockExclusive(&sight_lock);
    for (0..32) |i| {
        if (sight_clouds[i].until <= now) {
            sight_next = i;
            break;
        }
    }
    sight_clouds[sight_next] = .{ .pos = pos, .from = now + delay, .until = now + 18000 };
    sight_next = (sight_next + 1) % 32;
    @atomicStore(u64, &sight_live_until, now + 18000, .monotonic);
}

pub fn sightCrosses(a: state.SpotVec, b: state.SpotVec, center: state.SpotVec) bool {
    const dy = b.y - a.y;
    var lo: f32 = 0;
    var hi: f32 = 1;
    const y = a.y - center.y;
    if (dy == 0) {
        if (@abs(y) > 3.5) return false;
    } else {
        const t0 = (-3.5 - y) / dy;
        const t1 = (3.5 - y) / dy;
        lo = @max(lo, @min(t0, t1));
        hi = @min(hi, @max(t0, t1));
        if (hi < lo) return false;
    }
    var x = a.x - center.x;
    var z = a.z - center.z;
    const dx = b.x - a.x;
    const dz = b.z - a.z;
    const d2 = dx * dx + dz * dz;
    const t = if (d2 > 0) @min(hi, @max(lo, -(x * dx + z * dz) / d2)) else lo;
    x += t * dx;
    z += t * dz;
    return x * x + z * z <= 9.5 * 9.5;
}

fn sightObscured(a: state.SpotVec, b: state.SpotVec, now: u64) bool {
    w.AcquireSRWLockShared(&sight_lock);
    defer w.ReleaseSRWLockShared(&sight_lock);
    for (sight_clouds) |c| {
        if (now >= c.from and now < c.until and sightCrosses(a, b, c.pos)) return true;
    }
    return false;
}

pub fn resetStats() void {
    @atomicStore(i32, &a5_pressed, 0, .monotonic);
    @atomicStore(i32, &a5_failed, 0, .monotonic);
    @atomicStore(i32, &a5_clouds, 0, .monotonic);
    @atomicStore(i32, &a5_crossings, 0, .monotonic);
    for (1..A5_REASONS) |i| @atomicStore(i32, &a5_stopped[i], 0, .monotonic);
}

pub fn reportSight() void {
    w.AcquireSRWLockShared(&sight_lock);
    const types = a5_type_count;
    w.ReleaseSRWLockShared(&sight_lock);
    log.plog("alpha5 sight trigger={d} types={d} clouds={d} crossed={d} smoke={d} first={d} pause={d} shotgun={d} rider={d} failed={d}", .{
        @atomicLoad(i32, &a5_pressed, .monotonic),
        types,
        @atomicLoad(i32, &a5_clouds, .monotonic),
        @atomicLoad(i32, &a5_crossings, .monotonic),
        @atomicLoad(i32, &a5_stopped[@backingInt(Reason.smoke)], .monotonic),
        @atomicLoad(i32, &a5_stopped[@backingInt(Reason.first)], .monotonic),
        @atomicLoad(i32, &a5_stopped[@backingInt(Reason.pause)], .monotonic),
        @atomicLoad(i32, &a5_stopped[@backingInt(Reason.shotgun)], .monotonic),
        @atomicLoad(i32, &a5_stopped[@backingInt(Reason.rider)], .monotonic),
        @atomicLoad(i32, &a5_failed, .monotonic),
    });
}

pub fn a5Weapon(soldier: Addr, slot: u32) Addr {
    const component = mem.spotPtr(soldier + 0x8E0);
    var bounds: [2]Addr = .{ 0, 0 };
    if (mem.spotPtr(component) != priority.t5_host + 0x2c69858 or
        !mem.spotRead(component + 0x7C0, std.mem.asBytes(&bounds)) or
        bounds[0] == 0 or bounds[1] < bounds[0] + 8 * (@as(usize, slot) + 1) or
        bounds[1] - bounds[0] > 0x200)
        return 0;
    const weapon = mem.spotPtr(bounds[0] + @as(usize, slot) * 8);
    return if (mem.spotPtr(weapon) == priority.t5_host + 0x2c6e6b8) weapon else 0;
}

fn registerSmoke(body: Addr, slot: u32) void {
    const weapon = a5Weapon(body, slot);
    const firing = mem.spotPtr(mem.spotPtr(weapon + 0x288) + 0x2F0);
    if (mem.spotPtr(firing) != priority.t5_host + 0x2dfbcc8) return;
    const data = mem.spotPtr(mem.spotPtr(firing + 0x130) + 0x10);
    const projectile = mem.spotPtr(data + 0xE0);
    const explosion = mem.spotPtr(projectile + 0xB8);
    if (projectile == 0 or explosion == 0) return;

    w.AcquireSRWLockExclusive(&sight_lock);
    defer w.ReleaseSRWLockExclusive(&sight_lock);
    var i: usize = 0;
    while (i < a5_type_count and a5_types[i].projectile != projectile) : (i += 1) {}
    if (i < a5_types.len) {
        a5_types[i] = .{ .projectile = projectile, .explosion = explosion };
        if (i == a5_type_count) a5_type_count += 1;
    }
}

pub fn inventory(player: Addr, body: Addr, bot: i32) void {
    if (body == 0) return;
    const offset = mem.spotInt(priority.t5_host + 0x34a49b0);
    var bounds: [2]Addr = .{ 0, 0 };
    var count: u32 = 0;
    if (offset >= 0x1DE0 and offset <= 0x4000 and
        mem.spotRead(player + offset + 0x740, std.mem.asBytes(&bounds)) and
        bounds[0] != 0 and bounds[1] > bounds[0] and bounds[1] - bounds[0] <= 32 * 0x60 and
        ((bounds[1] - bounds[0]) % 0x60) == 0)
    {
        count = @intCast((bounds[1] - bounds[0]) / 0x60);
    }
    var max_slots: u32 = count;
    if (bot >= 0 and max_slots < 8) max_slots = 8;
    if (max_slots > 16) max_slots = 16;
    var seen_weapons: [16]Addr = @splat(0);
    var seen_count: usize = 0;
    for (0..max_slots) |slot_usize| {
        const slot: u32 = @intCast(slot_usize);
        var asset: Addr = if (slot < count) mem.spotPtr(bounds[0] + slot_usize * 0x60 + 8) else 0;
        if (asset == 0 and bot >= 0 and slot < 16) {
            asset = mem.spotPtr(mem.repair_mod + mod_layout.active.data_bot_inv + @as(usize, @intCast(bot)) * 0x80 + slot_usize * 8);
        }
        if (sight_smoke and (slot == 6 or slot == 2 or slot == 5) and asset != 0 and assetContains(asset, "smoke")) {
            registerSmoke(body, slot);
        }
        if (tuning.isInitialized() and asset != 0) {
            const weapon = a5Weapon(body, slot);
            if (weapon != 0) {
                if (seen_count < seen_weapons.len) {
                    seen_weapons[seen_count] = weapon;
                    seen_count += 1;
                }
                const sw_data = mem.spotPtr(weapon + 0x30);
                const firing = mem.spotPtr(mem.spotPtr(weapon + 0x288) + 0x2F0);
                const valid_wf = firing != 0 and mem.spotPtr(firing) == priority.t5_host + 0x2dfbcc8;
                const wfd: Addr = if (valid_wf) mem.spotPtr(firing + 0x130) else 0;
                tuning.registerWeaponSlot(null, asset, sw_data, wfd, false);
                if (valid_wf) tuning.syncWeaponInstance(firing, sw_data, bot < 0);
            }
        }
    }

    // Scan remaining live ServerSoldierWeapon slots in ServerSoldierWeaponsComponent+0x7C0 (up to 64)
    // so AddCloneWeaponToSlot / dual-slot / asset-less weapons are also registered without re-reading
    // weapons already handled in pass 1.
    if (tuning.isInitialized()) {
        const component = mem.spotPtr(body + 0x8E0);
        var wbounds: [2]Addr = .{ 0, 0 };
        if (component != 0 and
            mem.spotPtr(component) == priority.t5_host + 0x2c69858 and
            mem.spotRead(component + 0x7C0, std.mem.asBytes(&wbounds)) and
            wbounds[0] != 0 and wbounds[1] > wbounds[0] and wbounds[1] - wbounds[0] <= 0x200)
        {
            const wcount: usize = (wbounds[1] - wbounds[0]) / 8;
            for (0..wcount) |slot_usize| {
                const weapon = mem.spotPtr(wbounds[0] + slot_usize * 8);
                if (weapon == 0) continue;
                var already_seen = false;
                for (seen_weapons[0..seen_count]) |sw| {
                    if (sw == weapon) {
                        already_seen = true;
                        break;
                    }
                }
                if (already_seen) continue;
                if (mem.spotPtr(weapon) != priority.t5_host + 0x2c6e6b8) continue;
                const sw_data = mem.spotPtr(weapon + 0x30);
                if (sw_data == 0) continue;
                const firing = mem.spotPtr(mem.spotPtr(weapon + 0x288) + 0x2F0);
                const valid_wf = firing != 0 and mem.spotPtr(firing) == priority.t5_host + 0x2dfbcc8;
                const wfd: Addr = if (valid_wf) mem.spotPtr(firing + 0x130) else 0;
                const slot: u32 = @intCast(slot_usize);
                const is_clone = slot >= max_slots;
                tuning.registerWeaponSlot(null, 0, sw_data, wfd, is_clone);
                if (valid_wf) tuning.syncWeaponInstance(firing, sw_data, bot < 0);
            }
        }
        tuning.syncServerSoldierMobility(body, bot < 0);
        tuning.syncServerSoldierHealth(body, bot < 0);
    }
}

pub fn detonate(entity: Addr, source: Addr, owner_weak: Addr, unlock_asset: Addr) callconv(.c) void {
    tuning.captureExplosion(entity, owner_weak, unlock_asset);
    if (!sight_smoke or !priority.t5Active()) return;
    const data = mem.spotPtr(entity + 0x28);
    const projectile = if (source != 0) mem.spotPtr(source + 0x30) else 0;

    var known = false;
    w.AcquireSRWLockShared(&sight_lock);
    for (0..a5_type_count) |i| {
        if (a5_types[i].explosion == data and (projectile == 0 or projectile == a5_types[i].projectile)) {
            known = true;
            break;
        }
    }
    w.ReleaseSRWLockShared(&sight_lock);

    if (!known and !(data != 0 and projectile != 0 and mem.spotPtr(projectile + 0xB8) == data and
        (assetContains(projectile, "smoke") or assetContains(data, "smoke"))))
        return;

    const center = mem.spotReadStruct(state.SpotVec, entity + 0x40) orelse return;
    if (!std.math.isFinite(center.x) or !std.math.isFinite(center.y) or !std.math.isFinite(center.z)) return;
    cloudAt(center, w.GetTickCount64(), 0);
    _ = @atomicRmw(i32, &a5_clouds, .Add, 1, .monotonic);
}

fn releaseTrigger(input: Addr, reason: Reason) void {
    a5_write_axis(input, A5_FIRE, 0.0);
    a5_write_button(input, A5_FIRE, 0);
    if (a5_read_action(input, A5_FIRE) == 0.0) {
        _ = @atomicRmw(i32, &a5_stopped[@backingInt(reason)], .Add, 1, .monotonic);
    } else {
        _ = @atomicRmw(i32, &a5_failed, .Add, 1, .monotonic);
    }
}

fn isShotgun(track: *A5Track, bot: u32) bool {
    var asset = loadout.t5_primary[bot];
    if (asset == 0) asset = mem.spotPtr(mem.repair_mod + mod_layout.active.data_bot_inv + @as(usize, bot) * 0x80);
    if (asset != track.primary) {
        track.primary = asset;
        track.shotgun = asset != 0 and assetContains(asset, "/Shotguns/");
    }
    if (!track.shotgun) return false;
    const primary = a5Weapon(track.soldier, 0);
    return primary != 0 and a5_held(track.soldier) == primary;
}

fn follow(track: *A5Track, cmd: *state.T5Command, dt: u64, boost: u32, hold: bool) void {
    if (track.aimed and hold) {
        cmd.yaw = track.yaw;
        cmd.pitch = track.pitch;
        return;
    }
    if (track.aimed and boost != 0 and dt < 500) {
        const turn: f32 = 6.28318530718;
        const delta = state.remainderF32(cmd.yaw - track.yaw, turn);
        const dt_f: f32 = @floatFromInt(dt);
        const mix = dt_f / (dt_f + @as(f32, @floatFromInt(boost)) * 0.72);
        const limit = dt_f * 0.006;
        cmd.yaw = track.yaw + @max(-limit, @min(limit, delta * mix));
        if (cmd.yaw < 0) cmd.yaw += turn else if (cmd.yaw >= turn) cmd.yaw -= turn;
        cmd.pitch = track.pitch + @max(-limit, @min(limit, (cmd.pitch - track.pitch) * mix));
    }
    track.yaw = cmd.yaw;
    track.pitch = cmd.pitch;
    track.aimed = true;
}

fn evaluateTarget(track: *A5Track, st: Addr, bot: u32, cmd: *state.T5Command, view: bool, now: u64) Reason {
    var pair: [2]Addr = .{ 0, 0 };
    var target = false;
    var riding = false;
    if (mem.spotRead(st + 0x4D8, std.mem.asBytes(&pair)) and pair[0] != 0 and pair[1] != 0) {
        if (priority.t5BodyAndMount(pair[0])) |bm| {
            if (bm.body == pair[1]) {
                target = true;
                riding = bm.mounted;
            }
        }
    }
    const smoke = sight_smoke and now < @atomicLoad(u64, &sight_live_until, .monotonic);
    const pct = @atomicLoad(u32, &rules.t5_aim_percent, .monotonic);
    const boost: u32 = if (pct > 100 and @atomicLoad(bool, &rules.t5_aim_boost, .monotonic)) pct - 100 else 0;

    const dt = now -% track.last;
    track.last = now;
    if (dt > 500) {
        track.aimed = false;
        track.tracking = false;
    }
    const engage = target or cmd.fire != 0;
    const body: Addr = if (target) pair[1] else 0;
    if (!track.tracking or track.target != body) {
        track.target = body;
        track.acquired = now;
        track.started = 0;
        if (target) track.hidden_until = 0;
    }
    track.tracking = engage;

    const reaction = target and cmd.fire != 0 and now -% track.acquired < sight_reaction_ms and
        priority.t5IsHuman(pair[0], body) and isShotgun(track, bot);

    var origin: state.SpotVec = .{};
    var pos: state.SpotVec = .{};
    var distance: f32 = 0;
    const sampled = target and (riding or smoke or reaction) and a5_position(body, &pos) != 0;
    const located = (sampled or (smoke and cmd.fire != 0 and (view or track.aimed))) and a5_position(track.soldier, &origin) != 0;
    if (located and sampled) {
        const dy = pos.y - origin.y;
        distance = @sqrt(state.distanceXz2(origin, pos) + dy * dy);
    }

    if (smoke and located) {
        origin.y += 1.0;
        var end = origin;
        if (sampled) {
            end = pos;
            end.y += 1.0;
        } else {
            const yaw = if (view) cmd.yaw else track.yaw;
            const pitch = if (view) cmd.pitch else track.pitch;
            const horizontal = 60.0 * @cos(pitch);
            end.x -= horizontal * @sin(yaw);
            end.z += horizontal * @cos(yaw);
            end.y += 60.0 * @sin(pitch);
        }
        if (sightObscured(origin, end, now)) {
            track.hidden_until = now + 180;
            track.acquired = now;
            track.started = 0;
            _ = @atomicRmw(i32, &a5_crossings, .Add, 1, .monotonic);
        }
    }

    var reason: Reason = .clear;
    if (sight_smoke and now < track.hidden_until) {
        reason = .smoke;
    } else if (reaction and located and sampled and distance <= 8.0) {
        reason = .shotgun;
    } else if (engage and boost != 0) {
        const seed = state.botChoiceHash(bot + 1 +% 257 *% rules.t5_epoch);
        const delay: u64 = @as(u64, boost) * (140 + (seed % 81)) / 100;
        if (now -% track.acquired < delay) {
            reason = .first;
        } else if (cmd.fire != 0) {
            if (track.started == 0 or now -% track.last_shot > 500) track.started = now;
            track.last_shot = now;
            const burst: u64 = 650 - boost + (seed % 151);
            const pause: u64 = @as(u64, boost) * 3 / 2;
            if (((now -% track.started) % (burst + pause)) >= burst) reason = .pause;
        }
    }

    if (riding and reason != .smoke) {
        const pass_cmd: ?*state.T5Command = if (cmd.fire != 0 and reason == .clear) cmd else null;
        if (!cavalry.check(pair[0], body, bot, if (sampled) &pos else null, pass_cmd, distance, now) and reason == .clear) {
            reason = .rider;
        }
    }
    if (view) follow(track, cmd, dt, if (engage) boost else 0, reason == .smoke or reason == .rider);
    return reason;
}

pub fn fireAt(player: Addr, input: Addr, now: u64) void {
    const i_signed = priority.t5Owned(player);
    if (i_signed < 0 or !priority.t5Active()) return;
    const i: usize = @intCast(i_signed);
    if (input != mem.repair_mod + mod_layout.active.data_bot_inputs + i * 0x1000) return;

    const bm = priority.t5BodyAndMount(player) orelse return;
    const soldier = bm.body;
    if (soldier == 0 or bm.mounted) return;
    const states = mem.spotPtr(mem.repair_mod + mod_layout.active.data_bot_states);
    if (states == 0) return;
    const st = states + i * 0x710;
    const firing = mem.spotByte(st + 0x70A) orelse return;

    const angles: [*]f32 = @ptrFromInt(input + 0x4F0);
    const view = (mem.spotInt(input + 0x4D0) & 1) != 0 and std.math.isFinite(angles[0]) and std.math.isFinite(angles[1]);
    const pressed = a5_read_action(input, A5_FIRE);
    const fire = pressed > 0.0 and std.math.isFinite(pressed);
    if (fire and firing != 1) {
        const held = a5_held(soldier);
        if (held == 0 or (held != a5Weapon(soldier, 0) and held != a5Weapon(soldier, 1))) return;
    }

    const track = &a5_tracks[i];
    const rev = @atomicLoad(i32, &rules.t5_revision, .monotonic);
    if (track.soldier != soldier or track.world != rules.t5_epoch or track.revision != rev) {
        track.* = .{ .soldier = soldier, .world = rules.t5_epoch, .revision = rev };
    }
    var command: state.T5Command = .{ .fire = if (fire) 1 else 0, .yaw = angles[0], .pitch = angles[1] };
    if (view) _ = @atomicRmw(i32, &rules.t5_aim_calls, .Add, 1, .monotonic);
    if (firing == 1) _ = @atomicRmw(i32, &rules.t5_aim_ready, .Add, 1, .monotonic);

    const reason = evaluateTarget(track, st, @intCast(i), &command, view, now);
    if (fire) {
        _ = @atomicRmw(i32, &a5_pressed, .Add, 1, .monotonic);
        if (reason != .clear) {
            releaseTrigger(input, reason);
        } else if (view) {
            rules.t5SpreadCommand(&command, @intCast(i), now);
        } else {
            _ = @atomicRmw(i32, &rules.t5_firing, .Add, 1, .monotonic);
        }
    }
    if (!view or (angles[0] == command.yaw and angles[1] == command.pitch)) return;
    angles[0] = command.yaw;
    angles[1] = command.pitch;
    const offset = mem.spotInt(priority.t5_host + 0x34a5320);
    if (offset != 0 and offset <= 0x1000 - 0x100) a5_write_yaw(input + offset, command.yaw);
    _ = @atomicRmw(i32, &rules.t5_aim_adjusted, .Add, 1, .monotonic);
}

// ---- Host Unit Tests (Smoke Cylinder Ray Intersection) ----

test "sightCrosses 3D ray vs smoke cylinder" {
    const center: state.SpotVec = .{ .x = 10.0, .y = 5.0, .z = 20.0 };

    // 1. Direct horizontal shot through center
    try std.testing.expect(sightCrosses(
        .{ .x = 0.0, .y = 5.0, .z = 20.0 },
        .{ .x = 30.0, .y = 5.0, .z = 20.0 },
        center,
    ));

    // 2. Parallel horizontal ray just inside (r = 9.4) vs just outside (r = 9.6) radius 9.5
    try std.testing.expect(sightCrosses(
        .{ .x = 0.0, .y = 5.0, .z = 29.4 },
        .{ .x = 30.0, .y = 5.0, .z = 29.4 },
        center,
    ));
    try std.testing.expect(!sightCrosses(
        .{ .x = 0.0, .y = 5.0, .z = 29.6 },
        .{ .x = 30.0, .y = 5.0, .z = 29.6 },
        center,
    ));

    // 3. Horizontal ray vertical bounds (half-height 3.5): y = 8.4 hits, y = 8.6 misses
    try std.testing.expect(sightCrosses(
        .{ .x = 0.0, .y = 8.4, .z = 20.0 },
        .{ .x = 30.0, .y = 8.4, .z = 20.0 },
        center,
    ));
    try std.testing.expect(!sightCrosses(
        .{ .x = 0.0, .y = 8.6, .z = 20.0 },
        .{ .x = 30.0, .y = 8.6, .z = 20.0 },
        center,
    ));

    // 4. Segment stops before reaching cylinder (x=0..0.4 -> closest dx=9.6 > 9.5)
    try std.testing.expect(!sightCrosses(
        .{ .x = 0.0, .y = 5.0, .z = 20.0 },
        .{ .x = 0.4, .y = 5.0, .z = 20.0 },
        center,
    ));

    // 5. Sloped ray passing above cylinder while over its XZ footprint
    try std.testing.expect(!sightCrosses(
        .{ .x = 0.0, .y = 10.0, .z = 20.0 },
        .{ .x = 30.0, .y = 14.0, .z = 20.0 },
        center,
    ));

    // 6. Sloped ray plunging diagonally through cylinder
    try std.testing.expect(sightCrosses(
        .{ .x = 0.0, .y = 12.0, .z = 20.0 },
        .{ .x = 20.0, .y = -2.0, .z = 20.0 },
        center,
    ));

    // 7. Vertical ray inside XZ footprint crossing cylinder
    try std.testing.expect(sightCrosses(
        .{ .x = 12.0, .y = 0.0, .z = 22.0 },
        .{ .x = 12.0, .y = 12.0, .z = 22.0 },
        center,
    ));
}
