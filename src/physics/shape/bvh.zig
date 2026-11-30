//! 4 叉包围盒层次（BVH）：网格的三角形、静态复合形状的子形状共用。先建二叉树（分桶的表面积启发），再收成 4 叉；
//! 查询自顶向下遍历，一次测 4 个子节点。
//! 移植自 JoltPhysics 56d45090 Jolt/AABBTree/AABBTreeBuilder.cpp、TriangleSplitter/TriangleSplitterBinning.cpp、
//! Physics/Collision/Shape/MeshShape.cpp（WalkTree）（MIT）。
//! 和上游不同（自己定的）：节点包围盒存 f32（上游压成半精度），三角形和子形状用同一套树。
const std = @import("std");
const math = @import("math");
const geometry = @import("../geometry/root.zig");
const Box4 = geometry.Box4;
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;
const Aabb = math.Aabb;

/// 一片叶子最多几个元素（引用里占 4 位）
pub const max_per_leaf = 15;
/// 遍历栈的深度（4 叉树每层最多压 4 个，128 够几千万个元素）
pub const stack_size = 128;

const leaf_bit: u32 = 0x8000_0000;
const empty_ref: u32 = 0xFFFF_FFFF;

fn leafRef(first: u32, count: u32) u32 {
    std.debug.assert(first < (1 << 27) and count <= max_per_leaf);
    return leaf_bit | (first << 4) | count;
}

/// 4 个子节点：包围盒（SoA）和引用（内部节点下标；叶子是 leaf_bit | 首个元素 << 4 | 个数；空是 empty_ref）
pub const Node = struct {
    bounds: Box4,
    children: [4]u32,
};

pub const Tree = struct {
    nodes: []Node,
    root: u32,
    bounds: Aabb,
    /// 叶子里第 i 个位置是原来的第几个元素
    order: []u32,

    pub const Error = Allocator.Error || error{
        /// 元素太多，叶子引用放不下
        TooManyItems,
    };

    /// items_bounds：每个元素的包围盒；centroids：分割用的中心（三角形用重心，其他用包围盒中心）。
    pub fn build(gpa: Allocator, item_bounds: []const Aabb, centroids: []const Vec3, max_items_per_leaf: u32) Error!Tree {
        std.debug.assert(item_bounds.len > 0 and item_bounds.len == centroids.len);
        std.debug.assert(max_items_per_leaf >= 1 and max_items_per_leaf <= max_per_leaf);
        if (item_bounds.len >= (1 << 27)) return error.TooManyItems;
        var b: Builder = try .init(gpa, item_bounds, centroids, max_items_per_leaf);
        defer b.deinit();
        const broot = try b.build(0, @intCast(item_bounds.len));
        var nodes: std.ArrayList(Node) = .empty;
        defer nodes.deinit(gpa);
        const root = try b.collapse(&nodes, broot);
        const order = try gpa.dupe(u32, b.sorted);
        errdefer gpa.free(order);
        return .{ .nodes = try nodes.toOwnedSlice(gpa), .root = root, .bounds = b.nodes.items[broot].bounds, .order = order };
    }

    pub fn deinit(t: *Tree, gpa: Allocator) void {
        gpa.free(t.nodes);
        gpa.free(t.order);
        t.* = undefined;
    }

    /// 自顶向下遍历。visitor（指针）要有：
    /// - `shouldAbort() bool`：停止整个遍历；
    /// - `shouldVisitNode(stack_top: usize) bool`：栈上这一项还要不要处理（按访问者自己记的距离剪枝）；
    /// - `visitNodes(bounds: *const Box4, children: *[4]u32, stack_top: usize) usize`：把要进去的子节点挪到前面（近的放后面，
    ///   先处理），返回个数；访问者可以把距离记在自己的栈的 [stack_top, stack_top + 个数)；
    /// - `visitLeaf(first: u32, count: u32)`：一片叶子，元素是 order[first..first + count]。
    pub fn walk(t: *const Tree, visitor: anytype) void {
        var stack: [stack_size]u32 = undefined;
        stack[0] = t.root;
        var top: usize = 0;
        while (true) {
            const ref = stack[top];
            var pushed: usize = 0;
            if (ref == empty_ref) {
                // 空子节点：访问者没过滤掉也不做什么
            } else if (ref & leaf_bit != 0) {
                visitor.visitLeaf((ref & ~leaf_bit) >> 4, ref & 0xF);
            } else {
                const node = &t.nodes[ref];
                var ids = node.children;
                pushed = visitor.visitNodes(&node.bounds, &ids, top);
                std.debug.assert(top + pushed <= stack_size);
                @memcpy(stack[top..][0..pushed], ids[0..pushed]);
            }
            if (visitor.shouldAbort()) return;
            // 新压的子节点盖住了当前项；没压就退一格
            var next: isize = @as(isize, @intCast(top + pushed)) - 1;
            while (next >= 0 and !visitor.shouldVisitNode(@intCast(next))) next -= 1;
            if (next < 0) return;
            top = @intCast(next);
        }
    }
};

