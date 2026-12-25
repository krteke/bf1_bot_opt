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

// ---- Runtime Numerical Tuning Shared Schema (`bf1bot_tuning.cfg`) ----

pub const TUNING_FILENAME = "bf1bot_tuning.cfg";
pub const WEAPONS_LIVE_FILENAME = "bf1bot_weapons_live.json";
pub const TUNING_MAX_WEAPONS: usize = 64;
pub const TUNING_MAX_FIELDS: usize = 128;
pub const TUNING_MAX_MOBILITY: usize = 64;

pub const TuningFlag = struct {
    pub const ENABLED: u32 = 1 << 0;
    pub const HAS_WEAPONS: u32 = 1 << 1;
    pub const HAS_FIELDS: u32 = 1 << 2;
    pub const HAS_SHADOWS: u32 = 1 << 3;
    pub const HAS_PHASE3: u32 = 1 << 4;
    pub const HAS_SURVIVAL: u32 = 1 << 5;
};

pub const TuningRoot = enum(u8) {
    weapon_firing_data = 0,
    firing_function_data = 1,
    gun_sway_data = 2,
    bullet_entity_data = 3,
    explosion_entity_data = 4,
    soldier_weapon_data = 5,
    custom_weapon_data = 6,
    secondary_projectile_data = 7,
    alt_firing_function_data = 8,
    alt_projectile_data = 9,
    weapon_modifier = 10,

    pub fn name(self: TuningRoot) []const u8 {
        return switch (self) {
            .weapon_firing_data => "WeaponFiringData",
            .firing_function_data => "FiringFunctionData",
            .gun_sway_data => "GunSwayData",
            .bullet_entity_data => "BulletEntityData",
            .explosion_entity_data => "ExplosionEntityData",
            .soldier_weapon_data => "SoldierWeaponData",
            .custom_weapon_data => "CustomWeaponData",
            .secondary_projectile_data => "SecondaryProjectileData",
            .alt_firing_function_data => "AltFiringFunctionData",
            .alt_projectile_data => "AltProjectileData",
            .weapon_modifier => "WeaponModifier",
        };
    }

    pub fn parse(s: []const u8) ?TuningRoot {
        if (std.ascii.eqlIgnoreCase(s, "WeaponFiringData")) return .weapon_firing_data;
        if (std.ascii.eqlIgnoreCase(s, "FiringFunctionData")) return .firing_function_data;
        if (std.ascii.eqlIgnoreCase(s, "GunSwayData")) return .gun_sway_data;
        if (std.ascii.eqlIgnoreCase(s, "BulletEntityData") or
            std.ascii.eqlIgnoreCase(s, "ProjectileEntityData")) return .bullet_entity_data;
        if (std.ascii.eqlIgnoreCase(s, "ExplosionEntityData") or
            std.ascii.eqlIgnoreCase(s, "VeniceExplosionEntityData")) return .explosion_entity_data;
        if (std.ascii.eqlIgnoreCase(s, "SoldierWeaponData")) return .soldier_weapon_data;
        if (std.ascii.eqlIgnoreCase(s, "CustomWeaponData") or
            std.ascii.eqlIgnoreCase(s, "CustomWeaponType")) return .custom_weapon_data;
        if (std.ascii.eqlIgnoreCase(s, "SecondaryProjectileData")) return .secondary_projectile_data;
        if (std.ascii.eqlIgnoreCase(s, "AltFiringFunctionData")) return .alt_firing_function_data;
        if (std.ascii.eqlIgnoreCase(s, "AltProjectileData")) return .alt_projectile_data;
        if (std.ascii.eqlIgnoreCase(s, "WeaponModifier") or
            std.ascii.eqlIgnoreCase(s, "WeaponModifierBase")) return .weapon_modifier;
        return null;
    }
};

