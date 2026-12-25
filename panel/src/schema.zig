//! Complete schema, Chinese catalogs, built-in presets, embedded data files, and config validation.

const std = @import("std");
const protocol = @import("protocol");
const data_assets = @import("data_assets");

pub const EQUIPMENT_JSON_RAW = data_assets.class_equipment_json;
pub const DEFAULT_NAMES_RAW = data_assets.multiplayer_names_txt;

pub const KnownBinary = protocol.KnownBinary;
pub const KNOWN_DLLS = protocol.KNOWN_DLLS;
pub const KNOWN_HOSTS = protocol.KNOWN_HOSTS;
pub const lookupKnownDll = protocol.lookupKnownDll;
pub const lookupKnownHost = protocol.lookupKnownHost;

pub const IdLabel = struct { id: []const u8, label: []const u8 };

pub const GAME_MODES = [_]IdLabel{
    .{ .id = "Conquest0", .label = "征服" },
    .{ .id = "Breakthrough0", .label = "行动模式" },
    .{ .id = "Rush0", .label = "突袭" },
    .{ .id = "Domination0", .label = "抢攻" },
    .{ .id = "TeamDeathMatch0", .label = "团队死斗" },
    .{ .id = "Frontlines0", .label = "前线" },
    .{ .id = "AirAssault0", .label = "空中突袭" },
};

pub fn isValidGameMode(mode: []const u8) bool {
    for (GAME_MODES) |m| if (std.mem.eql(u8, m.id, mode)) return true;
    return false;
}

pub const BotSwitchSpec = struct {
    key: []const u8,
    label: []const u8,
    group: []const u8,
    default: bool = true,
};

pub const BOT_SWITCHES = [_]BotSwitchSpec{
    .{ .key = "Combat", .label = "步兵交战", .group = "combat" },
    .{ .key = "Grenades", .label = "使用手雷", .group = "combat" },
    .{ .key = "Mortars", .label = "使用迫击炮", .group = "combat" },
    .{ .key = "BayonetCharge", .label = "刺刀冲锋", .group = "combat" },
    .{ .key = "Support", .label = "医疗与补弹支援", .group = "combat" },
    .{ .key = "ArmorResponse", .label = "反装甲响应", .group = "combat" },
    .{ .key = "DefenderCounterattack", .label = "守方反击", .group = "combat" },
    .{ .key = "Vehicles", .label = "载具系统", .group = "vehicle" },
    .{ .key = "VehicleDeploy", .label = "载具部署", .group = "vehicle" },
    .{ .key = "VehicleDrive", .label = "AI 驾驶载具", .group = "vehicle" },
    .{ .key = "Aircraft", .label = "飞机系统", .group = "vehicle" },
    .{ .key = "AircraftCombat", .label = "空战交火", .group = "vehicle" },
    .{ .key = "Cavalry", .label = "骑兵", .group = "vehicle" },
    .{ .key = "Behemoths", .label = "战争巨兽", .group = "vehicle" },
    .{ .key = "WaterTransport", .label = "水上载具", .group = "vehicle" },
    .{ .key = "AutoBoard", .label = "自动登车", .group = "vehicle" },
    .{ .key = "Navigate", .label = "路径导航", .group = "nav" },
    .{ .key = "Traverse", .label = "翻越障碍", .group = "nav" },
    .{ .key = "SwimAssault", .label = "涉水突击", .group = "nav" },
    .{ .key = "MajorRoutes", .label = "主干路线推进", .group = "nav" },
};

pub const FieldType = enum { bool, int, @"enum", weapon_ids, gadget_ids };

pub const MatchFieldSpec = struct {
    section: []const u8,
    key: []const u8,
    field_type: FieldType,
    choices: []const []const u8 = &.{},
    min: i64 = 0,
    max: i64 = 0,
    step: i64 = 1,
    default_int: i64 = 0,
    default_bool: bool = false,
    default_str: []const u8 = "",
    sync: []const u8,
    label: []const u8,
};

const GAME_MODE_CHOICES = [_][]const u8{
    "Conquest0", "Breakthrough0", "Rush0", "Domination0", "TeamDeathMatch0", "Frontlines0", "AirAssault0",
};

pub const MATCH_FIELDS = [_]MatchFieldSpec{
    .{ .section = "Match", .key = "Mode", .field_type = .@"enum", .choices = &GAME_MODE_CHOICES, .default_str = "Conquest0", .sync = "restart", .label = "游戏模式" },
    .{ .section = "Match", .key = "UseDedicatedServer", .field_type = .bool, .default_bool = false, .sync = "restart", .label = "使用独立服务器模式" },
    .{ .section = "Bots", .key = "Count", .field_type = .int, .min = 0, .max = protocol.MAX_BOTS, .default_int = 63, .sync = "restart", .label = "人机数量" },
    .{ .section = "Bots", .key = "Squad", .field_type = .int, .min = 0, .max = 32, .default_int = 0, .sync = "restart", .label = "小队上限 (0=原版)" },
    .{ .section = "Bots", .key = "AimErrorPercent", .field_type = .int, .min = 0, .max = 400, .default_int = 100, .sync = "live", .label = "人机瞄准误差 (%)" },
    .{ .section = "Bots", .key = "MaxVehicleCrewPerTeam", .field_type = .int, .min = 0, .max = 255, .default_int = 0, .sync = "restart", .label = "每队载具车组上限 (0=不限)" },
    .{ .section = "Player", .key = "UnlockAll", .field_type = .bool, .default_bool = true, .sync = "restart", .label = "解锁全武器与装备" },
    .{ .section = "Network", .key = "Enable60Hz", .field_type = .bool, .default_bool = false, .sync = "restart", .label = "启用 60Hz 服务器刷新率" },
};

pub const OpsFieldSpec = struct {
    key: []const u8,
    label: []const u8,
    min: i64,
    max: i64,
    default: i64 = -1,
    stock: i64 = -1,
    sync: []const u8 = "restart",
};

