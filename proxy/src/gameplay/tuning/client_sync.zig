//! Client main-thread synchronization (`Main::updateClient` tick hook),
//! dedicated-server SHM version tracking, local client weapon binding, and
//! Server/Client `CharacterPhysicsEntity` mobility synchronization.

const std = @import("std");
const protocol = @import("protocol");
const shm = @import("shm");
const w = @import("../../win32.zig");
const mem = @import("../../mem.zig");
const log = @import("../../log.zig");
const state = @import("../state.zig");
const server = @import("../server.zig");
const sight = @import("../sight.zig");
const config = @import("config.zig");
const maps = @import("maps.zig");
const hooks = @import("hooks.zig");
const tuning = @import("../tuning.zig");
const Addr = mem.Addr;

var client_host_base: Addr = 0;
var client_last_level: Addr = 0;
var last_host_tick_ms: u64 = 0;
var client_tick_ready: bool = false;
var orig_client_tick_get: ?*const fn () callconv(.c) Addr = null;
var client_next_sync_ms: u64 = 0;
var client_next_shm_open_ms: u64 = 0;
var client_panel_view: ?*const shm.T5Panel = null;
var client_last_shm_ver: i32 = -1;
var client_was_remote: bool = false;
var client_tick_logged: bool = false;
var get_local_client_player: ?*const fn () callconv(.c) Addr = null;

pub var client_weapon_ready: bool = false;

pub fn initLocalPlayerResolver(host: Addr) void {
    if (mem.spotBytes(host + 0x6e3d60, "\x40\x57\x48\x83\xec\x30\x48\xc7")) {
        get_local_client_player = @ptrFromInt(host + 0x6e3d60);
    }
}

pub fn noteHostTick(now: u64) void {
    @atomicStore(u64, &last_host_tick_ms, now, .release);
}

/// True when this process is acting purely as a client connected to a dedicated/LAN server
/// (either explicitly via `-Client.ServerIp` or because the main game process stopped its local
/// solo server tick after spawning `UseDedicatedServer=1`).
pub fn isRemoteClientMode(now: u64) bool {
    if (state.alpha_server) return false;
    if (state.alpha_client) return true;
    const last = @atomicLoad(u64, &last_host_tick_ms, .acquire);
    return last == 0 or (now -| last) > 1500;
}

pub inline fn currentClientLevel() Addr {
    const host = @atomicLoad(Addr, &client_host_base, .acquire);
    if (host == 0) return 0;
    const ctx = mem.spotPtr(host + 0x37f4758);
    return if (ctx != 0) mem.spotPtr(ctx + 0x30) else 0;
}

pub inline fn isClientWorldSame(now: u64) bool {
    return !isRemoteClientMode(now) or
        currentClientLevel() == @atomicLoad(Addr, &client_last_level, .acquire);
}

pub inline fn recordClientLevel(level: Addr) void {
    @atomicStore(Addr, &client_last_level, level, .release);
}

/// Checks if the remote client transitioned to a new Frostbite `Level*` and atomically records it.
/// Caller must hold `tuning_lock` (exclusive) and perform world teardown when non-null.
pub fn consumeClientWorldChange() ?Addr {
    if (!isRemoteClientMode(w.GetTickCount64())) return null;
    const level = currentClientLevel();
    if (level == @atomicLoad(Addr, &client_last_level, .acquire)) return null;
    @atomicStore(Addr, &client_last_level, level, .release);
    return level;
}

// ---- CharacterPhysicsEntity Resolution & Mobility Sync ----

fn resolveSoldierCpe(soldier: Addr) Addr {
    if (soldier < 0x10000) return 0;
    const phys_comp = mem.spotPtr(soldier + 0x80);
    if (phys_comp < 0x10000) return 0;
    const handle_ptr = mem.spotPtr(phys_comp + 0x30);
    if (handle_ptr < 0x10000) return 0;
    const handle = mem.spotReadStruct(u32, handle_ptr) orelse return 0;
    if (handle == 0 or handle == 0xFFFFFFFF) return 0;
    const mgr = mem.spotPtr(phys_comp + 0x58);
    if (mgr < 0x10000) return 0;
    const worlds = mem.spotPtr(mgr + 0x118);
    if (worlds < 0x10000) return 0;
    const world_idx: usize = (handle >> 16) & 0xFF;
    const world = mem.spotPtr(worlds + world_idx * 8);
    if (world < 0x10000) return 0;
    const entities = mem.spotPtr(world + 0x130);
    if (entities < 0x10000) return 0;
    const ent_idx: usize = handle & 0xFFFF;
    const cpe = mem.spotPtr(entities + ent_idx * 8);
    return if (cpe >= 0x10000) cpe else 0;
}

