//! 建模用的曲线 / 曲面联合：拓扑的边和面存的就是它们（truck-modeling 的 `Curve` / `Surface`）。
//! - `Curve`：直线段 / B 样条 / NURBS / 两曲面交线（布尔产生，堆上，里面又有曲线和曲面）/ 曲面上的参数曲线（倒圆角的接触线，堆上）；
//! - `Surface`：平面 / B 样条 / NURBS / 旋转体（带变换）/ 近似倒圆角面（堆上）。
//! 方法用 `inline else` 分派到各种类（没有虚调用）；变换只有仿射的 `Mat3x4d`。
//!
//! 移植自 truck 94a2088 truck-modeling/src/{geometry,geom_impls}.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Mat3x4d = math.Mat3x4d;
const base = @import("base.zig");
const algo = @import("algo.zig");
const knot = @import("knot.zig");
const BSplineCurve = @import("bspline_curve.zig").BSplineCurve;
const BSplineSurface = @import("bspline_surface.zig").BSplineSurface;
const nurbs = @import("nurbs.zig");
const specified = @import("specified.zig");
const Processor = @import("processor.zig").Processor;
const Revolved = @import("swept.zig").Revolved;
const surface_curve = @import("surface_curve.zig");
const Vec3 = @Vector(3, f64);
const Vec4 = @Vector(4, f64);

pub const Line = specified.Line(Vec3);
pub const Polyline = @import("polyline.zig").Polyline(Vec3);
pub const BSpline = BSplineCurve(Vec3);
pub const Nurbs = nurbs.NurbsCurve(Vec4);
pub const BSplineSurf = BSplineSurface(Vec3);
pub const NurbsSurf = nurbs.NurbsSurface(Vec4);
/// 两曲面交线：引导曲线和两个曲面都是联合类型
pub const Intersection = surface_curve.IntersectionCurve(Curve, Surface, Surface);
pub const RevolvedSurf = Processor(Revolved(Curve));
/// 曲面上的参数曲线（二维 B 样条复合曲面）
pub const PCurveS = surface_curve.PCurve(BSplineCurve(@Vector(2, f64)), Surface);
/// 近似的滚球倒圆角面
pub const Fillet = @import("fillet_surface.zig").ApproxFillet(Surface);

/// 仿射变换控制点（普通点）
pub const PointMap = struct {
    m: Mat3x4d,
    pub fn map(s: PointMap, p: Vec3) Vec3 {
        return s.m.mulPoint(p);
    }
};

/// 仿射变换齐次控制点 (w p, w) → (w (L p + t), w)
pub const HomogeneousMap = struct {
    m: Mat3x4d,
    pub fn map(s: HomogeneousMap, h: Vec4) Vec4 {
        const w = h[3];
        const p = s.m.mulVec(base.truncate(h)) + base.mulS(s.m.cols[3], w);
        return .{ p[0], p[1], p[2], w };
    }
};

