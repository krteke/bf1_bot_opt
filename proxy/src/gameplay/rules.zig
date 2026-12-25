//! Combat damage scaling, aim spread, respawn timers, vehicle claim enforcement,
//! elite observation, world-reset orchestration, and roster polling.

const std = @import("std");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const ini = @import("../ini.zig");
const mod_layout = @import("../mod_layout.zig");
const state = @import("state.zig");
const vehicles = @import("vehicles.zig");
const elites = @import("elites.zig");
const loadout = @import("loadout.zig");
const priority = @import("priority.zig");
const server = @import("server.zig");
const cavalry = @import("cavalry.zig");
const sight = @import("sight.zig");
const tuning = @import("tuning.zig");
const behemoth = @import("behemoth.zig");
const Addr = mem.Addr;

pub const T5_CLAIM: u32 = 1;
pub const T5_HIT: u32 = 8;
pub const T5_WAIT: u32 = 16;
pub const T5_SIGHT: u32 = 512;
pub const T5_SMOKE: u32 = 1024;
pub const T5_REBUILD: u64 = @as(u64, 1) << 32;

pub var t5_features: u32 = 0;
pub var t5_world: Addr = 0;
pub var t5_epoch: u32 = 0;
pub var t5_global_driver: bool = false;
pub var t5_reporting: bool = false;
pub var t5_blocked: i32 = 0;
pub var t5_extra_ms: u32 = 0;
pub var t5_grace: u32 = 0;
pub var t5_events: bool = false;

pub var t5_counts: [4]i32 = .{ 0, 0, 0, 0 };
pub var t5_scale: [4]u32 = .{ 10000, 10000, 10000, 10000 };
pub var t5_aim_percent: u32 = 100;
pub var t5_aim_boost: bool = false;
pub var t5_damage_changed: bool = false;

pub var t5_scaled: [3]i32 = .{ 0, 0, 0 };
pub var t5_hit_calls: i32 = 0;
pub var t5_unknown: i32 = 0;
pub var t5_aim_calls: i32 = 0;
pub var t5_aim_adjusted: i32 = 0;
pub var t5_latest_hit: i64 = 0;
pub var t5_no_amount: i32 = 0;
pub var t5_aim_ready: i32 = 0;
pub var t5_firing: i32 = 0;
pub var t5_aim_spread: i32 = 0;
pub var t5_revision: i32 = 0;

var t5_hp_lock: w.SRWLOCK = .{};

const T5Health = struct {
    raw: f32 = 0,
    scaled: f32 = 0,
    before: f32 = 0,
    after: f32 = 0,
    observed: u32 = 0,
    lowered: u32 = 0,
};

var t5_hp: [2]T5Health = .{ .{}, .{} };

pub const PendingHit = struct {
    frame: ?[*]const u8 = null,
    raw: f32 = 0,
    scaled: f32 = 0,
    revision: i32 = 0,
    role: u32 = 0,
};

pub threadlocal var t5_pending_hit: PendingHit = .{};

pub fn t5ResetCombat() void {
    w.AcquireSRWLockExclusive(&t5_hp_lock);
    _ = @atomicRmw(i32, &t5_revision, .Add, 1, .acq_rel);
    t5_hp = .{ .{}, .{} };
    w.ReleaseSRWLockExclusive(&t5_hp_lock);

    @atomicStore(i32, &t5_firing, 0, .monotonic);
    @atomicStore(i32, &t5_no_amount, 0, .monotonic);
    @atomicStore(i32, &t5_aim_ready, 0, .monotonic);
    @atomicStore(i32, &t5_aim_spread, 0, .monotonic);
    for (0..3) |i| @atomicStore(i32, &t5_scaled[i], 0, .monotonic);
    @atomicStore(i64, &t5_latest_hit, 0, .monotonic);
    @atomicStore(i32, &t5_hit_calls, 0, .monotonic);
    @atomicStore(i32, &t5_unknown, 0, .monotonic);
    @atomicStore(i32, &t5_aim_calls, 0, .monotonic);
    @atomicStore(i32, &t5_aim_adjusted, 0, .monotonic);
    sight.resetStats();
}

pub fn t5ReadCombat(file: [*:0]const w.WCHAR) bool {
    const s = w.L("OfflineAI");
    const keys = [_][*:0]const w.WCHAR{
        w.L("player_damage_dealt_percent"),
        w.L("player_damage_taken_percent"),
        w.L("ai_damage_percent"),
    };
    var global = ini.profileUintSetting(file, s, w.L("soldier_damage_percent"), 100, 200);
    if (global < 50) global = 100;
    var pct: [3]u32 = .{ 100, 100, 100 };
    var changed = global != 100;
    for (0..3) |i| {
        pct[i] = ini.profileUintSetting(file, s, keys[i], 100, 300);
        if (pct[i] < 25) pct[i] = 100;
        if (pct[i] != 100) changed = true;
        @atomicStore(u32, &t5_scale[i], global * pct[i], .monotonic);
    }
    @atomicStore(u32, &t5_scale[3], global * 100, .monotonic);
    @atomicStore(bool, &t5_damage_changed, changed, .monotonic);

    const aim = ini.profileUintSetting(file, w.L("Bots"), w.L("AimErrorPercent"), 100, 400);
    const boost = w.GetPrivateProfileIntW(s, w.L("AimErrorBoost"), 0, file) == 1;
    @atomicStore(u32, &t5_aim_percent, aim, .monotonic);
    @atomicStore(bool, &t5_aim_boost, boost, .monotonic);
    t5ResetCombat();
    log.plog("solo tuning global={d} dealt={d} taken={d} bots={d} aim={d} boost={d}", .{
        global, pct[0], pct[1], pct[2], aim, @intFromBool(boost),
    });
    cavalry.readConfig(file);
    return changed;
}

