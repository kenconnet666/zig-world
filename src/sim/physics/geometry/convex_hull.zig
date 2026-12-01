//! 凸包构建（quickhull 的变体），尽量精确，离线用（建凸包形状时）。点全共面时退到二维凸包，结果是两个背靠背的面。
//! 容差按 Dirk Gregorius《Implementing Quickhull》。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/ConvexHullBuilder.cpp、ConvexHullBuilder2D.cpp（MIT）。
//! 和上游的不同：边和面存在下标池里（上游是 new / delete 的指针链表），删掉的放进空闲表复用；分配器显式传入。
const std = @import("std");
const math = @import("math");
const cp = @import("closest_point.zig");
const Vec3 = math.Vec3;
const Allocator = std.mem.Allocator;

const flt_eps = std.math.floatEps(f32);
const none = std.math.maxInt(u32);

/// 三角形面积平方的下限（合并和判断退化用）
const min_triangle_area_sq = 1.0e-12;
/// 判断共面 / 点在面上的额外余量
const coplanar_slop_factor = 6.0;

pub const Result = enum {
    success,
    /// 建成了，但顶点数到了上限，没达到要求的精度
    max_vertices_reached,
    too_few_points,
    /// 建出来的面太少（构建中精度出了问题）
    too_few_faces,
    degenerate,

    pub fn message(r: Result) []const u8 {
        return switch (r) {
            .success, .max_vertices_reached => "",
            .too_few_points => "Need at least 3 points to make a hull",
            .too_few_faces => "Too few faces in hull",
            .degenerate => "Could not find a suitable initial triangle because its area was too small",
        };
    }
};

const Edge = struct {
    face: u32,
    next: u32 = none,
    neighbour: u32 = none,
    start: u32,
};

pub const Face = struct {
    /// 法线，长度是面积的 2 倍
    normal: Vec3 = @splat(0),
    centroid: Vec3 = @splat(0),
    /// 离这个面最近的点；最后一个是离面最远的
    conflict: std.ArrayList(u32) = .empty,
    first_edge: u32 = none,
    furthest_dist_sq: f32 = 0,
    removed: bool = false,
};

const Coplanar = struct {
    idx: u32,
    /// 到最近的面的边的距离平方（> 0）
    dist_sq: f32,
};

