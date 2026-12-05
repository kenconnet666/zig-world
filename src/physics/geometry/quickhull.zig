//! 凸包（上游 quickhull.h / .cpp，源自 Antti Kuukka 的 quickhull，公有领域）：
//! 先用极值点建一个四面体，每个点分给它在正侧的第一个面；反复取一个有点的面、找离它最远的点，
//! 找出这个点能看见的所有面和它们的地平线，把地平线连到这个点上形成新面，旧面上的点重新分给新面。
//! 所有点都在同一个平面上时补一个面外的点做出体积，最后再把它挪回去（结果是退化的）。
//! 移植自 Manifold v3.5.2 src/quickhull.h / .cpp（Apache-2.0）。
const std = @import("std");
const math = @import("core").math;
const common = @import("../csg/common.zig");
const impl_mod = @import("../csg/mesh/impl.zig");
const Allocator = std.mem.Allocator;
const Impl = impl_mod.Impl;
const Vec3 = math.Vec3d;

/// 点在面正侧的最小距离（相对点云的尺度）
const default_eps = 0.0000001;

const Plane = struct {
    n: Vec3 = math.splat(math.Vec3d, 0),
    /// 原点到平面的有符号距离（法线是单位长度时）
    d: f64 = 0,
    /// 法线长度的平方
    sqr_n_length: f64 = 0,

    fn init(n: Vec3, p: Vec3) Plane {
        return .{ .n = n, .d = math.dot(-n, p), .sqr_n_length = math.dot(n, n) };
    }
    fn isPointOnPositiveSide(pl: Plane, q: Vec3) bool {
        return math.dot(pl.n, q) + pl.d >= 0;
    }
};

const Halfedge = struct { end: i32 = 0, pair: i32 = 0 };

const Face = struct {
    he: i32 = -1,
    p: Plane = .{},
    most_distant_dist: f64 = 0,
    most_distant: usize = 0,
    visibility_checked: usize = 0,
    visible: bool = false,
    in_stack: bool = false,
    /// 三条半边各一位：是不是这轮的地平线
    horizon: u3 = 0,
    points: ?std.ArrayList(usize) = null,

    fn disabled(f: Face) bool {
        return f.he == -1;
    }
};

/// (a - c) × (b - c) 单位化
fn triangleNormal(a: Vec3, b: Vec3, c: Vec3) Vec3 {
    const x = a[0] - c[0];
    const y = a[1] - c[1];
    const z = a[2] - c[2];
    const rx = b[0] - c[0];
    const ry = b[1] - c[1];
    const rz = b[2] - c[2];
    return math.normalizeRaw(Vec3{ y * rz - z * ry, z * rx - x * rz, x * ry - y * rx });
}

