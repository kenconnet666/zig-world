//! 解析几何：直线段、单位圆、平面、球、环面。求值、搜参数、细分都是闭式（不走牛顿法）。
//! 位姿由外面的变换装饰器给（truck 的 `Processor`），这里只有标准位置的形状。
//!
//! 移植自 truck 94a2088 truck-geometry/src/specifieds/{line,circle,plane,sphere,torus}.rs（Apache-2.0）。
//! 和 truck 不同（自己定的）：圆弧转 NURBS 按 The NURBS Book A7.1 分成不超过 90° 的段（truck 用一段二次曲线，
//! 大于 180° 时中间权重变负）；二维圆也有周期。抛物线、双曲线等做 STEP 时再加。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const base = @import("base.zig");
const algo = @import("algo.zig");
const knot = @import("knot.zig");
const KnotVec = knot.KnotVec;
const BSplineCurve = @import("bspline_curve.zig").BSplineCurve;
const BSplineSurface = @import("bspline_surface.zig").BSplineSurface;
const NurbsCurve = @import("nurbs.zig").NurbsCurve;
const mulS = base.mulS;
const divS = base.divS;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const tau: f64 = std.math.tau;
const pi: f64 = std.math.pi;

fn dot(a: anytype, b: @TypeOf(a)) f64 {
    return @reduce(.Add, a * b);
}

/// 直线段 p0 → p1，参数 [0, 1]
pub fn Line(comptime P: type) type {
    return struct {
        const Self = @This();
        pub const Point = P;
        p0: P,
        p1: P,

        pub fn fromOriginDirection(origin: P, direction: P) Self {
            return .{ .p0 = origin, .p1 = origin + direction };
        }

        pub fn subs(l: Self, t: f64) P {
            return l.p0 + mulS(l.p1 - l.p0, t);
        }
        pub fn der(l: Self, _: f64) P {
            return l.p1 - l.p0;
        }
        pub fn der2(_: Self, _: f64) P {
            return base.zero(P);
        }
        pub fn derN(l: Self, n: usize, t: f64) P {
            return switch (n) {
                0 => l.subs(t),
                1 => l.p1 - l.p0,
                else => base.zero(P),
            };
        }
        pub fn range(_: Self) base.Range {
            return .{ 0, 1 };
        }

        /// 点在直线上的投影
        pub fn projection(l: Self, point: P) P {
            const u = point - l.p0;
            const v = l.p1 - l.p0;
            return l.p0 + mulS(v, dot(u, v) / dot(v, v));
        }

        /// 点到直线（无限长）的距离
        pub fn distanceToPoint(l: Self, point: P) f64 {
            const u = point - l.p0;
            const v = l.p1 - l.p0;
            const d = u - mulS(v, dot(u, v) / dot(v, v));
            return @sqrt(dot(d, d));
        }

        /// 点到线段的距离
        pub fn distanceToPointAsSegment(l: Self, point: P) f64 {
            const u = point - l.p0;
            const v = l.p1 - l.p0;
            const t = std.math.clamp(dot(u, v) / dot(v, v), 0, 1);
            const d = u - mulS(v, t);
            return @sqrt(dot(d, d));
        }

        /// 二维两直线的交点：(自己的参数, 对方的参数, 交点)；平行时 null
        pub fn intersection(l: Self, other: Self) ?struct { f64, f64, P } {
            comptime std.debug.assert(P == Vec2);
            const st = base.solveLinear(Vec2, .{ l.p1 - l.p0, other.p0 - other.p1 }, other.p0 - l.p0) orelse return null;
            return .{ st[0], st[1], l.subs(st[0]) };
        }

        /// 在 t 处切开：自己留前一段，返回后一段
        pub fn cut(l: *Self, t: f64) Self {
            const r = l.subs(t);
            const res: Self = .{ .p0 = r, .p1 = l.p1 };
            l.p1 = r;
            return res;
        }

        pub fn invert(l: *Self) void {
            std.mem.swap(P, &l.p0, &l.p1);
        }

        pub fn searchNearestParameter(l: Self, point: P, _: algo.Hint1, _: usize) ?f64 {
            const b = l.p1 - l.p0;
            return dot(point - l.p0, b) / dot(b, b);
        }

        pub fn searchParameter(l: Self, point: P, _: algo.Hint1, _: usize) ?f64 {
            const t = l.searchNearestParameter(point, .none, 0).?;
            return if (base.near(l.subs(t), point)) t else null;
        }

        pub fn transformControlPoints(l: *Self, ctx: anytype) void {
            l.p0 = ctx.map(l.p0);
            l.p1 = ctx.map(l.p1);
        }

        /// 一次 B 样条
        pub fn toBSpline(l: Self, gpa: Allocator) knot.Error!BSplineCurve(P) {
            return BSplineCurve(P).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ l.p0, l.p1 });
        }
    };
}