pub const ConvexHullBuilder = struct {
    gpa: Allocator,
    positions: []const Vec3,
    edge_pool: std.ArrayList(Edge) = .empty,
    free_edges: std.ArrayList(u32) = .empty,
    face_pool: std.ArrayList(Face) = .empty,
    free_faces: std.ArrayList(u32) = .empty,
    /// 凸包的面（removed 的在垃圾回收前也在）
    faces: std.ArrayList(u32) = .empty,
    /// 和某个面共面但在面外的点，最后再加
    coplanar: std.ArrayList(Coplanar) = .empty,

    const Self = @This();

    pub fn init(gpa: Allocator, positions: []const Vec3) Self {
        return .{ .gpa = gpa, .positions = positions };
    }

    pub fn deinit(b: *Self) void {
        for (b.face_pool.items) |*f| f.conflict.deinit(b.gpa);
        b.edge_pool.deinit(b.gpa);
        b.free_edges.deinit(b.gpa);
        b.face_pool.deinit(b.gpa);
        b.free_faces.deinit(b.gpa);
        b.faces.deinit(b.gpa);
        b.coplanar.deinit(b.gpa);
        b.* = undefined;
    }

    fn edge(b: *const Self, e: u32) *Edge {
        return &b.edge_pool.items[e];
    }

    pub fn face(b: *const Self, f: u32) *Face {
        return &b.face_pool.items[f];
    }

    fn newEdge(b: *Self, f: u32, start: u32) Allocator.Error!u32 {
        if (b.free_edges.pop()) |e| {
            b.edge_pool.items[e] = .{ .face = f, .start = start };
            return e;
        }
        try b.edge_pool.append(b.gpa, .{ .face = f, .start = start });
        return @intCast(b.edge_pool.items.len - 1);
    }

    fn freeEdge(b: *Self, e: u32) void {
        b.free_edges.append(b.gpa, e) catch {}; // 只是丢了复用的机会
    }

    fn prevEdge(b: *const Self, e: u32) u32 {
        var p = e;
        while (b.edge(p).next != e) p = b.edge(p).next;
        return p;
    }

    /// 新面（加进 faces）。
    fn createFace(b: *Self) Allocator.Error!u32 {
        try b.faces.ensureUnusedCapacity(b.gpa, 1);
        const f: u32 = if (b.free_faces.pop()) |f| f else blk: {
            try b.face_pool.append(b.gpa, .{});
            break :blk @intCast(b.face_pool.items.len - 1);
        };
        b.face(f).* = .{ .conflict = b.face(f).conflict }; // 复用冲突列表的内存
        b.face(f).conflict.clearRetainingCapacity();
        b.faces.appendAssumeCapacity(f);
        return f;
    }

    fn createTriangle(b: *Self, k1: u32, k2: u32, k3: u32) Allocator.Error!u32 {
        std.debug.assert(k1 != k2 and k1 != k3 and k2 != k3);
        const f = try b.createFace();
        const e0 = try b.newEdge(f, k1);
        const e1 = try b.newEdge(f, k2);
        const e2 = try b.newEdge(f, k3);
        b.edge(e0).next = e1;
        b.edge(e1).next = e2;
        b.edge(e2).next = e0;
        b.face(f).first_edge = e0;
        b.calculateNormalAndCentroid(f);
        return f;
    }

    /// 面的法线（三角扇累加，每个三角形用最短的两条边）和重心。
    fn calculateNormalAndCentroid(b: *Self, f: u32) void {
        const fc = b.face(f);
        var e = fc.first_edge;
        const y0 = b.positions[b.edge(e).start];
        e = b.edge(e).next;
        var y1 = b.positions[b.edge(e).start];
        var centroid = y0 + y1;
        var n: f32 = 2;
        var normal: Vec3 = @splat(0);
        e = b.edge(e).next;
        while (e != fc.first_edge) : (e = b.edge(e).next) {
            const y2 = b.positions[b.edge(e).start];
            const e0 = y1 - y0;
            const e1 = y2 - y1;
            const e2 = y0 - y2;
            // https://box2d.org/posts/2014/01/troublesome-triangle/
            normal += if (math.dot(e1, e1) < math.dot(e2, e2)) math.cross(e0, e1) else math.cross(e2, e0);
            centroid += y2;
            n += 1;
            y1 = y2;
        }
        fc.normal = normal;
        fc.centroid = centroid / @as(Vec3, @splat(n));
    }

    fn isFacing(b: *const Self, f: u32, p: Vec3) bool {
        const fc = b.face(f);
        std.debug.assert(!fc.removed);
        return math.dot(fc.normal, p - fc.centroid) > 0;
    }

    fn linkFace(b: *Self, e1: u32, e2: u32) void {
        std.debug.assert(b.edge(e1).neighbour == none and b.edge(e2).neighbour == none);
        std.debug.assert(b.edge(e1).face != b.edge(e2).face);
        std.debug.assert(b.edge(e1).start == b.edge(b.edge(e2).next).start);
        std.debug.assert(b.edge(e2).start == b.edge(b.edge(e1).next).start);
        b.edge(e1).neighbour = e2;
        b.edge(e2).neighbour = e1;
    }

    fn unlinkFace(b: *Self, f: u32) void {
        const first = b.face(f).first_edge;
        var e = first;
        while (true) {
            const n = b.edge(e).neighbour;
            if (n != none) {
                std.debug.assert(b.edge(n).neighbour == e);
                b.edge(n).neighbour = none;
                b.edge(e).neighbour = none;
            }
            e = b.edge(e).next;
            if (e == first) break;
        }
    }

    /// 释放面和它的边（面已经不和别人相连）。
    fn freeFace(b: *Self, f: u32) void {
        const fc = b.face(f);
        std.debug.assert(fc.removed);
        if (fc.first_edge != none) {
            var e = fc.first_edge;
            while (true) {
                std.debug.assert(b.edge(e).neighbour == none);
                const next = b.edge(e).next;
                b.freeEdge(e);
                e = next;
                if (e == fc.first_edge) break;
            }
        }
        fc.first_edge = none;
        b.free_faces.append(b.gpa, f) catch {};
    }

    fn freeAll(b: *Self) void {
        b.edge_pool.clearRetainingCapacity();
        b.free_edges.clearRetainingCapacity();
        b.free_faces.clearRetainingCapacity();
        for (b.face_pool.items, 0..) |*f, i| {
            f.conflict.clearRetainingCapacity();
            b.free_faces.append(b.gpa, @intCast(i)) catch {};
        }
        b.faces.clearRetainingCapacity();
        b.coplanar.clearRetainingCapacity();
    }

    /// p 在哪个面前面最远。
    fn faceForPoint(b: *const Self, p: Vec3, faces: []const u32) struct { face: u32, dist_sq: f32 } {
        var best: u32 = none;
        var best_dist_sq: f32 = 0;
        for (faces) |f| {
            const fc = b.face(f);
            if (fc.removed) continue;
            const d = math.dot(fc.normal, p - fc.centroid);
            if (d > 0) {
                const dist_sq = d * d / math.lengthSq(fc.normal);
                if (dist_sq > best_dist_sq) {
                    best = f;
                    best_dist_sq = dist_sq;
                }
            }
        }
        return .{ .face = best, .dist_sq = best_dist_sq };
    }

    /// p 投影在面内时是 0，否则是到最近的边的距离平方。
    fn distanceToEdgeSq(b: *const Self, p: Vec3, f: u32) f32 {
        const fc = b.face(f);
        var all_inside = true;
        var edge_dist_sq = std.math.floatMax(f32);
        var e = fc.first_edge;
        var p1 = b.positions[b.edge(b.prevEdge(e)).start];
        while (true) {
            const p2 = b.positions[b.edge(e).start];
            if (math.dot(math.cross(p2 - p1, p - p1), fc.normal) < 0) {
                all_inside = false;
                edge_dist_sq = @min(edge_dist_sq, math.lengthSq(cp.onLine(p1 - p, p2 - p).point));
            }
            p1 = p2;
            e = b.edge(e).next;
            if (e == fc.first_edge) break;
        }
        return if (all_inside) 0 else edge_dist_sq;
    }

    /// 把点分给它前面最远的面的冲突列表。离面在容差内但在面外且离边不够近的，进共面列表；返回是否分到了面。
    fn assignPointToFace(b: *Self, idx: u32, faces: []const u32, tol_sq: f32) Allocator.Error!bool {
        const p = b.positions[idx];
        const best = b.faceForPoint(p, faces);
        if (best.face == none) return false;
        if (best.dist_sq <= tol_sq) {
            const d = b.distanceToEdgeSq(p, best.face);
            if (d > tol_sq) try b.coplanar.append(b.gpa, .{ .idx = idx, .dist_sq = d });
            return false;
        }
        const fc = b.face(best.face);
        if (best.dist_sq > fc.furthest_dist_sq) {
            fc.furthest_dist_sq = best.dist_sq;
            try fc.conflict.append(b.gpa, idx);
        } else {
            try fc.conflict.insert(b.gpa, fc.conflict.items.len - 1, idx); // 不是最远的：放在倒数第二
        }
        return true;
    }

    fn coplanarDistance(b: *const Self) f32 {
        var vmax: Vec3 = @splat(0);
        for (b.positions) |v| vmax = @max(vmax, @abs(v));
        return 3 * flt_eps * (vmax[0] + vmax[1] + vmax[2]);
    }

    /// 用构造时给的点建凸包。离凸包比 tolerance 近的点丢掉；max_vertices 是顶点数上限。
    pub fn build(b: *Self, max_vertices: usize, tolerance: f32) Allocator.Error!Result {
        b.freeAll();
        const pos = b.positions;
        if (pos.len < 3) return .too_few_points;
        const coplanar_tol_sq = blk: {
            const d = b.coplanarDistance();
            break :blk d * d;
        };
        const tol_sq = @max(coplanar_tol_sq, tolerance * tolerance);

        // 离原点最远的点
        var idx1: u32 = 0;
        var max_d: f32 = -1;
        for (pos, 0..) |p, i| {
            const d = math.lengthSq(p);
            if (d > max_d) {
                max_d = d;
                idx1 = @intCast(i);
            }
        }
        // 离它最远的点
        var idx2: u32 = 0;
        max_d = -1;
        for (pos, 0..) |p, i| if (i != idx1) {
            const d = math.lengthSq(p - pos[idx1]);
            if (d > max_d) {
                max_d = d;
                idx2 = @intCast(i);
            }
        };
        // 和它们组成最大三角形的点
        var idx3: u32 = 0;
        var best_area_sq: f32 = -1;
        for (pos, 0..) |p, i| if (i != idx1 and i != idx2) {
            const a = math.lengthSq(math.cross(pos[idx1] - p, pos[idx2] - p));
            if (a > best_area_sq) {
                best_area_sq = a;
                idx3 = @intCast(i);
            }
        };
        if (best_area_sq < min_triangle_area_sq) return .degenerate;

        if (pos.len == 3) {
            // 两个背靠背的三角形
            const t1 = try b.createTriangle(idx1, idx2, idx3);
            const t2 = try b.createTriangle(idx1, idx3, idx2);
            const f1 = b.face(t1).first_edge;
            const f2 = b.face(t2).first_edge;
            b.linkFace(f1, b.edge(b.edge(f2).next).next);
            b.linkFace(b.edge(f1).next, b.edge(f2).next);
            b.linkFace(b.edge(b.edge(f1).next).next, f2);
            return .success;
        }

        // 离初始三角形平面最远的点（组成最大四面体）
        const plane_n = math.normalize(math.cross(pos[idx2] - pos[idx1], pos[idx3] - pos[idx1]));
        const plane_c = (pos[idx1] + pos[idx2] + pos[idx3]) / @as(Vec3, @splat(3));
        var idx4: u32 = none;
        var max_dist: f32 = 0;
        for (pos, 0..) |p, i| if (i != idx1 and i != idx2 and i != idx3) {
            const d = math.dot(p - plane_c, plane_n);
            if (@abs(d) > @abs(max_dist)) {
                max_dist = d;
                idx4 = @intCast(i);
            }
        };

        // 全部共面：投影到平面里建二维凸包，做成两个背靠背的面
        if (max_dist * max_dist <= coplanar_slop_factor * coplanar_slop_factor * coplanar_tol_sq) {
            const base1 = math.normalizedPerpendicular(plane_n);
            const base2 = math.cross(plane_n, base1);
            const p2d = try b.gpa.alloc(Vec3, pos.len);
            defer b.gpa.free(p2d);
            for (pos, p2d) |v, *o| o.* = .{ math.dot(base1, v), math.dot(base2, v), 0 };
            var edges_2d: std.ArrayList(u32) = .empty;
            defer edges_2d.deinit(b.gpa);
            const r2 = try buildHull2d(b.gpa, p2d, idx1, idx2, idx3, max_vertices, tolerance, &edges_2d);
            const n2 = edges_2d.items.len;
            const f1 = try b.createFace();
            const f2 = try b.createFace();
            const e1 = try b.gpa.alloc(u32, n2);
            defer b.gpa.free(e1);
            const e2 = try b.gpa.alloc(u32, n2);
            defer b.gpa.free(e2);
            for (edges_2d.items, 0..) |s, i| e1[i] = try b.newEdge(f1, s);
            for (0..n2) |i| e2[i] = try b.newEdge(f2, edges_2d.items[n2 - 1 - i]);
            for (0..n2) |i| {
                b.edge(e1[i]).next = e1[(i + 1) % n2];
                b.edge(e2[i]).next = e2[(i + 1) % n2];
            }
            b.face(f1).first_edge = e1[0];
            b.face(f2).first_edge = e2[0];
            for (0..n2) |i| b.linkFace(e1[i], e2[(2 * n2 - 2 - i) % n2]);
            b.calculateNormalAndCentroid(f1);
            b.face(f2).normal = -b.face(f1).normal;
            b.face(f2).centroid = b.face(f1).centroid;
            return if (r2 == .max_vertices_reached) .max_vertices_reached else .success;
        }

        // 保证面朝外
        if (max_dist < 0) std.mem.swap(u32, &idx2, &idx3);

        // 四面体
        const t1 = try b.createTriangle(idx1, idx2, idx4);
        const t2 = try b.createTriangle(idx2, idx3, idx4);
        const t3 = try b.createTriangle(idx3, idx1, idx4);
        const t4 = try b.createTriangle(idx1, idx3, idx2);
        const E = struct {
            fn at(bb: *Self, f: u32, comptime k: usize) u32 {
                var e = bb.face(f).first_edge;
                inline for (0..k) |_| e = bb.edge(e).next;
                return e;
            }
        };
        b.linkFace(E.at(b, t1, 0), E.at(b, t4, 2));
        b.linkFace(E.at(b, t1, 1), E.at(b, t2, 2));
        b.linkFace(E.at(b, t1, 2), E.at(b, t3, 1));
        b.linkFace(E.at(b, t2, 0), E.at(b, t4, 1));
        b.linkFace(E.at(b, t2, 1), E.at(b, t3, 2));
        b.linkFace(E.at(b, t3, 0), E.at(b, t4, 0));

        // 初始的冲突列表
        const initial = [_]u32{ t1, t2, t3, t4 };
        for (0..pos.len) |i| if (i != idx1 and i != idx2 and i != idx3 and i != idx4) {
            _ = try b.assignPointToFace(@intCast(i), &initial, tol_sq);
        };

        // 已用顶点数的估计（偏大，用来限制顶点数）
        var used: usize = 4;
        var new_faces: std.ArrayList(u32) = .empty;
        defer new_faces.deinit(b.gpa);
        var spare: std.ArrayList(Coplanar) = .empty;
        defer spare.deinit(b.gpa);
        while (true) {
            // 找冲突列表里有最远点的面
            var furthest_face: u32 = none;
            var furthest_d: f32 = 0;
            for (b.faces.items) |f| if (b.face(f).furthest_dist_sq > furthest_d) {
                furthest_d = b.face(f).furthest_dist_sq;
                furthest_face = f;
            };
            var point: u32 = undefined;
            if (furthest_face != none) {
                point = b.face(furthest_face).conflict.pop().?;
            } else if (b.coplanar.items.len > 0) {
                // 再试着把共面的点分给面（顺便重算它们到凸包的距离）
                std.mem.swap(std.ArrayList(Coplanar), &b.coplanar, &spare);
                b.coplanar.clearRetainingCapacity();
                var added = false;
                for (spare.items) |c| added = (try b.assignPointToFace(c.idx, b.faces.items, tol_sq)) or added;
                spare.clearRetainingCapacity();
                if (added) continue; // 分到了：下一轮取出来
                if (b.coplanar.items.len == 0) break; // 没有点了
                while (true) {
                    // 取离凸包最远的那个
                    var best_i: usize = 0;
                    for (b.coplanar.items, 0..) |c, i| if (c.dist_sq > b.coplanar.items[best_i].dist_sq) {
                        best_i = i;
                    };
                    point = b.coplanar.swapRemove(best_i).idx;
                    furthest_face = b.faceForPoint(pos[point], b.faces.items).face;
                    if (b.coplanar.items.len == 0 or furthest_face != none) break;
                }
                if (furthest_face == none) break;
            } else break;

            if (used >= max_vertices) {
                // 数一下实际用了多少（上面没算被去掉的顶点）
                used = try b.numVerticesUsed();
                if (used >= max_vertices) return .max_vertices_reached;
            }
            used += 1;

            new_faces.clearRetainingCapacity();
            try b.addPoint(furthest_face, point, coplanar_tol_sq, &new_faces);
            // 删掉的面上的冲突点重新分配给新面
            for (b.faces.items) |f| if (b.face(f).removed) {
                for (b.face(f).conflict.items) |k| _ = try b.assignPointToFace(k, new_faces.items, tol_sq);
            };
            b.garbageCollectFaces();
        }
        // 点几乎共面时可能建不出凸包
        if (b.faces.items.len < 2) return .too_few_faces;
        return .success;
    }

    fn addPoint(b: *Self, facing: u32, idx: u32, coplanar_tol_sq: f32, out: *std.ArrayList(u32)) Allocator.Error!void {
        const p = b.positions[idx];
        var edges: std.ArrayList(FullEdge) = .empty;
        defer edges.deinit(b.gpa);
        try b.findEdge(facing, p, &edges);
        std.debug.assert(edges.items.len >= 3);
        try out.ensureUnusedCapacity(b.gpa, edges.items.len);
        for (edges.items) |e| {
            std.debug.assert(e.start != e.end);
            out.appendAssumeCapacity(try b.createTriangle(e.start, e.end, idx));
        }
        const n = out.items.len;
        for (0..n) |i| {
            const fe = b.face(out.items[i]).first_edge;
            b.linkFace(fe, edges.items[i].neighbour);
            const next_first = b.face(out.items[(i + 1) % n]).first_edge;
            b.linkFace(b.edge(fe).next, b.edge(b.edge(next_first).next).next);
        }
        // 反复处理受影响的面，直到没有要查的
        var affected: std.ArrayList(u32) = .empty;
        defer affected.deinit(b.gpa);
        try affected.appendSlice(b.gpa, out.items);
        while (affected.pop()) |f| {
            if (b.face(f).removed) continue;
            try b.mergeDegenerateFace(f, &affected); // 退化的面并到邻居里
            if (!b.face(f).removed) try b.mergeCoplanarOrConcaveFaces(f, coplanar_tol_sq, &affected); // 共面或凹的邻居并进来
        }
    }

    fn garbageCollectFaces(b: *Self) void {
        var i = b.faces.items.len;
        while (i > 0) {
            i -= 1;
            const f = b.faces.items[i];
            if (b.face(f).removed) {
                b.freeFace(f);
                _ = b.faces.orderedRemove(i);
            }
        }
    }

    const FullEdge = struct { neighbour: u32, start: u32, end: u32 };

    /// 从一个朝向 vertex 的面出发，找出朝向它的区域的边界；朝向它的面都标记删除并断开。
    fn findEdge(b: *Self, facing: u32, vertex: Vec3, out: *std.ArrayList(FullEdge)) Allocator.Error!void {
        std.debug.assert(out.items.len == 0);
        std.debug.assert(b.isFacing(facing, vertex));
        b.face(facing).removed = true;
        const Entry = struct { first: u32, cur: u32, fresh: bool };
        var stack: std.ArrayList(Entry) = .empty;
        defer stack.deinit(b.gpa);
        // 第一个面从它的第一条边开始，转一圈回到它时结束（fresh 标记"还没离开起点"）
        try stack.append(b.gpa, .{ .first = b.face(facing).first_edge, .cur = b.face(facing).first_edge, .fresh = true });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            const e = top.cur;
            const done = !top.fresh and e == top.first;
            top.fresh = false;
            top.cur = b.edge(e).next;
            if (done) {
                b.unlinkFace(b.edge(e).face); // 这个面要删，先断开，调用方释放
                _ = stack.pop();
                continue;
            }
            const ne = b.edge(e).neighbour;
            if (ne == none) continue;
            const nf = b.edge(ne).face;
            if (b.face(nf).removed) continue;
            if (b.isFacing(nf, vertex)) {
                b.face(nf).removed = true;
                // 从 ne 过来的，不用再测它：从下一条边开始，回到 ne 时结束
                try stack.append(b.gpa, .{ .first = ne, .cur = b.edge(ne).next, .fresh = false });
            } else {
                try out.append(b.gpa, .{ .neighbour = ne, .start = b.edge(e).start, .end = b.edge(ne).start });
            }
        }
        for (out.items, 0..) |fe, i| std.debug.assert(fe.end == out.items[(i + 1) % out.items.len].start);
    }

    /// 把共用边 e 的另一个面并进 e 所在的面。
    fn mergeFaces(b: *Self, e: u32) Allocator.Error!void {
        const f = b.edge(e).face;
        const next_edge = b.edge(e).next;
        const prev_edge = b.prevEdge(e);
        const other_edge = b.edge(e).neighbour;
        const other = b.edge(other_edge).face;
        std.debug.assert(f != other);
        // 另一个面的边归到 f
        var x = b.edge(other_edge).next;
        b.edge(prev_edge).next = x;
        while (true) {
            b.edge(x).face = f;
            if (b.edge(x).next == other_edge) {
                b.edge(x).next = next_edge;
                break;
            }
            x = b.edge(x).next;
        }
        // 第一条边刚好是 e 时换成合并后面的边（从绕面一圈的循环里调用时仍然能结束）
        if (b.face(f).first_edge == e) b.face(f).first_edge = b.edge(prev_edge).next;
        b.edge(e).neighbour = none;
        b.edge(other_edge).neighbour = none;
        b.freeEdge(e);
        b.freeEdge(other_edge);
        b.face(other).first_edge = none;
        b.face(other).removed = true;
        b.calculateNormalAndCentroid(f);
        // 合并冲突列表，保证最远的点在最后
        const fc = b.face(f);
        const oc = b.face(other);
        if (fc.furthest_dist_sq > oc.furthest_dist_sq) {
            try fc.conflict.insertSlice(b.gpa, fc.conflict.items.len - 1, oc.conflict.items);
        } else {
            try fc.conflict.appendSlice(b.gpa, oc.conflict.items);
            fc.furthest_dist_sq = oc.furthest_dist_sq;
        }
        oc.conflict.clearRetainingCapacity();
    }

    fn mergeDegenerateFace(b: *Self, f: u32, affected: *std.ArrayList(u32)) Allocator.Error!void {
        if (math.lengthSq(b.face(f).normal) >= min_triangle_area_sq) return;
        // 和最长边对面的面合并（细长面这样合并仍保持凸）
        var max_len_sq: f32 = 0;
        var longest: u32 = none;
        const first = b.face(f).first_edge;
        var e = first;
        var p1 = b.positions[b.edge(e).start];
        while (true) {
            const next = b.edge(e).next;
            const p2 = b.positions[b.edge(next).start];
            const l = math.lengthSq(p2 - p1);
            if (l >= max_len_sq) {
                max_len_sq = l;
                longest = e;
            }
            p1 = p2;
            e = next;
            if (e == first) break;
        }
        try b.mergeFaces(longest);
        try b.removeInvalidEdges(f, affected);
    }

    fn mergeCoplanarOrConcaveFaces(b: *Self, f: u32, coplanar_tol_sq: f32, affected: *std.ArrayList(u32)) Allocator.Error!void {
        var merged = false;
        var e = b.face(f).first_edge;
        while (true) {
            const next = b.edge(e).next; // e 可能被删，先记下下一条
            const fc = b.face(f);
            const oc = b.face(b.edge(b.edge(e).neighbour).face);
            // 一个面的重心在另一个面的平面之上（超过容差）就合并
            const dc = oc.centroid - fc.centroid;
            const d_other = math.dot(fc.normal, dc);
            const d_self = -math.dot(oc.normal, dc);
            if ((@abs(d_other) * d_other > -coplanar_tol_sq * math.lengthSq(fc.normal) or
                @abs(d_self) * d_self > -coplanar_tol_sq * math.lengthSq(oc.normal)) and
                math.dot(fc.normal, oc.normal) > 0) // 背靠背的面永远不合并
            {
                try b.mergeFaces(e);
                merged = true;
            }
            e = next;
            if (e == b.face(f).first_edge) break;
        }
        if (merged) try b.removeInvalidEdges(f, affected);
    }

    fn markAffected(b: *Self, f: u32, affected: *std.ArrayList(u32)) Allocator.Error!void {
        if (std.mem.indexOfScalar(u32, affected.items, f) == null) try affected.append(b.gpa, f);
    }

    /// 去掉无效的边：和同一个面共用两条边的合并（说明不凸或边共线）；两侧都是自己的内部边删掉。
    fn removeInvalidEdges(b: *Self, f: u32, affected: *std.ArrayList(u32)) Allocator.Error!void {
        var recalculate = false; // 延到最后重算平面，免得算多次
        while (true) {
            var removed = false;
            var e = b.face(f).first_edge;
            var nf = b.edge(b.edge(e).neighbour).face;
            while (true) {
                const next = b.edge(e).next;
                const next_nf = b.edge(b.edge(next).neighbour).face;
                if (nf == f) {
                    // 一次只删一条：这条边的邻边就是下一条边，说明是内部边
                    if (b.edge(e).neighbour == next) {
                        const prev = b.prevEdge(e);
                        b.edge(prev).next = b.edge(next).next;
                        if (b.face(f).first_edge == e or b.face(f).first_edge == next) b.face(f).first_edge = prev;
                        b.edge(e).neighbour = none;
                        b.edge(next).neighbour = none;
                        b.freeEdge(e);
                        b.freeEdge(next);
                        if (try b.removeTwoEdgeFace(f, affected)) return;
                        recalculate = true;
                        removed = true;
                        break;
                    }
                } else if (nf == next_nf) {
                    // 两条边连着同一个面：删掉第二条，先合并邻居的边
                    const n_edge = b.edge(next).neighbour;
                    const next_n_edge = b.edge(n_edge).next;
                    if (b.face(nf).first_edge == next_n_edge) b.face(nf).first_edge = n_edge;
                    b.edge(n_edge).next = b.edge(next_n_edge).next;
                    b.edge(n_edge).neighbour = e;
                    b.freeEdge(next_n_edge);
                    // 再合并自己的
                    if (b.face(f).first_edge == next) b.face(f).first_edge = e;
                    b.edge(e).next = b.edge(next).next;
                    b.edge(e).neighbour = n_edge;
                    b.freeEdge(next);
                    if (!try b.removeTwoEdgeFace(nf, affected)) {
                        b.calculateNormalAndCentroid(nf);
                        try b.markAffected(nf, affected);
                    }
                    if (try b.removeTwoEdgeFace(f, affected)) return;
                    recalculate = true;
                    removed = true;
                    break;
                }
                e = next;
                nf = next_nf;
                if (e == b.face(f).first_edge) break;
            }
            if (!removed) break;
        }
        if (recalculate) b.calculateNormalAndCentroid(f);
    }

    /// 只剩两条边的面去掉，把两侧的邻居直接连起来；返回是否去掉了。
    fn removeTwoEdgeFace(b: *Self, f: u32, affected: *std.ArrayList(u32)) Allocator.Error!bool {
        const e = b.face(f).first_edge;
        const next = b.edge(e).next;
        std.debug.assert(e != next);
        if (b.edge(next).next != e) return false;
        const ne = b.edge(e).neighbour;
        const nne = b.edge(next).neighbour;
        try b.markAffected(b.edge(ne).face, affected);
        try b.markAffected(b.edge(nne).face, affected);
        b.edge(ne).neighbour = nne;
        b.edge(nne).neighbour = ne;
        b.edge(e).neighbour = none;
        b.edge(next).neighbour = none;
        b.face(f).removed = true;
        return true;
    }

    /// 凸包实际用到的顶点数。
    pub fn numVerticesUsed(b: *Self) Allocator.Error!usize {
        var used: std.AutoHashMapUnmanaged(u32, void) = .empty;
        defer used.deinit(b.gpa);
        for (b.faces.items) |f| {
            const first = b.face(f).first_edge;
            var e = first;
            while (true) {
                try used.put(b.gpa, b.edge(e).start, {});
                e = b.edge(e).next;
                if (e == first) break;
            }
        }
        return used.count();
    }

    /// 凸包里有没有由这些点（逆时针）组成的面。
    pub fn containsFace(b: *const Self, indices: []const u32) bool {
        for (b.faces.items) |f| {
            const first = b.face(f).first_edge;
            var e = first;
            var at = std.mem.indexOfScalar(u32, indices, b.edge(e).start) orelse continue;
            var matches: usize = 0;
            while (true) {
                if (indices[at] != b.edge(e).start) break;
                matches += 1;
                at = (at + 1) % indices.len;
                e = b.edge(e).next;
                if (e == first) break;
            }
            if (matches == indices.len) return true;
        }
        return false;
    }

    /// 面 f 的顶点下标（逆时针）。
    pub fn faceVertices(b: *const Self, f: u32, out: *std.ArrayList(u32), gpa: Allocator) Allocator.Error!void {
        out.clearRetainingCapacity();
        const first = b.face(f).first_edge;
        var e = first;
        while (true) {
            try out.append(gpa, b.edge(e).start);
            e = b.edge(e).next;
            if (e == first) break;
        }
    }

    /// 凸包的质心和体积（把每个面的三角扇和内部一点组成四面体累加）。
    pub fn centerOfMassAndVolume(b: *const Self) struct { center: Vec3, volume: f32 } {
        // 第四个点取所有面重心的平均
        var v4: Vec3 = @splat(0);
        for (b.faces.items) |f| v4 += b.face(f).centroid;
        v4 /= @as(Vec3, @splat(@floatFromInt(b.faces.items.len)));
        var volume: f32 = 0;
        var com: Vec3 = @splat(0);
        for (b.faces.items) |f| {
            const first = b.face(f).first_edge;
            var e = first;
            const v1 = b.positions[b.edge(e).start];
            e = b.edge(e).next;
            var v2 = b.positions[b.edge(e).start];
            e = b.edge(e).next;
            while (e != first) : (e = b.edge(e).next) {
                const v3 = b.positions[b.edge(e).start];
                // 四面体体积（除 6 和重心除 4 放到最后）
                const vol = math.dot(v1 - v4, math.cross(v2 - v4, v3 - v4));
                volume += vol;
                com += math.scale(v1 + v2 + v3 + v4, vol);
                v2 = v3;
            }
        }
        // 没有体积（全在一个平面上）时退回平均点
        const center = if (volume > flt_eps) com / @as(Vec3, @splat(4 * volume)) else v4;
        return .{ .center = center, .volume = volume / 6 };
    }

    pub const MaxError = struct {
        face: u32,
        error_distance: f32,
        position: u32,
        /// 比这个距离近的点算在凸包上；允许误差的下限
        coplanar_distance: f32,
    };

    /// 在凸包外面最远的点离凸包多远（构建精度的检查）。
    pub fn maxError(b: *const Self) MaxError {
        const coplanar_d = b.coplanarDistance();
        var max_err: f32 = 0;
        var max_face: u32 = none;
        var max_point: u32 = none;
        for (b.positions, 0..) |v, i| {
            // 取所有面里离边最近的：可能有几个几乎共面的面，点在一个面外却在另一个里
            var min_edge_sq = std.math.floatMax(f32);
            var min_edge_face: u32 = none;
            for (b.faces.items) |f| {
                const fc = b.face(f);
                const n_len = math.length(fc.normal);
                std.debug.assert(n_len > 0);
                const plane_d = math.dot(fc.normal, v - fc.centroid) / n_len;
                if (plane_d > -coplanar_slop_factor * coplanar_d) {
                    const ed = b.distanceToEdgeSq(v, f);
                    if (ed < min_edge_sq) {
                        min_edge_sq = ed;
                        min_edge_face = f;
                    }
                    if (ed == 0 and plane_d > max_err) {
                        max_err = plane_d;
                        max_face = f;
                        max_point = @intCast(i);
                    }
                }
            }
            const min_edge = @sqrt(min_edge_sq);
            if (min_edge_face != none and min_edge > max_err) {
                max_err = min_edge;
                max_face = min_edge_face;
                max_point = @intCast(i);
            }
        }
        return .{ .face = max_face, .error_distance = max_err, .position = max_point, .coplanar_distance = coplanar_d };
    }
};

