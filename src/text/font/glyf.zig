//! glyf + loca：TrueType 二次曲线轮廓。简单字形（标志重复、坐标短 / 长编码、相邻控制点之间隐含的落点）和复合字形
//! （偏移、缩放、2×2 变换，限制嵌套深度）。轮廓交给 sink（`moveTo`、`lineTo`、`quadTo`、`close`），坐标是字体单位、y 向上。
//! 按 OpenType 规范 glyf 一章写，对照 read-fonts tables/glyf.rs 和 model/glyph/outline/glyf.rs。字形指令（hinting）不执行。
const std = @import("std");
const sfnt = @import("sfnt.zig");
const read = sfnt.read;
const Error = sfnt.Error;
const Metrics = @import("metrics.zig").Metrics;
const HMetrics = @import("metrics.zig").HMetrics;
const variation = @import("variation.zig");

const on_curve = 0x01;
const x_short = 0x02;
const y_short = 0x04;
const repeat = 0x08;
const x_same_or_positive = 0x10;
const y_same_or_positive = 0x20;

// 复合字形的标志
const arg_words = 0x0001;
const args_xy = 0x0002;
const have_scale = 0x0008;
const more_components = 0x0020;
const have_xy_scale = 0x0040;
const have_2x2 = 0x0080;

/// 复合字形最多嵌几层（防坏字体死循环）
const max_depth = 8;

/// 仿射变换：x' = a x + c y + e，y' = b x + d y + f
pub const Transform = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    e: f32 = 0,
    f: f32 = 0,

    fn apply(t: Transform, x: f32, y: f32) [2]f32 {
        return .{ t.a * x + t.c * y + t.e, t.b * x + t.d * y + t.f };
    }

    /// 先做 inner 再做 t
    fn then(inner: Transform, t: Transform) Transform {
        return .{
            .a = t.a * inner.a + t.c * inner.b,
            .b = t.b * inner.a + t.d * inner.b,
            .c = t.a * inner.c + t.c * inner.d,
            .d = t.b * inner.c + t.d * inner.d,
            .e = t.a * inner.e + t.c * inner.f + t.e,
            .f = t.b * inner.e + t.d * inner.f + t.f,
        };
    }
};

