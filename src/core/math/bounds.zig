//! 包围盒和平面。接口对照 Jolt 的 `AABox`、`Plane`（物理移植要用），写法按我们的 `@Vector`。
//! 部分移植自 JoltPhysics 56d45090 Jolt/Geometry/AABox.h、Plane.h（MIT）。
const std = @import("std");
const vec = @import("vec.zig");
const Mat4 = @import("mat.zig").Mat4;
const Mat3x4d = @import("mat3.zig").Mat3x4d;
const Vec3 = vec.Vec3;
const Vec3d = vec.Vec3d;
const Vec4 = vec.Vec4;

const big = std.math.floatMax(f32);

/// 轴对齐包围盒。空盒子是 min = +FLT_MAX、max = -FLT_MAX（和 Jolt 一样用有限值：算中心、尺寸不出 NaN）。
pub const Aabb = struct {
    min: Vec3,
    max: Vec3,

    pub const empty: Aabb = .{ .min = @splat(big), .max = @splat(-big) };
    /// 半长是 0.5 * FLT_MAX，`size()` 仍然有限
    pub const biggest: Aabb = .{ .min = @splat(-0.5 * big), .max = @splat(0.5 * big) };

    pub fn fromCenterHalf(c: Vec3, half: Vec3) Aabb {
        return .{ .min = c - half, .max = c + half };
    }

    pub fn fromCenterRadius(c: Vec3, radius: f32) Aabb {
        return fromCenterHalf(c, @splat(radius));
    }

    pub fn fromTwoPoints(a: Vec3, b: Vec3) Aabb {
        return .{ .min = @min(a, b), .max = @max(a, b) };
    }

    /// 从双精度的角点建：min 向下、max 向上取整到 f32，保证仍然包住原来的盒子。
    pub fn fromDouble(min: Vec3d, max: Vec3d) Aabb {
        return .{ .min = vec.castRoundDown(min), .max = vec.castRoundUp(max) };
    }

    pub fn isEmpty(b: Aabb) bool {
        return @reduce(.Or, b.min > b.max);
    }

    /// max >= min（和 Jolt 的 IsValid 一致）
    pub fn isValid(b: Aabb) bool {
        return !b.isEmpty();
    }

    pub fn addPoint(b: Aabb, p: Vec3) Aabb {
        return .{ .min = @min(b.min, p), .max = @max(b.max, p) };
    }

    pub fn merge(a: Aabb, b: Aabb) Aabb {
        return .{ .min = @min(a.min, b.min), .max = @max(a.max, b.max) };
    }

    pub fn intersect(a: Aabb, b: Aabb) Aabb {
        return .{ .min = @max(a.min, b.min), .max = @min(a.max, b.max) };
    }

    /// 每条边至少这么长（不够的把 max 往外推）。
    pub fn ensureMinimalEdgeLength(b: Aabb, min_edge: f32) Aabb {
        const m: Vec3 = @splat(min_edge);
        return .{ .min = b.min, .max = @select(f32, b.max - b.min < m, b.min + m, b.max) };
    }

    /// 两边各加宽 `v`。
    pub fn expanded(b: Aabb, v: Vec3) Aabb {
        return .{ .min = b.min - v, .max = b.max + v };
    }

    pub fn center(b: Aabb) Vec3 {
        return (b.min + b.max) * @as(Vec3, @splat(0.5));
    }

    pub fn halfExtents(b: Aabb) Vec3 {
        return (b.max - b.min) * @as(Vec3, @splat(0.5));
    }

    pub fn size(b: Aabb) Vec3 {
        return b.max - b.min;
    }

    pub fn surfaceArea(b: Aabb) f32 {
        const e = b.max - b.min;
        return 2 * (e[0] * e[1] + e[0] * e[2] + e[1] * e[2]);
    }

    pub fn volume(b: Aabb) f32 {
        const e = b.max - b.min;
        return e[0] * e[1] * e[2];
    }

    pub fn contains(b: Aabb, p: Vec3) bool {
        return @reduce(.And, p >= b.min) and @reduce(.And, p <= b.max);
    }

    pub fn containsBox(b: Aabb, o: Aabb) bool {
        return @reduce(.And, b.min <= o.min) and @reduce(.And, b.max >= o.max);
    }

    pub fn overlaps(a: Aabb, b: Aabb) bool {
        return @reduce(.And, a.min <= b.max) and @reduce(.And, b.min <= a.max);
    }

    /// 和平面相交：沿法线和反法线的两个支撑点在平面两侧（或在平面上）。
    pub fn overlapsPlane(b: Aabb, plane: Plane) bool {
        const n = plane.normal();
        return plane.signedDistance(b.support(n)) * plane.signedDistance(b.support(-n)) <= 0;
    }

    pub fn translated(b: Aabb, t: Vec3) Aabb {
        return .{ .min = b.min + t, .max = b.max + t };
    }

    /// 按双精度平移：结果向外取整，仍然包住。
    pub fn translatedDouble(b: Aabb, t: Vec3d) Aabb {
        return fromDouble(vec.cast(f64, b.min) + t, vec.cast(f64, b.max) + t);
    }

    /// 变换后的包围盒：从平移出发，每列乘 min / max 分量取较小和较大的累加（Jolt 的写法，空盒子原样返回）。
    pub fn transformed(b: Aabb, m: Mat4) Aabb {
        if (b.isEmpty()) return b;
        var lo = vec.xyz(m.cols[3]);
        var hi = lo;
        inline for (0..3) |c| {
            const col = vec.xyz(m.cols[c]);
            const p = col * @as(Vec3, @splat(b.min[c]));
            const q = col * @as(Vec3, @splat(b.max[c]));
            lo += @min(p, q);
            hi += @max(p, q);
        }
        return .{ .min = lo, .max = hi };
    }

    /// 按分量缩放，负缩放也对。
    pub fn scaled(b: Aabb, s: Vec3) Aabb {
        return fromTwoPoints(b.min * s, b.max * s);
    }

    /// 凸体的支撑点：沿 `dir` 最远的角。
    pub fn support(b: Aabb, dir: Vec3) Vec3 {
        return @select(f32, dir < @as(Vec3, @splat(0)), b.min, b.max);
    }

    /// 外法线最接近 `-dir` 的那个面的 4 个顶点（Jolt 的约定和顺序：顺着 dir 看过去最先碰到的面）。
    pub fn supportingFace(b: Aabb, dir: Vec3) [4]Vec3 {
        const lo = b.min;
        const hi = b.max;
        const axis = vec.maxComponentIndex(@abs(dir));
        const d: [3]f32 = dir; // 向量下标要编译期已知，运行时下标走数组
        const neg = d[axis] < 0;
        return switch (axis) {
            0 => if (neg)
                .{ .{ hi[0], lo[1], lo[2] }, .{ hi[0], hi[1], lo[2] }, .{ hi[0], hi[1], hi[2] }, .{ hi[0], lo[1], hi[2] } }
            else
                .{ .{ lo[0], lo[1], lo[2] }, .{ lo[0], lo[1], hi[2] }, .{ lo[0], hi[1], hi[2] }, .{ lo[0], hi[1], lo[2] } },
            1 => if (neg)
                .{ .{ lo[0], hi[1], lo[2] }, .{ lo[0], hi[1], hi[2] }, .{ hi[0], hi[1], hi[2] }, .{ hi[0], hi[1], lo[2] } }
            else
                .{ .{ lo[0], lo[1], lo[2] }, .{ hi[0], lo[1], lo[2] }, .{ hi[0], lo[1], hi[2] }, .{ lo[0], lo[1], hi[2] } },
            else => if (neg)
                .{ .{ lo[0], lo[1], hi[2] }, .{ hi[0], lo[1], hi[2] }, .{ hi[0], hi[1], hi[2] }, .{ lo[0], hi[1], hi[2] } }
            else
                .{ .{ lo[0], lo[1], lo[2] }, .{ lo[0], hi[1], lo[2] }, .{ hi[0], hi[1], lo[2] }, .{ hi[0], lo[1], lo[2] } },
        };
    }

    /// 盒子里（或表面上）离 `p` 最近的点。
    pub fn closestPoint(b: Aabb, p: Vec3) Vec3 {
        return @min(@max(p, b.min), b.max);
    }

    /// 到 `p` 的距离平方（点在盒子里时是 0）。
    pub fn sqDistanceTo(b: Aabb, p: Vec3) f32 {
        return vec.lengthSq(b.closestPoint(p) - p);
    }
};