pub const OPERATIONS_FIELDS = [_]OpsFieldSpec{
    .{ .key = "InitialTickets", .label = "初始兵力票数", .min = 1, .max = 65535 },
    .{ .key = "Battalion2Tickets", .label = "第 2 营兵力", .min = 1, .max = 65535 },
    .{ .key = "Battalion3Tickets", .label = "第 3 营兵力", .min = 1, .max = 65535 },
    .{ .key = "Battalion4Tickets", .label = "第 4 营兵力", .min = 1, .max = 65535 },
    .{ .key = "SectorMinimumTickets", .label = "推进后保底兵力", .min = 0, .max = 65535 },
    .{ .key = "RetreatKillTickets", .label = "击杀撤退守军奖励票数", .min = 0, .max = 65535 },
};

pub const EliteSpec = struct {
    id: []const u8,
    bit: u32,
    label: []const u8,
};

pub const ELITE_CLASSES = [_]EliteSpec{
    .{ .id = "Sentry", .bit = 1, .label = "哨兵 (MG 08/15)" },
    .{ .id = "Flamethrower", .bit = 2, .label = "喷火兵" },
    .{ .id = "AntiTank", .bit = 4, .label = "坦克猎手" },
    .{ .id = "Raider", .bit = 8, .label = "战壕奇兵" },
    .{ .id = "Runner", .bit = 16, .label = "入侵者" },
    .{ .id = "SentrySMG", .bit = 32, .label = "冲锋枪哨兵 (Villar Perosa)" },
};

pub const ClaimItem = struct { key: []const u8, label: []const u8 };
pub const ClaimGroup = struct { id: []const u8, label: []const u8, items: []const ClaimItem };

fn claimItemsForGroup(comptime group: protocol.ClaimUiGroup) []const ClaimItem {
    comptime {
        var count: usize = 0;
        for (protocol.VEHICLE_CLAIMS) |entry| {
            if (entry.ui_group == group) count += 1;
        }
        var items: [count]ClaimItem = undefined;
        var i: usize = 0;
        for (protocol.VEHICLE_CLAIMS) |entry| {
            if (entry.ui_group == group) {
                items[i] = .{ .key = entry.key, .label = entry.label };
                i += 1;
            }
        }
        const final = items;
        return &final;
    }
}

pub const VEHICLE_CLAIM_GROUPS = [_]ClaimGroup{
    .{ .id = "ground", .label = "地面载具与战马", .items = claimItemsForGroup(.ground) },
    .{ .id = "air", .label = "飞机与飞艇", .items = claimItemsForGroup(.air) },
    .{ .id = "naval", .label = "舰艇与战争巨兽", .items = claimItemsForGroup(.naval) },
    .{ .id = "fixed", .label = "固定武器", .items = claimItemsForGroup(.fixed) },
};

pub const OfflineFieldSpec = struct {
    key: []const u8,
    field_type: FieldType,
    choices: []const []const u8 = &.{},
    min: i64 = 0,
    max: i64 = 0,
    step: i64 = 1,
    default_int: i64 = 0,
    default_bool: bool = false,
    default_str: []const u8 = "",
    sync: []const u8,
    group: []const u8,
    label: []const u8,
    desc: ?[]const u8 = null,
};

const FACTION_CHOICES = [_][]const u8{ "off", "loose", "strict" };
const TEAM1_CHOICES = [_][]const u8{ "entente", "central" };

