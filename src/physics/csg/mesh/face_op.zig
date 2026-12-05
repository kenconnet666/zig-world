//! 多边形面三角化（上游 face_op.cpp 的 Face2Tri）：布尔运算组装出来的结果是一般的多边形面（每个面一串半边），
//! 三条边的直接成三角形，四条边的选好对角线分两个，更多的投影到最接近法线的坐标平面上三角化；
//! 然后把面和面之间的配对接回去。
//! 另外有按水平面切片（slice）和沿 z 投影的轮廓（project）。
//! 移植自 Manifold v3.5.2 src/face_op.cpp（Apache-2.0）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("impl.zig");
const polygon = @import("../geometry/polygon.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Halfedge = impl_mod.Halfedge;
const TriRef = impl_mod.TriRef;
const Vec3 = math.Vec3d;
const IVec3 = common.IVec3;

/// 把一组半边（每个顶点做起点和终点的次数一样）连成若干个环，环里是半边序号（加上 start_idx）
/// （上游 AssembleHalfedges：顶点 → 半边的 multimap，每次取起点等于当前终点的第一条）
pub fn assembleHalfedges(gpa: Allocator, edges: []const Halfedge, start_idx: i32) Allocator.Error!std.ArrayList(std.ArrayList(i32)) {
    const Entry = struct { vert: i32, edge: i32 };
    const entries = try gpa.alloc(Entry, edges.len);
    defer gpa.free(entries);
    for (entries, edges, 0..) |*e, h, i| e.* = .{ .vert = h.start_vert, .edge = @intCast(i) };
    // 按顶点排、同顶点按插入顺序（multimap 的顺序）
    std.sort.pdq(Entry, entries, {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            return if (a.vert != b.vert) a.vert < b.vert else a.edge < b.edge;
        }
    }.lt);
    const used = try gpa.alloc(bool, entries.len);
    defer gpa.free(used);
    @memset(used, false);
    var polys: std.ArrayList(std.ArrayList(i32)) = .empty;
    errdefer {
        for (polys.items) |*p| p.deinit(gpa);
        polys.deinit(gpa);
    }
    var cursor: usize = 0; // 第一个没用过的（multimap 的 begin）
    var remaining = entries.len;
    var start_edge: i32 = 0;
    var this_edge: i32 = 0;
    var first = true;
    while (true) {
        if (first or this_edge == start_edge) {
            first = false;
            if (remaining == 0) break;
            while (used[cursor]) cursor += 1;
            start_edge = entries[cursor].edge;
            this_edge = start_edge;
            try polys.append(gpa, .empty);
        }
        try polys.items[polys.items.len - 1].append(gpa, start_idx + this_edge);
        // 起点等于这条边终点的第一条没用过的
        const end = edges[@intCast(this_edge)].end_vert;
        var k = std.sort.lowerBound(Entry, entries, end, struct {
            fn cmp(ctx: i32, x: Entry) std.math.Order {
                return std.math.order(ctx, x.vert);
            }
        }.cmp);
        while (k < entries.len and entries[k].vert == end and used[k]) k += 1;
        std.debug.assert(k < entries.len and entries[k].vert == end); // 非流形的边
        used[k] = true;
        remaining -= 1;
        this_edge = entries[k].edge;
    }
    return polys;
}

/// 环里的半边换成投影后的起点位置（上游 ProjectPolygons）
fn projectPolygons(gpa: Allocator, polys: []const std.ArrayList(i32), halfedge: []const Halfedge, vert_pos: []const Vec3, projection: common.Projection) Allocator.Error![][]polygon.PolyVert {
    const out = try gpa.alloc([]polygon.PolyVert, polys.len);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |p| gpa.free(p);
        gpa.free(out);
    }
    for (polys, out) |poly, *o| {
        o.* = try gpa.alloc(polygon.PolyVert, poly.items.len);
        done += 1;
        for (poly.items, o.*) |edge, *pv| pv.* = .{ .pos = projection.apply(vert_pos[@intCast(halfedge[@intCast(edge)].start_vert)]), .idx = edge };
    }
    return out;
}