/// Called from `sight.inventory` (Server & Solo) to synchronize a live soldier's
/// `ServerSoldierHealthComponent` `m_maxHealth (+0x24)` and ratio-preserved `m_health (+0x20)`
/// via `vt[32] setHealth (0x1580ea0)` (which bumps dirty counter `+0x80f0` for ghost replication).
/// Never writes to dead soldiers (`cur_hp <= 0`).
pub fn syncServerSoldierHealth(soldier: Addr, is_human: bool) void {
    const host = maps.host_base;
    if (!tuning.isInitialized() or host == 0 or soldier < 0x10000) return;
    if (!maps.isMaxHealthActive() and !maps.hasTrackedHealth()) return;

    const health_comp = mem.spotPtr(soldier + 0x210);
    if (health_comp < 0x10000) return;
    const vtbl = mem.spotPtr(health_comp);
    if (vtbl != host + 0x2cc65b0) return;

    var hp_pair: [2]f32 = .{ 0.0, 0.0 };
    if (!mem.spotRead(health_comp + 0x20, std.mem.asBytes(&hp_pair))) return;
    const cur_hp = hp_pair[0];
    const cur_max = hp_pair[1];
    if (!std.math.isFinite(cur_hp) or cur_hp <= 0.0 or !std.math.isFinite(cur_max) or cur_max <= 0.0) return;

    const surv = maps.survivalSnapshot();
    const mult: f32 = if (is_human) surv.max_hp_h else surv.max_hp_b;
    const target_max = maps.resolveHealthTarget(health_comp, cur_max, mult, false) orelse return;

    const set_hp_addr = mem.spotPtr(vtbl + 0x100);
    if (set_hp_addr != host + 0x1580ea0) return;

    const ratio = cur_hp / cur_max;
    const new_hp = protocol.clampF32(target_max * ratio, 1.0, target_max, target_max);
    @as(*f32, @ptrFromInt(health_comp + 0x24)).* = target_max;
    const setHealth: *const fn (Addr, f32) callconv(.c) void = @ptrFromInt(set_hp_addr);
    setHealth(health_comp, new_hp);
}

/// Locates `BFClientSoldierHealthComponent` (vtable `0x2d29f20`) via `ClientSoldierEntity+0x38`
/// component table (`0xb14450`) and syncs `+0x24 m_maxHealth` so the client HUD health bar ratio
/// matches the server's scaled max health.
fn syncClientSoldierHealth(soldier: Addr) void {
    const host = maps.host_base;
    if (!tuning.isInitialized() or host == 0 or soldier < 0x10000) return;
    if (!maps.isMaxHealthActive() and !maps.hasTrackedHealth()) return;

    const tbl = mem.spotPtr(soldier + 0x38);
    if (tbl < 0x10000) return;
    const count = mem.spotReadStruct(u8, tbl + 0x8) orelse return;
    if (count == 0 or count > 128) return;

    const want_vtbl = host + 0x2d29f20;
    var health_comp: Addr = 0;
    for (0..count) |i| {
        const comp = mem.spotPtr(tbl + 0x10 + i * 0x20 + 0x10);
        if (comp >= 0x10000 and mem.spotPtr(comp) == want_vtbl) {
            health_comp = comp;
            break;
        }
    }
    if (health_comp == 0) return;

    var hp_pair: [2]f32 = .{ 0.0, 0.0 };
    if (!mem.spotRead(health_comp + 0x20, std.mem.asBytes(&hp_pair))) return;
    const cur_hp = hp_pair[0];
    const cur_max = hp_pair[1];
    if (!std.math.isFinite(cur_hp) or cur_hp <= 0.0 or !std.math.isFinite(cur_max) or cur_max <= 0.0) return;

    const mult = maps.survivalSnapshot().max_hp_h;
    const target_max = maps.resolveHealthTarget(health_comp, cur_max, mult, true) orelse return;
    @as(*f32, @ptrFromInt(health_comp + 0x24)).* = target_max;
}