/// 双精度的轴对齐包围盒（绝对坐标：网格布尔、导航、三角网格）。空盒子是 min = +∞、max = -∞（字段默认值，`.{}` 就是空的）：
/// 和 Manifold 一致，空网格的尺度不是有限数，调用方靠 `isFinite` 认出来；单精度的 `Aabb` 照 Jolt 用有限的 ±FLT_MAX。
pub const Aabbd = struct {
    min: Vec3d = @splat(std.math.inf(f64)),
    max: Vec3d = @splat(-std.math.inf(f64)),

    pub const empty: Aabbd = .{};

    pub fn fromTwoPoints(a: Vec3d, b: Vec3d) Aabbd {
        return .{ .min = @min(a, b), .max = @max(a, b) };
    }

    pub fn isEmpty(b: Aabbd) bool {
        return @reduce(.Or, b.min > b.max);
    }

    pub fn addPoint(b: Aabbd, p: Vec3d) Aabbd {
        return .{ .min = @min(b.min, p), .max = @max(b.max, p) };
    }

    pub fn merge(a: Aabbd, b: Aabbd) Aabbd {
        return .{ .min = @min(a.min, b.min), .max = @max(a.max, b.max) };
    }

    pub fn size(b: Aabbd) Vec3d {
        return b.max - b.min;
    }

    pub fn center(b: Aabbd) Vec3d {
        return @as(Vec3d, @splat(0.5)) * (b.max + b.min);
    }

    /// 包含的点里绝对值最大的坐标（容差按它的尺度取）
    pub fn maxAbsCoord(b: Aabbd) f64 {
        return @reduce(.Max, @max(@abs(b.min), @abs(b.max)));
    }

    pub fn contains(b: Aabbd, p: Vec3d) bool {
        return @reduce(.And, p >= b.min) and @reduce(.And, b.max >= p);
    }

    pub fn overlaps(a: Aabbd, b: Aabbd) bool {
        return @reduce(.And, a.min <= b.max) and @reduce(.And, a.max >= b.min);
    }

    pub fn isFinite(b: Aabbd) bool {
        return vec.isFinite(b.min) and vec.isFinite(b.max);
    }

    /// 轴对齐的仿射变换（旋转是 90° 的倍数）：只变换两个角
    pub fn transformedAxisAligned(b: Aabbd, t: Mat3x4d) Aabbd {
        return fromTwoPoints(t.mulPoint(b.min), t.mulPoint(b.max));
    }
};

