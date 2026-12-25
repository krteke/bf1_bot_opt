//! Runtime numerical tuning config store (`bf1bot_tuning.cfg`) for `bf1-panel`.
//! Shares channel definitions, limits, and enums directly with `dinput8.dll` via `shared/protocol.zig`.

const std = @import("std");
const protocol = @import("protocol");
const config_store = @import("config_store.zig");
const live_sync = @import("live_sync.zig");

pub const CHANNEL_COUNT: usize = protocol.TUNING_CHANNELS.len;
pub const BOT_EBX_COUNT: usize = protocol.TUNING_BOT_EBX_CHANNELS.len;

pub const WeaponRule = struct {
    target: []const u8,
    apply_to: protocol.TuningApplyTo = .both,
    values: [CHANNEL_COUNT]f32 = @splat(1.0),
    bot_ebx: [BOT_EBX_COUNT]f32 = @splat(1.0),
};

pub const FieldRule = struct {
    target: []const u8,
    root_obj: protocol.TuningRoot,
    path: []const u8,
    op: protocol.TuningFieldOp = .mul,
    value: f64 = 1.0,
};

pub const TuningConfig = struct {
    enabled: bool = false,
    global_weapon_apply_to: protocol.TuningApplyTo = .both,
    global: [CHANNEL_COUNT]f32 = @splat(1.0),
    global_bot_ebx: [BOT_EBX_COUNT]f32 = @splat(1.0),
    weapons: []const WeaponRule = &.{},
    fields: []const FieldRule = &.{},

    pub fn defaults() TuningConfig {
        return .{};
    }

    pub fn writeJson(self: *const TuningConfig, w: anytype) !void {
        try w.print("{{\"enabled\":{s},\"global\":{{\"weapon_apply_to\":{f}", .{
            if (self.enabled) "true" else "false",
            std.json.fmt(self.global_weapon_apply_to.name(), .{}),
        });
        for (protocol.TUNING_CHANNELS, 0..) |ch, i| {
            try w.print(",{f}:", .{std.json.fmt(ch.global_key, .{})});
            try writeTrimFloat(w, self.global[i], 4);
        }
        for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, i| {
            try w.print(",{f}:", .{std.json.fmt(ch.global_key, .{})});
            try writeTrimFloat(w, self.global_bot_ebx[i], 4);
        }
        try w.writeAll("},\"weapons\":[");
        for (self.weapons, 0..) |row, wi| {
            if (wi != 0) try w.writeByte(',');
            try w.print("{{\"target\":{f},\"apply_to\":{f}", .{
                std.json.fmt(row.target, .{}),
                std.json.fmt(row.apply_to.name(), .{}),
            });
            for (protocol.TUNING_CHANNELS, 0..) |ch, ci| {
                try w.print(",{f}:", .{std.json.fmt(ch.weapon_key, .{})});
                try writeTrimFloat(w, row.values[ci], 4);
            }
            for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, ci| {
                try w.print(",{f}:", .{std.json.fmt(ch.weapon_key, .{})});
                try writeTrimFloat(w, row.bot_ebx[ci], 4);
            }
            try w.writeByte('}');
        }
        try w.writeAll("],\"fields\":[");
        for (self.fields, 0..) |fr, fi| {
            if (fi != 0) try w.writeByte(',');
            try w.print("{{\"target\":{f},\"root_obj\":{f},\"path\":{f},\"op\":{f},\"value\":", .{
                std.json.fmt(fr.target, .{}),
                std.json.fmt(fr.root_obj.name(), .{}),
                std.json.fmt(fr.path, .{}),
                std.json.fmt(fr.op.name(), .{}),
            });
            try writeTrimFloat(w, fr.value, 6);
            try w.writeByte('}');
        }
        try w.writeAll("]}");
    }

    pub fn renderCfg(self: *const TuningConfig, arena: std.mem.Allocator) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(arena);
        const w = &aw.writer;
        try w.writeAll(
            "# BF1BOT Runtime Numerical Tuning\n" ++
                "# Auto-backed-up original values are restored losslessly when rules are removed or disabled.\n" ++
                "version=2\n",
        );
        try w.print("enabled={d}\n\n", .{@intFromBool(self.enabled)});
        try w.print("global.weapon_apply_to={s}\n", .{self.global_weapon_apply_to.name()});
        for (protocol.TUNING_CHANNELS, 0..) |ch, i| {
            try w.print("global.{s}=", .{ch.global_key});
            try writeTrimFloat(w, self.global[i], 4);
            try w.writeByte('\n');
        }
        for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, i| {
            try w.print("global.{s}=", .{ch.global_key});
            try writeTrimFloat(w, self.global_bot_ebx[i], 4);
            try w.writeByte('\n');
        }
        if (self.weapons.len > 0) {
            try w.writeAll("\n# weapon|target|apply_to|dmg_h|dmg_b|br_h|br_b|bd_h|bd_b|bi_h|bi_b|rof|mag|reload|overheat|recoil|spread|speed|grav|drag|rof_b|mag_b|reload_b|overheat_b|recoil_b|spread_b\n");
            for (self.weapons) |row| {
                try w.print("weapon|{s}|{s}", .{ row.target, row.apply_to.name() });
                for (row.values) |val| {
                    try w.writeByte('|');
                    try writeTrimFloat(w, val, 4);
                }
                for (row.bot_ebx) |val| {
                    try w.writeByte('|');
                    try writeTrimFloat(w, val, 4);
                }
                try w.writeByte('\n');
            }
        }
        if (self.fields.len > 0) {
            try w.writeAll("\n# field|target|root_obj|path|op|value\n");
            for (self.fields) |fr| {
                try w.print("field|{s}|{s}|{s}|{s}|", .{
                    fr.target,
                    fr.root_obj.name(),
                    fr.path,
                    fr.op.name(),
                });
                try writeTrimFloat(w, fr.value, 6);
                try w.writeByte('\n');
            }
        }
        return aw.written();
    }
};