pub const TuningApplyTo = enum(u8) {
    both = 0,
    human_only = 1,
    bot_only = 2,
    split = 3,

    pub fn name(self: TuningApplyTo) []const u8 {
        return switch (self) {
            .both => "both",
            .human_only => "human_only",
            .bot_only => "bot_only",
            .split => "split",
        };
    }

    pub fn parse(s: []const u8) TuningApplyTo {
        if (std.ascii.eqlIgnoreCase(s, "human_only")) return .human_only;
        if (std.ascii.eqlIgnoreCase(s, "bot_only")) return .bot_only;
        if (std.ascii.eqlIgnoreCase(s, "split")) return .split;
        return .both;
    }
};

pub const TuningFieldOp = enum(u8) {
    set = 0,
    mul = 1,

    pub fn name(self: TuningFieldOp) []const u8 {
        return switch (self) {
            .set => "set",
            .mul => "mul",
        };
    }

    pub fn parse(s: []const u8) TuningFieldOp {
        return if (std.ascii.eqlIgnoreCase(s, "mul")) .mul else .set;
    }
};

pub const CombatMults = struct {
    dmg_h: f32 = 1.0,
    dmg_b: f32 = 1.0,
    br_h: f32 = 1.0,
    br_b: f32 = 1.0,
    bd_h: f32 = 1.0,
    bd_b: f32 = 1.0,
    bi_h: f32 = 1.0,
    bi_b: f32 = 1.0,

    pub inline fn mul(self: CombatMults, other: CombatMults) CombatMults {
        return .{
            .dmg_h = self.dmg_h * other.dmg_h,
            .dmg_b = self.dmg_b * other.dmg_b,
            .br_h = self.br_h * other.br_h,
            .br_b = self.br_b * other.br_b,
            .bd_h = self.bd_h * other.bd_h,
            .bd_b = self.bd_b * other.bd_b,
            .bi_h = self.bi_h * other.bi_h,
            .bi_b = self.bi_b * other.bi_b,
        };
    }

    pub inline fn hasDamage(self: CombatMults) bool {
        return !nearOne(self.dmg_h) or !nearOne(self.dmg_b);
    }

    pub inline fn hasExplosion(self: CombatMults) bool {
        return !nearOne(self.br_h) or !nearOne(self.br_b) or
            !nearOne(self.bd_h) or !nearOne(self.bd_b) or
            !nearOne(self.bi_h) or !nearOne(self.bi_b);
    }
};

pub const EbxMults = struct {
    rof: f32 = 1.0,
    mag: f32 = 1.0,
    reload: f32 = 1.0,
    overheat: f32 = 1.0,
    recoil: f32 = 1.0,
    spread: f32 = 1.0,
    speed: f32 = 1.0,
    grav: f32 = 1.0,
    drag: f32 = 1.0,

    pub inline fn mul(self: EbxMults, other: EbxMults) EbxMults {
        return .{
            .rof = self.rof * other.rof,
            .mag = self.mag * other.mag,
            .reload = self.reload * other.reload,
            .overheat = self.overheat * other.overheat,
            .recoil = self.recoil * other.recoil,
            .spread = self.spread * other.spread,
            .speed = self.speed * other.speed,
            .grav = self.grav * other.grav,
            .drag = self.drag * other.drag,
        };
    }

    pub inline fn anyActive(self: EbxMults) bool {
        return !nearOne(self.rof) or !nearOne(self.mag) or !nearOne(self.reload) or
            !nearOne(self.overheat) or !nearOne(self.recoil) or !nearOne(self.spread) or
            !nearOne(self.speed) or !nearOne(self.grav) or !nearOne(self.drag);
    }

    pub inline fn toShadow(self: EbxMults) ShadowEbxMults {
        return .{
            .rof = self.rof,
            .mag = self.mag,
            .reload = self.reload,
            .overheat = self.overheat,
            .recoil = self.recoil,
            .spread = self.spread,
            .speed = self.speed,
            .grav = self.grav,
            .drag = self.drag,
        };
    }
};