/// 无限平面：x · normal + constant = 0。
pub const Plane = struct {
    /// xyz 是法线，w 是常数
    nc: Vec4,

    pub fn init(n: Vec3, c: f32) Plane {
        return .{ .nc = vec.extend(n, c) };
    }

    pub fn fromPointAndNormal(p: Vec3, n: Vec3) Plane {
        return init(n, -vec.dot(n, p));
    }

    /// 双精度的点：常数在 f64 里算，更准。
    pub fn fromPointAndNormalDouble(p: Vec3d, n: Vec3) Plane {
        return init(n, -@as(f32, @floatCast(vec.dot(vec.cast(f64, n), p))));
    }

    /// 三点逆时针。
    pub fn fromPointsCcw(a: Vec3, b: Vec3, c: Vec3) Plane {
        return fromPointAndNormal(a, vec.normalize(vec.cross(b - a, c - a)));
    }

    pub fn normal(p: Plane) Vec3 {
        return vec.xyz(p.nc);
    }

    pub fn constant(p: Plane) f32 {
        return p.nc[3];
    }

    /// 沿法线方向移动（正数往法线那边）。
    pub fn offset(p: Plane, distance: f32) Plane {
        return .{ .nc = p.nc - Vec4{ 0, 0, 0, distance } };
    }

    pub fn transformed(p: Plane, m: Mat4) Plane {
        const n = m.mulDir(p.normal());
        return init(n, p.constant() - vec.dot(vec.xyz(m.cols[3]), n));
    }

    /// 按分量缩放，非等比、负缩放也对。
    pub fn scaled(p: Plane, s: Vec3) Plane {
        const n = p.normal() / s;
        const len = vec.length(n);
        return init(n / @as(Vec3, @splat(len)), p.constant() / len);
    }

    pub fn signedDistance(p: Plane, point: Vec3) f32 {
        return vec.dot(point, p.normal()) + p.constant();
    }

    pub fn projectPoint(p: Plane, point: Vec3) Vec3 {
        return point - vec.scale(p.normal(), p.signedDistance(point));
    }

    /// 三个平面的交点；有两个平行时为 null。
    pub fn intersect3(p1: Plane, p2: Plane, p3: Plane) ?Vec3 {
        const a = p1.nc;
        const b = p2.nc;
        const c = p3.nc;
        const denom = vec.dot(vec.xyz(a), vec.cross(vec.xyz(b), vec.xyz(c)));
        if (denom == 0) return null;
        const S = struct {
            fn sw(v: Vec4, comptime m: [3]i32) Vec3 {
                return @shuffle(f32, v, undefined, m);
            }
        };
        const aw: Vec3 = @splat(a[3]);
        const num = aw * (S.sw(b, .{ 2, 0, 1 }) * S.sw(c, .{ 1, 2, 0 }) - S.sw(b, .{ 1, 2, 0 }) * S.sw(c, .{ 2, 0, 1 })) +
            S.sw(a, .{ 1, 0, 0 }) * (S.sw(b, .{ 3, 2, 3 }) * S.sw(c, .{ 2, 3, 1 }) - S.sw(b, .{ 2, 3, 1 }) * S.sw(c, .{ 3, 2, 3 })) +
            S.sw(a, .{ 2, 2, 1 }) * (S.sw(b, .{ 1, 3, 0 }) * S.sw(c, .{ 3, 0, 3 }) - S.sw(b, .{ 3, 0, 3 }) * S.sw(c, .{ 1, 3, 0 }));
        return num / @as(Vec3, @splat(denom));
    }
};