fn writeTrimFloat(w: anytype, val_in: f64, comptime precision: comptime_int) !void {
    const val = if (val_in == 0.0) @as(f64, 0.0) else val_in;
    var buf: [64]u8 = undefined;
    const raw = switch (precision) {
        4 => std.fmt.bufPrint(&buf, "{d:.4}", .{val}) catch "0",
        else => std.fmt.bufPrint(&buf, "{d:.6}", .{val}) catch "0",
    };
    var end = raw.len;
    if (std.mem.findScalar(u8, raw, '.') != null) {
        while (end > 0 and raw[end - 1] == '0') end -= 1;
        if (end > 0 and raw[end - 1] == '.') end -= 1;
    }
    const slice = if (end == 0 or std.mem.eql(u8, raw[0..end], "-0")) "0" else raw[0..end];
    try w.writeAll(slice);
}

fn roundTo(v: f64, scale: f64) f64 {
    const r = @round(v * scale) / scale;
    return if (r == 0.0) 0.0 else r;
}

fn cleanChannelFloat(val: f64, lo: f32, hi: f32) f32 {
    if (!std.math.isFinite(val)) return 1.0;
    const clamped: f64 = @max(@as(f64, lo), @min(@as(f64, hi), val));
    return @floatCast(roundTo(clamped, 10000.0));
}

fn jsonToFloat(v: std.json.Value) ?f64 {
    return switch (v) {
        .float => |f| if (std.math.isFinite(f)) f else null,
        .integer => |n| @floatFromInt(n),
        .string => |s| blk: {
            const parsed = std.fmt.parseFloat(f64, std.mem.trim(u8, s, " \t")) catch break :blk null;
            break :blk if (std.math.isFinite(parsed)) parsed else null;
        },
        else => null,
    };
}

fn jsonToBool(v: std.json.Value) bool {
    return switch (v) {
        .bool => |b| b,
        .integer => |n| n != 0,
        .string => |s| blk: {
            const t = std.mem.trim(u8, s, " \t");
            break :blk std.ascii.eqlIgnoreCase(t, "true") or
                std.ascii.eqlIgnoreCase(t, "yes") or
                std.ascii.eqlIgnoreCase(t, "on") or
                std.mem.eql(u8, t, "1");
        },
        else => false,
    };
}

fn jsonGetStr(obj: std.json.ObjectMap, key: []const u8) []const u8 {
    if (obj.get(key)) |v| if (v == .string) return v.string;
    return "";
}

