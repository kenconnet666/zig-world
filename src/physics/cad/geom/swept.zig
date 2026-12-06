//! 由曲线生成的曲面：旋转体（曲线绕轴转）、拉伸体（曲线沿向量平移）、同伦面（两条曲线之间的直纹面）。
//! 建模的扫掠（拉伸、旋转）产生的就是这些曲面。
//!
//! 移植自 truck 94a2088 truck-geometry/src/decorators/{revolved_curve,extruded_curve,homotopy}.rs（Apache-2.0）。
//! 修正：truck 旋转体的细分拿「最大半径的平方根」当半径算弦高（量纲不对，半径大于 1 时分得太粗），这里用最大半径。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Mat3d = math.Mat3d;
const base = @import("base.zig");
const algo = @import("algo.zig");
const mulS = base.mulS;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const tau: f64 = std.math.tau;

fn dot(a: anytype, b: @TypeOf(a)) f64 {
    return @reduce(.Add, a * b);
}

fn deinitEntity(e: anytype, gpa: Allocator) void {
    if (@hasDecl(@TypeOf(e.*), "deinit")) e.deinit(gpa);
}

fn cloneEntity(e: anytype, gpa: Allocator) Allocator.Error!@TypeOf(e.*) {
    return if (@hasDecl(@TypeOf(e.*), "clone")) e.clone(gpa) else e.*;
}

fn invertEntity(e: anytype) void {
    e.invert();
}

/// 绕单位轴旋转矩阵对角度的 n 阶导数（n = 0 就是旋转矩阵）
fn rotationDerivative(n: usize, a: Vec3, angle: f64) Mat3d {
    const s0 = @sin(angle);
    const c0 = @cos(angle);
    const sc: [2]f64 = switch (n % 4) {
        0 => .{ s0, c0 },
        1 => .{ c0, -s0 },
        2 => .{ -s0, -c0 },
        else => .{ -c0, s0 },
    };
    const s = sc[0];
    const c = sc[1];
    const k = if (n == 0) 1 - c else -c;
    return .{ .cols = .{
        .{ k * a[0] * a[0] + c, k * a[0] * a[1] + s * a[2], k * a[0] * a[2] - s * a[1] },
        .{ k * a[0] * a[1] - s * a[2], k * a[1] * a[1] + c, k * a[1] * a[2] + s * a[0] },
        .{ k * a[0] * a[2] + s * a[1], k * a[1] * a[2] - s * a[0], k * a[2] * a[2] + c },
    } };
}

/// 旋转轴：过 origin、方向 axis（单位）
const Revolution = struct {
    origin: Vec3,
    axis: Vec3,

    fn contains(r: Revolution, p: Vec3) bool {
        return base.soSmall(math.cross(p - r.origin, r.axis));
    }
    /// 点 → (沿轴的高度, 到轴的距离)
    fn projPoint(r: Revolution, p: Vec3) Vec2 {
        const d = p - r.origin;
        const z = dot(d, r.axis);
        const h = d - mulS(r.axis, z);
        return .{ z, math.length(h) };
    }
    fn projVector(r: Revolution, p: Vec3, v: Vec3) Vec2 {
        const rad = r.projPoint(p)[1];
        const vz = dot(v, r.axis);
        const vxy = v - mulS(r.axis, vz);
        return .{ vz, dot(p - r.origin, vxy) / rad };
    }
    fn projVector2(r: Revolution, p: Vec3, v: Vec3, v2: Vec3) Vec2 {
        const rad = r.projPoint(p)[1];
        const v2z = dot(v2, r.axis);
        const v2xy = v2 - mulS(r.axis, v2z);
        const vxy = v - mulS(r.axis, dot(v, r.axis));
        const a = (dot(vxy, vxy) + dot(p - r.origin, v2xy)) / rad;
        const pv = dot(p - r.origin, vxy);
        return .{ v2z, a - pv * pv / (rad * rad * rad) };
    }
    /// 绕轴从 p 转到 q 的角度（[0, 2π)）
    fn projAngle(r: Revolution, p: Vec3, q: Vec3) f64 {
        const pp = p - r.origin;
        const qq = q - r.origin;
        const hp = math.normalize(pp - mulS(r.axis, dot(pp, r.axis)));
        const hq = math.normalize(qq - mulS(r.axis, dot(qq, r.axis)));
        const t = std.math.acos(std.math.clamp(dot(hp, hq), -1, 1));
        return if (dot(math.cross(hp, hq), r.axis) < 0) tau - t else t;
    }
};

