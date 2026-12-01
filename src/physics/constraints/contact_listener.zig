//! 接触事件：接触流形、接触约束的参数（接触监听器可以改）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/ContactListener.h（MIT）。
const math = @import("math");
const manifold_mod = @import("../collision/manifold.zig");
const query = @import("../shape/query.zig");
const SubShapeId = query.SubShapeId;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;

pub const ContactPoints = manifold_mod.ContactPoints;

/// 两个物体之间的接触面（上游 ContactManifold）
pub const ContactManifold = struct {
    /// 接触点都相对这个点（通常是物体 1 的质心）
    base_offset: Vec3d,
    /// 把物体 2 沿最短路径挪出碰撞的方向（单位长）
    world_space_normal: Vec3,
    /// 穿透深度；为负时是预测接触（还没碰上）
    penetration_depth: f32,
    sub_shape_id1: SubShapeId,
    sub_shape_id2: SubShapeId,
    points_on1: ContactPoints = .{},
    points_on2: ContactPoints = .{},

    pub fn swapShapes(m: ContactManifold) ContactManifold {
        return .{
            .base_offset = m.base_offset,
            .world_space_normal = -m.world_space_normal,
            .penetration_depth = m.penetration_depth,
            .sub_shape_id1 = m.sub_shape_id2,
            .sub_shape_id2 = m.sub_shape_id1,
            .points_on1 = m.points_on2,
            .points_on2 = m.points_on1,
        };
    }
};

/// 接触约束的参数（上游 ContactSettings；接触监听器可以改）
pub const ContactSettings = struct {
    combined_friction: f32,
    combined_restitution: f32,
    /// 逆质量 / 逆惯量的倍数（0 = 当成无穷重，2 = 当成一半重）
    inv_mass_scale1: f32 = 1,
    inv_inertia_scale1: f32 = 1,
    inv_mass_scale2: f32 = 1,
    inv_inertia_scale2: f32 = 1,
    /// 当传感器处理（只报告接触，不产生碰撞响应）
    is_sensor: bool,
    /// 物体 2 相对物体 1 的表面速度（传送带）
    relative_linear_surface_velocity: Vec3 = @splat(0),
    relative_angular_surface_velocity: Vec3 = @splat(0),
};
