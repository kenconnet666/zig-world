//! 路径：直线、二次和三次贝塞尔曲线组成的闭合轮廓，统一转成二次曲线（Slug 只处理二次曲线）。
//! 移植自 world_engine `crates/canvas/src/path.rs`。`Builder` 本身就是字形轮廓的 sink（`moveTo`、`lineTo`、`quadTo`、`close`），
//! 可以直接交给 `text.Glyf.outline`。
const std = @import("std");
const math = @import("core").math;
const Vec2 = math.Vec2;
const Rect = @import("geometry.zig").Rect;

/// 一条二次曲线的三个控制点；直线存成 `[p0, p1, p1]`（Slug 推荐的写法：重复第二个端点）
pub const Curve = [3]Vec2;

pub const Builder = struct {
    gpa: std.mem.Allocator,
    curves: std.ArrayList(Curve) = .empty,
    start: Vec2 = .{ 0, 0 },
    cur: Vec2 = .{ 0, 0 },
    open: bool = false,
    /// 三次转二次时允许的最大偏差（和坐标同单位）：字体单位（1000 或 2048 每 em）建议 0.5，24 格的图标建议 0.01
    tolerance: f32,
    /// 记下第一个分配错误，finish 时报（sink 的方法不返回错误）
    failed: bool = false,

    pub fn init(gpa: std.mem.Allocator, tolerance: f32) Builder {
        return .{ .gpa = gpa, .tolerance = tolerance };
    }

    pub fn deinit(b: *Builder) void {
        b.curves.deinit(b.gpa);
    }

    fn add(b: *Builder, c: Curve) void {
        b.curves.append(b.gpa, c) catch {
            b.failed = true;
        };
    }

    pub fn moveTo(b: *Builder, x: f32, y: f32) void {
        b.close();
        b.start = .{ x, y };
        b.cur = b.start;
        b.open = true;
    }

    pub fn lineTo(b: *Builder, x: f32, y: f32) void {
        const p: Vec2 = .{ x, y };
        if (@reduce(.Or, p != b.cur)) b.add(.{ b.cur, p, p });
        b.cur = p;
    }

    pub fn quadTo(b: *Builder, cx: f32, cy: f32, x: f32, y: f32) void {
        const p: Vec2 = .{ x, y };
        b.add(.{ b.cur, .{ cx, cy }, p });
        b.cur = p;
    }

    /// 三次曲线：按误差估计切成若干段，每段用一条二次曲线逼近（kurbo 的做法）
    pub fn cubicTo(b: *Builder, c1: Vec2, c2: Vec2, p: Vec2) void {
        const p0 = b.cur;
        const three: Vec2 = @splat(3);
        // 单条二次曲线逼近的误差上界：sqrt(3)/36 * |p3 - 3c2 + 3c1 - p0|
        const err = math.length(p - c2 * three + c1 * three - p0) * (@sqrt(3.0) / 36.0);
        const n: usize = @intFromFloat(std.math.clamp(@ceil(std.math.cbrt(err / @max(b.tolerance, 1e-6))), 1, 64));
        for (0..n) |i| {
            const t0 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            const t1 = @as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(n));
            const q = cubicSegment(p0, c1, c2, p, t0, t1);
            // 两端切线交点附近：(3(c1 + c2) - (p0 + p3)) / 4
            const ctrl = ((q[1] + q[2]) * three - (q[0] + q[3])) * @as(Vec2, @splat(0.25));
            b.add(.{ q[0], ctrl, q[3] });
        }
        b.cur = p;
    }

    /// 闭合当前轮廓（回到起点）
    pub fn close(b: *Builder) void {
        if (b.open and @reduce(.Or, b.cur != b.start)) b.add(.{ b.cur, b.start, b.start });
        b.cur = b.start;
        b.open = false;
    }

    pub fn rect(b: *Builder, r: Rect) void {
        b.moveTo(r.min[0], r.min[1]);
        b.lineTo(r.max[0], r.min[1]);
        b.lineTo(r.max[0], r.max[1]);
        b.lineTo(r.min[0], r.max[1]);
        b.close();
    }

    /// 圆（四段三次曲线）
    pub fn circle(b: *Builder, c: Vec2, r: f32) void {
        const k = r * 0.5522848;
        b.moveTo(c[0] + r, c[1]);
        b.cubicTo(.{ c[0] + r, c[1] + k }, .{ c[0] + k, c[1] + r }, .{ c[0], c[1] + r });
        b.cubicTo(.{ c[0] - k, c[1] + r }, .{ c[0] - r, c[1] + k }, .{ c[0] - r, c[1] });
        b.cubicTo(.{ c[0] - r, c[1] - k }, .{ c[0] - k, c[1] - r }, .{ c[0], c[1] - r });
        b.cubicTo(.{ c[0] + k, c[1] - r }, .{ c[0] + r, c[1] - k }, .{ c[0] + r, c[1] });
        b.close();
    }

    /// 收尾：闭合最后的轮廓，返回曲线（属于 builder，deinit 时释放）
    pub fn finish(b: *Builder) error{OutOfMemory}![]const Curve {
        b.close();
        if (b.failed) return error.OutOfMemory;
        return b.curves.items;
    }

    /// 清空，复用缓冲建下一条路径
    pub fn reset(b: *Builder) void {
        b.curves.clearRetainingCapacity();
        b.open = false;
        b.failed = false;
    }
};

