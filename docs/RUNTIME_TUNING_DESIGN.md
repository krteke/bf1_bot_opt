# 运行时武器与角色数值热改架构设计

> 适用仓库：`bf1_bot_opt`（目标宿主 `bf1_no_drm.exe` build `5161504` + MSK Alpha `v0.5` / `v0.5.1`，Linux / Proton 环境）
---

## 1. 目标范围与非目标边界

### 1.1 目标能力
在现有单文件合并代理 DLL（`proxy/dinput8.dll`）与本地 Web 管理面板（`panel/`）基础上，扩展一套**运行时数值热改系统**，覆盖以下 8 类核心数值：
1. **伤害**（步兵/载具伤害、分武器/分对象倍率）
2. **爆炸半径与冲量**（内/外爆炸半径、爆炸伤害、冲击波与物理冲量）
3. **射速**（全自动/连发射速、拉栓间隔）
4. **弹匣与换弹**（弹匣容量、备弹数、换弹时间）
5. **武器过热**（每发热量、散热速率、过热惩罚时间）
6. **后坐力与散布**（垂直/水平后坐力、首枪倍率、各姿态散布）
7. **弹丸初速 / 下坠 / 阻力**（初速、重力、空气阻力、存活时间）
8. **移速 / 跳高**（冲刺/移动速度、跳跃高度/初速，可选按当前手持武器联动）

目标交互与控制维度：
- **按具体武器生效**：支持按具体变体（如 `U_MP18_Factory`）或武器家族（如 `MP18`）独立配置。
- **支持改任意标量/结构体字段**：除常用预设滑块外，预留基于寒霜运行时反射（`TypeInfo`）的通用字段覆写能力。
- **运行时热更改**：面板修改后 1 秒内热生效，无需重启游戏；支持随时一键恢复原版数值。
- **区分真人与人机（可控是否对人机生效）**：支持配置仅强化真人、同步强化人机、或为真人与人机分别设置独立参数。
- **客户端与服务端双端同步**：避免卡弹、弹数回跳、空包弹、弹道与命中判定分离、移动橡皮筋拉回。

### 1.2 支持的运行形态（本期优先）
- ✅ **`UseDedicatedServer=0`（单机 Solo 单进程模式）**：Client 与 Server 运行在同一个 `bf1_no_drm.exe` 进程内。
- ✅ **`UseDedicatedServer=1`（本机双开模式）**：独立服（`ALPHA_SERVER`）与本机联机客户端（`ALPHA_CLIENT`）运行在同一台 Linux 主机上，共享同一游戏目录、`bf1bot_panel.shm` 与配置文件。

### 1.3 明确非目标（Non-Goals）
- ❌ **暂不考虑跨机器联机（多台主机 LAN / 公网）**：本阶段不实现跨主机网络配置推送协议，也不处理未安装本补丁 DLL 的远端客户端。
  - *备忘*：如果未来需要扩展跨机器联机，所有联机客户端均须安装相同版本的 `dinput8.dll`，并由服务端增加一个轻量配置同步通道（例如 HTTP/UDP 推送规则快照与版本号）供远端客户端自动热同步；否则未打补丁的远端客户端仅能安全享受纯服务端权威项（伤害、爆炸判定等），预测类数值（射速/弹匣/移速/弹道）必然不同步。
- ❌ **不做运行时结构性资产修改**：不在运行时动态增删 EBX 数组元素、跨 Bundle 替换 `PointerRef`、或替换网格/贴图/音频资产（此类改动仍应通过 Frosty Editor 静态 `.fbmod` 完成）。

---

## 2. 仓库现有可复用基础与关键缺口

### 2.1 可直接复用的现有基础设施
- **武器 → 抛射物 → 爆炸完整指针链**：`proxy/alpha5_sight.inc` 已验证并打通：
  - `player + 0x1d18` → `ServerSoldierEntity`
  - `soldier + 0x8e0` → `ServerSoldierWeaponsComponent`（vtable `host + 0x2c69858`）
  - `component + 0x7c0..0x7c8` → `ServerSoldierWeapon*` 列表（vtable `host + 0x2c6e6b8`）
  - `weapon + 0x288` → `+ 0x2f0` → `WeaponFiring`（vtable `host + 0x2dfbcc8`）
  - `firing + 0x130` → `WeaponFiringData` → `+ 0x10` → `FiringFunctionData`
  - `FiringFunctionData + 0xe0` → `ProjectileEntityData` → `+ 0xb8` → `ExplosionEntityData`
