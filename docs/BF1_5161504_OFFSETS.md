# BF1 (`bf1_no_drm.exe` build `5161504`) 逆向偏移与 Frostbite `TypeInfo` 参考手册

> **目标宿主**：`bf1_no_drm.exe`（Battlefield 1 build `5161504`）
> **ImageBase**：`0x140000000`（下文中未注明绝对地址者均为相对 `host` 基址的 **RVA**）
> **SHA-256**：`9191665b7e8221e9ffd759a5474ab75f68d5e421c8ad3f7a03b574e92cee3373`
> **用途**：供运行时补丁开发及后续 Phase 2 / Phase 3 逆向直接查阅，避免重复反汇编核对。

---

## 1. Frostbite 运行时反射（`fb::TypeInfo` / `ClassInfo` / `FieldInfoData`）

### 1.1 `DataContainer` → `ClassInfo*` 入口
- 任意 `DataContainer` 派生实例的虚表第 0 项（`vtable[0]`）即为 `GetType()`。
- 典型实现为 8 字节桩函数：`48 8d 05 <disp32> c3`（`lea rax, [rip + disp32]; ret`），返回静态 `fb::ClassInfo*` 地址（运行期位于 `.bss` / `.data`，由 C++ 静态构造器调用 `ClassInfo::ctor` 初始化）。
  - 例：`a5_player_vtable`（`0x2d8f838`）的 `vtable[0] = 0x2916570` → `ClassInfo` `0x3ef6c50`。
- `ClassInfo::ctor` 位于 RVA **`0x348e20`**（内部调用 `TypeInfo` 基类构造 `0x2fde50` 和注册 `0x369e40`）。

### 1.2 `fb::TypeInfo` / `fb::ClassInfo` 运行时内存布局
| 偏移 | 类型 | 字段 | 说明 |
| --- | --- | --- | --- |
| `+0x00` | `TypeInfoData*` | `m_infoData` | 指向 `.data` 中的静态元数据（名、标志、大小、字段表） |
| `+0x08` | `TypeInfo*` | `m_next` | 全局类型链表指针 |
| `+0x10` | `uint16_t` | `m_runtimeId` | 运行时类型 ID（用于 `IsKindOf` 区间比较） |
| `+0x12` | `uint16_t` | `m_flags` | 运行时标志位（`ClassInfo::ctor` 中若基类为 `0x3dc2ae0` 会置 bit0） |
| `+0x18` | `ClassInfo*` | `m_super` | 仅 `ClassInfo`：父类的 `ClassInfo*`（拷贝自 `infoData+0x20`） |
| `+0x28` | `uint16_t` | `m_runtimeId` / 子类区间起点 | 引擎大量 `IsKindOf` 检查：`movzx edx, word ptr [rax+0x28]` 与目标 `ClassInfo+0x28..+0x2a` 比较 |

### 1.3 `fb::TypeInfoData` 静态元数据布局（`infoData = *(Addr*)typeInfo`）
| 偏移 | 类型 | 字段 | 适用种类 |
| --- | --- | --- | --- |
| `+0x00` | `const char*` | `m_name` | 全部（如 `"WeaponFiringData"`, `"Float32"`） |
| `+0x08` | `uint16_t` | `m_flags` | 全部；**基础类型码 `kind = (m_flags >> 4) & 0x1f`** |
| `+0x0a` | `uint16_t` | `m_totalSize` | 全部（对象/结构体字节总长） |
| `+0x10` | `ModuleInfo*` | `m_module` | 全部 |
| `+0x18` | `uint8_t` / `uint16_t` | `m_alignment` | 全部 |
| `+0x1a` | `uint16_t` | `m_fieldCount` | `Class` / `ValueType` / `Enum` |
| `+0x20` | `ClassInfo*` / `FieldInfoData*` | `m_super`（`Class`） / `m_fields`（`Enum`） | `Class` 存父类 `ClassInfo*`；`Enum` 存枚举项表 |
| `+0x28` | `void*` / `FieldInfoData*` | `m_createFun`（`Class`） / `m_fields`（`ValueType`） | **`ValueType` 字段数组在 `+0x28`** |
| `+0x30` | `FieldInfoData*` | `m_fields` | **`Class` 字段数组在 `+0x30`** |

### 1.4 `fb::FieldInfoData` 布局（数组步长 **`0x18`** = 24 字节）
| 偏移 | 类型 | 字段 | 说明 |
| --- | --- | --- | --- |
| `+0x00` | `const char*` | `m_name` | 字段名（与 Frosty Editor 中一致） |
| `+0x08` | `uint16_t` | `m_flags` | 数组字段带 bit `0x0040`（常见 `0x0048`），标量/内联结构体为 `0x0000` |
| `+0x0a` | `uint16_t` | `m_fieldOffset` | 相对所属 `Class` / `ValueType` 起始地址的字节偏移 |
| `+0x10` | `TypeInfo*` | `m_fieldTypePtr` | 标量/内联 `ValueType`/数组指向运行期 `TypeInfo*`；**部分 `Class*` 指针字段（如 `PrimaryFire`、`WeaponSway`、`CustomWeaponType`、`Sound`）在静态文件中为 `NULL`**，解析路径时可直接解引用对象指针并调用目标对象的 `vtable[0]()`（`GetType()`）拿到精确动态子类 `ClassInfo*` |