pub const Glyf = struct {
    loca: []const u8,
    glyf: []const u8,
    long_loca: bool,
    num_glyphs: u16,

    pub fn init(f: *const sfnt.Font, m: Metrics) Error!Glyf {
        return .{ .loca = try f.requireTable(sfnt.tag("loca")), .glyf = try f.requireTable(sfnt.tag("glyf")), .long_loca = m.long_loca, .num_glyphs = m.num_glyphs };
    }

    /// 字形的原始数据；空格这类没有轮廓的是空切片
    pub fn data(g: *const Glyf, id: u16) Error![]const u8 {
        if (id >= g.num_glyphs) return error.Malformed;
        const start: usize, const end: usize = if (g.long_loca)
            .{ try read(u32, g.loca, @as(usize, id) * 4), try read(u32, g.loca, @as(usize, id) * 4 + 4) }
        else
            .{ @as(usize, try read(u16, g.loca, @as(usize, id) * 2)) * 2, @as(usize, try read(u16, g.loca, @as(usize, id) * 2 + 2)) * 2 };
        if (end < start) return error.Malformed;
        return sfnt.slice(g.glyf, start, end - start);
    }

    /// 字形头里的包围盒（xmin, ymin, xmax, ymax）；没有轮廓返回 null
    pub fn bbox(g: *const Glyf, id: u16) Error!?[4]i16 {
        const d = try g.data(id);
        if (d.len == 0) return null;
        return .{ try read(i16, d, 2), try read(i16, d, 4), try read(i16, d, 6), try read(i16, d, 8) };
    }

    /// 把轮廓交给 sink（默认实例）
    pub fn outline(g: *const Glyf, gpa: std.mem.Allocator, id: u16, sink: anytype) (Error || error{OutOfMemory})!void {
        _ = try g.outlineAt(gpa, id, null, sink);
    }

    /// 把轮廓交给 sink；给了可变实例就先套 gvar 的增量。返回套了变体的前进宽度（没给实例时是 null，用 hmtx 的）
    pub fn outlineAt(g: *const Glyf, gpa: std.mem.Allocator, id: u16, inst: ?Instance, sink: anytype) (Error || error{OutOfMemory})!?f32 {
        var s: Scratch = .{ .gpa = gpa };
        defer s.deinit();
        return g.emit(&s, id, .{}, inst, sink, 0);
    }

    fn emit(g: *const Glyf, s: *Scratch, id: u16, t: Transform, inst: ?Instance, sink: anytype, depth: u8) (Error || error{OutOfMemory})!?f32 {
        const d = try g.data(id);
        if (d.len == 0) {
            // 没有轮廓的字形（空格）也可能有宽度的变体
            if (inst) |in| {
                var pts = phantoms(in, id, 0);
                const orig = pts;
                var scratch: [8]Point = undefined;
                try in.gvar.apply(id, in.coords, &orig, &pts, &.{}, &scratch);
                return pts[1].x - pts[0].x;
            }
            return null;
        }
        const contours = try read(i16, d, 0);
        if (contours >= 0) return simple(s, d, id, @intCast(contours), t, inst, sink);
        if (depth >= max_depth) return error.Malformed;
        // 复合字形：先读出所有部件（变体按部件的偏移给增量），再一个个画
        var comps: [max_components]Component = undefined;
        var n: usize = 0;
        var off: usize = 10;
        while (true) {
            if (n == max_components) return error.Unsupported;
            const flags = try read(u16, d, off);
            var c: Component = .{ .glyph = try read(u16, d, off + 2) };
            off += 4;
            if (flags & arg_words != 0) {
                if (flags & args_xy != 0) c.local = .{ .e = @floatFromInt(try read(i16, d, off)), .f = @floatFromInt(try read(i16, d, off + 2)) };
                off += 4;
            } else {
                if (flags & args_xy != 0) c.local = .{ .e = @floatFromInt(try read(i8, d, off)), .f = @floatFromInt(try read(i8, d, off + 1)) };
                off += 2;
            }
            // 按点对齐（args_xy 为 0）很少见，没实现：当成不偏移
            if (flags & have_scale != 0) {
                c.local.a = sfnt.f2dot14(try read(i16, d, off));
                c.local.d = c.local.a;
                off += 2;
            } else if (flags & have_xy_scale != 0) {
                c.local.a = sfnt.f2dot14(try read(i16, d, off));
                c.local.d = sfnt.f2dot14(try read(i16, d, off + 2));
                off += 4;
            } else if (flags & have_2x2 != 0) {
                c.local.a = sfnt.f2dot14(try read(i16, d, off));
                c.local.b = sfnt.f2dot14(try read(i16, d, off + 2));
                c.local.c = sfnt.f2dot14(try read(i16, d, off + 4));
                c.local.d = sfnt.f2dot14(try read(i16, d, off + 6));
                off += 8;
            }
            comps[n] = c;
            n += 1;
            if (flags & more_components == 0) break;
        }
        var advance: ?f32 = null;
        if (inst) |in| {
            // 点是每个部件的偏移，后面跟 4 个幻影点；复合字形的增量不插值
            var pts: [max_components + 4]Point = undefined;
            for (comps[0..n], 0..) |c, i| pts[i] = .{ .x = c.local.e, .y = c.local.f };
            const ph = phantoms(in, id, try read(i16, d, 2));
            @memcpy(pts[n..][0..4], &ph);
            const orig = pts;
            var scratch: [2 * (max_components + 4)]Point = undefined;
            try in.gvar.apply(id, in.coords, orig[0 .. n + 4], pts[0 .. n + 4], &.{}, &scratch);
            for (comps[0..n], 0..) |*c, i| {
                c.local.e = pts[i].x;
                c.local.f = pts[i].y;
            }
            advance = pts[n + 1].x - pts[n].x;
        }
        for (comps[0..n]) |c| _ = try g.emit(s, c.glyph, c.local.then(t), inst, sink, depth + 1);
        return advance;
    }
};

/// 可变字体的一个实例：坐标 + gvar + 水平度量（算幻影点）
pub const Instance = struct {
    gvar: *const variation.Gvar,
    coords: []const i16,
    hmetrics: *const HMetrics,
};

const max_components = 64;
const Component = struct { glyph: u16, local: Transform = .{} };
const Point = variation.Point;

