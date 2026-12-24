<script lang="ts">
  import { RotateCcw } from '@lucide/svelte';
  import { isNearOne } from '../lib/weaponProfiles';

  interface Props {
    label: string;
    hint?: string;
    desc?: string;
    preview?: string;
    value: number;
    min?: number;
    max?: number;
    sliderMax?: number;
    step?: number;
    defaultValue?: number;
    suffix?: string;
    compact?: boolean;
    onchange: (v: number) => void;
  }

  let {
    label,
    hint = '',
    desc = '',
    preview = '',
    value,
    min = 0,
    max,
    sliderMax,
    step = 0.05,
    defaultValue = 1,
    suffix = '×',
    compact = false,
    onchange,
  }: Props = $props();

  const effSliderMax = $derived(sliderMax ?? (max !== undefined ? Math.min(max, 5) : 5));
  const modified = $derived(
    defaultValue === 1 ? !isNearOne(value) : Math.abs(value - defaultValue) > 1e-4,
  );
  const clampedSlider = $derived(
    Math.min(effSliderMax, Math.max(min, Number.isFinite(value) ? value : defaultValue)),
  );

  function handleNumeric(raw: string) {
    const trimmed = raw.trim();
    if (!trimmed) return;
    let n = Number(trimmed);
    if (!Number.isFinite(n)) return;
    if (n < min) n = min;
    if (max !== undefined && n > max) n = max;
    onchange(n);
  }

  function formatVal(v: number): string {
    if (!Number.isFinite(v)) return String(defaultValue);
    return Number(v.toFixed(4)).toString();
  }
</script>

<div
  class="bf-surface transition-colors {compact ? 'p-2.5' : 'p-3'} {modified ? 'bf-dirty' : ''}"
  title={desc || undefined}
>
  <div class="flex items-center justify-between gap-2 mb-1.5">
    <div class="min-w-0">
      <div class="flex items-center gap-1.5">
        <span class="text-[13px] font-medium text-bf-text truncate">{label}</span>
        {#if hint}
          <span class="text-[11px] text-bf-muted shrink-0">{hint}</span>
        {/if}
      </div>
      {#if desc && !compact}
        <p class="text-[11px] text-bf-muted/80 truncate mt-0.5 font-mono">{desc}</p>
      {/if}
      {#if preview && !compact}
        <p class="text-[11px] font-mono tabular-nums mt-0.5 {modified ? 'text-bf-ok' : 'text-bf-info/85'}">
          {preview}
        </p>
      {/if}
    </div>

    <div class="flex items-center gap-1.5 shrink-0">
      <span
        class="font-mono tabular-nums text-[11px] px-1.5 py-0.5 rounded border {modified
          ? 'bg-bf-brass/15 text-bf-brass-bright border-bf-brass/40 font-semibold'
          : 'bg-white/4 text-bf-muted border-white/8'}"
      >
        {formatVal(value)}{suffix}
      </span>
      {#if modified}
        <button
          type="button"
          onclick={() => onchange(defaultValue)}
          class="p-1 rounded text-bf-muted hover:text-bf-brass-bright hover:bg-white/6 transition-colors cursor-pointer"
          title="恢复默认 ({defaultValue})"
        >
          <RotateCcw class="w-3.5 h-3.5" />
        </button>
      {/if}
    </div>
  </div>

  <div class="flex items-center gap-2.5">
    <input
      type="range"
      class="bf-range flex-1 min-w-0"
      {min}
      max={effSliderMax}
      {step}
      value={clampedSlider}
      oninput={(e) => handleNumeric((e.currentTarget as HTMLInputElement).value)}
    />
    <input
      type="number"
      class="bf-input w-24 px-2 py-1 text-right font-mono tabular-nums text-xs"
      {min}
      max={max}
      step="any"
      value={formatVal(value)}
      title={max === undefined
        ? `滑块范围 ${min}–${effSliderMax}，输入框可直接填写更大数值`
        : `范围 ${min}–${max}`}
      onchange={(e) => handleNumeric((e.currentTarget as HTMLInputElement).value)}
    />
  </div>
</div>
