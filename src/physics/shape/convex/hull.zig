//! 凸包形状：用 geometry/convex_hull.zig 从点集建凸包，存顶点、面、平面；缩小凸半径时把每个顶点沿相邻的
//! 一到三个面往里推。移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/ConvexHullShape.cpp（MIT）。
//! 和上游不同（自己定的）：顶点位置单独一列（支撑函数只扫这一列）；缩小的顶点放调用方的 Buffer；
//! 扁平凸包的射线测试里上游读了面的末尾后一个下标（越界），这里用最后一个顶点。
const std = @import("std");
const math = @import("core").math;
const Face = @import("../../geometry/convex_support.zig").Face;
const hull_builder = @import("../../geometry/convex_hull.zig");
const settings = @import("../../settings.zig");
const scale_helpers = @import("../scale.zig");
const MassProperties = @import("../mass.zig").MassProperties;
const query = @import("../query.zig");
const cvx = @import("support.zig");
const shape = @import("../shape.zig");
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;
const Plane = math.Plane;

const flt_eps = std.math.floatEps(f32);
const none16: u16 = 0xffff;

pub const max_points = cvx.max_hull_points;

pub const Error = Allocator.Error || error{
    InvalidConvexRadius,
    TooFewPoints,
    TooFewFaces,
    Degenerate,
    /// 建好的凸包和输入点偏差太大
    HullTooInaccurate,
    /// 有顶点只连着一个面
    PointNotConnected,
    TooManyPoints,
};

/// 一个顶点相邻的面（在 face_idx 里的一段），前 num_shrink 个用来缩小凸半径。
const PointFaces = struct {
    first: u16,
    num: u16,
    num_shrink: u8,
};

/// 一个面的顶点（在 vertex_idx 里的一段，逆时针）。
const HullFace = struct {
    first: u16,
    num: u16,
};

