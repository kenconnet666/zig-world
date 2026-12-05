//! 局部避让（RVO 式的速度采样）：周围的角色当圆、墙段当线段，在期望速度附近采样候选速度，按偏离期望 / 当前速度、
//! 选边偏好、碰撞时间的加权惩罚挑最小的（上游 dtObstacleAvoidanceQuery，网格采样和自适应采样两种）。
//! 移植自 recastnavigation 9f4ce64 DetourCrowd/Include/DetourObstacleAvoidance.h、Source/DetourObstacleAvoidance.cpp（zlib）。
//!
//! 修了上游的问题：自适应采样的方向数是偶数时，最后一个点写到了下一个位置（中间留了个没初始化的点），这里写在当前位置。
const std = @import("std");
const common = @import("../detour/common.zig");
const Allocator = std.mem.Allocator;
const math = @import("core").math;
const Vec3d = math.Vec3d;
const flt_max = common.flt_max;

pub const max_pattern_divs = 32;
pub const max_pattern_rings = 4;

pub const ObstacleCircle = struct {
    p: Vec3d,
    vel: Vec3d,
    dvel: Vec3d,
    rad: f64,
    /// 选边用：指向障碍的方向和它的法线
    dp: Vec3d = .{ 0, 0, 0 },
    np: Vec3d = .{ 0, 0, 0 },
};

pub const ObstacleSegment = struct {
    p: Vec3d,
    q: Vec3d,
    /// 角色几乎贴着这段墙
    touch: bool = false,
};

pub const Params = struct {
    vel_bias: f64,
    weight_des_vel: f64,
    weight_cur_vel: f64,
    weight_side: f64,
    weight_toi: f64,
    horiz_time: f64,
    grid_size: u8,
    adaptive_divs: u8,
    adaptive_rings: u8,
    adaptive_depth: u8,
};

/// 采样的调试数据（每个候选速度的各项惩罚；可视化用）
pub const DebugData = struct {
    vel: []Vec3d,
    ssize: []f64,
    pen: []f64,
    vpen: []f64,
    vcpen: []f64,
    spen: []f64,
    tpen: []f64,
    nsamples: usize = 0,

    pub fn init(gpa: Allocator, max_samples: usize) Allocator.Error!DebugData {
        const vel = try gpa.alloc(Vec3d, max_samples);
        errdefer gpa.free(vel);
        // 六项惩罚放一块里
        const pens = try gpa.alloc(f64, max_samples * 6);
        return .{ .vel = vel, .ssize = pens[0..max_samples], .pen = pens[max_samples..][0..max_samples], .vpen = pens[max_samples * 2 ..][0..max_samples], .vcpen = pens[max_samples * 3 ..][0..max_samples], .spen = pens[max_samples * 4 ..][0..max_samples], .tpen = pens[max_samples * 5 ..][0..max_samples] };
    }

    pub fn deinit(d: *DebugData, gpa: Allocator) void {
        gpa.free(d.vel);
        gpa.free(d.ssize.ptr[0 .. d.vel.len * 6]);
        d.* = undefined;
    }

    pub fn reset(d: *DebugData) void {
        d.nsamples = 0;
    }

    fn addSample(d: *DebugData, vel: Vec3d, ssize: f64, pen: f64, vpen: f64, vcpen: f64, spen: f64, tpen: f64) void {
        if (d.nsamples >= d.vel.len) return;
        const i = d.nsamples;
        d.vel[i] = vel;
        d.ssize[i] = ssize;
        d.pen[i] = pen;
        d.vpen[i] = vpen;
        d.vcpen[i] = vcpen;
        d.spen[i] = spen;
        d.tpen[i] = tpen;
        d.nsamples += 1;
    }

    fn normalizeArray(arr: []f64) void {
        var min_pen: f64 = flt_max;
        var max_pen: f64 = -flt_max;
        for (arr) |v| {
            min_pen = @min(min_pen, v);
            max_pen = @max(max_pen, v);
        }
        const pen_range = max_pen - min_pen;
        const s: f64 = if (pen_range > 0.001) 1.0 / pen_range else 1;
        for (arr) |*v| v.* = std.math.clamp((v.* - min_pen) * s, 0.0, 1.0);
    }

    /// 各项惩罚归一到 [0, 1]
    pub fn normalizeSamples(d: *DebugData) void {
        inline for (.{ "pen", "vpen", "vcpen", "spen", "tpen" }) |f| normalizeArray(@field(d, f)[0..d.nsamples]);
    }
};

