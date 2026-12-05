//! 从 Recast 的多边形网格、细节网格和离网连接建瓦片数据（上游 dtCreateNavMeshData）：顶点换成世界坐标、
//! 门口边换成 Detour 的方向编码、细节顶点去掉和多边形重复的、建 BV 树、只存起点在瓦片里的离网连接。
//! 移植自 recastnavigation 9f4ce64 Detour/Source/DetourNavMeshBuilder.cpp（zlib）。
//!
//! 和上游不同（自己定的）：BV 树的划分用稳定排序（上游 qsort 不稳定，相同坐标的多边形顺序和平台有关）；
//! 输入用切片，数量从切片长度来；不做字节序转换（只用这台机器）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const common = @import("common.zig");
const nm = @import("nav_mesh.zig");
const Allocator = std.mem.Allocator;
const V3 = common.V3;

const mesh_null_idx: u16 = 0xffff;

/// 建瓦片数据的输入（上游 dtNavMeshCreateParams）
pub const CreateParams = struct {
    /// 多边形网格的顶点（格坐标）[3 × 顶点数]
    verts: []const u16,
    /// 多边形和邻接 [多边形数 × 2 × nvp]（rcPolyMesh 的格式）
    polys: []const u16,
    poly_flags: []const u16,
    poly_areas: []const u8,
    nvp: usize,
    /// 细节网格（可选）：每个多边形 4 个数 [顶点起点, 顶点数, 三角形起点, 三角形数]
    detail_meshes: ?[]const u32 = null,
    detail_verts: []const Real = &.{},
    detail_tris: []const u8 = &.{},
    /// 离网连接（可选）：端点 [ax ay az bx by bz] × 个数
    off_mesh_con_verts: []const Real = &.{},
    off_mesh_con_rad: []const Real = &.{},
    off_mesh_con_flags: []const u16 = &.{},
    off_mesh_con_areas: []const u8 = &.{},
    /// 0 是只能从 A 到 B，offmesh_con_bidir 是双向
    off_mesh_con_dir: []const u8 = &.{},
    off_mesh_con_user_id: []const u32 = &.{},
    user_id: u32 = 0,
    tile_x: i32 = 0,
    tile_y: i32 = 0,
    tile_layer: i32 = 0,
    bmin: V3,
    bmax: V3,
    walkable_height: Real,
    walkable_radius: Real,
    walkable_climb: Real,
    cs: Real,
    ch: Real,
    /// 建 BV 树（分层的网格一般不用）
    build_bv_tree: bool = true,

    fn polyCount(p: CreateParams) usize {
        return p.poly_areas.len;
    }
    fn vertCount(p: CreateParams) usize {
        return p.verts.len / 3;
    }
};

pub const Error = Allocator.Error || error{InvalidParam};

const BVItem = struct {
    bmin: [3]u16,
    bmax: [3]u16,
    i: i32,
};

fn calcExtends(items: []const BVItem) [2][3]u16 {
    var bmin = items[0].bmin;
    var bmax = items[0].bmax;
    for (items[1..]) |it| {
        for (0..3) |k| {
            if (it.bmin[k] < bmin[k]) bmin[k] = it.bmin[k];
            if (it.bmax[k] > bmax[k]) bmax[k] = it.bmax[k];
        }
    }
    return .{ bmin, bmax };
}

fn longestAxis(x: u16, y: u16, z: u16) usize {
    var axis: usize = 0;
    var max_val = x;
    if (y > max_val) {
        axis = 1;
        max_val = y;
    }
    if (z > max_val) axis = 2;
    return axis;
}

