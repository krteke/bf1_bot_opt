# 运行时武器与角色数值热改架构设计

> **适用仓库**：`bf1_bot_opt`（Linux / Proton，`bf1_no_drm.exe` build `5161504` + MSK Alpha `v0.5` / `v0.5.1`，Zig 0.17+ + Svelte 5 管理面板）
> **底层偏移参考**：完整 Frostbite `TypeInfo`、EBX 子类结构与 Hook RVA 见 [BF1_5161504_OFFSETS.md](BF1_5161504_OFFSETS.md)。

---

## 1. 目标范围与非目标边界

### 1.1 目标能力
在单文件合并代理 DLL（`zig-out/bin/dinput8.dll`）与原生 Linux 管理面板（`zig-out/bin/bf1-panel`）上提供**运行时数值热改系统**，覆盖 9 类核心数值（管理面板拆分「角色与生存」与「武器数值工作台」两个顶级导航页）：
1. **伤害**（步兵受击 + 载具/战马受击分武器/分对象倍率，仅缩放正数伤害不触碰维修值）
2. **爆炸半径与冲量**（内/外爆炸半径、爆炸伤害、冲击波与物理冲量）
3. **射速**（全自动/连发射速、拉栓间隔）
4. **弹匣与换弹**（弹匣容量、备弹数、换弹时间 `ReloadInfoArray`）
5. **武器过热**（每发热量、散热速率、过热冷却延迟与惩罚时间）
6. **后坐力与散布**（垂直/水平后坐力、首枪倍率、各姿态散布及 `GunSwayData` 曲线数组）
7. **弹丸初速 / 下坠 / 阻力与特殊武器专属参数**（初速、重力、阻力真人/人机双端全隔离，以及存活时长、火焰喷射/残火/灼烧、近炸半径、信号枪侦察半径、炸药布设上限与遥控距离、双弹匣/双模式修饰器等）
8. **角色移速 / 冲刺 / 跳高**（`CharacterPhysicsEntity` 双端无锁隔离 + 可选手持武器联动）
9. **角色生存与血量上限**（真人/人机独立锁血无敌、免疫撞墙/摔落伤害、全局承伤倍率、血量上限倍率及客户端 HUD 血条同步）

### 1.2 支持的运行形态与非目标
- ✅ **`UseDedicatedServer=0`（单机 Solo 单进程）**：Client 与 Server 在同一 `bf1_no_drm.exe` 进程内，通过 `a5_client_weapon` + 服务端扫描统一热同步。
- ✅ **`UseDedicatedServer=1`（本机双开）**：独立服（`ALPHA_SERVER`）与本机联机客户端（`ALPHA_CLIENT`）共享同一游戏目录、`bf1bot_panel.shm` 与 `bf1bot_tuning.cfg`，1 秒内自动同步。
- ❌ **非目标**：跨主机联机远程规则推送（远端未安装本 DLL 的客户端无法同步预测项）；运行时结构性资产修改（增删 EBX 数组元素、跨 Bundle 替换网格/贴图/音频等仍应使用 Frosty `.fbmod`）。

---

## 2. 已实装核心架构（Phase 1 + Phase A/B + Phase 2 + Phase 3 全隔离与物理分流）

### 2.1 共享协议与配置文件（`shared/protocol.zig` + `bf1bot_tuning.cfg` v3）
- 配置文件为游戏目录下独立纯文本 **`bf1bot_tuning.cfg`**（由 `panel/src/tuning_store.zig` 原子写入并联动自动备份回滚；由 `proxy/src/gameplay/tuning.zig` 零分配解析，**完全向下兼容 v1 20 列与 v2 26 列旧配置**）。
- **17 条主通道 + 9 条 Bot 独立隔离通道 + 8 条 Phase 3 全局通道 + 8 条角色生存通道 + 单武器移速联动**：
  - 8 条真人/人机隔离战斗通道（`dmg_h/b`, `br_h/b`, `bd_h/b`, `bi_h/b`）；
  - 9 条 **Phase 2 + Phase 3 真人/人机完全隔离**武器与弹道通道（`rof`, `mag`, `reload`, `overheat`, `recoil`, `spread`, `speed`, `grav`, `drag`，配合 `apply_to = both / human_only / bot_only / split`、v3 29 列 `rof_b..drag_b` 及全局 `global.weapon_apply_to` / `global.*_mult_bot`）；
  - 8 条 **Phase 3 全局通道**（`global.vehicle_damage_{human,bot}`、`global.move_speed_{human,bot}`、`global.sprint_speed_{human,bot}`、`global.jump_height_{human,bot}`）；
  - 8 条 **角色生存通道**（`global.god_mode_{human,bot}`、`global.no_fall_damage_{human,bot}`、`global.damage_taken_{human,bot}`、`global.max_health_{human,bot}`）；
  - 可选单武器移速联动行 `mobility|target|move_h|move_b|sprint_h|sprint_b|jump_h|jump_b`（最多 64 条，按与 `weapon|` 相同的匹配优先级叠加至当前手持武器）。
