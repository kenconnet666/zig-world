//! 度量：head（单位、loca 格式）、hhea + hmtx（每个字形的前进宽度、左侧距）、maxp（字形数）、OS/2（排版行高、x 高、大写高、字重）、
//! post（下划线、是否等宽）。整理成排版直接用的 `Metrics`（字体单位；乘 `size / units_per_em` 得像素）。
const std = @import("std");
const sfnt = @import("sfnt.zig");
const read = sfnt.read;
const tag = sfnt.tag;
const Error = sfnt.Error;

pub const Metrics = struct {
    units_per_em: u16,
    num_glyphs: u16,
    /// 基线以上（正）
    ascent: i16,
    /// 基线以下（负）
    descent: i16,
    line_gap: i16,
    x_height: i16 = 0,
    cap_height: i16 = 0,
    underline_position: i16 = 0,
    underline_thickness: i16 = 0,
    strikeout_position: i16 = 0,
    strikeout_thickness: i16 = 0,
    /// 100～900
    weight: u16 = 400,
    italic: bool = false,
    monospace: bool = false,
    /// loca 表是 32 位偏移（0 是 16 位 × 2）
    long_loca: bool = false,
    /// 所有字形的包围盒
    bbox: [4]i16 = .{ 0, 0, 0, 0 },

    /// 行高（字体单位）：上 + 下 + 行距
    pub fn lineHeight(m: Metrics) i32 {
        return @as(i32, m.ascent) - m.descent + m.line_gap;
    }

    pub fn init(f: *const sfnt.Font) Error!Metrics {
        const head = try f.requireTable(tag("head"));
        const hhea = try f.requireTable(tag("hhea"));
        const maxp = try f.requireTable(tag("maxp"));
        var m: Metrics = .{
            .units_per_em = try read(u16, head, 18),
            .num_glyphs = try read(u16, maxp, 4),
            .ascent = try read(i16, hhea, 4),
            .descent = try read(i16, hhea, 6),
            .line_gap = try read(i16, hhea, 8),
            .long_loca = try read(i16, head, 50) == 1,
            .bbox = .{ try read(i16, head, 36), try read(i16, head, 38), try read(i16, head, 40), try read(i16, head, 42) },
            .italic = (try read(u16, head, 44)) & 2 != 0,
        };
        if (m.units_per_em < 16) return error.Malformed;
        if (try f.table(tag("OS/2"))) |os2| {
            m.weight = try read(u16, os2, 4);
            m.strikeout_thickness = try read(i16, os2, 26);
            m.strikeout_position = try read(i16, os2, 28);
            const fs_selection = try read(u16, os2, 62);
            // USE_TYPO_METRICS（位 7）：规范要求这时用 typo 的三个值排版
            if (fs_selection & 0x80 != 0) {
                m.ascent = try read(i16, os2, 68);
                m.descent = try read(i16, os2, 70);
                m.line_gap = try read(i16, os2, 72);
            }
            // 版本 2 起有 x 高、大写高
            if (try read(u16, os2, 0) >= 2 and os2.len >= 90) {
                m.x_height = try read(i16, os2, 86);
                m.cap_height = try read(i16, os2, 88);
            }
        }
        if (try f.table(tag("post"))) |post| {
            m.underline_position = try read(i16, post, 8);
            m.underline_thickness = try read(i16, post, 10);
            m.monospace = try read(u32, post, 12) != 0;
        }
        return m;
    }
};

/// 每个字形的水平度量（hmtx）：前 number_of_h_metrics 个字形各有前进宽度和左侧距，之后的共用最后一个宽度、只存左侧距
pub const HMetrics = struct {
    hmtx: []const u8,
    long_count: u16,
    num_glyphs: u16,

    pub fn init(f: *const sfnt.Font, num_glyphs: u16) Error!HMetrics {
        return initTables(try f.requireTable(tag("hhea")), try f.requireTable(tag("hmtx")), num_glyphs);
    }

    /// 从 hhea + hmtx 或结构相同的 vhea + vmtx 建（竖排时是前进高度和上侧距）
    pub fn initTables(hea: []const u8, mtx: []const u8, num_glyphs: u16) Error!HMetrics {
        const long_count = try read(u16, hea, 34);
        if (long_count == 0) return error.Malformed;
        if (mtx.len < @as(usize, long_count) * 4) return error.Malformed;
        return .{ .hmtx = mtx, .long_count = long_count, .num_glyphs = num_glyphs };
    }

    /// 前进宽度（字体单位）
    pub fn advance(h: HMetrics, glyph: u16) u16 {
        const i: usize = @min(glyph, h.long_count - 1);
        return std.mem.readInt(u16, h.hmtx[i * 4 ..][0..2], .big);
    }

    /// 左侧距（字体单位）；越界的字形给 0
    pub fn leftBearing(h: HMetrics, glyph: u16) i16 {
        if (glyph < h.long_count) return std.mem.readInt(i16, h.hmtx[@as(usize, glyph) * 4 + 2 ..][0..2], .big);
        const off = @as(usize, h.long_count) * 4 + (@as(usize, glyph) - h.long_count) * 2;
        return read(i16, h.hmtx, off) catch 0;
    }
};

test "度量：Segoe UI、Consolas（等宽）、微软雅黑" {
    const t = std.testing;
    const segoe = try sfnt.loadSystemFontForTest("segoeui.ttf");
    defer t.allocator.free(segoe);
    const f = try sfnt.Font.init(segoe, 0);
    const m = try Metrics.init(&f);
    try t.expectEqual(2048, m.units_per_em);
    try t.expect(m.ascent > 0 and m.descent < 0);
    try t.expect(m.x_height > 0 and m.cap_height > m.x_height);
    try t.expect(!m.monospace);
    try t.expectEqual(400, m.weight);
    const h = try HMetrics.init(&f, m.num_glyphs);
    // 字形 0 是 .notdef，有宽度
    try t.expect(h.advance(0) > 0);

    const consolas = try sfnt.loadSystemFontForTest("consola.ttf");
    defer t.allocator.free(consolas);
    const cf = try sfnt.Font.init(consolas, 0);
    const cm = try Metrics.init(&cf);
    try t.expect(cm.monospace);
    // 等宽字体：所有字形一样宽（取几个看）
    const ch = try HMetrics.init(&cf, cm.num_glyphs);
    try t.expectEqual(ch.advance(10), ch.advance(100));

    const yahei = try sfnt.loadSystemFontForTest("msyh.ttc");
    defer t.allocator.free(yahei);
    const yf = try sfnt.Font.init(yahei, 0);
    const ym = try Metrics.init(&yf);
    try t.expect(ym.num_glyphs > 20000);
    try t.expect(ym.lineHeight() > ym.units_per_em);
}