/// 把圆周角 theta 按提示挪到最合适的周期里（给了参数就取离它最近的，给了范围就尽量落在范围里）
fn roundTheta(theta: f64, hint: algo.Hint1) f64 {
    switch (hint) {
        .none => return theta,
        .parameter => |h| {
            const floor = @floor(h / tau) * tau;
            var best = theta;
            for ([_]f64{ theta + floor - tau, theta + floor, theta + floor + tau }) |t| {
                if (@abs(t - h) < @abs(best - h)) best = t;
            }
            return best;
        },
        .range => |r| {
            const floor = @floor(r[0] / tau) * tau;
            const t = if (theta + floor > r[0]) theta + floor else theta + floor + tau;
            if (t < r[1]) return t;
            const t0 = t - tau;
            return if (r[0] - t0 < t - r[1]) t0 else t;
        },
    }
}

/// 单位圆（xy 平面、圆心在原点、参数是角度）。P 是 Vec2d 或 Vec3d
pub fn UnitCircle(comptime P: type) type {
    const dim = @typeInfo(P).vector.len;
    return struct {
        const Self = @This();
        pub const Point = P;

        fn vec(x: f64, y: f64) P {
            return if (dim == 2) .{ x, y } else .{ x, y, 0 };
        }

        pub fn derN(_: Self, n: usize, t: f64) P {
            const s = @sin(t);
            const c = @cos(t);
            return switch (n % 4) {
                0 => vec(c, s),
                1 => vec(-s, c),
                2 => vec(-c, -s),
                else => vec(s, -c),
            };
        }
        pub fn subs(c: Self, t: f64) P {
            return c.derN(0, t);
        }
        pub fn der(c: Self, t: f64) P {
            return c.derN(1, t);
        }
        pub fn der2(c: Self, t: f64) P {
            return c.derN(2, t);
        }
        pub fn range(_: Self) base.Range {
            return .{ 0, tau };
        }
        pub fn period(_: Self) ?f64 {
            return tau;
        }

        /// 等角细分：弦高不超过 tol（单位半径）
        pub fn parameterDivision(c: Self, gpa: Allocator, r: [2]f64, tol: f64) Allocator.Error!algo.Division(P) {
            std.debug.assert(tol >= base.tolerance);
            const delta = 2 * std.math.acos(1 - @min(tol, 0.8));
            const n: usize = 1 + @as(usize, @intFromFloat((r[1] - r[0]) / delta));
            var d: algo.Division(P) = .{};
            errdefer d.deinit(gpa);
            try d.params.ensureTotalCapacity(gpa, n + 1);
            try d.points.ensureTotalCapacity(gpa, n + 1);
            for (0..n + 1) |i| {
                const p = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
                const t = r[0] * (1 - p) + r[1] * p;
                d.params.appendAssumeCapacity(t);
                d.points.appendAssumeCapacity(c.subs(t));
            }
            return d;
        }

        fn angle(x: f64, y: f64) f64 {
            const len = @sqrt(x * x + y * y);
            const theta = std.math.acos(std.math.clamp(x / len, -1, 1));
            return if (y > 0) theta else tau - theta;
        }

        pub fn searchNearestParameter(_: Self, point: P, hint: algo.Hint1, _: usize) ?f64 {
            if (base.soSmall(@sqrt(point[0] * point[0] + point[1] * point[1]))) return null;
            return roundTheta(angle(point[0], point[1]), if (dim == 2) hint else .none);
        }

        pub fn searchParameter(_: Self, point: P, hint: algo.Hint1, _: usize) ?f64 {
            if (dim == 3 and !base.soSmall(point[2])) return null;
            if (!base.near(@sqrt(point[0] * point[0] + point[1] * point[1]), 1.0)) return null;
            return roundTheta(angle(point[0], point[1]), if (dim == 2) hint else .none);
        }

        /// [t0, t1] 的圆弧精确表示成二次 NURBS（齐次坐标多一维；每段不超过 90°，The NURBS Book A7.1）。
        /// 参数归一到 [0, 1]（和角度不是线性关系）
        pub fn arcToNurbs(gpa: Allocator, t0: f64, t1: f64) knot.Error!NurbsCurve(@Vector(dim + 1, f64)) {
            const H = @Vector(dim + 1, f64);
            const sweep = t1 - t0;
            const segs: usize = @max(1, @as(usize, @intFromFloat(@ceil(@abs(sweep) / (pi / 2) - 1e-9))));
            const d = sweep / @as(f64, @floatFromInt(segs));
            const w = @cos(d / 2);
            var kv: KnotVec = .{};
            errdefer kv.deinit(gpa);
            try kv.knots.appendNTimes(gpa, 0, 3);
            for (1..segs) |i| try kv.knots.appendNTimes(gpa, @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(segs)), 2);
            try kv.knots.appendNTimes(gpa, 1, 3);
            var cp: std.ArrayList(H) = .empty;
            errdefer cp.deinit(gpa);
            const self: Self = .{};
            try cp.append(gpa, base.fromPoint(self.subs(t0), 1));
            for (0..segs) |i| {
                const a = t0 + d * @as(f64, @floatFromInt(i));
                // 中间控制点：两端切线的交点（在角平分线上、距圆心 1 / cos(d/2)），权重 cos(d/2)
                try cp.append(gpa, base.fromPoint(mulS(self.subs(a + d / 2), 1 / w), w));
                try cp.append(gpa, base.fromPoint(self.subs(a + d), 1));
            }
            return .{ .bsp = try BSplineCurve(H).init(kv, cp) };
        }
    };
}

