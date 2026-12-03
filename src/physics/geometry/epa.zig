//! EPA（Expanding Polytope Algorithm）：两个凸体穿透时求最小穿透方向和两边的接触点。
//! 从 GJK 结束时包含原点的单纯形出发，不断在离原点最近的面的法线方向取闵可夫斯基差的支撑点、扩大凸包，
//! 直到最近的面不再变近。按 Gino van den Bergen《Proximity Queries and Penetration Depth Computation on 3D Game Objects》，
//! 但加点时删掉所有朝向新点的面重建凸包（不按文中那样拆分三角形，避免细长三角形）。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/EPAPenetrationDepth.h、EPAConvexHullBuilder.h（MIT）。
//! 和上游的不同：三角形用固定数组 + u16 下标（上游是指针 + 空闲链表），语义相同，不怕结构体被移动。
const std = @import("std");
const math = @import("core").math;
const gjk_mod = @import("gjk.zig");
const cs = @import("convex_support.zig");
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;

const flt_eps = std.math.floatEps(f32);
const big = std.math.floatMax(f32);
const zero: Vec3 = @splat(0);

// 欧拉示性数：顶点 - 边 + 面 = 2；全是三角形且每条边两个面共用，边 = 面·3/2，所以顶点 ≈ 面/2
pub const max_triangles = 256;
pub const max_points = max_triangles / 2;
const max_edge_length = 128;
/// 面积小于这个的三角形不进优先队列
const min_triangle_area = 1.0e-10;
/// 判断点在三角形内部的重心坐标余量
const barycentric_eps = 1.0e-3;
const max_points_to_include_origin = 32;

const none: u16 = std.math.maxInt(u16);

const Edge = struct {
    /// 相邻的三角形（none 表示没连）
    neighbour: u16 = none,
    /// 对方哪条边连着这条边
    neighbour_edge: u8 = 0,
    /// 这条边起点在点表里的下标
    start: u8,
};

const Triangle = struct {
    edge: [3]Edge,
    /// 法线，长度是面积的 2 倍
    normal: Vec3,
    centroid: Vec3,
    /// 原点到三角形所在平面的距离平方，带符号：负的表示原点在正面一侧
    closest_len_sq: f32 = big,
    /// 最近点的重心坐标：lambda_rel_0 时是 y0 + l0(y1 - y0) + l1(y2 - y0)，否则 y1 + l0(y0 - y1) + l1(y2 - y1)
    lambda: [2]f32 = .{ 0, 0 },
    lambda_rel_0: bool = false,
    /// 原点到这个三角形的最近点在内部
    interior: bool = false,
    removed: bool = false,
    /// 进过优先队列（弹出后仍为 true：由主循环负责释放）
    in_queue: bool = false,

    fn init(idx0: u8, idx1: u8, idx2: u8, positions: []const Vec3) Triangle {
        std.debug.assert(idx0 != idx1 and idx0 != idx2 and idx1 != idx2);
        const y0 = positions[idx0];
        const y1 = positions[idx1];
        const y2 = positions[idx2];
        var t: Triangle = .{
            .edge = .{ .{ .start = idx0 }, .{ .start = idx1 }, .{ .start = idx2 } },
            .normal = undefined,
            .centroid = (y0 + y1 + y2) / @as(Vec3, @splat(3)),
        };
        const y10 = y1 - y0;
        const y20 = y2 - y0;
        const y21 = y2 - y1;
        // 用最短的两条边算法线最准（https://box2d.org/posts/2014/01/troublesome-triangle/）
        const y20_sq = math.dot(y20, y20);
        const y21_sq = math.dot(y21, y21);
        if (y20_sq < y21_sq) {
            t.normal = math.crossPrecise(y10, y20);
            const n_len_sq = math.lengthSq(t.normal);
            if (n_len_sq > min_triangle_area) {
                // 距离 = (重心 - 原点)·n/|n|，保留符号以判断原点在哪一侧；比先算重心坐标再合成准得多
                const c_dot_n = math.dot(t.centroid, t.normal);
                t.closest_len_sq = @abs(c_dot_n) * c_dot_n / n_len_sq;
                // v = y0 + l0·y10 + l1·y20，v·y10 = v·y20 = 0，克莱姆法则解
                const y10_sq = math.lengthSq(y10);
                const y10_y20 = math.dot(y10, y20);
                const det = math.differenceOfProducts(y10_sq, y20_sq, y10_y20, y10_y20);
                if (det > 0) { // det == 0 说明线性相关、三角形退化
                    const y0_y10 = math.dot(y0, y10);
                    const y0_y20 = math.dot(y0, y20);
                    const l0 = math.differenceOfProducts(y10_y20, y0_y20, y20_sq, y0_y10) / det;
                    const l1 = math.differenceOfProducts(y10_y20, y0_y10, y10_sq, y0_y20) / det;
                    t.lambda = .{ l0, l1 };
                    t.lambda_rel_0 = true;
                    // 共面的多个三角形里只有一个把原点投影包在内部，只有它进队列（接触点最准）
                    t.interior = l0 > -barycentric_eps and l1 > -barycentric_eps and l0 + l1 < 1 + barycentric_eps;
                }
            }
        } else {
            t.normal = math.crossPrecise(y10, y21);
            const n_len_sq = math.lengthSq(t.normal);
            if (n_len_sq > min_triangle_area) {
                const c_dot_n = math.dot(t.centroid, t.normal);
                t.closest_len_sq = @abs(c_dot_n) * c_dot_n / n_len_sq;
                // 以 y1 为参考点：v = y1 + l0·(y0 - y1) + l1·y21
                const y10_sq = math.lengthSq(y10);
                const y10_y21 = math.dot(y10, y21);
                const det = math.differenceOfProducts(y10_sq, y21_sq, y10_y21, y10_y21);
                if (det > 0) {
                    const y1_y10 = math.dot(y1, y10);
                    const y1_y21 = math.dot(y1, y21);
                    const l0 = math.differenceOfProducts(y21_sq, y1_y10, y10_y21, y1_y21) / det;
                    const l1 = math.differenceOfProducts(y10_y21, y1_y10, y10_sq, y1_y21) / det;
                    t.lambda = .{ l0, l1 };
                    t.lambda_rel_0 = false;
                    t.interior = l0 > -barycentric_eps and l1 > -barycentric_eps and l0 + l1 < 1 + barycentric_eps;
                }
            }
        }
        return t;
    }

    fn isFacing(t: *const Triangle, p: Vec3) bool {
        std.debug.assert(!t.removed);
        return math.dot(t.normal, p - t.centroid) > 0;
    }

    fn isFacingOrigin(t: *const Triangle) bool {
        std.debug.assert(!t.removed);
        return math.dot(t.normal, t.centroid) < 0;
    }

    fn nextEdge(t: *const Triangle, i: usize) *const Edge {
        return &t.edge[(i + 1) % 3];
    }
};

