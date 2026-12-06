//! 多体系统：刚体（最大坐标：质心位置 + 四元数）、关节、关系、驱动；约束的组装（残差 + 对刚体运动量的雅可比）、
//! 位置求解（装配、运动学：牛顿最小范数步，三维里平面机构的冗余约束也能解）、速度、自由度。动力学在 dynamics.zig。
//!
//!   var s = System.init(gpa);
//!   const crank = try s.addBody(.{ .p = .{ 0.5, 0, 0 } });
//!   _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = crank, .frame_a = .at(.{0,0,0}, .{0,1,0}), .frame_b = .at(.{-0.5,0,0}, .{0,1,0}) });
//!   _ = try s.addDriver(.{ .joint = 0, .motion = .{ .rate = std.math.tau } });   // 一秒一圈
//!   try s.begin();                     // 记下关系的参考值、展开角的起点
//!   _ = try s.assemble(t);             // 解到时刻 t 的位置
//!   try s.velocities(t);
//!
//! 行的顺序：关节（各自的行数）→ 目标（点 3 行、姿态 6 行）→ 关系（一行）→ 驱动（一行）。列：刚体 i 的 (δp, δθ) 在 6i .. 6i+6。
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("core").math.solve;
const pose = @import("pose.zig");
const joint = @import("joint.zig");
const target = @import("target.zig");
const priority = @import("priority.zig");
const Vec3 = pose.Vec3;
const Quat = pose.Quat;
const D = pose.D;

pub const Body = struct {
    name: []const u8 = "",
    /// 质量、质心处的惯量（本体系）
    mass: f64 = 1,
    inertia: [3][3]f64 = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } },
    /// 质心位置和姿态（世界系）
    p: Vec3 = .{ 0, 0, 0 },
    q: Quat = pose.identity,
    /// 质心速度和角速度（世界系）
    v: Vec3 = .{ 0, 0, 0 },
    w: Vec3 = .{ 0, 0, 0 },
};

pub const Status = struct { converged: bool, iterations: usize, residual: f64 };

/// 刚体上和地面接触的小球：球心（相对质心、本体系）、半径、摩擦系数
pub const ContactPoint = struct { body: u32, local: Vec3, radius: f64 = 0, mu: f64 = 0.8 };

