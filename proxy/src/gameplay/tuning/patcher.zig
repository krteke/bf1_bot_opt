//! EBX DataContainer & Shadow Copy patcher.
//!
//! Applies weapon-handling multipliers, arbitrary Frostbite `TypeInfo` field rules,
//! and Phase 3 ballistics (`Gravity` / `Drag`) either onto per-side Shadow Copies
//! (when Human vs Bot differ) or in-place via `reflect.snapshots` (when identical).

const protocol = @import("protocol");
const mem = @import("../../mem.zig");
const config = @import("config.zig");
const reflect = @import("reflect.zig");
const shadow = @import("shadow.zig");
const Addr = mem.Addr;

fn applyFfdEbxMode(comptime direct: bool, ffd: Addr, ebx: protocol.EbxMults) u32 {
    if (ffd == 0) return 0;
    const patchPathFn = if (direct) reflect.patchPathDirect else reflect.patchPath;
    const patchFloatFn = if (direct) reflect.patchFloatAddrDirect else reflect.patchFloatAddr;
    var applied: u32 = 0;

    if (!protocol.nearOne(ebx.rof)) {
        if (patchPathFn(ffd, "FireLogic.RateOfFire", true, ebx.rof)) applied += 1;
        if (patchPathFn(ffd, "FireLogic.RateOfFireForBurst", true, ebx.rof)) applied += 1;
        if (patchPathFn(ffd, "FireLogic.BurstsPerMinute", true, ebx.rof)) applied += 1;
        if (ebx.rof > 0.0 and patchPathFn(ffd, "FireLogic.BoltAction.BoltActionTime", true, 1.0 / @as(f64, ebx.rof))) applied += 1;
    }
    if (!protocol.nearOne(ebx.mag)) {
        if (patchPathFn(ffd, "Ammo.MagazineCapacity", true, ebx.mag)) applied += 1;
        if (patchPathFn(ffd, "Ammo.NumberOfMagazines", true, ebx.mag)) applied += 1;
    }
    if (!protocol.nearOne(ebx.reload)) {
        // BF1 stores reload durations in FireLogic.ReloadInfoArray (ffd+0x1C0+0x90 = ffd+0x250), stride 0x30.
        const rarr = mem.spotPtr(ffd + 0x250);
        if (mem.spotPrefixedCount(rarr, 1, 16)) |rcnt| {
            for (0..rcnt) |i| {
                const elem = rarr + i * 0x30;
                applied += patchFloatFn(elem + 0x10, ebx.reload); // ReloadDelay
                applied += patchFloatFn(elem + 0x14, ebx.reload); // BridgeDelay
                applied += patchFloatFn(elem + 0x18, ebx.reload); // ReloadTime
                applied += patchFloatFn(elem + 0x1C, ebx.reload); // ReloadTimeBulletsLeft
                applied += patchFloatFn(elem + 0x20, ebx.reload); // PostReloadDelay
            }
        }
    }
    if (!protocol.nearOne(ebx.overheat)) {
        if (patchPathFn(ffd, "OverHeat.HeatPerBullet", true, ebx.overheat)) applied += 1;
        if (patchPathFn(ffd, "OverHeat.OverHeatPenaltyTime", true, ebx.overheat)) applied += 1;
    }
    if (!protocol.nearOne(ebx.speed)) {
        // ShotConfigData.InitialSpeed is Vec3 at ffd+0x80+0x20 = ffd+0xA0 (x, y, z).
        applied += patchFloatFn(ffd + 0xA0, ebx.speed);
        applied += patchFloatFn(ffd + 0xA4, ebx.speed);
        applied += patchFloatFn(ffd + 0xA8, ebx.speed);
    }
    return applied;
}

