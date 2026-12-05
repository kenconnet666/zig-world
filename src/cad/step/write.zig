//! STEP（ISO 10303-21，AP214 的 automotive_design 结构）写出：实体写成 MANIFOLD_SOLID_BREP（ADVANCED_FACE、EDGE_CURVE……），
//! 一个文件一个零件（产品），零件里可以有好几个实体（机械文档的各个体）。别的 CAD（FreeCAD、Fusion、OpenCascade）都能读。
//! - 几何：直线、B 样条、NURBS 曲线照实写；平面、B 样条 / NURBS 曲面照实写；旋转面写成 SURFACE_OF_REVOLUTION；
//!   两曲面交线、曲面上的参数曲线、折线没有对应的 STEP 实体，拟合成三次 B 样条（误差 tol 以内）；
//!   倒圆角面在它的参数网格上插值成三次 B 样条曲面；
//! - 面和曲面法向的关系（same_sense）：写出的曲面参数化和这边一致时就是面的朝向；旋转面在 STEP 里 u、v 次序相反，按法向算；
//! - 实体的每个壳写成一个 MANIFOLD_SOLID_BREP（空腔不单独处理：机械文档的体没有空腔）；
//! - 字符串里的非 ASCII 字符（中文名）按 ISO 10303-21 的 \X2\…\X0\ 写成 UTF-16。
//! 格式对照 truck 94a2088 truck-stepio/src/out（Apache-2.0）：truck 写 FACE_SURFACE + SHAPE_REPRESENTATION、
//! 交线写不出；这里写 ADVANCED_FACE + ADVANCED_BREP_SHAPE_REPRESENTATION（自己定的：读的软件支持面最广）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const model = @import("../model/root.zig");
const base = geom.base;
const Curve = geom.Curve;
const Surface = geom.Surface;
const Model = model.Model;
const Solid = topo.Solid;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const Vec4 = @Vector(4, f64);
const BSpline3 = geom.BSplineCurve(Vec3);
const BSplineSurf3 = geom.BSplineSurface(Vec3);
const KnotVec = geom.knot.KnotVec;

pub const Body = struct { name: []const u8, solid: *const Solid };

pub const Options = struct {
    /// 文件和产品的名字
    name: []const u8 = "part",
    /// FILE_NAME 的时间戳（ISO 8601），调用方给；空着也能读
    time_stamp: []const u8 = "",
    /// 拟合（交线、倒圆角面）的误差，文档单位（mm）
    tol: f64 = 1e-3,
};

/// 写一个零件（bodies 都放进同一个形状表示）；结果用 gpa 分配
pub fn write(gpa: Allocator, m: *const Model, bodies: []const Body, opt: Options) ![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var w: Writer = .{ .gpa = gpa, .a = arena.allocator(), .m = m, .tol = opt.tol, .data = .init(gpa) };
    defer w.data.deinit();
    defer w.vertices.deinit(gpa);
    defer w.edges.deinit(gpa);
    // 产品结构和单位
    const ac = try w.entity("APPLICATION_CONTEXT('core data for automotive mechanical design processes')", .{});
    _ = try w.entity("APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,#{d})", .{ac});
    const pc = try w.entity("PRODUCT_CONTEXT('',#{d},'mechanical')", .{ac});
    const p = try w.entity("PRODUCT({f},{f},'',(#{d}))", .{ str(opt.name), str(opt.name), pc });
    _ = try w.entity("PRODUCT_RELATED_PRODUCT_CATEGORY('part',$,(#{d}))", .{p});
    const pdf = try w.entity("PRODUCT_DEFINITION_FORMATION('','',#{d})", .{p});
    const pdc = try w.entity("PRODUCT_DEFINITION_CONTEXT('part definition',#{d},'design')", .{ac});
    const pd = try w.entity("PRODUCT_DEFINITION('design','',#{d},#{d})", .{ pdf, pdc });
    const pds = try w.entity("PRODUCT_DEFINITION_SHAPE('','',#{d})", .{pd});
    const len_unit = try w.entity("( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) )", .{});
    const angle_unit = try w.entity("( NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.) )", .{});
    const solid_angle_unit = try w.entity("( NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT() )", .{});
    const uncertainty = try w.entity("UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE({f}),#{d},'distance_accuracy_value','confusion accuracy')", .{ real(base.tolerance), len_unit });
    const ctx = try w.entity("( GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#{d})) GLOBAL_UNIT_ASSIGNED_CONTEXT((#{d},#{d},#{d})) REPRESENTATION_CONTEXT('Context #1','3D Context with UNIT and UNCERTAINTY') )", .{ uncertainty, len_unit, angle_unit, solid_angle_unit });
    // 形状：原点坐标系 + 每个体的每个壳一个 MANIFOLD_SOLID_BREP
    var items: std.ArrayList(usize) = .empty;
    try items.append(w.a, try w.axis2(.{ 0, 0, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 0 }));
    for (bodies) |b| for (b.solid.shells.items) |sh| {
        var faces: std.ArrayList(usize) = .empty;
        for (sh.items) |f| try faces.append(w.a, try w.face(f));
        const shell = try w.entity("CLOSED_SHELL('',{f})", .{ids(faces.items)});
        try items.append(w.a, try w.entity("MANIFOLD_SOLID_BREP({f},#{d})", .{ str(b.name), shell }));
    };
    const sr = try w.entity("ADVANCED_BREP_SHAPE_REPRESENTATION({f},{f},#{d})", .{ str(opt.name), ids(items.items), ctx });
    _ = try w.entity("SHAPE_DEFINITION_REPRESENTATION(#{d},#{d})", .{ pds, sr });
    // 文件
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const o = &out.writer;
    try o.writeAll("ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION(('zig-world mech'),'2;1');\n");
    try o.print("FILE_NAME({f},{f},(''),(''),'zig-world','zig-world','');\n", .{ str(opt.name), str(opt.time_stamp) });
    try o.writeAll("FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));\nENDSEC;\nDATA;\n");
    try o.writeAll(w.data.written());
    try o.writeAll("ENDSEC;\nEND-ISO-10303-21;\n");
    return out.toOwnedSlice();
}