- **武器资产名解析**：`proxy/elite_kits.inc` 的 `elite_read_name(asset)` 直接从 `asset + 0x10` 读取 EBX 资产路径字符串；`proxy/alpha5_sight.inc` 的 `a5_inventory` 已读取 96 字节物品栏记录及 MSK 的 128 字节人机物品表。
- **真人 vs 人机身份识别**：`proxy/test5_priority.inc` 已稳定区分：
  - Solo 模式：`t5_human` 与 `repair_mod + a5m->data_local_id`
  - 独立服模式：`t5_guests` 列表与 `t5_is_human()` / `t5_owned()`（人机 `player + 0x38` 固定带前缀 `T5_BOT_BASE = 0x4246314400000000`）
- **现有战斗 Hook**：
  - 步兵受击结算：`proxy/alpha5_host.inc` `a5_hit`（`host + 0x1585694`）与 `a5_hp`（`host + 0x15859f1`）
  - 爆炸激活：`proxy/alpha5_host.inc` `a5_host_smoke`（`host + 0xd2e4d9`，`ServerExplosionEntity`）
  - 模拟主循环与 1 秒热重载：`a5_tick`（`host + 0xd566d9`）→ `t5_refresh()`（检查 `ftLastWriteTime`）与 `t5_update_world()`（换图检测 `world != t5_world`）
- **共享内存与面板**：
  - `proxy/alpha5_server.inc` 已维护 4096 字节文件映射 `bf1bot_panel.shm`（当前结构体 `T5Panel` 占用约 `0x828` 字节，尾部仍有近 2 KB 空间可扩展同步版本号与状态）。
  - `panel/data/class_equipment.json` 与 `panel/schema.py` 已有完整武器/装备中文目录。

### 2.2 需要补齐的 4 个核心缺口
1. **客户端进程未接入热改与同步**：`proxy/proxy.c` 第 702–713 行在 `alpha_client == true` 时只处理了精英兵卡片与本地快捷键线程后直接 `return`，未挂载数值同步模块与客户端侧 Hook。
2. **缺少 `TypeInfo` 反射读写与原始值快照**：当前偏移全部硬编码且直接写，缺少按字段名解析、原始值备份/恢复、换图清理机制。
3. **缺少共享 EBX Data 的实体分流机制**：当前没有为“同把枪只改真人、不改人机”提供 Shadow Copy 或实体级 Hook。
4. **缺少结构化调参配置文件**：现有 `config.txt` 为扁平 INI，不适合表达「具体武器 × 任意字段 × 真人/人机」的嵌套规则，需要独立配置文件（如 `bf1bot_tuning.json` 或结构化文本）配合原子写入。

---

## 3. 核心架构设计

### 3.1 按具体武器 + 改任意字段（运行时 `TypeInfo` 反射）
- **武器识别与匹配**：
  - 规则键支持两种粒度：**精确变体名**（如 `U_MP18_Factory`）与**武器家族目录名**（如 `MP18`，复用 `proxy/loadout_rules.inc` 中 `path_in_list` 的解析思路），精确变体优先级高于家族规则，全局默认规则兜底。
  - **共享子资产提醒**：每把枪一般有独立 `WeaponFiringData` / `GunSwayData`，但少数同口径武器共享 `BulletEntityData` 或通用 `ExplosionEntityData`；直接改共享子资产会连带影响共用该资产的武器，文档与面板需标明或在需要隔离时走克隆/Hook。
- **任意字段反射解析**：
  - BF1 的 `bf1_no_drm.exe` 内存保留完整寒霜 `fb::TypeInfo` / `ClassInfo` / `FieldInfo` 反射元数据。
  - 任意 `DataContainer` 实例调用虚表第 0 项 `GetType()` 即可获得 `ClassInfo*`，沿 `m_super` 与 `m_fieldInfos` 按 Frosty 原始字段名（支持点路径，如 `PrimaryFire.FireLogic.RateOfFire`、`PrimaryFire.Ammo.MagazineCapacity`、`Gravity`、`BlastRadius`）自动解析精确偏移与类型。
  - 仅允许对安全值类型写入：`Float32`、`Int32`、`UInt32`、`Boolean`、`Enum`、`Vec2`/`Vec3`/`Vec4` 及内联值结构体；拒绝运行时修改指针/数组长度。
