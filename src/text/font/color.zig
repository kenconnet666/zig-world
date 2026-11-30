//! 彩色字形：COLR（分层 / 绘制图）+ CPAL（调色板）。现在做 COLR v0：一个基字形对应若干层，每层是一个普通字形 + 调色板里的颜色
//! （0xFFFF 是"前景色"，跟着文字颜色）。Segoe UI Emoji 同时带 v0 和 v1：v0 是纯色分层（旧系统的退路），v1 有渐变、变换、合成，
//! 等二维画布能画渐变后再做（解析按 skrifa color/ 的绘制接口写）。按 OpenType 规范 COLR / CPAL 一章写。
const std = @import("std");
const sfnt = @import("sfnt.zig");
const read = sfnt.read;
const Error = sfnt.Error;

/// sRGB、非预乘
pub const Rgba = [4]u8;

pub const Cpal = struct {
    t: []const u8,
    entries: u16,
    palettes: u16,
    records: u32,

    pub fn init(f: *const sfnt.Font) Error!?Cpal {
        const t = (try f.table(sfnt.tag("CPAL"))) orelse return null;
        const c: Cpal = .{ .t = t, .entries = try read(u16, t, 2), .palettes = try read(u16, t, 4), .records = try read(u32, t, 8) };
        if (c.palettes == 0) return null;
        return c;
    }

    /// 第 palette 套调色板的第 index 个颜色；越界返回 null
    pub fn color(c: *const Cpal, palette: u16, index: u16) ?Rgba {
        if (palette >= c.palettes or index >= c.entries) return null;
        const first = read(u16, c.t, 12 + @as(usize, palette) * 2) catch return null;
        const b = sfnt.slice(c.t, c.records + (@as(usize, first) + index) * 4, 4) catch return null;
        // 存的是 BGRA
        return .{ b[2], b[1], b[0], b[3] };
    }
};

pub const Layer = struct {
    glyph: u16,
    /// 调色板下标；null 是前景色（用文字颜色画）
    palette_index: ?u16,
};

pub const Colr = struct {
    t: []const u8,
    version: u16,
    base_count: u16,
    base_offset: u32,
    layer_offset: u32,
    layer_count: u16,

    pub fn init(f: *const sfnt.Font) Error!?Colr {
        const t = (try f.table(sfnt.tag("COLR"))) orelse return null;
        return .{
            .t = t,
            .version = try read(u16, t, 0),
            .base_count = try read(u16, t, 2),
            .base_offset = try read(u32, t, 4),
            .layer_offset = try read(u32, t, 8),
            .layer_count = try read(u16, t, 12),
        };
    }

    /// 字形的 v0 分层（从下往上画）；不是彩色字形返回 null
    pub fn layers(c: *const Colr, glyph: u16) ?LayerIter {
        // 基字形记录按字形号升序，二分查
        var lo: usize = 0;
        var hi: usize = c.base_count;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const rec = c.base_offset + mid * 6;
            const g = read(u16, c.t, rec) catch return null;
            if (g == glyph) {
                const first = read(u16, c.t, rec + 2) catch return null;
                const n = read(u16, c.t, rec + 4) catch return null;
                if (@as(usize, first) + n > c.layer_count) return null;
                return .{ .colr = c, .next_index = first, .end = first + n };
            }
            if (g < glyph) lo = mid + 1 else hi = mid;
        }
        return null;
    }
};

pub const LayerIter = struct {
    colr: *const Colr,
    next_index: u32,
    end: u32,

    pub fn next(it: *LayerIter) ?Layer {
        if (it.next_index >= it.end) return null;
        const rec = it.colr.layer_offset + it.next_index * 4;
        it.next_index += 1;
        const g = read(u16, it.colr.t, rec) catch return null;
        const p = read(u16, it.colr.t, rec + 2) catch return null;
        return .{ .glyph = g, .palette_index = if (p == 0xFFFF) null else p };
    }

    pub fn count(it: LayerIter) u32 {
        return it.end - it.next_index;
    }
};

test "彩色字形：😀 有若干层、每层颜色在调色板里；普通字体没有 COLR" {
    const t = std.testing;
    const cmap = @import("cmap.zig");
    const glyf = @import("glyf.zig");
    const metrics = @import("metrics.zig");
    const bytes = try sfnt.loadSystemFontForTest("seguiemj.ttf");
    defer t.allocator.free(bytes);
    const f = try sfnt.Font.init(bytes, 0);
    const colr = (try Colr.init(&f)).?;
    const cpal = (try Cpal.init(&f)).?;
    try t.expect(colr.version >= 1);
    try t.expect(colr.base_count > 1000);
    const c = try cmap.Cmap.init(&f);
    var it = colr.layers(c.glyph(0x1F600)).?;
    try t.expect(it.count() >= 2);
    const m = try metrics.Metrics.init(&f);
    const g = try glyf.Glyf.init(&f, m);
    var colored: usize = 0;
    while (it.next()) |layer| {
        // 每层都是能画的普通字形
        try t.expect(layer.glyph < m.num_glyphs);
        try t.expect((try g.bbox(layer.glyph)) != null);
        if (layer.palette_index) |pi| {
            const col = cpal.color(0, pi).?;
            try t.expect(col[3] > 0);
            colored += 1;
        }
    }
    try t.expect(colored > 0);
    // 字母不是彩色字形
    try t.expectEqual(null, colr.layers(c.glyph('A')));
    try t.expectEqual(null, cpal.color(0, cpal.entries));

    const segoe = try sfnt.loadSystemFontForTest("segoeui.ttf");
    defer t.allocator.free(segoe);
    const sf = try sfnt.Font.init(segoe, 0);
    try t.expectEqual(null, try Colr.init(&sf));
}
