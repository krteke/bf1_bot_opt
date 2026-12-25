//! Safe process memory primitives, RX relay allocator, and RIP-local veneer hook installer.

const std = @import("std");
const w = @import("win32.zig");
const log = @import("log.zig");

pub const Addr = usize;
pub const MAXPATCH: usize = 512;

pub var repair_mod: Addr = 0;

const WritablePage = struct {
    addr: [*]u8 = undefined,
    prior: w.DWORD = 0,
};

var g_patch_pages: [2 * MAXPATCH]WritablePage = undefined;

pub fn spotEnter() i64 {
    var c: i64 = 0;
    _ = w.QueryPerformanceCounter(&c);
    return c;
}

pub fn readExact(addr: ?*const anyopaque, out: []u8) bool {
    const p = addr orelse return false;
    var got: w.SIZE_T = 0;
    return w.ReadProcessMemory(w.GetCurrentProcess(), p, out.ptr, out.len, &got) != 0 and got == out.len;
}

pub fn spotRead(a: Addr, out: []u8) bool {
    if (a < 0x10000) return false;
    var got: w.SIZE_T = 0;
    return w.ReadProcessMemory(w.GetCurrentProcess(), @ptrFromInt(a), out.ptr, out.len, &got) != 0 and got == out.len;
}

pub fn spotReadStruct(comptime T: type, a: Addr) ?T {
    var val: T = undefined;
    if (!spotRead(a, std.mem.asBytes(&val))) return null;
    return val;
}

pub fn spotPtr(a: Addr) Addr {
    return spotReadStruct(Addr, a) orelse 0;
}

pub fn spotInt(a: Addr) u32 {
    return spotReadStruct(u32, a) orelse std.math.maxInt(u32);
}

/// Safely reads the u32 element count stored 4 bytes before a Frostbite/EBX array pointer.
/// Returns `null` if `ptr < 0x10004` (avoiding unsigned underflow) or if count is outside `[min_count, max_count]`.
pub fn spotPrefixedCount(ptr: Addr, min_count: u32, max_count: u32) ?u32 {
    if (ptr < 0x10004) return null;
    const count = spotReadStruct(u32, ptr - 4) orelse return null;
    if (count < min_count or count > max_count) return null;
    return count;
}

pub fn spotByte(a: Addr) ?u8 {
    return spotReadStruct(u8, a);
}

pub fn spotBytes(a: Addr, expected: []const u8) bool {
    var buf: [32]u8 = undefined;
    if (expected.len > buf.len) return false;
    if (!spotRead(a, buf[0..expected.len])) return false;
    return std.mem.eql(u8, buf[0..expected.len], expected);
}

pub fn readGameString(name: Addr, out: []u8) ?[]const u8 {
    if (name == 0 or out.len == 0) return null;
    var pos: usize = 0;
    while (pos < out.len) {
        var n: usize = 4096 - ((name + pos) & 4095);
        if (n > out.len - pos) n = out.len - pos;
        if (!spotRead(name + pos, out[pos .. pos + n])) return null;
        if (std.mem.findScalar(u8, out[pos .. pos + n], 0)) |z| {
            return out[0 .. pos + z];
        }
        pos += n;
    }
    return null;
}

pub fn mappedPe(m: ?w.HMODULE, nt_out: *w.IMAGE_NT_HEADERS64) bool {
    const mod = m orelse return false;
    var dos: w.IMAGE_DOS_HEADER = undefined;
    if (!readExact(mod, std.mem.asBytes(&dos))) return false;
    if (dos.e_magic != w.IMAGE_DOS_SIGNATURE) return false;
    if (dos.e_lfanew < @as(i32, @intCast(@sizeOf(w.IMAGE_DOS_HEADER))) or dos.e_lfanew > 0x10000) return false;
    const nt_addr: usize = @intFromPtr(mod) + @as(usize, @intCast(dos.e_lfanew));
    if (!readExact(@ptrFromInt(nt_addr), std.mem.asBytes(nt_out))) return false;
    return nt_out.Signature == w.IMAGE_NT_SIGNATURE and
        nt_out.FileHeader.Machine == w.IMAGE_FILE_MACHINE_AMD64 and
        nt_out.OptionalHeader.Magic == w.IMAGE_NT_OPTIONAL_HDR64_MAGIC;
}

fn allowPage(list: []WritablePage, n: *usize, page: [*]u8, page_size: usize) bool {
    for (list[0..n.*]) |item| {
        if (item.addr == page) return true;
    }
    if (n.* >= list.len) return false;
    if (w.VirtualProtect(page, page_size, w.PAGE_EXECUTE_READWRITE, &list[n.*].prior) == 0) return false;
    list[n.*].addr = page;
    n.* += 1;
    return true;
}

fn restorePages(pages: []const WritablePage, page_size: usize) void {
    var i = pages.len;
    while (i > 0) {
        i -= 1;
        var discard: w.DWORD = 0;
        if (w.VirtualProtect(pages[i].addr, page_size, pages[i].prior, &discard) == 0) {
            log.plog("restore protection failed at 0x{x} (win32={d})", .{ @intFromPtr(pages[i].addr), w.GetLastError() });
        }
    }
}

