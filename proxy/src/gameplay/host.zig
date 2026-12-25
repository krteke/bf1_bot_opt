//! BF1 5161504 offline host hook orchestrator (MSK v0.5 / v0.5.1).

const std = @import("std");
const protocol = @import("protocol");
const w = @import("../win32.zig");
const mem = @import("../mem.zig");
const log = @import("../log.zig");
const ini = @import("../ini.zig");
const mod_layout = @import("../mod_layout.zig");
const state = @import("state.zig");
const vehicles = @import("vehicles.zig");
const elites = @import("elites.zig");
const loadout = @import("loadout.zig");
const priority = @import("priority.zig");
const server = @import("server.zig");
const sight = @import("sight.zig");
const rules = @import("rules.zig");
const tuning = @import("tuning.zig");
const behemoth = @import("behemoth.zig");
const Addr = mem.Addr;

threadlocal var a5_before: f32 = 0;
var a5_copy: *const fn (Addr, [*]const u8) callconv(.c) Addr = undefined;
var a5_input: *const fn (Addr, Addr) callconv(.c) void = undefined;

var a5_team_ready: bool = false;
var a5_seats_ready: bool = false;
var a5_rules_ready: bool = false;

pub fn a5ReadRules(file: [*:0]const w.WCHAR) void {
    const s = w.L("OfflineAI");
    if (!a5_rules_ready) return;

    sight.sight_smoke = sight.a5_smoke_ready and w.GetPrivateProfileIntW(s, w.L("smoke_sight"), 0, file) == 1;
    sight.sight_reaction_ms = if ((rules.t5_features & rules.T5_SIGHT) != 0)
        ini.profileUintSetting(file, s, w.L("shotgun_reaction_ms"), 0, 800)
    else
        0;
    if (sight.sight_smoke) rules.t5_features |= rules.T5_SMOKE else rules.t5_features &= ~rules.T5_SMOKE;

    var mask = priority.t5_priority & ~(priority.T5_TEAMS | priority.T5_SEATS);
    if (a5_team_ready and w.GetPrivateProfileIntW(s, w.L("TeamPriority"), 1, file) == 1) mask |= priority.T5_TEAMS;
    if (a5_seats_ready and w.GetPrivateProfileIntW(s, w.L("SeatPriority"), 1, file) == 1) mask |= priority.T5_SEATS;
    priority.t5_priority = mask;

    priority.t5_driver_delay = ini.profileUintSetting(file, s, w.L("DriverDelay"), 1500, 5000);
    rules.t5_global_driver = a5_seats_ready and priority.t5_drive and w.GetPrivateProfileIntW(s, w.L("GlobalDriver"), 0, file) == 1;
    priority.t5_fixed_yield = a5_seats_ready and w.GetPrivateProfileIntW(s, w.L("FixedYield"), 0, file) == 1;

    if ((mask & priority.T5_SEATS) == 0) {
        priority.t5_swap = .{};
        priority.t5_driver.due = 0;
        if (state.alpha_server) {
            for (&server.t5_remote) |*r| r.due = 0;
        }
    }

    rules.t5_events = w.GetPrivateProfileIntW(s, w.L("observe_combat"), 0, file) == 1;
    rules.t5_reporting = w.GetPrivateProfileIntW(s, w.L("SampleMovement"), 0, file) == 1;
    rules.t5_extra_ms = ini.profileUintSetting(file, s, w.L("bot_extra_seconds"), 0, 86400) * 1000;

    if ((rules.t5_features & rules.T5_CLAIM) != 0) {
        rules.t5_grace = ini.profileUintSetting(file, s, w.L("vehicle_spawn_grace_ms"), protocol.DEFAULT_VEHICLE_SPAWN_GRACE_MS, 30000);
        var active = rules.t5_grace != 0;
        for (1..vehicles.CLAIM_KINDS) |i| {
            if (vehicles.claim_types[i].key) |k| {
                vehicles.claim_percent[i] = ini.profileUintSetting(file, s, k, 100, 100);
                if (vehicles.claim_percent[i] != 100) active = true;
            }
        }
        vehicles.claim_active = active;
    }

    log.plog("alpha5 rules team={d} seats={d} drive={d} fixed={d} delay={d} grace={d} respawn={d} smoke={d} reaction={d}", .{
        @intFromBool((mask & priority.T5_TEAMS) != 0),
        @intFromBool((mask & priority.T5_SEATS) != 0),
        @intFromBool(rules.t5_global_driver),
        @intFromBool(priority.t5_fixed_yield),
        priority.t5_driver_delay,
        rules.t5_grace,
        rules.t5_extra_ms / 1000,
        @intFromBool(sight.sight_smoke),
        sight.sight_reaction_ms,
    });
}

