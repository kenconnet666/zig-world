//! 多体动力学：最大坐标 + 半隐式积分 + 约束投影（用户 2026-12-05 定的路线，同 Adams、OndselSolver）。每一步：
//! 1. 外力（重力、陀螺力矩 -ω × Iω）先给出不受约束的速度 v* = v + h M⁻¹ F；
//! 2. 速度层的约束 J v⁺ = b（关节、关系的 b = -β Φ / h 只纠一点漂移；驱动的 b = -Φ(t+h) / h，下一时刻正好到驱动给的位置；
//!    都再减 h J̇v，让步末的速度在步末的约束切空间里，向心的约束力也在 λ 里），
//!    拉格朗日乘子从 (J M⁻¹ Jᵀ) λ = b - J v* 解（最小范数：冗余的约束也行），v⁺ = v* + M⁻¹ Jᵀ λ；
//! 3. 按 v⁺ 积分位置（姿态左乘 exp(hω)），再把位置投回约束上（牛顿最小范数步），速度投回 J v = -∂Φ/∂t；
//! 4. λ / h 是约束力：驱动那一行就是驱动需要的力 / 力矩（运动驱动反算力矩），关节那几行是关节的反力。
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("core").math.solve;
const pose = @import("pose.zig");
const system = @import("system.zig");
const System = system.System;
const Vec3 = pose.Vec3;

pub const Options = struct {
    /// 关节、关系的漂移纠正系数（速度层里纠多少位置误差；位置投影会纠剩下的）
    beta: f64 = 0.2,
    /// 每步之后把位置投回约束
    project: bool = true,
};

pub const Step = struct {
    /// 每个驱动需要的力（位移驱动）或力矩（转角驱动），沿关节坐标的正向
    efforts: []f64,
    /// 每个作用器这一步出的力 / 力矩
    actuator_efforts: []f64,
    /// 投影前的约束误差（最大的残差）
    drift: f64,

    pub fn deinit(s: *Step, gpa: Allocator) void {
        gpa.free(s.efforts);
        gpa.free(s.actuator_efforts);
    }
};

/// 一行附加的约束（和关节、驱动的硬约束一起解）：作用器的弹簧阻尼 / PD、越过的限位、地面接触的法向和摩擦。
/// 行是 g · v⁺ = bias - diag · λ（diag 是柔度：软约束 1 / (h (C + h K))，硬的是 0）
const Extra = struct {
    a: ?u32,
    b: u32,
    /// 对 a（0..6）、b（6..12）运动量的梯度
    g: [12]f64,
    diag: f64,
    bias: f64,
    /// 冲量允许的符号（0 是双向；限位、法向只许往回推）
    sign: f64 = 0,
    kind: union(enum) {
        actuator: usize,
        limit: usize,
        /// 摆动-扭转限位（不算作用器的出力）
        cone,
        servo,
        normal,
        /// 摩擦（每个接触点两行，x 那行记着 y 那行的下标）：同一个接触点的法向行在 extras 里的下标、摩擦系数；
        /// 滑动后 slide 是滑动摩擦方向在这一行上的分量（每轮按最新的法向力算 μN）
        friction: struct { normal: usize, mu: f64, partner: ?usize = null, slide: ?f64 = null },
    },
    dropped: bool = false,
    /// 本轮解出的力（冲量 / h）
    force: f64 = 0,
};

/// 显式的广义力：沿 g 的方向 f（作用器的恒力、超过最大出力的、滑动的摩擦）
const Push = struct { a: ?u32, b: u32, g: [12]f64, f: f64, actuator: ?usize = null };

/// 软约束（Catto 的 soft step）：f = -K e - C (ė - ė*) 写成柔度和目标速度
fn soft(k: f64, c: f64, e: f64, ed_target: f64, h: f64) struct { diag: f64, bias: f64 } {
    const denom = c + h * k;
    return .{ .diag = 1 / (h * denom), .bias = ed_target - (k / denom) * e };
}

