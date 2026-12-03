//! 凸体的支撑函数和组合件。"凸体"是任何有 `support(dir: Vec3) Vec3`（沿 dir 最远的点）的值，
//! 可选 `supportingFace(dir: Vec3, out: *Face) void`。Jolt 用模板，这里用 Zig 的鸭子类型（编译期求值，零开销）。
//! 移植自 JoltPhysics 56d45090 Jolt/Geometry/ConvexSupport.h（MIT）。
const std = @import("std");
const math = @import("core").math;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;

/// 支撑面最多的顶点数（Jolt 的 `Shape::SupportingFace` 是 StaticArray<Vec3, 32>）。
pub const max_face_points = 32;

/// 容量固定的点列（不分配；Jolt 的 StaticArray<Vec3, N>）。超出容量是程序错误。
pub fn Points(comptime capacity: usize) type {
    return struct {
        buf: [capacity]Vec3 = undefined,
        len: usize = 0,

        const Self = @This();
        pub const max = capacity;

        pub fn append(f: *Self, v: Vec3) void {
            std.debug.assert(f.len < capacity);
            f.buf[f.len] = v;
            f.len += 1;
        }

        pub fn items(f: anytype) switch (@TypeOf(f)) {
            *Self => []Vec3,
            *const Self => []const Vec3,
            else => @compileError("Points.items takes a pointer"),
        } {
            return f.buf[0..f.len];
        }

        pub fn clear(f: *Self) void {
            f.len = 0;
        }

        pub fn fromSlice(s: []const Vec3) Self {
            var f: Self = .{};
            for (s) |v| f.append(v);
            return f;
        }
    };
}

/// 一个面的顶点。
pub const Face = Points(max_face_points);

/// 变换过的凸体（只支持等比缩放）。
pub fn Transformed(comptime T: type) type {
    return struct {
        transform: Mat4,
        object: *const T,

        pub fn support(s: @This(), dir: Vec3) Vec3 {
            return s.transform.mulPoint(s.object.support(s.transform.mulDirTransposed(dir)));
        }

        pub fn supportingFace(s: @This(), dir: Vec3, out: *Face) void {
            s.object.supportingFace(s.transform.mulDirTransposed(dir), out);
            for (out.items()) |*v| v.* = s.transform.mulPoint(v.*);
        }
    };
}

pub fn transformed(transform: Mat4, object: anytype) Transformed(@TypeOf(object.*)) {
    return .{ .transform = transform, .object = object };
}

/// 在凸体外面包一层半径（闵可夫斯基和上一个球）。
pub fn AddConvexRadius(comptime T: type) type {
    return struct {
        object: *const T,
        radius: f32,

        pub fn support(s: @This(), dir: Vec3) Vec3 {
            const len = math.length(dir);
            const p = s.object.support(dir);
            return if (len > 0) p + math.scale(dir, s.radius / len) else p;
        }
    };
}

pub fn addConvexRadius(object: anytype, radius: f32) AddConvexRadius(@TypeOf(object.*)) {
    return .{ .object = object, .radius = radius };
}

/// 闵可夫斯基差 A - B。
pub fn MinkowskiDifference(comptime A: type, comptime B: type) type {
    return struct {
        a: *const A,
        b: *const B,

        pub fn support(s: @This(), dir: Vec3) Vec3 {
            return s.a.support(dir) - s.b.support(-dir);
        }
    };
}

pub fn minkowskiDifference(a: anytype, b: anytype) MinkowskiDifference(@TypeOf(a.*), @TypeOf(b.*)) {
    return .{ .a = a, .b = b };
}

/// 一个点。
pub const PointSupport = struct {
    point: Vec3,

    pub fn support(s: PointSupport, dir: Vec3) Vec3 {
        _ = dir;
        return s.point;
    }
};