pub fn validateFromJson(arena: std.mem.Allocator, raw: std.json.Value, err_out: *?[]const u8) !TuningConfig {
    var out = TuningConfig.defaults();
    if (raw != .object) return out;
    const obj = raw.object;

    if (obj.get("enabled")) |en| out.enabled = jsonToBool(en);

    if (obj.get("global")) |g_val| {
        if (g_val == .object) {
            const g_apply_str = std.mem.trim(u8, jsonGetStr(g_val.object, "weapon_apply_to"), " \t\r\n");
            if (g_apply_str.len > 0) {
                out.global_weapon_apply_to = protocol.TuningApplyTo.parse(g_apply_str);
            }
            for (protocol.TUNING_CHANNELS, 0..) |ch, i| {
                if (g_val.object.get(ch.global_key)) |jv| {
                    if (jsonToFloat(jv)) |f| {
                        out.global[i] = cleanChannelFloat(f, ch.min, ch.max);
                    }
                }
            }
            var has_any_bot = false;
            for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, i| {
                if (g_val.object.get(ch.global_key)) |jv| {
                    if (jsonToFloat(jv)) |f| {
                        out.global_bot_ebx[i] = cleanChannelFloat(f, ch.min, ch.max);
                        has_any_bot = true;
                    }
                }
            }
            if (!has_any_bot and out.global_weapon_apply_to == .both) {
                @memcpy(&out.global_bot_ebx, out.global[8..14]);
            }
        }
    }

    if (obj.get("weapons")) |w_val| {
        if (w_val == .array) {
            var list: std.ArrayList(WeaponRule) = .empty;
            const limit = @min(w_val.array.items.len, protocol.TUNING_MAX_WEAPONS);
            for (w_val.array.items[0..limit]) |item| {
                if (item != .object) continue;
                const target = std.mem.trim(u8, jsonGetStr(item.object, "target"), " \t\r\n");
                if (!protocol.isValidTuningTarget(target)) {
                    err_out.* = try std.fmt.allocPrint(arena, "非法武器目标 ID: '{s}'", .{target});
                    return error.InvalidInput;
                }
                for (list.items) |prev| {
                    if (protocol.tuningTargetsAlias(prev.target, target)) {
                        err_out.* = try std.fmt.allocPrint(
                            arena,
                            "存在等价的重复武器规则: '{s}' 与 '{s}'（DLL 匹配变体会忽略 U_ 前缀）",
                            .{ prev.target, target },
                        );
                        return error.InvalidInput;
                    }
                }
                const apply_str = std.mem.trim(u8, jsonGetStr(item.object, "apply_to"), " \t\r\n");
                var row: WeaponRule = .{
                    .target = try arena.dupe(u8, target),
                    .apply_to = protocol.TuningApplyTo.parse(apply_str),
                };
                for (protocol.TUNING_CHANNELS, 0..) |ch, ci| {
                    if (item.object.get(ch.weapon_key)) |jv| {
                        if (jsonToFloat(jv)) |f| {
                            row.values[ci] = cleanChannelFloat(f, ch.min, ch.max);
                        }
                    }
                }
                var has_bot_key = false;
                for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, ci| {
                    if (item.object.get(ch.weapon_key)) |jv| {
                        if (jsonToFloat(jv)) |f| {
                            row.bot_ebx[ci] = cleanChannelFloat(f, ch.min, ch.max);
                            has_bot_key = true;
                        }
                    }
                }
                if (!has_bot_key and (row.apply_to == .both or row.apply_to == .bot_only)) {
                    @memcpy(&row.bot_ebx, row.values[8..14]);
                }
                try list.append(arena, row);
            }
            out.weapons = list.items;
        }
    }

    if (obj.get("fields")) |f_val| {
        if (f_val == .array) {
            var list: std.ArrayList(FieldRule) = .empty;
            const limit = @min(f_val.array.items.len, protocol.TUNING_MAX_FIELDS);
            for (f_val.array.items[0..limit]) |item| {
                if (item != .object) continue;
                const target_raw = std.mem.trim(u8, jsonGetStr(item.object, "target"), " \t\r\n");
                const target = if (target_raw.len == 0) "*" else target_raw;
                if (!protocol.isValidTuningTarget(target)) {
                    err_out.* = try std.fmt.allocPrint(arena, "非法字段规则目标: '{s}'", .{target});
                    return error.InvalidInput;
                }
                const root_raw = std.mem.trim(u8, jsonGetStr(item.object, "root_obj"), " \t\r\n");
                const root_str = if (root_raw.len == 0) "FiringFunctionData" else root_raw;
                const root = protocol.TuningRoot.parse(root_str) orelse {
                    err_out.* = try std.fmt.allocPrint(arena, "不支持的根对象类型: '{s}'", .{root_str});
                    return error.InvalidInput;
                };
                const path = std.mem.trim(u8, jsonGetStr(item.object, "path"), " \t\r\n");
                if (!protocol.isValidFieldPath(path)) {
                    err_out.* = try std.fmt.allocPrint(arena, "非法字段路径: '{s}'", .{path});
                    return error.InvalidInput;
                }
                const op_raw = std.mem.trim(u8, jsonGetStr(item.object, "op"), " \t\r\n");
                const op = if (op_raw.len == 0) protocol.TuningFieldOp.mul else protocol.TuningFieldOp.parse(op_raw);
                const val = if (item.object.get("value")) |jv| jsonToFloat(jv) orelse {
                    err_out.* = "字段数值必须是有限实数";
                    return error.InvalidInput;
                } else 1.0;
                try list.append(arena, .{
                    .target = try arena.dupe(u8, target),
                    .root_obj = root,
                    .path = try arena.dupe(u8, path),
                    .op = op,
                    .value = roundTo(val, 1_000_000.0),
                });
            }
            out.fields = list.items;
        }
    }

    return out;
}

