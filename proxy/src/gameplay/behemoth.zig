//! Runtime on-demand Behemoth summoning via Frostbite Server `ActionMessageManager`.
//!
//! Dispatches `Gameplay/GameModes/ActionMessages/BehemothSpawnGameModeMessage` directly
//! through the live server `ActionMessageManager` (`host + 0x3a02c98`) on the server
//! simulation tick thread. Every BF1 map's Behemoth spawner prefab (`SpawnerPrefab_Zeppelin`,
//! `SpawnerPrefab_ArmoredTrain_*`, `SpawnerPrefab_Dreadnaught`, `SpawnerPrefab_SuperHeavyTank*`,
//! `SpawnerPrefab_GBR_BL9_Behemoth`, etc.) embeds `Gameplay/GameModes/BehemothSpawn`, which
//! listens to this exact message, streams its own BlueprintBundle, spawns the map's Behemoth
//! for the requested team, and plays native arrival VO / HUD announcements.

const std = @import("std");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const mod_layout = @import("../mod_layout.zig");
const state = @import("state.zig");
const rules = @import("rules.zig");
const Addr = mem.Addr;

// Verified RVAs for bf1_no_drm.exe (build 5161504, ImageBase 0x140000000).
const RVA_ACTION_MSG_MANAGERS: Addr = 0x3a02c90; // [0] = Client, [1] = Server (+0x08)
const RVA_ACTION_MSG_MGR_VTABLE: Addr = 0x2ca5958;
const RVA_ACTION_MSG_LISTENER_VTABLE: Addr = 0x2ca5890;
const RVA_ACTION_MSG_SEND: Addr = 0x14b80b0;
const RVA_ACTION_MSG_ON_MESSAGE: Addr = 0x14b9530;

const RVA_TYPEINFO_INT32: Addr = 0x3dc2708;
const RVA_INFODATA_INT32: Addr = 0x3dc2100;
const RVA_TYPEINFO_BOOL: Addr = 0x3dc27a8;
const RVA_INFODATA_BOOL: Addr = 0x3dc2240;

const ANCHOR_SEND = "\x48\x8b\xc4\x55\x48\x8d\x68\xa1\x48\x81\xec\x90\x00\x00\x00\x48";
const ANCHOR_ON_MESSAGE = "\x48\x8b\xc4\x55\x48\x83\xec\x70\x48\x89\x58\x18\x48\x8b\x5a\x18";

const TARGET_ASSET_NAME = "Gameplay/GameModes/ActionMessages/BehemothSpawnGameModeMessage";

// Property IDs from `Gameplay/GameModes/ActionMessages/BehemothSpawnGameModeMessage`:
//   - 2089309528 (0x7c885558): Team (Int32, 1 = Team1, 2 = Team2)
//   - -564634655 (0xde585be1): PlayIntro / cinematic camera flag (Boolean, false = immediate spawn)
//   - -289866320 (0xeeb8fdb0): Secondary mode flag (Boolean, false in Conquest)
const PROP_TEAM: u32 = 2089309528;
const PROP_PLAY_INTRO: u32 = @bitCast(@as(i32, -564634655));
const PROP_FLAG2: u32 = @bitCast(@as(i32, -289866320));

const SUMMON_COOLDOWN_MS: u64 = 6000;
const MAX_BUCKETS: u32 = 4096;
const MAX_CHAIN_LEN: usize = 64;
const MAX_LISTENERS_PER_NODE: usize = 256;

const ActionMessageProperty = extern struct {
    type_info: Addr = 0,
    prop_id: u32 = 0,
    _pad0: u32 = 0,
    value_ptr: Addr = 0,
    is_ref: u8 = 0,
    _pad1: [7]u8 = @splat(0),
};

const ActionMessage = extern struct {
    guid: [16]u8 = @splat(0),
    event: Addr = 0,
    props_begin: [*]const ActionMessageProperty,
    props_end: [*]const ActionMessageProperty,
    props_cap: [*]const ActionMessageProperty,
};

