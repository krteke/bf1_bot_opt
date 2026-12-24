//! Zero-dependency native Linux HTTP management panel (`bf1-panel`) for BF1BOT on Proton.
//! Static web UI & equipment catalogs are embedded via `@embedFile`; live SHM sync shares `shared/shm.zig`.

const std = @import("std");
const protocol = @import("protocol");
const ui_assets = @import("ui_assets");
const schema = @import("schema.zig");
const config_store = @import("config_store.zig");
const live_sync = @import("live_sync.zig");
const tuning_store = @import("tuning_store.zig");

const INDEX_HTML = ui_assets.index_html;
const APP_CSS = ui_assets.app_css;
const APP_JS = ui_assets.app_js;

const DEFAULT_PORT: u16 = 18765;
const MAX_BODY: usize = 512 * 1024;
const MAX_CONNS: u32 = 64;
const SOCKET_TIMEOUT_SEC: isize = 15;

const AppState = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env_paths: config_store.EnvPaths,
    catalog_json: []const u8,
    schema_json: []const u8,
    mu: std.Io.Mutex = .init,
    game_dir: []u8,
    health_cache: config_store.HealthCache,
    telemetry_cache: live_sync.TelemetryCache,
    ip_cache: live_sync.Ipv4Cache,
    active_conns: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

    fn getGameDirCopy(self: *AppState, arena: std.mem.Allocator) ![]const u8 {
        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        return try arena.dupe(u8, self.game_dir);
    }

    fn setGameDir(self: *AppState, arena: std.mem.Allocator, raw_path: []const u8, err_out: *?[]const u8) ![]const u8 {
        const resolved = (try config_store.resolveExistingAbsDir(arena, self.io, raw_path, self.env_paths.home)) orelse {
            err_out.* = try std.fmt.allocPrint(arena, "目录不存在或无效: {s}", .{raw_path});
            return error.InvalidInput;
        };

        self.mu.lockUncancelable(self.io);
        defer self.mu.unlock(self.io);
        // Persist first so a state.json write failure never leaves memory switched ahead of disk.
        try config_store.saveGameDir(arena, self.io, self.env_paths.state_file, resolved);
        const duped = try self.gpa.dupe(u8, resolved);
        self.gpa.free(self.game_dir);
        self.game_dir = duped;
        return resolved;
    }

    fn writeStateJson(self: *AppState, arena: std.mem.Allocator, game_dir: []const u8, w: anytype) !void {
        const ips = self.ip_cache.get(arena, self.io);
        const dir_ok = config_store.isDir(self.io, game_dir);
        if (!dir_ok) {
            const def = schema.Config.defaults();
            const def_tuning = tuning_store.TuningConfig.defaults();
            try w.print("{{\"game_dir\":{f},\"health\":{{\"exists\":false,\"issues\":[\"请先选择《战地 1》游戏目录\"]}},\"config\":", .{
                std.json.fmt(game_dir, .{}),
            });
            try def.writeJson(w);
            try w.writeAll(",\"tuning\":");
            try def_tuning.writeJson(w);
            try w.print(",\"config_mtime\":0.0,\"map_list\":{{\"exists\":false,\"entries\":[],\"raw\":\"\"}},\"bot_names\":[],\"bot_names_exists\":false,\"backups\":[],\"launch\":null,\"local_ips\":{f}}}", .{
                std.json.fmt(ips, .{}),
            });
            return;
        }

        const loaded = try config_store.loadConfig(arena, self.io, game_dir);
        const loaded_tuning = tuning_store.load(arena, self.io, game_dir);
        const loaded_names = try config_store.loadBotNames(arena, self.io, game_dir);
        const backups = try config_store.listBackups(arena, self.io, game_dir);
        const launch = try config_store.buildLaunchCommands(arena, self.io, self.env_paths.home, game_dir, &loaded.cfg, "", "", "");

        try w.print("{{\"game_dir\":{f},\"health\":", .{std.json.fmt(game_dir, .{})});
        try config_store.writeHealthJson(arena, self.io, game_dir, &self.health_cache, w);
        try w.writeAll(",\"config\":");
        try loaded.cfg.writeJson(w);
        try w.writeAll(",\"tuning\":");
        try loaded_tuning.writeJson(w);
        try w.print(",\"config_mtime\":{d:.6},\"map_list\":", .{loaded.mtime});
        try config_store.writeMapListJson(arena, self.io, game_dir, w);
        try w.print(",\"bot_names\":{f},\"bot_names_exists\":{s},\"backups\":{f},\"launch\":{f},\"local_ips\":{f}}}", .{
            std.json.fmt(loaded_names.names, .{}),
            if (loaded_names.exists) "true" else "false",
            std.json.fmt(backups, .{}),
            std.json.fmt(launch, .{}),
            std.json.fmt(ips, .{}),
        });
    }
};