/// 曲线绕轴旋转的曲面：u 是曲线参数，v 是转角 [0, 2π)
pub fn Revolved(comptime C: type) type {
    return struct {
        const Self = @This();
        pub const Entity = C;
        curve: C,
        revolution: Revolution,

        pub fn init(curve: C, center: Vec3, direction: Vec3) Self {
            return .{ .curve = curve, .revolution = .{ .origin = center, .axis = math.normalize(direction) } };
        }
        pub fn deinit(s: *Self, gpa: Allocator) void {
            deinitEntity(&s.curve, gpa);
        }
        pub fn clone(s: *const Self, gpa: Allocator) Allocator.Error!Self {
            return .{ .curve = try cloneEntity(&s.curve, gpa), .revolution = s.revolution };
        }
        pub fn origin(s: *const Self) Vec3 {
            return s.revolution.origin;
        }
        pub fn axis(s: *const Self) Vec3 {
            return s.revolution.axis;
        }
        /// 反向：轴反过来（转向相反、法线翻转）
        pub fn invert(s: *Self) void {
            s.revolution.axis = -s.revolution.axis;
        }

        pub fn subs(s: *const Self, u: f64, v: f64) Vec3 {
            return s.origin() + rotationDerivative(0, s.axis(), v).mulVec(s.curve.subs(u) - s.origin());
        }
        pub fn uder(s: *const Self, u: f64, v: f64) Vec3 {
            return rotationDerivative(0, s.axis(), v).mulVec(s.curve.der(u));
        }
        pub fn vder(s: *const Self, u: f64, v: f64) Vec3 {
            return rotationDerivative(1, s.axis(), v).mulVec(s.curve.subs(u) - s.origin());
        }
        pub fn uuder(s: *const Self, u: f64, v: f64) Vec3 {
            return rotationDerivative(0, s.axis(), v).mulVec(s.curve.der2(u));
        }
        pub fn vvder(s: *const Self, u: f64, v: f64) Vec3 {
            return rotationDerivative(2, s.axis(), v).mulVec(s.curve.subs(u) - s.origin());
        }
        pub fn uvder(s: *const Self, u: f64, v: f64) Vec3 {
            return rotationDerivative(1, s.axis(), v).mulVec(s.curve.der(u));
        }
        pub fn derMn(s: *const Self, m: usize, n: usize, u: f64, v: f64) Vec3 {
            const center: Vec3 = if (m == 0 and n == 0) s.origin() else .{ 0, 0, 0 };
            const up = if (m == 0) s.curve.subs(u) - s.origin() else s.curve.derN(m, u);
            return rotationDerivative(n, s.axis(), v).mulVec(up) + center;
        }
        pub fn range(s: *const Self) [2]base.Range {
            return .{ base.range(&s.curve), .{ 0, tau } };
        }
        pub fn uPeriod(s: *const Self) ?f64 {
            return base.period(&s.curve);
        }
        pub fn vPeriod(_: *const Self) ?f64 {
            return tau;
        }

        /// 法线；曲线端点在轴上（极点）时 vder 退化，改用曲线切向和轴的叉积
        pub fn normal(s: *const Self, u: f64, v: f64) Vec3 {
            const r = base.range(&s.curve);
            var ud = s.uder(u, v);
            var vd = s.vder(u, v);
            const at0 = base.near(u, r[0]);
            if ((at0 or base.near(u, r[1])) and s.revolution.contains(s.curve.subs(u))) {
                ud = s.curve.der(u);
                vd = if (at0) math.cross(s.axis(), ud) else math.cross(ud, s.axis());
            }
            return math.normalize(math.cross(ud, vd));
        }

        /// 曲线起点 / 终点在轴上
        pub fn isFrontFixed(s: *const Self) bool {
            return s.revolution.contains(base.front(&s.curve));
        }
        pub fn isBackFixed(s: *const Self) bool {
            return s.revolution.contains(base.back(&s.curve));
        }

        /// 曲线投影到「高度 - 半径」平面上的二维曲线（搜参数用）
        const Projected = struct {
            s: *const Self,
            pub fn subs(p: Projected, t: f64) Vec2 {
                return p.s.revolution.projPoint(p.s.curve.subs(t));
            }
            pub fn der(p: Projected, t: f64) Vec2 {
                return p.s.revolution.projVector(p.s.curve.subs(t), p.s.curve.der(t));
            }
            pub fn der2(p: Projected, t: f64) Vec2 {
                return p.s.revolution.projVector2(p.s.curve.subs(t), p.s.curve.der(t), p.s.curve.der2(t));
            }
            pub fn range(p: Projected) base.Range {
                return base.range(&p.s.curve);
            }
        };

        fn hint1(hint: algo.Hint2) algo.Hint1 {
            return switch (hint) {
                .parameter => |x| .{ .parameter = x[0] },
                .range => |r| .{ .range = r[0] },
                .none => .none,
            };
        }

        fn poleHint(hint: algo.Hint2, back: bool) f64 {
            return switch (hint) {
                .parameter => |x| x[1],
                .range => |r| if (back) r[1][1] else r[1][0],
                .none => if (back) tau else 0,
            };
        }

        pub fn searchParameter(s: *const Self, point: Vec3, hint: algo.Hint2, trials: usize) ?[2]f64 {
            const r = base.range(&s.curve);
            if (s.isFrontFixed() and base.near(base.front(&s.curve), point)) return .{ r[0], poleHint(hint, false) };
            if (s.isBackFixed() and base.near(base.back(&s.curve), point)) return .{ r[1], poleHint(hint, true) };
            const proj: Projected = .{ .s = s };
            const p2 = s.revolution.projPoint(point);
            const t = algo.searchParameter(proj, p2, algo.hintParameter(proj, p2, hint1(hint)), trials) orelse return null;
            const ang = s.revolution.projAngle(s.curve.subs(t), point);
            return if (base.near(s.subs(t, ang), point)) .{ t, ang } else null;
        }

        pub fn searchNearestParameter(s: *const Self, point: Vec3, hint: algo.Hint2, trials: usize) ?[2]f64 {
            const r = base.range(&s.curve);
            const onAxis = struct {
                fn f(self: *const Self, o: Vec3, n: Vec3, p: Vec3) bool {
                    const op = p - o;
                    return base.soSmall(math.cross(op, self.axis())) and dot(op, n) >= 0;
                }
            }.f;
            if (s.isFrontFixed() and onAxis(s, base.front(&s.curve), s.normal(r[0], 0), point)) return .{ r[0], poleHint(hint, false) };
            if (s.isBackFixed() and onAxis(s, base.back(&s.curve), s.normal(r[1], 0), point)) return .{ r[1], poleHint(hint, true) };
            const proj: Projected = .{ .s = s };
            const p2 = s.revolution.projPoint(point);
            const t = algo.searchNearestParameter(proj, p2, algo.hintParameter(proj, p2, hint1(hint)), trials) orelse return null;
            return .{ t, s.revolution.projAngle(s.curve.subs(t), point) };
        }

        /// u 按曲线细分，v 按最大半径处的弦高等角细分
        pub fn parameterDivision(s: *const Self, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
            var cd = try algo.curveDivision(gpa, &s.curve, r[0], tol);
            defer cd.points.deinit(gpa);
            errdefer cd.params.deinit(gpa);
            var max: f64 = 0;
            for (cd.points.items) |p| max = @max(max, s.revolution.projPoint(p)[1]);
            var d: algo.Division2 = .{ .u = cd.params };
            errdefer d.v.deinit(gpa);
            const n: usize = if (max <= tol) 1 else 1 + @as(usize, @intFromFloat(@floor((r[1][1] - r[1][0]) / std.math.acos(1 - tol / max))));
            try d.v.ensureTotalCapacity(gpa, n + 1);
            for (0..n + 1) |j| d.v.appendAssumeCapacity(r[1][0] + (r[1][1] - r[1][0]) * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(n)));
            return d;
        }

        /// 曲线在这个旋转面上（逐点接力搜参数；提示失败时不带提示再搜一次）
        pub fn includes(s: *const Self, gpa: Allocator, curve: anytype) Allocator.Error!bool {
            const sm = try curve.knotVec().toSingleMulti(gpa);
            defer gpa.free(sm.knots);
            defer gpa.free(sm.mults);
            const ks = sm.knots;
            const self_deg: usize = if (@hasDecl(C, "degree")) s.curve.degree() else 2;
            const deg = curve.degree() + @max(2, self_deg);
            var hint = s.searchParameter(curve.subs(ks[0]), .none, algo.include_curve_trials) orelse return false;
            for (1..ks.len) |i| for (1..deg + 1) |j| {
                const p = @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(deg));
                const pt = curve.subs(ks[i - 1] * (1 - p) + ks[i] * p);
                hint = s.searchParameter(pt, .{ .parameter = hint }, algo.include_curve_trials) orelse
                    s.searchParameter(pt, .none, algo.include_curve_trials) orelse return false;
            };
            return true;
        }
    };
}