const EdgeList = struct {
    items: [max_edge_length]Edge = undefined,
    len: usize = 0,
};

const NewTriangles = struct {
    items: [max_edge_length]u16 = undefined,
    len: usize = 0,
};

/// EPA 专用的凸包构建：为速度牺牲一点精度，数值上出现缺陷就放弃。
const Hull = struct {
    positions: []const Vec3,
    tris: [max_triangles]Triangle = undefined,
    free_head: u16 = none,
    high_water: u16 = 0,
    /// 按 closest_len_sq 的小顶堆（堆顶最近）
    queue: [max_triangles]u16 = undefined,
    queue_len: usize = 0,

    fn tri(h: *Hull, i: u16) *Triangle {
        return &h.tris[i];
    }

    fn create(h: *Hull, k0: u8, k1: u8, k2: u8) ?u16 {
        var idx: u16 = undefined;
        if (h.free_head != none) {
            idx = h.free_head;
            // 空闲的三角形把下一个空闲下标存在 edge[0].neighbour
            h.free_head = h.tris[idx].edge[0].neighbour;
        } else {
            if (h.high_water >= max_triangles) return null;
            idx = h.high_water;
            h.high_water += 1;
        }
        h.tris[idx] = .init(k0, k1, k2, h.positions);
        return idx;
    }

    fn free(h: *Hull, idx: u16) void {
        const t = &h.tris[idx];
        std.debug.assert(t.removed);
        for (t.edge) |e| std.debug.assert(e.neighbour == none);
        t.edge[0].neighbour = h.free_head;
        h.free_head = idx;
    }

    fn link(h: *Hull, t1: u16, e1: u8, t2: u16, e2: u8) void {
        const a = &h.tris[t1].edge[e1];
        const b = &h.tris[t2].edge[e2];
        std.debug.assert(a.neighbour == none and b.neighbour == none);
        std.debug.assert(a.start == h.tris[t2].nextEdge(e2).start);
        std.debug.assert(b.start == h.tris[t1].nextEdge(e1).start);
        a.neighbour = t2;
        a.neighbour_edge = e2;
        b.neighbour = t1;
        b.neighbour_edge = e1;
    }

    fn unlink(h: *Hull, idx: u16) void {
        for (&h.tris[idx].edge, 0..) |*e, i| {
            if (e.neighbour == none) continue;
            const ne = &h.tris[e.neighbour].edge[e.neighbour_edge];
            std.debug.assert(ne.neighbour == idx and ne.neighbour_edge == i);
            ne.neighbour = none;
            e.neighbour = none;
        }
        // 不在队列里的可以马上释放（在队列里的等弹出时再释放，免得重建堆）
        if (!h.tris[idx].in_queue) h.free(idx);
    }

    fn less(h: *const Hull, a: u16, b: u16) bool {
        return h.tris[a].closest_len_sq < h.tris[b].closest_len_sq;
    }

    fn queuePush(h: *Hull, idx: u16) void {
        std.debug.assert(h.queue_len < max_triangles);
        h.tris[idx].in_queue = true;
        var cur = h.queue_len;
        h.queue[cur] = idx;
        h.queue_len += 1;
        while (cur > 0) {
            const parent = (cur - 1) >> 1;
            if (!h.less(h.queue[cur], h.queue[parent])) break;
            std.mem.swap(u16, &h.queue[cur], &h.queue[parent]);
            cur = parent;
        }
    }

    fn queuePeek(h: *const Hull) u16 {
        return h.queue[0];
    }

    fn queuePop(h: *Hull) u16 {
        const top = h.queue[0];
        h.queue_len -= 1;
        h.queue[0] = h.queue[h.queue_len];
        var cur: usize = 0;
        while (true) {
            var best = cur;
            const l = 2 * cur + 1;
            if (l < h.queue_len and h.less(h.queue[l], h.queue[best])) best = l;
            if (l + 1 < h.queue_len and h.less(h.queue[l + 1], h.queue[best])) best = l + 1;
            if (best == cur) break;
            std.mem.swap(u16, &h.queue[cur], &h.queue[best]);
            cur = best;
        }
        return top;
    }

    fn hasNext(h: *const Hull) bool {
        return h.queue_len > 0;
    }

    /// 用三个点建两个背靠背的三角形。
    fn initialize(h: *Hull, k1: u8, k2: u8, k3: u8) void {
        h.free_head = none;
        h.high_water = 0;
        h.queue_len = 0;
        const t1 = h.create(k1, k2, k3).?;
        const t2 = h.create(k1, k3, k2).?;
        h.link(t1, 0, t2, 2);
        h.link(t1, 1, t2, 1);
        h.link(t1, 2, t2, 0);
        h.queuePush(t1);
        h.queuePush(t2);
    }

    /// pos 在哪个三角形前面最远（只对用 FLT_MAX 加进来的点成立：所有三角形都在队列里）。
    fn findFacing(h: *Hull, pos: Vec3) ?u16 {
        var best: ?u16 = null;
        var best_dist_sq: f32 = 0;
        for (h.queue[0..h.queue_len]) |idx| {
            const t = &h.tris[idx];
            if (t.removed) continue;
            const d = math.dot(t.normal, pos - t.centroid);
            if (d > 0) {
                const dist_sq = d * d / math.lengthSq(t.normal);
                if (dist_sq > best_dist_sq) {
                    best = idx;
                    best_dist_sq = dist_sq;
                }
            }
        }
        return best;
    }

    /// 把点 idx 加进凸包：删掉所有朝向它的三角形，沿边界补新三角形。
    fn addPoint(h: *Hull, facing: u16, idx: u8, closest_dist_sq: f32, out: *NewTriangles) bool {
        const pos = h.positions[idx];
        var edges: EdgeList = .{};
        if (!h.findEdge(facing, pos, &edges)) return false;
        const n = edges.len;
        for (0..n) |i| {
            const nt = h.create(edges.items[i].start, edges.items[(i + 1) % n].start, idx) orelse return false;
            out.items[out.len] = nt;
            out.len += 1;
            const t = &h.tris[nt];
            // 主算法只要最近点在内部且更近的；原点还没包进凸包时要 closest_len_sq < 0 的
            if ((t.interior and t.closest_len_sq < closest_dist_sq) or t.closest_len_sq < 0) h.queuePush(nt);
        }
        for (0..n) |i| {
            h.link(out.items[i], 0, edges.items[i].neighbour, edges.items[i].neighbour_edge);
            h.link(out.items[i], 1, out.items[(i + 1) % n], 2);
        }
        return true;
    }

    /// 从一个朝向 vertex 的三角形出发，找出朝向它的区域的边界（边界外的三角形不朝向它），
    /// 朝向它的三角形都标记删除并断开连接。用自己的栈代替递归。
    fn findEdge(h: *Hull, facing: u16, vertex: Vec3, out: *EdgeList) bool {
        std.debug.assert(out.len == 0);
        std.debug.assert(h.tris[facing].isFacing(vertex));
        h.tris[facing].removed = true;
        const Entry = struct { tri: u16, edge: u8, iter: i8 };
        var stack: [max_edge_length]Entry = undefined;
        var top: isize = 0;
        stack[0] = .{ .tri = facing, .edge = 0, .iter = -1 }; // 从边 0 开始（用前先加一）
        // 下一条边应当从哪个点开始；对不上说明出现了"岛"：新点离凸包太近，几乎共面的三角形有的算前有的算后，到了数值精度极限
        var next_expected: i32 = -1;
        while (true) {
            const cur = &stack[@intCast(top)];
            cur.iter += 1;
            if (cur.iter >= 3) {
                h.unlink(cur.tri);
                top -= 1;
                if (top < 0) break;
            } else {
                const e = h.tris[cur.tri].edge[(cur.edge + @as(u8, @intCast(cur.iter))) % 3];
                if (e.neighbour == none) continue;
                const n = &h.tris[e.neighbour];
                if (n.removed) continue;
                if (n.isFacing(vertex)) {
                    n.removed = true;
                    top += 1;
                    std.debug.assert(top < max_edge_length);
                    // 刚从这条边过来，不用再测它：iter 从 0 开始、用前加一
                    stack[@intCast(top)] = .{ .tri = e.neighbour, .edge = e.neighbour_edge, .iter = 0 };
                } else {
                    if (e.start != next_expected and next_expected != -1) return false;
                    next_expected = n.edge[e.neighbour_edge].start;
                    if (out.len >= max_edge_length) return false;
                    out.items[out.len] = e;
                    out.len += 1;
                }
            }
        }
        std.debug.assert(out.len == 0 or out.items[0].start == next_expected);
        // 两个背靠背的三角形加一个在平面上的点时，有时两个都算朝向它、全被删掉，边界为空：
        // 加点失败，结果是报告没有碰撞（只在一点接触，穿透为 0）
        return out.len >= 3;
    }
};

