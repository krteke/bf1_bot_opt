//! Lock-free double-buffered RCU pointer maps and shared hot-path atomic state.
//!
//! All combat and physics hooks read exclusively from these `.bss` snapshots via
//! `.acquire` loads with zero `SRWLOCK`, zero heap allocation, and zero syscalls.

const std = @import("std");
const protocol = @import("protocol");
const w = @import("../../win32.zig");
const mem = @import("../../mem.zig");
const config = @import("config.zig");
const shadow = @import("shadow.zig");
const Addr = mem.Addr;

const RULEMAP_CAP: usize = 2048;
const BULLETMAP_CAP: usize = 1024;
const MOBILITY_MAP_CAP: usize = 1024;
const MAX_MOBILITY_REG: usize = 384;
const MAX_HEALTH_REG: usize = 256;

/// Fixed-capacity open-addressing hash table keyed by non-zero 64-bit pointer address.
pub fn AddrHashTable(comptime cap: usize, comptime Value: type) type {
    comptime std.debug.assert(std.math.isPowerOfTwo(cap));
    const mask: usize = cap - 1;
    const Slot = struct {
        key: Addr = 0,
        val: Value = undefined,
    };

    return struct {
        const Self = @This();
        slots: [cap]Slot = @splat(.{}),

        fn hashKey(k: Addr) usize {
            var x: u64 = k;
            x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
            x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
            return @intCast((x ^ (x >> 31)) & mask);
        }

        pub fn put(self: *Self, key: Addr, val: Value) void {
            if (key == 0) return;
            const start = hashKey(key);
            for (0..cap) |step| {
                const s = &self.slots[(start + step) & mask];
                if (s.key == 0 or s.key == key) {
                    s.* = .{ .key = key, .val = val };
                    return;
                }
            }
        }

        pub fn get(self: *const Self, key: Addr) ?Value {
            if (key == 0) return null;
            const h = hashKey(key);
            for (0..32) |step| {
                const s = &self.slots[(h + step) & mask];
                if (s.key == 0) break;
                if (s.key == key) return s.val;
            }
            return null;
        }

        pub fn getFirst(self: *const Self, key1: Addr, key2: Addr) ?Value {
            return self.get(key1) orelse self.get(key2);
        }
    };
}

/// Lock-free single-writer / multi-reader double buffer in `.bss`.
pub fn RcuBuffer(comptime T: type) type {
    return struct {
        const Self = @This();
        bufs: [2]T = .{ .{}, .{} },
        active: i32 = 0,

        pub inline fn read(self: *const Self) *const T {
            const idx: usize = @intCast(@atomicLoad(i32, &self.active, .acquire) & 1);
            return &self.bufs[idx];
        }

        pub fn beginWrite(self: *Self) struct { idx: usize, ptr: *T } {
            const next_idx: usize = @intCast((@atomicLoad(i32, &self.active, .monotonic) + 1) & 1);
            return .{ .idx = next_idx, .ptr = &self.bufs[next_idx] };
        }

        pub fn publish(self: *Self, idx: usize) void {
            @atomicStore(i32, &self.active, @intCast(idx), .release);
        }
    };
}

pub const RuleSnapshot = struct {
    fallback: protocol.CombatMults = .{},
    veh_dmg_h: f32 = 1.0,
    veh_dmg_b: f32 = 1.0,
    survival: protocol.SurvivalConfig = .{},
    table: AddrHashTable(RULEMAP_CAP, protocol.CombatMults) = .{},

    pub inline fn lookup(self: *const RuleSnapshot, key1: Addr, key2: Addr) protocol.CombatMults {
        return self.table.getFirst(key1, key2) orelse self.fallback;
    }
};

pub const BulletPair = struct {
    human: Addr = 0,
    bot: Addr = 0,
};

const MobilityRegEntry = struct {
    cpe: Addr = 0,
    mults: [3]f32 = .{ 1.0, 1.0, 1.0 },
    last_seen_ms: u64 = 0,
};

const HealthTrackEntry = struct {
    comp: Addr = 0,
    base_max: f32 = 0.0,
    applied_max: f32 = 0.0,
    is_client: bool = false,
    last_seen_ms: u64 = 0,
};

// ---- Shared Hot-Path State (in .bss) ----

