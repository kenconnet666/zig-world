//! 凸形状和球对三角形的碰撞与扫掠。每个是一个"逐个三角形调用"的对象：init 时算好变换和包围盒，
//! 然后对每个三角形调 collide / cast（单个三角形形状、网格、高度场都用它们）。收集器类型是编译期参数。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/CollideConvexVsTriangles.cpp、CollideSphereVsTriangles.cpp、
//! CastConvexVsTriangles.cpp、CastSphereVsTriangles.cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const shape_root = @import("../shape/root.zig");
const cd = @import("collide.zig");
const active_edges = @import("active_edges.zig");
const Shape = shape_root.Shape;
const query = shape_root.query;
const cvx = shape_root.support;
const scale_helpers = shape_root.scale;
const cs = geometry.convex_support;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;
const SubShapeId = query.SubShapeId;
const SubShapeIdCreator = query.SubShapeIdCreator;

const all_edges: u8 = 0b111;

/// 三角形的支撑函数（外部给的顶点）
fn triangleSupport(v0: Vec3, v1: Vec3, v2: Vec3) cs.TriangleSupport {
    return .{ .v1 = v0, .v2 = v1, .v3 = v2 };
}

fn insideOutSign(scale: Vec3) f32 {
    return if (scale_helpers.isInsideOut(scale)) -1 else 1;
}

/// 把三角形作为形状 2 的面放进结果（内外翻转时反绕序）。
fn triangleFace(out: *cs.Face, m: Mat4, v0: Vec3, v1: Vec3, v2: Vec3, sign: f32) void {
    out.clear();
    out.append(m.mulPoint(v0));
    if (sign < 0) {
        out.append(m.mulPoint(v2));
        out.append(m.mulPoint(v1));
    } else {
        out.append(m.mulPoint(v1));
        out.append(m.mulPoint(v2));
    }
}

