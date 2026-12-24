<script lang="ts">
  import { onMount } from 'svelte';
  import {
    ArchiveRestore,
    BookmarkPlus,
    FileCode2,
    RefreshCw,
    RotateCcw,
    Trash2,
  } from '@lucide/svelte';
  import SyncBadge from '../components/SyncBadge.svelte';
  import { api } from '../lib/api';
  import { store } from '../lib/store.svelte';
  import type { DiffItem, UserPreset } from '../lib/types';

  let presetName = $state('');
  let presetDesc = $state('');
  let savingPreset = $state(false);

  let previewLoading = $state(false);
  let previewDiffs = $state<DiffItem[]>([]);
  let configPreviewText = $state('');

  async function loadPreview() {
    if (!store.configDraft || !store.diskState?.game_dir) return;
    previewLoading = true;
    try {
      const res = await api.preview({
        config: store.configDraft,
        proton_path: store.launchProtonPath,
        data_path: store.launchDataPath,
        server_ip: store.launchServerIp,
      });
      previewDiffs = res.diffs || [];
      configPreviewText = res.config_txt || '';
    } catch (err) {
      store.notify(err instanceof Error ? err.message : String(err), 'err');
    } finally {
      previewLoading = false;
    }
  }

  onMount(() => {
    void loadPreview();
  });

  async function saveUserPreset() {
    if (!store.configDraft) return;
    const name = presetName.trim();
    if (!name) {
      store.notify('请输入预设名称', 'err');
      return;
    }
    savingPreset = true;
    try {
      const res = await api.savePreset(name, presetDesc.trim(), store.configDraft);
      store.userPresets = res.custom || [];
      presetName = '';
      presetDesc = '';
      store.notify(`个人预设「${name}」已保存`, 'ok');
    } catch (err) {
      store.notify(err instanceof Error ? err.message : String(err), 'err');
    } finally {
      savingPreset = false;
    }
  }

  function applyUserPreset(p: UserPreset) {
    store.configDraft = JSON.parse(JSON.stringify(p.config));
    store.notify(`已加载个人预设「${p.name}」到草稿`, 'info');
    void loadPreview();
  }

  async function deleteUserPreset(p: UserPreset) {
    try {
      const res = await api.deletePreset(p.id);
      store.userPresets = res.custom || [];
      store.notify(`已删除预设「${p.name}」`, 'info');
    } catch (err) {
      store.notify(err instanceof Error ? err.message : String(err), 'err');
    }
  }

  function confirmRollback(backupId: string, files: string[]) {
    store.askConfirm({
      title: `回滚到备份 ${backupId}`,
      message: `将使用此快照覆盖恢复以下文件：${files.join(', ')}。恢复前系统会自动保留一份 pre_rollback 备份。`,
      confirmLabel: '确认回滚',
      danger: true,
      onConfirm: async () => {
        try {
          const res = await api.rollback(backupId, store.diskState?.game_dir);
          store.applyLoadedState(res.state);
          store.notify(`已成功回滚：${res.restored.join(', ')}`, 'ok');
          void loadPreview();
        } catch (err) {
          store.notify(err instanceof Error ? err.message : String(err), 'err');
        }
      },
    });
  }
</script>

