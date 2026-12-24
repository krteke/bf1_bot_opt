//! Missing Win10 CpuSet API stubs, GetProcAddress/LdrGetProcedureAddress hooks,
//! and in-memory EAT extension for kernelbase.dll / kernel32.dll under Wine/Proton.

const std = @import("std");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const lx_log = @import("log.zig");
const util = @import("util.zig");

const PFN_GetProcAddress = *const fn (?w.HMODULE, ?[*:0]const u8) callconv(.winapi) ?w.FARPROC;
const PFN_LdrGetProcedureAddress = *const fn (?w.HMODULE, ?*const w.ANSI_STRING, w.ULONG, ?*?*anyopaque) callconv(.winapi) w.LONG;
const PFN_LdrGetProcedureAddressForCaller = *const fn (?w.HMODULE, ?*const w.ANSI_STRING, w.ULONG, ?*?*anyopaque, w.ULONG, ?*anyopaque) callconv(.winapi) w.LONG;

const EatAddition = struct {
    name: [*:0]const u8,
    name_slice: []const u8,
    fn_ptr: *const anyopaque,
};

var g_hkernel32: ?w.HMODULE = null;
var g_hkernelbase: ?w.HMODULE = null;
var g_proc_miss_logs: i32 = 0;

var orig_GetProcAddress_kb: ?PFN_GetProcAddress = null;
var orig_GetProcAddress_k32: ?PFN_GetProcAddress = null;
var orig_LdrGetProcedureAddress: ?PFN_LdrGetProcedureAddress = null;
var orig_LdrGetProcedureAddressForCaller: ?PFN_LdrGetProcedureAddressForCaller = null;

fn stubGetProcessDefaultCpuSets(_: ?w.HANDLE, _: ?[*]w.ULONG, _: w.ULONG, req: ?*w.ULONG) callconv(.winapi) w.BOOL {
    if (req) |r| r.* = 0;
    return w.TRUE;
}

fn stubGetThreadSelectedCpuSets(_: ?w.HANDLE, _: ?[*]w.ULONG, _: w.ULONG, req: ?*w.ULONG) callconv(.winapi) w.BOOL {
    if (req) |r| r.* = 0;
    return w.TRUE;
}

fn stubGetProcessDefaultCpuSetMasks(_: ?w.HANDLE, _: ?*anyopaque, _: w.USHORT, req: ?*w.USHORT) callconv(.winapi) w.BOOL {
    if (req) |r| r.* = 0;
    return w.TRUE;
}

fn stubSetProcessDefaultCpuSetMasks(_: ?w.HANDLE, _: ?*anyopaque, _: w.USHORT) callconv(.winapi) w.BOOL {
    return w.TRUE;
}

fn stubGetThreadSelectedCpuSetMasks(_: ?w.HANDLE, _: ?*anyopaque, _: w.USHORT, req: ?*w.USHORT) callconv(.winapi) w.BOOL {
    if (req) |r| r.* = 0;
    return w.TRUE;
}

fn stubSetThreadSelectedCpuSetMasks(_: ?w.HANDLE, _: ?*anyopaque, _: w.USHORT) callconv(.winapi) w.BOOL {
    return w.TRUE;
}

// Strict ASCII lexicographical order (verified at comptime!) for EAT binary search merge.
const cpuset_exports = [_]EatAddition{
    .{ .name = "GetProcessDefaultCpuSetMasks", .name_slice = "GetProcessDefaultCpuSetMasks", .fn_ptr = @ptrCast(&stubGetProcessDefaultCpuSetMasks) },
    .{ .name = "GetProcessDefaultCpuSets", .name_slice = "GetProcessDefaultCpuSets", .fn_ptr = @ptrCast(&stubGetProcessDefaultCpuSets) },
    .{ .name = "GetThreadSelectedCpuSetMasks", .name_slice = "GetThreadSelectedCpuSetMasks", .fn_ptr = @ptrCast(&stubGetThreadSelectedCpuSetMasks) },
    .{ .name = "GetThreadSelectedCpuSets", .name_slice = "GetThreadSelectedCpuSets", .fn_ptr = @ptrCast(&stubGetThreadSelectedCpuSets) },
    .{ .name = "SetProcessDefaultCpuSetMasks", .name_slice = "SetProcessDefaultCpuSetMasks", .fn_ptr = @ptrCast(&stubSetProcessDefaultCpuSetMasks) },
    .{ .name = "SetThreadSelectedCpuSetMasks", .name_slice = "SetThreadSelectedCpuSetMasks", .fn_ptr = @ptrCast(&stubSetThreadSelectedCpuSetMasks) },
};

