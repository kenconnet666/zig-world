//! 移植版和 C++ 版 Manifold 的对照测试（docs/design/manifold.md），移植完成后和 C++ 对照层一起删。
//! 比较：顶点数、三角形数、亏格、体积、表面积；顶点和三角形都按莫顿码排过序，算法一致时逐个对得上，
//! 位置允许 tol 的差（C++ 的球用 libm 的 cos，我们用确定性的 trig.cos，末位可能不同）。
const std = @import("std");
const cpp = @import("manifold.zig");
const mf = @import("manifold");
const testing = std.testing;
const gpa = testing.allocator;

/// 两边一样（tol 是位置和体积的允许误差）；不一样时打印第一个不同的地方
fn expectSame(c: *const cpp.Manifold, z: *const mf.Manifold, tol: f64) !void {
    try testing.expectEqual(c.status(), @as(i32, @intFromEnum(z.status())));
    try testing.expectEqual(@as(usize, c.numVert()), z.numVert());
    try testing.expectEqual(@as(usize, c.numTri()), z.numTri());
    try testing.expectEqual(c.genus(), z.genus());
    try testing.expectApproxEqAbs(c.volume(), z.volume(), tol * @max(1, @abs(c.volume())));
    try testing.expectApproxEqAbs(c.surfaceArea(), z.surfaceArea(), tol * @max(1, c.surfaceArea()));
    const cm = try c.mesh(gpa);
    defer cm.deinit(gpa);
    const zm = try z.meshGL(f64, -1);
    defer zm.deinit(gpa);
    for (cm.verts, 0..) |v, i| {
        const p: [3]f64 = zm.position(i);
        for (0..3) |k| {
            if (@abs(v[k] - p[k]) > tol) {
                std.debug.print("顶点 {d} 不同：C++ {any}，Zig {any}\n", .{ i, v, p });
                return error.TestExpectedEqual;
            }
        }
    }
    for (cm.tris, 0..) |t, i| {
        const zt = zm.tri_verts[3 * i ..][0..3];
        if (t[0] != zt[0] or t[1] != zt[1] or t[2] != zt[2]) {
            std.debug.print("三角形 {d} 不同：C++ {any}，Zig {any}\n", .{ i, t, zt.* });
            return error.TestExpectedEqual;
        }
    }
}

test {
    _ = cpp;
}

test "对照：基本形体" {
    {
        const c = cpp.Manifold.tetrahedron();
        defer c.destroy();
        var z = try mf.Manifold.tetrahedron(gpa);
        defer z.deinit();
        try expectSame(c, &z, 0);
    }
    for ([_][3]f64{ .{ 1, 1, 1 }, .{ 1, 2, 3 }, .{ 0.1, 5, 1e-3 } }) |size| {
        for ([_]bool{ false, true }) |center| {
            const c = cpp.Manifold.cube(size, center);
            defer c.destroy();
            var z = try mf.Manifold.cube(gpa, size, center);
            defer z.deinit();
            try expectSame(c, &z, 0);
        }
    }
}

test "对照：圆柱、圆锥" {
    const cases = [_]struct { h: f64, lo: f64, hi: f64, seg: i32, center: bool }{
        .{ .h = 2, .lo = 1, .hi = -1, .seg = 64, .center = false },
        .{ .h = 1, .lo = 0.5, .hi = 0.25, .seg = 17, .center = true },
        .{ .h = 3, .lo = 1, .hi = 0, .seg = 32, .center = false },
        .{ .h = 3, .lo = 0, .hi = 1, .seg = 32, .center = true },
        .{ .h = 10, .lo = 4, .hi = -1, .seg = 0, .center = false },
    };
    for (cases) |k| {
        const c = cpp.Manifold.cylinder(k.h, k.lo, k.hi, k.seg, k.center);
        defer c.destroy();
        var z = try mf.Manifold.cylinder(gpa, k.h, k.lo, k.hi, k.seg, k.center);
        defer z.deinit();
        try expectSame(c, &z, 1e-15);
    }
}

test "对照：球" {
    for ([_]i32{ 4, 8, 13, 32, 64 }) |seg| {
        const c = cpp.Manifold.sphere(1.5, seg);
        defer c.destroy();
        var z = try mf.Manifold.sphere(gpa, 1.5, seg);
        defer z.deinit();
        try expectSame(c, &z, 1e-14);
    }
}

