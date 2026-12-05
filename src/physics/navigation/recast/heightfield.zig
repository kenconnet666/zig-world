//! Recast 的基础数据：建网格的参数、高度场（每格一串实心的竖直区间）、紧凑高度场（每格一串可走的空区间和四邻连接），
//! 以及按坡度标可走三角形、从高度场建紧凑高度场。
//! 移植自 recastnavigation 9f4ce64 Recast/Include/Recast.h、Recast/Source/Recast.cpp（zlib）。
//!
//! 和上游不同（自己定的）：分配器显式传；位域拆成普通字段（区间的高 13 位、区域 6 位、连接 24 位，取值范围不变）；
//! 没有 rcContext（出错走 Zig 的错误）。
const std = @import("std");
/// 向量（引擎的 `math.Vec3`）；顶点数组是 `[]f64`（每 3 个一组），用 `vert` 取
const math = @import("core").math;
const Vec3d = math.Vec3d;

/// 顶点数组里第 i 个顶点
pub fn vert(verts: []const f64, i: usize) Vec3d {
    return verts[i * 3 ..][0..3].*;
}
const Allocator = std.mem.Allocator;

pub const pi: f64 = 3.14159265;

/// 建导航网格的参数（上游 rcConfig；单位：vx 是格，wu 是世界单位）
pub const Config = struct {
    /// 场沿 x 的格数
    width: i32 = 0,
    /// 场沿 z 的格数
    height: i32 = 0,
    /// 瓦片在 xz 平面上的边长（格）
    tile_size: i32 = 0,
    /// 场四周不可走的边框宽度（格）
    border_size: i32 = 0,
    /// xz 平面上的格边长（wu）
    cs: f64 = 0,
    /// y 方向的格高（wu）
    ch: f64 = 0,
    bmin: Vec3d = .{ 0, 0, 0 },
    bmax: Vec3d = .{ 0, 0, 0 },
    /// 可走的最大坡度（度，0 ≤ 值 < 90）
    walkable_slope_angle: f64 = 0,
    /// 地面到「天花板」至少多高才算可走（格，≥ 3）
    walkable_height: i32 = 0,
    /// 能跨上去的最大台阶高（格）
    walkable_climb: i32 = 0,
    /// 可走区域离障碍物要收进去的距离（格）
    walkable_radius: i32 = 0,
    /// 网格边界上轮廓边的最大长度（格）
    max_edge_len: i32 = 0,
    /// 简化后的轮廓边离原始轮廓的最大偏差（格）
    max_simplification_error: f64 = 0,
    /// 孤岛区域至少多少格
    min_region_area: i32 = 0,
    /// 格数少于这个的区域尽量合并到大区域
    merge_region_area: i32 = 0,
    /// 轮廓转多边形时每个多边形最多几个顶点（≥ 3）
    max_verts_per_poly: i32 = 0,
    /// 细节网格的采样间距（只管高度；0 或 ≥ 0.9，wu）
    detail_sample_dist: f64 = 0,
    /// 细节网格离高度场数据的最大偏差（wu）
    detail_sample_max_error: f64 = 0,
};

/// 区间高度的位数和最大值
pub const span_height_bits = 13;
pub const span_max_height: i32 = (1 << span_height_bits) - 1;
/// 每个区间池的区间数
pub const spans_per_pool = 2048;

/// 高度场里的一个实心区间
pub const Span = struct {
    /// 下沿（含）
    smin: u16,
    /// 上沿（不含）
    smax: u16,
    /// 区域编号
    area: u8,
    /// 同一列里更高的下一个区间
    next: ?*Span,
};

