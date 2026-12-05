//! 拓扑清理和简化（上游 edge_op.cpp）：拆开捏在一起的顶点和重复的边（变回真正的 2 流形），
//! 折叠短边、共线边，翻转退化三角形的长边。删除不真的删，只做标记（顶点 NaN、半边 -1），之后 sortGeometry 去掉。
//! 移植自 Manifold v3.5.2 src/edge_op.cpp（Apache-2.0）。串行（上游大网格时并行找候选，结果一样）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("impl.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Vec2 = math.Vec2d;
const Vec3 = math.Vec3d;
const nextHalfedge = impl_mod.nextHalfedge;

fn triOf(edge: i32) [3]i32 {
    const e1 = nextHalfedge(edge);
    return .{ edge, e1, nextHalfedge(e1) };
}

fn is01Longest(v0: Vec2, v1: Vec2, v2: Vec2) bool {
    const e = [3]Vec2{ v1 - v0, v2 - v1, v0 - v2 };
    var l: [3]f64 = undefined;
    for (0..3) |i| l[i] = math.dot(e[i], e[i]);
    return l[0] > l[1] and l[0] > l[2];
}

fn nan3() Vec3 {
    return math.splat(math.Vec3d, std.math.nan(f64));
}

fn tri(edge: i32) usize {
    return @intCast(@divTrunc(edge, 3));
}

/// 先对所有边判断 pred，再按序号依次对符合的做 f（上游 FlagStore：判断用的是开始时的状态）
fn forFlagged(m: *Impl, pred_ctx: anytype, comptime pred: fn (@TypeOf(pred_ctx), i32) bool, f_ctx: anytype, comptime f: fn (@TypeOf(f_ctx), i32) Allocator.Error!void) Allocator.Error!void {
    var flagged: std.ArrayList(i32) = .empty;
    defer flagged.deinit(m.gpa);
    for (0..m.halfedge.size()) |i| {
        if (pred(pred_ctx, @intCast(i))) try flagged.append(m.gpa, @intCast(i));
    }
    for (flagged.items) |i| try f(f_ctx, i);
}

/// 拆开捏在一起的顶点、去掉重复的边：偶流形变回 2 流形（上游 CleanupTopology）
pub fn cleanupTopology(m: *Impl) Allocator.Error!void {
    if (m.halfedge.size() == 0) return;
    try splitPinchedVerts(m);
    try dedupeEdges(m);
}

/// 清理拓扑，折叠短边、共线边，翻转退化三角形（上游 SimplifyTopology）。
/// 序号小于 first_new_vert 的顶点不折叠（布尔运算只动新产生的顶点）
pub fn simplifyTopology(m: *Impl, first_new_vert: i32) Allocator.Error!void {
    if (m.halfedge.size() == 0) return;
    try cleanupTopology(m);
    try collapseShortEdges(m, first_new_vert);
    try collapseColinearEdges(m, first_new_vert);
    try swapDegenerates(m, first_new_vert);
    // 合并顶点后法线变了
    try m.calculateVertNormals();
}

/// 同 simplifyTopology 但不折叠共线边（上游 RemoveDegenerates）
pub fn removeDegenerates(m: *Impl, first_new_vert: i32) Allocator.Error!void {
    if (m.halfedge.size() == 0) return;
    try cleanupTopology(m);
    try collapseShortEdges(m, first_new_vert);
    try swapDegenerates(m, first_new_vert);
    try m.calculateVertNormals();
}

const EdgeCtx = struct {
    m: *Impl,
    first_new_vert: i32,
    tol: f64,
    scratch: *std.ArrayList(i32),
    count: *usize,
};

