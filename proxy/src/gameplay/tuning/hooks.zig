//! Hot-path combat, explosion, ballistics, and character mobility hooks + installers.
//!
//! Strict hot-path invariant: callbacks in this module NEVER acquire `SRWLOCK`,
//! NEVER call `ReadProcessMemory` (`mem.spot*`), NEVER allocate, and NEVER compare strings.
//! All data is read lock-free from `maps.zig`'s `.bss` RCU snapshots and atomic masks.

const std = @import("std");
const protocol = @import("protocol");
const mem = @import("../../mem.zig");
const log = @import("../../log.zig");
const state = @import("../state.zig");
const priority = @import("../priority.zig");
const sight = @import("../sight.zig");
const config = @import("config.zig");
const maps = @import("maps.zig");
const Addr = mem.Addr;

const ExplosionCtx = struct {
    entity: Addr = 0,
    owner_player: Addr = 0,
    unlock_asset: Addr = 0,
};

threadlocal var exp_ctx: ExplosionCtx = .{};

pub var orig_detonate: ?*const fn (Addr) callconv(.c) void = null;
pub var detonate_hook_ready: bool = false;
pub var vehicle_dmg_ready: bool = false;
pub var horse_dmg_ready: bool = false;
pub var server_proj_ready: bool = false;
pub var client_bullet_ready: bool = false;
pub var char_physics_ready: bool = false;

// ---- Hot-Path Inline Helpers ----

inline fn fastIsHuman(player: Addr) bool {
    if (player < 0x10000) return false;
    if (!state.alpha_server) return player == priority.t5_human;
    const id = @as(*const u64, @ptrFromInt(player + 0x38)).*;
    return id != 0 and (id & ~@as(u64, 255)) != priority.T5_BOT_BASE;
}

inline fn fastHeldSwData(attacker: Addr) Addr {
    if (attacker < 0x10000) return 0;
    const soldier = @as(*const Addr, @ptrFromInt(attacker + 0x1D18)).*;
    if (soldier < 0x10000) return 0;
    const held_fn = sight.a5_held_opt orelse return 0;
    const held = held_fn(soldier);
    return if (held >= 0x10000) @as(*const Addr, @ptrFromInt(held + 0x30)).* else 0;
}

inline fn fastWeakPlayer(weak_ptr: Addr) Addr {
    if (weak_ptr < 0x10000) return 0;
    const holder = @as(*const Addr, @ptrFromInt(weak_ptr + 8)).*;
    if (holder < 0x10000) return 0;
    const inner = @as(*const Addr, @ptrFromInt(holder)).*;
    return if (inner >= 0x10008) inner - 8 else 0;
}

inline fn fastClientWeakPtr(slot_addr: Addr) Addr {
    const holder = @as(*const Addr, @ptrFromInt(slot_addr)).*;
    if (holder < 0x10000) return 0;
    const inner = @as(*const Addr, @ptrFromInt(holder)).*;
    return if (inner >= 0x10008) inner - 8 else 0;
}

inline fn scaleVehicleOrHorseDamage(attacker: Addr, dmg_info: Addr, amount: f32) f32 {
    // Only scale positive player-inflicted damage; never touch negative repair values or collisions.
    if (!std.math.isFinite(amount) or amount <= 0.0) return amount;
    if (!maps.isActive(config.ActiveBit.VEHICLE_DMG) or attacker < 0x10000) return amount;

    const key1: Addr = if (dmg_info >= 0x10000) @as(*const Addr, @ptrFromInt(dmg_info + 0xB8)).* else 0;
    const key2 = fastHeldSwData(attacker);

    const is_human = fastIsHuman(attacker);
    const snap = maps.ruleSnapshot();
    const cm = snap.lookup(key1, key2);
    const wep_mult: f32 = if (is_human) cm.dmg_h else cm.dmg_b;
    const veh_mult: f32 = if (is_human) snap.veh_dmg_h else snap.veh_dmg_b;
    const total = wep_mult * veh_mult;
    if (protocol.nearOne(total)) return amount;
    const scaled = amount * total;
    return if (std.math.isFinite(scaled) and scaled >= 0.0) scaled else amount;
}

