<script lang="ts">
  import type { SyncMode } from '../lib/types';

  interface Props {
    sync: SyncMode;
  }

  let { sync }: Props = $props();

  const meta = $derived(
    sync === 'live'
      ? { text: '热生效', cls: 'bg-bf-ok/12 text-bf-ok border-bf-ok/30' }
      : sync === 'respawn'
        ? { text: '复活生效', cls: 'bg-bf-warn/12 text-bf-warn border-bf-warn/30' }
        : { text: '需重启', cls: 'bg-white/5 text-bf-muted border-white/10' },
  );
</script>

<span
  class="inline-flex items-center px-1.5 py-0.5 rounded text-[11px] font-medium border leading-none shrink-0 {meta.cls}"
>
  {meta.text}
</span>
