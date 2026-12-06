//! 基本形体：平面上的矩形环、圆（若干段圆弧的环）、长方体；以及由它们扫掠出的圆柱、球、环体。
//!
//! 移植自 truck 94a2088 truck-modeling/src/primitive.rs（Apache-2.0）；圆柱 / 球 / 环体是自己加的便捷函数。
const std = @import("std");
const math = @import("core").math;
const Mat3x4d = math.Mat3x4d;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const sweep = @import("sweep.zig");
const builder = @import("builder.zig");
const base = geom.base;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const Model = sweep.Model;
const Edge = sweep.Edge;
const Wire = sweep.Wire;
const Solid = sweep.Solid;
const Error = sweep.Error;

/// 平面坐标系里 [lo, hi] 的矩形环（平面的轴不正交时是平行四边形）
pub fn rect(m: *Model, lo: Vec2, hi: Vec2, plane: geom.Plane) Error!Wire {
    var v: [4]topo.VertexId = undefined;
    const corners = [_]Vec2{ lo, .{ hi[0], lo[1] }, hi, .{ lo[0], hi[1] } };
    for (&v, corners) |*x, c| x.* = try m.addVertex(plane.subs(c[0], c[1]));
    var w: Wire = .empty;
    errdefer w.deinit(m.gpa);
    for (0..4) |i| try w.append(m.gpa, try builder.line(m, v[i], v[(i + 1) % 4]));
    return w;
}

/// 从 start 开始、绕过 origin 的轴 axis（单位）的整圆，分 division 段圆弧（右手定则的方向）
pub fn circle(m: *Model, start: Vec3, origin0: Vec3, axis: Vec3, division: usize) Error!Wire {
    std.debug.assert(division >= 1);
    const origin = origin0 + base.mulS(axis, @reduce(.Add, (start - origin0) * axis));
    const r = start - origin;
    const tr: Mat3x4d = .{ .cols = .{ r, math.cross(axis, r), axis, origin } };
    const n: f64 = @floatFromInt(division);
    var v: std.ArrayList(topo.VertexId) = .empty;
    defer v.deinit(m.gpa);
    for (0..division) |i| {
        const t = std.math.tau * @as(f64, @floatFromInt(i)) / n;
        try v.append(m.gpa, try m.addVertex(tr.mulPoint(.{ @cos(t), @sin(t), 0 })));
    }
    var w: Wire = .empty;
    errdefer w.deinit(m.gpa);
    for (0..division) |i| {
        const t0 = std.math.tau * @as(f64, @floatFromInt(i)) / n;
        var c = try sweep.arcCurve(m.gpa, m.point(v.items[i]).*, origin, axis, std.math.tau / n);
        _ = t0;
        errdefer c.deinit(m.gpa);
        const e = if (division == 1) try m.addEdgeUnchecked(v.items[0], v.items[0], c) else try m.addEdge(v.items[i], v.items[(i + 1) % division], c);
        try w.append(m.gpa, e);
    }
    return w;
}

/// 两个对角点定的长方体（六个平面、法线朝外）
pub fn cuboid(m: *Model, p0: Vec3, q0: Vec3) Error!Solid {
    const p = @min(p0, q0);
    const q = @max(p0, q0);
    const pts = [_]Vec3{
        .{ p[0], p[1], p[2] }, .{ q[0], p[1], p[2] }, .{ q[0], q[1], p[2] }, .{ p[0], q[1], p[2] },
        .{ p[0], p[1], q[2] }, .{ q[0], p[1], q[2] }, .{ q[0], q[1], q[2] }, .{ p[0], q[1], q[2] },
    };
    var v: [8]topo.VertexId = undefined;
    for (&v, pts) |*x, pt| x.* = try m.addVertex(pt);
    const pairs = [_][2]usize{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 }, .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 }, .{ 4, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 4 } };
    var e: [12]Edge = undefined;
    for (&e, pairs) |*x, pr| x.* = try builder.line(m, v[pr[0]], v[pr[1]]);
    var sh: sweep.Shell = .empty;
    errdefer sh.deinit(m.gpa);
    try sh.append(m.gpa, try m.addFace(&.{&.{ e[3].inverse(), e[2].inverse(), e[1].inverse(), e[0].inverse() }}, .{ .plane = geom.Plane.init(pts[0], pts[3], pts[1]) }));
    for (0..4) |i| {
        try sh.append(m.gpa, try m.addFace(&.{&.{ e[i], e[(i + 1) % 4 + 4], e[i + 8].inverse(), e[i + 4].inverse() }}, .{ .plane = geom.Plane.init(pts[i], pts[(i + 1) % 4], pts[i + 4]) }));
    }
    try sh.append(m.gpa, try m.addFace(&.{&.{ e[8], e[9], e[10], e[11] }}, .{ .plane = geom.Plane.init(pts[4], pts[5], pts[7]) }));
    defer sh.deinit(m.gpa);
    return topo.shell.makeSolid(m, &.{sh.items});
}

