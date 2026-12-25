import type {
  CatalogItem,
  LiveWeaponInfo,
  LiveWeaponOrig,
  TuningFieldOp,
  TuningFieldRule,
  TuningGlobal,
  TuningMobilityRule,
  TuningRootObj,
  TuningWeaponRule,
} from './types';

export type WeaponArchetypeId =
  | 'ballistic_std'
  | 'ballistic_overheat'
  | 'ballistic_shotgun'
  | 'ballistic_bolt'
  | 'flamethrower'
  | 'dual_mode'
  | 'explosive_launcher'
  | 'grenade_flare'
  | 'deployable_pack'
  | 'melee'
  | 'gadget_utility';

export type ShadowBotChannelKey =
  | 'rof_b'
  | 'mag_b'
  | 'reload_b'
  | 'overheat_b'
  | 'recoil_b'
  | 'spread_b'
  | 'speed_b'
  | 'grav_b'
  | 'drag_b';
export type GlobalBotEbxKey =
  | 'rof_mult_bot'
  | 'mag_mult_bot'
  | 'reload_mult_bot'
  | 'overheat_mult_bot'
  | 'recoil_mult_bot'
  | 'spread_mult_bot'
  | 'speed_mult_bot'
  | 'gravity_mult_bot'
  | 'drag_mult_bot';
export type GlobalNumericKey = {
  [K in keyof TuningGlobal]: TuningGlobal[K] extends number ? K : never;
}[keyof TuningGlobal];
export type MobilityChannelKey = Exclude<keyof TuningMobilityRule, 'target'>;

export type WeaponChannelKey =
  | 'dmg_h'
  | 'dmg_b'
  | 'br_h'
  | 'br_b'
  | 'bd_h'
  | 'bd_b'
  | 'bi_h'
  | 'bi_b'
  | 'rof'
  | 'mag'
  | 'reload'
  | 'overheat'
  | 'recoil'
  | 'spread'
  | 'speed'
  | 'grav'
  | 'drag'
  | ShadowBotChannelKey;

export interface EbxChannelSpec {
  key: 'rof' | 'mag' | 'reload' | 'overheat' | 'recoil' | 'spread' | 'speed' | 'grav' | 'drag';
  globalKey: GlobalNumericKey;
  shadowIsolated: boolean;
  botKey?: ShadowBotChannelKey;
  globalBotKey?: GlobalBotEbxKey;
  label: string;
  hint: string;
  min: number;
  sliderMax: number;
  step: number;
}

export const EBX_CHANNELS: EbxChannelSpec[] = [
  { key: 'rof', globalKey: 'rof_mult', shadowIsolated: true, botKey: 'rof_b', globalBotKey: 'rof_mult_bot', label: '射速倍率', hint: '>1 更快', min: 0.001, sliderMax: 5, step: 0.05 },
  { key: 'mag', globalKey: 'mag_mult', shadowIsolated: true, botKey: 'mag_b', globalBotKey: 'mag_mult_bot', label: '弹匣 / 携带量', hint: '>1 更多 · 即时刷新', min: 0.001, sliderMax: 5, step: 0.1 },
  { key: 'reload', globalKey: 'reload_mult', shadowIsolated: true, botKey: 'reload_b', globalBotKey: 'reload_mult_bot', label: '换弹时间', hint: '<1 更快', min: 0, sliderMax: 3, step: 0.05 },
  { key: 'overheat', globalKey: 'overheat_mult', shadowIsolated: true, botKey: 'overheat_b', globalBotKey: 'overheat_mult_bot', label: '过热热量', hint: '<1 更难过热', min: 0, sliderMax: 3, step: 0.05 },
  { key: 'recoil', globalKey: 'recoil_mult', shadowIsolated: true, botKey: 'recoil_b', globalBotKey: 'recoil_mult_bot', label: '后坐力', hint: '<1 更稳', min: 0, sliderMax: 3, step: 0.05 },
  { key: 'spread', globalKey: 'spread_mult', shadowIsolated: true, botKey: 'spread_b', globalBotKey: 'spread_mult_bot', label: '散布精度', hint: '<1 更准', min: 0, sliderMax: 3, step: 0.05 },
  { key: 'speed', globalKey: 'speed_mult', shadowIsolated: true, botKey: 'speed_b', globalBotKey: 'speed_mult_bot', label: '弹丸初速', hint: '>1 更快 · 双端隔离', min: 0, sliderMax: 4, step: 0.05 },
  { key: 'grav', globalKey: 'gravity_mult', shadowIsolated: true, botKey: 'grav_b', globalBotKey: 'gravity_mult_bot', label: '弹丸重力', hint: '0 无下坠 · 双端隔离', min: 0, sliderMax: 3, step: 0.05 },
  { key: 'drag', globalKey: 'drag_mult', shadowIsolated: true, botKey: 'drag_b', globalBotKey: 'drag_mult_bot', label: '空气阻力', hint: '0 无减速 · 双端隔离', min: 0, sliderMax: 3, step: 0.05 },
];

export const EBX_CHANNEL_MAP = Object.fromEntries(
  EBX_CHANNELS.map((c) => [c.key, c]),
) as Record<EbxChannelSpec['key'], EbxChannelSpec>;

export interface SpecialReflectField {
  id: string;
  label: string;
  desc: string;
  root_obj: TuningRootObj;
  path: string;
  op: TuningFieldOp;
  kind: 'mult' | 'bool_toggle';
  /** For `mult`: default is 1. For `bool_toggle`: `onValue` is written when toggled ON (e.g. 0 to disable bipod requirement, 1 to enable InstantHit). */
  onValue?: number;
  min?: number;
  max?: number;
  sliderMax?: number;
  step?: number;
  hint?: string;
  /** Optional Phase B live baseline key from `bf1bot_weapons_live.json::orig` */
  liveOrigKey?: keyof LiveWeaponOrig;
  liveUnit?: string;
  liveRoundInt?: boolean;
  /** Visual grouping: 'alt' renders under the dual-mode / secondary-mag card */
  group?: 'special' | 'alt';
}