- **武器匹配优先级**：精确变体名（自动归一化 `U_` 前缀，使客户端 `SoldierWeaponBlueprint` 名与服务端 `UnlockAsset` 名对齐）> 武器家族目录名 > 通配符 `*` > 全局默认。
- **11 个 `TypeInfo` 反射根对象（`TuningRoot`）**：
  - `WeaponFiringData`、`FiringFunctionData`、`GunSwayData`、`BulletEntityData`（别名 `ProjectileEntityData`）、`ExplosionEntityData`（别名 `VeniceExplosionEntityData`）、`SoldierWeaponData`
  - `CustomWeaponData`（别名 `CustomWeaponType`，对应 `SoldierWeaponData+0x98`）
  - `SecondaryProjectileData`（对应 `FiringFunctionData+0xE8`）
  - `AltFiringFunctionData`（由 `WeaponFiringDataModifier.WeaponFiring` 解析的副模式 `FiringFunctionData*`）
  - `AltProjectileData`（由 `WeaponProjectileModifier.ProjectileData` 或 `AltFiringFunctionData+0xE0` 解析的副模式抛射物，回退 `SecondaryProjectileData`）
  - `WeaponModifier`（别名 `WeaponModifierBase`，遍历当前武器挂载的全部 `WeaponModifierData[].Modifiers[]` 实例并匹配字段）

### 2.2 `TypeInfo` 运行时反射与瞬间无损还原（`proxy/src/gameplay/tuning/reflect.zig`）
- 任意 `DataContainer` 调用 `vtable[0]()` (`GetType()`) 获取动态 `ClassInfo*`，沿 `m_super` 与 `m_fields` 解析最长 12 层点号路径（支持内联 `ValueType`、`Class*` 指针动态跳转、`Vec2`/`Vec3`/`Vec4` 分量），拒绝写入数组或指针长度字段。
- **固定容量开放寻址原值快照表（`SnapshotStore`，4096 槽位）**：
  - 首次改写任意 `(addr, size)` 前永久锁存其真实原版字节 `orig[8]`，后续所有乘法计算均基于原版字节，杜绝连乘漂移。
  - 删除规则、关闭总开关或点击「一键无损还原原版」时，双端先执行 `restoreAllLive()` 原子回写原版字节再重放剩余规则；换图（`world != t5_world` 或客户端 `ClientGameContext+0x30` 变化）立即 `resetWorld()` 清空缓存而不触碰已卸载分区。

