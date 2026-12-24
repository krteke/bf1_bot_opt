//! Shared game types, phase flags, input polling, and math helpers.

const std = @import("std");
const protocol = @import("protocol");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const Addr = mem.Addr;

pub const AlphaPhase = enum(u8) {
    reject,
    boot,
    game,
    server,
};

pub var alpha_server: bool = false;
pub var alpha_client: bool = false;
pub var alpha_phase: AlphaPhase = .reject;

pub var g_selfpath: [4096]w.WCHAR = @splat(0);
pub var g_exepath: [4096]w.WCHAR = @splat(0);
pub var g_modpath: [4096]w.WCHAR = @splat(0);
pub var g_namespath: [4096]w.WCHAR = @splat(0);
pub var g_configpath: [4096]w.WCHAR = @splat(0);

pub const SpotVec = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
};

pub const CrewSnapshot = extern struct {
    entity: Addr = 0,
    seats: Addr = 0,
    count: u32 = 0,
    team: u32 = 0,
    transform: [0x38]u8 = @splat(0),
    pos: SpotVec = .{},
    reserved: [0x24]u8 = @splat(0),
    model: [0xC0]u8 = @splat(0),
};

comptime {
    if (@offsetOf(CrewSnapshot, "pos") != 0x50) @compileError("CrewSnapshot.pos offset mismatch");
    if (@offsetOf(CrewSnapshot, "model") != 0x80) @compileError("CrewSnapshot.model offset mismatch");
    if (@sizeOf(CrewSnapshot) != 0x140) @compileError("CrewSnapshot size mismatch");
}

pub const NativeSeatEnter = *const fn (Addr, Addr, u32) callconv(.c) u8;
pub const NativeTeam = *const fn (Addr, Addr, u32, u8, u8) callconv(.c) u8;
pub const BotSpawnPermission = *const fn (Addr, Addr) callconv(.c) u8;
pub const T5Submit = *const fn (Addr, u8) callconv(.c) u32;

pub const T5Command = extern struct {
    movement: [2]f32 = .{ 0, 0 },
    yaw: f32 = 0,
    pitch: f32 = 0,
    fire: u8 = 0,
};

pub const SeatRequest = struct {
    player: Addr = 0,
    vehicle: Addr = 0,
    seats: Addr = 0,
    bot: Addr = 0,
    from: u32 = 0,
    to: u32 = 0,
    team: u32 = 0,
    expires: u64 = 0,
    retry_at: u64 = 0,
};

pub const T5Match = struct {
    local: Addr = 0,
    candidate: Addr = 0,
    requester: Addr = 0,
    members: [3]u32 = .{ 0, 0, 0 },
    local_slot: u32 = 0,
};

pub const T5BotView = struct {
    player: Addr = 0,
    body: Addr = 0,
    vehicle: Addr = 0,
    team: u32 = 0,
    slot: u32 = 0,
    seat: u32 = 0,
};

pub const T5Guest = struct {
    player: Addr = 0,
    id: Addr = 0,
    body: Addr = 0,
    vehicle: Addr = 0,
    slot: u32 = 0,
    team: u32 = 0,
};

pub const T5Guests = struct {
    players: [255]T5Guest = @splat(.{}),
    count: u32 = 0,
    teams: u32 = 0,
    slots: Addr = 0,
};

pub const T5Roster = struct {
    bots: [protocol.MAX_BOTS]T5BotView = @splat(.{}),
    n: u32 = 0,
    guests: T5Guests = .{},
};

pub inline fn playingTeam(team: u32) bool {
    return team == 1 or team == 2;
}

pub inline fn distanceXz2(a: SpotVec, b: SpotVec) f32 {
    const x = a.x - b.x;
    const z = a.z - b.z;
    return x * x + z * z;
}

pub fn seatOccupant(v: *const CrewSnapshot, seat: u32) Addr {
    const at = mem.spotPtr(v.seats + 8 * @as(usize, seat));
    if (at == 0) return std.math.maxInt(Addr);
    return mem.spotReadStruct(Addr, at + 0xA8) orelse std.math.maxInt(Addr);
}

