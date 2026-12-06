//! 变换和反向的包装（truck 的 `Processor`）：标准位置的曲线 / 曲面 + 仿射变换 + 朝向。
//! 曲线反向 = 参数反过来走（t → t0 + t1 - t），曲面反向 = 交换 u v（法线翻转）。
//! 另有 `Trimmed`：给无界 / 周期曲线定一个参数范围（truck 的 `TrimmedCurve`）。
//!
//! 移植自 truck 94a2088 truck-geometry/src/decorators/{processor,trimmied_curve}.rs（Apache-2.0）。
//! 和 truck 不同（自己定的）：变换只用仿射的 `core.math.Mat3x4d`（CAD 的位姿都是仿射的；truck 用 4×4 齐次矩阵）；
//! 反向曲线的 n 阶导数乘 (-1)^n（truck 的 `der_n` 漏了符号）；细分容差按线性部分的最大奇异值缩放。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Mat3x4d = math.Mat3x4d;
const base = @import("base.zig");
const algo = @import("algo.zig");
const mulS = base.mulS;
const Vec3 = @Vector(3, f64);

fn deinitEntity(e: anytype, gpa: Allocator) void {
    if (@hasDecl(@TypeOf(e.*), "deinit")) e.deinit(gpa);
}

fn cloneEntity(e: anytype, gpa: Allocator) Allocator.Error!@TypeOf(e.*) {
    return if (@hasDecl(@TypeOf(e.*), "clone")) e.clone(gpa) else e.*;
}

/// 变换和反向的包装：实体有 `uder` 就是曲面，否则是曲线（三维）
pub fn Processor(comptime E: type) type {
    return if (@hasDecl(E, "uder")) SurfaceProcessor(E) else CurveProcessor(E);
}

