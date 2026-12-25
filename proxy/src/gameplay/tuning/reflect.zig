//! Runtime Frostbite `fb::TypeInfo` reflection and lossless original-value snapshot store
//! for `bf1_no_drm.exe` (build 5161504).
//!
//! Verified 5161504 layout (see `docs/BF1_5161504_OFFSETS.md`):
//! - `DataContainer::GetType()` is `vtable[0]` -> returns `*fb::ClassInfo`
//! - `fb::TypeInfo`: `+0x00 m_infoData`, `+0x08 m_next`, `+0x18 m_super` (ClassInfo)
//! - `fb::TypeInfoData`: `+0x00 m_name`, `+0x08 m_flags` (`kind = (flags >> 4) & 0x1F`),
//!   `+0x0A m_totalSize`, `+0x1A m_fieldCount`
//!   - `ClassInfoData` (kind=3): `+0x20 m_super`, `+0x30 m_fields`
//!   - `ValueTypeInfoData` (kind=2): `+0x28 m_fields`
//!   - `EnumTypeInfoData` (kind=8): `+0x20 m_fields`
//! - `fb::FieldInfoData` (stride `0x18`): `+0x00 m_name`, `+0x08 m_flags`,
//!   `+0x0A m_fieldOffset`, `+0x10 m_fieldTypePtr`

const std = @import("std");
const w = @import("../../win32.zig");
const mem = @import("../../mem.zig");
const Addr = mem.Addr;

pub const FbKind = enum(u5) {
    value_type = 2,
    class = 3,
    array = 4,
    cstring = 7,
    enum_type = 8,
    boolean = 10,
    int8 = 11,
    uint8 = 12,
    int16 = 13,
    uint16 = 14,
    int32 = 15,
    uint32 = 16,
    int64 = 17,
    uint64 = 18,
    float32 = 19,
    float64 = 20,

    pub fn fromFlags(flags: u16) ?FbKind {
        const raw: u5 = @truncate((flags >> 4) & 0x1F);
        return switch (raw) {
            2 => .value_type,
            3 => .class,
            4 => .array,
            7 => .cstring,
            8 => .enum_type,
            10 => .boolean,
            11 => .int8,
            12 => .uint8,
            13 => .int16,
            14 => .uint16,
            15 => .int32,
            16 => .uint32,
            17 => .int64,
            18 => .uint64,
            19 => .float32,
            20 => .float64,
            else => null,
        };
    }

    pub fn scalarSize(self: FbKind) ?u8 {
        return switch (self) {
            .boolean, .int8, .uint8 => 1,
            .int16, .uint16 => 2,
            .enum_type, .int32, .uint32, .float32 => 4,
            .int64, .uint64, .float64 => 8,
            else => null,
        };
    }
};

var reflect_host: Addr = 0;
var reflect_host_end: Addr = 0;

pub fn init(host: Addr) void {
    reflect_host = host;
    var nt: w.IMAGE_NT_HEADERS64 = undefined;
    if (mem.mappedPe(@ptrFromInt(host), &nt)) {
        reflect_host_end = host + nt.OptionalHeader.SizeOfImage;
    } else {
        reflect_host_end = host + 0x05000000;
    }
}

fn inHost(p: Addr) bool {
    return reflect_host != 0 and p >= reflect_host and p < reflect_host_end;
}

pub fn memWritable(addr: Addr, size: usize) bool {
    if (addr < 0x10000 or size == 0) return false;
    var mbi: w.MEMORY_BASIC_INFORMATION = .{};
    if (w.VirtualQuery(@ptrFromInt(addr), &mbi, @sizeOf(w.MEMORY_BASIC_INFORMATION)) == 0) return false;
    if (mbi.State != w.MEM_COMMIT or (mbi.Protect & w.PAGE_GUARD) != 0) return false;
    const rw_mask = w.PAGE_READWRITE | w.PAGE_WRITECOPY | w.PAGE_EXECUTE_READWRITE | w.PAGE_EXECUTE_WRITECOPY;
    if ((mbi.Protect & rw_mask) == 0) return false;
    return addr + size <= @intFromPtr(mbi.BaseAddress) + mbi.RegionSize;
}

