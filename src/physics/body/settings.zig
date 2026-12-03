//! 物体的种类、运动方式和创建设置。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Body/BodyCreationSettings.h / .cpp、MotionType.h、MotionQuality.h、AllowedDOFs.h（MIT）。
//!
//! 和上游不同（自己定的）：创建设置是普通结构体（jsonc 读写、Schema 自动生成，编辑器属性面板直接用），形状直接给 `*Shape`
//! （形状设置先 `Shape.create`）；不做二进制流的保存和恢复。
const std = @import("std");
const math = @import("core").math;
const shape_mod = @import("../shape/root.zig");
const layers = @import("../broadphase/layers.zig");
const CollisionGroup = @import("../collision/collision_group.zig").CollisionGroup;
const Shape = shape_mod.Shape;
const MassProperties = shape_mod.MassProperties;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;

/// 运动方式
pub const MotionType = enum(u8) {
    /// 不动（不受力、不和静态物体碰撞）
    static,
    /// 按设置的速度移动（不受力），推得动动态物体
    kinematic,
    /// 受力和碰撞影响
    dynamic,
};

/// 高速时怎么检测碰撞
pub const MotionQuality = enum(u8) {
    /// 每步只在终点检测（快，可能穿透薄物体）
    discrete,
    /// 每步沿运动方向扫掠，避免穿透（连续碰撞检测）
    linear_cast,
};

/// 允许的自由度（比如限制成二维）：按位，低三位是平移 X / Y / Z，高三位是旋转 X / Y / Z
pub const AllowedDofs = packed struct(u8) {
    translation_x: bool = true,
    translation_y: bool = true,
    translation_z: bool = true,
    rotation_x: bool = true,
    rotation_y: bool = true,
    rotation_z: bool = true,
    _pad: u2 = 0,

    pub const all: AllowedDofs = .{};
    /// 平面二维：只能沿 X / Y 平移、绕 Z 转
    pub const plane_2d: AllowedDofs = .{ .translation_z = false, .rotation_x = false, .rotation_y = false };

    pub fn translationMask(d: AllowedDofs) u3 {
        return @truncate(@as(u8, @bitCast(d)));
    }
    pub fn rotationMask(d: AllowedDofs) u3 {
        return @truncate(@as(u8, @bitCast(d)) >> 3);
    }
};

/// 质量和惯量怎么来
pub const OverrideMassProperties = enum(u8) {
    /// 按形状和密度算质量和惯量
    calculate_mass_and_inertia,
    /// 质量取 `mass_properties_override`，惯量按形状算再缩放到这个质量
    calculate_inertia,
    /// 质量和惯量都取 `mass_properties_override`
    mass_and_inertia_provided,
};

