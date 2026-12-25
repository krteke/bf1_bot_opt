//! Live synchronization with Proton game/server via:
//! 1. Direct mmap() of `<game_dir>/bf1bot_panel.shm` using shared `shm.T5Panel` seqlock ABI
//! 2. Linux `/proc` scanner for running `bf1_no_drm.exe` roles
//! 3. Incremental telemetry parser (`TelemetryCache`) & tail-seeking log reader for `bf1bot_test5.log` / `bf1_proxy*.log`
//! 4. TTL-cached local global IPv4 discovery (`Ipv4Cache`)

const std = @import("std");
const shm = @import("shm");
const protocol = @import("protocol");

pub const ProcInfo = struct {
    pid: i64,
    role: []const u8,
    cmd: []const u8,
};

pub const ClassifiedCmd = struct {
    role: []const u8,
    cmd: []const u8,
};

fn isSwitchToken(tok: []const u8, exact: []const u8, prefix: ?[]const u8) bool {
    if (std.ascii.eqlIgnoreCase(tok, exact)) return true;
    if (prefix) |p| return std.ascii.startsWithIgnoreCase(tok, p);
    return false;
}

/// Classifies a NUL-delimited `/proc/<pid>/cmdline` buffer using full argv tokens
/// (aligned with `proxy/src/main.zig:detectAlphaPhase`) before truncating display text.
pub fn classifyProcessCmdline(arena: std.mem.Allocator, raw: []const u8) ?ClassifiedCmd {
    if (raw.len == 0) return null;
    const first_end = std.mem.findScalar(u8, raw, 0) orelse raw.len;
    const exe_tok = raw[0..first_end];
    if (std.ascii.findIgnoreCase(exe_tok, "bf1_no_drm.exe") == null) return null;

    var has_server = false;
    var has_client = false;
    var has_backend = false;

    var joined: std.ArrayList(u8) = .empty;
    var tok_it = std.mem.splitScalar(u8, raw, 0);
    var tok_idx: usize = 0;
    while (tok_it.next()) |part| {
        if (part.len == 0) continue;
        if (tok_idx > 0) {
            if (isSwitchToken(part, "-server", null)) has_server = true;
            if (isSwitchToken(part, "-Client.ServerIp", "-Client.ServerIp=")) has_client = true;
            if (isSwitchToken(part, "-Online.Backend", "-Online.Backend=") or
                isSwitchToken(part, "-Server.OutgoingFrequency", "-Server.OutgoingFrequency="))
            {
                has_backend = true;
            }
        }
        tok_idx += 1;

        if (joined.items.len < 320) {
            if (joined.items.len > 0) joined.append(arena, ' ') catch {};
            const remain = 320 - joined.items.len;
            joined.appendSlice(arena, part[0..@min(part.len, remain)]) catch {};
        }
    }

    const role: []const u8 = if (has_server)
        "server"
    else if (has_client)
        "client"
    else if (has_backend)
        "solo"
    else
        "bootstrap";

    return .{ .role = role, .cmd = joined.items };
}

pub fn scanRunningProcesses(arena: std.mem.Allocator, io: std.Io) []const ProcInfo {
    var list: std.ArrayList(ProcInfo) = .empty;
    var proc_dir = std.Io.Dir.openDirAbsolute(io, "/proc", .{ .iterate = true }) catch return &.{};
    defer proc_dir.close(io);

    var it = proc_dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        const pid = std.fmt.parseInt(i64, entry.name, 10) catch continue;
        var path_buf: [64]u8 = undefined;
        const cmd_path = std.fmt.bufPrint(&path_buf, "/proc/{s}/cmdline", .{entry.name}) catch continue;
        var raw_buf: [4096]u8 = undefined;
        const raw = std.Io.Dir.cwd().readFile(io, cmd_path, &raw_buf) catch continue;
        const info = classifyProcessCmdline(arena, raw) orelse continue;
        list.append(arena, .{ .pid = pid, .role = info.role, .cmd = info.cmd }) catch break;
    }
    return list.items;
}

pub const LivePlayer = struct {
    slot: u32,
    ticket: u32,
    team: u32,
    deployed: bool,
    mounted: bool,
    behemoth: bool,
    controls: bool,
};

pub const LiveFlags = struct {
    seats: bool = false,
    teams: bool = false,
    fixed_yield: bool = false,
    behemoth: bool = false,
    live_teams: bool = false,
    behemoth_summon: bool = false,
};

pub const LiveTuning = struct {
    version: i32 = 0,
    enabled: bool = false,
    has_weapons: bool = false,
    has_fields: bool = false,
    has_shadows: bool = false,
    has_phase3: bool = false,
    has_survival: bool = false,
    applied: u32 = 0,
    snapshots: u32 = 0,
    weapons: u32 = 0,
};

