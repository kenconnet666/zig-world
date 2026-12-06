//! 带优先级和关节限位的位置求解（M6 的逆运动学：「通用的多链、带优先级、关节限位」）。System.assemble 在有优先级不是 0 的目标、
//! 或者有目标又有限位时转到这里，否则还是原来的牛顿最小范数步。
//!
//! 优先级（任务优先级逆运动学，同 Siciliano / Nakamura 的零空间投影）：行分级——0 级是关节、关系、驱动、优先级 0 的目标、
//! 钉住的限位，必须满足；目标的 priority 越大越次要。每次牛顿迭代逐级求步长：0 级的行求最小范数步 dx；下一级的每一行先投影到
//! 上面所有行的零空间（v ← v − S⁺(S v)，S⁺ 用已有的 MinNorm 解，每行一次），对投影后的行再做最小范数、把补上的步长加进 dx——
//! 补的部分在零空间里，不动上面的行。够不着的次要目标只是尽量近，不会把主要的拽偏（原来所有目标一起最小二乘：手够不着时脚也跟着偏）。
//! 回溯按字典序：先比 0 级的残差，相等（都满足了）再比下一级。
//!
//! 关节限位（有效集，自己定的）：作用器的上下限、摆动-扭转限位在运动学里原来不管；有目标时解完一遍查越界的，把它的坐标钉在限位上
//! （q − bound = 0 当成 0 级的一行）再解，直到没有新越界的（最多 8 轮）。只加不放：一次求解里钉上的不再松开（下一个时刻重新开始）。
//! 只在有目标时起作用：纯驱动的运动学里限位和驱动冲突时该停在哪没有定义，照旧不管。
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("core").math.solve;
const system = @import("system.zig");
const System = system.System;
const Status = system.Status;
const joint = @import("joint.zig");

/// 回溯时 0 级（加权后按长度）的残差在这以内算「满足了」，接着比次要的级（试探步走完先拉回约束面，见 project）
const primary_slack = 1e-8;

/// 有效集里钉住的一个限位：关节 joint 的哪个量钉在 bound
const Limit = struct { joint: u32, what: What, bound: f64 };
const What = enum { angle, displacement, swing, twist };

/// 要不要走这里
pub fn needed(s: *const System) bool {
    if (s.targets.items.len == 0) return false;
    for (s.targets.items) |tg| if (tg.priority > 0) return true;
    for (s.actuators.items) |a| if (a.lower != null or a.upper != null) return true;
    return s.swing_twists.items.len > 0;
}

pub fn assemble(s: *System, t: f64) !Status {
    const gpa = s.gpa;
    var active: std.ArrayList(Limit) = .empty;
    defer active.deinit(gpa);
    var st: Status = .{ .converged = false, .iterations = 0, .residual = 0 };
    for (0..8) |_| {
        st = try solve(s, t, active.items);
        // 越过的限位钉上（容差：角 1e-9 弧度、位移 1e-9 mm）
        const before = active.items.len;
        for (s.actuators.items) |a| {
            const c = s.jointCoordinates(a.joint);
            const what: What = if (a.coordinate == .angle) .angle else .displacement;
            const q = if (what == .angle) c.angle else c.displacement;
            if (a.lower) |lo| if (q < lo - 1e-9) try pin(gpa, &active, a.joint, what, lo);
            if (a.upper) |hi| if (q > hi + 1e-9) try pin(gpa, &active, a.joint, what, hi);
        }
        for (s.swing_twists.items) |l| {
            const q = s.swingTwist(l.joint);
            if (l.swing) |mx| if (q.swing.v > mx + 1e-9) try pin(gpa, &active, l.joint, .swing, mx);
            if (l.twist_lower) |lo| if (q.twist.v < lo - 1e-9) try pin(gpa, &active, l.joint, .twist, lo);
            if (l.twist_upper) |hi| if (q.twist.v > hi + 1e-9) try pin(gpa, &active, l.joint, .twist, hi);
        }
        if (active.items.len == before) break;
    }
    return st;
}

fn pin(gpa: Allocator, active: *std.ArrayList(Limit), ji: u32, what: What, bound: f64) !void {
    for (active.items) |l| if (l.joint == ji and l.what == what) return;
    try active.append(gpa, .{ .joint = ji, .what = what, .bound = bound });
}