fn t5NativeError() f32 {
    const p: *const volatile f32 = @ptrFromInt(mem.repair_mod + mod_layout.active.data_aim_err);
    return p.*;
}

pub fn t5SpreadCommand(command: *state.T5Command, bot: u32, now: u64) void {
    if (command.fire == 0 or !priority.t5Active() or bot >= 254) return;
    _ = @atomicRmw(i32, &t5_firing, .Add, 1, .monotonic);
    const pct = @atomicLoad(u32, &t5_aim_percent, .monotonic);
    if (pct <= 100 or !@atomicLoad(bool, &t5_aim_boost, .monotonic)) return;
    const h = state.botChoiceHash(@as(u32, @truncate((now + @as(u64, bot) * 83) / 350)) *% 257 +% bot +% 1);
    const radius = @min(@as(f32, 0.15), @as(f32, @floatFromInt(pct - 100)) * 0.0005);
    const x = (@as(f32, @floatFromInt(h & 65535)) - 32767.5) / 32767.5;
    const y = (@as(f32, @floatFromInt(h >> 16)) - 32767.5) / 32767.5;
    var yaw = command.yaw + radius * x;
    const turn: f32 = 6.28318530718;
    if (yaw < 0) yaw += turn else if (yaw >= turn) yaw -= turn;
    command.yaw = yaw;
    command.pitch = @max(@as(f32, -1.4), @min(@as(f32, 1.4), command.pitch + radius * 0.5 * y));
    _ = @atomicRmw(i32, &t5_aim_spread, .Add, 1, .monotonic);
}

fn t5GraceActive(team: u32, since: u64, now: u64) bool {
    return t5_grace != 0 and priority.t5HumanTeam(team) and now -% since < t5_grace;
}

pub fn t5Allowed(kind: vehicles.ClaimKind, team: u32, entity: Addr, seats: Addr, reserve: bool) bool {
    if (kind == .unknown or entity == 0 or !state.playingTeam(team)) return true;
    const percent = vehicles.claim_percent[@backingInt(kind)];
    const grace = t5_grace != 0 and reserve;
    if (percent == 100 and !grace) return true;
    var since: u64 = 0;
    const rank = vehicles.claimVacancy(t5_world, t5_epoch, team, @backingInt(vehicles.claim_types[@backingInt(kind)].pool), entity, seats, &since);
    if (grace and t5GraceActive(team, since, w.GetTickCount64())) return false;
    if (rank <= percent) return true;
    if (@atomicRmw(i32, &t5_blocked, .Xchg, 1, .monotonic) == 0) {
        log.plog("test5 vehicle stage=reserved kind={d} team={d} percent={d}", .{ @backingInt(kind), team, percent });
    }
    return false;
}

pub fn t5Model(entity: Addr) vehicles.ClaimKind {
    if (mem.spotPtr(mem.spotPtr(entity + 0x210)) == priority.t5_host + 0x2cd8758) return .horse;
    var model_buf: [192]u8 = @splat(0);
    const model_slice = mem.readGameString(mem.spotPtr(mem.spotPtr(entity + 0x30) + 0x1D8), &model_buf) orelse return .unknown;
    return vehicles.classifyHull(@ptrCast(&model_buf), model_slice, mem.repair_mod + mod_layout.active.fn_hull);
}

pub fn t5ClaimEnter(player: Addr, entity: Addr, seat: u32) u8 {
    if (seat == 0 and priority.t5Owned(player) >= 0) {
        if (!vehicles.claim_active and priority.t5_drive) return priority.t5_enter(player, entity, seat);
        const kind = t5Model(entity);
        if (!priority.t5_drive and @backingInt(kind) < @backingInt(vehicles.ClaimKind.mg)) return 0;
        if (vehicles.claim_active and !t5Allowed(kind, mem.spotInt(player + 0x1C34), entity, mem.spotPtr(entity + 0x1C0), false)) {
            return 0;
        }
    }
    return priority.t5_enter(player, entity, seat);
}

pub fn t5Position(body: Addr, point: *state.SpotVec) bool {
    if (body == 0) return false;
    const PosFn = *const fn (Addr, *state.SpotVec) callconv(.c) u8;
    const f: PosFn = @ptrFromInt(mem.repair_mod + mod_layout.active.fn_position);
    return f(body, point) != 0;
}

pub fn t5Ground(kind: vehicles.ClaimKind) bool {
    return @backingInt(kind) >= @backingInt(vehicles.ClaimKind.heavy) and
        @backingInt(kind) <= @backingInt(vehicles.ClaimKind.ground_transport);
}

var fixed_key_start: u64 = 0;
var fixed_key_issued: bool = false;

pub fn t5RequestFixed(player: Addr, body: Addr, team: u32, now: u64) void {
    if (!priority.t5_fixed_yield or body == 0 or !state.seatInputFocused() or !state.keyDown('E') or
        state.keyDown(w.VK_MENU) or state.keyDown(w.VK_CONTROL))
    {
        fixed_key_start = 0;
        fixed_key_issued = false;
        return;
    }
    if (fixed_key_start == 0) fixed_key_start = now;
    if (fixed_key_issued or now -% fixed_key_start < 180) return;
    fixed_key_issued = true;
    t5YieldFixed(player, body, team);
}

