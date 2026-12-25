//! Dedicated server shared-memory publisher (`bf1bot_panel.shm`) and local client F1-F10 / E shortcut thread.
//! Uses `shared/shm.zig` — the exact same ABI struct imported by the native Linux `bf1-panel` binary.

const std = @import("std");
const shm = @import("shm");
const protocol = @import("protocol");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const ini = @import("../ini.zig");
const state = @import("state.zig");
const elites = @import("elites.zig");
const priority = @import("priority.zig");
const rules = @import("rules.zig");
const behemoth = @import("behemoth.zig");
const tuning = @import("tuning.zig");
const Addr = mem.Addr;

pub var t5_panel_file: ?w.HANDLE = null;
pub var t5_panel: ?*shm.T5Panel = null;

pub const RemotePlayer = struct {
    id: Addr = 0,
    player: Addr = 0,
    vehicle: Addr = 0,
    body: Addr = 0,
    ticket: u32 = 0,
    seat: u32 = 0,
    team: u32 = 0,
    due: u64 = 0,
    controls: bool = false,
};

pub var t5_remote: [255]RemotePlayer = @splat(.{});
var t5_ticket: u32 = 0;
var g_panelpath: [4096]w.WCHAR = @splat(0);

fn t5UnixMs() i64 {
    var ft: w.FILETIME = .{};
    w.GetSystemTimeAsFileTime(&ft);
    const val: u64 = (@as(u64, ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
    const epoch: u64 = 116444736000000000;
    return if (val > epoch) @intCast((val - epoch) / 10000) else 0;
}

pub fn panelPath() ?[*:0]const w.WCHAR {
    if (state.g_selfpath[0] == 0) return null;
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L(shm.SHM_FILENAME), &g_panelpath)) return null;
    return @ptrCast(&g_panelpath);
}