/// 实心空间的高度场：每列一串按高度排好、互不重叠的区间（上游 rcHeightfield）
pub const Heightfield = struct {
    width: i32,
    height: i32,
    bmin: Vec3d,
    bmax: Vec3d,
    cs: f64,
    ch: f64,
    /// 每列第一个区间 [width * height]
    spans: []?*Span,
    /// 区间池（成块分配，用空闲链表复用）
    pools: std.ArrayList(*[spans_per_pool]Span) = .empty,
    freelist: ?*Span = null,

    /// 新的空高度场（上游 rcCreateHeightfield）
    pub fn init(gpa: Allocator, size_x: i32, size_z: i32, bmin: Vec3d, bmax: Vec3d, cs: f64, ch: f64) Allocator.Error!Heightfield {
        const spans = try gpa.alloc(?*Span, @intCast(size_x * size_z));
        @memset(spans, null);
        return .{ .width = size_x, .height = size_z, .bmin = bmin, .bmax = bmax, .cs = cs, .ch = ch, .spans = spans };
    }

    pub fn deinit(hf: *Heightfield, gpa: Allocator) void {
        gpa.free(hf.spans);
        for (hf.pools.items) |p| gpa.destroy(p);
        hf.pools.deinit(gpa);
        hf.* = undefined;
    }

    /// 取一个空闲区间；空闲链表用完（或只剩一个）时分配新的一池（上游 allocSpan）
    pub fn allocSpan(hf: *Heightfield, gpa: Allocator) Allocator.Error!*Span {
        if (hf.freelist == null or hf.freelist.?.next == null) {
            const pool = try gpa.create([spans_per_pool]Span);
            errdefer gpa.destroy(pool);
            try hf.pools.append(gpa, pool);
            // 新区间倒着挂到空闲链表前面
            var free_list = hf.freelist;
            var i: usize = spans_per_pool;
            while (i > 0) {
                i -= 1;
                pool[i].next = free_list;
                free_list = &pool[i];
            }
            hf.freelist = free_list;
        }
        const s = hf.freelist.?;
        hf.freelist = s.next;
        return s;
    }

    pub fn freeSpan(hf: *Heightfield, span: *Span) void {
        span.next = hf.freelist;
        hf.freelist = span;
    }

    /// 加一个区间，和重叠的区间合并；新上沿和旧上沿相差不超过 flag_merge_threshold 时区域取大的（上游 addSpan）
    pub fn addSpan(hf: *Heightfield, gpa: Allocator, x: i32, z: i32, smin: u16, smax: u16, area: u8, flag_merge_threshold: i32) Allocator.Error!void {
        const new = try hf.allocSpan(gpa);
        new.* = .{ .smin = smin, .smax = smax, .area = area, .next = null };
        const column: usize = @intCast(x + z * hf.width);
        var prev: ?*Span = null;
        var cur = hf.spans[column];
        while (cur) |c| {
            // 当前区间整个在新区间上面
            if (c.smin > new.smax) break;
            if (c.smax < new.smin) {
                // 整个在下面：继续
                prev = c;
                cur = c.next;
            } else {
                // 重叠：合并
                if (c.smin < new.smin) new.smin = c.smin;
                if (c.smax > new.smax) new.smax = c.smax;
                // 区域编号大的优先
                if (@abs(@as(i32, new.smax) - @as(i32, c.smax)) <= flag_merge_threshold) new.area = @max(new.area, c.area);
                const next = c.next;
                hf.freeSpan(c);
                if (prev) |p| p.next = next else hf.spans[column] = next;
                cur = next;
            }
        }
        if (prev) |p| {
            new.next = p.next;
            p.next = new;
        } else {
            new.next = hf.spans[column];
            hf.spans[column] = new;
        }
    }

    /// 可走（区域不是空）的区间数（上游 rcGetHeightFieldSpanCount）
    pub fn spanCount(hf: *const Heightfield) usize {
        var n: usize = 0;
        for (hf.spans) |first| {
            var s = first;
            while (s) |sp| : (s = sp.next) {
                if (sp.area != null_area) n += 1;
            }
        }
        return n;
    }
};

/// 紧凑高度场的一格：第一个区间的序号和个数（上游 rcCompactCell，序号 24 位）
pub const CompactCell = struct {
    index: u32 = 0,
    count: u8 = 0,
};