pub const System = struct {
    gpa: Allocator,
    bodies: std.ArrayList(Body) = .empty,
    joints: std.ArrayList(joint.Joint) = .empty,
    relations: std.ArrayList(joint.Relation) = .empty,
    drivers: std.ArrayList(joint.Driver) = .empty,
    /// 作用器（弹簧阻尼、恒力、PD 跟踪、限位）：只在动力学里起作用
    actuators: std.ArrayList(joint.Actuator) = .empty,
    /// 摆动-扭转限位（球关节的圆锥 + 扭转范围）：只在动力学里起作用
    swing_twists: std.ArrayList(joint.SwingTwist) = .empty,
    /// 目标（逆运动学：刚体上的点 / 姿态跟着轨迹走）
    targets: std.ArrayList(target.Target) = .empty,
    /// 姿态伺服（两个刚体的相对转动跟着参考，PD）：只在动力学里起作用
    servos: std.ArrayList(joint.Servo) = .empty,
    /// 和地面接触的点（刚体上的小球）；ground 是地面的高度（z），null 是没有地面
    contacts: std.ArrayList(ContactPoint) = .empty,
    ground: ?f64 = null,
    /// 离地面多近就开始算接触（投机式：下一步不穿进去）
    contact_margin: f64 = 1e-3,
    gravity: Vec3 = .{ 0, 0, -9.81 },
    /// 每个关节：展开的转角（跟着求解更新）、关系的参考转角和位移（begin 时记下）
    angles: std.ArrayList(f64) = .empty,
    angle0: std.ArrayList(f64) = .empty,
    disp0: std.ArrayList(f64) = .empty,
    /// assemble 上一次的雅可比分解（弦牛顿跨帧复用：相邻两帧的雅可比差得很少）；行数、列数变了就不用
    chord: ?nl.MinNorm = null,

    pub fn init(gpa: Allocator) System {
        return .{ .gpa = gpa };
    }

    pub fn deinit(s: *System) void {
        const gpa = s.gpa;
        s.bodies.deinit(gpa);
        s.joints.deinit(gpa);
        s.relations.deinit(gpa);
        s.drivers.deinit(gpa);
        s.actuators.deinit(gpa);
        s.swing_twists.deinit(gpa);
        s.contacts.deinit(gpa);
        s.targets.deinit(gpa);
        s.servos.deinit(gpa);
        s.angles.deinit(gpa);
        s.angle0.deinit(gpa);
        s.disp0.deinit(gpa);
        if (s.chord) |*f| f.deinit(gpa);
    }

    pub fn addBody(s: *System, b: Body) !u32 {
        try s.bodies.append(s.gpa, b);
        return @intCast(s.bodies.items.len - 1);
    }
    pub fn addJoint(s: *System, j: joint.Joint) !u32 {
        try s.joints.append(s.gpa, j);
        return @intCast(s.joints.items.len - 1);
    }
    pub fn addRelation(s: *System, r: joint.Relation) !void {
        try s.relations.append(s.gpa, r);
    }
    pub fn addDriver(s: *System, d: joint.Driver) !void {
        try s.drivers.append(s.gpa, d);
    }
    pub fn addActuator(s: *System, a: joint.Actuator) !void {
        try s.actuators.append(s.gpa, a);
    }
    pub fn addSwingTwist(s: *System, l: joint.SwingTwist) !void {
        try s.swing_twists.append(s.gpa, l);
    }

    /// 关节两边配合坐标系的摆角和扭转角（带对两个刚体运动量的梯度，见 joint.swing / joint.twist）
    pub fn swingTwist(s: *const System, ji: u32) struct { swing: D, twist: D } {
        const w = s.frames(s.joints.items[ji]);
        return .{ .swing = joint.swing(w[0], w[1]), .twist = joint.twist(w[0], w[1]) };
    }

    /// 关节坐标（转角展开）的值、对时间的导数（按现在的速度）和对两个刚体运动量的梯度（a 在 0..6、b 在 6..12）
    pub fn coordinate(s: *const System, ji: u32, which: joint.Coordinate) struct { q: f64, qd: f64, g: [12]f64 } {
        const j = s.joints.items[ji];
        const c = s.coordinates(ji, if (ji < s.angles.items.len) s.angles.items[ji] else null);
        const d = if (which == .angle) c.angle else c.disp;
        var qd: f64 = 0;
        if (j.a) |a| {
            const b = s.bodies.items[a];
            const v = [6]f64{ b.v[0], b.v[1], b.v[2], b.w[0], b.w[1], b.w[2] };
            for (0..6) |k| qd += d.g[k] * v[k];
        }
        const b = s.bodies.items[j.b];
        const v = [6]f64{ b.v[0], b.v[1], b.v[2], b.w[0], b.w[1], b.w[2] };
        for (0..6) |k| qd += d.g[6 + k] * v[k];
        return .{ .q = d.v, .qd = qd, .g = d.g };
    }

    /// 开始一次装配 / 仿真：现在的关节坐标作为关系的参考（齿轮从这里开始按比例转）、展开角的起点
    pub fn begin(s: *System) !void {
        const n = s.joints.items.len;
        try s.angles.resize(s.gpa, n);
        try s.angle0.resize(s.gpa, n);
        try s.disp0.resize(s.gpa, n);
        for (0..n) |j| {
            const c = s.coordinates(@intCast(j), null);
            s.angles.items[j] = c.angle.v;
            s.angle0.items[j] = c.angle.v;
            s.disp0.items[j] = c.disp.v;
        }
    }

    pub fn dofs(s: *const System) usize {
        return 6 * s.bodies.items.len;
    }

    pub fn rowCount(s: *const System) usize {
        var n: usize = 0;
        for (s.joints.items) |j| n += j.kind.rows();
        for (s.targets.items) |tg| n += tg.rows();
        return n + s.relations.items.len + s.drivers.items.len;
    }

    /// 目标在时刻 t 的残差（对刚体运动量的梯度在 6..12）
    fn targetResidual(s: *const System, tg: target.Target, t: f64, out: []D) void {
        const ground = pose.perturbed(.{ 0, 0, 0 }, pose.identity, null);
        const pb = pose.perturbed(s.bodies.items[tg.body].p, s.bodies.items[tg.body].q, 6);
        const wa = joint.World.of(ground.p, ground.q, tg.worldFrame(t));
        const wb = joint.World.of(pb.p, pb.q, tg.frame);
        joint.residual(if (tg.kind == .point) .ball else .fixed, 0, wa, wb, out);
    }

    /// 驱动行从第几行开始
    pub fn driverRow(s: *const System) usize {
        return s.rowCount() - s.drivers.items.len;
    }

    fn frames(s: *const System, j: joint.Joint) [2]joint.World {
        const pa = if (j.a) |a| pose.perturbed(s.bodies.items[a].p, s.bodies.items[a].q, 0) else pose.perturbed(.{ 0, 0, 0 }, pose.identity, null);
        const pb = pose.perturbed(s.bodies.items[j.b].p, s.bodies.items[j.b].q, 6);
        return .{ joint.World.of(pa.p, pa.q, j.frame_a), joint.World.of(pb.p, pb.q, j.frame_b) };
    }

    /// 关节的转角（按 near 展开；null 不展开）和位移，带对两个刚体运动量的梯度
    fn coordinates(s: *const System, ji: u32, near: ?f64) struct { angle: D, disp: D } {
        const j = s.joints.items[ji];
        const w = s.frames(j);
        const a = joint.angle(w[0], w[1]);
        return .{ .angle = if (near) |n| joint.unwrap(a, n) else a, .disp = joint.displacement(j.kind, w[0], w[1]) };
    }

    /// 关节的 a 侧是不是刚体 body
    fn onBody(a: ?u32, body: u32) bool {
        return if (a) |x| x == body else false;
    }

    /// 把一行对偶数的梯度散到雅可比的列上（关节的 a 在变量 0..6、b 在 6..12）
    pub fn scatter(jac: *nl.Matrix, row: usize, g: [12]f64, j: joint.Joint, k: f64) void {
        if (j.a) |a| for (0..6) |c| {
            jac.ptr(row, 6 * a + c).* += k * g[c];
        };
        for (0..6) |c| jac.ptr(row, 6 * j.b + c).* += k * g[6 + c];
    }

    /// 时刻 t 的残差 phi、雅可比（可选，调用方给 rowCount × dofs、清零由这里做）、残差对时间的偏导（可选，只有驱动行不是 0）
    pub fn eval(s: *const System, t: f64, phi: []f64, jac: ?*nl.Matrix, phi_t: ?[]f64) void {
        if (jac) |m| m.fill(0);
        if (phi_t) |pt| @memset(pt, 0);
        var row: usize = 0;
        var buf: [6]D = undefined;
        for (s.joints.items) |j| {
            const w = s.frames(j);
            const n = j.kind.rows();
            joint.residual(j.kind, j.value, w[0], w[1], buf[0..n]);
            for (buf[0..n], 0..) |r, k| {
                phi[row + k] = r.v;
                if (jac) |m| scatter(m, row + k, r.g, j, 1);
            }
            row += n;
        }
        for (s.targets.items) |tg| {
            const n = tg.rows();
            s.targetResidual(tg, t, buf[0..n]);
            const as_joint: joint.Joint = .{ .kind = .ball, .a = null, .b = tg.body };
            for (buf[0..n], 0..) |r, k| {
                phi[row + k] = r.v;
                if (jac) |m| scatter(m, row + k, r.g, as_joint, 1);
            }
            // 对时间的偏导：轨迹在动，中心差分（同一个刚体姿态）
            if (phi_t) |pt| {
                const dt = 1e-5;
                var hi: [6]D = undefined;
                var lo: [6]D = undefined;
                s.targetResidual(tg, t + dt, hi[0..n]);
                s.targetResidual(tg, t - dt, lo[0..n]);
                for (0..n) |k| pt[row + k] = (hi[k].v - lo[k].v) / (2 * dt);
            }
            row += n;
        }
        for (s.relations.items) |r| {
            const j1 = s.joints.items[r.joint1];
            const c1 = s.coordinates(r.joint1, s.angles.items[r.joint1]);
            const ji2 = if (r.kind == .screw) r.joint1 else r.joint2;
            const j2 = s.joints.items[ji2];
            const c2 = s.coordinates(ji2, s.angles.items[ji2]);
            // 输出坐标 - ratio × 输入坐标（都相对 begin 时的参考）
            const in: D, const in0 = switch (r.kind) {
                .gear, .rack, .screw => .{ c1.angle, s.angle0.items[r.joint1] },
                .linear => .{ c1.disp, s.disp0.items[r.joint1] },
            };
            const out: D, const out0 = switch (r.kind) {
                .gear => .{ c2.angle, s.angle0.items[ji2] },
                .rack, .screw, .linear => .{ c2.disp, s.disp0.items[ji2] },
            };
            phi[row] = (out.v - out0) - r.ratio * (in.v - in0);
            if (jac) |m| {
                scatter(m, row, out.g, j2, 1);
                scatter(m, row, in.g, j1, -r.ratio);
            }
            // 行星架：没装在它上面的关节的转角减去它的转角（换成相对行星架的）
            if (r.carrier) |ci| if (r.kind == .gear) {
                const jc = s.joints.items[ci];
                const k_out: f64 = if (onBody(j2.a, jc.b)) 0 else 1;
                const k_in: f64 = if (onBody(j1.a, jc.b)) 0 else 1;
                const cc = s.coordinates(ci, s.angles.items[ci]).angle;
                const k = -k_out + r.ratio * k_in;
                phi[row] += k * (cc.v - s.angle0.items[ci]);
                if (jac) |m| scatter(m, row, cc.g, jc, k);
            };
            row += 1;
        }
        for (s.drivers.items) |d| {
            const j = s.joints.items[d.joint];
            const c = s.coordinates(d.joint, s.angles.items[d.joint]);
            const v = if (d.coordinate == .angle) c.angle else c.disp;
            phi[row] = v.v - d.motion.at(t);
            if (jac) |m| scatter(m, row, v.g, j, 1);
            if (phi_t) |pt| pt[row] = -d.motion.rateAt(t);
            row += 1;
        }
    }

    /// 按运动量 dx（每个刚体 6 个）挪一步：位置加、姿态左乘 exp(δθ)
    pub fn apply(s: *System, dx: []const f64, k: f64) void {
        for (s.bodies.items, 0..) |*b, i| {
            const d = dx[6 * i ..][0..6];
            b.p += Vec3{ d[0], d[1], d[2] } * pose.splat(k);
            b.q = pose.normalize(pose.mul(pose.exp(Vec3{ d[3], d[4], d[5] } * pose.splat(k)), b.q));
        }
    }

    /// 展开角跟上现在的位置（每次解完调）
    pub fn updateAngles(s: *System) void {
        for (s.joints.items, 0..) |j, ji| if (j.kind.hasAngle()) {
            s.angles.items[ji] = s.coordinates(@intCast(ji), s.angles.items[ji]).angle.v;
        };
    }

    /// 系统的特征长度：各刚体质心离它们平均位置的均方根（至少 1）
    pub fn lengthScale(s: *const System) f64 {
        const n = s.bodies.items.len;
        if (n < 2) return 1;
        var c: Vec3 = .{ 0, 0, 0 };
        for (s.bodies.items) |b| c += b.p;
        c /= pose.splat(@floatFromInt(n));
        var sum: f64 = 0;
        for (s.bodies.items) |b| sum += pose.dot(b.p - c, b.p - c);
        return @max(1, @sqrt(sum / @as(f64, @floatFromInt(n))));
    }

    /// 每行残差的权：角度类的行（关节的方向行、姿态目标的转动行、转角驱动、齿轮关系）乘特征长度 l，都换成长度
    pub fn rowWeights(s: *const System, l: f64, out: []f64) void {
        var row: usize = 0;
        for (s.joints.items) |j| for (0..j.kind.rows()) |k| {
            out[row] = if (joint.angularRow(j.kind, k)) l else 1;
            row += 1;
        };
        for (s.targets.items) |tg| for (0..tg.rows()) |k| {
            out[row] = if (k >= 3) l else 1;
            row += 1;
        };
        for (s.relations.items) |r| {
            out[row] = if (r.kind == .gear) l else 1;
            row += 1;
        }
        for (s.drivers.items) |d| {
            out[row] = if (d.coordinate == .angle) l else 1;
            row += 1;
        }
    }

    /// 解到时刻 t 满足所有约束的位置（牛顿 + 最小范数步：欠约束时只动必须动的）。
    /// 残差按行加权换成同一单位（rowWeights）再比较：角度（弧度）和位置（毫米）混在一起取最大时，转一大步的牛顿步带来的
    /// 几十毫米线性化误差「比 0.6 弧度大」，回溯把它打回去、再也走不动（M7 机甲的肘在 t = 0 要转 35°：实际碰到）。
    /// 行缩放不改牛顿步和最小范数步，只让回溯和收敛判据的单位一致；返回的 residual 是没加权的
    pub fn assemble(s: *System, t: f64) !Status {
        // 有次要的目标、或有目标又有限位：按优先级和限位解（priority.zig）
        if (priority.needed(s)) return priority.assemble(s, t);
        const gpa = s.gpa;
        const m = s.rowCount();
        const n = s.dofs();
        if (m == 0) return .{ .converged = true, .iterations = 0, .residual = 0 };
        var jac = try nl.Matrix.init(gpa, m, n);
        defer jac.deinit(gpa);
        const phi = try gpa.alloc(f64, m);
        defer gpa.free(phi);
        const dx = try gpa.alloc(f64, n);
        defer gpa.free(dx);
        // 回溯线搜索要退回去的姿态和展开角
        const saved = try gpa.alloc(Body, s.bodies.items.len);
        defer gpa.free(saved);
        const saved_angles = try gpa.alloc(f64, s.angles.items.len);
        defer gpa.free(saved_angles);
        var it: usize = 0;
        var res: f64 = 0;
        const w = try gpa.alloc(f64, m);
        defer gpa.free(w);
        s.rowWeights(s.lengthScale(), w);
        const weighted = struct {
            fn eval(sys: *const System, tt: f64, ww: []const f64, ph: []f64, jm: ?*nl.Matrix) f64 {
                sys.eval(tt, ph, jm, null);
                for (ph, ww, 0..) |*x, k, r| {
                    x.* *= k;
                    if (jm) |mm| for (mm.row(r)) |*y| {
                        y.* *= k;
                    };
                }
                return nl.normInf(ph);
            }
        }.eval;
        // 阻尼（Levenberg–Marquardt）：0 是纯牛顿最小范数步；回溯得走很短、或者怎么走都不降时加阻尼（步子偏向梯度方向、总能降），
        // 顺利时再减回去（原来走不降时也硬接受最短的那一步，在原地乱走）
        var mu: f64 = 0;
        // 弦牛顿：分解好的雅可比留着接着用，收缩变差（新残差没降到 1/4 以下）才重求雅可比、重新分解；
        // 复用时也不求雅可比（对偶数求导）。调试构建下一帧要 2～3 次稠密 QR，是算例的大头（M7 机甲每帧 40 ms 一次）
        // 上一次的分解接着用（维数对得上时），用完留给下一次
        var fact: ?nl.MinNorm = s.chord;
        s.chord = null;
        if (fact) |*f| if (f.rows() != m or f.cols() != n) {
            f.deinit(gpa);
            fact = null;
        };
        defer s.chord = fact;
        var refresh = fact == null;
        while (it < 100) : (it += 1) {
            const need = refresh or fact == null or mu != 0;
            res = weighted(s, t, w, phi, if (need) &jac else null);
            if (res < 1e-10) break;
            for (phi) |*x| x.* = -x.*;
            if (mu == 0) {
                if (need) {
                    if (fact) |*f| f.deinit(gpa);
                    fact = null;
                    fact = try nl.MinNorm.init(gpa, jac, 1e-10);
                }
                fact.?.solve(phi, dx);
            } else try dampedStep(gpa, &jac, phi, mu, dx);
            // 回溯：走完残差反而变大（接近奇异的位置，膝几乎伸直时一步跳飞：实际碰到）就退回去、步长减半
            @memcpy(saved, s.bodies.items);
            @memcpy(saved_angles, s.angles.items);
            var k: f64 = 1;
            var better = false;
            var after: f64 = res;
            while (k >= 1.0 / 64.0) : (k /= 2) {
                s.apply(dx, k);
                s.updateAngles();
                after = weighted(s, t, w, phi, null);
                if (after < res) {
                    better = true;
                    break;
                }
                @memcpy(s.bodies.items, saved);
                @memcpy(s.angles.items, saved_angles);
            }
            refresh = !(better and k == 1 and after < 0.25 * res);
            // 用旧分解走不降：先换新的雅可比再说，不急着加阻尼
            if (!better and !need) continue;
            if (better and k == 1) {
                mu = if (mu < 1e-12) 0 else mu / 10;
            } else if (!better or k < 1.0 / 8.0) {
                if (mu == 0) {
                    // 初值按 J Jᵀ 对角的平均
                    var sum: f64 = 0;
                    for (jac.data) |x| sum += x * x;
                    mu = 1e-4 * sum / @as(f64, @floatFromInt(m));
                } else mu *= 10;
            }
        }
        const converged = res < 1e-8;
        // 报告没加权的残差（弧度、长度各是各的）
        s.eval(t, phi, null, null);
        return .{ .converged = converged, .iterations = it, .residual = nl.normInf(phi) };
    }

    /// 阻尼最小二乘的一步：dx = Jᵀ (J Jᵀ + μ I)⁻¹ rhs
    fn dampedStep(gpa: Allocator, jac: *const nl.Matrix, rhs: []const f64, mu: f64, dx: []f64) !void {
        const m = jac.rows;
        const n = jac.cols;
        var a = try nl.Matrix.init(gpa, m, m);
        defer a.deinit(gpa);
        for (0..m) |r| for (r..m) |c| {
            var sum: f64 = if (r == c) mu else 0;
            for (0..n) |k| sum += jac.at(r, k) * jac.at(c, k);
            a.ptr(r, c).* = sum;
            a.ptr(c, r).* = sum;
        };
        var mn = try nl.MinNorm.init(gpa, a, 1e-14);
        defer mn.deinit(gpa);
        const y = try gpa.alloc(f64, m);
        defer gpa.free(y);
        mn.solve(rhs, y);
        for (dx, 0..) |*d, k| {
            var sum: f64 = 0;
            for (0..m) |r| sum += jac.at(r, k) * y[r];
            d.* = sum;
        }
    }

    /// 时刻 t 的速度（满足约束的最小范数解：J v = -∂Φ/∂t），写进各刚体的 v、w
    pub fn velocities(s: *System, t: f64) !void {
        const gpa = s.gpa;
        const m = s.rowCount();
        const n = s.dofs();
        const v = try gpa.alloc(f64, n);
        defer gpa.free(v);
        @memset(v, 0);
        if (m > 0) {
            var jac = try nl.Matrix.init(gpa, m, n);
            defer jac.deinit(gpa);
            const phi = try gpa.alloc(f64, 2 * m);
            defer gpa.free(phi);
            s.eval(t, phi[0..m], &jac, phi[m..]);
            for (phi[m..]) |*x| x.* = -x.*;
            var mn = try nl.MinNorm.init(gpa, jac, 1e-10);
            defer mn.deinit(gpa);
            mn.solve(phi[m..], v);
        }
        for (s.bodies.items, 0..) |*b, i| {
            b.v = .{ v[6 * i], v[6 * i + 1], v[6 * i + 2] };
            b.w = .{ v[6 * i + 3], v[6 * i + 4], v[6 * i + 5] };
        }
    }

    /// 自由度：刚体的 6 × 个数 - 约束雅可比的秩（drivers = false 时不算驱动：机构本身能动几个方向）
    pub fn degreesOfFreedom(s: *const System, t: f64, drivers: bool) !usize {
        const gpa = s.gpa;
        const m = s.rowCount();
        const n = s.dofs();
        if (m == 0) return n;
        var jac = try nl.Matrix.init(gpa, m, n);
        defer jac.deinit(gpa);
        const phi = try gpa.alloc(f64, m);
        defer gpa.free(phi);
        s.eval(t, phi, &jac, null);
        if (!drivers) jac.rows = s.driverRow();
        var mn = try nl.MinNorm.init(gpa, jac, 1e-9);
        defer mn.deinit(gpa);
        jac.rows = m;
        return n - mn.rank();
    }

    /// 关节的转角（展开的）和位移
    pub fn jointCoordinates(s: *const System, ji: u32) struct { angle: f64, displacement: f64 } {
        const c = s.coordinates(ji, if (ji < s.angles.items.len) s.angles.items[ji] else null);
        return .{ .angle = c.angle.v, .displacement = c.disp.v };
    }

    /// 动能 + 重力势能
    pub fn energy(s: *const System) f64 {
        var e: f64 = 0;
        for (s.bodies.items) |b| {
            const iw = pose.worldInertia(b.q, b.inertia);
            e += 0.5 * b.mass * pose.dot(b.v, b.v) + 0.5 * pose.dot(b.w, pose.mat3Mul(iw, b.w)) - b.mass * pose.dot(s.gravity, b.p);
        }
        return e;
    }
};

