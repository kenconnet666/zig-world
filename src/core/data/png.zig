//! 最小的 PNG 编解码（截图、调试输出、和浏览器截图对照用）。格式见 PNG 规范（W3C，第三版）：签名、IHDR、IDAT、IEND，每块带 CRC-32。
//! - 编码：8 位 RGBA、不隔行，每行用 Up 过滤（减上一行；界面截图大片同色，过滤后大多是连着的 0），压缩两种：
//!   `.fast` 自己写的 RLE deflate（只找“重复上一个字节”的匹配、固定 Huffman 码表，同 zlib 的 Z_RLE 策略），
//!   `.small` 标准库的 zlib 6 级；调试构建里标准库的压缩很慢（2560×1600 的截图 6 级 3.5 秒、1 级 3.0 秒、只做 Huffman 1.7 秒，
//!   2026-12-05 量），截图用 `.fast`；
//! - 解码：8 位的灰度、灰度 + 透明、RGB、RGBA，不隔行（浏览器、Playwright 的截图都是这样），五种过滤都认，输出 RGBA。
const std = @import("std");

pub const Image = struct {
    width: u32,
    height: u32,
    /// 一行紧挨一行、每像素 4 字节（RGBA）
    rgba: []u8,

    pub fn deinit(img: Image, gpa: std.mem.Allocator) void {
        gpa.free(img.rgba);
    }
};

pub const DecodeError = error{ NotPng, Unsupported, Corrupt } || std.mem.Allocator.Error;

pub fn decode(gpa: std.mem.Allocator, png: []const u8) DecodeError!Image {
    if (png.len < 8 or !std.mem.eql(u8, png[0..8], "\x89PNG\r\n\x1a\n")) return error.NotPng;
    var width: u32 = 0;
    var height: u32 = 0;
    var channels: usize = 0;
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);
    var pos: usize = 8;
    while (pos + 12 <= png.len) {
        const len = std.mem.readInt(u32, png[pos..][0..4], .big);
        if (pos + 12 + len > png.len) return error.Corrupt;
        const kind = png[pos + 4 ..][0..4];
        const data = png[pos + 8 ..][0..len];
        pos += 12 + len;
        if (std.mem.eql(u8, kind, "IHDR")) {
            if (len != 13) return error.Corrupt;
            width = std.mem.readInt(u32, data[0..4], .big);
            height = std.mem.readInt(u32, data[4..8], .big);
            if (data[8] != 8 or data[12] != 0) return error.Unsupported; // 只认 8 位、不隔行
            channels = switch (data[9]) {
                0 => 1,
                2 => 3,
                4 => 2,
                6 => 4,
                else => return error.Unsupported, // 调色板、16 位用不上
            };
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(gpa, data);
        } else if (std.mem.eql(u8, kind, "IEND")) break;
    }
    if (width == 0 or height == 0 or channels == 0) return error.Corrupt;

    const stride = @as(usize, width) * channels;
    const raw = try gpa.alloc(u8, (stride + 1) * height);
    defer gpa.free(raw);
    {
        var in: std.Io.Reader = .fixed(idat.items);
        const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
        defer gpa.free(window);
        var d: std.compress.flate.Decompress = .init(&in, .zlib, window);
        d.reader.readSliceAll(raw) catch return error.Corrupt;
    }
    // 去过滤（就地：每行的过滤字节后面是这一行，前一行已经还原）
    const bpp = channels;
    for (0..height) |y| {
        const row = raw[y * (stride + 1) ..][0 .. stride + 1];
        const cur = row[1..];
        const prev: ?[]const u8 = if (y > 0) raw[(y - 1) * (stride + 1) + 1 ..][0..stride] else null;
        for (cur, 0..) |*b, i| {
            const a: u8 = if (i >= bpp) cur[i - bpp] else 0;
            const up: u8 = if (prev) |p| p[i] else 0;
            const c: u8 = if (i >= bpp) (if (prev) |p| p[i - bpp] else 0) else 0;
            b.* +%= switch (row[0]) {
                0 => 0,
                1 => a,
                2 => up,
                3 => @intCast((@as(u16, a) + up) / 2),
                4 => paeth(a, up, c),
                else => return error.Corrupt,
            };
        }
    }
    const out = try gpa.alloc(u8, @as(usize, width) * height * 4);
    errdefer gpa.free(out);
    for (0..height) |y| {
        const cur = raw[y * (stride + 1) + 1 ..][0..stride];
        for (0..width) |x| {
            const s = cur[x * channels ..][0..channels];
            const o = out[(y * width + x) * 4 ..][0..4];
            o.* = switch (channels) {
                1 => .{ s[0], s[0], s[0], 255 },
                2 => .{ s[0], s[0], s[0], s[1] },
                3 => .{ s[0], s[1], s[2], 255 },
                else => s[0..4].*,
            };
        }
    }
    return .{ .width = width, .height = height, .rgba = out };
}