fn collapseShortEdges(m: *Impl, first_new_vert: i32) Allocator.Error!void {
    var scratch: std.ArrayList(i32) = .empty;
    defer scratch.deinit(m.gpa);
    var count: usize = 0;
    // 短边可以跳过好几项检查，可能让误差叠加，所以一般只折叠 epsilon 以内的；
    // 布尔运算只动新顶点（first_new_vert > 0），不会叠加，放宽到 tolerance
    const ctx: EdgeCtx = .{ .m = m, .first_new_vert = first_new_vert, .tol = if (first_new_vert == 0) m.epsilon else m.tolerance, .scratch = &scratch, .count = &count };
    try forFlagged(m, ctx, struct {
        fn pred(c: EdgeCtx, edge: i32) bool {
            const h = &c.m.halfedge;
            if (h.pair(edge) < 0) return false;
            const start = h.startOf(edge);
            const end = h.endOf(edge);
            if (start < c.first_new_vert and end < c.first_new_vert) return false;
            const delta = c.m.vert_pos.items[@intCast(end)] - c.m.vert_pos.items[@intCast(start)];
            // 只有新顶点连旧顶点时放宽到 tol（旧顶点只允许移动 epsilon）
            const max_len = if (end < c.first_new_vert) c.tol * c.tol else c.m.epsilon * c.m.epsilon;
            return math.dot(delta, delta) < max_len;
        }
    }.pred, ctx, struct {
        fn f(c: EdgeCtx, edge: i32) Allocator.Error!void {
            if (try collapseEdge(c.m, edge, c.scratch, c.tol, c.first_new_vert)) c.count.* += 1;
            c.scratch.clearRetainingCapacity();
        }
    }.f);
}

fn collapseColinearEdges(m: *Impl, first_new_vert: i32) Allocator.Error!void {
    var scratch: std.ArrayList(i32) = .empty;
    defer scratch.deinit(m.gpa);
    while (true) {
        var count: usize = 0;
        const ctx: EdgeCtx = .{ .m = m, .first_new_vert = first_new_vert, .tol = -1, .scratch = &scratch, .count = &count };
        // 只去掉新顶点；共线不是局部判断，而是看起点周围是不是只有两个原始面（全局的共面分组，不会误差叠加）
        try forFlagged(m, ctx, struct {
            fn pred(c: EdgeCtx, edge: i32) bool {
                const h = &c.m.halfedge;
                const tri_ref = c.m.mesh_relation.tri_ref.items;
                const p = h.pair(edge);
                if (p < 0 or h.startOf(edge) < c.first_new_vert) return false;
                const ref0 = tri_ref[tri(edge)];
                var current = nextHalfedge(p);
                var ref1 = tri_ref[tri(current)];
                var ref1_updated = !ref0.sameFace(ref1);
                while (current != edge) {
                    current = nextHalfedge(h.pair(current));
                    const ref = tri_ref[tri(current)];
                    if (!ref.sameFace(ref0) and !ref.sameFace(ref1)) {
                        if (!ref1_updated) {
                            ref1 = ref;
                            ref1_updated = true;
                        } else return false;
                    }
                }
                return true;
            }
        }.pred, ctx, struct {
            fn f(c: EdgeCtx, edge: i32) Allocator.Error!void {
                if (try collapseEdge(c.m, edge, c.scratch, -1, 0)) c.count.* += 1;
                c.scratch.clearRetainingCapacity();
            }
        }.f);
        if (count == 0) break;
    }
}

fn swapDegenerates(m: *Impl, first_new_vert: i32) Allocator.Error!void {
    const gpa = m.gpa;
    var scratch: std.ArrayList(i32) = .empty;
    defer scratch.deinit(gpa);
    var stack: std.ArrayList(i32) = .empty;
    defer stack.deinit(gpa);
    const visited = try gpa.alloc(i32, m.halfedge.size());
    defer gpa.free(visited);
    @memset(visited, -1);
    var tag: i32 = 0;
    const Ctx = struct { m: *Impl, first_new_vert: i32, scratch: *std.ArrayList(i32), stack: *std.ArrayList(i32), visited: []i32, tag: *i32 };
    const ctx: Ctx = .{ .m = m, .first_new_vert = first_new_vert, .scratch = &scratch, .stack = &stack, .visited = visited, .tag = &tag };
    try forFlagged(m, ctx, struct {
        fn pred(c: Ctx, edge_in: i32) bool {
            const mm = c.m;
            const h = &mm.halfedge;
            const p = h.pair(edge_in);
            if (p < 0) return false;
            const tri_edge = triOf(edge_in);
            const pair_tri_edge = triOf(p);
            if (h.startOf(tri_edge[0]) < c.first_new_vert and h.startOf(tri_edge[1]) < c.first_new_vert and
                h.startOf(tri_edge[2]) < c.first_new_vert and h.startOf(pair_tri_edge[2]) < c.first_new_vert) return false;
            var proj = common.axisAlignedProjection(mm.face_normal.items[tri(edge_in)]);
            var v: [3]Vec2 = undefined;
            for (0..3) |i| v[i] = proj.apply(mm.vert_pos.items[@intCast(h.startOf(tri_edge[i]))]);
            if (common.ccw(v[0], v[1], v[2], mm.tolerance) > 0 or !is01Longest(v[0], v[1], v[2])) return false;
            // 换成邻居三角形的投影
            proj = common.axisAlignedProjection(mm.face_normal.items[tri(p)]);
            for (0..3) |i| v[i] = proj.apply(mm.vert_pos.items[@intCast(h.startOf(pair_tri_edge[i]))]);
            return common.ccw(v[0], v[1], v[2], mm.tolerance) > 0 or is01Longest(v[0], v[1], v[2]);
        }
    }.pred, ctx, struct {
        fn f(c: Ctx, edge: i32) Allocator.Error!void {
            c.tag.* += 1;
            try recursiveEdgeSwap(c.m, edge, c.tag, c.visited, c.stack, c.scratch);
            while (c.stack.pop()) |last| try recursiveEdgeSwap(c.m, last, c.tag, c.visited, c.stack, c.scratch);
        }
    }.f);
}