// ─── 测试：运动学 ───

const testing = std.testing;
const y_axis: [3]f64 = .{ 0, 1, 0 };

/// 平面四连杆（xz 平面里、转轴都沿 y）：机架 a=4、曲柄 b=1（被驱动）、连杆 c=3.5、摇杆 d=3（格拉晓夫曲柄摇杆）
fn fourBar(s: *System) !void {
    // 曲柄绕原点、摇杆绕 (4, 0, 0)；刚体的参考点放在杆的中点
    const crank = try s.addBody(.{ .p = .{ 0.5, 0, 0 } });
    const coupler = try s.addBody(.{ .p = .{ 2.5, 0, 1.2 } });
    const rocker = try s.addBody(.{ .p = .{ 4, 0, 1.5 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = crank, .frame_a = .at(.{ 0, 0, 0 }, y_axis), .frame_b = .at(.{ -0.5, 0, 0 }, y_axis) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = crank, .b = coupler, .frame_a = .at(.{ 0.5, 0, 0 }, y_axis), .frame_b = .at(.{ -1.75, 0, 0 }, y_axis) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = coupler, .b = rocker, .frame_a = .at(.{ 1.75, 0, 0 }, y_axis), .frame_b = .at(.{ 0, 0, 1.5 }, y_axis) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = rocker, .frame_a = .at(.{ 4, 0, 0 }, y_axis), .frame_b = .at(.{ 0, 0, -1.5 }, y_axis) });
}

test "运动学：两节手臂（肩、肘绕 y 转，毫米尺度）t = 0 时肘要一下转 35°，解得出" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const torso = try s.addBody(.{ .p = .{ 0, 0, 2400 } });
    const upper = try s.addBody(.{ .p = .{ 0, -470, 2300 } });
    const fore = try s.addBody(.{ .p = .{ 0, -470, 1680 } });
    _ = try s.addJoint(.{ .kind = .fixed, .a = null, .b = torso, .frame_a = .{ .origin = .{ 0, 0, 2400 } } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = torso, .b = upper, .frame_a = .at(.{ 0, -470, 200 }, .{ 0, 1, 0 }), .frame_b = .at(.{ 0, 0, 300 }, .{ 0, 1, 0 }) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = upper, .b = fore, .frame_a = .at(.{ 0, 0, -300 }, .{ 0, 1, 0 }), .frame_b = .at(.{ 0, 0, 320 }, .{ 0, 1, 0 }) });
    try s.begin();
    try testing.expect((try s.assemble(0)).converged);
    try s.addDriver(.{ .joint = 1, .motion = .{ .value = s.jointCoordinates(1).angle, .amplitude = std.math.degreesToRadians(40.0), .frequency = 0.5, .phase = std.math.pi } });
    try s.addDriver(.{ .joint = 2, .motion = .{ .value = s.jointCoordinates(2).angle, .amplitude = std.math.degreesToRadians(35.0), .frequency = 0.5, .phase = std.math.pi / 2.0 } });
    try s.begin();
    // 原来按无穷范数比弧度和毫米，转 35° 的牛顿步被几十毫米的线性化误差打回去，卡在 2°
    const st = try s.assemble(0);
    try testing.expect(st.converged);
    try testing.expectApproxEqAbs(std.math.degreesToRadians(35.0), s.jointCoordinates(2).angle - s.angle0.items[2], 1e-9);
}

