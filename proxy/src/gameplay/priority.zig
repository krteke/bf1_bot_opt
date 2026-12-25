//! Roster scan, seat priority (F1-F8/F9), driver takeover, team switching (F10), and bot naming.

const std = @import("std");
const protocol = @import("protocol");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const ini = @import("../ini.zig");
const mod_layout = @import("../mod_layout.zig");
const state = @import("state.zig");
const vehicles = @import("vehicles.zig");
const loadout = @import("loadout.zig");
const rules = @import("rules.zig");
const server = @import("server.zig");
const behemoth = @import("behemoth.zig");
const Addr = mem.Addr;

pub const T5_SEATS: u32 = 1;
pub const T5_TEAMS: u32 = 2;
pub const T5_NAMES: u32 = 4;
pub const T5_WORLD: u32 = 8;

pub const T5_BOT_BASE: u64 = 0x4246314400000000;

pub var t5_priority: u32 = 0;
pub var t5_host: Addr = 0;
pub var t5_human: Addr = 0;
pub var t5_local_slot: u32 = 0;

pub var t5_enter: state.NativeSeatEnter = undefined;
pub var t5_change: state.NativeTeam = undefined;
pub var t5_squad: *const fn (Addr) callconv(.c) u32 = undefined;
pub var t5_set_squad: *const fn (Addr, Addr, u32, u32) callconv(.c) u8 = undefined;
pub var t5_assign: *const fn (Addr, u32) callconv(.c) void = undefined;
pub var t5_leave: *const fn (u32, u32) callconv(.c) void = undefined;
pub var a5_dismount: ?*const fn (Addr, u8, u8) callconv(.c) u8 = null;

pub const PendingTeam = struct {
    player: Addr = 0,
    target: u32 = 0,
    due: u64 = 0,
};

pub var t5_pending_team: PendingTeam = .{};
pub var t5_swap: state.SeatRequest = .{};
pub var t5_driver_delay: u32 = 1500;
pub var t5_fixed_yield: bool = false;
pub var t5_drive: bool = true;

pub const DriverVacancy = struct {
    player: Addr = 0,
    vehicle: Addr = 0,
    seat: u32 = 0,
    due: u64 = 0,
};

pub var t5_driver: DriverVacancy = .{};

pub var t5_guests: state.T5Guests = .{};
var t5_guest_lock: w.SRWLOCK = .{};
var t5_server_ready: i32 = 0;

pub const Cadence = struct {
    last: i64 = 0,
    peak: i64 = 0,
    over50: u32 = 0,
    changes: u32 = 0,
    tid: w.DWORD = 0,
};

pub var t5_cadence: Cadence = .{};
var cadence_threshold: i64 = 0;

pub const BodyMount = struct {
    body: Addr = 0,
    vehicle: Addr = 0,
    mounted: bool = false,
};

/// Reads player `body` (0x1D18) and `vehicle` (0x1D38) in a single 0x28-byte ReadProcessMemory call.
pub fn t5BodyAndMount(player: Addr) ?BodyMount {
    var fields: [0x28]u8 = undefined;
    if (!mem.spotRead(player + 0x1D18, &fields)) return null;
    var body: Addr = 0;
    var vehicle: Addr = 0;
    @memcpy(std.mem.asBytes(&body), fields[0..8]);
    @memcpy(std.mem.asBytes(&vehicle), fields[0x20..0x28]);
    return .{
        .body = body,
        .vehicle = vehicle,
        .mounted = vehicle != 0 and vehicle != body,
    };
}

pub fn t5Mounted(player: Addr) bool {
    const bm = t5BodyAndMount(player) orelse return false;
    return bm.mounted;
}

pub fn t5BotIndex(id: Addr) u32 {
    return if ((id & ~@as(Addr, 255)) == T5_BOT_BASE) @as(u32, @intCast(id & 255)) -% 1 else std.math.maxInt(u32);
}

pub fn t5Owned(player: Addr) i32 {
    if (player == 0 or player == std.math.maxInt(Addr) or mem.repair_mod == 0) return -1;
    const i = t5BotIndex(mem.spotPtr(player + 0x38));
    const bot_count = @as(*const volatile u32, @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_count)).*;
    if (i >= protocol.MAX_BOTS or i >= bot_count) return -1;
    const owner = @as(*const volatile Addr, @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_players + 8 * @as(usize, i))).*;
    if (owner != player) return -1;
    return @intCast(i);
}