pub fn t5YieldFixed(player: Addr, body: Addr, team: u32) void {
    var foot: state.SpotVec = .{};
    if (!t5Position(body, &foot)) return;
    var match: i32 = -1;
    const n = mem.spotInt(mem.repair_mod + mod_layout.active.data_bot_count);
    if (n > 254) return;
    const VehInfoFn = *const fn (Addr, *anyopaque) callconv(.c) u8;
    const veh_info: VehInfoFn = @ptrFromInt(mem.repair_mod + mod_layout.active.fn_veh_info);

    for (0..n) |i| {
        const p = mem.spotPtr(mem.repair_mod + mod_layout.active.data_bot_players + 8 * i);
        var row: state.T5BotView = .{};
        if (p == 0 or !priority.t5PlayerView(p, &row) or row.team != team or row.seat != 0) continue;
        const vehicle = row.vehicle;
        if (vehicle == 0 or vehicle == row.body or priority.t5Owned(p) != @as(i32, @intCast(i))) continue;
        var live: extern union { v: state.CrewSnapshot, native: [0x170]u8 } = .{ .native = @splat(0) };
        if (veh_info(vehicle, @ptrCast(&live)) == 0 or
            live.v.entity != vehicle or live.v.count == 0 or live.v.seats == 0 or
            state.seatOccupant(&live.v, 0) != p or
            !(state.distanceXz2(foot, live.v.pos) < 9.0 and @abs(foot.y - live.v.pos.y) < 2.0) or
            @backingInt(t5Model(vehicle)) < @backingInt(vehicles.ClaimKind.mg)) continue;
        if (match >= 0) return;
        match = @intCast(i);
    }
    if (match >= 0 and mem.spotPtr(player + 0x1D18) == body) {
        priority.t5_leave(@intCast(match), 0x5bdca916);
        log.plog("test5 fixed stage=yield_requested", .{});
    }
}

const T5Sample = struct {
    player: Addr = 0,
    vehicle: Addr = 0,
    vacant: u64 = 0,
    last: state.SpotVec = .{},
    body: Addr = 0,
    team: u32 = 0,
    ready: u64 = 0,
    detached: bool = false,
    measured: bool = false,
};

var t5_samples: [255]T5Sample = @splat(.{});

fn t5TrackBody(s: *T5Sample, p: Addr, team: u32, body: Addr) void {
    if (s.player != p or s.team != team) s.* = .{ .player = p, .team = team };
    if (body != 0) {
        s.detached = false;
        s.ready = 0;
    } else if (s.body != 0) {
        s.detached = true;
    }
    s.body = body;
}

fn t5DeployReady(s: *T5Sample, player: Addr, team: u32, now: u64) bool {
    if (!s.detached or s.player != player or team != s.team) return true;
    if (s.ready == 0) s.ready = now + t5_extra_ms;
    return now >= s.ready;
}

pub fn t5Rebuild(player: Addr, bot: u32, side: u32, now: u64, at_point: bool) bool {
    const built: *u8 = @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_built + bot);
    if (built.* != 1 or loadout.t5_plan[bot].player != player or
        (!at_point and !loadout.t5_plan[bot].assigned_elite) or
        loadout.t5ForBot(player, bot, side) != null) return false;

    const cls = mem.spotInt(mem.repair_mod + mod_layout.active.data_bot_class + 4 * @as(usize, bot));
    if (cls != loadout.t5_plan[bot].cls) return false;
    if (cls >= 6 and cls <= 11 and loadout.t5_plan[bot].assigned_elite) {
        loadout.t5_plan[bot].assigned_elite = false;
        built.* = 0;
        return true;
    }
    if (!at_point or cls >= 4 or elites.elite_limit == 0 or loadout.t5_wait_body[bot] == player or
        loadout.t5_requested[side] or now < loadout.t5_kit_retry[side]) return false;

    var open: ?*loadout.T5Elite = null;
    var used: u32 = 0;
    for (0..8) |i| {
        const seat = &loadout.t5_elites[side][i];
        if (seat.player != 0 or now < seat.deadline) {
            used += 1;
        } else if (open == null) {
            open = seat;
        }
    }
    if (used >= elites.elite_limit) return false;
    loadout.t5_requested[side] = true;
    open.?.* = .{ .player = player, .bot = bot, .deadline = now + 30000 };
    built.* = 0;
    return true;
}

pub fn t5Permission(controller: Addr, player: Addr, check: state.BotSpawnPermission) u8 {
    const allowed = check(controller, player);
    var live: state.T5BotView = .{};
    if (allowed == 0 or !priority.t5Active() or (t5_extra_ms == 0 and !loadout.t5_loadout_ready) or
        !priority.t5PlayerView(player, &live) or live.body != 0) return allowed;
    const bot_signed = priority.t5Owned(player);
    if (bot_signed < 0) return allowed;
    const bot: u32 = @intCast(bot_signed);
    const team = live.team;
    const now = w.GetTickCount64();
    if (t5_extra_ms != 0 and !t5DeployReady(&t5_samples[bot], player, team, now)) return 0;
    if (!loadout.t5_loadout_ready or !state.playingTeam(team) or live.vehicle != 0 or
        mem.spotInt(mem.repair_mod + mod_layout.active.data_bot_teams + 4 * @as(usize, bot)) != team) return allowed;
    w.AcquireSRWLockExclusive(&elites.elite_lock);
    const prepare = t5Rebuild(player, bot, team - 1, now, false);
    w.ReleaseSRWLockExclusive(&elites.elite_lock);
    return if (prepare) 0 else allowed;
}

