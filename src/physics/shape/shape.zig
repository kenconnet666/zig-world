//! 形状：公共头（引用计数、用户数据）+ 种类的 union。所有操作是对种类的 `switch`，种类没写的操作用这里的默认实现
//!（编译期用 @hasDecl 选，没有虚调用）。移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/Shape.h、ConvexShape.cpp、
//! EmptyShape.h（MIT）。
//!
//! 种类的约定（叶子形状，子形状编号为空）：
//! - 必须：`localBounds`、`innerRadius`、`volume`、`massProperties`、`surfaceNormal(p)`；
//! - 可选：`centerOfMass`、`worldBounds(m, scale)`、`supportingFace(dir, scale, m, out)`、
//!   `castRay(ray, *fraction) bool`、`castRayAll(ray, settings, collector, base_hit)`、`collidePoint(p) bool`、
//!   `isValidScale(scale)`、`makeScaleValid(scale)`、`deinit(gpa)`；
//! - 凸形状还有 `support(mode, scale, *Buffer) Support`：没写 castRay / collidePoint 时用 GJK。
//! 带子形状的种类（网格、装饰、复合……）声明 `pub const has_sub_shapes = true`，自己处理子形状编号和过滤。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const settings = @import("../settings.zig");
const scale_helpers = @import("scale.zig");
const MassProperties = @import("mass.zig").MassProperties;
const query = @import("query.zig");
const cvx = @import("convex/support.zig");
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;
const Face = geometry.convex_support.Face;

pub const Sphere = @import("convex/sphere.zig").Sphere;
pub const Box = @import("convex/box.zig").Box;
pub const Capsule = @import("convex/capsule.zig").Capsule;
pub const Cylinder = @import("convex/cylinder.zig").Cylinder;
pub const Triangle = @import("convex/triangle.zig").Triangle;
pub const ConvexHull = @import("convex/hull.zig").ConvexHull;
pub const Mesh = @import("mesh.zig").Mesh;
pub const HeightField = @import("height_field.zig").HeightField;
const decorated = @import("decorated.zig");
pub const Scaled = decorated.Scaled;
pub const RotatedTranslated = decorated.RotatedTranslated;
pub const OffsetCenterOfMass = decorated.OffsetCenterOfMass;
pub const InnerFrame = decorated.InnerFrame;
const compound = @import("compound.zig");
pub const StaticCompound = compound.StaticCompound;
pub const MutableCompound = compound.MutableCompound;

/// 材质表里的下标（自己定的：Jolt 的 PhysicsMaterial 只有调试名和颜色，摩擦和弹性在物体上，这里只留一个编号）。
pub const Material = u32;
/// 默认密度（kg/m³，水）
pub const default_density: f32 = 1000;

/// 没有体积、不和任何东西碰撞。先建物体后定形状时占位，或者给只挂约束的运动学物体用。
pub const Empty = struct {
    center_of_mass: Vec3 = @splat(0),

    pub const Settings = struct { center_of_mass: Vec3 = @splat(0) };

    pub fn init(s: Empty.Settings) error{}!Empty {
        return .{ .center_of_mass = s.center_of_mass };
    }
    pub fn centerOfMass(self: *const Empty) Vec3 {
        return self.center_of_mass;
    }
    pub fn localBounds(_: *const Empty) Aabb {
        return .{ .min = @splat(0), .max = @splat(0) };
    }
    pub fn innerRadius(_: *const Empty) f32 {
        return 0;
    }
    pub fn volume(_: *const Empty) f32 {
        return 0;
    }
    pub fn massProperties(_: *const Empty) MassProperties {
        return .{ .mass = 1, .inertia = Mat4.identity };
    }
    pub fn surfaceNormal(_: *const Empty, _: Vec3) Vec3 {
        return @splat(0);
    }
    pub fn collidePoint(_: *const Empty, _: Vec3) bool {
        return false;
    }
    pub fn isValidScale(_: *const Empty, _: Vec3) bool {
        return true;
    }
};

pub const Kind = union(enum) {
    empty: Empty,
    sphere: Sphere,
    box: Box,
    capsule: Capsule,
    cylinder: Cylinder,
    triangle: Triangle,
    convex_hull: ConvexHull,
    mesh: Mesh,
    height_field: HeightField,
    scaled: Scaled,
    rotated_translated: RotatedTranslated,
    offset_center_of_mass: OffsetCenterOfMass,
    static_compound: StaticCompound,
    mutable_compound: MutableCompound,
};

pub const Type = std.meta.Tag(Kind);