pub const CreationSettings = struct {
    /// 物体（不是质心）的位置
    position: Vec3d = .{ 0, 0, 0 },
    rotation: Quat = .identity,
    /// 质心的世界线速度（m/s）
    linear_velocity: Vec3 = @splat(0),
    /// 世界角速度（rad/s）
    angular_velocity: Vec3 = @splat(0),
    user_data: u64 = 0,

    /// 碰撞层：决定能和哪些对象层碰撞
    object_layer: layers.ObjectLayer = 0,
    collision_group: CollisionGroup = .{},

    motion_type: MotionType = .dynamic,
    allowed_dofs: AllowedDofs = .all,
    /// 静态物体也带上运动数据，以后能切成运动学 / 动态
    allow_dynamic_or_kinematic: bool = false,
    /// 传感器：收到碰撞回调，但不产生碰撞响应（触发区）
    is_sensor: bool = false,
    /// 运动学物体也和运动学 / 静态物体产生接触点
    collide_kinematic_vs_non_dynamic: bool = false,
    use_manifold_reduction: bool = true,
    /// 陀螺力（Dzhanibekov 效应）
    apply_gyroscopic_force: bool = false,
    motion_quality: MotionQuality = .discrete,
    /// 多花些功夫去掉网格内部边上的"幽灵"接触
    enhanced_internal_edge_removal: bool = false,
    allow_sleeping: bool = true,
    friction: f32 = 0.2,
    restitution: f32 = 0,
    linear_damping: f32 = 0.05,
    angular_damping: f32 = 0.05,
    max_linear_velocity: f32 = 500,
    max_angular_velocity: f32 = 0.25 * std.math.pi * 60,
    gravity_factor: f32 = 1,
    /// 求解器速度 / 位置迭代次数的覆盖（0 用物理设置里的）
    num_velocity_steps_override: u8 = 0,
    num_position_steps_override: u8 = 0,

    override_mass_properties: OverrideMassProperties = .calculate_mass_and_inertia,
    /// 算惯量时乘上它（给定惯量时不乘）
    inertia_multiplier: f32 = 1,
    mass_properties_override: MassProperties = .{},

    /// 碰撞体积（创建物体时 acquire 一份，物体销毁时 release）
    shape: ?*Shape = null,

    pub const docs = .{
        .position = "物体（不是质心）的世界位置",
        .rotation = "世界旋转",
        .linear_velocity = "质心的世界线速度（m/s）",
        .angular_velocity = "世界角速度（rad/s）",
        .user_data = "应用自己用的数据",
        .object_layer = "碰撞层",
        .collision_group = "碰撞组",
        .motion_type = "运动方式",
        .allowed_dofs = "允许的自由度",
        .allow_dynamic_or_kinematic = "静态物体也带运动数据，以后能切成运动学或动态",
        .is_sensor = "传感器（只收碰撞回调，不产生碰撞响应）",
        .collide_kinematic_vs_non_dynamic = "运动学物体也和运动学 / 静态物体产生接触点",
        .use_manifold_reduction = "合并共面的接触点",
        .apply_gyroscopic_force = "陀螺力",
        .motion_quality = "高速时怎么检测碰撞",
        .enhanced_internal_edge_removal = "去掉网格内部边上的幽灵接触",
        .allow_sleeping = "能不能睡眠",
        .friction = "摩擦系数",
        .restitution = "弹性系数",
        .linear_damping = "线阻尼",
        .angular_damping = "角阻尼",
        .max_linear_velocity = "最大线速度（m/s）",
        .max_angular_velocity = "最大角速度（rad/s）",
        .gravity_factor = "重力系数",
        .num_velocity_steps_override = "速度迭代次数覆盖（0 用默认）",
        .num_position_steps_override = "位置迭代次数覆盖（0 用默认）",
        .override_mass_properties = "质量和惯量怎么来",
        .inertia_multiplier = "惯量倍数",
        .mass_properties_override = "给定的质量和惯量",
        .shape = "碰撞体积",
    };

    /// 要不要运动数据（运动学 / 动态，或者允许以后切换的静态物体）
    pub fn hasMassProperties(s: *const CreationSettings) bool {
        return s.allow_dynamic_or_kinematic or s.motion_type != .static;
    }

    /// 算（或取给定的）质量和惯量
    pub fn massProperties(s: *const CreationSettings) MassProperties {
        switch (s.override_mass_properties) {
            .calculate_mass_and_inertia => {
                var m = s.shape.?.massProperties();
                scaleInertia(&m, s.inertia_multiplier);
                return m;
            },
            .calculate_inertia => {
                var m = s.shape.?.massProperties();
                m.scaleToMass(s.mass_properties_override.mass);
                scaleInertia(&m, s.inertia_multiplier);
                return m;
            },
            .mass_and_inertia_provided => return s.mass_properties_override,
        }
    }

    fn scaleInertia(m: *MassProperties, k: f32) void {
        inline for (0..4) |c| m.inertia.cols[c] = math.scale(m.inertia.cols[c], k);
        m.inertia.cols[3][3] = 1;
    }
};
