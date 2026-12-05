//! 碰撞树（上游 Collider）：叶子是按莫顿码排好序的三角形包围盒，内部节点用基数树（Karras 2012）一次建好，
//! 包围盒自底向上合并。节点编号：偶数是叶子、奇数是内部节点，根是 1。
//! 移植自 Manifold v3.5.2 src/collider.h（Apache-2.0）。
//!
//! 和上游不同（自己定的）：查询是泛型回调（`collisions(queries, ctx, f)`，f(ctx, query_idx, leaf_idx)），
//! 串行跑（上游可以并行加线程局部记录器，热点再按需要并行）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const Allocator = std.mem.Allocator;
const Box = math.Aabbd;
const Vec3 = math.Vec3d;

const initial_length = 128;
const length_multiple = 4;
const root = 1;

fn isLeaf(node: i32) bool {
    return @mod(node, 2) == 0;
}
fn isInternal(node: i32) bool {
    return @mod(node, 2) == 1;
}
fn node2Internal(node: i32) i32 {
    return @divTrunc(node - 1, 2);
}
fn internal2Node(internal: i32) i32 {
    return internal * 2 + 1;
}
fn node2Leaf(node: i32) i32 {
    return @divTrunc(node, 2);
}
fn leaf2Node(leaf: i32) i32 {
    return leaf * 2;
}

/// 每三位放一位（莫顿码用）
fn spreadBits3(v_in: u32) u32 {
    var v = v_in;
    v = 0xFF0000FF & (v *% 0x00010001);
    v = 0x0F00F00F & (v *% 0x00000101);
    v = 0xC30C30C3 & (v *% 0x00000011);
    v = 0x49249249 & (v *% 0x00000005);
    return v;
}

/// 位置在包围盒里的 30 位莫顿码（上游 MortonCode）
pub fn mortonCode(position: Vec3, bbox: Box) u32 {
    var xyz = (position - bbox.min) / (bbox.max - bbox.min);
    xyz = @min(math.splat(math.Vec3d, 1023), @max(math.splat(math.Vec3d, 0), math.splat(math.Vec3d, 1024) * xyz));
    const x = spreadBits3(@intFromFloat(xyz[0]));
    const y = spreadBits3(@intFromFloat(xyz[1]));
    const z = spreadBits3(@intFromFloat(xyz[2]));
    return x *% 4 +% y *% 2 +% z;
}

/// 变换是不是轴对齐的（每行恰好一个非零；上游 IsAxisAligned）
pub fn isAxisAligned(t: math.Mat3x4d) bool {
    inline for (0..3) |row| {
        var zeros: u32 = 0;
        inline for (0..3) |col| {
            if (t.cols[col][row] == 0) zeros += 1;
        }
        if (zeros != 2) return false;
    }
    return true;
}