comptime {
    for (1..cpuset_exports.len) |i| {
        if (std.mem.order(u8, cpuset_exports[i - 1].name_slice, cpuset_exports[i].name_slice) != .lt) {
            @compileError("cpuset_exports must be strictly sorted in ASCII order");
        }
    }
}

fn lookupMissingKernelApiN(name: ?[*]const u8, len: usize) ?*const anyopaque {
    for (cpuset_exports) |entry| {
        if (util.strEqN(name, len, entry.name_slice)) return entry.fn_ptr;
    }
    return null;
}

fn logProcEvent(tag: []const u8, mod: ?w.HMODULE, name: ?[*]const u8, len: usize) void {
    lx_log.lineFmt("{s} mod=0x{x} fn={f}", .{ tag, @intFromPtr(mod), lx_log.StrN{ .ptr = name, .len = len } });
}

fn maybeLogKernelMiss(tag: []const u8, mod: ?w.HMODULE, name: ?[*]const u8, len: usize) void {
    if (mod != null and (mod == g_hkernel32 or mod == g_hkernelbase)) {
        const count = @atomicRmw(i32, &g_proc_miss_logs, .Add, 1, .monotonic) + 1;
        if (count <= 64) {
            logProcEvent(tag, mod, name, len);
        }
    }
}

fn hookGetProcAddressCommon(orig_opt: ?PFN_GetProcAddress, tag: []const u8, hmod: ?w.HMODULE, proc_name: ?[*:0]const u8) ?w.FARPROC {
    const orig = orig_opt orelse return null;
    const ret = orig(hmod, proc_name);
    if (ret == null and proc_name != null and @intFromPtr(proc_name) > 0xFFFF) {
        const len = util.strLen(proc_name);
        if (lookupMissingKernelApiN(@ptrCast(proc_name), len)) |stub| {
            logProcEvent(tag, hmod, @ptrCast(proc_name), len);
            w.SetLastError(w.ERROR_SUCCESS);
            return stub;
        }
        maybeLogKernelMiss("[GPA-MISS]", hmod, @ptrCast(proc_name), len);
    }
    return ret;
}

fn hookGetProcAddressKb(hmod: ?w.HMODULE, proc_name: ?[*:0]const u8) callconv(.winapi) ?w.FARPROC {
    return hookGetProcAddressCommon(orig_GetProcAddress_kb, "[CPUSET] kernelbase!GetProcAddress", hmod, proc_name);
}

fn hookGetProcAddressK32(hmod: ?w.HMODULE, proc_name: ?[*:0]const u8) callconv(.winapi) ?w.FARPROC {
    return hookGetProcAddressCommon(orig_GetProcAddress_k32, "[CPUSET] kernel32!GetProcAddress", hmod, proc_name);
}

fn resolveLdrMissingApi(
    st: w.LONG,
    hit_tag: []const u8,
    miss_tag: []const u8,
    mod: ?w.HMODULE,
    fn_name: ?*const w.ANSI_STRING,
    fn_addr: ?*?*anyopaque,
) w.LONG {
    if (st != w.STATUS_SUCCESS) {
        if (fn_name) |an| {
            if (an.Buffer != null and an.Length > 0) {
                if (fn_addr) |out| {
                    if (lookupMissingKernelApiN(an.Buffer, an.Length)) |stub| {
                        out.* = @constCast(stub);
                        logProcEvent(hit_tag, mod, an.Buffer, an.Length);
                        return w.STATUS_SUCCESS;
                    }
                    maybeLogKernelMiss(miss_tag, mod, an.Buffer, an.Length);
                }
            }
        }
    }
    return st;
}

