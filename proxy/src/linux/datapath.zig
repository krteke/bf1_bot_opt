//! Captures `-dataPath` from the parent process and injects it into child BF1 CreateProcessW/A calls.

const w = @import("../win32.zig");
const lx_log = @import("log.zig");
const util = @import("util.zig");

const PFN_CreateProcessW = *const fn (
    ?[*:0]const w.WCHAR,
    ?[*:0]w.WCHAR,
    ?*anyopaque,
    ?*anyopaque,
    w.BOOL,
    w.DWORD,
    ?*anyopaque,
    ?[*:0]const w.WCHAR,
    ?*anyopaque,
    ?*anyopaque,
) callconv(.winapi) w.BOOL;

const PFN_CreateProcessA = *const fn (
    ?[*:0]const u8,
    ?[*:0]u8,
    ?*anyopaque,
    ?*anyopaque,
    w.BOOL,
    w.DWORD,
    ?*anyopaque,
    ?[*:0]const u8,
    ?*anyopaque,
    ?*anyopaque,
) callconv(.winapi) w.BOOL;

var orig_CreateProcessW_kb: ?PFN_CreateProcessW = null;
var orig_CreateProcessW_k32: ?PFN_CreateProcessW = null;
var orig_CreateProcessA_kb: ?PFN_CreateProcessA = null;
var orig_CreateProcessA_k32: ?PFN_CreateProcessA = null;

var g_parent_datapath_w: [1024]w.WCHAR = @splat(0);
var g_parent_datapath_a: [1024]u8 = @splat(0);

pub fn init() void {
    g_parent_datapath_w[0] = 0;
    g_parent_datapath_a[0] = 0;
    const cmd = w.GetCommandLineW() orelse return;
    lx_log.lineWstr("[INIT] cmd=", cmd);

    var cur: ?[*:0]const w.WCHAR = cmd;
    while (util.nextTokenW(&cur)) |tok| {
        if (util.wcsTokenEqI(tok, "-dataPath")) {
            const val = util.nextTokenW(&cur) orelse break;
            const prefix = "-dataPath ";
            if (prefix.len + val.len < g_parent_datapath_w.len) {
                var out: usize = 0;
                for (prefix) |c| {
                    g_parent_datapath_w[out] = c;
                    out += 1;
                }
                for (val) |c| {
                    g_parent_datapath_w[out] = c;
                    out += 1;
                }
                g_parent_datapath_w[out] = 0;
            }
            break;
        }
        if (util.wcsTokenStartsI(tok, "-dataPath=") and tok.len > 10) {
            if (tok.len < g_parent_datapath_w.len) {
                @memcpy(g_parent_datapath_w[0..tok.len], tok);
                g_parent_datapath_w[tok.len] = 0;
            }
            break;
        }
    }

    if (g_parent_datapath_w[0] == 0) return;

    const n = w.WideCharToMultiByte(
        w.CP_ACP,
        0,
        &g_parent_datapath_w,
        -1,
        &g_parent_datapath_a,
        @intCast(g_parent_datapath_a.len),
        null,
        null,
    );
    if (n <= 0) {
        var i: usize = 0;
        while (g_parent_datapath_w[i] != 0 and i + 1 < g_parent_datapath_a.len) : (i += 1) {
            const c = g_parent_datapath_w[i];
            g_parent_datapath_a[i] = if (c < 0x80) @intCast(c) else '?';
        }
        g_parent_datapath_a[i] = 0;
    }
    lx_log.lineWstr("[INIT] captured ", @ptrCast(&g_parent_datapath_w));
}

fn isBf1TargetW(app: ?[*:0]const w.WCHAR, cmd: ?[*:0]const w.WCHAR) bool {
    if (util.wcsContainsI(app, "bf1_no_drm.exe") or util.wcsContainsI(app, "bf1.exe")) return true;
    if (util.wcsContainsI(cmd, "bf1_no_drm.exe") or util.wcsContainsI(cmd, "bf1.exe") or util.wcsHasSwitchI(cmd, "-server", null)) return true;
    return false;
}

fn isBf1TargetA(app: ?[*:0]const u8, cmd: ?[*:0]const u8) bool {
    if (util.strContainsI(app, "bf1_no_drm.exe") or util.strContainsI(app, "bf1.exe")) return true;
    if (util.strContainsI(cmd, "bf1_no_drm.exe") or util.strContainsI(cmd, "bf1.exe") or util.strHasSwitchI(cmd, "-server", null)) return true;
    return false;
}