/// 平面：原点 o，u 轴 p - o，v 轴 q - o（不要求正交），参数范围 [0, 1]²
pub const Plane = struct {
    o: Vec3,
    p: Vec3,
    q: Vec3,

    pub const xy: Plane = .{ .o = .{ 0, 0, 0 }, .p = .{ 1, 0, 0 }, .q = .{ 0, 1, 0 } };
    pub const yz: Plane = .{ .o = .{ 0, 0, 0 }, .p = .{ 0, 1, 0 }, .q = .{ 0, 0, 1 } };
    pub const zx: Plane = .{ .o = .{ 0, 0, 0 }, .p = .{ 0, 0, 1 }, .q = .{ 1, 0, 0 } };

    pub fn init(origin: Vec3, one: Vec3, another: Vec3) Plane {
        return .{ .o = origin, .p = one, .q = another };
    }

    pub fn uAxis(s: Plane) Vec3 {
        return s.p - s.o;
    }
    pub fn vAxis(s: Plane) Vec3 {
        return s.q - s.o;
    }
    pub fn normal(s: Plane, _: f64, _: f64) Vec3 {
        return math.normalize(math.cross(s.uAxis(), s.vAxis()));
    }
    pub fn unitNormal(s: Plane) Vec3 {
        return s.normal(0, 0);
    }
    pub fn normalUder(_: Plane, _: f64, _: f64) Vec3 {
        return .{ 0, 0, 0 };
    }
    pub fn normalVder(_: Plane, _: f64, _: f64) Vec3 {
        return .{ 0, 0, 0 };
    }

    /// 点在 (u 轴, v 轴, 法线) 坐标系里的坐标
    pub fn getParameter(s: Plane, pt: Vec3) Vec3 {
        return base.solveLinear(Vec3, .{ s.uAxis(), s.vAxis(), s.unitNormal() }, pt - s.o).?;
    }

    pub fn subs(s: Plane, u: f64, v: f64) Vec3 {
        return s.o + mulS(s.uAxis(), u) + mulS(s.vAxis(), v);
    }
    pub fn uder(s: Plane, _: f64, _: f64) Vec3 {
        return s.uAxis();
    }
    pub fn vder(s: Plane, _: f64, _: f64) Vec3 {
        return s.vAxis();
    }
    pub fn uuder(_: Plane, _: f64, _: f64) Vec3 {
        return .{ 0, 0, 0 };
    }
    pub fn uvder(_: Plane, _: f64, _: f64) Vec3 {
        return .{ 0, 0, 0 };
    }
    pub fn vvder(_: Plane, _: f64, _: f64) Vec3 {
        return .{ 0, 0, 0 };
    }
    pub fn derMn(s: Plane, m: usize, n: usize, u: f64, v: f64) Vec3 {
        if (m == 0 and n == 0) return s.subs(u, v);
        if (m == 1 and n == 0) return s.uAxis();
        if (m == 0 and n == 1) return s.vAxis();
        return .{ 0, 0, 0 };
    }
    pub fn range(_: Plane) [2]base.Range {
        return .{ .{ 0, 1 }, .{ 0, 1 } };
    }

    /// 反向：交换 u v 轴（法线翻过来）
    pub fn invert(s: *Plane) void {
        std.mem.swap(Vec3, &s.p, &s.q);
    }

    pub fn transformControlPoints(s: *Plane, ctx: anytype) void {
        s.o = ctx.map(s.o);
        s.p = ctx.map(s.p);
        s.q = ctx.map(s.q);
    }

    pub fn searchParameter(s: Plane, point: Vec3, _: algo.Hint2, _: usize) ?[2]f64 {
        const v = s.getParameter(point);
        return if (base.soSmall(v[2])) .{ v[0], v[1] } else null;
    }

    pub fn searchNearestParameter(s: Plane, point: Vec3, _: algo.Hint2, _: usize) ?[2]f64 {
        const v = s.getParameter(point);
        return .{ v[0], v[1] };
    }

    /// 点在平面上
    pub fn includesPoint(s: Plane, point: Vec3) bool {
        return base.soSmall(dot(point - s.o, s.unitNormal()));
    }

    /// 曲线（直线段 / B 样条 / 三维 NURBS）整条在平面上：控制点都在平面上（权重为 0 的无穷远点跳过）
    pub fn includes(s: Plane, curve: anytype) bool {
        const C = @TypeOf(curve.*);
        if (@hasField(C, "p0")) return s.includesPoint(curve.p0) and s.includesPoint(curve.p1);
        if (@hasField(C, "bsp")) {
            if (!s.includesPoint(curve.front()) or !s.includesPoint(curve.back())) return false;
            for (curve.points()) |h| {
                if (base.soSmall(base.weight(h))) continue;
                if (!s.includesPoint(base.toPoint(h))) return false;
            }
            return true;
        }
        for (curve.points()) |p| if (!s.includesPoint(p)) return false;
        return true;
    }

    /// 一次 B 样条曲面（参数一致）
    pub fn toBSpline(s: Plane, gpa: Allocator) knot.Error!BSplineSurface(Vec3) {
        return BSplineSurface(Vec3).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ 0, 0, 1, 1 }, &.{ &.{ s.o, s.q }, &.{ s.p, s.p + (s.q - s.o) } });
    }
};

