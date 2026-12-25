//! Phase 2 Shadow Copy Manager & Live `WeaponFiring` State Synchronizer
//! for `bf1_no_drm.exe` (build 5161504).
//!
//! Provides 100% Human vs Bot isolation for weapon-handling parameters
//! (`rof`, `mag`, `reload`, `overheat`, `recoil`, `spread`) and matching
//! `WeaponFiringData` / `FiringFunctionData` / `GunSwayData` TypeInfo field rules
//! by cloning per-side `WeaponFiringData` + `FiringFunctionData` + `GunSwayData`
//! (plus their 3 small prefixed arrays) into a stable `VirtualAlloc` pool and
//! rebinding live `WeaponFiring*` / `GunSway*` instances on both Server and Client.
//!
//! Verified 5161504 invariants (see `docs/BF1_5161504_OFFSETS.md`):
//! - `WeaponFiring` (`vtable 0x2dfbcc8`, `~WeaponFiring 0x1ad88d0`):
//!   - `+0x130` `WeaponFiringData*` (non-owning; never released in dtor)
//!   - `+0x138` `AmmoConfigData*` (`&PrimaryFire->Ammo`, non-owning)
//!   - `+0x148` `GunSway*` (`vtable 0x2c7c878`)
//!   - `+0x1D0` cached `Ammo.AutoReplenishDelay`
//!   - `+0x1F4` cached `m_fireInterval` (`60.0 / RateOfFire`, or `1.0`)
//!   - `+0x1F8` cached `m_burstFireInterval` (`60.0 / RateOfFireForBurst`, or `1.0`)
//!   - `+0x220` `i32 m_projectilesLoaded`
//!   - `+0x224` `i32 m_projectilesInMagazines`
//!   - `+0x248` `i32 m_ammoOverride` (`-1` when unset)
//!   - `+0x278` `WeaponModifier*` (`+0x80` -> `WeaponMagazineModifier*`: `+0x18 cap`, `+0x1C mags`)
//!   - `+0x2A4..+0x2B8` cached `OverHeat` scalars (`HeatPerBullet`, `HeatDropPerSecond`,
//!     `OverHeatPenaltyTime`, `OverHeatThreshold`, `OverHeatDropDelay`)
//! - `GunSway` (`vtable 0x2c7c878`, `~GunSway 0x1417b00`):
//!   - `+0x08` `GunSwayData*` (non-owning; never released in dtor)
//!   - `+0x110` `GunSwayData*` (embedded sub-state pointer, non-owning)
//! - Network-ghosted `ProjectileEntityData` / `ExplosionEntityData` are NEVER cloned;
//!   cloned `FiringFunctionData` keeps original pointers at `+0xD8/+0xE0/+0xE8`.

const std = @import("std");
const protocol = @import("protocol");
const w = @import("../../win32.zig");
const mem = @import("../../mem.zig");
const reflect = @import("reflect.zig");
const Addr = mem.Addr;

pub const WF_VTABLE_RVA: Addr = 0x2dfbcc8;
pub const GUNSWAY_VTABLE_RVA: Addr = 0x2c7c878;

pub const MAX_SHADOW_ENTRIES: usize = 96;
pub const MAX_BULLET_SHADOW_ENTRIES: usize = 96;
pub const MAX_BINDINGS: usize = 512;

pub const WFD_BUF_SIZE: usize = 0x80; // stock WeaponFiringData = 0x60
pub const FFD_BUF_SIZE: usize = 0x300; // stock FiringFunctionData = 0x2C0
pub const SWAY_BUF_SIZE: usize = 0x440; // stock GunSwayData = 0x3F0
pub const BULLET_BUF_SIZE: usize = 0x200; // stock BulletEntityData = 0x190
pub const MAX_RELOAD_ELEMS: usize = 16; // ReloadInfo stride 0x30
pub const MAX_DISP_ELEMS: usize = 64; // GunSwayDispersionData stride 0x18
pub const MAX_REC_ELEMS: usize = 32; // GunSwayRecoilData stride 0x18

const SHADOW_SENTINEL_REFCNT: u32 = 0x1000_0000;

/// Frostbite prefixed array storage: `*(u32*)(dataAddr() - 4) == count`.
pub fn PrefixedArray(comptime elem_size: usize, comptime max_elems: usize) type {
    return extern struct {
        _pad: [12]u8 = @splat(0),
        count: u32 = 0,
        data: [max_elems * elem_size]u8 align(16) = @splat(0),

        comptime {
            if (@offsetOf(@This(), "data") - @offsetOf(@This(), "count") != 4) {
                @compileError("PrefixedArray count must immediately precede data by 4 bytes");
            }
        }

        pub inline fn dataAddr(self: *const @This()) Addr {
            return @intFromPtr(&self.data[0]);
        }
    };
}

