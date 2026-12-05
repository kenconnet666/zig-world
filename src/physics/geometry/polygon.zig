//! 多边形三角化（上游 polygon.cpp）：ε 有效的多边形（可以带洞、可以多块）三角化；输入不是 ε 有效时三角形可能重叠，
//! 但结果总是流形、边的方向和输入一致。凸多边形走快速路径（交替取点，不出扇形）；否则耳切法：
//! 先把洞用「钥匙孔」接到外轮廓上，再按耳朵的代价（越尖越先、满足 Delaunay 条件的优先）一个个切掉，
//! 用二维树把检查耳朵里有没有别的点从 O(n²) 降到 O(n log n)。
//! 移植自 Manifold v3.5.2 src/polygon.cpp、polygon_internal.h、tree2d.h / .cpp（Apache-2.0）。
//!
//! 和上游不同（自己定的）：环形链表用数组下标；耳朵队列用带插入序号的堆加惰性删除（等价于上游的 multiset：
//! 代价相同的先插入的先出）；三角化结果的半边配对用「键 → 栈顶」的哈希表加链表（上游每个键一个 vector）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../csg/common.zig");
const Allocator = std.mem.Allocator;
const Vec2 = math.Vec2d;
const IVec3 = common.IVec3;
const Halfedge = @import("../csg/mesh/impl.zig").Halfedge;

pub const PolyVert = struct {
    pos: Vec2,
    /// 原来的顶点序号
    idx: i32,
};

/// 带序号的多边形：每条轮廓逆时针（洞顺时针），首尾相连
pub const PolygonsIdx = []const []const PolyVert;
/// 只有位置的多边形
pub const Polygons = []const []const Vec2;

fn det2(a: Vec2, b: Vec2) f64 {
    return a[0] * b[1] - a[1] * b[0];
}

/// 二维包围盒（上游 Rect；方法名和 core.math.Aabbd 一致）
pub const Rect = struct {
    min: Vec2 = math.splat(Vec2, std.math.inf(f64)),
    max: Vec2 = math.splat(Vec2, -std.math.inf(f64)),

    pub fn fromTwoPoints(a: Vec2, b: Vec2) Rect {
        return .{ .min = @min(a, b), .max = @max(a, b) };
    }
    pub fn size(r: Rect) Vec2 {
        return r.max - r.min;
    }
    pub fn maxAbsCoord(r: Rect) f64 {
        const m = @max(@abs(r.min), @abs(r.max));
        return @max(m[0], m[1]);
    }
    pub fn addPoint(r: Rect, p: Vec2) Rect {
        return .{ .min = @min(r.min, p), .max = @max(r.max, p) };
    }
    pub fn contains(r: Rect, p: Vec2) bool {
        return p[0] >= r.min[0] and p[1] >= r.min[1] and r.max[0] >= p[0] and r.max[1] >= p[1];
    }
    pub fn overlaps(a: Rect, b: Rect) bool {
        return a.min[0] <= b.max[0] and a.min[1] <= b.max[1] and a.max[0] >= b.min[0] and a.max[1] >= b.min[1];
    }
};

/// 三角化结果：先是轮廓的外侧半边（和填充的轮廓反向），然后每三条一个三角形；半边两两配对（上游 HalfedgeTriangulation）
pub const Triangulation = struct {
    halfedges: std.ArrayList(Halfedge) = .empty,
    contour_end: usize = 0,
    epsilon: f64 = -1,
    /// 还没配上对的半边：键（起点, 终点）→ 最后一条；同键的往前用 next 串起来
    open: std.AutoHashMapUnmanaged(u64, i32) = .empty,
    next: std.ArrayList(i32) = .empty,

    pub fn deinit(t: *Triangulation, gpa: Allocator) void {
        t.halfedges.deinit(gpa);
        t.open.deinit(gpa);
        t.next.deinit(gpa);
    }

    fn edgeKey(start: i32, end: i32) u64 {
        return (@as(u64, @as(u32, @bitCast(start))) << 32) | @as(u32, @bitCast(end));
    }

    fn addHalfedge(t: *Triangulation, gpa: Allocator, start: i32, end: i32) Allocator.Error!void {
        const h: i32 = @intCast(t.halfedges.items.len);
        var data: Halfedge = .{ .start_vert = start, .end_vert = end, .paired_halfedge = -1, .prop_vert = -1 };
        try t.next.append(gpa, -1);
        if (t.open.getEntry(edgeKey(end, start))) |rev| {
            const p = rev.value_ptr.*;
            data.paired_halfedge = p;
            t.halfedges.items[@intCast(p)].paired_halfedge = h;
            const below = t.next.items[@intCast(p)];
            if (below < 0) t.open.removeByPtr(rev.key_ptr) else rev.value_ptr.* = below;
        } else {
            const gop = try t.open.getOrPut(gpa, edgeKey(start, end));
            t.next.items[@intCast(h)] = if (gop.found_existing) gop.value_ptr.* else -1;
            gop.value_ptr.* = h;
        }
        try t.halfedges.append(gpa, data);
    }

    fn addContours(t: *Triangulation, gpa: Allocator, polys: PolygonsIdx) Allocator.Error!void {
        for (polys) |poly| {
            for (poly, 0..) |v, i| {
                // 存轮廓外侧的半边（和填充的轮廓反向）
                try t.addHalfedge(gpa, poly[if (i + 1 < poly.len) i + 1 else 0].idx, v.idx);
            }
        }
        t.contour_end = t.halfedges.items.len;
    }

    fn addTriangle(t: *Triangulation, gpa: Allocator, a: i32, b: i32, c: i32) Allocator.Error!void {
        try t.addHalfedge(gpa, a, b);
        try t.addHalfedge(gpa, b, c);
        try t.addHalfedge(gpa, c, a);
    }

    pub fn numTri(t: *const Triangulation) usize {
        return (t.halfedges.items.len - t.contour_end) / 3;
    }

    /// 三角形（原来的顶点序号）；调用方释放
    pub fn triangles(t: *const Triangulation, gpa: Allocator) Allocator.Error![]IVec3 {
        const out = try gpa.alloc(IVec3, t.numTri());
        for (out, 0..) |*tri, i| {
            const e = t.contour_end + 3 * i;
            tri.* = .{ t.halfedges.items[e].start_vert, t.halfedges.items[e + 1].start_vert, t.halfedges.items[e + 2].start_vert };
        }
        return out;
    }

    fn finalize(t: *Triangulation, gpa: Allocator) void {
        t.open.clearAndFree(gpa);
        t.next.clearAndFree(gpa);
    }
};