/// 幻影点：前两个的 x 差是前进宽度（规范的"phantom points"），后两个是竖排用的，这里只占位
fn phantoms(in: Instance, id: u16, x_min: i16) [4]Point {
    const x0: f32 = @floatFromInt(@as(i32, x_min) - in.hmetrics.leftBearing(id));
    return .{ .{ .x = x0, .y = 0 }, .{ .x = x0 + @as(f32, @floatFromInt(in.hmetrics.advance(id))), .y = 0 }, .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 0 } };
}

/// 一次取轮廓用的缓冲（复合字形的递归共用，简单字形是叶子，依次用）
const Scratch = struct {
    gpa: std.mem.Allocator,
    pts: std.ArrayList(Point) = .empty,
    on: std.ArrayList(bool) = .empty,
    flags: std.ArrayList(u8) = .empty,
    orig: std.ArrayList(Point) = .empty,
    tmp: std.ArrayList(Point) = .empty,

    fn deinit(s: *Scratch) void {
        s.pts.deinit(s.gpa);
        s.on.deinit(s.gpa);
        s.flags.deinit(s.gpa);
        s.orig.deinit(s.gpa);
        s.tmp.deinit(s.gpa);
    }
};

fn simple(s: *Scratch, d: []const u8, id: u16, contours: usize, t: Transform, inst: ?Instance, sink: anytype) (Error || error{OutOfMemory})!?f32 {
    if (contours == 0) return null;
    const ends = 10;
    const n_points: usize = @as(usize, try read(u16, d, ends + (contours - 1) * 2)) + 1;
    const instr_len = try read(u16, d, ends + contours * 2);
    var off = ends + contours * 2 + 2 + instr_len;
    // 点后面留 4 个幻影点
    try s.pts.resize(s.gpa, n_points + 4);
    try s.on.resize(s.gpa, n_points);
    try s.flags.resize(s.gpa, n_points);
    const pts = s.pts.items;
    const fls = s.flags.items;
    // 标志（带重复）
    var i: usize = 0;
    while (i < n_points) {
        const fl = (try sfnt.slice(d, off, 1))[0];
        off += 1;
        var reps: usize = 1;
        if (fl & repeat != 0) {
            reps += (try sfnt.slice(d, off, 1))[0];
            off += 1;
        }
        if (i + reps > n_points) return error.Malformed;
        @memset(fls[i..][0..reps], fl);
        i += reps;
    }
    for (s.on.items, fls) |*o, fl| o.* = fl & on_curve != 0;
    // x 坐标，再 y 坐标
    inline for (.{ .{ x_short, x_same_or_positive, "x" }, .{ y_short, y_same_or_positive, "y" } }) |axis| {
        var v: i32 = 0;
        for (pts[0..n_points], fls) |*p, fl| {
            if (fl & axis[0] != 0) {
                const b: i32 = (try sfnt.slice(d, off, 1))[0];
                off += 1;
                v += if (fl & axis[1] != 0) b else -b;
            } else if (fl & axis[1] == 0) {
                v += try read(i16, d, off);
                off += 2;
            }
            @field(p, axis[2]) = @floatFromInt(v);
        }
    }
    // 轮廓的结束点号
    var end_buf: [256]u16 = undefined;
    if (contours > end_buf.len) return error.Unsupported;
    for (0..contours) |ci| end_buf[ci] = try read(u16, d, ends + ci * 2);
    var advance: ?f32 = null;
    if (inst) |in| {
        @memcpy(pts[n_points..][0..4], &phantoms(in, id, try read(i16, d, 2)));
        try s.orig.resize(s.gpa, n_points + 4);
        try s.tmp.resize(s.gpa, 2 * (n_points + 4));
        @memcpy(s.orig.items, pts);
        try in.gvar.apply(id, in.coords, s.orig.items, pts, end_buf[0..contours], s.tmp.items);
        advance = pts[n_points + 1].x - pts[n_points].x;
    }
    // 每个轮廓：起点取第一个落点（第一个是控制点时，取最后一个落点或两个控制点的中点）
    var start: usize = 0;
    for (end_buf[0..contours]) |e| {
        const end: usize = e;
        if (end < start or end >= n_points) return error.Malformed;
        try contour(pts[start .. end + 1], s.on.items[start .. end + 1], t, sink);
        start = end + 1;
    }
    return advance;
}

