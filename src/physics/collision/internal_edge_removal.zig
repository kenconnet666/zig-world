//! 强化的去内部边：把网格内部边上的"幽灵"碰撞去掉（物体在由三角形拼成的平面上滑时不会被内部边绊住）。
//! 做法见 Pierre Terdiman "Contact generation for meshes"（https://www.codercorner.com/MeshContacts.pdf）：
//! 法线和三角形法线一致的面接触直接收下并把这个面的顶点记成"作废的特征"；其余的按穿透深度从深到浅处理，
//! 离接触点最近的顶点 / 边已经作废就丢掉。要求 active_edge_mode = collide_with_all、collect_faces_mode = collect_faces。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/InternalEdgeRemovingCollector.h（MIT）。
//!
//! 和上游不同（自己定的）：包在任何收集器外面的泛型收集器；临时数组先用调用方给的分配器
//!（上游是栈上 32 / 128 个、不够再堆），分配失败时这个结果不做去内部边、直接交给内层收集器。
const std = @import("std");
const math = @import("core").math;
const collide = @import("collide.zig");
const query = @import("../shape/query.zig");
const quick_sort = @import("../quick_sort.zig");
const Allocator = std.mem.Allocator;
const CollideShapeResult = collide.CollideShapeResult;
const SubShapeId = query.SubShapeId;
const BodyId = query.BodyId;
const Vec3 = math.Vec3;

/// 一般够用的临时内存（32 个推迟的结果、128 个作废的顶点），放栈上用 std.heap.BufferFirstAllocator
pub const typical_scratch_bytes = 32 * @sizeOf(CollideShapeResult) + 128 * @sizeOf(Voided) + 256;

/// 作废的特征：形状 2 的一个顶点，带碰它的形状 1 的子形状编号（形状 1 是复合形状时各子形状分开记）
const Voided = struct {
    feature: Vec3,
    sub_shape_id: SubShapeId,
};

