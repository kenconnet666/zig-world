//! 关节（配合）、关系、驱动的定义和约束残差。
//! 关节连两个刚体（a 是 null 时连地面），各在自己身上给一个坐标系（原点 + 转动，z 轴是关节轴）；残差按两个坐标系在世界里的
//! 位置和轴写（同 Onshape 的配合坐标系、FreeCAD 装配的关节；只读算法，没有拷代码）：
//!
//! | 种类 | 约束 | 行数 | 留下的自由度 |
//! |---|---|---|---|
//! | fixed | 原点重合 + 三轴对齐 | 6 | 0 |
//! | revolute | 原点重合 + z 轴平行 | 5 | 绕 z 转 |
//! | cylindrical | b 的原点在 a 的 z 轴上 + z 轴平行 | 4 | 绕 z 转、沿 z 移 |
//! | slider | 同圆柱 + x 轴不转 | 5 | 沿 z 移 |
//! | ball | 原点重合 | 3 | 三个转动 |
//! | universal | 原点重合 + a 的 z 轴和 b 的 z 轴保持垂直（十字轴） | 4 | 绕两根轴转（踝、腕） |
//! | planar | b 的原点在 a 的 xy 平面上 + z 轴平行 | 3 | 平面内移动和绕 z 转 |
//! | distance | 两个原点的距离 | 1 | 五个 |
//! | pin_slot | b 的原点在 a 的 x 轴（槽）上 + z 轴平行 | 4 | 沿槽移、绕 z 转（销槽） |
//! | parallel | z 轴平行 | 2 | 三个移动、绕 z 转 |
//! | perpendicular | z 轴垂直 | 1 | 五个 |
//! | angle | z 轴的夹角等于 value | 1 | 五个 |
//!
//! 关节坐标：转角（b 的 x 轴在 a 的 xy 平面里相对 a 的 x 轴转过的角，绕 a 的 z 正向）、位移（b 的原点沿 a 的 z 轴；
//! 销槽沿 a 的 x 轴，即槽的方向）。皮带传动就是传动比为正的 gear 关系。
//! 关系（齿轮、齿条、螺旋、线性）和驱动按关节坐标写。转角用展开的值（跨过 ±π 接着累加），关系的传动比对整圈也成立。
const std = @import("std");
const pose = @import("pose.zig");
const Vec3 = pose.Vec3;
const Quat = pose.Quat;
const D = pose.D;
const V = pose.V;

/// 刚体上的坐标系（刚体本体系里）：原点和转动（z 轴是关节轴）
pub const Frame = struct {
    origin: [3]f64 = .{ 0, 0, 0 },
    rotation: Quat = pose.identity,

    /// 原点 + z 轴方向（x 轴取最小转动带过去的）
    pub fn at(origin: [3]f64, axis: [3]f64) Frame {
        const z: Vec3 = axis;
        return .{ .origin = origin, .rotation = pose.fromTo(.{ 0, 0, 1 }, z / pose.splat(pose.len(z))) };
    }

    /// 原点 + z 轴 + x 轴的大致方向（投到垂直于 z 的平面上；和 z 平行时同 at）：销槽的槽、要定住转角零点的地方用
    pub fn atX(origin: [3]f64, axis: [3]f64, x_hint: [3]f64) Frame {
        const f = at(origin, axis);
        const z: Vec3 = pose.rotate(f.rotation, .{ 0, 0, 1 });
        const h: Vec3 = x_hint;
        const xp = h - z * pose.splat(pose.dot(h, z));
        if (pose.len(xp) < 1e-12) return f;
        const x0 = pose.rotate(f.rotation, .{ 1, 0, 0 });
        const ang = std.math.atan2(pose.dot(pose.cross(x0, xp), z), pose.dot(x0, xp));
        return .{ .origin = origin, .rotation = pose.normalize(pose.mul(pose.axisAngle(z, ang), f.rotation)) };
    }
};