/// 一两个三角形（三角形的顶点是面半边的序号）直接写出来，内部的边互相配对，外圈的记进 contour2tri（上游 WriteLocalTriangles）
fn writeLocalTriangles(output: *impl_mod.Halfedges, contour2tri: []i32, face_halfedge: []const Halfedge, first_tri: usize, triangles: []const IVec3) void {
    var local: [6][3]i32 = undefined;
    const first_out: i32 = @intCast(3 * first_tri);
    var num_edge: usize = 0;
    for (triangles) |t| {
        for (0..3) |i| {
            const out = first_out + @as(i32, @intCast(num_edge));
            const start = t[i];
            const end = t[(i + 1) % 3];
            local[num_edge] = .{ start, end, out };
            const fh = face_halfedge[@intCast(start)];
            output.set(out, fh.start_vert, -1, fh.prop_vert);
            num_edge += 1;
        }
    }
    for (local[0..num_edge]) |edge| {
        var pair: i32 = -1;
        for (local[0..num_edge]) |other| {
            if (other[0] == edge[1] and other[1] == edge[0]) {
                pair = other[2];
                break;
            }
        }
        if (pair >= 0) output.setPair(edge[2], pair) else contour2tri[@intCast(edge[0])] = edge[2];
    }
}

/// 一般的三角化结果写出来（上游 WriteGeneralTriangulation）
fn writeGeneralTriangulation(output: *impl_mod.Halfedges, contour2tri: []i32, face_halfedge: []const Halfedge, first_tri: usize, tri: *const polygon.Triangulation) void {
    const first_out: i32 = @intCast(3 * first_tri);
    const contour_end: i32 = @intCast(tri.contour_end);
    const hs = tri.halfedges.items;
    for (hs[tri.contour_end..], 0..) |edge, local| {
        const out = first_out + @as(i32, @intCast(local));
        const fh = face_halfedge[@intCast(edge.start_vert)];
        output.set(out, fh.start_vert, if (edge.paired_halfedge >= contour_end) first_out + edge.paired_halfedge - contour_end else -1, fh.prop_vert);
    }
    for (hs[0..tri.contour_end]) |edge| {
        if (edge.paired_halfedge < 0) continue;
        // 轮廓半边是反着存的：终点是原来那条面半边
        contour2tri[@intCast(edge.end_vert)] = first_out + edge.paired_halfedge - contour_end;
    }
}