fn CurveProcessor(comptime C: type) type {
    return struct {
        const Self = @This();
        pub const Entity = C;
        entity: C,
        transform: Mat3x4d = .identity,
        orientation: bool = true,

        pub fn init(entity: C) Self {
            return .{ .entity = entity };
        }

        pub fn withTransform(entity: C, transform: Mat3x4d) Self {
            return .{ .entity = entity, .transform = transform };
        }

        pub fn deinit(p: *Self, gpa: Allocator) void {
            deinitEntity(&p.entity, gpa);
        }

        pub fn clone(p: *const Self, gpa: Allocator) Allocator.Error!Self {
            return .{ .entity = try cloneEntity(&p.entity, gpa), .transform = p.transform, .orientation = p.orientation };
        }

        pub fn invert(p: *Self) void {
            p.orientation = !p.orientation;
        }

        /// 再做一次变换（左乘）
        pub fn transformBy(p: *Self, m: Mat3x4d) void {
            p.transform = m.mul(p.transform);
        }

        fn sign(p: *const Self) f64 {
            return if (p.orientation) 1 else -1;
        }

        /// 自己的参数 ↔ 实体的参数（互逆）
        pub fn entityParameter(p: *const Self, t: f64) f64 {
            if (p.orientation) return t;
            const r = base.range(&p.entity);
            return r[0] + r[1] - t;
        }

        pub fn subs(p: *const Self, t: f64) Vec3 {
            return p.transform.mulPoint(p.entity.subs(p.entityParameter(t)));
        }
        pub fn der(p: *const Self, t: f64) Vec3 {
            return mulS(p.transform.mulVec(p.entity.der(p.entityParameter(t))), p.sign());
        }
        pub fn der2(p: *const Self, t: f64) Vec3 {
            return p.transform.mulVec(p.entity.der2(p.entityParameter(t)));
        }
        pub fn derN(p: *const Self, n: usize, t: f64) Vec3 {
            if (n == 0) return p.subs(t);
            const s: f64 = if (!p.orientation and n % 2 == 1) -1 else 1;
            return mulS(p.transform.mulVec(p.entity.derN(n, p.entityParameter(t))), s);
        }
        pub fn range(p: *const Self) base.Range {
            return base.range(&p.entity);
        }
        pub fn period(p: *const Self) ?f64 {
            return base.period(&p.entity);
        }
        pub fn front(p: *const Self) Vec3 {
            return p.subs(p.range()[0]);
        }
        pub fn back(p: *const Self) Vec3 {
            return p.subs(p.range()[1]);
        }

        /// 在 t 处切开：自己留前一段，返回后一段（实体的 cut 可以要也可以不要分配器）
        pub fn cut(p: *Self, gpa: Allocator, t: f64) !Self {
            const et = p.entityParameter(t);
            var later = if (@typeInfo(@TypeOf(C.cut)).@"fn".param_types.len == 3) try p.entity.cut(gpa, et) else p.entity.cut(et);
            if (!p.orientation) std.mem.swap(C, &later, &p.entity);
            return .{ .entity = later, .transform = p.transform, .orientation = p.orientation };
        }

        /// 细分：实体按缩小的容差细分（变换最多把长度放大「最大奇异值」倍），点做变换，反向时参数和点都反过来
        pub fn parameterDivision(p: *const Self, gpa: Allocator, r: [2]f64, tol: f64) Allocator.Error!algo.Division(Vec3) {
            const er: [2]f64 = if (p.orientation) r else .{ p.entityParameter(r[1]), p.entityParameter(r[0]) };
            const k = @max(p.transform.linear().spectralNorm(), 1e-300);
            const d = try algo.curveDivision(gpa, &p.entity, er, @max(tol / k, base.tolerance));
            for (d.points.items) |*q| q.* = p.transform.mulPoint(q.*);
            if (!p.orientation) {
                for (d.params.items) |*t| t.* = p.entityParameter(t.*);
                std.mem.reverse(f64, d.params.items);
                std.mem.reverse(Vec3, d.points.items);
            }
            return d;
        }

        fn entityHint(p: *const Self, hint: algo.Hint1) algo.Hint1 {
            return switch (hint) {
                .none => .none,
                .parameter => |t| .{ .parameter = p.entityParameter(t) },
                .range => |r| .{ .range = if (p.orientation) r else .{ p.entityParameter(r[1]), p.entityParameter(r[0]) } },
            };
        }

        pub fn searchParameter(p: *const Self, point: Vec3, hint: algo.Hint1, trials: usize) ?f64 {
            const local = p.transform.inverse().mulPoint(point);
            const t = algo.curveSearchParameter(&p.entity, local, p.entityHint(hint), trials) orelse return null;
            return p.entityParameter(t);
        }

        /// 最近点：先在实体里找（只对等距变换是精确的），再在变换后的曲线上用牛顿法修正
        pub fn searchNearestParameter(p: *const Self, point: Vec3, hint: algo.Hint1, trials: usize) ?f64 {
            const local = p.transform.inverse().mulPoint(point);
            const t = algo.curveSearchNearestParameter(&p.entity, local, p.entityHint(hint), trials) orelse return null;
            return algo.searchNearestParameter(p, point, p.entityParameter(t), trials);
        }
    };
}