pub fn memReadable(addr: Addr, size: usize) bool {
    if (addr < 0x10000 or size == 0) return false;
    var mbi: w.MEMORY_BASIC_INFORMATION = .{};
    if (w.VirtualQuery(@ptrFromInt(addr), &mbi, @sizeOf(w.MEMORY_BASIC_INFORMATION)) == 0) return false;
    if (mbi.State != w.MEM_COMMIT or (mbi.Protect & (w.PAGE_GUARD | w.PAGE_NOACCESS)) != 0) return false;
    return addr + size <= @intFromPtr(mbi.BaseAddress) + mbi.RegionSize;
}

// ---- Lossless Original-Value Snapshot Store ----

pub const SnapshotStore = struct {
    pub const CAP: usize = 32768;
    const MASK: usize = CAP - 1;

    pub const Entry = struct {
        addr: Addr = 0,
        size: u8 = 0,
        kind: u8 = 0,
        dirty: bool = false,
        used: bool = false,
        orig: [8]u8 = @splat(0),
    };

    entries: [CAP]Entry = @splat(.{}),
    count: u32 = 0,
    dirty_count: u32 = 0,

    fn hashAddr(a: Addr) usize {
        var x: u64 = a;
        x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
        x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
        return @intCast((x ^ (x >> 31)) & MASK);
    }

    fn find(self: *SnapshotStore, addr: Addr, create: bool) ?*Entry {
        const start = hashAddr(addr);
        for (0..CAP) |step| {
            const e = &self.entries[(start + step) & MASK];
            if (!e.used) {
                if (!create or self.count >= CAP - 64) return null;
                e.* = .{ .addr = addr, .used = true };
                self.count += 1;
                return e;
            }
            if (e.addr == addr) return e;
        }
        return null;
    }

    /// Pure-logic backup + dirty tracking decoupled from Win32 memory primitives (unit-testable on Linux).
    pub fn captureOriginal(self: *SnapshotStore, addr: Addr, kind: FbKind, live_bytes: []const u8) ?*Entry {
        if (live_bytes.len == 0 or live_bytes.len > 8) return null;
        const e = self.find(addr, true) orelse return null;
        if (e.size == 0) {
            @memcpy(e.orig[0..live_bytes.len], live_bytes);
            e.size = @intCast(live_bytes.len);
            e.kind = @backingInt(kind);
            e.dirty = false;
        } else if (e.size != live_bytes.len) {
            return null;
        }
        return e;
    }

    pub fn lookupOrig(self: *const SnapshotStore, addr: Addr, size: usize) ?[]const u8 {
        if (size == 0 or size > 8) return null;
        const start = hashAddr(addr);
        for (0..CAP) |step| {
            const e = &self.entries[(start + step) & MASK];
            if (!e.used) return null;
            if (e.addr == addr) {
                return if (e.size == size) e.orig[0..size] else null;
            }
        }
        return null;
    }

    pub fn markDirty(self: *SnapshotStore, e: *Entry) void {
        if (!e.dirty) {
            e.dirty = true;
            self.dirty_count += 1;
        }
    }

    pub fn readOrigLive(self: *const SnapshotStore, addr: Addr, out: []u8) bool {
        if (out.len == 0 or out.len > 8) return false;
        if (self.lookupOrig(addr, out.len)) |orig| {
            @memcpy(out, orig);
            return true;
        }
        return mem.spotRead(addr, out);
    }

    pub fn writeLive(self: *SnapshotStore, addr: Addr, kind: FbKind, new_val: []const u8) bool {
        if (new_val.len == 0 or new_val.len > 8 or !memWritable(addr, new_val.len)) return false;
        var live_buf: [8]u8 = @splat(0);
        if (self.lookupOrig(addr, new_val.len) == null) {
            if (!mem.spotRead(addr, live_buf[0..new_val.len])) return false;
        }
        const e = self.captureOriginal(addr, kind, live_buf[0..new_val.len]) orelse return false;
        atomicStoreScalar(addr, new_val);
        self.markDirty(e);
        return true;
    }

    /// Instant lossless restore of every modified EBX field in the current map.
    pub fn restoreAllLive(self: *SnapshotStore) u32 {
        var restored: u32 = 0;
        for (&self.entries) |*e| {
            if (!e.used or !e.dirty or e.size == 0) continue;
            if (memWritable(e.addr, e.size)) {
                atomicStoreScalar(e.addr, e.orig[0..e.size]);
                restored += 1;
            }
            e.dirty = false;
        }
        self.dirty_count = 0;
        return restored;
    }

    /// On map unload/change, drop all cached pointers without touching freed partitions.
    pub fn resetWorld(self: *SnapshotStore) void {
        self.entries = @splat(.{});
        self.count = 0;
        self.dirty_count = 0;
    }
};