test "运动学：四连杆（三维里全是转动关节，约束冗余）自由度 1，驱动曲柄转一整圈，各点始终闭合、摇杆长度不变" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    try fourBar(&s);
    try s.begin();
    // 先装配（初始位置是随手放的）
    try testing.expect((try s.assemble(0)).converged);
    try testing.expectEqual(@as(usize, 1), try s.degreesOfFreedom(0, false));
    try s.addDriver(.{ .joint = 0, .motion = .{ .value = s.jointCoordinates(0).angle, .rate = std.math.tau } });
    try s.begin();
    try testing.expectEqual(@as(usize, 0), try s.degreesOfFreedom(0, true));
    var t: f64 = 0;
    while (t <= 1.0001) : (t += 0.02) {
        const st = try s.assemble(t);
        try testing.expect(st.converged);
    }
    // 一整圈后曲柄的展开角多了 2π
    try testing.expectApproxEqAbs(s.angle0.items[0] + std.math.tau, s.jointCoordinates(0).angle, 1e-6);
    // 摇杆的上端到曲柄端的距离 = 连杆长
    const crank_tip = s.bodies.items[0].p + pose.rotate(s.bodies.items[0].q, .{ 0.5, 0, 0 });
    const rocker_top = s.bodies.items[2].p + pose.rotate(s.bodies.items[2].q, .{ 0, 0, 1.5 });
    try testing.expectApproxEqAbs(@as(f64, 3.5), pose.len(rocker_top - crank_tip), 1e-6);
}