### 1.5 已验证 `m_flags` 与 `kind = (m_flags >> 4) & 0x1f` 编码表
| 类型 | `InfoData` RVA | `m_flags` | `kind` | `m_totalSize` |
| --- | --- | --- | --- | --- |
| `ValueType`（如 `FireLogicData`、`Vec2`） | `0x3f36618` / `0x3dc2488` | `0x0029` / `0xd029` | **`2`** | 视结构体而定 |
| `Class`（如 `WeaponFiringData`） | `0x3f36ad8` | `0x0035` | **`3`** | 视类而定 |
| `Array` | — | 字段 `m_flags & 0x40` | **`4`** | `8`（指针，元素数在 `*(u32*)(ptr - 4)`） |
| `CString` | `0x3dc21a0` | `0x407d` | **`7`** | `8` |
| `Enum`（如 `FireLogicType`） | `0x3f357c0` | `0xc089` | **`8`** | `4` |
| `Boolean` | `0x3dc2240` | `0xc0ad` | **`10`** | `1` |
| `Int8` | `0x3dc2200` | `0xc0bd` | **`11`** | `1` |
| `Uint8` | `0x3dc21c0` | `0xc0cd` | **`12`** | `1` |
| `Int16` | `0x3dc2180` | `0xc0dd` | **`13`** | `2` |
| `Uint16` | `0x3dc2140` | `0xc0ed` | **`14`** | `2` |
| `Int32` | `0x3dc2100` | `0xc0fd` | **`15`** | `4` |
| `Uint32` | `0x3dc20e0` | `0xc10d` | **`16`** | `4` |
| `Int64` | `0x3dc20c0` | `0xc11d` | **`17`** | `8` |
| `Uint64` | `0x3dc20a0` | `0xc12d` | **`18`** | `8` |
| `Float32`（`TypeInfo` 在 `0x3dc2688`） | `0x3dc2080` | `0xc13d` | **`19`** | `4` |
| `Float64` | `0x3dc2060` | `0xc14d` | **`20`** | `8` |

> **数学结构体提示**：`Vec2`/`Vec3`/`Vec4` 为内联值类型，分量 `x/y/z/w` 连续排列在 `+0x00/+0x04/+0x08/+0x0c`（`Float32`），若 `FieldInfoData` 未列出分量字段，可按 `TypeInfoData->m_name` 兜底映射。

---

## 2. 武器、弹道、爆炸与特殊武器 EBX 数据结构偏移（从 PE 静态 `InfoData` 实证）

### 2.1 `SoldierWeaponUnlockAsset`（`InfoData 0x3e8f438`，`size=0x110`）与 `UnlockAssetBase`（`0x3e4f360`，`size=0x58`）
- `+0x10`: `Asset.Name`（`const char*`，如 `"Gameplay/Weapons/SMGs/MP18/U_MP18_Factory"`）
- `+0x20`: `DebugUnlockId`
- `+0x28`: `Identifier`
- `+0xc8`: `NonStreamedBlueprint`（`SoldierWeaponBlueprint*` → `+0x40` 为 `Object`，即 `SoldierWeaponData*`）
- `+0xe0`: `UnlockToApplyToCloneWeapon`（克隆武器附加解锁）
- `+0xe8`: `AddCloneWeaponToSlot`（是否向武器组件额外追加克隆武器槽位）

### 2.2 `WeaponEntityData`（`0x3e8f9e8`，`size=0xb0`）→ `SoldierWeaponData`（`0x3e8fb00`，`size=0x230`）
- `+0x80`: `WeaponClass`
- `+0x88`: `WeaponStates`
- `+0x90`: **`WeaponFiring`**（`WeaponFiringData*`）
- `+0x98`: **`CustomWeaponType`**（`WeaponData*`，喷火器/近战/遥控炸药/针筒/扳手/潜望镜等子类入口）
- `+0x180`: `DamageGiverName`（`const char*`）
- `+0x190`: **`WeaponModifierData`**（动态数组，元素步长 **`0x18`**，见 §2.8）
- `+0x1d0`: **`SoldierWeaponBlueprint`**（`SoldierWeaponBlueprint*` → `+0x10` 为蓝图 EBX 路径，如 `"Gameplay/Weapons/SMGs/MP18/MP18_Factory"`）
- `+0x1d8`: `PersistenceId`
- `+0x1f8`: `SwitchToCloneWeaponOnInput`（`Boolean`）
- `+0x210`: `SwitchToCloneWhenOutOfAmmo`（`Boolean`）
- `+0x220`: **`SupportIsRequiredForShooting`**（`Boolean`，坦克猎手/AT 火箭炮架枪限制）
- `+0x221`: `SupportIsRequiredForZooming`（`Boolean`）
- `+0x222`: `CopyCloneWeaponAmmo`（`Boolean`）
- `+0x223`: `CopyCloneWeaponMags`（`Boolean`）
- *(载具武器组件 `WeaponComponentData` 的 `WeaponFiringData*` 位于 `+0xd0`，见 `0x1adb693`)*

### 2.3 `WeaponFiringData`（`0x3f36ad8`，`size=0x60`）
- `+0x10`: **`PrimaryFire`**（`FiringFunctionData*`）
- `+0x18`: `DeployTime`（`Float32`）
- `+0x1c`: `ReactivateCooldownTime`（`Float32`）
- `+0x38`: **`WeaponSway`**（`GunSwayData*`）
- `+0x57`: `ReloadWholeMags`（`Boolean`）
- `+0x58`: `AbortReloadOnSprint`（`Boolean`）

