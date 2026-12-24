<script lang="ts">
  import { CheckCircle2, FileDiff, RotateCcw, Save } from '@lucide/svelte';
  import { store } from '../lib/store.svelte';

  const summaryParts = $derived.by(() => {
    const parts: string[] = [];
    const cLive = store.configDiffs.filter((d) => d.sync === 'live').length;
    const cRespawn = store.configDiffs.filter((d) => d.sync === 'respawn').length;
    const cRestart = store.configDiffs.filter((d) => d.sync === 'restart').length + (store.namesDirty ? 1 : 0);
    if (cLive) parts.push(`${cLive} 项热生效`);
    if (cRespawn) parts.push(`${cRespawn} 项复活生效`);
    if (cRestart) parts.push(`${cRestart} 项需重启`);
    if (store.tuningDirty) parts.push('数值热改 (bf1bot_tuning.cfg)');
    return parts;
  });
</script>

{#if store.hasAnyChanges}
  <footer class="shrink-0 bg-[#151a22] border-t border-bf-brass/45 px-5 py-3 flex items-center justify-between gap-4 shadow-[0_-8px_24px_rgba(0,0,0,0.45)] z-20">
    <div class="flex items-center gap-3 min-w-0">
      <span class="inline-flex items-center justify-center px-2 py-0.5 rounded-full bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/45 font-mono tabular-nums text-xs font-bold shrink-0">
        {store.totalDirtyCount} 项未保存
      </span>
      <span class="text-xs text-bf-text truncate">
        {summaryParts.join(' · ')}
      </span>
    </div>

    <div class="flex items-center gap-2 shrink-0">
      <button
        type="button"
        onclick={() => store.discardAll()}
        disabled={store.saving}
        class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-md text-xs font-medium text-bf-muted hover:text-bf-text bg-white/5 hover:bg-white/10 border border-white/8 cursor-pointer disabled:opacity-50"
      >
        <RotateCcw class="w-3.5 h-3.5" />
        <span>放弃修改</span>
      </button>

      {#if store.configDiffs.length > 0}
        <button
          type="button"
          onclick={() => (store.activePage = 'backups')}
          class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-md text-xs font-medium text-bf-text bg-bf-elevated hover:bg-bf-hover border border-bf-line cursor-pointer"
        >
          <FileDiff class="w-3.5 h-3.5 text-bf-brass" />
          <span>查看差异</span>
        </button>
      {/if}

      <button
        type="button"
        onclick={() => store.saveAll()}
        disabled={store.saving}
        class="inline-flex items-center gap-1.5 px-4 py-1.5 rounded-md text-xs font-bold bg-bf-brass hover:bg-bf-brass-bright text-[#0b0e12] shadow-md transition-colors cursor-pointer disabled:opacity-55"
      >
        <Save class="w-3.5 h-3.5" />
        <span>{store.saving ? '正在同步…' : '保存并热同步'}</span>
      </button>
    </div>
  </footer>
{:else}
  <footer class="shrink-0 h-8 bg-bf-panel/90 border-t border-white/6 px-5 flex items-center justify-between text-[11px] text-bf-muted">
    <span class="flex items-center gap-1.5">
      <CheckCircle2 class="w-3.5 h-3.5 text-bf-ok/80" />
      <span>配置与数值已与磁盘同步 · 局内支持 1 秒热加载</span>
    </span>
    <span class="font-mono text-bf-muted/70">
      {store.diskState?.game_dir ? '已连接游戏目录' : '等待选择目录'}
    </span>
  </footer>
{/if}