/// 二维凸包（只用 x、y）。idx1、idx2、idx3 是初始的三角形（任意顺序）；结果是逆时针的顶点下标。
pub fn buildHull2d(gpa: Allocator, positions: []const Vec3, idx1_in: u32, idx2_in: u32, idx3: u32, max_vertices: usize, tolerance: f32, out: *std.ArrayList(u32)) Allocator.Error!enum { success, max_vertices_reached } {
    const Edge2 = struct {
        normal: Vec3 = @splat(0),
        center: Vec3 = @splat(0),
        conflict: std.ArrayList(u32) = .empty,
        prev: u32 = none,
        next: u32 = none,
        start: u32,
        furthest_dist_sq: f32 = 0,
        alive: bool = true,
    };
    var pool: std.ArrayList(Edge2) = .empty;
    defer {
        for (pool.items) |*e| e.conflict.deinit(gpa);
        pool.deinit(gpa);
    }
    const S = struct {
        fn calc(p: []Edge2, pos: []const Vec3, e: u32) void {
            const p1 = pos[p[e].start];
            const p2 = pos[p[p[e].next].start];
            p[e].center = (p1 + p2) * @as(Vec3, @splat(0.5));
            // 外法线：(edge.y, -edge.x)，使 (normal × edge).z > 0
            const d = p2 - p1;
            p[e].normal = .{ d[1], -d[0], 0 };
        }
        fn assign(g: Allocator, p: []Edge2, pos: []const Vec3, idx: u32, edges: []const u32) Allocator.Error!void {
            const point = pos[idx];
            var best: u32 = none;
            var best_d: f32 = 0;
            for (edges) |e| {
                const d = math.dot(p[e].normal, point - p[e].center);
                if (d > 0) {
                    const dsq = d * d / math.lengthSq(p[e].normal);
                    if (dsq > best_d) {
                        best = e;
                        best_d = dsq;
                    }
                }
            }
            if (best == none) return;
            const be = &p[best];
            if (best_d > be.furthest_dist_sq) {
                be.furthest_dist_sq = best_d;
                try be.conflict.append(g, idx);
            } else try be.conflict.insert(g, be.conflict.items.len - 1, idx);
        }
        fn facing(p: []const Edge2, e: u32, point: Vec3) bool {
            return math.dot(p[e].normal, point - p[e].center) > 0;
        }
    };
    out.clearRetainingCapacity();
    var vmax: Vec3 = @splat(0);
    for (positions) |v| vmax = @max(vmax, @abs(v));
    const colinear = 2 * flt_eps * (vmax[0] + vmax[1]);
    const tol_sq = @max(colinear * colinear, tolerance * tolerance);

    var idx1 = idx1_in;
    var idx2 = idx2_in;
    if (math.cross(positions[idx2] - positions[idx1], positions[idx3] - positions[idx1])[2] < 0) std.mem.swap(u32, &idx1, &idx2);
    try pool.appendSlice(gpa, &.{ .{ .start = idx1, .next = 1, .prev = 2 }, .{ .start = idx2, .next = 2, .prev = 0 }, .{ .start = idx3, .next = 0, .prev = 1 } });
    var first: u32 = 0;
    var num_edges: usize = 3;
    for (0..3) |e| S.calc(pool.items, positions, @intCast(e));
    for (0..positions.len) |i| if (i != idx1 and i != idx2 and i != idx3) try S.assign(gpa, pool.items, positions, @intCast(i), &.{ 0, 1, 2 });

    var result: @typeInfo(@typeInfo(@TypeOf(buildHull2d)).@"fn".return_type.?).error_union.payload = .success;
    while (true) {
        if (num_edges >= max_vertices) {
            result = .max_vertices_reached;
            break;
        }
        // 找冲突列表里有最远点的边
        var best: u32 = none;
        var best_d: f32 = 0;
        var e = first;
        while (true) {
            if (pool.items[e].furthest_dist_sq > best_d) {
                best_d = pool.items[e].furthest_dist_sq;
                best = e;
            }
            e = pool.items[e].next;
            if (e == first) break;
        }
        if (best == none or best_d < tol_sq) break; // 没有比容差远的点了
        const point_idx = pool.items[best].conflict.pop().?;
        const point = positions[point_idx];
        // 要去掉的边的范围（从 first_e 到 last_e）
        var first_e = best;
        while (true) {
            const prev = pool.items[first_e].prev;
            if (!S.facing(pool.items, prev, point)) break;
            first_e = prev;
            if (first_e == best) break;
        }
        var last_e = best;
        while (true) {
            const next = pool.items[last_e].next;
            if (!S.facing(pool.items, next, point)) break;
            last_e = next;
            if (last_e == best) break;
        }
        // 新边
        const e1: u32 = @intCast(pool.items.len);
        const e2 = e1 + 1;
        const before = pool.items[first_e].prev;
        const after = pool.items[last_e].next;
        try pool.appendSlice(gpa, &.{ .{ .start = pool.items[first_e].start, .next = e2, .prev = before }, .{ .start = point_idx, .prev = e1, .next = after } });
        pool.items[before].next = e1;
        pool.items[after].prev = e2;
        first = e1; // 原来的 first 可能被删，换成新边
        num_edges += 2;
        S.calc(pool.items, positions, e1);
        S.calc(pool.items, positions, e2);
        // 去掉旧边，它们的冲突点重新分给新边
        while (true) {
            const next = pool.items[first_e].next;
            const conflict = pool.items[first_e].conflict.items;
            for (conflict) |k| try S.assign(gpa, pool.items, positions, k, &.{ e1, e2 });
            pool.items[first_e].alive = false;
            pool.items[first_e].conflict.clearRetainingCapacity();
            num_edges -= 1;
            if (first_e == last_e) break;
            first_e = next;
        }
    }
    try out.ensureTotalCapacity(gpa, num_edges);
    var e = first;
    while (true) {
        out.appendAssumeCapacity(pool.items[e].start);
        e = pool.items[e].next;
        if (e == first) break;
    }
    return result;
}