/// Scales the compiled runtime recoil (`GunSwayData+0x18`, 6x `GunSwayRecoilData` stride `0x18`)
/// and dispersion (`GunSwayData+0x10`, 24x `GunSwayDispersionData` stride `0x18`) arrays consumed
/// directly by `GunSway` (`0x1413bf800` / `0x1413c4997`), plus suppression modifiers when present.
/// Does NOT double-multiply `FirstShot*Multiplier` or waste snapshot slots on unused editor structs.
fn applySwayEbxMode(comptime direct: bool, sway: Addr, ebx: protocol.EbxMults) u32 {
    if (sway == 0) return 0;
    const patchFloatFn = if (direct) reflect.patchFloatAddrDirect else reflect.patchFloatAddr;
    var applied: u32 = 0;

    if (!protocol.nearOne(ebx.recoil)) {
        const rec_arr = mem.spotPtr(sway + 0x18);
        if (mem.spotPrefixedCount(rec_arr, 1, 32)) |rcnt| {
            for (0..rcnt) |i| {
                const e = rec_arr + i * 0x18;
                applied += patchFloatFn(e + 0x00, ebx.recoil); // RecoilAmplitudeMax
                applied += patchFloatFn(e + 0x04, ebx.recoil); // RecoilAmplitudeIncPerShot
                applied += patchFloatFn(e + 0x08, ebx.recoil); // HorizontalRecoilAmplitudeIncPerShotMin
                applied += patchFloatFn(e + 0x0C, ebx.recoil); // HorizontalRecoilAmplitudeIncPerShotMax
                applied += patchFloatFn(e + 0x10, ebx.recoil); // HorizontalRecoilAmplitudeMax
            }
        }
        // SuppressionRecoilModifiers (+0x30, stride 0x14: 5 additive suppression recoil floats, verified 0x1413c4a0e).
        if (!direct) {
            const sup_rec = mem.spotPtr(sway + 0x30);
            if (mem.spotPrefixedCount(sup_rec, 1, 8)) |scnt| {
                for (0..scnt) |i| {
                    const e = sup_rec + i * 0x14;
                    applied += patchFloatFn(e + 0x00, ebx.recoil);
                    applied += patchFloatFn(e + 0x04, ebx.recoil);
                    applied += patchFloatFn(e + 0x08, ebx.recoil);
                    applied += patchFloatFn(e + 0x0C, ebx.recoil);
                    applied += patchFloatFn(e + 0x10, ebx.recoil);
                }
            }
        }
    }
    if (!protocol.nearOne(ebx.spread)) {
        const disp_arr = mem.spotPtr(sway + 0x10);
        if (mem.spotPrefixedCount(disp_arr, 1, 64)) |dcnt| {
            for (0..dcnt) |i| {
                const e = disp_arr + i * 0x18;
                applied += patchFloatFn(e + 0x00, ebx.spread); // MinAngle
                applied += patchFloatFn(e + 0x04, ebx.spread); // MaxAngle
                applied += patchFloatFn(e + 0x08, ebx.spread); // IncreasePerShot
            }
        }
        // SuppressionDispersionModifiers (+0x28, stride 0x18: Min/Max/Inc suppression spread floats).
        if (!direct) {
            const sup_disp = mem.spotPtr(sway + 0x28);
            if (mem.spotPrefixedCount(sup_disp, 1, 16)) |scnt| {
                for (0..scnt) |i| {
                    const e = sup_disp + i * 0x18;
                    applied += patchFloatFn(e + 0x00, ebx.spread);
                    applied += patchFloatFn(e + 0x04, ebx.spread);
                    applied += patchFloatFn(e + 0x08, ebx.spread);
                }
            }
        }
    }
    return applied;
}

fn isShadowRoot(root: protocol.TuningRoot) bool {
    return root == .weapon_firing_data or root == .firing_function_data or root == .gun_sway_data;
}

fn hasMatchingShadowFields(cfg: *const config.TuningConfig, reg: *const config.WeaponReg) bool {
    for (cfg.fields[0..cfg.field_count]) |*fr| {
        if (!isShadowRoot(fr.root_obj)) continue;
        if (config.weaponMatchRank(reg.leaf.slice(), reg.family.slice(), fr.target.slice()) != 0) return true;
    }
    return false;
}

fn applyShadowFieldsDirect(bundle: *const shadow.ShadowBundle, reg: *const config.WeaponReg, cfg: *const config.TuningConfig) u32 {
    var applied: u32 = 0;
    for ([3]u8{ 1, 2, 3 }) |rank| {
        for (cfg.fields[0..cfg.field_count]) |*fr| {
            if (!isShadowRoot(fr.root_obj)) continue;
            if (config.weaponMatchRank(reg.leaf.slice(), reg.family.slice(), fr.target.slice()) != rank) continue;
            const root_addr: Addr = switch (fr.root_obj) {
                .weapon_firing_data => bundle.wfdAddr(),
                .firing_function_data => bundle.ffdAddr(),
                .gun_sway_data => if (bundle.hasSway()) bundle.swayAddr() else 0,
                else => 0,
            };
            if (root_addr != 0 and reflect.patchPathDirect(root_addr, fr.path.slice(), fr.op == .mul, fr.value)) {
                applied += 1;
            }
        }
    }
    return applied;
}