/// 限位那一行的值（q − bound）和梯度
fn limitRow(s: *const System, l: Limit) struct { v: f64, g: [12]f64 } {
    return switch (l.what) {
        .angle, .displacement => blk: {
            const c = s.coordinate(l.joint, if (l.what == .angle) .angle else .displacement);
            break :blk .{ .v = c.q - l.bound, .g = c.g };
        },
        .swing, .twist => blk: {
            const q = s.swingTwist(l.joint);
            const d = if (l.what == .swing) q.swing else q.twist;
            break :blk .{ .v = d.v - l.bound, .g = d.g };
        },
    };
}

/// 求值和比较：系统的行加上钉住的限位行，按行加权
const Evaluator = struct {
    fn run(sys: *const System, tt: f64, lims: []const Limit, mm: usize, ww: []const f64, ph: []f64, jm: ?*nl.Matrix) void {
        var head: nl.Matrix = undefined;
        if (jm) |j| head = .{ .rows = mm, .cols = j.cols, .data = j.data[0 .. mm * j.cols] };
        sys.eval(tt, ph[0..mm], if (jm != null) &head else null, null);
        for (lims, mm..) |l, r| {
            const lr = limitRow(sys, l);
            ph[r] = lr.v;
            if (jm) |j| {
                @memset(j.row(r), 0);
                System.scatter(j, r, lr.g, sys.joints.items[l.joint], 1);
            }
        }
        for (ph, ww, 0..) |*x, k, r| {
            x.* *= k;
            if (jm) |j| for (j.row(r)) |*y| {
                y.* *= k;
            };
        }
    }

    /// 各级残差：0 级取最大分量（同 assemble 的收敛判据），其余取平方和
    fn merits(ph: []const f64, ro: []const []usize, out: []f64) void {
        for (ro, out, 0..) |rows, *o, li| {
            o.* = 0;
            for (rows) |r| o.* = if (li == 0) @max(o.*, @abs(ph[r])) else o.* + ph[r] * ph[r];
        }
    }

    /// 字典序：第一个差得出来的级别更小就是更好；0 级在 primary_slack 以内算一样（试探步已拉回约束面，只剩舍入误差）
    fn better(new: []const f64, old: []const f64) bool {
        for (new, old, 0..) |x, y, i| {
            if (i == 0) {
                if (x < y - 1e-14 and y > primary_slack) return true;
                if (x > @max(y, primary_slack)) return false;
                continue;
            }
            const tol = 1e-12 * @max(1, y);
            if (x < y - tol) return true;
            if (x > y + tol and x > 1e-20) return false;
        }
        return false;
    }
};

/// 把姿态拉回 0 级的约束面：只对 0 级的行做几步牛顿（最小范数——只动清掉残差必须动的）。merit、dx 是借用的缓冲
fn project(a: Allocator, s: *System, t: f64, limits: []const Limit, m: usize, w: []const f64, phi: []f64, jac: *nl.Matrix, rows_of: []const []usize, merit: []f64, dx: []f64) !void {
    for (0..8) |_| {
        Evaluator.run(s, t, limits, m, w, phi, jac);
        Evaluator.merits(phi, rows_of, merit);
        if (merit[0] < 1e-12) return;
        try step(a, jac.*, phi, rows_of[0..1], dx);
        s.apply(dx, 1);
        s.updateAngles();
    }
}

