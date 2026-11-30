//! 只用偏移表示的空间里的分配器（不碰真实内存）：切 GPU 的大块显存、描述符表、环形缓冲。
//! 移植自 WorldEngine（C#）`Core/Collections/OffsetAllocator.cs`，它改写自 Sebastian Aaltonen 的 OffsetAllocator
//! （https://github.com/sebbbi/OffsetAllocator，MIT 许可，(C) Sebastian Aaltonen 2023）。算法原样保留：
//! 两级位图 + 256 个按"小浮点数"分级的空闲桶，分配和释放都是 O(1)，释放时和相邻的空闲块合并。
//!
//! 每块空闲空间按大小放进 256 个桶之一，桶的边界是 3 位尾数的小浮点数，所以每个桶里块的大小差不超过 12.5%。
//! 分配时取能放下的最小非空桶的第一块，切下剩余部分放回对应的桶。节点表在 init 时一次分配好，之后不分配。不是线程安全的。
const std = @import("std");

const top_bin_count = 32;
const bins_per_leaf = 8;
const top_bins_index_shift = 3;
const leaf_bins_index_mask = 0x7;
const leaf_bin_count = top_bin_count * bins_per_leaf;
const unused: u32 = std.math.maxInt(u32);

const Node = struct {
    data_offset: u32 = 0,
    data_size: u32 = 0,
    bin_list_prev: u32 = unused,
    bin_list_next: u32 = unused,
    neighbor_prev: u32 = unused,
    neighbor_next: u32 = unused,
    used: bool = false,
};