fn a5Settings(now: u64) void {
    w.AcquireSRWLockExclusive(&elites.elite_lock);
    defer w.ReleaseSRWLockExclusive(&elites.elite_lock);
    loadout.t5Refresh(now);
}

fn a5Manual(player: Addr) callconv(.c) u8 {
    return if ((priority.t5_priority & priority.T5_TEAMS) != 0 and
        priority.t5Active() and priority.t5IsHuman(player, 0) and
        state.playingTeam(mem.spotInt(player + 0x1C34))) 1 else 0;
}

fn a5Menu(service: Addr, player: Addr, team: u32, caller: Addr) callconv(.c) u8 {
    if (caller != mem.repair_mod + mod_layout.active.team_caller and
        caller != priority.t5_host + 0x14f9b32 and
        caller != priority.t5_host + 0x14f9d3f and
        caller != priority.t5_host + 0x14f9fb1) return 2;
    if (service != priority.t5_host + 0x3a06cf0 or a5Manual(player) == 0 or
        team != 3 -% mem.spotInt(player + 0x1C34)) return 2;
    return priority.t5Team(service, player, team, 1, 1);
}

fn a5TeamStart(mod: Addr, host: Addr) bool {
    var hooks = [_]mem.GameplayHook{
        .{ .rva = 0x14f99ea, .len = 8, .expect = "\x45\x0f\xb6\xf9\x41\x0f\xb6\xf8", .veneer = mem.veneer("a5_team_a"), .fn_addr = @intFromPtr(&a5Manual), .continuation = .{ 0x14f99f2, 0, 0 } },
        .{ .rva = 0x14f9bb9, .len = 12, .expect = "\x41\x0f\xb6\xf9\x48\x8b\x48\x28\x41\x0f\xb6\xd8", .veneer = mem.veneer("a5_team_b"), .fn_addr = @intFromPtr(&a5Manual), .continuation = .{ 0x14f9bc5, 0, 0 } },
        .{ .rva = 0x14f9f11, .len = 8, .expect = "\x45\x0f\xb6\xe1\x45\x0f\xb6\xf0", .veneer = mem.veneer("a5_team_c"), .fn_addr = @intFromPtr(&a5Manual), .continuation = .{ 0x14f9f19, 0, 0 } },
        .{ .rva = 0x158073f, .len = 9, .expect = "\x48\xc7\x44\x24\x28\xfe\xff\xff\xff", .veneer = mem.veneer("a5_team_request"), .fn_addr = @intFromPtr(&a5Menu), .continuation = .{ 0x1580748, 0, 0 } },
    };
    return mem.spotBytes(mod + mod_layout.active.team_anchor, "\x49\x8d\x8f\xf0\x6c\xa0\x03\x41\xb1\x01\x44\x8b\xc7\x49\x8b\xd4\xff\xd0") and
        mem.spotBytes(host + 0x14f9b28, "\xc6\x44\x24\x20\x01\xe8\xfe\x6b\x08\x00") and
        mem.spotBytes(host + 0x14f9d35, "\xc6\x44\x24\x20\x01\xe8\xf1\x69\x08\x00") and
        mem.spotBytes(host + 0x14f9fa7, "\xc6\x44\x24\x20\x01\xe8\x7f\x67\x08\x00") and
        mem.spotBytes(host + 0x1580730, "\x40\x55\x56\x57\x41\x56\x41\x57\x48\x81\xec\x80\x01\x00\x00") and
        mem.spotBytes(host + 0x158080a, "\x44\x38\xbc\x24\xd0\x01\x00\x00\x74\x1a\x8b\xd6") and
        mem.spotBytes(host + 0x15808ae, "\x48\x8b\xcb\xff\x90\xc0\x02\x00\x00\x8b\xd6\x48\x8b\xcf\xe8\x3f\x59\x7d\xff") and
        mem.gameplayInstall(host, 1, &hooks, "alpha5 team");
}

