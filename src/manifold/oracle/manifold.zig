//! Manifold（C++ 版）的 Zig 绑定：只给移植版做对照用（docs/design/manifold.md），移植完删。
const std = @import("std");

extern fn mf_destroy(m: *Manifold) void;
extern fn mf_from_mesh(verts: [*]const f64, num_verts: u32, tris: [*]const u32, num_tris: u32) *Manifold;
extern fn mf_tetrahedron() *Manifold;
extern fn mf_cube(x: f64, y: f64, z: f64, center: c_int) *Manifold;
extern fn mf_sphere(radius: f64, segments: c_int) *Manifold;
extern fn mf_cylinder(height: f64, radius_low: f64, radius_high: f64, segments: c_int, center: c_int) *Manifold;
extern fn mf_extrude(xy: [*]const f64, contour_sizes: [*]const u32, num_contours: u32, height: f64, divisions: c_int, twist_degrees: f64, scale_x: f64, scale_y: f64) *Manifold;
extern fn mf_revolve(xy: [*]const f64, contour_sizes: [*]const u32, num_contours: u32, segments: c_int, degrees: f64) *Manifold;
extern fn mf_boolean(a: *const Manifold, b: *const Manifold, op: c_int) *Manifold;
extern fn mf_batch_boolean(list: [*]const *const Manifold, n: u32, op: c_int) *Manifold;
extern fn mf_from_meshgl(num_prop: u32, props: [*]const f64, num_verts: u32, tris: [*]const u32, num_tris: u32, merge_from: [*]const u32, merge_to: [*]const u32, num_merge: u32) *Manifold;
extern fn mf_meshgl_sizes(m: *const Manifold, sizes: *[5]u32) void;
/// 导出的 MeshGL64 各数组长度：属性个数、顶点、三角形、合并对、段数
pub fn mfMeshglSizes(m: *const Manifold, sizes: *[5]u32) void {
    mf_meshgl_sizes(m, sizes);
}
extern fn mf_split_by_plane(m: *const Manifold, nx: f64, ny: f64, nz: f64, offset: f64, out: *[2]*Manifold) void;
extern fn mf_trim_by_plane(m: *const Manifold, nx: f64, ny: f64, nz: f64, offset: f64) *Manifold;
extern fn mf_refine(m: *const Manifold, n: c_int) *Manifold;
extern fn mf_refine_to_length(m: *const Manifold, length: f64) *Manifold;
extern fn mf_simplify(m: *const Manifold, tolerance: f64) *Manifold;
extern fn mf_hull(m: *const Manifold) *Manifold;
extern fn mf_calculate_normals(m: *const Manifold, normal_idx: c_int, min_sharp_angle: f64) *Manifold;
extern fn mf_hull_points(pts: [*]const f64, n: u32) *Manifold;
extern fn mf_decompose(m: *const Manifold, out: [*]*Manifold, max: u32) u32;
extern fn mf_slice(m: *const Manifold, height: f64, sizes: [*]u32, max_contours: u32, xy: [*]f64, max_points: u32) u32;
extern fn mf_project(m: *const Manifold, sizes: [*]u32, max_contours: u32, xy: [*]f64, max_points: u32) u32;
extern fn mf_ray_cast(m: *const Manifold, origin: *const [3]f64, end: *const [3]f64, out: [*]f64, max: u32) u32;
extern fn mf_get_meshgl(m: *const Manifold, props: [*]f64, tris: [*]u32, merge_from: [*]u32, merge_to: [*]u32, run_index: [*]u32, run_original_id: [*]u32) void;
extern fn mf_transform(m: *const Manifold, mat: *const [12]f64) *Manifold;
extern fn mf_status(m: *const Manifold) c_int;
extern fn mf_num_vert(m: *const Manifold) u32;
extern fn mf_num_tri(m: *const Manifold) u32;
extern fn mf_genus(m: *const Manifold) c_int;
extern fn mf_volume(m: *const Manifold) f64;
extern fn mf_surface_area(m: *const Manifold) f64;
extern fn mf_get_mesh(m: *const Manifold, verts: [*]f64, tris: [*]u32) void;
extern fn mf_triangulate(xy: [*]const f64, contour_sizes: [*]const u32, num_contours: u32, epsilon: f64, out: [*]u32, max_tris: u32) u32;