fn SurfaceProcessor(comptime S: type) type {
    return struct {
        const Self = @This();
        pub const Entity = S;
        entity: S,
        transform: Mat3x4d = .identity,
        orientation: bool = true,

        pub fn init(entity: S) Self {
            return .{ .entity = entity };
        }

        pub fn withTransform(entity: S, transform: Mat3x4d) Self {
            return .{ .entity = entity, .transform = transform };
        }

        pub fn deinit(p: *Self, gpa: Allocator) void {
            deinitEntity(&p.entity, gpa);
        }

        pub fn clone(p: *const Self, gpa: Allocator) Allocator.Error!Self {
            return .{ .entity = try cloneEntity(&p.entity, gpa), .transform = p.transform, .orientation = p.orientation };
        }

        /// 反向：交换 u v
        pub fn invert(p: *Self) void {
            p.orientation = !p.orientation;
        }

        pub fn transformBy(p: *Self, m: Mat3x4d) void {
            p.transform = m.mul(p.transform);
        }

        fn uv(p: *const Self, u: f64, v: f64) [2]f64 {
            return if (p.orientation) .{ u, v } else .{ v, u };
        }

        pub fn subs(p: *const Self, u: f64, v: f64) Vec3 {
            const a = p.uv(u, v);
            return p.transform.mulPoint(p.entity.subs(a[0], a[1]));
        }
        pub fn uder(p: *const Self, u: f64, v: f64) Vec3 {
            const a = p.uv(u, v);
            return p.transform.mulVec(if (p.orientation) p.entity.uder(a[0], a[1]) else p.entity.vder(a[0], a[1]));
        }
        pub fn vder(p: *const Self, u: f64, v: f64) Vec3 {
            const a = p.uv(u, v);
            return p.transform.mulVec(if (p.orientation) p.entity.vder(a[0], a[1]) else p.entity.uder(a[0], a[1]));
        }
        pub fn uuder(p: *const Self, u: f64, v: f64) Vec3 {
            const a = p.uv(u, v);
            return p.transform.mulVec(if (p.orientation) p.entity.uuder(a[0], a[1]) else p.entity.vvder(a[0], a[1]));
        }
        pub fn uvder(p: *const Self, u: f64, v: f64) Vec3 {
            const a = p.uv(u, v);
            return p.transform.mulVec(p.entity.uvder(a[0], a[1]));
        }
        pub fn vvder(p: *const Self, u: f64, v: f64) Vec3 {
            const a = p.uv(u, v);
            return p.transform.mulVec(if (p.orientation) p.entity.vvder(a[0], a[1]) else p.entity.uuder(a[0], a[1]));
        }
        pub fn derMn(p: *const Self, m: usize, n: usize, u: f64, v: f64) Vec3 {
            if (m == 0 and n == 0) return p.subs(u, v);
            const a = p.uv(u, v);
            return p.transform.mulVec(if (p.orientation) p.entity.derMn(m, n, a[0], a[1]) else p.entity.derMn(n, m, a[0], a[1]));
        }
        pub fn range(p: *const Self) [2]base.Range {
            const r = base.surfaceRange(&p.entity);
            return if (p.orientation) r else .{ r[1], r[0] };
        }
        pub fn uPeriod(p: *const Self) ?f64 {
            return if (p.orientation) base.uPeriod(&p.entity) else base.vPeriod(&p.entity);
        }
        pub fn vPeriod(p: *const Self) ?f64 {
            return if (p.orientation) base.vPeriod(&p.entity) else base.uPeriod(&p.entity);
        }

        /// 法线：实体法线经「线性部分的逆转置」变换；反向时翻转；镜像变换（行列式为负）也翻转
        pub fn normal(p: *const Self, u: f64, v: f64) Vec3 {
            const a = p.uv(u, v);
            const n0 = base.normal(&p.entity, a[0], a[1]);
            const n1 = if (p.orientation) n0 else -n0;
            const l = p.transform.linear();
            const n = mulS(l.transpose().inverse().mulVec(n1), std.math.sign(l.determinant()));
            return math.normalize(n);
        }

        pub fn parameterDivision(p: *const Self, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
            const er: [2][2]f64 = if (p.orientation) r else .{ r[1], r[0] };
            const k = @max(p.transform.linear().spectralNorm(), 1e-300);
            var d = try algo.surfaceDivision(gpa, &p.entity, er, @max(tol / k, base.tolerance));
            if (!p.orientation) std.mem.swap(std.ArrayList(f64), &d.u, &d.v);
            return d;
        }

        fn entityHint(p: *const Self, hint: algo.Hint2) algo.Hint2 {
            if (p.orientation) return hint;
            return switch (hint) {
                .none => .none,
                .parameter => |x| .{ .parameter = .{ x[1], x[0] } },
                .range => |r| .{ .range = .{ r[1], r[0] } },
            };
        }

        pub fn searchParameter(p: *const Self, point: Vec3, hint: algo.Hint2, trials: usize) ?[2]f64 {
            const local = p.transform.inverse().mulPoint(point);
            const x = algo.surfaceSearchParameter(&p.entity, local, p.entityHint(hint), trials) orelse return null;
            return p.uv(x[0], x[1]);
        }

        pub fn searchNearestParameter(p: *const Self, point: Vec3, hint: algo.Hint2, trials: usize) ?[2]f64 {
            const local = p.transform.inverse().mulPoint(point);
            const x = algo.surfaceSearchNearestParameter(&p.entity, local, p.entityHint(hint), trials) orelse return null;
            return algo.searchNearestParameter2(p, point, p.uv(x[0], x[1]), trials);
        }
    };
}

