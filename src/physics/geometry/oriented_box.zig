//! 定向包围盒（OBB）和它的重叠测试（分离轴定理，15 条轴）。
//! 出自 Christer Ericson《Real-Time Collision Detection》4.4.1。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/OrientedBox.cpp（MIT）；两个 Overlaps 合成一份实现。
const std = @import("std");
const math = @import("core").math;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;

pub const OrientedBox = struct {
    /// 把本地的轴对齐盒放到世界里的变换（只有旋转和平移）
    orientation: Mat4,
    half_extents: Vec3,

    /// 从轴对齐盒和变换（只有旋转和平移）得到。
    pub fn fromAabb(orientation: Mat4, box: Aabb) OrientedBox {
        return .{ .orientation = orientation.preTranslated(box.center()), .half_extents = box.halfExtents() };
    }

    pub fn overlapsAabb(b: OrientedBox, box: Aabb) bool {
        return overlapsEps(b, box, 1.0e-6);
    }

    /// 这里 A 是轴对齐盒、B 是定向盒（省掉求定向盒的逆）。
    pub fn overlapsEps(b: OrientedBox, box: Aabb, eps: f32) bool {
        var rot = b.orientation;
        rot.cols[3] -= math.extend(box.center(), 0);
        return sat(rot, box.halfExtents(), b.half_extents, eps);
    }

    pub fn overlaps(a: OrientedBox, b: OrientedBox) bool {
        return sat(a.orientation.inverseRigid().mul(b.orientation), a.half_extents, b.half_extents, 1.0e-6);
    }
};

/// rot 把 B 变到 A 的坐标系；两个盒在各自坐标系里以原点为中心。
/// eps 加在旋转的绝对值上，抵消两条边平行时叉乘近乎为零带来的误差。
fn sat(rot: Mat4, ae: Vec3, be: Vec3, eps: f32) bool {
    const e: Vec3 = @splat(eps);
    // abs_r[j][i] = |R(i, j)| + eps（第 j 列的第 i 个分量）
    const abs_r = [3][3]f32{ @abs(rot.column3(0)) + e, @abs(rot.column3(1)) + e, @abs(rot.column3(2)) + e };
    const t: [3]f32 = rot.translationPart();
    const a: [3]f32 = ae;
    const b: [3]f32 = be;
    const r = struct {
        fn at(m: Mat4, comptime i: usize, comptime j: usize) f32 {
            return m.cols[j][i];
        }
    }.at;
    // A 的三条轴
    inline for (0..3) |i| {
        const rb = b[0] * abs_r[0][i] + b[1] * abs_r[1][i] + b[2] * abs_r[2][i];
        if (@abs(t[i]) > a[i] + rb) return false;
    }
    // B 的三条轴
    inline for (0..3) |i| {
        const ra = math.dot(ae, abs_r[i]);
        if (@abs(math.dot(rot.translationPart(), rot.column3(i))) > ra + b[i]) return false;
    }
    // 九条叉乘轴 A_i × B_j
    inline for (0..3) |i| inline for (0..3) |j| {
        const ia = (i + 1) % 3;
        const ib = (i + 2) % 3;
        const ja = (j + 1) % 3;
        const jb = (j + 2) % 3;
        const ra = a[ia] * abs_r[j][ib] + a[ib] * abs_r[j][ia];
        const rb = b[ja] * abs_r[jb][i] + b[jb] * abs_r[ja][i];
        if (@abs(t[ib] * r(rot, ia, j) - t[ia] * r(rot, ib, j)) > ra + rb) return false;
    };
    return true;
}

const testing = std.testing;

test "定向盒：和轴对齐盒、和定向盒的重叠" {
    const unit: Aabb = .fromCenterHalf(@splat(0), @splat(1));
    // 绕 z 转 45° 的单位盒：对角半长 √2
    const rot = Mat4.fromQuat(math.Quat.fromAxisAngle(.{ 0, 0, 1 }, std.math.pi / 4.0));
    const at = struct {
        fn f(r: Mat4, x: f32) OrientedBox {
            return .{ .orientation = r.postTranslated(.{ x, 0, 0 }), .half_extents = @splat(1) };
        }
    }.f;
    try testing.expect(at(rot, 2.3).overlapsAabb(unit)); // 1 + √2 ≈ 2.414
    try testing.expect(!at(rot, 2.5).overlapsAabb(unit));
    try testing.expect(at(Mat4.identity, 1.99).overlapsAabb(unit));
    try testing.expect(!at(Mat4.identity, 2.01).overlapsAabb(unit));
    // 定向盒对定向盒：两个都转 45°，沿 x 相距 2√2 时恰好顶点相碰
    const a = at(rot, 0);
    try testing.expect(a.overlaps(at(rot, 2.8)));
    try testing.expect(!a.overlaps(at(rot, 2.9)));
    // 只靠叉乘轴才能分开的情形：两个长条盒交叉但错开
    const bar_a: OrientedBox = .{ .orientation = Mat4.fromQuat(math.Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi / 4.0)), .half_extents = .{ 3, 0.1, 0.1 } };
    const bar_b: OrientedBox = .{ .orientation = Mat4.fromQuat(math.Quat.fromAxisAngle(.{ 0, 1, 0 }, -std.math.pi / 4.0)).postTranslated(.{ 0, 0.5, 0 }), .half_extents = .{ 3, 0.1, 0.1 } };
    try testing.expect(!bar_a.overlaps(bar_b));
    const bar_c: OrientedBox = .{ .orientation = bar_b.orientation.postTranslated(.{ 0, -0.45, 0 }), .half_extents = bar_b.half_extents };
    try testing.expect(bar_a.overlaps(bar_c));
}
