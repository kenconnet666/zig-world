//! math：向量（`@Vector`）、矩阵（列主序，Vulkan 裁剪空间、反向深度）、四元数、双精度世界变换、包围盒。
const vec = @import("vec.zig");
pub const Vec2 = vec.Vec2;
pub const Vec3 = vec.Vec3;
pub const Vec4 = vec.Vec4;
pub const Vec3d = vec.Vec3d;
pub const dot = vec.dot;
pub const cross = vec.cross;
pub const length = vec.length;
pub const lengthSq = vec.lengthSq;
pub const distance = vec.distance;
pub const normalize = vec.normalize;
pub const scale = vec.scale;
pub const lerp = vec.lerp;
pub const approxEq = vec.approxEq;
pub const extend = vec.extend;
pub const xyz = vec.xyz;
pub const cast = vec.cast;

pub const Quat = @import("quat.zig").Quat;
pub const Mat4 = @import("mat.zig").Mat4;
const transform = @import("transform.zig");
pub const Transform = transform.Transform;
pub const Aabb = transform.Aabb;

test {
    _ = vec;
    _ = @import("quat.zig");
    _ = @import("mat.zig");
    _ = transform;
}
