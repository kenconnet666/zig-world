//! cmap：码点 → 字形号。按平台 / 编码挑子表（同 HarfBuzz 的 find_best_subtable）：全平面 (3,10) → (0,6) → (0,4)，
//! BMP (3,1) → (0,3) → (0,2) → (0,1) → (0,0)，最后是符号字体 (3,0)（码点在 U+F000 起的私用区，ASCII 范围查不到时加 0xF000 再查）。
//! 子表格式支持 0、4、6、10、12、13；另有格式 14 的变体选择子表（表情 U+FE0F、汉字异体 IVS）。
//! 格式按 OpenType 规范 cmap 一章，对照 read-fonts tables/cmap.rs。
const std = @import("std");
const sfnt = @import("sfnt.zig");
const read = sfnt.read;
const Error = sfnt.Error;

pub const Cmap = struct {
    /// 主子表
    main: []const u8,
    format: u16,
    /// 符号字体（(3,0) 子表）
    symbol: bool = false,
    /// 格式 14（可能没有）
    variations: ?[]const u8 = null,

    pub fn init(f: *const sfnt.Font) Error!Cmap {
        const t = try f.requireTable(sfnt.tag("cmap"));
        const n = try read(u16, t, 2);
        var best: ?[]const u8 = null;
        var best_rank: u8 = 0;
        var best_format: u16 = 0;
        var best_symbol = false;
        var variations: ?[]const u8 = null;
        for (0..n) |i| {
            const rec = 4 + i * 8;
            const platform = try read(u16, t, rec);
            const encoding = try read(u16, t, rec + 2);
            const offset = try read(u32, t, rec + 4);
            if (offset >= t.len) return error.Malformed;
            const sub = t[offset..];
            const format = try read(u16, sub, 0);
            if (format == 14) {
                if (platform == 0 and encoding == 5) variations = sub;
                continue;
            }
            switch (format) {
                0, 4, 6, 10, 12, 13 => {},
                else => continue,
            }
            // 越大越好
            const rank: u8 = switch (platform) {
                3 => switch (encoding) {
                    10 => 9,
                    1 => 6,
                    0 => 1,
                    else => 0,
                },
                0 => switch (encoding) {
                    6 => 8,
                    4 => 7,
                    3 => 5,
                    2 => 4,
                    1 => 3,
                    0 => 2,
                    else => 0,
                },
                else => 0,
            };
            if (rank > best_rank) {
                best_rank = rank;
                best = sub;
                best_format = format;
                best_symbol = platform == 3 and encoding == 0;
            }
        }
        return .{ .main = best orelse return error.Unsupported, .format = best_format, .symbol = best_symbol, .variations = variations };
    }

    /// 码点的字形号；没有返回 0（.notdef）
    pub fn glyph(c: *const Cmap, cp: u21) u16 {
        const g = c.lookup(cp);
        if (g == 0 and c.symbol and cp <= 0x00FF) return c.lookup(0xF000 + cp);
        return g;
    }

    fn lookup(c: *const Cmap, cp: u21) u16 {
        return switch (c.format) {
            0 => format0(c.main, cp) catch 0,
            4 => format4(c.main, cp) catch 0,
            6 => format6(c.main, cp) catch 0,
            10 => format10(c.main, cp) catch 0,
            12 => groups(c.main, cp, false) catch 0,
            13 => groups(c.main, cp, true) catch 0,
            else => 0,
        };
    }

    /// 带变体选择符的字形号（格式 14）：null 表示没有专门的映射，用 `glyph(cp)`
    pub fn variant(c: *const Cmap, cp: u21, selector: u21) ?u16 {
        const t = c.variations orelse return null;
        return format14(c, t, cp, selector) catch null;
    }
};

fn format4(t: []const u8, cp: u21) Error!u16 {
    if (cp > 0xFFFF) return 0;
    const c: u16 = @intCast(cp);
    const seg_x2 = try read(u16, t, 6);
    const seg_count = seg_x2 / 2;
    const ends = 14;
    const starts = ends + seg_x2 + 2;
    const deltas = starts + seg_x2;
    const ranges = deltas + seg_x2;
    // 二分查第一个 endCode >= c 的段
    var lo: usize = 0;
    var hi: usize = seg_count;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (try read(u16, t, ends + mid * 2) < c) lo = mid + 1 else hi = mid;
    }
    if (lo == seg_count) return 0;
    const start = try read(u16, t, starts + lo * 2);
    if (c < start) return 0;
    const delta = try read(u16, t, deltas + lo * 2);
    const range_offset = try read(u16, t, ranges + lo * 2);
    if (range_offset == 0) return c +% delta;
    // idRangeOffset 是从它自己所在位置算起的字节偏移
    const at = ranges + lo * 2 + range_offset + (@as(usize, c) - start) * 2;
    const g = try read(u16, t, at);
    return if (g == 0) 0 else g +% delta;
}

