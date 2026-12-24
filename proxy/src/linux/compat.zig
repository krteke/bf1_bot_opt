//! Proton compatibility hooks: WinVerifyTrust redirect (`bf1_no_drm.exe` -> `bf1.exe`),
//! CertGetNameStringW OU fallback, startup Sleep stretch, and MSK MessageBox suppression.

const w = @import("../win32.zig");
const lx_log = @import("log.zig");
const util = @import("util.zig");

const PFN_WinVerifyTrust = *const fn (?w.HWND, ?*w.GUID, ?*anyopaque) callconv(.winapi) w.LONG;
const PFN_CertGetNameStringW = *const fn (?*const anyopaque, w.DWORD, w.DWORD, ?*anyopaque, ?[*]w.WCHAR, w.DWORD) callconv(.winapi) w.DWORD;
const PFN_Sleep = *const fn (w.DWORD) callconv(.winapi) void;
const PFN_MessageBoxW = *const fn (?w.HWND, ?[*:0]const w.WCHAR, ?[*:0]const w.WCHAR, w.UINT) callconv(.winapi) i32;
const PFN_MessageBoxA = *const fn (?w.HWND, ?[*:0]const u8, ?[*:0]const u8, w.UINT) callconv(.winapi) i32;

const OID_OU = "2.5.4.11";

var g_mod_base: usize = 0;
var g_mod_end: usize = 0;
var g_stretched_sleeps: i32 = 0;

var orig_WinVerifyTrust: ?PFN_WinVerifyTrust = null;
var orig_CertGetNameStringW: ?PFN_CertGetNameStringW = null;
var orig_Sleep: ?PFN_Sleep = null;
var orig_MessageBoxW: ?PFN_MessageBoxW = null;
var orig_MessageBoxA: ?PFN_MessageBoxA = null;

fn isFromRealMod(caller: usize) bool {
    return g_mod_base != 0 and caller >= g_mod_base and caller < g_mod_end;
}

fn hookWinVerifyTrust(hwnd: ?w.HWND, action: ?*w.GUID, data_opt: ?*anyopaque) callconv(.winapi) w.LONG {
    const orig = orig_WinVerifyTrust orelse return -1;
    if (data_opt) |data_ptr| {
        const wtd: *w.WINTRUST_DATA = @ptrCast(@alignCast(data_ptr));
        if (wtd.dwUnionChoice == w.WTD_CHOICE_FILE) {
            if (wtd.pFile) |pf| {
                if (util.wcsEndsWithI(pf.pcwszFilePath, "bf1_no_drm.exe")) {
                    const orig_path = pf.pcwszFilePath.?;
                    const len = util.wcsLen(orig_path);
                    if (len >= 14 and len < w.MAX_PATH) {
                        var new_path: [w.MAX_PATH]w.WCHAR = undefined;
                        const prefix_len = len - 14;
                        for (0..prefix_len) |i| new_path[i] = orig_path[i];
                        const rep = "bf1.exe";
                        for (rep, 0..) |c, i| new_path[prefix_len + i] = c;
                        new_path[prefix_len + rep.len] = 0;

                        var file_copy = pf.*;
                        file_copy.pcwszFilePath = @ptrCast(&new_path);
                        file_copy.hFile = null;

                        var wtd_copy = wtd.*;
                        wtd_copy.pFile = &file_copy;

                        const res = orig(hwnd, action, @ptrCast(&wtd_copy));
                        wtd.hWVTStateData = wtd_copy.hWVTStateData;
                        lx_log.lineKv("[WVT] redirected bf1_no_drm->bf1.exe", @as(u32, @bitCast(res)), @intFromPtr(wtd.hWVTStateData), 0);
                        return res;
                    }
                }
            }
        }
    }
    const res = orig(hwnd, action, data_opt);
    lx_log.lineKv("[WVT] passthrough", @as(u32, @bitCast(res)), 0, 0);
    return res;
}

