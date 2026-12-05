//! 平衡：质心、ZMP（零力矩点）和支撑多边形——步行机器人「会不会摔」的判据（Vukobratović）。
//! ZMP 是地面上重力和惯性力（含转动的 Ḣ = Iα + ω×Iω）合力矩水平分量为 0 的点：
//!   x = [Σ m (z̈+g) x - Σ m ẍ (z - z0) - Σ Ḣ_y] / Σ m (z̈+g)，y = [Σ m (z̈+g) y - Σ m ÿ (z - z0) + Σ Ḣ_x] / Σ m (z̈+g)
//! （重力沿 -z、地面 z = z0）。ZMP 在支撑多边形（着地点的凸包）里面就不会绕边翻倒；离边的距离是稳定裕度（外面是负的）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const pose = @import("pose.zig");
const system = @import("system.zig");
const inverse = @import("inverse.zig");
const Vec3 = pose.Vec3;

pub const Point = [2]f64;

/// 质心（世界系）
pub fn centerOfMass(bodies: []const system.Body) Vec3 {
    var sum: Vec3 = .{ 0, 0, 0 };
    var m: f64 = 0;
    for (bodies) |b| {
        sum += b.p * pose.splat(b.mass);
        m += b.mass;
    }
    return if (m > 0) sum / pose.splat(m) else sum;
}

/// ZMP（地面 z = ground 上）；竖直方向的合力不向上（在自由落体、被往上拉）时没有
pub fn zmp(bodies: []const system.Body, accel: []const inverse.Accel, gravity: Vec3, ground: f64) ?Point {
    const g = -gravity[2];
    var den: f64 = 0;
    var nx: f64 = 0;
    var ny: f64 = 0;
    for (bodies, accel) |b, acc| {
        const fz = b.mass * (acc.lin[2] + g);
        const h = b.p[2] - ground;
        const iw = pose.worldInertia(b.q, b.inertia);
        const hd = pose.mat3Mul(iw, acc.ang) + pose.cross(b.w, pose.mat3Mul(iw, b.w));
        den += fz;
        nx += fz * b.p[0] - b.mass * acc.lin[0] * h - hd[1];
        ny += fz * b.p[1] - b.mass * acc.lin[1] * h + hd[0];
    }
    if (!(den > 1e-9)) return null;
    return .{ nx / den, ny / den };
}

fn cross2(o: Point, a: Point, b: Point) f64 {
    return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
}

/// 凸包（Andrew 单调链，逆时针，去掉共线的点）；结果写进 out（长度 ≥ pts.len + 1），返回用了几个
pub fn convexHull(pts: []Point, out: []Point) []Point {
    if (pts.len < 3) {
        @memcpy(out[0..pts.len], pts);
        return out[0..pts.len];
    }
    std.mem.sort(Point, pts, {}, struct {
        fn less(_: void, a: Point, b: Point) bool {
            return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
        }
    }.less);
    var k: usize = 0;
    for (pts) |p| {
        while (k >= 2 and cross2(out[k - 2], out[k - 1], p) <= 1e-12) k -= 1;
        out[k] = p;
        k += 1;
    }
    const lower = k + 1;
    var i = pts.len - 1;
    while (i > 0) {
        i -= 1;
        const p = pts[i];
        while (k >= lower and cross2(out[k - 2], out[k - 1], p) <= 1e-12) k -= 1;
        out[k] = p;
        k += 1;
    }
    return out[0 .. k - 1];
}

fn segmentDistance(p: Point, a: Point, b: Point) f64 {
    const ab: Point = .{ b[0] - a[0], b[1] - a[1] };
    const ap: Point = .{ p[0] - a[0], p[1] - a[1] };
    const l2 = ab[0] * ab[0] + ab[1] * ab[1];
    const t = if (l2 > 0) std.math.clamp((ap[0] * ab[0] + ap[1] * ab[1]) / l2, 0, 1) else 0;
    const dx = ap[0] - t * ab[0];
    const dy = ap[1] - t * ab[1];
    return @sqrt(dx * dx + dy * dy);
}

/// 点到凸多边形（逆时针）边界的带符号距离：里面为正、外面为负；退化成线段 / 点时总是 ≤ 0
pub fn margin(p: Point, hull: []const Point) f64 {
    if (hull.len == 0) return -std.math.inf(f64);
    if (hull.len == 1) return -segmentDistance(p, hull[0], hull[0]);
    var d = std.math.inf(f64);
    var inside = hull.len >= 3;
    for (hull, 0..) |a, i| {
        const b = hull[(i + 1) % hull.len];
        d = @min(d, segmentDistance(p, a, b));
        if (cross2(a, b, p) < 0) inside = false;
    }
    return if (inside) d else -d;
}

const testing = std.testing;

test "平衡：静止时 ZMP = 质心的投影；水平加速时 ZMP 往后移 a h / g；凸包和裕度" {
    var bodies = [_]system.Body{
        .{ .mass = 2, .p = .{ 0.1, 0, 1 } },
        .{ .mass = 2, .p = .{ -0.1, 0.2, 1 } },
    };
    const still = [_]inverse.Accel{ .{ .lin = .{ 0, 0, 0 }, .ang = .{ 0, 0, 0 } }, .{ .lin = .{ 0, 0, 0 }, .ang = .{ 0, 0, 0 } } };
    const z0 = zmp(&bodies, &still, .{ 0, 0, -9.81 }, 0).?;
    const c = centerOfMass(&bodies);
    try testing.expectApproxEqAbs(c[0], z0[0], 1e-12);
    try testing.expectApproxEqAbs(c[1], z0[1], 1e-12);
    // 整体以 a 向 +x 加速：ZMP 在质心后面 a h / g（倒立摆）
    const a = 2.0;
    const fwd = [_]inverse.Accel{ .{ .lin = .{ a, 0, 0 }, .ang = .{ 0, 0, 0 } }, .{ .lin = .{ a, 0, 0 }, .ang = .{ 0, 0, 0 } } };
    const z1 = zmp(&bodies, &fwd, .{ 0, 0, -9.81 }, 0).?;
    try testing.expectApproxEqAbs(c[0] - a * 1.0 / 9.81, z1[0], 1e-12);
    // 方形脚（多一个中间的点、一个重复的点）：凸包 4 个角；中心的裕度 = 半边长，外面是负的
    var pts = [_]Point{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 }, .{ 0.5, 0.5 }, .{ 1, 0 } };
    var buf: [7]Point = undefined;
    const hull = convexHull(&pts, &buf);
    try testing.expectEqual(@as(usize, 4), hull.len);
    try testing.expectApproxEqAbs(@as(f64, 0.5), margin(.{ 0.5, 0.5 }, hull), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0.1), margin(.{ 0.9, 0.5 }, hull), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, -0.5), margin(.{ 1.5, 0.5 }, hull), 1e-12);
}
