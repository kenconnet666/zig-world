//! 导航网格：瓦片（凸多边形 + 细节网格 + BV 树 + 离网连接）、多边形之间的连接（瓦片内、相邻瓦片、离网连接）、
//! 多边形编号（盐 + 瓦片序号 + 多边形序号）（上游 dtNavMesh）。
//! 移植自 recastnavigation 9f4ce64 Detour/Include/DetourNavMesh.h、Detour/Source/DetourNavMesh.cpp（zlib）。
//!
//! 瓦片数据和上游一样是一整块字节（头、顶点、多边形、连接、细节、BV 树、离网连接依次排、各自 8 字节对齐；坐标是 f64，布局和上游不同），
//! 结构体是 extern 布局：和 C++ 版建的瓦片数据逐字节一样，可以互相加载（自己定的：存盘、TileCache 都直接用它）。
//! 和上游不同（自己定的）：失败走 Zig 错误（没有空瓦片位叫 OutOfTiles，上游叫 DT_OUT_OF_MEMORY）；
//! 网格自己持有分配器，`owns_data` 的瓦片数据由它释放（上游 DT_TILE_FREE_DATA）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const common = @import("common.zig");
const Allocator = std.mem.Allocator;
const V3 = common.V3;
const vert = common.vert;

pub const PolyRef = u32;
pub const TileRef = u32;

/// 每个多边形最多几个顶点
pub const verts_per_polygon = 6;
pub const navmesh_magic: i32 = ('D' << 24) | ('N' << 16) | ('A' << 8) | 'V';
/// 8：坐标改成 f64、各段 8 字节对齐（上游是 7，f32）
pub const navmesh_version: i32 = 8;
pub const navmesh_state_magic: i32 = ('D' << 24) | ('N' << 16) | ('M' << 8) | 'S';
pub const navmesh_state_version: i32 = 1;
/// 边连到别的瓦片（低 8 位是方向）
pub const ext_link: u16 = 0x8000;
pub const null_link: u32 = 0xffffffff;
/// 离网连接双向可走
pub const offmesh_con_bidir: u8 = 1;
pub const max_areas = 64;
/// 细节三角形的边在多边形的边上
pub const detail_edge_boundary = 0x01;

pub const PolyType = enum(u2) { ground = 0, offmesh_connection = 1 };

/// 多边形（上游 dtPoly）
pub const Poly = extern struct {
    /// 第一条连接（null_link 是没有）
    first_link: u32,
    verts: [verts_per_polygon]u16,
    /// 每条边的邻居：0 是墙；瓦片内是 邻居序号 + 1；ext_link | 方向 是瓦片边上的门口
    neis: [verts_per_polygon]u16,
    flags: u16,
    vert_count: u8,
    /// 低 6 位区域、高 2 位类型
    area_and_type: u8,

    pub fn setArea(p: *Poly, a: u8) void {
        p.area_and_type = (p.area_and_type & 0xc0) | (a & 0x3f);
    }
    pub fn setType(p: *Poly, t: PolyType) void {
        p.area_and_type = (p.area_and_type & 0x3f) | (@as(u8, @intFromEnum(t)) << 6);
    }
    pub fn area(p: Poly) u8 {
        return p.area_and_type & 0x3f;
    }
    pub fn polyType(p: Poly) PolyType {
        return @enumFromInt(p.area_and_type >> 6);
    }
};

/// 多边形的细节子网格在瓦片里的位置（上游 dtPolyDetail）
pub const PolyDetail = extern struct {
    vert_base: u32,
    tri_base: u32,
    vert_count: u8,
    tri_count: u8,
};

/// 多边形之间的连接（上游 dtLink）
pub const Link = extern struct {
    ref: PolyRef,
    next: u32,
    /// 这条连接属于多边形的哪条边
    edge: u8,
    /// 瓦片边上的连接：在哪一边（0xff 是瓦片内）
    side: u8,
    /// 瓦片边上的连接：占这条边的哪一段（0～255）
    bmin: u8,
    bmax: u8,
};

/// BV 树节点（上游 dtBVNode）；i < 0 是跳过的节点数（逃逸序号）
pub const BVNode = extern struct {
    bmin: [3]u16,
    bmax: [3]u16,
    i: i32,
};

/// 离网连接（上游 dtOffMeshConnection）
pub const OffMeshConnection = extern struct {
    /// 两个端点 [ax ay az bx by bz]
    pos: [6]Real,
    rad: Real,
    /// 瓦片里对应的多边形
    poly: u16,
    flags: u8,
    /// 终点在哪一边（0xff 是瓦片内）
    side: u8,
    user_id: u32,
};

/// 瓦片头（上游 dtMeshHeader）
pub const MeshHeader = extern struct {
    magic: i32,
    version: i32,
    x: i32,
    y: i32,
    layer: i32,
    user_id: u32,
    poly_count: i32,
    vert_count: i32,
    max_link_count: i32,
    detail_mesh_count: i32,
    detail_vert_count: i32,
    detail_tri_count: i32,
    bv_node_count: i32,
    off_mesh_con_count: i32,
    off_mesh_base: i32,
    walkable_height: Real,
    walkable_radius: Real,
    walkable_climb: Real,
    bmin: [3]Real,
    bmax: [3]Real,
    bv_quant_factor: Real,
};

/// 瓦片数据里各段的字节数（建数据和加载都用）
pub const DataLayout = struct {
    header: usize,
    verts: usize,
    polys: usize,
    links: usize,
    detail_meshes: usize,
    detail_verts: usize,
    detail_tris: usize,
    bv_tree: usize,
    off_mesh_cons: usize,

    pub fn of(h: MeshHeader) DataLayout {
        const n = struct {
            fn f(x: i32) usize {
                return @intCast(x);
            }
        }.f;
        return .{
            .header = common.align8(@sizeOf(MeshHeader)),
            .verts = common.align8(@sizeOf(Real) * 3 * n(h.vert_count)),
            .polys = common.align8(@sizeOf(Poly) * n(h.poly_count)),
            .links = common.align8(@sizeOf(Link) * n(h.max_link_count)),
            .detail_meshes = common.align8(@sizeOf(PolyDetail) * n(h.detail_mesh_count)),
            .detail_verts = common.align8(@sizeOf(Real) * 3 * n(h.detail_vert_count)),
            .detail_tris = common.align8(4 * n(h.detail_tri_count)),
            .bv_tree = common.align8(@sizeOf(BVNode) * n(h.bv_node_count)),
            .off_mesh_cons = common.align8(@sizeOf(OffMeshConnection) * n(h.off_mesh_con_count)),
        };
    }

    pub fn total(l: DataLayout) usize {
        return l.header + l.verts + l.polys + l.links + l.detail_meshes + l.detail_verts + l.detail_tris + l.bv_tree + l.off_mesh_cons;
    }
};