export interface WeaponProfile {
  archetype: WeaponArchetypeId;
  badge: string;
  tagline: string;
  notice?: string;
  showDamage: boolean;
  showBlast: boolean;
  ebxKeys: EbxChannelSpec['key'][];
  ebxLabels?: Partial<Record<EbxChannelSpec['key'], { label?: string; hint?: string }>>;
  specialFields: SpecialReflectField[];
}

export const TUNING_ROOT_OBJS: TuningRootObj[] = [
  'WeaponFiringData',
  'FiringFunctionData',
  'GunSwayData',
  'BulletEntityData',
  'ExplosionEntityData',
  'SoldierWeaponData',
  'CustomWeaponData',
  'SecondaryProjectileData',
  'AltFiringFunctionData',
  'AltProjectileData',
  'WeaponModifier',
];

const FIELD_DEPLOY_TIME: SpecialReflectField = {
  id: 'deploy_time',
  label: '掏枪时间倍率',
  desc: 'WeaponFiringData.DeployTime（<1 掏枪更快）',
  root_obj: 'WeaponFiringData',
  path: 'DeployTime',
  op: 'mul',
  kind: 'mult',
  min: 0,
  sliderMax: 3,
  step: 0.05,
  hint: '<1 更快',
  liveOrigKey: 'deploy_time',
  liveUnit: 's',
};

const FIELD_FALLOFF_START: SpecialReflectField = {
  id: 'falloff_start',
  label: '伤害衰减起始距离',
  desc: 'BulletEntityData.DamageFalloffStartDistance（>1 延长满伤距离）',
  root_obj: 'BulletEntityData',
  path: 'DamageFalloffStartDistance',
  op: 'mul',
  kind: 'mult',
  min: 0,
  sliderMax: 5,
  step: 0.1,
  hint: '>1 衰减更晚',
  liveOrigKey: 'falloff_start',
  liveUnit: 'm',
};

const FIELD_FALLOFF_END: SpecialReflectField = {
  id: 'falloff_end',
  label: '伤害衰减终止距离',
  desc: 'BulletEntityData.DamageFalloffEndDistance',
  root_obj: 'BulletEntityData',
  path: 'DamageFalloffEndDistance',
  op: 'mul',
  kind: 'mult',
  min: 0,
  sliderMax: 5,
  step: 0.1,
  hint: '>1 衰减更缓',
  liveOrigKey: 'falloff_end',
  liveUnit: 'm',
};

const FIELD_BOLT_TIME: SpecialReflectField = {
  id: 'bolt_time',
  label: '拉栓动作时长',
  desc: 'FiringFunctionData.FireLogic.BoltAction.BoltActionTime（<1 拉栓更快）',
  root_obj: 'FiringFunctionData',
  path: 'FireLogic.BoltAction.BoltActionTime',
  op: 'mul',
  kind: 'mult',
  min: 0,
  sliderMax: 3,
  step: 0.05,
  hint: '<1 更快',
  liveOrigKey: 'bolt_time',
  liveUnit: 's',
};

const FIELD_ALT_ROF: SpecialReflectField = {
  id: 'alt_rof',
  label: '副模式 / 燃烧弹匣射速',
  desc: 'WeaponModifier.RateOfFire（独立覆盖副模式修饰器射速）',
  root_obj: 'WeaponModifier',
  path: 'RateOfFire',
  op: 'mul',
  kind: 'mult',
  min: 0.001,
  sliderMax: 5,
  step: 0.05,
  hint: '>1 更快',
  liveOrigKey: 'alt_rof',
  liveUnit: 'RPM',
  group: 'alt',
};

const FIELD_ALT_MAG: SpecialReflectField = {
  id: 'alt_mag',
  label: '副模式 / 燃烧弹匣容量',
  desc: 'WeaponModifier.MagazineCapacity（独立覆盖副弹匣装弹数）',
  root_obj: 'WeaponModifier',
  path: 'MagazineCapacity',
  op: 'mul',
  kind: 'mult',
  min: 0.001,
  sliderMax: 5,
  step: 0.1,
  hint: '>1 更多',
  liveOrigKey: 'alt_mag',
  liveUnit: '发',
  liveRoundInt: true,
  group: 'alt',
};

const FIELD_ALT_BOLT: SpecialReflectField = {
  id: 'alt_bolt',
  label: '副模式拉栓时长',
  desc: 'WeaponModifier.AltBoltActionTime（<1 副栓动模式拉栓更快）',
  root_obj: 'WeaponModifier',
  path: 'AltBoltActionTime',
  op: 'mul',
  kind: 'mult',
  min: 0,
  sliderMax: 3,
  step: 0.05,
  hint: '<1 更快',
  liveOrigKey: 'alt_bolt',
  liveUnit: 's',
  group: 'alt',
};

const FIELD_ALT_PROJ_DMG: SpecialReflectField = {
  id: 'alt_proj_dmg',
  label: '副弹丸起始伤害',
  desc: 'AltProjectileData.StartDamage（独立调节燃烧弹/副模式弹丸基础威力）',
  root_obj: 'AltProjectileData',
  path: 'StartDamage',
  op: 'mul',
  kind: 'mult',
  min: 0,
  sliderMax: 5,
  step: 0.1,
  hint: '>1 伤害更高',
  liveOrigKey: 'alt_start_damage',
  group: 'alt',
};