- **原始值自动备份与瞬间无损还原（已于 Phase 1 实装）**：
  - 维护固定容量开放寻址快照表 `T5SnapEntry[4096]`（`proxy/tuning_reflect.inc`），以内存地址 `addr` 为键。
  - **首次修改自动留底**：在当前地图生命周期内，任意 `(addr, size)` 第一次被热改前，先读取并永久锁存其原始字节 `orig[8]`；后续无论倍率如何多次调整（如先 `×1.5` 再改 `×2.0`），`t5_snap_read_orig()` 始终基于**真实原版字节**计算新值，彻底杜绝连乘漂移。
  - **删规则 / 点「一键还原」瞬间无损恢复**：每次配置变更（删除某条武器/字段规则、关闭总开关、或点击面板「一键无损还原原版」）时，双端均先执行 `t5_snap_restore_all()` 将所有 `dirty` 槽位以原子存储（`__atomic_store_n`）无损回写原版字节，再仅对仍保留的生效规则做新一轮覆写。
  - **换图零悬空清理**：每次服务端 `t5_update_world`（`world != t5_world`）或客户端 `t5_client_sync_thread`（`ClientGameContext+0x30` 关卡指针变化）检测到换图/重开，立即调用 `t5_snap_world_reset()` 清空快照表与武器注册表而不触碰已卸载的 Partition 内存。

### 3.2 真人 vs 人机分流策略（控制是否对人机强化）

在寒霜引擎中，手持同一把枪的真人和人机默认指向**同一份共享 EBX Data 内存对象**，因此必须根据“用户是否勾选同时强化人机”以及属性所属层级采用**三种分流策略组合**：

| 策略 | 机制 | 真人/人机独立控制 | 适用范围与约束 |
| --- | --- | --- | --- |
| **策略 A：原地修改共享 EBX Data** | 直接修改内存中共享的 `DataContainer` 字段 | ❌ 人机同枪同步生效 | 仅用于“**同时对人机生效**”开关打开，或明确属于全局规则的场景。实现最简、零克隆风险。 |
| **策略 B：事件/行为 Hook 层拦截** | 在伤害、爆炸、弹丸生成、物理计算处根据 `player` 身份动态覆盖/缩放参数 | ✅ **100% 精准隔离**（可分别设真人倍率与人机倍率） | **首选稳态路线**：伤害、爆炸半径/冲量、弹丸初速/重力、移速/跳高。完全不改变共享对象指针，不破坏网络表。 |
| **策略 C：Shadow Copy（浅拷贝分流）** | 为目标武器分配 `HumanClone`（必要时另配 `BotClone`），仅将对应玩家的 `WeaponFiring` / `GunSway` 指针重绑定到副本 | ✅ **精准隔离 + 支持几乎任意字段** | 射速、弹匣、过热、后坐力/散布的最优雅解法，运行态额外开销为 0。<br>**硬约束**：① 换图或组件销毁前必须把指针还原回原 Data，并避免引擎析构路径误释放克隆块；② **禁止克隆参与网络幽灵（Ghost）或注册表索引的资产**（如 `UnlockAsset`，以及独立服下的 `BulletEntityData` / `ExplosionEntityData`）。 |

> **人机特性提示**：人机开火还受 MSK 内部 AI 扳机与点射状态机（以及本仓库 `a5_fire_at` 的 `AimErrorBoost` / 停火间隔）影响；即使开启“对人机同步强化射速”，半自动武器受 AI 扣扳机节拍限制可能无法吃满理论射速，全自动武器效果最直接。

### 3.3 双端同步机制（Solo + 本机双开 `UseDedicatedServer=1`）

