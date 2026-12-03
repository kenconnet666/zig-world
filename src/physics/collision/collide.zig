//! 形状对形状的碰撞（重叠）和扫掠：设置、结果、分派、凸对凸。
//! 分派是编译期生成的二维表（形状种类 × 形状种类 → 做法），Jolt 是运行时注册的函数指针表。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/CollideShape.h、ShapeCast.h、CollisionDispatch.*、
//! Shape/ConvexShape.cpp（sCollideConvexVsConvex、sCastConvexVsConvex）（MIT）。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const settings_mod = @import("../settings.zig");
const triangles = @import("triangles.zig");
const mesh_collide = @import("mesh.zig");
const compound_collide = @import("compound.zig");
const shape_root = @import("../shape/root.zig");
const Shape = shape_root.Shape;
const query = shape_root.query;
const cvx = shape_root.support;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;
const Face = geometry.convex_support.Face;
const SubShapeId = query.SubShapeId;
const SubShapeIdCreator = query.SubShapeIdCreator;
const BackFaceMode = query.BackFaceMode;

pub const ActiveEdgeMode = enum {
    /// 只和活动边（移动的物体该撞上的边）碰撞
    collide_only_with_active,
    collide_with_all,
};

pub const CollectFacesMode = enum { collect_faces, no_faces };

pub const CollideShapeSettings = struct {
    active_edge_mode: ActiveEdgeMode = .collide_only_with_active,
    collect_faces_mode: CollectFacesMode = .no_faces,
    /// 距离小于它就算碰撞（GJK 用，米）
    collision_tolerance: f32 = settings_mod.default_collision_tolerance,
    /// 穿透深度的精度：距离平方的变化小于 tolerance·穿透² 就停
    penetration_tolerance: f32 = settings_mod.default_penetration_tolerance,
    /// 只和活动边碰撞时可以给移动方向：撞到非活动边时，三角形法线更不阻碍移动才用它
    active_edge_movement_direction: Vec3 = @splat(0),
    /// > 0 时也找这么远以内的未重叠接触（穿透深度为负）
    max_separation_distance: f32 = 0,
    back_face_mode: BackFaceMode = .ignore_back_faces,
    internal_edge_removal_vertex_tolerance_sq: f32 = settings_mod.default_internal_edge_removal_vertex_tolerance_sq,
};

/// 两个形状的一个接触（世界坐标，或相对查询的基点）。
pub const CollideShapeResult = struct {
    contact_point_on1: Vec3,
    /// 穿透深度为 0 时和 contact_point_on1 相同
    contact_point_on2: Vec3,
    /// 把形状 2 沿最短路径挪出碰撞的方向（长度无意义）；接触法线用 -normalize(它)
    penetration_axis: Vec3,
    /// 为负表示未重叠、相距 -它（max_separation_distance > 0 时）
    penetration_depth: f32,
    sub_shape_id1: SubShapeId = .empty,
    sub_shape_id2: SubShapeId = .empty,
    body2: query.BodyId = .invalid,
    /// 碰撞的面（collect_faces 时才有）
    shape1_face: Face = .{},
    shape2_face: Face = .{},

    /// 越深越优先
    pub fn earlyOutFraction(r: CollideShapeResult) f32 {
        return -r.penetration_depth;
    }

    /// 交换形状 1 和 2。
    pub fn reversed(r: CollideShapeResult) CollideShapeResult {
        return .{
            .contact_point_on1 = r.contact_point_on2,
            .contact_point_on2 = r.contact_point_on1,
            .penetration_axis = -r.penetration_axis,
            .penetration_depth = r.penetration_depth,
            .sub_shape_id1 = r.sub_shape_id2,
            .sub_shape_id2 = r.sub_shape_id1,
            .body2 = r.body2,
            .shape1_face = r.shape2_face,
            .shape2_face = r.shape1_face,
        };
    }
};