pub var snapshots: SnapshotStore = .{};

fn atomicStoreScalar(addr: Addr, bytes: []const u8) void {
    switch (bytes.len) {
        1 => {
            const v = std.mem.readInt(u8, bytes[0..1], .little);
            @atomicStore(u8, @as(*u8, @ptrFromInt(addr)), v, .release);
        },
        2 => {
            const v = std.mem.readInt(u16, bytes[0..2], .little);
            if ((addr & 1) == 0) {
                @atomicStore(u16, @as(*u16, @ptrFromInt(addr)), v, .release);
            } else {
                const dst: [*]u8 = @ptrFromInt(addr);
                @memcpy(dst[0..2], bytes[0..2]);
            }
        },
        4 => {
            const v = std.mem.readInt(u32, bytes[0..4], .little);
            if ((addr & 3) == 0) {
                @atomicStore(u32, @as(*u32, @ptrFromInt(addr)), v, .release);
            } else {
                const dst: [*]u8 = @ptrFromInt(addr);
                @memcpy(dst[0..4], bytes[0..4]);
            }
        },
        8 => {
            const v = std.mem.readInt(u64, bytes[0..8], .little);
            if ((addr & 7) == 0) {
                @atomicStore(u64, @as(*u64, @ptrFromInt(addr)), v, .release);
            } else {
                const dst: [*]u8 = @ptrFromInt(addr);
                @memcpy(dst[0..8], bytes[0..8]);
            }
        },
        else => {},
    }
}

// ---- Scalar Value Transformation (Pure Zig, Unit-Tested on Linux) ----

fn computeFloat(comptime T: type, orig: []const u8, is_mul: bool, value: f64, out: []u8) bool {
    const bits_len = @sizeOf(T);
    var orig_v: T = undefined;
    @memcpy(std.mem.asBytes(&orig_v), orig[0..bits_len]);
    if (!std.math.isFinite(orig_v)) return false;
    const res_f64: f64 = if (is_mul) @as(f64, orig_v) * value else value;
    const nv: T = @floatCast(res_f64);
    if (!std.math.isFinite(nv)) return false;
    @memcpy(out[0..bits_len], std.mem.asBytes(&nv));
    return true;
}

fn computeInt(
    comptime T: type,
    orig: []const u8,
    is_mul: bool,
    value: f64,
    clamp_positive_min_one: bool,
    out: []u8,
) bool {
    const bits_len = @sizeOf(T);
    var orig_v: T = undefined;
    @memcpy(std.mem.asBytes(&orig_v), orig[0..bits_len]);
    const raw: f64 = if (is_mul) @as(f64, @floatFromInt(orig_v)) * value else value;
    if (!std.math.isFinite(raw)) return false;
    const rounded = @round(raw);
    const min_f: f64 = @floatFromInt(std.math.minInt(T));
    const max_f: f64 = @floatFromInt(std.math.maxInt(T));
    // Guard against IEEE-754 f64 rounding to 2^63 / 2^64 boundary for 64-bit integers.
    if (T == i64) {
        if (rounded < -9_007_199_254_740_991.0 or rounded > 9_007_199_254_740_991.0) return false;
    } else if (T == u64) {
        if (rounded < 0.0 or rounded > 9_007_199_254_740_991.0) return false;
    } else {
        if (rounded < min_f or rounded > max_f) return false;
    }
    var nv: T = @intFromFloat(rounded);
    if (clamp_positive_min_one and is_mul and orig_v > 0 and value > 0.0 and nv < 1) {
        nv = 1;
    }
    @memcpy(out[0..bits_len], std.mem.asBytes(&nv));
    return true;
}