/// 包围盒（按控制点算，比真实曲线略大，够用）
pub fn bounds(curves: []const Curve) Rect {
    if (curves.len == 0) return .{};
    var r: Rect = .{ .min = @splat(std.math.floatMax(f32)), .max = @splat(-std.math.floatMax(f32)) };
    for (curves) |c| for (c) |p| {
        r.min = @min(r.min, p);
        r.max = @max(r.max, p);
    };
    return r;
}

/// 三次曲线在 [t0, t1] 上的那一段（de Casteljau）
fn cubicSegment(p0: Vec2, p1: Vec2, p2: Vec2, p3: Vec2, t0: f32, t1: f32) [4]Vec2 {
    const S = struct {
        fn eval(a: Vec2, b: Vec2, c: Vec2, d: Vec2, t: f32) Vec2 {
            const u = 1 - t;
            return a * @as(Vec2, @splat(u * u * u)) + b * @as(Vec2, @splat(3 * u * u * t)) + c * @as(Vec2, @splat(3 * u * t * t)) + d * @as(Vec2, @splat(t * t * t));
        }
        fn deriv(a: Vec2, b: Vec2, c: Vec2, d: Vec2, t: f32) Vec2 {
            const u = 1 - t;
            return (b - a) * @as(Vec2, @splat(3 * u * u)) + (c - b) * @as(Vec2, @splat(6 * u * t)) + (d - c) * @as(Vec2, @splat(3 * t * t));
        }
    };
    const s: Vec2 = @splat((t1 - t0) / 3);
    const a = S.eval(p0, p1, p2, p3, t0);
    const d = S.eval(p0, p1, p2, p3, t1);
    return .{ a, a + S.deriv(p0, p1, p2, p3, t0) * s, d - S.deriv(p0, p1, p2, p3, t1) * s, d };
}

test "路径：圆转成二次曲线后控制点仍贴着圆；矩形是四条闭合直线" {
    const t = std.testing;
    var b: Builder = .init(t.allocator, 0.001);
    defer b.deinit();
    b.circle(.{ 0, 0 }, 10);
    const curves = try b.finish();
    try t.expect(curves.len >= 8);
    for (curves) |c| {
        try t.expect(@abs(math.length(c[0]) - 10) < 0.005);
        const mid = c[0] * @as(Vec2, @splat(0.25)) + c[1] * @as(Vec2, @splat(0.5)) + c[2] * @as(Vec2, @splat(0.25));
        try t.expect(@abs(math.length(mid) - 10) < 0.01);
    }
    try t.expect(@abs(bounds(curves).width() - 20) < 0.1);
    b.reset();
    b.rect(.{ .min = .{ 0, 0 }, .max = .{ 2, 1 } });
    const r = try b.finish();
    try t.expectEqual(4, r.len);
    try t.expectEqual(Vec2{ 0, 0 }, r[3][2]);
}
