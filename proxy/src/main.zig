//! Merged `dinput8.dll` proxy entrypoint for BF1 (`5161504` / `bf1_no_drm.exe`) + MSK Alpha v0.5 / v0.5.1 on Linux/Proton.

const std = @import("std");
const build_options = @import("build_options");
const w = @import("win32.zig");
const mem = @import("mem.zig");
const log = @import("log.zig");
const ini = @import("ini.zig");
const mod_layout = @import("mod_layout.zig");
const lx = @import("linux/mod.zig");
const state = @import("gameplay/state.zig");
const elites = @import("gameplay/elites.zig");
const server = @import("gameplay/server.zig");
const host_mod = @import("gameplay/host.zig");
const tuning = @import("gameplay/tuning.zig");

/// Minimal DLL-safe panic handler: writes to OutputDebugStringA and opportunistically to
/// bf1bot_patch.log without touching stderr or risking Loader Lock / SRWLOCK deadlock.
fn dllPanic(msg: []const u8, _: ?usize) noreturn {
    log.writePanic(msg);
    @trap();
}

pub const panic = std.debug.FullPanic(dllPanic);

const PFN_DirectInput8Create = *const fn (?w.HINSTANCE, w.DWORD, ?*const w.GUID, ?*?*anyopaque, ?*anyopaque) callconv(.winapi) w.HRESULT;
const PFN_GetdfDIJoystick = *const fn () callconv(.winapi) ?*anyopaque;
const PFN_DllCanUnloadNow = *const fn () callconv(.winapi) w.HRESULT;
const PFN_DllGetClassObject = *const fn (?*const w.GUID, ?*const w.GUID, ?*?*anyopaque) callconv(.winapi) w.HRESULT;
const PFN_DllRegisterServer = *const fn () callconv(.winapi) w.HRESULT;
const PFN_DllUnregisterServer = *const fn () callconv(.winapi) w.HRESULT;

var g_self: ?w.HMODULE = null;
var g_msk_mod: ?w.HMODULE = null;
var g_real: ?w.HMODULE = null;
var g_real_once: w.INIT_ONCE = .{};
var g_mod_started: i32 = 0;

fn initPaths() bool {
    const n = w.GetModuleFileNameW(g_self, &state.g_selfpath, @intCast(state.g_selfpath.len));
    if (n == 0 or n >= state.g_selfpath.len) return false;
    if (ini.lastPathSep(&state.g_selfpath) == null) return false;

    if (!ini.replaceBasenameW(&state.g_selfpath, w.L("bf1bot.dll"), &state.g_modpath)) return false;
    if (w.GetFileAttributesW(@ptrCast(&state.g_modpath)) == w.INVALID_FILE_ATTRIBUTES) {
        if (ini.replaceBasenameW(&state.g_selfpath, w.L("dinput8_misaka.dll"), &state.g_modpath) and
            w.GetFileAttributesW(@ptrCast(&state.g_modpath)) == w.INVALID_FILE_ATTRIBUTES)
        {
            _ = ini.replaceBasenameW(&state.g_selfpath, w.L("bf1bot.dll"), &state.g_modpath);
        }
    }
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L("bf1bot_names.txt"), &state.g_namespath)) return false;
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L("config.txt"), &state.g_configpath)) return false;
    if (!log.switchBasename(&state.g_selfpath, w.L("bf1bot_patch.log"))) return false;

    const exe_n = w.GetModuleFileNameW(null, &state.g_exepath, @intCast(state.g_exepath.len));
    if (exe_n == 0 or exe_n >= state.g_exepath.len) state.g_exepath[0] = 0;

    var t = w.GetTempPathW(@intCast(log.g_temp_log.len), &log.g_temp_log);
    if (t != 0 and t < log.g_temp_log.len - 48) {
        if (log.g_temp_log[t - 1] != '\\') {
            log.g_temp_log[t] = '\\';
            t += 1;
            log.g_temp_log[t] = 0;
        }
        var suffix: [48]u8 = undefined;
        const s = std.fmt.bufPrint(&suffix, "BF1BOT-{d}-patch.log", .{w.GetCurrentProcessId()}) catch "";
        for (s, 0..) |c, i| log.g_temp_log[t + i] = c;
        log.g_temp_log[t + s.len] = 0;
    } else {
        log.g_temp_log[0] = 0;
    }
    return true;
}