/// Self-contained cloned DataContainer bundle for one side (Human OR Bot) of one weapon.
pub const ShadowBundle = extern struct {
    wfd: [WFD_BUF_SIZE]u8 align(16) = @splat(0),
    ffd: [FFD_BUF_SIZE]u8 align(16) = @splat(0),
    sway: [SWAY_BUF_SIZE]u8 align(16) = @splat(0),
    reload_arr: PrefixedArray(0x30, MAX_RELOAD_ELEMS) = .{},
    disp_arr: PrefixedArray(0x18, MAX_DISP_ELEMS) = .{},
    rec_arr: PrefixedArray(0x18, MAX_REC_ELEMS) = .{},

    wfd_size: u16 = 0,
    ffd_size: u16 = 0,
    sway_size: u16 = 0,
    flags: u16 = 0,

    pub const FLAG_ACTIVE: u16 = 1 << 0;
    pub const FLAG_HAS_SWAY: u16 = 1 << 1;
    pub const FLAG_HAS_RELOAD_ARR: u16 = 1 << 2;
    pub const FLAG_HAS_DISP_ARR: u16 = 1 << 3;
    pub const FLAG_HAS_REC_ARR: u16 = 1 << 4;

    pub inline fn isActive(self: *const ShadowBundle) bool {
        return (self.flags & FLAG_ACTIVE) != 0;
    }

    pub inline fn hasSway(self: *const ShadowBundle) bool {
        return (self.flags & FLAG_HAS_SWAY) != 0;
    }

    pub inline fn wfdAddr(self: *const ShadowBundle) Addr {
        return @intFromPtr(&self.wfd[0]);
    }

    pub inline fn ffdAddr(self: *const ShadowBundle) Addr {
        return @intFromPtr(&self.ffd[0]);
    }

    pub inline fn swayAddr(self: *const ShadowBundle) Addr {
        return @intFromPtr(&self.sway[0]);
    }

    /// Relocates internal pointers (`PrimaryFire`, `WeaponSway`, `ReloadInfoArray`, `Dispersion`,
    /// `Recoil`) and stamps high sentinel `m_refCnt` values so engine `Release()` can never free.
    /// `target_base` is the destination `ShadowBundle` address (allows staging in a scratch buffer
    /// while targeting an already-live bundle in place without transient pointer tearing).
    pub fn relocateInternalPointers(self: *ShadowBundle, target_base: *const ShadowBundle) void {
        const wfd_dst = target_base.wfdAddr();
        const ffd_dst = target_base.ffdAddr();
        const sway_dst = target_base.swayAddr();
        _ = wfd_dst;

        std.mem.writeInt(u32, self.wfd[0x08..0x0C], SHADOW_SENTINEL_REFCNT, .little);
        std.mem.writeInt(u32, self.ffd[0x08..0x0C], SHADOW_SENTINEL_REFCNT, .little);
        std.mem.writeInt(Addr, self.wfd[0x10..0x18], ffd_dst, .little);

        if ((self.flags & FLAG_HAS_RELOAD_ARR) != 0) {
            std.mem.writeInt(Addr, self.ffd[0x250..0x258], target_base.reload_arr.dataAddr(), .little);
        }
        if ((self.flags & FLAG_HAS_SWAY) != 0) {
            std.mem.writeInt(u32, self.sway[0x08..0x0C], SHADOW_SENTINEL_REFCNT, .little);
            std.mem.writeInt(Addr, self.wfd[0x38..0x40], sway_dst, .little);
            if ((self.flags & FLAG_HAS_DISP_ARR) != 0) {
                std.mem.writeInt(Addr, self.sway[0x10..0x18], target_base.disp_arr.dataAddr(), .little);
            }
            if ((self.flags & FLAG_HAS_REC_ARR) != 0) {
                std.mem.writeInt(Addr, self.sway[0x18..0x20], target_base.rec_arr.dataAddr(), .little);
            }
        }
    }
};

pub const ShadowEntry = struct {
    orig_wfd: Addr = 0,
    orig_ffd: Addr = 0,
    orig_sway: Addr = 0,
    human_slot: u16 = NONE_SLOT,
    bot_slot: u16 = NONE_SLOT,

    pub const NONE_SLOT: u16 = std.math.maxInt(u16);
};

/// Phase 3 isolated `BulletEntityData` clone for per-side `Gravity (+0x140)` / `Drag (+0x144)`
/// bound once per bullet instance at spawn/init (never mutates network-ghosted `FiringFunctionData+0xE0`).
pub const ShadowBulletBundle = extern struct {
    data: [BULLET_BUF_SIZE]u8 align(16) = @splat(0),
    size: u16 = 0,
    flags: u16 = 0,
    _pad: [12]u8 = @splat(0),

    pub const FLAG_ACTIVE: u16 = 1 << 0;

    pub inline fn isActive(self: *const ShadowBulletBundle) bool {
        return (self.flags & FLAG_ACTIVE) != 0;
    }

    pub inline fn dataAddr(self: *const ShadowBulletBundle) Addr {
        return @intFromPtr(&self.data[0]);
    }

    /// Stamps sentinel `m_refCnt` and writes scaled `Gravity (+0x140)` & `Drag (+0x144)`.
    pub fn applyBallistics(
        self: *ShadowBulletBundle,
        orig_grav: f32,
        orig_drag: f32,
        grav_mult: f32,
        drag_mult: f32,
    ) void {
        std.mem.writeInt(u32, self.data[0x08..0x0C], SHADOW_SENTINEL_REFCNT, .little);
        if (std.math.isFinite(orig_grav) and std.math.isFinite(grav_mult)) {
            const g = orig_grav * grav_mult;
            if (std.math.isFinite(g)) @memcpy(self.data[0x140..0x144], std.mem.asBytes(&g));
        }
        if (std.math.isFinite(orig_drag) and std.math.isFinite(drag_mult)) {
            const d = orig_drag * drag_mult;
            if (std.math.isFinite(d)) @memcpy(self.data[0x144..0x148], std.mem.asBytes(&d));
        }
    }
};

pub const ShadowBulletEntry = struct {
    orig_proj: Addr = 0,
    owner_key: Addr = 0,
    human_slot: u16 = ShadowEntry.NONE_SLOT,
    bot_slot: u16 = ShadowEntry.NONE_SLOT,
};

pub const WeaponBinding = struct {
    wf: Addr = 0,
    sw_data: Addr = 0,
    orig_wfd: Addr = 0,
    orig_ffd: Addr = 0,
    orig_sway: Addr = 0,
    is_human: bool = false,
    bound_shadow: bool = false,
    applied_ver: i32 = -1,
    last_mag_cap: i32 = -1,
    last_num_mags: i32 = -1,
    last_seen_ms: u64 = 0,
};

pub const TargetData = struct {
    wfd: Addr,
    ffd: Addr,
    sway: Addr,
    is_shadow: bool,
};

pub const AmmoRefresh = struct {
    loaded: i32,
    reserve: i32,
    changed: bool,
};

