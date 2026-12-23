# BF1BOT Linux / Proton Edition

面向 **Linux (Proton / `proton-cachyos-slr`)** 的《战地 1》（`bf1_no_drm.exe`, build `5161504`）+ **MSK Alpha `v0.5` / `v0.5.1`** 合并代理补丁与极简 Web 管理面板。

本仓库精简为两个核心产物：
1. **单文件合并代理 DLL（`proxy/dinput8.dll`）**：集成 Linux/Proton 兼容层（XCA 解压桥接、CPU Set EAT 补齐、WinVerifyTrust 签名重定向、`-dataPath` 透传）与 MSK Alpha `v0.5` / `v0.5.1` 全部玩法增强（精英兵部署、武器/装备禁用、兵种权重、阵营历史武器、伤害倍率、烟雾遮挡、近战霰弹反应、骑兵防集火、换边/换座/巨兽控制、载具配额与刷新保护、人机随机代号、`bf1bot_panel.shm` 共享内存控制）。
2. **独立极简管理面板（`panel/`）**：零第三方 Python 依赖的本地 Web 控制台，支持 1 秒热生效配置写入（保留 `config.txt` 原有注释与凭据）、武器/装备中文目录禁用、人机代号管理、独立服 `bf1bot_panel.shm` 实时直连控制、日志遥测、场景预设与自动备份回滚。

---

## 环境与依赖

- **编译 DLL**：`x86_64-w64-mingw32-gcc`（MinGW-w64 交叉编译器）与 `make`
- **管理面板**：Python 3.10+（仅标准库）
- **运行游戏**：
  - Proton（已针对 `proton-cachyos-slr` 校验全部 PE 静态导入）
  - 游戏目录内需包含原版文件：
    - `bf1_no_drm.exe`（SHA-256: `9191665b7e8221e9ffd759a5474ab75f68d5e421c8ad3f7a03b574e92cee3373`）
    - 原版 MSK Alpha `v0.5`（`55bba39c...`）或 `v0.5.1`（`bd896005...`），重命名为 `bf1bot.dll` 或 `dinput8_misaka.dll`
    - 64 位原生 Windows `cabinet.dll`（MSK 解压导航包所需）
    - `2042LSX.dll` 与 `navigation.bf1pack`

---

## 快速构建与使用

### 1. 编译 `proxy/dinput8.dll`

```bash
make dll
```

将生成的 `proxy/dinput8.dll` 复制到《战地 1》游戏目录（替换原有的 `dinput8.dll`，原版 MSK DLL 重命名为 `bf1bot.dll` 或 `dinput8_misaka.dll`）。

### 2. 启动管理面板

```bash
make panel
# 或指定游戏目录 / 端口：
python3 panel/server.py --game-dir "/path/to/Battlefield 1" --port 18765
```

默认监听 `http://127.0.0.1:18765`，面板顶部可自动扫描 Steam 库目录并检查补丁就绪状态。

### 3. 启动游戏（Steam / Lutris / umu-run）

必须配置 DLL 覆写：`WINEDLLOVERRIDES="dinput8=n,b;cabinet=n,b"`。

- **Steam 启动选项**：
  ```text
  WINEDLLOVERRIDES="dinput8=n,b;cabinet=n,b" %command%
  ```
- **umu-run 单人 / 独立服**：
  ```bash
  PROTONPATH="/usr/share/steam/compatibilitytools.d/proton-cachyos-slr" \
    WINEDLLOVERRIDES="dinput8=n,b;cabinet=n,b" \
    umu-run "/path/to/Battlefield 1/bf1_no_drm.exe"
  ```
  独立服模式附加 `-server`（或在 `config.txt` 中设置 `UseDedicatedServer=1`）；联机客户端附加 `-Client.ServerIp 127.0.0.1:25200`。

### 游戏内快捷键

- `F1`–`F8`：载具内优先换座（AI 自动让位）
- `F9`：登乘 / 离开己方战争巨兽
- `F10`：实时换边（满员时自动与人机对调）
- 长按 `E`（开启 `FixedYield=1` 时）：请求友军人机让出固定武器

---

## 目录结构

```text
Makefile
VERSION
proxy/
  Makefile               # MinGW-w64 交叉编译规则
  dinput8.def            # 6 个 DirectInput8 导出定义
  proxy.c                # 主入口、SHA-256 校验、阶段判定、Hook 安装器与导出转发
  repair.S               # 15 个 x86-64 汇编跳板 (14 a5_* + p1_call)
  alpha5_mod.inc         # MSK v0.5 / v0.5.1 双版本 RVA 与锚点表
  alpha5_host.inc        # 宿主机与 MSK 运行时 Hook 装配
  alpha5_loadout.inc     # 配装、波次权限与部署拦截
  alpha5_player.inc      # 玩家部署界面精英兵解锁
  alpha5_server.inc      # 独立服 bf1bot_panel.shm 共享内存与快捷键线程
  alpha5_sight.inc       # 烟雾遮挡、瞄准平滑与霰弹反应延迟
  test5_*.inc            # 配装规则、花名册/换座/换边、伤害/载具/重生、骑兵逻辑
  elite_kits.inc         # 精英兵元数据与蓝图匹配
  loadout_rules.inc      # 武器/装备禁用、阵营限制与兵种权重
  faction_families.inc   # 阵营武器家族表
  combat_sight.inc       # 烟雾云几何碰撞检测
  vehicle_claims.inc     # 载具分类与 AI 占用配额
  linux/                 # Linux/Proton 兼容层 (XCA / CpuSet EAT / WVT / -dataPath)
  minhook/               # 内嵌 MinHook 源码
panel/
  server.py              # 本地 HTTP 管理服务
  schema.py              # v0.5 / v0.5.1 配置项、中文目录、预设与校验
  config_store.py        # 无损 config.txt / MapList.txt / bf1bot_names.txt 读写与备份
  live_sync.py           # /proc 进程扫描、bf1bot_panel.shm mmap 通信与日志解析
  data/                  # 武器装备中文目录与默认人机代号
  static/                # 前端 SPA (index.html / app.js / styles.css)
```

---

## 致谢

- 上游项目 [bf1_bot-Optimize](https://github.com/siilm/bf1_bot-Optimize) 及 MSK 离线机器人模组作者 `Misaka_Mikoto_01`
- 内嵌 [MinHook](https://github.com/TsudaKageyu/minhook)
