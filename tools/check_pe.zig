//! Native Linux PE64 gatekeeper for `dinput8.dll` (`zig build check`).
//! Verifies:
//! 1. Valid x86_64 PE32+ header
//! 2. Exact 6 DirectInput8 exports (@1..@6)
//! 3. Static imports restricted to kernel32.dll (+ optional CRT heap forwarder for MinHook),
//!    cross-checked against local Proton Wine kernel32.dll exports when present
//! 4. Valid PE TLS directory (.tls)
//! 5. Panel detection fingerprint strings

const std = @import("std");

const Section = struct {
    va: u32,
    vsize: u32,
    raw_size: u32,
    raw_ptr: u32,
};

const PeView = struct {
    data: []const u8,
    pe_off: usize,
    opt_off: usize,
    sections: []const Section,

    fn readU16(self: PeView, off: usize) !u16 {
        if (off + 2 > self.data.len) return error.TruncatedPe;
        return std.mem.readInt(u16, self.data[off..][0..2], .little);
    }

    fn readU32(self: PeView, off: usize) !u32 {
        if (off + 4 > self.data.len) return error.TruncatedPe;
        return std.mem.readInt(u32, self.data[off..][0..4], .little);
    }

    fn readU64(self: PeView, off: usize) !u64 {
        if (off + 8 > self.data.len) return error.TruncatedPe;
        return std.mem.readInt(u64, self.data[off..][0..8], .little);
    }

    fn rvaToOff(self: PeView, rva: u32) ?usize {
        for (self.sections) |s| {
            const span = @max(s.vsize, s.raw_size);
            if (rva >= s.va and rva < s.va + span) {
                const delta = rva - s.va;
                if (delta >= s.raw_size) return null;
                const off = @as(usize, s.raw_ptr) + delta;
                if (off < self.data.len) return off;
            }
        }
        return null;
    }

    fn readCstr(self: PeView, rva: u32) ![]const u8 {
        const off = self.rvaToOff(rva) orelse return error.InvalidRva;
        const end = std.mem.findScalarPos(u8, self.data, off, 0) orelse return error.UnterminatedString;
        return self.data[off..end];
    }

    fn dataDir(self: PeView, index: usize) !struct { rva: u32, size: u32 } {
        const dd_off = self.opt_off + 112 + index * 8;
        return .{
            .rva = try self.readU32(dd_off),
            .size = try self.readU32(dd_off + 4),
        };
    }
};

fn parsePe64(arena: std.mem.Allocator, data: []const u8) !PeView {
    if (data.len < 0x100 or data[0] != 'M' or data[1] != 'Z') return error.NotMz;
    const pe_off = std.mem.readInt(u32, data[0x3C..][0..4], .little);
    if (pe_off + 24 + 240 > data.len) return error.TruncatedPe;
    if (!std.mem.eql(u8, data[pe_off .. pe_off + 4], "PE\x00\x00")) return error.NotPe;
    const machine = std.mem.readInt(u16, data[pe_off + 4 ..][0..2], .little);
    if (machine != 0x8664) return error.NotAmd64;
    const nsec = std.mem.readInt(u16, data[pe_off + 6 ..][0..2], .little);
    const opt_sz = std.mem.readInt(u16, data[pe_off + 20 ..][0..2], .little);
    const opt_off = pe_off + 24;
    const magic = std.mem.readInt(u16, data[opt_off..][0..2], .little);
    if (magic != 0x020B) return error.NotPe64;

    const sec_off = opt_off + opt_sz;
    if (sec_off + @as(usize, nsec) * 40 > data.len) return error.TruncatedSections;
    const secs = try arena.alloc(Section, nsec);
    for (0..nsec) |i| {
        const o = sec_off + i * 40;
        secs[i] = .{
            .vsize = std.mem.readInt(u32, data[o + 8 ..][0..4], .little),
            .va = std.mem.readInt(u32, data[o + 12 ..][0..4], .little),
            .raw_size = std.mem.readInt(u32, data[o + 16 ..][0..4], .little),
            .raw_ptr = std.mem.readInt(u32, data[o + 20 ..][0..4], .little),
        };
    }
    return .{ .data = data, .pe_off = pe_off, .opt_off = opt_off, .sections = secs };
}