/// 曲线沿向量平移的曲面：u 是曲线参数，v ∈ [0, 1]
pub fn Extruded(comptime C: type) type {
    return struct {
        const Self = @This();
        pub const Entity = C;
        curve: C,
        vector: Vec3,

        pub fn init(curve: C, vector: Vec3) Self {
            return .{ .curve = curve, .vector = vector };
        }
        pub fn deinit(s: *Self, gpa: Allocator) void {
            deinitEntity(&s.curve, gpa);
        }
        pub fn clone(s: *const Self, gpa: Allocator) Allocator.Error!Self {
            return .{ .curve = try cloneEntity(&s.curve, gpa), .vector = s.vector };
        }
        /// 反向：曲线反向
        pub fn invert(s: *Self) void {
            invertEntity(&s.curve);
        }

        pub fn subs(s: *const Self, u: f64, v: f64) Vec3 {
            return s.curve.subs(u) + mulS(s.vector, v);
        }
        pub fn uder(s: *const Self, u: f64, _: f64) Vec3 {
            return s.curve.der(u);
        }
        pub fn vder(s: *const Self, _: f64, _: f64) Vec3 {
            return s.vector;
        }
        pub fn uuder(s: *const Self, u: f64, _: f64) Vec3 {
            return s.curve.der2(u);
        }
        pub fn uvder(_: *const Self, _: f64, _: f64) Vec3 {
            return .{ 0, 0, 0 };
        }
        pub fn vvder(_: *const Self, _: f64, _: f64) Vec3 {
            return .{ 0, 0, 0 };
        }
        pub fn derMn(s: *const Self, m: usize, n: usize, u: f64, v: f64) Vec3 {
            if (m == 0 and n == 0) return s.subs(u, v);
            if (m == 0 and n == 1) return s.vector;
            if (n == 0) return s.curve.derN(m, u);
            return .{ 0, 0, 0 };
        }
        pub fn normal(s: *const Self, u: f64, _: f64) Vec3 {
            return math.normalize(math.cross(s.curve.der(u), s.vector));
        }
        pub fn range(s: *const Self) [2]base.Range {
            return .{ base.range(&s.curve), .{ 0, 1 } };
        }
        pub fn uPeriod(s: *const Self) ?f64 {
            return base.period(&s.curve);
        }
        pub fn parameterDivision(s: *const Self, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
            var cd = try algo.curveDivision(gpa, &s.curve, r[0], tol);
            cd.points.deinit(gpa);
            var d: algo.Division2 = .{ .u = cd.params };
            errdefer d.deinit(gpa);
            try d.v.appendSlice(gpa, &r[1]);
            return d;
        }
    };
}

