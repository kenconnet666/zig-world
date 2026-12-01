//! 局部边界：角色附近的墙段（最多 8 段，按距离排），给避让当障碍用（上游 dtLocalBoundary）。
//! 移植自 recastnavigation 9f4ce64 DetourCrowd/Include/DetourLocalBoundary.h、Source/DetourLocalBoundary.cpp（zlib）。
const std = @import("std");
const Real = @import("../real.zig").Real;
const common = @import("../detour/common.zig");
const nm = @import("../detour/nav_mesh.zig");
const dt_query = @import("../detour/query.zig");
const V3 = common.V3;
const PolyRef = nm.PolyRef;

const max_local_segs = 8;
const max_local_polys = 16;

pub const Segment = struct {
    /// 起点和终点
    s: [2]V3,
    /// 距离平方（裁剪用）
    d: Real,
};

pub const LocalBoundary = struct {
    center: V3 = .{ common.flt_max, common.flt_max, common.flt_max },
    segs: [max_local_segs]Segment = undefined,
    nsegs: usize = 0,
    polys: [max_local_polys]PolyRef = undefined,
    npolys: usize = 0,

    pub fn reset(b: *LocalBoundary) void {
        b.* = .{};
    }

    /// 按距离插进去（满了时最远的挤掉）
    fn addSegment(b: *LocalBoundary, dist: Real, s: [2]V3) void {
        var at: usize = undefined;
        if (b.nsegs == 0) {
            at = 0;
        } else if (dist >= b.segs[b.nsegs - 1].d) {
            // 比最后一个还远
            if (b.nsegs >= max_local_segs) return;
            at = b.nsegs;
        } else {
            // 插在中间
            var i: usize = 0;
            while (i < b.nsegs) : (i += 1) {
                if (dist <= b.segs[i].d) break;
            }
            const tgt = i + 1;
            const n = @min(b.nsegs - i, max_local_segs - tgt);
            @memmove(b.segs[tgt..][0..n], b.segs[i..][0..n]);
            at = i;
        }
        b.segs[at] = .{ .d = dist, .s = s };
        if (b.nsegs < max_local_segs) b.nsegs += 1;
    }

    /// 以 pos 为中心重新收集：局部邻域里的多边形、它们的墙段里离得够近的
    pub fn update(b: *LocalBoundary, ref: PolyRef, pos: V3, collision_query_range: Real, query: *dt_query.Query, filter: *const dt_query.QueryFilter) void {
        const max_segs_per_poly = nm.verts_per_polygon * 3;
        if (ref == 0) {
            b.reset();
            return;
        }
        b.center = pos;
        // 先找互不重叠的多边形
        b.npolys = if (query.findLocalNeighbourhood(ref, pos, collision_query_range, filter, &b.polys, null)) |r| r.count else |_| 0;
        // 再收墙段
        b.nsegs = 0;
        var segs: [max_segs_per_poly][2]V3 = undefined;
        for (b.polys[0..b.npolys]) |p| {
            const nsegs = if (query.polyWallSegments(p, filter, &segs, null)) |r| r.count else |_| 0;
            for (segs[0..nsegs]) |s| {
                // 太远的不要
                var tseg: Real = undefined;
                const dist_sqr = common.distancePtSegSqr2D(pos, s[0], s[1], &tseg);
                if (dist_sqr > collision_query_range * collision_query_range) continue;
                b.addSegment(dist_sqr, s);
            }
        }
    }

    /// 多边形都还有效、还过得了过滤吗
    pub fn isValid(b: *const LocalBoundary, query: *const dt_query.Query, filter: *const dt_query.QueryFilter) bool {
        if (b.npolys == 0) return false;
        for (b.polys[0..b.npolys]) |p| {
            if (!query.isValidPolyRef(p, filter)) return false;
        }
        return true;
    }
};
