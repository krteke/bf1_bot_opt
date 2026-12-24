//! Comment/BOM/credential-preserving config.txt, MapList.txt, bf1bot_names.txt,
//! backup/rollback, launch command generator, Steam auto-detection, and user preset store.

const std = @import("std");
const schema = @import("schema.zig");
const live_sync = @import("live_sync.zig");

pub const BACKUP_DIR_NAME = ".bf1_panel_backups";

pub const EnvPaths = struct {
    home: []const u8,
    config_dir: []const u8,
    state_file: []const u8,
    presets_dir: []const u8,

    pub fn init(gpa: std.mem.Allocator, env: *const std.process.Environ.Map) !EnvPaths {
        const raw_home = env.get("HOME");
        const home = try gpa.dupe(u8, if (raw_home != null and raw_home.?.len > 0 and std.fs.path.isAbsolute(raw_home.?))
            raw_home.?
        else
            "/tmp");
        const xdg = env.get("XDG_CONFIG_HOME");
        const config_dir = if (xdg != null and xdg.?.len > 0 and std.fs.path.isAbsolute(xdg.?))
            try std.fs.path.join(gpa, &.{ xdg.?, "bf1-linux-panel" })
        else
            try std.fs.path.join(gpa, &.{ home, ".config", "bf1-linux-panel" });
        return .{
            .home = home,
            .config_dir = config_dir,
            .state_file = try std.fs.path.join(gpa, &.{ config_dir, "state.json" }),
            .presets_dir = try std.fs.path.join(gpa, &.{ config_dir, "presets" }),
        };
    }
};

pub fn atomicWriteBytes(_: std.mem.Allocator, io: std.Io, abs_path: []const u8, data: []const u8) !void {
    const dir_path = std.fs.path.dirname(abs_path) orelse "/";
    const base = std.fs.path.basename(abs_path);
    try std.Io.Dir.cwd().createDirPath(io, dir_path);

    var dir = try std.Io.Dir.openDirAbsolute(io, dir_path, .{});
    defer dir.close(io);

    var atomic = try dir.createFileAtomic(io, base, .{ .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, data);
    try atomic.file.sync(io);
    try atomic.replace(io);
}

pub fn sha256FileHex(arena: std.mem.Allocator, io: std.Io, abs_path: []const u8) ?[]const u8 {
    if (abs_path.len == 0 or !std.fs.path.isAbsolute(abs_path)) return null;
    const file = std.Io.Dir.openFileAbsolute(io, abs_path, .{ .mode = .read_only }) catch return null;
    defer file.close(io);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [65536]u8 = undefined;
    var r = file.reader(io, &buf);
    while (true) {
        var chunk: [16384]u8 = undefined;
        const n = r.interface.readSliceShort(&chunk) catch return null;
        if (n == 0) break;
        hasher.update(chunk[0..n]);
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    const hex_arr = std.fmt.bytesToHex(digest, .lower);
    return arena.dupe(u8, &hex_arr) catch null;
}

pub fn isDir(io: std.Io, path: []const u8) bool {
    if (path.len == 0 or !std.fs.path.isAbsolute(path)) return false;
    var d = std.Io.Dir.openDirAbsolute(io, path, .{}) catch return false;
    d.close(io);
    return true;
}

pub fn resolveExistingAbsDir(arena: std.mem.Allocator, io: std.Io, raw_path: []const u8, home: []const u8) !?[]const u8 {
    const trimmed = std.mem.trim(u8, raw_path, " \t\r\n");
    if (trimmed.len == 0) return null;
    const expanded: []const u8 = if (std.mem.eql(u8, trimmed, "~"))
        home
    else if (std.mem.startsWith(u8, trimmed, "~/"))
        try std.fs.path.join(arena, &.{ home, trimmed[2..] })
    else
        trimmed;
    const resolved = std.Io.Dir.cwd().realPathFileAlloc(io, expanded, arena) catch return null;
    if (!isDir(io, resolved)) return null;
    return resolved;
}

fn isFile(io: std.Io, path: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .file;
}

pub fn fileMtimeSec(io: std.Io, path: []const u8) f64 {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return 0.0;
    const ns: f64 = @floatFromInt(st.mtime.nanoseconds);
    return ns / 1_000_000_000.0;
}

pub fn detectSteamBf1Dirs(arena: std.mem.Allocator, io: std.Io, home: []const u8) ![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    var lib_roots: std.ArrayList([]const u8) = .empty;

    const steam_rel = [_][]const u8{
        ".local/share/Steam",
        ".steam/steam",
        ".steam/root",
        ".var/app/com.valvesoftware.Steam/.local/share/Steam",
    };

    for (steam_rel) |rel| {
        const root = try std.fs.path.join(arena, &.{ home, rel });
        if (!isDir(io, root)) continue;
        try lib_roots.append(arena, root);
        const vdf_path = try std.fs.path.join(arena, &.{ root, "steamapps/libraryfolders.vdf" });
        if (live_sync.readFileAllocSafe(arena, io, vdf_path, 512 * 1024)) |text| {
            var pos: usize = 0;
            while (std.mem.findPos(u8, text, pos, "\"path\"")) |idx| {
                pos = idx + 6;
                const q1 = std.mem.findScalarPos(u8, text, pos, '"') orelse break;
                const q2 = std.mem.findScalarPos(u8, text, q1 + 1, '"') orelse break;
                try lib_roots.append(arena, text[q1 + 1 .. q2]);
                pos = q2 + 1;
            }
        }
    }

    const sub_paths = [_][]const u8{
        "steamapps/common/Battlefield 1",
        "steamapps/common/Battlefield 1/BF1BOT_Alpha_Solo",
        "steamapps/common/Battlefield 1/BF1BOT_Alpha_Server",
    };

    for (lib_roots.items) |lib| {
        for (sub_paths) |sub| {
            const cand = try std.fs.path.join(arena, &.{ lib, sub });
            if (!isDir(io, cand)) continue;
            const rp = std.Io.Dir.cwd().realPathFileAlloc(io, cand, arena) catch cand;
            const bf1_exe = try std.fs.path.join(arena, &.{ rp, "bf1.exe" });
            const nodrm_exe = try std.fs.path.join(arena, &.{ rp, "bf1_no_drm.exe" });
            if (!isFile(io, bf1_exe) and !isFile(io, nodrm_exe)) continue;
            var dup = false;
            for (found.items) |ex| if (std.mem.eql(u8, ex, rp)) {
                dup = true;
                break;
            };
            if (!dup) try found.append(arena, rp);
        }
    }
    return found.items;
}

pub fn loadSavedGameDir(gpa: std.mem.Allocator, io: std.Io, state_file: []const u8) ?[]u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const raw = live_sync.readFileAllocSafe(arena, io, state_file, 64 * 1024) orelse return null;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, raw, .{}) catch return null;
    if (parsed != .object) return null;
    const gd = parsed.object.get("game_dir") orelse return null;
    if (gd != .string or gd.string.len == 0) return null;
    return gpa.dupe(u8, gd.string) catch null;
}

pub fn saveGameDir(arena: std.mem.Allocator, io: std.Io, state_file: []const u8, game_dir: []const u8) !void {
    const body = try std.fmt.allocPrint(arena, "{{\n  \"game_dir\": {f}\n}}\n", .{std.json.fmt(game_dir, .{})});
    try atomicWriteBytes(arena, io, state_file, body);
}

pub fn readServerPort(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8) u16 {
    const p = std.fs.path.join(arena, &.{ game_dir, "ServerSettings.txt" }) catch return 25200;
    const text = live_sync.readFileAllocSafe(arena, io, p, 256 * 1024) orelse return 25200;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "Network.ServerPort")) continue;
        const rest = std.mem.trim(u8, line["Network.ServerPort".len..], " \t");
        var tok_it = std.mem.tokenizeAny(u8, rest, " \t");
        if (tok_it.next()) |tok| {
            const port = std.fmt.parseInt(u16, tok, 10) catch continue;
            if (port >= 1) return port;
        }
    }
    return 25200;
}

