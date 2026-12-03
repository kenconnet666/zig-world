//! 接触流形：两个支撑面互相裁剪得到一组接触点；点太多时精简到 4 个。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/ManifoldBetweenTwoFaces.cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const clip = geometry.clip_poly;
const Vec3 = math.Vec3;
const Face = geometry.convex_support.Face;

/// 一个流形里的接触点（上游的 ContactPoints）
pub const ContactPoints = geometry.convex_support.Points(64);

/// 两个面之间的接触点，追加到 out1、out2（已有的不动）。点都相对同一个基点（通常是物体 1 的质心）。
/// 面 2 被面 1 裁剪后，每个剩下的点在面 1 所在平面正侧超过 max_contact_distance 的丢掉；
/// 一个点都没得到时用碰撞给的那一对接触点。
pub fn betweenTwoFaces(contact1: Vec3, contact2: Vec3, penetration_axis_in: Vec3, max_contact_distance: f32, face1_in: *const Face, face2_in: *const Face, out1_in: *ContactPoints, out2_in: *ContactPoints) void {
    std.debug.assert(max_contact_distance > 0);
    const old = out1_in.len;
    const n1 = face1_in.len;
    const n2 = face2_in.len;
    // 两个面都至少 2 个点、至少一个有 3 个，才可能有多个接触点（两条边的情况只有完全重合才有，且不稳定）
    if (@min(n1, n2) >= 2 and @max(n1, n2) >= 3) {
        // 面 2 不够 3 个点时交换两个形状
        const swap = n2 < 3;
        const f1 = if (swap) face2_in else face1_in;
        const f2 = if (swap) face1_in else face2_in;
        const out1 = if (swap) out2_in else out1_in;
        const out2 = if (swap) out1_in else out2_in;
        const axis = if (swap) -penetration_axis_in else penetration_axis_in;

        const p1 = f1.items();
        const origin = p1[0];
        const first_edge = p1[1] - origin;
        var clipped: Face = .{};
        const plane_normal = if (p1.len >= 3) blk: {
            clip.vsPoly(f2.items(), p1, axis, &clipped);
            break :blk math.cross(first_edge, p1[2] - origin);
        } else blk: {
            clip.vsEdge(f2.items(), p1[0], p1[1], axis, &clipped);
            // 两个点：先取垂直于边和穿透轴的方向，再和边一起得到法线
            break :blk math.cross(math.cross(first_edge, axis), first_edge);
        };
        // 穿透轴和平面法线垂直时退回碰撞的接触点
        const axis_dot_n = math.dot(axis, plane_normal);
        if (axis_dot_n != 0) {
            const axis_len = math.length(axis);
            for (clipped.items()) |q2| {
                // 沿穿透轴把裁剪后的点投影回面 1 的平面：q1 = q2 + d·axis/|axis|，(q1 - origin)·n = 0
                const d = math.dot(q2 - origin, plane_normal) / axis_dot_n; // 省掉了 -|axis| 因子
                if (d * axis_len < max_contact_distance) {
                    out1.append(q2 - math.scale(axis, d));
                    out2.append(q2);
                }
            }
        }
    }
    if (out1_in.len == old) {
        out1_in.append(contact1);
        out2_in.append(contact2);
    }
}