/// 有没有凹点（完全共线、零长度的边保守地算凹）；不查重叠（上游 IsConvex）
fn isConvex(polys: PolygonsIdx, epsilon: f64) bool {
    for (polys) |poly| {
        const first_edge = poly[0].pos - poly[poly.len - 1].pos;
        // 零长度的边单位化得 NaN，不会触发提前返回；它不单位化再测一次时 det == 0 会触发
        var last_edge = math.normalizeRaw(first_edge);
        for (0..poly.len) |v| {
            const edge = if (v + 1 < poly.len) poly[v + 1].pos - poly[v].pos else first_edge;
            const det = det2(last_edge, edge);
            if (det <= 0 or (@abs(det) < epsilon and math.dot(last_edge, edge) < 0)) return false;
            last_edge = math.normalizeRaw(edge);
        }
    }
    return true;
}

/// 凸多边形交替两头取点三角化（不出扇形，免得一个顶点连太多边；上游 TriangulateConvex）
fn triangulateConvex(gpa: Allocator, polys: PolygonsIdx) Allocator.Error!Triangulation {
    var result: Triangulation = .{};
    errdefer result.deinit(gpa);
    try result.addContours(gpa, polys);
    for (polys) |poly| {
        var i: usize = 0;
        var k: usize = poly.len - 1;
        var right = true;
        while (i + 1 < k) {
            const j = if (right) i + 1 else k - 1;
            try result.addTriangle(gpa, poly[i].idx, poly[j].idx, poly[k].idx);
            if (right) i = j else k = j;
            right = !right;
        }
    }
    return result;
}

// ─── 二维树（上游 tree2d）：交替按 x、y 递归排序的平衡树，中间点是分割点 ───

fn buildTwoDTreeImpl(points: []PolyVert, sort_x: bool) void {
    const Cmp = struct {
        fn x(_: void, a: PolyVert, b: PolyVert) bool {
            return a.pos[0] < b.pos[0];
        }
        fn y(_: void, a: PolyVert, b: PolyVert) bool {
            return a.pos[1] < b.pos[1];
        }
    };
    if (sort_x) std.sort.block(PolyVert, points, {}, Cmp.x) else std.sort.block(PolyVert, points, {}, Cmp.y);
    if (points.len < 2) return;
    buildTwoDTreeImpl(points[0 .. points.len / 2], !sort_x);
    buildTwoDTreeImpl(points[points.len / 2 + 1 ..], !sort_x);
}

fn buildTwoDTree(points: []PolyVert) void {
    if (points.len <= 8) return;
    buildTwoDTreeImpl(points, true);
}

