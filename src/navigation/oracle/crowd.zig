//! DetourCrowd 的对照（C++ 版是 oracle.cpp 的 rcd_oa_* / rcd_crowd_*）：
//! - 避让采样：随机的圆和墙段，网格采样和自适应采样的结果、采样数逐位比（方向数取奇数：偶数时上游有写错位置的问题，
//!   Zig 版修了，结果本来就不同）；
//! - 群体：三个演示网格上（带离网连接）放一群参数、开关各不相同的角色，去随机目标 / 按速度走 / 走离网连接，
//!   中途换目标、去掉和加回角色、取消目标；每一帧后每个角色的状态（位置、各种速度、走廊、拐点、邻居、
//!   附近的墙、请求状态……）逐位比。
const std = @import("std");
const nav = @import("navigation");
const c = @import("common.zig");
const detour = @import("detour.zig");
const dt = nav.detour;
const dc = nav.crowd;
const testing = std.testing;
const V3 = dt.V3;
const n = c.n;
const same = c.same;
const sameValue = c.sameValue;
const sameV3 = detour.sameV3;

// ─── C 接口（和 oracle.cpp 的 rcd_oa_* / rcd_crowd_* 一一对应） ───

pub const COa = opaque {};
pub const CCrowd = opaque {};

pub const COaParams = extern struct {
    vel_bias: f32,
    weight_des_vel: f32,
    weight_cur_vel: f32,
    weight_side: f32,
    weight_toi: f32,
    horiz_time: f32,
    grid_size: u8,
    adaptive_divs: u8,
    adaptive_rings: u8,
    adaptive_depth: u8,

    fn of(p: dc.ObstacleAvoidanceParams) COaParams {
        return .{ .vel_bias = p.vel_bias, .weight_des_vel = p.weight_des_vel, .weight_cur_vel = p.weight_cur_vel, .weight_side = p.weight_side, .weight_toi = p.weight_toi, .horiz_time = p.horiz_time, .grid_size = p.grid_size, .adaptive_divs = p.adaptive_divs, .adaptive_rings = p.adaptive_rings, .adaptive_depth = p.adaptive_depth };
    }
};

pub const CAgentParams = extern struct {
    radius: f32,
    height: f32,
    max_acceleration: f32,
    max_speed: f32,
    collision_query_range: f32,
    path_optimization_range: f32,
    separation_weight: f32,
    update_flags: u8,
    obstacle_avoidance_type: u8,
    query_filter_type: u8,
    user_data: ?*anyopaque = null,

    pub fn of(p: dc.AgentParams) CAgentParams {
        return .{ .radius = p.radius, .height = p.height, .max_acceleration = p.max_acceleration, .max_speed = p.max_speed, .collision_query_range = p.collision_query_range, .path_optimization_range = p.path_optimization_range, .separation_weight = p.separation_weight, .update_flags = @bitCast(p.update_flags), .obstacle_avoidance_type = p.obstacle_avoidance_type, .query_filter_type = p.query_filter_type };
    }
};

pub const CAgentView = extern struct {
    active: c_int,
    state: c_int,
    partial: c_int,
    target_state: c_int,
    npath: c_int,
    ncorners: c_int,
    nneis: c_int,
    nsegs: c_int,
    npos: V3,
    vel: V3,
    dvel: V3,
    nvel: V3,
    desired_speed: f32,
    topology_opt_time: f32,
    target_replan_time: f32,
    corridor_pos: V3,
    corridor_target: V3,
    target_pos: V3,
    target_ref: u32,
    corner_verts: [dc.max_corners]V3,
    corner_flags: [dc.max_corners]u8,
    corner_polys: [dc.max_corners]u32,
    nei_idx: [dc.max_neighbours]c_int,
    nei_dist: [dc.max_neighbours]f32,
    segs: [8][2]V3,
    boundary_center: V3,
    path: [*]const u32,
};

