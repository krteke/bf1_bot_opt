//! Elite kit metadata, EBX inspection helpers, and player deploy-screen elite unlocks.

const std = @import("std");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const state = @import("state.zig");
const Addr = mem.Addr;

pub const ELITE_KIND_COUNT: u32 = 6;
pub const ELITE_KIND_SENTRY: u32 = 0;
pub const ELITE_KIND_FLAMETHROWER: u32 = 1;
pub const ELITE_KIND_ANTITANK: u32 = 2;
pub const ELITE_KIND_RAIDER: u32 = 3;
pub const ELITE_KIND_RUNNER: u32 = 4;
pub const ELITE_KIND_SENTRY_SMG: u32 = 5;

pub const elite_names = [ELITE_KIND_COUNT][]const u8{
    "Sentry", "Flamethrower", "AntiTank", "Raider", "Runner", "SentrySMG",
};

pub const elite_ai_paths = [ELITE_KIND_COUNT][]const u8{
    "Gameplay/Weapons/FieldKits/ArmoredLMG/U_MaximMG0815",
    "BF1Bot/EliteDeploy/U_FlameThrower_AI",
    "BF1Bot/EliteDeploy/U_TankGewehr_AI",
    "Gameplay/Weapons/SideArms/SmithWesson/U_SmithWesson",
    "Xpack3/Gameplay/Weapons/MartiniGrenadeLauncher/U_MartiniGrenadeLauncher",
    "Gameplay/Weapons/FieldKits/VillarPerosa/U_VillarPerosa",
};

pub const elite_primary_paths = [ELITE_KIND_COUNT][]const u8{
    "Gameplay/Weapons/FieldKits/ArmoredLMG/U_MaximMG0815",
    "Gameplay/Weapons/FieldKits/FlameThrower/U_FlameThrower",
    "Gameplay/Weapons/FieldKits/TankGewehr/U_TankGewehr",
    "Xpack1/Gameplay/Weapons/Gadgets/Melee/SteelClub/U_RoyalClub",
    "Xpack3/Gameplay/Weapons/MartiniGrenadeLauncher/U_MartiniGrenadeLauncher",
    "Gameplay/Weapons/FieldKits/VillarPerosa/U_VillarPerosa",
};

pub var elite_mask: u32 = 0;
pub var elite_limit: u32 = 0;
pub var elite_cooldown: u64 = 0;
pub var elite_lock: w.SRWLOCK = .{};
pub var elite_cursor: [2]u32 = .{ 0, 0 };

pub fn eliteReadName(asset: Addr, buf: []u8) ?[]const u8 {
    return mem.readGameString(mem.spotPtr(asset + 0x10), buf);
}

const elite_suffixes = [_][]const u8{
    "_ConquerHell",     "_Operation1_ConquerHell",
    "_Kaiserschlacht",  "_Operation2_Kaiserschlacht",
    "_VittorioVeneto",  "_Operation3_VittorioVeneto",
    "_OilOfEmpires",    "_Operation4_OilOfEmpires",
    "_Verdun",          "_Operation6_Verdun",
    "_Marne",           "_Operation7_Marne",
    "_Brusilov",        "_Operation8_Brusilov",
    "_RussianCivilWar", "_Operation9_RussianCivilWar",
    "_SandCastle",      "_Operation10_SandCastle",
};

const team_prefixes = [_][]const u8{
    "AHU", "UK",  "GER", "USA", "OTM", "ITA",
    "FRA", "RUS", "BOL", "UKG", "OTT", "UKM",
};

pub fn eliteType(kit: Addr, suffixed: *bool) u32 {
    var buf: [96]u8 = undefined;
    const path = eliteReadName(kit, &buf) orelse return ELITE_KIND_COUNT;
    if (path.len < 14 or !std.ascii.eqlIgnoreCase(path[0..14], "Gameplay/Kits/")) return ELITE_KIND_COUNT;
    var leaf = path[14..];
    if (std.mem.findScalar(u8, leaf, '_')) |idx| {
        suffixed.* = true;
        const suffix = leaf[idx..];
        var matched = false;
        for (elite_suffixes) |s| {
            if (std.ascii.eqlIgnoreCase(suffix, s)) {
                matched = true;
                break;
            }
        }
        if (!matched) return ELITE_KIND_COUNT;
        leaf = leaf[0..idx];
    }
    for (team_prefixes) |tp| {
        if (leaf.len < tp.len or !std.ascii.eqlIgnoreCase(leaf[0..tp.len], tp)) continue;
        const kind = leaf[tp.len..];
        if (std.ascii.eqlIgnoreCase(kind, "VillarPerosa")) return ELITE_KIND_SENTRY_SMG;
        for (elite_names, 0..) |en, i| {
            if (std.ascii.eqlIgnoreCase(kind, en)) return @intCast(i);
        }
    }
    return ELITE_KIND_COUNT;
}

