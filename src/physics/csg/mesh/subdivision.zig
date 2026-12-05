//! 细分（上游 subdivision.cpp）：每条边按回调给的数目切开，每个三角形按三条边的切分数重新三角化
//! （纯拓扑的划分，按切分数缓存），新顶点的位置和属性按重心坐标插值。不跑 sortGeometry（顶点通常还要再移动）。
//! 移植自 Manifold v3.5.2 src/subdivision.cpp（Apache-2.0）。
//!
//! 和上游不同（自己定的）：不移植半边切线，所以没有「四边形」（两个三角形按切线标成一个四边形一起细分），
//! 划分只有三角形一种；划分的缓存只在一次细分里有效（上游全局缓存加锁）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("impl.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Vec3 = math.Vec3d;
const Vec4 = math.Vec4d;
const IVec3 = common.IVec3;
const nextHalfedge = impl_mod.nextHalfedge;

/// 新顶点在原来哪个三角形里、重心坐标（第四个分量给四边形用，这里总是 0）
pub const Barycentric = struct {
    tri: i32,
    uvw: Vec4,
};

const IVec4 = [4]i32;
const BVec4 = [4]bool;

fn lerp4(a: Vec4, b: Vec4, t: f64) Vec4 {
    return a * @as(Vec4, @splat(1 - t)) + b * @as(Vec4, @splat(t));
}

fn next3(i: i32) i32 {
    return if (i == 2) 0 else i + 1;
}