fn paeth(a: u8, b: u8, c: u8) u8 {
    const p = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    return if (pa <= pb and pa <= pc) a else if (pb <= pc) b else c;
}

pub const EncodeOptions = struct {
    /// 像素的通道顺序：`.bgrx` 是交换链读回来的 BGRA（透明度不可靠，当成 255），过滤时顺手换成 RGBA，不用先另拷一遍
    order: enum { rgba, bgrx } = .rgba,
    /// `.fast`：自己的 RLE deflate，调试构建也快（截图、agent 看的图）；`.small`：标准库的 zlib 6 级（导出给人的图片）
    compression: enum { fast, small } = .fast,
};

/// pixels：一行紧挨一行、每像素 4 字节（顺序见 `EncodeOptions.order`）
pub fn encode(gpa: std.mem.Allocator, width: u32, height: u32, pixels: []const u8, opts: EncodeOptions) ![]u8 {
    std.debug.assert(pixels.len == @as(usize, width) * height * 4);
    const stride = @as(usize, width) * 4;
    const filtered = try gpa.alloc(u8, (stride + 1) * height);
    defer gpa.free(filtered);
    try filterUp(gpa, pixels, stride, height, opts.order == .bgrx, filtered);

    var buf: std.Io.Writer.Allocating = .init(gpa);
    errdefer buf.deinit();
    const w = &buf.writer;
    try w.writeAll("\x89PNG\r\n\x1a\n");
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // 位深
    ihdr[9] = 6; // RGBA
    ihdr[10] = 0; // 压缩：deflate
    ihdr[11] = 0; // 过滤方法 0
    ihdr[12] = 0; // 不隔行
    try chunk(w, "IHDR", &ihdr);

    switch (opts.compression) {
        .fast => {
            const z = try rleZlib(gpa, filtered);
            defer gpa.free(z);
            try chunk(w, "IDAT", z);
        },
        .small => {
            // 压缩器要求输出缓冲一开始就有容量（写头和块时不再要大小）
            var z = try std.Io.Writer.Allocating.initCapacity(gpa, 64 * 1024);
            defer z.deinit();
            const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
            defer gpa.free(window);
            var c = try std.compress.flate.Compress.init(&z.writer, window, .zlib, .level_6);
            try c.writer.writeAll(filtered);
            try c.finish();
            try chunk(w, "IDAT", z.written());
        },
    }
    try chunk(w, "IEND", "");
    return buf.toOwnedSlice();
}