const Writer = struct {
    gpa: Allocator,
    /// 临时的（列表、拟合的曲线）
    a: Allocator,
    m: *const Model,
    tol: f64,
    data: std.Io.Writer.Allocating,
    next: usize = 1,
    vertices: std.AutoHashMapUnmanaged(u64, usize) = .empty,
    edges: std.AutoHashMapUnmanaged(u64, usize) = .empty,

    /// 写一行实体，返回它的编号
    fn entity(w: *Writer, comptime fmt: []const u8, args: anytype) !usize {
        const id = w.next;
        w.next += 1;
        try w.data.writer.print("#{d}=" ++ fmt ++ ";\n", .{id} ++ args);
        return id;
    }

    fn point(w: *Writer, p: Vec3) !usize {
        return w.entity("CARTESIAN_POINT('',({f},{f},{f}))", .{ real(p[0]), real(p[1]), real(p[2]) });
    }

    fn direction(w: *Writer, d: Vec3) !usize {
        const n = math.normalize(d);
        return w.entity("DIRECTION('',({f},{f},{f}))", .{ real(n[0]), real(n[1]), real(n[2]) });
    }

    fn axis2(w: *Writer, origin: Vec3, z: Vec3, x: Vec3) !usize {
        const o = try w.point(origin);
        const zd = try w.direction(z);
        const xd = try w.direction(x);
        return w.entity("AXIS2_PLACEMENT_3D('',#{d},#{d},#{d})", .{ o, zd, xd });
    }

    fn points(w: *Writer, pts: []const Vec3) ![]usize {
        const out = try w.a.alloc(usize, pts.len);
        for (pts, out) |p, *o| o.* = try w.point(p);
        return out;
    }

    // ─── 曲线 ───

    fn curve(w: *Writer, c: *const Curve) !usize {
        return switch (c.*) {
            .line => |l| blk: {
                const p0 = try w.point(l.p0);
                const d = l.p1 - l.p0;
                const dir = try w.direction(d);
                const v = try w.entity("VECTOR('',#{d},{f})", .{ dir, real(math.length(d)) });
                break :blk w.entity("LINE('',#{d},#{d})", .{ p0, v });
            },
            .bspline => |*b| w.bsplineCurve(b),
            .nurbs => |*n| w.rationalCurve(n),
            .polyline, .intersection, .pcurve => blk: {
                var fitted = try w.fitCurve(c);
                defer fitted.deinit(w.gpa);
                break :blk w.bsplineCurve(&fitted);
            },
        };
    }

    /// 没有对应 STEP 实体的曲线拟合成三次 B 样条。STEP 的边只看几何、不看参数，所以重新参数化：
    /// 在采样点（交线的引导折线顶点和中点，别的取粗细分和中点）上按弦长参数做均匀节点的最小二乘，
    /// 跨数从 1 起翻倍到采样点的误差都在 tol 以内，两端控制点钉在端点上；不收敛就退到分段 Hermite（下面的 hermiteFit）。
    /// （先后试过：库里的 cubicApproximation 还查导数误差，对交线常常不收敛；退到折线时圆孔是内接多边形；
    /// 按原参数的 Hermite 在引导折线的每个顶点处参数化有折角，base_plate 的交线一条几百个点：都实际碰到）
    fn fitCurve(w: *Writer, c: *const Curve) !BSpline3 {
        const r = c.range();
        var starts = try w.startParams(c);
        // 采样：起点和中点
        var ts: std.ArrayList(f64) = .empty;
        for (starts.items[0 .. starts.items.len - 1], starts.items[1..]) |t0, t1| try ts.appendSlice(w.a, &.{ t0, (t0 + t1) / 2 });
        try ts.append(w.a, r[1]);
        const n = ts.items.len;
        const pts = try w.a.alloc(Vec3, n);
        for (ts.items, pts) |t, *p| p.* = c.subs(t);
        const s = try w.a.alloc(f64, n);
        s[0] = 0;
        for (1..n) |k| s[k] = s[k - 1] + math.length(pts[k] - pts[k - 1]);
        const total = s[n - 1];
        if (total > 0) {
            for (s) |*x| x.* /= total;
            var spans: usize = 1;
            while (spans + 3 <= n / 2) : (spans *= 2) {
                var kv = try KnotVec.uniform(w.gpa, 3, spans);
                var b = BSpline3.leastSquare(w.gpa, kv, 3, s, pts) catch |e| switch (e) {
                    error.OutOfMemory => return e,
                    else => {
                        kv = undefined;
                        continue;
                    },
                };
                const cp = b.points();
                cp[0] = pts[0];
                cp[cp.len - 1] = pts[n - 1];
                const ok = for (s, pts) |x, p| {
                    if (base.dist2(b.subs(x), p) > w.tol * w.tol) break false;
                } else true;
                if (ok) return b;
                b.deinit(w.gpa);
            }
        }
        return w.hermiteFit(c);
    }

    /// 分段的起点：折线、引导曲线是折线的交线（布尔的结果）取折线的顶点（那些点精确在交线上），
    /// 别的（倒圆角的接触线、截面线：短而光滑）均匀取 16 段。不按弦高细分：截面线是侧面和倒圆角面的交线，
    /// 每求一个点都要在倒圆角面上双投影，细分几千次，「铁砧」导出 30 秒（实际碰到）
    fn startParams(w: *Writer, c: *const Curve) !std.ArrayList(f64) {
        const r = c.range();
        var starts: std.ArrayList(f64) = .empty;
        const polyline = c.* == .polyline or (c.* == .intersection and c.intersection.leader == .polyline);
        if (polyline) {
            try starts.append(w.a, r[0]);
            var k = @ceil(r[0] + 1e-9);
            while (k < r[1] - 1e-9) : (k += 1) try starts.append(w.a, k);
            try starts.append(w.a, r[1]);
        } else for (0..17) |k| try starts.append(w.a, r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(k)) / 16);
        return starts;
    }

    /// 按曲线原参数的分段 Hermite：每段两端用曲线自己的导数，在 1/4、1/2、3/4 处和原曲线比，超过 tol 就把这一段对分
    /// （最多 20 层，折角也能收缩到）；局部的，不用解方程组，点多但一定收敛
    fn hermiteFit(w: *Writer, c: *const Curve) !BSpline3 {
        const r = c.range();
        const starts = try w.startParams(c);
        var knots: std.ArrayList(f64) = .empty;
        var cps: std.ArrayList(Vec3) = .empty;
        try knots.appendNTimes(w.a, r[0], 4);
        try cps.append(w.a, c.subs(r[0]));
        const t = starts.items;
        for (t[0 .. t.len - 1], t[1..]) |t0, t1| try w.hermite(c, t0, t1, 0, &knots, &cps);
        // 最后一个内部节点（三重）换成终点的四重
        knots.items[knots.items.len - 3 ..][0..3].* = @splat(r[1]);
        try knots.append(w.a, r[1]);
        return BSpline3.fromSlices(w.gpa, knots.items, cps.items);
    }

    /// [t0, t1] 一段：够准就追加三个控制点和三重节点 t1，否则对分
    fn hermite(w: *Writer, c: *const Curve, t0: f64, t1: f64, depth: usize, knots: *std.ArrayList(f64), cps: *std.ArrayList(Vec3)) !void {
        const h = t1 - t0;
        const p0 = c.subs(t0);
        const p3 = c.subs(t1);
        const p1 = p0 + base.mulS(c.der(t0), h / 3);
        const p2 = p3 - base.mulS(c.der(t1), h / 3);
        const ok = depth >= 20 or for ([_]f64{ 0.25, 0.5, 0.75 }) |s| {
            const q = 1 - s;
            const b = base.mulS(p0, q * q * q) + base.mulS(p1, 3 * q * q * s) + base.mulS(p2, 3 * q * s * s) + base.mulS(p3, s * s * s);
            if (base.dist2(b, c.subs(t0 + h * s)) > w.tol * w.tol) break false;
        } else true;
        if (!ok) {
            const tm = (t0 + t1) / 2;
            try w.hermite(c, t0, tm, depth + 1, knots, cps);
            return w.hermite(c, tm, t1, depth + 1, knots, cps);
        }
        try cps.appendSlice(w.a, &.{ p1, p2, p3 });
        try knots.appendNTimes(w.a, t1, 3);
    }

    fn knotLists(w: *Writer, kv: *const KnotVec) !struct { knots: []f64, mults: []usize } {
        const sm = try kv.toSingleMulti(w.a);
        return .{ .knots = sm.knots, .mults = sm.mults };
    }

    fn bsplineCurve(w: *Writer, b: *const BSpline3) !usize {
        const cp = try w.points(b.points());
        const k = try w.knotLists(b.knotVec());
        return w.entity("B_SPLINE_CURVE_WITH_KNOTS('',{d},{f},.UNSPECIFIED.,.F.,.F.,{f},{f},.UNSPECIFIED.)", .{ b.degree(), ids(cp), ints(k.mults), reals(k.knots) });
    }

    fn rationalCurve(w: *Writer, n: *const geom.geometry.Nurbs) !usize {
        const h = n.bsp.points();
        const pts = try w.a.alloc(Vec3, h.len);
        const ws = try w.a.alloc(f64, h.len);
        for (h, pts, ws) |x, *p, *wt| {
            p.* = base.toPoint(x);
            wt.* = x[3];
        }
        const cp = try w.points(pts);
        const k = try w.knotLists(n.bsp.knotVec());
        return w.entity("( BOUNDED_CURVE() B_SPLINE_CURVE({d},{f},.UNSPECIFIED.,.F.,.F.) B_SPLINE_CURVE_WITH_KNOTS({f},{f},.UNSPECIFIED.) CURVE() GEOMETRIC_REPRESENTATION_ITEM() RATIONAL_B_SPLINE_CURVE({f}) REPRESENTATION_ITEM('') )", .{ n.bsp.degree(), ids(cp), ints(k.mults), reals(k.knots), reals(ws) });
    }

    // ─── 曲面：返回编号和 same_sense（写出的曲面法向和这边的曲面法向同向） ───

    const Written = struct { id: usize, same_sense: bool };

    fn surface(w: *Writer, s: *const Surface) !Written {
        switch (s.*) {
            .plane => |p| {
                const n = p.unitNormal();
                const x = math.normalize(p.uAxis());
                const ax = try w.axis2(p.o, n, x);
                return .{ .id = try w.entity("PLANE('',#{d})", .{ax}), .same_sense = true };
            },
            .bspline => |*b| return .{ .id = try w.bsplineSurface(b), .same_sense = true },
            .nurbs => |*n| return .{ .id = try w.rationalSurface(n), .same_sense = true },
            .revolved => |*r| return w.revolution(s, r),
            .fillet => {
                var fitted = try w.fitSurface(s);
                defer fitted.deinit(w.gpa);
                return .{ .id = try w.bsplineSurface(&fitted), .same_sense = true };
            },
        }
    }

    fn bsplineSurface(w: *Writer, b: *const BSplineSurf3) !usize {
        const cps = try w.grid(Vec3, b, struct {
            fn f(x: Vec3) Vec3 {
                return x;
            }
        }.f);
        const ku = try w.knotLists(&b.knot_vecs[0]);
        const kv = try w.knotLists(&b.knot_vecs[1]);
        return w.entity("B_SPLINE_SURFACE_WITH_KNOTS('',{d},{d},{f},.UNSPECIFIED.,.F.,.F.,.F.,{f},{f},{f},{f},.UNSPECIFIED.)", .{ b.udegree(), b.vdegree(), idGrid(cps), ints(ku.mults), ints(kv.mults), reals(ku.knots), reals(kv.knots) });
    }

    fn rationalSurface(w: *Writer, n: *const geom.geometry.NurbsSurf) !usize {
        const b = &n.bsp;
        const cps = try w.grid(Vec4, b, struct {
            fn f(x: Vec4) Vec3 {
                return base.toPoint(x);
            }
        }.f);
        const weights = try w.a.alloc([]f64, b.n0());
        for (weights, 0..) |*row, i| {
            const r = b.row(i);
            row.* = try w.a.alloc(f64, r.len);
            for (r, row.*) |x, *wt| wt.* = x[3];
        }
        const ku = try w.knotLists(&b.knot_vecs[0]);
        const kv = try w.knotLists(&b.knot_vecs[1]);
        return w.entity("( BOUNDED_SURFACE() B_SPLINE_SURFACE({d},{d},{f},.UNSPECIFIED.,.F.,.F.,.F.) B_SPLINE_SURFACE_WITH_KNOTS({f},{f},{f},{f},.UNSPECIFIED.) GEOMETRIC_REPRESENTATION_ITEM() RATIONAL_B_SPLINE_SURFACE({f}) REPRESENTATION_ITEM('') SURFACE() )", .{ b.udegree(), b.vdegree(), idGrid(cps), ints(ku.mults), ints(kv.mults), reals(ku.knots), reals(kv.knots), realGrid(weights) });
    }

    /// 控制点按行（i 对应 u）写成点，返回编号的二维表
    fn grid(w: *Writer, comptime P: type, b: *const geom.BSplineSurface(P), comptime map: anytype) ![]const []const usize {
        const out = try w.a.alloc([]const usize, b.n0());
        for (out, 0..) |*row, i| {
            const r = b.row(i);
            const pts = try w.a.alloc(Vec3, r.len);
            for (r, pts) |x, *q| q.* = map(x);
            row.* = try w.points(pts);
        }
        return out;
    }

    /// 旋转面：SURFACE_OF_REVOLUTION（母线是变换后的曲线，轴也变换）；STEP 里 u 是转角、v 是母线参数，
    /// 法向 = (轴 × (点 - 轴上的点)) × 母线切向，和这边的法向比出 same_sense
    fn revolution(w: *Writer, s: *const Surface, r: *const geom.geometry.RevolvedSurf) !Written {
        const t = r.transform;
        var profile = try r.entity.curve.clone(w.gpa);
        defer profile.deinit(w.gpa);
        profile.transformBy(t);
        const origin = t.mulPoint(r.entity.origin());
        const axis = math.normalize(t.mulVec(r.entity.axis()));
        const pc = try w.curve(&profile);
        const o = try w.point(origin);
        const d = try w.direction(axis);
        const ax1 = try w.entity("AXIS1_PLACEMENT('',#{d},#{d})", .{ o, d });
        const id = try w.entity("SURFACE_OF_REVOLUTION('',#{d},#{d})", .{ pc, ax1 });
        // 在母线上转角 0 处比法向（找一个不在轴上的点）
        const cr = r.entity.curve.range();
        const same = for ([_]f64{ 0.5, 0.3, 0.7, 0.1, 0.9 }) |k| {
            const tt = cr[0] + (cr[1] - cr[0]) * k;
            const uv: [2]f64 = if (r.orientation) .{ tt, 0 } else .{ 0, tt };
            const p = s.subs(uv[0], uv[1]);
            const rr = math.cross(axis, p - origin);
            if (math.length(rr) < 1e-9) continue;
            const n_step = math.cross(rr, t.mulVec(r.entity.curve.der(tt)));
            break @reduce(.Add, n_step * s.normal(uv[0], uv[1])) > 0;
        } else true;
        return .{ .id = id, .same_sense = same };
    }

    /// 没有对应 STEP 实体的曲面（倒圆角面）在参数网格上插值成三次 B 样条曲面（参数化和原曲面一致：法向同向）。
    /// 从 5 × 5 的网格开始，在每个格子中心和两条边的中点查误差，超过 tol 的格子所在的 u / v 区间各加一个中点，
    /// 最多 10 轮。（按 tol 直接细分的网格要几百乘几百，「铁砧」导出 116 MB、几百秒：实际碰到）
    fn fitSurface(w: *Writer, s: *const Surface) !BSplineSurf3 {
        const r = s.range();
        var us: std.ArrayList(f64) = .empty;
        var vs: std.ArrayList(f64) = .empty;
        for (0..5) |k| {
            const f = @as(f64, @floatFromInt(k)) / 4;
            try us.append(w.a, r[0][0] + (r[0][1] - r[0][0]) * f);
            try vs.append(w.a, r[1][0] + (r[1][1] - r[1][0]) * f);
        }
        var round: usize = 0;
        while (true) : (round += 1) {
            const nu = us.items.len;
            const nv = vs.items.len;
            const pts = try w.a.alloc(Vec3, nu * nv);
            for (us.items, 0..) |u, i| for (vs.items, 0..) |v, j| {
                pts[i * nv + j] = s.subs(u, v);
            };
            var b = try interpolateGrid(w.gpa, w.a, us.items, vs.items, pts);
            if (round == 10) return b;
            const bad_u = try w.a.alloc(bool, nu - 1);
            const bad_v = try w.a.alloc(bool, nv - 1);
            @memset(bad_u, false);
            @memset(bad_v, false);
            var any = false;
            for (0..nu - 1) |i| for (0..nv - 1) |j| {
                const um = (us.items[i] + us.items[i + 1]) / 2;
                const vm = (vs.items[j] + vs.items[j + 1]) / 2;
                for ([_][2]f64{ .{ um, vm }, .{ um, vs.items[j] }, .{ us.items[i], vm } }, 0..) |q, k| {
                    if (base.dist2(b.subs(q[0], q[1]), s.subs(q[0], q[1])) > w.tol * w.tol) {
                        // 中心超差两个方向都加，边的中点超差只加那个方向
                        if (k != 2) bad_u[i] = true;
                        if (k != 1) bad_v[j] = true;
                        any = true;
                    }
                }
            };
            if (!any) return b;
            b.deinit(w.gpa);
            us = try refined(w.a, us.items, bad_u);
            vs = try refined(w.a, vs.items, bad_v);
        }
    }

    // ─── 拓扑 ───

    fn vertex(w: *Writer, v: topo.VertexId) !usize {
        if (w.vertices.get(topo.key(v))) |id| return id;
        const p = try w.point(w.m.point(v).*);
        const id = try w.entity("VERTEX_POINT('',#{d})", .{p});
        try w.vertices.put(w.gpa, topo.key(v), id);
        return id;
    }

    /// 边（绝对方向）：曲线的参数方向就是边的方向
    fn edge(w: *Writer, e: topo.Edge) !usize {
        if (w.edges.get(topo.key(e.id))) |id| return id;
        const abs: topo.Edge = .{ .id = e.id };
        const ends = w.m.ends(abs);
        const v0 = try w.vertex(ends[0]);
        const v1 = try w.vertex(ends[1]);
        const c = try w.curve(w.m.curve(abs));
        const id = try w.entity("EDGE_CURVE('',#{d},#{d},#{d},.T.)", .{ v0, v1, c });
        try w.edges.put(w.gpa, topo.key(e.id), id);
        return id;
    }

    /// 面：边界按存储的绝对方向写（绕绝对曲面法向逆时针），反向的面 FACE_BOUND 的方向取反；
    /// 面的法向 = 写出的曲面法向（same_sense）或反过来
    fn face(w: *Writer, f: topo.Face) !usize {
        const s = try w.surface(w.m.surface(f));
        var bounds: std.ArrayList(usize) = .empty;
        for (w.m.absoluteBoundaries(f)) |wire| {
            var oes: std.ArrayList(usize) = .empty;
            for (wire.items) |e| {
                const ec = try w.edge(e);
                try oes.append(w.a, try w.entity("ORIENTED_EDGE('',*,*,#{d},{s})", .{ ec, flag(!e.reversed) }));
            }
            const loop = try w.entity("EDGE_LOOP('',{f})", .{ids(oes.items)});
            try bounds.append(w.a, try w.entity("FACE_BOUND('',#{d},{s})", .{ loop, flag(!f.reversed) }));
        }
        return w.entity("ADVANCED_FACE('',{f},#{d},{s})", .{ ids(bounds.items), s.id, flag(!f.reversed == s.same_sense) });
    }
};