pub fn t5FinishKit(build: loadout.T5KitBuild, ok_in: u8) u8 {
    if (build.kit == 0) return ok_in;
    var ok = ok_in;
    const player = build.player;
    const bot = build.bot;
    var live: state.T5BotView = .{};
    const owner = priority.t5Owned(player) == @as(i32, @intCast(bot)) and
        priority.t5PlayerView(player, &live) and
        live.team == build.side + 1 and live.body == 0 and live.vehicle == 0 and
        mem.spotInt(mem.repair_mod + mod_layout.active.data_bot_teams + 4 * @as(usize, bot)) == live.team;
    var restored = build.role == 0;
    if (owner and build.role != 0 and mem.spotPtr(build.row) == build.role) {
        if (mem.spotPtr(player + 0x11A8) == build.kit) loadout.t5_set_role.?(player, build.role);
        restored = mem.spotPtr(player + 0x11A8) == build.role;
    }

    w.AcquireSRWLockExclusive(&elites.elite_lock);
    defer w.ReleaseSRWLockExclusive(&elites.elite_lock);
    log.current_batch = &loadout.t5_build_log;
    defer log.current_batch = null;

    if (loadout.t5ForBot(player, bot, build.side)) |seat| {
        if (seat.kit == build.kit and !seat.spawned) {
            if (!owner or !restored or ok == 0 or seat.primary == 0) {
                const reason: []const u8 = if (!owner) "owner_changed" else if (!restored) "role_restore_failed" else "build_rejected";
                loadout.t5Release(seat, w.GetTickCount64(), reason);
                ok = 0;
            } else if (build.role != 0) {
                log.plog("test5 elite team={d} bot={d} stage=role_restored", .{ build.side + 1, bot });
            }
        }
    }
    return ok;
}

pub fn t5Infantry(service: Addr, player: Addr, bot: u32, submit: state.T5Submit) u64 {
    var live: state.T5BotView = .{};
    if (!loadout.t5_loadout_ready or !priority.t5Active() or bot >= 254 or
        priority.t5Owned(player) != @as(i32, @intCast(bot)) or !priority.t5PlayerView(player, &live) or
        live.body != 0 or live.vehicle != 0 or !state.playingTeam(live.team) or
        mem.spotInt(mem.repair_mod + mod_layout.active.data_bot_teams + 4 * @as(usize, bot)) != live.team)
        return submit(service, 1);

    const side = live.team - 1;
    w.AcquireSRWLockExclusive(&elites.elite_lock);
    const rebuild = t5Rebuild(player, bot, side, w.GetTickCount64(), true);
    const seat0 = loadout.t5ForBot(player, bot, side);
    const verify = seat0 != null and seat0.?.primary != 0 and !seat0.?.spawned and !seat0.?.submitted;
    w.ReleaseSRWLockExclusive(&elites.elite_lock);
    if (rebuild) return T5_REBUILD;

    const result = submit(service, 1);
    if (verify) {
        w.AcquireSRWLockExclusive(&elites.elite_lock);
        if (loadout.t5ForBot(player, bot, side)) |seat| {
            if (!seat.spawned and !seat.submitted) {
                const now = w.GetTickCount64();
                log.current_batch = &loadout.t5_build_log;
                log.plog("test5 elite team={d} bot={d} stage=submit result={d}", .{ side + 1, bot, result });
                if (result == 0) {
                    seat.submitted = true;
                    seat.deadline = now + 30000;
                } else {
                    loadout.t5Release(seat, now, "submit_rejected");
                    _ = t5Rebuild(player, bot, side, now, false);
                }
                log.current_batch = null;
            }
        }
        w.ReleaseSRWLockExclusive(&elites.elite_lock);
    }
    return result;
}

fn t5LiveElite(seat: *const loadout.T5Elite, visual: *bool, bound: *bool) bool {
    const hp = mem.spotPtr(seat.body + 0x210);
    const health = if (hp != 0) mem.spotReadStruct(f32, hp + 0x20) orelse return false else return false;
    if (!std.math.isFinite(health) or health <= 0.0) return false;

    const offset = mem.spotInt(priority.t5_host + 0x3494f10);
    if (offset >= 0x1DE0 and offset <= 0x4000) {
        var vis_bounds: [2]Addr = .{ 0, 0 };
        if (mem.spotRead(seat.player + offset + 8, std.mem.asBytes(&vis_bounds)) and
            vis_bounds[0] != 0 and vis_bounds[1] > vis_bounds[0] and vis_bounds[1] - vis_bounds[0] <= 128 * 8)
        {
            visual.* = elites.eliteContains(elites.eliteChoices(seat.kit, 0x30), mem.spotPtr(vis_bounds[0]));
        }
    }
    const component = mem.spotPtr(seat.body + 0x8E0);
    if (mem.spotPtr(component) != priority.t5_host + 0x2c69858) return false;
    var weap_bounds: [2]Addr = .{ 0, 0 };
    if (!mem.spotRead(component + 0x7C0, std.mem.asBytes(&weap_bounds)) or
        weap_bounds[0] == 0 or weap_bounds[1] <= weap_bounds[0] or
        ((weap_bounds[1] - weap_bounds[0]) % 8) != 0 or weap_bounds[1] - weap_bounds[0] > 0x200) return false;
    const weapon = mem.spotPtr(weap_bounds[0]);
    if (mem.spotPtr(weapon) != priority.t5_host + 0x2c6e6b8) return false;
    const bp = mem.spotPtr(seat.primary + 0xC8);
    bound.* = elites.eliteBoundReference(weapon, 0x2B0, seat.primary, bp, if (bp != 0) mem.spotPtr(bp + 0x40) else 0) != 0;
    return visual.* and bound.*;
}

var t5_observe_batch: log.LogBatch = .{};

