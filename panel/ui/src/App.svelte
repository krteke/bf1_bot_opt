<script lang="ts">
  import { onMount } from 'svelte';
  import Sidebar from './components/Sidebar.svelte';
  import Topbar from './components/Topbar.svelte';
  import SaveBar from './components/SaveBar.svelte';
  import CommandPalette from './components/CommandPalette.svelte';
  import ConfirmDialog from './components/ConfirmDialog.svelte';
  import OverviewPage from './pages/OverviewPage.svelte';
  import RulesPage from './pages/RulesPage.svelte';
  import BansPage from './pages/BansPage.svelte';
  import CharacterPage from './pages/CharacterPage.svelte';
  import TuningPage from './pages/TuningPage.svelte';
  import TelemetryPage from './pages/TelemetryPage.svelte';
  import BackupsPage from './pages/BackupsPage.svelte';
  import { store } from './lib/store.svelte';

  onMount(() => {
    // Normalize initial URL hash to match restored page without adding history noise
    if (!window.location.hash && store.activePage !== 'overview') {
      window.history.replaceState(null, '', `#${store.activePage}`);
    }
    void store.init();

    const onRouteChange = () => store.syncPageFromHash();
    const onKeydown = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        store.commandPaletteOpen = !store.commandPaletteOpen;
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's') {
        e.preventDefault();
        if (store.hasAnyChanges) void store.saveAll();
      }
    };
    window.addEventListener('hashchange', onRouteChange);
    window.addEventListener('popstate', onRouteChange);
    window.addEventListener('keydown', onKeydown);
    return () => {
      window.removeEventListener('hashchange', onRouteChange);
      window.removeEventListener('popstate', onRouteChange);
      window.removeEventListener('keydown', onKeydown);
    };
  });
</script>

<div class="h-screen w-screen overflow-hidden flex bg-bf-base text-bf-text">
  <Sidebar />

  <div class="flex-1 min-w-0 flex flex-col h-full">
    <Topbar />

    <main class="flex-1 min-h-0 overflow-y-auto px-6 py-5">
      <div class="max-w-[1440px] mx-auto">
        {#if store.loading}
          <div class="flex items-center justify-center h-64 text-sm text-bf-muted">
            正在连接本地 BF1BOT 管理服务…
          </div>
        {:else if store.bootError}
          <div class="bf-card p-6 border-bf-danger/40 max-w-lg mx-auto mt-10">
            <h2 class="text-base font-semibold text-bf-danger">初始化失败</h2>
            <p class="text-xs text-bf-muted mt-2 font-mono">{store.bootError}</p>
            <button
              type="button"
              onclick={() => store.init()}
              class="mt-4 px-3.5 py-1.5 rounded-md bg-bf-brass text-[#0b0e12] text-xs font-semibold cursor-pointer"
            >
              重试连接
            </button>
          </div>
        {:else if store.activePage === 'overview'}
          <OverviewPage />
        {:else if store.activePage === 'rules'}
          <RulesPage />
        {:else if store.activePage === 'bans'}
          <BansPage />
        {:else if store.activePage === 'character'}
          <CharacterPage />
        {:else if store.activePage === 'tuning'}
          <TuningPage />
        {:else if store.activePage === 'telemetry'}
          <TelemetryPage />
        {:else if store.activePage === 'backups'}
          <BackupsPage />
        {/if}
      </div>
    </main>

    <SaveBar />
  </div>
</div>

<CommandPalette />
<ConfirmDialog />

<!-- Toast stack -->
<div class="fixed bottom-16 right-5 z-50 flex flex-col gap-2 pointer-events-none max-w-md">
  {#each store.toasts as t (t.id)}
    <div
      class="pointer-events-auto px-3.5 py-2.5 rounded-lg text-xs font-medium shadow-xl border backdrop-blur-md {t.kind === 'err'
        ? 'bg-[#2a1215]/95 border-bf-danger/50 text-[#ffb4b0]'
        : t.kind === 'info'
          ? 'bg-[#152030]/95 border-bf-info/45 text-[#cfe4ff]'
          : 'bg-[#122419]/95 border-bf-ok/45 text-[#bbf7d0]'}"
    >
      {t.message}
    </div>
  {/each}
</div>