/// EPA 用的支撑点表。
const SupportPoints = struct {
    y: [max_points]Vec3 = undefined,
    p: [max_points]Vec3 = undefined,
    q: [max_points]Vec3 = undefined,
    len: usize = 0,

    fn add(s: *SupportPoints, a: anytype, b: anytype, dir: Vec3) struct { w: Vec3, idx: u8 } {
        std.debug.assert(s.len < max_points);
        const p = a.support(dir);
        const q = b.support(-dir);
        const i = s.len;
        s.y[i] = p - q;
        s.p[i] = p;
        s.q[i] = q;
        s.len += 1;
        return .{ .w = s.y[i], .idx = @intCast(i) };
    }
};

pub const Status = enum {
    /// 不碰撞（点无效）
    not_colliding,
    /// 碰撞且在凸半径之内，点有效
    colliding,
    /// 穿透超过了凸半径，要接着调 `stepEpa` 算实际的穿透深度
    indeterminate,
};

pub const Penetration = struct {
    /// 把 B 挪出碰撞的最短方向（长度无意义；`stepEpa` 返回时是原点到最近面的向量）
    v: Vec3,
    /// A 上穿透最少的点；|b - a| 是穿透深度
    a: Vec3,
    b: Vec3,
};

pub const Epa = struct {
    gjk: gjk_mod.Gjk = .{},
    /// 传给 GJK 的容差（断言用）
    gjk_tolerance: f32 = 0,

    /// 第一步（GJK）：`a_ex`、`b_ex` 是不含凸半径的凸体。v 传上次返回的值或 (1, 0, 0)（不能是零），
    /// 返回时是把 B 挪出碰撞的方向。`colliding` 时 out 里的点有效（已按凸半径修正）。
    pub fn stepGjk(e: *Epa, a_ex: anytype, radius_a: f32, b_ex: anytype, radius_b: f32, tolerance: f32, v: *Vec3, out: *Penetration) Status {
        e.gjk_tolerance = tolerance;
        // v 不能是零：只要闵可夫斯基差表面上的点。这里断言失败多半是网格里有退化的三角形
        std.debug.assert(!math.isNearZero(v.*, 1.0e-12));
        const r = radius_a + radius_b;
        const r_sq = r * r;
        const c = e.gjk.closestPoints(a_ex, b_ex, tolerance, r_sq, v);
        if (c.dist_sq > r_sq) return .not_colliding;
        if (c.dist_sq > 0) {
            // 在凸半径里碰撞：用凸半径修正接触点（|v|² 就是距离平方）
            const v_len = @sqrt(c.dist_sq);
            out.* = .{ .v = v.*, .a = c.a + math.scale(v.*, radius_a / v_len), .b = c.b - math.scale(v.*, radius_b / v_len) };
            return .colliding;
        }
        return .indeterminate;
    }

    /// 第二步（EPA）：`a_in`、`b_in` 是含凸半径的凸体。tolerance：距离平方的变化小于 tolerance·当前穿透² 就停
    ///（不小于 FLT_EPSILON）。不碰撞时返回 null。
    pub fn stepEpa(e: *Epa, a_in: anytype, b_in: anytype, tolerance: f32) ?Penetration {
        std.debug.assert(tolerance >= flt_eps);
        var sp: SupportPoints = .{};
        const simplex = e.gjk.simplex();
        sp.len = simplex.y.len;
        @memcpy(sp.y[0..sp.len], simplex.y);
        @memcpy(sp.p[0..sp.len], simplex.p);
        @memcpy(sp.q[0..sp.len], simplex.q);

        // 补到至少 3～4 个点
        switch (sp.len) {
            1 => {
                // 一个点（一定在原点）没用：换成四个方向的支撑点围成包住原点的四面体
                std.debug.assert(math.isNearZero(sp.y[0], e.gjk_tolerance * e.gjk_tolerance));
                sp.len = 0;
                _ = sp.add(a_in, b_in, .{ 0, 1, 0 });
                _ = sp.add(a_in, b_in, .{ -1, -1, -1 });
                _ = sp.add(a_in, b_in, .{ 1, -1, -1 });
                _ = sp.add(a_in, b_in, .{ 0, -1, 1 });
            },
            2 => {
                // 两个点：取垂直轴绕连线每次转 120°，再加三个
                const axis = math.normalize(sp.y[1] - sp.y[0]);
                const rot = math.Quat.fromAxisAngle(axis, std.math.degreesToRadians(120.0));
                const d1 = math.normalizedPerpendicular(axis);
                const d2 = rot.rotate(d1);
                const d3 = rot.rotate(d2);
                _ = sp.add(a_in, b_in, d1);
                _ = sp.add(a_in, b_in, d2);
                _ = sp.add(a_in, b_in, d3);
            },
            else => {},
        }

        std.debug.assert(sp.len >= 3);
        var hull: Hull = .{ .positions = sp.y[0..] };
        hull.initialize(0, 1, 2);
        for (3..sp.len) |i| {
            if (hull.findFacing(sp.y[i])) |t| {
                var nt: NewTriangles = .{};
                // 加点失败恢复不了（旧三角形已经断开）。形状只在一点或一个面上接触时会这样：当作不碰撞
                if (!hull.addPoint(t, @intCast(i), big, &nt)) return null;
            }
        }

        // 把原点包进凸包
        while (true) {
            const t_idx = hull.queuePeek();
            const t = hull.tri(t_idx);
            // 队列是堆，删掉的三角形不提前取出（要重建堆），轮到时再释放
            if (t.removed) {
                _ = hull.queuePop();
                if (!hull.hasNext()) return null; // 三角形用完还没包住原点：穿透很小，当作不碰撞
                hull.free(t_idx);
                continue;
            }
            // 最近的三角形距离不为负：原点在凸包里
            if (t.closest_len_sq >= 0) break;
            _ = hull.queuePop(); // 先取出再加新三角形（可能产生新的最近三角形）
            const s = sp.add(a_in, b_in, t.normal);
            var nt: NewTriangles = .{};
            if (!t.isFacing(s.w) or !hull.addPoint(t_idx, s.idx, big, &nt)) return null;
            std.debug.assert(t.removed);
            hull.free(t_idx);
            if (!hull.hasNext() or sp.len >= max_points_to_include_origin) return null;
        }

        // 主循环
        var closest_dist_sq = big;
        var last: ?u16 = null;
        var flip_v = false;
        while (true) {
            const t_idx = hull.queuePop();
            const t = hull.tri(t_idx);
            if (t.removed) {
                hull.free(t_idx);
            } else {
                // 下一个三角形比最近点还远：找到了
                if (t.closest_len_sq >= closest_dist_sq) break;
                if (last) |l| hull.free(l);
                last = t_idx;
                // 沿法线取支撑点（文中用原点到平面的最近点，原点在平面后方时和法线同向，用法线少算、少丢精度）
                const s = sp.add(a_in, b_in, t.normal);
                const d = math.dot(t.normal, s.w);
                // 反向：找到了分离轴。先缩凸半径再扩回去比原形状大时会这样
                if (d < 0) return null;
                const dist_sq = d * d / math.lengthSq(t.normal);
                if (dist_sq - t.closest_len_sq < t.closest_len_sq * tolerance) break; // 收敛
                closest_dist_sq = @min(closest_dist_sq, dist_sq);
                if (!t.isFacing(s.w)) break; // 三角形认为这个点不在前面：到了数值精度
                var nt: NewTriangles = .{};
                if (!hull.addPoint(t_idx, s.idx, closest_dist_sq, &nt)) break;
                // 凸包开始出现缺陷（新三角形朝向原点）：到了数值精度，停
                const defect = for (nt.items[0..nt.len]) |n| {
                    if (hull.tri(n).isFacingOrigin()) break true;
                } else false;
                if (defect) {
                    // 有缺陷时原点可能被分到了三角形的另一侧：比一比反法线方向的穿透，更小就把结果的符号反过来
                    const w2 = a_in.support(-t.normal) - b_in.support(t.normal);
                    if (-math.dot(t.normal, w2) < d) flip_v = true;
                    break;
                }
            }
            if (!(hull.hasNext() and sp.len < max_points)) break;
        }

        // last 为空：凸包是个平面，没有穿透
        const l = hull.tri(last orelse return null);
        // 穿透向量 = 原点到三角形的最近点
        var v = math.scale(l.normal, math.dot(l.centroid, l.normal) / math.lengthSq(l.normal));
        if (math.isNearZero(v, 1.0e-12)) return null; // 接近零：找不到好的法线，当作不碰撞
        if (flip_v) v = -v;
        const k0 = l.edge[0].start;
        const k1 = l.edge[1].start;
        const k2 = l.edge[2].start;
        const p0 = sp.p[k0];
        const p1 = sp.p[k1];
        const p2 = sp.p[k2];
        const q0 = sp.q[k0];
        const q1 = sp.q[k1];
        const q2 = sp.q[k2];
        const l0 = l.lambda[0];
        const l1 = l.lambda[1];
        return if (l.lambda_rel_0)
            .{ .v = v, .a = p0 + math.scale(p1 - p0, l0) + math.scale(p2 - p0, l1), .b = q0 + math.scale(q1 - q0, l0) + math.scale(q2 - q0, l1) }
        else
            .{ .v = v, .a = p1 + math.scale(p0 - p1, l0) + math.scale(p2 - p1, l1), .b = q1 + math.scale(q0 - q1, l0) + math.scale(q2 - q1, l1) };
    }

    /// 两步合起来（一次把含 / 不含凸半径的支撑函数都给上，比分两步稍慢）。v 要初始化（见 stepGjk）。
    pub fn penetrationDepth(e: *Epa, a_ex: anytype, a_in: anytype, radius_a: f32, b_ex: anytype, b_in: anytype, radius_b: f32, collision_tolerance: f32, penetration_tolerance: f32, v: *Vec3) ?Penetration {
        var out: Penetration = undefined;
        switch (e.stepGjk(a_ex, radius_a, b_ex, radius_b, collision_tolerance, v, &out)) {
            .colliding => return out,
            .not_colliding => return null,
            .indeterminate => {
                const p = e.stepEpa(a_in, b_in, penetration_tolerance) orelse return null;
                v.* = p.v;
                return p;
            },
        }
    }

    pub const CastHit = struct {
        point_a: Vec3,
        point_b: Vec3,
        /// 接触时是接触法线，扫掠开始时就穿透则是穿透轴（从 A 指向 B，长度不是 1）
        normal: Vec3,
    };

    /// 凸体 A 从 start 沿 dir 扫过去和 B 相交吗；命中时 lambda 更新。`return_deepest`：一开始就重叠时跑 EPA 找最深点。
    pub fn castShape(e: *Epa, start: Mat4, dir: Vec3, collision_tolerance: f32, penetration_tolerance: f32, a: anytype, b: anytype, radius_a: f32, radius_b: f32, return_deepest: bool, lambda: *f32) ?CastHit {
        e.gjk_tolerance = collision_tolerance;
        const pa = if (@typeInfo(@TypeOf(a)) == .pointer) a else &a;
        const pb = if (@typeInfo(@TypeOf(b)) == .pointer) b else &b;
        const g = e.gjk.castShapeWithRadius(start, dir, collision_tolerance, pa, pb, radius_a, radius_b, lambda) orelse return null;
        var hit: CastHit = .{ .point_a = g.point_a, .point_b = g.point_b, .normal = g.separating_axis };
        // 接触法线太小：结果不准
        const normal_invalid = math.isNearZero(hit.normal, collision_tolerance * collision_tolerance);
        // 只有 λ = 0 时物体才可能重叠；没有凸半径时 λ = 0 的接触点永远不可信
        if (return_deepest and lambda.* == 0 and (radius_a + radius_b == 0 or normal_invalid)) {
            const add_a = cs.addConvexRadius(pa, radius_a);
            const add_b = cs.addConvexRadius(pb, radius_b);
            const ta = cs.transformed(start, &add_a);
            if (e.stepEpa(ta, add_b, penetration_tolerance)) |p| {
                hit = .{ .point_a = p.a, .point_b = p.b, .normal = p.v };
            } else {
                hit.normal = dir; // 求不出最深点：用 GJK 的点，法线用扫掠方向
            }
        } else if (normal_invalid) {
            hit.normal = dir;
        }
        return hit;
    }
};

