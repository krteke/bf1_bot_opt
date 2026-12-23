"""Standalone schema, Chinese catalogs, presets, and validators for BF1BOT Linux Panel."""

from __future__ import annotations

import json
from pathlib import Path
import re

PANEL_DIR = Path(__file__).resolve().parent
DATA_DIR = PANEL_DIR / "data"

# Known MSK DLL / Host SHA-256 hashes (from gui/upstreams.h)
KNOWN_DLLS = {
    "55bba39c8d76a5278f3f5536874038725fbd435aec51bbf4e14e31430f007e4d": "MSK v0.5 Alpha",
    "b5d2334e66aa25a8f854f5cfa7f7d63ea49aa100fc20216c0e8e22df6a035583": "MSK v0.4 Alpha",
    "4990f182115d06c779fc6a4a32baeab3c0ea553bbfafecd83f9b82f0472239c9": "MSK v0.4 Test 5",
    "14b4c1bfd6bfa722a9fec824b031728727295a0ce4680d5e1501b367c1f64659": "MSK v0.4 Test 4",
    "4516018d57128b9f563f332dd0148bafb064581558170db6907c097c8c10285e": "MSK v0.3",
}

KNOWN_HOSTS = {
    "9191665b7e8221e9ffd759a5474ab75f68d5e421c8ad3f7a03b574e92cee3373": "bf1_no_drm.exe (Alpha 5161504)",
    "395a7eb7575cfe45be5b38ad4e77bb0223637e7a47960caf37233a5de012b7fb": "bf1_no_drm.exe (Test 4/5 5161504)",
    "60d78c35b790751205597f717c1a42d6358ee564a859e28ee920f253e63b4383": "BF1OFFLINE.exe (v0.3 3779779)",
}

GAME_MODES = [
    {"id": "Conquest0", "label": "征服"},
    {"id": "Breakthrough0", "label": "行动模式"},
    {"id": "Rush0", "label": "突袭"},
    {"id": "Domination0", "label": "抢攻"},
    {"id": "TeamDeathMatch0", "label": "团队死斗"},
    {"id": "Frontlines0", "label": "前线"},
    {"id": "AirAssault0", "label": "空中突袭"},
]
GAME_MODE_IDS = {m["id"] for m in GAME_MODES}

# Native [Bots] boolean switches in config.txt (sync = restart)
BOT_SWITCHES = [
    {"key": "Combat", "label": "步兵交战", "group": "combat", "default": True},
    {"key": "Grenades", "label": "使用手雷", "group": "combat", "default": True},
    {"key": "Mortars", "label": "使用迫击炮", "group": "combat", "default": True},
    {"key": "BayonetCharge", "label": "刺刀冲锋", "group": "combat", "default": True},
    {"key": "Support", "label": "医疗与补弹支援", "group": "combat", "default": True},
    {"key": "ArmorResponse", "label": "反装甲响应", "group": "combat", "default": True},
    {"key": "DefenderCounterattack", "label": "守方反击", "group": "combat", "default": True},
    {"key": "Vehicles", "label": "载具系统", "group": "vehicle", "default": True},
    {"key": "VehicleDeploy", "label": "载具部署", "group": "vehicle", "default": True},
    {"key": "VehicleDrive", "label": "AI 驾驶载具", "group": "vehicle", "default": True},
    {"key": "Aircraft", "label": "飞机系统", "group": "vehicle", "default": True},
    {"key": "AircraftCombat", "label": "空战交火", "group": "vehicle", "default": True},
    {"key": "Cavalry", "label": "骑兵", "group": "vehicle", "default": True},
    {"key": "Behemoths", "label": "战争巨兽", "group": "vehicle", "default": True},
    {"key": "WaterTransport", "label": "水上载具", "group": "vehicle", "default": True},
    {"key": "AutoBoard", "label": "自动登车", "group": "vehicle", "default": True},
    {"key": "Navigate", "label": "路径导航", "group": "nav", "default": True},
    {"key": "Traverse", "label": "翻越障碍", "group": "nav", "default": True},
    {"key": "SwimAssault", "label": "涉水突击", "group": "nav", "default": True},
    {"key": "MajorRoutes", "label": "主干路线推进", "group": "nav", "default": True},
]
BOT_SWITCH_KEYS = {s["key"] for s in BOT_SWITCHES}