pub extern fn rcd_oa_new(max_circles: c_int, max_segments: c_int) ?*COa;
pub extern fn rcd_oa_free(q: *COa) void;
pub extern fn rcd_oa_reset(q: *COa) void;
pub extern fn rcd_oa_add_circle(q: *COa, pos: *const V3, rad: f32, vel: *const V3, dvel: *const V3) void;
pub extern fn rcd_oa_add_segment(q: *COa, p: *const V3, r: *const V3) void;
pub extern fn rcd_oa_sample(q: *COa, adaptive: c_int, pos: *const V3, rad: f32, vmax: f32, vel: *const V3, dvel: *const V3, nvel: *V3, params: *const COaParams) c_int;
pub extern fn rcd_crowd_new(max_agents: c_int, max_agent_radius: f32, nav: *detour.CNav) ?*CCrowd;
pub extern fn rcd_crowd_free(cr: *CCrowd) void;
pub extern fn rcd_crowd_set_oa_params(cr: *CCrowd, idx: c_int, p: *const COaParams) void;
pub extern fn rcd_crowd_add(cr: *CCrowd, pos: *const V3, p: *const CAgentParams) c_int;
pub extern fn rcd_crowd_remove(cr: *CCrowd, idx: c_int) void;
pub extern fn rcd_crowd_request_target(cr: *CCrowd, idx: c_int, ref: u32, pos: *const V3) c_int;
pub extern fn rcd_crowd_request_velocity(cr: *CCrowd, idx: c_int, vel: *const V3) c_int;
pub extern fn rcd_crowd_reset_target(cr: *CCrowd, idx: c_int) c_int;
pub extern fn rcd_crowd_update(cr: *CCrowd, dt: f32) void;
pub extern fn rcd_crowd_sample_count(cr: *const CCrowd) c_int;
pub extern fn rcd_crowd_agent(cr: *CCrowd, idx: c_int, out: *CAgentView) void;

// ─── 避让采样 ───

fn randRange(rng: *detour.Lcg, lo: f32, hi: f32) f32 {
    return lo + (hi - lo) * rng.next();
}

fn randV2(rng: *detour.Lcg, r: f32) V3 {
    return .{ randRange(rng, -r, r), 0, randRange(rng, -r, r) };
}

test "避让采样：网格采样和自适应采样和 C++ 版逐位一致" {
    const gpa = testing.allocator;
    const cq = rcd_oa_new(6, 8).?;
    defer rcd_oa_free(cq);
    var zq = try dc.ObstacleAvoidanceQuery.init(gpa, 6, 8);
    defer zq.deinit(gpa);
    var rng: detour.Lcg = .{ .state = 4242 };
    for (0..300) |iter| {
        rcd_oa_reset(cq);
        zq.reset();
        const ncircles = @as(usize, @intFromFloat(rng.next() * 7));
        for (0..ncircles) |_| {
            const p = randV2(&rng, 3);
            const rad = randRange(&rng, 0.2, 0.8);
            const vel = randV2(&rng, 2);
            const dvel = randV2(&rng, 2);
            rcd_oa_add_circle(cq, &p, rad, &vel, &dvel);
            zq.addCircle(p, rad, vel, dvel);
        }
        const nsegs = @as(usize, @intFromFloat(rng.next() * 9));
        for (0..nsegs) |_| {
            const p = randV2(&rng, 3);
            const q = randV2(&rng, 3);
            rcd_oa_add_segment(cq, &p, &q);
            zq.addSegment(p, q);
        }
        const pos: V3 = .{ 0, 0, 0 };
        const rad = randRange(&rng, 0.3, 0.6);
        const vmax = randRange(&rng, 1, 4);
        const vel = randV2(&rng, vmax * 0.7);
        const dvel = randV2(&rng, vmax * 0.7);
        // 方向数取奇数（3～15）
        const params: dc.ObstacleAvoidanceParams = .{
            .vel_bias = randRange(&rng, 0.2, 0.6),
            .weight_des_vel = 2.0,
            .weight_cur_vel = randRange(&rng, 0.5, 1),
            .weight_side = 0.75,
            .weight_toi = 2.5,
            .horiz_time = 2.5,
            .grid_size = 9 + @as(u8, @intFromFloat(rng.next() * 30)),
            .adaptive_divs = 3 + 2 * @as(u8, @intFromFloat(rng.next() * 7)),
            .adaptive_rings = 1 + @as(u8, @intFromFloat(rng.next() * 4)),
            .adaptive_depth = 1 + @as(u8, @intFromFloat(rng.next() * 5)),
        };
        const cp = COaParams.of(params);
        for ([_]bool{ false, true }) |adaptive| {
            var cvel: V3 = undefined;
            const cn = rcd_oa_sample(cq, @intFromBool(adaptive), &pos, rad, vmax, &vel, &dvel, &cvel, &cp);
            const z = if (adaptive) zq.sampleVelocityAdaptive(pos, rad, vmax, vel, dvel, &params, null) else zq.sampleVelocityGrid(pos, rad, vmax, vel, dvel, &params, null);
            sameV3("采样的速度", z.nvel, cvel) catch |err| {
                std.debug.print("第 {d} 次（{s}）\n", .{ iter, if (adaptive) "自适应" else "网格" });
                return err;
            };
            try sameValue("采样数", z.samples, n(cn));
        }
    }
}

// ─── 群体 ───

const max_agents = 24;