pub fn eliteChoices(kit: Addr, field: usize) Addr {
    const group = mem.spotPtr(kit + field);
    const rows = if (group != 0) mem.spotPtr(group + 0x10) else 0;
    if (mem.spotPrefixedCount(rows, 1, 16) == null) return 0;
    const first = mem.spotPtr(rows);
    return if (first != 0) mem.spotPtr(first + 0x20) else 0;
}

pub fn eliteContains(choices: Addr, item: Addr) bool {
    if (item == 0) return false;
    const n = mem.spotPrefixedCount(choices, 1, 256) orelse return false;
    for (0..n) |i| {
        if (mem.spotPtr(choices + 8 * i) == item) return true;
    }
    return false;
}

pub fn eliteBoundReference(instance: Addr, size: usize, a: Addr, b: Addr, c: Addr) u32 {
    var fields: [0x950 / @sizeOf(Addr)]Addr = undefined;
    if (instance == 0 or size > @sizeOf(@TypeOf(fields))) return 0;
    if (!mem.spotRead(instance, std.mem.asBytes(&fields)[0..size])) return 0;
    const count = size / @sizeOf(Addr);
    for (1..count) |i| {
        const val = fields[i];
        if (val != 0 and (val == a or val == b or val == c)) {
            return @intCast(i * @sizeOf(Addr));
        }
    }
    return 0;
}

// ---- Player Deploy-Screen Elite Cards (5161504) ----

pub var a5_player_enabled: bool = false;
pub var a5_player_vtable: Addr = 0;

var a5_player_lock: w.SRWLOCK = .{};

const CardsSeen = struct {
    rows: Addr = 0,
    ready: u32 = 0,
    failed: u32 = 0,
};

var a5_cards_seen: [2][2]CardsSeen = .{ .{ .{}, .{} }, .{ .{}, .{} } };

fn a5EnableCard(kit: Addr, kind: u32) bool {
    var id_buf: [32]u8 = undefined;
    var allowed: u8 = 0;
    const category = mem.spotInt(kit + 0x58);
    if (category > 1 or !mem.spotRead(kit + 0x48, std.mem.asBytes(&allowed)) or allowed > 1) return false;
    const id = mem.readGameString(mem.spotPtr(kit + 0x60), &id_buf) orelse return false;
    if (!std.ascii.eqlIgnoreCase(id, elite_names[kind])) return false;

    const visuals = eliteChoices(kit, 0x30);
    const primary = eliteChoices(kit, 0x50);
    if (mem.spotPrefixedCount(visuals, 1, 128) == null or mem.spotPtr(visuals) == 0 or
        mem.spotPrefixedCount(primary, 1, 256) == null) return false;

    if (category == 0 and allowed != 0) return true;

    var mbi: w.MEMORY_BASIC_INFORMATION = .{};
    if (w.VirtualQuery(@ptrFromInt(kit), &mbi, @sizeOf(w.MEMORY_BASIC_INFORMATION)) == 0) return false;
    if (mbi.State != w.MEM_COMMIT) return false;
    if ((mbi.Protect & (w.PAGE_READWRITE | w.PAGE_WRITECOPY)) == 0 or (mbi.Protect & w.PAGE_GUARD) != 0) return false;
    if (kit + 0x5C > @intFromPtr(mbi.BaseAddress) + mbi.RegionSize) return false;

    if (allowed == 0) {
        const p: *u8 = @ptrFromInt(kit + 0x48);
        @atomicStore(u8, p, 1, .release);
    }
    if (category != 0) {
        const p: *u32 = @ptrFromInt(kit + 0x58);
        @atomicStore(u32, p, 0, .release);
    }
    return mem.spotInt(kit + 0x58) == 0 and mem.spotBytes(kit + 0x48, "\x01");
}