pub fn t5Active() bool {
    return if (state.alpha_server) @atomicLoad(i32, &t5_server_ready, .acquire) != 0 else t5_human != 0;
}

pub fn t5PublishGuests(next: ?*const state.T5Guests) void {
    w.AcquireSRWLockExclusive(&t5_guest_lock);
    defer w.ReleaseSRWLockExclusive(&t5_guest_lock);
    if (next) |n| {
        t5_guests.slots = n.slots;
        t5_guests.count = n.count;
        t5_guests.teams = n.teams;
        @memcpy(t5_guests.players[0..n.count], n.players[0..n.count]);
    } else {
        t5_guests.count = 0;
        t5_guests.teams = 0;
    }
    @atomicStore(i32, &t5_server_ready, if (next != null) 1 else 0, .release);
}

pub fn t5GuestLive(g: *const state.T5Guest, slots: Addr) bool {
    return mem.spotPtr(slots + 8 * @as(usize, g.slot)) == g.player and
        mem.spotPtr(g.player + 0x38) == g.id and
        mem.spotInt(g.player + 0x1D08) == g.slot;
}

pub fn t5IsHuman(player: Addr, body: Addr) bool {
    if (!state.alpha_server) return player != 0 and player == t5_human;
    var g: state.T5Guest = .{};
    w.AcquireSRWLockShared(&t5_guest_lock);
    const slots = t5_guests.slots;
    for (0..t5_guests.count) |i| {
        const p = &t5_guests.players[i];
        const match = if (player != 0) p.player == player else (body != 0 and mem.spotPtr(p.player + 0x1D18) == body);
        if (match) {
            g = p.*;
            break;
        }
    }
    w.ReleaseSRWLockShared(&t5_guest_lock);
    return g.player != 0 and t5GuestLive(&g, slots) and (body == 0 or mem.spotPtr(g.player + 0x1D18) == body);
}

pub fn t5HumanTeam(team: u32) bool {
    if (!state.alpha_server) return t5_human != 0 and mem.spotInt(t5_human + 0x1C34) == team;
    w.AcquireSRWLockShared(&t5_guest_lock);
    defer w.ReleaseSRWLockShared(&t5_guest_lock);
    return (t5_guests.teams & (@as(u32, 1) << @intCast(team))) != 0;
}

pub fn t5PlayerView(p: Addr, b: *state.T5BotView) bool {
    var fields: [0x1D40 - 0x1C34]u8 = undefined;
    if (!mem.spotRead(p + 0x1C34, &fields)) return false;
    b.player = p;
    @memcpy(std.mem.asBytes(&b.team), fields[0..4]);
    @memcpy(std.mem.asBytes(&b.slot), fields[0x1D08 - 0x1C34 ..][0..4]);
    @memcpy(std.mem.asBytes(&b.body), fields[0x1D18 - 0x1C34 ..][0..8]);
    @memcpy(std.mem.asBytes(&b.seat), fields[0x1D30 - 0x1C34 ..][0..4]);
    @memcpy(std.mem.asBytes(&b.vehicle), fields[0x1D38 - 0x1C34 ..][0..8]);
    return true;
}

