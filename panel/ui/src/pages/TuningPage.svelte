<script lang="ts">
  import {
    AlertTriangle,
    ArrowRight,
    CheckCircle2,
    ChevronDown,
    ChevronRight,
    Code2,
    Flame,
    Gauge,
    Globe,
    Info,
    Layers,
    Plus,
    Radio,
    RotateCcw,
    Search,
    SlidersHorizontal,
    Sparkles,
    Trash2,
    Wrench,
  } from '@lucide/svelte';
  import SliderNumber from '../components/SliderNumber.svelte';
  import ToggleSwitch from '../components/ToggleSwitch.svelte';
  import { readEnumPref, store, writeLocalStorage } from '../lib/store.svelte';
  import type { TuningApplyTo, TuningFieldOp, TuningRootObj } from '../lib/types';
  import {
    countModifiedMobilityChannels,
    countModifiedWeaponChannels,
    EBX_CHANNEL_MAP,
    EBX_CHANNELS,
    effectiveGlobalEbxMult,
    findManagedFieldRule,
    findMobilityRule,
    formatEbxLivePreview,
    formatLivePreview,
    isNearOne,
    resolveWeaponProfile,
    TUNING_ROOT_OBJS,
    type EbxChannelSpec,
    type GlobalNumericKey,
    type MobilityChannelKey,
  } from '../lib/weaponProfiles';

  const TUNING_TABS = ['weapons', 'global', 'fields'] as const;
  type TuningTab = (typeof TUNING_TABS)[number];
  type PickerKind = 'exact' | 'elite' | 'live' | 'family' | 'gadget';

  let activeTab = $state<TuningTab>(readEnumPref('bf1_tuning_tab', TUNING_TABS, 'weapons'));
  let pickerOpen = $state(false);
  let pickerKind = $state<PickerKind>('exact');
  let pickerSearch = $state('');
  let customId = $state('');
  let mobilityOpen = $state(false);

  $effect(() => {
    writeLocalStorage('bf1_tuning_tab', activeTab);
  });

  const GLOBAL_COMBAT_PAIRS: {
    label: string;
    hk: GlobalNumericKey;
    bk: GlobalNumericKey;
    min: number;
    sliderMax: number;
  }[] = [
    { label: '伤害倍率', hk: 'damage_human', bk: 'damage_bot', min: 0, sliderMax: 5 },
    { label: '载具/战马受击伤害', hk: 'vehicle_damage_human', bk: 'vehicle_damage_bot', min: 0, sliderMax: 5 },
    { label: '爆炸半径', hk: 'blast_radius_human', bk: 'blast_radius_bot', min: 0, sliderMax: 5 },
    { label: '爆炸伤害', hk: 'blast_damage_human', bk: 'blast_damage_bot', min: 0, sliderMax: 5 },
    { label: '爆炸冲量', hk: 'blast_impulse_human', bk: 'blast_impulse_bot', min: 0, sliderMax: 5 },
  ];

  const WEAPON_MOBILITY_PAIRS: {
    label: string;
    wkH: MobilityChannelKey;
    wkB: MobilityChannelKey;
    min: number;
    sliderMax: number;
    step: number;
    hint: string;
  }[] = [
    { label: '基础移动速度', wkH: 'move_h', wkB: 'move_b', min: 0.05, sliderMax: 3, step: 0.05, hint: '在角色全局移速基础上叠加' },
    { label: '冲刺奔跑速度', wkH: 'sprint_h', wkB: 'sprint_b', min: 0.05, sliderMax: 3, step: 0.05, hint: '保留刺刀/开镜修正' },
    { label: '跳跃高度', wkH: 'jump_h', wkB: 'jump_b', min: 0.05, sliderMax: 5, step: 0.05, hint: '>1 跳得更高' },
  ];

  const APPLY_MODES: { value: TuningApplyTo; label: string }[] = [
    { value: 'both', label: '真人+人机同步' },
    { value: 'human_only', label: '仅真人' },
    { value: 'bot_only', label: '仅人机' },
    { value: 'split', label: '分别设置' },
  ];

  const FIELD_SAMPLES: {
    label: string;
    target: string;
    root_obj: TuningRootObj;
    path: string;
    op: TuningFieldOp;
    value: number;
  }[] = [
    { label: '全枪射速 ×1.5', target: '*', root_obj: 'FiringFunctionData', path: 'FireLogic.RateOfFire', op: 'mul', value: 1.5 },
    { label: '全枪弹匣 ×2', target: '*', root_obj: 'FiringFunctionData', path: 'Ammo.MagazineCapacity', op: 'mul', value: 2 },
    { label: '机枪过热 ×0.2', target: '*', root_obj: 'FiringFunctionData', path: 'OverHeat.HeatPerBullet', op: 'mul', value: 0.2 },
    { label: '子弹无下坠', target: '*', root_obj: 'BulletEntityData', path: 'Gravity', op: 'set', value: 0 },
    { label: '首枪后坐 ×0.2', target: '*', root_obj: 'GunSwayData', path: 'FirstShotRecoilMultiplier', op: 'mul', value: 0.2 },
    { label: 'Wex 喷火射程 ×2', target: 'U_FlameThrower', root_obj: 'BulletEntityData', path: 'TimeToLive', op: 'mul', value: 2 },
    { label: '波顿副弹匣 ×2', target: 'U_WinchesterBurton_Wep_Trench', root_obj: 'WeaponModifier', path: 'MagazineCapacity', op: 'mul', value: 2 },
  ];

  const selectedWeapon = $derived.by(() => {
    const list = store.tuningDraft?.weapons ?? [];
    if (!list.length) return null;
    const t = store.selectedTuningTarget;
    if (t) {
      const found = list.find((w) => w.target.toLowerCase() === t.toLowerCase());
      if (found) return found;
    }
    return list[0];
  });

  const selectedInfo = $derived.by(() => {
    if (!selectedWeapon) return null;
    const info = store.lookupTarget(selectedWeapon.target);
    const live = store.lookupLiveWeapon(selectedWeapon.target);
    const profile = resolveWeaponProfile(selectedWeapon.target, info.meta, live);
    return { info, live, profile };
  });

  // Live telemetry status for tuning (distinguish active session vs stale last-match log)
  const liveTuningSummary = $derived.by(() => {
    const shmT = store.livePanel.online ? store.livePanel.tuning : null;
    const logT =
      store.telemetry.tuning && Object.keys(store.telemetry.tuning).length > 0
        ? store.telemetry.tuning
        : null;
    if (shmT) {
      return {
        badge: shmT.enabled ? `独立服热改运行中 v${shmT.version}` : `独立服原版模式 v${shmT.version}`,
        ok: shmT.enabled,
        items: [
          ['同步通道', 'bf1bot_panel.shm'],
          ['规则版本', `v${shmT.version}`],
          ['已发现武器', String(shmT.weapons)],
          ['生效字段', String(shmT.applied)],
          ['原值备份槽', String(shmT.snapshots)],
          ['隔离 / Phase 3', `${shmT.has_shadows ? 'Shadow 已激活' : '共享'} · ${shmT.has_phase3 ? 'P3 就绪' : 'P3 未挂'}`],
        ],
      };
    }
    if (logT && store.isLiveSession) {
      const en = logT.enabled === '1';
      return {
        badge: en ? `已热生效 (${logT.side || 'solo'} v${logT.ver || 0})` : `原版数值 (${logT.side || 'solo'})`,
        ok: en,
        items: [
          ['运行侧', logT.side || 'solo'],
          ['规则版本', `v${logT.ver || 0}`],
          ['已发现武器', logT.weapons || '0'],
          ['生效字段', logT.applied || '0'],
          ['原值备份槽', logT.snapshots || '0'],
          ['Shadow / 弹道 / 绑定', `${logT.shadows || '0'} / ${logT.bullets || '0'} / ${logT.bindings || '0'}`],
        ],
      };
    }
    if (logT) {
      return {
        badge: `上次对局记录 (${logT.side || 'solo'} · 游戏未运行)`,
        ok: false,
        items: [
          ['记录来源', `${logT.side || 'solo'}（历史）`],
          ['上次版本', `v${logT.ver || 0}`],
          ['上次发现武器', logT.weapons || '0'],
          ['上次生效字段', logT.applied || '0'],
        ],
      };
    }
    return {
      badge: '等待游戏启动',
      ok: false,
      items: [],
    };
  });

  // Picker items
  const pickerItems = $derived.by(() => {
    if (!store.catalog) return [];
    const q = pickerSearch.trim().toLowerCase();
    const out: { id: string; name: string; group: string; badge: string; isLive?: boolean }[] = [];

    if (pickerKind === 'live') {
      for (const lw of store.liveWeapons) {
        const info = store.lookupTarget(lw.id);
        const name = info.label || lw.id;
        const p = resolveWeaponProfile(lw.id, info.meta, lw);
        const groupParts = [lw.proj_type || '未知弹丸'];
        if (lw.custom_type) groupParts.push(lw.custom_type);
        if (lw.clone) groupParts.push('克隆槽位');
        if (lw.caps.has_alt) groupParts.push('双模式');
        const group = groupParts.join(' · ');
        if (
          !q ||
          name.toLowerCase().includes(q) ||
          lw.id.toLowerCase().includes(q) ||
          lw.family.toLowerCase().includes(q) ||
          lw.proj_type.toLowerCase().includes(q) ||
          lw.custom_type.toLowerCase().includes(q)
        ) {
          out.push({ id: lw.id, name, group, badge: p.badge, isLive: true });
        }
      }
      return out;
    }

    if (pickerKind === 'family') {
      for (const g of store.catalog.weapon_families) {
        for (const it of g.items) {
          if (!q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || g.group.toLowerCase().includes(q)) {
            const lw = store.lookupLiveWeapon(it.id);
            const p = resolveWeaponProfile(it.id, undefined, lw);
            out.push({ id: it.id, name: it.name, group: `${g.group}（整枪系）`, badge: p.badge, isLive: Boolean(lw) });
          }
        }
      }
    } else if (pickerKind === 'gadget') {
      for (const g of store.catalog.gadget_folders) {
        for (const it of g.items) {
          if (!q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q)) {
            const lw = store.lookupLiveWeapon(it.id);
            const p = resolveWeaponProfile(it.id, undefined, lw);
            out.push({ id: it.id, name: it.name, group: `${g.group}（整类）`, badge: p.badge, isLive: Boolean(lw) });
          }
        }
      }
      for (const it of store.catalog.gadgets) {
        if (!q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || it.group.toLowerCase().includes(q) || it.short.toLowerCase().includes(q)) {
          const lw = store.lookupLiveWeapon(it.id);
          const p = resolveWeaponProfile(it.id, it, lw);
          out.push({ id: it.id, name: it.name, group: it.group, badge: p.badge, isLive: Boolean(lw) });
        }
      }
    } else if (pickerKind === 'elite') {
      for (const it of store.catalog.weapons) {
        if (!it.group.startsWith('精英')) continue;
        if (!q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || it.group.toLowerCase().includes(q)) {
          const lw = store.lookupLiveWeapon(it.id);
          const p = resolveWeaponProfile(it.id, it, lw);
          out.push({ id: it.id, name: it.name, group: it.group, badge: p.badge, isLive: Boolean(lw) });
        }
      }
    } else {
      for (const it of store.catalog.weapons) {
        if (!q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || it.group.toLowerCase().includes(q) || it.short.toLowerCase().includes(q)) {
          const lw = store.lookupLiveWeapon(it.id);
          const p = resolveWeaponProfile(it.id, it, lw);
          out.push({ id: it.id, name: it.name, group: it.group, badge: p.badge, isLive: Boolean(lw) });
        }
      }
    }
    return out;
  });

  // All known targets for datalist in Advanced Fields tab
  const datalistOptions = $derived.by(() => {
    if (!store.catalog) return [];
    const seen = new Set<string>(['*']);
    const list: { id: string; label: string }[] = [{ id: '*', label: '全部武器 (*)' }];
    const push = (id: string, label: string) => {
      const low = id.toLowerCase();
      if (!seen.has(low)) {
        seen.add(low);
        list.push({ id, label });
      }
    };
    for (const g of store.catalog.weapon_families) for (const it of g.items) push(it.id, `[家族] ${it.name}`);
    for (const it of store.catalog.weapons) push(it.id, `${it.name} (${it.group})`);
    for (const g of store.catalog.gadget_folders) for (const it of g.items) push(it.id, `[装备组] ${it.name}`);
    for (const it of store.catalog.gadgets) push(it.id, `${it.name} (${it.group})`);
    return list;
  });

  function requestFullReset() {
    store.askConfirm({
      title: '一键无损还原原版数值',
      message: '将清空全部全局、单武器和反射字段规则，并立即写入 bf1bot_tuning.cfg 通知双端回写自动备份的原版数值。',
      confirmLabel: '确认还原原版',
      danger: true,
      onConfirm: () => store.resetTuningToStock(),
    });
  }

  const SHADOW_EBX_SPECS = EBX_CHANNELS.filter((c) => c.shadowIsolated);

  function setApplyMode(mode: TuningApplyTo) {
    if (!selectedWeapon) return;
    const prev = selectedWeapon.apply_to;
    selectedWeapon.apply_to = mode;
    if (mode === 'human_only') {
      selectedWeapon.dmg_b = 1;
      selectedWeapon.br_b = 1;
      selectedWeapon.bd_b = 1;
      selectedWeapon.bi_b = 1;
      for (const ch of SHADOW_EBX_SPECS) {
        if (ch.botKey) selectedWeapon[ch.botKey] = 1;
      }
    } else if (mode === 'bot_only') {
      if (prev === 'both') {
        selectedWeapon.dmg_b = selectedWeapon.dmg_h;
        selectedWeapon.br_b = selectedWeapon.br_h;
        selectedWeapon.bd_b = selectedWeapon.bd_h;
        selectedWeapon.bi_b = selectedWeapon.bi_h;
        for (const ch of SHADOW_EBX_SPECS) {
          if (ch.botKey) selectedWeapon[ch.botKey] = selectedWeapon[ch.key];
        }
      }
      selectedWeapon.dmg_h = 1;
      selectedWeapon.br_h = 1;
      selectedWeapon.bd_h = 1;
      selectedWeapon.bi_h = 1;
      for (const ch of SHADOW_EBX_SPECS) {
        selectedWeapon[ch.key] = 1;
      }
    } else if (mode === 'both') {
      if (prev === 'bot_only') {
        selectedWeapon.dmg_h = selectedWeapon.dmg_b;
        selectedWeapon.br_h = selectedWeapon.br_b;
        selectedWeapon.bd_h = selectedWeapon.bd_b;
        selectedWeapon.bi_h = selectedWeapon.bi_b;
        for (const ch of SHADOW_EBX_SPECS) {
          if (ch.botKey) selectedWeapon[ch.key] = selectedWeapon[ch.botKey];
        }
      } else {
        selectedWeapon.dmg_b = selectedWeapon.dmg_h;
        selectedWeapon.br_b = selectedWeapon.br_h;
        selectedWeapon.bd_b = selectedWeapon.bd_h;
        selectedWeapon.bi_b = selectedWeapon.bi_h;
        for (const ch of SHADOW_EBX_SPECS) {
          if (ch.botKey) selectedWeapon[ch.botKey] = selectedWeapon[ch.key];
        }
      }
    }
  }

  function setGlobalWeaponApplyMode(mode: TuningApplyTo) {
    if (!store.tuningDraft) return;
    const g = store.tuningDraft.global;
    const prev = g.weapon_apply_to ?? 'both';
    g.weapon_apply_to = mode;
    if (mode === 'human_only') {
      for (const ch of SHADOW_EBX_SPECS) {
        if (ch.globalBotKey) g[ch.globalBotKey] = 1;
      }
    } else if (mode === 'bot_only') {
      if (prev === 'both') {
        for (const ch of SHADOW_EBX_SPECS) {
          if (ch.globalBotKey) g[ch.globalBotKey] = g[ch.globalKey] ?? 1;
        }
      }
      for (const ch of SHADOW_EBX_SPECS) {
        g[ch.globalKey] = 1;
      }
    } else if (mode === 'both') {
      if (prev === 'bot_only') {
        for (const ch of SHADOW_EBX_SPECS) {
          if (ch.globalBotKey) g[ch.globalKey] = g[ch.globalBotKey] ?? 1;
        }
      } else {
        for (const ch of SHADOW_EBX_SPECS) {
          if (ch.globalBotKey) g[ch.globalBotKey] = g[ch.globalKey] ?? 1;
        }
      }
    }
  }

  function updateWeaponEbx(spec: EbxChannelSpec, side: 'human' | 'bot', val: number) {
    if (!selectedWeapon) return;
    if (!spec.shadowIsolated || !spec.botKey) {
      selectedWeapon[spec.key] = val;
    } else if (selectedWeapon.apply_to === 'both') {
      selectedWeapon[spec.key] = val;
      selectedWeapon[spec.botKey] = val;
    } else if (side === 'human') {
      selectedWeapon[spec.key] = val;
    } else {
      selectedWeapon[spec.botKey] = val;
    }
    if (!isNearOne(val)) store.ensureTuningEnabled();
  }

  function updateGlobalEbx(spec: EbxChannelSpec, side: 'human' | 'bot', val: number) {
    if (!store.tuningDraft) return;
    const g = store.tuningDraft.global;
    const mode = g.weapon_apply_to ?? 'both';
    if (!spec.shadowIsolated || !spec.globalBotKey) {
      g[spec.globalKey] = val;
    } else if (mode === 'both') {
      g[spec.globalKey] = val;
      g[spec.globalBotKey] = val;
    } else if (side === 'human') {
      g[spec.globalKey] = val;
    } else {
      g[spec.globalBotKey] = val;
    }
    if (!isNearOne(val)) store.ensureTuningEnabled();
  }

  function updateWeaponCombat(key: 'dmg_h' | 'dmg_b' | 'br_h' | 'br_b' | 'bd_h' | 'bd_b' | 'bi_h' | 'bi_b', val: number) {
    if (!selectedWeapon) return;
    selectedWeapon[key] = val;
    if (selectedWeapon.apply_to === 'both') {
      const mirror: Partial<Record<typeof key, typeof key>> = {
        dmg_h: 'dmg_b',
        br_h: 'br_b',
        bd_h: 'bd_b',
        bi_h: 'bi_b',
      };
      const m = mirror[key];
      if (m) selectedWeapon[m] = val;
    }
    if (!isNearOne(val)) store.ensureTuningEnabled();
  }

  function resetSelectedWeaponToStock() {
    if (!selectedWeapon || !store.tuningDraft) return;
    const keys = [
      'dmg_h', 'dmg_b', 'br_h', 'br_b', 'bd_h', 'bd_b', 'bi_h', 'bi_b',
      'rof', 'mag', 'reload', 'overheat', 'recoil', 'spread', 'speed', 'grav', 'drag',
      'rof_b', 'mag_b', 'reload_b', 'overheat_b', 'recoil_b', 'spread_b', 'speed_b', 'grav_b', 'drag_b',
    ] as const;
    for (const k of keys) selectedWeapon[k] = 1;
    const low = selectedWeapon.target.toLowerCase();
    store.tuningDraft.fields = store.tuningDraft.fields.filter((f) => f.target.toLowerCase() !== low);
    store.clearWeaponMobility(selectedWeapon.target);
    store.notify(`已将「${store.lookupTarget(selectedWeapon.target).label}」全部参数归 1`, 'info');
  }

  function resetGlobalCombat() {
    if (!store.tuningDraft) return;
    for (const p of GLOBAL_COMBAT_PAIRS) {
      store.tuningDraft.global[p.hk] = 1;
      store.tuningDraft.global[p.bk] = 1;
    }
  }

  function resetGlobalEbx() {
    if (!store.tuningDraft) return;
    for (const ch of EBX_CHANNELS) {
      store.tuningDraft.global[ch.globalKey] = 1;
      if (ch.globalBotKey) store.tuningDraft.global[ch.globalBotKey] = 1;
    }
  }

  function addCustomFieldForWeapon(target: string) {
    if (!store.tuningDraft) return;
    if (store.tuningDraft.fields.length >= 128) {
      store.notify('字段规则已达上限 (128 条)', 'err');
      return;
    }
    store.ensureTuningEnabled();
    store.tuningDraft.fields.push({
      target,
      root_obj: 'FiringFunctionData',
      path: 'FireLogic.RateOfFire',
      op: 'mul',
      value: 1.5,
    });
    activeTab = 'fields';
  }