const FIELD_ALT_PROJ_GRAV: SpecialReflectField = {
  id: 'alt_proj_grav',
  label: '副弹丸重力下坠',
  desc: 'AltProjectileData.Gravity（0 无下坠）',
  root_obj: 'AltProjectileData',
  path: 'Gravity',
  op: 'mul',
  kind: 'mult',
  min: 0,
  sliderMax: 3,
  step: 0.05,
  hint: '0 无下坠',
  liveOrigKey: 'alt_gravity',
  group: 'alt',
};

const FIELD_NO_BIPOD: SpecialReflectField = {
  id: 'no_bipod',
  label: '免架枪站立开火',
  desc: 'SoldierWeaponData.SupportIsRequiredForShooting = 0（允许移动或站立直接开火）',
  root_obj: 'SoldierWeaponData',
  path: 'SupportIsRequiredForShooting',
  op: 'set',
  kind: 'bool_toggle',
  onValue: 0,
  liveOrigKey: 'support_req',
};

const FIELD_INSTANT_HIT: SpecialReflectField = {
  id: 'instant_hit',
  label: '激光瞬时命中 (Hitscan)',
  desc: 'BulletEntityData.InstantHit = 1（取消弹道飞行延迟）',
  root_obj: 'BulletEntityData',
  path: 'InstantHit',
  op: 'set',
  kind: 'bool_toggle',
  onValue: 1,
  liveOrigKey: 'instant_hit',
};

const FIELD_AUTO_REPLENISH: SpecialReflectField = {
  id: 'auto_replenish',
  label: '自动补给冷却时长',
  desc: 'FiringFunctionData.Ammo.AutoReplenishDelay（<1 补给更快）',
  root_obj: 'FiringFunctionData',
  path: 'Ammo.AutoReplenishDelay',
  op: 'mul',
  kind: 'mult',
  min: 0,
  sliderMax: 3,
  step: 0.05,
  hint: '<1 更快',
  liveOrigKey: 'auto_replenish',
  liveUnit: 's',
};

const SHOTGUN_PATTERNS = [
  'remingtonm10',
  'winchester1897',
  'winchesterm1897',
  'browninga5',
  'sjogren',
  'sjorgren',
  'remingtonmodel1900',
  'model1900',
  'sawnoffshotgun',
];

const SUPPORT_LMG_FAMILIES = new Set([
  'lewisgun',
  'hotchkissm1909',
  'madsenmg',
  'mg15na',
  'barm1918',
  'huotautomatic',
  'chauchat',
  'parabellummg14',
  'perinomodel1908',
  'browningm1917',
  'mg0818',
]);

const SCOUT_BOLT_FAMILIES = new Set([
  'smle',
  'gewehr98',
  'gewehrm95',
  'springfieldm1903',
  'russian1895',
  'martinihenry',
  'lebel1886',
  'mosinnagant',
  'vetterlivitali',
  'type38arisaka',
  'carcanom91',
  'rossmkiii',
  'enfield1917',
]);

export function resolveWeaponProfile(
  target: string,
  meta?: CatalogItem,
  live?: LiveWeaponInfo,
): WeaponProfile {
  const base = resolveStaticWeaponProfile(target, meta, live);
  if (!live) return base;

  // Dynamically enrich unknown/DLC/Mod weapons from live Frostbite TypeInfo caps.
  const ebxKeys = [...base.ebxKeys];
  const specialFields = [...base.specialFields];
  let showBlast = base.showBlast;

  if (live.caps.has_expl && !showBlast) {
    showBlast = true;
  }
  if (live.caps.has_overheat && !ebxKeys.includes('overheat') && base.archetype !== 'melee') {
    ebxKeys.push('overheat');
  }
  if (live.caps.has_sway === false) {
    for (const k of ['recoil', 'spread'] as const) {
      const idx = ebxKeys.indexOf(k);
      if (idx !== -1) ebxKeys.splice(idx, 1);
    }
  }
  if (live.caps.has_alt && base.archetype !== 'dual_mode') {
    const existingIds = new Set(specialFields.map((s) => s.id));
    for (const f of [FIELD_ALT_ROF, FIELD_ALT_MAG, FIELD_ALT_PROJ_DMG, FIELD_ALT_PROJ_GRAV]) {
      if (!existingIds.has(f.id) && f.liveOrigKey && live.orig[f.liveOrigKey] !== undefined) {
        specialFields.push(f);
      }
    }
  }
  if (live.caps.has_support_req && !specialFields.some((s) => s.id === 'no_bipod')) {
    specialFields.unshift(FIELD_NO_BIPOD);
  }

  return {
    ...base,
    showBlast,
    ebxKeys,
    specialFields,
  };
}