# Native config.txt fields outside [OfflineAI]
MATCH_FIELDS = [
    {"section": "Match", "key": "Mode", "type": "enum", "choices": [m["id"] for m in GAME_MODES], "default": "Conquest0", "sync": "restart", "label": "游戏模式"},
    {"section": "Match", "key": "UseDedicatedServer", "type": "bool", "default": False, "sync": "restart", "label": "使用独立服务器模式"},
    {"section": "Bots", "key": "Count", "type": "int", "min": 0, "max": 255, "step": 1, "default": 63, "sync": "restart", "label": "人机数量"},
    {"section": "Bots", "key": "Squad", "type": "int", "min": 0, "max": 32, "step": 1, "default": 0, "sync": "restart", "label": "小队上限 (0=原版)"},
    {"section": "Bots", "key": "AimErrorPercent", "type": "int", "min": 0, "max": 400, "step": 1, "default": 100, "sync": "live", "label": "人机瞄准误差 (%)"},
    {"section": "Bots", "key": "MaxVehicleCrewPerTeam", "type": "int", "min": 0, "max": 255, "step": 1, "default": 0, "sync": "restart", "label": "每队载具车组上限 (0=不限)"},
    {"section": "Player", "key": "UnlockAll", "type": "bool", "default": True, "sync": "restart", "label": "解锁全武器与装备"},
    {"section": "Network", "key": "Enable60Hz", "type": "bool", "default": False, "sync": "restart", "label": "启用 60Hz 服务器刷新率"},
]

OPERATIONS_FIELDS = [
    {"key": "InitialTickets", "label": "初始兵力票数", "min": 1, "max": 65535, "default": -1, "stock": -1, "sync": "restart"},
    {"key": "Battalion2Tickets", "label": "第 2 营兵力", "min": 1, "max": 65535, "default": -1, "stock": -1, "sync": "restart"},
    {"key": "Battalion3Tickets", "label": "第 3 营兵力", "min": 1, "max": 65535, "default": -1, "stock": -1, "sync": "restart"},
    {"key": "Battalion4Tickets", "label": "第 4 营兵力", "min": 1, "max": 65535, "default": -1, "stock": -1, "sync": "restart"},
    {"key": "SectorMinimumTickets", "label": "推进后保底兵力", "min": 0, "max": 65535, "default": -1, "stock": -1, "sync": "restart"},
    {"key": "RetreatKillTickets", "label": "击杀撤退守军奖励票数", "min": 0, "max": 65535, "default": -1, "stock": -1, "sync": "restart"},
]

ELITE_CLASSES = [
    {"id": "Sentry", "bit": 1, "label": "哨兵 (MG 08/15)"},
    {"id": "Flamethrower", "bit": 2, "label": "喷火兵"},
    {"id": "AntiTank", "bit": 4, "label": "坦克猎手"},
    {"id": "Raider", "bit": 8, "label": "战壕奇兵"},
    {"id": "Runner", "bit": 16, "label": "入侵者"},
    {"id": "SentrySMG", "bit": 32, "label": "冲锋枪哨兵 (Villar Perosa)"},
]

VEHICLE_CLAIM_GROUPS = [
    {
        "id": "ground",
        "label": "地面载具与战马",
        "items": [
            ("heavy_tank", "重型坦克"),
            ("landship", "巡航坦克"),
            ("light_tank", "轻型坦克"),
            ("assault_tank", "突击坦克 (圣沙蒙)"),
            ("artillery_truck", "火炮装甲车"),
            ("assault_truck", "突击装甲车 (普季洛夫)"),
            ("armored_car", "侦察装甲车"),
            ("motorcycle", "摩托车"),
            ("ground_transport", "地面运输车"),
            ("horse", "战马 (骑兵)"),
        ],
    },
    {
        "id": "air",
        "label": "飞机与飞艇",
        "items": [
            ("fighter", "战斗机"),
            ("attack_plane", "攻击机"),
            ("bomber", "轰炸机"),
            ("heavy_bomber", "重型轰炸机"),
            ("coastal_airship", "C 级飞艇"),
        ],
    },
    {
        "id": "naval",
        "label": "舰艇与战争巨兽",
        "items": [
            ("torpedo_boat", "鱼雷艇"),
            ("landing_craft", "登陆艇"),
            ("destroyer", "驱逐舰"),
            ("behemoth", "战争巨兽"),
        ],
    },
    {
        "id": "fixed",
        "label": "固定武器",
        "items": [
            ("stationary_mg", "固定重机枪"),
            ("stationary_aa", "固定防空炮"),
            ("stationary_gun", "野战炮 / 攻城榴弹炮"),
        ],
    },
]

