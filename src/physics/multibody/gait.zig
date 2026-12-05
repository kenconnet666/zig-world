//! 步态：按步长、抬脚高度、周期生成骨盆和各脚的目标轨迹（任意条腿，相位错开），交给位置求解（逆运动学）走出来。
//! 每只脚一个周期里摆动一次：着地时（占周期的 duty）不动，摆动时抬起、向前迈一步；两脚并拢起步时先迈的脚（相位最小的）
//! 第一步、最后迈的脚（相位最大的）最后一步只迈半步，脚才交替落在骨盆前后、最后又并拢（都迈整步时脚一直跑在骨盆前面，
//! 单脚支撑时 ZMP 在脚跟后面：平衡分析看出来的）。
//!
//! 骨盆按 ZMP 规划（倒立摆，同 Kajita 的思路，自己定的离散做法）：
//! - 期望 ZMP p(t) = 各脚承重权重的加权平均：摆动的脚权重 0；双脚着地时要抬起的脚权重线性降到 0、刚落地的脚从 0 升上来
//!   （窗口 = 双脚着地的时长），单脚支撑时 p 就在支撑脚上。
//! - 质心的水平轨迹 c 满足 c - (h/g) c̈ = p（h 是质心高度）：在时间网格上是三对角方程，两头速度为 0（开始和收势后都静止）
//!   解一次；期望 ZMP 先站的时间里从开始时的质心渐变过去，起点就在装配姿势附近。骨盆跟着质心挪（假定两者的水平偏差
//!   不变：腿比躯干轻得多时成立）。
//! 起步前先站 lead_in、走完收势半个周期，横摆和起步停步都由这个规划自然得出（原来手写正弦横摆 + 匀速前进：ZMP 在单脚支撑的
//! 开头 / 结尾跑出支撑脚、起步时被推到脚后面，平衡分析看出来的）。脚和骨盆的朝向保持开始时的样子，骨盆高度不变。
//! 两足的常用设置：两只脚的相位差 0.5、duty 0.6（有双脚着地的时段）；四足小跑（对角两腿同相）0 / 0.5 / 0.5 / 0。
const std = @import("std");
const Allocator = std.mem.Allocator;
const pose = @import("pose.zig");
const joint = @import("joint.zig");
const target = @import("target.zig");
const Vec3 = pose.Vec3;

pub const Foot = struct {
    body: u32,
    /// 脚底的坐标系（相对质心、本体系）：目标拉的是它
    frame: joint.Frame = .{},
    /// 开始时脚底坐标系在世界里的位置和朝向
    start: [3]f64,
    rotation: pose.Quat = pose.identity,
    /// 摆动开始的时刻（周期的比例 0..1）
    phase: f64,
};

pub const Gait = struct {
    pelvis: u32,
    pelvis_frame: joint.Frame = .{},
    pelvis_start: [3]f64,
    pelvis_rotation: pose.Quat = pose.identity,
    feet: []const Foot,
    /// 前进方向（水平单位向量）和每一步的长度（两足：前后脚的距离；步幅 = 2 × 步长）
    direction: [3]f64 = .{ 1, 0, 0 },
    step_length: f64,
    step_height: f64,
    period: f64,
    /// 着地占周期的比例
    duty: f64 = 0.6,
    cycles: usize = 2,
    /// 开始前先站多久（重心移到第一步的支撑脚上）；走完后还有半个周期的收势
    lead_in: f64 = 0,
    /// 开始时的质心（世界系）和它离地面的高度；null 时用骨盆的位置和高度（z = 0 是地面）
    com_start: ?[3]f64 = null,
    com_height: ?f64 = null,
    gravity: f64 = 9.81,

    fn swingTime(g: Gait) f64 {
        return (1 - g.duty) * g.period;
    }
    fn endTime(g: Gait) f64 {
        return g.lead_in + @as(f64, @floatFromInt(g.cycles)) * g.period;
    }
    /// 收势结束（轨迹的最后一刻）
    pub fn totalTime(g: Gait) f64 {
        return g.endTime() + g.period / 2;
    }
};

/// 一只脚的一次摆动：起止时刻、从哪到哪（脚底的世界位置）
const Swing = struct { t0: f64, t1: f64, from: Vec3, to: Vec3 };