/// 一次形状扫掠：形状从 center_of_mass_start 沿 direction（长度就是扫掠长度）移动。不持有形状的引用。
pub const ShapeCast = struct {
    shape: *const Shape,
    /// 形状本地的缩放（相对质心）
    scale: Vec3,
    center_of_mass_start: Mat4,
    direction: Vec3,
    /// 起点处形状的世界包围盒
    shape_world_bounds: Aabb,

    pub fn init(shape: *const Shape, scale: Vec3, center_of_mass_start: Mat4, direction: Vec3) ShapeCast {
        return .{ .shape = shape, .scale = scale, .center_of_mass_start = center_of_mass_start, .direction = direction, .shape_world_bounds = shape.worldBounds(center_of_mass_start, scale) };
    }

    /// 用形状的世界变换（不是质心的变换）构造。
    pub fn fromWorldTransform(shape: *const Shape, scale: Vec3, world: Mat4, direction: Vec3) ShapeCast {
        return init(shape, scale, world.preTranslated(shape.centerOfMass()), direction);
    }

    /// 左乘变换 m。
    pub fn postTransformed(c: ShapeCast, m: Mat4) ShapeCast {
        return init(c.shape, c.scale, m.mul(c.center_of_mass_start), m.mulDir(c.direction));
    }

    pub fn pointOnRay(c: ShapeCast, fraction: f32) Vec3 {
        return c.center_of_mass_start.translationPart() + math.scale(c.direction, fraction);
    }
};

pub const ShapeCastSettings = struct {
    active_edge_mode: ActiveEdgeMode = .collide_only_with_active,
    collect_faces_mode: CollectFacesMode = .no_faces,
    collision_tolerance: f32 = settings_mod.default_collision_tolerance,
    penetration_tolerance: f32 = settings_mod.default_penetration_tolerance,
    active_edge_movement_direction: Vec3 = @splat(0),
    /// > 0 时扫掠的形状向外再胖这么多
    extra_convex_radius: f32 = 0,
    /// 三角形（网格、高度场）从背面往正面扫要不要报
    back_face_mode_triangles: BackFaceMode = .ignore_back_faces,
    /// 从凸形状里面往外扫要不要报
    back_face_mode_convex: BackFaceMode = .ignore_back_faces,
    /// 形状先缩小凸半径再扩回去：更快、法线更准，代价是形状更"圆"
    use_shrunken_shape_and_convex_radius: bool = false,
    /// 一开始就重叠（fraction = 0）时算最深的穿透点（更费时）
    return_deepest_point: bool = false,

    pub fn setBackFaceMode(s: *ShapeCastSettings, mode: BackFaceMode) void {
        s.back_face_mode_triangles = mode;
        s.back_face_mode_convex = mode;
    }
};

pub const ShapeCastResult = struct {
    /// 接触点和法线；penetration_axis 是从 1 指向 2 的接触法线，一开始就重叠时是穿透向量
    contact: CollideShapeResult,
    /// 命中时质心在 start + fraction·direction
    fraction: f32,
    is_back_face_hit: bool = false,

    pub const initial_early_out: f32 = 1 + std.math.floatEps(f32);

    pub fn init(fraction: f32, p1: Vec3, p2: Vec3, normal_or_penetration: Vec3, back_face: bool, id1: SubShapeId, id2: SubShapeId, body2: query.BodyId) ShapeCastResult {
        return .{
            .contact = .{ .contact_point_on1 = p1, .contact_point_on2 = p2, .penetration_axis = normal_or_penetration, .penetration_depth = math.length(p2 - p1), .sub_shape_id1 = id1, .sub_shape_id2 = id2, .body2 = body2 },
            .fraction = fraction,
            .is_back_face_hit = back_face,
        };
    }

    /// fraction 0 的命中里越深越优先
    pub fn earlyOutFraction(r: ShapeCastResult) f32 {
        return if (r.fraction > 0) r.fraction else -r.contact.penetration_depth;
    }

    /// 交换形状 1 和 2（world_direction 是世界坐标里的扫掠方向）。
    pub fn reversed(r: ShapeCastResult, world_direction: Vec3) ShapeCastResult {
        const delta = math.scale(world_direction, r.fraction);
        var out = r;
        out.contact = r.contact.reversed();
        out.contact.contact_point_on1 = r.contact.contact_point_on2 - delta;
        out.contact.contact_point_on2 = r.contact.contact_point_on1 - delta;
        for (out.contact.shape1_face.items()) |*v| v.* -= delta;
        for (out.contact.shape2_face.items()) |*v| v.* -= delta;
        return out;
    }
};

