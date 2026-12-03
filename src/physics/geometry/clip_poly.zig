//! 多边形裁剪：对平面、对另一个多边形、对一条边、对轴对齐盒。生成接触流形用。
//! 输入是点的切片，输出是固定容量的 `Points(N)`（见 convex_support.zig），不分配。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/ClipPoly.h（MIT）。
const std = @import("std");
const math = @import("core").math;
const cs = @import("convex_support.zig");
const Vec3 = math.Vec3;

/// 保留平面（过 origin、法线 normal，不必归一）正侧的部分。out 要是空的。
pub fn vsPlane(poly: []const Vec3, origin: Vec3, normal: Vec3, out: anytype) void {
    std.debug.assert(poly.len >= 2 and out.len == 0);
    var e1 = poly[poly.len - 1];
    var prev_num = math.dot(origin - e1, normal);
    var prev_inside = prev_num < 0;
    for (poly) |e2| {
        const num = math.dot(origin - e2, normal);
        var cur_inside = num < 0;
        // 进出平面：加上边和平面的交点（解 (X - origin)·n = 0，X = e1 + t·(e2 - e1)）
        if (cur_inside != prev_inside) {
            const e12 = e2 - e1;
            const denom = math.dot(e12, normal);
            if (denom != 0) {
                out.append(e1 + math.scale(e12, prev_num / denom));
            } else {
                cur_inside = prev_inside; // 边和平面平行：当作和上一个点在同一侧
            }
        }
        if (cur_inside) out.append(e2);
        prev_num = num;
        prev_inside = cur_inside;
        e1 = e2;
    }
}

/// 用多边形 clip（逆时针，法线 clip_normal 不必归一）的各条边裁 poly（也是逆时针）。剩下不到 3 个点时 out 是空的。
pub fn vsPoly(poly: []const Vec3, clip: []const Vec3, clip_normal: Vec3, out: anytype) void {
    std.debug.assert(poly.len >= 2 and clip.len >= 3);
    const P = @TypeOf(out.*);
    var tmp: [2]P = .{ .{}, .{} };
    var src: []const Vec3 = poly;
    for (clip, 0..) |c1, i| {
        const c2 = clip[(i + 1) % clip.len];
        const inward = math.cross(clip_normal, c2 - c1); // 指向裁剪多边形内侧
        const tgt: *P = if (i == clip.len - 1) out else &tmp[i & 1];
        tgt.clear();
        vsPlane(src, c1, inward, tgt);
        if (tgt.len < 3) {
            out.clear();
            return;
        }
        src = tgt.items();
    }
}

/// 用一条边裁 poly：边沿 edge_normal 投影到 poly 上，切掉边在 edge_normal 方向上的那一侧；
/// 结果里的点夹在投影后的边的两个端点之间。out 要是空的。
pub fn vsEdge(poly: []const Vec3, v1_in: Vec3, v2_in: Vec3, edge_normal: Vec3, out: anytype) void {
    std.debug.assert(poly.len >= 3 and out.len == 0);
    const edge_n = math.cross(edge_normal, v2_in - v1_in);
    // 把边的两个端点投影到 poly 所在平面上
    const pn = math.cross(poly[2] - poly[0], poly[1] - poly[0]);
    const pn_len_sq = math.lengthSq(pn);
    const v1 = v1_in + math.scale(pn, math.dot(pn, poly[0] - v1_in) / pn_len_sq);
    const v2 = v2_in + math.scale(pn, math.dot(pn, poly[0] - v2_in) / pn_len_sq);
    const v12 = v2 - v1;
    const v12_len_sq = math.lengthSq(v12);
    var e1 = poly[poly.len - 1];
    var prev_num = math.dot(v1_in - e1, edge_n);
    var prev_inside = prev_num < 0;
    for (poly) |e2| {
        const num = math.dot(v1_in - e2, edge_n);
        const cur_inside = num < 0;
        if (cur_inside != prev_inside) {
            const e12 = e2 - e1;
            const denom = math.dot(e12, edge_n);
            const clipped = if (denom != 0) e1 + math.scale(e12, prev_num / denom) else e1;
            // 落在边外的夹到端点上
            const proj = math.dot(clipped - v1, v12);
            out.append(if (proj < 0) v1 else if (proj > v12_len_sq) v2 else clipped);
        }
        prev_num = num;
        prev_inside = cur_inside;
        e1 = e2;
    }
}

