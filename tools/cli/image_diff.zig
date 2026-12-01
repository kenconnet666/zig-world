//! 两张同尺寸截图逐像素比（`zw ui diff` 用）：差异像素数、按格子合并的差异区域、"我们 | 对面 | 差异"三联图。
//!
//! 一个像素任一通道差超过容差算不同（文字抗锯齿、子像素位置这类细小差别留在容差里）。
//! 区域：图切成 cell × cell 的格子，有差异像素的格子按上下左右相连合成一块（四连通），按差异像素数从多到少排；
//! 一块大区域说明那里的东西整体错位或缺了，零散的小块多半是字形。
const std = @import("std");

pub const Image = struct {
    width: u32,
    height: u32,
    rgba: []const u8,

    fn at(img: Image, x: usize, y: usize) [4]u8 {
        return img.rgba[(y * img.width + x) * 4 ..][0..4].*;
    }
};

pub const Region = struct {
    /// 物理像素
    x: u32,
    y: u32,
    w: u32,
    h: u32,
    /// 区域里的差异像素数
    pixels: u64,
};

pub const Result = struct {
    differing: u64,
    total: u64,
    /// 按差异像素数从多到少
    regions: []Region,
    /// 三联图（宽是 3 倍）
    triptych: []u8,
    triptych_width: u32,
};

pub fn compare(gpa: std.mem.Allocator, ours: Image, theirs: Image, tolerance: u8, cell: u32) !Result {
    std.debug.assert(ours.width == theirs.width and ours.height == theirs.height);
    const w = ours.width;
    const h = ours.height;
    const cols = (w + cell - 1) / cell;
    const rows = (h + cell - 1) / cell;
    const counts = try gpa.alloc(u64, @as(usize, cols) * rows);
    defer gpa.free(counts);
    @memset(counts, 0);

    const tw = w * 3;
    const tri = try gpa.alloc(u8, @as(usize, tw) * h * 4);
    errdefer gpa.free(tri);
    var differing: u64 = 0;
    for (0..h) |y| for (0..w) |x| {
        const a = ours.at(x, y);
        const b = theirs.at(x, y);
        var worst: u8 = 0;
        for (0..3) |k| worst = @max(worst, if (a[k] > b[k]) a[k] - b[k] else b[k] - a[k]);
        const row = tri[y * tw * 4 ..];
        row[x * 4 ..][0..4].* = .{ a[0], a[1], a[2], 255 };
        row[(w + x) * 4 ..][0..4].* = .{ b[0], b[1], b[2], 255 };
        // 差异图：不同的像素标红（我们这边更深：多画了或偏深）/ 标蓝（对面更深：我们缺了或偏浅），其余是对面的淡灰底
        const d: [4]u8 = if (worst > tolerance) blk: {
            differing += 1;
            counts[(y / cell) * cols + x / cell] += 1;
            break :blk if (luma(a) < luma(b)) .{ 230, 30, 30, 255 } else .{ 30, 90, 230, 255 };
        } else blk: {
            const g: u8 = @intCast(215 + @as(u32, luma(b)) * 40 / 255);
            break :blk .{ g, g, g, 255 };
        };
        row[(2 * w + x) * 4 ..][0..4].* = d;
    };

    // 相连的差异格合成区域（四连通，栈式填充）
    var regions: std.ArrayList(Region) = .empty;
    errdefer regions.deinit(gpa);
    const seen = try gpa.alloc(bool, counts.len);
    defer gpa.free(seen);
    @memset(seen, false);
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(gpa);
    for (counts, 0..) |n, start| {
        if (n == 0 or seen[start]) continue;
        var r: struct { c0: u32, r0: u32, c1: u32, r1: u32, px: u64 } = .{ .c0 = cols, .r0 = rows, .c1 = 0, .r1 = 0, .px = 0 };
        try stack.append(gpa, @intCast(start));
        seen[start] = true;
        while (stack.pop()) |i| {
            const cx = i % cols;
            const cy = i / cols;
            r.c0 = @min(r.c0, cx);
            r.r0 = @min(r.r0, cy);
            r.c1 = @max(r.c1, cx);
            r.r1 = @max(r.r1, cy);
            r.px += counts[i];
            const near = [_]?u32{
                if (cx > 0) i - 1 else null,
                if (cx + 1 < cols) i + 1 else null,
                if (cy > 0) i - cols else null,
                if (cy + 1 < rows) i + cols else null,
            };
            for (near) |o| if (o) |j| if (counts[j] > 0 and !seen[j]) {
                seen[j] = true;
                try stack.append(gpa, j);
            };
        }
        const x0 = r.c0 * cell;
        const y0 = r.r0 * cell;
        try regions.append(gpa, .{ .x = x0, .y = y0, .w = @min((r.c1 + 1) * cell, w) - x0, .h = @min((r.r1 + 1) * cell, h) - y0, .pixels = r.px });
    }
    std.mem.sort(Region, regions.items, {}, struct {
        fn more(_: void, a: Region, b: Region) bool {
            return a.pixels > b.pixels;
        }
    }.more);
    return .{ .differing = differing, .total = @as(u64, w) * h, .regions = try regions.toOwnedSlice(gpa), .triptych = tri, .triptych_width = tw };
}

pub fn deinit(r: Result, gpa: std.mem.Allocator) void {
    gpa.free(r.regions);
    gpa.free(r.triptych);
}

fn luma(c: [4]u8) u8 {
    return @intCast((@as(u32, c[0]) * 299 + @as(u32, c[1]) * 587 + @as(u32, c[2]) * 114) / 1000);
}

test "逐像素比：容差以内算相同；相连的差异格合成一块、按像素数排序；三联图宽 3 倍" {
    const gpa = std.testing.allocator;
    const w = 8;
    const h = 4;
    var a: [w * h * 4]u8 = @splat(255);
    var b: [w * h * 4]u8 = @splat(255);
    // 容差以内：差 10
    b[0] = 245;
    // 左上一块 2×2 不同（我们更深），右下一个像素不同（对面更深）
    for ([_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |p| a[(p[1] * w + p[0]) * 4] = 0;
    b[((h - 1) * w + (w - 1)) * 4 + 1] = 0;
    const r = try compare(gpa, .{ .width = w, .height = h, .rgba = &a }, .{ .width = w, .height = h, .rgba = &b }, 32, 2);
    defer deinit(r, gpa);
    try std.testing.expectEqual(@as(u64, 5), r.differing);
    try std.testing.expectEqual(@as(usize, 2), r.regions.len);
    try std.testing.expectEqual(Region{ .x = 0, .y = 0, .w = 2, .h = 2, .pixels = 4 }, r.regions[0]);
    try std.testing.expectEqual(Region{ .x = 6, .y = 2, .w = 2, .h = 2, .pixels = 1 }, r.regions[1]);
    try std.testing.expectEqual(@as(u32, 24), r.triptych_width);
    // 差异图：左上是红（我们更深）
    try std.testing.expectEqual(@as(u8, 230), r.triptych[(2 * w) * 4]);
}