fn percentDecode(arena: std.mem.Allocator, input: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '%' and i + 2 < input.len) {
            if (std.fmt.parseInt(u8, input[i + 1 .. i + 3], 16)) |byte| {
                try out.append(arena, byte);
                i += 3;
                continue;
            } else |_| {}
        }
        try out.append(arena, input[i]);
        i += 1;
    }
    return out.items;
}

fn sendJson(req: *std.http.Server.Request, status: std.http.Status, body: []const u8) void {
    req.respond(body, .{
        .status = status,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "application/json; charset=utf-8" },
            .{ .name = "cache-control", .value = "no-store" },
        },
    }) catch {};
}

fn sendError(arena: std.mem.Allocator, req: *std.http.Server.Request, status: std.http.Status, msg: []const u8) void {
    const body = std.fmt.allocPrint(arena, "{{\"error\":{f}}}", .{std.json.fmt(msg, .{})}) catch "{\"error\":\"internal error\"}";
    sendJson(req, status, body);
}

fn sendStatic(req: *std.http.Server.Request, content_type: []const u8, data: []const u8) void {
    req.respond(data, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = content_type },
            .{ .name = "cache-control", .value = "no-cache" },
        },
    }) catch {};
}

fn readJsonBody(arena: std.mem.Allocator, req: *std.http.Server.Request, err_out: *?[]const u8) !std.json.Value {
    if (req.head.content_length) |cl| {
        if (cl > MAX_BODY) {
            err_out.* = "请求体过大";
            return error.InvalidInput;
        }
    }
    var body_buf: [8192]u8 = undefined;
    const reader = req.readerExpectContinue(&body_buf) catch {
        err_out.* = "无法读取请求体";
        return error.InvalidInput;
    };
    const raw = reader.allocRemaining(arena, .limited(MAX_BODY)) catch {
        err_out.* = "请求体过大或读取失败";
        return error.InvalidInput;
    };
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    const slice = if (trimmed.len == 0) "{}" else trimmed;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, slice, .{}) catch {
        err_out.* = "非法 JSON 请求体";
        return error.InvalidInput;
    };
    if (parsed != .object) {
        err_out.* = "请求体必须是 JSON 对象";
        return error.InvalidInput;
    }
    return parsed;
}

fn getStr(obj: std.json.ObjectMap, key: []const u8) []const u8 {
    if (obj.get(key)) |v| if (v == .string) return v.string;
    return "";
}

fn getInt(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    if (obj.get(key)) |v| {
        return switch (v) {
            .integer => |n| n,
            .float => |f| blk: {
                if (!std.math.isFinite(f)) break :blk null;
                const r = @round(f);
                if (r < -9_007_199_254_740_991.0 or r > 9_007_199_254_740_991.0) break :blk null;
                break :blk @intFromFloat(r);
            },
            .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
            else => null,
        };
    }
    return null;
}

fn getBool(obj: std.json.ObjectMap, key: []const u8) bool {
    if (obj.get(key)) |v| {
        return switch (v) {
            .bool => |b| b,
            .integer => |n| n != 0,
            else => false,
        };
    }
    return false;
}

