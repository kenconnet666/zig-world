//! 形状的三角形（世界坐标）：建导航网格、导出、调试画用。对应 Jolt 的 GetTrianglesStart / GetTrianglesNext，
//! 写法是自己定的：一次把三角形追加到调用方的列表里（不分批、不按包围盒裁剪）。
//!
//! 约定：每个三角形 3 个顶点，外法线方向 = cross(v1 − v0, v2 − v0)（地面朝上，和 Recast 判断可走的方向一致）；
//! 缩放让形状里外翻转（三个分量乘积为负）时调换顶点顺序。
//! - 盒子：12 个三角形；三角形：自己；网格：全部三角形；高度场：每格两个（碰到洞的顶点不要）；
//! - 球、胶囊、圆柱、凸包：单位球（八面体细分两次，128 个三角形）的顶点经支撑函数（含凸半径）映射到表面，
//!   和 Jolt 的 ConvexShape 一样（Jolt 给胶囊、圆柱、凸包另写了专门的三角化，这里统一用支撑函数，退化的三角形不影响用途）；
//! - 装饰和复合形状：换算到内层 / 子形状的变换和缩放后递归。
const std = @import("std");
const math = @import("core").math;
const shape_mod = @import("shape.zig");
const scale_helpers = @import("scale.zig");
const cvx = @import("convex/support.zig");
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Shape = shape_mod.Shape;

/// 把形状的三角形追加到 out（每 3 个顶点一个三角形）。m 是质心到世界（只旋转平移），scale 在形状局部坐标系里先乘
pub fn append(s: *const Shape, gpa: Allocator, m: Mat4, scale: Vec3, out: *std.ArrayList(Vec3)) Allocator.Error!void {
    const flip = scale_helpers.isInsideOut(scale);
    switch (s.kind) {
        .empty => {},
        .box => |*b| try appendList(gpa, out, &unit_box, m, b.half_extent * scale, flip),
        .triangle => |*t| try appendTri(gpa, out, m.mulPoint(t.v[0] * scale), m.mulPoint(t.v[1] * scale), m.mulPoint(t.v[2] * scale), flip),
        .sphere, .capsule, .cylinder, .convex_hull => {
            var buf: cvx.Buffer = undefined;
            const sup = s.convexSupport(.include_convex_radius, @splat(1), &buf);
            try out.ensureUnusedCapacity(gpa, unit_sphere.len * 3);
            for (unit_sphere) |tri| {
                var v: [3]Vec3 = undefined;
                for (&v, tri) |*p, d| p.* = m.mulPoint(sup.support(d) * scale);
                appendTriAssumeCapacity(out, v[0], v[1], v[2], flip);
            }
        },
        .mesh => |*mesh| {
            try out.ensureUnusedCapacity(gpa, mesh.triangleCount() * 3);
            for (0..mesh.triangleCount()) |i| {
                const v = mesh.triangleVertices(i);
                appendTriAssumeCapacity(out, m.mulPoint(v[0] * scale), m.mulPoint(v[1] * scale), m.mulPoint(v[2] * scale), flip);
            }
        },
        .height_field => |*hf| {
            const n = hf.sample_count;
            if (n < 2) return;
            var y: u32 = 0;
            while (y + 1 < n) : (y += 1) {
                var x: u32 = 0;
                while (x + 1 < n) : (x += 1) {
                    // 和 Jolt 一样每格切成 (x,y)-(x,y+1)-(x+1,y+1) 和 (x,y)-(x+1,y+1)-(x+1,y)
                    const hole = [4]bool{ hf.isNoCollision(x, y), hf.isNoCollision(x, y + 1), hf.isNoCollision(x + 1, y + 1), hf.isNoCollision(x + 1, y) };
                    const p = [4]Vec3{ hf.position(x, y), hf.position(x, y + 1), hf.position(x + 1, y + 1), hf.position(x + 1, y) };
                    var w: [4]Vec3 = undefined;
                    for (&w, p) |*o, q| o.* = m.mulPoint(q * scale);
                    if (!hole[0] and !hole[1] and !hole[2]) try appendTri(gpa, out, w[0], w[1], w[2], flip);
                    if (!hole[0] and !hole[2] and !hole[3]) try appendTri(gpa, out, w[0], w[2], w[3], flip);
                }
            }
        },
        .scaled, .rotated_translated, .offset_center_of_mass => {
            const f = s.innerFrame(scale);
            try append(f.shape, gpa, m.mul(f.local), f.scale, out);
        },
        inline .static_compound, .mutable_compound => |*c| {
            for (c.subShapes()) |*sub| try append(sub.shape, gpa, m.mul(sub.localTransformNoScale(scale)), sub.transformScale(scale), out);
        },
    }
}