### 2.3 双模式修饰器、克隆武器与局内自省导出
- **双弹匣 / 双模式遍历**（`proxy/src/gameplay/tuning.zig:discoverWeaponSubObjects`）：自动沿 `SoldierWeaponData+0x190 WeaponModifierData[]`（步长 `0x18`，`+0x10 Modifiers[]`）发现所有 `WeaponModifierBase*` 子类并缓存 `alt_wfd` / `alt_ffd` / `alt_sway` / `alt_proj` / `alt_expl` 及 `alt_mods[16]`。常规 EBX 倍率（射速/弹匣/换弹/散布/初速/重力/阻力）会自动联动主模式与副模式，同时支持用 `WeaponModifier` / `AltProjectileData` / `AltFiringFunctionData` 独立微调副模式。
- **克隆武器全槽位发现**（`proxy/src/gameplay/sight.zig:inventory`）：除扫描玩家物品栏外，额外遍历 `ServerSoldierWeaponsComponent+0x7C0..0x7C8` 的全部实时 `ServerSoldierWeapon*`（最多 64 槽位），覆盖 `AddCloneWeaponToSlot` 生成的克隆槽位。
- **局内武器自省导出（`bf1bot_weapons_live.json` → `GET /api/weapons/live`）**：
  - 服务端/Solo 进程在武器注册或换图时节流（1.5 秒）原子写出 `<game_dir>/bf1bot_weapons_live.json`（使用 `.bss` 缓冲，零栈开销，`MoveFileExW` 原子替换）。
  - 包含每把已加载武器的 `id`、`family`、`path`、动态类名（`proj_type` / `custom_type` / `alt_proj_type`）、`clone` 槽位与修饰器计数、**共享弹丸/爆炸资产计数（`shared_proj` / `shared_expl`）**、能力标签 `caps` 以及通过快照表读取的**真实原版基线值 `orig`**。
  - 面板 `GET /api/live` 返回 `weapons_live_mtime`，前端仅在文件更新时拉取 `/api/weapons/live`，自动展示「本局已加载 ✓」、共享资产警示、实时 **`原版值 → 调后值`** 换算，并按 `caps` 动态补全未知/DLC/Mod 武器的有效参数组。

### 2.4 前端 11 类武器原型映射（`panel/ui/src/lib/weaponProfiles.ts`）
| 原型 ID | 适用武器示例 | 自动展示的专属反射参数 |
| --- | --- | --- |
| `flamethrower` | Wex 喷火器（或任意 `FlameProjectileEntityData`） | `TimeToLive`（射程）、`ImpactFlame.ExclusiveRadius`、`ImpactFlame.TimeToLive`、`ImpactFlame.DamageOverTime.AoERadius/AoEDuration/DoTTickDamage`、`CustomWeaponData.FlameProbeInterval` |
| `dual_mode` | 波顿 LMR、刘将军、M1903 实验（或任意 `caps.has_alt`） | 主/副模式自动联动 + `WeaponModifier` (`RateOfFire` / `MagazineCapacity` / `AltBoltActionTime`) + `AltProjectileData` (`StartDamage` / `Gravity`) |
| `ballistic_bolt` | 栓动步枪、坦克猎手 M1918 | `FireLogic.BoltAction.BoltActionTime`；坦克猎手额外提供 `SupportIsRequiredForShooting=0`（免架枪）与 `InstantHit=1` |
| `ballistic_shotgun` | 各类霰弹枪 / 锯短霰弹 | `Shot.NumberOfBulletsPerShell`（单发鹿弹数） |
| `ballistic_overheat` | 支援兵轻机枪、哨兵 MG 08/15 | `OverHeat.HeatDropPerSecond`、`OverHeat.OverHeatDropDelay` |
| `explosive_launcher` | AT/防空火箭炮、马提尼榴弹、步枪榴弹、弩、迫击炮 | 爆炸 3 通道 + `VehicleDetonationRadius`（防空近炸）+ `SupportIsRequiredForShooting=0` + `Ammo.AutoReplenishDelay` |
| `grenade_flare` | 手榴弹、信号枪 | `TimeToLive`、`CollisionSpeedMultiplier`、`FlareRange`（信号枪侦察半径） |
| `deployable_pack` | 炸药、反坦克地雷、磁铁雷、绊雷 | `MaxCount`（同时布设上限）、`CustomWeaponData.Range`（炸药遥控距离） |
| `melee` | 战壕奇兵棒等近战武器 | `CustomWeaponType.KillingBlowImpulse`（击飞冲量） |
| `gadget_utility` | 医疗箱/弹药箱、针筒、扳手、潜望镜等 | `SupplyData.{Healing,Ammo}.{Radius,SupplyIncSpeed}`、`DefibActionCooldownTime`、`RechargeSpeed`、`TimeObjectIsSpotted`/`Range` |
| `ballistic_std` | 冲锋枪、半自动步枪、手枪、维拉·佩罗萨 | `DeployTime`、`DamageFalloffStartDistance`、`DamageFalloffEndDistance` |

