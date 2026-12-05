//! 三角网格：物理（刚体、导航、网格布尔）接口上唯一的网格类型，将来的渲染、资源也用它（用户 2026-12-05 定：类型统一）。
//! 顶点是绝对坐标 `[3]f64`（大数组里每个 24 字节；`Vec3d` 按 32 字节对齐、白占 8 字节，计算时两者直接互相赋值），
//! 三角形是三个顶点下标（从外面看逆时针），`tags` 可选、每个三角形一个：导航的区域、物理材质、布尔运算的来源面共用。
//! 各系统的内部结构（刚体的压缩 BVH、布尔的半边网格、导航的高度场）是从它建出来的索引，不是互相转换的格式。
//! 网格本身不拥有内存（切片借来的）；边建边加用 `TriMesh.Builder`，系统产出的网格用 `free` 释放。
const std = @import("std");
const vec = @import("vec.zig");
const Aabbd = @import("bounds.zig").Aabbd;
const Vec3d = vec.Vec3d;
const Allocator = std.mem.Allocator;

pub const TriMesh = struct {
    vertices: []const [3]f64 = &.{},
    triangles: []const [3]u32 = &.{},
    /// 每个三角形一个标记；空的是没有
    tags: []const u32 = &.{},

    pub fn vertex(m: TriMesh, i: u32) Vec3d {
        return m.vertices[i];
    }

    /// 第 t 个三角形的三个顶点
    pub fn corners(m: TriMesh, t: usize) [3]Vec3d {
        const tri = m.triangles[t];
        return .{ m.vertices[tri[0]], m.vertices[tri[1]], m.vertices[tri[2]] };
    }

    pub fn tag(m: TriMesh, t: usize) ?u32 {
        return if (m.tags.len > 0) m.tags[t] else null;
    }

    /// 所有顶点的包围盒（没有顶点时是空盒子）
    pub fn bounds(m: TriMesh) Aabbd {
        var b: Aabbd = .{};
        for (m.vertices) |v| b = b.addPoint(v);
        return b;
    }

    /// 顶点按 x y z 平铺成一串（不复制；`[3]f64` 的切片在内存里就是平铺的）
    pub fn flatVertices(m: TriMesh) []const f64 {
        return @as([*]const f64, @ptrCast(m.vertices.ptr))[0 .. m.vertices.len * 3];
    }

    /// 三角形的下标平铺成一串（不复制）
    pub fn flatIndices(m: TriMesh) []const u32 {
        return @as([*]const u32, @ptrCast(m.triangles.ptr))[0 .. m.triangles.len * 3];
    }

    /// 释放三个切片都由 gpa 分配的网格（系统产出、调用方拥有的）
    pub fn free(m: TriMesh, gpa: Allocator) void {
        gpa.free(m.vertices);
        gpa.free(m.triangles);
        gpa.free(m.tags);
    }

    /// 边建边加（按物体追加三角形、读文件）；`mesh()` 借出当前内容，再加东西后失效
    pub const Builder = struct {
        vertices: std.ArrayList([3]f64) = .empty,
        triangles: std.ArrayList([3]u32) = .empty,
        tags: std.ArrayList(u32) = .empty,

        pub fn deinit(b: *Builder, gpa: Allocator) void {
            b.vertices.deinit(gpa);
            b.triangles.deinit(gpa);
            b.tags.deinit(gpa);
        }

        pub fn clear(b: *Builder) void {
            b.vertices.clearRetainingCapacity();
            b.triangles.clearRetainingCapacity();
            b.tags.clearRetainingCapacity();
        }

        pub fn mesh(b: *const Builder) TriMesh {
            return .{ .vertices = b.vertices.items, .triangles = b.triangles.items, .tags = b.tags.items };
        }

        /// 加一个顶点，返回它的下标
        pub fn addVertex(b: *Builder, gpa: Allocator, p: Vec3d) Allocator.Error!u32 {
            try b.vertices.append(gpa, p);
            return @intCast(b.vertices.items.len - 1);
        }

        /// 加一个三角形；给了标记就要每个都给（tags 和 triangles 等长）
        pub fn addTriangle(b: *Builder, gpa: Allocator, tri: [3]u32, t: ?u32) Allocator.Error!void {
            try b.triangles.append(gpa, tri);
            if (t) |x| try b.tags.append(gpa, x);
        }

        /// 取走内容成一个调用方拥有的网格（用 `TriMesh.free` 释放），Builder 变空
        pub fn toOwned(b: *Builder, gpa: Allocator) Allocator.Error!TriMesh {
            const v = try b.vertices.toOwnedSlice(gpa);
            errdefer gpa.free(v);
            const t = try b.triangles.toOwnedSlice(gpa);
            errdefer gpa.free(t);
            return .{ .vertices = v, .triangles = t, .tags = try b.tags.toOwnedSlice(gpa) };
        }
    };
};

const testing = std.testing;

test "三角网格：边建边加、平铺的视图不复制、包围盒、取走成拥有的网格" {
    const gpa = testing.allocator;
    var b: TriMesh.Builder = .{};
    defer b.deinit(gpa);
    const a = try b.addVertex(gpa, .{ 0, 0, 0 });
    const c = try b.addVertex(gpa, .{ 1, 0, -2 });
    const d = try b.addVertex(gpa, .{ 0, 3, 0 });
    try b.addTriangle(gpa, .{ a, c, d }, 7);
    const m = b.mesh();
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0, 1, 0, -2, 0, 3, 0 }, m.flatVertices());
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, m.flatIndices());
    try testing.expectEqual(Vec3d{ 1, 0, -2 }, m.corners(0)[1]);
    try testing.expectEqual(@as(?u32, 7), m.tag(0));
    try testing.expectEqual(Vec3d{ 0, 0, -2 }, m.bounds().min);
    const owned = try b.toOwned(gpa);
    defer owned.free(gpa);
    try testing.expectEqual(@as(usize, 3), owned.vertices.len);
    try testing.expectEqual(@as(usize, 0), b.mesh().vertices.len);
}