pub const HealthCache = struct {
    const ShaEntry = struct {
        path: []u8 = &.{},
        size: u64 = 0,
        mtime_ns: i96 = 0,
        sha: [64]u8 = undefined,
    };

    const DinputEntry = struct {
        path: []u8 = &.{},
        size: u64 = 0,
        mtime_ns: i96 = 0,
        kind: []const u8 = "missing",
        linux_compat: bool = false,
    };

    gpa: std.mem.Allocator,
    mu: std.Io.Mutex = .init,
    sha_entries: [8]ShaEntry = @splat(.{}),
    sha_next: usize = 0,
    dinput: DinputEntry = .{},

    pub fn init(gpa: std.mem.Allocator) HealthCache {
        return .{ .gpa = gpa };
    }

    pub fn getSha256Hex(self: *HealthCache, arena: std.mem.Allocator, io: std.Io, abs_path: []const u8) ?[]const u8 {
        const st = std.Io.Dir.cwd().statFile(io, abs_path, .{}) catch return null;
        if (st.kind != .file) return null;

        self.mu.lockUncancelable(io);
        for (&self.sha_entries) |*e| {
            if (e.path.len > 0 and e.size == st.size and e.mtime_ns == st.mtime.nanoseconds and std.mem.eql(u8, e.path, abs_path)) {
                const copy = arena.dupe(u8, &e.sha) catch null;
                self.mu.unlock(io);
                return copy;
            }
        }
        self.mu.unlock(io);

        const fresh = sha256FileHex(arena, io, abs_path) orelse return null;
        if (fresh.len != 64) return fresh;

        self.mu.lockUncancelable(io);
        defer self.mu.unlock(io);
        var slot: ?*ShaEntry = null;
        for (&self.sha_entries) |*e| {
            if (e.path.len > 0 and std.mem.eql(u8, e.path, abs_path)) {
                slot = e;
                break;
            }
        }
        if (slot == null) {
            slot = &self.sha_entries[self.sha_next];
            self.sha_next = (self.sha_next + 1) % self.sha_entries.len;
            if (slot.?.path.len > 0) self.gpa.free(slot.?.path);
            slot.?.path = self.gpa.dupe(u8, abs_path) catch &.{};
        }
        if (slot.?.path.len > 0) {
            slot.?.size = st.size;
            slot.?.mtime_ns = st.mtime.nanoseconds;
            @memcpy(&slot.?.sha, fresh[0..64]);
        }
        return fresh;
    }

    pub const DinputInfo = struct {
        kind: []const u8,
        linux_compat: bool,
    };

    pub fn inspectDinput8(self: *HealthCache, arena: std.mem.Allocator, io: std.Io, abs_path: []const u8) DinputInfo {
        const st = std.Io.Dir.cwd().statFile(io, abs_path, .{}) catch return .{ .kind = "missing", .linux_compat = false };
        if (st.kind != .file) return .{ .kind = "missing", .linux_compat = false };

        self.mu.lockUncancelable(io);
        if (self.dinput.path.len > 0 and self.dinput.size == st.size and
            self.dinput.mtime_ns == st.mtime.nanoseconds and std.mem.eql(u8, self.dinput.path, abs_path))
        {
            const res: DinputInfo = .{ .kind = self.dinput.kind, .linux_compat = self.dinput.linux_compat };
            self.mu.unlock(io);
            return res;
        }
        self.mu.unlock(io);

        var kind: []const u8 = "missing";
        var linux_compat = false;
        if (live_sync.readFileAllocSafe(arena, io, abs_path, 16 * 1024 * 1024)) |raw| {
            if (std.mem.find(u8, raw, "=== linux compat attach ===") != null and
                std.mem.find(u8, raw, "alpha5 host roster=") != null)
            {
                kind = "linux_merged_proxy";
                linux_compat = true;
            } else {
                var digest: [32]u8 = undefined;
                std.crypto.hash.sha2.Sha256.hash(raw, &digest, .{});
                const sha_buf = std.fmt.bytesToHex(digest, .lower);
                kind = schema.lookupKnownDll(&sha_buf) orelse "unknown_dll";
            }
        }

        self.mu.lockUncancelable(io);
        defer self.mu.unlock(io);
        if (self.dinput.path.len > 0) self.gpa.free(self.dinput.path);
        self.dinput.path = self.gpa.dupe(u8, abs_path) catch &.{};
        if (self.dinput.path.len > 0) {
            self.dinput.size = st.size;
            self.dinput.mtime_ns = st.mtime.nanoseconds;
            self.dinput.kind = kind;
            self.dinput.linux_compat = linux_compat;
        }
        return .{ .kind = kind, .linux_compat = linux_compat };
    }
};

pub fn writeHealthJson(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, cache: *HealthCache, w: anytype) !void {
    if (!isDir(io, game_dir)) {
        try w.print("{{\"exists\":false,\"path\":{f},\"issues\":[\"目录不存在\"]}}", .{std.json.fmt(game_dir, .{})});
        return;
    }

    const dinput_path = try std.fs.path.join(arena, &.{ game_dir, "dinput8.dll" });
    const bf1bot_path = try std.fs.path.join(arena, &.{ game_dir, "bf1bot.dll" });
    const misaka_path = try std.fs.path.join(arena, &.{ game_dir, "dinput8_misaka.dll" });
    const msk_path: ?[]const u8 = if (isFile(io, bf1bot_path))
        bf1bot_path
    else if (isFile(io, misaka_path))
        misaka_path
    else
        null;

    const di = cache.inspectDinput8(arena, io, dinput_path);
    const dinput_kind = di.kind;
    const dinput_linux_compat = di.linux_compat;

    var msk_name: ?[]const u8 = null;
    var msk_version: []const u8 = "missing";
    var msk_sha: ?[]const u8 = null;
    var msk_known = false;
    if (msk_path) |mp| {
        msk_name = std.fs.path.basename(mp);
        msk_sha = cache.getSha256Hex(arena, io, mp);
        if (msk_sha) |s| {
            if (schema.lookupKnownDll(s)) |lbl| {
                msk_version = lbl;
                msk_known = true;
            } else {
                msk_version = "未知版本 MSK DLL";
            }
        } else {
            msk_version = "未知版本 MSK DLL";
        }
    }

    const host_path = try std.fs.path.join(arena, &.{ game_dir, "bf1_no_drm.exe" });
    const host_exists = isFile(io, host_path);
    const host_sha = if (host_exists) cache.getSha256Hex(arena, io, host_path) else null;
    var host_known = false;
    const host_version: []const u8 = if (host_sha) |s| blk: {
        if (schema.lookupKnownHost(s)) |lbl| {
            host_known = true;
            break :blk lbl;
        }
        break :blk "未知 bf1_no_drm.exe";
    } else "missing";

    const has_cabinet = isFile(io, try std.fs.path.join(arena, &.{ game_dir, "cabinet.dll" }));
    const has_lsx = isFile(io, try std.fs.path.join(arena, &.{ game_dir, "2042LSX.dll" }));
    const has_nav = isFile(io, try std.fs.path.join(arena, &.{ game_dir, "navigation.bf1pack" }));
    const has_config = isFile(io, try std.fs.path.join(arena, &.{ game_dir, "config.txt" }));

    var issues: std.ArrayList([]const u8) = .empty;
    if (std.mem.eql(u8, dinput_kind, "missing")) {
        try issues.append(arena, "缺少合并后的 dinput8.dll，请将 zig-out/bin/dinput8.dll 复制到游戏目录");
    } else if (!dinput_linux_compat) {
        try issues.append(arena, try std.fmt.allocPrint(arena, "当前 dinput8.dll ({s}) 未包含 Linux 补丁，请替换为本仓库编译的 dinput8.dll", .{dinput_kind}));
    }
    if (msk_path == null) {
        try issues.append(arena, "未找到原版 MSK DLL（请将原版 dinput8.dll 重命名为 bf1bot.dll 或 dinput8_misaka.dll）");
    } else if (!msk_known) {
        try issues.append(arena, "原版 MSK DLL 版本未匹配（仅支持 Alpha v0.5 / v0.5.1；当前仅 Linux 兼容层可用，玩法钩子不会启用）");
    }
    if (!host_exists) {
        try issues.append(arena, "缺少 bf1_no_drm.exe");
    } else if (!host_known) {
        try issues.append(arena, "bf1_no_drm.exe 哈希未匹配（仅支持 5161504 版本；玩法钩子不会启用）");
    }
    if (!has_cabinet) try issues.append(arena, "缺少 64 位原生 Windows cabinet.dll（Linux/Proton 运行 MSK 解压必需）");
    if (!has_lsx) try issues.append(arena, "缺少 2042LSX.dll");
    if (!has_nav) try issues.append(arena, "缺少 navigation.bf1pack");

    const port = readServerPort(arena, io, game_dir);

    try w.print(
        "{{\"exists\":true,\"path\":{f},\"dinput8\":{{\"kind\":{f},\"linux_compat\":{s}}},\"msk_dll\":{{\"name\":{f},\"version\":{f},\"sha256\":{f}}},\"host\":{{\"exists\":{s},\"version\":{f}}},\"cabinet_dll\":{s},\"lsx_dll\":{s},\"nav_pack\":{s},\"config_txt\":{s},\"server_port\":{d},\"issues\":{f},\"ready\":{s}}}",
        .{
            std.json.fmt(game_dir, .{}),
            std.json.fmt(dinput_kind, .{}),
            if (dinput_linux_compat) "true" else "false",
            std.json.fmt(msk_name, .{}),
            std.json.fmt(msk_version, .{}),
            std.json.fmt(msk_sha, .{}),
            if (host_exists) "true" else "false",
            std.json.fmt(host_version, .{}),
            if (has_cabinet) "true" else "false",
            if (has_lsx) "true" else "false",
            if (has_nav) "true" else "false",
            if (has_config) "true" else "false",
            port,
            std.json.fmt(issues.items, .{}),
            if (issues.items.len == 0) "true" else "false",
        },
    );
}

