//! Pure-Zig MS-XCA 2.2.4 XPRESS-Huffman decompressor, ntdll compression hooks,
//! and cabinet.dll IAT / delay-import table patcher for Wine/Proton.

const w = @import("../win32.zig");
const lx_log = @import("log.zig");
const util = @import("util.zig");

const PFN_RtlGetCompressionWorkSpaceSize = *const fn (w.USHORT, ?*w.ULONG, ?*w.ULONG) callconv(.winapi) w.LONG;
const PFN_RtlDecompressBuffer = *const fn (w.USHORT, ?[*]u8, w.ULONG, ?[*]const u8, w.ULONG, ?*w.ULONG) callconv(.winapi) w.LONG;
const PFN_RtlDecompressBufferEx = *const fn (w.USHORT, ?[*]u8, w.ULONG, ?[*]const u8, w.ULONG, ?*w.ULONG, ?*anyopaque) callconv(.winapi) w.LONG;
const PFN_RtlDecompressBufferEx2 = *const fn (w.USHORT, ?[*]u8, w.ULONG, ?[*]const u8, w.ULONG, w.ULONG, ?*w.ULONG, ?*anyopaque) callconv(.winapi) w.LONG;

var orig_RtlGetCompressionWorkSpaceSize: ?PFN_RtlGetCompressionWorkSpaceSize = null;
var orig_RtlDecompressBuffer: ?PFN_RtlDecompressBuffer = null;
var orig_RtlDecompressBufferEx: ?PFN_RtlDecompressBufferEx = null;
var orig_RtlDecompressBufferEx2: ?PFN_RtlDecompressBufferEx2 = null;

inline fn readU16Safe(in: []const u8, pos: *usize) u32 {
    if (pos.* + 2 <= in.len) {
        const v: u32 = @as(u32, in[pos.*]) | (@as(u32, in[pos.* + 1]) << 8);
        pos.* += 2;
        return v;
    } else if (pos.* < in.len) {
        const v: u32 = in[pos.*];
        pos.* += 1;
        return v;
    }
    return 0;
}

inline fn consumeBits(in: []const u8, pos: *usize, next_bits: *u32, extra_bits: *i32, n: u5) void {
    next_bits.* <<= n;
    extra_bits.* -= n;
    if (extra_bits.* < 0) {
        const word = readU16Safe(in, pos);
        const shift: u5 = @intCast(-extra_bits.*);
        next_bits.* |= word << shift;
        extra_bits.* += 16;
    }
}

fn buildHuffTable(in: []const u8, in_pos: *usize, table: [*]u16) bool {
    if (in_pos.* + 256 > in.len) return false;

    var lens: [512]u8 = undefined;
    for (0..256) |i| {
        const b = in[in_pos.* + i];
        lens[2 * i] = b & 0x0F;
        lens[2 * i + 1] = b >> 4;
    }
    in_pos.* += 256;

    var pos: u32 = 0;
    var bits: u5 = 1;
    while (bits <= 15) : (bits += 1) {
        for (0..512) |sym| {
            if (lens[sym] == bits) {
                const count: u32 = @as(u32, 1) << (15 - bits);
                if (pos + count > 32768) return false;
                const entry: u16 = @intCast((sym << 4) | bits);
                @memset(table[pos .. pos + count], entry);
                pos += count;
            }
        }
    }
    return pos == 32768;
}

fn isEofSymbol(in: []const u8, in_pos: usize, next_bits: u32) bool {
    if (next_bits != 0) return false;
    if (in_pos >= in.len) return true;
    if (in.len - in_pos > 2) return false;
    for (in[in_pos..]) |b| {
        if (b != 0) return false;
    }
    return true;
}

fn decodeMatchLen(sym: u32, in: []const u8, in_pos: *usize) ?u32 {
    var mlen: u32 = sym & 0x0F;
    if (mlen == 15) {
        if (in_pos.* >= in.len) return null;
        const extra: u32 = in[in_pos.*];
        in_pos.* += 1;
        if (extra < 255) {
            mlen = 15 + extra;
        } else {
            if (in_pos.* + 2 > in.len) return null;
            var word: u32 = @as(u32, in[in_pos.*]) | (@as(u32, in[in_pos.* + 1]) << 8);
            in_pos.* += 2;
            if (word == 0) {
                if (in_pos.* + 4 > in.len) return null;
                word = @as(u32, in[in_pos.*]) |
                    (@as(u32, in[in_pos.* + 1]) << 8) |
                    (@as(u32, in[in_pos.* + 2]) << 16) |
                    (@as(u32, in[in_pos.* + 3]) << 24);
                in_pos.* += 4;
            }
            mlen = word;
        }
    }
    return mlen + 3;
}

