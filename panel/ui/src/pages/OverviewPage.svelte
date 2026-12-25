<script lang="ts">
  import {
    CheckCircle2,
    ChevronDown,
    ChevronRight,
    Copy,
    ExternalLink,
    Radio,
    ShieldCheck,
    Sparkles,
    Terminal,
    Users,
    Zap,
  } from '@lucide/svelte';
  import FieldControl from '../components/FieldControl.svelte';
  import ToggleSwitch from '../components/ToggleSwitch.svelte';
  import { api } from '../lib/api';
  import { store } from '../lib/store.svelte';
  import type { BuiltinPreset } from '../lib/types';

  let launchOpen = $state(true);

  const health = $derived(store.diskState?.health);
  const modeMap = $derived(
    Object.fromEntries((store.schema?.modes ?? []).map((m) => [m.id, `${m.label} (${m.id})`])),
  );

  const healthItems = $derived.by(() => {
    const h = health;
    if (!h?.exists) return [];
    return [
      {
        label: 'dinput8.dll',
        val: h.dinput8?.linux_compat ? 'Linux 合并版 ✓' : h.dinput8?.kind || '缺失',
        ok: Boolean(h.dinput8?.linux_compat),
      },
      {
        label: '原版 MSK DLL',
        val: h.msk_dll?.name ? `${h.msk_dll.name} (${h.msk_dll.version})` : '缺失',
        ok: Boolean(h.msk_dll?.name && !h.msk_dll.version.includes('未知')),
      },
      {
        label: '宿主程序',
        val: h.host?.exists ? h.host.version : '缺失 bf1_no_drm.exe',
        ok: Boolean(h.host?.exists && !h.host.version.includes('未知')),
      },
      {
        label: 'cabinet.dll',
        val: h.cabinet_dll ? 'Win64 原版 ✓' : '缺失',
        ok: Boolean(h.cabinet_dll),
      },
      {
        label: '2042LSX / 导航包',
        val: `${h.lsx_dll ? 'LSX ✓' : '缺 LSX'} · ${h.nav_pack ? 'Nav ✓' : '缺 Nav'}`,
        ok: Boolean(h.lsx_dll && h.nav_pack),
      },
      {
        label: '独立服端口',
        val: String(h.server_port || 25200),
        ok: true,
      },
    ];
  });

  const launchRows = $derived.by(() => {
    const gd = store.diskState?.game_dir;
    const cfg = store.configDraft;
    if (!gd || !cfg) return [];

    const extra: string[] = [];
    if (cfg.offline.RespawnEnabled) {
      const sec = Number(cfg.offline.RespawnSeconds || 15);
      const scale = Number((sec / 15).toFixed(4));
      const mandown = Number(Math.min(1, sec / 29).toFixed(4));
      extra.push(`-Server.SoldierRespawnTimeScale ${scale} -SyncedGame.ManDownTimeModifier ${mandown}`);
    }
    const procs = Number(cfg.offline.EngineProcessors || 0);
    if ([4, 8, 12, 16, 20, 24].includes(procs)) {
      extra.push(`-Thread.ProcessorCount ${procs} -Thread.MaxProcessorCount ${procs} -Thread.MinFreeProcessorCount 0`);
    }
    const dp = store.launchDataPath.trim().replace(/^"|"$/g, '');
    if (dp) extra.push(`-dataPath "${dp}"`);

    const extraStr = extra.length ? ' ' + extra.join(' ') : '';
    const detectedProton = store.diskState?.launch?.proton_detected || '';
    const proton = store.launchProtonPath.trim() || detectedProton;
    const protonPrefix = proton ? `PROTONPATH="${proton}" ` : '';
    const ov = 'WINEDLLOVERRIDES="dinput8=n,b;cabinet=n,b"';
    const exe = `${gd}/bf1_no_drm.exe`;
    const joinIp =
      store.launchServerIp.trim() || `127.0.0.1:${store.diskState?.health?.server_port || 25200}`;

    return [
      { label: 'Steam 启动项', cmd: `${ov} %command%${extraStr}` },
      { label: 'umu 单人', cmd: `${protonPrefix}${ov} umu-run "${exe}"${extraStr}` },
      { label: 'umu 独立服', cmd: `${protonPrefix}${ov} umu-run "${exe}" -server${extraStr}` },
      { label: 'umu 加入服', cmd: `${protonPrefix}${ov} umu-run "${exe}" -Client.ServerIp ${joinIp}${extraStr}` },
    ];
  });

  async function sendLiveAction(slot: number, ticket: number, action: number) {
    try {
      await api.liveAction(slot, ticket, action);
      store.notify('实时指令已发送', 'ok');
      setTimeout(() => void store.pollLive(), 350);
    } catch (err) {
      store.notify(err instanceof Error ? err.message : String(err), 'err');
    }
  }

  function applyQuickRule(rule: 'no_aa' | 'no_tripwire' | 'no_mortar' | 'no_air' | 'infantry') {
    if (!store.configDraft) return;
    if (rule === 'no_aa') {
      store.configDraft.offline.stationary_aa = 0;
    } else if (rule === 'no_tripwire') {
      store.setBanList('gadgets', [...store.getBanList('gadgets'), 'TripWire']);
    } else if (rule === 'no_mortar') {
      store.configDraft.switches.Mortars = false;
      store.setBanList('gadgets', [...store.getBanList('gadgets'), 'Mortar']);
    } else if (rule === 'no_air') {
      store.configDraft.switches.Aircraft = false;
      store.configDraft.switches.AircraftCombat = false;
    } else if (rule === 'infantry') {
      for (const k of [
        'Vehicles', 'VehicleDeploy', 'VehicleDrive', 'Aircraft',
        'AircraftCombat', 'Cavalry', 'Behemoths', 'WaterTransport', 'Mortars',
      ]) {
        store.configDraft.switches[k] = false;
      }
    }
    store.notify('已应用快捷规则到草稿，点击底部保存生效', 'info');
  }

  function applyPreset(preset: BuiltinPreset) {
    if (!store.configDraft) return;
    if (preset.patch.match) Object.assign(store.configDraft.match, preset.patch.match);
    if (preset.patch.switches) Object.assign(store.configDraft.switches, preset.patch.switches);
    if (preset.patch.operations) Object.assign(store.configDraft.operations, preset.patch.operations);
    if (preset.patch.offline) Object.assign(store.configDraft.offline, preset.patch.offline);
    store.notify(`已应用场景预设「${preset.name}」，请点底部保存生效`, 'info');
  }

  async function copyCmd(cmd: string) {
    try {
      await navigator.clipboard.writeText(cmd);
      store.notify('启动命令已复制到剪贴板', 'ok');
    } catch {
      store.notify('剪贴板不可用，请手动复制', 'err');
    }
  }