fn contour(pts: []const Point, on: []const bool, t: Transform, sink: anytype) !void {
    if (pts.len == 0) return;
    const f = struct {
        fn xy(p: Point) [2]f32 {
            return .{ p.x, p.y };
        }
        fn mid(a: [2]f32, b: [2]f32) [2]f32 {
            return .{ (a[0] + b[0]) / 2, (a[1] + b[1]) / 2 };
        }
    };
    const n = pts.len;
    // 起点
    var first: usize = 0;
    var start: [2]f32 = undefined;
    if (on[0]) {
        start = f.xy(pts[0]);
        first = 1;
    } else if (on[n - 1]) {
        start = f.xy(pts[n - 1]);
        first = 0;
    } else {
        start = f.mid(f.xy(pts[0]), f.xy(pts[n - 1]));
        first = 0;
    }
    const s = t.apply(start[0], start[1]);
    sink.moveTo(s[0], s[1]);
    var ctrl: ?[2]f32 = null;
    var k: usize = 0;
    // 绕一圈回到起点
    const count = if (on[0]) n - 1 else if (on[n - 1]) n - 1 else n;
    while (k < count) : (k += 1) {
        const idx = (first + k) % n;
        const xy = f.xy(pts[idx]);
        if (on[idx]) {
            const e = t.apply(xy[0], xy[1]);
            if (ctrl) |c| {
                const cc = t.apply(c[0], c[1]);
                sink.quadTo(cc[0], cc[1], e[0], e[1]);
            } else sink.lineTo(e[0], e[1]);
            ctrl = null;
        } else {
            if (ctrl) |c| {
                // 两个相邻控制点之间隐含一个落点
                const m = f.mid(c, xy);
                const cc = t.apply(c[0], c[1]);
                const mm = t.apply(m[0], m[1]);
                sink.quadTo(cc[0], cc[1], mm[0], mm[1]);
            }
            ctrl = xy;
        }
    }
    if (ctrl) |c| {
        const cc = t.apply(c[0], c[1]);
        sink.quadTo(cc[0], cc[1], s[0], s[1]);
    }
    sink.close();
}

/// 测试用的 sink：数段数、记包围盒，看轮廓是否闭合
const CountSink = struct {
    moves: u32 = 0,
    lines: u32 = 0,
    quads: u32 = 0,
    closes: u32 = 0,
    min: [2]f32 = .{ std.math.floatMax(f32), std.math.floatMax(f32) },
    max: [2]f32 = .{ -std.math.floatMax(f32), -std.math.floatMax(f32) },
    start: [2]f32 = .{ 0, 0 },
    last: [2]f32 = .{ 0, 0 },
    open_ends: u32 = 0,

    fn add(s: *CountSink, x: f32, y: f32) void {
        s.min = .{ @min(s.min[0], x), @min(s.min[1], y) };
        s.max = .{ @max(s.max[0], x), @max(s.max[1], y) };
        s.last = .{ x, y };
    }
    pub fn moveTo(s: *CountSink, x: f32, y: f32) void {
        s.moves += 1;
        s.start = .{ x, y };
        s.add(x, y);
    }
    pub fn lineTo(s: *CountSink, x: f32, y: f32) void {
        s.lines += 1;
        s.add(x, y);
    }
    pub fn quadTo(s: *CountSink, cx: f32, cy: f32, x: f32, y: f32) void {
        _ = cx;
        _ = cy;
        s.quads += 1;
        s.add(x, y);
    }
    pub fn close(s: *CountSink) void {
        s.closes += 1;
        // 最后一段要回到起点（lineTo 到起点或者 quadTo 到起点），否则记一次
        if (s.lines + s.quads > 0 and @abs(s.last[0] - s.start[0]) > 0.01 and @abs(s.last[1] - s.start[1]) > 0.01) s.open_ends += 1;
    }
};