/// Called from `sight.inventory` (Server & Solo) to map a soldier's `CharacterPhysicsEntity*`
/// to its effective `(move, sprint, jump)` multipliers (global side + optional held-weapon linkage).
pub fn syncServerSoldierMobility(soldier: Addr, is_human: bool) void {
    if (!tuning.isInitialized() or soldier < 0x10000) return;
    if (!maps.isActive(config.ActiveBit.MOBILITY)) return;
    const cpe = resolveSoldierCpe(soldier);
    if (cpe == 0) return;

    var sw_data: Addr = 0;
    if (@atomicLoad(bool, &maps.mobility_has_weapon_rules, .acquire)) {
        if (sight.a5_held_opt) |held_fn| {
            const held = held_fn(soldier);
            if (held >= 0x10000) sw_data = mem.spotPtr(held + 0x30);
        }
    }
    const mults = tuning.resolveMobilityMultsForSwData(sw_data, is_human);
    maps.setSoldierMobility(cpe, mults);
}

fn syncClientSoldierMobility(soldier: Addr, comp: Addr, bounds: [2]Addr) void {
    if (!tuning.isInitialized() or soldier < 0x10000) return;
    if (!maps.isActive(config.ActiveBit.MOBILITY)) return;
    const cpe = resolveSoldierCpe(soldier);
    if (cpe == 0) return;

    var sw_data: Addr = 0;
    if (@atomicLoad(bool, &maps.mobility_has_weapon_rules, .acquire) and comp >= 0x10000 and bounds[0] != 0 and bounds[1] > bounds[0]) {
        const wcount: usize = (bounds[1] - bounds[0]) / 8;
        const sw_handler = mem.spotPtr(comp + 0x900);
        if (sw_handler >= 0x10000) {
            const active_slot = mem.spotInt(sw_handler + 0x08);
            if (active_slot < wcount) {
                const csw = mem.spotPtr(bounds[0] + @as(usize, active_slot) * 8);
                if (csw >= 0x10000 and mem.spotPtr(csw) == maps.host_base + 0x2c72710) {
                    sw_data = mem.spotPtr(csw + 0x30);
                }
            }
        }
    }
    const mults = tuning.resolveMobilityMultsForSwData(sw_data, true);
    maps.setSoldierMobility(cpe, mults);
}

