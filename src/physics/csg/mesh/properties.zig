//! 由几何算出的顶点属性（上游 smoothing.cpp 的 SetNormals）：每个顶点的法线写进属性通道；
//! 折角大于 min_sharp_angle 的边两侧用不同的法线（属性顶点拆开），这样渲染时硬边是硬的、圆滑的地方是平滑的。
//! 移植自 Manifold v3.5.2 src/smoothing.cpp（Apache-2.0）。曲率、凸性、最小间距等检查以后用到时再加。
const std = @import("std");
const math = @import("core").math;
const common = @import("../geometry/common.zig");
const impl_mod = @import("impl.zig");
const trig = @import("../geometry/trig.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Vec3 = math.Vec3d;
const nextHalfedge = impl_mod.nextHalfedge;

/// 比这小的折角（度）算共面：法线点积的浮点噪声能到 1e-6 度
const min_sharp_angle_floor = 1e-4;

/// 两个单位向量的夹角（弧度）
fn angleBetween(a: Vec3, b: Vec3) f64 {
    const d = math.dot(a, b);
    return if (d >= 1) 0 else if (d <= -1) std.math.pi else trig.acos(d);
}

fn degrees(r: f64) f64 {
    return r * 180.0 / std.math.pi;
}

/// 法线写进属性 normal_idx..normal_idx+2（属性个数不够时扩到 normal_idx + 3）。
/// 只有一个法线的顶点用角度加权的伪法线；有两条以上硬边的顶点，硬边之间的每一组面各算一个法线（上游 SetNormals）。
/// normal_idx ≠ 0 时按旧约定存成每个网格实例自己坐标系里的法线
pub fn setNormals(m: *Impl, normal_idx: usize, min_sharp_angle_in: f64) Allocator.Error!void {
    if (m.isEmpty()) return;
    const gpa = m.gpa;
    const min_sharp_angle = @max(min_sharp_angle_in, min_sharp_angle_floor);
    const h = &m.halfedge;
    const fnorm = m.face_normal.items;
    const tri_ref = m.mesh_relation.tri_ref.items;

    // 每个顶点连着几条硬边
    const vert_num_sharp = try gpa.alloc(i32, m.numVert());
    defer gpa.free(vert_num_sharp);
    @memset(vert_num_sharp, 0);
    for (0..h.size()) |e| {
        const edge: i32 = @intCast(e);
        if (!h.isForward(edge)) continue;
        if (degrees(angleBetween(fnorm[e / 3], fnorm[@intCast(@divTrunc(h.pair(edge), 3))])) > min_sharp_angle) {
            vert_num_sharp[@intCast(h.startOf(edge))] += 1;
            vert_num_sharp[@intCast(h.endOf(edge))] += 1;
        }
    }

    const old_num_prop = m.num_prop;
    const num_prop = @max(old_num_prop, normal_idx + 3);
    const num_prop_vert = m.numPropVert();
    var old_props = m.properties;
    defer old_props.deinit(gpa);
    m.properties = .empty;
    try m.properties.resize(gpa, num_prop * num_prop_vert);
    @memset(m.properties.items, 0);
    m.num_prop = num_prop;

    const old_halfedge_prop = try gpa.dupe(i32, h.prop_vert.items);
    defer gpa.free(old_halfedge_prop);
    @memset(h.prop_vert.items, -1);

    const Writer = struct {
        m: *Impl,
        old: []const f64,
        old_num: usize,
        num: usize,
        idx: usize,
        /// 旧属性顶点 src 的属性拷到新属性顶点 dst，法线写进去
        fn write(w: @This(), dst_prop: usize, src_prop: usize, n: Vec3) void {
            const dst = w.m.properties.items[dst_prop * w.num ..][0..w.num];
            @memcpy(dst[0..w.old_num], w.old[src_prop * w.old_num ..][0..w.old_num]);
            dst[w.idx] = n[0];
            dst[w.idx + 1] = n[1];
            dst[w.idx + 2] = n[2];
        }
    };
    const writer: Writer = .{ .m = m, .old = old_props.items, .old_num = old_num_prop, .num = num_prop, .idx = normal_idx };

    var groups: std.ArrayList(usize) = .empty;
    defer groups.deinit(gpa);
    var normals: std.ArrayList(Vec3) = .empty;
    defer normals.deinit(gpa);
    var mesh_ids: std.ArrayList(i32) = .empty;
    defer mesh_ids.deinit(gpa);

    const num_edge: i32 = @intCast(h.size());
    var start_edge: i32 = 0;
    while (start_edge < num_edge) : (start_edge += 1) {
        if (h.prop(start_edge) >= 0) continue;
        const vert = h.startOf(start_edge);

        if (vert_num_sharp[@intCast(vert)] < 2) {
            // 只有一个法线
            const world = m.vert_normal.items[@intCast(vert)];
            const normal = if (normal_idx == 0) world else inverseNormalTransform(m, tri_ref[@intCast(@divTrunc(start_edge, 3))].mesh_id).mulVec(world);
            var last_prop: i32 = -1;
            var current = start_edge;
            while (true) {
                current = nextHalfedge(h.pair(current));
                const prop = old_halfedge_prop[@intCast(current)];
                h.setProp(current, prop);
                if (prop != last_prop) {
                    last_prop = prop;
                    writer.write(@intCast(prop), @intCast(prop), normal);
                }
                if (current == start_edge) break;
            }
            continue;
        }

        // 有好几个法线：先找一条硬边开始
        const center = m.vert_pos.items[@intCast(vert)];
        groups.clearRetainingCapacity();
        normals.clearRetainingCapacity();
        mesh_ids.clearRetainingCapacity();
        var current = start_edge;
        var prev_face = @divTrunc(current, 3);
        while (true) {
            const next = nextHalfedge(h.pair(current));
            const face = @divTrunc(next, 3);
            if (degrees(angleBetween(fnorm[@intCast(face)], fnorm[@intCast(prev_face)])) > min_sharp_angle) break;
            current = next;
            prev_face = face;
            if (current == start_edge) break;
        }
        const end_edge = current;

        // 硬边之间每组面的伪法线（上游带两个回调的 ForVert）
        const FaceEdge = struct { face: i32, edge: Vec3 };
        const fe = struct {
            fn f(mm: *const Impl, c: Vec3, he: i32) FaceEdge {
                return .{ .face = @divTrunc(he, 3), .edge = math.normalize(mm.vert_pos.items[@intCast(mm.halfedge.endOf(he))] - c) };
            }
        }.f;
        var here = fe(m, center, end_edge);
        current = end_edge;
        while (true) {
            const next_he = nextHalfedge(h.pair(current));
            var next = fe(m, center, next_he);
            if (degrees(angleBetween(fnorm[@intCast(here.face)], fnorm[@intCast(next.face)])) > min_sharp_angle) {
                try normals.append(gpa, math.splat(math.Vec3d, 0));
                try mesh_ids.append(gpa, tri_ref[@intCast(next.face)].mesh_id);
            }
            try groups.append(gpa, normals.items.len - 1);
            if (std.math.isFinite(next.edge[0])) {
                const dir = math.normalize(math.cross(next.edge, here.edge));
                normals.items[normals.items.len - 1] += dir * math.splat(math.Vec3d, angleBetween(here.edge, next.edge));
            } else {
                next.edge = here.edge;
            }
            here = next;
            current = next_he;
            if (current == end_edge) break;
        }
        for (normals.items, mesh_ids.items) |*n, id| {
            if (normal_idx != 0) n.* = inverseNormalTransform(m, id).mulVec(n.*);
            n.* = math.normalize(n.*);
        }

        var last_group: usize = 0;
        var last_prop: i32 = -1;
        var new_prop: i32 = -1;
        var idx: usize = 0;
        current = end_edge;
        while (true) {
            current = nextHalfedge(h.pair(current));
            const prop = old_halfedge_prop[@intCast(current)];
            const g = groups.items[idx];
            if (g != last_group and g != 0 and prop == last_prop) {
                // 属性顶点拆开：复制一份、换成这组的法线
                last_group = g;
                new_prop = @intCast(m.properties.items.len / num_prop);
                try m.properties.appendNTimes(gpa, 0, num_prop);
                writer.write(@intCast(new_prop), @intCast(prop), normals.items[g]);
            } else if (prop != last_prop) {
                last_prop = prop;
                new_prop = prop;
                writer.write(@intCast(prop), @intCast(prop), normals.items[g]);
            }
            h.setProp(current, new_prop);
            idx += 1;
            if (current == end_edge) break;
        }
    }
}

/// 网格实例的逆法线变换（法线存成实例自己坐标系时用；上游 Relation::GetInverseNormalTransform）
fn inverseNormalTransform(m: *const Impl, mesh_id: i32) math.Mat3d {
    const rel = m.mesh_relation.mesh_id_transform.get(mesh_id) orelse return math.Mat3d.identity;
    const t = rel.transform.linear().inverse().transpose().inverse();
    return t.scale(if (rel.back_side) -1 else 1);
}