</script>

{#if store.tuningDraft}
  {const tuning = $derived(store.tuningDraft)}

  <div class="space-y-5">
    <!-- Engine Master Control Banner -->
    <section class="bf-card p-5 space-y-4">
      <div class="flex items-center justify-between gap-4 flex-wrap">
        <div class="flex items-center gap-3">
          <div class="w-10 h-10 rounded-lg bg-bf-brass/15 border border-bf-brass/35 flex items-center justify-center text-bf-brass-bright shrink-0">
            <SlidersHorizontal class="w-5 h-5" />
          </div>
          <div>
            <div class="flex items-center gap-2 flex-wrap">
              <h2 class="text-sm font-semibold tracking-wide">武器数值热改工作台 (bf1bot_tuning.cfg)</h2>
              <span
                class="px-2 py-0.5 rounded-full text-[11px] font-mono border {liveTuningSummary.ok
                  ? 'bg-bf-ok/15 text-bf-ok border-bf-ok/35'
                  : 'bg-white/5 text-bf-muted border-white/10'}"
              >
                {liveTuningSummary.badge}
              </span>
            </div>
            <p class="text-xs text-bf-muted mt-0.5">
              按武器原型自动展示有效调节项（如喷火器射程/残火、坦克猎手免架枪、信号枪侦察半径）；修改后统一由底部「保存并热同步」写入并在 1 秒内双端热生效。
            </p>
          </div>
        </div>

        <div class="flex items-center gap-3 shrink-0">
          <div class="flex items-center gap-2 px-3 py-1.5 rounded-lg bg-bf-elevated border border-bf-line">
            <span class="text-xs font-medium {tuning.enabled ? 'text-bf-ok' : 'text-bf-muted'}">
              {tuning.enabled ? '热改已启用' : '热改已暂停'}
            </span>
            <ToggleSwitch
              checked={tuning.enabled}
              label="启用数值热改"
              onchange={(next) => (tuning.enabled = next)}
            />
          </div>

          <button
            type="button"
            onclick={requestFullReset}
            class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-lg text-xs font-medium bg-bf-danger/12 hover:bg-bf-danger/22 text-bf-danger border border-bf-danger/35 cursor-pointer"
          >
            <RotateCcw class="w-3.5 h-3.5" />
            <span>一键无损还原原版</span>
          </button>
        </div>
      </div>

      {#if liveTuningSummary.items.length > 0}
        <div class="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-2.5 pt-2 border-t border-white/6">
          {#each liveTuningSummary.items as [k, v] (k)}
            <div class="bf-surface px-3 py-2">
              <div class="text-[11px] text-bf-muted">{k}</div>
              <div class="text-xs font-mono tabular-nums text-bf-text mt-0.5">{v}</div>
            </div>
          {/each}
        </div>
      {/if}
    </section>

    <!-- Sub-view Switcher -->
    <div class="flex items-center justify-between gap-3 flex-wrap">
      <div class="inline-flex p-1 rounded-lg bg-bf-panel border border-white/8 gap-1">
        <button
          type="button"
          onclick={() => (activeTab = 'weapons')}
          class="inline-flex items-center gap-1.5 px-3.5 py-1.5 rounded-md text-xs font-medium cursor-pointer transition-colors {activeTab === 'weapons'
            ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40'
            : 'text-bf-muted hover:text-bf-text border border-transparent'}"
        >
          <Wrench class="w-3.5 h-3.5" />
          <span>单武器分型工作台</span>
          <span class="font-mono text-[11px] opacity-80">({tuning.weapons.length})</span>
        </button>

        <button
          type="button"
          onclick={() => (activeTab = 'global')}
          class="inline-flex items-center gap-1.5 px-3.5 py-1.5 rounded-md text-xs font-medium cursor-pointer transition-colors {activeTab === 'global'
            ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40'
            : 'text-bf-muted hover:text-bf-text border border-transparent'}"
        >
          <Globe class="w-3.5 h-3.5" />
          <span>全局倍率</span>
        </button>

        <button
          type="button"
          onclick={() => (activeTab = 'fields')}
          class="inline-flex items-center gap-1.5 px-3.5 py-1.5 rounded-md text-xs font-medium cursor-pointer transition-colors {activeTab === 'fields'
            ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40'
            : 'text-bf-muted hover:text-bf-text border border-transparent'}"
        >
          <Code2 class="w-3.5 h-3.5" />
          <span>高级 TypeInfo 反射字段</span>
          <span class="font-mono text-[11px] opacity-80">({tuning.fields.length})</span>
        </button>
      </div>

      {#if activeTab === 'weapons'}
        <button
          type="button"
          onclick={() => (pickerOpen = !pickerOpen)}
          class="inline-flex items-center gap-1.5 px-3.5 py-1.5 rounded-lg text-xs font-semibold bg-bf-brass hover:bg-bf-brass-bright text-[#0b0e12] cursor-pointer shadow-sm"
        >
          <Plus class="w-4 h-4" />
          <span>{pickerOpen ? '收起武器目录' : '添加武器 / 精英装备'}</span>
        </button>
      {/if}
    </div>

    <!-- TAB 1: MASTER-DETAIL ARCHETYPE WORKBENCH -->
    {#if activeTab === 'weapons'}
      <!-- Collapsible Weapon Picker Drawer -->
      {#if pickerOpen || tuning.weapons.length === 0}
        <section class="bf-card p-4 space-y-3 border-bf-brass/30">
          <div class="flex items-center justify-between gap-2 flex-wrap">
            <div class="flex items-center gap-2 flex-wrap flex-1">
              <div class="relative flex-1 min-w-[220px]">
                <Search class="w-3.5 h-3.5 text-bf-muted absolute left-2.5 top-1/2 -translate-y-1/2" />
                <input
                  type="search"
                  bind:value={pickerSearch}
                  placeholder="搜索中文名或 ID，如：Wex / 喷火 / 波顿 / 坦克猎手 / 信号枪 / 炸药 / 霰弹…"
                  class="bf-input w-full pl-8 pr-3 py-1.5 text-xs"
                />
              </div>

              <div class="inline-flex p-0.5 rounded-md bg-[#0d1117] border border-white/8 flex-wrap">
                {#each [
                  { id: 'exact', label: '精确武器' },
                  { id: 'elite', label: '精英专属' },
                  { id: 'live', label: `${store.isLiveSession ? '本局已加载' : '上次对局缓存'} (${store.liveWeapons.length})` },
                  { id: 'family', label: '武器家族' },
                  { id: 'gadget', label: '装备与手雷' },
                ] as k (k.id)}
                  <button
                    type="button"
                    onclick={() => (pickerKind = k.id as PickerKind)}
                    class="px-2.5 py-1 rounded text-xs cursor-pointer transition-colors {pickerKind === k.id
                      ? 'bg-bf-brass/20 text-bf-brass-bright font-medium'
                      : 'text-bf-muted hover:text-bf-text'}"
                  >
                    {k.label}
                  </button>
                {/each}
              </div>
            </div>

            <div class="flex items-center gap-1.5">
              <input
                type="text"
                bind:value={customId}
                onkeydown={(e) => {
                  if (e.key === 'Enter' && customId.trim()) {
                    store.addOrSelectTuningWeapon(customId.trim());
                    customId = '';
                    pickerOpen = false;
                  }
                }}
                placeholder="或手填 ID (如 U_FlameThrower)"
                class="bf-input w-48 px-2.5 py-1.5 text-xs font-mono"
              />
              <button
                type="button"
                onclick={() => {
                  if (!customId.trim()) return;
                  store.addOrSelectTuningWeapon(customId.trim());
                  customId = '';
                  pickerOpen = false;
                }}
                class="px-3 py-1.5 rounded-md text-xs bg-white/8 hover:bg-white/14 text-bf-text border border-white/10 cursor-pointer"
              >
                添加
              </button>
            </div>
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4 gap-2 max-h-72 overflow-y-auto pr-1">
            {#each pickerItems as item (item.id)}
              {const added = $derived(tuning.weapons.some((w) => store.targetsAlias(w.target, item.id)))}
              <button
                type="button"
                onclick={() => {
                  store.addOrSelectTuningWeapon(item.id);
                  pickerOpen = false;
                }}
                class="text-left px-3 py-2 rounded-lg border transition-all cursor-pointer flex items-center justify-between gap-2 {added
                  ? 'bg-bf-brass/12 border-bf-brass/45'
                  : 'bg-bf-elevated hover:bg-bf-hover border-bf-line/80'}"
              >
                <div class="min-w-0">
                  <div class="flex items-center gap-1.5">
                    <span class="text-xs font-medium text-bf-text truncate">{item.name}</span>
                    {#if item.isLive}
                      <span
                        class="w-1.5 h-1.5 rounded-full shrink-0 {store.isLiveSession ? 'bg-bf-ok' : 'bg-bf-brass/70'}"
                        title={store.isLiveSession ? '本局已加载' : '上次对局缓存'}
                      ></span>
                    {/if}
                  </div>
                  <div class="flex items-center gap-1.5 mt-0.5">
                    <span class="text-[10px] font-mono text-bf-muted truncate">{item.id}</span>
                    <span class="text-[10px] px-1 rounded bg-white/6 text-bf-brass-bright shrink-0">{item.badge}</span>
                  </div>
                  <div class="text-[10px] text-bf-muted/70 truncate mt-0.5">{item.group}</div>
                </div>
                <span class="text-[11px] font-medium shrink-0 {added ? 'text-bf-brass-bright' : 'text-bf-muted'}">
                  {added ? '已选' : '+'}
                </span>
              </button>
            {/each}
            {#if pickerItems.length === 0}
              <div class="col-span-full py-8 text-center text-xs text-bf-muted">没有匹配的武器，可切换分类或在右侧手填自定义 ID</div>
            {/if}
          </div>
        </section>
      {/if}

      <!-- Master-Detail Workbench -->
      {#if tuning.weapons.length > 0 && selectedWeapon && selectedInfo}
        {const profile = $derived(selectedInfo.profile)}
        {const liveWeapon = $derived(selectedInfo.live)}
        {const target = $derived(selectedWeapon.target)}
        {const visibleSpecials = $derived(
          profile.specialFields.filter((sf) => {
            if (!liveWeapon || liveWeapon.caps.has_sway === undefined || !sf.liveOrigKey) return true;
            if (liveWeapon.orig[sf.liveOrigKey] !== undefined) return true;
            return findManagedFieldRule(tuning.fields, target, sf) !== undefined;
          }),
        )}
        {const primarySpecials = $derived(visibleSpecials.filter((sf) => sf.group !== 'alt'))}
        {const altSpecials = $derived(visibleSpecials.filter((sf) => sf.group === 'alt'))}
        <div class="grid grid-cols-1 lg:grid-cols-12 gap-5 items-start">
          <!-- Left Master List -->
          <aside class="lg:col-span-4 xl:col-span-3 bf-card p-3 space-y-2">
            <div class="flex items-center justify-between px-1 pb-1 border-b border-white/6">
              <span class="text-xs font-semibold text-bf-muted">已配置武器 ({tuning.weapons.length}/64)</span>
              <button
                type="button"
                onclick={() => (pickerOpen = true)}
                class="text-xs text-bf-brass-bright hover:underline cursor-pointer"
              >
                + 添加
              </button>
            </div>

            <div class="space-y-1.5 max-h-[640px] overflow-y-auto pr-0.5">
              {#each tuning.weapons as w (w.target)}
                {const active = $derived(w.target.toLowerCase() === target.toLowerCase())}
                {const info = $derived(store.lookupTarget(w.target))}
                {const lw = $derived(store.lookupLiveWeapon(w.target))}
                {const wp = $derived(resolveWeaponProfile(w.target, info.meta, lw))}
                {const modCount = $derived(countModifiedWeaponChannels(w, tuning.fields, tuning.mobility))}
                <button
                  type="button"
                  onclick={() => (store.selectedTuningTarget = w.target)}
                  class="w-full text-left px-3 py-2.5 rounded-lg border transition-all cursor-pointer relative {active
                    ? 'bg-bf-brass/14 border-bf-brass/50 shadow-sm'
                    : 'bg-bf-elevated/70 hover:bg-bf-hover border-white/6'}"
                >
                  {#if active}
                    <span class="absolute left-0 top-2 bottom-2 w-0.5 rounded-r bg-bf-brass"></span>
                  {/if}
                  <div class="flex items-center justify-between gap-2">
                    <span class="text-xs font-semibold text-bf-text truncate flex items-center gap-1.5">
                      {#if lw}
                        <span
                          class="w-1.5 h-1.5 rounded-full shrink-0 {store.isLiveSession ? 'bg-bf-ok' : 'bg-bf-brass/70'}"
                          title={store.isLiveSession ? '本局已加载' : '上次对局缓存'}
                        ></span>
                      {/if}
                      <span class="truncate">{info.label}</span>
                    </span>
                    {#if modCount > 0}
                      <span class="text-[10px] font-mono tabular-nums px-1.5 py-0.5 rounded bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40 shrink-0">
                        {modCount} 项已改
                      </span>
                    {/if}
                  </div>
                  <div class="flex items-center justify-between gap-2 mt-1">
                    <span class="text-[10px] font-mono text-bf-muted truncate">{w.target}</span>
                    <span class="text-[10px] px-1.5 py-0.5 rounded bg-white/5 text-bf-muted shrink-0">
                      {wp.badge}
                    </span>
                  </div>
                </button>
              {/each}
            </div>
          </aside>

          <!-- Right Detail Workbench -->
          <div class="lg:col-span-8 xl:col-span-9 bf-card p-5 space-y-5">
            <!-- Weapon Header -->
            <div class="flex items-start justify-between gap-3 flex-wrap pb-4 border-b border-white/7">
              <div>
                <div class="flex items-center gap-2 flex-wrap">
                  <h3 class="text-base font-bold text-bf-text">{selectedInfo.info.label}</h3>
                  <code class="text-xs font-mono px-2 py-0.5 rounded bg-white/6 text-bf-muted">{target}</code>
                  <span class="inline-flex items-center gap-1 text-[11px] font-medium px-2 py-0.5 rounded-full bg-bf-brass/18 text-bf-brass-bright border border-bf-brass/40">
                    <Sparkles class="w-3 h-3" /> {profile.badge}
                  </span>
                  {#if liveWeapon}
                    <span
                      class="inline-flex items-center gap-1 text-[11px] font-medium px-2 py-0.5 rounded-full border {store.isLiveSession
                        ? 'bg-bf-ok/15 text-bf-ok border-bf-ok/35'
                        : 'bg-bf-brass/12 text-bf-brass-bright border-bf-brass/30'}"
                    >
                      <CheckCircle2 class="w-3 h-3" /> {store.isLiveSession ? '本局已加载' : '上次对局缓存'}
                    </span>
                    {#if liveWeapon.clone}
                      <span class="text-[10px] font-mono px-1.5 py-0.5 rounded bg-bf-info/15 text-bf-info border border-bf-info/30">
                        克隆槽位
                      </span>
                    {/if}
                    {#if liveWeapon.caps.has_alt}
                      <span class="text-[10px] font-mono px-1.5 py-0.5 rounded bg-bf-brass/15 text-bf-brass-bright border border-bf-brass/30">
                        修饰器 ×{liveWeapon.mods}
                      </span>
                    {/if}
                  {/if}
                </div>
                <p class="text-xs text-bf-muted mt-1">{profile.tagline}</p>
              </div>

              <div class="flex items-center gap-2 shrink-0">
                <button
                  type="button"
                  onclick={() => addCustomFieldForWeapon(target)}
                  class="inline-flex items-center gap-1 px-2.5 py-1.5 rounded-md text-xs bg-white/5 hover:bg-white/10 text-bf-text border border-white/10 cursor-pointer"
                >
                  <Code2 class="w-3.5 h-3.5 text-bf-brass" /> ＋反射字段
                </button>
                <button
                  type="button"
                  onclick={resetSelectedWeaponToStock}
                  class="inline-flex items-center gap-1 px-2.5 py-1.5 rounded-md text-xs bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/10 cursor-pointer"
                >
                  <RotateCcw class="w-3.5 h-3.5" /> 归 1
                </button>
                <button
                  type="button"
                  onclick={() => store.removeTuningWeapon(target)}
                  class="inline-flex items-center gap-1 px-2.5 py-1.5 rounded-md text-xs bg-bf-danger/12 hover:bg-bf-danger/22 text-bf-danger border border-bf-danger/35 cursor-pointer"
                >
                  <Trash2 class="w-3.5 h-3.5" /> 删除并还原
                </button>
              </div>
            </div>

            <!-- Live Frostbite TypeInfo Introspection Strip -->
            {#if liveWeapon}
              <div class="bf-surface px-3.5 py-2.5 flex items-center justify-between gap-3 flex-wrap text-[11px]">
                <div class="flex items-center gap-2 flex-wrap">
                  <span class="inline-flex items-center gap-1 text-bf-ok font-medium">
                    <Radio class="w-3.5 h-3.5" /> 局内反射探针
                  </span>
                  {#if liveWeapon.proj_type}
                    <code class="px-1.5 py-0.5 rounded bg-white/5 text-bf-text font-mono">{liveWeapon.proj_type}</code>
                  {/if}
                  {#if liveWeapon.custom_type}
                    <code class="px-1.5 py-0.5 rounded bg-bf-brass/12 text-bf-brass-bright font-mono">{liveWeapon.custom_type}</code>
                  {/if}
                  {#if liveWeapon.alt_proj_type}
                    <code class="px-1.5 py-0.5 rounded bg-bf-info/12 text-bf-info font-mono">副弹丸: {liveWeapon.alt_proj_type}</code>
                  {/if}
                </div>
                <span class="font-mono text-bf-muted truncate max-w-md" title={liveWeapon.path}>{liveWeapon.path}</span>
              </div>

              {#if liveWeapon.shared_proj > 1 || liveWeapon.shared_expl > 1}
                <div class="flex items-start gap-2.5 px-3.5 py-2.5 rounded-lg bg-bf-warn/10 border border-bf-warn/35 text-xs text-[#ffd58a]">
                  <AlertTriangle class="w-4 h-4 shrink-0 mt-0.5 text-bf-warn" />
                  <span>
                    共享资产提示：该武器与本局另外
                    {#if liveWeapon.shared_proj > 1}
                      <strong>{liveWeapon.shared_proj - 1}</strong> 把武器共用同一份弹丸数据（<code class="font-mono">{liveWeapon.proj_type || 'ProjectileEntityData'}</code>）
                    {/if}
                    {#if liveWeapon.shared_proj > 1 && liveWeapon.shared_expl > 1}、{/if}
                    {#if liveWeapon.shared_expl > 1}
                      <strong>{liveWeapon.shared_expl - 1}</strong> 把武器共用同一份爆炸数据
                    {/if}
                    ，修改「真人+人机同步」模式下的共享抛射物自定义反射字段会同步影响这些共享武器（隔离模式下的初速/重力/阻力及伤害/爆炸倍率均走独立隔离副本或钩子，互不串扰）。
                  </span>
                </div>
              {/if}
            {/if}

            {#if profile.notice}
              <div class="flex items-start gap-2.5 px-3.5 py-2.5 rounded-lg bg-bf-info/10 border border-bf-info/30 text-xs text-[#b8dcff]">
                <Info class="w-4 h-4 shrink-0 mt-0.5 text-bf-info" />
                <span>{profile.notice}</span>
              </div>
            {/if}

            <!-- Section A: Special Archetype Reflection Parameters (Featured at top for special weapons!) -->
            {#if primarySpecials.length > 0}
              <div class="space-y-3">
                <div class="flex items-center justify-between gap-2">
                  <div class="flex items-center gap-1.5">
                    <Flame class="w-4 h-4 text-bf-brass" />
                    <h4 class="text-xs font-semibold uppercase tracking-wider text-bf-brass-bright">
                      专属特性参数（自动映射到 TypeInfo 反射热改）
                    </h4>
                  </div>
                  <span class="text-[11px] text-bf-muted">恢复默认自动移除规则，零残留</span>
                </div>

                <div class="grid grid-cols-1 md:grid-cols-2 gap-3">
                  {#each primarySpecials as sf (sf.id)}
                    {const existing = $derived(findManagedFieldRule(tuning.fields, target, sf))}
                    {#if sf.kind === 'bool_toggle'}
                      {const isOn = $derived(existing !== undefined && Math.abs(existing.value - (sf.onValue ?? 1)) < 1e-4)}
                      {const liveBoolVal = $derived(
                        sf.liveOrigKey && liveWeapon
                          ? (liveWeapon.orig[sf.liveOrigKey] as boolean | undefined)
                          : undefined,
                      )}
                      <div class="bf-surface px-3.5 py-3 flex items-center justify-between gap-3 {isOn ? 'bf-dirty' : ''}">
                        <div class="min-w-0">
                          <div class="text-[13px] font-medium text-bf-text">{sf.label}</div>
                          <div class="text-[11px] text-bf-muted font-mono truncate mt-0.5">{sf.desc}</div>
                          {#if liveBoolVal !== undefined}
                            <div class="text-[11px] font-mono mt-0.5 {isOn ? 'text-bf-ok' : 'text-bf-info/85'}">
                              局内原版: {liveBoolVal ? '开启 (1)' : '关闭 (0)'}{isOn ? ` → ${sf.onValue ?? 1}` : ''}
                            </div>
                          {/if}
                        </div>
                        <ToggleSwitch
                          checked={isOn}
                          label={sf.label}
                          onchange={(next) =>
                            store.setManagedSpecialField(target, sf, next ? (sf.onValue ?? 1) : null)}
                        />
                      </div>
                    {:else}
                      {const liveOrigVal = $derived(
                        sf.liveOrigKey && liveWeapon
                          ? (liveWeapon.orig[sf.liveOrigKey] as number | undefined)
                          : undefined,
                      )}
                      {const curVal = $derived(existing ? existing.value : 1)}
                      <SliderNumber
                        label={sf.label}
                        hint={sf.hint}
                        desc={sf.desc}
                        preview={formatLivePreview(liveOrigVal, curVal, sf.liveUnit, sf.liveRoundInt)}
                        value={curVal}
                        min={sf.min ?? 0}
                        max={sf.max}
                        sliderMax={sf.sliderMax ?? 5}
                        step={sf.step ?? 0.1}
                        onchange={(v) => store.setManagedSpecialField(target, sf, v)}
                      />
                    {/if}
                  {/each}
                </div>
              </div>
            {/if}

            <!-- Section A2: Dual-Mode / Secondary Magazine Modifiers (Phase B) -->
            {#if altSpecials.length > 0}
              <div class="space-y-3">
                <div class="flex items-center justify-between gap-2">
                  <div class="flex items-center gap-1.5">
                    <Layers class="w-4 h-4 text-bf-info" />
                    <h4 class="text-xs font-semibold uppercase tracking-wider text-bf-info">
                      副模式 / 第二弹匣独立调参（WeaponModifierData[] &amp; AltProjectileData）
                    </h4>
                  </div>
                  <span class="text-[11px] text-bf-muted">主滑块已自动联动双模式，此处仅需按需单独微调</span>
                </div>

                <div class="grid grid-cols-1 md:grid-cols-2 gap-3">
                  {#each altSpecials as sf (sf.id)}
                    {const existing = $derived(findManagedFieldRule(tuning.fields, target, sf))}
                    {const liveOrigVal = $derived(
                      sf.liveOrigKey && liveWeapon
                        ? (liveWeapon.orig[sf.liveOrigKey] as number | undefined)
                        : undefined,
                    )}
                    {const curVal = $derived(existing ? existing.value : 1)}
                    <SliderNumber
                      label={sf.label}
                      hint={sf.hint}
                      desc={sf.desc}
                      preview={formatLivePreview(liveOrigVal, curVal, sf.liveUnit, sf.liveRoundInt)}
                      value={curVal}
                      min={sf.min ?? 0}
                      max={sf.max}
                      sliderMax={sf.sliderMax ?? 5}
                      step={sf.step ?? 0.1}
                      onchange={(v) => store.setManagedSpecialField(target, sf, v)}
                    />
                  {/each}
                </div>
              </div>
            {/if}

            <!-- Unified Weapon Isolation Scope Bar (Phase 2 + Phase 3: Full 9-Channel + Combat Isolation) -->
            <div class="bf-surface px-3.5 py-2.5 flex items-center justify-between gap-3 flex-wrap">
              <div class="min-w-0">
                <div class="text-xs font-semibold text-bf-text">真人 / 人机生效范围（Phase 2 + Phase 3 全通道隔离）</div>
                <div class="text-[11px] text-bf-muted mt-0.5">
                  伤害、爆炸，以及全部 9 项武器性能（射速/弹匣/换弹/过热/后坐/散布/初速/重力/阻力）均可对真人与人机双端独立生效；弹匣容量即时刷新。
                </div>
              </div>
              <div class="inline-flex p-0.5 rounded-md bg-[#0d1117] border border-white/8 shrink-0">
                {#each APPLY_MODES as am (am.value)}
                  <button
                    type="button"
                    onclick={() => setApplyMode(am.value)}
                    class="px-2.5 py-1 rounded text-[11px] font-medium cursor-pointer transition-colors {selectedWeapon.apply_to === am.value
                      ? 'bg-bf-brass/20 text-bf-brass-bright'
                      : 'text-bf-muted hover:text-bf-text'}"
                  >
                    {am.label}
                  </button>
                {/each}
              </div>
            </div>

            <!-- Section B: Combat Damage & Blast (Human/Bot Isolated) -->
            {#if profile.showDamage || profile.showBlast}
              <div class="space-y-3">
                <div class="flex items-center justify-between gap-3 flex-wrap">
                  <h4 class="text-xs font-semibold uppercase tracking-wider text-bf-muted">
                    伤害与爆炸倍率（真人 / 人机实时隔离）
                  </h4>
                </div>

                <div class="grid grid-cols-1 md:grid-cols-2 gap-3">
                  {#if profile.showDamage}
                    {#if selectedWeapon.apply_to === 'both'}
                      <SliderNumber label="伤害倍率 (真人+人机)" preview={formatLivePreview(liveWeapon?.orig.start_damage, selectedWeapon.dmg_h * (tuning.global.damage_human ?? 1), '起始伤')} value={selectedWeapon.dmg_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('dmg_h', v)} />
                    {:else if selectedWeapon.apply_to === 'human_only'}
                      <SliderNumber label="仅真人伤害" preview={formatLivePreview(liveWeapon?.orig.start_damage, selectedWeapon.dmg_h * (tuning.global.damage_human ?? 1), '起始伤')} value={selectedWeapon.dmg_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('dmg_h', v)} />
                    {:else if selectedWeapon.apply_to === 'bot_only'}
                      <SliderNumber label="仅人机伤害" preview={formatLivePreview(liveWeapon?.orig.start_damage, selectedWeapon.dmg_b * (tuning.global.damage_bot ?? 1), '起始伤')} value={selectedWeapon.dmg_b} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('dmg_b', v)} />
                    {:else}
                      <SliderNumber label="真人伤害倍率" preview={formatLivePreview(liveWeapon?.orig.start_damage, selectedWeapon.dmg_h * (tuning.global.damage_human ?? 1), '起始伤')} value={selectedWeapon.dmg_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('dmg_h', v)} />
                      <SliderNumber label="人机伤害倍率" preview={formatLivePreview(liveWeapon?.orig.start_damage, selectedWeapon.dmg_b * (tuning.global.damage_bot ?? 1), '起始伤')} value={selectedWeapon.dmg_b} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('dmg_b', v)} />
                    {/if}
                  {/if}

                  {#if profile.showBlast}
                    {#if selectedWeapon.apply_to === 'both'}
                      <SliderNumber label="爆炸半径 (同步)" preview={formatLivePreview(liveWeapon?.orig.blast_radius, selectedWeapon.br_h * (tuning.global.blast_radius_human ?? 1), 'm')} value={selectedWeapon.br_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('br_h', v)} />
                      <SliderNumber label="爆炸伤害 (同步)" preview={formatLivePreview(liveWeapon?.orig.blast_damage, selectedWeapon.bd_h * (tuning.global.blast_damage_human ?? 1))} value={selectedWeapon.bd_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bd_h', v)} />
                      <SliderNumber label="爆炸冲量 (同步)" preview={formatLivePreview(liveWeapon?.orig.blast_impulse, selectedWeapon.bi_h * (tuning.global.blast_impulse_human ?? 1))} value={selectedWeapon.bi_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bi_h', v)} />
                    {:else if selectedWeapon.apply_to === 'human_only'}
                      <SliderNumber label="仅真人爆炸半径" preview={formatLivePreview(liveWeapon?.orig.blast_radius, selectedWeapon.br_h * (tuning.global.blast_radius_human ?? 1), 'm')} value={selectedWeapon.br_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('br_h', v)} />
                      <SliderNumber label="仅真人爆炸伤害" preview={formatLivePreview(liveWeapon?.orig.blast_damage, selectedWeapon.bd_h * (tuning.global.blast_damage_human ?? 1))} value={selectedWeapon.bd_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bd_h', v)} />
                      <SliderNumber label="仅真人爆炸冲量" preview={formatLivePreview(liveWeapon?.orig.blast_impulse, selectedWeapon.bi_h * (tuning.global.blast_impulse_human ?? 1))} value={selectedWeapon.bi_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bi_h', v)} />
                    {:else if selectedWeapon.apply_to === 'bot_only'}
                      <SliderNumber label="仅人机爆炸半径" preview={formatLivePreview(liveWeapon?.orig.blast_radius, selectedWeapon.br_b * (tuning.global.blast_radius_bot ?? 1), 'm')} value={selectedWeapon.br_b} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('br_b', v)} />
                      <SliderNumber label="仅人机爆炸伤害" preview={formatLivePreview(liveWeapon?.orig.blast_damage, selectedWeapon.bd_b * (tuning.global.blast_damage_bot ?? 1))} value={selectedWeapon.bd_b} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bd_b', v)} />
                      <SliderNumber label="仅人机爆炸冲量" preview={formatLivePreview(liveWeapon?.orig.blast_impulse, selectedWeapon.bi_b * (tuning.global.blast_impulse_bot ?? 1))} value={selectedWeapon.bi_b} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bi_b', v)} />
                    {:else}
                      <SliderNumber label="真人爆炸半径" preview={formatLivePreview(liveWeapon?.orig.blast_radius, selectedWeapon.br_h * (tuning.global.blast_radius_human ?? 1), 'm')} value={selectedWeapon.br_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('br_h', v)} />
                      <SliderNumber label="人机爆炸半径" preview={formatLivePreview(liveWeapon?.orig.blast_radius, selectedWeapon.br_b * (tuning.global.blast_radius_bot ?? 1), 'm')} value={selectedWeapon.br_b} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('br_b', v)} />
                      <SliderNumber label="真人爆炸伤害" preview={formatLivePreview(liveWeapon?.orig.blast_damage, selectedWeapon.bd_h * (tuning.global.blast_damage_human ?? 1))} value={selectedWeapon.bd_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bd_h', v)} />
                      <SliderNumber label="人机爆炸伤害" preview={formatLivePreview(liveWeapon?.orig.blast_damage, selectedWeapon.bd_b * (tuning.global.blast_damage_bot ?? 1))} value={selectedWeapon.bd_b} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bd_b', v)} />
                      <SliderNumber label="真人爆炸冲量" preview={formatLivePreview(liveWeapon?.orig.blast_impulse, selectedWeapon.bi_h * (tuning.global.blast_impulse_human ?? 1))} value={selectedWeapon.bi_h} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bi_h', v)} />
                      <SliderNumber label="人机爆炸冲量" preview={formatLivePreview(liveWeapon?.orig.blast_impulse, selectedWeapon.bi_b * (tuning.global.blast_impulse_bot ?? 1))} value={selectedWeapon.bi_b} min={0} sliderMax={5} step={0.1} onchange={(v) => updateWeaponCombat('bi_b', v)} />
                    {/if}
                  {/if}
                </div>
              </div>
            {/if}

            <!-- Section C: Archetype-Filtered EBX Multipliers (Phase 2 Shadow Copy Isolated) -->
            {#if profile.ebxKeys.length > 0}
              <div class="space-y-3">
                <div class="flex items-center justify-between gap-2 flex-wrap">
                  <h4 class="text-xs font-semibold uppercase tracking-wider text-bf-muted">
                    武器性能倍率（已按「{profile.badge}」隐藏无效通道）
                  </h4>
                  <span class="text-[11px] text-bf-muted">
                    {#if selectedWeapon.apply_to === 'human_only'}
                      全部 9 项武器/弹道参数仅对真人生效（Shadow Copy + Spawn 隔离）
                    {:else if selectedWeapon.apply_to === 'bot_only'}
                      全部 9 项武器/弹道参数仅对人机生效（Shadow Copy + Spawn 隔离）
                    {:else if selectedWeapon.apply_to === 'split'}
                      真人与人机独立 Shadow Copy &amp; 弹道副本，双端互不干扰
                    {:else}
                      自动备份原值，删除规则即无损还原
                    {/if}
                  </span>
                </div>

                <div class="grid grid-cols-1 md:grid-cols-2 gap-3">
                  {#each profile.ebxKeys as k (k)}
                    {const spec = $derived(EBX_CHANNEL_MAP[k])}
                    {const custom = $derived(profile.ebxLabels?.[k])}
                    {const baseLabel = $derived(custom?.label ?? spec.label)}
                    {const baseHint = $derived(custom?.hint ?? spec.hint)}
                    {#if spec.shadowIsolated && spec.botKey && selectedWeapon.apply_to === 'split'}
                      {const effH = $derived(selectedWeapon[k] * effectiveGlobalEbxMult(tuning.global, spec, 'human'))}
                      {const effB = $derived((selectedWeapon[spec.botKey] ?? 1) * effectiveGlobalEbxMult(tuning.global, spec, 'bot'))}
                      <SliderNumber
                        label={`真人 · ${baseLabel}`}
                        hint={baseHint}
                        preview={formatEbxLivePreview(k, liveWeapon?.orig, effH)}
                        value={selectedWeapon[k]}
                        min={spec.min}
                        sliderMax={spec.sliderMax}
                        step={spec.step}
                        onchange={(v) => updateWeaponEbx(spec, 'human', v)}
                      />
                      <SliderNumber
                        label={`人机 · ${baseLabel}`}
                        hint={baseHint}
                        preview={formatEbxLivePreview(k, liveWeapon?.orig, effB)}
                        value={selectedWeapon[spec.botKey] ?? 1}
                        min={spec.min}
                        sliderMax={spec.sliderMax}
                        step={spec.step}
                        onchange={(v) => updateWeaponEbx(spec, 'bot', v)}
                      />
                    {:else if spec.shadowIsolated && spec.botKey && selectedWeapon.apply_to === 'bot_only'}
                      {const effB = $derived((selectedWeapon[spec.botKey] ?? 1) * effectiveGlobalEbxMult(tuning.global, spec, 'bot'))}
                      <SliderNumber
                        label={`仅人机 · ${baseLabel}`}
                        hint={baseHint}
                        preview={formatEbxLivePreview(k, liveWeapon?.orig, effB)}
                        value={selectedWeapon[spec.botKey] ?? 1}
                        min={spec.min}
                        sliderMax={spec.sliderMax}
                        step={spec.step}
                        onchange={(v) => updateWeaponEbx(spec, 'bot', v)}
                      />
                    {:else if spec.shadowIsolated && selectedWeapon.apply_to === 'human_only'}
                      {const effH = $derived(selectedWeapon[k] * effectiveGlobalEbxMult(tuning.global, spec, 'human'))}
                      <SliderNumber
                        label={`仅真人 · ${baseLabel}`}
                        hint={baseHint}
                        preview={formatEbxLivePreview(k, liveWeapon?.orig, effH)}
                        value={selectedWeapon[k]}
                        min={spec.min}
                        sliderMax={spec.sliderMax}
                        step={spec.step}
                        onchange={(v) => updateWeaponEbx(spec, 'human', v)}
                      />
                    {:else}
                      {const effMult = $derived(selectedWeapon[k] * effectiveGlobalEbxMult(tuning.global, spec, 'human'))}
                      <SliderNumber
                        label={baseLabel}
                        hint={baseHint}
                        preview={formatEbxLivePreview(k, liveWeapon?.orig, effMult)}
                        value={selectedWeapon[k]}
                        min={spec.min}
                        sliderMax={spec.sliderMax}
                        step={spec.step}
                        onchange={(v) => updateWeaponEbx(spec, 'human', v)}
                      />
                    {/if}
                  {/each}
                </div>
              </div>
            {/if}

            <!-- Section D: Collapsible Per-Held-Weapon Mobility Linkage (Phase 3) -->
            {const mobRule = $derived(findMobilityRule(tuning.mobility, target))}
            {const mobCount = $derived(countModifiedMobilityChannels(mobRule))}
            <div class="bf-surface overflow-hidden">
              <div class="w-full px-3.5 py-2.5 flex items-center justify-between gap-2">
                <button
                  type="button"
                  onclick={() => (mobilityOpen = !mobilityOpen)}
                  class="flex items-center gap-2 text-left cursor-pointer flex-1 min-w-0"
                >
                  {#if mobilityOpen}
                    <ChevronDown class="w-4 h-4 text-bf-muted shrink-0" />
                  {:else}
                    <ChevronRight class="w-4 h-4 text-bf-muted shrink-0" />
                  {/if}
                  <Gauge class="w-4 h-4 text-bf-brass shrink-0" />
                  <span class="text-xs font-semibold text-bf-text">手持此武器移速 / 冲刺 / 跳高联动（Phase 3）</span>
                  {#if mobCount > 0}
                    <span class="text-[10px] font-mono px-1.5 py-0.5 rounded bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40 shrink-0">
                      {mobCount} 项已改
                    </span>
                  {:else}
                    <span class="text-[11px] text-bf-muted truncate">默认 1.0（按需展开设置）</span>
                  {/if}
                </button>
                {#if mobCount > 0}
                  <button
                    type="button"
                    onclick={() => store.clearWeaponMobility(target)}
                    class="px-2 py-0.5 rounded text-[11px] bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer shrink-0"
                  >
                    归 1
                  </button>
                {/if}
              </div>

              {#if mobilityOpen}
                <div class="px-3.5 pb-3.5 pt-2 border-t border-white/6 space-y-2.5">
                  <div class="flex items-center justify-between gap-2 flex-wrap">
                    <p class="text-[11px] text-bf-muted">
                      可选：仅在士兵当前手持本武器时与「角色与生存」全局移速/跳跃相乘叠加，双端预测零拉回；全部归 1 自动移除规则。
                    </p>
                    <button
                      type="button"
                      onclick={() => (store.activePage = 'character')}
                      class="inline-flex items-center gap-1 text-[11px] font-medium text-bf-brass-bright hover:underline cursor-pointer shrink-0"
                    >
                      <span>去「角色与生存」设置全局移速与防撞墙</span>
                      <ArrowRight class="w-3 h-3" />
                    </button>
                  </div>
                  <div class="grid grid-cols-1 md:grid-cols-2 gap-2.5">
                    {#each WEAPON_MOBILITY_PAIRS as mp (mp.wkH)}
                      <SliderNumber
                        compact
                        label={`真人 · ${mp.label}`}
                        hint={mp.hint}
                        value={mobRule ? mobRule[mp.wkH] : 1}
                        min={mp.min}
                        sliderMax={mp.sliderMax}
                        step={mp.step}
                        onchange={(v) => store.setWeaponMobilityChannel(target, mp.wkH, v)}
                      />
                      <SliderNumber
                        compact
                        label={`人机 · ${mp.label}`}
                        hint={mp.hint}
                        value={mobRule ? mobRule[mp.wkB] : 1}
                        min={mp.min}
                        sliderMax={mp.sliderMax}
                        step={mp.step}
                        onchange={(v) => store.setWeaponMobilityChannel(target, mp.wkB, v)}
                      />
                    {/each}
                  </div>
                </div>
              {/if}
            </div>
          </div>
        </div>
      {/if}
    {/if}

    <!-- TAB 2: GLOBAL MULTIPLIERS -->
    {#if activeTab === 'global'}
      <div class="grid grid-cols-1 xl:grid-cols-2 gap-5">
        <section class="bf-card p-5 space-y-4">
          <div class="flex items-center justify-between gap-2">
            <div>
              <h3 class="text-sm font-semibold">全局伤害与爆炸倍率（真人 / 人机 100% 隔离）</h3>
              <p class="text-xs text-bf-muted mt-0.5">覆盖步兵伤害、载具/战马受击（仅缩伤害不缩维修）与爆炸，与具体武器规则相乘生效</p>
            </div>
            <button
              type="button"
              onclick={resetGlobalCombat}
              class="px-2.5 py-1 rounded text-xs bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
            >
              全部归 1
            </button>
          </div>

          <div class="space-y-3">
            {#each GLOBAL_COMBAT_PAIRS as pair (pair.hk)}
              <div class="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
                <SliderNumber
                  compact
                  label={`真人 ${pair.label}`}
                  value={tuning.global[pair.hk]}
                  min={pair.min}
                  sliderMax={pair.sliderMax}
                  step={0.1}
                  onchange={(v) => {
                    tuning.global[pair.hk] = v;
                    if (!isNearOne(v)) store.ensureTuningEnabled();
                  }}
                />
                <SliderNumber
                  compact
                  label={`人机 ${pair.label}`}
                  value={tuning.global[pair.bk]}
                  min={pair.min}
                  sliderMax={pair.sliderMax}
                  step={0.1}
                  onchange={(v) => {
                    tuning.global[pair.bk] = v;
                    if (!isNearOne(v)) store.ensureTuningEnabled();
                  }}
                />
              </div>
            {/each}
          </div>
        </section>

        <section class="bf-card p-5 space-y-4">
          <div class="flex items-center justify-between gap-2 flex-wrap">
            <div>
              <h3 class="text-sm font-semibold">全局武器与弹道倍率（Phase 2 + Phase 3 全隔离）</h3>
              <p class="text-xs text-bf-muted mt-0.5">
                射速、弹匣、换弹、过热、后坐力、散布、初速、重力、阻力全部支持按真人 / 人机双端独立生效
              </p>
            </div>
            <div class="flex items-center gap-2 flex-wrap">
              <div class="inline-flex p-0.5 rounded-md bg-[#0d1117] border border-white/8">
                {#each APPLY_MODES as am (am.value)}
                  <button
                    type="button"
                    onclick={() => setGlobalWeaponApplyMode(am.value)}
                    class="px-2 py-1 rounded text-[11px] font-medium cursor-pointer transition-colors {(tuning.global.weapon_apply_to ?? 'both') === am.value
                      ? 'bg-bf-brass/20 text-bf-brass-bright'
                      : 'text-bf-muted hover:text-bf-text'}"
                  >
                    {am.label}
                  </button>
                {/each}
              </div>
              <button
                type="button"
                onclick={resetGlobalEbx}
                class="px-2.5 py-1 rounded text-xs bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
              >
                全部归 1
              </button>
            </div>
          </div>

          {const gMode = $derived(tuning.global.weapon_apply_to ?? 'both')}
          <div class="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
            {#each EBX_CHANNELS as ch (ch.key)}
              {#if ch.shadowIsolated && ch.globalBotKey && gMode === 'split'}
                <SliderNumber
                  compact
                  label={`真人 · ${ch.label}`}
                  hint={ch.hint}
                  value={tuning.global[ch.globalKey]}
                  min={ch.min}
                  sliderMax={ch.sliderMax}
                  step={ch.step}
                  onchange={(v) => updateGlobalEbx(ch, 'human', v)}
                />
                <SliderNumber
                  compact
                  label={`人机 · ${ch.label}`}
                  hint={ch.hint}
                  value={tuning.global[ch.globalBotKey] ?? 1}
                  min={ch.min}
                  sliderMax={ch.sliderMax}
                  step={ch.step}
                  onchange={(v) => updateGlobalEbx(ch, 'bot', v)}
                />
              {:else if ch.shadowIsolated && ch.globalBotKey && gMode === 'bot_only'}
                <SliderNumber
                  compact
                  label={`仅人机 · ${ch.label}`}
                  hint={ch.hint}
                  value={tuning.global[ch.globalBotKey] ?? 1}
                  min={ch.min}
                  sliderMax={ch.sliderMax}
                  step={ch.step}
                  onchange={(v) => updateGlobalEbx(ch, 'bot', v)}
                />
              {:else if ch.shadowIsolated && gMode === 'human_only'}
                <SliderNumber
                  compact
                  label={`仅真人 · ${ch.label}`}
                  hint={ch.hint}
                  value={tuning.global[ch.globalKey]}
                  min={ch.min}
                  sliderMax={ch.sliderMax}
                  step={ch.step}
                  onchange={(v) => updateGlobalEbx(ch, 'human', v)}
                />
              {:else}
                <SliderNumber
                  compact
                  label={ch.label}
                  hint={ch.hint}
                  value={tuning.global[ch.globalKey]}
                  min={ch.min}
                  sliderMax={ch.sliderMax}
                  step={ch.step}
                  onchange={(v) => updateGlobalEbx(ch, 'human', v)}
                />
              {/if}
            {/each}
          </div>
        </section>
      </div>
    {/if}

    <!-- TAB 3: ADVANCED TYPEINFO REFLECTION FIELDS -->
    {#if activeTab === 'fields'}
      <section class="bf-card p-5 space-y-4">
        <div class="flex items-center justify-between gap-3 flex-wrap">
          <div>
            <h3 class="text-sm font-semibold">任意 Frostbite TypeInfo 字段覆写 ({tuning.fields.length}/128)</h3>
            <p class="text-xs text-bf-muted mt-0.5">支持点号多级指针反射（如 <code class="font-mono text-bf-text">ImpactFlame.DamageOverTime.AoERadius</code>）；工作台生成的专属规则也会透明显示在此。</p>
          </div>
          <button
            type="button"
            onclick={() => addCustomFieldForWeapon('*')}
            class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-md text-xs font-semibold bg-bf-brass hover:bg-bf-brass-bright text-[#0b0e12] cursor-pointer"
          >
            <Plus class="w-3.5 h-3.5" /> 添加字段规则
          </button>
        </div>

        <!-- Sample chips -->
        <div class="flex items-center gap-1.5 flex-wrap">
          <span class="text-xs text-bf-muted mr-1">快捷示例：</span>
          {#each FIELD_SAMPLES as sample (sample.label)}
            <button
              type="button"
              onclick={() => {
                if (tuning.fields.length >= 128) return;
                store.ensureTuningEnabled();
                tuning.fields.push({
                  target: sample.target,
                  root_obj: sample.root_obj,
                  path: sample.path,
                  op: sample.op,
                  value: sample.value,
                });
              }}
              class="px-2.5 py-1 rounded-md text-xs bg-white/5 hover:bg-bf-brass/18 text-bf-text hover:text-bf-brass-bright border border-white/8 cursor-pointer"
            >
              + {sample.label}
            </button>
          {/each}
        </div>

        <datalist id="bf1TuningTargets">
          {#each datalistOptions as opt (opt.id)}
            <option value={opt.id}>{opt.label}</option>
          {/each}
        </datalist>

        {#if tuning.fields.length === 0}
          <div class="py-10 text-center text-xs text-bf-muted bf-surface">
            暂无 TypeInfo 字段规则。可在上方点击快捷示例，或在「单武器分型工作台」中调节特殊武器参数自动生成。
          </div>
        {:else}
          <div class="space-y-2 overflow-x-auto">
            <div class="grid grid-cols-12 gap-2 px-2 text-[11px] font-medium text-bf-muted min-w-[740px]">
              <span class="col-span-3">目标武器 (* 或 ID)</span>
              <span class="col-span-2">根对象</span>
              <span class="col-span-4">点号字段路径</span>
              <span class="col-span-1">运算</span>
              <span class="col-span-1">数值</span>
              <span class="col-span-1 text-right">操作</span>
            </div>

            {#each tuning.fields as fr, idx (idx)}
              <div class="grid grid-cols-12 gap-2 items-center bf-surface p-2 min-w-[740px]">
                <input
                  type="text"
                  list="bf1TuningTargets"
                  class="col-span-3 bf-input px-2 py-1.5 text-xs font-mono"
                  bind:value={fr.target}
                  placeholder="* 或 U_MP18_Factory"
                />
                <select class="col-span-2 bf-input px-2 py-1.5 text-xs font-mono" bind:value={fr.root_obj}>
                  {#each TUNING_ROOT_OBJS as ro (ro)}
                    <option value={ro}>{ro}</option>
                  {/each}
                </select>
                <input
                  type="text"
                  class="col-span-4 bf-input px-2 py-1.5 text-xs font-mono"
                  bind:value={fr.path}
                  placeholder="FireLogic.RateOfFire"
                />
                <select class="col-span-1 bf-input px-1.5 py-1.5 text-xs font-mono" bind:value={fr.op}>
                  <option value="mul">× mul</option>
                  <option value="set">= set</option>
                </select>
                <input
                  type="number"
                  step="any"
                  class="col-span-1 bf-input px-2 py-1.5 text-xs font-mono text-right tabular-nums"
                  bind:value={fr.value}
                />
                <div class="col-span-1 flex justify-end">
                  <button
                    type="button"
                    onclick={() => tuning.fields.splice(idx, 1)}
                    class="p-1.5 rounded bg-bf-danger/12 hover:bg-bf-danger/25 text-bf-danger border border-bf-danger/30 cursor-pointer"
                    title="删除此规则"
                  >
                    <Trash2 class="w-3.5 h-3.5" />
                  </button>
                </div>
              </div>
            {/each}
          </div>
        {/if}
      </section>
    {/if}
  </div>
{/if}