/// Pure-logic live ammo rescaling when `MagazineCapacity` / `NumberOfMagazines` changes.
/// - No-op when capacity & magazine count are unchanged (never refills fired rounds on periodic scans).
/// - Scales loaded & reserve proportionally on increase, preserving +1 chambered round when full.
/// - Clamps loaded & reserve down on decrease / restore to stock.
/// - Leaves negative (infinite-ammo sentinel `-1`) values untouched.
pub fn computeScaledAmmo(
    cur_loaded: i32,
    cur_reserve: i32,
    old_cap: i32,
    new_cap: i32,
    old_mags: i32,
    new_mags: i32,
) AmmoRefresh {
    if (old_cap <= 0 or new_cap <= 0) {
        return .{ .loaded = cur_loaded, .reserve = cur_reserve, .changed = false };
    }
    if (old_cap == new_cap and old_mags == new_mags) {
        return .{ .loaded = cur_loaded, .reserve = cur_reserve, .changed = false };
    }

    var out_loaded = cur_loaded;
    if (old_cap != new_cap and cur_loaded > 0) {
        if (new_cap > old_cap) {
            if (cur_loaded >= old_cap) {
                const chamber_bonus: i64 = @min(@as(i64, 1), @as(i64, cur_loaded) - @as(i64, old_cap));
                const next_i64: i64 = @min(@as(i64, 1_000_000), @as(i64, new_cap) + chamber_bonus);
                out_loaded = @intCast(next_i64);
            } else {
                const scaled_f = @ceil(@as(f64, @floatFromInt(cur_loaded)) * @as(f64, @floatFromInt(new_cap)) / @as(f64, @floatFromInt(old_cap)));
                const clamped_f = @max(1.0, @min(@as(f64, @floatFromInt(new_cap)), scaled_f));
                out_loaded = @intFromFloat(clamped_f);
            }
        } else {
            if (cur_loaded > new_cap) {
                out_loaded = new_cap;
            }
        }
    }

    var out_reserve = cur_reserve;
    if (cur_reserve >= 0 and old_mags >= 0 and new_mags >= 0) {
        const old_max: i64 = @as(i64, old_cap) * @as(i64, old_mags);
        const new_max: i64 = @min(@as(i64, 1_000_000), @as(i64, new_cap) * @as(i64, new_mags));
        if (old_max > 0 and cur_reserve > 0) {
            if (new_max > old_max) {
                const scaled_f = @ceil(@as(f64, @floatFromInt(cur_reserve)) * @as(f64, @floatFromInt(new_max)) / @as(f64, @floatFromInt(old_max)));
                const clamped_f = @max(0.0, @min(@as(f64, @floatFromInt(new_max)), scaled_f));
                out_reserve = @intFromFloat(clamped_f);
            } else if (@as(i64, cur_reserve) > new_max) {
                out_reserve = @intCast(new_max);
            }
        } else if (@as(i64, cur_reserve) > new_max) {
            out_reserve = @intCast(new_max);
        }
    }

    return .{
        .loaded = out_loaded,
        .reserve = out_reserve,
        .changed = (out_loaded != cur_loaded) or (out_reserve != cur_reserve),
    };
}

// ---- VirtualAlloc Pool & Live State (Protected by Caller's `tuning_lock`) ----

const POOL_CAPACITY: usize = MAX_SHADOW_ENTRIES * 2; // 192 bundles (~940 KiB, allocated lazily on demand)
const POOL_BYTES: usize = POOL_CAPACITY * @sizeOf(ShadowBundle);

var pool_base: ?[*]ShadowBundle = null;
var pool_used: usize = 0;

var entries: [MAX_SHADOW_ENTRIES]ShadowEntry = @splat(.{});
var entry_count: usize = 0;

var bindings: [MAX_BINDINGS]WeaponBinding = @splat(.{});
var binding_count: usize = 0;

// Scratch buffer kept in lazy VirtualAlloc (1 bundle, never on stack).
var scratch_bundle: ?*ShadowBundle = null;

// Phase 3 VirtualAlloc pool for cloned BulletEntityData (never VirtualFree'd across map resets).
const BULLET_POOL_CAPACITY: usize = MAX_BULLET_SHADOW_ENTRIES * 2;
const BULLET_POOL_BYTES: usize = BULLET_POOL_CAPACITY * @sizeOf(ShadowBulletBundle);

var bullet_pool_base: ?[*]ShadowBulletBundle = null;
var bullet_pool_used: usize = 0;
var bullet_entries: [MAX_BULLET_SHADOW_ENTRIES]ShadowBulletEntry = @splat(.{});
var bullet_entry_count: usize = 0;
var scratch_bullet: ?*ShadowBulletBundle = null;

fn ensureBulletPool() bool {
    if (bullet_pool_base != null and scratch_bullet != null) return true;
    const total = BULLET_POOL_BYTES + @sizeOf(ShadowBulletBundle);
    const raw = w.VirtualAlloc(null, total, w.MEM_RESERVE | w.MEM_COMMIT, w.PAGE_READWRITE) orelse return false;
    const base_ptr: [*]ShadowBulletBundle = @ptrCast(@alignCast(raw));
    bullet_pool_base = base_ptr;
    scratch_bullet = &base_ptr[BULLET_POOL_CAPACITY];
    bullet_pool_used = 0;
    return true;
}

pub fn activeShadowBulletCount() u32 {
    var n: u32 = 0;
    for (bullet_entries[0..bullet_entry_count]) |*e| {
        if (e.human_slot != ShadowEntry.NONE_SLOT) n += 1;
        if (e.bot_slot != ShadowEntry.NONE_SLOT) n += 1;
    }
    return n;
}

pub fn isKnownShadowBullet(addr: Addr) bool {
    const base = bullet_pool_base orelse return false;
    const start = @intFromPtr(base);
    return addr >= start and addr < start + BULLET_POOL_BYTES;
}

fn findBulletEntry(orig_proj: Addr, owner_key: Addr) ?*ShadowBulletEntry {
    if (orig_proj == 0) return null;
    for (bullet_entries[0..bullet_entry_count]) |*e| {
        if (e.orig_proj == orig_proj and e.owner_key == owner_key) return e;
    }
    return null;
}

fn getOrCreateBulletEntry(orig_proj: Addr, owner_key: Addr) ?*ShadowBulletEntry {
    if (orig_proj == 0) return null;
    if (findBulletEntry(orig_proj, owner_key)) |e| return e;
    if (bullet_entry_count >= MAX_BULLET_SHADOW_ENTRIES) return null;
    const e = &bullet_entries[bullet_entry_count];
    e.* = .{ .orig_proj = orig_proj, .owner_key = owner_key };
    bullet_entry_count += 1;
    return e;
}

fn allocOrGetBulletSlot(slot_ref: *u16) ?*ShadowBulletBundle {
    if (!ensureBulletPool()) return null;
    const base = bullet_pool_base.?;
    if (slot_ref.* != ShadowEntry.NONE_SLOT and slot_ref.* < BULLET_POOL_CAPACITY) {
        return &base[slot_ref.*];
    }
    if (bullet_pool_used >= BULLET_POOL_CAPACITY) return null;
    const idx = bullet_pool_used;
    bullet_pool_used += 1;
    slot_ref.* = @intCast(idx);
    base[idx] = .{};
    return &base[idx];
}