/// 从 t 走一步到 t + h（各刚体的位置、速度原地更新；调用前要 s.begin()）
pub fn step(s: *System, t: f64, h: f64, o: Options) !Step {
    const gpa = s.gpa;
    const nb = s.bodies.items.len;
    const n = 6 * nb;
    const m = s.rowCount();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // 作用器：恒力显式加；弹簧阻尼 / PD 和越过的限位做成软约束行（显式加刚性的 PD，h·C/I 大于 2 就发散：实际碰到）
    var extras: std.ArrayList(Extra) = .empty;
    var pushes: std.ArrayList(Push) = .empty;
    for (s.actuators.items, 0..) |act, ai| {
        const j = s.joints.items[act.joint];
        const c = s.coordinate(act.joint, act.coordinate);
        if (act.force != 0) try pushes.append(a, .{ .a = j.a, .b = j.b, .g = c.g, .f = act.force, .actuator = ai });
        const k = act.stiffness + act.kp;
        const cc = act.damping + act.kd;
        if (k > 0 or cc > 0) {
            const q_target = if (k > 0) (act.stiffness * act.rest + act.kp * act.target.at(t + h)) / k else c.q;
            const qd_target = if (cc > 0) act.kd * act.target.rateAt(t + h) / cc else 0;
            const sf = soft(k, cc, c.q - q_target, qd_target, h);
            try extras.append(a, .{ .a = j.a, .b = j.b, .g = c.g, .diag = sf.diag, .bias = sf.bias, .kind = .{ .actuator = ai } });
        }
        if (act.lower) |lo| if (c.q < lo) {
            const sf = soft(act.limit_stiffness, act.limit_damping, c.q - lo, 0, h);
            try extras.append(a, .{ .a = j.a, .b = j.b, .g = c.g, .diag = sf.diag, .bias = sf.bias, .sign = 1, .kind = .{ .limit = ai } });
        };
        if (act.upper) |hi| if (c.q > hi) {
            const sf = soft(act.limit_stiffness, act.limit_damping, c.q - hi, 0, h);
            try extras.append(a, .{ .a = j.a, .b = j.b, .g = c.g, .diag = sf.diag, .bias = sf.bias, .sign = -1, .kind = .{ .limit = ai } });
        };
    }
    // 摆动-扭转限位：摆角超过圆锥、扭转出了范围时各一行很硬的软约束（只许往回推，同作用器的限位）
    for (s.swing_twists.items) |lim| {
        const j = s.joints.items[lim.joint];
        const st = s.swingTwist(lim.joint);
        const Bound = struct { value: ?f64, q: @TypeOf(st.swing), upper: bool };
        for ([_]Bound{ .{ .value = lim.swing, .q = st.swing, .upper = true }, .{ .value = lim.twist_lower, .q = st.twist, .upper = false }, .{ .value = lim.twist_upper, .q = st.twist, .upper = true } }) |bd| {
            const v = bd.value orelse continue;
            if (if (bd.upper) bd.q.v <= v else bd.q.v >= v) continue;
            const sf = soft(lim.stiffness, lim.damping, bd.q.v - v, 0, h);
            try extras.append(a, .{ .a = j.a, .b = j.b, .g = bd.q.g, .diag = sf.diag, .bias = sf.bias, .sign = if (bd.upper) -1 else 1, .kind = .cone });
        }
    }
    // 姿态伺服：b 的朝向相对参考（qa · rel）转过的角（世界系的转动向量）每个分量一行软约束，行是两边的相对角速度；
    // 目标角速度是参考自己的转动速度（跟着 a 转的那部分在相对速度里已经抵掉了）
    for (s.servos.items) |sv| {
        const qa = if (sv.a) |ia| s.bodies.items[ia].q else pose.identity;
        const ref = sv.at(t + h);
        const e: [3]f64 = pose.log(pose.mul(s.bodies.items[sv.b].q, pose.conj(pose.mul(qa, ref.q))));
        const wt: [3]f64 = pose.rotate(qa, ref.w);
        const ff: [3]f64 = pose.rotate(qa, sv.torqueAt(t + h));
        for (0..3) |k| {
            var g: [12]f64 = @splat(0);
            g[3 + k] = -1;
            g[9 + k] = 1;
            const sf = soft(sv.kp, sv.kd, e[k], wt[k], h);
            try extras.append(a, .{ .a = sv.a, .b = sv.b, .g = g, .diag = sf.diag, .bias = sf.bias, .kind = .servo });
            if (ff[k] != 0) try pushes.append(a, .{ .a = sv.a, .b = sv.b, .g = g, .f = ff[k] });
        }
    }
    // 地面接触（z = ground 的平面）：法向是硬的单向约束（间隙为正时投机式：下一步不穿进去；穿进去了按 β 纠回），
    // 两个切向的摩擦是让切向速度为 0 的行，解完超过 μ × 法向力的改成按 μ × 法向力显式加（滑动）
    if (s.ground) |gz| for (s.contacts.items) |ct| {
        const b = s.bodies.items[ct.body];
        const r = pose.rotate(b.q, ct.local);
        const e = b.p[2] + r[2] - ct.radius - gz;
        if (e > s.contact_margin) continue;
        // 接触点（球的最低点）相对质心的位置
        const rp = r - Vec3{ 0, 0, ct.radius };
        const row = struct {
            fn of(dir: Vec3, arm: Vec3) [12]f64 {
                const tq = pose.cross(arm, dir);
                return .{ 0, 0, 0, 0, 0, 0, dir[0], dir[1], dir[2], tq[0], tq[1], tq[2] };
            }
        }.of;
        const ni = extras.items.len;
        try extras.append(a, .{ .a = null, .b = ct.body, .g = row(.{ 0, 0, 1 }, rp), .diag = 0, .bias = if (e > 0) -e / h else -o.beta * e / h, .sign = 1, .kind = .normal });
        if (ct.mu > 0) {
            try extras.append(a, .{ .a = null, .b = ct.body, .g = row(.{ 1, 0, 0 }, rp), .diag = 0, .bias = 0, .kind = .{ .friction = .{ .normal = ni, .mu = ct.mu, .partner = ni + 2 } } });
            try extras.append(a, .{ .a = null, .b = ct.body, .g = row(.{ 0, 1, 0 }, rp), .diag = 0, .bias = 0, .kind = .{ .friction = .{ .normal = ni, .mu = ct.mu } } });
        }
    };
    // 作用器的恒力和超过最大出力的部分（每轮不变）；滑动摩擦每轮按最新的法向力另算
    const fixed_pushes = &pushes;

    const inv_inertia = try a.alloc([3][3]f64, nb);
    const v = try a.alloc(f64, n);
    const efforts = try gpa.alloc(f64, s.drivers.items.len);
    errdefer gpa.free(efforts);
    @memset(efforts, 0);
    const actuator_efforts = try gpa.alloc(f64, s.actuators.items.len);
    errdefer gpa.free(actuator_efforts);
    var jac: nl.Matrix = if (m > 0) try nl.Matrix.init(a, m, n) else .{ .rows = 0, .cols = n, .data = &.{} };
    const phi = try a.alloc(f64, m);
    if (m > 0) s.eval(t + h, phi, &jac, null);
    // 约束的 J̇v（向心那一项）：速度层要的是步末的 J(x⁺) v⁺ = b，J(x⁺) ≈ J + h J̇，所以右边减 h J̇v。
    // 不减时向心的约束力由事后的速度投影顶上、不进 λ：曲柄滑块的驱动力矩少了连杆、滑块的惯性力，
    // 和逆动力学、能量收支（dE/dt ÷ ω）差了 40%（实际碰到）
    const jdv = try a.alloc(f64, m);
    if (m > 0) try jdotV(a, s, t + h, jdv);
    const first_driver = s.driverRow();
    // 解一次；单向的行冲量符号不对（在往外拉）的去掉，作用器出力超过上限的改成显式加，摩擦超过 μ × 法向力的改成滑动，再解，最多几轮。
    // 滑动摩擦隐式地并进法向那一行：摩擦力 μ λn d 和法向力一起，那一行的力方向是 J_n + μ (dx J_tx + dy J_ty)（约束还是 J_n v = b），
    // 一次解出来的法向力和摩擦就是一致的（显式按上一轮法向力加摩擦要迭代、还不收敛：实际碰到）
    var round: usize = 0;
    while (true) : (round += 1) {
        unconstrained(s, h, fixed_pushes.items, inv_inertia, v);
        var live: usize = 0;
        for (extras.items) |x| live += @intFromBool(!x.dropped);
        const rows = m + live;
        if (rows == 0) break;
        // 硬约束在前，附加的在后；力的方向（forces）除了滑动接触的法向行，和约束的行一样
        var all = try nl.Matrix.init(a, rows, n);
        @memcpy(all.data[0 .. m * n], jac.data[0 .. m * n]);
        var forces = try nl.Matrix.init(a, rows, n);
        @memcpy(forces.data[0 .. m * n], jac.data[0 .. m * n]);
        const b = try a.alloc(f64, rows);
        const diag = try a.alloc(f64, rows);
        @memset(diag, 0);
        for (b[0..m], phi, jdv, 0..) |*x, p, jd, k| x.* = -(if (k >= first_driver) 1 else o.beta) * p / h - h * jd;
        var r = m;
        for (extras.items, 0..) |x, xi| if (!x.dropped) {
            var fg = x.g;
            if (x.kind == .normal) for (extras.items) |y| if (y.kind == .friction and y.kind.friction.normal == xi) if (y.kind.friction.slide) |d| {
                for (&fg, y.g) |*f, gy| f.* += y.kind.friction.mu * d * gy;
            };
            if (x.a) |ja| for (0..6) |k| {
                all.ptr(r, 6 * ja + k).* += x.g[k];
                forces.ptr(r, 6 * ja + k).* += fg[k];
            };
            for (0..6) |k| {
                all.ptr(r, 6 * x.b + k).* += x.g[6 + k];
                forces.ptr(r, 6 * x.b + k).* += fg[6 + k];
            }
            diag[r] = x.diag;
            b[r] = x.bias;
            r += 1;
        };
        const lambda = try a.alloc(f64, rows);
        try solveImpulse(a, s, &all, &forces, inv_inertia, v, b, diag, lambda);
        for (efforts, lambda[first_driver..m]) |*e, l| e.* = l / h;
        r = m;
        for (extras.items) |*x| if (!x.dropped) {
            x.force = lambda[r] / h;
            r += 1;
        };
        var changed = false;
        var slid = false;
        for (extras.items) |*x| if (!x.dropped) switch (x.kind) {
            .servo => {},
            .limit, .cone, .normal => if (x.force * x.sign < 0) {
                x.dropped = true;
                changed = true;
            },
            .actuator => |ai| {
                const act = s.actuators.items[ai];
                if (act.max_effort > 0 and @abs(x.force + act.force) > act.max_effort) {
                    try pushes.append(a, .{ .a = x.a, .b = x.b, .g = x.g, .f = std.math.clamp(x.force + act.force, -act.max_effort, act.max_effort) - act.force, .actuator = ai });
                    x.dropped = true;
                    changed = true;
                }
            },
            // 按摩擦锥：两个切向合起来超过 μN 就滑动（方向沿粘住时的力），两行一起去掉
            .friction => |fr| if (fr.partner) |pi| {
                const y = &extras.items[pi];
                const nrm = extras.items[fr.normal];
                const limit = if (nrm.dropped) 0 else fr.mu * @max(nrm.force, 0);
                const ft = std.math.hypot(x.force, y.force);
                if (ft > limit + 1e-12) {
                    const dx = if (ft > 0) x.force / ft else 0;
                    const dy = if (ft > 0) y.force / ft else 0;
                    x.kind.friction.slide = dx;
                    y.kind.friction.slide = dy;
                    x.dropped = true;
                    y.dropped = true;
                    changed = true;
                    slid = true;
                }
            },
        };
        // 有摩擦转成滑动时，之前因为「粘住的摩擦」被判成往外拉而去掉的法向行要放回来重新判（只删不加时后角一直不承重，方块翻倒：实际碰到）
        if (slid) for (extras.items) |*x| if (x.kind == .normal or x.kind == .limit or x.kind == .cone) {
            x.dropped = false;
        };
        if (!changed or round >= 8) break;
    }
    // 作用器的出力：显式的（恒力、被夹住的）+ 还在的软约束行的力
    @memset(actuator_efforts, 0);
    for (pushes.items) |p| if (p.actuator) |ai| {
        actuator_efforts[ai] += p.f;
    };
    for (extras.items) |x| if (!x.dropped) switch (x.kind) {
        .actuator, .limit => |ai| actuator_efforts[ai] += x.force,
        else => {},
    };
    var drift: f64 = 0;
    // 积分位置
    s.apply(v, h);
    for (s.bodies.items, 0..) |*body, i| {
        body.v = .{ v[6 * i], v[6 * i + 1], v[6 * i + 2] };
        body.w = .{ v[6 * i + 3], v[6 * i + 4], v[6 * i + 5] };
    }
    s.updateAngles();
    if (m > 0 and o.project) {
        // 积分后的约束误差（投影前）
        s.eval(t + h, phi, null, null);
        drift = nl.normInf(phi);
        _ = try s.assemble(t + h);
        try projectVelocity(a, s, t + h, inv_inertia);
    }
    return .{ .efforts = efforts, .actuator_efforts = actuator_efforts, .drift = drift };
}