test "运动学：曲柄滑块的滑块位置和解析式 x = r cosθ + sqrt(l² - r² sin²θ) 一致；速度和数值差分一致" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const r = 1.0;
    const l = 3.0;
    const crank = try s.addBody(.{ .p = .{ 0.5, 0, 0 } });
    const rod = try s.addBody(.{ .p = .{ 2.5, 0, 0 } });
    const slider = try s.addBody(.{ .p = .{ 4, 0, 0 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = crank, .frame_a = .at(.{ 0, 0, 0 }, y_axis), .frame_b = .at(.{ -0.5, 0, 0 }, y_axis) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = crank, .b = rod, .frame_a = .at(.{ 0.5, 0, 0 }, y_axis), .frame_b = .at(.{ -1.5, 0, 0 }, y_axis) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = rod, .b = slider, .frame_a = .at(.{ 1.5, 0, 0 }, y_axis), .frame_b = .at(.{ 0, 0, 0 }, y_axis) });
    // 滑块沿 x 轴（滑动关节的 z 轴是 x）
    _ = try s.addJoint(.{ .kind = .slider, .a = null, .b = slider, .frame_a = .at(.{ 0, 0, 0 }, .{ 1, 0, 0 }), .frame_b = .at(.{ 0, 0, 0 }, .{ 1, 0, 0 }) });
    try s.addDriver(.{ .joint = 0, .motion = .{ .rate = 2 } });
    try s.begin();
    var prev: ?f64 = null;
    var t: f64 = 0;
    const dt = 1e-3;
    while (t < 2) : (t += dt) {
        try testing.expect((try s.assemble(t)).converged);
        try s.velocities(t);
        const theta = 2 * t;
        const x = r * @cos(theta) + @sqrt(l * l - r * r * @sin(theta) * @sin(theta));
        try testing.expectApproxEqAbs(x, s.bodies.items[2].p[0], 1e-6);
        if (prev) |px| try testing.expectApproxEqAbs((x - px) / dt, s.bodies.items[2].v[0], 0.02);
        prev = x;
    }
}

