# BF1BOT Linux / Proton Edition

**本仓库基于 [bf1_bot-Optimize](https://github.com/moom1zzziii-glitch/bf1_bot-Optimize)**，在此基础上进行了 Linux / Proton 适配、Zig 重写与现代化前端重构。

面向 **Linux / Proton**（如 `proton-cachyos-slr`）的《战地 1》（Build `5161504` / `bf1_no_drm.exe`）+ **MSK Alpha `v0.5` / `v0.5.1`** 整合仓库，采用 **Zig 0.17+** 统一构建体系，只产出两个核心文件：

1. **`zig-out/bin/dinput8.dll`** — 单个合并后的 Windows x86_64 代理 DLL：
   - **Linux / Proton 兼容层**（[`proxy/src/linux/`](proxy/src/linux)）：纯 Zig MS-XCA 2.2.4 XPRESS-Huffman 解压 + `cabinet.dll` IAT/延迟导入修补、Win10 `CpuSet` 缺失 API Stub + `kernelbase`/`kernel32` 导出表扩展、`WinVerifyTrust` 重定向（`bf1_no_drm.exe -> bf1.exe`）、证书 OU 修补、启动 `Sleep` 拉伸、MSK 弹窗过滤，以及子进程 `-dataPath` 注入。
   - **MSK `v0.5` / `v0.5.1` 玩法增强层**（[`proxy/src/gameplay/`](proxy/src/gameplay)）：玩家部署界面直选精英兵、人机精英兵配额与冷却、步兵兵种权重、阵营历史武器规则、武器/装备禁用清单、全局/定向伤害倍率、瞄准误差强化与烟雾遮挡视线、近战霰弹首枪延迟、反骑兵集火与跟枪滞后、F1–F8 换座 / F9 巨兽 / F10 换边 / 长按 E 让固定武器、载具分配与刷新保护，以及通过 `bf1bot_panel.shm` 暴露独立服实时控制通道。
   - **武器与角色数值双端热改、Shadow Copy 全隔离与 TypeInfo 反射层**（[`proxy/src/gameplay/tuning.zig`](proxy/src/gameplay/tuning.zig) 与 [`proxy/src/gameplay/tuning/`](proxy/src/gameplay/tuning)）：通过 `bf1bot_tuning.cfg`（v3，向下兼容 v1/v2）实时调节全局与单武器倍率，支持步兵伤害、**载具/战马受击伤害**（仅缩放伤害不触碰维修）、爆炸、**全部 9 项武器与弹道通道**（射速/弹匣/换弹/过热/后坐力/散布/初速/重力/阻力）、**角色基础移速/冲刺速度/跳跃高度**（含可选手持武器联动，保留刺刀/开镜修正且双端零拉回）以及**角色生存与血量上限**（真人/人机独立锁血无敌并放行重新部署、精准免疫撞墙与摔落伤害不误伤载具碾压、全局承伤倍率、血量上限倍率及客户端 HUD 血条同步）的 **100% 真人 vs 人机独立隔离**（`both` / `human_only` / `bot_only` / `split`），即时刷新当前弹夹 `m_projectilesLoaded` 与射速/过热缓存；支持按 Frostbite `TypeInfo` 反射修改特殊武器字段（喷火器射程/残火/灼烧、坦克猎手免架枪、霰弹弹丸数、信号枪侦察半径、炸药布设上限等）、自动遍历 `WeaponModifierData[]` 与 `CloneWeapon` 槽位以完整支持波顿 LMR / 刘将军 / M1903 实验等双模式武器，并定时原子导出 `bf1bot_weapons_live.json` 供面板展示真实原版数值与共享资产提示；支持一键无损还原原版。
   - 底层指令解码与 RIP-relative 裸汇编跳板复用 [`proxy/minhook/`](proxy/minhook) 与 [`proxy/repair.S`](proxy/repair.S)，由 `build.zig` 直接编入。

2. **`zig-out/bin/bf1-panel`** — 零运行时依赖的单文件原生 Linux 管理面板（[`panel/src/`](panel/src) + [`panel/ui/`](panel/ui)）：
   - 前端基于 **Svelte 5 + Tailwind CSS v4 + TypeScript + Vite**，战地 1 深色战术工业风，支持 `Ctrl+K` 全局命令搜索、`Ctrl+S` 跨文件统一保存栏、URL Hash / 标签页状态记忆，以及独立的**「角色与生存」**页（全局移速/冲刺/跳高、锁血、免撞墙摔伤、承伤倍率、血量上限与快捷跑酷/重甲/无敌预设）和按武器原型自动切换专属参数、实时显示「本局已加载」与 **`原版值 → 调后值`** 换算的**「武器数值工作台」**。
   - 前端构建产物与装备/代号目录在编译期通过 `@embedFile` 全部内嵌进单个可执行文件，运行时无需 Node.js、Python 或外部静态目录。
   - 与 `dinput8.dll` 共享 [`shared/shm.zig`](shared/shm.zig) 与 [`shared/protocol.zig`](shared/protocol.zig)（编译期 `@offsetOf` / `@sizeOf` 断言锁死跨端 ABI 与常量）。
   - 支持保留注释与未知键的 `config.txt` / `bf1bot_names.txt` / `bf1bot_tuning.cfg` 原子读写、自动备份与一键回滚、用户预设管理、`/proc` 进程扫描、`bf1bot_panel.shm` 独立服实时控制与日志遥测。

## 构建环境与命令

- 构建 DLL 与测试只需 **Zig >= 0.17**（无需 `mingw-gcc`、`make` 或 `python3`）。
- 构建带前端的 `bf1-panel` 额外需要 **Node.js + `pnpm`**。

```bash
# 首次构建前端前安装依赖（仅需一次）
pnpm --dir panel/ui install

# 一键构建前端 UI + dinput8.dll (x86_64-windows-gnu) + bf1-panel (原生 Linux ELF)
zig build

# 单独构建
zig build dll                  # 仅构建 Windows x86_64 dinput8.dll（不依赖 pnpm）
zig build ui                   # 仅编译 Svelte + Tailwind 前端到 panel/ui/dist/
zig build panel                # 先编前端再编 bf1-panel
zig build panel -Dskip-ui      # 跳过前端编译，复用已有 panel/ui/dist/ 快速重编后端

# PE 导出/导入/TLS/面板指纹守门检查（可选指定 Proton 目录校验导入表）
zig build check
zig build check -Dproton-dir=/path/to/your/proton

# 运行宿主机单元测试（SHM / protocol / XCA / loadout / sight / config / live / tuning）
zig build test
```

构建产物位于：
- `zig-out/bin/dinput8.dll`
- `zig-out/bin/bf1-panel`

## 部署到游戏目录

1. 将原版 MSK Alpha `v0.5` 或 `v0.5.1` 的 `dinput8.dll` 重命名为 `dinput8_misaka.dll`（或 `bf1bot.dll`）放在《战地 1》根目录。
2. 将 `zig-out/bin/dinput8.dll` 复制到游戏根目录覆盖 `dinput8.dll`。
3. 确保游戏根目录已有 `bf1_no_drm.exe`、64 位原生 Windows `cabinet.dll`、`2042LSX.dll` 与 `navigation.bf1pack`。
4. 在 Steam / Lutris / `umu-run` 中配置 DLL 覆盖：
   ```bash
   WINEDLLOVERRIDES="dinput8=n,b;cabinet=n,b"
   ```

## 启动管理面板

```bash
./zig-out/bin/bf1-panel
# 可选参数：
./zig-out/bin/bf1-panel --port 18765 --game-dir "/path/to/Battlefield 1" --no-browser
```

默认监听 `http://127.0.0.1:18765` 并自动打开浏览器。面板支持在「概览与开局」页按需填入你的 Proton 路径（绝不硬编码）以生成 Steam / `umu-run` 启动命令。

## 仓库结构

```
build.zig             统一构建脚本（dll / ui / panel / check / test）
build.zig.zon         Zig 包清单
VERSION               项目版本号
shared/
  shm.zig             DLL 与面板共享的 bf1bot_panel.shm ABI 定义
  protocol.zig        双端共享的已知哈希、载具配额键、默认值与协议常量
tools/
  check_pe.zig        dinput8.dll 的 PE 导出/导入/TLS/指纹自动检查工具
proxy/
  dinput8.def         dinput8 导出序号定义 (@1..@6)
  repair.S            RIP-local RX 汇编跳板
  minhook/            x86_64 指令解码与 API Hook 引擎
  src/
    main.zig          DllMain 入口、SHA-256 校验、阶段检测、dinput8 转发
    win32.zig         最小 Win32/NT/PE 声明（仅静态依赖 kernel32）
    mod_layout.zig    MSK v0.5 / v0.5.1 RVA 与字节锚点表
    mem.zig / log.zig / ini.zig / tests.zig
    linux/            Proton 兼容层 (xca / cpuset / datapath / compat / log / util)
    gameplay/         玩法增强与热改模块
                      (host / loadout / rules / priority / sight / cavalry /
                       elites / vehicles / server / state / tuning.zig +
                       tuning/{config,reflect,shadow,maps,patcher,export_json,hooks,client_sync})
panel/
  data_assets.zig     @embedFile 装备/人机代号数据模块
  ui_assets.zig       @embedFile 前端构建产物模块 (panel/ui/dist/*)
  data/               武器装备映射表与默认人机代号
  src/                原生 Linux HTTP 服务与存储
                      (main / schema / config_store / tuning_store / live_sync)
  ui/                 Svelte 5 + Tailwind CSS v4 + TypeScript 前端工程 (pnpm + Vite)
docs/
  BF1_5161504_OFFSETS.md         bf1_no_drm.exe (5161504) 逆向与 Frostbite TypeInfo 参考手册
  RUNTIME_TUNING_DESIGN.md       武器与角色数值双端热改架构设计（Phase 1–3 全架构）
```

---

## 致谢

- 上游项目 [bf1_bot-Optimize](https://github.com/moom1zzziii-glitch/bf1_bot-Optimize) 及 MSK 离线机器人模组作者 `Misaka_Mikoto_01`
- 内嵌 [MinHook](https://github.com/TsudaKageyu/minhook)