pub fn a5PlayerCards(team: Addr, side: u32, menu: bool) void {
    const rows = mem.spotPtr(mem.spotPtr(team + 0x18) + 0x28);
    const count = mem.spotPrefixedCount(rows, 4, 32) orelse return;

    var ready: u32 = 0;
    var failed: u32 = 0;
    w.AcquireSRWLockExclusive(&a5_player_lock);
    defer w.ReleaseSRWLockExclusive(&a5_player_lock);

    for (0..count) |i| {
        const kit = mem.spotPtr(rows + 8 * i);
        if (mem.spotPtr(kit) != a5_player_vtable) continue;
        var variant = false;
        const kind = eliteType(kit, &variant);
        if (kind >= ELITE_KIND_SENTRY_SMG) continue;
        if (a5EnableCard(kit, kind)) {
            ready |= @as(u32, 1) << @intCast(kind);
        } else {
            failed |= @as(u32, 1) << @intCast(kind);
        }
    }
    const seen = &a5_cards_seen[if (menu) 1 else 0][side - 1];
    if (seen.rows != rows or seen.ready != ready or seen.failed != failed) {
        seen.* = .{ .rows = rows, .ready = ready, .failed = failed };
        log.plog("alpha5 player_elite stage={s} team={d} ready=0x{x} rejected=0x{x}", .{
            if (menu) "menu" else "simulation", side, ready, failed,
        });
    }
}

fn a5MenuTeam(teams: Addr, side: u32) callconv(.c) Addr {
    const ptrs: [*]const Addr = @ptrFromInt(teams);
    const team = ptrs[side];
    if (team != 0 and state.playingTeam(side)) a5PlayerCards(team, side, true);
    return team;
}

var world_level: Addr = 0;
var world_next: u64 = 0;

pub fn a5PlayerWorld(context: Addr, now: u64) void {
    const link = mem.spotPtr(context + 0x30);
    if (link == world_level and now < world_next) return;
    world_level = link;
    world_next = now + 1000;
    const teams = mem.spotPtr(link + 0x20);
    if (teams != 0) {
        var side: u32 = 1;
        while (side <= 2) : (side += 1) {
            const team = mem.spotPtr(teams + 8 * side);
            if (team != 0) a5PlayerCards(team, side, false);
        }
    }
}

pub fn a5PlayerStart(host: Addr, menu: bool, simulation: bool) bool {
    if (!mem.spotBytes(host + 0x2916570, "\x48\x8d\x05\xd9\x06\x5e\x01\xc3") or
        !mem.spotBytes(host + 0xce32f0, "\x8b\xc2\x48\x8b\x04\xc1\xc3")) return false;
    if (simulation and
        (!mem.spotBytes(host + 0xd216a0, "\x48\x8b\x41\x30\x48\x85\xc0\x74\x07\x48\x05\x10\xff\xff\xff") or
            !mem.spotBytes(host + 0xdcae3f, "\x48\x8b\x0d\x9a\xb4\xbf\x02\xe8\x55\x68\xf5\xff\x8b\xd7\x48\x8b\x88\x10\x01\x00\x00\xe8\x97\x84\xf1\xff") or
            !mem.spotBytes(host + 0xdc459c, "\x80\x7a\x48\x00\x74\x19\x49\x8b\xcf\xe8\xe6\x3e\xf3\xff") or
            !mem.spotBytes(host + 0x1582614, "\x83\x7b\x58\x00\x75\xed\xb8\x01\x00\x00\x00")))
        return false;

    a5_player_vtable = host + 0x2d8f838;
    if (menu) {
        if (!mem.spotBytes(host + 0x18bf862, "\x33\xed\x48\x85\xc0\x0f\x84\x23\x01\x00\x00\x48\x8b\x40\x18") or
            !mem.spotBytes(host + 0x18bf8d2, "\x83\x7e\x58\x00\x0f\x85\xa7\x00\x00\x00") or
            !mem.spotBytes(host + 0x18bf92d, "\x48\x8b\xd6\x48\x8b\xcf\xe8\xc8\xdd\xf4\xff"))
            return false;

        var hooks = [_]mem.GameplayHook{.{
            .rva = 0x18bf85d,
            .len = 5,
            .expect = "\xe8\x8e\x3a\x42\xff",
            .veneer = mem.veneer("p1_call"),
            .fn_addr = @intFromPtr(&a5MenuTeam),
            .continuation = .{ 0x18bf862, 0, 0 },
        }};
        if (!mem.gameplayInstall(host, 1, &hooks, "alpha5 deploy menu")) return false;
    }
    a5_player_enabled = true;
    log.plog("alpha5 player_elite stage=ready menu={d} simulation={d}", .{
        @intFromBool(menu), @intFromBool(simulation),
    });
    return true;
}
