//! 世界变换和包围盒。位置用 f64（大世界里离原点几十公里也不抖），旋转和缩放用 f32。
//! 渲染时不把世界坐标直接转 f32：先减去相机位置（在 f64 里减），再转成 f32 的相对矩阵（`matrixRelativeTo`）。
const std = @import("std");
const vec = @import("vec.zig");
const Quat = @import("quat.zig").Quat;
const Mat4 = @import("mat.zig").Mat4;
const Vec3 = vec.Vec3;
const Vec3d = vec.Vec3d;

pub const Transform = struct {
    position: Vec3d = .{ 0, 0, 0 },
    rotation: Quat = .identity,
    scale: Vec3 = .{ 1, 1, 1 },

    pub const identity: Transform = .{};

    /// 子节点的本地变换 → 世界变换（`parent.mul(local)`）。缩放按分量相乘；父节点非等比缩放 + 子节点旋转时
    /// 真实结果是剪切，TRS 表示不了，这里和多数引擎一样近似。
    pub fn mul(parent: Transform, local: Transform) Transform {
        return .{
            .position = parent.applyPoint(local.position),
            .rotation = parent.rotation.mul(local.rotation),
            .scale = parent.scale * local.scale,
        };
    }

    /// 变换一个点（先缩放、再旋转、再平移）。点是 f64，旋转在 f32 里做——本地偏移不会大到丢精度。
    pub fn applyPoint(t: Transform, p: Vec3d) Vec3d {
        const local = vec.cast(f32, p) * t.scale;
        return t.position + vec.cast(f64, t.rotation.rotate(local));
    }

    pub fn applyDir(t: Transform, d: Vec3) Vec3 {
        return t.rotation.rotate(d);
    }

    /// 逆变换（缩放有 0 分量时结果是 inf，由调用方保证不会发生）。
    pub fn inverse(t: Transform) Transform {
        const inv_rot = t.rotation.inverse();
        const inv_scale = @as(Vec3, @splat(1)) / t.scale;
        const p = inv_rot.rotate(vec.cast(f32, -t.position)) * inv_scale;
        return .{ .position = vec.cast(f64, p), .rotation = inv_rot, .scale = inv_scale };
    }

    /// 相对 `origin`（一般是相机位置）的 f32 矩阵：平移部分先在 f64 里相减。
    pub fn matrixRelativeTo(t: Transform, origin: Vec3d) Mat4 {
        return Mat4.fromTrs(vec.cast(f32, t.position - origin), t.rotation, t.scale);
    }

    pub fn approxEq(a: Transform, b: Transform, tolerance: f32) bool {
        return vec.approxEq(a.position, b.position, tolerance) and a.rotation.approxEq(b.rotation, tolerance) and vec.approxEq(a.scale, b.scale, tolerance);
    }
};

/// 轴对齐包围盒。空盒子是 min = +inf、max = -inf，并上任何东西都得到那个东西。
pub const Aabb = struct {
    min: Vec3,
    max: Vec3,

    pub const empty: Aabb = .{ .min = @splat(std.math.inf(f32)), .max = @splat(-std.math.inf(f32)) };

    pub fn fromCenterHalf(c: Vec3, half: Vec3) Aabb {
        return .{ .min = c - half, .max = c + half };
    }

    pub fn isEmpty(b: Aabb) bool {
        return @reduce(.Or, b.min > b.max);
    }

    pub fn addPoint(b: Aabb, p: Vec3) Aabb {
        return .{ .min = @min(b.min, p), .max = @max(b.max, p) };
    }

    pub fn merge(a: Aabb, b: Aabb) Aabb {
        return .{ .min = @min(a.min, b.min), .max = @max(a.max, b.max) };
    }

    pub fn center(b: Aabb) Vec3 {
        return (b.min + b.max) * @as(Vec3, @splat(0.5));
    }

    pub fn halfExtents(b: Aabb) Vec3 {
        return (b.max - b.min) * @as(Vec3, @splat(0.5));
    }

    pub fn contains(b: Aabb, p: Vec3) bool {
        return @reduce(.And, p >= b.min) and @reduce(.And, p <= b.max);
    }

    pub fn overlaps(a: Aabb, b: Aabb) bool {
        return @reduce(.And, a.min <= b.max) and @reduce(.And, b.min <= a.max);
    }

    /// 变换后的包围盒（Arvo 的方法：中心变换，半长用矩阵绝对值乘，不用变换 8 个角）。
    pub fn transformed(b: Aabb, m: Mat4) Aabb {
        if (b.isEmpty()) return b;
        const c = m.mulPoint(b.center());
        const h = b.halfExtents();
        const e = vec.xyz(@abs(m.cols[0])) * @as(Vec3, @splat(h[0])) + vec.xyz(@abs(m.cols[1])) * @as(Vec3, @splat(h[1])) + vec.xyz(@abs(m.cols[2])) * @as(Vec3, @splat(h[2]));
        return .{ .min = c - e, .max = c + e };
    }
};

const testing = std.testing;

test "变换：父子复合、逆、和矩阵一致" {
    const parent: Transform = .{ .position = .{ 10, 0, 0 }, .rotation = .fromAxisAngle(.{ 0, 1, 0 }, std.math.pi / 2.0), .scale = .{ 2, 2, 2 } };
    const child: Transform = .{ .position = .{ 1, 0, 0 } };
    const world = parent.mul(child);
    // 子节点在父节点 +x 方向 1 米：缩放 2 倍、绕 y 转 90° 后在 -z 2 米
    try testing.expect(vec.approxEq(world.position, .{ 10, 0, -2 }, 1e-6));
    try testing.expect(parent.mul(parent.inverse()).approxEq(.identity, 1e-5));
    const m = parent.matrixRelativeTo(.{ 0, 0, 0 });
    try testing.expect(vec.approxEq(m.mulPoint(.{ 1, 0, 0 }), vec.cast(f32, world.position), 1e-5));
}

test "变换：离原点很远时相对相机的矩阵仍然精确" {
    const far: Transform = .{ .position = .{ 50_000_000.25, 0, 0 } }; // 5 万公里外
    const camera: Vec3d = .{ 50_000_000.0, 0, 0 };
    // 直接转 f32 会丢掉 0.25（f32 在 5e7 附近的间隔是 4）
    try testing.expect(@as(f32, @floatCast(far.position[0])) == 50_000_000.0);
    try testing.expectEqual(0.25, far.matrixRelativeTo(camera).cols[3][0]);
}

test "包围盒：空盒、并、包含、相交、旋转后的包围盒" {
    try testing.expect(Aabb.empty.isEmpty());
    const b = Aabb.empty.addPoint(.{ -1, -1, -1 }).addPoint(.{ 1, 1, 1 });
    try testing.expect(!b.isEmpty() and b.contains(.{ 0, 0.5, 1 }) and !b.contains(.{ 0, 0, 1.1 }));
    try testing.expect(b.overlaps(.fromCenterHalf(.{ 1.5, 0, 0 }, .{ 0.6, 0.1, 0.1 })));
    const r = b.transformed(Mat4.fromQuat(.fromAxisAngle(.{ 0, 0, 1 }, std.math.pi / 4.0)));
    try testing.expectApproxEqAbs(std.math.sqrt2, r.max[0], 1e-5); // 转 45° 后变宽
    try testing.expectApproxEqAbs(1, r.max[2], 1e-6);
}
