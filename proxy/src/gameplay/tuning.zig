//! Runtime Numerical Tuning Engine Coordinator for `bf1_no_drm.exe` (build 5161504).
//!
//! Coordinates the `tuning/` submodules:
//! - `tuning/config.zig`      — pure-Zig config model, weapon path matching, v1/v2/v3 parser & evaluators
//! - `tuning/reflect.zig`     — Frostbite `fb::TypeInfo` reflection & lossless original-value snapshot store
//! - `tuning/shadow.zig`      — persistent `VirtualAlloc` Shadow Copy & `ShadowBulletData` pools
//! - `tuning/maps.zig`        — lock-free double-buffered RCU pointer maps & hot-path atomic state
//! - `tuning/patcher.zig`     — EBX & Shadow Copy application engine
//! - `tuning/export_json.zig` — declarative live weapon introspection JSON exporter
//! - `tuning/hooks.zig`       — zero-lock hot-path combat/explosion/ballistics/mobility hooks
//! - `tuning/client_sync.zig` — `Main::updateClient` tick, dedicated SHM sync & soldier mobility binding

const std = @import("std");
const protocol = @import("protocol");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const ini = @import("../ini.zig");
const state = @import("state.zig");
const elites = @import("elites.zig");
const server = @import("server.zig");
const Addr = mem.Addr;

pub const config = @import("tuning/config.zig");
pub const reflect = @import("tuning/reflect.zig");
pub const shadow = @import("tuning/shadow.zig");
pub const maps = @import("tuning/maps.zig");
pub const patcher = @import("tuning/patcher.zig");
pub const export_json = @import("tuning/export_json.zig");
pub const hooks = @import("tuning/hooks.zig");
pub const client_sync = @import("tuning/client_sync.zig");

// Public facade re-exports for `host.zig`, `rules.zig`, `sight.zig`, and `main.zig`.
pub const ActiveBit = config.ActiveBit;
pub const WeaponReg = config.WeaponReg;
pub const TuningConfig = config.TuningConfig;
pub const isDamageActive = maps.isDamageActive;
pub const isSurvivalActive = maps.isSurvivalActive;
pub const damageMult = hooks.damageMult;
pub const survivalDamageMult = hooks.survivalDamageMult;
pub const captureExplosion = hooks.captureExplosion;
pub const installDetonateHook = hooks.installDetonateHook;
pub const installServerPhase3Hooks = hooks.installServerPhase3Hooks;
pub const noteHostTick = client_sync.noteHostTick;
pub const isRemoteClientMode = client_sync.isRemoteClientMode;
pub const syncServerSoldierMobility = client_sync.syncServerSoldierMobility;
pub const syncServerSoldierHealth = client_sync.syncServerSoldierHealth;
pub const syncLocalClientWeapons = client_sync.syncLocalClientWeapons;
pub const startClientSync = client_sync.startClientSync;

// ---- Coordinator State (Protected by `tuning_lock`) ----

var tuning_lock: w.SRWLOCK = .{};
var tuning_path: [4096]w.WCHAR = @splat(0);
var live_json_path: [4096]w.WCHAR = @splat(0);
var live_json_tmp_path: [4096]w.WCHAR = @splat(0);
var live_json_buf: [256 * 1024]u8 = undefined;
var live_export_dirty: bool = false;
var live_export_next_ms: u64 = 0;
var tuning_mtime: w.FILETIME = .{};
var tuning_file_present: bool = false;
var tuning_next_poll: u64 = 0;
var tuning_initialized: bool = false;
var tuning_cfg: config.TuningConfig = std.mem.zeroes(config.TuningConfig);
var weapon_reg: [config.MAX_REG]config.WeaponReg = @splat(.{});
var weapon_reg_count: usize = 0;
var tuning_ver_local: i32 = 0;
var tuning_applied_count: u32 = 0;

pub inline fn isInitialized() bool {
    return tuning_initialized;
}

// ---- Lifecycle, Config Hot-Reload & World Reset ----