/// 紧凑高度场里的一个空区间（上游 rcCompactSpan）
pub const CompactSpan = struct {
    /// 下沿（从高度场底部量）
    y: u16 = 0,
    /// 所在区域，0 是不在区域里
    reg: u16 = 0,
    /// 四个方向的邻接（每个方向 6 位：邻格里第几个区间，not_connected 是没有）
    con: u32 = 0,
    /// 高度（从 y 量）
    h: u8 = 0,
};

/// 空区间的高度场（上游 rcCompactHeightfield）
pub const CompactHeightfield = struct {
    width: i32,
    height: i32,
    span_count: i32,
    walkable_height: i32,
    walkable_climb: i32,
    border_size: i32 = 0,
    /// 所有区间里最大的距离场值
    max_distance: u16 = 0,
    /// 最大的区域编号
    max_regions: u16 = 0,
    bmin: Vec3d,
    bmax: Vec3d,
    cs: f64,
    ch: f64,
    cells: []CompactCell,
    spans: []CompactSpan,
    /// 到边界的距离（建距离场后才有）
    dist: []u16 = &.{},
    areas: []u8,

    /// 格 (x, z) 里的区间 s 在 dir 方向上的邻居序号（调用前先确认 getCon(s, dir) 不是 not_connected）
    pub fn neighbor(chf: *const CompactHeightfield, x: i32, z: i32, s: CompactSpan, dir: u2) usize {
        const nx = x + dirOffsetX(dir);
        const nz = z + dirOffsetZ(dir);
        return @as(usize, chf.cells[@intCast(nx + nz * chf.width)].index) + @as(usize, @intCast(getCon(s, dir)));
    }

    pub fn deinit(chf: *CompactHeightfield, gpa: Allocator) void {
        gpa.free(chf.cells);
        gpa.free(chf.spans);
        gpa.free(chf.dist);
        gpa.free(chf.areas);
        chf.* = undefined;
    }

    /// 从实心高度场建（上游 rcBuildCompactHeightfield）：每个可走区间的上沿到上面区间的下沿是一个空区间，
    /// 和四邻里够高、台阶不超过 walkable_climb 的空区间连起来
    pub fn build(gpa: Allocator, walkable_height: i32, walkable_climb: i32, hf: *const Heightfield) Allocator.Error!CompactHeightfield {
        const x_size = hf.width;
        const z_size = hf.height;
        const span_count = hf.spanCount();
        const cells = try gpa.alloc(CompactCell, @intCast(x_size * z_size));
        errdefer gpa.free(cells);
        @memset(cells, .{});
        const spans = try gpa.alloc(CompactSpan, span_count);
        errdefer gpa.free(spans);
        @memset(spans, .{});
        const areas = try gpa.alloc(u8, span_count);
        errdefer gpa.free(areas);
        @memset(areas, null_area);
        var chf: CompactHeightfield = .{
            .width = x_size,
            .height = z_size,
            .span_count = @intCast(span_count),
            .walkable_height = walkable_height,
            .walkable_climb = walkable_climb,
            .bmin = hf.bmin,
            .bmax = hf.bmax,
            .cs = hf.cs,
            .ch = hf.ch,
            .cells = cells,
            .spans = spans,
            .areas = areas,
        };
        chf.bmax[1] += @as(f64, @floatFromInt(walkable_height)) * hf.ch;

        const max_height = 0xffff;
        var cur: u32 = 0;
        for (hf.spans, cells) |first, *cell| {
            if (first == null) continue;
            cell.index = cur;
            cell.count = 0;
            var s = first;
            while (s) |sp| : (s = sp.next) {
                if (sp.area == null_area) continue;
                const bot: i32 = sp.smax;
                const top: i32 = if (sp.next) |n| n.smin else max_height;
                spans[cur].y = @intCast(std.math.clamp(bot, 0, 0xffff));
                spans[cur].h = @intCast(std.math.clamp(top - bot, 0, 0xff));
                areas[cur] = sp.area;
                cur += 1;
                cell.count +%= 1;
            }
        }

        // 四邻连接
        const max_layers = not_connected - 1;
        var z: i32 = 0;
        while (z < z_size) : (z += 1) {
            var x: i32 = 0;
            while (x < x_size) : (x += 1) {
                const cell = cells[@intCast(x + z * x_size)];
                for (cell.index..cell.index + cell.count) |i| {
                    const s = &spans[i];
                    for (0..4) |d| {
                        const dir: u2 = @intCast(d);
                        setCon(s, dir, not_connected);
                        const nx = x + dirOffsetX(dir);
                        const nz = z + dirOffsetZ(dir);
                        if (nx < 0 or nz < 0 or nx >= x_size or nz >= z_size) continue;
                        const ncell = cells[@intCast(nx + nz * x_size)];
                        for (ncell.index..ncell.index + ncell.count) |k| {
                            const ns = spans[k];
                            const bot = @max(s.y, ns.y);
                            const top = @min(@as(i32, s.y) + s.h, @as(i32, ns.y) + ns.h);
                            // 中间够高、台阶不太高
                            if (top - bot >= walkable_height and @abs(@as(i32, ns.y) - @as(i32, s.y)) <= walkable_climb) {
                                const layer: i32 = @intCast(k - ncell.index);
                                if (layer > max_layers) continue; // 层太多（上游只记日志）
                                setCon(s, dir, layer);
                                break;
                            }
                        }
                    }
                }
            }
        }
        return chf;
    }
};

