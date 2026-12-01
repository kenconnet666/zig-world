//! TileCache 的层数据：一个瓦片的一层（Recast 高度场分层的结果）存成「头 + 压缩的高度 / 区域类型 / 连接」，
//! 建瓦片时解压、把障碍物（圆柱、盒子、绕 y 转的盒子）盖到的格子标成不可走。
//! 移植自 recastnavigation 9f4ce64 DetourTileCache/Include/DetourTileCacheBuilder.h、
//! Source/DetourTileCacheBuilder.cpp 的 dtBuildTileCacheLayer、dtDecompressTileCacheLayer、dtMark*Area（zlib）。
//!
//! 压缩器是调用方给的任何有 `maxCompressedSize(n) usize`、`compress(src, dst) usize`、`decompress(src, dst) !usize`
//! 的对象（编译期鸭子类型；上游是虚类 dtTileCacheCompressor），`fastlz.Compressor` 是默认的。
const std = @import("std");
const Real = @import("../real.zig").Real;
const V3 = @import("../real.zig").V3;
const Allocator = std.mem.Allocator;

pub const magic: i32 = ('D' << 24) | ('T' << 16) | ('L' << 8) | 'R';
/// 2：头里的包围盒改成 f64（上游是 1，f32）
pub const version: i32 = 2;
pub const null_area: u8 = 0;
pub const walkable_area: u8 = 63;

pub const Error = Allocator.Error || error{ WrongMagic, WrongVersion, Corrupt };

/// 层的头（和上游 dtTileCacheLayerHeader 同样的内存布局，压缩数据的开头就是它）
pub const LayerHeader = extern struct {
    magic: i32 = magic,
    version: i32 = version,
    tx: i32,
    ty: i32,
    tlayer: i32,
    bmin: [3]Real,
    bmax: [3]Real,
    /// 高度范围（体素）
    hmin: u16,
    hmax: u16,
    width: u8,
    height: u8,
    /// 可用的子区域（格）
    minx: u8,
    maxx: u8,
    miny: u8,
    maxy: u8,
};

/// 压缩数据里头占的字节（按 8 对齐）
pub const header_size = std.mem.alignForward(usize, @sizeOf(LayerHeader), 8);
/// 头里字段占的字节（后面是填充，写数据时填 0；值拷贝不保证填充的内容）
const header_field_bytes = @offsetOf(LayerHeader, "maxy") + 1;

/// 建压缩的层数据：头 + 压缩的（高度、区域类型、连接）。返回的数据归调用方
pub fn buildCompressed(gpa: Allocator, comp: anytype, header: LayerHeader, heights: []const u8, areas: []const u8, cons: []const u8) Allocator.Error![]align(8) u8 {
    const grid = @as(usize, header.width) * header.height;
    const buffer = try gpa.alloc(u8, grid * 3);
    defer gpa.free(buffer);
    @memcpy(buffer[0..grid], heights[0..grid]);
    @memcpy(buffer[grid..][0..grid], areas[0..grid]);
    @memcpy(buffer[grid * 2 ..][0..grid], cons[0..grid]);
    const tmp = try gpa.alloc(u8, comp.maxCompressedSize(grid * 3));
    defer gpa.free(tmp);
    const n = comp.compress(buffer, tmp);
    const data = try gpa.alignedAlloc(u8, .@"8", header_size + n);
    @memset(data[0..header_size], 0);
    @memcpy(data[0..header_field_bytes], std.mem.asBytes(&header)[0..header_field_bytes]);
    @memcpy(data[header_size..], tmp[0..n]);
    return data;
}

/// 压缩数据的头（安全：数据按 8 对齐，开头是 extern 的头）
pub fn headerOf(data: []align(8) const u8) *const LayerHeader {
    return @ptrCast(data.ptr);
}