/// 建形状的设置（编辑器的属性面板和 jsonc 直接用）。
pub const Settings = union(Type) {
    empty: Empty.Settings,
    sphere: Sphere.Settings,
    box: Box.Settings,
    capsule: Capsule.Settings,
    cylinder: Cylinder.Settings,
    triangle: Triangle.Settings,
    convex_hull: ConvexHull.Settings,
    mesh: Mesh.Settings,
    height_field: @import("height_field.zig").Settings,
    scaled: Scaled.Settings,
    rotated_translated: RotatedTranslated.Settings,
    offset_center_of_mass: OffsetCenterOfMass.Settings,
    static_compound: StaticCompound.Settings,
    mutable_compound: MutableCompound.Settings,
};

pub const Shape = struct {
    refs: std.atomic.Value(u32),
    gpa: Allocator,
    user_data: u64 = 0,
    kind: Kind,

    /// 新形状的引用计数是 1，用完 `release`。
    pub fn create(gpa: Allocator, s: Settings) !*Shape {
        const self = try gpa.create(Shape);
        errdefer gpa.destroy(self);
        self.* = .{ .refs = .init(1), .gpa = gpa, .kind = try initKind(gpa, s) };
        return self;
    }

    fn initKind(gpa: Allocator, s: Settings) !Kind {
        switch (s) {
            inline else => |set, tag| {
                const T = @FieldType(Kind, @tagName(tag));
                const v = if (@hasDecl(T, "initAlloc")) try T.initAlloc(gpa, set) else try T.init(set);
                return @unionInit(Kind, @tagName(tag), v);
            },
        }
    }

    pub fn acquire(self: *Shape) *Shape {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Shape) void {
        if (self.refs.fetchSub(1, .release) != 1) return;
        _ = self.refs.load(.acquire); // 和其他线程的 release 同步后再释放
        switch (self.kind) {
            inline else => |*k| if (@hasDecl(@TypeOf(k.*), "deinit")) k.deinit(self.gpa),
        }
        self.gpa.destroy(self);
    }

    pub fn shapeType(self: *const Shape) Type {
        return self.kind;
    }

    pub fn isConvex(self: *const Shape) bool {
        return switch (self.kind) {
            inline else => |*k| @hasDecl(@TypeOf(k.*), "support"),
        };
    }

    pub fn centerOfMass(self: *const Shape) Vec3 {
        switch (self.kind) {
            inline else => |*k| return if (@hasDecl(@TypeOf(k.*), "centerOfMass")) k.centerOfMass() else @splat(0),
        }
    }

    /// 质心坐标系里的包围盒。
    pub fn localBounds(self: *const Shape) Aabb {
        switch (self.kind) {
            inline else => |*k| return k.localBounds(),
        }
    }

    /// m 是质心到世界（只旋转平移），scale 在形状局部坐标系里先乘。
    pub fn worldBounds(self: *const Shape, m: Mat4, scale: Vec3) Aabb {
        switch (self.kind) {
            inline else => |*k| {
                if (@hasDecl(@TypeOf(k.*), "worldBounds")) return k.worldBounds(m, scale);
                return k.localBounds().scaled(scale).transformed(m);
            },
        }
    }

    /// 以质心为球心、完全在形状里的球的半径（没有体积的形状是 0）。连续碰撞检测用。
    pub fn innerRadius(self: *const Shape) f32 {
        switch (self.kind) {
            inline else => |*k| return k.innerRadius(),
        }
    }

    pub fn volume(self: *const Shape) f32 {
        switch (self.kind) {
            inline else => |*k| return k.volume(),
        }
    }

    pub fn massProperties(self: *const Shape) MassProperties {
        switch (self.kind) {
            inline else => |*k| return k.massProperties(),
        }
    }

    pub fn material(self: *const Shape, id: query.SubShapeId) Material {
        switch (self.kind) {
            inline else => |*k| {
                const T = @TypeOf(k.*);
                if (comptime hasSubShapes(T)) return k.material(id);
                return if (@hasField(T, "material")) k.material else 0;
            },
        }
    }

    /// 形状表面上一点（质心坐标系）的法线。
    pub fn surfaceNormal(self: *const Shape, id: query.SubShapeId, local_pos: Vec3) Vec3 {
        switch (self.kind) {
            inline else => |*k| {
                if (comptime hasSubShapes(@TypeOf(k.*))) return k.surfaceNormal(id, local_pos);
                std.debug.assert(id.isEmpty());
                return k.surfaceNormal(local_pos);
            },
        }
    }

    /// 沿 -dir 最远的那个面（世界坐标，经 m 变换），用来生成接触流形。只有一个点接触时什么都不输出。
    pub fn supportingFace(self: *const Shape, id: query.SubShapeId, dir: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
        switch (self.kind) {
            inline else => |*k| {
                const T = @TypeOf(k.*);
                if (comptime hasSubShapes(T)) return k.supportingFace(id, dir, scale, m, out);
                std.debug.assert(id.isEmpty());
                if (@hasDecl(T, "supportingFace")) k.supportingFace(dir, scale, m, out);
            },
        }
    }

    /// 形状的三角形（世界坐标，每 3 个顶点一个，外法线 = cross(v1 − v0, v2 − v0)）追加到 out；m、scale 同 worldBounds。
    /// 建导航网格、导出、调试画用（上游 GetTrianglesStart / GetTrianglesNext，见 triangles.zig）
    pub fn triangles(self: *const Shape, gpa: Allocator, m: Mat4, scale: Vec3, out: *std.ArrayList(Vec3)) Allocator.Error!void {
        return @import("triangles.zig").append(self, gpa, m, scale, out);
    }

    /// 放在 position_com（质心的世界位置，双精度）、旋转 rotation 的这个形状的三角形追加到三角网格（世界坐标）：
    /// 形状本地只旋转（单精度的相对量），再加双精度的位置，大世界里不丢精度。每个三角形三个新顶点（不共用）；
    /// tag 不是 null 时给每个三角形记上。返回这些三角形的包围盒。导航从物理世界取几何、导出都用它
    pub fn appendTriangles(self: *const Shape, gpa: Allocator, position_com: math.Vec3d, rotation: math.Quat, out: *math.TriMesh.Builder, tag: ?u32) Allocator.Error!math.Aabbd {
        var local: std.ArrayList(Vec3) = .empty;
        defer local.deinit(gpa);
        try self.triangles(gpa, Mat4.fromTrs(@splat(0), rotation, @splat(1)), @splat(1), &local);
        var bounds: math.Aabbd = .{};
        const base: u32 = @intCast(out.vertices.items.len);
        try out.vertices.ensureUnusedCapacity(gpa, local.items.len);
        try out.triangles.ensureUnusedCapacity(gpa, local.items.len / 3);
        if (tag != null) try out.tags.ensureUnusedCapacity(gpa, local.items.len / 3);
        for (local.items) |p| {
            const w: math.Vec3d = position_com + math.cast(f64, p);
            out.vertices.appendAssumeCapacity(w);
            bounds = bounds.addPoint(w);
        }
        for (0..local.items.len / 3) |t| {
            const first = base + @as(u32, @intCast(t * 3));
            out.triangles.appendAssumeCapacity(.{ first, first + 1, first + 2 });
            if (tag) |x| out.tags.appendAssumeCapacity(x);
        }
        return bounds;
    }

    /// 凸形状的支撑函数（只对 isConvex() 的形状调）。buf 要活得比返回值久。
    pub fn convexSupport(self: *const Shape, mode: cvx.Mode, scale: Vec3, buf: *cvx.Buffer) cvx.Support {
        switch (self.kind) {
            inline else => |*k| {
                if (@hasDecl(@TypeOf(k.*), "support")) return k.support(mode, scale, buf);
                unreachable;
            },
        }
    }

    /// 装饰形状里的内层形状（只对装饰形状调）。
    pub fn innerFrame(self: *const Shape, scale: Vec3) InnerFrame {
        switch (self.kind) {
            inline else => |*k| {
                if (@hasDecl(@TypeOf(k.*), "innerFrame")) return k.innerFrame(scale);
                unreachable;
            },
        }
    }

    /// 射线（质心坐标系）和形状最近的交点；比 hit.fraction 近才更新 hit 并返回 true。凸形状当实心。
    pub fn castRay(self: *const Shape, ray: query.RayCast, creator: query.SubShapeIdCreator, hit: *query.RayCastResult) bool {
        switch (self.kind) {
            inline else => |*k| {
                if (comptime hasSubShapes(@TypeOf(k.*))) return k.castRay(self, ray, creator, hit);
                if (!leafCastRay(k, ray, &hit.fraction)) return false;
                hit.sub_shape_id = creator.id;
                return true;
            },
        }
    }

    /// 射线的全部命中交给 collector（可选背面、凸形状是否实心）。filter 要有 `shouldCollide(*const Shape, SubShapeId) bool`。
    pub fn castRayAll(self: *const Shape, ray: query.RayCast, rs: query.RayCastSettings, creator: query.SubShapeIdCreator, collector: anytype, filter: anytype) void {
        switch (self.kind) {
            inline else => |*k| {
                const T = @TypeOf(k.*);
                if (comptime hasSubShapes(T)) return k.castRayAll(self, ray, rs, creator, collector, filter);
                if (!filter.shouldCollide(self, creator.id)) return;
                const base: query.RayCastResult = .{ .sub_shape_id = creator.id, .body = collector.bodyId() };
                if (@hasDecl(T, "castRayAll")) return k.castRayAll(ray, rs, collector, base);
                if (@hasDecl(T, "castRay") or @hasDecl(T, "support")) convexCastRayAll(k, ray, rs, collector, base);
            },
        }
    }

    /// 点（质心坐标系）在不在形状里。
    pub fn collidePoint(self: *const Shape, point: Vec3, creator: query.SubShapeIdCreator, collector: anytype, filter: anytype) void {
        switch (self.kind) {
            inline else => |*k| {
                const T = @TypeOf(k.*);
                if (comptime hasSubShapes(T)) return k.collidePoint(self, point, creator, collector, filter);
                if (!filter.shouldCollide(self, creator.id)) return;
                const inside = if (@hasDecl(T, "collidePoint")) k.collidePoint(point) else convexCollidePoint(k, point);
                if (inside) collector.addHit(query.CollidePointResult{ .body = collector.bodyId(), .sub_shape_id = creator.id });
            },
        }
    }

    pub fn isValidScale(self: *const Shape, scale: Vec3) bool {
        switch (self.kind) {
            inline else => |*k| return if (@hasDecl(@TypeOf(k.*), "isValidScale")) k.isValidScale(scale) else !scale_helpers.isZero(scale),
        }
    }

    /// 把缩放改成这个形状支持的（比如球只支持等比缩放，取平均值）。
    pub fn makeScaleValid(self: *const Shape, scale: Vec3) Vec3 {
        switch (self.kind) {
            inline else => |*k| return if (@hasDecl(@TypeOf(k.*), "makeScaleValid")) k.makeScaleValid(scale) else scale_helpers.makeNonZero(scale),
        }
    }

    /// 从这个形状到叶子的子形状编号最多占几位。
    pub fn subShapeIdBits(self: *const Shape) u6 {
        switch (self.kind) {
            inline else => |*k| return if (comptime hasSubShapes(@TypeOf(k.*))) k.subShapeIdBits() else 0,
        }
    }
};