pub fn parseCfg(arena: std.mem.Allocator, raw_in: []const u8) !TuningConfig {
    var out = TuningConfig.defaults();
    var data = raw_in;
    if (data.len >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF) {
        data = data[3..];
    }

    var weapons: std.ArrayList(WeaponRule) = .empty;
    var fields: std.ArrayList(FieldRule) = .empty;

    var it = std.mem.splitScalar(u8, data, '\n');
    while (it.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;

        if (std.mem.startsWith(u8, line, "weapon|")) {
            if (weapons.items.len >= protocol.TUNING_MAX_WEAPONS) continue;
            var cols: [32][]const u8 = undefined;
            var nc: usize = 0;
            var cit = std.mem.splitScalar(u8, line, '|');
            while (cit.next()) |col| {
                if (nc >= cols.len) break;
                cols[nc] = col;
                nc += 1;
            }
            if (nc < protocol.TUNING_WEAPON_COLS or !protocol.isValidTuningTarget(cols[1])) continue;
            var row: WeaponRule = .{
                .target = try arena.dupe(u8, cols[1]),
                .apply_to = protocol.TuningApplyTo.parse(cols[2]),
            };
            for (protocol.TUNING_CHANNELS, 0..) |ch, ci| {
                const f = std.fmt.parseFloat(f64, std.mem.trim(u8, cols[3 + ci], " \t")) catch 1.0;
                row.values[ci] = cleanChannelFloat(f, ch.min, ch.max);
            }
            if (nc >= protocol.TUNING_WEAPON_COLS_V2) {
                for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, ci| {
                    const f = std.fmt.parseFloat(f64, std.mem.trim(u8, cols[protocol.TUNING_WEAPON_COLS + ci], " \t")) catch 1.0;
                    row.bot_ebx[ci] = cleanChannelFloat(f, ch.min, ch.max);
                }
            } else if (row.apply_to == .both or row.apply_to == .bot_only) {
                @memcpy(&row.bot_ebx, row.values[8..14]);
            }
            try weapons.append(arena, row);
            continue;
        }

        if (std.mem.startsWith(u8, line, "field|")) {
            if (fields.items.len >= protocol.TUNING_MAX_FIELDS) continue;
            var cols: [8][]const u8 = undefined;
            var nc: usize = 0;
            var cit = std.mem.splitScalar(u8, line, '|');
            while (cit.next()) |col| {
                if (nc >= cols.len) break;
                cols[nc] = col;
                nc += 1;
            }
            if (nc < 6 or !protocol.isValidTuningTarget(cols[1]) or !protocol.isValidFieldPath(cols[3])) continue;
            const root = protocol.TuningRoot.parse(cols[2]) orelse continue;
            const val = std.fmt.parseFloat(f64, std.mem.trim(u8, cols[5], " \t")) catch continue;
            if (!std.math.isFinite(val)) continue;
            try fields.append(arena, .{
                .target = try arena.dupe(u8, cols[1]),
                .root_obj = root,
                .path = try arena.dupe(u8, cols[3]),
                .op = protocol.TuningFieldOp.parse(cols[4]),
                .value = roundTo(val, 1_000_000.0),
            });
            continue;
        }

        const eq = std.mem.findScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, line[0..eq], " \t");
        const v = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(k, "enabled")) {
            out.enabled = protocol.parseBoolFlag(v, false);
        } else if (std.ascii.startsWithIgnoreCase(k, "global.")) {
            const gk = k[7..];
            if (std.ascii.eqlIgnoreCase(gk, "weapon_apply_to")) {
                out.global_weapon_apply_to = protocol.TuningApplyTo.parse(v);
            } else {
                var matched = false;
                for (protocol.TUNING_CHANNELS, 0..) |ch, i| {
                    if (std.ascii.eqlIgnoreCase(gk, ch.global_key)) {
                        const f = std.fmt.parseFloat(f64, v) catch 1.0;
                        out.global[i] = cleanChannelFloat(f, ch.min, ch.max);
                        matched = true;
                        break;
                    }
                }
                if (!matched) {
                    for (protocol.TUNING_BOT_EBX_CHANNELS, 0..) |ch, i| {
                        if (std.ascii.eqlIgnoreCase(gk, ch.global_key)) {
                            const f = std.fmt.parseFloat(f64, v) catch 1.0;
                            out.global_bot_ebx[i] = cleanChannelFloat(f, ch.min, ch.max);
                            break;
                        }
                    }
                }
            }
        }
    }

    out.weapons = weapons.items;
    out.fields = fields.items;
    return out;
}