comptime {
    if (@sizeOf(ActionMessageProperty) != 0x20) @compileError("ActionMessageProperty size mismatch");
    if (@offsetOf(ActionMessageProperty, "prop_id") != 0x08) @compileError("ActionMessageProperty.prop_id offset mismatch");
    if (@offsetOf(ActionMessageProperty, "value_ptr") != 0x10) @compileError("ActionMessageProperty.value_ptr offset mismatch");
    if (@offsetOf(ActionMessageProperty, "is_ref") != 0x18) @compileError("ActionMessageProperty.is_ref offset mismatch");

    if (@offsetOf(ActionMessage, "event") != 0x10) @compileError("ActionMessage.event offset mismatch");
    if (@offsetOf(ActionMessage, "props_begin") != 0x18) @compileError("ActionMessage.props_begin offset mismatch");
    if (@offsetOf(ActionMessage, "props_end") != 0x20) @compileError("ActionMessage.props_end offset mismatch");
    if (@offsetOf(ActionMessage, "props_cap") != 0x28) @compileError("ActionMessage.props_cap offset mismatch");
    if (@sizeOf(ActionMessage) != 0x30) @compileError("ActionMessage size mismatch");
}

const SendMessageFn = *const fn (Addr, *const ActionMessage) callconv(.c) void;

var g_host: Addr = 0;
var g_send: ?SendMessageFn = null;
var g_cooldown_until: u64 = 0;

pub fn init(host: Addr) bool {
    g_host = 0;
    g_send = null;
    g_cooldown_until = 0;

    if (!mem.spotBytes(host + RVA_ACTION_MSG_SEND, ANCHOR_SEND) or
        !mem.spotBytes(host + RVA_ACTION_MSG_ON_MESSAGE, ANCHOR_ON_MESSAGE))
    {
        log.plog("alpha5 behemoth_summon stage=unavailable reason=anchor_mismatch", .{});
        return false;
    }
    if (mem.spotPtr(host + RVA_TYPEINFO_INT32) != host + RVA_INFODATA_INT32 or
        mem.spotPtr(host + RVA_TYPEINFO_BOOL) != host + RVA_INFODATA_BOOL)
    {
        log.plog("alpha5 behemoth_summon stage=unavailable reason=typeinfo_mismatch", .{});
        return false;
    }

    g_host = host;
    g_send = @ptrFromInt(host + RVA_ACTION_MSG_SEND);
    return true;
}

pub fn isReady() bool {
    return g_send != null and g_host != 0;
}

pub fn resetWorld() void {
    g_cooldown_until = 0;
}

const ListenerMatch = struct {
    mgr: Addr = 0,
    guid: [16]u8 = @splat(0),
    total_listeners: u32 = 0,
    enabled_listeners: u32 = 0,
};

fn findBehemothSpawnBucket(host: Addr) ?ListenerMatch {
    const mgr = mem.spotPtr(host + RVA_ACTION_MSG_MANAGERS + 8);
    if (mgr == 0) return null;
    if (mem.spotPtr(mgr) != host + RVA_ACTION_MSG_MGR_VTABLE) return null;
    if (mem.spotInt(mgr + 0x40) != 1) return null; // Realm_Server

    const buckets = mem.spotPtr(mgr + 0x10);
    const bucket_count = mem.spotInt(mgr + 0x18);
    if (buckets == 0 or bucket_count == 0 or bucket_count > MAX_BUCKETS) return null;

    const listener_vt = host + RVA_ACTION_MSG_LISTENER_VTABLE;
    var name_buf: [128]u8 = undefined;

    for (0..bucket_count) |bi| {
        var node = mem.spotPtr(buckets + bi * @sizeOf(Addr));
        var steps: usize = 0;
        while (node != 0 and steps < MAX_CHAIN_LEN) : (steps += 1) {
            var vec: [2]Addr = .{ 0, 0 };
            if (mem.spotRead(node + 0x10, std.mem.asBytes(&vec)) and
                vec[0] != 0 and vec[1] > vec[0] and ((vec[1] - vec[0]) % @sizeOf(Addr)) == 0)
            {
                const count: usize = @intCast((vec[1] - vec[0]) / @sizeOf(Addr));
                if (count <= MAX_LISTENERS_PER_NODE) {
                    var matched = false;
                    var total: u32 = 0;
                    var enabled: u32 = 0;
                    for (0..count) |li| {
                        const weak = mem.spotPtr(vec[0] + li * @sizeOf(Addr));
                        const raw = if (weak != 0) mem.spotPtr(weak) else 0;
                        if (raw < 8) continue;
                        const entity = raw - 8;
                        if (mem.spotPtr(entity) != listener_vt) continue;
                        total += 1;
                        var en: u8 = 0;
                        if (mem.spotRead(entity + 0x30, std.mem.asBytes(&en)) and en != 0) {
                            enabled += 1;
                        }
                        if (!matched) {
                            const data = mem.spotPtr(entity + 0x28);
                            const asset = if (data != 0) mem.spotPtr(data + 0x20) else 0;
                            const name_ptr = if (asset != 0) mem.spotPtr(asset + 0x10) else 0;
                            if (mem.readGameString(name_ptr, &name_buf)) |name| {
                                if (std.ascii.eqlIgnoreCase(name, TARGET_ASSET_NAME)) {
                                    matched = true;
                                }
                            }
                        }
                    }
                    if (matched) {
                        var guid: [16]u8 = @splat(0);
                        if (!mem.spotRead(node, &guid)) return null;
                        return .{
                            .mgr = mgr,
                            .guid = guid,
                            .total_listeners = total,
                            .enabled_listeners = enabled,
                        };
                    }
                }
            }
            node = mem.spotPtr(node + 0x30);
        }
    }
    return null;
}

