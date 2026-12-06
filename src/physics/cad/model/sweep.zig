//! 建模的底层：建模存储 `Model`（点是 Vec3d、曲线曲面是 geom 的联合）、几何转换（直线 / 圆弧 / 拉伸面 / 旋转面 /
//! 同伦面 → 联合）、带变换的拷贝（`Mapper`）、连接器和三种扫掠：
//! - sweep：变换一次、把前后两份连起来（点→边、边→面、环→壳、面→实体）；
//! - multi sweep：变换 n 次逐段连（不满一圈的旋转）；
//! - closed sweep：变换 n 次、最后一段连回起点（整圈旋转）；
//! - path sweep：每段各自的变换和连接器（沿草图路径：直线平移、圆弧旋转、样条按标架插值，自己加的）。
//!
//! 移植自 truck 94a2088 truck-modeling/src/{lib,sweep,multi_sweep,closed_sweep,mapped,topo_impls,geom_impls}.rs
//! 和 geometry.rs 的 ToSameGeometry（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Mat3x4d = math.Mat3x4d;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const base = geom.base;
const Curve = geom.Curve;
const Surface = geom.Surface;
const Vec3 = @Vector(3, f64);
const Vec4 = @Vector(4, f64);

/// 建模用的拓扑存储
pub const Model = topo.Store(Vec3, Curve, Surface);
pub const VertexId = topo.VertexId;
pub const Edge = topo.Edge;
pub const Face = topo.Face;
pub const Wire = topo.Wire;
pub const Shell = topo.Shell;
pub const Solid = topo.Solid;

pub const Error = topo.Error || geom.Error || error{
    /// 环不在一个平面上（贴平面）
    WireNotInOnePlane,
    /// 两个环的边数不同（环之间的同伦）
    NotSameNumberOfEdges,
    /// 交线之类没有精确表示的几何不支持这个操作
    Unsupported,
    /// 拼接曲线失败
    DisconnectedParameters,
    DisconnectedPoints,
};

// ─── 几何转换 ───

/// 线段
pub fn lineCurve(p: Vec3, q: Vec3) Curve {
    return .{ .line = .{ .p0 = p, .p1 = q } };
}

/// 从 point 开始、绕过 origin 的轴 axis（单位）转 angle 的圆弧（精确 NURBS）
pub fn arcCurve(gpa: Allocator, point: Vec3, origin0: Vec3, axis: Vec3, angle: f64) geom.Error!Curve {
    const origin = origin0 + base.mulS(axis, dot(axis, point - origin0));
    const diag = point - origin;
    var arc = try geom.UnitCircle(Vec3).arcToNurbs(gpa, 0, angle);
    // 单位圆的 x 轴 → diag，y 轴 → axis × diag，z 轴 → axis（半径就是 |diag|）
    const m: Mat3x4d = .{ .cols = .{ diag, math.cross(axis, diag), axis, origin } };
    arc.transformControlPoints(geom.geometry.HomogeneousMap{ .m = m });
    return .{ .nurbs = arc };
}

fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}

/// 曲线沿向量拉伸的曲面：线段 → 平面，B 样条 / NURBS → 和平移后的自己之间的直纹面
pub fn extrudedSurface(gpa: Allocator, c: *const Curve, v: Vec3) Error!Surface {
    return switch (c.*) {
        .line => |l| .{ .plane = geom.Plane.init(l.p0, l.p1, l.p0 + v) },
        .bspline => |*b| blk: {
            var moved = try b.clone(gpa);
            defer moved.deinit(gpa);
            moved.transformControlPoints(geom.geometry.PointMap{ .m = Mat3x4d.translation(v) });
            break :blk .{ .bspline = try geom.BSplineSurface(Vec3).homotopy(gpa, b, &moved) };
        },
        .nurbs => |*n| blk: {
            var moved = try n.bsp.clone(gpa);
            defer moved.deinit(gpa);
            moved.transformControlPoints(geom.geometry.HomogeneousMap{ .m = Mat3x4d.translation(v) });
            break :blk .{ .nurbs = .{ .bsp = try geom.BSplineSurface(Vec4).homotopy(gpa, &n.bsp, &moved) } };
        },
        .polyline, .intersection, .pcurve => error.Unsupported,
    };
}