// ---- INI Parsing & Comment-Preserving Rendering ----

const DecodedIni = struct {
    text: []const u8,
    nl: []const u8,
};

pub fn decodeIniBytes(arena: std.mem.Allocator, raw: []const u8) !DecodedIni {
    var text: []const u8 = undefined;
    if (raw.len >= 2 and raw[0] == 0xFF and raw[1] == 0xFE) {
        if ((raw.len - 2) % 2 != 0) return error.InvalidUtf16;
        const units_len = (raw.len - 2) / 2;
        var units = try arena.alloc(u16, units_len);
        for (0..units_len) |i| {
            units[i] = @as(u16, raw[2 + 2 * i]) | (@as(u16, raw[2 + 2 * i + 1]) << 8);
        }
        text = std.unicode.utf16LeToUtf8Alloc(arena, units) catch return error.InvalidUtf16;
    } else if (raw.len >= 2 and raw[0] == 0xFE and raw[1] == 0xFF) {
        if ((raw.len - 2) % 2 != 0) return error.InvalidUtf16;
        const units_len = (raw.len - 2) / 2;
        var units = try arena.alloc(u16, units_len);
        for (0..units_len) |i| {
            units[i] = (@as(u16, raw[2 + 2 * i]) << 8) | @as(u16, raw[2 + 2 * i + 1]);
        }
        text = std.unicode.utf16LeToUtf8Alloc(arena, units) catch return error.InvalidUtf16;
    } else if (raw.len >= 3 and raw[0] == 0xEF and raw[1] == 0xBB and raw[2] == 0xBF) {
        text = raw[3..];
    } else {
        text = raw;
    }
    const nl: []const u8 = if (std.mem.find(u8, text, "\r\n") != null) "\r\n" else "\n";
    return .{ .text = text, .nl = nl };
}

fn matchSectionHeader(line: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, line, " \t\r");
    if (t.len < 2 or t[0] != '[') return null;
    const close = std.mem.findScalar(u8, t, ']') orelse return null;
    const rest = std.mem.trim(u8, t[close + 1 ..], " \t");
    if (rest.len > 0 and rest[0] != ';' and rest[0] != '#') return null;
    return std.mem.trim(u8, t[1..close], " \t");
}

const KvLine = struct {
    indent: []const u8,
    key: []const u8,
    sep: []const u8,
    val: []const u8,
    tail: []const u8,
};

fn matchKvLine(line: []const u8) ?KvLine {
    var i: usize = 0;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    const indent = line[0..i];
    const key_start = i;
    while (i < line.len) : (i += 1) {
        const c = line[i];
        const ok = std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '-';
        if (!ok) break;
    }
    if (i == key_start) return null;
    const key = line[key_start..i];
    const sep_start = i;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    if (i >= line.len or line[i] != '=') return null;
    i += 1;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    const sep = line[sep_start..i];
    const val_start = i;
    while (i < line.len and line[i] != ';' and line[i] != '#' and line[i] != '\r' and line[i] != '\n') : (i += 1) {}
    var val_end = i;
    if (i < line.len and (line[i] == ';' or line[i] == '#')) {
        while (val_end > val_start and (line[val_end - 1] == ' ' or line[val_end - 1] == '\t')) : (val_end -= 1) {}
    }
    const val_raw = line[val_start..val_end];
    const tail = line[val_end..];
    return .{
        .indent = indent,
        .key = key,
        .sep = sep,
        .val = std.mem.trim(u8, val_raw, " \t"),
        .tail = tail,
    };
}

const IniKv = struct { key: []const u8, val: []const u8 };
const IniSection = struct { name: []const u8, entries: std.ArrayList(IniKv) = .empty };

fn parseIniSections(arena: std.mem.Allocator, text: []const u8) !std.ArrayList(IniSection) {
    var secs: std.ArrayList(IniSection) = .empty;
    var cur_idx: ?usize = null;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (matchSectionHeader(line)) |name| {
            var found_idx: ?usize = null;
            for (secs.items, 0..) |s, idx| {
                if (std.ascii.eqlIgnoreCase(s.name, name)) {
                    found_idx = idx;
                    break;
                }
            }
            if (found_idx) |idx| {
                cur_idx = idx;
            } else {
                cur_idx = secs.items.len;
                try secs.append(arena, .{ .name = name });
            }
            continue;
        }
        if (cur_idx) |idx| {
            if (matchKvLine(line)) |kv| {
                var replaced = false;
                for (secs.items[idx].entries.items) |*e| {
                    if (std.ascii.eqlIgnoreCase(e.key, kv.key)) {
                        e.val = kv.val;
                        replaced = true;
                        break;
                    }
                }
                if (!replaced) try secs.items[idx].entries.append(arena, .{ .key = kv.key, .val = kv.val });
            }
        }
    }
    return secs;
}

fn iniLookup(secs: []const IniSection, sec_name: []const u8, key: []const u8) ?[]const u8 {
    for (secs) |s| {
        if (!std.ascii.eqlIgnoreCase(s.name, sec_name)) continue;
        for (s.entries.items) |e| {
            if (std.ascii.eqlIgnoreCase(e.key, key)) return e.val;
        }
    }
    return null;
}

fn parseIniBool(val: []const u8, default: bool) bool {
    const t = std.mem.trim(u8, val, " \t\r\n");
    if (std.ascii.eqlIgnoreCase(t, "1") or std.ascii.eqlIgnoreCase(t, "true") or
        std.ascii.eqlIgnoreCase(t, "yes") or std.ascii.eqlIgnoreCase(t, "on")) return true;
    if (std.ascii.eqlIgnoreCase(t, "0") or std.ascii.eqlIgnoreCase(t, "false") or
        std.ascii.eqlIgnoreCase(t, "no") or std.ascii.eqlIgnoreCase(t, "off")) return false;
    return default;
}

fn parseIniInt(val: []const u8, default: i64) i64 {
    const t = std.mem.trim(u8, val, " \t\r\n");
    if (std.fmt.parseInt(i64, t, 10)) |n| return n else |_| {}
    if (std.fmt.parseFloat(f64, t)) |f| {
        if (!std.math.isFinite(f)) return default;
        const r = @round(f);
        // Bound strictly inside exact f64-representable i64 range before float->int conversion
        // so malformed inputs like `1e20`, `NaN`, or `Inf` never trigger safety-checked IB.
        if (!std.math.isFinite(r) or r < -9007199254740992.0 or r > 9007199254740992.0) return default;
        return @intFromFloat(r);
    } else |_| {}
    return default;
}

pub const LoadedConfig = struct {
    cfg: schema.Config,
    mtime: f64,
};

pub fn loadConfig(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8) !LoadedConfig {
    var cfg = schema.Config.defaults();
    const path = try std.fs.path.join(arena, &.{ game_dir, "config.txt" });
    const raw = (try live_sync.readFileOptional(arena, io, path, 2 * 1024 * 1024)) orelse return .{ .cfg = cfg, .mtime = 0.0 };
    const mtime = fileMtimeSec(io, path);
    const decoded = try decodeIniBytes(arena, raw);
    const secs = try parseIniSections(arena, decoded.text);

    for (schema.MATCH_FIELDS, 0..) |spec, i| {
        const raw_v = iniLookup(secs.items, spec.section, spec.key) orelse continue;
        switch (spec.field_type) {
            .bool => cfg.match[i] = .{ .bool = parseIniBool(raw_v, spec.default_bool) },
            .int => {
                const v = parseIniInt(raw_v, spec.default_int);
                if (v >= spec.min and v <= spec.max) cfg.match[i] = .{ .int = v };
            },
            .@"enum" => {
                for (spec.choices) |c| {
                    if (std.mem.eql(u8, raw_v, c)) {
                        cfg.match[i] = .{ .str = c };
                        break;
                    }
                }
            },
            else => {},
        }
    }

    for (schema.BOT_SWITCHES, 0..) |sw, i| {
        if (iniLookup(secs.items, "Bots", sw.key)) |raw_v| {
            cfg.switches[i] = parseIniBool(raw_v, sw.default);
        }
    }

    for (schema.OPERATIONS_FIELDS, 0..) |spec, i| {
        if (iniLookup(secs.items, "Operations", spec.key)) |raw_v| {
            const v = parseIniInt(raw_v, spec.default);
            if (v == -1 or (v >= spec.min and v <= spec.max)) cfg.operations[i] = v;
        }
    }

    for (schema.OFFLINE_AI_FIELDS, 0..) |spec, i| {
        const raw_v = iniLookup(secs.items, "OfflineAI", spec.key) orelse continue;
        switch (spec.field_type) {
            .bool => cfg.offline[i] = .{ .bool = parseIniBool(raw_v, spec.default_bool) },
            .int => {
                const v = parseIniInt(raw_v, spec.default_int);
                if (v >= spec.min and v <= spec.max) cfg.offline[i] = .{ .int = v };
            },
            .@"enum" => {
                for (spec.choices) |c| {
                    if (std.ascii.eqlIgnoreCase(raw_v, c)) {
                        cfg.offline[i] = .{ .str = c };
                        break;
                    }
                }
            },
            .weapon_ids, .gadget_ids => {
                var dummy_err: ?[]const u8 = null;
                if (schema.parseIdList(arena, raw_v, if (spec.field_type == .weapon_ids) 256 else 64, &dummy_err)) |clean| {
                    cfg.offline[i] = .{ .str = clean };
                } else |_| {}
            },
        }
    }

    return .{ .cfg = cfg, .mtime = mtime };
}