/// 两条曲线之间的直纹面：S(u, v) = (1 - v) c0(u) + v c1(u)，v ∈ [0, 1]
pub fn Homotopy(comptime C0: type, comptime C1: type) type {
    return struct {
        const Self = @This();
        curve0: C0,
        curve1: C1,

        pub fn init(curve0: C0, curve1: C1) Self {
            return .{ .curve0 = curve0, .curve1 = curve1 };
        }
        pub fn deinit(s: *Self, gpa: Allocator) void {
            deinitEntity(&s.curve0, gpa);
            deinitEntity(&s.curve1, gpa);
        }
        pub fn clone(s: *const Self, gpa: Allocator) Allocator.Error!Self {
            var c0 = try cloneEntity(&s.curve0, gpa);
            errdefer deinitEntity(&c0, gpa);
            return .{ .curve0 = c0, .curve1 = try cloneEntity(&s.curve1, gpa) };
        }

        fn mix(a: anytype, b: @TypeOf(a), v: f64) @TypeOf(a) {
            return a + mulS(b - a, v);
        }

        pub fn subs(s: *const Self, u: f64, v: f64) @TypeOf(s.curve0.subs(0)) {
            return mix(s.curve0.subs(u), s.curve1.subs(u), v);
        }
        pub fn uder(s: *const Self, u: f64, v: f64) @TypeOf(s.curve0.subs(0)) {
            return mix(s.curve0.der(u), s.curve1.der(u), v);
        }
        pub fn vder(s: *const Self, u: f64, _: f64) @TypeOf(s.curve0.subs(0)) {
            return s.curve1.subs(u) - s.curve0.subs(u);
        }
        pub fn uuder(s: *const Self, u: f64, v: f64) @TypeOf(s.curve0.subs(0)) {
            return mix(s.curve0.der2(u), s.curve1.der2(u), v);
        }
        pub fn uvder(s: *const Self, u: f64, _: f64) @TypeOf(s.curve0.subs(0)) {
            return s.curve1.der(u) - s.curve0.der(u);
        }
        pub fn vvder(s: *const Self, _: f64, _: f64) @TypeOf(s.curve0.subs(0)) {
            return base.zero(@TypeOf(s.curve0.subs(0)));
        }
        pub fn derMn(s: *const Self, m: usize, n: usize, u: f64, v: f64) @TypeOf(s.curve0.subs(0)) {
            return switch (n) {
                0 => mix(s.curve0.derN(m, u), s.curve1.derN(m, u), v),
                1 => s.curve1.derN(m, u) - s.curve0.derN(m, u),
                else => base.zero(@TypeOf(s.curve0.subs(0))),
            };
        }
        /// u 范围取两条曲线范围的公共部分
        pub fn range(s: *const Self) [2]base.Range {
            const r0 = base.range(&s.curve0);
            const r1 = base.range(&s.curve1);
            return .{ .{ @max(r0[0], r1[0]), @min(r0[1], r1[1]) }, .{ 0, 1 } };
        }

        /// u 取两条曲线细分点的并集
        pub fn parameterDivision(s: *const Self, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
            var d0 = try algo.curveDivision(gpa, &s.curve0, r[0], tol);
            defer d0.points.deinit(gpa);
            errdefer d0.params.deinit(gpa);
            var d1 = try algo.curveDivision(gpa, &s.curve1, r[0], tol);
            defer d1.deinit(gpa);
            try d0.params.appendSlice(gpa, d1.params.items);
            std.mem.sort(f64, d0.params.items, {}, std.sort.asc(f64));
            var n: usize = 0;
            for (d0.params.items) |t| {
                if (n > 0 and d0.params.items[n - 1] == t) continue;
                d0.params.items[n] = t;
                n += 1;
            }
            d0.params.shrinkRetainingCapacity(n);
            var d: algo.Division2 = .{ .u = d0.params };
            errdefer d.v.deinit(gpa);
            try d.v.appendSlice(gpa, &r[1]);
            return d;
        }
    };
}