/// 各脚的摆动计划（arena 分配）
fn plan(a: Allocator, g: Gait) ![]const []const Swing {
    var lo: f64 = std.math.inf(f64);
    var hi: f64 = -std.math.inf(f64);
    for (g.feet) |x| {
        lo = @min(lo, x.phase);
        hi = @max(hi, x.phase);
    }
    const out = try a.alloc([]const Swing, g.feet.len);
    const dir: Vec3 = g.direction;
    for (g.feet, out) |f, *o| {
        var n: usize = 0;
        while (n < g.cycles and g.lead_in + (@as(f64, @floatFromInt(n)) + f.phase) * g.period + g.swingTime() <= g.endTime() + 1e-9) n += 1;
        const list = try a.alloc(Swing, n);
        var at: Vec3 = f.start;
        for (list, 0..) |*s, c| {
            const half = (c == 0 and f.phase == lo) or (c + 1 == n and f.phase == hi);
            const step = if (half) g.step_length else 2 * g.step_length;
            const t0 = g.lead_in + (@as(f64, @floatFromInt(c)) + f.phase) * g.period;
            s.* = .{ .t0 = t0, .t1 = t0 + g.swingTime(), .from = at, .to = at + dir * pose.splat(step) };
            at = s.to;
        }
        o.* = list;
    }
    return out;
}

/// 期望 ZMP：各脚承重权重的加权平均（见文件头）
fn zmpRef(g: Gait, swings: []const []const Swing, t: f64) [2]f64 {
    // 交接窗口 = 双脚着地的时长（两足 duty 0.6 时 0.1 周期），限在 2%～25% 周期
    const window = std.math.clamp((2 * g.duty - 1) * g.period / 2, 0.02 * g.period, 0.25 * g.period);
    var sum: [2]f64 = .{ 0, 0 };
    var wsum: f64 = 0;
    for (swings, g.feet) |list, f| {
        var w: f64 = 1;
        var pos: Vec3 = f.start;
        for (list) |s| {
            if (t >= s.t1) pos = s.to;
            if (t > s.t0 and t < s.t1) w = 0 else if (t <= s.t0) w = @min(w, (s.t0 - t) / window) else w = @min(w, (t - s.t1) / window);
        }
        w = std.math.clamp(w, 0, 1);
        sum[0] += w * pos[0];
        sum[1] += w * pos[1];
        wsum += w;
    }
    if (wsum <= 1e-9) return .{ 0, 0 };
    return .{ sum[0] / wsum, sum[1] / wsum };
}

/// 解 c[i] - k (c[i+1] - 2c[i] + c[i-1]) = p[i] 的三对角方程，两头速度为 0（镜像点 c[-1] = c[1]、c[n] = c[n-2]）：
/// 开始和收势结束时都是静止的（只固定两头位置时起点带着速度，从静止到有速度那一下是无穷大的加速度，
/// 第 0 帧的 ZMP 在脚后跟外面 3 厘米：M7 机甲碰到）。Thomas 算法，结果写进 c
fn solveLipm(a: Allocator, p: []const f64, k: f64, c: []f64) !void {
    const n = p.len;
    if (n == 0) return;
    if (n == 1) {
        c[0] = p[0];
        return;
    }
    const cp = try a.alloc(f64, n);
    const dp = try a.alloc(f64, n);
    const diag = 1 + 2 * k;
    for (0..n) |i| {
        // 第 i 行：lower · c[i-1] + diag · c[i] + upper · c[i+1] = p[i]
        const lower: f64 = if (i == 0) 0 else if (i == n - 1) -2 * k else -k;
        const upper: f64 = if (i == n - 1) 0 else if (i == 0) -2 * k else -k;
        const denom = diag - (if (i > 0) lower * cp[i - 1] else 0);
        cp[i] = upper / denom;
        dp[i] = (p[i] - (if (i > 0) lower * dp[i - 1] else 0)) / denom;
    }
    var i = n;
    while (i > 0) {
        i -= 1;
        c[i] = dp[i] - cp[i] * (if (i + 1 < n) c[i + 1] else 0);
    }
}

