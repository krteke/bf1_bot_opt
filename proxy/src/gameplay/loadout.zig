//! Infantry loadout rules, faction weapon filtering, ban lists, elite kit staging, and host hooks.

const std = @import("std");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const ini = @import("../ini.zig");
const mod_layout = @import("../mod_layout.zig");
const state = @import("state.zig");
const elites = @import("elites.zig");
const priority = @import("priority.zig");
const rules = @import("rules.zig");
const host_mod = @import("host.zig");
const Addr = mem.Addr;

pub const LOADOUT_MAX_WEAPONS: usize = 256;
pub const LOADOUT_MAX_GADGETS: usize = 128;

pub const ENTENTE: u32 = 1;
pub const CENTRAL: u32 = 2;
pub const SHARED: u32 = 3;

const FactionFamily = struct {
    id: []const u8,
    side: u32,
};

const faction_families = [_]FactionFamily{
    .{ .id = "BARM1918", .side = ENTENTE },
    .{ .id = "BerettaM1915", .side = ENTENTE },
    .{ .id = "BerettaM1918", .side = ENTENTE },
    .{ .id = "Bergmann1915MG", .side = CENTRAL },
    .{ .id = "Bodeo1889", .side = ENTENTE },
    .{ .id = "BorchardtC93", .side = CENTRAL },
    .{ .id = "BrowningA5", .side = ENTENTE },
    .{ .id = "BrowningM1917", .side = ENTENTE },
    .{ .id = "BSAHowellM1916", .side = ENTENTE },
    .{ .id = "Bulldog", .side = SHARED },
    .{ .id = "CarcanoCarbine", .side = ENTENTE },
    .{ .id = "CeiRigottiM1895", .side = ENTENTE },
    .{ .id = "Chauchat", .side = ENTENTE },
    .{ .id = "ChauchatSMG", .side = ENTENTE },
    .{ .id = "Enfield1917", .side = ENTENTE },
    .{ .id = "FarquharHill", .side = ENTENTE },
    .{ .id = "FedorovAvtomat", .side = ENTENTE },
    .{ .id = "FedorovDegtyarev", .side = SHARED },
    .{ .id = "FN1903", .side = SHARED },
    .{ .id = "FrommerStop", .side = CENTRAL },
    .{ .id = "GasserM1870", .side = CENTRAL },
    .{ .id = "GeneralLiuRifle", .side = SHARED },
    .{ .id = "Gewehr98", .side = CENTRAL },
    .{ .id = "Hammerless", .side = ENTENTE },
    .{ .id = "Hellriegel1915", .side = CENTRAL },
    .{ .id = "HotchkissM1909", .side = ENTENTE },
    .{ .id = "HuotAutoRifle", .side = ENTENTE },
    .{ .id = "Kolibri", .side = SHARED },
    .{ .id = "LancasterHowdah", .side = ENTENTE },
    .{ .id = "Lebel1886", .side = ENTENTE },
    .{ .id = "LeeEnfieldSMLE", .side = ENTENTE },
    .{ .id = "LewisMG", .side = ENTENTE },
    .{ .id = "Luger1906", .side = CENTRAL },
    .{ .id = "LugerP08", .side = CENTRAL },
    .{ .id = "M1911", .side = ENTENTE },
    .{ .id = "M1919Thompson", .side = SHARED },
    .{ .id = "MadsenMG", .side = SHARED },
    .{ .id = "MarsAutoPistol", .side = ENTENTE },
    .{ .id = "MartiniHenry", .side = ENTENTE },
    .{ .id = "Mauser1914", .side = CENTRAL },
    .{ .id = "Mauser1917Trench", .side = CENTRAL },
    .{ .id = "MauserC96", .side = SHARED },
    .{ .id = "MauserSL1916", .side = CENTRAL },
    .{ .id = "MaximSMG", .side = CENTRAL },
    .{ .id = "MG0818", .side = CENTRAL },
    .{ .id = "Mondragon", .side = CENTRAL },
    .{ .id = "MosinNagant1891", .side = ENTENTE },
    .{ .id = "MosinNagantM38", .side = SHARED },
    .{ .id = "MP18", .side = CENTRAL },
    .{ .id = "NagantM1895", .side = ENTENTE },
    .{ .id = "Obrez", .side = ENTENTE },
    .{ .id = "ParabellumLMG", .side = CENTRAL },
    .{ .id = "PerinoM1908", .side = ENTENTE },
    .{ .id = "RemingtonM10", .side = ENTENTE },
    .{ .id = "RemingtonModel1900", .side = ENTENTE },
    .{ .id = "RemingtonModel8", .side = ENTENTE },
    .{ .id = "Ribeyrolles", .side = ENTENTE },
    .{ .id = "RossMkIII", .side = ENTENTE },
    .{ .id = "RSC1917", .side = ENTENTE },
    .{ .id = "SingleActionArmy", .side = SHARED },
    .{ .id = "SjogrenShotgun", .side = SHARED },
    .{ .id = "SmithWesson", .side = ENTENTE },
    .{ .id = "SpringfieldM1903", .side = ENTENTE },
    .{ .id = "SteyrM1912", .side = CENTRAL },
    .{ .id = "SteyrManM1895", .side = CENTRAL },
    .{ .id = "Type38Arisaka", .side = ENTENTE },
    .{ .id = "VetterliVitaliM1870", .side = ENTENTE },
    .{ .id = "WebFosAutoRev", .side = ENTENTE },
    .{ .id = "Webley", .side = ENTENTE },
    .{ .id = "Winchester1897", .side = ENTENTE },
    .{ .id = "WinchesterBurton", .side = ENTENTE },
    .{ .id = "WinchesterM1895", .side = ENTENTE },
    .{ .id = "WinchesterM1907", .side = ENTENTE },
};

comptime {
    @setEvalBranchQuota(10000);
    for (1..faction_families.len) |i| {
        if (std.ascii.orderIgnoreCase(faction_families[i - 1].id, faction_families[i].id) != .lt) {
            @compileError("faction_families must be strictly sorted case-insensitively");
        }
    }
}

pub var banned_classes: u32 = 0;
pub var weapon_count: u32 = 0;
pub var gadget_count: u32 = 0;
pub var class_weights: [4]u32 = .{ 25, 25, 25, 25 };
pub var faction_mode: u32 = 0;
pub var team1_side: u32 = ENTENTE;
pub var smoke_chance: u32 = 0;
pub var weighted_classes: bool = false;
pub var prefer_at: bool = false;
pub var prefer_crate: bool = false;

