//! Manifold（网格布尔运算）的 Zig 移植：保证是流形的三角网格，布尔运算（并、差、交）、构造、属性。
//! 设计和取舍见 docs/design/physics/csg.md。移植自 Manifold v3.5.2（Apache-2.0，third_party/manifold/UPSTREAM.md）。
pub const linalg = @import("geometry/linalg.zig");
pub const Manifold = @import("manifold.zig").Manifold;
pub const Error = @import("manifold.zig").Error;
pub const OpType = @import("manifold.zig").OpType;
pub const RayHit = @import("manifold.zig").RayHit;
pub const OwnedPolygons = @import("manifold.zig").OwnedPolygons;
pub const freePolygons = @import("manifold.zig").freePolygons;
pub const rotation = @import("manifold.zig").rotation;
pub const MeshGL = @import("mesh/mesh_gl.zig").MeshGL;
pub const MeshGL64 = @import("mesh/mesh_gl.zig").MeshGL64;
pub const MeshGLP = @import("mesh/mesh_gl.zig").MeshGLP;
pub const Quality = @import("mesh/constructors.zig").Quality;
pub const polygon = @import("geometry/polygon.zig");
pub const triangulate = polygon.triangulate;
/// 内部的半边网格（对照测试和底层操作用）
pub const Impl = @import("mesh/impl.zig").Impl;

test {
    _ = @import("geometry/linalg.zig");
    _ = @import("boolean/collider.zig");
    _ = @import("mesh/impl.zig");
    _ = @import("mesh/sort.zig");
    _ = @import("mesh/edge_op.zig");
    _ = @import("mesh/mesh_gl.zig");
    _ = @import("geometry/trig.zig");
    _ = @import("geometry/polygon.zig");
    _ = @import("mesh/subdivision.zig");
    _ = @import("mesh/constructors.zig");
    _ = @import("manifold.zig");
    _ = @import("boolean/boolean3.zig");
    _ = @import("boolean/boolean_result.zig");
    _ = @import("mesh/face_op.zig");
    _ = @import("boolean/csg.zig");
    _ = @import("geometry/quickhull.zig");
    _ = @import("mesh/properties.zig");
    _ = @import("regression.zig");
}