/// 解压后的层（上游 dtTileCacheLayer）：四张 width × height 的格子表在一块内存里
pub const Layer = struct {
    header: LayerHeader,
    /// 每格高度（相对 hmin）
    heights: []u8,
    areas: []u8,
    /// 低 4 位连接、高 4 位瓦片边上的门口
    cons: []u8,
    /// 区域（buildRegions 填，0xff 是没有）
    regs: []u8,
    reg_count: u8 = 0,

    /// 解压
    pub fn decompress(gpa: Allocator, comp: anytype, data: []align(8) const u8) Error!Layer {
        if (data.len < header_size) return error.Corrupt;
        const header = headerOf(data).*;
        if (header.magic != magic) return error.WrongMagic;
        if (header.version != version) return error.WrongVersion;
        const grid = @as(usize, header.width) * header.height;
        const grids = try gpa.alloc(u8, grid * 4);
        errdefer gpa.free(grids);
        @memset(grids, 0);
        _ = comp.decompress(data[header_size..], grids[0 .. grid * 3]) catch return error.Corrupt;
        return .{ .header = header, .heights = grids[0..grid], .areas = grids[grid..][0..grid], .cons = grids[grid * 2 ..][0..grid], .regs = grids[grid * 3 ..][0..grid] };
    }

    pub fn deinit(l: *Layer, gpa: Allocator) void {
        gpa.free(l.heights.ptr[0 .. l.heights.len * 4]);
        l.* = undefined;
    }

    fn markRange(l: *Layer, minx_in: i32, maxx_in: i32, minz_in: i32, maxz_in: i32) ?[4]usize {
        const w: i32 = l.header.width;
        const h: i32 = l.header.height;
        if (maxx_in < 0 or minx_in >= w or maxz_in < 0 or minz_in >= h) return null;
        return .{ @intCast(@max(minx_in, 0)), @intCast(@min(maxx_in, w - 1)), @intCast(@max(minz_in, 0)), @intCast(@min(maxz_in, h - 1)) };
    }

    /// 圆柱盖到的格子标成 area（上游 dtMarkCylinderArea）
    pub fn markCylinder(l: *Layer, orig: V3, cs: Real, ch: Real, pos: V3, radius: Real, height: Real, area: u8) void {
        const bmin: V3 = .{ pos[0] - radius, pos[1], pos[2] - radius };
        const bmax: V3 = .{ pos[0] + radius, pos[1] + height, pos[2] + radius };
        const r2 = sqr(radius / cs + 0.5);
        const w: usize = l.header.width;
        const ics = 1.0 / cs;
        const ich = 1.0 / ch;
        const px = (pos[0] - orig[0]) * ics;
        const pz = (pos[2] - orig[2]) * ics;
        const miny = floorI((bmin[1] - orig[1]) * ich);
        const maxy = floorI((bmax[1] - orig[1]) * ich);
        const r = l.markRange(floorI((bmin[0] - orig[0]) * ics), floorI((bmax[0] - orig[0]) * ics), floorI((bmin[2] - orig[2]) * ics), floorI((bmax[2] - orig[2]) * ics)) orelse return;
        for (r[2]..r[3] + 1) |z| {
            for (r[0]..r[1] + 1) |x| {
                const dx = (@as(Real, @floatFromInt(x)) + 0.5) - px;
                const dz = (@as(Real, @floatFromInt(z)) + 0.5) - pz;
                if (dx * dx + dz * dz > r2) continue;
                const y: i32 = l.heights[x + z * w];
                if (y < miny or y > maxy) continue;
                l.areas[x + z * w] = area;
            }
        }
    }

    /// 轴对齐的盒子（上游 dtMarkBoxArea 的 bmin / bmax 版）
    pub fn markBox(l: *Layer, orig: V3, cs: Real, ch: Real, bmin: V3, bmax: V3, area: u8) void {
        const w: usize = l.header.width;
        const ics = 1.0 / cs;
        const ich = 1.0 / ch;
        const miny = floorI((bmin[1] - orig[1]) * ich);
        const maxy = floorI((bmax[1] - orig[1]) * ich);
        const r = l.markRange(floorI((bmin[0] - orig[0]) * ics), floorI((bmax[0] - orig[0]) * ics), floorI((bmin[2] - orig[2]) * ics), floorI((bmax[2] - orig[2]) * ics)) orelse return;
        for (r[2]..r[3] + 1) |z| {
            for (r[0]..r[1] + 1) |x| {
                const y: i32 = l.heights[x + z * w];
                if (y < miny or y > maxy) continue;
                l.areas[x + z * w] = area;
            }
        }
    }

    /// 绕 y 转的盒子；rot_aux 见 orientedBoxRotAux（上游 dtMarkBoxArea 的 center / halfExtents 版）
    pub fn markOrientedBox(l: *Layer, orig: V3, cs: Real, ch: Real, center: V3, half_extents: V3, rot_aux: [2]Real, area: u8) void {
        const w: usize = l.header.width;
        const ics = 1.0 / cs;
        const ich = 1.0 / ch;
        const cx = (center[0] - orig[0]) * ics;
        const cz = (center[2] - orig[2]) * ics;
        const maxr = 1.41 * @max(half_extents[0], half_extents[2]);
        const miny = floorI((center[1] - half_extents[1] - orig[1]) * ich);
        const maxy = floorI((center[1] + half_extents[1] - orig[1]) * ich);
        const r = l.markRange(floorI(cx - maxr * ics), floorI(cx + maxr * ics), floorI(cz - maxr * ics), floorI(cz + maxr * ics)) orelse return;
        const xhalf = half_extents[0] * ics + 0.5;
        const zhalf = half_extents[2] * ics + 0.5;
        for (r[2]..r[3] + 1) |z| {
            for (r[0]..r[1] + 1) |x| {
                const x2 = 2.0 * (@as(Real, @floatFromInt(x)) - cx);
                const z2 = 2.0 * (@as(Real, @floatFromInt(z)) - cz);
                const xrot = rot_aux[1] * x2 + rot_aux[0] * z2;
                if (xrot > xhalf or xrot < -xhalf) continue;
                const zrot = rot_aux[1] * z2 - rot_aux[0] * x2;
                if (zrot > zhalf or zrot < -zhalf) continue;
                const y: i32 = l.heights[x + z * w];
                if (y < miny or y > maxy) continue;
                l.areas[x + z * w] = area;
            }
        }
    }
};