pub fn t5Scan(slots: Addr, count: u32, target: u32, match: *state.T5Match, view: ?*state.T5Roster) bool {
    var roster: [255]Addr = undefined;
    const id: Addr = if (state.alpha_server) 0 else mem.spotPtr(mem.repair_mod + mod_layout.active.data_local_id);
    if ((!state.alpha_server and (id == 0 or (id & ~@as(Addr, 255)) == T5_BOT_BASE)) or
        slots == 0 or count == 0 or count > 255 or
        !mem.spotRead(slots, std.mem.sliceAsBytes(roster[0..count])))
        return false;

    var owners: [protocol.MAX_BOTS]Addr = undefined;
    if (view) |v| {
        v.guests.slots = slots;
        v.n = mem.spotInt(mem.repair_mod + mod_layout.active.data_bot_count);
        if (v.n > owners.len or (v.n != 0 and
            !mem.spotRead(mem.repair_mod + mod_layout.active.data_bot_players, std.mem.sliceAsBytes(owners[0..v.n]))))
            return false;
    }

    var best: u32 = 0;
    for (0..count) |i_usize| {
        const i: u32 = @intCast(i_usize);
        const p = roster[i_usize];
        if (p == 0) continue;
        if (view) |v| {
            var row: state.T5BotView = .{};
            if (!t5PlayerView(p, &row) or row.slot != i or row.team > 2) return false;
            const identity = mem.spotPtr(p + 0x38);
            if (state.alpha_server and (identity & ~@as(Addr, 255)) != T5_BOT_BASE) {
                if (identity == 0 or identity == std.math.maxInt(Addr)) return false;
                for (0..v.n) |j| if (owners[j] == p) return false;
                const guests = &v.guests;
                for (0..guests.count) |j| if (guests.players[j].id == identity) return false;
                guests.players[guests.count] = .{
                    .player = p,
                    .id = identity,
                    .body = row.body,
                    .vehicle = row.vehicle,
                    .slot = i,
                    .team = row.team,
                };
                guests.count += 1;
                guests.teams |= @as(u32, 1) << @intCast(row.team);
            } else if (!state.alpha_server and identity == id) {
                if (match.local != 0) return false;
                match.local = p;
                match.local_slot = i;
            } else {
                const bot = t5BotIndex(identity);
                if (bot >= v.n or owners[bot] != p or v.bots[bot].player != 0) return false;
                v.bots[bot] = row;
            }
            match.members[row.team] += 1;
            continue;
        }

        var row: state.T5BotView = .{};
        if (!t5PlayerView(p, &row) or row.slot != i or row.team > 2) return false;
        const team = row.team;
        match.members[team] += 1;
        const identity = mem.spotPtr(p + 0x38);
        if (state.alpha_server and (identity & ~@as(Addr, 255)) != T5_BOT_BASE) {
            if (!t5IsHuman(p, 0)) return false;
            if (p == match.requester) match.local = p;
            continue;
        }
        if (!state.alpha_server and identity == id) {
            if (match.local != 0) return false;
            match.local = p;
            continue;
        }
        const bot_signed = t5Owned(p);
        if (bot_signed < 0) return false;
        const bot: u32 = @intCast(bot_signed);
        const mounted = row.vehicle != 0 and row.vehicle != row.body;
        if (target == 0 or team != target or mounted or
            mem.spotInt(mem.repair_mod + mod_layout.active.data_bot_teams + 4 * @as(usize, bot)) != team) continue;
        if (loadout.t5ForBot(p, bot, team - 1) != null) continue;
        const rank: u32 = if (row.body != 0) 1 else 2;
        if (rank >= best) {
            best = rank;
            match.candidate = p;
        }
    }
    return (state.alpha_server and view != null) or match.local != 0;
}

pub fn t5Match(slots: Addr, count: u32, target: u32, match: *state.T5Match) bool {
    return t5Scan(slots, count, target, match, null);
}

fn t5Transfer(bot: Addr, from: u32, to: u32) bool {
    const i_signed = t5Owned(bot);
    if (i_signed < 0) return false;
    const i: usize = @intCast(i_signed);
    if (mem.spotInt(bot + 0x1C34) != from or t5Mounted(bot) or
        mem.spotInt(mem.repair_mod + mod_layout.active.data_bot_teams + 4 * i) != from) return false;
    if (mem.spotPtr(bot + 0x1D18) != 0) {
        _ = t5_change(t5_host + 0x3a06cf0, bot, to, 1, 0);
    } else {
        t5_assign(bot, to);
    }
    if (mem.spotInt(bot + 0x1C34) != to) return false;
    @as(*u32, @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_teams + 4 * i)).* = to;
    @as(*u8, @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_built + i)).* = 0;
    return true;
}

fn t5Open(manager: Addr, player: Addr, from: u32, expected: u32) bool {
    var check: state.T5Match = .{ .requester = player };
    return manager == mem.spotPtr(mem.spotPtr(t5_host + 0x39c62e0) + 0x68) and
        t5Match(mem.spotPtr(manager + 0x2C0), mem.spotInt(manager + 0x10), 0, &check) and
        check.local == player and mem.spotInt(player + 0x1C34) == from and
        mem.spotPtr(player + 0x1D18) == 0 and mem.spotPtr(player + 0x1D38) == 0 and
        check.members[3 - from] == expected and expected < check.members[from];
}