test "运动学：齿轮（-2）和齿条关系；关节坐标按比例" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const g1 = try s.addBody(.{});
    const g2 = try s.addBody(.{ .p = .{ 3, 0, 0 } });
    const rack = try s.addBody(.{ .p = .{ 0, 0, -1 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = g1, .frame_a = .at(.{ 0, 0, 0 }, y_axis), .frame_b = .at(.{ 0, 0, 0 }, y_axis) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = g2, .frame_a = .at(.{ 3, 0, 0 }, y_axis), .frame_b = .at(.{ 0, 0, 0 }, y_axis) });
    _ = try s.addJoint(.{ .kind = .slider, .a = null, .b = rack, .frame_a = .at(.{ 0, 0, -1 }, .{ 1, 0, 0 }), .frame_b = .at(.{ 0, 0, 0 }, .{ 1, 0, 0 }) });
    try s.addRelation(.{ .kind = .gear, .joint1 = 0, .joint2 = 1, .ratio = -2 });
    try s.addRelation(.{ .kind = .rack, .joint1 = 0, .joint2 = 2, .ratio = 0.5 });
    try s.addDriver(.{ .joint = 0, .motion = .{ .rate = 1 } });
    try s.begin();
    try testing.expectEqual(@as(usize, 0), try s.degreesOfFreedom(0, true));
    var t: f64 = 0;
    while (t <= 5) : (t += 0.05) _ = try s.assemble(t);
    const a1 = s.jointCoordinates(0).angle - s.angle0.items[0];
    try testing.expectApproxEqAbs(@as(f64, 5), a1, 1e-6);
    try testing.expectApproxEqAbs(-2 * a1, s.jointCoordinates(1).angle - s.angle0.items[1], 1e-6);
    try testing.expectApproxEqAbs(0.5 * a1, s.jointCoordinates(2).displacement - s.disp0.items[2], 1e-6);
}