#### 模式 A：`UseDedicatedServer=0`（单机 Solo 单进程）
- 服务端模拟与本地客户端预测在同一进程中。
- 若采用 **策略 A（原地改共享 Data）**：Client 与 Server 天然读同一份对象，自动双端同步。
- 若采用 **策略 B / C（真人与人机隔离）**：必须对本地玩家的 **`Server*`（权威端）** 与 **`Client*`（预测端）** 同时绑定相同的副本指针或应用完全一致的倍率（`ClientWeaponFiring` + `ServerWeaponFiring`、`ClientSoldierEntity` + `ServerSoldierEntity`），否则会出现卡壳、弹数回跳、曳光弹与命中判定分离、移动拉回。

#### 模式 B：`UseDedicatedServer=1`（本机双开：独立服 + 本机客户端）
- **通信拓扑**：
  1. `panel/` 原子写入游戏目录下的调参配置文件（例如 `bf1bot_tuning.json`）。
  2. `ALPHA_SERVER` 在 `t5_refresh` 中监测配置文件 `mtime` 变更，重新加载规则、应用服务端侧改动，并在 `bf1bot_panel.shm` 中原子递增 **`tuning_version`**（同时可附带简单的规则校验和 / 启用掩码）。
  3. 解除 `proxy/proxy.c:702-713` 对 `alpha_client` 的早退限制，为 `ALPHA_CLIENT` 挂接轻量客户端同步模块（同样映射 `bf1bot_panel.shm` 并轮询 `tuning_version` 或配置文件 `mtime`）。
  4. `ALPHA_CLIENT` 一旦发现 `tuning_version` 变化，立即读取同一份配置文件，对客户端本地的共享 EBX Data / 本地玩家 `ClientWeaponFiring` / `ClientSoldierEntity` 应用完全一致的规则。
- **分工边界**：
  - **纯服务端权威项**（伤害、爆炸伤害/杀伤半径/物理冲量）：仅 `ALPHA_SERVER` 执行即可，客户端无需额外 Hook。
  - **双端预测项**（射速、弹匣、过热、后坐力/散布、弹丸初速/下坠、移速/跳高）：`ALPHA_SERVER` 与 `ALPHA_CLIENT` 同步应用同一版本规则，保证 1 秒内双端对齐。

---

## 4. 8 类目标数值逐项实现规格

| 数值类别 | 寒霜核心对象与典型字段 | 双端同步要求 | 真人 / 人机分流方案 | 运行时热改生效时机与注意事项 |
| --- | --- | --- | --- | --- |
| **1. 伤害** | `a5_hit` (`DamageInfo+0x88`)；载具需补载具血量组件或通用受击 Hook | **纯服务端** | 策略 B：在 `a5_hit` 读取命中武器资产并按 `attacker` 身份分流 | **立即生效**；注意现有 `a5_hit` 仅覆盖步兵受击，反载具伤害需补载具侧 Hook |
| **2. 爆炸半径与冲量** | `VeniceExplosionEntityData` (`BlastRadius`, `InnerBlastRadius`, `BlastDamage`, `BlastImpulse`, `ShockwaveRadius`)；`ServerExplosionEntity` (`a5_host_smoke`) | **主要服务端**（`CameraShockwaveRadius` 等震屏在客户端） | 策略 B：在 `ServerExplosionEntity` 激活/计算路径按 `source` 查射手身份动态覆写 | **下次爆炸生效**；注意视觉火球大小由 `MaterialPair`/FX 决定，放大 `BlastRadius` 不会自动等比放大火球特效 |
| **3. 射速** | `FiringFunctionData.FireLogic` (`RateOfFire`, `RateOfFireForBurst`, `BoltActionTime`, `ClientFireRateMultiplier`) | **必须双端同步** | 策略 C：`WeaponFiringData` 浅拷贝分流（不隔离时可用策略 A） | **下一发子弹立即生效** |
| **4. 弹匣与换弹** | `FiringFunctionData.Ammo` (`MagazineCapacity`, `NumberOfMagazines`, `AutoReplenishMagazine`)；`FireLogic.ReloadTime` | **必须双端同步** | 策略 C：`WeaponFiringData` 浅拷贝分流 | 改上限默认需**换弹/切枪/重生**刷新当前弹数；若要立刻生效，顺手同步写 `WeaponFiring` 当前 `m_projectilesLoaded` |
| **5. 武器过热** | `FiringFunctionData.OverHeat` (`HeatPerBullet`, `HeatDropPerSecond`, `OverHeatPenaltyTime`, `OverHeatThreshold`) | **必须双端同步** | 策略 C：`WeaponFiringData` 浅拷贝分流 | **下一发 / 下一帧散热立即生效** |
| **6. 后坐力与散布** | `GunSwayData` (`FirstShotRecoilMultiplier`, `RecoilAmplitudeMax`, `RecoilHorizontalMin/Max`, 姿态散布增减速率) | **必须双端同步**（否则准星位置与服务端弹着点偏离） | 策略 C：`GunSwayData` 浅拷贝分流；人机还可叠加仓库现有 `AimErrorPercent` + `AimErrorBoost` | **立即生效**（部分姿态缓存字段切枪/切姿态后完全刷新） |
| **7. 弹丸初速 / 下坠 / 阻力** | `FiringFunctionData.Shot.InitialSpeed`；`BulletEntityData` (`Gravity`, `Drag`, `TimeToLive`) | **必须双端同步** | 策略 B（推荐）：在**弹丸发射创建（Spawn）**处按射手身份覆盖该弹丸初速/重力/阻力，避免独立服下克隆 `BulletEntityData` 破坏网络表；全局模式可用策略 A | **下一发射出的弹丸立即生效**；原地改共享 `BulletEntityData` 需留意同口径武器联动 |
| **8. 移速 / 跳高** | `SoldierPhysicsData` / `CharacterPhysicsData` / 物理移动与跳跃计算点 | **必须严格双端同步**（不同步必严重拉回） | 策略 B：按玩家缓存移速/跳高倍率（可随 `a5_held(soldier)` 切枪动态刷新），双端物理计算点 O(1) 乘倍率；或策略 C 隔离副本 | **下一物理帧立即生效**；本质是角色级属性，所有普通步兵共享原 `SoldierPhysicsData`，原地改会让全图人机一起飞天 |