pub fn spotRelay(base: Addr, bytes: usize) ?[*]u8 {
    var si: w.SYSTEM_INFO = .{};
    w.GetSystemInfo(&si);
    const gran: Addr = si.dwAllocationGranularity;
    var scan: Addr = (base + gran - 1) & ~(gran - 1);
    const limit: Addr = if (base <= std.math.maxInt(Addr) - 0x70000000) base + 0x70000000 else std.math.maxInt(Addr);
    var mbi: w.MEMORY_BASIC_INFORMATION = .{};
    while (scan < limit and w.VirtualQuery(@ptrFromInt(scan), &mbi, @sizeOf(w.MEMORY_BASIC_INFORMATION)) != 0) {
        const reg_base = @intFromPtr(mbi.BaseAddress);
        const reg_end = reg_base + mbi.RegionSize;
        if (mbi.State == w.MEM_FREE and reg_end > scan and reg_end - scan >= bytes) {
            if (w.VirtualAlloc(@ptrFromInt(scan), bytes, w.MEM_RESERVE | w.MEM_COMMIT, w.PAGE_READWRITE)) |p| {
                return @ptrCast(p);
            }
        }
        const next = (reg_end + gran - 1) & ~(gran - 1);
        if (next <= scan) break;
        scan = next;
    }
    return null;
}

pub const Veneer = struct {
    code: [*]const u8,
    end: [*]const u8,
    slots: [*]const u8,
};

pub const GameplayHook = struct {
    rva: u32,
    len: u8,
    feature: u32 = 1,
    expect: []const u8,
    veneer: Veneer,
    fn_addr: Addr,
    continuation: [3]u32 = .{ 0, 0, 0 },
    applied: [16]u8 = @splat(0),
};

pub fn gameplayInstall(mod: Addr, mask: u32, hooks: []GameplayHook, name: []const u8) bool {
    for (hooks) |h| {
        if ((h.feature & mask) != 0) {
            if (!spotBytes(mod + h.rva, h.expect[0..h.len])) {
                log.plog("{s} EXPECT failed rva=0x{X}", .{ name, h.rva });
                return false;
            }
        }
    }

    var si: w.SYSTEM_INFO = .{};
    w.GetSystemInfo(&si);
    const page_size: usize = si.dwPageSize;
    const page_mask: Addr = ~(page_size - 1);
    const relay_bytes = hooks.len * 256;
    const relay = spotRelay(mod, relay_bytes) orelse return false;

    var pages: usize = 0;
    var installed: u32 = 0;

    for (hooks, 0..) |*h, i| {
        if ((h.feature & mask) == 0) continue;
        const code_addr = @intFromPtr(h.veneer.code);
        const end_addr = @intFromPtr(h.veneer.end);
        const slots_addr = @intFromPtr(h.veneer.slots);
        const size = end_addr - code_addr;
        const index = slots_addr - code_addr;
        if (size > 256 or index > size or ((size - index) % 8) != 0 or size - index > 32) {
            restorePages(g_patch_pages[0..pages], page_size);
            _ = w.VirtualFree(relay, 0, w.MEM_RELEASE);
            return false;
        }
        const dst = relay + 256 * i;
        @memcpy(dst[0..size], h.veneer.code[0..size]);

        var slots_buf: [4]Addr = .{ h.fn_addr, 0, 0, 0 };
        const n_slots = (size - index) / 8;
        for (1..n_slots) |j| {
            slots_buf[j] = mod + h.continuation[j - 1];
        }
        const slot_bytes = std.mem.asBytes(&slots_buf);
        @memcpy(dst[index..size], slot_bytes[0 .. size - index]);

        const at: Addr = mod + h.rva;
        @memset(h.applied[0..h.len], 0x90);
        h.applied[0] = 0xE9;
        const disp: i32 = @intCast(@as(isize, @bitCast(@intFromPtr(dst))) - @as(isize, @bitCast(at + 5)));
        @memcpy(h.applied[1..5], std.mem.asBytes(&disp));

        if (!allowPage(&g_patch_pages, &pages, @ptrFromInt(at & page_mask), page_size) or
            !allowPage(&g_patch_pages, &pages, @ptrFromInt((at + h.len - 1) & page_mask), page_size))
        {
            restorePages(g_patch_pages[0..pages], page_size);
            _ = w.VirtualFree(relay, 0, w.MEM_RELEASE);
            return false;
        }
        installed += 1;
    }

    var old_prot: w.DWORD = 0;
    if (w.VirtualProtect(relay, relay_bytes, w.PAGE_EXECUTE_READ, &old_prot) == 0 or
        w.FlushInstructionCache(w.GetCurrentProcess(), relay, relay_bytes) == 0)
    {
        restorePages(g_patch_pages[0..pages], page_size);
        _ = w.VirtualFree(relay, 0, w.MEM_RELEASE);
        return false;
    }

    for (hooks) |h| {
        if ((h.feature & mask) == 0) continue;
        const at: [*]u8 = @ptrFromInt(mod + h.rva);
        @memcpy(at[0..h.len], h.applied[0..h.len]);
        _ = w.FlushInstructionCache(w.GetCurrentProcess(), at, h.len);
    }
    restorePages(g_patch_pages[0..pages], page_size);
    log.plog("{s} installed={d} mask={d}", .{ name, installed, mask });
    return true;
}