// ─── 测试（移植自 UnitTests/Geometry/EPATests.cpp） ───

const testing = std.testing;
const expectClose = @import("../testutil.zig").expectClose;

const Sphere = struct {
    center: Vec3,
    radius: f32,

    pub fn support(s: Sphere, dir: Vec3) Vec3 {
        return (cs.SphereSupport{ .center = s.center, .radius = s.radius }).support(dir);
    }
};

fn angleDeg(a: Vec3, b: Vec3) f32 {
    return std.math.radiansToDegrees(std.math.acos(std.math.clamp(math.dot(a, b) / (math.length(a) * math.length(b)), -1, 1)));
}

/// 盒子对球：EPA 和解析解比；两者都用 m 变换。返回是否碰撞。
fn collideBoxSphere(m: Mat4, box: math.Aabb, sphere: Sphere) !bool {
    const bs: cs.BoxSupport = .{ .box = box };
    const tb = cs.transformed(m, &bs);
    const ts = cs.transformed(m, &sphere);
    // 不用凸半径，免得内部的壳不接触时跳过 EPA
    var epa: Epa = .{};
    var v: Vec3 = .{ 1, 0, 0 };
    const r1 = epa.penetrationDepth(tb, tb, 0, ts, ts, 0, 1.0e-2, flt_eps, &v);
    // 解析解
    var pa2 = box.closestPoint(sphere.center);
    var v2 = sphere.center - pa2;
    const hit2 = math.lengthSq(v2) <= sphere.radius * sphere.radius;
    try testing.expectEqual(hit2, r1 != null);
    if (r1) |p| {
        var pb2 = sphere.center - math.scale(math.normalizeOr(v2, zero), sphere.radius);
        v2 = m.mulDir(v2);
        pa2 = m.mulPoint(pa2);
        pb2 = m.mulPoint(pb2);
        try testing.expect(angleDeg(p.v, v2) < 0.1);
        try testing.expect(math.length(pa2 - p.a) < 9.0e-4);
        try testing.expect(math.length(pb2 - p.b) < 9.0e-4);
    }
    return r1 != null;
}