/// 每行前面一个过滤类型字节（2 = Up），后面是这一行减上一行（第一行减 0）。一次 16 字节（向量），
/// bgrx 时先把这一行换成 RGBA、透明度填 255（换好的放在 cur，下一行减它）
fn filterUp(gpa: std.mem.Allocator, pixels: []const u8, stride: usize, height: u32, bgrx: bool, out: []u8) !void {
    const V = @Vector(16, u8);
    const swizzle = [16]i32{ 2, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15 };
    const alpha: V = .{ 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255 };
    const rows = try gpa.alloc(u8, stride * 2);
    defer gpa.free(rows);
    var prev = rows[0..stride];
    var cur = rows[stride..];
    @memset(prev, 0);
    for (0..height) |y| {
        const src = pixels[y * stride ..][0..stride];
        const dst = out[y * (stride + 1) ..][0 .. stride + 1];
        dst[0] = 2;
        var i: usize = 0;
        while (i + 16 <= stride) : (i += 16) {
            var v: V = src[i..][0..16].*;
            if (bgrx) v = @shuffle(u8, v, undefined, swizzle) | alpha;
            cur[i..][0..16].* = v;
            const p: V = prev[i..][0..16].*;
            dst[1 + i ..][0..16].* = v -% p;
        }
        // 一行不到 4 个像素的尾巴：逐像素
        while (i < stride) : (i += 4) {
            const px: [4]u8 = if (bgrx) .{ src[i + 2], src[i + 1], src[i], 255 } else src[i..][0..4].*;
            for (0..4) |k| {
                cur[i + k] = px[k];
                dst[1 + i + k] = px[k] -% prev[i + k];
            }
        }
        std.mem.swap([]u8, &prev, &cur);
    }
}

/// zlib 流：一个用固定 Huffman 码表的 deflate 块（RFC 1951 3.2.6），只找距离 1 的匹配（重复上一个字节）。
/// 过滤后的界面截图大多是长串的 0，一个匹配就是 258 字节；找重复一次比 32 字节（向量），调试构建也快
fn rleZlib(gpa: std.mem.Allocator, data: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, data.len / 8 + 64);
    try out.appendSlice(gpa, &.{ 0x78, 0x01 }); // zlib 头：deflate、32K 窗口、最快一档
    var bits: Bits = .{ .out = &out, .gpa = gpa };
    try bits.put(0b011, 3); // BFINAL = 1、BTYPE = 01（固定 Huffman）
    var i: usize = 0;
    while (i < data.len) {
        const b = data[i];
        try bits.literal(b);
        var run = repeats(data, i + 1, b);
        i += 1 + run;
        while (run >= 3) {
            const len: u16 = @intCast(@min(run, 258));
            try bits.match(len);
            run -= len;
        }
        for (0..run) |_| try bits.literal(b);
    }
    try bits.symbol(256); // 块结束
    try bits.flush();
    var footer: [4]u8 = undefined;
    std.mem.writeInt(u32, &footer, adler32(data), .big);
    try out.appendSlice(gpa, &footer);
    return out.toOwnedSlice(gpa);
}

/// data[start..] 开头有几个字节等于 b
fn repeats(data: []const u8, start: usize, b: u8) usize {
    const V = @Vector(32, u8);
    const want: V = @splat(b);
    var j = start;
    while (j + 32 <= data.len) : (j += 32) {
        const v: V = data[j..][0..32].*;
        const same: u32 = @bitCast(v == want);
        if (same != std.math.maxInt(u32)) return j + @ctz(~same) - start;
    }
    while (j < data.len and data[j] == b) j += 1;
    return j - start;
}

/// 往 deflate 流里写位（低位先写；Huffman 码按规范高位先，码表里已经倒好）
const Bits = struct {
    out: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    acc: u64 = 0,
    n: u6 = 0,

    fn put(b: *Bits, value: u32, count: u6) !void {
        b.acc |= @as(u64, value) << b.n;
        b.n += count;
        if (b.n >= 32) {
            var word: [4]u8 = undefined;
            std.mem.writeInt(u32, &word, @truncate(b.acc), .little);
            try b.out.appendSlice(b.gpa, &word);
            b.acc >>= 32;
            b.n -= 32;
        }
    }

    fn flush(b: *Bits) !void {
        while (b.n > 0) {
            try b.out.append(b.gpa, @truncate(b.acc));
            b.acc >>= 8;
            b.n -|= 8;
        }
    }

    fn symbol(b: *Bits, s: u16) !void {
        try b.put(fixed.codes[s], fixed.lens[s]);
    }

    fn literal(b: *Bits, byte: u8) !void {
        try b.symbol(byte);
    }

    /// 长度 3～258、距离 1 的匹配：长度码 + 额外位，距离码 0（5 位的 0，没有额外位）
    fn match(b: *Bits, len: u16) !void {
        const l = fixed.length[len - 3];
        try b.symbol(l.symbol);
        if (l.extra_bits > 0) try b.put(l.extra, l.extra_bits);
        try b.put(0, 5);
    }
};