pub fn t5Team(service: Addr, player: Addr, to: u32, flag: u8, check_capacity: u8) u8 {
    _ = check_capacity;
    const manager = mem.spotPtr(mem.spotPtr(t5_host + 0x39c62e0) + 0x68);
    const from = mem.spotInt(player + 0x1C34);
    var match: state.T5Match = .{ .requester = player };
    if (service != t5_host + 0x3a06cf0 or !state.playingTeam(from) or to != 3 - from or
        !t5Match(mem.spotPtr(manager + 0x2C0), mem.spotInt(manager + 0x10), to, &match) or
        player != match.local)
    {
        log.plog("test5 team from={d} to={d} confirmed=0 reason=roster", .{ from, to });
        return 0;
    }

    const bot = match.candidate;
    const moved = bot != 0 and match.members[to] >= match.members[from] and t5Transfer(bot, to, from);
    const expected = match.members[to] - @intFromBool(moved);
    if (t5_swap.player == player) t5_swap = .{};
    if (t5_driver.player == player) t5_driver.due = 0;

    _ = t5_change(service, player, to, flag, 0);
    var squad: u32 = 0;
    var step: u32 = 0;
    if (t5Open(manager, player, from, expected)) {
        squad = t5_squad(player);
        if (squad != 0 and squad <= 32) {
            _ = t5_set_squad(service, player, 0, 0);
            if (t5Open(manager, player, from, expected) and t5_squad(player) == 0) {
                step = 1;
                _ = t5_change(service, player, to, flag, 0);
            }
        }
        if (squad <= 32 and t5Open(manager, player, from, expected) and t5_squad(player) == 0) {
            step = 2;
            t5_assign(player, to);
        }
    }
    const changed = mem.spotInt(player + 0x1C34) == to;
    if (!changed) {
        if (squad != 0 and squad <= 32 and t5Open(manager, player, from, expected) and t5_squad(player) == 0) {
            _ = t5_set_squad(service, player, squad, 0);
        }
        if (moved and !t5Transfer(bot, from, to)) log.plog("test5 priority: bot team rollback failed", .{});
    }
    t5_pending_team.player = if (changed) player else 0;
    t5_pending_team.target = to;
    t5_pending_team.due = w.GetTickCount64() + 750;
    log.plog("test5 team from={d} to={d} before={d}/{d} swap={d} confirmed={d} step={d} squad={d}", .{
        from, to, match.members[1], match.members[2], @intFromBool(moved), @intFromBool(changed), step, squad,
    });
    return if (changed) 1 else 0;
}

pub fn t5CheckTeam(slots: Addr, count: u32, now: u64) void {
    if (t5_pending_team.player == 0 or now < t5_pending_team.due) return;
    var m: state.T5Match = .{ .requester = t5_pending_team.player };
    if (t5Match(slots, count, 0, &m) and m.local == t5_pending_team.player) {
        const actual = mem.spotInt(m.local + 0x1C34);
        log.plog("test5 team check target={d} actual={d} teams={d}/{d} confirmed={d}", .{
            t5_pending_team.target, actual, m.members[1], m.members[2], @intFromBool(actual == t5_pending_team.target),
        });
    } else {
        log.plog("test5 team check unavailable", .{});
    }
    t5_pending_team.player = 0;
}

pub fn t5Vehicle(vehicle: Addr, v: *state.CrewSnapshot) bool {
    var bounds: [2]Addr = .{ 0, 0 };
    if (!mem.spotRead(vehicle + 0x1C0, std.mem.asBytes(&bounds)) or bounds[0] == 0 or bounds[1] <= bounds[0] or
        bounds[1] - bounds[0] > 64 * @sizeOf(Addr) or ((bounds[1] - bounds[0]) % @sizeOf(Addr)) != 0)
        return false;
    v.seats = bounds[0];
    v.count = @intCast((bounds[1] - bounds[0]) / @sizeOf(Addr));
    return true;
}

pub fn a5Giant(vehicle: Addr, team: u32) bool {
    return a5_dismount != null and vehicle != 0 and state.playingTeam(team) and
        mem.spotInt(vehicle + 0x154) == team and rules.t5Model(vehicle) == .behemoth;
}