/// Phase 2 + Phase 3 Shadow-Copy isolated weapon handling & ballistics channels:
/// - `rof/mag/reload/overheat/recoil/spread/speed`: isolated per `WeaponFiring*` via cloned
///   `WeaponFiringData` / `FiringFunctionData` / `GunSwayData` (`ShadowBundle`).
/// - `grav/drag`: isolated per bullet instance at spawn/init via cloned `BulletEntityData`
///   (`ShadowBulletBundle`) without touching network-ghosted `FiringFunctionData+0xE0`.
pub const ShadowEbxMults = struct {
    rof: f32 = 1.0,
    mag: f32 = 1.0,
    reload: f32 = 1.0,
    overheat: f32 = 1.0,
    recoil: f32 = 1.0,
    spread: f32 = 1.0,
    speed: f32 = 1.0,
    grav: f32 = 1.0,
    drag: f32 = 1.0,

    pub inline fn mul(self: ShadowEbxMults, other: ShadowEbxMults) ShadowEbxMults {
        return .{
            .rof = self.rof * other.rof,
            .mag = self.mag * other.mag,
            .reload = self.reload * other.reload,
            .overheat = self.overheat * other.overheat,
            .recoil = self.recoil * other.recoil,
            .spread = self.spread * other.spread,
            .speed = self.speed * other.speed,
            .grav = self.grav * other.grav,
            .drag = self.drag * other.drag,
        };
    }

    pub inline fn hasHandlingActive(self: ShadowEbxMults) bool {
        return !nearOne(self.rof) or !nearOne(self.mag) or !nearOne(self.reload) or
            !nearOne(self.overheat) or !nearOne(self.recoil) or !nearOne(self.spread) or
            !nearOne(self.speed);
    }

    pub inline fn hasBallisticsActive(self: ShadowEbxMults) bool {
        return !nearOne(self.grav) or !nearOne(self.drag);
    }

    pub inline fn anyActive(self: ShadowEbxMults) bool {
        return self.hasHandlingActive() or self.hasBallisticsActive();
    }

    pub inline fn handlingEqlApprox(self: ShadowEbxMults, other: ShadowEbxMults) bool {
        return @abs(self.rof - other.rof) < 1e-4 and
            @abs(self.mag - other.mag) < 1e-4 and
            @abs(self.reload - other.reload) < 1e-4 and
            @abs(self.overheat - other.overheat) < 1e-4 and
            @abs(self.recoil - other.recoil) < 1e-4 and
            @abs(self.spread - other.spread) < 1e-4 and
            @abs(self.speed - other.speed) < 1e-4;
    }

    pub inline fn ballisticsEqlApprox(self: ShadowEbxMults, other: ShadowEbxMults) bool {
        return @abs(self.grav - other.grav) < 1e-4 and
            @abs(self.drag - other.drag) < 1e-4;
    }

    pub inline fn eqlApprox(self: ShadowEbxMults, other: ShadowEbxMults) bool {
        return self.handlingEqlApprox(other) and self.ballisticsEqlApprox(other);
    }

    pub inline fn toEbx(self: ShadowEbxMults) EbxMults {
        return .{
            .rof = self.rof,
            .mag = self.mag,
            .reload = self.reload,
            .overheat = self.overheat,
            .recoil = self.recoil,
            .spread = self.spread,
            .speed = self.speed,
            .grav = self.grav,
            .drag = self.drag,
        };
    }

    pub inline fn toHandlingEbx(self: ShadowEbxMults) EbxMults {
        return .{
            .rof = self.rof,
            .mag = self.mag,
            .reload = self.reload,
            .overheat = self.overheat,
            .recoil = self.recoil,
            .spread = self.spread,
            .speed = self.speed,
            .grav = 1.0,
            .drag = 1.0,
        };
    }
};

pub const ResolvedShadowSides = struct {
    human: ShadowEbxMults = .{},
    bot: ShadowEbxMults = .{},

    pub inline fn isSplit(self: ResolvedShadowSides) bool {
        return !self.human.eqlApprox(self.bot);
    }

    pub inline fn isHandlingSplit(self: ResolvedShadowSides) bool {
        return !self.human.handlingEqlApprox(self.bot);
    }

    pub inline fn isBallisticsSplit(self: ResolvedShadowSides) bool {
        return !self.human.ballisticsEqlApprox(self.bot);
    }
};