// ─── 测试（移植自 UnitTests/Geometry/ConvexHullBuilderTest.cpp） ───

const testing = std.testing;
const tol = 1.0e-3;
const unlimited = std.math.maxInt(usize);

fn buildFrom(positions: []const Vec3) !struct { b: ConvexHullBuilder, r: Result } {
    var b: ConvexHullBuilder = .init(testing.allocator, positions);
    const r = try b.build(unlimited, tol);
    return .{ .b = b, .r = r };
}

test "凸包：点太少、点重合、一条线都是退化的" {
    var pts: std.ArrayList(Vec3) = .empty;
    defer pts.deinit(testing.allocator);
    try pts.append(testing.allocator, .{ 1, 2, 3 });
    var b: ConvexHullBuilder = .init(testing.allocator, pts.items);
    try testing.expectEqual(Result.too_few_points, try b.build(unlimited, tol));
    b.deinit();
    try pts.append(testing.allocator, .{ 1 + 0.5 * tol, 2, 3 });
    b = .init(testing.allocator, pts.items);
    try testing.expectEqual(Result.too_few_points, try b.build(unlimited, tol));
    b.deinit();
    try pts.append(testing.allocator, .{ 1, 2 + 0.5 * tol, 3 });
    b = .init(testing.allocator, pts.items);
    try testing.expectEqual(Result.degenerate, try b.build(unlimited, tol));
    b.deinit();
    try pts.append(testing.allocator, .{ 1, 2, 3 + 0.5 * tol });
    b = .init(testing.allocator, pts.items);
    try testing.expectEqual(Result.degenerate, try b.build(unlimited, tol));
    b.deinit();

    var line: [11]Vec3 = undefined;
    for (&line, 0..) |*p, i| p.* = .{ 0.1 * @as(f32, @floatFromInt(i)), 0, 0 };
    var r = try buildFrom(&line);
    defer r.b.deinit();
    try testing.expectEqual(Result.degenerate, r.r);
}

