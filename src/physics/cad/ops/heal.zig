//! 修复：别的 CAD 写的形状不一定守这边拓扑的规矩（边的两端是不同的点、面的边界在参数域里是简单的环），读进来先修：
//! - `splitClosedEdges`：首尾是同一个点的边（整圆）从参数中点切成两条；
//! - `splitClosedFaces`：周期曲面（圆柱、旋转面）上有两个各绕一整圈的环、没有接缝边的面（圆柱带），补一条接缝：
//!   在一个环的顶点处取周期方向的参数，另一个环上找同一参数的点切开，接缝是曲面上的参数直线（精确在面上），
//!   两个环加接缝来回各一次拼成一个环；
//! 都是就地改壳里的面（面的边界在存储里共享，同 topo.shell.cutEdge）。
//!
//! 对照 truck 94a2088 truck-shapeops/src/healing（Apache-2.0）：split_closed_edges 照它的做法；split_closed_faces
//! truck 也只做了圆柱（在压缩形式上改下标），这里按参数域的绕圈数判断、接缝用曲面上的参数曲线，任何周期曲面都行（自己定的）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const model = @import("../model/root.zig");
const base = geom.base;
const Curve = geom.Curve;
const Surface = geom.Surface;
const Model = model.Model;
const Edge = topo.Edge;
const Face = topo.Face;
const Wire = topo.Wire;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const searchUv = @import("../mesh/tessellate.zig").searchUv;
const minDiff = @import("../mesh/tessellate.zig").minDiff;

/// 壳里首尾同点的边都从中间切开；返回切了几条
pub fn splitClosedEdges(m: *Model, shell: []const Face) !usize {
    var n: usize = 0;
    var again = true;
    while (again) {
        again = false;
        outer: for (shell) |f| {
            var it = m.faceEdges(f);
            while (it.next()) |e| {
                if (!m.front(e).eql(m.back(e))) continue;
                const c = m.curve(e);
                const r = c.range();
                const v = try m.addVertex(c.subs((r[0] + r[1]) / 2));
                if ((try topo.shell.cutEdge(m, shell, e.id, v)) == null) continue;
                n += 1;
                // 面的边界变了，迭代器作废：从头再找
                again = true;
                break :outer;
            }
        }
    }
    return n;
}

/// 环在曲面参数域里沿周期方向绕了几圈（四舍五入；用边的采样点，周期方向接续）
fn winding(m: *const Model, s: *const Surface, w: []const Edge, dir: usize, period: f64) ?i32 {
    var prev: ?[2]f64 = null;
    var total: f64 = 0;
    for (w) |e| {
        const c = m.curve(e);
        const r = c.range();
        for (0..9) |k| {
            const kk: f64 = @floatFromInt(if (e.reversed) 8 - k else k);
            const p = c.subs(r[0] + (r[1] - r[0]) * kk / 8);
            var uv: [2]f64 = searchUv(s, p, if (prev) |q| q else null, .robust) orelse return null;
            if (prev) |q| {
                uv[dir] = minDiff(uv[dir], q[dir], period);
                total += uv[dir] - q[dir];
            }
            prev = uv;
        }
    }
    return @intFromFloat(@round(total / period));
}