### 2.4 `FiringFunctionData`（`0x3f36f38`，`size=0x2c0`）
- `+0x10`: `WeaponDispersion`（内联）
- `+0x80`: **`Shot`**（`ShotConfigData`，`0x3f36498`，`size=0xa0`）
  - `+0x80 + 0x00 = +0x80`: `InitialPosition`（`Vec3`）
  - `+0x80 + 0x10 = +0x90`: `InitialDirection`（`Vec3`）
  - `+0x80 + 0x20 = +0xa0`: **`InitialSpeed`**（`Vec3`，`x/y/z` 位于 `+0xa0/+0xa4/+0xa8`）
  - `+0x80 + 0x58 = +0xd8`: `MuzzleExplosion`
  - `+0x80 + 0x60 = +0xe0`: **`ProjectileData`**（`ProjectileEntityData*` 及其 14 个子类）
  - `+0x80 + 0x68 = +0xe8`: **`SecondaryProjectileData`**（`ProjectileEntityData*` 副弹丸指针）
  - `+0x80 + 0x84 = +0x104`: **`NumberOfBulletsPerShell`**（`Int32`，霰弹单发弹丸/鹿弹数）
  - `+0x80 + 0x88 = +0x108`: `NumberOfBulletsPerShot`（`Int32`）
  - `+0x80 + 0x8c = +0x10c`: `NumberOfBulletsPerBurst`（`Int32`）
- `+0x120`: **`OverHeat`**（`OverHeatData`，`0x3f36708`，`size=0x70`）
  - `+0x120 + 0x50 = +0x170`: **`HeatPerBullet`**（`Float32`）
  - `+0x120 + 0x54 = +0x174`: **`HeatDropPerSecond`**（`Float32`）
  - `+0x120 + 0x58 = +0x178`: `OverHeatDropDelay`（`Float32`）
  - `+0x120 + 0x5c = +0x17c`: **`OverHeatPenaltyTime`**（`Float32`）
  - `+0x120 + 0x60 = +0x180`: `OverHeatThreshold`（`Float32`）
- `+0x1c0`: **`FireLogic`**（`FireLogicData`，`0x3f36618`，`size=0xa8`）
  - `+0x1c0 + 0x1c = +0x1dc`: `BoltAction`（`BoltActionData`，`size=0x14`：`+0x00 BoltActionDelay`, `+0x04 BoltActionTime`）
  - `+0x1c0 + 0x30 = +0x1f0`: `Recoil`（`RecoilData`，`size=0x24`）
  - `+0x1c0 + 0x64 = +0x224`: **`RateOfFire`**（`Float32`）
  - `+0x1c0 + 0x68 = +0x228`: **`RateOfFireForBurst`**（`Float32`）
  - `+0x1c0 + 0x6c = +0x22c`: `BurstsPerMinute`（`Float32`）
  - `+0x1c0 + 0x70 = +0x230`: `ClientFireRateMultiplier`（`Float32`）
  - `+0x1c0 + 0x80 = +0x240`: `FireLogicType`（`Enum`，`0x3f357c0`）
  - `+0x1c0 + 0x90 = +0x250`: **`ReloadInfoArray`**（动态数组指针，`count = *(uint32_t*)(arr - 4)`；元素 `ReloadInfo` 步长 **`0x30`**：`+0x10 ReloadDelay`, `+0x14 BridgeDelay`, **`+0x18 ReloadTime`**, **`+0x1c ReloadTimeBulletsLeft`**, `+0x20 PostReloadDelay`）
- `+0x268`: **`Ammo`**（`AmmoConfigData`，`0x3f365b8`，`size=0x50`）
  - `+0x268 + 0x00 = +0x268`: **`MagazineCapacity`**（`Int32`）
  - `+0x268 + 0x04 = +0x26c`: **`NumberOfMagazines`**（`Int32`）
  - `+0x268 + 0x08 = +0x270`: `StripperClipSize`（`Int32`）
  - `+0x268 + 0x18 = +0x280`: `AutoReplenishDelay`（`Float32`）
  - `+0x268 + 0x49 = +0x2b1`: `AutoReplenishMagazine`（`Boolean`）
- `+0x2bc`: `UsePrimaryAmmo`（`Boolean`），`+0x2bd`: `UnlimitedAmmoForAI`（`Boolean`）

