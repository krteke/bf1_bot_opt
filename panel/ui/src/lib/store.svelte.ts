import { api } from './api';
import {
  countModifiedMobilityChannels,
  createDefaultMobilityRule,
  createDefaultWeaponRule,
  isNearOne,
  type MobilityChannelKey,
  type SpecialReflectField,
} from './weaponProfiles';
import type {
  CatalogData,
  CatalogItem,
  ConfigData,
  DiffItem,
  LivePanelData,
  LiveWeaponInfo,
  PageId,
  PanelStateResponse,
  RunningProcess,
  SchemaData,
  TelemetryData,
  TuningConfig,
  TuningFieldRule,
  UserPreset,
} from './types';

function deepClone<T>(v: T): T {
  return JSON.parse(JSON.stringify(v));
}

export interface ToastItem {
  id: number;
  message: string;
  kind: 'info' | 'ok' | 'err';
}

export interface ConfirmState {
  open: boolean;
  title: string;
  message: string;
  confirmLabel: string;
  danger: boolean;
  onConfirm: (() => void | Promise<void>) | null;
}

export function readLocalStorage(key: string, fallback = ''): string {
  try {
    return localStorage.getItem(key) ?? fallback;
  } catch {
    return fallback;
  }
}

export function writeLocalStorage(key: string, val: string): void {
  try {
    localStorage.setItem(key, val);
  } catch {
    // ignore storage errors
  }
}

export function readEnumPref<T extends string>(
  key: string,
  allowed: readonly T[],
  fallback: T,
): T {
  const val = readLocalStorage(key, '');
  return (allowed as readonly string[]).includes(val) ? (val as T) : fallback;
}

const VALID_PAGES: readonly PageId[] = [
  'overview',
  'rules',
  'bans',
  'character',
  'tuning',
  'telemetry',
  'backups',
];

function isValidPage(v: string): v is PageId {
  return (VALID_PAGES as readonly string[]).includes(v);
}