fn effectiveActiveMaskLocked() u32 {
    if (!tuning_cfg.enabled) return 0;
    var mask = tuning_cfg.activeMask();
    if (shadow.activeShadowBulletCount() > 0) mask |= ActiveBit.BALLISTICS;
    return mask;
}

fn publishShm() void {
    const panel = server.t5_panel orelse return;
    const p3_ready = hooks.vehicle_dmg_ready or hooks.horse_dmg_ready or
        hooks.server_proj_ready or hooks.char_physics_ready;
    const flags: u32 = (if (tuning_cfg.enabled) protocol.TuningFlag.ENABLED else 0) |
        (if (tuning_cfg.weapon_count > 0) protocol.TuningFlag.HAS_WEAPONS else 0) |
        (if (tuning_cfg.field_count > 0) protocol.TuningFlag.HAS_FIELDS else 0) |
        (if (shadow.activeShadowCount() > 0 or shadow.activeShadowBulletCount() > 0) protocol.TuningFlag.HAS_SHADOWS else 0) |
        (if (p3_ready) protocol.TuningFlag.HAS_PHASE3 else 0) |
        (if (tuning_cfg.global_phase3.survival.anyActive()) protocol.TuningFlag.HAS_SURVIVAL else 0);
    panel.publishTuning(
        @atomicLoad(i32, &tuning_ver_local, .monotonic),
        flags,
        tuning_applied_count,
        reflect.snapshots.count,
        @intCast(weapon_reg_count),
    );
}

fn resetWorldStateLocked() void {
    shadow.resetWorld();
    reflect.snapshots.resetWorld();
    weapon_reg_count = 0;
    tuning_applied_count = 0;
    maps.rebuildRuleMap(&tuning_cfg, weapon_reg[0..0]);
    maps.rebuildBulletMap(&tuning_cfg, weapon_reg[0..0]);
    maps.clearMobilityMap();
    maps.clearHealthTrack();
    @atomicStore(u32, &maps.active_mask, effectiveActiveMaskLocked(), .release);
}

fn syncClientWorldLocked() ?Addr {
    const level = client_sync.consumeClientWorldChange() orelse return null;
    resetWorldStateLocked();
    @atomicStore(Addr, &maps.cached_local_client_player, 0, .release);
    return level;
}

pub fn checkClientWorldChange() bool {
    if (!tuning_initialized or client_sync.isClientWorldSame(w.GetTickCount64())) return false;
    var changed_level: ?Addr = null;
    {
        w.AcquireSRWLockExclusive(&tuning_lock);
        defer w.ReleaseSRWLockExclusive(&tuning_lock);
        changed_level = syncClientWorldLocked();
    }
    if (changed_level) |lvl| {
        log.plog("test5 tuning client world_reset level=0x{x}", .{lvl});
        return true;
    }
    return false;
}

