//! 多个网格的布尔（上游 csg_tree.cpp 的求值部分）：不相交的直接合成（Compose），相交的两两做布尔，
//! 每轮从顶点多的开始（上游 MeshCompare 的大顶堆）。
//! 移植自 Manifold v3.5.2 src/csg_tree.cpp（Apache-2.0）。
//!
//! 和上游不同（自己定的）：没有惰性的 CSG 树，输入已经是算好的网格（变换已经做过，所以 Compose 不用边拷边变换）；
//! 节点要么借用调用方的网格、要么拥有中间结果。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("../mesh/impl.zig");
const boolean3 = @import("boolean3.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const OpType = boolean3.OpType;

/// 批量运算里的一个节点：借用的输入或者拥有的中间结果
const Node = struct {
    impl: *const Impl,
    owned: ?*Impl = null,

    fn release(n: Node, gpa: Allocator) void {
        if (n.owned) |o| {
            o.deinit();
            gpa.destroy(o);
        }
    }

    fn own(gpa: Allocator, impl: Impl) Allocator.Error!Node {
        const p = try gpa.create(Impl);
        p.* = impl;
        return .{ .impl = p, .owned = p };
    }

    /// 交出结果：拥有的直接给，借用的复制一份
    fn take(n: Node, gpa: Allocator) Allocator.Error!Impl {
        if (n.owned) |o| {
            const v = o.*;
            gpa.destroy(o);
            return v;
        }
        return n.impl.clone();
    }
};

/// 两个网格的布尔（上游 SimpleBoolean）
pub fn simpleBoolean(gpa: Allocator, a: *const Impl, b: *const Impl, op: OpType) Allocator.Error!Impl {
    var bool3: boolean3.Boolean3 = try .init(gpa, a, b, op);
    defer bool3.deinit();
    return bool3.result(op);
}

/// 两两不相交的网格直接拼起来（上游 CsgLeafNode::Compose）
pub fn compose(gpa: Allocator, nodes: []const *const Impl) Allocator.Error!Impl {
    var epsilon: f64 = -1;
    var tolerance: f64 = -1;
    var bbox: math.Aabbd = .{};
    var num_vert: usize = 0;
    var num_edge: usize = 0;
    var num_tri: usize = 0;
    var num_prop_vert: usize = 0;
    var num_prop_out: usize = 0;
    const offsets = try gpa.alloc([4]usize, nodes.len); // 顶点、半边、三角形、属性顶点
    defer gpa.free(offsets);
    for (nodes, offsets) |n, *o| {
        if (n.status != .no_error) {
            var bad: Impl = .init(gpa);
            bad.status = n.status;
            return bad;
        }
        var e = @max(n.epsilon, common.precision * n.bbox.maxAbsCoord());
        if (!std.math.isFinite(e)) e = -1;
        epsilon = @max(epsilon, e);
        tolerance = @max(tolerance, n.tolerance);
        bbox = bbox.merge(n.bbox);
        o.* = .{ num_vert, 2 * num_edge, num_tri, num_prop_vert };
        num_vert += n.numVert();
        num_edge += n.numEdge();
        num_tri += n.numTri();
        num_prop_out = @max(num_prop_out, n.num_prop);
        num_prop_vert += if (n.num_prop == 0) 1 else n.properties.items.len / n.num_prop;
    }

    var c: Impl = .init(gpa);
    errdefer c.deinit();
    c.epsilon = epsilon;
    c.tolerance = tolerance;
    c.bbox = bbox;
    try c.vert_pos.resize(gpa, num_vert);
    try c.vert_normal.resize(gpa, num_vert);
    try c.halfedge.resize(gpa, 2 * num_edge);
    try c.face_normal.resize(gpa, num_tri);
    try c.mesh_relation.tri_ref.resize(gpa, num_tri);
    if (num_prop_out > 0) {
        c.num_prop = num_prop_out;
        try c.properties.resize(gpa, num_prop_out * num_prop_vert);
        @memset(c.properties.items, 0);
    }
    // 同一个网格可能出现好几次：每个节点的网格编号加不同的偏移
    const snapshot = impl_mod.peekNextId();
    for (nodes, offsets, 0..) |n, o, i| {
        const next_vert: i32 = @intCast(o[0]);
        const next_edge: i32 = @intCast(o[1]);
        const next_prop: i32 = @intCast(o[3]);
        const has_prop = n.num_prop > 0;
        for (0..n.halfedge.size()) |e| {
            const edge: i32 = @intCast(e);
            const ne = next_edge + edge;
            c.halfedge.set(ne, n.halfedge.startOf(edge) + next_vert, n.halfedge.pair(edge) + next_edge, if (has_prop) n.halfedge.prop(edge) + next_prop else next_prop);
        }
        if (has_prop) {
            const np = n.num_prop;
            const count = n.properties.items.len / np;
            for (0..count) |v| {
                for (0..np) |p| c.properties.items[num_prop_out * (o[3] + v) + p] = n.properties.items[np * v + p];
            }
        }
        @memcpy(c.vert_pos.items[o[0]..][0..n.numVert()], n.vert_pos.items);
        @memcpy(c.vert_normal.items[o[0]..][0..n.vert_normal.items.len], n.vert_normal.items);
        @memcpy(c.face_normal.items[o[2]..][0..n.face_normal.items.len], n.face_normal.items);
        const offset = @as(i32, @intCast(i)) *% snapshot;
        for (c.mesh_relation.tri_ref.items[o[2]..][0..n.numTri()], n.mesh_relation.tri_ref.items) |*dst, src| {
            dst.* = src;
            dst.mesh_id +%= offset;
        }
    }
    for (nodes, 0..) |n, i| {
        const offset = @as(i32, @intCast(i)) *% snapshot;
        const t = &n.mesh_relation.mesh_id_transform;
        for (t.ids.items, t.rels.items) |id, rel| try c.mesh_relation.mesh_id_transform.put(gpa, id +% offset, rel);
    }
    // 去掉比容差还小的部分
    try c.removeDegenerates(0);
    try c.sortGeometry();
    c.incrementMeshIds();
    return c;
}

/// 用交换律批量做并或交（上游 BatchBoolean）：每轮从堆里取最多 4 对（顶点多的先取）做布尔，结果放回去
fn batchBooleanNodes(gpa: Allocator, op: OpType, nodes: *std.ArrayList(Node)) Allocator.Error!Node {
    std.debug.assert(op != .subtract);
    if (nodes.items.len == 0) return Node.own(gpa, .init(gpa));
    if (nodes.items.len == 1) return nodes.pop().?;
    if (nodes.items.len == 2) {
        const r = try simpleBoolean(gpa, nodes.items[0].impl, nodes.items[1].impl, op);
        for (nodes.items) |n| n.release(gpa);
        nodes.clearRetainingCapacity();
        return Node.own(gpa, r);
    }
    const Entry = struct { node: Node, serial: u64 };
    var heap: std.ArrayList(Entry) = .empty;
    defer {
        for (heap.items) |e| e.node.release(gpa);
        heap.deinit(gpa);
    }
    for (nodes.items, 0..) |n, i| try heap.append(gpa, .{ .node = n, .serial = i });
    nodes.clearRetainingCapacity();
    var next_serial: u64 = heap.items.len;
    // 取最大的（顶点数，序号）
    const popMax = struct {
        fn f(h: *std.ArrayList(Entry)) Entry {
            var best: usize = 0;
            for (h.items, 0..) |e, i| {
                const b = h.items[best];
                const ev = e.node.impl.numVert();
                const bv = b.node.impl.numVert();
                if (ev > bv or (ev == bv and e.serial > b.serial)) best = i;
            }
            return h.swapRemove(best);
        }
    }.f;
    var round: std.ArrayList(Entry) = .empty;
    defer {
        for (round.items) |e| e.node.release(gpa);
        round.deinit(gpa);
    }
    while (heap.items.len > 1) {
        var i: usize = 0;
        while (i < 4 and heap.items.len > 1) : (i += 1) {
            const a = popMax(&heap);
            const b = popMax(&heap);
            defer a.node.release(gpa);
            defer b.node.release(gpa);
            const r = try simpleBoolean(gpa, a.node.impl, b.node.impl, op);
            try round.append(gpa, .{ .node = try Node.own(gpa, r), .serial = next_serial });
            next_serial += 1;
        }
        try heap.appendSlice(gpa, round.items);
        round.clearRetainingCapacity();
    }
    return heap.pop().?.node;
}

/// 批量并：两两不相交的分组直接合成，各组的结果再批量布尔（上游 BatchUnion）
fn batchUnionNodes(gpa: Allocator, children: *std.ArrayList(Node)) Allocator.Error!Node {
    // 两两不相交的检查是 O(n²)，太多时每次只处理最后 1000 个
    const max_union_size = 1000;
    std.debug.assert(children.items.len > 0);
    var sets: std.ArrayList(std.ArrayList(usize)) = .empty;
    defer {
        for (sets.items) |*s| s.deinit(gpa);
        sets.deinit(gpa);
    }
    var impls: std.ArrayList(Node) = .empty;
    defer {
        for (impls.items) |n| n.release(gpa);
        impls.deinit(gpa);
    }
    while (children.items.len > 1) {
        const start = if (children.items.len > max_union_size) children.items.len - max_union_size else 0;
        const group = children.items[start..];
        for (sets.items) |*s| s.deinit(gpa);
        sets.clearRetainingCapacity();
        for (group, 0..) |n, i| {
            const box = n.impl.bbox;
            const target = for (sets.items) |*s| {
                const overlaps = for (s.items) |j| {
                    if (box.overlaps(group[j].impl.bbox)) break true;
                } else false;
                if (!overlaps) break s;
            } else null;
            if (target) |s| {
                try s.append(gpa, i);
            } else {
                try sets.append(gpa, .empty);
                try sets.items[sets.items.len - 1].append(gpa, i);
            }
        }
        // 每组不相交的合成一个
        for (sets.items) |s| {
            if (s.items.len == 1) {
                try impls.append(gpa, group[s.items[0]]);
                group[s.items[0]].owned = null; // 所有权转给 impls
            } else {
                const ptrs = try gpa.alloc(*const Impl, s.items.len);
                defer gpa.free(ptrs);
                for (ptrs, s.items) |*p, j| p.* = group[j].impl;
                const r = try compose(gpa, ptrs);
                try impls.append(gpa, try Node.own(gpa, r));
            }
        }
        for (group) |n| n.release(gpa);
        children.shrinkRetainingCapacity(start);
        const merged = try batchBooleanNodes(gpa, .add, &impls);
        try children.append(gpa, merged);
        // 新加的通常最复杂，挪到最前面（从后往前处理）
        std.mem.swap(Node, &children.items[0], &children.items[children.items.len - 1]);
    }
    return children.pop().?;
}

/// 一组网格做同一种布尔（上游 Manifold::BatchBoolean + CsgOpNode 求值）：并 → 批量并；交 → 批量交；
/// 差 → 第一个减去其余的并
pub fn batchBoolean(gpa: Allocator, inputs: []const *const Impl, op: OpType) Allocator.Error!Impl {
    if (inputs.len == 0) return .init(gpa);
    if (inputs.len == 1) return inputs[0].clone();
    var nodes: std.ArrayList(Node) = .empty;
    defer {
        for (nodes.items) |n| n.release(gpa);
        nodes.deinit(gpa);
    }
    switch (op) {
        .add => {
            for (inputs) |p| try nodes.append(gpa, .{ .impl = p });
            const r = try batchUnionNodes(gpa, &nodes);
            return r.take(gpa);
        },
        .intersect => {
            for (inputs) |p| try nodes.append(gpa, .{ .impl = p });
            const r = try batchBooleanNodes(gpa, .intersect, &nodes);
            return r.take(gpa);
        },
        .subtract => {
            for (inputs[1..]) |p| try nodes.append(gpa, .{ .impl = p });
            const negative = try batchUnionNodes(gpa, &nodes);
            defer negative.release(gpa);
            return simpleBoolean(gpa, inputs[0], negative.impl, .subtract);
        },
    }
}