const QuickHull = struct {
    gpa: Allocator,
    data: []const Vec3,
    planar_temp: std.ArrayList(Vec3) = .empty,
    epsilon: f64 = 0,
    epsilon2: f64 = 0,
    planar: bool = false,
    extreme: [6]usize = @splat(0),

    // 半边网格（删掉的面和半边不真删，序号放进空闲表以后复用）
    faces: std.ArrayList(Face) = .empty,
    halfedges: std.ArrayList(Halfedge) = .empty,
    he_to_face: std.ArrayList(i32) = .empty,
    he_next: std.ArrayList(i32) = .empty,
    disabled_faces: std.ArrayList(usize) = .empty,
    disabled_halfedges: std.ArrayList(usize) = .empty,

    // 每轮用的临时数组
    new_faces: std.ArrayList(usize) = .empty,
    new_halfedges: std.ArrayList(usize) = .empty,
    visible_faces: std.ArrayList(usize) = .empty,
    horizon_edges: std.ArrayList(usize) = .empty,
    possibly_visible: std.ArrayList(struct { face: usize, entered_from: i32 }) = .empty,
    disabled_points: std.ArrayList(std.ArrayList(usize)) = .empty,
    face_list: std.ArrayList(usize) = .empty,
    face_list_head: usize = 0,
    /// 点列表的复用池（只影响分配次数）
    pool: std.ArrayList(std.ArrayList(usize)) = .empty,

    fn deinit(q: *QuickHull) void {
        const gpa = q.gpa;
        q.planar_temp.deinit(gpa);
        for (q.faces.items) |*f| {
            if (f.points) |*p| p.deinit(gpa);
        }
        q.faces.deinit(gpa);
        q.halfedges.deinit(gpa);
        q.he_to_face.deinit(gpa);
        q.he_next.deinit(gpa);
        q.disabled_faces.deinit(gpa);
        q.disabled_halfedges.deinit(gpa);
        q.new_faces.deinit(gpa);
        q.new_halfedges.deinit(gpa);
        q.visible_faces.deinit(gpa);
        q.horizon_edges.deinit(gpa);
        q.possibly_visible.deinit(gpa);
        for (q.disabled_points.items) |*p| p.deinit(gpa);
        q.disabled_points.deinit(gpa);
        q.face_list.deinit(gpa);
        for (q.pool.items) |*p| p.deinit(gpa);
        q.pool.deinit(gpa);
    }

    fn getList(q: *QuickHull) std.ArrayList(usize) {
        var l = q.pool.pop() orelse return .empty;
        l.clearRetainingCapacity();
        return l;
    }

    /// 还给池（太大的直接释放，省内存）
    fn reclaim(q: *QuickHull, l: *std.ArrayList(usize)) Allocator.Error!void {
        if ((l.items.len + 1) * 128 < l.capacity) {
            l.deinit(q.gpa);
        } else {
            try q.pool.append(q.gpa, l.*);
        }
        l.* = .empty;
    }

    fn addFace(q: *QuickHull) Allocator.Error!usize {
        if (q.disabled_faces.pop()) |i| {
            q.faces.items[i].most_distant_dist = 0;
            return i;
        }
        try q.faces.append(q.gpa, .{});
        return q.faces.items.len - 1;
    }

    fn addHalfedge(q: *QuickHull) Allocator.Error!usize {
        if (q.disabled_halfedges.pop()) |i| return i;
        try q.halfedges.append(q.gpa, .{});
        try q.he_to_face.append(q.gpa, 0);
        try q.he_next.append(q.gpa, 0);
        return q.halfedges.items.len - 1;
    }

    /// 删掉面，交出它正侧的点
    fn disableFace(q: *QuickHull, i: usize) Allocator.Error!?std.ArrayList(usize) {
        const f = &q.faces.items[i];
        f.he = -1;
        try q.disabled_faces.append(q.gpa, i);
        const p = f.points;
        f.points = null;
        return p;
    }

    fn disableHalfedge(q: *QuickHull, i: usize) Allocator.Error!void {
        q.halfedges.items[i].pair = -1;
        try q.disabled_halfedges.append(q.gpa, i);
    }

    /// 四面体 ABCD（AB 和三角形 ABC 法线的点积应为负；上游 MeshBuilder::setup）
    fn setup(q: *QuickHull, a: i32, b: i32, c: i32, d: i32) Allocator.Error!void {
        const gpa = q.gpa;
        for (q.faces.items) |*f| {
            if (f.points) |*p| p.deinit(gpa);
        }
        q.faces.clearRetainingCapacity();
        q.halfedges.clearRetainingCapacity();
        q.he_to_face.clearRetainingCapacity();
        q.he_next.clearRetainingCapacity();
        q.disabled_faces.clearRetainingCapacity();
        q.disabled_halfedges.clearRetainingCapacity();
        // AB BC CA | AC CD DA | BA AD DB | CB BD DC
        const ends = [12]i32{ b, c, a, c, d, a, a, d, b, b, d, c };
        const pairs = [12]i32{ 6, 9, 3, 2, 11, 7, 0, 5, 10, 1, 8, 4 };
        const nexts = [12]i32{ 1, 2, 0, 4, 5, 3, 7, 8, 6, 10, 11, 9 };
        for (0..12) |i| {
            try q.halfedges.append(gpa, .{ .end = ends[i], .pair = pairs[i] });
            try q.he_to_face.append(gpa, @intCast(i / 3));
            try q.he_next.append(gpa, nexts[i]);
        }
        for (0..4) |i| try q.faces.append(gpa, .{ .he = @intCast(3 * i) });
    }

    fn faceHalfedges(q: *const QuickHull, f: Face) [3]usize {
        const h0: usize = @intCast(f.he);
        const h1: usize = @intCast(q.he_next.items[h0]);
        return .{ h0, h1, @intCast(q.he_next.items[h1]) };
    }

    fn faceVerts(q: *const QuickHull, f: Face) [3]usize {
        const hs = q.faceHalfedges(f);
        return .{ @intCast(q.halfedges.items[hs[0]].end), @intCast(q.halfedges.items[hs[1]].end), @intCast(q.halfedges.items[hs[2]].end) };
    }

    /// 点在面的正侧（超出 epsilon）时分给它
    fn addPointToFace(q: *QuickHull, fi: usize, point: usize) Allocator.Error!bool {
        const f = &q.faces.items[fi];
        const d = math.dot(f.p.n, q.data[point]) + f.p.d;
        if (d > 0 and d * d > q.epsilon2 * f.p.sqr_n_length) {
            if (f.points == null) f.points = q.getList();
            try f.points.?.append(q.gpa, point);
            if (d > f.most_distant_dist) {
                f.most_distant_dist = d;
                f.most_distant = point;
            }
            return true;
        }
        return false;
    }

    fn extremeValues(q: *const QuickHull) [6]usize {
        var out: [6]usize = @splat(0);
        const p0 = q.data[0];
        var vals = [6]f64{ p0[0], p0[0], p0[1], p0[1], p0[2], p0[2] };
        for (q.data[1..], 1..) |p, i| {
            inline for (0..3) |k| {
                if (p[k] > vals[2 * k]) {
                    vals[2 * k] = p[k];
                    out[2 * k] = i;
                } else if (p[k] < vals[2 * k + 1]) {
                    vals[2 * k + 1] = p[k];
                    out[2 * k + 1] = i;
                }
            }
        }
        return out;
    }

    fn getScale(q: *const QuickHull) f64 {
        var s: f64 = 0;
        for (0..6) |i| {
            const v: [3]f64 = q.data[q.extreme[i]];
            s = @max(s, @abs(v[i / 2]));
        }
        return s;
    }

    /// 地平线的边排成一个环；数值问题排不成时返回 false（上游 reorderHorizonEdges）
    fn reorderHorizonEdges(q: *const QuickHull, edges: []usize) bool {
        const hs = q.halfedges.items;
        if (edges.len < 2) return true;
        for (0..edges.len - 1) |i| {
            const end_check = hs[edges[i]].end;
            const found = for (i + 1..edges.len) |j| {
                if (hs[@intCast(hs[edges[j]].pair)].end == end_check) {
                    std.mem.swap(usize, &edges[i + 1], &edges[j]);
                    break true;
                }
            } else false;
            if (!found) return false;
        }
        return true;
    }

    fn setupInitialTetrahedron(q: *QuickHull) Allocator.Error!void {
        const gpa = q.gpa;
        const n = q.data.len;
        // 最多 4 个点：直接一个（可能退化的）四面体
        if (n <= 4) {
            if (n < 4) {
                try q.planar_temp.appendSlice(gpa, q.data);
                while (q.planar_temp.items.len < 4) {
                    const last = q.planar_temp.items[q.planar_temp.items.len - 1];
                    try q.planar_temp.append(gpa, last);
                }
                q.data = q.planar_temp.items;
            }
            var v = [4]i32{ 0, 1, 2, 3 };
            const nrm = triangleNormal(q.data[0], q.data[1], q.data[2]);
            if (Plane.init(nrm, q.data[0]).isPointOnPositiveSide(q.data[3])) std.mem.swap(i32, &v[0], &v[1]);
            return q.setup(v[0], v[1], v[2], v[3]);
        }
        // 相距最远的两个极值点
        var max_d = q.epsilon2;
        var sel: [2]usize = .{ 0, 0 };
        for (0..6) |i| {
            for (i + 1..6) |j| {
                const diff = q.data[q.extreme[i]] - q.data[q.extreme[j]];
                const d = math.dot(diff, diff);
                if (d > max_d) {
                    max_d = d;
                    sel = .{ q.extreme[i], q.extreme[j] };
                }
            }
        }
        // 所有点几乎是一个点
        if (max_d == q.epsilon2) return q.setup(0, 1, 2, 3);
        // 离这两点连线最远的点
        const rs = q.data[sel[0]];
        const rv = q.data[sel[1]] - q.data[sel[0]];
        const rinv = 1 / math.dot(rv, rv);
        max_d = q.epsilon2;
        var max_i: usize = std.math.maxInt(usize);
        for (q.data, 0..) |p, i| {
            const s = p - rs;
            const t = math.dot(s, rv);
            const d = math.dot(s, s) - t * t * rinv;
            if (d > max_d) {
                max_d = d;
                max_i = i;
            }
        }
        if (max_d == q.epsilon2) {
            // 所有点几乎在一条线上：退化的四面体
            var third: usize = 0;
            while (third == sel[0] or third == sel[1]) third += 1;
            var fourth = third + 1;
            while (fourth == sel[0] or fourth == sel[1]) fourth += 1;
            return q.setup(@intCast(sel[0]), @intCast(sel[1]), @intCast(third), @intCast(fourth));
        }
        var base = [3]usize{ sel[0], sel[1], max_i };
        const bv = [3]Vec3{ q.data[base[0]], q.data[base[1]], q.data[base[2]] };
        // 离底面最远的点做第四个顶点
        max_d = q.epsilon;
        max_i = 0;
        const nrm = triangleNormal(bv[0], bv[1], bv[2]);
        const tri_plane = Plane.init(nrm, bv[0]);
        for (q.data, 0..) |p, i| {
            const d = @abs(math.dot(tri_plane.n, p) + tri_plane.d);
            if (d > max_d) {
                max_d = d;
                max_i = i;
            }
        }
        if (max_d == q.epsilon) {
            // 所有点几乎在一个平面上：补一个面外的点做出体积
            q.planar = true;
            const n1 = triangleNormal(bv[1], bv[2], bv[0]);
            try q.planar_temp.appendSlice(gpa, q.data);
            try q.planar_temp.append(gpa, n1 + q.data[0]);
            max_i = q.planar_temp.items.len - 1;
            q.data = q.planar_temp.items;
        }
        // 保证逆时针
        if (tri_plane.isPointOnPositiveSide(q.data[max_i])) std.mem.swap(usize, &base[0], &base[1]);
        try q.setup(@intCast(base[0]), @intCast(base[1]), @intCast(base[2]), @intCast(max_i));
        for (q.faces.items) |*f| {
            const v = q.faceVerts(f.*);
            f.p = Plane.init(triangleNormal(q.data[v[0]], q.data[v[1]], q.data[v[2]]), q.data[v[0]]);
        }
        // 四面体外的点分给面（里面的点不再有用）
        for (0..n) |i| {
            for (0..q.faces.items.len) |fi| {
                if (try q.addPointToFace(fi, i)) break;
            }
        }
    }

    fn createConvexHalfedgeMesh(q: *QuickHull) Allocator.Error!void {
        const gpa = q.gpa;
        try q.setupInitialTetrahedron();
        // 有点的面进面栈
        for (0..4) |i| {
            const f = &q.faces.items[i];
            if (f.points != null and f.points.?.items.len > 0) {
                try q.face_list.append(gpa, i);
                f.in_stack = true;
            }
        }
        var iter: usize = 0;
        while (q.face_list_head < q.face_list.items.len) {
            iter += 1;
            const top = q.face_list.items[q.face_list_head];
            q.face_list_head += 1;
            const tf = &q.faces.items[top];
            tf.in_stack = false;
            if (tf.points == null or tf.disabled()) continue;
            // 离这个面最远的点
            const active_index = tf.most_distant;
            const active = q.data[active_index];

            // 能看见这个点的面，以及地平线
            q.horizon_edges.clearRetainingCapacity();
            q.possibly_visible.clearRetainingCapacity();
            q.visible_faces.clearRetainingCapacity();
            try q.possibly_visible.append(gpa, .{ .face = top, .entered_from = -1 });
            while (q.possibly_visible.pop()) |fd| {
                const pvf = &q.faces.items[fd.face];
                if (pvf.visibility_checked == iter) {
                    if (pvf.visible) continue;
                } else {
                    pvf.visibility_checked = iter;
                    const d = math.dot(pvf.p.n, active) + pvf.p.d;
                    if (d > 0) {
                        pvf.visible = true;
                        pvf.horizon = 0;
                        try q.visible_faces.append(gpa, fd.face);
                        for (q.faceHalfedges(pvf.*)) |he| {
                            const pair = q.halfedges.items[he].pair;
                            if (pair != fd.entered_from) {
                                try q.possibly_visible.append(gpa, .{ .face = @intCast(q.he_to_face.items[@intCast(pair)]), .entered_from = @intCast(he) });
                            }
                        }
                        continue;
                    }
                }
                // 看不见：进来的那条半边是地平线
                pvf.visible = false;
                const entered: usize = @intCast(fd.entered_from);
                try q.horizon_edges.append(gpa, entered);
                const owner = &q.faces.items[@intCast(q.he_to_face.items[entered])];
                const hs = q.faceHalfedges(owner.*);
                const ind: u2 = if (hs[0] == entered) 0 else if (hs[1] == entered) 1 else 2;
                owner.horizon |= @as(u3, 1) << ind;
            }
            const horizon_count = q.horizon_edges.items.len;

            // 地平线排不成环（数值问题）：放弃这个点，接受凸包有一点退化
            if (!q.reorderHorizonEdges(q.horizon_edges.items)) {
                const pts = &tf.points.?;
                var flag: u8 = 0;
                for (0..pts.items.len) |idx| {
                    if (pts.items[idx] == active_index) {
                        flag = 1;
                    } else if (flag == 1) {
                        flag = 2;
                        pts.items[idx - 1] = pts.items[idx];
                    }
                }
                if (flag == 1) pts.items.len -= 1;
                if (pts.items.len == 0) {
                    try q.reclaim(pts);
                    tf.points = null;
                }
                continue;
            }

            // 可见面上除了地平线的半边都可以复用；面删掉，但留着它们正侧的点
            q.new_faces.clearRetainingCapacity();
            q.new_halfedges.clearRetainingCapacity();
            q.disabled_points.clearRetainingCapacity();
            var disable_counter: usize = 0;
            for (q.visible_faces.items) |fi| {
                const df = q.faces.items[fi];
                const hs = q.faceHalfedges(df);
                for (0..3) |j| {
                    if (df.horizon & (@as(u3, 1) << @intCast(j)) == 0) {
                        if (disable_counter < horizon_count * 2) {
                            try q.new_halfedges.append(gpa, hs[j]);
                            disable_counter += 1;
                        } else {
                            try q.disableHalfedge(hs[j]);
                        }
                    }
                }
                if (try q.disableFace(fi)) |pts| try q.disabled_points.append(gpa, pts);
            }
            while (disable_counter < horizon_count * 2) : (disable_counter += 1) try q.new_halfedges.append(gpa, try q.addHalfedge());

            // 地平线的每条边连到这个点，成一个新面
            for (0..horizon_count) |i| {
                const ab = q.horizon_edges.items[i];
                const a: usize = @intCast(q.halfedges.items[@intCast(q.halfedges.items[ab].pair)].end);
                const b: usize = @intCast(q.halfedges.items[ab].end);
                const new_face = try q.addFace();
                try q.new_faces.append(gpa, new_face);
                const ca = q.new_halfedges.items[2 * i];
                const bc = q.new_halfedges.items[2 * i + 1];
                q.he_next.items[ab] = @intCast(bc);
                q.he_next.items[bc] = @intCast(ca);
                q.he_next.items[ca] = @intCast(ab);
                q.he_to_face.items[bc] = @intCast(new_face);
                q.he_to_face.items[ca] = @intCast(new_face);
                q.he_to_face.items[ab] = @intCast(new_face);
                q.halfedges.items[ca].end = @intCast(a);
                q.halfedges.items[bc].end = @intCast(active_index);
                const f = &q.faces.items[new_face];
                f.p = Plane.init(triangleNormal(q.data[a], q.data[b], active), active);
                f.he = @intCast(ab);
                q.halfedges.items[ca].pair = @intCast(q.new_halfedges.items[if (i > 0) i * 2 - 1 else 2 * horizon_count - 1]);
                q.halfedges.items[bc].pair = @intCast(q.new_halfedges.items[((i + 1) * 2) % (horizon_count * 2)]);
            }
            // 删掉的面上的点重新分给新面
            for (q.disabled_points.items) |*pts| {
                for (pts.items) |p| {
                    if (p == active_index) continue;
                    for (q.new_faces.items) |nf| {
                        if (try q.addPointToFace(nf, p)) break;
                    }
                }
                try q.reclaim(pts);
            }
            q.disabled_points.clearRetainingCapacity();
            // 有点的新面进面栈
            for (q.new_faces.items) |nf| {
                const f = &q.faces.items[nf];
                if (f.points != null and !f.in_stack) {
                    try q.face_list.append(gpa, nf);
                    f.in_stack = true;
                }
            }
        }
    }
};