/// 生成目标（arena 分配）：骨盆一个、每只脚一个，都是姿态目标
pub fn generate(a: Allocator, g: Gait) ![]target.Target {
    const swings = try plan(a, g);
    var out: std.ArrayList(target.Target) = .empty;
    // 骨盆：质心按 ZMP 规划（网格 1/64 周期），每 1/32 周期一个关键帧
    {
        const total = g.totalTime();
        const dt = g.period / 64;
        const n: usize = @as(usize, @intFromFloat(@ceil(total / dt))) + 1;
        const com0: [3]f64 = g.com_start orelse g.pelvis_start;
        const h = g.com_height orelse g.pelvis_start[2];
        const k = h / (g.gravity * dt * dt);
        var cs: [2][]f64 = undefined;
        for (0..2) |axis| {
            const p = try a.alloc(f64, n);
            // 期望 ZMP 从开始时的质心渐变到按脚算的（先站的时间里，没有时 1/4 周期）：开始时质心不在脚的中点上，
            // 直接用按脚算的值时起步就得猛加速，第一帧 ZMP 在脚后跟外面 2 厘米（实际量到）
            const fade = if (g.lead_in > 0) g.lead_in else g.period / 4;
            for (p, 0..) |*x, i| {
                const t = @min(total, @as(f64, @floatFromInt(i)) * dt);
                const u = std.math.clamp(t / fade, 0, 1);
                const w = u * u * (3 - 2 * u);
                x.* = com0[axis] + (zmpRef(g, swings, t)[axis] - com0[axis]) * w;
            }
            const c = try a.alloc(f64, n);
            try solveLipm(a, p, k, c);
            cs[axis] = c;
        }
        var keys: std.ArrayList(target.Key) = .empty;
        var i: usize = 0;
        while (i < n) : (i += if (i + 2 < n or i + 1 == n) 2 else 1) {
            const t = @min(total, @as(f64, @floatFromInt(i)) * dt);
            const p = @as(Vec3, g.pelvis_start) + Vec3{ cs[0][i] - com0[0], cs[1][i] - com0[1], 0 };
            try keys.append(a, .{ .t = t, .p = p, .q = g.pelvis_rotation });
        }
        try out.append(a, .{ .name = "骨盆", .body = g.pelvis, .frame = g.pelvis_frame, .kind = .pose, .path = .{ .keys = keys.items } });
    }
    // 各脚：着地时停在原地，摆动时沿抬起的弧线向前（水平按 smoothstep、竖直按正弦）
    for (g.feet, swings) |f, list| {
        var keys: std.ArrayList(target.Key) = .empty;
        try keys.append(a, .{ .t = 0, .p = f.start, .q = f.rotation });
        for (list) |s| {
            // 起摆时在原地（让插值在着地段是平的）
            try keys.append(a, .{ .t = s.t0, .p = s.from, .q = f.rotation });
            const nk = 6;
            for (1..nk) |kk| {
                const u = @as(f64, @floatFromInt(kk)) / nk;
                const e = u * u * (3 - 2 * u);
                const p = s.from + (s.to - s.from) * pose.splat(e) + Vec3{ 0, 0, g.step_height * @sin(std.math.pi * u) };
                try keys.append(a, .{ .t = s.t0 + (s.t1 - s.t0) * u, .p = p, .q = f.rotation });
            }
            try keys.append(a, .{ .t = s.t1, .p = s.to, .q = f.rotation });
            // 落地后稍停（插值不过冲）
            try keys.append(a, .{ .t = s.t1 + 0.05 * g.period, .p = s.to, .q = f.rotation });
        }
        const last: Vec3 = if (list.len > 0) list[list.len - 1].to else f.start;
        try keys.append(a, .{ .t = g.totalTime() + g.period, .p = last, .q = f.rotation });
        // 关键帧按时间排好（相位靠后的脚，第一个摆动可能在最后）
        std.mem.sort(target.Key, keys.items, {}, struct {
            fn less(_: void, x: target.Key, y: target.Key) bool {
                return x.t < y.t;
            }
        }.less);
        try out.append(a, .{ .name = "脚", .body = f.body, .frame = f.frame, .kind = .pose, .path = .{ .keys = keys.items } });
    }
    return out.items;
}

// ─── 测试 ───

const testing = std.testing;
const System = @import("system.zig").System;

test "步态：倒立摆的三对角解满足 c - k c'' = p，两头速度为 0；一直不动的 p 解就是 p" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = 50;
    const p = try a.alloc(f64, n);
    for (p, 0..) |*x, i| x.* = if (i < 25) -1 else 1;
    const c = try a.alloc(f64, n);
    const k = 3.0;
    try solveLipm(a, p, k, c);
    // 镜像点：c[-1] = c[1]、c[n] = c[n-2]
    const at = struct {
        fn f(cc: []const f64, i: isize) f64 {
            const nn: isize = @intCast(cc.len);
            const j = if (i < 0) -i else if (i >= nn) 2 * (nn - 1) - i else i;
            return cc[@intCast(j)];
        }
    }.f;
    for (0..n) |i| {
        const ii: isize = @intCast(i);
        try testing.expectApproxEqAbs(p[i], c[i] - k * (at(c, ii + 1) - 2 * c[i] + at(c, ii - 1)), 1e-12);
    }
    for (p) |*x| x.* = 2.5;
    try solveLipm(a, p, k, c);
    for (c) |x| try testing.expectApproxEqAbs(@as(f64, 2.5), x, 1e-12);
}