pub fn a5Exit(player: Addr, vehicle: Addr, seat: u32, v: *const state.CrewSnapshot) bool {
    if (seat >= v.count or state.seatOccupant(v, seat) != player or
        mem.spotPtr(player + 0x1D38) != vehicle or mem.spotInt(player + 0x1D30) != seat or
        mem.spotPtr(player + 0x1D58) != vehicle or mem.spotInt(player + 0x1D50) != seat)
        return false;
    _ = a5_dismount.?(player, 0, 1);
    return state.seatOccupant(v, seat) == 0 and mem.spotPtr(player + 0x1D38) != vehicle;
}

pub fn t5Seat(player: Addr, vehicle: Addr, keys: u32, now: u64) void {
    const r = &t5_swap;
    var v: state.CrewSnapshot = .{};
    const team = mem.spotInt(player + 0x1C34);
    const from = mem.spotInt(player + 0x1D30);
    if (vehicle == 0 or !state.playingTeam(team) or !t5Vehicle(vehicle, &v) or from >= v.count or
        mem.spotPtr(player + 0x1D38) != vehicle or state.seatOccupant(&v, from) != player)
    {
        r.* = .{};
        return;
    }

    if (r.vehicle == 0 and keys != 0) {
        const to: u32 = @ctz(keys);
        if (to == from or to >= v.count) return;
        const bot = state.seatOccupant(&v, to);
        if (bot == 0) {
            _ = t5_enter(player, vehicle, to);
            log.plog("test5 seat from={d} to={d} confirmed={d} refill=0", .{
                from, to, @intFromBool(state.seatOccupant(&v, to) == player and mem.spotInt(player + 0x1D30) == to),
            });
            return;
        }
        const i_signed = t5Owned(bot);
        if (i_signed < 0 or mem.spotInt(bot + 0x1C34) != team or mem.spotPtr(bot + 0x1D38) != vehicle or
            mem.spotInt(bot + 0x1D30) != to) return;
        r.* = .{
            .player = player,
            .vehicle = vehicle,
            .seats = v.seats,
            .bot = bot,
            .from = from,
            .to = to,
            .team = team,
            .expires = now + 2200,
            .retry_at = 0,
        };
        var accepted = false;
        for (1..v.count) |j_usize| {
            const j: u32 = @intCast(j_usize);
            if (state.seatOccupant(&v, j) == 0) {
                accepted = t5_enter(bot, vehicle, j) != 0 or state.seatOccupant(&v, j) == bot;
                break;
            }
        }
        if (!accepted and state.seatOccupant(&v, to) == bot) {
            if (a5Giant(vehicle, team)) {
                _ = a5Exit(bot, vehicle, to, &v);
            } else {
                t5_leave(@intCast(i_signed), 0x5bdca916);
            }
        }
        log.plog("test5 seat from={d} to={d} pending=1", .{ from, to });
    }

    if (r.vehicle == 0) return;
    const bot = r.bot;
    if (now >= r.expires or r.player != player or r.vehicle != vehicle or r.seats != v.seats or
        r.team != team or r.to >= v.count or r.from >= v.count or (from != r.from and from != r.to) or
        t5Owned(bot) < 0 or mem.spotInt(bot + 0x1C34) != team)
    {
        log.plog("test5 seat from={d} to={d} cancelled=1", .{ r.from, r.to });
        r.* = .{};
        return;
    }
    const other = mem.spotPtr(bot + 0x1D38);
    if (other != 0 and other != vehicle and other != mem.spotPtr(bot + 0x1D18)) {
        log.plog("test5 seat from={d} to={d} cancelled=1", .{ r.from, r.to });
        r.* = .{};
        return;
    }
    if (from == r.from) {
        const current = state.seatOccupant(&v, r.to);
        if (current == bot or now < r.retry_at) return;
        if (current != 0) {
            log.plog("test5 seat from={d} to={d} cancelled=1", .{ r.from, r.to });
            r.* = .{};
            return;
        }
        r.retry_at = now + 120;
        _ = t5_enter(player, vehicle, r.to);
        if (state.seatOccupant(&v, r.to) != player or mem.spotInt(player + 0x1D30) != r.to) return;
        r.retry_at = 0;
    }
    if (state.seatOccupant(&v, r.from) == 0 and now >= r.retry_at) {
        r.retry_at = now + 150;
        _ = rules.t5ClaimEnter(bot, vehicle, r.from);
    }
    if (state.seatOccupant(&v, r.from) == bot and mem.spotPtr(bot + 0x1D38) == vehicle and
        mem.spotInt(bot + 0x1D30) == r.from)
    {
        log.plog("test5 seat from={d} to={d} confirmed=1 refill=1", .{ r.from, r.to });
        r.* = .{};
    }
}

