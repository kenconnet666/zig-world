//! 一次处理 4 个轴对齐盒（SoA：每个分量一个 Vec4），BVH 遍历时一次测 4 个子节点。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/AABox4.h（MIT）；做成一个结构体的方法。
const std = @import("std");
const math = @import("core").math;
const ray = @import("ray.zig");
const Vec3 = math.Vec3;
const Vec4 = math.Vec4;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;

pub const Mask = @Vector(4, bool);

fn splat(x: f32) Vec4 {
    return @splat(x);
}

pub const Box4 = struct {
    min_x: Vec4,
    min_y: Vec4,
    min_z: Vec4,
    max_x: Vec4,
    max_y: Vec4,
    max_z: Vec4,

    const big = std.math.floatMax(f32);
    /// 4 个空盒子（min > max，什么测试都不通过）
    pub const empty: Box4 = .{ .min_x = splat(big), .min_y = splat(big), .min_z = splat(big), .max_x = splat(-big), .max_y = splat(-big), .max_z = splat(-big) };

    /// 第 i 个盒子（i 运行时才知道：向量下标要编译期已知，先转成数组）。
    pub fn set(b: *Box4, i: usize, box: Aabb) void {
        inline for (.{ "min_x", "min_y", "min_z", "max_x", "max_y", "max_z" }, 0..) |f, k| {
            var arr: [4]f32 = @field(b, f);
            arr[i] = if (k < 3) box.min[k] else box.max[k - 3];
            @field(b, f) = arr;
        }
    }

    pub fn get(b: *const Box4, i: usize) Aabb {
        const mnx: [4]f32 = b.min_x;
        const mny: [4]f32 = b.min_y;
        const mnz: [4]f32 = b.min_z;
        const mxx: [4]f32 = b.max_x;
        const mxy: [4]f32 = b.max_y;
        const mxz: [4]f32 = b.max_z;
        return .{ .min = .{ mnx[i], mny[i], mnz[i] }, .max = .{ mxx[i], mxy[i], mxz[i] } };
    }

    /// 按分量缩放（负的缩放会交换 min 和 max）。
    pub fn scaled(b: Box4, s: Vec3) Box4 {
        const sx = splat(s[0]);
        const sy = splat(s[1]);
        const sz = splat(s[2]);
        return .{
            .min_x = @min(b.min_x * sx, b.max_x * sx),
            .max_x = @max(b.min_x * sx, b.max_x * sx),
            .min_y = @min(b.min_y * sy, b.max_y * sy),
            .max_y = @max(b.min_y * sy, b.max_y * sy),
            .min_z = @min(b.min_z * sz, b.max_z * sz),
            .max_z = @max(b.min_z * sz, b.max_z * sz),
        };
    }

    /// 两边各加 extent。
    pub fn enlarged(b: Box4, e: Vec3) Box4 {
        return .{
            .min_x = b.min_x - splat(e[0]),
            .max_x = b.max_x + splat(e[0]),
            .min_y = b.min_y - splat(e[1]),
            .max_y = b.max_y + splat(e[1]),
            .min_z = b.min_z - splat(e[2]),
            .max_z = b.max_z + splat(e[2]),
        };
    }

    pub fn overlapsBox(b: Box4, box: Aabb) Mask {
        const no_x = (splat(box.min[0]) > b.max_x) | (b.min_x > splat(box.max[0]));
        const no_y = (splat(box.min[1]) > b.max_y) | (b.min_y > splat(box.max[1]));
        const no_z = (splat(box.min[2]) > b.max_z) | (b.min_z > splat(box.max[2]));
        return !(no_x | no_y | no_z);
    }

    pub fn containsPoint(b: Box4, p: Vec3) Mask {
        const px = splat(p[0]);
        const py = splat(p[1]);
        const pz = splat(p[2]);
        return (px >= b.min_x) & (px <= b.max_x) & (py >= b.min_y) & (py <= b.max_y) & (pz >= b.min_z) & (pz <= b.max_z);
    }

    pub fn distanceSqToPoint(b: Box4, p: Vec3) Vec4 {
        const px = splat(p[0]);
        const py = splat(p[1]);
        const pz = splat(p[2]);
        const dx = @min(@max(px, b.min_x), b.max_x) - px;
        const dy = @min(@max(py, b.min_y), b.max_y) - py;
        const dz = @min(@max(pz, b.min_z), b.max_z) - pz;
        return dx * dx + dy * dy + dz * dz;
    }

    pub fn overlapsSphere(b: Box4, center: Vec3, radius_sq: f32) Mask {
        return b.distanceSqToPoint(center) <= splat(radius_sq);
    }

    /// 射线到 4 个盒子的距离（fraction），不命中是 FLT_MAX。
    pub fn rayDistance(b: Box4, origin: Vec3, inv: ray.InvDirection) Vec4 {
        return ray.rayAabb4(origin, inv, b.min_x, b.min_y, b.min_z, b.max_x, b.max_y, b.max_z);
    }

    /// 和定向盒（orientation 只有旋转平移，半长 half）的重叠。《Real-Time Collision Detection》4.4.1：A 是轴对齐盒、B 是定向盒。
    pub fn overlapsOrientedBox(b: Box4, orientation: Mat4, half: Vec3, eps: f32) Mask {
        const tr = orientation.translationPart();
        const t = [3]Vec4{
            splat(tr[0]) - (b.min_x + b.max_x) * splat(0.5),
            splat(tr[1]) - (b.min_y + b.max_y) * splat(0.5),
            splat(tr[2]) - (b.min_z + b.max_z) * splat(0.5),
        };
        const e: Vec3 = @splat(eps);
        const abs_r = [3][3]f32{ @abs(orientation.column3(0)) + e, @abs(orientation.column3(1)) + e, @abs(orientation.column3(2)) + e };
        const a = [3]Vec4{ (b.max_x - b.min_x) * splat(0.5), (b.max_y - b.min_y) * splat(0.5), (b.max_z - b.min_z) * splat(0.5) };
        const hb: [3]f32 = half;
        const o = struct {
            fn at(m: Mat4, comptime i: usize, comptime j: usize) f32 {
                return m.cols[j][i];
            }
        }.at;
        var ok: Mask = @splat(true);
        // A 的三条轴
        inline for (0..3) |i| {
            const rb = hb[0] * abs_r[0][i] + hb[1] * abs_r[1][i] + hb[2] * abs_r[2][i];
            ok = ok & (@abs(t[i]) <= a[i] + splat(rb));
        }
        // B 的三条轴
        inline for (0..3) |i| {
            const ra = a[0] * splat(abs_r[i][0]) + a[1] * splat(abs_r[i][1]) + a[2] * splat(abs_r[i][2]);
            const proj = t[0] * splat(o(orientation, 0, i)) + t[1] * splat(o(orientation, 1, i)) + t[2] * splat(o(orientation, 2, i));
            ok = ok & (@abs(proj) <= ra + splat(hb[i]));
        }
        // 九条叉乘轴 A_i × B_j
        inline for (0..3) |i| inline for (0..3) |j| {
            const ia = (i + 1) % 3;
            const ib = (i + 2) % 3;
            const ja = (j + 1) % 3;
            const jb = (j + 2) % 3;
            const ra = a[ia] * splat(abs_r[j][ib]) + a[ib] * splat(abs_r[j][ia]);
            const rb = hb[ja] * abs_r[jb][i] + hb[jb] * abs_r[ja][i];
            ok = ok & (@abs(t[ib] * splat(o(orientation, ia, j)) - t[ia] * splat(o(orientation, ib, j))) <= ra + splat(rb));
        };
        return ok;
    }
};

