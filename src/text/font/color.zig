//! 彩色字形：COLR（分层 / 绘制图）+ CPAL（调色板）。现在做 COLR v0：一个基字形对应若干层，每层是一个普通字形 + 调色板里的颜色
//! （0xFFFF 是"前景色"，跟着文字颜色）。Segoe UI Emoji 同时带 v0 和 v1：v0 是纯色分层（旧系统的退路），v1 有渐变、变换、合成，
//! 等二维画布能画渐变后再做（解析按 skrifa color/ 的绘制接口写）。按 OpenType 规范 COLR / CPAL 一章写。
//! 位图彩色字形（CBDT / CBLC、苹果的 sbix）现在只给墨水范围（整形用，同 HarfBuzz 的选 strike 规则），还不解码图像。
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

/// 位图字形的墨水范围（像素，y 向上、高是负的）和它所在 strike 的每 em 像素数
pub const BitmapExtents = struct {
    x_bearing: i32,
    y_bearing: i32,
    width: i32,
    height: i32,
    ppem_x: u32,
    ppem_y: u32,
};

fn rd(comptime T: type, d: []const u8, o: usize) T {
    return read(T, d, o) catch 0;
}

/// CBLC + CBDT（谷歌的彩色位图）。按 OpenType 规范 CBDT / CBLC 一章和 HarfBuzz 的 CBDT.hh 写。
pub const Cbdt = struct {
    cblc: []const u8,
    cbdt: []const u8,

    /// strike 太多的字体只看前面这些（同 HarfBuzz，免得每次查询都走一遍）
    const max_strikes = 256;
    const size_table = 48;

    pub fn init(f: *const sfnt.Font) ?Cbdt {
        const cblc = (f.table(sfnt.tag("CBLC")) catch null) orelse return null;
        const cbdt = (f.table(sfnt.tag("CBDT")) catch null) orelse return null;
        const ok = struct {
            fn check(t: []const u8) bool {
                const major = rd(u16, t, 0);
                return t.len >= 4 and (major == 2 or major == 3);
            }
        }.check;
        if (!ok(cblc) or !ok(cbdt)) return null;
        return .{ .cblc = cblc, .cbdt = cbdt };
    }

    /// 要的每 em 像素数以上最小的 strike，没有就取最大的；ppem 0 取最大的
    fn chooseStrike(c: Cbdt, ppem: u32) ?usize {
        const n = @min(rd(u32, c.cblc, 4), max_strikes);
        if (n == 0 or 8 + @as(usize, n) * size_table > c.cblc.len) return null;
        const want: u32 = if (ppem == 0) 1 << 30 else ppem;
        const strikePpem = struct {
            fn f(t: []const u8, i: usize) u32 {
                const at = 8 + i * size_table;
                return @max(t[at + 44], t[at + 45]);
            }
        }.f;
        var best: usize = 0;
        var best_ppem = strikePpem(c.cblc, 0);
        for (1..n) |i| {
            const p = strikePpem(c.cblc, i);
            if ((want <= p and p < best_ppem) or (want > best_ppem and p > best_ppem)) {
                best = i;
                best_ppem = p;
            }
        }
        return 8 + best * size_table;
    }

    /// 小度量（高、宽、左侧距、上侧距）在 d 的 o 处
    fn metrics(d: []const u8, o: usize) [4]i32 {
        const h: i32 = d[o];
        const w: i32 = d[o + 1];
        const bx: i32 = @as(i8, @bitCast(d[o + 2]));
        const by: i32 = @as(i8, @bitCast(d[o + 3]));
        return .{ bx, by, w, -h };
    }

    pub fn extents(c: Cbdt, glyph: u32, ppem: u32) ?BitmapExtents {
        const strike = c.chooseStrike(ppem) orelse return null;
        const t = c.cblc;
        const ppem_x: u32 = t[strike + 44];
        const ppem_y: u32 = t[strike + 45];
        const array_off: usize = rd(u32, t, strike);
        const count = rd(u32, t, strike + 8);
        // 第一个覆盖这个字形的索引子表记录
        var rec: ?usize = null;
        for (0..count) |i| {
            const at = array_off + i * 8;
            if (at + 8 > t.len) return null;
            if (rd(u16, t, at) <= glyph and glyph <= rd(u16, t, at + 2)) {
                rec = at;
                break;
            }
        }
        const r = rec orelse return null;
        if (ppem_x == 0 or ppem_y == 0) return null;
        const first: u32 = rd(u16, t, r);
        const last: u32 = rd(u16, t, r + 2);
        const sub_off = rd(u32, t, r + 4);
        if (sub_off == 0) return null;
        const st = array_off + sub_off;
        if (st + 8 > t.len) return null;
        const index_format = rd(u16, t, st);
        const image_format = rd(u16, t, st + 2);
        const data_off: u64 = rd(u32, t, st + 4);
        const glyph_count = last - first + 1;
        var offset: u64 = 0;
        var length: u64 = 0;
        // 格式 2 / 5 的字形大小固定、度量在子表里
        var fixed_metrics: ?[4]i32 = null;
        switch (index_format) {
            1, 3 => {
                const w: usize = if (index_format == 1) 4 else 2;
                if (st + 8 + (glyph_count + 1) * w > t.len) return null;
                const idx = glyph - first;
                const o0: u32 = if (w == 4) rd(u32, t, st + 8 + idx * 4) else rd(u16, t, st + 8 + idx * 2);
                const o1: u32 = if (w == 4) rd(u32, t, st + 8 + (idx + 1) * 4) else rd(u16, t, st + 8 + (idx + 1) * 2);
                if (o1 <= o0) return null;
                offset = data_off + o0;
                length = o1 - o0;
            },
            2, 5 => {
                if (st + 20 > t.len) return null;
                const image_size: u64 = rd(u32, t, st + 8);
                var idx: u64 = glyph - first;
                if (index_format == 5) {
                    // 排好序的字形号数组，二分查
                    const n: usize = rd(u32, t, st + 20);
                    if (st + 24 + n * 2 > t.len) return null;
                    var lo: usize = 0;
                    var hi: usize = n;
                    const found = while (lo < hi) {
                        const mid = (lo + hi) / 2;
                        const g = rd(u16, t, st + 24 + mid * 2);
                        if (g < glyph) lo = mid + 1 else if (g > glyph) hi = mid else break mid;
                    } else null;
                    idx = found orelse return null;
                }
                if (image_size == 0) return null;
                offset = data_off + idx * image_size;
                if (offset > std.math.maxInt(u32)) return null;
                length = image_size;
                fixed_metrics = metrics(t, st + 12);
            },
            else => return null,
        }
        if (offset > c.cbdt.len or c.cbdt.len - offset < length) return null;
        const o: usize = @intCast(offset);
        const m: [4]i32 = switch (image_format) {
            // 小度量 / 大度量 + PNG
            17 => if (length < 9) return null else metrics(c.cbdt, o),
            18 => if (length < 12) return null else metrics(c.cbdt, o),
            // 只有 PNG，度量在索引子表里
            19 => if (length < 4) return null else fixed_metrics orelse return null,
            else => return null,
        };
        return .{ .x_bearing = m[0], .y_bearing = m[1], .width = m[2], .height = m[3], .ppem_x = ppem_x, .ppem_y = ppem_y };
    }
};