pub fn t5Vacancy(player: Addr, vehicle: Addr, now: u64) void {
    const seat: u32 = if (vehicle != 0) mem.spotInt(player + 0x1D30) else std.math.maxInt(u32);
    if (vehicle == 0 or seat == 0 or t5_swap.vehicle != 0 or player != t5_driver.player or vehicle != t5_driver.vehicle) {
        t5_driver.due = 0;
    } else if (t5_driver.seat == 0) {
        t5_driver.due = now + t5_driver_delay;
    }
    t5_driver.player = player;
    t5_driver.vehicle = vehicle;
    t5_driver.seat = seat;
}

pub fn t5Takeover(player: Addr, vehicle: Addr) void {
    var v: state.CrewSnapshot = .{};
    const team = mem.spotInt(player + 0x1C34);
    const seat = mem.spotInt(player + 0x1D30);
    if (!state.playingTeam(team) or seat == 0 or !t5Vehicle(vehicle, &v) or seat >= v.count or
        state.seatOccupant(&v, seat) != player or state.seatOccupant(&v, 0) != 0) return;
    for (1..v.count) |j_usize| {
        const j: u32 = @intCast(j_usize);
        const p = state.seatOccupant(&v, j);
        if (p == player or t5Owned(p) < 0 or mem.spotPtr(p + 0x1D38) != vehicle or
            mem.spotInt(p + 0x1D30) != j or mem.spotInt(p + 0x1C34) != team) continue;
        _ = rules.t5ClaimEnter(p, vehicle, 0);
        log.plog("test5 takeover seat={d} confirmed={d}", .{ j, @intFromBool(state.seatOccupant(&v, 0) == p) });
        break;
    }
}

fn a5Board(player: Addr, team: u32) bool {
    const n = mem.spotInt(mem.repair_mod + mod_layout.active.data_veh_count);
    if (n > 512 or mem.spotPtr(player + 0x1D18) == 0 or t5Mounted(player)) return false;
    var full: Addr = 0;
    var bot: Addr = 0;
    var table: Addr = 0;
    var first: u32 = 0;

    for (0..n) |i| {
        var row: state.CrewSnapshot = .{};
        var v: state.CrewSnapshot = .{};
        if (!mem.spotRead(mem.repair_mod + mod_layout.active.data_veh_list + i * @sizeOf(state.CrewSnapshot), std.mem.asBytes(&row))) continue;
        if (row.entity == 0 or row.team != team or !a5Giant(row.entity, team) or !t5Vehicle(row.entity, &v) or
            row.seats != v.seats or row.count != v.count) continue;
        for (0..v.count) |j_usize| {
            const j: u32 = @intCast(j_usize);
            const who = state.seatOccupant(&v, j);
            if (who == 0) {
                _ = t5_enter(player, row.entity, j);
                if (state.seatOccupant(&v, j) == player and mem.spotPtr(player + 0x1D38) == row.entity) return true;
                if (t5Mounted(player)) return false;
            } else if (t5Owned(who) >= 0 and mem.spotInt(who + 0x1C34) == team and (full == 0 or (first == 0 and j != 0))) {
                full = row.entity;
                table = v.seats;
                first = j;
                bot = who;
            }
        }
    }

    var v: state.CrewSnapshot = .{};
    if (full == 0 or !a5Giant(full, team) or !t5Vehicle(full, &v) or v.seats != table or
        t5Owned(bot) < 0 or mem.spotInt(bot + 0x1C34) != team or !a5Exit(bot, full, first, &v))
        return false;
    if (state.seatOccupant(&v, first) == 0) _ = t5_enter(player, full, first);
    if (state.seatOccupant(&v, first) == player and mem.spotPtr(player + 0x1D38) == full) return true;
    if (state.seatOccupant(&v, first) == 0 and t5Owned(bot) >= 0) _ = t5_enter(bot, full, first);
    return false;
}