pub fn t5OpenPanel() void {
    const path = panelPath() orelse return;

    const backing = w.CreateFileW(
        path,
        w.GENERIC_READ | w.GENERIC_WRITE,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
        null,
        w.OPEN_ALWAYS,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (backing == w.INVALID_HANDLE_VALUE) {
        log.plog("server panel file failed error={d}", .{w.GetLastError()});
        return;
    }

    var file_size: i64 = 0;
    if (w.GetFileSizeEx(backing, &file_size) == 0 or file_size != shm.SHM_SIZE) {
        if (w.SetFilePointerEx(backing, shm.SHM_SIZE, null, w.FILE_BEGIN) == 0 or w.SetEndOfFile(backing) == 0) {
            const err = w.GetLastError();
            _ = w.CloseHandle(backing);
            log.plog("server panel resize failed error={d}", .{err});
            return;
        }
    }
    const file = w.CreateFileMappingW(backing, null, w.PAGE_READWRITE, 0, shm.SHM_SIZE, null);
    _ = w.CloseHandle(backing);
    if (file == null) {
        log.plog("server panel mapping failed error={d}", .{w.GetLastError()});
        return;
    }
    const view = w.MapViewOfFile(file.?, w.FILE_MAP_WRITE, 0, 0, shm.SHM_SIZE);
    if (view == null) {
        _ = w.CloseHandle(file.?);
        log.plog("server panel mapping unavailable", .{});
        return;
    }

    const panel: *shm.T5Panel = @ptrCast(@alignCast(view.?));
    @atomicStore(u32, &panel.signature, 0, .release);
    const bytes: [*]u8 = @ptrCast(view.?);
    @memset(bytes[0..shm.SHM_SIZE], 0);
    t5_panel = panel;
    t5_panel_file = file;
    t5_ticket = w.GetTickCount();
    panel.player_elites = @intFromBool(elites.a5_player_enabled);
    panel.server_pid = w.GetCurrentProcessId();
    @atomicStore(u32, &panel.tick, @truncate(w.GetTickCount64()), .monotonic);
    @atomicStore(i64, &panel.unix_ms, t5UnixMs(), .monotonic);
    @atomicStore(u32, &panel.signature, shm.SHM_SIGNATURE, .release);
    log.plog("server panel ready shm=bf1bot_panel.shm pid={d}", .{w.GetCurrentProcessId()});
}

pub fn t5ClosePanel() void {
    if (t5_panel) |panel| {
        @atomicStore(u32, &panel.signature, 0, .release);
        @atomicStore(i64, &panel.unix_ms, 0, .release);
        _ = w.UnmapViewOfFile(@ptrCast(panel));
        t5_panel = null;
    }
    if (t5_panel_file) |f| {
        _ = w.CloseHandle(f);
        t5_panel_file = null;
    }
}

pub fn t5ServerReset() void {
    priority.t5PublishGuests(null);
    t5_remote = @splat(.{});
    priority.t5_swap = .{};
    priority.t5_pending_team.player = 0;
    if (t5_panel) |panel| {
        panel.beginWrite();
        @atomicStore(u32, &panel.tick, @truncate(w.GetTickCount64()), .monotonic);
        @atomicStore(i64, &panel.unix_ms, t5UnixMs(), .monotonic);
        panel.clearSlots();
        @atomicStore(u64, &panel.request, 0, .release);
        @atomicStore(u64, &panel.shortcut, 0, .release);
        panel.endWrite();
    }
}

pub fn t5ServerRoster(next: *const state.T5Guests, now: u64) void {
    const changed = !priority.t5Active() or priority.t5_guests.count != next.count;
    priority.t5PublishGuests(next);
    if (changed) log.plog("test5 server roster humans={d}", .{next.count});

    var present: [255]bool = @splat(false);
    for (0..next.count) |i| {
        const g = &next.players[i];
        const slot = g.slot;
        present[slot] = true;
        const r = &t5_remote[slot];
        if (r.id != g.id or r.player != g.player) {
            if (r.player != 0 and r.player == priority.t5_swap.player) priority.t5_swap = .{};
            r.* = .{ .id = g.id, .player = g.player };
        }
        const seat: u32 = if (g.vehicle != 0) mem.spotInt(g.player + 0x1D30) else std.math.maxInt(u32);
        if (r.ticket == 0 or r.body != g.body or r.vehicle != g.vehicle or r.seat != seat or r.team != g.team) {
            r.team = g.team;
            r.ticket = (t5_ticket % 0xFFFFF) + 1;
            t5_ticket +%= 1;
            r.body = g.body;
        }
        if (seat == 0 or g.vehicle == 0 or r.vehicle != g.vehicle) {
            r.due = 0;
        } else if (r.seat == 0 and (priority.t5_priority & priority.T5_SEATS) != 0 and priority.t5_drive) {
            r.due = now + priority.t5_driver_delay;
        }
        r.vehicle = g.vehicle;
        r.seat = seat;
    }

    for (0..255) |i| {
        if (!present[i] and t5_remote[i].player != 0) {
            if (t5_remote[i].player == priority.t5_swap.player) priority.t5_swap = .{};
            t5_remote[i] = .{};
        }
    }

    const panel = t5_panel orelse return;
    panel.beginWrite();
    @atomicStore(u32, &panel.tick, @truncate(now), .monotonic);
    @atomicStore(i64, &panel.unix_ms, t5UnixMs(), .monotonic);
    const flags = (priority.t5_priority & (priority.T5_SEATS | priority.T5_TEAMS)) |
        (if (priority.t5_fixed_yield) shm.Flag.FIXED_YIELD else 0) |
        (if (priority.a5_dismount != null and (priority.t5_priority & priority.T5_SEATS) != 0) shm.Flag.BEHEMOTH else 0) |
        shm.Flag.LIVE_TEAMS |
        (if (behemoth.isReady()) shm.Flag.BEHEMOTH_SUMMON else 0);
    @atomicStore(u32, &panel.flags, flags, .monotonic);
    panel.clearSlots();
    for (0..next.count) |i| {
        const g = &next.players[i];
        const mounted = g.vehicle != 0 and g.vehicle != g.body;
        const slot_st = g.team |
            (if (g.body != 0) shm.SlotState.DEPLOYED else 0) |
            (if (mounted) shm.SlotState.MOUNTED else 0) |
            (if (mounted and priority.a5Giant(g.vehicle, g.team)) shm.SlotState.BEHEMOTH else 0) |
            (if (next.count == 1 or t5_remote[g.slot].controls) shm.SlotState.CONTROLS else 0);
        panel.writeSlot(g.slot, t5_remote[g.slot].ticket, slot_st);
    }
    panel.endWrite();
}

pub fn t5ServerInput(slots: Addr, count: u32, now: u64) void {
    if (!priority.t5Active() or slots != priority.t5_guests.slots or count > 255) return;
    var msg: u64 = if (t5_panel) |p| @atomicRmw(u64, &p.request, .Xchg, 0, .acq_rel) else 0;
    const keys: u64 = if (msg == 0) (if (t5_panel) |p| @atomicRmw(u64, &p.shortcut, .Xchg, 0, .acq_rel) else 0) else 0;
    const shortcut = msg == 0 and keys != 0;
    if (shortcut) msg = keys;

    const decoded = shm.decodeCommand(msg);
    const now32: u32 = @truncate(now);
    const action: u32 = if (now32 -% decoded.tick > protocol.SHM_CMD_TTL_MS) 0 else decoded.action;

    for (0..priority.t5_guests.count) |i| {
        const g = &priority.t5_guests.players[i];
        const r = &t5_remote[g.slot];
        var op: u32 = if (decoded.slot == g.slot and decoded.ticket == r.ticket) action else 0;
        if (shortcut and ((priority.t5_guests.count != 1 and !r.controls) or
            (op > 12 and op != shm.Action.BEHEMOTH_SUMMON and op != shm.Action.BEHEMOTH_SUMMON_ENEMY))) op = 0;
        const pending = priority.t5_swap.player == g.player;
        const drive = r.due != 0 and now >= r.due;
        if (op == 0 and !pending and !drive) continue;

        var live: state.T5BotView = .{};
        if (g.slot >= count or !priority.t5GuestLive(g, slots) or !priority.t5PlayerView(g.player, &live) or
            !state.playingTeam(live.team) or live.team != g.team or live.body != g.body or live.vehicle != g.vehicle)
        {
            if (pending) priority.t5_swap = .{};
            r.due = 0;
            continue;
        }

        const vehicle: Addr = if (live.vehicle == live.body) 0 else live.vehicle;
        if (vehicle != 0 and live.seat != r.seat) op = 0;
        if (op == shm.Action.TAKE_CONTROLS and !shortcut and
            ((priority.t5_priority & (priority.T5_SEATS | priority.T5_TEAMS)) != 0 or priority.t5_fixed_yield or behemoth.isReady()))
        {
            for (0..255) |j| t5_remote[j].controls = (j == decoded.slot);
        }
        if (op == shm.Action.BEHEMOTH_SUMMON and behemoth.isReady()) {
            _ = behemoth.summonForTeam(live.team, now);
            continue;
        }
        if (op == shm.Action.BEHEMOTH_SUMMON_ENEMY and behemoth.isReady()) {
            _ = behemoth.summonForTeam(3 - live.team, now);
            continue;
        }
        if (op == shm.Action.BEHEMOTH_BOARD or op == shm.Action.BEHEMOTH_EXIT) {
            priority.a5VehicleRequest(&live, op);
            continue;
        }
        if (op == shm.Action.SWITCH_TEAM and (priority.t5_priority & priority.T5_TEAMS) != 0) {
            r.due = 0;
            _ = priority.t5Team(priority.t5_host + 0x3a06cf0, g.player, 3 - live.team, 1, 1);
            continue;
        }
        if (op == shm.Action.FIXED_YIELD and priority.t5_fixed_yield and live.body != 0 and vehicle == 0) {
            rules.t5YieldFixed(g.player, live.body, live.team);
        }
        if ((priority.t5_priority & priority.T5_SEATS) != 0 and
            (pending or (op >= shm.Action.SEAT_1 and op <= shm.Action.SEAT_8 and priority.t5_swap.vehicle == 0)))
        {
            const key_mask: u32 = if (pending) 0 else @as(u32, 1) << @intCast(op - 3);
            priority.t5Seat(g.player, vehicle, key_mask, now);
        }
        if (drive and priority.t5_swap.vehicle == 0) {
            r.due = 0;
            if (vehicle != 0 and vehicle != live.body) priority.t5Takeover(g.player, vehicle);
        }
    }
}

fn panelIsFresh(panel: *const shm.T5Panel) bool {
    if (@atomicLoad(u32, &panel.signature, .acquire) != shm.SHM_SIGNATURE) return false;
    const pid = @atomicLoad(u32, &panel.server_pid, .monotonic);
    if (pid == 0 or pid == w.GetCurrentProcessId()) return false;
    const unix_ms = @atomicLoad(i64, &panel.unix_ms, .monotonic);
    if (unix_ms != 0) {
        const age = t5UnixMs() - unix_ms;
        if (age < -protocol.SHM_LOCAL_CLIENT_TTL_MS or age > protocol.SHM_LOCAL_CLIENT_TTL_MS) return false;
    }
    return true;
}

fn openFreshLocalPanel() ?*shm.T5Panel {
    const path = panelPath() orelse return null;
    const disk = w.CreateFileW(
        path,
        w.GENERIC_READ | w.GENERIC_WRITE,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
        null,
        w.OPEN_EXISTING,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (disk == w.INVALID_HANDLE_VALUE) return null;
    var size: i64 = 0;
    if (w.GetFileSizeEx(disk, &size) == 0 or size < shm.SHM_SIZE) {
        _ = w.CloseHandle(disk);
        return null;
    }
    const file = w.CreateFileMappingW(disk, null, w.PAGE_READWRITE, 0, shm.SHM_SIZE, null);
    _ = w.CloseHandle(disk);
    if (file == null) return null;
    const view = w.MapViewOfFile(file.?, w.FILE_MAP_WRITE, 0, 0, shm.SHM_SIZE);
    _ = w.CloseHandle(file.?);
    if (view == null) return null;
    const panel: *shm.T5Panel = @ptrCast(@alignCast(view.?));
    if (!panelIsFresh(panel)) {
        _ = w.UnmapViewOfFile(@ptrCast(panel));
        return null;
    }
    return panel;
}

fn a5Shortcut(panel: *shm.T5Panel, key: u32) bool {
    if (key > 12) return false;
    const seq = @atomicLoad(i32, &panel.sequence, .acquire);
    if ((seq & 1) != 0 or !panelIsFresh(panel)) return false;
    const tick = @atomicLoad(u32, &panel.tick, .monotonic);
    if (tick == 0) return false;
    const flags = @atomicLoad(u32, &panel.flags, .monotonic);

    for (0..shm.MAX_SLOTS) |i| {
        const st = @atomicLoad(u32, &panel.slots[i].state, .monotonic);
        const ticket = @atomicLoad(u32, &panel.slots[i].ticket, .monotonic);
        if (ticket == 0 or (st & shm.SlotState.CONTROLS) == 0 or !state.playingTeam(st & shm.SlotState.TEAM_MASK)) continue;
        const mounted = (st & shm.SlotState.MOUNTED) != 0;
        var op: u32 = 0;
        if (key == 9) {
            if ((flags & shm.Flag.TEAMS) == 0 or (flags & shm.Flag.LIVE_TEAMS) == 0) return false;
            op = shm.Action.SWITCH_TEAM;
        } else if (key == 10) {
            if ((flags & shm.Flag.FIXED_YIELD) == 0 or !((st & shm.SlotState.DEPLOYED) != 0 and !mounted)) return false;
            op = shm.Action.FIXED_YIELD;
        } else if (key == 11) {
            if ((flags & shm.Flag.BEHEMOTH_SUMMON) == 0) return false;
            op = shm.Action.BEHEMOTH_SUMMON;
        } else if (key == 12) {
            if ((flags & shm.Flag.BEHEMOTH_SUMMON) == 0) return false;
            op = shm.Action.BEHEMOTH_SUMMON_ENEMY;
        } else {
            if ((flags & shm.Flag.SEATS) == 0) return false;
            if (key == 8) {
                if ((flags & shm.Flag.BEHEMOTH) == 0 or (st & shm.SlotState.DEPLOYED) == 0 or
                    (mounted and (st & shm.SlotState.BEHEMOTH) == 0)) return false;
                op = if (mounted) shm.Action.BEHEMOTH_EXIT else shm.Action.BEHEMOTH_BOARD;
            } else {
                if (!mounted) return false;
                op = key + 3;
            }
        }
        shm.loadFence();
        if (seq != @atomicLoad(i32, &panel.sequence, .acquire)) return false;
        const msg = shm.encodeCommand(tick, ticket, @intCast(i), op);
        return @cmpxchgStrong(u64, &panel.shortcut, 0, msg, .acq_rel, .monotonic) == null;
    }
    return false;
}

var local_controls_started: i32 = 0;

fn a5LocalKeys(_: ?*anyopaque) callconv(.winapi) w.DWORD {
    var panel: ?*shm.T5Panel = null;
    var held: u32 = 0;
    var active = false;
    var win_active = false;
    var b_held = false;
    var yielded = false;
    var use_started: u32 = 0;

    while (true) {
        const now64 = w.GetTickCount64();
        const remote = tuning.isRemoteClientMode(now64);
        if (panel) |p| {
            if (!remote or !panelIsFresh(p)) {
                _ = w.UnmapViewOfFile(@ptrCast(p));
                panel = null;
                held = 0;
                active = false;
                win_active = false;
                b_held = false;
                yielded = false;
                use_started = 0;
                log.plog("alpha5 local controls detached", .{});
            }
        }
        if (panel == null) {
            if (remote) {
                if (openFreshLocalPanel()) |p| {
                    panel = p;
                    held = 0;
                    active = false;
                    win_active = false;
                    b_held = false;
                    yielded = false;
                    use_started = 0;
                    log.plog("alpha5 local controls active F1-F10 E Alt+B Alt+Shift+B server_pid={d}", .{
                        @atomicLoad(u32, &p.server_pid, .monotonic),
                    });
                }
            }
            if (panel == null) {
                w.Sleep(500);
                continue;
            }
        }

        const p = panel.?;
        const win_focused = state.seatInputFocused();
        const focused = win_focused and !state.keyDown(w.VK_MENU) and
            !state.keyDown(w.VK_CONTROL) and !state.keyDown(w.VK_SHIFT);
        var down: u32 = 0;
        if (focused) {
            for (0..10) |i| {
                if (state.keyDown(w.VK_F1 + @as(i32, @intCast(i)))) down |= @as(u32, 1) << @intCast(i);
            }
        }
        const pressed = down & ~held;
        const now = w.GetTickCount();
        if (pressed != 0 and active) {
            const key: u32 = @ctz(pressed);
            const sent = a5Shortcut(p, key);
            if (key == 9) log.plog("alpha5 local team submitted={d}", .{@intFromBool(sent)});
        }
        const b_down = win_focused and state.keyDown('B');
        if (b_down and !b_held and win_active and state.keyDown(w.VK_MENU) and !state.keyDown(w.VK_CONTROL)) {
            const enemy = state.keyDown(w.VK_SHIFT);
            const sent = a5Shortcut(p, if (enemy) 12 else 11);
            log.plog("alpha5 local behemoth summon enemy={d} submitted={d}", .{
                @intFromBool(enemy), @intFromBool(sent),
            });
        }
        b_held = b_down;
        if (!focused or !state.keyDown('E')) {
            use_started = 0;
            yielded = false;
        } else if (use_started == 0) {
            use_started = now;
        } else if (!yielded and now -% use_started >= 180) {
            yielded = true;
            _ = a5Shortcut(p, 10);
        }
        held = down;
        active = focused;
        win_active = win_focused;
        w.Sleep(if (win_focused) 20 else 100);
    }
}

pub fn startLocalControlsWatcher() void {
    if (state.alpha_server or state.alpha_phase != .game) return;
    if (@cmpxchgStrong(i32, &local_controls_started, 0, 1, .acq_rel, .monotonic) != null) return;
    if (w.CreateThread(null, 0, a5LocalKeys, null, 0, null)) |th| {
        _ = w.CloseHandle(th);
    } else {
        @atomicStore(i32, &local_controls_started, 0, .release);
        log.plog("alpha5 local seat controls unavailable error={d}", .{w.GetLastError()});
    }
}

pub fn a5LocalControls() bool {
    if (state.alpha_phase == .server) return false;
    var players = false;
    if (openFreshLocalPanel()) |panel| {
        players = @atomicLoad(u32, &panel.player_elites, .monotonic) == 1;
        _ = w.UnmapViewOfFile(@ptrCast(panel));
    }
    if (state.alpha_phase == .game) {
        startLocalControlsWatcher();
    }
    return players;
}