### 2.5 `GunSwayData`（`0x3e8fd30`，`size=0x3f0`）
- **运行时实际消费路径（经 `0x1413bf800` 与 `0x1413c4997` 反汇编实证）**：引擎运行时**直接读取平坦数组 `Dispersion[]` (`+0x10`) 与 `Recoil[]` (`+0x18`)** 以及压制修正数组（`+0x28` / `+0x30`），不读取编辑器内联 `Stand`/`Crouch`/`Prone` 结构体；`FirstShot*Multiplier` 是在 `Dispersion[]`/`Recoil[]` 基础值上相乘，缩放数组本身时**不得重复缩放** `FirstShot*Multiplier`（否则首枪变为 `mult²`）。
- `+0x10`: **`Dispersion`** 数组（`GunSwayDispersionData`，步长 `0x18`，索引 `(stance*2 + isZoomed)*4 + moveState`，共 24 项：`[0]` 站立腰射静止、`[4]` 站立开镜静止；字段 `+0x00 MinAngle`, `+0x04 MaxAngle`, `+0x08 IncreasePerShot`, `+0x0c DecreasePerSecond`, `+0x10 NoFireDecreasePerSecond`, `+0x14 NoFireTimeThreshold`）
- `+0x18`: **`Recoil`** 数组（`GunSwayRecoilData`，步长 `0x18`，索引 `stance*2 + isZoomed`，共 6 项：`[0]` 站立腰射、`[1]` 站立开镜；字段 `+0x00 RecoilAmplitudeMax`, `+0x04 RecoilAmplitudeIncPerShot`, `+0x08 HorizontalRecoilAmplitudeIncPerShotMin`, `+0x0c HorizontalRecoilAmplitudeIncPerShotMax`, `+0x10 HorizontalRecoilAmplitudeMax`, `+0x14 RecoilAmplitudeDecreaseFactor`）
- `+0x28`: `SuppressionDispersionModifiers` 数组（步长 `0x18`），`+0x30`: `SuppressionRecoilModifiers` 数组（步长 `0x14`，5 个浮点，见 `0x1413c4a0e`）
- `+0x38`: `Stand`（`GunSwayStandData`，编辑器编译源）、`+0x128`: `Crouch`、`+0x1b8`: `Prone`
- `+0x3c0`: `ModifierUnlocks` 数组（`GunSwayModifierData*`，运行时以乘法叠加在 `Dispersion[]`/`Recoil[]` 上）
- `+0x3c8`: `ShootingRecoilDecreaseScale`（`Float32`）
- `+0x3cc`: `FirstShotNoZoomDispersionMultiplier`（`Float32`）
- `+0x3d0`: `FirstShotZoomDispersionMultiplier`（`Float32`）
- `+0x3d4`: `FirstShotRecoilMultiplier`（`Float32`）
- `+0x3e0`: `CameraRecoil`（`CameraRecoilData*`：`+0x10 SpringConstant`, `+0x14 SpringDamping`, `+0x18 SpringMinThresholdAngle`）

### 2.6 `ProjectileEntityData` 全量 14 个子类（含火焰/手雷/信号枪/导弹/布设物/补给球）

| 类名 | 大小 | 父类 | 关键可调字段与偏移 |
| --- | --- | --- | --- |
| `ProjectileEntityData` | `0xF0` | `GamePhysicsEntityData` | `+0x90 InitialSpeed` (`f32`), `+0x94 TimeToLive` (`f32`), `+0x98 MaxCount` (`u32`), `+0xB8 Explosion` (`ExplosionEntityData*`), `+0xE0 DetonateOnTimeout` (`bool`) |
| `MeshProjectileEntityData` | `0x130` | `ProjectileEntityData` | `+0xF0 InitialAngularVelocity` (`Vec3`), `+0x128 UnspawnAfterDetonationDelay` (`f32`), `+0x12C IsAttachable` (`bool`) |
| `BulletEntityData` (`0x3f36fa8`) | `0x190` | `MeshProjectileEntityData` | `+0x140 Gravity`, `+0x144 Drag`, `+0x148 ImpactImpulse`, `+0x150 VehicleDetonationRadius`（防空火箭炮近炸半径）, `+0x168 StartDamage`, `+0x16C EndDamage`, `+0x170 DamageFalloffStartDistance`, `+0x174 DamageFalloffEndDistance`, `+0x180 TimeToArmExplosion`, `+0x18D HasVehicleDetonation` (`bool`), `+0x18E InstantHit` (`bool`) |
| `FlameProjectileEntityData` | `0x110` | `ProjectileEntityData` | `+0xF0 Gravity` (`f32`), `+0x100 ImpactFlame` (`AttachableFlameEntityData*`)；**无 `Drag` 字段** |
| `FlameProbeProjectileEntityData` | `0x110` | `FlameProjectileEntityData` | 继承 `FlameProjectileEntityData`（由 `FlameThrowerWeaponData+0x20` 引用） |
| `AttachableFlameEntityData` | `0x120` | `ProjectileEntityData` | `+0x94 TimeToLive`（残火时长）, `+0xF0 ExclusiveRadius`（火焰铺开/互斥半径）, `+0x108 DamageOverTime`（`DamageAreaOverTimeEntityData*`）, `+0x110 AttachToCharacters`, `+0x111 AttachToVehicles`, `+0x112 ExcludeFriendlies` |
| `GhostedProjectileEntityData` | `0x140` | `MeshProjectileEntityData` | 网络同步汇聚基类 |
| `GrenadeEntityData` | `0x180` | `GhostedProjectileEntityData` | `+0x140 Gravity`, `+0x144 CollisionSpeedMultiplier`（弹跳系数）, `+0x148 MinBounceSpeed`, `+0x14C CollisionDamage` |
| `FlareEntityData` | `0x190` | `GrenadeEntityData` | `+0x180 FlareRange`（信号枪侦察半径） |
| `MissileEntityData` | `0x210` | `GhostedProjectileEntityData` | `+0x158 EngineStrength`, `+0x15C MaxSpeed`, `+0x160 EngineTimeToIgnition`, `+0x164 EngineTimeToLive`, `+0x16C TimeToArm`, `+0x17C Drag`, `+0x180 Gravity`, `+0x18C ImpactImpulse`, `+0x190 Damage` |
| `ExplosionPackEntityData` | `0x1E0` | `GhostedProjectileEntityData` | 继承 `+0x98 MaxCount`（最大同时布设数）, `+0x198 VehicleDetonationSampleInterval`, `+0x19C SoldierDetonationSampleInterval`, `+0x1A0 GravityScale`, `+0x1A8 TimeToLiveOnPlayerDeath`, `+0x1AC Health`, `+0x1B4 DefuseRadius` |
| `SupplySphereEntityData` | `0x210` | `ExplosionPackEntityData` | `+0x1E0 SupplyData`（`+0x00 Healing` → `HealingSupplyUnitSphereData*`, `+0x08 Ammo` → `AmmoSupplyUnitSphereData*`） |
| `MedicBagHealingSphereEntityData` | `0x1F0` | `ExplosionPackEntityData` | `+0x1E0 Healer`（`HealingSphereData`：`+0x00 Radius`, `+0x04 HealthIncSpeed`） |
| `VehicleProjectileEntityData` | `0x110` | `ProjectileEntityData` | `+0xF0 Vehicle*`, `+0xF8 EnterDelay`, `+0x104 AutoEnter`（迫击炮等部署型载具武器） |

