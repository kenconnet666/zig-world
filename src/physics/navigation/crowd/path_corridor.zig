//! 路径走廊：角色当前位置（在第一个多边形里）到目标（在最后一个多边形里）的多边形序列。角色移动、目标移动时局部调整走廊，
//! 定期用射线 / 局部搜索抄近路；拉直出前面的几个拐点给转向用（上游 dtPathCorridor）。
//! 移植自 recastnavigation 9f4ce64 DetourCrowd/Include/DetourPathCorridor.h、Source/DetourPathCorridor.cpp（zlib）。
const std = @import("std");
const common = @import("../detour/common.zig");
const nm = @import("../detour/nav_mesh.zig");
const dt_query = @import("../detour/query.zig");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Vec3d = math.Vec3d;
const PolyRef = nm.PolyRef;
const Query = dt_query.Query;
const QueryFilter = dt_query.QueryFilter;

/// 角色往前走后（visited 是 moveAlongSurface 经过的多边形）调整走廊的开头（上游 dtMergeCorridorStartMoved）
pub fn mergeCorridorStartMoved(path: []PolyRef, npath: usize, visited: []const PolyRef) usize {
    const max_path = path.len;
    // 最远的公共多边形
    var furthest_path: ?usize = null;
    var furthest_visited: usize = 0;
    var i = npath;
    while (i > 0) {
        i -= 1;
        var found = false;
        var j = visited.len;
        while (j > 0) {
            j -= 1;
            if (path[i] == visited[j]) {
                furthest_path = i;
                furthest_visited = j;
                found = true;
            }
        }
        if (found) break;
    }
    // 没有交点：走廊不变
    const fp = furthest_path orelse return npath;
    // 走廊开头换成走过的多边形
    const req = visited.len - furthest_visited;
    const orig = @min(fp + 1, npath);
    var size: usize = if (npath > orig) npath - orig else 0;
    if (req + size > max_path) size = max_path -| req;
    if (size > 0) @memmove(path[req..][0..size], path[orig..][0..size]);
    for (0..@min(req, max_path)) |k| path[k] = visited[(visited.len - 1) - k];
    return req + size;
}

/// 目标移动后调整走廊的末尾（上游 dtMergeCorridorEndMoved）
pub fn mergeCorridorEndMoved(path: []PolyRef, npath: usize, visited: []const PolyRef) usize {
    const max_path = path.len;
    var furthest_path: ?usize = null;
    var furthest_visited: usize = 0;
    for (0..npath) |i| {
        var found = false;
        var j = visited.len;
        while (j > 0) {
            j -= 1;
            if (path[i] == visited[j]) {
                furthest_path = i;
                furthest_visited = j;
                found = true;
            }
        }
        if (found) break;
    }
    const fp = furthest_path orelse return npath;
    const ppos = fp + 1;
    const vpos = furthest_visited + 1;
    const count = @min(visited.len - vpos, max_path - ppos);
    @memcpy(path[ppos..][0..count], visited[vpos..][0..count]);
    return ppos + count;
}

/// 抄近路（visited 从走廊的第一个多边形开始）后调整走廊的开头（上游 dtMergeCorridorStartShortcut）
pub fn mergeCorridorStartShortcut(path: []PolyRef, npath: usize, visited: []const PolyRef) usize {
    const max_path = path.len;
    var furthest_path: ?usize = null;
    var furthest_visited: usize = 0;
    var i = npath;
    while (i > 0) {
        i -= 1;
        var found = false;
        var j = visited.len;
        while (j > 0) {
            j -= 1;
            if (path[i] == visited[j]) {
                furthest_path = i;
                furthest_visited = j;
                found = true;
            }
        }
        if (found) break;
    }
    const fp = furthest_path orelse return npath;
    const req = furthest_visited;
    if (req == 0) return npath;
    const orig = fp;
    var size: usize = if (npath > orig) npath - orig else 0;
    if (req + size > max_path) size = max_path -| req;
    if (size > 0) @memmove(path[req..][0..size], path[orig..][0..size]);
    @memcpy(path[0..req], visited[0..req]);
    return req + size;
}

pub const Corners = struct {
    verts: []Vec3d,
    flags: []u8,
    polys: []PolyRef,
};