fn hookLdrGetProcedureAddress(
    mod: ?w.HMODULE,
    fn_name: ?*const w.ANSI_STRING,
    ordinal: w.ULONG,
    fn_addr: ?*?*anyopaque,
) callconv(.winapi) w.LONG {
    const orig = orig_LdrGetProcedureAddress orelse return -1;
    const st = orig(mod, fn_name, ordinal, fn_addr);
    return resolveLdrMissingApi(st, "[CPUSET] LdrGetProcedureAddress", "[LDR-MISS]", mod, fn_name, fn_addr);
}

fn hookLdrGetProcedureAddressForCaller(
    mod: ?w.HMODULE,
    fn_name: ?*const w.ANSI_STRING,
    ordinal: w.ULONG,
    fn_addr: ?*?*anyopaque,
    flags: w.ULONG,
    callback: ?*anyopaque,
) callconv(.winapi) w.LONG {
    const orig = orig_LdrGetProcedureAddressForCaller orelse return -1;
    const st = orig(mod, fn_name, ordinal, fn_addr, flags, callback);
    return resolveLdrMissingApi(st, "[CPUSET] LdrGetProcedureAddressForCaller", "[LDRC-MISS]", mod, fn_name, fn_addr);
}

fn eatHasName(base: usize, names: [*]const w.DWORD, count: w.DWORD, target: [*:0]const u8) bool {
    var lo: w.DWORD = 0;
    var hi: w.DWORD = count;
    while (lo < hi) {
        const mid = lo + ((hi - lo) >> 1);
        const s: [*:0]const u8 = @ptrFromInt(base + names[mid]);
        const cmp = util.strCmp(s, target);
        if (cmp == 0) return true;
        if (cmp < 0) lo = mid + 1 else hi = mid;
    }
    return false;
}

fn copyStrRva(base: usize, str_cur: *[*]u8, src: [*:0]const u8) w.DWORD {
    const dst = str_cur.*;
    var i: usize = 0;
    while (src[i] != 0) : (i += 1) {
        dst[i] = src[i];
    }
    dst[i] = 0;
    str_cur.* = dst + i + 1;
    return @intCast(@intFromPtr(dst) - base);
}

fn emitEatTrampolines(base: usize, tramp_page: [*]u8, to_add: []const EatAddition, stub_rvas: []w.DWORD) void {
    for (to_add, 0..) |entry, k| {
        const tramp = tramp_page + k * 16;
        const target: u64 = @intFromPtr(entry.fn_ptr);
        tramp[0] = 0x48; // mov rax, imm64
        tramp[1] = 0xB8;
        inline for (0..8) |b| {
            tramp[2 + b] = @truncate(target >> (b * 8));
        }
        tramp[10] = 0xFF; // jmp rax
        tramp[11] = 0xE0;
        stub_rvas[k] = @intCast(@intFromPtr(tramp) - base);
    }
    _ = w.FlushInstructionCache(w.GetCurrentProcess(), tramp_page, 0x1000);
}

