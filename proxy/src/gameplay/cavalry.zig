//! Anti-cavalry AI focus limit, horse-body aim lowering, and lateral tracking lag.

const std = @import("std");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const ini = @import("../ini.zig");
const mod_layout = @import("../mod_layout.zig");
const state = @import("state.zig");
const priority = @import("priority.zig");
const rules = @import("rules.zig");
const Addr = mem.Addr;

const T5Pursuit = struct {
    shooter: Addr = 0,
    until: u64 = 0,
};

const T5Rider = struct {
    player: Addr = 0,
    body: Addr = 0,
    horse: Addr = 0,
    team: u32 = 0,
    active: [8]T5Pursuit = @splat(.{}),
    pos: state.SpotVec = .{},
    sampled: u64 = 0,
    vx: f32 = 0,
    vz: f32 = 0,
};

const T5Burst = struct {
    body: Addr = 0,
    horse: Addr = 0,
    start: u64 = 0,
    last: u64 = 0,
    lower: bool = false,
};

var t5_cavalry_lock: w.SRWLOCK = .{};

const CavState = struct {
    limit: u32 = 3,
    horse_pct: u32 = 65,
    lag: u32 = 160,
    riders: [255]T5Rider = @splat(.{}),
    bursts: [254]T5Burst = @splat(.{}),
    peak: u32 = 0,
    redirected: u32 = 0,
    blocked: u32 = 0,
    fire: u32 = 0,
    lowered: u32 = 0,
    delayed: u32 = 0,
};

var t5_cav: CavState = .{};

fn clearRiders() void {
    t5_cav.riders = @splat(.{});
    t5_cav.bursts = @splat(.{});
    t5_cav.peak = 0;
    t5_cav.redirected = 0;
    t5_cav.blocked = 0;
    t5_cav.fire = 0;
    t5_cav.lowered = 0;
    t5_cav.delayed = 0;
}

pub fn reset() void {
    w.AcquireSRWLockExclusive(&t5_cavalry_lock);
    defer w.ReleaseSRWLockExclusive(&t5_cavalry_lock);
    clearRiders();
}

pub fn readConfig(file: [*:0]const w.WCHAR) void {
    const s = w.L("OfflineAI");
    const limit = ini.profileUintSetting(file, s, w.L("CavalryFocusLimit"), 3, 8);
    const horse = ini.profileUintSetting(file, s, w.L("HorseAimPercent"), 65, 100);
    const lag = ini.profileUintSetting(file, s, w.L("CavalryLagMs"), 160, 350);
    w.AcquireSRWLockExclusive(&t5_cavalry_lock);
    clearRiders();
    t5_cav.limit = limit;
    t5_cav.horse_pct = horse;
    t5_cav.lag = lag;
    w.ReleaseSRWLockExclusive(&t5_cavalry_lock);
    log.plog("solo cavalry limit={d} horse={d} lag={d}", .{ limit, horse, lag });
}

fn trackRider(r: *T5Rider, pos: state.SpotVec, now: u64) void {
    const elapsed = now -% r.sampled;
    if (r.sampled != 0 and elapsed < 80) return;
    if (!std.math.isFinite(pos.x) or !std.math.isFinite(pos.z)) return;
    r.vx = 0;
    r.vz = 0;
    if (r.sampled != 0 and elapsed <= 500) {
        const seconds: f32 = @as(f32, @floatFromInt(elapsed)) * 0.001;
        const vx = (pos.x - r.pos.x) / seconds;
        const vz = (pos.z - r.pos.z) / seconds;
        if (vx * vx + vz * vz <= 25.0 * 25.0) {
            r.vx = vx;
            r.vz = vz;
        }
    }
    r.sampled = now;
    r.pos = pos;
}

fn focus(r: *T5Rider, shooter: Addr, now: u64) bool {
    if (t5_cav.limit == 0) return true;
    var open: ?*T5Pursuit = null;
    var used: u32 = 0;
    for (0..t5_cav.limit) |i| {
        const p = &r.active[i];
        if (p.until <= now) {
            open = p;
        } else if (p.shooter == shooter) {
            p.until = now + 800;
            return true;
        } else {
            used += 1;
        }
    }
    const slot = open orelse return false;
    slot.* = .{ .shooter = shooter, .until = now + 800 };
    if (priority.t5IsHuman(r.player, 0) and t5_cav.peak < used + 1) t5_cav.peak = used + 1;
    return true;
}