fn t5ObserveElites(now: u64, view: *const state.T5Roster) void {
    var alive: [2]u32 = .{ 0, 0 };
    var pending: u32 = 0;
    var accepted: u32 = 0;
    t5_observe_batch.used = 0;
    log.current_batch = &t5_observe_batch;

    w.AcquireSRWLockExclusive(&elites.elite_lock);
    if (loadout.t5_build_log.used != 0) {
        t5_observe_batch.used = loadout.t5_build_log.used;
        @memcpy(t5_observe_batch.text[0..t5_observe_batch.used], loadout.t5_build_log.text[0..t5_observe_batch.used]);
        loadout.t5_build_log.used = 0;
    }
    loadout.t5Refresh(now);
    loadout.t5_requested = .{ false, false };

    for (0..loadout.t5_wait_body.len) |i| {
        const p = loadout.t5_wait_body[i];
        if (p == 0) continue;
        const row: ?*const state.T5BotView = if (i < view.n) &view.bots[i] else null;
        if (row != null and row.?.player == p) {
            if (row.?.body != 0) loadout.t5_wait_body[i] = 0;
        } else if (priority.t5Owned(p) != @as(i32, @intCast(i)) or mem.spotPtr(p + 0x1D18) != 0) {
            loadout.t5_wait_body[i] = 0;
        }
    }

    for (0..2) |side_usize| {
        const side: u32 = @intCast(side_usize);
        for (0..8) |i| {
            const seat = &loadout.t5_elites[side_usize][i];
            if (seat.player == 0) continue;
            const p = seat.player;
            const row: ?*const state.T5BotView = if (seat.bot < view.n) &view.bots[seat.bot] else null;
            const known = row != null and row.?.player == p;
            const wrong_owner = if (known)
                row.?.team != side + 1
            else
                (priority.t5Owned(p) != @as(i32, @intCast(seat.bot)) or mem.spotInt(p + 0x1C34) != side + 1);
            if (wrong_owner) {
                loadout.t5Release(seat, now, "owner_changed");
                continue;
            }
            const body = if (known) row.?.body else mem.spotPtr(p + 0x1D18);
            if (seat.body != 0 and seat.body != body) {
                loadout.t5Release(seat, now, "left");
                continue;
            }
            if (!seat.spawned) {
                if (seat.body == 0 and body != 0) {
                    seat.body = body;
                    seat.deadline = now + 5000;
                }
                var visual = false;
                var bound = false;
                if (body != 0 and seat.primary != 0 and t5LiveElite(seat, &visual, &bound)) {
                    seat.spawned = true;
                    loadout.t5_total[side_usize] += 1;
                    log.plog("test5 elite team={d} bot={d} kit={s} stage=spawned", .{
                        side + 1, seat.bot, elites.elite_names[seat.kind],
                    });
                } else if (now >= seat.deadline) {
                    const bot = seat.bot;
                    log.plog("test5 elite bot={d} body={d} visual={d} primary={d} submitted={d}", .{
                        bot, @intFromBool(body != 0), @intFromBool(visual), @intFromBool(bound), @intFromBool(seat.submitted),
                    });
                    loadout.t5Release(seat, now, if (body != 0) "spawn_unverified" else "not_deployed");
                    if (body == 0 and priority.t5Owned(p) == @as(i32, @intCast(bot))) {
                        _ = t5Rebuild(p, bot, side, now, false);
                    }
                    continue;
                }
            }
            if (seat.spawned) {
                alive[side_usize] += 1;
            } else {
                pending += 1;
                if (seat.submitted) accepted += 1;
            }
        }
    }

    const st = alive[0] + 16 * alive[1] + 256 * pending + 65536 * accepted;
    if (st != loadout.t5_last_count) {
        log.plog("test5 elite count active={d}/{d} pending={d} total={d}/{d} accepted={d}", .{
            alive[0], alive[1], pending, loadout.t5_total[0], loadout.t5_total[1], accepted,
        });
        loadout.t5_last_count = st;
    }
    w.ReleaseSRWLockExclusive(&elites.elite_lock);
    log.current_batch = null;
    if (t5_observe_batch.used != 0) {
        log.writeRaw(t5_observe_batch.text[0..t5_observe_batch.used]);
        t5_observe_batch.used = 0;
    }
}

fn t5BotVictim(body: Addr) bool {
    const n = @as(*const volatile u32, @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_count)).*;
    if (n > 254) return false;
    for (0..n) |i| {
        const s = &t5_samples[i];
        if (s.body == body and priority.t5Owned(s.player) == @as(i32, @intCast(i)) and mem.spotPtr(s.player + 0x1D18) == body) {
            return true;
        }
    }
    if (n == 0) return false;
    const bots_ptr: [*]const volatile Addr = @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_players);
    for (0..n) |i| {
        const bp = bots_ptr[i];
        if (bp != 0 and mem.spotPtr(bp + 0x1D18) == body and priority.t5BotIndex(mem.spotPtr(bp + 0x38)) == i) {
            return true;
        }
    }
    return false;
}