const DesiredSection = struct {
    name: []const u8,
    keys: std.ArrayList(IniKv) = .empty,
    written: std.ArrayList(bool) = .empty,

    fn add(self: *DesiredSection, arena: std.mem.Allocator, k: []const u8, v: []const u8) !void {
        try self.keys.append(arena, .{ .key = k, .val = v });
        try self.written.append(arena, false);
    }

    fn flushMissing(self: *DesiredSection, arena: std.mem.Allocator, out: *std.ArrayList([]const u8)) !void {
        for (self.keys.items, 0..) |kv, idx| {
            if (!self.written.items[idx]) {
                try out.append(arena, try std.fmt.allocPrint(arena, "{s}={s}", .{ kv.key, kv.val }));
                self.written.items[idx] = true;
            }
        }
    }
};

pub fn renderConfigTxtFromExisting(arena: std.mem.Allocator, existing_raw: ?[]const u8, cfg: *const schema.Config) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var nl: []const u8 = "\n";
    if (existing_raw) |raw| {
        const decoded = try decodeIniBytes(arena, raw);
        nl = decoded.nl;
        var it = std.mem.splitScalar(u8, decoded.text, '\n');
        while (it.next()) |ln| {
            try lines.append(arena, std.mem.trimEnd(u8, ln, "\r"));
        }
        if (lines.items.len > 0 and lines.items[lines.items.len - 1].len == 0 and std.mem.endsWith(u8, decoded.text, "\n")) {
            _ = lines.pop();
        }
    }

    const sec_names = [_][]const u8{ "Match", "Bots", "Player", "Network", "Operations", "OfflineAI" };
    var desired: [sec_names.len]DesiredSection = undefined;
    for (sec_names, 0..) |n, i| desired[i] = .{ .name = n };

    for (schema.MATCH_FIELDS, 0..) |spec, i| {
        const val_str = try cfg.match[i].formatIni(arena);
        for (&desired) |*d| if (std.mem.eql(u8, d.name, spec.section)) try d.add(arena, spec.key, val_str);
    }
    for (schema.BOT_SWITCHES, 0..) |sw, i| {
        try desired[1].add(arena, sw.key, if (cfg.switches[i]) "1" else "0");
    }
    for (schema.OPERATIONS_FIELDS, 0..) |spec, i| {
        try desired[4].add(arena, spec.key, try std.fmt.allocPrint(arena, "{d}", .{cfg.operations[i]}));
    }
    for (schema.OFFLINE_AI_FIELDS, 0..) |spec, i| {
        try desired[5].add(arena, spec.key, try cfg.offline[i].formatIni(arena));
    }

    var out_lines: std.ArrayList([]const u8) = .empty;
    var cur_idx: ?usize = null;

    for (lines.items) |line| {
        if (matchSectionHeader(line)) |sec_name| {
            if (cur_idx) |ci| try desired[ci].flushMissing(arena, &out_lines);
            cur_idx = null;
            for (desired, 0..) |d, idx| {
                if (std.ascii.eqlIgnoreCase(d.name, sec_name)) {
                    cur_idx = idx;
                    break;
                }
            }
            try out_lines.append(arena, line);
            continue;
        }
        if (cur_idx) |ci| {
            if (matchKvLine(line)) |kv| {
                var matched_idx: ?usize = null;
                for (desired[ci].keys.items, 0..) |dkv, idx| {
                    if (std.ascii.eqlIgnoreCase(dkv.key, kv.key)) {
                        matched_idx = idx;
                        break;
                    }
                }
                if (matched_idx) |mi| {
                    if (desired[ci].written.items[mi]) continue; // drop duplicate
                    const target_kv = desired[ci].keys.items[mi];
                    try out_lines.append(arena, try std.fmt.allocPrint(arena, "{s}{s}{s}{s}{s}", .{
                        kv.indent, target_kv.key, kv.sep, target_kv.val, kv.tail,
                    }));
                    desired[ci].written.items[mi] = true;
                    continue;
                }
            }
        }
        try out_lines.append(arena, line);
    }

    if (cur_idx) |ci| try desired[ci].flushMissing(arena, &out_lines);

    for (&desired) |*d| {
        var has_missing = false;
        for (d.written.items) |wr| if (!wr) {
            has_missing = true;
            break;
        };
        if (has_missing) {
            if (out_lines.items.len > 0 and std.mem.trim(u8, out_lines.items[out_lines.items.len - 1], " \t").len > 0) {
                try out_lines.append(arena, "");
            }
            try out_lines.append(arena, try std.fmt.allocPrint(arena, "[{s}]", .{d.name}));
            try d.flushMissing(arena, &out_lines);
        }
    }

    const joined = try std.mem.join(arena, nl, out_lines.items);
    return try std.fmt.allocPrint(arena, "{s}{s}", .{ joined, nl });
}

pub fn renderConfigTxt(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, cfg: *const schema.Config) ![]const u8 {
    const path = try std.fs.path.join(arena, &.{ game_dir, "config.txt" });
    const existing = try live_sync.readFileOptional(arena, io, path, 2 * 1024 * 1024);
    return try renderConfigTxtFromExisting(arena, existing, cfg);
}

// ---- MapList.txt & bf1bot_names.txt ----

pub const MapEntry = struct {
    map: []const u8,
    mode: []const u8,
    rounds: []const u8,
};

pub fn writeMapListJson(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, w: anytype) !void {
    const path = try std.fs.path.join(arena, &.{ game_dir, "MapList.txt" });
    const raw = live_sync.readFileAllocSafe(arena, io, path, 512 * 1024) orelse {
        try w.writeAll("{\"exists\":false,\"entries\":[],\"raw\":\"\"}");
        return;
    };
    var entries: std.ArrayList(MapEntry) = .empty;
    var it = std.mem.splitScalar(u8, raw, '\n');
    while (it.next()) |ln| {
        const s = std.mem.trim(u8, ln, " \t\r");
        if (s.len == 0 or s[0] == '#' or s[0] == ';') continue;
        var tok = std.mem.tokenizeAny(u8, s, " \t");
        const map = tok.next() orelse continue;
        const mode = tok.next() orelse continue;
        const rounds = tok.next() orelse "1";
        try entries.append(arena, .{ .map = map, .mode = mode, .rounds = rounds });
    }
    try w.print("{{\"exists\":true,\"entries\":{f},\"raw\":{f}}}", .{
        std.json.fmt(entries.items, .{}),
        std.json.fmt(raw, .{}),
    });
}

pub fn rewriteMapListModeFromText(arena: std.mem.Allocator, raw: []const u8, mode: []const u8) !?[]const u8 {
    if (!schema.isValidGameMode(mode)) return null;
    const nl: []const u8 = if (std.mem.find(u8, raw, "\r\n") != null) "\r\n" else "\n";
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, raw, '\n');
    while (it.next()) |ln_raw| {
        const ln = std.mem.trimEnd(u8, ln_raw, "\r");
        const s = std.mem.trim(u8, ln, " \t");
        if (s.len == 0 or s[0] == '#' or s[0] == ';') {
            try out.append(arena, ln);
            continue;
        }
        var parts: std.ArrayList([]const u8) = .empty;
        var tok = std.mem.tokenizeAny(u8, s, " \t");
        while (tok.next()) |p| try parts.append(arena, p);
        if (parts.items.len >= 2) {
            parts.items[1] = mode;
            try out.append(arena, try std.mem.join(arena, " ", parts.items));
        } else {
            try out.append(arena, ln);
        }
    }
    if (out.items.len > 0 and out.items[out.items.len - 1].len == 0 and std.mem.endsWith(u8, raw, "\n")) {
        _ = out.pop();
    }
    const joined = try std.mem.join(arena, nl, out.items);
    return try std.fmt.allocPrint(arena, "{s}{s}", .{ joined, nl });
}