pub const PathCorridor = struct {
    pos: Vec3d = .{ 0, 0, 0 },
    target: Vec3d = .{ 0, 0, 0 },
    path: []PolyRef,
    npath: usize = 0,

    pub fn init(gpa: Allocator, max_path: usize) Allocator.Error!PathCorridor {
        return .{ .path = try gpa.alloc(PolyRef, max_path) };
    }

    pub fn deinit(c: *PathCorridor, gpa: Allocator) void {
        gpa.free(c.path);
        c.* = undefined;
    }

    /// 走廊只剩 ref 一个多边形，目标就是位置
    pub fn reset(c: *PathCorridor, ref: PolyRef, pos: Vec3d) void {
        c.pos = pos;
        c.target = pos;
        c.path[0] = ref;
        c.npath = 1;
    }

    /// 从位置往目标拉直出的拐点（最多 out 的长度 − 1 个；目标够近时它是最后一个，多边形为 0）
    pub fn findCorners(c: *const PathCorridor, out: Corners, query: *const Query) usize {
        const min_target_dist = 0.01;
        const r = query.findStraightPath(c.pos, c.target, c.path[0..c.npath], .{ .points = out.verts, .flags = out.flags, .refs = out.polys }, 0) catch return 0;
        var ncorners = r.count;
        // 去掉开头离得太近的点
        while (ncorners > 0) {
            if (out.flags[0] & dt_query.straightpath_offmesh_connection != 0 or common.vdist2DSqr(out.verts[0], c.pos) > min_target_dist * min_target_dist) break;
            ncorners -= 1;
            if (ncorners > 0) {
                @memmove(out.flags[0..ncorners], out.flags[1 .. ncorners + 1]);
                @memmove(out.polys[0..ncorners], out.polys[1 .. ncorners + 1]);
                @memmove(out.verts[0..ncorners], out.verts[1 .. ncorners + 1]);
            }
        }
        // 离网连接之后的点不要
        for (0..ncorners) |i| {
            if (out.flags[i] & dt_query.straightpath_offmesh_connection != 0) {
                ncorners = i + 1;
                break;
            }
        }
        return ncorners;
    }

    /// next 从当前位置看得见（射线打得过去）时直接朝它走，走廊开头抄近路（上游 optimizePathVisibility）
    pub fn optimizePathVisibility(c: *PathCorridor, next: Vec3d, path_optimization_range: f64, query: *const Query, filter: *const QueryFilter) void {
        var dist = common.vdist2D(c.pos, next);
        // 太近了不用
        if (dist < 0.01) return;
        // 稍微多打一点（瓦片网格的空地上更容易抄到近路）
        dist = @min(dist + 0.01, path_optimization_range);
        const delta = (next - c.pos);
        const goal = c.pos + math.scale(delta, path_optimization_range / dist);
        const max_res = 32;
        var res: [max_res]PolyRef = undefined;
        const hit = query.raycast(c.path[0], c.pos, goal, filter, 0, &res, 0) catch return;
        if (hit.path_count > 1 and hit.t > 0.99) c.npath = mergeCorridorStartShortcut(c.path, c.npath, res[0..hit.path_count]);
    }

    /// 局部重新寻路（几步 A*）优化走廊（上游 optimizePathTopology）
    pub fn optimizePathTopology(c: *PathCorridor, query: *Query, filter: *const QueryFilter) bool {
        if (c.npath < 3) return false;
        const max_iter = 32;
        const max_res = 32;
        var res: [max_res]PolyRef = undefined;
        _ = query.initSlicedFindPath(c.path[0], c.path[c.npath - 1], c.pos, c.target, filter, 0) catch return false;
        _ = query.updateSlicedFindPath(max_iter);
        const r = query.finalizeSlicedFindPathPartial(c.path[0..c.npath], &res) catch return false;
        if (r.count == 0) return false;
        c.npath = mergeCorridorStartShortcut(c.path, c.npath, res[0..r.count]);
        return true;
    }

    /// 走廊推进到离网连接之后：refs 是 [离网连接前的多边形, 离网连接]，返回两个端点（上游 moveOverOffmeshConnection）
    pub fn moveOverOffmeshConnection(c: *PathCorridor, off_mesh_con_ref: PolyRef, refs: *[2]PolyRef, query: *const Query) ?[2]Vec3d {
        var prev_ref: PolyRef = 0;
        var poly_ref = c.path[0];
        var npos: usize = 0;
        while (npos < c.npath and poly_ref != off_mesh_con_ref) {
            prev_ref = poly_ref;
            poly_ref = c.path[npos];
            npos += 1;
        }
        // 找不到这个离网连接
        if (npos == c.npath) return null;
        // 去掉走过的
        @memmove(c.path[0 .. c.npath - npos], c.path[npos..c.npath]);
        c.npath -= npos;
        refs.* = .{ prev_ref, poly_ref };
        const ends = query.nav.offMeshConnectionPolyEndPoints(prev_ref, poly_ref) catch return null;
        c.pos = ends[1];
        return ends;
    }

    /// 位置换成安全的位置（走廊开头的多边形也换掉）（上游 fixPathStart）
    pub fn fixPathStart(c: *PathCorridor, safe_ref: PolyRef, safe_pos: Vec3d) void {
        c.pos = safe_pos;
        if (c.npath < 3 and c.npath > 0) {
            c.path[2] = c.path[c.npath - 1];
            c.path[0] = safe_ref;
            c.path[1] = 0;
            c.npath = 3;
        } else {
            c.path[0] = safe_ref;
            c.path[1] = 0;
        }
    }

    /// 走廊里无效的多边形截掉；第一个就无效时换成安全的位置（上游 trimInvalidPath）
    pub fn trimInvalidPath(c: *PathCorridor, safe_ref: PolyRef, safe_pos: Vec3d, query: *const Query, filter: *const QueryFilter) void {
        var n: usize = 0;
        while (n < c.npath and query.isValidPolyRef(c.path[n], filter)) n += 1;
        // 都有效
        if (n == c.npath) return;
        if (n == 0) {
            c.pos = safe_pos;
            c.path[0] = safe_ref;
            c.npath = 1;
        } else {
            c.npath = n;
        }
        // 目标夹到最后一个多边形上
        if (query.closestPointOnPolyBoundary(c.path[c.npath - 1], c.target)) |p| c.target = p else |_| {}
    }

    /// 前 max_look_ahead 个多边形都还有效、过得了过滤吗
    pub fn isValid(c: *const PathCorridor, max_look_ahead: usize, query: *const Query, filter: *const QueryFilter) bool {
        for (c.path[0..@min(c.npath, max_look_ahead)]) |p| {
            if (!query.isValidPolyRef(p, filter)) return false;
        }
        return true;
    }

    /// 位置沿网格表面移到 npos，走廊开头跟着调整（上游 movePosition）
    pub fn movePosition(c: *PathCorridor, npos: Vec3d, query: *Query, filter: *const QueryFilter) bool {
        const max_visited = 16;
        var visited: [max_visited]PolyRef = undefined;
        const r = query.moveAlongSurface(c.path[0], c.pos, npos, filter, &visited) catch return false;
        c.npath = mergeCorridorStartMoved(c.path, c.npath, visited[0..r.visited_count]);
        // 贴到网格表面上
        var result = r.pos;
        result[1] = query.polyHeight(c.path[0], result) catch c.pos[1];
        c.pos = result;
        return true;
    }

    /// 目标沿网格表面移到 npos，走廊末尾跟着调整（上游 moveTargetPosition）
    pub fn moveTargetPosition(c: *PathCorridor, npos: Vec3d, query: *Query, filter: *const QueryFilter) bool {
        const max_visited = 16;
        var visited: [max_visited]PolyRef = undefined;
        const r = query.moveAlongSurface(c.path[c.npath - 1], c.target, npos, filter, &visited) catch return false;
        c.npath = mergeCorridorEndMoved(c.path, c.npath, visited[0..r.visited_count]);
        c.target = r.pos;
        return true;
    }

    /// 换一条走廊和目标（目标在最后一个多边形里）
    pub fn setCorridor(c: *PathCorridor, target: Vec3d, path: []const PolyRef) void {
        std.debug.assert(path.len > 0 and path.len <= c.path.len);
        c.target = target;
        @memcpy(c.path[0..path.len], path);
        c.npath = path.len;
    }

    pub fn firstPoly(c: *const PathCorridor) PolyRef {
        return if (c.npath > 0) c.path[0] else 0;
    }

    pub fn lastPoly(c: *const PathCorridor) PolyRef {
        return if (c.npath > 0) c.path[c.npath - 1] else 0;
    }
};

test "走廊合并：往前走、目标移动、抄近路" {
    var buf: [8]PolyRef = .{ 1, 2, 3, 4, 0, 0, 0, 0 };
    // 从 1 走到 2 再到 5（离开了走廊又回到 3）
    var n = mergeCorridorStartMoved(&buf, 4, &.{ 1, 2, 3 });
    try std.testing.expectEqualSlices(PolyRef, &.{ 3, 4 }, buf[0..n]);
    buf = .{ 1, 2, 3, 4, 0, 0, 0, 0 };
    n = mergeCorridorEndMoved(&buf, 4, &.{ 4, 7, 8 });
    try std.testing.expectEqualSlices(PolyRef, &.{ 1, 2, 3, 4, 7, 8 }, buf[0..n]);
    buf = .{ 1, 2, 3, 4, 0, 0, 0, 0 };
    n = mergeCorridorStartShortcut(&buf, 4, &.{ 1, 9, 3 });
    try std.testing.expectEqualSlices(PolyRef, &.{ 1, 9, 3, 4 }, buf[0..n]);
}