/// 圆柱：底面圆心 center、轴向 axis（单位）、半径 radius、高 height
pub fn cylinder(m: *Model, center: Vec3, axis: Vec3, radius: f64, height: f64) Error!Solid {
    const x = axisPerpendicular(axis);
    var w = try circle(m, center + base.mulS(x, radius), center, axis, 2);
    defer w.deinit(m.gpa);
    const disk = try builder.attachPlane(m, &.{w.items});
    return builder.tsweep(m, disk, base.mulS(axis, height));
}

/// 球：半圆绕轴转一圈
pub fn sphere(m: *Model, center: Vec3, radius: f64) Error!Solid {
    const top = try m.addVertex(center + Vec3{ 0, 0, radius });
    const bottom = try m.addVertex(center - Vec3{ 0, 0, radius });
    const arc = try builder.circleArc(m, top, bottom, .{ .transit = center + Vec3{ radius, 0, 0 } });
    var sh = try builder.cone(m, &.{arc}, .{ 0, 0, 1 }, std.math.tau, 4);
    defer sh.deinit(m.gpa);
    return topo.shell.makeSolid(m, &.{sh.items});
}

/// 环体：管子的圆绕 z 轴转一圈
pub fn torus(m: *Model, center: Vec3, large_radius: f64, small_radius: f64) Error!Solid {
    const v = try m.addVertex(center + Vec3{ large_radius + small_radius, 0, 0 });
    var c = try builder.rsweep(m, v, center + Vec3{ large_radius, 0, 0 }, .{ 0, 1, 0 }, std.math.tau, 2);
    defer c.deinit(m.gpa);
    var sh = try builder.rsweep(m, @as([]const Edge, c.items), center, .{ 0, 0, 1 }, std.math.tau, 4);
    defer sh.deinit(m.gpa);
    return topo.shell.makeSolid(m, &.{sh.items});
}

// ─── 测试 ───

const testing = std.testing;

test "基本形体：矩形（斜平面上是平行四边形）、圆、长方体" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    var r = try rect(&m, .{ -1, -2 }, .{ 2, 1 }, geom.Plane.zx);
    defer r.deinit(testing.allocator);
    const want = [_]Vec3{ .{ -2, 0, -1 }, .{ -2, 0, 2 }, .{ 1, 0, 2 }, .{ 1, 0, -1 } };
    for (r.items, want) |e, w| try testing.expect(base.near(m.point(m.front(e)).*, w));
    var r2 = try rect(&m, .{ -1, -2 }, .{ 2, 1 }, geom.Plane.init(.{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }));
    defer r2.deinit(testing.allocator);
    const want2 = [_]Vec3{ .{ -3, -2, 0 }, .{ 0, -2, 0 }, .{ 3, 1, 0 }, .{ 0, 1, 0 } };
    for (r2.items, want2) |e, w| try testing.expect(base.near(m.point(m.front(e)).*, w));

    const origin = Vec3{ 1, -2, 3 };
    const axis = Vec3{ 0, 1, 0 };
    var c = try circle(&m, origin + Vec3{ 3, 0, 4 }, origin, axis, 2);
    defer c.deinit(testing.allocator);
    try testing.expectEqual(2, c.items.len);
    for (c.items) |e| {
        var arc = try m.orientedCurve(e);
        defer arc.deinit(testing.allocator);
        const rr = arc.range();
        for (0..11) |i| {
            const t = rr[0] + (rr[1] - rr[0]) * @as(f64, @floatFromInt(i)) / 10;
            const p = arc.subs(t);
            const d = arc.der(t);
            try testing.expect(base.near(math.distance(p, origin), 5.0));
            try testing.expect(base.soSmall(@reduce(.Add, d * axis)));
            try testing.expect(@reduce(.Add, math.cross(p - origin, d) * axis) > 0);
        }
    }

    const p = Vec3{ -1, 2, -3 };
    const q = Vec3{ 10, -5, 4 };
    var box = try cuboid(&m, p, q);
    defer box.deinit(testing.allocator);
    for (box.shells.items[0].items) |f| {
        var it = m.faceEdges(f);
        while (it.next()) |e| {
            const x: [3]f64 = m.point(m.front(e)).*;
            const pa: [3]f64 = p;
            const qa: [3]f64 = q;
            for (x, pa, qa) |xk, pk, qk| try testing.expect(base.near(xk, pk) or base.near(xk, qk));
        }
    }
    try testing.expect(try builder.shellIsGeometricConsistent(&m, box.shells.items[0].items));
}

test "基本形体：圆柱、球、环体是封闭实体且几何一致" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    var cyl = try cylinder(&m, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2, 5);
    defer cyl.deinit(testing.allocator);
    try testing.expect(try builder.shellIsGeometricConsistent(&m, cyl.shells.items[0].items));
    var sph = try sphere(&m, .{ 1, 2, 3 }, 1.5);
    defer sph.deinit(testing.allocator);
    try testing.expect(try builder.shellIsGeometricConsistent(&m, sph.shells.items[0].items));
    var tor = try torus(&m, .{ 0, 0, 0 }, 3, 1);
    defer tor.deinit(testing.allocator);
    try testing.expect(try builder.shellIsGeometricConsistent(&m, tor.shells.items[0].items));
}

fn axisPerpendicular(n: Vec3) Vec3 {
    const a = @abs(n);
    const e: Vec3 = if (a[0] < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    return math.normalize(math.cross(n, e));
}
