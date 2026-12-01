//! Manifold（网格布尔运算）的 Zig 移植：保证是流形的三角网格，布尔运算（并、差、交）、构造、属性。
//! 设计和取舍见 docs/design/manifold.md。移植自 Manifold v3.5.2（Apache-2.0，third_party/manifold/UPSTREAM.md）。
pub const linalg = @import("linalg.zig");
pub const Manifold = @import("manifold.zig").Manifold;
pub const Error = @import("manifold.zig").Error;
pub const OpType = @import("manifold.zig").OpType;
pub const RayHit = @import("manifold.zig").RayHit;
pub const OwnedPolygons = @import("manifold.zig").OwnedPolygons;
pub const freePolygons = @import("manifold.zig").freePolygons;
pub const rotation = @import("manifold.zig").rotation;
pub const MeshGL = @import("mesh_gl.zig").MeshGL;
pub const MeshGL64 = @import("mesh_gl.zig").MeshGL64;
pub const MeshGLP = @import("mesh_gl.zig").MeshGLP;
pub const Quality = @import("constructors.zig").Quality;
pub const polygon = @import("polygon.zig");
pub const triangulate = polygon.triangulate;
/// 内部的半边网格（对照测试和底层操作用）
pub const Impl = @import("impl.zig").Impl;

test {
    _ = @import("linalg.zig");
    _ = @import("collider.zig");
    _ = @import("impl.zig");
    _ = @import("sort.zig");
    _ = @import("edge_op.zig");
    _ = @import("mesh_gl.zig");
    _ = @import("trig.zig");
    _ = @import("polygon.zig");
    _ = @import("subdivision.zig");
    _ = @import("constructors.zig");
    _ = @import("manifold.zig");
    _ = @import("boolean3.zig");
    _ = @import("boolean_result.zig");
    _ = @import("face_op.zig");
    _ = @import("csg.zig");
    _ = @import("quickhull.zig");
    _ = @import("properties.zig");
    _ = @import("regression.zig");
}
