//! Shared protocol constants & single source of truth imported by BOTH `dinput8.dll` (proxy)
//! and `bf1-panel` (panel) to prevent cross-boundary drift.

const std = @import("std");

// ---- Verified Target Binaries (BF1 5161504 + MSK Alpha v0.5 / v0.5.1) ----

pub const V05_ALPHA_DLL = "55bba39c8d76a5278f3f5536874038725fbd435aec51bbf4e14e31430f007e4d";
pub const V051_ALPHA_DLL = "bd896005008ddb8208ebb9294497e5da8b7edde101de45e9aa87d03d54635fa5";
pub const V04_ALPHA_EXE = "9191665b7e8221e9ffd759a5474ab75f68d5e421c8ad3f7a03b574e92cee3373";

pub const KnownBinary = struct {
    sha256: []const u8,
    label: []const u8,
};

pub const KNOWN_DLLS = [_]KnownBinary{
    .{ .sha256 = V05_ALPHA_DLL, .label = "MSK v0.5 Alpha" },
    .{ .sha256 = V051_ALPHA_DLL, .label = "MSK v0.5.1 Alpha" },
};

pub const KNOWN_HOSTS = [_]KnownBinary{
    .{ .sha256 = V04_ALPHA_EXE, .label = "bf1_no_drm.exe (5161504)" },
};

pub fn lookupKnownDll(sha: []const u8) ?[]const u8 {
    for (KNOWN_DLLS) |k| if (std.ascii.eqlIgnoreCase(k.sha256, sha)) return k.label;
    return null;
}

pub fn lookupKnownHost(sha: []const u8) ?[]const u8 {
    for (KNOWN_HOSTS) |k| if (std.ascii.eqlIgnoreCase(k.sha256, sha)) return k.label;
    return null;
}

// ---- Gameplay & Live Sync Protocol Limits / Effective Defaults ----

/// Maximum bot count supported by DLL (`T5Roster.bots` / `a5_pending` capacity; 255 slots total minus 1 human).
pub const MAX_BOTS: usize = 254;

/// Default effective `vehicle_spawn_grace_ms` when key is absent in `config.txt`.
pub const DEFAULT_VEHICLE_SPAWN_GRACE_MS: u32 = 0;

/// SHM freshness windows (milliseconds).
pub const SHM_ONLINE_TTL_MS: i64 = 4500;
pub const SHM_CMD_TTL_MS: u32 = 2500;
/// Tighter panel-side send window so commands still arrive within `SHM_CMD_TTL_MS`.
pub const SHM_PANEL_SEND_TTL_MS: i64 = 2000;
pub const SHM_LOCAL_CLIENT_TTL_MS: i64 = 5000;

// ---- Vehicle Claim Kinds, Pools, and Shared Keys ----

pub const ClaimKind = enum(u8) {
    unknown = 0,
    heavy,
    landship,
    light,
    assault_tank,
    artillery_truck,
    assault_truck,
    armored_car,
    motorcycle,
    ground_transport,
    fighter,
    attack_plane,
    bomber,
    heavy_bomber,
    torpedo_boat,
    landing_craft,
    destroyer,
    coastal_airship,
    behemoth,
    horse,
    mg,
    aa,
    gun,
};

pub const CLAIM_KINDS: usize = @backingInt(ClaimKind.gun) + 1;

pub const ClaimPool = enum(u8) {
    armor = 0,
    transport,
    air,
    boat,
    behemoth,
    horse,
    fixed,
};

pub const CLAIM_POOLS: usize = @backingInt(ClaimPool.fixed) + 1;

pub const ClaimUiGroup = enum {
    ground,
    air,
    naval,
    fixed,
};

pub const VehicleClaimDef = struct {
    kind: ClaimKind,
    key: [:0]const u8,
    pool: ClaimPool,
    ui_group: ClaimUiGroup,
    label: []const u8,
};