fn a5Name(_: Addr, _: Addr, text: [*]u8, caller: Addr) callconv(.c) void {
    if (caller != mem.repair_mod + mod_layout.active.name_caller or (priority.t5_priority & priority.T5_NAMES) == 0) return;
    const bot = priority.t5BotIndex(mem.spotPtr(@intFromPtr(text) - 8));
    if (bot < protocol.MAX_BOTS) priority.t5Name(text, 24, bot + 1);
}

fn a5Driver(player: Addr, vehicle: Addr, seat: u32, caller: Addr) callconv(.c) u8 {
    if (seat != 0 or (!vehicles.claim_active and priority.t5_drive) or !priority.t5Active()) return 1;
    const rel = caller -% mem.repair_mod;
    var match = false;
    for (mod_layout.active.drv_caller) |dc| {
        if (rel == dc) {
            match = true;
            break;
        }
    }
    if (!match) return 1;
    const team = mem.spotInt(player + 0x1C34);
    if (!state.playingTeam(team) or priority.t5Owned(player) < 0) return 1;
    const kind = rules.t5Model(vehicle);
    if (!priority.t5_drive and rules.t5Ground(kind)) return 0;
    if (!vehicles.claim_active) return 1;
    const seats = mem.spotPtr(vehicle + 0x1C0);
    const reserve = @backingInt(kind) < @backingInt(vehicles.ClaimKind.mg) and mem.spotPtr(player + 0x1D38) != vehicle;
    return if (seats == 0 or rules.t5Allowed(kind, team, vehicle, seats, reserve)) 1 else 0;
}

fn a5Tick(manager: Addr) callconv(.c) void {
    const context = mem.spotPtr(priority.t5_host + 0x39c62e0);
    if (context == 0 or manager != mem.spotPtr(context + 0x68) or
        mem.spotPtr(mem.repair_mod + mod_layout.active.host_base) != priority.t5_host) return;
    const now = w.GetTickCount64();
    tuning.noteHostTick(now);
    // Detect map/world transition BEFORE `tuning.poll` so stale weapon registrations never replay on the new map.
    _ = rules.t5CheckWorldReset();
    if (elites.a5_player_enabled) elites.a5PlayerWorld(context, now);
    a5Settings(now);
    tuning.poll(now, false);
    _ = @atomicRmw(u32, &loadout.t5_list_epoch, .Add, 1, .monotonic);
    const slots = mem.spotPtr(manager + 0x2C0);
    const count = mem.spotInt(manager + 0x10);
    if (slots == 0 or count == 0 or count > 255) {
        if (state.alpha_server and priority.t5Active()) server.t5ServerReset();
        priority.t5_human = 0;
        return;
    }
    priority.t5MeasureGap(mem.spotEnter(), w.GetCurrentThreadId());
    priority.t5HandleRoster(manager, slots, count);
}

fn a5Hit(dest: Addr, hit: [*]const u8, attacker: Addr, body: Addr) callconv(.c) Addr {
    var local: [0xD0]u8 align(16) = undefined;
    const health = dest - 0x7D40;
    rules.t5_pending_hit.frame = null;
    if (mem.spotPtr(health) != priority.t5_host + 0x2cc65b0 or
        mem.spotPtr(body) != priority.t5_host + 0x2c6c608 or
        mem.spotPtr(mem.spotPtr(health + 8)) != body)
        return a5_copy(dest, hit);
    const use = rules.t5Damage(hit, &local, attacker, body);
    if (rules.t5_pending_hit.frame == @as([*]const u8, &local)) {
        a5_before = @as(*const f32, @ptrFromInt(health + 0x20)).*;
        rules.t5_pending_hit.frame = @ptrFromInt(health);
    }
    return a5_copy(dest, use);
}