// ─── 测试 ───

const testing = std.testing;
const BSplineCurve = @import("bspline_curve.zig").BSplineCurve;
const BSplineSurface = @import("bspline_surface.zig").BSplineSurface;
const NurbsCurve = @import("nurbs.zig").NurbsCurve;
const specified = @import("specified.zig");
const V4 = @Vector(4, f64);

test "由曲线生成的曲面：半圆绕 x 轴转成球（点在球上、法线朝外、偏导一致）" {
    const gpa = testing.allocator;
    const half = try NurbsCurve(V4).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 1, 0, 0, 1 }, .{ 0, 1, 0, 0 }, .{ -1, 0, 0, 1 } });
    var s = Revolved(NurbsCurve(V4)).init(half, .{ 0, 0, 0 }, .{ 1, 0, 0 });
    defer s.deinit(gpa);
    for (0..31) |i| for (0..31) |j| {
        const u = @as(f64, @floatFromInt(i)) / 30;
        const v = tau * @as(f64, @floatFromInt(j)) / 30;
        const pt = s.subs(u, v);
        try testing.expect(base.near2(dot(pt, pt), 1.0));
        try testing.expect(base.near(pt, s.normal(u, v)));
        try testing.expect(base.near(s.derMn(1, 0, u, v), s.uder(u, v)));
        try testing.expect(base.near(s.derMn(0, 1, u, v), s.vder(u, v)));
        try testing.expect(base.near(s.derMn(1, 1, u, v), s.uvder(u, v)));
        try testing.expect(base.near(s.derMn(0, 2, u, v), s.vvder(u, v)));
    };
    try testing.expect(s.isFrontFixed() and s.isBackFixed());
    // 搜参数（不在极点）
    const pt = s.subs(0.3, 1.2);
    const uv = s.searchParameter(pt, .none, 100).?;
    try testing.expect(base.near(s.subs(uv[0], uv[1]), pt));
    const nr = s.searchNearestParameter(mulS(pt, 1.5), .none, 100).?;
    try testing.expect(base.near(s.subs(nr[0], nr[1]), pt));
    var d = try s.parameterDivision(gpa, s.range(), 0.01);
    defer d.deinit(gpa);
    try testing.expect(d.v.items.len > 30);
}