pub const OffsetAllocator = struct {
    size: u32,
    max_allocations: u32,
    nodes: []Node,
    free_nodes: []u32,
    used_bins: [top_bin_count]u8 = @splat(0),
    bin_indices: [leaf_bin_count]u32 = @splat(unused),
    used_bins_top: u32 = 0,
    free_offset: u32 = 0,
    /// 所有空闲块的总大小
    free_storage: u32 = 0,

    /// 一次分配：起始偏移和内部节点号（释放时要用）
    pub const Allocation = struct {
        offset: u32,
        node: u32,
    };

    /// `size` 是总空间（偏移单位，通常是字节）；`max_allocations` 是同时存在的分配数上限
    pub fn init(gpa: std.mem.Allocator, size: u32, max_allocations: u32) error{OutOfMemory}!OffsetAllocator {
        std.debug.assert(size > 0 and max_allocations > 0);
        const nodes = try gpa.alloc(Node, max_allocations + 1);
        errdefer gpa.free(nodes);
        const free_nodes = try gpa.alloc(u32, max_allocations + 1);
        var a: OffsetAllocator = .{ .size = size, .max_allocations = max_allocations, .nodes = nodes, .free_nodes = free_nodes };
        a.reset();
        return a;
    }

    pub fn deinit(a: *OffsetAllocator, gpa: std.mem.Allocator) void {
        gpa.free(a.nodes);
        gpa.free(a.free_nodes);
    }

    /// 丢掉所有分配，回到整块空闲
    pub fn reset(a: *OffsetAllocator) void {
        a.free_storage = 0;
        a.used_bins_top = 0;
        a.free_offset = a.max_allocations;
        a.used_bins = @splat(0);
        a.bin_indices = @splat(unused);
        // 空闲节点表是个栈，倒着放让 [0] 先出
        for (a.free_nodes, 0..) |*f, i| f.* = a.max_allocations - @as(u32, @intCast(i));
        _ = a.insertNodeIntoBin(a.size, 0);
    }

    /// 分配 `size` 个单位；空间或节点不够时返回 null
    pub fn alloc(a: *OffsetAllocator, size: u32) ?Allocation {
        std.debug.assert(size > 0);
        if (a.free_offset == unused) return null; // 节点用完了
        // 向上取整到桶号，保证桶里的块都放得下；接近 4 GiB 的请求向上取整会越界
        // @min 会把结果收窄成 u8，显式写 u32
        const min_bin_index: u32 = @min(smallFloatRoundUp(size), leaf_bin_count - 1);
        const min_top = min_bin_index >> top_bins_index_shift;
        const min_leaf = min_bin_index & leaf_bins_index_mask;
        var top = min_top;
        var leaf: u32 = unused;
        if (a.used_bins_top & (@as(u32, 1) << @intCast(top)) != 0) leaf = lowestSetBitAfter(a.used_bins[top], min_leaf);
        if (leaf == unused) {
            top = lowestSetBitAfter(a.used_bins_top, min_top + 1);
            if (top == unused) return null;
            // 更大的顶层桶里的块都放得下，从第 0 个叶子找；顶层位有就一定有叶子位
            leaf = @ctz(a.used_bins[top]);
        }
        const bin_index = (top << top_bins_index_shift) | leaf;
        const node_index = a.bin_indices[bin_index];
        const node = &a.nodes[node_index];
        const total = node.data_size;
        if (total < size) return null; // 只在最大的桶被截断时发生
        node.data_size = size;
        node.used = true;
        a.bin_indices[bin_index] = node.bin_list_next;
        if (node.bin_list_next != unused) a.nodes[node.bin_list_next].bin_list_prev = unused;
        a.free_storage -= total;
        if (a.bin_indices[bin_index] == unused) a.clearBinBits(top, leaf);
        // 剩下的部分作为新的空闲块放回，和这块在邻居链表里挨着，释放时好合并
        const remainder = total - size;
        if (remainder > 0) {
            const new_index = a.insertNodeIntoBin(remainder, node.data_offset + size);
            const n = &a.nodes[node_index];
            if (n.neighbor_next != unused) a.nodes[n.neighbor_next].neighbor_prev = new_index;
            a.nodes[new_index].neighbor_prev = node_index;
            a.nodes[new_index].neighbor_next = n.neighbor_next;
            n.neighbor_next = new_index;
        }
        return .{ .offset = a.nodes[node_index].data_offset, .node = node_index };
    }

    /// 释放，和前后相邻的空闲块合并。重复释放、别的分配器的分配在调试构建里断言失败
    pub fn free(a: *OffsetAllocator, allocation: Allocation) void {
        const node_index = allocation.node;
        std.debug.assert(node_index <= a.max_allocations);
        const node = &a.nodes[node_index];
        std.debug.assert(node.used and node.data_offset == allocation.offset);
        var offset = node.data_offset;
        var size = node.data_size;
        if (node.neighbor_prev != unused and !a.nodes[node.neighbor_prev].used) {
            const prev = a.nodes[node.neighbor_prev];
            offset = prev.data_offset;
            size += prev.data_size;
            a.removeNodeFromBin(node.neighbor_prev);
            node.neighbor_prev = prev.neighbor_prev;
        }
        if (node.neighbor_next != unused and !a.nodes[node.neighbor_next].used) {
            const next = a.nodes[node.neighbor_next];
            size += next.data_size;
            a.removeNodeFromBin(node.neighbor_next);
            node.neighbor_next = next.neighbor_next;
        }
        const neighbor_next = node.neighbor_next;
        const neighbor_prev = node.neighbor_prev;
        node.used = false;
        a.free_offset +%= 1;
        a.free_nodes[a.free_offset] = node_index;
        const combined = a.insertNodeIntoBin(size, offset);
        if (neighbor_next != unused) {
            a.nodes[combined].neighbor_next = neighbor_next;
            a.nodes[neighbor_next].neighbor_prev = combined;
        }
        if (neighbor_prev != unused) {
            a.nodes[combined].neighbor_prev = neighbor_prev;
            a.nodes[neighbor_prev].neighbor_next = combined;
        }
    }

    /// 一次分配实际占的大小（等于请求的大小）
    pub fn allocationSize(a: *const OffsetAllocator, allocation: Allocation) u32 {
        return a.nodes[allocation.node].data_size;
    }

    /// 最大的一块连续空闲空间（按桶的下界估，偏小不偏大）
    pub fn largestFreeRegion(a: *const OffsetAllocator) u32 {
        if (a.free_offset == unused or a.used_bins_top == 0) return 0;
        const top: u32 = 31 - @clz(a.used_bins_top);
        const leaf: u32 = 7 - @as(u32, @clz(a.used_bins[top]));
        return smallFloatToUint((top << top_bins_index_shift) | leaf);
    }

    fn insertNodeIntoBin(a: *OffsetAllocator, size: u32, data_offset: u32) u32 {
        // 向下取整到桶号，保证桶号代表的大小不超过块的大小
        const bin_index = smallFloatRoundDown(size);
        const top = bin_index >> top_bins_index_shift;
        const leaf = bin_index & leaf_bins_index_mask;
        if (a.bin_indices[bin_index] == unused) {
            a.used_bins[top] |= @as(u8, 1) << @intCast(leaf);
            a.used_bins_top |= @as(u32, 1) << @intCast(top);
        }
        const top_node = a.bin_indices[bin_index];
        const node_index = a.free_nodes[a.free_offset];
        a.free_offset -%= 1;
        a.nodes[node_index] = .{ .data_offset = data_offset, .data_size = size, .bin_list_next = top_node };
        if (top_node != unused) a.nodes[top_node].bin_list_prev = node_index;
        a.bin_indices[bin_index] = node_index;
        a.free_storage += size;
        return node_index;
    }

    fn removeNodeFromBin(a: *OffsetAllocator, node_index: u32) void {
        const node = a.nodes[node_index];
        if (node.bin_list_prev != unused) {
            a.nodes[node.bin_list_prev].bin_list_next = node.bin_list_next;
            if (node.bin_list_next != unused) a.nodes[node.bin_list_next].bin_list_prev = node.bin_list_prev;
        } else {
            // 是桶里的第一个：按大小找回它的桶
            const bin_index = smallFloatRoundDown(node.data_size);
            a.bin_indices[bin_index] = node.bin_list_next;
            if (node.bin_list_next != unused) a.nodes[node.bin_list_next].bin_list_prev = unused;
            if (a.bin_indices[bin_index] == unused) a.clearBinBits(bin_index >> top_bins_index_shift, bin_index & leaf_bins_index_mask);
        }
        a.free_offset +%= 1;
        a.free_nodes[a.free_offset] = node_index;
        a.free_storage -= node.data_size;
    }

    fn clearBinBits(a: *OffsetAllocator, top: u32, leaf: u32) void {
        a.used_bins[top] &= ~(@as(u8, 1) << @intCast(leaf));
        if (a.used_bins[top] == 0) a.used_bins_top &= ~(@as(u32, 1) << @intCast(top));
    }
};