test "运动学：苏格兰轭（曲柄的销在轭的竖槽里，销槽配合）轭的位置 = r cosθ" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const crank = try s.addBody(.{});
    const yoke = try s.addBody(.{ .p = .{ 0.8, 0, 0.3 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = crank, .frame_a = .at(.{ 0, 0, 0 }, y_axis), .frame_b = .at(.{ 0, 0, 0 }, y_axis) });
    _ = try s.addJoint(.{ .kind = .slider, .a = null, .b = yoke, .frame_a = .at(.{ 0, 0, 0 }, .{ 1, 0, 0 }), .frame_b = .at(.{ 0, 0, 0 }, .{ 1, 0, 0 }) });
    // 槽在轭上沿 z、销轴沿 y；销在曲柄上半径 1 处
    _ = try s.addJoint(.{ .kind = .pin_slot, .a = yoke, .b = crank, .frame_a = .atX(.{ 0, 0, 0 }, y_axis, .{ 0, 0, 1 }), .frame_b = .at(.{ 1, 0, 0 }, y_axis) });
    try s.begin();
    try testing.expect((try s.assemble(0)).converged);
    try testing.expectEqual(@as(usize, 1), try s.degreesOfFreedom(0, false));
    try s.addDriver(.{ .joint = 0, .motion = .{ .value = s.jointCoordinates(0).angle, .rate = 1 } });
    try s.begin();
    const th0 = s.jointCoordinates(0).angle;
    var t: f64 = 0;
    while (t <= 6.3) : (t += 0.05) {
        try testing.expect((try s.assemble(t)).converged);
        // 绕 +y 转 θ：x 轴转到 (cosθ, 0, -sinθ)
        try testing.expectApproxEqAbs(@cos(th0 + t), s.bodies.items[yoke].p[0], 1e-7);
        // 销在槽上的位置（沿槽）= 销的 z
        try testing.expectApproxEqAbs(-@sin(th0 + t), s.jointCoordinates(2).displacement, 1e-7);
    }
}