/// Pure-Zig MS-XCA 2.2.4 XPRESS-Huffman slice decompressor (also callable in Linux host unit tests).
pub fn decompressXpressHuffSlice(out: []u8, in: []const u8, chunk_sz_in: usize, table: *[32768]u16) ?usize {
    if (in.len == 0) return 0;
    const chunk_sz = if (chunk_sz_in == 0) 65536 else chunk_sz_in;

    var in_pos: usize = 0;
    var out_pos: usize = 0;
    var done = false;

    while (!done and out_pos < out.len and in_pos < in.len) {
        if (!buildHuffTable(in, &in_pos, table)) return null;

        const w0 = readU16Safe(in, &in_pos);
        const w1 = readU16Safe(in, &in_pos);
        var next_bits: u32 = (w0 << 16) | w1;
        var extra_bits: i32 = 16;

        const block_end = @min(out_pos + chunk_sz, out.len);
        while (out_pos < block_end) {
            const entry = table[next_bits >> 17];
            const sym: u32 = entry >> 4;
            const blen: u5 = @intCast(entry & 0x0F);
            consumeBits(in, &in_pos, &next_bits, &extra_bits, blen);

            if (sym < 256) {
                out[out_pos] = @intCast(sym);
                out_pos += 1;
                continue;
            }

            if (sym == 256 and (isEofSymbol(in, in_pos, next_bits) or out_pos == 0 or out_pos + 3 > out.len)) {
                done = true;
                break;
            }

            const mlen = decodeMatchLen(sym, in, &in_pos) orelse return null;
            const obits: u5 = @intCast((sym - 256) >> 4);
            var offset: u32 = @as(u32, 1) << obits;
            if (obits > 0) {
                const shift: u5 = @intCast(32 - @as(u6, obits));
                offset += next_bits >> shift;
                consumeBits(in, &in_pos, &next_bits, &extra_bits, obits);
            }

            if (offset == 0 or offset > out_pos or mlen > out.len - out_pos) {
                return null;
            }
            if (offset >= mlen) {
                const src = out[out_pos - offset .. out_pos - offset + mlen];
                @memcpy(out[out_pos .. out_pos + mlen], src);
                out_pos += mlen;
            } else if (offset == 1) {
                @memset(out[out_pos .. out_pos + mlen], out[out_pos - 1]);
                out_pos += mlen;
            } else {
                for (0..mlen) |_| {
                    out[out_pos] = out[out_pos - offset];
                    out_pos += 1;
                }
            }
        }
    }
    return out_pos;
}

fn xpressHuffDecompress(
    out_ptr: ?[*]u8,
    out_size: usize,
    in_ptr: ?[*]const u8,
    in_size: usize,
    chunk_sz_in: usize,
    final_size: ?*w.ULONG,
    workspace: ?*anyopaque,
) w.LONG {
    const out_raw = out_ptr orelse return w.STATUS_BAD_COMPRESSION_BUFFER;
    const in_raw = in_ptr orelse return w.STATUS_BAD_COMPRESSION_BUFFER;
    if (in_size == 0) {
        if (final_size) |fs| fs.* = 0;
        return w.STATUS_SUCCESS;
    }

    var alloc_table = false;
    var table: *[32768]u16 = undefined;
    if (workspace) |ws| {
        table = @ptrCast(@alignCast(ws));
    } else {
        const mem = w.VirtualAlloc(null, 32768 * @sizeOf(u16), w.MEM_COMMIT | w.MEM_RESERVE, w.PAGE_READWRITE) orelse
            return w.STATUS_BAD_COMPRESSION_BUFFER;
        table = @ptrCast(@alignCast(mem));
        alloc_table = true;
    }
    defer if (alloc_table) {
        _ = w.VirtualFree(@ptrCast(table), 0, w.MEM_RELEASE);
    };

    const out_pos = decompressXpressHuffSlice(out_raw[0..out_size], in_raw[0..in_size], chunk_sz_in, table) orelse
        return w.STATUS_BAD_COMPRESSION_BUFFER;
    if (final_size) |fs| fs.* = @intCast(out_pos);
    return w.STATUS_SUCCESS;
}