fn patchModuleEat(hmod_opt: ?w.HMODULE, mod_tag: []const u8) void {
    const hmod = hmod_opt orelse {
        lx_log.lineSlice("[EAT] NULL handle for ", mod_tag);
        return;
    };
    const nt = util.peGetNtHeaders(hmod) orelse {
        lx_log.lineSlice("[EAT] bad PE header for ", mod_tag);
        return;
    };
    const exp_dir = &nt.OptionalHeader.DataDirectory[w.IMAGE_DIRECTORY_ENTRY_EXPORT];
    if (exp_dir.VirtualAddress == 0 or exp_dir.Size == 0) {
        lx_log.lineSlice("[EAT] empty export dir for ", mod_tag);
        return;
    }

    const base = @intFromPtr(hmod);
    const old_exp_va = exp_dir.VirtualAddress;
    const old_exp_size = exp_dir.Size;
    const orig_exp: *const w.IMAGE_EXPORT_DIRECTORY = @ptrFromInt(base + old_exp_va);
    const orig_num_funcs = orig_exp.NumberOfFunctions;
    const orig_num_names = orig_exp.NumberOfNames;
    const orig_funcs: [*]const w.DWORD = @ptrFromInt(base + orig_exp.AddressOfFunctions);
    const orig_names: [*]const w.DWORD = @ptrFromInt(base + orig_exp.AddressOfNames);
    const orig_ords: [*]const w.WORD = @ptrFromInt(base + orig_exp.AddressOfNameOrdinals);

    var to_add: [cpuset_exports.len]EatAddition = undefined;
    var add_count: w.DWORD = 0;
    for (cpuset_exports) |entry| {
        if (!eatHasName(base, orig_names, orig_num_names, entry.name)) {
            to_add[add_count] = entry;
            add_count += 1;
        }
    }
    if (add_count == 0) {
        lx_log.lineSlice("[EAT] already present in ", mod_tag);
        return;
    }

    const total_funcs = orig_num_funcs + add_count;
    const total_names = orig_num_names + add_count;
    var str_bytes: usize = 0;
    if (orig_exp.Name != 0) str_bytes += util.strLen(@ptrFromInt(base + orig_exp.Name)) + 1;
    for (0..orig_num_funcs) |i| {
        const rva = orig_funcs[i];
        if (rva >= old_exp_va and rva < old_exp_va + old_exp_size) {
            str_bytes += util.strLen(@ptrFromInt(base + rva)) + 1;
        }
    }
    for (to_add[0..add_count]) |entry| {
        str_bytes += entry.name_slice.len + 1;
    }

    var off: usize = (@sizeOf(w.IMAGE_EXPORT_DIRECTORY) + 7) & ~@as(usize, 7);
    const funcs_off = off;
    off += @as(usize, total_funcs) * @sizeOf(w.DWORD);
    const names_off = off;
    off += @as(usize, total_names) * @sizeOf(w.DWORD);
    const ords_off = off;
    off += (@as(usize, total_names) * @sizeOf(w.WORD) + 3) & ~@as(usize, 3);
    const str_off = off;
    const exp_bytes = str_off + str_bytes + 64;
    const total_alloc = (0x1000 + exp_bytes + 0xFFF) & ~@as(usize, 0xFFF);

    const buf = mem.spotRelay(base, total_alloc) orelse {
        lx_log.lineKv("[EAT] spotRelay FAILED", base, total_alloc, 0);
        return;
    };

    var stub_rvas: [cpuset_exports.len]w.DWORD = undefined;
    emitEatTrampolines(base, buf, to_add[0..add_count], stub_rvas[0..add_count]);

    const exp_buf = buf + 0x1000;
    const new_exp: *w.IMAGE_EXPORT_DIRECTORY = @ptrCast(@alignCast(exp_buf));
    const new_funcs: [*]w.DWORD = @ptrCast(@alignCast(exp_buf + funcs_off));
    const new_names: [*]w.DWORD = @ptrCast(@alignCast(exp_buf + names_off));
    const new_ords: [*]w.WORD = @ptrCast(@alignCast(exp_buf + ords_off));
    var str_cur: [*]u8 = exp_buf + str_off;

    new_exp.* = orig_exp.*;
    new_exp.NumberOfFunctions = total_funcs;
    new_exp.NumberOfNames = total_names;
    new_exp.AddressOfFunctions = @intCast(@intFromPtr(new_funcs) - base);
    new_exp.AddressOfNames = @intCast(@intFromPtr(new_names) - base);
    new_exp.AddressOfNameOrdinals = @intCast(@intFromPtr(new_ords) - base);

    if (orig_exp.Name != 0) {
        new_exp.Name = copyStrRva(base, &str_cur, @ptrFromInt(base + orig_exp.Name));
    }

    for (0..orig_num_funcs) |i| {
        const rva = orig_funcs[i];
        if (rva >= old_exp_va and rva < old_exp_va + old_exp_size) {
            new_funcs[i] = copyStrRva(base, &str_cur, @ptrFromInt(base + rva));
        } else {
            new_funcs[i] = rva;
        }
    }
    for (0..add_count) |k| {
        new_funcs[orig_num_funcs + k] = stub_rvas[k];
    }

    var add_name_rvas: [cpuset_exports.len]w.DWORD = undefined;
    for (0..add_count) |k| {
        add_name_rvas[k] = copyStrRva(base, &str_cur, to_add[k].name);
    }

    // Merge sorted export name tables
    var i: w.DWORD = 0;
    var j: w.DWORD = 0;
    var out_idx: w.DWORD = 0;
    while (i < orig_num_names and j < add_count) : (out_idx += 1) {
        const orig_str: [*:0]const u8 = @ptrFromInt(base + orig_names[i]);
        if (util.strCmp(orig_str, to_add[j].name) < 0) {
            new_names[out_idx] = orig_names[i];
            new_ords[out_idx] = orig_ords[i];
            i += 1;
        } else {
            new_names[out_idx] = add_name_rvas[j];
            new_ords[out_idx] = @intCast(orig_num_funcs + j);
            j += 1;
        }
    }
    while (i < orig_num_names) : ({
        i += 1;
        out_idx += 1;
    }) {
        new_names[out_idx] = orig_names[i];
        new_ords[out_idx] = orig_ords[i];
    }
    while (j < add_count) : ({
        j += 1;
        out_idx += 1;
    }) {
        new_names[out_idx] = add_name_rvas[j];
        new_ords[out_idx] = @intCast(orig_num_funcs + j);
    }

    const new_exp_va: w.DWORD = @intCast(@intFromPtr(exp_buf) - base);
    const new_exp_size: w.DWORD = @intCast(@intFromPtr(str_cur) - @intFromPtr(exp_buf));

    var dummy_prot: w.DWORD = 0;
    if (w.VirtualProtect(buf, 0x1000, w.PAGE_EXECUTE_READ, &dummy_prot) == 0 or
        w.VirtualProtect(exp_buf, total_alloc - 0x1000, w.PAGE_READONLY, &dummy_prot) == 0)
    {
        const err = w.GetLastError();
        _ = w.VirtualFree(buf, 0, w.MEM_RELEASE);
        lx_log.lineKv("[EAT] VirtualProtect W^X FAILED", err, 0, 0);
        return;
    }
    _ = w.FlushInstructionCache(w.GetCurrentProcess(), buf, 0x1000);

    var old_prot: w.DWORD = 0;
    if (w.VirtualProtect(@ptrCast(exp_dir), @sizeOf(w.IMAGE_DATA_DIRECTORY), w.PAGE_READWRITE, &old_prot) != 0) {
        exp_dir.VirtualAddress = new_exp_va;
        exp_dir.Size = new_exp_size;
        _ = w.VirtualProtect(@ptrCast(exp_dir), @sizeOf(w.IMAGE_DATA_DIRECTORY), old_prot, &old_prot);
        lx_log.lineSlice("[EAT] extended ", mod_tag);
        lx_log.lineKv("[EAT] details", add_count, new_exp_va, new_exp_size);
    } else {
        lx_log.lineKv("[EAT] VirtualProtect PE header FAILED", w.GetLastError(), 0, 0);
    }
}

