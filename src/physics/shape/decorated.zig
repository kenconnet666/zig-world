//! 装饰形状：包一个内层形状，加缩放、旋转平移或偏移质心。都不占子形状编号的位，查询换算坐标后交给内层。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/DecoratedShape.cpp、ScaledShape.cpp、RotatedTranslatedShape.cpp、
//! OffsetCenterOfMassShape.cpp（MIT）。
//! 和上游不同（自己定的）：
//! - 设置里直接给内层形状（`*Shape`，建的时候 acquire、释放时 release），不在设置里嵌套内层的设置；
//! - 三种形状都给出 `innerFrame`（内层形状的缩放和相对的变换），世界包围盒、支撑面和碰撞 / 扫掠的拆包
//!   （collision/collide.zig 的分派）都用它，不再每种写一遍。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const MassProperties = @import("mass.zig").MassProperties;
const query = @import("query.zig");
const scale_helpers = @import("scale.zig");
const shape = @import("shape.zig");
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Quat = math.Quat;
const Aabb = math.Aabb;
const Face = geometry.convex_support.Face;
const Shape = shape.Shape;
const SubShapeId = query.SubShapeId;
const SubShapeIdCreator = query.SubShapeIdCreator;

/// 装饰形状里的内层形状：缩放 scale 下的装饰形状 = 缩放 frame.scale 下的内层形状、再经 frame.local 变换。
pub const InnerFrame = struct {
    shape: *const Shape,
    /// 内层形状本地的缩放
    scale: Vec3,
    /// 内层质心坐标系 → 装饰形状质心坐标系（只旋转平移）
    local: Mat4,
};

/// 三种装饰形状共用的部分
fn Common(comptime Self: type) type {
    return struct {
        pub const has_sub_shapes = true;

        pub fn deinit(self: *Self, _: Allocator) void {
            self.inner.release();
            self.* = undefined;
        }
        pub fn material(self: *const Self, id: SubShapeId) shape.Material {
            return self.inner.material(id);
        }
        pub fn subShapeIdBits(self: *const Self) u6 {
            return self.inner.subShapeIdBits();
        }
        pub fn worldBounds(self: *const Self, m: Mat4, scale: Vec3) Aabb {
            const f = self.innerFrame(scale);
            return f.shape.worldBounds(m.mul(f.local), f.scale);
        }
        pub fn supportingFace(self: *const Self, id: SubShapeId, dir: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
            const f = self.innerFrame(scale);
            f.shape.supportingFace(id, f.local.mulDirTransposed(dir), f.scale, m.mul(f.local), out);
        }
        pub fn castRay(self: *const Self, _: *const Shape, ray: query.RayCast, creator: SubShapeIdCreator, hit: *query.RayCastResult) bool {
            return self.inner.castRay(self.rayToInner(ray), creator, hit);
        }
        pub fn castRayAll(self: *const Self, s: *const Shape, ray: query.RayCast, rs: query.RayCastSettings, creator: SubShapeIdCreator, collector: anytype, filter: anytype) void {
            if (!filter.shouldCollide(s, creator.id)) return;
            self.inner.castRayAll(self.rayToInner(ray), rs, creator, collector, filter);
        }
        pub fn collidePoint(self: *const Self, s: *const Shape, p: Vec3, creator: SubShapeIdCreator, collector: anytype, filter: anytype) void {
            if (!filter.shouldCollide(s, creator.id)) return;
            self.inner.collidePoint(self.pointToInner(p), creator, collector, filter);
        }
    };
}

