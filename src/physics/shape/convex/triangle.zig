//! 单个三角形（可以带凸半径）。通常只在单独和一个三角形碰撞时用，网格里的三角形不走这里。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/TriangleShape.cpp（MIT）。
const std = @import("std");
const math = @import("math");
const ray_mod = @import("../../geometry/ray.zig");
const Face = @import("../../geometry/convex_support.zig").Face;
const scale_helpers = @import("../scale.zig");
const MassProperties = @import("../mass.zig").MassProperties;
const query = @import("../query.zig");
const cvx = @import("support.zig");
const shape = @import("../shape.zig");
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;

pub const Triangle = struct {
    v: [3]Vec3,
    convex_radius: f32 = 0,
    density: f32 = shape.default_density,
    material: shape.Material = 0,

    pub const Settings = struct {
        v: [3]Vec3 = .{ .{ 0, 0, 0 }, .{ 0, 0, 1 }, .{ 1, 0, 0 } },
        convex_radius: f32 = 0,
        density: f32 = shape.default_density,
        material: shape.Material = 0,
    };

    pub fn init(s: Settings) error{InvalidConvexRadius}!Triangle {
        if (s.convex_radius < 0) return error.InvalidConvexRadius;
        return .{ .v = s.v, .convex_radius = s.convex_radius, .density = s.density, .material = s.material };
    }

    pub fn localBounds(self: *const Triangle) Aabb {
        return Aabb.fromTwoPoints(self.v[0], self.v[1]).addPoint(self.v[2]).expanded(@splat(self.convex_radius));
    }

    pub fn worldBounds(self: *const Triangle, m: Mat4, scale: Vec3) Aabb {
        const a = m.mulPoint(scale * self.v[0]);
        const b = m.mulPoint(scale * self.v[1]);
        const c = m.mulPoint(scale * self.v[2]);
        // 上游用 scale · 半径扩展，缩放为负时会变成收缩；这里取绝对值
        return Aabb.fromTwoPoints(a, b).addPoint(c).expanded(math.scale(@abs(scale), self.convex_radius));
    }

    pub fn innerRadius(self: *const Triangle) f32 {
        return self.convex_radius;
    }

    pub fn volume(_: *const Triangle) f32 {
        return 0;
    }

    /// 三角形没有体积，返回无效的质量（要当动态物体用得自己给质量）。
    pub fn massProperties(_: *const Triangle) MassProperties {
        return .{};
    }

    pub fn surfaceNormal(self: *const Triangle, _: Vec3) Vec3 {
        return math.normalizeOr(math.cross(self.v[1] - self.v[0], self.v[2] - self.v[0]), .{ 0, 1, 0 });
    }

    /// 注意（和上游一致）：去掉半径时 convex_radius 是 0；含半径 / 默认时支撑点已含半径，convex_radius 仍是半径。
    pub fn support(self: *const Triangle, mode: cvx.Mode, scale: Vec3, _: *cvx.Buffer) cvx.Support {
        const v: [3]Vec3 = .{ scale * self.v[0], scale * self.v[1], scale * self.v[2] };
        if (mode != .exclude_convex_radius and self.convex_radius > 0)
            return .{ .geom = .{ .rounded_triangle = .{ .v = v, .radius = self.convex_radius } }, .convex_radius = self.convex_radius };
        return .{ .geom = .{ .triangle = v } };
    }

    pub fn supportingFace(self: *const Triangle, _: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
        const t = m.mul(Mat4.scaling(scale));
        out.append(t.mulPoint(self.v[0]));
        // 缩放把三角形内外翻转时交换绕序
        if (scale_helpers.isInsideOut(scale)) {
            out.append(t.mulPoint(self.v[2]));
            out.append(t.mulPoint(self.v[1]));
        } else {
            out.append(t.mulPoint(self.v[1]));
            out.append(t.mulPoint(self.v[2]));
        }
    }

    pub fn castRay(self: *const Triangle, ray: query.RayCast, fraction: *f32) bool {
        const f = ray_mod.rayTriangle(ray.origin, ray.direction, self.v[0], self.v[1], self.v[2]);
        if (f < fraction.*) {
            fraction.* = f;
            return true;
        }
        return false;
    }

    pub fn castRayAll(self: *const Triangle, ray: query.RayCast, rs: query.RayCastSettings, collector: anytype, base: query.RayCastResult) void {
        if (rs.back_face_mode_triangles == .ignore_back_faces and math.dot(math.cross(self.v[1] - self.v[0], self.v[2] - self.v[0]), ray.direction) > 0) return;
        const f = ray_mod.rayTriangle(ray.origin, ray.direction, self.v[0], self.v[1], self.v[2]);
        if (f < collector.earlyOutFraction()) {
            var hit = base;
            hit.fraction = f;
            collector.addHit(hit);
        }
    }

    /// 点不可能在三角形里面。
    pub fn collidePoint(_: *const Triangle, _: Vec3) bool {
        return false;
    }

    pub fn isValidScale(self: *const Triangle, scale: Vec3) bool {
        return !scale_helpers.isZero(scale) and (self.convex_radius == 0 or scale_helpers.isUniform(@abs(scale)));
    }

    pub fn makeScaleValid(self: *const Triangle, scale: Vec3) Vec3 {
        const s = scale_helpers.makeNonZero(scale);
        if (self.convex_radius == 0) return s;
        return math.sign(s) * scale_helpers.makeUniform(@abs(s));
    }
};