const testing = std.testing;

test "包围盒：空盒、并、包含、相交、变换、支撑点和支撑面" {
    try testing.expect(Aabb.empty.isEmpty());
    try testing.expect(vec.approxEq(Aabb.empty.center(), .{ 0, 0, 0 }, 0)); // 有限值，不出 NaN
    const b = Aabb.empty.addPoint(.{ -1, -1, -1 }).addPoint(.{ 1, 1, 1 });
    try testing.expect(!b.isEmpty() and b.contains(.{ 0, 0.5, 1 }) and !b.contains(.{ 0, 0, 1.1 }));
    try testing.expect(b.overlaps(.fromCenterHalf(.{ 1.5, 0, 0 }, .{ 0.6, 0.1, 0.1 })));
    try testing.expect(b.containsBox(.fromCenterRadius(.{ 0, 0, 0 }, 0.5)));
    const r = b.transformed(Mat4.fromQuat(.fromAxisAngle(.{ 0, 0, 1 }, std.math.pi / 4.0)));
    try testing.expectApproxEqAbs(std.math.sqrt2, r.max[0], 1e-5); // 转 45° 后变宽
    try testing.expectApproxEqAbs(1, r.max[2], 1e-6);
    try testing.expectEqual(Vec3{ 1, -1, 1 }, b.support(.{ 1, -2, 0 }));
    try testing.expectEqual(Vec3{ -1, -1, -1 }, b.supportingFace(.{ 0, 3, -1 })[0]); // y 最小的面
    try testing.expectEqual(Vec3{ -1, 1, -1 }, b.supportingFace(.{ 0, -3, 1 })[0]); // y 最大的面
    try testing.expectEqual(4, b.sqDistanceTo(.{ 3, 0, 0 }));
    try testing.expect(b.overlapsPlane(.fromPointAndNormal(.{ 0.5, 0, 0 }, .{ 1, 0, 0 })));
    try testing.expect(!b.overlapsPlane(.fromPointAndNormal(.{ 2, 0, 0 }, .{ 1, 0, 0 })));
    // 双精度平移：向外取整，仍然包住
    const t = b.translatedDouble(.{ 1e8 + 0.3, 0, 0 });
    try testing.expect(@as(f64, t.min[0]) <= 1e8 + 0.3 - 1 and @as(f64, t.max[0]) >= 1e8 + 0.3 + 1);
}