/// 球：u 是极角（从 +z 量，[0, π]），v 是经度（[0, 2π)）
pub const Sphere = struct {
    center: Vec3,
    radius: f64,

    pub fn normal(_: Sphere, u: f64, v: f64) Vec3 {
        return .{ @sin(u) * @cos(v), @sin(u) * @sin(v), @cos(u) };
    }
    pub fn normalUder(_: Sphere, u: f64, v: f64) Vec3 {
        return .{ @cos(u) * @cos(v), @cos(u) * @sin(v), -@sin(u) };
    }
    pub fn normalVder(_: Sphere, u: f64, v: f64) Vec3 {
        return .{ -@sin(u) * @sin(v), @sin(u) * @cos(v), 0 };
    }
    pub fn subs(s: Sphere, u: f64, v: f64) Vec3 {
        return s.center + mulS(s.normal(u, v), s.radius);
    }
    pub fn uder(s: Sphere, u: f64, v: f64) Vec3 {
        return mulS(Vec3{ @cos(u) * @cos(v), @cos(u) * @sin(v), -@sin(u) }, s.radius);
    }
    pub fn vder(s: Sphere, u: f64, v: f64) Vec3 {
        return mulS(Vec3{ -@sin(v), @cos(v), 0 }, s.radius * @sin(u));
    }
    pub fn uuder(s: Sphere, u: f64, v: f64) Vec3 {
        return mulS(s.normal(u, v), -s.radius);
    }
    pub fn uvder(s: Sphere, u: f64, v: f64) Vec3 {
        return mulS(Vec3{ -@sin(v), @cos(v), 0 }, s.radius * @cos(u));
    }
    pub fn vvder(s: Sphere, u: f64, v: f64) Vec3 {
        return mulS(Vec3{ @cos(v), @sin(v), 0 }, -s.radius * @sin(u));
    }
    pub fn derMn(s: Sphere, m: usize, n: usize, u: f64, v: f64) Vec3 {
        const su = @sin(u);
        const cu = @cos(u);
        const sv = @sin(v);
        const cv = @cos(v);
        const center: Vec3 = if (m == 0 and n == 0) s.center else .{ 0, 0, 0 };
        const up: Vec3 = switch (m % 4) {
            0 => .{ su, su, cu },
            1 => .{ cu, cu, -su },
            2 => .{ -su, -su, -cu },
            else => .{ -cu, -cu, su },
        };
        const vz: f64 = if (n == 0) 1 else 0;
        const vp: Vec3 = switch (n % 4) {
            0 => .{ cv, sv, vz },
            1 => .{ -sv, cv, 0 },
            2 => .{ -cv, -sv, 0 },
            else => .{ sv, -cv, 0 },
        };
        return center + mulS(up * vp, s.radius);
    }
    pub fn range(_: Sphere) [2]base.Range {
        return .{ .{ 0, pi }, .{ 0, tau } };
    }
    pub fn vPeriod(_: Sphere) ?f64 {
        return tau;
    }

    pub fn includesPoint(s: Sphere, pt: Vec3) bool {
        return base.near(math.distance(s.center, pt), s.radius);
    }

    /// 按弦高 tol 等角细分（tol 要小于半径）
    pub fn parameterDivision(s: Sphere, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
        std.debug.assert(tol >= base.tolerance and tol < s.radius);
        const delta = 2 * std.math.acos(1 - tol / s.radius);
        return uniformDivision2(gpa, r, .{ delta, delta });
    }

    fn longitude(n: Vec3) f64 {
        const sinu = @sqrt(1 - n[2] * n[2]);
        const cosv = std.math.clamp(n[0] / sinu, -1, 1);
        return if (n[1] > 0) std.math.acos(cosv) else tau - std.math.acos(cosv);
    }

    pub fn searchParameter(s: Sphere, point: Vec3, hint: algo.Hint2, _: usize) ?[2]f64 {
        const r = point - s.center;
        if (!base.near(s.radius * s.radius, dot(r, r))) return null;
        const n = math.normalize(r);
        const u = std.math.acos(std.math.clamp(n[2], -1, 1));
        const v = if (base.soSmall(@sqrt(1 - n[2] * n[2]))) switch (hint) {
            .parameter => |p| p[1],
            else => 0,
        } else longitude(n);
        return .{ u, v };
    }

    pub fn searchNearestParameter(s: Sphere, point: Vec3, _: algo.Hint2, _: usize) ?[2]f64 {
        const n = math.normalize(point - s.center);
        return .{ std.math.acos(std.math.clamp(n[2], -1, 1)), longitude(n) };
    }
};

