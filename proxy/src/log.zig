//! Thread-safe gameplay logger (`bf1bot_patch.log` / `bf1bot_test5.log`) with persistent append handle
//! (minimizing wineserver IPC) and optional thread-local batching.

const std = @import("std");
const w = @import("win32.zig");
const ini = @import("ini.zig");

pub const PATH_CAP: usize = 4096;

pub var g_logpath: [PATH_CAP]w.WCHAR = @splat(0);
pub var g_temp_log: [PATH_CAP]w.WCHAR = @splat(0);

var g_logcs: w.SRWLOCK = .{};
var g_log_handle: w.HANDLE = w.INVALID_HANDLE_VALUE;
var g_log_using_temp: bool = false;

pub const LogBatch = struct {
    used: usize = 0,
    text: [8192]u8 = undefined,
};

pub threadlocal var current_batch: ?*LogBatch = null;

fn openAppendHandle(path: [*:0]const w.WCHAR) w.HANDLE {
    const attr = w.GetFileAttributesW(path);
    if (attr != w.INVALID_FILE_ATTRIBUTES and (attr & w.FILE_ATTRIBUTE_READONLY) != 0) {
        return w.INVALID_HANDLE_VALUE;
    }
    return w.CreateFileW(
        path,
        w.FILE_APPEND_DATA,
        w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
        null,
        w.OPEN_ALWAYS,
        w.FILE_ATTRIBUTE_NORMAL,
        null,
    );
}

fn closeHandleLocked() void {
    if (g_log_handle != w.INVALID_HANDLE_VALUE) {
        _ = w.CloseHandle(g_log_handle);
        g_log_handle = w.INVALID_HANDLE_VALUE;
    }
    g_log_using_temp = false;
}

pub fn switchBasename(src: []const w.WCHAR, filename: [*:0]const w.WCHAR) bool {
    w.AcquireSRWLockExclusive(&g_logcs);
    defer w.ReleaseSRWLockExclusive(&g_logcs);
    closeHandleLocked();
    return ini.replaceBasenameW(src, filename, &g_logpath);
}

pub fn close() void {
    w.AcquireSRWLockExclusive(&g_logcs);
    defer w.ReleaseSRWLockExclusive(&g_logcs);
    closeHandleLocked();
}

fn writeLocked(data: []const u8) void {
    if (g_log_handle == w.INVALID_HANDLE_VALUE) {
        if (g_logpath[0] != 0) {
            g_log_handle = openAppendHandle(@ptrCast(&g_logpath));
            g_log_using_temp = false;
        }
        if (g_log_handle == w.INVALID_HANDLE_VALUE and g_temp_log[0] != 0) {
            g_log_handle = openAppendHandle(@ptrCast(&g_temp_log));
            g_log_using_temp = (g_log_handle != w.INVALID_HANDLE_VALUE);
        }
    }

    if (g_log_handle != w.INVALID_HANDLE_VALUE) {
        var written: w.DWORD = 0;
        if (w.WriteFile(g_log_handle, data.ptr, @intCast(data.len), &written, null) != 0 and written == data.len) {
            return;
        }
        closeHandleLocked();
        // One fallback attempt on temp log if primary failed
        if (g_temp_log[0] != 0) {
            g_log_handle = openAppendHandle(@ptrCast(&g_temp_log));
            if (g_log_handle != w.INVALID_HANDLE_VALUE) {
                g_log_using_temp = true;
                if (w.WriteFile(g_log_handle, data.ptr, @intCast(data.len), &written, null) != 0 and written == data.len) {
                    return;
                }
                closeHandleLocked();
            }
        }
    }

    var dbg: [1024]u8 = undefined;
    const n = @min(data.len, dbg.len - 1);
    @memcpy(dbg[0..n], data[0..n]);
    dbg[n] = 0;
    w.OutputDebugStringA(@ptrCast(&dbg));
}

pub fn writeRaw(data: []const u8) void {
    if (data.len == 0) return;
    w.AcquireSRWLockExclusive(&g_logcs);
    defer w.ReleaseSRWLockExclusive(&g_logcs);
    writeLocked(data);
}

/// Non-blocking panic sink: always emits to OutputDebugStringA and opportunistically writes
/// to the log file only if the SRWLOCK is uncontended (preventing self-deadlock).
pub fn writePanic(msg: []const u8) void {
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(buf[0 .. buf.len - 3], "[PANIC pid={d}] {s}", .{
        w.GetCurrentProcessId(), msg,
    }) catch blk: {
        const prefix = "[PANIC] ";
        @memcpy(buf[0..prefix.len], prefix);
        const avail = buf.len - 3 - prefix.len;
        const n = @min(msg.len, avail);
        @memcpy(buf[prefix.len .. prefix.len + n], msg[0..n]);
        break :blk buf[0 .. prefix.len + n];
    };
    const total = line.len;
    buf[total] = '\r';
    buf[total + 1] = '\n';
    buf[total + 2] = 0;
    w.OutputDebugStringA(@ptrCast(&buf));

    if (w.TryAcquireSRWLockExclusive(&g_logcs) != 0) {
        defer w.ReleaseSRWLockExclusive(&g_logcs);
        writeLocked(buf[0 .. total + 2]);
    }
}

pub fn plog(comptime fmt: []const u8, args: anytype) void {
    var buf: [1536]u8 = undefined;
    var st: w.SYSTEMTIME = .{};
    w.GetLocalTime(&st);

    const prefix = std.fmt.bufPrint(buf[0 .. buf.len - 3], "[{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3} pid={d}] ", .{
        st.wHour, st.wMinute, st.wSecond, st.wMilliseconds, w.GetCurrentProcessId(),
    }) catch return;

    const rest = buf[prefix.len .. buf.len - 3];
    const body = std.fmt.bufPrint(rest, fmt, args) catch |err| switch (err) {
        error.NoSpaceLeft => rest,
    };

    var total = prefix.len + body.len;
    buf[total] = '\r';
    total += 1;
    buf[total] = '\n';
    total += 1;
    buf[total] = 0;

    if (current_batch) |batch| {
        if (batch.used + total >= batch.text.len) {
            writeRaw(batch.text[0..batch.used]);
            batch.used = 0;
        }
        @memcpy(batch.text[batch.used .. batch.used + total], buf[0..total]);
        batch.used += total;
    } else {
        writeRaw(buf[0..total]);
    }
}