pub const LivePanel = struct {
    online: bool = false,
    reason: ?[]const u8 = null,
    tick: u32 = 0,
    server_pid: u32 = 0,
    age_ms: i64 = 0,
    player_elites: bool = false,
    flags: LiveFlags = .{},
    players: []const LivePlayer = &.{},
    tuning: LiveTuning = .{},

    pub fn writeJson(self: *const LivePanel, w: anytype) !void {
        if (!self.online) {
            const OfflinePayload = struct {
                online: bool = false,
                reason: ?[]const u8 = null,
                age_ms: ?i64 = null,
                players: []const LivePlayer = &.{},
                flags: struct {} = .{},
            };
            try w.print("{f}", .{std.json.fmt(OfflinePayload{
                .reason = self.reason,
                .age_ms = if (self.age_ms != 0) self.age_ms else null,
            }, .{ .emit_null_optional_fields = false })});
            return;
        }
        const OnlinePayload = struct {
            online: bool = true,
            tick: u32,
            server_pid: u32,
            age_ms: i64,
            player_elites: bool,
            flags: LiveFlags,
            players: []const LivePlayer,
            tuning: LiveTuning,
        };
        try w.print("{f}", .{std.json.fmt(OnlinePayload{
            .tick = self.tick,
            .server_pid = self.server_pid,
            .age_ms = self.age_ms,
            .player_elites = self.player_elites,
            .flags = self.flags,
            .players = self.players,
            .tuning = self.tuning,
        }, .{})});
    }
};

fn nowUnixMs(io: std.Io) i64 {
    return std.Io.Clock.real.now(io).toMilliseconds();
}

const ShmMapError = error{
    OutOfMemory,
    NoShm,
    StatFailed,
    ShortShm,
    MmapFailed,
};

const MappedShm = struct {
    mem: []align(std.heap.page_size_min) u8,

    fn deinit(self: MappedShm) void {
        std.posix.munmap(self.mem);
    }

    fn asPanelConst(self: MappedShm) *const shm.T5Panel {
        return @ptrCast(@alignCast(self.mem.ptr));
    }

    fn asPanelMut(self: MappedShm) *shm.T5Panel {
        return @ptrCast(@alignCast(self.mem.ptr));
    }
};

fn openAndMapShm(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, writable: bool) ShmMapError!MappedShm {
    const shm_path = std.fs.path.join(arena, &.{ game_dir, shm.SHM_FILENAME }) catch return error.OutOfMemory;
    const file = std.Io.Dir.openFileAbsolute(io, shm_path, .{
        .mode = if (writable) .read_write else .read_only,
    }) catch return error.NoShm;
    defer file.close(io);

    const st = file.stat(io) catch return error.StatFailed;
    if (st.size < shm.SHM_SIZE) return error.ShortShm;

    const mapped = std.posix.mmap(
        null,
        shm.SHM_SIZE,
        if (writable) .{ .READ = true, .WRITE = true } else .{ .READ = true },
        .{ .TYPE = .SHARED },
        file.handle,
        0,
    ) catch return error.MmapFailed;
    return .{ .mem = mapped };
}

