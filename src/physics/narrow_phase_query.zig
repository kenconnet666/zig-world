//! 世界查询（上游 NarrowPhaseQuery）：宽相找候选物体，取出物体的 TransformedShape 再做窄相——
//! 射线（最近的 / 全部）、点、形状碰撞、形状扫掠、收集包围盒里的形状。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/NarrowPhaseQuery.h / .cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 没有逐物体的锁（物体只在两步之间改，见 physics.md P4），查询在两步之间或步进外的同一线程上做；
//!   不在宽相里的物体（宽相还没更新到）跳过，和上游 SucceededAndIsInBroadPhase 一样。
//! - 过滤器、收集器是编译期泛型：宽相层过滤 `shouldCollide(BroadPhaseLayer)`、对象层过滤 `shouldCollide(ObjectLayer)`、
//!   物体过滤 `shouldCollide(BodyId)`、形状过滤同 shape.no_filter 的约定。收集器可以有 `body: BodyId` 字段（填物体编号）、
//!   `context: ?*const TransformedShape` 字段（填当前物体的变换形状，上游 SetContext）、`onBody(BodyId)` / `onBodyEnd()` 方法。
const std = @import("std");
const math = @import("core").math;
const body_mod = @import("body/root.zig");
const broadphase = @import("broadphase/root.zig");
const collision = @import("collision/root.zig");
const shape_root = @import("shape/root.zig");
const Bodies = body_mod.Bodies;
const BodyId = body_mod.BodyId;
const BroadPhase = broadphase.BroadPhase;
const TransformedShape = collision.TransformedShape;
const RayCastD = collision.RayCastD;
const ShapeCastD = collision.ShapeCastD;
const Shape = shape_root.Shape;
const query = shape_root.query;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const Aabb = math.Aabb;

/// 不过滤宽相层
pub const all_broad_phase_layers = struct {
    pub fn shouldCollide(_: @This(), _: broadphase.BroadPhaseLayer) bool {
        return true;
    }
}{};

/// 不过滤对象层
pub const all_object_layers = struct {
    pub fn shouldCollide(_: @This(), _: broadphase.ObjectLayer) bool {
        return true;
    }
}{};

/// 不过滤物体
pub const all_bodies = struct {
    pub fn shouldCollide(_: @This(), _: BodyId) bool {
        return true;
    }
}{};

/// 除了一个物体（上游 IgnoreSingleBodyFilter；比如角色自己的内部刚体）
pub const IgnoreSingleBody = struct {
    body: BodyId,
    pub fn shouldCollide(f: IgnoreSingleBody, id: BodyId) bool {
        return !id.eql(f.body);
    }
};