- **火焰持续伤害内联结构 `DamageAreaOverTimeEntityData`**（`size=0xA0`）：
  - `+0x60 AoERadius` (`f32`), `+0x64 AoEDuration` (`f32`)
  - `+0x68 DamageOverTime`（内联 `DamageOverTimeData` `size=0x28`）：`+0x00 DoTDuration` (`f32`), `+0x04 DoTTickDuration` (`f32`), `+0x08 DoTTickDamage` (`i32`), `+0x0C DoTSuppressionValue` (`f32`), `+0x21 DoTDamageFriendly` (`bool`)
- **补给球基类 `SupplyUnitSphereData`**（`size=0x30`）：
  - `+0x10 Radius` (`f32`), `+0x14 MaxRadius` (`f32`), `+0x1C SupplyIncSpeed` (`f32`), `+0x20 InstantRefill` (`f32`), `+0x24 SupplyPointsRefillSpeed` (`f32`), `+0x28 SupplyPointsCapacity` (`f32`), `+0x2D InfiniteCapacity` (`bool`)

### 2.7 `ExplosionEntityData`（`0x3e3eea8`，`size=0xd0`）→ `VeniceExplosionEntityData`（`0x3ec5828`，`size=0xe0`）
- `+0x9c`: **`InnerBlastRadius`**（`Float32`）
- `+0xa0`: **`BlastDamage`**（`Float32`）
- `+0xa4`: **`BlastRadius`**（`Float32`）
- `+0xa8`: **`BlastImpulse`**（`Float32`）
- `+0xac`: **`ShockwaveDamage`**（`Float32`）
- `+0xb0`: **`ShockwaveRadius`**（`Float32`）
- `+0xb4`: **`ShockwaveImpulse`**（`Float32`）
- `+0xb8`: `ShockwaveTime`（`Float32`）
- `+0xbc`: `CameraShockwaveRadius`（`Float32`）
- `+0xc0`: `SpawnDelay`（`Float32`）
- `+0xc8`: `AllowDamageToOwner`（`Boolean`）
- `+0xcf`: `Enabled`（`Boolean`）

### 2.8 `CustomWeaponType`（`SoldierWeaponData +0x98`）与 `WeaponModifierData[]`（`+0x190`）

#### `CustomWeaponType` 关键子类（均继承 `WeaponData`）
| 类名 | 适用武器 | 关键可调字段与偏移 |
| --- | --- | --- |
| `FlameThrowerWeaponData` | 喷火兵 Wex | `+0x20 ProbeProjectileData` (`FlameProbeProjectileEntityData*`), `+0x28 FlameProbeInterval` (`f32`) |
| `MeleeWeaponData` | 战壕奇兵棒、近战武器 | `+0x40 KillingBlowImpulse` (`f32`), `+0x48 InvalidMeleeAttackZone` (`f32`), `+0x50 Modifier`, `+0x59 UseSphereDamage` (`bool`) |
| `DetonatedWeaponData` | 遥控炸药 (`U_Dynamite`) | `+0x28 Range` (`f32`, 遥控引爆距离), `+0x2C TimeBetweenDetonations` (`f32`), `+0x34 IndividualDetonation` (`bool`) |
| `IndirectFireWeaponData` | 间瞄/迫击炮类 | `+0x20 Dispersion` (`IndirectFireDispersionData`), `+0x3C DelayBeforeAimingCamera` |
| `MortarStrikeWeaponData` | 迫击炮打击类 | `+0x24 MaxStrikeDistance`, `+0x28 StrikeRadius` |
| `SupplySphereWeaponData` | 弹药箱/医疗箱投掷武器 | `+0x20 SupplyData` |
| `MedicBagHealingSphereWeaponData` | 绷带/医疗包武器 | `+0x20 Healer` (`Radius`/`HealthIncSpeed`), `+0x28 HealthPointsRefillSpeed`, `+0x2C HealthPointsPerBag` |
| `DefibrillatorWeaponData` | 医疗针筒 (`U_Syringe`) | `+0x20 AttackTime`, `+0x24 FullHealthTime`, `+0x28 InitialStartHealth`, `+0x30 DefibActionCooldownTime`, `+0x34 DamageMinimumValue`, `+0x38 DamageMaximumValue`, `+0x3C MaxClientBodyDistance` |
| `RepairToolWeaponData` | 维修工具 (`U_Wrench`) | `+0x3D RepairAllPartsTogether` (`bool`, 基类), `+0x40 RechargeSpeed` (`f32`) |
| `MultipleTargetPainterWeaponData` | 战壕潜望镜 | `+0x28 TimeObjectIsSpotted`, `+0x2C Range`, `+0x30 Angle` |