/// 瓦片（上游 dtMeshTile）：各个切片指进 data
pub const MeshTile = struct {
    /// 改动计数（编号里带着，瓦片换了旧编号就失效）
    salt: u32 = 0,
    links_free_list: u32 = 0,
    header: ?*MeshHeader = null,
    polys: []Poly = &.{},
    verts: []Real = &.{},
    links: []Link = &.{},
    detail_meshes: []PolyDetail = &.{},
    detail_verts: []Real = &.{},
    /// 每个三角形 4 字节：3 个顶点和边标志（每条边 2 位）
    detail_tris: []u8 = &.{},
    /// 没有 BV 树时为空
    bv_tree: []BVNode = &.{},
    off_mesh_cons: []OffMeshConnection = &.{},
    data: []align(8) u8 = &.{},
    /// 数据归网格管（移除瓦片、销毁网格时释放）
    owns_data: bool = false,
    /// 空闲链表里的下一个，或者位置散列里同一格的下一个
    next: ?*MeshTile = null,

    pub fn polyIndex(t: *const MeshTile, p: *const Poly) usize {
        return (@intFromPtr(p) - @intFromPtr(t.polys.ptr)) / @sizeOf(Poly);
    }

    /// 多边形的第 i 个顶点
    pub fn polyVert(t: *const MeshTile, p: *const Poly, i: usize) V3 {
        return vert(t.verts, p.verts[i]);
    }

    /// 细节三角形的顶点：前 vert_count 个是多边形的顶点，之后是细节顶点
    pub fn detailVert(t: *const MeshTile, p: *const Poly, pd: *const PolyDetail, k: u8) V3 {
        if (k < p.vert_count) return vert(t.verts, p.verts[k]);
        return vert(t.detail_verts, pd.vert_base + (k - p.vert_count));
    }
};

/// 细节三角形第 edge 条边（从第 edge 个顶点出发）的标志
pub fn detailTriEdgeFlags(tri_flags: u8, edge: u32) u8 {
    return (tri_flags >> @intCast(edge * 2)) & 0x3;
}

/// 多瓦片导航网格的参数（上游 dtNavMeshParams）
pub const Params = struct {
    orig: V3,
    tile_width: Real,
    tile_height: Real,
    max_tiles: u32,
    max_polys: u32,
};

pub const Error = Allocator.Error || error{ WrongMagic, WrongVersion, InvalidParam, AlreadyOccupied, OutOfTiles, BufferTooSmall };

fn overlapSlabs(amin: [2]Real, amax: [2]Real, bmin: [2]Real, bmax: [2]Real, px: Real, py: Real) bool {
    // 水平方向缩一点，端点相接的不算
    const minx = @max(amin[0] + px, bmin[0] + px);
    const maxx = @min(amax[0] - px, bmax[0] - px);
    if (minx > maxx) return false;
    // 竖直方向
    const ad = (amax[1] - amin[1]) / (amax[0] - amin[0]);
    const ak = amin[1] - ad * amin[0];
    const bd = (bmax[1] - bmin[1]) / (bmax[0] - bmin[0]);
    const bk = bmin[1] - bd * bmin[0];
    const aminy = ad * minx + ak;
    const amaxy = ad * maxx + ak;
    const bminy = bd * minx + bk;
    const bmaxy = bd * maxx + bk;
    const dmin = bminy - aminy;
    const dmax = bmaxy - amaxy;
    // 交叉的一定重叠
    if (dmin * dmax < 0) return true;
    // 端点够近
    const thr = (py * 2) * (py * 2);
    return dmin * dmin <= thr or dmax * dmax <= thr;
}

fn slabCoord(va: V3, side: u32) Real {
    if (side == 0 or side == 4) return va[0];
    if (side == 2 or side == 6) return va[2];
    return 0;
}

fn slabEndPoints(va: V3, vb: V3, side: u32) [2][2]Real {
    if (side == 0 or side == 4) {
        return if (va[2] < vb[2]) .{ .{ va[2], va[1] }, .{ vb[2], vb[1] } } else .{ .{ vb[2], vb[1] }, .{ va[2], va[1] } };
    } else if (side == 2 or side == 6) {
        return if (va[0] < vb[0]) .{ .{ va[0], va[1] }, .{ vb[0], vb[1] } } else .{ .{ vb[0], vb[1] }, .{ va[0], va[1] } };
    }
    return .{ .{ 0, 0 }, .{ 0, 0 } }; // 上游这时不写（斜方向的边不会是门口）
}

fn computeTileHash(x: i32, y: i32, mask: u32) usize {
    const h1: u32 = 0x8da6b343; // 随便选的大素数
    const h2: u32 = 0xd8163841;
    const n = h1 *% @as(u32, @bitCast(x)) +% h2 *% @as(u32, @bitCast(y));
    return n & mask;
}

fn allocLink(tile: *MeshTile) u32 {
    if (tile.links_free_list == null_link) return null_link;
    const link = tile.links_free_list;
    tile.links_free_list = tile.links[link].next;
    return link;
}

fn freeLink(tile: *MeshTile, link: u32) void {
    tile.links[link].next = tile.links_free_list;
    tile.links_free_list = link;
}