/// 绕 y 转 y_radians 的盒子在 markOrientedBox 里用的两个数：{ cos(a/2)·sin(−a/2), cos²(a/2) − 0.5 }
pub fn orientedBoxRotAux(y_radians: Real) [2]Real {
    const coshalf = @cos(0.5 * y_radians);
    const sinhalf = @sin(-0.5 * y_radians);
    return .{ coshalf * sinhalf, coshalf * coshalf - 0.5 };
}

fn sqr(x: Real) Real {
    return x * x;
}

fn floorI(x: Real) i32 {
    return @intFromFloat(@floor(x));
}

test "层数据：压缩后解压原样回来；圆柱 / 盒子 / 转过的盒子只标盖到、高度在范围里的格子" {
    const gpa = std.testing.allocator;
    const fastlz = @import("fastlz.zig");
    const w = 16;
    var heights: [w * w]u8 = @splat(10);
    heights[0] = 200; // 太高，不该被标
    const areas: [w * w]u8 = @splat(walkable_area);
    var cons: [w * w]u8 = undefined;
    for (&cons, 0..) |*c, i| c.* = @truncate(i);
    const header: LayerHeader = .{ .tx = 1, .ty = 2, .tlayer = 0, .bmin = .{ 0, 0, 0 }, .bmax = .{ 16, 10, 16 }, .hmin = 0, .hmax = 200, .width = w, .height = w, .minx = 0, .maxx = w - 1, .miny = 0, .maxy = w - 1 };
    const data = try buildCompressed(gpa, fastlz.Compressor{}, header, &heights, &areas, &cons);
    defer gpa.free(data);
    try std.testing.expect(data.len < header_size + w * w * 3);
    var layer = try Layer.decompress(gpa, fastlz.Compressor{}, data);
    defer layer.deinit(gpa);
    try std.testing.expectEqual(@as(i32, 2), layer.header.ty);
    try std.testing.expectEqualSlices(u8, &heights, layer.heights);
    try std.testing.expectEqualSlices(u8, &cons, layer.cons);
    // 格 1、高 1：高度 10 格子在 y 9..12 之间
    layer.markCylinder(.{ 0, 0, 0 }, 1, 1, .{ 8, 9, 8 }, 2, 3, 0);
    try std.testing.expectEqual(null_area, layer.areas[8 + 8 * w]);
    try std.testing.expectEqual(walkable_area, layer.areas[1 + 1 * w]);
    layer.markBox(.{ 0, 0, 0 }, 1, 1, .{ -1, 0, -1 }, .{ 1.5, 20, 1.5 }, 0);
    try std.testing.expectEqual(walkable_area, layer.areas[0]); // 高度 200 不在范围里
    try std.testing.expectEqual(null_area, layer.areas[1 + 1 * w]);
    // 转 45° 的盒子：中心标了，盒子角上（轴对齐时在里面）的没标
    layer.markOrientedBox(.{ 0, 0, 0 }, 1, 1, .{ 12, 10, 3 }, .{ 2, 2, 2 }, orientedBoxRotAux(std.math.pi / 4.0), 0);
    try std.testing.expectEqual(null_area, layer.areas[12 + 3 * w]);
    try std.testing.expectEqual(walkable_area, layer.areas[14 + 5 * w]);
    try std.testing.expectError(error.Corrupt, Layer.decompress(gpa, fastlz.Compressor{}, data[0..4]));
}
