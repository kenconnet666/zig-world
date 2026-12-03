//! 接触事件：接触流形、接触约束的参数、接触监听器接口，和步进后在所有者线程上取的接触事件队列。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/ContactListener.h、Shape/SubShapeIDPair.h（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 监听器是 `ptr + vtable`（和 std.mem.Allocator 一样），回调都可以不给；`ContactListener.of` 按实现类型有哪些方法生成。
//!   物体用编号 + `*const Bodies` 给（上游给 `const Body &`）。
//! - 回调和上游一样在找碰撞的工作线程上来（要改接触设置只能当场做）；只想知道"碰上 / 分开了"的用 `ContactEvents`：
//!   各线程原子地记进定长队列，步进后在所有者线程上按确定的顺序取。
const std = @import("std");
const math = @import("core").math;
const manifold_mod = @import("../collision/manifold.zig");
const query = @import("../shape/query.zig");
const body_mod = @import("../body/root.zig");
const CollideShapeResult = @import("../collision/root.zig").CollideShapeResult;
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;
const Bodies = body_mod.Bodies;
const BodyId = body_mod.BodyId;
const SubShapeId = query.SubShapeId;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;

/// 子形状对（上游 SubShapeIDPair）：物体 1、子形状 1、物体 2、子形状 2，各 32 位；物体 1 的编号小。接触缓存的键
pub const SubShapeIdPair = extern struct {
    body1: u32,
    sub1: u32,
    body2: u32,
    sub2: u32,

    pub fn bodyId1(k: SubShapeIdPair) BodyId {
        return .fromRaw(k.body1);
    }

    pub fn bodyId2(k: SubShapeIdPair) BodyId {
        return .fromRaw(k.body2);
    }

    /// FNV-1a，按内存里的 16 个字节（上游 HashBytes）
    pub fn hash(k: SubShapeIdPair) u64 {
        var h: u64 = 0xcbf29ce484222325;
        for (std.mem.asBytes(&k)) |byte| {
            h ^= byte;
            h *%= 0x100000001b3;
        }
        return h;
    }

    fn lessThan(a: SubShapeIdPair, b: SubShapeIdPair) bool {
        if (a.body1 != b.body1) return a.body1 < b.body1;
        if (a.body2 != b.body2) return a.body2 < b.body2;
        if (a.sub1 != b.sub1) return a.sub1 < b.sub1;
        return a.sub2 < b.sub2;
    }
};

pub const ContactPoints = manifold_mod.ContactPoints;

/// 两个物体之间的接触面（上游 ContactManifold）
pub const ContactManifold = struct {
    /// 接触点都相对这个点（通常是物体 1 的质心）
    base_offset: Vec3d,
    /// 把物体 2 沿最短路径挪出碰撞的方向（单位长）
    world_space_normal: Vec3,
    /// 穿透深度；为负时是预测接触（还没碰上）
    penetration_depth: f32,
    sub_shape_id1: SubShapeId,
    sub_shape_id2: SubShapeId,
    points_on1: ContactPoints = .{},
    points_on2: ContactPoints = .{},

    pub fn swapShapes(m: ContactManifold) ContactManifold {
        return .{
            .base_offset = m.base_offset,
            .world_space_normal = -m.world_space_normal,
            .penetration_depth = m.penetration_depth,
            .sub_shape_id1 = m.sub_shape_id2,
            .sub_shape_id2 = m.sub_shape_id1,
            .points_on1 = m.points_on2,
            .points_on2 = m.points_on1,
        };
    }
};

/// 接触约束的参数（上游 ContactSettings；接触监听器可以改）
pub const ContactSettings = struct {
    combined_friction: f32,
    combined_restitution: f32,
    /// 逆质量 / 逆惯量的倍数（0 = 当成无穷重，2 = 当成一半重）
    inv_mass_scale1: f32 = 1,
    inv_inertia_scale1: f32 = 1,
    inv_mass_scale2: f32 = 1,
    inv_inertia_scale2: f32 = 1,
    /// 当传感器处理（只报告接触，不产生碰撞响应）
    is_sensor: bool,
    /// 物体 2 相对物体 1 的表面速度（传送带）
    relative_linear_surface_velocity: Vec3 = @splat(0),
    relative_angular_surface_velocity: Vec3 = @splat(0),
};

