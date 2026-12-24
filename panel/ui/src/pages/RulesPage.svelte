<script lang="ts">
  import {
    Car,
    Cpu,
    Crosshair,
    Crown,
    Flame,
    RotateCcw,
    Sliders,
    Users,
  } from '@lucide/svelte';
  import FieldControl from '../components/FieldControl.svelte';
  import SyncBadge from '../components/SyncBadge.svelte';
  import ToggleSwitch from '../components/ToggleSwitch.svelte';
  import { api } from '../lib/api';
  import { readEnumPref, store, writeLocalStorage } from '../lib/store.svelte';
  import type { OfflineFieldSpec } from '../lib/types';

  const SUB_TABS = ['all', 'elite_infantry', 'aim_damage', 'vehicles', 'respawn_bots'] as const;
  type SubTab = (typeof SUB_TABS)[number];
  let subTab = $state<SubTab>(readEnumPref('bf1_rules_subtab', SUB_TABS, 'all'));

  $effect(() => {
    writeLocalStorage('bf1_rules_subtab', subTab);
  });

  $effect(() => {
    // When Ctrl+K jumps to a rule, show all sections so the target DOM node is mounted
    if (store.highlightTarget && store.activePage === 'rules') {
      subTab = 'all';
    }
  });

  const CHOICE_LABELS: Record<string, string> = {
    off: '关闭 (不限)',
    loose: '宽松 (优先本阵营)',
    strict: '严格 (仅本阵营)',
    entente: '协约国',
    central: '同盟国',
  };

  function fieldsByGroup(g: string): OfflineFieldSpec[] {
    return (store.schema?.offline_fields ?? []).filter((f) => f.group === g);
  }

  function formatChoices(choices?: string[]) {
    return (choices ?? []).map((c) => ({ value: c, label: CHOICE_LABELS[c] ?? c }));
  }

  // Infantry weight bar calculation
  const weights = $derived.by(() => {
    const o = store.configDraft?.offline;
    if (!o) return [];
    const vals = [
      { label: '突击', v: Number(o.class_weight_assault || 0), cls: 'bg-[#e06c4e]' },
      { label: '医疗', v: Number(o.class_weight_medic || 0), cls: 'bg-[#3fb950]' },
      { label: '支援', v: Number(o.class_weight_support || 0), cls: 'bg-[#d99b38]' },
      { label: '侦察', v: Number(o.class_weight_scout || 0), cls: 'bg-[#58a6ff]' },
    ];
    const total = vals.reduce((a, b) => a + b.v, 0) || 1;
    return vals.map((x) => ({ ...x, pct: (x.v / total) * 100 }));
  });

  // Damage preview calculation
  const damagePreview = $derived.by(() => {
    const o = store.configDraft?.offline;
    if (!o) return { dealt: 100, taken: 100, bots: 100 };
    const g = Number(o.soldier_damage_percent || 100) / 100;
    return {
      dealt: Math.round(g * Number(o.player_damage_dealt_percent || 100)),
      taken: Math.round(g * Number(o.player_damage_taken_percent || 100)),
      bots: Math.round(g * Number(o.ai_damage_percent || 100)),
    };
  });

  // Bot names editor text & UTF-8 byte validation (local buffer so Enter/spaces don't fight cursor)
  let rawNamesText = $state('');
  let namesFocused = $state(false);

  $effect(() => {
    const joined = store.namesDraft.join('\n');
    if (!namesFocused) {
      rawNamesText = joined;
    }
  });

  const namesValidation = $derived.by(() => {
    const enc = new TextEncoder();
    const tooLong = store.namesDraft.filter((s) => enc.encode(s).length > 23);
    return { count: store.namesDraft.length, tooLong };
  });

  function updateNamesText(raw: string) {
    rawNamesText = raw;
    store.namesDraft = raw
      .split('\n')
      .map((s) => s.trim())
      .filter(Boolean);
  }

  async function loadDefaultNames() {
    try {
      const res = await api.defaultNames();
      store.namesDraft = res.names || [];
      rawNamesText = store.namesDraft.join('\n');
      store.notify('已载入内置 64 个人机代号', 'info');
    } catch (err) {
      store.notify(err instanceof Error ? err.message : String(err), 'err');
    }
  }

  function toggleEliteBit(bit: number) {
    if (!store.configDraft) return;
    const cur = Number(store.configDraft.offline.EliteMask || 0);
    store.configDraft.offline.EliteMask = (cur & bit) ? (cur & ~bit) : (cur | bit);
  }

  function setAimPreset(pct: number) {
    if (!store.configDraft) return;
    store.configDraft.match.AimErrorPercent = pct;
    store.configDraft.offline.AimErrorBoost = pct > 100;
    store.notify(`瞄准误差已设为 ${pct}%（${pct > 100 ? '已自动开启强化瞄准误差' : '已关闭强化误差'}）`, 'info');
  }

  function resetOps() {
    if (!store.configDraft || !store.schema) return;
    for (const f of store.schema.operations_fields) {
      store.configDraft.operations[f.key] = -1;
    }
    store.notify('行动模式票数已全部恢复原版 (-1)', 'info');
  }

  function setClaimGroup(groupId: string, val: number) {
    if (!store.configDraft || !store.schema) return;
    const grp = store.schema.vehicle_claim_groups.find((g) => g.id === groupId);
    if (!grp) return;
    for (const [k] of grp.items) {
      store.configDraft.offline[k] = val;
    }
  }

  const show = (tab: SubTab) => subTab === 'all' || subTab === tab;