pub const Curve = union(enum) {
    line: Line,
    bspline: BSpline,
    nurbs: Nurbs,
    /// 折线：只在布尔的中间过程里当交线的引导曲线，结果里会拟合成 B 样条
    polyline: Polyline,
    intersection: *Intersection,
    pcurve: *PCurveS,

    pub fn deinit(c: *Curve, gpa: Allocator) void {
        switch (c.*) {
            .line => {},
            .polyline => |*p| p.deinit(gpa),
            .bspline => |*b| b.deinit(gpa),
            .nurbs => |*n| n.deinit(gpa),
            inline .intersection, .pcurve => |i| {
                i.deinit(gpa);
                gpa.destroy(i);
            },
        }
        c.* = undefined;
    }

    /// 二维 B 样条在曲面上的参数曲线（接管 curve，曲面拷一份）
    pub fn onSurface(gpa: Allocator, curve: BSplineCurve(@Vector(2, f64)), surface: *const Surface) Allocator.Error!Curve {
        var c = curve;
        errdefer c.deinit(gpa);
        var s = try surface.clone(gpa);
        errdefer s.deinit(gpa);
        const p = try gpa.create(PCurveS);
        p.* = .init(c, s);
        return .{ .pcurve = p };
    }

    pub fn clone(c: *const Curve, gpa: Allocator) Allocator.Error!Curve {
        return switch (c.*) {
            .line => c.*,
            .bspline => |*b| .{ .bspline = try b.clone(gpa) },
            .nurbs => |*n| .{ .nurbs = try n.clone(gpa) },
            .polyline => |*p| .{ .polyline = try p.clone(gpa) },
            inline .intersection, .pcurve => |i, tag| blk: {
                const p = try gpa.create(@TypeOf(i.*));
                errdefer gpa.destroy(p);
                p.* = try i.clone(gpa);
                break :blk @unionInit(Curve, @tagName(tag), p);
            },
        };
    }

    pub fn subs(c: *const Curve, t: f64) Vec3 {
        return switch (c.*) {
            inline else => |*x| deref(x).subs(t),
        };
    }
    pub fn der(c: *const Curve, t: f64) Vec3 {
        return switch (c.*) {
            inline else => |*x| deref(x).der(t),
        };
    }
    pub fn der2(c: *const Curve, t: f64) Vec3 {
        return switch (c.*) {
            inline else => |*x| deref(x).der2(t),
        };
    }
    pub fn derN(c: *const Curve, n: usize, t: f64) Vec3 {
        return switch (c.*) {
            inline else => |*x| deref(x).derN(n, t),
        };
    }
    pub fn range(c: *const Curve) base.Range {
        return switch (c.*) {
            inline else => |*x| base.range(deref(x)),
        };
    }
    pub fn front(c: *const Curve) Vec3 {
        return c.subs(c.range()[0]);
    }
    pub fn back(c: *const Curve) Vec3 {
        return c.subs(c.range()[1]);
    }

    pub fn invert(c: *Curve) void {
        switch (c.*) {
            inline .intersection, .pcurve => |i| i.invert(),
            inline else => |*x| x.invert(),
        }
    }

    /// 在 t 处切开：自己留前一段，返回后一段
    pub fn cut(c: *Curve, gpa: Allocator, t: f64) knot.Error!Curve {
        return switch (c.*) {
            .line => |*l| .{ .line = l.cut(t) },
            .bspline => |*b| .{ .bspline = try b.cut(gpa, t) },
            .nurbs => |*n| .{ .nurbs = try n.cut(gpa, t) },
            .polyline => |*p| .{ .polyline = try p.cut(gpa, t) },
            inline .intersection, .pcurve => |i, tag| blk: {
                const p = try gpa.create(@TypeOf(i.*));
                errdefer gpa.destroy(p);
                p.* = try i.cut(gpa, t);
                break :blk @unionInit(Curve, @tagName(tag), p);
            },
        };
    }

    /// 仿射变换
    pub fn transformBy(c: *Curve, m: Mat3x4d) void {
        switch (c.*) {
            .line => |*l| l.transformControlPoints(PointMap{ .m = m }),
            .bspline => |*b| b.transformControlPoints(PointMap{ .m = m }),
            .nurbs => |*n| n.transformControlPoints(HomogeneousMap{ .m = m }),
            .polyline => |*p| p.transformControlPoints(PointMap{ .m = m }),
            .intersection => |i| {
                i.surface0.transformBy(m);
                i.surface1.transformBy(m);
                i.leader.transformBy(m);
                i.transformHints(m);
            },
            // 参数域里的曲线不动，曲面跟着变
            .pcurve => |p| p.surface.transformBy(m),
        }
    }

    pub fn searchParameter(c: *const Curve, point: Vec3, hint: algo.Hint1, trials: usize) ?f64 {
        return switch (c.*) {
            inline else => |*x| algo.curveSearchParameter(deref(x), point, hint, trials),
        };
    }

    pub fn searchNearestParameter(c: *const Curve, point: Vec3, hint: algo.Hint1, trials: usize) ?f64 {
        return switch (c.*) {
            inline else => |*x| algo.curveSearchNearestParameter(deref(x), point, hint, trials),
        };
    }

    pub fn parameterDivision(c: *const Curve, gpa: Allocator, r: [2]f64, tol: f64) Allocator.Error!algo.Division(Vec3) {
        return switch (c.*) {
            .line => |l| blk: {
                var d: algo.Division(Vec3) = .{};
                errdefer d.deinit(gpa);
                try d.params.appendSlice(gpa, &r);
                try d.points.appendSlice(gpa, &.{ l.subs(r[0]), l.subs(r[1]) });
                break :blk d;
            },
            inline else => |*x| algo.curveDivision(gpa, deref(x), r, tol),
        };
    }

    /// 不有理化的齐次 B 样条（直线 / B 样条权重取 1）；交线没有精确表示，返回 error.Unsupported
    pub fn liftUp(c: *const Curve, gpa: Allocator) (knot.Error || error{Unsupported})!BSplineCurve(Vec4) {
        return switch (c.*) {
            .line => |l| BSplineCurve(Vec4).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ base.fromPoint(l.p0, 1), base.fromPoint(l.p1, 1) }),
            .bspline => |*b| (try Nurbs.fromBSpline(gpa, b)).bsp,
            .nurbs => |*n| try n.bsp.clone(gpa),
            .polyline, .intersection, .pcurve => error.Unsupported,
        };
    }
};

