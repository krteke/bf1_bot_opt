//! Offline AI driver vehicle claims and spawn-vacancy observation.

const std = @import("std");
const protocol = @import("protocol");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const state = @import("state.zig");
const Addr = mem.Addr;

pub const ClaimKind = protocol.ClaimKind;
pub const CLAIM_KINDS = protocol.CLAIM_KINDS;
pub const ClaimPool = protocol.ClaimPool;
pub const CLAIM_POOLS = protocol.CLAIM_POOLS;

pub const ClaimSpec = struct {
    key: ?[*:0]const w.WCHAR = null,
    pool: ClaimPool = .armor,
};

pub const claim_types: [CLAIM_KINDS]ClaimSpec = blk: {
    @setEvalBranchQuota(20000);
    var t: [CLAIM_KINDS]ClaimSpec = @splat(.{});
    for (protocol.VEHICLE_CLAIMS) |entry| {
        t[@backingInt(entry.kind)] = .{
            .key = std.unicode.utf8ToUtf16LeStringLiteral(entry.key),
            .pool = entry.pool,
        };
    }
    break :blk t;
};

pub var claim_percent: [CLAIM_KINDS]u32 = @splat(100);
pub var claim_active: bool = false;

pub fn classifyHull(model_z: [*:0]const u8, model_slice: []const u8, classifier: Addr) ClaimKind {
    if (model_slice.len == 0 or model_slice.len >= 0xC0) return .unknown;
    var lower: [0xC0]u8 = undefined;
    for (model_slice, 0..) |c, i| {
        lower[i] = std.ascii.toLower(c);
    }
    const low = lower[0..model_slice.len];
    const gp_idx = std.mem.find(u8, low, "gameplay/vehicles/") orelse return .unknown;
    if (gp_idx != 0 and low[gp_idx - 1] != '/') return .unknown;
    const path = low[gp_idx..];
    if (std.mem.find(u8, path, "wreck") != null or std.mem.find(u8, path, "/unlocks/") != null) return .unknown;

    const HullRule = struct { part: []const u8, kind: ClaimKind };
    const hulls = [_]HullRule{
        .{ .part = "ger_a7v", .kind = .heavy },
        .{ .part = "gbr_markv", .kind = .landship },
        .{ .part = "ft17", .kind = .light },
        .{ .part = "ft-17", .kind = .light },
        .{ .part = "chamond", .kind = .assault_tank },
        .{ .part = "schneider", .kind = .assault_tank },
        .{ .part = "putilov", .kind = .assault_truck },
        .{ .part = "piercearrow", .kind = .artillery_truck },
        .{ .part = "armoredtruck", .kind = .artillery_truck },
        .{ .part = "artillerytruck", .kind = .artillery_truck },
        .{ .part = "harleydavidson", .kind = .motorcycle },
        .{ .part = "harleydavidsson", .kind = .motorcycle },
        .{ .part = "nsu_1914", .kind = .motorcycle },
        .{ .part = "motorcycle", .kind = .motorcycle },
        .{ .part = "rollsroyce", .kind = .armored_car },
        .{ .part = "rolls_royce", .kind = .armored_car },
        .{ .part = "romfell", .kind = .armored_car },
        .{ .part = "ehrhardt", .kind = .armored_car },
        .{ .part = "fiat_terni", .kind = .armored_car },
        .{ .part = "armoredcar", .kind = .armored_car },
        .{ .part = "armouredcar", .kind = .armored_car },
        .{ .part = "benz_mgcarrier", .kind = .ground_transport },
        .{ .part = "dodgescoutcar", .kind = .ground_transport },
        .{ .part = "mercedes_37_95", .kind = .ground_transport },
        .{ .part = "halftrack", .kind = .ground_transport },
        .{ .part = "half_track", .kind = .ground_transport },
        .{ .part = "truck", .kind = .ground_transport },
        .{ .part = "ilyamuromets", .kind = .heavy_bomber },
        .{ .part = "gothagiv", .kind = .bomber },
        .{ .part = "airco_dh10", .kind = .bomber },
        .{ .part = "hansa_brandenburg_gi", .kind = .bomber },
        .{ .part = "caproni", .kind = .bomber },
        .{ .part = "bristol_f2b", .kind = .attack_plane },
        .{ .part = "halberstadt", .kind = .attack_plane },
        .{ .part = "salmson", .kind = .attack_plane },
        .{ .part = "rumpler", .kind = .attack_plane },
        .{ .part = "sopwithcamel", .kind = .fighter },
        .{ .part = "fokkerdr1", .kind = .fighter },
        .{ .part = "spad_", .kind = .fighter },
        .{ .part = "albatros_diii", .kind = .fighter },
        .{ .part = "/ita_mas/", .kind = .torpedo_boat },
        .{ .part = "torpedoboat", .kind = .torpedo_boat },
        .{ .part = "/gbr_y_lighter/", .kind = .landing_craft },
        .{ .part = "landingcraft", .kind = .landing_craft },
        .{ .part = "hms_lance", .kind = .destroyer },
        .{ .part = "destroyer", .kind = .destroyer },
        .{ .part = "astratorres", .kind = .coastal_airship },
        .{ .part = "coastalairship", .kind = .coastal_airship },
        .{ .part = "zeppelin", .kind = .behemoth },
        .{ .part = "armoredtrain", .kind = .behemoth },
        .{ .part = "armouredtrain", .kind = .behemoth },
        .{ .part = "armored_train", .kind = .behemoth },
        .{ .part = "armoured_train", .kind = .behemoth },
        .{ .part = "dreadnought", .kind = .behemoth },
        .{ .part = "ironduke", .kind = .behemoth },
        .{ .part = "iron_duke", .kind = .behemoth },
        .{ .part = "char2c", .kind = .behemoth },
        .{ .part = "char_2c", .kind = .behemoth },
        .{ .part = "airship", .kind = .behemoth },
        .{ .part = "/horse/", .kind = .horse },
    };
    for (hulls) |h| {
        if (std.mem.find(u8, path, h.part) != null) return h.kind;
    }
    if (state.isBl9(model_slice)) return .gun;

    const ClassifierFn = *const fn ([*:0]const u8) callconv(.c) u32;
    const f: ClassifierFn = @ptrFromInt(classifier);
    return switch (f(model_z)) {
        1 => .aa,
        2 => .gun,
        3 => .mg,
        else => .unknown,
    };
}