/// 一个三角形的划分：只取决于三条边的切分数（排好序 n[0] ≥ n[1] ≥ n[2] > 0），按切分数缓存（上游 Partition）
const Partition = struct {
    /// 输入的边在排好序的切分数里的位置
    idx: IVec4 = .{ 0, 1, 2, 3 },
    sorted_divisions: IVec4 = .{ 0, 0, 0, 0 },
    vert_bary: std.ArrayList(Vec4) = .empty,
    tri_vert: std.ArrayList(IVec3) = .empty,

    fn deinit(p: *Partition, gpa: Allocator) void {
        p.vert_bary.deinit(gpa);
        p.tri_vert.deinit(gpa);
    }

    fn interiorOffset(p: *const Partition) i32 {
        const n = p.sorted_divisions;
        return n[0] + n[1] + n[2] + n[3];
    }

    fn numInterior(p: *const Partition) i32 {
        return @as(i32, @intCast(p.vert_bary.items.len)) - p.interiorOffset();
    }

    /// 排好序的划分 + 输入边到排序后的位置（上游 GetPartition，只有三角形）
    fn sortDivisions(divisions: IVec4) struct { sorted: IVec4, idx: IVec4 } {
        var s = divisions;
        var idx: IVec4 = .{ 0, 1, 2, 3 };
        std.debug.assert(divisions[3] == 0);
        if (s[2] > s[1]) {
            std.mem.swap(i32, &s[2], &s[1]);
            std.mem.swap(i32, &idx[2], &idx[1]);
        }
        if (s[1] > s[0]) {
            std.mem.swap(i32, &s[1], &s[0]);
            std.mem.swap(i32, &idx[1], &idx[0]);
            if (s[2] > s[1]) {
                std.mem.swap(i32, &s[2], &s[1]);
                std.mem.swap(i32, &idx[2], &idx[1]);
            }
        }
        return .{ .sorted = s, .idx = idx };
    }

    /// 按排好序的切分数建划分（上游 GetCachedPartition 的三角形分支）
    fn build(gpa: Allocator, n: IVec4) Allocator.Error!Partition {
        var p: Partition = .{ .sorted_divisions = n };
        errdefer p.deinit(gpa);
        const vb = &p.vert_bary;
        try vb.appendSlice(gpa, &.{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 1, 0 } });
        for (0..3) |i| {
            const next_bary = vb.items[(i + 1) % 3];
            var j: i32 = 1;
            while (j < n[i]) : (j += 1) {
                const b = lerp4(vb.items[i], next_bary, @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(n[i])));
                try vb.append(gpa, b);
            }
        }
        const eo: IVec3 = .{ 3, 3 + n[0] - 1, 3 + n[0] - 1 + n[1] - 1 };
        const f: f64 = @floatFromInt(n[2] * n[2] + n[0] * n[0]);
        const tv = &p.tri_vert;
        if (n[1] == 1) {
            if (n[0] == 1) {
                try tv.append(gpa, .{ 0, 1, 2 });
            } else {
                try partitionFan(gpa, tv, .{ 0, 1, 2 }, n[0] - 1, eo[0]);
            }
        } else if (@as(f64, @floatFromInt(n[1] * n[1])) > f - @sqrt(2.0) * @as(f64, @floatFromInt(n[0])) * @as(f64, @floatFromInt(n[2]))) {
            // 接近锐角
            try tv.append(gpa, .{ eo[1] - 1, 1, eo[1] });
            try partitionQuad(gpa, tv, vb, .{ eo[1] - 1, eo[1], 2, 0 }, .{ -1, eo[1] + 1, eo[2], eo[0] }, .{ 0, n[1] - 2, n[2] - 1, n[0] - 2 }, .{ true, true, true, true });
        } else {
            // 钝角：分成两个锐角的
            const ns: i32 = @min(n[0] - 2, @as(i32, @intFromFloat(@round((f - @as(f64, @floatFromInt(n[1] * n[1]))) / @as(f64, @floatFromInt(2 * n[0]))))));
            const nh: i32 = @intFromFloat(@max(1.0, @round(@sqrt(@as(f64, @floatFromInt(n[2] * n[2] - ns * ns))))));
            const h_offset: i32 = @intCast(vb.items.len);
            const middle_bary = vb.items[@intCast(eo[0] + ns - 1)];
            var j: i32 = 1;
            while (j < nh) : (j += 1) {
                const b = lerp4(vb.items[2], middle_bary, @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(nh)));
                try vb.append(gpa, b);
            }
            try tv.append(gpa, .{ eo[1] - 1, 1, eo[1] });
            try partitionQuad(gpa, tv, vb, .{ eo[1] - 1, eo[1], 2, eo[0] + ns - 1 }, .{ -1, eo[1] + 1, h_offset, eo[0] + ns }, .{ 0, n[1] - 2, nh - 1, n[0] - ns - 2 }, .{ true, true, true, true });
            if (n[2] == 1) {
                try partitionFan(gpa, tv, .{ 0, eo[0] + ns - 1, 2 }, ns - 1, eo[0]);
            } else if (ns == 1) {
                try tv.append(gpa, .{ h_offset, 2, eo[2] });
                try partitionQuad(gpa, tv, vb, .{ h_offset, eo[2], 0, eo[0] }, .{ -1, eo[2] + 1, -1, h_offset + nh - 2 }, .{ 0, n[2] - 2, ns - 1, nh - 2 }, .{ true, true, true, false });
            } else {
                try tv.append(gpa, .{ h_offset - 1, 0, eo[0] });
                try partitionQuad(gpa, tv, vb, .{ h_offset - 1, eo[0], eo[0] + ns - 1, 2 }, .{ -1, eo[0] + 1, h_offset + nh - 2, eo[2] }, .{ 0, ns - 2, nh - 1, n[2] - 2 }, .{ true, true, false, true });
            }
        }
        return p;
    }

    /// 划分的三角形换成网格里的顶点序号（上游 Reindex）
    fn reindex(p: *const Partition, gpa: Allocator, tri_verts: IVec4, edge_offsets: IVec4, edge_fwd_in: BVec4, interior_offset: i32, out: []IVec3) Allocator.Error!void {
        var new_verts: std.ArrayList(i32) = try .initCapacity(gpa, p.vert_bary.items.len);
        defer new_verts.deinit(gpa);
        const idx = p.idx;
        var tri_idx = idx;
        var edge_fwd = edge_fwd_in;
        var out_tri: [3]usize = .{ 0, 1, 2 };
        if (tri_verts[3] < 0 and idx[1] != next3(idx[0])) {
            tri_idx = .{ idx[2], idx[0], idx[1], idx[3] };
            for (&edge_fwd) |*f| f.* = !f.*;
            std.mem.swap(usize, &out_tri[0], &out_tri[1]);
        }
        for (0..4) |i| {
            const t = tri_verts[@intCast(tri_idx[i])];
            if (t >= 0) new_verts.appendAssumeCapacity(t);
        }
        for (0..4) |i| {
            const n = p.sorted_divisions[i] - 1;
            if (n <= 0) continue;
            const e: usize = @intCast(idx[i]);
            var offset = edge_offsets[e] + (if (edge_fwd[e]) 0 else n - 1);
            var j: i32 = 0;
            while (j < n) : (j += 1) {
                new_verts.appendAssumeCapacity(offset);
                offset += if (edge_fwd[e]) 1 else -1;
            }
        }
        var next = interior_offset;
        while (new_verts.items.len < p.vert_bary.items.len) : (next += 1) new_verts.appendAssumeCapacity(next);
        for (p.tri_vert.items, out) |t, *o| {
            for (0..3) |j| o[out_tri[j]] = new_verts.items[@intCast(t[j])];
        }
    }
};