pub var host_base: Addr = 0;
pub var active_mask: u32 = 0;
pub var cached_local_client_player: Addr = 0;
pub var mobility_has_weapon_rules: bool = false;

// Phase 3 & survival telemetry counters (relaxed atomics).
pub var p3_veh_hits: u32 = 0;
pub var p3_horse_hits: u32 = 0;
pub var p3_server_bullets: u32 = 0;
pub var p3_client_bullets: u32 = 0;
pub var p3_surv_blocks: u32 = 0;

var rule_rcu: RcuBuffer(RuleSnapshot) = .{};
var bullet_rcu: RcuBuffer(AddrHashTable(BULLETMAP_CAP, BulletPair)) = .{};
var mobility_lock: w.SRWLOCK = .{};
var mobility_reg: [MAX_MOBILITY_REG]MobilityRegEntry = @splat(.{});
var mobility_reg_count: usize = 0;
var mobility_rcu: RcuBuffer(AddrHashTable(MOBILITY_MAP_CAP, [3]f32)) = .{};
var health_lock: w.SRWLOCK = .{};
var health_reg: [MAX_HEALTH_REG]HealthTrackEntry = @splat(.{});
var health_reg_count: usize = 0;
var health_tracked_active: u32 = 0;

pub inline fn isDamageActive() bool {
    return (@atomicLoad(u32, &active_mask, .acquire) & config.ActiveBit.DAMAGE) != 0;
}

pub inline fn isSurvivalActive() bool {
    return (@atomicLoad(u32, &active_mask, .acquire) & config.ActiveBit.SURVIVAL) != 0;
}

pub inline fn isMaxHealthActive() bool {
    return (@atomicLoad(u32, &active_mask, .acquire) & config.ActiveBit.MAX_HEALTH) != 0;
}

pub inline fn hasTrackedHealth() bool {
    return @atomicLoad(u32, &health_tracked_active, .acquire) != 0;
}

pub inline fn survivalSnapshot() protocol.SurvivalConfig {
    return rule_rcu.read().survival;
}

pub inline fn isActive(bit: u32) bool {
    return (@atomicLoad(u32, &active_mask, .acquire) & bit) != 0;
}

pub fn initDefaults() void {
    rule_rcu.bufs[0] = .{};
    rule_rcu.bufs[1] = .{};
}

// ---- Hot-Path Lock-Free Lookups ----

pub inline fn ruleSnapshot() *const RuleSnapshot {
    return rule_rcu.read();
}

pub inline fn ruleLookup(key1: Addr, key2: Addr) protocol.CombatMults {
    return rule_rcu.read().lookup(key1, key2);
}

pub inline fn bulletLookup(unlock: Addr, orig_proj: Addr, is_human: bool) Addr {
    if (orig_proj == 0) return 0;
    const key1: Addr = if (unlock != 0) unlock ^ orig_proj else 0;
    const pair = bullet_rcu.read().getFirst(key1, orig_proj) orelse return 0;
    return if (is_human) pair.human else pair.bot;
}

pub inline fn mobilityLookup(cpe: Addr) ?[3]f32 {
    return mobility_rcu.read().get(cpe);
}

// ---- Cold-Path Rebuilds (Caller Holds `tuning_lock` for Rule/Bullet Maps) ----

pub fn rebuildRuleMap(cfg: *const config.TuningConfig, regs: []const config.WeaponReg) void {
    const slot = rule_rcu.beginWrite();
    slot.ptr.* = .{};
    if (cfg.enabled) {
        slot.ptr.fallback = cfg.global_combat;
        slot.ptr.veh_dmg_h = cfg.global_phase3.veh_dmg_h;
        slot.ptr.veh_dmg_b = cfg.global_phase3.veh_dmg_b;
        slot.ptr.survival = cfg.global_phase3.survival;
        for (regs) |*reg| {
            const cm = config.computeWeaponCombat(cfg, reg);
            slot.ptr.table.put(reg.unlock_asset, cm);
            slot.ptr.table.put(reg.sw_data, cm);
            slot.ptr.table.put(reg.expl, cm);
            slot.ptr.table.put(reg.alt_expl, cm);
            slot.ptr.table.put(reg.secondary_expl, cm);
        }
    }
    rule_rcu.publish(slot.idx);
}