/// 保留 poly（逆时针）在轴对齐盒里的部分。
pub fn vsAabb(poly: []const Vec3, box: math.Aabb, out: anytype) void {
    std.debug.assert(poly.len >= 2);
    const P = @TypeOf(out.*);
    var tmp: [2]P = .{ .{}, .{} };
    var src: []const Vec3 = poly;
    var step: usize = 0;
    const mins: [3]f32 = box.min;
    const maxs: [3]f32 = box.max;
    for (0..3) |coord| for (0..2) |side| {
        var origin = [3]f32{ 0, 0, 0 };
        var normal = [3]f32{ 0, 0, 0 };
        if (side == 0) {
            normal[coord] = 1;
            origin[coord] = mins[coord];
        } else {
            normal[coord] = -1;
            origin[coord] = maxs[coord];
        }
        step += 1;
        const tgt: *P = if (step == 6) out else &tmp[step & 1];
        tgt.clear();
        vsPlane(src, origin, normal, tgt);
        if (tgt.len < 3) {
            out.clear();
            return;
        }
        src = tgt.items();
    };
}

const testing = std.testing;
const Face = cs.Face;

fn expectPoly(expected: []const Vec3, actual: []const Vec3) !void {
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| try testing.expect(math.approxEq(e, a, 1e-5));
}

test "裁剪：平面、多边形、边、轴对齐盒" {
    // 边长 2 的正方形（逆时针，法线 +z）
    const sq = [_]Vec3{ .{ -1, -1, 0 }, .{ 1, -1, 0 }, .{ 1, 1, 0 }, .{ -1, 1, 0 } };
    var out: Face = .{};
    // 保留 x ≥ 0 的一半
    vsPlane(&sq, .{ 0, 0, 0 }, .{ 1, 0, 0 }, &out);
    try expectPoly(&.{ .{ 0, -1, 0 }, .{ 1, -1, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 } }, out.items());

    // 挪半个边长的正方形裁原正方形：重叠的是 [0,1]×[0,1]
    const moved = [_]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 2, 0 }, .{ 0, 2, 0 } };
    out.clear();
    vsPoly(&sq, &moved, .{ 0, 0, 1 }, &out);
    try testing.expectEqual(4, out.len);
    for (out.items()) |p| try testing.expect(p[0] >= -1e-6 and p[0] <= 1 + 1e-6 and p[1] >= -1e-6 and p[1] <= 1 + 1e-6);
    // 不重叠时为空
    const far = [_]Vec3{ .{ 5, 5, 0 }, .{ 6, 5, 0 }, .{ 6, 6, 0 }, .{ 5, 6, 0 } };
    out.clear();
    vsPoly(&sq, &far, .{ 0, 0, 1 }, &out);
    try testing.expectEqual(0, out.len);

    // 边：在 z = 1 的高处、沿 x 的边（从 -0.5 到 0.5），切掉 y > 0 的部分，结果点夹在边的端点之间
    out.clear();
    vsEdge(&sq, .{ -0.5, 0, 1 }, .{ 0.5, 0, 1 }, .{ 0, 0, -1 }, &out);
    try testing.expectEqual(2, out.len);
    for (out.items()) |p| {
        try testing.expectApproxEqAbs(0, p[1], 1e-6);
        try testing.expectApproxEqAbs(0, p[2], 1e-6);
        try testing.expectApproxEqAbs(0.5, @abs(p[0]), 1e-6);
    }

    // 轴对齐盒
    out.clear();
    vsAabb(&sq, .{ .min = .{ -0.5, -2, -1 }, .max = .{ 2, 0.5, 1 } }, &out);
    try expectPoly(&.{ .{ -0.5, 0.5, 0 }, .{ -0.5, -1, 0 }, .{ 1, -1, 0 }, .{ 1, 0.5, 0 } }, out.items());
}
