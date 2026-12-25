//! Shared memory ABI for `bf1bot_panel.shm` (4096-byte file-backed mapping).
//! Imported by BOTH `dinput8.dll` (Windows x86_64 under Proton) and `bf1-panel` (Linux).

const std = @import("std");
const builtin = @import("builtin");

pub const SHM_FILENAME = "bf1bot_panel.shm";
pub const SHM_SIZE: usize = 4096;
pub const SHM_SIGNATURE: u32 = 0x354B534D; // "MSK5"
pub const MAX_SLOTS: usize = 255;

pub const Flag = struct {
    pub const SEATS: u32 = 1 << 0;
    pub const TEAMS: u32 = 1 << 1;
    pub const FIXED_YIELD: u32 = 1 << 2;
    pub const BEHEMOTH: u32 = 1 << 3;
    pub const LIVE_TEAMS: u32 = 1 << 4;
    pub const BEHEMOTH_SUMMON: u32 = 1 << 5;
};

pub const SlotState = struct {
    pub const TEAM_MASK: u32 = 0x3;
    pub const DEPLOYED: u32 = 1 << 2;
    pub const MOUNTED: u32 = 1 << 3;
    pub const BEHEMOTH: u32 = 1 << 4;
    pub const CONTROLS: u32 = 1 << 5;
};

pub const Action = struct {
    pub const SWITCH_TEAM: u4 = 1;
    pub const FIXED_YIELD: u4 = 2;
    pub const SEAT_1: u4 = 3; // F1..F8 -> 3..10
    pub const SEAT_8: u4 = 10;
    pub const BEHEMOTH_BOARD: u4 = 11;
    pub const BEHEMOTH_EXIT: u4 = 12;
    pub const TAKE_CONTROLS: u4 = 13;
    pub const BEHEMOTH_SUMMON: u4 = 14;
    pub const BEHEMOTH_SUMMON_ENEMY: u4 = 15;
};

pub const Slot = extern struct {
    ticket: u32 = 0,
    state: u32 = 0,
};

/// Load-load / compiler acquire barrier for seqlock readers:
/// prevents earlier monotonic payload loads from sinking past the closing `seq2` load.
pub inline fn loadFence() void {
    switch (builtin.cpu.arch) {
        .x86_64, .x86 => asm volatile ("" ::: .{ .memory = true }),
        .aarch64 => asm volatile ("dmb ishld" ::: .{ .memory = true }),
        else => asm volatile ("" ::: .{ .memory = true }),
    }
}

/// Compiler store barrier for seqlock writers.
pub inline fn storeFence() void {
    switch (builtin.cpu.arch) {
        .x86_64, .x86 => asm volatile ("" ::: .{ .memory = true }),
        .aarch64 => asm volatile ("dmb ishst" ::: .{ .memory = true }),
        else => asm volatile ("" ::: .{ .memory = true }),
    }
}

pub const TuningSnapshot = struct {
    version: i32 = 0,
    flags: u32 = 0,
    applied: u32 = 0,
    snapshots: u32 = 0,
    weapons: u32 = 0,
};

pub const PanelSnapshot = struct {
    tick: u32,
    flags: u32,
    player_elites: u32,
    server_pid: u32,
    unix_ms: i64,
    slots: [MAX_SLOTS]Slot,
    tuning: TuningSnapshot = .{},
};

pub const SlotSnapshot = struct {
    signature: u32,
    tick: u32,
    unix_ms: i64,
    slot: Slot,
};

