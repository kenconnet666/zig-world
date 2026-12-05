//! 布尔运算的结果组装（上游 boolean_result.cpp）：按运算把缠绕数换成「包含次数」，留下的旧顶点和新交点进结果；
//! 每条被打断的旧边、每对相交的面之间的新边，按边上的位置把起点和终点配成对，分到两边的面里；
//! 没被打断的旧边整条复制；然后多边形面三角化、补属性、改网格编号、简化拓扑、排序。
//! 移植自 Manifold v3.5.2 src/boolean_result.cpp、shared.h（GetBarycentric）（Apache-2.0）。
//!
//! 和上游不同（自己定的）：上游用 std::map 按键收集每条边上的点再按键的顺序处理，这里收集成（键, 序号）的数组排序，
//! 顺序一样；配对前的划分照 libc++ 的 std::partition 写（两头往中间交换），同位置的点先后和上游一致。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("../mesh/impl.zig");
const boolean3 = @import("boolean3.zig");
const face_op = @import("../mesh/face_op.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Halfedge = impl_mod.Halfedge;
const TriRef = impl_mod.TriRef;
const Vec3 = math.Vec3d;
const Box = math.Aabbd;
const Boolean3 = boolean3.Boolean3;
const OpType = boolean3.OpType;

fn absI(x: i32) i32 {
    return if (x < 0) -x else x;
}

/// dst[i] = init + Σ_{j<i} |src[j]|，返回总数（上游 exclusive_scan + AbsSum）
fn absScan(dst: []i32, src: []const i32, init: i32) i32 {
    var acc = init;
    for (dst, src) |*d, s| {
        d.* = acc;
        acc += absI(s);
    }
    return acc;
}

/// 包含次数不是 ±1 的顶点复制多份（上游 DuplicateVerts）
fn duplicateVerts(out: []Vec3, inclusion: []const i32, vert_r: []const i32, pos: []const Vec3) void {
    for (inclusion, vert_r, pos) |inc, r, p| {
        for (0..@intCast(absI(inc))) |i| out[@as(usize, @intCast(r)) + i] = p;
    }
}

/// 边上的一个点：沿边的位置、输出顶点、碰撞序号（同位置时按它排，结果确定）、是不是一段的起点
const EdgePos = struct {
    edge_pos: f64,
    vert: i32,
    collision_id: i32,
    is_start: bool,

    fn lessThan(_: void, a: EdgePos, b: EdgePos) bool {
        return a.edge_pos < b.edge_pos or (a.edge_pos == b.edge_pos and a.collision_id < b.collision_id);
    }
};

/// 按键收集的边上的点（键：旧边的半边序号，或者 (P 的面, Q 的面)）
const EdgeEntry = struct { key: u64, seq: u32, pos: EdgePos };

fn pairKey(a: i32, b: i32) u64 {
    return (@as(u64, @as(u32, @intCast(a))) << 32) | @as(u32, @intCast(b));
}

/// 每个交点加进它所在的旧边，以及它产生的两条新边（交点所在面和旧边两侧的面）（上游 AddNewEdgeVerts）
fn addNewEdgeVerts(gpa: Allocator, edges_p: *std.ArrayList(EdgeEntry), edges_new: *std.ArrayList(EdgeEntry), p1q2: []const [2]i32, inc12: []const i32, v12r: []const i32, halfedge_p: *const impl_mod.Halfedges, forward: bool, offset: usize) Allocator.Error!void {
    for (p1q2, inc12, v12r, 0..) |pq, inclusion, vert, i| {
        const edge_p = pq[if (forward) 0 else 1];
        const face_q = pq[if (forward) 1 else 0];
        var key_right = [2]i32{ @divTrunc(halfedge_p.pair(edge_p), 3), face_q };
        if (!forward) std.mem.swap(i32, &key_right[0], &key_right[1]);
        var key_left = [2]i32{ @divTrunc(edge_p, 3), face_q };
        if (!forward) std.mem.swap(i32, &key_left[0], &key_left[1]);
        const direction = inclusion < 0;
        const targets = [3]struct { start: bool, list: *std.ArrayList(EdgeEntry), key: u64 }{
            .{ .start = direction, .list = edges_p, .key = @intCast(edge_p) },
            .{ .start = direction != !forward, .list = edges_new, .key = pairKey(key_right[0], key_right[1]) },
            .{ .start = direction != forward, .list = edges_new, .key = pairKey(key_left[0], key_left[1]) },
        };
        for (targets) |t| {
            for (0..@intCast(absI(inclusion))) |j| {
                try t.list.append(gpa, .{ .key = t.key, .seq = @intCast(t.list.items.len), .pos = .{ .edge_pos = 0, .vert = vert + @as(i32, @intCast(j)), .collision_id = @intCast(i + offset), .is_start = t.start } });
            }
        }
    }
}

/// 按键分组（键相同的保持加入顺序），返回每组的起止
fn groupByKey(gpa: Allocator, entries: []EdgeEntry) Allocator.Error![]usize {
    std.sort.pdq(EdgeEntry, entries, {}, struct {
        fn lt(_: void, a: EdgeEntry, b: EdgeEntry) bool {
            return if (a.key != b.key) a.key < b.key else a.seq < b.seq;
        }
    }.lt);
    var bounds: std.ArrayList(usize) = .empty;
    errdefer bounds.deinit(gpa);
    for (entries, 0..) |e, i| {
        if (i == 0 or e.key != entries[i - 1].key) try bounds.append(gpa, i);
    }
    try bounds.append(gpa, entries.len);
    return bounds.toOwnedSlice(gpa);
}

/// 起点和终点配成边（上游 PairUp）：起点放前面（照 libc++ 的 std::partition），两半各自按位置稳定排序，第 i 个起点配第 i 个终点
fn pairUp(edge_pos: []EdgePos, ctx: anytype, comptime f: fn (@TypeOf(ctx), Halfedge) void) void {
    const n_edges = edge_pos.len / 2;
    // libc++ 双向迭代器版本的 std::partition
    var first: usize = 0;
    var last: usize = edge_pos.len;
    const middle = blk: while (true) {
        while (true) {
            if (first == last) break :blk first;
            if (!edge_pos[first].is_start) break;
            first += 1;
        }
        while (true) {
            last -= 1;
            if (first == last) break :blk first;
            if (edge_pos[last].is_start) break;
        }
        std.mem.swap(EdgePos, &edge_pos[first], &edge_pos[last]);
        first += 1;
    };
    std.debug.assert(middle == n_edges); // 非流形的边
    std.sort.block(EdgePos, edge_pos[0..middle], {}, EdgePos.lessThan);
    std.sort.block(EdgePos, edge_pos[middle..], {}, EdgePos.lessThan);
    for (0..n_edges) |i| f(ctx, .{ .start_vert = edge_pos[i].vert, .end_vert = edge_pos[i + n_edges].vert, .paired_halfedge = -1, .prop_vert = 0 });
}

/// 一对半边写进左右两个面（左面正向、右面反向）
const EdgeWriter = struct {
    face_halfedges: []Halfedge,
    halfedge_ref: []TriRef,
    face_ptr: []i32,
    face_left: i32,
    face_right: i32,
    forward_ref: TriRef,
    backward_ref: TriRef,

    fn write(w: *const EdgeWriter, e_in: Halfedge) void {
        var e = e_in;
        const forward_edge = w.face_ptr[@intCast(w.face_left)];
        w.face_ptr[@intCast(w.face_left)] += 1;
        const backward_edge = w.face_ptr[@intCast(w.face_right)];
        w.face_ptr[@intCast(w.face_right)] += 1;
        e.paired_halfedge = backward_edge;
        w.face_halfedges[@intCast(forward_edge)] = e;
        w.halfedge_ref[@intCast(forward_edge)] = w.forward_ref;
        std.mem.swap(i32, &e.start_vert, &e.end_vert);
        e.paired_halfedge = forward_edge;
        w.face_halfedges[@intCast(backward_edge)] = e;
        w.halfedge_ref[@intCast(backward_edge)] = w.backward_ref;
    }
};

/// 被打断的旧边：边上的交点加上按包含次数留下的两个端点，沿边排序配对（上游 AppendPartialEdges）
fn appendPartialEdges(gpa: Allocator, out: *const Impl, face_halfedges: []Halfedge, whole_halfedge: []bool, face_ptr: []i32, entries: []EdgeEntry, halfedge_ref: []TriRef, in_p: *const Impl, inc03: []const i32, vp2r: []const i32, face_p2r: []const i32, forward: bool) Allocator.Error!void {
    const bounds = try groupByKey(gpa, entries);
    defer gpa.free(bounds);
    var edge_pos: std.ArrayList(EdgePos) = .empty;
    defer edge_pos.deinit(gpa);
    const pos_p = in_p.vert_pos.items;
    const h = &in_p.halfedge;
    for (bounds[0 .. bounds.len - 1], bounds[1..]) |b, e| {
        const edge_p: i32 = @intCast(entries[b].key);
        edge_pos.clearRetainingCapacity();
        for (entries[b..e]) |x| try edge_pos.append(gpa, x.pos);
        std.sort.block(EdgePos, edge_pos.items, {}, EdgePos.lessThan);

        const pair_p = h.pair(edge_p);
        whole_halfedge[@intCast(edge_p)] = false;
        whole_halfedge[@intCast(pair_p)] = false;
        const v_start = h.startOf(edge_p);
        const v_end = h.endOf(edge_p);
        const edge_vec = pos_p[@intCast(v_end)] - pos_p[@intCast(v_start)];
        // 交点沿边的位置
        for (edge_pos.items) |*x| x.edge_pos = math.dot(out.vert_pos.items[@intCast(x.vert)], edge_vec);
        // 两个端点（按包含次数复制）
        for ([2]i32{ v_start, v_end }, [2]bool{ true, false }) |v, is_start_end| {
            const inclusion = inc03[@intCast(v)];
            var p: EdgePos = .{ .edge_pos = math.dot(out.vert_pos.items[@intCast(vp2r[@intCast(v)])], edge_vec), .vert = vp2r[@intCast(v)], .collision_id = std.math.maxInt(i32), .is_start = if (is_start_end) inclusion > 0 else inclusion < 0 };
            for (0..@intCast(absI(inclusion))) |_| {
                try edge_pos.append(gpa, p);
                p.vert += 1;
            }
        }
        // 包含次数为负时半边反向，引用的是终点（逆时针下一个），只对留下的旧顶点有效，新顶点之后会忽略
        const face_left_p = @divTrunc(edge_p, 3);
        const face_right_p = @divTrunc(pair_p, 3);
        const w: EdgeWriter = .{
            .face_halfedges = face_halfedges,
            .halfedge_ref = halfedge_ref,
            .face_ptr = face_ptr,
            .face_left = face_p2r[@intCast(face_left_p)],
            .face_right = face_p2r[@intCast(face_right_p)],
            .forward_ref = .{ .mesh_id = if (forward) 0 else 1, .original_id = -1, .face_id = face_left_p, .coplanar_id = -1 },
            .backward_ref = .{ .mesh_id = if (forward) 0 else 1, .original_id = -1, .face_id = face_right_p, .coplanar_id = -1 },
        };
        pairUp(edge_pos.items, &w, EdgeWriter.write);
    }
}

/// 两个面相交出的新边：点沿最长的方向排序配对（上游 AppendNewEdges）
fn appendNewEdges(gpa: Allocator, out: *const Impl, face_halfedges: []Halfedge, face_ptr: []i32, entries: []EdgeEntry, halfedge_ref: []TriRef, face_pq2r: []const i32, num_face_p: usize) Allocator.Error!void {
    const bounds = try groupByKey(gpa, entries);
    defer gpa.free(bounds);
    var edge_pos: std.ArrayList(EdgePos) = .empty;
    defer edge_pos.deinit(gpa);
    const pos_r = out.vert_pos.items;
    for (bounds[0 .. bounds.len - 1], bounds[1..]) |b, e| {
        const face_p: i32 = @intCast(entries[b].key >> 32);
        const face_q: i32 = @intCast(entries[b].key & 0xffffffff);
        edge_pos.clearRetainingCapacity();
        for (entries[b..e]) |x| try edge_pos.append(gpa, x.pos);
        std.sort.block(EdgePos, edge_pos.items, {}, EdgePos.lessThan);
        var bbox: Box = .{};
        for (edge_pos.items) |x| bbox = bbox.addPoint(pos_r[@intCast(x.vert)]);
        const size = bbox.size();
        // 沿最长的方向排
        const axis: usize = if (size[0] > size[1] and size[0] > size[2]) 0 else if (size[1] > size[2]) 1 else 2;
        for (edge_pos.items) |*x| {
            const p: [3]f64 = pos_r[@intCast(x.vert)];
            x.edge_pos = p[axis];
        }
        const w: EdgeWriter = .{
            .face_halfedges = face_halfedges,
            .halfedge_ref = halfedge_ref,
            .face_ptr = face_ptr,
            .face_left = face_pq2r[@intCast(face_p)],
            .face_right = face_pq2r[num_face_p + @as(usize, @intCast(face_q))],
            .forward_ref = .{ .mesh_id = 0, .original_id = -1, .face_id = face_p, .coplanar_id = -1 },
            .backward_ref = .{ .mesh_id = 1, .original_id = -1, .face_id = face_q, .coplanar_id = -1 },
        };
        pairUp(edge_pos.items, &w, EdgeWriter.write);
    }
}

/// 没被打断的旧边整条复制（包含次数是几就复制几份）（上游 AppendWholeEdges / DuplicateHalfedges）
fn appendWholeEdges(face_ptr: []i32, face_halfedges: []Halfedge, halfedge_ref: []TriRef, in_p: *const Impl, whole_halfedge: []const bool, inc03: []const i32, vp2r: []const i32, face_p2r: []const i32, forward: bool) void {
    const h = &in_p.halfedge;
    for (0..h.size()) |i| {
        if (!whole_halfedge[i]) continue;
        const idx: i32 = @intCast(i);
        var start_vert = h.startOf(idx);
        var end_vert = h.endOf(idx);
        if (start_vert >= end_vert) continue;
        const inclusion = inc03[@intCast(start_vert)];
        if (inclusion == 0) continue;
        if (inclusion < 0) std.mem.swap(i32, &start_vert, &end_vert);
        start_vert = vp2r[@intCast(start_vert)];
        end_vert = vp2r[@intCast(end_vert)];
        const prop_vert = h.prop(idx);
        const pair = h.pair(idx);
        const pair_prop_vert = h.prop(pair);
        const face_left_p = @divTrunc(idx, 3);
        const new_face = face_p2r[@intCast(face_left_p)];
        const face_right_p = @divTrunc(pair, 3);
        const face_right = face_p2r[@intCast(face_right_p)];
        const forward_ref: TriRef = .{ .mesh_id = if (forward) 0 else 1, .original_id = -1, .face_id = face_left_p, .coplanar_id = -1 };
        const backward_ref: TriRef = .{ .mesh_id = if (forward) 0 else 1, .original_id = -1, .face_id = face_right_p, .coplanar_id = -1 };
        for (0..@intCast(absI(inclusion))) |_| {
            const forward_edge = face_ptr[@intCast(new_face)];
            face_ptr[@intCast(new_face)] += 1;
            const backward_edge = face_ptr[@intCast(face_right)];
            face_ptr[@intCast(face_right)] += 1;
            face_halfedges[@intCast(forward_edge)] = .{ .start_vert = start_vert, .end_vert = end_vert, .paired_halfedge = backward_edge, .prop_vert = prop_vert };
            face_halfedges[@intCast(backward_edge)] = .{ .start_vert = end_vert, .end_vert = start_vert, .paired_halfedge = forward_edge, .prop_vert = pair_prop_vert };
            halfedge_ref[@intCast(forward_edge)] = forward_ref;
            halfedge_ref[@intCast(backward_edge)] = backward_ref;
            start_vert += 1;
            end_vert += 1;
        }
    }
}

/// 点在三角形里的重心坐标；离顶点或边在 tolerance 内时精确地给 1 或 0（上游 GetBarycentric）
fn getBarycentric(v: Vec3, tri_pos: [3]Vec3, tolerance: f64) Vec3 {
    const edges = [3]Vec3{ tri_pos[2] - tri_pos[1], tri_pos[0] - tri_pos[2], tri_pos[1] - tri_pos[0] };
    const d2 = [3]f64{ math.dot(edges[0], edges[0]), math.dot(edges[1], edges[1]), math.dot(edges[2], edges[2]) };
    const long_side: usize = if (d2[0] > d2[1] and d2[0] > d2[2]) 0 else if (d2[1] > d2[2]) 1 else 2;
    const cross_p = math.cross(edges[0], edges[1]);
    const area2 = math.dot(cross_p, cross_p);
    const tol2 = tolerance * tolerance;
    var uvw: [3]f64 = .{ 0, 0, 0 };
    for (0..3) |i| {
        const dv = v - tri_pos[i];
        if (math.dot(dv, dv) < tol2) {
            // 在顶点上
            uvw[i] = 1;
            return uvw;
        }
    }
    if (d2[long_side] < tol2) return .{ 1, 0, 0 }; // 退化成点
    if (area2 > d2[long_side] * tol2) { // 三角形
        for (0..3) |i| {
            const j = (i + 1) % 3;
            const cross_pv = math.cross(edges[i], v - tri_pos[j]);
            const area2v = math.dot(cross_pv, cross_pv);
            // 在边上
            uvw[i] = if (area2v < d2[i] * tol2) 0 else math.dot(cross_pv, cross_p);
        }
        const sum = uvw[0] + uvw[1] + uvw[2];
        return @as(Vec3, uvw) / math.splat(math.Vec3d, sum);
    }
    // 退化成线段
    const next_v = (long_side + 1) % 3;
    const alpha = math.dot(v - tri_pos[next_v], edges[long_side]) / d2[long_side];
    uvw[long_side] = 0;
    uvw[next_v] = 1 - alpha;
    uvw[(next_v + 1) % 3] = alpha;
    return uvw;
}

/// 结果的属性：每个角按重心坐标在来源三角形里插值；在旧顶点上或旧边上且属性顶点相同的角共用一个属性顶点（上游 CreateProperties）
fn createProperties(out: *Impl, in_p: *const Impl, in_q: *const Impl, invert_q: bool) Allocator.Error!void {
    const gpa = out.gpa;
    const num_prop_p = in_p.num_prop;
    const num_prop_q = in_q.num_prop;
    const num_prop = @max(num_prop_p, num_prop_q);
    out.num_prop = num_prop;
    if (num_prop == 0) return;
    const num_tri = out.numTri();
    const h = &out.halfedge;
    const tri_ref = out.mesh_relation.tri_ref.items;

    const bary = try gpa.alloc(Vec3, h.size());
    defer gpa.free(bary);
    for (0..num_tri) |t| {
        const tri: i32 = @intCast(t);
        if (h.startOf(3 * tri) < 0) continue;
        const ref = tri_ref[t];
        const src = if (ref.mesh_id == 0) in_p else in_q;
        var tri_pos: [3]Vec3 = undefined;
        for (0..3) |j| tri_pos[j] = src.vert_pos.items[@intCast(src.halfedge.startOf(3 * ref.face_id + @as(i32, @intCast(j))))];
        for (0..3) |i| bary[3 * t + i] = getBarycentric(out.vert_pos.items[@intCast(h.startOf(3 * tri + @as(i32, @intCast(i))))], tri_pos, out.epsilon);
    }

    // 键：(来自 P?, 位置顶点或「不在」, 属性顶点 1, 属性顶点 2)
    const id_miss_prop: i32 = @intCast(out.numVert());
    const Bin = struct { key: [3]i32, idx: i32 };
    var prop_idx: std.AutoHashMapUnmanaged(i32, std.ArrayList(Bin)) = .empty;
    defer {
        var it = prop_idx.valueIterator();
        while (it.next()) |b| b.deinit(gpa);
        prop_idx.deinit(gpa);
    }
    const miss_q = try gpa.alloc(i32, in_q.numPropVert());
    defer gpa.free(miss_q);
    @memset(miss_q, -1);
    const miss_p = try gpa.alloc(i32, in_p.numPropVert());
    defer gpa.free(miss_p);
    @memset(miss_p, -1);

    out.properties.clearRetainingCapacity();
    try out.properties.ensureTotalCapacity(gpa, out.numVert() * num_prop);
    var idx: i32 = 0;
    for (0..num_tri) |t| {
        const tri: i32 = @intCast(t);
        // 跳过折叠掉的三角形
        if (h.startOf(3 * tri) < 0) continue;
        const ref = tri_ref[t];
        const pq = ref.mesh_id == 0;
        const old_num_prop = if (pq) num_prop_p else num_prop_q;
        const props = if (pq) in_p.properties.items else in_q.properties.items;
        const src_h = if (pq) &in_p.halfedge else &in_q.halfedge;
        // 差运算里 Q 的三角形在结果里翻了面，Q 带的世界坐标法线（属性 0..2）要反向
        const negate_normals = !pq and invert_q and old_num_prop >= 3 and Impl.triHasNormals(&in_q.mesh_relation, @intCast(ref.face_id));
        for (0..3) |i| {
            const vert = h.startOf(3 * tri + @as(i32, @intCast(i)));
            const uvw: [3]f64 = bary[3 * t + i];
            var key = [4]i32{ @intFromBool(pq), id_miss_prop, -1, -1 };
            if (old_num_prop > 0) {
                var edge: i32 = -2;
                for (0..3) |j| {
                    if (uvw[j] == 1) {
                        // 在旧顶点上：属性顶点也要一样
                        key[2] = src_h.prop(3 * ref.face_id + @as(i32, @intCast(j)));
                        edge = -1;
                        break;
                    }
                    if (uvw[j] == 0) edge = @intCast(j);
                }
                if (edge >= 0) {
                    // 在旧边上：两端的属性顶点都要一样
                    const p0 = src_h.prop(3 * ref.face_id + @as(i32, @intCast((@as(usize, @intCast(edge)) + 1) % 3)));
                    const p1 = src_h.prop(3 * ref.face_id + @as(i32, @intCast((@as(usize, @intCast(edge)) + 2) % 3)));
                    key[1] = vert;
                    key[2] = @min(p0, p1);
                    key[3] = @max(p0, p1);
                } else if (edge == -2) {
                    key[1] = vert;
                }
            }
            if (key[1] == id_miss_prop and key[2] >= 0) {
                // 只看 (来自哪边, 属性顶点)：key[0] = 1 是来自 P
                const entry = if (key[0] == 1) &miss_p[@intCast(key[2])] else &miss_q[@intCast(key[2])];
                if (entry.* >= 0) {
                    h.setProp(3 * tri + @as(i32, @intCast(i)), entry.*);
                    continue;
                }
                entry.* = idx;
            } else {
                const gop = try prop_idx.getOrPut(gpa, key[1]);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                const k3 = [3]i32{ key[0], key[2], key[3] };
                var found = false;
                for (gop.value_ptr.items) |b| {
                    if (std.mem.eql(i32, &b.key, &k3)) {
                        found = true;
                        h.setProp(3 * tri + @as(i32, @intCast(i)), b.idx);
                        break;
                    }
                }
                if (found) continue;
                try gop.value_ptr.append(gpa, .{ .key = k3, .idx = idx });
            }
            h.setProp(3 * tri + @as(i32, @intCast(i)), idx);
            idx += 1;
            for (0..num_prop) |p| {
                if (p < old_num_prop) {
                    var old: Vec3 = undefined;
                    inline for (0..3) |j| old[j] = props[old_num_prop * @as(usize, @intCast(src_h.prop(3 * ref.face_id + @as(i32, j)))) + p];
                    var val = math.dot(@as(Vec3, uvw), old);
                    if (negate_normals and p < 3) val = -val;
                    try out.properties.append(gpa, val);
                } else {
                    try out.properties.append(gpa, 0);
                }
            }
        }
    }
}

/// 三角形的来源从（0 = P / 1 = Q, 面）换成输入三角形的 TriRef，网格编号表合起来（上游 UpdateReference）
fn updateReference(out: *Impl, in_p: *const Impl, in_q: *const Impl, invert_q: bool) Allocator.Error!void {
    // Q 的网格编号加一个偏移，和 P 的分开
    const offset_q: i32 = impl_mod.peekNextId();
    for (out.mesh_relation.tri_ref.items) |*r| {
        const tri: usize = @intCast(r.face_id);
        const pq = r.mesh_id == 0;
        r.* = if (pq) in_p.mesh_relation.tri_ref.items[tri] else in_q.mesh_relation.tri_ref.items[tri];
        if (!pq) r.mesh_id += offset_q;
    }
    const tp = &in_p.mesh_relation.mesh_id_transform;
    for (tp.ids.items, tp.rels.items) |id, rel| try out.mesh_relation.mesh_id_transform.put(out.gpa, id, rel);
    const tq = &in_q.mesh_relation.mesh_id_transform;
    for (tq.ids.items, tq.rels.items) |id, rel_in| {
        var rel = rel_in;
        rel.back_side = rel.back_side != invert_q;
        try out.mesh_relation.mesh_id_transform.put(out.gpa, id + offset_q, rel);
    }
}

/// 组装布尔运算的结果（上游 Boolean3::Result）
pub fn result(b: *const Boolean3, op: OpType) Allocator.Error!Impl {
    const gpa = b.gpa;
    const in_p = b.in_p;
    const in_q = b.in_q;
    std.debug.assert(b.expand_p == (op == .add));
    const c1: i32 = if (op == .intersect) 0 else 1;
    const c2: i32 = if (op == .add) 1 else 0;
    const c3: i32 = if (op == .intersect) 1 else -1;

    var out: Impl = .init(gpa);
    errdefer out.deinit();
    if (in_p.status != .no_error) {
        out.status = in_p.status;
        return out;
    }
    if (in_q.status != .no_error) {
        out.status = in_q.status;
        return out;
    }
    if (in_p.isEmpty()) {
        if (!in_q.isEmpty() and op == .add) {
            out.deinit();
            return in_q.clone();
        }
        return out;
    } else if (in_q.isEmpty()) {
        if (op == .intersect) return out;
        out.deinit();
        return in_p.clone();
    }
    const invert_q = op == .subtract;

    // 缠绕数按运算换成包含次数
    const x12 = b.xv12.x12.items;
    const x21 = b.xv21.x12.items;
    const inc12 = try gpa.alloc(i32, x12.len);
    defer gpa.free(inc12);
    for (inc12, x12) |*o, v| o.* = c3 * v;
    const inc21 = try gpa.alloc(i32, x21.len);
    defer gpa.free(inc21);
    for (inc21, x21) |*o, v| o.* = c3 * v;
    const inc03 = try gpa.alloc(i32, b.w03.len);
    defer gpa.free(inc03);
    for (inc03, b.w03) |*o, v| o.* = c1 + c3 * v;
    const inc30 = try gpa.alloc(i32, b.w30.len);
    defer gpa.free(inc30);
    for (inc30, b.w30) |*o, v| o.* = c2 + c3 * v;

    const vp2r = try gpa.alloc(i32, in_p.numVert());
    defer gpa.free(vp2r);
    var num_vert_r = absScan(vp2r, inc03, 0);
    const n_pv = num_vert_r;
    const vq2r = try gpa.alloc(i32, in_q.numVert());
    defer gpa.free(vq2r);
    num_vert_r = absScan(vq2r, inc30, num_vert_r);
    const n_qv = num_vert_r - n_pv;
    const v12r = try gpa.alloc(i32, x12.len);
    defer gpa.free(v12r);
    num_vert_r = absScan(v12r, inc12, num_vert_r);
    const v21r = try gpa.alloc(i32, x21.len);
    defer gpa.free(v21r);
    num_vert_r = absScan(v21r, inc21, num_vert_r);

    if (num_vert_r == 0) return out;
    out.epsilon = @max(in_p.epsilon, in_q.epsilon);
    out.tolerance = @max(in_p.tolerance, in_q.tolerance);

    // 顶点：包含次数不是 ±1 的复制多份
    try out.vert_pos.resize(gpa, @intCast(num_vert_r));
    duplicateVerts(out.vert_pos.items, inc03, vp2r, in_p.vert_pos.items);
    duplicateVerts(out.vert_pos.items, inc30, vq2r, in_q.vert_pos.items);
    duplicateVerts(out.vert_pos.items, inc12, v12r, b.xv12.v12.items);
    duplicateVerts(out.vert_pos.items, inc21, v21r, b.xv21.v12.items);

    // 交点加进旧边和新边
    var edges_p: std.ArrayList(EdgeEntry) = .empty;
    defer edges_p.deinit(gpa);
    var edges_q: std.ArrayList(EdgeEntry) = .empty;
    defer edges_q.deinit(gpa);
    var edges_new: std.ArrayList(EdgeEntry) = .empty;
    defer edges_new.deinit(gpa);
    try addNewEdgeVerts(gpa, &edges_p, &edges_new, b.xv12.p1q2.items, inc12, v12r, &in_p.halfedge, true, 0);
    try addNewEdgeVerts(gpa, &edges_q, &edges_new, b.xv21.p1q2.items, inc21, v21r, &in_q.halfedge, false, b.xv12.p1q2.items.len);

    // 每个面多少条边、留下的面的新序号和法线（上游 SizeOutput）
    const n_tri_p = in_p.numTri();
    const n_tri_q = in_q.numTri();
    const sides = try gpa.alloc(i32, n_tri_p + n_tri_q);
    defer gpa.free(sides);
    @memset(sides, 0);
    const sides_p = sides[0..n_tri_p];
    const sides_q = sides[n_tri_p..];
    for (0..n_tri_p) |t| {
        for (0..3) |j| sides_p[t] += absI(inc03[@intCast(in_p.halfedge.startOf(@intCast(3 * t + j)))]);
    }
    for (0..n_tri_q) |t| {
        for (0..3) |j| sides_q[t] += absI(inc30[@intCast(in_q.halfedge.startOf(@intCast(3 * t + j)))]);
    }
    for (b.xv12.p1q2.items, inc12) |pq, inc| {
        const n = absI(inc);
        sides_q[@intCast(pq[1])] += n;
        sides_p[@intCast(@divTrunc(pq[0], 3))] += n;
        sides_p[@intCast(@divTrunc(in_p.halfedge.pair(pq[0]), 3))] += n;
    }
    for (b.xv21.p1q2.items, inc21) |pq, inc| {
        const n = absI(inc);
        sides_p[@intCast(pq[0])] += n;
        sides_q[@intCast(@divTrunc(pq[1], 3))] += n;
        sides_q[@intCast(@divTrunc(in_q.halfedge.pair(pq[1]), 3))] += n;
    }
    const face_pq2r = try gpa.alloc(i32, sides.len);
    defer gpa.free(face_pq2r);
    var num_face_r: i32 = 0;
    for (sides, face_pq2r) |s, *f| {
        f.* = num_face_r;
        if (s > 0) num_face_r += 1;
    }
    try out.face_normal.ensureTotalCapacity(gpa, @intCast(num_face_r));
    for (sides_p, in_p.face_normal.items) |s, n| {
        if (s > 0) out.face_normal.appendAssumeCapacity(n);
    }
    for (sides_q, in_q.face_normal.items) |s, n| {
        if (s > 0) out.face_normal.appendAssumeCapacity(if (invert_q) -n else n);
    }
    var face_edge: std.ArrayList(i32) = try .initCapacity(gpa, @as(usize, @intCast(num_face_r)) + 1);
    defer face_edge.deinit(gpa);
    face_edge.appendAssumeCapacity(0);
    for (sides) |s| {
        if (s > 0) face_edge.appendAssumeCapacity(face_edge.items[face_edge.items.len - 1] + s);
    }
    const total_edges: usize = @intCast(face_edge.items[face_edge.items.len - 1]);

    // 每个面加一条半边，指针往后挪
    const face_ptr = try gpa.dupe(i32, face_edge.items);
    defer gpa.free(face_ptr);
    const whole_p = try gpa.alloc(bool, in_p.halfedge.size());
    defer gpa.free(whole_p);
    @memset(whole_p, true);
    const whole_q = try gpa.alloc(bool, in_q.halfedge.size());
    defer gpa.free(whole_q);
    @memset(whole_q, true);
    // 之后三角化时变成 triRef
    const halfedge_ref = try gpa.alloc(TriRef, total_edges);
    defer gpa.free(halfedge_ref);
    // 面还是任意多边形，用一般的半边数组
    const face_halfedges = try gpa.alloc(Halfedge, total_edges);
    defer gpa.free(face_halfedges);

    try appendPartialEdges(gpa, &out, face_halfedges, whole_p, face_ptr, edges_p.items, halfedge_ref, in_p, inc03, vp2r, face_pq2r[0..n_tri_p], true);
    try appendPartialEdges(gpa, &out, face_halfedges, whole_q, face_ptr, edges_q.items, halfedge_ref, in_q, inc30, vq2r, face_pq2r[n_tri_p..], false);
    try appendNewEdges(gpa, &out, face_halfedges, face_ptr, edges_new.items, halfedge_ref, face_pq2r, n_tri_p);
    appendWholeEdges(face_ptr, face_halfedges, halfedge_ref, in_p, whole_p, inc03, vp2r, face_pq2r[0..n_tri_p], true);
    appendWholeEdges(face_ptr, face_halfedges, halfedge_ref, in_q, whole_q, inc30, vq2r, face_pq2r[n_tri_p..], false);

    // 面三角化
    try face_op.face2Tri(&out, face_edge.items, face_halfedges, halfedge_ref, false);
    out.reorderHalfedges();
    try createProperties(&out, in_p, in_q, invert_q);
    try updateReference(&out, in_p, in_q, invert_q);
    try out.simplifyTopology(n_pv + n_qv);
    try out.removeUnreferencedVerts();
    out.calculateBBox();
    try out.sortGeometry();
    out.incrementMeshIds();
    return out;
}