fn hookRtlGetCompressionWorkSpaceSize(
    format: w.USHORT,
    buf_ws: ?*w.ULONG,
    frag_ws: ?*w.ULONG,
) callconv(.winapi) w.LONG {
    if ((format & 0x00FF) == w.COMPRESSION_FORMAT_XPRESS_HUFF) {
        if (buf_ws) |p| p.* = 0x20000;
        if (frag_ws) |p| p.* = 0x20000;
        return w.STATUS_SUCCESS;
    }
    if (orig_RtlGetCompressionWorkSpaceSize) |f| return f(format, buf_ws, frag_ws);
    return w.STATUS_UNSUPPORTED_COMPRESSION;
}

fn hookRtlDecompressBuffer(
    format: w.USHORT,
    out_buf: ?[*]u8,
    out_sz: w.ULONG,
    in_buf: ?[*]const u8,
    in_sz: w.ULONG,
    final_sz: ?*w.ULONG,
) callconv(.winapi) w.LONG {
    if ((format & 0x00FF) == w.COMPRESSION_FORMAT_XPRESS_HUFF) {
        const st = xpressHuffDecompress(out_buf, out_sz, in_buf, in_sz, 65536, final_sz, null);
        const logged_out: u64 = if (st == w.STATUS_SUCCESS) (if (final_sz) |p| p.* else 0) else 0;
        lx_log.lineKv("[XCA] RtlDecompressBuffer", in_sz, logged_out, @as(u32, @bitCast(st)));
        return st;
    }
    if (orig_RtlDecompressBuffer) |f| return f(format, out_buf, out_sz, in_buf, in_sz, final_sz);
    return w.STATUS_UNSUPPORTED_COMPRESSION;
}

fn hookRtlDecompressBufferEx(
    format: w.USHORT,
    out_buf: ?[*]u8,
    out_sz: w.ULONG,
    in_buf: ?[*]const u8,
    in_sz: w.ULONG,
    final_sz: ?*w.ULONG,
    workspace: ?*anyopaque,
) callconv(.winapi) w.LONG {
    if ((format & 0x00FF) == w.COMPRESSION_FORMAT_XPRESS_HUFF) {
        const st = xpressHuffDecompress(out_buf, out_sz, in_buf, in_sz, 65536, final_sz, workspace);
        const logged_out: u64 = if (st == w.STATUS_SUCCESS) (if (final_sz) |p| p.* else 0) else 0;
        lx_log.lineKv("[XCA] RtlDecompressBufferEx", in_sz, logged_out, @as(u32, @bitCast(st)));
        return st;
    }
    if (orig_RtlDecompressBufferEx) |f| return f(format, out_buf, out_sz, in_buf, in_sz, final_sz, workspace);
    if (orig_RtlDecompressBuffer) |f| return f(format, out_buf, out_sz, in_buf, in_sz, final_sz);
    return w.STATUS_UNSUPPORTED_COMPRESSION;
}

fn hookRtlDecompressBufferEx2(
    format: w.USHORT,
    out_buf: ?[*]u8,
    out_sz: w.ULONG,
    in_buf: ?[*]const u8,
    in_sz: w.ULONG,
    chunk_sz: w.ULONG,
    final_sz: ?*w.ULONG,
    workspace: ?*anyopaque,
) callconv(.winapi) w.LONG {
    if ((format & 0x00FF) == w.COMPRESSION_FORMAT_XPRESS_HUFF) {
        const st = xpressHuffDecompress(
            out_buf,
            out_sz,
            in_buf,
            in_sz,
            if (chunk_sz != 0) chunk_sz else 65536,
            final_sz,
            workspace,
        );
        const logged_out: u64 = if (st == w.STATUS_SUCCESS) (if (final_sz) |p| p.* else 0) else 0;
        lx_log.lineKv("[XCA] RtlDecompressBufferEx2", in_sz, logged_out, @as(u32, @bitCast(st)));
        return st;
    }
    if (orig_RtlDecompressBufferEx2) |f| return f(format, out_buf, out_sz, in_buf, in_sz, chunk_sz, final_sz, workspace);
    if (orig_RtlDecompressBuffer) |f| return f(format, out_buf, out_sz, in_buf, in_sz, final_sz);
    return w.STATUS_UNSUPPORTED_COMPRESSION;
}