pub const OFFLINE_AI_BASE_FIELDS = [_]OfflineFieldSpec{
    .{ .key = "ElitePlayers", .field_type = .bool, .default_bool = true, .sync = "restart", .group = "elite", .label = "玩家部署界面选精英兵", .desc = "无需 Frosty，部署界面直接显示当前地图精英职业" },
    .{ .key = "EliteBots", .field_type = .bool, .default_bool = true, .sync = "respawn", .group = "elite", .label = "启用人机精英兵", .desc = "AI 步兵按配额与冷却部署地图精英兵" },
    .{ .key = "ElitePerTeam", .field_type = .int, .min = 1, .max = 8, .default_int = 1, .sync = "respawn", .group = "elite", .label = "每队人机精英兵上限" },
    .{ .key = "EliteCooldown", .field_type = .int, .min = 0, .max = 900, .default_int = 120, .sync = "respawn", .group = "elite", .label = "精英兵名额冷却 (秒)" },
    .{ .key = "EliteMask", .field_type = .int, .min = 0, .max = 63, .default_int = 63, .sync = "respawn", .group = "elite", .label = "允许的精英职业掩码" },

    .{ .key = "class_weight_assault", .field_type = .int, .min = 0, .max = 100, .default_int = 25, .sync = "respawn", .group = "infantry", .label = "突击兵权重" },
    .{ .key = "class_weight_medic", .field_type = .int, .min = 0, .max = 100, .default_int = 25, .sync = "respawn", .group = "infantry", .label = "医疗兵权重" },
    .{ .key = "class_weight_support", .field_type = .int, .min = 0, .max = 100, .default_int = 25, .sync = "respawn", .group = "infantry", .label = "支援兵权重" },
    .{ .key = "class_weight_scout", .field_type = .int, .min = 0, .max = 100, .default_int = 25, .sync = "respawn", .group = "infantry", .label = "侦察兵权重" },
    .{ .key = "faction_weapons", .field_type = .@"enum", .choices = &FACTION_CHOICES, .default_str = "off", .sync = "respawn", .group = "infantry", .label = "阵营历史武器限制", .desc = "off=不限，loose=优先本阵营，strict=严格禁止敌对武器" },
    .{ .key = "team1_faction", .field_type = .@"enum", .choices = &TEAM1_CHOICES, .default_str = "entente", .sync = "respawn", .group = "infantry", .label = "队伍 1 阵营归属" },
    .{ .key = "prefer_antitank_gadgets", .field_type = .bool, .default_bool = false, .sync = "respawn", .group = "infantry", .label = "突击兵优先带反坦克装备" },
    .{ .key = "prefer_ammo_crate", .field_type = .bool, .default_bool = false, .sync = "respawn", .group = "infantry", .label = "支援兵优先带弹药箱" },
    .{ .key = "prefer_smoke_grenade", .field_type = .int, .min = 0, .max = 100, .default_int = 0, .sync = "respawn", .group = "infantry", .label = "步兵带烟雾弹概率 (%)" },
    .{ .key = "banned_weapons", .field_type = .weapon_ids, .default_str = "", .sync = "respawn", .group = "bans", .label = "禁用武器列表" },
    .{ .key = "banned_gadgets", .field_type = .gadget_ids, .default_str = "", .sync = "respawn", .group = "bans", .label = "禁用装备与手雷列表" },

    .{ .key = "AimErrorBoost", .field_type = .bool, .default_bool = false, .sync = "live", .group = "combat", .label = "强化瞄准误差 (散布/跟枪延迟/停火间隔)", .desc = "当 AimErrorPercent > 100 时生效，削弱人机锁头感" },
    .{ .key = "shotgun_reaction_ms", .field_type = .int, .min = 0, .max = 800, .step = 10, .default_int = 0, .sync = "live", .group = "combat", .label = "近战霰弹首枪反应延迟 (ms)", .desc = "8 米内人机持霰弹枪发现玩家后的首枪延迟" },
    .{ .key = "smoke_sight", .field_type = .bool, .default_bool = false, .sync = "live", .group = "combat", .label = "烟雾遮挡人机视线", .desc = "手雷/迫击炮烟雾阻断 AI 视线，防止隔烟锁人" },
    .{ .key = "CavalryFocusLimit", .field_type = .int, .min = 0, .max = 8, .default_int = 3, .sync = "live", .group = "cavalry", .label = "骑兵同时被步兵集火上限 (0=不限)" },
    .{ .key = "HorseAimPercent", .field_type = .int, .min = 0, .max = 100, .default_int = 65, .sync = "live", .group = "cavalry", .label = "步兵瞄准马身而非骑手概率 (%)" },
    .{ .key = "CavalryLagMs", .field_type = .int, .min = 0, .max = 350, .step = 5, .default_int = 160, .sync = "live", .group = "cavalry", .label = "步兵追踪高速骑兵跟枪滞后 (ms)" },

    .{ .key = "soldier_damage_percent", .field_type = .int, .min = 50, .max = 200, .step = 5, .default_int = 100, .sync = "live", .group = "damage", .label = "全局步兵伤害倍率 (%)" },
    .{ .key = "player_damage_dealt_percent", .field_type = .int, .min = 25, .max = 300, .step = 5, .default_int = 100, .sync = "live", .group = "damage", .label = "玩家对人机伤害倍率 (%)" },
    .{ .key = "player_damage_taken_percent", .field_type = .int, .min = 25, .max = 300, .step = 5, .default_int = 100, .sync = "live", .group = "damage", .label = "玩家承受伤害倍率 (%)" },
    .{ .key = "ai_damage_percent", .field_type = .int, .min = 25, .max = 300, .step = 5, .default_int = 100, .sync = "live", .group = "damage", .label = "人机互伤倍率 (%)" },

    .{ .key = "TeamPriority", .field_type = .bool, .default_bool = true, .sync = "live", .group = "vehicle", .label = "允许 F10 实时换边与满员换队" },
    .{ .key = "SeatPriority", .field_type = .bool, .default_bool = true, .sync = "live", .group = "vehicle", .label = "载具换座优先 (F1–F8 换座 / F9 巨兽)", .desc = "F1–F8 换座、F9 登乘/离开巨兽；全局按 Alt+B 召唤己方巨兽、Alt+Shift+B 召唤敌方巨兽（部署界面与战场内均可用）" },
    .{ .key = "DriverDelay", .field_type = .int, .min = 0, .max = 5000, .step = 100, .default_int = 1500, .sync = "live", .group = "vehicle", .label = "离开驾驶位后人机接管延迟 (ms)" },
    .{ .key = "GlobalDriver", .field_type = .bool, .default_bool = false, .sync = "live", .group = "vehicle", .label = "全局允许人机接管空置地面载具" },
    .{ .key = "FixedYield", .field_type = .bool, .default_bool = false, .sync = "live", .group = "vehicle", .label = "长按 E 请求友军人机让出固定武器" },
    .{ .key = "vehicle_spawn_grace_ms", .field_type = .int, .min = 0, .max = 30000, .step = 500, .default_int = protocol.DEFAULT_VEHICLE_SPAWN_GRACE_MS, .sync = "live", .group = "vehicle", .label = "己方载具刷新优先保护时间 (ms)" },

    .{ .key = "RespawnEnabled", .field_type = .bool, .default_bool = false, .sync = "restart", .group = "respawn", .label = "自定义全局重生时间 (需附带启动参数)" },
    .{ .key = "RespawnSeconds", .field_type = .int, .min = 1, .max = 60, .default_int = 15, .sync = "restart", .group = "respawn", .label = "重生基准时间 (秒，原版 15 秒)" },
    .{ .key = "bot_extra_seconds", .field_type = .int, .min = 0, .max = 86400, .default_int = 0, .sync = "live", .group = "respawn", .label = "人机额外重生延迟 (秒)" },
    .{ .key = "RandomBotNames", .field_type = .bool, .default_bool = true, .sync = "restart", .group = "names", .label = "随机化人机代号 (使用 bf1bot_names.txt)" },
    .{ .key = "SampleMovement", .field_type = .bool, .default_bool = false, .sync = "live", .group = "telemetry", .label = "采样人机移动与性能日志" },
    .{ .key = "observe_combat", .field_type = .bool, .default_bool = false, .sync = "live", .group = "telemetry", .label = "记录战斗伤害命中事件" },

    .{ .key = "EngineProcessors", .field_type = .int, .min = 0, .max = 24, .step = 4, .default_int = 0, .sync = "restart", .group = "perf", .label = "引擎工作线程数 (0=自动，需启动参数)" },
};

pub const CLAIM_COUNT: usize = protocol.CLAIM_COUNT;

