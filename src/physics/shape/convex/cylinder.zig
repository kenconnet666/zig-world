//! 圆柱（沿 y 轴，中心在原点）。移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/CylinderShape.cpp（MIT）。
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

/// 顶面用 8 个顶点近似
const top_face = [8]Vec3{
    .{ 0.0, 1.0, 1.0 },
    .{ 0.707106769, 1.0, 0.707106769 },
    .{ 1.0, 1.0, 0.0 },
    .{ 0.707106769, 1.0, -0.707106769 },
    .{ 0.0, 1.0, -1.0 },
    .{ -0.707106769, 1.0, -0.707106769 },
    .{ -1.0, 1.0, 0.0 },
    .{ -0.707106769, 1.0, 0.707106769 },
};

pub const Cylinder = struct {
    half_height: f32,
    radius: f32,
    /// 不超过半高和半径
    convex_radius: f32,
    density: f32 = shape.default_density,
    material: shape.Material = 0,

    pub const Settings = struct {
        half_height: f32 = 0.5,
        radius: f32 = 0.5,
        convex_radius: f32 = settings.default_convex_radius,
        density: f32 = shape.default_density,
        material: shape.Material = 0,
    };

    pub fn init(s: Settings) error{ InvalidHeight, InvalidRadius, InvalidConvexRadius }!Cylinder {
        if (s.half_height < 0) return error.InvalidHeight;
        if (s.radius < 0) return error.InvalidRadius;
        if (s.convex_radius < 0) return error.InvalidConvexRadius;
        return .{
            .half_height = s.half_height,
            .radius = s.radius,
            .convex_radius = @min(s.convex_radius, @min(s.half_height, s.radius)),
            .density = s.density,
            .material = s.material,
        };
    }

    pub fn localBounds(self: *const Cylinder) Aabb {
        const e: Vec3 = .{ self.radius, self.half_height, self.radius };
        return .{ .min = -e, .max = e };
    }

    pub fn innerRadius(self: *const Cylinder) f32 {
        return @min(self.half_height, self.radius);
    }

    pub fn volume(self: *const Cylinder) f32 {
        return 2.0 * std.math.pi * self.half_height * self.radius * self.radius;
    }

    /// https://en.wikipedia.org/wiki/List_of_moments_of_inertia
    pub fn massProperties(self: *const Cylinder) MassProperties {
        const r2 = self.radius * self.radius;
        const height = 2 * self.half_height;
        const m = std.math.pi * r2 * height * self.density;
        const iy = r2 * m * 0.5;
        const ix = iy * 0.5 + m * height * height / 12.0;
        return .{ .mass = m, .inertia = Mat4.scaling(.{ ix, iy, ix }) };
    }

    pub fn surfaceNormal(self: *const Cylinder, p: Vec3) Vec3 {
        const xz: Vec3 = .{ p[0], 0, p[2] };
        const xz_len = math.length(xz);
        const to_curved = @abs(xz_len - self.radius);
        const to_cap = @abs(@abs(p[1]) - self.half_height);
        if (to_curved < to_cap) return xz / @as(Vec3, @splat(xz_len));
        return if (p[1] > 0) .{ 0, 1, 0 } else .{ 0, -1, 0 };
    }

    pub fn support(self: *const Cylinder, mode: cvx.Mode, scale: Vec3, _: *cvx.Buffer) cvx.Support {
        const a = @abs(scale);
        const h = a[1] * self.half_height;
        const r = a[0] * self.radius;
        return switch (mode) {
            .include_convex_radius, .default => .{ .geom = .{ .cylinder = .{ .half_height = h, .radius = r } } },
            .exclude_convex_radius => blk: {
                const cr = scale_helpers.scaleConvexRadius(self.convex_radius, scale);
                break :blk .{ .geom = .{ .cylinder = .{ .half_height = h - cr, .radius = r - cr } }, .convex_radius = cr };
            },
        };
    }

    pub fn supportingFace(self: *const Cylinder, dir: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
        const a = @abs(scale);
        const h = a[1] * self.half_height;
        const r = a[0] * self.radius;
        const x = dir[0];
        const y = dir[1];
        const z = dir[2];
        const xz_sq = x * x + z * z;
        const y_sq = y * y;
        if (xz_sq > y_sq) {
            // 侧面：一条竖线
            const f = -r / @sqrt(xz_sq);
            out.append(m.mulPoint(.{ x * f, h, z * f }));
            out.append(m.mulPoint(.{ x * f, -h, z * f }));
            return;
        }
        // 顶面或底面。dir 偏离竖直超过 5° 时转一下，让一个顶点正对 dir 在 xz 平面上的投影（这样总有一个顶点在最深处）
        var t = m;
        if (xz_sq > 0.00765427 * y_sq) {
            const inv = 1 / @sqrt(xz_sq);
            const bx: math.Vec4 = .{ x * inv, 0, z * inv, 0 };
            const basis: Mat4 = .{ .cols = .{ bx, .{ 0, 1, 0, 0 }, .{ -bx[2], 0, bx[0], 0 }, .{ 0, 0, 0, 1 } } };
            t = t.mul(basis);
        }
        const mult: Vec3 = if (y < 0) .{ r, h, r } else .{ -r, -h, r };
        t = t.mul(Mat4.scaling(mult));
        for (top_face) |v| out.append(t.mulPoint(v));
    }

    pub fn castRay(self: *const Cylinder, ray: query.RayCast, fraction: *f32) bool {
        const f = ray_mod.rayCylinder(ray.origin, ray.direction, self.half_height, self.radius);
        if (f < fraction.*) {
            fraction.* = f;
            return true;
        }
        return false;
    }

    pub fn collidePoint(self: *const Cylinder, p: Vec3) bool {
        return @abs(p[1]) <= self.half_height and p[0] * p[0] + p[2] * p[2] <= self.radius * self.radius;
    }

    pub fn isValidScale(_: *const Cylinder, scale: Vec3) bool {
        return !scale_helpers.isZero(scale) and scale_helpers.isUniformXZ(@abs(scale));
    }

    pub fn makeScaleValid(_: *const Cylinder, scale: Vec3) Vec3 {
        const s = scale_helpers.makeNonZero(scale);
        return math.sign(s) * scale_helpers.makeUniformXZ(@abs(s));
    }
};