pub fn rebuildBulletMap(cfg: *const config.TuningConfig, regs: []const config.WeaponReg) void {
    const slot = bullet_rcu.beginWrite();
    slot.ptr.* = .{};
    if (cfg.enabled) {
        for (regs) |*reg| {
            const owner_key: Addr = if (reg.unlock_asset != 0) reg.unlock_asset else reg.sw_data;
            for (reg.uniqueProjs()) |p| {
                if (p == 0) continue;
                const hb = shadow.resolveShadowBullet(p, owner_key, true);
                const bb = shadow.resolveShadowBullet(p, owner_key, false);
                if (hb != 0 or bb != 0) {
                    const pair: BulletPair = .{ .human = hb, .bot = bb };
                    if (reg.unlock_asset != 0) slot.ptr.put(reg.unlock_asset ^ p, pair);
                    slot.ptr.put(p, pair);
                }
            }
        }
    }
    bullet_rcu.publish(slot.idx);
}

fn publishMobilityMapLocked() void {
    const slot = mobility_rcu.beginWrite();
    slot.ptr.* = .{};
    for (mobility_reg[0..mobility_reg_count]) |*e| {
        if (e.cpe != 0) slot.ptr.put(e.cpe, e.mults);
    }
    mobility_rcu.publish(slot.idx);
}

pub fn clearMobilityMap() void {
    w.AcquireSRWLockExclusive(&mobility_lock);
    defer w.ReleaseSRWLockExclusive(&mobility_lock);
    mobility_reg_count = 0;
    publishMobilityMapLocked();
}

pub fn clearHealthTrack() void {
    w.AcquireSRWLockExclusive(&health_lock);
    defer w.ReleaseSRWLockExclusive(&health_lock);
    health_reg_count = 0;
    @atomicStore(u32, &health_tracked_active, 0, .release);
}

/// Tracks each live soldier `HealthComponent*`'s vanilla `base_max` without touching dead memory.
/// Returns the new `m_maxHealth` to write when a change/restore is needed, or `null` if already synced.
pub fn resolveHealthTarget(comp: Addr, cur_max: f32, mult: f32, is_client: bool) ?f32 {
    if (comp < 0x10000 or !std.math.isFinite(cur_max) or cur_max <= 0.0) return null;
    const now = w.GetTickCount64();
    w.AcquireSRWLockExclusive(&health_lock);
    defer w.ReleaseSRWLockExclusive(&health_lock);

    // Prune stale entries from despawned soldiers (unseen for >15s) so restored sessions drop to zero overhead.
    var k: usize = 0;
    var found: ?usize = null;
    while (k < health_reg_count) {
        const e = &health_reg[k];
        if (e.comp == comp and e.is_client == is_client) {
            found = k;
            k += 1;
        } else if (now -| e.last_seen_ms > 15_000) {
            health_reg_count -= 1;
            health_reg[k] = health_reg[health_reg_count];
            health_reg[health_reg_count] = .{};
        } else {
            k += 1;
        }
    }

    if (found) |i| {
        const e = &health_reg[i];
        e.last_seen_ms = now;
        // Detect entity-pool reuse or kit pickup (e.g. picking up an Elite kit):
        // if current m_maxHealth differs from what we last wrote, treat cur_max as the new vanilla base.
        if (@abs(cur_max - e.applied_max) > 0.5) {
            e.base_max = cur_max;
            e.applied_max = cur_max;
        }
        if (protocol.nearOne(mult)) {
            const base = e.base_max;
            health_reg_count -= 1;
            health_reg[i] = health_reg[health_reg_count];
            health_reg[health_reg_count] = .{};
            @atomicStore(u32, &health_tracked_active, @intCast(health_reg_count), .release);
            return if (@abs(cur_max - base) > 0.05) base else null;
        }
        const target = protocol.clampF32(e.base_max * mult, 1.0, 100000.0, e.base_max);
        @atomicStore(u32, &health_tracked_active, @intCast(health_reg_count), .release);
        if (@abs(cur_max - target) <= 0.05) {
            e.applied_max = cur_max;
            return null;
        }
        e.applied_max = target;
        return target;
    }

    @atomicStore(u32, &health_tracked_active, @intCast(health_reg_count), .release);
    if (protocol.nearOne(mult)) return null;

    const target = protocol.clampF32(cur_max * mult, 1.0, 100000.0, cur_max);
    if (@abs(cur_max - target) <= 0.05) return null;

    var slot: usize = undefined;
    if (health_reg_count < MAX_HEALTH_REG) {
        slot = health_reg_count;
        health_reg_count += 1;
    } else {
        slot = 0;
        for (1..health_reg_count) |j| {
            if (health_reg[j].last_seen_ms < health_reg[slot].last_seen_ms) slot = j;
        }
    }
    health_reg[slot] = .{
        .comp = comp,
        .base_max = cur_max,
        .applied_max = target,
        .is_client = is_client,
        .last_seen_ms = now,
    };
    @atomicStore(u32, &health_tracked_active, @intCast(health_reg_count), .release);
    return target;
}