test "凸包：二维（三角形、带内部点的矩形、带内部点的圆盘）" {
    {
        const pts = [_]Vec3{ .{ -1, 0, -1 }, .{ 1, 0, -1 }, .{ -1, 0, 1 } };
        var r = try buildFrom(&pts);
        defer r.b.deinit();
        try testing.expectEqual(Result.success, r.r);
        try testing.expectEqual(3, try r.b.numVerticesUsed());
        try testing.expectEqual(2, r.b.faces.items.len);
        try testing.expect(r.b.containsFace(&.{ 0, 1, 2 }));
        try testing.expect(r.b.containsFace(&.{ 2, 1, 0 }));
    }
    {
        var pts: [100]Vec3 = undefined;
        for (0..10) |x| for (0..10) |z| {
            pts[x * 10 + z] = .{ 0.1 * @as(f32, @floatFromInt(x)), 0, 0.2 * @as(f32, @floatFromInt(z)) };
        };
        var r = try buildFrom(&pts);
        defer r.b.deinit();
        try testing.expectEqual(Result.success, r.r);
        try testing.expectEqual(4, try r.b.numVerticesUsed());
        try testing.expectEqual(2, r.b.faces.items.len);
        try testing.expect(r.b.containsFace(&.{ 0, 9, 99, 90 }));
        try testing.expect(r.b.containsFace(&.{ 90, 99, 9, 0 }));
    }
    {
        var pts: [100]Vec3 = undefined;
        for (0..10) |ri| for (0..10) |phi| {
            const fr = 2 * @as(f32, @floatFromInt(ri));
            const fphi = 2 * std.math.pi * @as(f32, @floatFromInt(phi)) / 10;
            pts[ri * 10 + phi] = .{ fr * @cos(fphi), fr * @sin(fphi), 0 };
        };
        var r = try buildFrom(&pts);
        defer r.b.deinit();
        try testing.expectEqual(Result.success, r.r);
        try testing.expectEqual(10, try r.b.numVerticesUsed());
        try testing.expectEqual(2, r.b.faces.items.len);
        try testing.expect(r.b.containsFace(&.{ 90, 91, 92, 93, 94, 95, 96, 97, 98, 99 }));
        try testing.expect(r.b.containsFace(&.{ 99, 98, 97, 96, 95, 94, 93, 92, 91, 90 }));
    }
}