pub const Kind = enum {
    fixed,
    revolute,
    cylindrical,
    slider,
    ball,
    universal,
    planar,
    distance,
    pin_slot,
    parallel,
    perpendicular,
    angle,

    pub fn rows(k: Kind) usize {
        return switch (k) {
            .fixed => 6,
            .revolute, .slider => 5,
            .cylindrical, .universal, .pin_slot => 4,
            .ball, .planar => 3,
            .parallel => 2,
            .distance, .perpendicular, .angle => 1,
        };
    }

    /// 有转角坐标的（能被驱动转动、能接齿轮）
    pub fn hasAngle(k: Kind) bool {
        return k == .revolute or k == .cylindrical or k == .pin_slot;
    }

    /// 有位移坐标的
    pub fn hasDisplacement(k: Kind) bool {
        return k == .slider or k == .cylindrical or k == .pin_slot;
    }
};

pub const Joint = struct {
    name: []const u8 = "",
    kind: Kind,
    /// 刚体下标；null 是地面
    a: ?u32,
    b: u32,
    frame_a: Frame = .{},
    frame_b: Frame = .{},
    /// distance 的距离、angle 的夹角（弧度）
    value: f64 = 0,
};

/// 关节坐标在世界里的样子：两个坐标系的原点和三根轴（对偶数）
pub const World = struct {
    o: V,
    x: V,
    y: V,
    z: V,

    pub fn of(p: V, q: pose.DQuat, f: Frame) World {
        const qq = pose.dmul(q, pose.dquat(f.rotation));
        return .{
            .o = p.add(pose.drotate(q, V.c(f.origin))),
            .x = pose.drotate(qq, V.c(.{ 1, 0, 0 })),
            .y = pose.drotate(qq, V.c(.{ 0, 1, 0 })),
            .z = pose.drotate(qq, V.c(.{ 0, 0, 1 })),
        };
    }
};

/// 关节的残差（out 长度 = kind.rows()）
pub fn residual(kind: Kind, value: f64, a: World, b: World, out: []D) void {
    const d = b.o.sub(a.o);
    switch (kind) {
        .fixed => {
            out[0] = d.x;
            out[1] = d.y;
            out[2] = d.z;
            out[3] = b.z.dot(a.x);
            out[4] = b.z.dot(a.y);
            out[5] = b.x.dot(a.y);
        },
        .revolute => {
            out[0] = d.x;
            out[1] = d.y;
            out[2] = d.z;
            out[3] = b.z.dot(a.x);
            out[4] = b.z.dot(a.y);
        },
        .cylindrical => {
            out[0] = d.dot(a.x);
            out[1] = d.dot(a.y);
            out[2] = b.z.dot(a.x);
            out[3] = b.z.dot(a.y);
        },
        .slider => {
            out[0] = d.dot(a.x);
            out[1] = d.dot(a.y);
            out[2] = b.z.dot(a.x);
            out[3] = b.z.dot(a.y);
            out[4] = b.x.dot(a.y);
        },
        .ball => {
            out[0] = d.x;
            out[1] = d.y;
            out[2] = d.z;
        },
        .universal => {
            out[0] = d.x;
            out[1] = d.y;
            out[2] = d.z;
            out[3] = b.z.dot(a.z);
        },
        .planar => {
            out[0] = d.dot(a.z);
            out[1] = b.z.dot(a.x);
            out[2] = b.z.dot(a.y);
        },
        .distance => out[0] = d.length().subC(value),
        .pin_slot => {
            out[0] = d.dot(a.y);
            out[1] = d.dot(a.z);
            out[2] = b.z.dot(a.x);
            out[3] = b.z.dot(a.y);
        },
        .parallel => {
            out[0] = b.z.dot(a.x);
            out[1] = b.z.dot(a.y);
        },
        .perpendicular => out[0] = b.z.dot(a.z),
        // cos 在 0 和 π 附近导数为 0（夹角是 0 / 180° 时用 parallel），其余角度的行都是满秩的
        .angle => out[0] = b.z.dot(a.z).subC(@cos(value)),
    }
}

