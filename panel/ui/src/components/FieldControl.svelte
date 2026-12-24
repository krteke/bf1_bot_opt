<script lang="ts">
  import SyncBadge from './SyncBadge.svelte';
  import ToggleSwitch from './ToggleSwitch.svelte';
  import type { FieldType, SyncMode } from '../lib/types';

  interface ChoiceOption {
    value: string;
    label: string;
  }

  interface Props {
    jumpId?: string;
    label: string;
    desc?: string;
    type: FieldType;
    sync?: SyncMode;
    value: boolean | number | string;
    original?: boolean | number | string;
    min?: number;
    max?: number;
    step?: number;
    choices?: ChoiceOption[];
    onchange: (val: boolean | number | string) => void;
  }

  let {
    jumpId,
    label,
    desc,
    type,
    sync = 'restart',
    value,
    original,
    min,
    max,
    step = 1,
    choices = [],
    onchange,
  }: Props = $props();

  const dirty = $derived(original !== undefined && value !== original);
</script>

<div
  data-jump-id={jumpId}
  class="bf-surface px-3 py-2.5 transition-colors {dirty ? 'bf-dirty' : ''}"
>
  {#if type === 'bool'}
    <div class="flex items-center justify-between gap-3">
      <div class="min-w-0">
        <div class="flex items-center gap-2 flex-wrap">
          <span class="text-[13px] font-medium text-bf-text">{label}</span>
          <SyncBadge {sync} />
        </div>
        {#if desc}
          <p class="text-[11px] text-bf-muted mt-1 leading-snug">{desc}</p>
        {/if}
      </div>
      <ToggleSwitch
        checked={Boolean(value)}
        {label}
        onchange={(next) => onchange(next)}
      />
    </div>
  {:else if type === 'enum'}
    <div class="flex items-center justify-between gap-2 mb-2">
      <span class="text-[13px] font-medium text-bf-text">{label}</span>
      <SyncBadge {sync} />
    </div>
    {#if choices.length > 0 && choices.length <= 4}
      <div class="grid gap-1 p-1 rounded-md bg-[#0d1117] border border-white/6" style="grid-template-columns: repeat({choices.length}, minmax(0, 1fr))">
        {#each choices as ch (ch.value)}
          <button
            type="button"
            onclick={() => onchange(ch.value)}
            class="px-2 py-1.5 rounded text-xs font-medium transition-all cursor-pointer truncate {value === ch.value
              ? 'bg-bf-brass/20 text-bf-brass-bright border border-bf-brass/45 shadow-sm'
              : 'text-bf-muted hover:text-bf-text hover:bg-white/4 border border-transparent'}"
          >
            {ch.label}
          </button>
        {/each}
      </div>
    {:else}
      <select
        class="bf-input w-full px-2.5 py-1.5 text-[13px]"
        value={String(value)}
        onchange={(e) => onchange((e.currentTarget as HTMLSelectElement).value)}
      >
        {#each choices as ch (ch.value)}
          <option value={ch.value}>{ch.label}</option>
        {/each}
      </select>
    {/if}
    {#if desc}
      <p class="text-[11px] text-bf-muted mt-1.5 leading-snug">{desc}</p>
    {/if}
  {:else}
    <div class="flex items-center justify-between gap-2 mb-1.5">
      <span class="text-[13px] font-medium text-bf-text truncate">{label}</span>
      <SyncBadge {sync} />
    </div>
    <div class="flex items-center gap-2">
      <input
        type="number"
        class="bf-input w-full px-2.5 py-1.5 font-mono tabular-nums text-[13px]"
        value={Number(value)}
        {min}
        {max}
        {step}
        oninput={(e) => {
          const v = (e.currentTarget as HTMLInputElement).value;
          if (v === '' || v === '-') return;
          const n = Number(v);
          if (Number.isFinite(n)) onchange(n);
        }}
        onchange={(e) => {
          const n = Number((e.currentTarget as HTMLInputElement).value);
          if (Number.isFinite(n)) onchange(n);
        }}
      />
      {#if min !== undefined && max !== undefined}
        <span class="text-[11px] text-bf-muted font-mono tabular-nums shrink-0">{min}..{max}</span>
      {/if}
    </div>
    {#if desc}
      <p class="text-[11px] text-bf-muted mt-1.5 leading-snug">{desc}</p>
    {/if}
  {/if}
</div>