/// 在多边形的连接链表头上加一条连接（连接满了就不加，同上游）
fn addLink(tile: *MeshTile, poly: *Poly, ref: PolyRef, edge: u8, side: u8, bmin: u8, bmax: u8) void {
    const idx = allocLink(tile);
    if (idx == null_link) return;
    tile.links[idx] = .{ .ref = ref, .edge = edge, .side = side, .bmin = bmin, .bmax = bmax, .next = poly.first_link };
    poly.first_link = idx;
}

/// 解析瓦片数据：各段切片指进 data（头里的数量决定各段的位置；建数据和加瓦片共用）。
/// 安全：数据 8 字节对齐、各段按 8 字节对齐排（DataLayout），结构体都是 extern 且对齐 ≤ 8；数据由 createNavMeshData 建，
/// addTile 先核对 magic 和版本。本文件其他把数据当头 / 状态读的地方同理
pub fn bindTileData(tile: *MeshTile, data: []align(8) u8) void {
    const header: *MeshHeader = @ptrCast(data.ptr);
    const l = DataLayout.of(header.*);
    var off: usize = l.header;
    const take = struct {
        fn f(comptime T: type, d: []align(8) u8, o: *usize, size: usize, count: i32) []T {
            const p: [*]T = @ptrCast(@alignCast(d.ptr + o.*));
            o.* += size;
            return p[0..@intCast(count)];
        }
    }.f;
    tile.verts = take(Real, data, &off, l.verts, header.vert_count * 3);
    tile.polys = take(Poly, data, &off, l.polys, header.poly_count);
    tile.links = take(Link, data, &off, l.links, header.max_link_count);
    tile.detail_meshes = take(PolyDetail, data, &off, l.detail_meshes, header.detail_mesh_count);
    tile.detail_verts = take(Real, data, &off, l.detail_verts, header.detail_vert_count * 3);
    tile.detail_tris = take(u8, data, &off, l.detail_tris, header.detail_tri_count * 4);
    tile.bv_tree = take(BVNode, data, &off, l.bv_tree, header.bv_node_count);
    tile.off_mesh_cons = take(OffMeshConnection, data, &off, l.off_mesh_cons, header.off_mesh_con_count);
    tile.header = header;
    tile.data = data;
}