/// 把掩码为真的标识挪到前面（保持顺序），返回个数。上游的 CountAndSortTrues。
/// 查表：掩码的 4 位直接得出重排的下标（上游 sSort4True 也是查表加洗牌）。不分支，也不按可变下标写栈上的数组
///（上一版"都写到第 n 个、为真才加一"存进去又马上读，VTune 仍量到占找物体对的五分之一）。为假的按原顺序排在后面
pub inline fn compactTrue(mask: Mask, ids: *[4]u32) usize {
    const bits: u4 = @bitCast(mask);
    const p = compact_table[bits];
    const src = ids.*;
    ids.* = .{ src[p[0]], src[p[1]], src[p[2]], src[p[3]] };
    return @popCount(bits);
}

const compact_table: [16][4]u8 = blk: {
    var t: [16][4]u8 = undefined;
    for (0..16) |bits| {
        var n: usize = 0;
        for (0..4) |i| if (bits & (1 << i) != 0) {
            t[bits][n] = i;
            n += 1;
        };
        for (0..4) |i| if (bits & (1 << i) == 0) {
            t[bits][n] = i;
            n += 1;
        };
    }
    break :blk t;
};

/// 按值从大到小排（标识跟着动），只留小于 max 的，把它们和值放到最前面，返回个数。
/// 遍历栈从顶往下弹，大的先压、近的后压，就先处理近的。上游的 SortReverseAndStore。
pub fn sortReverseAndKeep(values: Vec4, max: f32, ids: *[4]u32, out_values: *[4]f32) usize {
    var v: [4]f32 = values;
    var id = ids.*;
    // 4 个元素的插入排序（从大到小）
    for (1..4) |i| {
        var j = i;
        while (j > 0 and v[j - 1] < v[j]) : (j -= 1) {
            std.mem.swap(f32, &v[j - 1], &v[j]);
            std.mem.swap(u32, &id[j - 1], &id[j]);
        }
    }
    // 小于 max 的都在后面：挪到前面
    var first: usize = 0;
    while (first < 4 and !(v[first] < max)) first += 1;
    const n = 4 - first;
    for (0..n) |k| {
        ids[k] = id[first + k];
        out_values[k] = v[first + k];
    }
    return n;
}