pub fn readLivePanel(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8) LivePanel {
    const mapped = openAndMapShm(arena, io, game_dir, false) catch |err| {
        return .{ .reason = switch (err) {
            error.OutOfMemory => "oom",
            error.NoShm => "no_shm",
            error.StatFailed => "stat_failed",
            error.ShortShm => "short_shm",
            error.MmapFailed => "mmap_failed",
        } };
    };
    defer mapped.deinit();

    const panel = mapped.asPanelConst();

    for (0..10) |_| {
        if (panel.tryReadSnapshot()) |snap| {
            const now_ms = nowUnixMs(io);
            const age_ms: i64 = if (snap.unix_ms != 0) now_ms - snap.unix_ms else 999999;
            if (age_ms < -protocol.SHM_LOCAL_CLIENT_TTL_MS or age_ms > protocol.SHM_ONLINE_TTL_MS) {
                return .{ .online = false, .reason = "stale", .age_ms = age_ms };
            }
            var players: std.ArrayList(LivePlayer) = .empty;
            for (snap.slots, 0..) |slot_val, idx| {
                if (slot_val.ticket == 0) continue;
                const team = slot_val.state & shm.SlotState.TEAM_MASK;
                if (team != 1 and team != 2) continue;
                players.append(arena, .{
                    .slot = @intCast(idx),
                    .ticket = slot_val.ticket,
                    .team = team,
                    .deployed = (slot_val.state & shm.SlotState.DEPLOYED) != 0,
                    .mounted = (slot_val.state & shm.SlotState.MOUNTED) != 0,
                    .behemoth = (slot_val.state & shm.SlotState.BEHEMOTH) != 0,
                    .controls = (slot_val.state & shm.SlotState.CONTROLS) != 0,
                }) catch break;
            }
            return .{
                .online = true,
                .tick = snap.tick,
                .server_pid = snap.server_pid,
                .age_ms = @max(@as(i64, 0), age_ms),
                .player_elites = snap.player_elites != 0,
                .flags = .{
                    .seats = (snap.flags & shm.Flag.SEATS) != 0,
                    .teams = (snap.flags & shm.Flag.TEAMS) != 0,
                    .fixed_yield = (snap.flags & shm.Flag.FIXED_YIELD) != 0,
                    .behemoth = (snap.flags & shm.Flag.BEHEMOTH) != 0,
                    .live_teams = (snap.flags & shm.Flag.LIVE_TEAMS) != 0,
                    .behemoth_summon = (snap.flags & shm.Flag.BEHEMOTH_SUMMON) != 0,
                },
                .players = players.items,
                .tuning = .{
                    .version = snap.tuning.version,
                    .enabled = (snap.tuning.flags & protocol.TuningFlag.ENABLED) != 0,
                    .has_weapons = (snap.tuning.flags & protocol.TuningFlag.HAS_WEAPONS) != 0,
                    .has_fields = (snap.tuning.flags & protocol.TuningFlag.HAS_FIELDS) != 0,
                    .has_shadows = (snap.tuning.flags & protocol.TuningFlag.HAS_SHADOWS) != 0,
                    .has_phase3 = (snap.tuning.flags & protocol.TuningFlag.HAS_PHASE3) != 0,
                    .has_survival = (snap.tuning.flags & protocol.TuningFlag.HAS_SURVIVAL) != 0,
                    .applied = snap.tuning.applied,
                    .snapshots = snap.tuning.snapshots,
                    .weapons = snap.tuning.weapons,
                },
            };
        }
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
    return .{ .online = false, .reason = "busy" };
}

pub fn sendPanelAction(
    arena: std.mem.Allocator,
    io: std.Io,
    game_dir: []const u8,
    slot: i64,
    ticket: i64,
    action: i64,
    err_out: *?[]const u8,
) !void {
    if (slot < 0 or slot >= shm.MAX_SLOTS) {
        err_out.* = "非法玩家槽位";
        return error.InvalidInput;
    }
    if (ticket < 1 or ticket > 0xFFFFF) {
        err_out.* = "非法会话票据";
        return error.InvalidInput;
    }
    if (action < 1 or action > shm.Action.BEHEMOTH_SUMMON_ENEMY) {
        err_out.* = "非法操作指令";
        return error.InvalidInput;
    }

    const mapped = openAndMapShm(arena, io, game_dir, true) catch |err| {
        err_out.* = switch (err) {
            error.NoShm => "独立服控制共享内存不存在（独立服未运行）",
            error.ShortShm => "独立服共享内存尚未初始化完成，请稍后重试",
            else => "无法映射共享内存",
        };
        return error.InvalidInput;
    };
    defer mapped.deinit();

    const panel = mapped.asPanelMut();
    const slot_u: usize = @intCast(slot);

    var snap_opt: ?shm.SlotSnapshot = null;
    for (0..10) |_| {
        if (panel.tryReadSlot(slot_u)) |s| {
            snap_opt = s;
            break;
        }
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
    const snap = snap_opt orelse {
        err_out.* = "独立服正在刷新状态，请重试";
        return error.InvalidInput;
    };

    const now_ms = nowUnixMs(io);
    const age = now_ms - snap.unix_ms;
    if (snap.signature != shm.SHM_SIGNATURE or snap.unix_ms == 0 or
        age < -protocol.SHM_PANEL_SEND_TTL_MS or age > protocol.SHM_PANEL_SEND_TTL_MS)
    {
        err_out.* = "独立服未响应或已退出";
        return error.InvalidInput;
    }

    if (snap.slot.ticket != @as(u32, @intCast(ticket))) {
        err_out.* = "玩家状态已变化，请刷新后再试";
        return error.InvalidInput;
    }
    const msg = shm.encodeCommand(snap.tick, @intCast(ticket), @intCast(slot), @intCast(action));
    if (@cmpxchgStrong(u64, &panel.request, 0, msg, .acq_rel, .monotonic) != null) {
        err_out.* = "上一条指令正在处理中，请稍候";
        return error.InvalidInput;
    }
}

// ---- Incremental Runtime Telemetry Cache ----

const OwnedKvMap = struct {
    map: std.array_hash_map.String([]u8) = .empty,

    fn clear(self: *OwnedKvMap, gpa: std.mem.Allocator) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            gpa.free(e.key_ptr.*);
            gpa.free(e.value_ptr.*);
        }
        self.map.clearRetainingCapacity();
    }

    fn replaceFromText(self: *OwnedKvMap, gpa: std.mem.Allocator, text: []const u8) !void {
        self.clear(gpa);
        var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
        while (it.next()) |tok| {
            const eq = std.mem.findScalar(u8, tok, '=') orelse continue;
            if (eq == 0 or eq + 1 >= tok.len) continue;
            const k = tok[0..eq];
            var ok_key = true;
            for (k) |c| {
                if (!std.ascii.isAlphanumeric(c) and c != '_') {
                    ok_key = false;
                    break;
                }
            }
            if (!ok_key) continue;
            const v = tok[eq + 1 ..];
            if (self.map.getEntry(k)) |entry| {
                const new_v = try gpa.dupe(u8, v);
                gpa.free(entry.value_ptr.*);
                entry.value_ptr.* = new_v;
            } else {
                const kd = try gpa.dupe(u8, k);
                errdefer gpa.free(kd);
                const vd = try gpa.dupe(u8, v);
                errdefer gpa.free(vd);
                try self.map.put(gpa, kd, vd);
            }
        }
    }

    fn writeJson(self: *const OwnedKvMap, w: anytype) !void {
        try w.writeByte('{');
        var it = self.map.iterator();
        var first = true;
        while (it.next()) |e| {
            if (!first) try w.writeByte(',');
            first = false;
            try w.print("{f}:{f}", .{ std.json.fmt(e.key_ptr.*, .{}), std.json.fmt(e.value_ptr.*, .{}) });
        }
        try w.writeByte('}');
    }
};

fn parseKvLookup(text: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (it.next()) |tok| {
        const eq = std.mem.findScalar(u8, tok, '=') orelse continue;
        if (eq == 0 or eq + 1 >= tok.len) continue;
        if (std.mem.eql(u8, tok[0..eq], key)) return tok[eq + 1 ..];
    }
    return null;
}

fn setOptStr(gpa: std.mem.Allocator, slot: *?[]u8, val: []const u8) !void {
    const duped = try gpa.dupe(u8, val);
    if (slot.*) |old| gpa.free(old);
    slot.* = duped;
}