fn lookupXcaReplacement(name: [*:0]const u8) ?*const anyopaque {
    if (util.strEq(name, "RtlGetCompressionWorkSpaceSize")) return @ptrCast(&hookRtlGetCompressionWorkSpaceSize);
    if (util.strEq(name, "RtlDecompressBuffer")) return @ptrCast(&hookRtlDecompressBuffer);
    if (util.strEq(name, "RtlDecompressBufferEx")) return @ptrCast(&hookRtlDecompressBufferEx);
    if (util.strEq(name, "RtlDecompressBufferEx2")) return @ptrCast(&hookRtlDecompressBufferEx2);
    return null;
}

fn patchThunkPair(base: usize, orig_thunk_in: [*]w.IMAGE_THUNK_DATA64, iat_thunk_in: [*]w.IMAGE_THUNK_DATA64) void {
    var orig_thunk = orig_thunk_in;
    var iat_thunk = iat_thunk_in;
    while (orig_thunk[0].value != 0) : ({
        orig_thunk += 1;
        iat_thunk += 1;
    }) {
        if ((orig_thunk[0].value & (@as(u64, 1) << 63)) != 0) continue;
        const imp: *const w.IMAGE_IMPORT_BY_NAME = @ptrFromInt(base + @as(usize, @intCast(orig_thunk[0].value)));
        const name: [*:0]const u8 = @ptrCast(&imp.Name);
        const rep = lookupXcaReplacement(name) orelse continue;
        var old_prot: w.DWORD = 0;
        if (w.VirtualProtect(@ptrCast(&iat_thunk[0].value), @sizeOf(u64), w.PAGE_READWRITE, &old_prot) != 0) {
            iat_thunk[0].value = @intFromPtr(rep);
            _ = w.VirtualProtect(@ptrCast(&iat_thunk[0].value), @sizeOf(u64), old_prot, &old_prot);
            lx_log.lineStr("[IAT] patched cabinet.dll -> ", name);
        }
    }
}

pub fn createHooks() void {
    _ = w.MH_CreateHookApi(w.L("ntdll.dll"), "RtlGetCompressionWorkSpaceSize", @ptrCast(&hookRtlGetCompressionWorkSpaceSize), @ptrCast(&orig_RtlGetCompressionWorkSpaceSize));
    _ = w.MH_CreateHookApi(w.L("ntdll.dll"), "RtlDecompressBuffer", @ptrCast(&hookRtlDecompressBuffer), @ptrCast(&orig_RtlDecompressBuffer));
    _ = w.MH_CreateHookApi(w.L("ntdll.dll"), "RtlDecompressBufferEx", @ptrCast(&hookRtlDecompressBufferEx), @ptrCast(&orig_RtlDecompressBufferEx));
    _ = w.MH_CreateHookApi(w.L("ntdll.dll"), "RtlDecompressBufferEx2", @ptrCast(&hookRtlDecompressBufferEx2), @ptrCast(&orig_RtlDecompressBufferEx2));
}

pub fn patchCabinetIat() void {
    const hcab = w.LoadLibraryW(w.L("cabinet.dll")) orelse {
        lx_log.lineKv("[IAT] LoadLibraryW(cabinet.dll) failed", w.GetLastError(), 0, 0);
        return;
    };
    const nt = util.peGetNtHeaders(hcab) orelse return;
    const base = @intFromPtr(hcab);

    const imp_dir = nt.OptionalHeader.DataDirectory[w.IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (imp_dir.VirtualAddress != 0 and imp_dir.Size != 0) {
        var desc: [*]w.IMAGE_IMPORT_DESCRIPTOR = @ptrFromInt(base + imp_dir.VirtualAddress);
        while (desc[0].Name != 0) : (desc += 1) {
            const oft_rva = if (desc[0].OriginalFirstThunk != 0) desc[0].OriginalFirstThunk else desc[0].FirstThunk;
            const orig_thunk: [*]w.IMAGE_THUNK_DATA64 = @ptrFromInt(base + oft_rva);
            const iat_thunk: [*]w.IMAGE_THUNK_DATA64 = @ptrFromInt(base + desc[0].FirstThunk);
            patchThunkPair(base, orig_thunk, iat_thunk);
        }
    }

    const dly_dir = nt.OptionalHeader.DataDirectory[w.IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT];
    if (dly_dir.VirtualAddress != 0 and dly_dir.Size != 0) {
        var desc: [*]w.IMAGE_DELAYLOAD_DESCRIPTOR = @ptrFromInt(base + dly_dir.VirtualAddress);
        while (desc[0].DllNameRVA != 0) : (desc += 1) {
            if ((desc[0].Attributes & 1) == 0) continue;
            const orig_thunk: [*]w.IMAGE_THUNK_DATA64 = @ptrFromInt(base + desc[0].ImportNameTableRVA);
            const iat_thunk: [*]w.IMAGE_THUNK_DATA64 = @ptrFromInt(base + desc[0].ImportAddressTableRVA);
            patchThunkPair(base, orig_thunk, iat_thunk);
        }
    }
}

// ---- Host Unit Tests (MS-XCA 2.2.4 XPRESS-Huffman) ----

const std = @import("std");

const TestXcaEncoder = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,
    bit_word: u16 = 0,
    bit_count: u5 = 0,
    // XPRESS-Huffman interleaves 16-bit bitstream words with extra match-length bytes:
    // each time the reader refills a 16-bit word, it reads from the current stream position.
    // For simple test fixtures we write the 256-byte nibble table + canonical 4-bit codes.

    fn putU8(self: *TestXcaEncoder, b: u8) void {
        self.buf[self.len] = b;
        self.len += 1;
    }

    fn putU16(self: *TestXcaEncoder, v: u16) void {
        self.buf[self.len] = @truncate(v);
        self.buf[self.len + 1] = @truncate(v >> 8);
        self.len += 2;
    }
};