/// 格式 0：单字节编码，256 个字形号
fn format0(t: []const u8, cp: u21) Error!u16 {
    if (cp > 0xFF) return 0;
    return (try sfnt.slice(t, 6 + @as(usize, cp), 1))[0];
}

/// 格式 6：一段连续码点的字形号数组
fn format6(t: []const u8, cp: u21) Error!u16 {
    const first = try read(u16, t, 6);
    const count = try read(u16, t, 8);
    if (cp < first or cp - first >= count) return 0;
    return read(u16, t, 10 + (@as(usize, cp) - first) * 2);
}

/// 格式 10：同格式 6，码点是 32 位
fn format10(t: []const u8, cp: u21) Error!u16 {
    const first = try read(u32, t, 12);
    const count = try read(u32, t, 16);
    if (cp < first or cp - first >= count) return 0;
    return read(u16, t, 20 + (@as(usize, cp) - first) * 2);
}

/// 格式 12（区间内字形号递增）和 13（区间内是同一个字形，如兜底字体）
fn groups(t: []const u8, cp: u21, constant: bool) Error!u16 {
    const n = try read(u32, t, 12);
    var lo: usize = 0;
    var hi: usize = n;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const g = 16 + mid * 12;
        const start = try read(u32, t, g);
        const end = try read(u32, t, g + 4);
        if (cp < start) hi = mid else if (cp > end) lo = mid + 1 else {
            const base = try read(u32, t, g + 8);
            return @truncate(if (constant) base else base + (cp - start));
        }
    }
    return 0;
}

fn read24(t: []const u8, offset: usize) Error!u32 {
    const b = try sfnt.slice(t, offset, 3);
    return (@as(u32, b[0]) << 16) | (@as(u32, b[1]) << 8) | b[2];
}

fn format14(c: *const Cmap, t: []const u8, cp: u21, selector: u21) Error!?u16 {
    const n = try read(u32, t, 6);
    for (0..n) |i| {
        const rec = 10 + i * 11;
        if (try read24(t, rec) != selector) continue;
        const default_off = try read(u32, t, rec + 3);
        const non_default_off = try read(u32, t, rec + 7);
        if (non_default_off != 0) {
            const m = try read(u32, t, non_default_off);
            for (0..m) |k| {
                const e = non_default_off + 4 + k * 5;
                if (try read24(t, e) == cp) return try read(u16, t, e + 3);
            }
        }
        if (default_off != 0) {
            // 默认映射的区间：用普通 cmap 的结果
            const m = try read(u32, t, default_off);
            for (0..m) |k| {
                const e = default_off + 4 + k * 4;
                const start = try read24(t, e);
                const extra = (try sfnt.slice(t, e + 3, 1))[0];
                if (cp >= start and cp <= start + extra) return c.glyph(cp);
            }
        }
        return null;
    }
    return null;
}

test "cmap：拉丁、汉字、表情（补充平面）、没有的字给 0" {
    const t = std.testing;
    const segoe = try sfnt.loadSystemFontForTest("segoeui.ttf");
    defer t.allocator.free(segoe);
    const f = try sfnt.Font.init(segoe, 0);
    const c = try Cmap.init(&f);
    const a = c.glyph('A');
    try t.expect(a != 0);
    try t.expect(c.glyph('B') != a);
    try t.expectEqual(0, c.glyph(0x4E2D)); // Segoe UI 没有汉字

    const yahei = try sfnt.loadSystemFontForTest("msyh.ttc");
    defer t.allocator.free(yahei);
    const yf = try sfnt.Font.init(yahei, 0);
    const yc = try Cmap.init(&yf);
    try t.expect(yc.glyph(0x4E2D) != 0); // 中
    try t.expect(yc.glyph(0x6587) != 0); // 文

    const emoji = try sfnt.loadSystemFontForTest("seguiemj.ttf");
    defer t.allocator.free(emoji);
    const ef = try sfnt.Font.init(emoji, 0);
    const ec = try Cmap.init(&ef);
    try t.expectEqual(12, ec.format);
    try t.expect(ec.glyph(0x1F600) != 0); // 😀 在补充平面，要格式 12
}