// ─── 分派 ───

const Type = shape_root.Type;
const type_count = @typeInfo(Type).@"enum".field_names.len;

const Strategy = enum {
    /// 至少一个是空形状
    none,
    /// 形状 1 / 形状 2 是装饰形状：拆出内层形状再分派（两个都是时先拆形状 1）
    decorated_first,
    decorated_second,
    /// 形状 1 / 形状 2 是复合形状：遍历子形状再分派
    compound_first,
    compound_second,
    convex_convex,
    /// 凸形状（含三角形）对三角形
    convex_triangle,
    /// 球对三角形（解析求交）
    sphere_triangle,
    /// 凸形状 / 球对网格或高度场
    convex_mesh,
    sphere_mesh,
    /// 只有反方向的实现：交换两个形状调用、结果换回来
    reversed,
    /// 还没移植的组合
    unsupported,
};

fn isConvexType(comptime t: Type) bool {
    return @hasDecl(@FieldType(shape_root.Kind, @tagName(t)), "support");
}

/// 三角形组成、没有体积的形状
fn isTriangleType(comptime t: Type) bool {
    return t == .mesh or t == .height_field;
}

fn isDecoratedType(comptime t: Type) bool {
    return @hasDecl(@FieldType(shape_root.Kind, @tagName(t)), "innerFrame");
}

/// 和 Jolt 的注册顺序一致（TriangleShape::sRegister）：三角形对三角形走"凸对三角形"，不登记成反向（会无限递归）。
fn strategyOf(comptime a: Type, comptime b: Type) Strategy {
    if (a == .empty or b == .empty) return .none;
    if (isDecoratedType(a)) return .decorated_first;
    if (isDecoratedType(b)) return .decorated_second;
    if (compound_collide.isCompound(@FieldType(shape_root.Kind, @tagName(a)))) return .compound_first;
    if (compound_collide.isCompound(@FieldType(shape_root.Kind, @tagName(b)))) return .compound_second;
    if (a == .sphere and b == .triangle) return .sphere_triangle;
    if (isConvexType(a) and b == .triangle) return .convex_triangle;
    if (a == .triangle and isConvexType(b)) return .reversed;
    // 网格 / 高度场之间不支持（和上游一样）
    if (a == .sphere and isTriangleType(b)) return .sphere_mesh;
    if (isConvexType(a) and isTriangleType(b)) return .convex_mesh;
    if (isTriangleType(a) and isConvexType(b)) return .reversed;
    if (isConvexType(a) and isConvexType(b)) return .convex_convex;
    return .unsupported;
}

const table: [type_count][type_count]Strategy = blk: {
    @setEvalBranchQuota(100 * type_count * type_count);
    var t: [type_count][type_count]Strategy = undefined;
    for (0..type_count) |i| for (0..type_count) |j| {
        t[i][j] = strategyOf(@enumFromInt(i), @enumFromInt(j));
    };
    break :blk t;
};