pub fn computeScalarBytes(kind: FbKind, orig: []const u8, is_mul: bool, value: f64, out: []u8) bool {
    const size = kind.scalarSize() orelse return false;
    if (orig.len < size or out.len < size or !std.math.isFinite(value)) return false;
    return switch (kind) {
        .float32 => computeFloat(f32, orig, is_mul, value, out),
        .float64 => computeFloat(f64, orig, is_mul, value, out),
        .int32, .enum_type => computeInt(i32, orig, is_mul, value, true, out),
        .uint32 => computeInt(u32, orig, is_mul, value, true, out),
        .boolean => blk: {
            out[0] = if (value != 0.0) 1 else 0;
            break :blk true;
        },
        .int16 => computeInt(i16, orig, is_mul, value, false, out),
        .uint16 => computeInt(u16, orig, is_mul, value, false, out),
        .int8 => computeInt(i8, orig, is_mul, value, false, out),
        .uint8 => computeInt(u8, orig, is_mul, value, false, out),
        .int64 => computeInt(i64, orig, is_mul, value, false, out),
        .uint64 => computeInt(u64, orig, is_mul, value, false, out),
        else => false,
    };
}

// ---- Frostbite fb::TypeInfo Runtime Reflection ----

const TypeInfoMeta = struct {
    info_data: Addr,
    kind: FbKind,
    total_size: u16,
};

const FieldDesc = struct {
    offset: u16,
    flags: u16,
    field_type: Addr,
};

pub const ResolvedField = struct {
    addr: Addr,
    kind: FbKind,
    size: u8,
    type_info_data: Addr,
};

fn readTypeInfoMeta(type_info: Addr) ?TypeInfoMeta {
    if (!inHost(type_info)) return null;
    const info = mem.spotPtr(type_info);
    if (!inHost(info)) return null;
    const hdr = mem.spotReadStruct([2]u16, info + 8) orelse return null;
    const kind = FbKind.fromFlags(hdr[0]) orelse return null;
    return .{
        .info_data = info,
        .kind = kind,
        .total_size = hdr[1],
    };
}

pub fn getObjectClassInfo(obj: Addr) ?Addr {
    if (!memReadable(obj, 16)) return null;
    const vt = mem.spotPtr(obj);
    if (!inHost(vt)) return null;
    const get_type = mem.spotPtr(vt);
    if (!inHost(get_type)) return null;
    // Sanity check GetType() starts with a standard RIP-relative LEA/MOV or JMP prologue.
    const b = mem.spotReadStruct([4]u8, get_type) orelse return null;
    if (!(b[0] == 0x48 or b[0] == 0x4C or b[0] == 0xE9 or b[0] == 0x40)) return null;
    const GetTypeFn = *const fn (Addr) callconv(.c) Addr;
    const fn_ptr: GetTypeFn = @ptrFromInt(get_type);
    const ci = fn_ptr(obj);
    const meta = readTypeInfoMeta(ci) orelse return null;
    if (meta.kind != .class) return null;
    return ci;
}

fn readTypeInfoName(type_info: Addr, buf: []u8) ?[]const u8 {
    const meta = readTypeInfoMeta(type_info) orelse return null;
    return mem.readGameString(mem.spotPtr(meta.info_data), buf);
}

pub fn getObjectTypeName(obj: Addr, buf: []u8) ?[]const u8 {
    const ci = getObjectClassInfo(obj) orelse return null;
    return readTypeInfoName(ci, buf);
}

/// Returns `TypeInfoData.m_totalSize` for a live `DataContainer*` via its runtime `ClassInfo`.
pub fn getObjectTotalSize(obj: Addr) ?u16 {
    const ci = getObjectClassInfo(obj) orelse return null;
    const meta = readTypeInfoMeta(ci) orelse return null;
    return if (meta.total_size >= 16) meta.total_size else null;
}

