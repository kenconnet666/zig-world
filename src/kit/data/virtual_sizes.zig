//! 虚拟列表的尺寸索引（纵向为行高，横向为列宽）。顺序更新时按稳定键复用高度，单行测量和按偏移找行只走 O(log n)。
const std = @import("std");
const Self = @This();
const Row = struct { key: u64, size: f32, measured: bool };

rows: []Row = &.{},
sums: []f64 = &.{},
by_key: std.AutoHashMapUnmanaged(u64, usize) = .empty,
estimate: f32 = 24,

pub fn deinit(s: *Self, gpa: std.mem.Allocator) void {
    gpa.free(s.rows);
    gpa.free(s.sums);
    s.by_key.deinit(gpa);
    s.* = .{};
}

/// 调用方在数据增删、重排时提交新的键序列。键重复或分配失败时保留旧索引。
pub fn replace(s: *Self, gpa: std.mem.Allocator, keys: []const u64, estimate: f32) !void {
    if (!std.math.isFinite(estimate) or estimate <= 0) return error.InvalidEstimate;
    if (keys.len > std.math.maxInt(u32)) return error.TooManyRows;
    var next: Self = .{ .estimate = estimate };
    errdefer next.deinit(gpa);
    next.rows = try gpa.alloc(Row, keys.len);
    next.sums = try gpa.alloc(f64, keys.len);
    try next.by_key.ensureTotalCapacity(gpa, @intCast(keys.len));
    for (keys, 0..) |key, i| {
        const entry = next.by_key.getOrPutAssumeCapacity(key);
        if (entry.found_existing) return error.DuplicateKey;
        entry.value_ptr.* = i;
        next.rows[i] = .{ .key = key, .measured = false, .size = estimate };
        if (s.by_key.get(key)) |old| {
            if (s.rows[old].measured) next.rows[i] = s.rows[old];
        }
    }
    next.rebuild();
    s.deinit(gpa);
    s.* = next;
}

fn rebuild(s: *Self) void {
    for (s.sums, s.rows) |*sum, row| sum.* = row.size;
    for (s.sums, 0..) |sum, i| {
        const parent = i | (i + 1);
        if (parent < s.sums.len) s.sums[parent] += sum;
    }
}

pub fn invalidate(s: *Self) void {
    for (s.rows) |*row| {
        row.measured = false;
        row.size = s.estimate;
    }
    s.rebuild();
}

pub fn count(s: *const Self) usize {
    return s.rows.len;
}

pub fn keyAt(s: *const Self, i: usize) u64 {
    return s.rows[i].key;
}

pub fn isMeasured(s: *const Self, i: usize) bool {
    return s.rows[i].measured;
}

pub fn sizeAt(s: *const Self, i: usize) f32 {
    return s.rows[i].size;
}

pub fn indexOf(s: *const Self, key: u64) ?usize {
    return s.by_key.get(key);
}

/// 某一行的起点。end 等于行数时返回总高。
pub fn offset(s: *const Self, end: usize) f64 {
    var n = @min(end, s.sums.len);
    var sum: f64 = 0;
    while (n > 0) : (n &= n - 1) sum += s.sums[n - 1];
    return sum;
}

/// 找到覆盖逻辑像素 y 的行。恰在分界处取下一行，超过末尾返回行数。
pub fn indexAt(s: *const Self, y: f64) usize {
    if (s.sums.len == 0 or y < 0) return 0;
    var step = std.math.floorPowerOfTwo(usize, s.sums.len);
    var i: usize = 0;
    var sum: f64 = 0;
    while (step > 0) : (step >>= 1) {
        const n = i + step;
        if (n <= s.sums.len and sum + s.sums[n - 1] <= y) {
            sum += s.sums[n - 1];
            i = n;
        }
    }
    return i;
}

pub fn measure(s: *Self, key: u64, size: f32) bool {
    if (!std.math.isFinite(size) or size < 0) return false;
    var i = s.indexOf(key) orelse return false;
    const row = &s.rows[i];
    row.measured = true;
    const delta = @as(f64, size) - row.size;
    if (delta == 0) return false;
    row.size = size;
    while (i < s.sums.len) : (i |= i + 1) s.sums[i] += delta;
    return true;
}

test "行高索引：精确分界、零高行、重排保留测量，拒绝重复键并保留旧顺序" {
    var sizes: Self = .{};
    const gpa = std.testing.allocator;
    defer sizes.deinit(gpa);
    try sizes.replace(gpa, &.{ 4, 2, 6, 9 }, 24);
    try std.testing.expect(sizes.measure(2, 0));
    try std.testing.expect(sizes.measure(6, 37.5));
    try std.testing.expectEqual(@as(f64, 85.5), sizes.offset(4));
    try std.testing.expectEqual(@as(usize, 2), sizes.indexAt(24));
    try std.testing.expectEqual(@as(usize, 3), sizes.indexAt(61.5));
    try std.testing.expectEqual(@as(usize, 4), sizes.indexAt(100));
    try sizes.replace(gpa, &.{ 6, 8, 2 }, 20);
    try std.testing.expectEqual(@as(f64, 57.5), sizes.offset(3));
    try std.testing.expectError(error.DuplicateKey, sizes.replace(gpa, &.{ 6, 6 }, 20));
    try std.testing.expectEqual(@as(u64, 8), sizes.keyAt(1));
    sizes.invalidate();
    try std.testing.expectEqual(@as(f64, 60), sizes.offset(3));
    try sizes.replace(gpa, &.{}, 20);
    try std.testing.expectEqual(@as(usize, 0), sizes.indexAt(0));
}