threadlocal var plan_is_bot: bool = false;
threadlocal var plan_smoke: bool = false;
threadlocal var plan_side: u32 = 0;

pub var banned_weapons: [LOADOUT_MAX_WEAPONS][64]u8 = undefined;
pub var banned_gadgets: [LOADOUT_MAX_GADGETS][64]u8 = undefined;
var banned_text: [LOADOUT_MAX_WEAPONS * 64]w.WCHAR = undefined;
var gadget_text: [LOADOUT_MAX_GADGETS * 64]w.WCHAR = undefined;

pub var t5_file: [4096]w.WCHAR = @splat(0);
var t5_modified: w.FILETIME = .{};
var t5_next_read: u64 = 0;
pub var t5_loadout_ready: bool = false;

pub const T5Elite = struct {
    player: Addr = 0,
    kit: Addr = 0,
    primary: Addr = 0,
    body: Addr = 0,
    bot: u32 = 0,
    kind: u32 = 0,
    deadline: u64 = 0,
    submitted: bool = false,
    spawned: bool = false,
};

pub var t5_elites: [2][8]T5Elite = .{ @splat(.{}), @splat(.{}) };
pub var t5_build_log: log.LogBatch = .{};
pub var t5_total: [2]u32 = .{ 0, 0 };
pub var t5_last_count: u32 = std.math.maxInt(u32);
pub var t5_wait_body: [255]Addr = @splat(0);
pub var t5_requested: [2]bool = .{ false, false };
pub var t5_kit_retry: [2]u64 = .{ 0, 0 };

pub var t5_logged: u32 = 0;
pub var t5_filtered: i32 = 0;
pub var t5_tripwire: i32 = 0;

pub const T5Plan = struct {
    player: Addr = 0,
    failed: u32 = 0,
    cls: u32 = 0,
    side: u32 = 0,
    smoke: bool = false,
    assigned_elite: bool = false,
};

pub var t5_plan: [256]T5Plan = @splat(.{});
pub var t5_primary: [255]Addr = @splat(0);
pub var t5_list_epoch: u32 = 0;

threadlocal var t5_candidates: [256]Addr = undefined;

const T5ListResult = struct {
    epoch: u32 = 0,
    side: u32 = 0,
    count: u32 = 0,
    used: u32 = 0,
    prefer: bool = false,
    expires: u64 = 0,
    input: [64]Addr = @splat(0),
    output: [64]Addr = @splat(0),
};

threadlocal var t5_lists: [4][5]T5ListResult = .{
    @splat(.{}),
    @splat(.{}),
    @splat(.{}),
    @splat(.{}),
};

pub const T5KitBuild = struct {
    player: Addr = 0,
    kit: Addr = 0,
    role: Addr = 0,
    row: Addr = 0,
    bot: u32 = 0,
    side: u32 = 0,
};

pub threadlocal var t5_building: ?*T5KitBuild = null;
pub var t5_set_role: ?*const fn (Addr, Addr) callconv(.c) void = null;

pub const T5Pool = extern struct {
    bot: u32 = 0,
    pad: [8]u8 = @splat(0),
    count: u32 = 0,
    slot: u32 = 0,
    cls: u32 = 0,
    unused: [24]u8 = @splat(0),
    entries: Addr = 0,
};

comptime {
    if (@offsetOf(T5Pool, "count") != 12) @compileError("T5Pool.count offset mismatch");
    if (@offsetOf(T5Pool, "entries") != 0x30) @compileError("T5Pool.entries offset mismatch");
}

fn cstrSlice(buf: []const u8) []const u8 {
    return std.mem.sliceTo(buf, 0);
}

fn parseIdList(text: []const w.WCHAR, list: [][64]u8, max_items: usize, count_out: *u32) bool {
    count_out.* = 0;
    var pos: usize = 0;
    while (pos < text.len and (text[pos] == ' ' or text[pos] == '\t')) pos += 1;
    if (pos >= text.len or text[pos] == 0) return true;

    while (true) {
        if (count_out.* == max_items) {
            count_out.* = 0;
            return false;
        }
        var len: usize = 0;
        while (pos < text.len) {
            const c = text[pos];
            const ok = (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
                (c >= '0' and c <= '9') or c == '_' or c == '-';
            if (!ok) break;
            if (len == 63) {
                count_out.* = 0;
                return false;
            }
            list[count_out.*][len] = @intCast(c);
            len += 1;
            pos += 1;
        }
        if (len == 0) {
            count_out.* = 0;
            return false;
        }
        list[count_out.*][len] = 0;
        count_out.* += 1;

        while (pos < text.len and (text[pos] == ' ' or text[pos] == '\t')) pos += 1;
        if (pos >= text.len or text[pos] == 0) return true;
        if (text[pos] != ',') {
            count_out.* = 0;
            return false;
        }
        pos += 1;
        while (pos < text.len and (text[pos] == ' ' or text[pos] == '\t')) pos += 1;
    }
}

fn wcsTrimComment(buf: []w.WCHAR) []const w.WCHAR {
    var len: usize = 0;
    while (len < buf.len and buf[len] != 0) : (len += 1) {
        if (buf[len] == ';' or buf[len] == '#') break;
    }
    return buf[0..len];
}

fn wcsEqlAsciiI(a: []const w.WCHAR, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        const la: u16 = if (ca >= 'A' and ca <= 'Z') ca + 32 else ca;
        const lb: u16 = std.ascii.toLower(cb);
        if (la != lb) return false;
    }
    return true;
}