pub const OFFLINE_AI_FIELDS: [OFFLINE_AI_BASE_FIELDS.len + CLAIM_COUNT]OfflineFieldSpec = blk: {
    var out: [OFFLINE_AI_BASE_FIELDS.len + CLAIM_COUNT]OfflineFieldSpec = undefined;
    for (OFFLINE_AI_BASE_FIELDS, 0..) |f, i| out[i] = f;
    for (protocol.VEHICLE_CLAIMS, 0..) |it, idx| {
        out[OFFLINE_AI_BASE_FIELDS.len + idx] = .{
            .key = it.key,
            .field_type = .int,
            .min = 0,
            .max = 100,
            .step = 5,
            .default_int = 100,
            .sync = "live",
            .group = "claims",
            .label = it.label,
        };
    }
    break :blk out;
};

pub const FamilyEntry = struct { id: []const u8, name: []const u8 };
pub const FamilyGroup = struct { group: []const u8, items: []const FamilyEntry };

pub const WEAPON_FAMILIES = [_]FamilyGroup{
    .{
        .group = "突击兵主武器",
        .items = &.{
            .{ .id = "MP18", .name = "MP 18" },                       .{ .id = "Automatico1918", .name = "Automatico M1918" },
            .{ .id = "Hellriegel1915", .name = "Hellriegel 1915" },   .{ .id = "SMG0818", .name = "SMG 08/18" },
            .{ .id = "Ribeyrolles", .name = "利贝罗勒 1918" },
            .{ .id = "BerettaM1918", .name = "M1918 战壕卡宾" },
            .{ .id = "MaschinenpistoleM1912", .name = "M1912/P.16" },
            .{ .id = "RSC_SMG", .name = "RSC 冲锋枪" },
            .{ .id = "Annihilator", .name = "歼灭者" },
            .{ .id = "WinchesterM1897", .name = "M97 战壕霰弹" },
            .{ .id = "RemingtonM10", .name = "Model 10-A" },
            .{ .id = "BrowningA5", .name = "12G 自动霰弹" },
            .{ .id = "Sjorgren", .name = "舍格伦惯性" },
            .{ .id = "Model1900", .name = "Model 1900" },
        },
    },
    .{
        .group = "医疗兵主武器",
        .items = &.{
            .{ .id = "CeiRigotti", .name = "Cei-Rigotti" },
            .{ .id = "Mondragon", .name = "蒙德拉贡" },
            .{ .id = "Selbstlader1916", .name = "Selbstlader M1916" },
            .{ .id = "Selbstlader1906", .name = "Selbstlader 1906" },
            .{ .id = "RemingtonModel8", .name = "Autoloading 8" },
            .{ .id = "M1907SL", .name = "M1907 半自动" },
            .{ .id = "RSC1917", .name = "RSC 1917" },
            .{ .id = "FedorovAvtomat", .name = "费德洛夫自动步枪" },
            .{ .id = "GeneralLiu", .name = "刘将军步枪" },
            .{ .id = "FarquharHill", .name = "法夸尔-希尔" },
            .{ .id = "HowellAutomatic", .name = "豪威尔自动步枪" },
        },
    },
    .{
        .group = "支援兵主武器",
        .items = &.{
            .{ .id = "LewisGun", .name = "路易士机枪" },
            .{ .id = "HotchkissM1909", .name = "贝内特·梅西耶 M1909" },
            .{ .id = "MadsenMG", .name = "麦德森机枪" },
            .{ .id = "MG15nA", .name = "MG15 n.A." },
            .{ .id = "BARM1918", .name = "BAR M1918" },
            .{ .id = "HuotAutomatic", .name = "休奥特自动步枪" },
            .{ .id = "Chauchat", .name = "绍沙轻机枪" },
            .{ .id = "ParabellumMG14", .name = "帕拉贝伦 MG14/17" },
            .{ .id = "PerinoModel1908", .name = "佩里诺 1908" },
            .{ .id = "BrowningM1917", .name = "勃朗宁 M1917" },
            .{ .id = "MG0818", .name = "lMG 08/18" },
            .{ .id = "BurtonLMR", .name = "伯顿 LMR" },
        },
    },
    .{
        .group = "侦察兵主武器",
        .items = &.{
            .{ .id = "SMLE", .name = "SMLE MKIII" },       .{ .id = "Gewehr98", .name = "Gewehr 98" },
            .{ .id = "GewehrM95", .name = "Gewehr M.95" }, .{ .id = "SpringfieldM1903", .name = "M1903" },
            .{ .id = "Russian1895", .name = "俄国 1895" },
            .{ .id = "MartiniHenry", .name = "马提尼-亨利" },
            .{ .id = "Lebel1886", .name = "勒贝尔 1886" },
            .{ .id = "MosinNagant", .name = "莫辛-纳甘 M91" },
            .{ .id = "VetterliVitali", .name = "维特利-维塔利" },
            .{ .id = "Type38Arisaka", .name = "三八式步枪" },
            .{ .id = "CarcanoM91", .name = "卡尔卡诺 M91" },
            .{ .id = "RossMkIII", .name = "罗斯 MkIII" },
            .{ .id = "Enfield1917", .name = "M1917 恩菲尔德" },
        },
    },
    .{
        .group = "手枪家族",
        .items = &.{
            .{ .id = "ColtM1911", .name = "M1911" },  .{ .id = "LugerP08", .name = "P08" },
            .{ .id = "Mle1903", .name = "Mle 1903" }, .{ .id = "C93", .name = "C93" },
            .{ .id = "MauserC96", .name = "C96" },
            .{ .id = "AutoRevolver", .name = "自动左轮" },
            .{ .id = "Bodeo1889", .name = "博德奥 1889" },
            .{ .id = "MarsAutomatic", .name = "火星自动手枪" },
            .{ .id = "FrommerStop", .name = "弗罗默手枪" },
            .{ .id = "Obrez", .name = "Obrez 手枪" },
            .{ .id = "WebleyMkVI", .name = "Mk VI 左轮" },
            .{ .id = "Peacekeeper", .name = "维和左轮" },
        },
    },
};

