//! 网格形状的测试：点测试移植自 JoltPhysics 56d45090 UnitTests/Physics/CollidePointTests.cpp 的 TestCollidePointVsMesh（MIT）；
//! 其余是自己的：BVH 结构、射线和逐个三角形暴力求的结果对比、活动边、清理和报错。
const std = @import("std");
const math = @import("math");
const geometry = @import("../geometry/root.zig");
const root = @import("root.zig");
const Shape = root.Shape;
const Mesh = root.Mesh;
const query = root.query;
const IndexedTriangle = root.mesh.IndexedTriangle;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const testing = std.testing;
const gpa = testing.allocator;

/// 起伏的地形网格（n×n 个格子，每格两个三角形，逆时针朝上）
fn terrain(comptime n: usize, rnd: std.Random) struct { v: [(n + 1) * (n + 1)][3]f32, t: [n * n * 2]IndexedTriangle } {
    var out: @TypeOf(terrain(n, rnd)) = undefined;
    for (0..n + 1) |z| for (0..n + 1) |x| {
        out.v[z * (n + 1) + x] = .{ @floatFromInt(x), rnd.float(f32) * 2 - 1, @floatFromInt(z) };
    };
    var k: usize = 0;
    for (0..n) |z| for (0..n) |x| {
        const a: u32 = @intCast(z * (n + 1) + x);
        const b = a + 1;
        const c = a + @as(u32, n) + 1;
        const d = c + 1;
        out.t[k] = .{ .idx = .{ a, c, d }, .user_data = @intCast(k) };
        out.t[k + 1] = .{ .idx = .{ a, d, b }, .user_data = @intCast(k + 1) };
        k += 2;
    };
    return out;
}

test "网格：BVH 每个三角形恰好一次，叶子不超过上限，包围盒包住三角形" {
    var prng = std.Random.DefaultPrng.init(1);
    const ter = terrain(20, prng.random());
    const s = try Shape.create(gpa, .{ .mesh = .{ .vertices = &ter.v, .triangles = &ter.t, .max_triangles_per_leaf = 4 } });
    defer s.release();
    const m = &s.kind.mesh;
    try testing.expectEqual(800, m.triangleCount());
    try testing.expectEqual(10, m.triangle_bits); // 2^10 = 1024 ≥ 800
    const Visit = struct {
        seen: [800]u8 = @splat(0),
        ok: bool = true,
        pub fn shouldAbort(_: *const @This()) bool {
            return false;
        }
        pub fn shouldVisitNode(_: *const @This(), _: usize) bool {
            return true;
        }
        pub fn visitNodes(v: *@This(), b: *const geometry.Box4, ids: *[4]u32, _: usize) usize {
            // 空子节点的包围盒是反的，非空的要能包住下面所有三角形（这里只查形状对）
            var n: usize = 0;
            var out = ids.*;
            for (0..4) |i| if (ids[i] != 0xFFFF_FFFF) {
                const bb = b.get(i);
                if (bb.isEmpty()) v.ok = false;
                out[n] = ids[i];
                n += 1;
            };
            ids.* = out;
            return n;
        }
        pub fn visitTriangles(v: *@This(), mesh: *const Mesh, first: u32, count: u32) void {
            if (count == 0 or count > 4) v.ok = false;
            for (first..first + count) |i| v.seen[i] += 1;
            _ = mesh;
        }
    };
    var v: Visit = .{};
    m.walk(&v);
    try testing.expect(v.ok);
    for (v.seen) |c| try testing.expectEqual(1, c);
    // 根的包围盒
    for (ter.v) |p| try testing.expect(m.bounds.contains(p));
}

test "网格：最近射线、全部射线和逐个三角形暴力求的一致" {
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    const ter = terrain(16, rnd);
    const s = try Shape.create(gpa, .{ .mesh = .{ .vertices = &ter.v, .triangles = &ter.t } });
    defer s.release();
    const m = &s.kind.mesh;
    for (0..300) |_| {
        const from: Vec3 = .{ rnd.float(f32) * 16, 3, rnd.float(f32) * 16 };
        const to: Vec3 = .{ rnd.float(f32) * 16, -3, rnd.float(f32) * 16 };
        const ray: query.RayCast = .{ .origin = from, .direction = to - from };
        // 暴力：最近的正面命中和全部命中数（含背面）
        var best: f32 = 1 + std.math.floatEps(f32);
        var count_all: usize = 0;
        for (0..m.triangleCount()) |i| {
            const t = m.triangleVertices(i);
            const f = geometry.ray.rayTriangle(ray.origin, ray.direction, t[0], t[1], t[2]);
            if (f <= 1) count_all += 1;
            best = @min(best, f);
        }
        var hit: query.RayCastResult = .{};
        const got = s.castRay(ray, .{}, &hit);
        try testing.expectEqual(best <= 1, got);
        if (got) {
            try testing.expectApproxEqAbs(best, hit.fraction, 1e-6);
            // 命中的三角形确实在那个位置
            const t = m.triangleVertices(m.triangleOf(hit.sub_shape_id));
            try testing.expectApproxEqAbs(hit.fraction, geometry.ray.rayTriangle(ray.origin, ray.direction, t[0], t[1], t[2]), 1e-6);
        }
        var all: query.AllHits(query.RayCastResult) = .init(gpa);
        defer all.deinit();
        var rs: query.RayCastSettings = .{};
        rs.setBackFaceMode(.collide_with_back_faces);
        s.castRayAll(ray, rs, .{}, &all, root.no_filter);
        try testing.expectEqual(count_all, all.hits.items.len);
    }
}

