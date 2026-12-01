//! 对外的网格类型（上游 Manifold）：拥有一个算好的半边网格，构造、变换、布尔运算都返回新的 Manifold（调用方 deinit）。
//! 移植自 Manifold v3.5.2 include/manifold/manifold.h、src/manifold.cpp、csg_tree.cpp（变换部分）（Apache-2.0）。
//!
//! 和上游不同（自己定的，见 docs/design/manifold.md）：不是惰性的 CSG 树，每个操作立刻算出结果
//! （连续的变换上游会先合并矩阵再变换一次，这里每次都变换；多个物体的并用 batchBoolean 显式合并）。
const std = @import("std");
const la = @import("linalg.zig");
const impl_mod = @import("impl.zig");
const mesh_gl = @import("mesh_gl.zig");
const constructors = @import("constructors.zig");
const csg = @import("csg.zig");
const trig = @import("trig.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Vec3 = la.Vec3;
const Mat3x4 = la.Mat3x4;

pub const Error = impl_mod.Error;
/// 布尔运算：并、差、交
pub const OpType = @import("boolean3.zig").OpType;

pub const Manifold = struct {
    impl: Impl,

    pub fn deinit(m: *Manifold) void {
        m.impl.deinit();
    }

    pub fn clone(m: *const Manifold) Allocator.Error!Manifold {
        return .{ .impl = try m.impl.clone() };
    }

    /// 空网格
    pub fn empty(gpa: Allocator) Manifold {
        return .{ .impl = .init(gpa) };
    }

    // ─── 构造（constructors.zig） ───
    pub const tetrahedron = constructors.tetrahedron;
    pub const cube = constructors.cube;
    pub const cylinder = constructors.cylinder;
    pub const sphere = constructors.sphere;
    pub const extrude = constructors.extrude;
    pub const revolve = constructors.revolve;

    /// 从 MeshGL 建（检查输入，输入有问题时 status 说明原因）
    pub fn fromMeshGL(gpa: Allocator, comptime F: type, mesh: mesh_gl.MeshGLP(F)) Allocator.Error!Manifold {
        return .{ .impl = try mesh_gl.fromMeshGL(gpa, F, mesh) };
    }

    /// 导出成 MeshGL（调用方 deinit）；normal_idx ≥ 0 时把那几个属性当法线更新
    pub fn meshGL(m: *const Manifold, comptime F: type, normal_idx: i32) Allocator.Error!mesh_gl.MeshGLP(F) {
        return mesh_gl.toMeshGL(m.impl.gpa, &m.impl, F, normal_idx);
    }

    // ─── 查询 ───
    pub fn status(m: *const Manifold) Error {
        return m.impl.status;
    }
    pub fn isEmpty(m: *const Manifold) bool {
        return m.impl.isEmpty();
    }
    pub fn numVert(m: *const Manifold) usize {
        return m.impl.numVert();
    }
    pub fn numEdge(m: *const Manifold) usize {
        return m.impl.numEdge();
    }
    pub fn numTri(m: *const Manifold) usize {
        return m.impl.numTri();
    }
    pub fn numProp(m: *const Manifold) usize {
        return m.impl.num_prop;
    }
    pub fn numPropVert(m: *const Manifold) usize {
        return m.impl.numPropVert();
    }
    pub fn genus(m: *const Manifold) i32 {
        return m.impl.genus();
    }
    pub fn volume(m: *const Manifold) f64 {
        return m.impl.getProperty(.volume);
    }
    pub fn surfaceArea(m: *const Manifold) f64 {
        return m.impl.getProperty(.surface_area);
    }
    pub fn boundingBox(m: *const Manifold) la.Box {
        return m.impl.bbox;
    }
    pub fn epsilon(m: *const Manifold) f64 {
        return m.impl.epsilon;
    }
    pub fn tolerance(m: *const Manifold) f64 {
        return m.impl.tolerance;
    }
    /// 是原始网格时它的网格编号，否则 -1
    pub fn originalId(m: *const Manifold) i32 {
        return m.impl.mesh_relation.original_id;
    }

    // ─── 布尔 ───

    /// a op b（并时包围盒不重叠就直接合成）
    pub fn boolean(a: *const Manifold, b: *const Manifold, op: OpType) Allocator.Error!Manifold {
        return .{ .impl = try csg.batchBoolean(a.impl.gpa, &.{ &a.impl, &b.impl }, op) };
    }

    /// 一组网格做同一种布尔；差是第一个减去其余的。不相交的直接合成，相交的两两做
    pub fn batchBoolean(gpa: Allocator, manifolds: []const *const Manifold, op: OpType) Allocator.Error!Manifold {
        const impls = try gpa.alloc(*const Impl, manifolds.len);
        defer gpa.free(impls);
        for (impls, manifolds) |*p, m| p.* = &m.impl;
        return .{ .impl = try csg.batchBoolean(gpa, impls, op) };
    }

    // ─── 变换 ───

    /// 仿射变换（3×4，列主序：三列线性部分 + 平移）
    pub fn transform(m: *const Manifold, t: Mat3x4) Allocator.Error!Manifold {
        return .{ .impl = try m.impl.transform(t) };
    }

    pub fn translate(m: *const Manifold, v: Vec3) Allocator.Error!Manifold {
        var t: Mat3x4 = .identity;
        t.cols[3] += v;
        return m.transform(t);
    }

    pub fn scale(m: *const Manifold, v: Vec3) Allocator.Error!Manifold {
        return m.transform(.{ .cols = .{ .{ v[0], 0, 0 }, .{ 0, v[1], 0 }, .{ 0, 0, v[2] }, .{ 0, 0, 0 } } });
    }

    /// 欧拉角旋转（角度制，90° 的倍数精确）：在世界坐标里依次绕 x、y、z 轴转
    pub fn rotate(m: *const Manifold, x_degrees: f64, y_degrees: f64, z_degrees: f64) Allocator.Error!Manifold {
        return m.transform(rotation(x_degrees, y_degrees, z_degrees));
    }

    /// 关于过原点、法线为 normal 的平面镜像；normal 长度为 0 时返回空网格
    pub fn mirror(m: *const Manifold, normal: Vec3) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        if (la.length(normal) == 0) return empty(m.impl.gpa);
        const n = la.normalize(normal);
        var t: Mat3x4 = .identity;
        inline for (0..3) |j| t.cols[j] = t.cols[j] - la.splat(2.0) * (n * la.splat(n[j]));
        return m.transform(t);
    }

    /// 去掉和祖先网格的关系，成为新的原始网格（上游 AsOriginal）
    pub fn asOriginal(m: *const Manifold) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        var out = try m.impl.clone();
        errdefer out.deinit();
        try out.initializeOriginal();
        try out.setNormalsAndCoplanar();
        return .{ .impl = out };
    }

    fn propagateStatus(m: *const Manifold) Manifold {
        var out: Impl = .init(m.impl.gpa);
        out.makeEmpty(m.impl.status);
        return .{ .impl = out };
    }
};