/// Resolve a non-array Class* pointer field directly on a live DataContainer via TypeInfo.
pub fn resolveClassPtr(obj: Addr, field_name: []const u8) Addr {
    const ci = getObjectClassInfo(obj) orelse return 0;
    const fd = findFieldInType(ci, field_name) orelse return 0;
    if ((fd.flags & 0x0040) != 0) return 0;
    if (fd.field_type != 0) {
        if (readTypeInfoMeta(fd.field_type)) |m| {
            if (m.kind != .class) return 0;
        }
    }
    const ptr = mem.spotPtr(obj + fd.offset);
    return if (getObjectClassInfo(ptr) != null) ptr else 0;
}

/// Find the byte offset of an array field on a live DataContainer via TypeInfo.
pub fn findArrayFieldOffset(obj: Addr, field_name: []const u8) ?u16 {
    const ci = getObjectClassInfo(obj) orelse return null;
    const fd = findFieldInType(ci, field_name) orelse return null;
    if ((fd.flags & 0x0040) == 0) {
        const meta = if (fd.field_type != 0) readTypeInfoMeta(fd.field_type) else null;
        if (meta == null or meta.?.kind != .array) return null;
    }
    return fd.offset;
}

fn findFieldInType(start_type: Addr, name: []const u8) ?FieldDesc {
    var cur = start_type;
    for (0..24) |_| {
        if (cur == 0) break;
        const meta = readTypeInfoMeta(cur) orelse return null;
        if (meta.kind != .class and meta.kind != .value_type) return null;
        const fcount = mem.spotReadStruct(u16, meta.info_data + 0x1A) orelse return null;
        const fields_off: usize = if (meta.kind == .class) 0x30 else 0x28;
        const fields = mem.spotPtr(meta.info_data + fields_off);
        if (fcount > 0 and fcount <= 256 and inHost(fields)) {
            for (0..fcount) |i| {
                const entry = fields + i * 0x18;
                const nptr = mem.spotPtr(entry);
                var fname_buf: [96]u8 = undefined;
                const fname = mem.readGameString(nptr, &fname_buf) orelse continue;
                if (std.ascii.eqlIgnoreCase(fname, name)) {
                    const fmeta = mem.spotReadStruct([2]u16, entry + 8) orelse return null;
                    return .{
                        .flags = fmeta[0],
                        .offset = fmeta[1],
                        .field_type = mem.spotPtr(entry + 16),
                    };
                }
            }
        }
        if (meta.kind != .class) break;
        const super_ci = mem.spotPtr(meta.info_data + 0x20);
        if (super_ci == 0 or super_ci == cur) break;
        cur = super_ci;
    }
    return null;
}

/// Fallback for engine math structs (`Vec2`/`Vec3`/`Vec4`) whose x/y/z/w may lack FieldInfoData.
fn resolveVecComponent(type_info: Addr, base_addr: Addr, seg: []const u8) ?ResolvedField {
    if (seg.len != 1) return null;
    var tname_buf: [32]u8 = undefined;
    const tname = readTypeInfoName(type_info, &tname_buf) orelse return null;
    const max_c: usize = if (std.ascii.eqlIgnoreCase(tname, "Vec2"))
        2
    else if (std.ascii.eqlIgnoreCase(tname, "Vec3"))
        3
    else if (std.ascii.eqlIgnoreCase(tname, "Vec4"))
        4
    else
        return null;
    const idx: usize = switch (seg[0]) {
        'x', 'X' => 0,
        'y', 'Y' => 1,
        'z', 'Z' => 2,
        'w', 'W' => 3,
        else => return null,
    };
    if (idx >= max_c) return null;
    return .{
        .addr = base_addr + idx * 4,
        .kind = .float32,
        .size = 4,
        .type_info_data = 0,
    };
}