fn deref(x: anytype) DerefT(@TypeOf(x)) {
    const T = @TypeOf(x);
    return if (@typeInfo(@typeInfo(T).pointer.child) == .pointer) x.* else x;
}

fn DerefT(comptime T: type) type {
    const C = @typeInfo(T).pointer.child;
    return if (@typeInfo(C) == .pointer) C else T;
}

pub const Surface = union(enum) {
    plane: specified.Plane,
    bspline: BSplineSurf,
    nurbs: NurbsSurf,
    revolved: RevolvedSurf,
    fillet: *Fillet,

    pub fn deinit(s: *Surface, gpa: Allocator) void {
        switch (s.*) {
            .plane => {},
            .fillet => |f| {
                f.deinit(gpa);
                gpa.destroy(f);
            },
            inline else => |*x| x.deinit(gpa),
        }
        s.* = undefined;
    }

    pub fn clone(s: *const Surface, gpa: Allocator) Allocator.Error!Surface {
        return switch (s.*) {
            .plane => s.*,
            .fillet => |f| blk: {
                const p = try gpa.create(Fillet);
                errdefer gpa.destroy(p);
                p.* = try f.clone(gpa);
                break :blk .{ .fillet = p };
            },
            inline else => |*x, tag| @unionInit(Surface, @tagName(tag), try x.clone(gpa)),
        };
    }

    pub fn subs(s: *const Surface, u: f64, v: f64) Vec3 {
        return switch (s.*) {
            inline else => |*x| deref(x).subs(u, v),
        };
    }
    pub fn uder(s: *const Surface, u: f64, v: f64) Vec3 {
        return switch (s.*) {
            inline else => |*x| deref(x).uder(u, v),
        };
    }
    pub fn vder(s: *const Surface, u: f64, v: f64) Vec3 {
        return switch (s.*) {
            inline else => |*x| deref(x).vder(u, v),
        };
    }
    pub fn uuder(s: *const Surface, u: f64, v: f64) Vec3 {
        return switch (s.*) {
            inline else => |*x| deref(x).uuder(u, v),
        };
    }
    pub fn uvder(s: *const Surface, u: f64, v: f64) Vec3 {
        return switch (s.*) {
            inline else => |*x| deref(x).uvder(u, v),
        };
    }
    pub fn vvder(s: *const Surface, u: f64, v: f64) Vec3 {
        return switch (s.*) {
            inline else => |*x| deref(x).vvder(u, v),
        };
    }
    pub fn derMn(s: *const Surface, m: usize, n: usize, u: f64, v: f64) Vec3 {
        return switch (s.*) {
            inline else => |*x| deref(x).derMn(m, n, u, v),
        };
    }
    /// m + n ≤ max_order 的全部偏导数（各种类自己有 ders 的一次算完）
    pub fn ders(s: *const Surface, max_order: usize, u: f64, v: f64) base.SurfaceDers(Vec3) {
        return switch (s.*) {
            inline else => |*x| base.surfaceDers(deref(x), max_order, u, v),
        };
    }
    pub fn normal(s: *const Surface, u: f64, v: f64) Vec3 {
        return switch (s.*) {
            inline else => |*x| base.normal(deref(x), u, v),
        };
    }
    pub fn range(s: *const Surface) [2]base.Range {
        return switch (s.*) {
            inline else => |*x| base.surfaceRange(deref(x)),
        };
    }
    pub fn uPeriod(s: *const Surface) ?f64 {
        return switch (s.*) {
            inline else => |*x| base.uPeriod(deref(x)),
        };
    }
    pub fn vPeriod(s: *const Surface) ?f64 {
        return switch (s.*) {
            inline else => |*x| base.vPeriod(deref(x)),
        };
    }

    /// 反向（法线翻转；B 样条是交换 u v，要分配临时内存）
    pub fn invert(s: *Surface, gpa: Allocator) Allocator.Error!void {
        switch (s.*) {
            .plane => |*p| p.invert(),
            .bspline => |*b| try b.swapAxes(gpa),
            .nurbs => |*n| try n.invert(gpa),
            .revolved => |*r| r.invert(),
            .fillet => |f| f.invert(),
        }
    }

    pub fn transformBy(s: *Surface, m: Mat3x4d) void {
        switch (s.*) {
            .plane => |*p| p.transformControlPoints(PointMap{ .m = m }),
            .bspline => |*b| b.transformControlPoints(PointMap{ .m = m }),
            .nurbs => |*n| n.transformControlPoints(HomogeneousMap{ .m = m }),
            .revolved => |*r| r.transformBy(m),
            .fillet => |f| f.transformBy(m),
        }
    }

    pub fn searchParameter(s: *const Surface, point: Vec3, hint: algo.Hint2, trials: usize) ?[2]f64 {
        return switch (s.*) {
            inline else => |*x| algo.surfaceSearchParameter(deref(x), point, hint, trials),
        };
    }

    pub fn searchNearestParameter(s: *const Surface, point: Vec3, hint: algo.Hint2, trials: usize) ?[2]f64 {
        return switch (s.*) {
            inline else => |*x| algo.surfaceSearchNearestParameter(deref(x), point, hint, trials),
        };
    }

    pub fn parameterDivision(s: *const Surface, gpa: Allocator, r: [2][2]f64, tol: f64) Allocator.Error!algo.Division2 {
        return switch (s.*) {
            .plane => blk: {
                var d: algo.Division2 = .{};
                errdefer d.deinit(gpa);
                try d.u.appendSlice(gpa, &r[0]);
                try d.v.appendSlice(gpa, &r[1]);
                break :blk d;
            },
            inline else => |*x| algo.surfaceDivision(gpa, deref(x), r, tol),
        };
    }

    /// 曲线整条在曲面上（交线按定义就在它的两个曲面上，这里返回 error.Unsupported）
    pub fn includes(s: *const Surface, gpa: Allocator, curve: *const Curve) (knot.Error || error{Unsupported})!bool {
        if (curve.* == .intersection or curve.* == .pcurve) return error.Unsupported;
        var lifted: Nurbs = .{ .bsp = try curve.liftUp(gpa) };
        defer lifted.deinit(gpa);
        return switch (s.*) {
            .plane => |p| p.includes(&lifted),
            .bspline, .nurbs, .fillet => algo.surfaceIncludesCurve(gpa, s, &lifted),
            .revolved => |*r| blk: {
                // 把曲线变换回旋转体的局部坐标里问实体（反向不影响「在不在曲面上」）
                lifted.transformControlPoints(HomogeneousMap{ .m = r.transform.inverse() });
                break :blk r.entity.includes(gpa, &lifted);
            },
        };
    }
};