/// 两个形状的碰撞，结果交给 collector（命中类型 CollideShapeResult）。m1、m2 是质心到世界的变换（只旋转平移），
/// scale1、scale2 是各自本地的缩放。filter 要有 `shouldCollidePair(s1, id1, s2, id2) bool`。
pub fn collideShapeVsShape(s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, settings: CollideShapeSettings, collector: anytype, filter: anytype) void {
    collideDispatch(true, s1, s2, scale1, scale2, m1, m2, c1, c2, settings, collector, filter);
}

/// may_reverse：反向的那一层不能再反向。不加这个编译期参数时，反向调用的收集器类型会一层层包成
/// Reversed(Reversed(…))，编译器无限实例化（实际碰到：编译卡住不报错）。
pub fn collideDispatch(comptime may_reverse: bool, s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, settings: CollideShapeSettings, collector: anytype, filter: anytype) void {
    if (!filter.shouldCollidePair(s1, c1.id, s2, c2.id)) return;
    switch (table[@intFromEnum(s1.shapeType())][@intFromEnum(s2.shapeType())]) {
        .none => {},
        .decorated_first => {
            const f = s1.innerFrame(scale1);
            collideDispatch(may_reverse, f.shape, s2, f.scale, scale2, m1.mul(f.local), m2, c1, c2, settings, collector, filter);
        },
        .decorated_second => {
            const f = s2.innerFrame(scale2);
            collideDispatch(may_reverse, s1, f.shape, scale1, f.scale, m1, m2.mul(f.local), c1, c2, settings, collector, filter);
        },
        .compound_first => compound_collide.collideCompoundVsShape(may_reverse, s1, s2, scale1, scale2, m1, m2, c1, c2, settings, collector, filter),
        .compound_second => compound_collide.collideShapeVsCompound(may_reverse, s1, s2, scale1, scale2, m1, m2, c1, c2, settings, collector, filter),
        .convex_convex => collideConvexVsConvex(s1, s2, scale1, scale2, m1, m2, c1, c2, settings, collector),
        .convex_triangle => {
            var col = triangles.CollideConvexVsTriangles(@TypeOf(collector.*)).init(s1, scale1, scale2, m1, m2, c1.id, settings, collector);
            const t = &s2.kind.triangle;
            col.collide(t.v[0], t.v[1], t.v[2], 0b111, c2.id);
        },
        .sphere_triangle => {
            var col = triangles.CollideSphereVsTriangles(@TypeOf(collector.*)).init(s1, scale1, scale2, m1, m2, c1.id, settings, collector);
            const t = &s2.kind.triangle;
            col.collide(t.v[0], t.v[1], t.v[2], 0b111, c2.id);
        },
        .convex_mesh => mesh_collide.collideConvexVsMesh(s1, s2, scale1, scale2, m1, m2, c1, c2, settings, collector),
        .sphere_mesh => mesh_collide.collideSphereVsMesh(s1, s2, scale1, scale2, m1, m2, c1, c2, settings, collector),
        .reversed => if (comptime may_reverse) collideReversed(s1, s2, scale1, scale2, m1, m2, c1, c2, settings, collector, filter) else unreachable,
        .unsupported => std.debug.panic("collideShapeVsShape: unsupported pair {t} vs {t}", .{ s1.shapeType(), s2.shapeType() }),
    }
}

/// 把形状扫向另一个形状，结果交给 collector（命中类型 ShapeCastResult）。cast 在形状 2 的质心坐标系里；
/// m2 是形状 2 的质心到世界的变换，用来把结果变到世界坐标。
pub fn castShapeVsShapeLocal(cast: ShapeCast, settings: ShapeCastSettings, s2: *const Shape, scale2: Vec3, filter: anytype, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    castDispatch(true, cast, settings, s2, scale2, filter, m2, c1, c2, collector);
}

