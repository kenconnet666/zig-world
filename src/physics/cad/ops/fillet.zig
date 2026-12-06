//! 倒圆角：实体的一条边换成半径 r 的滚球面（`geom.fillet_surface` 的近似倒圆角面）。
//! 做法（truck 的 simple_fillet + fillet_with_side）：
//! 1. 边两边的面 face0 / face1（边在 face0 里的朝向为准），滚球的接触线和两个面上相邻边的交点定出倒圆角面的棱参数范围；
//! 2. 逼近出倒圆角面，它的两条边界（参数域的 B 样条 × 各自的曲面，精确落在面上）各自裁掉 face0 / face1 靠边的一条：
//!    接触线和前后两条相邻边求交、切开相邻边、接触线换下原来的边；
//! 3. 倒圆角面的四条边：两条接触线 + 两头的截面线（倒圆角面上的三次贝塞尔参数曲线，端点切向接相邻边）；
//! 4. 边两头各有一个侧面（长方体的角上第三个面）：把它在角上的两条相邻边换成切短的、中间插进截面线，
//!    截面线的几何换成侧面和倒圆角面的交线（贝塞尔不精确在侧面上）。
//! 只支持边两头都恰好有一个侧面（三个面交于一个角，长方体、拉伸件的棱都是）；倒圆角之后相邻边整条被吃掉、
//! 两个倒圆角在角上相遇（要过渡面）的不支持，报 FilletFailed。
//!
//! 移植自 truck 94a2088 truck-shapeops/src/fillet/mod.rs（Apache-2.0）。和 truck 不同（自己定的）：环在面的朝向里改完再
//! 按面的朝向存回去（truck 分正反两套下标，反向侧面的插入位置差一位）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const model = @import("../model/root.zig");
const base = geom.base;
const algo = geom.algo;
const Curve = geom.Curve;
const Surface = geom.Surface;
const Fillet = geom.geometry.Fillet;
const Intersection = geom.geometry.Intersection;
const RollingBall = geom.fillet_surface.RollingBall(Curve, Surface);
const BSpline2 = geom.BSplineCurve(@Vector(2, f64));
const Model = model.Model;
const Edge = topo.Edge;
const Face = topo.Face;
const Wire = topo.Wire;
const Shell = topo.Shell;
const Solid = topo.Solid;
const VertexId = topo.VertexId;
const EdgeId = topo.EdgeId;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);

pub const Error = error{
    /// 实体里没有这条边，或者它不是正好被两个面共用
    EdgeNotFound,
    /// 边的一头不是正好三个面交于一点（没有唯一的侧面）
    NoSideFace,
    /// 滚球的接触线和相邻边求不出交点、逼近不收敛、截面线放不上去
    FilletFailed,
};

const trials = 100;

const log = std.log.scoped(.fillet);

/// 倒圆角做不下去：日志说停在哪一步（错误名只有一个，排查靠它）
fn failed(comptime where: []const u8) error{FilletFailed} {
    log.warn("fillet failed: " ++ where, .{});
    return error.FilletFailed;
}

/// 面里这条边（按面的朝向）前后的两条边
const Adjacent = struct { prev: Edge, edge: Edge, next: Edge };

fn adjacent(m: *const Model, f: Face, id: EdgeId) ?Adjacent {
    for (0..m.boundaryCount(f)) |bi| {
        const b = m.boundary(f, bi);
        const n = b.len();
        for (0..n) |k| if (b.at(k).id.eql(id)) {
            return .{ .prev = b.at((k + n - 1) % n), .edge = b.at(k), .next = b.at((k + 1) % n) };
        };
    }
    return null;
}

fn contains(m: *const Model, f: Face, id: EdgeId) bool {
    var it = m.faceEdges(f);
    while (it.next()) |e| if (e.id.eql(id)) return true;
    return false;
}

/// 壳里除了 skip 之外有一条边以 corner 为终点的那个面（唯一，否则 null）
fn sideFace(m: *const Model, shell: []const Face, skip: [2]usize, corner: VertexId) ?usize {
    var found: ?usize = null;
    for (shell, 0..) |f, i| {
        if (i == skip[0] or i == skip[1]) continue;
        var it = m.faceEdges(f);
        const has = while (it.next()) |e| {
            if (m.back(e).eql(corner)) break true;
        } else false;
        if (has) {
            if (found != null) return null;
            found = i;
        }
    }
    return found;
}