fn readInfantryRules(path: [*:0]const w.WCHAR, section: [*:0]const w.WCHAR) void {
    const weights = [_][*:0]const w.WCHAR{
        w.L("class_weight_assault"),
        w.L("class_weight_medic"),
        w.L("class_weight_support"),
        w.L("class_weight_scout"),
    };
    var mode_buf: [32]w.WCHAR = @splat(0);
    var side_buf: [32]w.WCHAR = @splat(0);
    _ = w.GetPrivateProfileStringW(section, w.L("faction_weapons"), w.L("off"), &mode_buf, 32, path);
    _ = w.GetPrivateProfileStringW(section, w.L("team1_faction"), w.L("entente"), &side_buf, 32, path);

    var mlen: usize = 0;
    while (mlen < 32 and mode_buf[mlen] != 0 and mode_buf[mlen] != ' ' and mode_buf[mlen] != '\t' and mode_buf[mlen] != ';' and mode_buf[mlen] != '#') : (mlen += 1) {}
    var slen: usize = 0;
    while (slen < 32 and side_buf[slen] != 0 and side_buf[slen] != ' ' and side_buf[slen] != '\t' and side_buf[slen] != ';' and side_buf[slen] != '#') : (slen += 1) {}

    faction_mode = if (wcsEqlAsciiI(mode_buf[0..mlen], "strict")) 2 else if (wcsEqlAsciiI(mode_buf[0..mlen], "loose")) 1 else 0;
    team1_side = if (wcsEqlAsciiI(side_buf[0..slen], "central")) CENTRAL else ENTENTE;
    prefer_at = ini.profileUintSetting(path, section, w.L("prefer_antitank_gadgets"), 0, 1) != 0;
    prefer_crate = w.GetPrivateProfileIntW(section, w.L("prefer_ammo_crate"), 0, path) == 1;
    smoke_chance = ini.profileUintSetting(path, section, w.L("prefer_smoke_grenade"), 0, 100);

    banned_classes = 0;
    weighted_classes = false;
    for (0..4) |i| {
        class_weights[i] = ini.profileUintSetting(path, section, weights[i], 25, 100);
        if (class_weights[i] != class_weights[0]) weighted_classes = true;
        if (class_weights[i] == 0) banned_classes |= @as(u32, 1) << @intCast(i);
    }
}

fn loadoutPersonBot(person: Addr) bool {
    const id = mem.spotPtr(person + 0x38);
    return id > 0x4246314400000000 and (id >> 8) == (0x4246314400000000 >> 8);
}

pub fn pathInList(path: []const u8, list: []const [64]u8, count: u32) bool {
    const slash = std.mem.findScalarLast(u8, path, '/') orelse return false;
    if (slash == 0 or slash + 1 >= path.len) return false;
    const leaf = path[slash + 1 ..];
    var model_start = slash;
    while (model_start > 0 and path[model_start - 1] != '/') : (model_start -= 1) {}
    const model = path[model_start..slash];

    for (0..count) |i| {
        const id = cstrSlice(&list[i]);
        if (std.ascii.eqlIgnoreCase(leaf, id) or std.ascii.eqlIgnoreCase(model, id)) return true;
    }
    return false;
}

fn weaponSide(path: []const u8) u32 {
    const slash = std.mem.findScalarLast(u8, path, '/') orelse return 0;
    const after_slash = path[slash + 1 ..];
    if (after_slash.len < 2 or !std.ascii.eqlIgnoreCase(after_slash[0..2], "U_")) return 0;
    const rest = after_slash[2..];
    const tok_len = std.mem.findScalar(u8, rest, '_') orelse rest.len;
    const tok = rest[0..tok_len];

    var low: usize = 0;
    var high: usize = faction_families.len;
    while (low < high) {
        const mid = (low + high) / 2;
        const ord = std.ascii.orderIgnoreCase(tok, faction_families[mid].id);
        switch (ord) {
            .eq => return faction_families[mid].side,
            .gt => low = mid + 1,
            .lt => high = mid,
        }
    }
    return 0;
}

fn factionDenied(path: []const u8) bool {
    return faction_mode == 2 and plan_side != 0 and (weaponSide(path) & plan_side) == 0;
}

fn preferSlot(slot: u32, cls: u32) bool {
    return plan_is_bot and cls < 4 and ((slot < 2 and faction_mode == 1 and plan_side != 0) or
        ((slot == 2 or slot == 5) and ((cls == 2 and prefer_crate) or (cls == 0 and prefer_at))) or
        (slot == 6 and plan_smoke));
}

fn preferredAsset(path: []const u8, slot: u32, cls: u32) bool {
    if (slot < 2) return (weaponSide(path) & plan_side) != 0;
    if (slot == 6) return std.mem.find(u8, path, "/Smoke/") != null or std.mem.find(u8, path, "U_SmokeGrenade") != null;
    if (cls == 2) {
        return std.mem.find(u8, path, "AmmoCrate") != null or
            (!prefer_crate and (std.mem.find(u8, path, "AmmoPouch") != null or std.mem.find(u8, path, "AmmoBag") != null));
    }
    const at = [_][64]u8{
        pad64("U_BreechGun"),
        pad64("U_ATGrenade"),
        pad64("U_Dynamite"),
        pad64("U_ATMine"),
    };
    return pathInList(path, &at, 4);
}

fn pad64(comptime s: []const u8) [64]u8 {
    var out: [64]u8 = @splat(0);
    @memcpy(out[0..s.len], s);
    return out;
}

pub fn weaponIsBanned(path: []const u8) bool {
    return pathInList(path, &banned_weapons, weapon_count);
}

fn isTripwire(path: []const u8) bool {
    const slash = std.mem.findScalarLast(u8, path, '/') orelse return false;
    const leaf = path[slash + 1 ..];
    return std.ascii.eqlIgnoreCase(leaf, "U_TripWireBomb") or
        std.ascii.eqlIgnoreCase(leaf, "U_TripWireGas") or
        std.ascii.eqlIgnoreCase(leaf, "U_TripWireBurn");
}

fn gadgetIsBanned(path: []const u8) bool {
    if (pathInList(path, &banned_gadgets, gadget_count)) return true;
    if (gadget_count != 0 and isTripwire(path)) {
        for (0..gadget_count) |i| {
            if (std.ascii.eqlIgnoreCase(cstrSlice(&banned_gadgets[i]), "TripWire")) return true;
        }
    }
    return false;
}

fn weightedClass(rows: Addr, count: u32, skip: u32, roll_in: u32) u32 {
    var weights = [_]u32{ 0, 0, 0, 0 };
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 4 and i < count and count <= 32) : (i += 1) {
        if ((skip & (@as(u32, 1) << @intCast(i))) == 0 and mem.spotPtr(rows + 8 * @as(usize, i)) != 0) {
            weights[i] = class_weights[i];
            total += weights[i];
        }
    }
    if (total == 0) return std.math.maxInt(u32);
    var roll = roll_in % total;
    for (0..4) |j| {
        if (roll < weights[j]) return @intCast(j);
        roll -= weights[j];
    }
    return std.math.maxInt(u32);
}

pub fn t5ForBot(player: Addr, bot: u32, side: u32) ?*T5Elite {
    for (0..8) |i| {
        const seat = &t5_elites[side][i];
        if (seat.player == player and seat.bot == bot) return seat;
    }
    return null;
}