// External symbols defined in proxy/repair.S
pub extern const r2_p1_call: [0]u8;
pub extern const r2_p1_call_end: [0]u8;
pub extern const r2_p1_call_slots: [0]u8;

pub extern const r2_a5_horse_report: [0]u8;
pub extern const r2_a5_horse_report_end: [0]u8;
pub extern const r2_a5_horse_report_slots: [0]u8;

pub extern const r2_a5_host_tick: [0]u8;
pub extern const r2_a5_host_tick_end: [0]u8;
pub extern const r2_a5_host_tick_slots: [0]u8;

pub extern const r2_a5_host_hit: [0]u8;
pub extern const r2_a5_host_hit_end: [0]u8;
pub extern const r2_a5_host_hit_slots: [0]u8;

pub extern const r2_a5_host_hp: [0]u8;
pub extern const r2_a5_host_hp_end: [0]u8;
pub extern const r2_a5_host_hp_slots: [0]u8;

pub extern const r2_a5_host_smoke: [0]u8;
pub extern const r2_a5_host_smoke_end: [0]u8;
pub extern const r2_a5_host_smoke_slots: [0]u8;

pub extern const r2_a5_client_weapon: [0]u8;
pub extern const r2_a5_client_weapon_end: [0]u8;
pub extern const r2_a5_client_weapon_slots: [0]u8;

pub extern const r2_a5_host_kit: [0]u8;
pub extern const r2_a5_host_kit_end: [0]u8;
pub extern const r2_a5_host_kit_slots: [0]u8;

pub extern const r2_a5_host_permission: [0]u8;
pub extern const r2_a5_host_permission_end: [0]u8;
pub extern const r2_a5_host_permission_slots: [0]u8;

pub extern const r2_a5_host_deploy: [0]u8;
pub extern const r2_a5_host_deploy_end: [0]u8;
pub extern const r2_a5_host_deploy_slots: [0]u8;

pub extern const r2_a5_host_name: [0]u8;
pub extern const r2_a5_host_name_end: [0]u8;
pub extern const r2_a5_host_name_slots: [0]u8;

pub extern const r2_a5_host_driver: [0]u8;
pub extern const r2_a5_host_driver_end: [0]u8;
pub extern const r2_a5_host_driver_slots: [0]u8;

pub extern const r2_a5_team_a: [0]u8;
pub extern const r2_a5_team_a_end: [0]u8;
pub extern const r2_a5_team_a_slots: [0]u8;

pub extern const r2_a5_team_b: [0]u8;
pub extern const r2_a5_team_b_end: [0]u8;
pub extern const r2_a5_team_b_slots: [0]u8;

pub extern const r2_a5_team_c: [0]u8;
pub extern const r2_a5_team_c_end: [0]u8;
pub extern const r2_a5_team_c_slots: [0]u8;

pub extern const r2_a5_team_request: [0]u8;
pub extern const r2_a5_team_request_end: [0]u8;
pub extern const r2_a5_team_request_slots: [0]u8;

pub extern const r2_a5_vehicle_dmg: [0]u8;
pub extern const r2_a5_vehicle_dmg_end: [0]u8;
pub extern const r2_a5_vehicle_dmg_slots: [0]u8;

pub extern const r2_a5_horse_dmg: [0]u8;
pub extern const r2_a5_horse_dmg_end: [0]u8;
pub extern const r2_a5_horse_dmg_slots: [0]u8;

pub extern const r2_a5_server_proj_launch: [0]u8;
pub extern const r2_a5_server_proj_launch_end: [0]u8;
pub extern const r2_a5_server_proj_launch_slots: [0]u8;

pub extern const r2_a5_client_bullet_init: [0]u8;
pub extern const r2_a5_client_bullet_init_end: [0]u8;
pub extern const r2_a5_client_bullet_init_slots: [0]u8;

pub extern const r2_a5_char_physics_mult: [0]u8;
pub extern const r2_a5_char_physics_mult_end: [0]u8;
pub extern const r2_a5_char_physics_mult_slots: [0]u8;

pub fn veneer(comptime name: []const u8) Veneer {
    return .{
        .code = @ptrCast(&@field(@This(), "r2_" ++ name)),
        .end = @ptrCast(&@field(@This(), "r2_" ++ name ++ "_end")),
        .slots = @ptrCast(&@field(@This(), "r2_" ++ name ++ "_slots")),
    };
}
