//! 胶囊（沿 y 轴，中心在原点）。移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/CapsuleShape.cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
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

pub const Capsule = struct {
    /// 中间圆柱部分的半高
    half_height: f32,
    radius: f32,
    density: f32 = shape.default_density,
    material: shape.Material = 0,

    pub const Settings = struct {
        half_height: f32 = 0.5,
        radius: f32 = 0.5,
        density: f32 = shape.default_density,
        material: shape.Material = 0,
    };

    pub fn init(s: Settings) error{ InvalidHeight, InvalidRadius }!Capsule {
        if (!(s.half_height > 0)) return error.InvalidHeight;
        if (!(s.radius > 0)) return error.InvalidRadius;
        return .{ .half_height = s.half_height, .radius = s.radius, .density = s.density, .material = s.material };
    }

    pub fn localBounds(self: *const Capsule) Aabb {
        const e: Vec3 = .{ self.radius, self.radius + self.half_height, self.radius };
        return .{ .min = -e, .max = e };
    }

    pub fn worldBounds(self: *const Capsule, m: Mat4, scale: Vec3) Aabb {
        const s = @abs(scale[0]);
        const e: Vec3 = @splat(s * self.radius);
        const h: Vec3 = .{ 0, s * self.half_height, 0 };
        const p1 = m.mulPoint(-h);
        const p2 = m.mulPoint(h);
        return .{ .min = @min(p1, p2) - e, .max = @max(p1, p2) + e };
    }

    pub fn innerRadius(self: *const Capsule) f32 {
        return self.radius;
    }

    pub fn volume(self: *const Capsule) f32 {
        const r = self.radius;
        return 4.0 / 3.0 * std.math.pi * r * r * r + 2.0 * std.math.pi * self.half_height * r * r;
    }

    /// https://www.gamedev.net/resources/_/technical/math-and-physics/capsule-inertia-tensor-r3856
    ///（式 14 的 Ixx、Izz 里 H²/2 应为 H²/4，式 12 是对的）。
    pub fn massProperties(self: *const Capsule) MassProperties {
        const r = self.radius;
        const r2 = r * r;
        const height = 2 * self.half_height;
        const cylinder_mass = std.math.pi * height * r2 * self.density;
        const hemisphere_mass = (2.0 * std.math.pi / 3.0) * r2 * r * self.density;
        const height_sq = height * height;
        var inertia_y = r2 * cylinder_mass * 0.5;
        var inertia_xz = inertia_y * 0.5 + cylinder_mass * height_sq / 12.0;
        const t = hemisphere_mass * 4.0 * r2 / 5.0;
        inertia_y += t;
        inertia_xz += t + hemisphere_mass * (0.5 * height_sq + 0.75 * height * r);
        return .{ .mass = cylinder_mass + 2 * hemisphere_mass, .inertia = Mat4.scaling(.{ inertia_xz, inertia_y, inertia_xz }) };
    }

    pub fn surfaceNormal(self: *const Capsule, p: Vec3) Vec3 {
        if (p[1] > self.half_height) return math.normalize(p - Vec3{ 0, self.half_height, 0 });
        if (p[1] < -self.half_height) return math.normalize(p + Vec3{ 0, self.half_height, 0 });
        return math.normalizeOr(Vec3{ p[0], 0, p[2] }, .{ 1, 0, 0 });
    }

    pub fn support(self: *const Capsule, mode: cvx.Mode, scale: Vec3, _: *cvx.Buffer) cvx.Support {
        const s = @abs(scale[0]);
        const h = s * self.half_height;
        const r = s * self.radius;
        return switch (mode) {
            .include_convex_radius => .{ .geom = .{ .capsule = .{ .half_height = h, .radius = r } } },
            .exclude_convex_radius, .default => .{ .geom = .{ .segment = h }, .convex_radius = r },
        };
    }

    /// 侧面接触时返回一条线（上下两球的支撑点），两端接触时只有一个点，什么都不返回。
    pub fn supportingFace(self: *const Capsule, dir: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
        const horizontal: Vec3 = .{ dir[0], 0, dir[2] };
        const len = math.length(horizontal);
        if (len == 0) return;
        const s = @abs(scale[0]);
        const h: Vec3 = .{ 0, s * self.half_height, 0 };
        const sup = math.scale(horizontal, s * self.radius / len);
        const top = h - sup;
        const bottom = -h - sup;
        // dir 没归一：不等式两边都乘了 |dir|
        if (@abs(math.dot(top, dir) - math.dot(bottom, dir)) < settings.capsule_projection_slop * math.length(dir)) {
            out.append(m.mulPoint(top));
            out.append(m.mulPoint(bottom));
        }
    }

    pub fn castRay(self: *const Capsule, ray: query.RayCast, fraction: *f32) bool {
        const f = ray_mod.rayCapsule(ray.origin, ray.direction, self.half_height, self.radius);
        if (f < fraction.*) {
            fraction.* = f;
            return true;
        }
        return false;
    }

    pub fn collidePoint(self: *const Capsule, p: Vec3) bool {
        const r2 = self.radius * self.radius;
        const dy = @abs(p[1]) - self.half_height;
        const xz_sq = p[0] * p[0] + p[2] * p[2];
        return xz_sq + dy * dy <= r2 or (dy <= 0 and xz_sq <= r2);
    }

    pub fn isValidScale(_: *const Capsule, scale: Vec3) bool {
        return !scale_helpers.isZero(scale) and scale_helpers.isUniform(@abs(scale));
    }

    pub fn makeScaleValid(_: *const Capsule, scale: Vec3) Vec3 {
        const s = scale_helpers.makeNonZero(scale);
        return math.sign(s) * scale_helpers.makeUniform(@abs(s));
    }
};