### 2.5 Phase 2：Shadow Copy 真人/人机隔离与运行态即时刷新（`proxy/src/gameplay/tuning/shadow.zig`）
- **零侵入式 Shadow Copy 池**：
  - 当某把武器在真人与人机侧存在参数差异（`human_only` / `bot_only` / `split`，含 `WeaponFiringData` / `FiringFunctionData` / `GunSwayData` 反射字段规则）时，原版 EBX 对象保持纯净不改，按需从懒分配的 `VirtualAlloc` 池（最多 96 把武器 × 2 侧 = 192 个 `ShadowBundle`）克隆 `WeaponFiringData`、`FiringFunctionData`、`GunSwayData` 及其 3 个前缀计数数组（`ReloadInfoArray`、`GunSwayData.Dispersion`、`GunSwayData.Recoil`）。
  - 克隆体 `m_refCnt` 写入高哨兵值 `0x10000000` 防止意外 `Release()`；经反汇编实证 `~WeaponFiring` (`0x1ad88d0`) 与 `~GunSway` (`0x1417b00`) 均不释放数据指针；网络幽灵 `ProjectileEntityData` / `ExplosionEntityData` 绝不克隆，保持指向原版资产。
  - 更新已绑定副本时经由临时 `scratch_bundle` 重定位内部指针后再覆写，避免并发读取线程观测到撕裂指针；修改副本走 `patchPathDirect` / `patchFloatAddrDirect`，不消耗全局 32768 槽位的 `SnapshotStore`。
  - 当规则为 `both` 且无分流需求时自动回退到零拷贝原地快照修改，实现 0 额外内存与指针绑定开销。
- **双端实例绑定（Solo + `UseDedicatedServer=1` 本机双开 + LAN 客户端）**：
  - **服务端**（`sight.zig:inventory`）：遍历每个真人与人机的 `ServerSoldierWeapon`（`+0x288 -> +0x2F0`），按 `bot < 0` 绑定对应侧 `ShadowBundle`（或纯净原版）。
  - **客户端**（`tuning.zig:clientFrameTick` + `syncLocalClientWeapons`）：所有非 `-server` 进程（包括 `UseDedicatedServer=1` 下最初以 Solo 身份启动、随后连入本地独立服并停止本地 `a5Tick` 的主游戏窗口进程，以及显式 `-Client.ServerIp` LAN 客户端）均在 `Main::updateClient` 尾部（`0x2f14fe`，通过 `p1_call` 挂钩、节流 250ms）直接在**客户端主线程**运行同步（零后台线程、无跨线程 UAF，且原生通过 `0x140b44930` 的主线程 TID 校验，避免外部线程调用 `getLocalClientPlayer` 触发 `0x140b44280` 递归栈溢出）。当检测到本地 `a5Tick` 静默超过 1.5s 时自动接管为客户端同步模式：监听 `bf1bot_panel.shm::tuning_version` 与 `bf1bot_tuning.cfg` 变更、检测 `ClientGameContext+0x30` 换图，并通过 `getLocalClientPlayer() -> WeakPtr(+0x1D28) -> ClientSoldierWeaponsComponent(+0x698) -> +0x8A8..+0x8B0` 绑定本地玩家的 `m_predictedFiring (+0x4A48)`、`m_correctedFiring (+0x4A50)` 与 `ReplicatedFiring->GunSway (+0x4A38 -> +0x1D8)`，确保后坐力、散布、换弹、射速与 Shadow Copy 在客户端 100% 同步生效。
  - 每个 `WeaponFiring*` 绑定时原子更新 `+0x130` (`WeaponFiringData*`)、`+0x138` (`AmmoConfigData*`) 与 `GunSway` 的 `+0x08`/`+0x110`，并同步刷新 `WeaponFiring` 构造期缓存的射速间隔（`+0x1F4`/`+0x1F8`）、补给延迟（`+0x1D0`）与过热参数（`+0x2A4..+0x2B8`）。
- **当前弹匣与备弹即时刷新**：
  - 当 `MagazineCapacity` / `NumberOfMagazines` 相对上次绑定值发生变化时，按比例即时刷新 `WeaponFiring+0x220` (`m_projectilesLoaded`) 与 `+0x224` (`m_projectilesInMagazines`)：扩容时满弹匣保留 `+1` 上膛弹、半弹匣按比例放大，缩容或还原原版时自动截断回上限，负值无限备弹保持不变；容量未变时绝不误补已射出子弹。
