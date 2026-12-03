//! 4×4 矩阵，列主序（`cols[j]` 是第 j 列），列向量约定：`p' = M * p`，`A.mul(B)` 先应用 B 再应用 A。
//! 按列直接上传给着色器（着色器里声明列主序）。
//!
//! 坐标约定（自己定的）：世界右手系、y 朝上，相机看向 -z（和 glTF、Jolt 一致）；投影到 Vulkan 的裁剪空间：
//! y 朝下（在投影矩阵里翻，视口不用负高度）、深度 [0, 1] 且**反向**（近平面 1、无穷远 0，浮点深度精度最好）。
const std = @import("std");
const vec = @import("vec.zig");
const Quat = @import("quat.zig").Quat;
const Vec3 = vec.Vec3;
const Vec4 = vec.Vec4;

/// 普通结构体：`@Vector` 没有保证的内存布局，不能放进 extern struct；上传 GPU 时用 `toArray`。
pub const Mat4 = struct {
    cols: [4]Vec4,

    /// 列主序的 16 个 f32（上传 GPU、存文件）。
    pub fn toArray(m: Mat4) [16]f32 {
        var out: [16]f32 = undefined;
        inline for (0..4) |j| out[j * 4 ..][0..4].* = m.cols[j];
        return out;
    }

    pub const identity: Mat4 = .{ .cols = .{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 1 } } };

    pub fn mul(a: Mat4, b: Mat4) Mat4 {
        var out: Mat4 = undefined;
        for (&out.cols, b.cols) |*o, c| o.* = a.mulVec(c);
        return out;
    }

    pub fn mulVec(m: Mat4, v: Vec4) Vec4 {
        return vec.scale(m.cols[0], v[0]) + vec.scale(m.cols[1], v[1]) + vec.scale(m.cols[2], v[2]) + vec.scale(m.cols[3], v[3]);
    }

    /// 变换点（w = 1，不做透视除法）。
    pub fn mulPoint(m: Mat4, p: Vec3) Vec3 {
        return vec.xyz(m.mulVec(vec.extend(p, 1)));
    }

    /// 变换方向（w = 0，不受平移影响）。
    pub fn mulDir(m: Mat4, d: Vec3) Vec3 {
        return vec.xyz(m.mulVec(vec.extend(d, 0)));
    }

    /// 用左上 3×3 的转置变换方向（纯旋转时就是逆旋转，把世界方向变到本地）。
    pub fn mulDirTransposed(m: Mat4, d: Vec3) Vec3 {
        return .{ vec.dot(vec.xyz(m.cols[0]), d), vec.dot(vec.xyz(m.cols[1]), d), vec.dot(vec.xyz(m.cols[2]), d) };
    }

    pub fn translationPart(m: Mat4) Vec3 {
        return vec.xyz(m.cols[3]);
    }

    pub fn column3(m: Mat4, comptime i: usize) Vec3 {
        return vec.xyz(m.cols[i]);
    }

    /// 第 i 行。`@Vector` 的下标必须编译期已知，所以 i 是 comptime。
    pub fn row(m: Mat4, comptime i: usize) Vec4 {
        return .{ m.cols[0][i], m.cols[1][i], m.cols[2][i], m.cols[3][i] };
    }

    pub fn transpose(m: Mat4) Mat4 {
        return .{ .cols = .{ m.row(0), m.row(1), m.row(2), m.row(3) } };
    }

    pub fn translation(t: Vec3) Mat4 {
        var m = identity;
        m.cols[3] = vec.extend(t, 1);
        return m;
    }

    pub fn scaling(s: Vec3) Mat4 {
        return .{ .cols = .{ .{ s[0], 0, 0, 0 }, .{ 0, s[1], 0, 0 }, .{ 0, 0, s[2], 0 }, .{ 0, 0, 0, 1 } } };
    }

    /// 单位四元数的旋转矩阵。移植自 JoltPhysics 56d45090 Jolt/Math/Mat44.inl 的 sRotation（MIT），运算顺序一样（物理对照用）
    pub fn fromQuat(q: Quat) Mat4 {
        const x = q.v[0];
        const y = q.v[1];
        const z = q.v[2];
        const w = q.v[3];
        const tx = x + x;
        const ty = y + y;
        const tz = z + z;
        const xx = tx * x;
        const yy = ty * y;
        const zz = tz * z;
        const xy = tx * y;
        const xz = tx * z;
        const xw = tx * w;
        const yz = ty * z;
        const yw = ty * w;
        const zw = tz * w;
        return .{ .cols = .{
            .{ (1 - yy) - zz, xy + zw, xz - yw, 0 },
            .{ xy - zw, (1 - zz) - xx, yz + xw, 0 },
            .{ xz + yw, yz - xw, (1 - xx) - yy, 0 },
            .{ 0, 0, 0, 1 },
        } };
    }

    // ── 左上 3×3 的运算（第四列恒为 (0, 0, 0, 1)），移植自 Jolt Mat44.inl，运算顺序一样 ──

    /// v 的叉乘矩阵：M·u = v × u（上游 sCrossProduct）
    pub fn crossProduct(v: Vec3) Mat4 {
        return .{ .cols = .{ .{ 0, v[2], -v[1], 0 }, .{ -v[2], 0, v[0], 0 }, .{ v[1], -v[0], 0, 0 }, .{ 0, 0, 0, 1 } } };
    }

    /// 对角是 (s, s, s, 1)（上游 sScale(float)）
    pub fn scale3x3(s: f32) Mat4 {
        return .{ .cols = .{ .{ s, 0, 0, 0 }, .{ 0, s, 0, 0 }, .{ 0, 0, s, 0 }, .{ 0, 0, 0, 1 } } };
    }

    /// 逐元素相加（上游 operator +）
    pub fn add(a: Mat4, b: Mat4) Mat4 {
        return .{ .cols = .{ a.cols[0] + b.cols[0], a.cols[1] + b.cols[1], a.cols[2] + b.cols[2], a.cols[3] + b.cols[3] } };
    }

    /// 逐元素乘数（上游 operator * (float)）
    pub fn scaled(m: Mat4, s: f32) Mat4 {
        const k: Vec4 = @splat(s);
        return .{ .cols = .{ m.cols[0] * k, m.cols[1] * k, m.cols[2] * k, m.cols[3] * k } };
    }

    /// a 的 3×3 乘 b 的 3×3（上游 Multiply3x3(Mat44)）
    pub fn mul3x3(a: Mat4, b: Mat4) Mat4 {
        var out: Mat4 = undefined;
        inline for (0..3) |i| out.cols[i] = vec.scale(a.cols[0], b.cols[i][0]) + vec.scale(a.cols[1], b.cols[i][1]) + vec.scale(a.cols[2], b.cols[i][2]);
        out.cols[3] = .{ 0, 0, 0, 1 };
        return out;
    }

    /// a 的 3×3 乘 b 的 3×3 的转置（上游 Multiply3x3RightTransposed）
    pub fn mul3x3RightTransposed(a: Mat4, b: Mat4) Mat4 {
        var out: Mat4 = undefined;
        inline for (0..3) |i| out.cols[i] = vec.scale(a.cols[0], b.cols[0][i]) + vec.scale(a.cols[1], b.cols[1][i]) + vec.scale(a.cols[2], b.cols[2][i]);
        out.cols[3] = .{ 0, 0, 0, 1 };
        return out;
    }

    /// 3×3 乘向量（上游 Multiply3x3(Vec3)）
    pub fn mul3x3Vec(m: Mat4, v: Vec3) Vec3 {
        return vec.xyz(vec.scale(m.cols[0], v[0]) + vec.scale(m.cols[1], v[1]) + vec.scale(m.cols[2], v[2]));
    }

    /// 3×3 的转置乘向量（上游 Multiply3x3Transposed：先转置再乘）
    pub fn mul3x3TransposedVec(m: Mat4, v: Vec3) Vec3 {
        return m.transposed3x3().mul3x3Vec(v);
    }

    /// 左上 3×3 转置，平移清零（上游 Transposed3x3）
    pub fn transposed3x3(m: Mat4) Mat4 {
        return .{ .cols = .{
            .{ m.cols[0][0], m.cols[1][0], m.cols[2][0], 0 },
            .{ m.cols[0][1], m.cols[1][1], m.cols[2][1], 0 },
            .{ m.cols[0][2], m.cols[1][2], m.cols[2][2], 0 },
            .{ 0, 0, 0, 1 },
        } };
    }

    /// 3×3 的行列式（上游 GetDeterminant3x3：x 轴点乘 y 轴精确叉乘 z 轴）
    pub fn determinant3x3(m: Mat4) f32 {
        return vec.dot(m.column3(0), vec.crossPrecise(m.column3(1), m.column3(2)));
    }

    /// 3×3 的逆；行列式是 0 时返回 null（上游 SetInversed3x3：伴随矩阵除以行列式）
    pub fn inversed3x3(m: Mat4) ?Mat4 {
        const det = m.determinant3x3();
        if (det == 0) return null;
        const e = struct {
            fn el(x: Mat4, comptime r: usize, comptime c: usize) f32 {
                return x.cols[c][r];
            }
        }.el;
        const d: Vec4 = @splat(det);
        return .{ .cols = .{
            (Vec4{ e(m, 1, 1), e(m, 1, 2), e(m, 1, 0), 0 } * Vec4{ e(m, 2, 2), e(m, 2, 0), e(m, 2, 1), 0 } - Vec4{ e(m, 1, 2), e(m, 1, 0), e(m, 1, 1), 0 } * Vec4{ e(m, 2, 1), e(m, 2, 2), e(m, 2, 0), 0 }) / d,
            (Vec4{ e(m, 0, 2), e(m, 0, 0), e(m, 0, 1), 0 } * Vec4{ e(m, 2, 1), e(m, 2, 2), e(m, 2, 0), 0 } - Vec4{ e(m, 0, 1), e(m, 0, 2), e(m, 0, 0), 0 } * Vec4{ e(m, 2, 2), e(m, 2, 0), e(m, 2, 1), 0 }) / d,
            (Vec4{ e(m, 0, 1), e(m, 0, 2), e(m, 0, 0), 0 } * Vec4{ e(m, 1, 2), e(m, 1, 0), e(m, 1, 1), 0 } - Vec4{ e(m, 0, 2), e(m, 0, 0), e(m, 0, 1), 0 } * Vec4{ e(m, 1, 1), e(m, 1, 2), e(m, 1, 0), 0 }) / d,
            .{ 0, 0, 0, 1 },
        } };
    }

    /// 旋转部分（左上 3×3，要是正交的）转成四元数。移植自 JoltPhysics 56d45090 Jolt/Math/Mat44.inl 的 GetQuaternion（MIT）
    pub fn toQuat(m: Mat4) Quat {
        const c = m.cols;
        const tr = c[0][0] + c[1][1] + c[2][2];
        if (tr >= 0) {
            const s = @sqrt(tr + 1);
            const is = 0.5 / s;
            return .{ .v = .{ (c[1][2] - c[2][1]) * is, (c[2][0] - c[0][2]) * is, (c[0][1] - c[1][0]) * is, 0.5 * s } };
        }
        const diag = [3]f32{ c[0][0], c[1][1], c[2][2] };
        var i: usize = 0;
        if (diag[1] > diag[0]) i = 1;
        if (diag[2] > diag[i]) i = 2;
        return switch (i) {
            0 => blk: {
                const s = @sqrt(c[0][0] - (c[1][1] + c[2][2]) + 1);
                const is = 0.5 / s;
                break :blk .{ .v = .{ 0.5 * s, (c[1][0] + c[0][1]) * is, (c[0][2] + c[2][0]) * is, (c[1][2] - c[2][1]) * is } };
            },
            1 => blk: {
                const s = @sqrt(c[1][1] - (c[2][2] + c[0][0]) + 1);
                const is = 0.5 / s;
                break :blk .{ .v = .{ (c[1][0] + c[0][1]) * is, 0.5 * s, (c[2][1] + c[1][2]) * is, (c[2][0] - c[0][2]) * is } };
            },
            else => blk: {
                const s = @sqrt(c[2][2] - (c[0][0] + c[1][1]) + 1);
                const is = 0.5 / s;
                break :blk .{ .v = .{ (c[0][2] + c[2][0]) * is, (c[2][1] + c[1][2]) * is, 0.5 * s, (c[0][1] - c[1][0]) * is } };
            },
        };
    }

    /// 平移 · 旋转 · 缩放（先缩放、再旋转、最后平移）。
    pub fn fromTrs(t: Vec3, r: Quat, s: Vec3) Mat4 {
        var m = fromQuat(r);
        inline for (0..3) |i| m.cols[i] = vec.scale(m.cols[i], s[i]);
        m.cols[3] = vec.extend(t, 1);
        return m;
    }

    /// 只有旋转和平移的矩阵的逆：旋转转置，平移变成 -Rᵀ·t（比一般求逆快、准）。
    pub fn inverseRigid(m: Mat4) Mat4 {
        var r = m;
        r.cols[3] = .{ 0, 0, 0, 1 };
        r = r.transpose();
        r.cols[3] = vec.extend(-m.mulDirTransposed(m.translationPart()), 1);
        return r;
    }

    /// m · translation(t)：在本地坐标里先平移 t。
    pub fn preTranslated(m: Mat4, t: Vec3) Mat4 {
        var r = m;
        r.cols[3] = vec.extend(m.mulPoint(t), 1);
        return r;
    }

    /// translation(t) · m：在世界坐标里再平移 t。
    pub fn postTranslated(m: Mat4, t: Vec3) Mat4 {
        var r = m;
        r.cols[3] += vec.extend(t, 0);
        return r;
    }

    /// 一般 4×4 矩阵的逆（余子式展开）；不可逆时返回 null。
    pub fn inverse(m: Mat4) ?Mat4 {
        // 按行取出 a[行][列]
        const a = [4][4]f32{ m.row(0), m.row(1), m.row(2), m.row(3) };
        const s0 = a[0][0] * a[1][1] - a[1][0] * a[0][1];
        const s1 = a[0][0] * a[1][2] - a[1][0] * a[0][2];
        const s2 = a[0][0] * a[1][3] - a[1][0] * a[0][3];
        const s3 = a[0][1] * a[1][2] - a[1][1] * a[0][2];
        const s4 = a[0][1] * a[1][3] - a[1][1] * a[0][3];
        const s5 = a[0][2] * a[1][3] - a[1][2] * a[0][3];
        const c5 = a[2][2] * a[3][3] - a[3][2] * a[2][3];
        const c4 = a[2][1] * a[3][3] - a[3][1] * a[2][3];
        const c3 = a[2][1] * a[3][2] - a[3][1] * a[2][2];
        const c2 = a[2][0] * a[3][3] - a[3][0] * a[2][3];
        const c1 = a[2][0] * a[3][2] - a[3][0] * a[2][2];
        const c0 = a[2][0] * a[3][1] - a[3][0] * a[2][1];
        const det = s0 * c5 - s1 * c4 + s2 * c3 + s3 * c2 - s4 * c1 + s5 * c0;
        if (det == 0 or !std.math.isFinite(det)) return null;
        const k = 1 / det;
        // b[行][列] 是逆矩阵
        const b = [4][4]f32{
            .{ (a[1][1] * c5 - a[1][2] * c4 + a[1][3] * c3) * k, (-a[0][1] * c5 + a[0][2] * c4 - a[0][3] * c3) * k, (a[3][1] * s5 - a[3][2] * s4 + a[3][3] * s3) * k, (-a[2][1] * s5 + a[2][2] * s4 - a[2][3] * s3) * k },
            .{ (-a[1][0] * c5 + a[1][2] * c2 - a[1][3] * c1) * k, (a[0][0] * c5 - a[0][2] * c2 + a[0][3] * c1) * k, (-a[3][0] * s5 + a[3][2] * s2 - a[3][3] * s1) * k, (a[2][0] * s5 - a[2][2] * s2 + a[2][3] * s1) * k },
            .{ (a[1][0] * c4 - a[1][1] * c2 + a[1][3] * c0) * k, (-a[0][0] * c4 + a[0][1] * c2 - a[0][3] * c0) * k, (a[3][0] * s4 - a[3][1] * s2 + a[3][3] * s0) * k, (-a[2][0] * s4 + a[2][1] * s2 - a[2][3] * s0) * k },
            .{ (-a[1][0] * c3 + a[1][1] * c1 - a[1][2] * c0) * k, (a[0][0] * c3 - a[0][1] * c1 + a[0][2] * c0) * k, (-a[3][0] * s3 + a[3][1] * s1 - a[3][2] * s0) * k, (a[2][0] * s3 - a[2][1] * s1 + a[2][2] * s0) * k },
        };
        return (Mat4{ .cols = .{ b[0], b[1], b[2], b[3] } }).transpose();
    }

    /// 观察矩阵（世界 → 相机）：相机在 `eye`、看向 `target`，`up` 大致朝上。相机空间看向 -z。
    pub fn lookAt(eye: Vec3, target: Vec3, up: Vec3) Mat4 {
        const f = vec.normalize(target - eye);
        const r = vec.normalize(vec.cross(f, up));
        const u = vec.cross(r, f);
        return .{ .cols = .{
            .{ r[0], u[0], -f[0], 0 },
            .{ r[1], u[1], -f[1], 0 },
            .{ r[2], u[2], -f[2], 0 },
            .{ -vec.dot(r, eye), -vec.dot(u, eye), vec.dot(f, eye), 1 },
        } };
    }

    /// 透视投影：反向深度、远平面在无穷远，输出 Vulkan 裁剪空间（y 朝下）。
    /// 近平面上的点深度是 1，越远越接近 0；深度测试用 GREATER，清成 0。
    pub fn perspectiveReverseZ(fov_y: f32, aspect: f32, near: f32) Mat4 {
        const f = 1 / @tan(fov_y * 0.5);
        return .{ .cols = .{
            .{ f / aspect, 0, 0, 0 },
            .{ 0, -f, 0, 0 },
            .{ 0, 0, 0, -1 },
            .{ 0, 0, near, 0 },
        } };
    }

    /// 正交投影（界面、阴影）：相机空间的盒子映射到 Vulkan 裁剪空间，y 朝下，反向深度（near → 1，far → 0）。
    pub fn orthographicReverseZ(left: f32, right: f32, bottom: f32, top: f32, near: f32, far: f32) Mat4 {
        const w = right - left;
        const h = top - bottom;
        const d = far - near;
        return .{ .cols = .{
            .{ 2 / w, 0, 0, 0 },
            .{ 0, -2 / h, 0, 0 },
            .{ 0, 0, 1 / d, 0 },
            .{ -(right + left) / w, (top + bottom) / h, far / d, 1 },
        } };
    }

    pub fn approxEq(a: Mat4, b: Mat4, tolerance: f32) bool {
        for (a.cols, b.cols) |x, y| if (!vec.approxEq(x, y, tolerance)) return false;
        return true;
    }
};