pub fn t5Release(seat: *T5Elite, now: u64, reason: []const u8) void {
    log.plog("test5 elite bot={d} stage={s}", .{ seat.bot, reason });
    if (!seat.spawned) t5_wait_body[seat.bot] = seat.player;
    seat.* = .{ .deadline = if (seat.spawned) now + elites.elite_cooldown else 0 };
}

pub fn t5Refresh(now: u64) void {
    if (now < t5_next_read) return;
    t5_next_read = now + 1000;
    var attr: w.WIN32_FILE_ATTRIBUTE_DATA = .{};
    const path: [*:0]const w.WCHAR = @ptrCast(&t5_file);
    if (w.GetFileAttributesExW(path, w.GetFileExInfoStandard, &attr) == 0) {
        log.plog("test5 loadout: cannot read config.txt error={d}", .{w.GetLastError()});
        return;
    }
    if (w.CompareFileTime(&attr.ftLastWriteTime, &t5_modified) == 0) return;
    t5_modified = attr.ftLastWriteTime;

    _ = rules.t5ReadCombat(path);
    host_mod.a5ReadRules(path);
    _ = @atomicRmw(u32, &t5_list_epoch, .Add, 1, .monotonic);

    const section = w.L("OfflineAI");
    readInfantryRules(path, section);
    if (banned_classes == 15) {
        log.plog("test5 rules: all class weights zero, using native distribution", .{});
        weighted_classes = false;
        banned_classes = 0;
    }
    log.plog("test5 rules v5: weights={d}/{d}/{d}/{d} faction={d} team1={d} smoke={d} at={d} crate={d}", .{
        class_weights[0],           class_weights[1], class_weights[2], class_weights[3],
        faction_mode,               team1_side,       smoke_chance,     @intFromBool(prefer_at),
        @intFromBool(prefer_crate),
    });

    const limit = w.GetPrivateProfileIntW(section, w.L("ElitePerTeam"), 1, path);
    const delay = w.GetPrivateProfileIntW(section, w.L("EliteCooldown"), 120, path);
    var mask = w.GetPrivateProfileIntW(section, w.L("EliteMask"), 63, path);
    if (w.GetPrivateProfileIntW(section, w.L("EliteBots"), 1, path) != 1) mask = 0;
    elites.elite_mask = if (limit != 0 and limit <= 8 and delay <= 900 and mask <= 63) mask else 0;
    elites.elite_limit = if (elites.elite_mask != 0) limit else 0;
    elites.elite_cooldown = @as(u64, delay) * 1000;

    const n = w.GetPrivateProfileStringW(section, w.L("banned_weapons"), w.L(""), &banned_text, @intCast(banned_text.len), path);
    const m = w.GetPrivateProfileStringW(section, w.L("banned_gadgets"), w.L(""), &gadget_text, @intCast(gadget_text.len), path);
    const b_slice = wcsTrimComment(&banned_text);
    const g_slice = wcsTrimComment(&gadget_text);
    if (n >= banned_text.len - 1 or !parseIdList(b_slice, &banned_weapons, LOADOUT_MAX_WEAPONS, &weapon_count)) {
        weapon_count = 0;
        log.plog("test5 loadout: invalid banned_weapons", .{});
    }
    if (m >= gadget_text.len - 1 or !parseIdList(g_slice, &banned_gadgets, 64, &gadget_count)) {
        gadget_count = 0;
        log.plog("test5 loadout: invalid banned_gadgets", .{});
    }
    t5_logged = 0;
    t5_kit_retry = .{ 0, 0 };
    t5_last_count = std.math.maxInt(u32);
    @atomicStore(i32, &t5_filtered, 0, .monotonic);
    @atomicStore(i32, &t5_tripwire, 0, .monotonic);
    log.plog("test5 loadout v3: elite={d} limit={d} cooldown={d} weapons={d} gadgets={d}", .{
        elites.elite_mask, elites.elite_limit, delay, weapon_count, gadget_count,
    });
}

fn t5Pick(rows: Addr, count: u32, side: u32, seat: *T5Elite) u32 {
    var candidates: [elites.ELITE_KIND_COUNT]u32 = @splat(0);
    var i: u32 = 6;
    while (i < count and i <= 11) : (i += 1) {
        const kit = mem.spotPtr(rows + 8 * @as(usize, i));
        var variant = false;
        const k = if (kit != 0) elites.eliteType(kit, &variant) else elites.ELITE_KIND_COUNT;
        if (k < elites.ELITE_KIND_COUNT and (elites.elite_mask & (@as(u32, 1) << @intCast(k))) != 0 and
            !pathInList(elites.elite_primary_paths[k], &banned_weapons, weapon_count) and
            elites.eliteChoices(kit, 0x30) != 0 and (candidates[k] == 0 or variant))
        {
            candidates[k] = i;
        }
    }
    if (seat.kit != 0) {
        const idx = candidates[seat.kind];
        return if (idx != 0 and mem.spotPtr(rows + 8 * @as(usize, idx)) == seat.kit) idx else 0;
    }
    for (0..elites.ELITE_KIND_COUNT) |j| {
        const k = (elites.elite_cursor[side] + @as(u32, @intCast(j))) % elites.ELITE_KIND_COUNT;
        if (candidates[k] != 0) {
            seat.kind = k;
            elites.elite_cursor[side] = (k + 1) % elites.ELITE_KIND_COUNT;
            return candidates[k];
        }
    }
    return 0;
}

fn t5StageKit(player: Addr, bot: u32, side: u32, rows: Addr, kit: Addr) bool {
    const build = t5_building orelse return false;
    if (build.player != player or build.bot != bot) return false;
    const typ = mem.spotInt(kit + 0x58);
    if (typ == std.math.maxInt(u32)) return false;
    if (typ != 0 or (elites.a5_player_enabled and mem.spotPtr(kit) == elites.a5_player_vtable)) {
        const role = mem.spotPtr(player + 0x11A8);
        if (t5_set_role == null or role == 0 or mem.spotInt(role + 0x58) != 0) return false;
        var i: usize = 0;
        while (i < 4 and mem.spotPtr(rows + 8 * i) != role) : (i += 1) {}
        if (i == 4) return false;
        build.role = role;
        build.row = rows + 8 * i;
    }
    build.kit = kit;
    build.side = side;
    return true;
}

