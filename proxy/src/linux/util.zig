//! Zero-CRT string, UTF-16 command-line tokenizer, and PE header helpers for the Linux compat layer.

const std = @import("std");
const w = @import("../win32.zig");

pub inline fn asciiLowerA(c: u8) u8 {
    return std.ascii.toLower(c);
}

pub inline fn asciiLowerW(c: w.WCHAR) w.WCHAR {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

pub fn strLen(s: ?[*:0]const u8) usize {
    return if (s) |p| std.mem.len(p) else 0;
}

pub fn wcsLen(s: ?[*:0]const w.WCHAR) usize {
    return if (s) |p| std.mem.len(p) else 0;
}

pub fn strCmp(a: [*:0]const u8, b: [*:0]const u8) i32 {
    return switch (std.mem.orderZ(u8, a, b)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

pub fn strEq(a: ?[*:0]const u8, b: ?[*:0]const u8) bool {
    const pa = a orelse return false;
    const pb = b orelse return false;
    return std.mem.eql(u8, std.mem.span(pa), std.mem.span(pb));
}

pub fn strEqN(buf: ?[*]const u8, len_in: usize, lit: []const u8) bool {
    const p = buf orelse return false;
    var len = len_in;
    while (len > 0 and p[len - 1] == 0) len -= 1;
    return std.mem.eql(u8, p[0..len], lit);
}

pub fn strContainsI(hay_opt: ?[*:0]const u8, needle: []const u8) bool {
    const hay = hay_opt orelse return false;
    if (needle.len == 0) return false;
    return std.ascii.findIgnoreCase(std.mem.span(hay), needle) != null;
}

pub fn wcsContainsI(hay_opt: ?[*:0]const w.WCHAR, needle: []const u8) bool {
    const hay = hay_opt orelse return false;
    if (needle.len == 0) return false;
    var i: usize = 0;
    while (hay[i] != 0) : (i += 1) {
        var j: usize = 0;
        while (j < needle.len and hay[i + j] != 0 and asciiLowerW(hay[i + j]) == asciiLowerA(needle[j])) : (j += 1) {}
        if (j == needle.len) return true;
    }
    return false;
}

pub fn wcsEndsWithI(str_opt: ?[*:0]const w.WCHAR, suffix: []const u8) bool {
    const str = str_opt orelse return false;
    const slen = wcsLen(str);
    if (slen < suffix.len) return false;
    for (0..suffix.len) |i| {
        if (asciiLowerW(str[slen - suffix.len + i]) != asciiLowerA(suffix[i])) return false;
    }
    return true;
}

pub fn strTokenEqI(s: []const u8, lit: []const u8) bool {
    return std.ascii.eqlIgnoreCase(s, lit);
}

pub fn strTokenStartsI(s: []const u8, prefix: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(s, prefix);
}

pub fn wcsTokenEqI(s: []const w.WCHAR, lit: []const u8) bool {
    if (s.len != lit.len) return false;
    for (s, lit) |a, b| {
        if (asciiLowerW(a) != asciiLowerA(b)) return false;
    }
    return true;
}

pub fn wcsTokenStartsI(s: []const w.WCHAR, prefix: []const u8) bool {
    if (s.len < prefix.len) return false;
    for (s[0..prefix.len], prefix) |a, b| {
        if (asciiLowerW(a) != asciiLowerA(b)) return false;
    }
    return true;
}

pub fn nextTokenA(cursor: *?[*:0]const u8) ?[]const u8 {
    var p = cursor.* orelse return null;
    while (p[0] == ' ' or p[0] == '\t') p += 1;
    if (p[0] == 0) {
        cursor.* = p;
        return null;
    }
    const start = p;
    var in_quote = false;
    var len: usize = 0;
    while (p[len] != 0 and (in_quote or (p[len] != ' ' and p[len] != '\t'))) : (len += 1) {
        if (p[len] == '"') in_quote = !in_quote;
    }
    cursor.* = p + len;
    return start[0..len];
}

pub fn nextTokenW(cursor: *?[*:0]const w.WCHAR) ?[]const w.WCHAR {
    var p = cursor.* orelse return null;
    while (p[0] == ' ' or p[0] == '\t') p += 1;
    if (p[0] == 0) {
        cursor.* = p;
        return null;
    }
    const start = p;
    var in_quote = false;
    var len: usize = 0;
    while (p[len] != 0 and (in_quote or (p[len] != ' ' and p[len] != '\t'))) : (len += 1) {
        if (p[len] == '"') in_quote = !in_quote;
    }
    cursor.* = p + len;
    return start[0..len];
}

pub fn strHasSwitchI(cmd: ?[*:0]const u8, sw: ?[]const u8, sw_eq: ?[]const u8) bool {
    var cur = cmd;
    while (nextTokenA(&cur)) |tok| {
        if (sw) |s| if (strTokenEqI(tok, s)) return true;
        if (sw_eq) |s| if (strTokenStartsI(tok, s)) return true;
    }
    return false;
}

pub fn wcsHasSwitchI(cmd: ?[*:0]const w.WCHAR, sw: ?[]const u8, sw_eq: ?[]const u8) bool {
    var cur = cmd;
    while (nextTokenW(&cur)) |tok| {
        if (sw) |s| if (wcsTokenEqI(tok, s)) return true;
        if (sw_eq) |s| if (wcsTokenStartsI(tok, s)) return true;
    }
    return false;
}

pub fn buildSiblingPath(hmod: w.HINSTANCE, filename: [*:0]const w.WCHAR, out: []w.WCHAR) bool {
    if (out.len == 0) return false;
    const len = w.GetModuleFileNameW(hmod, out.ptr, @intCast(out.len));
    if (len == 0 or len >= out.len) return false;

    var dir_len: usize = len;
    while (dir_len > 0 and out[dir_len - 1] != '\\' and out[dir_len - 1] != '/') : (dir_len -= 1) {}

    const name_len = wcsLen(filename);
    if (dir_len + name_len >= out.len) return false;
    for (0..name_len) |i| {
        out[dir_len + i] = filename[i];
    }
    out[dir_len + name_len] = 0;
    return true;
}

pub fn peGetNtHeaders(hmod_opt: ?w.HMODULE) ?*w.IMAGE_NT_HEADERS64 {
    const hmod = hmod_opt orelse return null;
    const base = @intFromPtr(hmod);
    const dos: *const w.IMAGE_DOS_HEADER = @ptrFromInt(base);
    if (dos.e_magic != w.IMAGE_DOS_SIGNATURE) return null;
    if (dos.e_lfanew < @as(i32, @intCast(@sizeOf(w.IMAGE_DOS_HEADER))) or dos.e_lfanew > 0x10000) return null;
    const nt: *w.IMAGE_NT_HEADERS64 = @ptrFromInt(base + @as(usize, @intCast(dos.e_lfanew)));
    if (nt.Signature != w.IMAGE_NT_SIGNATURE) return null;
    if (nt.FileHeader.Machine != w.IMAGE_FILE_MACHINE_AMD64) return null;
    if (nt.OptionalHeader.Magic != w.IMAGE_NT_OPTIONAL_HDR64_MAGIC) return null;
    return nt;
}
