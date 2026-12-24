//! INI settings parser, pure-Zig SHA-256 file hasher, bot name loader, and UTF-16 path helpers.

const std = @import("std");
const w = @import("win32.zig");
const lx_util = @import("linux/util.zig");

pub fn lastPathSep(buf: []const w.WCHAR) ?usize {
    var last: ?usize = null;
    for (buf, 0..) |c, i| {
        if (c == 0) break;
        if (c == '\\' or c == '/') last = i;
    }
    return last;
}

pub fn replaceBasenameW(src: []const w.WCHAR, filename: [*:0]const w.WCHAR, dst: []w.WCHAR) bool {
    const slash = lastPathSep(src) orelse return false;
    const prefix_len = slash + 1;
    const name_len = lx_util.wcsLen(filename);
    if (prefix_len + name_len >= dst.len) return false;
    @memcpy(dst[0..prefix_len], src[0..prefix_len]);
    for (0..name_len) |i| {
        dst[prefix_len + i] = filename[i];
    }
    dst[prefix_len + name_len] = 0;
    return true;
}

pub fn profileUintSetting(
    ini: [*:0]const w.WCHAR,
    section: [*:0]const w.WCHAR,
    key: [*:0]const w.WCHAR,
    fallback: u32,
    maximum: u32,
) u32 {
    var text: [256]w.WCHAR = @splat(0);
    const n = w.GetPrivateProfileStringW(section, key, w.L(""), &text, 256, ini);
    var len: usize = @min(@as(usize, n), 255);
    var has_comment = false;
    for (0..len) |i| {
        if (text[i] == ';' or text[i] == '#') {
            len = i;
            has_comment = true;
            break;
        }
    }
    if (!has_comment and n == 255) return fallback;

    var start: usize = 0;
    while (start < len and (text[start] == ' ' or text[start] == '\t')) start += 1;
    while (len > start and (text[len - 1] == ' ' or text[len - 1] == '\t')) len -= 1;

    if (len - start >= 2 and (text[start] == '"' or text[start] == '\'') and text[len - 1] == text[start]) {
        start += 1;
        len -= 1;
    }
    while (start < len and (text[start] == ' ' or text[start] == '\t')) start += 1;
    while (len > start and (text[len - 1] == ' ' or text[len - 1] == '\t')) len -= 1;

    if (start >= len) return fallback;
    if (text[start] == '+') start += 1;
    if (start >= len or text[start] < '0' or text[start] > '9') return fallback;

    var value: u64 = 0;
    for (text[start..len]) |ch| {
        if (ch < '0' or ch > '9') return fallback;
        value = value * 10 + (ch - '0');
        if (value > maximum) return fallback;
    }
    return @intCast(value);
}

const PFN_BCryptOpenAlgorithmProvider = *const fn (*?*anyopaque, [*:0]const w.WCHAR, ?[*:0]const w.WCHAR, w.ULONG) callconv(.winapi) w.NTSTATUS;
const PFN_BCryptHash = *const fn (*anyopaque, ?[*]const u8, w.ULONG, [*]const u8, w.ULONG, [*]u8, w.ULONG) callconv(.winapi) w.NTSTATUS;

var g_bcrypt_once: w.INIT_ONCE = .{};
var g_bcrypt_alg: ?*anyopaque = null;
var g_bcrypt_hash: ?PFN_BCryptHash = null;

fn initBcrypt(_: *w.INIT_ONCE, _: ?*anyopaque, _: *?*anyopaque) callconv(.winapi) w.BOOL {
    const mod = w.LoadLibraryExW(w.L("bcrypt.dll"), null, w.LOAD_LIBRARY_SEARCH_SYSTEM32) orelse
        w.LoadLibraryW(w.L("bcrypt.dll")) orelse return w.FALSE;
    const open_raw = w.GetProcAddress(mod, "BCryptOpenAlgorithmProvider") orelse return w.FALSE;
    const hash_raw = w.GetProcAddress(mod, "BCryptHash") orelse return w.FALSE;
    const open_fn: PFN_BCryptOpenAlgorithmProvider = @ptrCast(@alignCast(open_raw));
    var alg: ?*anyopaque = null;
    if (open_fn(&alg, w.L("SHA256"), null, 0) != 0 or alg == null) return w.FALSE;
    g_bcrypt_alg = alg;
    g_bcrypt_hash = @ptrCast(@alignCast(hash_raw));
    return w.TRUE;
}

fn hashSliceSha256(data: []const u8, digest: *[32]u8) void {
    if (data.len <= 0x7FFFFFFF and w.InitOnceExecuteOnce(&g_bcrypt_once, initBcrypt, null, null) != 0) {
        if (g_bcrypt_alg) |alg| {
            if (g_bcrypt_hash) |hash_fn| {
                if (hash_fn(alg, null, 0, data.ptr, @intCast(data.len), digest, 32) == 0) {
                    return;
                }
            }
        }
    }
    std.crypto.hash.sha2.Sha256.hash(data, digest, .{});
}

fn formatDigestHex(digest: *const [32]u8, out: *[64]u8) void {
    out.* = std.fmt.bytesToHex(digest.*, .lower);
}