/// 区域编号的最高位：边框区域（不可走）
pub const border_reg: u16 = 0x8000;
/// 多边形跨了好几个区域
pub const multiple_regs: u16 = 0;
/// 轮廓顶点在瓦片边上（之后去掉，让瓦片的边对得上）
pub const border_vertex: i32 = 0x10000;
/// 轮廓顶点在区域的边上
pub const area_border: i32 = 0x20000;
/// 建轮廓的标志：给不可走的边 / 区域之间的边加点
pub const contour_tess_wall_edges = 0x01;
pub const contour_tess_area_edges = 0x02;
/// 从轮廓顶点的区域字段里取区域编号
pub const contour_reg_mask: i32 = 0xffff;
/// 网格里无效的序号
pub const mesh_null_idx: u16 = 0xffff;
/// 空区域（不可走）
pub const null_area: u8 = 0;
/// 默认的可走区域（也是最大的区域编号）
pub const walkable_area: u8 = 63;
/// 这个方向没有邻居
pub const not_connected: i32 = 0x3f;

pub fn setCon(s: *CompactSpan, dir: u2, i: i32) void {
    const shift: u5 = @as(u5, dir) * 6;
    s.con = (s.con & ~(@as(u32, 0x3f) << shift)) | ((@as(u32, @bitCast(i)) & 0x3f) << shift);
}

pub fn getCon(s: CompactSpan, dir: u2) i32 {
    const shift: u5 = @as(u5, dir) * 6;
    return @intCast((s.con >> shift) & 0x3f);
}

/// 方向 0..3 的 x 偏移：-1 0 1 0
pub fn dirOffsetX(dir: u2) i32 {
    return ([4]i32{ -1, 0, 1, 0 })[dir];
}

/// 方向 0..3 的 z 偏移：0 1 0 -1（上游 rcGetDirOffsetY）
pub fn dirOffsetZ(dir: u2) i32 {
    return ([4]i32{ 0, 1, 0, -1 })[dir];
}

/// 偏移对应的方向（x、z 一个是 0；上游 rcGetDirForOffset）
pub fn dirForOffset(ox: i32, oz: i32) i32 {
    return ([5]i32{ 3, 0, -1, 2, 1 })[@intCast(((oz + 1) << 1) + ox)];
}

/// 顶点的包围盒（上游 rcCalcBounds）
pub fn calcBounds(verts: []const f64) struct { bmin: Vec3d, bmax: Vec3d } {
    var bmin: Vec3d = verts[0..3].*;
    var bmax: Vec3d = verts[0..3].*;
    var i: usize = 3;
    while (i < verts.len) : (i += 3) {
        inline for (0..3) |k| {
            bmin[k] = @min(bmin[k], verts[i + k]);
            bmax[k] = @max(bmax[k], verts[i + k]);
        }
    }
    return .{ .bmin = bmin, .bmax = bmax };
}