fn buildInjectedCmdW(app: ?[*:0]const w.WCHAR, cmd: ?[*:0]const w.WCHAR, out: []w.WCHAR) void {
    var pos: usize = 0;
    if (cmd) |c| {
        if (c[0] != 0) {
            var i: usize = 0;
            while (c[i] != 0 and pos + 1 < out.len) : (i += 1) {
                out[pos] = c[i];
                pos += 1;
            }
        }
    }
    if (pos == 0) {
        if (app) |a| {
            if (a[0] != 0) {
                if (pos + 1 < out.len) {
                    out[pos] = '"';
                    pos += 1;
                }
                var i: usize = 0;
                while (a[i] != 0 and pos + 1 < out.len) : (i += 1) {
                    out[pos] = a[i];
                    pos += 1;
                }
                if (pos + 1 < out.len) {
                    out[pos] = '"';
                    pos += 1;
                }
            }
        }
    }
    if (pos > 0 and pos + 1 < out.len) {
        out[pos] = ' ';
        pos += 1;
    }
    var i: usize = 0;
    while (g_parent_datapath_w[i] != 0 and pos + 1 < out.len) : (i += 1) {
        out[pos] = g_parent_datapath_w[i];
        pos += 1;
    }
    out[pos] = 0;
}

fn buildInjectedCmdA(app: ?[*:0]const u8, cmd: ?[*:0]const u8, out: []u8) void {
    var pos: usize = 0;
    if (cmd) |c| {
        if (c[0] != 0) {
            var i: usize = 0;
            while (c[i] != 0 and pos + 1 < out.len) : (i += 1) {
                out[pos] = c[i];
                pos += 1;
            }
        }
    }
    if (pos == 0) {
        if (app) |a| {
            if (a[0] != 0) {
                if (pos + 1 < out.len) {
                    out[pos] = '"';
                    pos += 1;
                }
                var i: usize = 0;
                while (a[i] != 0 and pos + 1 < out.len) : (i += 1) {
                    out[pos] = a[i];
                    pos += 1;
                }
                if (pos + 1 < out.len) {
                    out[pos] = '"';
                    pos += 1;
                }
            }
        }
    }
    if (pos > 0 and pos + 1 < out.len) {
        out[pos] = ' ';
        pos += 1;
    }
    var i: usize = 0;
    while (g_parent_datapath_a[i] != 0 and pos + 1 < out.len) : (i += 1) {
        out[pos] = g_parent_datapath_a[i];
        pos += 1;
    }
    out[pos] = 0;
}

fn hookCreateProcessWCommon(
    orig_opt: ?PFN_CreateProcessW,
    tag: []const u8,
    app: ?[*:0]const w.WCHAR,
    cmd: ?[*:0]w.WCHAR,
    pa: ?*anyopaque,
    ta: ?*anyopaque,
    inherit: w.BOOL,
    flags: w.DWORD,
    env: ?*anyopaque,
    cwd: ?[*:0]const w.WCHAR,
    si: ?*anyopaque,
    pi: ?*anyopaque,
) w.BOOL {
    const orig = orig_opt orelse return w.FALSE;
    if (isBf1TargetW(app, cmd)) {
        if (g_parent_datapath_w[0] != 0 and !util.wcsHasSwitchI(cmd, "-dataPath", "-dataPath=")) {
            if (w.VirtualAlloc(null, 4096 * @sizeOf(w.WCHAR), w.MEM_COMMIT | w.MEM_RESERVE, w.PAGE_READWRITE)) |buf_raw| {
                defer _ = w.VirtualFree(buf_raw, 0, w.MEM_RELEASE);
                const new_cmd: *[4096]w.WCHAR = @ptrCast(@alignCast(buf_raw));
                buildInjectedCmdW(app, cmd, new_cmd);
                lx_log.lineFmt("{s} inject cmd={f}", .{ tag, lx_log.Wstr{ .ptr = @ptrCast(new_cmd) } });
                return orig(app, @ptrCast(new_cmd), pa, ta, inherit, flags, env, cwd, si, pi);
            }
        }
        lx_log.lineFmt("{s} passthrough app={f} cmd={f}", .{ tag, lx_log.Wstr{ .ptr = app }, lx_log.Wstr{ .ptr = cmd } });
    }
    return orig(app, cmd, pa, ta, inherit, flags, env, cwd, si, pi);
}

fn hookCreateProcessWKb(app: ?[*:0]const w.WCHAR, cmd: ?[*:0]w.WCHAR, pa: ?*anyopaque, ta: ?*anyopaque, inh: w.BOOL, fl: w.DWORD, env: ?*anyopaque, cwd: ?[*:0]const w.WCHAR, si: ?*anyopaque, pi: ?*anyopaque) callconv(.winapi) w.BOOL {
    return hookCreateProcessWCommon(orig_CreateProcessW_kb, "[CPW-kb]", app, cmd, pa, ta, inh, fl, env, cwd, si, pi);
}

