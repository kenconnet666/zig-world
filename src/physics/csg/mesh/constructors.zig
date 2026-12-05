//! 构造（上游 constructors.cpp）：四面体、立方体、圆柱 / 圆锥、球（细分八面体）、拉伸、旋转体；
//! 圆的默认段数（上游 Quality）。
//! 移植自 Manifold v3.5.2 src/constructors.cpp、manifold.cpp（Quality）（Apache-2.0）。
//! 不移植 Smooth（要半边切线）、Compose（用批量布尔代替）、Decompose（M3 再做）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("impl.zig");
const polygon = @import("../geometry/polygon.zig");
const subdivision = @import("subdivision.zig");
const trig = @import("../geometry/trig.zig");
const Manifold = @import("../manifold.zig").Manifold;
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Vec2 = math.Vec2d;
const Vec3 = math.Vec3d;
const IVec3 = common.IVec3;

/// 圆的默认段数：段之间的角度不小于 min_angle、段长不小于 min_edge_length，向上取到 4 的倍数；
/// segments > 0 时直接用它（上游 Quality，默认 10° 和 1）
pub const Quality = struct {
    min_angle: f64 = 10,
    min_edge_length: f64 = 1,
    segments: i32 = 0,

    pub fn circularSegments(q: Quality, radius: f64) i32 {
        if (q.segments > 0) return q.segments;
        const n_seg_a: i32 = @intFromFloat(360.0 / q.min_angle);
        const n_seg_l: i32 = @intFromFloat(2.0 * @abs(radius) * std.math.pi / q.min_edge_length);
        var n_seg = @min(n_seg_a, n_seg_l) + 3;
        n_seg -= @mod(n_seg, 4);
        return @max(n_seg, 4);
    }
};

/// 全局的默认段数设置（上游是 Quality 的静态成员）
pub var quality: Quality = .{};

fn invalid(gpa: Allocator) Manifold {
    var m: Impl = .init(gpa);
    m.makeEmpty(.invalid_construction);
    return .{ .impl = m };
}

/// 中心在原点、一个顶点在 (1,1,1) 的正四面体
pub fn tetrahedron(gpa: Allocator) Allocator.Error!Manifold {
    return .{ .impl = try .fromShape(gpa, .tetrahedron, .identity) };
}

/// 长方体，默认在第一卦限贴着原点；center 时中心在原点。有负的边长或全是 0 时返回无效的空网格
pub fn cube(gpa: Allocator, size: Vec3, center: bool) Allocator.Error!Manifold {
    if (size[0] < 0 or size[1] < 0 or size[2] < 0 or math.length(size) == 0) return invalid(gpa);
    const t: math.Mat3x4d = .{ .cols = .{ .{ size[0], 0, 0 }, .{ 0, size[1], 0 }, .{ 0, 0, size[2] }, if (center) -size / math.splat(math.Vec3d, 2) else math.splat(math.Vec3d, 0) } };
    return .{ .impl = try .fromShape(gpa, .cube, t) };
}

/// 圆柱（两个半径不同时是圆台；radius_high = 0 是尖朝上的圆锥，radius_low = 0 是尖朝下的）。
/// radius_high < 0 表示和 radius_low 一样；segments ≤ 2 时用默认段数
pub fn cylinder(gpa: Allocator, height: f64, radius_low: f64, radius_high: f64, segments: i32, center: bool) Allocator.Error!Manifold {
    if (height <= 0 or radius_low < 0) return invalid(gpa);
    if (radius_low == 0) {
        if (radius_high <= 0) return invalid(gpa);
        // 尖朝下：先做尖朝上、居中的，再镜像
        var cone = try cylinder(gpa, height, radius_high, 0, segments, true);
        defer cone.deinit();
        var mirrored = try cone.mirror(.{ 0, 0, 1 });
        defer mirrored.deinit();
        if (!center) {
            var moved = try mirrored.translate(.{ 0, 0, height / 2 });
            defer moved.deinit();
            return moved.asOriginal();
        }
        return mirrored.asOriginal();
    }
    const scale = if (radius_high >= 0) radius_high / radius_low else 1.0;
    const radius = @max(radius_low, radius_high);
    const n: usize = @intCast(if (segments > 2) segments else quality.circularSegments(radius));
    const circle = try gpa.alloc(Vec2, n);
    defer gpa.free(circle);
    const d_phi = 360.0 / @as(f64, @floatFromInt(n));
    for (circle, 0..) |*c, i| {
        const phi = d_phi * @as(f64, @floatFromInt(i));
        c.* = .{ radius_low * trig.cosd(phi), radius_low * trig.sind(phi) };
    }
    var cyl = try extrude(gpa, &.{circle}, height, 0, 0, .{ scale, scale });
    if (!center) return cyl;
    defer cyl.deinit();
    var moved = try cyl.translate(.{ 0, 0, -height / 2 });
    defer moved.deinit();
    return moved.asOriginal();
}