/// J̇ v：沿现在的速度前后挪一点点求两次雅可比，中心差分（刚体的姿态算完恢复）
fn jdotV(a: Allocator, s: *System, t: f64, out: []f64) !void {
    const m = out.len;
    const n = s.dofs();
    const saved = try a.dupe(system.Body, s.bodies.items);
    defer @memcpy(s.bodies.items, saved);
    const v = try a.alloc(f64, n);
    for (saved, 0..) |b, i| v[6 * i ..][0..6].* = .{ b.v[0], b.v[1], b.v[2], b.w[0], b.w[1], b.w[2] };
    const phi = try a.alloc(f64, m);
    var hi = try nl.Matrix.init(a, m, n);
    var lo = try nl.Matrix.init(a, m, n);
    const d = 1e-5;
    s.apply(v, d);
    s.eval(t, phi, &hi, null);
    @memcpy(s.bodies.items, saved);
    s.apply(v, -d);
    s.eval(t, phi, &lo, null);
    for (hi.data, lo.data) |*x, y| x.* = (x.* - y) / (2 * d);
    hi.mulVec(v, out);
}

/// 不受约束的速度 v* = v + h M⁻¹ F（重力、陀螺力矩、显式的广义力），顺便算出世界系惯量的逆
fn unconstrained(s: *const System, h: f64, pushes: []const Push, inv_inertia: [][3][3]f64, v: []f64) void {
    for (s.bodies.items, 0..) |b, i| {
        const iw = pose.worldInertia(b.q, b.inertia);
        inv_inertia[i] = pose.inverse3(iw);
        var f = s.gravity * pose.splat(b.mass);
        var tau = -pose.cross(b.w, pose.mat3Mul(iw, b.w));
        // 显式的力：广义力 = 梯度 × f（功率 f · (g · v)）
        for (pushes) |p| {
            const off: ?usize = if (p.a != null and p.a.? == i) 0 else if (p.b == i) 6 else null;
            if (off) |o| {
                f += Vec3{ p.g[o], p.g[o + 1], p.g[o + 2] } * pose.splat(p.f);
                tau += Vec3{ p.g[o + 3], p.g[o + 4], p.g[o + 5] } * pose.splat(p.f);
            }
        }
        const lin = b.v + f * pose.splat(h / b.mass);
        const ang = b.w + pose.mat3Mul(inv_inertia[i], tau) * pose.splat(h);
        v[6 * i ..][0..6].* = .{ lin[0], lin[1], lin[2], ang[0], ang[1], ang[2] };
    }
}