</script>

<div class="space-y-5">
  <!-- Top row: Health + SHM Dedicated Server Control -->
  <div class="grid grid-cols-1 xl:grid-cols-2 gap-5">
    <!-- Directory & Patch Health -->
    <section class="bf-card p-5">
      <div class="flex items-center justify-between gap-3 mb-4">
        <div class="flex items-center gap-2">
          <ShieldCheck class="w-4.5 h-4.5 text-bf-brass" />
          <h2 class="text-sm font-semibold tracking-wide">目录与补丁健康检查</h2>
        </div>
        {#if !health?.exists}
          <span class="px-2 py-0.5 rounded-full text-[11px] bg-bf-warn/15 text-bf-warn border border-bf-warn/35">
            未选择目录
          </span>
        {:else if health.ready}
          <span class="inline-flex items-center gap-1 px-2 py-0.5 rounded-full text-[11px] bg-bf-ok/15 text-bf-ok border border-bf-ok/35">
            <CheckCircle2 class="w-3 h-3" /> 就绪 (Linux 合并补丁)
          </span>
        {:else}
          <span class="px-2 py-0.5 rounded-full text-[11px] bg-bf-warn/15 text-bf-warn border border-bf-warn/35">
            需检查 ({health.issues.length})
          </span>
        {/if}
      </div>

      {#if healthItems.length > 0}
        <div class="grid grid-cols-2 sm:grid-cols-3 gap-2.5">
          {#each healthItems as item (item.label)}
            <div class="bf-surface px-3 py-2">
              <div class="text-[11px] text-bf-muted">{item.label}</div>
              <div class="text-xs font-mono mt-0.5 truncate {item.ok ? 'text-bf-text' : 'text-bf-warn'}">
                {item.val}
              </div>
            </div>
          {/each}
        </div>
      {/if}

      {#if health?.issues?.length}
        <ul class="mt-3 space-y-1.5">
          {#each health.issues as issue (issue)}
            <li class="text-xs text-bf-warn bg-bf-warn/8 border border-bf-warn/25 rounded-md px-3 py-1.5">
              {issue}
            </li>
          {/each}
        </ul>
      {/if}
    </section>

    <!-- SHM Dedicated Server Live Control -->
    <section class="bf-card p-5 flex flex-col">
      <div class="flex items-center justify-between gap-2 mb-3">
        <div class="flex items-center gap-2">
          <Radio class="w-4.5 h-4.5 {store.livePanel.online ? 'text-bf-ok' : 'text-bf-muted'}" />
          <h2 class="text-sm font-semibold tracking-wide">独立服实时控制 (SHM 直连)</h2>
        </div>
        <div class="flex items-center gap-2">
          <a
            href="http://127.0.0.1:10721/"
            target="_blank"
            rel="noopener"
            class="inline-flex items-center gap-1 px-2.5 py-1 rounded-md text-[11px] bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 transition-colors"
          >
            <span>MSK 原生面板 :10721</span>
            <ExternalLink class="w-3 h-3" />
          </a>
          <span
            class="px-2 py-0.5 rounded-full text-[11px] font-mono tabular-nums border {store.livePanel.online
              ? 'bg-bf-ok/15 text-bf-ok border-bf-ok/35'
              : 'bg-white/5 text-bf-muted border-white/10'}"
          >
            {store.livePanel.online ? `在线 · PID ${store.livePanel.server_pid}` : '离线'}
          </span>
        </div>
      </div>

      {#if !store.livePanel.online}
        <div class="flex-1 flex items-center justify-center text-center py-6 px-4 rounded-lg bg-[#0d1117] border border-dashed border-white/8">
          <p class="text-xs text-bf-muted max-w-md leading-relaxed">
            启动独立服 (<code class="font-mono text-bf-text">-server</code>) 后，面板通过 <code class="font-mono text-bf-text">bf1bot_panel.shm</code> 实时同步在线玩家，并提供换边 (F10)、固定武器让位 (长按 E)、换座 (F1–F8)、登乘巨兽 (F9) 与召唤己方/敌方巨兽 (Alt+B / Alt+Shift+B)。
          </p>
        </div>
      {:else}
        <div class="text-xs text-bf-muted mb-3 flex items-center gap-3 flex-wrap font-mono tabular-nums">
          <span>在线人类玩家 <strong class="text-bf-text">{store.livePanel.players?.length ?? 0}</strong> 人</span>
          <span>·</span>
          <span>玩家精英兵: <strong class="text-bf-text">{store.livePanel.player_elites ? '已开启' : '未开启'}</strong></span>
          <span>·</span>
          <span>心跳延迟 <strong class="text-bf-ok">{store.livePanel.age_ms ?? 0}ms</strong></span>
        </div>

        {#if !(store.livePanel.players?.length)}
          <div class="py-5 text-center text-xs text-bf-muted bg-[#0d1117] rounded-lg border border-white/6">
            当前无人类玩家连接（可点击右上角打开 MSK 原生面板 :10721）
          </div>
        {:else}
          {const fl = $derived(store.livePanel.flags || {})}
          <div class="space-y-2.5 max-h-56 overflow-y-auto pr-1">
            {#each store.livePanel.players as pl (`${pl.slot}-${pl.ticket}`)}
              <div class="bf-surface p-3 space-y-2">
                <div class="flex items-center justify-between gap-2 text-xs">
                  <strong class="font-mono text-bf-brass-bright">槽位 #{pl.slot}</strong>
                  <span class="text-bf-muted">
                    {[
                      `队伍 ${pl.team}`,
                      pl.deployed ? '已部署' : '部署界面',
                      pl.mounted ? (pl.behemoth ? '巨兽中' : '载具中') : '步兵',
                      pl.controls ? '已绑定本机快捷键' : '',
                    ].filter(Boolean).join(' · ')}
                  </span>
                </div>
                <div class="flex flex-wrap gap-1.5">
                  {#if fl.teams}
                    <button
                      type="button"
                      onclick={() => sendLiveAction(pl.slot, pl.ticket, 1)}
                      class="px-2.5 py-1 rounded text-[11px] font-medium bg-bf-brass/18 hover:bg-bf-brass/28 text-bf-brass-bright border border-bf-brass/35 cursor-pointer"
                    >
                      换边 (F10)
                    </button>
                  {/if}
                  {#if fl.fixed_yield && pl.deployed && !pl.mounted}
                    <button
                      type="button"
                      onclick={() => sendLiveAction(pl.slot, pl.ticket, 2)}
                      class="px-2.5 py-1 rounded text-[11px] bg-white/6 hover:bg-white/12 text-bf-text border border-white/10 cursor-pointer"
                    >
                      固定武器让位
                    </button>
                  {/if}
                  {#if fl.behemoth_summon}
                    <button
                      type="button"
                      onclick={() => sendLiveAction(pl.slot, pl.ticket, 14)}
                      class="px-2.5 py-1 rounded text-[11px] font-medium bg-bf-brass/18 hover:bg-bf-brass/28 text-bf-brass-bright border border-bf-brass/35 cursor-pointer"
                    >
                      召唤己方巨兽 (Alt+B)
                    </button>
                    <button
                      type="button"
                      onclick={() => sendLiveAction(pl.slot, pl.ticket, 15)}
                      class="px-2.5 py-1 rounded text-[11px] font-medium bg-bf-danger/15 hover:bg-bf-danger/25 text-bf-danger border border-bf-danger/35 cursor-pointer"
                    >
                      召唤敌方巨兽 (Alt+Shift+B)
                    </button>
                  {/if}
                  {#if fl.behemoth && pl.deployed && !pl.mounted}
                    <button
                      type="button"
                      onclick={() => sendLiveAction(pl.slot, pl.ticket, 11)}
                      class="px-2.5 py-1 rounded text-[11px] bg-white/6 hover:bg-white/12 text-bf-text border border-white/10 cursor-pointer"
                    >
                      登乘巨兽
                    </button>
                  {/if}
                  {#if fl.behemoth && pl.behemoth}
                    <button
                      type="button"
                      onclick={() => sendLiveAction(pl.slot, pl.ticket, 12)}
                      class="px-2.5 py-1 rounded text-[11px] bg-bf-danger/15 hover:bg-bf-danger/25 text-bf-danger border border-bf-danger/35 cursor-pointer"
                    >
                      离开巨兽
                    </button>
                  {/if}
                  {#if !pl.controls}
                    <button
                      type="button"
                      onclick={() => sendLiveAction(pl.slot, pl.ticket, 13)}
                      class="px-2.5 py-1 rounded text-[11px] bg-white/4 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
                    >
                      绑定快捷键
                    </button>
                  {/if}
                  {#if fl.seats && pl.mounted}
                    {#each [1, 2, 3, 4, 5, 6, 7, 8] as seat (seat)}
                      <button
                        type="button"
                        onclick={() => sendLiveAction(pl.slot, pl.ticket, seat + 2)}
                        class="px-2 py-1 rounded text-[11px] font-mono bg-white/5 hover:bg-white/12 text-bf-text border border-white/10 cursor-pointer"
                      >
                        座{seat}
                      </button>
                    {/each}
                  {/if}
                </div>
              </div>
            {/each}
          </div>
        {/if}
      {/if}
    </section>
  </div>

  <!-- Core Match Settings -->
  {#if store.schema && store.configDraft && store.diskState}
    <section class="bf-card p-5">
      <div class="flex items-center justify-between gap-3 flex-wrap mb-4">
        <div class="flex items-center gap-2">
          <Users class="w-4.5 h-4.5 text-bf-brass" />
          <h2 class="text-sm font-semibold tracking-wide">对局基础参数</h2>
        </div>
        <div class="flex items-center gap-2.5 text-xs text-bf-muted">
          <span>保存时同步改写 MapList.txt 模式</span>
          <ToggleSwitch
            checked={store.syncMapList}
            label="保存时同步改写 MapList.txt 模式"
            onchange={(v) => (store.syncMapList = v)}
          />
        </div>
      </div>

      <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
        {#each store.schema.match_fields as f (f.key)}
          <FieldControl
            jumpId={`match.${f.key}`}
            label={f.label}
            type={f.type}
            sync={f.sync}
            value={store.configDraft.match[f.key]}
            original={store.diskState.config.match[f.key]}
            min={f.min}
            max={f.max}
            step={f.step}
            choices={(f.choices ?? []).map((c) => ({ value: c, label: modeMap[c] ?? c }))}
            onchange={(v) => {
              if (store.configDraft) store.configDraft.match[f.key] = v;
            }}
          />
        {/each}
      </div>

      <!-- Quick Bot Counts & Tactical Shortcuts -->
      <div class="mt-4 pt-3.5 border-t border-white/7 flex items-center justify-between gap-4 flex-wrap">
        <div class="flex items-center gap-1.5 flex-wrap">
          <span class="text-xs text-bf-muted mr-1">人数快捷：</span>
          {#each [16, 32, 63, 95, 127] as cnt (cnt)}
            <button
              type="button"
              onclick={() => store.configDraft && (store.configDraft.match.Count = cnt)}
              class="px-2.5 py-1 rounded-md text-xs font-mono tabular-nums border transition-colors cursor-pointer {store.configDraft.match.Count === cnt
                ? 'bg-bf-brass/20 text-bf-brass-bright border-bf-brass/45'
                : 'bg-white/4 text-bf-muted hover:text-bf-text hover:bg-white/8 border-white/8'}"
            >
              {cnt === 63 ? '63 (64满)' : `${cnt} 人`}
            </button>
          {/each}
        </div>

        <div class="flex items-center gap-1.5 flex-wrap">
          <span class="text-xs text-bf-muted mr-1 flex items-center gap-1">
            <Zap class="w-3.5 h-3.5 text-bf-brass" /> 快捷规则：
          </span>
          {#each [
            { id: 'no_aa', label: '禁防空炮' },
            { id: 'no_tripwire', label: '禁绊雷' },
            { id: 'no_mortar', label: '禁迫击炮' },
            { id: 'no_air', label: '禁飞机' },
            { id: 'infantry', label: '纯步兵' },
          ] as qr (qr.id)}
            <button
              type="button"
              onclick={() => applyQuickRule(qr.id as 'no_aa' | 'no_tripwire' | 'no_mortar' | 'no_air' | 'infantry')}
              class="px-2.5 py-1 rounded-md text-xs bg-white/4 hover:bg-white/10 text-bf-text border border-white/8 transition-colors cursor-pointer"
            >
              {qr.label}
            </button>
          {/each}
        </div>
      </div>
    </section>

    <!-- Built-in Scenario Presets -->
    <section class="bf-card p-5">
      <div class="flex items-center justify-between gap-3 mb-4">
        <div class="flex items-center gap-2">
          <Sparkles class="w-4.5 h-4.5 text-bf-brass" />
          <h2 class="text-sm font-semibold tracking-wide">一键场景预设</h2>
        </div>
        <span class="text-xs text-bf-muted">应用到草稿后，点击底部「保存并热同步」统一写入</span>
      </div>

      <div class="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3 gap-3">
        {#each store.schema.presets as preset (preset.id)}
          <div class="bf-surface p-3.5 flex flex-col justify-between gap-3 hover:border-bf-brass/40 transition-colors">
            <div>
              <div class="text-[13px] font-semibold text-bf-text">{preset.name}</div>
              <p class="text-xs text-bf-muted mt-1 leading-relaxed">{preset.description}</p>
            </div>
            <div class="flex justify-end">
              <button
                type="button"
                onclick={() => applyPreset(preset)}
                class="px-3 py-1 rounded-md text-xs font-medium bg-white/6 hover:bg-bf-brass/20 text-bf-text hover:text-bf-brass-bright border border-white/10 hover:border-bf-brass/40 transition-colors cursor-pointer"
              >
                应用到草稿
              </button>
            </div>
          </div>
        {/each}
      </div>
    </section>
  {/if}

  <!-- Collapsible Linux / Proton Launch Commands -->
  <section class="bf-card overflow-hidden">
    <button
      type="button"
      onclick={() => (launchOpen = !launchOpen)}
      class="w-full px-5 py-3.5 flex items-center justify-between gap-3 hover:bg-white/3 transition-colors cursor-pointer"
    >
      <div class="flex items-center gap-2">
        {#if launchOpen}
          <ChevronDown class="w-4 h-4 text-bf-brass" />
        {:else}
          <ChevronRight class="w-4 h-4 text-bf-muted" />
        {/if}
        <Terminal class="w-4 h-4 text-bf-brass" />
        <h2 class="text-sm font-semibold tracking-wide">Linux / Proton 启动命令生成器</h2>
      </div>
      {#if store.diskState?.local_ips?.length}
        <span class="text-xs font-mono text-bf-muted truncate">
          局域网: {store.diskState.local_ips.map((ip) => `${ip}:${store.diskState?.health?.server_port || 25200}`).join(' / ')}
        </span>
      {/if}
    </button>

    {#if launchOpen}
      <div class="px-5 pb-5 pt-1 border-t border-white/6 space-y-4">
        <div class="grid grid-cols-1 md:grid-cols-3 gap-3 mt-3">
          <label class="block">
            <span class="text-xs text-bf-muted block mb-1">PROTONPATH（留空自动检测）</span>
            <input
              type="text"
              class="bf-input w-full px-2.5 py-1.5 text-xs font-mono"
              value={store.launchProtonPath}
              oninput={(e) => store.setLaunchProtonPath((e.currentTarget as HTMLInputElement).value)}
              placeholder={store.diskState?.launch?.proton_detected
                ? `自动使用: ${store.diskState.launch.proton_detected}`
                : '留空交给 umu-run 默认 Proton'}
            />
          </label>
          <label class="block">
            <span class="text-xs text-bf-muted block mb-1">可选 -dataPath (ModData/...)</span>
            <input
              type="text"
              class="bf-input w-full px-2.5 py-1.5 text-xs font-mono"
              value={store.launchDataPath}
              oninput={(e) => store.setLaunchDataPath((e.currentTarget as HTMLInputElement).value)}
              placeholder="留空使用原版资源"
            />
          </label>
          <label class="block">
            <span class="text-xs text-bf-muted block mb-1">联机服务器 IP:Port</span>
            <input
              type="text"
              class="bf-input w-full px-2.5 py-1.5 text-xs font-mono"
              value={store.launchServerIp}
              oninput={(e) => store.setLaunchServerIp((e.currentTarget as HTMLInputElement).value)}
              placeholder={`127.0.0.1:${store.diskState?.health?.server_port || 25200}`}
            />
          </label>
        </div>

        {#if launchRows.length === 0}
          <div class="text-xs text-bf-muted">选择游戏目录后自动生成启动命令</div>
        {:else}
          <div class="space-y-2">
            {#each launchRows as row (row.label)}
              <div class="bf-surface px-3 py-2 flex items-center gap-3">
                <span class="text-[11px] font-semibold text-bf-brass-bright w-24 shrink-0">{row.label}</span>
                <code class="flex-1 text-xs font-mono text-bf-text/90 overflow-x-auto whitespace-nowrap select-all">
                  {row.cmd}
                </code>
                <button
                  type="button"
                  onclick={() => copyCmd(row.cmd)}
                  class="inline-flex items-center gap-1 px-2.5 py-1 rounded text-xs bg-white/5 hover:bg-white/12 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer shrink-0"
                >
                  <Copy class="w-3.5 h-3.5" />
                  <span>复制</span>
                </button>
              </div>
            {/each}
          </div>
        {/if}
      </div>
    {/if}
  </section>
</div>