/// 接触点多于 4 个时精简到 4 个以内（稳定求解用不着更多）。axis 是归一的穿透轴，点相对物体 1 的质心。
/// 启发式：（到质心的距离）×（穿透深度）最大的点、离它最远的点，再取这条线两侧最远的点，面积最大。
pub fn prune(axis: Vec3, on1: *ContactPoints, on2: *ContactPoints) void {
    std.debug.assert(on1.len > 4 and on1.len == on2.len);
    std.debug.assert(math.isNormalized(axis, 1.0e-5));
    // 两项都不该为 0，夹一个下限（1 毫米）
    const min_dist_sq = 1.0e-6;
    var projected: ContactPoints = .{};
    var depth_sq: [ContactPoints.max]f32 = undefined;
    for (on1.items(), on2.items(), 0..) |v1, v2, i| {
        // 投影到过质心、法线为 axis 的平面上（点都相对质心，所以是过原点的平面）
        projected.append(v1 - math.scale(axis, math.dot(v1, axis)));
        depth_sq[i] = @max(min_dist_sq, math.lengthSq(v2 - v1));
    }
    const pr = projected.items();
    var point1: usize = 0;
    var val = @max(min_dist_sq, math.lengthSq(pr[0])) * depth_sq[0];
    for (pr, 0..) |p, i| {
        const v = @max(min_dist_sq, math.lengthSq(p)) * depth_sq[i];
        if (v > val) {
            val = v;
            point1 = i;
        }
    }
    const p1v = pr[point1];
    var point2: ?usize = null;
    val = -std.math.floatMax(f32);
    for (pr, 0..) |p, i| if (i != point1) {
        const v = @max(min_dist_sq, math.lengthSq(p - p1v)) * depth_sq[i];
        if (v > val) {
            val = v;
            point2 = i;
        }
    };
    const p2 = point2.?;
    const p2v = pr[p2];
    // 线段两侧最远的点
    var point3: ?usize = null;
    var point4: ?usize = null;
    var min_val: f32 = 0;
    var max_val: f32 = 0;
    const perp = math.cross(p2v - p1v, axis);
    for (pr, 0..) |p, i| if (i != point1 and i != p2) {
        const v = math.dot(perp, p - p1v);
        if (v < min_val) {
            min_val = v;
            point3 = i;
        } else if (v > max_val) {
            max_val = v;
            point4 = i;
        }
    };
    // 按多边形的顺序留下
    var keep: [4]usize = undefined;
    var n: usize = 0;
    for ([_]?usize{ point1, point3, p2, point4 }) |k| if (k) |idx| {
        keep[n] = idx;
        n += 1;
    };
    var k1: ContactPoints = .{};
    var k2: ContactPoints = .{};
    for (keep[0..n]) |idx| {
        k1.append(on1.buf[idx]);
        k2.append(on2.buf[idx]);
    }
    on1.* = k1;
    on2.* = k2;
}

const testing = std.testing;

test "流形：两个重叠的正方形面得到 4 个接触点；精简" {
    // 盒子 1 的顶面（y = 0，法线 +y）和稍微压下去的盒子 2 的底面（y = -0.1，法线 -y），错开半个边长；
    // 穿透轴从形状 1 指向形状 2（+y）
    const f1: Face = .fromSlice(&.{ .{ -1, 0, -1 }, .{ -1, 0, 1 }, .{ 1, 0, 1 }, .{ 1, 0, -1 } });
    const f2: Face = .fromSlice(&.{ .{ 0, -0.1, 0 }, .{ 2, -0.1, 0 }, .{ 2, -0.1, 2 }, .{ 0, -0.1, 2 } });
    var on1: ContactPoints = .{};
    var on2: ContactPoints = .{};
    betweenTwoFaces(.{ 0.5, 0, 0.5 }, .{ 0.5, -0.1, 0.5 }, .{ 0, 1, 0 }, 0.05, &f1, &f2, &on1, &on2);
    try testing.expectEqual(4, on1.len);
    for (on1.items(), on2.items()) |a, b| {
        try testing.expectApproxEqAbs(0, a[1], 1e-6);
        try testing.expectApproxEqAbs(-0.1, b[1], 1e-6);
        try testing.expect(a[0] >= -1e-6 and a[0] <= 1 + 1e-6 and a[2] >= -1e-6 and a[2] <= 1 + 1e-6);
    }
    // 面不重叠：用碰撞的接触点
    const far: Face = .fromSlice(&.{ .{ 5, -0.1, 5 }, .{ 6, -0.1, 5 }, .{ 6, -0.1, 6 } });
    on1.clear();
    on2.clear();
    betweenTwoFaces(.{ 0.5, 0, 0.5 }, .{ 0.5, -0.1, 0.5 }, .{ 0, 1, 0 }, 0.05, &f1, &far, &on1, &on2);
    try testing.expectEqual(1, on1.len);

    // 精简：圆上 8 个点，留下的 4 个大致张成正方形
    on1.clear();
    on2.clear();
    for (0..8) |i| {
        const a = @as(f32, @floatFromInt(i)) * std.math.pi / 4.0;
        const p: Vec3 = .{ @cos(a), 0, @sin(a) };
        on1.append(p);
        on2.append(p - Vec3{ 0, 0.1, 0 });
    }
    prune(.{ 0, 1, 0 }, &on1, &on2);
    try testing.expectEqual(4, on1.len);
    // 两两相对：对角线长 2
    try testing.expectApproxEqAbs(2, math.length(on1.buf[0] - on1.buf[2]), 1e-5);
}