---

## 5. 性能与延迟硬性规范（防止掉 Tick 与锁抖动）

> **网络延迟说明**：所有 Hook 均在进程内同步执行，**不会增加任何额外网络 RTT（Ping）**；唯一的卡顿风险来自**模拟线程单帧 CPU 耗时上升**或**多线程 JobSystem 锁竞争**。

### 5.1 为什么禁止把现有 `t5_owned` / `t5_is_human` 直接放进高频 Hook
1. **`spot_read` / `spot_ptr` / `spot_int` 底层每次都调用 `ReadProcessMemory`**：
   - 在 Linux / Proton (Wine) 下每次 `ReadProcessMemory` 是一次系统调用（约 **1–5 μs**），比直接内存解引用（**1–3 ns**）慢上千倍。
   - 现有 `t5_owned(player)` 一次调用触发 3 次 `ReadProcessMemory`；独立服的 `t5_is_human()` 还会加 `SRWLOCK` 读锁、线性扫 `t5_guests` 并触发 3–4 次 `ReadProcessMemory`。
2. **不同 Hook 的频率量级差异巨大（64 人 / 60Hz）**：
   - 伤害（~20–200 次/s）、爆炸（~1–20 次/s）、弹丸生成（~100–500 次/s）属低频路径；
   - 步兵移动物理（~3,840 次/s）和飞行中弹丸每帧步进（~10,000–30,000 次/s）属高频热路径——若在高频路径内调 `spot_read` + `SRWLOCK`，单核 CPU 占用会飙到 10%–30% 并造成明显 Tick 抖动。

### 5.2 实施阶段必须遵守的 4 条热路径性能准则
1. **边界化设计，严禁 Hook 弹丸每帧飞行步进**：
   - 射速/弹匣/过热/后坐力走 Shadow Copy，只在切枪/重生/改配置时换一次指针，**运行态开销严格为 0 ns**。
   - 弹丸初速/重力/阻力只在 **Projectile Spawn**（发射创建那一刻）写入一次，飞行全程由引擎原生代码执行。
   - 移速/跳高只在低频边界（切枪 / `a5_tick` / 改配置）算好每个玩家的最终倍率写入无锁缓存，物理计算点只做一次 O(1) 乘法。
2. **热路径禁止 `spot_read`（`ReadProcessMemory`），改用直接内存读**：
   - 在引擎同步回调的存活实体指针上，判定真人 vs 人机只用指令级判断（~2 ns，0 syscall，0 锁）：
     - Solo：`player == t5_human`
     - 通用 / 独立服：`(*(const uint64_t *)(player + 0x38) & ~255ULL) != T5_BOT_BASE`