test "网格：点测试（封闭的盒子网格，一半内外翻转）" {
    const indices = [12][3]u32{ .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 4, 7, 5 }, .{ 4, 6, 7 }, .{ 2, 3, 6 }, .{ 3, 7, 6 }, .{ 1, 0, 4 }, .{ 1, 4, 5 }, .{ 1, 7, 3 }, .{ 1, 5, 7 }, .{ 0, 2, 6 }, .{ 0, 6, 4 } };
    const cube = [8]Vec3{ .{ -1, -1, -1 }, .{ 1, -1, -1 }, .{ -1, -1, 1 }, .{ 1, -1, 1 }, .{ -1, 1, -1 }, .{ 1, 1, -1 }, .{ -1, 1, 1 }, .{ 1, 1, 1 } };
    const probes = [6]Vec3{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 0 }, .{ 0, 1, 0 }, .{ 0, 0, -1 }, .{ 0, 0, 1 } };
    const g = 2;
    const count = (2 * g + 1) * (2 * g + 1) * (2 * g + 1);
    var verts: [count * 8][3]f32 = undefined;
    var tris: [count * 12]IndexedTriangle = undefined;
    var prng = std.Random.DefaultPrng.init(3);
    const rnd = prng.random();
    var c: usize = 0;
    var x: i32 = -g;
    while (x <= g) : (x += 1) {
        var y: i32 = -g;
        while (y <= g) : (y += 1) {
            var z: i32 = -g;
            while (z <= g) : (z += 1) {
                const center: Vec3 = .{ @floatFromInt(x), @floatFromInt(y), @floatFromInt(z) };
                for (cube, 0..) |cv, i| verts[c * 8 + i] = center + cv * Vec3{ 0.1 + rnd.float(f32) * 0.2, 0.1 + rnd.float(f32) * 0.2, 0.1 + rnd.float(f32) * 0.2 };
                // 内外翻转的形状点测试结果应该一样
                const flip = @mod(y, 2) == 0;
                const base: u32 = @intCast(c * 8);
                for (indices, 0..) |idx, i| tris[c * 12 + i] = .{ .idx = .{ base + idx[0], base + idx[if (flip) 2 else 1], base + idx[if (flip) 1 else 2] } };
                c += 1;
            }
        }
    }
    const s = try Shape.create(gpa, .{ .mesh = .{ .vertices = &verts, .triangles = &tris } });
    defer s.release();
    x = -g;
    while (x <= g) : (x += 1) {
        var y: i32 = -g;
        while (y <= g) : (y += 1) {
            var z: i32 = -g;
            while (z <= g) : (z += 1) {
                const center: Vec3 = .{ @floatFromInt(x), @floatFromInt(y), @floatFromInt(z) };
                var col: query.AllHits(query.CollidePointResult) = .init(gpa);
                defer col.deinit();
                s.collidePoint(center - s.centerOfMass(), .{}, &col, root.no_filter);
                try testing.expectEqual(1, col.hits.items.len);
                for (probes) |p| {
                    col.hits.clearRetainingCapacity();
                    s.collidePoint(center + math.scale(p, 0.4), .{}, &col, root.no_filter);
                    try testing.expectEqual(0, col.hits.items.len);
                }
            }
        }
    }
}