fn clearOptStr(gpa: std.mem.Allocator, slot: *?[]u8) void {
    if (slot.*) |old| gpa.free(old);
    slot.* = null;
}

fn clearStringList(gpa: std.mem.Allocator, list: *std.ArrayList([]u8)) void {
    for (list.items) |s| gpa.free(s);
    list.clearRetainingCapacity();
}

fn pushCappedString(gpa: std.mem.Allocator, list: *std.ArrayList([]u8), max_items: usize, s: []const u8) !void {
    const duped = try gpa.dupe(u8, s);
    errdefer gpa.free(duped);
    if (list.items.len >= max_items) {
        gpa.free(list.items[0]);
        std.mem.copyForwards([]u8, list.items[0 .. list.items.len - 1], list.items[1..]);
        list.items[list.items.len - 1] = duped;
    } else {
        try list.append(gpa, duped);
    }
}

pub const TelemetryCache = struct {
    gpa: std.mem.Allocator,
    mu: std.Io.Mutex = .init,
    game_dir: []u8 = &.{},

    // bf1bot_test5.log incremental state
    test5_inode: std.Io.File.INode = 0,
    test5_offset: u64 = 0,
    test5_carry: std.ArrayList(u8) = .empty,
    has_log: bool = false,
    version: ?[]u8 = null,
    mode: ?[]u8 = null,
    hooks: OwnedKvMap = .{},
    rules: OwnedKvMap = .{},
    combat: OwnedKvMap = .{},
    sight: OwnedKvMap = .{},
    cavalry: OwnedKvMap = .{},
    loadout: OwnedKvMap = .{},
    perf: OwnedKvMap = .{},
    tuning: OwnedKvMap = .{},
    elite_active: ?[]u8 = null,
    elite_total: ?[]u8 = null,
    elite_player_ready: ?[]u8 = null,
    elite_recent: std.ArrayList([]u8) = .empty,
    team_switches: std.ArrayList([]u8) = .empty,

    // bf1_proxy.log / bf1_proxy_server.log incremental state
    proxy_inodes: [2]std.Io.File.INode = .{ 0, 0 },
    proxy_offsets: [2]u64 = .{ 0, 0 },
    proxy_carries: [2]std.ArrayList(u8) = .{ .empty, .empty },
    lx_has_log: bool = false,
    lx_xca_calls: u64 = 0,
    lx_wvt: u64 = 0,
    lx_dp: u64 = 0,
    lx_eat: std.ArrayList([]u8) = .empty,

    pub fn init(gpa: std.mem.Allocator) TelemetryCache {
        return .{ .gpa = gpa };
    }

    fn resetTest5Session(self: *TelemetryCache) void {
        clearOptStr(self.gpa, &self.version);
        clearOptStr(self.gpa, &self.mode);
        self.hooks.clear(self.gpa);
        self.rules.clear(self.gpa);
        self.combat.clear(self.gpa);
        self.sight.clear(self.gpa);
        self.cavalry.clear(self.gpa);
        self.loadout.clear(self.gpa);
        self.perf.clear(self.gpa);
        self.tuning.clear(self.gpa);
        clearOptStr(self.gpa, &self.elite_active);
        clearOptStr(self.gpa, &self.elite_total);
        clearOptStr(self.gpa, &self.elite_player_ready);
        clearStringList(self.gpa, &self.elite_recent);
        clearStringList(self.gpa, &self.team_switches);
    }

    fn resetTest5All(self: *TelemetryCache) void {
        self.test5_inode = 0;
        self.test5_offset = 0;
        self.test5_carry.clearRetainingCapacity();
        self.has_log = false;
        self.resetTest5Session();
    }

    fn resetProxyAll(self: *TelemetryCache) void {
        self.proxy_inodes = .{ 0, 0 };
        self.proxy_offsets = .{ 0, 0 };
        self.proxy_carries[0].clearRetainingCapacity();
        self.proxy_carries[1].clearRetainingCapacity();
        self.lx_has_log = false;
        self.lx_xca_calls = 0;
        self.lx_wvt = 0;
        self.lx_dp = 0;
        clearStringList(self.gpa, &self.lx_eat);
    }

    fn processTest5Line(self: *TelemetryCache, ln: []const u8) !void {
        if (std.mem.find(u8, ln, "test5 AI start ")) |idx| {
            self.resetTest5Session();
            try setOptStr(self.gpa, &self.version, std.mem.trim(u8, ln[idx + "test5 AI start ".len ..], " \t"));
            return;
        }
        // Only reset host telemetry when a real gameplay host (`server` or `solo` non-bootstrap) starts.
        // Never let LAN client or bootstrap `verified` lines wipe active dedicated-server telemetry.
        const is_host_start =
            (std.mem.find(u8, ln, "Alpha server ") != null and std.mem.find(u8, ln, "stage=server") != null) or
            (std.mem.find(u8, ln, "Alpha solo ") != null and std.mem.find(u8, ln, "stage=client") != null);
        if (is_host_start) {
            self.resetTest5Session();
            return;
        }
        if (std.mem.find(u8, ln, "alpha5 host ")) |idx| {
            try self.hooks.replaceFromText(self.gpa, ln[idx + "alpha5 host ".len ..]);
        } else if (std.mem.find(u8, ln, "alpha5 rules ")) |idx| {
            try self.rules.replaceFromText(self.gpa, ln[idx + "alpha5 rules ".len ..]);
        } else if (std.mem.find(u8, ln, "test5 elite mode=") != null) {
            if (parseKvLookup(ln, "mode")) |m| try setOptStr(self.gpa, &self.mode, m);
        } else if (std.mem.find(u8, ln, "test5 elite count ") != null) {
            if (parseKvLookup(ln, "active")) |a| try setOptStr(self.gpa, &self.elite_active, a);
            if (parseKvLookup(ln, "total")) |t| try setOptStr(self.gpa, &self.elite_total, t);
        } else if (std.mem.find(u8, ln, "alpha5 player_elite ") != null) {
            if (parseKvLookup(ln, "ready")) |r| try setOptStr(self.gpa, &self.elite_player_ready, r);
        } else if (std.mem.find(u8, ln, "test5 elite ") != null and std.mem.find(u8, ln, "stage=spawned") != null) {
            const tail = if (ln.len > 120) ln[ln.len - 120 ..] else ln;
            try pushCappedString(self.gpa, &self.elite_recent, 8, tail);
        } else if (std.mem.find(u8, ln, "test5 loadout v3:")) |idx| {
            try self.loadout.replaceFromText(self.gpa, ln[idx + "test5 loadout v3:".len ..]);
        } else if (std.mem.find(u8, ln, "solo applied ")) |idx| {
            try self.combat.replaceFromText(self.gpa, ln[idx + "solo applied ".len ..]);
        } else if (std.mem.find(u8, ln, "alpha5 sight ")) |idx| {
            try self.sight.replaceFromText(self.gpa, ln[idx + "alpha5 sight ".len ..]);
        } else if (std.mem.find(u8, ln, "solo rider ")) |idx| {
            try self.cavalry.replaceFromText(self.gpa, ln[idx + "solo rider ".len ..]);
        } else if (std.mem.find(u8, ln, "test5 team ") != null) {
            const tail = if (ln.len > 140) ln[ln.len - 140 ..] else ln;
            try pushCappedString(self.gpa, &self.team_switches, 6, tail);
        } else if (std.mem.find(u8, ln, "test5 perf roster ")) |idx| {
            try self.perf.replaceFromText(self.gpa, ln[idx + "test5 perf roster ".len ..]);
        } else if (std.mem.find(u8, ln, "test5 tuning ")) |idx| {
            const rest = ln[idx + "test5 tuning ".len ..];
            // In dual-launch mode, ignore LAN client tuning sync lines if we already track a server session.
            const is_client_line = std.mem.find(u8, rest, "side=client") != null;
            const has_server_side = if (self.tuning.map.get("side")) |sv| std.mem.eql(u8, sv, "server") else false;
            if (!(is_client_line and has_server_side)) {
                try self.tuning.replaceFromText(self.gpa, rest);
            }
        }
    }

    fn processProxyLine(self: *TelemetryCache, ln: []const u8) !void {
        if (std.mem.find(u8, ln, "[XCA]") != null) {
            self.lx_xca_calls += 1;
        } else if (std.mem.find(u8, ln, "[EAT] extended ")) |idx| {
            const mod_name = std.mem.trim(u8, ln[idx + "[EAT] extended ".len ..], " \t");
            for (self.lx_eat.items) |ex| if (std.mem.eql(u8, ex, mod_name)) return;
            const duped = try self.gpa.dupe(u8, mod_name);
            errdefer self.gpa.free(duped);
            try self.lx_eat.append(self.gpa, duped);
        } else if (std.mem.find(u8, ln, "[WVT] redirected") != null) {
            self.lx_wvt += 1;
        } else if (std.mem.find(u8, ln, " inject cmd=") != null) {
            self.lx_dp += 1;
        }
    }

    fn consumeChunk(
        self: *TelemetryCache,
        arena: std.mem.Allocator,
        carry: *std.ArrayList(u8),
        chunk: []const u8,
        skip_first_partial: bool,
        comptime is_proxy: bool,
    ) !void {
        var combined: []const u8 = chunk;
        if (carry.items.len > 0) {
            const buf = try arena.alloc(u8, carry.items.len + chunk.len);
            @memcpy(buf[0..carry.items.len], carry.items);
            @memcpy(buf[carry.items.len..], chunk);
            carry.clearRetainingCapacity();
            combined = buf;
        }
        var data = combined;
        if (skip_first_partial) {
            if (std.mem.findScalar(u8, data, '\n')) |nl| {
                data = data[nl + 1 ..];
            } else {
                return;
            }
        }
        var pos: usize = 0;
        while (std.mem.findScalarPos(u8, data, pos, '\n')) |nl| {
            const ln = std.mem.trimEnd(u8, data[pos..nl], "\r");
            if (is_proxy) try self.processProxyLine(ln) else try self.processTest5Line(ln);
            pos = nl + 1;
        }
        if (pos < data.len) {
            const rem = data[pos..];
            // Cap carry to avoid unbounded growth on malformed binary lines
            if (rem.len <= 8192) {
                try carry.appendSlice(self.gpa, rem);
            }
        }
    }

    fn syncTest5(self: *TelemetryCache, arena: std.mem.Allocator, io: std.Io, game_dir: []const u8) !void {
        const path = try std.fs.path.join(arena, &.{ game_dir, "bf1bot_test5.log" });
        const file = std.Io.Dir.openFileAbsolute(io, path, .{ .mode = .read_only }) catch {
            if (self.has_log) self.resetTest5All();
            return;
        };
        defer file.close(io);

        const st = file.stat(io) catch return;
        self.has_log = true;
        if (st.inode != self.test5_inode or st.size < self.test5_offset) {
            self.resetTest5All();
            self.has_log = true;
            self.test5_inode = st.inode;
        }
        if (st.size == self.test5_offset) return;

        var start_off = self.test5_offset;
        var skip_partial = false;
        const max_window: u64 = 2 * 1024 * 1024;
        if (st.size - start_off > max_window) {
            start_off = st.size - max_window;
            skip_partial = true;
            self.test5_carry.clearRetainingCapacity();
        }
        const to_read: usize = @intCast(st.size - start_off);
        const buf = try arena.alloc(u8, to_read);
        const got = file.readPositionalAll(io, buf, start_off) catch return;
        self.test5_offset = start_off + got;
        try self.consumeChunk(arena, &self.test5_carry, buf[0..got], skip_partial, false);
    }

    fn syncProxyLogs(self: *TelemetryCache, arena: std.mem.Allocator, io: std.Io, game_dir: []const u8) !void {
        const names = [_][]const u8{ "bf1_proxy.log", "bf1_proxy_server.log" };

        // Detect rotation/truncation on either file first; if rotated or truncated, reset combined proxy counters cleanly
        var sizes: [2]?u64 = .{ null, null };
        var inodes: [2]std.Io.File.INode = .{ 0, 0 };
        for (names, 0..) |lname, i| {
            const lp = try std.fs.path.join(arena, &.{ game_dir, lname });
            if (std.Io.Dir.cwd().statFile(io, lp, .{})) |st| {
                sizes[i] = st.size;
                inodes[i] = st.inode;
                if ((self.proxy_inodes[i] != 0 and st.inode != self.proxy_inodes[i]) or st.size < self.proxy_offsets[i]) {
                    self.resetProxyAll();
                }
            } else |_| {
                if (self.proxy_offsets[i] != 0 or self.proxy_inodes[i] != 0) self.resetProxyAll();
            }
        }

        var any_log = false;
        for (names, 0..) |lname, i| {
            const size = sizes[i] orelse continue;
            any_log = true;
            self.proxy_inodes[i] = inodes[i];
            if (size == self.proxy_offsets[i]) continue;

            const lp = try std.fs.path.join(arena, &.{ game_dir, lname });
            const file = std.Io.Dir.openFileAbsolute(io, lp, .{ .mode = .read_only }) catch continue;
            defer file.close(io);

            var start_off = self.proxy_offsets[i];
            var skip_partial = false;
            const max_window: u64 = 256 * 1024;
            if (size - start_off > max_window) {
                start_off = size - max_window;
                skip_partial = true;
                self.proxy_carries[i].clearRetainingCapacity();
            }
            const to_read: usize = @intCast(size - start_off);
            const buf = try arena.alloc(u8, to_read);
            const got = file.readPositionalAll(io, buf, start_off) catch continue;
            self.proxy_offsets[i] = start_off + got;
            try self.consumeChunk(arena, &self.proxy_carries[i], buf[0..got], skip_partial, true);
        }
        self.lx_has_log = any_log;
    }

    pub fn writeTelemetryJson(self: *TelemetryCache, arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, w: anytype) !void {
        self.mu.lockUncancelable(io);
        defer self.mu.unlock(io);

        if (!std.mem.eql(u8, self.game_dir, game_dir)) {
            const duped = try self.gpa.dupe(u8, game_dir);
            if (self.game_dir.len > 0) self.gpa.free(self.game_dir);
            self.game_dir = duped;
            self.resetTest5All();
            self.resetProxyAll();
        }

        try self.syncTest5(arena, io, game_dir);
        try self.syncProxyLogs(arena, io, game_dir);

        try w.print("{{\"has_log\":{s},\"version\":{f},\"mode\":{f},\"hooks\":", .{
            if (self.has_log) "true" else "false",
            std.json.fmt(self.version, .{}),
            std.json.fmt(self.mode, .{}),
        });
        try self.hooks.writeJson(w);
        try w.writeAll(",\"rules\":");
        try self.rules.writeJson(w);
        try w.writeAll(",\"combat\":");
        try self.combat.writeJson(w);
        try w.writeAll(",\"sight\":");
        try self.sight.writeJson(w);
        try w.writeAll(",\"cavalry\":");
        try self.cavalry.writeJson(w);
        try w.print(",\"elites\":{{\"active\":{f},\"total\":{f},\"player_ready\":{f},\"recent\":{f}}}", .{
            std.json.fmt(self.elite_active, .{}),
            std.json.fmt(self.elite_total, .{}),
            std.json.fmt(self.elite_player_ready, .{}),
            std.json.fmt(self.elite_recent.items, .{}),
        });
        try w.writeAll(",\"loadout\":");
        try self.loadout.writeJson(w);
        try w.print(",\"team_switches\":{f},\"perf\":", .{std.json.fmt(self.team_switches.items, .{})});
        try self.perf.writeJson(w);
        try w.writeAll(",\"tuning\":");
        try self.tuning.writeJson(w);
        try w.print(",\"linux_compat\":{{\"has_log\":{s},\"xca_calls\":{d},\"cpuset_eat\":{f},\"wvt_redirects\":{d},\"datapath_injects\":{d}}}}}", .{
            if (self.lx_has_log) "true" else "false",
            self.lx_xca_calls,
            std.json.fmt(self.lx_eat.items, .{}),
            self.lx_wvt,
            self.lx_dp,
        });
    }
};

