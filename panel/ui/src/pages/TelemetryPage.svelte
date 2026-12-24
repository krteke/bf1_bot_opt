<script lang="ts">
  import { onMount } from 'svelte';
  import { Activity, Copy, Cpu, FileText, RefreshCw, Shield } from '@lucide/svelte';
  import { api } from '../lib/api';
  import { readEnumPref, store, writeLocalStorage } from '../lib/store.svelte';

  const LOG_FILES = [
    'bf1bot_test5.log',
    'bf1_proxy.log',
    'bf1_proxy_server.log',
    'dedicated.log',
  ] as const;

  let selectedLog = $state<string>(readEnumPref('bf1_telemetry_log', LOG_FILES, 'bf1bot_test5.log'));

  $effect(() => {
    writeLocalStorage('bf1_telemetry_log', selectedLog);
  });
  let logsMap = $state<Record<string, string>>({});
  let loadingLogs = $state(false);

  async function loadLogs() {
    loadingLogs = true;
    try {
      const res = await api.logs();
      logsMap = res.logs || {};
    } catch (err) {
      store.notify(err instanceof Error ? err.message : String(err), 'err');
    } finally {
      loadingLogs = false;
    }
  }

  onMount(() => {
    void store.pollLive();
    void loadLogs();
  });

  const t = $derived(store.telemetry);
  const lx = $derived(t.linux_compat);
  const hookEntries = $derived(Object.entries(t.hooks || {}));
  const combat = $derived(t.combat || {});
  const sight = $derived(t.sight || {});
  const cav = $derived(t.cavalry || {});

  const eliteLogText = $derived.by(() => {
    const el = t.elites || {};
    const lines: string[] = [];
    if (el.player_ready) lines.push(`玩家精英兵部署掩码: ${el.player_ready}`);
    if (el.active || el.total) lines.push(`人机精英兵 活跃=${el.active || '-'} 累计=${el.total || '-'}`);
    if (el.recent?.length) lines.push(...el.recent);
    if (t.team_switches?.length) lines.push('--- 换边记录 ---', ...t.team_switches);
    return lines.length ? lines.join('\n') : '暂无精英兵或换边记录';
  });

  const activeLogText = $derived(logsMap[selectedLog] || `(${selectedLog} 不存在或为空)`);

  async function copyLog() {
    try {
      await navigator.clipboard.writeText(activeLogText);
      store.notify('日志内容已复制', 'ok');
    } catch {
      store.notify('复制失败', 'err');
    }
  }
</script>