pub fn t5Choose(player: Addr, bot: u32, rows: Addr, ordinary_in: u32) u32 {
    if (bot >= 255 or ordinary_in >= 4 or !loadoutPersonBot(player)) return ordinary_in;
    const count = mem.spotPrefixedCount(rows, 4, 32) orelse return ordinary_in;
    const side = mem.spotInt(player + 0x1C34) -% 1;
    if (side >= 2) return ordinary_in;

    var ordinary = ordinary_in;
    const now = w.GetTickCount64();
    w.AcquireSRWLockExclusive(&elites.elite_lock);
    defer w.ReleaseSRWLockExclusive(&elites.elite_lock);

    t5Refresh(now);
    log.current_batch = &t5_build_log;
    defer log.current_batch = null;

    var failed: u32 = if (t5_plan[bot].player == player) t5_plan[bot].failed else 0;
    t5_plan[bot].player = player;
    const roll = state.botChoiceHash(@as(u32, @truncate(now)) +% bot *% 257);
    t5_plan[bot].smoke = (state.botChoiceHash(roll ^ 0x5981) % 100) < smoke_chance;
    t5_plan[bot].side = if (side != 0) 3 - team1_side else team1_side;

    if (weighted_classes) {
        var choice = weightedClass(rows, count, failed, roll);
        if (choice == std.math.maxInt(u32) and failed != 0) {
            failed = 0;
            choice = weightedClass(rows, count, 0, roll);
        }
        if (choice < 4) ordinary = choice;
    }
    t5_plan[bot].failed = failed;

    if (t5ForBot(player, bot, side)) |seat| {
        if (!seat.spawned and failed == 0) {
            const index = t5Pick(rows, count, side, seat);
            const kit = if (index != 0) mem.spotPtr(rows + 8 * @as(usize, index)) else 0;
            if (kit != 0 and t5StageKit(player, bot, side, rows, kit)) {
                seat.kit = kit;
                seat.primary = 0;
                ordinary = index | 0x100;
                log.plog("test5 elite team={d} bot={d} kit={s} index={d} stage=selected", .{
                    side + 1, bot, elites.elite_names[seat.kind], index,
                });
            } else if (kit != 0) {
                t5Release(seat, now, "role_unavailable");
            } else if (seat.kit != 0) {
                t5Release(seat, now, "kit_changed");
            } else {
                t5Release(seat, now, "no_matching_kit");
                t5_kit_retry[side] = now + 5000;
            }
        }
    }

    if (!weighted_classes and failed != 0 and failed != 15) {
        while ((failed & (@as(u32, 1) << @intCast(ordinary))) != 0) {
            ordinary = (ordinary + 1) % 4;
        }
    }
    t5_plan[bot].cls = ordinary & 255;
    t5_plan[bot].assigned_elite = (ordinary & 0x100) != 0;
    return ordinary;
}

fn t5Denied(path_opt: ?[]const u8, slot: u32) bool {
    const path = path_opt orelse return slot < 2 and faction_mode == 2;
    if (slot < 2) return weaponIsBanned(path) or factionDenied(path);
    if (!gadgetIsBanned(path)) return false;
    if (isTripwire(path) and @atomicRmw(i32, &t5_tripwire, .Xchg, 1, .monotonic) == 0) {
        log.plog("test5 loadout stage=tripwire_blocked slot={d}", .{slot});
    }
    return true;
}

pub fn t5Filter(player: Addr, cls: u32, slot: u32, pool: *T5Pool) void {
    if (cls >= 4 or pool.count == 0 or pool.count > 256 or pool.bot >= 255) return;
    w.AcquireSRWLockShared(&elites.elite_lock);
    defer w.ReleaseSRWLockShared(&elites.elite_lock);

    plan_is_bot = t5_plan[pool.bot].player == player and player != 0;
    plan_side = t5_plan[pool.bot].side;
    plan_smoke = t5_plan[pool.bot].smoke;
    const prefer = preferSlot(slot, cls);

    const needs_filter = prefer or (if (slot < 2) (weapon_count != 0 or faction_mode == 2) else gadget_count != 0);
    if (plan_is_bot and needs_filter and
        mem.spotRead(pool.entries, std.mem.sliceAsBytes(t5_candidates[0..pool.count])))
    {
        const column: u32 = if (slot <= 2) slot else if (slot == 5) 3 else if (slot == 6) 4 else std.math.maxInt(u32);
        var cache: ?*T5ListResult = if (column < 5 and pool.count <= 64) &t5_lists[cls][column] else null;
        const epoch = @atomicLoad(u32, &t5_list_epoch, .monotonic);
        const now = if (cache != null) w.GetTickCount64() else 0;
        const side: u32 = if (faction_mode != 0) plan_side else 0;
        var used: u32 = 0;

        if (cache != null and cache.?.epoch == epoch and now < cache.?.expires and cache.?.side == side and
            cache.?.prefer == prefer and cache.?.count == pool.count and
            std.mem.eql(Addr, cache.?.input[0..pool.count], t5_candidates[0..pool.count]))
        {
            used = cache.?.used;
            @memcpy(t5_candidates[0..used], cache.?.output[0..used]);
        } else {
            if (cache) |c| {
                c.count = 0;
                @memcpy(c.input[0..pool.count], t5_candidates[0..pool.count]);
            }
            var selected: u32 = 0;
            for (0..pool.count) |j| {
                const asset = t5_candidates[j];
                var path_buf: [192]u8 = undefined;
                const path_opt = if (asset != 0) elites.eliteReadName(asset, &path_buf) else null;
                if (path_opt == null) cache = null;
                if (t5Denied(path_opt, slot)) continue;
                t5_candidates[used] = asset;
                used += 1;
                if (prefer) {
                    if (path_opt) |p| {
                        if (preferredAsset(p, slot, cls)) {
                            t5_candidates[selected] = asset;
                            selected += 1;
                        }
                    }
                }
            }
            if (used != pool.count and @atomicRmw(i32, &t5_filtered, .Xchg, 1, .monotonic) == 0) {
                log.plog("test5 loadout stage=filtered slot={d} before={d} after={d}", .{ slot, pool.count, used });
            }
            if (selected != 0) used = selected;
            if (cache) |c| {
                c.epoch = epoch;
                c.expires = now + 34;
                c.side = side;
                c.prefer = prefer;
                c.used = used;
                @memcpy(c.output[0..used], t5_candidates[0..used]);
                c.count = pool.count;
            }
        }
        if (used != pool.count) {
            pool.entries = @intFromPtr(&t5_candidates);
            pool.count = used;
        }
    }
}