pub fn rewriteMapListMode(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, mode: []const u8) !?[]const u8 {
    if (!schema.isValidGameMode(mode)) return null;
    const path = try std.fs.path.join(arena, &.{ game_dir, "MapList.txt" });
    const raw = (try live_sync.readFileOptional(arena, io, path, 512 * 1024)) orelse return null;
    return try rewriteMapListModeFromText(arena, raw, mode);
}

pub const LoadedBotNames = struct {
    exists: bool,
    names: []const []const u8,
};

pub fn loadBotNames(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8) !LoadedBotNames {
    const path = try std.fs.path.join(arena, &.{ game_dir, "bf1bot_names.txt" });
    const raw = (try live_sync.readFileOptional(arena, io, path, 256 * 1024)) orelse
        return .{ .exists = false, .names = &.{} };
    var data: []const u8 = raw;
    if (data.len >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF) data = data[3..];
    var names: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, data, '\n');
    while (it.next()) |ln| {
        const s = std.mem.trim(u8, ln, " \t\r");
        if (s.len > 0) try names.append(arena, s);
    }
    return .{ .exists = true, .names = names.items };
}

pub fn validateBotNames(arena: std.mem.Allocator, arr: []const std.json.Value, err_out: *?[]const u8) ![]const []const u8 {
    var cleaned: std.ArrayList([]const u8) = .empty;
    for (arr) |item| {
        if (item != .string) continue;
        const s = std.mem.trim(u8, item.string, " \t\r\n");
        if (s.len == 0) continue;
        if (s.len > 23) {
            err_out.* = try std.fmt.allocPrint(arena, "人机名称超过 23 字节 UTF-8 上限: '{s}'", .{s});
            return error.InvalidInput;
        }
        for (s) |c| {
            if (c < 32) {
                err_out.* = try std.fmt.allocPrint(arena, "人机名称包含控制字符: '{s}'", .{s});
                return error.InvalidInput;
            }
        }
        var dup = false;
        for (cleaned.items) |ex| if (std.ascii.eqlIgnoreCase(ex, s)) {
            dup = true;
            break;
        };
        if (!dup) try cleaned.append(arena, s);
    }
    if (cleaned.items.len > 255) {
        err_out.* = "自定义人机名称最多 255 个";
        return error.InvalidInput;
    }
    return cleaned.items;
}

// ---- Diff Computation ----

pub const DiffItem = struct {
    section: []const u8,
    key: []const u8,
    label: []const u8,
    sync: []const u8,
    old: schema.Value,
    new: schema.Value,

    pub fn writeJson(self: DiffItem, w: anytype) !void {
        try w.print("{{\"section\":{f},\"key\":{f},\"label\":{f},\"sync\":{f},\"old\":", .{
            std.json.fmt(self.section, .{}),
            std.json.fmt(self.key, .{}),
            std.json.fmt(self.label, .{}),
            std.json.fmt(self.sync, .{}),
        });
        try self.old.writeJson(w);
        try w.writeAll(",\"new\":");
        try self.new.writeJson(w);
        try w.writeByte('}');
    }
};

pub fn computeDiff(arena: std.mem.Allocator, old_cfg: *const schema.Config, new_cfg: *const schema.Config) ![]const DiffItem {
    var diffs: std.ArrayList(DiffItem) = .empty;
    for (schema.MATCH_FIELDS, 0..) |spec, i| {
        if (!old_cfg.match[i].eql(new_cfg.match[i])) {
            try diffs.append(arena, .{ .section = spec.section, .key = spec.key, .label = spec.label, .sync = spec.sync, .old = old_cfg.match[i], .new = new_cfg.match[i] });
        }
    }
    for (schema.BOT_SWITCHES, 0..) |sw, i| {
        if (old_cfg.switches[i] != new_cfg.switches[i]) {
            try diffs.append(arena, .{ .section = "Bots", .key = sw.key, .label = sw.label, .sync = "restart", .old = .{ .bool = old_cfg.switches[i] }, .new = .{ .bool = new_cfg.switches[i] } });
        }
    }
    for (schema.OPERATIONS_FIELDS, 0..) |spec, i| {
        if (old_cfg.operations[i] != new_cfg.operations[i]) {
            try diffs.append(arena, .{ .section = "Operations", .key = spec.key, .label = spec.label, .sync = spec.sync, .old = .{ .int = old_cfg.operations[i] }, .new = .{ .int = new_cfg.operations[i] } });
        }
    }
    for (schema.OFFLINE_AI_FIELDS, 0..) |spec, i| {
        if (!old_cfg.offline[i].eql(new_cfg.offline[i])) {
            try diffs.append(arena, .{ .section = "OfflineAI", .key = spec.key, .label = spec.label, .sync = spec.sync, .old = old_cfg.offline[i], .new = new_cfg.offline[i] });
        }
    }
    return diffs.items;
}

pub fn writeDiffsJson(diffs: []const DiffItem, w: anytype) !void {
    try w.writeByte('[');
    for (diffs, 0..) |d, i| {
        if (i != 0) try w.writeByte(',');
        try d.writeJson(w);
    }
    try w.writeByte(']');
}

// ---- Backups & Rollback ----

fn formatTimestampUtc(arena: std.mem.Allocator, unix_sec: i64) ![]const u8 {
    // Civil date from Unix epoch (Howard Hinnant's algorithm)
    const secs_per_day: i64 = 86400;
    const z = @divFloor(unix_sec, secs_per_day) + 719468;
    const rem = @mod(unix_sec, secs_per_day);
    const era = @divFloor(if (z >= 0) z else z - 146096, 146097);
    const doe: u64 = @intCast(z - era * 146097);
    const yoe: u64 = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    var y: i64 = @as(i64, @intCast(yoe)) + era * 400;
    const doy: u64 = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const mp: u64 = (5 * doy + 2) / 153;
    const d: u64 = doy - (153 * mp + 2) / 5 + 1;
    const m: u64 = if (mp < 10) mp + 3 else mp - 9;
    if (m <= 2) y += 1;
    const hh: u64 = @intCast(@divTrunc(rem, 3600));
    const mm: u64 = @intCast(@divTrunc(@mod(rem, 3600), 60));
    const ss: u64 = @intCast(@mod(rem, 60));
    return try std.fmt.allocPrint(arena, "{d:0>4}{d:0>2}{d:0>2}_{d:0>2}{d:0>2}{d:0>2}", .{ @as(u64, @intCast(y)), m, d, hh, mm, ss });
}

fn pruneBackups(arena: std.mem.Allocator, io: std.Io, root: []const u8, max_keep: usize) void {
    var root_dir = std.Io.Dir.openDirAbsolute(io, root, .{ .iterate = true }) catch return;
    defer root_dir.close(io);
    var dir_names: std.ArrayList([]const u8) = .empty;
    var it = root_dir.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind == .directory) dir_names.append(arena, arena.dupe(u8, e.name) catch continue) catch break;
    }
    std.mem.sort([]const u8, dir_names.items, {}, struct {
        fn cmp(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .gt;
        }
    }.cmp);
    if (dir_names.items.len > max_keep) {
        for (dir_names.items[max_keep..]) |old| {
            root_dir.deleteTree(io, old) catch {};
        }
    }
}

fn createBackupImpl(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, reason: []const u8, do_prune: bool) !?[]const u8 {
    const names = [_][]const u8{ "config.txt", "MapList.txt", "bf1bot_names.txt", "bf1bot_tuning.cfg" };
    var any = false;
    for (names) |n| {
        if (isFile(io, try std.fs.path.join(arena, &.{ game_dir, n }))) any = true;
    }
    if (!any) return null;

    const now_sec = std.Io.Clock.real.now(io).toSeconds();
    const stamp = try formatTimestampUtc(arena, now_sec);
    const root = try std.fs.path.join(arena, &.{ game_dir, BACKUP_DIR_NAME });
    try std.Io.Dir.cwd().createDirPath(io, root);
    var root_dir = try std.Io.Dir.openDirAbsolute(io, root, .{});
    defer root_dir.close(io);

    // Allocate a unique backup directory exclusively so same-second saves never overwrite each other
    // and lexical reverse sorting preserves exact commit order.
    var bid: []const u8 = "";
    var created = false;
    for (0..100) |seq| {
        const candidate = try std.fmt.allocPrint(arena, "{s}_{d:0>2}_{s}", .{ stamp, seq, reason });
        root_dir.createDir(io, candidate, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return err,
        };
        bid = candidate;
        created = true;
        break;
    }
    if (!created) return error.PathAlreadyExists;
    const bdir = try std.fs.path.join(arena, &.{ root, bid });

    for (names) |n| {
        const src = try std.fs.path.join(arena, &.{ game_dir, n });
        if (try live_sync.readFileOptional(arena, io, src, 4 * 1024 * 1024)) |data| {
            const dst = try std.fs.path.join(arena, &.{ bdir, n });
            try atomicWriteBytes(arena, io, dst, data);
        }
    }

    if (do_prune) pruneBackups(arena, io, root, 20);
    return bid;
}