test "凸包：三维（带内部点的长方体、带内部点的球）" {
    {
        var pts: [1000]Vec3 = undefined;
        for (0..10) |x| for (0..10) |y| for (0..10) |z| {
            pts[x * 100 + y * 10 + z] = .{ 0.1 * @as(f32, @floatFromInt(x)), 1 + 0.2 * @as(f32, @floatFromInt(y)), 2 * 0.3 * @as(f32, @floatFromInt(z)) };
        };
        var r = try buildFrom(&pts);
        defer r.b.deinit();
        try testing.expectEqual(Result.success, r.r);
        try testing.expectEqual(8, try r.b.numVerticesUsed());
        try testing.expectEqual(6, r.b.faces.items.len);
        try testing.expect(r.b.containsFace(&.{ 0, 9, 99, 90 }));
        try testing.expect(r.b.containsFace(&.{ 0, 90, 990, 900 }));
        try testing.expect(r.b.containsFace(&.{ 900, 990, 999, 909 }));
        try testing.expect(r.b.containsFace(&.{ 9, 909, 999, 99 }));
        try testing.expect(r.b.containsFace(&.{ 90, 99, 999, 990 }));
        try testing.expect(r.b.containsFace(&.{ 0, 900, 909, 9 }));
        const cv = r.b.centerOfMassAndVolume();
        try testing.expectApproxEqAbs(0.9 * 1.8 * 5.4, cv.volume, 1e-3);
    }
    {
        var pts: [1000]Vec3 = undefined;
        for (0..10) |ri| for (0..10) |phi| for (0..10) |theta| {
            const fr = 2 * @as(f32, @floatFromInt(ri));
            const fphi = 2 * std.math.pi * @as(f32, @floatFromInt(phi)) / 10;
            const ftheta = std.math.pi * @as(f32, @floatFromInt(theta)) / 9;
            pts[ri * 100 + phi * 10 + theta] = .{ fr * @sin(ftheta) * @cos(fphi), fr * @sin(ftheta) * @sin(fphi), fr * @cos(ftheta) };
        };
        var r = try buildFrom(&pts);
        defer r.b.deinit();
        try testing.expectEqual(Result.success, r.r);
        try testing.expectEqual(82, try r.b.numVerticesUsed()); // 两极各有 10 个重合的点
        const e = r.b.maxError();
        try testing.expect(e.error_distance < @max(e.coplanar_distance, tol));
    }
}