/// 残差的第 row 行是不是无量纲的（轴的点积，相当于角度）；其余的是长度（位置、距离）
pub fn angularRow(kind: Kind, row: usize) bool {
    return switch (kind) {
        .fixed, .revolute, .universal => row >= 3,
        .cylindrical, .slider, .pin_slot => row >= 2,
        .planar => row >= 1,
        .parallel, .perpendicular, .angle => true,
        .ball, .distance => false,
    };
}

/// 转角（没展开，在 (-π, π]）
pub fn angle(a: World, b: World) D {
    return D.atan2(b.x.dot(a.y), b.x.dot(a.x));
}

/// 摆角：b 的 z 轴偏离 a 的 z 轴的角度，[0, π]（摆开是 0 时梯度没定义，只在越过限位时用）
pub fn swing(a: World, b: World) D {
    return D.atan2(a.z.cross(b.z).length(), a.z.dot(b.z));
}

/// 扭转角：相对转动（a 系里 m_ij = a_i · b_j）做摆动-扭转分解后绕 z 的那部分，(-π, π]。
/// 四元数里只留 w、z 两个分量就是扭转，转角 2·atan2(z, w)；4wz = m10 - m01、4w² = 1 + m00 + m11 + m22（摆角 180° 时没定义）。
/// 纯扭转时就是它本身，叠上摆动不变（测试里对过）
pub fn twist(a: World, b: World) D {
    const num = a.y.dot(b.x).sub(a.x.dot(b.y));
    const den = a.x.dot(b.x).add(a.y.dot(b.y)).add(a.z.dot(b.z)).addC(1);
    return D.atan2(num, den).scale(2);
}

/// 摆动-扭转限位（M5，球关节这类绕一点转的：人形的肩、髋）：扭转轴是两边配合坐标系的 z 轴（自己定的：和其余关节的轴一致；
/// Jolt 的 SwingTwist 用 x 轴）。b 的 z 轴偏离 a 的 z 轴不超过 swing（圆锥），绕 z 的扭转在 [twist_lower, twist_upper]（弧度）。
/// 只在动力学里起作用：越过时加一行很硬的软约束推回来（同作用器的限位）
pub const SwingTwist = struct {
    joint: u32,
    swing: ?f64 = null,
    twist_lower: ?f64 = null,
    twist_upper: ?f64 = null,
    stiffness: f64 = 1e6,
    damping: f64 = 1e3,
};

/// 位移：b 的原点沿 a 的 z 轴（销槽沿 a 的 x 轴）
pub fn displacement(kind: Kind, a: World, b: World) D {
    return b.o.sub(a.o).dot(if (kind == .pin_slot) a.x else a.z);
}

/// 把没展开的角挪到离 near 最近的那一圈（导数不变）
pub fn unwrap(theta: D, near: f64) D {
    const k = @round((near - theta.v) / std.math.tau);
    return theta.addC(k * std.math.tau);
}

/// 关系：两个关节坐标的线性关系（同 Onshape 的关系、FreeCAD 装配的齿轮 / 齿条 / 螺旋 / 皮带）
pub const Relation = struct {
    pub const Kind = enum {
        /// 关节 2 的转角 = ratio × 关节 1 的转角（外啮合的齿轮 ratio 是负的齿数比，皮带是正的）
        gear,
        /// 关节 2 的位移 = ratio × 关节 1 的转角（ratio 是每弧度的行程 = 齿轮的节圆半径）
        rack,
        /// 同一个圆柱关节的位移 = ratio × 转角（ratio = 导程 / 2π）
        screw,
        /// 关节 2 的位移 = ratio × 关节 1 的位移
        linear,
    };
    kind: Relation.Kind,
    joint1: u32,
    /// screw 不用
    joint2: u32 = 0,
    ratio: f64,
    /// 行星架（gear 用）：这个关节转的东西是行星架。两个转角都换成相对行星架的再按比例：不装在行星架上的关节
    /// （太阳轮、齿圈）减去行星架的转角，装在行星架上的（行星轮）本来就是相对的。
    /// 太阳轮 → 行星轮 ratio = -Ns / Np，齿圈 → 行星轮 ratio = Nr / Np（内啮合同向）
    carrier: ?u32 = null,
};