- **换图与关闭安全**：
  - 禁用或清空规则时先校验每个追踪 `WeaponFiring*` 虚表存活再原子还原回原版指针与原版缓存值；换图 `worldReset()` 时清空逻辑表而不触碰已卸载地图的旧指针，且保留 `VirtualAlloc` 池页不 `VirtualFree` 以杜绝异步析构 UAF。

### 2.6 Phase 3：载具/战马受击伤害、弹丸 Spawn 全弹道隔离与角色移动/跳跃物理分流
- **载具与战马受击伤害隔离（`a5_vehicle_dmg` + `a5_horse_dmg`）**：
  - 拦截 `ServerVehicleHealthComponent::onDamage`（`0xd375b4`，覆盖唯一子类 `ServerBFVehicleHealthComponent` 全部坦克/飞机/舰船/巨兽/固定炮）与 `ServerHorseHealthComponent::onDamage`（`0x15f4c1b`，覆盖战马）。
  - 仅对玩家发起的正数伤害按 `武器伤害倍率(side) × 全局载具受击倍率(side)` 缩放，**绝不触碰负数维修值或无攻击者碰撞伤害**；热路径复用双缓冲无锁 `rule_maps[2]`（内嵌 `veh_dmg_h` / `veh_dmg_b`）且经 `ActiveBit.VEHICLE_DMG` 原子短路放行。
- **弹丸初速 / 重力 / 阻力双端全隔离（`ShadowBulletPool` + `a5_server_proj_launch` + `a5_client_bullet_init`）**：
  - **初速 `speed`**：已升级纳入 `ShadowEbxMults`，直接隔离于 Phase 2 `ShadowBundle.ffd`（`Shot.InitialSpeed +0xA0`），0 ns 运行态开销。
  - **重力 `grav` (`+0x140`) 与阻力 `drag` (`+0x144`)**：按需隔离（`isBallisticsSplit()` 为真时才分配，否则回退零拷贝原地 `SnapshotStore` 修改）。克隆体存放于持久化 `VirtualAlloc` 池 `ShadowBulletPool`（96 × 2 个 `ShadowBulletBundle`，`m_refCnt = 0x10000000`，保留原版 `ExplosionEntityData*` 等一切内部指针，**绝不替换网络幽灵 `FiringFunctionData+0xE0`**，换图不 `VirtualFree`）。
  - 仅在单颗子弹生成边界绑定 `[bullet+0x30]` 与内嵌 `BulletPhysicsBase+0x10`（服务端 `ServerProjectileEntity::launch 0x1ad3be6` 校验 `ServerBulletEntity` 虚表 `0x2df9bc0` 并按 `unlock ^ orig_proj` 优先查表；客户端 `ClientBulletEntity::init 0x1b01f82` 校验 `0x2e001e0` 并按 `WeakPtr +0x2e0` 与主线程缓存 `local_client_player` 区分真人/人机）。**每帧弹道飞行 0 Hook / 0 ns 开销**。
- **角色移动速度 / 冲刺 / 跳跃高度双端无锁隔离（`a5_char_physics_mult`）**：
  - 统一挂接 `CharacterPhysicsEntity::update` 倍率拷贝点 **`0xec7d32`**（13 字节，覆盖 Server 与 Client），直接乘在原生 `Input.{move, sprint, jump}`（`rbp+0x58..+0x60`）之上，**100% 保留刺刀冲锋、开镜减速、泥地与状态触发器等原生倍率叠加**，双端预测零拉回。
  - 服务端（`sight.inventory` → `syncServerSoldierMobility`）与客户端（`syncLocalClientWeapons` → `syncClientSoldierMobility`，经 `ClientSoldierWeaponsComponent+0x900 -> +0x08` 读取当前手持槽位）在低频边界通过 `Soldier+0x80` 4 级纯指针解链取得 `CharacterPhysicsEntity*`，将全局与手持武器联动倍率写入双缓冲无锁 RCU `mobility_maps[2]`（热路径 0 `ReadProcessMemory`、0 锁）。