pub const NavMesh = struct {
    gpa: Allocator,
    params: Params,
    orig: V3,
    tile_width: Real,
    tile_height: Real,
    tile_lut_mask: u32,
    pos_lookup: []?*MeshTile,
    next_free: ?*MeshTile,
    tiles: []MeshTile,
    salt_bits: u5,
    tile_bits: u5,
    poly_bits: u5,

    /// 多瓦片网格（上游 dtNavMesh::init(params)）
    pub fn init(gpa: Allocator, params: Params) Error!NavMesh {
        var lut_size = common.nextPow2(params.max_tiles / 4);
        if (lut_size == 0) lut_size = 1;
        const tiles = try gpa.alloc(MeshTile, params.max_tiles);
        errdefer gpa.free(tiles);
        const pos_lookup = try gpa.alloc(?*MeshTile, lut_size);
        errdefer gpa.free(pos_lookup);
        @memset(pos_lookup, null);
        var next_free: ?*MeshTile = null;
        var i = tiles.len;
        while (i > 0) {
            i -= 1;
            tiles[i] = .{ .salt = 1, .next = next_free };
            next_free = &tiles[i];
        }
        // 编号的位数
        const tile_bits = common.ilog2(common.nextPow2(params.max_tiles));
        const poly_bits = common.ilog2(common.nextPow2(params.max_polys));
        // 多边形编号不能溢出；盐最多 31 位（掩码用 32 位整数算）
        if (tile_bits + poly_bits > 31) return error.InvalidParam;
        const salt_bits = @min(31, 32 - tile_bits - poly_bits);
        if (salt_bits < 10) return error.InvalidParam;
        return .{
            .gpa = gpa,
            .params = params,
            .orig = params.orig,
            .tile_width = params.tile_width,
            .tile_height = params.tile_height,
            .tile_lut_mask = lut_size - 1,
            .pos_lookup = pos_lookup,
            .next_free = next_free,
            .tiles = tiles,
            .salt_bits = @intCast(salt_bits),
            .tile_bits = @intCast(tile_bits),
            .poly_bits = @intCast(poly_bits),
        };
    }

    /// 只有一个瓦片的网格（上游 dtNavMesh::init(data, ...)）
    pub fn initSingle(gpa: Allocator, data: []align(8) u8, owns_data: bool) Error!NavMesh {
        const header: *const MeshHeader = @ptrCast(data.ptr);
        if (header.magic != navmesh_magic) return error.WrongMagic;
        if (header.version != navmesh_version) return error.WrongVersion;
        var nav = try init(gpa, .{
            .orig = header.bmin,
            .tile_width = header.bmax[0] - header.bmin[0],
            .tile_height = header.bmax[2] - header.bmin[2],
            .max_tiles = 1,
            .max_polys = @intCast(header.poly_count),
        });
        errdefer nav.deinit();
        _ = try nav.addTile(data, owns_data, 0);
        return nav;
    }

    pub fn deinit(nav: *NavMesh) void {
        for (nav.tiles) |t| {
            if (t.owns_data) nav.gpa.free(t.data);
        }
        nav.gpa.free(nav.pos_lookup);
        nav.gpa.free(nav.tiles);
        nav.* = undefined;
    }

    // ─── 编号 ───

    pub fn encodePolyId(nav: *const NavMesh, salt: u32, it: u32, ip: u32) PolyRef {
        return (salt << (nav.poly_bits + nav.tile_bits)) | (it << nav.poly_bits) | ip;
    }

    pub const Decoded = struct { salt: u32, it: u32, ip: u32 };

    pub fn decodePolyId(nav: *const NavMesh, ref: PolyRef) Decoded {
        return .{ .salt = nav.decodePolyIdSalt(ref), .it = nav.decodePolyIdTile(ref), .ip = nav.decodePolyIdPoly(ref) };
    }
    pub fn decodePolyIdSalt(nav: *const NavMesh, ref: PolyRef) u32 {
        const mask = (@as(u32, 1) << nav.salt_bits) - 1;
        return (ref >> (nav.poly_bits + nav.tile_bits)) & mask;
    }
    pub fn decodePolyIdTile(nav: *const NavMesh, ref: PolyRef) u32 {
        const mask = (@as(u32, 1) << nav.tile_bits) - 1;
        return (ref >> nav.poly_bits) & mask;
    }
    pub fn decodePolyIdPoly(nav: *const NavMesh, ref: PolyRef) u32 {
        const mask = (@as(u32, 1) << nav.poly_bits) - 1;
        return ref & mask;
    }

    fn tileIndex(nav: *const NavMesh, tile: *const MeshTile) u32 {
        return @intCast((@intFromPtr(tile) - @intFromPtr(nav.tiles.ptr)) / @sizeOf(MeshTile));
    }

    pub fn tileRef(nav: *const NavMesh, tile: ?*const MeshTile) TileRef {
        const t = tile orelse return 0;
        return nav.encodePolyId(t.salt, nav.tileIndex(t), 0);
    }

    /// 瓦片里第 0 个多边形的编号（其余的 | 序号）
    pub fn polyRefBase(nav: *const NavMesh, tile: ?*const MeshTile) PolyRef {
        const t = tile orelse return 0;
        return nav.encodePolyId(t.salt, nav.tileIndex(t), 0);
    }

    // ─── 查瓦片和多边形 ───

    pub fn calcTileLoc(nav: *const NavMesh, pos: V3) [2]i32 {
        return .{
            @intFromFloat(@floor((pos[0] - nav.orig[0]) / nav.tile_width)),
            @intFromFloat(@floor((pos[2] - nav.orig[2]) / nav.tile_height)),
        };
    }

    pub fn tileAt(nav: *const NavMesh, x: i32, y: i32, layer: i32) ?*MeshTile {
        var tile = nav.pos_lookup[computeTileHash(x, y, nav.tile_lut_mask)];
        while (tile) |t| : (tile = t.next) {
            if (t.header) |h| {
                if (h.x == x and h.y == y and h.layer == layer) return t;
            }
        }
        return null;
    }

    /// 格 (x, y) 上所有层的瓦片
    pub fn tilesAt(nav: *const NavMesh, x: i32, y: i32, out: []*MeshTile) usize {
        var n: usize = 0;
        var tile = nav.pos_lookup[computeTileHash(x, y, nav.tile_lut_mask)];
        while (tile) |t| : (tile = t.next) {
            if (t.header) |h| {
                if (h.x == x and h.y == y and n < out.len) {
                    out[n] = t;
                    n += 1;
                }
            }
        }
        return n;
    }

    /// 8 个方向上相邻格的瓦片（0：x+，按逆时针）
    fn neighbourTilesAt(nav: *const NavMesh, x: i32, y: i32, side: u32, out: []*MeshTile) usize {
        const d = [8][2]i32{ .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 }, .{ -1, 1 }, .{ -1, 0 }, .{ -1, -1 }, .{ 0, -1 }, .{ 1, -1 } };
        return nav.tilesAt(x + d[side][0], y + d[side][1], out);
    }

    pub fn tileRefAt(nav: *const NavMesh, x: i32, y: i32, layer: i32) TileRef {
        return nav.tileRef(nav.tileAt(x, y, layer));
    }

    pub fn tileByRef(nav: *const NavMesh, ref: TileRef) ?*MeshTile {
        if (ref == 0) return null;
        const it = nav.decodePolyIdTile(ref);
        if (it >= nav.tiles.len) return null;
        const tile = &nav.tiles[it];
        if (tile.salt != nav.decodePolyIdSalt(ref)) return null;
        return tile;
    }

    pub const TilePoly = struct { tile: *MeshTile, poly: *Poly };

    /// 编号对应的瓦片和多边形；编号无效时 null
    pub fn tileAndPolyByRef(nav: *const NavMesh, ref: PolyRef) ?TilePoly {
        if (ref == 0) return null;
        const d = nav.decodePolyId(ref);
        if (d.it >= nav.tiles.len) return null;
        const tile = &nav.tiles[d.it];
        const h = tile.header orelse return null;
        if (tile.salt != d.salt) return null;
        if (d.ip >= h.poly_count) return null;
        return .{ .tile = tile, .poly = &tile.polys[d.ip] };
    }

    /// 已知有效的编号（不检查）
    pub fn tileAndPolyByRefUnsafe(nav: *const NavMesh, ref: PolyRef) TilePoly {
        const d = nav.decodePolyId(ref);
        const tile = &nav.tiles[d.it];
        return .{ .tile = tile, .poly = &tile.polys[d.ip] };
    }

    pub fn isValidPolyRef(nav: *const NavMesh, ref: PolyRef) bool {
        return nav.tileAndPolyByRef(ref) != null;
    }

    /// 离网连接的两个端点，按走的方向排（从 prev_ref 进来的那头在前）
    pub fn offMeshConnectionPolyEndPoints(nav: *const NavMesh, prev_ref: PolyRef, poly_ref: PolyRef) Error![2]V3 {
        const tp = nav.tileAndPolyByRef(poly_ref) orelse return error.InvalidParam;
        if (tp.poly.polyType() != .offmesh_connection) return error.InvalidParam;
        var idx0: usize = 0;
        var idx1: usize = 1;
        // 连到第一个顶点的连接
        var i = tp.poly.first_link;
        while (i != null_link) : (i = tp.tile.links[i].next) {
            if (tp.tile.links[i].edge == 0) {
                if (tp.tile.links[i].ref != prev_ref) {
                    idx0 = 1;
                    idx1 = 0;
                }
                break;
            }
        }
        return .{ tp.tile.polyVert(tp.poly, idx0), tp.tile.polyVert(tp.poly, idx1) };
    }

    pub fn offMeshConnectionByRef(nav: *const NavMesh, ref: PolyRef) ?*OffMeshConnection {
        const tp = nav.tileAndPolyByRef(ref) orelse return null;
        if (tp.poly.polyType() != .offmesh_connection) return null;
        const idx = tp.tile.polyIndex(tp.poly) - @as(usize, @intCast(tp.tile.header.?.off_mesh_base));
        return &tp.tile.off_mesh_cons[idx];
    }

    // ─── 多边形状态 ───

    pub fn setPolyFlags(nav: *NavMesh, ref: PolyRef, flags: u16) Error!void {
        (nav.tileAndPolyByRef(ref) orelse return error.InvalidParam).poly.flags = flags;
    }
    pub fn polyFlags(nav: *const NavMesh, ref: PolyRef) Error!u16 {
        return (nav.tileAndPolyByRef(ref) orelse return error.InvalidParam).poly.flags;
    }
    pub fn setPolyArea(nav: *NavMesh, ref: PolyRef, a: u8) Error!void {
        (nav.tileAndPolyByRef(ref) orelse return error.InvalidParam).poly.setArea(a);
    }
    pub fn polyArea(nav: *const NavMesh, ref: PolyRef) Error!u8 {
        return (nav.tileAndPolyByRef(ref) orelse return error.InvalidParam).poly.area();
    }

    const TileState = extern struct { magic: i32, version: i32, ref: TileRef };
    const PolyState = extern struct { flags: u16, area: u8 };

    /// 存瓦片状态（多边形的标志和区域）要多少字节
    pub fn tileStateSize(tile: *const MeshTile) usize {
        return common.align8(@sizeOf(TileState)) + common.align8(@sizeOf(PolyState) * tile.polys.len);
    }

    pub fn storeTileState(nav: *const NavMesh, tile: *const MeshTile, data: []align(8) u8) Error!void {
        if (data.len < tileStateSize(tile)) return error.BufferTooSmall;
        const ts: *TileState = @ptrCast(data.ptr);
        ts.* = .{ .magic = navmesh_state_magic, .version = navmesh_state_version, .ref = nav.tileRef(tile) };
        const ps: [*]PolyState = @ptrCast(@alignCast(data.ptr + common.align8(@sizeOf(TileState))));
        for (tile.polys, 0..) |p, i| ps[i] = .{ .flags = p.flags, .area = p.area() };
    }

    pub fn restoreTileState(nav: *const NavMesh, tile: *MeshTile, data: []align(8) const u8) Error!void {
        if (data.len < tileStateSize(tile)) return error.InvalidParam;
        const ts: *const TileState = @ptrCast(data.ptr);
        if (ts.magic != navmesh_state_magic) return error.WrongMagic;
        if (ts.version != navmesh_state_version) return error.WrongVersion;
        if (ts.ref != nav.tileRef(tile)) return error.InvalidParam;
        const ps: [*]const PolyState = @ptrCast(@alignCast(data.ptr + common.align8(@sizeOf(TileState))));
        for (tile.polys, 0..) |*p, i| {
            p.flags = ps[i].flags;
            p.setArea(ps[i].area);
        }
    }

    // ─── 加瓦片、去瓦片 ───

    /// 加一个瓦片（数据见 builder.createNavMeshData）。last_ref 非 0 时放回原来的位置和盐（编号不变）。
    /// 网格会改数据里动态的部分（连接），数据在移除前别给别的网格用
    pub fn addTile(nav: *NavMesh, data: []align(8) u8, owns_data: bool, last_ref: TileRef) Error!TileRef {
        const header: *MeshHeader = @ptrCast(data.ptr);
        if (header.magic != navmesh_magic) return error.WrongMagic;
        if (header.version != navmesh_version) return error.WrongVersion;
        // 多边形数不能超过编号的位数
        if (nav.poly_bits < common.ilog2(common.nextPow2(@intCast(header.poly_count)))) return error.InvalidParam;
        if (nav.tileAt(header.x, header.y, header.layer) != null) return error.AlreadyOccupied;

        var tile: *MeshTile = undefined;
        if (last_ref == 0) {
            tile = nav.next_free orelse return error.OutOfTiles;
            nav.next_free = tile.next;
            tile.next = null;
        } else {
            // 放回指定的位置（要在空闲链表里），盐也恢复
            const it = nav.decodePolyIdTile(last_ref);
            if (it >= nav.tiles.len) return error.OutOfTiles;
            const target = &nav.tiles[it];
            var prev: ?*MeshTile = null;
            var cur = nav.next_free;
            while (cur) |c| {
                if (c == target) break;
                prev = c;
                cur = c.next;
            }
            if (cur != target) return error.OutOfTiles;
            if (prev) |p| p.next = target.next else nav.next_free = target.next;
            tile = target;
            tile.salt = nav.decodePolyIdSalt(last_ref);
        }

        // 放进位置散列
        const h = computeTileHash(header.x, header.y, nav.tile_lut_mask);
        tile.next = nav.pos_lookup[h];
        nav.pos_lookup[h] = tile;

        bindTileData(tile, data);
        tile.owns_data = owns_data;
        // 连接的空闲链表
        tile.links_free_list = 0;
        for (tile.links, 0..) |*l, i| l.next = @intCast(i + 1);
        if (tile.links.len > 0) tile.links[tile.links.len - 1].next = null_link else tile.links_free_list = null_link;

        nav.connectIntLinks(tile);
        // 离网连接接到起点所在的多边形，瓦片内的终点也接上
        nav.baseOffMeshLinks(tile);
        nav.connectExtOffMeshLinks(tile, tile, null);

        // 和相邻的瓦片连起来
        var neis: [32]*MeshTile = undefined;
        // 同一格的其他层
        var nneis = nav.tilesAt(header.x, header.y, &neis);
        for (neis[0..nneis]) |nei| {
            if (nei == tile) continue;
            nav.connectExtLinks(tile, nei, null);
            nav.connectExtLinks(nei, tile, null);
            nav.connectExtOffMeshLinks(tile, nei, null);
            nav.connectExtOffMeshLinks(nei, tile, null);
        }
        // 8 个方向的邻格
        for (0..8) |si| {
            const side: u32 = @intCast(si);
            nneis = nav.neighbourTilesAt(header.x, header.y, side, &neis);
            for (neis[0..nneis]) |nei| {
                nav.connectExtLinks(tile, nei, side);
                nav.connectExtLinks(nei, tile, common.oppositeTile(side));
                nav.connectExtOffMeshLinks(tile, nei, side);
                nav.connectExtOffMeshLinks(nei, tile, common.oppositeTile(side));
            }
        }
        return nav.tileRef(tile);
    }

    /// 移除瓦片。数据不归网格管时返回它（可以之后再加回来），归网格管的直接释放、返回 null
    pub fn removeTile(nav: *NavMesh, ref: TileRef) Error!?[]align(8) u8 {
        if (ref == 0) return error.InvalidParam;
        const it = nav.decodePolyIdTile(ref);
        if (it >= nav.tiles.len) return error.InvalidParam;
        const tile = &nav.tiles[it];
        if (tile.salt != nav.decodePolyIdSalt(ref)) return error.InvalidParam;
        const header = tile.header orelse return error.InvalidParam;

        // 从位置散列里拿掉
        const h = computeTileHash(header.x, header.y, nav.tile_lut_mask);
        var prev: ?*MeshTile = null;
        var cur = nav.pos_lookup[h];
        while (cur) |c| : (cur = c.next) {
            if (c == tile) {
                if (prev) |p| p.next = c.next else nav.pos_lookup[h] = c.next;
                break;
            }
            prev = c;
        }
        // 断开和邻居的连接
        var neis: [32]*MeshTile = undefined;
        var nneis = nav.tilesAt(header.x, header.y, &neis);
        for (neis[0..nneis]) |nei| {
            if (nei != tile) nav.unconnectLinks(nei, tile);
        }
        for (0..8) |si| {
            nneis = nav.neighbourTilesAt(header.x, header.y, @intCast(si), &neis);
            for (neis[0..nneis]) |nei| nav.unconnectLinks(nei, tile);
        }

        var result: ?[]align(8) u8 = null;
        if (tile.owns_data) nav.gpa.free(tile.data) else result = tile.data;
        const salt = tile.salt;
        tile.* = .{ .salt = salt };
        // 盐加一（不能是 0）
        tile.salt = (tile.salt + 1) & ((@as(u32, 1) << nav.salt_bits) - 1);
        if (tile.salt == 0) tile.salt += 1;
        tile.next = nav.next_free;
        nav.next_free = tile;
        return result;
    }

    // ─── 连接 ───

    /// 邻居瓦片里和线段 va-vb（在 side 那一边）接上的多边形，以及接上的那一段
    fn findConnectingPolys(nav: *const NavMesh, va: V3, vb: V3, tile: ?*const MeshTile, side: u32, con: []PolyRef, conarea: [][2]Real) usize {
        const t = tile orelse return 0;
        const a = slabEndPoints(va, vb, side);
        const apos = slabCoord(va, side);
        const m: u16 = ext_link | @as(u16, @intCast(side));
        var n: usize = 0;
        const base = nav.polyRefBase(t);
        for (t.polys, 0..) |*poly, i| {
            const nv = poly.vert_count;
            for (0..nv) |j| {
                // 不是指向这一边的边
                if (poly.neis[j] != m) continue;
                const vc = t.polyVert(poly, j);
                const vd = t.polyVert(poly, (j + 1) % nv);
                const bpos = slabCoord(vc, side);
                // 离得不够近
                if (@abs(apos - bpos) > 0.01) continue;
                // 两段接上了吗
                const b = slabEndPoints(vc, vd, side);
                if (!overlapSlabs(a[0], a[1], b[0], b[1], 0.01, t.header.?.walkable_climb)) continue;
                if (n < con.len) {
                    conarea[n] = .{ @max(a[0][0], b[0][0]), @min(a[1][0], b[1][0]) };
                    con[n] = base | @as(PolyRef, @intCast(i));
                    n += 1;
                }
                break;
            }
        }
        return n;
    }

    /// 去掉 tile 里指向 target 的连接
    fn unconnectLinks(nav: *const NavMesh, tile: *MeshTile, target: *MeshTile) void {
        const target_num = nav.decodePolyIdTile(nav.tileRef(target));
        for (tile.polys) |*poly| {
            var j = poly.first_link;
            var pj: u32 = null_link;
            while (j != null_link) {
                if (nav.decodePolyIdTile(tile.links[j].ref) == target_num) {
                    const nj = tile.links[j].next;
                    if (pj == null_link) poly.first_link = nj else tile.links[pj].next = nj;
                    freeLink(tile, j);
                    j = nj;
                } else {
                    pj = j;
                    j = tile.links[j].next;
                }
            }
        }
    }

    /// tile 瓦片边上的门口连到 target（side 为 null 是同一格的其他层，看所有方向）
    fn connectExtLinks(nav: *const NavMesh, tile: *MeshTile, target: *MeshTile, side: ?u32) void {
        for (tile.polys) |*poly| {
            const nv = poly.vert_count;
            for (0..nv) |j| {
                // 不是门口
                if (poly.neis[j] & ext_link == 0) continue;
                const dir: u32 = poly.neis[j] & 0xff;
                if (side) |s| {
                    if (dir != s) continue;
                }
                const va = tile.polyVert(poly, j);
                const vb = tile.polyVert(poly, (j + 1) % nv);
                var nei: [4]PolyRef = undefined;
                var neia: [4][2]Real = undefined;
                const nnei = nav.findConnectingPolys(va, vb, target, common.oppositeTile(dir), &nei, &neia);
                for (0..nnei) |k| {
                    // 门口占这条边的哪一段，压成字节
                    var bmin: u8 = 0;
                    var bmax: u8 = 0;
                    const axis: ?usize = if (dir == 0 or dir == 4) 2 else if (dir == 2 or dir == 6) 0 else null;
                    if (axis) |ax| {
                        const va_ax = common.comp(va, ax);
                        const vb_ax = common.comp(vb, ax);
                        var tmin = (neia[k][0] - va_ax) / (vb_ax - va_ax);
                        var tmax = (neia[k][1] - va_ax) / (vb_ax - va_ax);
                        if (tmin > tmax) std.mem.swap(Real, &tmin, &tmax);
                        bmin = @intFromFloat(@round(std.math.clamp(tmin, 0.0, 1.0) * 255.0));
                        bmax = @intFromFloat(@round(std.math.clamp(tmax, 0.0, 1.0) * 255.0));
                    }
                    addLink(tile, poly, nei[k], @intCast(j), @intCast(dir), bmin, bmax);
                }
            }
        }
    }

    /// target 里终点落在 tile（side 那一边）的离网连接接上
    fn connectExtOffMeshLinks(nav: *const NavMesh, tile: *MeshTile, target: *MeshTile, side: ?u32) void {
        const opposite_side: u8 = if (side) |s| @intCast(common.oppositeTile(s)) else 0xff;
        for (target.off_mesh_cons) |*target_con| {
            if (target_con.side != opposite_side) continue;
            const target_poly = &target.polys[target_con.poly];
            // 起点没接上的跳过
            if (target_poly.first_link == null_link) continue;
            const half_extents: V3 = .{ target_con.rad, target.header.?.walkable_climb, target_con.rad };
            // 找终点所在的多边形
            const p: V3 = target_con.pos[3..6].*;
            const found = nav.findNearestPolyInTile(tile, p, half_extents) orelse continue;
            // findNearestPoly 可能太乐观，再确认一下
            if ((found.pt[0] - p[0]) * (found.pt[0] - p[0]) + (found.pt[2] - p[2]) * (found.pt[2] - p[2]) > target_con.rad * target_con.rad) continue;
            // 端点挪到网格上
            target.verts[@as(usize, target_poly.verts[1]) * 3 ..][0..3].* = found.pt;
            // 离网连接 → 终点多边形
            addLink(target, target_poly, found.ref, 1, opposite_side, 0, 0);
            // 双向的：终点多边形 → 离网连接
            if (target_con.flags & offmesh_con_bidir != 0) {
                const land_poly = &tile.polys[nav.decodePolyIdPoly(found.ref)];
                addLink(tile, land_poly, nav.polyRefBase(target) | target_con.poly, 0xff, if (side) |s| @intCast(s) else 0xff, 0, 0);
            }
        }
    }

    /// 瓦片内的连接（倒着建，链表里按边序号从小到大）
    fn connectIntLinks(nav: *const NavMesh, tile: *MeshTile) void {
        const base = nav.polyRefBase(tile);
        for (tile.polys) |*poly| {
            poly.first_link = null_link;
            if (poly.polyType() == .offmesh_connection) continue;
            var j: usize = poly.vert_count;
            while (j > 0) {
                j -= 1;
                // 墙和瓦片边上的门口跳过
                if (poly.neis[j] == 0 or poly.neis[j] & ext_link != 0) continue;
                addLink(tile, poly, base | @as(PolyRef, poly.neis[j] - 1), @intCast(j), 0xff, 0, 0);
            }
        }
    }

    /// 离网连接的起点接到所在的多边形（双向接）
    fn baseOffMeshLinks(nav: *const NavMesh, tile: *MeshTile) void {
        const base = nav.polyRefBase(tile);
        for (tile.off_mesh_cons) |*con| {
            const poly = &tile.polys[con.poly];
            const half_extents: V3 = .{ con.rad, tile.header.?.walkable_climb, con.rad };
            const p: V3 = con.pos[0..3].*;
            const found = nav.findNearestPolyInTile(tile, p, half_extents) orelse continue;
            if ((found.pt[0] - p[0]) * (found.pt[0] - p[0]) + (found.pt[2] - p[2]) * (found.pt[2] - p[2]) > con.rad * con.rad) continue;
            tile.verts[@as(usize, poly.verts[0]) * 3 ..][0..3].* = found.pt;
            addLink(tile, poly, found.ref, 0, 0xff, 0, 0);
            // 起点那头总是连回离网连接
            const land_poly = &tile.polys[nav.decodePolyIdPoly(found.ref)];
            addLink(tile, land_poly, base | con.poly, 0xff, 0xff, 0, 0);
        }
    }

    // ─── 多边形上的点 ───

    /// 细节网格的边上离 pos 最近的点（only_boundary：只看多边形边界上的边）
    fn closestPointOnDetailEdges(tile: *const MeshTile, poly: *const Poly, pos: V3, only_boundary: bool) V3 {
        const pd = &tile.detail_meshes[tile.polyIndex(poly)];
        var dmin: Real = common.flt_max;
        var tmin: Real = 0;
        var pmin: V3 = undefined;
        var pmax: V3 = undefined;
        const any_boundary_edge = (detail_edge_boundary << 0) | (detail_edge_boundary << 2) | (detail_edge_boundary << 4);
        for (0..pd.tri_count) |i| {
            const tris = tile.detail_tris[(pd.tri_base + i) * 4 ..][0..4];
            if (only_boundary and tris[3] & any_boundary_edge == 0) continue;
            var v: [3]V3 = undefined;
            for (0..3) |j| v[j] = tile.detailVert(poly, pd, tris[j]);
            var j: usize = 2;
            for (0..3) |k| {
                defer j = k;
                // 只看边界边时跳过内部边；内部边两个三角形都有，只看一次
                if (detailTriEdgeFlags(tris[3], @intCast(j)) & detail_edge_boundary == 0 and (only_boundary or tris[j] < tris[k])) continue;
                var t: Real = undefined;
                const d = common.distancePtSegSqr2D(pos, v[j], v[k], &t);
                if (d < dmin) {
                    dmin = d;
                    tmin = t;
                    pmin = v[j];
                    pmax = v[k];
                }
            }
        }
        return common.vlerp(pmin, pmax, tmin);
    }

    /// pos 在多边形的 xz 投影里时，细节网格在那里的高度（离网连接没有高度）
    pub fn polyHeight(tile: *const MeshTile, poly: *const Poly, pos: V3) ?Real {
        if (poly.polyType() == .offmesh_connection) return null;
        const pd = &tile.detail_meshes[tile.polyIndex(poly)];
        var verts: [verts_per_polygon * 3]Real = undefined;
        const nv = poly.vert_count;
        for (0..nv) |i| verts[i * 3 ..][0..3].* = tile.polyVert(poly, i);
        if (!common.pointInPolygon(pos, &verts, nv)) return null;
        // 落在哪个细节三角形上
        for (0..pd.tri_count) |j| {
            const t = tile.detail_tris[(pd.tri_base + j) * 4 ..][0..4];
            if (common.closestHeightPointTriangle(pos, tile.detailVert(poly, pd, t[0]), tile.detailVert(poly, pd, t[1]), tile.detailVert(poly, pd, t[2]))) |h| return h;
        }
        // 都没落上（三角形退化或数值误差）：点在边上，取最近的边
        return closestPointOnDetailEdges(tile, poly, pos, false)[1];
    }

    pub const ClosestPoint = struct { pt: V3, over_poly: bool };

    /// 多边形上离 pos 最近的点（over_poly：pos 在多边形的 xz 投影里）
    pub fn closestPointOnPoly(nav: *const NavMesh, ref: PolyRef, pos: V3) ClosestPoint {
        const tp = nav.tileAndPolyByRefUnsafe(ref);
        if (polyHeight(tp.tile, tp.poly, pos)) |h| return .{ .pt = .{ pos[0], h, pos[2] }, .over_poly = true };
        // 离网连接没有细节网格
        if (tp.poly.polyType() == .offmesh_connection) {
            const v0 = tp.tile.polyVert(tp.poly, 0);
            const v1 = tp.tile.polyVert(tp.poly, 1);
            var t: Real = undefined;
            _ = common.distancePtSegSqr2D(pos, v0, v1, &t);
            return .{ .pt = common.vlerp(v0, v1, t), .over_poly = false };
        }
        return .{ .pt = closestPointOnDetailEdges(tp.tile, tp.poly, pos, true), .over_poly = false };
    }

    const Nearest = struct { ref: PolyRef, pt: V3 };

    /// 瓦片里离 center 最近的多边形（在 half_extents 范围里找）
    fn findNearestPolyInTile(nav: *const NavMesh, tile: *const MeshTile, center: V3, half_extents: V3) ?Nearest {
        const bmin = common.vsub(center, half_extents);
        const bmax = common.vadd(center, half_extents);
        var polys: [128]PolyRef = undefined;
        const poly_count = nav.queryPolygonsInTile(tile, bmin, bmax, &polys);
        var nearest: ?Nearest = null;
        var nearest_distance_sqr: Real = common.flt_max;
        for (polys[0..poly_count]) |ref| {
            const cp = nav.closestPointOnPoly(ref, center);
            // 在多边形正上方、高度差不超过台阶时优先它，而不是直线最近的
            const diff = common.vsub(center, cp.pt);
            var d: Real = undefined;
            if (cp.over_poly) {
                d = @abs(diff[1]) - tile.header.?.walkable_climb;
                d = if (d > 0) d * d else 0;
            } else {
                d = common.vlenSqr(diff);
            }
            if (d < nearest_distance_sqr) {
                nearest = .{ .ref = ref, .pt = cp.pt };
                nearest_distance_sqr = d;
            }
        }
        return nearest;
    }

    /// 瓦片里包围盒和 [qmin, qmax] 重叠的多边形（有 BV 树就用树）
    pub fn queryPolygonsInTile(nav: *const NavMesh, tile: *const MeshTile, qmin: V3, qmax: V3, out: []PolyRef) usize {
        const header = tile.header.?;
        const base = nav.polyRefBase(tile);
        var n: usize = 0;
        if (tile.bv_tree.len > 0) {
            const b = quantizeQueryBox(header, qmin, qmax);
            var i: usize = 0;
            while (i < tile.bv_tree.len) {
                const node = &tile.bv_tree[i];
                const overlap = common.overlapQuantBounds(b[0], b[1], node.bmin, node.bmax);
                const is_leaf = node.i >= 0;
                if (is_leaf and overlap and n < out.len) {
                    out[n] = base | @as(PolyRef, @intCast(node.i));
                    n += 1;
                }
                if (overlap or is_leaf) i += 1 else i += @intCast(-node.i);
            }
            return n;
        }
        for (tile.polys, 0..) |*p, i| {
            // 不返回离网连接
            if (p.polyType() == .offmesh_connection) continue;
            var bmin = tile.polyVert(p, 0);
            var bmax = bmin;
            for (1..p.vert_count) |j| {
                bmin = common.vmin(bmin, tile.polyVert(p, j));
                bmax = common.vmax(bmax, tile.polyVert(p, j));
            }
            if (common.overlapBounds(qmin, qmax, bmin, bmax) and n < out.len) {
                out[n] = base | @as(PolyRef, @intCast(i));
                n += 1;
            }
        }
        return n;
    }
};