function resolveStaticWeaponProfile(
  target: string,
  meta?: CatalogItem,
  live?: LiveWeaponInfo,
): WeaponProfile {
  const id = target.trim();
  const low = id.toLowerCase();
  const grp = (meta?.group || '').toLowerCase();

  // 1. Wex Flamethrower (static ID or live FlameProjectileEntityData / FlameThrowerWeaponData)
  if (
    low.includes('flamethrower') ||
    live?.caps.has_impact_flame ||
    live?.custom_type.toLowerCase().includes('flamethrower')
  ) {
    return {
      archetype: 'flamethrower',
      badge: '喷火器原型',
      tagline: '火焰喷射距离、落地残火与持续灼烧区域（无空气阻力/后坐）',
      showDamage: true,
      showBlast: false,
      ebxKeys: ['rof', 'mag', 'overheat', 'speed', 'grav'],
      ebxLabels: {
        mag: { label: '燃料容量', hint: '>1 更耐用' },
        speed: { label: '喷射初速', hint: '>1 射得更远' },
        grav: { label: '火焰重力弧度', hint: '0 直线喷射' },
      },
      specialFields: [
        {
          id: 'flame_ttl',
          label: '火焰存活时间 / 射程',
          desc: 'FlameProjectileEntityData.TimeToLive（与初速共同决定最远喷火距离）',
          root_obj: 'BulletEntityData',
          path: 'TimeToLive',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 射程更远',
          liveOrigKey: 'ttl',
          liveUnit: 's',
        },
        {
          id: 'flame_radius',
          label: '火焰铺开 / 互斥半径',
          desc: 'FlameProjectileEntityData.ImpactFlame.ExclusiveRadius',
          root_obj: 'BulletEntityData',
          path: 'ImpactFlame.ExclusiveRadius',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 覆盖更宽',
          liveOrigKey: 'flame_radius',
          liveUnit: 'm',
        },
        {
          id: 'flame_linger',
          label: '地面残火持续时长',
          desc: 'FlameProjectileEntityData.ImpactFlame.TimeToLive',
          root_obj: 'BulletEntityData',
          path: 'ImpactFlame.TimeToLive',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 烧得更久',
          liveOrigKey: 'flame_ttl',
          liveUnit: 's',
        },
        {
          id: 'flame_aoe_radius',
          label: '持续灼烧伤害半径',
          desc: 'ImpactFlame.DamageOverTime.AoERadius',
          root_obj: 'BulletEntityData',
          path: 'ImpactFlame.DamageOverTime.AoERadius',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 灼烧圈更大',
          liveOrigKey: 'flame_aoe_radius',
          liveUnit: 'm',
        },
        {
          id: 'flame_aoe_dur',
          label: '区域燃烧时长',
          desc: 'ImpactFlame.DamageOverTime.AoEDuration',
          root_obj: 'BulletEntityData',
          path: 'ImpactFlame.DamageOverTime.AoEDuration',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 持续更久',
          liveOrigKey: 'flame_aoe_dur',
          liveUnit: 's',
        },
        {
          id: 'flame_dot_dmg',
          label: '每跳灼烧伤害',
          desc: 'ImpactFlame.DamageOverTime.DamageOverTime.DoTTickDamage',
          root_obj: 'BulletEntityData',
          path: 'ImpactFlame.DamageOverTime.DamageOverTime.DoTTickDamage',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 灼烧更疼',
          liveOrigKey: 'flame_dot_dmg',
          liveRoundInt: true,
        },
        {
          id: 'flame_probe_interval',
          label: '火焰探测间隔',
          desc: 'CustomWeaponData.FlameProbeInterval（<1 火焰判定更密集）',
          root_obj: 'CustomWeaponData',
          path: 'FlameProbeInterval',
          op: 'mul',
          kind: 'mult',
          min: 0.01,
          sliderMax: 3,
          step: 0.05,
          hint: '<1 更密集',
          liveOrigKey: 'flame_probe_interval',
          liveUnit: 's',
        },
      ],
    };
  }

  // 2. Dual-mode / dual-magazine weapons (Burton LMR, General Liu, M1903 Experimental)
  if (
    low.includes('winchesterburton') ||
    low === 'burtonlmr' ||
    low.includes('generalliu') ||
    low.includes('pedersen')
  ) {
    const isBoltAlt = low.includes('generalliu') || low.includes('pedersen');
    return {
      archetype: 'dual_mode',
      badge: '双模式 / 双弹匣',
      tagline: low.includes('burton')
        ? '双弹匣切换（常规弹 + 燃烧弹）：主滑块同步作用于双弹匣，下方可单独微调副模式修饰器与副弹丸'
        : '半自动 / 栓动双射击模式：主滑块同步作用于双模式，下方可单独微调副模式修饰器与副弹丸',
      showDamage: true,
      showBlast: false,
      ebxKeys: ['rof', 'mag', 'reload', 'recoil', 'spread', 'speed', 'grav', 'drag'],
      specialFields: isBoltAlt
        ? [
            FIELD_BOLT_TIME,
            FIELD_DEPLOY_TIME,
            FIELD_FALLOFF_START,
            FIELD_ALT_ROF,
            FIELD_ALT_MAG,
            FIELD_ALT_BOLT,
            FIELD_ALT_PROJ_DMG,
            FIELD_ALT_PROJ_GRAV,
          ]
        : [
            FIELD_DEPLOY_TIME,
            FIELD_FALLOFF_START,
            FIELD_FALLOFF_END,
            FIELD_ALT_ROF,
            FIELD_ALT_MAG,
            FIELD_ALT_PROJ_DMG,
            FIELD_ALT_PROJ_GRAV,
          ],
    };
  }

  // 3. Melee (Trench Raider Royal Club / Grenade Club)
  if (low === 'u_royalclub' || low === 'u_grenadeclub' || low.includes('club')) {
    return {
      archetype: 'melee',
      badge: '近战武器',
      tagline: '近战伤害、挥舞速率与击飞冲量（隐藏弹道与弹匣项）',
      showDamage: true,
      showBlast: false,
      ebxKeys: ['rof'],
      ebxLabels: { rof: { label: '挥舞速率', hint: '>1 挥得更快' } },
      specialFields: [
        {
          id: 'melee_impulse',
          label: '击飞冲量',
          desc: 'MeleeWeaponData.KillingBlowImpulse',
          root_obj: 'SoldierWeaponData',
          path: 'CustomWeaponType.KillingBlowImpulse',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 5,
          step: 0.1,
          hint: '>1 飞得更远',
          liveOrigKey: 'melee_impulse',
        },
        FIELD_DEPLOY_TIME,
      ],
    };
  }

  // 4. Deployable Explosive Packs (Dynamite, AT Mine, Limpet, TripWire)
  if (
    low.includes('dynamite') ||
    low.includes('atmine') ||
    low.includes('limpet') ||
    low.includes('tripwire')
  ) {
    const special: SpecialReflectField[] = [
        {
          id: 'pack_max_count',
          label: '最大同时布设数',
          desc: 'ExplosionPackEntityData.MaxCount（地图上可同时存在的数量）',
          root_obj: 'BulletEntityData',
          path: 'MaxCount',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.5,
          hint: '>1 铺更多',
          liveOrigKey: 'max_count',
          liveUnit: '个',
          liveRoundInt: true,
        },
      FIELD_AUTO_REPLENISH,
    ];
    if (low.includes('dynamite')) {
      special.unshift({
        id: 'dynamite_range',
        label: '遥控引爆距离',
        desc: 'DetonatedWeaponData.Range',
        root_obj: 'CustomWeaponData',
        path: 'Range',
        op: 'mul',
        kind: 'mult',
        min: 0,
        sliderMax: 10,
        step: 0.1,
        hint: '>1 遥控更远',
        liveOrigKey: 'detonate_range',
        liveUnit: 'm',
      });
    }
    return {
      archetype: 'deployable_pack',
      badge: '布设爆破物',
      tagline: '爆炸威力、同时布设上限与投掷距离',
      showDamage: true,
      showBlast: true,
      ebxKeys: ['mag', 'speed', 'grav'],
      ebxLabels: {
        mag: { label: '携带数量', hint: '>1 带更多' },
        speed: { label: '投掷初速', hint: '>1 丢更远' },
      },
      specialFields: special,
    };
  }

  // 5. Grenades & Flare Guns
  if (
    low.includes('flaregun') ||
    low.includes('grenade') ||
    low.includes('incendiary') ||
    low.includes('germanstick') ||
    low.includes('russianbox') ||
    grp.includes('手榴弹')
  ) {
    const isFlare = low.includes('flaregun');
    const special: SpecialReflectField[] = [
      {
        id: 'grenade_ttl',
        label: isFlare ? '信号弹持续燃烧时长' : '手雷引信 / 存活时长',
        desc: 'ProjectileEntityData.TimeToLive',
        root_obj: 'BulletEntityData',
        path: 'TimeToLive',
        op: 'mul',
        kind: 'mult',
        min: 0,
        sliderMax: 5,
        step: 0.1,
        hint: isFlare ? '>1 点亮更久' : '<1 更快炸',
        liveOrigKey: 'ttl',
        liveUnit: 's',
      },
      {
        id: 'grenade_bounce',
        label: '碰撞弹跳系数',
        desc: 'GrenadeEntityData.CollisionSpeedMultiplier（0 落地不弹）',
        root_obj: 'BulletEntityData',
        path: 'CollisionSpeedMultiplier',
        op: 'mul',
        kind: 'mult',
        min: 0,
        sliderMax: 3,
        step: 0.1,
        hint: '0 不弹跳',
        liveOrigKey: 'bounce',
      },
      FIELD_AUTO_REPLENISH,
    ];
    if (isFlare) {
      special.unshift({
        id: 'flare_range',
        label: '信号枪侦察半径',
        desc: 'FlareEntityData.FlareRange（点亮小地图敌人的覆盖半径）',
        root_obj: 'BulletEntityData',
        path: 'FlareRange',
        op: 'mul',
        kind: 'mult',
        min: 0,
        sliderMax: 10,
        step: 0.1,
        hint: '>1 侦察范围更大',
        liveOrigKey: 'flare_range',
        liveUnit: 'm',
      });
    }
    return {
      archetype: 'grenade_flare',
      badge: isFlare ? '信号枪' : '投掷手雷',
      tagline: isFlare
        ? '侦察半径、燃烧时长与弹道轨迹'
        : '爆炸威力、引信时长、弹跳系数与投掷速度',
      showDamage: true,
      showBlast: !isFlare || low.includes('elite'),
      ebxKeys: ['mag', 'speed', 'grav'],
      ebxLabels: {
        mag: { label: '携带数量', hint: '>1 带更多' },
        speed: { label: '发射 / 投掷初速', hint: '>1 丢更远' },
      },
      specialFields: special,
    };
  }

  // 6. Explosive Launchers (AT/AA Rocket Gun, Martini GL, Rifle Grenades, Crossbow, Mortar)
  if (
    low.includes('breechgun') ||
    low.includes('martinigrenadelauncher') ||
    low.includes('_rgl_') ||
    low.includes('crossbow') ||
    low.includes('mortar')
  ) {
    const special: SpecialReflectField[] = [FIELD_AUTO_REPLENISH, FIELD_DEPLOY_TIME];
    if (low.includes('breechgun')) {
      special.unshift(FIELD_NO_BIPOD);
    }
    if (low.includes('breechgun_flak')) {
      special.unshift({
        id: 'flak_prox_radius',
        label: '防空近炸触发半径',
        desc: 'BulletEntityData.VehicleDetonationRadius（对飞机/载具的空爆近炸半径）',
        root_obj: 'BulletEntityData',
        path: 'VehicleDetonationRadius',
        op: 'mul',
        kind: 'mult',
        min: 0,
        sliderMax: 10,
        step: 0.1,
        hint: '>1 更容易空爆',
        liveOrigKey: 'veh_det_radius',
        liveUnit: 'm',
      });
    }
    return {
      archetype: 'explosive_launcher',
      badge: '爆破发射器',
      tagline: '直击与爆炸半径/伤害/冲量、装填速度与抛物弹道',
      showDamage: true,
      showBlast: true,
      ebxKeys: ['mag', 'reload', 'speed', 'grav'],
      ebxLabels: {
        mag: { label: '备弹 / 装弹量', hint: '>1 更多' },
      },
      specialFields: special,
    };
  }

  // 7. Utility Gadgets (MedicBag, Bandages, AmmoCrate, AmmoPouch, Syringe, Wrench, Periscope, Shield, Decoy, SpawnBeacon)
  if (
    low.includes('medicbag') ||
    low.includes('bandages') ||
    low.includes('ammocrate') ||
    low.includes('ammopouch') ||
    low.includes('syringe') ||
    low.includes('wrench') ||
    low.includes('periscope') ||
    low.includes('spawnbeacon') ||
    low === 'u_shield' ||
    low.includes('decoy')
  ) {
    const special: SpecialReflectField[] = [];
    let ebxKeys: EbxChannelSpec['key'][] = ['mag'];
    let showDamage = false;
    let tagline = '战术辅助装备专属参数（已隐藏所有无关枪械通道）';

    if (low.includes('medicbag')) {
      tagline = '医疗箱治疗半径、回血速度与同时部署上限';
      special.push(
        {
          id: 'med_radius',
          label: '医疗箱覆盖半径',
          desc: 'SupplySphereEntityData.SupplyData.Healing.Radius',
          root_obj: 'BulletEntityData',
          path: 'SupplyData.Healing.Radius',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 范围更大',
          liveOrigKey: 'med_radius',
          liveUnit: 'm',
        },
        {
          id: 'med_speed',
          label: '每秒回血速率',
          desc: 'SupplySphereEntityData.SupplyData.Healing.SupplyIncSpeed',
          root_obj: 'BulletEntityData',
          path: 'SupplyData.Healing.SupplyIncSpeed',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 回血更快',
          liveOrigKey: 'med_speed',
          liveUnit: '/s',
        },
        {
          id: 'med_max',
          label: '同时部署上限',
          desc: 'ExplosionPackEntityData.MaxCount',
          root_obj: 'BulletEntityData',
          path: 'MaxCount',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 1,
          hint: '>1 放多个',
          liveOrigKey: 'max_count',
          liveUnit: '个',
          liveRoundInt: true,
        },
      );
    } else if (low.includes('ammocrate')) {
      tagline = '弹药箱补给半径、补弹速度与同时部署上限';
      special.push(
        {
          id: 'ammo_radius',
          label: '弹药箱补给半径',
          desc: 'SupplySphereEntityData.SupplyData.Ammo.Radius',
          root_obj: 'BulletEntityData',
          path: 'SupplyData.Ammo.Radius',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 范围更大',
          liveOrigKey: 'ammo_radius',
          liveUnit: 'm',
        },
        {
          id: 'ammo_speed',
          label: '弹药补给速率',
          desc: 'SupplySphereEntityData.SupplyData.Ammo.SupplyIncSpeed',
          root_obj: 'BulletEntityData',
          path: 'SupplyData.Ammo.SupplyIncSpeed',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 补弹更快',
          liveOrigKey: 'ammo_speed',
          liveUnit: '/s',
        },
        {
          id: 'ammo_max',
          label: '同时部署上限',
          desc: 'ExplosionPackEntityData.MaxCount',
          root_obj: 'BulletEntityData',
          path: 'MaxCount',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 1,
          hint: '>1 放多个',
          liveOrigKey: 'max_count',
          liveUnit: '个',
          liveRoundInt: true,
        },
      );
    } else if (low.includes('syringe')) {
      tagline = '医疗针筒复活间隔、蓄力时长与扎敌伤害';
      showDamage = true;
      ebxKeys = [];
      special.push(
        {
          id: 'defib_cd',
          label: '复活冷却时间',
          desc: 'DefibrillatorWeaponData.DefibActionCooldownTime（<1 连续救人更快）',
          root_obj: 'SoldierWeaponData',
          path: 'CustomWeaponType.DefibActionCooldownTime',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 3,
          step: 0.05,
          hint: '<1 冷却更短',
          liveOrigKey: 'defib_cd',
          liveUnit: 's',
        },
        {
          id: 'defib_atk',
          label: '施救动作耗时',
          desc: 'DefibrillatorWeaponData.AttackTime',
          root_obj: 'SoldierWeaponData',
          path: 'CustomWeaponType.AttackTime',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 3,
          step: 0.05,
          hint: '<1 动作更快',
          liveOrigKey: 'defib_atk',
          liveUnit: 's',
        },
      );
    } else if (low.includes('wrench')) {
      tagline = '维修工具过热抑制、冷却充能速率与近战伤害';
      showDamage = true;
      ebxKeys = ['overheat'];
      special.push({
        id: 'repair_recharge',
        label: '维修充能 / 冷却速度',
        desc: 'RepairToolWeaponData.RechargeSpeed（>1 恢复更快）',
        root_obj: 'SoldierWeaponData',
        path: 'CustomWeaponType.RechargeSpeed',
        op: 'mul',
        kind: 'mult',
        min: 0,
        sliderMax: 10,
        step: 0.1,
        hint: '>1 冷却更快',
        liveOrigKey: 'repair_recharge',
        liveUnit: '/s',
      });
    } else if (low.includes('periscope')) {
      tagline = '战壕潜望镜侦察最远距离与高亮标记持续时间';
      ebxKeys = [];
      special.push(
        {
          id: 'periscope_range',
          label: '潜望镜标点距离',
          desc: 'MultipleTargetPainterWeaponData.Range',
          root_obj: 'SoldierWeaponData',
          path: 'CustomWeaponType.Range',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 标得更远',
          liveOrigKey: 'periscope_range',
          liveUnit: 'm',
        },
        {
          id: 'periscope_spot_time',
          label: '高亮标记持续时间',
          desc: 'MultipleTargetPainterWeaponData.TimeObjectIsSpotted',
          root_obj: 'SoldierWeaponData',
          path: 'CustomWeaponType.TimeObjectIsSpotted',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 10,
          step: 0.1,
          hint: '>1 标得更久',
          liveOrigKey: 'periscope_spot_time',
          liveUnit: 's',
        },
      );
    } else {
      special.push(FIELD_AUTO_REPLENISH, FIELD_DEPLOY_TIME);
    }

    return {
      archetype: 'gadget_utility',
      badge: '辅助装备',
      tagline,
      showDamage,
      showBlast: false,
      ebxKeys,
      specialFields: special,
    };
  }

  // 8. Shotguns
  if (SHOTGUN_PATTERNS.some((p) => low.includes(p))) {
    const isSlug = low.includes('slug');
    return {
      archetype: 'ballistic_shotgun',
      badge: isSlug ? '独头霰弹枪' : '霰弹枪',
      tagline: isSlug
        ? '独头弹高威力与精准弹道（可额外调整单发弹丸数）'
        : '单发鹿弹数、近战伤害与散射控制',
      showDamage: true,
      showBlast: false,
      ebxKeys: ['rof', 'mag', 'reload', 'recoil', 'spread', 'speed'],
      specialFields: [
        {
          id: 'pellets',
          label: '单发弹丸 / 鹿弹数',
          desc: 'FiringFunctionData.Shot.NumberOfBulletsPerShell（每发同时射出的弹丸倍率）',
          root_obj: 'FiringFunctionData',
          path: 'Shot.NumberOfBulletsPerShell',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 5,
          step: 0.2,
          hint: '>1 弹丸更多',
          liveOrigKey: 'pellets',
          liveUnit: '颗',
          liveRoundInt: true,
        },
        FIELD_DEPLOY_TIME,
        FIELD_FALLOFF_START,
      ],
    };
  }

  // 9. Bolt-action Rifles & Tankgewehr M1918
  const isTankGewehr = low === 'u_tankgewehr';
  if (
    isTankGewehr ||
    low.includes('winchesterm1895_horse') ||
    grp.includes('侦察兵主武器') ||
    SCOUT_BOLT_FAMILIES.has(low)
  ) {
    const special: SpecialReflectField[] = [FIELD_BOLT_TIME, FIELD_DEPLOY_TIME, FIELD_FALLOFF_START];
    if (isTankGewehr) {
      special.unshift(FIELD_NO_BIPOD, FIELD_INSTANT_HIT);
    }
    return {
      archetype: 'ballistic_bolt',
      badge: isTankGewehr ? '反坦克步枪 (精英)' : '栓动步枪',
      tagline: isTankGewehr
        ? '反装甲直击/爆炸、免架枪站立射击与超高速弹道'
        : '拉栓速度、远距弹道下坠与伤害衰减调节',
      showDamage: true,
      showBlast: isTankGewehr,
      ebxKeys: ['rof', 'mag', 'reload', 'recoil', 'spread', 'speed', 'grav', 'drag'],
      specialFields: special,
    };
  }

  // 10. Overheating LMGs & Sentry MG 08/15
  if (
    low === 'u_maximg0815' ||
    low === 'u_maximmg0815' ||
    grp.includes('支援兵主武器') ||
    SUPPORT_LMG_FAMILIES.has(low)
  ) {
    return {
      archetype: 'ballistic_overheat',
      badge: '轻机枪 / 过热武器',
      tagline: '完整枪械参数 + 枪管过热热量与散热冷却调优',
      showDamage: true,
      showBlast: false,
      ebxKeys: ['rof', 'mag', 'reload', 'overheat', 'recoil', 'spread', 'speed', 'grav', 'drag'],
      specialFields: [
        {
          id: 'heat_drop',
          label: '枪管散热速率',
          desc: 'FiringFunctionData.OverHeat.HeatDropPerSecond（>1 降温更快）',
          root_obj: 'FiringFunctionData',
          path: 'OverHeat.HeatDropPerSecond',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 5,
          step: 0.1,
          hint: '>1 降温更快',
          liveOrigKey: 'heat_drop',
          liveUnit: '/s',
        },
        {
          id: 'heat_delay',
          label: '停火后开始冷却延迟',
          desc: 'FiringFunctionData.OverHeat.OverHeatDropDelay（<1 停火立刻降温）',
          root_obj: 'FiringFunctionData',
          path: 'OverHeat.OverHeatDropDelay',
          op: 'mul',
          kind: 'mult',
          min: 0,
          sliderMax: 3,
          step: 0.05,
          hint: '<1 更早冷却',
          liveOrigKey: 'heat_delay',
          liveUnit: 's',
        },
        FIELD_DEPLOY_TIME,
        FIELD_FALLOFF_START,
      ],
    };
  }

  // 11. Default standard ballistic firearm (SMGs, semi-auto rifles, sidearms, Villar Perosa)
  return {
    archetype: 'ballistic_std',
    badge: '常规枪械',
    tagline: '伤害、射速、弹匣、换弹、后坐散布与弹道衰减（已隐藏无效的爆炸/过热项）',
    showDamage: true,
    showBlast: false,
    ebxKeys: ['rof', 'mag', 'reload', 'recoil', 'spread', 'speed', 'grav', 'drag'],
    specialFields: [FIELD_DEPLOY_TIME, FIELD_FALLOFF_START, FIELD_FALLOFF_END],
  };
}