fn pairUp(m: *Impl, e0: i32, e1: i32) void {
    m.halfedge.setPair(e0, e1);
    m.halfedge.setPair(e1, e0);
}

/// 复制一个顶点（位置，有顶点法线时也复制法线），返回新序号
fn dupVert(m: *Impl, vert: i32) Allocator.Error!i32 {
    const new_vert: i32 = @intCast(m.vert_pos.items.len);
    const p = m.vert_pos.items[@intCast(vert)];
    try m.vert_pos.append(m.gpa, p);
    if (m.vert_normal.items.len > 0) {
        const n = m.vert_normal.items[@intCast(vert)];
        try m.vert_normal.append(m.gpa, n);
    }
    return new_vert;
}

/// 绕 halfedge 的起点一圈，每条出边的起点（和配对的终点）改成 vert
fn setVertAround(m: *Impl, halfedge: i32, vert: i32) void {
    var current = halfedge;
    while (true) {
        current = nextHalfedge(m.halfedge.pair(current));
        m.halfedge.setStart(current, vert);
        m.halfedge.setEnd(m.halfedge.pair(current), vert);
        if (current == halfedge) break;
    }
}

/// 三角形 old_face 的数据复制一份给新三角形
fn appendTriData(m: *Impl, old_face: usize) Allocator.Error!void {
    if (m.mesh_relation.tri_ref.items.len > 0) {
        const r = m.mesh_relation.tri_ref.items[old_face];
        try m.mesh_relation.tri_ref.append(m.gpa, r);
    }
    if (m.face_normal.items.len > 0) {
        const n = m.face_normal.items[old_face];
        try m.face_normal.append(m.gpa, n);
    }
}

/// 去掉一条 4 流形的边：复制终点让两组边分开；起点因此捏在一起时也复制（上游 DedupeEdge）
fn dedupeEdge(m: *Impl, edge: i32) Allocator.Error!void {
    const gpa = m.gpa;
    const h = &m.halfedge;
    // 绕终点
    const next_edge = nextHalfedge(edge);
    const start_vert = h.startOf(edge);
    const end_vert = h.startOf(next_edge);
    const end_prop = h.prop(next_edge);
    var current = h.pair(next_edge);
    while (current != edge) {
        const vert = h.startOf(current);
        if (vert == start_vert) {
            // 同一个拓扑整体：要加两个面才能拆开
            const new_vert = try dupVert(m, end_vert);
            current = h.pair(nextHalfedge(current));
            const opposite = h.pair(next_edge);
            updateVert(m, new_vert, current, opposite);

            var new_halfedge: i32 = @intCast(h.size());
            var old_face = tri(current);
            var outside_vert = h.startOf(current);
            try h.append(gpa, end_vert, -1, end_prop);
            try h.append(gpa, new_vert, -1, end_prop);
            try h.append(gpa, outside_vert, -1, h.prop(current));
            pairUp(m, new_halfedge + 2, h.pair(current));
            pairUp(m, new_halfedge + 1, current);
            try appendTriData(m, old_face);

            new_halfedge += 3;
            old_face = tri(opposite);
            outside_vert = h.startOf(opposite);
            try h.append(gpa, new_vert, -1, end_prop);
            try h.append(gpa, end_vert, -1, end_prop);
            try h.append(gpa, outside_vert, -1, h.prop(opposite));
            pairUp(m, new_halfedge + 2, h.pair(opposite));
            pairUp(m, new_halfedge + 1, opposite);
            pairUp(m, new_halfedge, new_halfedge - 3);
            try appendTriData(m, old_face);
            break;
        }
        current = h.pair(nextHalfedge(current));
    }
    if (current == edge) {
        // 分开的拓扑整体：不用加面
        const new_vert = try dupVert(m, end_vert);
        setVertAround(m, nextHalfedge(current), new_vert);
    }

    // 绕起点
    const p = h.pair(edge);
    current = h.pair(nextHalfedge(p));
    while (current != p) {
        if (h.startOf(current) == end_vert) break; // 连着：没有捏在一起
        current = h.pair(nextHalfedge(current));
    }
    if (current == p) {
        // 拆开上一步产生的捏点
        const new_vert = try dupVert(m, end_vert);
        setVertAround(m, nextHalfedge(current), new_vert);
    }
}