/// 曲线绕轴旋转的曲面
pub fn revolvedSurface(gpa: Allocator, c: *const Curve, origin: Vec3, axis: Vec3) Allocator.Error!Surface {
    return .{ .revolved = geom.geometry.RevolvedSurf.init(geom.Revolved(Curve).init(try c.clone(gpa), origin, axis)) };
}

/// 两条曲线之间的直纹面（一律做成 NURBS 曲面）
pub fn homotopySurface(gpa: Allocator, c0: *const Curve, c1: *const Curve) Error!Surface {
    var a = try c0.liftUp(gpa);
    defer a.deinit(gpa);
    var b = try c1.liftUp(gpa);
    defer b.deinit(gpa);
    return .{ .nurbs = .{ .bsp = try geom.BSplineSurface(Vec4).homotopy(gpa, &a, &b) } };
}

// ─── 带变换的拷贝 ───

/// 把一组拓扑拷一份（新 id）、几何做仿射变换；同一次拷贝里共用的点 / 边 / 面还是共用的（truck 的 `Mapped`）
pub const Mapper = struct {
    m: *Model,
    transform: Mat3x4d,
    vertices: std.AutoHashMapUnmanaged(u64, VertexId) = .empty,
    edges: std.AutoHashMapUnmanaged(u64, topo.EdgeId) = .empty,
    faces: std.AutoHashMapUnmanaged(u64, topo.FaceId) = .empty,

    pub fn init(m: *Model, transform: Mat3x4d) Mapper {
        return .{ .m = m, .transform = transform };
    }

    pub fn deinit(mp: *Mapper) void {
        mp.vertices.deinit(mp.m.gpa);
        mp.edges.deinit(mp.m.gpa);
        mp.faces.deinit(mp.m.gpa);
    }

    pub fn vertex(mp: *Mapper, v: VertexId) Allocator.Error!VertexId {
        const r = try mp.vertices.getOrPut(mp.m.gpa, topo.key(v));
        if (!r.found_existing) r.value_ptr.* = try mp.m.addVertex(mp.transform.mulPoint(mp.m.point(v).*));
        return r.value_ptr.*;
    }

    pub fn edge(mp: *Mapper, e: Edge) Error!Edge {
        if (mp.edges.get(topo.key(e.id))) |id| return .{ .id = id, .reversed = e.reversed };
        const abs: Edge = .{ .id = e.id };
        const v0 = try mp.vertex(mp.m.front(abs));
        const v1 = try mp.vertex(mp.m.back(abs));
        var c = try mp.m.curve(abs).clone(mp.m.gpa);
        errdefer c.deinit(mp.m.gpa);
        c.transformBy(mp.transform);
        const ne = try mp.m.addEdgeUnchecked(v0, v1, c);
        try mp.edges.put(mp.m.gpa, topo.key(e.id), ne.id);
        return .{ .id = ne.id, .reversed = e.reversed };
    }

    /// 拷环（结果用 store.gpa）
    pub fn wire(mp: *Mapper, w: []const Edge) Error!Wire {
        var r: Wire = .empty;
        errdefer r.deinit(mp.m.gpa);
        try r.ensureTotalCapacity(mp.m.gpa, w.len);
        for (w) |e| r.appendAssumeCapacity(try mp.edge(e));
        return r;
    }

    pub fn face(mp: *Mapper, f: Face) Error!Face {
        if (mp.faces.get(topo.key(f.id))) |id| return .{ .id = id, .reversed = f.reversed };
        const gpa = mp.m.gpa;
        const abs = mp.m.absoluteBoundaries(f);
        var wires: std.ArrayList(Wire) = .empty;
        defer {
            for (wires.items) |*w| w.deinit(gpa);
            wires.deinit(gpa);
        }
        for (abs) |w| {
            var nw = try mp.wire(w.items);
            errdefer nw.deinit(gpa);
            try wires.append(gpa, nw);
        }
        const views = try gpa.alloc([]const Edge, wires.items.len);
        defer gpa.free(views);
        for (wires.items, views) |w, *v| v.* = w.items;
        var s = try mp.m.surface(f).clone(gpa);
        errdefer s.deinit(gpa);
        s.transformBy(mp.transform);
        const nf = try mp.m.addFaceUnchecked(views, s);
        mp.m.inheritTag(nf, f);
        try mp.faces.put(gpa, topo.key(f.id), nf.id);
        return .{ .id = nf.id, .reversed = f.reversed };
    }

    pub fn shell(mp: *Mapper, sh: []const Face) Error!Shell {
        var r: Shell = .empty;
        errdefer r.deinit(mp.m.gpa);
        for (sh) |f| try r.append(mp.m.gpa, try mp.face(f));
        return r;
    }

    pub fn solid(mp: *Mapper, s: *const Solid) Error!Solid {
        var r: Solid = .{};
        errdefer r.deinit(mp.m.gpa);
        for (s.shells.items) |sh| {
            var ns = try mp.shell(sh.items);
            errdefer ns.deinit(mp.m.gpa);
            try r.shells.append(mp.m.gpa, ns);
        }
        return r;
    }
};

