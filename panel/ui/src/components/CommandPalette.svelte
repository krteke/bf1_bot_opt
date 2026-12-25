<script lang="ts">
  import { Search, SlidersHorizontal, Settings2, Terminal, X } from '@lucide/svelte';
  import { store } from '../lib/store.svelte';
  import type { PageId } from '../lib/types';

  interface CommandEntry {
    id: string;
    kind: 'setting' | 'weapon' | 'action';
    title: string;
    subtitle: string;
    keywords: string;
    run: () => void;
  }

  let query = $state('');
  let selectedIdx = $state(0);
  let inputEl = $state<HTMLInputElement | null>(null);

  $effect(() => {
    if (store.commandPaletteOpen) {
      query = '';
      selectedIdx = 0;
      setTimeout(() => inputEl?.focus(), 10);
    }
  });

  const allEntries = $derived.by((): CommandEntry[] => {
    const list: CommandEntry[] = [
      {
        id: 'act-save',
        kind: 'action',
        title: '保存并热同步全部修改',
        subtitle: '同时写入 config.txt / bf1bot_names.txt / bf1bot_tuning.cfg',
        keywords: 'save sync 保存 同步',
        run: () => {
          store.commandPaletteOpen = false;
          void store.saveAll();
        },
      },
      {
        id: 'act-refresh',
        kind: 'action',
        title: '从磁盘重新加载配置',
        subtitle: '丢弃未保存更改并重新读取游戏目录',
        keywords: 'refresh reload 刷新 重载',
        run: () => {
          store.commandPaletteOpen = false;
          void store.refreshFromDisk();
        },
      },
      {
        id: 'char-god',
        kind: 'setting',
        title: '锁血 / 无敌开关（真人 / 人机）',
        subtitle: '角色与生存 · 拦截全部正数伤害（保留菜单重新部署）',
        keywords: 'god mode 锁血 无敌 不死 生存 survival',
        run: () => store.jumpTo('character', 'char.survival'),
      },
      {
        id: 'char-nofall',
        kind: 'setting',
        title: '免疫撞墙与摔落伤害',
        subtitle: '角色与生存 · 高速跑跳撞墙不暴毙（保留中弹与载具碾压）',
        keywords: 'no fall damage 撞墙 摔落 摔伤 免摔 跑酷 生存',
        run: () => store.jumpTo('character', 'char.survival'),
      },
      {
        id: 'char-dmg-taken',
        kind: 'setting',
        title: '全局承伤倍率 / 加减伤',
        subtitle: '角色与生存 · 0× 免疫、0.1× 十倍抗打、2× 脆皮',
        keywords: 'damage taken 承伤 减伤 增伤 抗伤 护甲 生存',
        run: () => store.jumpTo('character', 'char.damage_taken'),
      },
      {
        id: 'char-max-hp',
        kind: 'setting',
        title: '血量上限倍率（服务端 + HUD 同步）',
        subtitle: '角色与生存 · 按原版血量等比缩放，支持自然回血与医疗箱',
        keywords: 'max health hp 血量 生命值 上限 精英兵 生存',
        run: () => store.jumpTo('character', 'char.max_health'),
      },
      {
        id: 'char-mobility',
        kind: 'setting',
        title: '全局移动速度 / 冲刺 / 跳跃高度',
        subtitle: '角色与生存 · 双端无锁隔离，零拉回，保留刺刀与开镜修正',
        keywords: 'move speed sprint jump 移速 移动 速度 冲刺 奔跑 跳高 跳跃 物理',
        run: () => store.jumpTo('character', 'char.mobility'),
      },
    ];

    if (store.schema) {
      for (const f of store.schema.match_fields) {
        list.push({
          id: `match-${f.key}`,
          kind: 'setting',
          title: f.label,
          subtitle: `概览与开局 · [${f.section}] ${f.key}`,
          keywords: `${f.label} ${f.key} ${f.section}`,
          run: () => store.jumpTo('overview', `match.${f.key}`),
        });
      }
      for (const f of store.schema.offline_fields) {
        if (f.group === 'bans') continue;
        const page: PageId = 'rules';
        list.push({
          id: `off-${f.key}`,
          kind: 'setting',
          title: f.label,
          subtitle: `AI 与战场规则 · [OfflineAI] ${f.key}`,
          keywords: `${f.label} ${f.key} ${f.desc ?? ''}`,
          run: () => store.jumpTo(page, `offline.${f.key}`),
        });
      }
      for (const sw of store.schema.bot_switches) {
        list.push({
          id: `sw-${sw.key}`,
          kind: 'setting',
          title: sw.label,
          subtitle: `原版行为开关 · [Bots] ${sw.key}`,
          keywords: `${sw.label} ${sw.key} bots`,
          run: () => store.jumpTo('rules', `switches.${sw.key}`),
        });
      }
    }

    if (store.catalog) {
      for (const w of store.catalog.weapons) {
        list.push({
          id: `tune-w-${w.id}`,
          kind: 'weapon',
          title: `调参：${w.name}`,
          subtitle: `${w.group} · ${w.id}`,
          keywords: `${w.name} ${w.id} ${w.short} ${w.group} 武器 调参`,
          run: () => {
            store.commandPaletteOpen = false;
            store.addOrSelectTuningWeapon(w.id);
          },
        });
      }
      for (const g of store.catalog.gadgets) {
        list.push({
          id: `tune-g-${g.id}`,
          kind: 'weapon',
          title: `调参：${g.name}`,
          subtitle: `${g.group} · ${g.id}`,
          keywords: `${g.name} ${g.id} ${g.short} ${g.group} 装备 手雷`,
          run: () => {
            store.commandPaletteOpen = false;
            store.addOrSelectTuningWeapon(g.id);
          },
        });
      }
    }

    return list;
  });

  const filtered = $derived.by(() => {
    const q = query.trim().toLowerCase();
    if (!q) return allEntries.slice(0, 14);
    const terms = q.split(/\s+/).filter(Boolean);
    return allEntries
      .filter((e) => {
        const hay = `${e.title} ${e.subtitle} ${e.keywords}`.toLowerCase();
        return terms.every((t) => hay.includes(t));
      })
      .slice(0, 24);
  });

  $effect(() => {
    if (selectedIdx >= filtered.length) selectedIdx = 0;
  });

  function onKeydown(e: KeyboardEvent) {
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      selectedIdx = filtered.length ? (selectedIdx + 1) % filtered.length : 0;
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      selectedIdx = filtered.length ? (selectedIdx - 1 + filtered.length) % filtered.length : 0;
    } else if (e.key === 'Enter' && filtered[selectedIdx]) {
      e.preventDefault();
      filtered[selectedIdx].run();
    } else if (e.key === 'Escape') {
      store.commandPaletteOpen = false;
    }
  }