pub fn t5Confirm(player: Addr, bot: u32, rows: Addr, end: Addr) u8 {
    if (bot >= 255 or rows == 0 or end <= rows or end - rows > 32 * 0x60 or ((end - rows) % 0x60) != 0) return 1;
    var ok: u8 = 1;
    w.AcquireSRWLockExclusive(&elites.elite_lock);
    defer w.ReleaseSRWLockExclusive(&elites.elite_lock);

    log.current_batch = &t5_build_log;
    defer log.current_batch = null;

    if (t5_plan[bot].player == player) {
        const side = mem.spotInt(player + 0x1C34) -% 1;
        const seat = if (side < 2) t5ForBot(player, bot, side) else null;
        if (seat != null and !seat.?.spawned and seat.?.kit != 0) {
            var primary_buf: [192]u8 = undefined;
            const kind = seat.?.kind;
            const asset = mem.spotPtr(rows + 8);
            const p_opt = if (asset != 0) elites.eliteReadName(asset, &primary_buf) else null;
            if (p_opt != null and
                (std.ascii.eqlIgnoreCase(p_opt.?, elites.elite_primary_paths[kind]) or
                    std.ascii.eqlIgnoreCase(p_opt.?, elites.elite_ai_paths[kind])) and
                !weaponIsBanned(p_opt.?))
            {
                seat.?.primary = asset;
                log.plog("test5 elite bot={d} kit={s} stage=primary_verified", .{ bot, elites.elite_names[kind] });
            } else {
                t5Release(seat.?, w.GetTickCount64(), "loadout_rejected");
                ok = 0;
            }
        } else if (weapon_count != 0 or gadget_count != 0 or faction_mode == 2) {
            plan_side = t5_plan[bot].side;
            const count: usize = (end - rows) / 0x60;
            const start: usize = if (weapon_count != 0 or faction_mode == 2) 0 else 2;
            const stop: usize = if (gadget_count == 0 and count > 2) 2 else count;
            var selected: [32][12]Addr = undefined;
            if (start < stop) {
                const byte_slice = std.mem.sliceAsBytes(selected[start..stop]);
                if (!mem.spotRead(rows + start * 0x60, byte_slice)) ok = 0;
            }
            var i = start;
            while (ok != 0 and i < stop) : (i += 1) {
                const asset = selected[i][1];
                var path_buf: [192]u8 = undefined;
                const p_opt = if (asset != 0) elites.eliteReadName(asset, &path_buf) else null;
                if (t5Denied(p_opt, @intCast(i))) {
                    ok = 0;
                    break;
                }
            }
            if ((t5_logged & 4) == 0) {
                t5_logged |= 4;
                log.plog("test5 loadout bot={d} slots={d} accepted={d}", .{ bot, count, ok });
            }
        }
        if (ok != 0) {
            t5_primary[bot] = mem.spotPtr(rows + 8);
            t5_plan[bot].failed = 0;
        } else if (t5_plan[bot].cls < 4) {
            t5_plan[bot].failed |= @as(u32, 1) << @intCast(t5_plan[bot].cls);
        }
    }
    return ok;
}

// ---- Host Loadout Hooks (alpha5_loadout.inc) ----

pub const A5SelectionSlot = extern struct {
    unused: [4]Addr = .{ 0, 0, 0, 0 },
    items: Addr = 0,
    pad: u32 = 0,
    count: u32 = 0,
    candidates: [256]Addr = @splat(0),
};

pub const A5Selection = extern struct {
    kit: Addr = 0,
    visual: Addr = 0,
    special: u8 = 0,
    slots: [10]Addr = @splat(0),
    slot: [10]A5SelectionSlot = @splat(.{}),
};

comptime {
    if (@offsetOf(A5Selection, "kit") != 0) @compileError("A5Selection.kit offset");
    if (@offsetOf(A5Selection, "visual") != 8) @compileError("A5Selection.visual offset");
    if (@offsetOf(A5Selection, "special") != 16) @compileError("A5Selection.special offset");
    if (@offsetOf(A5SelectionSlot, "items") != 0x20) @compileError("A5SelectionSlot.items offset");
    if (@offsetOf(A5SelectionSlot, "candidates") - @offsetOf(A5SelectionSlot, "count") != 4) @compileError("A5SelectionSlot count-4 ABI");
}

threadlocal var a5_selection: A5Selection = .{};

const A5Pending = struct {
    build: T5KitBuild = .{},
    revision: i32 = 0,
    world: u32 = 0,
    checked: bool = false,
};

var a5_pending: [254]A5Pending = @splat(.{});
var a5_register: *const fn (Addr, u32, Addr, Addr) callconv(.c) void = undefined;

fn a5FilterSlots(player: Addr, bot: u32, cls: u32, slots: Addr, count: u32) void {
    const s = &a5_selection;
    for (0..count) |i| {
        const slot = mem.spotPtr(slots + i * 8);
        const items = mem.spotPtr(slot + 0x20);
        const item_count = mem.spotPrefixedCount(items, 1, 256) orelse 0;
        var pool: T5Pool = .{ .bot = bot, .entries = items, .count = item_count };
        t5Filter(player, cls, @intCast(i), &pool);
        s.slots[i] = slot;
        if (pool.entries == items) continue;
        s.slot[i].items = @intFromPtr(&s.slot[i].candidates);
        s.slot[i].count = pool.count;
        const src: [*]const Addr = @ptrFromInt(pool.entries);
        @memcpy(s.slot[i].candidates[0..pool.count], src[0..pool.count]);
        s.slots[i] = @intFromPtr(&s.slot[i]);
    }
}