const testing = std.testing;

fn project(m: Mat4, p: Vec3) Vec3 {
    const c = m.mulVec(vec.extend(p, 1));
    return vec.xyz(c) / @as(Vec3, @splat(c[3]));
}

test "矩阵：乘法顺序、TRS、逆" {
    const t = Mat4.translation(.{ 1, 2, 3 });
    const s = Mat4.scaling(.{ 2, 2, 2 });
    // 先缩放再平移
    try testing.expectEqual(Vec3{ 3, 4, 5 }, t.mul(s).mulPoint(.{ 1, 1, 1 }));
    try testing.expectEqual(Vec3{ 2, 2, 2 }, t.mulDir(.{ 2, 2, 2 }));

    const r = Quat.fromAxisAngle(vec.normalize(Vec3{ 1, 2, 3 }), 0.7);
    const m = Mat4.fromTrs(.{ 5, -1, 2 }, r, .{ 1, 2, 3 });
    try testing.expect(m.approxEq(Mat4.translation(.{ 5, -1, 2 }).mul(Mat4.fromQuat(r)).mul(Mat4.scaling(.{ 1, 2, 3 })), 1e-5));
    try testing.expect(m.mul(m.inverse().?).approxEq(Mat4.identity, 1e-5));
    try testing.expectEqual(null, Mat4.scaling(.{ 1, 0, 1 }).inverse());
    // 刚体求逆和一般求逆一致；预 / 后平移
    const rt = Mat4.fromTrs(.{ 1, -2, 3 }, Quat.fromAxisAngle(vec.normalize(Vec3{ 1, 1, 0 }), 0.7), @splat(1));
    try testing.expect(rt.inverseRigid().approxEq(rt.inverse().?, 1e-5));
    try testing.expect(vec.approxEq(rt.preTranslated(.{ 1, 0, 0 }).mulPoint(@splat(0)), rt.mulPoint(.{ 1, 0, 0 }), 1e-6));
    try testing.expect(vec.approxEq(rt.postTranslated(.{ 1, 0, 0 }).mulPoint(@splat(0)), rt.mulPoint(@splat(0)) + Vec3{ 1, 0, 0 }, 1e-6));
}