pub const ConvexHull = struct {
    center_of_mass: Vec3,
    /// 密度为 1 时的惯性张量
    unit_inertia: Mat4,
    local_bounds: Aabb,
    /// 顶点（相对质心）
    positions: []Vec3,
    point_faces: []PointFaces,
    faces: []HullFace,
    /// 和 faces 一一对应
    planes: []Plane,
    vertex_idx: []u8,
    face_idx: []u16,
    convex_radius: f32,
    total_volume: f32,
    /// 放得进凸包的最大球的半径
    inner_radius: f32,
    density: f32 = shape.default_density,
    material: shape.Material = 0,

    pub const Settings = struct {
        /// 不必都是凸包顶点，可以有内部点、面上的点
        points: []const Vec3 = &.{},
        /// 建包时可能改小（凸包太薄、棱太尖）
        max_convex_radius: f32 = settings.default_convex_radius,
        /// 缩小的包 + 凸半径和原来的包之间允许的最大距离
        max_error_convex_radius: f32 = 0.05,
        /// 点可以在包外这么远（越大顶点越少；点很分散时实际用的值会更大）
        hull_tolerance: f32 = 1.0e-3,
        density: f32 = shape.default_density,
        material: shape.Material = 0,

        /// 用三角网格的顶点建（世界坐标，先减去 origin 再转单精度）；点放在 a 里，建完形状就可以释放
        pub fn fromTriMesh(a: Allocator, m: math.TriMesh, origin: math.Vec3d) Allocator.Error!Settings {
            const pts = try a.alloc(Vec3, m.vertices.len);
            for (pts, m.vertices) |*o, v| o.* = math.cast(f32, @as(math.Vec3d, v) - origin);
            return .{ .points = pts };
        }
    };

    pub fn initAlloc(gpa: Allocator, s: Settings) Error!ConvexHull {
        if (s.max_convex_radius < 0) return error.InvalidConvexRadius;

        var builder = hull_builder.ConvexHullBuilder.init(gpa, s.points);
        defer builder.deinit();
        const result = try builder.build(max_points, s.hull_tolerance);
        switch (result) {
            .success, .max_vertices_reached => {},
            .too_few_points => return error.TooFewPoints,
            .too_few_faces => return error.TooFewFaces,
            .degenerate => return error.Degenerate,
        }
        if (result == .success) {
            const me = builder.maxError();
            // 点很分散时共面距离可能比允许的容差大
            if (me.error_distance > 4 * @max(me.coplanar_distance, s.hull_tolerance)) return error.HullTooInaccurate;
        }
        const cv = builder.centerOfMassAndVolume();
        const com = cv.center;
        const builder_faces = builder.faces.items;

        var fv: std.ArrayList(u32) = .empty;
        defer fv.deinit(gpa);

        // 协方差矩阵 → 惯性张量（Jonathan Blow《How to find the inertia tensor of a 3D solid body represented by a triangle mesh》）。
        // 每个面做三角扇，和质心组成四面体；A·C·Aᵀ（C = (J + E) / 120）= (s·sᵀ + Σ v·vᵀ) / 120，s = v1 + v2 + v3
        var cov: [3][3]f32 = .{ .{ 0, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0 } };
        for (builder_faces) |f| {
            try builder.faceVertices(f, &fv, gpa);
            const v1 = s.points[fv.items[0]] - com;
            var v2 = s.points[fv.items[1]] - com;
            for (fv.items[2..]) |k| {
                const v3 = s.points[k] - com;
                const det = math.dot(v1, math.cross(v2, v3));
                const sum = v1 + v2 + v3;
                inline for (0..3) |i| inline for (0..3) |j| {
                    cov[i][j] += det / 120.0 * (sum[i] * sum[j] + v1[i] * v1[j] + v2[i] * v2[j] + v3[i] * v3[j]);
                };
                v2 = v3;
            }
        }
        const trace = cov[0][0] + cov[1][1] + cov[2][2];
        var inertia = Mat4.identity;
        inline for (0..3) |c| inline for (0..3) |r| {
            inertia.cols[c][r] = (if (r == c) trace else 0) - cov[r][c];
        };

        // 把构建器的面转成自己的表示；不是所有输入点都在包上，顶点重新编号
        var positions: std.ArrayList(Vec3) = .empty;
        errdefer positions.deinit(gpa);
        var faces: std.ArrayList(HullFace) = .empty;
        errdefer faces.deinit(gpa);
        var planes: std.ArrayList(Plane) = .empty;
        errdefer planes.deinit(gpa);
        var vertex_idx: std.ArrayList(u8) = .empty;
        errdefer vertex_idx.deinit(gpa);
        var face_idx: std.ArrayList(u16) = .empty;
        errdefer face_idx.deinit(gpa);
        var point_faces: std.ArrayList(PointFaces) = .empty;
        errdefer point_faces.deinit(gpa);

        const remap = try gpa.alloc(u16, s.points.len);
        defer gpa.free(remap);
        @memset(remap, none16);
        var bounds: Aabb = .empty;
        for (builder_faces) |f| {
            try builder.faceVertices(f, &fv, gpa);
            const first: u16 = @intCast(vertex_idx.items.len);
            for (fv.items) |orig| {
                if (remap[orig] == none16) {
                    if (positions.items.len >= max_points) return error.TooManyPoints;
                    const p = s.points[orig] - com;
                    bounds = bounds.addPoint(p);
                    remap[orig] = @intCast(positions.items.len);
                    try positions.append(gpa, p);
                }
                try vertex_idx.append(gpa, @intCast(remap[orig]));
            }
            // 面数不会到 0xffff：欧拉公式 V - E + F = 2、每面至少 3 条边，F ≤ 2V - 4 = 508
            try faces.append(gpa, .{ .first = first, .num = @intCast(fv.items.len) });
            const bf = builder.face(f);
            try planes.append(gpa, .fromPointAndNormal(bf.centroid - com, math.normalize(bf.normal)));
        }

        // 每个顶点相邻的面；挑出缩小凸半径时用的面放在前面
        var adj: std.ArrayList(u16) = .empty;
        defer adj.deinit(gpa);
        for (0..positions.items.len) |p| {
            adj.clearRetainingCapacity();
            for (faces.items, 0..) |face, fi| {
                for (vertex_idx.items[face.first..][0..face.num]) |v| if (v == p) {
                    try adj.append(gpa, @intCast(fi));
                    break;
                };
            }
            if (adj.items.len < 2) return error.PointNotConnected;

            // 三个法线张成的四面体最大的一组（体积不到互相垂直时的 5% 就太共面，退回两个）；
            // 两个时取夹角最大且至少 1° 的一对，否则只用一个
            var biggest_volume: f32 = 0.05;
            var best3 = [3]u16{ none16, none16, none16 };
            var smallest_dot: f32 = @cos(std.math.degreesToRadians(1.0));
            var best2 = [2]u16{ none16, none16 };
            const a = adj.items;
            for (0..a.len) |f1| {
                const n1 = planes.items[a[f1]].normal();
                for (f1 + 1..a.len) |f2| {
                    const n2 = planes.items[a[f2]].normal();
                    const c = math.cross(n1, n2);
                    const d = math.dot(n1, n2);
                    if (d < smallest_dot) {
                        smallest_dot = d;
                        best2 = .{ a[f1], a[f2] };
                    }
                    for (f2 + 1..a.len) |f3| {
                        const vol = @abs(math.dot(c, planes.items[a[f3]].normal()));
                        if (vol > biggest_volume) {
                            biggest_volume = vol;
                            best3 = .{ a[f1], a[f2], a[f3] };
                        }
                    }
                }
            }
            const front: []const u16 = if (best3[0] != none16) &best3 else if (best2[0] != none16) &best2 else &.{};
            moveToFront(a, front);
            try point_faces.append(gpa, .{ .first = @intCast(face_idx.items.len), .num = @intCast(a.len), .num_shrink = if (front.len == 0) 1 else @intCast(front.len) });
            try face_idx.appendSlice(gpa, a);
        }

        var convex_radius = s.max_convex_radius;
        // 凸包在每个面法线方向上的厚度要放得下 2 倍凸半径
        if (convex_radius > 0) {
            var min_size = std.math.floatMax(f32);
            for (planes.items) |pl| {
                var max_dist: f32 = 0;
                for (positions.items) |p| max_dist = @max(max_dist, -pl.signedDistance(p));
                min_size = @min(min_size, max_dist);
            }
            convex_radius = @min(convex_radius, 0.5 * min_size);
        }
        // 棱太尖时顶点往里推得太远：推开的距离是 r·|N⁻¹·m|（N 的行是面法线，m 是哪几个面要偏移），
        // 误差 r·(|N⁻¹·m| - 1) 不超过 max_error_convex_radius
        if (convex_radius > 0) {
            for (point_faces.items, positions.items) |pf, pos| {
                if (pf.num_shrink == 1) continue;
                const ff = face_idx.items[pf.first..];
                const n1 = planes.items[ff[0]].normal();
                const n2 = planes.items[ff[1]].normal();
                const n3, const mask: Vec3 = if (pf.num_shrink == 3)
                    .{ planes.items[ff[2]].normal(), .{ 1, 1, 1 } }
                else
                    .{ Plane.fromPointAndNormal(pos, math.cross(n1, n2)).normal(), .{ 1, 1, 0 } };
                const det = math.dot(n1, math.cross(n2, n3));
                if (det == 0) {
                    convex_radius = 0; // 求不出推进去的点
                    break;
                }
                const x = math.scale(math.cross(n2, n3), mask[0]) + math.scale(math.cross(n3, n1), mask[1]) + math.scale(math.cross(n1, n2), mask[2]);
                const offset = math.length(x) / @abs(det);
                std.debug.assert(offset > 1);
                convex_radius = @min(convex_radius, s.max_error_convex_radius / (offset - 1));
            }
        }

        // 内切球半径：原点（质心）到各平面的最小距离（扁平凸包可能有舍入误差，不小于 0）
        var inner = std.math.floatMax(f32);
        for (planes.items) |pl| inner = @min(inner, -pl.constant());

        return .{
            .center_of_mass = com,
            .unit_inertia = inertia,
            .local_bounds = bounds,
            .positions = try positions.toOwnedSlice(gpa),
            .point_faces = try point_faces.toOwnedSlice(gpa),
            .faces = try faces.toOwnedSlice(gpa),
            .planes = try planes.toOwnedSlice(gpa),
            .vertex_idx = try vertex_idx.toOwnedSlice(gpa),
            .face_idx = try face_idx.toOwnedSlice(gpa),
            .convex_radius = convex_radius,
            .total_volume = cv.volume,
            .inner_radius = @max(0, inner),
            .density = s.density,
            .material = s.material,
        };
    }

    /// 把 front 里的面按顺序挪到 list 前面，其余的保持顺序。
    fn moveToFront(list: []u16, front: []const u16) void {
        var k: usize = 0;
        for (front) |f| {
            const at = std.mem.findScalarPos(u16, list, k, f).?;
            @memmove(list[k + 1 .. at + 1], list[k..at]);
            list[k] = f;
            k += 1;
        }
    }

    pub fn deinit(self: *ConvexHull, gpa: Allocator) void {
        gpa.free(self.positions);
        gpa.free(self.point_faces);
        gpa.free(self.faces);
        gpa.free(self.planes);
        gpa.free(self.vertex_idx);
        gpa.free(self.face_idx);
        self.* = undefined;
    }

    /// 面 i 的顶点下标（逆时针，位置用 positions[k]）。
    pub fn faceVertices(self: *const ConvexHull, i: usize) []const u8 {
        const f = self.faces[i];
        return self.vertex_idx[f.first..][0..f.num];
    }

    pub fn centerOfMass(self: *const ConvexHull) Vec3 {
        return self.center_of_mass;
    }

    pub fn localBounds(self: *const ConvexHull) Aabb {
        return self.local_bounds;
    }

    pub fn innerRadius(self: *const ConvexHull) f32 {
        return self.inner_radius;
    }

    pub fn volume(self: *const ConvexHull) f32 {
        return self.total_volume;
    }

    pub fn massProperties(self: *const ConvexHull) MassProperties {
        var inertia = self.unit_inertia;
        inline for (0..3) |i| inertia.cols[i] = math.scale(inertia.cols[i], self.density);
        inertia.cols[3] = .{ 0, 0, 0, 1 };
        return .{ .mass = self.density * self.total_volume, .inertia = inertia };
    }

    /// 离哪个面最近就是哪个面的法线。
    pub fn surfaceNormal(self: *const ConvexHull, p: Vec3) Vec3 {
        var best = self.planes[0].normal();
        var best_dist = @abs(self.planes[0].signedDistance(p));
        for (self.planes[1..]) |pl| {
            const d = @abs(pl.signedDistance(p));
            if (d < best_dist) {
                best_dist = d;
                best = pl.normal();
            }
        }
        return best;
    }

    pub fn support(self: *const ConvexHull, mode: cvx.Mode, scale: Vec3, buf: *cvx.Buffer) cvx.Support {
        const not_scaled = scale_helpers.isNotScaled(scale);
        const s: Vec3 = if (not_scaled) @splat(1) else scale;
        // 没有凸半径或要完整形状：直接用顶点
        if (self.convex_radius == 0 or mode != .exclude_convex_radius)
            return .{ .geom = .{ .points = .{ .points = self.positions, .scale = s } } };
        const out = buf.points[0..self.positions.len];
        if (not_scaled) {
            const r = self.convex_radius;
            for (self.point_faces, self.positions, out) |pf, pos, *o| {
                const ff = self.face_idx[pf.first..];
                o.* = self.shrinkPoint(pos, pf.num_shrink, self.planes[ff[0]].normal(), self.planes[ff[1]].normal(), if (pf.num_shrink == 3) self.planes[ff[2]].normal() else undefined, r);
            }
            return .{ .geom = .{ .points = .{ .points = out, .scale = s } }, .convex_radius = r };
        }
        // 缩放过：法线按逆转置（对角阵就是 1/scale）变换
        const r = scale_helpers.scaleConvexRadius(self.convex_radius, scale);
        const inv = @as(Vec3, @splat(1)) / scale;
        for (self.point_faces, self.positions, out) |pf, pos, *o| {
            const ff = self.face_idx[pf.first..];
            const n1 = math.normalize(inv * self.planes[ff[0]].normal());
            const n2 = if (pf.num_shrink > 1) math.normalize(inv * self.planes[ff[1]].normal()) else undefined;
            const n3 = if (pf.num_shrink == 3) math.normalize(inv * self.planes[ff[2]].normal()) else undefined;
            o.* = self.shrinkPoint(scale * pos, pf.num_shrink, n1, n2, n3, r);
        }
        return .{ .geom = .{ .points = .{ .points = out, .scale = @splat(1) } }, .convex_radius = r };
    }

    /// 把顶点 pos 沿相邻的面（法线 n1、n2、n3，前 num 个有效）往里推 r。
    fn shrinkPoint(_: *const ConvexHull, pos: Vec3, num: u8, n1: Vec3, n2: Vec3, n3: Vec3, r: f32) Vec3 {
        const fallback = pos - math.scale(n1, r);
        if (num == 1) return fallback;
        const p1 = Plane.fromPointAndNormal(pos, n1).offset(-r);
        const p2 = Plane.fromPointAndNormal(pos, n2).offset(-r);
        // 两个面时第三个平面垂直于前两个、过顶点，只用来定交点
        const p3 = if (num == 3) Plane.fromPointAndNormal(pos, n3).offset(-r) else Plane.fromPointAndNormal(pos, math.cross(n1, n2));
        return Plane.intersect3(p1, p2, p3) orelse fallback;
    }

    pub fn supportingFace(self: *const ConvexHull, dir: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
        // 最深的顶点（沿 -dir），面一定包含它
        const neg_dir = scale * dir;
        var sp: usize = 0;
        var sp_dist = math.dot(self.positions[0], neg_dir);
        for (self.positions[1..], 1..) |p, i| {
            const d = math.dot(p, neg_dir);
            if (d < sp_dist) {
                sp_dist = d;
                sp = i;
            }
        }
        // 含这个顶点的面里法线和 -dir 最对齐的
        const inv = @as(Vec3, @splat(1)) / scale;
        var best_dot = std.math.floatMax(f32);
        var best_face: u16 = 0;
        const pf = self.point_faces[sp];
        for (self.face_idx[pf.first..][0..pf.num]) |f| {
            const n = inv * self.planes[f].normal();
            const d = math.dot(n, dir) / math.length(n);
            if (d < best_dot) {
                best_dot = d;
                best_face = f;
            }
        }
        const verts = self.faceVertices(best_face);
        // 顶点超过 out 容量的一半就隔几个取一个（裁剪会产生新边，不能填满）
        const max_ret = @import("../../geometry/convex_support.zig").max_face_points / 2;
        const step = (verts.len + max_ret) / max_ret;
        const t = m.mul(Mat4.scaling(scale));
        if (scale_helpers.isInsideOut(scale)) {
            var i: isize = @intCast(verts.len - 1);
            while (i >= 0) : (i -= @intCast(step)) out.append(t.mulPoint(self.positions[verts[@intCast(i)]]));
        } else {
            var i: usize = 0;
            while (i < verts.len) : (i += step) out.append(t.mulPoint(self.positions[verts[i]]));
        }
    }

    const Range = struct { min: f32, max: f32 };

    /// 射线在凸包里的那一段 [min, max]；不命中返回 null。
    fn castRayRange(self: *const ConvexHull, ray: query.RayCast) ?Range {
        if (self.faces.len == 2) {
            // 只有两个面：扁平的凸包，测平面交点在不在多边形里
            const pl = self.planes[0];
            const n = pl.normal();
            const proj = math.dot(ray.direction, n);
            if (@abs(proj) < 1.0e-12) return null; // 平行
            const f = -(math.dot(ray.origin, n) + pl.constant()) / proj;
            if (f < 0 or f > 1) return null;
            const hit = ray.pointAt(f);
            const verts = self.faceVertices(0);
            var p1 = self.positions[verts[verts.len - 1]];
            for (verts) |v| {
                const p2 = self.positions[v];
                if (math.dot(math.cross(p2 - p1, hit - p1), n) < 0) return null;
                p1 = p2;
            }
            return .{ .min = f, .max = f };
        }
        // 用所有平面裁剪射线
        var set: u2 = 0;
        var all_inside = true;
        var r: Range = .{ .min = 0, .max = 1 + flt_eps };
        for (self.planes) |pl| {
            const n = pl.normal();
            const dist = math.dot(ray.origin, n) + pl.constant();
            const outside = dist > 0;
            all_inside = all_inside and !outside;
            const proj = math.dot(ray.direction, n);
            if (@abs(proj) >= 1.0e-12) {
                const f = -dist / proj;
                if (proj < 0) {
                    r.min = @max(f, r.min);
                    set |= 1;
                } else {
                    r.max = @min(f, r.max);
                    set |= 2;
                }
            } else if (outside) return null; // 在平面外又和它平行
        }
        if (set == 3) return if (r.min <= r.max and r.max >= 0) r else null;
        // 退化：和所有平面都平行或射线长度为 0，看起点在不在里面
        return if (all_inside) .{ .min = 0, .max = 1 + flt_eps } else null;
    }

    pub fn castRay(self: *const ConvexHull, ray: query.RayCast, fraction: *f32) bool {
        const r = self.castRayRange(ray) orelse return false;
        if (r.min < fraction.*) {
            fraction.* = r.min;
            return true;
        }
        return false;
    }

    pub fn castRayAll(self: *const ConvexHull, ray: query.RayCast, rs: query.RayCastSettings, collector: anytype, base: query.RayCastResult) void {
        const r = self.castRayRange(ray) orelse return;
        if (r.min >= collector.earlyOutFraction()) return;
        var hit = base;
        if (rs.treat_convex_as_solid or r.min > 0) {
            hit.fraction = r.min;
            collector.addHit(hit);
        }
        if (rs.back_face_mode_convex == .collide_with_back_faces and r.max < collector.earlyOutFraction()) {
            hit.fraction = r.max;
            collector.addHit(hit);
        }
    }

    pub fn collidePoint(self: *const ConvexHull, p: Vec3) bool {
        for (self.planes) |pl| if (pl.signedDistance(p) > 0) return false;
        return true;
    }
};