/// Build a valid 256-byte canonical Huffman table where every symbol in `syms` (must be power-of-2 count <= 16)
/// has equal bit length `log2(syms.len)`. Returns each symbol's canonical code in `codes_out`.
fn buildUniformTable(enc: *TestXcaEncoder, syms: []const u16, bits: u4, codes_out: []u16) void {
    var lens: [512]u8 = @splat(0);
    for (syms) |s| lens[s] = bits;
    for (0..256) |i| {
        enc.putU8((lens[2 * i] & 0x0F) | ((lens[2 * i + 1] & 0x0F) << 4));
    }
    // Canonical codes for uniform bit-length are simply 0, 1, 2, ... in ascending symbol order.
    var sorted: [16]u16 = undefined;
    @memcpy(sorted[0..syms.len], syms);
    std.mem.sort(u16, sorted[0..syms.len], {}, std.sort.asc(u16));
    for (syms, 0..) |s, i| {
        for (sorted[0..syms.len], 0..) |ss, code| {
            if (ss == s) {
                codes_out[i] = @intCast(code);
                break;
            }
        }
    }
}

const BitWriter = struct {
    words: [128]u16 = undefined,
    word_count: usize = 0,
    cur: u16 = 0,
    used: u5 = 0,

    fn writeBits(self: *BitWriter, val: u16, n: u5) void {
        var i: u5 = n;
        while (i > 0) {
            i -= 1;
            self.cur = (self.cur << 1) | @as(u16, @truncate((val >> @intCast(i)) & 1));
            self.used += 1;
            if (self.used == 16) {
                self.words[self.word_count] = self.cur;
                self.word_count += 1;
                self.cur = 0;
                self.used = 0;
            }
        }
    }

    fn flush(self: *BitWriter) []const u16 {
        if (self.used > 0) {
            self.words[self.word_count] = self.cur << @intCast(16 - @as(u6, self.used));
            self.word_count += 1;
            self.cur = 0;
            self.used = 0;
        }
        // Ensure at least 2 words for initial 32-bit shift register priming
        while (self.word_count < 2) {
            self.words[self.word_count] = 0;
            self.word_count += 1;
        }
        return self.words[0..self.word_count];
    }
};

test "xca empty and truncated inputs" {
    var table: [32768]u16 = undefined;
    var out: [64]u8 = undefined;
    try std.testing.expectEqual(@as(?usize, 0), decompressXpressHuffSlice(&out, &.{}, 65536, &table));
    const short: [100]u8 = @splat(0);
    try std.testing.expectEqual(@as(?usize, null), decompressXpressHuffSlice(&out, &short, 65536, &table));
}