test "矩阵：观察和反向深度透视投影（Vulkan 裁剪空间）" {
    const view = Mat4.lookAt(.{ 0, 0, 5 }, .{ 0, 0, 0 }, .{ 0, 1, 0 });
    try testing.expect(vec.approxEq(view.mulPoint(.{ 0, 0, 0 }), .{ 0, 0, -5 }, 1e-6)); // 目标在相机前方 -z
    const proj = Mat4.perspectiveReverseZ(std.math.pi / 2.0, 1, 0.1);
    try testing.expectApproxEqAbs(1, project(proj, .{ 0, 0, -0.1 })[2], 1e-6); // 近平面 → 1
    try testing.expect(project(proj, .{ 0, 0, -1e6 })[2] < 1e-6); // 很远 → 接近 0
    try testing.expect(project(proj, .{ 0, 1, -1 })[1] < 0); // 世界朝上 → 裁剪空间 y 为负（Vulkan y 朝下）
    try testing.expectApproxEqAbs(1, project(proj, .{ 1, 0, -1 })[0], 1e-6); // 90° 视角的边缘
    const ortho = Mat4.orthographicReverseZ(0, 100, 0, 50, 0, 10);
    try testing.expect(vec.approxEq(ortho.mulPoint(.{ 0, 50, 0 }), .{ -1, -1, 1 }, 1e-6)); // 左上、近
    try testing.expect(vec.approxEq(ortho.mulPoint(.{ 100, 0, -10 }), .{ 1, 1, 0 }, 1e-6)); // 右下、远
}

