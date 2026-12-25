export type SyncMode = 'live' | 'respawn' | 'restart';
export type FieldType = 'bool' | 'int' | 'enum' | 'weapon_ids' | 'gadget_ids';
export type PageId = 'overview' | 'rules' | 'bans' | 'character' | 'tuning' | 'telemetry' | 'backups';

export interface IdLabel {
  id: string;
  label: string;
}

export interface BotSwitchSpec {
  key: string;
  label: string;
  group: 'combat' | 'vehicle' | 'nav';
  default: boolean;
}

export interface MatchFieldSpec {
  section: string;
  key: string;
  type: FieldType;
  sync: SyncMode;
  label: string;
  default: boolean | number | string;
  choices?: string[];
  min?: number;
  max?: number;
  step?: number;
}

export interface OpsFieldSpec {
  key: string;
  label: string;
  min: number;
  max: number;
  default: number;
  stock: number;
  sync: SyncMode;
}

export interface EliteSpec {
  id: string;
  bit: number;
  label: string;
}

export interface ClaimGroup {
  id: string;
  label: string;
  items: [string, string][];
}

export interface OfflineFieldSpec {
  key: string;
  type: FieldType;
  sync: SyncMode;
  group: string;
  label: string;
  desc?: string;
  default: boolean | number | string;
  choices?: string[];
  min?: number;
  max?: number;
  step?: number;
}

export interface BuiltinPreset {
  id: string;
  name: string;
  description: string;
  patch: {
    match?: Record<string, boolean | number | string>;
    switches?: Record<string, boolean>;
    operations?: Record<string, number>;
    offline?: Record<string, boolean | number | string>;
  };
}

export interface ConfigData {
  match: Record<string, boolean | number | string>;
  switches: Record<string, boolean>;
  operations: Record<string, number>;
  offline: Record<string, boolean | number | string>;
}

export interface SchemaData {
  modes: IdLabel[];
  bot_switches: BotSwitchSpec[];
  match_fields: MatchFieldSpec[];
  operations_fields: OpsFieldSpec[];
  elite_classes: EliteSpec[];
  vehicle_claim_groups: ClaimGroup[];
  offline_fields: OfflineFieldSpec[];
  presets: BuiltinPreset[];
  defaults: ConfigData;
}

export interface FamilyItem {
  id: string;
  name: string;
}

export interface FamilyGroup {
  group: string;
  items: FamilyItem[];
}

export interface CatalogItem {
  id: string;
  name: string;
  short: string;
  faction: 'entente' | 'central' | 'shared' | string;
  group: string;
}

export interface CatalogData {
  weapon_families: FamilyGroup[];
  gadget_folders: FamilyGroup[];
  weapons: CatalogItem[];
  gadgets: CatalogItem[];
}

export interface UserPreset {
  id: string;
  name: string;
  description: string;
  config: ConfigData;
}

export interface HealthInfo {
  exists: boolean;
  path?: string;
  dinput8?: { kind: string; linux_compat: boolean };
  msk_dll?: { name: string | null; version: string; sha256: string | null };
  host?: { exists: boolean; version: string };
  cabinet_dll?: boolean;
  lsx_dll?: boolean;
  nav_pack?: boolean;
  config_txt?: boolean;
  server_port?: number;
  issues: string[];
  ready?: boolean;
}

export interface BackupInfo {
  id: string;
  files: string[];
  mtime?: number;
}

export interface LaunchCommands {
  proton_detected: string;
  extra_args: string[];
  steam_launch_options: string;
  umu_solo: string;
  umu_server: string;
  umu_join: string;
}

export type TuningApplyTo = 'both' | 'human_only' | 'bot_only' | 'split';
export type TuningRootObj =
  | 'WeaponFiringData'
  | 'FiringFunctionData'
  | 'GunSwayData'
  | 'BulletEntityData'
  | 'ExplosionEntityData'
  | 'SoldierWeaponData'
  | 'CustomWeaponData'
  | 'SecondaryProjectileData'
  | 'AltFiringFunctionData'
  | 'AltProjectileData'
  | 'WeaponModifier';
export type TuningFieldOp = 'mul' | 'set';