/// 第 0 边有新点、第 1、2 边没有：从顶点 2 扇形展开（上游 PartitionFan）
fn partitionFan(gpa: Allocator, tri_vert: *std.ArrayList(IVec3), corner: IVec3, added: i32, edge_offset: i32) Allocator.Error!void {
    var last = corner[0];
    var i: i32 = 0;
    while (i < added) : (i += 1) {
        const next = edge_offset + i;
        try tri_vert.append(gpa, .{ last, next, corner[2] });
        last = next;
    }
    try tri_vert.append(gpa, .{ last, corner[1], corner[2] });
}

/// 四边形划分：平行于第一条边分层，有两条相邻的边都没有新点时收尾（上游 PartitionQuad）
fn partitionQuad(gpa: Allocator, tri_vert: *std.ArrayList(IVec3), vert_bary: *std.ArrayList(Vec4), corner_verts: IVec4, edge_offsets: IVec4, edge_added: IVec4, edge_fwd: BVec4) Allocator.Error!void {
    const EdgeVert = struct {
        offsets: IVec4,
        fwd: BVec4,
        fn get(s: @This(), edge: usize, i: i32) i32 {
            return s.offsets[edge] + (if (s.fwd[edge]) @as(i32, 1) else -1) * i;
        }
    };
    const ev: EdgeVert = .{ .offsets = edge_offsets, .fwd = edge_fwd };

    var corner: i32 = -1;
    var last: usize = 3;
    var max_edge: i32 = -1;
    for (0..4) |i| {
        if (corner == -1 and edge_added[i] == 0 and edge_added[last] == 0) corner = @intCast(i);
        if (edge_added[i] > 0) max_edge = if (max_edge == -1) @intCast(i) else -2;
        last = i;
    }
    if (corner >= 0) { // 收尾
        if (max_edge >= 0) {
            const me: usize = @intCast(max_edge);
            const edge = [4]usize{ me, (me + 1) % 4, (me + 2) % 4, (me + 3) % 4 };
            const middle = @divTrunc(edge_added[me], 2);
            try tri_vert.append(gpa, .{ corner_verts[edge[2]], corner_verts[edge[3]], ev.get(me, middle) });
            var l = corner_verts[edge[0]];
            var i: i32 = 0;
            while (i <= middle) : (i += 1) {
                const next = ev.get(me, i);
                try tri_vert.append(gpa, .{ corner_verts[edge[3]], l, next });
                l = next;
            }
            l = corner_verts[edge[1]];
            i = edge_added[me] - 1;
            while (i >= middle) : (i -= 1) {
                const next = ev.get(me, i);
                try tri_vert.append(gpa, .{ corner_verts[edge[2]], next, l });
                l = next;
            }
        } else {
            const c: usize = @intCast(corner);
            var side_vert = corner_verts[0]; // 初值用不上
            for ([_]usize{ 1, 2 }) |j| {
                const side = (c + j) % 4;
                if (j == 2 and edge_added[side] > 0) {
                    try tri_vert.append(gpa, .{ corner_verts[side], ev.get(side, 0), side_vert });
                } else {
                    side_vert = corner_verts[side];
                }
                var i: i32 = 0;
                while (i < edge_added[side]) : (i += 1) {
                    const next_vert = ev.get(side, i);
                    try tri_vert.append(gpa, .{ corner_verts[c], side_vert, next_vert });
                    side_vert = next_vert;
                }
                if (j == 2 or edge_added[side] == 0) {
                    try tri_vert.append(gpa, .{ corner_verts[c], side_vert, corner_verts[(c + j + 1) % 4] });
                }
            }
        }
        return;
    }
    // 递归分层
    const partitions = 1 + @min(edge_added[1], edge_added[3]);
    var new_corner: IVec4 = .{ corner_verts[1], -1, -1, corner_verts[0] };
    var new_offsets: IVec4 = .{ edge_offsets[1], -1, ev.get(3, edge_added[3] + 1), edge_offsets[0] };
    var new_added: IVec4 = .{ 0, -1, 0, edge_added[0] };
    var new_fwd: BVec4 = .{ edge_fwd[1], true, edge_fwd[3], edge_fwd[0] };
    var i: i32 = 1;
    while (i < partitions) : (i += 1) {
        const corner_offset1 = @divTrunc(edge_added[1] * i, partitions);
        const corner_offset3 = edge_added[3] - 1 - @divTrunc(edge_added[3] * i, partitions);
        const next_offset1 = ev.get(1, corner_offset1 + 1);
        const next_offset3 = ev.get(3, corner_offset3 + 1);
        const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(partitions));
        const added: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(edge_added[0])) * (1 - t) + @as(f64, @floatFromInt(edge_added[2])) * t));
        new_corner[1] = ev.get(1, corner_offset1);
        new_corner[2] = ev.get(3, corner_offset3);
        new_added[0] = @as(i32, @intCast(@abs(next_offset1 - new_offsets[0]))) - 1;
        new_added[1] = added;
        new_added[2] = @as(i32, @intCast(@abs(next_offset3 - new_offsets[2]))) - 1;
        new_offsets[1] = @intCast(vert_bary.items.len);
        new_offsets[2] = next_offset3;
        var j: i32 = 0;
        while (j < added) : (j += 1) {
            const b = lerp4(vert_bary.items[@intCast(new_corner[1])], vert_bary.items[@intCast(new_corner[2])], (@as(f64, @floatFromInt(j)) + 1.0) / (@as(f64, @floatFromInt(added)) + 1.0));
            try vert_bary.append(gpa, b);
        }
        try partitionQuad(gpa, tri_vert, vert_bary, new_corner, new_offsets, new_added, new_fwd);
        new_corner[0] = new_corner[1];
        new_corner[3] = new_corner[2];
        new_added[3] = new_added[1];
        new_offsets[0] = next_offset1;
        new_offsets[3] = new_offsets[1] + new_added[1] - 1;
        new_fwd[3] = false;
    }
    new_corner[1] = corner_verts[2];
    new_corner[2] = corner_verts[3];
    new_offsets[1] = edge_offsets[2];
    new_added[0] = edge_added[1] - @as(i32, @intCast(@abs(new_offsets[0] - edge_offsets[1])));
    new_added[1] = edge_added[2];
    new_added[2] = @as(i32, @intCast(@abs(new_offsets[2] - edge_offsets[3]))) - 1;
    new_offsets[2] = edge_offsets[3];
    new_fwd[1] = edge_fwd[2];
    try partitionQuad(gpa, tri_vert, vert_bary, new_corner, new_offsets, new_added, new_fwd);
}