/// 一般的多边形面三角化成三角形（上游 Face2Tri）。face_edge[f] .. face_edge[f + 1] 是第 f 个面的半边，
/// 结果写进 halfedge、face_normal（每个三角形重复面的法线）、tri_ref
pub fn face2Tri(m: *Impl, face_edge: []const i32, face_halfedge: []const Halfedge, halfedge_ref: []const TriRef, allow_convex: bool) Allocator.Error!void {
    const gpa = m.gpa;
    const num_face = face_edge.len - 1;
    const contour2tri = try gpa.alloc(i32, face_halfedge.len);
    defer gpa.free(contour2tri);
    @memset(contour2tri, -1);

    // 每个面的三角形数；超过四条边的先三角化
    const tri_offset = try gpa.alloc(usize, face_edge.len);
    defer gpa.free(tri_offset);
    var results: std.AutoHashMapUnmanaged(usize, polygon.Triangulation) = .empty;
    defer {
        var it = results.valueIterator();
        while (it.next()) |t| t.deinit(gpa);
        results.deinit(gpa);
    }
    for (0..num_face) |face| {
        const num_edge: usize = @intCast(face_edge[face + 1] - face_edge[face]);
        if (num_edge == 0) {
            tri_offset[face] = 0;
            continue;
        }
        std.debug.assert(num_edge >= 3);
        tri_offset[face] = num_edge - 2;
        if (num_edge > 4) {
            const projection = common.axisAlignedProjection(m.face_normal.items[face]);
            var loops = try assembleHalfedges(gpa, face_halfedge[@intCast(face_edge[face])..@intCast(face_edge[face + 1])], face_edge[face]);
            defer {
                for (loops.items) |*l| l.deinit(gpa);
                loops.deinit(gpa);
            }
            const polys = try projectPolygons(gpa, loops.items, face_halfedge, m.vert_pos.items, projection);
            defer polygon.freeIndexed(gpa, polys);
            var t = try polygon.triangulateIdxHalfedges(gpa, polys, m.epsilon, allow_convex);
            errdefer t.deinit(gpa);
            tri_offset[face] = t.numTri();
            try results.put(gpa, face, t);
        }
    }
    var acc: usize = 0;
    for (tri_offset[0..num_face]) |*o| {
        const n = o.*;
        o.* = acc;
        acc += n;
    }
    tri_offset[num_face] = acc;
    const num_tri = acc;

    m.halfedge.clear();
    try m.halfedge.resize(gpa, 3 * num_tri);
    var tri_normal: std.ArrayList(Vec3) = try .initCapacity(gpa, num_tri);
    errdefer tri_normal.deinit(gpa);
    tri_normal.items.len = num_tri;
    const tri_ref = &m.mesh_relation.tri_ref;
    tri_ref.clearRetainingCapacity();
    try tri_ref.resize(gpa, num_tri);

    for (0..num_face) |face| {
        const first_edge = face_edge[face];
        const num_edge = face_edge[face + 1] - first_edge;
        if (num_edge == 0) continue;
        const normal = m.face_normal.items[face];
        const first_tri = tri_offset[face];
        var n_tri: usize = @intCast(num_edge - 2);
        if (num_edge == 3) {
            // 一个三角形
            var tri_edge: IVec3 = .{ first_edge, first_edge + 1, first_edge + 2 };
            const fh = face_halfedge[@intCast(first_edge)..];
            if (fh[0].end_vert == fh[2].start_vert) std.mem.swap(i32, &tri_edge[1], &tri_edge[2]);
            writeLocalTriangles(&m.halfedge, contour2tri, face_halfedge, first_tri, &.{tri_edge});
        } else if (num_edge == 4) {
            // 两个三角形：选两个都逆时针的分法，都行时选短的对角线
            const projection = common.axisAlignedProjection(normal);
            var loops = try assembleHalfedges(gpa, face_halfedge[@intCast(first_edge)..@intCast(face_edge[face + 1])], first_edge);
            defer {
                for (loops.items) |*l| l.deinit(gpa);
                loops.deinit(gpa);
            }
            const q = loops.items[0].items;
            const tris = [2][2]IVec3{
                .{ .{ q[0], q[1], q[2] }, .{ q[0], q[2], q[3] } },
                .{ .{ q[1], q[2], q[3] }, .{ q[0], q[1], q[3] } },
            };
            const Ccw = struct {
                m: *const Impl,
                fh: []const Halfedge,
                proj: common.Projection,
                fn ok(c: @This(), t: IVec3) bool {
                    const p = c.m.vert_pos.items;
                    return common.ccw(
                        c.proj.apply(p[@intCast(c.fh[@intCast(t[0])].start_vert)]),
                        c.proj.apply(p[@intCast(c.fh[@intCast(t[1])].start_vert)]),
                        c.proj.apply(p[@intCast(c.fh[@intCast(t[2])].start_vert)]),
                        c.m.epsilon,
                    ) >= 0;
                }
            };
            const c: Ccw = .{ .m = m, .fh = face_halfedge, .proj = projection };
            var choice: usize = 0;
            if (!(c.ok(tris[0][0]) and c.ok(tris[0][1]))) {
                choice = 1;
            } else if (c.ok(tris[1][0]) and c.ok(tris[1][1])) {
                const p = m.vert_pos.items;
                const diag0 = p[@intCast(face_halfedge[@intCast(q[0])].start_vert)] - p[@intCast(face_halfedge[@intCast(q[2])].start_vert)];
                const diag1 = p[@intCast(face_halfedge[@intCast(q[1])].start_vert)] - p[@intCast(face_halfedge[@intCast(q[3])].start_vert)];
                if (math.lengthSq(diag0) > math.lengthSq(diag1)) choice = 1;
            }
            writeLocalTriangles(&m.halfedge, contour2tri, face_halfedge, first_tri, &tris[choice]);
        } else {
            const t = results.getPtr(face).?;
            n_tri = t.numTri();
            writeGeneralTriangulation(&m.halfedge, contour2tri, face_halfedge, first_tri, t);
        }
        for (first_tri..first_tri + n_tri) |k| {
            tri_normal.items[k] = normal;
            tri_ref.items[k] = halfedge_ref[@intCast(first_edge)];
        }
    }
    // 面和面之间的配对接回去
    for (face_halfedge, contour2tri) |fh, tri_edge| {
        if (tri_edge < 0) continue;
        if (fh.paired_halfedge < 0) continue;
        const pair_tri = contour2tri[@intCast(fh.paired_halfedge)];
        std.debug.assert(pair_tri >= 0);
        m.halfedge.setPair(tri_edge, pair_tri);
    }
    m.face_normal.deinit(gpa);
    m.face_normal = tri_normal;
}

/// 多边形（每条轮廓一个点数组），调用方用 freePolygons 释放
pub const OwnedPolygons = [][]math.Vec2d;

pub fn freePolygons(gpa: Allocator, polys: OwnedPolygons) void {
    for (polys) |p| gpa.free(p);
    gpa.free(polys);
}