export interface TuningGlobal {
  weapon_apply_to: TuningApplyTo;
  damage_human: number;
  damage_bot: number;
  blast_radius_human: number;
  blast_radius_bot: number;
  blast_damage_human: number;
  blast_damage_bot: number;
  blast_impulse_human: number;
  blast_impulse_bot: number;
  rof_mult: number;
  mag_mult: number;
  reload_mult: number;
  overheat_mult: number;
  recoil_mult: number;
  spread_mult: number;
  speed_mult: number;
  gravity_mult: number;
  drag_mult: number;
  rof_mult_bot: number;
  mag_mult_bot: number;
  reload_mult_bot: number;
  overheat_mult_bot: number;
  recoil_mult_bot: number;
  spread_mult_bot: number;
  speed_mult_bot: number;
  gravity_mult_bot: number;
  drag_mult_bot: number;
  vehicle_damage_human: number;
  vehicle_damage_bot: number;
  move_speed_human: number;
  move_speed_bot: number;
  sprint_speed_human: number;
  sprint_speed_bot: number;
  jump_height_human: number;
  jump_height_bot: number;
  god_mode_human: boolean;
  god_mode_bot: boolean;
  no_fall_damage_human: boolean;
  no_fall_damage_bot: boolean;
  damage_taken_human: number;
  damage_taken_bot: number;
  max_health_human: number;
  max_health_bot: number;
}

export interface TuningWeaponRule {
  target: string;
  apply_to: TuningApplyTo;
  dmg_h: number;
  dmg_b: number;
  br_h: number;
  br_b: number;
  bd_h: number;
  bd_b: number;
  bi_h: number;
  bi_b: number;
  rof: number;
  mag: number;
  reload: number;
  overheat: number;
  recoil: number;
  spread: number;
  speed: number;
  grav: number;
  drag: number;
  rof_b: number;
  mag_b: number;
  reload_b: number;
  overheat_b: number;
  recoil_b: number;
  spread_b: number;
  speed_b: number;
  grav_b: number;
  drag_b: number;
}

export interface TuningMobilityRule {
  target: string;
  move_h: number;
  move_b: number;
  sprint_h: number;
  sprint_b: number;
  jump_h: number;
  jump_b: number;
}

export interface TuningFieldRule {
  target: string;
  root_obj: TuningRootObj;
  path: string;
  op: TuningFieldOp;
  value: number;
}

export interface TuningConfig {
  enabled: boolean;
  global: TuningGlobal;
  weapons: TuningWeaponRule[];
  fields: TuningFieldRule[];
  mobility: TuningMobilityRule[];
}

export interface PanelStateResponse {
  game_dir: string;
  health: HealthInfo;
  config: ConfigData;
  tuning: TuningConfig;
  config_mtime: number;
  map_list: { exists: boolean; entries: string[]; raw: string };
  bot_names: string[];
  bot_names_exists: boolean;
  backups: BackupInfo[];
  launch: LaunchCommands | null;
  local_ips: string[];
}

export interface BootstrapResponse {
  schema: SchemaData;
  catalog: CatalogData;
  detected_dirs: string[];
  user_presets: UserPreset[];
  state: PanelStateResponse;
}

export interface RunningProcess {
  pid: number;
  role: 'server' | 'solo' | 'client' | 'bootstrap' | string;
  cmd: string;
}

export interface LivePlayer {
  slot: number;
  ticket: number;
  team: number;
  deployed: boolean;
  mounted: boolean;
  behemoth: boolean;
  controls: boolean;
}

export interface LivePanelData {
  online: boolean;
  reason?: string;
  tick?: number;
  server_pid?: number;
  age_ms?: number;
  player_elites?: boolean;
  flags?: {
    seats?: boolean;
    teams?: boolean;
    fixed_yield?: boolean;
    behemoth?: boolean;
    live_teams?: boolean;
    behemoth_summon?: boolean;
  };
  players?: LivePlayer[];
  tuning?: {
    version: number;
    enabled: boolean;
    has_weapons: boolean;
    has_fields: boolean;
    has_shadows?: boolean;
    has_phase3?: boolean;
    has_survival?: boolean;
    applied: number;
    snapshots: number;
    weapons: number;
  };
}