// ─── 测试 ───

const testing = std.testing;

test "建模几何：曲线联合的分派、变换、切分、反向、齐次化" {
    const gpa = testing.allocator;
    var c: Curve = .{ .bspline = try BSpline.fromSlices(gpa, &.{ 0, 0, 0, 1, 1, 1 }, &.{ .{ 0, 0, 0 }, .{ 1, 1, 0 }, .{ 2, 0, 0 } }) };
    defer c.deinit(gpa);
    try testing.expect(base.near(c.subs(0.5), Vec3{ 1, 0.5, 0 }));
    const m = Mat3x4d.translation(.{ 0, 0, 1 }).mul(Mat3x4d.rotation(.{ 0, 0, 1 }, std.math.pi / 2.0));
    c.transformBy(m);
    try testing.expect(base.near(c.subs(0.5), Vec3{ -0.5, 1, 1 }));
    var later = try c.cut(gpa, 0.5);
    defer later.deinit(gpa);
    try testing.expect(base.near(c.back(), later.front()));
    c.invert();
    try testing.expect(base.near(c.front(), later.front()));

    var n: Curve = .{ .nurbs = try specified.UnitCircle(Vec3).arcToNurbs(gpa, 0, 2) };
    defer n.deinit(gpa);
    n.transformBy(Mat3x4d.translation(.{ 5, 0, 0 }));
    try testing.expect(base.near(math.length(n.subs(0.4) - Vec3{ 5, 0, 0 }), 1.0));
    var lifted = try n.liftUp(gpa);
    lifted.deinit(gpa);

    var l: Curve = .{ .line = .{ .p0 = .{ 0, 0, 0 }, .p1 = .{ 1, 0, 0 } } };
    defer l.deinit(gpa);
    var ll = try l.liftUp(gpa);
    defer ll.deinit(gpa);
    try testing.expect(base.near(base.toPoint(ll.subs(0.3)), Vec3{ 0.3, 0, 0 }));
    try testing.expect(base.near(l.searchParameter(.{ 0.25, 0, 0 }, .none, 10).?, 0.25));
    var d = try n.parameterDivision(gpa, n.range(), 0.01);
    d.deinit(gpa);
}