/// Resolve a dot-separated Frostbite field path (e.g. `FireLogic.RateOfFire` or `Shot.InitialSpeed.z`)
/// starting from a live `DataContainer*` object.
pub fn resolveFieldPath(root_obj: Addr, dot_path: []const u8) ?ResolvedField {
    if (root_obj == 0 or dot_path.len == 0) return null;
    var cur_addr = root_obj;
    var cur_type = getObjectClassInfo(root_obj) orelse return null;

    var rest = dot_path;
    for (0..12) |_| {
        if (rest.len == 0) break;
        const dot = std.mem.findScalar(u8, rest, '.');
        const seg = if (dot) |d| rest[0..d] else rest;
        if (seg.len == 0 or seg.len >= 95) return null;

        const fd = findFieldInType(cur_type, seg) orelse {
            if (dot == null) return resolveVecComponent(cur_type, cur_addr, seg);
            return null;
        };
        // Reject array fields (bit 0x40 in field flags or kind == .array).
        if ((fd.flags & 0x0040) != 0) return null;

        const field_addr = cur_addr + fd.offset;
        const f_meta = if (fd.field_type != 0) readTypeInfoMeta(fd.field_type) else null;
        if (f_meta) |m| {
            if (m.kind == .array) return null;
        }

        if (dot == null) {
            const m = f_meta orelse return null;
            const ssz = m.kind.scalarSize() orelse return null;
            return .{
                .addr = field_addr,
                .kind = m.kind,
                .size = ssz,
                .type_info_data = m.info_data,
            };
        }

        if (f_meta != null and f_meta.?.kind == .value_type) {
            cur_addr = field_addr;
            cur_type = fd.field_type;
        } else if (f_meta == null or f_meta.?.kind == .class) {
            const next_obj = mem.spotPtr(field_addr);
            if (next_obj == 0) return null;
            cur_type = getObjectClassInfo(next_obj) orelse return null;
            cur_addr = next_obj;
        } else {
            return null;
        }
        rest = rest[dot.? + 1 ..];
    }
    return null;
}

pub fn applyResolvedField(rf: ResolvedField, is_mul: bool, value: f64) bool {
    if (rf.addr == 0 or rf.size == 0 or !std.math.isFinite(value)) return false;
    var orig_buf: [8]u8 = @splat(0);
    if (!snapshots.readOrigLive(rf.addr, orig_buf[0..rf.size])) return false;
    var out_buf: [8]u8 = @splat(0);
    if (!computeScalarBytes(rf.kind, orig_buf[0..rf.size], is_mul, value, out_buf[0..rf.size])) return false;
    return snapshots.writeLive(rf.addr, rf.kind, out_buf[0..rf.size]);
}

pub fn patchPath(root_obj: Addr, dot_path: []const u8, is_mul: bool, value: f64) bool {
    const rf = resolveFieldPath(root_obj, dot_path) orelse return false;
    return applyResolvedField(rf, is_mul, value);
}

/// Directly patches a Frostbite field inside an owned Shadow Copy without touching `snapshots`.
/// Reads the current (freshly cloned vanilla) bytes, computes the scaled/set scalar, and writes it.
pub fn patchPathDirect(root_obj: Addr, dot_path: []const u8, is_mul: bool, value: f64) bool {
    const rf = resolveFieldPath(root_obj, dot_path) orelse return false;
    if (rf.addr == 0 or rf.size == 0 or !std.math.isFinite(value)) return false;
    var cur_buf: [8]u8 = @splat(0);
    if (!mem.spotRead(rf.addr, cur_buf[0..rf.size])) return false;
    var out_buf: [8]u8 = @splat(0);
    if (!computeScalarBytes(rf.kind, cur_buf[0..rf.size], is_mul, value, out_buf[0..rf.size])) return false;
    if (!memWritable(rf.addr, rf.size)) return false;
    atomicStoreScalar(rf.addr, out_buf[0..rf.size]);
    return true;
}