// ─── 连接器：点对 → 曲线、曲线对 → 曲面 ───

/// 平移扫掠：点连成线段，曲线拉伸成曲面
pub const Translation = struct {
    vector: Vec3,
    pub fn connectPoints(c: Translation, gpa: Allocator, p: Vec3, q: Vec3) Error!Curve {
        _ = c;
        _ = gpa;
        return lineCurve(p, q);
    }
    pub fn connectCurves(c: Translation, gpa: Allocator, c0: *const Curve, c1: *const Curve) Error!Surface {
        _ = c1;
        return extrudedSurface(gpa, c0, c.vector);
    }
};

/// 旋转扫掠：点连成圆弧（每段转 angle），曲线旋转成曲面
pub const Rotation = struct {
    origin: Vec3,
    axis: Vec3,
    angle: f64,
    pub fn connectPoints(r: Rotation, gpa: Allocator, p: Vec3, q: Vec3) Error!Curve {
        _ = q;
        return arcCurve(gpa, p, r.origin, r.axis, r.angle);
    }
    pub fn connectCurves(r: Rotation, gpa: Allocator, c0: *const Curve, c1: *const Curve) Error!Surface {
        _ = c1;
        return revolvedSurface(gpa, c0, r.origin, r.axis);
    }
};

/// 螺旋扫掠（弹簧、螺纹）：绕过 origin 的轴 axis（单位）转 angle、同时沿轴走 advance（一整段，可以好几圈）。
/// 螺旋线没有有理表示，这里在 v 向用三次 B 样条插值（夹紧的均匀节点、在 Greville 横坐标处取 samples 个样点）：
/// - 点连成的曲线：插值这个点在各样点处的刚体变换；
/// - 曲线的扫掠面：u 向就是曲线自己（有理的照旧），v 向把它的齐次控制点按同样的样点插值。
/// 刚体变换保持权重，v = 0 / 1 处正好是曲线和变换后的曲线，u 端点（权重 1）的等参线就是点连成的曲线，
/// 所以拓扑和几何严格一致；只有螺旋本身是近似的（每圈 32 个样点时差半径的 5e-6，测过）。自己定的做法：
/// truck 没有沿路径扫掠；通用的路径扫掠要带标架的曲面类型，弹簧和螺纹的路径是螺旋线，整段就是一个刚体变换。
pub const Screw = struct {
    origin: Vec3,
    axis: Vec3,
    angle: f64,
    advance: f64,
    samples: usize,

    /// 每圈几个样点（至少 4 个）
    pub fn init(origin: Vec3, axis: Vec3, angle: f64, advance: f64, per_turn: usize) Screw {
        const turns = @abs(angle) / std.math.tau;
        const n: usize = @intFromFloat(@ceil(turns * @as(f64, @floatFromInt(per_turn))));
        return .{ .origin = origin, .axis = axis, .angle = angle, .advance = advance, .samples = @max(4, n + 1) };
    }

    /// 走到比例 f（0–1）时的刚体变换
    pub fn transform(s: Screw, f: f64) Mat3x4d {
        return Mat3x4d.translation(s.origin + base.mulS(s.axis, s.advance * f)).mul(Mat3x4d.rotation(s.axis, s.angle * f)).mul(Mat3x4d.translation(-s.origin));
    }

    pub fn connectPoints(s: Screw, gpa: Allocator, p: Vec3, q: Vec3) Error!Curve {
        _ = q;
        return sampledCurve(s, gpa, p);
    }

    pub fn connectCurves(s: Screw, gpa: Allocator, c0: *const Curve, c1: *const Curve) Error!Surface {
        _ = c1;
        return sampledSurface(s, gpa, c0);
    }
};