/// 凸形状（形状 1）对一个个三角形（形状 2）的碰撞。
pub fn CollideConvexVsTriangles(comptime Collector: type) type {
    return struct {
        settings: cd.CollideShapeSettings,
        collector: *Collector,
        shape1: *const Shape,
        scale1: Vec3,
        scale2: Vec3,
        transform1: Mat4,
        transform2_to_1: Mat4,
        /// 形状 1 在自己坐标系里的包围盒（已加上最大分离距离）
        bounds1: Aabb,
        /// 同上，在形状 2 的坐标系里（网格拿来筛三角形）
        bounds1_in_2: Aabb,
        sub_shape_id1: SubShapeId,
        scale_sign2: f32,
        buf_ex: cvx.Buffer = undefined,
        buf_inc: cvx.Buffer = undefined,
        support_ex: ?cvx.Support = null,
        support_inc: ?cvx.Support = null,

        const Self = @This();

        pub fn init(shape1: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, id1: SubShapeId, settings: cd.CollideShapeSettings, collector: *Collector) Self {
            const t12 = m2.inverseRigid().mul(m1);
            const b1 = shape1.localBounds().scaled(scale1).expanded(@splat(settings.max_separation_distance));
            return .{
                .settings = settings,
                .collector = collector,
                .shape1 = shape1,
                .scale1 = scale1,
                .scale2 = scale2,
                .transform1 = m1,
                .transform2_to_1 = t12.inverseRigid(),
                .bounds1 = b1,
                .bounds1_in_2 = b1.transformed(t12),
                .sub_shape_id1 = id1,
                .scale_sign2 = insideOutSign(scale2),
            };
        }

        /// v0、v1、v2 逆时针；active_edges 位 0 = v0-v1、位 1 = v1-v2、位 2 = v2-v0 是活动边。
        pub fn collide(self: *Self, in0: Vec3, in1: Vec3, in2: Vec3, edges: u8, id2: SubShapeId) void {
            // 缩放并变到形状 1 的坐标系
            const v0 = self.transform2_to_1.mulPoint(self.scale2 * in0);
            const v1 = self.transform2_to_1.mulPoint(self.scale2 * in1);
            const v2 = self.transform2_to_1.mulPoint(self.scale2 * in2);
            const tri_n = math.scale(math.cross(v1 - v0, v2 - v0), self.scale_sign2);
            const back_facing = math.dot(tri_n, v0) > 0;
            if (self.settings.back_face_mode == .ignore_back_faces and back_facing) return;
            if (!Aabb.fromTwoPoints(v0, v1).addPoint(v2).overlaps(self.bounds1)) return;

            const triangle = triangleSupport(v0, v1, v2);
            // 形状 1 多半在三角形前面：用反向的三角形法线做初始穿透轴（比固定轴快约 5%）
            const degenerate = math.isNearZero(tri_n, 1.0e-12);
            var axis: Vec3 = if (degenerate) .{ 0, 1, 0 } else -tri_n;
            var epa: geometry.Epa = .{};
            var pen: geometry.epa.Penetration = undefined;
            if (self.support_ex == null) self.support_ex = self.shape1.convexSupport(.exclude_convex_radius, self.scale1, &self.buf_ex);
            const sup_ex = &self.support_ex.?;
            var max_sep = self.settings.max_separation_distance;
            switch (epa.stepGjk(sup_ex, sup_ex.convex_radius + max_sep, triangle, 0, self.settings.collision_tolerance, &axis, &pen)) {
                .not_colliding => return,
                .colliding => {},
                .indeterminate => {
                    // 见 collide.zig 的凸对凸：分离距离夹到 1
                    max_sep = @min(max_sep, 1);
                    if (self.support_inc == null) self.support_inc = self.shape1.convexSupport(.include_convex_radius, self.scale1, &self.buf_inc);
                    const add = cs.addConvexRadius(&self.support_inc.?, max_sep);
                    pen = epa.stepEpa(add, triangle, self.settings.penetration_tolerance) orelse return;
                    axis = pen.v;
                },
            }
            const depth = math.length(pen.b - pen.a) - max_sep;
            if (-depth >= self.collector.earlyOutFraction()) return;
            var p1 = pen.a;
            const axis_len = math.length(axis);
            if (axis_len > 0) p1 -= math.scale(axis, max_sep / axis_len);
            if (self.settings.active_edge_mode == .collide_only_with_active and edges != all_edges and !degenerate) {
                const movement = self.transform1.mulDirTransposed(self.settings.active_edge_movement_direction);
                // 穿透轴指向三角形，所以三角形法线要反过来
                axis = active_edges.fixNormal(v0, v1, v2, if (back_facing) tri_n else -tri_n, edges, pen.b, axis, movement);
            }
            const m1 = self.transform1;
            var result: cd.CollideShapeResult = .{
                .contact_point_on1 = m1.mulPoint(p1),
                .contact_point_on2 = m1.mulPoint(pen.b),
                .penetration_axis = m1.mulDir(axis),
                .penetration_depth = depth,
                .sub_shape_id1 = self.sub_shape_id1,
                .sub_shape_id2 = id2,
                .body2 = self.collector.bodyId(),
            };
            if (self.settings.collect_faces_mode == .collect_faces) {
                self.shape1.supportingFace(.empty, -axis, self.scale1, m1, &result.shape1_face);
                triangleFace(&result.shape2_face, m1, v0, v1, v2, self.scale_sign2);
            }
            self.collector.addHit(result);
        }
    };
}