/// 包围盒按格边长分成多少格（上游 rcCalcGridSize）
pub fn calcGridSize(bmin: Vec3d, bmax: Vec3d, cs: f64) struct { x: i32, z: i32 } {
    return .{ .x = @intFromFloat((bmax[0] - bmin[0]) / cs + 0.5), .z = @intFromFloat((bmax[2] - bmin[2]) / cs + 0.5) };
}

fn triNormal(v0: Vec3d, v1: Vec3d, v2: Vec3d) Vec3d {
    const e0 = v1 - v0;
    const e1 = v2 - v0;
    var n = Vec3d{ e0[1] * e1[2] - e0[2] * e1[1], e0[2] * e1[0] - e0[0] * e1[2], e0[0] * e1[1] - e0[1] * e1[0] };
    const d = 1.0 / @sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
    n[0] *= d;
    n[1] *= d;
    n[2] *= d;
    return n;
}

/// 坡度小于 walkable_slope_angle 的三角形标成 walkable_area，其余不动（上游 rcMarkWalkableTriangles）
pub fn markWalkableTriangles(walkable_slope_angle: f64, verts: []const f64, tris: []const i32, areas: []u8) void {
    const thr = @cos(walkable_slope_angle / 180.0 * pi);
    for (areas, 0..) |*a, i| {
        const t = tris[3 * i ..][0..3];
        const n = triNormal(vert(verts, @intCast(t[0])), vert(verts, @intCast(t[1])), vert(verts, @intCast(t[2])));
        if (n[1] > thr) a.* = walkable_area;
    }
}

/// 坡度不小于 walkable_slope_angle 的三角形标成 null_area，其余不动（上游 rcClearUnwalkableTriangles）
pub fn clearUnwalkableTriangles(walkable_slope_angle: f64, verts: []const f64, tris: []const i32, areas: []u8) void {
    const thr = @cos(walkable_slope_angle / 180.0 * pi);
    for (areas, 0..) |*a, i| {
        const t = tris[3 * i ..][0..3];
        const n = triNormal(vert(verts, @intCast(t[0])), vert(verts, @intCast(t[1])), vert(verts, @intCast(t[2])));
        if (n[1] <= thr) a.* = null_area;
    }
}

const testing = std.testing;

test "高度场：加区间合并、紧凑高度场的连接" {
    const gpa = testing.allocator;
    var hf: Heightfield = try .init(gpa, 2, 1, .{ 0, 0, 0 }, .{ 2, 10, 1 }, 1, 0.5);
    defer hf.deinit(gpa);
    try hf.addSpan(gpa, 0, 0, 0, 2, walkable_area, 1);
    try hf.addSpan(gpa, 0, 0, 5, 8, walkable_area, 1);
    try hf.addSpan(gpa, 0, 0, 1, 6, null_area, 1); // 和两个都重叠：合成一个 0..8
    try hf.addSpan(gpa, 1, 0, 0, 7, walkable_area, 1);
    try testing.expectEqual(@as(usize, 2), hf.spanCount());
    const s = hf.spans[0].?;
    try testing.expectEqual(@as(u16, 0), s.smin);
    try testing.expectEqual(@as(u16, 8), s.smax);
    try testing.expectEqual(walkable_area, s.area);
    try testing.expect(s.next == null);
    var chf: CompactHeightfield = try .build(gpa, 3, 2, &hf);
    defer chf.deinit(gpa);
    try testing.expectEqual(@as(i32, 2), chf.span_count);
    // 两格相邻、台阶 1：连上
    try testing.expectEqual(@as(i32, 0), getCon(chf.spans[0], 2));
    try testing.expectEqual(@as(i32, 0), getCon(chf.spans[1], 0));
    try testing.expectEqual(not_connected, getCon(chf.spans[0], 0));
}