// ---- Tail-Seeking Log Reader ----

fn readTailAlloc(arena: std.mem.Allocator, io: std.Io, abs_path: []const u8, tail_bytes: usize) ?[]u8 {
    const file = std.Io.Dir.openFileAbsolute(io, abs_path, .{ .mode = .read_only }) catch return null;
    defer file.close(io);
    const st = file.stat(io) catch return null;
    if (st.size == 0) return arena.alloc(u8, 0) catch null;

    const start_off: u64 = if (st.size > tail_bytes) st.size - tail_bytes else 0;
    const to_read: usize = @intCast(st.size - start_off);
    const buf = arena.alloc(u8, to_read) catch return null;
    const got = file.readPositionalAll(io, buf, start_off) catch return null;
    var slice = buf[0..got];
    if (start_off > 0) {
        if (std.mem.findScalar(u8, slice, '\n')) |nl| {
            slice = slice[nl + 1 ..];
        }
    }
    return slice;
}

pub fn writeRawLogsJson(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, max_lines: usize, w: anytype) !void {
    try w.writeAll("{\"logs\":{");
    var first = true;
    for ([_][]const u8{ "bf1bot_test5.log", "bf1_proxy.log", "bf1_proxy_server.log", "dedicated.log" }) |name| {
        const p = try std.fs.path.join(arena, &.{ game_dir, name });
        const text = readTailAlloc(arena, io, p, 256 * 1024) orelse continue;
        var lines: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |raw| try lines.append(arena, std.mem.trimEnd(u8, raw, "\r"));
        const from = if (lines.items.len > max_lines) lines.items.len - max_lines else 0;
        const joined = try std.mem.join(arena, "\n", lines.items[from..]);
        if (!first) try w.writeByte(',');
        first = false;
        try w.print("{f}:{f}", .{ std.json.fmt(name, .{}), std.json.fmt(joined, .{}) });
    }
    try w.writeAll("}}");
}