fn queryTwoDTree(points: []const PolyVert, r: Rect, ctx: anytype, comptime f: fn (@TypeOf(ctx), PolyVert) void) void {
    if (points.len <= 8) {
        for (points) |p| {
            if (r.contains(p.pos)) f(ctx, p);
        }
        return;
    }
    var current: Rect = .{ .min = math.splat(Vec2, -std.math.inf(f64)), .max = math.splat(Vec2, std.math.inf(f64)) };
    var level: u32 = 0;
    var view = points;
    var rect_stack: [64]Rect = undefined;
    var view_stack: [64][]const PolyVert = undefined;
    var level_stack: [64]u32 = undefined;
    var sp: usize = 0;
    while (true) {
        if (view.len <= 8) {
            for (view) |p| {
                if (r.contains(p.pos)) f(ctx, p);
            }
            if (sp == 0) break;
            sp -= 1;
            level = level_stack[sp];
            view = view_stack[sp];
            current = rect_stack[sp];
            continue;
        }
        var left = current;
        var right = current;
        const middle = view[view.len / 2];
        if (level % 2 == 0) {
            left.max[0] = middle.pos[0];
            right.min[0] = middle.pos[0];
        } else {
            left.max[1] = middle.pos[1];
            right.min[1] = middle.pos[1];
        }
        if (r.contains(middle.pos)) f(ctx, middle);
        if (left.overlaps(r)) {
            if (right.overlaps(r)) {
                std.debug.assert(sp < 64);
                rect_stack[sp] = right;
                view_stack[sp] = view[view.len / 2 + 1 ..];
                level_stack[sp] = level + 1;
                sp += 1;
            }
            current = left;
            view = view[0 .. view.len / 2];
        } else {
            current = right;
            view = view[view.len / 2 + 1 ..];
        }
        level += 1;
    }
}

// ─── 耳切法（上游 EarClip） ───

const none: u32 = std.math.maxInt(u32);
const best = -std.math.inf(f64);

/// 环形链表里的一个顶点（还没三角化完的多边形）
const Vert = struct {
    mesh_idx: i32,
    cost: f64 = 0,
    /// 在耳朵队列里时是那次插入的序号，否则 0
    ear: u64 = 0,
    pos: Vec2,
    right_dir: Vec2 = math.splat(Vec2, 0),
    left: u32 = none,
    right: u32 = none,
};

const QEntry = struct { cost: f64, seq: u64, v: u32 };
const Hole = struct { start: u32, bbox: Rect };

fn qOrder(_: void, a: QEntry, b: QEntry) std.math.Order {
    if (a.cost < b.cost) return .lt;
    if (a.cost > b.cost) return .gt;
    return std.math.order(a.seq, b.seq);
}