// ---- Hot-Path Callbacks ----

/// Phase 3 hook at `0xd375b4` (`ServerVehicleHealthComponent::onDamage`, covers `ServerBFVehicleHealthComponent`).
pub fn scaleVehicleDamage(attacker: Addr, dmg_info: Addr, _: Addr, amount: f32) callconv(.c) f32 {
    const out = scaleVehicleOrHorseDamage(attacker, dmg_info, amount);
    if (out != amount) _ = @atomicRmw(u32, &maps.p3_veh_hits, .Add, 1, .monotonic);
    return out;
}

/// Phase 3 hook at `0x15f4c1b` (`ServerHorseHealthComponent::onDamage`).
pub fn scaleHorseDamage(attacker: Addr, dmg_info: Addr, _: Addr, amount: f32) callconv(.c) f32 {
    const out = scaleVehicleOrHorseDamage(attacker, dmg_info, amount);
    if (out != amount) _ = @atomicRmw(u32, &maps.p3_horse_hits, .Add, 1, .monotonic);
    return out;
}

/// Phase 3 hook at `0x1ad3be6` (`ServerProjectileEntity::launch`).
/// Binds per-instance `ServerBulletEntity+0x30` & embedded `BulletPhysicsBase+0x10` (`+0x1F0`)
/// to the side-isolated `ShadowBulletData` once at spawn (0 per-frame flight overhead).
pub fn onServerProjLaunch(proj_ent: Addr, owner: Addr, _: Addr) callconv(.c) void {
    if (!maps.isActive(config.ActiveBit.BALLISTICS)) return;
    if (proj_ent < 0x10000 or maps.host_base == 0) return;
    if (@as(*const Addr, @ptrFromInt(proj_ent)).* != maps.host_base + 0x2df9bc0) return;

    const orig_proj = @as(*const Addr, @ptrFromInt(proj_ent + 0x30)).*;
    if (orig_proj < 0x10000) return;
    const unlock = @as(*const Addr, @ptrFromInt(proj_ent + 0x1A0)).*;
    const is_human = owner != 0 and fastIsHuman(owner);
    const shadow_bullet = maps.bulletLookup(unlock, orig_proj, is_human);
    if (shadow_bullet == 0) return;

    @as(*Addr, @ptrFromInt(proj_ent + 0x30)).* = shadow_bullet;
    const phys_data: *Addr = @ptrFromInt(proj_ent + 0x1F0);
    if (phys_data.* == orig_proj) phys_data.* = shadow_bullet;
    _ = @atomicRmw(u32, &maps.p3_server_bullets, .Add, 1, .monotonic);
}

/// Phase 3 hook at `0x1b01f82` (`ClientBulletEntity::init` unconditional tail).
/// Binds per-instance `ClientBulletEntity+0x30` & embedded `BulletPhysicsBase+0x10` (`+0x160`)
/// to the side-isolated `ShadowBulletData` once at init (0 per-frame flight overhead).
pub fn onClientBulletInit(bullet_ent: Addr) callconv(.c) void {
    if (!maps.isActive(config.ActiveBit.BALLISTICS)) return;
    if (bullet_ent < 0x10000 or maps.host_base == 0) return;
    if (@as(*const Addr, @ptrFromInt(bullet_ent)).* != maps.host_base + 0x2e001e0) return;

    const orig_proj = @as(*const Addr, @ptrFromInt(bullet_ent + 0x30)).*;
    if (orig_proj < 0x10000) return;
    const owner = fastClientWeakPtr(bullet_ent + 0x2E0);
    const local_cp = @atomicLoad(Addr, &maps.cached_local_client_player, .acquire);
    const is_human = owner != 0 and (owner == local_cp or ((@as(*const u8, @ptrFromInt(owner + 0x1DD1)).* & 4) != 0));
    const shadow_bullet = maps.bulletLookup(0, orig_proj, is_human);
    if (shadow_bullet == 0) return;

    @as(*Addr, @ptrFromInt(bullet_ent + 0x30)).* = shadow_bullet;
    const phys_data: *Addr = @ptrFromInt(bullet_ent + 0x160);
    if (phys_data.* == orig_proj) phys_data.* = shadow_bullet;
    _ = @atomicRmw(u32, &maps.p3_client_bullets, .Add, 1, .monotonic);
}