3. **热路径禁止 `_stricmp` 字符串比对与 `SRWLOCK` 锁**：
   - 武器路径字符串匹配只在武器资产首次出现或配置热重载时执行一次，预编译为固定大小开放寻址指针哈希表（`weapon_asset_ptr -> const WeaponRule*`），配置更新采用 RCU 风格双缓冲原子切指针。
   - 热路径查规则 = 1 次指针哈希 + 1–2 次指针相等比较（~5–10 ns，完全无锁，多线程安全）。
4. **全局原子位掩码 Fast-Path Bypass**：
   - 维护原子掩码 `g_tuning_active_mask`（按伤害/爆炸/武器/弹道/移动分位）；某类功能未配置非默认规则时，Hook 入口一行 `if (!(mask & BIT)) return orig(...)` 直接短路放行。
5. **性能验收红线**：
   - 复用仓库现有的 `test5 perf roster` 遥测指标（`avg_us`、`peak_us`、`callback_max_ms`、`callback_over_50ms`），64 人满编 60Hz 激战场景下不得引入新增 `callback_over_50ms` 尖峰。

---

## 6. 配置文件与面板集成草案

建议不要把按武器细分的复杂规则塞进扁平的 `config.txt`，而是新增同目录独立文件 **`bf1bot_tuning.json`**（或极简结构化 INI/KV 以便 C 端零依赖解析，如 `bf1bot_tuning.cfg`）：
- **规则层级**：
  - `enabled`：总开关
  - `global`：全局默认倍率与移动参数（移速/跳高倍率、全局射速/弹匣/后坐力/过热等）
  - `weapons[]`：按武器规则列表，每条包含：
    - `target`：武器 ID（变体名如 `U_MP18_Factory` 或家族名如 `MP18`）
    - `apply_to`：`human_only`（仅真人） / `bot_only`（仅人机） / `both`（真人与人机相同） / `split`（真人与人机分别填数值）
    - `presets`：常用预设项（`damage_mult`、`rof_mult`、`mag_mult`、`reload_mult`、`recoil_mult`、`spread_mult`、`overheat_mult`、`speed_mult`、`gravity_mult`、`blast_radius_mult`、`blast_impulse_mult`）
    - `fields`：高级任意字段覆写列表（`{ "target_obj": "WeaponFiringData|GunSwayData|BulletEntityData|ExplosionEntityData", "path": "PrimaryFire.FireLogic.RateOfFire", "op": "set|mul", "value": ... }`）
- **面板与 `shm` 联动**：
  - `panel/config_store.py` 使用 `atomic_write_bytes` 写入规则文件并支持自动备份回滚。
  - `T5Panel`（`bf1bot_panel.shm`）尾部新增 `DWORD tuning_version; DWORD tuning_flags;`（保持 4096 字节上限不变，兼容现有 `HEADER_STRUCT` / `TAIL_STRUCT` 偏移）。

---

## 7. 分阶段实施路线图

