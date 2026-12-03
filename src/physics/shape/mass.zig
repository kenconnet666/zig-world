//! 质量和惯性张量（建物体时用）。移植自 JoltPhysics 56d45090 Jolt/Physics/Body/MassProperties.cpp、
//! Jolt/Math/EigenValueSymmetric.h（MIT）。
const std = @import("std");
const math = @import("core").math;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;

pub const MassProperties = struct {
    /// 质量（kg）
    mass: f32 = 0,
    /// 惯性张量（kg m²），只用左上 3×3，右下角是 1
    inertia: Mat4 = zero_inertia,

    const zero_inertia: Mat4 = .{ .cols = .{ .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 1 } } };

    /// 密度均匀的实心盒子（边长 size）。
    pub fn solidBox(size: Vec3, density: f32) MassProperties {
        const mass = size[0] * size[1] * size[2] * density;
        const sq = size * size;
        const d = (Vec3{ sq[1], sq[0], sq[0] } + Vec3{ sq[2], sq[2], sq[1] }) * @as(Vec3, @splat(mass / 12));
        return .{ .mass = mass, .inertia = diagonal(d) };
    }

    pub fn diagonal(d: Vec3) Mat4 {
        return Mat4.scaling(d);
    }

    /// 改质量，惯性张量按比例缩放。
    pub fn scaleToMass(p: *MassProperties, mass: f32) void {
        if (p.mass > 0) {
            const k = mass / p.mass;
            inline for (0..3) |i| p.inertia.cols[i] = math.scale(p.inertia.cols[i], k);
        }
        p.mass = mass;
    }

    /// 惯性对角线为 d 的实心盒子的尺寸。
    pub fn equivalentSolidBoxSize(mass: f32, d: Vec3) Vec3 {
        const k = d * @as(Vec3, @splat(12 / mass));
        return .{ @sqrt(0.5 * (-k[0] + k[1] + k[2])), @sqrt(0.5 * (k[0] - k[1] + k[2])), @sqrt(0.5 * (k[0] + k[1] - k[2])) };
    }

    fn at(m: *const Mat4, comptime r: usize, comptime c: usize) f32 {
        return m.cols[c][r];
    }

    fn set(m: *Mat4, comptime r: usize, comptime c: usize, v: f32) void {
        m.cols[c][r] = v;
    }

    /// 按分量缩放（分量可以是负的，翻转形状）。
    pub fn scale(p: *MassProperties, s: Vec3) void {
        // I_xx = Σm(y²+z²) 等；先分离出 Σm·x²、Σm·y²、Σm·z² = 0.5·tr(I) - 对角线，缩放后再拼回去
        const dg: Vec3 = .{ at(&p.inertia, 0, 0), at(&p.inertia, 1, 1), at(&p.inertia, 2, 2) };
        const xyz_sq = @as(Vec3, @splat(0.5 * (dg[0] + dg[1] + dg[2]))) - dg;
        const ss = s * s * xyz_sq;
        // 非对角元 I_xy = -Σx·y 等，直接乘
        const ixy = s[0] * s[1] * at(&p.inertia, 0, 1);
        const ixz = s[0] * s[2] * at(&p.inertia, 0, 2);
        const iyz = s[1] * s[2] * at(&p.inertia, 1, 2);
        set(&p.inertia, 0, 0, ss[1] + ss[2]);
        set(&p.inertia, 1, 1, ss[0] + ss[2]);
        set(&p.inertia, 2, 2, ss[0] + ss[1]);
        set(&p.inertia, 0, 1, ixy);
        set(&p.inertia, 1, 0, ixy);
        set(&p.inertia, 0, 2, ixz);
        set(&p.inertia, 2, 0, ixz);
        set(&p.inertia, 1, 2, iyz);
        set(&p.inertia, 2, 1, iyz);
        // 质量和体积成正比（缩放可能是负的，质量不能变负），惯性和质量成正比
        const k = @abs(s[0] * s[1] * s[2]);
        p.mass *= k;
        inline for (0..3) |i| p.inertia.cols[i] = math.scale(p.inertia.cols[i], k);
        p.inertia.cols[3] = .{ 0, 0, 0, 1 };
    }

    /// 用 3×3 旋转矩阵旋转惯性张量：R·I·Rᵀ。
    pub fn rotate(p: *MassProperties, r: Mat4) void {
        var r3 = r;
        r3.cols[3] = .{ 0, 0, 0, 1 };
        inline for (0..3) |i| r3.cols[i][3] = 0;
        var inertia = p.inertia;
        inertia.cols[3] = .{ 0, 0, 0, 0 };
        p.inertia = r3.mul(inertia).mul(r3.transpose());
        p.inertia.cols[3] = .{ 0, 0, 0, 1 };
    }

    /// 平移（平行轴定理：I' = I + m·(t²E - t·tᵀ)）。
    pub fn translate(p: *MassProperties, t: Vec3) void {
        const t2 = math.dot(t, t);
        inline for (0..3) |c| {
            var col: Vec3 = math.scale(t, -t[c]);
            col[c] += t2;
            p.inertia.cols[c] += math.extend(math.scale(col, p.mass), 0);
        }
        p.inertia.cols[3] = .{ 0, 0, 0, 1 };
    }

    pub const Principal = struct {
        /// 右手系的旋转 R（列是主轴）
        rotation: Mat4,
        /// 主惯量，从大到小
        diagonal: Vec3,
    };

    /// 特征分解：惯性张量 = R·D·R⁻¹（https://en.wikipedia.org/wiki/Moment_of_inertia 主轴一节）。失败时返回 null。
    pub fn principalMoments(p: MassProperties) ?Principal {
        var a: [3][3]f32 = undefined;
        inline for (0..3) |r| inline for (0..3) |c| {
            a[r][c] = p.inertia.cols[c][r];
        };
        const e = eigenSymmetric3(a) orelse return null;
        // 按特征值从大到小排
        var idx = [3]usize{ 0, 1, 2 };
        std.mem.sort(usize, &idx, e.values, struct {
            fn gt(v: [3]f32, l: usize, r: usize) bool {
                return v[l] > v[r];
            }
        }.gt);
        var rot = Mat4.identity;
        var d: Vec3 = undefined;
        inline for (0..3) |i| {
            rot.cols[i] = .{ e.vectors[0][idx[i]], e.vectors[1][idx[i]], e.vectors[2][idx[i]], 0 };
            d[i] = e.values[idx[i]];
        }
        // 保证是右手系
        if (math.dot(math.cross(math.xyz(rot.cols[0]), math.xyz(rot.cols[1])), math.xyz(rot.cols[2])) < 0) rot.cols[2] = -rot.cols[2];
        return .{ .rotation = rot, .diagonal = d };
    }
};