pub fn createHooks(hkernelbase: ?w.HMODULE, hkernel32: ?w.HMODULE) void {
    g_hkernelbase = hkernelbase;
    g_hkernel32 = hkernel32;
    _ = w.MH_CreateHookApi(w.L("kernelbase.dll"), "GetProcAddress", @ptrCast(&hookGetProcAddressKb), @ptrCast(&orig_GetProcAddress_kb));
    _ = w.MH_CreateHookApi(w.L("kernel32.dll"), "GetProcAddress", @ptrCast(&hookGetProcAddressK32), @ptrCast(&orig_GetProcAddress_k32));
    _ = w.MH_CreateHookApi(w.L("ntdll.dll"), "LdrGetProcedureAddress", @ptrCast(&hookLdrGetProcedureAddress), @ptrCast(&orig_LdrGetProcedureAddress));
    _ = w.MH_CreateHookApi(w.L("ntdll.dll"), "LdrGetProcedureAddressForCaller", @ptrCast(&hookLdrGetProcedureAddressForCaller), @ptrCast(&orig_LdrGetProcedureAddressForCaller));
}

pub fn patchEats() void {
    patchModuleEat(g_hkernelbase, "kernelbase.dll");
    patchModuleEat(g_hkernel32, "kernel32.dll");
}