fn hookCertGetNameStringW(
    cert: ?*const anyopaque,
    dw_type: w.DWORD,
    dw_flags: w.DWORD,
    type_para: ?*anyopaque,
    name_buf: ?[*]w.WCHAR,
    cch_name: w.DWORD,
) callconv(.winapi) w.DWORD {
    const orig = orig_CertGetNameStringW orelse return 0;
    var ret: w.DWORD = 0;
    if (cert != null) {
        ret = orig(cert, dw_type, dw_flags, type_para, name_buf, cch_name);
    }

    if (dw_type == w.CERT_NAME_ATTR_TYPE and type_para != null and util.strEq(@ptrCast(type_para), OID_OU)) {
        var patched = false;
        if (ret <= 1) {
            const fallback = if ((dw_flags & w.CERT_NAME_ISSUER_FLAG) != 0) "www.digicert.com" else "DICE";
            const needed: w.DWORD = @intCast(fallback.len + 1);
            if (name_buf) |buf| {
                if (cch_name > 0) {
                    const copy_len: usize = @min(needed, cch_name);
                    for (0..copy_len - 1) |i| buf[i] = fallback[i];
                    buf[copy_len - 1] = 0;
                }
            }
            ret = needed;
            patched = true;
        }

        lx_log.lineFmt("[CERT] OU flags=0x{x} {s}={f}", .{
            dw_flags,
            if (patched) "patched" else "orig",
            lx_log.Wstr{ .ptr = if (name_buf != null and cch_name > 0) @ptrCast(name_buf) else null },
        });
    }
    return ret;
}

fn hookSleep(ms_in: w.DWORD) callconv(.winapi) void {
    const orig = orig_Sleep orelse return;
    var ms = ms_in;
    if (ms == 1000 and g_mod_base != 0) {
        const caller = @returnAddress();
        if (isFromRealMod(caller) and w.GetModuleHandleW(w.L("EAWebKit64.dll")) == null) {
            const n = @atomicRmw(i32, &g_stretched_sleeps, .Add, 1, .monotonic) + 1;
            if (n <= 15) ms = 2500;
        }
    }
    orig(ms);
}

fn hookMessageBoxW(hwnd: ?w.HWND, text: ?[*:0]const w.WCHAR, cap: ?[*:0]const w.WCHAR, u_type: w.UINT) callconv(.winapi) i32 {
    const caller = @returnAddress();
    const from_mod = isFromRealMod(caller);

    lx_log.lineFmt("[MsgBoxW] fromMod=0x{x} type=0x{x} cap={f} txt={f}", .{
        @as(u64, if (from_mod) 1 else 0),
        u_type,
        lx_log.Wstr{ .ptr = cap },
        lx_log.Wstr{ .ptr = text },
    });

    if (from_mod and (u_type & w.MB_ICONERROR) == 0) return w.IDOK;
    if (orig_MessageBoxW) |f| return f(hwnd, text, cap, u_type);
    return w.IDOK;
}

fn hookMessageBoxA(hwnd: ?w.HWND, text: ?[*:0]const u8, cap: ?[*:0]const u8, u_type: w.UINT) callconv(.winapi) i32 {
    const caller = @returnAddress();
    const from_mod = isFromRealMod(caller);

    lx_log.lineFmt("[MsgBoxA] fromMod=0x{x} type=0x{x} cap={f} txt={f}", .{
        @as(u64, if (from_mod) 1 else 0),
        u_type,
        lx_log.Cstr{ .ptr = cap },
        lx_log.Cstr{ .ptr = text },
    });

    if (from_mod and (u_type & w.MB_ICONERROR) == 0) return w.IDOK;
    if (orig_MessageBoxA) |f| return f(hwnd, text, cap, u_type);
    return w.IDOK;
}

pub fn createHooks() void {
    _ = w.MH_CreateHookApi(w.L("wintrust.dll"), "WinVerifyTrust", @ptrCast(&hookWinVerifyTrust), @ptrCast(&orig_WinVerifyTrust));
    _ = w.MH_CreateHookApi(w.L("crypt32.dll"), "CertGetNameStringW", @ptrCast(&hookCertGetNameStringW), @ptrCast(&orig_CertGetNameStringW));
    _ = w.MH_CreateHookApi(w.L("kernel32.dll"), "Sleep", @ptrCast(&hookSleep), @ptrCast(&orig_Sleep));
    _ = w.MH_CreateHookApi(w.L("user32.dll"), "MessageBoxW", @ptrCast(&hookMessageBoxW), @ptrCast(&orig_MessageBoxW));
    _ = w.MH_CreateHookApi(w.L("user32.dll"), "MessageBoxA", @ptrCast(&hookMessageBoxA), @ptrCast(&orig_MessageBoxA));
}

pub fn setModRange(hmod: ?w.HMODULE) usize {
    const nt = util.peGetNtHeaders(hmod) orelse return 0;
    g_mod_base = @intFromPtr(hmod);
    g_mod_end = g_mod_base + nt.OptionalHeader.SizeOfImage;
    return g_mod_end - g_mod_base;
}