pub fn botChoiceHash(value_in: u32) u32 {
    var v = value_in;
    v ^= v >> 16;
    v *%= 0x7FEB352D;
    v ^= v >> 15;
    v *%= 0x846CA68B;
    return v ^ (v >> 16);
}

pub fn isBl9(model: []const u8) bool {
    return model.len > 0 and (model[0] == 'X' or model[0] == 'x') and
        std.ascii.eqlIgnoreCase(model, "Xpack1/Gameplay/Vehicles/GBR_BL9/GBR_BL9");
}

pub fn scaledHitCopy(hit: [*]const u8, local: *[0xD0]u8, scale: f32) [*]const u8 {
    if (scale == 1.0) return hit;
    if (hit != @as([*]const u8, local)) {
        if (!mem.readExact(hit, local[0..0xC6])) return hit;
    }
    var amount: f32 = 0;
    @memcpy(std.mem.asBytes(&amount), local[0x88 .. 0x88 + 4]);
    if (!(amount > 0.0) or !std.math.isFinite(amount)) return hit;
    const scaled = amount * scale;
    if (!std.math.isFinite(scaled) or scaled == amount) return hit;
    @memcpy(local[0x88 .. 0x88 + 4], std.mem.asBytes(&scaled));
    return local;
}

// ---- Dynamic user32.dll keyboard / focus polling ----

const KeyStateFn = *const fn (i32) callconv(.winapi) w.SHORT;
const ForegroundFn = *const fn () callconv(.winapi) ?w.HWND;
const WindowProcessFn = *const fn (?w.HWND, *w.DWORD) callconv(.winapi) w.DWORD;

var g_key_state: ?KeyStateFn = null;
var g_foreground: ?ForegroundFn = null;
var g_window_process: ?WindowProcessFn = null;

pub fn configureSeatInput() void {
    const ui = w.GetModuleHandleW(w.L("user32.dll")) orelse return;
    if (w.GetProcAddress(ui, "GetAsyncKeyState")) |p| g_key_state = @ptrCast(@alignCast(p));
    if (w.GetProcAddress(ui, "GetForegroundWindow")) |p| g_foreground = @ptrCast(@alignCast(p));
    if (w.GetProcAddress(ui, "GetWindowThreadProcessId")) |p| g_window_process = @ptrCast(@alignCast(p));
}

pub fn keyDown(vk: i32) bool {
    const f = g_key_state orelse return false;
    return (f(vk) & @as(i16, @bitCast(@as(u16, 0x8000)))) != 0;
}

pub fn seatInputFocused() bool {
    var pid: w.DWORD = 0;
    if (g_key_state == null) configureSeatInput();
    if (g_foreground != null and g_window_process != null and g_key_state != null) {
        _ = g_window_process.?(g_foreground.?(), &pid);
    }
    return pid == w.GetCurrentProcessId();
}

var prev_seat_vehicle: Addr = 0;
var held_seat_keys: u32 = 0;

pub fn seatKeys(active_vehicle: Addr) u32 {
    var vehicle = active_vehicle;
    if (vehicle == 0 or !seatInputFocused() or keyDown(w.VK_MENU) or keyDown(w.VK_CONTROL) or keyDown(w.VK_SHIFT)) {
        vehicle = 0;
    }
    var down: u32 = 0;
    if (vehicle != 0) {
        for (0..8) |i| {
            if (keyDown(w.VK_F1 + @as(i32, @intCast(i)))) down |= @as(u32, 1) << @intCast(i);
        }
    }
    const pressed: u32 = if (vehicle != 0 and vehicle == prev_seat_vehicle) down & ~held_seat_keys else 0;
    held_seat_keys = down;
    prev_seat_vehicle = vehicle;
    return pressed;
}

pub fn remainderF32(x: f32, y: f32) f32 {
    const q = @round(x / y);
    return x - q * y;
}
