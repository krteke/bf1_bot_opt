# BF1BOT Linux / Proton Edition

**本仓库基于 [bf1_bot-Optimize](https://github.com/siilm/bf1_bot-Optimize)**，在此基础上进行了 Linux 适配与 Zig 重写。

面向 **Linux / Proton**（如 `proton-cachyos-slr`）的《战地 1》（Build `5161504` / `bf1_no_drm.exe`）+ **MSK Alpha `v0.5` / `v0.5.1`** 整合仓库，采用 **Zig 0.17+** 单一构建体系，只包含两个核心产物：

1. **`zig-out/bin/dinput8.dll`** — 单个合并后的 Windows x86_64 代理 DLL：
   - **Linux / Proton 兼容层**（[`proxy/src/linux/`](proxy/src/linux)）：纯 Zig MS-XCA 2.2.4 XPRESS-Huffman 解压 + `cabinet.dll` IAT/延迟导入修补、Win10 `CpuSet` 缺失 API Stub + `kernelbase`/`kernel32` 导出表扩展、`WinVerifyTrust` 重定向（`bf1_no_drm.exe -> bf1.exe`）、证书 OU 修补、启动 `Sleep` 拉伸、MSK 弹窗过滤，以及子进程 `-dataPath` 注入。
   - **MSK `v0.5` / `v0.5.1` 玩法增强层**（[`proxy/src/gameplay/`](proxy/src/gameplay)）：玩家部署界面直选精英兵、人机精英兵配额与冷却、步兵兵种权重、阵营历史武器规则、武器/装备禁用清单、全局/定向伤害倍率、瞄准误差强化与烟雾遮挡视线、近战霰弹首枪延迟、反骑兵集火与跟枪滞后、F1–F8 换座 / F9 巨兽 / F10 换边 / 长按 E 让固定武器、载具分配与刷新保护，以及通过 `bf1bot_panel.shm` 暴露独立服实时控制通道。
   - 底层指令解码与 RIP-relative 裸汇编跳板复用 [`proxy/minhook/`](proxy/minhook) 与 [`proxy/repair.S`](proxy/repair.S)，由 `build.zig` 直接编入。
2. **`zig-out/bin/bf1-panel`** — 静态链接、零运行时依赖的单文件原生 Linux 管理面板（[`panel/src/`](panel/src)）：
   - 通过 `@embedFile` 内嵌全部前端资源与装备/代号目录，无需 Python 或任何外部依赖。
   - 与 `dinput8.dll` **共享同一份 [`shared/shm.zig`](shared/shm.zig)** 内存布局定义（编译期 `@offsetOf` / `@sizeOf` 断言锁死 ABI）。
   - 支持保留注释与未知键的 `config.txt` 原子读写、备份与一键回滚、预设管理、`/proc` 进程扫描、`bf1bot_panel.shm` 实时独立服控制与日志遥测。

## 构建（只需 Zig >= 0.17）

无需安装 `mingw-gcc`、`make` 或 `python3`：

```bash
# 同时构建 dinput8.dll (x86_64-windows-gnu) 与 bf1-panel (原生静态 Linux ELF)
zig build

# 单独构建
zig build dll
zig build panel

# 运行单元测试
zig build test
```

产物位于：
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

默认监听 `http://127.0.0.1:18765`。

## 仓库结构

```
build.zig             统一构建脚本（dinput8.dll + bf1-panel + tests）
build.zig.zon         Zig 包清单
shared/shm.zig        DLL 与面板共享的 bf1bot_panel.shm ABI 定义
proxy/
  dinput8.def         dinput8 导出序号定义 (@1..@6)
  repair.S            RIP-local RX 汇编跳板
  minhook/            x86_64 指令解码与 API Hook 引擎
  src/
    main.zig          DllMain 入口、SHA-256 校验、阶段检测、dinput8 转发
    win32.zig         最小 Win32/NT/PE 声明（仅依赖 kernel32）
    mod_layout.zig    MSK v0.5 / v0.5.1 RVA 与字节锚点表
    mem.zig / log.zig / ini.zig
    linux/            Proton 兼容层 (xca/cpuset/datapath/compat)
    gameplay/         玩法增强模块 (host/loadout/rules/priority/sight/cavalry/elites/vehicles/server)
panel/
  assets.zig          @embedFile 静态资源模块
  static/             前端 HTML/CSS/JS
  data/               武器装备映射与默认人机代号
  src/                原生 Linux HTTP 服务、配置存储与 SHM 实时同步
```

---

## 致谢

- 上游项目 [bf1_bot-Optimize](https://github.com/siilm/bf1_bot-Optimize) 及 MSK 离线机器人模组作者 `Misaka_Mikoto_01`
- 内嵌 [MinHook](https://github.com/TsudaKageyu/minhook)
