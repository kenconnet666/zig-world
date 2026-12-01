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

/// 两边各自按同样的步骤建一个网格
const Pair = struct {
    c: *cpp.Manifold,
    z: mf.Manifold,

    fn deinit(p: *Pair) void {
        p.c.destroy();
        p.z.deinit();
    }
    fn cube(size: [3]f64, center: bool) !Pair {
        return .{ .c = cpp.Manifold.cube(size, center), .z = try mf.Manifold.cube(gpa, size, center) };
    }
    fn sphere(r: f64, seg: i32) !Pair {
        return .{ .c = cpp.Manifold.sphere(r, seg), .z = try mf.Manifold.sphere(gpa, r, seg) };
    }
    fn cylinder(h: f64, lo: f64, hi: f64, seg: i32, center: bool) !Pair {
        return .{ .c = cpp.Manifold.cylinder(h, lo, hi, seg, center), .z = try mf.Manifold.cylinder(gpa, h, lo, hi, seg, center) };
    }
    fn transform(p: *const Pair, t: [12]f64) !Pair {
        return .{ .c = p.c.transform(t), .z = try p.z.transform(mf.linalg.Mat3x4.fromArray(t)) };
    }
    fn translate(p: *const Pair, v: [3]f64) !Pair {
        return p.transform(.{ 1, 0, 0, 0, 1, 0, 0, 0, 1, v[0], v[1], v[2] });
    }
    fn boolean(a: *const Pair, b: *const Pair, op: mf.OpType) !Pair {
        return .{ .c = a.c.boolean(b.c, @enumFromInt(@intFromEnum(op))), .z = try a.z.boolean(&b.z, op) };
    }
    fn expect(p: *const Pair, tol: f64) !void {
        try expectSame(p.c, &p.z, tol);
    }
};

test "对照：布尔（立方体、球、圆柱）" {
    var a = try Pair.cube(.{ 1, 1, 1 }, true);
    defer a.deinit();
    var b0 = try Pair.cube(.{ 1, 1, 1 }, true);
    defer b0.deinit();
    var b = try b0.translate(.{ 0.5, 0.5, 0.5 });
    defer b.deinit();
    var s = try Pair.sphere(0.6, 32);
    defer s.deinit();
    var cyl = try Pair.cylinder(3, 0.3, -1, 24, true);
    defer cyl.deinit();
    var far = try b0.translate(.{ 5, 0, 0 });
    defer far.deinit();
    const cases = [_]struct { a: *const Pair, b: *const Pair }{
        .{ .a = &a, .b = &b },
        .{ .a = &a, .b = &s },
        .{ .a = &s, .b = &cyl },
        .{ .a = &a, .b = &cyl },
        .{ .a = &a, .b = &far },
        .{ .a = &a, .b = &a },
    };
    for (cases, 0..) |k, i| {
        for ([_]mf.OpType{ .add, .subtract, .intersect }) |op| {
            var r = try k.a.boolean(k.b, op);
            defer r.deinit();
            r.expect(1e-12) catch |e| {
                std.debug.print("第 {d} 组、{t} 不一致\n", .{ i, op });
                return e;
            };
        }
    }
}

test "对照：布尔（旋转、链式）" {
    var a = try Pair.cube(.{ 2, 2, 2 }, true);
    defer a.deinit();
    var b0 = try Pair.cube(.{ 1, 1, 3 }, true);
    defer b0.deinit();
    // 绕 z 转 30°，再绕 x 转一点
    const c = @cos(std.math.pi / 6.0);
    const sn = @sin(std.math.pi / 6.0);
    var b = try b0.transform(.{ c, sn, 0, -sn, c, 0, 0, 0, 1, 0.3, 0.1, 0 });
    defer b.deinit();
    var d1 = try a.boolean(&b, .subtract);
    defer d1.deinit();
    try d1.expect(1e-12);
    var s = try Pair.sphere(1.2, 48);
    defer s.deinit();
    var d2 = try d1.boolean(&s, .intersect);
    defer d2.deinit();
    try d2.expect(1e-12);
    var d3 = try d2.boolean(&b, .add);
    defer d3.deinit();
    try d3.expect(1e-12);
}