/// 二叉树：分割器用分桶的表面积启发（Gunther 等《Realtime Ray Tracing on GPU with BVH-based Packet Traversal》），
/// 然后收成 4 叉（每个节点取 4 个后代，和上游 AABBTreeToBuffer 一样）。
const Builder = struct {
    gpa: Allocator,
    item_bounds: []const Aabb,
    centroids: []const Vec3,
    /// 排好的元素下标；叶子是其中连续的一段
    sorted: []u32,
    nodes: std.ArrayList(BNode) = .empty,
    max_per_leaf: u32,
    bins: []Bin,

    const none = std.math.maxInt(u32);
    const min_bins = 8;
    const max_bins = 128;
    const items_per_bin = 6;

    const BNode = struct {
        bounds: Aabb,
        child: [2]u32 = .{ none, none },
        begin: u32 = 0,
        end: u32 = 0,

        fn isLeaf(n: BNode) bool {
            return n.child[0] == none;
        }
    };

    const Bin = struct {
        bounds: Aabb,
        min_centroid: f32,
        count: u32,
        acc_left: Aabb,
        acc_right: Aabb,
        count_left: u32,
        count_right: u32,
    };

    fn init(gpa: Allocator, item_bounds: []const Aabb, centroids: []const Vec3, max_items_per_leaf: u32) Allocator.Error!Builder {
        const sorted = try gpa.alloc(u32, item_bounds.len);
        errdefer gpa.free(sorted);
        const bins = try gpa.alloc(Bin, max_bins * 3);
        for (sorted, 0..) |*s, i| s.* = @intCast(i);
        return .{ .gpa = gpa, .item_bounds = item_bounds, .centroids = centroids, .sorted = sorted, .max_per_leaf = max_items_per_leaf, .bins = bins };
    }

    fn deinit(b: *Builder) void {
        b.gpa.free(b.sorted);
        b.gpa.free(b.bins);
        b.nodes.deinit(b.gpa);
    }

    fn build(b: *Builder, begin: u32, end: u32) Allocator.Error!u32 {
        const count = end - begin;
        if (count > b.max_per_leaf) {
            // 分不开（元素互相交叠或在三个轴上的投影重叠）时对半分：树效率差一些但能用
            const mid = b.split(begin, end) orelse (begin + count / 2);
            const idx: u32 = @intCast(b.nodes.items.len);
            try b.nodes.append(b.gpa, .{ .bounds = .empty });
            const l = try b.build(begin, mid);
            const r = try b.build(mid, end);
            const n = &b.nodes.items[idx];
            n.child = .{ l, r };
            n.bounds = b.nodes.items[l].bounds.merge(b.nodes.items[r].bounds);
            return idx;
        }
        var bounds: Aabb = .empty;
        for (b.sorted[begin..end]) |i| bounds = bounds.merge(b.item_bounds[i]);
        try b.nodes.append(b.gpa, .{ .bounds = bounds, .begin = begin, .end = end });
        return @intCast(b.nodes.items.len - 1);
    }

    /// 在三个轴上分桶，取表面积 × 元素数之和最小的分割面；返回分割点（两边都不空），找不到返回 null。
    fn split(b: *Builder, begin: u32, end: u32) ?u32 {
        const idx = b.sorted[begin..end];
        var cmin: Vec3 = @splat(std.math.floatMax(f32));
        var cmax: Vec3 = @splat(-std.math.floatMax(f32));
        for (idx) |i| {
            cmin = @min(cmin, b.centroids[i]);
            cmax = @max(cmax, b.centroids[i]);
        }
        const min_size = 1.0e-5;
        const size = @max(cmax - cmin, @as(Vec3, @splat(min_size)));
        const nb: u32 = std.math.clamp(@as(u32, @intCast(idx.len)) / items_per_bin, min_bins, max_bins);
        const lo: [3]f32 = cmin;
        const sz: [3]f32 = size;
        for (0..3) |dim| for (0..nb) |k| {
            b.bins[nb * dim + k] = .{
                .bounds = .empty,
                .min_centroid = lo[dim] + sz[dim] * @as(f32, @floatFromInt(k + 1)) / @as(f32, @floatFromInt(nb)),
                .count = 0,
                .acc_left = .empty,
                .acc_right = .empty,
                .count_left = 0,
                .count_right = 0,
            };
        };
        const nbf: f32 = @floatFromInt(nb);
        for (idx) |i| {
            const c: [3]f32 = b.centroids[i];
            const ib = b.item_bounds[i];
            const f: [3]f32 = (b.centroids[i] - cmin) / size * @as(Vec3, @splat(nbf));
            for (0..3) |dim| {
                const k: u32 = @min(@as(u32, @intFromFloat(@max(f[dim], 0))), nb - 1);
                const bin = &b.bins[nb * dim + k];
                bin.bounds = bin.bounds.merge(ib);
                bin.min_centroid = @min(bin.min_centroid, c[dim]);
                bin.count += 1;
            }
        }
        var best_cost = std.math.floatMax(f32);
        var best_dim: ?usize = null;
        var best_split: f32 = 0;
        for (0..3) |dim| {
            if (sz[dim] <= min_size) continue;
            const bins = b.bins[nb * dim ..][0..nb];
            var acc: Aabb = .empty;
            var cnt: u32 = 0;
            for (bins) |*bin| {
                // 分在这个桶的左边：不含它自己
                bin.acc_left = acc;
                bin.count_left = cnt;
                acc = acc.merge(bin.bounds);
                cnt += bin.count;
            }
            acc = .empty;
            cnt = 0;
            var k = nb;
            while (k > 0) {
                k -= 1;
                acc = acc.merge(bins[k].bounds);
                cnt += bins[k].count;
                bins[k].acc_right = acc;
                bins[k].count_right = cnt;
            }
            // 从 1 开始：分在 0 号桶左边等于全在右边
            for (bins[1..]) |bin| {
                const cost = area(bin.acc_left) * @as(f32, @floatFromInt(bin.count_left)) + area(bin.acc_right) * @as(f32, @floatFromInt(bin.count_right));
                if (cost < best_cost) {
                    best_cost = cost;
                    best_dim = dim;
                    best_split = bin.min_centroid;
                }
            }
        }
        const dim = best_dim orelse return null;
        // 按中心分成两段（< 分割值的在左）
        var s: usize = 0;
        var e: usize = idx.len;
        while (s < e) {
            while (s < e and comp(b.centroids[idx[s]], dim) < best_split) s += 1;
            while (s < e and comp(b.centroids[idx[e - 1]], dim) >= best_split) e -= 1;
            if (s < e) {
                e -= 1;
                std.mem.swap(u32, &idx[s], &idx[e]);
                s += 1;
            }
        }
        if (s == 0 or s == idx.len) return null;
        return begin + @as(u32, @intCast(s));
    }

    fn comp(v: Vec3, dim: usize) f32 {
        const a: [3]f32 = v;
        return a[dim];
    }

    /// 空盒子的表面积是 0（上游 AABox 也是）
    fn area(box: Aabb) f32 {
        return if (box.isEmpty()) 0 else box.surfaceArea();
    }

    /// 一个内部节点下面取 n 个后代：从两个子节点开始，轮流把还能展开的展开，直到够 n 个或全是叶子（上游 GetNChildren）。
    fn nChildren(b: *const Builder, node: u32, comptime n: usize, out: *[n]u32) usize {
        const nd = b.nodes.items[node];
        if (nd.isLeaf()) return 0;
        var len: usize = 2;
        out[0] = nd.child[0];
        out[1] = nd.child[1];
        var next: usize = 0;
        var all_leaves = true;
        while (len < n) {
            if (next >= len) {
                if (all_leaves) return len;
                next = 0;
                all_leaves = true;
            }
            const e = b.nodes.items[out[next]];
            if (!e.isLeaf()) {
                // 去掉它（后面的往前挪），两个子节点放到末尾
                std.mem.copyForwards(u32, out[next .. len - 1], out[next + 1 .. len]);
                out[len - 1] = e.child[0];
                out[len] = e.child[1];
                len += 1;
                all_leaves = false;
            } else {
                next += 1;
            }
        }
        return len;
    }

    /// 二叉树节点 → 4 叉树的引用（叶子直接编码，内部节点追加到 out）
    fn collapse(b: *Builder, out: *std.ArrayList(Node), node: u32) Allocator.Error!u32 {
        const nd = b.nodes.items[node];
        if (nd.isLeaf()) return leafRef(nd.begin, nd.end - nd.begin);
        var kids: [4]u32 = undefined;
        const k = b.nChildren(node, 4, &kids);
        const idx: u32 = @intCast(out.items.len);
        try out.append(b.gpa, .{ .bounds = .empty, .children = .{ empty_ref, empty_ref, empty_ref, empty_ref } });
        for (kids[0..k], 0..) |c, i| {
            const ref = try b.collapse(out, c);
            out.items[idx].bounds.set(i, b.nodes.items[c].bounds);
            out.items[idx].children[i] = ref;
        }
        return idx;
    }
};
