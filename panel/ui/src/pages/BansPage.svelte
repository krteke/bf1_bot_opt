<script lang="ts">
  import { Ban, Check, Plus, Search, Trash2, X } from '@lucide/svelte';
  import SyncBadge from '../components/SyncBadge.svelte';
  import { readEnumPref, store, writeLocalStorage } from '../lib/store.svelte';

  const BAN_TABS = ['weapons', 'gadgets'] as const;
  const BAN_MODES = ['family', 'exact'] as const;
  let tab = $state<'weapons' | 'gadgets'>(readEnumPref('bf1_bans_tab', BAN_TABS, 'weapons'));
  let mode = $state<'family' | 'exact'>(readEnumPref('bf1_bans_mode', BAN_MODES, 'family'));
  let search = $state('');
  let selectedGroup = $state<string>('__all__');

  $effect(() => {
    writeLocalStorage('bf1_bans_tab', tab);
    writeLocalStorage('bf1_bans_mode', mode);
  });

  const weaponBans = $derived(store.getBanList('weapons'));
  const gadgetBans = $derived(store.getBanList('gadgets'));
  const activeList = $derived(tab === 'weapons' ? weaponBans : gadgetBans);
  const activeSet = $derived(new Set(activeList.map((s) => s.toLowerCase())));

  interface DisplayGroup {
    group: string;
    items: { id: string; name: string; faction?: string }[];
  }

  const allGroups = $derived.by((): DisplayGroup[] => {
    if (!store.catalog) return [];
    if (mode === 'family') {
      const src = tab === 'weapons' ? store.catalog.weapon_families : store.catalog.gadget_folders;
      return src.map((g) => ({
        group: g.group,
        items: g.items.map((it) => ({ id: it.id, name: it.name })),
      }));
    }
    const items = tab === 'weapons' ? store.catalog.weapons : store.catalog.gadgets;
    const map = new Map<string, { id: string; name: string; faction?: string }[]>();
    for (const it of items) {
      if (!map.has(it.group)) map.set(it.group, []);
      map.get(it.group)!.push({ id: it.id, name: it.name, faction: it.faction });
    }
    return Array.from(map.entries()).map(([group, list]) => ({ group, items: list }));
  });

  $effect(() => {
    // Reset group selection if switching tab/mode makes it invalid
    if (selectedGroup !== '__all__' && !allGroups.some((g) => g.group === selectedGroup)) {
      selectedGroup = '__all__';
    }
  });

  const filteredGroups = $derived.by((): DisplayGroup[] => {
    const q = search.trim().toLowerCase();
    return allGroups
      .filter((g) => selectedGroup === '__all__' || g.group === selectedGroup)
      .map((g) => ({
        group: g.group,
        items: g.items.filter(
          (it) =>
            !q ||
            it.name.toLowerCase().includes(q) ||
            it.id.toLowerCase().includes(q) ||
            g.group.toLowerCase().includes(q),
        ),
      }))
      .filter((g) => g.items.length > 0);
  });

  function toggleBan(id: string) {
    const low = id.toLowerCase();
    if (activeSet.has(low)) {
      store.setBanList(
        tab,
        activeList.filter((x) => x.toLowerCase() !== low),
      );
    } else {
      store.setBanList(tab, [...activeList, id]);
    }
  }

  function clearCurrentBans() {
    if (!activeList.length) return;
    store.askConfirm({
      title: `清空全部${tab === 'weapons' ? '武器' : '装备/手雷'}禁用`,
      message: `将移除当前列表中的 ${activeList.length} 条禁用规则（仍需点击底部「保存并热同步」写入磁盘）。`,
      confirmLabel: '确认清空',
      danger: true,
      onConfirm: () => {
        store.setBanList(tab, []);
      },
    });
  }

  function handleRawInput(val: string) {
    const items = val
      .replace(/，/g, ',')
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean);
    store.setBanList(tab, items);
  }
</script>