fn riderAim(cmd: *state.T5Command, bot: u32, r: *const T5Rider, distance: f32, now: u64) void {
    const local = priority.t5IsHuman(r.player, 0);
    if (local) t5_cav.fire += 1;
    if (!(distance > 0 and distance < 1000) or !std.math.isFinite(cmd.yaw) or !std.math.isFinite(cmd.pitch)) return;

    const b = &t5_cav.bursts[bot];
    if (b.body != r.body or b.horse != r.horse or now -% b.last > 300 or now -% b.start >= 1200) {
        const roll = state.botChoiceHash(@as(u32, @truncate(now)) +% bot *% 257 +% rules.t5_epoch *% 65537);
        b.* = .{
            .body = r.body,
            .horse = r.horse,
            .start = now,
            .last = now,
            .lower = (roll % 100) < t5_cav.horse_pct,
        };
    }
    b.last = now;

    const horizontal = @max(@as(f32, 3.0), distance * @cos(cmd.pitch));
    if (b.lower) {
        const drop = std.math.atan2(1.1 * @cos(cmd.pitch), @max(@as(f32, 3.0), distance - 1.1 * @sin(cmd.pitch)));
        cmd.pitch = @max(@as(f32, -1.4), cmd.pitch - drop);
        if (local) t5_cav.lowered += 1;
    }
    if (t5_cav.lag != 0 and now -% r.sampled <= 500) {
        const lateral = r.vx * @cos(cmd.yaw) + r.vz * @sin(cmd.yaw);
        if (@abs(lateral) < 0.5) return;
        const err = std.math.atan2(lateral * @as(f32, @floatFromInt(t5_cav.lag)) * 0.001, horizontal);
        cmd.yaw += @max(@as(f32, -0.18), @min(@as(f32, 0.18), err));
        const turn: f32 = 6.28318530718;
        if (cmd.yaw < 0) cmd.yaw += turn else if (cmd.yaw >= turn) cmd.yaw -= turn;
        if (local) t5_cav.delayed += 1;
    }
}

pub fn check(target: Addr, body: Addr, bot: u32, pos: ?*const state.SpotVec, cmd: ?*state.T5Command, distance: f32, now: u64) bool {
    var rider: state.T5BotView = .{};
    var infantry: state.T5BotView = .{};
    if (!priority.t5Active() or target == 0 or body == 0 or bot >= 254 or
        !priority.t5PlayerView(target, &rider) or rider.body != body or rider.vehicle == 0 or
        rider.vehicle == body or rider.slot >= 255 or !state.playingTeam(rider.team))
        return true;

    if (mem.spotPtr(mem.spotPtr(rider.vehicle + 0x210)) != priority.t5_host + 0x2cd8758 and
        rules.t5Model(rider.vehicle) != .horse)
        return true;

    const shooter = mem.spotPtr(mem.repair_mod + mod_layout.active.data_bot_players + 8 * @as(usize, bot));
    if (priority.t5Owned(shooter) != @as(i32, @intCast(bot)) or
        !priority.t5PlayerView(shooter, &infantry) or
        infantry.body == 0 or (infantry.vehicle != 0 and infantry.vehicle != infantry.body) or
        infantry.team != 3 - rider.team)
        return true;

    w.AcquireSRWLockExclusive(&t5_cavalry_lock);
    defer w.ReleaseSRWLockExclusive(&t5_cavalry_lock);

    const r = &t5_cav.riders[rider.slot];
    if (r.player != target or r.body != body or r.horse != rider.vehicle or r.team != rider.team) {
        r.* = .{ .player = target, .body = body, .horse = rider.vehicle, .team = rider.team };
    }
    if (pos) |p| trackRider(r, p.*, now);
    const allowed = focus(r, shooter, now);
    if (!allowed and priority.t5IsHuman(target, 0)) {
        if (cmd != null) t5_cav.blocked += 1 else t5_cav.redirected += 1;
    }
    if (allowed) {
        if (cmd) |c| riderAim(c, bot, r, distance, now);
    }
    return allowed;
}

pub fn report() void {
    w.AcquireSRWLockShared(&t5_cavalry_lock);
    const peak = t5_cav.peak;
    const redirected = t5_cav.redirected;
    const blocked = t5_cav.blocked;
    const fire = t5_cav.fire;
    const lowered = t5_cav.lowered;
    const delayed = t5_cav.delayed;
    w.ReleaseSRWLockShared(&t5_cavalry_lock);
    log.plog("solo rider peak={d} redirected={d} blocked={d} fire={d} lowered={d} delayed={d}", .{
        peak, redirected, blocked, fire, lowered, delayed,
    });
}