/// 沿平面曲线扫掠（路径里的样条段）：截面跟着曲线走，绕平面法向 normal 转过切向转过的角度。
/// 平面曲线的旋转最小标架就是（切向、法向 × 切向、法向），变换是刚体的，按样点插值（做法同 Screw）。
/// curve 由调用方管（要活到扫掠做完）
pub const AlongCurve = struct {
    curve: *const Curve,
    normal: Vec3,
    samples: usize,

    /// 累计转角用的子步数（切向转过半圈以上也连续）
    const steps = 64;

    pub fn transform(s: AlongCurve, f: f64) Mat3x4d {
        const r = s.curve.range();
        const t1 = r[0] + (r[1] - r[0]) * f;
        const p0 = s.curve.subs(r[0]);
        var angle: f64 = 0;
        var prev = s.curve.der(r[0]);
        for (1..steps + 1) |k| {
            const d = s.curve.der(r[0] + (t1 - r[0]) * @as(f64, @floatFromInt(k)) / steps);
            angle += std.math.atan2(math.dot(s.normal, math.cross(prev, d)), math.dot(prev, d));
            prev = d;
        }
        return Mat3x4d.translation(s.curve.subs(t1)).mul(Mat3x4d.rotation(s.normal, angle)).mul(Mat3x4d.translation(-p0));
    }

    pub fn connectPoints(s: AlongCurve, gpa: Allocator, p: Vec3, q: Vec3) Error!Curve {
        _ = q;
        return sampledCurve(s, gpa, p);
    }

    pub fn connectCurves(s: AlongCurve, gpa: Allocator, c0: *const Curve, c1: *const Curve) Error!Surface {
        _ = c1;
        return sampledSurface(s, gpa, c0);
    }
};

// ─── 按样点插值的连接器共用：conn 有 samples 和 transform(f)（f 从 0 到 1）───

fn sampledKnots(gpa: Allocator, n: usize) Allocator.Error!geom.KnotVec {
    return geom.KnotVec.uniform(gpa, 3, n - 3);
}

/// 样点的参数：Greville 横坐标（满足 Schoenberg–Whitney，插值的方程组好解）
fn sampledParams(gpa: Allocator, kv: *const geom.KnotVec, n: usize) Allocator.Error![]f64 {
    const t = try gpa.alloc(f64, n);
    const k = kv.items();
    for (t, 0..) |*x, i| x.* = (k[i + 1] + k[i + 2] + k[i + 3]) / 3;
    return t;
}