test "步态：两足（骨盆 + 每条腿大腿、小腿、脚，髋和踝是球关节、膝是转动）按生成的目标走两个周期：脚跟着轨迹、每帧解得出，收势后骨盆停在两脚中间" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = System.init(testing.allocator);
    defer s.deinit();
    // 腿长 0.4 + 0.4，踝在 z = 0.08、骨盆在 z = 0.78（髋到踝 0.70，膝屈着；水平能够到 ±0.39，步幅 0.3 够得着）。
    // 刚体先随手放在伸直的位置，第一次求解时装配到位
    const pelvis = try s.addBody(.{ .p = .{ 0, 0, 0.78 } });
    var feet: [2]Foot = undefined;
    for ([_]f64{ 0.1, -0.1 }, 0..) |y, leg| {
        const thigh = try s.addBody(.{ .p = .{ 0.02, y, 0.68 } });
        const shin = try s.addBody(.{ .p = .{ 0.02, y, 0.28 } });
        const foot = try s.addBody(.{ .p = .{ 0.05, y, 0.03 } });
        _ = try s.addJoint(.{ .kind = .ball, .a = pelvis, .b = thigh, .frame_a = .{ .origin = .{ 0, y, 0 } }, .frame_b = .{ .origin = .{ -0.02, 0, 0.2 } } });
        _ = try s.addJoint(.{ .kind = .revolute, .a = thigh, .b = shin, .frame_a = .at(.{ 0.02, 0, -0.2 }, .{ 0, 1, 0 }), .frame_b = .at(.{ 0, 0, 0.2 }, .{ 0, 1, 0 }) });
        _ = try s.addJoint(.{ .kind = .ball, .a = shin, .b = foot, .frame_a = .{ .origin = .{ 0, 0, -0.2 } }, .frame_b = .{ .origin = .{ -0.05, 0, 0.05 } } });
        feet[leg] = .{ .body = foot, .frame = .{ .origin = .{ 0, 0, -0.03 } }, .start = .{ 0.05, y, 0 }, .phase = if (leg == 0) 0 else 0.5 };
    }
    const g: Gait = .{ .pelvis = pelvis, .pelvis_start = .{ 0, 0, 0.78 }, .feet = &feet, .step_length = 0.15, .step_height = 0.06, .period = 1.2, .cycles = 2, .lead_in = 0.6 };
    const targets = try generate(a, g);
    try s.targets.appendSlice(testing.allocator, targets);
    try s.begin();
    const total = g.totalTime();
    var k: usize = 0;
    while (true) : (k += 1) {
        const t = @min(total, @as(f64, @floatFromInt(k)) * 0.02);
        const st = try s.assemble(t);
        if (!st.converged) {
            std.debug.print("t = {d:.3}：没解出来，残差 {e}，{d} 次迭代\n", .{ t, st.residual, st.iterations });
            return error.TestUnexpectedResult;
        }
        // 脚底跟着各自的轨迹
        for (feet, targets[1..]) |f, tg| {
            const b = s.bodies.items[f.body];
            const sole = b.p + pose.rotate(b.q, f.frame.origin);
            try testing.expectApproxEqAbs(@as(f64, 0), pose.len(sole - tg.path.position(t)), 1e-6);
        }
        if (t >= total) break;
    }
    // 第一步和最后一步是半步：两只脚各走了 0.45、并拢在 x = 0.5；骨盆（开始时在脚中点后面 0.05）收势后停在两脚正中
    for (targets[1..]) |tg| try testing.expectApproxEqAbs(@as(f64, 0.5), tg.path.position(total)[0], 1e-9);
    // （两头只要求速度为 0，收势半个周期后离两脚中点还差几毫米）
    try testing.expectApproxEqAbs(@as(f64, 0.5), s.bodies.items[pelvis].p[0], 1e-2);
    try testing.expectApproxEqAbs(@as(f64, 0), s.bodies.items[pelvis].p[1], 1e-2);
}