pub fn createBackup(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, reason: []const u8) !?[]const u8 {
    return createBackupImpl(arena, io, game_dir, reason, true);
}

pub const BackupInfo = struct {
    id: []const u8,
    files: []const []const u8,
    mtime: f64,
};

pub fn listBackups(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8) ![]const BackupInfo {
    const root = try std.fs.path.join(arena, &.{ game_dir, BACKUP_DIR_NAME });
    var root_dir = std.Io.Dir.openDirAbsolute(io, root, .{ .iterate = true }) catch return &.{};
    defer root_dir.close(io);

    var list: std.ArrayList(BackupInfo) = .empty;
    var it = root_dir.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind != .directory) continue;
        const id = try arena.dupe(u8, e.name);
        const sub_path = try std.fs.path.join(arena, &.{ root, id });
        var sub_dir = std.Io.Dir.openDirAbsolute(io, sub_path, .{ .iterate = true }) catch continue;
        defer sub_dir.close(io);
        var files: std.ArrayList([]const u8) = .empty;
        var fit = sub_dir.iterate();
        while (fit.next(io) catch null) |fe| {
            if (fe.kind == .file) try files.append(arena, try arena.dupe(u8, fe.name));
        }
        std.mem.sort([]const u8, files.items, {}, struct {
            fn cmp(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.order(u8, a, b) == .lt;
            }
        }.cmp);
        const mtime = fileMtimeSec(io, sub_path);
        try list.append(arena, .{ .id = id, .files = files.items, .mtime = mtime });
    }
    std.mem.sort(BackupInfo, list.items, {}, struct {
        fn cmp(_: void, a: BackupInfo, b: BackupInfo) bool {
            return std.mem.order(u8, a.id, b.id) == .gt;
        }
    }.cmp);
    return list.items;
}

pub fn restoreBackup(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, backup_id: []const u8, err_out: *?[]const u8) ![]const []const u8 {
    if (backup_id.len == 0 or std.mem.find(u8, backup_id, "..") != null) {
        err_out.* = "非法备份 ID";
        return error.InvalidInput;
    }
    for (backup_id) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.' and c != '-') {
            err_out.* = "非法备份 ID";
            return error.InvalidInput;
        }
    }
    const root = try std.fs.path.join(arena, &.{ game_dir, BACKUP_DIR_NAME });
    const bdir = try std.fs.path.join(arena, &.{ root, backup_id });
    if (!isDir(io, bdir)) {
        err_out.* = "备份不存在";
        return error.InvalidInput;
    }

    // Read & validate the target snapshot BEFORE creating pre_rollback or pruning old backups.
    const SnapshotFile = struct { name: []const u8, data: []const u8 };
    var snapshots: std.ArrayList(SnapshotFile) = .empty;
    for ([_][]const u8{ "config.txt", "MapList.txt", "bf1bot_names.txt", "bf1bot_tuning.cfg" }) |name| {
        const src = try std.fs.path.join(arena, &.{ bdir, name });
        if (try live_sync.readFileOptional(arena, io, src, 4 * 1024 * 1024)) |data| {
            try snapshots.append(arena, .{ .name = name, .data = data });
        }
    }
    if (snapshots.items.len == 0) {
        err_out.* = "目标备份为空或不包含可恢复文件";
        return error.InvalidInput;
    }

    _ = try createBackupImpl(arena, io, game_dir, "pre_rollback", false);

    var restored: std.ArrayList([]const u8) = .empty;
    for (snapshots.items) |snap| {
        const dst = try std.fs.path.join(arena, &.{ game_dir, snap.name });
        try atomicWriteBytes(arena, io, dst, snap.data);
        try restored.append(arena, snap.name);
    }

    pruneBackups(arena, io, root, 20);
    return restored.items;
}

// ---- Launch Commands ----

pub const LaunchCommands = struct {
    proton_detected: []const u8,
    extra_args: []const []const u8,
    steam_launch_options: []const u8,
    umu_solo: []const u8,
    umu_server: []const u8,
    umu_join: []const u8,
};

fn formatTrimFloat(arena: std.mem.Allocator, val: f64) ![]const u8 {
    const raw = try std.fmt.allocPrint(arena, "{d:.4}", .{val});
    var end = raw.len;
    while (end > 0 and raw[end - 1] == '0') end -= 1;
    if (end > 0 and raw[end - 1] == '.') end -= 1;
    return raw[0..end];
}

fn scanProtonRoot(arena: std.mem.Allocator, io: std.Io, root: []const u8, require_proton_prefix: bool) ?[]const u8 {
    if (!isDir(io, root)) return null;
    var dir = std.Io.Dir.openDirAbsolute(io, root, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var best: ?[]const u8 = null;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .directory and entry.kind != .sym_link) continue;
        if (require_proton_prefix and !std.ascii.startsWithIgnoreCase(entry.name, "Proton")) continue;
        const cand = std.fs.path.join(arena, &.{ root, entry.name }) catch continue;
        const probe = std.fs.path.join(arena, &.{ cand, "proton" }) catch continue;
        if (!isFile(io, probe)) continue;
        // Prefer deterministic latest-sorted name when multiple versions exist
        if (best == null or std.mem.order(u8, cand, best.?) == .gt) {
            best = cand;
        }
    }
    return best;
}

pub fn detectProtonPath(arena: std.mem.Allocator, io: std.Io, home: []const u8) []const u8 {
    // Dynamically scan standard compatibilitytools.d & Steam common Proton roots without hardcoding any Proton variant.
    const user_compat = [_][]const u8{
        ".steam/root/compatibilitytools.d",
        ".steam/steam/compatibilitytools.d",
        ".local/share/Steam/compatibilitytools.d",
        ".var/app/com.valvesoftware.Steam/.local/share/Steam/compatibilitytools.d",
    };
    if (home.len > 0 and std.fs.path.isAbsolute(home)) {
        for (user_compat) |rel| {
            const root = std.fs.path.join(arena, &.{ home, rel }) catch continue;
            if (scanProtonRoot(arena, io, root, false)) |found| return found;
        }
    }
    for ([_][]const u8{
        "/usr/share/steam/compatibilitytools.d",
        "/usr/local/share/steam/compatibilitytools.d",
    }) |sys_root| {
        if (scanProtonRoot(arena, io, sys_root, false)) |found| return found;
    }
    const steam_common = [_][]const u8{
        ".local/share/Steam/steamapps/common",
        ".steam/steam/steamapps/common",
        ".steam/root/steamapps/common",
        ".var/app/com.valvesoftware.Steam/.local/share/Steam/steamapps/common",
    };
    if (home.len > 0 and std.fs.path.isAbsolute(home)) {
        for (steam_common) |rel| {
            const root = std.fs.path.join(arena, &.{ home, rel }) catch continue;
            if (scanProtonRoot(arena, io, root, true)) |found| return found;
        }
    }
    return "";
}