/// Canonical 22 vehicle claim entries shared by DLL INI loader and panel UI/schema.
pub const VEHICLE_CLAIMS = [_]VehicleClaimDef{
    // Ground vehicles & cavalry
    .{ .kind = .heavy, .key = "heavy_tank", .pool = .armor, .ui_group = .ground, .label = "重型坦克" },
    .{ .kind = .landship, .key = "landship", .pool = .armor, .ui_group = .ground, .label = "巡航坦克" },
    .{ .kind = .light, .key = "light_tank", .pool = .armor, .ui_group = .ground, .label = "轻型坦克" },
    .{ .kind = .assault_tank, .key = "assault_tank", .pool = .armor, .ui_group = .ground, .label = "突击坦克 (圣沙蒙)" },
    .{ .kind = .artillery_truck, .key = "artillery_truck", .pool = .armor, .ui_group = .ground, .label = "火炮装甲车" },
    .{ .kind = .assault_truck, .key = "assault_truck", .pool = .armor, .ui_group = .ground, .label = "突击装甲车 (普季洛夫)" },
    .{ .kind = .armored_car, .key = "armored_car", .pool = .transport, .ui_group = .ground, .label = "侦察装甲车" },
    .{ .kind = .motorcycle, .key = "motorcycle", .pool = .transport, .ui_group = .ground, .label = "摩托车" },
    .{ .kind = .ground_transport, .key = "ground_transport", .pool = .transport, .ui_group = .ground, .label = "地面运输车" },
    .{ .kind = .horse, .key = "horse", .pool = .horse, .ui_group = .ground, .label = "战马 (骑兵)" },
    // Aircraft & airships
    .{ .kind = .fighter, .key = "fighter", .pool = .air, .ui_group = .air, .label = "战斗机" },
    .{ .kind = .attack_plane, .key = "attack_plane", .pool = .air, .ui_group = .air, .label = "攻击机" },
    .{ .kind = .bomber, .key = "bomber", .pool = .air, .ui_group = .air, .label = "轰炸机" },
    .{ .kind = .heavy_bomber, .key = "heavy_bomber", .pool = .air, .ui_group = .air, .label = "重型轰炸机" },
    .{ .kind = .coastal_airship, .key = "coastal_airship", .pool = .air, .ui_group = .air, .label = "C 级飞艇" },
    // Naval & behemoths
    .{ .kind = .torpedo_boat, .key = "torpedo_boat", .pool = .boat, .ui_group = .naval, .label = "鱼雷艇" },
    .{ .kind = .landing_craft, .key = "landing_craft", .pool = .boat, .ui_group = .naval, .label = "登陆艇" },
    .{ .kind = .destroyer, .key = "destroyer", .pool = .boat, .ui_group = .naval, .label = "驱逐舰" },
    .{ .kind = .behemoth, .key = "behemoth", .pool = .behemoth, .ui_group = .naval, .label = "战争巨兽" },
    // Stationary weapons
    .{ .kind = .mg, .key = "stationary_mg", .pool = .fixed, .ui_group = .fixed, .label = "固定重机枪" },
    .{ .kind = .aa, .key = "stationary_aa", .pool = .fixed, .ui_group = .fixed, .label = "固定防空炮" },
    .{ .kind = .gun, .key = "stationary_gun", .pool = .fixed, .ui_group = .fixed, .label = "野战炮 / 攻城榴弹炮" },
};

pub const CLAIM_COUNT: usize = VEHICLE_CLAIMS.len;

comptime {
    if (CLAIM_COUNT != CLAIM_KINDS - 1) {
        @compileError("VEHICLE_CLAIMS must cover every non-unknown ClaimKind exactly once");
    }
    var seen: [CLAIM_KINDS]bool = @splat(false);
    for (VEHICLE_CLAIMS) |entry| {
        const idx = @backingInt(entry.kind);
        if (idx == 0) @compileError("VEHICLE_CLAIMS cannot include .unknown");
        if (seen[idx]) @compileError("Duplicate ClaimKind in VEHICLE_CLAIMS");
        seen[idx] = true;
    }
}

test "protocol invariants" {
    try std.testing.expectEqual(@as(usize, 22), CLAIM_COUNT);
    try std.testing.expectEqual(@as(usize, 254), MAX_BOTS);
    try std.testing.expect(SHM_PANEL_SEND_TTL_MS < SHM_CMD_TTL_MS);
    try std.testing.expect(lookupKnownDll(V05_ALPHA_DLL) != null);
    try std.testing.expect(lookupKnownDll(V051_ALPHA_DLL) != null);
    try std.testing.expect(lookupKnownHost(V04_ALPHA_EXE) != null);
    try std.testing.expect(lookupKnownDll("0000") == null);
}