/// 按最长轴对半分，深度优先写节点；内部节点的 i 是 −(子树节点数)
fn subdivide(items: []BVItem, imin: usize, imax: usize, cur_node: *usize, nodes: []nm.BVNode) void {
    const inum = imax - imin;
    const icur = cur_node.*;
    const node = &nodes[cur_node.*];
    cur_node.* += 1;
    if (inum == 1) {
        node.* = .{ .bmin = items[imin].bmin, .bmax = items[imin].bmax, .i = items[imin].i };
        return;
    }
    const ext = calcExtends(items[imin..imax]);
    node.bmin = ext[0];
    node.bmax = ext[1];
    const axis = longestAxis(node.bmax[0] - node.bmin[0], node.bmax[1] - node.bmin[1], node.bmax[2] - node.bmin[2]);
    std.sort.block(BVItem, items[imin..imax], axis, struct {
        fn lt(ax: usize, a: BVItem, b: BVItem) bool {
            return a.bmin[ax] < b.bmin[ax];
        }
    }.lt);
    const isplit = imin + inum / 2;
    subdivide(items, imin, isplit, cur_node, nodes);
    subdivide(items, isplit, imax, cur_node, nodes);
    node.i = -@as(i32, @intCast(cur_node.* - icur));
}

fn quantize(v: Real) u16 {
    const i: i32 = @intFromFloat(v);
    return @intCast(std.math.clamp(i, 0, 0xffff));
}

fn createBVTree(gpa: Allocator, params: CreateParams, nodes: []nm.BVNode) Allocator.Error!usize {
    const quant_factor = 1 / params.cs;
    const items = try gpa.alloc(BVItem, params.polyCount());
    defer gpa.free(items);
    for (items, 0..) |*it, i| {
        it.i = @intCast(i);
        if (params.detail_meshes) |dm| {
            // 有细节网格就用细节顶点算包围盒（三个方向都按 cs 量化）
            const vb = dm[i * 4];
            const ndv = dm[i * 4 + 1];
            var bmin = common.vert(params.detail_verts, vb);
            var bmax = bmin;
            for (1..ndv) |j| {
                bmin = common.vmin(bmin, common.vert(params.detail_verts, vb + j));
                bmax = common.vmax(bmax, common.vert(params.detail_verts, vb + j));
            }
            inline for (0..3) |k| {
                it.bmin[k] = quantize((bmin[k] - params.bmin[k]) * quant_factor);
                it.bmax[k] = quantize((bmax[k] - params.bmin[k]) * quant_factor);
            }
        } else {
            const p = params.polys[i * params.nvp * 2 ..];
            it.bmin = params.verts[@as(usize, p[0]) * 3 ..][0..3].*;
            it.bmax = it.bmin;
            for (1..params.nvp) |j| {
                if (p[j] == mesh_null_idx) break;
                const v = params.verts[@as(usize, p[j]) * 3 ..][0..3];
                for (0..3) |k| {
                    if (v[k] < it.bmin[k]) it.bmin[k] = v[k];
                    if (v[k] > it.bmax[k]) it.bmax[k] = v[k];
                }
            }
            // y 换成 cs 的单位
            it.bmin[1] = @intFromFloat(@floor(@as(Real, @floatFromInt(it.bmin[1])) * params.ch / params.cs));
            it.bmax[1] = @intFromFloat(@ceil(@as(Real, @floatFromInt(it.bmax[1])) * params.ch / params.cs));
        }
    }
    var cur_node: usize = 0;
    subdivide(items, 0, items.len, &cur_node, nodes);
    return cur_node;
}

/// 离网连接的端点在瓦片外的哪一边（8 个方向；在瓦片里是 0xff）
fn classifyOffMeshPoint(pt: V3, bmin: V3, bmax: V3) u8 {
    const xp: u8 = 1 << 0;
    const zp: u8 = 1 << 1;
    const xm: u8 = 1 << 2;
    const zm: u8 = 1 << 3;
    var outcode: u8 = 0;
    if (pt[0] >= bmax[0]) outcode |= xp;
    if (pt[2] >= bmax[2]) outcode |= zp;
    if (pt[0] < bmin[0]) outcode |= xm;
    if (pt[2] < bmin[2]) outcode |= zm;
    return switch (outcode) {
        xp => 0,
        xp | zp => 1,
        zp => 2,
        xm | zp => 3,
        xm => 4,
        xm | zm => 5,
        zm => 6,
        xp | zm => 7,
        else => 0xff,
    };
}