fn randomUnit(r: std.Random) Vec3 {
    const z = r.float(f32) * 2 - 1;
    const rr = @sqrt(1 - z * z);
    const theta = r.float(f32) * 2 * std.math.pi;
    return .{ rr * @sin(theta), rr * @cos(theta), z };
}

test "凸包：随机点云（含靠得很近的点和共线的点）误差在容差内" {
    var prng: std.Random.DefaultPrng = .init(0x1ee7c0de);
    const r = prng.random();
    var pts: std.ArrayList(Vec3) = .empty;
    defer pts.deinit(testing.allocator);
    for (0..100) |_| {
        const start = 0.1 + r.float(f32) * 0.4;
        const range = 0.1 + r.float(f32) * 1.9;
        const scale: Vec3 = .{ 0.1 + r.float(f32) * 0.9, 0.1 + r.float(f32) * 0.9, 0.1 + r.float(f32) * 0.9 };
        pts.clearRetainingCapacity();
        for (0..100) |_| {
            const p1 = math.scale(randomUnit(r), start + r.float(f32) * range) * scale;
            try pts.append(testing.allocator, p1);
            try pts.append(testing.allocator, p1 + math.scale(randomUnit(r), tol * r.float(f32) * 2)); // 很近的点
            const f = r.float(f32);
            const other = pts.items[r.uintLessThan(usize, pts.items.len)];
            const p3 = math.scale(p1, f) + math.scale(other, 1 - f); // 两点连线上的点
            try pts.append(testing.allocator, p3);
            try pts.append(testing.allocator, p3 + math.scale(randomUnit(r), tol * r.float(f32) * 2));
        }
        var res = try buildFrom(pts.items);
        defer res.b.deinit();
        try testing.expectEqual(Result.success, res.r);
        const e = res.b.maxError();
        try testing.expect(e.error_distance < @max(e.coplanar_distance, 1.2 * tol));
    }
}