/// Phase 3 unified dual-side hook at `0xec7d32` (`CharacterPhysicsEntity::update`).
/// Multiplies on top of vanilla `{move, sprint, jump}` Input multipliers so bayonet charge,
/// ADS slowdown, mud, and state triggers compose cleanly with zero rubber-banding.
pub fn applyMobilityMultipliers(cpe: Addr, mults: *[3]f32) callconv(.c) void {
    if (!maps.isActive(config.ActiveBit.MOBILITY) or cpe < 0x10000) return;
    const m = maps.mobilityLookup(cpe) orelse return;
    if (!protocol.nearOne(m[0]) and std.math.isFinite(mults[0])) mults[0] *= m[0];
    if (!protocol.nearOne(m[1]) and std.math.isFinite(mults[1])) mults[1] *= m[1];
    if (!protocol.nearOne(m[2]) and std.math.isFinite(mults[2])) mults[2] *= m[2];
}

/// Called from `rules.t5Damage` (`a5Hit`) when `ActiveBit.DAMAGE` is set.
/// Returns additional per-weapon / human-vs-bot multiplier (`1.0` if unaffected).
pub fn damageMult(hit: [*]const u8, attacker: Addr, attacker_is_human: bool) f32 {
    if (!maps.isDamageActive()) return 1.0;
    var key1: Addr = 0;
    @memcpy(std.mem.asBytes(&key1), hit[0xB8 .. 0xB8 + 8]);
    const key2 = fastHeldSwData(attacker);
    const cm = maps.ruleLookup(key1, key2);
    return if (attacker_is_human) cm.dmg_h else cm.dmg_b;
}

/// Lock-free survival damage multiplier for `rules.t5Damage` (`a5Hit`).
/// - Respects `DamageInfo+0xA4 & 0x08` (`bypassInvincibility`: pause-menu Redeploy / out-of-bounds).
/// - `god_mode`: returns `0.0` (blocks bullets, explosions, gas, fire, collision, self-damage).
/// - `no_fall_damage`: isolates static wall-crash / fall collisions (`DamageGiverInfo+0x60 == 4`
///   with `attacker == 0` or `attacker == victim_player`) while preserving enemy vehicle roadkills.
/// - Otherwise returns side-specific `damage_taken` multiplier (`0.0..100000.0`).
pub fn survivalDamageMult(hit: [*]const u8, attacker: Addr, body: Addr, victim_is_human: bool) f32 {
    if (!maps.isSurvivalActive()) return 1.0;
    if ((hit[0xA4] & 0x08) != 0) return 1.0;

    const surv = maps.survivalSnapshot();
    const god = if (victim_is_human) surv.god_h else surv.god_b;
    if (god) {
        _ = @atomicRmw(u32, &maps.p3_surv_blocks, .Add, 1, .monotonic);
        return 0.0;
    }

    const no_fall = if (victim_is_human) surv.no_fall_h else surv.no_fall_b;
    if (no_fall) {
        var dmg_giver: Addr = 0;
        @memcpy(std.mem.asBytes(&dmg_giver), hit[0xB0 .. 0xB0 + 8]);
        if (dmg_giver >= 0x10000) {
            const reason = @as(*const u32, @ptrFromInt(dmg_giver + 0x60)).*;
            if (reason == 4) {
                const victim_player = if (body >= 0x10000) @as(*const Addr, @ptrFromInt(body + 0x288)).* else 0;
                if (attacker == 0 or (victim_player != 0 and attacker == victim_player)) {
                    _ = @atomicRmw(u32, &maps.p3_surv_blocks, .Add, 1, .monotonic);
                    return 0.0;
                }
            }
        }
    }

    return if (victim_is_human) surv.dmg_taken_h else surv.dmg_taken_b;
}