VEHICLE_CLAIM_KEYS = [
    key for g in VEHICLE_CLAIM_GROUPS for key, _ in g["items"]
]

# Full [OfflineAI] schema for MSK v0.5 Alpha (zero v0.3/v0.4 legacy conflicts)
OFFLINE_AI_FIELDS = [
    # --- Elite Kits ---
    {"key": "ElitePlayers", "type": "bool", "default": True, "sync": "restart", "group": "elite", "label": "玩家部署界面选精英兵", "desc": "无需 Frosty，部署界面直接显示当前地图精英职业"},
    {"key": "EliteBots", "type": "bool", "default": True, "sync": "respawn", "group": "elite", "label": "启用人机精英兵", "desc": "AI 步兵按配额与冷却部署地图精英兵"},
    {"key": "ElitePerTeam", "type": "int", "min": 1, "max": 8, "step": 1, "default": 1, "sync": "respawn", "group": "elite", "label": "每队人机精英兵上限"},
    {"key": "EliteCooldown", "type": "int", "min": 0, "max": 900, "step": 1, "default": 120, "sync": "respawn", "group": "elite", "label": "精英兵名额冷却 (秒)"},
    {"key": "EliteMask", "type": "int", "min": 0, "max": 63, "step": 1, "default": 63, "sync": "respawn", "group": "elite", "label": "允许的精英职业掩码"},

    # --- Infantry Loadout & Rules ---
    {"key": "class_weight_assault", "type": "int", "min": 0, "max": 100, "step": 1, "default": 25, "sync": "respawn", "group": "infantry", "label": "突击兵权重"},
    {"key": "class_weight_medic", "type": "int", "min": 0, "max": 100, "step": 1, "default": 25, "sync": "respawn", "group": "infantry", "label": "医疗兵权重"},
    {"key": "class_weight_support", "type": "int", "min": 0, "max": 100, "step": 1, "default": 25, "sync": "respawn", "group": "infantry", "label": "支援兵权重"},
    {"key": "class_weight_scout", "type": "int", "min": 0, "max": 100, "step": 1, "default": 25, "sync": "respawn", "group": "infantry", "label": "侦察兵权重"},
    {"key": "faction_weapons", "type": "enum", "choices": ["off", "loose", "strict"], "default": "off", "sync": "respawn", "group": "infantry", "label": "阵营历史武器限制", "desc": "off=不限，loose=优先本阵营，strict=严格禁止敌对武器"},
    {"key": "team1_faction", "type": "enum", "choices": ["entente", "central"], "default": "entente", "sync": "respawn", "group": "infantry", "label": "队伍 1 阵营归属"},
    {"key": "prefer_antitank_gadgets", "type": "bool", "default": False, "sync": "respawn", "group": "infantry", "label": "突击兵优先带反坦克装备"},
    {"key": "prefer_ammo_crate", "type": "bool", "default": False, "sync": "respawn", "group": "infantry", "label": "支援兵优先带弹药箱"},
    {"key": "prefer_smoke_grenade", "type": "int", "min": 0, "max": 100, "step": 1, "default": 0, "sync": "respawn", "group": "infantry", "label": "步兵带烟雾弹概率 (%)"},
    {"key": "banned_weapons", "type": "weapon_ids", "default": "", "sync": "respawn", "group": "bans", "label": "禁用武器列表"},
    {"key": "banned_gadgets", "type": "gadget_ids", "default": "", "sync": "respawn", "group": "bans", "label": "禁用装备与手雷列表"},

    # --- Combat, Aim, Smoke & Anti-Cavalry ---
    {"key": "AimErrorBoost", "type": "bool", "default": False, "sync": "live", "group": "combat", "label": "强化瞄准误差 (散布/跟枪延迟/停火间隔)", "desc": "当 AimErrorPercent > 100 时生效，削弱人机锁头感"},
    {"key": "shotgun_reaction_ms", "type": "int", "min": 0, "max": 800, "step": 10, "default": 0, "sync": "live", "group": "combat", "label": "近战霰弹首枪反应延迟 (ms)", "desc": "8 米内人机持霰弹枪发现玩家后的首枪延迟"},
    {"key": "smoke_sight", "type": "bool", "default": False, "sync": "live", "group": "combat", "label": "烟雾遮挡人机视线", "desc": "手雷/迫击炮烟雾阻断 AI 视线，防止隔烟锁人"},
    {"key": "CavalryFocusLimit", "type": "int", "min": 0, "max": 8, "step": 1, "default": 3, "sync": "live", "group": "cavalry", "label": "骑兵同时被步兵集火上限 (0=不限)"},
    {"key": "HorseAimPercent", "type": "int", "min": 0, "max": 100, "step": 1, "default": 65, "sync": "live", "group": "cavalry", "label": "步兵瞄准马身而非骑手概率 (%)"},
    {"key": "CavalryLagMs", "type": "int", "min": 0, "max": 350, "step": 5, "default": 160, "sync": "live", "group": "cavalry", "label": "步兵追踪高速骑兵跟枪滞后 (ms)"},

    # --- Damage Multipliers ---
    {"key": "soldier_damage_percent", "type": "int", "min": 50, "max": 200, "step": 5, "default": 100, "sync": "live", "group": "damage", "label": "全局步兵伤害倍率 (%)"},
    {"key": "player_damage_dealt_percent", "type": "int", "min": 25, "max": 300, "step": 5, "default": 100, "sync": "live", "group": "damage", "label": "玩家对人机伤害倍率 (%)"},
    {"key": "player_damage_taken_percent", "type": "int", "min": 25, "max": 300, "step": 5, "default": 100, "sync": "live", "group": "damage", "label": "玩家承受伤害倍率 (%)"},
    {"key": "ai_damage_percent", "type": "int", "min": 25, "max": 300, "step": 5, "default": 100, "sync": "live", "group": "damage", "label": "人机互伤倍率 (%)"},

    # --- Teams, Seats & Vehicles ---
    {"key": "TeamPriority", "type": "bool", "default": True, "sync": "live", "group": "vehicle", "label": "允许 F10 实时换边与满员换队"},
    {"key": "SeatPriority", "type": "bool", "default": True, "sync": "live", "group": "vehicle", "label": "载具换座优先 (F1–F8 换座 / F9 巨兽)"},
    {"key": "DriverDelay", "type": "int", "min": 0, "max": 5000, "step": 100, "default": 1500, "sync": "live", "group": "vehicle", "label": "离开驾驶位后人机接管延迟 (ms)"},
    {"key": "GlobalDriver", "type": "bool", "default": False, "sync": "live", "group": "vehicle", "label": "全局允许人机接管空置地面载具"},
    {"key": "FixedYield", "type": "bool", "default": False, "sync": "live", "group": "vehicle", "label": "长按 E 请求友军人机让出固定武器"},
    {"key": "vehicle_spawn_grace_ms", "type": "int", "min": 0, "max": 30000, "step": 500, "default": 5000, "sync": "live", "group": "vehicle", "label": "己方载具刷新优先保护时间 (ms)"},

    # --- Respawn & Names & Telemetry ---
    {"key": "RespawnEnabled", "type": "bool", "default": False, "sync": "restart", "group": "respawn", "label": "自定义全局重生时间 (需附带启动参数)"},
    {"key": "RespawnSeconds", "type": "int", "min": 1, "max": 60, "step": 1, "default": 15, "sync": "restart", "group": "respawn", "label": "重生基准时间 (秒，原版 15 秒)"},
    {"key": "bot_extra_seconds", "type": "int", "min": 0, "max": 86400, "step": 1, "default": 0, "sync": "live", "group": "respawn", "label": "人机额外重生延迟 (秒)"},
    {"key": "RandomBotNames", "type": "bool", "default": True, "sync": "restart", "group": "names", "label": "随机化人机代号 (使用 bf1bot_names.txt)"},
    {"key": "SampleMovement", "type": "bool", "default": False, "sync": "live", "group": "telemetry", "label": "采样人机移动与性能日志"},
    {"key": "observe_combat", "type": "bool", "default": False, "sync": "live", "group": "telemetry", "label": "记录战斗伤害命中事件"},

    # --- Performance & Scheduling ---
    {"key": "EngineProcessors", "type": "int", "min": 0, "max": 24, "step": 4, "default": 0, "sync": "restart", "group": "perf", "label": "引擎工作线程数 (0=自动，需启动参数)"},
    {"key": "SimulationCores", "type": "bool", "default": False, "sync": "restart", "group": "perf", "label": "动态为模拟线程偏好大缓存/性能核"},
    {"key": "PreferFastCores", "type": "bool", "default": False, "sync": "restart", "group": "perf", "label": "进程默认偏好大缓存/性能核"},
    {"key": "high_precision_timer", "type": "bool", "default": False, "sync": "restart", "group": "perf", "label": "高精度 1ms 定时器 (timeBeginPeriod)"},
    {"key": "boost_priority", "type": "int", "min": 0, "max": 2, "step": 1, "default": 0, "sync": "restart", "group": "perf", "label": "进程优先级 (0=默认, 1=较高, 2=高)"},
    {"key": "disable_power_throttling", "type": "bool", "default": False, "sync": "restart", "group": "perf", "label": "禁用电源节流"},
] + [
    {"key": key, "type": "int", "min": 0, "max": 100, "step": 5, "default": 100, "sync": "live", "group": "claims", "label": label}
    for g in VEHICLE_CLAIM_GROUPS for key, label in g["items"]
]