fn reapplyAllLocked() void {
    const ver = @atomicRmw(i32, &tuning_ver_local, .Add, 1, .acq_rel) + 1;
    const base_mask = tuning_cfg.activeMask();
    @atomicStore(bool, &maps.mobility_has_weapon_rules, tuning_cfg.enabled and tuning_cfg.mobility_count > 0, .release);

    const restored = reflect.snapshots.restoreAllLive();
    var applied: u32 = 0;
    var rebound: u32 = 0;
    const host = maps.host_base;

    if (!tuning_cfg.enabled) {
        if (host != 0) rebound = shadow.restoreAllBindings(host, ver);
        shadow.deactivateAllShadows();
        shadow.deactivateAllBulletShadows();
    } else {
        if ((base_mask & (ActiveBit.EBX | ActiveBit.FIELDS)) != 0) {
            for (weapon_reg[0..weapon_reg_count]) |*reg| {
                applied += patcher.applyWeaponEbxLocked(&tuning_cfg, reg);
            }
        } else {
            shadow.deactivateAllShadows();
            shadow.deactivateAllBulletShadows();
        }
        if (host != 0) rebound = shadow.resyncAllBindings(host, ver);
    }

    tuning_applied_count = applied;
    const regs = weapon_reg[0..weapon_reg_count];
    maps.rebuildRuleMap(&tuning_cfg, regs);
    maps.rebuildBulletMap(&tuning_cfg, regs);
    maps.clearMobilityMap();
    const mask = effectiveActiveMaskLocked();
    @atomicStore(u32, &maps.active_mask, mask, .release);
    if (state.alpha_server) publishShm();

    const now = w.GetTickCount64();
    const side: []const u8 = if (state.alpha_server) "server" else if (client_sync.isRemoteClientMode(now)) "client" else "solo";
    const surv = tuning_cfg.global_phase3.survival;
    log.plog(
        "test5 tuning side={s} ver={d} enabled={d} mask=0x{x} weapons={d} rules={d} fields={d} mob={d} surv=god:{d}/{d},nofall:{d}/{d},dt:{d:.2}/{d:.2},hp:{d:.2}/{d:.2} restored={d} applied={d} snapshots={d} shadows={d} bullets={d} bindings={d}",
        .{
            side,
            ver,
            @intFromBool(tuning_cfg.enabled),
            mask,
            weapon_reg_count,
            tuning_cfg.weapon_count,
            tuning_cfg.field_count,
            tuning_cfg.mobility_count,
            @intFromBool(surv.god_h),
            @intFromBool(surv.god_b),
            @intFromBool(surv.no_fall_h),
            @intFromBool(surv.no_fall_b),
            surv.dmg_taken_h,
            surv.dmg_taken_b,
            surv.max_hp_h,
            surv.max_hp_b,
            restored,
            applied,
            reflect.snapshots.count,
            shadow.activeShadowCount(),
            shadow.activeShadowBulletCount(),
            rebound,
        },
    );
}

const TuningReadResult = union(enum) {
    loaded: config.TuningConfig,
    missing,
    io_error,
};

fn readTuningFile(path: [*:0]const w.WCHAR) TuningReadResult {
    const h = w.CreateFileW(
        path,
        w.GENERIC_READ,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
        null,
        w.OPEN_EXISTING,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h == w.INVALID_HANDLE_VALUE) {
        const err = w.GetLastError();
        if (err == w.ERROR_FILE_NOT_FOUND or err == w.ERROR_PATH_NOT_FOUND) return .missing;
        return .io_error;
    }
    defer _ = w.CloseHandle(h);

    var fsize: i64 = 0;
    if (w.GetFileSizeEx(h, &fsize) == 0) return .io_error;
    if (fsize <= 0) return .{ .loaded = .{} };
    const map_len: usize = @intCast(@min(fsize, 512 * 1024));
    const mapping = w.CreateFileMappingW(h, null, w.PAGE_READONLY, 0, 0, null) orelse return .io_error;
    defer _ = w.CloseHandle(mapping);
    const view = w.MapViewOfFile(mapping, w.FILE_MAP_READ, 0, 0, map_len) orelse return .io_error;
    defer _ = w.UnmapViewOfFile(view);
    const slice: []const u8 = @as([*]const u8, @ptrCast(view))[0..map_len];
    return .{ .loaded = config.parseTuningConfig(slice) };
}

pub fn init(host: Addr) void {
    if (tuning_initialized) return;
    maps.host_base = host;
    reflect.init(host);
    client_sync.initLocalPlayerResolver(host);
    tuning_cfg = .{};
    maps.initDefaults();
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L(protocol.TUNING_FILENAME), &tuning_path)) {
        tuning_path[0] = 0;
    }
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L(protocol.WEAPONS_LIVE_FILENAME), &live_json_path)) {
        live_json_path[0] = 0;
    }
    if (!ini.replaceBasenameW(&state.g_selfpath, w.L(protocol.WEAPONS_LIVE_FILENAME ++ ".tmp"), &live_json_tmp_path)) {
        live_json_tmp_path[0] = 0;
    }
    tuning_initialized = true;
}