const testing = std.testing;

test "四个盒子：重叠、点、球、缩放、射线、定向盒、排序" {
    var b4: Box4 = .empty;
    b4.set(0, .fromCenterHalf(.{ 0, 0, 0 }, @splat(1)));
    b4.set(1, .fromCenterHalf(.{ 5, 0, 0 }, @splat(1)));
    b4.set(2, .fromCenterHalf(.{ 0, 5, 0 }, @splat(1)));
    try testing.expectEqual(Mask{ true, false, false, false }, b4.overlapsBox(.fromCenterHalf(.{ 0.5, 0, 0 }, @splat(0.2))));
    try testing.expectEqual(Mask{ false, true, false, false }, b4.containsPoint(.{ 5.5, 0.5, -0.5 }));
    try testing.expectEqual(Mask{ true, true, false, false }, b4.overlapsSphere(.{ 2.5, 0, 0 }, 1.6 * 1.6));
    const s = b4.scaled(.{ -2, 1, 1 });
    try testing.expectEqual(@as(f32, -12), s.min_x[1]);
    try testing.expectEqual(@as(f32, -8), s.max_x[1]);
    // 沿 +x 的射线：先碰 0 号再碰 1 号，碎不到 2 号和空的 3 号
    const d = b4.rayDistance(.{ -10, 0, 0 }, .init(.{ 20, 0, 0 }));
    try testing.expectApproxEqAbs(0.45, d[0], 1e-6);
    try testing.expectApproxEqAbs(0.7, d[1], 1e-6);
    try testing.expectEqual(std.math.floatMax(f32), d[2]);
    try testing.expectEqual(std.math.floatMax(f32), d[3]);
    // 定向盒：绕 z 转 45° 的单位盒，对角半长 √2。放在 x = 2.3 时伸到 [0.886, 3.71]，只碰 0 号；放在 3.0 时 [1.59, 4.41]，只碰 1 号
    const rot = Mat4.fromQuat(math.Quat.fromAxisAngle(.{ 0, 0, 1 }, std.math.pi / 4.0));
    try testing.expectEqual(Mask{ true, false, false, false }, b4.overlapsOrientedBox(rot.postTranslated(.{ 2.3, 0, 0 }), @splat(1), 1e-6));
    try testing.expectEqual(Mask{ false, true, false, false }, b4.overlapsOrientedBox(rot.postTranslated(.{ 3.0, 0, 0 }), @splat(1), 1e-6));
    // 排序：只留小于 1 的，从大到小
    var ids = [4]u32{ 10, 11, 12, 13 };
    var vals: [4]f32 = undefined;
    const n = sortReverseAndKeep(.{ 0.5, 3, 0.2, 0.9 }, 1, &ids, &vals);
    try testing.expectEqual(3, n);
    try testing.expectEqualSlices(u32, &.{ 13, 10, 12 }, ids[0..3]);
    try testing.expectEqualSlices(f32, &.{ 0.9, 0.5, 0.2 }, vals[0..3]);
    var ids2 = [4]u32{ 1, 2, 3, 4 };
    try testing.expectEqual(2, compactTrue(.{ false, true, false, true }, &ids2));
    try testing.expectEqualSlices(u32, &.{ 2, 4 }, ids2[0..2]);
    // 16 种掩码都对：为真的按原顺序在前
    for (0..16) |bits| {
        var ids3 = [4]u32{ 10, 11, 12, 13 };
        const m: Mask = @bitCast(@as(u4, @intCast(bits)));
        const k = compactTrue(m, &ids3);
        try testing.expectEqual(@popCount(@as(u4, @intCast(bits))), k);
        var j: usize = 0;
        for (0..4) |i| if (bits & (@as(usize, 1) << @intCast(i)) != 0) {
            try testing.expectEqual(@as(u32, @intCast(10 + i)), ids3[j]);
            j += 1;
        };
    }
}