fn polyVertCount(p: []const u16, nvp: usize) usize {
    for (0..nvp) |j| {
        if (p[j] == mesh_null_idx) return j;
    }
    return nvp;
}

/// 建瓦片数据（上游 dtCreateNavMeshData）。返回的数据用 gpa 分配，交给 NavMesh.addTile
pub fn createNavMeshData(gpa: Allocator, params: CreateParams) Error![]align(8) u8 {
    const nvp = params.nvp;
    const poly_count = params.polyCount();
    const vert_count = params.vertCount();
    if (nvp > nm.verts_per_polygon) return error.InvalidParam;
    if (vert_count >= 0xffff) return error.InvalidParam;
    if (vert_count == 0 or poly_count == 0) return error.InvalidParam;
    const off_mesh_con_count = params.off_mesh_con_rad.len;

    // 离网连接的端点在哪一边；只存起点在瓦片里的
    const off_mesh_con_class = try gpa.alloc(u8, off_mesh_con_count * 2);
    defer gpa.free(off_mesh_con_class);
    var stored_off_mesh_con_count: usize = 0;
    var off_mesh_con_link_count: usize = 0;
    if (off_mesh_con_count > 0) {
        // 紧的高度范围，筛掉碰不到网格的起点
        var hmin: Real = common.flt_max;
        var hmax: Real = -common.flt_max;
        if (params.detail_verts.len > 0) {
            for (0..params.detail_verts.len / 3) |i| {
                const h = params.detail_verts[i * 3 + 1];
                hmin = @min(hmin, h);
                hmax = @max(hmax, h);
            }
        } else {
            for (0..vert_count) |i| {
                const h = params.bmin[1] + @as(Real, @floatFromInt(params.verts[i * 3 + 1])) * params.ch;
                hmin = @min(hmin, h);
                hmax = @max(hmax, h);
            }
        }
        hmin -= params.walkable_climb;
        hmax += params.walkable_climb;
        var bmin = params.bmin;
        var bmax = params.bmax;
        bmin[1] = hmin;
        bmax[1] = hmax;
        for (0..off_mesh_con_count) |i| {
            const p0 = common.vert(params.off_mesh_con_verts, i * 2);
            const p1 = common.vert(params.off_mesh_con_verts, i * 2 + 1);
            off_mesh_con_class[i * 2] = classifyOffMeshPoint(p0, bmin, bmax);
            off_mesh_con_class[i * 2 + 1] = classifyOffMeshPoint(p1, bmin, bmax);
            // 起点高度碰不到网格的不要
            if (off_mesh_con_class[i * 2] == 0xff and (p0[1] < bmin[1] or p0[1] > bmax[1])) off_mesh_con_class[i * 2] = 0;
            // 要给离网连接留多少连接
            if (off_mesh_con_class[i * 2] == 0xff) off_mesh_con_link_count += 1;
            if (off_mesh_con_class[i * 2 + 1] == 0xff) off_mesh_con_link_count += 1;
            if (off_mesh_con_class[i * 2] == 0xff) stored_off_mesh_con_count += 1;
        }
    }

    // 离网连接存成多边形
    const tot_poly_count = poly_count + stored_off_mesh_con_count;
    const tot_vert_count = vert_count + stored_off_mesh_con_count * 2;

    // 瓦片边上的门口边
    var edge_count: usize = 0;
    var portal_count: usize = 0;
    for (0..poly_count) |i| {
        const p = params.polys[i * 2 * nvp ..];
        for (0..nvp) |j| {
            if (p[j] == mesh_null_idx) break;
            edge_count += 1;
            if (p[nvp + j] & 0x8000 != 0 and p[nvp + j] & 0xf != 0xf) portal_count += 1;
        }
    }
    const max_link_count = edge_count + portal_count * 2 + off_mesh_con_link_count * 2;

    // 细节网格独有的顶点
    var unique_detail_vert_count: usize = 0;
    var detail_tri_count: usize = 0;
    if (params.detail_meshes) |dm| {
        detail_tri_count = params.detail_tris.len / 4;
        for (0..poly_count) |i| {
            unique_detail_vert_count += dm[i * 4 + 1] - polyVertCount(params.polys[i * nvp * 2 ..], nvp);
        }
    } else {
        // 没有细节网格：把多边形切成三角形当细节网格
        for (0..poly_count) |i| detail_tri_count += polyVertCount(params.polys[i * nvp * 2 ..], nvp) - 2;
    }

    // n 个叶子的满二叉树正好 2n − 1 个节点（上游留 2n 个，多出的全 0 节点遍历时是「多边形 0、包围盒在瓦片原点」的叶子）
    const bv_node_count: usize = if (params.build_bv_tree and poly_count > 0) poly_count * 2 - 1 else 0;
    const header_value: nm.MeshHeader = .{
        .magic = nm.navmesh_magic,
        .version = nm.navmesh_version,
        .x = params.tile_x,
        .y = params.tile_y,
        .layer = params.tile_layer,
        .user_id = params.user_id,
        .poly_count = @intCast(tot_poly_count),
        .vert_count = @intCast(tot_vert_count),
        .max_link_count = @intCast(max_link_count),
        .detail_mesh_count = @intCast(poly_count),
        .detail_vert_count = @intCast(unique_detail_vert_count),
        .detail_tri_count = @intCast(detail_tri_count),
        .bv_node_count = @intCast(bv_node_count),
        .off_mesh_con_count = @intCast(stored_off_mesh_con_count),
        .off_mesh_base = @intCast(poly_count),
        .walkable_height = params.walkable_height,
        .walkable_radius = params.walkable_radius,
        .walkable_climb = params.walkable_climb,
        .bmin = params.bmin,
        .bmax = params.bmax,
        .bv_quant_factor = 1.0 / params.cs,
    };
    const layout = nm.DataLayout.of(header_value);
    const data = try gpa.alignedAlloc(u8, .@"8", layout.total());
    errdefer gpa.free(data);
    @memset(data, 0);

    // 借 MeshTile 的解析拿到各段（连接段留着全 0，加载时建）
    var tile: nm.MeshTile = .{};
    const header: *nm.MeshHeader = @ptrCast(data.ptr);
    header.* = header_value;
    nm.bindTileData(&tile, data);

    const off_mesh_verts_base = vert_count;
    const off_mesh_poly_base = poly_count;

    // 顶点：网格的
    for (0..vert_count) |i| {
        const iv = params.verts[i * 3 ..][0..3];
        tile.verts[i * 3] = params.bmin[0] + @as(Real, @floatFromInt(iv[0])) * params.cs;
        tile.verts[i * 3 + 1] = params.bmin[1] + @as(Real, @floatFromInt(iv[1])) * params.ch;
        tile.verts[i * 3 + 2] = params.bmin[2] + @as(Real, @floatFromInt(iv[2])) * params.cs;
    }
    // 离网连接的
    var n: usize = 0;
    for (0..off_mesh_con_count) |i| {
        if (off_mesh_con_class[i * 2] != 0xff) continue;
        @memcpy(tile.verts[(off_mesh_verts_base + n * 2) * 3 ..][0..6], params.off_mesh_con_verts[i * 6 ..][0..6]);
        n += 1;
    }

    // 多边形：网格的
    for (0..poly_count) |i| {
        const src = params.polys[i * nvp * 2 ..];
        const p = &tile.polys[i];
        p.vert_count = 0;
        p.flags = params.poly_flags[i];
        p.setArea(params.poly_areas[i]);
        p.setType(.ground);
        for (0..nvp) |j| {
            if (src[j] == mesh_null_idx) break;
            p.verts[j] = src[j];
            if (src[nvp + j] & 0x8000 != 0) {
                // 边界或门口
                p.neis[j] = switch (src[nvp + j] & 0xf) {
                    0xf => 0, // 边界
                    0 => nm.ext_link | 4, // x- 门口
                    1 => nm.ext_link | 2, // z+ 门口
                    2 => nm.ext_link | 0, // x+ 门口
                    3 => nm.ext_link | 6, // z- 门口
                    else => p.neis[j], // 上游不改（保持 0）
                };
            } else {
                // 瓦片内的邻居
                p.neis[j] = src[nvp + j] + 1;
            }
            p.vert_count += 1;
        }
    }
    // 离网连接的
    n = 0;
    for (0..off_mesh_con_count) |i| {
        if (off_mesh_con_class[i * 2] != 0xff) continue;
        const p = &tile.polys[off_mesh_poly_base + n];
        p.vert_count = 2;
        p.verts[0] = @intCast(off_mesh_verts_base + n * 2);
        p.verts[1] = @intCast(off_mesh_verts_base + n * 2 + 1);
        p.flags = params.off_mesh_con_flags[i];
        p.setArea(params.off_mesh_con_areas[i]);
        p.setType(.offmesh_connection);
        n += 1;
    }

    // 细节网格：每个子网格的前几个顶点和多边形顶点一样，不存，用多边形的
    if (params.detail_meshes) |dm| {
        var vbase: u16 = 0;
        for (0..poly_count) |i| {
            const dtl = &tile.detail_meshes[i];
            const vb = dm[i * 4];
            const ndv = dm[i * 4 + 1];
            const nv = tile.polys[i].vert_count;
            dtl.vert_base = vbase;
            dtl.vert_count = @intCast(ndv - nv);
            dtl.tri_base = dm[i * 4 + 2];
            dtl.tri_count = @intCast(dm[i * 4 + 3]);
            if (ndv - nv > 0) {
                @memcpy(tile.detail_verts[@as(usize, vbase) * 3 ..][0 .. (ndv - nv) * 3], params.detail_verts[(vb + nv) * 3 ..][0 .. (ndv - nv) * 3]);
                vbase += @intCast(ndv - nv);
            }
        }
        @memcpy(tile.detail_tris[0..params.detail_tris.len], params.detail_tris);
    } else {
        // 把多边形切成扇形三角形（局部序号）
        var tbase: usize = 0;
        for (0..poly_count) |i| {
            const dtl = &tile.detail_meshes[i];
            const nv = tile.polys[i].vert_count;
            dtl.vert_base = 0;
            dtl.vert_count = 0;
            dtl.tri_base = @intCast(tbase);
            dtl.tri_count = nv - 2;
            for (2..nv) |j| {
                const t = tile.detail_tris[tbase * 4 ..][0..4];
                t[0] = 0;
                t[1] = @intCast(j - 1);
                t[2] = @intCast(j);
                // 在多边形边界上的边各一位
                t[3] = 1 << 2;
                if (j == 2) t[3] |= 1 << 0;
                if (j == nv - 1) t[3] |= 1 << 4;
                tbase += 1;
            }
        }
    }

    if (bv_node_count > 0) {
        const built = try createBVTree(gpa, params, tile.bv_tree);
        std.debug.assert(built == bv_node_count);
    }

    // 离网连接
    n = 0;
    for (0..off_mesh_con_count) |i| {
        if (off_mesh_con_class[i * 2] != 0xff) continue;
        const con = &tile.off_mesh_cons[n];
        con.poly = @intCast(off_mesh_poly_base + n);
        con.pos = params.off_mesh_con_verts[i * 6 ..][0..6].*;
        con.rad = params.off_mesh_con_rad[i];
        con.flags = if (params.off_mesh_con_dir[i] != 0) nm.offmesh_con_bidir else 0;
        con.side = off_mesh_con_class[i * 2 + 1];
        if (params.off_mesh_con_user_id.len > 0) con.user_id = params.off_mesh_con_user_id[i];
        n += 1;
    }
    return data;
}