/// 验证回调的结果（上游 ValidateResult）：按"接受得最强 → 拒绝得最强"排
pub const ValidateResult = enum(u8) {
    /// 接受这个和这对物体之后的所有接触（不再问）
    accept_all_contacts_for_this_body_pair,
    /// 只接受这个（这对物体的下一个接触还问）
    accept_contact,
    /// 只拒绝这个
    reject_contact,
    /// 拒绝这个和这对物体这一步之后的所有接触
    reject_all_contacts_for_this_body_pair,
};

/// 接触监听器（上游 ContactListener）。回调在找碰撞的工作线程上同时来（同一对物体的不并发），只能读物体、不能改物理状态：
/// - validate：碰撞检测之后、建约束之前；物体 1 的运动方式 ≥ 物体 2（动态 > 运动学 > 静态），一样时编号小的在前；
///   碰撞结果相对 base_offset。这时拒绝已经很贵了，大部分应该在层过滤里筛掉
/// - added / persisted：新的 / 上一步也有的接触（物体 1 的编号小），可以改接触设置（传感器不能改成非传感器）；
///   缓存里抄来的 persisted 没有原始穿透深度，按接触点估的
/// - removed：上一步有、这一步没有的接触（物体可能已经删了；子形状编号是上一步的）
pub const ContactListener = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        validate: ?*const fn (ptr: *anyopaque, bodies: *const Bodies, body1: BodyId, body2: BodyId, base_offset: Vec3d, result: *const CollideShapeResult) ValidateResult = null,
        added: ?*const fn (ptr: *anyopaque, bodies: *const Bodies, body1: BodyId, body2: BodyId, manifold: *const ContactManifold, settings: *ContactSettings) void = null,
        persisted: ?*const fn (ptr: *anyopaque, bodies: *const Bodies, body1: BodyId, body2: BodyId, manifold: *const ContactManifold, settings: *ContactSettings) void = null,
        removed: ?*const fn (ptr: *anyopaque, pair: SubShapeIdPair) void = null,
    };

    /// 按 T 有哪些方法（validate / added / persisted / removed，参数同 VTable 去掉 ptr）接上回调
    pub fn of(comptime T: type, impl: *T) ContactListener {
        const gen = struct {
            fn self(p: *anyopaque) *T {
                // 安全：ptr 只由下面的 .ptr = impl（*T）设置
                return @ptrCast(@alignCast(p));
            }
            fn validate(p: *anyopaque, b: *const Bodies, b1: BodyId, b2: BodyId, base: Vec3d, r: *const CollideShapeResult) ValidateResult {
                return self(p).validate(b, b1, b2, base, r);
            }
            fn added(p: *anyopaque, b: *const Bodies, b1: BodyId, b2: BodyId, m: *const ContactManifold, s: *ContactSettings) void {
                self(p).added(b, b1, b2, m, s);
            }
            fn persisted(p: *anyopaque, b: *const Bodies, b1: BodyId, b2: BodyId, m: *const ContactManifold, s: *ContactSettings) void {
                self(p).persisted(b, b1, b2, m, s);
            }
            fn removed(p: *anyopaque, pair: SubShapeIdPair) void {
                self(p).removed(pair);
            }
            const vtable: VTable = .{
                .validate = if (@hasDecl(T, "validate")) validate else null,
                .added = if (@hasDecl(T, "added")) added else null,
                .persisted = if (@hasDecl(T, "persisted")) persisted else null,
                .removed = if (@hasDecl(T, "removed")) removed else null,
            };
        };
        return .{ .ptr = impl, .vtable = &gen.vtable };
    }
};