/// 环面：u 绕 z 轴（大圆），v 绕管子（小圆），都是 [0, 2π)
pub const Torus = struct {
    center: Vec3,
    large_radius: f64,
    small_radius: f64,

    pub fn init(center: Vec3, large_radius: f64, small_radius: f64) Torus {
        std.debug.assert(large_radius > 0 and small_radius > 0);
        return .{ .center = center, .large_radius = large_radius, .small_radius = small_radius };
    }

    pub fn subs(s: Torus, u: f64, v: f64) Vec3 {
        const sx = s.small_radius * @cos(v);
        const lr = s.large_radius + sx;
        return s.center + Vec3{ lr * @cos(u), lr * @sin(u), s.small_radius * @sin(v) };
    }
    pub fn uder(s: Torus, u: f64, v: f64) Vec3 {
        const lr = s.large_radius + s.small_radius * @cos(v);
        return .{ -lr * @sin(u), lr * @cos(u), 0 };
    }
    pub fn vder(s: Torus, u: f64, v: f64) Vec3 {
        const x = -s.small_radius * @sin(v);
        return .{ x * @cos(u), x * @sin(u), s.small_radius * @cos(v) };
    }
    pub fn uuder(s: Torus, u: f64, v: f64) Vec3 {
        const lr = s.large_radius + s.small_radius * @cos(v);
        return .{ -lr * @cos(u), -lr * @sin(u), 0 };
    }
    pub fn uvder(s: Torus, u: f64, v: f64) Vec3 {
        const x = -s.small_radius * @sin(v);
        return .{ -x * @sin(u), x * @cos(u), 0 };
    }
    pub fn vvder(s: Torus, u: f64, v: f64) Vec3 {
        const x = -s.small_radius * @cos(v);
        return .{ x * @cos(u), x * @sin(u), -s.small_radius * @sin(v) };
    }
    pub fn derMn(s: Torus, m: usize, n: usize, u: f64, v: f64) Vec3 {
        const su = @sin(u);
        const cu = @cos(u);
        const sv = @sin(v);
        const cv = @cos(v);
        const center: Vec3 = if (m == 0 and n == 0) s.center else .{ 0, 0, 0 };
        const uz: f64 = if (m == 0) 1 else 0;
        const up: Vec3 = switch (m % 4) {
            0 => .{ cu, su, uz },
            1 => .{ -su, cu, 0 },
            2 => .{ -cu, -su, 0 },
            else => .{ su, -cu, 0 },
        };
        const r0: f64 = if (n == 0) s.large_radius else 0;
        const r1 = s.small_radius;
        const vp: Vec2 = switch (n % 4) {
            0 => .{ r0 + r1 * cv, r1 * sv },
            1 => .{ -r1 * sv, r1 * cv },
            2 => .{ -r1 * cv, -r1 * sv },
            else => .{ r1 * sv, -r1 * cv },
        };
        return center + up * Vec3{ vp[0], vp[0], vp[1] };
    }
    pub fn normal(_: Torus, u: f64, v: f64) Vec3 {
        return .{ @cos(v) * @cos(u), @cos(v) * @sin(u), @sin(v) };
    }
    pub fn normalUder(_: Torus, u: f64, v: f64) Vec3 {
        return .{ -@cos(v) * @sin(u), @cos(v) * @cos(u), 0 };
    }
    pub fn normalVder(_: Torus, u: f64, v: f64) Vec3 {
        return .{ -@sin(v) * @cos(u), -@sin(v) * @sin(u), @cos(v) };
    }
    pub fn range(_: Torus) [2]base.Range {
        return .{ .{ 0, tau }, .{ 0, tau } };
    }
    pub fn uPeriod(_: Torus) ?f64 {
        return tau;
    }
    pub fn vPeriod(_: Torus) ?f64 {
        return tau;
    }

    fn angle(x: f64, y: f64) f64 {
        const len = @sqrt(x * x + y * y);
        const t = std.math.acos(std.math.clamp(x / len, -1, 1));
        return if (y < 0) tau - t else t;
    }

    pub fn searchParameter(s: Torus, point: Vec3, _: algo.Hint2, _: usize) ?[2]f64 {
        const r = point - s.center;
        const v0 = std.math.asin(std.math.clamp(r[2] / s.small_radius, -1, 1));
        const inner = r[0] * r[0] + r[1] * r[1] < s.large_radius * s.large_radius;
        const v = if (inner) pi - v0 else if (v0 < 0) tau + v0 else v0;
        const u = angle(r[0], r[1]);
        return if (base.near(s.subs(u, v), point)) .{ u, v } else null;
    }

    pub fn searchNearestParameter(s: Torus, point: Vec3, _: algo.Hint2, _: usize) ?[2]f64 {
        const r = point - s.center;
        const rxy = Vec2{ r[0], r[1] };
        if (base.soSmall(rxy)) return null;
        const n = divS(rxy, @sqrt(dot(rxy, rxy)));
        const large = Vec3{ s.large_radius * n[0], s.large_radius * n[1], 0 };
        const diff = r - large;
        if (base.soSmall(diff)) return null;
        const small = math.normalize(diff);
        const u = angle(n[0], n[1]);
        const v0 = std.math.asin(std.math.clamp(small[2], -1, 1));
        const v = if (dot(small, large) < 0) pi - v0 else if (v0 < 0) tau + v0 else v0;
        return .{ u, v };
    }

    /// 大圆、小圆各自按弦高等角细分
    pub fn parameterDivision(s: Torus, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
        const du = 2 * std.math.acos(1 - @min(tol / (s.small_radius + s.large_radius), 0.8));
        const dv = 2 * std.math.acos(1 - @min(tol / s.small_radius, 0.8));
        return uniformDivision2(gpa, r, .{ du, dv });
    }
};