OFFLINE_AI_BY_KEY = {f["key"]: f for f in OFFLINE_AI_FIELDS}
MATCH_BY_KEY = {(f["section"], f["key"]): f for f in MATCH_FIELDS}
OPS_BY_KEY = {f["key"]: f for f in OPERATIONS_FIELDS}

# High-level weapon family groups (reused from gui/static/app.js weaponGroups)
WEAPON_FAMILIES = [
    ("突击兵主武器", [
        ("MP18", "MP 18"), ("Automatico1918", "Automatico M1918"), ("Hellriegel1915", "Hellriegel 1915"),
        ("SMG0818", "SMG 08/18"), ("Ribeyrolles", "利贝罗勒 1918"), ("BerettaM1918", "M1918 战壕卡宾"),
        ("MaschinenpistoleM1912", "M1912/P.16"), ("RSC_SMG", "RSC 冲锋枪"), ("Annihilator", "歼灭者"),
        ("WinchesterM1897", "M97 战壕霰弹"), ("RemingtonM10", "Model 10-A"), ("BrowningA5", "12G 自动霰弹"),
        ("Sjorgren", "舍格伦惯性"), ("Model1900", "Model 1900"),
    ]),
    ("医疗兵主武器", [
        ("CeiRigotti", "Cei-Rigotti"), ("Mondragon", "蒙德拉贡"), ("Selbstlader1916", "Selbstlader M1916"),
        ("Selbstlader1906", "Selbstlader 1906"), ("RemingtonModel8", "Autoloading 8"), ("M1907SL", "M1907 半自动"),
        ("RSC1917", "RSC 1917"), ("FedorovAvtomat", "费德洛夫自动步枪"), ("GeneralLiu", "刘将军步枪"),
        ("FarquharHill", "法夸尔-希尔"), ("HowellAutomatic", "豪威尔自动步枪"),
    ]),
    ("支援兵主武器", [
        ("LewisGun", "路易士机枪"), ("HotchkissM1909", "贝内特·梅西耶 M1909"), ("MadsenMG", "麦德森机枪"),
        ("MG15nA", "MG15 n.A."), ("BARM1918", "BAR M1918"), ("HuotAutomatic", "休奥特自动步枪"),
        ("Chauchat", "绍沙轻机枪"), ("ParabellumMG14", "帕拉贝伦 MG14/17"), ("PerinoModel1908", "佩里诺 1908"),
        ("BrowningM1917", "勃朗宁 M1917"), ("MG0818", "lMG 08/18"), ("BurtonLMR", "伯顿 LMR"),
    ]),
    ("侦察兵主武器", [
        ("SMLE", "SMLE MKIII"), ("Gewehr98", "Gewehr 98"), ("GewehrM95", "Gewehr M.95"),
        ("SpringfieldM1903", "M1903"), ("Russian1895", "俄国 1895"), ("MartiniHenry", "马提尼-亨利"),
        ("Lebel1886", "勒贝尔 1886"), ("MosinNagant", "莫辛-纳甘 M91"), ("VetterliVitali", "维特利-维塔利"),
        ("Type38Arisaka", "三八式步枪"), ("CarcanoM91", "卡尔卡诺 M91"), ("RossMkIII", "罗斯 MkIII"),
        ("Enfield1917", "M1917 恩菲尔德"),
    ]),
    ("手枪家族", [
        ("ColtM1911", "M1911"), ("LugerP08", "P08"), ("Mle1903", "Mle 1903"), ("C93", "C93"),
        ("MauserC96", "C96"), ("AutoRevolver", "自动左轮"), ("Bodeo1889", "博德奥 1889"),
        ("MarsAutomatic", "火星自动手枪"), ("FrommerStop", "弗罗默手枪"), ("Obrez", "Obrez 手枪"),
        ("WebleyMkVI", "Mk VI 左轮"), ("Peacekeeper", "维和左轮"),
    ]),
]