fn appendTri(gpa: Allocator, out: *std.ArrayList(Vec3), a: Vec3, b: Vec3, c: Vec3, flip: bool) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, 3);
    appendTriAssumeCapacity(out, a, b, c, flip);
}

fn appendTriAssumeCapacity(out: *std.ArrayList(Vec3), a: Vec3, b: Vec3, c: Vec3, flip: bool) void {
    if (flip) out.appendSliceAssumeCapacity(&.{ a, c, b }) else out.appendSliceAssumeCapacity(&.{ a, b, c });
}

fn appendList(gpa: Allocator, out: *std.ArrayList(Vec3), comptime list: []const [3]Vec3, m: Mat4, scale: Vec3, flip: bool) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, list.len * 3);
    for (list) |t| appendTriAssumeCapacity(out, m.mulPoint(t[0] * scale), m.mulPoint(t[1] * scale), m.mulPoint(t[2] * scale), flip);
}

/// 单位盒子 [-1, 1]³ 的 12 个三角形（外法线）
const unit_box = blk: {
    const faces = [6]struct { n: Vec3, u: Vec3, v: Vec3 }{
        .{ .n = .{ 1, 0, 0 }, .u = .{ 0, 0, -1 }, .v = .{ 0, 1, 0 } },
        .{ .n = .{ -1, 0, 0 }, .u = .{ 0, 0, 1 }, .v = .{ 0, 1, 0 } },
        .{ .n = .{ 0, 1, 0 }, .u = .{ 1, 0, 0 }, .v = .{ 0, 0, -1 } },
        .{ .n = .{ 0, -1, 0 }, .u = .{ 1, 0, 0 }, .v = .{ 0, 0, 1 } },
        .{ .n = .{ 0, 0, 1 }, .u = .{ 1, 0, 0 }, .v = .{ 0, 1, 0 } },
        .{ .n = .{ 0, 0, -1 }, .u = .{ -1, 0, 0 }, .v = .{ 0, 1, 0 } },
    };
    var tris: [12][3]Vec3 = undefined;
    for (faces, 0..) |f, i| {
        // u × v = n，四个角按逆时针（从外面看）
        const c = [4]Vec3{ f.n - f.u - f.v, f.n + f.u - f.v, f.n + f.u + f.v, f.n - f.u + f.v };
        tris[i * 2] = .{ c[0], c[1], c[2] };
        tris[i * 2 + 1] = .{ c[0], c[2], c[3] };
    }
    break :blk tris;
};

/// 单位球：八面体细分两次（128 个三角形，外法线）
const unit_sphere = blk: {
    @setEvalBranchQuota(100_000);
    const x: Vec3 = .{ 1, 0, 0 };
    const y: Vec3 = .{ 0, 1, 0 };
    const z: Vec3 = .{ 0, 0, 1 };
    var level: [8][3]Vec3 = .{
        .{ x, y, z },   .{ z, y, -x },  .{ -x, y, -z }, .{ -z, y, x },
        .{ x, z, -y },  .{ z, -x, -y }, .{ -x, -z, -y }, .{ -z, x, -y },
    };
    var tris: []const [3]Vec3 = &level;
    for (0..2) |_| {
        var next: [tris.len * 4][3]Vec3 = undefined;
        for (tris, 0..) |t, i| {
            const ab = normalize(t[0] + t[1]);
            const bc = normalize(t[1] + t[2]);
            const ca = normalize(t[2] + t[0]);
            next[i * 4 ..][0..4].* = .{ .{ t[0], ab, ca }, .{ ab, t[1], bc }, .{ ca, bc, t[2] }, .{ ab, bc, ca } };
        }
        const frozen = next;
        tris = &frozen;
    }
    var out: [tris.len][3]Vec3 = undefined;
    @memcpy(&out, tris);
    break :blk out;
};