test "对照：批量布尔" {
    var a = try Pair.cube(.{ 1, 1, 1 }, true);
    defer a.deinit();
    var bs: [6]Pair = undefined;
    var n: usize = 0;
    defer for (bs[0..n]) |*p| p.deinit();
    const offs = [_][3]f64{ .{ 0.5, 0.5, 0.5 }, .{ -0.4, 0.3, 0 }, .{ 3, 0, 0 }, .{ 3.5, 0.2, 0 }, .{ 0, -3, 0 }, .{ 0.1, 0.1, -0.6 } };
    for (offs) |o| {
        bs[n] = try a.translate(o);
        n += 1;
    }
    var c_list: [7]*const cpp.Manifold = undefined;
    var z_list: [7]*const mf.Manifold = undefined;
    c_list[0] = a.c;
    z_list[0] = &a.z;
    for (bs[0..n], 1..) |*p, i| {
        c_list[i] = p.c;
        z_list[i] = &p.z;
    }
    for ([_]mf.OpType{ .add, .subtract, .intersect }) |op| {
        const count: usize = if (op == .intersect) 3 else 7;
        var r: Pair = .{ .c = cpp.Manifold.batchBoolean(c_list[0..count], @enumFromInt(@intFromEnum(op))), .z = try mf.Manifold.batchBoolean(gpa, z_list[0..count], op) };
        defer r.deinit();
        r.expect(1e-12) catch |e| {
            std.debug.print("批量 {t} 不一致\n", .{op});
            return e;
        };
    }
}

/// 带属性的立方体：每个三角形的角各一份属性（面编号、x / 2），合并表把位置一样的连起来
fn propCube() !Pair {
    var plain = try mf.Manifold.cube(gpa, .{ 1, 1, 1 }, true);
    defer plain.deinit();
    const m = try plain.meshGL(f64, -1);
    defer m.deinit(gpa);
    var props: std.ArrayList(f64) = .empty;
    defer props.deinit(gpa);
    var tris: std.ArrayList(u32) = .empty;
    defer tris.deinit(gpa);
    var from: std.ArrayList(u32) = .empty;
    defer from.deinit(gpa);
    var to: std.ArrayList(u32) = .empty;
    defer to.deinit(gpa);
    for (0..m.numVert()) |v| {
        const p = m.position(v);
        try props.appendSlice(gpa, &.{ p[0], p[1], p[2], -1, -1 });
    }
    for (0..m.numTri()) |t| {
        const v = m.tri_verts[3 * t ..][0..3];
        const n = mf.linalg.cross(m.position(v[1]) - m.position(v[0]), m.position(v[2]) - m.position(v[0]));
        const face = n[0] + 2 * n[1] + 3 * n[2];
        for (v) |vi| {
            const idx: u32 = @intCast(props.items.len / 5);
            const p = m.position(vi);
            try props.appendSlice(gpa, &.{ p[0], p[1], p[2], face, p[0] / 2 });
            try tris.append(gpa, idx);
            try from.append(gpa, idx);
            try to.append(gpa, vi);
        }
    }
    const mesh: mf.MeshGL64 = .{ .num_prop = 5, .vert_properties = props.items, .tri_verts = tris.items, .merge_from_vert = from.items, .merge_to_vert = to.items };
    return .{ .c = cpp.Manifold.fromMeshGL(5, props.items, tris.items, from.items, to.items), .z = try mf.Manifold.fromMeshGL(gpa, f64, mesh) };
}

/// 导出的 MeshGL 一样（属性、三角形、合并表、分段；原始网格编号两边不是同一个计数器，只比个数）
fn expectSameMeshGL(p: *const Pair, tol: f64) !void {
    try p.expect(tol);
    const cm = try p.c.meshGL(gpa);
    defer cm.deinit(gpa);
    const zm = try p.z.meshGL(f64, -1);
    defer zm.deinit(gpa);
    try testing.expectEqual(cm.num_prop, zm.num_prop);
    try testing.expectEqual(cm.props.len, zm.vert_properties.len);
    for (cm.props, zm.vert_properties, 0..) |a, b, i| {
        if (@abs(a - b) > tol) {
            std.debug.print("属性 {d}（顶点 {d}）不同：C++ {d}，Zig {d}\n", .{ i, i / cm.num_prop, a, b });
            return error.TestExpectedEqual;
        }
    }
    try testing.expectEqualSlices(u32, cm.tris, zm.tri_verts);
    try testing.expectEqualSlices(u32, cm.merge_from, zm.merge_from_vert);
    try testing.expectEqualSlices(u32, cm.merge_to, zm.merge_to_vert);
    try testing.expectEqualSlices(u32, cm.run_index, zm.run_index);
    try testing.expectEqual(cm.run_original_id.len, zm.run_original_id.len);
}