pub const MobilityMults = struct {
    move_h: f32 = 1.0,
    move_b: f32 = 1.0,
    sprint_h: f32 = 1.0,
    sprint_b: f32 = 1.0,
    jump_h: f32 = 1.0,
    jump_b: f32 = 1.0,

    pub inline fn mul(self: MobilityMults, other: MobilityMults) MobilityMults {
        return .{
            .move_h = self.move_h * other.move_h,
            .move_b = self.move_b * other.move_b,
            .sprint_h = self.sprint_h * other.sprint_h,
            .sprint_b = self.sprint_b * other.sprint_b,
            .jump_h = self.jump_h * other.jump_h,
            .jump_b = self.jump_b * other.jump_b,
        };
    }

    pub inline fn anyActive(self: MobilityMults) bool {
        return !nearOne(self.move_h) or !nearOne(self.move_b) or
            !nearOne(self.sprint_h) or !nearOne(self.sprint_b) or
            !nearOne(self.jump_h) or !nearOne(self.jump_b);
    }

    pub inline fn forSide(self: MobilityMults, is_human: bool) [3]f32 {
        return if (is_human)
            .{ self.move_h, self.sprint_h, self.jump_h }
        else
            .{ self.move_b, self.sprint_b, self.jump_b };
    }
};

pub const SurvivalConfig = struct {
    god_h: bool = false,
    god_b: bool = false,
    no_fall_h: bool = false,
    no_fall_b: bool = false,
    dmg_taken_h: f32 = 1.0,
    dmg_taken_b: f32 = 1.0,
    max_hp_h: f32 = 1.0,
    max_hp_b: f32 = 1.0,

    pub inline fn hasDamageRule(self: SurvivalConfig) bool {
        return self.god_h or self.god_b or
            self.no_fall_h or self.no_fall_b or
            !nearOne(self.dmg_taken_h) or !nearOne(self.dmg_taken_b);
    }

    pub inline fn hasMaxHealth(self: SurvivalConfig) bool {
        return !nearOne(self.max_hp_h) or !nearOne(self.max_hp_b);
    }

    pub inline fn anyActive(self: SurvivalConfig) bool {
        return self.hasDamageRule() or self.hasMaxHealth();
    }
};

pub const Phase3Globals = struct {
    veh_dmg_h: f32 = 1.0,
    veh_dmg_b: f32 = 1.0,
    mobility: MobilityMults = .{},
    survival: SurvivalConfig = .{},

    pub inline fn hasVehicleDamage(self: Phase3Globals) bool {
        return !nearOne(self.veh_dmg_h) or !nearOne(self.veh_dmg_b);
    }

    pub inline fn hasMobility(self: Phase3Globals) bool {
        return self.mobility.anyActive();
    }

    pub inline fn hasSurvivalDamage(self: Phase3Globals) bool {
        return self.survival.hasDamageRule();
    }

    pub inline fn hasMaxHealth(self: Phase3Globals) bool {
        return self.survival.hasMaxHealth();
    }
};

pub fn resolveSidePair(apply_to: TuningApplyTo, primary: ShadowEbxMults, bot_override: ShadowEbxMults) ResolvedShadowSides {
    return switch (apply_to) {
        .both => .{ .human = primary, .bot = primary },
        .human_only => .{ .human = primary, .bot = .{} },
        .bot_only => .{ .human = .{}, .bot = bot_override },
        .split => .{ .human = primary, .bot = bot_override },
    };
}