const EarClip = struct {
    gpa: Allocator,
    /// 所有顶点（遍历主要走链表）
    polygon: std.ArrayList(Vert) = .empty,
    /// 每个洞（负面积的轮廓）最右的起点和它的包围盒，按 x 从大到小处理
    holes: std.ArrayList(Hole) = .empty,
    /// 每个外轮廓（正面积）的起点
    outers: std.ArrayList(u32) = .empty,
    /// 每个简单多边形的起点
    simples: std.ArrayList(u32) = .empty,
    /// 耳朵队列（代价小的先出，同代价先插入的先出）
    queue: std.PriorityQueue(QEntry, void, qOrder) = .empty,
    seq: u64 = 0,
    result: Triangulation = .{},
    bbox: Rect = .{},
    /// 工作用的 epsilon：输入值，或者按包围盒算
    epsilon: f64,

    fn deinit(e: *EarClip) void {
        e.polygon.deinit(e.gpa);
        e.holes.deinit(e.gpa);
        e.outers.deinit(e.gpa);
        e.simples.deinit(e.gpa);
        e.queue.deinit(e.gpa);
        e.result.deinit(e.gpa);
    }

    fn v(e: *EarClip, i: u32) *Vert {
        return &e.polygon.items[i];
    }
    fn pos(e: *EarClip, i: u32) Vec2 {
        return e.polygon.items[i].pos;
    }
    fn leftOf(e: *EarClip, i: u32) u32 {
        return e.polygon.items[i].left;
    }
    fn rightOf(e: *EarClip, i: u32) u32 {
        return e.polygon.items[i].right;
    }

    fn init(gpa: Allocator, polys: PolygonsIdx, epsilon: f64) Allocator.Error!EarClip {
        var e: EarClip = .{ .gpa = gpa, .epsilon = epsilon };
        errdefer e.deinit();
        var num_vert: usize = 0;
        for (polys) |p| num_vert += p.len;
        try e.polygon.ensureTotalCapacity(gpa, num_vert + 2 * polys.len);
        const starts = try gpa.alloc(u32, polys.len);
        defer gpa.free(starts);
        // 建环形链表
        for (polys, starts) |poly, *s| {
            const first: u32 = @intCast(e.polygon.items.len);
            e.polygon.appendAssumeCapacity(.{ .mesh_idx = poly[0].idx, .pos = poly[0].pos });
            e.bbox = e.bbox.addPoint(poly[0].pos);
            s.* = first;
            var last = first;
            for (poly[1..]) |pv| {
                e.bbox = e.bbox.addPoint(pv.pos);
                const next: u32 = @intCast(e.polygon.items.len);
                e.polygon.appendAssumeCapacity(.{ .mesh_idx = pv.idx, .pos = pv.pos });
                e.link(last, next);
                last = next;
            }
            e.link(last, first);
        }
        if (e.epsilon < 0) e.epsilon = e.bbox.maxAbsCoord() * common.precision;
        try e.result.addContours(gpa, polys);
        for (0..e.polygon.items.len) |i| try e.clipIfDegenerate(@intCast(i));
        for (starts) |first| try e.findStart(first);
        return e;
    }

    fn triangulate(e: *EarClip) Allocator.Error!void {
        // 洞按起点 x 从大到小（上游 multiset<MaxX>：同 x 按插入顺序）
        std.sort.block(Hole, e.holes.items, e, struct {
            fn gt(ec: *EarClip, a: Hole, b: Hole) bool {
                return ec.pos(a.start)[0] > ec.pos(b.start)[0];
            }
        }.gt);
        for (e.holes.items) |h| try e.cutKeyhole(h.start, h.bbox);
        // cutKeyhole 可能往 simples 里加，按下标遍历
        var i: usize = 0;
        while (i < e.simples.items.len) : (i += 1) try e.triangulatePoly(e.simples.items[i]);
    }

    /// 只有这个函数和 joinPolygons 改链表结构
    fn link(e: *EarClip, left: u32, right: u32) void {
        e.v(left).right = right;
        e.v(right).left = left;
        e.v(left).right_dir = math.normalize(e.pos(right) - e.pos(left));
    }

    /// 切掉的耳朵：邻居互相连上了，它自己还连着邻居
    fn clipped(e: *EarClip, i: u32) bool {
        return e.leftOf(e.rightOf(i)) != i;
    }

    /// 比 epsilon 的一半还短（保守，免得舍入误差让三角形翻过 epsilon）
    fn isShort(e: *EarClip, i: u32) bool {
        const edge = e.pos(e.rightOf(i)) - e.pos(i);
        return math.dot(edge, edge) * 4 < e.epsilon * e.epsilon;
    }

    /// 这个顶点（self）在从 tail 到 tail.right 这条边的里侧吗。需要时沿边往下走，直到超出 epsilon 能确定为止；
    /// to_left 时 self 往左走（让两边大致同向走），tail 总往右走（上游 Vert::InsideEdge）
    fn insideEdge(e: *EarClip, self: u32, tail: u32, epsilon: f64, to_left: bool) bool {
        const p2 = epsilon * epsilon;
        var next_l = e.rightOf(e.leftOf(self));
        var next_r = e.rightOf(tail);
        var center = tail;
        var last = center;
        const stop = if (to_left) e.rightOf(self) else e.leftOf(self);
        while (next_l != next_r and tail != next_r and next_l != stop) {
            const edge_l = e.pos(next_l) - e.pos(center);
            const l2 = math.dot(edge_l, edge_l);
            if (l2 <= p2) {
                next_l = if (to_left) e.leftOf(next_l) else e.rightOf(next_l);
                continue;
            }
            const edge_r = e.pos(next_r) - e.pos(center);
            const r2 = math.dot(edge_r, edge_r);
            if (r2 <= p2) {
                next_r = e.rightOf(next_r);
                continue;
            }
            const vec_lr = e.pos(next_r) - e.pos(next_l);
            const lr2 = math.dot(vec_lr, vec_lr);
            if (lr2 <= p2) {
                last = center;
                center = next_l;
                next_l = if (to_left) e.leftOf(next_l) else e.rightOf(next_l);
                if (next_l == next_r) break;
                next_r = e.rightOf(next_r);
                continue;
            }
            var convexity = common.ccw(e.pos(next_l), e.pos(center), e.pos(next_r), epsilon);
            if (center != last) {
                convexity += common.ccw(e.pos(last), e.pos(center), e.pos(next_l), epsilon) +
                    common.ccw(e.pos(next_r), e.pos(center), e.pos(last), epsilon);
            }
            if (convexity != 0) return convexity > 0;
            if (l2 < r2) {
                center = next_l;
                next_l = if (to_left) e.leftOf(next_l) else e.rightOf(next_l);
            } else {
                center = next_r;
                next_r = e.rightOf(next_r);
            }
            last = center;
        }
        // 整个多边形退化：当凸的
        return true;
    }

    /// 凸或共线的耳朵
    fn isConvexVert(e: *EarClip, i: u32, epsilon: f64) bool {
        return common.ccw(e.pos(e.leftOf(i)), e.pos(i), e.pos(e.rightOf(i)), epsilon) >= 0;
    }

    /// 和 !isConvexVert 稍有不同：共线不折回的点 isConvexVert 给 true，这里会一直查到真能确定
    fn isReflex(e: *EarClip, i: u32, epsilon: f64) bool {
        const l = e.leftOf(i);
        return !e.insideEdge(l, e.rightOf(l), epsilon, true);
    }

    /// 这条边（i → i.right）上 y = start.y 处的 x；边不是从下往上穿过这个 y、或者在 start 左边时给 NaN（都带 epsilon 容差）。
    /// on_top ≠ 0 时限制哪一端可以落在 epsilon 带里（上游 InterpY2X）
    fn interpY2X(e: *EarClip, i: u32, start: Vec2, on_top: i32, epsilon: f64) f64 {
        const p = e.pos(i);
        const r = e.pos(e.rightOf(i));
        const nan = std.math.nan(f64);
        if (@abs(p[1] - start[1]) <= epsilon) {
            return if (r[1] <= start[1] + epsilon or on_top == 1) nan else p[0];
        } else if (p[1] < start[1] - epsilon) {
            if (r[1] > start[1] + epsilon) return p[0] + (start[1] - p[1]) * (r[0] - p[0]) / (r[1] - p[1]);
            if (r[1] < start[1] - epsilon or on_top == -1) return nan;
            return r[0];
        }
        return nan;
    }

    /// 顶点 t 到耳朵 self 的一条闭合边的有符号距离；贴着边时看它的边往哪边走（上游 SignedDist）
    fn signedDist(e: *EarClip, self: u32, t: u32, unit: Vec2, epsilon: f64) f64 {
        const p = e.pos(self);
        const d = det2(unit, e.pos(t) - p);
        if (@abs(d) < epsilon) {
            const dr = det2(unit, e.pos(e.rightOf(t)) - p);
            if (@abs(dr) > epsilon) return dr;
            const dl = det2(unit, e.pos(e.leftOf(t)) - p);
            if (@abs(dl) > epsilon) return dl;
        }
        return d;
    }

    fn cost(e: *EarClip, self: u32, t: u32, open_side: Vec2, epsilon: f64) f64 {
        const c = @min(e.signedDist(self, t, e.v(self).right_dir, epsilon), e.signedDist(self, t, e.v(e.leftOf(self)).right_dir, epsilon));
        const open_cost = det2(open_side, e.pos(t) - e.pos(e.rightOf(self)));
        return @min(c, open_cost);
    }

    const Collider = struct {
        points: []PolyVert,
        itr: []u32,
    };

    /// 耳朵的代价：越小越好。0 刚好在失效边缘，> epsilon 一定无效，< -epsilon 一定有效；
    /// 先按角度（越尖越先），耳朵外面的点按 Delaunay 条件给 < -epsilon 的代价（只影响先后、不影响有效性）（上游 EarCost）
    fn earCost(e: *EarClip, i: u32, epsilon: f64, collider: Collider) f64 {
        const l = e.leftOf(i);
        const r = e.rightOf(i);
        var open_side = e.pos(l) - e.pos(r);
        const center = math.splat(Vec2, 0.5) * (e.pos(l) + e.pos(r));
        const scale = 4 / math.dot(open_side, open_side);
        const radius = math.length(open_side) / 2;
        open_side = math.normalizeRaw(open_side);

        var total = math.dot(e.v(l).right_dir, e.v(i).right_dir) - 1 - epsilon;
        // 折回去的耳朵先切
        if (common.ccw(e.pos(i), e.pos(l), e.pos(r), epsilon) == 0) return total;

        var ear_box: Rect = .fromTwoPoints(center - math.splat(Vec2, radius), center + math.splat(Vec2, radius));
        ear_box = ear_box.addPoint(e.pos(i));
        ear_box.min -= math.splat(Vec2, epsilon);
        ear_box.max += math.splat(Vec2, epsilon);

        const Ctx = struct { e: *EarClip, i: u32, l: u32, r: u32, epsilon: f64, open_side: Vec2, center: Vec2, scale: f64, total: *f64, itr: []u32 };
        queryTwoDTree(collider.points, ear_box, Ctx{ .e = e, .i = i, .l = l, .r = r, .epsilon = epsilon, .open_side = open_side, .center = center, .scale = scale, .total = &total, .itr = collider.itr }, struct {
            fn f(c: Ctx, point: PolyVert) void {
                const t = c.itr[@intCast(point.idx)];
                const tv = c.e.v(t);
                // 跳过复制出来的同一个顶点
                if (c.e.clipped(t) or tv.mesh_idx == c.e.v(c.i).mesh_idx or tv.mesh_idx == c.e.v(c.l).mesh_idx or tv.mesh_idx == c.e.v(c.r).mesh_idx) return;
                var co = c.e.cost(c.i, t, c.open_side, c.epsilon);
                if (co < -c.epsilon) {
                    const diff = tv.pos - c.center;
                    co = -c.epsilon - c.scale * math.dot(diff, diff);
                }
                if (co > c.total.*) c.total.* = co;
            }
        }.f);
        return total;
    }

    /// 遍历一个多边形里没切掉的顶点（上游 Loop）：next() 依次给出顶点；结束后 end() 是一个没切掉的顶点，
    /// 多边形已经退化成两个点时是 null
    const LoopIter = struct {
        e: *EarClip,
        first: u32,
        cur: u32,
        started: bool = false,
        state: enum { running, done, degenerate } = .running,

        fn next(it: *LoopIter) ?u32 {
            const e = it.e;
            while (it.state == .running) {
                if (it.started and it.cur == it.first) {
                    it.state = .done;
                    return null;
                }
                it.started = true;
                var out: ?u32 = null;
                if (e.clipped(it.cur)) {
                    // first 改成没切掉的顶点，免得死循环
                    it.first = e.leftOf(e.rightOf(it.cur));
                    if (!e.clipped(it.first)) {
                        it.cur = it.first;
                        if (e.rightOf(it.cur) == e.leftOf(it.cur)) {
                            it.state = .degenerate;
                            return null;
                        }
                        out = it.cur;
                    }
                } else {
                    if (e.rightOf(it.cur) == e.leftOf(it.cur)) {
                        it.state = .degenerate;
                        return null;
                    }
                    out = it.cur;
                }
                it.cur = e.rightOf(it.cur);
                if (out) |o| return o;
            }
            return null;
        }

        fn end(it: *LoopIter) ?u32 {
            while (it.next()) |_| {}
            return if (it.state == .degenerate) null else it.cur;
        }
    };

    fn loop(e: *EarClip, first: u32) LoopIter {
        return .{ .e = e, .first = first, .cur = first };
    }

    /// 从链表里去掉这个耳朵、输出三角形（上游 ClipEar）
    fn clipEar(e: *EarClip, ear: u32) Allocator.Error!void {
        const l = e.leftOf(ear);
        const r = e.rightOf(ear);
        e.link(l, r);
        const li = e.v(l).mesh_idx;
        const mi = e.v(ear).mesh_idx;
        const ri = e.v(r).mesh_idx;
        // 带洞的多边形三角化得不好时会因为复制顶点出现拓扑退化，过滤掉
        if (li != mi and mi != ri and ri != li) try e.result.addTriangle(e.gpa, li, mi, ri);
    }

    /// 会出退化三角形的耳朵提前切掉（免得干扰开钥匙孔）；切了以后邻居可能也退化，递归（上游 ClipIfDegenerate）
    fn clipIfDegenerate(e: *EarClip, ear: u32) Allocator.Error!void {
        if (e.clipped(ear)) return;
        const l = e.leftOf(ear);
        const r = e.rightOf(ear);
        if (l == r) return;
        if (e.isShort(ear) or (common.ccw(e.pos(l), e.pos(ear), e.pos(r), e.epsilon) == 0 and math.dot(e.pos(l) - e.pos(ear), e.pos(r) - e.pos(ear)) > 0)) {
            try e.clipEar(ear);
            try e.clipIfDegenerate(e.leftOf(ear));
            try e.clipIfDegenerate(e.rightOf(ear));
        }
    }

    /// 去掉退化以后找真正最右的起点（只有洞需要），顺便算包围盒和面积，分出洞 / 外轮廓（上游 FindStart）
    fn findStart(e: *EarClip, first: u32) Allocator.Error!void {
        const origin = e.pos(first);
        var start = first;
        var max_x = -std.math.inf(f64);
        var bbox: Rect = .{};
        // Kahan 求和
        var area: f64 = 0;
        var comp: f64 = 0;
        var it = e.loop(first);
        while (it.next()) |i| {
            bbox = bbox.addPoint(e.pos(i));
            const area1 = det2(e.pos(i) - origin, e.pos(e.rightOf(i)) - origin);
            const t1 = area + area1;
            comp += (area - t1) + area1;
            area = t1;
            if (e.pos(i)[0] > max_x and e.isReflex(i, e.epsilon)) {
                max_x = e.pos(i)[0];
                start = i;
            }
        }
        // 所有耳朵都退化、已经切完了
        if (it.end() == null) return;
        area += comp;
        const size = bbox.size();
        const min_area = e.epsilon * @max(size[0], size[1]);
        if (std.math.isFinite(max_x) and area < -min_area) {
            try e.holes.append(e.gpa, .{ .start = start, .bbox = bbox });
        } else {
            try e.simples.append(e.gpa, start);
            if (area > min_area) try e.outers.append(e.gpa, start);
        }
    }

    /// 洞接到外轮廓上（开钥匙孔）。不靠排序（有 epsilon 时排序可能不对），前后的边都查（上游 CutKeyhole）
    fn cutKeyhole(e: *EarClip, start: u32, bbox: Rect) Allocator.Error!void {
        const sp = e.pos(start);
        const on_top: i32 = if (sp[1] >= bbox.max[1] - e.epsilon) 1 else if (sp[1] <= bbox.min[1] + e.epsilon) -1 else 0;
        var connector: u32 = none;
        for (e.outers.items) |first| {
            var it = e.loop(first);
            while (it.next()) |edge| {
                const x = e.interpY2X(edge, sp, on_top, e.epsilon);
                if (std.math.isFinite(x) and e.insideEdge(start, edge, e.epsilon, true) and
                    (connector == none or
                        common.ccw(.{ x, sp[1] }, e.pos(connector), e.pos(e.rightOf(connector)), e.epsilon) == 1 or
                        (if (e.pos(connector)[1] < e.pos(edge)[1]) e.insideEdge(edge, connector, e.epsilon, false) else !e.insideEdge(connector, edge, e.epsilon, false))))
                {
                    connector = edge;
                }
            }
        }
        if (connector == none) {
            // 洞没找到外轮廓
            try e.simples.append(e.gpa, start);
            return;
        }
        connector = e.findCloserBridge(start, connector);
        try e.joinPolygons(start, connector);
    }

    /// 从初步找到的边换成最终的连接点：连线和水平线围成的三角形里有凹点就连凹点（上游 FindCloserBridge）
    fn findCloserBridge(e: *EarClip, start: u32, edge: u32) u32 {
        const sp = e.pos(start);
        const ep = e.pos(edge);
        const erp = e.pos(e.rightOf(edge));
        var connector = if (ep[0] < sp[0]) e.rightOf(edge) else if (erp[0] < sp[0]) edge else if (erp[1] - sp[1] > sp[1] - ep[1]) edge else e.rightOf(edge);
        if (@abs(e.pos(connector)[1] - sp[1]) <= e.epsilon) return connector;
        const above: f64 = if (e.pos(connector)[1] > sp[1]) 1 else -1;
        for (e.outers.items) |first| {
            var it = e.loop(first);
            while (it.next()) |vert| {
                const vp = e.pos(vert);
                const cp = e.pos(connector);
                const inside = above * @as(f64, @floatFromInt(common.ccw(sp, vp, cp, e.epsilon)));
                if (vp[0] > sp[0] - e.epsilon and vp[1] * above > sp[1] * above - e.epsilon and
                    (inside > 0 or (inside == 0 and vp[0] < cp[0] and vp[1] * above < cp[1] * above)) and
                    e.insideEdge(vert, edge, e.epsilon, true) and e.isReflex(vert, e.epsilon))
                {
                    connector = vert;
                }
            }
        }
        return connector;
    }

    /// 洞的起点和外轮廓的连接点各复制一份、重新连起来，形成钥匙孔；可能产生退化的耳朵，切掉（上游 JoinPolygons）
    fn joinPolygons(e: *EarClip, start: u32, connector: u32) Allocator.Error!void {
        const new_start: u32 = @intCast(e.polygon.items.len);
        const sv = e.v(start).*;
        try e.polygon.append(e.gpa, sv);
        const new_connector: u32 = @intCast(e.polygon.items.len);
        const cv = e.v(connector).*;
        try e.polygon.append(e.gpa, cv);
        e.v(e.rightOf(start)).left = new_start;
        e.v(e.leftOf(connector)).right = new_connector;
        e.link(start, connector);
        e.link(new_connector, new_start);
        try e.clipIfDegenerate(start);
        try e.clipIfDegenerate(new_start);
        try e.clipIfDegenerate(connector);
        try e.clipIfDegenerate(new_connector);
    }

    /// 重算一个耳朵的代价、更新它在队列里的位置（上游 ProcessEar）
    fn processEar(e: *EarClip, i: u32, collider: Collider) Allocator.Error!void {
        const vert = e.v(i);
        vert.ear = 0; // 惰性删除：队列里旧的那条序号对不上了
        if (e.isShort(i)) {
            vert.cost = best;
        } else if (e.isConvexVert(i, 2 * e.epsilon)) {
            vert.cost = e.earCost(i, e.epsilon, collider);
        } else {
            vert.cost = 1; // 凹点不进队列
            return;
        }
        e.seq += 1;
        vert.ear = e.seq;
        try e.queue.push(e.gpa, .{ .cost = vert.cost, .seq = e.seq, .v = i });
    }

    /// 取出队列里代价最小的有效耳朵
    fn popEar(e: *EarClip) ?u32 {
        while (e.queue.pop()) |q| {
            if (e.v(q.v).ear == q.seq) {
                e.v(q.v).ear = 0;
                return q.v;
            }
        }
        return null;
    }

    /// 一个简单多边形（洞都已经接好）的耳切主循环（上游 TriangulatePoly）
    fn triangulatePoly(e: *EarClip, start: u32) Allocator.Error!void {
        const gpa = e.gpa;
        // 所有顶点的二维树（每个耳朵用它找要检查的顶点）
        var points: std.ArrayList(PolyVert) = .empty;
        defer points.deinit(gpa);
        var itr: std.ArrayList(u32) = .empty;
        defer itr.deinit(gpa);
        {
            var it = e.loop(start);
            while (it.next()) |i| {
                try points.append(gpa, .{ .pos = e.pos(i), .idx = @intCast(itr.items.len) });
                try itr.append(gpa, i);
            }
        }
        buildTwoDTree(points.items);
        if (itr.items.len == 0) return;
        const collider: Collider = .{ .points = points.items, .itr = itr.items };

        // 简单多边形的三角形比顶点少两个
        var num_tri: i32 = -2;
        e.queue.clearRetainingCapacity();
        var it = e.loop(start);
        while (it.next()) |i| {
            try e.processEar(i, collider);
            num_tri += 1;
        }
        var cur = it.end() orelse return;
        while (num_tri > 0) {
            // 队列空了（输入几何无效）就用备用的顶点，保证结果是流形
            if (e.popEar()) |ear| cur = ear;
            try e.clipEar(cur);
            num_tri -= 1;
            try e.processEar(e.leftOf(cur), collider);
            try e.processEar(e.rightOf(cur), collider);
            cur = e.rightOf(cur);
        }
    }
};