inline fn multsApproxEql(a: [3]f32, b: [3]f32) bool {
    return @abs(a[0] - b[0]) < 1e-4 and @abs(a[1] - b[1]) < 1e-4 and @abs(a[2] - b[2]) < 1e-4;
}

inline fn multsIsIdentity(m: [3]f32) bool {
    return protocol.nearOne(m[0]) and protocol.nearOne(m[1]) and protocol.nearOne(m[2]);
}

pub fn setSoldierMobility(cpe: Addr, mults: [3]f32) void {
    if (cpe < 0x10000) return;
    // Lock-free fast path: already matches active map -> ~5 ns return.
    if (mobilityLookup(cpe)) |cur| {
        if (multsApproxEql(cur, mults)) return;
    } else if (multsIsIdentity(mults)) {
        return;
    }

    const now = w.GetTickCount64();
    w.AcquireSRWLockExclusive(&mobility_lock);
    defer w.ReleaseSRWLockExclusive(&mobility_lock);

    const is_ident = multsIsIdentity(mults);
    var i: usize = 0;
    while (i < mobility_reg_count) {
        if (mobility_reg[i].cpe == cpe) {
            if (is_ident) {
                mobility_reg_count -= 1;
                mobility_reg[i] = mobility_reg[mobility_reg_count];
                mobility_reg[mobility_reg_count] = .{};
            } else {
                mobility_reg[i].mults = mults;
                mobility_reg[i].last_seen_ms = now;
            }
            publishMobilityMapLocked();
            return;
        }
        i += 1;
    }
    if (is_ident) return;

    if (mobility_reg_count < MAX_MOBILITY_REG) {
        mobility_reg[mobility_reg_count] = .{ .cpe = cpe, .mults = mults, .last_seen_ms = now };
        mobility_reg_count += 1;
    } else {
        var oldest: usize = 0;
        for (1..mobility_reg_count) |j| {
            if (mobility_reg[j].last_seen_ms < mobility_reg[oldest].last_seen_ms) oldest = j;
        }
        mobility_reg[oldest] = .{ .cpe = cpe, .mults = mults, .last_seen_ms = now };
    }
    publishMobilityMapLocked();
}

// ---- Host Unit Tests ----

test "AddrHashTable and RcuBuffer put, getFirst, overwrite, and flip" {
    var rcu: RcuBuffer(AddrHashTable(64, u32)) = .{};
    try std.testing.expectEqual(@as(?u32, null), rcu.read().get(0x1000));

    const s1 = rcu.beginWrite();
    s1.ptr.* = .{};
    s1.ptr.put(0, 999); // zero key ignored
    s1.ptr.put(0x1000, 10);
    s1.ptr.put(0x2000, 20);
    s1.ptr.put(0x1000, 11); // overwrite existing
    rcu.publish(s1.idx);

    const view1 = rcu.read();
    try std.testing.expectEqual(@as(?u32, null), view1.get(0));
    try std.testing.expectEqual(@as(?u32, 11), view1.get(0x1000));
    try std.testing.expectEqual(@as(?u32, 11), view1.getFirst(0x1000, 0x2000));
    try std.testing.expectEqual(@as(?u32, 20), view1.getFirst(0x9999, 0x2000));
    try std.testing.expectEqual(@as(?u32, null), view1.getFirst(0x9999, 0x8888));

    // Second flip replaces entire snapshot atomically.
    const s2 = rcu.beginWrite();
    s2.ptr.* = .{};
    s2.ptr.put(0x3000, 30);
    rcu.publish(s2.idx);

    const view2 = rcu.read();
    try std.testing.expectEqual(@as(?u32, null), view2.get(0x1000));
    try std.testing.expectEqual(@as(?u32, 30), view2.get(0x3000));
}
