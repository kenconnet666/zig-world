//! 瓦片缓存：存每个瓦片每一层的压缩层数据，加 / 去障碍物（圆柱、盒子、绕 y 转的盒子）后只重建受影响的瓦片
//!（解压、盖障碍、分区、轮廓、多边形网格、建 Detour 瓦片换进导航网格）。障碍的增删先排队，`update` 每次处理队列、
//! 重建一个瓦片，直到返回 true（全部做完）。
//! 移植自 recastnavigation 9f4ce64 DetourTileCache/Include/DetourTileCache.h、Source/DetourTileCache.cpp（zlib）。
//!
//! 和上游不同（自己定的）：
//! - 压缩器和建瓦片前的回调（上游虚类 dtTileCacheCompressor、dtTileCacheMeshProcess）是编译期类型参数；
//!   临时内存用自带的 arena，每建一个瓦片重置一次（上游要调用方给 dtTileCacheAlloc，示例里是定长的线性分配器）。
//! - 失败走 Zig 错误；障碍是带标签的联合。
//! - `buildNavMeshTile` 的瓦片序号检查用 `>=`（上游 `>`，序号等于 maxTiles 时越界读）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const common = @import("../detour/common.zig");
const nm = @import("../detour/nav_mesh.zig");
const builder = @import("../detour/builder.zig");
const layer_mod = @import("layer.zig");
const layer_mesh = @import("layer_mesh.zig");
const math = @import("core").math;
const Vec3d = math.Vec3d;
const LayerHeader = layer_mod.LayerHeader;
const Layer = layer_mod.Layer;

pub const TileRef = u32;
pub const ObstacleRef = u32;

/// 一个障碍最多影响几个瓦片
pub const max_touched_tiles = 8;
const max_requests = 64;
const max_update = 64;

pub const Error = Allocator.Error || nm.Error || layer_mod.Error || layer_mesh.Error || error{ TileExists, TooManyTiles, TooManyObstacles, TooManyRequests };

pub const Params = struct {
    orig: Vec3d,
    cs: f64,
    ch: f64,
    /// 一个瓦片多少格
    width: i32,
    height: i32,
    walkable_height: f64,
    walkable_radius: f64,
    walkable_climb: f64,
    max_simplification_error: f64,
    max_tiles: usize,
    max_obstacles: usize,
};

pub const CompressedTile = struct {
    /// 改动计数，编号里带着它（旧编号就失效了）
    salt: u32 = 1,
    /// 压缩数据（开头是层的头）；空的是没用的槽
    data: []align(8) u8 = &.{},
    owns_data: bool = false,
    next: ?*CompressedTile = null,

    pub fn header(t: *const CompressedTile) ?*const LayerHeader {
        return if (t.data.len == 0) null else layer_mod.headerOf(t.data);
    }
};

pub const ObstacleState = enum(u8) { empty, processing, processed, removing };

pub const Shape = union(enum) {
    cylinder: struct { pos: Vec3d, radius: f64, height: f64 },
    box: struct { bmin: Vec3d, bmax: Vec3d },
    /// 绕 y 转的盒子；rot_aux 见 layer.orientedBoxRotAux
    oriented_box: struct { center: Vec3d, half_extents: Vec3d, rot_aux: [2]f64 },

    /// 包围盒（转过的盒子按外接圆算）
    pub fn bounds(s: Shape) [2]Vec3d {
        return switch (s) {
            .cylinder => |c| .{ .{ c.pos[0] - c.radius, c.pos[1], c.pos[2] - c.radius }, .{ c.pos[0] + c.radius, c.pos[1] + c.height, c.pos[2] + c.radius } },
            .box => |b| .{ b.bmin, b.bmax },
            .oriented_box => |b| blk: {
                const maxr = 1.41 * @max(b.half_extents[0], b.half_extents[2]);
                break :blk .{
                    .{ b.center[0] - maxr, b.center[1] - b.half_extents[1], b.center[2] - maxr },
                    .{ b.center[0] + maxr, b.center[1] + b.half_extents[1], b.center[2] + maxr },
                };
            },
        };
    }
};