fn flushLiveWeaponsExport(now: u64, force: bool) void {
    if (client_sync.isRemoteClientMode(now) or live_json_path[0] == 0 or live_json_tmp_path[0] == 0) return;
    if (!@atomicLoad(bool, &live_export_dirty, .acquire)) return;
    if (!force and now < live_export_next_ms) return;
    @atomicStore(bool, &live_export_dirty, false, .release);
    live_export_next_ms = now + 1500;

    const side: []const u8 = if (state.alpha_server) "server" else "solo";
    var payload_len: usize = 0;
    {
        w.AcquireSRWLockShared(&tuning_lock);
        defer w.ReleaseSRWLockShared(&tuning_lock);
        const out = export_json.formatLiveWeaponsJson(&live_json_buf, side, now, weapon_reg[0..weapon_reg_count], true);
        payload_len = out.len;
    }
    export_json.writeAtomicFileW(@ptrCast(&live_json_path), @ptrCast(&live_json_tmp_path), live_json_buf[0..payload_len]);
}

pub fn poll(now: u64, force: bool) void {
    if (!tuning_initialized or tuning_path[0] == 0) return;
    if (!force and now < tuning_next_poll) return;
    tuning_next_poll = now + 500;

    var attr: w.WIN32_FILE_ATTRIBUTE_DATA = .{};
    var cur_ft: w.FILETIME = .{};
    var exists = false;
    if (w.GetFileAttributesExW(@ptrCast(&tuning_path), w.GetFileExInfoStandard, &attr) != 0) {
        cur_ft = attr.ftLastWriteTime;
        exists = true;
    } else {
        const err = w.GetLastError();
        if (err != w.ERROR_FILE_NOT_FOUND and err != w.ERROR_PATH_NOT_FOUND) {
            flushLiveWeaponsExport(now, force);
            return;
        }
    }

    const changed = force or (exists != tuning_file_present) or (exists and w.CompareFileTime(&cur_ft, &tuning_mtime) != 0);
    if (changed) {
        var next_cfg: config.TuningConfig = .{};
        var next_present = exists;
        if (exists) {
            switch (readTuningFile(@ptrCast(&tuning_path))) {
                .loaded => |cfg| next_cfg = cfg,
                .missing => {
                    next_present = false;
                    cur_ft = .{};
                },
                .io_error => {
                    flushLiveWeaponsExport(now, force);
                    return;
                },
            }
        }
        var client_reset_lvl: ?Addr = null;
        w.AcquireSRWLockExclusive(&tuning_lock);
        client_reset_lvl = syncClientWorldLocked();
        tuning_mtime = cur_ft;
        tuning_file_present = next_present;
        tuning_cfg = next_cfg;
        reapplyAllLocked();
        w.ReleaseSRWLockExclusive(&tuning_lock);
        if (client_reset_lvl) |lvl| {
            log.plog("test5 tuning client world_reset level=0x{x}", .{lvl});
        }
        @atomicStore(bool, &live_export_dirty, true, .release);
    }

    flushLiveWeaponsExport(now, force);
}

pub fn worldReset() void {
    if (!tuning_initialized) return;
    client_sync.recordClientLevel(client_sync.currentClientLevel());
    w.AcquireSRWLockExclusive(&tuning_lock);
    resetWorldStateLocked();
    if (state.alpha_server) publishShm();
    w.ReleaseSRWLockExclusive(&tuning_lock);
    @atomicStore(bool, &live_export_dirty, true, .release);
    flushLiveWeaponsExport(w.GetTickCount64(), true);
}

// ---- Weapon Registration, Sub-Object Discovery & Instance Binding ----