fn a5Kit(player: Addr, team_asset: Addr, team: Addr, entry: [*]const Addr) callconv(.c) ?*A5Selection {
    if (entry[0] != mem.repair_mod + mod_layout.active.ld_kit_caller or !t5_loadout_ready) return null;
    const frame: [*]u8 = @ptrFromInt(@intFromPtr(entry + 1));
    const bot = @as(*const u32, @ptrCast(@alignCast(frame + 0x50))).*;
    const base = @as(*const u32, @ptrCast(@alignCast(frame + 0x60))).*;
    const frame_player = @as(*const Addr, @ptrCast(@alignCast(frame + 0x70))).*;
    const rows = mem.spotPtr(team + 0x28);

    if (bot >= a5_pending.len or base >= 4 or priority.t5Owned(player) != @as(i32, @intCast(bot)) or
        frame_player != player or team_asset != mem.spotPtr(team + 0x18) or
        mem.spotPrefixedCount(rows, 4, 32) == null or mem.spotPtr(player + 0x1D18) != 0)
        return null;

    const pending = &a5_pending[bot];
    if (pending.world == rules.t5_epoch and pending.build.player == player and !pending.checked and pending.build.kit != 0) {
        _ = rules.t5FinishKit(pending.build, 0);
    }
    pending.* = .{ .build = .{ .player = player, .bot = bot }, .world = rules.t5_epoch };
    const outer = t5_building;
    t5_building = &pending.build;
    const choice = t5Choose(player, bot, rows, base);
    t5_building = outer;
    pending.revision = @atomicLoad(i32, &rules.t5_revision, .monotonic);

    const cls = choice & 255;
    const kit = mem.spotPtr(rows + 8 * @as(usize, cls));
    var slots = mem.spotPtr(mem.spotPtr(kit + 0x50) + 0x10);
    const count_opt = mem.spotPrefixedCount(slots, 1, a5_selection.slots.len);
    const visuals = elites.eliteChoices(kit, 0x30);
    const visual = mem.spotPtr(visuals);
    if (visual == 0 or mem.spotPrefixedCount(visuals, 1, 128) == null or count_opt == null) {
        _ = rules.t5FinishKit(pending.build, 0);
        pending.build.kit = 0;
        pending.revision = -1;
        return null;
    }
    const count = count_opt.?;
    if ((choice & 0x100) != 0) t5_set_role.?(player, kit);
    if (cls != base) {
        a5_register(player, bot, kit, visual);
        const bot_cls_ptr: *u32 = @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_class + 4 * @as(usize, bot));
        bot_cls_ptr.* = cls;
        @as(*u32, @ptrCast(@alignCast(frame + 0x60))).* = cls;
    }
    a5_selection.kit = kit;
    a5_selection.visual = visual;
    a5_selection.special = if ((choice & 0x100) != 0) 1 else 0;
    if (cls < 4) {
        a5FilterSlots(player, bot, cls, slots, count);
        slots = @intFromPtr(&a5_selection.slots);
    }
    @as(*u32, @ptrCast(@alignCast(frame + 0x9C))).* = count;
    @as(*Addr, @ptrCast(@alignCast(frame + 0xF0))).* = slots;
    return &a5_selection;
}

fn a5Permission(controller: Addr, player: Addr, caller: Addr, check: state.BotSpawnPermission) callconv(.c) u8 {
    if (caller != mem.repair_mod + mod_layout.active.ld_perm_caller or !t5_loadout_ready) return check(controller, player);
    const bot_signed = priority.t5Owned(player);
    if (bot_signed < 0 or mem.spotPtr(player + 0x1D18) != 0) return check(controller, player);
    const bot: u32 = @intCast(bot_signed);
    const p = &a5_pending[bot];
    if (p.world == rules.t5_epoch and p.build.player == player) {
        var ok: u8 = if (p.revision == @atomicLoad(i32, &rules.t5_revision, .monotonic)) 1 else 0;
        if (!p.checked) {
            const offset = mem.spotInt(priority.t5_host + 0x34a49b0);
            const begin = mem.spotPtr(player + offset + 0x740);
            const end = mem.spotPtr(player + offset + 0x748);
            const valid = ok != 0 and offset >= 0x1DE0 and offset <= 0x4000 and begin != 0 and end > begin and
                end - begin <= 32 * 0x60 and ((end - begin) % 0x60) == 0 and t5Confirm(player, bot, begin, end) != 0;
            ok = rules.t5FinishKit(p.build, if (valid) 1 else 0);
            p.checked = true;
        } else if (ok == 0) {
            _ = rules.t5FinishKit(p.build, 0);
        }
        if (ok == 0) {
            p.revision = -1;
            const built: *u8 = @ptrFromInt(mem.repair_mod + mod_layout.active.data_bot_built + bot);
            built.* = 0;
            return 0;
        }
    }
    return rules.t5Permission(controller, player, check);
}

fn a5Deploy(service: Addr, granted: u8, caller: Addr, submit: state.T5Submit) callconv(.c) u32 {
    if (caller != mem.repair_mod + mod_layout.active.ld_dep_caller or granted != 1 or !t5_loadout_ready) return submit(service, granted);
    const offset = mem.spotInt(priority.t5_host + 0x34a7158);
    if (offset < 0x1DE0 or offset > 0x4000) return submit(service, granted);
    const player = service - offset;
    const bot_signed = priority.t5Owned(player);
    if (bot_signed < 0) return submit(service, granted);
    const result = rules.t5Infantry(service, player, @intCast(bot_signed), submit);
    return if (result == rules.T5_REBUILD) 1 else @truncate(result);
}

pub fn a5LoadoutStart(mod: Addr, host: Addr) bool {
    var hooks = [_]mem.GameplayHook{
        .{
            .rva = 0xd561dd,
            .len = 9,
            .expect = "\x74\x19\x48\x89\x90\xb0\x1d\x00\x00",
            .veneer = mem.veneer("a5_host_kit"),
            .fn_addr = @intFromPtr(&a5Kit),
            .continuation = .{ 0xd561e6, 0xd561f8, 0 },
        },
        .{
            .rva = 0xd916e1,
            .len = 6,
            .expect = "\x48\x8b\xea\x48\x8b\xf1",
            .veneer = mem.veneer("a5_host_permission"),
            .fn_addr = @intFromPtr(&a5Permission),
            .continuation = .{ 0xd916e7, 0, 0 },
        },
        .{
            .rva = 0x1590dbc,
            .len = 8,
            .expect = "\x48\x8d\xac\x24\x50\xe9\xff\xff",
            .veneer = mem.veneer("a5_host_deploy"),
            .fn_addr = @intFromPtr(&a5Deploy),
            .continuation = .{ 0x1590dc4, 0, 0 },
        },
    };
    const m = mod_layout.active;
    if (t5_set_role == null or
        !mem.spotBytes(mod + m.ld_frame, "\x49\x8d\xab\x28\xf4\xff\xff\x48\x81\xec\xc0\x0c\x00\x00") or
        !mem.spotBytes(mod + m.ld_class_wr, m.ld_class_bytes) or
        !mem.spotBytes(mod + m.ld_slots_const, "\xba\x0a\x00\x00\x00\x48\x89\x45\xf0") or
        !mem.spotBytes(mod + m.ld_reg_call, m.ld_reg_bytes) or
        !mem.spotBytes(mod + m.ld_kit_call, "\x48\x05\xd0\x61\xd5\x00\xff\xd0") or
        !mem.spotBytes(mod + m.ld_slot_rd, m.ld_slot_rd_bytes) or
        !mem.spotBytes(mod + m.ld_inv_40, "\x48\x8d\x8b\x40\x07\x00\x00") or
        !mem.spotBytes(mod + m.ld_built_wr, m.ld_built_bytes) or
        !mem.spotBytes(mod + m.ld_perm_call, "\x49\x81\xc0\xd0\x16\xd9\x00\x48\x8b\xc8\x41\xff\xd0") or
        !mem.spotBytes(mod + m.ld_dep_chk, "\x48\x3b\x44\x24\x50\x0f\x85\xf9\x00\x00\x00") or
        !mem.spotBytes(mod + m.ld_dep_call, "\x48\x05\xb0\x0d\x59\x01\xff\xd0\x44\x8b\xf0") or
        !mem.spotBytes(host + 0xd561d0, "\x48\x8b\xc1\x48\x8b\x89\xb0\x1d\x00\x00\x48\x3b\xd1") or
        !mem.spotBytes(host + 0xd916d0, "\x48\x89\x6c\x24\x18\x56\x48\x83\xec\x20\x80\xb9\xc0\x00\x00\x00\x00") or
        !mem.spotBytes(host + 0x1590db0, "\x40\x55\x56\x57\x41\x54\x41\x55\x41\x56\x41\x57") or
        !mem.spotBytes(host + 0x1590df9, "\x8b\x05\x59\x63\xf1\x01\x48\x8b\xf1\x48\x2b\xf0"))
    {
        log.plog("alpha5 loadout layout mismatch ({s})", .{m.label});
        return false;
    }
    a5_register = @ptrFromInt(mod + m.fn_register);
    return mem.gameplayInstall(host, 1, &hooks, "alpha5 loadout");
}

