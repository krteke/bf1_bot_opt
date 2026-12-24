<script lang="ts">
  import {
    AlertCircle,
    ChevronDown,
    FolderOpen,
    RefreshCw,
    Search,
  } from '@lucide/svelte';
  import { store } from '../lib/store.svelte';

  let dirInput = $state('');

  $effect(() => {
    dirInput = store.diskState?.game_dir ?? '';
  });

  const procText = $derived.by(() => {
    if (!store.processes.length) return '游戏未运行';
    const roleMap: Record<string, string> = {
      server: '独立服',
      solo: '单人局',
      client: '客户端',
      bootstrap: '引导中',
    };
    return store.processes.map((p) => `${roleMap[p.role] ?? p.role} #${p.pid}`).join(' + ');
  });

  const shortDir = $derived.by(() => {
    const full = store.diskState?.game_dir ?? '';
    if (!full) return '未选择游戏目录';
    const parts = full.split('/').filter(Boolean);
    if (parts.length <= 2) return full;
    return `…/${parts.slice(-2).join('/')}`;
  });

  async function applyDir() {
    if (!dirInput.trim()) return;
    await store.switchGameDir(dirInput);
  }
</script>

<header class="h-14 shrink-0 bg-bf-panel/95 backdrop-blur-sm border-b border-white/7 px-5 flex items-center justify-between gap-3 relative z-30">
  <!-- Left: Game Directory Capsule + Popover -->
  <div class="flex items-center gap-3 min-w-0">
    <div class="relative">
      <button
        type="button"
        onclick={() => (store.dirPopoverOpen = !store.dirPopoverOpen)}
        class="flex items-center gap-2 px-3 py-1.5 rounded-lg bg-bf-elevated hover:bg-bf-hover border border-bf-line text-xs transition-colors cursor-pointer max-w-[340px]"
        title={store.diskState?.game_dir || '点击切换游戏目录'}
      >
        <FolderOpen class="w-3.5 h-3.5 text-bf-brass shrink-0" />
        <span class="font-mono text-bf-text truncate">{shortDir}</span>
        <ChevronDown class="w-3.5 h-3.5 text-bf-muted shrink-0" />
      </button>

      {#if store.dirPopoverOpen}
        <button
          type="button"
          aria-label="关闭目录选择弹窗"
          class="fixed inset-0 z-30 cursor-default"
          onclick={() => (store.dirPopoverOpen = false)}
        ></button>
        <div class="absolute left-0 top-full mt-2 w-[480px] max-w-[90vw] bf-card p-4 z-40 border-white/12">
          <div class="text-xs font-semibold text-bf-text mb-2">切换《战地 1》游戏目录</div>
          <div class="flex gap-2">
            <input
              type="text"
              class="bf-input flex-1 px-2.5 py-1.5 font-mono text-xs"
              placeholder="/path/to/Battlefield 1"
              bind:value={dirInput}
              onkeydown={(e) => e.key === 'Enter' && applyDir()}
            />
            <button
              type="button"
              onclick={applyDir}
              class="px-3 py-1.5 rounded-md bg-bf-brass hover:bg-bf-brass-bright text-[#0b0e12] text-xs font-semibold cursor-pointer shrink-0"
            >
              切换
            </button>
          </div>

          {#if store.detectedDirs.length > 0}
            <div class="mt-3">
              <div class="text-[11px] text-bf-muted mb-1.5">自动检测到的 Steam 目录：</div>
              <div class="space-y-1 max-h-40 overflow-y-auto">
                {#each store.detectedDirs as d (d)}
                  <button
                    type="button"
                    onclick={() => store.switchGameDir(d)}
                    class="w-full text-left px-2.5 py-1.5 rounded text-xs font-mono truncate transition-colors cursor-pointer {d === store.diskState?.game_dir
                      ? 'bg-bf-brass/15 text-bf-brass-bright border border-bf-brass/35'
                      : 'bg-white/4 text-bf-text hover:bg-white/8 border border-transparent'}"
                  >
                    {d}
                  </button>
                {/each}
              </div>
            </div>
          {/if}
        </div>
      {/if}
    </div>

    <!-- Running Process Status -->
    <div
      class="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full text-xs border font-mono tabular-nums shrink-0 {store.processes.length > 0
        ? 'bg-bf-ok/12 text-bf-ok border-bf-ok/30'
        : 'bg-white/4 text-bf-muted border-white/8'}"
    >
      <span
        class="w-1.5 h-1.5 rounded-full {store.processes.length > 0
          ? 'bg-bf-ok animate-pulse'
          : 'bg-bf-muted/60'}"
      ></span>
      <span>{procText}</span>
    </div>

    <!-- External config.txt modification banner -->
    {#if store.externalModified}
      <div class="inline-flex items-center gap-2 px-2.5 py-1 rounded-lg bg-bf-warn/15 border border-bf-warn/40 text-xs text-bf-warn">
        <AlertCircle class="w-3.5 h-3.5 shrink-0" />
        <span>检测到外部修改了 config.txt</span>
        <button
          type="button"
          onclick={() => store.refreshFromDisk()}
          class="px-2 py-0.5 rounded bg-bf-warn text-[#0b0e12] font-semibold text-[11px] cursor-pointer hover:opacity-90"
        >
          重载
        </button>
      </div>
    {/if}
  </div>

  <!-- Right: Ctrl+K Trigger + Refresh -->
  <div class="flex items-center gap-2 shrink-0">
    <button
      type="button"
      onclick={() => (store.commandPaletteOpen = true)}
      class="flex items-center gap-2.5 px-3 py-1.5 rounded-lg bg-[#0d1117] hover:bg-bf-elevated border border-bf-line text-xs text-bf-muted hover:text-bf-text transition-colors cursor-pointer w-56 justify-between"
    >
      <span class="flex items-center gap-2 truncate">
        <Search class="w-3.5 h-3.5" />
        <span>搜索配置或武器…</span>
      </span>
      <kbd class="px-1.5 py-0.5 rounded bg-white/6 border border-white/10 font-mono text-[10px] text-bf-muted">
        Ctrl+K
      </kbd>
    </button>

    <button
      type="button"
      onclick={() => store.refreshFromDisk()}
      class="p-2 rounded-lg bg-bf-elevated hover:bg-bf-hover border border-bf-line text-bf-muted hover:text-bf-text transition-colors cursor-pointer"
      title="从磁盘重新加载配置与健康状态"
    >
      <RefreshCw class="w-4 h-4" />
    </button>
  </div>
</header>