/// 驱动：关节坐标随时间的规律 value + rate·t + amplitude·sin(2π·frequency·t + phase)。
/// ease > 0 时开头 ease 秒里渐入：起点位置不变（value + amplitude·sin(phase)），变化量乘 C² 的包络 6u⁵ - 15u⁴ + 10u³，
/// 速度、加速度从 0 开始（没有时 t = 0 就带着速度动，等于无穷大的加速度：M7 机甲一开始挥臂就把 ZMP 推出脚外）
pub const Motion = struct {
    value: f64 = 0,
    rate: f64 = 0,
    amplitude: f64 = 0,
    frequency: f64 = 0,
    phase: f64 = 0,
    ease: f64 = 0,

    /// 不算渐入时相对起点的变化量和它的导数
    fn change(m: Motion, t: f64) [2]f64 {
        const w = std.math.tau * m.frequency;
        return .{ m.rate * t + m.amplitude * (@sin(w * t + m.phase) - @sin(m.phase)), m.rate + m.amplitude * w * @cos(w * t + m.phase) };
    }
    /// 渐入的包络和它的导数
    fn envelope(m: Motion, t: f64) [2]f64 {
        if (m.ease <= 0 or t >= m.ease) return .{ 1, 0 };
        if (t <= 0) return .{ 0, 0 };
        const u = t / m.ease;
        return .{ u * u * u * (10 - 15 * u + 6 * u * u), 30 * u * u * (1 - u) * (1 - u) / m.ease };
    }

    pub fn at(m: Motion, t: f64) f64 {
        const c = m.change(t);
        return m.value + m.amplitude * @sin(m.phase) + m.envelope(t)[0] * c[0];
    }
    /// 对时间的导数
    pub fn rateAt(m: Motion, t: f64) f64 {
        const c = m.change(t);
        const e = m.envelope(t);
        return e[1] * c[0] + e[0] * c[1];
    }
};

pub const Coordinate = enum { angle, displacement };

pub const Driver = struct {
    joint: u32,
    /// 驱动哪个坐标（圆柱关节两个都能驱动）
    coordinate: Coordinate = .angle,
    motion: Motion,
};

/// 作用器：按关节坐标给力（动力学用；运动学不管它）。力 / 力矩沿关节坐标的正向：
///   f = -stiffness (q - rest) - damping q̇ + force + kp (target(t) - q) + kd (target'(t) - q̇)，再夹到 ±max_effort；
/// 越过限位（lower / upper）时另加一个很硬的弹簧阻尼把它推回来（软限位，自己定的：比不等式约束简单、稳）
pub const Actuator = struct {
    joint: u32,
    coordinate: Coordinate = .angle,
    stiffness: f64 = 0,
    damping: f64 = 0,
    rest: f64 = 0,
    force: f64 = 0,
    /// PD 跟踪：kp = kd = 0 时不跟踪
    target: Motion = .{},
    kp: f64 = 0,
    kd: f64 = 0,
    /// 最大出力（≤ 0 是不限）；只限弹簧、恒力、PD 这几项，不限限位
    max_effort: f64 = 0,
    lower: ?f64 = null,
    upper: ?f64 = null,
    /// 限位的刚度和阻尼
    limit_stiffness: f64 = 1e6,
    limit_damping: f64 = 1e3,

    /// 坐标 q、速度 qd、时刻 t 时的力
    pub fn effort(a: Actuator, q: f64, qd: f64, t: f64) f64 {
        var f = -a.stiffness * (q - a.rest) - a.damping * qd + a.force;
        if (a.kp != 0 or a.kd != 0) f += a.kp * (a.target.at(t) - q) + a.kd * (a.target.rateAt(t) - qd);
        if (a.max_effort > 0) f = std.math.clamp(f, -a.max_effort, a.max_effort);
        if (a.lower) |lo| if (q < lo) {
            f += a.limit_stiffness * (lo - q) - a.limit_damping * @min(qd, 0);
        };
        if (a.upper) |hi| if (q > hi) {
            f += a.limit_stiffness * (hi - q) - a.limit_damping * @max(qd, 0);
        };
        return f;
    }
};