test "xca literal + non-overlapping memcpy + RLE memset + overlapping LZ77" {
    // Alphabet of 8 symbols (uniform 3-bit canonical codes):
    // 'A' (65), 'B' (66), 'C' (67), 'D' (68),
    // EOF = 256,
    // match non-overlap: obits=2 (offset 4..7), mlen_nib=1 (len=4) -> sym = 256 + (2<<4) + 1 = 289
    // match RLE:         obits=0 (offset 1),    mlen_nib=5 (len=8) -> sym = 256 + (0<<4) + 5 = 261
    // match overlap:     obits=1 (offset 2..3), mlen_nib=7 (len=10)-> sym = 256 + (1<<4) + 7 = 279
    const syms = [_]u16{ 'A', 'B', 'C', 'D', 256, 261, 279, 289 };
    var codes: [8]u16 = undefined;
    var enc: TestXcaEncoder = .{};
    buildUniformTable(&enc, &syms, 3, &codes);

    var bw: BitWriter = .{};
    // Emit "ABCD"
    bw.writeBits(codes[0], 3); // A
    bw.writeBits(codes[1], 3); // B
    bw.writeBits(codes[2], 3); // C
    bw.writeBits(codes[3], 3); // D
    // Non-overlapping match: offset=4 (obits=2, extra=0b00), len=4 -> copies "ABCD" -> "ABCDABCD"
    bw.writeBits(codes[7], 3);
    bw.writeBits(0b00, 2);
    // RLE match: offset=1 (obits=0), len=8 -> copies 'D' x 8 -> "ABCDABCDDDDDDDDD"
    bw.writeBits(codes[5], 3);
    // Emit "XYZ" equivalent using 'A','B','C' then overlapping match offset=3 (obits=1, extra=1), len=10
    bw.writeBits(codes[0], 3); // A
    bw.writeBits(codes[1], 3); // B
    bw.writeBits(codes[2], 3); // C
    bw.writeBits(codes[6], 3);
    bw.writeBits(1, 1); // offset = (1<<1) + 1 = 3 -> repeats "ABC" x 3 + "A" = "ABCABCABCA"
    // EOF
    bw.writeBits(codes[4], 3);

    for (bw.flush()) |word| enc.putU16(word);

    var table: [32768]u16 = undefined;
    var out: [64]u8 = @splat(0);
    const n = decompressXpressHuffSlice(&out, enc.buf[0..enc.len], 65536, &table) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqualStrings("ABCDABCDDDDDDDDDABCABCABCABCA", out[0..n]);
}

test "xca extended match length (>= 18) and invalid offset rejection" {
    // 4 symbols (uniform 2-bit codes): 'Z' (90), EOF (256), ext-RLE sym = 256 + (0<<4) + 15 = 271 (len=18+extra), bad-offset sym = 256 + (3<<4) + 0 = 304 (offset 8..15)
    const syms = [_]u16{ 'Z', 256, 271, 304 };
    var codes: [4]u16 = undefined;

    // Case 1: extended match length with extra byte = 5 -> mlen = 15 + 5 + 3 = 23 -> 'Z' + 23*'Z' = 24*'Z'
    var enc: TestXcaEncoder = .{};
    buildUniformTable(&enc, &syms, 2, &codes);
    // After initial 32-bit load (w0, w1), decoder reads 2 bits ('Z') + 2 bits (271), then reads 1 extra byte from in_pos (after w0, w1)!
    var bw: BitWriter = .{};
    bw.writeBits(codes[0], 2); // 'Z'
    bw.writeBits(codes[2], 2); // sym 271 (ext RLE)
    bw.writeBits(codes[1], 2); // EOF
    const words = bw.flush();
    enc.putU16(words[0]);
    enc.putU16(words[1]);
    enc.putU8(5); // extra byte -> mlen = 15 + 5 + 3 = 23

    var table: [32768]u16 = undefined;
    var out: [64]u8 = @splat(0);
    const n = decompressXpressHuffSlice(&out, enc.buf[0..enc.len], 65536, &table) orelse return error.TestUnexpectedNull;
    try std.testing.expectEqual(@as(usize, 24), n);
    for (out[0..24]) |c| try std.testing.expectEqual(@as(u8, 'Z'), c);

    // Case 2: offset > out_pos must return null
    var enc2: TestXcaEncoder = .{};
    buildUniformTable(&enc2, &syms, 2, &codes);
    var bw2: BitWriter = .{};
    bw2.writeBits(codes[0], 2); // 1 byte emitted
    bw2.writeBits(codes[3], 2); // sym 304 -> offset >= 8 > out_pos(1)
    bw2.writeBits(0, 3);
    for (bw2.flush()) |word| enc2.putU16(word);
    try std.testing.expectEqual(@as(?usize, null), decompressXpressHuffSlice(&out, enc2.buf[0..enc2.len], 65536, &table));
}