/// 面的各个边界环按面的朝向拷出来（改完用 storeFace 存回去）
fn orientedWires(m: *const Model, f: Face) !std.ArrayList(Wire) {
    var out: std.ArrayList(Wire) = .empty;
    errdefer freeWires(m.gpa, &out);
    for (0..m.boundaryCount(f)) |bi| try out.append(m.gpa, try m.boundary(f, bi).toWire(m.gpa));
    return out;
}

fn freeWires(gpa: Allocator, ws: *std.ArrayList(Wire)) void {
    for (ws.items) |*w| w.deinit(gpa);
    ws.deinit(gpa);
}

/// 按面的朝向给的环存成新面（反向的面存反向的绝对边界），曲面拷原面的
fn storeFace(m: *Model, f: Face, wires: *std.ArrayList(Wire)) !Face {
    const gpa = m.gpa;
    if (f.reversed) for (wires.items) |*w| topo.wire.invert(w);
    const views = try gpa.alloc([]const Edge, wires.items.len);
    defer gpa.free(views);
    for (wires.items, views) |w, *v| v.* = w.items;
    var s = try m.surface(f).clone(gpa);
    errdefer s.deinit(gpa);
    const nf = try m.addFaceUnchecked(views, s);
    m.inheritTag(nf, f);
    return .{ .id = nf.id, .reversed = f.reversed };
}

const Cut = struct { face: Face, edge: Edge, ders: [2]Vec3 };

/// 用接触线 curve（接管）裁掉面 f 上靠 id 那条边的一条：接触线和前后相邻边求交、切开相邻边，接触线换下原来的边。
/// 返回新面、接触线的边（绝对方向就是面里的方向）和两个交点处相邻边的切向（按面的朝向）
fn cutFaceByCurve(m: *Model, f: Face, curve: Curve, id: EdgeId) !Cut {
    const gpa = m.gpa;
    var cur = curve;
    defer cur.deinit(gpa);
    const adj = adjacent(m, f, id) orelse return error.EdgeNotFound;
    // 前一条边：接触线的起点
    const front_curve = m.curve(adj.prev);
    const fr = front_curve.range();
    const ft = algo.searchCurveIntersection(&cur, front_curve, .{ cur.range()[0], if (adj.prev.reversed) fr[0] else fr[1] }, trials) orelse return failed("contact curve does not meet the previous edge");
    const v0 = try m.addVertex((cur.subs(ft[0]) + front_curve.subs(ft[1])) / @as(Vec3, @splat(2)));
    if (!base.near(cur.range()[0], ft[0])) {
        const later = try cur.cut(gpa, ft[0]);
        cur.deinit(gpa);
        cur = later;
    }
    var front_der = front_curve.der(ft[1]);
    if (adj.prev.reversed) front_der = -front_der;
    const new_front = ((try m.cutEdgeWithParameter(adj.prev, v0, ft[1])) orelse return failed("cannot cut the previous edge"))[0];
    // 后一条边：接触线的终点
    const back_curve = m.curve(adj.next);
    const br = back_curve.range();
    const bt = algo.searchCurveIntersection(&cur, back_curve, .{ cur.range()[1], if (adj.next.reversed) br[1] else br[0] }, trials) orelse return failed("contact curve does not meet the next edge");
    const v1 = try m.addVertex((cur.subs(bt[0]) + back_curve.subs(bt[1])) / @as(Vec3, @splat(2)));
    if (!base.near(cur.range()[1], bt[0])) {
        var later = try cur.cut(gpa, bt[0]);
        later.deinit(gpa);
    }
    var back_der = back_curve.der(bt[1]);
    if (adj.next.reversed) back_der = -back_der;
    const new_back = ((try m.cutEdgeWithParameter(adj.next, v1, bt[1])) orelse return failed("cannot cut the next edge"))[1];
    const fillet_edge = try m.addEdgeUnchecked(m.back(new_front), m.front(new_back), cur);
    cur = .{ .line = .{ .p0 = @splat(0), .p1 = @splat(0) } }; // 已交给边
    // 面的环里：前一条、这条、后一条换成切短的前一条、接触线、切短的后一条
    var wires = try orientedWires(m, f);
    defer freeWires(gpa, &wires);
    for (wires.items) |*w| {
        const n = w.items.len;
        for (w.items, 0..) |e, k| if (e.id.eql(adj.prev.id)) {
            w.items[k] = new_front;
            w.items[(k + 1) % n] = fillet_edge;
            w.items[(k + 2) % n] = new_back;
            break;
        };
    }
    return .{ .face = try storeFace(m, f, &wires), .edge = fillet_edge, .ders = .{ front_der, back_der } };
}