fn lowestSetBitAfter(mask: u32, start: u32) u32 {
    if (start >= 32) return unused;
    const after = mask & ~((@as(u32, 1) << @intCast(start)) - 1);
    return if (after == 0) unused else @ctz(after);
}

// 3 位尾数的小浮点数：桶的大小按指数 + 尾数分布，每档的平均浪费比例一样
const mantissa_bits = 3;
const mantissa_value: u32 = 1 << mantissa_bits;
const mantissa_mask: u32 = mantissa_value - 1;

fn smallFloatRoundUp(size: u32) u32 {
    if (size < mantissa_value) return size; // 非规格化：0..7 原样
    const highest: u32 = 31 - @clz(size);
    const start = highest - mantissa_bits;
    const exponent = start + 1;
    var mantissa = (size >> @intCast(start)) & mantissa_mask;
    if (size & ((@as(u32, 1) << @intCast(start)) - 1) != 0) mantissa += 1;
    return (exponent << mantissa_bits) + mantissa; // 用 + 让尾数进位到指数
}

fn smallFloatRoundDown(size: u32) u32 {
    if (size < mantissa_value) return size;
    const highest: u32 = 31 - @clz(size);
    const start = highest - mantissa_bits;
    const exponent = start + 1;
    const mantissa = (size >> @intCast(start)) & mantissa_mask;
    return (exponent << mantissa_bits) | mantissa;
}