pub const Scaled = struct {
    inner: *Shape,
    /// 内层形状本地的缩放（相对它的质心）
    scale: Vec3,

    pub const Settings = struct {
        inner: *Shape,
        scale: Vec3 = @splat(1),
    };

    const C = Common(Scaled);
    pub const has_sub_shapes = C.has_sub_shapes;
    pub const deinit = C.deinit;
    pub const material = C.material;
    pub const subShapeIdBits = C.subShapeIdBits;
    pub const worldBounds = C.worldBounds;
    pub const supportingFace = C.supportingFace;
    pub const castRay = C.castRay;
    pub const castRayAll = C.castRayAll;
    pub const collidePoint = C.collidePoint;

    pub fn init(s: Settings) error{ZeroScale}!Scaled {
        if (scale_helpers.isZero(s.scale)) return error.ZeroScale;
        return .{ .inner = s.inner.acquire(), .scale = s.scale };
    }

    pub fn innerFrame(self: *const Scaled, scale: Vec3) InnerFrame {
        return .{ .shape = self.inner, .scale = scale * self.scale, .local = Mat4.identity };
    }
    fn rayToInner(self: *const Scaled, ray: query.RayCast) query.RayCast {
        const inv = @as(Vec3, @splat(1)) / self.scale;
        return .{ .origin = inv * ray.origin, .direction = inv * ray.direction };
    }
    fn pointToInner(self: *const Scaled, p: Vec3) Vec3 {
        return p / self.scale;
    }

    pub fn centerOfMass(self: *const Scaled) Vec3 {
        return self.scale * self.inner.centerOfMass();
    }
    pub fn localBounds(self: *const Scaled) Aabb {
        return self.inner.localBounds().scaled(self.scale);
    }
    pub fn innerRadius(self: *const Scaled) f32 {
        return math.reduceMin(@abs(self.scale)) * self.inner.innerRadius();
    }
    pub fn volume(self: *const Scaled) f32 {
        return @abs(self.scale[0] * self.scale[1] * self.scale[2]) * self.inner.volume();
    }
    pub fn massProperties(self: *const Scaled) MassProperties {
        var p = self.inner.massProperties();
        p.scale(self.scale);
        return p;
    }
    /// 法线按缩放矩阵的逆转置变换：对角阵就是除以缩放再归一
    pub fn surfaceNormal(self: *const Scaled, id: SubShapeId, p: Vec3) Vec3 {
        return math.normalize(self.inner.surfaceNormal(id, p / self.scale) / self.scale);
    }
    pub fn isValidScale(self: *const Scaled, scale: Vec3) bool {
        return self.inner.isValidScale(scale * self.scale);
    }
    pub fn makeScaleValid(self: *const Scaled, scale: Vec3) Vec3 {
        return self.inner.makeScaleValid(self.scale * scale) / self.scale;
    }
};

pub const RotatedTranslated = struct {
    inner: *Shape,
    /// 内层质心和这个形状的质心重合（见 init），相对只有旋转
    rotation: Quat,
    center_of_mass: Vec3,
    rotation_is_identity: bool,

    pub const Settings = struct {
        inner: *Shape,
        position: Vec3 = @splat(0),
        rotation: Quat = .identity,
    };

    const C = Common(RotatedTranslated);
    pub const has_sub_shapes = C.has_sub_shapes;
    pub const deinit = C.deinit;
    pub const material = C.material;
    pub const subShapeIdBits = C.subShapeIdBits;
    pub const worldBounds = C.worldBounds;
    pub const supportingFace = C.supportingFace;
    pub const castRay = C.castRay;
    pub const castRayAll = C.castRayAll;
    pub const collidePoint = C.collidePoint;

    pub fn init(s: Settings) error{}!RotatedTranslated {
        return .{
            .inner = s.inner.acquire(),
            .rotation = s.rotation,
            .center_of_mass = s.position + s.rotation.rotate(s.inner.centerOfMass()),
            .rotation_is_identity = s.rotation.approxEq(.identity, 1.0e-6),
        };
    }

    pub fn innerFrame(self: *const RotatedTranslated, scale: Vec3) InnerFrame {
        return .{ .shape = self.inner, .scale = self.transformScale(scale), .local = Mat4.fromQuat(self.rotation) };
    }
    /// 缩放搬到内层形状的本地坐标（不等比又有旋转时要转一下）
    pub fn transformScale(self: *const RotatedTranslated, scale: Vec3) Vec3 {
        if (self.rotation_is_identity or scale_helpers.isUniform(scale)) return scale;
        return scale_helpers.rotate(self.rotation, scale);
    }
    fn rayToInner(self: *const RotatedTranslated, ray: query.RayCast) query.RayCast {
        const inv = self.rotation.conjugate();
        return .{ .origin = inv.rotate(ray.origin), .direction = inv.rotate(ray.direction) };
    }
    fn pointToInner(self: *const RotatedTranslated, p: Vec3) Vec3 {
        return self.rotation.conjugate().rotate(p);
    }

    pub fn centerOfMass(self: *const RotatedTranslated) Vec3 {
        return self.center_of_mass;
    }
    pub fn localBounds(self: *const RotatedTranslated) Aabb {
        return self.inner.localBounds().transformed(Mat4.fromQuat(self.rotation));
    }
    pub fn innerRadius(self: *const RotatedTranslated) f32 {
        return self.inner.innerRadius();
    }
    pub fn volume(self: *const RotatedTranslated) f32 {
        return self.inner.volume();
    }
    pub fn massProperties(self: *const RotatedTranslated) MassProperties {
        var p = self.inner.massProperties();
        p.rotate(Mat4.fromQuat(self.rotation));
        return p;
    }
    pub fn surfaceNormal(self: *const RotatedTranslated, id: SubShapeId, p: Vec3) Vec3 {
        return self.rotation.rotate(self.inner.surfaceNormal(id, self.pointToInner(p)));
    }
    pub fn isValidScale(self: *const RotatedTranslated, scale: Vec3) bool {
        if (scale_helpers.isZero(scale)) return false;
        if (self.rotation_is_identity or scale_helpers.isUniform(scale)) return self.inner.isValidScale(scale);
        if (!scale_helpers.canBeRotated(self.rotation, scale)) return false;
        return self.inner.isValidScale(scale_helpers.rotate(self.rotation, scale));
    }
    pub fn makeScaleValid(self: *const RotatedTranslated, scale_in: Vec3) Vec3 {
        const scale = scale_helpers.makeNonZero(scale_in);
        if (self.rotation_is_identity or scale_helpers.isUniform(scale)) return self.inner.makeScaleValid(scale);
        if (scale_helpers.canBeRotated(self.rotation, scale))
            return scale_helpers.rotate(self.rotation.conjugate(), self.inner.makeScaleValid(scale_helpers.rotate(self.rotation, scale)));
        // 转不过去：退成等比（保留各轴符号；符号也转不过去就只保留 x 的符号）
        const abs_uniform = scale_helpers.makeUniform(@abs(scale));
        const uniform = math.sign(scale) * abs_uniform;
        if (scale_helpers.canBeRotated(self.rotation, uniform)) return uniform;
        return math.scale(abs_uniform, if (scale[0] < 0) -1 else 1);
    }
};

