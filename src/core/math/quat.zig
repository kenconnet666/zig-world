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
    /// 运算顺序和 Jolt Quat.inl 的 SSE + FMA 版一样（本机有 FMA，Jolt 按 CPU 特性开了 JPH_USE_FMADD）：
    /// [(aw + bz) + (dx - cy), (bw + cx) + (dy - az), (cw + ay) + (dz - bx), -(ax + by) + (dw - cz)]，
    /// 其中乘加是融合的（物理和 C++ 版对照：约束里接近限位时转动轴是两个几乎一样的方向的叉积，差一位就会发散）
    pub fn mul(lhs: Quat, rhs: Quat) Quat {
        const l = lhs.v;
        const r = rhs.v;
        const abca: Vec4 = .{ l[0], l[1], l[2], l[0] };
        const bcab: Vec4 = .{ l[1], l[2], l[0], l[1] };
        const cabc: Vec4 = .{ l[2], l[0], l[1], l[2] };
        const dddd: Vec4 = @splat(l[3]);
        const wwwx: Vec4 = .{ r[3], r[3], r[3], r[0] };
        const zxyy: Vec4 = .{ r[2], r[0], r[1], r[1] };
        const yzxz: Vec4 = .{ r[1], r[2], r[0], r[2] };
        const m2 = bcab * zxyy;
        var m3 = @mulAdd(Vec4, abca, wwwx, m2);
        m3[3] = -m3[3];
        const m5 = @mulAdd(Vec4, -cabc, yzxz, m3);
        return .{ .v = @mulAdd(Vec4, dddd, r, m5) };
    }

    /// 旋转一个向量：v' = v + 2·(w·(q×v) + q×(q×v))。
    /// 运算顺序和 Jolt Quat.inl 的 operator *(Vec3) 一样（叉积写成 yzx 混洗，物理和 C++ 版对照）
    pub fn rotate(q: Quat, v: Vec3) Vec3 {
        const xyz_ = vec.xyz(q.v);
        const yzx_ = yzx(xyz_);
        const q_cross_p = yzx(yzx(v) * xyz_ - yzx_ * v);
        const q_cross_q_cross_p = yzx(yzx(q_cross_p) * xyz_ - yzx_ * q_cross_p);
        const t = vec.scale(q_cross_p, q.v[3]) + q_cross_q_cross_p;
        return v + (t + t);
    }

    fn yzx(v: Vec3) Vec3 {
        return @shuffle(f32, v, undefined, @Vector(3, i32){ 1, 2, 0 });
    }

    /// 旋转 x / y / z 轴（上游 RotateAxisX / Y / Z，展开的写法）
    pub fn rotateAxisX(q: Quat) Vec3 {
        const t = q.v + q.v;
        return vec.xyz(vec.scale(q.v, t[0]) + vec.scale(Vec4{ q.v[3], q.v[2], q.v[1], q.v[0] }, t[3]) * Vec4{ 1, 1, -1, 1 } - Vec4{ 1, 0, 0, 0 });
    }

    pub fn rotateAxisY(q: Quat) Vec3 {
        const t = q.v + q.v;
        return vec.xyz(vec.scale(q.v, t[1]) + vec.scale(Vec4{ q.v[2], q.v[3], q.v[0], q.v[1] }, t[3]) * Vec4{ -1, 1, 1, 1 } - Vec4{ 0, 1, 0, 0 });
    }

    pub fn rotateAxisZ(q: Quat) Vec3 {
        const t = q.v + q.v;
        return vec.xyz(vec.scale(q.v, t[2]) + vec.scale(Vec4{ q.v[1], q.v[0], q.v[3], q.v[2] }, t[3]) * Vec4{ 1, -1, 1, 1 } - Vec4{ 0, 0, 1, 0 });
    }

    /// 摆动-扭转分解：q = swing·twist，twist 只绕 x 轴、swing.x = 0（上游 GetSwingTwist）
    pub fn swingTwist(q: Quat) struct { swing: Quat, twist: Quat } {
        const x = q.v[0];
        const y = q.v[1];
        const z = q.v[2];
        const w = q.v[3];
        const s = @sqrt(w * w + x * x);
        // x 和 w 都是 0：绕 y 或 z 转 180°
        if (s == 0) return .{ .swing = q, .twist = identity };
        return .{ .swing = .{ .v = .{ 0, (w * y - x * z) / s, (w * z + x * y) / s, s } }, .twist = .{ .v = .{ x / s, 0, 0, w / s } } };
    }

    /// 只留绕单位轴 axis 的扭转部分（上游 GetTwist）
    pub fn twist(q: Quat, axis: Vec3) Quat {
        const t: Vec4 = vec.extend(vec.scale(axis, vec.dot(q.xyz(), axis)), q.v[3]);
        const len_sq = vec.dot(t, t);
        return if (len_sq != 0) .{ .v = t / @as(Vec4, @splat(@sqrt(len_sq))) } else identity;
    }

    /// 欧拉角（弧度，先绕 x、再 y、再 z，也就是 q = qz·qy·qx；上游 sEulerAngles）
    pub fn fromEulerAngles(angles: Vec3) Quat {
        const x = vec.sinCos(0.5 * angles[0]);
        const y = vec.sinCos(0.5 * angles[1]);
        const z = vec.sinCos(0.5 * angles[2]);
        return .{ .v = .{
            z.cos * x.sin * y.cos - z.sin * x.cos * y.sin,
            z.cos * x.cos * y.sin + z.sin * x.sin * y.cos,
            z.sin * x.cos * y.cos - z.cos * x.sin * y.sin,
            z.cos * x.cos * y.cos + z.sin * x.sin * y.sin,
        } };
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

test "四元数：转坐标轴、摆动-扭转分解、绕轴转角" {
    const q = Quat.fromAxisAngle(vec.normalize(Vec3{ 0.3, -1, 2 }), 1.3);
    try testing.expect(vec.approxEq(q.rotateAxisX(), q.rotate(.{ 1, 0, 0 }), 1e-6));
    try testing.expect(vec.approxEq(q.rotateAxisY(), q.rotate(.{ 0, 1, 0 }), 1e-6));
    try testing.expect(vec.approxEq(q.rotateAxisZ(), q.rotate(.{ 0, 0, 1 }), 1e-6));
    const st = q.swingTwist();
    try testing.expect(st.swing.mul(st.twist).approxEq(q, 1e-6));
    try testing.expectEqual(@as(f32, 0), st.swing.v[0]);
    try testing.expectEqual(@as(f32, 0), st.twist.v[1]);
    const about_y = Quat.fromAxisAngle(.{ 0, 1, 0 }, 0.7);
    try testing.expectApproxEqAbs(@as(f32, 0.7), about_y.rotationAngle(.{ 0, 1, 0 }), 1e-6);
}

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