fn collideBoxesWithSpheres(m: Mat4) !void {
    const box1 = math.Aabb{ .min = .{ -2, -3, -4 }, .max = .{ 2, 3, 4 } };
    try testing.expect(!try collideBoxSphere(m, box1, .{ .center = .{ 4, 0, 0 }, .radius = 1.99 })); // 差一点碰到面
    try testing.expect(try collideBoxSphere(m, box1, .{ .center = .{ 4, 0, 0 }, .radius = 2.01 })); // 刚碰到面
    try testing.expect(try collideBoxSphere(m, box1, .{ .center = .{ 3, 0, 0 }, .radius = 2 })); // 深深插进面
    const box2 = math.Aabb{ .min = .{ 1, 1, -2 }, .max = .{ 2, 2, 2 } };
    try testing.expect(!try collideBoxSphere(m, box2, .{ .center = .{ 4, 4, 0 }, .radius = @sqrt(8.0) - 0.01 })); // 差一点碰到边
    try testing.expect(try collideBoxSphere(m, box2, .{ .center = .{ 4, 4, 0 }, .radius = @sqrt(8.0) + 0.01 })); // 刚碰到边
    const box3 = math.Aabb{ .min = .{ 1, 1, 1 }, .max = .{ 2, 2, 2 } };
    try testing.expect(!try collideBoxSphere(m, box3, .{ .center = .{ 4, 4, 4 }, .radius = @sqrt(12.0) - 0.01 })); // 差一点碰到顶点
    try testing.expect(try collideBoxSphere(m, box3, .{ .center = .{ 4, 4, 4 }, .radius = @sqrt(12.0) + 0.01 })); // 刚碰到顶点
}