pub fn load(arena: std.mem.Allocator, io: std.Io, game_dir: []const u8) TuningConfig {
    const path = std.fs.path.join(arena, &.{ game_dir, protocol.TUNING_FILENAME }) catch return TuningConfig.defaults();
    const raw = (live_sync.readFileOptional(arena, io, path, 512 * 1024) catch return TuningConfig.defaults()) orelse return TuningConfig.defaults();
    return parseCfg(arena, raw) catch TuningConfig.defaults();
}

pub fn save(
    arena: std.mem.Allocator,
    io: std.Io,
    game_dir: []const u8,
    cfg: *const TuningConfig,
) !void {
    const rendered = try cfg.renderCfg(arena);
    const path = try std.fs.path.join(arena, &.{ game_dir, protocol.TUNING_FILENAME });
    try config_store.atomicWriteBytes(arena, io, path, rendered);
}

// ---- Host Unit Tests ----

test "TuningConfig JSON validate -> renderCfg -> parseCfg roundtrip" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const input_json =
        \\{
        \\  "enabled": true,
        \\  "global": { "weapon_apply_to": "split", "damage_human": 2.5, "blast_radius_human": 3.0, "rof_mult": 1.25, "rof_mult_bot": 0.75, "recoil_mult_bot": 1.8 },
        \\  "weapons": [
        \\    { "target": "U_MP18_Factory", "apply_to": "split", "dmg_h": 3.0, "rof": 1.5, "mag": 2.0, "rof_b": 0.8, "mag_b": 0.5, "recoil_b": 2.2 }
        \\  ],
        \\  "fields": [
        \\    { "target": "*", "root_obj": "BulletEntityData", "path": "Gravity", "op": "set", "value": 0 },
        \\    { "target": "U_WinchesterBurton_Wep_Trench", "root_obj": "WeaponModifier", "path": "MagazineCapacity", "op": "mul", "value": 2 }
        \\  ]
        \\}
    ;
    const parsed_val = try std.json.parseFromSliceLeaky(std.json.Value, arena, input_json, .{});
    var err_msg: ?[]const u8 = null;
    const cfg = try validateFromJson(arena, parsed_val, &err_msg);
    try std.testing.expect(err_msg == null);
    try std.testing.expect(cfg.enabled);
    try std.testing.expectEqual(protocol.TuningApplyTo.split, cfg.global_weapon_apply_to);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), cfg.global[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), cfg.global[2], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.25), cfg.global[8], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), cfg.global_bot_ebx[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.8), cfg.global_bot_ebx[4], 0.0001);

    const rendered = try cfg.renderCfg(arena);
    const reloaded = try parseCfg(arena, rendered);
    try std.testing.expectEqual(cfg.enabled, reloaded.enabled);
    try std.testing.expectEqual(protocol.TuningApplyTo.split, reloaded.global_weapon_apply_to);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), reloaded.global_bot_ebx[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.8), reloaded.global_bot_ebx[4], 0.0001);
    try std.testing.expectEqual(@as(usize, 1), reloaded.weapons.len);
    try std.testing.expectEqualStrings("U_MP18_Factory", reloaded.weapons[0].target);
    try std.testing.expectEqual(protocol.TuningApplyTo.split, reloaded.weapons[0].apply_to);
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), reloaded.weapons[0].values[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), reloaded.weapons[0].bot_ebx[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), reloaded.weapons[0].bot_ebx[1], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.2), reloaded.weapons[0].bot_ebx[4], 0.0001);

    // Legacy 20-column format with bot_only copies primary EBX into bot_ebx automatically.
    const legacy = try parseCfg(
        arena,
        "enabled=1\nweapon|U_MP18_Factory|bot_only|1|1|1|1|1|1|1|1|1.4|2|0.5|1|1|1|1|1|1\n",
    );
    try std.testing.expectEqual(@as(usize, 1), legacy.weapons.len);
    try std.testing.expectApproxEqAbs(@as(f32, 1.4), legacy.weapons[0].bot_ebx[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), legacy.weapons[0].bot_ebx[1], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), legacy.weapons[0].bot_ebx[2], 0.0001);
    try std.testing.expectEqual(@as(usize, 2), reloaded.fields.len);
    try std.testing.expectEqual(protocol.TuningRoot.bullet_entity_data, reloaded.fields[0].root_obj);
    try std.testing.expectEqual(protocol.TuningFieldOp.set, reloaded.fields[0].op);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), reloaded.fields[0].value, 0.0001);
    try std.testing.expectEqual(protocol.TuningRoot.weapon_modifier, reloaded.fields[1].root_obj);
    try std.testing.expectEqual(protocol.TuningFieldOp.mul, reloaded.fields[1].op);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), reloaded.fields[1].value, 0.0001);

    // JSON serialization smoke test
    var aw: std.Io.Writer.Allocating = .init(arena);
    try reloaded.writeJson(&aw.writer);
    const re_json = try std.json.parseFromSliceLeaky(std.json.Value, arena, aw.written(), .{});
    try std.testing.expect(re_json == .object);
    try std.testing.expect(re_json.object.get("enabled").?.bool);
}