pub fn t5Damage(hit: [*]const u8, local: *[0xD0]u8, attacker: Addr, body: Addr) [*]const u8 {
    t5_pending_hit.frame = null;
    const tuning_dmg = tuning.isDamageActive();
    const tuning_surv = tuning.isSurvivalActive();
    if (!t5_events and !tuning_dmg and !tuning_surv and !@atomicLoad(bool, &t5_damage_changed, .monotonic)) return hit;
    if (!priority.t5Active() or body == 0) return hit;
    _ = @atomicRmw(i32, &t5_hit_calls, .Add, 1, .monotonic);

    var incoming = false;
    var outgoing = false;
    var legacy_skip = false;
    if (state.alpha_server) {
        incoming = priority.t5IsHuman(0, body);
        outgoing = attacker != 0 and priority.t5IsHuman(attacker, 0);
        if ((incoming and outgoing) or (!outgoing and priority.t5Owned(attacker) < 0)) {
            if (!tuning_surv) return hit;
            legacy_skip = true;
        }
    } else {
        const player = priority.t5_human;
        const id = mem.spotPtr(mem.repair_mod + mod_layout.active.data_local_id);
        if (id == 0 or mem.spotPtr(player + 0x38) != id) return hit;
        incoming = mem.spotPtr(player + 0x1D18) == body;
        outgoing = !incoming and (attacker == player or (attacker != 0 and mem.spotPtr(attacker + 0x38) == id));
    }

    if (!t5_events and !tuning_dmg and !tuning_surv and !incoming and !outgoing and
        @atomicLoad(u32, &t5_scale[2], .monotonic) == 10000 and
        @atomicLoad(u32, &t5_scale[3], .monotonic) == 10000) return hit;

    if (!incoming and !t5BotVictim(body)) {
        if (outgoing) _ = @atomicRmw(i32, &t5_unknown, .Add, 1, .monotonic);
        return hit;
    }

    const role: u32 = if (incoming) 1 else if (outgoing) 0 else if (priority.t5Owned(attacker) >= 0) 2 else 3;
    if (!legacy_skip and t5_events) _ = @atomicRmw(i32, &t5_counts[role], .Add, 1, .monotonic);
    const legacy_mult: f32 = if (legacy_skip)
        1.0
    else
        @as(f32, @floatFromInt(@atomicLoad(u32, &t5_scale[role], .monotonic))) / 10000.0;
    const valid_wep_attacker = !legacy_skip and attacker != 0 and (outgoing or priority.t5Owned(attacker) >= 0);
    const extra_mult: f32 = if (tuning_dmg and valid_wep_attacker) tuning.damageMult(hit, attacker, outgoing) else 1.0;
    const surv_mult: f32 = if (tuning_surv) tuning.survivalDamageMult(hit, attacker, body, incoming) else 1.0;
    const total_scale: f32 = if (surv_mult == 0.0) 0.0 else legacy_mult * extra_mult * surv_mult;
    if (@abs(total_scale - 1.0) < 1e-4) return hit;

    const amount = mem.spotReadStruct(f32, @intFromPtr(hit) + 0x88) orelse {
        if (outgoing) _ = @atomicRmw(i32, &t5_no_amount, .Add, 1, .monotonic);
        return hit;
    };
    if (!std.math.isFinite(amount) or amount <= 0.0) {
        if (outgoing) _ = @atomicRmw(i32, &t5_no_amount, .Add, 1, .monotonic);
        return hit;
    }

    const result = state.scaledHitCopy(hit, local, total_scale);
    if (!legacy_skip and role < 3 and result == @as([*]const u8, local)) {
        var pair: [2]f32 = .{ amount, 0 };
        @memcpy(std.mem.asBytes(&pair[1]), result[0x88 .. 0x88 + 4]);
        if (pair[0] != pair[1]) {
            _ = @atomicRmw(i32, &t5_scaled[role], .Add, 1, .monotonic);
            if (outgoing) {
                const packed_val: i64 = @bitCast(pair);
                @atomicStore(i64, &t5_latest_hit, packed_val, .monotonic);
            }
            if (outgoing or (incoming and priority.t5Owned(attacker) >= 0)) {
                t5_pending_hit.frame = local;
                t5_pending_hit.raw = amount;
                t5_pending_hit.scaled = pair[1];
                t5_pending_hit.revision = @atomicLoad(i32, &t5_revision, .acquire);
                t5_pending_hit.role = role;
            }
        }
    }
    return result;
}

pub fn t5DamageResult(frame: [*]const u8, before: f32, after: f32) void {
    if (t5_pending_hit.frame != frame) return;
    t5_pending_hit.frame = null;
    if (!std.math.isFinite(before) or !std.math.isFinite(after) or before <= 0.0) return;
    w.AcquireSRWLockExclusive(&t5_hp_lock);
    defer w.ReleaseSRWLockExclusive(&t5_hp_lock);
    if (t5_pending_hit.revision == @atomicLoad(i32, &t5_revision, .monotonic)) {
        const hp = &t5_hp[t5_pending_hit.role];
        hp.observed += 1;
        if (before > after) {
            hp.lowered += 1;
            hp.raw = t5_pending_hit.raw;
            hp.scaled = t5_pending_hit.scaled;
            hp.before = before;
            hp.after = after;
        }
    }
}

fn t5ReportCombat() void {
    const val = @atomicLoad(i64, &t5_latest_hit, .monotonic);
    const pair: [2]f32 = @bitCast(val);
    w.AcquireSRWLockShared(&t5_hp_lock);
    const out = t5_hp[0];
    const in = t5_hp[1];
    w.ReleaseSRWLockShared(&t5_hp_lock);
    log.plog(
        "solo applied outgoing={d} incoming={d} bots={d} unmatched={d} last={d:.3}/{d:.3} aim_native={d:.2} aim_calls={d} adjusted={d} hit_calls={d} soldier=1 invalid={d} ready={d} firing={d} spread={d} hp_samples={d} hp_down={d} hit={d:.3}/{d:.3} hp={d:.3}/{d:.3} taken_samples={d} taken_down={d} taken_hit={d:.3}/{d:.3} taken_hp={d:.3}/{d:.3}",
        .{
            @atomicLoad(i32, &t5_scaled[0], .monotonic),
            @atomicLoad(i32, &t5_scaled[1], .monotonic),
            @atomicLoad(i32, &t5_scaled[2], .monotonic),
            @atomicLoad(i32, &t5_unknown, .monotonic),
            pair[0],
            pair[1],
            t5NativeError(),
            @atomicLoad(i32, &t5_aim_calls, .monotonic),
            @atomicLoad(i32, &t5_aim_adjusted, .monotonic),
            @atomicLoad(i32, &t5_hit_calls, .monotonic),
            @atomicLoad(i32, &t5_no_amount, .monotonic),
            @atomicLoad(i32, &t5_aim_ready, .monotonic),
            @atomicLoad(i32, &t5_firing, .monotonic),
            @atomicLoad(i32, &t5_aim_spread, .monotonic),
            out.observed,
            out.lowered,
            out.raw,
            out.scaled,
            out.before,
            out.after,
            in.observed,
            in.lowered,
            in.raw,
            in.scaled,
            in.before,
            in.after,
        },
    );
    cavalry.report();
    if ((t5_features & T5_SIGHT) != 0) sight.reportSight();
}