/// 查询框夹到瓦片包围盒里、量化成 BV 树的坐标（min 取偶、max 取奇）
pub fn quantizeQueryBox(header: *const MeshHeader, qmin: V3, qmax: V3) [2][3]u16 {
    const tbmin = header.bmin;
    const tbmax = header.bmax;
    const qfac = header.bv_quant_factor;
    var out: [2][3]u16 = undefined;
    inline for (0..3) |k| {
        const mn = std.math.clamp(qmin[k], tbmin[k], tbmax[k]) - tbmin[k];
        const mx = std.math.clamp(qmax[k], tbmin[k], tbmax[k]) - tbmin[k];
        out[0][k] = @as(u16, @intFromFloat(qfac * mn)) & 0xfffe;
        out[1][k] = @as(u16, @intFromFloat(qfac * mx + 1)) | 1;
    }
    return out;
}

comptime {
    // 瓦片数据是一块按 8 字节对齐的字节（坐标是 f64，docs/design/precision.md），各段按 8 字节对齐排；
    // 各段的 extern 结构体对齐都不能超过 8。布局和 C++ 版不再一样（对照层已删）
    for ([_]type{ Poly, PolyDetail, Link, BVNode, OffMeshConnection, MeshHeader }) |T| std.debug.assert(@alignOf(T) <= 8);
}