pub fn buildLaunchCommands(
    arena: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    game_dir: []const u8,
    cfg: *const schema.Config,
    server_ip: []const u8,
    data_path: []const u8,
    proton_path_in: []const u8,
) !LaunchCommands {
    const detected = detectProtonPath(arena, io, home);
    const proton_trim = std.mem.trim(u8, proton_path_in, " \t\r\n");
    const proton_path = if (proton_trim.len > 0) proton_trim else detected;
    const proton_prefix = if (proton_path.len > 0)
        try std.fmt.allocPrint(arena, "PROTONPATH=\"{s}\" ", .{proton_path})
    else
        "";

    var extra: std.ArrayList([]const u8) = .empty;

    if (cfg.getOffline("RespawnEnabled").?.bool) {
        const sec = cfg.getOffline("RespawnSeconds").?.int;
        const sec_f: f64 = @floatFromInt(sec);
        const scale = try formatTrimFloat(arena, sec_f / 15.0);
        const mandown = try formatTrimFloat(arena, @min(1.0, sec_f / 29.0));
        try extra.appendSlice(arena, &.{ "-Server.SoldierRespawnTimeScale", scale, "-SyncedGame.ManDownTimeModifier", mandown });
    }
    const procs = cfg.getOffline("EngineProcessors").?.int;
    if (procs == 4 or procs == 8 or procs == 12 or procs == 16 or procs == 20 or procs == 24) {
        const ps = try std.fmt.allocPrint(arena, "{d}", .{procs});
        try extra.appendSlice(arena, &.{ "-Thread.ProcessorCount", ps, "-Thread.MaxProcessorCount", ps, "-Thread.MinFreeProcessorCount", "0" });
    }
    const dp_trim = std.mem.trim(u8, data_path, " \t\r\n\"");
    if (dp_trim.len > 0) {
        try extra.appendSlice(arena, &.{ "-dataPath", try std.fmt.allocPrint(arena, "\"{s}\"", .{dp_trim}) });
    }

    const extra_str = if (extra.items.len > 0)
        try std.fmt.allocPrint(arena, " {s}", .{try std.mem.join(arena, " ", extra.items)})
    else
        "";

    const overrides = "WINEDLLOVERRIDES=\"dinput8=n,b;cabinet=n,b\"";
    const ip_trim = std.mem.trim(u8, server_ip, " \t\r\n");
    const join_target = if (ip_trim.len > 0)
        ip_trim
    else
        try std.fmt.allocPrint(arena, "127.0.0.1:{d}", .{readServerPort(arena, io, game_dir)});

    return .{
        .proton_detected = detected,
        .extra_args = extra.items,
        .steam_launch_options = try std.fmt.allocPrint(arena, "{s} %command%{s}", .{ overrides, extra_str }),
        .umu_solo = try std.fmt.allocPrint(arena, "{s}{s} umu-run \"{s}/bf1_no_drm.exe\"{s}", .{ proton_prefix, overrides, game_dir, extra_str }),
        .umu_server = try std.fmt.allocPrint(arena, "{s}{s} umu-run \"{s}/bf1_no_drm.exe\" -server{s}", .{ proton_prefix, overrides, game_dir, extra_str }),
        .umu_join = try std.fmt.allocPrint(arena, "{s}{s} umu-run \"{s}/bf1_no_drm.exe\" -Client.ServerIp {s}{s}", .{ proton_prefix, overrides, game_dir, join_target, extra_str }),
    };
}

// ---- User Presets ----

pub fn writeUserPresetsJson(arena: std.mem.Allocator, io: std.Io, presets_dir: []const u8, w: anytype) !void {
    try w.writeByte('[');
    var dir = std.Io.Dir.openDirAbsolute(io, presets_dir, .{ .iterate = true }) catch {
        try w.writeByte(']');
        return;
    };
    defer dir.close(io);

    var files: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind == .file and std.mem.endsWith(u8, e.name, ".json")) {
            try files.append(arena, try arena.dupe(u8, e.name));
        }
    }
    std.mem.sort([]const u8, files.items, {}, struct {
        fn cmp(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.cmp);

    var first = true;
    for (files.items) |fname| {
        const p = try std.fs.path.join(arena, &.{ presets_dir, fname });
        const raw = live_sync.readFileAllocSafe(arena, io, p, 256 * 1024) orelse continue;
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, raw, .{}) catch continue;
        if (parsed != .object) continue;
        const cfg_val = parsed.object.get("config") orelse continue;
        const stem = fname[0 .. fname.len - 5];
        const name = if (parsed.object.get("name")) |v| (if (v == .string and v.string.len > 0) v.string else stem) else stem;
        const desc = if (parsed.object.get("description")) |v| (if (v == .string) v.string else "") else "";
        if (!first) try w.writeByte(',');
        first = false;
        try w.print("{{\"id\":{f},\"name\":{f},\"description\":{f},\"config\":{f},\"custom\":true}}", .{
            std.json.fmt(stem, .{}),
            std.json.fmt(name, .{}),
            std.json.fmt(desc, .{}),
            std.json.fmt(cfg_val, .{}),
        });
    }
    try w.writeByte(']');
}

// ---- Host Unit Tests (Comment/BOM/Credential-Preserving INI & MapList) ----

test "renderConfigTxtFromExisting preserves comments, inline spacing, CRLF, and unknown keys (strips UTF-8 BOM)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const original =
        "\xEF\xBB\xBF# Header comment\r\n" ++
        "[Match]\r\n" ++
        "Mode=Conquest0   ; inline comment\r\n" ++
        "SecretToken=keep_me_intact\r\n" ++
        "Mode=DuplicateOldValue\r\n" ++
        "\r\n" ++
        "[CustomSection]\r\n" ++
        "UserCredential=hunter2\r\n";

    var cfg = schema.Config.defaults();
    for (schema.MATCH_FIELDS, 0..) |spec, i| {
        if (std.mem.eql(u8, spec.key, "Mode")) {
            cfg.match[i] = .{ .str = "Rush0" };
        }
    }

    const rendered = try renderConfigTxtFromExisting(arena, original, &cfg);
    // CRLF preserved
    try std.testing.expect(std.mem.find(u8, rendered, "\r\n") != null);
    // Header comment & unknown keys preserved
    try std.testing.expect(std.mem.find(u8, rendered, "# Header comment\r\n") != null);
    try std.testing.expect(std.mem.find(u8, rendered, "SecretToken=keep_me_intact\r\n") != null);
    try std.testing.expect(std.mem.find(u8, rendered, "[CustomSection]\r\nUserCredential=hunter2\r\n") != null);
    // Mode updated with exact inline spacing & comment preserved, duplicate dropped
    try std.testing.expect(std.mem.find(u8, rendered, "Mode=Rush0   ; inline comment\r\n") != null);
    try std.testing.expect(std.mem.find(u8, rendered, "DuplicateOldValue") == null);
    // Missing sections appended cleanly
    try std.testing.expect(std.mem.find(u8, rendered, "[OfflineAI]\r\n") != null);
}

test "rewriteMapListModeFromText updates modes and preserves comments" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const src =
        "# Rotation\n" ++
        "MP_Amiens Conquest0 1\n" ++
        "MP_Argonne Conquest0 2\n";
    const out = (try rewriteMapListModeFromText(arena, src, "Breakthrough0")) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqualStrings(
        "# Rotation\nMP_Amiens Breakthrough0 1\nMP_Argonne Breakthrough0 2\n",
        out,
    );
    try std.testing.expectEqual(@as(?[]const u8, null), try rewriteMapListModeFromText(arena, src, "NotAMode"));
}

test "validateBotNames trims, deduplicates, and enforces 23-byte UTF-8 limit" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var err_msg: ?[]const u8 = null;
    const good = [_]std.json.Value{
        .{ .string = "  AlphaBot  " },
        .{ .string = "alphabot" },
        .{ .string = "" },
        .{ .string = "Beta_01" },
    };
    const cleaned = try validateBotNames(arena, &good, &err_msg);
    try std.testing.expectEqual(@as(usize, 2), cleaned.len);
    try std.testing.expectEqualStrings("AlphaBot", cleaned[0]);
    try std.testing.expectEqualStrings("Beta_01", cleaned[1]);

    const too_long = [_]std.json.Value{
        .{ .string = "ThisBotNameIsWayOverTwentyThreeBytesLong" },
    };
    try std.testing.expectError(error.InvalidInput, validateBotNames(arena, &too_long, &err_msg));
    try std.testing.expect(err_msg != null);
}

test "decodeIniBytes rejects malformed UTF-16 instead of falling back to raw bytes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Odd-length UTF-16LE
    try std.testing.expectError(error.InvalidUtf16, decodeIniBytes(arena, "\xFF\xFE\x41"));
    // Unpaired high surrogate in UTF-16LE (0xD800)
    try std.testing.expectError(error.InvalidUtf16, decodeIniBytes(arena, "\xFF\xFE\x00\xD8"));
    // Unpaired high surrogate in UTF-16BE (0xD800)
    try std.testing.expectError(error.InvalidUtf16, decodeIniBytes(arena, "\xFE\xFF\xD8\x00"));
    // Valid UTF-16BE "[M]"
    const valid = try decodeIniBytes(arena, "\xFE\xFF\x00[\x00M\x00]");
    try std.testing.expectEqualStrings("[M]", valid.text);
}

test "truncateUtf8Bytes never splits Chinese multibyte characters" {
    var buf: [601]u8 = undefined;
    buf[0] = 'a';
    var pos: usize = 1;
    while (pos + 3 <= buf.len) : (pos += 3) {
        // UTF-8 for '战' (U+6218): E6 88 98
        buf[pos] = 0xE6;
        buf[pos + 1] = 0x88;
        buf[pos + 2] = 0x98;
    }
    const truncated = truncateUtf8Bytes(&buf, 480);
    try std.testing.expect(truncated.len <= 480);
    try std.testing.expectEqual(@as(usize, 478), truncated.len); // 1 + 159*3
    try std.testing.expect(std.unicode.utf8ValidateSlice(truncated));
}