/// 倒圆角面上从 v0 到 v1 的截面线：参数域里的三次贝塞尔，两端切向按 der0 / der1（相邻边的方向）
fn sectionEdge(m: *Model, surface: *const Surface, v0: VertexId, hint0: Vec2, der0: Vec3, v1: VertexId, hint1: Vec2, der1: Vec3) !Edge {
    const gpa = m.gpa;
    const uv0a = surface.searchParameter(m.point(v0).*, .{ .parameter = hint0 }, trials) orelse return failed("section start is not on the fillet surface");
    const uv1a = surface.searchParameter(m.point(v1).*, .{ .parameter = hint1 }, trials) orelse return failed("section end is not on the fillet surface");
    const uv0: Vec2 = uv0a;
    const uv1: Vec2 = uv1a;
    const dist = @sqrt(@reduce(.Add, (uv1 - uv0) * (uv1 - uv0)));
    const handle = struct {
        fn of(s: *const Surface, uv: Vec2, der: Vec3) ?Vec2 {
            const d = s.ders(1, uv[0], uv[1]);
            const su = d.array[1][0];
            const sv = d.array[0][1];
            const n = math.cross(su, sv);
            // [su sv n] x = der（Cramer）
            const det = @reduce(.Add, su * math.cross(sv, n));
            if (@abs(det) < 1e-300) return null;
            const x: Vec2 = .{ @reduce(.Add, der * math.cross(sv, n)) / det, @reduce(.Add, su * math.cross(der, n)) / det };
            const l = @sqrt(@reduce(.Add, x * x));
            return if (l > 0) x / @as(Vec2, @splat(l)) else null;
        }
    }.of;
    const h0 = handle(surface, uv0, der0) orelse return failed("section start tangent");
    const h1 = handle(surface, uv1, der1) orelse return failed("section end tangent");
    const k: Vec2 = @splat(dist / 3);
    const bsp = try BSpline2.fromSlices(gpa, &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, &.{ uv0, uv0 + h0 * k, uv1 - h1 * k, uv1 });
    const c = try Curve.onSurface(gpa, bsp, surface);
    return m.addEdgeUnchecked(v0, v1, c);
}

/// 侧面在角 corner 上：以 corner 为终点的边换成 right_back 的反向、下一条换成 left_front 的反向、中间插进截面线的反向；
/// 给了 blend（倒圆角面）时截面线的几何换成侧面和它的交线（倒角的截面线是直线、本来就在侧面上）
fn newSide(m: *Model, side: Face, section: Edge, blend: ?*const Surface, corner: VertexId, left_front: Edge, right_back: Edge) !Face {
    const gpa = m.gpa;
    var wires = try orientedWires(m, side);
    defer freeWires(gpa, &wires);
    const found = for (wires.items) |*w| {
        const k = for (w.items, 0..) |e, i| {
            if (m.back(e).eql(corner)) break i;
        } else continue;
        const n = w.items.len;
        w.items[k] = right_back.inverse();
        w.items[(k + 1) % n] = left_front.inverse();
        try w.insert(gpa, k + 1, section.inverse());
        break true;
    } else false;
    if (!found) return error.NoSideFace;
    // 截面线的几何：侧面（按面的朝向）和倒圆角面的交线，引导曲线是原来的贝塞尔参数曲线
    if (blend) |b| {
        var s0 = try m.orientedSurface(side);
        errdefer s0.deinit(gpa);
        var s1 = try b.clone(gpa);
        errdefer s1.deinit(gpa);
        const ic = try gpa.create(Intersection);
        ic.* = .init(s0, s1, m.curve(section).*);
        m.curve(section).* = .{ .intersection = ic };
    }
    return storeFace(m, side, &wires);
}

