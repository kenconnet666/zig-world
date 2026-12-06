//! 多体：装配的运动学和动力学（docs/design/mech.md §4 的 `physics/multibody`）。最大坐标（每个刚体质心位置 + 四元数），
//! 约束的雅可比对刚体的运动量求（对偶数自动得到），求解用 core.math.solve 的最小范数 QR（秩 → 自由度，冗余约束也能解）。
//! - pose：姿态和四元数的数学（f64 和对偶数）；
//! - joint：关节（固定 / 转动 / 圆柱 / 滑动 / 球 / 平面 / 距离）、关系（齿轮 / 齿条 / 螺旋 / 线性）、驱动的残差；
//! - system：系统；装配（位置）、速度、自由度；
//! - priority：带优先级和关节限位的位置求解（逆运动学）；
//! - dynamics：动力学的一步（半隐式 + 速度层约束 + 位置 / 速度投影），驱动需要的力矩。
pub const pose = @import("pose.zig");
pub const joint = @import("joint.zig");
pub const system = @import("system.zig");
pub const dynamics = @import("dynamics.zig");
pub const target = @import("target.zig");
pub const gait = @import("gait.zig");
pub const inverse = @import("inverse.zig");
pub const balance = @import("balance.zig");
pub const priority = @import("priority.zig");

pub const System = system.System;
pub const Body = system.Body;
pub const Joint = joint.Joint;
pub const Frame = joint.Frame;
pub const Relation = joint.Relation;
pub const Driver = joint.Driver;
pub const Motion = joint.Motion;

test {
    _ = pose;
    _ = joint;
    _ = system;
    _ = dynamics;
    _ = target;
    _ = gait;
    _ = inverse;
    _ = balance;
    _ = priority;
}