/// 两个方向各按步长不超过 delta 等分
fn uniformDivision2(gpa: Allocator, r: [2][2]f64, delta: [2]f64) Allocator.Error!algo.Division2 {
    var d: algo.Division2 = .{};
    errdefer d.deinit(gpa);
    for ([2]*std.ArrayList(f64){ &d.u, &d.v }, r, delta) |list, rr, dl| {
        const n: usize = 1 + @as(usize, @intFromFloat(@floor((rr[1] - rr[0]) / dl)));
        try list.ensureTotalCapacity(gpa, n + 1);
        for (0..n + 1) |i| list.appendAssumeCapacity(rr[0] + (rr[1] - rr[0]) * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n)));
    }
    return d;
}

// ─── 测试 ───

const testing = std.testing;

test "解析几何：直线段（投影、距离、交点、切分、反向、搜参数）" {
    const L = Line(Vec2);
    try testing.expect(base.near((L{ .p0 = .{ 0, 0 }, .p1 = .{ 1, 1 } }).subs(0.5), Vec2{ 0.5, 0.5 }));
    try testing.expect(base.near((L{ .p0 = .{ 0, 0 }, .p1 = .{ 1, 2 } }).projection(.{ 0, 1 }), Vec2{ 0.4, 0.8 }));
    const l = L{ .p0 = .{ 0, 0 }, .p1 = .{ 3, 4 } };
    try testing.expect(base.near(l.distanceToPoint(.{ 3, 0 }), 2.4));
    try testing.expect(base.near(l.distanceToPoint(.{ 0, -4 }), 2.4));
    try testing.expect(base.near(l.distanceToPointAsSegment(.{ 3, 0 }), 2.4));
    try testing.expect(base.near(l.distanceToPointAsSegment(.{ 0, -4 }), 4.0));

    const a = L{ .p0 = .{ 0, 0 }, .p1 = .{ 9, 3 } };
    const b = L{ .p0 = .{ 0, 6 }, .p1 = .{ 9, 0 } };
    const x = a.intersection(b).?;
    try testing.expect(base.near(a.subs(x[0]), Vec2{ 6, 2 }));
    try testing.expect(base.near(b.subs(x[1]), Vec2{ 6, 2 }));
    try testing.expect(base.near(x[2], Vec2{ 6, 2 }));
    try testing.expectEqual(null, a.intersection(.{ .p0 = .{ -1, 0 }, .p1 = .{ 8, 3 } }));

    const line = L{ .p0 = .{ 1, 0 }, .p1 = .{ 0, 1 } };
    try testing.expect(base.near(line.subs(0.4), Vec2{ 0.6, 0.4 }));
    var inv = line;
    inv.invert();
    try testing.expectEqual(line.p0, inv.p1);
    var l0 = line;
    const l1 = l0.cut(0.4);
    try testing.expectEqual(line.p0, l0.p0);
    try testing.expect(base.near(l0.p1, line.subs(0.4)));
    try testing.expectEqual(l0.p1, l1.p0);
    try testing.expectEqual(line.p1, l1.p1);
    try testing.expect(base.near(line.searchNearestParameter(.{ 1, 1 }, .none, 0).?, 0.5));
    try testing.expectEqual(null, line.searchParameter(.{ 1, 1 }, .none, 0));
}

