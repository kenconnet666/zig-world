//! 群体：管一群角色在导航网格上走（上游 dtCrowd）。每帧：检查路径还有效吗、处理寻路请求（先快速搜几步，
//! 走不到就进寻路队列）、定期局部优化走廊、找邻居和附近的墙、拉直出拐点（能看见下下个拐点就抄近路）、
//! 触发离网连接、算转向（平滑转弯、到终点减速、分离）、避让采样、积分、解相互穿透、沿网格表面移动、离网连接的动画。
//! 移植自 recastnavigation 9f4ce64 DetourCrowd/Include/DetourCrowd.h、Source/DetourCrowd.cpp（zlib）。
//!
//! 和上游不同（自己定的）：初始化失败走 Zig 错误；角色序号用 usize、找不到空位返回 null；过滤器数组直接是字段。
const std = @import("std");
const Real = @import("../real.zig").Real;
const common = @import("../detour/common.zig");
const nm = @import("../detour/nav_mesh.zig");
const dt_query = @import("../detour/query.zig");
const ProximityGrid = @import("proximity_grid.zig").ProximityGrid;
const path_queue = @import("path_queue.zig");
const LocalBoundary = @import("local_boundary.zig").LocalBoundary;
const PathCorridor = @import("path_corridor.zig").PathCorridor;
const avoidance = @import("obstacle_avoidance.zig");
const Allocator = std.mem.Allocator;
const V3 = common.V3;
const PolyRef = nm.PolyRef;
const Query = dt_query.Query;
const QueryFilter = dt_query.QueryFilter;

/// 每个角色转向时最多考虑几个邻居
pub const max_neighbours = 6;
/// 每个角色往前看几个拐点（实际有用的少一个）
pub const max_corners = 4;
pub const max_obstacle_avoidance_params = 8;
pub const max_query_filter_type = 16;

const max_iters_per_update = 100;
const max_pathqueue_nodes = 4096;
const max_common_nodes = 512;

pub const Neighbour = struct {
    /// 邻居在群体里的序号
    idx: usize,
    /// 距离平方（xz）
    dist: Real,
};

pub const AgentState = enum { invalid, walking, offmesh };

pub const MoveRequestState = enum { none, failed, valid, requesting, waiting_for_queue, waiting_for_path, velocity };

/// 转向行为的开关（位和上游 DT_CROWD_* 一致）
pub const UpdateFlags = packed struct(u8) {
    anticipate_turns: bool = false,
    obstacle_avoidance: bool = false,
    separation: bool = false,
    /// 用 optimizePathVisibility 抄近路
    optimize_vis: bool = false,
    /// 用 optimizePathTopology 局部重新寻路
    optimize_topo: bool = false,
    _: u3 = 0,
};

pub const AgentParams = struct {
    radius: Real,
    height: Real,
    max_acceleration: Real,
    max_speed: Real,
    /// 多近的东西才参与转向
    collision_query_range: Real,
    /// 走廊抄近路的射线长度
    path_optimization_range: Real,
    /// 分离的力度
    separation_weight: Real,
    update_flags: UpdateFlags,
    obstacle_avoidance_type: u8 = 0,
    query_filter_type: u8 = 0,
    user_data: ?*anyopaque = null,
};

pub const Agent = struct {
    active: bool = false,
    state: AgentState = .invalid,
    /// 有路径但走不到要去的地方
    partial: bool = false,
    corridor: PathCorridor,
    boundary: LocalBoundary = .{},
    /// 距上次优化走廊的时间
    topology_opt_time: Real = 0,
    neis: [max_neighbours]Neighbour = undefined,
    nneis: usize = 0,
    desired_speed: Real = 0,
    /// 当前位置
    npos: V3 = .{ 0, 0, 0 },
    /// 解穿透时累计的位移
    disp: V3 = .{ 0, 0, 0 },
    /// 期望速度（按路径每帧重算）
    dvel: V3 = .{ 0, 0, 0 },
    /// 避让调整后的期望速度
    nvel: V3 = .{ 0, 0, 0 },
    /// 实际速度（nvel → vel 受最大加速度限制）
    vel: V3 = .{ 0, 0, 0 },
    params: AgentParams = undefined,
    corner_verts: [max_corners]V3 = undefined,
    corner_flags: [max_corners]u8 = undefined,
    corner_polys: [max_corners]PolyRef = undefined,
    ncorners: usize = 0,
    target_state: MoveRequestState = .none,
    target_ref: PolyRef = 0,
    /// 目标位置（按速度移动时是速度）
    target_pos: V3 = .{ 0, 0, 0 },
    target_pathq_ref: path_queue.Ref = path_queue.invalid,
    /// 正在重新规划
    target_replan: bool = false,
    target_replan_time: Real = 0,
};