/// (J M⁻¹ Fᵀ + diag) λ = b - J v；v += M⁻¹ Fᵀ λ（λ 是冲量；F 是各行的力方向，一般就是 J，滑动接触的法向行带上摩擦；
/// diag 是软约束的柔度，硬约束那几行是 0）
fn solveImpulse(a: Allocator, s: *const System, jac: *const nl.Matrix, force_dirs: ?*const nl.Matrix, inv_inertia: []const [3][3]f64, v: []f64, b: []const f64, diag: ?[]const f64, lambda: []f64) !void {
    const m = jac.rows;
    const n = jac.cols;
    const fm = force_dirs orelse jac;
    // M⁻¹ Fᵀ（n × m）
    var minv_jt = try nl.Matrix.init(a, n, m);
    for (0..m) |r| for (s.bodies.items, 0..) |body, i| {
        const row = fm.row(r)[6 * i ..][0..6];
        // 向量的下标要编译期已知：转成数组再按运行时下标取
        const lin: [3]f64 = Vec3{ row[0], row[1], row[2] } / pose.splat(body.mass);
        const ang: [3]f64 = pose.mat3Mul(inv_inertia[i], .{ row[3], row[4], row[5] });
        for (0..3) |k| {
            minv_jt.ptr(6 * i + k, r).* = lin[k];
            minv_jt.ptr(6 * i + 3 + k, r).* = ang[k];
        }
    };
    var lhs = try nl.Matrix.init(a, m, m);
    for (0..m) |r| for (0..m) |c| {
        var sum: f64 = 0;
        for (0..n) |k| sum += jac.at(r, k) * minv_jt.at(k, c);
        lhs.ptr(r, c).* = sum;
    };
    if (diag) |d| for (d, 0..) |x, r| {
        lhs.ptr(r, r).* += x;
    };
    const jv = try a.alloc(f64, m);
    jac.mulVec(v, jv);
    const rhs = try a.alloc(f64, m);
    for (rhs, b, jv) |*x, bb, j| x.* = bb - j;
    var mn = try nl.MinNorm.init(a, lhs, 1e-12);
    mn.solve(rhs, lambda);
    const dv = try a.alloc(f64, n);
    minv_jt.mulVec(lambda, dv);
    for (v, dv) |*x, d| x.* += d;
}