// ---- TTL-Cached Local IPv4 Discovery ----

pub const Ipv4Cache = struct {
    const TTL_MS: i64 = 20_000;

    gpa: std.mem.Allocator,
    mu: std.Io.Mutex = .init,
    cached_at_ms: i64 = 0,
    ips: std.ArrayList([]u8) = .empty,

    pub fn init(gpa: std.mem.Allocator) Ipv4Cache {
        return .{ .gpa = gpa };
    }

    pub fn get(self: *Ipv4Cache, arena: std.mem.Allocator, io: std.Io) []const []const u8 {
        self.mu.lockUncancelable(io);
        defer self.mu.unlock(io);

        const now = nowUnixMs(io);
        if (self.cached_at_ms == 0 or now - self.cached_at_ms >= TTL_MS or now < self.cached_at_ms) {
            const fresh = listLocalIpv4(arena, io);
            clearStringList(self.gpa, &self.ips);
            for (fresh) |ip| {
                const duped = self.gpa.dupe(u8, ip) catch break;
                self.ips.append(self.gpa, duped) catch {
                    self.gpa.free(duped);
                    break;
                };
            }
            self.cached_at_ms = now;
        }

        const out = arena.alloc([]const u8, self.ips.items.len) catch return &.{};
        var copied: usize = 0;
        for (self.ips.items) |ip| {
            out[copied] = arena.dupe(u8, ip) catch break;
            copied += 1;
        }
        return out[0..copied];
    }
};