/// 绕 start_edge 的终点顺时针走到 end_edge，路上的边都改指 vert（上游 UpdateVert）
fn updateVert(m: *Impl, vert: i32, start_edge: i32, end_edge: i32) void {
    const h = &m.halfedge;
    var current = start_edge;
    while (current != end_edge) {
        h.setEnd(current, vert);
        current = nextHalfedge(current);
        h.setStart(current, vert);
        current = h.pair(current);
        std.debug.assert(current != start_edge);
    }
}

/// 折叠会产生非流形边时，改成复制两个顶点、把两边的流形反过来接上（上游 FormLoop）
fn formLoop(m: *Impl, current: i32, end: i32) Allocator.Error!void {
    const h = &m.halfedge;
    const start_vert = try dupVert0(m, h.startOf(current));
    const end_vert = try dupVert0(m, h.endOf(current));
    const old_match = h.pair(current);
    const new_match = h.pair(end);
    updateVert(m, start_vert, old_match, new_match);
    updateVert(m, end_vert, end, current);
    pairUp(m, current, new_match);
    pairUp(m, end, old_match);
    removeIfFolded(m, end);
}

/// 只复制位置（上游 FormLoop 不复制顶点法线）
fn dupVert0(m: *Impl, vert: i32) Allocator.Error!i32 {
    const new_vert: i32 = @intCast(m.vert_pos.items.len);
    const p = m.vert_pos.items[@intCast(vert)];
    try m.vert_pos.append(m.gpa, p);
    return new_vert;
}

fn collapseTri(m: *Impl, tri_edge: [3]i32) void {
    const h = &m.halfedge;
    if (h.pair(tri_edge[1]) == -1) return;
    pairUp(m, h.pair(tri_edge[1]), h.pair(tri_edge[2]));
    for (tri_edge) |e| h.set(e, -1, -1, h.prop(e));
}

/// 两个三角形对折贴在一起时一起删掉（上游 RemoveIfFolded）
fn removeIfFolded(m: *Impl, edge: i32) void {
    const h = &m.halfedge;
    const t0 = triOf(edge);
    const t1 = triOf(h.pair(edge));
    if (h.pair(t0[1]) == -1) return;
    if (h.startOf(t0[2]) != h.startOf(t1[2])) return;
    const pos = m.vert_pos.items;
    if (h.pair(t0[1]) == t1[2]) {
        if (h.pair(t0[2]) == t1[1]) {
            for (t0) |e| pos[@intCast(h.startOf(e))] = nan3();
        } else {
            pos[@intCast(h.startOf(t0[1]))] = nan3();
        }
    } else if (h.pair(t0[2]) == t1[1]) {
        pos[@intCast(h.startOf(t1[1]))] = nan3();
    }
    pairUp(m, h.pair(t0[1]), h.pair(t1[2]));
    pairUp(m, h.pair(t0[2]), h.pair(t1[1]));
    for (0..3) |i| {
        h.set(t0[i], -1, -1, -1);
        h.set(t1[i], -1, -1, -1);
    }
}