<div class="space-y-5">
  <!-- Header & Mode Switch -->
  <section class="bf-card p-5 space-y-4">
    <div class="flex items-center justify-between gap-3 flex-wrap">
      <div class="flex items-center gap-2.5">
        <Ban class="w-4.5 h-4.5 text-bf-danger" />
        <div>
          <div class="flex items-center gap-2">
            <h2 class="text-sm font-semibold tracking-wide">武器与装备禁用工作区</h2>
            <SyncBadge sync="respawn" />
          </div>
          <p class="text-xs text-bf-muted mt-0.5">控制人机禁止携带的武器、手雷与兵种装备；支持按整枪系或精确变体过滤。</p>
        </div>
      </div>

      <!-- Tab Switcher: Weapons vs Gadgets -->
      <div class="flex items-center gap-2">
        <div class="inline-flex p-1 rounded-lg bg-[#0d1117] border border-white/8">
          <button
            type="button"
            onclick={() => (tab = 'weapons')}
            class="px-3 py-1.5 rounded-md text-xs font-medium transition-colors cursor-pointer {tab === 'weapons'
              ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40'
              : 'text-bf-muted hover:text-bf-text border border-transparent'}"
          >
            武器禁用 <span class="font-mono ml-1">({weaponBans.length})</span>
          </button>
          <button
            type="button"
            onclick={() => (tab = 'gadgets')}
            class="px-3 py-1.5 rounded-md text-xs font-medium transition-colors cursor-pointer {tab === 'gadgets'
              ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40'
              : 'text-bf-muted hover:text-bf-text border border-transparent'}"
          >
            装备 / 手雷 <span class="font-mono ml-1">({gadgetBans.length})</span>
          </button>
        </div>

        <button
          type="button"
          onclick={clearCurrentBans}
          disabled={!activeList.length}
          class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-md text-xs font-medium bg-bf-danger/12 hover:bg-bf-danger/22 text-bf-danger border border-bf-danger/30 cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
        >
          <Trash2 class="w-3.5 h-3.5" />
          <span>清空禁用</span>
        </button>
      </div>
    </div>

    <!-- Active Ban Chips -->
    <div class="bf-surface p-3 min-h-12 flex items-center flex-wrap gap-1.5">
      {#if activeList.length === 0}
        <span class="text-xs text-bf-muted">
          当前未禁用任何{tab === 'weapons' ? '武器' : '装备或手雷'} — 点击下方条目即可加入黑名单
        </span>
      {:else}
        {#each activeList as id (id)}
          {const lbl = $derived(store.lookupTarget(id).label)}
          <button
            type="button"
            onclick={() => toggleBan(id)}
            class="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full text-xs bg-bf-danger/15 hover:bg-bf-danger/25 text-[#ffb4b0] border border-bf-danger/35 cursor-pointer transition-colors"
            title="点击移出禁用列表"
          >
            <span>{lbl !== id ? `${lbl} (${id})` : id}</span>
            <X class="w-3 h-3 opacity-80" />
          </button>
        {/each}
      {/if}
    </div>
  </section>

  <!-- Main Workspace: Left Group Filter + Right Catalog Grid -->
  <div class="grid grid-cols-1 lg:grid-cols-12 gap-5">
    <!-- Group Filter Rail -->
    <aside class="lg:col-span-3 bf-card p-3.5 space-y-3 h-fit">
      <div class="grid grid-cols-2 gap-1 p-1 rounded-md bg-[#0d1117] border border-white/6">
        <button
          type="button"
          onclick={() => (mode = 'family')}
          class="py-1.5 rounded text-xs font-medium cursor-pointer transition-colors {mode === 'family'
            ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40'
            : 'text-bf-muted hover:text-bf-text border border-transparent'}"
        >
          按家族 / 整类
        </button>
        <button
          type="button"
          onclick={() => (mode = 'exact')}
          class="py-1.5 rounded text-xs font-medium cursor-pointer transition-colors {mode === 'exact'
            ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/40'
            : 'text-bf-muted hover:text-bf-text border border-transparent'}"
        >
          按精确变体
        </button>
      </div>

      <div class="relative">
        <Search class="w-3.5 h-3.5 text-bf-muted absolute left-2.5 top-1/2 -translate-y-1/2" />
        <input
          type="search"
          bind:value={search}
          placeholder="搜索中文名或 ID…"
          class="bf-input w-full pl-8 pr-2.5 py-1.5 text-xs"
        />
      </div>

      <div class="space-y-1 max-h-[420px] overflow-y-auto">
        <button
          type="button"
          onclick={() => (selectedGroup = '__all__')}
          class="w-full text-left px-2.5 py-1.5 rounded-md text-xs flex items-center justify-between cursor-pointer {selectedGroup === '__all__'
            ? 'bg-bf-brass/15 text-bf-brass-bright font-medium'
            : 'text-bf-muted hover:text-bf-text hover:bg-white/4'}"
        >
          <span>全部分组</span>
          <span class="font-mono text-[11px]">{allGroups.reduce((a, g) => a + g.items.length, 0)}</span>
        </button>
        {#each allGroups as g (g.group)}
          <button
            type="button"
            onclick={() => (selectedGroup = g.group)}
            class="w-full text-left px-2.5 py-1.5 rounded-md text-xs flex items-center justify-between cursor-pointer {selectedGroup === g.group
              ? 'bg-bf-brass/15 text-bf-brass-bright font-medium'
              : 'text-bf-muted hover:text-bf-text hover:bg-white/4'}"
          >
            <span class="truncate">{g.group}</span>
            <span class="font-mono text-[11px] shrink-0">{g.items.length}</span>
          </button>
        {/each}
      </div>
    </aside>

    <!-- Catalog Grid + Raw Sync Input -->
    <div class="lg:col-span-9 space-y-4">
      <section class="bf-card p-4 max-h-[540px] overflow-y-auto space-y-5">
        {#if filteredGroups.length === 0}
          <div class="py-12 text-center text-xs text-bf-muted">没有匹配的武器或装备</div>
        {:else}
          {#each filteredGroups as g (g.group)}
            <div>
              <div class="text-xs font-semibold text-bf-brass-bright mb-2.5 pb-1 border-b border-white/6 flex items-center justify-between">
                <span>{g.group}</span>
                <span class="font-mono text-[11px] text-bf-muted">{g.items.length} 项</span>
              </div>
              <div class="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-3 gap-2">
                {#each g.items as it (it.id)}
                  {const banned = $derived(activeSet.has(it.id.toLowerCase()))}
                  <button
                    type="button"
                    onclick={() => toggleBan(it.id)}
                    class="text-left px-3 py-2 rounded-lg border flex items-center justify-between gap-2 transition-all cursor-pointer {banned
                      ? 'bg-bf-danger/12 border-bf-danger/45 text-bf-text'
                      : 'bg-bf-elevated hover:bg-bf-hover border-bf-line/80 text-bf-text'}"
                  >
                    <div class="min-w-0">
                      <div class="text-xs font-medium truncate flex items-center gap-1.5">
                        <span class="truncate">{it.name}</span>
                        {#if it.faction === 'entente'}
                          <span class="text-[10px] px-1 rounded bg-bf-info/15 text-bf-info shrink-0">协约</span>
                        {:else if it.faction === 'central'}
                          <span class="text-[10px] px-1 rounded bg-bf-warn/15 text-bf-warn shrink-0">同盟</span>
                        {/if}
                      </div>
                      <div class="text-[11px] font-mono text-bf-muted truncate">{it.id}</div>
                    </div>
                    <div
                      class="w-6 h-6 rounded flex items-center justify-center shrink-0 {banned
                        ? 'bg-bf-danger text-white'
                        : 'bg-white/6 text-bf-muted'}"
                    >
                      {#if banned}
                        <Check class="w-3.5 h-3.5" />
                      {:else}
                        <Plus class="w-3.5 h-3.5" />
                      {/if}
                    </div>
                  </button>
                {/each}
              </div>
            </div>
          {/each}
        {/if}
      </section>

      <!-- Raw Comma-Separated ID Input -->
      <section class="bf-card p-4">
        <label class="block">
          <span class="text-xs font-medium text-bf-muted block mb-1.5">
            原始逗号分隔 ID 列表（双向同步，可手动粘贴或微调）
          </span>
          <input
            type="text"
            class="bf-input w-full px-3 py-2 text-xs font-mono"
            value={activeList.join(',')}
            onchange={(e) => handleRawInput((e.currentTarget as HTMLInputElement).value)}
            placeholder="例如：SMG0818,Hellriegel1915 或 Mortar,TripWire"
          />
        </label>
      </section>
    </div>
  </div>
</div>