pub fn listLocalIpv4(arena: std.mem.Allocator, io: std.Io) []const []const u8 {
    var ips: std.ArrayList([]const u8) = .empty;
    const res = std.process.run(arena, io, .{
        .argv = &.{ "ip", "-4", "-o", "addr", "show", "scope", "global" },
    }) catch return &.{};
    if (res.term != .exited or res.term.exited != 0) return &.{};

    var it = std.mem.splitScalar(u8, res.stdout, '\n');
    while (it.next()) |ln| {
        const idx = std.mem.find(u8, ln, "inet ") orelse continue;
        const rest = std.mem.trimStart(u8, ln[idx + 5 ..], " \t");
        const slash = std.mem.findScalar(u8, rest, '/') orelse continue;
        const ip = rest[0..slash];
        if (ip.len == 0 or std.mem.startsWith(u8, ip, "127.")) continue;
        var dup = false;
        for (ips.items) |ex| if (std.mem.eql(u8, ex, ip)) {
            dup = true;
            break;
        };
        if (!dup) ips.append(arena, ip) catch break;
    }
    return ips.items;
}

pub fn hasActiveHostProcess(procs: []const ProcInfo) bool {
    for (procs) |p| {
        if (std.mem.eql(u8, p.role, "server") or std.mem.eql(u8, p.role, "solo")) return true;
    }
    return false;
}

pub fn readLiveWeaponsJson(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8, session_live: bool) []const u8 {
    const empty_resp = "{\"available\":false,\"session_live\":false,\"count\":0,\"weapons\":[]}";
    if (game_dir.len == 0) return empty_resp;
    const p = std.fs.path.join(arena, &.{ game_dir, protocol.WEAPONS_LIVE_FILENAME }) catch return empty_resp;
    const raw = readFileAllocSafe(arena, io, p, 512 * 1024) orelse return empty_resp;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len < 2 or trimmed[0] != '{' or trimmed[trimmed.len - 1] != '}') return empty_resp;
    // Validate JSON well-formedness so a partial/corrupt file never breaks the frontend parser.
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, trimmed, .{}) catch return empty_resp;
    if (parsed != .object) return empty_resp;
    // Inject `session_live` into the validated top-level object so callers distinguish live vs last-match cache.
    const suffix = if (session_live) ",\"session_live\":true}" else ",\"session_live\":false}";
    return std.fmt.allocPrint(arena, "{s}{s}", .{ trimmed[0 .. trimmed.len - 1], suffix }) catch trimmed;
}