// ---- Host Unit Tests (Weapon Faction / Ban / Gadget Filter Logic) ----

test "loadout parseIdList validates CSV identifiers" {
    var list: [8][64]u8 = undefined;
    var count: u32 = 0;

    try std.testing.expect(parseIdList(w.L("U_Hellriegel1915_Factory, MP18 , TripWire"), &list, 8, &count));
    try std.testing.expectEqual(@as(u32, 3), count);
    try std.testing.expectEqualStrings("U_Hellriegel1915_Factory", cstrSlice(&list[0]));
    try std.testing.expectEqualStrings("MP18", cstrSlice(&list[1]));
    try std.testing.expectEqualStrings("TripWire", cstrSlice(&list[2]));

    // Empty list is valid
    try std.testing.expect(parseIdList(w.L("   "), &list, 8, &count));
    try std.testing.expectEqual(@as(u32, 0), count);

    // Invalid separator or empty item fails
    try std.testing.expect(!parseIdList(w.L("MP18,,BARM1918"), &list, 8, &count));
    try std.testing.expect(!parseIdList(w.L("MP18;BAR"), &list, 8, &count));
}

test "loadout faction lookup and strict factionDenied" {
    try std.testing.expectEqual(ENTENTE, weaponSide("Gameplay/Weapons/Rifles/LeeEnfieldSMLE/U_LeeEnfieldSMLE_Infantry"));
    try std.testing.expectEqual(CENTRAL, weaponSide("Gameplay/Weapons/SMGs/Hellriegel1915/U_Hellriegel1915_Factory"));
    try std.testing.expectEqual(SHARED, weaponSide("Gameplay/Weapons/SideArms/Kolibri/U_Kolibri"));
    try std.testing.expectEqual(@as(u32, 0), weaponSide("Gameplay/Weapons/Unknown/U_FutureLaser"));

    faction_mode = 2; // strict
    plan_side = ENTENTE;
    try std.testing.expect(!factionDenied("Gameplay/Weapons/Rifles/LeeEnfieldSMLE/U_LeeEnfieldSMLE_Marksman"));
    try std.testing.expect(factionDenied("Gameplay/Weapons/SMGs/MP18/U_MP18_Trench"));
    try std.testing.expect(!factionDenied("Gameplay/Weapons/SMGs/M1919Thompson/U_M1919Thompson_Trench"));

    plan_side = CENTRAL;
    try std.testing.expect(!factionDenied("Gameplay/Weapons/SMGs/MP18/U_MP18_Trench"));
    try std.testing.expect(factionDenied("Gameplay/Weapons/Rifles/LeeEnfieldSMLE/U_LeeEnfieldSMLE_Marksman"));
    faction_mode = 0;
}

test "loadout weapon and gadget ban lists including TripWire wildcard" {
    try std.testing.expect(parseIdList(w.L("Hellriegel1915, U_SMG_Custom"), &banned_weapons, LOADOUT_MAX_WEAPONS, &weapon_count));
    try std.testing.expect(weaponIsBanned("Gameplay/Weapons/SMGs/Hellriegel1915/U_Hellriegel1915_Factory"));
    try std.testing.expect(weaponIsBanned("Gameplay/Weapons/SMGs/Other/u_smg_custom"));
    try std.testing.expect(!weaponIsBanned("Gameplay/Weapons/SMGs/MP18/U_MP18_Trench"));

    try std.testing.expect(parseIdList(w.L("TripWire, U_GasGrenade"), &banned_gadgets, 64, &gadget_count));
    try std.testing.expect(gadgetIsBanned("Gameplay/Weapons/Gadgets/TripWire/U_TripWireBomb"));
    try std.testing.expect(gadgetIsBanned("Gameplay/Weapons/Gadgets/Other/U_TripWireGas"));
    try std.testing.expect(gadgetIsBanned("Gameplay/Weapons/Gadgets/Other/U_TripWireBurn"));
    try std.testing.expect(gadgetIsBanned("Gameplay/Weapons/Grenades/Gas/U_GasGrenade"));
    try std.testing.expect(!gadgetIsBanned("Gameplay/Weapons/Gadgets/Flare/U_FlareGun"));

    // Preferred assets check
    prefer_crate = true;
    try std.testing.expect(preferredAsset("Gameplay/Weapons/Gadgets/AmmoCrate/U_AmmoCrate", 2, 2));
    try std.testing.expect(!preferredAsset("Gameplay/Weapons/Gadgets/AmmoPouch/U_AmmoPouch", 2, 2));
    try std.testing.expect(preferredAsset("Gameplay/Weapons/Grenades/Smoke/U_SmokeGrenade", 6, 0));
    try std.testing.expect(preferredAsset("Gameplay/Weapons/Gadgets/Dynamite/U_Dynamite", 2, 0));

    weapon_count = 0;
    gadget_count = 0;
}