fn randomUnitQuat(r: std.Random) math.Quat {
    // 均匀分布的随机旋转（Shoemake）
    const u = r.float(f32);
    const v = r.float(f32) * 2 * std.math.pi;
    const w = r.float(f32) * 2 * std.math.pi;
    const a = @sqrt(1 - u);
    const b = @sqrt(u);
    return .{ .v = .{ a * @sin(v), a * @cos(v), b * @sin(w), b * @cos(w) } };
}

test "EPA：盒子对球（面、边、顶点，刚好碰到和差一点），单位变换和随机变换" {
    try collideBoxesWithSpheres(Mat4.identity);
    var prng: std.Random.DefaultPrng = .init(5489);
    const r = prng.random();
    for (0..10) |_| {
        const t: Vec3 = .{ r.float(f32) * 2 - 1, r.float(f32) * 2 - 1, r.float(f32) * 2 - 1 };
        try collideBoxesWithSpheres(Mat4.fromTrs(t, randomUnitQuat(r), .{ 1, 1, 1 }));
    }
}

test "EPA：两个完全重合和几乎重合的球" {
    // 最坏情况：闵可夫斯基差是球，EPA 要构建整个球面的凸包、用完三角形，结果比较粗
    const s: Sphere = .{ .center = .{ 1, 2, 3 }, .radius = 2 };
    var epa: Epa = .{};
    var v: Vec3 = .{ 1, 0, 0 };
    const p = epa.penetrationDepth(s, s, 0, s, s, 0, 1.0e-4, flt_eps, &v).?;
    try testing.expect(@abs(math.length(p.a - s.center) - s.radius) < 0.07);
    try testing.expect(@abs(math.length(p.b - s.center) - s.radius) < 0.07);
    try testing.expect(@abs(math.length(p.a - p.b) - 2 * s.radius) < 0.14);
    try testing.expect(angleDeg(v, p.a - p.b) < 0.02);

    const s1: Sphere = .{ .center = .{ 1, 2, 3 }, .radius = 2 };
    const s2: Sphere = .{ .center = .{ 1.1, 2, 3 }, .radius = 1.8 };
    v = .{ 1, 0, 0 };
    const q = epa.penetrationDepth(s1, s1, 0, s2, s2, 0, 1.0e-4, flt_eps, &v).?;
    try testing.expect(@abs(math.length(q.a - s1.center) - s1.radius) < 0.05);
    try testing.expect(@abs(math.length(q.b - s2.center) - s2.radius) < 0.05);
    try testing.expect(@abs(math.length(q.a - q.b) - (s1.radius + s2.radius - math.length(s1.center - s2.center))) < 0.06);
    try testing.expect(angleDeg(v, q.a - q.b) < 0.02);
}