/// 壳里周期曲面上没有接缝的面补接缝（替换 shell 里的面）；返回补了几个
pub fn splitClosedFaces(m: *Model, shell: []Face) !usize {
    const gpa = m.gpa;
    var n: usize = 0;
    for (shell) |*fp| {
        const f = fp.*;
        const s = m.surface(f);
        const periods = [2]?f64{ s.uPeriod(), s.vPeriod() };
        const dir: usize = if (periods[1] != null) 1 else if (periods[0] != null) 0 else continue;
        const period = periods[dir].?;
        // 绕整圈的环（按存的绝对边界）
        const bounds = m.absoluteBoundaries(f);
        var wrap: [2]usize = undefined;
        var count: usize = 0;
        for (bounds, 0..) |w, i| {
            const k = winding(m, s, w.items, dir, period) orelse continue;
            if (k != 0) {
                if (count < 2) wrap[count] = i;
                count += 1;
            }
        }
        if (count != 2) continue;
        // 环 A 的第一个点的周期参数；环 B 上找同一参数的点（在边上就切开）
        const wa = bounds[wrap[0]].items;
        const va = m.front(wa[0]);
        const pa = m.point(va).*;
        const uva: [2]f64 = searchUv(s, pa, null, .robust) orelse continue;
        const target = uva[dir];
        const vb = (try pointAt(m, shell, s, bounds[wrap[1]].items, dir, period, target)) orelse continue;
        // 切边可能改了这个面的边界，重新取
        const bounds2 = m.absoluteBoundaries(f);
        const wb = bounds2[wrap[1]].items;
        const ib = for (wb, 0..) |e, i| {
            if (m.front(e).eql(vb)) break i;
        } else continue;
        var uvb: [2]f64 = searchUv(s, m.point(vb).*, uva, .robust) orelse continue;
        uvb[dir] = minDiff(uvb[dir], uva[dir], period);
        // 接缝：曲面上从 va 到 vb 的参数直线
        const line = try geom.BSplineCurve(Vec2).fromSlices(gpa, &.{ 0, 0, 1, 1 }, &.{ @as(Vec2, uva), @as(Vec2, uvb) });
        const seam_curve = try Curve.onSurface(gpa, line, s);
        const seam = try m.addEdgeUnchecked(va, vb, seam_curve);
        // 新环：A（从 va 起）→ 接缝 → B（从 vb 起）→ 接缝反向
        var loop: Wire = .empty;
        defer loop.deinit(gpa);
        try loop.appendSlice(gpa, wa);
        try loop.append(gpa, seam);
        try loop.appendSlice(gpa, wb[ib..]);
        try loop.appendSlice(gpa, wb[0..ib]);
        try loop.append(gpa, seam.inverse());
        var views: std.ArrayList([]const Edge) = .empty;
        defer views.deinit(gpa);
        try views.append(gpa, loop.items);
        for (bounds2, 0..) |w, i| if (i != wrap[0] and i != wrap[1]) try views.append(gpa, w.items);
        var sc = try s.clone(gpa);
        errdefer sc.deinit(gpa);
        const nf = try m.addFaceUnchecked(views.items, sc);
        m.inheritTag(nf, f);
        fp.* = .{ .id = nf.id, .reversed = f.reversed };
        n += 1;
    }
    return n;
}

/// 环上周期参数是 target 的点：落在已有的点上就用它，否则把那条边在那里切开（壳里一起换）
fn pointAt(m: *Model, shell: []const Face, s: *const Surface, w: []const Edge, dir: usize, period: f64, target: f64) !?topo.VertexId {
    for (w) |e| {
        const v = m.front(e);
        const uv: [2]f64 = searchUv(s, m.point(v).*, null, .robust) orelse continue;
        if (@abs(minDiff(uv[dir], target, period) - target) < 1e-7) return v;
    }
    // 在边上找跨过 target 的一段，二分
    for (w) |e| {
        const c = m.curve(e);
        const r = c.range();
        var t0 = r[0];
        var f0 = side(s, c.subs(t0), dir, period, target) orelse continue;
        for (1..33) |k| {
            const t1 = r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(k)) / 32;
            const f1 = side(s, c.subs(t1), dir, period, target) orelse continue;
            if ((f0 < 0) != (f1 < 0) and @abs(f0 - f1) < period / 2) {
                var lo = t0;
                var hi = t1;
                var flo = f0;
                for (0..60) |_| {
                    const mid = (lo + hi) / 2;
                    const fm = side(s, c.subs(mid), dir, period, target) orelse break;
                    if ((fm < 0) == (flo < 0)) {
                        lo = mid;
                        flo = fm;
                    } else hi = mid;
                }
                const v = try m.addVertex(c.subs((lo + hi) / 2));
                _ = (try topo.shell.cutEdge(m, shell, e.id, v)) orelse return null;
                return v;
            }
            t0 = t1;
            f0 = f1;
        }
    }
    return null;
}