/// Clones `orig_proj` (`BulletEntityData`) into the persistent pool for one side (`is_human`),
/// preserving any live non-gravity/drag field rules while scaling `Gravity (+0x140)` and
/// `Drag (+0x144)` cleanly from their original vanilla values.
pub fn populateShadowBullet(
    orig_proj: Addr,
    owner_key: Addr,
    grav_mult: f32,
    drag_mult: f32,
    is_human: bool,
) ?Addr {
    if (orig_proj == 0 or isKnownShadowBullet(orig_proj)) return null;
    if (!ensureBulletPool()) return null;

    const proj_sz = reflect.getObjectTotalSize(orig_proj) orelse 0x190;
    if (proj_sz < 0x148 or proj_sz > BULLET_BUF_SIZE) return null;

    const orig_grav = reflect.readOrigFloatAddr(orig_proj + 0x140) orelse return null;
    const orig_drag = reflect.readOrigFloatAddr(orig_proj + 0x144) orelse return null;

    const entry = getOrCreateBulletEntry(orig_proj, owner_key) orelse return null;
    const slot_ref = if (is_human) &entry.human_slot else &entry.bot_slot;
    const dst = allocOrGetBulletSlot(slot_ref) orelse return null;
    const tmp = scratch_bullet.?;
    tmp.* = .{};

    if (!mem.spotRead(orig_proj, tmp.data[0..proj_sz])) return null;
    tmp.size = proj_sz;
    tmp.flags = ShadowBulletBundle.FLAG_ACTIVE;
    tmp.applyBallistics(orig_grav, orig_drag, grav_mult, drag_mult);

    @memcpy(dst.data[0..proj_sz], tmp.data[0..proj_sz]);
    dst.size = tmp.size;
    dst.flags = tmp.flags;
    return dst.dataAddr();
}

pub fn deactivateShadowBulletSide(orig_proj: Addr, owner_key: Addr, is_human: bool) void {
    const e = findBulletEntry(orig_proj, owner_key) orelse return;
    const slot_ref = if (is_human) &e.human_slot else &e.bot_slot;
    if (slot_ref.* != ShadowEntry.NONE_SLOT and bullet_pool_base != null) {
        bullet_pool_base.?[slot_ref.*].flags &= ~ShadowBulletBundle.FLAG_ACTIVE;
    }
    slot_ref.* = ShadowEntry.NONE_SLOT;
}

pub fn deactivateAllBulletShadows() void {
    if (bullet_pool_base) |base| {
        for (bullet_entries[0..bullet_entry_count]) |*e| {
            if (e.human_slot != ShadowEntry.NONE_SLOT and e.human_slot < BULLET_POOL_CAPACITY) {
                base[e.human_slot].flags &= ~ShadowBulletBundle.FLAG_ACTIVE;
            }
            if (e.bot_slot != ShadowEntry.NONE_SLOT and e.bot_slot < BULLET_POOL_CAPACITY) {
                base[e.bot_slot].flags &= ~ShadowBulletBundle.FLAG_ACTIVE;
            }
        }
    }
    bullet_entry_count = 0;
}

pub fn resolveShadowBullet(orig_proj: Addr, owner_key: Addr, is_human: bool) Addr {
    const e = findBulletEntry(orig_proj, owner_key) orelse return 0;
    const slot = if (is_human) e.human_slot else e.bot_slot;
    if (slot != ShadowEntry.NONE_SLOT and bullet_pool_base != null) {
        const b = &bullet_pool_base.?[slot];
        if (b.isActive()) return b.dataAddr();
    }
    return 0;
}

fn ensurePool() bool {
    if (pool_base != null and scratch_bundle != null) return true;
    const total = POOL_BYTES + @sizeOf(ShadowBundle);
    const raw = w.VirtualAlloc(null, total, w.MEM_RESERVE | w.MEM_COMMIT, w.PAGE_READWRITE) orelse return false;
    const base_ptr: [*]ShadowBundle = @ptrCast(@alignCast(raw));
    pool_base = base_ptr;
    scratch_bundle = &base_ptr[POOL_CAPACITY];
    pool_used = 0;
    return true;
}

pub fn activeShadowCount() u32 {
    var n: u32 = 0;
    for (entries[0..entry_count]) |*e| {
        if (e.human_slot != ShadowEntry.NONE_SLOT) n += 1;
        if (e.bot_slot != ShadowEntry.NONE_SLOT) n += 1;
    }
    return n;
}

pub fn activeBindingCount() u32 {
    return @intCast(binding_count);
}

fn findEntry(orig_wfd: Addr) ?*ShadowEntry {
    if (orig_wfd == 0) return null;
    for (entries[0..entry_count]) |*e| {
        if (e.orig_wfd == orig_wfd) return e;
    }
    return null;
}

fn getOrCreateEntry(orig_wfd: Addr, orig_ffd: Addr, orig_sway: Addr) ?*ShadowEntry {
    if (orig_wfd == 0 or orig_ffd == 0) return null;
    if (findEntry(orig_wfd)) |e| {
        if (e.orig_ffd == 0) e.orig_ffd = orig_ffd;
        if (e.orig_sway == 0 and orig_sway != 0) e.orig_sway = orig_sway;
        return e;
    }
    if (entry_count >= MAX_SHADOW_ENTRIES) return null;
    const e = &entries[entry_count];
    e.* = .{
        .orig_wfd = orig_wfd,
        .orig_ffd = orig_ffd,
        .orig_sway = orig_sway,
    };
    entry_count += 1;
    return e;
}

fn allocOrGetSlot(slot_ref: *u16) ?*ShadowBundle {
    if (!ensurePool()) return null;
    const base = pool_base.?;
    if (slot_ref.* != ShadowEntry.NONE_SLOT and slot_ref.* < POOL_CAPACITY) {
        return &base[slot_ref.*];
    }
    if (pool_used >= POOL_CAPACITY) return null;
    const idx = pool_used;
    pool_used += 1;
    slot_ref.* = @intCast(idx);
    base[idx] = .{};
    return &base[idx];
}

pub fn isKnownShadowWfd(addr: Addr) bool {
    const base = pool_base orelse return false;
    const start = @intFromPtr(base);
    return addr >= start and addr < start + POOL_BYTES;
}

pub fn isKnownShadowSway(addr: Addr) bool {
    return isKnownShadowWfd(addr);
}

/// Resolves the live `WeaponFiringData` / `FiringFunctionData` / `GunSwayData` target for a
/// specific weapon and side (`is_human`), falling back to stock pointers if no shadow exists.
pub fn resolveTarget(orig_wfd: Addr, orig_ffd: Addr, orig_sway: Addr, is_human: bool) TargetData {
    if (findEntry(orig_wfd)) |e| {
        const slot = if (is_human) e.human_slot else e.bot_slot;
        if (slot != ShadowEntry.NONE_SLOT and pool_base != null) {
            const b = &pool_base.?[slot];
            if (b.isActive()) {
                return .{
                    .wfd = b.wfdAddr(),
                    .ffd = b.ffdAddr(),
                    .sway = if (b.hasSway()) b.swayAddr() else orig_sway,
                    .is_shadow = true,
                };
            }
        }
    }
    return .{
        .wfd = orig_wfd,
        .ffd = orig_ffd,
        .sway = orig_sway,
        .is_shadow = false,
    };
}