fn hostMatches(expected_hex: []const u8) bool {
    const exe = w.CreateFileW(
        @ptrCast(&state.g_exepath),
        w.GENERIC_READ,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE,
        null,
        w.OPEN_EXISTING,
        0,
        null,
    );
    if (exe == w.INVALID_HANDLE_VALUE) return false;
    defer _ = w.CloseHandle(exe);
    var got: [64]u8 = undefined;
    return ini.fileSha256Hex(exe, &got) and std.mem.eql(u8, &got, expected_hex);
}

fn envIsOne(name: [*:0]const w.WCHAR) bool {
    var flag: [2]w.WCHAR = .{ 0, 0 };
    return w.GetEnvironmentVariableW(name, &flag, 2) == 1 and flag[0] == '1';
}

fn detectAlphaPhase() state.AlphaPhase {
    const cmd = w.GetCommandLineW();
    const env_server = envIsOne(w.L("BF1BOT_ALPHA_SERVER"));
    const env_client = envIsOne(w.L("BF1BOT_ALPHA_CLIENT"));
    const has_server = lx.util.wcsHasSwitchI(cmd, "-server", null);
    const has_client = lx.util.wcsHasSwitchI(cmd, "-Client.ServerIp", "-Client.ServerIp=");
    const has_backend = lx.util.wcsHasSwitchI(cmd, "-Online.Backend", "-Online.Backend=") or
        lx.util.wcsHasSwitchI(cmd, "-Server.OutgoingFrequency", "-Server.OutgoingFrequency=");

    if (has_server or env_server) {
        state.alpha_server = true;
        state.alpha_client = false;
        return if (has_backend or env_server) .server else .boot;
    }
    if (has_client or env_client) {
        state.alpha_server = false;
        state.alpha_client = true;
        return if (has_backend) .game else .boot;
    }
    state.alpha_server = false;
    state.alpha_client = false;
    return if (has_backend) .game else .boot;
}

fn alphaBaseline() bool {
    return state.alpha_phase == .game and envIsOne(w.L("BF1BOT_ALPHA_BASELINE"));
}

fn startAlpha5(mod: ?w.HMODULE) void {
    _ = log.switchBasename(&state.g_selfpath, w.L("bf1bot_test5.log"));

    log.plog("test5 AI start {s}", .{build_options.product_version});
    if (mod == null or mod == g_self) {
        log.plog("test5 AI unavailable: mod load failed", .{});
        return;
    }
    if (alphaBaseline()) {
        log.plog("test5 AI disabled: Alpha solo baseline", .{});
        return;
    }
    if (state.alpha_server) {
        log.plog("Alpha server v5 stage=module_loaded", .{});
    } else {
        log.plog("Alpha solo v2 stage=module_loaded", .{});
    }
    var nt: w.IMAGE_NT_HEADERS64 = undefined;
    if (!mem.mappedPe(mod, &nt) or !host_mod.a5HostStart(@intFromPtr(mod.?), @intFromPtr(w.GetModuleHandleW(null)), @ptrCast(&state.g_configpath))) {
        log.plog("alpha5 host failed: see component status", .{});
    }
}

fn sameFile(modfile: w.HANDLE) bool {
    const self = w.CreateFileW(
        @ptrCast(&state.g_selfpath),
        w.FILE_READ_ATTRIBUTES,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
        null,
        w.OPEN_EXISTING,
        0,
        null,
    );
    if (self == w.INVALID_HANDLE_VALUE) return false;
    defer _ = w.CloseHandle(self);
    var a: w.BY_HANDLE_FILE_INFORMATION = .{};
    var b: w.BY_HANDLE_FILE_INFORMATION = .{};
    return w.GetFileInformationByHandle(self, &a) != 0 and
        w.GetFileInformationByHandle(modfile, &b) != 0 and
        a.dwVolumeSerialNumber == b.dwVolumeSerialNumber and
        a.nFileIndexHigh == b.nFileIndexHigh and
        a.nFileIndexLow == b.nFileIndexLow;
}

