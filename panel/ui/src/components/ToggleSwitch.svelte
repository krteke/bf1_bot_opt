<script lang="ts">
  interface Props {
    checked: boolean;
    disabled?: boolean;
    label?: string;
    onchange: (next: boolean) => void;
  }

  let { checked, disabled = false, label, onchange }: Props = $props();
</script>

<button
  type="button"
  role="switch"
  aria-checked={checked}
  aria-label={label}
  {disabled}
  onclick={() => !disabled && onchange(!checked)}
  class="relative inline-flex h-5 w-9 shrink-0 cursor-pointer items-center rounded-full border transition-colors duration-150 focus:outline-none focus-visible:ring-2 focus-visible:ring-bf-brass/60 disabled:opacity-45 disabled:cursor-not-allowed {checked
    ? 'bg-bf-brass border-bf-brass-bright/70'
    : 'bg-[#1e2530] border-[#313c4b]'}"
>
  <span
    class="pointer-events-none inline-block h-3.5 w-3.5 rounded-full shadow-sm transition-transform duration-150 {checked
      ? 'translate-x-[18px] bg-[#0b0e12]'
      : 'translate-x-[2px] bg-[#8b949e]'}"
  ></span>
</button>