#### `WeaponModifierData[]`（波顿 LMR 燃烧弹匣、刘将军、M1903 实验等双模式修饰器）
- 入口：`SoldierWeaponData +0x190`（`Array<WeaponModifierData>`，元素数在 `*(u32*)(arr - 4)`，步长 **`0x18`**）。
- 每项 `WeaponModifierData`：`+0x00 UnlockAssetGuid`（16 字节）、`+0x10 Modifiers`（`Array<WeaponModifierBase*>`，元素数在 `*(u32*)(arr - 4)`，步长 **`8`**）。
- 常见 `WeaponModifierBase` 子类（运行期均可通过 `GetType()` + `TypeInfo` 反射读写）：
  - `WeaponFiringDataModifier`：`+0x18 WeaponFiring` (`WeaponFiringData*`)
  - `WeaponProjectileModifier`：`+0x18 ProjectileData` (`ProjectileEntityData*`), `+0x28 MaxCount`
  - `WeaponShotModifier`：`+0x50 InitialSpeed` (`Vec3`), `+0x60 NumberOfBulletsPerShell` (`i32`)
  - `WeaponFireLogicModifier`：`+0x18 RateOfFire` (`f32`), `+0x1C RateOfFireForBurst` (`f32`)
  - `WeaponMagazineModifier`：`+0x18 MagazineCapacity` (`i32`), `+0x1C NumberOfMagazines` (`i32`)
  - `WeaponDispersionModifier`：`+0x18 HorizontalModifier` (`f32`), `+0x1C VerticalModifier` (`f32`)
  - `SharedWeaponModifier`：`+0x20 AltReloadInfo`, `+0x50 AltBoltActionTime` (`f32`)

---

## 3. 核心全局单例、虚表与运行时对象链路

### 3.1 服务端（Server）
| 名称 | RVA / 偏移 | 说明 |
| --- | --- | --- |
| `ServerGameContext` 单例指针 | `host + 0x39c62e0` | `+0x30` level link（`level = link - 0xf0`），`+0x68` `ServerPlayerManager*` |
| `ServerLevel` / World 指针 | `host + 0x39c62e8` | 换图检测锚点（`world != t5_world`） |
| `SyncedGameSettings` 单例指针 | `host + 0x37a5e60` | `+0x57` 友伤/预测标志 |
| `ServerPlayerManager` | `ctx + 0x68` | `+0x10` 玩家槽位数，`+0x2c0` `ServerPlayer*` 数组指针 |
| `ServerPlayer` | — | `+0x38` 身份 ID（MSK 人机前缀 `0x4246314400000000`），`+0x11a8` kit/role，`+0x1c34` team，`+0x1d08` slot，`+0x1d18` `ServerSoldierEntity*`，`+0x1d30` seat，`+0x1d38` vehicle |
| 物品栏行数组偏移 | `*(uint32_t*)(host + 0x34a49b0)` | `player + offset + 0x740` 存 `[begin, end]`，每槽 `0x60` 字节，`+0x08` 为 `UnlockAsset*` |
| `ServerSoldierEntity` | vtable `0x2c6c608` | `+0x210` `HealthComponent*`，`+0x288` `ServerPlayer*`，`+0x8e0` `ServerSoldierWeaponsComponent*` |
| `ServerSoldierWeaponsComponent` | vtable `0x2c69858`（`ClassInfo 0x3e86db0`） | `+0x7c0..+0x7c8` `[begin, end]` 为 `ServerSoldierWeapon*` 指针数组（上限 `0x200` 字节 = **64 个槽位**；包含由 `AddCloneWeaponToSlot` 生成、在玩家 `0x60` 物品栏中可能无对应 `asset` 的克隆武器槽位） |
| `ServerSoldierWeapon` | vtable `0x2c6e6b8` | `+0x30` `SoldierWeaponData*`，`+0x288` → `+0x2f0` 为 `WeaponFiring*` |
| `WeaponFiring` | vtable `0x2dfbcc8`（size `0x2d0`，ctor `0x1ad7e20`，`~WeaponFiring 0x1ad88d0`，factory `0x1adb6f0`） | `+0x130` **`WeaponFiringData*`**（非拥有指针，dtor 不释放），`+0x138` **`&PrimaryFire->Ammo`**（`ffd + 0x268`，非拥有），`+0x140` `WeaponModifier`/创建数据（带引用计数），`+0x148` **`GunSway*`**（`vtable 0x2c7c878`），`+0x1D0` 缓存 `AutoReplenishDelay`，**`+0x1F4`** 缓存 `m_fireInterval` (`60.0 / RateOfFire`)，**`+0x1F8`** 缓存 `m_burstFireInterval` (`60.0 / RateOfFireForBurst`)，**`+0x220`** **`i32 m_projectilesLoaded`**（getter `0x1ae6ad0`），**`+0x224`** **`i32 m_projectilesInMagazines`**（getter `0x1ae6bc0`），`+0x248` `i32 m_ammoOverride`（`-1` 未覆写），`+0x278` `WeaponModifier*`（`+0x80` → `WeaponMagazineModifier*`：`+0x18 cap`, `+0x1C mags`），`+0x2A4` 缓存 `HeatPerBullet`，`+0x2AC` 缓存 `HeatDropPerSecond`，`+0x2B0` 缓存 `OverHeatPenaltyTime`，`+0x2B4` 缓存 `OverHeatThreshold`，`+0x2B8` 缓存 `OverHeatDropDelay` |
| `GunSway` | vtable `0x2c7c878`（size `0x1e0`，ctor `0x1415be0`，`~GunSway 0x1417b00` (`vtable[+0xc8]`)，create `0x141fe30`，工厂注册 `0x1ae84b0` 表 `0x3adee58`） | **`+0x08`** **`GunSwayData*`**（非拥有指针，dtor 不释放），**`+0x110`** 内嵌子对象首成员 **`GunSwayData*`**（ctor `0x13be240`，同样非拥有指针） |
| `ServerWeaponFiring` | vtable `0x2dff798`（调用 `0x1ad7d10` 于 `0x1af2738`） | 内嵌 `WeaponFiring` 于 `+0x58` |