/// 点集的凸包（上游 Impl::Hull）。少于 4 个点或者都在一个平面上时结果是退化的
pub fn hull(gpa: Allocator, points: []const Vec3) Allocator.Error!Impl {
    var m: Impl = .init(gpa);
    errdefer m.deinit();
    if (points.len == 0) return m;
    var q: QuickHull = .{ .gpa = gpa, .data = points };
    defer q.deinit();
    q.extreme = q.extremeValues();
    const scale = q.getScale();
    q.epsilon = default_eps * scale;
    q.epsilon2 = q.epsilon * q.epsilon;
    try q.createConvexHalfedgeMesh();
    // 补的那个点挪回第一个点的位置
    if (q.planar) q.planar_temp.items[q.planar_temp.items.len - 1] = q.planar_temp.items[0];

    // 半边按面重排：每个面三条连着放，删掉的跳过（上游 buildMesh）
    const n_he = q.halfedges.items.len;
    const Out = struct { start: i32, end: i32, pair: i32 };
    var out: std.ArrayList(Out) = try .initCapacity(gpa, n_he);
    defer out.deinit(gpa);
    const counts = try gpa.alloc(i32, @max(n_he, q.data.len + 1));
    defer gpa.free(counts);
    @memset(counts, 0);
    const mapping = try gpa.alloc(i32, n_he);
    defer gpa.free(mapping);
    for (0..n_he) |i| {
        if (q.halfedges.items[i].pair < 0) continue;
        const face: usize = @intCast(q.he_to_face.items[i]);
        if (q.faces.items[face].disabled()) continue;
        counts[face] += 1;
        if (counts[face] > 1) continue;
        const base: i32 = @intCast(out.items.len);
        var k = i;
        for (0..3) |j| {
            mapping[k] = base + @as(i32, @intCast(j));
            out.appendAssumeCapacity(.{ .start = 0, .end = q.halfedges.items[k].end, .pair = q.halfedges.items[k].pair });
            k = @intCast(q.he_next.items[k]);
        }
        const o = out.items[out.items.len - 3 ..];
        o[0].start = o[2].end;
        o[1].start = o[0].end;
        o[2].start = o[1].end;
    }
    for (out.items) |*h| h.pair = mapping[@intCast(h.pair)];
    // 去掉没用到的顶点
    const vcount = counts[0 .. q.data.len + 1];
    @memset(vcount, 0);
    for (out.items) |h| vcount[@intCast(h.start)] += 1;
    var acc: i32 = 0;
    for (vcount) |*c| {
        const used = c.* > 0;
        c.* = acc;
        if (used) acc += 1;
    }
    try m.vert_pos.resize(gpa, @intCast(acc));
    for (q.data, 0..) |p, i| {
        if (vcount[i + 1] - vcount[i] > 0) m.vert_pos.items[@intCast(vcount[i])] = p;
    }
    try m.halfedge.resize(gpa, out.items.len);
    for (out.items, 0..) |h, i| m.halfedge.set(@intCast(i), vcount[@intCast(h.start)], h.pair, 0);

    m.calculateBBox();
    m.setEpsilon(-1, false);
    try m.initializeOriginal();
    try m.sortGeometry();
    try m.setNormalsAndCoplanar();
    return m;
}

const testing = std.testing;

test "凸包：立方体的角加里面的点" {
    const gpa = testing.allocator;
    var pts: std.ArrayList(Vec3) = .empty;
    defer pts.deinit(gpa);
    for (0..8) |i| try pts.append(gpa, .{ @floatFromInt(i & 1), @floatFromInt((i >> 1) & 1), @floatFromInt((i >> 2) & 1) });
    try pts.append(gpa, .{ 0.5, 0.5, 0.5 });
    try pts.append(gpa, .{ 0.2, 0.7, 0.4 });
    var h = try hull(gpa, pts.items);
    defer h.deinit();
    try testing.expectEqual(@as(usize, 8), h.numVert());
    try testing.expectEqual(@as(usize, 12), h.numTri());
    try testing.expect(h.isManifold());
    try testing.expectApproxEqAbs(@as(f64, 1), h.getProperty(.volume), 1e-12);
}