export function isNearOne(v: number | undefined): boolean {
  return Math.abs(Number(v ?? 1) - 1) < 1e-4;
}

export function createDefaultWeaponRule(target: string): TuningWeaponRule {
  return {
    target,
    apply_to: 'both',
    dmg_h: 1,
    dmg_b: 1,
    br_h: 1,
    br_b: 1,
    bd_h: 1,
    bd_b: 1,
    bi_h: 1,
    bi_b: 1,
    rof: 1,
    mag: 1,
    reload: 1,
    overheat: 1,
    recoil: 1,
    spread: 1,
    speed: 1,
    grav: 1,
    drag: 1,
    rof_b: 1,
    mag_b: 1,
    reload_b: 1,
    overheat_b: 1,
    recoil_b: 1,
    spread_b: 1,
    speed_b: 1,
    grav_b: 1,
    drag_b: 1,
  };
}

export function createDefaultMobilityRule(target: string): TuningMobilityRule {
  return {
    target,
    move_h: 1,
    move_b: 1,
    sprint_h: 1,
    sprint_b: 1,
    jump_h: 1,
    jump_b: 1,
  };
}

export function findMobilityRule(
  list: TuningMobilityRule[] | undefined,
  target: string,
): TuningMobilityRule | undefined {
  if (!list || !target) return undefined;
  const low = target.toLowerCase();
  return list.find((m) => m.target.toLowerCase() === low);
}