/// 一组钉住的限位下按优先级解（牛顿 + 逐级零空间投影 + 字典序回溯）
fn solve(s: *System, t: f64, limits: []const Limit) !Status {
    const gpa = s.gpa;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const m = s.rowCount();
    const n = s.dofs();
    const total = m + limits.len;
    // 每行的级别和权（角度类的行乘特征长度，同 assemble）
    const l_scale = s.lengthScale();
    const w = try a.alloc(f64, total);
    s.rowWeights(l_scale, w[0..m]);
    const level = try a.alloc(u8, total);
    @memset(level, 0);
    {
        var row: usize = 0;
        for (s.joints.items) |j| row += j.kind.rows();
        for (s.targets.items) |tg| {
            @memset(level[row..][0..tg.rows()], tg.priority);
            row += tg.rows();
        }
    }
    for (limits, m..) |l, r| w[r] = if (l.what == .displacement) 1 else l_scale;
    // 出现的级别，从小到大
    var levels: std.ArrayList(u8) = .empty;
    for (level) |lv| if (std.mem.findScalar(u8, levels.items, lv) == null) try levels.append(a, lv);
    std.mem.sort(u8, levels.items, {}, std.sort.asc(u8));
    const rows_of = try a.alloc([]usize, levels.items.len);
    for (levels.items, rows_of) |lv, *ro| {
        var list: std.ArrayList(usize) = .empty;
        for (level, 0..) |x, r| if (x == lv) try list.append(a, r);
        ro.* = list.items;
    }

    var jac = try nl.Matrix.init(a, total, n);
    const phi = try a.alloc(f64, total);
    const merit = try a.alloc(f64, levels.items.len);
    const trial = try a.alloc(f64, levels.items.len);
    const dx = try a.alloc(f64, n);
    const dx_fix = try a.alloc(f64, n);
    const saved = try a.alloc(system.Body, s.bodies.items.len);
    const saved_angles = try a.alloc(f64, s.angles.items.len);

    const Eval = Evaluator;

    var it: usize = 0;
    while (it < 100) : (it += 1) {
        Eval.run(s, t, limits, m, w, phi, &jac);
        Eval.merits(phi, rows_of, merit);
        if (merit[0] < 1e-10 and blk: {
            for (merit[1..]) |x| if (x > 1e-20) break :blk false;
            break :blk true;
        }) break;
        try step(a, jac, phi, rows_of, dx);
        if (nl.normInf(dx) < 1e-14) break;
        // 回溯（字典序）
        @memcpy(saved, s.bodies.items);
        @memcpy(saved_angles, s.angles.items);
        var k: f64 = 1;
        var ok = false;
        while (k >= 1.0 / 64.0) : (k /= 2) {
            s.apply(dx, k);
            s.updateAngles();
            // 投影梯度：先只对 0 级做几步牛顿拉回约束面，再比次要的——否则次要目标转一大步带来的非线性误差
            // 让 0 级变大、回溯一直拒（单节臂转了 0.06 弧度就停住：实际碰到）
            try project(a, s, t, limits, m, w, phi, &jac, rows_of, trial, dx_fix);
            Eval.run(s, t, limits, m, w, phi, null);
            Eval.merits(phi, rows_of, trial);
            if (Eval.better(trial, merit)) {
                ok = true;
                break;
            }
            @memcpy(s.bodies.items, saved);
            @memcpy(s.angles.items, saved_angles);
        }
        // 走不动了：主要的已满足时就是次要目标的最近处
        if (!ok) break;
    }
    try project(a, s, t, limits, m, w, phi, &jac, rows_of, merit, dx_fix);
    // 收敛判据和返回的残差都按 0 级的行（不加权）
    Eval.run(s, t, limits, m, w, phi, null);
    var res: f64 = 0;
    for (rows_of[0]) |r| res = @max(res, @abs(phi[r] / w[r]));
    if (levels.items[0] != 0) res = 0;
    return .{ .converged = res < 1e-6, .iterations = it, .residual = res };
}

/// 逐级求步长：dx = S₀⁺(−φ₀)，下一级的行投影到上面所有行的零空间再补最小范数步
fn step(a: Allocator, jac: nl.Matrix, phi: []const f64, rows_of: []const []usize, dx: []f64) !void {
    const n = jac.cols;
    @memset(dx, 0);
    // 上面各级叠起来的行和它的分解（投影用）
    var stacked: std.ArrayList(usize) = .empty;
    var proj: ?nl.MinNorm = null;
    const tmp = try a.alloc(f64, n);
    for (rows_of) |rows| {
        if (rows.len == 0) continue;
        var p = try nl.Matrix.init(a, rows.len, n);
        const r = try a.alloc(f64, rows.len);
        for (rows, 0..) |row, i| {
            const v = jac.row(row);
            r[i] = -phi[row] - nl.dot(v, dx);
            const out = p.row(i);
            @memcpy(out, v);
            if (proj) |pj| {
                // v − S⁺(S v)
                const sv = try a.alloc(f64, stacked.items.len);
                for (stacked.items, sv) |srow, *x| x.* = nl.dot(jac.row(srow), v);
                pj.solve(sv, tmp);
                for (out, tmp) |*o, x| o.* -= x;
            }
        }
        const mn = try nl.MinNorm.init(a, p, 1e-10);
        mn.solve(r, tmp);
        for (dx, tmp) |*d, z| d.* += z;
        // 叠上这一级，给下一级投影
        try stacked.appendSlice(a, rows);
        var sm = try nl.Matrix.init(a, stacked.items.len, n);
        for (stacked.items, 0..) |srow, i| @memcpy(sm.row(i), jac.row(srow));
        proj = try nl.MinNorm.init(a, sm, 1e-10);
    }
}