/// Copies a live vanilla DataContainer into `dst`, replacing any bytes previously modified in
/// `reflect.snapshots` with their true vanilla bytes so shadows never double-multiply.
fn copyVanillaBytes(src_addr: Addr, dst: []u8) bool {
    if (!mem.spotRead(src_addr, dst)) return false;
    // Overlay any backed-up original bytes in case shared EBX was touched earlier in this map.
    if (reflect.snapshots.dirty_count == 0) return true;
    const end_addr = src_addr + dst.len;
    for (&reflect.snapshots.entries) |*e| {
        if (!e.used or !e.dirty or e.size == 0) continue;
        if (e.addr >= src_addr and e.addr + e.size <= end_addr) {
            const off: usize = e.addr - src_addr;
            @memcpy(dst[off .. off + e.size], e.orig[0..e.size]);
        }
    }
    return true;
}

/// Clones vanilla `orig_wfd` / `orig_ffd` / `orig_sway` (and their 3 small prefixed arrays) into
/// `target_bundle` via the scratch buffer so live readers never observe torn internal pointers.
/// Returns `true` if cloning succeeded; caller then applies multipliers/field rules directly onto
/// `target_bundle` using `patchPathDirect` / `patchFloatAddrDirect`.
pub fn populateShadowFromVanilla(
    orig_wfd: Addr,
    orig_ffd: Addr,
    orig_sway: Addr,
    is_human: bool,
) ?*ShadowBundle {
    if (orig_wfd == 0 or orig_ffd == 0) return null;
    if (!ensurePool()) return null;

    const wfd_sz = reflect.getObjectTotalSize(orig_wfd) orelse 0x60;
    const ffd_sz = reflect.getObjectTotalSize(orig_ffd) orelse 0x2C0;
    if (wfd_sz < 0x40 or wfd_sz > WFD_BUF_SIZE or ffd_sz < 0x280 or ffd_sz > FFD_BUF_SIZE) {
        return null;
    }

    var sway_sz: u16 = 0;
    var clone_sway = false;
    if (orig_sway != 0) {
        if (reflect.getObjectTotalSize(orig_sway)) |ssz| {
            if (ssz >= 0x3E0 and ssz <= SWAY_BUF_SIZE) {
                sway_sz = ssz;
                clone_sway = true;
            }
        }
    }

    const entry = getOrCreateEntry(orig_wfd, orig_ffd, orig_sway) orelse return null;
    const slot_ref = if (is_human) &entry.human_slot else &entry.bot_slot;
    const dst = allocOrGetSlot(slot_ref) orelse return null;
    const tmp = scratch_bundle.?;
    tmp.* = .{};

    if (!copyVanillaBytes(orig_wfd, tmp.wfd[0..wfd_sz])) return null;
    if (!copyVanillaBytes(orig_ffd, tmp.ffd[0..ffd_sz])) return null;

    tmp.wfd_size = wfd_sz;
    tmp.ffd_size = ffd_sz;
    var flags: u16 = ShadowBundle.FLAG_ACTIVE;

    // Deep-copy ReloadInfoArray (ffd + 0x250, stride 0x30)
    const rarr = mem.spotPtr(orig_ffd + 0x250);
    if (mem.spotPrefixedCount(rarr, 1, MAX_RELOAD_ELEMS)) |rcnt| {
        const rbytes: usize = @as(usize, rcnt) * 0x30;
        if (copyVanillaBytes(rarr, tmp.reload_arr.data[0..rbytes])) {
            tmp.reload_arr.count = rcnt;
            flags |= ShadowBundle.FLAG_HAS_RELOAD_ARR;
        }
    }

    if (clone_sway and copyVanillaBytes(orig_sway, tmp.sway[0..sway_sz])) {
        tmp.sway_size = sway_sz;
        flags |= ShadowBundle.FLAG_HAS_SWAY;

        const darr = mem.spotPtr(orig_sway + 0x10);
        if (mem.spotPrefixedCount(darr, 1, MAX_DISP_ELEMS)) |dcnt| {
            const dbytes: usize = @as(usize, dcnt) * 0x18;
            if (copyVanillaBytes(darr, tmp.disp_arr.data[0..dbytes])) {
                tmp.disp_arr.count = dcnt;
                flags |= ShadowBundle.FLAG_HAS_DISP_ARR;
            }
        }

        const rec_arr = mem.spotPtr(orig_sway + 0x18);
        if (mem.spotPrefixedCount(rec_arr, 1, MAX_REC_ELEMS)) |rcnt| {
            const rbytes: usize = @as(usize, rcnt) * 0x18;
            if (copyVanillaBytes(rec_arr, tmp.rec_arr.data[0..rbytes])) {
                tmp.rec_arr.count = rcnt;
                flags |= ShadowBundle.FLAG_HAS_REC_ARR;
            }
        }
    }

    tmp.flags = flags;
    tmp.relocateInternalPointers(dst);

    // Copy arrays first, then structs so any concurrent reader always sees valid relocated pointers.
    if ((flags & ShadowBundle.FLAG_HAS_RELOAD_ARR) != 0) {
        dst.reload_arr.count = tmp.reload_arr.count;
        const rbytes: usize = @as(usize, tmp.reload_arr.count) * 0x30;
        @memcpy(dst.reload_arr.data[0..rbytes], tmp.reload_arr.data[0..rbytes]);
    }
    if ((flags & ShadowBundle.FLAG_HAS_DISP_ARR) != 0) {
        dst.disp_arr.count = tmp.disp_arr.count;
        const dbytes: usize = @as(usize, tmp.disp_arr.count) * 0x18;
        @memcpy(dst.disp_arr.data[0..dbytes], tmp.disp_arr.data[0..dbytes]);
    }
    if ((flags & ShadowBundle.FLAG_HAS_REC_ARR) != 0) {
        dst.rec_arr.count = tmp.rec_arr.count;
        const rbytes: usize = @as(usize, tmp.rec_arr.count) * 0x18;
        @memcpy(dst.rec_arr.data[0..rbytes], tmp.rec_arr.data[0..rbytes]);
    }
    @memcpy(dst.ffd[0..ffd_sz], tmp.ffd[0..ffd_sz]);
    if ((flags & ShadowBundle.FLAG_HAS_SWAY) != 0) {
        @memcpy(dst.sway[0..sway_sz], tmp.sway[0..sway_sz]);
    }
    @memcpy(dst.wfd[0..wfd_sz], tmp.wfd[0..wfd_sz]);
    dst.wfd_size = tmp.wfd_size;
    dst.ffd_size = tmp.ffd_size;
    dst.sway_size = tmp.sway_size;
    dst.flags = tmp.flags;
    return dst;
}