test "由曲线生成的曲面：线段的旋转体端点在不在轴上、曲线在圆柱面上" {
    const gpa = testing.allocator;
    const L = specified.Line(Vec3);
    const a = Revolved(L).init(.{ .p0 = .{ 0, 0, 0 }, .p1 = .{ 0, 0, 1 } }, .{ 0, 0, 0 }, .{ 0, 1, 0 });
    try testing.expect(a.isFrontFixed() and !a.isBackFixed());
    const b = Revolved(L).init(.{ .p0 = .{ 0, 0, 0 }, .p1 = .{ 0, 0, 1 } }, .{ 1, 0, 0 }, .{ 0, 1, 0 });
    try testing.expect(!b.isFrontFixed());

    // 圆柱面 x² + z² = 1（绕 y 轴转一条平行线），上面的一段圆弧在曲面上
    const cyl = Revolved(L).init(.{ .p0 = .{ 1, 0, 0 }, .p1 = .{ 1, 2, 0 } }, .{ 0, 0, 0 }, .{ 0, 1, 0 });
    var arc = try specified.UnitCircle(Vec3).arcToNurbs(gpa, 0, 1.5);
    defer arc.deinit(gpa);
    // 把 xy 平面上的圆弧放到 y = 1 的 xz 平面上：(x, y, 0) → (x, 1, y)
    for (arc.points()) |*h| {
        const o = h.*; // 先拷出来：直接写 h.* = .{ h[0], h[3], h[1], h[3] } 会边写边读（结果位置就是 h）
        h.* = .{ o[0], o[3], o[1], o[3] };
    }
    try testing.expect(try cyl.includes(gpa, &arc));
    arc.points()[1][0] += 0.3; // 沿半径方向推出去（沿 y 推还在圆柱面上）
    try testing.expect(!try cyl.includes(gpa, &arc));
}