/// 给曲线定一个参数范围（周期曲线取一段、无界曲线变有界）
pub fn Trimmed(comptime C: type) type {
    return struct {
        const Self = @This();
        pub const Entity = C;
        curve: C,
        trim: [2]f64,

        pub fn init(curve: C, trim: [2]f64) Self {
            return .{ .curve = curve, .trim = trim };
        }
        pub fn deinit(c: *Self, gpa: Allocator) void {
            deinitEntity(&c.curve, gpa);
        }
        pub fn clone(c: *const Self, gpa: Allocator) Allocator.Error!Self {
            return .{ .curve = try cloneEntity(&c.curve, gpa), .trim = c.trim };
        }
        pub fn subs(c: *const Self, t: f64) @TypeOf(c.curve.subs(0)) {
            return c.curve.subs(t);
        }
        pub fn der(c: *const Self, t: f64) @TypeOf(c.curve.subs(0)) {
            return c.curve.der(t);
        }
        pub fn der2(c: *const Self, t: f64) @TypeOf(c.curve.subs(0)) {
            return c.curve.der2(t);
        }
        pub fn derN(c: *const Self, n: usize, t: f64) @TypeOf(c.curve.subs(0)) {
            return c.curve.derN(n, t);
        }
        pub fn range(c: *const Self) base.Range {
            return c.trim;
        }
        pub fn period(c: *const Self) ?f64 {
            return base.period(&c.curve);
        }
        /// 切开：只改范围（底下的曲线拷一份）
        pub fn cut(c: *Self, gpa: Allocator, t: f64) Allocator.Error!Self {
            const later: Self = .{ .curve = try cloneEntity(&c.curve, gpa), .trim = .{ t, c.trim[1] } };
            c.trim[1] = t;
            return later;
        }
        pub fn searchParameter(c: *const Self, point: @TypeOf(c.curve.subs(0)), hint: algo.Hint1, trials: usize) ?f64 {
            return algo.curveSearchParameter(&c.curve, point, hint, trials);
        }
        pub fn searchNearestParameter(c: *const Self, point: @TypeOf(c.curve.subs(0)), hint: algo.Hint1, trials: usize) ?f64 {
            return algo.curveSearchNearestParameter(&c.curve, point, hint, trials);
        }
        pub fn parameterDivision(c: *const Self, gpa: Allocator, r: [2]f64, tol: f64) Allocator.Error!algo.Division(@TypeOf(c.curve.subs(0))) {
            return algo.curveDivision(gpa, &c.curve, r, tol);
        }
    };
}

// ─── 测试 ───

const testing = std.testing;
const BSplineCurve = @import("bspline_curve.zig").BSplineCurve;
const specified = @import("specified.zig");