/// 球对三角形的碰撞（不走 GJK：球心到三角形的最近点）。在形状 2 的坐标系里算。
pub fn CollideSphereVsTriangles(comptime Collector: type) type {
    return struct {
        settings: cd.CollideShapeSettings,
        collector: *Collector,
        scale2: Vec3,
        transform2: Mat4,
        sphere_center_in2: Vec3,
        radius: f32,
        radius_plus_sep_sq: f32,
        sub_shape_id1: SubShapeId,
        scale_sign2: f32,

        const Self = @This();

        /// 最近的特征（按顶点的位集）对应要是活动边的边
        const feature_to_edges = [7]u8{
            0b000, // 不会出现
            0b101, // v0：边 0 或 2
            0b011, // v1：边 0 或 1
            0b001, // v0 v1：边 0
            0b110, // v2：边 1 或 2
            0b100, // v0 v2：边 2
            0b010, // v1 v2：边 1
        };

        pub fn init(sphere: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, id1: SubShapeId, settings: cd.CollideShapeSettings, collector: *Collector) Self {
            std.debug.assert(scale_helpers.isUniform(@abs(scale1)));
            const radius = @abs(scale1[0]) * sphere.kind.sphere.radius;
            const rs = radius + settings.max_separation_distance;
            return .{
                .settings = settings,
                .collector = collector,
                .scale2 = scale2,
                .transform2 = m2,
                .sphere_center_in2 = m2.mulDirTransposed(m1.translationPart() - m2.translationPart()),
                .radius = radius,
                .radius_plus_sep_sq = rs * rs,
                .sub_shape_id1 = id1,
                .scale_sign2 = insideOutSign(scale2),
            };
        }

        pub fn collide(self: *Self, in0: Vec3, in1: Vec3, in2: Vec3, edges: u8, id2: SubShapeId) void {
            // 缩放并相对球心
            const c = self.sphere_center_in2;
            const v0 = self.scale2 * in0 - c;
            const v1 = self.scale2 * in1 - c;
            const v2 = self.scale2 * in2 - c;
            const tri_n = math.scale(math.cross(v1 - v0, v2 - v0), self.scale_sign2);
            const back_facing = math.dot(tri_n, v0) > 0;
            if (self.settings.back_face_mode == .ignore_back_faces and back_facing) return;
            const closest = geometry.closest_point.onTriangle(v0, v1, v2, false);
            const p2 = closest.point;
            const p2_len_sq = math.lengthSq(p2);
            if (p2_len_sq > self.radius_plus_sep_sq) return;
            const depth = self.radius - @sqrt(p2_len_sq);
            if (-depth >= self.collector.earlyOutFraction()) return;
            // 把形状 2 推出碰撞的方向：总是背离球心
            var axis = math.normalizeOr(p2, .{ 0, 1, 0 });
            const p1 = math.scale(axis, self.radius);
            std.debug.assert(closest.set != 0);
            if (self.settings.active_edge_mode == .collide_only_with_active and closest.set != 0b111 and
                edges & feature_to_edges[closest.set] == 0 and !math.isNearZero(tri_n, 1.0e-12))
            {
                // 见 active_edges.fixNormal：算出的轴对移动影响更小时保留
                const movement = self.transform2.mulDirTransposed(self.settings.active_edge_movement_direction);
                const new_axis = if (back_facing) tri_n else -tri_n;
                if (math.dot(movement, axis) * math.length(new_axis) >= math.dot(movement, new_axis)) axis = new_axis;
            }
            const m2 = self.transform2;
            var result: cd.CollideShapeResult = .{
                .contact_point_on1 = m2.mulPoint(c + p1),
                .contact_point_on2 = m2.mulPoint(c + p2),
                .penetration_axis = m2.mulDir(axis),
                .penetration_depth = depth,
                .sub_shape_id1 = self.sub_shape_id1,
                .sub_shape_id2 = id2,
                .body2 = self.collector.bodyId(),
            };
            // 球没有支撑面，只给三角形的
            if (self.settings.collect_faces_mode == .collect_faces) triangleFace(&result.shape2_face, m2, c + v0, c + v1, c + v2, self.scale_sign2);
            self.collector.addHit(result);
        }
    };
}