fn discoverWeaponSubObjects(reg: *config.WeaponReg) void {
    var tbuf: [48]u8 = undefined;

    if (reg.proj != 0 and reg.proj_type.isEmpty()) {
        if (reflect.getObjectTypeName(reg.proj, &tbuf)) |tn| reg.proj_type.set(tn);
    }

    if (reg.ffd != 0 and reg.secondary_proj == 0) {
        const sp = mem.spotPtr(reg.ffd + 0xE8);
        if (sp != 0 and reflect.getObjectClassInfo(sp) != null) {
            reg.secondary_proj = sp;
            reg.secondary_expl = mem.spotPtr(sp + 0xB8);
        }
    }

    if (reg.sw_data != 0) {
        if (reg.custom_weapon == 0) {
            var cw = reflect.resolveClassPtr(reg.sw_data, "CustomWeaponType");
            if (cw == 0) {
                const raw_cw = mem.spotPtr(reg.sw_data + 0x98);
                if (raw_cw != 0 and reflect.getObjectClassInfo(raw_cw) != null) cw = raw_cw;
            }
            if (cw != 0) {
                reg.custom_weapon = cw;
                if (reflect.getObjectTypeName(cw, &tbuf)) |tn| reg.custom_type.set(tn);
            }
        }

        if (!reg.sub_scanned) {
            reg.sub_scanned = true;
            const mod_off: usize = reflect.findArrayFieldOffset(reg.sw_data, "WeaponModifierData") orelse 0x190;
            const mod_arr = mem.spotPtr(reg.sw_data + mod_off);
            if (mem.spotPrefixedCount(mod_arr, 1, 32)) |group_cnt| {
                reg.modifier_groups = @intCast(group_cnt);
                for (0..group_cnt) |gi| {
                    const elem = mod_arr + gi * 0x18;
                    const mods_arr = mem.spotPtr(elem + 0x10);
                    const mcnt = mem.spotPrefixedCount(mods_arr, 1, 32) orelse continue;
                    for (0..mcnt) |mi| {
                        const mod_ptr = mem.spotPtr(mods_arr + mi * 8);
                        const tname = reflect.getObjectTypeName(mod_ptr, &tbuf) orelse continue;
                        reg.addAltMod(mod_ptr);
                        if (std.ascii.eqlIgnoreCase(tname, "WeaponFiringDataModifier")) {
                            const aw = reflect.resolveClassPtr(mod_ptr, "WeaponFiring");
                            if (aw != 0) {
                                reg.alt_wfd = aw;
                                reg.alt_ffd = mem.spotPtr(aw + 0x10);
                                reg.alt_sway = mem.spotPtr(aw + 0x38);
                            }
                        } else if (std.ascii.eqlIgnoreCase(tname, "WeaponProjectileModifier")) {
                            const ap = reflect.resolveClassPtr(mod_ptr, "ProjectileData");
                            if (ap != 0) {
                                reg.alt_proj = ap;
                                reg.alt_expl = mem.spotPtr(ap + 0xB8);
                            }
                        }
                    }
                }
            }
            if (reg.alt_proj == 0 and reg.alt_ffd != 0) {
                const ap = mem.spotPtr(reg.alt_ffd + 0xE0);
                if (ap != 0 and reflect.getObjectClassInfo(ap) != null) {
                    reg.alt_proj = ap;
                    reg.alt_expl = mem.spotPtr(ap + 0xB8);
                }
            }
        }
    }

    if (reg.alt_proj_type.isEmpty()) {
        const ap = if (reg.alt_proj != 0) reg.alt_proj else reg.secondary_proj;
        if (ap != 0) {
            if (reflect.getObjectTypeName(ap, &tbuf)) |tn| reg.alt_proj_type.set(tn);
        }
    }
}

/// Register a weapon's live EBX DataContainers (deduplicated by `wfd` / `sw_data`).
pub fn registerWeapon(path_opt: ?[]const u8, unlock_asset: Addr, sw_data: Addr, wfd_in: Addr) void {
    registerWeaponSlot(path_opt, unlock_asset, sw_data, wfd_in, false);
}