/// 三角化，结果是轮廓和三角形的半边（引用原来的顶点序号；上游 TriangulateIdxHalfedges）。
/// epsilon < 0 时按包围盒定；allow_convex 时凸多边形走快速路径（三角形质量可能差一点）
pub fn triangulateIdxHalfedges(gpa: Allocator, polys: PolygonsIdx, epsilon: f64, allow_convex: bool) Allocator.Error!Triangulation {
    var result: Triangulation = undefined;
    var eps = epsilon;
    if (allow_convex and isConvex(polys, epsilon)) {
        result = try triangulateConvex(gpa, polys);
    } else {
        var ec: EarClip = try .init(gpa, polys, epsilon);
        defer ec.deinit();
        try ec.triangulate();
        result = ec.result;
        ec.result = .{};
        eps = ec.epsilon;
    }
    result.epsilon = eps;
    result.finalize(gpa);
    return result;
}

/// 三角化，返回三角形（原来的顶点序号）；调用方释放（上游 TriangulateIdx）
pub fn triangulateIdx(gpa: Allocator, polys: PolygonsIdx, epsilon: f64, allow_convex: bool) Allocator.Error![]IVec3 {
    var t = try triangulateIdxHalfedges(gpa, polys, epsilon, allow_convex);
    defer t.deinit(gpa);
    return t.triangles(gpa);
}