fn sameAgent(cr: *CCrowd, zc: *const dc.Crowd, idx: usize) !void {
    var v: CAgentView = undefined;
    rcd_crowd_agent(cr, @intCast(idx), &v);
    const a = &zc.agents[idx];
    try sameValue("active", a.active, v.active != 0);
    if (!a.active) return;
    try sameValue("state", @as(usize, @intFromEnum(a.state)), n(v.state));
    try sameValue("target_state", @as(usize, @intFromEnum(a.target_state)), n(v.target_state));
    try sameValue("partial", a.partial, v.partial != 0);
    try sameV3("npos", a.npos, v.npos);
    try sameV3("vel", a.vel, v.vel);
    try sameV3("dvel", a.dvel, v.dvel);
    try sameV3("nvel", a.nvel, v.nvel);
    try sameValue("desired_speed", a.desired_speed, v.desired_speed);
    try sameValue("topology_opt_time", a.topology_opt_time, v.topology_opt_time);
    try sameValue("target_replan_time", a.target_replan_time, v.target_replan_time);
    try sameValue("target_ref", a.target_ref, v.target_ref);
    try sameV3("target_pos", a.target_pos, v.target_pos);
    try sameV3("corridor.pos", a.corridor.pos, v.corridor_pos);
    try sameV3("corridor.target", a.corridor.target, v.corridor_target);
    try same(u32, "corridor.path", a.corridor.path[0..a.corridor.npath], v.path[0..n(v.npath)]);
    try sameValue("ncorners", a.ncorners, n(v.ncorners));
    try same(V3, "corner_verts", a.corner_verts[0..a.ncorners], v.corner_verts[0..a.ncorners]);
    try same(u8, "corner_flags", a.corner_flags[0..a.ncorners], v.corner_flags[0..a.ncorners]);
    try same(u32, "corner_polys", a.corner_polys[0..a.ncorners], v.corner_polys[0..a.ncorners]);
    try sameValue("nneis", a.nneis, n(v.nneis));
    for (a.neis[0..a.nneis], 0..) |nb, i| {
        try sameValue("nei.idx", nb.idx, n(v.nei_idx[i]));
        try sameValue("nei.dist", nb.dist, v.nei_dist[i]);
    }
    try sameV3("boundary.center", a.boundary.center, v.boundary_center);
    try sameValue("boundary.nsegs", a.boundary.nsegs, n(v.nsegs));
    for (a.boundary.segs[0..a.boundary.nsegs], 0..) |s, i| try same(V3, "boundary.seg", &s.s, &v.segs[i]);
}

/// 两边的群体和取随机点的查询（随机点两边已经逐位一致，用 Zig 版的就行）
const Sim = struct {
    cr: *CCrowd,
    zc: dc.Crowd,
    zq: dt.Query,
    rng: detour.Lcg = .{ .state = 777 },
    filter: dt.QueryFilter = .{},

    fn randomPoint(s: *Sim) !dt.RandomPoint {
        return s.zq.findRandomPoint(&s.filter, &s.rng);
    }

    fn add(s: *Sim, pos: V3, p: dc.AgentParams) !usize {
        const cp = CAgentParams.of(p);
        const ci = rcd_crowd_add(s.cr, &pos, &cp);
        const zi = s.zc.addAgent(pos, p);
        try sameValue("加角色的序号", zi, if (ci < 0) null else @as(?usize, n(ci)));
        return zi.?;
    }

    fn target(s: *Sim, idx: usize, ref: dt.PolyRef, pos: V3) !void {
        try sameValue("请求目标", s.zc.requestMoveTarget(idx, ref, pos), rcd_crowd_request_target(s.cr, @intCast(idx), ref, &pos) != 0);
    }

    fn randomTarget(s: *Sim, idx: usize) !void {
        const t = try s.randomPoint();
        try s.target(idx, t.ref, t.pt);
    }

    fn velocity(s: *Sim, idx: usize, vel: V3) !void {
        try sameValue("请求速度", s.zc.requestMoveVelocity(idx, vel), rcd_crowd_request_velocity(s.cr, @intCast(idx), &vel) != 0);
    }

    fn remove(s: *Sim, idx: usize) void {
        rcd_crowd_remove(s.cr, @intCast(idx));
        s.zc.removeAgent(idx);
    }

    fn update(s: *Sim, step_dt: f32) !void {
        rcd_crowd_update(s.cr, step_dt);
        s.zc.update(step_dt, null);
        try sameValue("采样数", s.zc.velocity_sample_count, n(rcd_crowd_sample_count(s.cr)));
        for (0..max_agents) |i| sameAgent(s.cr, &s.zc, i) catch |err| {
            std.debug.print("角色 {d}\n", .{i});
            return err;
        };
    }
};