fn hasSubShapes(comptime T: type) bool {
    return @hasDecl(T, "has_sub_shapes") and T.has_sub_shapes;
}

/// 不过滤的过滤器。过滤器的约定：`shouldCollide(shape, id)`（单个形状的查询）、
/// `shouldCollidePair(shape1, id1, shape2, id2)`（形状对形状）。
pub const no_filter: struct {
    pub fn shouldCollide(_: @This(), _: *const Shape, _: query.SubShapeId) bool {
        return true;
    }
    pub fn shouldCollidePair(_: @This(), _: *const Shape, _: query.SubShapeId, _: *const Shape, _: query.SubShapeId) bool {
        return true;
    }
} = .{};

/// 叶子形状的射线：种类有自己的就用，凸形状退回 GJK（含凸半径、不缩放）。
fn leafCastRay(k: anytype, ray: query.RayCast, fraction: *f32) bool {
    const T = @TypeOf(k.*);
    if (@hasDecl(T, "castRay")) return k.castRay(ray, fraction);
    if (@hasDecl(T, "support")) {
        var buf: cvx.Buffer = undefined;
        const sup = k.support(.include_convex_radius, @splat(1), &buf);
        var gjk: geometry.Gjk = .{};
        return gjk.castRay(ray.origin, ray.direction, settings.default_collision_tolerance, &sup, fraction);
    }
    return false;
}