/// 三角化只有位置的多边形，三角形的序号是所有轮廓连起来的点序号（上游 Triangulate）
pub fn triangulate(gpa: Allocator, polygons: Polygons, epsilon: f64, allow_convex: bool) Allocator.Error![]IVec3 {
    const idx = try indexed(gpa, polygons);
    defer freeIndexed(gpa, idx);
    return triangulateIdx(gpa, idx, epsilon, allow_convex);
}

/// 给多边形的点按顺序编号
pub fn indexed(gpa: Allocator, polygons: Polygons) Allocator.Error![][]PolyVert {
    const out = try gpa.alloc([]PolyVert, polygons.len);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |p| gpa.free(p);
        gpa.free(out);
    }
    var n: i32 = 0;
    for (polygons, out) |poly, *o| {
        o.* = try gpa.alloc(PolyVert, poly.len);
        done += 1;
        for (poly, o.*) |p, *pv| {
            pv.* = .{ .pos = p, .idx = n };
            n += 1;
        }
    }
    return out;
}

pub fn freeIndexed(gpa: Allocator, polys: []const []const PolyVert) void {
    for (polys) |p| gpa.free(p);
    gpa.free(polys);
}

const testing = std.testing;

/// 三角形总面积（有向）
fn triArea(polys: Polygons, tris: []const IVec3) f64 {
    var pts: [256]Vec2 = undefined;
    var n: usize = 0;
    for (polys) |p| for (p) |q| {
        pts[n] = q;
        n += 1;
    };
    var a: f64 = 0;
    for (tris) |t| a += det2(pts[@intCast(t[1])] - pts[@intCast(t[0])], pts[@intCast(t[2])] - pts[@intCast(t[0])]) / 2;
    return a;
}