test "变换包装：曲线不变、反向、变换后的导数和搜参数" {
    const gpa = testing.allocator;
    var p = Processor(BSplineCurve(Vec3)).init(try BSplineCurve(Vec3).fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 0, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 0 } }));
    defer p.deinit(gpa);
    for (0..101) |i| {
        const t = @as(f64, @floatFromInt(i)) / 100;
        try testing.expectEqual(p.entity.subs(t), p.subs(t));
    }
    p.invert();
    for (0..101) |i| {
        const t = @as(f64, @floatFromInt(i)) / 100;
        try testing.expect(base.near(p.entity.subs(1 - t), p.subs(t)));
        try testing.expect(base.near(p.entity.der(1 - t), -p.der(t)));
        try testing.expect(base.near(p.derN(1, t), p.der(t)));
        try testing.expect(base.near(p.derN(2, t), p.der2(t)));
    }
    // 旋转 + 平移后：搜参数、最近点、细分
    p.transformBy(Mat3x4d.translation(.{ 1, 2, 3 }).mul(Mat3x4d.rotation(.{ 0, 0, 1 }, 0.7)));
    const q = p.subs(0.3);
    try testing.expect(base.near(p.searchParameter(q, .none, 100).?, 0.3));
    const n = p.searchNearestParameter(q + Vec3{ 0, 0.01, 0 }, .{ .parameter = 0.5 }, 100).?;
    try testing.expect(base.soSmall(@reduce(.Add, p.der(n) * (p.subs(n) - q - Vec3{ 0, 0.01, 0 }))));
    var d = try p.parameterDivision(gpa, .{ 0, 1 }, 0.01);
    defer d.deinit(gpa);
    for (d.params.items, d.points.items) |t, pt| try testing.expect(base.near(p.subs(t), pt));
    var later = try p.cut(gpa, 0.4);
    defer later.deinit(gpa);
    try testing.expect(base.near(p.back(), later.front()));
    try testing.expect(base.near(later.subs(0.7), q - q + later.subs(0.7)));
}

test "变换包装：曲面不变、反向交换 u v、法线跟着变换和翻转" {
    const sphere = specified.Sphere{ .center = .{ 1, 2, 3 }, .radius = 2.45 };
    var p = Processor(specified.Sphere).init(sphere);
    const pi = std.math.pi;
    for (0..11) |i| for (0..11) |j| {
        const u = pi * @as(f64, @floatFromInt(i)) / 10;
        const v = 2 * pi * @as(f64, @floatFromInt(j)) / 10;
        try testing.expectEqual(sphere.subs(u, v), p.subs(u, v));
    };
    p.invert();
    for (1..10) |i| for (0..11) |j| {
        const u = pi * @as(f64, @floatFromInt(i)) / 10;
        const v = 2 * pi * @as(f64, @floatFromInt(j)) / 10;
        try testing.expectEqual(sphere.subs(u, v), p.subs(v, u));
        try testing.expect(base.near(p.normal(v, u), -sphere.normal(u, v)));
        try testing.expect(base.near(p.derMn(1, 0, v, u), p.uder(v, u)));
    };
    // 不等比缩放：法线和切向垂直
    p.invert();
    p.transformBy(Mat3x4d.scaling(.{ 1, 2, 0.5 }));
    const n = p.normal(1.0, 2.0);
    try testing.expect(base.soSmall(@reduce(.Add, n * p.uder(1.0, 2.0))));
    try testing.expect(base.soSmall(@reduce(.Add, n * p.vder(1.0, 2.0))));
    const pt = p.subs(1.0, 2.0);
    const uv = p.searchParameter(pt, .none, 100).?;
    try testing.expect(base.near(p.subs(uv[0], uv[1]), pt));
}

test "变换包装：截取的圆弧" {
    const gpa = testing.allocator;
    var arc = Trimmed(specified.UnitCircle(Vec3)).init(.{}, .{ 0.5, 2.0 });
    try testing.expectEqual(base.Range{ 0.5, 2.0 }, arc.range());
    try testing.expect(base.near(base.front(&arc), Vec3{ @cos(0.5), @sin(0.5), 0 }));
    var later = try arc.cut(gpa, 1.0);
    defer later.deinit(gpa);
    try testing.expectEqual(base.Range{ 0.5, 1.0 }, arc.range());
    try testing.expectEqual(base.Range{ 1.0, 2.0 }, later.range());
    var d = try arc.parameterDivision(gpa, arc.range(), 0.01);
    defer d.deinit(gpa);
    try testing.expect(d.params.items.len > 2);
}