/// 接触线碍不碍面上别的边（除了倒圆角的边和它前后两条）：接触线上取 33 个点，离哪条边不到 tol 就算碰上。
/// 碰上时倒圆角的边界和那条边贴在一起，做出来的实体网格有缝（「铁砧」躯干 r = 80 的接触线正好压在背板的边上：实际碰到）
fn touchesOtherEdges(m: *const Model, f: Face, adj: Adjacent, curve: *const Curve, tol: f64) bool {
    const cr = curve.range();
    var it = m.faceEdges(f);
    while (it.next()) |e| {
        if (e.id.eql(adj.edge.id) or e.id.eql(adj.prev.id) or e.id.eql(adj.next.id)) continue;
        const c = m.curve(e);
        const r = c.range();
        for (1..32) |k| {
            const p = curve.subs(cr[0] + (cr[1] - cr[0]) * @as(f64, @floatFromInt(k)) / 32);
            const t = c.searchNearestParameter(p, .{ .range = r }, trials) orelse continue;
            if (base.dist2(c.subs(std.math.clamp(t, r[0], r[1])), p) < tol * tol) return true;
        }
    }
    return false;
}

/// 实体里离 point 最近的边（倒圆角选边用：文档里按点选）
pub fn nearestEdge(m: *const Model, s: *const Solid, point: Vec3) ?EdgeId {
    var best: ?EdgeId = null;
    var best_d = std.math.inf(f64);
    for (s.shells.items) |sh| for (sh.items) |f| {
        var it = m.faceEdges(f);
        while (it.next()) |e| {
            const c = m.curve(e);
            const t = c.searchNearestParameter(point, .{ .range = c.range() }, trials) orelse continue;
            const r = c.range();
            const tc = std.math.clamp(t, r[0], r[1]);
            const d = base.dist2(c.subs(tc), point);
            if (d < best_d) {
                best_d = d;
                best = e.id;
            }
        }
    };
    return best;
}

/// 要倒的边在实体里的位置：哪个壳、两边的面（边在 face0 里的朝向为准）、前后的边、两头的角和侧面
const Site = struct {
    si: usize,
    shell: []const Face,
    fi: [2]usize,
    face: [2]Face,
    adj: [2]Adjacent,
    corner: [2]VertexId,
    side: [2]usize,

    fn locate(m: *const Model, s: *const Solid, id: EdgeId) !Site {
        const si, const fi0, const fi1 = blk: for (s.shells.items, 0..) |sh, k| {
            var first: ?usize = null;
            for (sh.items, 0..) |f, i| if (contains(m, f, id)) {
                if (first) |a| break :blk .{ k, a, i };
                first = i;
            };
        } else return error.EdgeNotFound;
        const shell = s.shells.items[si].items;
        const adj0 = adjacent(m, shell[fi0], id) orelse return error.EdgeNotFound;
        const adj1 = adjacent(m, shell[fi1], id) orelse return error.EdgeNotFound;
        const c0 = m.front(adj0.edge);
        const c1 = m.back(adj0.edge);
        return .{
            .si = si,
            .shell = shell,
            .fi = .{ fi0, fi1 },
            .face = .{ shell[fi0], shell[fi1] },
            .adj = .{ adj0, adj1 },
            .corner = .{ c0, c1 },
            .side = .{ sideFace(m, shell, .{ fi0, fi1 }, c0) orelse return error.NoSideFace, sideFace(m, shell, .{ fi0, fi1 }, c1) orelse return error.NoSideFace },
        };
    }
};