test "三角化：凸、凹、带洞" {
    const gpa = testing.allocator;
    const square = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const t1 = try triangulate(gpa, &.{&square}, -1, true);
    defer gpa.free(t1);
    try testing.expectEqual(@as(usize, 2), t1.len);
    try testing.expectApproxEqAbs(@as(f64, 1), triArea(&.{&square}, t1), 1e-12);

    // L 形（凹）
    const l_shape = [_]Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
    const t2 = try triangulate(gpa, &.{&l_shape}, -1, true);
    defer gpa.free(t2);
    try testing.expectEqual(@as(usize, 4), t2.len);
    try testing.expectApproxEqAbs(@as(f64, 3), triArea(&.{&l_shape}, t2), 1e-12);

    // 正方形挖一个正方形的洞（洞顺时针）
    const outer = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } };
    const hole = [_]Vec2{ .{ 1, 1 }, .{ 1, 3 }, .{ 3, 3 }, .{ 3, 1 } };
    const polys: Polygons = &.{ &outer, &hole };
    const idx = try indexed(gpa, polys);
    defer freeIndexed(gpa, idx);
    var tri = try triangulateIdxHalfedges(gpa, idx, -1, true);
    defer tri.deinit(gpa);
    try testing.expectEqual(@as(usize, 8), tri.numTri());
    // 所有半边都配上了对
    for (tri.halfedges.items) |h| try testing.expect(h.paired_halfedge >= 0);
    const t3 = try tri.triangles(gpa);
    defer gpa.free(t3);
    try testing.expectApproxEqAbs(@as(f64, 12), triArea(polys, t3), 1e-12);
}