/// 参数列表里标了 bad 的区间各加一个中点
fn refined(a: Allocator, params: []const f64, bad: []const bool) !std.ArrayList(f64) {
    var out: std.ArrayList(f64) = .empty;
    for (params[0 .. params.len - 1], params[1..], bad) |t0, t1, b| {
        try out.append(a, t0);
        if (b) try out.append(a, (t0 + t1) / 2);
    }
    try out.append(a, params[params.len - 1]);
    return out;
}

/// 平均法的节点（The NURBS Book 式 9.8）：夹紧的、内部节点是相邻 degree 个参数的平均
fn averagedKnots(a: Allocator, params: []const f64, degree: usize) ![]f64 {
    const n = params.len;
    const out = try a.alloc(f64, n + degree + 1);
    for (0..degree + 1) |i| {
        out[i] = params[0];
        out[n + i] = params[n - 1];
    }
    for (1..n - degree) |j| {
        var sum: f64 = 0;
        for (j..j + degree) |i| sum += params[i];
        out[j + degree] = sum / @as(f64, @floatFromInt(degree));
    }
    return out;
}

/// 网格点（pts[i * vs.len + j] 在 (us[i], vs[j])）的张量积插值：先沿 v 插每一行，再沿 u 插每一列
fn interpolateGrid(gpa: Allocator, a: Allocator, us: []const f64, vs: []const f64, pts: []const Vec3) !BSplineSurf3 {
    const nu = us.len;
    const nv = vs.len;
    const du = @min(3, nu - 1);
    const dv = @min(3, nv - 1);
    const ku = try averagedKnots(a, us, du);
    const kv = try averagedKnots(a, vs, dv);
    const solve = struct {
        fn of(al: Allocator, knots: []const f64, deg: usize, params: []const f64, rhs: []Vec3) !void {
            var k = try KnotVec.fromSlice(al, knots);
            defer k.deinit(al);
            const n = params.len;
            const mat = try al.alloc(f64, n * n);
            for (params, 0..) |t, r| (try k.basisFunctions(deg, 0, t)).toFull(mat[r * n ..][0..n]);
            if (!base.gaussSolve(Vec3, n, mat, rhs)) return error.GaussianEliminationFailure;
        }
    }.of;
    const cp = try a.dupe(Vec3, pts);
    // 沿 v：每一行（固定 u）
    for (0..nu) |i| try solve(a, kv, dv, vs, cp[i * nv ..][0..nv]);
    // 沿 u：每一列
    const col = try a.alloc(Vec3, nu);
    for (0..nv) |j| {
        for (0..nu) |i| col[i] = cp[i * nv + j];
        try solve(a, ku, du, us, col);
        for (0..nu) |i| cp[i * nv + j] = col[i];
    }
    const rows = try a.alloc([]const Vec3, nu);
    for (rows, 0..) |*r, i| r.* = cp[i * nv ..][0..nv];
    return BSplineSurf3.fromSlices(gpa, ku, kv, rows);
}