/// 两个面裁好之后的公共部分：改两头的侧面、加上过渡面（倒圆角 / 倒角），拼出新实体。surface 交给过渡面
fn assemble(m: *Model, s: *const Solid, site: Site, cut0: Cut, cut1: Cut, sections: [2]Edge, surface: Surface, blend: ?*const Surface) !Solid {
    const gpa = m.gpa;
    var surf = surface;
    var owned = true;
    defer if (owned) surf.deinit(gpa);
    const a0 = adjacent(m, cut0.face, cut0.edge.id) orelse return failed("trimmed face 0");
    const a1 = adjacent(m, cut1.face, cut1.edge.id) orelse return failed("trimmed face 1");
    const new_side0 = try newSide(m, site.shell[site.side[0]], sections[0], blend, site.corner[0], a0.prev, a1.next);
    const new_side1 = try newSide(m, site.shell[site.side[1]], sections[1], blend, site.corner[1], a1.prev, a0.next);
    const blend_face = try m.addFaceUnchecked(&.{&.{ cut0.edge.inverse(), sections[0], cut1.edge.inverse(), sections[1] }}, surf);
    owned = false;
    // 新实体：这个壳里换掉四个面、加上过渡面
    var out: Solid = .{};
    errdefer out.deinit(gpa);
    for (s.shells.items, 0..) |sh, k| {
        var copy: Shell = .empty;
        errdefer copy.deinit(gpa);
        try copy.appendSlice(gpa, sh.items);
        if (k == site.si) {
            copy.items[site.fi[0]] = cut0.face;
            copy.items[site.fi[1]] = cut1.face;
            copy.items[site.side[0]] = new_side0;
            copy.items[site.side[1]] = new_side1;
            try copy.append(gpa, blend_face);
        }
        try out.shells.append(gpa, copy);
    }
    return out;
}

/// 实体 s 的边 id 倒半径 radius 的圆角（tol 是倒圆角面逼近滚球面的容差）；新实体在同一个 Model 里，s 不动
pub fn filletEdge(m: *Model, s: *const Solid, id: EdgeId, radius: f64, tol: f64) !Solid {
    const gpa = m.gpa;
    const site = try Site.locate(m, s, id);
    const face0 = site.face[0];
    const face1 = site.face[1];
    const adj0 = site.adj[0];
    const adj1 = site.adj[1];
    const edge = adj0.edge;
    // 滚球
    var surface0 = try m.orientedSurface(face0);
    defer surface0.deinit(gpa);
    var surface1 = try m.orientedSurface(face1);
    defer surface1.deinit(gpa);
    var curve = try m.orientedCurve(edge);
    defer curve.deinit(gpa);
    const ball: RollingBall = .{ .edge = &curve, .surface0 = &surface0, .surface1 = &surface1, .radius = radius };
    const r = curve.range();
    // 棱参数的范围：接触线和四条相邻边的交点
    const crossT = struct {
        fn of(mm: *Model, b: RollingBall, comptime which: u1, hint: f64, e: Edge, at_end: bool) !f64 {
            var c = try mm.orientedCurve(e);
            defer c.deinit(mm.gpa);
            const cr = c.range();
            const x = b.crossWithAdjacent(which, hint, &c, if (at_end) cr[1] else cr[0], trials) orelse return failed("contact curve does not cross an adjacent edge");
            return x.t;
        }
    }.of;
    const t00 = try crossT(m, ball, 0, r[0], adj0.prev, true);
    const t10 = try crossT(m, ball, 0, r[1], adj0.next, false);
    const t11 = try crossT(m, ball, 1, r[1], adj1.prev, true);
    const t01 = try crossT(m, ball, 1, r[0], adj1.next, false);
    var approx = (try Fillet.approximate(gpa, ball, @min(t00, t01), @max(t10, t11), tol)) orelse return failed("fillet surface approximation");
    const fp = gpa.create(Fillet) catch |e| {
        approx.deinit(gpa);
        return e;
    };
    fp.* = approx;
    // 从这里起倒圆角面归 fsurf（它的 deinit 连 fp 一起释放），交给面之后不再释放
    var fsurf: Surface = .{ .fillet = fp };
    var fsurf_owned = true;
    defer if (fsurf_owned) fsurf.deinit(gpa);
    // 两个面各裁一条：face0 用曲面 0 上的接触线，face1 用曲面 1 上的（反向，和 face1 里边的朝向一致）
    var pc0 = try Curve.onSurface(gpa, try fp.sideCurve(gpa, 0), &surface0);
    var pc1 = try Curve.onSurface(gpa, try fp.sideCurve(gpa, 1), &surface1);
    pc1.invert();
    if (touchesOtherEdges(m, face0, adj0, &pc0, @max(tol, 1e-3)) or touchesOtherEdges(m, face1, adj1, &pc1, @max(tol, 1e-3))) {
        pc0.deinit(gpa);
        pc1.deinit(gpa);
        return failed("contact curve touches another edge of the face (radius too large)");
    }
    const cut0 = cutFaceByCurve(m, face0, pc0, id) catch |e| {
        pc1.deinit(gpa);
        return e;
    };
    const cut1 = try cutFaceByCurve(m, face1, pc1, id);
    // 倒圆角面：两条接触线 + 两头的截面线
    const ends0 = m.ends(cut0.edge);
    const ends1 = m.ends(cut1.edge);
    const rg = fsurf.range();
    const ua = rg[0][0];
    const ub = rg[0][1];
    const va = rg[1][0];
    const vb = rg[1][1];
    const section0 = try sectionEdge(m, &fsurf, ends0[0], .{ ua, va }, cut0.ders[0], ends1[1], .{ ub, va }, cut1.ders[1]);
    const section1 = try sectionEdge(m, &fsurf, ends1[0], .{ ub, vb }, cut1.ders[0], ends0[1], .{ ua, vb }, cut0.ders[1]);
    // 侧面的截面线要换成和倒圆角面的交线：用一份拷贝（fsurf 交给面）
    var blend = try fsurf.clone(gpa);
    defer blend.deinit(gpa);
    fsurf_owned = false;
    return assemble(m, s, site, cut0, cut1, .{ section0, section1 }, fsurf, &blend);
}