/// 点 p 在各样点处变换后插值成的曲线
fn sampledCurve(conn: anytype, gpa: Allocator, p: Vec3) Error!Curve {
    var kv = try sampledKnots(gpa, conn.samples);
    errdefer kv.deinit(gpa);
    const t = try sampledParams(gpa, &kv, conn.samples);
    defer gpa.free(t);
    const pts = try gpa.alloc(Vec3, conn.samples);
    defer gpa.free(pts);
    for (pts, t) |*x, f| x.* = conn.transform(f).mulPoint(p);
    return .{ .bspline = try geom.BSplineCurve(Vec3).interpolate(gpa, kv, t, pts) };
}

/// 曲线 c0 的扫掠面：u 向是曲线自己，v 向把它的齐次控制点按样点插值
fn sampledSurface(conn: anytype, gpa: Allocator, c0: *const Curve) Error!Surface {
    const n = conn.samples;
    var lc = try c0.liftUp(gpa);
    defer lc.deinit(gpa);
    var kv = try sampledKnots(gpa, n);
    defer kv.deinit(gpa);
    const t = try sampledParams(gpa, &kv, n);
    defer gpa.free(t);
    // 各样点的变换只算一次（AlongCurve 的变换要积分转角）
    const ms = try gpa.alloc(Mat3x4d, n);
    defer gpa.free(ms);
    for (ms, t) |*x, f| x.* = conn.transform(f);
    const pts = try gpa.alloc(Vec4, n);
    defer gpa.free(pts);
    var grid: std.ArrayList(Vec4) = .empty;
    errdefer grid.deinit(gpa);
    try grid.ensureTotalCapacity(gpa, lc.control_points.items.len * n);
    // 每个 u 向的控制点一行：它在各样点处变换后的齐次坐标插值成 v 向的控制点
    for (lc.control_points.items) |cp| {
        for (pts, ms) |*x, mm| x.* = (geom.geometry.HomogeneousMap{ .m = mm }).map(cp);
        var row = try geom.BSplineCurve(Vec4).interpolate(gpa, try kv.clone(gpa), t, pts);
        defer row.deinit(gpa);
        grid.appendSliceAssumeCapacity(row.control_points.items);
    }
    const ku = try lc.knot_vec.clone(gpa);
    return .{ .nurbs = .{ .bsp = try geom.BSplineSurface(Vec4).init(.{ ku, try kv.clone(gpa) }, grid, n) } };
}

/// 路径扫掠的一段：直线是平移、圆弧是旋转（都是精确的拉伸面 / 旋转面），样条沿曲线插值（AlongCurve）
pub const PathStep = union(enum) {
    line: Translation,
    arc: Rotation,
    curve: AlongCurve,

    /// 这一段从头到尾的刚体变换
    pub fn transform(s: PathStep) Mat3x4d {
        return switch (s) {
            .line => |l| Mat3x4d.translation(l.vector),
            .arc => |r| Mat3x4d.translation(r.origin).mul(Mat3x4d.rotation(r.axis, r.angle)).mul(Mat3x4d.translation(-r.origin)),
            .curve => |c| c.transform(1),
        };
    }
    pub fn connectPoints(s: PathStep, gpa: Allocator, p: Vec3, q: Vec3) Error!Curve {
        return switch (s) {
            inline else => |c| c.connectPoints(gpa, p, q),
        };
    }
    pub fn connectCurves(s: PathStep, gpa: Allocator, c0: *const Curve, c1: *const Curve) Error!Surface {
        return switch (s) {
            inline else => |c| c.connectCurves(gpa, c0, c1),
        };
    }
};

// ─── 连接两份拓扑 ───

fn connectVertices(m: *Model, v0: VertexId, v1: VertexId, conn: anytype) Error!Edge {
    var c = try conn.connectPoints(m.gpa, m.point(v0).*, m.point(v1).*);
    errdefer c.deinit(m.gpa);
    return m.addEdgeUnchecked(v0, v1, c);
}