GADGET_FOLDERS = [
    ("常用整类禁用", [
        ("TripWire", "绊雷 (全类型)"),
        ("Mortar", "迫击炮 (HE/空爆)"),
        ("FlareGun", "信号枪 (侦察/闪光)"),
        ("Syringe", "医疗注射器"),
        ("MedicBag", "医疗箱"),
        ("Bandages", "绷带包"),
        ("AmmoCrate", "弹药箱"),
        ("AmmoPouch", "弹药包"),
        ("ATGrenade", "反坦克手雷"),
        ("ATMine", "反坦克地雷"),
        ("Dynamite", "炸药"),
        ("BreechGun", "反坦克火箭炮"),
        ("Crossbow", "十字弓榴弹"),
        ("LimpetCharge", "吸附地雷"),
        ("Wrench", "维修工具"),
        ("KBullet", "K 弹"),
        ("SniperDecoy", "狙击手诱饵"),
        ("SniperShield", "狙击手护盾"),
        ("TrenchPeriscope", "战壕潜望镜"),
    ]),
]

# Built-in scenario presets (clean v0.5 Alpha format)
BUILTIN_PRESETS = [
    {
        "id": "default",
        "name": "步兵与载具（默认推荐）",
        "description": "步兵、载具、精英兵与支援全开，保留原版 100% 瞄准误差与伤害。",
        "patch": {
            "match": {"AimErrorPercent": 100},
            "switches": {s["key"]: True for s in BOT_SWITCHES},
            "offline": {
                "AimErrorBoost": False,
                "smoke_sight": False,
                "prefer_smoke_grenade": 0,
                "soldier_damage_percent": 100,
                "player_damage_dealt_percent": 100,
                "player_damage_taken_percent": 100,
                "ai_damage_percent": 100,
            },
        },
    },
    {
        "id": "relaxed",
        "name": "温和降强度",
        "description": "提高人机瞄准误差至 175% 并开启散布/停火增强，减缓反步兵与霰弹瞬秒压力。",
        "patch": {
            "match": {"AimErrorPercent": 175},
            "offline": {
                "AimErrorBoost": True,
                "shotgun_reaction_ms": 350,
                "smoke_sight": True,
                "CavalryFocusLimit": 2,
                "player_damage_taken_percent": 80,
            },
        },
    },
    {
        "id": "infantry_only",
        "name": "纯步兵清爽",
        "description": "关闭所有载具、飞机、迫击炮与巨兽，聚焦高节奏步兵拉锯战。",
        "patch": {
            "switches": {
                "Vehicles": False, "VehicleDeploy": False, "VehicleDrive": False,
                "Aircraft": False, "AircraftCombat": False, "Cavalry": False,
                "Behemoths": False, "WaterTransport": False, "Mortars": False,
            },
            "offline": {
                "banned_gadgets": "Mortar,TripWire",
            },
        },
    },
    {
        "id": "smoke_warfare",
        "name": "高氛围烟雾混战",
        "description": "85% 步兵携带烟雾弹并开启烟雾遮挡视线，营造高沉浸堑壕推进。",
        "patch": {
            "match": {"AimErrorPercent": 120},
            "offline": {
                "smoke_sight": True,
                "prefer_smoke_grenade": 85,
                "prefer_antitank_gadgets": True,
                "AimErrorBoost": True,
            },
        },
    },
    {
        "id": "training",
        "name": "靶场训练局",
        "description": "人机瞄准误差拉满 400%，玩家承伤降至 25%，适合练枪或测试地图/载具。",
        "patch": {
            "match": {"AimErrorPercent": 400},
            "offline": {
                "AimErrorBoost": True,
                "shotgun_reaction_ms": 600,
                "player_damage_taken_percent": 25,
                "player_damage_dealt_percent": 150,
            },
        },
    },
    {
        "id": "historical",
        "name": "历史阵营武器",
        "description": "按协约国 / 同盟国严格匹配步兵主副武器，配合随机化代号与烟雾遮挡。",
        "patch": {
            "offline": {
                "faction_weapons": "strict",
                "smoke_sight": True,
                "RandomBotNames": True,
                "prefer_smoke_grenade": 35,
            },
        },
    },
]