pub const OffsetCenterOfMass = struct {
    inner: *Shape,
    /// 质心相对内层质心的偏移
    offset: Vec3,

    pub const Settings = struct {
        inner: *Shape,
        offset: Vec3 = @splat(0),
    };

    const C = Common(OffsetCenterOfMass);
    pub const has_sub_shapes = C.has_sub_shapes;
    pub const deinit = C.deinit;
    pub const material = C.material;
    pub const subShapeIdBits = C.subShapeIdBits;
    pub const worldBounds = C.worldBounds;
    pub const supportingFace = C.supportingFace;
    pub const castRay = C.castRay;
    pub const castRayAll = C.castRayAll;
    pub const collidePoint = C.collidePoint;

    pub fn init(s: Settings) error{}!OffsetCenterOfMass {
        return .{ .inner = s.inner.acquire(), .offset = s.offset };
    }

    pub fn innerFrame(self: *const OffsetCenterOfMass, scale: Vec3) InnerFrame {
        return .{ .shape = self.inner, .scale = scale, .local = Mat4.translation(-scale * self.offset) };
    }
    fn rayToInner(self: *const OffsetCenterOfMass, ray: query.RayCast) query.RayCast {
        return .{ .origin = ray.origin + self.offset, .direction = ray.direction };
    }
    fn pointToInner(self: *const OffsetCenterOfMass, p: Vec3) Vec3 {
        return p + self.offset;
    }

    pub fn centerOfMass(self: *const OffsetCenterOfMass) Vec3 {
        return self.inner.centerOfMass() + self.offset;
    }
    pub fn localBounds(self: *const OffsetCenterOfMass) Aabb {
        return self.inner.localBounds().translated(-self.offset);
    }
    pub fn innerRadius(self: *const OffsetCenterOfMass) f32 {
        return self.inner.innerRadius();
    }
    pub fn volume(self: *const OffsetCenterOfMass) f32 {
        return self.inner.volume();
    }
    /// 平行轴定理：绕新质心的惯性
    pub fn massProperties(self: *const OffsetCenterOfMass) MassProperties {
        var p = self.inner.massProperties();
        p.translate(self.offset);
        return p;
    }
    pub fn surfaceNormal(self: *const OffsetCenterOfMass, id: SubShapeId, p: Vec3) Vec3 {
        return self.inner.surfaceNormal(id, self.pointToInner(p));
    }
    pub fn isValidScale(self: *const OffsetCenterOfMass, scale: Vec3) bool {
        return self.inner.isValidScale(scale);
    }
    pub fn makeScaleValid(self: *const OffsetCenterOfMass, scale: Vec3) Vec3 {
        return self.inner.makeScaleValid(scale);
    }
};