pub fn resolveEffectiveShadowSides(
    global_apply: TuningApplyTo,
    global_h: ShadowEbxMults,
    global_b: ShadowEbxMults,
    rule_apply: ?TuningApplyTo,
    rule_h: ShadowEbxMults,
    rule_b: ShadowEbxMults,
) ResolvedShadowSides {
    const g = resolveSidePair(global_apply, global_h, global_b);
    if (rule_apply) |ra| {
        const r = resolveSidePair(ra, rule_h, rule_b);
        return .{
            .human = g.human.mul(r.human),
            .bot = g.bot.mul(r.bot),
        };
    }
    return g;
}

pub const TuningFloatRange = struct {
    global_key: []const u8,
    weapon_key: []const u8,
    min: f32,
    max: f32,
};

/// Canonical 17 float tuning channels shared between `dinput8.dll` and `bf1-panel`.
/// Order matches the pipe-delimited columns in `weapon|target|apply_to|...`.
/// Upper cap is a generous f32-overflow guard rather than an artificial gameplay limit;
/// `rof`/`mag` keep a positive floor (0.001) to prevent divide-by-zero or empty-mag locks.
pub const TUNING_CHANNELS = [_]TuningFloatRange{
    .{ .global_key = "damage_human", .weapon_key = "dmg_h", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "damage_bot", .weapon_key = "dmg_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "blast_radius_human", .weapon_key = "br_h", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "blast_radius_bot", .weapon_key = "br_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "blast_damage_human", .weapon_key = "bd_h", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "blast_damage_bot", .weapon_key = "bd_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "blast_impulse_human", .weapon_key = "bi_h", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "blast_impulse_bot", .weapon_key = "bi_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "rof_mult", .weapon_key = "rof", .min = 0.001, .max = 100000.0 },
    .{ .global_key = "mag_mult", .weapon_key = "mag", .min = 0.001, .max = 100000.0 },
    .{ .global_key = "reload_mult", .weapon_key = "reload", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "overheat_mult", .weapon_key = "overheat", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "recoil_mult", .weapon_key = "recoil", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "spread_mult", .weapon_key = "spread", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "speed_mult", .weapon_key = "speed", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "gravity_mult", .weapon_key = "grav", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "drag_mult", .weapon_key = "drag", .min = 0.0, .max = 100000.0 },
};

/// Optional 9 trailing columns on `weapon|...` (v2 = first 6, v3 = all 9) and matching `global.*_bot`
/// keys for independent bot-side Shadow Copy multipliers when `apply_to` is `bot_only` or `split`.
pub const TUNING_BOT_EBX_CHANNELS = [_]TuningFloatRange{
    .{ .global_key = "rof_mult_bot", .weapon_key = "rof_b", .min = 0.001, .max = 100000.0 },
    .{ .global_key = "mag_mult_bot", .weapon_key = "mag_b", .min = 0.001, .max = 100000.0 },
    .{ .global_key = "reload_mult_bot", .weapon_key = "reload_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "overheat_mult_bot", .weapon_key = "overheat_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "recoil_mult_bot", .weapon_key = "recoil_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "spread_mult_bot", .weapon_key = "spread_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "speed_mult_bot", .weapon_key = "speed_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "gravity_mult_bot", .weapon_key = "grav_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "drag_mult_bot", .weapon_key = "drag_b", .min = 0.0, .max = 100000.0 },
};