pub const GADGET_FOLDERS = [_]FamilyGroup{
    .{
        .group = "常用整类禁用",
        .items = &.{
            .{ .id = "TripWire", .name = "绊雷 (全类型)" },
            .{ .id = "Mortar", .name = "迫击炮 (HE/空爆)" },
            .{ .id = "FlareGun", .name = "信号枪 (侦察/闪光)" },
            .{ .id = "Syringe", .name = "医疗注射器" },
            .{ .id = "MedicBag", .name = "医疗箱" },
            .{ .id = "Bandages", .name = "绷带包" },
            .{ .id = "AmmoCrate", .name = "弹药箱" },
            .{ .id = "AmmoPouch", .name = "弹药包" },
            .{ .id = "ATGrenade", .name = "反坦克手雷" },
            .{ .id = "ATMine", .name = "反坦克地雷" },
            .{ .id = "Dynamite", .name = "炸药" },
            .{ .id = "BreechGun", .name = "反坦克火箭炮" },
            .{ .id = "Crossbow", .name = "十字弓榴弹" },
            .{ .id = "LimpetCharge", .name = "吸附地雷" },
            .{ .id = "Wrench", .name = "维修工具" },
            .{ .id = "KBullet", .name = "K 弹" },
            .{ .id = "SniperDecoy", .name = "狙击手诱饵" },
            .{ .id = "SniperShield", .name = "狙击手护盾" },
            .{ .id = "TrenchPeriscope", .name = "战壕潜望镜" },
        },
    },
};

// Built-in presets JSON literal (identical to Python schema.BUILTIN_PRESETS)
pub const BUILTIN_PRESETS_JSON =
    \\[{"id":"default","name":"步兵与载具（默认推荐）","description":"步兵、载具、精英兵与支援全开，保留原版 100% 瞄准误差与伤害。","patch":{"match":{"AimErrorPercent":100},"switches":{"Combat":true,"Grenades":true,"Mortars":true,"BayonetCharge":true,"Support":true,"ArmorResponse":true,"DefenderCounterattack":true,"Vehicles":true,"VehicleDeploy":true,"VehicleDrive":true,"Aircraft":true,"AircraftCombat":true,"Cavalry":true,"Behemoths":true,"WaterTransport":true,"AutoBoard":true,"Navigate":true,"Traverse":true,"SwimAssault":true,"MajorRoutes":true},"offline":{"AimErrorBoost":false,"smoke_sight":false,"prefer_smoke_grenade":0,"soldier_damage_percent":100,"player_damage_dealt_percent":100,"player_damage_taken_percent":100,"ai_damage_percent":100}}},
    \\{"id":"relaxed","name":"温和降强度","description":"提高人机瞄准误差至 175% 并开启散布/停火增强，减缓反步兵与霰弹瞬秒压力。","patch":{"match":{"AimErrorPercent":175},"offline":{"AimErrorBoost":true,"shotgun_reaction_ms":350,"smoke_sight":true,"CavalryFocusLimit":2,"player_damage_taken_percent":80}}},
    \\{"id":"infantry_only","name":"纯步兵清爽","description":"关闭所有载具、飞机、迫击炮与巨兽，聚焦高节奏步兵拉锯战。","patch":{"switches":{"Vehicles":false,"VehicleDeploy":false,"VehicleDrive":false,"Aircraft":false,"AircraftCombat":false,"Cavalry":false,"Behemoths":false,"WaterTransport":false,"Mortars":false},"offline":{"banned_gadgets":"Mortar,TripWire"}}},
    \\{"id":"smoke_warfare","name":"高氛围烟雾混战","description":"85% 步兵携带烟雾弹并开启烟雾遮挡视线，营造高沉浸堑壕推进。","patch":{"match":{"AimErrorPercent":120},"offline":{"smoke_sight":true,"prefer_smoke_grenade":85,"prefer_antitank_gadgets":true,"AimErrorBoost":true}}},
    \\{"id":"training","name":"靶场训练局","description":"人机瞄准误差拉满 400%，玩家承伤降至 25%，适合练枪或测试地图/载具。","patch":{"match":{"AimErrorPercent":400},"offline":{"AimErrorBoost":true,"shotgun_reaction_ms":600,"player_damage_taken_percent":25,"player_damage_dealt_percent":150}}},
    \\{"id":"historical","name":"历史阵营武器","description":"按协约国 / 同盟国严格匹配步兵主副武器，配合随机化代号与烟雾遮挡。","patch":{"offline":{"faction_weapons":"strict","smoke_sight":true,"RandomBotNames":true,"prefer_smoke_grenade":35}}}]
;

// ---- Dynamic validated Config representation ----

pub const Value = union(enum) {
    bool: bool,
    int: i64,
    str: []const u8,

    pub fn eql(a: Value, b: Value) bool {
        return switch (a) {
            .bool => |av| switch (b) {
                .bool => |bv| av == bv,
                else => false,
            },
            .int => |av| switch (b) {
                .int => |bv| av == bv,
                else => false,
            },
            .str => |av| switch (b) {
                .str => |bv| std.mem.eql(u8, av, bv),
                else => false,
            },
        };
    }

    pub fn writeJson(self: Value, w: anytype) !void {
        switch (self) {
            .bool => |v| try w.writeAll(if (v) "true" else "false"),
            .int => |v| try w.print("{d}", .{v}),
            .str => |v| try w.print("{f}", .{std.json.fmt(v, .{})}),
        }
    }

    pub fn formatIni(self: Value, arena: std.mem.Allocator) ![]const u8 {
        return switch (self) {
            .bool => |v| if (v) "1" else "0",
            .int => |v| try std.fmt.allocPrint(arena, "{d}", .{v}),
            .str => |v| v,
        };
    }
};