test "解析几何：单位圆的搜参数（按提示挪周期）、细分、圆弧转 NURBS" {
    const gpa = testing.allocator;
    const c: UnitCircle(Vec2) = .{};
    const p = c.subs(1.0);
    try testing.expect(base.near(c.searchParameter(p, .none, 0).?, 1.0));
    try testing.expect(base.near(c.searchParameter(p, .{ .parameter = 7.0 }, 0).?, 1.0 + tau));
    try testing.expect(base.near(c.searchNearestParameter(mulS(p, 3), .{ .range = .{ -6, -4 } }, 0).?, 1.0 - tau));
    try testing.expectEqual(null, c.searchParameter(mulS(p, 2), .none, 0));

    var d = try c.parameterDivision(gpa, .{ 0, tau }, 0.01);
    defer d.deinit(gpa);
    for (d.params.items[0 .. d.params.items.len - 1], d.params.items[1..]) |t0, t1| {
        try testing.expect(1 - @cos((t1 - t0) / 2) <= 0.01 + 1e-12);
    }

    for ([_][2]f64{ .{ 0, 1 }, .{ 0.3, 2.9 }, .{ -1, 4 }, .{ 0, tau } }) |r| {
        var arc = try UnitCircle(Vec3).arcToNurbs(gpa, r[0], r[1]);
        defer arc.deinit(gpa);
        try testing.expect(base.near(arc.front(), (UnitCircle(Vec3){}).subs(r[0])));
        try testing.expect(base.near(arc.back(), (UnitCircle(Vec3){}).subs(r[1])));
        for (arc.points()) |h| try testing.expect(base.weight(h) > 0);
        for (0..51) |i| {
            const q = arc.subs(@as(f64, @floatFromInt(i)) / 50);
            try testing.expect(base.near(math.length(q), 1.0));
            try testing.expect(base.soSmall(q[2]));
        }
    }
}