test "对照：拉伸、旋转体" {
    const square = [_][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const l_shape = [_][2]f64{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
    const outer = [_][2]f64{ .{ -2, -2 }, .{ 2, -2 }, .{ 2, 2 }, .{ -2, 2 } };
    const hole = [_][2]f64{ .{ -1, -1 }, .{ -1, 1 }, .{ 1, 1 }, .{ 1, -1 } };
    const polys = [_]cpp.Polygons{ &.{&square}, &.{&l_shape}, &.{ &outer, &hole } };
    for (polys) |p| {
        const zp = try toVec2(p);
        defer freeVec2(zp);
        const ex = [_]struct { h: f64, div: i32, twist: f64, s: [2]f64 }{
            .{ .h = 1, .div = 0, .twist = 0, .s = .{ 1, 1 } },
            .{ .h = 2, .div = 3, .twist = 45, .s = .{ 0.5, 0.7 } },
            .{ .h = 3, .div = 0, .twist = 0, .s = .{ 0, 0 } },
        };
        for (ex) |e| {
            const c = try cpp.Manifold.extrude(gpa, p, e.h, e.div, e.twist, e.s);
            defer c.destroy();
            var z = try mf.Manifold.extrude(gpa, zp, e.h, e.div, e.twist, e.s);
            defer z.deinit();
            try expectSame(c, &z, 1e-14);
        }
    }
    const rect = [_][2]f64{ .{ 1, -0.5 }, .{ 2, -0.5 }, .{ 2, 0.5 }, .{ 1, 0.5 } };
    const cross = [_][2]f64{ .{ -1, -1 }, .{ 1, -1 }, .{ 1.5, 0 }, .{ 1, 1 }, .{ -1, 1 } };
    for ([_]cpp.Polygons{ &.{&rect}, &.{&cross} }) |p| {
        const zp = try toVec2(p);
        defer freeVec2(zp);
        for ([_]f64{ 360, 180, 45 }) |deg| {
            const c = try cpp.Manifold.revolve(gpa, p, 24, deg);
            defer c.destroy();
            var z = try mf.Manifold.revolve(gpa, zp, 24, deg);
            defer z.deinit();
            try expectSame(c, &z, 1e-14);
        }
    }
}

test "对照：变换" {
    const c0 = cpp.Manifold.cube(.{ 1, 2, 3 }, true);
    defer c0.destroy();
    var z0 = try mf.Manifold.cube(gpa, .{ 1, 2, 3 }, true);
    defer z0.deinit();
    const ts = [_][12]f64{
        .{ 0, 1, 0, -1, 0, 0, 0, 0, 1, 5, 6, 7 }, // 轴对齐旋转 + 平移
        .{ 0.8, 0.6, 0, -0.6, 0.8, 0, 0, 0, 1, 0, 0, 0 }, // 一般旋转
        .{ -1, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0 }, // 镜像 + 缩放
    };
    for (ts) |t| {
        const c = c0.transform(t);
        defer c.destroy();
        var z = try z0.transform(mf.linalg.Mat3x4.fromArray(t));
        defer z.deinit();
        try expectSame(c, &z, 1e-15);
    }
}

test "对照：三角化" {
    const square = [_][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const l_shape = [_][2]f64{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
    const outer = [_][2]f64{ .{ -2, -2 }, .{ 2, -2 }, .{ 2, 2 }, .{ -2, 2 } };
    const hole = [_][2]f64{ .{ -1, -1 }, .{ -1, 1 }, .{ 1, 1 }, .{ 1, -1 } };
    const hole2 = [_][2]f64{ .{ 1.2, 1.2 }, .{ 1.2, 1.8 }, .{ 1.8, 1.8 }, .{ 1.8, 1.2 } };
    // 星形（凹）
    var star: [20][2]f64 = undefined;
    for (&star, 0..) |*s, i| {
        const a = @as(f64, @floatFromInt(i)) * std.math.pi / 10.0;
        const r: f64 = if (i % 2 == 0) 1 else 0.4;
        s.* = .{ r * @cos(a), r * @sin(a) };
    }
    const polys = [_]cpp.Polygons{ &.{&square}, &.{&l_shape}, &.{ &outer, &hole }, &.{ &outer, &hole, &hole2 }, &.{&star} };
    for (polys) |p| {
        const ct = try cpp.triangulate(gpa, p, -1);
        defer gpa.free(ct);
        const zp = try toVec2(p);
        defer freeVec2(zp);
        const zt = try mf.triangulate(gpa, zp, -1, true);
        defer gpa.free(zt);
        try testing.expectEqual(ct.len, zt.len);
        for (ct, zt) |a, b| {
            for (0..3) |k| try testing.expectEqual(@as(i32, @intCast(a[k])), b[k]);
        }
    }
}

fn toVec2(p: cpp.Polygons) ![][]mf.linalg.Vec2 {
    const out = try gpa.alloc([]mf.linalg.Vec2, p.len);
    for (p, out) |poly, *o| {
        o.* = try gpa.alloc(mf.linalg.Vec2, poly.len);
        for (poly, o.*) |a, *b| b.* = .{ a[0], a[1] };
    }
    return out;
}

fn freeVec2(p: [][]mf.linalg.Vec2) void {
    for (p) |poly| gpa.free(poly);
    gpa.free(p);
}