/// 第 i 个角色的参数：半径、速度、开关、避让档位轮着变
pub fn agentParams(i: usize) dc.AgentParams {
    const fi: f32 = @floatFromInt(i % 3);
    const radius = c.agent_radius * (0.8 + 0.2 * fi);
    const flags: dc.UpdateFlags = switch (i % 4) {
        0 => .{ .anticipate_turns = true, .obstacle_avoidance = true, .separation = true, .optimize_vis = true, .optimize_topo = true },
        1 => .{ .anticipate_turns = true, .optimize_vis = true, .optimize_topo = true },
        2 => .{ .obstacle_avoidance = true, .separation = true },
        else => .{ .anticipate_turns = true, .obstacle_avoidance = true, .optimize_topo = true },
    };
    return .{
        .radius = radius,
        .height = c.agent_height,
        .max_acceleration = 8,
        .max_speed = 3 + 0.5 * fi,
        .collision_query_range = radius * 12,
        .path_optimization_range = radius * 30,
        .separation_weight = 2,
        .update_flags = flags,
        .obstacle_avoidance_type = @intCast(i % 2),
    };
}

test "群体：一群角色在三个演示网格上走的每一帧和 C++ 版逐位一致" {
    const gpa = testing.allocator;
    var offmesh_frames: usize = 0;
    for (c.meshes) |entry| {
        var m = try c.loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        var off = try detour.OffMesh.pick(gpa, &m);
        defer off.deinit(gpa);
        var pair = try detour.buildPair(gpa, &m, &off);
        defer pair.deinit(gpa);
        const max_radius = c.agent_radius * 1.2;
        var sim: Sim = .{
            .cr = rcd_crowd_new(max_agents, max_radius, pair.cnav).?,
            .zc = try dc.Crowd.init(gpa, max_agents, max_radius, &pair.znav),
            .zq = try dt.Query.init(gpa, &pair.znav, 2048),
        };
        defer {
            rcd_crowd_free(sim.cr);
            sim.zc.deinit();
            sim.zq.deinit();
        }
        // 第 1 档避让：粗一些
        const low: dc.ObstacleAvoidanceParams = .{ .vel_bias = 0.5, .weight_des_vel = 2.0, .weight_cur_vel = 0.75, .weight_side = 0.75, .weight_toi = 2.5, .horiz_time = 2.5, .grid_size = 33, .adaptive_divs = 5, .adaptive_rings = 2, .adaptive_depth = 1 };
        sim.zc.setObstacleAvoidanceParams(1, low);
        rcd_crowd_set_oa_params(sim.cr, 1, &COaParams.of(low));

        // 离网连接的起点放几个角色、目标在另一头（保证有人走离网连接）
        const ext: V3 = .{ 1, 2, 1 };
        var i: usize = 0;
        for (0..off.rad.items.len) |k| {
            const sp: V3 = off.verts.items[k * 6 ..][0..3].*;
            const ep: V3 = off.verts.items[k * 6 + 3 ..][0..3].*;
            const e = sim.zq.findNearestPoly(ep, ext, &sim.filter) catch continue;
            if (e.ref == 0) continue;
            const idx = try sim.add(sp, agentParams(i));
            try sim.target(idx, e.ref, e.pt);
            i += 1;
        }
        // 其余的去随机目标；每 5 个里一个按速度走
        while (i < 18) : (i += 1) {
            const p = try sim.randomPoint();
            const idx = try sim.add(p.pt, agentParams(i));
            if (i % 5 == 4) try sim.velocity(idx, randV2(&sim.rng, 2)) else try sim.randomTarget(idx);
        }

        const step_dt: f32 = 1.0 / 30.0;
        for (0..600) |step| {
            // 每 100 帧三分之一的角色换目标
            if (step % 100 == 50) {
                for (0..18) |k| {
                    if ((k + step / 100) % 3 == 0 and sim.zc.agents[k].active) try sim.randomTarget(k);
                }
            }
            if (step == 250) sim.remove(3);
            if (step == 300) try sim.randomTarget(try sim.add((try sim.randomPoint()).pt, agentParams(3)));
            if (step == 400) try sameValue("取消目标", sim.zc.resetMoveTarget(5), rcd_crowd_reset_target(sim.cr, 5) != 0);
            sim.update(step_dt) catch |err| {
                std.debug.print("{s}：第 {d} 帧不一致\n", .{ entry.name, step });
                return err;
            };
            for (sim.zc.agents) |*a| {
                if (a.active and a.state == .offmesh) offmesh_frames += 1;
            }
        }
    }
    // 确实有人走了离网连接
    try testing.expect(offmesh_frames > 0);
}