</script>

{#if store.schema && store.configDraft && store.diskState}
  {const cfg = $derived(store.configDraft)}
  {const orig = $derived(store.diskState.config)}

  <div class="space-y-5">
    <!-- Section Filter Bar -->
    <div class="flex items-center justify-between gap-3 flex-wrap">
      <div class="inline-flex p-1 rounded-lg bg-bf-panel border border-white/8 flex-wrap gap-0.5">
        {#each [
          { id: 'all', label: '全部规则' },
          { id: 'elite_infantry', label: '精英 · 步兵 · 代号' },
          { id: 'aim_damage', label: '瞄准 · 烟雾 · 伤害 · 票数' },
          { id: 'vehicles', label: '载具规则与配额' },
          { id: 'respawn_bots', label: '重生 · 性能 · 原版开关' },
        ] as t (t.id)}
          <button
            type="button"
            onclick={() => (subTab = t.id as SubTab)}
            class="px-3 py-1.5 rounded-md text-xs font-medium transition-colors cursor-pointer {subTab === t.id
              ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40'
              : 'text-bf-muted hover:text-bf-text border border-transparent'}"
          >
            {t.label}
          </button>
        {/each}
      </div>
    </div>

    <!-- 1. ELITES + INFANTRY + BOT NAMES -->
    {#if show('elite_infantry')}
      <div class="grid grid-cols-1 xl:grid-cols-2 gap-5">
        <!-- Elites -->
        <section class="bf-card p-5 space-y-4">
          <div class="flex items-center justify-between gap-2">
            <div class="flex items-center gap-2">
              <Crown class="w-4.5 h-4.5 text-bf-brass" />
              <h2 class="text-sm font-semibold">精英兵部署</h2>
            </div>
            <SyncBadge sync="respawn" />
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
            {#each fieldsByGroup('elite').filter((f) => f.key !== 'EliteMask') as f (f.key)}
              <FieldControl
                jumpId={`offline.${f.key}`}
                label={f.label}
                desc={f.desc}
                type={f.type}
                sync={f.sync}
                value={cfg.offline[f.key]}
                original={orig.offline[f.key]}
                min={f.min}
                max={f.max}
                step={f.step}
                onchange={(v) => (cfg.offline[f.key] = v)}
              />
            {/each}
          </div>

          <div data-jump-id="offline.EliteMask" class="pt-2 border-t border-white/6">
            <div class="text-xs font-medium text-bf-muted mb-2.5">允许人机出场的精英职业 (EliteMask = {cfg.offline.EliteMask})</div>
            <div class="grid grid-cols-2 sm:grid-cols-3 gap-2">
              {#each store.schema.elite_classes as ec (ec.id)}
                {const enabled = $derived((Number(cfg.offline.EliteMask || 0) & ec.bit) !== 0)}
                <button
                  type="button"
                  onclick={() => toggleEliteBit(ec.bit)}
                  class="px-3 py-2 rounded-lg text-left text-xs border transition-all cursor-pointer flex items-center justify-between gap-2 {enabled
                    ? 'bg-bf-brass/14 border-bf-brass/45 text-bf-text'
                    : 'bg-bf-elevated border-bf-line text-bf-muted hover:text-bf-text'}"
                >
                  <span class="truncate">{ec.label}</span>
                  <span class="w-2 h-2 rounded-full shrink-0 {enabled ? 'bg-bf-brass' : 'bg-white/15'}"></span>
                </button>
              {/each}
            </div>
          </div>
        </section>

        <!-- Infantry weights & preferences -->
        <section class="bf-card p-5 space-y-4">
          <div class="flex items-center justify-between gap-2">
            <div class="flex items-center gap-2">
              <Users class="w-4.5 h-4.5 text-bf-brass" />
              <h2 class="text-sm font-semibold">步兵兵种权重与配装偏好</h2>
            </div>
            <SyncBadge sync="respawn" />
          </div>

          <!-- Weight visual bar -->
          <div class="space-y-1.5">
            <div class="h-2.5 rounded-full overflow-hidden flex bg-[#0d1117] border border-white/8">
              {#each weights as w (w.label)}
                <div class="{w.cls} transition-all duration-200" style="width: {w.pct.toFixed(1)}%" title="{w.label} {w.pct.toFixed(1)}%"></div>
              {/each}
            </div>
            <div class="flex items-center justify-between text-[11px] font-mono tabular-nums text-bf-muted">
              {#each weights as w (w.label)}
                <span class="flex items-center gap-1">
                  <span class="w-2 h-2 rounded-full {w.cls}"></span>
                  {w.label} {w.pct.toFixed(0)}%
                </span>
              {/each}
            </div>
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
            {#each fieldsByGroup('infantry') as f (f.key)}
              <FieldControl
                jumpId={`offline.${f.key}`}
                label={f.label}
                desc={f.desc}
                type={f.type}
                sync={f.sync}
                value={cfg.offline[f.key]}
                original={orig.offline[f.key]}
                min={f.min}
                max={f.max}
                step={f.step}
                choices={formatChoices(f.choices)}
                onchange={(v) => (cfg.offline[f.key] = v)}
              />
            {/each}
          </div>
        </section>
      </div>

      <!-- Custom Bot Names -->
      <section class="bf-card p-5 space-y-3">
        <div class="flex items-center justify-between gap-3 flex-wrap">
          <div class="flex items-center gap-2">
            <h2 class="text-sm font-semibold">自定义人机代号 (bf1bot_names.txt)</h2>
            <SyncBadge sync="restart" />
          </div>
          <button
            type="button"
            onclick={loadDefaultNames}
            class="px-3 py-1 rounded-md text-xs bg-white/5 hover:bg-white/10 text-bf-text border border-white/10 cursor-pointer"
          >
            载入内置 64 名称
          </button>
        </div>

        <div class="grid grid-cols-1 lg:grid-cols-12 gap-4 items-start">
          <div class="lg:col-span-4 space-y-2">
            {#each fieldsByGroup('names') as f (f.key)}
              <FieldControl
                jumpId={`offline.${f.key}`}
                label={f.label}
                desc={f.desc}
                type={f.type}
                sync={f.sync}
                value={cfg.offline[f.key]}
                original={orig.offline[f.key]}
                onchange={(v) => (cfg.offline[f.key] = v)}
              />
            {/each}
            <div class="bf-surface px-3 py-2 text-xs text-bf-muted font-mono tabular-nums space-y-1">
              <div>当前代号数：<strong class="text-bf-text">{namesValidation.count}</strong> / 255</div>
              {#if !store.diskState.bot_names_exists && namesValidation.count === 0}
                <div class="text-bf-brass-bright font-sans">
                  尚未创建 bf1bot_names.txt（留空时游戏内置英文随机名；点右上角可载入 64 个预设代号并保存生成文件）
                </div>
              {:else if namesValidation.tooLong.length > 0}
                <div class="text-bf-danger">
                  有 {namesValidation.tooLong.length} 个超过 23 字节 UTF-8 上限：{namesValidation.tooLong[0]}
                </div>
              {:else}
                <div class="text-bf-ok">所有代号长度均符合 23 字节 UTF-8 规范 ✓</div>
              {/if}
            </div>
          </div>

          <textarea
            rows="6"
            class="lg:col-span-8 bf-input w-full p-3 text-xs font-mono leading-relaxed {store.namesDirty ? 'bf-dirty' : ''}"
            value={rawNamesText}
            onfocus={() => (namesFocused = true)}
            onblur={() => {
              namesFocused = false;
              rawNamesText = store.namesDraft.join('\n');
            }}
            oninput={(e) => updateNamesText((e.currentTarget as HTMLTextAreaElement).value)}
            placeholder="每行一个代号，UTF-8 不超过 23 字节，最多 255 个"
          ></textarea>
        </div>
      </section>
    {/if}

    <!-- 2. AIM / SMOKE / CAVALRY + DAMAGE + OPERATIONS -->
    {#if show('aim_damage')}
      <div class="grid grid-cols-1 xl:grid-cols-2 gap-5">
        <!-- Aim, Smoke & Cavalry -->
        <section class="bf-card p-5 space-y-4">
          <div class="flex items-center justify-between gap-2 flex-wrap">
            <div class="flex items-center gap-2">
              <Crosshair class="w-4.5 h-4.5 text-bf-brass" />
              <h2 class="text-sm font-semibold">瞄准、烟雾与反骑兵</h2>
              <SyncBadge sync="live" />
            </div>
            <div class="flex items-center gap-1.5">
              <span class="text-[11px] text-bf-muted">误差预设：</span>
              {#each [
                { pct: 175, lbl: '温和 175%' },
                { pct: 100, lbl: '原版 100%' },
                { pct: 70, lbl: '硬核 70%' },
              ] as p (p.pct)}
                <button
                  type="button"
                  onclick={() => setAimPreset(p.pct)}
                  class="px-2 py-1 rounded text-[11px] font-mono bg-white/5 hover:bg-bf-brass/20 text-bf-text hover:text-bf-brass-bright border border-white/8 cursor-pointer"
                >
                  {p.lbl}
                </button>
              {/each}
            </div>
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
            {#each fieldsByGroup('combat') as f (f.key)}
              <FieldControl
                jumpId={`offline.${f.key}`}
                label={f.label}
                desc={f.desc}
                type={f.type}
                sync={f.sync}
                value={cfg.offline[f.key]}
                original={orig.offline[f.key]}
                min={f.min}
                max={f.max}
                step={f.step}
                onchange={(v) => (cfg.offline[f.key] = v)}
              />
            {/each}
          </div>

          <div class="pt-2 border-t border-white/6">
            <div class="text-xs font-medium text-bf-muted mb-2.5">骑兵防集火调优</div>
            <div class="grid grid-cols-1 sm:grid-cols-3 gap-3">
              {#each fieldsByGroup('cavalry') as f (f.key)}
                <FieldControl
                  jumpId={`offline.${f.key}`}
                  label={f.label}
                  desc={f.desc}
                  type={f.type}
                  sync={f.sync}
                  value={cfg.offline[f.key]}
                  original={orig.offline[f.key]}
                  min={f.min}
                  max={f.max}
                  step={f.step}
                  onchange={(v) => (cfg.offline[f.key] = v)}
                />
              {/each}
            </div>
          </div>
        </section>

        <!-- Infantry Damage Multipliers -->
        <section class="bf-card p-5 space-y-4">
          <div class="flex items-center justify-between gap-2">
            <div class="flex items-center gap-2">
              <Flame class="w-4.5 h-4.5 text-bf-brass" />
              <h2 class="text-sm font-semibold">步兵伤害倍率</h2>
            </div>
            <SyncBadge sync="live" />
          </div>

          <div class="grid grid-cols-3 gap-2.5">
            <div class="bf-surface px-3 py-2 text-center">
              <div class="text-[11px] text-bf-muted">玩家实际输出</div>
              <div class="text-base font-mono tabular-nums font-bold text-bf-brass-bright mt-0.5">{damagePreview.dealt}%</div>
            </div>
            <div class="bf-surface px-3 py-2 text-center">
              <div class="text-[11px] text-bf-muted">玩家实际承伤</div>
              <div class="text-base font-mono tabular-nums font-bold text-bf-text mt-0.5">{damagePreview.taken}%</div>
            </div>
            <div class="bf-surface px-3 py-2 text-center">
              <div class="text-[11px] text-bf-muted">人机互伤倍率</div>
              <div class="text-base font-mono tabular-nums font-bold text-bf-text mt-0.5">{damagePreview.bots}%</div>
            </div>
          </div>

          <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
            {#each fieldsByGroup('damage') as f (f.key)}
              <FieldControl
                jumpId={`offline.${f.key}`}
                label={f.label}
                desc={f.desc}
                type={f.type}
                sync={f.sync}
                value={cfg.offline[f.key]}
                original={orig.offline[f.key]}
                min={f.min}
                max={f.max}
                step={f.step}
                onchange={(v) => (cfg.offline[f.key] = v)}
              />
            {/each}
          </div>
        </section>
      </div>

      <!-- Operations Tickets -->
      <section class="bf-card p-5 space-y-4">
        <div class="flex items-center justify-between gap-2">
          <div class="flex items-center gap-2">
            <h2 class="text-sm font-semibold">行动模式票数 ([Operations]，-1 = 原版)</h2>
            <SyncBadge sync="restart" />
          </div>
          <button
            type="button"
            onclick={resetOps}
            class="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-md text-xs bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
          >
            <RotateCcw class="w-3.5 h-3.5" /> 全部恢复原版 (-1)
          </button>
        </div>

        <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-3">
          {#each store.schema.operations_fields as f (f.key)}
            <FieldControl
              jumpId={`operations.${f.key}`}
              label={f.label}
              type="int"
              sync={f.sync}
              value={cfg.operations[f.key]}
              original={orig.operations[f.key]}
              min={f.stock}
              max={f.max}
              step={1}
              onchange={(v) => (cfg.operations[f.key] = Number(v))}
            />
          {/each}
        </div>
      </section>
    {/if}

    <!-- 3. VEHICLE RULES & 22 CLAIMS -->
    {#if show('vehicles')}
      <section class="bf-card p-5 space-y-4">
        <div class="flex items-center justify-between gap-2">
          <div class="flex items-center gap-2">
            <Car class="w-4.5 h-4.5 text-bf-brass" />
            <h2 class="text-sm font-semibold">换边、换座与载具驾驶规则</h2>
          </div>
          <SyncBadge sync="live" />
        </div>
        <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-3">
          {#each fieldsByGroup('vehicle') as f (f.key)}
            <FieldControl
              jumpId={`offline.${f.key}`}
              label={f.label}
              desc={f.desc}
              type={f.type}
              sync={f.sync}
              value={cfg.offline[f.key]}
              original={orig.offline[f.key]}
              min={f.min}
              max={f.max}
              step={f.step}
              onchange={(v) => (cfg.offline[f.key] = v)}
            />
          {/each}
        </div>
      </section>

      <!-- 22 Vehicle & Stationary Claims -->
      <section class="bf-card p-5 space-y-5">
        <div class="flex items-center justify-between gap-2 flex-wrap">
          <div>
            <div class="flex items-center gap-2">
              <h2 class="text-sm font-semibold">载具与固定武器 AI 占用配额</h2>
              <SyncBadge sync="live" />
            </div>
            <p class="text-xs text-bf-muted mt-0.5">0% = 完全留给玩家 · 100% = 原版 AI 配额</p>
          </div>
        </div>

        <div class="space-y-4">
          {#each store.schema.vehicle_claim_groups as grp (grp.id)}
            <div class="bf-surface p-4 space-y-3">
              <div class="flex items-center justify-between gap-2 flex-wrap">
                <h3 class="text-xs font-semibold text-bf-brass-bright">{grp.label}</h3>
                <div class="flex items-center gap-1.5">
                  <button
                    type="button"
                    onclick={() => setClaimGroup(grp.id, 100)}
                    class="px-2 py-0.5 rounded text-[11px] bg-white/5 hover:bg-white/12 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
                  >
                    全部 100%
                  </button>
                  <button
                    type="button"
                    onclick={() => setClaimGroup(grp.id, 50)}
                    class="px-2 py-0.5 rounded text-[11px] bg-white/5 hover:bg-white/12 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
                  >
                    全部 50%
                  </button>
                  <button
                    type="button"
                    onclick={() => setClaimGroup(grp.id, 0)}
                    class="px-2 py-0.5 rounded text-[11px] bg-bf-danger/12 hover:bg-bf-danger/22 text-bf-danger border border-bf-danger/30 cursor-pointer"
                  >
                    全部禁开 (0%)
                  </button>
                </div>
              </div>

              <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4 gap-3">
                {#each grp.items as [k, label] (k)}
                  {const val = $derived(Number(cfg.offline[k] ?? 100))}
                  {const dirty = $derived(val !== orig.offline[k])}
                  <div
                    data-jump-id={`offline.${k}`}
                    class="bg-[#0e1218] border border-white/7 rounded-md px-3 py-2 {dirty ? 'bf-dirty' : ''}"
                  >
                    <div class="flex items-center justify-between text-xs mb-1.5">
                      <span class="truncate text-bf-text">{label}</span>
                      <span
                        class="font-mono tabular-nums font-semibold {val === 0
                          ? 'text-bf-danger'
                          : val < 100
                            ? 'text-bf-brass-bright'
                            : 'text-bf-muted'}"
                      >
                        {val}%
                      </span>
                    </div>
                    <input
                      type="range"
                      class="bf-range w-full"
                      min="0"
                      max="100"
                      step="5"
                      value={val}
                      oninput={(e) => (cfg.offline[k] = Number((e.currentTarget as HTMLInputElement).value))}
                    />
                  </div>
                {/each}
              </div>
            </div>
          {/each}
        </div>
      </section>
    {/if}

    <!-- 4. RESPAWN / PERFORMANCE + 20 NATIVE BOT SWITCHES -->
    {#if show('respawn_bots')}
      <section class="bf-card p-5 space-y-4">
        <div class="flex items-center justify-between gap-2 flex-wrap">
          <div class="flex items-center gap-2">
            <Cpu class="w-4.5 h-4.5 text-bf-brass" />
            <h2 class="text-sm font-semibold">重生时间、性能调度与遥测采样</h2>
          </div>
          <div class="flex items-center gap-2">
            <button
              type="button"
              onclick={() => {
                cfg.offline.EngineProcessors = 0;
                store.notify('已设为 64 人推荐（引擎线程自动）', 'info');
              }}
              class="px-2.5 py-1 rounded text-xs bg-white/5 hover:bg-white/10 text-bf-text border border-white/8 cursor-pointer"
            >
              64 人推荐
            </button>
            <button
              type="button"
              onclick={() => {
                cfg.offline.EngineProcessors = 16;
                store.notify('已设为 128 人优化（引擎 16 线程，请重新复制启动参数）', 'info');
              }}
              class="px-2.5 py-1 rounded text-xs bg-bf-brass/15 hover:bg-bf-brass/25 text-bf-brass-bright border border-bf-brass/35 cursor-pointer"
            >
              128 人优化
            </button>
          </div>
        </div>

        <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-3">
          {#each [...fieldsByGroup('respawn'), ...fieldsByGroup('perf'), ...fieldsByGroup('telemetry')] as f (f.key)}
            <FieldControl
              jumpId={`offline.${f.key}`}
              label={f.label}
              desc={f.desc}
              type={f.type}
              sync={f.sync}
              value={cfg.offline[f.key]}
              original={orig.offline[f.key]}
              min={f.min}
              max={f.max}
              step={f.step}
              onchange={(v) => (cfg.offline[f.key] = v)}
            />
          {/each}
        </div>
      </section>

      <!-- 20 Native [Bots] Switches -->
      <section class="bf-card p-5 space-y-4">
        <div class="flex items-center justify-between gap-2">
          <div class="flex items-center gap-2">
            <Sliders class="w-4.5 h-4.5 text-bf-brass" />
            <h2 class="text-sm font-semibold">原版人机行为总开关 ([Bots])</h2>
          </div>
          <SyncBadge sync="restart" />
        </div>

        <div class="grid grid-cols-1 lg:grid-cols-3 gap-4">
          {#each [
            { id: 'combat', title: '战斗与支援' },
            { id: 'vehicle', title: '载具与驾驶' },
            { id: 'nav', title: '导航与移动' },
          ] as grp (grp.id)}
            <div class="bf-surface p-3.5 space-y-2">
              <h3 class="text-xs font-semibold text-bf-brass-bright pb-1.5 border-b border-white/6">{grp.title}</h3>
              {#each store.schema.bot_switches.filter((s) => s.group === grp.id) as sw (sw.key)}
                {const val = $derived(Boolean(cfg.switches[sw.key]))}
                {const dirty = $derived(val !== orig.switches[sw.key])}
                <div
                  data-jump-id={`switches.${sw.key}`}
                  class="flex items-center justify-between gap-2 px-2 py-1.5 rounded {dirty ? 'bf-dirty' : ''}"
                >
                  <div class="min-w-0">
                    <div class="text-xs text-bf-text truncate">{sw.label}</div>
                    <div class="text-[10px] font-mono text-bf-muted">{sw.key}</div>
                  </div>
                  <ToggleSwitch
                    checked={val}
                    label={sw.label}
                    onchange={(next) => (cfg.switches[sw.key] = next)}
                  />
                </div>
              {/each}
            </div>
          {/each}
        </div>
      </section>
    {/if}
  </div>
{/if}