pub const Collider = struct {
    node_bbox: std.ArrayList(Box) = .empty,
    node_parent: std.ArrayList(i32) = .empty,
    internal_children: std.ArrayList([2]i32) = .empty,

    pub fn deinit(c: *Collider, gpa: Allocator) void {
        c.node_bbox.deinit(gpa);
        c.node_parent.deinit(gpa);
        c.internal_children.deinit(gpa);
    }

    pub fn clone(c: *const Collider, gpa: Allocator) Allocator.Error!Collider {
        var out: Collider = .{ .node_bbox = try c.node_bbox.clone(gpa) };
        errdefer out.deinit(gpa);
        out.node_parent = try c.node_parent.clone(gpa);
        out.internal_children = try c.internal_children.clone(gpa);
        return out;
    }

    pub fn clear(c: *Collider) void {
        c.node_bbox.clearRetainingCapacity();
        c.node_parent.clearRetainingCapacity();
        c.internal_children.clearRetainingCapacity();
    }

    fn numInternal(c: *const Collider) usize {
        return c.internal_children.items.len;
    }
    fn numLeaves(c: *const Collider) usize {
        return if (c.internal_children.items.len == 0) 0 else c.numInternal() + 1;
    }

    /// 按叶子包围盒和莫顿码（已排好序）建树
    pub fn build(c: *Collider, gpa: Allocator, leaf_bb: []const Box, leaf_morton: []const u32) Allocator.Error!void {
        std.debug.assert(leaf_bb.len == leaf_morton.len);
        c.clear();
        if (leaf_bb.len == 0) return;
        const num_nodes = 2 * leaf_bb.len - 1;
        try c.node_bbox.resize(gpa, num_nodes);
        try c.node_parent.resize(gpa, num_nodes);
        @memset(c.node_parent.items, -1);
        try c.internal_children.resize(gpa, leaf_bb.len - 1);
        @memset(c.internal_children.items, .{ -1, -1 });
        const tree: RadixTree = .{ .parent = c.node_parent.items, .children = c.internal_children.items, .morton = leaf_morton };
        for (0..c.numInternal()) |i| tree.create(@intCast(i));
        try c.updateBoxes(gpa, leaf_bb);
    }

    /// 整棵树的包围盒
    pub fn boundingBox(c: *const Collider) Box {
        return if (c.node_bbox.items.len == 0) .{} else c.node_bbox.items[@intCast(internal2Node(0))];
    }

    /// 叶子包围盒换了（拓扑不变）：重算内部节点（上游 UpdateBoxes）
    pub fn updateBoxes(c: *Collider, gpa: Allocator, leaf_bb: []const Box) Allocator.Error!void {
        std.debug.assert(leaf_bb.len == c.numLeaves());
        for (leaf_bb, 0..) |b, i| c.node_bbox.items[2 * i] = b;
        const counter = try gpa.alloc(u8, c.numInternal());
        defer gpa.free(counter);
        @memset(counter, 0);
        const boxes = c.node_bbox.items;
        for (0..c.numLeaves()) |leaf| {
            var node = leaf2Node(@intCast(leaf));
            while (true) {
                node = c.node_parent.items[@intCast(node)];
                const internal: usize = @intCast(node2Internal(node));
                // 第二个到的孩子才合并（两个孩子都好了）
                counter[internal] += 1;
                if (counter[internal] == 1) break;
                const ch = c.internal_children.items[internal];
                boxes[@intCast(node)] = boxes[@intCast(ch[0])].merge(boxes[@intCast(ch[1])]);
                if (node == root) break;
            }
        }
    }

    /// 轴对齐的变换直接变换包围盒（上游 Transform）
    pub fn transform(c: *Collider, t: math.Mat3x4d) void {
        std.debug.assert(isAxisAligned(t));
        for (c.node_bbox.items) |*b| b.* = b.transformedAxisAligned(t);
    }

    /// 每个查询（包围盒或点；点只比 xy）和哪些叶子重叠：f(ctx, query_idx, leaf_idx)。
    /// self_collision 时跳过 query_idx == leaf_idx（上游 Collisions / FindCollision）
    pub fn collisions(c: *const Collider, comptime self_collision: bool, queries: anytype, ctx: anytype, comptime f: fn (@TypeOf(ctx), i32, i32) void) void {
        if (c.internal_children.items.len == 0) return;
        for (queries, 0..) |q, qi| {
            const query_idx: i32 = @intCast(qi);
            const Q = @TypeOf(q);
            // 空包围盒直接跳过
            if (Q == Box and q.min[0] == std.math.inf(f64)) continue;
            // 基数树最深 30（莫顿码）+ 32（序号）
            var stack: [64]i32 = undefined;
            var top: i32 = -1;
            var node: i32 = root;
            while (true) {
                const ch = c.internal_children.items[@intCast(node2Internal(node))];
                const t1 = c.record(self_collision, q, ch[0], query_idx, ctx, f);
                const t2 = c.record(self_collision, q, ch[1], query_idx, ctx, f);
                if (!t1 and !t2) {
                    if (top < 0) break;
                    node = stack[@intCast(top)];
                    top -= 1;
                } else {
                    node = if (t1) ch[0] else ch[1];
                    if (t1 and t2) {
                        top += 1;
                        stack[@intCast(top)] = ch[1];
                    }
                }
            }
        }
    }

    /// 重叠的叶子交给 f；返回要不要往这个内部节点里走
    fn record(c: *const Collider, comptime self_collision: bool, q: anytype, node: i32, query_idx: i32, ctx: anytype, comptime f: fn (@TypeOf(ctx), i32, i32) void) bool {
        const b = c.node_bbox.items[@intCast(node)];
        const overlaps = if (@TypeOf(q) == Box) b.overlaps(q) else common.overlapsXY(b, q);
        if (overlaps and isLeaf(node)) {
            const leaf = node2Leaf(node);
            if (!self_collision or leaf != query_idx) f(ctx, query_idx, leaf);
        }
        return overlaps and isInternal(node);
    }
};