<div class="space-y-5">
  <!-- Top row: Linux Compat + Hooks -->
  <div class="grid grid-cols-1 xl:grid-cols-2 gap-5">
    <section class="bf-card p-5">
      <div class="flex items-center justify-between gap-2 mb-4">
        <div class="flex items-center gap-2">
          <Cpu class="w-4.5 h-4.5 text-bf-brass" />
          <h2 class="text-sm font-semibold">Linux 补丁运行状态 (bf1_proxy.log)</h2>
        </div>
        <span
          class="px-2 py-0.5 rounded-full text-[11px] border {lx?.has_log
            ? 'bg-bf-ok/15 text-bf-ok border-bf-ok/35'
            : 'bg-white/5 text-bf-muted border-white/10'}"
        >
          {lx?.has_log ? '已记录' : '无日志'}
        </span>
      </div>

      <div class="grid grid-cols-2 gap-2.5">
        <div class="bf-surface px-3 py-2">
          <div class="text-[11px] text-bf-muted">XCA 解压调用</div>
          <div class="text-sm font-mono tabular-nums mt-0.5">{lx?.xca_calls ?? 0}</div>
        </div>
        <div class="bf-surface px-3 py-2">
          <div class="text-[11px] text-bf-muted">CpuSet EAT 补丁</div>
          <div class="text-xs font-mono mt-1 truncate">{lx?.cpuset_eat?.join(', ') || '未触发 / 无需'}</div>
        </div>
        <div class="bf-surface px-3 py-2">
          <div class="text-[11px] text-bf-muted">签名重定向 (WVT)</div>
          <div class="text-sm font-mono tabular-nums mt-0.5">{lx?.wvt_redirects ?? 0}</div>
        </div>
        <div class="bf-surface px-3 py-2">
          <div class="text-[11px] text-bf-muted">-dataPath 透传</div>
          <div class="text-sm font-mono tabular-nums mt-0.5">{lx?.datapath_injects ?? 0}</div>
        </div>
      </div>
    </section>

    <section class="bf-card p-5">
      <div class="flex items-center justify-between gap-2 mb-4">
        <div class="flex items-center gap-2">
          <Shield class="w-4.5 h-4.5 text-bf-brass" />
          <h2 class="text-sm font-semibold">v0.5 / v0.5.1 Hook 加载状态</h2>
        </div>
        <span
          class="px-2 py-0.5 rounded-full text-[11px] font-mono border {t.has_log
            ? 'bg-bf-ok/15 text-bf-ok border-bf-ok/35'
            : 'bg-white/5 text-bf-muted border-white/10'}"
        >
          {t.has_log ? t.version || '已记录' : '无日志'}
        </span>
      </div>

      {#if hookEntries.length === 0}
        <div class="text-xs text-bf-muted py-6 text-center bf-surface">
          启动单人局或独立服后显示 Hook 加载详情
        </div>
      {:else}
        <div class="flex flex-wrap gap-2">
          {#each hookEntries as [k, v] (k)}
            <span
              class="px-2.5 py-1 rounded-md text-xs font-mono border {v !== '0'
                ? 'bg-bf-ok/12 text-bf-ok border-bf-ok/30'
                : 'bg-white/4 text-bf-muted border-white/10'}"
            >
              {k}={v}
            </span>
          {/each}
        </div>
      {/if}
    </section>
  </div>

  <!-- Middle row: Combat / Sight+Cavalry / Elites+Team -->
  <div class="grid grid-cols-1 lg:grid-cols-3 gap-5">
    <section class="bf-card p-5">
      <div class="flex items-center gap-2 mb-3">
        <Activity class="w-4 h-4 text-bf-brass" />
        <h3 class="text-sm font-semibold">战斗与伤害统计</h3>
      </div>
      {#if Object.keys(combat).length === 0}
        <p class="text-xs text-bf-muted leading-relaxed">
          暂无伤害改写统计（100% 原版倍率下不计改写，如需统计原始命中请开启 <code class="font-mono text-bf-text">observe_combat</code>）。
        </p>
      {:else}
        <div class="grid grid-cols-2 gap-2">
          {#each [
            ['玩家输出改写', combat.outgoing],
            ['玩家承伤改写', combat.incoming],
            ['人机互伤改写', combat.bots],
            ['最近伤害缩放', combat.last],
            ['最近血量变化', combat.hp],
            ['瞄准调整次数', combat.adjusted],
          ] as [k, v] (k)}
            <div class="bf-surface px-2.5 py-2">
              <div class="text-[11px] text-bf-muted">{k}</div>
              <div class="text-xs font-mono tabular-nums mt-0.5">{v || '-'}</div>
            </div>
          {/each}
        </div>
      {/if}
    </section>

    <section class="bf-card p-5">
      <h3 class="text-sm font-semibold mb-3">视线 / 烟雾 / 反骑兵</h3>
      {#if Object.keys(sight).length === 0 && Object.keys(cav).length === 0}
        <p class="text-xs text-bf-muted">暂无视线或反骑兵统计</p>
      {:else}
        <div class="grid grid-cols-2 gap-2">
          {#each [
            ['烟雾云生成', sight.clouds],
            ['烟雾阻断停火', sight.smoke],
            ['霰弹延迟拦截', sight.shotgun],
            ['骑兵集火峰值', cav.peak],
            ['骑兵集火拦截', cav.blocked],
            ['马身偏移 / 滞后', `${cav.lowered || 0} / ${cav.delayed || 0}`],
          ] as [k, v] (k)}
            <div class="bf-surface px-2.5 py-2">
              <div class="text-[11px] text-bf-muted">{k}</div>
              <div class="text-xs font-mono tabular-nums mt-0.5">{v || '-'}</div>
            </div>
          {/each}
        </div>
      {/if}
    </section>

    <section class="bf-card p-5 flex flex-col">
      <h3 class="text-sm font-semibold mb-3">精英兵与换边记录</h3>
      <pre class="flex-1 bf-surface p-3 text-[11px] font-mono text-bf-text/85 overflow-auto max-h-48 whitespace-pre-wrap">{eliteLogText}</pre>
    </section>
  </div>

  <!-- Raw Log Viewer -->
  <section class="bf-card p-5">
    <div class="flex items-center justify-between gap-3 flex-wrap mb-3">
      <div class="flex items-center gap-2">
        <FileText class="w-4.5 h-4.5 text-bf-brass" />
        <h2 class="text-sm font-semibold">原始日志查看（尾部 200 行）</h2>
      </div>
      <div class="flex items-center gap-2 flex-wrap">
        <div class="inline-flex p-0.5 rounded-lg bg-[#0d1117] border border-white/8">
          {#each LOG_FILES as lf (lf)}
            <button
              type="button"
              onclick={() => (selectedLog = lf)}
              class="px-2.5 py-1 rounded text-[11px] font-mono cursor-pointer transition-colors {selectedLog === lf
                ? 'bg-bf-brass/20 text-bf-brass-bright'
                : 'text-bf-muted hover:text-bf-text'}"
            >
              {lf}
            </button>
          {/each}
        </div>
        <button
          type="button"
          onclick={copyLog}
          class="inline-flex items-center gap-1 px-2.5 py-1.5 rounded-md text-xs bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
        >
          <Copy class="w-3.5 h-3.5" /> 复制
        </button>
        <button
          type="button"
          onclick={loadLogs}
          disabled={loadingLogs}
          class="inline-flex items-center gap-1 px-2.5 py-1.5 rounded-md text-xs bg-bf-elevated hover:bg-bf-hover text-bf-text border border-bf-line cursor-pointer"
        >
          <RefreshCw class="w-3.5 h-3.5 {loadingLogs ? 'animate-spin' : ''}" /> 刷新
        </button>
      </div>
    </div>

    <pre class="bg-[#090c10] border border-white/8 rounded-lg p-4 text-xs font-mono text-bf-text/85 overflow-auto max-h-[420px] leading-relaxed whitespace-pre">{activeLogText}</pre>
  </section>
</div>