pub fn registerWeaponSlot(path_opt: ?[]const u8, unlock_asset: Addr, sw_data: Addr, wfd_raw: Addr, is_clone_slot: bool) void {
    const wfd_in: Addr = if (shadow.isKnownShadowWfd(wfd_raw)) 0 else wfd_raw;
    if (!tuning_initialized or (wfd_in == 0 and sw_data == 0 and unlock_asset == 0)) return;

    // Fast path: check deduplication BEFORE issuing ReadProcessMemory calls.
    if (client_sync.isClientWorldSame(w.GetTickCount64()) and (wfd_in != 0 or sw_data != 0)) {
        w.AcquireSRWLockShared(&tuning_lock);
        for (weapon_reg[0..weapon_reg_count]) |*e| {
            if ((wfd_in != 0 and e.wfd == wfd_in) or (sw_data != 0 and e.sw_data == sw_data)) {
                const needs_enrich = (unlock_asset != 0 and e.unlock_asset == 0) or
                    (sw_data != 0 and (e.sw_data == 0 or !e.sub_scanned)) or
                    (wfd_in != 0 and e.wfd == 0) or
                    (is_clone_slot and !e.is_clone_slot);
                if (!needs_enrich) {
                    w.ReleaseSRWLockShared(&tuning_lock);
                    return;
                }
                break;
            }
        }
        w.ReleaseSRWLockShared(&tuning_lock);
    }

    const wfd: Addr = if (wfd_in != 0) wfd_in else if (sw_data != 0) mem.spotPtr(sw_data + 0x90) else 0;
    const ffd: Addr = if (wfd != 0) mem.spotPtr(wfd + 0x10) else 0;
    const sway: Addr = if (wfd != 0) mem.spotPtr(wfd + 0x38) else 0;
    const proj: Addr = if (ffd != 0) mem.spotPtr(ffd + 0xE0) else 0;
    const expl: Addr = if (proj != 0) mem.spotPtr(proj + 0xB8) else 0;

    var resolved_buf: [192]u8 = undefined;
    var resolved: ?[]const u8 = null;
    if (path_opt) |p| {
        if (p.len > 0) resolved = p;
    }
    if (resolved == null and unlock_asset != 0) {
        resolved = elites.eliteReadName(unlock_asset, &resolved_buf);
    }
    if (resolved == null and sw_data != 0) {
        const bp = mem.spotPtr(sw_data + 0x1D0);
        if (bp != 0) resolved = elites.eliteReadName(bp, &resolved_buf);
        if (resolved == null) {
            const dmg_name = mem.spotPtr(sw_data + 0x180);
            if (dmg_name != 0) resolved = mem.readGameString(dmg_name, &resolved_buf);
        }
    }
    const path_slice = resolved orelse return;
    if (path_slice.len == 0) return;

    var client_reset_lvl: ?Addr = null;
    {
        w.AcquireSRWLockExclusive(&tuning_lock);
        defer w.ReleaseSRWLockExclusive(&tuning_lock);

        client_reset_lvl = syncClientWorldLocked();

        var slot: ?*config.WeaponReg = null;
        var is_new = false;
        for (weapon_reg[0..weapon_reg_count]) |*e| {
            if ((wfd != 0 and e.wfd == wfd) or (sw_data != 0 and e.sw_data == sw_data)) {
                slot = e;
                break;
            }
        }
        if (slot == null) {
            if (weapon_reg_count >= config.MAX_REG) return;
            slot = &weapon_reg[weapon_reg_count];
            slot.?.* = .{};
            weapon_reg_count += 1;
            is_new = true;
        }
        const target = slot.?;
        if (is_new or (target.unlock_asset == 0 and unlock_asset != 0)) {
            target.path.set(path_slice);
            const parts = config.splitWeaponPath(target.path.slice());
            target.leaf.set(parts.leaf);
            target.family.set(parts.family);
        }
        if (unlock_asset != 0) target.unlock_asset = unlock_asset;
        if (sw_data != 0) target.sw_data = sw_data;
        if (wfd != 0) target.wfd = wfd;
        if (ffd != 0) target.ffd = ffd;
        if (sway != 0) target.sway = sway;
        if (proj != 0) target.proj = proj;
        if (expl != 0) target.expl = expl;
        if (is_clone_slot) target.is_clone_slot = true;

        discoverWeaponSubObjects(target);

        if (tuning_cfg.enabled) {
            tuning_applied_count += patcher.applyWeaponEbxLocked(&tuning_cfg, target);
            const regs = weapon_reg[0..weapon_reg_count];
            maps.rebuildRuleMap(&tuning_cfg, regs);
            maps.rebuildBulletMap(&tuning_cfg, regs);
            @atomicStore(u32, &maps.active_mask, effectiveActiveMaskLocked(), .release);
        }
        if (state.alpha_server) publishShm();
        @atomicStore(bool, &live_export_dirty, true, .release);
    }
    if (client_reset_lvl) |lvl| {
        log.plog("test5 tuning client world_reset level=0x{x}", .{lvl});
    }
}