test "validateFromJson rejects invalid weapon target and field path" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const bad_weapon = try std.json.parseFromSliceLeaky(std.json.Value, arena, "{\"weapons\":[{\"target\":\"bad/id\"}]}", .{});
    var err_msg: ?[]const u8 = null;
    try std.testing.expectError(error.InvalidInput, validateFromJson(arena, bad_weapon, &err_msg));
    try std.testing.expect(err_msg != null);

    const bad_path = try std.json.parseFromSliceLeaky(std.json.Value, arena, "{\"fields\":[{\"target\":\"*\",\"root_obj\":\"FiringFunctionData\",\"path\":\"A..B\",\"op\":\"mul\",\"value\":2}]}", .{});
    err_msg = null;
    try std.testing.expectError(error.InvalidInput, validateFromJson(arena, bad_path, &err_msg));
    try std.testing.expect(err_msg != null);

    // Reject duplicate U_-prefixed aliases so no rule is silently shadowed in the DLL.
    const dup_alias = try std.json.parseFromSliceLeaky(
        std.json.Value,
        arena,
        "{\"weapons\":[{\"target\":\"U_MP18_Factory\"},{\"target\":\"MP18_Factory\"}]}",
        .{},
    );
    err_msg = null;
    try std.testing.expectError(error.InvalidInput, validateFromJson(arena, dup_alias, &err_msg));
    try std.testing.expect(err_msg != null);

    // Confirm panel parser agrees with DLL on enabled=true and enabled=2.
    const t_true = try parseCfg(arena, "enabled=true\n");
    try std.testing.expect(t_true.enabled);
    const t_two = try parseCfg(arena, "enabled=2\n");
    try std.testing.expect(t_two.enabled);
    const t_false = try parseCfg(arena, "enabled=false\n");
    try std.testing.expect(!t_false.enabled);
}