test "EPA：球扫球（没扫到、一开始就重叠、中途碰到）" {
    const s: Sphere = .{ .center = zero, .radius = 1 };
    var epa: Epa = .{};
    var lambda: f32 = 1 + flt_eps;
    try testing.expectEqual(null, epa.castShape(Mat4.translation(.{ -10, 2.1, 0 }), .{ 20, 0, 0 }, 1.0e-4, 1.0e-4, s, s, 0, 0, true, &lambda));
    try testing.expectEqual(1 + flt_eps, lambda); // 没命中时不改 lambda

    lambda = 1 + flt_eps;
    const overlap = epa.castShape(Mat4.translation(.{ -1, 0, 0 }), .{ 10, 0, 0 }, 1.0e-4, 1.0e-4, s, s, 0, 0, true, &lambda).?;
    try testing.expectEqual(0, lambda);
    try expectClose(.{ 0, 0, 0 }, overlap.point_a, 5.0e-3);
    try expectClose(.{ -1, 0, 0 }, overlap.point_b, 5.0e-3);
    try expectClose(.{ 1, 0, 0 }, math.normalizeOr(overlap.normal, zero), 1.0e-2);

    lambda = 1 + flt_eps;
    const hit = epa.castShape(Mat4.translation(.{ -10, 0, 0 }), .{ 20, 0, 0 }, 1.0e-4, 1.0e-4, s, s, 0, 0, true, &lambda).?;
    try testing.expectApproxEqAbs(8.0 / 20.0, lambda, 1.0e-6);
    try expectClose(.{ -1, 0, 0 }, hit.point_a, 1.0e-6);
    try expectClose(.{ -1, 0, 0 }, hit.point_b, 1.0e-6);
    try expectClose(.{ 1, 0, 0 }, math.normalizeOr(hit.normal, zero), 1.0e-6);
}