/// 两条对应的边之间连一个面；端点之间的边放进 vemap 重复用（相邻的面共用）。
/// 反向的 e0 先当正向建面再反过来（曲面始终是按曲线的绝对方向生成的）
fn connectEdges(m: *Model, e0: Edge, e1: Edge, conn: anytype, vemap: ?*std.AutoHashMapUnmanaged(u64, Edge)) Error!Face {
    const gpa = m.gpa;
    const e2 = try getOrConnect(m, m.front(e0), m.front(e1), conn, vemap);
    const e3 = try getOrConnect(m, m.back(e0), m.back(e1), conn, vemap);
    var s = try conn.connectCurves(gpa, m.curve(e0), m.curve(e1));
    errdefer s.deinit(gpa);
    // 正向：[e0, e3, -e1, -e2]；e0 反向时边界取 [e2, e1, -e3, -e0]（也是闭合的），建好再把面反过来（同 truck）
    const abs: [4]Edge = if (!e0.reversed) .{ e0, e3, e1.inverse(), e2.inverse() } else .{ e2, e1, e3.inverse(), e0.inverse() };
    const f = try m.addFaceUnchecked(&.{&abs}, s);
    return if (e0.reversed) f.inverse() else f;
}

fn getOrConnect(m: *Model, v0: VertexId, v1: VertexId, conn: anytype, vemap: ?*std.AutoHashMapUnmanaged(u64, Edge)) Error!Edge {
    if (vemap) |map| {
        if (map.get(topo.key(v0))) |e| return e;
        const e = try connectVertices(m, v0, v1, conn);
        try map.put(m.gpa, topo.key(v0), e);
        return e;
    }
    return connectVertices(m, v0, v1, conn);
}

/// 两串对应的边之间连一串面（连线共用），接在 out 后面
fn connectWires(m: *Model, w0: []const Edge, w1: []const Edge, conn: anytype, out: *Shell) Error!void {
    var vemap: std.AutoHashMapUnmanaged(u64, Edge) = .empty;
    defer vemap.deinit(m.gpa);
    for (w0, w1) |e0, e1| try out.append(m.gpa, try connectEdges(m, e0, e1, conn, &vemap));
}

/// 面的所有有向边（按面的朝向）排成一串
fn faceEdgeList(m: *Model, f: Face) Allocator.Error!Wire {
    var r: Wire = .empty;
    errdefer r.deinit(m.gpa);
    var it = m.faceEdges(f);
    while (it.next()) |e| try r.append(m.gpa, e);
    return r;
}

// ─── sweep：变换一次、连起来 ───

/// 点 → 边
pub fn sweepVertex(m: *Model, v: VertexId, t: Mat3x4d, conn: anytype) Error!Edge {
    const nv = try m.addVertex(t.mulPoint(m.point(v).*));
    return connectVertices(m, v, nv, conn);
}

/// 边 → 面
pub fn sweepEdge(m: *Model, e: Edge, t: Mat3x4d, conn: anytype) Error!Face {
    var mp = Mapper.init(m, t);
    defer mp.deinit();
    const ne = try mp.edge(e);
    return connectEdges(m, e, ne, conn, null);
}

/// 环 → 壳
pub fn sweepWire(m: *Model, w: []const Edge, t: Mat3x4d, conn: anytype) Error!Shell {
    var mp = Mapper.init(m, t);
    defer mp.deinit();
    var nw = try mp.wire(w);
    defer nw.deinit(m.gpa);
    var sh: Shell = .empty;
    errdefer sh.deinit(m.gpa);
    try connectWires(m, w, nw.items, conn, &sh);
    return sh;
}

/// 面 → 实体：底面（反向）+ 侧面 + 顶面
pub fn sweepFace(m: *Model, f: Face, t: Mat3x4d, conn: anytype) Error!Solid {
    const gpa = m.gpa;
    var mp = Mapper.init(m, t);
    defer mp.deinit();
    const top = try mp.face(f);
    var sh: Shell = .empty;
    errdefer sh.deinit(gpa);
    try sh.append(gpa, f.inverse());
    var b0 = try faceEdgeList(m, f);
    defer b0.deinit(gpa);
    var b1 = try faceEdgeList(m, top);
    defer b1.deinit(gpa);
    try connectWires(m, b0.items, b1.items, conn, &sh);
    try sh.append(gpa, top);
    var s: Solid = .{};
    errdefer s.deinit(gpa);
    try s.shells.append(gpa, sh);
    return s;
}