/// 绕 x、y、z 轴依次旋转的矩阵（上游 CsgNode::Rotate：rZ · rY · rX）
pub fn rotation(x_degrees: f64, y_degrees: f64, z_degrees: f64) Mat3x4 {
    const cx = trig.cosd(x_degrees);
    const sx = trig.sind(x_degrees);
    const cy = trig.cosd(y_degrees);
    const sy = trig.sind(y_degrees);
    const cz = trig.cosd(z_degrees);
    const sz = trig.sind(z_degrees);
    const rx: la.Mat3 = .{ .cols = .{ .{ 1, 0, 0 }, .{ 0, cx, sx }, .{ 0, -sx, cx } } };
    const ry: la.Mat3 = .{ .cols = .{ .{ cy, 0, -sy }, .{ 0, 1, 0 }, .{ sy, 0, cy } } };
    const rz: la.Mat3 = .{ .cols = .{ .{ cz, sz, 0 }, .{ -sz, cz, 0 }, .{ 0, 0, 1 } } };
    const r = rz.mul(ry).mul(rx);
    return .{ .cols = .{ r.cols[0], r.cols[1], r.cols[2], la.splat(0) } };
}

const testing = std.testing;

test "Manifold：变换、镜像、旋转 90° 精确" {
    const gpa = testing.allocator;
    var c = try Manifold.cube(gpa, .{ 1, 2, 3 }, false);
    defer c.deinit();
    var r = try c.rotate(0, 0, 90);
    defer r.deinit();
    // 绕 z 转 90°：x ∈ [-2, 0]，y ∈ [0, 1]，精确
    try testing.expectEqual(Vec3{ -2, 0, 0 }, r.boundingBox().min);
    try testing.expectEqual(Vec3{ 0, 1, 3 }, r.boundingBox().max);
    var mir = try c.mirror(.{ 1, 0, 0 });
    defer mir.deinit();
    try testing.expectApproxEqAbs(@as(f64, 6), mir.volume(), 1e-12);
    try testing.expect(mir.impl.isManifold());
    var s = try c.scale(.{ 2, 2, 2 });
    defer s.deinit();
    try testing.expectApproxEqAbs(@as(f64, 48), s.volume(), 1e-12);
    try testing.expectEqual(@as(i32, -1), s.originalId());
    var o = try s.asOriginal();
    defer o.deinit();
    try testing.expect(o.originalId() > 0);
}

test "Manifold：布尔（并、差、交、不相交的合成、批量）" {
    const gpa = testing.allocator;
    var a = try Manifold.cube(gpa, .{ 1, 1, 1 }, true);
    defer a.deinit();
    var b0 = try Manifold.cube(gpa, .{ 1, 1, 1 }, true);
    defer b0.deinit();
    var b = try b0.translate(.{ 0.5, 0.5, 0.5 });
    defer b.deinit();
    var u = try a.boolean(&b, .add);
    defer u.deinit();
    try testing.expectEqual(Error.no_error, u.status());
    try testing.expect(u.impl.isManifold());
    try testing.expectApproxEqAbs(@as(f64, 2 - 0.125), u.volume(), 1e-12);
    var d = try a.boolean(&b, .subtract);
    defer d.deinit();
    try testing.expectApproxEqAbs(@as(f64, 1 - 0.125), d.volume(), 1e-12);
    try testing.expect(d.impl.isManifold());
    var x = try a.boolean(&b, .intersect);
    defer x.deinit();
    try testing.expectApproxEqAbs(@as(f64, 0.125), x.volume(), 1e-12);
    try testing.expectEqual(@as(usize, 8), x.numVert());
    // 不相交：合成
    var far = try b0.translate(.{ 5, 0, 0 });
    defer far.deinit();
    var two = try a.boolean(&far, .add);
    defer two.deinit();
    try testing.expectEqual(@as(usize, 16), two.numVert());
    try testing.expectApproxEqAbs(@as(f64, 2), two.volume(), 1e-12);
    // 批量：三个重叠的立方体并起来
    var c = try b0.translate(.{ 0.25, -0.25, 0 });
    defer c.deinit();
    var all = try Manifold.batchBoolean(gpa, &.{ &a, &b, &c, &far }, .add);
    defer all.deinit();
    try testing.expect(all.impl.isManifold());
    // 两块（far 不相交）：χ = 4，亏格 = 1 - 4 / 2 = -1
    try testing.expectEqual(@as(i32, -1), all.genus());
}