ID_TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{1,63}$")


def default_config() -> dict:
    return {
        "match": {f["key"]: f["default"] for f in MATCH_FIELDS},
        "switches": {s["key"]: s["default"] for s in BOT_SWITCHES},
        "operations": {f["key"]: f["default"] for f in OPERATIONS_FIELDS},
        "offline": {f["key"]: f["default"] for f in OFFLINE_AI_FIELDS},
    }


def load_equipment_catalog() -> dict:
    raw = json.loads((DATA_DIR / "class_equipment.json").read_text(encoding="utf-8"))
    weapons = []
    gadgets = []

    def add_items(items, bucket, group_label):
        for item in items:
            item_id = item.get("id")
            if not item_id:
                continue
            bucket.append({
                "id": item_id,
                "name": item.get("name_cn") or item.get("name_en") or item_id,
                "short": item.get("short") or "",
                "faction": item.get("faction") or "shared",
                "group": group_label,
            })

    class_names = {"assault": "突击兵", "medic": "医疗兵", "support": "支援兵", "scout": "侦察兵"}
    for cls_key, cls_label in class_names.items():
        cls_data = raw.get("classes", {}).get(cls_key, {})
        add_items(cls_data.get("primary", []), weapons, f"{cls_label}主武器")
        add_items(cls_data.get("sidearms", []), weapons, f"{cls_label}手枪")
        add_items(cls_data.get("gadgets", []), gadgets, f"{cls_label}装备")

    shared = raw.get("shared", {})
    add_items(shared.get("sidearms", []), weapons, "通用手枪")
    add_items(shared.get("grenades", []), gadgets, "通用手榴弹")

    for elite_key, elite_label in (
        ("sentry", "哨兵"), ("flame_trooper", "喷火兵"), ("trench_raider", "战壕奇兵"),
        ("infiltrator", "入侵者"), ("tank_hunter", "坦克猎手"),
    ):
        add_items(raw.get("elite_classes", {}).get(elite_key, []), weapons, f"精英-{elite_label}")

    return {
        "weapon_families": [{"group": g, "items": [{"id": i, "name": n} for i, n in lst]} for g, lst in WEAPON_FAMILIES],
        "gadget_folders": [{"group": g, "items": [{"id": i, "name": n} for i, n in lst]} for g, lst in GADGET_FOLDERS],
        "weapons": weapons,
        "gadgets": gadgets,
    }