pub const OpType = enum(c_int) { add, subtract, intersect };

/// 多边形（各条轮廓首尾相连，点按顺序）
pub const Polygons = []const []const [2]f64;

/// 把多边形摊平成 C 接口要的 xy 数组和每条轮廓的点数
const Flat = struct {
    xy: []f64,
    sizes: []u32,

    fn init(gpa: std.mem.Allocator, polys: Polygons) !Flat {
        var n: usize = 0;
        for (polys) |p| n += p.len;
        const xy = try gpa.alloc(f64, 2 * n);
        errdefer gpa.free(xy);
        const sizes = try gpa.alloc(u32, polys.len);
        var k: usize = 0;
        for (polys, sizes) |p, *s| {
            s.* = @intCast(p.len);
            for (p) |v| {
                xy[2 * k] = v[0];
                xy[2 * k + 1] = v[1];
                k += 1;
            }
        }
        return .{ .xy = xy, .sizes = sizes };
    }

    fn deinit(f: Flat, gpa: std.mem.Allocator) void {
        gpa.free(f.xy);
        gpa.free(f.sizes);
    }
};

/// 导出的网格（只带位置）
pub const Mesh = struct {
    verts: [][3]f64,
    tris: [][3]u32,

    pub fn deinit(m: Mesh, gpa: std.mem.Allocator) void {
        gpa.free(m.verts);
        gpa.free(m.tris);
    }
};

/// 导出的 MeshGL64（带属性、合并表、分段）
pub const MeshGL = struct {
    num_prop: u32,
    props: []f64,
    tris: []u32,
    merge_from: []u32,
    merge_to: []u32,
    run_index: []u32,
    run_original_id: []u32,

    pub fn deinit(m: MeshGL, gpa: std.mem.Allocator) void {
        gpa.free(m.props);
        gpa.free(m.tris);
        gpa.free(m.merge_from);
        gpa.free(m.merge_to);
        gpa.free(m.run_index);
        gpa.free(m.run_original_id);
    }
};