/// 点的周期参数减 target（接续到 target 附近）
fn side(s: *const Surface, p: Vec3, dir: usize, period: f64, target: f64) ?f64 {
    const uv: [2]f64 = searchUv(s, p, null, .robust) orelse return null;
    return minDiff(uv[dir], target, period) - target;
}

// ─── 测试 ───

const testing = std.testing;
const mesh = @import("../mesh/root.zig");

test "修复：圆柱的侧面是两条整圆边围的带（没有接缝）——切开闭合边、补接缝之后壳封闭、能网格化、体积对" {
    const gpa = testing.allocator;
    var m = Model.init(gpa);
    defer m.deinit();
    const r = 4.0;
    const h = 10.0;
    // 上下两个整圆（各一条首尾同点的边）
    var bottom = try model.primitive.circle(&m, .{ r, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 1);
    defer bottom.deinit(gpa);
    var top = try model.primitive.circle(&m, .{ r, 0, h }, .{ 0, 0, h }, .{ 0, 0, 1 }, 1);
    defer top.deinit(gpa);
    const line: Curve = .{ .line = .{ .p0 = .{ r, 0, -1 }, .p1 = .{ r, 0, h + 1 } } };
    const side_surface: Surface = .{ .revolved = .init(geom.Revolved(Curve).init(line, .{ 0, 0, 0 }, .{ 0, 0, 1 })) };
    var top_inv = try topo.wire.inverse(gpa, top.items);
    defer top_inv.deinit(gpa);
    var bottom_inv = try topo.wire.inverse(gpa, bottom.items);
    defer bottom_inv.deinit(gpa);
    var shell: [3]Face = undefined;
    // 封闭壳里每条边正反各用一次：底面用下圆的反向（法向 -z）、顶面用上圆（法向 +z），侧带的朝向环是「下圆 + 上圆反向」
    shell[0] = try m.addFaceUnchecked(&.{bottom_inv.items}, .{ .plane = geom.Plane.init(.{ -r, -r, 0 }, .{ -r, r, 0 }, .{ r, -r, 0 }) });
    shell[1] = try m.addFaceUnchecked(&.{top.items}, .{ .plane = geom.Plane.init(.{ -r, -r, h }, .{ r, -r, h }, .{ -r, r, h }) });
    // 侧带：曲面法向朝外时直接存，朝里时（这边的旋转直线母线就是）存反向的环、面标 reversed
    const uv = side_surface.searchParameter(.{ r, 0, h / 2 }, .none, 100).?;
    shell[2] = if (side_surface.normal(uv[0], uv[1])[0] > 0)
        try m.addFaceUnchecked(&.{ bottom.items, top_inv.items }, side_surface)
    else
        (try m.addFaceUnchecked(&.{ bottom_inv.items, top.items }, side_surface)).inverse();
    try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m, &shell));
    try testing.expectEqual(@as(usize, 2), try splitClosedEdges(&m, &shell));
    try testing.expectEqual(@as(usize, 1), try splitClosedFaces(&m, &shell));
    try testing.expectEqual(topo.shell.Condition.closed, try topo.shell.condition(&m, &shell));
    var solid: topo.Solid = .{};
    defer solid.deinit(gpa);
    var sh: topo.Shell = .empty;
    try sh.appendSlice(gpa, &shell);
    try solid.shells.append(gpa, sh);
    const vol = (try mesh.tessellate.solidVolume(&m, &solid, 0.005)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(std.math.pi * r * r * h, @abs(vol), 3e-3);
}
