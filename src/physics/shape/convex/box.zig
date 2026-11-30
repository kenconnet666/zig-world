//! 盒子（中心在原点，轴对齐）。移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/BoxShape.cpp（MIT）。
const std = @import("std");
const math = @import("math");
const ray_mod = @import("../../geometry/ray.zig");
const Face = @import("../../geometry/convex_support.zig").Face;
const settings = @import("../../settings.zig");
const scale_helpers = @import("../scale.zig");
const MassProperties = @import("../mass.zig").MassProperties;
const query = @import("../query.zig");
const cvx = @import("support.zig");
const shape = @import("../shape.zig");
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;

pub const Box = struct {
    half_extent: Vec3,
    /// 不超过最短的半长
    convex_radius: f32,
    density: f32 = shape.default_density,
    material: shape.Material = 0,

    pub const Settings = struct {
        half_extent: Vec3 = @splat(0.5),
        convex_radius: f32 = settings.default_convex_radius,
        density: f32 = shape.default_density,
        material: shape.Material = 0,
    };

    pub fn init(s: Settings) error{ InvalidHalfExtent, InvalidConvexRadius }!Box {
        if (math.reduceMin(s.half_extent) < 0) return error.InvalidHalfExtent;
        if (s.convex_radius < 0) return error.InvalidConvexRadius;
        return .{
            .half_extent = s.half_extent,
            .convex_radius = @min(s.convex_radius, math.reduceMin(s.half_extent)),
            .density = s.density,
            .material = s.material,
        };
    }

    pub fn localBounds(self: *const Box) Aabb {
        return .{ .min = -self.half_extent, .max = self.half_extent };
    }

    pub fn innerRadius(self: *const Box) f32 {
        return math.reduceMin(self.half_extent);
    }

    pub fn volume(self: *const Box) f32 {
        return self.localBounds().volume();
    }

    pub fn massProperties(self: *const Box) MassProperties {
        return .solidBox(math.scale(self.half_extent, 2), self.density);
    }

    /// 离哪个面最近就是哪个面的法线。
    pub fn surfaceNormal(self: *const Box, p: Vec3) Vec3 {
        const i = math.minComponentIndex(@abs(@abs(p) - self.half_extent));
        const pa: [3]f32 = p;
        var n = [3]f32{ 0, 0, 0 };
        n[i] = if (pa[i] > 0) 1 else -1;
        return n;
    }

    pub fn support(self: *const Box, mode: cvx.Mode, scale: Vec3, _: *cvx.Buffer) cvx.Support {
        const half = @abs(scale) * self.half_extent;
        return switch (mode) {
            .include_convex_radius, .default => .{ .geom = .{ .box = half } },
            .exclude_convex_radius => blk: {
                const r = scale_helpers.scaleConvexRadius(self.convex_radius, scale);
                break :blk .{ .geom = .{ .box = half - @as(Vec3, @splat(r)) }, .convex_radius = r };
            },
        };
    }

    pub fn supportingFace(self: *const Box, dir: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
        const half = @abs(scale) * self.half_extent;
        const box: Aabb = .{ .min = -half, .max = half };
        for (box.supportingFace(dir)) |v| out.append(m.mulPoint(v));
    }

    pub fn castRay(self: *const Box, ray: query.RayCast, fraction: *f32) bool {
        const f = @max(ray_mod.rayAabb(ray.origin, .init(ray.direction), -self.half_extent, self.half_extent), 0);
        if (f < fraction.*) {
            fraction.* = f;
            return true;
        }
        return false;
    }

    pub fn castRayAll(self: *const Box, ray: query.RayCast, rs: query.RayCastSettings, collector: anytype, base: query.RayCastResult) void {
        const r = ray_mod.rayAabbRange(ray.origin, .init(ray.direction), -self.half_extent, self.half_extent);
        if (r.min > r.max or r.max < 0 or r.min >= collector.earlyOutFraction()) return;
        var hit = base;
        if (rs.treat_convex_as_solid or r.min > 0) {
            hit.fraction = @max(0, r.min);
            collector.addHit(hit);
        }
        if (rs.back_face_mode_convex == .collide_with_back_faces and r.max < collector.earlyOutFraction()) {
            hit.fraction = r.max;
            collector.addHit(hit);
        }
    }

    pub fn collidePoint(self: *const Box, p: Vec3) bool {
        return @reduce(.And, @abs(p) <= self.half_extent);
    }
};