export function countModifiedMobilityChannels(rule: TuningMobilityRule | undefined): number {
  if (!rule) return 0;
  let n = 0;
  const keys: MobilityChannelKey[] = ['move_h', 'move_b', 'sprint_h', 'sprint_b', 'jump_h', 'jump_b'];
  for (const k of keys) {
    if (!isNearOne(rule[k])) n++;
  }
  return n;
}

export function effectiveGlobalEbxMult(
  global: TuningGlobal,
  spec: EbxChannelSpec,
  side: 'human' | 'bot',
): number {
  if (!spec.shadowIsolated || !spec.globalBotKey) {
    return global[spec.globalKey] ?? 1;
  }
  const mode = global.weapon_apply_to ?? 'both';
  if (mode === 'both') return global[spec.globalKey] ?? 1;
  if (mode === 'human_only') return side === 'human' ? (global[spec.globalKey] ?? 1) : 1;
  if (mode === 'bot_only') return side === 'bot' ? (global[spec.globalBotKey] ?? 1) : 1;
  return side === 'human' ? (global[spec.globalKey] ?? 1) : (global[spec.globalBotKey] ?? 1);
}

export function findManagedFieldRule(
  fields: TuningFieldRule[],
  target: string,
  spec: SpecialReflectField,
): TuningFieldRule | undefined {
  const tLow = target.toLowerCase();
  const pLow = spec.path.toLowerCase();
  return fields.find(
    (f) =>
      f.target.toLowerCase() === tLow &&
      f.root_obj === spec.root_obj &&
      f.path.toLowerCase() === pLow &&
      f.op === spec.op,
  );
}