fn a5Hp(health: Addr) callconv(.c) void {
    const hptr: [*]const u8 = @ptrFromInt(health);
    if (rules.t5_pending_hit.frame != hptr) return;
    const after = @as(*const f32, @ptrFromInt(health + 0x20)).*;
    rules.t5DamageResult(hptr, a5_before, after);
}

fn a5Submit(player: Addr, input: Addr) callconv(.c) void {
    sight.fireAt(player, input, w.GetTickCount64());
    a5_input(player, input);
}

pub fn a5HorseReport(host: Addr) bool {
    if (!mem.spotBytes(host + 0x18a687f, "\xe8\x8c\x50\x00\x00") or
        !mem.spotBytes(host + 0x18a0854, "\x48\x8b\x05\x05\x56\xf0\x01") or
        !mem.spotBytes(host + 0x15f52ac, "\x80\x78\x57\x00\x0f\x85\xcd\x00\x00\x00"))
        return false;
    var hooks = [_]mem.GameplayHook{.{
        .rva = 0x18a6837,
        .len = 5,
        .expect = "\x0f\x2e\xfe\x74\x48",
        .veneer = mem.veneer("a5_horse_report"),
        .fn_addr = host + 0x37a5e60,
        .continuation = .{ 0x18a683c, 0x18a6884, 0 },
    }};
    return mem.gameplayInstall(host, 1, &hooks, "alpha5 horse report");
}