/// 测地球（细分八面体）：segments 是一圈的段数，向上取到 4 的倍数（三个坐标平面上都有一圈顶点）；≤ 0 时用默认段数
pub fn sphere(gpa: Allocator, radius: f64, segments: i32) Allocator.Error!Manifold {
    if (radius <= 0) return invalid(gpa);
    const n: i32 = if (segments > 0) @divTrunc(segments + 3, 4) else @divTrunc(quality.circularSegments(radius), 4);
    var m: Impl = try .fromShape(gpa, .octahedron, .identity);
    errdefer m.deinit();
    const bary = try subdivision.subdivide(&m, n - 1, struct {
        fn f(divisions: i32, _: Vec3) i32 {
            return divisions;
        }
    }.f, false);
    gpa.free(bary);
    const half_pi = 1.57079632679489661923132169163975144;
    for (m.vert_pos.items) |*v| {
        var p: Vec3 = .{ trig.cos(half_pi * (1.0 - v[0])), trig.cos(half_pi * (1.0 - v[1])), trig.cos(half_pi * (1.0 - v[2])) };
        p = math.splat(math.Vec3d, radius) * math.normalizeRaw(p);
        v.* = if (std.math.isNan(p[0])) math.splat(math.Vec3d, 0) else p;
    }
    // 不再是那个八面体了
    try m.initializeOriginal();
    m.calculateBBox();
    m.setEpsilon(-1, false);
    try m.sortGeometry();
    try m.setNormalsAndCoplanar();
    return .{ .impl = m };
}

/// 多边形沿 z 轴拉伸（上游 Extrude）。n_divisions：中间再插几层；twist_degrees：顶面相对底面转的角度（各层线性插值）；
/// scale_top：顶面在 x、y 上的缩放（在转之后），{0, 0} 时成尖顶。扭得多、层数少时可能自相交，这里不查
pub fn extrude(gpa: Allocator, cross_section: polygon.Polygons, height: f64, n_divisions_in: i32, twist_degrees: f64, scale_top_in: Vec2) Allocator.Error!Manifold {
    if (cross_section.len == 0 or height <= 0) return invalid(gpa);
    const scale_top: Vec2 = @max(scale_top_in, @as(Vec2, @splat(0)));
    var m: Impl = .init(gpa);
    errdefer m.deinit();
    const n_divisions: usize = @intCast(n_divisions_in + 1);
    var tri_verts: std.ArrayList(IVec3) = .empty;
    defer tri_verts.deinit(gpa);
    const is_cone = scale_top[0] == 0 and scale_top[1] == 0;
    var n_cross: usize = 0;
    for (cross_section) |poly| {
        n_cross += poly.len;
        for (poly) |p| try m.vert_pos.append(gpa, .{ p[0], p[1], 0 });
    }
    const polys_idx = try polygon.indexed(gpa, cross_section);
    defer polygon.freeIndexed(gpa, polys_idx);
    for (1..n_divisions + 1) |i| {
        const alpha = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n_divisions));
        const phi = alpha * twist_degrees;
        const s = @as(Vec2, @splat(1 - alpha)) + scale_top * @as(Vec2, @splat(alpha));
        const c = trig.cosd(phi);
        const sn = trig.sind(phi);
        // 先转再缩放：diag(s) · R
        const t0: Vec2 = .{ s[0] * c, s[1] * sn };
        const t1: Vec2 = .{ s[0] * -sn, s[1] * c };
        var j: usize = 0;
        var idx: usize = 0;
        for (cross_section) |poly| {
            for (poly, 0..) |p, vert| {
                const offset = idx + n_cross * i;
                const this_vert: i32 = @intCast(vert + offset);
                const last_vert: i32 = @intCast((if (vert == 0) poly.len else vert) - 1 + offset);
                const nc: i32 = @intCast(n_cross);
                if (i == n_divisions and is_cone) {
                    try tri_verts.append(gpa, .{ @intCast(n_cross * i + j), last_vert - nc, this_vert - nc });
                } else {
                    const pos = t0 * @as(Vec2, @splat(p[0])) + t1 * @as(Vec2, @splat(p[1]));
                    try m.vert_pos.append(gpa, .{ pos[0], pos[1], height * alpha });
                    try tri_verts.append(gpa, .{ this_vert, last_vert, this_vert - nc });
                    try tri_verts.append(gpa, .{ last_vert, last_vert - nc, this_vert - nc });
                }
            }
            j += 1;
            idx += poly.len;
        }
    }
    // 尖顶每条轮廓一个（为了亏格对）
    if (is_cone) {
        for (cross_section) |_| try m.vert_pos.append(gpa, .{ 0, 0, height });
    }
    const top = try polygon.triangulateIdx(gpa, polys_idx, -1, true);
    defer gpa.free(top);
    const shift: i32 = @intCast(n_cross * n_divisions);
    for (top) |t| {
        try tri_verts.append(gpa, .{ t[0], t[2], t[1] });
        if (!is_cone) try tri_verts.append(gpa, .{ t[0] + shift, t[1] + shift, t[2] + shift });
    }
    try finishConstruction(&m, tri_verts.items);
    return .{ .impl = m };
}