fn applyShadowSide(
    orig_wfd: Addr,
    orig_ffd: Addr,
    orig_sway: Addr,
    side_mults: protocol.ShadowEbxMults,
    apply_fields: bool,
    reg: *const config.WeaponReg,
    cfg: *const config.TuningConfig,
    is_human: bool,
) u32 {
    if (!side_mults.hasHandlingActive() and !apply_fields) {
        shadow.deactivateShadowSide(orig_wfd, is_human);
        return 0;
    }
    const bundle = shadow.populateShadowFromVanilla(orig_wfd, orig_ffd, orig_sway, is_human) orelse return 0;
    var applied: u32 = 0;
    const ebx = side_mults.toHandlingEbx();
    applied += applyFfdEbxMode(true, bundle.ffdAddr(), ebx);
    if (bundle.hasSway()) {
        applied += applySwayEbxMode(true, bundle.swayAddr(), ebx);
    }
    if (apply_fields) {
        applied += applyShadowFieldsDirect(bundle, reg, cfg);
    }
    return applied;
}

fn applyProjEbx(proj: Addr, ebx: protocol.EbxMults) u32 {
    if (proj == 0) return 0;
    var applied: u32 = 0;
    if (!protocol.nearOne(ebx.grav) and reflect.patchPath(proj, "Gravity", true, ebx.grav)) applied += 1;
    if (!protocol.nearOne(ebx.drag) and reflect.patchPath(proj, "Drag", true, ebx.drag)) applied += 1;
    return applied;
}

fn applyModifierEbx(mod_ptr: Addr, ebx: protocol.EbxMults) u32 {
    if (mod_ptr == 0) return 0;
    var applied: u32 = 0;
    if (!protocol.nearOne(ebx.rof)) {
        if (reflect.patchPath(mod_ptr, "RateOfFire", true, ebx.rof)) applied += 1;
        if (reflect.patchPath(mod_ptr, "RateOfFireForBurst", true, ebx.rof)) applied += 1;
        if (ebx.rof > 0.0 and reflect.patchPath(mod_ptr, "AltBoltActionTime", true, 1.0 / @as(f64, ebx.rof))) applied += 1;
    }
    if (!protocol.nearOne(ebx.mag)) {
        if (reflect.patchPath(mod_ptr, "MagazineCapacity", true, ebx.mag)) applied += 1;
        if (reflect.patchPath(mod_ptr, "NumberOfMagazines", true, ebx.mag)) applied += 1;
    }
    if (!protocol.nearOne(ebx.reload)) {
        if (reflect.patchPath(mod_ptr, "AltReloadInfo.ReloadTime", true, ebx.reload)) applied += 1;
        if (reflect.patchPath(mod_ptr, "AltReloadInfo.ReloadTimeBulletsLeft", true, ebx.reload)) applied += 1;
        if (reflect.patchPath(mod_ptr, "AltReloadInfo.PostReloadDelay", true, ebx.reload)) applied += 1;
    }
    if (!protocol.nearOne(ebx.spread)) {
        if (reflect.patchPath(mod_ptr, "HorizontalModifier", true, ebx.spread)) applied += 1;
        if (reflect.patchPath(mod_ptr, "VerticalModifier", true, ebx.spread)) applied += 1;
    }
    if (!protocol.nearOne(ebx.speed)) {
        if (reflect.patchPath(mod_ptr, "InitialSpeed.x", true, ebx.speed)) applied += 1;
        if (reflect.patchPath(mod_ptr, "InitialSpeed.y", true, ebx.speed)) applied += 1;
        if (reflect.patchPath(mod_ptr, "InitialSpeed.z", true, ebx.speed)) applied += 1;
    }
    return applied;
}