pub fn fileSha256Hex(h: w.HANDLE, out: *[64]u8) bool {
    var size: i64 = 0;
    if (w.GetFileSizeEx(h, &size) == 0 or size <= 0) return false;
    const usize_len: u64 = @intCast(size);

    // Zero-copy fast path: MapViewOfFile + dynamic bcrypt.dll!BCryptHash (SHA-NI/AVX2 in Wine)
    if (usize_len <= 0x7FFFFFFF) {
        if (w.CreateFileMappingW(h, null, w.PAGE_READONLY, 0, 0, null)) |mapping| {
            defer _ = w.CloseHandle(mapping);
            if (w.MapViewOfFile(mapping, w.FILE_MAP_READ, 0, 0, @intCast(usize_len))) |view| {
                defer _ = w.UnmapViewOfFile(view);
                const slice: []const u8 = @as([*]const u8, @ptrCast(view))[0..@intCast(usize_len)];
                var digest: [32]u8 = undefined;
                hashSliceSha256(slice, &digest);
                formatDigestHex(&digest, out);
                return true;
            }
        }
    }

    // Small-stack (4 KiB) fallback if MapViewOfFile is unavailable
    var zero: i64 = 0;
    if (w.SetFilePointerEx(h, 0, &zero, w.FILE_BEGIN) == 0) return false;

    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [4096]u8 = undefined;
    var remaining: u64 = usize_len;
    while (remaining > 0) {
        const want: w.DWORD = @intCast(@min(remaining, buf.len));
        var got: w.DWORD = 0;
        if (w.ReadFile(h, &buf, want, &got, null) == 0 or got == 0) return false;
        hasher.update(buf[0..got]);
        remaining -= got;
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    formatDigestHex(&digest, out);
    return true;
}

// ---- Bot Name Table ----

pub var bot_names: [255][24]u8 = @splat(@splat(0));
pub var name_count: u32 = 0;
pub var name_seed: u32 = 0;

fn addBotName(name: []const u8, count: *u32) void {
    if (count.* >= 255 or name.len == 0 or name.len > 23) return;
    for (0..count.*) |i| {
        if (std.ascii.eqlIgnoreCase(std.mem.sliceTo(&bot_names[i], 0), name)) return;
    }
    @memcpy(bot_names[count.*][0..name.len], name);
    bot_names[count.*][name.len] = 0;
    count.* += 1;
}

pub fn loadBotNames(path: [*:0]const w.WCHAR) void {
    const prefixes = [_][]const u8{
        "Amber", "Arctic", "Ash",  "Birch", "Blue", "Copper", "Dusk",   "Flint",
        "Frost", "Gold",   "Grey", "Iron",  "Jade", "Red",    "Silver", "Slate",
    };
    const suffixes = [_][]const u8{
        "Badger", "Bear",  "Crane", "Crow", "Falcon", "Finch", "Fox",   "Hare",
        "Hawk",   "Heron", "Lark",  "Lynx", "Otter",  "Owl",   "Raven", "Wolf",
    };

    var count: u32 = 0;
    const h = w.CreateFileW(
        path,
        w.GENERIC_READ,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE,
        null,
        w.OPEN_EXISTING,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h != w.INVALID_HANDLE_VALUE) {
        defer _ = w.CloseHandle(h);
        var fsize: i64 = 0;
        if (w.GetFileSizeEx(h, &fsize) != 0 and fsize > 0) {
            const map_len: usize = @intCast(@min(fsize, 256 * 1024));
            if (w.CreateFileMappingW(h, null, w.PAGE_READONLY, 0, 0, null)) |mapping| {
                defer _ = w.CloseHandle(mapping);
                if (w.MapViewOfFile(mapping, w.FILE_MAP_READ, 0, 0, map_len)) |view| {
                    defer _ = w.UnmapViewOfFile(view);
                    var data: []const u8 = @as([*]const u8, @ptrCast(view))[0..map_len];
                    if (data.len >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF) {
                        data = data[3..];
                    }
                    var it = std.mem.splitScalar(u8, data, '\n');
                    while (it.next()) |raw_line| {
                        if (count >= 255) break;
                        const line = std.mem.trim(u8, raw_line, " \t\r");
                        if (line.len == 0 or line.len > 23) continue;
                        var clean = true;
                        for (line) |ch| {
                            if (ch < 32 or ch == 127) {
                                clean = false;
                                break;
                            }
                        }
                        if (clean and std.unicode.utf8ValidateSlice(line)) {
                            addBotName(line, &count);
                        }
                    }
                }
            }
        }
    }

    name_count = count;
    var i: u32 = 0;
    while (count < 255 and i < 256) : (i += 1) {
        var fb: [24]u8 = undefined;
        const slot = (name_seed +% ((name_seed >> 8) | 1) *% i) & 255;
        const s = std.fmt.bufPrint(&fb, "{s}{s}", .{ prefixes[slot >> 4], suffixes[slot & 15] }) catch continue;
        addBotName(s, &count);
    }
}

pub fn nameSlot(i: u32, count: u32, generation: u32) u32 {
    if (count == 0) return 0;
    var step = (name_seed >> 8) % count + 1;
    while (std.math.gcd(count, step) != 1) {
        step += 1;
    }
    return (name_seed % count + generation % count + i * step) % count;
}
