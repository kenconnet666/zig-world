//! 折线和面积的路径命令（直线、单调平滑、阶梯），输出内核声明式路径（`ui.Shape`）的命令。对照 vue-tsx-pro charts/shape.ts：
//! 平滑曲线同 d3-shape 的 curveMonotoneX（Steffen 单调三次插值，不会越过数据点）。
//!
//!   var cmds: std.ArrayList(ui.PathCmd) = .empty;
//!   try curve.line(a, &cmds, &.{ .{ 0, 10 }, .{ 40, 30 }, .{ 80, 20 } }, .monotone, false);
//!   try curve.area(a, &cmds, top, bottom, .linear);   // 上沿从左到右、下沿从右到左，闭合
const std = @import("std");
const ui = @import("ui");

pub const Curve = enum {
    /// 折线：相邻的点直线相连
    linear,
    /// 平滑曲线：不会越过数据点（单调插值）
    monotone,
    /// 阶梯：值保持到下一个点才跳变
    step,
};

/// 图表里的点（逻辑像素）；就是 core.math 的 Vec2
pub const Point = @import("core").math.Vec2;
const Cmds = std.ArrayList(ui.PathCmd);

/// 一串点连成的路径追加到 out；接着画（cont）时开头是 line 不是 move（面积的下沿）。少于三个点时平滑曲线退化成直线
pub fn line(a: std.mem.Allocator, out: *Cmds, points: []const Point, c: Curve, cont: bool) !void {
    if (points.len == 0) return;
    try out.append(a, if (cont) .{ .line = points[0] } else .{ .move = points[0] });
    if (c == .monotone and points.len > 2) return monotone(a, out, points);
    var previous = points[0];
    for (points[1..]) |p| {
        // 阶梯：横着走到下一个点的横坐标，再竖着跳到它的值
        if (c == .step) try out.append(a, .{ .line = .{ p[0], previous[1] } });
        try out.append(a, .{ .line = p });
        previous = p;
    }
}

/// 面积：上沿 top 从左到右，下沿 bottom（和 top 一一对应）从右到左，同一种曲线，闭合
pub fn area(a: std.mem.Allocator, out: *Cmds, top: []const Point, bottom: []const Point, c: Curve) !void {
    if (top.len == 0) return;
    try line(a, out, top, c, false);
    // 倒着画：阶梯的下沿要先竖后横才和上沿的拐角对齐，把每一步的值挪到前一个点、按直线画
    var back: std.ArrayList(Point) = .empty;
    var i = bottom.len;
    while (i > 0) {
        i -= 1;
        try back.append(a, bottom[i]);
        if (c == .step and i > 0) try back.append(a, .{ bottom[i][0], bottom[i - 1][1] });
    }
    try line(a, out, back.items, if (c == .step) .linear else c, true);
    try out.append(a, .close);
}

/// 圆（数据点、十字线上的圆点）：四段三次贝塞尔，作为一条闭合的子路径追加
pub fn circle(a: std.mem.Allocator, out: *Cmds, c: Point, r: f32) !void {
    const k = r * 0.5522847;
    try out.appendSlice(a, &.{
        .{ .move = .{ c[0] + r, c[1] } },
        .{ .cubic = .{ .{ c[0] + r, c[1] + k }, .{ c[0] + k, c[1] + r }, .{ c[0], c[1] + r } } },
        .{ .cubic = .{ .{ c[0] - k, c[1] + r }, .{ c[0] - r, c[1] + k }, .{ c[0] - r, c[1] } } },
        .{ .cubic = .{ .{ c[0] - r, c[1] - k }, .{ c[0] - k, c[1] - r }, .{ c[0], c[1] - r } } },
        .{ .cubic = .{ .{ c[0] + k, c[1] - r }, .{ c[0] + r, c[1] - k }, .{ c[0] + r, c[1] } } },
        .close,
    });
}

