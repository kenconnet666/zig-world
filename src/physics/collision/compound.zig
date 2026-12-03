//! 复合形状的碰撞和扫掠：遍历子形状（静态的走树，可变的逐组），包围盒过关的子形状换算变换后再分派。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/CompoundShapeVisitors.h、CompoundShape.cpp（sCastCompoundVsShape）、
//! StaticCompoundShape.cpp、MutableCompoundShape.cpp（MIT）。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const shape_root = @import("../shape/root.zig");
const cd = @import("collide.zig");
const Shape = shape_root.Shape;
const SubShape = shape_root.compound.SubShape;
const query = shape_root.query;
const Box4 = geometry.Box4;
const aabox4 = geometry.aabox4;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;
const SubShapeIdCreator = query.SubShapeIdCreator;

const stack_size = shape_root.compound.stack_size;

/// 复合形状的子形状列表和遍历（两种复合形状都有）
fn subShapesOf(s: *const Shape) []const SubShape {
    switch (s.kind) {
        inline else => |*k| {
            if (comptime isCompound(@TypeOf(k.*))) return k.subShapes();
            unreachable;
        },
    }
}

fn walk(s: *const Shape, visitor: anytype) void {
    switch (s.kind) {
        inline else => |*k| {
            if (comptime isCompound(@TypeOf(k.*))) return k.walk(visitor);
            unreachable;
        },
    }
}

fn ownBits(s: *const Shape) u6 {
    switch (s.kind) {
        inline else => |*k| {
            if (comptime isCompound(@TypeOf(k.*))) return k.ownBits();
            unreachable;
        },
    }
}

pub fn isCompound(comptime T: type) bool {
    return @hasDecl(T, "is_compound") and T.is_compound;
}

/// 形状 1 是复合形状：形状 2 的包围盒变到 1 的空间，和子形状的包围盒比。
pub fn collideCompoundVsShape(comptime may_reverse: bool, s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, settings: cd.CollideShapeSettings, collector: anytype, filter: anytype) void {
    const V = struct {
        s2: *const Shape,
        scale1: Vec3,
        scale2: Vec3,
        m1: Mat4,
        m2: Mat4,
        c1: SubShapeIdCreator,
        c2: SubShapeIdCreator,
        bits: u6,
        settings: cd.CollideShapeSettings,
        collector: @TypeOf(collector),
        filter: @TypeOf(filter),
        bounds2_in_1: Aabb,

        pub fn shouldAbort(v: *const @This()) bool {
            return v.collector.shouldEarlyOut();
        }
        pub fn shouldVisitNode(_: *const @This(), _: usize) bool {
            return true;
        }
        pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, _: usize) usize {
            return aabox4.compactTrue(b.scaled(v.scale1).overlapsBox(v.bounds2_in_1), ids);
        }
        pub fn visitShape(v: *@This(), sub: *const SubShape, index: u32) void {
            const m = v.m1.mul(sub.localTransformNoScale(v.scale1));
            cd.collideDispatch(may_reverse, sub.shape, v.s2, sub.transformScale(v.scale1), v.scale2, m, v.m2, v.c1.push(index, v.bits), v.c2, v.settings, v.collector, v.filter);
        }
    };
    var v: V = .{
        .s2 = s2,
        .scale1 = scale1,
        .scale2 = scale2,
        .m1 = m1,
        .m2 = m2,
        .c1 = c1,
        .c2 = c2,
        .bits = ownBits(s1),
        .settings = settings,
        .collector = collector,
        .filter = filter,
        .bounds2_in_1 = s2.localBounds().scaled(scale2).transformed(m1.inverseRigid().mul(m2)).expanded(@splat(settings.max_separation_distance)),
    };
    walk(s1, &v);
}