/// 实体 s 的边 id 倒距离 distance 的角（两边的面上各退 distance）。只支持两个平面之间的直棱：
/// 接触线是棱在各自平面里往里平移的直线、倒角面是平面、截面线是直线（两端都在侧面上，精确）；裁面、改侧面和倒圆角共用
pub fn chamferEdge(m: *Model, s: *const Solid, id: EdgeId, distance: f64) !Solid {
    const site = try Site.locate(m, s, id);
    const curve = m.curve(site.adj[0].edge);
    const s0 = m.surface(site.face[0]);
    const s1 = m.surface(site.face[1]);
    if (curve.* != .line or s0.* != .plane or s1.* != .plane) return failed("chamfer needs a straight edge between two planes");
    // 棱在 face0 里的方向和两个面（按面的朝向）的法向；面里往里的方向 = 法向 × 边在这个面里的方向
    const l = curve.line;
    const fwd = if (site.adj[0].edge.reversed) [2]Vec3{ l.p1, l.p0 } else [2]Vec3{ l.p0, l.p1 };
    const t = math.normalize(fwd[1] - fwd[0]);
    const len = math.length(fwd[1] - fwd[0]);
    const n0 = if (site.face[0].reversed) -s0.plane.unitNormal() else s0.plane.unitNormal();
    const n1 = if (site.face[1].reversed) -s1.plane.unitNormal() else s1.plane.unitNormal();
    const in0 = base.mulS(math.cross(n0, t), distance);
    const in1 = base.mulS(math.cross(n1, -t), distance);
    // 接触线两头各伸长一倍棱长（和斜的相邻边也能交上，交点处切短）；face1 里棱是反向的
    const ext = base.mulS(t, len);
    const c0: Curve = .{ .line = .{ .p0 = fwd[0] + in0 - ext, .p1 = fwd[1] + in0 + ext } };
    const c1: Curve = .{ .line = .{ .p0 = fwd[1] + in1 + ext, .p1 = fwd[0] + in1 - ext } };
    if (touchesOtherEdges(m, site.face[0], site.adj[0], &c0, 1e-3) or touchesOtherEdges(m, site.face[1], site.adj[1], &c1, 1e-3)) return failed("contact curve touches another edge of the face (distance too large)");
    const cut0 = try cutFaceByCurve(m, site.face[0], c0, id);
    const cut1 = try cutFaceByCurve(m, site.face[1], c1, id);
    const ends0 = m.ends(cut0.edge);
    const ends1 = m.ends(cut1.edge);
    const p = [4]Vec3{ m.point(ends0[1]).*, m.point(ends0[0]).*, m.point(ends1[1]).*, m.point(ends1[0]).* };
    const section0 = try m.addEdgeUnchecked(ends0[0], ends1[1], .{ .line = .{ .p0 = p[1], .p1 = p[2] } });
    const section1 = try m.addEdgeUnchecked(ends1[0], ends0[1], .{ .line = .{ .p0 = p[3], .p1 = p[0] } });
    // 倒角面：环 ends0[1] → ends0[0] → ends1[1] → ends1[0] 绕法向逆时针（Newell 法向），平面的参数盖住四个角
    var n: Vec3 = @splat(0);
    for (p, 0..) |a, i| n += math.cross(a, p[(i + 1) % 4]);
    n = math.normalize(n);
    const u = math.normalize(p[1] - p[0]);
    const v = math.cross(n, u);
    var lo: [2]f64 = .{ std.math.inf(f64), std.math.inf(f64) };
    var hi: [2]f64 = .{ -std.math.inf(f64), -std.math.inf(f64) };
    for (p) |q| {
        const uv: [2]f64 = .{ @reduce(.Add, (q - p[0]) * u), @reduce(.Add, (q - p[0]) * v) };
        for (0..2) |k| {
            lo[k] = @min(lo[k], uv[k]);
            hi[k] = @max(hi[k], uv[k]);
        }
    }
    const o = p[0] + base.mulS(u, lo[0]) + base.mulS(v, lo[1]);
    const plane: Surface = .{ .plane = geom.Plane.init(o, o + base.mulS(u, hi[0] - lo[0]), o + base.mulS(v, hi[1] - lo[1])) };
    return assemble(m, s, site, cut0, cut1, .{ section0, section1 }, plane, null);
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

test "倒圆角：长方体的一条棱倒 r = 3 的圆角——壳封闭、能网格化，体积少了 (1 - π/4) r² L" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var box = try model.primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 40, 20, 10 });
    defer box.deinit(gpa);
    // 上表面靠 +y 的那条棱（沿 x，长 40）
    const id = nearestEdge(&m, &box, .{ 20, 20, 10 }).?;
    const mid = m.curve(.{ .id = id }).subs(m.curve(.{ .id = id }).range()[0] * 0.5 + m.curve(.{ .id = id }).range()[1] * 0.5);
    try testing.expect(base.near(mid, Vec3{ 20, 20, 10 }));
    const r = 3.0;
    var f = try filletEdge(&m, &box, id, r, 1e-3);
    defer f.deinit(gpa);
    try testing.expectEqual(@as(usize, 7), f.shells.items[0].items.len);
    try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m, f.shells.items[0].items));
    const vol = (try mesh.tessellate.solidVolume(&m, &f, 0.01)).?;
    const expected = 40.0 * 20 * 10 - (1 - std.math.pi / 4.0) * r * r * 40;
    try testing.expectApproxEqRel(expected, vol, 2e-3);
}