pub fn a5VehicleRequest(live: *const state.T5BotView, op: u32) void {
    const p = live.player;
    const vehicle = live.vehicle;
    if (a5_dismount == null or (t5_priority & T5_SEATS) == 0 or !state.playingTeam(live.team) or live.body == 0) return;
    var ok = false;
    if (op == 11 and (vehicle == 0 or vehicle == live.body)) {
        ok = a5Board(p, live.team);
    } else if (op == 12 and vehicle != 0 and vehicle != live.body and a5Giant(vehicle, live.team)) {
        var v: state.CrewSnapshot = .{};
        if (t5_swap.player == p) t5_swap = .{};
        if (t5Vehicle(vehicle, &v)) ok = a5Exit(p, vehicle, live.seat, &v);
    }
    log.plog("alpha5 behemoth action={d} confirmed={d}", .{ op, @intFromBool(ok) });
}

pub fn t5MeasureGap(start: i64, tid: w.DWORD) void {
    if (cadence_threshold == 0) {
        var hz: i64 = 1;
        _ = w.QueryPerformanceFrequency(&hz);
        cadence_threshold = @divTrunc(hz, 20);
    }
    if (t5_cadence.last != 0) {
        const gap = start - t5_cadence.last;
        if (gap > t5_cadence.peak) t5_cadence.peak = gap;
        if (gap > cadence_threshold) t5_cadence.over50 += 1;
        if (t5_cadence.tid != tid) t5_cadence.changes += 1;
    }
    t5_cadence.tid = tid;
    t5_cadence.last = start;
}

var solo_f10_held: bool = false;
var solo_f9_toggle: bool = false;
var solo_b_held: bool = false;

pub fn t5HandleRoster(manager: Addr, slots: Addr, count: u32) void {
    const now = w.GetTickCount64();
    if (mem.spotPtr(mem.repair_mod + mod_layout.active.host_base) != t5_host) return;
    t5CheckTeam(slots, count, now);
    rules.t5UpdateWorld(manager, slots, count, now);
    if (state.alpha_server) {
        server.t5ServerInput(slots, count, now);
        return;
    }
    if ((t5_priority & (T5_SEATS | T5_TEAMS)) == 0 and !t5_fixed_yield and !behemoth.isReady()) return;

    const local = t5_human;
    const slot = t5_local_slot;
    var live: state.T5BotView = .{};
    if (local == 0 or slot >= count or mem.spotPtr(slots + 8 * @as(usize, slot)) != local or
        mem.spotPtr(local + 0x38) != mem.spotPtr(mem.repair_mod + mod_layout.active.data_local_id) or
        !t5PlayerView(local, &live) or live.slot != slot)
    {
        t5_swap = .{};
        solo_b_held = false;
        t5Vacancy(0, 0, now);
        _ = state.seatKeys(0);
        return;
    }

    var vehicle = live.vehicle;
    const body = live.body;
    if (vehicle == body) vehicle = 0;
    rules.t5RequestFixed(local, if (vehicle != 0) 0 else body, live.team, now);

    const b_down = behemoth.isReady() and state.seatInputFocused() and state.keyDown('B');
    const b_edge = b_down and !solo_b_held;
    solo_b_held = b_down;
    if (b_edge and state.playingTeam(live.team) and state.keyDown(w.VK_MENU) and !state.keyDown(w.VK_CONTROL)) {
        const target_team = if (state.keyDown(w.VK_SHIFT)) 3 - live.team else live.team;
        _ = behemoth.summonForTeam(target_team, now);
        return;
    }

    const down = (t5_priority & T5_TEAMS) != 0 and state.seatInputFocused() and state.keyDown(w.VK_F10) and
        !state.keyDown(w.VK_MENU) and !state.keyDown(w.VK_CONTROL) and !state.keyDown(w.VK_SHIFT);
    const change_team = down and !solo_f10_held and state.playingTeam(live.team);
    solo_f10_held = down;
    if (change_team) {
        _ = t5Team(t5_host + 0x3a06cf0, local, 3 - live.team, 1, 1);
        return;
    }

    if ((t5_priority & T5_SEATS) == 0) return;
    const pressed = a5_dismount != null and state.seatInputFocused() and state.keyDown(w.VK_F9) and
        !state.keyDown(w.VK_MENU) and !state.keyDown(w.VK_CONTROL) and !state.keyDown(w.VK_SHIFT);
    const change = pressed and !solo_f9_toggle;
    solo_f9_toggle = pressed;
    if (change) {
        a5VehicleRequest(&live, if (vehicle != 0) 12 else 11);
        return;
    }

    const keys = state.seatKeys(vehicle);
    t5Vacancy(local, vehicle, now);
    const takeover = t5_driver.due != 0 and now >= t5_driver.due;
    if (keys == 0 and t5_swap.vehicle == 0 and !takeover) return;

    var m: state.T5Match = .{};
    if (vehicle == 0 or !t5Match(slots, count, 0, &m) or m.local != local) {
        t5_swap = .{};
        t5_driver.due = 0;
        return;
    }
    if (keys != 0 or t5_swap.vehicle != 0) t5Seat(local, vehicle, keys, now);
    if (takeover and t5_swap.vehicle == 0) {
        t5_driver.due = 0;
        t5Takeover(local, vehicle);
    }
}