// ─── 格式 ───

/// STEP 的实数：一定带小数点（`1.`），很小的用科学计数
const Real = struct {
    v: f64,
    pub fn format(r: Real, wr: *std.Io.Writer) std.Io.Writer.Error!void {
        const v = if (@abs(r.v) < 1e-12) 0 else r.v;
        var buf: [64]u8 = undefined;
        const s = if (v != 0 and @abs(v) < 1e-3) std.mem.print(&buf, "{e}", .{v}) catch "0." else std.mem.print(&buf, "{d}", .{v}) catch "0.";
        if (std.mem.findAny(u8, s, ".eE") == null) {
            try wr.print("{s}.", .{s});
        } else if (std.mem.findScalar(u8, s, 'e')) |k| {
            // Zig 的 1e-5 写成 STEP 的 1.E-5
            if (std.mem.findScalar(u8, s[0..k], '.') == null) try wr.print("{s}.E{s}", .{ s[0..k], s[k + 1 ..] }) else try wr.print("{s}E{s}", .{ s[0..k], s[k + 1 ..] });
        } else try wr.writeAll(s);
    }
};
fn real(v: f64) Real {
    return .{ .v = v };
}

fn flag(b: bool) []const u8 {
    return if (b) ".T." else ".F.";
}

/// 列表 (#1,#2)
const Ids = struct {
    v: []const usize,
    pub fn format(x: Ids, wr: *std.Io.Writer) std.Io.Writer.Error!void {
        try wr.writeByte('(');
        for (x.v, 0..) |id, i| try wr.print("{s}#{d}", .{ if (i > 0) "," else "", id });
        try wr.writeByte(')');
    }
};
fn ids(v: []const usize) Ids {
    return .{ .v = v };
}