</script>

{#if store.commandPaletteOpen}
  <div class="fixed inset-0 z-50 flex items-start justify-center pt-[12vh] px-4">
    <button
      type="button"
      aria-label="关闭命令面板"
      class="fixed inset-0 bg-black/70 backdrop-blur-xs cursor-default"
      onclick={() => (store.commandPaletteOpen = false)}
    ></button>
    <div
      role="dialog"
      aria-modal="true"
      class="relative z-10 bf-card w-full max-w-xl overflow-hidden border-white/15 shadow-2xl"
    >
      <div class="flex items-center gap-2.5 px-4 py-3 border-b border-white/8">
        <Search class="w-4 h-4 text-bf-brass shrink-0" />
        <input
          bind:this={inputEl}
          type="text"
          bind:value={query}
          onkeydown={onKeydown}
          placeholder="搜索配置项、开关、武器（如：喷火器 / Wex / 坦克猎手 / 烟雾 / 载具）…"
          class="flex-1 bg-transparent text-sm text-bf-text placeholder:text-bf-muted focus:outline-none"
        />
        <button
          type="button"
          onclick={() => (store.commandPaletteOpen = false)}
          class="p-1 rounded text-bf-muted hover:text-bf-text hover:bg-white/6 cursor-pointer"
        >
          <X class="w-4 h-4" />
        </button>
      </div>

      <div class="max-h-96 overflow-y-auto p-1.5">
        {#if filtered.length === 0}
          <div class="py-10 text-center text-xs text-bf-muted">没有找到匹配的设置项或武器</div>
        {:else}
          {#each filtered as entry, idx (entry.id)}
            <button
              type="button"
              onclick={() => entry.run()}
              onmouseenter={() => (selectedIdx = idx)}
              class="w-full text-left px-3 py-2 rounded-md flex items-center gap-3 cursor-pointer transition-colors {idx === selectedIdx
                ? 'bg-bf-brass/15 text-bf-text'
                : 'text-bf-muted hover:bg-white/5'}"
            >
              <div class="shrink-0 {idx === selectedIdx ? 'text-bf-brass-bright' : 'text-bf-muted'}">
                {#if entry.kind === 'weapon'}
                  <SlidersHorizontal class="w-4 h-4" />
                {:else if entry.kind === 'action'}
                  <Terminal class="w-4 h-4" />
                {:else}
                  <Settings2 class="w-4 h-4" />
                {/if}
              </div>
              <div class="min-w-0 flex-1">
                <div class="text-[13px] font-medium text-bf-text truncate">{entry.title}</div>
                <div class="text-[11px] text-bf-muted truncate font-mono">{entry.subtitle}</div>
              </div>
              <span class="text-[10px] px-1.5 py-0.5 rounded bg-white/5 text-bf-muted shrink-0">
                {entry.kind === 'weapon' ? '武器工作台' : entry.kind === 'action' ? '快捷操作' : '配置项'}
              </span>
            </button>
          {/each}
        {/if}
      </div>

      <div class="px-4 py-2 border-t border-white/6 bg-[#0d1117] flex items-center justify-between text-[11px] text-bf-muted">
        <span>↑↓ 选择 · Enter 跳转 / 添加 · Esc 关闭</span>
        <span class="font-mono">{filtered.length} 条结果</span>
      </div>
    </div>
  </div>
{/if}