/// 一个接触事件
pub const ContactEvent = struct {
    pub const Kind = enum(u8) { added, persisted, removed };
    kind: Kind,
    pair: SubShapeIdPair,
    /// added / persisted：把物体 2 挤出去的世界法线、接触点（物体 2 表面上各点的平均）、穿透深度；removed 时是 0
    normal: Vec3 = @splat(0),
    point: Vec3d = @splat(0),
    penetration_depth: f32 = 0,
    /// 有一边是传感器（或监听器把它当成传感器）
    is_sensor: bool = false,

    fn lessThan(_: void, a: ContactEvent, b: ContactEvent) bool {
        if (a.kind != b.kind) return @intFromEnum(a.kind) < @intFromEnum(b.kind);
        return a.pair.lessThan(b.pair);
    }
};

/// 接触事件队列：当监听器挂上（`listener()`），步进里各线程原子地记，步进后在所有者线程上 `drain` 取
///（按种类、物体对、子形状对排好，和线程数、调度无关）。容量是定的，满了丢掉并计数。
/// 只要事件、不改接触设置时用它；两个都要时在自己的监听器里调 `push`
pub const ContactEvents = struct {
    events: []ContactEvent,
    len: Atomic(u32) = .init(0),
    /// 队列满了丢掉的个数
    dropped: Atomic(u32) = .init(0),

    pub fn init(gpa: Allocator, capacity: u32) Allocator.Error!ContactEvents {
        return .{ .events = try gpa.alloc(ContactEvent, capacity) };
    }

    pub fn deinit(q: *ContactEvents, gpa: Allocator) void {
        gpa.free(q.events);
        q.* = undefined;
    }

    pub fn listener(q: *ContactEvents) ContactListener {
        return .of(ContactEvents, q);
    }

    /// 记一个事件（多个线程可以同时记）
    pub fn push(q: *ContactEvents, e: ContactEvent) void {
        const i = q.len.fetchAdd(1, .monotonic);
        if (i < q.events.len) q.events[i] = e else _ = q.dropped.fetchAdd(1, .monotonic);
    }

    /// 步进之后：排好序的事件（到下一次 `clear` 或步进之前有效）
    pub fn drain(q: *ContactEvents) []const ContactEvent {
        const n = @min(q.len.load(.monotonic), q.events.len);
        const items = q.events[0..n];
        std.sort.pdq(ContactEvent, items, {}, ContactEvent.lessThan);
        return items;
    }

    pub fn clear(q: *ContactEvents) void {
        q.len.store(0, .monotonic);
        q.dropped.store(0, .monotonic);
    }

    fn record(q: *ContactEvents, kind: ContactEvent.Kind, b1: BodyId, b2: BodyId, m: *const ContactManifold, s: *const ContactSettings) void {
        var point: Vec3 = @splat(0);
        const on2 = m.points_on2.items();
        for (on2) |p| point += p;
        if (on2.len > 0) point = math.scale(point, 1 / @as(f32, @floatFromInt(on2.len)));
        q.push(.{
            .kind = kind,
            .pair = .{ .body1 = b1.raw(), .sub1 = m.sub_shape_id1.value, .body2 = b2.raw(), .sub2 = m.sub_shape_id2.value },
            .normal = m.world_space_normal,
            .point = m.base_offset + math.cast(f64, point),
            .penetration_depth = m.penetration_depth,
            .is_sensor = s.is_sensor,
        });
    }

    pub fn added(q: *ContactEvents, _: *const Bodies, b1: BodyId, b2: BodyId, m: *const ContactManifold, s: *ContactSettings) void {
        q.record(.added, b1, b2, m, s);
    }

    pub fn persisted(q: *ContactEvents, _: *const Bodies, b1: BodyId, b2: BodyId, m: *const ContactManifold, s: *ContactSettings) void {
        q.record(.persisted, b1, b2, m, s);
    }

    pub fn removed(q: *ContactEvents, pair: SubShapeIdPair) void {
        q.push(.{ .kind = .removed, .pair = pair });
    }
};