pub fn readFileAllocSafe(arena: std.mem.Allocator, io: std.Io, abs_path: []const u8, max_bytes: usize) ?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, abs_path, arena, .limited(max_bytes)) catch null;
}

/// Reads a file if it exists, returning `null` ONLY on `FileNotFound` and propagating all other I/O errors.
pub fn readFileOptional(arena: std.mem.Allocator, io: std.Io, abs_path: []const u8, max_bytes: usize) !?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, abs_path, arena, .limited(max_bytes)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}

// ---- Host Unit Tests ----

test "classifyProcessCmdline distinguishes solo -Server.OutgoingFrequency from dedicated -server" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Solo launch includes -Server.OutgoingFrequency; must NOT be misclassified as dedicated server.
    const solo_raw = "X:\\Games\\BF1\\bf1_no_drm.exe\x00-dataPath\x00ModData\\Default\x00-Server.OutgoingFrequency\x00120\x00";
    const solo = classifyProcessCmdline(arena, solo_raw) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqualStrings("solo", solo.role);

    // True dedicated server has standalone -server token.
    const srv_raw = "X:\\Games\\BF1\\bf1_no_drm.exe\x00-server\x00-Server.OutgoingFrequency\x00120\x00";
    const srv = classifyProcessCmdline(arena, srv_raw) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqualStrings("server", srv.role);

    // LAN client has -Client.ServerIp.
    const cli_raw = "X:\\Games\\BF1\\bf1_no_drm.exe\x00-Client.ServerIp\x00192.168.1.10:25200\x00-Server.OutgoingFrequency\x00120\x00";
    const cli = classifyProcessCmdline(arena, cli_raw) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqualStrings("client", cli.role);

    // Long argv (> 320 bytes before backend switch) still classifies accurately without truncation loss.
    var long_buf: [512]u8 = undefined;
    var fbs = std.Io.Writer.fixed(&long_buf);
    try fbs.writeAll("X:\\");
    for (0..340) |_| try fbs.writeByte('a');
    try fbs.writeAll("\\bf1_no_drm.exe\x00-Online.Backend=local\x00");
    const long_res = classifyProcessCmdline(arena, long_buf[0..fbs.end]) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqualStrings("solo", long_res.role);
    try std.testing.expect(long_res.cmd.len <= 320);

    // Bootstrap process has no backend / server / client flags.
    const boot = classifyProcessCmdline(arena, "X:\\bf1_no_drm.exe\x00-dataPath\x00ModData\\Default\x00") orelse return error.TestUnexpectedNull;
    try std.testing.expectEqualStrings("bootstrap", boot.role);

    // Unrelated executable returns null.
    try std.testing.expect(classifyProcessCmdline(arena, "/usr/bin/bash\x00-server\x00") == null);
}

test "TelemetryCache does not let dual-launch client verified lines wipe dedicated server telemetry" {
    var cache = TelemetryCache.init(std.testing.allocator);
    defer {
        cache.resetTest5All();
        cache.resetProxyAll();
        cache.test5_carry.deinit(std.testing.allocator);
        cache.proxy_carries[0].deinit(std.testing.allocator);
        cache.proxy_carries[1].deinit(std.testing.allocator);
        cache.hooks.map.deinit(std.testing.allocator);
        cache.rules.map.deinit(std.testing.allocator);
        cache.combat.map.deinit(std.testing.allocator);
        cache.sight.map.deinit(std.testing.allocator);
        cache.cavalry.map.deinit(std.testing.allocator);
        cache.loadout.map.deinit(std.testing.allocator);
        cache.perf.map.deinit(std.testing.allocator);
        cache.tuning.map.deinit(std.testing.allocator);
        cache.elite_recent.deinit(std.testing.allocator);
        cache.team_switches.deinit(std.testing.allocator);
        cache.lx_eat.deinit(std.testing.allocator);
    }

    try cache.processTest5Line("[12:00:00.000 pid=100] Alpha server v0.5.1 stage=server");
    try cache.processTest5Line("[12:00:00.010 pid=100] Alpha v0.5.1 server verified");
    try cache.processTest5Line("[12:00:01.000 pid=100] alpha5 host roster=1 loadout=1");
    try cache.processTest5Line("[12:00:01.100 pid=100] test5 tuning side=server ver=2 enabled=1 weapons=12");

    // Local dual-launch bootstrap + client join must NOT wipe server hooks or server tuning telemetry.
    try cache.processTest5Line("[12:00:05.000 pid=200] Alpha solo v0.5.1 stage=bootstrap");
    try cache.processTest5Line("[12:00:05.010 pid=200] Alpha v0.5.1 solo verified");
    try cache.processTest5Line("[12:00:06.000 pid=201] Alpha v0.5.1 LAN client stage=2");
    try cache.processTest5Line("[12:00:06.010 pid=201] Alpha v0.5.1 client verified");
    try cache.processTest5Line("[12:00:06.500 pid=201] test5 tuning side=client ver=2 enabled=1 weapons=3");

    try std.testing.expectEqual(@as(usize, 2), cache.hooks.map.count());
    try std.testing.expectEqualStrings("server", cache.tuning.map.get("side").?);
}