/// 基数树的一个内部节点（上游 CreateRadixTree）
const RadixTree = struct {
    parent: []i32,
    children: [][2]i32,
    morton: []const u32,

    fn prefixLengthBits(a: u32, b: u32) i32 {
        return @clz(a ^ b);
    }

    fn prefixLength(t: RadixTree, i: i32, j: i32) i32 {
        if (j < 0 or j >= @as(i32, @intCast(t.morton.len))) return -1;
        const mi = t.morton[@intCast(i)];
        const mj = t.morton[@intCast(j)];
        // 莫顿码一样时用序号区分
        return if (mi == mj) 32 + prefixLengthBits(@intCast(i), @intCast(j)) else prefixLengthBits(mi, mj);
    }

    fn rangeEnd(t: RadixTree, i: i32) i32 {
        var dir = t.prefixLength(i, i + 1) - t.prefixLength(i, i - 1);
        dir = @as(i32, @intFromBool(dir > 0)) - @as(i32, @intFromBool(dir < 0));
        const prefix = t.prefixLength(i, i - dir);
        var max_length: i32 = initial_length;
        while (t.prefixLength(i, i + dir * max_length) > prefix) max_length *= length_multiple;
        var length: i32 = 0;
        var step = @divTrunc(max_length, 2);
        while (step > 0) : (step = @divTrunc(step, 2)) {
            if (t.prefixLength(i, i + dir * (length + step)) > prefix) length += step;
        }
        return i + dir * length;
    }

    fn findSplit(t: RadixTree, first: i32, last: i32) i32 {
        const prefix = t.prefixLength(first, last);
        var split = first;
        var step = last - first;
        while (true) {
            step = (step + 1) >> 1;
            const new_split = split + step;
            if (new_split < last and t.prefixLength(first, new_split) > prefix) split = new_split;
            if (step <= 1) break;
        }
        return split;
    }

    fn create(t: RadixTree, internal: i32) void {
        var first = internal;
        var last = t.rangeEnd(first);
        if (first > last) std.mem.swap(i32, &first, &last);
        var split = t.findSplit(first, last);
        const child1 = if (split == first) leaf2Node(split) else internal2Node(split);
        split += 1;
        const child2 = if (split == last) leaf2Node(split) else internal2Node(split);
        t.children[@intCast(internal)] = .{ child1, child2 };
        const node = internal2Node(internal);
        t.parent[@intCast(child1)] = node;
        t.parent[@intCast(child2)] = node;
    }
};

const testing = std.testing;

test "碰撞树：建树、包围盒、和查询盒子重叠的叶子" {
    const gpa = testing.allocator;
    // 一排单位盒子，x 从 0 到 9
    var boxes: [10]Box = undefined;
    var morton: [10]u32 = undefined;
    const all: Box = .{ .min = .{ 0, 0, 0 }, .max = .{ 10, 1, 1 } };
    for (&boxes, &morton, 0..) |*b, *m, i| {
        const x: f64 = @floatFromInt(i);
        b.* = .{ .min = .{ x, 0, 0 }, .max = .{ x + 1, 1, 1 } };
        m.* = mortonCode(b.center(), all);
    }
    var c: Collider = .{};
    defer c.deinit(gpa);
    try c.build(gpa, &boxes, &morton);
    try testing.expectEqual(all.min, c.boundingBox().min);
    try testing.expectEqual(all.max, c.boundingBox().max);
    var hits: std.ArrayList(i32) = .empty;
    defer hits.deinit(gpa);
    const Ctx = struct { list: *std.ArrayList(i32), gpa: Allocator };
    const q = [_]Box{.{ .min = .{ 3.5, 0.2, 0.2 }, .max = .{ 5.5, 0.8, 0.8 } }};
    c.collisions(false, &q, Ctx{ .list = &hits, .gpa = gpa }, struct {
        fn f(ctx: Ctx, _: i32, leaf: i32) void {
            ctx.list.append(ctx.gpa, leaf) catch @panic("OOM");
        }
    }.f);
    std.mem.sort(i32, hits.items, {}, std.sort.asc(i32));
    try testing.expectEqualSlices(i32, &.{ 3, 4, 5 }, hits.items);
}