/// 去掉起点、折叠这条边；不能折叠时返回 false（上游 CollapseEdge）。
/// 折叠会产生 4 流形边时把网格拓扑上拆开。起点捏在一起时别折叠（起点会标成 NaN，但别的边还指着它）
fn collapseEdge(m: *Impl, edge: i32, edges: *std.ArrayList(i32), tol_in: f64, first_new_vert: i32) Allocator.Error!bool {
    const h = &m.halfedge;
    const tri_ref = m.mesh_relation.tri_ref.items;
    const tol = if (tol_in < 0) m.epsilon else tol_in;
    const p = h.pair(edge);
    if (p < 0) return false;
    const t0 = triOf(edge);
    const t1 = triOf(p);
    const start_vert = h.startOf(t0[0]);
    const end_vert = h.startOf(t0[1]);
    const p_new = m.vert_pos.items[@intCast(end_vert)];
    const p_old = m.vert_pos.items[@intCast(start_vert)];
    const delta = p_new - p_old;
    // 不检查起点是不是还是新顶点：它可能已经折叠到别的邻居，继续折叠也只是把它自己原来的邻居合在一起，误差不会叠得很远
    const max_len = if (end_vert < first_new_vert) tol * tol else m.epsilon * m.epsilon;
    const short_edge = math.dot(delta, delta) < max_len;

    // 绕起点检查
    var start = h.pair(t1[1]);
    var current = t1[2];
    if (!short_edge) {
        current = start;
        var ref_check = tri_ref[tri(p)];
        var p_last = m.vert_pos.items[@intCast(h.startOf(t1[2]))];
        while (current != t1[0]) {
            current = nextHalfedge(current);
            const p_next = m.vert_pos.items[@intCast(h.endOf(current))];
            const t = tri(current);
            const ref = tri_ref[t];
            const proj = common.axisAlignedProjection(m.face_normal.items[t]);
            // 边不再多余就不折叠（邻居折叠后可能变了）
            if (!ref.sameFace(ref_check)) {
                const old_ref = ref_check;
                ref_check = tri_ref[tri(edge)];
                if (!ref.sameFace(ref_check)) return false;
                if (ref.mesh_id != old_ref.mesh_id or ref.face_id != old_ref.face_id or
                    math.dot(m.face_normal.items[tri(p)], m.face_normal.items[t]) < -0.5)
                {
                    // 边分开两个面或很尖时只折叠共线的，免得沿切平面挪动太多
                    if (common.ccw(proj.apply(p_last), proj.apply(p_old), proj.apply(p_new), tol) != 0) return false;
                }
            }
            // 会让三角形翻面就不折叠
            if (common.ccw(proj.apply(p_next), proj.apply(p_last), proj.apply(p_new), m.epsilon) < 0) return false;
            p_last = p_next;
            current = h.pair(current);
        }
    }

    // 绕终点记下所有边
    {
        var c = h.pair(t0[1]);
        while (c != t1[2]) {
            c = nextHalfedge(c);
            try edges.append(m.gpa, c);
            c = h.pair(c);
        }
    }

    // 去掉起点，换成终点
    m.vert_pos.items[@intCast(start_vert)] = nan3();
    collapseTri(m, t1);

    // 绕起点
    const tri0 = tri(edge);
    const tri1 = tri(p);
    current = start;
    while (current != t0[2]) {
        current = nextHalfedge(current);
        if (m.num_prop > 0) {
            // 挪过去的三角形改用终点的属性
            const t = tri(current);
            if (tri_ref[t].sameFace(tri_ref[tri0])) {
                h.setProp(current, h.prop(nextHalfedge(edge)));
            } else if (tri_ref[t].sameFace(tri_ref[tri1])) {
                h.setProp(current, h.prop(p));
            }
        }
        const vert = h.endOf(current);
        const next = h.pair(current);
        for (edges.items, 0..) |e, i| {
            if (vert == h.endOf(e)) {
                try formLoop(m, e, current);
                start = next;
                edges.shrinkRetainingCapacity(i);
                break;
            }
        }
        current = next;
    }

    updateVert(m, end_vert, start, t0[2]);
    collapseTri(m, t0);
    removeIfFolded(m, start);
    return true;
}