fn hasLiveTeamBehemoth(team: u32) bool {
    if (mem.repair_mod == 0) return false;
    const n = mem.spotInt(mem.repair_mod + mod_layout.active.data_veh_count);
    if (n == 0 or n > 512) return false;
    for (0..n) |i| {
        var row: state.CrewSnapshot = .{};
        if (!mem.spotRead(
            mem.repair_mod + mod_layout.active.data_veh_list + i * @sizeOf(state.CrewSnapshot),
            std.mem.asBytes(&row),
        )) continue;
        if (row.entity == 0 or row.team != team) continue;
        if (mem.spotInt(row.entity + 0x154) == team and rules.t5Model(row.entity) == .behemoth) {
            return true;
        }
    }
    return false;
}

/// Summons the current map's Behemoth for `team` (1 or 2) on the server simulation thread.
/// Safe to invoke whether the requesting player is deployed or on the deploy screen.
pub fn summonForTeam(team: u32, now: u64) bool {
    const send_fn = g_send orelse return false;
    const host = g_host;
    if (host == 0 or !state.playingTeam(team)) return false;

    if (now < g_cooldown_until) {
        log.plog("alpha5 behemoth summon skipped reason=cooldown team={d}", .{team});
        return false;
    }
    if (hasLiveTeamBehemoth(team)) {
        log.plog("alpha5 behemoth summon skipped reason=already_alive team={d}", .{team});
        return false;
    }

    const found = findBehemothSpawnBucket(host) orelse {
        log.plog("alpha5 behemoth summon skipped reason=no_listener team={d}", .{team});
        return false;
    };
    if (found.enabled_listeners == 0) {
        log.plog("alpha5 behemoth summon skipped reason=disabled team={d} listeners={d}", .{
            team, found.total_listeners,
        });
        return false;
    }

    var team_val: i32 = @intCast(team);
    var play_intro: u8 = 0;
    var flag2: u8 = 0;
    const props = [3]ActionMessageProperty{
        .{
            .type_info = host + RVA_TYPEINFO_INT32,
            .prop_id = PROP_TEAM,
            .value_ptr = @intFromPtr(&team_val),
            .is_ref = 0,
        },
        .{
            .type_info = host + RVA_TYPEINFO_BOOL,
            .prop_id = PROP_PLAY_INTRO,
            .value_ptr = @intFromPtr(&play_intro),
            .is_ref = 0,
        },
        .{
            .type_info = host + RVA_TYPEINFO_BOOL,
            .prop_id = PROP_FLAG2,
            .value_ptr = @intFromPtr(&flag2),
            .is_ref = 0,
        },
    };
    const begin: [*]const ActionMessageProperty = &props;
    const end: [*]const ActionMessageProperty = begin + props.len;
    const msg: ActionMessage = .{
        .guid = found.guid,
        .event = 0,
        .props_begin = begin,
        .props_end = end,
        .props_cap = end,
    };

    g_cooldown_until = now + SUMMON_COOLDOWN_MS;
    send_fn(found.mgr, &msg);
    log.plog("alpha5 behemoth summon team={d} listeners={d} enabled={d} sent=1", .{
        team, found.total_listeners, found.enabled_listeners,
    });
    return true;
}

test "ActionMessage ABI property IDs match BF1 BehemothSpawnGameModeMessage" {
    try std.testing.expectEqual(@as(u32, 0x7c885558), PROP_TEAM);
    try std.testing.expectEqual(@as(u32, 0xde585be1), PROP_PLAY_INTRO);
    try std.testing.expectEqual(@as(u32, 0xeeb8fdb0), PROP_FLAG2);
}