/// sbix（苹果的彩色位图）。只认 PNG；‘dupe’ 指向另一个字形的图（最多跟 8 次）。按苹果的 sbix 文档和 HarfBuzz 的 sbix.hh 写。
pub const Sbix = struct {
    t: []const u8,
    num_glyphs: u32,

    pub fn init(f: *const sfnt.Font, num_glyphs: u32) ?Sbix {
        const t = (f.table(sfnt.tag("sbix")) catch null) orelse return null;
        if (rd(u16, t, 0) < 1) return null;
        return .{ .t = t, .num_glyphs = num_glyphs };
    }

    /// 要的每 em 像素数以上最小的 strike，没有就取最大的；同样大小的取靠前的
    fn chooseStrike(s: Sbix, ppem: u32) ?usize {
        const n = rd(u32, s.t, 4);
        const want: u32 = if (ppem == 0) 1 << 30 else ppem;
        var best: ?usize = null;
        var best_ppem: u32 = 0;
        var largest: ?usize = null;
        var largest_ppem: u32 = 0;
        for (0..n) |i| {
            const off: usize = rd(u32, s.t, 8 + i * 4);
            if (off == 0 or off + 4 > s.t.len) continue;
            const p: u32 = rd(u16, s.t, off);
            if (p >= want and (best == null or p < best_ppem)) {
                best = off;
                best_ppem = p;
            }
            if (largest == null or p > largest_ppem) {
                largest = off;
                largest_ppem = p;
            }
        }
        return best orelse largest;
    }

    pub fn extents(s: Sbix, glyph: u32, ppem: u32) ?BitmapExtents {
        const strike = s.chooseStrike(ppem) orelse return null;
        const strike_ppem: u32 = rd(u16, s.t, strike);
        if (strike_ppem == 0) return null;
        const len = s.t.len - strike;
        var g = glyph;
        var retry: u32 = 8;
        while (true) {
            if (g >= s.num_glyphs) return null;
            const o0: usize = rd(u32, s.t, strike + 4 + g * 4);
            const o1: usize = rd(u32, s.t, strike + 4 + (g + 1) * 4);
            if (o1 <= o0 or o1 - o0 <= 8 or o1 > len) return null;
            const at = strike + o0;
            const kind = s.t[at + 4 ..][0..4];
            if (std.mem.eql(u8, kind, "dupe")) {
                if (o1 - o0 - 8 < 2 or retry == 0) return null;
                retry -= 1;
                g = rd(u16, s.t, at + 8);
                continue;
            }
            if (!std.mem.eql(u8, kind, "png ")) return null;
            // PNG 的 IHDR：8 字节签名、块长度和类型后是宽、高
            const png = s.t[at + 8 .. strike + o1];
            const w = rd(u32, png, 16);
            const h = rd(u32, png, 20);
            if (w >= 65536 or h >= 65536) return null;
            const x_off: i32 = rd(i16, s.t, at);
            const y_off: i32 = rd(i16, s.t, at + 2);
            return .{ .x_bearing = x_off, .y_bearing = @as(i32, @intCast(h)) + y_off, .width = @intCast(w), .height = -@as(i32, @intCast(h)), .ppem_x = strike_ppem, .ppem_y = strike_ppem };
        }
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