fn normalize(v: Vec3) Vec3 {
    return v / @as(Vec3, @splat(@sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])));
}

const testing = std.testing;

fn normalOf(t: []const Vec3) Vec3 {
    return math.cross(t[1] - t[0], t[2] - t[0]);
}

test "形状的三角形：盒子 12 个、外法线；单位球的三角形都朝外；高度场每格两个、跳过洞；缩放翻转时换绕向" {
    const gpa = testing.allocator;
    var out: std.ArrayList(Vec3) = .empty;
    defer out.deinit(gpa);

    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1, 2, 3 } } });
    defer box.release();
    try append(box, gpa, Mat4.fromTrs(.{ 10, 0, 0 }, .identity, @splat(1)), @splat(1), &out);
    try testing.expectEqual(@as(usize, 36), out.items.len);
    var i: usize = 0;
    while (i < out.items.len) : (i += 3) {
        const t = out.items[i..][0..3];
        const center = (t[0] + t[1] + t[2]) / @as(Vec3, @splat(3));
        // 外法线和「中心 → 盒子中心」相反
        try testing.expect(math.dot(normalOf(t), center - Vec3{ 10, 0, 0 }) > 0);
        for (t) |p| try testing.expect(@abs(p[0] - 10) <= 1.0001 and @abs(p[1]) <= 2.0001 and @abs(p[2]) <= 3.0001);
    }

    for (unit_sphere) |t| try testing.expect(math.dot(normalOf(&t), t[0] + t[1] + t[2]) > 0);
    try testing.expectEqual(@as(usize, 128), unit_sphere.len);

    out.clearRetainingCapacity();
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 2 } });
    defer sphere.release();
    try append(sphere, gpa, Mat4.identity, @splat(1), &out);
    try testing.expectEqual(@as(usize, 128 * 3), out.items.len);
    for (out.items) |p| try testing.expectApproxEqAbs(@as(f32, 2), math.length(p), 1e-4);

    // 3 × 3 采样、中间一个洞：4 格 × 2 个三角形，有顶点是洞的不要
    out.clearRetainingCapacity();
    const nc = @import("height_field.zig").no_collision_value;
    const samples = [_]f32{ 0, 0, 0, 0, nc, 0, 0, 0, 0 };
    const hf = try Shape.create(gpa, .{ .height_field = .{ .samples = &samples, .sample_count = 3 } });
    defer hf.release();
    try append(hf, gpa, Mat4.identity, @splat(1), &out);
    // 8 个三角形里只有两个不碰中间：(1,0)-(2,1)-(2,0) 和 (0,1)-(0,2)-(1,2)
    try testing.expectEqual(@as(usize, 2 * 3), out.items.len);
    for (out.items) |p| try testing.expect(!(p[0] == 1 and p[2] == 1));
    out.clearRetainingCapacity();
    const flat = [_]f32{ 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    const hf2 = try Shape.create(gpa, .{ .height_field = .{ .samples = &flat, .sample_count = 3 } });
    defer hf2.release();
    try append(hf2, gpa, Mat4.identity, @splat(1), &out);
    try testing.expectEqual(@as(usize, 8 * 3), out.items.len);
    i = 0;
    while (i < out.items.len) : (i += 3) try testing.expect(normalOf(out.items[i..][0..3])[1] > 0);

    // x 方向缩放 -1：还是朝外
    out.clearRetainingCapacity();
    const flipped = try Shape.create(gpa, .{ .scaled = .{ .inner = box, .scale = .{ -1, 1, 1 } } });
    defer flipped.release();
    try append(flipped, gpa, Mat4.identity, @splat(1), &out);
    i = 0;
    while (i < out.items.len) : (i += 3) {
        const t = out.items[i..][0..3];
        try testing.expect(math.dot(normalOf(t), t[0] + t[1] + t[2]) > 0);
    }
}
