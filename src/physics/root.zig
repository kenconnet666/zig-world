//! physics：三维世界的几何和模拟（用户 2026-12-05 定：三个移植合成一个包，类型和向量运算用 core.math，包里互相依赖）。
//! - 刚体：Jolt 的 Zig 移植，在顶层（physics.World、physics.shape……，docs/design/physics/rigid.md）；
//! - `navigation`：Recast / Detour 的 Zig 移植（docs/design/physics/navigation.md）；
//! - `csg`：Manifold（网格布尔运算）的 Zig 移植（docs/design/physics/csg.md）；不叫 manifold：`collision/manifold.zig` 是接触流形。
pub const geometry = @import("geometry/root.zig");
pub const shape = @import("shape/root.zig");
pub const collision = @import("collision/root.zig");
pub const broadphase = @import("broadphase/root.zig");
pub const BodyId = @import("body/id.zig").BodyId;
pub const body = @import("body/root.zig");
pub const constraints = @import("constraints/root.zig");
pub const world = @import("world.zig");
pub const World = world.World;
pub const narrow_phase_query = @import("narrow_phase_query.zig");
pub const NarrowPhaseQuery = narrow_phase_query.NarrowPhaseQuery;
pub const character_virtual = @import("character_virtual.zig");
pub const CharacterVirtual = character_virtual.CharacterVirtual;
pub const PhysicsSettings = settings.PhysicsSettings;
pub const settings = @import("settings.zig");
pub const navigation = @import("navigation/root.zig");
pub const csg = @import("csg/root.zig");
/// 多体：装配的运动学和动力学（关节、齿轮等关系、驱动；docs/design/mech.md）
pub const multibody = @import("multibody/root.zig");

test {
    _ = navigation;
    _ = csg;
    _ = multibody;
    _ = @import("integration_test.zig");
    _ = geometry;
    _ = shape;
    _ = collision;
    _ = broadphase;
    _ = body;
    _ = constraints;
    _ = world;
    _ = character_virtual;
    _ = @import("quick_sort.zig");
}