fn handleRequest(app: *AppState, req: *std.http.Server.Request) void {
    var arena_state = std.heap.ArenaAllocator.init(app.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var err_msg: ?[]const u8 = null;
    handleRequestInner(app, arena, req, &err_msg) catch |err| {
        if (err == error.InvalidInput) {
            sendError(arena, req, .bad_request, err_msg orelse "请求无效");
        } else if (err == error.InvalidUtf16) {
            sendError(arena, req, .bad_request, "配置文件 UTF-16 编码损坏，已中止操作以防覆盖");
        } else {
            sendError(arena, req, .internal_server_error, err_msg orelse "服务器内部错误");
        }
    };
}

const PostRoute = enum {
    game_dir,
    preview,
    save,
    tuning_save,
    tuning_reset,
    live_action,
    rollback,
    presets,
};

fn parsePostRoute(path: []const u8) ?PostRoute {
    if (std.mem.eql(u8, path, "/api/game-dir")) return .game_dir;
    if (std.mem.eql(u8, path, "/api/preview")) return .preview;
    if (std.mem.eql(u8, path, "/api/save")) return .save;
    if (std.mem.eql(u8, path, "/api/tuning/save")) return .tuning_save;
    if (std.mem.eql(u8, path, "/api/tuning/reset")) return .tuning_reset;
    if (std.mem.eql(u8, path, "/api/live/action")) return .live_action;
    if (std.mem.eql(u8, path, "/api/rollback")) return .rollback;
    if (std.mem.eql(u8, path, "/api/presets")) return .presets;
    return null;
}

fn handleRequestInner(app: *AppState, arena: std.mem.Allocator, req: *std.http.Server.Request, err_msg: *?[]const u8) !void {
    const target = req.head.target;
    const q_idx = std.mem.findScalar(u8, target, '?') orelse target.len;
    const path = target[0..q_idx];

    switch (req.head.method) {
        .GET => {
            if (std.mem.eql(u8, path, "/") or std.mem.eql(u8, path, "/index.html")) {
                sendStatic(req, "text/html; charset=utf-8", INDEX_HTML);
                return;
            } else if (std.mem.eql(u8, path, "/app.css") or std.mem.eql(u8, path, "/styles.css")) {
                sendStatic(req, "text/css; charset=utf-8", APP_CSS);
                return;
            } else if (std.mem.eql(u8, path, "/app.js")) {
                sendStatic(req, "application/javascript; charset=utf-8", APP_JS);
                return;
            } else if (std.mem.eql(u8, path, "/api/bootstrap")) {
                const gd = try app.getGameDirCopy(arena);
                const detected = config_store.detectSteamBf1Dirs(arena, app.io, app.env_paths.home) catch &.{};
                var aw: std.Io.Writer.Allocating = .init(arena);
                const w = &aw.writer;
                try w.writeAll("{\"schema\":");
                try w.writeAll(app.schema_json);
                try w.writeAll(",\"catalog\":");
                try w.writeAll(app.catalog_json);
                try w.print(",\"detected_dirs\":{f},\"user_presets\":", .{std.json.fmt(detected, .{})});
                try config_store.writeUserPresetsJson(arena, app.io, app.env_paths.presets_dir, w);
                try w.writeAll(",\"state\":");
                try app.writeStateJson(arena, gd, w);
                try w.writeByte('}');
                sendJson(req, .ok, aw.written());
                return;
            } else if (std.mem.eql(u8, path, "/api/state")) {
                const gd = try app.getGameDirCopy(arena);
                var aw: std.Io.Writer.Allocating = .init(arena);
                try app.writeStateJson(arena, gd, &aw.writer);
                sendJson(req, .ok, aw.written());
                return;
            } else if (std.mem.eql(u8, path, "/api/live")) {
                const gd = try app.getGameDirCopy(arena);
                const procs = live_sync.scanRunningProcesses(arena, app.io);
                const cfg_mtime: f64 = if (gd.len > 0) blk: {
                    const cp = try std.fs.path.join(arena, &.{ gd, "config.txt" });
                    break :blk config_store.fileMtimeSec(app.io, cp);
                } else 0.0;
                const weapons_live_mtime: f64 = if (gd.len > 0) blk: {
                    const wp = try std.fs.path.join(arena, &.{ gd, protocol.WEAPONS_LIVE_FILENAME });
                    break :blk config_store.fileMtimeSec(app.io, wp);
                } else 0.0;
                const panel = if (gd.len > 0) live_sync.readLivePanel(arena, app.io, gd) else live_sync.LivePanel{};
                const session_live = panel.online or live_sync.hasActiveHostProcess(procs);
                var aw: std.Io.Writer.Allocating = .init(arena);
                const w = &aw.writer;
                try w.print("{{\"session_live\":{s},\"processes\":{f},\"panel\":", .{
                    if (session_live) "true" else "false",
                    std.json.fmt(procs, .{}),
                });
                try panel.writeJson(w);
                try w.writeAll(",\"telemetry\":");
                if (gd.len > 0) {
                    try app.telemetry_cache.writeTelemetryJson(arena, app.io, gd, w);
                } else {
                    try w.writeAll("{\"has_log\":false}");
                }
                try w.print(",\"config_mtime\":{d:.6},\"weapons_live_mtime\":{d:.6}}}", .{ cfg_mtime, weapons_live_mtime });
                sendJson(req, .ok, aw.written());
                return;
            } else if (std.mem.eql(u8, path, "/api/weapons/live")) {
                const gd = try app.getGameDirCopy(arena);
                const procs = live_sync.scanRunningProcesses(arena, app.io);
                const panel = if (gd.len > 0) live_sync.readLivePanel(arena, app.io, gd) else live_sync.LivePanel{};
                const session_live = panel.online or live_sync.hasActiveHostProcess(procs);
                const body = live_sync.readLiveWeaponsJson(arena, app.io, gd, session_live);
                sendJson(req, .ok, body);
                return;
            } else if (std.mem.eql(u8, path, "/api/logs")) {
                const gd = try app.getGameDirCopy(arena);
                var aw: std.Io.Writer.Allocating = .init(arena);
                if (gd.len > 0) {
                    try live_sync.writeRawLogsJson(arena, app.io, gd, 200, &aw.writer);
                } else {
                    try aw.writer.writeAll("{\"logs\":{}}");
                }
                sendJson(req, .ok, aw.written());
                return;
            } else if (std.mem.eql(u8, path, "/api/names/default")) {
                const names = try schema.loadDefaultNames(arena);
                const body = try std.fmt.allocPrint(arena, "{{\"names\":{f}}}", .{std.json.fmt(names, .{})});
                sendJson(req, .ok, body);
                return;
            } else if (std.mem.eql(u8, path, "/api/presets")) {
                var aw: std.Io.Writer.Allocating = .init(arena);
                const w = &aw.writer;
                try w.writeAll("{\"builtin\":");
                try w.writeAll(schema.BUILTIN_PRESETS_JSON);
                try w.writeAll(",\"custom\":");
                try config_store.writeUserPresetsJson(arena, app.io, app.env_paths.presets_dir, w);
                try w.writeByte('}');
                sendJson(req, .ok, aw.written());
                return;
            } else {
                sendError(arena, req, .not_found, "Unknown endpoint");
                return;
            }
        },
        .POST => {
            // Resolve route BEFORE calling readJsonBody (readerExpectContinue invalidates req.head.target slices).
            const route = parsePostRoute(path) orelse {
                sendError(arena, req, .not_found, "Unknown endpoint");
                return;
            };
            const body = try readJsonBody(arena, req, err_msg);
            const obj = body.object;

            switch (route) {
                .game_dir => {
                    const new_gd = try app.setGameDir(arena, getStr(obj, "path"), err_msg);
                    var aw: std.Io.Writer.Allocating = .init(arena);
                    try app.writeStateJson(arena, new_gd, &aw.writer);
                    sendJson(req, .ok, aw.written());
                    return;
                },
                .preview => {
                    const gd = try app.getGameDirCopy(arena);
                    if (gd.len == 0) {
                        err_msg.* = "请先选择游戏目录";
                        return error.InvalidInput;
                    }
                    const cfg_val = obj.get("config") orelse std.json.Value{ .object = .empty };
                    const new_cfg = try schema.validateConfig(arena, cfg_val, err_msg);
                    const old_loaded = try config_store.loadConfig(arena, app.io, gd);
                    const diffs = try config_store.computeDiff(arena, &old_loaded.cfg, &new_cfg);
                    const preview = try config_store.renderConfigTxt(arena, app.io, gd, &new_cfg);
                    const launch = try config_store.buildLaunchCommands(arena, app.io, app.env_paths.home, gd, &new_cfg, getStr(obj, "server_ip"), getStr(obj, "data_path"), getStr(obj, "proton_path"));

                    var aw: std.Io.Writer.Allocating = .init(arena);
                    const w = &aw.writer;
                    try w.writeAll("{\"diffs\":");
                    try config_store.writeDiffsJson(diffs, w);
                    try w.print(",\"config_txt\":{f},\"launch\":{f}}}", .{ std.json.fmt(preview, .{}), std.json.fmt(launch, .{}) });
                    sendJson(req, .ok, aw.written());
                    return;
                },
                .save => {
                    const expected_gd = getStr(obj, "expected_game_dir");
                    const has_config = obj.get("config") != null;
                    const new_cfg: ?schema.Config = if (obj.get("config")) |cfg_val|
                        try schema.validateConfig(arena, cfg_val, err_msg)
                    else
                        null;
                    var cleaned_names: ?[]const []const u8 = null;
                    if (obj.get("bot_names")) |bn_val| {
                        if (bn_val == .array) {
                            cleaned_names = try config_store.validateBotNames(arena, bn_val.array.items, err_msg);
                        }
                    }
                    const clean_tuning: ?tuning_store.TuningConfig = if (obj.get("tuning")) |t_val|
                        try tuning_store.validateFromJson(arena, t_val, err_msg)
                    else
                        null;

                    if (!has_config and cleaned_names == null and clean_tuning == null) {
                        err_msg.* = "没有需要保存的内容";
                        return error.InvalidInput;
                    }

                    var written: std.ArrayList([]const u8) = .empty;
                    var backup_id: ?[]const u8 = null;
                    var diffs: []const config_store.DiffItem = &.{};
                    var gd: []const u8 = "";
                    {
                        app.mu.lockUncancelable(app.io);
                        defer app.mu.unlock(app.io);
                        gd = try arena.dupe(u8, app.game_dir);
                        if (gd.len == 0) {
                            err_msg.* = "请先选择游戏目录";
                            return error.InvalidInput;
                        }
                        if (expected_gd.len > 0 and !std.mem.eql(u8, expected_gd, gd)) {
                            err_msg.* = "游戏目录已在其他标签页切换，请先刷新后再保存以防写错目录";
                            return error.InvalidInput;
                        }

                        // Pre-validate and render ALL target files in memory BEFORE creating the backup or writing any file.
                        var rendered_cfg: ?[]const u8 = null;
                        var rendered_ml: ?[]const u8 = null;
                        var rendered_names: ?[]const u8 = null;
                        var rendered_tuning: ?[]const u8 = null;

                        if (new_cfg) |cfg| {
                            const old_loaded = try config_store.loadConfig(arena, app.io, gd);
                            diffs = try config_store.computeDiff(arena, &old_loaded.cfg, &cfg);
                            rendered_cfg = try config_store.renderConfigTxt(arena, app.io, gd, &cfg);
                            if (getBool(obj, "sync_map_list")) {
                                rendered_ml = try config_store.rewriteMapListMode(arena, app.io, gd, cfg.getMatch("Mode").?.str);
                            }
                        }
                        if (cleaned_names) |names| {
                            if (names.len == 0) {
                                rendered_names = "";
                            } else {
                                const joined = try std.mem.join(arena, "\n", names);
                                rendered_names = try std.fmt.allocPrint(arena, "{s}\n", .{joined});
                            }
                        }
                        if (clean_tuning) |t| {
                            rendered_tuning = try t.renderCfg(arena);
                        }

                        const reason: []const u8 = if (rendered_cfg == null and rendered_names == null and rendered_tuning != null) "tuning" else "save";
                        backup_id = try config_store.createBackup(arena, app.io, gd, reason);

                        if (rendered_cfg) |bytes| {
                            const cfg_path = try std.fs.path.join(arena, &.{ gd, "config.txt" });
                            try config_store.atomicWriteBytes(arena, app.io, cfg_path, bytes);
                            try written.append(arena, "config.txt");
                        }
                        if (rendered_ml) |bytes| {
                            const ml_path = try std.fs.path.join(arena, &.{ gd, "MapList.txt" });
                            try config_store.atomicWriteBytes(arena, app.io, ml_path, bytes);
                            try written.append(arena, "MapList.txt");
                        }
                        if (rendered_names) |bytes| {
                            const n_path = try std.fs.path.join(arena, &.{ gd, "bf1bot_names.txt" });
                            try config_store.atomicWriteBytes(arena, app.io, n_path, bytes);
                            try written.append(arena, "bf1bot_names.txt");
                        }
                        if (rendered_tuning) |bytes| {
                            const t_path = try std.fs.path.join(arena, &.{ gd, protocol.TUNING_FILENAME });
                            try config_store.atomicWriteBytes(arena, app.io, t_path, bytes);
                            try written.append(arena, protocol.TUNING_FILENAME);
                        }
                    }

                    var live_cnt: usize = 0;
                    var respawn_cnt: usize = 0;
                    var restart_cnt: usize = 0;
                    for (diffs) |d| {
                        if (std.mem.eql(u8, d.sync, "live")) live_cnt += 1 else if (std.mem.eql(u8, d.sync, "respawn")) respawn_cnt += 1 else restart_cnt += 1;
                    }

                    var aw: std.Io.Writer.Allocating = .init(arena);
                    const w = &aw.writer;
                    try w.print("{{\"ok\":true,\"backup_id\":{f},\"written_files\":{f},\"diffs\":", .{
                        std.json.fmt(backup_id, .{}),
                        std.json.fmt(written.items, .{}),
                    });
                    try config_store.writeDiffsJson(diffs, w);
                    try w.print(",\"summary\":{{\"live\":{d},\"respawn\":{d},\"restart\":{d}}}", .{
                        live_cnt, respawn_cnt, restart_cnt,
                    });
                    if (clean_tuning) |t| {
                        try w.writeAll(",\"tuning\":");
                        try t.writeJson(w);
                    }
                    try w.writeAll(",\"state\":");
                    try app.writeStateJson(arena, gd, w);
                    try w.writeByte('}');
                    sendJson(req, .ok, aw.written());
                    return;
                },
                .tuning_save => {
                    const expected_gd = getStr(obj, "expected_game_dir");
                    const raw_val = obj.get("tuning") orelse std.json.Value{ .object = .empty };
                    const clean = try tuning_store.validateFromJson(arena, raw_val, err_msg);
                    var backup_id: ?[]const u8 = null;
                    var gd: []const u8 = "";
                    {
                        app.mu.lockUncancelable(app.io);
                        defer app.mu.unlock(app.io);
                        gd = try arena.dupe(u8, app.game_dir);
                        if (gd.len == 0) {
                            err_msg.* = "请先选择游戏目录";
                            return error.InvalidInput;
                        }
                        if (expected_gd.len > 0 and !std.mem.eql(u8, expected_gd, gd)) {
                            err_msg.* = "游戏目录已在其他标签页切换，请先刷新后再保存以防写错目录";
                            return error.InvalidInput;
                        }
                        backup_id = try config_store.createBackup(arena, app.io, gd, "tuning");
                        try tuning_store.save(arena, app.io, gd, &clean);
                    }
                    var aw: std.Io.Writer.Allocating = .init(arena);
                    const w = &aw.writer;
                    try w.print("{{\"ok\":true,\"backup_id\":{f},\"tuning\":", .{std.json.fmt(backup_id, .{})});
                    try clean.writeJson(w);
                    try w.writeAll(",\"state\":");
                    try app.writeStateJson(arena, gd, w);
                    try w.writeByte('}');
                    sendJson(req, .ok, aw.written());
                    return;
                },
                .tuning_reset => {
                    const expected_gd = getStr(obj, "expected_game_dir");
                    const def_tuning = tuning_store.TuningConfig.defaults();
                    var backup_id: ?[]const u8 = null;
                    var gd: []const u8 = "";
                    {
                        app.mu.lockUncancelable(app.io);
                        defer app.mu.unlock(app.io);
                        gd = try arena.dupe(u8, app.game_dir);
                        if (gd.len == 0) {
                            err_msg.* = "请先选择游戏目录";
                            return error.InvalidInput;
                        }
                        if (expected_gd.len > 0 and !std.mem.eql(u8, expected_gd, gd)) {
                            err_msg.* = "游戏目录已在其他标签页切换，请先刷新后再操作以防写错目录";
                            return error.InvalidInput;
                        }
                        backup_id = try config_store.createBackup(arena, app.io, gd, "tuning_reset");
                        try tuning_store.save(arena, app.io, gd, &def_tuning);
                    }
                    var aw: std.Io.Writer.Allocating = .init(arena);
                    const w = &aw.writer;
                    try w.print("{{\"ok\":true,\"backup_id\":{f},\"tuning\":", .{std.json.fmt(backup_id, .{})});
                    try def_tuning.writeJson(w);
                    try w.writeAll(",\"state\":");
                    try app.writeStateJson(arena, gd, w);
                    try w.writeByte('}');
                    sendJson(req, .ok, aw.written());
                    return;
                },
                .live_action => {
                    const gd = try app.getGameDirCopy(arena);
                    if (gd.len == 0) {
                        err_msg.* = "未设置游戏目录";
                        return error.InvalidInput;
                    }
                    const slot = getInt(obj, "slot") orelse {
                        err_msg.* = "缺少 slot";
                        return error.InvalidInput;
                    };
                    const ticket = getInt(obj, "ticket") orelse {
                        err_msg.* = "缺少 ticket";
                        return error.InvalidInput;
                    };
                    const action = getInt(obj, "action") orelse {
                        err_msg.* = "缺少 action";
                        return error.InvalidInput;
                    };
                    try live_sync.sendPanelAction(arena, app.io, gd, slot, ticket, action, err_msg);
                    const res = try std.fmt.allocPrint(arena, "{{\"ok\":true,\"slot\":{d},\"action\":{d}}}", .{ slot, action });
                    sendJson(req, .ok, res);
                    return;
                },
                .rollback => {
                    const expected_gd = getStr(obj, "expected_game_dir");
                    var gd: []const u8 = "";
                    const restored = blk: {
                        app.mu.lockUncancelable(app.io);
                        defer app.mu.unlock(app.io);
                        gd = try arena.dupe(u8, app.game_dir);
                        if (gd.len == 0) {
                            err_msg.* = "未设置游戏目录";
                            return error.InvalidInput;
                        }
                        if (expected_gd.len > 0 and !std.mem.eql(u8, expected_gd, gd)) {
                            err_msg.* = "游戏目录已在其他标签页切换，请先刷新后再回滚";
                            return error.InvalidInput;
                        }
                        break :blk try config_store.restoreBackup(arena, app.io, gd, getStr(obj, "backup_id"), err_msg);
                    };
                    var aw: std.Io.Writer.Allocating = .init(arena);
                    const w = &aw.writer;
                    try w.print("{{\"ok\":true,\"restored\":{f},\"state\":", .{std.json.fmt(restored, .{})});
                    try app.writeStateJson(arena, gd, w);
                    try w.writeByte('}');
                    sendJson(req, .ok, aw.written());
                    return;
                },
                .presets => {
                    const cfg_val = obj.get("config") orelse std.json.Value{ .object = .empty };
                    const saved = blk: {
                        app.mu.lockUncancelable(app.io);
                        defer app.mu.unlock(app.io);
                        break :blk try config_store.saveUserPreset(arena, app.io, app.env_paths.presets_dir, getStr(obj, "name"), getStr(obj, "description"), cfg_val, err_msg);
                    };
                    var aw: std.Io.Writer.Allocating = .init(arena);
                    const w = &aw.writer;
                    try w.print("{{\"ok\":true,\"preset\":{f},\"custom\":", .{std.json.fmt(saved, .{})});
                    try config_store.writeUserPresetsJson(arena, app.io, app.env_paths.presets_dir, w);
                    try w.writeByte('}');
                    sendJson(req, .ok, aw.written());
                    return;
                },
            }
        },
        .DELETE => {
            if (std.mem.startsWith(u8, path, "/api/presets/")) {
                const raw_id = path["/api/presets/".len..];
                const preset_id = try percentDecode(arena, raw_id);
                {
                    app.mu.lockUncancelable(app.io);
                    defer app.mu.unlock(app.io);
                    try config_store.deleteUserPreset(arena, app.io, app.env_paths.presets_dir, preset_id, err_msg);
                }
                var aw: std.Io.Writer.Allocating = .init(arena);
                const w = &aw.writer;
                try w.writeAll("{\"ok\":true,\"custom\":");
                try config_store.writeUserPresetsJson(arena, app.io, app.env_paths.presets_dir, w);
                try w.writeByte('}');
                sendJson(req, .ok, aw.written());
                return;
            }
            sendError(arena, req, .not_found, "Unknown endpoint");
            return;
        },
        else => {
            sendError(arena, req, .method_not_allowed, "Method not allowed");
            return;
        },
    }
}

fn applySocketTimeouts(fd: std.posix.socket_t) void {
    const tv: std.posix.timeval = .{ .sec = SOCKET_TIMEOUT_SEC, .usec = 0 };
    std.posix.setsockopt(fd, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&tv)) catch {};
    std.posix.setsockopt(fd, std.posix.SOL.SOCKET, std.posix.SO.SNDTIMEO, std.mem.asBytes(&tv)) catch {};
}

