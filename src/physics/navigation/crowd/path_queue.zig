//! 寻路队列：最多 8 个寻路请求，每帧给一共若干步 A*（分片找路），结果没人取的几帧后释放（上游 dtPathQueue）。
//! 移植自 recastnavigation 9f4ce64 DetourCrowd/Include/DetourPathQueue.h、Source/DetourPathQueue.cpp（zlib）。
const std = @import("std");
const dt_query = @import("../detour/query.zig");
const nm = @import("../detour/nav_mesh.zig");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Vec3d = math.Vec3d;
const PolyRef = nm.PolyRef;
const Query = dt_query.Query;
const QueryFilter = dt_query.QueryFilter;
const Detail = dt_query.Detail;

pub const Ref = u32;
pub const invalid: Ref = 0;

/// 请求的状态（上游用 dtStatus，0 是还没开始）
pub const Status = enum { not_started, in_progress, success, failure };

const PathQuery = struct {
    ref: Ref = invalid,
    start_pos: Vec3d = .{ 0, 0, 0 },
    end_pos: Vec3d = .{ 0, 0, 0 },
    start_ref: PolyRef = 0,
    end_ref: PolyRef = 0,
    path: []PolyRef,
    npath: usize = 0,
    status: Status = .not_started,
    detail: Detail = .{},
    keep_alive: u32 = 0,
    filter: *const QueryFilter = undefined,
};

const max_queue = 8;
/// 结果几帧没人取就释放
const max_keep_alive = 2;

pub const PathQueue = struct {
    gpa: Allocator,
    queue: [max_queue]PathQuery,
    next_handle: Ref = 1,
    queue_head: usize = 0,
    query: Query,

    pub fn init(gpa: Allocator, max_path_size: usize, max_search_node_count: usize, nav: *const nm.NavMesh) dt_query.Error!PathQueue {
        var q: PathQueue = .{ .gpa = gpa, .queue = undefined, .query = try Query.init(gpa, nav, max_search_node_count) };
        var made: usize = 0;
        errdefer {
            for (q.queue[0..made]) |pq| gpa.free(pq.path);
            q.query.deinit();
        }
        for (&q.queue) |*pq| {
            pq.* = .{ .path = try gpa.alloc(PolyRef, max_path_size) };
            made += 1;
        }
        return q;
    }

    pub fn deinit(q: *PathQueue) void {
        for (q.queue) |pq| q.gpa.free(pq.path);
        q.query.deinit();
        q.* = undefined;
    }

    /// 推进请求，一共最多 max_iters 步
    pub fn update(q: *PathQueue, max_iters: usize) void {
        var iter_count: isize = @intCast(max_iters);
        for (0..max_queue) |_| {
            const pq = &q.queue[q.queue_head % max_queue];
            // 空的
            if (pq.ref == invalid) {
                q.queue_head += 1;
                continue;
            }
            // 做完的：几帧没人取就释放
            if (pq.status == .success or pq.status == .failure) {
                pq.keep_alive += 1;
                if (pq.keep_alive > max_keep_alive) {
                    pq.ref = invalid;
                    pq.status = .not_started;
                }
                q.queue_head += 1;
                continue;
            }
            // 开始
            if (pq.status == .not_started) {
                const st = q.query.initSlicedFindPath(pq.start_ref, pq.end_ref, pq.start_pos, pq.end_pos, pq.filter, 0) catch dt_query.SlicedStatus{ .state = .failure };
                pq.status = toStatus(st.state);
            }
            // 进行中
            if (pq.status == .in_progress) {
                const st = q.query.updateSlicedFindPath(@intCast(@max(iter_count, 0)));
                pq.status = toStatus(st.state);
                iter_count -= @intCast(st.done_iters);
            }
            if (pq.status == .success) {
                if (q.query.finalizeSlicedFindPath(pq.path)) |r| {
                    pq.npath = r.count;
                    pq.detail = r.detail;
                } else |_| {
                    pq.status = .failure;
                }
            }
            if (iter_count <= 0) break;
            q.queue_head += 1;
        }
    }

    fn toStatus(s: dt_query.SlicedState) Status {
        return switch (s) {
            .failure => .failure,
            .in_progress => .in_progress,
            .success => .success,
        };
    }

    /// 加一个请求；队列满了返回 invalid。filter 要在请求做完前一直有效
    pub fn request(q: *PathQueue, start_ref: PolyRef, end_ref: PolyRef, start_pos: Vec3d, end_pos: Vec3d, filter: *const QueryFilter) Ref {
        for (&q.queue) |*pq| {
            if (pq.ref != invalid) continue;
            const ref = q.next_handle;
            q.next_handle +%= 1;
            if (q.next_handle == invalid) q.next_handle += 1;
            pq.* = .{ .ref = ref, .start_pos = start_pos, .start_ref = start_ref, .end_pos = end_pos, .end_ref = end_ref, .path = pq.path, .filter = filter };
            return ref;
        }
        return invalid;
    }

    /// 请求的状态；不在队列里的是 failure
    pub fn requestStatus(q: *const PathQueue, ref: Ref) Status {
        for (q.queue) |pq| {
            if (pq.ref == ref) return pq.status;
        }
        return .failure;
    }

    pub const PathResult = struct { count: usize, detail: Detail };

    /// 取结果并释放请求；不在队列里是 null
    pub fn pathResult(q: *PathQueue, ref: Ref, path: []PolyRef) ?PathResult {
        for (&q.queue) |*pq| {
            if (pq.ref != ref) continue;
            const detail = pq.detail;
            pq.ref = invalid;
            pq.status = .not_started;
            const n = @min(pq.npath, path.len);
            @memcpy(path[0..n], pq.path[0..n]);
            return .{ .count = n, .detail = detail };
        }
        return null;
    }
};