test "建模几何：曲面联合（平面 / 旋转体）、曲线在曲面上、交线变体" {
    const gpa = testing.allocator;
    var p: Surface = .{ .plane = specified.Plane.xy };
    defer p.deinit(gpa);
    var arc: Curve = .{ .nurbs = try specified.UnitCircle(Vec3).arcToNurbs(gpa, 0, 1) };
    defer arc.deinit(gpa);
    try testing.expect(try p.includes(gpa, &arc));
    try p.invert(gpa);
    try testing.expect(base.near(p.normal(0, 0), Vec3{ 0, 0, -1 }));

    // 圆柱面：线段 (1,0,0)-(1,0,2) 绕 z 轴转，再平移
    const gen: Curve = .{ .line = .{ .p0 = .{ 1, 0, 0 }, .p1 = .{ 1, 0, 2 } } };
    var cyl: Surface = .{ .revolved = RevolvedSurf.withTransform(Revolved(Curve).init(gen, .{ 0, 0, 0 }, .{ 0, 0, 1 }), Mat3x4d.translation(.{ 3, 0, 0 })) };
    defer cyl.deinit(gpa);
    try testing.expect(base.near(cyl.subs(0.5, 0), Vec3{ 4, 0, 1 }));
    var a2 = try arc.clone(gpa);
    defer a2.deinit(gpa);
    a2.transformBy(Mat3x4d.translation(.{ 3, 0, 1 }));
    try testing.expect(try cyl.includes(gpa, &a2));
    a2.transformBy(Mat3x4d.translation(.{ 0.1, 0, 0 }));
    try testing.expect(!try cyl.includes(gpa, &a2));
    const uv = cyl.searchParameter(cyl.subs(0.3, 1.0), .none, 100).?;
    try testing.expect(base.near(cyl.subs(uv[0], uv[1]), cyl.subs(0.3, 1.0)));

    // 交线：两个平面 z = 0 和 x = 0 的交线是 y 轴
    const ic = try gpa.create(Intersection);
    ic.* = .init(.{ .plane = specified.Plane.xy }, .{ .plane = specified.Plane.yz }, .{ .line = .{ .p0 = .{ 0.1, 0, 0.1 }, .p1 = .{ 0.1, 2, 0.1 } } });
    var ix: Curve = .{ .intersection = ic };
    defer ix.deinit(gpa);
    try testing.expect(base.near(ix.subs(0.5), Vec3{ 0, 1, 0 }));
    var ix2 = try ix.clone(gpa);
    defer ix2.deinit(gpa);
    var tail = try ix2.cut(gpa, 0.5);
    defer tail.deinit(gpa);
    try testing.expect(base.near(tail.front(), Vec3{ 0, 1, 0 }));
}
