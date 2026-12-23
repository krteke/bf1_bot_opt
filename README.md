# BF1BOT AI Patch

适用于《战地 1》MSK 离线人机模组的单人、独立服优化补丁和中文控制台，支持 Windows x64 与 Linux。

## Linux

```sh
git clone https://github.com/krteke/bf1_bot_opt.git
cd bf1_bot_opt
```

编译 DLL

```sh
make dll
```

启动极简管理面板

```sh
make panel
# 或指定目录与端口：python3 panel/server.py --game-dir "/path/to/Battlefield 1" --port 18765
```

## Windows

**[下载 v0.7.9 纯净分享版（Windows x64）](https://github.com/moom1zzziii-glitch/bf1_bot-Optimize/releases/download/v0.7.9/BF1BOT-AI-Patch-v0.7.9-win-x64.zip)** · [正式发布页](https://github.com/moom1zzziii-glitch/bf1_bot-Optimize/releases/tag/v0.7.9) · [SHA256SUMS.txt](https://github.com/moom1zzziii-glitch/bf1_bot-Optimize/releases/download/v0.7.9/SHA256SUMS.txt) · [校验方法](docs/镜像下载与校验.md)

[新手指南](release/新手请先看.txt) · [控制台设置](docs/GUI使用说明.md) · [版本记录](docs/CHANGELOG.md) · [反馈问题](https://github.com/moom1zzziii-glitch/bf1_bot-Optimize/issues/new?template=bug_report.md)

## v0.8.0 更新清单

当前源码支持 **MSK 5161504 Alpha v0.5**。上方 v0.7.9 下载包适用于较早的版本，不含以下更新。

- **玩家精英兵**。单人和优化独立服默认开启。在部署界面选地图提供的精英职业，再选步兵出生点。无需 Frosty，玩家不占人机名额。
- **独立开服**。在「快速开局 → 独立开服」开启人机优化。修复启动时的兼容性问题，单人、服务端和联机客户端各自保存配置与进度。
- **人机配装和骑兵**。可调整人机精英职业、名额和冷却，禁用武器或绊雷，限制骑兵遭受的集火并调整跟枪延迟。
- **战斗和换边**。支持已部署时按 `F10` 换边。修正烟雾遮挡、持续跟枪、伤害倍率及马匹受击掉线问题。
- **控制台和安装**。移除与 v0.5 冲突的设置，分开显示两种模式的调参和读取记录。开发包主目录保留安装、控制台、日志和卸载四个脚本。

**好友也想选精英兵？** 服主需开启「玩家精英兵」。本机加入自动同步。其他想选精英兵的玩家也需使用新版控制台，填好地址后勾选「房主已开启玩家精英兵」。仅更新服务器无法改变其他玩家的部署菜单。

本次验证覆盖离线模拟和安装升级，未启动游戏。详见[独立服设置与生效时间](docs/GUI使用说明.md#alpha-v05-独立服优化)和[更新记录](docs/CHANGELOG.md)。

## v0.7.9 快速开始

1. 先准备好《战地 1》和完整的 MSK v0.4 Alpha 原版模组，确认能正常进图后退出游戏。补丁不包含游戏和 MSK。
2. 下载发行页附件中以 `-win-x64.zip` 结尾的安装包，按同页 `SHA256SUMS.txt` 核对后，完整解压到新文件夹。GitHub 自动生成的 `Source code` 只供开发使用。
3. 双击 **一键安装.bat**，确认游戏根目录。控制台打开后，检查左上角的「纯净分享版」，在「快速开局」选择 **单人离线** 和 **原游戏资源**。
4. 确认补丁能力显示 **离线人机优化**，再点 **一键部署并启动**。控制台内置 Python 运行时。Alpha 单人人机精英兵无需 Frosty。

首次安装时，Alpha 原包中未调过的 0 人配置会在单人下设为 63 人。人机精英兵未配置时默认开启，每队最多 1 人。地图、阶段、冷却和可用出生机会会影响实际出场。可在「战斗与人机」选择职业，进图后点「刷新游戏记录」查看出场数。

## 版本与功能

| 已安装的 MSK 模组 | 可用功能 |
| --- | --- |
| 5161504 v0.5 Alpha 单人、优化独立服 | v0.8.0 支持玩家和人机精英兵、装备过滤、骑兵、烟雾、换边换座与伤害调节 |
| 5161504 v0.5 Alpha 联机 | 原生房主、原生开服、好友直连及加入本机独立服。玩家精英兵需匹配支持该功能的优化服 |
| 5161504 v0.4 Alpha 单人 | 独立单人优化、精英兵、人机调校、医疗与补弹、装备禁用、伤害与瞄准、骑兵交战、换边与换座 |
| 5161504 v0.4 Alpha 好友 | 在「快速开局」选择「我当房主」或「加入好友」。沿用原生 MSK 入口和配置，单人优化不会加载 |
| 5161504 v0.4 测试5 | 专用离线优化与内置人机精英兵。使用这一版配套的原件 |
| 5161504 v0.4 测试4 | 原生配置和启动 |
| 3779779 v0.3 | 沿用 v3.5 补丁表，基础 113 条、默认 116 条、全选 119 条。旧版精英扩展另需配套资源，见[实验功能](docs/实验功能说明.md) |

### v0.4 Alpha 单人设置

- **战斗与人机** 可调反应、瞄准误差、支援范围、兵种权重和武器与道具禁用。骑兵默认最多由 3 名步兵人机同时追踪，可单独调整马身瞄准和跟枪。禁用装备要等人机重新配装。
- **规则与载具** 可调整玩家输出、玩家承伤、人机互伤、重生和车辆设置。未部署时用「更换队伍」或 `F10` 请求换边。在载具中用 `F1–F8` 请求与同车人机换座。
- **性能** 可按当前人数应用调度设置。大规模对局仍可能受模拟线程负载限制。服务器的 30 Hz 或 60 Hz 与画面帧率分开设置。
- **验证** 通过本版控制台启动单人对局后，伤害与瞄准设置可在「部署配置」后更新。其他选项按控制台提示重启或等待下次配装。完整步骤见[控制台说明](docs/GUI使用说明.md)。

## 升级与排查

- 从旧版 MSK 升级时请先备份个人设置，再按目标版本安装完整 MSK 原包。不要混搭不同版本的启动文件、导航文件或 DLL。使用新解压目录里的安装器。
- 从 v0.7.9 开发包迁到 v0.7.9 正式版时，请下载对应的正式 ZIP，解压到新文件夹并重新运行「一键安装」。安装器会备份已识别的单人组件，保留已设置的参数。若遇到未知文件，请按提示核对原件。
- Alpha 单人配置在游戏根目录下的 `BF1BOT_Alpha_Solo` 内独立保存。联机前退出单人游戏，在控制台切换开局方式。不要将单人目录内的文件复制到游戏根目录。
- 转发时只分享原始 ZIP 或发行页链接。个人预设、启动方案、控制台日志和默认导出的诊断包位于当前账户的 `%LOCALAPPDATA%\BF1BOT-AI-Patch` 下。旧解压目录里的私人预设不会自动导入。
- 出现异常时请记录 MSK 版本、地图、模式、人数及发生时间。运行「一键打包日志.bat」，检查个人信息后再[提交反馈](https://github.com/moom1zzziii-glitch/bf1_bot-Optimize/issues/new?template=bug_report.md)。[安装与回退说明](release/安装与回退说明.txt) 包含更详细的恢复步骤。

## 已知限制

补丁仅用于 MSK 离线或自建对局，不适用于官方多人服务器。部分狭窄路线和载具仍可能卡住。旧版 v0.3 在法乌克斯要塞征服曾出现部署前卡载入和重开闪退。此问题尚未确认解决。

## 技术概览与从源码编译

Alpha 单人使用独立目录，复用本机游戏资源。安装时检查上游和配套组件，游戏盘需支持硬链接和目录联接。不同 MSK 版本的入口独立校验。v0.3 的规则及配置见[技术参考](docs/技术参考.md)。

### 从源码编译（Windows x64）
环境要求：[MSYS2](https://www.msys2.org/) UCRT64 工具链（`gcc`、`objdump`、`windres`）、[Python 3.10+](https://www.python.org/) 与 [Git](https://git-scm.com/)。建议将编译产物输出至仓库外部目录：

```powershell
# 1. 编译代理 DLL（自动校验仅导入 KERNEL32.dll / ucrtbase.dll 及 6 个标准导出）
.\proxy\build.ps1 -Out (Join-Path $env:TEMP 'bf1bot-dinput8.dll')

# 2. 运行 Python 自动化单元测试与发行元数据预检
py -3 -m unittest discover -s tests -q
py -3 tools/pack_release.py --check
```

如需编译可选 Frosty 插件（`BF1ConquestScore.dll`、`BF1EliteDeploy.dll`）或执行正式打包，请参阅 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [docs/版本管理与发行.md](docs/版本管理与发行.md)。

---

## 仓库结构与文档导航

```text
bf1_bot-Optimize/
├─ VERSION                 # 唯一项目发行版本号（裸单行 SemVer）
├─ LICENSE                 # MIT 开源许可证
├─ AGENTS.md               # AI 代理协作规范
├─ CONTRIBUTING.md         # 贡献指南、开发验证与标准 Release 模板
├─ proxy/                  # 代理加载器源码（C / 汇编 / 构建脚本 / 原生测试）
├─ patches/                # 113 条基础热补丁、默认 INI 与附加规则包（extensions/）
├─ gui/                    # 本地中文 Web 配置台、6 套预设与中文装备目录（data/）
├─ release/                # 一键安装、卸载、更新、日志打包与启动脚本及随包说明
├─ tools/                  # 正式打包器、回归测试、日志分析与 Frosty 插件源码
├─ tests/                  # Python 自动化测试套件
└─ docs/                   # 完整文档索引、技术参考、变更记录与历史研究归档
```

- **玩家文档**：[文档总目录](docs/README.md) · [新手请先看](release/新手请先看.txt) · [安装与回退说明](release/安装与回退说明.txt) · [配置台使用说明](docs/GUI使用说明.md) · [实验功能说明](docs/实验功能说明.md) · [镜像下载与校验](docs/镜像下载与校验.md)
- **技术与协作**：[技术参考（规则/钩子/配置）](docs/技术参考.md) · [参与贡献与 Release 格式](CONTRIBUTING.md) · [版本管理与手动发行](docs/版本管理与发行.md) · [变更记录（CHANGELOG）](docs/CHANGELOG.md)

---

## 社区衍生分支

> [!NOTE]
> 以下为社区开发者基于本项目 `v0.5.21` 独立维护的衍生分支，与本主仓库互相独立。使用衍生分支（尤其是涉及可选外部 API 请求或实验性扩展的功能）时，请以对应仓库的说明、构建方式与验证状态为准；本主仓库不对第三方分支的代码、安全性或实机稳定性提供担保。

- **[rRNAdesuwa/bf1-bot-humanizer](https://github.com/rRNAdesuwa/bf1-bot-humanizer)**（`MIT`，由 [@rRNAdesuwa](https://github.com/rRNAdesuwa) 独立维护）
  - 面向单机沉浸感与 Bot 拟人化的社区扩展分支，在 `v0.5.21` 基线上新增：亚服风格原生公屏 / 队内聊天导演、可选 OpenAI 兼容 LLM 战况摘要接管（动态加载 `winhttp.dll`，未配置密钥时回退本地人设库）、跑图跳跃 / 安全占点互动 / 宿敌复仇等拟人动作、分兵种交战距离与友方小队精锐强化，以及亚眠 3D 多层走线与离线自博弈实验模块。
  - 当前以源码迭代与实机联调为主，具体构建方式、配置开关与验证口径请参见该仓库说明。

---

## 维护状态与说明

本项目由维护者规划需求并组织测试，代码、构建脚本与文档有 AI 辅助编写。项目保持缓慢维护，优先处理关键兼容性问题。当前仍处于 0.x 阶段，更新前请备份存档和个人配置。验证范围以对应发行页为准。

---

## 致谢（Acknowledgements）

> [!NOTE]
> 本项目的完成离不开上游离线模组作者、开源社区前辈以及每一位参与测试与反馈的玩家朋友。在此向以下个人、项目与社区致以诚挚感谢：

- **Misaka_Mikoto_01** — 原版 **`BF1BOT_3779779 Pre-Alpha v0.3`（MSK）** 离线人机模组作者。提供了全部离线对局与人机运行基础，本补丁的所有优化均建立在其工作之上（本仓库与发行包不含任何闭源原模组文件）。

- **[moom1zzziii-glitch/bf1_bot-Optimize](https://github.com/moom1zzziii-glitch/bf1_bot-Optimize)** — 上游稳定基线项目（v0.5.21，MIT）。

- **[siilm](https://github.com/siilm)**（**[Battlefield-Director v0.1.0](https://github.com/siilm/battlefield-director/releases/tag/v0.1.0)** 作者，`MIT`）— **特别致谢**。人机发现目标后的首枪反应延迟机制、手雷烟雾对人机视线的遮挡设计，以及参数控制台的交互优化思路均借鉴自其项目；项目中的装备资料亦为本补丁提供了重要参考。

- **[Faolanation](https://github.com/Faolanation)** — 提供了重生时间相关机制的实机测试与验证数据。

- **[bili-22/BF1.ServerAdminTools](https://github.com/bili-22/BF1.ServerAdminTools)** — 提供了《战地 1》中文武器与装备目录的数据来源参考（`Features/Data/WeaponData.cs`）。

- **[Battlefield 1 Wiki](https://battlefield1-archive.fandom.com/wiki/Weapons)** — 提供了全兵种及 DLC 武器资料的核对参考。

- **Frosty Toolsuite（Frosty Editor 1.0.6.3 / Frosty Mod Manager）** — 提供了模组 SDK 与加载生态，支撑征服胜分、精英兵与地图出生点等可选资源扩展。

- **所有社区贡献者与测试玩家** — 感谢每一位参与逆向分析、代码协作、提交地图/复现步骤与回传实机日志的朋友。

---

## 许可证

本项目源码基于 [MIT License](LICENSE) 开源。本仓库与发行包不包含《战地 1》游戏本体或闭源 MSK 模组，亦不授予分发上述第三方资源的权利。