/// 凸形状的射线全部命中：先正向一次；要背面时从提前结束的位置反向再射一次。
fn convexCastRayAll(k: anytype, ray: query.RayCast, rs: query.RayCastSettings, collector: anytype, base: query.RayCastResult) void {
    var hit = base;
    hit.fraction = collector.earlyOutFraction();
    if (!leafCastRay(k, ray, &hit.fraction)) return;
    if (rs.treat_convex_as_solid or hit.fraction > 0) collector.addHit(hit);
    if (rs.back_face_mode_convex != .collide_with_back_faces or collector.shouldEarlyOut()) return;
    const start = @min(1, collector.earlyOutFraction());
    const delta = hit.fraction - start;
    if (delta >= 0) return;
    const inverted: query.RayCast = .{ .origin = ray.pointAt(start), .direction = math.scale(ray.direction, delta) };
    var f: f32 = 1;
    // fraction 为 0：射线终点在形状里，不算背面命中
    if (leafCastRay(k, inverted, &f) and f > 0) {
        var back = base;
        back.fraction = hit.fraction + (f - 1) * delta;
        collector.addHit(back);
    }
}

/// 凸形状的点测试：先比包围盒，再用 GJK 测点和形状相交。
fn convexCollidePoint(k: anytype, p: Vec3) bool {
    const T = @TypeOf(k.*);
    if (!@hasDecl(T, "support")) return false;
    if (!k.localBounds().contains(p)) return false;
    var buf: cvx.Buffer = undefined;
    const sup = k.support(.include_convex_radius, @splat(1), &buf);
    const pt: geometry.convex_support.PointSupport = .{ .point = p };
    var gjk: geometry.Gjk = .{};
    var v = p;
    return gjk.intersects(&sup, pt, settings.default_collision_tolerance, &v);
}