fn hookCreateProcessWK32(app: ?[*:0]const w.WCHAR, cmd: ?[*:0]w.WCHAR, pa: ?*anyopaque, ta: ?*anyopaque, inh: w.BOOL, fl: w.DWORD, env: ?*anyopaque, cwd: ?[*:0]const w.WCHAR, si: ?*anyopaque, pi: ?*anyopaque) callconv(.winapi) w.BOOL {
    return hookCreateProcessWCommon(orig_CreateProcessW_k32, "[CPW-k32]", app, cmd, pa, ta, inh, fl, env, cwd, si, pi);
}

fn hookCreateProcessACommon(
    orig_opt: ?PFN_CreateProcessA,
    tag: []const u8,
    app: ?[*:0]const u8,
    cmd: ?[*:0]u8,
    pa: ?*anyopaque,
    ta: ?*anyopaque,
    inherit: w.BOOL,
    flags: w.DWORD,
    env: ?*anyopaque,
    cwd: ?[*:0]const u8,
    si: ?*anyopaque,
    pi: ?*anyopaque,
) w.BOOL {
    const orig = orig_opt orelse return w.FALSE;
    if (isBf1TargetA(app, cmd)) {
        if (g_parent_datapath_a[0] != 0 and !util.strHasSwitchI(cmd, "-dataPath", "-dataPath=")) {
            if (w.VirtualAlloc(null, 4096, w.MEM_COMMIT | w.MEM_RESERVE, w.PAGE_READWRITE)) |buf_raw| {
                defer _ = w.VirtualFree(buf_raw, 0, w.MEM_RELEASE);
                const new_cmd: *[4096]u8 = @ptrCast(buf_raw);
                buildInjectedCmdA(app, cmd, new_cmd);
                lx_log.lineFmt("{s} inject cmd={f}", .{ tag, lx_log.Cstr{ .ptr = @ptrCast(new_cmd) } });
                return orig(app, @ptrCast(new_cmd), pa, ta, inherit, flags, env, cwd, si, pi);
            }
        }
        lx_log.lineFmt("{s} passthrough app={f} cmd={f}", .{ tag, lx_log.Cstr{ .ptr = app }, lx_log.Cstr{ .ptr = cmd } });
    }
    return orig(app, cmd, pa, ta, inherit, flags, env, cwd, si, pi);
}

fn hookCreateProcessAKb(app: ?[*:0]const u8, cmd: ?[*:0]u8, pa: ?*anyopaque, ta: ?*anyopaque, inh: w.BOOL, fl: w.DWORD, env: ?*anyopaque, cwd: ?[*:0]const u8, si: ?*anyopaque, pi: ?*anyopaque) callconv(.winapi) w.BOOL {
    return hookCreateProcessACommon(orig_CreateProcessA_kb, "[CPA-kb]", app, cmd, pa, ta, inh, fl, env, cwd, si, pi);
}

fn hookCreateProcessAK32(app: ?[*:0]const u8, cmd: ?[*:0]u8, pa: ?*anyopaque, ta: ?*anyopaque, inh: w.BOOL, fl: w.DWORD, env: ?*anyopaque, cwd: ?[*:0]const u8, si: ?*anyopaque, pi: ?*anyopaque) callconv(.winapi) w.BOOL {
    return hookCreateProcessACommon(orig_CreateProcessA_k32, "[CPA-k32]", app, cmd, pa, ta, inh, fl, env, cwd, si, pi);
}

pub fn createHooks() void {
    _ = w.MH_CreateHookApi(w.L("kernelbase.dll"), "CreateProcessW", @ptrCast(&hookCreateProcessWKb), @ptrCast(&orig_CreateProcessW_kb));
    _ = w.MH_CreateHookApi(w.L("kernel32.dll"), "CreateProcessW", @ptrCast(&hookCreateProcessWK32), @ptrCast(&orig_CreateProcessW_k32));
    _ = w.MH_CreateHookApi(w.L("kernelbase.dll"), "CreateProcessA", @ptrCast(&hookCreateProcessAKb), @ptrCast(&orig_CreateProcessA_kb));
    _ = w.MH_CreateHookApi(w.L("kernel32.dll"), "CreateProcessA", @ptrCast(&hookCreateProcessAK32), @ptrCast(&orig_CreateProcessA_k32));
}

pub fn logInitStatus() void {
    lx_log.lineKv(
        "[INIT] v4-cp hooks done",
        @intFromPtr(orig_CreateProcessW_kb),
        @intFromPtr(orig_CreateProcessW_k32),
        @intFromPtr(orig_CreateProcessA_kb),
    );
}