function readInitialPage(): PageId {
  if (typeof window !== 'undefined') {
    const hash = window.location.hash.replace(/^#\/?/, '');
    if (isValidPage(hash)) {
      writeLocalStorage('bf1_active_page', hash);
      return hash;
    }
  }
  return readEnumPref('bf1_active_page', VALID_PAGES, 'overview');
}

class PanelStore {
  loading = $state(true);
  bootError = $state<string | null>(null);
  saving = $state(false);

  private _activePage = $state<PageId>(readInitialPage());
  commandPaletteOpen = $state(false);
  dirPopoverOpen = $state(false);
  highlightTarget = $state<string | null>(null);

  get activePage(): PageId {
    return this._activePage;
  }

  set activePage(page: PageId) {
    if (!isValidPage(page)) return;
    const changed = this._activePage !== page;
    this._activePage = page;
    writeLocalStorage('bf1_active_page', page);
    if (typeof window !== 'undefined' && window.location.hash !== `#${page}`) {
      if (changed) {
        window.history.pushState(null, '', `#${page}`);
      } else {
        window.history.replaceState(null, '', `#${page}`);
      }
    }
  }

  syncPageFromHash(): void {
    if (typeof window === 'undefined') return;
    const hash = window.location.hash.replace(/^#\/?/, '');
    if (isValidPage(hash)) {
      if (hash !== this._activePage) this._activePage = hash;
      writeLocalStorage('bf1_active_page', hash);
    } else if (!hash) {
      const saved = readEnumPref('bf1_active_page', VALID_PAGES, 'overview');
      if (saved !== this._activePage) this._activePage = saved;
    }
  }

  schema = $state<SchemaData | null>(null);
  catalog = $state<CatalogData | null>(null);
  detectedDirs = $state<string[]>([]);
  userPresets = $state<UserPreset[]>([]);

  diskState = $state<PanelStateResponse | null>(null);
  configDraft = $state<ConfigData | null>(null);
  tuningDraft = $state<TuningConfig | null>(null);
  namesDraft = $state<string[]>([]);
  syncMapList = $state(true);

  // Live polling state
  processes = $state<RunningProcess[]>([]);
  livePanel = $state<LivePanelData>({ online: false });
  telemetry = $state<TelemetryData>({ has_log: false });
  sessionLive = $state(false);
  liveWeapons = $state<LiveWeaponInfo[]>([]);
  liveWeaponsAvailable = $state(false);
  liveWeaponsSide = $state('');
  liveWeaponsSessionLive = $state(false);
  externalModified = $state(false);
  lastKnownMtime = 0;
  private lastWeaponsLiveMtime = -1;

  isLiveSession = $derived(
    this.sessionLive ||
      this.livePanel.online ||
      this.processes.some((p) => p.role === 'server' || p.role === 'solo'),
  );

  // Launch command options (persisted locally, never hardcoded)
  launchProtonPath = $state(readLocalStorage('bf1_launch_proton', ''));
  launchDataPath = $state(readLocalStorage('bf1_launch_datapath', ''));
  launchServerIp = $state(readLocalStorage('bf1_launch_serverip', ''));

  // Selected weapon in TuningPage workbench (persisted & used by CommandPalette jump)
  private _selectedTuningTarget = $state<string | null>(
    readLocalStorage('bf1_tuning_target', '') || null,
  );

  get selectedTuningTarget(): string | null {
    return this._selectedTuningTarget;
  }

  set selectedTuningTarget(val: string | null) {
    this._selectedTuningTarget = val;
    writeLocalStorage('bf1_tuning_target', val ?? '');
  }

  // Toasts & confirmation modal
  toasts = $state<ToastItem[]>([]);
  confirm = $state<ConfirmState>({
    open: false,
    title: '',
    message: '',
    confirmLabel: '确认',
    danger: false,
    onConfirm: null,
  });

  private toastSeq = 0;
  private pollHandle: ReturnType<typeof setInterval> | null = null;
  private catalogIndexMap = new Map<string, { label: string; meta?: CatalogItem }>();

  // ---- Derived dirty tracking across config + names + tuning ----

  configDiffs = $derived.by((): DiffItem[] => {
    if (!this.diskState || !this.configDraft || !this.schema) return [];
    const oldCfg = this.diskState.config;
    const diffs: DiffItem[] = [];
    for (const f of this.schema.match_fields) {
      if (oldCfg.match[f.key] !== this.configDraft.match[f.key]) {
        diffs.push({
          section: f.section,
          key: f.key,
          label: f.label,
          sync: f.sync,
          old: oldCfg.match[f.key],
          new: this.configDraft.match[f.key],
        });
      }
    }
    for (const sw of this.schema.bot_switches) {
      if (oldCfg.switches[sw.key] !== this.configDraft.switches[sw.key]) {
        diffs.push({
          section: 'Bots',
          key: sw.key,
          label: sw.label,
          sync: 'restart',
          old: oldCfg.switches[sw.key],
          new: this.configDraft.switches[sw.key],
        });
      }
    }
    for (const f of this.schema.operations_fields) {
      if (oldCfg.operations[f.key] !== this.configDraft.operations[f.key]) {
        diffs.push({
          section: 'Operations',
          key: f.key,
          label: f.label,
          sync: f.sync,
          old: oldCfg.operations[f.key],
          new: this.configDraft.operations[f.key],
        });
      }
    }
    for (const f of this.schema.offline_fields) {
      if (oldCfg.offline[f.key] !== this.configDraft.offline[f.key]) {
        diffs.push({
          section: 'OfflineAI',
          key: f.key,
          label: f.label,
          sync: f.sync,
          old: oldCfg.offline[f.key],
          new: this.configDraft.offline[f.key],
        });
      }
    }
    return diffs;
  });

  namesDirty = $derived.by((): boolean => {
    if (!this.diskState) return false;
    const a = this.diskState.bot_names || [];
    const b = this.namesDraft;
    if (a.length !== b.length) return true;
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) return true;
    }
    return false;
  });

  tuningDirty = $derived.by((): boolean => {
    if (!this.diskState || !this.tuningDraft) return false;
    return JSON.stringify(this.diskState.tuning) !== JSON.stringify(this.tuningDraft);
  });

  hasAnyChanges = $derived(
    this.configDiffs.length > 0 || this.namesDirty || this.tuningDirty,
  );

  totalDirtyCount = $derived(
    this.configDiffs.length + (this.namesDirty ? 1 : 0) + (this.tuningDirty ? 1 : 0),
  );

  characterActiveCount = $derived.by((): number => {
    const g = this.tuningDraft?.global;
    if (!g) return 0;
    let n = 0;
    if (g.god_mode_human) n++;
    if (g.god_mode_bot) n++;
    if (g.no_fall_damage_human) n++;
    if (g.no_fall_damage_bot) n++;
    if (!isNearOne(g.damage_taken_human ?? 1)) n++;
    if (!isNearOne(g.damage_taken_bot ?? 1)) n++;
    if (!isNearOne(g.max_health_human ?? 1)) n++;
    if (!isNearOne(g.max_health_bot ?? 1)) n++;
    if (!isNearOne(g.move_speed_human ?? 1)) n++;
    if (!isNearOne(g.move_speed_bot ?? 1)) n++;
    if (!isNearOne(g.sprint_speed_human ?? 1)) n++;
    if (!isNearOne(g.sprint_speed_bot ?? 1)) n++;
    if (!isNearOne(g.jump_height_human ?? 1)) n++;
    if (!isNearOne(g.jump_height_bot ?? 1)) n++;
    return n;
  });

  // ---- Toasts & Confirmations ----

  notify(message: string, kind: 'info' | 'ok' | 'err' = 'ok'): void {
    const id = ++this.toastSeq;
    this.toasts = [...this.toasts.slice(-3), { id, message, kind }];
    setTimeout(() => {
      this.toasts = this.toasts.filter((t) => t.id !== id);
    }, 3600);
  }

  askConfirm(opts: {
    title: string;
    message: string;
    confirmLabel?: string;
    danger?: boolean;
    onConfirm: () => void | Promise<void>;
  }): void {
    this.confirm = {
      open: true,
      title: opts.title,
      message: opts.message,
      confirmLabel: opts.confirmLabel ?? '确认',
      danger: opts.danger ?? false,
      onConfirm: opts.onConfirm,
    };
  }

  closeConfirm(): void {
    this.confirm.open = false;
    this.confirm.onConfirm = null;
  }

  // ---- Catalog Lookup ----

  private rebuildCatalogIndex(): void {
    this.catalogIndexMap.clear();
    if (!this.catalog) return;
    for (const g of this.catalog.weapon_families) {
      for (const it of g.items) {
        this.catalogIndexMap.set(it.id.toLowerCase(), { label: `[家族] ${it.name}` });
      }
    }
    for (const it of this.catalog.weapons) {
      this.catalogIndexMap.set(it.id.toLowerCase(), {
        label: it.name,
        meta: it,
      });
    }
    for (const g of this.catalog.gadget_folders) {
      for (const it of g.items) {
        if (!this.catalogIndexMap.has(it.id.toLowerCase())) {
          this.catalogIndexMap.set(it.id.toLowerCase(), { label: `[装备组] ${it.name}` });
        }
      }
    }
    for (const it of this.catalog.gadgets) {
      this.catalogIndexMap.set(it.id.toLowerCase(), {
        label: it.name,
        meta: it,
      });
    }
  }

  lookupTarget(target: string): { label: string; meta?: CatalogItem } {
    if (!target) return { label: '' };
    if (target === '*') return { label: '全部武器 (*)' };
    return this.catalogIndexMap.get(target.toLowerCase()) ?? { label: target };
  }

  lookupLiveWeapon(target: string): LiveWeaponInfo | undefined {
    if (!target || target === '*' || this.liveWeapons.length === 0) return undefined;
    const low = target.trim().toLowerCase();
    const stripU = (s: string) => (s.startsWith('u_') ? s.slice(2) : s);
    const bare = stripU(low);
    // Exact / U_-normalized match first
    for (const w of this.liveWeapons) {
      const wid = w.id.toLowerCase();
      if (wid === low || stripU(wid) === bare) return w;
    }
    // Family match fallback
    for (const w of this.liveWeapons) {
      if (w.family && w.family.toLowerCase() === low) return w;
    }
    return undefined;
  }

  targetsAlias(a: string, b: string): boolean {
    const ta = a.trim().toLowerCase();
    const tb = b.trim().toLowerCase();
    if (!ta || !tb) return false;
    if (ta === tb) return true;
    if (ta === '*' || tb === '*') return false;
    const stripU = (s: string) => (s.length > 2 && s.startsWith('u_') ? s.slice(2) : s);
    return stripU(ta) === stripU(tb);
  }

  async refreshLiveWeapons(): Promise<void> {
    try {
      const res = await api.liveWeapons();
      this.liveWeaponsAvailable = Boolean(res.available);
      this.liveWeaponsSide = res.side || '';
      this.liveWeaponsSessionLive = Boolean(res.session_live);
      this.liveWeapons = res.weapons || [];
    } catch {
      // silent during polling
    }
  }

  // ---- Lifecycle & Sync ----

  applyLoadedState(state: PanelStateResponse, opts?: { keepTuningDraft?: boolean }): void {
    this.diskState = state;
    this.configDraft = deepClone(state.config);
    if (!opts?.keepTuningDraft) {
      this.tuningDraft = deepClone(
        state.tuning || { enabled: false, global: {} as TuningConfig['global'], weapons: [], fields: [], mobility: [] },
      );
      if (!this.tuningDraft.mobility) this.tuningDraft.mobility = [];
      if (this.tuningDraft.weapons.length > 0) {
        const matched = this.tuningDraft.weapons.find((w) =>
          this.targetsAlias(w.target, this.selectedTuningTarget || ''),
        );
        this.selectedTuningTarget = matched ? matched.target : this.tuningDraft.weapons[0].target;
      } else {
        this.selectedTuningTarget = null;
      }
    }
    this.namesDraft = [...(state.bot_names || [])];
    this.lastKnownMtime = state.config_mtime || 0;
    this.externalModified = false;
  }

  private applyTuningBaseline(state: PanelStateResponse, replaceTuningDraft: boolean): void {
    this.diskState = state;
    this.lastKnownMtime = state.config_mtime || 0;
    if (replaceTuningDraft) {
      this.tuningDraft = deepClone(
        state.tuning || { enabled: false, global: {} as TuningConfig['global'], weapons: [], fields: [], mobility: [] },
      );
      if (!this.tuningDraft.mobility) this.tuningDraft.mobility = [];
      if (this.tuningDraft.weapons.length > 0) {
        const matched = this.tuningDraft.weapons.find((w) =>
          this.targetsAlias(w.target, this.selectedTuningTarget || ''),
        );
        this.selectedTuningTarget = matched ? matched.target : this.tuningDraft.weapons[0].target;
      } else {
        this.selectedTuningTarget = null;
      }
    }
  }

  async init(): Promise<void> {
    this.loading = true;
    this.bootError = null;
    try {
      const boot = await api.bootstrap();
      this.schema = boot.schema;
      this.catalog = boot.catalog;
      this.detectedDirs = boot.detected_dirs || [];
      this.userPresets = boot.user_presets || [];
      this.rebuildCatalogIndex();
      this.applyLoadedState(boot.state);
      await Promise.all([this.pollLive(), this.refreshLiveWeapons()]);
      this.startPolling();
    } catch (err) {
      this.bootError = err instanceof Error ? err.message : String(err);
    } finally {
      this.loading = false;
    }
  }

  startPolling(): void {
    if (this.pollHandle) clearInterval(this.pollHandle);
    this.pollHandle = setInterval(() => {
      if (!document.hidden) void this.pollLive();
    }, 2000);
  }

  async pollLive(): Promise<void> {
    if (!this.diskState) return;
    try {
      const data = await api.live();
      this.processes = data.processes || [];
      this.livePanel = data.panel || { online: false };
      this.telemetry = data.telemetry || { has_log: false };
      this.sessionLive = Boolean(data.session_live);
      if (
        data.config_mtime &&
        this.lastKnownMtime &&
        Math.abs(data.config_mtime - this.lastKnownMtime) > 0.01
      ) {
        this.externalModified = true;
      }
      const wm = data.weapons_live_mtime ?? 0;
      if (wm !== this.lastWeaponsLiveMtime) {
        this.lastWeaponsLiveMtime = wm;
        if (wm > 0) {
          void this.refreshLiveWeapons();
        } else {
          this.liveWeaponsAvailable = false;
          this.liveWeaponsSessionLive = false;
          this.liveWeapons = [];
          this.liveWeaponsSide = '';
        }
      }
    } catch {
      // silent during transient polling
    }
  }

  async refreshFromDisk(): Promise<void> {
    try {
      const st = await api.state();
      this.applyLoadedState(st);
      await Promise.all([this.pollLive(), this.refreshLiveWeapons()]);
      this.notify('已从磁盘重新加载配置与状态', 'ok');
    } catch (err) {
      this.notify(err instanceof Error ? err.message : String(err), 'err');
    }
  }

  async switchGameDir(path: string): Promise<boolean> {
    try {
      const st = await api.setGameDir(path.trim());
      this.applyLoadedState(st);
      this.dirPopoverOpen = false;
      this.lastWeaponsLiveMtime = -1;
      await Promise.all([this.pollLive(), this.refreshLiveWeapons()]);
      this.notify('已切换游戏目录', 'ok');
      return true;
    } catch (err) {
      this.notify(err instanceof Error ? err.message : String(err), 'err');
      return false;
    }
  }

  // ---- Unified Save & Discard ----

  discardAll(): void {
    if (!this.diskState) return;
    this.applyLoadedState(this.diskState);
    this.notify('已放弃全部未保存修改', 'info');
  }

  async saveAll(): Promise<void> {
    if (!this.configDraft || !this.tuningDraft || !this.diskState || this.saving) return;
    const needConfigSave = this.configDiffs.length > 0;
    const needNamesSave = this.namesDirty;
    const needTuningSave = this.tuningDirty;
    if (!needConfigSave && !needNamesSave && !needTuningSave) return;

    // Capture snapshots before awaiting network so edits made while saving are never overwritten.
    const sentConfigSnap = needConfigSave ? JSON.stringify(this.configDraft) : null;
    const sentNamesSnap = needNamesSave ? JSON.stringify(this.namesDraft) : null;
    const sentTuningSnap = needTuningSave ? JSON.stringify(this.tuningDraft) : null;

    const payload: {
      config?: ConfigData;
      sync_map_list?: boolean;
      bot_names?: string[];
      tuning?: TuningConfig;
      expected_game_dir?: string;
    } = {
      expected_game_dir: this.diskState.game_dir,
    };
    if (needConfigSave) {
      payload.config = deepClone(this.configDraft);
      payload.sync_map_list = this.syncMapList;
    }
    if (needNamesSave) {
      payload.bot_names = [...this.namesDraft];
    }
    if (needTuningSave) {
      payload.tuning = deepClone(this.tuningDraft);
    }

    this.saving = true;
    try {
      const res = await api.saveConfig(payload);
      // Update disk baseline, and only replace each draft if the user did not edit it further in-flight.
      this.diskState = res.state;
      this.lastKnownMtime = res.state.config_mtime || 0;
      this.externalModified = false;

      if (sentConfigSnap !== null && JSON.stringify(this.configDraft) === sentConfigSnap) {
        this.configDraft = deepClone(res.state.config);
      }
      if (sentNamesSnap !== null && JSON.stringify(this.namesDraft) === sentNamesSnap) {
        this.namesDraft = [...(res.state.bot_names || [])];
      }
      if (sentTuningSnap !== null && JSON.stringify(this.tuningDraft) === sentTuningSnap) {
        this.tuningDraft = deepClone(
          res.state.tuning || { enabled: false, global: {} as TuningConfig['global'], weapons: [], fields: [], mobility: [] },
        );
        if (!this.tuningDraft.mobility) this.tuningDraft.mobility = [];
        if (this.tuningDraft.weapons.length > 0) {
          const matched = this.tuningDraft.weapons.find((w) =>
            this.targetsAlias(w.target, this.selectedTuningTarget || ''),
          );
          this.selectedTuningTarget = matched ? matched.target : this.tuningDraft.weapons[0].target;
        } else {
          this.selectedTuningTarget = null;
        }
      }

      const notes: string[] = [];
      if (res.written_files.length > 0) {
        const parts: string[] = [];
        if (res.summary.live) parts.push(`${res.summary.live} 项热生效`);
        if (res.summary.respawn) parts.push(`${res.summary.respawn} 项复活生效`);
        if (res.summary.restart) parts.push(`${res.summary.restart} 项需重启`);
        notes.push(
          `已写入 ${res.written_files.join(', ')}` +
            (parts.length ? `（${parts.join(' · ')}）` : ''),
        );
      }
      if (res.tuning) {
        notes.push(
          res.tuning.enabled
            ? '数值热改 1 秒内双端热同步'
            : '数值总开关未启用（局内保持原版）',
        );
      }
      this.notify(notes.join('；') || '配置已保存', 'ok');
      setTimeout(() => void this.pollLive(), 400);
    } catch (err) {
      this.notify(err instanceof Error ? err.message : String(err), 'err');
    } finally {
      this.saving = false;
    }
  }

  async resetTuningToStock(): Promise<void> {
    if (!this.diskState) return;
    try {
      const res = await api.resetTuning(this.diskState.game_dir);
      // Only reset tuning baseline & draft; preserve any unsaved configDraft / namesDraft changes!
      this.applyTuningBaseline(res.state, true);
      this.notify('已清空数值规则并触发双端无损还原原版数值（未保存的对局规则与代号已保留）', 'ok');
      setTimeout(() => void this.pollLive(), 400);
    } catch (err) {
      this.notify(err instanceof Error ? err.message : String(err), 'err');
    }
  }

  // ---- Tuning Helpers ----

  ensureTuningEnabled(): void {
    if (this.tuningDraft && !this.tuningDraft.enabled) {
      this.tuningDraft.enabled = true;
    }
  }

  addOrSelectTuningWeapon(target: string): void {
    if (!this.tuningDraft) return;
    const clean = target.trim();
    if (!clean) {
      this.notify('请输入有效的武器 ID', 'err');
      return;
    }
    const existing = this.tuningDraft.weapons.find((w) => this.targetsAlias(w.target, clean));
    if (existing) {
      this.selectedTuningTarget = existing.target;
      this.activePage = 'tuning';
      if (existing.target.toLowerCase() !== clean.toLowerCase()) {
        this.notify(
          `已存在等价规则「${existing.target}」（DLL 忽略 U_ 前缀），已自动选中`,
          'info',
        );
      }
      return;
    }
    if (this.tuningDraft.weapons.length >= 64) {
      this.notify('单武器规则已达上限 (64 条)', 'err');
      return;
    }
    this.ensureTuningEnabled();
    this.tuningDraft.weapons.push(createDefaultWeaponRule(clean));
    this.selectedTuningTarget = clean;
    this.activePage = 'tuning';
    this.notify(`已添加「${this.lookupTarget(clean).label}」到武器工作台`, 'info');
  }

  removeTuningWeapon(target: string): void {
    if (!this.tuningDraft) return;
    const low = target.toLowerCase();
    this.tuningDraft.weapons = this.tuningDraft.weapons.filter(
      (w) => w.target.toLowerCase() !== low,
    );
    // Also clean up dedicated reflection fields and mobility linkage rules targeting this exact weapon
    this.tuningDraft.fields = this.tuningDraft.fields.filter(
      (f) => f.target.toLowerCase() !== low,
    );
    this.tuningDraft.mobility = (this.tuningDraft.mobility ?? []).filter(
      (m) => m.target.toLowerCase() !== low,
    );
    if ((this.selectedTuningTarget || '').toLowerCase() === low) {
      this.selectedTuningTarget = this.tuningDraft.weapons[0]?.target ?? null;
    }
  }

  setWeaponMobilityChannel(target: string, key: MobilityChannelKey, val: number, mirrorKey?: MobilityChannelKey): void {
    if (!this.tuningDraft) return;
    if (!this.tuningDraft.mobility) this.tuningDraft.mobility = [];
    const low = target.toLowerCase();
    let idx = this.tuningDraft.mobility.findIndex((m) => m.target.toLowerCase() === low);
    if (idx < 0) {
      if (isNearOne(val)) return;
      if (this.tuningDraft.mobility.length >= 64) {
        this.notify('移速联动规则已达上限 (64 条)', 'err');
        return;
      }
      this.tuningDraft.mobility.push(createDefaultMobilityRule(target));
      idx = this.tuningDraft.mobility.length - 1;
    }
    const rule = this.tuningDraft.mobility[idx];
    rule[key] = val;
    if (mirrorKey) rule[mirrorKey] = val;
    if (countModifiedMobilityChannels(rule) === 0) {
      this.tuningDraft.mobility.splice(idx, 1);
    } else if (!isNearOne(val)) {
      this.ensureTuningEnabled();
    }
  }

  clearWeaponMobility(target: string): void {
    if (!this.tuningDraft?.mobility) return;
    const low = target.toLowerCase();
    this.tuningDraft.mobility = this.tuningDraft.mobility.filter((m) => m.target.toLowerCase() !== low);
  }

  setManagedSpecialField(target: string, spec: SpecialReflectField, val: number | null): void {
    if (!this.tuningDraft) return;
    const tLow = target.toLowerCase();
    const pLow = spec.path.toLowerCase();
    const idx = this.tuningDraft.fields.findIndex(
      (f) =>
        f.target.toLowerCase() === tLow &&
        f.root_obj === spec.root_obj &&
        f.path.toLowerCase() === pLow &&
        f.op === spec.op,
    );

    const shouldRemove =
      val === null ||
      (spec.kind === 'mult' && isNearOne(val));

    if (shouldRemove) {
      if (idx >= 0) this.tuningDraft.fields.splice(idx, 1);
      return;
    }

    this.ensureTuningEnabled();
    if (idx >= 0) {
      this.tuningDraft.fields[idx].value = val;
    } else {
      if (this.tuningDraft.fields.length >= 128) {
        this.notify('反射字段规则已达上限 (128 条)', 'err');
        return;
      }
      const rule: TuningFieldRule = {
        target,
        root_obj: spec.root_obj,
        path: spec.path,
        op: spec.op,
        value: val,
      };
      this.tuningDraft.fields.push(rule);
    }
  }

  // ---- Ban List Helpers ----

  getBanList(kind: 'weapons' | 'gadgets'): string[] {
    if (!this.configDraft) return [];
    const key = kind === 'weapons' ? 'banned_weapons' : 'banned_gadgets';
    return String(this.configDraft.offline[key] || '')
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean);
  }

  setBanList(kind: 'weapons' | 'gadgets', list: string[]): void {
    if (!this.configDraft) return;
    const key = kind === 'weapons' ? 'banned_weapons' : 'banned_gadgets';
    const seen = new Set<string>();
    const clean: string[] = [];
    for (const item of list) {
      const t = item.trim();
      if (!t) continue;
      const low = t.toLowerCase();
      if (!seen.has(low)) {
        seen.add(low);
        clean.push(t);
      }
    }
    this.configDraft.offline[key] = clean.join(',');
  }

  // ---- Navigation & Search Highlight ----

  jumpTo(page: PageId, domKey?: string): void {
    this.activePage = page;
    this.commandPaletteOpen = false;
    if (domKey) {
      this.highlightTarget = domKey;
      setTimeout(() => {
        const el = document.querySelector(`[data-jump-id="${CSS.escape(domKey)}"]`);
        if (el) {
          el.scrollIntoView({ behavior: 'smooth', block: 'center' });
          el.classList.remove('bf-flash');
          void (el as HTMLElement).offsetWidth;
          el.classList.add('bf-flash');
        }
      }, 60);
    }
  }

  // ---- Persist launch prefs ----

  setLaunchProtonPath(v: string): void {
    this.launchProtonPath = v;
    writeLocalStorage('bf1_launch_proton', v);
  }

  setLaunchDataPath(v: string): void {
    this.launchDataPath = v;
    writeLocalStorage('bf1_launch_datapath', v);
  }

  setLaunchServerIp(v: string): void {
    this.launchServerIp = v;
    writeLocalStorage('bf1_launch_serverip', v);
  }
}

export const store = new PanelStore();