### 3.2 客户端（Client，用于 `UseDedicatedServer=1` 双开同步与 Solo）
| 名称 | RVA / 偏移 | 说明 |
| --- | --- | --- |
| `ClientGameContext` 单例指针 | `host + 0x37f4758` | `+0x30` level link（客户端换图检测，`getLevel` 函数在 `0xb3f640`：`link - 0xc8`），`+0x68` `ClientPlayerManager*` |
| `getLocalClientPlayer()` | `host + 0x6e3d60` | 零参辅助函数（前 8 字节 `\x40\x57\x48\x83\xec\x30\x48\xc7`），内部调 `0xb3eb30` + `ClientPlayerManager::getLocalPlayer(0)` (`0xb7ebf0`)；**严禁从外部 `CreateThread` 线程调用**：消息监听器 `0xb44930` 校验 `GetCurrentThreadId() == *(u32*)(host + 0x37fc180)`（主线程 TID）或 `0x3123a0`（Frostbite Job 线程），否则跳入 `0xb44280` 反篡改上报，而 `0xb44280` 内部又会回调 `0xb7ebf0` 造成无限递归栈溢出崩溃！必须在主线程或 Frostbite 仿真线程调用，且调用前确认 `ClientGameContext != 0`、`+0x68 != 0` 及 `*(u32*)(host + 0x37fc180) != 0` |
| `main_thread_id` | `host + 0x37fc180` | `u32`，由 `Client::init` (`0xb39808`) 写入的客户端主线程 TID；配合 `0x37fc3f0` 线程标志表供 `0xb44930` 校验 |
| `Main::updateClient` | `host + 0x2f13b0` | 客户端主线程每帧更新入口（内部调 `Client::preFrameUpdate 0xb4b180` 与 `Client::update 0xb4d9d0` / `Client::renderFrame 0xb49cc0`）；汇聚点 **`0x2f14fe`** 为 5 字节 `call 0x31ac20`（`\xe8\x1d\x97\x02\x00`，`0x31ac20` 仅返回 `host + 0x347a488`），可直接用 `p1_call` 挂钩在主线程安全执行客户端定时同步 |
| `ClientPlayer::getControllable()` | `host + 0xb7a250` | 解 `WeakPtr` `[rcx + 0x1d28]`（`*(Addr*)p - 8`）返回 `ClientControllableEntity*` / `ClientSoldierEntity*` |
| `ClientSoldierEntity` | `ClassInfo 0x3e86240` | **`+0x698`** `ClientSoldierWeaponsComponent*`（由 `0x136362f` `getComponent` 编译器实证） |
| `ClientSoldierWeaponsComponent` | vtable `0x2c72958`（`ClassInfo 0x3e88350`，ctor 设虚表于 `0x13ca02b`） | **`+0x8A8..+0x8B0`** `[begin, end]` 为 `ClientSoldierWeapon*` 指针数组（与服务端 `+0x7C0..+0x7C8` 镜像，由 `0x13cd550` 实证） |
| `ClientSoldierWeapon` | vtable `0x2c72710`（`ClassInfo 0x3e88440`，ctor `0x13c9cd0`） | **`0x13c9d30`** 处 `rbx = ClientSoldierWeapon*`，`rsi = SoldierWeaponData*`（10 字节：`48 8d 05 d9 89 8a 01 48 89 03`）；`+0x30` `SoldierWeaponData*`；**`+0x4A48`** **`m_predictedFiring`**（`WeaponFiring*`）；**`+0x4A50`** **`m_correctedFiring`**（`WeaponFiring*`）；**`+0x4A38`** `ReplicatedFiring*`（其 `+0x1D8` 为 `GunSway*`，见 `0x1ae1be0`） |
| `ClientWeaponFiring` | vtable `0x2dfc7d8`（ctor `0x1ad7770`，调用 `0x1ad7d10` 于 `0x1ad77b5`） | 内嵌 `WeaponFiring` 于 `+0x68` |