test "倒圆角：「铁砧」的躯干（并上盒子、头、背板，减去观察缝）——r = 80 的接触线压在背板的边上要报错；r = 60 四条竖棱都能倒、网格封闭、体积对" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var box0 = try model.primitive.cuboid(&m, .{ -250, -380, 0 }, .{ 250, 380, 700 });
    defer box0.deinit(gpa);
    const boolean = @import("boolean.zig");
    var front = try model.primitive.cuboid(&m, .{ 250, -200, 200 }, .{ 340, 200, 620 });
    defer front.deinit(gpa);
    var head = try model.primitive.cuboid(&m, .{ -120, -130, 700 }, .{ 170, 130, 900 });
    defer head.deinit(gpa);
    var with_front = try boolean.unite(&m, &box0, &front, 1);
    defer with_front.deinit(gpa);
    var with_head = try boolean.unite(&m, &with_front, &head, 1);
    defer with_head.deinit(gpa);
    var back = try model.primitive.cuboid(&m, .{ -330, -300, 250 }, .{ -250, 300, 650 });
    defer back.deinit(gpa);
    var with_back = try boolean.unite(&m, &with_head, &back, 1);
    defer with_back.deinit(gpa);
    var slit = try model.primitive.cuboid(&m, .{ 150, -95, 770 }, .{ 180, 95, 820 });
    defer slit.deinit(gpa);
    var box = try boolean.subtract(&m, &with_back, &slit, 1);
    defer box.deinit(gpa);
    const v0 = (try mesh.tessellate.solidVolume(&m, &box, 1)).?;
    // 背面（x = -250）上背板的边在 y = ±300，r = 80 的接触线正好在 y = 300
    try testing.expectError(error.FilletFailed, filletEdge(&m, &box, nearestEdge(&m, &box, .{ -250, 380, 350 }).?, 80, 0.5));
    var cur = try filletEdge(&m, &box, nearestEdge(&m, &box, .{ 250, 380, 350 }).?, 60, 0.5);
    for ([_]Vec3{ .{ -250, 380, 350 }, .{ 250, -380, 350 }, .{ -250, -380, 350 } }) |p| {
        const next = try filletEdge(&m, &cur, nearestEdge(&m, &cur, p).?, 60, 0.5);
        cur.deinit(gpa);
        cur = next;
    }
    defer cur.deinit(gpa);
    const v = (try mesh.tessellate.solidVolume(&m, &cur, 1)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(v0 - 4 * (1 - std.math.pi / 4.0) * 3600 * 700, v, 1e-3);
}