pub const Config = struct {
    match: [MATCH_FIELDS.len]Value,
    switches: [BOT_SWITCHES.len]bool,
    operations: [OPERATIONS_FIELDS.len]i64,
    offline: [OFFLINE_AI_FIELDS.len]Value,

    pub fn defaults() Config {
        var c: Config = undefined;
        for (MATCH_FIELDS, 0..) |f, i| {
            c.match[i] = switch (f.field_type) {
                .bool => .{ .bool = f.default_bool },
                .int => .{ .int = f.default_int },
                else => .{ .str = f.default_str },
            };
        }
        for (BOT_SWITCHES, 0..) |s, i| c.switches[i] = s.default;
        for (OPERATIONS_FIELDS, 0..) |f, i| c.operations[i] = f.default;
        for (OFFLINE_AI_FIELDS, 0..) |f, i| {
            c.offline[i] = switch (f.field_type) {
                .bool => .{ .bool = f.default_bool },
                .int => .{ .int = f.default_int },
                else => .{ .str = f.default_str },
            };
        }
        return c;
    }

    pub fn getMatch(self: *const Config, key: []const u8) ?Value {
        for (MATCH_FIELDS, 0..) |f, i| if (std.mem.eql(u8, f.key, key)) return self.match[i];
        return null;
    }

    pub fn getOffline(self: *const Config, key: []const u8) ?Value {
        for (OFFLINE_AI_FIELDS, 0..) |f, i| if (std.mem.eql(u8, f.key, key)) return self.offline[i];
        return null;
    }

    pub fn writeJson(self: *const Config, w: anytype) !void {
        try w.writeAll("{\"match\":{");
        for (MATCH_FIELDS, 0..) |f, i| {
            if (i != 0) try w.writeByte(',');
            try w.print("{f}:", .{std.json.fmt(f.key, .{})});
            try self.match[i].writeJson(w);
        }
        try w.writeAll("},\"switches\":{");
        for (BOT_SWITCHES, 0..) |s, i| {
            if (i != 0) try w.writeByte(',');
            try w.print("{f}:{s}", .{ std.json.fmt(s.key, .{}), if (self.switches[i]) "true" else "false" });
        }
        try w.writeAll("},\"operations\":{");
        for (OPERATIONS_FIELDS, 0..) |f, i| {
            if (i != 0) try w.writeByte(',');
            try w.print("{f}:{d}", .{ std.json.fmt(f.key, .{}), self.operations[i] });
        }
        try w.writeAll("},\"offline\":{");
        for (OFFLINE_AI_FIELDS, 0..) |f, i| {
            if (i != 0) try w.writeByte(',');
            try w.print("{f}:", .{std.json.fmt(f.key, .{})});
            try self.offline[i].writeJson(w);
        }
        try w.writeAll("}}");
    }
};

pub const ValidationError = struct {
    message: []const u8,
};

pub fn isValidIdToken(tok: []const u8) bool {
    if (tok.len == 0 or tok.len > 63) return false;
    for (tok) |c| {
        const ok = (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
            (c >= '0' and c <= '9') or c == '_' or c == '-';
        if (!ok) return false;
    }
    return true;
}

pub fn parseIdList(arena: std.mem.Allocator, text: []const u8, max_items: usize, err_out: *?[]const u8) ![]const u8 {
    // Replace Chinese comma "，" (UTF-8: 0xEF 0xBC 0x8C) with ASCII ','
    var normalized: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (i + 3 <= text.len and text[i] == 0xEF and text[i + 1] == 0xBC and text[i + 2] == 0x8C) {
            try normalized.append(arena, ',');
            i += 3;
        } else {
            try normalized.append(arena, text[i]);
            i += 1;
        }
    }

    var cleaned: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, normalized.items, ',');
    while (it.next()) |raw| {
        const p = std.mem.trim(u8, raw, " \t\r\n");
        if (p.len == 0) continue;
        if (!isValidIdToken(p)) {
            err_out.* = try std.fmt.allocPrint(arena, "非法 ID: '{s}'（仅允许字母/数字/_/-，最长 63 字符）", .{p});
            return error.InvalidInput;
        }
        var dup = false;
        for (cleaned.items) |existing| {
            if (std.ascii.eqlIgnoreCase(existing, p)) {
                dup = true;
                break;
            }
        }
        if (!dup) try cleaned.append(arena, try arena.dupe(u8, p));
    }
    if (cleaned.items.len > max_items) {
        err_out.* = try std.fmt.allocPrint(arena, "条目数超过上限 ({d})", .{max_items});
        return error.InvalidInput;
    }
    return try std.mem.join(arena, ",", cleaned.items);
}

fn safeFloatToInt(f: f64) ?i64 {
    if (!std.math.isFinite(f)) return null;
    const r = @round(f);
    if (r < -9_007_199_254_740_991.0 or r > 9_007_199_254_740_991.0) return null;
    return @intFromFloat(r);
}

fn coerceJsonValue(
    arena: std.mem.Allocator,
    ftype: FieldType,
    label: []const u8,
    min: i64,
    max: i64,
    choices: []const []const u8,
    jv: std.json.Value,
    err_out: *?[]const u8,
) !Value {
    switch (ftype) {
        .bool => {
            switch (jv) {
                .bool => |b| return .{ .bool = b },
                .integer => |iv| if (iv == 0 or iv == 1) return .{ .bool = iv == 1 },
                .string => |s| {
                    const tr = std.mem.trim(u8, s, " \t\r\n");
                    if (std.ascii.eqlIgnoreCase(tr, "1") or std.ascii.eqlIgnoreCase(tr, "true")) return .{ .bool = true };
                    if (std.ascii.eqlIgnoreCase(tr, "0") or std.ascii.eqlIgnoreCase(tr, "false")) return .{ .bool = false };
                },
                else => {},
            }
            err_out.* = try std.fmt.allocPrint(arena, "{s} 必须是布尔值", .{label});
            return error.InvalidInput;
        },
        .int => {
            const iv: i64 = switch (jv) {
                .integer => |n| n,
                .float => |f| safeFloatToInt(f) orelse {
                    err_out.* = try std.fmt.allocPrint(arena, "{s} 数值无效", .{label});
                    return error.InvalidInput;
                },
                else => {
                    err_out.* = try std.fmt.allocPrint(arena, "{s} 必须是整数", .{label});
                    return error.InvalidInput;
                },
            };
            if (iv < min or iv > max) {
                err_out.* = try std.fmt.allocPrint(arena, "{s} 超出范围 ({d}..{d})", .{ label, min, max });
                return error.InvalidInput;
            }
            return .{ .int = iv };
        },
        .@"enum" => {
            if (jv == .string) {
                for (choices) |c| {
                    if (std.mem.eql(u8, jv.string, c)) return .{ .str = c };
                }
            }
            err_out.* = try std.fmt.allocPrint(arena, "{s} 取值非法", .{label});
            return error.InvalidInput;
        },
        .weapon_ids => {
            const s: []const u8 = switch (jv) {
                .string => |str| str,
                .null => "",
                else => {
                    err_out.* = try std.fmt.allocPrint(arena, "{s} 必须是字符串", .{label});
                    return error.InvalidInput;
                },
            };
            return .{ .str = try parseIdList(arena, s, 256, err_out) };
        },
        .gadget_ids => {
            const s: []const u8 = switch (jv) {
                .string => |str| str,
                .null => "",
                else => {
                    err_out.* = try std.fmt.allocPrint(arena, "{s} 必须是字符串", .{label});
                    return error.InvalidInput;
                },
            };
            return .{ .str = try parseIdList(arena, s, 64, err_out) };
        },
    }
}

