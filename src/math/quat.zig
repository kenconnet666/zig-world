//! 四元数（旋转），分量 xyzw，和 Jolt、glTF 一致。
const std = @import("std");
const vec = @import("vec.zig");
const Vec3 = vec.Vec3;
const Vec4 = vec.Vec4;

pub const Quat = struct {
    /// x、y、z 是虚部，w 是实部
    v: Vec4,

    pub const identity: Quat = .{ .v = .{ 0, 0, 0, 1 } };

    /// 绕单位轴 `axis` 转 `angle` 弧度（右手定则；上游 Quat::sRotation，sin / cos 用 `vec.sinCos`）。
    pub fn fromAxisAngle(axis: Vec3, angle: f32) Quat {
        const sc = vec.sinCos(angle * 0.5);
        return .{ .v = .{ axis[0] * sc.sin, axis[1] * sc.sin, axis[2] * sc.sin, sc.cos } };
    }

    pub fn fromArray(a: [4]f32) Quat {
        return .{ .v = a };
    }

    pub fn toArray(q: Quat) [4]f32 {
        return q.v;
    }

    /// 先转 b 再转 a（和矩阵乘法的顺序一致）。
    pub fn mul(a: Quat, b: Quat) Quat {
        const av = vec.xyz(a.v);
        const bv = vec.xyz(b.v);
        const w = a.v[3] * b.v[3] - vec.dot(av, bv);
        const v = vec.scale(bv, a.v[3]) + vec.scale(av, b.v[3]) + vec.cross(av, bv);
        return .{ .v = vec.extend(v, w) };
    }

    /// 旋转一个向量（v' = v + 2w(q×v) + 2q×(q×v)）。
    pub fn rotate(q: Quat, v: Vec3) Vec3 {
        const u = vec.xyz(q.v);
        const t = vec.scale(vec.cross(u, v), 2);
        return v + vec.scale(t, q.v[3]) + vec.cross(u, t);
    }

    /// 虚部
    pub fn xyz(q: Quat) Vec3 {
        return vec.xyz(q.v);
    }

    /// 绕 axis 的转角（摆动-扭转分解取扭转部分，q(axis, θ) = [axis·sin(θ/2), cos(θ/2)]；上游 GetRotationAngle）
    pub fn rotationAngle(q: Quat, axis: Vec3) f32 {
        return if (q.v[3] == 0) std.math.pi else 2 * vec.atan(vec.dot(q.xyz(), axis) / q.v[3]);
    }

    /// w < 0 时取反（同一个旋转）（上游 EnsureWPositive）
    pub fn ensureWPositive(q: Quat) Quat {
        return if (std.math.signbit(q.v[3])) .{ .v = -q.v } else q;
    }

    pub fn conjugate(q: Quat) Quat {
        return .{ .v = q.v * Vec4{ -1, -1, -1, 1 } };
    }

    /// 单位四元数的逆就是共轭。
    pub fn inverse(q: Quat) Quat {
        return q.conjugate();
    }

    pub fn normalize(q: Quat) Quat {
        const n = vec.normalize(q.v);
        return if (vec.lengthSq(n) == 0) identity else .{ .v = n };
    }

    /// 球面插值，走短弧；夹角很小时退化成线性插值再单位化。
    pub fn slerp(a: Quat, b: Quat, t: f32) Quat {
        var d = vec.dot(a.v, b.v);
        var bv = b.v;
        if (d < 0) {
            d = -d;
            bv = -bv;
        }
        if (d > 0.9995) return (Quat{ .v = vec.lerp(a.v, bv, t) }).normalize();
        const theta = std.math.acos(d);
        const s = @sin(theta);
        return .{ .v = vec.scale(a.v, @sin((1 - t) * theta) / s) + vec.scale(bv, @sin(t * theta) / s) };
    }

    pub fn approxEq(a: Quat, b: Quat, tolerance: f32) bool {
        // q 和 -q 是同一个旋转
        return vec.approxEq(a.v, b.v, tolerance) or vec.approxEq(a.v, -b.v, tolerance);
    }
};

const testing = std.testing;

test "四元数：绕轴旋转、复合、逆、插值" {
    const quarter = Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi / 2.0);
    // 绕 y 转 90°：x → -z（右手系）
    try testing.expect(vec.approxEq(quarter.rotate(.{ 1, 0, 0 }), .{ 0, 0, -1 }, 1e-6));
    const half = quarter.mul(quarter);
    try testing.expect(vec.approxEq(half.rotate(.{ 1, 0, 0 }), .{ -1, 0, 0 }, 1e-6));
    try testing.expect(quarter.mul(quarter.inverse()).approxEq(Quat.identity, 1e-6));
    // 不插到正好 180° 的：那时两条弧一样长，w 的符号差一点舍入就走另一边
    try testing.expect(Quat.slerp(Quat.identity, quarter, 0.5).approxEq(Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi / 4.0), 1e-5));
    // 先转 b 再转 a
    const about_x = Quat.fromAxisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0);
    const v: Vec3 = .{ 0, 0, 1 };
    try testing.expect(vec.approxEq(about_x.mul(quarter).rotate(v), about_x.rotate(quarter.rotate(v)), 1e-6));
}