pub const Obstacle = struct {
    shape: Shape = .{ .box = .{ .bmin = .{ 0, 0, 0 }, .bmax = .{ 0, 0, 0 } } },
    touched: [max_touched_tiles]TileRef = @splat(0),
    pending: [max_touched_tiles]TileRef = @splat(0),
    salt: u16 = 1,
    state: ObstacleState = .empty,
    ntouched: u8 = 0,
    npending: u8 = 0,
    next: ?*Obstacle = null,
};

const Request = struct { action: enum { add, remove }, ref: ObstacleRef };

/// 不改任何东西的建瓦片回调
pub const NoProcess = struct {
    pub fn process(_: *NoProcess, _: *builder.CreateParams, _: []u8, _: []u16) void {}
};

fn contains(a: []const TileRef, v: TileRef) bool {
    return std.mem.findScalar(TileRef, a, v) != null;
}

fn tileHash(x: i32, y: i32, mask: usize) usize {
    const h1: u32 = 0x8da6b343; // 随便选的大素数
    const h2: u32 = 0xd8163841;
    const n = h1 *% @as(u32, @bitCast(x)) +% h2 *% @as(u32, @bitCast(y));
    return n & mask;
}

/// Compressor：见 layer.zig；MeshProcess：有 `process(*MeshProcess, *CreateParams, areas: []u8, flags: []u16)`，
/// 在建 Detour 瓦片前按区域填多边形标志、加离网连接（上游 dtTileCacheMeshProcess）
pub fn TileCache(comptime Compressor: type, comptime MeshProcess: type) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        params: Params,
        compressor: Compressor,
        mesh_process: MeshProcess,
        /// 按格子位置的哈希表（链表头）
        pos_lookup: []?*CompressedTile,
        tile_lut_mask: usize,
        tiles: []CompressedTile,
        next_free_tile: ?*CompressedTile,
        salt_bits: u5,
        tile_bits: u5,
        obstacles: []Obstacle,
        next_free_obstacle: ?*Obstacle,
        reqs: [max_requests]Request = undefined,
        nreqs: usize = 0,
        update_list: [max_update]TileRef = undefined,
        nupdate: usize = 0,
        /// 建瓦片的临时内存
        scratch: std.heap.ArenaAllocator,

        pub fn init(gpa: Allocator, params: Params, compressor: Compressor, mesh_process: MeshProcess) Error!Self {
            const obstacles = try gpa.alloc(Obstacle, params.max_obstacles);
            errdefer gpa.free(obstacles);
            @memset(obstacles, .{});
            var next_free_obstacle: ?*Obstacle = null;
            var i = obstacles.len;
            while (i > 0) {
                i -= 1;
                obstacles[i].next = next_free_obstacle;
                next_free_obstacle = &obstacles[i];
            }
            var lut_size: usize = common.nextPow2(@intCast(params.max_tiles / 4));
            if (lut_size == 0) lut_size = 1;
            const tiles = try gpa.alloc(CompressedTile, params.max_tiles);
            errdefer gpa.free(tiles);
            @memset(tiles, .{});
            const pos_lookup = try gpa.alloc(?*CompressedTile, lut_size);
            errdefer gpa.free(pos_lookup);
            @memset(pos_lookup, null);
            var next_free_tile: ?*CompressedTile = null;
            i = tiles.len;
            while (i > 0) {
                i -= 1;
                tiles[i].next = next_free_tile;
                next_free_tile = &tiles[i];
            }
            // 编号：低位是瓦片序号，其余是 salt（最多 31 位，免得掩码溢出）
            const tile_bits = common.ilog2(common.nextPow2(@intCast(params.max_tiles)));
            const salt_bits = @min(31, 32 - tile_bits);
            if (salt_bits < 10) return error.InvalidParam;
            return .{
                .gpa = gpa,
                .params = params,
                .compressor = compressor,
                .mesh_process = mesh_process,
                .pos_lookup = pos_lookup,
                .tile_lut_mask = lut_size - 1,
                .tiles = tiles,
                .next_free_tile = next_free_tile,
                .salt_bits = @intCast(salt_bits),
                .tile_bits = @intCast(tile_bits),
                .obstacles = obstacles,
                .next_free_obstacle = next_free_obstacle,
                .scratch = .init(gpa),
            };
        }

        pub fn deinit(c: *Self) void {
            for (c.tiles) |t| {
                if (t.owns_data) c.gpa.free(t.data);
            }
            c.gpa.free(c.obstacles);
            c.gpa.free(c.pos_lookup);
            c.gpa.free(c.tiles);
            c.scratch.deinit();
            c.* = undefined;
        }

        // ─── 编号 ───

        pub fn encodeTileId(c: *const Self, salt: u32, it: u32) TileRef {
            return (salt << c.tile_bits) | it;
        }

        pub fn decodeTileIdSalt(c: *const Self, ref: TileRef) u32 {
            const mask = (@as(u32, 1) << c.salt_bits) - 1;
            return (ref >> c.tile_bits) & mask;
        }

        pub fn decodeTileIdTile(c: *const Self, ref: TileRef) u32 {
            return ref & ((@as(u32, 1) << c.tile_bits) - 1);
        }

        pub fn tileRef(c: *const Self, tile: ?*const CompressedTile) TileRef {
            const t = tile orelse return 0;
            const it: u32 = @intCast((@intFromPtr(t) - @intFromPtr(c.tiles.ptr)) / @sizeOf(CompressedTile));
            return c.encodeTileId(t.salt, it);
        }

        pub fn tileByRef(c: *const Self, ref: TileRef) ?*const CompressedTile {
            if (ref == 0) return null;
            const idx = c.decodeTileIdTile(ref);
            if (idx >= c.tiles.len) return null;
            const t = &c.tiles[idx];
            if (t.salt != c.decodeTileIdSalt(ref)) return null;
            return t;
        }

        pub fn obstacleRef(c: *const Self, ob: ?*const Obstacle) ObstacleRef {
            const o = ob orelse return 0;
            const idx: u32 = @intCast((@intFromPtr(o) - @intFromPtr(c.obstacles.ptr)) / @sizeOf(Obstacle));
            return (@as(u32, o.salt) << 16) | idx;
        }

        pub fn obstacleByRef(c: *const Self, ref: ObstacleRef) ?*const Obstacle {
            if (ref == 0) return null;
            const idx = ref & 0xffff;
            if (idx >= c.obstacles.len) return null;
            const ob = &c.obstacles[idx];
            if (ob.salt != (ref >> 16) & 0xffff) return null;
            return ob;
        }

        // ─── 瓦片 ───

        /// (tx, ty) 上所有层的编号
        pub fn tilesAt(c: *const Self, tx: i32, ty: i32, out: []TileRef) usize {
            var n: usize = 0;
            var tile = c.pos_lookup[tileHash(tx, ty, c.tile_lut_mask)];
            while (tile) |t| : (tile = t.next) {
                const h = t.header() orelse continue;
                if (h.tx == tx and h.ty == ty and n < out.len) {
                    out[n] = c.tileRef(t);
                    n += 1;
                }
            }
            return n;
        }

        pub fn tileAt(c: *const Self, tx: i32, ty: i32, tlayer: i32) ?*CompressedTile {
            var tile = c.pos_lookup[tileHash(tx, ty, c.tile_lut_mask)];
            while (tile) |t| : (tile = t.next) {
                const h = t.header() orelse continue;
                if (h.tx == tx and h.ty == ty and h.tlayer == tlayer) return t;
            }
            return null;
        }

        /// 加一层的压缩数据（layer.buildCompressed 建的）。owns_data：由缓存释放
        pub fn addTile(c: *Self, data: []align(8) u8, owns_data: bool) Error!TileRef {
            if (data.len < layer_mod.header_size) return error.InvalidParam;
            const h = layer_mod.headerOf(data);
            if (h.magic != layer_mod.magic) return error.WrongMagic;
            if (h.version != layer_mod.version) return error.WrongVersion;
            // 位置要空着
            if (c.tileAt(h.tx, h.ty, h.tlayer) != null) return error.TileExists;
            const tile = c.next_free_tile orelse return error.TooManyTiles;
            c.next_free_tile = tile.next;
            // 挂进位置表
            const hash = tileHash(h.tx, h.ty, c.tile_lut_mask);
            tile.next = c.pos_lookup[hash];
            c.pos_lookup[hash] = tile;
            tile.data = data;
            tile.owns_data = owns_data;
            return c.tileRef(tile);
        }

        /// 去掉一层；数据不归缓存管时返回它
        pub fn removeTile(c: *Self, ref: TileRef) Error!?[]align(8) u8 {
            if (ref == 0) return error.InvalidParam;
            const idx = c.decodeTileIdTile(ref);
            if (idx >= c.tiles.len) return error.InvalidParam;
            const tile = &c.tiles[idx];
            if (tile.salt != c.decodeTileIdSalt(ref)) return error.InvalidParam;
            const h = tile.header() orelse return error.InvalidParam;
            // 从位置表里摘掉
            const hash = tileHash(h.tx, h.ty, c.tile_lut_mask);
            var prev: ?*CompressedTile = null;
            var cur = c.pos_lookup[hash];
            while (cur) |t| : (cur = t.next) {
                if (t == tile) {
                    if (prev) |p| p.next = t.next else c.pos_lookup[hash] = t.next;
                    break;
                }
                prev = t;
            }
            var result: ?[]align(8) u8 = null;
            if (tile.owns_data) c.gpa.free(tile.data) else result = tile.data;
            tile.data = &.{};
            tile.owns_data = false;
            // salt 换一个（不能是 0）
            tile.salt = (tile.salt + 1) & ((@as(u32, 1) << c.salt_bits) - 1);
            if (tile.salt == 0) tile.salt += 1;
            tile.next = c.next_free_tile;
            c.next_free_tile = tile;
            return result;
        }

        /// 去掉边框后的瓦片包围盒
        pub fn tightTileBounds(c: *const Self, h: *const LayerHeader) [2]Vec3d {
            const cs = c.params.cs;
            return .{
                .{ h.bmin[0] + @as(f64, @floatFromInt(h.minx)) * cs, h.bmin[1], h.bmin[2] + @as(f64, @floatFromInt(h.miny)) * cs },
                .{ h.bmin[0] + @as(f64, @floatFromInt(@as(i32, h.maxx) + 1)) * cs, h.bmax[1], h.bmin[2] + @as(f64, @floatFromInt(@as(i32, h.maxy) + 1)) * cs },
            };
        }

        /// 和包围盒相交的层
        pub fn queryTiles(c: *const Self, bmin: Vec3d, bmax: Vec3d, out: []TileRef) usize {
            const max_tiles = 32;
            var tiles: [max_tiles]TileRef = undefined;
            var n: usize = 0;
            const tw = @as(f64, @floatFromInt(c.params.width)) * c.params.cs;
            const th = @as(f64, @floatFromInt(c.params.height)) * c.params.cs;
            const tx0: i32 = @intFromFloat(@floor((bmin[0] - c.params.orig[0]) / tw));
            const tx1: i32 = @intFromFloat(@floor((bmax[0] - c.params.orig[0]) / tw));
            const ty0: i32 = @intFromFloat(@floor((bmin[2] - c.params.orig[2]) / th));
            const ty1: i32 = @intFromFloat(@floor((bmax[2] - c.params.orig[2]) / th));
            var ty = ty0;
            while (ty <= ty1) : (ty += 1) {
                var tx = tx0;
                while (tx <= tx1) : (tx += 1) {
                    const ntiles = c.tilesAt(tx, ty, &tiles);
                    for (tiles[0..ntiles]) |ref| {
                        const tile = &c.tiles[c.decodeTileIdTile(ref)];
                        const b = c.tightTileBounds(tile.header().?);
                        if (common.overlapBounds(bmin, bmax, b[0], b[1]) and n < out.len) {
                            out[n] = ref;
                            n += 1;
                        }
                    }
                }
            }
            return n;
        }

        // ─── 障碍 ───

        fn addObstacleShape(c: *Self, shape: Shape) Error!ObstacleRef {
            if (c.nreqs >= max_requests) return error.TooManyRequests;
            const ob = c.next_free_obstacle orelse return error.TooManyObstacles;
            c.next_free_obstacle = ob.next;
            ob.* = .{ .shape = shape, .salt = ob.salt, .state = .processing };
            const ref = c.obstacleRef(ob);
            c.reqs[c.nreqs] = .{ .action = .add, .ref = ref };
            c.nreqs += 1;
            return ref;
        }

        /// 圆柱障碍（pos 是底面中心）；下一次 update 起生效
        pub fn addObstacle(c: *Self, pos: Vec3d, radius: f64, height: f64) Error!ObstacleRef {
            return c.addObstacleShape(.{ .cylinder = .{ .pos = pos, .radius = radius, .height = height } });
        }

        pub fn addBoxObstacle(c: *Self, bmin: Vec3d, bmax: Vec3d) Error!ObstacleRef {
            return c.addObstacleShape(.{ .box = .{ .bmin = bmin, .bmax = bmax } });
        }

        /// 绕 y 转 y_radians 的盒子
        pub fn addOrientedBoxObstacle(c: *Self, center: Vec3d, half_extents: Vec3d, y_radians: f64) Error!ObstacleRef {
            return c.addObstacleShape(.{ .oriented_box = .{ .center = center, .half_extents = half_extents, .rot_aux = layer_mod.orientedBoxRotAux(y_radians) } });
        }

        /// 去掉障碍；ref 是 0 时什么都不做
        pub fn removeObstacle(c: *Self, ref: ObstacleRef) Error!void {
            if (ref == 0) return;
            if (c.nreqs >= max_requests) return error.TooManyRequests;
            c.reqs[c.nreqs] = .{ .action = .remove, .ref = ref };
            c.nreqs += 1;
        }

        /// 处理排队的障碍请求、重建一个受影响的瓦片；返回 true 表示全部做完了
        pub fn update(c: *Self, nav: *nm.NavMesh) Error!bool {
            if (c.nupdate == 0) {
                for (c.reqs[0..c.nreqs]) |req| {
                    const idx = req.ref & 0xffff;
                    if (idx >= c.obstacles.len) continue;
                    const ob = &c.obstacles[idx];
                    if (ob.salt != (req.ref >> 16) & 0xffff) continue;
                    if (req.action == .add) {
                        // 盖到的瓦片
                        const b = ob.shape.bounds();
                        ob.ntouched = @intCast(c.queryTiles(b[0], b[1], &ob.touched));
                    } else {
                        ob.state = .removing;
                    }
                    // 加进要重建的列表
                    ob.npending = 0;
                    for (ob.touched[0..ob.ntouched]) |t| {
                        if (c.nupdate < max_update) {
                            if (!contains(c.update_list[0..c.nupdate], t)) {
                                c.update_list[c.nupdate] = t;
                                c.nupdate += 1;
                            }
                            ob.pending[ob.npending] = t;
                            ob.npending += 1;
                        }
                    }
                }
                c.nreqs = 0;
            }
            var result: Error!void = {};
            if (c.nupdate > 0) {
                const ref = c.update_list[0];
                result = c.buildNavMeshTile(ref, nav);
                c.nupdate -= 1;
                @memmove(c.update_list[0..c.nupdate], c.update_list[1 .. c.nupdate + 1]);
                // 障碍的状态
                for (c.obstacles) |*ob| {
                    if (ob.state != .processing and ob.state != .removing) continue;
                    // 这个瓦片做完了
                    for (0..ob.npending) |j| {
                        if (ob.pending[j] == ref) {
                            ob.pending[j] = ob.pending[ob.npending - 1];
                            ob.npending -= 1;
                            break;
                        }
                    }
                    if (ob.npending != 0) continue;
                    if (ob.state == .processing) {
                        ob.state = .processed;
                    } else {
                        ob.state = .empty;
                        // salt 换一个（不能是 0），放回空闲表
                        ob.salt +%= 1;
                        if (ob.salt == 0) ob.salt += 1;
                        ob.next = c.next_free_obstacle;
                        c.next_free_obstacle = ob;
                    }
                }
            }
            try result;
            return c.nupdate == 0 and c.nreqs == 0;
        }

        /// 重建 (tx, ty) 上所有层
        pub fn buildNavMeshTilesAt(c: *Self, tx: i32, ty: i32, nav: *nm.NavMesh) Error!void {
            var tiles: [32]TileRef = undefined;
            const n = c.tilesAt(tx, ty, &tiles);
            for (tiles[0..n]) |ref| try c.buildNavMeshTile(ref, nav);
        }

        /// 重建一层：解压、盖上障碍、建多边形网格、建 Detour 瓦片换掉导航网格里原来的
        pub fn buildNavMeshTile(c: *Self, ref: TileRef, nav: *nm.NavMesh) Error!void {
            const idx = c.decodeTileIdTile(ref);
            if (idx >= c.tiles.len) return error.InvalidParam;
            const tile = &c.tiles[idx];
            if (tile.salt != c.decodeTileIdSalt(ref)) return error.InvalidParam;
            const h = tile.header() orelse return error.InvalidParam;
            _ = c.scratch.reset(.retain_capacity);
            const tmp = c.scratch.allocator();
            const p = &c.params;
            const walkable_climb_vx: i32 = @intFromFloat(p.walkable_climb / p.ch);

            var layer = try Layer.decompress(tmp, c.compressor, tile.data);
            // 盖上障碍
            for (c.obstacles) |*ob| {
                if (ob.state == .empty or ob.state == .removing) continue;
                if (!contains(ob.touched[0..ob.ntouched], ref)) continue;
                switch (ob.shape) {
                    .cylinder => |s| layer.markCylinder(h.bmin, p.cs, p.ch, s.pos, s.radius, s.height, 0),
                    .box => |s| layer.markBox(h.bmin, p.cs, p.ch, s.bmin, s.bmax, 0),
                    .oriented_box => |s| layer.markOrientedBox(h.bmin, p.cs, p.ch, s.center, s.half_extents, s.rot_aux, 0),
                }
            }
            try layer_mesh.buildRegions(tmp, &layer, walkable_climb_vx);
            const conts = try layer_mesh.buildContours(tmp, &layer, walkable_climb_vx, p.max_simplification_error);
            const lmesh = try layer_mesh.buildPolyMesh(tmp, conts);
            const old = nav.tileRefAt(h.tx, h.ty, h.tlayer);
            // 空的：去掉原来的瓦片
            if (lmesh.npolys == 0) {
                if (old != 0) _ = try nav.removeTile(old);
                return;
            }
            const nvp = layer_mesh.max_verts_per_poly;
            var params: builder.CreateParams = .{
                .verts = lmesh.verts[0 .. lmesh.nverts * 3],
                .polys = lmesh.polys[0 .. lmesh.npolys * 2 * nvp],
                .poly_flags = lmesh.flags[0..lmesh.npolys],
                .poly_areas = lmesh.areas[0..lmesh.npolys],
                .nvp = nvp,
                .walkable_height = p.walkable_height,
                .walkable_radius = p.walkable_radius,
                .walkable_climb = p.walkable_climb,
                .tile_x = h.tx,
                .tile_y = h.ty,
                .tile_layer = h.tlayer,
                .cs = p.cs,
                .ch = p.ch,
                .build_bv_tree = false,
                .bmin = h.bmin,
                .bmax = h.bmax,
            };
            c.mesh_process.process(&params, lmesh.areas[0..lmesh.npolys], lmesh.flags[0..lmesh.npolys]);
            const data = try builder.createNavMeshData(c.gpa, params);
            // 换掉原来的瓦片（原来的数据都是这里建的、归网格管）
            if (old != 0) _ = nav.removeTile(old) catch |err| {
                c.gpa.free(data);
                return err;
            };
            _ = nav.addTile(data, true, 0) catch |err| {
                c.gpa.free(data);
                return err;
            };
        }
    };
}