### Phase 1：基础底座 + 反射 + 双端同步打通（✅ 已用 Zig 0.17.1 实装）
1. ✅ 在 `bf1_no_drm.exe (5161504)` 中验证了 `DataContainer::GetType()` 与 `ClassInfo/ValueTypeInfo/FieldInfoData` 内存布局，在 `proxy/src/gameplay/tuning_reflect.zig` 落地了只读反射路径解析（支持 `Class*` 指针跳转、`ValueType` 嵌套、`Vec2/Vec3/Vec4` 分量与安全标量写入）、**首次写入自动备份原值快照表（4096 槽位）**、**删除规则/一键还原瞬间无损回写原值**以及**换图零悬空重置**。
2. ✅ 在 `shared/shm.zig` 扩展 `bf1bot_panel.shm` 尾部（`0x828` 起新增 `tuning_version` / `tuning_flags` / `tuning_applied` / `tuning_snapshots` / `tuning_weapons`，带编译期 `@offsetOf` 断言与 `<= 4096` 检查）并在 `shared/protocol.zig` 统一维护 17 通道范围与枚举；解除 `proxy/src/main.zig` 对 `alpha_client` 的早退限制，在 `proxy/src/gameplay/tuning.zig` 接入 `a5_client_weapon` Hook（`0x13c9d30`）与 `clientSyncThread` 同步线程，跑通 **`UseDedicatedServer=0`（单机 Solo）与 `UseDedicatedServer=1`（本机双开）** 的 `bf1bot_tuning.cfg` 1 秒内双端热同步。
3. ✅ 增强 `a5Hit`（`proxy/src/gameplay/rules.zig` 接入无锁双缓冲 RCU `RuleMap` 指针哈希 + 优先读 `DamageInfo+0xb8` / 回退 `a5_held` 武器识别）与 `ServerExplosionEntity`（`a5_host_smoke` `0xd2e4d9` 捕获 `owner_weak` 与 `unlock_asset`，并在 `0xd2e697` 包裹 `ServerExplosionEntity::detonate` `0xd31df0`，用栈上 224 字节对齐副本临时缩放半径/伤害/冲量），实现**按具体武器 + 真人/人机 100% 独立隔离**的伤害与爆炸热改。
4. ✅ 开放全局/单武器 EBX 预设（射速、弹匣、换弹 `ReloadInfoArray`、过热、后坐力、散布、初速 `InitialSpeed`、重力、阻力）及任意 `TypeInfo` 字段热改；在原生 Zig 面板新增 `panel/src/tuning_store.zig`、扩展 `panel/src/live_sync.zig` 与 `panel/src/main.zig`（`/api/tuning/save`、`/api/tuning/reset` 及备份回滚联动），并在 `panel/static/` 集成「数值热改」标签页。

> **Phase 1 已知边界（留待 Phase 2/3）**：
> - 伤害与爆炸（半径/伤害/冲量）在 Phase 1 已支持真人与人机 100% 独立控制；
> - 射速/弹匣/换弹/过热/后坐力/散布/弹道/任意 `TypeInfo` 字段在 Phase 1 走共享 EBX Data（自动备份原值，可瞬间无损还原），对持有同款武器的真人与人机同步生效；按人机隔离将在 Phase 2 Shadow Copy 落地；
> - 载具受击独立 Hook 与角色移速/跳高、弹丸 Spawn 隔离将在 Phase 2/3 接入。

### Phase 2：武器类参数的「真人 vs 人机」完全隔离
1. 实现 `WeaponFiringData` / `FiringFunctionData` / `GunSwayData` 的 **Shadow Copy 管理器**（绑定生命周期、换图自动还原指针与释放、防止引擎误释放）。
2. 在 Solo（同时绑定本地玩家 `Client*` 与 `Server*`）和本机双开独立服（`ALPHA_SERVER` 对真人实体、`ALPHA_CLIENT` 对本地玩家同步绑定副本）中落地：**射速、弹匣、换弹、过热、后坐力/散布** 的真人与人机独立控制。
3. 补全 `MagazineCapacity` 热改时的 `m_projectilesLoaded` 同步逻辑。

### Phase 3：弹道与角色移动物理分流
1. 逆向并验证 `bf1_no_drm.exe (5161504)` 中：
   - 弹丸发射创建（Projectile Spawn）Hook 点：按射手身份双端覆盖初速、重力、阻力（不克隆 `BulletEntityData`）。
   - 步兵移动与跳跃参数读取/计算点：按玩家无锁缓存表双端同步乘倍率，支持“手持特定武器附带移速加成”与“仅真人加速/高跳”。
2. 在 64 人满编 60Hz 独立服本机双开 + Solo 下做长时换图与 `test5 perf roster` 压测，确认零崩溃、零拉回、零 `callback_over_50ms` 回归。

---

## 8. 逆向核对记录（针对 `bf1_no_drm.exe` 5161504）

> 完整详细的 RVA、虚表、字节校验锚点、寒霜 `TypeInfo` 标志位编码与各 EBX 结构体逐字段偏移已单独整理至 [BF1_5161504_OFFSETS.md](BF1_5161504_OFFSETS.md)，后续 Phase 2/3 开发可直接查阅。