/// 每条边切成 edge_divisions(边向量) + 1 段，每个三角形重新三角化（上游 Subdivide）。
/// keep_interior：最长边的切分数超过另两边之和的三角形给短边多加一些点，免得划分成一条带子。
/// 返回每个顶点的重心坐标（调用方释放）；不排序（顶点通常还要再移动，之后调用方自己 sortGeometry）
pub fn subdivide(m: *Impl, ctx: anytype, comptime edge_divisions: fn (@TypeOf(ctx), Vec3) i32, keep_interior: bool) Allocator.Error![]Barycentric {
    const gpa = m.gpa;
    const h = &m.halfedge;
    const num_vert = m.numVert();
    const num_tri = m.numTri();

    // 正向的半边各代表一条边（上游 CreateTmpEdges）
    const TmpEdge = struct { first: i32, second: i32, halfedge: i32 };
    var edges: std.ArrayList(TmpEdge) = try .initCapacity(gpa, h.size() / 2);
    defer edges.deinit(gpa);
    for (0..h.size()) |i| {
        const e: i32 = @intCast(i);
        if (!h.isForward(e)) continue;
        edges.appendAssumeCapacity(.{ .first = @min(h.startOf(e), h.endOf(e)), .second = @max(h.startOf(e), h.endOf(e)), .halfedge = e });
    }
    const num_edge = edges.items.len;
    const half2edge = try gpa.alloc(i32, 2 * num_edge);
    defer gpa.free(half2edge);
    for (edges.items, 0..) |e, i| {
        half2edge[@intCast(e.halfedge)] = @intCast(i);
        half2edge[@intCast(h.pair(e.halfedge))] = @intCast(i);
    }

    const edge_added = try gpa.alloc(i32, num_edge);
    defer gpa.free(edge_added);
    for (edges.items, edge_added) |e, *a| a.* = edge_divisions(ctx, m.vert_pos.items[@intCast(e.first)] - m.vert_pos.items[@intCast(e.second)]);

    if (keep_interior) {
        const tmp = try gpa.dupe(i32, edge_added);
        defer gpa.free(tmp);
        for (edges.items, 0..) |e, i| {
            const this_added = tmp[i];
            const Added = struct {
                fn f(hh: *const impl_mod.Halfedges, ea: []const i32, h2e: []const i32, h_in: i32, this: i32) i32 {
                    var hi = h_in;
                    var longest: i32 = 0;
                    var total: i32 = 0;
                    for (0..3) |_| {
                        const added = ea[@intCast(h2e[@intCast(hi)])];
                        longest = @max(longest, added);
                        total += added;
                        hi = nextHalfedge(hi);
                    }
                    _ = hh;
                    const min_extra: i32 = @intFromFloat(@as(f64, @floatFromInt(longest)) * 0.2 + 1);
                    const extra = 2 * longest + min_extra - total;
                    if (longest == 0) return 0;
                    return if (extra > 0) @divTrunc(extra * (longest - this), longest) else 0;
                }
            };
            tmp[i] += @max(Added.f(h, edge_added, half2edge, e.halfedge, this_added), Added.f(h, edge_added, half2edge, h.pair(e.halfedge), this_added));
        }
        @memcpy(edge_added, tmp);
    }

    // 每条边的新点从哪个序号开始
    const edge_offset = try gpa.alloc(i32, num_edge);
    defer gpa.free(edge_offset);
    var acc: i32 = @intCast(num_vert);
    for (edge_added, edge_offset) |a, *o| {
        o.* = acc;
        acc += a;
    }
    var vert_bary: std.ArrayList(Barycentric) = .empty;
    errdefer vert_bary.deinit(gpa);
    try vert_bary.resize(gpa, @intCast(acc));
    const total_edge_added: usize = @as(usize, @intCast(acc)) - num_vert;
    // 原来的顶点：属于哪个三角形都行，最后一个赢（上游 FillRetainedVerts）
    for (0..num_tri) |t| {
        for (0..3) |i| {
            var uvw: [4]f64 = @splat(0);
            uvw[i] = 1;
            vert_bary.items[@intCast(h.startOf(@intCast(3 * t + i)))] = .{ .tri = @intCast(t), .uvw = uvw };
        }
    }
    // 边上的新点
    for (edges.items, edge_added, edge_offset) |e, n, offset| {
        const tri = @divTrunc(e.halfedge, 3);
        const start4: usize = @intCast(@mod(e.halfedge, 3));
        const end4: usize = @intCast(next3(@intCast(start4)));
        const frac = 1.0 / @as(f64, @floatFromInt(n + 1));
        var i: i32 = 0;
        while (i < n) : (i += 1) {
            var uvw: [4]f64 = @splat(0);
            uvw[end4] = @as(f64, @floatFromInt(i + 1)) * frac;
            uvw[start4] = 1 - uvw[end4];
            vert_bary.items[@intCast(offset + i)] = .{ .tri = tri, .uvw = uvw };
        }
    }

    // 每个三角形的划分（按切分数缓存）
    var cache: std.AutoHashMapUnmanaged(IVec4, Partition) = .empty;
    defer {
        var it = cache.valueIterator();
        while (it.next()) |p| p.deinit(gpa);
        cache.deinit(gpa);
    }
    const sub_tris = try gpa.alloc(*const Partition, num_tri);
    defer gpa.free(sub_tris);
    const sub_idx = try gpa.alloc(IVec4, num_tri);
    defer gpa.free(sub_idx);
    for (0..num_tri) |t| {
        var divisions: IVec4 = .{ 0, 0, 0, 0 };
        for (0..3) |i| divisions[i] = edge_added[@intCast(half2edge[3 * t + i])] + 1;
        const s = Partition.sortDivisions(divisions);
        const gop = try cache.getOrPut(gpa, s.sorted);
        if (!gop.found_existing) {
            gop.value_ptr.* = Partition.build(gpa, s.sorted) catch |err| {
                cache.removeByPtr(gop.key_ptr);
                return err;
            };
        }
        sub_idx[t] = s.idx;
    }
    // 缓存不再增长后再取指针（哈希表扩容会挪位置）
    for (0..num_tri) |t| {
        var divisions: IVec4 = .{ 0, 0, 0, 0 };
        for (0..3) |i| divisions[i] = edge_added[@intCast(half2edge[3 * t + i])] + 1;
        sub_tris[t] = cache.getPtr(Partition.sortDivisions(divisions).sorted).?;
    }

    const tri_offset = try gpa.alloc(usize, num_tri + 1);
    defer gpa.free(tri_offset);
    const interior_offset = try gpa.alloc(i32, num_tri + 1);
    defer gpa.free(interior_offset);
    tri_offset[0] = 0;
    interior_offset[0] = @intCast(vert_bary.items.len);
    for (sub_tris, 0..) |p, t| {
        tri_offset[t + 1] = tri_offset[t] + p.tri_vert.items.len;
        interior_offset[t + 1] = interior_offset[t] + p.numInterior();
    }
    const num_new_tri = tri_offset[num_tri];
    const tri_verts = try gpa.alloc(IVec3, num_new_tri);
    defer gpa.free(tri_verts);
    try vert_bary.resize(gpa, @intCast(interior_offset[num_tri]));
    var tri_ref: std.ArrayList(impl_mod.TriRef) = try .initCapacity(gpa, num_new_tri);
    errdefer tri_ref.deinit(gpa);
    var face_normal: std.ArrayList(Vec3) = try .initCapacity(gpa, num_new_tri);
    errdefer face_normal.deinit(gpa);
    for (0..num_tri) |t| {
        const p = sub_tris[t];
        var part = p.*;
        part.idx = sub_idx[t];
        var tri3: IVec4 = .{ 0, 0, 0, -1 };
        var offsets: IVec4 = .{ 0, 0, 0, 0 };
        var fwd: BVec4 = .{ false, false, false, false };
        for (0..3) |i| {
            const he: i32 = @intCast(3 * t + i);
            tri3[i] = h.startOf(he);
            offsets[i] = edge_offset[@intCast(half2edge[@intCast(he)])];
            fwd[i] = h.isForward(he);
        }
        try part.reindex(gpa, tri3, offsets, fwd, interior_offset[t], tri_verts[tri_offset[t]..tri_offset[t + 1]]);
        for (tri_offset[t]..tri_offset[t + 1]) |_| {
            tri_ref.appendAssumeCapacity(m.mesh_relation.tri_ref.items[t]);
            face_normal.appendAssumeCapacity(if (m.face_normal.items.len > t) m.face_normal.items[t] else math.splat(math.Vec3d, 0));
        }
        // 划分内部点的重心坐标换回这个三角形的顶点顺序
        const idx = part.idx;
        const v_idx: IVec4 = if (idx[1] == next3(idx[0])) idx else .{ idx[2], idx[0], idx[1], idx[3] };
        var r_idx: [4]usize = undefined;
        for (0..4) |i| r_idx[@intCast(v_idx[i])] = i;
        const interior = p.vert_bary.items[@intCast(p.interiorOffset())..];
        for (interior, 0..) |bv, k| {
            const b: [4]f64 = bv;
            vert_bary.items[@as(usize, @intCast(interior_offset[t])) + k] = .{ .tri = @intCast(t), .uvw = .{ b[r_idx[0]], b[r_idx[1]], b[r_idx[2]], b[r_idx[3]] } };
        }
    }
    m.mesh_relation.tri_ref.deinit(gpa);
    m.mesh_relation.tri_ref = tri_ref;
    m.face_normal.deinit(gpa);
    m.face_normal = face_normal;

    // 新的位置：原三角形顶点按重心坐标加权
    var new_pos: std.ArrayList(Vec3) = try .initCapacity(gpa, vert_bary.items.len);
    errdefer new_pos.deinit(gpa);
    for (vert_bary.items) |b| {
        const t: i32 = b.tri;
        const tri_pos: math.Mat3d = .{ .cols = .{
            m.vert_pos.items[@intCast(h.startOf(3 * t))],
            m.vert_pos.items[@intCast(h.startOf(3 * t + 1))],
            m.vert_pos.items[@intCast(h.startOf(3 * t + 2))],
        } };
        new_pos.appendAssumeCapacity(tri_pos.mulVec(.{ b.uvw[0], b.uvw[1], b.uvw[2] }));
    }
    const old_num_vert = num_vert;
    m.vert_pos.deinit(gpa);
    m.vert_pos = new_pos;

    if (m.num_prop > 0) {
        const num_prop = m.num_prop;
        const num_prop_vert = m.numPropVert();
        const added_verts = m.numVert() - old_num_vert;
        const prop_offset = num_prop_vert - old_num_vert;
        // 所有新边都复制一份属性顶点（即使两边属性一样也复制，多余的之后由 compactProps 去掉）
        const prop = try gpa.alloc(f64, num_prop * (num_prop_vert + added_verts + total_edge_added));
        errdefer gpa.free(prop);
        @memcpy(prop[0..m.properties.items.len], m.properties.items);
        const old_props = m.properties.items;
        // 内部点和正向边上的点
        for (0..added_verts) |i| {
            const vert = num_prop_vert + i;
            const b = vert_bary.items[old_num_vert + i];
            for (0..num_prop) |pi| {
                var tp: Vec3 = undefined;
                inline for (0..3) |k| tp[k] = old_props[@as(usize, @intCast(h.prop(3 * b.tri + @as(i32, k)))) * num_prop + pi];
                prop[vert * num_prop + pi] = math.dot(tp, .{ b.uvw[0], b.uvw[1], b.uvw[2] });
            }
        }
        // 反向边上的点（有些是没人引用的重复）
        for (edges.items, edge_added, edge_offset) |e, n, eoff| {
            const offset: usize = @as(usize, @intCast(eoff)) + prop_offset + added_verts;
            const frac = 1.0 / @as(f64, @floatFromInt(n + 1));
            const he = h.pair(e.halfedge);
            const prop0: usize = @intCast(h.prop(he));
            const prop1: usize = @intCast(h.prop(nextHalfedge(he)));
            for (0..@intCast(n)) |i| {
                const t = @as(f64, @floatFromInt(i + 1)) * frac;
                for (0..num_prop) |pi| prop[(offset + i) * num_prop + pi] = old_props[prop0 * num_prop + pi] * (1 - t) + old_props[prop1 * num_prop + pi] * t;
            }
        }
        const tri_prop = try gpa.alloc(IVec3, num_new_tri);
        defer gpa.free(tri_prop);
        for (0..num_tri) |t| {
            var part = sub_tris[t].*;
            part.idx = sub_idx[t];
            var tri3: IVec4 = .{ 0, 0, 0, -1 };
            var offsets: IVec4 = .{ 0, 0, 0, 0 };
            var fwd: BVec4 = .{ true, true, true, true };
            for (0..3) |i| {
                const he: i32 = @intCast(3 * t + i);
                tri3[i] = h.prop(he);
                offsets[i] = edge_offset[@intCast(half2edge[@intCast(he)])];
                if (!h.isForward(he)) {
                    const pair = h.pair(he);
                    if (h.prop(pair) != h.prop(nextHalfedge(he)) or h.prop(nextHalfedge(pair)) != h.prop(he)) {
                        // 两边属性对不上：用反向边的属性顶点
                        offsets[i] += @intCast(added_verts);
                    } else {
                        fwd[i] = false;
                    }
                }
                offsets[i] += @intCast(prop_offset);
            }
            try part.reindex(gpa, tri3, offsets, fwd, interior_offset[t] + @as(i32, @intCast(prop_offset)), tri_prop[tri_offset[t]..tri_offset[t + 1]]);
        }
        m.properties.deinit(gpa);
        m.properties = .fromOwnedSlice(prop);
        try m.createHalfedges(tri_prop, tri_verts);
    } else {
        try m.createHalfedges(tri_verts, &.{});
    }
    return vert_bary.toOwnedSlice(gpa);
}

const testing = std.testing;

test "细分：八面体每条边切成 4 段" {
    const gpa = testing.allocator;
    var m: Impl = try .fromShape(gpa, .octahedron, .identity);
    defer m.deinit();
    const bary = try subdivide(&m, {}, struct {
        fn f(_: void, _: Vec3) i32 {
            return 3;
        }
    }.f, false);
    defer gpa.free(bary);
    // 每个面 16 个三角形；顶点 = 6 + 12 条边 × 3 + 8 个面 × 3 个内部点
    try testing.expectEqual(@as(usize, 8 * 16), m.numTri());
    try testing.expectEqual(@as(usize, 6 + 12 * 3 + 8 * 3), m.numVert());
    try testing.expect(m.isManifold());
    // 细分不改变形状
    try testing.expectApproxEqAbs(@as(f64, 4.0 / 3.0), m.getProperty(.volume), 1e-12);
}