/// Binds a live `WeaponFiring*` (`vtable 0x2dfbcc8`) on either Server or Client to the proper
/// Human/Bot Shadow Copy (or vanilla stock) and refreshes cached ROF/overheat/ammo state.
pub fn syncWeaponInstance(wf: Addr, sw_data: Addr, is_human: bool) void {
    const host = maps.host_base;
    if (!tuning_initialized or host == 0 or wf == 0) return;

    const ver = @atomicLoad(i32, &tuning_ver_local, .acquire);
    var orig_wfd: Addr = 0;
    var orig_ffd: Addr = 0;
    var orig_sway: Addr = 0;
    {
        w.AcquireSRWLockShared(&tuning_lock);
        defer w.ReleaseSRWLockShared(&tuning_lock);
        for (weapon_reg[0..weapon_reg_count]) |*e| {
            if (sw_data != 0 and e.sw_data == sw_data) {
                orig_wfd = e.wfd;
                orig_ffd = e.ffd;
                orig_sway = e.sway;
                break;
            }
        }
        if (orig_wfd != 0 and orig_ffd != 0 and
            shadow.isBindingUpToDate(wf, orig_wfd, orig_ffd, orig_sway, is_human, ver))
        {
            return;
        }
    }
    if (orig_wfd == 0 and sw_data != 0) {
        orig_wfd = mem.spotPtr(sw_data + 0x90);
        if (orig_wfd != 0) {
            orig_ffd = mem.spotPtr(orig_wfd + 0x10);
            orig_sway = mem.spotPtr(orig_wfd + 0x38);
        }
    }
    if (orig_wfd == 0 or orig_ffd == 0) return;

    const now = w.GetTickCount64();
    w.AcquireSRWLockExclusive(&tuning_lock);
    defer w.ReleaseSRWLockExclusive(&tuning_lock);
    shadow.syncWeaponFiring(host, wf, sw_data, orig_wfd, orig_ffd, orig_sway, is_human, ver, now);
}

/// Rebinds a standalone `GunSway*` (e.g. `ClientSoldierWeapon+0x4A38 -> +0x1D8`) for `is_human`.
pub fn syncStandaloneGunSway(gun_sway: Addr, sw_data: Addr, is_human: bool) void {
    const host = maps.host_base;
    if (!tuning_initialized or host == 0 or gun_sway == 0 or sw_data == 0) return;
    w.AcquireSRWLockShared(&tuning_lock);
    defer w.ReleaseSRWLockShared(&tuning_lock);
    for (weapon_reg[0..weapon_reg_count]) |*e| {
        if (e.sw_data == sw_data and e.wfd != 0 and e.sway != 0) {
            const target = shadow.resolveTarget(e.wfd, e.ffd, e.sway, is_human);
            shadow.bindGunSway(host, gun_sway, e.sway, target.sway);
            return;
        }
    }
}

pub fn resolveMobilityMultsForSwData(sw_data: Addr, is_human: bool) [3]f32 {
    w.AcquireSRWLockShared(&tuning_lock);
    defer w.ReleaseSRWLockShared(&tuning_lock);
    if (!tuning_cfg.enabled) return .{ 1.0, 1.0, 1.0 };
    var matched_reg: ?*const config.WeaponReg = null;
    if (sw_data != 0 and tuning_cfg.mobility_count > 0) {
        for (weapon_reg[0..weapon_reg_count]) |*e| {
            if (e.sw_data == sw_data) {
                matched_reg = e;
                break;
            }
        }
    }
    return config.computeSoldierMobility(&tuning_cfg, matched_reg, is_human);
}