def load_default_names() -> list[str]:
    p = DATA_DIR / "multiplayer_names.txt"
    if not p.is_file():
        return []
    return [line.strip() for line in p.read_text(encoding="utf-8").splitlines() if line.strip()]


def parse_id_list(text: str, max_items: int) -> str:
    if not isinstance(text, str):
        raise ValueError("列表必须是字符串")
    parts = [p.strip() for p in text.replace("，", ",").split(",") if p.strip()]
    seen: set[str] = set()
    cleaned: list[str] = []
    for p in parts:
        if not ID_TOKEN_RE.match(p):
            raise ValueError(f"非法 ID: {p!r}（仅允许字母/数字/_/-，最长 63 字符）")
        low = p.lower()
        if low not in seen:
            seen.add(low)
            cleaned.append(p)
    if len(cleaned) > max_items:
        raise ValueError(f"条目数超过上限 ({max_items})")
    return ",".join(cleaned)


def validate_config(cfg: dict) -> dict:
    base = default_config()
    if not isinstance(cfg, dict):
        raise ValueError("配置必须是 JSON 对象")

    # 1. Match fields
    m_in = cfg.get("match", {})
    for spec in MATCH_FIELDS:
        k = spec["key"]
        v = m_in.get(k, base["match"][k])
        base["match"][k] = _coerce_value(spec, v)

    # 2. Bot switches
    sw_in = cfg.get("switches", {})
    for s in BOT_SWITCHES:
        k = s["key"]
        v = sw_in.get(k, base["switches"][k])
        base["switches"][k] = bool(v)

    # 3. Operations tickets
    op_in = cfg.get("operations", {})
    for spec in OPERATIONS_FIELDS:
        k = spec["key"]
        v = op_in.get(k, base["operations"][k])
        if isinstance(v, bool) or not isinstance(v, (int, float)):
            raise ValueError(f"{spec['label']} 必须是整数")
        iv = int(v)
        if iv != spec["stock"] and not (spec["min"] <= iv <= spec["max"]):
            raise ValueError(f"{spec['label']} 需为 -1（原版）或 {spec['min']}..{spec['max']}")
        base["operations"][k] = iv

    # 4. OfflineAI fields
    ai_in = cfg.get("offline", {})
    for spec in OFFLINE_AI_FIELDS:
        k = spec["key"]
        v = ai_in.get(k, base["offline"][k])
        base["offline"][k] = _coerce_value(spec, v)

    # Invariant: at least one infantry class weight > 0
    weights = [
        base["offline"]["class_weight_assault"],
        base["offline"]["class_weight_medic"],
        base["offline"]["class_weight_support"],
        base["offline"]["class_weight_scout"],
    ]
    if sum(weights) <= 0:
        raise ValueError("四个步兵兵种权重不能全部为 0")

    return base