pub fn validateConfig(arena: std.mem.Allocator, root: std.json.Value, err_out: *?[]const u8) !Config {
    var base = Config.defaults();
    if (root != .object) {
        err_out.* = "配置必须是 JSON 对象";
        return error.InvalidInput;
    }

    if (root.object.get("match")) |m_val| {
        if (m_val == .object) {
            for (MATCH_FIELDS, 0..) |spec, i| {
                if (m_val.object.get(spec.key)) |v| {
                    base.match[i] = try coerceJsonValue(arena, spec.field_type, spec.label, spec.min, spec.max, spec.choices, v, err_out);
                }
            }
        }
    }

    if (root.object.get("switches")) |sw_val| {
        if (sw_val == .object) {
            for (BOT_SWITCHES, 0..) |sw, i| {
                if (sw_val.object.get(sw.key)) |v| {
                    base.switches[i] = switch (v) {
                        .bool => |b| b,
                        .integer => |n| n != 0,
                        else => sw.default,
                    };
                }
            }
        }
    }

    if (root.object.get("operations")) |op_val| {
        if (op_val == .object) {
            for (OPERATIONS_FIELDS, 0..) |spec, i| {
                if (op_val.object.get(spec.key)) |v| {
                    const iv: i64 = switch (v) {
                        .integer => |n| n,
                        .float => |f| safeFloatToInt(f) orelse {
                            err_out.* = try std.fmt.allocPrint(arena, "{s} 数值无效", .{spec.label});
                            return error.InvalidInput;
                        },
                        else => {
                            err_out.* = try std.fmt.allocPrint(arena, "{s} 必须是整数", .{spec.label});
                            return error.InvalidInput;
                        },
                    };
                    if (iv != spec.stock and (iv < spec.min or iv > spec.max)) {
                        err_out.* = try std.fmt.allocPrint(arena, "{s} 需为 -1（原版）或 {d}..{d}", .{ spec.label, spec.min, spec.max });
                        return error.InvalidInput;
                    }
                    base.operations[i] = iv;
                }
            }
        }
    }

    if (root.object.get("offline")) |ai_val| {
        if (ai_val == .object) {
            for (OFFLINE_AI_FIELDS, 0..) |spec, i| {
                if (ai_val.object.get(spec.key)) |v| {
                    base.offline[i] = try coerceJsonValue(arena, spec.field_type, spec.label, spec.min, spec.max, spec.choices, v, err_out);
                }
            }
        }
    }

    const w_sum = base.getOffline("class_weight_assault").?.int +
        base.getOffline("class_weight_medic").?.int +
        base.getOffline("class_weight_support").?.int +
        base.getOffline("class_weight_scout").?.int;
    if (w_sum <= 0) {
        err_out.* = "四个步兵兵种权重不能全部为 0";
        return error.InvalidInput;
    }

    return base;
}

pub fn loadDefaultNames(arena: std.mem.Allocator) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, DEFAULT_NAMES_RAW, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len > 0) try list.append(arena, line);
    }
    return list.items;
}

fn fieldTypeName(t: FieldType) []const u8 {
    return switch (t) {
        .bool => "bool",
        .int => "int",
        .@"enum" => "enum",
        .weapon_ids => "weapon_ids",
        .gadget_ids => "gadget_ids",
    };
}

pub fn writeSchemaJson(w: anytype) !void {
    try w.writeAll("{\"modes\":");
    try w.print("{f}", .{std.json.fmt(&GAME_MODES, .{})});

    try w.writeAll(",\"bot_switches\":");
    try w.print("{f}", .{std.json.fmt(&BOT_SWITCHES, .{})});

    try w.writeAll(",\"match_fields\":[");
    for (MATCH_FIELDS, 0..) |f, i| {
        if (i != 0) try w.writeByte(',');
        try w.print("{{\"section\":{f},\"key\":{f},\"type\":{f},\"sync\":{f},\"label\":{f},\"default\":", .{
            std.json.fmt(f.section, .{}),
            std.json.fmt(f.key, .{}),
            std.json.fmt(fieldTypeName(f.field_type), .{}),
            std.json.fmt(f.sync, .{}),
            std.json.fmt(f.label, .{}),
        });
        switch (f.field_type) {
            .bool => try w.writeAll(if (f.default_bool) "true" else "false"),
            .int => try w.print("{d},\"min\":{d},\"max\":{d},\"step\":{d}", .{ f.default_int, f.min, f.max, f.step }),
            .@"enum" => try w.print("{f},\"choices\":{f}", .{ std.json.fmt(f.default_str, .{}), std.json.fmt(f.choices, .{}) }),
            else => try w.print("{f}", .{std.json.fmt(f.default_str, .{})}),
        }
        try w.writeByte('}');
    }

    try w.writeAll("],\"operations_fields\":");
    try w.print("{f}", .{std.json.fmt(&OPERATIONS_FIELDS, .{})});

    try w.writeAll(",\"elite_classes\":");
    try w.print("{f}", .{std.json.fmt(&ELITE_CLASSES, .{})});

    try w.writeAll(",\"vehicle_claim_groups\":[");
    for (VEHICLE_CLAIM_GROUPS, 0..) |g, gi| {
        if (gi != 0) try w.writeByte(',');
        try w.print("{{\"id\":{f},\"label\":{f},\"items\":[", .{ std.json.fmt(g.id, .{}), std.json.fmt(g.label, .{}) });
        for (g.items, 0..) |it, ii| {
            if (ii != 0) try w.writeByte(',');
            try w.print("[{f},{f}]", .{ std.json.fmt(it.key, .{}), std.json.fmt(it.label, .{}) });
        }
        try w.writeAll("]}");
    }

    try w.writeAll("],\"offline_fields\":[");
    for (OFFLINE_AI_FIELDS, 0..) |f, i| {
        if (i != 0) try w.writeByte(',');
        try w.print("{{\"key\":{f},\"type\":{f},\"sync\":{f},\"group\":{f},\"label\":{f}", .{
            std.json.fmt(f.key, .{}),
            std.json.fmt(fieldTypeName(f.field_type), .{}),
            std.json.fmt(f.sync, .{}),
            std.json.fmt(f.group, .{}),
            std.json.fmt(f.label, .{}),
        });
        if (f.desc) |d| try w.print(",\"desc\":{f}", .{std.json.fmt(d, .{})});
        try w.writeAll(",\"default\":");
        switch (f.field_type) {
            .bool => try w.writeAll(if (f.default_bool) "true" else "false"),
            .int => try w.print("{d},\"min\":{d},\"max\":{d},\"step\":{d}", .{ f.default_int, f.min, f.max, f.step }),
            .@"enum" => try w.print("{f},\"choices\":{f}", .{ std.json.fmt(f.default_str, .{}), std.json.fmt(f.choices, .{}) }),
            else => try w.print("{f}", .{std.json.fmt(f.default_str, .{})}),
        }
        try w.writeByte('}');
    }

    try w.writeAll("],\"presets\":");
    try w.writeAll(BUILTIN_PRESETS_JSON);
    try w.writeAll(",\"defaults\":");
    const def = Config.defaults();
    try def.writeJson(w);
    try w.writeByte('}');
}

