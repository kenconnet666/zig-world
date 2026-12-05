//! 对外的网格类型（上游 Manifold）：拥有一个算好的半边网格，构造、变换、布尔运算都返回新的 Manifold（调用方 deinit）。
//! 移植自 Manifold v3.5.2 include/manifold/manifold.h、src/manifold.cpp、csg_tree.cpp（变换部分）（Apache-2.0）。
//!
//! 和上游不同（自己定的，见 docs/design/physics/csg.md）：不是惰性的 CSG 树，每个操作立刻算出结果
//! （连续的变换上游会先合并矩阵再变换一次，这里每次都变换；多个物体的并用 batchBoolean 显式合并）。
const std = @import("std");
const math = @import("core").math;
const common = @import("common.zig");
const impl_mod = @import("mesh/impl.zig");
const mesh_gl = @import("mesh/mesh_gl.zig");
const constructors = @import("mesh/constructors.zig");
const csg = @import("boolean/csg.zig");
const boolean3 = @import("boolean/boolean3.zig");
const face_op = @import("mesh/face_op.zig");
const subdivision = @import("mesh/subdivision.zig");
const quickhull = @import("../geometry/quickhull.zig");
const properties = @import("mesh/properties.zig");
const trig = math.trig;
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Vec3 = math.Vec3d;
const Mat3x4 = math.Mat3x4d;