const CostTracker = struct {
    n: u32 = 0,
    samples: u32 = 0,
    ticks: i64 = 0,
    peak: i64 = 0,
    due: u64 = 0,
};

var t5_cost: CostTracker = .{};

fn t5RecordCost(now: u64, n: u32, registered: u32, start: i64) void {
    const dt = mem.spotEnter() - start;
    if (t5_cost.n != n) {
        t5_cost.n = n;
        t5_cost.samples = 0;
        t5_cost.ticks = 0;
        t5_cost.peak = 0;
    }
    t5_cost.samples += 1;
    t5_cost.ticks += dt;
    if (dt > t5_cost.peak) t5_cost.peak = dt;
    if (now < t5_cost.due) return;

    var hz: i64 = 1;
    _ = w.QueryPerformanceFrequency(&hz);
    const us: f64 = 1e6 / @as(f64, @floatFromInt(hz));
    log.plog("test5 perf roster bots={d} registered={d} samples={d} avg_us={d:.1} peak_us={d:.1} callback_tid={d} tid_changes={d} callback_max_ms={d:.2} callback_over_50ms={d}", .{
        n,
        registered,
        t5_cost.samples,
        @as(f64, @floatFromInt(t5_cost.ticks)) * us / @as(f64, @floatFromInt(t5_cost.samples)),
        @as(f64, @floatFromInt(t5_cost.peak)) * us,
        priority.t5_cadence.tid,
        priority.t5_cadence.changes,
        @as(f64, @floatFromInt(priority.t5_cadence.peak)) * us / 1000.0,
        priority.t5_cadence.over50,
    });
    priority.t5_cadence.peak = 0;
    if ((t5_features & (T5_HIT | T5_SIGHT)) != 0) t5ReportCombat();
    priority.t5_cadence.over50 = 0;
    priority.t5_cadence.changes = 0;
    t5_cost.samples = 0;
    t5_cost.ticks = 0;
    t5_cost.peak = 0;
    t5_cost.due = now + 5000;
}

var t5_spawns: u32 = 0;
var t5_losses: u32 = 0;
var t5_report: u64 = 0;
var world_next_poll: u64 = 0;

pub fn t5CheckWorldReset() Addr {
    const world = mem.spotPtr(priority.t5_host + 0x39c62e8);
    if (world != t5_world) {
        t5_world = world;
        cavalry.reset();
        if (state.alpha_server) server.t5ServerReset();

        w.AcquireSRWLockExclusive(&elites.elite_lock);
        if (loadout.t5_build_log.used != 0) {
            log.writeRaw(loadout.t5_build_log.text[0..loadout.t5_build_log.used]);
            loadout.t5_build_log.used = 0;
        }
        _ = @atomicRmw(u32, &loadout.t5_list_epoch, .Add, 1, .monotonic);
        loadout.t5_elites = .{ @splat(.{}), @splat(.{}) };
        loadout.t5_wait_body = @splat(0);
        loadout.t5_requested = .{ false, false };
        loadout.t5_kit_retry = .{ 0, 0 };
        loadout.t5_total = .{ 0, 0 };
        loadout.t5_plan = @splat(.{});
        loadout.t5_primary = @splat(0);
        loadout.t5_logged = 0;
        @atomicStore(i32, &loadout.t5_filtered, 0, .monotonic);
        @atomicStore(i32, &loadout.t5_tripwire, 0, .monotonic);
        loadout.t5_last_count = std.math.maxInt(u32);
        log.plog("test5 elite stage=world_reset", .{});
        w.ReleaseSRWLockExclusive(&elites.elite_lock);

        w.AcquireSRWLockExclusive(&sight.sight_lock);
        sight.a5_type_count = 0;
        sight.sight_clouds = @splat(.{});
        @atomicStore(u64, &sight.sight_live_until, 0, .monotonic);
        w.ReleaseSRWLockExclusive(&sight.sight_lock);

        tuning.worldReset();
        behemoth.resetWorld();
        t5ResetCombat();
        priority.t5_human = 0;
        for (0..4) |i| @atomicStore(i32, &t5_counts[i], 0, .monotonic);
        t5_epoch +%= 1;
        t5_spawns = 0;
        t5_losses = 0;
        t5_cost = .{};
        priority.t5_cadence = .{};
        t5_samples = @splat(.{});
        world_next_poll = 0;
        t5_report = 0;
    }
    return world;
}

pub fn t5UpdateWorld(manager: Addr, slots: Addr, count: u32, now: u64) void {
    const world = t5CheckWorldReset();

    if (vehicles.claim_active) vehicles.observeClaimWorld(now, world, t5_epoch);
    if (now < world_next_poll or (!t5_global_driver and !t5_reporting and t5_grace == 0 and !priority.t5_fixed_yield and
        !behemoth.isReady() and
        (priority.t5_priority & (priority.T5_SEATS | priority.T5_TEAMS)) == 0 and
        (t5_features & (T5_WAIT | T5_HIT | T5_SIGHT)) == 0)) return;
    world_next_poll = now + 400;
    t5PollRoster(manager, slots, count, now);
}

