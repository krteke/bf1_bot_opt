const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});

    const explicit_optimize = b.option(
        std.builtin.Optimize,
        "optimize",
        "Prioritize performance, safety, or binary size (defaults: DLL=small, panel=safe)",
    );
    const release_override: ?std.builtin.Optimize = switch (b.graph.release_mode) {
        .off, .any => null,
        .fast => .fast,
        .safe => .safe,
        .small => .small,
    };
    const user_optimize = explicit_optimize orelse release_override;
    const dll_optimize = user_optimize orelse .small;
    const panel_optimize = user_optimize orelse .safe;
    const test_optimize = user_optimize orelse .debug;

    const proton_dir = b.option(
        []const u8,
        "proton-dir",
        "Optional Proton directory or x86_64-windows Wine DLL directory for `zig build check`",
    );
    const skip_ui = b.option(
        bool,
        "skip-ui",
        "Skip running `pnpm --dir panel/ui build` before building bf1-panel (requires existing panel/ui/dist)",
    ) orelse false;

    const version = std.mem.trim(u8, @embedFile("VERSION"), " \t\r\n");
    const product_version = b.fmt("{s}-linux-zig", .{version});

    const build_opts = b.addOptions();
    build_opts.addOption([]const u8, "product_version", product_version);

    const shm_mod = b.createModule(.{
        .root_source_file = b.path("shared/shm.zig"),
    });
    const protocol_mod = b.createModule(.{
        .root_source_file = b.path("shared/protocol.zig"),
    });

    // ---- 1. dinput8.dll (x86_64-windows-gnu for Proton) ----
    const win_target = b.resolveTargetQuery(.{
        .cpu_arch = .x86_64,
        .os_tag = .windows,
        .abi = .gnu,
    });

    const proxy_mod = b.createModule(.{
        .root_source_file = b.path("proxy/src/main.zig"),
        .target = win_target,
        .optimize = dll_optimize,
        .link_libc = false,
        .strip = dll_optimize != .debug,
    });
    proxy_mod.addOptions("build_options", build_opts);
    proxy_mod.addImport("shm", shm_mod);
    proxy_mod.addImport("protocol", protocol_mod);
    proxy_mod.linkSystemLibrary("kernel32", .{});
    proxy_mod.addAssemblyFile(b.path("proxy/repair.S"));

    const mh_files = [_][]const u8{
        "buffer.c",
        "hook.c",
        "trampoline.c",
        "hde/hde64.c",
    };
    for (mh_files) |f| {
        const mh_obj_mod = b.createModule(.{
            .target = win_target,
            .optimize = dll_optimize,
            .link_libc = true,
        });
        mh_obj_mod.addIncludePath(b.path("proxy/minhook/include"));
        mh_obj_mod.addCSourceFile(.{
            .file = b.path(b.fmt("proxy/minhook/src/{s}", .{f})),
            .flags = &.{ "-O2", "-Wall", "-fno-stack-protector", "-fno-builtin" },
        });
        proxy_mod.addObject(b.addObject(.{
            .name = b.fmt("mh_{s}", .{std.fs.path.stem(f)}),
            .root_module = mh_obj_mod,
        }));
    }

    const dll = b.addLibrary(.{
        .name = "dinput8",
        .linkage = .dynamic,
        .root_module = proxy_mod,
        .win32_module_definition = b.path("proxy/dinput8.def"),
    });
    dll.entry = .{ .symbol_name = "_DllMainCRTStartup" };
    dll.dll_export_fns = false;

    const install_dll = b.addInstallArtifact(dll, .{});
    const dll_step = b.step("dll", "Build x86_64 Windows dinput8.dll for Linux/Proton");
    dll_step.dependOn(&install_dll.step);
    b.getInstallStep().dependOn(&install_dll.step);

    // ---- 2. Frontend UI bundle (`zig build ui`) & bf1-panel (native Linux standalone binary) ----
    const run_ui = b.addSystemCommand(&.{ "pnpm", "--dir", "panel/ui", "build" });
    run_ui.setCwd(b.path("."));
    const ui_step = b.step("ui", "Build Svelte 5 + Tailwind CSS frontend into panel/ui/dist via pnpm");
    ui_step.dependOn(&run_ui.step);

    const data_assets_mod = b.createModule(.{
        .root_source_file = b.path("panel/data_assets.zig"),
    });
    const ui_assets_mod = b.createModule(.{
        .root_source_file = b.path("panel/ui_assets.zig"),
    });
    const panel_mod = b.createModule(.{
        .root_source_file = b.path("panel/src/main.zig"),
        .target = target,
        .optimize = panel_optimize,
        .strip = panel_optimize != .debug,
    });
    panel_mod.addImport("shm", shm_mod);
    panel_mod.addImport("protocol", protocol_mod);
    panel_mod.addImport("data_assets", data_assets_mod);
    panel_mod.addImport("ui_assets", ui_assets_mod);

    const panel_exe = b.addExecutable(.{
        .name = "bf1-panel",
        .root_module = panel_mod,
    });
    if (!skip_ui) {
        panel_exe.step.dependOn(&run_ui.step);
    }
    const install_panel = b.addInstallArtifact(panel_exe, .{});
    const panel_step = b.step("panel", "Build standalone native Linux bf1-panel binary (builds UI first unless -Dskip-ui)");
    panel_step.dependOn(&install_panel.step);
    b.getInstallStep().dependOn(&install_panel.step);

    // ---- 3. PE compliance gatekeeper (`zig build check`) ----
    const check_pe_mod = b.createModule(.{
        .root_source_file = b.path("tools/check_pe.zig"),
        .target = b.graph.host,
        .optimize = .safe,
    });
    const check_pe_exe = b.addExecutable(.{
        .name = "check_pe",
        .root_module = check_pe_mod,
    });
    const run_check_pe = b.addRunArtifact(check_pe_exe);
    run_check_pe.addArtifactArg2(dll, .{});
    if (proton_dir) |pdir| {
        run_check_pe.addArgs(&.{ "--proton-dir", pdir });
    }
    const check_step = b.step("check", "Verify dinput8.dll PE exports, Proton imports, TLS, and panel fingerprint");
    check_step.dependOn(&run_check_pe.step);

    // ---- 4. Host Unit Tests (`zig build test`) ----
    const test_step = b.step("test", "Run Zig unit tests (SHM, protocol, XCA, loadout, sight, panel)");

    const shm_test_mod = b.createModule(.{
        .root_source_file = b.path("shared/shm.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "shm_test", .root_module = shm_test_mod })).step);

    const protocol_test_mod = b.createModule(.{
        .root_source_file = b.path("shared/protocol.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "protocol_test", .root_module = protocol_test_mod })).step);

    const proxy_test_mod = b.createModule(.{
        .root_source_file = b.path("proxy/src/tests.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    proxy_test_mod.addImport("shm", shm_mod);
    proxy_test_mod.addImport("protocol", protocol_mod);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "proxy_test", .root_module = proxy_test_mod })).step);

    const cfg_test_mod = b.createModule(.{
        .root_source_file = b.path("panel/src/config_store.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    cfg_test_mod.addImport("shm", shm_mod);
    cfg_test_mod.addImport("protocol", protocol_mod);
    cfg_test_mod.addImport("data_assets", data_assets_mod);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "config_store_test", .root_module = cfg_test_mod })).step);

    const live_test_mod = b.createModule(.{
        .root_source_file = b.path("panel/src/live_sync.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    live_test_mod.addImport("shm", shm_mod);
    live_test_mod.addImport("protocol", protocol_mod);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "live_sync_test", .root_module = live_test_mod })).step);

    const tuning_store_test_mod = b.createModule(.{
        .root_source_file = b.path("panel/src/tuning_store.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    tuning_store_test_mod.addImport("shm", shm_mod);
    tuning_store_test_mod.addImport("protocol", protocol_mod);
    tuning_store_test_mod.addImport("data_assets", data_assets_mod);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "tuning_store_test", .root_module = tuning_store_test_mod })).step);
}