/// Phase 3 global channels: Vehicle/Horse incoming damage scaling + CharacterPhysicsEntity mobility.
pub const TUNING_PHASE3_GLOBALS = [_]TuningFloatRange{
    .{ .global_key = "vehicle_damage_human", .weapon_key = "veh_dmg_h", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "vehicle_damage_bot", .weapon_key = "veh_dmg_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "move_speed_human", .weapon_key = "move_h", .min = 0.05, .max = 20.0 },
    .{ .global_key = "move_speed_bot", .weapon_key = "move_b", .min = 0.05, .max = 20.0 },
    .{ .global_key = "sprint_speed_human", .weapon_key = "sprint_h", .min = 0.05, .max = 20.0 },
    .{ .global_key = "sprint_speed_bot", .weapon_key = "sprint_b", .min = 0.05, .max = 20.0 },
    .{ .global_key = "jump_height_human", .weapon_key = "jump_h", .min = 0.05, .max = 50.0 },
    .{ .global_key = "jump_height_bot", .weapon_key = "jump_b", .min = 0.05, .max = 50.0 },
};

/// Per-held-weapon mobility linkage columns on `mobility|target|move_h|move_b|sprint_h|sprint_b|jump_h|jump_b`.
pub const TUNING_MOBILITY_CHANNELS = TUNING_PHASE3_GLOBALS[2..8];

/// Character survival global switches & multipliers (`global.*` in `bf1bot_tuning.cfg`).
pub const TUNING_SURVIVAL_BOOLS = [_][]const u8{
    "god_mode_human",
    "god_mode_bot",
    "no_fall_damage_human",
    "no_fall_damage_bot",
};

pub const TUNING_SURVIVAL_FLOATS = [_]TuningFloatRange{
    .{ .global_key = "damage_taken_human", .weapon_key = "dmg_taken_h", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "damage_taken_bot", .weapon_key = "dmg_taken_b", .min = 0.0, .max = 100000.0 },
    .{ .global_key = "max_health_human", .weapon_key = "max_hp_h", .min = 0.05, .max = 100.0 },
    .{ .global_key = "max_health_bot", .weapon_key = "max_hp_b", .min = 0.05, .max = 100.0 },
};

pub const TUNING_WEAPON_COLS: usize = 3 + TUNING_CHANNELS.len; // 20 (v1)
pub const TUNING_WEAPON_COLS_V2: usize = TUNING_WEAPON_COLS + 6; // 26 (v2)
pub const TUNING_WEAPON_COLS_V3: usize = TUNING_WEAPON_COLS + TUNING_BOT_EBX_CHANNELS.len; // 29 (v3)
pub const TUNING_MOBILITY_COLS: usize = 2 + TUNING_MOBILITY_CHANNELS.len; // 8

/// Canonical boolean flag parser shared by `dinput8.dll` and `bf1-panel`.
/// Accepts `true`/`yes`/`on` (case-insensitive), `false`/`no`/`off`, and base-10 integers (non-zero = true).
pub fn parseBoolFlag(raw: []const u8, default: bool) bool {
    const t = std.mem.trim(u8, raw, " \t\r\n");
    if (t.len == 0) return default;
    if (std.ascii.eqlIgnoreCase(t, "true") or
        std.ascii.eqlIgnoreCase(t, "yes") or
        std.ascii.eqlIgnoreCase(t, "on")) return true;
    if (std.ascii.eqlIgnoreCase(t, "false") or
        std.ascii.eqlIgnoreCase(t, "no") or
        std.ascii.eqlIgnoreCase(t, "off")) return false;
    if (std.fmt.parseInt(i64, t, 10)) |n| return n != 0 else |_| {}
    return default;
}

/// Strips a leading `"U_"` (case-insensitive) for weapon variant alias comparison.
/// Leaves wildcards (`"*"`) and short names untouched.
pub fn stripWeaponPrefix(s: []const u8) []const u8 {
    if (s.len > 2 and std.ascii.startsWithIgnoreCase(s, "U_")) return s[2..];
    return s;
}

/// Returns true when two tuning targets resolve to the same weapon variant in the DLL
/// (case-insensitive, ignoring an optional `"U_"` prefix).
pub fn tuningTargetsAlias(a: []const u8, b: []const u8) bool {
    const ta = std.mem.trim(u8, a, " \t\r\n");
    const tb = std.mem.trim(u8, b, " \t\r\n");
    if (ta.len == 0 or tb.len == 0) return false;
    if (std.ascii.eqlIgnoreCase(ta, tb)) return true;
    if (std.mem.eql(u8, ta, "*") or std.mem.eql(u8, tb, "*")) return false;
    return std.ascii.eqlIgnoreCase(stripWeaponPrefix(ta), stripWeaponPrefix(tb));
}

pub inline fn nearOne(v: f32) bool {
    return @abs(v - 1.0) < 1e-4;
}

pub inline fn clampF32(v: f32, lo: f32, hi: f32, fallback: f32) f32 {
    if (!std.math.isFinite(v)) return fallback;
    return @max(lo, @min(hi, v));
}

pub fn isValidTuningTarget(s: []const u8) bool {
    if (s.len == 0 or s.len > 63) return false;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '*' and c != '-') return false;
    }
    return true;
}