pub const NarrowPhaseQuery = struct {
    broad_phase: *const BroadPhase,
    bodies: *const Bodies,

    /// 物体现在的变换形状；不在宽相里时 null
    pub fn transformedShape(q: NarrowPhaseQuery, id: BodyId) ?TransformedShape {
        const b = q.bodies;
        if (!b.isValid(id)) return null;
        const rows = b.rows.slice();
        if (!rows.items(.flags)[id.index].in_broad_phase) return null;
        return .{ .position_com = rows.items(.position)[id.index], .rotation = rows.items(.rotation)[id.index], .shape = rows.items(.shape)[id.index], .body = id };
    }

    /// 宽相每找到一个物体：过滤、取变换形状、通知收集器、做窄相（`narrow(ts)`），再把收集器的提前结束上限交回宽相
    fn BodyVisitor(comptime Hit: type, comptime Collector: type, comptime BodyFilter: type, comptime Narrow: type) type {
        return struct {
            q: NarrowPhaseQuery,
            collector: Collector,
            body_filter: BodyFilter,
            narrow: Narrow,

            pub fn addHit(v: *@This(), hit: Hit) void {
                if (!v.body_filter.shouldCollide(hit.body)) return;
                const ts = v.q.transformedShape(hit.body) orelse return;
                const C = @typeInfo(Collector).pointer.child;
                if (@hasField(C, "context")) v.collector.context = &ts;
                if (@hasDecl(C, "onBody")) v.collector.onBody(hit.body);
                v.narrow.run(ts, v.collector);
                if (@hasDecl(C, "onBodyEnd")) v.collector.onBodyEnd();
                if (@hasField(C, "context")) v.collector.context = null;
            }
            pub fn earlyOutFraction(v: *const @This()) f32 {
                return v.collector.earlyOutFraction();
            }
            pub fn shouldEarlyOut(v: *const @This()) bool {
                return v.collector.shouldEarlyOut();
            }
        };
    }

    fn visit(q: NarrowPhaseQuery, comptime Hit: type, collector: anytype, body_filter: anytype, narrow: anytype) BodyVisitor(Hit, @TypeOf(collector), @TypeOf(body_filter), @TypeOf(narrow)) {
        return .{ .q = q, .collector = collector, .body_filter = body_filter, .narrow = narrow };
    }

    /// 最近的命中（凸形状当实心）；比 hit.fraction 近才更新，命中了返回 true
    pub fn castRay(q: NarrowPhaseQuery, ray: RayCastD, hit: *query.RayCastResult, bp_filter: anytype, object_filter: anytype, body_filter: anytype) bool {
        const Closest = struct {
            ray: RayCastD,
            hit: *query.RayCastResult,
            pub fn earlyOutFraction(c: *const @This()) f32 {
                return c.hit.fraction;
            }
            pub fn shouldEarlyOut(c: *const @This()) bool {
                return c.hit.fraction <= 0;
            }
        };
        const Narrow = struct {
            pub fn run(_: @This(), ts: TransformedShape, c: *Closest) void {
                _ = ts.castRay(c.ray, c.hit);
            }
        };
        var closest: Closest = .{ .ray = ray, .hit = hit };
        var v = q.visit(broadphase.RayCastBodyResult, &closest, body_filter, Narrow{});
        q.broad_phase.castRay(.{ .origin = math.cast(f32, ray.origin), .direction = ray.direction }, &v, bp_filter, object_filter);
        return hit.fraction <= 1;
    }

    /// 射线的全部命中（按收集器的规则）
    pub fn castRayAll(q: NarrowPhaseQuery, ray: RayCastD, settings: query.RayCastSettings, collector: anytype, bp_filter: anytype, object_filter: anytype, body_filter: anytype, shape_filter: anytype) void {
        const Narrow = struct {
            ray: RayCastD,
            settings: query.RayCastSettings,
            filter: @TypeOf(shape_filter),
            pub fn run(n: @This(), ts: TransformedShape, c: @TypeOf(collector)) void {
                ts.castRayAll(n.ray, n.settings, c, n.filter);
            }
        };
        var v = q.visit(broadphase.RayCastBodyResult, collector, body_filter, Narrow{ .ray = ray, .settings = settings, .filter = shape_filter });
        q.broad_phase.castRay(.{ .origin = math.cast(f32, ray.origin), .direction = ray.direction }, &v, bp_filter, object_filter);
    }

    /// 点在哪些形状里
    pub fn collidePoint(q: NarrowPhaseQuery, point: Vec3d, collector: anytype, bp_filter: anytype, object_filter: anytype, body_filter: anytype, shape_filter: anytype) void {
        const Narrow = struct {
            point: Vec3d,
            filter: @TypeOf(shape_filter),
            pub fn run(n: @This(), ts: TransformedShape, c: @TypeOf(collector)) void {
                ts.collidePoint(n.point, c, n.filter);
            }
        };
        var v = q.visit(broadphase.BodyHit, collector, body_filter, Narrow{ .point = point, .filter = shape_filter });
        q.broad_phase.collidePoint(math.cast(f32, point), &v, bp_filter, object_filter);
    }

    /// 形状（质心在 position_com）和世界里的物体碰撞；结果相对 base
    pub fn collideShape(q: NarrowPhaseQuery, s: *const Shape, scale: Vec3, position_com: Vec3d, rotation: Quat, settings: collision.CollideShapeSettings, base: Vec3d, collector: anytype, bp_filter: anytype, object_filter: anytype, body_filter: anytype, shape_filter: anytype) void {
        const Narrow = struct {
            s: *const Shape,
            scale: Vec3,
            position_com: Vec3d,
            rotation: Quat,
            settings: collision.CollideShapeSettings,
            base: Vec3d,
            filter: @TypeOf(shape_filter),
            pub fn run(n: @This(), ts: TransformedShape, c: @TypeOf(collector)) void {
                ts.collideShape(n.s, n.scale, n.position_com, n.rotation, n.settings, n.base, c, n.filter);
            }
        };
        // 包围盒按最大分离距离放大
        const com = math.Mat4.fromTrs(math.cast(f32, position_com), rotation, @splat(1));
        var bounds = s.worldBounds(com, scale);
        bounds.min -= @splat(settings.max_separation_distance);
        bounds.max += @splat(settings.max_separation_distance);
        var v = q.visit(broadphase.BodyHit, collector, body_filter, Narrow{ .s = s, .scale = scale, .position_com = position_com, .rotation = rotation, .settings = settings, .base = base, .filter = shape_filter });
        q.broad_phase.collideAabb(bounds, &v, bp_filter, object_filter);
    }

    /// 同 collideShape，但去掉网格内部边上的"幽灵"碰撞（上游 CollideShapeWithInternalEdgeRemoval）
    pub fn collideShapeWithInternalEdgeRemoval(q: NarrowPhaseQuery, s: *const Shape, scale: Vec3, position_com: Vec3d, rotation: Quat, settings_in: collision.CollideShapeSettings, base: Vec3d, collector: anytype, bp_filter: anytype, object_filter: anytype, body_filter: anytype, shape_filter: anytype) void {
        var settings = settings_in;
        settings.active_edge_mode = .collide_with_all;
        settings.collect_faces_mode = .collect_faces;
        const ier = collision.internal_edge_removal;
        var buf: [ier.typical_scratch_bytes]u8 align(16) = undefined;
        var scratch: std.heap.BufferFirstAllocator = .init(&buf, std.heap.smp_allocator);
        var wrapper: ier.InternalEdgeRemovingCollector(@typeInfo(@TypeOf(collector)).pointer.child) = .init(collector, settings.internal_edge_removal_vertex_tolerance_sq, scratch.allocator());
        defer wrapper.deinit();
        // 每个物体结束时（onBodyEnd）处理推迟的结果
        q.collideShape(s, scale, position_com, rotation, settings, base, &wrapper, bp_filter, object_filter, body_filter, shape_filter);
    }

    /// 形状扫过世界；结果相对 base
    pub fn castShape(q: NarrowPhaseQuery, cast: ShapeCastD, settings: collision.ShapeCastSettings, base: Vec3d, collector: anytype, bp_filter: anytype, object_filter: anytype, body_filter: anytype, shape_filter: anytype) void {
        const Narrow = struct {
            cast: ShapeCastD,
            settings: collision.ShapeCastSettings,
            base: Vec3d,
            filter: @TypeOf(shape_filter),
            pub fn run(n: @This(), ts: TransformedShape, c: @TypeOf(collector)) void {
                ts.castShape(n.cast, n.settings, n.base, c, n.filter);
            }
        };
        // 起点的包围盒按额外凸半径放大，沿方向扫
        const com = math.Mat4.fromTrs(math.cast(f32, cast.position_com), cast.rotation, @splat(1));
        var bounds = cast.shape.worldBounds(com, cast.scale);
        bounds.min -= @splat(settings.extra_convex_radius);
        bounds.max += @splat(settings.extra_convex_radius);
        var v = q.visit(broadphase.ShapeCastBodyResult, collector, body_filter, Narrow{ .cast = cast, .settings = settings, .base = base, .filter = shape_filter });
        q.broad_phase.castAabb(.{ .box = bounds, .direction = cast.direction }, &v, bp_filter, object_filter);
    }

    /// 包围盒碰到的物体的变换形状（收集器 `addHit(TransformedShape)`；复合形状不展开，上游展开到叶子）
    pub fn collectTransformedShapes(q: NarrowPhaseQuery, box: Aabb, collector: anytype, bp_filter: anytype, object_filter: anytype, body_filter: anytype) void {
        const Narrow = struct {
            pub fn run(_: @This(), ts: TransformedShape, c: @TypeOf(collector)) void {
                c.addHit(ts);
            }
        };
        var v = q.visit(broadphase.BodyHit, collector, body_filter, Narrow{});
        q.broad_phase.collideAabb(box, &v, bp_filter, object_filter);
    }
};