pub fn patchFloatAddr(addr: Addr, mult: f64) u32 {
    var orig_v: f32 = 0.0;
    if (!snapshots.readOrigLive(addr, std.mem.asBytes(&orig_v)) or !std.math.isFinite(orig_v) or orig_v == 0.0) {
        return 0;
    }
    const nv: f32 = @floatCast(@as(f64, orig_v) * mult);
    if (!std.math.isFinite(nv)) return 0;
    return if (snapshots.writeLive(addr, .float32, std.mem.asBytes(&nv))) 1 else 0;
}

/// Directly scales a float inside an owned Shadow Copy without touching `snapshots`.
pub fn patchFloatAddrDirect(addr: Addr, mult: f64) u32 {
    var cur_v: f32 = 0.0;
    if (!mem.spotRead(addr, std.mem.asBytes(&cur_v)) or !std.math.isFinite(cur_v) or cur_v == 0.0) {
        return 0;
    }
    const nv: f32 = @floatCast(@as(f64, cur_v) * mult);
    if (!std.math.isFinite(nv) or !memWritable(addr, 4)) return 0;
    atomicStoreScalar(addr, std.mem.asBytes(&nv));
    return 1;
}

/// Read original (pre-tuning) f32 at a raw address (returns null if unreadable or non-finite).
pub fn readOrigFloatAddr(addr: Addr) ?f32 {
    var orig_v: f32 = 0.0;
    if (!snapshots.readOrigLive(addr, std.mem.asBytes(&orig_v)) or !std.math.isFinite(orig_v)) return null;
    return orig_v;
}

/// Convert original scalar bytes of any supported FbKind to f64 (pure-logic helper).
pub fn decodeScalarToF64(kind: FbKind, orig: []const u8) ?f64 {
    const size = kind.scalarSize() orelse return null;
    if (orig.len < size) return null;
    return switch (kind) {
        .float32 => blk: {
            var v: f32 = undefined;
            @memcpy(std.mem.asBytes(&v), orig[0..4]);
            break :blk if (std.math.isFinite(v)) @as(f64, v) else null;
        },
        .float64 => blk: {
            var v: f64 = undefined;
            @memcpy(std.mem.asBytes(&v), orig[0..8]);
            break :blk if (std.math.isFinite(v)) v else null;
        },
        .int32, .enum_type => @floatFromInt(std.mem.readInt(i32, orig[0..4], .little)),
        .uint32 => @floatFromInt(std.mem.readInt(u32, orig[0..4], .little)),
        .int16 => @floatFromInt(std.mem.readInt(i16, orig[0..2], .little)),
        .uint16 => @floatFromInt(std.mem.readInt(u16, orig[0..2], .little)),
        .int8 => @floatFromInt(std.mem.readInt(i8, orig[0..1], .little)),
        .uint8 => @floatFromInt(orig[0]),
        .boolean => if (orig[0] != 0) 1.0 else 0.0,
        .int64 => @floatFromInt(std.mem.readInt(i64, orig[0..8], .little)),
        .uint64 => @floatFromInt(std.mem.readInt(u64, orig[0..8], .little)),
        else => null,
    };
}

/// Read original (pre-tuning) scalar value along a Frostbite TypeInfo dot path as f32.
pub fn readOrigF32Path(root_obj: Addr, dot_path: []const u8) ?f32 {
    const rf = resolveFieldPath(root_obj, dot_path) orelse return null;
    var orig_buf: [8]u8 = @splat(0);
    if (!snapshots.readOrigLive(rf.addr, orig_buf[0..rf.size])) return null;
    const v = decodeScalarToF64(rf.kind, orig_buf[0..rf.size]) orelse return null;
    const f: f32 = @floatCast(v);
    return if (std.math.isFinite(f)) f else null;
}

/// Read original (pre-tuning) boolean along a Frostbite TypeInfo dot path.
pub fn readOrigBoolPath(root_obj: Addr, dot_path: []const u8) ?bool {
    const rf = resolveFieldPath(root_obj, dot_path) orelse return null;
    var orig_buf: [8]u8 = @splat(0);
    if (!snapshots.readOrigLive(rf.addr, orig_buf[0..rf.size])) return null;
    const v = decodeScalarToF64(rf.kind, orig_buf[0..rf.size]) orelse return null;
    return v != 0.0;
}