pub const T5Panel = extern struct {
    sequence: i32 = 0,
    tick: u32 = 0,
    flags: u32 = 0,
    signature: u32 = 0,
    request: u64 = 0,
    slots: [MAX_SLOTS]Slot = @splat(.{}),
    shortcut: u64 = 0,
    player_elites: u32 = 0,
    server_pid: u32 = 0,
    unix_ms: i64 = 0,
    tuning_version: i32 = 0,
    tuning_flags: u32 = 0,
    tuning_applied: u32 = 0,
    tuning_snapshots: u32 = 0,
    tuning_weapons: u32 = 0,

    pub fn beginWrite(self: *T5Panel) void {
        _ = @atomicRmw(i32, &self.sequence, .Add, 1, .acq_rel);
        storeFence();
    }

    pub fn endWrite(self: *T5Panel) void {
        storeFence();
        _ = @atomicRmw(i32, &self.sequence, .Add, 1, .acq_rel);
    }

    pub fn clearSlots(self: *T5Panel) void {
        for (&self.slots) |*s| {
            @atomicStore(u32, &s.ticket, 0, .monotonic);
            @atomicStore(u32, &s.state, 0, .monotonic);
        }
    }

    pub fn writeSlot(self: *T5Panel, idx: usize, ticket: u32, st: u32) void {
        @atomicStore(u32, &self.slots[idx].ticket, ticket, .monotonic);
        @atomicStore(u32, &self.slots[idx].state, st, .monotonic);
    }

    pub fn publishTuning(self: *T5Panel, version: i32, flags: u32, applied: u32, snapshots: u32, weapons: u32) void {
        @atomicStore(u32, &self.tuning_flags, flags, .monotonic);
        @atomicStore(u32, &self.tuning_applied, applied, .monotonic);
        @atomicStore(u32, &self.tuning_snapshots, snapshots, .monotonic);
        @atomicStore(u32, &self.tuning_weapons, weapons, .monotonic);
        @atomicStore(i32, &self.tuning_version, version, .release);
    }

    /// Single non-blocking seqlock read attempt of the entire panel.
    /// Returns `null` if a write is in progress (odd sequence), torn (seq changed), or signature mismatches.
    pub fn tryReadSnapshot(self: *const T5Panel) ?PanelSnapshot {
        const seq1 = @atomicLoad(i32, &self.sequence, .acquire);
        const sig = @atomicLoad(u32, &self.signature, .acquire);
        if ((seq1 & 1) != 0 or sig != SHM_SIGNATURE) return null;

        var snap: PanelSnapshot = .{
            .tick = @atomicLoad(u32, &self.tick, .monotonic),
            .flags = @atomicLoad(u32, &self.flags, .monotonic),
            .player_elites = @atomicLoad(u32, &self.player_elites, .monotonic),
            .server_pid = @atomicLoad(u32, &self.server_pid, .monotonic),
            .unix_ms = @atomicLoad(i64, &self.unix_ms, .monotonic),
            .slots = undefined,
            .tuning = .{
                .version = @atomicLoad(i32, &self.tuning_version, .acquire),
                .flags = @atomicLoad(u32, &self.tuning_flags, .monotonic),
                .applied = @atomicLoad(u32, &self.tuning_applied, .monotonic),
                .snapshots = @atomicLoad(u32, &self.tuning_snapshots, .monotonic),
                .weapons = @atomicLoad(u32, &self.tuning_weapons, .monotonic),
            },
        };
        for (&self.slots, 0..) |*src, i| {
            snap.slots[i] = .{
                .ticket = @atomicLoad(u32, &src.ticket, .monotonic),
                .state = @atomicLoad(u32, &src.state, .monotonic),
            };
        }

        loadFence();
        const seq2 = @atomicLoad(i32, &self.sequence, .acquire);
        if (seq1 != seq2) return null;
        return snap;
    }

    /// Single non-blocking seqlock read attempt of one slot + panel metadata.
    /// Returns `null` only if a writer is concurrently mutating the panel (odd or changed sequence).
    pub fn tryReadSlot(self: *const T5Panel, slot_idx: usize) ?SlotSnapshot {
        if (slot_idx >= MAX_SLOTS) return null;
        const seq1 = @atomicLoad(i32, &self.sequence, .acquire);
        if ((seq1 & 1) != 0) return null;

        const out: SlotSnapshot = .{
            .signature = @atomicLoad(u32, &self.signature, .monotonic),
            .tick = @atomicLoad(u32, &self.tick, .monotonic),
            .unix_ms = @atomicLoad(i64, &self.unix_ms, .monotonic),
            .slot = .{
                .ticket = @atomicLoad(u32, &self.slots[slot_idx].ticket, .monotonic),
                .state = @atomicLoad(u32, &self.slots[slot_idx].state, .monotonic),
            },
        };

        loadFence();
        const seq2 = @atomicLoad(i32, &self.sequence, .acquire);
        if (seq1 != seq2) return null;
        return out;
    }
};

pub fn encodeCommand(tick: u32, ticket: u32, slot: u32, action: u32) u64 {
    return (@as(u64, tick) << 32) |
        (@as(u64, ticket & 0xFFFFF) << 12) |
        (@as(u64, slot & 0xFF) << 4) |
        @as(u64, action & 0xF);
}

pub const DecodedCommand = struct {
    tick: u32,
    ticket: u32,
    slot: u32,
    action: u32,
};

pub fn decodeCommand(msg: u64) DecodedCommand {
    return .{
        .tick = @truncate(msg >> 32),
        .ticket = @as(u32, @truncate(msg)) >> 12,
        .slot = @truncate((msg >> 4) & 0xFF),
        .action = @truncate(msg & 0xF),
    };
}