/// Scans the local client player's `ClientSoldierWeaponsComponent+0x8A8..0x8B0` and binds every
/// `ClientSoldierWeapon`'s `m_predictedFiring (+0x4A48)`, `m_correctedFiring (+0x4A50)`, and
/// `ReplicatedFiring->GunSway (+0x4A38 -> +0x1D8)` to the Human Shadow Copy (Solo & Remote Client),
/// plus updates `cached_local_client_player` and local client `CharacterPhysicsEntity*` mobility.
/// MUST only be called from Frostbite's main thread (`host+0x37fc180`) or a registered Frostbite
/// job thread (e.g. `a5Tick`): calling `0x6e3d60` from an external `CreateThread` triggers
/// `0x140b44930 -> 0x140b44280 -> 0x140b7ebf0` infinite recursion stack overflow!
pub fn syncLocalClientWeapons() void {
    const host = maps.host_base;
    if (!tuning.isInitialized() or host == 0) return;
    const get_local = get_local_client_player orelse return;
    // Wait until Client::init (`0x140b39808`) has recorded `main_thread_id` at `host+0x37fc180`.
    if (mem.spotInt(host + 0x37fc180) == 0) return;
    const ctx = mem.spotPtr(host + 0x37f4758);
    if (ctx == 0 or mem.spotPtr(ctx + 0x30) == 0 or mem.spotPtr(ctx + 0x68) == 0) return;

    const local_player = get_local();
    if (local_player < 0x10000) return;
    @atomicStore(Addr, &maps.cached_local_client_player, local_player, .release);

    // ClientPlayer::getControllable (0xb7a250): WeakPtr at +0x1D28 -> *p - 8
    const weak_holder = mem.spotPtr(local_player + 0x1D28);
    if (weak_holder < 0x10000) return;
    const inner = mem.spotPtr(weak_holder);
    if (inner < 0x10008) return;
    const soldier = inner - 8;

    const comp = mem.spotPtr(soldier + 0x698);
    var bounds: [2]Addr = .{ 0, 0 };
    const valid_comp = comp != 0 and
        mem.spotPtr(comp) == host + 0x2c72958 and
        mem.spotRead(comp + 0x8A8, std.mem.asBytes(&bounds)) and
        bounds[0] != 0 and bounds[1] > bounds[0] and
        ((bounds[1] - bounds[0]) % 8) == 0 and bounds[1] - bounds[0] <= 64 * 8;

    if (valid_comp) {
        const wcount: usize = (bounds[1] - bounds[0]) / 8;
        for (0..wcount) |i| {
            const csw = mem.spotPtr(bounds[0] + i * 8);
            if (csw == 0 or mem.spotPtr(csw) != host + 0x2c72710) continue;
            const sw_data = mem.spotPtr(csw + 0x30);
            if (sw_data == 0) continue;
            tuning.registerWeapon(null, 0, sw_data, 0);

            const wf_pred = mem.spotPtr(csw + 0x4A48);
            if (wf_pred != 0) tuning.syncWeaponInstance(wf_pred, sw_data, true);

            const wf_corr = mem.spotPtr(csw + 0x4A50);
            if (wf_corr != 0 and wf_corr != wf_pred) tuning.syncWeaponInstance(wf_corr, sw_data, true);

            const rep_firing = mem.spotPtr(csw + 0x4A38);
            if (rep_firing != 0) {
                const rep_sway = mem.spotPtr(rep_firing + 0x1D8);
                if (rep_sway != 0) tuning.syncStandaloneGunSway(rep_sway, sw_data, true);
            }
        }
    }

    syncClientSoldierMobility(soldier, if (valid_comp) comp else 0, if (valid_comp) bounds else .{ 0, 0 });
    syncClientSoldierHealth(soldier);
}

// ---- Client Registration & Main-Thread Tick Hooks ----

fn clientWeaponCreated(_: Addr, sw_data: Addr) callconv(.c) void {
    if (!tuning.isInitialized() or sw_data == 0) return;
    tuning.registerWeapon(null, 0, sw_data, 0);
}

pub fn installClientWeaponHook(host: Addr) bool {
    if (client_weapon_ready) return true;
    const expect = "\x48\x8d\x05\xd9\x89\x8a\x01\x48\x89\x03";
    if (!mem.spotBytes(host + 0x13c9d30, expect)) return false;
    var hs = [_]mem.GameplayHook{.{
        .rva = 0x13c9d30,
        .len = 10,
        .expect = expect,
        .veneer = mem.veneer("a5_client_weapon"),
        .fn_addr = @intFromPtr(&clientWeaponCreated),
        .continuation = .{ 0x13c9d3a, 0x2c72710, 0 },
    }};
    const ok = mem.gameplayInstall(host, 1, &hs, "alpha5 client weapon");
    client_weapon_ready = ok;
    return ok;
}

fn closeClientPanelView() void {
    if (client_panel_view) |pv| {
        _ = w.UnmapViewOfFile(@ptrCast(pv));
        client_panel_view = null;
        client_last_shm_ver = -1;
    }
}