/// 壳 → 实体（每个连通分量一个）。分量要定向、不封闭，否则这一个报错
pub fn sweepShell(m: *Model, sh: []const Face, t: Mat3x4d, conn: anytype) Error!std.ArrayList(Solid) {
    const gpa = m.gpa;
    var comps = try topo.shell.connectedComponents(m, sh);
    defer {
        for (comps.items) |*c| c.deinit(gpa);
        comps.deinit(gpa);
    }
    var res: std.ArrayList(Solid) = .empty;
    errdefer {
        for (res.items) |*s| s.deinit(gpa);
        res.deinit(gpa);
    }
    for (comps.items) |comp| {
        var mp = Mapper.init(m, t);
        defer mp.deinit();
        var top = try mp.shell(comp.items);
        defer top.deinit(gpa);
        var bd: Shell = .empty;
        defer bd.deinit(gpa);
        for (comp.items) |f| try bd.append(gpa, f.inverse());
        var b0 = try topo.shell.extractBoundaries(m, comp.items);
        defer freeWires(gpa, &b0);
        var b1 = try topo.shell.extractBoundaries(m, top.items);
        defer freeWires(gpa, &b1);
        var flat0 = try flatten(gpa, b0.items);
        defer flat0.deinit(gpa);
        var flat1 = try flatten(gpa, b1.items);
        defer flat1.deinit(gpa);
        try connectWires(m, flat0.items, flat1.items, conn, &bd);
        try bd.appendSlice(gpa, top.items);
        var s = try topo.shell.makeSolid(m, &.{bd.items});
        errdefer s.deinit(gpa);
        try res.append(gpa, s);
    }
    return res;
}

fn freeWires(gpa: Allocator, ws: *std.ArrayList(Wire)) void {
    for (ws.items) |*w| w.deinit(gpa);
    ws.deinit(gpa);
}

fn flatten(gpa: Allocator, ws: []const Wire) Allocator.Error!Wire {
    var r: Wire = .empty;
    for (ws) |w| try r.appendSlice(gpa, w.items);
    return r;
}

// ─── multi sweep：变换 n 次逐段连 ───

/// 点 → n 段边的环
pub fn multiSweepVertex(m: *Model, v: VertexId, t: Mat3x4d, conn: anytype, n: usize) Error!Wire {
    var w: Wire = .empty;
    errdefer w.deinit(m.gpa);
    var cur = v;
    for (0..n) |_| {
        const nv = try m.addVertex(t.mulPoint(m.point(cur).*));
        try w.append(m.gpa, try connectVertices(m, cur, nv, conn));
        cur = nv;
    }
    return w;
}

/// 环（一条边就是长度 1 的环）→ n 段的壳
pub fn multiSweepWire(m: *Model, w: []const Edge, t: Mat3x4d, conn: anytype, n: usize) Error!Shell {
    const gpa = m.gpa;
    var sh: Shell = .empty;
    errdefer sh.deinit(gpa);
    var cur: Wire = .empty;
    defer cur.deinit(gpa);
    try cur.appendSlice(gpa, w);
    for (0..n) |_| {
        var mp = Mapper.init(m, t);
        defer mp.deinit();
        var nw = try mp.wire(cur.items);
        errdefer nw.deinit(gpa);
        try connectWires(m, cur.items, nw.items, conn, &sh);
        cur.deinit(gpa);
        cur = nw;
    }
    return sh;
}