comptime {
    if (@offsetOf(T5Panel, "sequence") != 0x00) @compileError("sequence offset mismatch");
    if (@offsetOf(T5Panel, "tick") != 0x04) @compileError("tick offset mismatch");
    if (@offsetOf(T5Panel, "flags") != 0x08) @compileError("flags offset mismatch");
    if (@offsetOf(T5Panel, "signature") != 0x0C) @compileError("signature offset mismatch");
    if (@offsetOf(T5Panel, "request") != 0x10) @compileError("request offset mismatch");
    if (@offsetOf(T5Panel, "slots") != 0x18) @compileError("slots offset mismatch");
    if (@offsetOf(T5Panel, "shortcut") != 0x810) @compileError("shortcut offset mismatch");
    if (@offsetOf(T5Panel, "player_elites") != 0x818) @compileError("player_elites offset mismatch");
    if (@offsetOf(T5Panel, "server_pid") != 0x81C) @compileError("server_pid offset mismatch");
    if (@offsetOf(T5Panel, "unix_ms") != 0x820) @compileError("unix_ms offset mismatch");
    if (@offsetOf(T5Panel, "tuning_version") != 0x828) @compileError("tuning_version offset mismatch");
    if (@offsetOf(T5Panel, "tuning_flags") != 0x82C) @compileError("tuning_flags offset mismatch");
    if (@offsetOf(T5Panel, "tuning_applied") != 0x830) @compileError("tuning_applied offset mismatch");
    if (@offsetOf(T5Panel, "tuning_snapshots") != 0x834) @compileError("tuning_snapshots offset mismatch");
    if (@offsetOf(T5Panel, "tuning_weapons") != 0x838) @compileError("tuning_weapons offset mismatch");
    if (@sizeOf(T5Panel) > SHM_SIZE) @compileError("T5Panel exceeds 4096 bytes");
}

test "encodeCommand and decodeCommand roundtrip" {
    const cmd = encodeCommand(0x12345678, 0xABCDE, 42, Action.BEHEMOTH_BOARD);
    const dec = decodeCommand(cmd);
    try std.testing.expectEqual(@as(u32, 0x12345678), dec.tick);
    try std.testing.expectEqual(@as(u32, 0xABCDE), dec.ticket);
    try std.testing.expectEqual(@as(u32, 42), dec.slot);
    try std.testing.expectEqual(@as(u32, Action.BEHEMOTH_BOARD), dec.action);

    const summon_cmd = encodeCommand(0xCAFEBABE, 0x12345, 7, Action.BEHEMOTH_SUMMON);
    const summon_dec = decodeCommand(summon_cmd);
    try std.testing.expectEqual(@as(u32, Action.BEHEMOTH_SUMMON), summon_dec.action);
    try std.testing.expectEqual(@as(u32, 7), summon_dec.slot);

    const enemy_cmd = encodeCommand(0xDEADBEEF, 0x54321, 9, Action.BEHEMOTH_SUMMON_ENEMY);
    const enemy_dec = decodeCommand(enemy_cmd);
    try std.testing.expectEqual(@as(u32, Action.BEHEMOTH_SUMMON_ENEMY), enemy_dec.action);
    try std.testing.expectEqual(@as(u32, 9), enemy_dec.slot);
}

test "T5Panel seqlock rejects odd write window and reads consistent snapshot" {
    var panel: T5Panel = .{};
    @atomicStore(u32, &panel.signature, SHM_SIGNATURE, .release);

    panel.beginWrite();
    @atomicStore(u32, &panel.tick, 9999, .monotonic);
    @atomicStore(u32, &panel.flags, Flag.SEATS | Flag.TEAMS, .monotonic);
    @atomicStore(i64, &panel.unix_ms, 1700000000000, .monotonic);
    panel.writeSlot(7, 1234, 1 | SlotState.DEPLOYED | SlotState.CONTROLS);

    // Mid-write (odd sequence): both snapshot and slot reads must reject
    try std.testing.expect(panel.tryReadSnapshot() == null);
    try std.testing.expect(panel.tryReadSlot(7) == null);

    panel.endWrite();

    const snap = panel.tryReadSnapshot() orelse return error.TestUnexpectedNull;
    try std.testing.expectEqual(@as(u32, 9999), snap.tick);
    try std.testing.expectEqual(Flag.SEATS | Flag.TEAMS, snap.flags);
    try std.testing.expectEqual(@as(u32, 1234), snap.slots[7].ticket);
    try std.testing.expectEqual(@as(u32, 1 | SlotState.DEPLOYED | SlotState.CONTROLS), snap.slots[7].state);

    const slot_snap = panel.tryReadSlot(7) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqual(SHM_SIGNATURE, slot_snap.signature);
    try std.testing.expectEqual(@as(u32, 1234), slot_snap.slot.ticket);

    panel.publishTuning(5, 0b111, 42, 64, 18);
    const snap2 = panel.tryReadSnapshot() orelse return error.TestUnexpectedNull;
    try std.testing.expectEqual(@as(i32, 5), snap2.tuning.version);
    try std.testing.expectEqual(@as(u32, 0b111), snap2.tuning.flags);
    try std.testing.expectEqual(@as(u32, 42), snap2.tuning.applied);
    try std.testing.expectEqual(@as(u32, 64), snap2.tuning.snapshots);
    try std.testing.expectEqual(@as(u32, 18), snap2.tuning.weapons);
}