/// 多边形绕 y 轴旋转一周（或 revolve_degrees 度），y 轴变成 z 轴（上游 Revolve）。跨过 y 轴的部分只用 x 正的一侧；
/// segments ≤ 2 时用默认段数
pub fn revolve(gpa: Allocator, cross_section: polygon.Polygons, segments: i32, revolve_degrees_in: f64) Allocator.Error!Manifold {
    // 裁掉 x < 0 的部分
    var polys: std.ArrayList([]Vec2) = .empty;
    defer {
        for (polys.items) |p| gpa.free(p);
        polys.deinit(gpa);
    }
    var radius: f64 = 0;
    for (cross_section) |poly| {
        var i: usize = 0;
        while (i < poly.len and poly[i][0] < 0) i += 1;
        if (i == poly.len) continue;
        var out: std.ArrayList(Vec2) = .empty;
        errdefer out.deinit(gpa);
        const start = i;
        while (true) {
            if (poly[i][0] >= 0) {
                try out.append(gpa, poly[i]);
                radius = @max(radius, poly[i][0]);
            }
            const next = if (i + 1 == poly.len) 0 else i + 1;
            if ((poly[next][0] < 0) != (poly[i][0] < 0)) {
                const y = poly[next][1] - poly[next][0] * (poly[i][1] - poly[next][1]) / (poly[i][0] - poly[next][0]);
                try out.append(gpa, .{ 0, y });
            }
            i = next;
            if (i == start) break;
        }
        try polys.append(gpa, try out.toOwnedSlice(gpa));
    }
    if (polys.items.len == 0) return invalid(gpa);

    const revolve_degrees = @min(revolve_degrees_in, 360.0);
    const full = revolve_degrees == 360.0;
    const n_div: i32 = if (segments > 2) segments else @intFromFloat(@as(f64, @floatFromInt(quality.circularSegments(radius))) * revolve_degrees / 360.0);
    var m: Impl = .init(gpa);
    errdefer m.deinit();
    var tri_verts: std.ArrayList(IVec3) = .empty;
    defer tri_verts.deinit(gpa);
    var start_poses: std.ArrayList(i32) = .empty;
    defer start_poses.deinit(gpa);
    var end_poses: std.ArrayList(i32) = .empty;
    defer end_poses.deinit(gpa);
    const d_phi = revolve_degrees / @as(f64, @floatFromInt(n_div));
    // 不满一圈时首尾两片分开
    const n_slices: i64 = if (full) n_div else n_div + 1;

    for (polys.items) |poly| {
        var n_pos: i64 = 0;
        var n_axis: i64 = 0;
        for (poly) |p| {
            if (p[0] > 0) n_pos += 1 else n_axis += 1;
        }
        for (poly, 0..) |curr, pv| {
            const start_pos: i64 = @intCast(m.vert_pos.items.len);
            if (!full) try start_poses.append(gpa, @intCast(start_pos));
            const prev = poly[if (pv == 0) poly.len - 1 else pv - 1];
            const prev_start: i64 = start_pos + (if (pv == 0) n_axis + n_slices * n_pos else 0) + (if (prev[0] == 0) @as(i64, -1) else -n_slices);
            var slice: i64 = 0;
            while (slice < n_slices) : (slice += 1) {
                const phi = @as(f64, @floatFromInt(slice)) * d_phi;
                if (slice == 0 or curr[0] > 0) {
                    try m.vert_pos.append(gpa, .{ curr[0] * trig.cosd(phi), curr[0] * trig.sind(phi), curr[1] });
                }
                if (full or slice > 0) {
                    const last_slice: i64 = (if (slice == 0) n_div else slice) - 1;
                    if (curr[0] > 0) {
                        // 前一个点在轴上时复用第一片的那个顶点
                        try tri_verts.append(gpa, .{ @intCast(start_pos + slice), @intCast(start_pos + last_slice), @intCast(if (prev[0] == 0) prev_start else prev_start + last_slice) });
                    }
                    if (prev[0] > 0) {
                        try tri_verts.append(gpa, .{ @intCast(prev_start + last_slice), @intCast(prev_start + slice), @intCast(if (curr[0] == 0) start_pos else start_pos + slice) });
                    }
                }
            }
            if (!full) try end_poses.append(gpa, @intCast(m.vert_pos.items.len - 1));
        }
    }
    // 不满一圈时加前后两个端面
    if (!full) {
        const polys_const: polygon.Polygons = polys.items;
        const front = try polygon.triangulate(gpa, polys_const, -1, true);
        defer gpa.free(front);
        for (front) |t| try tri_verts.append(gpa, .{ start_poses.items[@intCast(t[0])], start_poses.items[@intCast(t[1])], start_poses.items[@intCast(t[2])] });
        for (front) |t| try tri_verts.append(gpa, .{ end_poses.items[@intCast(t[2])], end_poses.items[@intCast(t[1])], end_poses.items[@intCast(t[0])] });
    }
    try finishConstruction(&m, tri_verts.items);
    return .{ .impl = m };
}

