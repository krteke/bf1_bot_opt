<script lang="ts">
  import {
    Activity,
    ArchiveRestore,
    Ban,
    Crosshair,
    HeartPulse,
    LayoutDashboard,
    ShieldAlert,
    SlidersHorizontal,
  } from '@lucide/svelte';
  import { store } from '../lib/store.svelte';
  import type { PageId } from '../lib/types';

  interface NavItem {
    id: PageId;
    label: string;
    sub: string;
  }

  const navItems: NavItem[] = [
    { id: 'overview', label: '概览与开局', sub: '健康 · 独立服 · 启动' },
    { id: 'rules', label: 'AI 与战场规则', sub: '精英 · 瞄准 · 载具配额' },
    { id: 'bans', label: '武器与装备禁用', sub: '黑名单 · 家族/变体' },
    { id: 'character', label: '角色与生存', sub: '移速 · 跳跃 · 锁血 · 血量' },
    { id: 'tuning', label: '武器数值工作台', sub: '分型调参 · 反射热改' },
    { id: 'telemetry', label: '实时监控与日志', sub: '兼容层 · Hook · 日志' },
    { id: 'backups', label: '预设与备份', sub: '回滚 · Diff · 预览' },
  ];

  const banCount = $derived(
    store.getBanList('weapons').length + store.getBanList('gadgets').length,
  );
  const weaponRuleCount = $derived(store.tuningDraft?.weapons.length ?? 0);
  const characterActiveCount = $derived(store.characterActiveCount);
  const tuningEnabled = $derived(store.tuningDraft?.enabled ?? false);
  const healthReady = $derived(store.diskState?.health?.ready ?? false);
</script>

<aside class="w-60 shrink-0 bg-bf-panel border-r border-white/7 flex flex-col select-none">
  <!-- Brand Header -->
  <div class="px-4 py-4 border-b border-white/7">
    <div class="flex items-center gap-2.5">
      <div
        class="w-8 h-8 rounded-md bg-gradient-to-br from-bf-brass to-[#8d5c17] flex items-center justify-center text-[#0b0e12] font-black text-xs tracking-tighter shadow-md"
      >
        BF1
      </div>
      <div class="min-w-0">
        <div class="flex items-center gap-1.5">
          <span class="font-bold text-sm tracking-wide text-bf-text">BF1BOT</span>
          <span class="text-[10px] font-mono px-1.5 py-0.5 rounded bg-bf-brass/15 text-bf-brass-bright border border-bf-brass/30">
            LINUX
          </span>
        </div>
        <div class="text-[11px] text-bf-muted truncate">Proton 战术管理面板</div>
      </div>
    </div>
  </div>

  <!-- Navigation Links -->
  <nav class="flex-1 p-2.5 space-y-1 overflow-y-auto">
    {#each navItems as item (item.id)}
      {const active = $derived(store.activePage === item.id)}
      <button
        type="button"
        onclick={() => (store.activePage = item.id)}
        class="w-full text-left px-3 py-2.5 rounded-lg flex items-center gap-3 transition-all cursor-pointer border relative {active
          ? 'bg-bf-brass/12 border-bf-brass/35 text-bf-text shadow-sm'
          : 'bg-transparent border-transparent text-bf-muted hover:text-bf-text hover:bg-white/4'}"
      >
        {#if active}
          <span class="absolute left-0 top-2 bottom-2 w-0.5 rounded-r bg-bf-brass"></span>
        {/if}

        <div class="shrink-0 {active ? 'text-bf-brass-bright' : 'text-bf-muted'}">
          {#if item.id === 'overview'}
            <LayoutDashboard class="w-4.5 h-4.5" />
          {:else if item.id === 'rules'}
            <ShieldAlert class="w-4.5 h-4.5" />
          {:else if item.id === 'bans'}
            <Ban class="w-4.5 h-4.5" />
          {:else if item.id === 'character'}
            <HeartPulse class="w-4.5 h-4.5" />
          {:else if item.id === 'tuning'}
            <SlidersHorizontal class="w-4.5 h-4.5" />
          {:else if item.id === 'telemetry'}
            <Activity class="w-4.5 h-4.5" />
          {:else}
            <ArchiveRestore class="w-4.5 h-4.5" />
          {/if}
        </div>

        <div class="min-w-0 flex-1">
          <div class="text-[13px] font-medium leading-tight truncate">{item.label}</div>
          <div class="text-[11px] text-bf-muted/75 truncate mt-0.5">{item.sub}</div>
        </div>

        <!-- Contextual status pills -->
        {#if item.id === 'overview'}
          <span
            class="w-2 h-2 rounded-full shrink-0 {store.livePanel.online
              ? 'bg-bf-ok shadow-[0_0_8px_rgba(63,185,80,0.75)]'
              : healthReady
                ? 'bg-bf-brass/70'
                : 'bg-bf-warn'}"
            title={store.livePanel.online ? '独立服 SHM 在线' : healthReady ? '目录就绪' : '目录需检查'}
          ></span>
        {:else if item.id === 'bans' && banCount > 0}
          <span class="text-[10px] font-mono tabular-nums px-1.5 py-0.5 rounded bg-bf-danger/15 text-bf-danger border border-bf-danger/30">
            {banCount}
          </span>
        {:else if item.id === 'character' && characterActiveCount > 0}
          <span
            class="text-[10px] font-mono tabular-nums px-1.5 py-0.5 rounded border {tuningEnabled
              ? 'bg-bf-ok/15 text-bf-ok border-bf-ok/30'
              : 'bg-white/6 text-bf-muted border-white/10'}"
          >
            {characterActiveCount}
          </span>
        {:else if item.id === 'tuning'}
          {#if tuningEnabled}
            <span class="text-[10px] font-mono tabular-nums px-1.5 py-0.5 rounded bg-bf-ok/15 text-bf-ok border border-bf-ok/30">
              {weaponRuleCount > 0 ? `${weaponRuleCount}` : 'ON'}
            </span>
          {:else if store.tuningDirty}
            <span class="w-2 h-2 rounded-full bg-bf-brass shrink-0"></span>
          {/if}
        {:else if item.id === 'backups' && store.configDiffs.length > 0}
          <span class="text-[10px] font-mono tabular-nums px-1.5 py-0.5 rounded bg-bf-brass/18 text-bf-brass-bright border border-bf-brass/35">
            {store.configDiffs.length}
          </span>
        {/if}
      </button>
    {/each}
  </nav>

  <!-- Footer Quick Live Status -->
  <div class="p-3 border-t border-white/7 bg-[#0e1217]/80 space-y-2">
    <div class="flex items-center justify-between text-[11px]">
      <span class="text-bf-muted flex items-center gap-1.5">
        <Crosshair class="w-3.5 h-3.5 text-bf-brass" />
        <span>SHM 独立服</span>
      </span>
      {#if store.livePanel.online}
        <span class="text-bf-ok font-mono tabular-nums">在线 · {store.livePanel.age_ms ?? 0}ms</span>
      {:else}
        <span class="text-bf-muted font-mono">离线</span>
      {/if}
    </div>
    <div class="text-[10px] text-bf-muted/70 flex items-center justify-between">
      <span>快捷键</span>
      <span class="font-mono">Ctrl+K 搜索 · Ctrl+S 保存</span>
    </div>
  </div>
</aside>