test "对照：属性（导入、布尔、变换）" {
    var a = try propCube();
    defer a.deinit();
    try expectSameMeshGL(&a, 0);
    var s = try Pair.sphere(0.65, 24);
    defer s.deinit();
    for ([_]mf.OpType{ .add, .subtract, .intersect }) |op| {
        var r = try a.boolean(&s, op);
        defer r.deinit();
        expectSameMeshGL(&r, 1e-12) catch |e| {
            std.debug.print("属性 + {t} 不一致\n", .{op});
            return e;
        };
    }
    // 两个都带属性
    var b = try a.translate(.{ 0.3, 0.4, 0.2 });
    defer b.deinit();
    var u = try a.boolean(&b, .add);
    defer u.deinit();
    try expectSameMeshGL(&u, 1e-12);
    // 旋转（行列式为正）
    var r = try a.transform(.{ 0, 1, 0, -1, 0, 0, 0, 0, 1, 0, 0, 0 });
    defer r.deinit();
    try expectSameMeshGL(&r, 0);
}

test "对照：带属性的镜像（FlipTris）" {
    var a = try propCube();
    defer a.deinit();
    var m = try a.transform(.{ -1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 });
    defer m.deinit();
    // 镜像后每个属性顶点的位置属性（第 5 个数是原来的 x / 2）应该等于 -镜像后的 x / 2
    const cm = try m.c.meshGL(gpa);
    defer cm.deinit(gpa);
    const zm = try m.z.meshGL(f64, -1);
    defer zm.deinit(gpa);
    var c_bad: usize = 0;
    var z_bad: usize = 0;
    for (0..cm.props.len / 5) |v| {
        if (cm.props[5 * v + 4] != -cm.props[5 * v] / 2) c_bad += 1;
    }
    for (0..zm.numVert()) |v| {
        if (zm.vert_properties[5 * v + 4] != -zm.vert_properties[5 * v] / 2) z_bad += 1;
    }
    // 上游的 FlipTris 把属性顶点留在反向后的半边上，对不上（实测 16 个）；我们修了
    try testing.expect(c_bad > 0);
    try testing.expectEqual(@as(usize, 0), z_bad);
}

test "对照：平面切割、细分、简化、拆分" {
    var s = try Pair.sphere(1, 32);
    defer s.deinit();
    var c = try Pair.cube(.{ 1, 2, 3 }, true);
    defer c.deinit();
    const planes = [_]struct { n: [3]f64, o: f64 }{ .{ .n = .{ 0, 0, 1 }, .o = 0 }, .{ .n = .{ 1, 1, 0.3 }, .o = 0.2 }, .{ .n = .{ -0.2, 1, 0 }, .o = -0.4 } };
    for ([_]*const Pair{ &s, &c }) |p| {
        for (planes) |pl| {
            const cs = p.c.splitByPlane(pl.n, pl.o);
            const zs = try p.z.splitByPlane(pl.n, pl.o);
            var first: Pair = .{ .c = cs[0], .z = zs[0] };
            defer first.deinit();
            var second: Pair = .{ .c = cs[1], .z = zs[1] };
            defer second.deinit();
            try first.expect(1e-12);
            try second.expect(1e-12);
            var trim: Pair = .{ .c = p.c.trimByPlane(pl.n, pl.o), .z = try p.z.trimByPlane(pl.n, pl.o) };
            defer trim.deinit();
            try trim.expect(1e-12);
        }
    }
    // 细分：立方体每条边切 3 段、按长度切；再简化回去
    var r3: Pair = .{ .c = c.c.refine(3), .z = try c.z.refine(3) };
    defer r3.deinit();
    try r3.expect(1e-12);
    var rl: Pair = .{ .c = c.c.refineToLength(0.3), .z = try c.z.refineToLength(0.3) };
    defer rl.deinit();
    try rl.expect(1e-12);
    var simp: Pair = .{ .c = rl.c.simplify(0.01), .z = try rl.z.simplify(0.01) };
    defer simp.deinit();
    try simp.expect(1e-12);
    // 拆分：三个不相交的合成再拆开
    var b = try c.translate(.{ 5, 0, 0 });
    defer b.deinit();
    var u = try c.boolean(&b, .add);
    defer u.deinit();
    var merged = try u.boolean(&s, .add);
    defer merged.deinit();
    const cparts = try merged.c.decompose(gpa);
    defer {
        for (cparts) |p| p.destroy();
        gpa.free(cparts);
    }
    const zparts = try merged.z.decompose();
    defer {
        for (zparts) |*p| p.deinit();
        gpa.free(zparts);
    }
    try testing.expectEqual(cparts.len, zparts.len);
    for (cparts, zparts) |cp, *zp| try expectSame(cp, zp, 1e-12);
}