/// 姿态伺服（动力学用）：把 b 相对 a（null 是世界）的转动拉向参考 rel(t)（a 坐标系里 b 的朝向，等间隔的采样，球面插值），
/// 转角误差的三个分量各一行软约束（同作用器的 PD：kp、kd 隐式地解，刚性的增益也稳）。
/// 关节伺服用它（动力学步行：运动学解出各关节两边的相对转动当参考）：球关节、万向节、转动关节一样处理（自己定的：
/// 作用器只管一个关节坐标，球关节三个转动管不了）；关节已经锁住的方向上参考和实际一致，那几行不出力。只有内力（两边等值反向的力矩）
/// ，和电机一样，不会凭空把骨盆托住
pub const Servo = struct {
    a: ?u32,
    b: u32,
    t0: f64 = 0,
    dt: f64,
    rel: []const Quat,
    kp: f64,
    kd: f64,
    /// 前馈力矩（和 rel 同样的采样，a 的本体系，加在 b 上、a 上反向）：参考动作的逆动力学给的关节力矩（计算力矩法），
    /// PD 只纠偏差；没有前馈时伺服要等偏差出来才出力，重心转移跟不上、抬脚时翻倒（两足实际碰到）
    torque: []const [3]f64 = &.{},
    /// 叠在参考上的转动（b 的本体系，右乘）：上层每步按反馈改（动力学步行的踝策略：着地脚俯仰 / 侧摆一点把压力中心挪过去）
    offset: Quat = pose.identity,

    /// 时刻 t 的前馈力矩（线性插值，范围外取两端）
    pub fn torqueAt(sv: Servo, t: f64) Vec3 {
        const n = sv.torque.len;
        if (n == 0) return .{ 0, 0, 0 };
        const u = std.math.clamp((t - sv.t0) / sv.dt, 0, @as(f64, @floatFromInt(n - 1)));
        const i: usize = @min(@as(usize, @intFromFloat(@floor(u))), n - 1);
        if (i + 1 >= n) return sv.torque[n - 1];
        const f = u - @as(f64, @floatFromInt(i));
        return @as(Vec3, sv.torque[i]) * pose.splat(1 - f) + @as(Vec3, sv.torque[i + 1]) * pose.splat(f);
    }

    /// 时刻 t 的参考朝向，和它的转动速度（a 坐标系里）；采样范围外取两端、速度 0
    pub fn at(sv: Servo, t: f64) struct { q: Quat, w: Vec3 } {
        const r = sv.sampled(t);
        return .{ .q = pose.mul(r.q, sv.offset), .w = r.w };
    }

    fn sampled(sv: Servo, t: f64) struct { q: Quat, w: Vec3 } {
        const n = sv.rel.len;
        if (n == 0) return .{ .q = pose.identity, .w = .{ 0, 0, 0 } };
        const u = (t - sv.t0) / sv.dt;
        if (n == 1 or u <= 0) return .{ .q = sv.rel[0], .w = .{ 0, 0, 0 } };
        if (u >= @as(f64, @floatFromInt(n - 1))) return .{ .q = sv.rel[n - 1], .w = .{ 0, 0, 0 } };
        const i: usize = @intFromFloat(@floor(u));
        const f = u - @as(f64, @floatFromInt(i));
        const step = pose.log(pose.mul(pose.conj(sv.rel[i]), sv.rel[i + 1]));
        const q = pose.normalize(pose.mul(sv.rel[i], pose.exp(step * pose.splat(f))));
        return .{ .q = q, .w = pose.rotate(q, step / pose.splat(sv.dt)) };
    }
};