/// 速度投回 J v = -∂Φ/∂t（按质量加权：改动的动能最小）
fn projectVelocity(a: Allocator, s: *System, t: f64, inv_inertia: []const [3][3]f64) !void {
    const m = s.rowCount();
    const n = s.dofs();
    var jac = try nl.Matrix.init(a, m, n);
    const phi = try a.alloc(f64, 2 * m);
    s.eval(t, phi[0..m], &jac, phi[m..]);
    const b = phi[m..];
    for (b) |*x| x.* = -x.*;
    const v = try a.alloc(f64, n);
    for (s.bodies.items, 0..) |body, i| v[6 * i ..][0..6].* = .{ body.v[0], body.v[1], body.v[2], body.w[0], body.w[1], body.w[2] };
    const lambda = try a.alloc(f64, m);
    try solveImpulse(a, s, &jac, null, inv_inertia, v, b, null, lambda);
    for (s.bodies.items, 0..) |*body, i| {
        body.v = .{ v[6 * i], v[6 * i + 1], v[6 * i + 2] };
        body.w = .{ v[6 * i + 3], v[6 * i + 4], v[6 * i + 5] };
    }
}

// ─── 测试 ───

const testing = std.testing;

test "动力学：单摆（细杆末端的质点）小角度周期和 2π√(L/g) 一致，能量守恒，约束不漂移" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const l = 1.0;
    const theta0 = std.math.degreesToRadians(5.0);
    // 摆锤（质量 1、惯量很小）挂在原点下方 l 处，偏开 theta0；绕 y 轴的转动关节
    const bob = try s.addBody(.{ .mass = 1, .inertia = .{ .{ 1e-6, 0, 0 }, .{ 0, 1e-6, 0 }, .{ 0, 0, 1e-6 } }, .p = .{ l * @sin(theta0), 0, -l * @cos(theta0) } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = bob, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 1, 0 }), .frame_b = .at(.{ -l * @sin(theta0), 0, l * @cos(theta0) }, .{ 0, 1, 0 }) });
    try s.begin();
    const e0 = s.energy();
    const h = 1e-3;
    var t: f64 = 0;
    var crossings: [3]f64 = undefined;
    var nc: usize = 0;
    var prev_x = s.bodies.items[0].p[0];
    var max_drift: f64 = 0;
    while (t < 5 and nc < 3) : (t += h) {
        var st = try step(&s, t, h, .{});
        defer st.deinit(testing.allocator);
        max_drift = @max(max_drift, st.drift);
        const x = s.bodies.items[0].p[0];
        // 过最低点（x 变号）的时刻（线性插值）
        if ((prev_x > 0) != (x > 0)) {
            crossings[nc] = t + h * prev_x / (prev_x - x);
            nc += 1;
        }
        prev_x = x;
    }
    try testing.expectEqual(@as(usize, 3), nc);
    const period = crossings[2] - crossings[0];
    try testing.expectApproxEqRel(std.math.tau * @sqrt(l / 9.81), period, 5e-3);
    try testing.expectApproxEqRel(e0, s.energy(), 1e-2);
    try testing.expect(max_drift < 1e-4);
}