/// 两组多边形一样（轮廓先后和起点可以不同）
fn expectSamePolygons(c: [][][2]f64, z: mf.OwnedPolygons, tol: f64) !void {
    try testing.expectEqual(c.len, z.len);
    const used = try gpa.alloc(bool, z.len);
    defer gpa.free(used);
    @memset(used, false);
    outer: for (c) |cp| {
        for (z, 0..) |zp, zi| {
            if (used[zi] or zp.len != cp.len) continue;
            for (0..zp.len) |shift| {
                const ok = for (cp, 0..) |p, i| {
                    const q = zp[(i + shift) % zp.len];
                    if (@abs(p[0] - q[0]) > tol or @abs(p[1] - q[1]) > tol) break false;
                } else true;
                if (ok) {
                    used[zi] = true;
                    continue :outer;
                }
            }
        }
        std.debug.print("C++ 的轮廓（{d} 个点）在 Zig 里没找到\n", .{cp.len});
        return error.TestExpectedEqual;
    }
}

fn freeCppPolys(p: [][][2]f64) void {
    for (p) |x| gpa.free(x);
    gpa.free(p);
}

test "对照：截面、投影、射线" {
    var s = try Pair.sphere(1, 24);
    defer s.deinit();
    var c = try Pair.cube(.{ 1, 1, 1 }, true);
    defer c.deinit();
    var hole = try Pair.cylinder(3, 0.25, -1, 16, true);
    defer hole.deinit();
    var shape = try c.boolean(&hole, .subtract);
    defer shape.deinit();
    var rot = try shape.transform(.{ 1, 0, 0, 0, 0.8, 0.6, 0, -0.6, 0.8, 0, 0, 0 });
    defer rot.deinit();
    for ([_]*const Pair{ &s, &shape, &rot }) |p| {
        for ([_]f64{ -0.3, 0, 0.1, 0.45 }) |hgt| {
            const cs = try p.c.slice(gpa, hgt);
            defer freeCppPolys(cs);
            const zs = try p.z.slice(hgt);
            defer mf.freePolygons(gpa, zs);
            try expectSamePolygons(cs, zs, 1e-12);
        }
        const cp = try p.c.project(gpa);
        defer freeCppPolys(cp);
        const zp = try p.z.project();
        defer mf.freePolygons(gpa, zp);
        try expectSamePolygons(cp, zp, 0);
        const rays = [_][2][3]f64{ .{ .{ -2, 0.1, 0.05 }, .{ 2, 0.1, 0.05 } }, .{ .{ 0.3, -0.2, -3 }, .{ 0.3, -0.2, 3 } }, .{ .{ -1, -1, -1 }, .{ 1, 1, 1 } } };
        for (rays) |ray| {
            const ch = try p.c.rayCast(gpa, ray[0], ray[1]);
            defer gpa.free(ch);
            const zh = try p.z.rayCast(ray[0], ray[1]);
            defer gpa.free(zh);
            try testing.expectEqual(ch.len, zh.len);
            for (ch, zh) |a, b| {
                try testing.expectEqual(@as(usize, @intFromFloat(a[0])), b.face_id);
                try testing.expectApproxEqAbs(a[1], b.distance, 1e-15);
                const bp: [3]f64 = b.position;
                for (0..3) |k| try testing.expectApproxEqAbs(a[2 + k], bp[k], 1e-15);
            }
        }
    }
}