test "倒角：长方体一条棱倒 d = 3（体积少 d²/2 · L），再倒同一顶面的另一条；侧面是斜的也行（倒角之后再倒圆角）" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var box = try model.primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 40, 20, 10 });
    defer box.deinit(gpa);
    var c1 = try chamferEdge(&m, &box, nearestEdge(&m, &box, .{ 20, 20, 10 }).?, 3);
    defer c1.deinit(gpa);
    try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m, c1.shells.items[0].items));
    try testing.expectApproxEqRel(8000.0 - 4.5 * 40, (try mesh.tessellate.solidVolume(&m, &c1, 0.01)).?, 1e-9);
    var c2 = try chamferEdge(&m, &c1, nearestEdge(&m, &c1, .{ 20, 0, 10 }).?, 2);
    defer c2.deinit(gpa);
    try testing.expectApproxEqRel(8000.0 - (4.5 + 2) * 40, (try mesh.tessellate.solidVolume(&m, &c2, 0.01)).?, 1e-9);
    // 倒角之后一条竖棱倒圆角：它的侧面（顶面）已经被倒角改过
    var f = try filletEdge(&m, &c2, nearestEdge(&m, &c2, .{ 40, 10, 5 }).?, 2, 1e-3);
    defer f.deinit(gpa);
    try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m, f.shells.items[0].items));
    try testing.expect((try mesh.tessellate.solidVolume(&m, &f, 0.01)) != null);
}

test "倒圆角：同一个顶面两条平行的棱先后倒（第二次的侧面是第一次改过的）；凹棱（L 形内角）倒圆角体积变多" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    var box = try model.primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 40, 20, 10 });
    defer box.deinit(gpa);
    var f1 = try filletEdge(&m, &box, nearestEdge(&m, &box, .{ 20, 20, 10 }).?, 3, 1e-3);
    defer f1.deinit(gpa);
    var f2 = try filletEdge(&m, &f1, nearestEdge(&m, &f1, .{ 20, 0, 10 }).?, 2, 1e-3);
    defer f2.deinit(gpa);
    try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m, f2.shells.items[0].items));
    const k = 1 - std.math.pi / 4.0;
    try testing.expectApproxEqRel(40.0 * 20 * 10 - k * (9 + 4) * 40, (try mesh.tessellate.solidVolume(&m, &f2, 0.01)).?, 2e-3);
    // L 形：40×20×20 的块减去右上角 40×10×10，内角的棱在 (x, 10, 10)
    var a = try model.primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 40, 20, 20 });
    defer a.deinit(gpa);
    var b = try model.primitive.cuboid(&m, .{ -1, 10, 10 }, .{ 41, 21, 21 });
    defer b.deinit(gpa);
    var l = try @import("boolean.zig").subtract(&m, &a, &b, 0.05);
    defer l.deinit(gpa);
    const inner = nearestEdge(&m, &l, .{ 20, 10, 10 }).?;
    var lf = try filletEdge(&m, &l, inner, 4, 1e-3);
    defer lf.deinit(gpa);
    try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m, lf.shells.items[0].items));
    try testing.expectApproxEqRel(40.0 * 20 * 20 - 40 * 10 * 10 + k * 16 * 40, (try mesh.tessellate.solidVolume(&m, &lf, 0.01)).?, 2e-3);
}
