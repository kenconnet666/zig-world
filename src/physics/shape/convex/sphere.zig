//! 球（中心在原点）。移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/SphereShape.cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const ray_mod = @import("../../geometry/ray.zig");
const scale_helpers = @import("../scale.zig");
const MassProperties = @import("../mass.zig").MassProperties;
const query = @import("../query.zig");
const cvx = @import("support.zig");
const shape = @import("../shape.zig");
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;

pub const Sphere = struct {
    radius: f32,
    density: f32 = shape.default_density,
    material: shape.Material = 0,

    pub const Settings = struct {
        radius: f32 = 0.5,
        density: f32 = shape.default_density,
        material: shape.Material = 0,
    };

    pub fn init(s: Settings) error{InvalidRadius}!Sphere {
        if (!(s.radius > 0)) return error.InvalidRadius;
        return .{ .radius = s.radius, .density = s.density, .material = s.material };
    }

    /// 只支持等比缩放，取 x 分量。
    fn scaledRadius(self: *const Sphere, scale: Vec3) f32 {
        return @abs(scale[0]) * self.radius;
    }

    pub fn localBounds(self: *const Sphere) Aabb {
        return .fromCenterHalf(@splat(0), @splat(self.radius));
    }

    pub fn worldBounds(self: *const Sphere, m: Mat4, scale: Vec3) Aabb {
        return .fromCenterHalf(m.translationPart(), @splat(self.scaledRadius(scale)));
    }

    pub fn innerRadius(self: *const Sphere) f32 {
        return self.radius;
    }

    pub fn volume(self: *const Sphere) f32 {
        return 4.0 / 3.0 * std.math.pi * self.radius * self.radius * self.radius;
    }

    pub fn massProperties(self: *const Sphere) MassProperties {
        const r2 = self.radius * self.radius;
        const m = (4.0 / 3.0 * std.math.pi) * self.radius * r2 * self.density;
        return .{ .mass = m, .inertia = Mat4.scaling(@splat(0.4 * m * r2)) };
    }

    pub fn surfaceNormal(_: *const Sphere, p: Vec3) Vec3 {
        const len = math.length(p);
        return if (len != 0) p / @as(Vec3, @splat(len)) else .{ 0, 1, 0 };
    }

    pub fn support(self: *const Sphere, mode: cvx.Mode, scale: Vec3, _: *cvx.Buffer) cvx.Support {
        const r = self.scaledRadius(scale);
        return switch (mode) {
            .include_convex_radius => .{ .geom = .{ .sphere = r } },
            .exclude_convex_radius, .default => .{ .geom = .origin, .convex_radius = r },
        };
    }

    pub fn castRay(self: *const Sphere, ray: query.RayCast, fraction: *f32) bool {
        const f = ray_mod.raySphere(ray.origin, ray.direction, @splat(0), self.radius);
        if (f < fraction.*) {
            fraction.* = f;
            return true;
        }
        return false;
    }

    pub fn castRayAll(self: *const Sphere, ray: query.RayCast, rs: query.RayCastSettings, collector: anytype, base: query.RayCastResult) void {
        const r = ray_mod.raySphereRange(ray.origin, ray.direction, @splat(0), self.radius);
        // 要相交、射线终点在球里或穿过球、起点在提前结束的位置之前
        if (r.n == 0 or r.max < 0 or r.min >= collector.earlyOutFraction()) return;
        var hit = base;
        if (rs.treat_convex_as_solid or r.min > 0) {
            hit.fraction = @max(0, r.min);
            collector.addHit(hit);
        }
        if (rs.back_face_mode_convex == .collide_with_back_faces and r.n > 1 and r.max < collector.earlyOutFraction()) {
            hit.fraction = r.max;
            collector.addHit(hit);
        }
    }

    pub fn collidePoint(self: *const Sphere, p: Vec3) bool {
        return math.lengthSq(p) <= self.radius * self.radius;
    }

    pub fn isValidScale(_: *const Sphere, scale: Vec3) bool {
        return !scale_helpers.isZero(scale) and scale_helpers.isUniform(@abs(scale));
    }

    pub fn makeScaleValid(_: *const Sphere, scale: Vec3) Vec3 {
        const s = scale_helpers.makeNonZero(scale);
        return math.sign(s) * scale_helpers.makeUniform(@abs(s));
    }
};
