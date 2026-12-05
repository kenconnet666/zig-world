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
//!
//! 关节坐标：转角（b 的 x 轴在 a 的 xy 平面里相对 a 的 x 轴转过的角，绕 a 的 z 正向）、位移（b 的原点沿 a 的 z 轴）。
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

    pub fn rows(k: Kind) usize {
        return switch (k) {
            .fixed => 6,
            .revolute, .slider => 5,
            .cylindrical, .universal => 4,
            .ball, .planar => 3,
            .distance => 1,
        };
    }

    /// 有转角坐标的（能被驱动转动、能接齿轮）
    pub fn hasAngle(k: Kind) bool {
        return k == .revolute or k == .cylindrical;
    }

    /// 有位移坐标的
    pub fn hasDisplacement(k: Kind) bool {
        return k == .slider or k == .cylindrical;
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
    /// distance 的距离
    distance: f64 = 0,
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
pub fn residual(kind: Kind, distance: f64, a: World, b: World, out: []D) void {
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
        .distance => out[0] = d.length().subC(distance),
    }
}

/// 残差的第 row 行是不是无量纲的（轴的点积，相当于角度）；其余的是长度（位置、距离）
pub fn angularRow(kind: Kind, row: usize) bool {
    return switch (kind) {
        .fixed, .revolute, .universal => row >= 3,
        .cylindrical, .slider => row >= 2,
        .planar => row >= 1,
        .ball, .distance => false,
    };
}

/// 转角（没展开，在 (-π, π]）
pub fn angle(a: World, b: World) D {
    return D.atan2(b.x.dot(a.y), b.x.dot(a.x));
}

/// 位移：b 的原点沿 a 的 z 轴
pub fn displacement(a: World, b: World) D {
    return b.o.sub(a.o).dot(a.z);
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
    try t.expectApproxEqAbs(@as(f64, 2.5), displacement(a, World.of(pc.p, pc.q, fb)).v, 1e-12);
    try t.expectApproxEqAbs(@as(f64, 0.7 + std.math.tau), unwrap(angle(a, b), 7).v, 1e-12);
}