test "restoreBackup reads and restores the 20th oldest backup before pruning" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const game_dir = try tmp.dir.realPathFileAlloc(io, ".", arena);

    // Current live config
    const live_cfg = try std.fs.path.join(arena, &.{ game_dir, "config.txt" });
    try atomicWriteBytes(arena, io, live_cfg, "[Match]\nMode=Conquest0\n");

    // Populate 20 backups; oldest (01) has Rush0
    const root = try std.fs.path.join(arena, &.{ game_dir, BACKUP_DIR_NAME });
    for (1..21) |idx| {
        const bid = try std.fmt.allocPrint(arena, "20260101_0000{d:0>2}_save", .{idx});
        const bfile = try std.fs.path.join(arena, &.{ root, bid, "config.txt" });
        const content = if (idx == 1) "[Match]\nMode=Rush0\n" else "[Match]\nMode=Domination0\n";
        try atomicWriteBytes(arena, io, bfile, content);
    }

    var err_msg: ?[]const u8 = null;
    const restored = try restoreBackup(arena, io, game_dir, "20260101_000001_save", &err_msg);
    try std.testing.expectEqual(@as(usize, 1), restored.len);
    try std.testing.expectEqualStrings("config.txt", restored[0]);

    const after = (try live_sync.readFileOptional(arena, io, live_cfg, 4096)) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqualStrings("[Match]\nMode=Rush0\n", after);

    const remaining = try listBackups(arena, io, game_dir);
    try std.testing.expect(remaining.len <= 20);
}

test "parseIniInt safely handles floats, overflow, NaN, and Inf without panicking" {
    try std.testing.expectEqual(@as(i64, 64), parseIniInt("63.5", 10));
    try std.testing.expectEqual(@as(i64, 10), parseIniInt("1e20", 10));
    try std.testing.expectEqual(@as(i64, 10), parseIniInt("-1e20", 10));
    try std.testing.expectEqual(@as(i64, 10), parseIniInt("NaN", 10));
    try std.testing.expectEqual(@as(i64, 10), parseIniInt("Inf", 10));
    try std.testing.expectEqual(@as(i64, 10), parseIniInt("-Inf", 10));
    try std.testing.expectEqual(@as(i64, 42), parseIniInt(" 42 ", 10));
}

test "createBackup preserves both snapshots on same-second saves and loadBotNames reports missing file" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const game_dir = try tmp.dir.realPathFileAlloc(io, ".", arena);

    // Missing bf1bot_names.txt must report exists=false and empty slice (not built-in defaults).
    const missing_names = try loadBotNames(arena, io, game_dir);
    try std.testing.expect(!missing_names.exists);
    try std.testing.expectEqual(@as(usize, 0), missing_names.names.len);

    const live_cfg = try std.fs.path.join(arena, &.{ game_dir, "config.txt" });
    try atomicWriteBytes(arena, io, live_cfg, "[Match]\nMode=Conquest0\n");
    const bid1 = (try createBackup(arena, io, game_dir, "save")) orelse return error.TestUnexpectedNull;

    try atomicWriteBytes(arena, io, live_cfg, "[Match]\nMode=Rush0\n");
    const bid2 = (try createBackup(arena, io, game_dir, "save")) orelse return error.TestUnexpectedNull;

    try std.testing.expect(!std.mem.eql(u8, bid1, bid2));
    const list = try listBackups(arena, io, game_dir);
    try std.testing.expectEqual(@as(usize, 2), list.len);
    // Reverse lexical order must put the newer commit first even within the same second.
    try std.testing.expectEqualStrings(bid2, list[0].id);
    try std.testing.expectEqualStrings(bid1, list[1].id);
}

test "saveUserPreset rejects slug collision between distinct preset names" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const pdir = try tmp.dir.realPathFileAlloc(io, ".", arena);

    var err_msg: ?[]const u8 = null;
    const empty_obj = std.json.Value{ .object = .empty };
    _ = try saveUserPreset(arena, io, pdir, "Alpha Beta", "desc", empty_obj, &err_msg);
    try std.testing.expectError(error.InvalidInput, saveUserPreset(arena, io, pdir, "Alpha_Beta", "other", empty_obj, &err_msg));
    try std.testing.expect(err_msg != null);
}

fn sanitizeSlug(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var prev_us = false;
    var i: usize = 0;
    while (i < name.len) {
        const c = name[i];
        if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-') {
            try out.append(arena, c);
            prev_us = false;
            i += 1;
        } else if (c >= 0x80) {
            // Preserve valid UTF-8 multibyte chars (e.g. Chinese preset names)
            const seq_len = std.unicode.utf8ByteSequenceLength(c) catch 1;
            if (i + seq_len <= name.len) {
                try out.appendSlice(arena, name[i .. i + seq_len]);
                prev_us = false;
                i += seq_len;
            } else {
                i += 1;
            }
        } else {
            if (!prev_us) {
                try out.append(arena, '_');
                prev_us = true;
            }
            i += 1;
        }
    }
    const trimmed = std.mem.trim(u8, out.items, "_");
    return if (trimmed.len > 0) trimmed else "preset";
}

pub const SavedPreset = struct {
    id: []const u8,
    name: []const u8,
    description: []const u8,
    custom: bool = true,
};

/// Truncates UTF-8 text to at most `max_bytes` without splitting a multibyte codepoint.
pub fn truncateUtf8Bytes(s: []const u8, max_bytes: usize) []const u8 {
    if (s.len <= max_bytes) return s;
    var end = max_bytes;
    while (end > 0 and (s[end] & 0xC0) == 0x80) : (end -= 1) {}
    return s[0..end];
}

pub fn saveUserPreset(
    arena: std.mem.Allocator,
    io: std.Io,
    presets_dir: []const u8,
    name_raw: []const u8,
    desc_raw: []const u8,
    cfg_val: std.json.Value,
    err_out: *?[]const u8,
) !SavedPreset {
    const clean_name = std.mem.trim(u8, name_raw, " \t\r\n");
    const cp_count = std.unicode.utf8CountCodepoints(clean_name) catch 999;
    if (clean_name.len == 0 or cp_count > 48) {
        err_out.* = "预设名称不能为空且不超过 48 字符";
        return error.InvalidInput;
    }
    const validated = try schema.validateConfig(arena, cfg_val, err_out);
    const slug = try sanitizeSlug(arena, clean_name);
    const desc_trim = std.mem.trim(u8, desc_raw, " \t\r\n");
    const desc = truncateUtf8Bytes(desc_trim, 480);

    const fname = try std.fmt.allocPrint(arena, "{s}.json", .{slug});
    const path = try std.fs.path.join(arena, &.{ presets_dir, fname });

    // Prevent silent overwrite when two distinct names collapse to the same slug (e.g. "A B" vs "A_B").
    if (try live_sync.readFileOptional(arena, io, path, 256 * 1024)) |existing_raw| {
        if (std.json.parseFromSliceLeaky(std.json.Value, arena, existing_raw, .{})) |parsed| {
            if (parsed == .object) {
                if (parsed.object.get("name")) |nv| {
                    if (nv == .string and !std.mem.eql(u8, nv.string, clean_name)) {
                        err_out.* = try std.fmt.allocPrint(arena, "预设名称与已有预设「{s}」文件名冲突，请更换名称", .{nv.string});
                        return error.InvalidInput;
                    }
                }
            }
        } else |_| {}
    }

    var aw: std.Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    try w.print("{{\"name\":{f},\"description\":{f},\"config\":", .{
        std.json.fmt(clean_name, .{}),
        std.json.fmt(desc, .{}),
    });
    try validated.writeJson(w);
    try w.writeAll("}\n");

    try atomicWriteBytes(arena, io, path, aw.written());
    return .{ .id = slug, .name = clean_name, .description = desc };
}

pub fn deleteUserPreset(arena: std.mem.Allocator, io: std.Io, presets_dir: []const u8, preset_id: []const u8, err_out: *?[]const u8) !void {
    if (preset_id.len == 0 or std.mem.findScalar(u8, preset_id, '/') != null or
        std.mem.findScalar(u8, preset_id, '\\') != null or std.mem.find(u8, preset_id, "..") != null)
    {
        err_out.* = "非法预设 ID";
        return error.InvalidInput;
    }
    const fname = try std.fmt.allocPrint(arena, "{s}.json", .{preset_id});
    const path = try std.fs.path.join(arena, &.{ presets_dir, fname });
    std.Io.Dir.deleteFileAbsolute(io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}