pub const Error = impl_mod.Error;
/// 布尔运算：并、差、交
pub const OpType = @import("boolean/boolean3.zig").OpType;
pub const RayHit = @import("boolean/boolean3.zig").RayHit;
/// 多边形结果（切片、投影），用 freePolygons 释放
pub const OwnedPolygons = face_op.OwnedPolygons;
pub const freePolygons = face_op.freePolygons;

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

    /// 从三角网格建（core.math.TriMesh，物理里统一的网格类型）：顶点就是位置，没有别的属性；标记不用。
    /// 三角形要拼成封闭的流形（同一位置只一个顶点），否则 status 说明原因
    pub fn fromTriMesh(gpa: Allocator, mesh: math.TriMesh) Allocator.Error!Manifold {
        return fromMeshGL(gpa, f64, .{ .num_prop = 3, .vert_properties = mesh.flatVertices(), .tri_verts = mesh.flatIndices() });
    }

    /// 导出成三角网格（调用方拥有，用 `TriMesh.free` 释放）：每个位置一个顶点（属性不拆顶点），
    /// 标记是每个三角形来自哪个原始网格（`originalId`，没有时是 maxInt(u32)）：布尔运算后分得清各部分来自哪个输入
    pub fn toTriMesh(m: *const Manifold, gpa: Allocator) Allocator.Error!math.TriMesh {
        const impl = &m.impl;
        const verts = try gpa.alloc([3]f64, impl.vert_pos.items.len);
        errdefer gpa.free(verts);
        for (verts, impl.vert_pos.items) |*o, p| o.* = p;
        const n = impl.numTri();
        const tris = try gpa.alloc([3]u32, n);
        errdefer gpa.free(tris);
        const tags = try gpa.alloc(u32, n);
        const refs = impl.mesh_relation.tri_ref.items;
        for (tris, tags, 0..) |*tri, *tag, t| {
            inline for (0..3) |i| tri[i] = @intCast(impl.halfedge.startOf(@intCast(3 * t + i)));
            const id = if (t < refs.len) refs[t].original_id else -1;
            tag.* = if (id < 0) std.math.maxInt(u32) else @intCast(id);
        }
        return .{ .vertices = verts, .triangles = tris, .tags = tags };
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
    pub fn boundingBox(m: *const Manifold) math.Aabbd {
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

    /// 用 cutter 把它切成两半：交和差（比分别算快，相交只算一次；上游 Split）
    pub fn split(m: *const Manifold, cutter: *const Manifold) Allocator.Error![2]Manifold {
        var b: boolean3.Boolean3 = try .init(m.impl.gpa, &m.impl, &cutter.impl, .subtract);
        defer b.deinit();
        var inside = try b.result(.intersect);
        errdefer inside.deinit();
        const outside = try b.result(.subtract);
        return .{ .{ .impl = inside }, .{ .impl = outside } };
    }

    /// 用平面切成两半：第一个在法线指向的一侧；平面沿法线离原点 origin_offset（上游 SplitByPlane）
    pub fn splitByPlane(m: *const Manifold, normal: Vec3, origin_offset: f64) Allocator.Error![2]Manifold {
        const gpa = m.impl.gpa;
        if (m.impl.status != .no_error) return .{ m.propagateStatus(), m.propagateStatus() };
        if (m.isEmpty()) return .{ empty(gpa), empty(gpa) };
        var cutter = try halfspace(gpa, m.impl.bbox, normal, origin_offset);
        defer cutter.deinit();
        return m.split(&cutter);
    }

    /// 只留平面法线指向的一侧（上游 TrimByPlane）
    pub fn trimByPlane(m: *const Manifold, normal: Vec3, origin_offset: f64) Allocator.Error!Manifold {
        var cutter = try halfspace(m.impl.gpa, m.impl.bbox, normal, origin_offset);
        defer cutter.deinit();
        return m.boolean(&cutter, .intersect);
    }

    // ─── 简化、变形、属性、细分 ───

    /// 按 tolerance 简化（结果的顶点是原来的子集、表面移动不超过 tolerance），容差值本身不变；
    /// tolerance 为 0 或比现在小时用现在的（上游 Simplify）
    pub fn simplify(m: *const Manifold, tolerance_in: f64) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        var out = try m.impl.clone();
        errdefer out.deinit();
        const old = out.tolerance;
        const tol = if (tolerance_in == 0) old else tolerance_in;
        if (tol > old) {
            out.tolerance = tol;
            try out.setNormalsAndCoplanar();
        }
        try out.simplifyTopology(0);
        try out.sortGeometry();
        out.tolerance = old;
        return .{ .impl = out };
    }

    /// 换容差；变大时顺便简化，变小时不小于 epsilon（上游 SetTolerance）
    pub fn setTolerance(m: *const Manifold, tol: f64) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        var out = try m.impl.clone();
        errdefer out.deinit();
        if (tol > out.tolerance) {
            out.tolerance = tol;
            try out.setNormalsAndCoplanar();
            try out.simplifyTopology(0);
            try out.sortGeometry();
        } else {
            out.tolerance = @max(out.epsilon, tol);
        }
        return .{ .impl = out };
    }

    /// 按回调移动每个顶点（不改拓扑，变形后自相交不查；上游 Warp）。f(ctx, &位置)
    pub fn warp(m: *const Manifold, ctx: anytype, comptime f: fn (@TypeOf(ctx), *Vec3) void) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        var out = try m.impl.clone();
        errdefer out.deinit();
        for (out.vert_pos.items) |*v| f(ctx, v);
        out.calculateBBox();
        if (!out.isFinite()) {
            out.makeEmpty(.non_finite_vertex);
            return .{ .impl = out };
        }
        out.setEpsilon(-1, false);
        try out.sortGeometry();
        try out.setNormalsAndCoplanar();
        out.mesh_relation.original_id = -1;
        return .{ .impl = out };
    }

    /// 换一套顶点属性（num_prop 个）：f(ctx, 新属性, 位置, 旧属性)；没有回调（f 是 null）时全是 0（上游 SetProperties）
    pub fn setProperties(m: *const Manifold, num_prop: usize, ctx: anytype, comptime f: ?fn (@TypeOf(ctx), []f64, Vec3, []const f64) void) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        const gpa = m.impl.gpa;
        var out = try m.impl.clone();
        errdefer out.deinit();
        const old_num = m.impl.num_prop;
        const old = m.impl.properties.items;
        out.properties.clearRetainingCapacity();
        if (num_prop > 0) {
            try out.properties.resize(gpa, num_prop * m.impl.numPropVert());
            @memset(out.properties.items, 0);
            if (f) |func| {
                for (0..out.numTri()) |t| {
                    for (0..3) |i| {
                        const e: i32 = @intCast(3 * t + i);
                        const pv: usize = @intCast(out.halfedge.prop(e));
                        func(ctx, out.properties.items[num_prop * pv ..][0..num_prop], out.vert_pos.items[@intCast(out.halfedge.startOf(e))], old[old_num * pv ..][0..old_num]);
                    }
                }
            }
        }
        out.num_prop = num_prop;
        return .{ .impl = out };
    }

    /// 算顶点法线写进属性 normal_idx..normal_idx+2（上游 CalculateNormals）：折角大于 min_sharp_angle（度）的边两侧法线不共用。
    /// normal_idx = 0 是标准位置：记下「带法线」，之后的变换和布尔会跟着更新法线，导出的分段标志位 1 也会标上
    pub fn calculateNormals(m: *const Manifold, normal_idx: usize, min_sharp_angle: f64) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        var out = try m.impl.clone();
        errdefer out.deinit();
        try properties.setNormals(&out, normal_idx, min_sharp_angle);
        if (normal_idx == 0) {
            for (out.mesh_relation.mesh_id_transform.rels.items) |*r| r.has_normals = true;
        }
        return .{ .impl = out };
    }

    /// 每条边切成 n 段（没有切线时新点都在原来的三角形上；上游 Refine）
    pub fn refine(m: *const Manifold, n: i32) Allocator.Error!Manifold {
        return m.refineBy(n - 1, struct {
            fn f(added: i32, _: Vec3) i32 {
                return added;
            }
        }.f, n > 1);
    }

    /// 每条边切成大约 length 长的段（上游 RefineToLength）
    pub fn refineToLength(m: *const Manifold, length: f64) Allocator.Error!Manifold {
        return m.refineBy(@abs(length), struct {
            fn f(len: f64, edge: Vec3) i32 {
                return @intFromFloat(math.length(edge) / len);
            }
        }.f, true);
    }

    fn refineBy(m: *const Manifold, ctx: anytype, comptime divisions: fn (@TypeOf(ctx), Vec3) i32, run: bool) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        var out = try m.impl.clone();
        errdefer out.deinit();
        if (!run or out.isEmpty()) return .{ .impl = out };
        const bary = try subdivision.subdivide(&out, ctx, divisions, false);
        defer out.gpa.free(bary);
        if (bary.len == 0) return .{ .impl = out };
        try out.calculateVertNormals();
        try out.sortGeometry();
        out.mesh_relation.original_id = -1;
        return .{ .impl = out };
    }

    /// 拆成拓扑上不连通的几块（上游 Decompose），调用方 deinit 每一块并释放切片
    pub fn decompose(m: *const Manifold) Allocator.Error![]Manifold {
        const gpa = m.impl.gpa;
        if (m.impl.status != .no_error) {
            const out = try gpa.alloc(Manifold, 1);
            out[0] = m.propagateStatus();
            return out;
        }
        const n_vert = m.numVert();
        const uf: impl_mod.DisjointSets = try .init(gpa, n_vert);
        defer uf.deinit(gpa);
        const h = &m.impl.halfedge;
        for (0..h.size()) |e| {
            if (h.isForward(@intCast(e))) uf.unite(h.startOf(@intCast(e)), h.endOf(@intCast(e)));
        }
        // 分量按第一个顶点出现的顺序编号
        const label = try gpa.alloc(i32, n_vert);
        defer gpa.free(label);
        const root_label = try gpa.alloc(i32, n_vert);
        defer gpa.free(root_label);
        @memset(root_label, -1);
        var n_comp: i32 = 0;
        for (label, 0..) |*l, v| {
            const r: usize = @intCast(uf.find(@intCast(v)));
            if (root_label[r] < 0) {
                root_label[r] = n_comp;
                n_comp += 1;
            }
            l.* = root_label[r];
        }
        var out: std.ArrayList(Manifold) = .empty;
        errdefer {
            for (out.items) |*o| o.deinit();
            out.deinit(gpa);
        }
        if (n_comp == 1) {
            try out.append(gpa, try m.clone());
            return out.toOwnedSlice(gpa);
        }
        var vert_new2old: std.ArrayList(i32) = .empty;
        defer vert_new2old.deinit(gpa);
        var face_new2old: std.ArrayList(i32) = .empty;
        defer face_new2old.deinit(gpa);
        for (0..@intCast(n_comp)) |ci| {
            const c: i32 = @intCast(ci);
            vert_new2old.clearRetainingCapacity();
            for (label, 0..) |l, v| {
                if (l == c) try vert_new2old.append(gpa, @intCast(v));
            }
            face_new2old.clearRetainingCapacity();
            for (0..m.numTri()) |t| {
                if (label[@intCast(h.startOf(@intCast(3 * t)))] == c) try face_new2old.append(gpa, @intCast(t));
            }
            if (face_new2old.items.len == 0) continue;
            var part: Impl = .init(gpa);
            errdefer part.deinit();
            // 继承原来的精度
            part.epsilon = m.impl.epsilon;
            part.tolerance = m.impl.tolerance;
            try part.vert_pos.ensureTotalCapacity(gpa, vert_new2old.items.len);
            try part.vert_normal.ensureTotalCapacity(gpa, vert_new2old.items.len);
            for (vert_new2old.items) |v| {
                part.vert_pos.appendAssumeCapacity(m.impl.vert_pos.items[@intCast(v)]);
                part.vert_normal.appendAssumeCapacity(m.impl.vert_normal.items[@intCast(v)]);
            }
            try part.gatherFacesFrom(&m.impl, face_new2old.items);
            try part.reindexVerts(vert_new2old.items, n_vert);
            part.calculateBBox();
            try part.sortGeometry();
            try out.append(gpa, .{ .impl = part });
        }
        return out.toOwnedSlice(gpa);
    }

    // ─── 凸包 ───

    /// 点集的凸包（少于 4 个点或都在一个平面上时是退化的；上游 Hull(pts)）
    pub fn hullPoints(gpa: Allocator, points: []const Vec3) Allocator.Error!Manifold {
        return .{ .impl = try quickhull.hull(gpa, points) };
    }

    /// 自己的凸包
    pub fn hull(m: *const Manifold) Allocator.Error!Manifold {
        if (m.impl.status != .no_error) return m.propagateStatus();
        return hullPoints(m.impl.gpa, m.impl.vert_pos.items);
    }

    /// 一组网格合起来的凸包
    pub fn hullOf(gpa: Allocator, manifolds: []const *const Manifold) Allocator.Error!Manifold {
        var pts: std.ArrayList(Vec3) = .empty;
        defer pts.deinit(gpa);
        for (manifolds) |m| {
            if (m.impl.status != .no_error) return m.propagateStatus();
            try pts.appendSlice(gpa, m.impl.vert_pos.items);
        }
        return hullPoints(gpa, pts.items);
    }

    // ─── 二维和射线 ───

    /// 高度 height 处和 xy 平面平行的截面（上游 Slice）
    pub fn slice(m: *const Manifold, height: f64) Allocator.Error!OwnedPolygons {
        return face_op.slice(&m.impl, height);
    }

    /// 沿 z 投影的轮廓（常常自相交，要再正填充；上游 Project）
    pub fn project(m: *const Manifold) Allocator.Error!OwnedPolygons {
        return face_op.project(&m.impl);
    }

    /// 射线段 origin → endpoint 和网格的交点，按距离排好（调用方释放）
    pub fn rayCast(m: *const Manifold, origin: Vec3, endpoint: Vec3) Allocator.Error![]RayHit {
        return boolean3.rayCast(m.impl.gpa, &m.impl, origin, endpoint);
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
        if (math.length(normal) == 0) return empty(m.impl.gpa);
        const n = math.normalizeRaw(normal);
        var t: Mat3x4 = .identity;
        inline for (0..3) |j| t.cols[j] = t.cols[j] - math.splat(math.Vec3d, 2.0) * (n * math.splat(math.Vec3d, n[j]));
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

/// 半空间（一个足够大的立方体）：法线指向的一侧（上游 Halfspace）。上游的变换是惰性合并的，
/// 这里也先把平移、缩放、平移、旋转乘成一个矩阵再变换一次，结果和上游一致
fn halfspace(gpa: Allocator, bbox: math.Aabbd, normal_in: Vec3, origin_offset: f64) Allocator.Error!Manifold {
    const normal = math.normalizeRaw(normal_in);
    const size = math.length(bbox.center() - normal * math.splat(math.Vec3d, origin_offset)) + 0.5 * math.length(bbox.size());
    var t1: Mat3x4 = .identity;
    t1.cols[3] = .{ 1, 0, 0 };
    const s: Mat3x4 = .{ .cols = .{ .{ size, 0, 0 }, .{ 0, size, 0 }, .{ 0, 0, size }, .{ 0, 0, 0 } } };
    var t2: Mat3x4 = .identity;
    t2.cols[3] = .{ origin_offset, 0, 0 };
    const y_deg = -trig.asin(normal[2]) * 180.0 / std.math.pi;
    const z_deg = trig.atan2(normal[1], normal[0]) * 180.0 / std.math.pi;
    const t = rotation(0, y_deg, z_deg).mul(t2.mul(s.mul(t1)));
    var cube = try Manifold.cube(gpa, .{ 2, 2, 2 }, true);
    defer cube.deinit();
    return cube.transform(t);
}

/// 绕 x、y、z 轴依次旋转的矩阵（上游 CsgNode::Rotate：rZ · rY · rX）
pub fn rotation(x_degrees: f64, y_degrees: f64, z_degrees: f64) Mat3x4 {
    const cx = trig.cosd(x_degrees);
    const sx = trig.sind(x_degrees);
    const cy = trig.cosd(y_degrees);
    const sy = trig.sind(y_degrees);
    const cz = trig.cosd(z_degrees);
    const sz = trig.sind(z_degrees);
    const rx: math.Mat3d = .{ .cols = .{ .{ 1, 0, 0 }, .{ 0, cx, sx }, .{ 0, -sx, cx } } };
    const ry: math.Mat3d = .{ .cols = .{ .{ cy, 0, -sy }, .{ 0, 1, 0 }, .{ sy, 0, cy } } };
    const rz: math.Mat3d = .{ .cols = .{ .{ cz, sz, 0 }, .{ -sz, cz, 0 }, .{ 0, 0, 1 } } };
    const r = rz.mul(ry).mul(rx);
    return .{ .cols = .{ r.cols[0], r.cols[1], r.cols[2], math.splat(math.Vec3d, 0) } };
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

test "Manifold：和三角网格互转（体积不变）、差集的三角形标着来自哪个输入" {
    const gpa = testing.allocator;
    var box = try Manifold.cube(gpa, .{ 2, 2, 2 }, true);
    defer box.deinit();
    const tm = try box.toTriMesh(gpa);
    defer tm.free(gpa);
    try testing.expectEqual(@as(usize, 8), tm.vertices.len);
    try testing.expectEqual(@as(usize, 12), tm.triangles.len);
    var back = try Manifold.fromTriMesh(gpa, tm);
    defer back.deinit();
    try testing.expectEqual(Error.no_error, back.status());
    try testing.expectApproxEqAbs(@as(f64, 8), back.volume(), 1e-12);
    // 两个原始网格做差：结果的三角形标记是两个输入的编号
    var a = try box.asOriginal();
    defer a.deinit();
    var c0 = try Manifold.cube(gpa, .{ 1, 1, 4 }, true);
    defer c0.deinit();
    var c = try c0.asOriginal();
    defer c.deinit();
    var d = try a.boolean(&c, .subtract);
    defer d.deinit();
    const dm = try d.toTriMesh(gpa);
    defer dm.free(gpa);
    var from_a = false;
    var from_c = false;
    for (dm.tags) |t| {
        if (t == @as(u32, @intCast(a.originalId()))) from_a = true;
        if (t == @as(u32, @intCast(c.originalId()))) from_c = true;
    }
    try testing.expect(from_a and from_c);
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