/// 固定 Huffman 码表（RFC 1951 3.2.6），码已经按写位顺序倒好；长度 3～258 对应的符号和额外位
const fixed = blk: {
    @setEvalBranchQuota(20_000);
    var codes: [288]u16 = undefined;
    var lens: [288]u6 = undefined;
    for (0..288) |s| {
        const code: u16, const len: u6 = if (s < 144) .{ 0x30 + s, 8 } else if (s < 256) .{ 0x190 + s - 144, 9 } else if (s < 280) .{ s - 256, 7 } else .{ 0xC0 + s - 280, 8 };
        var rev: u16 = 0;
        for (0..len) |k| rev |= ((code >> k) & 1) << (len - 1 - k);
        codes[s] = rev;
        lens[s] = len;
    }
    const Len = struct { symbol: u16, extra_bits: u6, extra: u32 };
    const bases = [_]u16{ 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 };
    const extras = [_]u6{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
    var length: [256]Len = undefined;
    for (3..259) |l| {
        var k: usize = bases.len - 1;
        while (bases[k] > l) k -= 1;
        length[l - 3] = .{ .symbol = @intCast(257 + k), .extra_bits = extras[k], .extra = @intCast(l - bases[k]) };
    }
    break :blk .{ .codes = codes, .lens = lens, .length = length };
};

/// Adler-32（zlib 流的校验，RFC 1950）：一次 16 字节（向量）。标准库的是逐字节的循环，调试构建里 16 MB 要几百毫秒
fn adler32(data: []const u8) u32 {
    const base = 65521;
    const V = @Vector(16, u32);
    const weights: V = .{ 16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1 };
    var s1: u32 = 1;
    var s2: u32 = 0;
    var i: usize = 0;
    // 每段最多 5552 字节（zlib 的 NMAX）：不取模也不会溢出 u32
    while (i + 16 <= data.len) {
        const end = @min(data.len - (data.len - i) % 16, i + 5552);
        while (i < end) : (i += 16) {
            const bytes: @Vector(16, u8) = data[i..][0..16].*;
            const v: V = bytes;
            s2 += 16 * s1 + @reduce(.Add, v * weights);
            s1 += @reduce(.Add, v);
        }
        s1 %= base;
        s2 %= base;
    }
    for (data[i..]) |b| {
        s1 = (s1 + b) % base;
        s2 = (s2 + s1) % base;
    }
    return (s2 << 16) | s1;
}

fn chunk(w: *std.Io.Writer, comptime kind: *const [4]u8, data: []const u8) !void {
    try w.writeInt(u32, @intCast(data.len), .big);
    try w.writeAll(kind);
    try w.writeAll(data);
    var crc: std.hash.Crc32 = .init();
    crc.update(kind);
    crc.update(data);
    try w.writeInt(u32, crc.final(), .big);
}

test "PNG：签名、IHDR、各块 CRC 正确，IDAT 解压后是过滤过的行" {
    const gpa = std.testing.allocator;
    // 2×2：红、绿 / 蓝、半透明白
    const px = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128 };
    const png = try encode(gpa, 2, 2, &px, .{});
    defer gpa.free(png);
    try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", png[0..8]);
    try std.testing.expectEqualSlices(u8, "IHDR", png[12..16]);
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, png[16..20], .big));
    // 逐块验 CRC，取出 IDAT
    var pos: usize = 8;
    var idat: []const u8 = "";
    while (pos < png.len) {
        const len = std.mem.readInt(u32, png[pos..][0..4], .big);
        const kind = png[pos + 4 ..][0..4];
        const data = png[pos + 8 ..][0..len];
        var crc: std.hash.Crc32 = .init();
        crc.update(kind);
        crc.update(data);
        try std.testing.expectEqual(crc.final(), std.mem.readInt(u32, png[pos + 8 + len ..][0..4], .big));
        if (std.mem.eql(u8, kind, "IDAT")) idat = data;
        pos += 12 + len;
    }
    var in: std.Io.Reader = .fixed(idat);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var d: std.compress.flate.Decompress = .init(&in, .zlib, &window);
    var out: [64]u8 = undefined;
    const n = try d.reader.readSliceShort(&out);
    try std.testing.expectEqual(@as(usize, 2 * (1 + 8)), n);
    // 第一行 Up 过滤：上一行是 0，等于原样；第二行是和第一行的差
    try std.testing.expectEqual(@as(u8, 2), out[0]);
    try std.testing.expectEqualSlices(u8, px[0..8], out[1..9]);
    try std.testing.expectEqual(@as(u8, 2), out[9]);
    try std.testing.expectEqual(px[8] -% px[0], out[10]);
}