pub const Manifold = opaque {
    pub fn destroy(m: *Manifold) void {
        mf_destroy(m);
    }
    pub fn fromMesh(verts: []const [3]f64, tris: []const [3]u32) *Manifold {
        return mf_from_mesh(@ptrCast(verts.ptr), @intCast(verts.len), @ptrCast(tris.ptr), @intCast(tris.len));
    }
    pub fn tetrahedron() *Manifold {
        return mf_tetrahedron();
    }
    pub fn cube(size: [3]f64, center: bool) *Manifold {
        return mf_cube(size[0], size[1], size[2], @intFromBool(center));
    }
    pub fn sphere(radius: f64, segments: i32) *Manifold {
        return mf_sphere(radius, segments);
    }
    pub fn cylinder(height: f64, radius_low: f64, radius_high: f64, segments: i32, center: bool) *Manifold {
        return mf_cylinder(height, radius_low, radius_high, segments, @intFromBool(center));
    }
    pub fn extrude(gpa: std.mem.Allocator, polys: Polygons, height: f64, divisions: i32, twist_degrees: f64, scale_top: [2]f64) !*Manifold {
        const f: Flat = try .init(gpa, polys);
        defer f.deinit(gpa);
        return mf_extrude(f.xy.ptr, f.sizes.ptr, @intCast(f.sizes.len), height, divisions, twist_degrees, scale_top[0], scale_top[1]);
    }
    pub fn revolve(gpa: std.mem.Allocator, polys: Polygons, segments: i32, degrees: f64) !*Manifold {
        const f: Flat = try .init(gpa, polys);
        defer f.deinit(gpa);
        return mf_revolve(f.xy.ptr, f.sizes.ptr, @intCast(f.sizes.len), segments, degrees);
    }
    pub fn boolean(a: *const Manifold, b: *const Manifold, op: OpType) *Manifold {
        return mf_boolean(a, b, @intFromEnum(op));
    }
    pub fn splitByPlane(m: *const Manifold, n: [3]f64, offset: f64) [2]*Manifold {
        var out: [2]*Manifold = undefined;
        mf_split_by_plane(m, n[0], n[1], n[2], offset, &out);
        return out;
    }
    pub fn trimByPlane(m: *const Manifold, n: [3]f64, offset: f64) *Manifold {
        return mf_trim_by_plane(m, n[0], n[1], n[2], offset);
    }
    pub fn refine(m: *const Manifold, n: i32) *Manifold {
        return mf_refine(m, n);
    }
    pub fn refineToLength(m: *const Manifold, length: f64) *Manifold {
        return mf_refine_to_length(m, length);
    }
    pub fn simplify(m: *const Manifold, tolerance: f64) *Manifold {
        return mf_simplify(m, tolerance);
    }
    pub fn calculateNormals(m: *const Manifold, normal_idx: i32, min_sharp_angle: f64) *Manifold {
        return mf_calculate_normals(m, normal_idx, min_sharp_angle);
    }
    pub fn hull(m: *const Manifold) *Manifold {
        return mf_hull(m);
    }
    pub fn hullPoints(pts: []const [3]f64) *Manifold {
        return mf_hull_points(@ptrCast(pts.ptr), @intCast(pts.len));
    }
    /// 拆开的每块（调用方 destroy 每个、释放切片）
    pub fn decompose(m: *const Manifold, gpa: std.mem.Allocator) ![]*Manifold {
        var buf: [64]*Manifold = undefined;
        const n = mf_decompose(m, &buf, buf.len);
        std.debug.assert(n <= buf.len);
        return gpa.dupe(*Manifold, buf[0..n]);
    }
    /// 截面 / 投影：每条轮廓的点（调用方释放）
    pub fn slice(m: *const Manifold, gpa: std.mem.Allocator, height: f64) ![][][2]f64 {
        var sizes: [256]u32 = undefined;
        var xy: [2 * 8192]f64 = undefined;
        const n = mf_slice(m, height, &sizes, sizes.len, &xy, xy.len / 2);
        return unflatten(gpa, sizes[0..n], &xy);
    }
    pub fn project(m: *const Manifold, gpa: std.mem.Allocator) ![][][2]f64 {
        var sizes: [256]u32 = undefined;
        var xy: [2 * 8192]f64 = undefined;
        const n = mf_project(m, &sizes, sizes.len, &xy, xy.len / 2);
        return unflatten(gpa, sizes[0..n], &xy);
    }
    /// 射线交点：三角形、距离、xyz
    pub fn rayCast(m: *const Manifold, gpa: std.mem.Allocator, origin: [3]f64, end: [3]f64) ![][5]f64 {
        var buf: [256][5]f64 = undefined;
        const n = mf_ray_cast(m, &origin, &end, @ptrCast(&buf), buf.len);
        return gpa.dupe([5]f64, buf[0..n]);
    }
    pub fn batchBoolean(list: []const *const Manifold, op: OpType) *Manifold {
        return mf_batch_boolean(list.ptr, @intCast(list.len), @intFromEnum(op));
    }
    /// 带属性的网格：props 每 num_prop 个一个顶点
    pub fn fromMeshGL(num_prop: u32, props: []const f64, tris: []const u32, merge_from: []const u32, merge_to: []const u32) *Manifold {
        return mf_from_meshgl(num_prop, props.ptr, @intCast(props.len / num_prop), tris.ptr, @intCast(tris.len / 3), merge_from.ptr, merge_to.ptr, @intCast(merge_from.len));
    }
    pub fn meshGL(m: *const Manifold, gpa: std.mem.Allocator) !MeshGL {
        var s: [5]u32 = undefined;
        mf_meshgl_sizes(m, &s);
        const out: MeshGL = .{
            .num_prop = s[0],
            .props = try gpa.alloc(f64, @as(usize, s[0]) * s[1]),
            .tris = try gpa.alloc(u32, 3 * @as(usize, s[2])),
            .merge_from = try gpa.alloc(u32, s[3]),
            .merge_to = try gpa.alloc(u32, s[3]),
            .run_index = try gpa.alloc(u32, s[4] + 1),
            .run_original_id = try gpa.alloc(u32, s[4]),
        };
        mf_get_meshgl(m, out.props.ptr, out.tris.ptr, out.merge_from.ptr, out.merge_to.ptr, out.run_index.ptr, out.run_original_id.ptr);
        return out;
    }
    /// 3×4 列主序（三列旋转缩放 + 平移）
    pub fn transform(m: *const Manifold, mat: [12]f64) *Manifold {
        return mf_transform(m, &mat);
    }
    pub fn status(m: *const Manifold) i32 {
        return mf_status(m);
    }
    pub fn numVert(m: *const Manifold) u32 {
        return mf_num_vert(m);
    }
    pub fn numTri(m: *const Manifold) u32 {
        return mf_num_tri(m);
    }
    pub fn genus(m: *const Manifold) i32 {
        return mf_genus(m);
    }
    pub fn volume(m: *const Manifold) f64 {
        return mf_volume(m);
    }
    pub fn surfaceArea(m: *const Manifold) f64 {
        return mf_surface_area(m);
    }
    /// 导出的网格只带位置（有属性时是 MeshGL 的顶点：位置一样、属性不同的拆开）
    pub fn mesh(m: *const Manifold, gpa: std.mem.Allocator) !Mesh {
        var s: [5]u32 = undefined;
        mf_meshgl_sizes(m, &s);
        const verts = try gpa.alloc([3]f64, s[1]);
        errdefer gpa.free(verts);
        const tris = try gpa.alloc([3]u32, s[2]);
        mf_get_mesh(m, @ptrCast(verts.ptr), @ptrCast(tris.ptr));
        return .{ .verts = verts, .tris = tris };
    }
};