/// 形状 2 是复合形状：形状 1 的包围盒变到 2 的空间，和子形状的包围盒比。
pub fn collideShapeVsCompound(comptime may_reverse: bool, s1: *const Shape, s2: *const Shape, scale1: Vec3, scale2: Vec3, m1: Mat4, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, settings: cd.CollideShapeSettings, collector: anytype, filter: anytype) void {
    const V = struct {
        s1: *const Shape,
        scale1: Vec3,
        scale2: Vec3,
        m1: Mat4,
        m2: Mat4,
        c1: SubShapeIdCreator,
        c2: SubShapeIdCreator,
        bits: u6,
        settings: cd.CollideShapeSettings,
        collector: @TypeOf(collector),
        filter: @TypeOf(filter),
        bounds1_in_2: Aabb,

        pub fn shouldAbort(v: *const @This()) bool {
            return v.collector.shouldEarlyOut();
        }
        pub fn shouldVisitNode(_: *const @This(), _: usize) bool {
            return true;
        }
        pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, _: usize) usize {
            return aabox4.compactTrue(b.scaled(v.scale2).overlapsBox(v.bounds1_in_2), ids);
        }
        pub fn visitShape(v: *@This(), sub: *const SubShape, index: u32) void {
            const m = v.m2.mul(sub.localTransformNoScale(v.scale2));
            cd.collideDispatch(may_reverse, v.s1, sub.shape, v.scale1, sub.transformScale(v.scale2), v.m1, m, v.c1, v.c2.push(index, v.bits), v.settings, v.collector, v.filter);
        }
    };
    var v: V = .{
        .s1 = s1,
        .scale1 = scale1,
        .scale2 = scale2,
        .m1 = m1,
        .m2 = m2,
        .c1 = c1,
        .c2 = c2,
        .bits = ownBits(s2),
        .settings = settings,
        .collector = collector,
        .filter = filter,
        .bounds1_in_2 = s1.localBounds().scaled(scale1).transformed(m2.inverseRigid().mul(m1)).expanded(@splat(settings.max_separation_distance)),
    };
    walk(s2, &v);
}

/// 扫的是复合形状：每个子形状各扫一次（上游也不剪枝）。
pub fn castCompoundVsShape(comptime may_reverse: bool, cast: cd.ShapeCast, settings: cd.ShapeCastSettings, s2: *const Shape, scale2: Vec3, filter: anytype, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    const bits = ownBits(cast.shape);
    for (subShapesOf(cast.shape), 0..) |*sub, i| {
        const m = cast.center_of_mass_start.mul(sub.localTransformNoScale(cast.scale));
        const sub_cast: cd.ShapeCast = .init(sub.shape, sub.transformScale(cast.scale), m, cast.direction);
        cd.castDispatch(may_reverse, sub_cast, settings, s2, scale2, filter, m2, c1.push(@intCast(i), bits), c2, collector);
        if (collector.shouldEarlyOut()) return;
    }
}

/// 扫向复合形状：子形状的包围盒按扫掠形状的半长扩大后测射线，近的先扫。
pub fn castShapeVsCompound(comptime may_reverse: bool, cast: cd.ShapeCast, settings: cd.ShapeCastSettings, s2: *const Shape, scale2: Vec3, filter: anytype, m2: Mat4, c1: SubShapeIdCreator, c2: SubShapeIdCreator, collector: anytype) void {
    const V = struct {
        cast: cd.ShapeCast,
        settings: cd.ShapeCastSettings,
        scale2: Vec3,
        m2: Mat4,
        c1: SubShapeIdCreator,
        c2: SubShapeIdCreator,
        bits: u6,
        collector: @TypeOf(collector),
        filter: @TypeOf(filter),
        center: Vec3,
        extent: Vec3,
        inv: geometry.ray.InvDirection,
        dist: [stack_size]f32 = undefined,

        pub fn shouldAbort(v: *const @This()) bool {
            return v.collector.shouldEarlyOut();
        }
        pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
            return v.dist[top] < cd.positiveEarlyOut(v.collector);
        }
        pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
            const d = b.scaled(v.scale2).enlarged(v.extent).rayDistance(v.center, v.inv);
            return aabox4.sortReverseAndKeep(d, cd.positiveEarlyOut(v.collector), ids, v.dist[top..][0..4]);
        }
        pub fn visitShape(v: *@This(), sub: *const SubShape, index: u32) void {
            std.debug.assert(sub.isValidScale(v.scale2));
            const local = sub.localTransformNoScale(v.scale2);
            cd.castDispatch(may_reverse, v.cast.postTransformed(local.inverseRigid()), v.settings, sub.shape, sub.transformScale(v.scale2), v.filter, v.m2.mul(local), v.c1, v.c2.push(index, v.bits), v.collector);
        }
    };
    var v: V = .{
        .cast = cast,
        .settings = settings,
        .scale2 = scale2,
        .m2 = m2,
        .c1 = c1,
        .c2 = c2,
        .bits = ownBits(s2),
        .collector = collector,
        .filter = filter,
        .center = cast.shape_world_bounds.center(),
        .extent = cast.shape_world_bounds.halfExtents() + @as(Vec3, @splat(settings.extra_convex_radius)),
        .inv = .init(cast.direction),
    };
    walk(s2, &v);
}