Phase 1 已核对并实装的 RVA / 结构偏移（均已加入启动期 `spot_bytes` 字节校验）：
1. ✅ **`fb::TypeInfo` / `ClassInfo` / `ValueTypeInfo` / `FieldInfoData`**：
   - `TypeInfo+0x00 = m_infoData`；`ClassInfo::ctor` 位于 `0x348e20`（`+0x18 = m_super`）。
   - `TypeInfoData`：`+0x00 = m_name`，`+0x08 = m_flags`（`kind = (m_flags >> 4) & 0x1f`：`2=ValueType`, `3=Class`, `4=Array`, `7=CString`, `8=Enum`, `10=Boolean`, `11..18=Int/Uint8..64`, `19=Float32`, `20=Float64`），`+0x0a = m_totalSize`，`+0x1a = m_fieldCount`；`ClassInfoData` 在 `+0x20 = m_super`、`+0x30 = m_fields`；`ValueTypeInfoData` 在 `+0x28 = m_fields`；`FieldInfoData` 步长 `0x18`（`+0x00 name`, `+0x08 flags`, `+0x0a offset`, `+0x10 TypeInfo*`）。
   - 关键 EBX 偏移确认：`WeaponEntityData+0x90 = WeaponFiringData*`；`SoldierWeaponData+0x180 = DamageGiverName`、`+0x1d0 = SoldierWeaponBlueprint*`；`WeaponFiringData+0x10 = FiringFunctionData*`、`+0x38 = GunSwayData*`；`FiringFunctionData+0x80 = Shot`（`InitialSpeed` 在 `+0xa0`，`ProjectileData` 在 `+0xe0`）、`+0x1c0 = FireLogic`（`ReloadInfoArray` 在 `+0x250`，元素步长 `0x30`，`ReloadTime +0x18` / `ReloadTimeBulletsLeft +0x1c` / `PostReloadDelay +0x20`）。
2. ✅ **`DamageInfo` 与 `a5_hit`**：`DamageInfo`（`0xc6` 字节）中 `+0x88 = amount`，`+0xb0 = DamageGiverInfo*`（`+0x08` 经 `0xd31750` 解 `WeakPtr<ServerPlayer>`），`+0xb8 = UnlockAsset*`（另辅以 `attacker+0x1d18` → `a5_held` → `+0x30 SoldierWeaponData*` 双键 O(1) 哈希兜底）。*(待 Phase 2/3：载具血量组件受击函数 RVA)*
3. ✅ **`ServerExplosionEntity`**：`trigger` 位于 `0xd2e480`（`a5_host_smoke` 挂点 `0xd2e4d9` 处 `rdi=entity`, `rsi=source`, `r9=WeakPtr<ServerPlayer>*`, `rcx=UnlockAsset*`），全二进制唯一调用 `ServerExplosionEntity::detonate`（`0xd31df0`）的位置为 `0xd2e697`；`ExplosionEntityData`（`entity+0x28`，含子类 `VeniceExplosionEntityData` 总长 `0xe0`）字段：`+0x9c InnerBlastRadius`、`+0xa0 BlastDamage`、`+0xa4 BlastRadius`、`+0xa8 BlastImpulse`、`+0xac ShockwaveDamage`、`+0xb0 ShockwaveRadius`、`+0xb4 ShockwaveImpulse`。
4. ✅ **客户端上下文与武器构造**：`ClientGameContext` 单例位于 `host + 0x37f4758`（`+0x30` 关卡指针用于客户端换图检测，`+0x68 ClientPlayerManager`）；`ClientSoldierEntity+0x698 = ClientSoldierWeaponsComponent*`（vtable `0x2c72958`）；`ClientSoldierWeapon::ctor` 位于 `0x13c9cd0`（`0x13c9d30` 写 vtable `0x2c72710` 时 `rbx=ClientSoldierWeapon*`, `rsi=SoldierWeaponData*`）。

后续 Phase 2/3 待核对项：
5. 弹丸发射（`Server/ClientProjectile` Spawn）以及 `WeaponFiring::m_projectilesLoaded` 的准确偏移（用于 Phase 2 弹匣热改即时刷新与 Phase 3 弹道隔离）。
6. `Server/ClientSoldierPhysicsComponent` 读取最大移速、冲刺倍率、跳跃初速的精确函数 RVA 或 `SoldierPhysicsData` 绑定指针偏移，以及载具受击血量组件 Hook RVA。