test "凸包：边界情况（两个几乎共面的面、几乎共面的点）" {
    const sets = [_][]const Vec3{
        &.{ .{ -0.020472288, -0.195635557, 0.308015466 }, .{ 0.136248738, 0.633286834, 0.135366619 }, .{ 0.286418647, -0.228475571, 0.308084548 }, .{ -0.267285109, 1.024676085, 0.308042824 }, .{ 0.396568149, -0.971658647, 0.308055162 }, .{ 0.321081549, -1.024676085, 0.308036327 }, .{ 0.034643859, -0.404506862, 0.308015764 }, .{ 0.189224690, -0.252762139, 0.308060408 } },
        &.{ .{ 0.917345762, 0.157111734, 1.650970459 }, .{ -0.098074198, 0.157116055, 0.664742708 }, .{ 1.777100325, 0.157112047, 1.238879442 }, .{ 2.114324570, 0.157112464, 0.780688763 }, .{ 1.926570415, 0.157114446, 0.240761161 }, .{ -1.045998096, 0.157108605, 1.548911095 }, .{ -1.820045233, 0.157106474, 1.050360918 }, .{ -1.918573976, 0.157108605, 0.039246202 }, .{ 0.042619467, 0.157113969, -1.405336142 }, .{ 0.575986624, 0.157114401, -1.370834589 }, .{ 1.402592659, 0.157115221, -0.834864557 }, .{ 1.110557318, 0.157113969, -1.336267948 }, .{ 1.689781666, 0.157115355, -0.308773756 }, .{ 2.205337524, 0.157113209, -0.281754494 }, .{ -1.346967936, 0.157110974, -0.978962541 }, .{ -1.346967936, 0.157110974, -0.978962541 }, .{ -2.085033417, 0.157106936, -0.506602883 }, .{ -0.981224537, 0.157110706, -1.445893764 }, .{ -0.481085658, 0.157112658, -1.426232934 }, .{ -0.981224537, 0.157110706, -1.445893764 } },
    };
    for (sets) |pts| {
        var r = try buildFrom(pts);
        defer r.b.deinit();
        try testing.expectEqual(Result.success, r.r);
        const e = r.b.maxError();
        try testing.expect(e.error_distance < @max(e.coplanar_distance, 1.2 * tol));
    }
}