const CLAIM_CAPACITY: usize = 1024;

const ClaimResource = struct {
    entity: Addr = 0,
    seats: Addr = 0,
    team: u32 = 0,
    pool: u32 = 0,
    rank: u32 = 0,
    watch: bool = false,
    since: u64 = 0,
};

const ClaimRound = struct {
    world: Addr = 0,
    generation: u32 = 0,
    next: [3][CLAIM_POOLS][2]u32 = std.mem.zeroes([3][CLAIM_POOLS][2]u32),
    cursor: u32 = 0,
    used: u32 = 0,
    next_observe: u64 = 0,
    rows: [CLAIM_CAPACITY]ClaimResource = @splat(.{}),
};

var claim_round: ClaimRound = .{};
var claim_lock: w.SRWLOCK = .{};

pub fn claimVacancy(world: Addr, generation: u32, team: u32, pool: u32, entity: Addr, seats: Addr, since_out: ?*u64) u32 {
    const hash: usize = (entity >> 4) ^ (entity >> 17) ^ (seats >> 6) ^ (seats >> 23) ^ team;
    var rank: u32 = 100 - @as(u32, @intCast(hash % 100));
    w.AcquireSRWLockExclusive(&claim_lock);
    defer w.ReleaseSRWLockExclusive(&claim_lock);

    if (world != claim_round.world or generation != claim_round.generation) {
        claim_round = .{ .world = world, .generation = generation };
    }
    for (0..CLAIM_CAPACITY) |i| {
        const r = &claim_round.rows[(hash + i) & (CLAIM_CAPACITY - 1)];
        if (r.entity == 0) {
            r.* = .{ .entity = entity, .seats = seats, .team = team, .pool = pool };
            claim_round.used += 1;
        }
        if (r.entity != entity or r.seats != seats or r.team != team or r.pool != pool) continue;
        if (r.rank == 0) {
            const seat_idx: usize = if (seats != 0) 1 else 0;
            const next_ptr = &claim_round.next[team][pool][seat_idx];
            r.since = w.GetTickCount64();
            r.rank = 100 - (next_ptr.* * 61) % 100;
            next_ptr.* = (next_ptr.* + 1) % 100;
        }
        r.watch = true;
        if (since_out) |s| s.* = r.since;
        rank = r.rank;
        break;
    }
    return rank;
}

pub fn observeClaimWorld(now: u64, current: Addr, version: u32) void {
    if (!claim_active) return;
    var samples: [16]ClaimResource = undefined;
    var slots: [16]usize = undefined;
    var n: usize = 0;

    w.AcquireSRWLockExclusive(&claim_lock);
    if (claim_round.used == 0 or now < claim_round.next_observe) {
        w.ReleaseSRWLockExclusive(&claim_lock);
        return;
    }
    claim_round.next_observe = now + 200;
    const world = claim_round.world;
    const generation = claim_round.generation;
    var i: usize = 0;
    while (i < CLAIM_CAPACITY and n < 16) : (i += 1) {
        const slot: usize = claim_round.cursor & (CLAIM_CAPACITY - 1);
        claim_round.cursor +%= 1;
        if (claim_round.rows[slot].watch) {
            slots[n] = slot;
            samples[n] = claim_round.rows[slot];
            n += 1;
        }
    }
    w.ReleaseSRWLockExclusive(&claim_lock);

    if (n == 0 or generation != version or world != current) return;
    for (0..n) |idx| {
        const s = &samples[idx];
        var field: Addr = 0;
        var occupant: Addr = 0;
        var known = false;
        var used = false;
        if (s.seats != 0) {
            known = mem.spotRead(s.entity + 0x1C0, std.mem.asBytes(&field));
            if (known and field == s.seats) {
                const seat = mem.spotPtr(field);
                known = seat != 0 and mem.spotRead(seat + 0xA8, std.mem.asBytes(&occupant));
            }
            used = known and (field != s.seats or occupant != 0);
        } else {
            var enabled: u8 = 0;
            known = mem.spotRead(s.entity + 0x2BC, std.mem.asBytes(&enabled));
            if (known and enabled != 0) {
                known = mem.spotRead(s.entity + 0x328, std.mem.asBytes(&field)) and
                    (field == 0 or mem.spotRead(field, std.mem.asBytes(&occupant)));
            }
            used = known and (enabled == 0 or occupant != 0);
        }
        if (known and !used) continue;

        w.AcquireSRWLockExclusive(&claim_lock);
        const r = &claim_round.rows[slots[idx]];
        if (claim_round.world == world and claim_round.generation == generation and
            r.entity == s.entity and r.seats == s.seats and r.rank == s.rank)
        {
            r.watch = false;
            if (used) r.rank = 0;
        }
        w.ReleaseSRWLockExclusive(&claim_lock);
    }
}