pub fn castDispatch(comptime may_reverse: bool, cast: ShapeCast, settings: ShapeCastSettings, s2: *const Shape, scale2: Vec3, filter: anytype, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    if (!filter.shouldCollidePair(cast.shape, c1.id, s2, c2.id)) return;
    switch (table[@intFromEnum(cast.shape.shapeType())][@intFromEnum(s2.shapeType())]) {
        .none => {},
        .decorated_first => {
            const f = cast.shape.innerFrame(cast.scale);
            const inner: ShapeCast = .init(f.shape, f.scale, cast.center_of_mass_start.mul(f.local), cast.direction);
            castDispatch(may_reverse, inner, settings, s2, scale2, filter, m2, c1, c2, collector);
        },
        .decorated_second => {
            // cast 换到内层形状的质心坐标系
            const f = s2.innerFrame(scale2);
            castDispatch(may_reverse, cast.postTransformed(f.local.inverseRigid()), settings, f.shape, f.scale, filter, m2.mul(f.local), c1, c2, collector);
        },
        .compound_first => compound_collide.castCompoundVsShape(may_reverse, cast, settings, s2, scale2, filter, m2, c1, c2, collector),
        .compound_second => compound_collide.castShapeVsCompound(may_reverse, cast, settings, s2, scale2, filter, m2, c1, c2, collector),
        .convex_convex => castConvexVsConvex(cast, settings, s2, scale2, m2, c1, c2, collector),
        .convex_triangle => {
            var caster = triangles.CastConvexVsTriangles(@TypeOf(collector.*)).init(cast, settings, scale2, m2, c1, collector);
            const t = &s2.kind.triangle;
            caster.castTriangle(t.v[0], t.v[1], t.v[2], 0b111, c2.id);
        },
        .sphere_triangle => {
            var caster = triangles.CastSphereVsTriangles(@TypeOf(collector.*)).init(cast, settings, scale2, m2, c1, collector);
            const t = &s2.kind.triangle;
            caster.castTriangle(t.v[0], t.v[1], t.v[2], 0b111, c2.id);
        },
        .convex_mesh => mesh_collide.castConvexVsMesh(cast, settings, s2, scale2, m2, c1, c2, collector),
        .sphere_mesh => mesh_collide.castSphereVsMesh(cast, settings, s2, scale2, m2, c1, c2, collector),
        .reversed => if (comptime may_reverse) castReversed(cast, settings, s2, scale2, filter, m2, c1, c2, collector) else unreachable,
        .unsupported => std.debug.panic("castShapeVsShape: unsupported pair {t} vs {t}", .{ cast.shape.shapeType(), s2.shapeType() }),
    }
}

/// 扫掠的提前结束上限可能是负的（一开始就穿透的命中用 -深度），包围盒的距离不会是负的：夹到最小的正数
///（上游的 GetPositiveEarlyOutFraction）。遍历层次结构的扫掠用它剪枝。
pub fn positiveEarlyOut(collector: anytype) f32 {
    return @max(std.math.floatMin(f32), collector.earlyOutFraction());
}

/// 把扫掠结果里的形状 1、2 对调再交给内层收集器。
pub fn ReversedCastCollector(comptime Inner: type) type {
    return struct {
        inner: *Inner,
        /// 世界坐标里的（反过来的）扫掠方向
        world_direction: Vec3,
        pub fn addHit(c: *@This(), hit: ShapeCastResult) void {
            c.inner.addHit(hit.reversed(c.world_direction));
        }
        pub fn earlyOutFraction(c: *const @This()) f32 {
            return c.inner.earlyOutFraction();
        }
        pub fn shouldEarlyOut(c: *const @This()) bool {
            return c.inner.shouldEarlyOut();
        }
        pub fn bodyId(c: *const @This()) query.BodyId {
            return c.inner.bodyId();
        }
    };
}