const AgentAnimation = struct {
    active: bool = false,
    init_pos: V3 = .{ 0, 0, 0 },
    start_pos: V3 = .{ 0, 0, 0 },
    end_pos: V3 = .{ 0, 0, 0 },
    poly_ref: PolyRef = 0,
    t: Real = 0,
    tmax: Real = 0,
};

/// 调试信息（idx 那个角色的抄近路射线和避让采样）
pub const DebugInfo = struct {
    idx: ?usize,
    opt_start: V3 = .{ 0, 0, 0 },
    opt_end: V3 = .{ 0, 0, 0 },
    vod: ?*avoidance.DebugData = null,
};

fn tween(t: Real, t0: Real, t1: Real) Real {
    return std.math.clamp((t - t0) / (t1 - t0), 0.0, 1.0);
}

/// 速度按最大加速度朝 nvel 变，再积分位置
fn integrate(ag: *Agent, dt: Real) void {
    const max_delta = ag.params.max_acceleration * dt;
    var dv = common.vsub(ag.nvel, ag.vel);
    const ds = common.vlen(dv);
    if (ds > max_delta) dv = common.vscale(dv, max_delta / ds);
    ag.vel = common.vadd(ag.vel, dv);
    if (common.vlen(ag.vel) > 0.0001) ag.npos = common.vmad(ag.npos, ag.vel, dt) else ag.vel = .{ 0, 0, 0 };
}

fn overOffmeshConnection(ag: *const Agent, radius: Real) bool {
    if (ag.ncorners == 0) return false;
    if (ag.corner_flags[ag.ncorners - 1] & dt_query.straightpath_offmesh_connection == 0) return false;
    return common.vdist2DSqr(ag.npos, ag.corner_verts[ag.ncorners - 1]) < radius * radius;
}

fn distanceToGoal(ag: *const Agent, range: Real) Real {
    if (ag.ncorners == 0) return range;
    if (ag.corner_flags[ag.ncorners - 1] & dt_query.straightpath_end != 0) return @min(common.vdist2D(ag.npos, ag.corner_verts[ag.ncorners - 1]), range);
    return range;
}

/// 朝第一个拐点、带一点第二个拐点方向的平滑转向
fn calcSmoothSteerDirection(ag: *const Agent) V3 {
    if (ag.ncorners == 0) return .{ 0, 0, 0 };
    const p0 = ag.corner_verts[0];
    const p1 = ag.corner_verts[@min(1, ag.ncorners - 1)];
    var dir0 = common.vsub(p0, ag.npos);
    var dir1 = common.vsub(p1, ag.npos);
    dir0[1] = 0;
    dir1[1] = 0;
    const len0 = common.vlen(dir0);
    const len1 = common.vlen(dir1);
    if (len1 > 0.001) dir1 = common.vscale(dir1, 1.0 / len1);
    return common.vnormalize(.{ dir0[0] - dir1[0] * len0 * 0.5, 0, dir0[2] - dir1[2] * len0 * 0.5 });
}

fn calcStraightSteerDirection(ag: *const Agent) V3 {
    if (ag.ncorners == 0) return .{ 0, 0, 0 };
    var dir = common.vsub(ag.corner_verts[0], ag.npos);
    dir[1] = 0;
    return common.vnormalize(dir);
}

/// 按距离插进邻居列表（满了时最远的挤掉）
fn addNeighbour(idx: usize, dist: Real, neis: []Neighbour, nneis: usize) usize {
    const max_neis = neis.len;
    var at: usize = undefined;
    if (nneis == 0) {
        at = 0;
    } else if (dist >= neis[nneis - 1].dist) {
        if (nneis >= max_neis) return nneis;
        at = nneis;
    } else {
        var i: usize = 0;
        while (i < nneis) : (i += 1) {
            if (dist <= neis[i].dist) break;
        }
        const tgt = i + 1;
        const n = @min(nneis - i, max_neis - tgt);
        @memmove(neis[tgt..][0..n], neis[i..][0..n]);
        at = i;
    }
    neis[at] = .{ .idx = idx, .dist = dist };
    return @min(nneis + 1, max_neis);
}

/// 按某个时间从大到小插进队列（满了时最小的挤掉）
fn addToQueue(comptime field: []const u8, newag: *Agent, agents: []*Agent, nagents: usize) usize {
    const max_agents = agents.len;
    var slot: usize = undefined;
    if (nagents == 0) {
        slot = 0;
    } else if (@field(newag, field) <= @field(agents[nagents - 1], field)) {
        if (nagents >= max_agents) return nagents;
        slot = nagents;
    } else {
        var i: usize = 0;
        while (i < nagents) : (i += 1) {
            if (@field(newag, field) >= @field(agents[i], field)) break;
        }
        const tgt = i + 1;
        const n = @min(nagents - i, max_agents - tgt);
        @memmove(agents[tgt..][0..n], agents[i..][0..n]);
        slot = i;
    }
    agents[slot] = newag;
    return @min(nagents + 1, max_agents);
}