- **角色生存、防撞墙摔伤与血量上限双端同步（零新增 Hook）**：
  - **锁血 / 免撞墙摔伤 / 全局承伤倍率**（`hooks.zig:survivalDamageMult` + `rules.zig:t5Damage`）：全部复用现有 `a5_host_hit`（`0x1585694`）并从无锁 RCU `RuleSnapshot.survival` 读取配置（0 锁、0 `ReadProcessMemory`）。始终优先放行 `DamageInfo+0xA4 & 0x08`（菜单“重新部署/自杀”与出界处决）；`no_fall_damage` 通过 **`*(u32*)(DamageGiverInfo+0x60) == 4 && (attacker == 0 || attacker == victim_player)`** 精准隔离高速撞墙与高处摔落，不误屏蔽枪弹、爆炸或敌方载具碾压；同时修正了独立服 `rules.t5Damage` 原先跳过无攻击者/自伤碰撞事件的分支。
  - **血量上限倍率与 HUD 同步**（`maps.zig:resolveHealthTarget` + `client_sync.zig:syncServerSoldierHealth` / `syncClientSoldierHealth`）：服务端在低频边界 `sight.inventory` 读取 `ServerSoldierHealthComponent`（`Soldier+0x210`，虚表 `0x2cc65b0`）并按各自原版 `base_max` 缩放 `+0x24 m_maxHealth`、经虚表 `vt[32] setHealth (0x1580ea0)` 写保比新血量并触发网络幽灵复制（严禁对 `cur_hp <= 0` 已死亡士兵写血量，自然回血与医疗箱自动回满至新上限）；客户端在 `syncLocalClientWeapons` 遍历 `ClientSoldierEntity+0x38` 组件表定位 `BFClientSoldierHealthComponent`（虚表 `0x2d29f20`）同步 `+0x24` 使 HUD 血条比例对齐；归 `1.0` 或关闭总开关时自动无损恢复原版上限。

---

## 3. 真人 vs 人机分流策略与 9 类数值规格

在寒霜引擎中，手持同一把枪的真人和人机默认指向同一份共享 EBX Data，因此组合三种策略：

| 策略 | 机制 | 真人/人机隔离 | 现状与适用范围 |
| --- | --- | --- | --- |
| **策略 A：原地修改共享 EBX Data** | 经快照表备份后直接原子写 `DataContainer` 字段 | ❌ 同枪真人和人机同步生效 | **已实装**：`both` 同步模式下的武器与弹道倍率、特殊武器 `BulletEntityData`/`CustomWeaponData`/`WeaponModifier` 反射字段 |
| **策略 B：事件/行为 Hook 拦截** | 在伤害、爆炸、弹丸 Spawn、物理倍率拷贝处按实体身份动态缩放或绑定 | ✅ **100% 精准隔离** | **已实装（Phase 1 + Phase 3）**：步兵伤害（`a5Hit`）、载具/战马受击（`a5_vehicle_dmg`/`a5_horse_dmg`）、爆炸（`detonateExec` 224B 栈上副本）、弹丸双端 Spawn（`a5_server_proj_launch`/`a5_client_bullet_init`）、角色移速/冲刺/跳高（`a5_char_physics_mult`） |
| **策略 C：Shadow Copy 浅拷贝分流** | 为真人/人机按需分配 `ShadowBundle`（WFD/FFD/GunSway）与 `ShadowBulletBundle`（BulletEntityData）并在低频/Spawn 边界绑定 | ✅ **100% 精准隔离 + 运行态 0 ns 开销** | **已实装（Phase 2 + Phase 3）**：全部 9 项武器/弹道通道（射速、弹匣+即时刷新、换弹、过热、后坐力、散布、初速、重力、阻力）及 WFD/FFD/GunSway 反射字段；严禁克隆网络幽灵 `UnlockAsset` / `ExplosionEntityData` 或替换 `FiringFunctionData+0xE0` |

---

## 4. 热路径性能硬性规范（防止掉 Tick 与锁抖动）