/// 面 → 实体（底面 + n 段侧面 + 顶面）
pub fn multiSweepFace(m: *Model, f: Face, t: Mat3x4d, conn: anytype, n: usize) Error!Solid {
    const gpa = m.gpa;
    var sh: Shell = .empty;
    errdefer sh.deinit(gpa);
    try sh.append(gpa, f.inverse());
    var cur = f;
    for (0..n) |_| {
        var mp = Mapper.init(m, t);
        defer mp.deinit();
        const top = try mp.face(cur);
        var b0 = try faceEdgeList(m, cur);
        defer b0.deinit(gpa);
        var b1 = try faceEdgeList(m, top);
        defer b1.deinit(gpa);
        try connectWires(m, b0.items, b1.items, conn, &sh);
        cur = top;
    }
    try sh.append(gpa, cur);
    var s: Solid = .{};
    errdefer s.deinit(gpa);
    try s.shells.append(gpa, sh);
    return s;
}

/// 面沿一串路径段扫成实体（底面 + 每段一圈侧面 + 顶面）：同 multi sweep，只是每段的变换和连接器各不相同；
/// 各段在接缝处共用同一份截面的边（拓扑连着）。路径要处处相切（调用方查），否则接缝处的侧面会自交
pub fn pathSweepFace(m: *Model, f: Face, steps: []const PathStep) Error!Solid {
    const gpa = m.gpa;
    var sh: Shell = .empty;
    errdefer sh.deinit(gpa);
    try sh.append(gpa, f.inverse());
    var cur = f;
    for (steps) |step| {
        var mp = Mapper.init(m, step.transform());
        defer mp.deinit();
        const top = try mp.face(cur);
        var b0 = try faceEdgeList(m, cur);
        defer b0.deinit(gpa);
        var b1 = try faceEdgeList(m, top);
        defer b1.deinit(gpa);
        try connectWires(m, b0.items, b1.items, step, &sh);
        cur = top;
    }
    try sh.append(gpa, cur);
    var s: Solid = .{};
    errdefer s.deinit(gpa);
    try s.shells.append(gpa, sh);
    return s;
}

// ─── closed sweep：变换 n 次、最后一段连回起点 ───

/// 点 → 闭合的环
pub fn closedSweepVertex(m: *Model, v: VertexId, t: Mat3x4d, conn: anytype, n: usize) Error!Wire {
    var w: Wire = .empty;
    errdefer w.deinit(m.gpa);
    var cur = v;
    for (1..@max(n, 1)) |_| {
        const nv = try m.addVertex(t.mulPoint(m.point(cur).*));
        try w.append(m.gpa, try connectVertices(m, cur, nv, conn));
        cur = nv;
    }
    try w.append(m.gpa, try connectVertices(m, cur, v, conn));
    return w;
}

/// 环 → 闭合的壳
pub fn closedSweepWire(m: *Model, w: []const Edge, t: Mat3x4d, conn: anytype, n: usize) Error!Shell {
    const gpa = m.gpa;
    var sh: Shell = .empty;
    errdefer sh.deinit(gpa);
    var cur: Wire = .empty;
    defer cur.deinit(gpa);
    try cur.appendSlice(gpa, w);
    for (1..@max(n, 1)) |_| {
        var mp = Mapper.init(m, t);
        defer mp.deinit();
        var nw = try mp.wire(cur.items);
        errdefer nw.deinit(gpa);
        try connectWires(m, cur.items, nw.items, conn, &sh);
        cur.deinit(gpa);
        cur = nw;
    }
    try connectWires(m, cur.items, w, conn, &sh);
    return sh;
}

/// 面 → 实体：每个边界环闭合扫掠成一个壳（外边界是外壳）
pub fn closedSweepFace(m: *Model, f: Face, t: Mat3x4d, conn: anytype, n: usize) Error!Solid {
    const gpa = m.gpa;
    var s: Solid = .{};
    errdefer s.deinit(gpa);
    for (0..m.boundaryCount(f)) |i| {
        var w = try m.boundary(f, i).toWire(gpa);
        defer w.deinit(gpa);
        var sh = try closedSweepWire(m, w.items, t, conn, n);
        errdefer sh.deinit(gpa);
        try s.shells.append(gpa, sh);
    }
    return s;
}
