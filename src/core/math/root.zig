//! math：向量（`@Vector`）、矩阵（列主序，Vulkan 裁剪空间、反向深度）、四元数、双精度世界变换、包围盒。
const vec = @import("vec.zig");
pub const Vec2 = vec.Vec2;
pub const Vec3 = vec.Vec3;
pub const Vec4 = vec.Vec4;
pub const Vec3d = vec.Vec3d;
pub const Vec2d = vec.Vec2d;
pub const Vec4d = vec.Vec4d;
pub const splat = vec.splat;
pub const distanceSq = vec.distanceSq;
pub const isFinite = vec.isFinite;
pub const normalizeRaw = vec.normalizeRaw;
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
pub const castRoundDown = vec.castRoundDown;
pub const castRoundUp = vec.castRoundUp;
pub const differenceOfProducts = vec.differenceOfProducts;
pub const crossPrecise = vec.crossPrecise;
pub const normalizedPerpendicular = vec.normalizedPerpendicular;
pub const sign = vec.sign;
pub const isNearZero = vec.isNearZero;
pub const isClose = vec.isClose;
pub const isNormalized = vec.isNormalized;
pub const normalizeOr = vec.normalizeOr;
pub const maxComponentIndex = vec.maxComponentIndex;
pub const minComponentIndex = vec.minComponentIndex;
pub const reduceMin = vec.reduceMin;
pub const reduceMax = vec.reduceMax;
pub const sinCos = vec.sinCos;
pub const asin = vec.asin;
pub const acos = vec.acos;
pub const atan = vec.atan;
pub const atan2 = vec.atan2;
pub const centerAngleAroundZero = vec.centerAngleAroundZero;
pub const Scalar = vec.Scalar;

pub const Quat = @import("quat.zig").Quat;
pub const Mat4 = @import("mat.zig").Mat4;
const mat3 = @import("mat3.zig");
pub const Mat3d = mat3.Mat3d;
pub const Mat3x4d = mat3.Mat3x4d;
const transform = @import("transform.zig");
pub const Transform = transform.Transform;
const bounds = @import("bounds.zig");
pub const Aabb = bounds.Aabb;
pub const Aabbd = bounds.Aabbd;
pub const TriMesh = @import("tri_mesh.zig").TriMesh;
/// 双精度的确定性三角函数（不随后端和 C 运行库变；sind / cosd 让 90° 的倍数精确）
pub const trig = @import("trig.zig");
pub const Plane = bounds.Plane;
/// 非线性方程组 / 最小二乘（草图、装配共用）
pub const solve = @import("solve/root.zig");
/// 前向自动微分的对偶数（约束的雅可比）
pub const dual = @import("dual.zig");

test {
    _ = vec;
    _ = @import("quat.zig");
    _ = @import("mat.zig");
    _ = mat3;
    _ = @import("tri_mesh.zig");
    _ = trig;
    _ = transform;
    _ = bounds;
    _ = solve;
    _ = dual;
}