test "双精度包围盒：空盒是 ±∞（不是有限数）、并、尺度、相交、轴对齐变换" {
    var b: Aabbd = .{};
    try std.testing.expect(b.isEmpty() and !b.isFinite());
    b = b.addPoint(.{ 1, -3, 2 }).addPoint(.{ -1, 2, 0 });
    try std.testing.expectEqual(@as(f64, 3), b.maxAbsCoord());
    try std.testing.expectEqual(Vec3d{ 0, -0.5, 1 }, b.center());
    try std.testing.expect(b.contains(.{ 0, 0, 1 }) and !b.contains(.{ 0, 0, 3 }));
    try std.testing.expect(b.overlaps(Aabbd.fromTwoPoints(.{ 1, 2, 2 }, .{ 5, 5, 5 })));
    try std.testing.expect(!b.overlaps(Aabbd.fromTwoPoints(.{ 1.5, 0, 0 }, .{ 5, 5, 5 })));
    const t: Mat3x4d = .{ .cols = .{ .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 10, 0, 0 } } };
    const moved = b.transformedAxisAligned(t);
    try std.testing.expectEqual(Vec3d{ 9, -3, 0 }, moved.min);
    try std.testing.expectEqual(Vec3d{ 11, 2, 2 }, moved.max);
}

test "平面：有符号距离、变换、缩放、三平面交点" {
    const p = Plane.fromPointAndNormal(.{ 0, 2, 0 }, .{ 0, 1, 0 });
    try testing.expectEqual(3, p.signedDistance(.{ 7, 5, 1 }));
    try testing.expectEqual(Vec3{ 7, 2, 1 }, p.projectPoint(.{ 7, 5, 1 }));
    const moved = p.transformed(Mat4.translation(.{ 0, 1, 0 }));
    try testing.expectApproxEqAbs(0, moved.signedDistance(.{ 0, 3, 0 }), 1e-6);
    const s = p.scaled(.{ 1, 2, 1 });
    try testing.expectApproxEqAbs(0, s.signedDistance(.{ 0, 4, 0 }), 1e-6);
    const x = Plane.intersect3(.fromPointAndNormal(.{ 1, 0, 0 }, .{ 1, 0, 0 }), .fromPointAndNormal(.{ 0, 2, 0 }, .{ 0, 1, 0 }), .fromPointAndNormal(.{ 0, 0, 3 }, .{ 0, 0, 1 })).?;
    try testing.expect(vec.approxEq(x, .{ 1, 2, 3 }, 1e-6));
    try testing.expectEqual(null, Plane.intersect3(p, p, .fromPointAndNormal(.{ 0, 0, 0 }, .{ 1, 0, 0 })));
}