/// 凸形状扫向一个个三角形。cast 在三角形所属形状的质心坐标系里；m2 把结果变到世界。
pub fn CastConvexVsTriangles(comptime Collector: type) type {
    return struct {
        cast: cd.ShapeCast,
        settings: cd.ShapeCastSettings,
        transform2: Mat4,
        scale: Vec3,
        creator1: SubShapeIdCreator,
        collector: *Collector,
        scale_sign: f32,
        buf: cvx.Buffer = undefined,
        support: ?cvx.Support = null,

        const Self = @This();

        pub fn init(cast: cd.ShapeCast, settings: cd.ShapeCastSettings, scale: Vec3, m2: Mat4, creator1: SubShapeIdCreator, collector: *Collector) Self {
            std.debug.assert(cast.shape.isConvex());
            return .{ .cast = cast, .settings = settings, .transform2 = m2, .scale = scale, .creator1 = creator1, .collector = collector, .scale_sign = insideOutSign(scale) };
        }

        pub fn castTriangle(self: *Self, in0: Vec3, in1: Vec3, in2: Vec3, edges: u8, id2: SubShapeId) void {
            const v0 = self.scale * in0;
            const v1 = self.scale * in1;
            const v2 = self.scale * in2;
            const tri_n = math.scale(math.cross(v1 - v0, v2 - v0), self.scale_sign);
            const back_facing = math.dot(tri_n, self.cast.direction) > 0;
            if (self.settings.back_face_mode_triangles == .ignore_back_faces and back_facing) return;
            const triangle = triangleSupport(v0, v1, v2);
            if (self.support == null) {
                const mode: cvx.Mode = if (self.settings.use_shrunken_shape_and_convex_radius) .exclude_convex_radius else .default;
                self.support = self.cast.shape.convexSupport(mode, self.cast.scale, &self.buf);
            }
            const sup = &self.support.?;
            var epa: geometry.Epa = .{};
            var fraction = self.collector.earlyOutFraction();
            const hit = epa.castShape(self.cast.center_of_mass_start, self.cast.direction, self.settings.collision_tolerance, self.settings.penetration_tolerance, sup, &triangle, sup.convex_radius + self.settings.extra_convex_radius, 0, self.settings.return_deepest_point, &fraction) orelse return;
            var normal = hit.normal;
            if (self.settings.active_edge_mode == .collide_only_with_active and edges != all_edges and !math.isNearZero(tri_n, 1.0e-12)) {
                const movement = self.transform2.mulDirTransposed(self.settings.active_edge_movement_direction);
                normal = active_edges.fixNormal(v0, v1, v2, if (back_facing) tri_n else -tri_n, edges, hit.point_b, normal, movement);
            }
            const m2 = self.transform2;
            var result: cd.ShapeCastResult = .init(fraction, m2.mulPoint(hit.point_a), m2.mulPoint(hit.point_b), m2.mulDir(normal), back_facing, self.creator1.id, id2, self.collector.bodyId());
            if (fraction == 0 and -result.contact.penetration_depth >= self.collector.earlyOutFraction()) return;
            if (self.settings.collect_faces_mode == .collect_faces) {
                const t12 = self.cast.center_of_mass_start.postTranslated(math.scale(self.cast.direction, fraction));
                self.cast.shape.supportingFace(.empty, t12.mulDirTransposed(-normal), self.cast.scale, m2.mul(t12), &result.contact.shape1_face);
                triangleFace(&result.contact.shape2_face, m2, v0, v1, v2, self.scale_sign);
            }
            self.collector.addHit(result);
        }
    };
}

