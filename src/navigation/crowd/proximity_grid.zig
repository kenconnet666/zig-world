//! 邻近格：角色按 xz 包围盒散列进格子，查一个范围里有哪些角色（上游 dtProximityGrid）。每帧清空重建。
//! 移植自 recastnavigation 9f4ce64 DetourCrowd/Include/DetourProximityGrid.h、Source/DetourProximityGrid.cpp（zlib）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const common = @import("../detour/common.zig");
const Allocator = std.mem.Allocator;

const Item = struct { id: u16, x: i16, y: i16, next: u16 };

pub const ProximityGrid = struct {
    cell_size: Real,
    inv_cell_size: Real,
    pool: []Item,
    pool_head: usize = 0,
    buckets: []u16,
    /// 用到的格子范围 [minx, miny, maxx, maxy]
    bounds: [4]i32 = undefined,

    /// pool_size：最多几个（角色, 格子）对
    pub fn init(gpa: Allocator, pool_size: usize, cell_size: Real) Allocator.Error!ProximityGrid {
        std.debug.assert(pool_size > 0 and cell_size > 0);
        const buckets = try gpa.alloc(u16, common.nextPow2(@intCast(pool_size)));
        errdefer gpa.free(buckets);
        var g: ProximityGrid = .{ .cell_size = cell_size, .inv_cell_size = 1.0 / cell_size, .pool = try gpa.alloc(Item, pool_size), .buckets = buckets };
        g.clear();
        return g;
    }

    pub fn deinit(g: *ProximityGrid, gpa: Allocator) void {
        gpa.free(g.buckets);
        gpa.free(g.pool);
        g.* = undefined;
    }

    pub fn clear(g: *ProximityGrid) void {
        @memset(g.buckets, 0xffff);
        g.pool_head = 0;
        g.bounds = .{ 0xffff, 0xffff, -0xffff, -0xffff };
    }

    fn hashPos2(x: i32, y: i32, n: usize) usize {
        const h = (x *% 73856093) ^ (y *% 19349663);
        return @as(u32, @bitCast(h)) & (n - 1);
    }

    fn cell(g: *const ProximityGrid, v: Real) i32 {
        return @intFromFloat(@floor(v * g.inv_cell_size));
    }

    /// 角色 id 放进它包围盒盖到的格子（池满了就不放）
    pub fn addItem(g: *ProximityGrid, id: u16, minx: Real, miny: Real, maxx: Real, maxy: Real) void {
        const iminx = g.cell(minx);
        const iminy = g.cell(miny);
        const imaxx = g.cell(maxx);
        const imaxy = g.cell(maxy);
        g.bounds = .{ @min(g.bounds[0], iminx), @min(g.bounds[1], iminy), @max(g.bounds[2], imaxx), @max(g.bounds[3], imaxy) };
        var y = iminy;
        while (y <= imaxy) : (y += 1) {
            var x = iminx;
            while (x <= imaxx) : (x += 1) {
                if (g.pool_head >= g.pool.len) continue;
                const h = hashPos2(x, y, g.buckets.len);
                const idx: u16 = @intCast(g.pool_head);
                g.pool_head += 1;
                g.pool[idx] = .{ .x = @truncate(x), .y = @truncate(y), .id = id, .next = g.buckets[h] };
                g.buckets[h] = idx;
            }
        }
    }

    /// 范围里的角色（不重复，最多 ids.len 个）
    pub fn queryItems(g: *const ProximityGrid, minx: Real, miny: Real, maxx: Real, maxy: Real, ids: []u16) usize {
        const iminx = g.cell(minx);
        const iminy = g.cell(miny);
        const imaxx = g.cell(maxx);
        const imaxy = g.cell(maxy);
        var n: usize = 0;
        var y = iminy;
        while (y <= imaxy) : (y += 1) {
            var x = iminx;
            while (x <= imaxx) : (x += 1) {
                var idx = g.buckets[hashPos2(x, y, g.buckets.len)];
                while (idx != 0xffff) : (idx = g.pool[idx].next) {
                    const item = g.pool[idx];
                    if (item.x != x or item.y != y) continue;
                    if (std.mem.indexOfScalar(u16, ids[0..n], item.id) != null) continue;
                    if (n >= ids.len) return n;
                    ids[n] = item.id;
                    n += 1;
                }
            }
        }
        return n;
    }

    pub fn itemCountAt(g: *const ProximityGrid, x: i32, y: i32) usize {
        var n: usize = 0;
        var idx = g.buckets[hashPos2(x, y, g.buckets.len)];
        while (idx != 0xffff) : (idx = g.pool[idx].next) {
            if (g.pool[idx].x == x and g.pool[idx].y == y) n += 1;
        }
        return n;
    }
};

test "邻近格：范围里的角色不重复、范围外的不在" {
    const gpa = std.testing.allocator;
    var g = try ProximityGrid.init(gpa, 64, 1.0);
    defer g.deinit(gpa);
    g.addItem(1, 0.1, 0.1, 1.9, 1.9); // 盖 4 格
    g.addItem(2, 5, 5, 5.5, 5.5);
    var ids: [8]u16 = undefined;
    const n = g.queryItems(0, 0, 2, 2, &ids);
    try std.testing.expectEqualSlices(u16, &.{1}, ids[0..n]);
    try std.testing.expectEqual(@as(usize, 1), g.itemCountAt(1, 1));
    try std.testing.expectEqual(@as(usize, 2), g.queryItems(-10, -10, 10, 10, &ids));
}