const IdGrid = struct {
    v: []const []const usize,
    pub fn format(x: IdGrid, wr: *std.Io.Writer) std.Io.Writer.Error!void {
        try wr.writeByte('(');
        for (x.v, 0..) |row, i| try wr.print("{s}{f}", .{ if (i > 0) "," else "", ids(row) });
        try wr.writeByte(')');
    }
};
fn idGrid(v: []const []const usize) IdGrid {
    return .{ .v = v };
}

const Ints = struct {
    v: []const usize,
    pub fn format(x: Ints, wr: *std.Io.Writer) std.Io.Writer.Error!void {
        try wr.writeByte('(');
        for (x.v, 0..) |n, i| try wr.print("{s}{d}", .{ if (i > 0) "," else "", n });
        try wr.writeByte(')');
    }
};
fn ints(v: []const usize) Ints {
    return .{ .v = v };
}

const Reals = struct {
    v: []const f64,
    pub fn format(x: Reals, wr: *std.Io.Writer) std.Io.Writer.Error!void {
        try wr.writeByte('(');
        for (x.v, 0..) |n, i| try wr.print("{s}{f}", .{ if (i > 0) "," else "", real(n) });
        try wr.writeByte(')');
    }
};
fn reals(v: []const f64) Reals {
    return .{ .v = v };
}