test "解析几何：平面（轴、法线、坐标、曲线在平面上）" {
    const gpa = testing.allocator;
    const p0 = Vec3{ 0, 1, 2 };
    const p1 = Vec3{ 1, 1, 3 };
    const p2 = Vec3{ 0, 2, 3 };
    const s = Plane.init(p0, p1, p2);
    try testing.expect(base.near(s.uAxis(), p1 - p0));
    try testing.expect(base.near(s.vAxis(), p2 - p0));
    try testing.expect(base.near(s.unitNormal(), math.normalize(math.cross(p1 - p0, p2 - p0))));
    try testing.expect(base.near(Plane.xy.unitNormal(), Vec3{ 0, 0, 1 }));

    const t = Plane.init(.{ 1, 2, 3 }, .{ 2, 1, 3 }, .{ 3, 4, -1 });
    const pt = Vec3{ 2.1, -6.5, 4.7 };
    const prm = t.getParameter(pt);
    try testing.expect(base.near(pt, t.o + mulS(t.uAxis(), prm[0]) + mulS(t.vAxis(), prm[1]) + mulS(t.unitNormal(), prm[2])));
    try testing.expectEqual(null, t.searchParameter(pt, .none, 0));
    const uv = t.searchNearestParameter(pt, .none, 0).?;
    try testing.expect(base.near(t.searchParameter(t.subs(uv[0], uv[1]), .none, 0).?[0], uv[0]));

    var c = try BSplineCurve(Vec3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ s.subs(0, 0), s.subs(2, 1), s.subs(-1, 3) });
    defer c.deinit(gpa);
    try testing.expect(s.includes(&c));
    c.points()[1] += mulS(s.unitNormal(), 0.1);
    try testing.expect(!s.includes(&c));
    var bsp = try s.toBSpline(gpa);
    defer bsp.deinit(gpa);
    try testing.expect(base.near(bsp.subs(0.3, 0.6), s.subs(0.3, 0.6)));
}

test "解析几何：球（点和法线、u 是纬度 v 是经度、偏导、搜参数）" {
    const center = Vec3{ 1, 2, 3 };
    const s = Sphere{ .center = center, .radius = 4.56 };
    for (0..21) |i| for (0..21) |j| {
        const u = pi * @as(f64, @floatFromInt(i)) / 20;
        const v = tau * @as(f64, @floatFromInt(j)) / 20;
        const pt = s.subs(u, v);
        try testing.expect(base.near(pt - center, mulS(s.normal(u, v), s.radius)));
        try testing.expect((pi / 2 - u) * (pt[2] - center[2]) >= -1e-12);
        try testing.expect((pi - v) * (pt[1] - center[1]) >= -1e-12);
        try testing.expect(base.near(s.derMn(1, 0, u, v), s.uder(u, v)));
        try testing.expect(base.near(s.derMn(0, 1, u, v), s.vder(u, v)));
        try testing.expect(base.near(s.derMn(1, 1, u, v), s.uvder(u, v)));
        try testing.expect(base.near(s.derMn(2, 0, u, v), s.uuder(u, v)));
        try testing.expect(base.near(s.derMn(0, 2, u, v), s.vvder(u, v)));
        try testing.expect(base.near(s.derMn(0, 0, u, v), pt));
        if (i > 0 and i < 20 and j < 20) {
            const uv = s.searchParameter(pt, .none, 0).?;
            try testing.expect(base.near(uv[0], u));
            try testing.expect(base.near(s.subs(uv[0], uv[1]), pt));
        }
    };
    try testing.expectEqual(null, s.searchParameter(center, .none, 0));
    const nr = s.searchNearestParameter(center + Vec3{ 10, 10, 0 }, .none, 0).?;
    try testing.expect(base.near(nr[0], pi / 2) and base.near(nr[1], pi / 4));
}

test "解析几何：环面（偏导一致、搜参数和最近点、细分）" {
    const gpa = testing.allocator;
    const t = Torus.init(.{ 1, -1, 2 }, 3, 1);
    for (0..12) |i| for (0..12) |j| {
        const u = tau * (@as(f64, @floatFromInt(i)) + 0.5) / 12;
        const v = tau * (@as(f64, @floatFromInt(j)) + 0.5) / 12;
        try testing.expect(base.near(t.derMn(1, 0, u, v), t.uder(u, v)));
        try testing.expect(base.near(t.derMn(0, 1, u, v), t.vder(u, v)));
        try testing.expect(base.near(t.derMn(1, 1, u, v), t.uvder(u, v)));
        try testing.expect(base.near(t.derMn(2, 0, u, v), t.uuder(u, v)));
        try testing.expect(base.near(t.derMn(0, 2, u, v), t.vvder(u, v)));
        try testing.expect(base.near(t.derMn(0, 0, u, v), t.subs(u, v)));
        const p = t.subs(u, v);
        const uv = t.searchParameter(p, .none, 0).?;
        try testing.expect(base.near(uv[0], u) and base.near(uv[1], v));
        const q = p + mulS(t.normal(u, v), 0.3);
        const nr = t.searchNearestParameter(q, .none, 0).?;
        try testing.expect(base.near(nr[0], u) and base.near(nr[1], v));
    };
    var d = try t.parameterDivision(gpa, t.range(), 0.01);
    defer d.deinit(gpa);
    try testing.expect(d.u.items.len > d.v.items.len);
}