/// 只有"形状 2 扫向形状 1"的实现时用：在扫掠形状的坐标系里反过来扫，结果再换回来。
pub fn castReversed(cast: ShapeCast, settings: ShapeCastSettings, s2: *const Shape, scale2: Vec3, filter: anytype, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    const inv = cast.center_of_mass_start.inverseRigid();
    const local: ShapeCast = .init(s2, scale2, inv, -inv.mulDir(cast.direction));
    var rc: ReversedCastCollector(@TypeOf(collector.*)) = .{ .inner = collector, .world_direction = -m2.mulDir(cast.direction) };
    const rf: ReversedFilter(@TypeOf(filter)) = .{ .inner = filter };
    castDispatch(false, local, settings, cast.shape, cast.scale, rf, m2.mul(cast.center_of_mass_start), c2, c1, &rc);
}

/// 同上，cast 在世界坐标里。
pub fn castShapeVsShapeWorld(cast: ShapeCast, settings: ShapeCastSettings, s2: *const Shape, scale2: Vec3, filter: anytype, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    castShapeVsShapeLocal(cast.postTransformed(m2.inverseRigid()), settings, s2, scale2, filter, m2, c1, c2, collector);
}

/// 把结果里的形状 1、2 对调再交给内层收集器（只有反方向的实现时用）。
pub fn ReversedCollideCollector(comptime Inner: type) type {
    return struct {
        inner: *Inner,
        pub fn addHit(c: *@This(), hit: CollideShapeResult) void {
            c.inner.addHit(hit.reversed());
        }
        pub fn earlyOutFraction(c: *const @This()) f32 {
            return c.inner.earlyOutFraction();
        }
        pub fn shouldEarlyOut(c: *const @This()) bool {
            return c.inner.shouldEarlyOut();
        }
        pub fn bodyId(c: *const @This()) query.BodyId {
            return c.inner.bodyId();
        }
    };
}

/// 过滤器里的形状 1、2 对调。
pub fn ReversedFilter(comptime Inner: type) type {
    return struct {
        inner: Inner,
        pub fn shouldCollide(f: @This(), s: *const Shape, id: SubShapeId) bool {
            return f.inner.shouldCollide(s, id);
        }
        pub fn shouldCollidePair(f: @This(), s1: *const Shape, id1: SubShapeId, s2: *const Shape, id2: SubShapeId) bool {
            return f.inner.shouldCollidePair(s2, id2, s1, id1);
        }
    };
}

/// 只有"形状 2 碰形状 1"的实现时用：交换两个形状调用，结果再换回来。
pub fn collideReversed(s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, settings: CollideShapeSettings, collector: anytype, filter: anytype) void {
    var rc: ReversedCollideCollector(@TypeOf(collector.*)) = .{ .inner = collector };
    const rf: ReversedFilter(@TypeOf(filter)) = .{ .inner = filter };
    collideDispatch(false, s2, s1, scale2, scale1, m2, m1, c2, c1, settings, &rc, rf);
}

// ─── 凸对凸 ───