/// 球扫向一个个三角形（解析求交：平面 → 三条边的圆柱 → 三个顶点的球）。
pub fn CastSphereVsTriangles(comptime Collector: type) type {
    return struct {
        start: Vec3,
        direction: Vec3,
        radius: f32,
        settings: cd.ShapeCastSettings,
        transform2: Mat4,
        scale: Vec3,
        creator1: SubShapeIdCreator,
        collector: *Collector,
        scale_sign: f32,

        const Self = @This();

        pub fn init(cast: cd.ShapeCast, settings: cd.ShapeCastSettings, scale: Vec3, m2: Mat4, creator1: SubShapeIdCreator, collector: *Collector) Self {
            return .{
                .start = cast.center_of_mass_start.translationPart(),
                .direction = cast.direction,
                .radius = cast.shape.kind.sphere.radius * @abs(cast.scale[0]) + settings.extra_convex_radius,
                .settings = settings,
                .transform2 = m2,
                .scale = scale,
                .creator1 = creator1,
                .collector = collector,
                .scale_sign = insideOutSign(scale),
            };
        }

        fn addHit(self: *Self, back_facing: bool, id2: SubShapeId, fraction: f32, pa: Vec3, pb: Vec3, normal: Vec3) void {
            const m2 = self.transform2;
            // 球只有一个接触点，流形总是一个点，不收集面
            self.collector.addHit(cd.ShapeCastResult.init(fraction, m2.mulPoint(self.start + pa), m2.mulPoint(self.start + pb), m2.mulDir(normal), back_facing, self.creator1.id, id2, self.collector.bodyId()));
        }

        fn addHitActive(self: *Self, v0: Vec3, v1: Vec3, v2: Vec3, back_facing: bool, tri_n: Vec3, edges: u8, id2: SubShapeId, fraction: f32, pa: Vec3, pb: Vec3, normal_in: Vec3) void {
            var normal = normal_in;
            if (self.settings.active_edge_mode == .collide_only_with_active and edges != all_edges and !math.isNearZero(tri_n, 1.0e-12)) {
                const movement = self.transform2.mulDirTransposed(self.settings.active_edge_movement_direction);
                normal = active_edges.fixNormal(v0, v1, v2, if (back_facing) tri_n else -tri_n, edges, pb, normal_in, movement);
            }
            self.addHit(back_facing, id2, fraction, pa, pb, normal);
        }

        /// 从原点出发的射线打圆柱侧面（不管端盖），《Real-Time Collision Detection》5.3.7 的简化版。
        fn rayCylinder(dir: Vec3, a: Vec3, b: Vec3, radius: f32) f32 {
            const none = std.math.floatMax(f32);
            const axis = b - a;
            const start = -a;
            const s_axis = math.dot(start, axis);
            const d_axis = math.dot(dir, axis);
            const e_axis = s_axis + d_axis;
            if (s_axis < 0 and e_axis < 0) return none; // 全在 A 一侧
            const axis_len_sq = math.lengthSq(axis);
            if (s_axis > axis_len_sq and e_axis > axis_len_sq) return none; // 全在 B 一侧
            // x = start + dir·t 到轴的距离等于半径（b 该乘 2，改成把 a、c 除以 2）
            const qa = axis_len_sq * math.lengthSq(dir) - d_axis * d_axis;
            if (@abs(qa) < 1.0e-6) return none; // 和轴平行：要么 fraction = 0 就碰到，要么碰到顶点
            const qb = axis_len_sq * math.dot(start, dir) - d_axis * s_axis;
            const qc = axis_len_sq * (math.lengthSq(start) - radius * radius) - s_axis * s_axis;
            const det = math.differenceOfProducts(qb, qb, qa, qc);
            if (det < 0) return none;
            const t = -(qb + @sqrt(det)) / qa;
            if (t < 0 or t > 1) return none;
            const along = s_axis + t * d_axis;
            if (along < 0 or along > axis_len_sq) return none; // 在端点外，可能碰到顶点
            return t;
        }

        pub fn castTriangle(self: *Self, in0: Vec3, in1: Vec3, in2: Vec3, edges: u8, id2: SubShapeId) void {
            // 缩放并相对扫掠起点
            const v0 = self.scale * in0 - self.start;
            const v1 = self.scale * in1 - self.start;
            const v2 = self.scale * in2 - self.start;
            var tri_n = math.scale(math.cross(v1 - v0, v2 - v0), self.scale_sign);
            const tri_n_len = math.length(tri_n);
            const degenerate = tri_n_len < 1.0e-6;
            if (!degenerate) tri_n /= @as(Vec3, @splat(tri_n_len));
            const n_dot_d = math.dot(tri_n, self.direction);
            const back_facing = n_dot_d > 0;
            if (self.settings.back_face_mode_triangles == .ignore_back_faces and back_facing) return;
            const r = self.radius;

            // 球到三角形平面的距离不超过半径（退化三角形没法用平面，只看一开始是否相交）
            if (@abs(math.dot(v0, tri_n)) <= r or degenerate) {
                const q = geometry.closest_point.onTriangle(v0, v1, v2, false).point;
                const q_len_sq = math.lengthSq(q);
                if (q_len_sq <= r * r) {
                    const q_len = @sqrt(q_len_sq);
                    const depth = r - q_len;
                    if (-depth >= self.collector.earlyOutFraction()) return;
                    const normal: Vec3 = if (q_len > 0) q / @as(Vec3, @splat(q_len)) else .{ 0, 1, 0 };
                    self.addHitActive(v0, v1, v2, back_facing, tri_n, edges, id2, 0, q + math.scale(normal, depth), q, normal);
                    return;
                }
            } else {
                const abs_n_dot_d = @abs(n_dot_d);
                if (abs_n_dot_d > 1.0e-6) {
                    // 球上先碰到平面的点，和碰到的 fraction
                    const d = math.scale(tri_n, (if (n_dot_d < 0) @as(f32, -1) else 1) * r);
                    const plane_t = math.dot(v0 - d, tri_n) / n_dot_d;
                    // 扫掠之前就过了平面、或在扫掠 / 提前结束之后才碰到：不可能相交
                    if (plane_t * abs_n_dot_d < -r or plane_t >= self.collector.earlyOutFraction()) return;
                    // 只有在扫掠中（不是之前）碰到平面才能报内部命中
                    if (plane_t >= 0) {
                        const p = d + math.scale(self.direction, plane_t);
                        const c = geometry.closest_point.triangleCoords(v0 - p, v1 - p, v2 - p);
                        if (c.ok and c.u >= 0 and c.v >= 0 and c.w >= 0) {
                            // 内部点，不用看活动边
                            self.addHit(back_facing, id2, plane_t, p, p, if (back_facing) tri_n else -tri_n);
                            return;
                        }
                    }
                }
            }
            // 三条边和三个顶点
            const ray = geometry.ray;
            var fraction = rayCylinder(self.direction, v0, v1, r);
            fraction = @min(fraction, rayCylinder(self.direction, v1, v2, r));
            fraction = @min(fraction, rayCylinder(self.direction, v2, v0, r));
            fraction = @min(fraction, ray.raySphere(@splat(0), self.direction, v0, r));
            fraction = @min(fraction, ray.raySphere(@splat(0), self.direction, v1, r));
            fraction = @min(fraction, ray.raySphere(@splat(0), self.direction, v2, r));
            std.debug.assert(fraction >= 0);
            if (fraction < self.collector.earlyOutFraction()) {
                const p = math.scale(self.direction, fraction);
                const q = geometry.closest_point.onTriangle(v0 - p, v1 - p, v2 - p, false).point;
                // p 到三角形的距离应该是半径；很长的扫掠精度不够时 q 可能是 0，退化三角形没有法线就用扫掠方向
                const normal = math.normalizeOr(q, if (degenerate) self.direction else if (back_facing) tri_n else -tri_n);
                const pab = p + q;
                self.addHitActive(v0, v1, v2, back_facing, tri_n, edges, id2, fraction, pab, pab, normal);
            }
        }
    };
}