/// 对称 3×3 矩阵的特征值和特征向量（雅可比旋转，取自《Numerical Recipes》11.1，Jolt 改了下溢时的阈值）。
/// vectors 的第 j 列是第 j 个特征向量。
fn eigenSymmetric3(m: [3][3]f32) ?struct { values: [3]f32, vectors: [3][3]f32 } {
    const n = 3;
    var a = m;
    var v: [3][3]f32 = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    var d: [3]f32 = undefined;
    var b: [3]f32 = undefined;
    var z: [3]f32 = @splat(0);
    for (0..n) |i| {
        b[i] = a[i][i];
        d[i] = a[i][i];
    }
    const flt_min = std.math.floatMin(f32);
    for (0..50) |sweep| {
        var sm: f32 = 0;
        for (0..n - 1) |ip| for (ip + 1..n) |iq| {
            sm += @abs(a[ip][iq]);
        };
        const avg = sm / (n * n);
        if (avg < flt_min) return .{ .values = d, .vectors = v }; // 收敛到下溢
        const thresh: f32 = if (sweep < 4) 0.2 * avg else flt_min;
        for (0..n - 1) |ip| for (ip + 1..n) |iq| {
            const apq = a[ip][iq];
            const g0 = 100 * @abs(apq);
            if (sweep > 4 and @abs(d[ip]) + g0 == @abs(d[ip]) and @abs(d[iq]) + g0 == @abs(d[iq])) {
                a[ip][iq] = 0;
            } else if (@abs(apq) > thresh) {
                var h = d[iq] - d[ip];
                var t: f32 = undefined;
                if (@abs(h) + g0 == @abs(h)) {
                    t = apq / h;
                } else {
                    const theta = 0.5 * h / apq; // a_pq 很小时可能是无穷大，那时 t = 0，不影响算法
                    t = 1 / (@abs(theta) + @sqrt(1 + theta * theta));
                    if (theta < 0) t = -t;
                }
                const c = 1 / @sqrt(1 + t * t);
                const s = t * c;
                const tau = s / (1 + c);
                h = t * apq;
                a[ip][iq] = 0;
                z[ip] -= h;
                z[iq] += h;
                d[ip] -= h;
                d[iq] += h;
                const R = struct {
                    fn rot(mm: *[3][3]f32, i: usize, j: usize, k: usize, l: usize, ss: f32, tt: f32) void {
                        const g = mm[i][j];
                        const hh = mm[k][l];
                        mm[i][j] = g - ss * (hh + g * tt);
                        mm[k][l] = hh + ss * (g - hh * tt);
                    }
                };
                for (0..ip) |j| R.rot(&a, j, ip, j, iq, s, tau);
                for (ip + 1..iq) |j| R.rot(&a, ip, j, j, iq, s, tau);
                for (iq + 1..n) |j| R.rot(&a, ip, j, iq, j, s, tau);
                for (0..n) |j| R.rot(&v, j, ip, j, iq, s, tau);
            }
        };
        for (0..n) |i| {
            b[i] += z[i];
            d[i] = b[i];
            z[i] = 0;
        }
    }
    return null; // 迭代太多次
}