---

## 4. 关键函数与战斗 Hook 锚点（含字节校验）

### 4.1 通用 `WeakPtr::getData`
- **RVA**：`0xd31750`
- **逻辑**：`p = *(Addr*)(weak + 8); p = p ? *(Addr*)p : 0; return p ? p - 8 : 0;`

### 4.2 步兵受击与 `DamageInfo`（`0xc6` 字节）
- **受击函数**：`ServerSoldierHealthComponent` 受击入口 `0x1585580`（`r8 = DamageInfo*`，内部用 `DamageInfo+0xb0` 调 `0xd31750` 解出 `r15 = attacker ServerPlayer*`）。
- **`a5_hit` 挂点**：`0x1585694`（5 字节 `\xe8\x37\x25\x7a\xff`，调用 `DamageInfo::operator=` `0xd27bd0`，将 `DamageInfo` 拷贝到 `health + 0x7d40`）。
- **`a5_hp` 挂点**：`0x15859f1`（11 字节，采样受击后 `health + 0x20` 血量）。
- **`DamageInfo` 已验证关键字段**：
  - `+0x88`：`float amount`（伤害值）
  - `+0xa4`：标志位（`0x10` 见 `0x1581ab6`）
  - `+0xb0`：`DamageGiverInfo*`（`+0x08` 为 `WeakPtr<ServerPlayer>`）
  - `+0xb8`：`UnlockAsset*`（武器/击杀源解锁资产；另辅以 `attacker+0x1d18 → a5_held → +0x30 SoldierWeaponData*` 兜底）
  - `+0xc4`：标志字节

### 4.3 爆炸触发与结算（`ServerExplosionEntity`）
- **`ServerExplosionEntity::trigger`**：`0xd2e480`（典型调用者：`ServerProjectile` 爆炸路径 `0x13b2234`，传入 `r9 = &proj->m_ownerPlayer (r14+0x128)`、`[rsp+0x20] = proj->m_unlockAsset (r14+0x1a0)`、`[rsp+0x50] = source proj (r14)`）。
- **`a5_host_smoke` 挂点**：`0xd2e4d9`（10 字节 `\x4c\x89\x44\x24\x28\x4c\x89\x4c\x24\x30`）。
  - 此处寄存器：`rdi = ServerExplosionEntity*`、`rsi = source ServerProjectileEntity*`、`r9 = WeakPtr<ServerPlayer>*`、`rcx = UnlockAsset*`（刚从 `[rbp+0xc0]` 加载）。
  - `entity + 0x28` = `ExplosionEntityData*`（`VeniceExplosionEntityData` 总长 `0xe0`），`entity + 0x40` = 爆炸世界坐标 `Vec4`，`entity + 0x128` = `WeakPtr<source>`，`entity + 0x13c` = 激活状态标志。
- **`ServerExplosionEntity::detonate`**：`0xd31df0`（校验前 10 字节 `\x40\x55\x41\x54\x41\x55\x41\x56\x41\x57`）。
  - **全 59 MB 二进制唯一调用点**：`0xd2e697`（5 字节 `\xe8\x54\x37\x00\x00`，紧跟 `0xd2e669` 的 `SpawnDelay <= 0` 检查之后）。
  - 内部消费 `entity + 0x28` 的 `ShockwaveRadius (+0xb0)`、`BlastRadius (+0xa4)`、`BlastDamage (+0xa0)`，并通过虚表 `+0xc8` 及辅助函数 `0xd2b5d0` / `0xd2d040` 读取 `InnerBlastRadius (+0x9c)`、`BlastImpulse (+0xa8)`、`ShockwaveImpulse (+0xb4)`。

### 4.4 客户端武器构造与主线程帧同步挂点
- **`a5_client_weapon` 挂点**：`0x13c9d30`（10 字节 `\x48\x8d\x05\xd9\x89\x8a\x01\x48\x89\x03`，原指令 `lea rax, [rip+0x18a89d9]; mov [rbx], rax`，将 `ClientSoldierWeapon` 虚表 `0x2c72710` 写入 `[rbx]`；此时 `rsi` 为 `SoldierWeaponData*`）。
- **`alpha5 client tick` 挂点**：`0x2f14fe`（5 字节 `\xe8\x1d\x97\x02\x00`，`Main::updateClient` 尾部的 `call 0x31ac20`，复用 `p1_call` 跳板，固定运行在客户端主线程，节流 250ms 驱动 `UseDedicatedServer=1` 与 `-Client.ServerIp` 的热同步和本地 `WeaponFiring`/`GunSway` 绑定）。

---

## 5. 后续 Phase 3 待补逆向项清单

1. **`ServerVehicleHealthComponent`（或载具受击结算函数）RVA**（补齐步兵武器打载具、载具互打的伤害分流）。
2. **`Server/ClientProjectile` Spawn Hook RVA**（Phase 3 按射手身份双端覆盖弹丸初速/重力/阻力，不克隆 `BulletEntityData`）。
3. **`Server/ClientSoldierPhysicsComponent` 移速 / 冲刺倍率 / 跳跃初速计算点或 `SoldierPhysicsData` 绑定偏移**（Phase 3 角色级移速/跳高双端无锁分流）。