fn initMod() void {
    if (@cmpxchgStrong(i32, &g_mod_started, 0, 1, .acq_rel, .monotonic) != null) return;
    if (!initPaths()) {
        w.OutputDebugStringW(w.L("BF1BOT: proxy path unavailable; System32 passthrough"));
        return;
    }

    const f = w.CreateFileW(
        @ptrCast(&state.g_modpath),
        w.GENERIC_READ,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE,
        null,
        w.OPEN_EXISTING,
        0,
        null,
    );
    if (f == w.INVALID_HANDLE_VALUE) {
        log.plog("MSK DLL not found (checked bf1bot.dll / dinput8_misaka.dll); System32 passthrough", .{});
        return;
    }
    if (sameFile(f)) {
        _ = w.CloseHandle(f);
        log.plog("MSK DLL resolves to self; skipping load", .{});
        return;
    }

    var mod_sha: [64]u8 = undefined;
    const has_sha = ini.fileSha256Hex(f, &mod_sha);
    const sha_slice: []const u8 = if (has_sha) &mod_sha else "unknown";
    const is_v051 = has_sha and std.mem.eql(u8, &mod_sha, mod_layout.V051_ALPHA_DLL);
    const is_v05 = has_sha and !is_v051 and std.mem.eql(u8, &mod_sha, mod_layout.V05_ALPHA_DLL);

    const m = w.LoadLibraryW(@ptrCast(&state.g_modpath));
    const err: w.DWORD = if (m != null) 0 else w.GetLastError();
    _ = w.CloseHandle(f);

    g_msk_mod = m;
    _ = lx.setMod(m);

    if (m == null or m == g_self) {
        log.plog("LoadLibraryW(MSK DLL) failed: 0x{x} win32={d}", .{ @intFromPtr(m), err });
        return;
    }

    if ((is_v051 or is_v05) and hostMatches(mod_layout.V04_ALPHA_EXE)) {
        mod_layout.active = if (is_v051) &mod_layout.v051 else &mod_layout.v05;
        state.alpha_phase = detectAlphaPhase();
        _ = log.switchBasename(&state.g_selfpath, w.L("bf1bot_test5.log"));

        if (state.alpha_client) {
            log.plog("Alpha {s} LAN client stage={d}", .{ mod_layout.active.label, @backingInt(state.alpha_phase) });
            log.plog("Alpha {s} client verified", .{mod_layout.active.label});
        } else if (state.alpha_server) {
            log.plog("Alpha server {s} stage={s}", .{
                mod_layout.active.label,
                if (state.alpha_phase == .boot) "bootstrap" else "server",
            });
            log.plog("Alpha {s} server verified", .{mod_layout.active.label});
        } else {
            log.plog("Alpha solo {s} stage={s}", .{
                mod_layout.active.label,
                if (state.alpha_phase == .boot) "bootstrap" else "client",
            });
            log.plog("Alpha {s} solo verified", .{mod_layout.active.label});
        }

        if (state.alpha_phase == .boot) {
            log.plog("Alpha bootstrap module=loaded error={d}", .{err});
            return;
        }

        const host_base = @intFromPtr(w.GetModuleHandleW(null));
        if (state.alpha_phase != .server and !alphaBaseline() and !host_mod.a5HorseReport(host_base)) {
            log.plog("alpha5 horse report unavailable: client layout or installation failed", .{});
        }
        if (state.alpha_client) {
            const players = server.a5LocalControls() or
                envIsOne(w.L("BF1BOT_ALPHA_PLAYER_ELITE")) or
                w.GetPrivateProfileIntW(w.L("OfflineAI"), w.L("ElitePlayers"), 1, @ptrCast(&state.g_configpath)) == 1;
            if (players and state.alpha_phase != .server and !elites.a5PlayerStart(host_base, true, false)) {
                log.plog("alpha5 player_elite stage=unavailable client layout or installation failed", .{});
            }
            if (state.alpha_phase == .game) {
                tuning.startClientSync(host_base);
            }
            return;
        }
        startAlpha5(m);
        return;
    }

    log.plog("Linux compat active; MSK DLL loaded (0x{x} sha256={s}) without gameplay hooks (unmatched build or native host)", .{
        @intFromPtr(m), sha_slice,
    });
}