pub fn deactivateShadowSide(orig_wfd: Addr, is_human: bool) void {
    const e = findEntry(orig_wfd) orelse return;
    const slot_ref = if (is_human) &e.human_slot else &e.bot_slot;
    if (slot_ref.* != ShadowEntry.NONE_SLOT and pool_base != null) {
        pool_base.?[slot_ref.*].flags &= ~ShadowBundle.FLAG_ACTIVE;
    }
    slot_ref.* = ShadowEntry.NONE_SLOT;
}

pub fn deactivateAllShadows() void {
    if (pool_base) |base| {
        for (entries[0..entry_count]) |*e| {
            if (e.human_slot != ShadowEntry.NONE_SLOT and e.human_slot < POOL_CAPACITY) {
                base[e.human_slot].flags &= ~ShadowBundle.FLAG_ACTIVE;
            }
            if (e.bot_slot != ShadowEntry.NONE_SLOT and e.bot_slot < POOL_CAPACITY) {
                base[e.bot_slot].flags &= ~ShadowBundle.FLAG_ACTIVE;
            }
        }
    }
    entry_count = 0;
}

// ---- Live WeaponFiring / GunSway Binding & Instant State Refresh ----

inline fn atomicStorePtr(addr: Addr, val: Addr) void {
    if ((addr & 7) == 0 and reflect.memWritable(addr, 8)) {
        @atomicStore(Addr, @as(*Addr, @ptrFromInt(addr)), val, .release);
    }
}

inline fn atomicStoreF32(addr: Addr, val: f32) void {
    if ((addr & 3) == 0 and std.math.isFinite(val) and reflect.memWritable(addr, 4)) {
        @atomicStore(u32, @as(*u32, @ptrFromInt(addr)), @bitCast(val), .release);
    }
}

inline fn atomicStoreI32(addr: Addr, val: i32) void {
    if ((addr & 3) == 0 and reflect.memWritable(addr, 4)) {
        @atomicStore(i32, @as(*i32, @ptrFromInt(addr)), val, .release);
    }
}

/// Reads effective `(mag_cap, num_mags)` for a `WeaponFiring*`, matching engine logic at `0x1ad9662`.
fn readEffectiveAmmoConfig(wf: Addr, target_ffd: Addr) struct { cap: i32, mags: i32 } {
    var cap: i32 = mem.spotReadStruct(i32, target_ffd + 0x268) orelse -1;
    var mags: i32 = mem.spotReadStruct(i32, target_ffd + 0x26C) orelse -1;

    const ammo_override = mem.spotReadStruct(i32, wf + 0x248) orelse -1;
    const mod_ptr = mem.spotPtr(wf + 0x278);
    if (mod_ptr != 0) {
        const mag_mod = mem.spotPtr(mod_ptr + 0x80);
        if (mag_mod != 0) {
            if (mem.spotReadStruct(i32, mag_mod + 0x18)) |mc| cap = mc;
            if (mem.spotReadStruct(i32, mag_mod + 0x1C)) |mm| mags = mm;
        }
    }
    if (ammo_override != -1) cap = ammo_override;
    return .{ .cap = cap, .mags = mags };
}

/// Rebinds a live `GunSway*` (`vtable 0x2c7c878`) at `+0x08` and `+0x110` to `target_sway`.
pub fn bindGunSway(host: Addr, gun_sway: Addr, orig_sway: Addr, target_sway: Addr) void {
    if (gun_sway == 0 or target_sway == 0) return;
    if (mem.spotPtr(gun_sway) != host + GUNSWAY_VTABLE_RVA) return;
    const cur = mem.spotPtr(gun_sway + 0x08);
    if (cur == target_sway) {
        if (mem.spotPtr(gun_sway + 0x110) != target_sway) {
            atomicStorePtr(gun_sway + 0x110, target_sway);
        }
        return;
    }
    if (cur != orig_sway and !isKnownShadowSway(cur)) return;
    atomicStorePtr(gun_sway + 0x08, target_sway);
    atomicStorePtr(gun_sway + 0x110, target_sway);
}

/// Applies `target` pointers + refreshes cached ROF/overheat/replenish scalars + rescales
/// `m_projectilesLoaded` (`+0x220`) & `m_projectilesInMagazines` (`+0x224`) on a live `WeaponFiring*`.
fn applyToWeaponFiring(
    host: Addr,
    b: *WeaponBinding,
    target: TargetData,
    tuning_ver: i32,
) bool {
    if (b.wf == 0 or target.wfd == 0 or target.ffd == 0) return false;
    if (mem.spotPtr(b.wf) != host + WF_VTABLE_RVA) return false;

    const cur_wfd = mem.spotPtr(b.wf + 0x130);
    if (cur_wfd != b.orig_wfd and !isKnownShadowWfd(cur_wfd)) {
        // WeaponFiring switched to another data container (e.g. dual-mode WeaponFiringDataModifier).
        return false;
    }

    const ammo_addr = target.ffd + 0x268;
    if (cur_wfd != target.wfd) atomicStorePtr(b.wf + 0x130, target.wfd);
    if (mem.spotPtr(b.wf + 0x138) != ammo_addr) atomicStorePtr(b.wf + 0x138, ammo_addr);

    const gun_sway = mem.spotPtr(b.wf + 0x148);
    if (gun_sway != 0 and target.sway != 0) {
        bindGunSway(host, gun_sway, b.orig_sway, target.sway);
    }

    // Refresh WeaponFiring cached ROF intervals (+0x1F4, +0x1F8), AutoReplenishDelay (+0x1D0),
    // and OverHeat parameters (+0x2A4, +0x2AC, +0x2B0, +0x2B4, +0x2B8) verified in 0x1ad7ee4..0x1ad80d5.
    if (mem.spotReadStruct(f32, target.ffd + 0x224)) |rof| {
        const interval: f32 = if (std.math.isFinite(rof) and rof > 0.001) 60.0 / rof else 1.0;
        atomicStoreF32(b.wf + 0x1F4, interval);
    }
    if (mem.spotReadStruct(f32, target.ffd + 0x228)) |brof| {
        const binterval: f32 = if (std.math.isFinite(brof) and brof > 0.001) 60.0 / brof else 1.0;
        atomicStoreF32(b.wf + 0x1F8, binterval);
    }
    if (mem.spotReadStruct(f32, target.ffd + 0x280)) |repl| atomicStoreF32(b.wf + 0x1D0, repl);
    if (mem.spotReadStruct(f32, target.ffd + 0x170)) |hpb| atomicStoreF32(b.wf + 0x2A4, hpb);
    if (mem.spotReadStruct(f32, target.ffd + 0x174)) |hdrop| atomicStoreF32(b.wf + 0x2AC, hdrop);
    if (mem.spotReadStruct(f32, target.ffd + 0x17C)) |hpen| atomicStoreF32(b.wf + 0x2B0, hpen);
    if (mem.spotReadStruct(f32, target.ffd + 0x180)) |hthresh| atomicStoreF32(b.wf + 0x2B4, hthresh);
    if (mem.spotReadStruct(f32, target.ffd + 0x178)) |hdelay| atomicStoreF32(b.wf + 0x2B8, hdelay);

    // Refresh m_projectilesLoaded (+0x220) and m_projectilesInMagazines (+0x224) when capacity changed.
    const next_ammo = readEffectiveAmmoConfig(b.wf, target.ffd);
    const old_cap: i32 = if (b.last_mag_cap > 0) b.last_mag_cap else blk: {
        // First time observing this WeaponFiring: read vanilla capacity from SnapshotStore/orig_ffd.
        var orig_cap: i32 = -1;
        if (reflect.snapshots.readOrigLive(b.orig_ffd + 0x268, std.mem.asBytes(&orig_cap))) {
            break :blk orig_cap;
        }
        break :blk next_ammo.cap;
    };
    const old_mags: i32 = if (b.last_num_mags >= 0) b.last_num_mags else blk: {
        var orig_m: i32 = -1;
        if (reflect.snapshots.readOrigLive(b.orig_ffd + 0x26C, std.mem.asBytes(&orig_m))) {
            break :blk orig_m;
        }
        break :blk next_ammo.mags;
    };

    if (next_ammo.cap > 0 and (next_ammo.cap != old_cap or next_ammo.mags != old_mags)) {
        const cur_loaded = mem.spotReadStruct(i32, b.wf + 0x220) orelse -1;
        const cur_reserve = mem.spotReadStruct(i32, b.wf + 0x224) orelse -1;
        const refreshed = computeScaledAmmo(cur_loaded, cur_reserve, old_cap, next_ammo.cap, old_mags, next_ammo.mags);
        if (refreshed.changed) {
            if (refreshed.loaded != cur_loaded) atomicStoreI32(b.wf + 0x220, refreshed.loaded);
            if (refreshed.reserve != cur_reserve) atomicStoreI32(b.wf + 0x224, refreshed.reserve);
        }
    }

    b.bound_shadow = target.is_shadow;
    b.applied_ver = tuning_ver;
    if (next_ammo.cap > 0) b.last_mag_cap = next_ammo.cap;
    b.last_num_mags = next_ammo.mags;
    return true;
}

