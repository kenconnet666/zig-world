//! 快速排序和插入排序。移植自 JoltPhysics 56d45090 Jolt/Core/QuickSort.h、InsertionSort.h（MIT）。
//!
//! 为什么不用 std.sort（自己定的）：等值元素排完的顺序要和上游一样。宽相加物体时按层排序（一层里全是等值），
//! 排完的顺序就是唤醒顺序，活动顺序又决定岛和求解的顺序；顺序不同既没法和 C++ 版逐步对照，换了 std 的实现结果也会变。
const std = @import("std");

/// 不稳定排序：少于等于 32 个用插入排序（稳定），否则 Hoare 分区、九数取中选主元。
pub fn quickSort(comptime T: type, items: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), T, T) bool) void {
    var begin: usize = 0;
    var end: usize = items.len;
    while (true) {
        const n = end - begin;
        if (n < 2) return;
        if (n <= 32) {
            insertionSort(T, items[begin..end], context, lessThan);
            return;
        }
        const pivot_index = begin + ((n - 1) >> 1);
        ninther(T, items, begin, pivot_index, end - 1, context, lessThan);
        const pivot = items[pivot_index];
        var i = begin;
        var j = end;
        while (true) {
            while (lessThan(context, items[i], pivot)) i += 1;
            j -= 1;
            while (lessThan(context, pivot, items[j])) j -= 1;
            if (i >= j) break;
            std.mem.swap(T, &items[i], &items[j]);
            i += 1;
        }
        // 中间那个算左边
        j += 1;
        // 先递归小的一边，大的一边接着循环
        if (j - begin < end - j) {
            quickSort(T, items[begin..j], context, lessThan);
            begin = j;
        } else {
            quickSort(T, items[j..end], context, lessThan);
            end = j;
        }
    }
}

/// 稳定的插入排序
pub fn insertionSort(comptime T: type, items: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), T, T) bool) void {
    if (items.len < 2) return;
    for (1..items.len) |i| {
        const x = items[i];
        var j = i;
        while (j > 0 and lessThan(context, x, items[j - 1])) : (j -= 1) items[j] = items[j - 1];
        items[j] = x;
    }
}

/// 三个数排好，中位数放到 middle
fn medianOfThree(comptime T: type, items: []T, first: usize, middle: usize, last: usize, context: anytype, comptime lessThan: fn (@TypeOf(context), T, T) bool) void {
    std.debug.assert(first != middle and middle != last);
    if (lessThan(context, items[middle], items[first])) std.mem.swap(T, &items[first], &items[middle]);
    if (lessThan(context, items[last], items[first])) std.mem.swap(T, &items[first], &items[last]);
    if (lessThan(context, items[last], items[middle])) std.mem.swap(T, &items[middle], &items[last]);
}

/// 九数取中：区间分 8 份取 9 个点，三组各取中位数，再取它们的中位数放到 middle
fn ninther(comptime T: type, items: []T, first: usize, middle: usize, last: usize, context: anytype, comptime lessThan: fn (@TypeOf(context), T, T) bool) void {
    const diff = (last - first) >> 3;
    const two_diff = diff << 1;
    const mid1 = first + diff;
    medianOfThree(T, items, first, mid1, first + two_diff, context, lessThan);
    medianOfThree(T, items, middle - diff, middle, middle + diff, context, lessThan);
    const mid3 = last - diff;
    medianOfThree(T, items, last - two_diff, mid3, last, context, lessThan);
    medianOfThree(T, items, mid1, middle, mid3, context, lessThan);
}

test "排序：随机数组排好；少于 33 个时等值保持原序；全是等值时和上游一样交换" {
    const Pair = struct { key: u32, tag: u32 };
    const byKey = struct {
        fn lt(_: void, a: Pair, b: Pair) bool {
            return a.key < b.key;
        }
    }.lt;
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    for ([_]usize{ 0, 1, 2, 5, 32, 33, 100, 1000 }) |n| {
        const a = try std.testing.allocator.alloc(Pair, n);
        defer std.testing.allocator.free(a);
        for (a, 0..) |*p, i| p.* = .{ .key = rnd.uintLessThan(u32, 10), .tag = @intCast(i) };
        quickSort(Pair, a, {}, byKey);
        for (1..@max(n, 1)) |i| {
            try std.testing.expect(a[i - 1].key <= a[i].key);
            if (n <= 32 and a[i - 1].key == a[i].key) try std.testing.expect(a[i - 1].tag < a[i].tag);
        }
    }
    // 34 个等值：Hoare 分区两头每次都停下来交换，整个反过来（两半各自再插入排序，不动）
    var eq: [34]Pair = undefined;
    for (&eq, 0..) |*p, i| p.* = .{ .key = 0, .tag = @intCast(i) };
    quickSort(Pair, &eq, {}, byKey);
    for (eq[0..17], 0..) |p, i| try std.testing.expectEqual(@as(u32, @intCast(33 - i)), p.tag);
    for (eq[17..], 0..) |p, i| try std.testing.expectEqual(@as(u32, @intCast(16 - i)), p.tag);
}