/// 顶点和三角形都有了以后：建半边、成为原始网格、包围盒、排序、法线
fn finishConstruction(m: *Impl, tri_verts: []const IVec3) Allocator.Error!void {
    try m.createHalfedges(tri_verts, &.{});
    try m.initializeOriginal();
    m.calculateBBox();
    m.setEpsilon(-1, false);
    try m.sortGeometry();
    try m.setNormalsAndCoplanar();
}

const testing = std.testing;

test "构造：立方体、圆柱、圆锥、球、拉伸、旋转体" {
    const gpa = testing.allocator;
    var c = try cube(gpa, .{ 1, 2, 3 }, true);
    defer c.deinit();
    try testing.expectApproxEqAbs(@as(f64, 6), c.volume(), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, -1.5), c.boundingBox().min[2], 1e-12);
    var bad = try cube(gpa, .{ -1, 1, 1 }, false);
    defer bad.deinit();
    try testing.expectEqual(impl_mod.Error.invalid_construction, bad.status());

    var cyl = try cylinder(gpa, 2, 1, -1, 64, false);
    defer cyl.deinit();
    try testing.expectEqual(@as(usize, 128), cyl.numVert());
    try testing.expectEqual(@as(i32, 0), cyl.genus());
    // 内接正 64 边形的面积 × 高
    const area = 0.5 * 64.0 * @sin(2.0 * std.math.pi / 64.0);
    try testing.expectApproxEqAbs(2 * area, cyl.volume(), 1e-9);

    var cone = try cylinder(gpa, 3, 0, 1, 32, true);
    defer cone.deinit();
    try testing.expectEqual(impl_mod.Error.no_error, cone.status());
    try testing.expect(cone.impl.isManifold());
    try testing.expectApproxEqAbs(@as(f64, -1.5), cone.boundingBox().min[2], 1e-12);

    var s = try sphere(gpa, 1, 32);
    defer s.deinit();
    try testing.expectEqual(@as(i32, 0), s.genus());
    try testing.expect(s.impl.isManifold());
    // 内接多面体：比球小一点（32 段时小不到 5%）
    try testing.expect(s.volume() < 4.0 / 3.0 * std.math.pi and s.volume() > 0.95 * 4.0 / 3.0 * std.math.pi);

    const square = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    var e = try extrude(gpa, &.{&square}, 2, 3, 45, .{ 0.5, 0.5 });
    defer e.deinit();
    try testing.expect(e.impl.isManifold());
    var pyramid = try extrude(gpa, &.{&square}, 3, 0, 0, .{ 0, 0 });
    defer pyramid.deinit();
    try testing.expectApproxEqAbs(@as(f64, 1), pyramid.volume(), 1e-12);

    // 绕轴转一个矩形 → 圆环；转半圈带端面
    const rect = [_]Vec2{ .{ 1, -0.5 }, .{ 2, -0.5 }, .{ 2, 0.5 }, .{ 1, 0.5 } };
    var torus = try revolve(gpa, &.{&rect}, 48, 360);
    defer torus.deinit();
    try testing.expectEqual(@as(i32, 1), torus.genus());
    var half = try revolve(gpa, &.{&rect}, 24, 180);
    defer half.deinit();
    try testing.expectEqual(@as(i32, 0), half.genus());
    try testing.expect(half.impl.isManifold());
}