export interface TelemetryData {
  has_log: boolean;
  version?: string | null;
  mode?: string | null;
  hooks?: Record<string, string>;
  rules?: Record<string, string>;
  combat?: Record<string, string>;
  sight?: Record<string, string>;
  cavalry?: Record<string, string>;
  elites?: {
    active?: string | null;
    total?: string | null;
    player_ready?: string | null;
    recent?: string[];
  };
  loadout?: Record<string, string>;
  team_switches?: string[];
  perf?: Record<string, string>;
  tuning?: Record<string, string>;
  linux_compat?: {
    has_log: boolean;
    xca_calls: number;
    cpuset_eat: string[];
    wvt_redirects: number;
    datapath_injects: number;
  };
}

export interface LiveWeaponCaps {
  has_expl: boolean;
  has_overheat: boolean;
  has_bolt: boolean;
  has_alt: boolean;
  has_secondary_proj: boolean;
  has_impact_flame: boolean;
  has_flare: boolean;
  has_support_req: boolean;
  has_sway?: boolean;
}

export interface LiveWeaponOrig {
  rof?: number;
  mag?: number;
  mags?: number;
  reload?: number;
  bolt_time?: number;
  heat_per_bullet?: number;
  heat_drop?: number;
  heat_delay?: number;
  auto_replenish?: number;
  recoil_v?: number;
  recoil_h?: number;
  spread_ads?: number;
  spread_hip?: number;
  spread_inc?: number;
  speed?: number;
  gravity?: number;
  drag?: number;
  pellets?: number;
  ttl?: number;
  max_count?: number;
  veh_det_radius?: number;
  instant_hit?: boolean;
  bounce?: number;
  blast_radius?: number;
  blast_damage?: number;
  blast_impulse?: number;
  start_damage?: number;
  end_damage?: number;
  falloff_start?: number;
  falloff_end?: number;
  deploy_time?: number;
  support_req?: boolean;
  flame_radius?: number;
  flame_ttl?: number;
  flame_aoe_radius?: number;
  flame_aoe_dur?: number;
  flame_dot_dmg?: number;
  flame_probe_interval?: number;
  flare_range?: number;
  detonate_range?: number;
  med_radius?: number;
  med_speed?: number;
  ammo_radius?: number;
  ammo_speed?: number;
  melee_impulse?: number;
  defib_cd?: number;
  defib_atk?: number;
  repair_recharge?: number;
  periscope_range?: number;
  periscope_spot_time?: number;
  alt_rof?: number;
  alt_mag?: number;
  alt_bolt?: number;
  alt_speed?: number;
  alt_gravity?: number;
  alt_start_damage?: number;
}

export interface LiveWeaponInfo {
  id: string;
  family: string;
  path: string;
  custom_type: string;
  proj_type: string;
  alt_proj_type: string;
  clone: boolean;
  mods: number;
  mod_groups: number;
  shared_proj: number;
  shared_expl: number;
  caps: LiveWeaponCaps;
  orig: LiveWeaponOrig;
}

export interface LiveWeaponsResponse {
  available: boolean;
  session_live?: boolean;
  truncated?: boolean;
  version?: number;
  side?: string;
  updated_ms?: number;
  count: number;
  weapons: LiveWeaponInfo[];
}

export interface LiveResponse {
  session_live?: boolean;
  processes: RunningProcess[];
  panel: LivePanelData;
  telemetry: TelemetryData;
  config_mtime: number;
  weapons_live_mtime?: number;
}

export interface DiffItem {
  section: string;
  key: string;
  label: string;
  sync: SyncMode;
  old: boolean | number | string;
  new: boolean | number | string;
}

export interface SaveResponse {
  ok: boolean;
  backup_id: string | null;
  written_files: string[];
  diffs: DiffItem[];
  summary: { live: number; respawn: number; restart: number };
  tuning?: TuningConfig;
  state: PanelStateResponse;
}

export interface TuningSaveResponse {
  ok: boolean;
  backup_id: string | null;
  tuning: TuningConfig;
  state: PanelStateResponse;
}

export interface PreviewResponse {
  diffs: DiffItem[];
  config_txt: string;
  launch: LaunchCommands;
}