/// 退化三角形的长边翻转，邻居跟着递归处理（上游 RecursiveEdgeSwap）
fn recursiveEdgeSwap(m: *Impl, edge: i32, tag: *i32, visited: []i32, stack: *std.ArrayList(i32), edges: *std.ArrayList(i32)) Allocator.Error!void {
    if (edge < 0) return;
    const h = &m.halfedge;
    const p = h.pair(edge);
    if (p < 0) return;
    // 防止无限递归
    if (visited[@intCast(edge)] == tag.* and visited[@intCast(p)] == tag.*) return;
    const t0 = triOf(edge);
    const t1 = triOf(p);
    var proj = common.axisAlignedProjection(m.face_normal.items[tri(edge)]);
    var v: [4]Vec2 = undefined;
    for (0..3) |i| v[i] = proj.apply(m.vert_pos.items[@intCast(h.startOf(t0[i]))]);
    // 只处理退化三角形的长边
    if (common.ccw(v[0], v[1], v[2], m.tolerance) > 0 or !is01Longest(v[0], v[1], v[2])) return;
    // 换成邻居的投影
    proj = common.axisAlignedProjection(m.face_normal.items[tri(p)]);
    for (0..3) |i| v[i] = proj.apply(m.vert_pos.items[@intCast(h.startOf(t0[i]))]);
    v[3] = proj.apply(m.vert_pos.items[@intCast(h.startOf(t1[2]))]);

    // 另一个三角形不退化才处理
    if (common.ccw(v[1], v[0], v[3], m.tolerance) <= 0) {
        if (!is01Longest(v[1], v[0], v[3])) return;
        // 两个面对面的长边退化三角形可以翻转
        try swapEdge(m, t0, t1, v);
        const e23 = v[3] - v[2];
        if (math.dot(e23, e23) < m.tolerance * m.tolerance) {
            tag.* += 1;
            _ = try collapseEdge(m, t0[2], edges, -1, 0);
            edges.clearRetainingCapacity();
        } else {
            visited[@intCast(edge)] = tag.*;
            visited[@intCast(p)] = tag.*;
            try stack.appendSlice(m.gpa, &.{ t1[1], t1[0], t0[1], t0[0] });
        }
        return;
    } else if (common.ccw(v[0], v[3], v[2], m.tolerance) <= 0 or common.ccw(v[1], v[2], v[3], m.tolerance) <= 0) {
        return;
    }
    // 一般情况
    try swapEdge(m, t0, t1, v);
    visited[@intCast(edge)] = tag.*;
    visited[@intCast(p)] = tag.*;
    try stack.appendSlice(m.gpa, &.{ h.pair(t1[0]), h.pair(t0[1]) });
}

/// 翻转 t0、t1 共用的边：两个三角形的 0 号顶点换成对面的 2 号顶点
fn swapEdge(m: *Impl, t0: [3]i32, t1: [3]i32, v: [4]Vec2) Allocator.Error!void {
    const h = &m.halfedge;
    const v0 = h.startOf(t0[2]);
    const v1 = h.startOf(t1[2]);
    h.setStart(t0[0], v1);
    h.setEnd(t0[2], v1);
    h.setStart(t1[0], v0);
    h.setEnd(t1[2], v0);
    pairUp(m, t0[0], h.pair(t1[2]));
    pairUp(m, t1[0], h.pair(t0[2]));
    pairUp(m, t0[2], t1[2]);
    // 两个三角形现在都在邻居三角形里
    const tri0 = tri(t0[0]);
    const tri1 = tri(t1[0]);
    m.face_normal.items[tri0] = m.face_normal.items[tri1];
    m.mesh_relation.tri_ref.items[tri0] = m.mesh_relation.tri_ref.items[tri1];
    const l01 = math.length(v[1] - v[0]);
    const l02 = math.length(v[2] - v[0]);
    const a = @max(0.0, @min(1.0, l02 / l01));
    // 有属性时插值出新的属性顶点
    if (m.properties.items.len > 0) {
        h.setProp(t0[1], h.prop(t1[0]));
        h.setProp(t0[0], h.prop(t1[2]));
        h.setProp(t0[2], h.prop(t1[2]));
        const num_prop = m.num_prop;
        const new_prop: i32 = @intCast(m.properties.items.len / num_prop);
        const idx0: usize = @intCast(h.prop(t1[0]));
        const idx1: usize = @intCast(h.prop(t1[1]));
        try m.properties.ensureUnusedCapacity(m.gpa, num_prop);
        for (0..num_prop) |k| {
            const props = m.properties.items;
            m.properties.appendAssumeCapacity(a * props[num_prop * idx0 + k] + (1 - a) * props[num_prop * idx1 + k]);
        }
        h.setProp(t1[0], new_prop);
        h.setProp(t0[2], new_prop);
    }
    // 新边已经存在时复制顶点、拆开网格
    var current = h.pair(t1[0]);
    const end_vert = h.endOf(t1[1]);
    while (current != t0[1]) {
        current = nextHalfedge(current);
        if (h.endOf(current) == end_vert) {
            try formLoop(m, t0[2], current);
            removeIfFolded(m, t0[2]);
            return;
        }
        current = h.pair(current);
    }
}