const RealGrid = struct {
    v: []const []const f64,
    pub fn format(x: RealGrid, wr: *std.Io.Writer) std.Io.Writer.Error!void {
        try wr.writeByte('(');
        for (x.v, 0..) |row, i| try wr.print("{s}{f}", .{ if (i > 0) "," else "", reals(row) });
        try wr.writeByte(')');
    }
};
fn realGrid(v: []const []f64) RealGrid {
    return .{ .v = @ptrCast(v) };
}

/// STEP 字符串：' 写两个、\ 写两个，非 ASCII 按 \X2\ + UTF-16 十六进制 + \X0\
const Str = struct {
    s: []const u8,
    pub fn format(x: Str, wr: *std.Io.Writer) std.Io.Writer.Error!void {
        try wr.writeByte('\'');
        var it: std.unicode.Utf8Iterator = .{ .bytes = x.s, .i = 0 };
        var wide = false;
        while (it.nextCodepoint()) |cp| {
            if (cp >= 0x20 and cp < 0x7f) {
                if (wide) try wr.writeAll("\\X0\\");
                wide = false;
                switch (cp) {
                    '\'' => try wr.writeAll("''"),
                    '\\' => try wr.writeAll("\\\\"),
                    else => try wr.writeByte(@intCast(cp)),
                }
                continue;
            }
            if (!wide) try wr.writeAll("\\X2\\");
            wide = true;
            var units: [2]u16 = undefined;
            const n: usize = if (cp >= 0x10000) blk: {
                const c = cp - 0x10000;
                units = .{ @intCast(0xD800 + (c >> 10)), @intCast(0xDC00 + (c & 0x3FF)) };
                break :blk 2;
            } else blk: {
                units[0] = @intCast(cp);
                break :blk 1;
            };
            for (units[0..n]) |u| try wr.print("{X:0>4}", .{u});
        }
        if (wide) try wr.writeAll("\\X0\\");
        try wr.writeByte('\'');
    }
};
fn str(s: []const u8) Str {
    return .{ .s = s };
}