fn findOrAllocBinding(wf: Addr, now: u64) *WeaponBinding {
    for (bindings[0..binding_count]) |*b| {
        if (b.wf == wf) return b;
    }
    if (binding_count < MAX_BINDINGS) {
        const b = &bindings[binding_count];
        b.* = .{ .wf = wf, .last_seen_ms = now };
        binding_count += 1;
        return b;
    }
    // Evict stalest entry when full.
    var oldest: usize = 0;
    for (1..binding_count) |i| {
        if (bindings[i].last_seen_ms < bindings[oldest].last_seen_ms) oldest = i;
    }
    bindings[oldest] = .{ .wf = wf, .last_seen_ms = now };
    return &bindings[oldest];
}

/// Fast shared-lock check to avoid taking an exclusive lock when a live `WeaponFiring*` is
/// already bound to the expected target for `tuning_ver`.
pub fn isBindingUpToDate(wf: Addr, orig_wfd: Addr, orig_ffd: Addr, orig_sway: Addr, is_human: bool, tuning_ver: i32) bool {
    for (bindings[0..binding_count]) |*b| {
        if (b.wf == wf) {
            if (b.orig_wfd != orig_wfd or b.is_human != is_human or b.applied_ver != tuning_ver) return false;
            const target = resolveTarget(orig_wfd, orig_ffd, orig_sway, is_human);
            return b.bound_shadow == target.is_shadow and mem.spotPtr(wf + 0x130) == target.wfd;
        }
    }
    return false;
}

/// Synchronizes one live `WeaponFiring*` instance for `is_human` against the current Shadow/stock target.
/// Fast-path skips rewrites when `applied_ver == tuning_ver` and pointers already match.
pub fn syncWeaponFiring(
    host: Addr,
    wf: Addr,
    sw_data: Addr,
    orig_wfd: Addr,
    orig_ffd: Addr,
    orig_sway: Addr,
    is_human: bool,
    tuning_ver: i32,
    now: u64,
) void {
    if (wf == 0 or orig_wfd == 0 or orig_ffd == 0) return;
    if (mem.spotPtr(wf) != host + WF_VTABLE_RVA) return;

    const b = findOrAllocBinding(wf, now);
    if (b.orig_wfd != orig_wfd or b.is_human != is_human) {
        // Fresh or reused memory address: reset tracking metadata.
        b.sw_data = sw_data;
        b.orig_wfd = orig_wfd;
        b.orig_ffd = orig_ffd;
        b.orig_sway = orig_sway;
        b.is_human = is_human;
        b.applied_ver = -1;
        b.last_mag_cap = -1;
        b.last_num_mags = -1;
    }
    b.last_seen_ms = now;

    const target = resolveTarget(orig_wfd, orig_ffd, orig_sway, is_human);
    if (b.applied_ver == tuning_ver and b.bound_shadow == target.is_shadow) {
        if (mem.spotPtr(wf + 0x130) == target.wfd) return;
    }
    _ = applyToWeaponFiring(host, b, target, tuning_ver);
}

/// Re-applies current shadow/stock targets to all still-live tracked `WeaponFiring*` bindings
/// immediately on config hot-reload (pruning dead/freed instances safely via vtable verification).
pub fn resyncAllBindings(host: Addr, tuning_ver: i32) u32 {
    var updated: u32 = 0;
    var i: usize = 0;
    while (i < binding_count) {
        const b = &bindings[i];
        if (mem.spotPtr(b.wf) != host + WF_VTABLE_RVA) {
            binding_count -= 1;
            bindings[i] = bindings[binding_count];
            bindings[binding_count] = .{};
            continue;
        }
        const target = resolveTarget(b.orig_wfd, b.orig_ffd, b.orig_sway, b.is_human);
        if (applyToWeaponFiring(host, b, target, tuning_ver)) {
            updated += 1;
        }
        i += 1;
    }
    return updated;
}