noinline fn t5PollRoster(manager: Addr, slots: Addr, count: u32, now: u64) void {
    const start = mem.spotEnter();
    var match: state.T5Match = .{};
    var view: state.T5Roster = .{};
    const first_local = !priority.t5Active();
    priority.t5_human = 0;
    if (!priority.t5Scan(slots, count, 0, &match, &view) or
        manager != mem.spotPtr(mem.spotPtr(priority.t5_host + 0x39c62e0) + 0x68))
    {
        if (state.alpha_server) server.t5ServerReset();
        return;
    }
    if (state.alpha_server) server.t5ServerRoster(&view.guests, now);
    const total_members = match.members[0] + match.members[1] + match.members[2];
    const humans: u32 = if (state.alpha_server) view.guests.count else 1;
    const registered = total_members -% humans;
    if (first_local and !state.alpha_server) {
        log.plog("test5 roster local=1 teams={d}/{d}", .{ match.members[1], match.members[2] });
    }

    const sample = (t5_reporting or t5_events) and now >= t5_report;
    const n = view.n;
    var alive: u32 = 0;
    var mounted: u32 = 0;
    var walking: u32 = 0;
    var still: u32 = 0;
    priority.t5_human = match.local;
    priority.t5_local_slot = match.local_slot;

    if (sight.sight_smoke or tuning.isInitialized()) {
        if (priority.t5_human != 0) sight.inventory(priority.t5_human, mem.spotPtr(priority.t5_human + 0x1D18), -1);
        for (0..view.guests.count) |i| {
            const g = &view.guests.players[i];
            if (priority.t5GuestLive(g, view.guests.slots)) sight.inventory(g.player, g.body, -1);
        }
        if (!state.alpha_server and tuning.isInitialized()) {
            tuning.syncLocalClientWeapons();
        }
    }
    if (loadout.t5_loadout_ready) t5ObserveElites(now, &view);

    const track = t5_global_driver or t5_reporting or t5_extra_ms != 0 or (t5_features & T5_HIT) != 0 or sight.sight_smoke or tuning.isInitialized();
    if (n < t5_cost.n) {
        for (n..t5_cost.n) |k| t5_samples[k] = .{};
    }

    if (track) {
        for (0..n) |i_usize| {
            const i: u32 = @intCast(i_usize);
            const row = &view.bots[i_usize];
            const p = row.player;
            if (p == 0) {
                t5_samples[i_usize] = .{};
                continue;
            }
            const team = row.team;
            const body = row.body;
            var vehicle = row.vehicle;
            if (body == vehicle) vehicle = 0;
            const s = &t5_samples[i_usize];
            const last = if (s.player == p) s.body else 0;
            t5TrackBody(s, p, team, body);
            if ((sight.sight_smoke or tuning.isInitialized()) and body != 0 and vehicle == 0) sight.inventory(p, body, @intCast(i));
            if (s.vehicle != vehicle) {
                s.vehicle = vehicle;
                s.vacant = 0;
                s.measured = false;
            }
            if (body != 0) alive += 1;
            if (vehicle != 0) mounted += 1;
            if (last != 0 and body == 0) t5_losses += 1;
            if (last == 0 and body != 0) t5_spawns += 1;
            if (body == 0) s.measured = false;
            if (sample and t5_reporting and body != 0 and vehicle == 0) {
                var pos: state.SpotVec = .{};
                if (t5Position(body, &pos)) {
                    if (s.measured) {
                        if (state.distanceXz2(pos, s.last) >= 1.0) walking += 1 else still += 1;
                    }
                    s.last = pos;
                    s.measured = true;
                }
            }
            if (!t5_global_driver or vehicle == 0 or body == 0 or !state.playingTeam(team) or
                priority.t5_swap.vehicle == vehicle or priority.t5_driver.vehicle == vehicle) continue;
            const seat = row.seat;
            var v: state.CrewSnapshot = .{};
            if (seat == 0 or !priority.t5Vehicle(vehicle, &v) or seat >= v.count or
                state.seatOccupant(&v, seat) != p or state.seatOccupant(&v, 0) != 0)
            {
                s.vacant = 0;
                continue;
            }
            if (s.vacant == 0) s.vacant = now;
            if (now < s.vacant + priority.t5_driver_delay) continue;
            s.vacant = now + 1500;
            const kind = t5Model(vehicle);
            if (!t5Ground(kind) or !t5Allowed(kind, team, vehicle, v.seats, false)) continue;
            var first = true;
            for (1..seat) |j| {
                if (priority.t5Owned(state.seatOccupant(&v, @intCast(j))) >= 0) {
                    first = false;
                    break;
                }
            }
            if (first and priority.t5Owned(p) == @as(i32, @intCast(i)) and
                mem.spotPtr(p + 0x1D38) == vehicle and mem.spotPtr(p + 0x1D18) == body and
                mem.spotInt(p + 0x1C34) == team and mem.spotInt(p + 0x1D30) == seat and
                state.seatOccupant(&v, seat) == p and state.seatOccupant(&v, 0) == 0)
            {
                _ = priority.t5_enter(p, vehicle, 0);
                log.plog("test5 takeover seat={d} confirmed={d}", .{ seat, @intFromBool(state.seatOccupant(&v, 0) == p) });
            }
        }
    }

    if (sample) {
        if (t5_events) {
            log.plog("test5 combat outgoing={d} incoming={d} bots={d} other={d}", .{
                @atomicRmw(i32, &t5_counts[0], .Xchg, 0, .monotonic),
                @atomicRmw(i32, &t5_counts[1], .Xchg, 0, .monotonic),
                @atomicRmw(i32, &t5_counts[2], .Xchg, 0, .monotonic),
                @atomicRmw(i32, &t5_counts[3], .Xchg, 0, .monotonic),
            });
        }
        if (t5_reporting) {
            log.plog("test5 sample bots={d} alive={d} mounted={d} moving={d} still={d} appeared={d} disappeared={d}", .{
                n, alive, mounted, walking, still, t5_spawns, t5_losses,
            });
        }
        t5_spawns = 0;
        t5_losses = 0;
        t5_report = now + 5000;
    }
    t5RecordCost(now, n, registered, start);
}