pub fn applyWeaponEbxLocked(cfg: *const config.TuningConfig, reg: *const config.WeaponReg) u32 {
    if (!cfg.enabled) return 0;
    var applied: u32 = 0;

    const best_rule = config.findBestWeaponRule(cfg, reg);
    const sides = config.computeWeaponShadowSides(cfg, reg);
    const field_scope: protocol.TuningApplyTo = if (best_rule) |b| b.apply_to else cfg.global_weapon_apply_to;
    const has_shadow_fields = hasMatchingShadowFields(cfg, reg);
    const scoped_shadow_fields = has_shadow_fields and (field_scope == .human_only or field_scope == .bot_only);
    const use_handling_shadow = reg.wfd != 0 and reg.ffd != 0 and (sides.isHandlingSplit() or scoped_shadow_fields);

    if (use_handling_shadow) {
        const apply_fields_h = has_shadow_fields and field_scope != .bot_only;
        const apply_fields_b = has_shadow_fields and field_scope != .human_only;
        applied += applyShadowSide(reg.wfd, reg.ffd, reg.sway, sides.human, apply_fields_h, reg, cfg, true);
        applied += applyShadowSide(reg.wfd, reg.ffd, reg.sway, sides.bot, apply_fields_b, reg, cfg, false);

        if (reg.alt_wfd != 0 and reg.alt_ffd != 0 and reg.alt_wfd != reg.wfd) {
            applied += applyShadowSide(reg.alt_wfd, reg.alt_ffd, reg.alt_sway, sides.human, false, reg, cfg, true);
            applied += applyShadowSide(reg.alt_wfd, reg.alt_ffd, reg.alt_sway, sides.bot, false, reg, cfg, false);
        }
    } else {
        if (reg.wfd != 0) {
            shadow.deactivateShadowSide(reg.wfd, true);
            shadow.deactivateShadowSide(reg.wfd, false);
        }
        if (reg.alt_wfd != 0 and reg.alt_wfd != reg.wfd) {
            shadow.deactivateShadowSide(reg.alt_wfd, true);
            shadow.deactivateShadowSide(reg.alt_wfd, false);
        }
        const h_ebx = sides.human.toHandlingEbx();
        if (h_ebx.anyActive()) {
            applied += applyFfdEbxMode(false, reg.ffd, h_ebx);
            if (reg.alt_ffd != 0 and reg.alt_ffd != reg.ffd) {
                applied += applyFfdEbxMode(false, reg.alt_ffd, h_ebx);
            }
            applied += applySwayEbxMode(false, reg.sway, h_ebx);
            if (reg.alt_sway != 0 and reg.alt_sway != reg.sway) {
                applied += applySwayEbxMode(false, reg.alt_sway, h_ebx);
            }
            for (reg.alt_mods[0..reg.alt_mod_count]) |mod_ptr| {
                applied += applyModifierEbx(mod_ptr, h_ebx);
            }
        }
    }

    // Arbitrary Frostbite TypeInfo field rules: wildcard first, then family, then exact variant.
    // Applied BEFORE ShadowBulletData cloning so non-gravity/drag BulletEntityData rules propagate into bullet shadows.
    // When `use_handling_shadow` is active, WFD/FFD/GunSway rules were already applied per-side onto ShadowBundles.
    for ([3]u8{ 1, 2, 3 }) |rank| {
        for (cfg.fields[0..cfg.field_count]) |*fr| {
            if (use_handling_shadow and isShadowRoot(fr.root_obj)) continue;
            if (config.weaponMatchRank(reg.leaf.slice(), reg.family.slice(), fr.target.slice()) != rank) continue;
            if (fr.root_obj == .weapon_modifier) {
                for (reg.alt_mods[0..reg.alt_mod_count]) |mod_ptr| {
                    if (reflect.patchPath(mod_ptr, fr.path.slice(), fr.op == .mul, fr.value)) {
                        applied += 1;
                    }
                }
            } else {
                const root = reg.rootObj(fr.root_obj);
                if (root != 0 and reflect.patchPath(root, fr.path.slice(), fr.op == .mul, fr.value)) {
                    applied += 1;
                }
            }
        }
    }

    // Phase 3 Ballistics (`Gravity` + `Drag`):
    // - When Human vs Bot differ (`isBallisticsSplit()`), clone per-side `ShadowBulletData` and bind at spawn/init.
    // - When identical (`both`), patch vanilla `BulletEntityData` in-place via SnapshotStore.
    const owner_key: Addr = if (reg.unlock_asset != 0) reg.unlock_asset else reg.sw_data;
    const projs = reg.uniqueProjs();
    if (sides.isBallisticsSplit()) {
        for (projs) |p| {
            if (p == 0) continue;
            if (sides.human.hasBallisticsActive()) {
                if (shadow.populateShadowBullet(p, owner_key, sides.human.grav, sides.human.drag, true) != null) applied += 1;
            } else {
                shadow.deactivateShadowBulletSide(p, owner_key, true);
            }
            if (sides.bot.hasBallisticsActive()) {
                if (shadow.populateShadowBullet(p, owner_key, sides.bot.grav, sides.bot.drag, false) != null) applied += 1;
            } else {
                shadow.deactivateShadowBulletSide(p, owner_key, false);
            }
        }
    } else {
        const b_ebx: protocol.EbxMults = .{ .grav = sides.human.grav, .drag = sides.human.drag };
        for (projs) |p| {
            if (p == 0) continue;
            shadow.deactivateShadowBulletSide(p, owner_key, true);
            shadow.deactivateShadowBulletSide(p, owner_key, false);
            if (sides.human.hasBallisticsActive()) {
                applied += applyProjEbx(p, b_ebx);
            }
        }
    }
    return applied;
}