fn serveConnection(app: *AppState, stream: std.Io.net.Stream) void {
    defer _ = app.active_conns.fetchSub(1, .acq_rel);
    defer stream.close(app.io);
    applySocketTimeouts(stream.socket.handle);

    var read_buf: [16384]u8 = undefined;
    var write_buf: [16384]u8 = undefined;
    var s_reader = stream.reader(app.io, &read_buf);
    var s_writer = stream.writer(app.io, &write_buf);
    var http_srv = std.http.Server.init(&s_reader.interface, &s_writer.interface);

    while (true) {
        var req = http_srv.receiveHead() catch break;
        handleRequest(app, &req);
        if (!req.head.keep_alive) break;
    }
}

fn reapChild(io: std.Io, child_in: std.process.Child) void {
    var child = child_in;
    _ = child.wait(io) catch {};
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();

    var port: u16 = DEFAULT_PORT;
    var cli_game_dir: ?[]const u8 = null;
    var no_browser = false;

    var args_it = try init.minimal.args.iterateAllocator(arena);
    _ = args_it.next(); // argv[0]
    while (args_it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--no-browser")) {
            no_browser = true;
        } else if (std.mem.eql(u8, arg, "--port")) {
            const val = args_it.next() orelse return error.InvalidArguments;
            port = try std.fmt.parseInt(u16, val, 10);
        } else if (std.mem.startsWith(u8, arg, "--port=")) {
            port = try std.fmt.parseInt(u16, arg["--port=".len..], 10);
        } else if (std.mem.eql(u8, arg, "--game-dir")) {
            cli_game_dir = args_it.next() orelse return error.InvalidArguments;
        } else if (std.mem.startsWith(u8, arg, "--game-dir=")) {
            cli_game_dir = arg["--game-dir=".len..];
        } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            std.debug.print("BF1BOT Linux/Proton 极简管理面板 (Zig)\n用法: bf1-panel [--port 18765] [--game-dir <路径>] [--no-browser]\n", .{});
            return;
        }
    }

    const env_paths = try config_store.EnvPaths.init(gpa, init.environ_map);
    const catalog_json = try schema.buildCatalogJson(gpa);

    var schema_aw: std.Io.Writer.Allocating = .init(gpa);
    try schema.writeSchemaJson(&schema_aw.writer);
    const schema_json = try schema_aw.toOwnedSlice();

    var initial_gd: []u8 = try gpa.dupe(u8, "");
    if (cli_game_dir) |gd_raw| {
        if (try config_store.resolveExistingAbsDir(arena, io, gd_raw, env_paths.home)) |resolved| {
            gpa.free(initial_gd);
            initial_gd = try gpa.dupe(u8, resolved);
            config_store.saveGameDir(arena, io, env_paths.state_file, resolved) catch {};
        } else {
            std.debug.print("警告: --game-dir 指定的目录不存在或无效: {s}\n", .{gd_raw});
        }
    } else if (config_store.loadSavedGameDir(gpa, io, env_paths.state_file)) |saved| {
        if (config_store.isDir(io, saved)) {
            gpa.free(initial_gd);
            initial_gd = saved;
        } else {
            gpa.free(saved);
            const detected = config_store.detectSteamBf1Dirs(arena, io, env_paths.home) catch &.{};
            if (detected.len > 0) {
                gpa.free(initial_gd);
                initial_gd = try gpa.dupe(u8, detected[0]);
            }
        }
    } else {
        const detected = config_store.detectSteamBf1Dirs(arena, io, env_paths.home) catch &.{};
        if (detected.len > 0) {
            gpa.free(initial_gd);
            initial_gd = try gpa.dupe(u8, detected[0]);
        }
    }

    var app: AppState = .{
        .gpa = gpa,
        .io = io,
        .env_paths = env_paths,
        .catalog_json = catalog_json,
        .schema_json = schema_json,
        .game_dir = initial_gd,
        .health_cache = config_store.HealthCache.init(gpa),
        .telemetry_cache = live_sync.TelemetryCache.init(gpa),
        .ip_cache = live_sync.Ipv4Cache.init(gpa),
    };

    const addr = std.Io.net.IpAddress.parseIp4("127.0.0.1", port) catch unreachable;
    var listener = try addr.listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);

    const url = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{port});
    std.debug.print("BF1BOT Linux 管理面板 (Zig) 已启动: {s}\n", .{url});
    if (app.game_dir.len > 0) {
        std.debug.print("当前游戏目录: {s}\n", .{app.game_dir});
    }

    if (!no_browser) {
        if (std.process.spawn(io, .{ .argv = &.{ "xdg-open", url } })) |child| {
            if (std.Thread.spawn(.{}, reapChild, .{ io, child })) |reaper| {
                reaper.detach();
            } else |_| {}
        } else |_| {}
    }

    while (true) {
        const stream = listener.accept(io) catch continue;
        const prev = app.active_conns.fetchAdd(1, .acq_rel);
        if (prev >= MAX_CONNS) {
            _ = app.active_conns.fetchSub(1, .acq_rel);
            stream.close(io);
            continue;
        }
        const th = std.Thread.spawn(.{}, serveConnection, .{ &app, stream }) catch {
            _ = app.active_conns.fetchSub(1, .acq_rel);
            stream.close(io);
            continue;
        };
        th.detach();
    }
}