fn collectExportSet(arena: std.mem.Allocator, pe: PeView) !std.StringHashMapUnmanaged(void) {
    var set: std.StringHashMapUnmanaged(void) = .empty;
    const dir = try pe.dataDir(0);
    if (dir.rva == 0 or dir.size == 0) return set;
    const exp_off = pe.rvaToOff(dir.rva) orelse return error.InvalidExportDir;
    const num_names = try pe.readU32(exp_off + 24);
    const addr_names = try pe.readU32(exp_off + 32);
    const names_off = pe.rvaToOff(addr_names) orelse return error.InvalidExportDir;
    for (0..num_names) |i| {
        const nrva = try pe.readU32(names_off + i * 4);
        const name = try pe.readCstr(nrva);
        try set.put(arena, name, {});
    }
    return set;
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("PE CHECK FAILED: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

fn findKernel32InProtonRoot(arena: std.mem.Allocator, io: std.Io, root: []const u8) ?[]const u8 {
    const subpaths = [_][]const u8{
        "kernel32.dll",
        "files/lib/wine/x86_64-windows/kernel32.dll",
        "files/lib64/wine/x86_64-windows/kernel32.dll",
        "dist/lib/wine/x86_64-windows/kernel32.dll",
        "dist/lib64/wine/x86_64-windows/kernel32.dll",
    };
    for (subpaths) |sub| {
        const cand = std.fs.path.join(arena, &.{ root, sub }) catch continue;
        if (std.Io.Dir.cwd().statFile(io, cand, .{})) |st| {
            if (st.kind == .file) return cand;
        } else |_| {}
    }
    return null;
}

fn discoverProtonKernel32(
    arena: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    explicit_dir: ?[]const u8,
) ?[]const u8 {
    if (explicit_dir) |d| return findKernel32InProtonRoot(arena, io, d);
    if (env.get("PROTON_WINE_DIR")) |d| if (findKernel32InProtonRoot(arena, io, d)) |p| return p;
    if (env.get("PROTONPATH")) |d| if (findKernel32InProtonRoot(arena, io, d)) |p| return p;

    const home = env.get("HOME") orelse "";
    var scan_roots: std.ArrayList([]const u8) = .empty;
    if (home.len > 0) {
        const home_rels = [_][]const u8{
            ".steam/root/compatibilitytools.d",
            ".local/share/Steam/compatibilitytools.d",
            ".steam/steam/steamapps/common",
            ".local/share/Steam/steamapps/common",
        };
        for (home_rels) |rel| {
            if (std.fs.path.join(arena, &.{ home, rel })) |p| scan_roots.append(arena, p) catch {} else |_| {}
        }
    }
    scan_roots.append(arena, "/usr/share/steam/compatibilitytools.d") catch {};

    for (scan_roots.items) |parent| {
        var dir = std.Io.Dir.openDirAbsolute(io, parent, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.kind != .directory and entry.kind != .sym_link) continue;
            // Under steamapps/common, only inspect Proton* folders
            if (std.mem.endsWith(u8, parent, "common") and !std.ascii.startsWithIgnoreCase(entry.name, "proton")) continue;
            const cand = std.fs.path.join(arena, &.{ parent, entry.name }) catch continue;
            if (findKernel32InProtonRoot(arena, io, cand)) |k32| return k32;
        }
    }
    return null;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();

    var dll_path: ?[]const u8 = null;
    var proton_dir: ?[]const u8 = null;

    var args_it = try init.minimal.args.iterateAllocator(arena);
    _ = args_it.next();
    while (args_it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--proton-dir")) {
            proton_dir = args_it.next() orelse fail("missing --proton-dir argument", .{});
        } else if (dll_path == null) {
            dll_path = arg;
        }
    }
    const target_path = dll_path orelse fail("usage: check_pe <dinput8.dll> [--proton-dir <dir>]", .{});

    const dll_bytes = std.Io.Dir.cwd().readFileAlloc(io, target_path, arena, .limited(32 * 1024 * 1024)) catch |err| {
        fail("cannot read {s}: {}", .{ target_path, err });
    };
    const pe = parsePe64(arena, dll_bytes) catch |err| {
        fail("invalid PE64 header in {s}: {}", .{ target_path, err });
    };

    // 1. Export table: exact 6 DirectInput8 exports @1..@6
    const expected_exports = [_]struct { ord: u32, name: []const u8 }{
        .{ .ord = 1, .name = "DirectInput8Create" },
        .{ .ord = 2, .name = "DllCanUnloadNow" },
        .{ .ord = 3, .name = "DllGetClassObject" },
        .{ .ord = 4, .name = "DllRegisterServer" },
        .{ .ord = 5, .name = "DllUnregisterServer" },
        .{ .ord = 6, .name = "GetdfDIJoystick" },
    };

    const exp_dir = try pe.dataDir(0);
    if (exp_dir.rva == 0 or exp_dir.size == 0) fail("missing export directory", .{});
    const exp_off = pe.rvaToOff(exp_dir.rva) orelse fail("bad export directory RVA", .{});
    const base_ord = try pe.readU32(exp_off + 16);
    const num_funcs = try pe.readU32(exp_off + 20);
    const num_names = try pe.readU32(exp_off + 24);
    const addr_names = try pe.readU32(exp_off + 32);
    const addr_ords = try pe.readU32(exp_off + 36);

    if (num_funcs != expected_exports.len or num_names != expected_exports.len) {
        fail("expected exactly {d} exports, found funcs={d} names={d}", .{ expected_exports.len, num_funcs, num_names });
    }
    const names_off = pe.rvaToOff(addr_names) orelse fail("bad AddressOfNames RVA", .{});
    const ords_off = pe.rvaToOff(addr_ords) orelse fail("bad AddressOfNameOrdinals RVA", .{});
    for (expected_exports, 0..) |exp, i| {
        const nrva = try pe.readU32(names_off + i * 4);
        const name = try pe.readCstr(nrva);
        const ord = base_ord + try pe.readU16(ords_off + i * 2);
        if (!std.mem.eql(u8, name, exp.name) or ord != exp.ord) {
            fail("export[{d}] mismatch: got {s}@{d}, expected {s}@{d}", .{ i, name, ord, exp.name, exp.ord });
        }
    }

    // 2. Static imports: kernel32.dll + optional MinHook CRT heap forwarder only
    var proton_k32_exports: ?std.StringHashMapUnmanaged(void) = null;
    const proton_k32_path = discoverProtonKernel32(arena, io, init.environ_map, proton_dir);
    if (proton_dir) |explicit| {
        if (proton_k32_path == null) {
            fail("explicit --proton-dir '{s}' does not contain x86_64-windows kernel32.dll", .{explicit});
        }
    }
    if (proton_k32_path) |kp| {
        const k32_bytes = std.Io.Dir.cwd().readFileAlloc(io, kp, arena, .limited(32 * 1024 * 1024)) catch |err| {
            fail("cannot read Proton kernel32.dll at {s}: {}", .{ kp, err });
        };
        const k32_pe = parsePe64(arena, k32_bytes) catch |err| {
            fail("invalid PE64 header in Proton kernel32.dll at {s}: {}", .{ kp, err });
        };
        proton_k32_exports = try collectExportSet(arena, k32_pe);
    } else {
        std.debug.print("PE CHECK WARNING: Proton kernel32.dll not found — SKIPPED Proton import cross-check (pass -Dproton-dir=<path> to enforce)\n", .{});
    }

    const imp_dir = try pe.dataDir(1);
    if (imp_dir.rva == 0 or imp_dir.size == 0) fail("missing import directory", .{});
    var desc_off = pe.rvaToOff(imp_dir.rva) orelse fail("bad import directory RVA", .{});

    var k32_count: usize = 0;
    var crt_heap_count: usize = 0;
    while (true) : (desc_off += 20) {
        const orig_thunk = try pe.readU32(desc_off);
        const name_rva = try pe.readU32(desc_off + 12);
        const first_thunk = try pe.readU32(desc_off + 16);
        if (orig_thunk == 0 and name_rva == 0 and first_thunk == 0) break;

        const dll_name = try pe.readCstr(name_rva);
        const is_k32 = std.ascii.eqlIgnoreCase(dll_name, "kernel32.dll");
        const is_crt_heap = std.ascii.eqlIgnoreCase(dll_name, "api-ms-win-crt-heap-l1-1-0.dll") or
            std.ascii.eqlIgnoreCase(dll_name, "ucrtbase.dll");
        if (!is_k32 and !is_crt_heap) {
            fail("forbidden static import DLL: {s} (must be dynamically resolved)", .{dll_name});
        }

        const thunk_rva = if (orig_thunk != 0) orig_thunk else first_thunk;
        var toff = pe.rvaToOff(thunk_rva) orelse fail("bad thunk RVA for {s}", .{dll_name});
        while (true) : (toff += 8) {
            const val = try pe.readU64(toff);
            if (val == 0) break;
            if ((val & (@as(u64, 1) << 63)) != 0) {
                fail("ordinal import not allowed in {s}", .{dll_name});
            }
            const sym = try pe.readCstr(@intCast(val + 2));
            if (is_k32) {
                k32_count += 1;
                if (proton_k32_exports) |set| {
                    if (!set.contains(sym)) {
                        fail("kernel32.dll import '{s}' is NOT exported by Proton kernel32.dll!", .{sym});
                    }
                }
            } else {
                if (!std.mem.eql(u8, sym, "malloc") and !std.mem.eql(u8, sym, "free")) {
                    fail("unexpected CRT import {s}!{s}", .{ dll_name, sym });
                }
                crt_heap_count += 1;
            }
        }
    }
    if (k32_count == 0) fail("expected kernel32.dll imports", .{});

    // 3. TLS directory (.tls) required for threadlocal state in gameplay hooks
    const tls_dir = try pe.dataDir(9);
    if (tls_dir.rva == 0 or tls_dir.size == 0) {
        fail("missing PE TLS directory (DataDirectory[9]) — threadlocal variables would crash under Wine!", .{});
    }

    // 4. Panel fingerprint strings
    if (std.mem.find(u8, dll_bytes, "=== linux compat attach ===") == null) {
        fail("missing Linux compat fingerprint string", .{});
    }
    if (std.mem.find(u8, dll_bytes, "alpha5 host roster=") == null) {
        fail("missing alpha5 gameplay fingerprint string", .{});
    }

    std.debug.print(
        "PE CHECK OK: {s} ({d} bytes) | 6/6 exports (@1..@6) | {d} kernel32 imports ({s}) + {d} crt heap | TLS rva=0x{x} | panel fingerprint OK\n",
        .{
            target_path,
            dll_bytes.len,
            k32_count,
            if (proton_k32_exports != null) proton_k32_path.? else "SKIPPED Proton import cross-check",
            crt_heap_count,
            tls_dir.rva,
        },
    );
}