/// Called from `sight.detonate` (`0xD2E4D9`) to capture explosion ownership before `0xD2E697`.
pub fn captureExplosion(entity: Addr, owner_weak: Addr, unlock_asset: Addr) void {
    exp_ctx = .{
        .entity = entity,
        .owner_player = fastWeakPlayer(owner_weak),
        .unlock_asset = unlock_asset,
    };
}

/// Hook at `0xD2E697` wrapping `ServerExplosionEntity::detonate` (`0xD31DF0`).
/// Isolates Human vs Bot & per-weapon explosion radius/damage/impulse via 16-byte aligned stack copy.
pub fn detonateExec(entity: Addr) callconv(.c) void {
    const orig_fn = orig_detonate orelse return;
    if (!maps.isActive(config.ActiveBit.EXPLOSION) or entity < 0x10000) {
        orig_fn(entity);
        return;
    }

    var owner: Addr = 0;
    var unlock: Addr = 0;
    if (exp_ctx.entity == entity) {
        owner = exp_ctx.owner_player;
        unlock = exp_ctx.unlock_asset;
        exp_ctx.entity = 0;
    }

    const data_slot: *Addr = @ptrFromInt(entity + 0x28);
    const orig_data = data_slot.*;
    if (orig_data < 0x10000) {
        orig_fn(entity);
        return;
    }

    const is_human = owner != 0 and fastIsHuman(owner);
    const cm = maps.ruleLookup(unlock, orig_data);
    const br = if (is_human) cm.br_h else cm.br_b;
    const bd = if (is_human) cm.bd_h else cm.bd_b;
    const bi = if (is_human) cm.bi_h else cm.bi_b;

    if (protocol.nearOne(br) and protocol.nearOne(bd) and protocol.nearOne(bi)) {
        orig_fn(entity);
        return;
    }

    var copy: [0xE0]u8 align(16) = undefined;
    const src: [*]const u8 = @ptrFromInt(orig_data);
    @memcpy(&copy, src[0..0xE0]);

    const scaleAt = struct {
        inline fn apply(buf: *[0xE0]u8, off: usize, mult: f32) void {
            var v: f32 = undefined;
            @memcpy(std.mem.asBytes(&v), buf[off .. off + 4]);
            if (std.math.isFinite(v)) {
                v *= mult;
                if (std.math.isFinite(v)) @memcpy(buf[off .. off + 4], std.mem.asBytes(&v));
            }
        }
    }.apply;

    if (!protocol.nearOne(br)) {
        scaleAt(&copy, 0x9C, br); // InnerBlastRadius
        scaleAt(&copy, 0xA4, br); // BlastRadius
        scaleAt(&copy, 0xB0, br); // ShockwaveRadius
    }
    if (!protocol.nearOne(bd)) {
        scaleAt(&copy, 0xA0, bd); // BlastDamage
        scaleAt(&copy, 0xAC, bd); // ShockwaveDamage
    }
    if (!protocol.nearOne(bi)) {
        scaleAt(&copy, 0xA8, bi); // BlastImpulse
        scaleAt(&copy, 0xB4, bi); // ShockwaveImpulse
    }

    data_slot.* = @intFromPtr(&copy);
    defer data_slot.* = orig_data;
    orig_fn(entity);
}

// ---- Hook Installers ----

pub fn installDetonateHook(host: Addr, smoke_ready: bool) bool {
    if (detonate_hook_ready) return true;
    orig_detonate = @ptrFromInt(host + 0xd31df0);
    var detonate_hooks = [_]mem.GameplayHook{.{
        .rva = 0xd2e697,
        .len = 5,
        .expect = "\xe8\x54\x37\x00\x00",
        .veneer = mem.veneer("p1_call"),
        .fn_addr = @intFromPtr(&detonateExec),
        .continuation = .{ 0xd2e69c, 0, 0 },
    }};
    detonate_hook_ready = smoke_ready and
        mem.spotBytes(host + 0xd31df0, "\x40\x55\x41\x54\x41\x55\x41\x56\x41\x57") and
        mem.gameplayInstall(host, 1, &detonate_hooks, "alpha5 detonate");
    return detonate_hook_ready;
}