// ---- Host Unit Tests (Pure Reflection Value Math & Snapshot Store) ----

test "FbKind flags decoding and scalar sizes" {
    try std.testing.expectEqual(FbKind.class, FbKind.fromFlags(3 << 4).?);
    try std.testing.expectEqual(FbKind.float32, FbKind.fromFlags((19 << 4) | 0x8000).?);
    try std.testing.expectEqual(@as(?u8, 4), FbKind.float32.scalarSize());
    try std.testing.expectEqual(@as(?u8, 8), FbKind.float64.scalarSize());
    try std.testing.expectEqual(@as(?u8, 1), FbKind.boolean.scalarSize());
    try std.testing.expectEqual(@as(?u8, null), FbKind.array.scalarSize());
    try std.testing.expectEqual(@as(?u8, null), FbKind.cstring.scalarSize());
}

test "computeScalarBytes handles float, int, positive-mul clamping, and bool" {
    var orig: [8]u8 = @splat(0);
    var out: [8]u8 = @splat(0);

    // f32 mul
    const f_in: f32 = 550.0;
    @memcpy(orig[0..4], std.mem.asBytes(&f_in));
    try std.testing.expect(computeScalarBytes(.float32, orig[0..4], true, 1.5, out[0..4]));
    var f_out: f32 = 0;
    @memcpy(std.mem.asBytes(&f_out), out[0..4]);
    try std.testing.expectApproxEqAbs(@as(f32, 825.0), f_out, 0.001);

    // i32 mul clamps positive small result to >= 1
    const i_in: i32 = 1;
    @memcpy(orig[0..4], std.mem.asBytes(&i_in));
    try std.testing.expect(computeScalarBytes(.int32, orig[0..4], true, 0.2, out[0..4]));
    var i_out: i32 = 0;
    @memcpy(std.mem.asBytes(&i_out), out[0..4]);
    try std.testing.expectEqual(@as(i32, 1), i_out);

    // i32 set allows 0
    try std.testing.expect(computeScalarBytes(.int32, orig[0..4], false, 0.0, out[0..4]));
    @memcpy(std.mem.asBytes(&i_out), out[0..4]);
    try std.testing.expectEqual(@as(i32, 0), i_out);

    // u8 out-of-range rejected
    orig[0] = 10;
    try std.testing.expect(!computeScalarBytes(.uint8, orig[0..1], false, 300.0, out[0..1]));

    // boolean
    try std.testing.expect(computeScalarBytes(.boolean, orig[0..1], false, 1.0, out[0..1]));
    try std.testing.expectEqual(@as(u8, 1), out[0]);
    try std.testing.expect(computeScalarBytes(.boolean, orig[0..1], false, 0.0, out[0..1]));
    try std.testing.expectEqual(@as(u8, 0), out[0]);
}

test "SnapshotStore preserves true vanilla original across repeated edits and resets cleanly" {
    var store: SnapshotStore = .{};
    const addr: Addr = 0x140012340;
    const vanilla: f32 = 600.0;
    const edited: f32 = 1200.0;

    const e1 = store.captureOriginal(addr, .float32, std.mem.asBytes(&vanilla)) orelse return error.TestUnexpectedNull;
    store.markDirty(e1);
    try std.testing.expectEqual(@as(u32, 1), store.count);
    try std.testing.expectEqual(@as(u32, 1), store.dirty_count);

    // Second capture on the same address must NOT overwrite the vanilla original with the edited value
    const e2 = store.captureOriginal(addr, .float32, std.mem.asBytes(&edited)) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqual(e1, e2);
    const saved = store.lookupOrig(addr, 4) orelse return error.TestUnexpectedNull;
    var read_back: f32 = 0;
    @memcpy(std.mem.asBytes(&read_back), saved);
    try std.testing.expectEqual(vanilla, read_back);

    store.resetWorld();
    try std.testing.expectEqual(@as(u32, 0), store.count);
    try std.testing.expectEqual(@as(u32, 0), store.dirty_count);
    try std.testing.expect(store.lookupOrig(addr, 4) == null);
}