pub const Crowd = struct {
    gpa: Allocator,
    agents: []Agent,
    active_agents: []*Agent,
    agent_anims: []AgentAnimation,
    pathq: path_queue.PathQueue,
    obstacle_query_params: [max_obstacle_avoidance_params]avoidance.Params,
    obstacle_query: avoidance.ObstacleAvoidanceQuery,
    grid: ProximityGrid,
    path_result: []PolyRef,
    agent_placement_half_extents: V3,
    filters: [max_query_filter_type]QueryFilter = @splat(.{}),
    max_agent_radius: Real,
    velocity_sample_count: usize = 0,
    /// 局部搜索用（节点池不用大）
    query: Query,

    /// max_agent_radius：加进来的角色半径都不超过它
    pub fn init(gpa: Allocator, max_agents: usize, max_agent_radius: Real, nav: *const nm.NavMesh) dt_query.Error!Crowd {
        var grid = try ProximityGrid.init(gpa, max_agents * 4, max_agent_radius * 3);
        errdefer grid.deinit(gpa);
        var obstacle_query = try avoidance.ObstacleAvoidanceQuery.init(gpa, 6, 8);
        errdefer obstacle_query.deinit(gpa);
        const max_path_result = 256;
        const path_result = try gpa.alloc(PolyRef, max_path_result);
        errdefer gpa.free(path_result);
        var pathq = try path_queue.PathQueue.init(gpa, max_path_result, max_pathqueue_nodes, nav);
        errdefer pathq.deinit();
        const agents = try gpa.alloc(Agent, max_agents);
        errdefer gpa.free(agents);
        var made: usize = 0;
        errdefer for (agents[0..made]) |*a| a.corridor.deinit(gpa);
        for (agents) |*a| {
            a.* = .{ .corridor = try PathCorridor.init(gpa, max_path_result) };
            made += 1;
        }
        const active_agents = try gpa.alloc(*Agent, max_agents);
        errdefer gpa.free(active_agents);
        const agent_anims = try gpa.alloc(AgentAnimation, max_agents);
        errdefer gpa.free(agent_anims);
        @memset(agent_anims, .{});
        const query = try Query.init(gpa, nav, max_common_nodes);
        const default_params: avoidance.Params = .{ .vel_bias = 0.4, .weight_des_vel = 2.0, .weight_cur_vel = 0.75, .weight_side = 0.75, .weight_toi = 2.5, .horiz_time = 2.5, .grid_size = 33, .adaptive_divs = 7, .adaptive_rings = 2, .adaptive_depth = 5 };
        return .{
            .gpa = gpa,
            .agents = agents,
            .active_agents = active_agents,
            .agent_anims = agent_anims,
            .pathq = pathq,
            .obstacle_query_params = @splat(default_params),
            .obstacle_query = obstacle_query,
            .grid = grid,
            .path_result = path_result,
            // 比角色半径大：找回丢失的角色也用它
            .agent_placement_half_extents = .{ max_agent_radius * 2.0, max_agent_radius * 1.5, max_agent_radius * 2.0 },
            .max_agent_radius = max_agent_radius,
            .query = query,
        };
    }

    pub fn deinit(c: *Crowd) void {
        const gpa = c.gpa;
        for (c.agents) |*a| a.corridor.deinit(gpa);
        gpa.free(c.agents);
        gpa.free(c.active_agents);
        gpa.free(c.agent_anims);
        gpa.free(c.path_result);
        c.grid.deinit(gpa);
        c.obstacle_query.deinit(gpa);
        c.pathq.deinit();
        c.query.deinit();
        c.* = undefined;
    }

    pub fn setObstacleAvoidanceParams(c: *Crowd, idx: usize, params: avoidance.Params) void {
        if (idx < max_obstacle_avoidance_params) c.obstacle_query_params[idx] = params;
    }

    fn agentIndex(c: *const Crowd, ag: *const Agent) usize {
        return (@intFromPtr(ag) - @intFromPtr(c.agents.ptr)) / @sizeOf(Agent);
    }

    fn filterOf(c: *const Crowd, ag: *const Agent) *const QueryFilter {
        return &c.filters[ag.params.query_filter_type];
    }

    /// 加一个角色（位置夹到网格上）；没有空位时 null
    pub fn addAgent(c: *Crowd, pos: V3, params: AgentParams) ?usize {
        const idx = for (c.agents, 0..) |a, i| {
            if (!a.active) break i;
        } else return null;
        const ag = &c.agents[idx];
        ag.params = params;
        // 网格上最近的位置
        var nearest = pos;
        var ref: PolyRef = 0;
        if (c.query.findNearestPoly(pos, c.agent_placement_half_extents, c.filterOf(ag))) |r| {
            if (r.ref != 0) nearest = r.pt;
            ref = r.ref;
        } else |_| {}
        ag.corridor.reset(ref, nearest);
        ag.boundary.reset();
        ag.partial = false;
        ag.topology_opt_time = 0;
        ag.target_replan_time = 0;
        ag.nneis = 0;
        ag.dvel = .{ 0, 0, 0 };
        ag.nvel = .{ 0, 0, 0 };
        ag.vel = .{ 0, 0, 0 };
        ag.npos = nearest;
        ag.desired_speed = 0;
        ag.state = if (ref != 0) .walking else .invalid;
        ag.target_state = .none;
        ag.active = true;
        return idx;
    }

    pub fn removeAgent(c: *Crowd, idx: usize) void {
        if (idx < c.agents.len) c.agents[idx].active = false;
    }

    fn requestMoveTargetReplan(c: *Crowd, idx: usize, ref: PolyRef, pos: V3) void {
        const ag = &c.agents[idx];
        ag.target_ref = ref;
        ag.target_pos = pos;
        ag.target_pathq_ref = path_queue.invalid;
        ag.target_replan = true;
        ag.target_state = if (ref != 0) .requesting else .failed;
    }

    /// 让角色去 pos（在多边形 ref 里）；下一次 update 处理
    pub fn requestMoveTarget(c: *Crowd, idx: usize, ref: PolyRef, pos: V3) bool {
        if (idx >= c.agents.len or ref == 0) return false;
        const ag = &c.agents[idx];
        ag.target_ref = ref;
        ag.target_pos = pos;
        ag.target_pathq_ref = path_queue.invalid;
        ag.target_replan = false;
        ag.target_state = .requesting;
        return true;
    }

    /// 让角色按速度 vel 走
    pub fn requestMoveVelocity(c: *Crowd, idx: usize, vel: V3) bool {
        if (idx >= c.agents.len) return false;
        const ag = &c.agents[idx];
        ag.target_ref = 0;
        ag.target_pos = vel;
        ag.target_pathq_ref = path_queue.invalid;
        ag.target_replan = false;
        ag.target_state = .velocity;
        return true;
    }

    pub fn resetMoveTarget(c: *Crowd, idx: usize) bool {
        if (idx >= c.agents.len) return false;
        const ag = &c.agents[idx];
        ag.target_ref = 0;
        ag.target_pos = .{ 0, 0, 0 };
        ag.dvel = .{ 0, 0, 0 };
        ag.target_pathq_ref = path_queue.invalid;
        ag.target_replan = false;
        ag.target_state = .none;
        return true;
    }

    /// 在用的角色
    pub fn activeAgents(c: *Crowd, out: []*Agent) usize {
        var n: usize = 0;
        for (c.agents) |*a| {
            if (!a.active) continue;
            if (n < out.len) {
                out[n] = a;
                n += 1;
            }
        }
        return n;
    }

    fn updateMoveRequest(c: *Crowd) void {
        const path_max_agents = 8;
        var queue: [path_max_agents]*Agent = undefined;
        var nqueue: usize = 0;
        // 发新请求
        for (c.agents) |*ag| {
            if (!ag.active or ag.state == .invalid) continue;
            if (ag.target_state == .none or ag.target_state == .velocity) continue;
            if (ag.target_state == .requesting) {
                const path = ag.corridor.path[0..ag.corridor.npath];
                std.debug.assert(path.len > 0);
                const max_res = 32;
                var req_pos: V3 = undefined;
                var req_path: [max_res]PolyRef = undefined;
                var req_path_count: usize = 0;
                // 朝目标快速搜几步
                const max_iter = 20;
                // 参数无效时分片状态是 failure，下面 finalize 拿到错误、当作找不到路
                _ = c.query.initSlicedFindPath(path[0], ag.target_ref, ag.npos, ag.target_pos, c.filterOf(ag), 0) catch {};
                _ = c.query.updateSlicedFindPath(max_iter);
                // 重新规划时尽量沿用现有的路径；目标变了时朝新目标走
                const res = if (ag.target_replan) c.query.finalizeSlicedFindPathPartial(path, &req_path) else c.query.finalizeSlicedFindPath(&req_path);
                if (res) |r| {
                    req_path_count = r.count;
                    if (req_path_count > 0) {
                        if (req_path[req_path_count - 1] != ag.target_ref) {
                            // 只走到一部分：目标夹到最后一个多边形里
                            if (c.query.closestPointOnPoly(req_path[req_path_count - 1], ag.target_pos)) |cp| req_pos = cp.pt else |_| req_path_count = 0;
                        } else {
                            req_pos = ag.target_pos;
                        }
                    }
                } else |_| req_path_count = 0;
                if (req_path_count == 0) {
                    // 找不到路：从当前位置开始
                    req_pos = ag.npos;
                    req_path[0] = path[0];
                    req_path_count = 1;
                }
                ag.corridor.setCorridor(req_pos, req_path[0..req_path_count]);
                ag.boundary.reset();
                ag.partial = false;
                if (req_path[req_path_count - 1] == ag.target_ref) {
                    ag.target_state = .valid;
                    ag.target_replan_time = 0.0;
                } else {
                    // 路更长或可能走不到：完整寻路
                    ag.target_state = .waiting_for_queue;
                }
            }
            if (ag.target_state == .waiting_for_queue) nqueue = addToQueue("target_replan_time", ag, &queue, nqueue);
        }
        for (queue[0..nqueue]) |ag| {
            ag.target_pathq_ref = c.pathq.request(ag.corridor.lastPoly(), ag.target_ref, ag.corridor.target, ag.target_pos, c.filterOf(ag));
            if (ag.target_pathq_ref != path_queue.invalid) ag.target_state = .waiting_for_path;
        }
        // 推进寻路队列
        c.pathq.update(max_iters_per_update);
        // 处理结果
        for (c.agents) |*ag| {
            if (!ag.active) continue;
            if (ag.target_state != .waiting_for_path) continue;
            switch (c.pathq.requestStatus(ag.target_pathq_ref)) {
                .failure => {
                    // 寻路失败：目标还有效就重试
                    ag.target_pathq_ref = path_queue.invalid;
                    ag.target_state = if (ag.target_ref != 0) .requesting else .failed;
                    ag.target_replan_time = 0.0;
                },
                .success => {
                    const path = ag.corridor.path[0..ag.corridor.npath];
                    std.debug.assert(path.len > 0);
                    var target_pos = ag.target_pos;
                    const res = c.path_result;
                    var valid = true;
                    var nres: usize = 0;
                    if (c.pathq.pathResult(ag.target_pathq_ref, res)) |r| {
                        nres = r.count;
                        if (nres == 0) valid = false;
                        ag.partial = r.detail.partial_result;
                    } else {
                        valid = false;
                        ag.partial = false;
                    }
                    // 角色可能在请求期间走动了，走廊变了；假定走廊的末尾还是发请求的位置
                    if (valid and path[path.len - 1] != res[0]) valid = false;
                    if (valid) {
                        // 旧走廊放在前面
                        if (path.len > 1) {
                            if ((path.len - 1) + nres > res.len) nres = res.len - (path.len - 1);
                            @memmove(res[path.len - 1 ..][0..nres], res[0..nres]);
                            @memcpy(res[0 .. path.len - 1], path[0 .. path.len - 1]);
                            nres += path.len - 1;
                            // 去掉来回的
                            var j: isize = 0;
                            while (j < nres) : (j += 1) {
                                if (j - 1 >= 0 and j + 1 < nres) {
                                    const ju: usize = @intCast(j);
                                    if (res[ju - 1] == res[ju + 1]) {
                                        @memmove(res[ju - 1 .. nres - 2], res[ju + 1 .. nres]);
                                        nres -= 2;
                                        j -= 2;
                                    }
                                }
                            }
                        }
                        // 只走到一部分：目标夹到最后一个多边形里
                        if (res[nres - 1] != ag.target_ref) {
                            if (c.query.closestPointOnPoly(res[nres - 1], target_pos)) |cp| target_pos = cp.pt else |_| valid = false;
                        }
                    }
                    if (valid) {
                        ag.corridor.setCorridor(target_pos, res[0..nres]);
                        ag.boundary.reset();
                        ag.target_state = .valid;
                    } else {
                        ag.target_state = .failed;
                    }
                    ag.target_replan_time = 0.0;
                },
                else => {},
            }
        }
    }

    fn updateTopologyOptimization(c: *Crowd, agents: []*Agent, dt: Real) void {
        if (agents.len == 0) return;
        const opt_time_thr = 0.5; // 秒
        const opt_max_agents = 1;
        var queue: [opt_max_agents]*Agent = undefined;
        var nqueue: usize = 0;
        for (agents) |ag| {
            if (ag.state != .walking) continue;
            if (ag.target_state == .none or ag.target_state == .velocity) continue;
            if (!ag.params.update_flags.optimize_topo) continue;
            ag.topology_opt_time += dt;
            if (ag.topology_opt_time >= opt_time_thr) nqueue = addToQueue("topology_opt_time", ag, &queue, nqueue);
        }
        for (queue[0..nqueue]) |ag| {
            _ = ag.corridor.optimizePathTopology(&c.query, c.filterOf(ag));
            ag.topology_opt_time = 0;
        }
    }

    fn checkPathValidity(c: *Crowd, agents: []*Agent, dt: Real) void {
        const check_lookahead = 10;
        const target_replan_delay = 1.0; // 秒
        for (agents) |ag| {
            if (ag.state != .walking) continue;
            ag.target_replan_time += dt;
            var replan = false;
            // 先看当前位置还有效吗
            const idx = c.agentIndex(ag);
            var agent_pos = ag.npos;
            var agent_ref = ag.corridor.firstPoly();
            if (!c.query.isValidPolyRef(agent_ref, c.filterOf(ag))) {
                // 无效了：重新找位置
                agent_ref = 0;
                if (c.query.findNearestPoly(ag.npos, c.agent_placement_half_extents, c.filterOf(ag))) |r| {
                    agent_ref = r.ref;
                    if (r.ref != 0) agent_pos = r.pt;
                } else |_| {}
                if (agent_ref == 0) {
                    // 网格上找不到：角色无效
                    ag.corridor.reset(0, agent_pos);
                    ag.partial = false;
                    ag.boundary.reset();
                    ag.state = .invalid;
                    continue;
                }
                // 保证第一个多边形有效，其余有效的留着，重新规划时调整得更好
                ag.corridor.fixPathStart(agent_ref, agent_pos);
                ag.boundary.reset();
                ag.npos = agent_pos;
                replan = true;
            }
            // 没有目标或按速度走：不用找回目标、不用重新规划
            if (ag.target_state == .none or ag.target_state == .velocity) continue;
            // 找回目标位置
            if (ag.target_state != .failed) {
                if (!c.query.isValidPolyRef(ag.target_ref, c.filterOf(ag))) {
                    ag.target_ref = 0;
                    if (c.query.findNearestPoly(ag.target_pos, c.agent_placement_half_extents, c.filterOf(ag))) |r| {
                        ag.target_ref = r.ref;
                        if (r.ref != 0) ag.target_pos = r.pt;
                    } else |_| {}
                    replan = true;
                }
                if (ag.target_ref == 0) {
                    // 找不回来：放弃这个目标
                    ag.corridor.reset(agent_ref, agent_pos);
                    ag.partial = false;
                    ag.target_state = .none;
                }
            }
            // 附近的走廊无效了
            if (!ag.corridor.isValid(check_lookahead, &c.query, c.filterOf(ag))) replan = true;
            // 快走到走廊尽头、尽头又不是要去的地方
            if (ag.target_state == .valid) {
                if (ag.target_replan_time > target_replan_delay and ag.corridor.npath < check_lookahead and ag.corridor.lastPoly() != ag.target_ref) replan = true;
            }
            if (replan and ag.target_state != .none) c.requestMoveTargetReplan(idx, ag.target_ref, ag.target_pos);
        }
    }

    fn neighbours(c: *Crowd, pos: V3, height: Real, range: Real, skip: *const Agent, result: []Neighbour, agents: []*Agent) usize {
        var n: usize = 0;
        const max_neis = 32;
        var ids: [max_neis]u16 = undefined;
        const nids = c.grid.queryItems(pos[0] - range, pos[2] - range, pos[0] + range, pos[2] + range, &ids);
        for (ids[0..nids]) |id| {
            const ag = agents[id];
            if (ag == skip) continue;
            // 高度上重叠吗
            var diff = common.vsub(pos, ag.npos);
            if (@abs(diff[1]) >= (height + ag.params.height) / 2.0) continue;
            diff[1] = 0;
            const dist_sqr = common.vlenSqr(diff);
            if (dist_sqr > range * range) continue;
            n = addNeighbour(id, dist_sqr, result, n);
        }
        return n;
    }

    /// 推进 dt 秒（上游 update）
    pub fn update(c: *Crowd, dt: Real, debug: ?*DebugInfo) void {
        c.velocity_sample_count = 0;
        const debug_idx: ?usize = if (debug) |d| d.idx else null;
        const agents = c.active_agents[0..c.activeAgents(c.active_agents)];

        // 路径还有效吗
        c.checkPathValidity(agents, dt);
        // 寻路请求
        c.updateMoveRequest();
        // 优化走廊
        c.updateTopologyOptimization(agents, dt);

        // 角色放进邻近格
        c.grid.clear();
        for (agents, 0..) |ag, i| {
            const p = ag.npos;
            const r = ag.params.radius;
            c.grid.addItem(@intCast(i), p[0] - r, p[2] - r, p[0] + r, p[2] + r);
        }

        // 附近的墙和角色
        for (agents) |ag| {
            if (ag.state != .walking) continue;
            // 走出一段距离或失效时更新附近的墙
            const update_thr = ag.params.collision_query_range * 0.25;
            if (common.vdist2DSqr(ag.npos, ag.boundary.center) > update_thr * update_thr or !ag.boundary.isValid(&c.query, c.filterOf(ag))) {
                ag.boundary.update(ag.corridor.firstPoly(), ag.npos, ag.params.collision_query_range, &c.query, c.filterOf(ag));
            }
            ag.nneis = c.neighbours(ag.npos, ag.params.height, ag.params.collision_query_range, ag, &ag.neis, agents);
            for (ag.neis[0..ag.nneis]) |*nei| nei.idx = c.agentIndex(agents[nei.idx]);
        }

        // 下一个拐点
        for (agents, 0..) |ag, i| {
            if (ag.state != .walking) continue;
            if (ag.target_state == .none or ag.target_state == .velocity) continue;
            ag.ncorners = ag.corridor.findCorners(.{ .verts = &ag.corner_verts, .flags = &ag.corner_flags, .polys = &ag.corner_polys }, &c.query);
            // 下下个拐点直接看得见时抄近路
            if (ag.params.update_flags.optimize_vis and ag.ncorners > 0) {
                const target = ag.corner_verts[@min(1, ag.ncorners - 1)];
                ag.corridor.optimizePathVisibility(target, ag.params.path_optimization_range, &c.query, c.filterOf(ag));
                if (debug_idx == i) {
                    debug.?.opt_start = ag.corridor.pos;
                    debug.?.opt_end = target;
                }
            } else if (debug_idx == i) {
                debug.?.opt_start = .{ 0, 0, 0 };
                debug.?.opt_end = .{ 0, 0, 0 };
            }
        }

        // 触发离网连接（要用拐点）
        for (agents) |ag| {
            if (ag.state != .walking) continue;
            if (ag.target_state == .none or ag.target_state == .velocity) continue;
            const trigger_radius = ag.params.radius * 2.25;
            if (!overOffmeshConnection(ag, trigger_radius)) continue;
            const anim = &c.agent_anims[c.agentIndex(ag)];
            var refs: [2]PolyRef = undefined;
            // 走廊推进到离网连接之后（不成功时靠路径检查重新规划）
            if (ag.corridor.moveOverOffmeshConnection(ag.corner_polys[ag.ncorners - 1], &refs, &c.query)) |ends| {
                anim.start_pos = ends[0];
                anim.end_pos = ends[1];
                anim.init_pos = ag.npos;
                anim.poly_ref = refs[1];
                anim.active = true;
                anim.t = 0.0;
                anim.tmax = (common.vdist2D(anim.start_pos, anim.end_pos) / ag.params.max_speed) * 0.5;
                ag.state = .offmesh;
                ag.ncorners = 0;
                ag.nneis = 0;
            }
        }

        // 转向
        for (agents) |ag| {
            if (ag.state != .walking) continue;
            if (ag.target_state == .none) continue;
            var dvel: V3 = .{ 0, 0, 0 };
            if (ag.target_state == .velocity) {
                dvel = ag.target_pos;
                ag.desired_speed = common.vlen(ag.target_pos);
            } else {
                dvel = if (ag.params.update_flags.anticipate_turns) calcSmoothSteerDirection(ag) else calcStraightSteerDirection(ag);
                // 快到终点时减速
                const slow_down_radius = ag.params.radius * 2;
                const speed_scale = distanceToGoal(ag, slow_down_radius) / slow_down_radius;
                ag.desired_speed = ag.params.max_speed;
                dvel = common.vscale(dvel, ag.desired_speed * speed_scale);
            }
            // 分离
            if (ag.params.update_flags.separation) {
                const separation_dist = ag.params.collision_query_range;
                const inv_separation_dist = 1.0 / separation_dist;
                const separation_weight = ag.params.separation_weight;
                var w: Real = 0;
                var disp: V3 = .{ 0, 0, 0 };
                for (ag.neis[0..ag.nneis]) |nb| {
                    const nei = &c.agents[nb.idx];
                    var diff = common.vsub(ag.npos, nei.npos);
                    diff[1] = 0;
                    const dist_sqr = common.vlenSqr(diff);
                    if (dist_sqr < 0.00001) continue;
                    if (dist_sqr > separation_dist * separation_dist) continue;
                    const dist = @sqrt(dist_sqr);
                    const x = dist * inv_separation_dist;
                    const weight = separation_weight * (1.0 - x * x);
                    disp = common.vmad(disp, diff, weight / dist);
                    w += 1.0;
                }
                if (w > 0.0001) {
                    dvel = common.vmad(dvel, disp, 1.0 / w);
                    // 不超过期望速度
                    const speed_sqr = common.vlenSqr(dvel);
                    const desired_sqr = ag.desired_speed * ag.desired_speed;
                    if (speed_sqr > desired_sqr) dvel = common.vscale(dvel, desired_sqr / speed_sqr);
                }
            }
            ag.dvel = dvel;
        }

        // 避让
        for (agents, 0..) |ag, i| {
            if (ag.state != .walking) continue;
            if (!ag.params.update_flags.obstacle_avoidance) {
                ag.nvel = ag.dvel;
                continue;
            }
            const oq = &c.obstacle_query;
            oq.reset();
            // 邻居当圆
            for (ag.neis[0..ag.nneis]) |nb| {
                const nei = &c.agents[nb.idx];
                oq.addCircle(nei.npos, nei.params.radius, nei.vel, nei.dvel);
            }
            // 附近的墙当线段（背着的不要）
            for (ag.boundary.segs[0..ag.boundary.nsegs]) |seg| {
                if (common.triArea2D(ag.npos, seg.s[0], seg.s[1]) < 0.0) continue;
                oq.addSegment(seg.s[0], seg.s[1]);
            }
            const vod: ?*avoidance.DebugData = if (debug_idx == i) debug.?.vod else null;
            const params = &c.obstacle_query_params[ag.params.obstacle_avoidance_type];
            const r = oq.sampleVelocityAdaptive(ag.npos, ag.params.radius, ag.desired_speed, ag.vel, ag.dvel, params, vod);
            ag.nvel = r.nvel;
            c.velocity_sample_count += r.samples;
        }

        // 积分
        for (agents) |ag| {
            if (ag.state == .walking) integrate(ag, dt);
        }

        // 解相互穿透
        const collision_resolve_factor = 0.7;
        for (0..4) |_| {
            for (agents) |ag| {
                const idx0 = c.agentIndex(ag);
                if (ag.state != .walking) continue;
                ag.disp = .{ 0, 0, 0 };
                var w: Real = 0;
                for (ag.neis[0..ag.nneis]) |nb| {
                    const nei = &c.agents[nb.idx];
                    const idx1 = c.agentIndex(nei);
                    var diff = common.vsub(ag.npos, nei.npos);
                    diff[1] = 0;
                    var dist = common.vlenSqr(diff);
                    const rr = ag.params.radius + nei.params.radius;
                    if (dist > rr * rr) continue;
                    dist = @sqrt(dist);
                    var pen = rr - dist;
                    if (dist < 0.0001) {
                        // 叠在一起：两边往不同方向分开
                        diff = if (idx0 > idx1) .{ -ag.dvel[2], 0, ag.dvel[0] } else .{ ag.dvel[2], 0, -ag.dvel[0] };
                        pen = 0.01;
                    } else {
                        pen = (1.0 / dist) * (pen * 0.5) * collision_resolve_factor;
                    }
                    ag.disp = common.vmad(ag.disp, diff, pen);
                    w += 1.0;
                }
                if (w > 0.0001) {
                    const iw = 1.0 / w;
                    ag.disp = common.vscale(ag.disp, iw);
                }
            }
            for (agents) |ag| {
                if (ag.state == .walking) ag.npos = common.vadd(ag.npos, ag.disp);
            }
        }

        for (agents) |ag| {
            if (ag.state != .walking) continue;
            // 沿网格表面移动，拿回夹好的位置
            _ = ag.corridor.movePosition(ag.npos, &c.query, c.filterOf(ag));
            ag.npos = ag.corridor.pos;
            // 不走路径时走廊只留一个多边形
            if (ag.target_state == .none or ag.target_state == .velocity) {
                ag.corridor.reset(ag.corridor.firstPoly(), ag.npos);
                ag.partial = false;
            }
        }

        // 走离网连接的角色
        for (agents) |ag| {
            const anim = &c.agent_anims[c.agentIndex(ag)];
            if (!anim.active) continue;
            anim.t += dt;
            if (anim.t > anim.tmax) {
                // 走完了
                anim.active = false;
                ag.state = .walking;
                continue;
            }
            const ta = anim.tmax * 0.15;
            const tb = anim.tmax;
            if (anim.t < ta) {
                ag.npos = common.vlerp(anim.init_pos, anim.start_pos, tween(anim.t, 0.0, ta));
            } else {
                ag.npos = common.vlerp(anim.start_pos, anim.end_pos, tween(anim.t, ta, tb));
            }
            ag.vel = .{ 0, 0, 0 };
            ag.dvel = .{ 0, 0, 0 };
        }
    }
};