pub fn installCharPhysicsHook(host: Addr) bool {
    if (char_physics_ready) return true;
    const expect = "\xf3\x0f\x10\x83\x80\x01\x00\x00\xf3\x0f\x11\x45\x60";
    if (!mem.spotBytes(host + 0xec7d32, expect)) return false;
    var hooks = [_]mem.GameplayHook{.{
        .rva = 0xec7d32,
        .len = 13,
        .expect = expect,
        .veneer = mem.veneer("a5_char_physics_mult"),
        .fn_addr = @intFromPtr(&applyMobilityMultipliers),
        .continuation = .{ 0xec7d3f, 0, 0 },
    }};
    const ok = mem.gameplayInstall(host, 1, &hooks, "alpha5 char physics");
    char_physics_ready = ok;
    return ok;
}

pub fn installServerPhase3Hooks(host: Addr) void {
    if (!vehicle_dmg_ready) {
        const exp_v = "\xe8\x27\xc4\xff\xff";
        var vh = [_]mem.GameplayHook{.{
            .rva = 0xd375b4,
            .len = 5,
            .expect = exp_v,
            .veneer = mem.veneer("a5_vehicle_dmg"),
            .fn_addr = @intFromPtr(&scaleVehicleDamage),
            .continuation = .{ 0xd339e0, 0xd375b9, 0 },
        }};
        vehicle_dmg_ready = mem.spotBytes(host + 0xd375b4, exp_v) and
            mem.gameplayInstall(host, 1, &vh, "alpha5 vehicle dmg");
    }

    if (!horse_dmg_ready) {
        const exp_h = "\xe8\xb0\x0c\x00\x00";
        var hh = [_]mem.GameplayHook{.{
            .rva = 0x15f4c1b,
            .len = 5,
            .expect = exp_h,
            .veneer = mem.veneer("a5_horse_dmg"),
            .fn_addr = @intFromPtr(&scaleHorseDamage),
            .continuation = .{ 0x15f58d0, 0x15f4c20, 0 },
        }};
        horse_dmg_ready = mem.spotBytes(host + 0x15f4c1b, exp_h) and
            mem.gameplayInstall(host, 1, &hh, "alpha5 horse dmg");
    }

    if (!server_proj_ready) {
        const exp_p = "\xe8\x25\x1a\x2b\xff";
        var ph = [_]mem.GameplayHook{.{
            .rva = 0x1ad3be6,
            .len = 5,
            .expect = exp_p,
            .veneer = mem.veneer("a5_server_proj_launch"),
            .fn_addr = @intFromPtr(&onServerProjLaunch),
            .continuation = .{ 0xd85610, 0x1ad3beb, 0 },
        }};
        server_proj_ready = mem.spotBytes(host + 0x1ad3be6, exp_p) and
            mem.gameplayInstall(host, 1, &ph, "alpha5 server proj");
    }

    _ = installCharPhysicsHook(host);
    log.plog("alpha5 phase3 server veh_dmg={d} horse_dmg={d} proj_launch={d} mobility={d}", .{
        @intFromBool(vehicle_dmg_ready),
        @intFromBool(horse_dmg_ready),
        @intFromBool(server_proj_ready),
        @intFromBool(char_physics_ready),
    });
}

pub fn installClientPhase3Hooks(host: Addr) void {
    if (!client_bullet_ready) {
        const exp_cb = "\xe8\x09\x98\x06\xff";
        var cbh = [_]mem.GameplayHook{.{
            .rva = 0x1b01f82,
            .len = 5,
            .expect = exp_cb,
            .veneer = mem.veneer("a5_client_bullet_init"),
            .fn_addr = @intFromPtr(&onClientBulletInit),
            .continuation = .{ 0xb6b790, 0x1b01f87, 0 },
        }};
        client_bullet_ready = mem.spotBytes(host + 0x1b01f82, exp_cb) and
            mem.gameplayInstall(host, 1, &cbh, "alpha5 client bullet");
    }
    _ = installCharPhysicsHook(host);
    log.plog("alpha5 phase3 client bullet_init={d} mobility={d}", .{
        @intFromBool(client_bullet_ready),
        @intFromBool(char_physics_ready),
    });
}