/// 一个三角形。
pub const TriangleSupport = struct {
    v1: Vec3,
    v2: Vec3,
    v3: Vec3,

    pub fn support(s: TriangleSupport, dir: Vec3) Vec3 {
        const d1 = math.dot(s.v1, dir);
        const d2 = math.dot(s.v2, dir);
        const d3 = math.dot(s.v3, dir);
        if (d1 > d2) return if (d1 > d3) s.v1 else s.v3;
        return if (d2 > d3) s.v2 else s.v3;
    }

    pub fn supportingFace(s: TriangleSupport, dir: Vec3, out: *Face) void {
        _ = dir;
        out.append(s.v1);
        out.append(s.v2);
        out.append(s.v3);
    }
};

/// 一个凸多边形（顶点数组归调用方）。
pub const PolygonSupport = struct {
    vertices: []const Vec3,

    pub fn support(s: PolygonSupport, dir: Vec3) Vec3 {
        var best = s.vertices[0];
        var best_dot = math.dot(best, dir);
        for (s.vertices[1..]) |v| {
            const d = math.dot(v, dir);
            if (d > best_dot) {
                best_dot = d;
                best = v;
            }
        }
        return best;
    }

    pub fn supportingFace(s: PolygonSupport, dir: Vec3, out: *Face) void {
        _ = dir;
        for (s.vertices) |v| out.append(v);
    }
};

/// 一个轴对齐盒子（用 math.Aabb 的支撑点和支撑面）。
pub const BoxSupport = struct {
    box: math.Aabb,

    pub fn support(s: BoxSupport, dir: Vec3) Vec3 {
        return s.box.support(dir);
    }

    pub fn supportingFace(s: BoxSupport, dir: Vec3, out: *Face) void {
        for (s.box.supportingFace(dir)) |v| out.append(v);
    }
};

/// 球（中心 + 半径）。
pub const SphereSupport = struct {
    center: Vec3,
    radius: f32,

    pub fn support(s: SphereSupport, dir: Vec3) Vec3 {
        const len = math.length(dir);
        return if (len > 0) s.center + math.scale(dir, s.radius / len) else s.center;
    }
};

const testing = std.testing;

test "支撑函数：变换、加半径、闵可夫斯基差、三角形、多边形" {
    const box: BoxSupport = .{ .box = .fromCenterHalf(@splat(0), .{ 1, 2, 3 }) };
    try testing.expectEqual(Vec3{ 1, -2, 3 }, box.support(.{ 1, -1, 1 }));
    const moved = transformed(Mat4.translation(.{ 10, 0, 0 }), &box);
    try testing.expectEqual(Vec3{ 11, 2, 3 }, moved.support(.{ 1, 1, 1 }));
    const rounded = addConvexRadius(&box, 0.5);
    // 方向 y、z 分量为 0 时取 max 角，再沿 x 加 0.5
    try testing.expectEqual(Vec3{ 1.5, 2, 3 }, rounded.support(.{ 1, 0, 0 }));
    const pt: PointSupport = .{ .point = .{ 5, 0, 0 } };
    const diff = minkowskiDifference(&box, &pt);
    try testing.expectEqual(Vec3{ -4, 2, 3 }, diff.support(.{ 1, 1, 1 }));
    const tri: TriangleSupport = .{ .v1 = .{ 0, 0, 0 }, .v2 = .{ 1, 0, 0 }, .v3 = .{ 0, 1, 0 } };
    try testing.expectEqual(Vec3{ 0, 1, 0 }, tri.support(.{ -1, 2, 0 }));
    const verts = [_]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 2, 0 }, .{ 0, 2, 0 } };
    const poly: PolygonSupport = .{ .vertices = &verts };
    try testing.expectEqual(Vec3{ 2, 2, 0 }, poly.support(.{ 1, 1, 0 }));
    var face: Face = .{};
    moved.supportingFace(.{ -1, 0, 0 }, &face); // 顺着 -x 看过去先碰到 x 最大的面
    try testing.expectEqual(4, face.len);
    for (face.items()) |v| try testing.expectEqual(11, v[0]);
}