// ---- DLL Entry Point ----

pub export fn _DllMainCRTStartup(hinst: w.HINSTANCE, reason: w.DWORD, _: ?*anyopaque) callconv(.winapi) w.BOOL {
    if (reason == w.DLL_PROCESS_ATTACH) {
        _ = w.DisableThreadLibraryCalls(hinst);
        g_self = hinst;
        lx.install(hinst);
        initMod();
    } else if (reason == w.DLL_PROCESS_DETACH) {
        server.t5ClosePanel();
        log.close();
    }
    return w.TRUE;
}

// ---- DirectInput8 Export Forwarding ----

fn initReal(_: *w.INIT_ONCE, _: ?*anyopaque, _: *?*anyopaque) callconv(.winapi) w.BOOL {
    var path: [w.MAX_PATH]w.WCHAR = undefined;
    var n = w.GetSystemDirectoryW(&path, w.MAX_PATH);
    const suffix = "\\dinput8.dll";
    if (n == 0 or n + suffix.len >= w.MAX_PATH) return w.FALSE;
    if (path[n - 1] == '\\') n -= 1;
    for (suffix, 0..) |c, i| path[n + i] = c;
    path[n + suffix.len] = 0;
    g_real = w.LoadLibraryW(@ptrCast(&path));
    if (g_real == g_self) g_real = null;
    return if (g_real != null) w.TRUE else w.FALSE;
}

fn realDinput8() ?w.HMODULE {
    return if (w.InitOnceExecuteOnce(&g_real_once, initReal, null, null) != 0) g_real else null;
}

fn resolveDinput8Export(name: [*:0]const u8) ?w.FARPROC {
    if (g_msk_mod != null and g_msk_mod != g_self) {
        if (w.GetProcAddress(g_msk_mod.?, name)) |f| return f;
    }
    if (realDinput8()) |r| return w.GetProcAddress(r, name);
    return null;
}

pub export fn DirectInput8Create(
    hinst: ?w.HINSTANCE,
    ver: w.DWORD,
    riid: ?*const w.GUID,
    ppv: ?*?*anyopaque,
    outer: ?*anyopaque,
) callconv(.winapi) w.HRESULT {
    const f_raw = resolveDinput8Export("DirectInput8Create") orelse return w.E_FAIL;
    const f: PFN_DirectInput8Create = @ptrCast(@alignCast(f_raw));
    return f(hinst, ver, riid, ppv, outer);
}

pub export fn GetdfDIJoystick() callconv(.winapi) ?*anyopaque {
    const f_raw = resolveDinput8Export("GetdfDIJoystick") orelse return null;
    const f: PFN_GetdfDIJoystick = @ptrCast(@alignCast(f_raw));
    return f();
}

pub export fn DllCanUnloadNow() callconv(.winapi) w.HRESULT {
    const f_raw = resolveDinput8Export("DllCanUnloadNow") orelse return w.S_FALSE;
    const f: PFN_DllCanUnloadNow = @ptrCast(@alignCast(f_raw));
    return f();
}

pub export fn DllGetClassObject(
    rclsid: ?*const w.GUID,
    riid: ?*const w.GUID,
    ppv: ?*?*anyopaque,
) callconv(.winapi) w.HRESULT {
    const f_raw = resolveDinput8Export("DllGetClassObject") orelse return w.CLASS_E_CLASSNOTAVAILABLE;
    const f: PFN_DllGetClassObject = @ptrCast(@alignCast(f_raw));
    return f(rclsid, riid, ppv);
}

pub export fn DllRegisterServer() callconv(.winapi) w.HRESULT {
    const f_raw = resolveDinput8Export("DllRegisterServer") orelse return w.S_OK;
    const f: PFN_DllRegisterServer = @ptrCast(@alignCast(f_raw));
    return f();
}

pub export fn DllUnregisterServer() callconv(.winapi) w.HRESULT {
    const f_raw = resolveDinput8Export("DllUnregisterServer") orelse return w.S_OK;
    const f: PFN_DllUnregisterServer = @ptrCast(@alignCast(f_raw));
    return f();
}