fn sweepCircleCircle(c0: Vec3d, r0: f64, v: Vec3d, c1: Vec3d, r1: f64) ?[2]f64 {
    const eps = 0.0001;
    const s = (c1 - c0);
    const r = r0 + r1;
    const c = common.vdot2D(s, s) - r * r;
    var a = common.vdot2D(v, v);
    if (a < eps) return null; // 没动
    // 重叠时算离开的时间
    const b = common.vdot2D(v, s);
    const d = b * b - a * c;
    if (d < 0.0) return null; // 不相交
    a = 1.0 / a;
    const rd = @sqrt(d);
    return .{ (b - rd) * a, (b + rd) * a };
}

fn isectRaySeg(ap: Vec3d, u: Vec3d, bp: Vec3d, bq: Vec3d) ?f64 {
    const v = (bq - bp);
    const w = (ap - bp);
    var d = common.vperp2D(u, v);
    if (@abs(d) < 1e-6) return null;
    d = 1.0 / d;
    const t = common.vperp2D(v, w) * d;
    if (t < 0 or t > 1) return null;
    const s = common.vperp2D(u, w) * d;
    if (s < 0 or s > 1) return null;
    return t;
}

pub const ObstacleAvoidanceQuery = struct {
    params: Params = undefined,
    inv_horiz_time: f64 = 0,
    vmax: f64 = 0,
    inv_vmax: f64 = 0,
    circles: []ObstacleCircle,
    ncircles: usize = 0,
    segments: []ObstacleSegment,
    nsegments: usize = 0,

    pub fn init(gpa: Allocator, max_circles: usize, max_segments: usize) Allocator.Error!ObstacleAvoidanceQuery {
        const circles = try gpa.alloc(ObstacleCircle, max_circles);
        errdefer gpa.free(circles);
        return .{ .circles = circles, .segments = try gpa.alloc(ObstacleSegment, max_segments) };
    }

    pub fn deinit(q: *ObstacleAvoidanceQuery, gpa: Allocator) void {
        gpa.free(q.circles);
        gpa.free(q.segments);
        q.* = undefined;
    }

    pub fn reset(q: *ObstacleAvoidanceQuery) void {
        q.ncircles = 0;
        q.nsegments = 0;
    }

    pub fn addCircle(q: *ObstacleAvoidanceQuery, pos: Vec3d, rad: f64, vel: Vec3d, dvel: Vec3d) void {
        if (q.ncircles >= q.circles.len) return;
        q.circles[q.ncircles] = .{ .p = pos, .rad = rad, .vel = vel, .dvel = dvel };
        q.ncircles += 1;
    }

    pub fn addSegment(q: *ObstacleAvoidanceQuery, p: Vec3d, s: Vec3d) void {
        if (q.nsegments >= q.segments.len) return;
        q.segments[q.nsegments] = .{ .p = p, .q = s };
        q.nsegments += 1;
    }

    fn prepare(q: *ObstacleAvoidanceQuery, pos: Vec3d, dvel: Vec3d) void {
        for (q.circles[0..q.ncircles]) |*cir| {
            // 选边
            cir.dp = math.normalizeRaw((cir.p - pos));
            const dv = (cir.dvel - dvel);
            const a = common.triArea2D(.{ 0, 0, 0 }, cir.dp, dv);
            if (a < 0.01) {
                cir.np[0] = -cir.dp[2];
                cir.np[2] = cir.dp[0];
            } else {
                cir.np[0] = cir.dp[2];
                cir.np[2] = -cir.dp[0];
            }
        }
        for (q.segments[0..q.nsegments]) |*seg| {
            // 角色是不是几乎贴着这段墙
            const r = 0.01;
            var t: f64 = undefined;
            seg.touch = common.distancePtSegSqr2D(pos, seg.p, seg.q, &t) < r * r;
        }
    }

    fn setup(q: *ObstacleAvoidanceQuery, pos: Vec3d, vmax: f64, dvel: Vec3d, params: *const Params, debug: ?*DebugData) void {
        q.prepare(pos, dvel);
        q.params = params.*;
        q.inv_horiz_time = 1.0 / q.params.horiz_time;
        q.vmax = vmax;
        q.inv_vmax = if (vmax > 0) 1.0 / vmax else flt_max;
        if (debug) |d| d.reset();
    }

    /// 候选速度的惩罚（超过 min_penalty 时提前返回 min_penalty）
    fn processSample(q: *ObstacleAvoidanceQuery, vcand: Vec3d, cs: f64, pos: Vec3d, rad: f64, vel: Vec3d, dvel: Vec3d, min_penalty: f64, debug: ?*DebugData) f64 {
        const p = &q.params;
        // 偏离期望速度和当前速度
        const vpen = p.weight_des_vel * (common.vdist2D(vcand, dvel) * q.inv_vmax);
        const vcpen = p.weight_cur_vel * (common.vdist2D(vcand, vel) * q.inv_vmax);
        // 按提前返回的惩罚算出碰撞时间的门槛
        const min_pen = min_penalty - vpen - vcpen;
        const t_threshold = (p.weight_toi / min_pen - 0.1) * p.horiz_time;
        if (t_threshold - p.horiz_time > -std.math.floatEps(f64)) return min_penalty; // 已经太大了

        // 所有障碍里最早的碰撞时间
        var tmin = p.horiz_time;
        var side: f64 = 0;
        var nside: usize = 0;
        for (q.circles[0..q.ncircles]) |*cir| {
            // RVO
            var vab = math.scale(vcand, 2);
            vab = (vab - vel);
            vab = (vab - cir.vel);
            // 选边
            side += std.math.clamp(@min(common.vdot2D(cir.dp, vab) * 0.5 + 0.5, common.vdot2D(cir.np, vab) * 2), 0.0, 1.0);
            nside += 1;
            var ht = sweepCircleCircle(pos, rad, vab, cir.p, cir.rad) orelse continue;
            // 已经重叠：多避让一点
            if (ht[0] < 0.0 and ht[1] > 0.0) ht[0] = -ht[0] * 0.5;
            // 前方最近的障碍
            if (ht[0] >= 0.0 and ht[0] < tmin) {
                tmin = ht[0];
                if (tmin < t_threshold) return min_penalty;
            }
        }
        for (q.segments[0..q.nsegments]) |*seg| {
            var htmin: f64 = 0;
            if (seg.touch) {
                // 贴着墙：朝墙走算立刻碰撞，背着墙不算
                const sdir = (seg.q - seg.p);
                const snorm: Vec3d = .{ -sdir[2], 0, sdir[0] };
                if (common.vdot2D(snorm, vcand) < 0.0) continue;
                htmin = 0.0;
            } else {
                htmin = isectRaySeg(pos, vcand, seg.p, seg.q) orelse continue;
            }
            // 对墙少避让一点
            htmin *= 2.0;
            if (htmin < tmin) {
                tmin = htmin;
                if (tmin < t_threshold) return min_penalty;
            }
        }
        // 选边偏好归一化，免得它占主导
        if (nside > 0) side /= @floatFromInt(nside);
        const spen = p.weight_side * side;
        const tpen = p.weight_toi * (1.0 / (0.1 + tmin * q.inv_horiz_time));
        const penalty = vpen + vcpen + spen + tpen;
        if (debug) |d| d.addSample(vcand, cs, penalty, vpen, vcpen, spen, tpen);
        return penalty;
    }

    pub const Sampled = struct { nvel: Vec3d, samples: usize };

    /// 在期望速度附近的网格上采样（上游 sampleVelocityGrid）
    pub fn sampleVelocityGrid(q: *ObstacleAvoidanceQuery, pos: Vec3d, rad: f64, vmax: f64, vel: Vec3d, dvel: Vec3d, params: *const Params, debug: ?*DebugData) Sampled {
        q.setup(pos, vmax, dvel, params, debug);
        var nvel: Vec3d = .{ 0, 0, 0 };
        const cvx = dvel[0] * q.params.vel_bias;
        const cvz = dvel[2] * q.params.vel_bias;
        const grid_size: f64 = @floatFromInt(q.params.grid_size);
        const cs = vmax * 2 * (1 - q.params.vel_bias) / (grid_size - 1);
        const half = (grid_size - 1) * cs * 0.5;
        var min_penalty: f64 = flt_max;
        var ns: usize = 0;
        for (0..q.params.grid_size) |y| {
            for (0..q.params.grid_size) |x| {
                const vcand: Vec3d = .{ cvx + @as(f64, @floatFromInt(x)) * cs - half, 0, cvz + @as(f64, @floatFromInt(y)) * cs - half };
                if (vcand[0] * vcand[0] + vcand[2] * vcand[2] > (vmax + cs / 2) * (vmax + cs / 2)) continue;
                const penalty = q.processSample(vcand, cs, pos, rad, vel, dvel, min_penalty, debug);
                ns += 1;
                if (penalty < min_penalty) {
                    min_penalty = penalty;
                    nvel = vcand;
                }
            }
        }
        return .{ .nvel = nvel, .samples = ns };
    }

    /// 自适应采样：朝期望方向的几圈放射状采样，每层在上一层最好的点附近缩小一半再采（上游 sampleVelocityAdaptive）
    pub fn sampleVelocityAdaptive(q: *ObstacleAvoidanceQuery, pos: Vec3d, rad: f64, vmax: f64, vel: Vec3d, dvel: Vec3d, params: *const Params, debug: ?*DebugData) Sampled {
        q.setup(pos, vmax, dvel, params, debug);
        // 朝期望速度的采样模式
        var pat: [(max_pattern_divs * max_pattern_rings + 1) * 2]f64 = undefined;
        var npat: usize = 0;
        const nd: usize = std.math.clamp(q.params.adaptive_divs, 1, max_pattern_divs);
        const nr: usize = std.math.clamp(q.params.adaptive_rings, 1, max_pattern_rings);
        const depth: usize = q.params.adaptive_depth;
        const da = (1.0 / @as(f64, @floatFromInt(nd))) * std.math.pi * 2;
        const ca = @cos(da);
        const sa = @sin(da);
        // 期望方向，和转了 da/2 的
        var ddir: [2]Vec3d = undefined;
        ddir[0] = normalize2D(dvel);
        ddir[1] = rotate2D(ddir[0], da * 0.5);
        // 零速度总要采
        pat[0] = 0;
        pat[1] = 0;
        npat = 1;
        for (0..nr) |j| {
            const r = @as(f64, @floatFromInt(nr - j)) / @as(f64, @floatFromInt(nr));
            pat[npat * 2] = ddir[j % 2][0] * r;
            pat[npat * 2 + 1] = ddir[j % 2][2] * r;
            var last1 = npat * 2;
            var last2 = last1;
            npat += 1;
            var i: usize = 1;
            while (i + 1 < nd) : (i += 2) {
                // 右边的下一个（顺时针转）
                pat[npat * 2] = pat[last1] * ca + pat[last1 + 1] * sa;
                pat[npat * 2 + 1] = -pat[last1] * sa + pat[last1 + 1] * ca;
                // 左边的下一个（逆时针转）
                pat[npat * 2 + 2] = pat[last2] * ca - pat[last2 + 1] * sa;
                pat[npat * 2 + 3] = pat[last2] * sa + pat[last2 + 1] * ca;
                last1 = npat * 2;
                last2 = last1 + 2;
                npat += 2;
            }
            if (nd & 1 == 0) {
                pat[npat * 2] = pat[last2] * ca - pat[last2 + 1] * sa;
                pat[npat * 2 + 1] = pat[last2] * sa + pat[last2 + 1] * ca;
                npat += 1;
            }
        }
        // 开始采样
        var cr = vmax * (1.0 - q.params.vel_bias);
        var res: Vec3d = .{ dvel[0] * q.params.vel_bias, 0, dvel[2] * q.params.vel_bias };
        var ns: usize = 0;
        for (0..depth) |_| {
            var min_penalty: f64 = flt_max;
            var bvel: Vec3d = .{ 0, 0, 0 };
            for (0..npat) |i| {
                const vcand: Vec3d = .{ res[0] + pat[i * 2] * cr, 0, res[2] + pat[i * 2 + 1] * cr };
                if (vcand[0] * vcand[0] + vcand[2] * vcand[2] > (vmax + 0.001) * (vmax + 0.001)) continue;
                const penalty = q.processSample(vcand, cr / 10, pos, rad, vel, dvel, min_penalty, debug);
                ns += 1;
                if (penalty < min_penalty) {
                    min_penalty = penalty;
                    bvel = vcand;
                }
            }
            res = bvel;
            cr *= 0.5;
        }
        return .{ .nvel = res, .samples = ns };
    }
};