export function countModifiedWeaponChannels(
  rule: TuningWeaponRule,
  fields: TuningFieldRule[],
  mobility?: TuningMobilityRule[],
): number {
  let n = 0;
  const keys: WeaponChannelKey[] = [
    'dmg_h', 'dmg_b', 'br_h', 'br_b', 'bd_h', 'bd_b', 'bi_h', 'bi_b',
    'rof', 'mag', 'reload', 'overheat', 'recoil', 'spread', 'speed', 'grav', 'drag',
    'rof_b', 'mag_b', 'reload_b', 'overheat_b', 'recoil_b', 'spread_b', 'speed_b', 'grav_b', 'drag_b',
  ];
  for (const k of keys) {
    if (!isNearOne(rule[k])) n++;
  }
  const tLow = rule.target.toLowerCase();
  for (const f of fields) {
    if (f.target.toLowerCase() === tLow) n++;
  }
  n += countModifiedMobilityChannels(findMobilityRule(mobility, rule.target));
  return n;
}

function fmtNum(v: number, roundInt = false): string {
  if (!Number.isFinite(v)) return '0';
  if (roundInt) return String(Math.max(1, Math.round(v)));
  const abs = Math.abs(v);
  if (abs >= 100) return String(Math.round(v));
  if (abs >= 10) return Number(v.toFixed(1)).toString();
  return Number(v.toFixed(2)).toString();
}