test "由曲线生成的曲面：拉伸体和同等的 B 样条曲面、线段拉伸成平面" {
    const gpa = testing.allocator;
    const c = try BSplineCurve(Vec3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 0, 0 } });
    var s0 = Extruded(BSplineCurve(Vec3)).init(c, .{ 0, 0, 1 });
    defer s0.deinit(gpa);
    var s1 = try BSplineSurface(Vec3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ 0, 0, 1, 1 }, &.{
        &.{ .{ 0, 0, 0 }, .{ 0, 0, 1 } }, &.{ .{ 0, 1, 0 }, .{ 0, 1, 1 } }, &.{ .{ 1, 0, 0 }, .{ 1, 0, 1 } },
    });
    defer s1.deinit(gpa);
    try testing.expectEqual(s1.range(), s0.range());
    for (0..11) |i| for (0..11) |j| {
        const u = @as(f64, @floatFromInt(i)) / 10;
        const v = @as(f64, @floatFromInt(j)) / 10;
        try testing.expect(base.near(s0.subs(u, v), s1.subs(u, v)));
        try testing.expect(base.near(s0.uder(u, v), s1.uder(u, v)));
        try testing.expect(base.near(s0.vder(u, v), s1.vder(u, v)));
        try testing.expect(base.near(s0.uuder(u, v), s1.uuder(u, v)));
        try testing.expect(base.near(s0.uvder(u, v), s1.uvder(u, v)));
        try testing.expect(base.near(s0.vvder(u, v), s1.vvder(u, v)));
        try testing.expect(base.near(s0.normal(u, v), base.normal(&s1, u, v)));
    };
    const p = Vec3{ 1, 2, 3 };
    const q = Vec3{ 2, 3, 4 };
    const v = Vec3{ -1, 1, -4 };
    const e = Extruded(specified.Line(Vec3)).init(.{ .p0 = p, .p1 = q }, v);
    try testing.expect(base.near(e.subs(0.3, 0.6), specified.Plane.init(p, q, p + v).subs(0.3, 0.6)));
}

test "由曲线生成的曲面：两条线段之间的同伦面" {
    const L = specified.Line(Vec3);
    const h = Homotopy(L, L).init(.{ .p0 = .{ -1, 0, 0 }, .p1 = .{ 1, 0, 0 } }, .{ .p0 = .{ 0, -1, 1 }, .p1 = .{ 0, 1, 1 } });
    for (0..11) |i| for (0..11) |j| {
        const u = @as(f64, @floatFromInt(i)) / 10;
        const v = @as(f64, @floatFromInt(j)) / 10;
        try testing.expect(base.near(h.subs(u, v), Vec3{ (2 * u - 1) * (1 - v), (2 * u - 1) * v, v }));
        try testing.expect(base.near(h.uder(u, v), Vec3{ 2 * (1 - v), 2 * v, 0 }));
        try testing.expect(base.near(h.vder(u, v), Vec3{ 1 - 2 * u, 2 * u - 1, 1 }));
        try testing.expect(base.soSmall(h.uuder(u, v)));
        try testing.expect(base.near(h.uvder(u, v), Vec3{ -2, 2, 0 }));
        try testing.expect(base.soSmall(h.vvder(u, v)));
        try testing.expect(base.near(h.derMn(1, 1, u, v), h.uvder(u, v)));
    };
}
