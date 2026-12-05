//! 导航网格上的查询（上游 dtNavMeshQuery）：找最近的多边形、A* 找路（整次和分片、任意角度）、拉直路径、
//! 沿表面移动、射线、按圆 / 凸多边形的 Dijkstra 搜索、局部邻域、到墙的距离、墙段、随机点。
//! 移植自 recastnavigation 9f4ce64 Detour/Include/DetourNavMeshQuery.h、Detour/Source/DetourNavMeshQuery.cpp（zlib）。
//!
//! 和上游不同（自己定的）：失败走 Zig 错误，「缓冲区不够」「节点用完」「结果不完整」这类细节放进结果的 Detail；
//! 输出缓冲区用切片（容量就是长度）；过滤器是普通结构体（区域代价 + 包含 / 排除标志，和上游默认实现一样）；
//! 随机数由调用方给（`rng.next()` 返回 [0, 1) 的 Real）。
//! 修了上游的问题：findPolysAroundCircle / findPolysAroundShape / findLocalNeighbourhood / findRandomPointAroundCircle
//! 里 `if (!getPortalPoints(...)) continue;` 永远不跳过（dtStatus 不会是 0），失败时用了没初始化的端点；这里失败就跳过。
const std = @import("std");
const Real = @import("../real.zig").Real;
const common = @import("common.zig");
const nm = @import("nav_mesh.zig");
const node_mod = @import("node.zig");
const Allocator = std.mem.Allocator;
const V3 = common.V3;
const PolyRef = nm.PolyRef;
const Poly = nm.Poly;
const MeshTile = nm.MeshTile;
const NavMesh = nm.NavMesh;
const Node = node_mod.Node;
const NodePool = node_mod.NodePool;
const NodeQueue = node_mod.NodeQueue;
const flag_open = node_mod.flag_open;
const flag_closed = node_mod.flag_closed;
const flag_parent_detached = node_mod.flag_parent_detached;

/// 搜索的启发式系数
const h_scale: Real = 0.999;
/// 任意角度寻路时射线的长度上限（角色半径的倍数）
pub const ray_cast_limit_proportions: Real = 50.0;

/// 拉直路径的点标志
pub const straightpath_start: u8 = 0x01;
pub const straightpath_end: u8 = 0x02;
pub const straightpath_offmesh_connection: u8 = 0x04;
/// 拉直路径的选项：区域变化的边上加点 / 每条边上都加点
pub const straightpath_area_crossings: u32 = 0x01;
pub const straightpath_all_crossings: u32 = 0x02;
/// 分片寻路的选项：用射线抄近路（任意角度）
pub const findpath_any_angle: u32 = 0x02;
/// 射线的选项：算沿射线走的代价
pub const raycast_use_costs: u32 = 0x01;

pub const Error = Allocator.Error || error{
    /// 参数无效（编号无效、位置不是有限数、缓冲区为空……）
    InvalidParam,
    /// 查询没有结果（没有可走的多边形、分片寻路失败）
    Failed,
};

/// 结果的细节（上游 dtStatus 的细节位）
pub const Detail = struct {
    /// 结果缓冲区放不下全部
    buffer_too_small: bool = false,
    /// 搜索节点用完了
    out_of_nodes: bool = false,
    /// 没走到终点，返回最接近的
    partial_result: bool = false,

    fn merge(a: Detail, b: Detail) Detail {
        return .{ .buffer_too_small = a.buffer_too_small or b.buffer_too_small, .out_of_nodes = a.out_of_nodes or b.out_of_nodes, .partial_result = a.partial_result or b.partial_result };
    }
    fn any(d: Detail) bool {
        return d.buffer_too_small or d.out_of_nodes or d.partial_result;
    }
};

/// 多边形过滤和代价（上游 dtQueryFilter 的默认实现）：标志含 include 的任一位、不含 exclude 的任何一位才能走；
/// 代价是距离 × 当前多边形区域的代价
pub const QueryFilter = struct {
    area_cost: [nm.max_areas]Real = @splat(1.0),
    include_flags: u16 = 0xffff,
    exclude_flags: u16 = 0,

    pub fn passFilter(f: *const QueryFilter, poly: *const Poly) bool {
        return (poly.flags & f.include_flags) != 0 and (poly.flags & f.exclude_flags) == 0;
    }

    /// 在 cur_poly 里从 pa 走到 pb 的代价
    pub fn cost(f: *const QueryFilter, pa: V3, pb: V3, cur_poly: *const Poly) Real {
        return common.vdist(pa, pb) * f.area_cost[cur_poly.area()];
    }
};

pub const CountResult = struct { count: usize, detail: Detail = .{} };

pub const Nearest = struct {
    /// 0 是范围里没有多边形（这时 pt、over_poly 没意义）
    ref: PolyRef = 0,
    pt: V3 = .{ 0, 0, 0 },
    over_poly: bool = false,
};

pub const RandomPoint = struct { ref: PolyRef, pt: V3, detail: Detail = .{} };

pub const RaycastHit = struct {
    /// 碰到墙的参数（没碰到是 flt_max）
    t: Real = 0,
    /// 碰到的墙的法线
    hit_normal: V3 = .{ 0, 0, 0 },
    /// 最后一个多边形上碰到的边
    hit_edge_index: i32 = 0,
    /// 经过的多边形数（写在传进来的 path 里）
    path_count: usize = 0,
    /// 碰到墙之前的代价（选项 raycast_use_costs）
    path_cost: Real = 0,
    detail: Detail = .{},
};

pub const MoveResult = struct { pos: V3, visited_count: usize, detail: Detail = .{} };

pub const WallHit = struct {
    /// 到最近的墙的距离（范围里没有墙时等于半径，这时 pos、normal 没意义）
    dist: Real,
    pos: V3,
    /// 从墙上的点指向中心的单位向量
    normal: V3,
    detail: Detail = .{},
};

/// Dijkstra 搜索的输出（各数组可选；最多 max 个）
pub const SearchOut = struct {
    refs: ?[]PolyRef = null,
    parents: ?[]PolyRef = null,
    costs: ?[]Real = null,
    max: usize,
};

/// 拉直路径的输出（flags、refs 可选；容量是 points 的长度）
pub const StraightPathOut = struct {
    points: []V3,
    flags: ?[]u8 = null,
    refs: ?[]PolyRef = null,
};

pub const SlicedState = enum { failure, in_progress, success };

pub const SlicedStatus = struct { state: SlicedState, detail: Detail = .{}, done_iters: usize = 0 };

const Portal = struct { left: V3, right: V3 };

/// 分片寻路的状态
const SlicedQuery = struct {
    state: SlicedState = .failure,
    detail: Detail = .{},
    last_best_node: ?*Node = null,
    last_best_node_cost: Real = 0,
    start_ref: PolyRef = 0,
    end_ref: PolyRef = 0,
    start_pos: V3 = .{ 0, 0, 0 },
    end_pos: V3 = .{ 0, 0, 0 },
    filter: QueryFilter = .{},
    options: u32 = 0,
    raycast_limit_sqr: Real = 0,
};