pub fn t5Name(out: [*]u8, size: usize, number: u32) void {
    if (number == 0 or number > 255 or size != 24) return;
    const slot: usize = if (number <= ini.name_count)
        ini.nameSlot(number - 1, ini.name_count, 0)
    else
        ini.name_count + ini.nameSlot(number - 1 - ini.name_count, 255 - ini.name_count, 0);
    const src = &ini.bot_names[slot];
    var i: usize = 0;
    while (i < 23 and src[i] != 0) : (i += 1) {
        out[i] = src[i];
    }
    out[i] = 0;
}

pub fn t5SetupPriority(mod: Addr, host: Addr, config: [*:0]const w.WCHAR) void {
    t5_priority = T5_WORLD;
    t5_drive = w.GetPrivateProfileIntW(w.L("Bots"), w.L("VehicleDrive"), 1, config) != 0;
    t5_driver_delay = w.GetPrivateProfileIntW(w.L("OfflineAI"), w.L("DriverDelay"), 1500, config);
    if (t5_driver_delay > 5000) t5_driver_delay = 1500;
    if (w.GetPrivateProfileIntW(w.L("OfflineAI"), w.L("SeatPriority"), 1, config) == 1) t5_priority |= T5_SEATS;
    if (w.GetPrivateProfileIntW(w.L("OfflineAI"), w.L("TeamPriority"), 1, config) == 1) t5_priority |= T5_TEAMS;
    if (w.GetPrivateProfileIntW(w.L("OfflineAI"), w.L("RandomBotNames"), 1, config) == 1) {
        var counter: i64 = 0;
        _ = w.QueryPerformanceCounter(&counter);
        ini.name_seed = @as(u32, @truncate(@as(u64, @bitCast(counter)))) ^ w.GetCurrentProcessId();
        ini.loadBotNames(@ptrCast(&state.g_namespath));
        t5_priority |= T5_NAMES;
    }
    log.plog("test5 priority v4: mask={d} squad={d}", .{
        t5_priority, w.GetPrivateProfileIntW(w.L("Bots"), w.L("Squad"), 0, config),
    });

    t5_host = host;
    if (mem.spotBytes(t5_host + 0xcf8490, "\x48\x8b\xc1\x48\x8b\x89\xa8\x11\x00\x00\x48\x3b\xd1")) {
        loadout.t5_set_role = @ptrFromInt(t5_host + 0xcf8490);
    } else {
        log.plog("test5 elite stage=role_selector_unavailable", .{});
    }
    t5_enter = @ptrFromInt(t5_host + 0xd48d60);
    t5_change = @ptrFromInt(t5_host + 0x1580730);
    t5_squad = @ptrFromInt(mod + mod_layout.active.fn_squad);
    t5_set_squad = @ptrFromInt(t5_host + 0x1580600);
    t5_assign = @ptrFromInt(t5_host + 0xd56200);
    t5_leave = @ptrFromInt(mod + mod_layout.active.fn_leave);
}