/// 在高度 height 处和 xy 平面平行的截面（上游 Slice）。等于包围盒底面时给出底面，等于顶面时为空。
/// 和上游不同（自己定的）：上游从 unordered_set 里取起始三角形（轮廓的先后和起点不确定），这里从序号最小的开始
pub fn slice(m: *const Impl, height: f64) Allocator.Error!OwnedPolygons {
    const gpa = m.gpa;
    var plane = m.bbox;
    plane.min[2] = height;
    plane.max[2] = height;
    // 跨过这个高度的三角形
    var hit: std.ArrayList(i32) = .empty;
    defer hit.deinit(gpa);
    const Ctx = struct { m: *const Impl, height: f64, hit: *std.ArrayList(i32), gpa: Allocator, err: ?Allocator.Error = null };
    var ctx: Ctx = .{ .m = m, .height = height, .hit = &hit, .gpa = gpa };
    m.collider.collisions(false, &[_]math.Aabbd{plane}, &ctx, struct {
        fn f(c: *Ctx, _: i32, tri: i32) void {
            var lo = std.math.inf(f64);
            var hi = -std.math.inf(f64);
            for (0..3) |j| {
                const z = c.m.vert_pos.items[@intCast(c.m.halfedge.startOf(3 * tri + @as(i32, @intCast(j))))][2];
                lo = @min(lo, z);
                hi = @max(hi, z);
            }
            if (lo <= c.height and hi > c.height) c.hit.append(c.gpa, tri) catch |e| {
                c.err = e;
            };
        }
    }.f);
    if (ctx.err) |e| return e;
    std.sort.pdq(i32, hit.items, {}, std.sort.asc(i32));
    const remaining = try gpa.alloc(bool, m.numTri());
    defer gpa.free(remaining);
    @memset(remaining, false);
    for (hit.items) |t| remaining[@intCast(t)] = true;

    var polys: std.ArrayList([]math.Vec2d) = .empty;
    errdefer {
        for (polys.items) |p| gpa.free(p);
        polys.deinit(gpa);
    }
    var poly: std.ArrayList(math.Vec2d) = .empty;
    defer poly.deinit(gpa);
    const h = &m.halfedge;
    const pos = m.vert_pos.items;
    for (hit.items) |start_tri| {
        if (!remaining[@intCast(start_tri)]) continue;
        poly.clearRetainingCapacity();
        // 从上往下穿过这个高度的边开始
        var k: i32 = 0;
        for (0..3) |j| {
            const jj: i32 = @intCast(j);
            if (pos[@intCast(h.startOf(3 * start_tri + jj))][2] > height and pos[@intCast(h.startOf(3 * start_tri + @mod(jj + 1, 3)))][2] <= height) {
                k = @mod(jj + 1, 3);
                break;
            }
        }
        var tri = start_tri;
        while (true) {
            remaining[@intCast(tri)] = false;
            if (pos[@intCast(h.endOf(3 * tri + k))][2] <= height) k = @mod(k + 1, 3);
            const up = 3 * tri + k;
            const below = pos[@intCast(h.startOf(up))];
            const above = pos[@intCast(h.endOf(up))];
            const a = (height - below[2]) / (above[2] - below[2]);
            const p = below * math.splat(math.Vec3d, 1 - a) + above * math.splat(math.Vec3d, a);
            try poly.append(gpa, .{ p[0], p[1] });
            const pair = h.pair(up);
            tri = @divTrunc(pair, 3);
            k = @mod(@mod(pair, 3) + 1, 3);
            if (tri == start_tri) break;
        }
        try polys.append(gpa, try gpa.dupe(math.Vec2d, poly.items));
    }
    return polys.toOwnedSlice(gpa);
}

/// 沿 z 投影到 xy 平面的轮廓（上游 Project）：朝上和朝下的面交界的边连成环；结果常常自相交，要再做一次正填充
pub fn project(m: *const Impl) Allocator.Error!OwnedPolygons {
    const gpa = m.gpa;
    const h = &m.halfedge;
    var cusps: std.ArrayList(Halfedge) = .empty;
    defer cusps.deinit(gpa);
    for (0..h.size()) |i| {
        const pair = h.pair(@intCast(i));
        if (m.face_normal.items[@intCast(@divTrunc(h.pair(pair), 3))][2] >= 0 and m.face_normal.items[@intCast(@divTrunc(pair, 3))][2] < 0) {
            try cusps.append(gpa, h.get(@intCast(i)));
        }
    }
    var loops = try assembleHalfedges(gpa, cusps.items, 0);
    defer {
        for (loops.items) |*l| l.deinit(gpa);
        loops.deinit(gpa);
    }
    const proj = common.axisAlignedProjection(.{ 0, 0, 1 });
    const out = try gpa.alloc([]math.Vec2d, loops.items.len);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |p| gpa.free(p);
        gpa.free(out);
    }
    for (loops.items, out) |l, *o| {
        o.* = try gpa.alloc(math.Vec2d, l.items.len);
        done += 1;
        for (l.items, o.*) |e, *p| p.* = proj.apply(m.vert_pos.items[@intCast(cusps.items[@intCast(e)].start_vert)]);
    }
    return out;
}