pub const Query = struct {
    gpa: Allocator,
    nav: *const NavMesh,
    node_pool: NodePool,
    /// 小搜索（沿表面移动、局部邻域）用的
    tiny_node_pool: NodePool,
    open_list: NodeQueue,
    sliced: SlicedQuery = .{},

    /// max_nodes：搜索节点数（0 < 值 < 65535）
    pub fn init(gpa: Allocator, nav: *const NavMesh, max_nodes: usize) Error!Query {
        if (max_nodes == 0 or max_nodes >= node_mod.null_idx or max_nodes > (1 << node_mod.parent_bits) - 1) return error.InvalidParam;
        var node_pool = try NodePool.init(gpa, max_nodes, @max(1, common.nextPow2(@intCast(max_nodes / 4))));
        errdefer node_pool.deinit(gpa);
        var tiny = try NodePool.init(gpa, 64, 32);
        errdefer tiny.deinit(gpa);
        const open_list = try NodeQueue.init(gpa, max_nodes);
        return .{ .gpa = gpa, .nav = nav, .node_pool = node_pool, .tiny_node_pool = tiny, .open_list = open_list };
    }

    pub fn deinit(q: *Query) void {
        q.node_pool.deinit(q.gpa);
        q.tiny_node_pool.deinit(q.gpa);
        q.open_list.deinit(q.gpa);
        q.* = undefined;
    }

    // ─── 随机点 ───

    fn polyArea(tile: *const MeshTile, poly: *const Poly) Real {
        var a: Real = 0.0;
        for (2..poly.vert_count) |j| a += common.triArea2D(tile.polyVert(poly, 0), tile.polyVert(poly, j - 1), tile.polyVert(poly, j));
        return a;
    }

    fn randomPointInPoly(q: *const Query, ref: PolyRef, tile: *const MeshTile, poly: *const Poly, rng: anytype) V3 {
        var verts: [3 * nm.verts_per_polygon]Real = undefined;
        var areas: [nm.verts_per_polygon]Real = undefined;
        for (0..poly.vert_count) |j| verts[j * 3 ..][0..3].* = tile.polyVert(poly, j);
        const s = rng.next();
        const t = rng.next();
        const pt = common.randomPointInConvexPoly(&verts, poly.vert_count, &areas, s, t);
        return q.nav.closestPointOnPoly(ref, pt).pt;
    }

    /// 网格上的随机点：随机选瓦片，再按面积随机选多边形（上游 findRandomPoint）
    pub fn findRandomPoint(q: *const Query, filter: *const QueryFilter, rng: anytype) Error!RandomPoint {
        // 蓄水池抽样选一个瓦片（假定瓦片面积差不多）
        var tile: ?*const MeshTile = null;
        var tsum: Real = 0.0;
        for (q.nav.tiles) |*t| {
            if (t.header == null) continue;
            const area: Real = 1.0;
            tsum += area;
            const u = rng.next();
            if (u * tsum <= area) tile = t;
        }
        const tl = tile orelse return error.Failed;
        // 按面积抽多边形
        var poly: ?*const Poly = null;
        var poly_ref: PolyRef = 0;
        const base = q.nav.polyRefBase(tl);
        var area_sum: Real = 0.0;
        for (tl.polys, 0..) |*p, i| {
            if (p.polyType() != .ground) continue; // 不要离网连接
            if (!filter.passFilter(p)) continue;
            const pa = polyArea(tl, p);
            area_sum += pa;
            const u = rng.next();
            if (u * area_sum <= pa) {
                poly = p;
                poly_ref = base | @as(PolyRef, @intCast(i));
            }
        }
        const pl = poly orelse return error.Failed;
        return .{ .ref = poly_ref, .pt = q.randomPointInPoly(poly_ref, tl, pl, rng) };
    }

    /// start_ref 附近（Dijkstra 能走到、离中心不超过 max_radius 的多边形里）按面积选的随机点（上游 findRandomPointAroundCircle）
    pub fn findRandomPointAroundCircle(q: *Query, start_ref: PolyRef, center_pos: V3, max_radius: Real, filter: *const QueryFilter, rng: anytype) Error!RandomPoint {
        if (!q.nav.isValidPolyRef(start_ref) or !common.visfinite(center_pos) or max_radius < 0 or !std.math.isFinite(max_radius)) return error.InvalidParam;
        const start = q.nav.tileAndPolyByRefUnsafe(start_ref);
        if (!filter.passFilter(start.poly)) return error.InvalidParam;
        q.startSearch(start_ref, center_pos, 0);
        var detail: Detail = .{};
        const radius_sqr = max_radius * max_radius;
        var area_sum: Real = 0.0;
        var random_tile: ?*const MeshTile = null;
        var random_poly: ?*const Poly = null;
        var random_poly_ref: PolyRef = 0;
        while (!q.open_list.empty()) {
            const best_node = q.popClosed();
            const best_ref = best_node.id;
            const best = q.nav.tileAndPolyByRefUnsafe(best_ref);
            // 随机点只放在地面多边形上
            if (best.poly.polyType() == .ground) {
                const pa = polyArea(best.tile, best.poly);
                area_sum += pa;
                const u = rng.next();
                if (u * area_sum <= pa) {
                    random_tile = best.tile;
                    random_poly = best.poly;
                    random_poly_ref = best_ref;
                }
            }
            const parent_ref = q.parentRef(&q.node_pool, best_node);
            var i = best.poly.first_link;
            while (i != nm.null_link) : (i = best.tile.links[i].next) {
                const neighbour_ref = best.tile.links[i].ref;
                if (neighbour_ref == 0 or neighbour_ref == parent_ref) continue;
                const nei = q.nav.tileAndPolyByRefUnsafe(neighbour_ref);
                if (!filter.passFilter(nei.poly)) continue;
                const portal = portalPoints(best_ref, best.poly, best.tile, neighbour_ref, nei.poly, nei.tile) orelse continue;
                // 圆碰不到下一个多边形
                var tseg: Real = undefined;
                if (common.distancePtSegSqr2D(center_pos, portal.left, portal.right, &tseg) > radius_sqr) continue;
                const neighbour_node = q.node_pool.getNode(neighbour_ref, 0) orelse {
                    detail.out_of_nodes = true;
                    continue;
                };
                if (neighbour_node.flags & flag_closed != 0) continue;
                if (neighbour_node.flags == 0) neighbour_node.pos = common.vlerp(portal.left, portal.right, 0.5);
                const total = best_node.total + common.vdist(best_node.pos, neighbour_node.pos);
                if (neighbour_node.flags & flag_open != 0 and total >= neighbour_node.total) continue;
                neighbour_node.id = neighbour_ref;
                neighbour_node.flags &= ~flag_closed;
                neighbour_node.pidx = q.node_pool.nodeIdx(best_node);
                neighbour_node.total = total;
                if (neighbour_node.flags & flag_open != 0) {
                    q.open_list.modify(neighbour_node);
                } else {
                    neighbour_node.flags = flag_open;
                    q.open_list.push(neighbour_node);
                }
            }
        }
        const rp = random_poly orelse return error.Failed;
        return .{ .ref = random_poly_ref, .pt = q.randomPointInPoly(random_poly_ref, random_tile.?, rp, rng), .detail = detail };
    }

    // ─── 多边形上的点 ───

    /// 多边形上离 pos 最近的点（用细节网格；上游 closestPointOnPoly）
    pub fn closestPointOnPoly(q: *const Query, ref: PolyRef, pos: V3) Error!NavMesh.ClosestPoint {
        if (!q.nav.isValidPolyRef(ref) or !common.visfinite(pos)) return error.InvalidParam;
        return q.nav.closestPointOnPoly(ref, pos);
    }

    /// pos 在多边形外时，多边形边界上离它最近的点；在里面时就是 pos（不用细节网格，快；上游 closestPointOnPolyBoundary）
    pub fn closestPointOnPolyBoundary(q: *const Query, ref: PolyRef, pos: V3) Error!V3 {
        const tp = q.nav.tileAndPolyByRef(ref) orelse return error.InvalidParam;
        if (!common.visfinite(pos)) return error.InvalidParam;
        var verts: [nm.verts_per_polygon * 3]Real = undefined;
        var edged: [nm.verts_per_polygon]Real = undefined;
        var edget: [nm.verts_per_polygon]Real = undefined;
        const nv = tp.poly.vert_count;
        for (0..nv) |i| verts[i * 3 ..][0..3].* = tp.tile.polyVert(tp.poly, i);
        if (common.distancePtPolyEdgesSqr(pos, &verts, nv, &edged, &edget)) return pos;
        // 在外面：夹到最近的边上
        var dmin = edged[0];
        var imin: usize = 0;
        for (1..nv) |i| {
            if (edged[i] < dmin) {
                dmin = edged[i];
                imin = i;
            }
        }
        return common.vlerp(common.vert(&verts, imin), common.vert(&verts, (imin + 1) % nv), edget[imin]);
    }

    /// 多边形在 pos 处的高度（用细节网格；pos 不在多边形的 xz 投影里是 InvalidParam；上游 getPolyHeight）
    pub fn polyHeight(q: *const Query, ref: PolyRef, pos: V3) Error!Real {
        const tp = q.nav.tileAndPolyByRef(ref) orelse return error.InvalidParam;
        if (!common.visfinite2D(pos)) return error.InvalidParam;
        // 离网连接：按两个端点插值
        if (tp.poly.polyType() == .offmesh_connection) {
            const v0 = tp.tile.polyVert(tp.poly, 0);
            const v1 = tp.tile.polyVert(tp.poly, 1);
            var t: Real = undefined;
            _ = common.distancePtSegSqr2D(pos, v0, v1, &t);
            return v0[1] + (v1[1] - v0[1]) * t;
        }
        return NavMesh.polyHeight(tp.tile, tp.poly, pos) orelse error.InvalidParam;
    }

    // ─── 范围查询 ───

    /// 对和 [center − half_extents, center + half_extents] 重叠、过了过滤的多边形一批一批调 ctx.process(tile, refs)
    /// （上游 queryPolygons 的 dtPolyQuery 版本）
    pub fn queryPolygonsWith(q: *const Query, center: V3, half_extents: V3, filter: *const QueryFilter, ctx: anytype) Error!void {
        if (!common.visfinite(center) or !common.visfinite(half_extents)) return error.InvalidParam;
        const bmin = common.vsub(center, half_extents);
        const bmax = common.vadd(center, half_extents);
        // 碰到的瓦片
        const lo = q.nav.calcTileLoc(bmin);
        const hi = q.nav.calcTileLoc(bmax);
        var neis: [32]*MeshTile = undefined;
        var y = lo[1];
        while (y <= hi[1]) : (y += 1) {
            var x = lo[0];
            while (x <= hi[0]) : (x += 1) {
                const nneis = q.nav.tilesAt(x, y, &neis);
                for (neis[0..nneis]) |t| q.queryPolygonsInTile(t, bmin, bmax, filter, ctx);
            }
        }
    }

    fn queryPolygonsInTile(q: *const Query, tile: *const MeshTile, qmin: V3, qmax: V3, filter: *const QueryFilter, ctx: anytype) void {
        const batch_size = 32;
        var poly_refs: [batch_size]PolyRef = undefined;
        var n: usize = 0;
        const base = q.nav.polyRefBase(tile);
        if (tile.bv_tree.len > 0) {
            const b = nm.quantizeQueryBox(tile.header.?, qmin, qmax);
            var i: usize = 0;
            while (i < tile.bv_tree.len) {
                const node = &tile.bv_tree[i];
                const overlap = common.overlapQuantBounds(b[0], b[1], node.bmin, node.bmax);
                const is_leaf = node.i >= 0;
                if (is_leaf and overlap) {
                    const pi: usize = @intCast(node.i);
                    if (filter.passFilter(&tile.polys[pi])) {
                        poly_refs[n] = base | @as(PolyRef, @intCast(pi));
                        if (n == batch_size - 1) {
                            ctx.process(tile, poly_refs[0..batch_size]);
                            n = 0;
                        } else n += 1;
                    }
                }
                if (overlap or is_leaf) i += 1 else i += @intCast(-node.i);
            }
        } else {
            for (tile.polys, 0..) |*p, i| {
                if (p.polyType() == .offmesh_connection) continue;
                if (!filter.passFilter(p)) continue;
                var bmin = tile.polyVert(p, 0);
                var bmax = bmin;
                for (1..p.vert_count) |j| {
                    bmin = common.vmin(bmin, tile.polyVert(p, j));
                    bmax = common.vmax(bmax, tile.polyVert(p, j));
                }
                if (common.overlapBounds(qmin, qmax, bmin, bmax)) {
                    poly_refs[n] = base | @as(PolyRef, @intCast(i));
                    if (n == batch_size - 1) {
                        ctx.process(tile, poly_refs[0..batch_size]);
                        n = 0;
                    } else n += 1;
                }
            }
        }
        // 不满一批的
        if (n > 0) ctx.process(tile, poly_refs[0..n]);
    }

    /// 和查询框重叠的多边形（上游 queryPolygons）
    pub fn queryPolygons(q: *const Query, center: V3, half_extents: V3, filter: *const QueryFilter, out: []PolyRef) Error!CountResult {
        const Collector = struct {
            out: []PolyRef,
            n: usize = 0,
            overflow: bool = false,
            pub fn process(c: *@This(), _: *const MeshTile, refs: []const PolyRef) void {
                var to_copy = refs.len;
                if (to_copy > c.out.len - c.n) {
                    c.overflow = true;
                    to_copy = c.out.len - c.n;
                }
                @memcpy(c.out[c.n..][0..to_copy], refs[0..to_copy]);
                c.n += to_copy;
            }
        };
        var c: Collector = .{ .out = out };
        try q.queryPolygonsWith(center, half_extents, filter, &c);
        return .{ .count = c.n, .detail = .{ .buffer_too_small = c.overflow } };
    }

    /// 查询框里离 center 最近的多边形；在多边形正上方、高度差不超过台阶时优先它（上游 findNearestPoly）
    pub fn findNearestPoly(q: *const Query, center: V3, half_extents: V3, filter: *const QueryFilter) Error!Nearest {
        const Finder = struct {
            q: *const Query,
            center: V3,
            nearest_distance_sqr: Real = common.flt_max,
            r: Nearest = .{},
            pub fn process(f: *@This(), tile: *const MeshTile, refs: []const PolyRef) void {
                for (refs) |ref| {
                    const cp = f.q.nav.closestPointOnPoly(ref, f.center);
                    const diff = common.vsub(f.center, cp.pt);
                    var d: Real = undefined;
                    if (cp.over_poly) {
                        d = @abs(diff[1]) - tile.header.?.walkable_climb;
                        d = if (d > 0) d * d else 0;
                    } else {
                        d = common.vlenSqr(diff);
                    }
                    if (d < f.nearest_distance_sqr) {
                        f.nearest_distance_sqr = d;
                        f.r = .{ .ref = ref, .pt = cp.pt, .over_poly = cp.over_poly };
                    }
                }
            }
        };
        var f: Finder = .{ .q = q, .center = center };
        try q.queryPolygonsWith(center, half_extents, filter, &f);
        return f.r;
    }

    // ─── 搜索的公共部分 ───

    /// 清空节点池和开放表，放进起点
    fn startSearch(q: *Query, start_ref: PolyRef, pos: V3, total: Real) void {
        q.node_pool.clear();
        q.open_list.clear();
        const start_node = q.node_pool.getNode(start_ref, 0).?;
        start_node.pos = pos;
        start_node.pidx = 0;
        start_node.cost = 0;
        start_node.total = total;
        start_node.id = start_ref;
        start_node.flags = flag_open;
        q.open_list.push(start_node);
    }

    /// 从开放表取出最好的，放进关闭表
    fn popClosed(q: *Query) *Node {
        const n = q.open_list.pop();
        n.flags &= ~flag_open;
        n.flags |= flag_closed;
        return n;
    }

    fn parentRef(_: *const Query, pool: *NodePool, n: *const Node) PolyRef {
        return if (n.pidx != 0) pool.nodeAtIdx(n.pidx).?.id else 0;
    }

    // ─── A* 找路 ───

    /// 从 start_ref 到 end_ref 的多边形路径；走不到时最后一个是离终点最近的（detail.partial_result）（上游 findPath）
    pub fn findPath(q: *Query, start_ref: PolyRef, end_ref: PolyRef, start_pos: V3, end_pos: V3, filter: *const QueryFilter, path: []PolyRef) Error!CountResult {
        if (!q.nav.isValidPolyRef(start_ref) or !q.nav.isValidPolyRef(end_ref) or !common.visfinite(start_pos) or !common.visfinite(end_pos) or path.len == 0) return error.InvalidParam;
        if (start_ref == end_ref) {
            path[0] = start_ref;
            return .{ .count = 1 };
        }
        q.startSearch(start_ref, start_pos, common.vdist(start_pos, end_pos) * h_scale);
        var last_best_node = q.open_list.top();
        var last_best_node_cost = last_best_node.total;
        var out_of_nodes = false;
        while (!q.open_list.empty()) {
            const best_node = q.popClosed();
            // 到了
            if (best_node.id == end_ref) {
                last_best_node = best_node;
                break;
            }
            const best_ref = best_node.id;
            const best = q.nav.tileAndPolyByRefUnsafe(best_ref);
            const parent_ref = q.parentRef(&q.node_pool, best_node);
            var i = best.poly.first_link;
            while (i != nm.null_link) : (i = best.tile.links[i].next) {
                const link = &best.tile.links[i];
                const neighbour_ref = link.ref;
                // 无效的和回头的跳过
                if (neighbour_ref == 0 or neighbour_ref == parent_ref) continue;
                const nei = q.nav.tileAndPolyByRefUnsafe(neighbour_ref);
                if (!filter.passFilter(nei.poly)) continue;
                // 跨瓦片边时按方向区分节点状态
                const cross_side: u8 = if (link.side != 0xff) link.side >> 1 else 0;
                const neighbour_node = q.node_pool.getNode(neighbour_ref, cross_side) orelse {
                    out_of_nodes = true;
                    continue;
                };
                // 第一次访问：节点放在边的中点
                if (neighbour_node.flags == 0) {
                    if (portalPoints(best_ref, best.poly, best.tile, neighbour_ref, nei.poly, nei.tile)) |p| neighbour_node.pos = midPoint(p);
                }
                var cost: Real = undefined;
                var heuristic: Real = undefined;
                const cur_cost = filter.cost(best_node.pos, neighbour_node.pos, best.poly);
                if (neighbour_ref == end_ref) {
                    // 终点：加上走到终点位置的代价
                    const end_cost = filter.cost(neighbour_node.pos, end_pos, nei.poly);
                    cost = best_node.cost + cur_cost + end_cost;
                    heuristic = 0;
                } else {
                    cost = best_node.cost + cur_cost;
                    heuristic = common.vdist(neighbour_node.pos, end_pos) * h_scale;
                }
                const total = cost + heuristic;
                // 已在开放表 / 关闭表里且这次不更好
                if (neighbour_node.flags & flag_open != 0 and total >= neighbour_node.total) continue;
                if (neighbour_node.flags & flag_closed != 0 and total >= neighbour_node.total) continue;
                neighbour_node.pidx = q.node_pool.nodeIdx(best_node);
                neighbour_node.id = neighbour_ref;
                neighbour_node.flags &= ~flag_closed;
                neighbour_node.cost = cost;
                neighbour_node.total = total;
                if (neighbour_node.flags & flag_open != 0) {
                    q.open_list.modify(neighbour_node);
                } else {
                    neighbour_node.flags |= flag_open;
                    q.open_list.push(neighbour_node);
                }
                // 离终点最近的
                if (heuristic < last_best_node_cost) {
                    last_best_node_cost = heuristic;
                    last_best_node = neighbour_node;
                }
            }
        }
        var r = q.pathToNode(last_best_node, path);
        if (last_best_node.id != end_ref) r.detail.partial_result = true;
        if (out_of_nodes) r.detail.out_of_nodes = true;
        return r;
    }

    /// 从起点到 end_node 的路径（放不下时从起点开始放满）
    fn pathToNode(q: *Query, end_node: *Node, path: []PolyRef) CountResult {
        // 整条路径多长
        var cur: ?*Node = end_node;
        var length: usize = 0;
        while (cur) |c| : (cur = q.node_pool.nodeAtIdx(c.pidx)) length += 1;
        // 放不下：先退到能放下的最后一个
        cur = end_node;
        var write_count = length;
        while (write_count > path.len) : (write_count -= 1) cur = q.node_pool.nodeAtIdx(cur.?.pidx);
        var i = write_count;
        while (i > 0) {
            i -= 1;
            path[i] = cur.?.id;
            cur = q.node_pool.nodeAtIdx(cur.?.pidx);
        }
        return .{ .count = @min(length, path.len), .detail = .{ .buffer_too_small = length > path.len } };
    }

    // ─── 分片找路 ───

    /// 开始分片找路（filter 复制一份存着；上游 initSlicedFindPath）
    pub fn initSlicedFindPath(q: *Query, start_ref: PolyRef, end_ref: PolyRef, start_pos: V3, end_pos: V3, filter: *const QueryFilter, options: u32) Error!SlicedStatus {
        q.sliced = .{ .start_ref = start_ref, .end_ref = end_ref, .start_pos = start_pos, .end_pos = end_pos, .filter = filter.*, .options = options, .raycast_limit_sqr = common.flt_max };
        if (!q.nav.isValidPolyRef(start_ref) or !q.nav.isValidPolyRef(end_ref) or !common.visfinite(start_pos) or !common.visfinite(end_pos)) return error.InvalidParam;
        // 任意角度：射线长度限制在角色半径的若干倍（看第一个瓦片就够）
        if (options & findpath_any_angle != 0) {
            const tile = q.nav.tileByRef(start_ref).?;
            const agent_radius = tile.header.?.walkable_radius;
            const l = agent_radius * ray_cast_limit_proportions;
            q.sliced.raycast_limit_sqr = l * l;
        }
        if (start_ref == end_ref) {
            q.sliced.state = .success;
            return .{ .state = .success };
        }
        q.startSearch(start_ref, start_pos, common.vdist(start_pos, end_pos) * h_scale);
        q.sliced.state = .in_progress;
        q.sliced.last_best_node = q.open_list.top();
        q.sliced.last_best_node_cost = q.open_list.top().total;
        return .{ .state = .in_progress };
    }

    /// 继续分片找路，最多 max_iter 步（上游 updateSlicedFindPath）
    pub fn updateSlicedFindPath(q: *Query, max_iter: usize) SlicedStatus {
        const s = &q.sliced;
        if (s.state != .in_progress) return .{ .state = s.state, .detail = s.detail };
        // 请求还有效吗（瓦片可能被换掉了）
        if (!q.nav.isValidPolyRef(s.start_ref) or !q.nav.isValidPolyRef(s.end_ref)) {
            s.state = .failure;
            return .{ .state = .failure };
        }
        var iter: usize = 0;
        while (iter < max_iter and !q.open_list.empty()) {
            iter += 1;
            const best_node = q.popClosed();
            if (best_node.id == s.end_ref) {
                s.last_best_node = best_node;
                s.state = .success;
                return .{ .state = .success, .detail = s.detail, .done_iters = iter };
            }
            const best_ref = best_node.id;
            const best = q.nav.tileAndPolyByRef(best_ref) orelse {
                // 多边形在查询期间没了
                s.state = .failure;
                return .{ .state = .failure, .done_iters = iter };
            };
            // 父节点和祖父节点
            var parent_ref: PolyRef = 0;
            var grandpa_ref: PolyRef = 0;
            var parent_node: ?*Node = null;
            if (best_node.pidx != 0) {
                parent_node = q.node_pool.nodeAtIdx(best_node.pidx);
                parent_ref = parent_node.?.id;
                if (parent_node.?.pidx != 0) grandpa_ref = q.node_pool.nodeAtIdx(parent_node.?.pidx).?.id;
            }
            if (parent_ref != 0) {
                const invalid_parent = q.nav.tileAndPolyByRef(parent_ref) == null;
                if (invalid_parent or (grandpa_ref != 0 and !q.nav.isValidPolyRef(grandpa_ref))) {
                    s.state = .failure;
                    return .{ .state = .failure, .done_iters = iter };
                }
            }
            // 要不要试试从父节点直接射线过去
            var try_los = false;
            if (s.options & findpath_any_angle != 0) {
                if (parent_ref != 0 and common.vdistSqr(parent_node.?.pos, best_node.pos) < s.raycast_limit_sqr) try_los = true;
            }
            var i = best.poly.first_link;
            while (i != nm.null_link) : (i = best.tile.links[i].next) {
                const neighbour_ref = best.tile.links[i].ref;
                if (neighbour_ref == 0 or neighbour_ref == parent_ref) continue;
                const nei = q.nav.tileAndPolyByRefUnsafe(neighbour_ref);
                if (!s.filter.passFilter(nei.poly)) continue;
                const neighbour_node = q.node_pool.getNode(neighbour_ref, 0) orelse {
                    s.detail.out_of_nodes = true;
                    continue;
                };
                // 同一个父节点已经访问过的不再展开
                if (neighbour_node.pidx != 0 and neighbour_node.pidx == best_node.pidx) continue;
                if (neighbour_node.flags == 0) {
                    if (portalPoints(best_ref, best.poly, best.tile, neighbour_ref, nei.poly, nei.tile)) |p| neighbour_node.pos = midPoint(p);
                }
                var cost: Real = 0;
                var heuristic: Real = 0;
                // 从父节点射线
                var found_short_cut = false;
                var ray_hit: RaycastHit = .{};
                if (try_los) {
                    ray_hit = q.raycast(parent_ref, parent_node.?.pos, neighbour_node.pos, &s.filter, raycast_use_costs, &.{}, grandpa_ref) catch .{};
                    found_short_cut = ray_hit.t >= 1.0;
                }
                if (found_short_cut) {
                    // 射线抄近路，用更短的代价
                    cost = parent_node.?.cost + ray_hit.path_cost;
                } else {
                    cost = best_node.cost + s.filter.cost(best_node.pos, neighbour_node.pos, best.poly);
                }
                if (neighbour_ref == s.end_ref) {
                    cost = cost + s.filter.cost(neighbour_node.pos, s.end_pos, nei.poly);
                    heuristic = 0;
                } else {
                    heuristic = common.vdist(neighbour_node.pos, s.end_pos) * h_scale;
                }
                const total = cost + heuristic;
                if (neighbour_node.flags & flag_open != 0 and total >= neighbour_node.total) continue;
                if (neighbour_node.flags & flag_closed != 0 and total >= neighbour_node.total) continue;
                neighbour_node.pidx = if (found_short_cut) best_node.pidx else q.node_pool.nodeIdx(best_node);
                neighbour_node.id = neighbour_ref;
                neighbour_node.flags &= ~(flag_closed | flag_parent_detached);
                neighbour_node.cost = cost;
                neighbour_node.total = total;
                if (found_short_cut) neighbour_node.flags |= flag_parent_detached;
                if (neighbour_node.flags & flag_open != 0) {
                    q.open_list.modify(neighbour_node);
                } else {
                    neighbour_node.flags |= flag_open;
                    q.open_list.push(neighbour_node);
                }
                if (heuristic < s.last_best_node_cost) {
                    s.last_best_node_cost = heuristic;
                    s.last_best_node = neighbour_node;
                }
            }
        }
        // 节点都试完了，没找到
        if (q.open_list.empty()) s.state = .success;
        return .{ .state = s.state, .detail = s.detail, .done_iters = iter };
    }

    /// 结束分片找路，取路径（上游 finalizeSlicedFindPath）
    pub fn finalizeSlicedFindPath(q: *Query, path: []PolyRef) Error!CountResult {
        defer q.sliced = .{};
        if (path.len == 0) return error.InvalidParam;
        if (q.sliced.state == .failure) return error.Failed;
        if (q.sliced.start_ref == q.sliced.end_ref) {
            path[0] = q.sliced.start_ref;
            return .{ .count = 1, .detail = q.sliced.detail };
        }
        const last = q.sliced.last_best_node.?;
        if (last.id != q.sliced.end_ref) q.sliced.detail.partial_result = true;
        return q.storeSlicedPath(last, path);
    }

    /// 结束没完成的分片找路：取已有路径上搜索到过的最远多边形为终点（上游 finalizeSlicedFindPathPartial）
    pub fn finalizeSlicedFindPathPartial(q: *Query, existing: []const PolyRef, path: []PolyRef) Error!CountResult {
        defer q.sliced = .{};
        if (existing.len == 0 or path.len == 0) return error.InvalidParam;
        if (q.sliced.state == .failure) return error.Failed;
        if (q.sliced.start_ref == q.sliced.end_ref) {
            path[0] = q.sliced.start_ref;
            return .{ .count = 1, .detail = q.sliced.detail };
        }
        var node: ?*Node = null;
        var i = existing.len;
        while (i > 0) {
            i -= 1;
            var found: [1]*Node = undefined;
            if (q.node_pool.findNodes(existing[i], &found) > 0) {
                node = found[0];
                break;
            }
        }
        if (node == null) {
            q.sliced.detail.partial_result = true;
            node = q.sliced.last_best_node.?;
        }
        return q.storeSlicedPath(node.?, path);
    }

    /// 把父指针反过来（射线抄近路的标记跟着挪到反向的节点上），再从起点写路径；抄近路的段用射线补上中间的多边形
    fn storeSlicedPath(q: *Query, end_node: *Node, path: []PolyRef) CountResult {
        var prev: ?*Node = null;
        var node: ?*Node = end_node;
        var prev_ray: u8 = 0;
        while (node) |nd| {
            const next = q.node_pool.nodeAtIdx(nd.pidx);
            nd.pidx = q.node_pool.nodeIdx(prev);
            prev = nd;
            const next_ray = nd.flags & flag_parent_detached;
            nd.flags = (nd.flags & ~flag_parent_detached) | prev_ray;
            prev_ray = next_ray;
            node = next;
        }
        var n: usize = 0;
        node = prev;
        while (node) |nd| {
            const next = q.node_pool.nodeAtIdx(nd.pidx);
            var status: Detail = .{};
            if (nd.flags & flag_parent_detached != 0) {
                // 射线失败（上游这时把 INVALID_PARAM 当细节位、停下）
                const hit = q.raycast(nd.id, nd.pos, next.?.pos, &q.sliced.filter, 0, path[n..], 0) catch break;
                status = hit.detail;
                n += hit.path_count;
                // 射线停在边上，路径里可能已经有下一个多边形
                if (n > 0 and path[n - 1] == next.?.id) n -= 1;
            } else {
                path[n] = nd.id;
                n += 1;
                if (n >= path.len) status.buffer_too_small = true;
            }
            if (status.any()) {
                q.sliced.detail = q.sliced.detail.merge(status);
                break;
            }
            node = next;
        }
        return .{ .count = n, .detail = q.sliced.detail };
    }

    // ─── 拉直路径 ───

    const Append = enum { in_progress, done, buffer_full };

    fn appendVertex(pos: V3, flags: u8, ref: PolyRef, out: StraightPathOut, count: *usize) Append {
        if (count.* > 0 and common.vequal(out.points[count.* - 1], pos)) {
            // 和上一个点重合：只更新标志和多边形
            if (out.flags) |f| f[count.* - 1] = flags;
            if (out.refs) |r| r[count.* - 1] = ref;
            return .in_progress;
        }
        out.points[count.*] = pos;
        if (out.flags) |f| f[count.*] = flags;
        if (out.refs) |r| r[count.*] = ref;
        count.* += 1;
        if (count.* >= out.points.len) return .buffer_full;
        if (flags == straightpath_end) return .done;
        return .in_progress;
    }

    /// 当前直线段穿过的边上加点（区域变化的，或全部）
    fn appendPortals(q: *const Query, start_idx: usize, end_idx: usize, end_pos: V3, path: []const PolyRef, out: StraightPathOut, count: *usize, options: u32) Error!Append {
        const start_pos = out.points[count.* - 1];
        for (start_idx..end_idx) |i| {
            const from = q.nav.tileAndPolyByRef(path[i]) orelse return error.InvalidParam;
            const to = q.nav.tileAndPolyByRef(path[i + 1]) orelse return error.InvalidParam;
            const portal = portalPoints(path[i], from.poly, from.tile, path[i + 1], to.poly, to.tile) orelse break;
            // 只要区域变化的
            if (options & straightpath_area_crossings != 0 and from.poly.area() == to.poly.area()) continue;
            if (common.intersectSegSeg2D(start_pos, end_pos, portal.left, portal.right)) |st| {
                const pt = common.vlerp(portal.left, portal.right, st.t);
                const stat = appendVertex(pt, 0, path[i + 1], out, count);
                if (stat != .in_progress) return stat;
            }
        }
        return .in_progress;
    }

    /// 多边形走廊里的拉直路径（漏斗算法；上游 findStraightPath）。起点、终点先夹到第一个 / 最后一个多边形上
    pub fn findStraightPath(q: *const Query, start_pos: V3, end_pos: V3, path: []const PolyRef, out: StraightPathOut, options: u32) Error!CountResult {
        if (!common.visfinite(start_pos) or !common.visfinite(end_pos) or path.len == 0 or path[0] == 0 or out.points.len == 0) return error.InvalidParam;
        var count: usize = 0;
        const crossings = options & (straightpath_area_crossings | straightpath_all_crossings) != 0;
        const closest_start_pos = try q.closestPointOnPolyBoundary(path[0], start_pos);
        var closest_end_pos = try q.closestPointOnPolyBoundary(path[path.len - 1], end_pos);
        const full = struct {
            fn f(c: usize, o: StraightPathOut) Detail {
                return .{ .buffer_too_small = c >= o.points.len };
            }
        }.f;
        // 起点
        var stat = appendVertex(closest_start_pos, straightpath_start, path[0], out, &count);
        if (stat != .in_progress) return .{ .count = count, .detail = .{ .buffer_too_small = stat == .buffer_full } };

        if (path.len > 1) {
            var portal_apex = closest_start_pos;
            var portal_left = portal_apex;
            var portal_right = portal_apex;
            var apex_index: usize = 0;
            var left_index: usize = 0;
            var right_index: usize = 0;
            var left_poly_type: nm.PolyType = .ground;
            var right_poly_type: nm.PolyType = .ground;
            var left_poly_ref = path[0];
            var right_poly_ref = path[0];
            var i: usize = 0;
            while (i < path.len) : (i += 1) {
                var left: V3 = undefined;
                var right: V3 = undefined;
                var to_type: nm.PolyType = .ground;
                if (i + 1 < path.len) {
                    // 下一个门口
                    const from = q.nav.tileAndPolyByRef(path[i]);
                    const to = q.nav.tileAndPolyByRef(path[i + 1]);
                    const portal = if (from != null and to != null) portalPoints(path[i], from.?.poly, from.?.tile, path[i + 1], to.?.poly, to.?.tile) else null;
                    if (portal == null) {
                        // 取不到门口（一般是 path[i + 1] 无效）：终点夹到 path[i] 上，返回已有的部分
                        closest_end_pos = try q.closestPointOnPolyBoundary(path[i], end_pos);
                        if (crossings) _ = q.appendPortals(apex_index, i, closest_end_pos, path, out, &count, options) catch .in_progress;
                        _ = appendVertex(closest_end_pos, 0, path[i], out, &count);
                        var d = full(count, out);
                        d.partial_result = true;
                        return .{ .count = count, .detail = d };
                    }
                    left = portal.?.left;
                    right = portal.?.right;
                    to_type = to.?.poly.polyType();
                    // 起点离第一个门口很近：跳过
                    if (i == 0) {
                        var t: Real = undefined;
                        if (common.distancePtSegSqr2D(portal_apex, left, right, &t) < 0.001 * 0.001) continue;
                    }
                } else {
                    // 路径的末端
                    left = closest_end_pos;
                    right = closest_end_pos;
                    to_type = .ground;
                }

                // 右边
                if (common.triArea2D(portal_apex, portal_right, right) <= 0.0) {
                    if (common.vequal(portal_apex, portal_right) or common.triArea2D(portal_apex, portal_left, right) > 0.0) {
                        portal_right = right;
                        right_poly_ref = if (i + 1 < path.len) path[i + 1] else 0;
                        right_poly_type = to_type;
                        right_index = i;
                    } else {
                        // 右边越过了左边：左边的点是新的拐点
                        if (crossings) {
                            stat = try q.appendPortals(apex_index, left_index, portal_left, path, out, &count, options);
                            if (stat != .in_progress) return .{ .count = count, .detail = .{ .buffer_too_small = stat == .buffer_full } };
                        }
                        portal_apex = portal_left;
                        apex_index = left_index;
                        const flags: u8 = if (left_poly_ref == 0) straightpath_end else if (left_poly_type == .offmesh_connection) straightpath_offmesh_connection else 0;
                        stat = appendVertex(portal_apex, flags, left_poly_ref, out, &count);
                        if (stat != .in_progress) return .{ .count = count, .detail = .{ .buffer_too_small = stat == .buffer_full } };
                        portal_left = portal_apex;
                        portal_right = portal_apex;
                        left_index = apex_index;
                        right_index = apex_index;
                        // 从拐点重新开始
                        i = apex_index;
                        continue;
                    }
                }

                // 左边
                if (common.triArea2D(portal_apex, portal_left, left) >= 0.0) {
                    if (common.vequal(portal_apex, portal_left) or common.triArea2D(portal_apex, portal_right, left) < 0.0) {
                        portal_left = left;
                        left_poly_ref = if (i + 1 < path.len) path[i + 1] else 0;
                        left_poly_type = to_type;
                        left_index = i;
                    } else {
                        if (crossings) {
                            stat = try q.appendPortals(apex_index, right_index, portal_right, path, out, &count, options);
                            if (stat != .in_progress) return .{ .count = count, .detail = .{ .buffer_too_small = stat == .buffer_full } };
                        }
                        portal_apex = portal_right;
                        apex_index = right_index;
                        const flags: u8 = if (right_poly_ref == 0) straightpath_end else if (right_poly_type == .offmesh_connection) straightpath_offmesh_connection else 0;
                        stat = appendVertex(portal_apex, flags, right_poly_ref, out, &count);
                        if (stat != .in_progress) return .{ .count = count, .detail = .{ .buffer_too_small = stat == .buffer_full } };
                        portal_left = portal_apex;
                        portal_right = portal_apex;
                        left_index = apex_index;
                        right_index = apex_index;
                        i = apex_index;
                        continue;
                    }
                }
            }
            if (crossings) {
                stat = try q.appendPortals(apex_index, path.len - 1, closest_end_pos, path, out, &count, options);
                if (stat != .in_progress) return .{ .count = count, .detail = .{ .buffer_too_small = stat == .buffer_full } };
            }
        }
        _ = appendVertex(closest_end_pos, straightpath_end, 0, out, &count);
        return .{ .count = count, .detail = full(count, out) };
    }

    // ─── 沿表面移动 ───

    /// 从 start_pos 往 end_pos 沿网格表面移动，被墙挡住时停在最近的点（适合小步移动；上游 moveAlongSurface）。
    /// 结果的 y 没投影到表面上
    pub fn moveAlongSurface(q: *Query, start_ref: PolyRef, start_pos: V3, end_pos: V3, filter: *const QueryFilter, visited: []PolyRef) Error!MoveResult {
        if (!q.nav.isValidPolyRef(start_ref) or !common.visfinite(start_pos) or !common.visfinite(end_pos) or visited.len == 0) return error.InvalidParam;
        var detail: Detail = .{};
        const max_stack = 48;
        var stack: [max_stack]*Node = undefined;
        var nstack: usize = 0;
        const pool = &q.tiny_node_pool;
        pool.clear();
        const start_node = pool.getNode(start_ref, 0).?;
        start_node.pidx = 0;
        start_node.cost = 0;
        start_node.total = 0;
        start_node.id = start_ref;
        start_node.flags = flag_closed;
        stack[0] = start_node;
        nstack = 1;
        var best_pos = start_pos;
        var best_dist: Real = common.flt_max;
        var best_node: ?*Node = null;
        // 搜索范围：起点终点连线为直径的圆
        const search_pos = common.vlerp(start_pos, end_pos, 0.5);
        const sr = common.vdist(start_pos, end_pos) / 2.0 + 0.001;
        const search_rad_sqr = sr * sr;
        var verts: [nm.verts_per_polygon * 3]Real = undefined;
        while (nstack > 0) {
            // 从前面取
            const cur_node = stack[0];
            for (0..nstack - 1) |k| stack[k] = stack[k + 1];
            nstack -= 1;
            const cur_ref = cur_node.id;
            const cur = q.nav.tileAndPolyByRefUnsafe(cur_ref);
            const nverts = cur.poly.vert_count;
            for (0..nverts) |k| verts[k * 3 ..][0..3].* = cur.tile.polyVert(cur.poly, k);
            // 终点在这个多边形里：结束
            if (common.pointInPolygon(end_pos, &verts, nverts)) {
                best_node = cur_node;
                best_pos = end_pos;
                break;
            }
            // 墙边上找最近的点；门口展开
            var j: usize = nverts - 1;
            for (0..nverts) |i| {
                defer j = i;
                const max_neis = 8;
                var neis: [max_neis]PolyRef = undefined;
                var nneis: usize = 0;
                if (cur.poly.neis[j] & nm.ext_link != 0) {
                    // 瓦片边
                    var k = cur.poly.first_link;
                    while (k != nm.null_link) : (k = cur.tile.links[k].next) {
                        const link = &cur.tile.links[k];
                        if (link.edge == j and link.ref != 0) {
                            const nei = q.nav.tileAndPolyByRefUnsafe(link.ref);
                            if (filter.passFilter(nei.poly) and nneis < max_neis) {
                                neis[nneis] = link.ref;
                                nneis += 1;
                            }
                        }
                    }
                } else if (cur.poly.neis[j] != 0) {
                    const idx: u32 = cur.poly.neis[j] - 1;
                    const ref = q.nav.polyRefBase(cur.tile) | idx;
                    if (filter.passFilter(&cur.tile.polys[idx])) {
                        neis[nneis] = ref;
                        nneis += 1;
                    }
                }
                const vj = common.vert(&verts, j);
                const vi = common.vert(&verts, i);
                if (nneis == 0) {
                    // 墙：算距离
                    var tseg: Real = undefined;
                    const dist_sqr = common.distancePtSegSqr2D(end_pos, vj, vi, &tseg);
                    if (dist_sqr < best_dist) {
                        best_pos = common.vlerp(vj, vi, tseg);
                        best_dist = dist_sqr;
                        best_node = cur_node;
                    }
                } else {
                    for (neis[0..nneis]) |nr| {
                        const neighbour_node = pool.getNode(nr, 0) orelse continue;
                        if (neighbour_node.flags & flag_closed != 0) continue;
                        // 离搜索范围太远
                        var tseg: Real = undefined;
                        if (common.distancePtSegSqr2D(search_pos, vj, vi, &tseg) > search_rad_sqr) continue;
                        if (nstack < max_stack) {
                            neighbour_node.pidx = pool.nodeIdx(cur_node);
                            neighbour_node.flags |= flag_closed;
                            stack[nstack] = neighbour_node;
                            nstack += 1;
                        }
                    }
                }
            }
        }
        var n: usize = 0;
        if (best_node) |bn| {
            // 反过来
            var prev: ?*Node = null;
            var node: ?*Node = bn;
            while (node) |nd| {
                const next = pool.nodeAtIdx(nd.pidx);
                nd.pidx = pool.nodeIdx(prev);
                prev = nd;
                node = next;
            }
            node = prev;
            while (node) |nd| : (node = pool.nodeAtIdx(nd.pidx)) {
                visited[n] = nd.id;
                n += 1;
                if (n >= visited.len) {
                    detail.buffer_too_small = true;
                    break;
                }
            }
        }
        return .{ .pos = best_pos, .visited_count = n, .detail = detail };
    }

    // ─── 门口 ───

    /// from 到 to 的门口（两个端点）；不相邻时 null（上游 getPortalPoints）
    pub fn portalBetween(q: *const Query, from: PolyRef, to: PolyRef) ?struct { left: V3, right: V3, from_type: nm.PolyType, to_type: nm.PolyType } {
        const f = q.nav.tileAndPolyByRef(from) orelse return null;
        const t = q.nav.tileAndPolyByRef(to) orelse return null;
        const p = portalPoints(from, f.poly, f.tile, to, t.poly, t.tile) orelse return null;
        return .{ .left = p.left, .right = p.right, .from_type = f.poly.polyType(), .to_type = t.poly.polyType() };
    }

    // ─── 射线 ───

    /// 沿网格表面从 start_pos 往 end_pos 打「可走性」射线（只看 xz；适合短距离；上游 raycast）。
    /// 经过的多边形写进 path（可以为空）；prev_ref 是起点多边形的父多边形（算代价用）
    pub fn raycast(q: *const Query, start_ref: PolyRef, start_pos: V3, end_pos: V3, filter: *const QueryFilter, options: u32, path: []PolyRef, prev_ref_in: PolyRef) Error!RaycastHit {
        if (!q.nav.isValidPolyRef(start_ref) or !common.visfinite(start_pos) or !common.visfinite(end_pos) or (prev_ref_in != 0 and !q.nav.isValidPolyRef(prev_ref_in))) return error.InvalidParam;
        var hit: RaycastHit = .{};
        var verts: [nm.verts_per_polygon * 3 + 3]Real = undefined;
        var n: usize = 0;
        var cur_pos = start_pos;
        const dir = common.vsub(end_pos, start_pos);
        // （上游还记着上一个多边形传给代价函数；默认代价不用它）
        var cur_ref = start_ref;
        var cur = q.nav.tileAndPolyByRefUnsafe(cur_ref);
        var next = cur;
        while (cur_ref != 0) {
            // 对当前多边形打射线
            const nv = cur.poly.vert_count;
            for (0..nv) |i| verts[i * 3 ..][0..3].* = cur.tile.polyVert(cur.poly, i);
            const seg = common.intersectSegmentPoly2D(start_pos, end_pos, &verts, nv) orelse {
                // 打不到这个多边形：保留之前的 t，算碰到
                hit.path_count = n;
                return hit;
            };
            hit.hit_edge_index = seg.seg_max;
            // 最远的 t
            if (seg.tmax > hit.t) hit.t = seg.tmax;
            // 记下经过的多边形
            if (n < path.len) {
                path[n] = cur_ref;
                n += 1;
            } else hit.detail.buffer_too_small = true;
            // 射线终点在多边形里
            if (seg.seg_max == -1) {
                hit.t = common.flt_max;
                hit.path_count = n;
                if (options & raycast_use_costs != 0) hit.path_cost += filter.cost(cur_pos, end_pos, cur.poly);
                return hit;
            }
            const seg_max: usize = @intCast(seg.seg_max);
            // 跟着邻居走
            var next_ref: PolyRef = 0;
            var i = cur.poly.first_link;
            while (i != nm.null_link) : (i = cur.tile.links[i].next) {
                const link = &cur.tile.links[i];
                // 这条边上的连接
                if (link.edge != seg_max) continue;
                next = q.nav.tileAndPolyByRefUnsafe(link.ref);
                // 不走离网连接
                if (next.poly.polyType() == .offmesh_connection) continue;
                if (!filter.passFilter(next.poly)) continue;
                // 瓦片内的连接直接走
                if (link.side == 0xff) {
                    next_ref = link.ref;
                    break;
                }
                // 瓦片边上的：占满整条边的直接走
                if (link.bmin == 0 and link.bmax == 255) {
                    next_ref = link.ref;
                    break;
                }
                // 只占一段：交点要在这段里
                const left = cur.tile.polyVert(cur.poly, link.edge);
                const right = cur.tile.polyVert(cur.poly, (link.edge + 1) % cur.poly.vert_count);
                const ax: ?usize = if (link.side == 0 or link.side == 4) 2 else if (link.side == 2 or link.side == 6) 0 else null;
                if (ax) |a| {
                    const s: Real = 1.0 / 255.0;
                    const la = common.comp(left, a);
                    const ra = common.comp(right, a);
                    var lmin = la + (ra - la) * (@as(Real, @floatFromInt(link.bmin)) * s);
                    var lmax = la + (ra - la) * (@as(Real, @floatFromInt(link.bmax)) * s);
                    if (lmin > lmax) std.mem.swap(Real, &lmin, &lmax);
                    const sa = common.comp(start_pos, a);
                    const x = sa + (common.comp(end_pos, a) - sa) * seg.tmax;
                    if (x >= lmin and x <= lmax) {
                        next_ref = link.ref;
                        break;
                    }
                }
            }
            // 代价：多边形最远处的交点，高度按边插值（射线是 2D 的）
            if (options & raycast_use_costs != 0) {
                const last_pos = cur_pos;
                cur_pos = common.vmad(start_pos, dir, hit.t);
                const e1 = common.vert(&verts, seg_max);
                const e2 = common.vert(&verts, (seg_max + 1) % nv);
                const e_dir = common.vsub(e2, e1);
                const diff = common.vsub(cur_pos, e1);
                const s = if (e_dir[0] * e_dir[0] > e_dir[2] * e_dir[2]) diff[0] / e_dir[0] else diff[2] / e_dir[2];
                cur_pos[1] = e1[1] + e_dir[1] * s;
                hit.path_cost += filter.cost(last_pos, cur_pos, cur.poly);
            }
            if (next_ref == 0) {
                // 没有邻居：碰到墙，算法线
                const a = seg_max;
                const b = if (seg_max + 1 < nv) seg_max + 1 else 0;
                const va = common.vert(&verts, a);
                const vb = common.vert(&verts, b);
                const dx = vb[0] - va[0];
                const dz = vb[2] - va[2];
                hit.hit_normal = common.vnormalize(.{ dz, 0, -dx });
                hit.path_count = n;
                return hit;
            }
            // 没碰到，进下一个多边形
            cur_ref = next_ref;
            cur = next;
            if (hit.detail.buffer_too_small) {
                hit.detail.partial_result = true;
                break;
            }
        }
        hit.path_count = n;
        return hit;
    }

    // ─── Dijkstra 搜索 ───

    fn storeResult(out: SearchOut, n: *usize, ref: PolyRef, parent: PolyRef, cost: Real, detail: *Detail) void {
        if (n.* < out.max) {
            if (out.refs) |r| r[n.*] = ref;
            if (out.parents) |p| p[n.*] = parent;
            if (out.costs) |c| c[n.*] = cost;
            n.* += 1;
        } else detail.buffer_too_small = true;
    }

    /// 从 start_ref 出发、门口碰到的才展开的 Dijkstra；touch(portal) 决定能不能过这个门口
    fn dijkstra(q: *Query, start_ref: PolyRef, center_pos: V3, filter: *const QueryFilter, out: SearchOut, touch: anytype) CountResult {
        q.startSearch(start_ref, center_pos, 0);
        var detail: Detail = .{};
        var n: usize = 0;
        while (!q.open_list.empty()) {
            const best_node = q.popClosed();
            const best_ref = best_node.id;
            const best = q.nav.tileAndPolyByRefUnsafe(best_ref);
            const parent_ref = q.parentRef(&q.node_pool, best_node);
            storeResult(out, &n, best_ref, parent_ref, best_node.total, &detail);
            var i = best.poly.first_link;
            while (i != nm.null_link) : (i = best.tile.links[i].next) {
                const neighbour_ref = best.tile.links[i].ref;
                if (neighbour_ref == 0 or neighbour_ref == parent_ref) continue;
                const nei = q.nav.tileAndPolyByRefUnsafe(neighbour_ref);
                if (!filter.passFilter(nei.poly)) continue;
                const portal = portalPoints(best_ref, best.poly, best.tile, neighbour_ref, nei.poly, nei.tile) orelse continue;
                if (!touch.check(portal)) continue;
                const neighbour_node = q.node_pool.getNode(neighbour_ref, 0) orelse {
                    detail.out_of_nodes = true;
                    continue;
                };
                if (neighbour_node.flags & flag_closed != 0) continue;
                if (neighbour_node.flags == 0) neighbour_node.pos = common.vlerp(portal.left, portal.right, 0.5);
                const total = best_node.total + filter.cost(best_node.pos, neighbour_node.pos, best.poly);
                if (neighbour_node.flags & flag_open != 0 and total >= neighbour_node.total) continue;
                neighbour_node.id = neighbour_ref;
                neighbour_node.pidx = q.node_pool.nodeIdx(best_node);
                neighbour_node.total = total;
                if (neighbour_node.flags & flag_open != 0) {
                    q.open_list.modify(neighbour_node);
                } else {
                    neighbour_node.flags = flag_open;
                    q.open_list.push(neighbour_node);
                }
            }
        }
        return .{ .count = n, .detail = detail };
    }

    /// 图上能走到、碰到圆（xz）的多边形，按代价从小到大（上游 findPolysAroundCircle）
    pub fn findPolysAroundCircle(q: *Query, start_ref: PolyRef, center_pos: V3, radius: Real, filter: *const QueryFilter, out: SearchOut) Error!CountResult {
        if (!q.nav.isValidPolyRef(start_ref) or !common.visfinite(center_pos) or radius < 0 or !std.math.isFinite(radius)) return error.InvalidParam;
        const Touch = struct {
            center: V3,
            radius_sqr: Real,
            fn check(t: @This(), p: Portal) bool {
                var tseg: Real = undefined;
                return common.distancePtSegSqr2D(t.center, p.left, p.right, &tseg) <= t.radius_sqr;
            }
        };
        return q.dijkstra(start_ref, center_pos, filter, out, Touch{ .center = center_pos, .radius_sqr = radius * radius });
    }

    /// 图上能走到、碰到凸多边形 verts（xz，逆时针）的多边形，代价从形状的中心算（上游 findPolysAroundShape）
    pub fn findPolysAroundShape(q: *Query, start_ref: PolyRef, verts: []const Real, filter: *const QueryFilter, out: SearchOut) Error!CountResult {
        const nverts = verts.len / 3;
        if (!q.nav.isValidPolyRef(start_ref) or nverts < 3) return error.InvalidParam;
        var center_pos: V3 = .{ 0, 0, 0 };
        for (0..nverts) |i| center_pos = common.vadd(center_pos, common.vert(verts, i));
        center_pos = common.vscale(center_pos, 1.0 / @as(Real, @floatFromInt(nverts)));
        const Touch = struct {
            verts: []const Real,
            fn check(t: @This(), p: Portal) bool {
                const seg = common.intersectSegmentPoly2D(p.left, p.right, t.verts, t.verts.len / 3) orelse return false;
                return !(seg.tmin > 1.0 or seg.tmax < 0.0);
            }
        };
        return q.dijkstra(start_ref, center_pos, filter, out, Touch{ .verts = verts });
    }

    /// 上一次 Dijkstra 搜索（findPolysAroundCircle / Shape）里到 end_ref 的路径（上游 getPathFromDijkstraSearch）
    pub fn pathFromDijkstraSearch(q: *Query, end_ref: PolyRef, path: []PolyRef) Error!CountResult {
        if (!q.nav.isValidPolyRef(end_ref)) return error.InvalidParam;
        var end_node: [1]*Node = undefined;
        if (q.node_pool.findNodes(end_ref, &end_node) != 1 or end_node[0].flags & flag_closed == 0) return error.InvalidParam;
        return q.pathToNode(end_node[0], path);
    }

    /// 中心附近互不重叠的多边形（小范围、少量结果；上游 findLocalNeighbourhood）
    pub fn findLocalNeighbourhood(q: *Query, start_ref: PolyRef, center_pos: V3, radius: Real, filter: *const QueryFilter, refs: []PolyRef, parents: ?[]PolyRef) Error!CountResult {
        if (!q.nav.isValidPolyRef(start_ref) or !common.visfinite(center_pos) or radius < 0 or !std.math.isFinite(radius)) return error.InvalidParam;
        const max_stack = 48;
        var stack: [max_stack]*Node = undefined;
        var nstack: usize = 0;
        const pool = &q.tiny_node_pool;
        pool.clear();
        const start_node = pool.getNode(start_ref, 0).?;
        start_node.pidx = 0;
        start_node.id = start_ref;
        start_node.flags = flag_closed;
        stack[0] = start_node;
        nstack = 1;
        const radius_sqr = radius * radius;
        var pa: [nm.verts_per_polygon * 3]Real = undefined;
        var pb: [nm.verts_per_polygon * 3]Real = undefined;
        var detail: Detail = .{};
        var n: usize = 0;
        if (n < refs.len) {
            refs[n] = start_ref;
            if (parents) |p| p[n] = 0;
            n += 1;
        } else detail.buffer_too_small = true;
        while (nstack > 0) {
            const cur_node = stack[0];
            for (0..nstack - 1) |k| stack[k] = stack[k + 1];
            nstack -= 1;
            const cur_ref = cur_node.id;
            const cur = q.nav.tileAndPolyByRefUnsafe(cur_ref);
            var i = cur.poly.first_link;
            while (i != nm.null_link) : (i = cur.tile.links[i].next) {
                const neighbour_ref = cur.tile.links[i].ref;
                if (neighbour_ref == 0) continue;
                const neighbour_node = pool.getNode(neighbour_ref, 0) orelse continue;
                if (neighbour_node.flags & flag_closed != 0) continue;
                const nei = q.nav.tileAndPolyByRefUnsafe(neighbour_ref);
                if (nei.poly.polyType() == .offmesh_connection) continue;
                if (!filter.passFilter(nei.poly)) continue;
                const portal = portalPoints(cur_ref, cur.poly, cur.tile, neighbour_ref, nei.poly, nei.tile) orelse continue;
                var tseg: Real = undefined;
                if (common.distancePtSegSqr2D(center_pos, portal.left, portal.right, &tseg) > radius_sqr) continue;
                // 先标访问过（重叠检查不过也不再来）
                neighbour_node.flags |= flag_closed;
                neighbour_node.pidx = pool.nodeIdx(cur_node);
                // 和已有的多边形重叠吗
                const npa = nei.poly.vert_count;
                for (0..npa) |k| pa[k * 3 ..][0..3].* = nei.tile.polyVert(nei.poly, k);
                var overlap = false;
                for (refs[0..n]) |past_ref| {
                    // 相连的不算重叠
                    var connected = false;
                    var k = cur.poly.first_link;
                    while (k != nm.null_link) : (k = cur.tile.links[k].next) {
                        if (cur.tile.links[k].ref == past_ref) {
                            connected = true;
                            break;
                        }
                    }
                    if (connected) continue;
                    const past = q.nav.tileAndPolyByRefUnsafe(past_ref);
                    const npb = past.poly.vert_count;
                    for (0..npb) |m| pb[m * 3 ..][0..3].* = past.tile.polyVert(past.poly, m);
                    if (common.overlapPolyPoly2D(&pa, npa, &pb, npb)) {
                        overlap = true;
                        break;
                    }
                }
                if (overlap) continue;
                if (n < refs.len) {
                    refs[n] = neighbour_ref;
                    if (parents) |p| p[n] = cur_ref;
                    n += 1;
                } else detail.buffer_too_small = true;
                if (nstack < max_stack) {
                    stack[nstack] = neighbour_node;
                    nstack += 1;
                }
            }
        }
        return .{ .count = n, .detail = detail };
    }

    // ─── 墙 ───

    const SegInterval = struct { ref: PolyRef, tmin: i16, tmax: i16 };

    fn insertInterval(ints: []SegInterval, nints: *usize, tmin: i16, tmax: i16, ref: PolyRef) void {
        if (nints.* + 1 > ints.len) return;
        // 插入的位置
        var idx: usize = 0;
        while (idx < nints.*) : (idx += 1) {
            if (tmax <= ints[idx].tmin) break;
        }
        @memmove(ints[idx + 1 .. nints.* + 1], ints[idx..nints.*]);
        ints[idx] = .{ .ref = ref, .tmin = tmin, .tmax = tmax };
        nints.* += 1;
    }

    /// 多边形的墙段（给 refs 时门口也返回，refs 里是邻居，墙是 0；上游 getPolyWallSegments）
    pub fn polyWallSegments(q: *const Query, ref: PolyRef, filter: *const QueryFilter, segs: [][2]V3, refs: ?[]PolyRef) Error!CountResult {
        const tp = q.nav.tileAndPolyByRef(ref) orelse return error.InvalidParam;
        const tile = tp.tile;
        const poly = tp.poly;
        var n: usize = 0;
        var ints: [16]SegInterval = undefined;
        const store_portals = refs != null;
        var detail: Detail = .{};
        const store = struct {
            fn f(s: [][2]V3, r: ?[]PolyRef, nn: *usize, a: V3, b: V3, nei: PolyRef, d: *Detail) void {
                if (nn.* < s.len) {
                    s[nn.*] = .{ a, b };
                    if (r) |rr| rr[nn.*] = nei;
                    nn.* += 1;
                } else d.buffer_too_small = true;
            }
        }.f;
        var j: usize = poly.vert_count - 1;
        for (0..poly.vert_count) |i| {
            defer j = i;
            var nints: usize = 0;
            const vj = tile.polyVert(poly, j);
            const vi = tile.polyVert(poly, i);
            if (poly.neis[j] & nm.ext_link != 0) {
                // 瓦片边：每个连接占一段
                var k = poly.first_link;
                while (k != nm.null_link) : (k = tile.links[k].next) {
                    const link = &tile.links[k];
                    if (link.edge == j and link.ref != 0) {
                        const nei = q.nav.tileAndPolyByRefUnsafe(link.ref);
                        if (filter.passFilter(nei.poly)) insertInterval(&ints, &nints, link.bmin, link.bmax, link.ref);
                    }
                }
            } else {
                // 瓦片内的边
                var nei_ref: PolyRef = 0;
                if (poly.neis[j] != 0) {
                    const idx: u32 = poly.neis[j] - 1;
                    nei_ref = q.nav.polyRefBase(tile) | idx;
                    if (!filter.passFilter(&tile.polys[idx])) nei_ref = 0;
                }
                // 通向别的多边形、又不要门口：跳过
                if (nei_ref != 0 and !store_portals) continue;
                store(segs, refs, &n, vj, vi, nei_ref, &detail);
                continue;
            }
            // 两头的哨兵
            insertInterval(&ints, &nints, -1, 0, 0);
            insertInterval(&ints, &nints, 255, 256, 0);
            for (1..nints) |k| {
                // 门口段
                if (store_portals and ints[k].ref != 0) {
                    const tmin = @as(Real, @floatFromInt(ints[k].tmin)) / 255.0;
                    const tmax = @as(Real, @floatFromInt(ints[k].tmax)) / 255.0;
                    store(segs, refs, &n, common.vlerp(vj, vi, tmin), common.vlerp(vj, vi, tmax), ints[k].ref, &detail);
                }
                // 墙段
                const imin = ints[k - 1].tmax;
                const imax = ints[k].tmin;
                if (imin != imax) {
                    const tmin = @as(Real, @floatFromInt(imin)) / 255.0;
                    const tmax = @as(Real, @floatFromInt(imax)) / 255.0;
                    store(segs, refs, &n, common.vlerp(vj, vi, tmin), common.vlerp(vj, vi, tmax), 0, &detail);
                }
            }
        }
        return .{ .count = n, .detail = detail };
    }

    /// 中心到最近的墙的距离（max_radius 以内；墙上的点不按细节网格调高度；上游 findDistanceToWall）
    pub fn findDistanceToWall(q: *Query, start_ref: PolyRef, center_pos: V3, max_radius: Real, filter: *const QueryFilter) Error!WallHit {
        if (!q.nav.isValidPolyRef(start_ref) or !common.visfinite(center_pos) or max_radius < 0 or !std.math.isFinite(max_radius)) return error.InvalidParam;
        q.startSearch(start_ref, center_pos, 0);
        var radius_sqr = max_radius * max_radius;
        var hit_pos = center_pos; // 上游这时不写（范围里没有墙时没意义）
        var detail: Detail = .{};
        while (!q.open_list.empty()) {
            const best_node = q.popClosed();
            const best_ref = best_node.id;
            const best = q.nav.tileAndPolyByRefUnsafe(best_ref);
            const parent_ref = q.parentRef(&q.node_pool, best_node);
            // 碰墙
            var j: usize = best.poly.vert_count - 1;
            for (0..best.poly.vert_count) |i| {
                defer j = i;
                // 跳过不是墙的边
                if (best.poly.neis[j] & nm.ext_link != 0) {
                    // 瓦片边：有能走的连接就不是墙
                    var solid = true;
                    var k = best.poly.first_link;
                    while (k != nm.null_link) : (k = best.tile.links[k].next) {
                        const link = &best.tile.links[k];
                        if (link.edge == j) {
                            if (link.ref != 0) {
                                const nei = q.nav.tileAndPolyByRefUnsafe(link.ref);
                                if (filter.passFilter(nei.poly)) solid = false;
                            }
                            break;
                        }
                    }
                    if (!solid) continue;
                } else if (best.poly.neis[j] != 0) {
                    // 瓦片内的边
                    const idx = best.poly.neis[j] - 1;
                    if (filter.passFilter(&best.tile.polys[idx])) continue;
                }
                const vj = best.tile.polyVert(best.poly, j);
                const vi = best.tile.polyVert(best.poly, i);
                var tseg: Real = undefined;
                const dist_sqr = common.distancePtSegSqr2D(center_pos, vj, vi, &tseg);
                if (dist_sqr > radius_sqr) continue;
                // 碰到墙，收小半径
                radius_sqr = dist_sqr;
                hit_pos = .{ vj[0] + (vi[0] - vj[0]) * tseg, vj[1] + (vi[1] - vj[1]) * tseg, vj[2] + (vi[2] - vj[2]) * tseg };
            }
            var i = best.poly.first_link;
            while (i != nm.null_link) : (i = best.tile.links[i].next) {
                const link = &best.tile.links[i];
                const neighbour_ref = link.ref;
                if (neighbour_ref == 0 or neighbour_ref == parent_ref) continue;
                const nei = q.nav.tileAndPolyByRefUnsafe(neighbour_ref);
                if (nei.poly.polyType() == .offmesh_connection) continue;
                // 圆碰不到下一个多边形
                const va = best.tile.polyVert(best.poly, link.edge);
                const vb = best.tile.polyVert(best.poly, (link.edge + 1) % best.poly.vert_count);
                var tseg: Real = undefined;
                if (common.distancePtSegSqr2D(center_pos, va, vb, &tseg) > radius_sqr) continue;
                if (!filter.passFilter(nei.poly)) continue;
                const neighbour_node = q.node_pool.getNode(neighbour_ref, 0) orelse {
                    detail.out_of_nodes = true;
                    continue;
                };
                if (neighbour_node.flags & flag_closed != 0) continue;
                if (neighbour_node.flags == 0) {
                    if (portalPoints(best_ref, best.poly, best.tile, neighbour_ref, nei.poly, nei.tile)) |p| neighbour_node.pos = midPoint(p);
                }
                const total = best_node.total + common.vdist(best_node.pos, neighbour_node.pos);
                if (neighbour_node.flags & flag_open != 0 and total >= neighbour_node.total) continue;
                neighbour_node.id = neighbour_ref;
                neighbour_node.flags &= ~flag_closed;
                neighbour_node.pidx = q.node_pool.nodeIdx(best_node);
                neighbour_node.total = total;
                if (neighbour_node.flags & flag_open != 0) {
                    q.open_list.modify(neighbour_node);
                } else {
                    neighbour_node.flags |= flag_open;
                    q.open_list.push(neighbour_node);
                }
            }
        }
        return .{ .dist = @sqrt(radius_sqr), .pos = hit_pos, .normal = common.vnormalize(common.vsub(center_pos, hit_pos)), .detail = detail };
    }

    // ─── 其他 ───

    /// 编号有效、而且过得了过滤
    pub fn isValidPolyRef(q: *const Query, ref: PolyRef, filter: *const QueryFilter) bool {
        const tp = q.nav.tileAndPolyByRef(ref) orelse return false;
        return filter.passFilter(tp.poly);
    }

    /// 上一次图搜索（A* 或 Dijkstra）里这个多边形在关闭表里吗
    pub fn isInClosedList(q: *Query, ref: PolyRef) bool {
        var nodes: [node_mod.max_states_per_node]*Node = undefined;
        const n = q.node_pool.findNodes(ref, &nodes);
        for (nodes[0..n]) |nd| {
            if (nd.flags & flag_closed != 0) return true;
        }
        return false;
    }
};