pub const CatalogItem = struct {
    id: []const u8,
    name: []const u8,
    short: []const u8,
    faction: []const u8,
    group: []const u8,
};

fn collectEquipment(
    arena: std.mem.Allocator,
    val_opt: ?std.json.Value,
    bucket: *std.ArrayList(CatalogItem),
    group_label: []const u8,
) !void {
    const val = val_opt orelse return;
    if (val != .array) return;
    for (val.array.items) |item| {
        if (item != .object) continue;
        const id_v = item.object.get("id") orelse continue;
        if (id_v != .string or id_v.string.len == 0) continue;
        const name_cn = if (item.object.get("name_cn")) |v| (if (v == .string and v.string.len > 0) v.string else null) else null;
        const name_en = if (item.object.get("name_en")) |v| (if (v == .string and v.string.len > 0) v.string else null) else null;
        const short = if (item.object.get("short")) |v| (if (v == .string) v.string else "") else "";
        const faction = if (item.object.get("faction")) |v| (if (v == .string and v.string.len > 0) v.string else "shared") else "shared";
        try bucket.append(arena, .{
            .id = id_v.string,
            .name = name_cn orelse name_en orelse id_v.string,
            .short = short,
            .faction = faction,
            .group = group_label,
        });
    }
}

pub fn buildCatalogJson(gpa: std.mem.Allocator) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, EQUIPMENT_JSON_RAW, .{});
    var weapons: std.ArrayList(CatalogItem) = .empty;
    var gadgets: std.ArrayList(CatalogItem) = .empty;

    if (parsed == .object) {
        if (parsed.object.get("classes")) |cls_val| {
            if (cls_val == .object) {
                const classes = [_]struct { key: []const u8, label: []const u8 }{
                    .{ .key = "assault", .label = "突击兵" },
                    .{ .key = "medic", .label = "医疗兵" },
                    .{ .key = "support", .label = "支援兵" },
                    .{ .key = "scout", .label = "侦察兵" },
                };
                for (classes) |c| {
                    if (cls_val.object.get(c.key)) |cd| {
                        if (cd == .object) {
                            try collectEquipment(arena, cd.object.get("primary"), &weapons, try std.fmt.allocPrint(arena, "{s}主武器", .{c.label}));
                            try collectEquipment(arena, cd.object.get("sidearms"), &weapons, try std.fmt.allocPrint(arena, "{s}手枪", .{c.label}));
                            try collectEquipment(arena, cd.object.get("gadgets"), &gadgets, try std.fmt.allocPrint(arena, "{s}装备", .{c.label}));
                        }
                    }
                }
            }
        }
        if (parsed.object.get("shared")) |sh_val| {
            if (sh_val == .object) {
                try collectEquipment(arena, sh_val.object.get("sidearms"), &weapons, "通用手枪");
                try collectEquipment(arena, sh_val.object.get("grenades"), &gadgets, "通用手榴弹");
            }
        }
        if (parsed.object.get("elite_classes")) |el_val| {
            if (el_val == .object) {
                const elites_list = [_]struct { key: []const u8, label: []const u8 }{
                    .{ .key = "sentry", .label = "精英-哨兵" },
                    .{ .key = "flame_trooper", .label = "精英-喷火兵" },
                    .{ .key = "trench_raider", .label = "精英-战壕奇兵" },
                    .{ .key = "infiltrator", .label = "精英-入侵者" },
                    .{ .key = "tank_hunter", .label = "精英-坦克猎手" },
                };
                for (elites_list) |e| {
                    try collectEquipment(arena, el_val.object.get(e.key), &weapons, e.label);
                }
            }
        }
    }

    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"weapon_families\":");
    try w.print("{f}", .{std.json.fmt(&WEAPON_FAMILIES, .{})});
    try w.writeAll(",\"gadget_folders\":");
    try w.print("{f}", .{std.json.fmt(&GADGET_FOLDERS, .{})});
    try w.writeAll(",\"weapons\":");
    try w.print("{f}", .{std.json.fmt(weapons.items, .{})});
    try w.writeAll(",\"gadgets\":");
    try w.print("{f}", .{std.json.fmt(gadgets.items, .{})});
    try w.writeByte('}');
    return try aw.toOwnedSlice();
}
