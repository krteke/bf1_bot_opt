<script lang="ts">
  import {
    ArrowRight,
    Gauge,
    HeartPulse,
    Info,
    RotateCcw,
    Shield,
    ShieldAlert,
    Sparkles,
    Zap,
  } from '@lucide/svelte';
  import SliderNumber from '../components/SliderNumber.svelte';
  import ToggleSwitch from '../components/ToggleSwitch.svelte';
  import { store } from '../lib/store.svelte';
  import { isNearOne, type GlobalNumericKey } from '../lib/weaponProfiles';

  const MOBILITY_PAIRS: {
    label: string;
    hk: GlobalNumericKey;
    bk: GlobalNumericKey;
    min: number;
    max: number;
    sliderMax: number;
    step: number;
    hint: string;
  }[] = [
    {
      label: '基础移动速度',
      hk: 'move_speed_human',
      bk: 'move_speed_bot',
      min: 0.05,
      max: 20,
      sliderMax: 3,
      step: 0.05,
      hint: '乘在原版移速上',
    },
    {
      label: '冲刺奔跑速度',
      hk: 'sprint_speed_human',
      bk: 'sprint_speed_bot',
      min: 0.05,
      max: 20,
      sliderMax: 3,
      step: 0.05,
      hint: '保留刺刀 / 开镜修正',
    },
    {
      label: '跳跃高度',
      hk: 'jump_height_human',
      bk: 'jump_height_bot',
      min: 0.05,
      max: 50,
      sliderMax: 5,
      step: 0.05,
      hint: '>1 跳得更高',
    },
  ];

  interface CharacterPreset {
    id: string;
    name: string;
    desc: string;
    apply: () => void;
  }

  function resetCharacterOnly(silent = false) {
    const g = store.tuningDraft?.global;
    if (!g) return;
    g.god_mode_human = false;
    g.god_mode_bot = false;
    g.no_fall_damage_human = false;
    g.no_fall_damage_bot = false;
    g.damage_taken_human = 1;
    g.damage_taken_bot = 1;
    g.max_health_human = 1;
    g.max_health_bot = 1;
    g.move_speed_human = 1;
    g.move_speed_bot = 1;
    g.sprint_speed_human = 1;
    g.sprint_speed_bot = 1;
    g.jump_height_human = 1;
    g.jump_height_bot = 1;
    if (!silent) {
      store.notify('已将角色生存与全局移速/跳跃参数恢复为原版（武器规则不受影响）', 'info');
    }
  }

  function resetSurvivalOnly() {
    const g = store.tuningDraft?.global;
    if (!g) return;
    g.god_mode_human = false;
    g.god_mode_bot = false;
    g.no_fall_damage_human = false;
    g.no_fall_damage_bot = false;
    g.damage_taken_human = 1;
    g.damage_taken_bot = 1;
    g.max_health_human = 1;
    g.max_health_bot = 1;
  }

  function resetMobilityOnly() {
    const g = store.tuningDraft?.global;
    if (!g) return;
    for (const p of MOBILITY_PAIRS) {
      g[p.hk] = 1;
      g[p.bk] = 1;
    }
  }

  const PRESETS: CharacterPreset[] = [
    {
      id: 'stock',
      name: '原版物理与生存',
      desc: '全部归 1 / 关闭',
      apply: () => resetCharacterOnly(false),
    },
    {
      id: 'parkour',
      name: '高速跑酷（免撞墙摔伤）',
      desc: '真人移速 1.6× · 冲刺 1.8× · 跳高 2× · 免摔撞伤',
      apply: () => {
        const g = store.tuningDraft?.global;
        if (!g) return;
        resetCharacterOnly(true);
        g.move_speed_human = 1.6;
        g.sprint_speed_human = 1.8;
        g.jump_height_human = 2.0;
        g.no_fall_damage_human = true;
        store.ensureTuningEnabled();
        store.notify('已套用「高速跑酷（免撞墙摔伤）」，点击底部保存即可热生效', 'info');
      },
    },
    {
      id: 'juggernaut',
      name: '重甲无双',
      desc: '真人血量 3× · 承伤 0.5× · 免摔撞伤',
      apply: () => {
        const g = store.tuningDraft?.global;
        if (!g) return;
        resetCharacterOnly(true);
        g.max_health_human = 3.0;
        g.damage_taken_human = 0.5;
        g.no_fall_damage_human = true;
        store.ensureTuningEnabled();
        store.notify('已套用「重甲无双」，点击底部保存即可热生效', 'info');
      },
    },
    {
      id: 'god',
      name: '完全无敌（锁血）',
      desc: '真人锁血 + 免摔撞伤（仍可重新部署）',
      apply: () => {
        const g = store.tuningDraft?.global;
        if (!g) return;
        resetCharacterOnly(true);
        g.god_mode_human = true;
        g.no_fall_damage_human = true;
        store.ensureTuningEnabled();
        store.notify('已套用「完全无敌（锁血）」，点击底部保存即可热生效', 'info');
      },
    },
  ];

  function formatHpPreview(mult: number): string {
    const m = Number.isFinite(mult) ? mult : 1;
    const hp = Math.max(1, Math.min(100000, Math.round(100 * m)));
    if (isNearOne(m)) return '普通步兵 100 HP（精英兵按各自原版上限同步）';
    return `普通步兵 100 HP → ${hp} HP（自然回血与医疗箱自动回满）`;
  }

  function formatDamageTakenPreview(mult: number): string {
    const m = Number.isFinite(mult) ? mult : 1;
    if (m <= 1e-4) return '承伤 0%（完全免疫普通伤害）';
    if (isNearOne(m)) return '原版承伤 100%';
    const pct = Number((m * 100).toFixed(1));
    return `100 伤害 → ${Number((100 * m).toFixed(1))} 伤害 (${pct}%)`;
  }

  const liveStatus = $derived.by(() => {
    const shmT = store.livePanel.online ? store.livePanel.tuning : null;
    const logT =
      store.telemetry.tuning && Object.keys(store.telemetry.tuning).length > 0
        ? store.telemetry.tuning
        : null;
    if (shmT) {
      return {
        ok: shmT.enabled,
        badge: shmT.enabled
          ? `独立服热改在线 v${shmT.version}${shmT.has_survival ? ' · 生存规则已激活' : ''}`
          : `独立服原版模式 v${shmT.version}`,
      };
    }
    if (logT && store.isLiveSession) {
      const en = logT.enabled === '1';
      return {
        ok: en,
        badge: en
          ? `已热生效 (${logT.side || 'solo'} v${logT.ver || 0})`
          : `原版数值 (${logT.side || 'solo'})`,
      };
    }
    return {
      ok: false,
      badge: store.isLiveSession ? '会话运行中 · 等待同步' : '等待游戏启动',
    };
  });

  const highSpeedWallRisk = $derived.by(() => {
    const g = store.tuningDraft?.global;
    if (!g) return false;
    const fast =
      (g.move_speed_human ?? 1) > 1.35 ||
      (g.sprint_speed_human ?? 1) > 1.35 ||
      (g.jump_height_human ?? 1) > 1.5;
    return fast && !g.no_fall_damage_human && !g.god_mode_human;
  });