test "动力学：姿态伺服把水平的杆托住（静差 = mgL / kp），再跟着转到 0.5 rad 的参考（只差静差）" {
    const gpa = testing.allocator;
    var s = System.init(gpa);
    defer s.deinit();
    // 1 kg、质心离转轴 0.5 m 的杆，绕 y 转；重力矩 mgL = 4.905 N·m
    const arm = try s.addBody(.{ .mass = 1, .inertia = .{ .{ 0.01, 0, 0 }, .{ 0, 0.01, 0 }, .{ 0, 0, 0.01 } }, .p = .{ 0.5, 0, 0 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = arm, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 1, 0 }), .frame_b = .at(.{ -0.5, 0, 0 }, .{ 0, 1, 0 }) });
    // 参考：先停 1 s，再用 1 s 匀速转到绕 y 0.5 rad（杆往下转）
    var rel: [21]pose.Quat = undefined;
    for (&rel, 0..) |*q, i| q.* = pose.axisAngle(.{ 0, 1, 0 }, 0.5 * std.math.clamp((@as(f64, @floatFromInt(i)) - 10) / 10, 0, 1));
    const kp: f64 = 1000;
    try s.servos.append(gpa, .{ .a = null, .b = arm, .dt = 0.1, .rel = &rel, .kp = kp, .kd = 20 });
    try s.begin();
    const angle = struct {
        fn of(b: System) f64 {
            const p = b.bodies.items[0].p;
            return std.math.atan2(-p[2], p[0]);
        }
    }.of;
    const h: f64 = 1e-3;
    var t: f64 = 0;
    while (t < 1 - h / 2) : (t += h) {
        var st = try step(&s, t, h, .{});
        st.deinit(gpa);
    }
    const sag = 1 * 9.81 * 0.5 / kp;
    try testing.expectApproxEqRel(sag, angle(s), 0.05);
    while (t < 3 - h / 2) : (t += h) {
        var st = try step(&s, t, h, .{});
        st.deinit(gpa);
    }
    // 转到 0.5 rad 时重力矩小了（cos 0.5）
    try testing.expectApproxEqAbs(0.5 + sag * @cos(0.5), angle(s), 2e-4);
}

test "动力学：滑动关节上的弹簧振子周期 2π√(m/k)；PD 把一根杆托在目标角度（静差小）；限位挡住下落的滑块" {
    const gpa = testing.allocator;
    {
        var s = System.init(gpa);
        defer s.deinit();
        s.gravity = .{ 0, 0, 0 };
        const m: f64 = 2.0;
        const k: f64 = 50.0;
        const block = try s.addBody(.{ .mass = m, .p = .{ 0.1, 0, 0 } });
        _ = try s.addJoint(.{ .kind = .slider, .a = null, .b = block, .frame_a = .at(.{ 0, 0, 0 }, .{ 1, 0, 0 }), .frame_b = .at(.{ 0, 0, 0 }, .{ 1, 0, 0 }) });
        try s.addActuator(.{ .joint = 0, .coordinate = .displacement, .stiffness = k });
        try s.begin();
        // 起点 x = 0.1（位移坐标就是 x），过零两次的间隔 = 周期
        const h = 1e-3;
        var t: f64 = 0;
        var prev = s.bodies.items[0].p[0];
        var zeros: [3]f64 = undefined;
        var nz: usize = 0;
        while (t < 5 and nz < 3) : (t += h) {
            var st = try step(&s, t, h, .{});
            defer st.deinit(gpa);
            const x = s.bodies.items[0].p[0];
            if ((prev > 0) != (x > 0)) {
                zeros[nz] = t + h * prev / (prev - x);
                nz += 1;
            }
            prev = x;
        }
        try testing.expectEqual(@as(usize, 3), nz);
        try testing.expectApproxEqRel(std.math.tau * @sqrt(m / k), zeros[2] - zeros[0], 1e-2);
    }
    {
        // 水平的杆（重力矩 m g L/2），PD 把它托在 0 度
        var s = System.init(gpa);
        defer s.deinit();
        const l: f64 = 1.0;
        const mass: f64 = 2.0;
        const rod = try s.addBody(.{ .mass = mass, .inertia = .{ .{ 1e-3, 0, 0 }, .{ 0, mass * l * l / 12.0, 0 }, .{ 0, 0, mass * l * l / 12.0 } }, .p = .{ l / 2, 0, 0 } });
        _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = rod, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 1, 0 }), .frame_b = .at(.{ -l / 2, 0, 0 }, .{ 0, 1, 0 }) });
        try s.begin();
        const a0 = s.jointCoordinates(0).angle;
        try s.addActuator(.{ .joint = 0, .target = .{ .value = a0 }, .kp = 2000, .kd = 100 });
        const h = 1e-3;
        var t: f64 = 0;
        while (t < 2) : (t += h) {
            var st = try step(&s, t, h, .{});
            st.deinit(gpa);
        }
        // 静差 = 重力矩 / kp
        try testing.expectApproxEqAbs(mass * 9.81 * l / 2 / 2000, s.jointCoordinates(0).angle - a0, 2e-3);
    }
    {
        // 竖直的滑动关节，滑块在重力下落，限位在 -0.5
        var s = System.init(gpa);
        defer s.deinit();
        const block = try s.addBody(.{ .mass = 1 });
        _ = try s.addJoint(.{ .kind = .slider, .a = null, .b = block, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 0, 1 }), .frame_b = .at(.{ 0, 0, 0 }, .{ 0, 0, 1 }) });
        try s.addActuator(.{ .joint = 0, .coordinate = .displacement, .lower = -0.5 });
        try s.begin();
        const h = 1e-3;
        var t: f64 = 0;
        while (t < 2) : (t += h) {
            var st = try step(&s, t, h, .{});
            st.deinit(gpa);
        }
        try testing.expectApproxEqAbs(@as(f64, -0.5), s.bodies.items[0].p[2], 0.01);
    }
}

