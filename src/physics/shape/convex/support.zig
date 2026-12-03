//! 凸形状的支撑函数：一个小的值，给 GJK / EPA 用。Jolt 是每种形状一个虚类放进 SupportBuffer，
//! 这里是一个 union（调用时 switch，比虚调用便宜；不用为每对形状实例化一份 GJK）。
//! 只有缩过凸半径的凸包要放一批点，用调用方给的 `Buffer`。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/ConvexShape.h 和各形状的 Support 类（MIT）。
const std = @import("std");
const math = @import("core").math;
const Vec3 = math.Vec3;

const zero: Vec3 = @splat(0);

pub const Mode = enum {
    /// 形状缩小凸半径，半径放在 `convex_radius`（GJK 用，穿透在半径以内时不用跑 EPA）
    exclude_convex_radius,
    /// 完整的形状，`convex_radius` 是 0（EPA 用）
    include_convex_radius,
    /// 哪种快用哪种：可能有半径也可能没有，用 `convex_radius` 补
    default,
};

/// 凸包最多的顶点数
pub const max_hull_points = 256;

/// 凸包缩小凸半径后的顶点放这里（调用方在栈上开，生命期覆盖 Support 的使用）。
pub const Buffer = struct {
    points: [max_hull_points]Vec3 = undefined,
};

pub const Support = struct {
    geom: Geom,
    /// 还要加到形状外面的半径
    convex_radius: f32 = 0,

    pub const Geom = union(enum) {
        /// 原点（去掉半径的球）
        origin,
        /// 以原点为中心的球（半径）
        sphere: f32,
        /// y 轴上 [-h, h] 的线段（去掉半径的胶囊）
        segment: f32,
        capsule: struct { half_height: f32, radius: f32 },
        /// 以原点为中心的盒子（半长）
        box: Vec3,
        /// 以原点为中心、沿 y 轴的圆柱
        cylinder: struct { half_height: f32, radius: f32 },
        triangle: [3]Vec3,
        /// 加了半径的三角形
        rounded_triangle: struct { v: [3]Vec3, radius: f32 },
        /// 点集（凸包），每个点先乘 scale
        points: struct { points: []const Vec3, scale: Vec3 },
    };

    /// 沿 dir 最远的点（dir 不必归一）。
    pub fn support(s: *const Support, dir: Vec3) Vec3 {
        switch (s.geom) {
            .origin => return zero,
            .sphere => |r| return addRadius(zero, dir, r),
            .segment => |h| return if (dir[1] > 0) .{ 0, h, 0 } else .{ 0, -h, 0 },
            .capsule => |c| {
                const top: Vec3 = if (dir[1] > 0) .{ 0, c.half_height, 0 } else .{ 0, -c.half_height, 0 };
                return addRadius(top, dir, c.radius);
            },
            .box => |h| return @select(f32, dir < zero, -h, h),
            .cylinder => |c| {
                // van den Bergen《A Fast and Robust GJK Implementation for Collision Detection of Convex Objects》第 8 页
                const y: f32 = if (dir[1] < 0) -c.half_height else c.half_height;
                const o = @sqrt(dir[0] * dir[0] + dir[2] * dir[2]);
                return if (o > 0) .{ c.radius * dir[0] / o, y, c.radius * dir[2] / o } else .{ 0, y, 0 };
            },
            .triangle => |v| return triangleSupport(v, dir),
            .rounded_triangle => |t| return addRadius(triangleSupport(t.v, dir), dir, t.radius),
            .points => |p| {
                var best_dot = -std.math.floatMax(f32);
                var best = zero;
                for (p.points) |pt| {
                    const q = pt * p.scale;
                    const d = math.dot(q, dir);
                    if (d > best_dot) {
                        best_dot = d;
                        best = q;
                    }
                }
                return best;
            },
        }
    }

    fn addRadius(p: Vec3, dir: Vec3, r: f32) Vec3 {
        const len = math.length(dir);
        return if (len > 0) p + math.scale(dir, r / len) else p;
    }

    fn triangleSupport(v: [3]Vec3, dir: Vec3) Vec3 {
        const d1 = math.dot(v[0], dir);
        const d2 = math.dot(v[1], dir);
        const d3 = math.dot(v[2], dir);
        if (d1 > d2) return if (d1 > d3) v[0] else v[2];
        return if (d2 > d3) v[1] else v[2];
    }
};

const testing = std.testing;

test "支撑函数：各种几何" {
    const box: Support = .{ .geom = .{ .box = .{ 1, 2, 3 } } };
    try testing.expectEqual(Vec3{ -1, 2, -3 }, box.support(.{ -1, 1, -1 }));
    const cyl: Support = .{ .geom = .{ .cylinder = .{ .half_height = 2, .radius = 1 } } };
    try testing.expectEqual(Vec3{ 1, -2, 0 }, cyl.support(.{ 5, -1, 0 }));
    try testing.expectEqual(Vec3{ 0, 2, 0 }, cyl.support(.{ 0, 1, 0 }));
    const cap: Support = .{ .geom = .{ .capsule = .{ .half_height = 1, .radius = 0.5 } } };
    try testing.expectEqual(Vec3{ 0, 1.5, 0 }, cap.support(.{ 0, 3, 0 }));
    const pts = [_]Vec3{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ -1, -1, 0 } };
    const hull: Support = .{ .geom = .{ .points = .{ .points = &pts, .scale = .{ 2, 1, 1 } } } };
    try testing.expectEqual(Vec3{ 2, 0, 0 }, hull.support(.{ 1, 0.4, 0 }));
}