test "矩阵：3×3 运算（叉乘矩阵、乘转置、逆、和四元数互转）" {
    const v: Vec3 = .{ 1, -2, 3 };
    const u: Vec3 = .{ 0.5, 4, -1 };
    try testing.expect(vec.approxEq(Mat4.crossProduct(v).mul3x3Vec(u), vec.cross(v, u), 1e-6));
    const q = Quat.fromAxisAngle(vec.normalize(Vec3{ 1, 2, 3 }), 0.7);
    const r = Mat4.fromQuat(q);
    try testing.expect(vec.approxEq(r.mul3x3Vec(u), q.rotate(u), 1e-6));
    try testing.expect(r.toQuat().approxEq(q, 1e-6));
    const a = Mat4.crossProduct(v).add(Mat4.scale3x3(5));
    try testing.expect(Mat4.approxEq(a.mul3x3RightTransposed(r), a.mul3x3(r.transposed3x3()), 1e-5));
    const inv = a.inversed3x3().?;
    try testing.expect(Mat4.approxEq(inv.mul3x3(a), Mat4.identity, 1e-5));
    try testing.expect(Mat4.crossProduct(v).inversed3x3() == null); // 叉乘矩阵是奇异的
    try testing.expect(vec.approxEq(r.mul3x3TransposedVec(r.mul3x3Vec(u)), u, 1e-6));
}
