//! 物理的默认常数。移植自 JoltPhysics 56d45090 Jolt/Physics/PhysicsSettings.h（MIT）。
//! 求解器的设置（PhysicsSettings 结构体）P4 加进来。

/// 形状之间的距离小于它就算碰撞（米）
pub const default_collision_tolerance: f32 = 1.0e-4;
/// 穿透深度计算的相对容差（不小于 FLT_EPSILON）
pub const default_penetration_tolerance: f32 = 1.0e-4;
/// 凸半径：形状先缩小这么多跑 GJK，穿透不超过它就不用跑 EPA（米）
pub const default_convex_radius: f32 = 0.05;
/// 胶囊上下两个球的支撑点投影差小于它时把支撑面当成一条线（米）
pub const capsule_projection_slop: f32 = 0.02;
/// 去内部边时两个顶点距离平方小于它就算同一个（米²）
pub const default_internal_edge_removal_vertex_tolerance_sq: f32 = 1.0e-8;