// ─── 测试 ───

const testing = std.testing;
const target = @import("target.zig");

/// 平面两节臂（各长 1，绕 z 转）：肩在原点，肘在上臂末端，指尖在前臂末端
fn arm(s: *System) !struct { upper: u32, fore: u32 } {
    const upper = try s.addBody(.{ .p = .{ 0.5, 0, 0 } });
    const fore = try s.addBody(.{ .p = .{ 1.5, 0, 0 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = upper, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 0, 1 }), .frame_b = .at(.{ -0.5, 0, 0 }, .{ 0, 0, 1 }) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = upper, .b = fore, .frame_a = .at(.{ 0.5, 0, 0 }, .{ 0, 0, 1 }), .frame_b = .at(.{ -0.5, 0, 0 }, .{ 0, 0, 1 }) });
    return .{ .upper = upper, .fore = fore };
}

fn worldPoint(s: *const System, body: u32, local: [3]f64) [3]f64 {
    const b = s.bodies.items[body];
    return b.p + @import("pose.zig").rotate(b.q, local);
}

test "逆运动学的优先级：指尖（优先级 0）和肘（优先级 1）的目标冲突时指尖正好到、肘只是尽量近；一样的优先级时两个都差一点" {
    const gpa = testing.allocator;
    const tip_goal = [_]target.Key{.{ .t = 0, .p = .{ 1.2, 1.0, 0 } }};
    // 指尖在 (1.2, 1) 时肘离 (0, 1) 最近也有距离（两个解的肘都不在那里）：两个目标不能同时满足
    const elbow_goal = [_]target.Key{.{ .t = 0, .p = .{ 0, 1, 0 } }};
    var tip_err: [2]f64 = undefined;
    for ([_]u8{ 1, 0 }, 0..) |elbow_priority, ci| {
        var s = System.init(gpa);
        defer s.deinit();
        const b = try arm(&s);
        try s.targets.append(gpa, .{ .body = b.fore, .frame = .{ .origin = .{ 0.5, 0, 0 } }, .path = .{ .keys = &tip_goal } });
        try s.targets.append(gpa, .{ .body = b.upper, .frame = .{ .origin = .{ 0.5, 0, 0 } }, .path = .{ .keys = &elbow_goal }, .priority = elbow_priority });
        try s.begin();
        _ = try s.assemble(0);
        const tip = worldPoint(&s, b.fore, .{ 0.5, 0, 0 });
        tip_err[ci] = @sqrt((tip[0] - 1.2) * (tip[0] - 1.2) + (tip[1] - 1.0) * (tip[1] - 1.0));
        if (elbow_priority == 1) {
            // 肘取两个解里离 (0, 1) 近的那个（上面那个）
            const elbow = worldPoint(&s, b.upper, .{ 0.5, 0, 0 });
            try testing.expect(elbow[1] > 0.5);
        }
    }
    try testing.expect(tip_err[0] < 1e-8);
    try testing.expect(tip_err[1] > 1e-3);
}

test "逆运动学的关节限位：单节臂的指尖目标要转 90°，上限 45° 时停在 45°（目标尽量近）" {
    const gpa = testing.allocator;
    var s = System.init(gpa);
    defer s.deinit();
    const link = try s.addBody(.{ .p = .{ 0.5, 0, 0 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = link, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 0, 1 }), .frame_b = .at(.{ -0.5, 0, 0 }, .{ 0, 0, 1 }) });
    try s.addActuator(.{ .joint = 0, .coordinate = .angle, .upper = std.math.degreesToRadians(45.0) });
    const goal = [_]target.Key{.{ .t = 0, .p = .{ 0, 1, 0 } }};
    try s.targets.append(gpa, .{ .body = link, .frame = .{ .origin = .{ 0.5, 0, 0 } }, .path = .{ .keys = &goal }, .priority = 1 });
    try s.begin();
    _ = try s.assemble(0);
    try testing.expectApproxEqAbs(std.math.degreesToRadians(45.0), s.jointCoordinates(0).angle, 1e-6);
}
