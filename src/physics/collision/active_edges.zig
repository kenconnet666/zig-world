//! 活动边：没有相邻三角形、或和相邻三角形夹角太大的边。撞到非活动边时用三角形法线代替算出来的法线，
//! 物体在三角网格上滑动时就不会被内部边绊住。移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/ActiveEdges.h（MIT）。
const std = @import("std");
const math = @import("core").math;
const cp = @import("../geometry/closest_point.zig");
const Vec3 = math.Vec3;

/// 一条边是不是活动边。n1 是沿边从上往下看左边三角形的法线，n2 是右边的；cos_threshold 是阈值角的余弦
///（两个三角形夹角大于它算活动；凹边总是非活动）。
pub fn isEdgeActive(n1: Vec3, n2: Vec3, edge_dir: Vec3, cos_threshold: f32) bool {
    const cos_normals = math.dot(n1, n2);
    // 法线相反（背靠背的两个三角形）：活动
    if (cos_normals < -0.999848) return true; // cos(179°)
    // 凹边：非活动
    if (math.dot(math.cross(n1, n2), edge_dir) < 0) return false;
    return cos_normals < cos_threshold;
}

/// 撞到非活动边时把法线换成三角形法线。active_edges：位 0 是 v0-v1，位 1 是 v1-v2，位 2 是 v2-v0。
/// point 是三角形上的碰撞点，normal 是算出来的法线（两个法线都不必归一）。movement 可以是 0：移动方向的提示，
/// 算出来的法线对移动的影响比三角形法线小时保留它——在三角网格上滑动和擦过竖直三角形的非活动边很难区分，靠它判断。
pub fn fixNormal(v0: Vec3, v1: Vec3, v2: Vec3, triangle_normal: Vec3, active_edges: u8, point: Vec3, normal: Vec3, movement: Vec3) Vec3 {
    std.debug.assert(active_edges != 0b111); // 全是活动边不用调
    const n_len = math.length(normal);
    const t_len = math.length(triangle_normal);
    if (math.dot(movement, normal) * t_len < math.dot(movement, triangle_normal) * n_len) return normal;
    if (active_edges == 0) return triangle_normal;
    // 和三角形法线几乎平行就不用看边了
    if (math.dot(triangle_normal, normal) > 0.999848 * n_len * t_len) return normal; // cos(1°)
    const eps = 1.0e-4;
    const c = cp.triangleCoords(v0 - point, v1 - point, v2 - point);
    const colliding_edge: u8 = if (c.u > 1 - eps)
        0b101 // 碰到 v0：边 0 或 2
    else if (c.v > 1 - eps)
        0b011 // v1：边 0 或 1
    else if (c.w > 1 - eps)
        0b110 // v2：边 1 或 2
    else if (c.u < eps)
        0b010 // 边 v1-v2
    else if (c.v < eps)
        0b100 // 边 v0-v2
    else if (c.w < eps)
        0b001 // 边 v0-v1
    else
        return triangle_normal; // 内部
    return if (active_edges & colliding_edge != 0) normal else triangle_normal;
}

const testing = std.testing;

test "活动边：凸边 / 凹边 / 平面，法线修正" {
    const up: Vec3 = .{ 0, 1, 0 };
    // 沿 +z 的边（从上往下、顺着边看，左边是 +x、右边是 -x）：左边三角形朝上，右边三角形往下折 90°（凸，法线 -x）
    try testing.expect(isEdgeActive(up, .{ -1, 0, 0 }, .{ 0, 0, 1 }, @cos(std.math.degreesToRadians(5.0))));
    // 往上折（凹，法线 +x）
    try testing.expect(!isEdgeActive(up, .{ 1, 0, 0 }, .{ 0, 0, 1 }, @cos(std.math.degreesToRadians(5.0))));
    // 共面
    try testing.expect(!isEdgeActive(up, up, .{ 0, 0, 1 }, @cos(std.math.degreesToRadians(5.0))));

    const v0: Vec3 = .{ 0, 0, 0 };
    const v1: Vec3 = .{ 0, 0, 1 };
    const v2: Vec3 = .{ 1, 0, 0 };
    const tri_n: Vec3 = up;
    const edge_n = math.normalize(Vec3{ -1, 1, 0 });
    // 撞在边 v0-v1 上（x = 0）：边非活动时用三角形法线，活动时保留
    try testing.expectEqual(tri_n, fixNormal(v0, v1, v2, tri_n, 0b110, .{ 0, 0, 0.5 }, edge_n, @splat(0)));
    try testing.expectEqual(edge_n, fixNormal(v0, v1, v2, tri_n, 0b001, .{ 0, 0, 0.5 }, edge_n, @splat(0)));
    // 内部点总是三角形法线
    try testing.expectEqual(tri_n, fixNormal(v0, v1, v2, tri_n, 0b001, .{ 0.2, 0, 0.2 }, edge_n, @splat(0)));
}