1. **边界化设计，严禁 Hook 弹丸每帧飞行步进**：EBX/Shadow 修改运行态开销为 0 ns；伤害与爆炸仅在命中/起爆触发；弹道分流仅在 Spawn/Init 点执行一次；移速仅在低频边界算好倍率并由 `0xec7d32` 查表乘 3 个浮点。
2. **热路径禁止 `ReadProcessMemory`（`mem.spot*`）**：在引擎同步回调的存活实体指针上，使用直接内存读判定真人 vs 人机（`fastIsHuman`：Solo 比对 `priority.t5_human`，独立服比对 `*(u64*)(player+0x38)` 与 `T5_BOT_BASE`；客户端比对 `cached_local_client_player` 与 `ClientPlayer+0x1dd1 & 4`）。
3. **热路径禁止字符串比对与 `SRWLOCK`**：使用双缓冲无锁 RCU 指针哈希表 `rule_maps[2]`、`bullet_maps[2]`、`mobility_maps[2]` + 全局原子位掩码 `active_mask` 入口短路放行。
4. **验收红线**：64 人 60Hz 激战场景下，复用日志 `test5 perf roster` 监控 `avg_us` / `peak_us` / `callback_max_ms` / `callback_over_50ms`，不得引入新增超 50ms 尖峰。

---

## 5. 实施进度与后续验证

### 已完成
- **✅ Phase 1（基础底座 + 反射 + 双端同步）**：`tuning/reflect.zig` 反射与 32768 槽位原值快照表、`shared/shm.zig` 尾部扩展（`0x828` 起）、`a5Hit` 与 `ServerExplosionEntity::detonate` 真人/人机隔离、`a5_client_weapon` + `Main::updateClient` 主线程帧同步、`bf1bot_tuning.cfg` 原子存储与回滚。
- **✅ Phase A + Phase B（现代化前端 + 特殊武器深度扩展）**：Svelte 5 + Tailwind CSS v4 面板与 11 类武器分型工作台、`WeaponModifierData[]` 双模式遍历与 `CloneWeapon` 全槽位注册、11 个 `TuningRoot` 根对象、`bf1bot_weapons_live.json` + `GET /api/weapons/live` 局内自省（原版值 → 调后值预览 + 共享资产警示）。
- **✅ Phase 2（武器性能「真人 vs 人机」完全隔离 + 运行态即时刷新）**：`tuning/shadow.zig` Shadow Copy 管理器（克隆 `WeaponFiringData`/`FiringFunctionData`/`GunSwayData` 与 3 个前缀数组，双端绑定 `ServerSoldierWeapon` 与本地 `ClientSoldierWeapon`）、支持 `both / human_only / bot_only / split` 的 `bf1bot_tuning.cfg` 与面板双栏控制、`WeaponFiring` 缓存射速/过热/补给参数及 `m_projectilesLoaded`/`m_projectilesInMagazines` 即时刷新。
- **✅ Phase 3（载具/战马受击、弹丸 Spawn 全弹道隔离、角色物理与生存系统）**：5 处零冲突 Hook（`a5_vehicle_dmg` / `a5_horse_dmg` / `a5_server_proj_launch` / `a5_client_bullet_init` / `a5_char_physics_mult`）、`ShadowBulletPool` 持久化弹道克隆池、双端无锁 RCU `bullet_maps[2]` 与 `mobility_maps[2]`、零新增 Hook 角色生存与血量上限同步（锁血/免撞墙摔伤/全局承伤/血量上限+客户端 HUD 同步）、`bf1bot_tuning.cfg` v3（29 列 + 全局物理与生存通道 + `mobility|` 单武器联动，向下兼容 v1/v2）、SHM `HAS_PHASE3` / `HAS_SURVIVAL` 状态标志，以及拆分为独立顶级页「角色与生存」与纯武器向「武器数值工作台」的 Svelte 5 前端界面。

### 实机回归建议
- 在 64 人满编 60Hz 独立服双开（`UseDedicatedServer=1`）与单机 Solo（`UseDedicatedServer=0`）下连续换图实测：验证载具受击 vs 维修分离、真人零重力/高初速与人机原版弹道隔离、全局与手持武器移速/冲刺/跳高零拉回，以及 `test5 perf roster` 无新增超 50ms 尖峰。