test "PNG：编码再解码原样还原（快的 RLE 和标准库 zlib 两种压缩、BGRA 输入）；Paeth 和平均过滤按规范还原" {
    const gpa = std.testing.allocator;
    var px: [7 * 5 * 4]u8 = undefined;
    for (&px, 0..) |*b, i| b.* = @truncate(i * 37 + (i / 28) * 11);
    for ([_]EncodeOptions{ .{}, .{ .compression = .small } }) |opts| {
        const png = try encode(gpa, 7, 5, &px, opts);
        defer gpa.free(png);
        const img = try decode(gpa, png);
        defer img.deinit(gpa);
        try std.testing.expectEqual(@as(u32, 7), img.width);
        try std.testing.expectEqualSlices(u8, &px, img.rgba);
    }
    // 像界面截图：大片同色加几条杂色（长串重复、跨行、超过 258 的重复都有），BGRA 输入、透明度不可靠
    const w = 300;
    const h = 40;
    const bgra = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(bgra);
    for (0..h) |y| for (0..w) |x| {
        const p = bgra[(y * w + x) * 4 ..][0..4];
        p.* = if (y % 13 == 5 or x == 77) .{ @truncate(x * 7), @truncate(y * 3), @truncate(x + y), 0 } else .{ 30, 31, 32, 0 };
    };
    const png = try encode(gpa, w, h, bgra, .{ .order = .bgrx });
    defer gpa.free(png);
    const img = try decode(gpa, png);
    defer img.deinit(gpa);
    for (0..w * h) |i| {
        const b = bgra[i * 4 ..][0..4];
        try std.testing.expectEqualSlices(u8, &.{ b[2], b[1], b[0], 255 }, img.rgba[i * 4 ..][0..4]);
    }
    // Adler-32 和标准库的一致（含不到 16 字节的尾巴、超过 5552 字节要取模的长度）
    for ([_]usize{ 0, 1, 15, 16, 17, 5552, 5553, 20000, bgra.len }) |n| try std.testing.expectEqual(std.hash.Adler32.permute(1, bgra[0..n]), adler32(bgra[0..n]));
    // 纯色的图压得很小：只有第一行（重复间隔是 4 字节、不是 1）是字面量，后面的行过滤后全是 0，不到原始像素的 5%
    @memset(bgra, 40);
    const flat = try encode(gpa, w, h, bgra, .{ .order = .bgrx });
    defer gpa.free(flat);
    try std.testing.expect(flat.len < w * h * 4 / 20);
    // Paeth：规范里的例子
    try std.testing.expectEqual(@as(u8, 10), paeth(10, 20, 20));
    try std.testing.expectEqual(@as(u8, 20), paeth(10, 20, 10));
    try std.testing.expectError(error.NotPng, decode(gpa, "GIF89a"));
}