// ─── 测试 ───

const testing = std.testing;

test "STEP 写出：长方体打孔再倒一条棱——实体、面、边、点的数目对，引用的编号都有定义，中文名编码成 \\X2\\" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var box = try model.primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 40, 20, 10 });
    defer box.deinit(gpa);
    var cyl = try model.primitive.cylinder(&m, .{ 20, 10, -1 }, .{ 0, 0, 1 }, 4, 12);
    defer cyl.deinit(gpa);
    var holed = try @import("../ops/boolean.zig").subtract(&m, &box, &cyl, 0.1);
    defer holed.deinit(gpa);
    var f = try @import("../ops/fillet.zig").filletEdge(&m, &holed, @import("../ops/fillet.zig").nearestEdge(&m, &holed, .{ 20, 20, 10 }).?, 3, 1e-3);
    defer f.deinit(gpa);
    // 旋转面（SURFACE_OF_REVOLUTION 的 same_sense 按法向算）
    var ball = try model.primitive.sphere(&m, .{ 80, 0, 0 }, 5);
    defer ball.deinit(gpa);
    var ring = try model.primitive.torus(&m, .{ 0, 60, 0 }, 8, 2);
    defer ring.deinit(gpa);
    const text = try write(gpa, &m, &.{ .{ .name = "块", .solid = &f }, .{ .name = "ball", .solid = &ball }, .{ .name = "ring", .solid = &ring } }, .{ .name = "测试件" });
    defer gpa.free(text);
    // 落一份给 OpenCascade 读回核对（不进仓库）
    const io = testing.io;
    std.Io.Dir.cwd().createDirPath(io, ".zig-cache/step") catch {};
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = ".zig-cache/step/mixed.step", .data = text }) catch {};
    try testing.expect(std.mem.startsWith(u8, text, "ISO-10303-21;"));
    try testing.expect(std.mem.endsWith(u8, text, "END-ISO-10303-21;\n"));
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, text, "MANIFOLD_SOLID_BREP("));
    try testing.expectEqual(f.shells.items[0].items.len + ball.shells.items[0].items.len + ring.shells.items[0].items.len, std.mem.count(u8, text, "ADVANCED_FACE("));
    try testing.expect(std.mem.find(u8, text, "SURFACE_OF_REVOLUTION(") != null);
    try testing.expect(std.mem.find(u8, text, "'\\X2\\5757\\X0\\'") != null); // 「块」
    // 每个 #n 引用都有 #n= 的定义
    var defined: std.AutoHashMapUnmanaged(usize, void) = .empty;
    defer defined.deinit(gpa);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| if (l.len > 1 and l[0] == '#') {
        const eq = std.mem.findScalar(u8, l, '=').?;
        try defined.put(gpa, try std.fmt.parseInt(usize, l[1..eq], 10), {});
    };
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, text, i, '#')) |k| : (i = k + 1) {
        var e = k + 1;
        while (e < text.len and std.ascii.isDigit(text[e])) e += 1;
        if (e == k + 1) continue;
        try testing.expect(defined.contains(try std.fmt.parseInt(usize, text[k + 1 .. e], 10)));
    }
}
