//! Lock-free, stack-buffered logger for `bf1_proxy.log` / `bf1_proxy_server.log`.
//! Must remain lock-free (no SRWLOCK) because hooks invoke it inside DllMain / Loader Lock.

const std = @import("std");
const w = @import("../win32.zig");
const util = @import("util.zig");

var g_log_file: w.HANDLE = w.INVALID_HANDLE_VALUE;
var g_log_path: [4096]w.WCHAR = @splat(0);

/// Formats a null-terminated UTF-16LE string as readable UTF-8 (non-printable control chars -> '?').
pub const Wstr = struct {
    ptr: ?[*:0]const w.WCHAR,

    pub fn format(self: Wstr, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const s = self.ptr orelse return;
        const units = std.mem.span(s);
        var i: usize = 0;
        while (i < units.len) {
            const u = units[i];
            if (u >= 0x20 and u < 0x7F) {
                try writer.writeByte(@intCast(u));
                i += 1;
            } else if (u < 0x20 or u == 0x7F) {
                try writer.writeByte('?');
                i += 1;
            } else if (u >= 0xD800 and u <= 0xDBFF and i + 1 < units.len and units[i + 1] >= 0xDC00 and units[i + 1] <= 0xDFFF) {
                const cp: u21 = 0x10000 + (@as(u21, u - 0xD800) << 10) + @as(u21, units[i + 1] - 0xDC00);
                var utf8: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &utf8) catch 0;
                if (n > 0) try writer.writeAll(utf8[0..n]) else try writer.writeByte('?');
                i += 2;
            } else if (u >= 0xD800 and u <= 0xDFFF) {
                try writer.writeByte('?');
                i += 1;
            } else {
                var utf8: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(@intCast(u), &utf8) catch 0;
                if (n > 0) try writer.writeAll(utf8[0..n]) else try writer.writeByte('?');
                i += 1;
            }
        }
    }
};

/// Formats a nullable null-terminated C string safely.
pub const Cstr = struct {
    ptr: ?[*:0]const u8,

    pub fn format(self: Cstr, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const s = self.ptr orelse return;
        try writer.writeAll(std.mem.span(s));
    }
};

/// Formats a length-bounded byte buffer as printable ASCII (stopping at NUL).
pub const StrN = struct {
    ptr: ?[*]const u8,
    len: usize,

    pub fn format(self: StrN, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const s = self.ptr orelse return;
        for (0..self.len) |i| {
            const c = s[i];
            if (c == 0) break;
            try writer.writeByte(if (c >= 0x20 and c < 0x7F) c else '?');
        }
    }
};

pub fn open(hself: w.HINSTANCE) void {
    const is_server = util.wcsHasSwitchI(w.GetCommandLineW(), "-server", null);
    const name: [*:0]const w.WCHAR = if (is_server) w.L("bf1_proxy_server.log") else w.L("bf1_proxy.log");
    if (util.buildSiblingPath(hself, name, &g_log_path)) {
        g_log_file = w.CreateFileW(
            @ptrCast(&g_log_path),
            w.FILE_APPEND_DATA,
            w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
            null,
            w.OPEN_ALWAYS,
            w.FILE_ATTRIBUTE_NORMAL,
            null,
        );
    }
    lineKv("=== linux compat attach ===", w.GetCurrentProcessId(), if (is_server) 1 else 0, 0);
}

pub fn write(data: []const u8) void {
    if (g_log_file != w.INVALID_HANDLE_VALUE and data.len > 0) {
        var written: w.DWORD = 0;
        _ = w.WriteFile(g_log_file, data.ptr, @intCast(data.len), &written, null);
    }
}

/// Formats one CRLF-terminated log line onto a fixed stack buffer (truncating cleanly on overflow).
pub fn lineFmt(comptime pattern: []const u8, args: anytype) void {
    var storage: [512]u8 = undefined;
    var writer = std.Io.Writer.fixed(storage[0 .. storage.len - 2]);
    writer.print(pattern, args) catch {};
    const n = writer.end;
    storage[n] = '\r';
    storage[n + 1] = '\n';
    write(storage[0 .. n + 2]);
}

pub fn lineKv(tag: []const u8, a: u64, b: u64, c: u64) void {
    lineFmt("{s} a=0x{x} b=0x{x} c=0x{x}", .{ tag, a, b, c });
}

pub fn lineStr(tag: []const u8, s: [*:0]const u8) void {
    lineFmt("{s}{f}", .{ tag, Cstr{ .ptr = s } });
}

pub fn lineSlice(tag: []const u8, s: []const u8) void {
    lineFmt("{s}{s}", .{ tag, s });
}

pub fn lineWstr(tag: []const u8, s: ?[*:0]const w.WCHAR) void {
    lineFmt("{s}{f}", .{ tag, Wstr{ .ptr = s } });
}