/// 只看 xz 的单位化（零向量不变）
fn normalize2D(v: Vec3d) Vec3d {
    var d = @sqrt(v[0] * v[0] + v[2] * v[2]);
    if (d == 0) return v;
    d = 1.0 / d;
    return .{ v[0] * d, v[1], v[2] * d };
}

/// 绕 y 转 ang
fn rotate2D(v: Vec3d, ang: f64) Vec3d {
    const c = @cos(ang);
    const s = @sin(ang);
    return .{ v[0] * c - v[2] * s, v[1], v[0] * s + v[2] * c };
}

test "避让：前面有个迎面来的角色时，选的速度偏到一边" {
    const gpa = std.testing.allocator;
    var q = try ObstacleAvoidanceQuery.init(gpa, 6, 8);
    defer q.deinit(gpa);
    const params: Params = .{ .vel_bias = 0.4, .weight_des_vel = 2.0, .weight_cur_vel = 0.75, .weight_side = 0.75, .weight_toi = 2.5, .horiz_time = 2.5, .grid_size = 33, .adaptive_divs = 7, .adaptive_rings = 2, .adaptive_depth = 5 };
    q.addCircle(.{ 0, 0, 2 }, 0.6, .{ 0, 0, -1 }, .{ 0, 0, -1 });
    const r = q.sampleVelocityAdaptive(.{ 0, 0, 0 }, 0.6, 1.5, .{ 0, 0, 1 }, .{ 0, 0, 1 }, &params, null);
    try std.testing.expect(r.samples > 0);
    try std.testing.expect(@abs(r.nvel[0]) > 0.1);
    const g = q.sampleVelocityGrid(.{ 0, 0, 0 }, 0.6, 1.5, .{ 0, 0, 1 }, .{ 0, 0, 1 }, &params, null);
    try std.testing.expect(g.samples > 0);
}