/// Restores every still-live tracked `WeaponFiring*` binding back to its vanilla pointers and
/// vanilla cached scalars before deactivating shadows (used when disabling or resetting tuning).
pub fn restoreAllBindings(host: Addr, tuning_ver: i32) u32 {
    var restored: u32 = 0;
    var i: usize = 0;
    while (i < binding_count) {
        const b = &bindings[i];
        if (mem.spotPtr(b.wf) != host + WF_VTABLE_RVA) {
            binding_count -= 1;
            bindings[i] = bindings[binding_count];
            bindings[binding_count] = .{};
            continue;
        }
        const stock: TargetData = .{
            .wfd = b.orig_wfd,
            .ffd = b.orig_ffd,
            .sway = b.orig_sway,
            .is_shadow = false,
        };
        if (applyToWeaponFiring(host, b, stock, tuning_ver)) {
            restored += 1;
        }
        i += 1;
    }
    return restored;
}

/// On map unload/change, drop all logical entries & bindings WITHOUT dereferencing unloaded
/// `WeaponFiring*` pointers and WITHOUT `VirtualFree`-ing the pool (keeps pages readable in case
/// any engine teardown thread still holds a transient pointer, and reuses slots on the next map).
pub fn resetWorld() void {
    deactivateAllShadows();
    deactivateAllBulletShadows();
    pool_used = 0;
    bullet_pool_used = 0;
    binding_count = 0;
    bindings = @splat(.{});
}

// ---- Host Unit Tests (Pure Logic, Runs on Linux via `zig build test`) ----

test "PrefixedArray places u32 count exactly 4 bytes before 16-byte aligned data" {
    var arr: PrefixedArray(0x30, 4) = .{};
    arr.count = 3;
    const data_ptr = arr.dataAddr();
    const prefix_ptr: *const u32 = @ptrFromInt(data_ptr - 4);
    try std.testing.expectEqual(@as(u32, 3), prefix_ptr.*);
    try std.testing.expectEqual(@as(usize, 0), data_ptr & 15);
}

test "ShadowBundle relocateInternalPointers targets destination bundle and stamps high refcnt" {
    var stage: ShadowBundle = .{};
    var live: ShadowBundle = .{};
    stage.flags = ShadowBundle.FLAG_ACTIVE |
        ShadowBundle.FLAG_HAS_SWAY |
        ShadowBundle.FLAG_HAS_RELOAD_ARR |
        ShadowBundle.FLAG_HAS_DISP_ARR |
        ShadowBundle.FLAG_HAS_REC_ARR;
    stage.relocateInternalPointers(&live);

    try std.testing.expectEqual(SHADOW_SENTINEL_REFCNT, std.mem.readInt(u32, stage.wfd[0x08..0x0C], .little));
    try std.testing.expectEqual(SHADOW_SENTINEL_REFCNT, std.mem.readInt(u32, stage.ffd[0x08..0x0C], .little));
    try std.testing.expectEqual(SHADOW_SENTINEL_REFCNT, std.mem.readInt(u32, stage.sway[0x08..0x0C], .little));
    try std.testing.expectEqual(live.ffdAddr(), std.mem.readInt(Addr, stage.wfd[0x10..0x18], .little));
    try std.testing.expectEqual(live.swayAddr(), std.mem.readInt(Addr, stage.wfd[0x38..0x40], .little));
    try std.testing.expectEqual(live.reload_arr.dataAddr(), std.mem.readInt(Addr, stage.ffd[0x250..0x258], .little));
    try std.testing.expectEqual(live.disp_arr.dataAddr(), std.mem.readInt(Addr, stage.sway[0x10..0x18], .little));
    try std.testing.expectEqual(live.rec_arr.dataAddr(), std.mem.readInt(Addr, stage.sway[0x18..0x20], .little));
}

test "computeScaledAmmo handles expansion, partial mag, +1 chamber, shrink, no-op, and infinite reserve" {
    // 1. Unchanged capacity: never refills fired rounds
    const noop = computeScaledAmmo(17, 64, 32, 32, 4, 4);
    try std.testing.expect(!noop.changed);
    try std.testing.expectEqual(@as(i32, 17), noop.loaded);
    try std.testing.expectEqual(@as(i32, 64), noop.reserve);

    // 2. Full 32-round mag expanded x3 -> 96 rounds; reserve 128 (4 mags) -> 1152 (12 mags)
    const exp_full = computeScaledAmmo(32, 128, 32, 96, 4, 12);
    try std.testing.expect(exp_full.changed);
    try std.testing.expectEqual(@as(i32, 96), exp_full.loaded);
    try std.testing.expectEqual(@as(i32, 1152), exp_full.reserve);

    // 3. Full mag with +1 chambered (33/32) expanded x2 -> 65/64
    const exp_chamber = computeScaledAmmo(33, 64, 32, 64, 4, 4);
    try std.testing.expectEqual(@as(i32, 65), exp_chamber.loaded);

    // 4. Half-spent mag (16/32) expanded x3 -> 48/96 (proportional, not free full refill)
    const exp_half = computeScaledAmmo(16, 64, 32, 96, 4, 12);
    try std.testing.expectEqual(@as(i32, 48), exp_half.loaded);
    try std.testing.expectEqual(@as(i32, 576), exp_half.reserve);

    // 5. Restore to stock (96 -> 32) clamps 86 loaded down to 32 and reserve down to 128
    const shrink = computeScaledAmmo(86, 900, 96, 32, 12, 4);
    try std.testing.expect(shrink.changed);
    try std.testing.expectEqual(@as(i32, 32), shrink.loaded);
    try std.testing.expectEqual(@as(i32, 128), shrink.reserve);

    // 6. Negative infinite reserve (-1) stays untouched
    const inf = computeScaledAmmo(20, -1, 20, 40, -1, -1);
    try std.testing.expect(inf.changed);
    try std.testing.expectEqual(@as(i32, 40), inf.loaded);
    try std.testing.expectEqual(@as(i32, -1), inf.reserve);
}

test "ShadowBulletBundle stamps sentinel refcnt and scales gravity/drag cleanly" {
    var b: ShadowBulletBundle = .{};
    b.size = 0x190;
    b.flags = ShadowBulletBundle.FLAG_ACTIVE;
    const expl_ptr: Addr = 0x7ff0_1234_5678;
    std.mem.writeInt(Addr, b.data[0xB8..0xC0], expl_ptr, .little);
    b.applyBallistics(-9.81, 0.0025, 0.25, 2.0);

    try std.testing.expectEqual(SHADOW_SENTINEL_REFCNT, std.mem.readInt(u32, b.data[0x08..0x0C], .little));
    try std.testing.expectEqual(expl_ptr, std.mem.readInt(Addr, b.data[0xB8..0xC0], .little));
    var g: f32 = 0;
    var d: f32 = 0;
    @memcpy(std.mem.asBytes(&g), b.data[0x140..0x144]);
    @memcpy(std.mem.asBytes(&d), b.data[0x144..0x148]);
    try std.testing.expectApproxEqAbs(@as(f32, -9.81 * 0.25), g, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.005), d, 0.00001);
}