test "网格：活动边（平面内部的边不活动，边界和折起来的边活动）" {
    // 3×1 的条带：中间那格往上折 30°（凸起的边活动），其余平的
    const v = [8][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 2, 0.577, 0 }, .{ 3, 0.577, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 2, 0.577, 1 }, .{ 3, 0.577, 1 } };
    var t: [6]IndexedTriangle = undefined;
    for (0..3) |i| {
        const a: u32 = @intCast(i);
        t[i * 2] = .{ .idx = .{ a, a + 4, a + 5 } };
        t[i * 2 + 1] = .{ .idx = .{ a, a + 5, a + 1 } };
    }
    const s = try Shape.create(gpa, .{ .mesh = .{ .vertices = &v, .triangles = &t } });
    defer s.release();
    const m = &s.kind.mesh;
    // 找某条边（两个顶点）在网格里的活动标志
    const Edge = struct {
        fn active(mesh: *const Mesh, a: u32, b: u32) ?bool {
            for (mesh.triangles, mesh.flags) |tri, f| for (0..3) |e| {
                const p = tri[e];
                const q = tri[(e + 1) % 3];
                if ((p == a and q == b) or (p == b and q == a)) return f & (@as(u8, 1) << @intCast(e)) != 0;
            };
            return null;
        }
    };
    try testing.expectEqual(true, Edge.active(m, 0, 4).?); // 边界
    try testing.expectEqual(false, Edge.active(m, 0, 5).?); // 一格里的对角线（共面）
    try testing.expectEqual(false, Edge.active(m, 1, 5).?); // 从平地往上折：凹边（槽），不活动
    try testing.expectEqual(true, Edge.active(m, 2, 6).?); // 从斜坡到平台：30° 的凸边，活动
    // 阈值为负：全部活动
    const all = try Shape.create(gpa, .{ .mesh = .{ .vertices = &v, .triangles = &t, .active_edge_cos_threshold = -1 } });
    defer all.release();
    for (all.kind.mesh.flags) |f| try testing.expectEqual(0b111, f);
}

test "网格：清理（去掉退化和重复的三角形）、报错" {
    const v = [5][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 }, .{ 2, 0, 0 }, .{ 1, 1, 1 } };
    const t = [_]IndexedTriangle{
        .{ .idx = .{ 0, 2, 1 } },
        .{ .idx = .{ 2, 1, 0 } }, // 重复（轮换过）
        .{ .idx = .{ 0, 1, 3 } }, // 退化（三点共线）
        .{ .idx = .{ 1, 2, 4 } },
    };
    const s = try Shape.create(gpa, .{ .mesh = .{ .vertices = &v, .triangles = &t } });
    defer s.release();
    try testing.expectEqual(2, s.kind.mesh.triangleCount());
    try testing.expectError(error.NoTriangles, Shape.create(gpa, .{ .mesh = .{ .vertices = &v, .triangles = t[2..3] } }));
    try testing.expectError(error.InvalidVertexIndex, Shape.create(gpa, .{ .mesh = .{ .vertices = &v, .triangles = &.{.{ .idx = .{ 0, 1, 9 } }} } }));
    try testing.expectError(error.InvalidMaterialIndex, Shape.create(gpa, .{ .mesh = .{ .vertices = &v, .triangles = &.{.{ .idx = .{ 0, 2, 1 }, .material = 1 }} } }));
    try testing.expectError(error.InvalidMaxTrianglesPerLeaf, Shape.create(gpa, .{ .mesh = .{ .vertices = &v, .triangles = &t, .max_triangles_per_leaf = 0 } }));
}

test "网格：法线、材质、用户数据、支撑面" {
    var prng = std.Random.DefaultPrng.init(5);
    const ter = terrain(4, prng.random());
    var tris = ter.t;
    for (&tris, 0..) |*t, i| t.material = @intCast(i % 3);
    const s = try Shape.create(gpa, .{ .mesh = .{ .vertices = &ter.v, .triangles = &tris, .materials = &.{ 10, 11, 12 }, .per_triangle_user_data = true } });
    defer s.release();
    const m = &s.kind.mesh;
    for (0..m.triangleCount()) |i| {
        const id = (query.SubShapeIdCreator{}).push(@intCast(i), m.triangle_bits).id;
        const ud = m.triangleUserData(id);
        // 用户数据就是原始序号：对得上材质、法线朝上
        try testing.expectEqual(10 + ud % 3, s.material(id));
        const n = s.surfaceNormal(id, @splat(0));
        try testing.expect(n[1] > 0);
        try testing.expect(math.isNormalized(n, 1e-5));
        var face: geometry.convex_support.Face = .{};
        s.supportingFace(id, .{ 0, -1, 0 }, @splat(1), Mat4.translation(.{ 0, 5, 0 }), &face);
        try testing.expectEqual(3, face.len);
        const t = m.triangleVertices(i);
        try testing.expect(math.approxEq(t[0] + Vec3{ 0, 5, 0 }, face.buf[0], 1e-6));
        // 内外翻转的缩放：绕序反过来
        face.clear();
        s.supportingFace(id, .{ 0, -1, 0 }, .{ 1, -1, 1 }, Mat4.identity, &face);
        try testing.expect(math.approxEq(t[2] * Vec3{ 1, -1, 1 }, face.buf[1], 1e-6));
    }
}