test "动力学：摆动-扭转限位——球关节吊着的摆甩起来，没限位能摆到 80° 以上，加 30° 的圆锥就停在圆锥边上；绕竖轴转的扭转停在上限" {
    const gpa = testing.allocator;
    const Case = struct { swing: ?f64, twist: ?f64, w: Vec3 };
    const cases = [_]Case{
        .{ .swing = null, .twist = null, .w = .{ 0, 6, 0 } },
        .{ .swing = std.math.degreesToRadians(30.0), .twist = null, .w = .{ 0, 6, 0 } },
        // 配合坐标系的 z 轴朝下：绕世界 -z 转是正的扭转
        .{ .swing = null, .twist = 0.5, .w = .{ 0, 0, -5 } },
    };
    var max_swing: [3]f64 = @splat(0);
    var max_twist: [3]f64 = @splat(0);
    for (cases, 0..) |cs, ci| {
        var s = System.init(gpa);
        defer s.deinit();
        // 摆长 0.5，挂在原点下面；两边配合坐标系的 z 轴都朝下（扭转轴是竖的）
        const bob = try s.addBody(.{ .mass = 1, .inertia = .{ .{ 0.01, 0, 0 }, .{ 0, 0.01, 0 }, .{ 0, 0, 0.01 } }, .p = .{ 0, 0, -0.5 } });
        _ = try s.addJoint(.{ .kind = .ball, .a = null, .b = bob, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 0, -1 }), .frame_b = .at(.{ 0, 0, 0.5 }, .{ 0, 0, -1 }) });
        if (cs.swing != null or cs.twist != null) try s.addSwingTwist(.{ .joint = 0, .swing = cs.swing, .twist_lower = if (cs.twist) |t| -t else null, .twist_upper = cs.twist });
        try s.begin();
        // 初速度：绕 y 转（往 x 方向甩）时质心的线速度是 ω × r
        s.bodies.items[bob].w = cs.w;
        s.bodies.items[bob].v = pose.cross(cs.w, .{ 0, 0, -0.5 });
        const h = 1e-3;
        var t: f64 = 0;
        while (t < 1.5) : (t += h) {
            var st = try step(&s, t, h, .{});
            st.deinit(gpa);
            const q = s.swingTwist(0);
            max_swing[ci] = @max(max_swing[ci], q.swing.v);
            max_twist[ci] = @max(max_twist[ci], q.twist.v);
        }
    }
    try testing.expect(max_swing[0] > std.math.degreesToRadians(80.0));
    // 软限位：越过一点点（很硬的弹簧），不超过 1°
    try testing.expect(max_swing[1] < std.math.degreesToRadians(31.0));
    try testing.expect(max_swing[1] > std.math.degreesToRadians(29.0));
    try testing.expect(max_twist[2] < 0.5 + std.math.degreesToRadians(1.0));
    try testing.expect(max_twist[2] > 0.45);
}