fn smallFloatToUint(v: u32) u32 {
    const exponent = v >> mantissa_bits;
    const mantissa = v & mantissa_mask;
    return if (exponent == 0) mantissa else (mantissa | mantissa_value) << @intCast(exponent - 1);
}

const testing = std.testing;

test "小浮点数：向上 / 向下取整和反变换（对照上游的测试数据）" {
    // 上游 offsetAllocatorTests.cpp 的 "numbers" 用例
    const precise = [_]u32{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40 };
    for (precise) |i| {
        // 0..15 可以精确表示
        if (i < 16) try testing.expectEqual(i, smallFloatToUint(smallFloatRoundUp(i)));
        try testing.expect(smallFloatToUint(smallFloatRoundUp(i)) >= i);
        try testing.expect(smallFloatToUint(smallFloatRoundDown(i)) <= i);
    }
    // 2 的幂精确
    var p: u32 = 1;
    while (p < (1 << 30)) : (p <<= 1) {
        try testing.expectEqual(p, smallFloatToUint(smallFloatRoundUp(p)));
        try testing.expectEqual(p, smallFloatToUint(smallFloatRoundDown(p)));
    }
}

test "分配器：简单分配释放、合并回一整块、空间不够返回 null" {
    var a = try OffsetAllocator.init(testing.allocator, 1024 * 1024 * 256, 128 * 1024);
    defer a.deinit(testing.allocator);
    const x = a.alloc(1337).?;
    try testing.expectEqual(0, x.offset);
    a.free(x);
    try testing.expectEqual(a.size, a.free_storage);
    try testing.expectEqual(a.size, a.largestFreeRegion());

    // 释放后同样大小的再分配拿到同一个偏移——只对桶能精确表示的大小成立（1024）；
    // 1337 这种释放时向下取整进小桶、分配时向上取整从大桶找，会切后面的空闲块
    const b = a.alloc(1024).?;
    try testing.expectEqual(0, b.offset);
    const c = a.alloc(1024).?;
    try testing.expectEqual(1024, c.offset);
    a.free(b);
    const d = a.alloc(1024).?;
    try testing.expectEqual(0, d.offset);
    a.free(c);
    a.free(d);
    try testing.expectEqual(a.size, a.free_storage);
    try testing.expectEqual(null, a.alloc(a.size + 1));
}

test "分配器：随机分配释放，空闲总量守恒、没有重叠，全部释放后回到一整块" {
    var a = try OffsetAllocator.init(testing.allocator, 1 << 20, 4096);
    defer a.deinit(testing.allocator);
    var prng: std.Random.DefaultPrng = .init(42);
    const r = prng.random();
    var live: std.ArrayList(OffsetAllocator.Allocation) = .empty;
    defer live.deinit(testing.allocator);
    var used: u64 = 0;
    for (0..20000) |_| {
        if (live.items.len > 0 and (r.boolean() or live.items.len > 1000)) {
            const k = r.uintLessThan(usize, live.items.len);
            const x = live.swapRemove(k);
            used -= a.allocationSize(x);
            a.free(x);
        } else if (a.alloc(r.intRangeAtMost(u32, 1, 2000))) |x| {
            used += a.allocationSize(x);
            try live.append(testing.allocator, x);
        }
        try testing.expectEqual(a.size - used, a.free_storage);
    }
    // 没有重叠：按偏移排序后首尾不交
    std.mem.sort(OffsetAllocator.Allocation, live.items, {}, struct {
        fn lt(_: void, p: OffsetAllocator.Allocation, q: OffsetAllocator.Allocation) bool {
            return p.offset < q.offset;
        }
    }.lt);
    for (live.items[0 .. live.items.len -| 1], 1..) |x, i| try testing.expect(x.offset + a.allocationSize(x) <= live.items[i].offset);
    for (live.items) |x| a.free(x);
    try testing.expectEqual(a.size, a.free_storage);
    try testing.expectEqual(a.size, a.largestFreeRegion());
}