fn collideConvexVsConvex(s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, settings: CollideShapeSettings, collector: anytype) void {
    const t21 = m1.inverseRigid().mul(m2);
    var max_sep = settings.max_separation_distance;
    const b1 = s1.localBounds().scaled(scale1).expanded(@splat(max_sep));
    const b2 = s2.localBounds().scaled(scale2);
    if (!geometry.OrientedBox.fromAabb(t21, b2).overlapsAabb(b1)) return;

    // 不记上次的穿透轴；形状 2 多半沿质心连线被推开，用 com2 - com1 做初始轴（比固定轴快约 1%）
    var axis = t21.translationPart();
    if (math.isNearZero(axis, 1.0e-12)) axis = .{ 1, 0, 0 };

    var epa: geometry.Epa = .{};
    var pen: geometry.epa.Penetration = undefined;
    var buf1: cvx.Buffer = undefined;
    var buf2: cvx.Buffer = undefined;
    const status = blk: {
        const a = s1.convexSupport(.exclude_convex_radius, scale1, &buf1);
        const b = s2.convexSupport(.exclude_convex_radius, scale2, &buf2);
        const tb = geometry.convex_support.transformed(t21, &b);
        break :blk epa.stepGjk(&a, a.convex_radius + max_sep, tb, b.convex_radius, settings.collision_tolerance, &axis, &pen);
    };
    switch (status) {
        .colliding => {},
        .not_colliding => return,
        .indeterminate => {
            // 已知重叠。GJK 说重叠、EPA 却说分开在数值上是可能的：分离距离夹到 1，不过分肿大形状又能避免 EPA 漏掉
            max_sep = @min(max_sep, 1);
            const a = s1.convexSupport(.include_convex_radius, scale1, &buf1);
            const b = s2.convexSupport(.include_convex_radius, scale2, &buf2);
            const add_a = geometry.convex_support.addConvexRadius(&a, max_sep);
            const tb = geometry.convex_support.transformed(t21, &b);
            pen = epa.stepEpa(add_a, tb, settings.penetration_tolerance) orelse return;
            axis = pen.v;
        },
    }

    const depth = math.length(pen.b - pen.a) - max_sep;
    if (-depth >= collector.earlyOutFraction()) return;
    // 点 1 扣掉加上的分离距离
    var p1 = pen.a;
    const axis_len = math.length(axis);
    if (axis_len > 0) p1 -= math.scale(axis, max_sep / axis_len);

    var result: CollideShapeResult = .{
        .contact_point_on1 = m1.mulPoint(p1),
        .contact_point_on2 = m1.mulPoint(pen.b),
        .penetration_axis = m1.mulDir(axis),
        .penetration_depth = depth,
        .sub_shape_id1 = c1.id,
        .sub_shape_id2 = c2.id,
        .body2 = collector.bodyId(),
    };
    if (settings.collect_faces_mode == .collect_faces) {
        s1.supportingFace(.empty, -axis, scale1, m1, &result.shape1_face);
        s2.supportingFace(.empty, t21.mulDirTransposed(axis), scale2, m2, &result.shape2_face);
    }
    collector.addHit(result);
}

fn castConvexVsConvex(cast: ShapeCast, settings: ShapeCastSettings, s2: *const Shape, scale2: Vec3, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    const mode: cvx.Mode = if (settings.use_shrunken_shape_and_convex_radius) .exclude_convex_radius else .default;
    var buf1: cvx.Buffer = undefined;
    var buf2: cvx.Buffer = undefined;
    const cs = cast.shape.convexSupport(mode, cast.scale, &buf1);
    const ts = s2.convexSupport(mode, scale2, &buf2);

    var epa: geometry.Epa = .{};
    var fraction = collector.earlyOutFraction();
    const hit = epa.castShape(cast.center_of_mass_start, cast.direction, settings.collision_tolerance, settings.penetration_tolerance, &cs, &ts, cs.convex_radius + settings.extra_convex_radius, ts.convex_radius, settings.return_deepest_point, &fraction) orelse return;
    // 背面：从形状里面往外扫
    if (settings.back_face_mode_convex != .collide_with_back_faces and math.dot(hit.normal, cast.direction) < 0) return;

    var result: ShapeCastResult = .init(fraction, m2.mulPoint(hit.point_a), m2.mulPoint(hit.point_b), m2.mulDir(hit.normal), false, c1.id, c2.id, collector.bodyId());
    // 一开始就重叠、又没有收集器已有的深：不要
    if (fraction == 0 and -result.contact.penetration_depth >= collector.earlyOutFraction()) return;
    if (settings.collect_faces_mode == .collect_faces) {
        const t12 = cast.center_of_mass_start.postTranslated(math.scale(cast.direction, fraction));
        cast.shape.supportingFace(.empty, t12.mulDirTransposed(-hit.normal), cast.scale, m2.mul(t12), &result.contact.shape1_face);
        s2.supportingFace(.empty, hit.normal, scale2, m2, &result.contact.shape2_face);
    }
    collector.addHit(result);
}