</script>

{#if store.tuningDraft}
  {const tuning = $derived(store.tuningDraft)}
  {const g = $derived(tuning.global)}

  <div class="space-y-5">
    <!-- Top Master Control Banner -->
    <section class="bf-card p-5 space-y-4">
      <div class="flex items-center justify-between gap-4 flex-wrap">
        <div class="flex items-center gap-3">
          <div class="w-10 h-10 rounded-lg bg-bf-brass/15 border border-bf-brass/35 flex items-center justify-center text-bf-brass-bright shrink-0">
            <HeartPulse class="w-5 h-5" />
          </div>
          <div>
            <div class="flex items-center gap-2 flex-wrap">
              <h2 class="text-sm font-semibold tracking-wide">角色与生存热改（真人 / 人机独立隔离）</h2>
              <span
                class="px-2 py-0.5 rounded-full text-[11px] font-mono border {liveStatus.ok
                  ? 'bg-bf-ok/15 text-bf-ok border-bf-ok/35'
                  : 'bg-white/5 text-bf-muted border-white/10'}"
              >
                {liveStatus.badge}
              </span>
              {#if store.characterActiveCount > 0}
                <span class="px-2 py-0.5 rounded-full text-[11px] font-mono bg-bf-brass/15 text-bf-brass-bright border border-bf-brass/35">
                  {store.characterActiveCount} 项非原版
                </span>
              {/if}
            </div>
            <p class="text-xs text-bf-muted mt-0.5">
              控制全局士兵生存规则（锁血、免撞墙摔伤、承伤倍率、血量上限）与全局移动/跳跃物理；与「武器数值工作台」共享同一热改引擎，底部保存后 1 秒内双端无损热生效。
            </p>
          </div>
        </div>

        <div class="flex items-center gap-3 shrink-0">
          <div class="flex items-center gap-2 px-3 py-1.5 rounded-lg bg-bf-elevated border border-bf-line">
            <span class="text-xs font-medium {tuning.enabled ? 'text-bf-ok' : 'text-bf-muted'}">
              {tuning.enabled ? '热改已启用' : '热改已暂停'}
            </span>
            <ToggleSwitch
              checked={tuning.enabled}
              label="启用热改引擎"
              onchange={(next) => (tuning.enabled = next)}
            />
          </div>

          <button
            type="button"
            onclick={() => resetCharacterOnly(false)}
            class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-lg text-xs font-medium bg-white/5 hover:bg-white/10 text-bf-text border border-white/12 cursor-pointer"
          >
            <RotateCcw class="w-3.5 h-3.5" />
            <span>一键还原角色参数</span>
          </button>
        </div>
      </div>

      <!-- Quick Scenario Presets -->
      <div class="pt-3 border-t border-white/6 flex items-center gap-2 flex-wrap">
        <span class="inline-flex items-center gap-1 text-xs text-bf-muted mr-1">
          <Sparkles class="w-3.5 h-3.5 text-bf-brass" /> 快捷场景：
        </span>
        {#each PRESETS as p (p.id)}
          <button
            type="button"
            onclick={p.apply}
            class="px-3 py-1.5 rounded-lg text-left bg-bf-elevated hover:bg-bf-hover border border-bf-line/80 hover:border-bf-brass/40 transition-all cursor-pointer"
            title={p.desc}
          >
            <div class="text-xs font-medium text-bf-text leading-tight">{p.name}</div>
            <div class="text-[10px] text-bf-muted mt-0.5">{p.desc}</div>
          </button>
        {/each}
      </div>
    </section>

    {#if highSpeedWallRisk}
      <div class="flex items-center justify-between gap-3 px-4 py-3 rounded-lg bg-bf-warn/12 border border-bf-warn/40 text-xs text-[#ffd58a] flex-wrap">
        <div class="flex items-center gap-2">
          <ShieldAlert class="w-4 h-4 shrink-0 text-bf-warn" />
          <span>当前真人移速或跳高已大幅提升，但尚未开启「真人免疫撞墙与摔落伤害」，高速碰墙或高处落地可能瞬间暴毙。</span>
        </div>
        <button
          type="button"
          onclick={() => {
            g.no_fall_damage_human = true;
            store.ensureTuningEnabled();
          }}
          class="px-3 py-1 rounded-md bg-bf-warn text-[#0b0e12] font-semibold text-xs cursor-pointer hover:opacity-90 shrink-0"
        >
          立即开启免撞墙摔伤
        </button>
      </div>
    {/if}

    <!-- Section 1: Character Survival & Damage Resistance -->
    <section class="bf-card p-5 space-y-4" data-jump-id="char.survival">
      <div class="flex items-center justify-between gap-2 flex-wrap">
        <div class="flex items-center gap-2.5">
          <div class="w-8 h-8 rounded-lg bg-bf-brass/15 border border-bf-brass/35 flex items-center justify-center text-bf-brass-bright shrink-0">
            <Shield class="w-4 h-4" />
          </div>
          <div>
            <h3 class="text-sm font-semibold">角色生存与抗伤（零新增 Hook · 服务端实时结算）</h3>
            <p class="text-xs text-bf-muted mt-0.5">
              全部复用步兵受击主入口，兼容单人局与独立服；菜单「重新部署」与出界处决始终放行，绝不会卡死无法自杀重生。
            </p>
          </div>
        </div>
        <button
          type="button"
          onclick={resetSurvivalOnly}
          class="px-2.5 py-1 rounded text-xs bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
        >
          生存项归默认
        </button>
      </div>

      <!-- Boolean Switches: God Mode & No Fall/Wall Damage -->
      <div class="grid grid-cols-1 lg:grid-cols-2 gap-3">
        <!-- God Mode Card -->
        <div class="bf-surface p-3.5 space-y-3 {g.god_mode_human || g.god_mode_bot ? 'bf-dirty' : ''}">
          <div>
            <div class="text-xs font-semibold text-bf-text flex items-center gap-1.5">
              <Zap class="w-3.5 h-3.5 text-bf-brass" />
              <span>锁血 / 无敌开关</span>
            </div>
            <p class="text-[11px] text-bf-muted mt-0.5">
              拦截所有正数伤害（枪弹、爆炸、燃烧、毒气、撞墙、摔落、自伤），同时保留暂停菜单「重新部署」。
            </p>
          </div>
          <div class="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
            <div class="px-3 py-2 rounded-md bg-black/25 border border-white/6 flex items-center justify-between gap-2">
              <div>
                <div class="text-xs font-medium text-bf-text">真人锁血无敌</div>
                <div class="text-[10px] font-mono text-bf-muted">god_mode_human</div>
              </div>
              <ToggleSwitch
                checked={g.god_mode_human ?? false}
                label="真人锁血无敌"
                onchange={(next) => {
                  g.god_mode_human = next;
                  if (next) store.ensureTuningEnabled();
                }}
              />
            </div>
            <div class="px-3 py-2 rounded-md bg-black/25 border border-white/6 flex items-center justify-between gap-2">
              <div>
                <div class="text-xs font-medium text-bf-text">人机锁血无敌</div>
                <div class="text-[10px] font-mono text-bf-muted">god_mode_bot</div>
              </div>
              <ToggleSwitch
                checked={g.god_mode_bot ?? false}
                label="人机锁血无敌"
                onchange={(next) => {
                  g.god_mode_bot = next;
                  if (next) store.ensureTuningEnabled();
                }}
              />
            </div>
          </div>
        </div>

        <!-- No Fall / Wall-Collision Card -->
        <div class="bf-surface p-3.5 space-y-3 {g.no_fall_damage_human || g.no_fall_damage_bot ? 'bf-dirty' : ''}">
          <div>
            <div class="text-xs font-semibold text-bf-text flex items-center gap-1.5">
              <Shield class="w-3.5 h-3.5 text-bf-ok" />
              <span>免疫撞墙与摔落伤害</span>
            </div>
            <p class="text-[11px] text-bf-muted mt-0.5">
              按底层物理碰撞伤害原因码精准拦截高速撞墙与高处摔落，不误屏蔽正常枪弹、爆炸或敌方载具碾压。
            </p>
          </div>
          <div class="grid grid-cols-1 sm:grid-cols-2 gap-2.5">
            <div class="px-3 py-2 rounded-md bg-black/25 border border-white/6 flex items-center justify-between gap-2">
              <div>
                <div class="text-xs font-medium text-bf-text">真人免撞墙/摔伤</div>
                <div class="text-[10px] font-mono text-bf-muted">no_fall_damage_human</div>
              </div>
              <ToggleSwitch
                checked={g.no_fall_damage_human ?? false}
                label="真人免撞墙与摔落伤害"
                onchange={(next) => {
                  g.no_fall_damage_human = next;
                  if (next) store.ensureTuningEnabled();
                }}
              />
            </div>
            <div class="px-3 py-2 rounded-md bg-black/25 border border-white/6 flex items-center justify-between gap-2">
              <div>
                <div class="text-xs font-medium text-bf-text">人机免撞墙/摔伤</div>
                <div class="text-[10px] font-mono text-bf-muted">no_fall_damage_bot</div>
              </div>
              <ToggleSwitch
                checked={g.no_fall_damage_bot ?? false}
                label="人机免撞墙与摔落伤害"
                onchange={(next) => {
                  g.no_fall_damage_bot = next;
                  if (next) store.ensureTuningEnabled();
                }}
              />
            </div>
          </div>
        </div>
      </div>

      <!-- Numeric Multipliers: Damage Taken & Max Health -->
      <div class="grid grid-cols-1 lg:grid-cols-2 gap-3">
        <!-- Damage Taken Multiplier -->
        <div class="bf-surface p-3.5 space-y-2.5" data-jump-id="char.damage_taken">
          <div class="flex items-center justify-between gap-2">
            <span class="text-xs font-semibold text-bf-text">全局承伤倍率 / 加减伤</span>
            <span class="text-[11px] text-bf-muted">0× 免伤 · 0.5× 减伤一半 · 2× 脆皮</span>
          </div>
          <p class="text-[11px] text-bf-muted">
            覆盖一切正数承伤（含燃烧、毒气、自伤与摔落，锁血或免摔撞伤归零时以 0 优先）；与旧配置「受到伤害倍率」相乘，且不受旧版 25% 下限限制。
          </p>
          <div class="space-y-2.5 pt-1">
            <SliderNumber
              label="真人承伤倍率"
              hint="damage_taken_human"
              preview={formatDamageTakenPreview(g.damage_taken_human ?? 1)}
              value={g.damage_taken_human ?? 1}
              min={0}
              sliderMax={5}
              step={0.05}
              onchange={(v) => {
                g.damage_taken_human = v;
                if (!isNearOne(v)) store.ensureTuningEnabled();
              }}
            />
            <SliderNumber
              label="人机承伤倍率"
              hint="damage_taken_bot"
              preview={formatDamageTakenPreview(g.damage_taken_bot ?? 1)}
              value={g.damage_taken_bot ?? 1}
              min={0}
              sliderMax={5}
              step={0.05}
              onchange={(v) => {
                g.damage_taken_bot = v;
                if (!isNearOne(v)) store.ensureTuningEnabled();
              }}
            />
          </div>
        </div>

        <!-- Max Health Multiplier -->
        <div class="bf-surface p-3.5 space-y-2.5" data-jump-id="char.max_health">
          <div class="flex items-center justify-between gap-2">
            <span class="text-xs font-semibold text-bf-text">血量上限倍率（服务端 + HUD 同步）</span>
            <span class="text-[11px] text-bf-muted">0.05× – 100× · 无损还原</span>
          </div>
          <p class="text-[11px] text-bf-muted">
            按各兵种原版上限等比缩放并保持当前血量百分比；自然回血与医疗箱自动回满至新上限，客户端血条同步对齐，归 1 或关闭热改后自动无损还原。
          </p>
          <div class="space-y-2.5 pt-1">
            <SliderNumber
              label="真人血量上限"
              hint="max_health_human"
              preview={formatHpPreview(g.max_health_human ?? 1)}
              value={g.max_health_human ?? 1}
              min={0.05}
              max={100}
              sliderMax={10}
              step={0.1}
              onchange={(v) => {
                g.max_health_human = v;
                if (!isNearOne(v)) store.ensureTuningEnabled();
              }}
            />
            <SliderNumber
              label="人机血量上限"
              hint="max_health_bot"
              preview={formatHpPreview(g.max_health_bot ?? 1)}
              value={g.max_health_bot ?? 1}
              min={0.05}
              max={100}
              sliderMax={10}
              step={0.1}
              onchange={(v) => {
                g.max_health_bot = v;
                if (!isNearOne(v)) store.ensureTuningEnabled();
              }}
            />
          </div>
        </div>
      </div>
    </section>

    <!-- Section 2: Global Mobility & Jump Physics -->
    <section class="bf-card p-5 space-y-4" data-jump-id="char.mobility">
      <div class="flex items-center justify-between gap-2 flex-wrap">
        <div class="flex items-center gap-2.5">
          <div class="w-8 h-8 rounded-lg bg-bf-brass/15 border border-bf-brass/35 flex items-center justify-center text-bf-brass-bright shrink-0">
            <Gauge class="w-4 h-4" />
          </div>
          <div>
            <h3 class="text-sm font-semibold">全局移动与跳跃物理（CharacterPhysicsEntity · 双端无锁隔离）</h3>
            <p class="text-xs text-bf-muted mt-0.5">
              直接乘在引擎原生速度与跳跃倍率上，100% 保留刺刀冲锋、开镜减速与泥水修正，双端同步预测零拉回，所有武器通用。
            </p>
          </div>
        </div>
        <button
          type="button"
          onclick={resetMobilityOnly}
          class="px-2.5 py-1 rounded text-xs bg-white/5 hover:bg-white/10 text-bf-muted hover:text-bf-text border border-white/8 cursor-pointer"
        >
          物理项归 1
        </button>
      </div>

      <div class="grid grid-cols-1 lg:grid-cols-3 gap-3">
        {#each MOBILITY_PAIRS as mp (mp.hk)}
          <div class="bf-surface p-3.5 space-y-2.5">
            <div class="flex items-center justify-between gap-2">
              <span class="text-xs font-semibold text-bf-text">{mp.label}</span>
              <span class="text-[11px] text-bf-muted">{mp.hint}</span>
            </div>
            <SliderNumber
              compact
              label={`真人 ${mp.label}`}
              value={g[mp.hk] ?? 1}
              min={mp.min}
              max={mp.max}
              sliderMax={mp.sliderMax}
              step={mp.step}
              onchange={(v) => {
                g[mp.hk] = v;
                if (!isNearOne(v)) store.ensureTuningEnabled();
              }}
            />
            <SliderNumber
              compact
              label={`人机 ${mp.label}`}
              value={g[mp.bk] ?? 1}
              min={mp.min}
              max={mp.max}
              sliderMax={mp.sliderMax}
              step={mp.step}
              onchange={(v) => {
                g[mp.bk] = v;
                if (!isNearOne(v)) store.ensureTuningEnabled();
              }}
            />
          </div>
        {/each}
      </div>

      <!-- Cross-link to optional per-weapon overlay -->
      <div class="flex items-center justify-between gap-3 px-3.5 py-2.5 rounded-lg bg-bf-info/8 border border-bf-info/25 text-xs flex-wrap">
        <div class="flex items-center gap-2 text-[#b8dcff]">
          <Info class="w-4 h-4 shrink-0 text-bf-info" />
          <span>如需让特定武器（如近战刀、轻机枪、精英重武器）在手持时额外叠加独立移速修正，可在「武器数值工作台」的单武器页底部展开配置。</span>
        </div>
        <button
          type="button"
          onclick={() => (store.activePage = 'tuning')}
          class="inline-flex items-center gap-1 px-2.5 py-1 rounded-md bg-bf-info/15 hover:bg-bf-info/25 text-[#cfe4ff] border border-bf-info/35 text-xs font-medium cursor-pointer shrink-0"
        >
          <span>前往武器数值工作台</span>
          <ArrowRight class="w-3.5 h-3.5" />
        </button>
      </div>
    </section>
  </div>
{/if}