test "动力学：摆动-扭转分解——纯扭转 φ 得 φ、摆角 0；先扭 20° 再摆 40°（b 的 z 轴偏 40°）得摆角 40°、扭转 20°" {
    const gpa = testing.allocator;
    var s = System.init(gpa);
    defer s.deinit();
    const b = try s.addBody(.{});
    _ = try s.addJoint(.{ .kind = .ball, .a = null, .b = b });
    const d2r = std.math.degreesToRadians;
    s.bodies.items[b].q = pose.axisAngle(.{ 0, 0, 1 }, d2r(35.0));
    var q = s.swingTwist(0);
    try testing.expectApproxEqAbs(d2r(35.0), q.twist.v, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0), q.swing.v, 1e-9);
    // q = 摆动（绕 x 40°）· 扭转（绕 z 20°）
    s.bodies.items[b].q = pose.mul(pose.axisAngle(.{ 1, 0, 0 }, d2r(40.0)), pose.axisAngle(.{ 0, 0, 1 }, d2r(20.0)));
    q = s.swingTwist(0);
    try testing.expectApproxEqAbs(d2r(40.0), q.swing.v, 1e-9);
    try testing.expectApproxEqAbs(d2r(20.0), q.twist.v, 1e-9);
}

test "动力学：地面接触——方块（四角的接触球）落地停稳、不下沉；摩擦 μ 时初速度按 μg 减速，μ = 0 时保持" {
    const gpa = testing.allocator;
    for ([_]f64{ 0.5, 0 }) |mu| {
        var s = System.init(gpa);
        defer s.deinit();
        s.ground = 0;
        // 边长 0.2 的方块，四个底角的球半径 0.01；先从 0.3 高处落下停稳（落地的冲击里摩擦冲量上限 μN 也大，这段不量减速）
        const box = try s.addBody(.{ .mass = 1, .inertia = .{ .{ 0.0067, 0, 0 }, .{ 0, 0.0067, 0 }, .{ 0, 0, 0.0067 } }, .p = .{ 0, 0, 0.3 } });
        for ([_][2]f64{ .{ -0.1, -0.1 }, .{ 0.1, -0.1 }, .{ 0.1, 0.1 }, .{ -0.1, 0.1 } }) |c|
            try s.contacts.append(gpa, .{ .body = box, .local = .{ c[0], c[1], -0.09 }, .radius = 0.01, .mu = mu });
        try s.begin();
        const h: f64 = 1e-3;
        var t: f64 = 0;
        while (t < 0.6) : (t += h) {
            var st = try step(&s, t, h, .{});
            st.deinit(gpa);
        }
        try testing.expectApproxEqAbs(@as(f64, 0.1), s.bodies.items[0].p[2], 2e-3);
        // 贴着地面推一下：水平 2 m/s，按 μ g 减速（0.2 s 后是 2 - 0.2 μ g）
        s.bodies.items[0].v = .{ 2, 0, 0 };
        const t0 = t;
        while (t < t0 + 1) : (t += h) {
            var st = try step(&s, t, h, .{});
            st.deinit(gpa);
            if (mu > 0 and t > t0 + 0.2 - h / 2 and t < t0 + 0.2 + h / 2)
                try testing.expectApproxEqAbs(2 - mu * 9.81 * 0.2, s.bodies.items[0].v[0], 0.03);
        }
        const b = s.bodies.items[0];
        // 停在质心高 0.1（底面贴地），没沉下去
        try testing.expectApproxEqAbs(@as(f64, 0.1), b.p[2], 2e-3);
        try testing.expect(@abs(b.v[2]) < 1e-3);
        if (mu == 0) try testing.expectApproxEqAbs(@as(f64, 2), b.v[0], 1e-3) else try testing.expect(@abs(b.v[0]) < 1e-3);
    }
}

test "动力学：电机按恒定转速转一根水平伸出的杆，需要的力矩和重力矩 m g (L/2) cosθ 一致" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const l = 2.0;
    const mass = 3.0;
    // 均匀细杆，质心在 (l/2, 0, 0)，绕 y 轴的转动关节在原点
    const rod = try s.addBody(.{ .mass = mass, .inertia = .{ .{ 1e-3, 0, 0 }, .{ 0, mass * l * l / 12.0, 0 }, .{ 0, 0, mass * l * l / 12.0 } }, .p = .{ l / 2, 0, 0 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = rod, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 1, 0 }), .frame_b = .at(.{ -l / 2, 0, 0 }, .{ 0, 1, 0 }) });
    // 慢慢转（0.1 rad/s，惯性力可忽略）
    try s.addDriver(.{ .joint = 0, .motion = .{ .rate = 0.1 } });
    try s.begin();
    const h = 1e-3;
    var t: f64 = 0;
    while (t < 2) : (t += h) {
        var st = try step(&s, t, h, .{});
        defer st.deinit(testing.allocator);
        // 关节轴是 +y：杆绕 +y 转 θ 后质心在 (cosθ, 0, -sinθ)·l/2，重力矩绕 +y 是 +m g (l/2) cosθ（往 +θ 拉），驱动要给反向的
        const theta = s.jointCoordinates(0).angle - s.angle0.items[0];
        if (t > 0.1) try testing.expectApproxEqRel(-mass * 9.81 * (l / 2) * @cos(theta), st.efforts[0], 2e-2);
    }
}