test "对照：顺着硬边拆开的顶点法线" {
    var s = try Pair.sphere(1, 24);
    defer s.deinit();
    var c = try Pair.cube(.{ 1, 1, 1 }, true);
    defer c.deinit();
    var cyl = try Pair.cylinder(2, 0.4, -1, 20, true);
    defer cyl.deinit();
    var d = try c.boolean(&cyl, .subtract);
    defer d.deinit();
    var pc = try propCube();
    defer pc.deinit();
    for ([_]*const Pair{ &s, &c, &d, &pc }) |p| {
        for ([_]f64{ 0, 30, 60 }) |angle| {
            var n: Pair = .{ .c = p.c.calculateNormals(0, angle), .z = try p.z.calculateNormals(0, angle) };
            defer n.deinit();
            try expectSameMeshGL(&n, 1e-12);
            // 法线跟着变换和布尔走
            var t = try n.transform(.{ 0.8, 0.6, 0, -0.6, 0.8, 0, 0, 0, 1, 0.1, 0, 0 });
            defer t.deinit();
            try expectSameMeshGL(&t, 1e-12);
            var b = try t.boolean(&s, .subtract);
            defer b.deinit();
            try expectSameMeshGL(&b, 1e-12);
        }
    }
    // 旧约定：法线不在标准位置
    var n2: Pair = .{ .c = d.c.calculateNormals(2, 45), .z = try d.z.calculateNormals(2, 45) };
    defer n2.deinit();
    try expectSameMeshGL(&n2, 1e-12);
}

test "对照：凸包" {
    var s = try Pair.sphere(1, 32);
    defer s.deinit();
    var sh: Pair = .{ .c = s.c.hull(), .z = try s.z.hull() };
    defer sh.deinit();
    try sh.expect(1e-12);
    // 伪随机点云、有共面点的立方体网格、平面点集
    var prng = std.Random.DefaultPrng.init(42);
    const rnd = prng.random();
    var cloud: [500][3]f64 = undefined;
    for (&cloud) |*p| p.* = .{ rnd.float(f64) * 2 - 1, rnd.float(f64) * 2 - 1, rnd.float(f64) * 2 - 1 };
    var grid: [125][3]f64 = undefined;
    for (&grid, 0..) |*p, i| p.* = .{ @floatFromInt(i % 5), @floatFromInt((i / 5) % 5), @floatFromInt(i / 25) };
    var flat: [20][3]f64 = undefined;
    for (&flat, 0..) |*p, i| p.* = .{ @cos(@as(f64, @floatFromInt(i))), @sin(@as(f64, @floatFromInt(i))), 0.5 };
    for ([_][]const [3]f64{ &cloud, &grid, &flat }) |pts| {
        const zp = try gpa.alloc(mf.linalg.Vec3, pts.len);
        defer gpa.free(zp);
        for (zp, pts) |*z, p| z.* = p;
        var h: Pair = .{ .c = cpp.Manifold.hullPoints(pts), .z = try mf.Manifold.hullPoints(gpa, zp) };
        defer h.deinit();
        try h.expect(1e-12);
    }
}

