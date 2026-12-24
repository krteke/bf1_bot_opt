//! Linux/Proton compatibility layer entrypoint (installed during DLL_PROCESS_ATTACH before loading MSK DLL).

const w = @import("../win32.zig");
pub const util = @import("util.zig");
const lx_log = @import("log.zig");
const xca = @import("xca.zig");
const cpuset = @import("cpuset.zig");
const datapath = @import("datapath.zig");
const compat = @import("compat.zig");

var g_installed: i32 = 0;

pub fn install(hself: w.HINSTANCE) void {
    if (@cmpxchgStrong(i32, &g_installed, 0, 1, .acq_rel, .monotonic) != null) return;

    lx_log.open(hself);
    datapath.init();

    _ = w.LoadLibraryW(w.L("wintrust.dll"));
    _ = w.LoadLibraryW(w.L("crypt32.dll"));
    _ = w.LoadLibraryW(w.L("user32.dll"));
    const hkernel32 = w.GetModuleHandleW(w.L("kernel32.dll"));
    const hkernelbase = w.GetModuleHandleW(w.L("kernelbase.dll"));

    if (w.MH_Initialize() != w.MH_OK) {
        lx_log.lineKv("[INIT] MH_Initialize FAILED", 0, 0, 0);
        return;
    }

    xca.createHooks();
    cpuset.createHooks(hkernelbase, hkernel32);
    compat.createHooks();
    datapath.createHooks();

    _ = w.MH_EnableHook(w.MH_ALL_HOOKS);
    xca.patchCabinetIat();
    cpuset.patchEats();
    datapath.logInitStatus();
}

pub fn setMod(hmod: ?w.HMODULE) usize {
    const mod_size = compat.setModRange(hmod);
    const err: u64 = if (hmod != null) 0 else w.GetLastError();
    lx_log.lineKv("[INIT] load MSK mod", @intFromPtr(hmod), err, mod_size);
    return mod_size;
}