pub fn isValidFieldPath(s: []const u8) bool {
    if (s.len == 0 or s.len > 126) return false;
    if (std.mem.find(u8, s, "..") != null) return false;
    if (s[0] == '.' or s[s.len - 1] == '.') return false;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.') return false;
    }
    return true;
}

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

    try std.testing.expectEqual(@as(usize, 17), TUNING_CHANNELS.len);
    try std.testing.expectEqual(TuningRoot.bullet_entity_data, TuningRoot.parse("ProjectileEntityData").?);
    try std.testing.expectEqual(TuningRoot.explosion_entity_data, TuningRoot.parse("VeniceExplosionEntityData").?);
    try std.testing.expectEqual(TuningRoot.custom_weapon_data, TuningRoot.parse("CustomWeaponType").?);
    try std.testing.expectEqual(TuningRoot.alt_firing_function_data, TuningRoot.parse("AltFiringFunctionData").?);
    try std.testing.expectEqual(TuningRoot.alt_projectile_data, TuningRoot.parse("AltProjectileData").?);
    try std.testing.expectEqual(TuningRoot.secondary_projectile_data, TuningRoot.parse("SecondaryProjectileData").?);
    try std.testing.expectEqual(TuningRoot.weapon_modifier, TuningRoot.parse("WeaponModifier").?);
    try std.testing.expect(TuningRoot.parse("BogusData") == null);
    try std.testing.expect(isValidTuningTarget("U_MP18_Factory"));
    try std.testing.expect(isValidTuningTarget("*"));
    try std.testing.expect(!isValidTuningTarget("bad/path"));
    try std.testing.expect(isValidFieldPath("FireLogic.RateOfFire"));
    try std.testing.expect(!isValidFieldPath("FireLogic..RateOfFire"));
    try std.testing.expect(!isValidFieldPath(".Leading"));

    try std.testing.expect(parseBoolFlag("true", false));
    try std.testing.expect(parseBoolFlag("YES", false));
    try std.testing.expect(parseBoolFlag("on", false));
    try std.testing.expect(parseBoolFlag("1", false));
    try std.testing.expect(parseBoolFlag("2", false));
    try std.testing.expect(!parseBoolFlag("false", true));
    try std.testing.expect(!parseBoolFlag("0", true));
    try std.testing.expect(!parseBoolFlag("off", true));
    try std.testing.expectEqual(true, parseBoolFlag("bogus", true));

    try std.testing.expect(tuningTargetsAlias("U_MP18_Factory", "MP18_Factory"));
    try std.testing.expect(tuningTargetsAlias("mp18_factory", "u_mp18_factory"));
    try std.testing.expect(!tuningTargetsAlias("MP18", "U_MP18_Factory"));
    try std.testing.expect(!tuningTargetsAlias("*", "U_MP18_Factory"));
    try std.testing.expect(tuningTargetsAlias("*", "*"));

    // Phase 2 + Phase 3 Shadow Copy side resolution
    try std.testing.expectEqual(@as(usize, 9), TUNING_BOT_EBX_CHANNELS.len);
    try std.testing.expectEqual(@as(usize, 8), TUNING_PHASE3_GLOBALS.len);
    try std.testing.expectEqual(@as(usize, 6), TUNING_MOBILITY_CHANNELS.len);
    try std.testing.expectEqual(@as(usize, 26), TUNING_WEAPON_COLS_V2);
    try std.testing.expectEqual(@as(usize, 29), TUNING_WEAPON_COLS_V3);
    try std.testing.expectEqual(@as(usize, 8), TUNING_MOBILITY_COLS);
    const s_both = resolveEffectiveShadowSides(.both, .{ .rof = 1.5, .grav = 0.5 }, .{}, null, .{}, .{});
    try std.testing.expect(!s_both.isSplit());
    try std.testing.expect(!s_both.isHandlingSplit());
    try std.testing.expect(!s_both.isBallisticsSplit());
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), s_both.human.rof, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), s_both.bot.rof, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s_both.human.grav, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s_both.bot.grav, 0.0001);

    const s_ho = resolveEffectiveShadowSides(.both, .{ .mag = 2.0 }, .{}, .human_only, .{ .rof = 1.5, .recoil = 0.2, .speed = 2.5, .grav = 0.1 }, .{});
    try std.testing.expect(s_ho.isSplit());
    try std.testing.expect(s_ho.isHandlingSplit());
    try std.testing.expect(s_ho.isBallisticsSplit());
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), s_ho.human.rof, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), s_ho.human.mag, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), s_ho.human.recoil, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), s_ho.human.speed, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), s_ho.human.grav, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), s_ho.bot.rof, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), s_ho.bot.mag, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), s_ho.bot.recoil, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), s_ho.bot.speed, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), s_ho.bot.grav, 0.0001);

    const s_ball_only = resolveEffectiveShadowSides(.both, .{}, .{}, .human_only, .{ .grav = 0.25, .drag = 0.0 }, .{});
    try std.testing.expect(!s_ball_only.isHandlingSplit());
    try std.testing.expect(s_ball_only.isBallisticsSplit());

    const s_split = resolveEffectiveShadowSides(
        .human_only,
        .{ .rof = 1.2 },
        .{},
        .split,
        .{ .mag = 2.0, .drag = 0.5 },
        .{ .rof = 0.5, .recoil = 1.8, .drag = 2.0 },
    );
    try std.testing.expect(s_split.isSplit());
    try std.testing.expectApproxEqAbs(@as(f32, 1.2), s_split.human.rof, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), s_split.human.mag, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s_split.human.drag, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s_split.bot.rof, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.8), s_split.bot.recoil, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), s_split.bot.drag, 0.0001);

    // Phase 3 mobility combination
    const m_glob: MobilityMults = .{ .move_h = 1.2, .sprint_h = 1.5, .jump_h = 2.0, .move_b = 0.8 };
    const m_wep: MobilityMults = .{ .move_h = 1.5, .jump_b = 1.25 };
    const m_eff = m_glob.mul(m_wep);
    try std.testing.expect(m_eff.anyActive());
    const mh = m_eff.forSide(true);
    const mb = m_eff.forSide(false);
    try std.testing.expectApproxEqAbs(@as(f32, 1.8), mh[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), mh[1], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), mh[2], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), mb[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), mb[1], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.25), mb[2], 0.0001);

    // Character survival config invariants
    try std.testing.expectEqual(@as(usize, 4), TUNING_SURVIVAL_BOOLS.len);
    try std.testing.expectEqual(@as(usize, 4), TUNING_SURVIVAL_FLOATS.len);
    const surv_default: SurvivalConfig = .{};
    try std.testing.expect(!surv_default.anyActive());
    try std.testing.expect(!surv_default.hasDamageRule());
    try std.testing.expect(!surv_default.hasMaxHealth());
    const surv_no_fall: SurvivalConfig = .{ .no_fall_h = true };
    try std.testing.expect(surv_no_fall.hasDamageRule());
    try std.testing.expect(!surv_no_fall.hasMaxHealth());
    try std.testing.expect(surv_no_fall.anyActive());
    const surv_hp: SurvivalConfig = .{ .max_hp_h = 3.0 };
    try std.testing.expect(!surv_hp.hasDamageRule());
    try std.testing.expect(surv_hp.hasMaxHealth());
    try std.testing.expect(surv_hp.anyActive());
    const surv_dmg: SurvivalConfig = .{ .dmg_taken_b = 0.5 };
    try std.testing.expect(surv_dmg.hasDamageRule());
}