/// Runs directly on Frostbite's Client main thread via `Main::updateClient` (`0x2f14fe`),
/// throttled to 50ms (when mobility is active) or 250ms. Zero extra threads, zero cross-thread
/// UAF with `ClientSoldierWeapon`, and passes `0x140b44930`'s `main_thread_id` check cleanly.
fn clientFrameStep(now: u64) void {
    if (!client_tick_logged) {
        client_tick_logged = true;
        log.plog("alpha5 client tuning tick active tid={d} alpha_client={d}", .{
            w.GetCurrentThreadId(),
            @intFromBool(state.alpha_client),
        });
    }

    const host = maps.host_base;
    if (host == 0) return;
    const ctx = mem.spotPtr(host + 0x37f4758);
    if (ctx == 0 or mem.spotPtr(ctx + 0x30) == 0 or mem.spotPtr(ctx + 0x68) == 0) {
        client_was_remote = false;
        return;
    }

    if (!isRemoteClientMode(now)) {
        closeClientPanelView();
        client_was_remote = false;
        return;
    }

    if (tuning.checkClientWorldChange()) {
        closeClientPanelView();
    }

    if (client_panel_view == null and now >= client_next_shm_open_ms) {
        client_next_shm_open_ms = now + 500;
        if (server.panelPath()) |spath| {
            const disk = w.CreateFileW(
                spath,
                w.GENERIC_READ,
                w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
                null,
                w.OPEN_EXISTING,
                w.FILE_ATTRIBUTE_NORMAL,
                null,
            );
            if (disk != w.INVALID_HANDLE_VALUE) {
                const map = w.CreateFileMappingW(disk, null, w.PAGE_READONLY, 0, shm.SHM_SIZE, null);
                _ = w.CloseHandle(disk);
                if (map) |m| {
                    if (w.MapViewOfFile(m, w.FILE_MAP_READ, 0, 0, shm.SHM_SIZE)) |v| {
                        client_panel_view = @ptrCast(@alignCast(v));
                    }
                    _ = w.CloseHandle(m);
                }
            }
        }
    }

    var force = !client_was_remote;
    client_was_remote = true;
    if (client_panel_view) |p| {
        if (@atomicLoad(u32, &p.signature, .acquire) == shm.SHM_SIGNATURE) {
            const ver = @atomicLoad(i32, &p.tuning_version, .acquire);
            if (ver != client_last_shm_ver) {
                client_last_shm_ver = ver;
                force = true;
            }
        }
    }
    tuning.poll(now, force);

    const main_tid: u32 = @bitCast(mem.spotInt(host + 0x37fc180));
    if (main_tid != 0 and w.GetCurrentThreadId() == main_tid) {
        syncLocalClientWeapons();
    }
}

fn clientFrameTick() callconv(.c) Addr {
    const now = w.GetTickCount64();
    if (tuning.isInitialized() and now >= client_next_sync_ms) {
        const fast_mob = maps.isActive(config.ActiveBit.MOBILITY);
        client_next_sync_ms = now + (if (fast_mob) @as(u64, 50) else @as(u64, 250));
        clientFrameStep(now);
    }
    return if (orig_client_tick_get) |f| f() else maps.host_base + 0x347a488;
}

pub fn installClientTickHook(host: Addr) bool {
    if (client_tick_ready) return true;
    const expect = "\xe8\x1d\x97\x02\x00";
    if (!mem.spotBytes(host + 0x2f14fe, expect) or
        !mem.spotBytes(host + 0x31ac20, "\x48\x8d\x05\x61\xf8\x15\x03\xc3"))
    {
        return false;
    }
    orig_client_tick_get = @ptrFromInt(host + 0x31ac20);
    var hs = [_]mem.GameplayHook{.{
        .rva = 0x2f14fe,
        .len = 5,
        .expect = expect,
        .veneer = mem.veneer("p1_call"),
        .fn_addr = @intFromPtr(&clientFrameTick),
        .continuation = .{ 0x2f1503, 0, 0 },
    }};
    const ok = mem.gameplayInstall(host, 1, &hs, "alpha5 client tick");
    client_tick_ready = ok;
    return ok;
}

/// Installs the client weapon hook, main-thread frame tick hook, and Phase 3 client hooks.
pub fn startClientSync(host: Addr) void {
    tuning.init(host);
    @atomicStore(Addr, &client_host_base, host, .release);
    @atomicStore(Addr, &client_last_level, currentClientLevel(), .release);
    const hooked = installClientWeaponHook(host);
    const ticked = installClientTickHook(host);
    hooks.installClientPhase3Hooks(host);
    log.plog("alpha5 client tuning ready weapon_hook={d} tick_hook={d} bullet_hook={d} mob_hook={d}", .{
        @intFromBool(hooked),
        @intFromBool(ticked),
        @intFromBool(hooks.client_bullet_ready),
        @intFromBool(hooks.char_physics_ready),
    });
}