pub fn InternalEdgeRemovingCollector(comptime Chained: type) type {
    return struct {
        const Self = @This();

        chained: *Chained,
        vertex_tolerance_sq: f32,
        gpa: Allocator,
        voided: std.ArrayList(Voided) = .empty,
        delayed: std.ArrayList(CollideShapeResult) = .empty,
        /// 世界查询填的当前物体（转给内层收集器）
        body: BodyId = .invalid,
        context: if (@hasField(Chained, "context")) @FieldType(Chained, "context") else void = if (@hasField(Chained, "context")) null else {},

        pub fn init(chained: *Chained, vertex_tolerance_sq: f32, gpa: Allocator) Self {
            return .{ .chained = chained, .vertex_tolerance_sq = vertex_tolerance_sq, .gpa = gpa };
        }

        pub fn deinit(s: *Self) void {
            s.voided.deinit(s.gpa);
            s.delayed.deinit(s.gpa);
        }

        fn isVoided(s: *const Self, id: SubShapeId, v: Vec3) bool {
            for (s.voided.items) |vf| {
                if (vf.sub_shape_id.value == id.value and math.isClose(v, vf.feature, s.vertex_tolerance_sq)) return true;
            }
            return false;
        }

        /// 这个面的顶点都记成作废
        fn voidFeatures(s: *Self, r: *const CollideShapeResult) void {
            for (r.shape2_face.items()) |v| {
                if (!s.isVoided(r.sub_shape_id1, v)) s.voided.append(s.gpa, .{ .feature = v, .sub_shape_id = r.sub_shape_id1 }) catch return;
            }
        }

        fn chain(s: *Self, r: *const CollideShapeResult) void {
            if (@hasField(Chained, "context")) s.chained.context = s.context;
            s.chained.addHit(r.*);
        }

        fn chainAndVoid(s: *Self, r: *const CollideShapeResult) void {
            s.chain(r);
            s.voidFeatures(r);
        }

        pub fn addHit(s: *Self, r: CollideShapeResult) void {
            const face = r.shape2_face.items();
            // 至少三角形才算得出法线
            if (face.len < 3) return s.chainAndVoid(&r);
            const triangle_normal = math.cross(face[1] - face[0], face[2] - face[0]);
            const triangle_normal_len = math.length(triangle_normal);
            if (triangle_normal_len < 1e-6) return s.chainAndVoid(&r);
            // 接触法线和三角形法线在 1° 内：当成面接触，马上收下
            const contact_normal = -r.penetration_axis;
            const contact_normal_len = math.length(r.penetration_axis);
            if (math.dot(triangle_normal, contact_normal) > 0.999848 * contact_normal_len * triangle_normal_len) return s.chainAndVoid(&r);
            // 推迟到 flush
            s.delayed.append(s.gpa, r) catch s.chain(&r);
        }

        /// 结果都加完之后处理推迟的（世界查询在每个物体结束时调，onBodyEnd）
        pub fn flush(s: *Self) void {
            defer {
                s.voided.clearRetainingCapacity();
                s.delayed.clearRetainingCapacity();
            }
            const n = s.delayed.items.len;
            if (n == 0) return;
            // 按穿透从深到浅
            var idx_buf: [32]u32 = undefined;
            const indices: []u32 = if (n <= idx_buf.len) idx_buf[0..n] else s.gpa.alloc(u32, n) catch {
                // 排不了序：不去内部边，全部交出去
                for (s.delayed.items) |*r| s.chain(r);
                return;
            };
            defer if (n > idx_buf.len) s.gpa.free(indices);
            for (indices, 0..) |*x, i| x.* = @intCast(i);
            quick_sort.quickSort(u32, indices, s.delayed.items, struct {
                fn lt(d: []const CollideShapeResult, l: u32, r: u32) bool {
                    return d[l].penetration_depth > d[r].penetration_depth;
                }
            }.lt);
            for (indices) |di| {
                const r = &s.delayed.items[di];
                const face = r.shape2_face.items();
                // 离接触点最近的顶点或边
                var best_dist_sq: f32 = std.math.floatMax(f32);
                var best_v1: usize = 0;
                var best_v2: usize = 0;
                var v1_idx = face.len - 1;
                var v1 = face[v1_idx] - r.contact_point_on2;
                for (face, 0..) |p2, v2_idx| {
                    const v2 = p2 - r.contact_point_on2;
                    const v1_v2 = v2 - v1;
                    const denominator = math.lengthSq(v1_v2);
                    const eps = std.math.floatEps(f32);
                    if (denominator < eps * eps) {
                        // 退化：当成 v1 最近，v2 之后会测到
                        const d = math.lengthSq(v1);
                        if (d < best_dist_sq) {
                            best_dist_sq = d;
                            best_v1 = v1_idx;
                            best_v2 = v1_idx;
                        }
                    } else {
                        // 同 ClosestPoint 的重心坐标
                        const fraction = -math.dot(v1, v1_v2) / denominator;
                        if (fraction < 1.0e-6) {
                            const d = math.lengthSq(v1);
                            if (d < best_dist_sq) {
                                best_dist_sq = d;
                                best_v1 = v1_idx;
                                best_v2 = v1_idx;
                            }
                        } else if (fraction < 1.0 - 1.0e-6) {
                            const closest = v1 + math.scale(v1_v2, fraction);
                            const d = math.lengthSq(closest);
                            if (d < best_dist_sq) {
                                best_dist_sq = d;
                                best_v1 = v1_idx;
                                best_v2 = v2_idx;
                            }
                        }
                        // 否则 v2 最近，之后会测到
                    }
                    v1_idx = v2_idx;
                    v1 = v2;
                }
                const voided = s.isVoided(r.sub_shape_id1, face[best_v1]) and (best_v1 == best_v2 or s.isVoided(r.sub_shape_id1, face[best_v2]));
                if (!voided) s.chain(r);
                s.voidFeatures(r);
            }
        }

        pub fn earlyOutFraction(s: *const Self) f32 {
            return s.chained.earlyOutFraction();
        }
        pub fn shouldEarlyOut(s: *const Self) bool {
            return s.chained.shouldEarlyOut();
        }
        pub fn bodyId(s: *const Self) BodyId {
            return s.body;
        }
        pub fn onBody(s: *Self, body: BodyId) void {
            if (@hasDecl(Chained, "onBody")) s.chained.onBody(body);
        }
        pub fn onBodyEnd(s: *Self) void {
            s.flush();
            if (@hasDecl(Chained, "onBodyEnd")) s.chained.onBodyEnd();
        }
    };
}

/// 形状对形状碰撞，去掉内部边（上游 InternalEdgeRemovingCollector::sCollideShapeVsShape）；settings 要 collide_with_all + collect_faces
pub fn collideShapeVsShape(s1: anytype, s2: anytype, scale1: Vec3, scale2: Vec3, m1: math.Mat4, m2: math.Mat4, c1: query.SubShapeIdCreator, c2: query.SubShapeIdCreator, settings: collide.CollideShapeSettings, collector: anytype, filter: anytype) void {
    std.debug.assert(settings.active_edge_mode == .collide_with_all);
    std.debug.assert(settings.collect_faces_mode == .collect_faces);
    var buf: [typical_scratch_bytes]u8 align(16) = undefined;
    var scratch: std.heap.BufferFirstAllocator = .init(&buf, std.heap.smp_allocator);
    var wrapper: InternalEdgeRemovingCollector(@typeInfo(@TypeOf(collector)).pointer.child) = .init(collector, settings.internal_edge_removal_vertex_tolerance_sq, scratch.allocator());
    defer wrapper.deinit();
    wrapper.body = collector.bodyId();
    collide.collideShapeVsShape(s1, s2, scale1, scale2, m1, m2, c1, c2, settings, &wrapper, filter);
    wrapper.flush();
}
