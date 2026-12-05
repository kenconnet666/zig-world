//! 步态：按步长、抬脚高度、周期生成骨盆和各脚的目标轨迹（任意条腿，相位错开），交给位置求解（逆运动学）走出来。
//! 每只脚一个周期里摆动一次：着地时（占周期的 duty）不动，摆动时抬起、向前迈一个步幅（= 骨盆一个周期走的距离），
//! 骨盆匀速前进，两足时可以横向摆向支撑脚（sway）。脚和骨盆的朝向保持开始时的样子。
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
    /// 骨盆横向摆向支撑脚的幅度（两足）
    sway: f64 = 0,
    /// 开始前先站多久（骨盆不动）
    lead_in: f64 = 0,
};

/// 生成目标（arena 分配）：骨盆一个、每只脚一个，都是姿态目标
pub fn generate(a: Allocator, g: Gait) ![]target.Target {
    const dir: Vec3 = g.direction;
    const stride = 2 * g.step_length;
    const speed = stride / g.period;
    const swing = (1 - g.duty) * g.period;
    const t_end = g.lead_in + @as(f64, @floatFromInt(g.cycles)) * g.period;
    var out: std.ArrayList(target.Target) = .empty;
    // 骨盆：每 1/16 周期一个关键帧（Catmull-Rom 过关键帧，横向摆动是正弦）
    {
        var keys: std.ArrayList(target.Key) = .empty;
        const n: usize = g.cycles * 16 + 1;
        try keys.append(a, .{ .t = 0, .p = g.pelvis_start, .q = g.pelvis_rotation });
        const side = pose.cross(.{ 0, 0, 1 }, dir);
        for (0..n) |k| {
            const tc = @as(f64, @floatFromInt(k)) * g.period / 16;
            const p = @as(Vec3, g.pelvis_start) + dir * pose.splat(speed * tc) + side * pose.splat(g.sway * @sin(std.math.tau * tc / g.period));
            try keys.append(a, .{ .t = g.lead_in + tc, .p = p, .q = g.pelvis_rotation });
        }
        try out.append(a, .{ .name = "骨盆", .body = g.pelvis, .frame = g.pelvis_frame, .kind = .pose, .path = .{ .keys = keys.items } });
    }
    // 各脚：着地时停在原地，摆动时沿抬起的弧线向前一个步幅
    for (g.feet) |f| {
        var keys: std.ArrayList(target.Key) = .empty;
        var at: Vec3 = f.start;
        try keys.append(a, .{ .t = 0, .p = f.start, .q = f.rotation });
        for (0..g.cycles) |c| {
            const t0 = g.lead_in + (@as(f64, @floatFromInt(c)) + f.phase) * g.period;
            if (t0 + swing > t_end + 1e-9) break;
            // 起摆前一点和起摆时都在原地（让插值在着地段是平的）
            try keys.append(a, .{ .t = t0, .p = at, .q = f.rotation });
            // 摆动：均匀几个关键帧，水平按 smoothstep 走、竖直按正弦抬起
            const nk = 6;
            for (1..nk) |k| {
                const u = @as(f64, @floatFromInt(k)) / nk;
                const s = u * u * (3 - 2 * u);
                const p = at + dir * pose.splat(stride * s) + Vec3{ 0, 0, g.step_height * @sin(std.math.pi * u) };
                try keys.append(a, .{ .t = t0 + swing * u, .p = p, .q = f.rotation });
            }
            at += dir * pose.splat(stride);
            try keys.append(a, .{ .t = t0 + swing, .p = at, .q = f.rotation });
            // 落地后稍停（插值不过冲）
            try keys.append(a, .{ .t = t0 + swing + 0.05 * g.period, .p = at, .q = f.rotation });
        }
        try keys.append(a, .{ .t = t_end + g.period, .p = at, .q = f.rotation });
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

// ─── 测试：一个简单的两足走两个周期 ───

const testing = std.testing;
const System = @import("system.zig").System;

test "步态：两足（骨盆 + 每条腿大腿、小腿、脚，髋和踝是球关节、膝是转动）按生成的目标走两个周期：脚跟着轨迹、每帧解得出，最后前进了 2 个步幅" {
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
    const g: Gait = .{ .pelvis = pelvis, .pelvis_start = .{ 0, 0, 0.78 }, .feet = &feet, .step_length = 0.15, .step_height = 0.06, .period = 1.2, .cycles = 2, .sway = 0.02 };
    const targets = try generate(a, g);
    try s.targets.appendSlice(testing.allocator, targets);
    try s.begin();
    var t: f64 = 0;
    while (t <= 2.4) : (t += 0.02) {
        const st = try s.assemble(t);
        if (!st.converged) {
            std.debug.print("t = {d:.3}：没解出来，残差 {e}，{d} 次迭代\n", .{ t, st.residual, st.iterations });
            return error.TestUnexpectedResult;
        }
        // 脚底跟着各自的轨迹
        for (feet, targets[1..]) |f, tg| {
            const b = s.bodies.items[f.body];
            const sole = b.p + pose.rotate(b.q, f.frame.origin);
            const want = tg.path.position(t);
            try testing.expectApproxEqAbs(@as(f64, 0), pose.len(sole - want), 1e-6);
        }
    }
    // 两个周期、步幅 0.3：骨盆走了 0.6（循环里累加的 t 停在 2.38，补一次 2.4）
    try testing.expect((try s.assemble(2.4)).converged);
    try testing.expectApproxEqAbs(@as(f64, 0.6), s.bodies.items[pelvis].p[0], 1e-6);
}
