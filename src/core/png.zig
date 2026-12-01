//! 最小的 PNG 编码：8 位 RGBA、不隔行，每行用 Sub / Up 里压得更小的那种过滤，标准库的 zlib 压缩（截图、调试输出用）。
//! 格式见 PNG 规范（W3C，第三版）：签名、IHDR、IDAT、IEND，每块带 CRC-32。
const std = @import("std");

/// rgba：一行紧挨一行、每像素 4 字节
pub fn encode(gpa: std.mem.Allocator, width: u32, height: u32, rgba: []const u8) ![]u8 {
    std.debug.assert(rgba.len == @as(usize, width) * height * 4);
    // 过滤：每行前面一个过滤类型字节
    const stride = @as(usize, width) * 4;
    const filtered = try gpa.alloc(u8, (stride + 1) * height);
    defer gpa.free(filtered);
    const sub = try gpa.alloc(u8, stride);
    defer gpa.free(sub);
    for (0..height) |y| {
        const row = rgba[y * stride ..][0..stride];
        const out = filtered[y * (stride + 1) ..][0 .. stride + 1];
        // Sub：减左边一个像素；Up：减上一行。按"绝对值之和"挑（PNG 规范建议的启发式），截图大片同色时两者都很小
        var sum_sub: u64 = 0;
        var sum_up: u64 = 0;
        for (0..stride) |i| {
            sub[i] = row[i] -% (if (i >= 4) row[i - 4] else 0);
            sum_sub += @min(sub[i], 256 - @as(u16, sub[i]));
            const up = row[i] -% (if (y > 0) rgba[(y - 1) * stride + i] else 0);
            out[i + 1] = up;
            sum_up += @min(up, 256 - @as(u16, up));
        }
        if (sum_sub < sum_up) {
            out[0] = 1;
            @memcpy(out[1..], sub);
        } else out[0] = 2;
    }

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

    // 压缩器要求输出缓冲一开始就有容量（写头和块时不再要大小）
    var z = try std.Io.Writer.Allocating.initCapacity(gpa, 64 * 1024);
    defer z.deinit();
    {
        const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
        defer gpa.free(window);
        var c = try std.compress.flate.Compress.init(&z.writer, window, .zlib, .level_6);
        try c.writer.writeAll(filtered);
        try c.finish();
    }
    try chunk(w, "IDAT", z.written());
    try chunk(w, "IEND", "");
    return buf.toOwnedSlice();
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
    const png = try encode(gpa, 2, 2, &px);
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
    // 第一行：Sub 和 Up 一样大时取 Up（上一行是 0，等于原样）
    try std.testing.expectEqual(@as(u8, 2), out[0]);
    try std.testing.expectEqualSlices(u8, px[0..8], out[1..9]);
}