/// from 到 to 的门口端点（上游 getPortalPoints）：离网连接的门口是一个点；瓦片边上的连接夹到它占的那一段
fn portalPoints(from: PolyRef, from_poly: *const Poly, from_tile: *const MeshTile, to: PolyRef, to_poly: *const Poly, to_tile: *const MeshTile) ?Portal {
    // 指向 to 的连接
    var link: ?*const nm.Link = null;
    var i = from_poly.first_link;
    while (i != nm.null_link) : (i = from_tile.links[i].next) {
        if (from_tile.links[i].ref == to) {
            link = &from_tile.links[i];
            break;
        }
    }
    const l = link orelse return null;
    // 离网连接
    if (from_poly.polyType() == .offmesh_connection) {
        const v = from_tile.polyVert(from_poly, l.edge);
        return .{ .left = v, .right = v };
    }
    if (to_poly.polyType() == .offmesh_connection) {
        var k = to_poly.first_link;
        while (k != nm.null_link) : (k = to_tile.links[k].next) {
            if (to_tile.links[k].ref == from) {
                const v = to_tile.polyVert(to_poly, to_tile.links[k].edge);
                return .{ .left = v, .right = v };
            }
        }
        return null;
    }
    // 门口的两个顶点
    const v0 = from_tile.polyVert(from_poly, l.edge);
    const v1 = from_tile.polyVert(from_poly, (l.edge + 1) % from_poly.vert_count);
    var p: Portal = .{ .left = v0, .right = v1 };
    // 瓦片边上的连接：夹到它占的那一段
    if (l.side != 0xff and (l.bmin != 0 or l.bmax != 255)) {
        const s: Real = 1.0 / 255.0;
        p.left = common.vlerp(v0, v1, @as(Real, @floatFromInt(l.bmin)) * s);
        p.right = common.vlerp(v0, v1, @as(Real, @floatFromInt(l.bmax)) * s);
    }
    return p;
}

fn midPoint(p: Portal) V3 {
    return .{ (p.left[0] + p.right[0]) * 0.5, (p.left[1] + p.right[1]) * 0.5, (p.left[2] + p.right[2]) * 0.5 };
}