fn unflatten(gpa: std.mem.Allocator, sizes: []const u32, xy: []const f64) ![][][2]f64 {
    const out = try gpa.alloc([][2]f64, sizes.len);
    var k: usize = 0;
    for (sizes, out) |s, *o| {
        o.* = try gpa.alloc([2]f64, s);
        for (o.*) |*p| {
            p.* = .{ xy[2 * k], xy[2 * k + 1] };
            k += 1;
        }
    }
    return out;
}

/// 多边形三角化（上游 Triangulate），返回的三角形下标是所有轮廓连起来的点序号
pub fn triangulate(gpa: std.mem.Allocator, polys: Polygons, epsilon: f64) ![][3]u32 {
    const f: Flat = try .init(gpa, polys);
    defer f.deinit(gpa);
    var cap: usize = 16;
    for (polys) |p| cap += 2 * p.len;
    const out = try gpa.alloc([3]u32, cap);
    errdefer gpa.free(out);
    const n = mf_triangulate(f.xy.ptr, f.sizes.ptr, @intCast(f.sizes.len), epsilon, @ptrCast(out.ptr), @intCast(cap));
    std.debug.assert(n <= cap);
    return gpa.realloc(out, n);
}

const testing = std.testing;

test "C++ 版 Manifold：构造、属性、布尔、导出网格、三角化" {
    const cube = Manifold.cube(.{ 1, 1, 1 }, true);
    defer cube.destroy();
    try testing.expectEqual(@as(i32, 0), cube.status());
    try testing.expectEqual(@as(u32, 8), cube.numVert());
    try testing.expectEqual(@as(u32, 12), cube.numTri());
    try testing.expectApproxEqAbs(@as(f64, 1), cube.volume(), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 6), cube.surfaceArea(), 1e-12);
    const sphere = Manifold.sphere(0.6, 32);
    defer sphere.destroy();
    const diff = cube.boolean(sphere, .subtract);
    defer diff.destroy();
    try testing.expectEqual(@as(i32, 0), diff.status());
    try testing.expect(diff.volume() < 1 and diff.volume() > 0);
    // 半径 0.6 的球从六个面穿出去（半边长 0.5）、碰不到角：剩下一个带 6 个洞的框，亏格 5
    try testing.expectEqual(@as(i32, 5), diff.genus());
    const m = try diff.mesh(testing.allocator);
    defer m.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, diff.numTri()), m.tris.len);
    const square = [_][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const tris = try triangulate(testing.allocator, &.{&square}, -1);
    defer testing.allocator.free(tris);
    try testing.expectEqual(@as(usize, 2), tris.len);
}