/// 单调三次插值：各点的切线，再按 Hermite 写成三次贝塞尔（开头的 move / line 已经写了）
fn monotone(a: std.mem.Allocator, out: *Cmds, p: []const Point) !void {
    const n = p.len;
    const t = try a.alloc(f32, n);
    for (t, 0..) |*s, i| s.* = if (i > 0 and i < n - 1) interiorSlope(p[i - 1], p[i], p[i + 1]) else 0;
    t[0] = endSlope(p[0], p[1], t[1]);
    t[n - 1] = endSlope(p[n - 2], p[n - 1], t[n - 2]);
    for (1..n) |i| {
        const dx = (p[i][0] - p[i - 1][0]) / 3;
        try out.append(a, .{ .cubic = .{ .{ p[i - 1][0] + dx, p[i - 1][1] + dx * t[i - 1] }, .{ p[i][0] - dx, p[i][1] - dx * t[i] }, p[i] } });
    }
}

fn sign(v: f32) f32 {
    return if (v < 0) -1 else 1;
}

/// 中间一点的切线斜率：两侧的斜率异号时为 0（极值点不越过），否则取不超过两侧的调和值（同 d3 的 slope3）
fn interiorSlope(a: Point, b: Point, c: Point) f32 {
    const h0 = b[0] - a[0];
    const h1 = c[0] - b[0];
    if (h0 == 0 or h1 == 0 or h0 + h1 == 0) return 0;
    const s0 = (b[1] - a[1]) / h0;
    const s1 = (c[1] - b[1]) / h1;
    const p = (s0 * h1 + s1 * h0) / (h0 + h1);
    return (sign(s0) + sign(s1)) * @min(@abs(s0), @abs(s1), 0.5 * @abs(p));
}

/// 端点的切线斜率：由相邻一段的斜率和相邻点的切线推出（同 d3 的 slope2）
fn endSlope(a: Point, b: Point, tangent: f32) f32 {
    const h = b[0] - a[0];
    return if (h != 0) (3 * (b[1] - a[1]) / h - tangent) / 2 else tangent;
}

test "曲线：直线逐点连；阶梯先横后竖；平滑曲线在极值点切线水平、不越过数据；面积闭合、阶梯下沿和上沿拐角对齐" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pts = [_]Point{ .{ 0, 10 }, .{ 40, 30 }, .{ 80, 20 } };
    var cmds: Cmds = .empty;
    try line(a, &cmds, &pts, .linear, false);
    try std.testing.expectEqual(@as(usize, 3), cmds.items.len);
    cmds.clearRetainingCapacity();
    try line(a, &cmds, &pts, .step, false);
    try std.testing.expectEqual(@as(usize, 5), cmds.items.len);
    try std.testing.expectEqual(Point{ 40, 10 }, cmds.items[1].line);
    cmds.clearRetainingCapacity();
    try line(a, &cmds, &pts, .monotone, false);
    // (40, 30) 是极值：两侧的控制点和它同高
    try std.testing.expectEqual(@as(f32, 30), cmds.items[1].cubic[1][1]);
    try std.testing.expectEqual(@as(f32, 30), cmds.items[2].cubic[0][1]);
    // 第一段的控制点不超过两端的值
    try std.testing.expect(cmds.items[1].cubic[0][1] >= 10 and cmds.items[1].cubic[0][1] <= 30);
    cmds.clearRetainingCapacity();
    const bottom = [_]Point{ .{ 0, 50 }, .{ 40, 50 }, .{ 80, 50 } };
    try area(a, &cmds, &pts, &bottom, .step);
    try std.testing.expectEqual(ui.PathCmd.close, cmds.items[cmds.items.len - 1]);
    // 上沿 5 条 + 下沿：右端 (80,50)、拐角 (80,50)、(40,50)、拐角 (40,50)、(0,50) + 闭合
    try std.testing.expectEqual(@as(usize, 5 + 5 + 1), cmds.items.len);
    try std.testing.expectEqual(Point{ 80, 50 }, cmds.items[5].line);
}
