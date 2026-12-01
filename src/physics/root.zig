//! physics：Jolt 的 Zig 移植（docs/design/physics.md）。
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

test {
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