test "姿态伺服的参考：采样之间球面插值、速度是相邻两个的差除以间隔，范围外取两端" {
    const t = std.testing;
    const rel = [_]Quat{ pose.identity, pose.axisAngle(.{ 0, 0, 1 }, 0.2), pose.axisAngle(.{ 0, 0, 1 }, 0.4) };
    const sv: Servo = .{ .a = null, .b = 0, .dt = 0.1, .rel = &rel, .kp = 1, .kd = 1 };
    const mid = sv.at(0.15);
    try t.expectApproxEqAbs(@as(f64, 0.3), pose.log(mid.q)[2], 1e-12);
    try t.expectApproxEqAbs(@as(f64, 2), mid.w[2], 1e-12);
    try t.expectApproxEqAbs(@as(f64, 0.4), pose.log(sv.at(5).q)[2], 1e-12);
    try t.expectEqual(@as(f64, 0), sv.at(-1).w[2]);
}

test "关节残差：转动关节转过 θ 后原点重合、轴平行，转角读出 θ；位移" {
    const t = std.testing;
    const theta = 0.7;
    const fa: Frame = .{};
    const fb: Frame = .{};
    const pa = pose.perturbed(.{ 0, 0, 0 }, pose.identity, null);
    const pb = pose.perturbed(.{ 0, 0, 0 }, pose.axisAngle(.{ 0, 0, 1 }, theta), null);
    const a = World.of(pa.p, pa.q, fa);
    const b = World.of(pb.p, pb.q, fb);
    var out: [5]D = undefined;
    residual(.revolute, 0, a, b, &out);
    for (out) |r| try t.expectApproxEqAbs(@as(f64, 0), r.v, 1e-12);
    try t.expectApproxEqAbs(theta, angle(a, b).v, 1e-12);
    const pc = pose.perturbed(.{ 0, 0, 2.5 }, pose.identity, null);
    try t.expectApproxEqAbs(@as(f64, 2.5), displacement(.revolute, a, World.of(pc.p, pc.q, fb)).v, 1e-12);
    try t.expectApproxEqAbs(@as(f64, 0.7 + std.math.tau), unwrap(angle(a, b), 7).v, 1e-12);
}

test "关节残差：销槽沿槽移动、转动都是 0，偏离槽不是；角度配合按 cos" {
    const t = std.testing;
    const a = World.of(pose.perturbed(.{ 0, 0, 0 }, pose.identity, null).p, pose.perturbed(.{ 0, 0, 0 }, pose.identity, null).q, .{});
    const moved = pose.perturbed(.{ 3, 0, 0 }, pose.axisAngle(.{ 0, 0, 1 }, 0.4), null);
    const b = World.of(moved.p, moved.q, .{});
    var out: [4]D = undefined;
    residual(.pin_slot, 0, a, b, &out);
    for (out) |r| try t.expectApproxEqAbs(@as(f64, 0), r.v, 1e-12);
    try t.expectApproxEqAbs(@as(f64, 3), displacement(.pin_slot, a, b).v, 1e-12);
    const off = pose.perturbed(.{ 3, 1, 0 }, pose.identity, null);
    residual(.pin_slot, 0, a, World.of(off.p, off.q, .{}), &out);
    try t.expectApproxEqAbs(@as(f64, 1), out[0].v, 1e-12);
    // 绕 x 转 30°：z 轴夹角 30°
    const tilted = pose.perturbed(.{ 0, 0, 0 }, pose.axisAngle(.{ 1, 0, 0 }, std.math.pi / 6.0), null);
    var one: [1]D = undefined;
    residual(.angle, std.math.pi / 6.0, a, World.of(tilted.p, tilted.q, .{}), &one);
    try t.expectApproxEqAbs(@as(f64, 0), one[0].v, 1e-12);
}
