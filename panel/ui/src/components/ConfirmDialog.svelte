<script lang="ts">
  import { AlertTriangle, X } from '@lucide/svelte';
  import { store } from '../lib/store.svelte';

  let busy = $state(false);

  async function handleConfirm() {
    if (!store.confirm.onConfirm || busy) return;
    busy = true;
    try {
      await store.confirm.onConfirm();
    } finally {
      busy = false;
      store.closeConfirm();
    }
  }
</script>

{#if store.confirm.open}
  <div
    class="fixed inset-0 z-50 flex items-center justify-center bg-black/70 backdrop-blur-xs p-4"
    role="dialog"
    aria-modal="true"
  >
    <div class="bf-card w-full max-w-md p-5 border-white/12">
      <div class="flex items-start justify-between gap-3">
        <div class="flex items-center gap-2.5">
          <div
            class="w-9 h-9 rounded-lg flex items-center justify-center shrink-0 {store.confirm.danger
              ? 'bg-bf-danger/15 text-bf-danger border border-bf-danger/30'
              : 'bg-bf-brass/15 text-bf-brass-bright border border-bf-brass/30'}"
          >
            <AlertTriangle class="w-4.5 h-4.5" />
          </div>
          <h3 class="text-base font-semibold text-bf-text">{store.confirm.title}</h3>
        </div>
        <button
          type="button"
          onclick={() => store.closeConfirm()}
          class="p-1 rounded text-bf-muted hover:text-bf-text hover:bg-white/6 cursor-pointer"
        >
          <X class="w-4 h-4" />
        </button>
      </div>

      <p class="text-[13px] text-bf-muted mt-3 leading-relaxed">{store.confirm.message}</p>

      <div class="flex items-center justify-end gap-2 mt-5">
        <button
          type="button"
          onclick={() => store.closeConfirm()}
          disabled={busy}
          class="px-3.5 py-1.5 rounded-md text-xs font-medium text-bf-muted hover:text-bf-text bg-white/5 hover:bg-white/10 border border-white/8 cursor-pointer"
        >
          取消
        </button>
        <button
          type="button"
          onclick={handleConfirm}
          disabled={busy}
          class="px-3.5 py-1.5 rounded-md text-xs font-semibold cursor-pointer transition-colors {store.confirm.danger
            ? 'bg-bf-danger hover:bg-bf-danger/90 text-white'
            : 'bg-bf-brass hover:bg-bf-brass-bright text-[#0b0e12]'}"
        >
          {busy ? '处理中…' : store.confirm.confirmLabel}
        </button>
      </div>
    </div>
  </div>
{/if}