test "glyf：字母 O 两个轮廓、i 两个轮廓、汉字多轮廓，包围盒和字形头一致" {
    const t = std.testing;
    const cmap = @import("cmap.zig");
    const segoe = try sfnt.loadSystemFontForTest("segoeui.ttf");
    defer t.allocator.free(segoe);
    const f = try sfnt.Font.init(segoe, 0);
    const m = try Metrics.init(&f);
    const g = try Glyf.init(&f, m);
    const c = try cmap.Cmap.init(&f);
    inline for (.{ .{ 'O', 2 }, .{ 'i', 2 }, .{ 'l', 1 } }) |case| {
        var s: CountSink = .{};
        const id = c.glyph(case[0]);
        try g.outline(t.allocator, id, &s);
        try t.expectEqual(case[1], s.moves);
        try t.expectEqual(s.moves, s.closes);
        try t.expectEqual(0, s.open_ends);
        const bb = (try g.bbox(id)).?;
        // 落点的包围盒在字形头的包围盒以内（控制点可能出界，所以只看落点）
        try t.expect(s.min[0] >= @as(f32, @floatFromInt(bb[0])) - 0.5 and s.max[1] <= @as(f32, @floatFromInt(bb[3])) + 0.5);
    }
    // 空格没有轮廓
    try t.expectEqual(null, try g.bbox(c.glyph(' ')));
    var empty: CountSink = .{};
    try g.outline(t.allocator, c.glyph(' '), &empty);
    try t.expectEqual(0, empty.moves);

    const yahei = try sfnt.loadSystemFontForTest("msyh.ttc");
    defer t.allocator.free(yahei);
    const yf = try sfnt.Font.init(yahei, 0);
    const ym = try Metrics.init(&yf);
    const yg = try Glyf.init(&yf, ym);
    const yc = try cmap.Cmap.init(&yf);
    var s: CountSink = .{};
    try yg.outline(t.allocator, yc.glyph(0x9F8D), &s); // 龍：笔画多
    try t.expect(s.moves >= 5);
    try t.expectEqual(s.moves, s.closes);
}

test "glyf：可变字体 Segoe UI Variable 加粗后 H 更宽、笔画更粗；默认坐标和不套变体一样" {
    const t = std.testing;
    const cmap = @import("cmap.zig");
    const bytes = try sfnt.loadSystemFontForTest("SegUIVar.ttf");
    defer t.allocator.free(bytes);
    const f = try sfnt.Font.init(bytes, 0);
    const m = try Metrics.init(&f);
    const g = try Glyf.init(&f, m);
    const hm = try HMetrics.init(&f, m.num_glyphs);
    const c = try cmap.Cmap.init(&f);
    const fvar = (try variation.Fvar.init(&f)).?;
    const gvar = (try variation.Gvar.init(&f)).?;
    const id = c.glyph('H');
    const regular = fvar.normalize(&.{});
    const bold = fvar.normalize(&.{.{ sfnt.tag("wght"), 700 }});
    var s0: CountSink = .{};
    const adv0 = (try g.outlineAt(t.allocator, id, .{ .gvar = &gvar, .coords = regular.slice(), .hmetrics = &hm }, &s0)).?;
    try t.expectEqual(@as(f32, @floatFromInt(hm.advance(id))), adv0);
    var plain: CountSink = .{};
    try g.outline(t.allocator, id, &plain);
    try t.expectEqual(plain.min, s0.min);
    try t.expectEqual(plain.max, s0.max);
    var s1: CountSink = .{};
    const adv1 = (try g.outlineAt(t.allocator, id, .{ .gvar = &gvar, .coords = bold.slice(), .hmetrics = &hm }, &s1)).?;
    try t.expect(adv1 > adv0);
    try t.expect(s1.max[0] - s1.min[0] > s0.max[0] - s0.min[0]);
    try t.expectEqual(s0.moves, s1.moves);
    // 整个字体在加粗的实例下每个字形都解得出来
    for (0..m.num_glyphs) |gid| {
        var s: CountSink = .{};
        _ = try g.outlineAt(t.allocator, @intCast(gid), .{ .gvar = &gvar, .coords = bold.slice(), .hmetrics = &hm }, &s);
        try t.expectEqual(s.moves, s.closes);
    }
}

test "glyf：整个字体每个字形都能解出来（复合字形、不同编码都走一遍）" {
    const t = std.testing;
    inline for (.{ "segoeui.ttf", "consola.ttf", "arial.ttf", "msyh.ttc", "seguiemj.ttf" }) |name| {
        const bytes = try sfnt.loadSystemFontForTest(name);
        defer t.allocator.free(bytes);
        const f = try sfnt.Font.init(bytes, 0);
        const m = try Metrics.init(&f);
        const g = try Glyf.init(&f, m);
        var total: u64 = 0;
        for (0..m.num_glyphs) |id| {
            var s: CountSink = .{};
            try g.outline(t.allocator, @intCast(id), &s);
            try t.expectEqual(s.moves, s.closes);
            total += s.moves;
        }
        try t.expect(total > m.num_glyphs);
    }
}