const testing = std.testing;

test "质量：盒子、缩放、平移（平行轴定理）、缩到指定质量" {
    var p = MassProperties.solidBox(.{ 2, 4, 6 }, 1);
    try testing.expectEqual(48, p.mass);
    try testing.expectApproxEqAbs(48.0 / 12.0 * (16 + 36), p.inertia.cols[0][0], 1e-4);
    // 缩放成 1×2×3 的盒子，和直接算一致
    p.scale(.{ 0.5, 0.5, -0.5 });
    const q = MassProperties.solidBox(.{ 1, 2, 3 }, 1);
    try testing.expectApproxEqAbs(q.mass, p.mass, 1e-5);
    inline for (0..3) |i| try testing.expectApproxEqAbs(q.inertia.cols[i][i], p.inertia.cols[i][i], 1e-5);
    // 平移：绕新原点的 I_xx 增加 m·(y²+z²)
    var t = q;
    t.translate(.{ 0, 1, 0 });
    try testing.expectApproxEqAbs(q.inertia.cols[0][0] + q.mass, t.inertia.cols[0][0], 1e-5);
    try testing.expectApproxEqAbs(q.inertia.cols[1][1], t.inertia.cols[1][1], 1e-5);
    t.scaleToMass(2 * t.mass);
    try testing.expectApproxEqAbs(2 * (q.inertia.cols[2][2] + q.mass), t.inertia.cols[2][2], 1e-4);
    try testing.expectEqual(1, t.inertia.cols[3][3]);
}

test "质量：旋转过的惯性张量分解回主轴" {
    var p = MassProperties.solidBox(.{ 1, 2, 3 }, 1000);
    const r = Mat4.fromQuat(math.Quat.fromAxisAngle(math.normalize(Vec3{ 1, 2, 3 }), 0.8));
    p.rotate(r);
    const pr = p.principalMoments().?;
    const q = MassProperties.solidBox(.{ 1, 2, 3 }, 1000);
    // 从大到小：I_xx（y、z 最长）> I_yy > I_zz
    try testing.expectApproxEqRel(q.inertia.cols[0][0], pr.diagonal[0], 1e-4);
    try testing.expectApproxEqRel(q.inertia.cols[1][1], pr.diagonal[1], 1e-4);
    try testing.expectApproxEqRel(q.inertia.cols[2][2], pr.diagonal[2], 1e-4);
    // R·D·Rᵀ 还原
    const back = pr.rotation.mul(Mat4.scaling(pr.diagonal)).mul(pr.rotation.transpose());
    inline for (0..3) |c| inline for (0..3) |rr| try testing.expectApproxEqAbs(p.inertia.cols[c][rr], back.cols[c][rr], 1e-2);
}