<div class="space-y-5">
  <div class="grid grid-cols-1 xl:grid-cols-2 gap-5">
    <!-- Custom User Presets -->
    <section class="bf-card p-5 space-y-4">
      <div class="flex items-center gap-2">
        <BookmarkPlus class="w-4.5 h-4.5 text-bf-brass" />
        <h2 class="text-sm font-semibold">保存当前配置为个人预设</h2>
      </div>

      <div class="grid grid-cols-1 sm:grid-cols-12 gap-2">
        <input
          type="text"
          bind:value={presetName}
          placeholder="预设名称，例如：我的行动模式"
          class="sm:col-span-5 bf-input px-3 py-1.5 text-xs"
        />
        <input
          type="text"
          bind:value={presetDesc}
          placeholder="简短说明（可选）"
          class="sm:col-span-5 bf-input px-3 py-1.5 text-xs"
        />
        <button
          type="button"
          onclick={saveUserPreset}
          disabled={savingPreset}
          class="sm:col-span-2 px-3 py-1.5 rounded-md text-xs font-semibold bg-bf-brass hover:bg-bf-brass-bright text-[#0b0e12] cursor-pointer disabled:opacity-50"
        >
          保存
        </button>
      </div>

      {#if store.userPresets.length === 0}
        <div class="py-6 text-center text-xs text-bf-muted bf-surface">
          暂无个人自定义预设
        </div>
      {:else}
        <div class="space-y-2 max-h-64 overflow-y-auto pr-1">
          {#each store.userPresets as p (p.id)}
            <div class="bf-surface px-3.5 py-2.5 flex items-center justify-between gap-3">
              <div class="min-w-0">
                <div class="text-xs font-semibold text-bf-text truncate">{p.name}</div>
                <div class="text-[11px] text-bf-muted truncate">{p.description || '个人预设'}</div>
              </div>
              <div class="flex items-center gap-1.5 shrink-0">
                <button
                  type="button"
                  onclick={() => applyUserPreset(p)}
                  class="px-2.5 py-1 rounded text-xs bg-white/6 hover:bg-bf-brass/20 text-bf-text hover:text-bf-brass-bright border border-white/10 cursor-pointer"
                >
                  应用
                </button>
                <button
                  type="button"
                  onclick={() => deleteUserPreset(p)}
                  class="p-1.5 rounded bg-bf-danger/12 hover:bg-bf-danger/22 text-bf-danger border border-bf-danger/30 cursor-pointer"
                  title="删除预设"
                >
                  <Trash2 class="w-3.5 h-3.5" />
                </button>
              </div>
            </div>
          {/each}
        </div>
      {/if}
    </section>

    <!-- Automatic Backups & Rollback -->
    <section class="bf-card p-5 space-y-4">
      <div class="flex items-center gap-2">
        <ArchiveRestore class="w-4.5 h-4.5 text-bf-brass" />
        <h2 class="text-sm font-semibold">配置自动备份与回滚</h2>
      </div>

      {#if !(store.diskState?.backups?.length)}
        <div class="py-8 text-center text-xs text-bf-muted bf-surface">
          保存配置或数值热改时会自动在此生成备份（最多保留 20 份）
        </div>
      {:else}
        <div class="space-y-2 max-h-72 overflow-y-auto pr-1">
          {#each store.diskState.backups as b (b.id)}
            <div class="bf-surface px-3.5 py-2.5 flex items-center justify-between gap-3">
              <div class="min-w-0">
                <div class="text-xs font-mono font-semibold text-bf-text truncate">{b.id}</div>
                <div class="text-[11px] font-mono text-bf-muted truncate">{b.files.join(', ')}</div>
              </div>
              <button
                type="button"
                onclick={() => confirmRollback(b.id, b.files)}
                class="inline-flex items-center gap-1 px-2.5 py-1 rounded text-xs bg-white/6 hover:bg-bf-brass/20 text-bf-text hover:text-bf-brass-bright border border-white/10 cursor-pointer shrink-0"
              >
                <RotateCcw class="w-3 h-3" /> 回滚
              </button>
            </div>
          {/each}
        </div>
      {/if}
    </section>
  </div>

  <!-- Diff Table + Rendered config.txt Preview -->
  <section class="bf-card p-5 space-y-4">
    <div class="flex items-center justify-between gap-2">
      <div class="flex items-center gap-2">
        <FileCode2 class="w-4.5 h-4.5 text-bf-brass" />
        <h2 class="text-sm font-semibold">当前待写入差异与 config.txt 预览</h2>
      </div>
      <button
        type="button"
        onclick={loadPreview}
        disabled={previewLoading}
        class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-md text-xs bg-bf-elevated hover:bg-bf-hover text-bf-text border border-bf-line cursor-pointer"
      >
        <RefreshCw class="w-3.5 h-3.5 {previewLoading ? 'animate-spin' : ''}" />
        <span>刷新预览</span>
      </button>
    </div>

    {#if previewDiffs.length === 0}
      <div class="text-xs text-bf-muted bf-surface px-3.5 py-3">
        当前草稿与磁盘上的 config.txt 无差异
      </div>
    {:else}
      <div class="overflow-x-auto bf-surface">
        <table class="w-full text-xs text-left border-collapse">
          <thead>
            <tr class="border-b border-white/8 text-bf-muted bg-[#0e1218]">
              <th class="px-3 py-2 font-medium">配置项</th>
              <th class="px-3 py-2 font-medium">节 / 键</th>
              <th class="px-3 py-2 font-medium">原值</th>
              <th class="px-3 py-2 font-medium">新值</th>
              <th class="px-3 py-2 font-medium">生效时机</th>
            </tr>
          </thead>
          <tbody>
            {#each previewDiffs as d (`${d.section}.${d.key}`)}
              <tr class="border-b border-white/5 last:border-0 hover:bg-white/3">
                <td class="px-3 py-2 text-bf-text">{d.label}</td>
                <td class="px-3 py-2 font-mono text-bf-muted">[{d.section}] {d.key}</td>
                <td class="px-3 py-2 font-mono text-bf-muted">{String(d.old)}</td>
                <td class="px-3 py-2 font-mono font-semibold text-bf-brass-bright">{String(d.new)}</td>
                <td class="px-3 py-2"><SyncBadge sync={d.sync} /></td>
              </tr>
            {/each}
          </tbody>
        </table>
      </div>
    {/if}

    <pre class="bg-[#090c10] border border-white/8 rounded-lg p-4 text-xs font-mono text-bf-text/85 overflow-auto max-h-[420px] leading-relaxed whitespace-pre">{configPreviewText || '点击「刷新预览」查看完整 config.txt'}</pre>
  </section>
</div>