test "运动学：行星齿轮（太阳轮 20、行星轮 10、齿圈 40 固定）行星架转速 = 太阳轮 × 20 / 60，行星轮相对行星架 × -4/3" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const z: [3]f64 = .{ 0, 0, 1 };
    const sun = try s.addBody(.{});
    const carrier = try s.addBody(.{});
    const ring = try s.addBody(.{});
    const planet = try s.addBody(.{ .p = .{ 15, 0, 0 } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = sun, .frame_a = .at(.{ 0, 0, 0 }, z), .frame_b = .at(.{ 0, 0, 0 }, z) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = carrier, .frame_a = .at(.{ 0, 0, 0 }, z), .frame_b = .at(.{ 0, 0, 0 }, z) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = ring, .frame_a = .at(.{ 0, 0, 0 }, z), .frame_b = .at(.{ 0, 0, 0 }, z) });
    _ = try s.addJoint(.{ .kind = .revolute, .a = carrier, .b = planet, .frame_a = .at(.{ 15, 0, 0 }, z), .frame_b = .at(.{ 0, 0, 0 }, z) });
    try s.addRelation(.{ .kind = .gear, .joint1 = 0, .joint2 = 3, .ratio = -2, .carrier = 1 });
    try s.addRelation(.{ .kind = .gear, .joint1 = 2, .joint2 = 3, .ratio = 4, .carrier = 1 });
    try s.addDriver(.{ .joint = 0, .motion = .{ .rate = 1 } });
    try s.addDriver(.{ .joint = 2, .motion = .{} });
    try s.begin();
    try testing.expectEqual(@as(usize, 0), try s.degreesOfFreedom(0, true));
    var t: f64 = 0;
    while (t <= 3) : (t += 0.05) try testing.expect((try s.assemble(t)).converged);
    const sun_a = s.jointCoordinates(0).angle - s.angle0.items[0];
    try testing.expectApproxEqAbs(@as(f64, 3), sun_a, 1e-6);
    try testing.expectApproxEqAbs(sun_a / 3, s.jointCoordinates(1).angle - s.angle0.items[1], 1e-6);
    try testing.expectApproxEqAbs(-sun_a * 4 / 3, s.jointCoordinates(3).angle - s.angle0.items[3], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 0), s.jointCoordinates(2).angle - s.angle0.items[2], 1e-9);
}

test "运动学：角度配合把杆的轴定在和竖直方向成 60°，平行配合让两根轴平行" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const rod = try s.addBody(.{ .q = pose.axisAngle(.{ 1, 0, 0 }, 0.2) });
    const other = try s.addBody(.{ .p = .{ 3, 0, 0 }, .q = pose.axisAngle(.{ 0, 1, 0 }, 0.5) });
    _ = try s.addJoint(.{ .kind = .ball, .a = null, .b = rod });
    _ = try s.addJoint(.{ .kind = .angle, .a = null, .b = rod, .value = std.math.pi / 3.0 });
    _ = try s.addJoint(.{ .kind = .ball, .a = null, .b = other, .frame_a = .{ .origin = .{ 3, 0, 0 } } });
    _ = try s.addJoint(.{ .kind = .parallel, .a = rod, .b = other });
    try s.begin();
    try testing.expect((try s.assemble(0)).converged);
    const zr = pose.rotate(s.bodies.items[rod].q, .{ 0, 0, 1 });
    const zo = pose.rotate(s.bodies.items[other].q, .{ 0, 0, 1 });
    try testing.expectApproxEqAbs(@as(f64, 0.5), zr[2], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1), pose.dot(zr, zo), 1e-9);
}