/// 一个顶点有好几圈半边（捏在一起）时，多出来的每圈复制一个顶点（上游 SplitPinchedVerts）
fn splitPinchedVerts(m: *Impl) Allocator.Error!void {
    const gpa = m.gpa;
    const n = m.halfedge.size();
    const vert_done = try gpa.alloc(bool, m.numVert());
    defer gpa.free(vert_done);
    @memset(vert_done, false);
    const edge_done = try gpa.alloc(bool, n);
    defer gpa.free(edge_done);
    @memset(edge_done, false);
    for (0..n) |i| {
        if (edge_done[i]) continue;
        const e: i32 = @intCast(i);
        var vert = m.halfedge.startOf(e);
        if (vert == -1) continue;
        const dup = vert_done[@intCast(vert)];
        if (dup) {
            vert = try dupVert0(m, vert);
        } else {
            vert_done[@intCast(vert)] = true;
        }
        var current = e;
        while (true) {
            current = nextHalfedge(m.halfedge.pair(current));
            edge_done[@intCast(current)] = true;
            if (dup) {
                m.halfedge.setStart(current, vert);
                m.halfedge.setEnd(m.halfedge.pair(current), vert);
            }
            if (current == e) break;
        }
    }
}

/// 同一个起点出发、终点也一样的多条半边：除了序号最小的都拆开（上游 DedupeEdges），直到没有为止
fn dedupeEdges(m: *Impl) Allocator.Error!void {
    const gpa = m.gpa;
    const Entry = struct { end: i32, edge: i32 };
    var entries: std.ArrayList(Entry) = .empty;
    defer entries.deinit(gpa);
    var duplicates: std.ArrayList(i32) = .empty;
    defer duplicates.deinit(gpa);
    while (true) {
        const n = m.halfedge.size();
        const h = &m.halfedge;
        const done = try gpa.alloc(bool, n);
        defer gpa.free(done);
        @memset(done, false);
        duplicates.clearRetainingCapacity();
        for (0..n) |i| {
            if (done[i]) continue;
            const e: i32 = @intCast(i);
            if (h.startOf(e) == -1 or h.endOf(e) == -1) continue;
            // 第一遍：这一圈每个终点的最小半边序号（排序后同终点的第一个）
            entries.clearRetainingCapacity();
            var current = e;
            while (true) {
                current = nextHalfedge(h.pair(current));
                done[@intCast(current)] = true;
                if (h.startOf(current) != -1 and h.endOf(current) != -1) try entries.append(gpa, .{ .end = h.endOf(current), .edge = current });
                if (current == e) break;
            }
            std.sort.pdq(Entry, entries.items, {}, struct {
                fn lt(_: void, a: Entry, b: Entry) bool {
                    return if (a.end != b.end) a.end < b.end else a.edge < b.edge;
                }
            }.lt);
            // 第二遍：按绕圈的顺序报告不是最小的那些（和上游报告顺序一样，结果确定）
            current = e;
            while (true) {
                current = nextHalfedge(h.pair(current));
                if (h.startOf(current) != -1 and h.endOf(current) != -1) {
                    const end = h.endOf(current);
                    const first = std.sort.lowerBound(Entry, entries.items, end, struct {
                        fn cmp(ctx: i32, x: Entry) std.math.Order {
                            return std.math.order(ctx, x.end);
                        }
                    }.cmp);
                    if (entries.items[first].edge != current) try duplicates.append(gpa, current);
                }
                if (current == e) break;
            }
        }
        if (duplicates.items.len == 0) break;
        for (duplicates.items) |d| try dedupeEdge(m, d);
    }
}