/** Format real `原版 X → 调后 Y` preview string from live weapon baseline + effective multiplier. */
export function formatLivePreview(
  orig: number | undefined,
  mult: number,
  unit = '',
  roundInt = false,
): string {
  if (orig === undefined || !Number.isFinite(orig)) return '';
  const suffix = unit ? ` ${unit}` : '';
  if (isNearOne(mult)) {
    return `局内原版 ${fmtNum(orig, roundInt)}${suffix}`;
  }
  const next = roundInt ? Math.max(1, Math.round(orig * mult)) : orig * mult;
  return `原版 ${fmtNum(orig, roundInt)} → ${fmtNum(next, roundInt)}${suffix}`;
}

export function formatEbxLivePreview(
  key: EbxChannelSpec['key'],
  orig: LiveWeaponOrig | undefined,
  mult: number,
): string {
  if (!orig) return '';
  switch (key) {
    case 'rof':
      return formatLivePreview(orig.rof, mult, 'RPM');
    case 'mag':
      return formatLivePreview(orig.mag, mult, '发', true);
    case 'reload':
      return formatLivePreview(orig.reload, mult, 's');
    case 'overheat':
      return formatLivePreview(orig.heat_per_bullet, mult, '/发');
    case 'recoil': {
      const base = orig.recoil_v ?? orig.recoil_h;
      if (base === undefined) return '';
      const label = orig.recoil_v !== undefined ? '°/发' : '°横/发';
      return formatLivePreview(base, mult, label);
    }
    case 'spread': {
      const base = orig.spread_ads ?? orig.spread_hip;
      if (base === undefined) return '';
      const prefix = orig.spread_ads !== undefined ? '开镜' : '腰射';
      const inner = formatLivePreview(base, mult, '°');
      return inner ? `${prefix}${inner}` : '';
    }
    case 'speed':
      return formatLivePreview(orig.speed, mult, 'm/s');
    case 'grav':
      return formatLivePreview(orig.gravity, mult, 'm/s²');
    case 'drag':
      return formatLivePreview(orig.drag, mult);
    default:
      return '';
  }
}