pub fn a5HostStart(mod: Addr, host: Addr, file: [*:0]const w.WCHAR) bool {
    const m = mod_layout.active;
    if (!mem.spotBytes(mod + m.roster_slots, "\x49\x8d\x8d\xc0\x02\x00\x00") or
        !mem.spotBytes(mod + m.roster_count, m.roster_count_bytes) or
        !mem.spotBytes(mod + m.roster_reg, "\x48\x81\xc1\xc0\x66\xd5\x00") or
        !mem.spotBytes(mod + m.roster_tramp, m.roster_tramp_bytes))
    {
        log.plog("alpha5 host roster layout mismatch ({s})", .{m.label});
        return false;
    }

    mem.repair_mod = mod;
    var flen: usize = 0;
    while (flen + 1 < loadout.t5_file.len and file[flen] != 0) : (flen += 1) {
        loadout.t5_file[flen] = file[flen];
    }
    loadout.t5_file[flen] = 0;

    priority.t5SetupPriority(mod, host, file);
    a5Settings(w.GetTickCount64());

    const s = w.L("OfflineAI");
    a5_seats_ready = mem.spotBytes(host + 0xd48d60, "\x48\x8b\xc4\x41\x56\x48\x83\xec\x70") and
        mem.spotBytes(host + 0xd4e140, "\x48\x8b\xc4\x41\x56\x48\x83\xec\x70") and
        mem.spotBytes(mod + m.fn_leave, "\x48\x89\x5c\x24\x08\x57\x48\x83\xec\x20");
    if (!a5_seats_ready) {
        priority.t5_priority &= ~priority.T5_SEATS;
    } else if (mem.spotBytes(mod + m.dismount_lea, m.dismount_lea_bytes) and
        mem.spotBytes(mod + m.dismount_call, "\x48\x05\x40\xe1\xd4\x00"))
    {
        priority.a5_dismount = @ptrFromInt(host + 0xd4e140);
    }

    a5_copy = @ptrFromInt(host + 0xd27bd0);
    a5_input = @ptrFromInt(host + 0xcf3510);

    var tick_hooks = [_]mem.GameplayHook{.{
        .rva = 0xd566d9,
        .len = 6,
        .expect = "\x0f\x28\xf1\x48\x8b\xf9",
        .veneer = mem.veneer("a5_host_tick"),
        .fn_addr = @intFromPtr(&a5Tick),
        .continuation = .{ 0xd566df, 0, 0 },
    }};
    if (!mem.gameplayInstall(host, 1, &tick_hooks, "alpha5 roster")) return false;

    if (w.GetPrivateProfileIntW(s, w.L("ElitePlayers"), 1, file) == 1 and
        !elites.a5PlayerStart(host, !state.alpha_server, true))
    {
        log.plog("alpha5 player_elite stage=unavailable host layout or installation failed", .{});
    }

    a5_team_ready = a5TeamStart(mod, host);
    if (!a5_team_ready) {
        log.plog("alpha5 team layout mismatch", .{});
        priority.t5_priority &= ~priority.T5_TEAMS;
    }

    loadout.t5_loadout_ready = loadout.a5LoadoutStart(mod, host);

    var name_hooks = [_]mem.GameplayHook{.{
        .rva = 0xd46253,
        .len = 9,
        .expect = "\x49\x8b\xe8\x4c\x8b\xf2\x4c\x8b\xe9",
        .veneer = mem.veneer("a5_host_name"),
        .fn_addr = @intFromPtr(&a5Name),
        .continuation = .{ 0xd4625c, 0, 0 },
    }};
    if ((priority.t5_priority & priority.T5_NAMES) != 0 and
        (!mem.spotBytes(host + 0xd46230, "\x48\x8b\xc4\x48\x89\x50\x10\x56\x57\x41\x55\x41\x56\x41\x57\x48\x83\xec\x50") or
            !mem.spotBytes(mod + m.name_a, "\x48\x89\x45\xb0") or
            !mem.spotBytes(mod + m.name_b, "\x4c\x8d\x45\xb8") or
            !mem.spotBytes(mod + m.name_call, "\x48\x05\x30\x62\xd4\x00\xff\xd0") or
            !mem.gameplayInstall(host, 1, &name_hooks, "alpha5 names")))
    {
        priority.t5_priority &= ~priority.T5_NAMES;
    }

    var driver_hooks = [_]mem.GameplayHook{.{
        .rva = 0xd48d81,
        .len = 9,
        .expect = "\x41\x8b\xe8\x48\x8b\xf2\x48\x8b\xd9",
        .veneer = mem.veneer("a5_host_driver"),
        .fn_addr = @intFromPtr(&a5Driver),
        .continuation = .{ 0xd48d8a, 0xd48d94, 0 },
    }};
    const vehicles_ok = a5_seats_ready and
        mem.spotBytes(mod + m.fn_hull, "\x48\x89\x5c\x24\x08\x48\x89\x6c\x24\x10") and
        mem.spotBytes(mod + m.drv_call[0], "\x48\x05\x60\x8d\xd4\x00\xff\xd0") and
        mem.spotBytes(mod + m.drv_call[1], "\x48\x05\x60\x8d\xd4\x00\xff\xd0") and
        mem.spotBytes(mod + m.drv_call[2], "\x48\x05\x60\x8d\xd4\x00\xff\xd0") and
        mem.spotBytes(mod + m.drv_call[3], "\x48\x05\x60\x8d\xd4\x00\x45\x8b\xc6\xff\xd0") and
        mem.spotBytes(mod + m.drv_call[4], "\x44\x8b\x47\x20\x49\x8b\xcf\xff\xd0") and
        mem.gameplayInstall(host, 1, &driver_hooks, "alpha5 driver");

    var hit_hooks = [_]mem.GameplayHook{
        .{ .rva = 0x1585694, .len = 5, .expect = "\xe8\x37\x25\x7a\xff", .veneer = mem.veneer("a5_host_hit"), .fn_addr = @intFromPtr(&a5Hit), .continuation = .{ 0x1585699, 0, 0 } },
        .{ .rva = 0x15859f1, .len = 11, .expect = "\x48\x8b\xc7\x4c\x8d\x9c\x24\xc0\x00\x00\x00", .veneer = mem.veneer("a5_host_hp"), .fn_addr = @intFromPtr(&a5Hp), .continuation = .{ 0x15859fc, 0, 0 } },
    };
    const damage = mem.spotBytes(host + 0x1585675, "\x48\x8b\x46\x08\x4c\x8b\x30") and
        mem.spotBytes(host + 0xd27bd0, "\x48\x89\x5c\x24\x08\x57\x48\x83\xec\x20") and
        mem.gameplayInstall(host, 1, &hit_hooks, "alpha5 soldier");

    sight.a5_position = @ptrFromInt(mod + m.fn_position);
    sight.a5_held = @ptrFromInt(mod + m.fn_held);
    sight.a5_held_opt = sight.a5_held;
    sight.a5_read_action = @ptrFromInt(host + 0xcd86c0);
    sight.a5_write_axis = @ptrFromInt(host + 0xcdc080);
    sight.a5_write_button = @ptrFromInt(host + 0xcdbe30);
    sight.a5_write_yaw = @ptrFromInt(host + 0x14276f0);

    var input_hooks = [_]mem.GameplayHook{.{
        .rva = 0xd56991,
        .len = 5,
        .expect = "\xe8\x7a\xcb\xf9\xff",
        .veneer = mem.veneer("p1_call"),
        .fn_addr = @intFromPtr(&a5Submit),
        .continuation = .{ 0xd56996, 0, 0 },
    }};
    const aim = mem.spotBytes(mod + m.aim_firing, "\x88\x8c\x1f\x0a\x07\x00\x00") and
        mem.spotBytes(mod + m.aim_axis, "\x48\x05\x80\xc0\xcd\x00") and
        mem.spotBytes(mod + m.aim_fire, "\x40\x84\xf6\x74\x05\x0f\x28\xd6\xeb\x04\x41\x0f\x28\xd7\xba\x30\x85\xaf\x3c\x48\x8b\xcb\xff\xd0") and
        mem.spotBytes(mod + m.aim_read, "\x49\x81\xc0\xc0\x86\xcd\x00\xba\x30\x85\xaf\x3c\x48\x8b\x4d\x18\x41\xff\xd0") and
        mem.spotBytes(mod + m.aim_btn, m.aim_btn_bytes) and
        mem.spotBytes(host + 0xcd86c0, "\x40\x53\x48\x83\xec\x10\x4c\x8b\x15\x6b\x12\xc5\x02") and
        mem.spotBytes(host + 0xcdc080, "\x40\x53\x48\x83\xec\x30\x4c\x8b\x15\xab\xd8\xc4\x02") and
        mem.spotBytes(host + 0xcdbe30, "\x40\x57\x48\x83\xec\x10\x4c\x8b\x1d\xfb\xda\xc4\x02") and
        mem.spotBytes(mod + m.fn_held, "\x40\x53\x48\x83\xec\x20\x48\x81\xc1\xe0\x08\x00\x00") and
        mem.spotBytes(mod + m.aim_states, m.aim_states_bytes) and
        mem.spotBytes(mod + m.aim_tgt0, "\x4a\x8b\x8c\x36\xd8\x04\x00\x00") and
        mem.spotBytes(mod + m.aim_tgt1, "\x4a\x8b\x8c\x36\xe0\x04\x00\x00") and
        mem.spotBytes(mod + m.fn_position, "\x48\x89\x5c\x24\x18\x57\x48\x83\xec\x70") and
        mem.spotBytes(mod + m.aim_angles, "\xf3\x41\x0f\x11\xb4\x24\xf0\x04\x00\x00") and
        mem.spotBytes(mod + m.aim_submit, "\x48\x05\x50\x69\xd5\x00") and
        mem.spotBytes(host + 0x14276f0, "\xf3\x0f\x11\x89\xf4\x00\x00\x00\xc3") and
        mem.spotBytes(host + 0xcf3510, "\x48\x8b\xc1\x8b\x0d\x33\x64\xc3\x02") and
        mem.gameplayInstall(host, 1, &input_hooks, "alpha5 firing");

    var smoke_hooks = [_]mem.GameplayHook{.{
        .rva = 0xd2e4d9,
        .len = 10,
        .expect = "\x4c\x89\x44\x24\x28\x4c\x89\x4c\x24\x30",
        .veneer = mem.veneer("a5_host_smoke"),
        .fn_addr = @intFromPtr(&sight.detonate),
        .continuation = .{ 0xd2e4e3, 0, 0 },
    }};
    sight.a5_smoke_ready = aim and
        mem.spotBytes(mod + m.smoke_lea, m.smoke_lea_bytes) and
        mem.spotBytes(mod + m.smoke_vt1, "\x48\x8d\x8b\xb8\xe6\xc6\x02\x48\x3b\xc1") and
        mem.spotBytes(mod + m.smoke_vt2, "\x48\x8d\x8b\xc8\xbc\xdf\x02\x48\x3b\xc1") and
        mem.spotBytes(mod + m.smoke_call, m.smoke_call_bytes) and
        mem.spotBytes(host + 0x13b1e79, "\x48\x8b\x41\x30\x48\x8b\x80\xb8\x00\x00\x00\x48\x89\x44\x24\x60") and
        mem.spotBytes(host + 0x13b21e0, "\x4c\x89\x74\x24\x50") and
        mem.spotBytes(host + 0x13b2228, "\x4c\x8b\xcb\x48\x8d\x55\xb0\x48\x8b\x4c\x24\x60\xe8\x47\xc2\x97\xff") and
        mem.spotBytes(host + 0xd2e4bb, "\x48\x8b\xb5\xf0\x00\x00\x00") and
        mem.spotBytes(host + 0xd2e4c2, "\x0f\xb6\x87\x3c\x01\x00\x00\xa8\x02\x0f\x85\x4c\x02\x00\x00\x0c\x02\x88\x87\x3c\x01\x00\x00") and
        mem.spotBytes(host + 0xd2e669, "\x48\x8b\x47\x28") and
        mem.spotBytes(host + 0xd2e69c, "\x0f\x28\x57\x40") and
        mem.gameplayInstall(host, 1, &smoke_hooks, "alpha5 smoke");

    _ = tuning.installDetonateHook(host, sight.a5_smoke_ready);

    const behemoth_summon_ok = behemoth.init(host);

    tuning.init(host);
    tuning.installServerPhase3Hooks(host);
    if (!state.alpha_server) {
        tuning.startClientSync(host);
        server.startLocalControlsWatcher();
    }

    rules.t5_features = (if (damage) rules.T5_HIT else 0) |
        (if (aim) rules.T5_SIGHT else 0) |
        (if (loadout.t5_loadout_ready) rules.T5_WAIT else 0) |
        (if (vehicles_ok) rules.T5_CLAIM else 0);
    a5_rules_ready = true;
    a5ReadRules(file);
    if (state.alpha_server) server.t5OpenPanel();
    tuning.poll(w.GetTickCount64(), true);

    log.plog(
        "alpha5 host roster=1 damage={d} aim={d} seats={d} panel={d} giant={d} summon={d} loadout={d} cavalry={d} vehicles={d} names={d} smoke={d} reaction={d} team_hook={d} smoke_hook={d} tuning_hook={d} p3_hooks={d}/{d}/{d}/{d}",
        .{
            @intFromBool(damage),
            @intFromBool(aim),
            @intFromBool((priority.t5_priority & priority.T5_SEATS) != 0),
            @intFromBool(server.t5_panel != null),
            @intFromBool(priority.a5_dismount != null and (priority.t5_priority & priority.T5_SEATS) != 0),
            @intFromBool(behemoth_summon_ok),
            @intFromBool(loadout.t5_loadout_ready),
            @intFromBool(aim),
            @intFromBool(vehicles_ok),
            @intFromBool((priority.t5_priority & priority.T5_NAMES) != 0),
            @intFromBool(sight.sight_smoke),
            sight.sight_reaction_ms,
            @intFromBool(a5_team_ready),
            @intFromBool(sight.a5_smoke_ready),
            @intFromBool(tuning.hooks.detonate_hook_ready),
            @intFromBool(tuning.hooks.vehicle_dmg_ready),
            @intFromBool(tuning.hooks.horse_dmg_ready),
            @intFromBool(tuning.hooks.server_proj_ready),
            @intFromBool(tuning.hooks.char_physics_ready),
        },
    );
    return true;
}