def _coerce_value(spec: dict, v):
    t = spec["type"]
    label = spec.get("label", spec["key"])
    if t == "bool":
        if isinstance(v, bool):
            return v
        if isinstance(v, int) and v in (0, 1):
            return bool(v)
        if isinstance(v, str) and v.strip().lower() in ("0", "1", "true", "false"):
            return v.strip().lower() in ("1", "true")
        raise ValueError(f"{label} 必须是布尔值")
    if t == "int":
        if isinstance(v, bool) or not isinstance(v, (int, float)):
            raise ValueError(f"{label} 必须是整数")
        iv = int(round(v))
        if iv < spec["min"] or iv > spec["max"]:
            raise ValueError(f"{label} 超出范围 ({spec['min']}..{spec['max']})")
        step = spec.get("step", 1)
        if step > 1 and (iv - spec["min"]) % step != 0:
            raise ValueError(f"{label} 必须是 {step} 的步进倍数")
        return iv
    if t == "enum":
        if v not in spec["choices"]:
            raise ValueError(f"{label} 取值非法: {v!r}")
        return v
    if t == "weapon_ids":
        return parse_id_list(str(v or ""), 256)
    if t == "gadget_ids":
        return parse_id_list(str(v or ""), 64)
    return v


def schema_payload() -> dict:
    return {
        "modes": GAME_MODES,
        "bot_switches": BOT_SWITCHES,
        "match_fields": MATCH_FIELDS,
        "operations_fields": OPERATIONS_FIELDS,
        "elite_classes": ELITE_CLASSES,
        "vehicle_claim_groups": VEHICLE_CLAIM_GROUPS,
        "offline_fields": OFFLINE_AI_FIELDS,
        "presets": BUILTIN_PRESETS,
        "defaults": default_config(),
    }