// 回归测试的快照：regression.zig 里的用例在这里两边各做一遍、确认一致，打印 C++ 版的数值（Zig 源码格式）。
// 删对照层之前跑一次：`zig build test-manifold-oracle -Dtest-filter=快照`
test "对照：回归测试的快照" {
    var results: [16]Pair = undefined;
    var n: usize = 0;
    defer for (results[0..n]) |*r| r.deinit();
    var cube = try Pair.cube(.{ 1, 1, 1 }, true);
    defer cube.deinit();
    var ball = try Pair.sphere(0.6, 32);
    defer ball.deinit();
    var s1 = try Pair.sphere(1, 48);
    defer s1.deinit();
    var s2 = try s1.translate(.{ 0.5, 0.3, 0.2 });
    defer s2.deinit();
    var cyl0 = try Pair.cylinder(3, 0.4, -1, 24, true);
    defer cyl0.deinit();
    var cyl = try cyl0.transform(.{ 1, 0, 0, 0, 0.8, 0.6, 0, -0.6, 0.8, 0.1, 0, 0 });
    defer cyl.deinit();
    // 1–3：三种布尔
    results[n] = try cube.boolean(&ball, .subtract);
    n += 1;
    results[n] = try s1.boolean(&s2, .add);
    n += 1;
    results[n] = try cube.boolean(&cyl, .intersect);
    n += 1;
    // 4：板子挖 9 个孔
    var slab = try Pair.cube(.{ 3, 3, 0.5 }, false);
    defer slab.deinit();
    var hole0 = try Pair.cylinder(2, 0.3, -1, 16, true);
    defer hole0.deinit();
    var holes: [9]Pair = undefined;
    for (&holes, 0..) |*h, i| h.* = try hole0.translate(.{ 0.5 + @as(f64, @floatFromInt(i % 3)), 0.5 + @as(f64, @floatFromInt(i / 3)), 0.25 });
    defer for (&holes) |*h| h.deinit();
    {
        var cl: [10]*const cpp.Manifold = undefined;
        var zl: [10]*const mf.Manifold = undefined;
        cl[0] = slab.c;
        zl[0] = &slab.z;
        for (&holes, 1..) |*h, i| {
            cl[i] = h.c;
            zl[i] = &h.z;
        }
        results[n] = .{ .c = cpp.Manifold.batchBoolean(&cl, .subtract), .z = try mf.Manifold.batchBoolean(gpa, &zl, .subtract) };
        n += 1;
    }
    // 5：20 个球的并
    {
        var balls: [20]Pair = undefined;
        var prng = std.Random.DefaultPrng.init(3);
        const rnd = prng.random();
        var small = try Pair.sphere(0.5, 16);
        defer small.deinit();
        for (&balls) |*b| b.* = try small.translate(.{ rnd.float(f64) * 3, rnd.float(f64) * 3, rnd.float(f64) * 3 });
        defer for (&balls) |*b| b.deinit();
        var cl: [20]*const cpp.Manifold = undefined;
        var zl: [20]*const mf.Manifold = undefined;
        for (&balls, 0..) |*b, i| {
            cl[i] = b.c;
            zl[i] = &b.z;
        }
        results[n] = .{ .c = cpp.Manifold.batchBoolean(&cl, .add), .z = try mf.Manifold.batchBoolean(gpa, &zl, .add) };
        n += 1;
    }
    // 6：球的凸包；7：平面切球的一半
    results[n] = .{ .c = s1.c.hull(), .z = try s1.z.hull() };
    n += 1;
    results[n] = .{ .c = s1.c.trimByPlane(.{ 1, 1, 0.5 }, 0.3), .z = try s1.z.trimByPlane(.{ 1, 1, 0.5 }, 0.3) };
    n += 1;
    // 8：扭转拉伸的 L 形减立方体
    {
        const l_shape = [_][2]f64{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
        const zp = try toVec2(&.{&l_shape});
        defer freeVec2(zp);
        var ex: Pair = .{ .c = try cpp.Manifold.extrude(gpa, &.{&l_shape}, 2, 4, 60, .{ 0.8, 0.8 }), .z = try mf.Manifold.extrude(gpa, zp, 2, 4, 60, .{ 0.8, 0.8 }) };
        defer ex.deinit();
        results[n] = try ex.boolean(&cube, .subtract);
        n += 1;
    }
    // 9：圆环交立方体
    {
        const rect = [_][2]f64{ .{ 1, -0.4 }, .{ 1.8, -0.4 }, .{ 1.8, 0.4 }, .{ 1, 0.4 } };
        const zp = try toVec2(&.{&rect});
        defer freeVec2(zp);
        var torus: Pair = .{ .c = try cpp.Manifold.revolve(gpa, &.{&rect}, 32, 360), .z = try mf.Manifold.revolve(gpa, zp, 32, 360) };
        defer torus.deinit();
        var big = try Pair.cube(.{ 3, 3, 3 }, false);
        defer big.deinit();
        results[n] = try torus.boolean(&big, .intersect);
        n += 1;
    }
    // 10：按长度细分再简化；11：带孔立方体的法线
    {
        var r: Pair = .{ .c = results[2].c.refineToLength(0.2), .z = try results[2].z.refineToLength(0.2) };
        defer r.deinit();
        results[n] = .{ .c = r.c.simplify(0.001), .z = try r.z.simplify(0.001) };
        n += 1;
    }
    results[n] = .{ .c = results[0].c.calculateNormals(0, 30), .z = try results[0].z.calculateNormals(0, 30) };
    n += 1;

    std.debug.print("\n// 由 compare.zig 的「回归测试的快照」生成（C++ 版 Manifold v3.5.2 的结果）\n", .{});
    for (results[0..n], 1..) |*r, i| {
        try r.expect(1e-12);
        const s: [5]u32 = blk: {
            var x: [5]u32 = undefined;
            @import("manifold.zig").mfMeshglSizes(r.c, &x);
            break :blk x;
        };
        std.debug.print(".{{ .vert = {d}, .tri = {d}, .genus = {d}, .prop_vert = {d}, .volume = {e}, .area = {e} }}, // {d}\n", .{ r.c.numVert(), r.c.numTri(), r.c.genus(), s[1], r.c.volume(), r.c.surfaceArea(), i });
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
