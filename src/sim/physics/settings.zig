//! 物理的默认常数和求解器设置。移植自 JoltPhysics 56d45090 Jolt/Physics/PhysicsSettings.h（MIT）。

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

/// 求解器和步进的设置（上游 PhysicsSettings；去掉了步进监听器的批大小，没有步进监听器）
pub const PhysicsSettings = struct {
    /// 同时在处理的物体对最多这么多（小了省内存，但线程可能等窄相的活）
    max_in_flight_body_pairs: u32 = 16384,
    /// Baumgarte 稳定：每步修正多少位置误差（0 不修，1 全修）
    baumgarte: f32 = 0.2,
    /// 这个距离以内就生成预测接触点（米；太大会有幽灵碰撞）
    speculative_contact_distance: f32 = 0.02,
    /// 允许互相陷进去多深（米）
    penetration_slop: f32 = 0.02,
    /// 一步移动超过内切半径的这个比例时做线性扫掠（连续碰撞检测）
    linear_cast_threshold: f32 = 0.75,
    /// 线性扫掠时允许陷进内切半径的这个比例
    linear_cast_max_penetration: f32 = 0.25,
    /// 两个面合成接触流形时，点到平面的距离小于它就算共面（米）
    manifold_tolerance: f32 = 1.0e-3,
    /// 解位置约束时一次迭代最多修正这么多（米）
    max_penetration_distance: f32 = 0.2,
    /// 物体对的相对位移平方小于它时沿用上一步的碰撞结果（米²）
    body_pair_cache_max_delta_position_sq: f32 = 0.001 * 0.001,
    /// 物体对的相对旋转小于它时沿用上一步的碰撞结果（存 cos(最大角 / 2)，默认 2°）
    body_pair_cache_cos_max_delta_rotation_div2: f32 = 0.99984769515639123915701155881391,
    /// 同一对物体不同子形状的流形，法线夹角小于它时合并（存 cos，默认 5°）
    contact_normal_cos_max_delta_rotation: f32 = 0.99619469809174553229501040247389,
    /// 新旧接触点距离平方小于它时保留冲量做热启动（米²）
    contact_point_preserve_lambda_max_dist_sq: f32 = 0.01 * 0.01,
    internal_edge_removal_vertex_tolerance_sq: f32 = default_internal_edge_removal_vertex_tolerance_sq,
    /// 速度迭代次数（摩擦要用上一次迭代的法向冲量，所以至少 2）
    num_velocity_steps: u32 = 10,
    /// 位置迭代次数
    num_position_steps: u32 = 2,
    /// 法向相对速度低于它时不弹（让物体停得快，m/s）
    min_velocity_for_restitution: f32 = 1,
    /// 静止多久才能睡（秒）
    time_before_sleep: f32 = 0.5,
    /// 睡眠检测的三个点（质心、包围盒最长两轴的末端）的速度都低于它才能睡（m/s）
    point_velocity_sleep_threshold: f32 = 0.03,
    // 下面主要是调试用的开关
    constraint_warm_start: bool = true,
    use_body_pair_contact_cache: bool = true,
    use_manifold_reduction: bool = true,
    use_large_island_splitter: bool = true,
    allow_sleeping: bool = true,
    check_active_edges: bool = true,

    pub const docs = .{
        .max_in_flight_body_pairs = "同时处理的物体对上限",
        .baumgarte = "每步修正的位置误差比例",
        .speculative_contact_distance = "预测接触的距离（米）",
        .penetration_slop = "允许的穿透深度（米）",
        .linear_cast_threshold = "触发线性扫掠的移动量（内切半径的比例）",
        .linear_cast_max_penetration = "线性扫掠允许的穿透（内切半径的比例）",
        .manifold_tolerance = "接触流形的共面容差（米）",
        .max_penetration_distance = "位置迭代一次最多修正（米）",
        .body_pair_cache_max_delta_position_sq = "沿用碰撞结果的最大相对位移平方（米²）",
        .body_pair_cache_cos_max_delta_rotation_div2 = "沿用碰撞结果的最大相对旋转（cos(角 / 2)）",
        .contact_normal_cos_max_delta_rotation = "合并流形的法线夹角（cos）",
        .contact_point_preserve_lambda_max_dist_sq = "保留热启动冲量的接触点距离平方（米²）",
        .internal_edge_removal_vertex_tolerance_sq = "去内部边时算同一个顶点的距离平方（米²）",
        .num_velocity_steps = "速度迭代次数",
        .num_position_steps = "位置迭代次数",
        .min_velocity_for_restitution = "产生弹性的最小法向相对速度（m/s）",
        .time_before_sleep = "静止多久才睡（秒）",
        .point_velocity_sleep_threshold = "睡眠的速度阈值（m/s）",
        .constraint_warm_start = "约束热启动",
        .use_body_pair_contact_cache = "沿用上一步的碰撞结果",
        .use_manifold_reduction = "合并共面的接触流形",
        .use_large_island_splitter = "拆分大岛并行求解",
        .allow_sleeping = "允许睡眠",
        .check_active_edges = "只和活动边碰撞",
    };
};
