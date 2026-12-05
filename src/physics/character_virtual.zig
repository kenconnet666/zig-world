//! 虚拟角色（上游 CharacterVirtual）：不是刚体，只靠碰撞查询移动——按设的速度扫过世界、沿碰到的面滑动，
//! 判断站在什么上（地面 / 太陡的坡 / 不支撑 / 空中），能推动态物体、给脚下的物体加重力冲量，可以上台阶、贴地。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Character/CharacterBase.h / .cpp、CharacterVirtual.h / .cpp、CharacterID.h（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 角色不记物理系统：要用世界的操作都把世界（任何 `World(...)` 的指针）传进来；过滤器合成一个 `Filters`
//!   （宽相层、对象层、物体、形状）；临时内存用调用方给的 arena（上游 TempAllocator），活动接触和监听器的记录用角色自己的 gpa。
//! - 监听器是 `ptr + vtable`（回调都可以不给，`CharacterContactListener.of` 按实现类型的方法生成）。
//! - 角色之间的碰撞是一个具体的列表类型 `CharacterVsCharacter`（上游是虚接口 + Simple 实现）：要更快的结构时再抽接口。
//! - 内部刚体不能指定编号（上游 mInnerBodyIDOverride）；不做保存 / 恢复状态、调试绘制。
//! - CharacterBase 只有这一个子类用，合进来。
const std = @import("std");
const math = @import("core").math;
const body_mod = @import("body/root.zig");
const bodies_impl = @import("body/bodies.zig");
const collision = @import("collision/root.zig");
const shape_root = @import("shape/root.zig");
const geometry = @import("geometry/root.zig");
const npq = @import("narrow_phase_query.zig");
const ObjectLayer = @import("broadphase/root.zig").ObjectLayer;
const quick_sort = @import("quick_sort.zig");
const settings_mod = @import("settings.zig");
const Allocator = std.mem.Allocator;
const BodyId = body_mod.BodyId;
const MotionType = body_mod.MotionType;
const Shape = shape_root.Shape;
const Material = shape_root.Material;
const query = shape_root.query;
const SubShapeId = query.SubShapeId;
const TransformedShape = collision.TransformedShape;
const CollideShapeResult = collision.CollideShapeResult;
const ShapeCastResult = collision.ShapeCastResult;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const Mat4 = math.Mat4;
const Plane = math.Plane;
const max_float = std.math.floatMax(f32);

/// 角色的编号（上游 CharacterID）：建角色时从全局计数领，0 是无效
pub const CharacterId = enum(u32) {
    invalid = 0,
    _,

    var next: std.atomic.Value(u32) = .init(1);

    /// 下一个编号（多个线程同时建角色也不重复）
    pub fn nextId() CharacterId {
        while (true) {
            const v = next.fetchAdd(1, .monotonic);
            if (v != 0) return @enumFromInt(v);
        }
    }
};

/// 站在什么上（上游 EGroundState）
pub const GroundState = enum {
    /// 站在地上，可以自由走
    on_ground,
    /// 在太陡的坡上，往上走不动了；要滑下去时由调用方加向下的速度
    on_steep_ground,
    /// 碰着东西，但它撑不住角色（应该往下掉）；ground* 是碰着的那个东西
    not_supported,
    /// 在空中，什么都没碰着
    in_air,
};

pub const Settings = struct {
    /// 角色的上方向
    up: Vec3 = .{ 0, 1, 0 },
    /// 角色本地的平面：在它后面的接触才能支撑角色，前面的只当碰撞。默认任何接触都行
    supporting_volume: Plane = .init(.{ 0, 1, 0 }, -1.0e10),
    /// 能走上去的最大坡度（弧度）
    max_slope_angle: f32 = 50.0 * std.math.pi / 180.0,
    /// 角色的形状，底部应该在原点（比如胶囊往上挪半高）
    shape: *const Shape,
    /// 编号；null 时自动领一个
    id: ?CharacterId = null,
    /// 质量（kg）：站在物体上时按它往下压
    mass: f32 = 70,
    /// 推别的物体的最大力（N）
    max_strength: f32 = 100,
    /// 形状在角色本地的额外偏移
    shape_offset: Vec3 = @splat(0),
    /// 背面三角形挡不挡（要两面都挡的三角形用 collide_with_back_faces）
    back_face_mode: query.BackFaceMode = .collide_with_back_faces,
    /// 形状外面多远内的接触先找出来（预测接触）；0 多半会卡住，太大会有幽灵碰撞
    predictive_contact_distance: f32 = 0.1,
    /// 一次移动最多几轮碰撞
    max_collision_iterations: u32 = 5,
    /// 解约束时最多试几次
    max_constraint_iterations: u32 = 15,
    /// 剩下的时间少于它就算走完了
    min_time_remaining: f32 = 1.0e-4,
    /// 能接受穿进几何体多深
    collision_tolerance: f32 = 1.0e-3,
    /// 和几何体保持的距离（扫掠少碰东西、不容易卡住）
    character_padding: f32 = 0.02,
    /// 最多收集几个碰撞结果
    max_num_hits: u32 = 256,
    /// 超过 max_num_hits 时合并法线夹角小于这个角（余弦）的结果；-1 不合并
    hit_reduction_cos_max_angle: f32 = 0.999,
    /// 多花些功夫去掉网格内部边上的幽灵接触（在凸边的网格上走得更顺）
    enhanced_internal_edge_removal: bool = false,
    /// 穿透多快解掉：0 不解，1 一步解完
    penetration_recovery_speed: f32 = 1,
    /// 可选的内部刚体（运动学）：让射线、别的物体、接触监听器"看得见"角色
    inner_body_shape: ?*Shape = null,
    inner_body_layer: ObjectLayer = 0,
};

/// 监听器能改的接触行为（上游 CharacterContactSettings）
pub const CharacterContactSettings = struct {
    /// 对方能推角色
    can_push_character: bool = true,
    /// 角色能给对方冲量（只对刚体有效）
    can_receive_impulses: bool = true,
};

/// 接触的键（上游 CharacterContactKey）：对方是物体（body_b 有效）或者角色（character_id_b 有效）加子形状
pub const ContactKey = struct {
    body_b: BodyId = .invalid,
    character_id_b: CharacterId = .invalid,
    sub_shape_id_b: SubShapeId = .empty,

    pub fn isSameBody(a: ContactKey, b: ContactKey) bool {
        return a.body_b.eql(b.body_b) and a.character_id_b == b.character_id_b;
    }

    pub fn eql(a: ContactKey, b: ContactKey) bool {
        return a.isSameBody(b) and a.sub_shape_id_b.value == b.sub_shape_id_b.value;
    }

    /// 上游按 12 个字节做 HashBytes
    fn hash(k: ContactKey) u64 {
        var h: u64 = 0xcbf29ce484222325;
        for ([_]u32{ k.body_b.raw(), @intFromEnum(k.character_id_b), k.sub_shape_id_b.value }) |word| {
            for (std.mem.asBytes(&word)) |byte| {
                h ^= byte;
                h *%= 0x100000001b3;
            }
        }
        return h;
    }

    const Context = struct {
        pub fn hash(_: Context, k: ContactKey) u64 {
            return k.hash();
        }
        pub fn eql(_: Context, a: ContactKey, b: ContactKey) bool {
            return a.eql(b);
        }
    };
};

/// 角色和物体 / 别的角色的一个接触（上游 CharacterContact）
pub const CharacterContact = struct {
    body_b: BodyId = .invalid,
    character_id_b: CharacterId = .invalid,
    sub_shape_id_b: SubShapeId = .empty,
    /// 接触点（世界）
    position: Vec3d = .{ 0, 0, 0 },
    /// 接触点的速度
    linear_velocity: Vec3 = @splat(0),
    /// 接触法线，指向角色
    contact_normal: Vec3 = @splat(0),
    /// 表面法线：背面接触时翻过来；接触法线更朝上时等于接触法线
    surface_normal: Vec3 = @splat(0),
    /// 到接触的距离：≤ 0 是真碰上，> 0 是预测接触
    distance: f32 = 0,
    /// 在扫掠路径上的比例
    fraction: f32 = 0,
    motion_type_b: MotionType = .static,
    is_sensor_b: bool = false,
    /// 对方角色（不是 null 时）；经活动接触列表拿到时可能已经销毁，用 character_id_b
    character_b: ?*const CharacterVirtual = null,
    user_data: u64 = 0,
    material: Material = 0,
    /// 真的碰上过（预测接触可能一直没碰上）
    had_collision: bool = false,
    /// 被验证回调丢弃了，或者对方是传感器
    was_discarded: bool = false,
    /// 接触点的速度能推角色
    can_push_character: bool = true,
    /// 来自背面三角形 / 形状
    is_back_facing_contact: bool = false,

    pub fn key(c: CharacterContact) ContactKey {
        return .{ .body_b = c.body_b, .character_id_b = c.character_id_b, .sub_shape_id_b = c.sub_shape_id_b };
    }

    pub fn isSameBody(a: CharacterContact, b: CharacterContact) bool {
        return a.key().isSameBody(b.key());
    }

    /// 排序让顺序确定（宽相给的顺序不确定；上游 ContactOrderingPredicate）
    fn lessThan(_: void, l: CharacterContact, r: CharacterContact) bool {
        if (!l.body_b.eql(r.body_b)) return l.body_b.raw() < r.body_b.raw();
        if (l.character_id_b != r.character_id_b) return @intFromEnum(l.character_id_b) < @intFromEnum(r.character_id_b);
        return l.sub_shape_id_b.value < r.sub_shape_id_b.value;
    }
};

/// 角色碰到东西时的回调（上游 CharacterContactListener）。都可以不给：
/// - adjust_body_velocity：调整角色看到的物体速度（传送带、飞船里的惯性抵消）
/// - validate：能不能和这个接触碰（返回 false 丢弃）
/// - added / persisted / removed：第一次碰上 / 一直碰着 / 不碰了（物体可能已经删了）；added / persisted 可以改接触行为
/// - solve：解约束时用到这个接触，可以改算出来的角色速度（比如不让沿某些面滑）
/// 和角色碰撞的版本（character_*）参数里是对方角色
pub const CharacterContactListener = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        adjust_body_velocity: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, body: BodyId, linear: *Vec3, angular: *Vec3) void = null,
        validate: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, contact: *const CharacterContact) bool = null,
        added: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, contact: *const CharacterContact, s: *CharacterContactSettings) void = null,
        persisted: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, contact: *const CharacterContact, s: *CharacterContactSettings) void = null,
        removed: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, body: BodyId, sub_shape: SubShapeId) void = null,
        character_validate: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, contact: *const CharacterContact) bool = null,
        character_added: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, contact: *const CharacterContact, s: *CharacterContactSettings) void = null,
        character_persisted: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, contact: *const CharacterContact, s: *CharacterContactSettings) void = null,
        character_removed: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, other: CharacterId, sub_shape: SubShapeId) void = null,
        solve: ?*const fn (ptr: *anyopaque, ch: *const CharacterVirtual, contact: *const CharacterContact, character_velocity: Vec3, new_velocity: *Vec3) void = null,
    };

    /// 按 T 有哪些同名方法（参数同 VTable 去掉 ptr）接上回调
    pub fn of(comptime T: type, impl: *T) CharacterContactListener {
        const gen = struct {
            fn self(p: *anyopaque) *T {
                // 安全：ptr 只由下面的 .ptr = impl（*T）设置
                return @ptrCast(@alignCast(p));
            }
            fn adjustBodyVelocity(p: *anyopaque, ch: *const CharacterVirtual, b: BodyId, l: *Vec3, a: *Vec3) void {
                self(p).adjust_body_velocity(ch, b, l, a);
            }
            fn validate(p: *anyopaque, ch: *const CharacterVirtual, c: *const CharacterContact) bool {
                return self(p).validate(ch, c);
            }
            fn added(p: *anyopaque, ch: *const CharacterVirtual, c: *const CharacterContact, s: *CharacterContactSettings) void {
                self(p).added(ch, c, s);
            }
            fn persisted(p: *anyopaque, ch: *const CharacterVirtual, c: *const CharacterContact, s: *CharacterContactSettings) void {
                self(p).persisted(ch, c, s);
            }
            fn removed(p: *anyopaque, ch: *const CharacterVirtual, b: BodyId, sub: SubShapeId) void {
                self(p).removed(ch, b, sub);
            }
            fn characterValidate(p: *anyopaque, ch: *const CharacterVirtual, c: *const CharacterContact) bool {
                return self(p).character_validate(ch, c);
            }
            fn characterAdded(p: *anyopaque, ch: *const CharacterVirtual, c: *const CharacterContact, s: *CharacterContactSettings) void {
                self(p).character_added(ch, c, s);
            }
            fn characterPersisted(p: *anyopaque, ch: *const CharacterVirtual, c: *const CharacterContact, s: *CharacterContactSettings) void {
                self(p).character_persisted(ch, c, s);
            }
            fn characterRemoved(p: *anyopaque, ch: *const CharacterVirtual, other: CharacterId, sub: SubShapeId) void {
                self(p).character_removed(ch, other, sub);
            }
            fn solve(p: *anyopaque, ch: *const CharacterVirtual, c: *const CharacterContact, v: Vec3, nv: *Vec3) void {
                self(p).solve(ch, c, v, nv);
            }
            const vtable: VTable = .{
                .adjust_body_velocity = if (@hasDecl(T, "adjust_body_velocity")) adjustBodyVelocity else null,
                .validate = if (@hasDecl(T, "validate")) validate else null,
                .added = if (@hasDecl(T, "added")) added else null,
                .persisted = if (@hasDecl(T, "persisted")) persisted else null,
                .removed = if (@hasDecl(T, "removed")) removed else null,
                .character_validate = if (@hasDecl(T, "character_validate")) characterValidate else null,
                .character_added = if (@hasDecl(T, "character_added")) characterAdded else null,
                .character_persisted = if (@hasDecl(T, "character_persisted")) characterPersisted else null,
                .character_removed = if (@hasDecl(T, "character_removed")) characterRemoved else null,
                .solve = if (@hasDecl(T, "solve")) solve else null,
            };
        };
        return .{ .ptr = impl, .vtable = &gen.vtable };
    }
};

/// 角色之间的碰撞（上游 CharacterVsCharacterCollisionSimple）：挨个和登记的角色比，角色多时换成层次结构。
/// 不是线程安全的：同一时间只能有一个角色在用它查碰撞
pub const CharacterVsCharacter = struct {
    characters: std.ArrayList(*const CharacterVirtual) = .empty,

    pub fn deinit(s: *CharacterVsCharacter, gpa: Allocator) void {
        s.characters.deinit(gpa);
    }

    pub fn add(s: *CharacterVsCharacter, gpa: Allocator, c: *const CharacterVirtual) Allocator.Error!void {
        try s.characters.append(gpa, c);
    }

    pub fn remove(s: *CharacterVsCharacter, c: *const CharacterVirtual) void {
        for (s.characters.items, 0..) |x, i| {
            if (x == c) {
                _ = s.characters.orderedRemove(i);
                return;
            }
        }
    }

    /// 角色（质心变换 com_position / rotation）和其他角色碰撞；结果相对 base（对方角色经 collector.other_character 给）
    fn collide(s: *const CharacterVsCharacter, ch: *const CharacterVirtual, com_position: Vec3d, rotation: Quat, settings: collision.CollideShapeSettings, base: Vec3d, collector: anytype) void {
        const one: Vec3 = @splat(1);
        const t1 = Mat4.fromTrs(math.cast(f32, com_position - base), rotation, one);
        const bounds1 = ch.shape.worldBounds(t1, one);
        var cs = settings;
        for (s.characters.items) |c| {
            if (c == ch or collector.shouldEarlyOut()) continue;
            const com2 = c.centerOfMassTransform();
            const t2 = Mat4.fromTrs(math.cast(f32, com2.position - base), com2.rotation, one);
            // 要算上对方角色的外壳（padding）
            cs.max_separation_distance = settings.max_separation_distance + c.character_padding;
            var bounds2 = c.shape.worldBounds(t2, one);
            bounds2.min -= @splat(cs.max_separation_distance);
            bounds2.max += @splat(cs.max_separation_distance);
            if (!bounds1.overlaps(bounds2)) continue;
            collector.other_character = c;
            collector.body = .invalid;
            // 和对方不带外壳的形状碰撞，GetContactsAtPosition 里再修正距离
            collision.collideShapeVsShape(ch.shape, c.shape, one, one, t1, t2, .{}, .{}, cs, collector, shape_root.no_filter);
        }
        collector.other_character = null;
    }

    /// 角色从质心变换扫 direction，和其他角色碰撞；结果相对 base
    fn cast(s: *const CharacterVsCharacter, ch: *const CharacterVirtual, com_position: Vec3d, rotation: Quat, direction: Vec3, settings: collision.ShapeCastSettings, base: Vec3d, collector: anytype) void {
        const one: Vec3 = @splat(1);
        const shape_cast: collision.ShapeCastD = .{ .shape = ch.shape, .position_com = com_position, .rotation = rotation, .direction = direction };
        const local = shape_cast.relativeTo(base);
        const start_bounds = ch.shape.worldBounds(Mat4.fromTrs(math.cast(f32, com_position - base), rotation, one), one);
        const origin = start_bounds.center();
        const extents = start_bounds.halfExtents() + @as(Vec3, @splat(settings.extra_convex_radius));
        var cs = settings;
        for (s.characters.items) |c| {
            if (c == ch or collector.shouldEarlyOut()) continue;
            const com2 = c.centerOfMassTransform();
            const t2 = Mat4.fromTrs(math.cast(f32, com2.position - base), com2.rotation, one);
            cs.extra_convex_radius = settings.extra_convex_radius + c.character_padding;
            // 包围盒先用射线扫一下
            var bounds2 = c.shape.worldBounds(t2, one);
            bounds2.min -= extents + @as(Vec3, @splat(c.character_padding));
            bounds2.max += extents + @as(Vec3, @splat(c.character_padding));
            if (geometry.ray.rayAabb(origin, .init(direction), bounds2.min, bounds2.max) > 1) continue;
            collector.other_character = c;
            collector.body = .invalid;
            collision.castShapeVsShapeWorld(local, cs, c.shape, one, shape_root.no_filter, t2, .{}, .{}, collector);
        }
        collector.other_character = null;
    }
};

/// ExtendedUpdate 的设置（上游 ExtendedUpdateSettings）
pub const ExtendedUpdateSettings = struct {
    /// 见 stickToFloor 的 step_down；0 关掉
    stick_to_floor_step_down: Vec3 = .{ 0, -0.5, 0 },
    /// 见 walkStairs 的 step_up；0 关掉
    walk_stairs_step_up: Vec3 = .{ 0, 0.4, 0 },
    /// walkStairs 的 step_forward 的最小长度（方向取当前速度）
    walk_stairs_min_step_forward: f32 = 0.02,
    /// walkStairs 的 step_forward_test 的长度（方向取当前速度）
    walk_stairs_step_forward_test: f32 = 0.15,
    /// 地面法线（水平方向）和前进方向夹角的余弦超过它时，前进测试改朝接触法线
    walk_stairs_cos_angle_forward_contact: f32 = 0.25881904, // cos 75°
    /// walkStairs 的 step_down_extra
    walk_stairs_step_down_extra: Vec3 = @splat(0),
};

/// 角色查询用的过滤器：宽相层、对象层、物体、子形状（约定见 narrow_phase_query.zig）
pub fn Filters(comptime Bp: type, comptime Obj: type, comptime Body: type, comptime Shp: type) type {
    return struct { broad_phase: Bp, object: Obj, body: Body, shape: Shp };
}

/// 按对象层取世界默认的过滤器（不过滤物体和子形状）
pub fn defaultFilters(w: anytype, layer: ObjectLayer) Filters(@TypeOf(w.broadPhaseLayerFilter(layer)), @TypeOf(w.objectLayerFilter(layer)), @TypeOf(npq.all_bodies), @TypeOf(shape_root.no_filter)) {
    return .{ .broad_phase = w.broadPhaseLayerFilter(layer), .object = w.objectLayerFilter(layer), .body = npq.all_bodies, .shape = shape_root.no_filter };
}

/// 物体过滤之外再跳过一个物体（上游 IgnoreSingleBodyFilterChained；角色自己的内部刚体）
fn IgnoreChained(comptime Inner: type) type {
    return struct {
        ignore: BodyId,
        inner: Inner,
        pub fn shouldCollide(f: @This(), id: BodyId) bool {
            return !id.eql(f.ignore) and f.inner.shouldCollide(id);
        }
    };
}

pub const CharacterVirtual = struct {
    // ── CharacterBase ──
    shape: *const Shape,
    up: Vec3,
    supporting_volume: Plane,
    cos_max_slope_angle: f32,
    ground_state: GroundState = .in_air,
    ground_body_id: BodyId = .invalid,
    ground_body_sub_shape_id: SubShapeId = .empty,
    ground_position: Vec3d = .{ 0, 0, 0 },
    ground_normal: Vec3 = @splat(0),
    ground_velocity: Vec3 = @splat(0),
    ground_material: Material = 0,
    ground_user_data: u64 = 0,

    // ── CharacterVirtual ──
    gpa: Allocator,
    id: CharacterId,
    listener: ?CharacterContactListener = null,
    character_vs_character: ?*const CharacterVsCharacter = null,
    back_face_mode: query.BackFaceMode,
    predictive_contact_distance: f32,
    max_collision_iterations: u32,
    max_constraint_iterations: u32,
    min_time_remaining: f32,
    collision_tolerance: f32,
    character_padding: f32,
    max_num_hits: u32,
    hit_reduction_cos_max_angle: f32,
    penetration_recovery_speed: f32,
    enhanced_internal_edge_removal: bool,
    mass: f32,
    max_strength: f32,
    shape_offset: Vec3,
    /// 底部（不是质心）的位置和旋转
    position: Vec3d,
    rotation: Quat,
    linear_velocity: Vec3 = @splat(0),
    /// 上一次操作里的接触（had_collision 的才是真接触）
    active_contacts: std.ArrayList(CharacterContact) = .empty,
    /// startTrackingContactChanges 嵌套了几层
    tracking_contact_changes: u32 = 0,
    /// 监听器看到的接触：加过 / 持续过的，结束跟踪时没再碰到的报移除
    listener_contacts: std.HashMapUnmanaged(ContactKey, ListenerContactValue, ContactKey.Context, std.hash_map.default_max_load_percentage) = .empty,
    last_delta_time: f32 = 1.0 / 60.0,
    /// 上一次收集碰撞时超过了 max_num_hits（这里的几何太复杂）
    max_hits_exceeded: bool = false,
    user_data: u64 = 0,
    inner_body_id: BodyId = .invalid,

    const ListenerContactValue = struct {
        settings: CharacterContactSettings = .{},
        count: u32 = 0,
    };

    /// 超过这个余弦就不限坡度
    const no_max_slope_angle: f32 = 0.9999;

    /// 角色挡住自己运动的平面（上游 CharacterVirtual::Constraint）
    const Constraint = struct {
        contact: *CharacterContact,
        /// 碰撞时刻（穿透时可能是负的）
        toi: f32 = 0,
        /// 接触速度在法线上的投影（分开时是负的）
        projected_velocity: f32 = 0,
        /// 接触速度（可能加了解穿透的速度）
        linear_velocity: Vec3,
        /// 原点附近的平面：角色能移动多远
        plane: Plane,
        is_steep_slope: bool = false,
    };

    /// 建角色；有内部刚体设置时在世界里建一个运动学刚体（不睡，好收传感器回调）
    pub fn init(gpa: Allocator, s: Settings, position: Vec3d, rotation: Quat, user_data: u64, w: anytype) !CharacterVirtual {
        var c: CharacterVirtual = .{
            .shape = s.shape,
            .up = s.up,
            .supporting_volume = s.supporting_volume,
            .cos_max_slope_angle = math.sinCos(s.max_slope_angle).cos,
            .gpa = gpa,
            .id = s.id orelse .nextId(),
            .back_face_mode = s.back_face_mode,
            .predictive_contact_distance = s.predictive_contact_distance,
            .max_collision_iterations = s.max_collision_iterations,
            .max_constraint_iterations = s.max_constraint_iterations,
            .min_time_remaining = s.min_time_remaining,
            .collision_tolerance = s.collision_tolerance,
            .character_padding = s.character_padding,
            .max_num_hits = s.max_num_hits,
            .hit_reduction_cos_max_angle = s.hit_reduction_cos_max_angle,
            .penetration_recovery_speed = s.penetration_recovery_speed,
            .enhanced_internal_edge_removal = s.enhanced_internal_edge_removal,
            .mass = s.mass,
            .max_strength = s.max_strength,
            .shape_offset = s.shape_offset,
            .position = position,
            .rotation = rotation,
            .user_data = user_data,
        };
        if (s.inner_body_shape) |inner| {
            c.inner_body_id = try w.createAndAddBody(.{
                .shape = inner,
                .position = c.innerBodyPosition(),
                .rotation = rotation,
                .motion_type = .kinematic,
                .object_layer = s.inner_body_layer,
                .allow_sleeping = false,
                .user_data = user_data,
            }, .activate);
        }
        return c;
    }

    /// 释放；有内部刚体时从世界里删掉
    pub fn deinit(c: *CharacterVirtual, w: anytype) void {
        if (!c.inner_body_id.isInvalid()) {
            var one = [_]BodyId{c.inner_body_id};
            w.removeBodies(&one);
            w.destroyBody(c.inner_body_id);
        }
        c.active_contacts.deinit(c.gpa);
        c.listener_contacts.deinit(c.gpa);
        c.* = undefined;
    }

    // ── 属性 ──

    pub fn setMaxSlopeAngle(c: *CharacterVirtual, angle: f32) void {
        c.cos_max_slope_angle = math.sinCos(angle).cos;
    }

    /// 法线对应的坡太陡、走不上去（cos_max_slope_angle 接近 1 时不限坡度）
    pub fn isSlopeTooSteep(c: *const CharacterVirtual, normal: Vec3) bool {
        return c.cos_max_slope_angle < no_max_slope_angle and math.dot(normal, c.up) < c.cos_max_slope_angle;
    }

    /// 站在地上或太陡的坡上
    pub fn isSupported(c: *const CharacterVirtual) bool {
        return c.ground_state == .on_ground or c.ground_state == .on_steep_ground;
    }

    /// 移到新位置（不做碰撞检测）
    pub fn setPosition(c: *CharacterVirtual, w: anytype, position: Vec3d) void {
        c.position = position;
        c.updateInnerBodyTransform(w);
    }

    pub fn setRotation(c: *CharacterVirtual, w: anytype, rotation: Quat) void {
        c.rotation = rotation;
        c.updateInnerBodyTransform(w);
    }

    /// 形状的质心位置（算上外壳 padding）
    pub fn centerOfMassPosition(c: *const CharacterVirtual) Vec3d {
        return c.position + math.cast(f64, c.rotation.rotate(c.shape_offset + c.shape.centerOfMass()) + math.scale(c.up, c.character_padding));
    }

    /// 质心变换（位置、旋转）
    pub fn centerOfMassTransform(c: *const CharacterVirtual) struct { position: Vec3d, rotation: Quat } {
        return .{ .position = c.comPositionAt(c.position, c.rotation, c.shape), .rotation = c.rotation };
    }

    /// 角色的变换形状（拿去做别的查询）
    pub fn transformedShape(c: *const CharacterVirtual) TransformedShape {
        return .{ .position_com = c.centerOfMassPosition(), .rotation = c.rotation, .shape = c.shape, .body = c.inner_body_id };
    }

    /// 上一次操作里碰过这个物体
    pub fn hasCollidedWith(c: *const CharacterVirtual, body: BodyId) bool {
        for (c.active_contacts.items) |*x| {
            if (x.had_collision and x.body_b.eql(body)) return true;
        }
        return false;
    }

    /// 上一次操作里碰过这个角色
    pub fn hasCollidedWithCharacter(c: *const CharacterVirtual, other: CharacterId) bool {
        for (c.active_contacts.items) |*x| {
            if (x.had_collision and x.character_id_b == other) return true;
        }
        return false;
    }

    /// 某个位置、旋转、形状时的质心位置（不含外壳的修正在 padding·up；上游 GetCenterOfMassTransform）
    fn comPositionAt(c: *const CharacterVirtual, position: Vec3d, rotation: Quat, s: *const Shape) Vec3d {
        return position + math.cast(f64, rotation.rotate(c.shape_offset + s.centerOfMass())) + math.cast(f64, math.scale(c.up, c.character_padding));
    }

    fn innerBodyPosition(c: *const CharacterVirtual) Vec3d {
        return c.position + math.cast(f64, c.rotation.rotate(c.shape_offset) + math.scale(c.up, c.character_padding));
    }

    fn updateInnerBodyTransform(c: *const CharacterVirtual, w: anytype) void {
        if (!c.inner_body_id.isInvalid()) w.setPositionAndRotation(c.inner_body_id, c.innerBodyPosition(), c.rotation, .dont_activate);
    }

    // ── 回调 ──

    /// 物体的速度（静态是 0），监听器可以改
    fn adjustedBodyVelocity(c: *const CharacterVirtual, w: anytype, body: BodyId) struct { linear: Vec3, angular: Vec3 } {
        var linear = w.linearVelocity(body);
        var angular = w.angularVelocity(body);
        if (c.listener) |l| if (l.vtable.adjust_body_velocity) |f| f(l.ptr, c, body, &linear, &angular);
        return .{ .linear = linear, .angular = angular };
    }

    /// 站在线速度 linear、角速度 angular、质心 com 的物体上时，角色跟着走的速度（转动的物体上一点走的是弧，
    /// 直接用点速度 · dt 会累积误差）
    fn characterGroundVelocity(c: *const CharacterVirtual, com: Vec3d, linear: Vec3, angular: Vec3, dt: f32) Vec3 {
        const len_sq = math.lengthSq(angular);
        if (len_sq < 1.0e-12) return linear;
        const len = @sqrt(len_sq);
        const rot = Quat.fromAxisAngle(angular / @as(Vec3, @splat(len)), len * dt);
        const new_position = com + math.cast(f64, rot.rotate(math.cast(f32, c.position - com)));
        return linear + math.cast(f32, new_position - c.position) / @as(Vec3, @splat(dt));
    }

    fn validateContact(c: *const CharacterVirtual, contact: *const CharacterContact) bool {
        const l = c.listener orelse return true;
        const f = (if (contact.character_b != null) l.vtable.character_validate else l.vtable.validate) orelse return true;
        return f(l.ptr, c, contact);
    }

    /// 报添加（第一次）或持续（同一次跟踪里只报一次，之后沿用那次的设置）
    fn contactAdded(c: *CharacterVirtual, contact: *const CharacterContact, s: *CharacterContactSettings) Allocator.Error!void {
        const l = c.listener orelse return;
        const is_char = contact.character_b != null;
        if (c.listener_contacts.getPtr(contact.key())) |v| {
            v.count += 1;
            if (v.count == 1) {
                if (if (is_char) l.vtable.character_persisted else l.vtable.persisted) |f| f(l.ptr, c, contact, s);
                v.settings = s.*;
            } else s.* = v.settings;
        } else {
            if (if (is_char) l.vtable.character_added else l.vtable.added) |f| f(l.ptr, c, contact, s);
            try c.listener_contacts.put(c.gpa, contact.key(), .{ .settings = s.* });
        }
    }

    /// 开始跟踪接触的变化：几个操作（比如 update 再 walkStairs）包在一对 start / finish 里，每个接触只收一次回调
    pub fn startTrackingContactChanges(c: *CharacterVirtual) Allocator.Error!void {
        c.tracking_contact_changes += 1;
        if (c.tracking_contact_changes > 1) return;
        std.debug.assert(c.listener_contacts.count() == 0);
        if (c.listener == null) return;
        // 现在的接触先记成"还没碰到"
        try c.listener_contacts.ensureTotalCapacity(c.gpa, @intCast(c.active_contacts.items.len));
        for (c.active_contacts.items) |*x| {
            if (!x.had_collision) continue;
            const gop = c.listener_contacts.getOrPutAssumeCapacity(x.key());
            if (!gop.found_existing) gop.value_ptr.* = .{};
        }
    }

    /// 结束跟踪：没再碰到的接触报移除
    pub fn finishTrackingContactChanges(c: *CharacterVirtual) void {
        std.debug.assert(c.tracking_contact_changes > 0);
        c.tracking_contact_changes -= 1;
        if (c.tracking_contact_changes > 0) return;
        const l = c.listener orelse return;
        // 几个操作之后活动接触列表可能和监听器看到的对不上：按现在的活动接触重新标一遍
        var it = c.listener_contacts.valueIterator();
        while (it.next()) |v| v.count = 0;
        for (c.active_contacts.items) |*x| {
            if (x.had_collision) {
                const v = c.listener_contacts.getPtr(x.key()) orelse unreachable;
                v.count = 1;
            }
        }
        var kit = c.listener_contacts.iterator();
        while (kit.next()) |e| {
            if (e.value_ptr.count != 0) continue;
            const k = e.key_ptr.*;
            if (k.character_id_b != .invalid) {
                if (l.vtable.character_removed) |f| f(l.ptr, c, k.character_id_b, k.sub_shape_id_b);
            } else if (l.vtable.removed) |f| f(l.ptr, c, k.body_b, k.sub_shape_id_b);
        }
        c.listener_contacts.clearRetainingCapacity();
    }

    // ── 收集接触 ──

    /// 碰撞结果 → 接触（上游 sFillContactProperties）
    fn fillContact(c: *const CharacterVirtual, w: anytype, out: *CharacterContact, body: BodyId, ts: ?*const TransformedShape, base: Vec3d, r: *const CollideShapeResult) void {
        const v = c.adjustedBodyVelocity(w, body);
        const rows = w.bodies.rows.slice();
        out.position = base + math.cast(f64, r.contact_point_on2);
        out.linear_velocity = v.linear + math.cross(v.angular, math.cast(f32, out.position - rows.items(.position)[body.index]));
        out.contact_normal = -math.normalizeOr(r.penetration_axis, @splat(0));
        out.surface_normal = if (ts) |t| t.worldSurfaceNormal(r.sub_shape_id2, out.position) else out.contact_normal;
        // 留 1° 的余量：垂直的不算背面
        out.is_back_facing_contact = math.dot(out.contact_normal, out.surface_normal) < -0.0174524;
        if (out.is_back_facing_contact) out.surface_normal = -out.surface_normal;
        // 接触法线更朝上时用接触法线
        if (math.dot(out.contact_normal, c.up) > math.dot(out.surface_normal, c.up)) out.surface_normal = out.contact_normal;
        out.distance = -r.penetration_depth;
        out.body_b = body;
        out.sub_shape_id_b = r.sub_shape_id2;
        out.motion_type_b = rows.items(.motion_type)[body.index];
        out.is_sensor_b = rows.items(.flags)[body.index].is_sensor;
        out.user_data = rows.items(.user_data)[body.index];
        out.material = if (ts) |t| t.material(r.sub_shape_id2) else 0;
    }

    /// 和别的角色的碰撞结果 → 接触（上游 sFillCharacterContactProperties）
    fn fillCharacterContact(out: *CharacterContact, other: *const CharacterVirtual, base: Vec3d, r: *const CollideShapeResult) void {
        out.position = base + math.cast(f64, r.contact_point_on2);
        out.linear_velocity = other.linear_velocity;
        out.contact_normal = -math.normalizeOr(r.penetration_axis, @splat(0));
        out.surface_normal = out.contact_normal;
        out.distance = -r.penetration_depth;
        out.character_id_b = other.id;
        out.character_b = other;
        out.sub_shape_id_b = r.sub_shape_id2;
        // 对方角色当运动学的：只能等它自己更新时动
        out.motion_type_b = .kinematic;
        out.is_sensor_b = false;
        out.user_data = other.user_data;
        out.material = 0;
    }

    /// 碰撞查询的收集器（上游 ContactCollector）
    fn ContactCollector(comptime W: type) type {
        return struct {
            w: W,
            ch: *const CharacterVirtual,
            base: Vec3d,
            contacts: *std.ArrayList(CharacterContact),
            max_hits: u32,
            hit_reduction_cos_max_angle: f32,
            max_hits_exceeded: bool = false,
            forced_early_out: bool = false,
            /// 当前物体的变换形状 / 对方角色（世界查询 / 角色碰撞填）
            context: ?*const TransformedShape = null,
            other_character: ?*const CharacterVirtual = null,
            body: BodyId = .invalid,

            pub fn addHit(col: *@This(), r: CollideShapeResult) void {
                const list = col.contacts;
                if (list.items.len == col.max_hits) {
                    col.max_hits_exceeded = true;
                    // 合并法线几乎一样的接触：留距离近的
                    if (col.hit_reduction_cos_max_angle > -1) {
                        var i: isize = @as(isize, @intCast(list.items.len)) - 1;
                        while (i >= 0) : (i -= 1) {
                            const ui: usize = @intCast(i);
                            var j: isize = i - 1;
                            while (j >= 0) : (j -= 1) {
                                const uj: usize = @intCast(j);
                                const ci = &list.items[ui];
                                const cj = &list.items[uj];
                                if (!(ci.isSameBody(cj.*) and math.dot(ci.contact_normal, cj.contact_normal) > col.hit_reduction_cos_max_angle)) continue;
                                const i_is_last = ui == list.items.len - 1;
                                if (ci.distance > cj.distance) {
                                    // 去掉 i（i 现在是处理过的元素）
                                    if (!i_is_last) ci.* = list.items[list.items.len - 1];
                                    _ = list.pop();
                                    break;
                                } else {
                                    // 去掉 j；i 是最后一个时它被挪到 j，之后还会看到
                                    cj.* = list.items[list.items.len - 1];
                                    _ = list.pop();
                                    if (i_is_last) break;
                                }
                            }
                        }
                    }
                    if (list.items.len == col.max_hits) {
                        // 还是太多：放弃
                        col.forced_early_out = true;
                        return;
                    }
                }
                var contact: CharacterContact = .{};
                if (r.body2.isInvalid()) {
                    const other = col.other_character orelse return;
                    fillCharacterContact(&contact, other, col.base, &r);
                } else {
                    col.ch.fillContact(col.w, &contact, r.body2, col.context, col.base, &r);
                }
                contact.fraction = 0;
                list.appendAssumeCapacity(contact);
            }
            pub fn earlyOutFraction(col: *const @This()) f32 {
                return if (col.forced_early_out) -max_float else max_float;
            }
            pub fn shouldEarlyOut(col: *const @This()) bool {
                return col.forced_early_out;
            }
            pub fn bodyId(col: *const @This()) BodyId {
                return col.body;
            }
        };
    }

    /// 扫掠查询的收集器（上游 ContactCastCollector）：留最早的、会穿进去超过容差的接触
    fn CastCollector(comptime W: type, comptime ignore_initial_overlap: bool) type {
        return struct {
            w: W,
            ch: *const CharacterVirtual,
            base: Vec3d,
            displacement: Vec3,
            ignored: []const ContactKey,
            contact: *CharacterContact,
            early_out: f32,
            context: ?*const TransformedShape = null,
            other_character: ?*const CharacterVirtual = null,
            body: BodyId = .invalid,

            pub fn addHit(col: *@This(), r: ShapeCastResult) void {
                // 先查角色碰撞时可能来一个更晚的命中；fraction 0 的（一开始就碰着）可以不要；离开的方向不要
                if (!(r.fraction < col.contact.fraction and (!ignore_initial_overlap or r.fraction > 0) and math.dot(r.contact.penetration_axis, col.displacement) > 0)) return;
                for (col.ignored) |k| {
                    if (k.body_b.eql(r.contact.body2) and k.sub_shape_id_b.value == r.contact.sub_shape_id2.value) return;
                }
                var contact: CharacterContact = .{};
                if (r.contact.body2.isInvalid()) {
                    const other = col.other_character orelse return;
                    fillCharacterContact(&contact, other, col.base, &r.contact);
                } else {
                    // 扫掠不报添加回调，传感器直接不要
                    if (col.w.bodies.rows.items(.flags)[r.contact.body2.index].is_sensor) return;
                    col.ch.fillContact(col.w, &contact, r.contact.body2, col.context, col.base, &r.contact);
                }
                contact.fraction = r.fraction;
                // 会穿进去超过容差才算
                if (contact.distance + math.dot(contact.contact_normal, col.displacement) < -col.ch.collision_tolerance and col.ch.validateContact(&contact)) {
                    col.contact.* = contact;
                    col.early_out = @min(col.early_out, contact.fraction);
                }
            }
            pub fn earlyOutFraction(col: *const @This()) f32 {
                return col.early_out;
            }
            pub fn shouldEarlyOut(col: *const @This()) bool {
                return col.early_out <= -max_float;
            }
            pub fn bodyId(col: *const @This()) BodyId {
                return col.body;
            }
        };
    }

    fn bodyFilterOf(c: *const CharacterVirtual, filters: anytype) IgnoreChained(@TypeOf(filters.body)) {
        return .{ .ignore = c.inner_body_id, .inner = filters.body };
    }

    /// 在 position 处检查形状 s 的碰撞（外壳之外再放宽 max_separation；上游 CheckCollision）
    pub fn checkCollision(c: *const CharacterVirtual, w: anytype, position: Vec3d, rotation: Quat, movement_direction: Vec3, max_separation: f32, s: *const Shape, base: Vec3d, collector: anytype, filters: anytype) void {
        const com = c.comPositionAt(position, rotation, s);
        const settings: collision.CollideShapeSettings = .{
            .back_face_mode = c.back_face_mode,
            .active_edge_movement_direction = movement_direction,
            .max_separation_distance = c.character_padding + max_separation,
            .active_edge_mode = .collide_only_with_active,
        };
        const q = w.narrowPhaseQuery();
        if (c.enhanced_internal_edge_removal)
            q.collideShapeWithInternalEdgeRemoval(s, @splat(1), com, rotation, settings, base, collector, filters.broad_phase, filters.object, c.bodyFilterOf(filters), filters.shape)
        else
            q.collideShape(s, @splat(1), com, rotation, settings, base, collector, filters.broad_phase, filters.object, c.bodyFilterOf(filters), filters.shape);
        if (c.character_vs_character) |cvc| {
            collector.context = null;
            cvc.collide(c, com, rotation, settings, base, collector);
        }
    }

    /// 在 position 处的全部接触（排好序；距离减去外壳；上游 GetContactsAtPosition）
    fn contactsAtPosition(c: *CharacterVirtual, w: anytype, position: Vec3d, movement_direction: Vec3, s: *const Shape, out: *std.ArrayList(CharacterContact), filters: anytype) void {
        out.clearRetainingCapacity();
        var col: ContactCollector(@TypeOf(w)) = .{ .w = w, .ch = c, .base = c.position, .contacts = out, .max_hits = @min(c.max_num_hits, @as(u32, @intCast(out.capacity))), .hit_reduction_cos_max_angle = c.hit_reduction_cos_max_angle };
        c.checkCollision(w, position, c.rotation, movement_direction, c.predictive_contact_distance, s, c.position, &col, filters);
        // 宽相的顺序不确定：排序保证确定性
        quick_sort.quickSort(CharacterContact, out.items, {}, CharacterContact.lessThan);
        c.max_hits_exceeded = col.max_hits_exceeded;
        // 距离减去外壳，留一点距离（扫掠时少碰到面）
        for (out.items) |*x| {
            x.distance -= c.character_padding;
            if (x.character_b) |o| x.distance -= o.character_padding;
        }
    }

    /// 和同一物体法线相反的穿透接触留穿得深的（留着会卡住；上游 RemoveConflictingContacts）
    fn removeConflictingContacts(c: *const CharacterVirtual, contacts: *std.ArrayList(CharacterContact), ignored: *std.ArrayList(ContactKey)) void {
        // 只管穿得够深的（数值误差总会有一点穿透；距离已经减过外壳，这里补回来）
        const min_required_penetration = 1.25 * c.character_padding;
        // 删掉当前元素时下标减一（可能从 0 回绕），下一轮加一又回到同一个位置
        var c1: usize = 0;
        while (c1 < contacts.items.len) : (c1 +%= 1) {
            if (contacts.items[c1].distance > -min_required_penetration) continue;
            var c2 = c1 + 1;
            while (c2 < contacts.items.len) : (c2 +%= 1) {
                const a = contacts.items[c1];
                const b = contacts.items[c2];
                if (!(a.isSameBody(b) and b.distance <= -min_required_penetration and math.dot(a.contact_normal, b.contact_normal) < 0)) continue;
                if (a.distance < b.distance) {
                    ignored.appendAssumeCapacity(b.key());
                    _ = contacts.orderedRemove(c2);
                    c2 -%= 1;
                } else {
                    ignored.appendAssumeCapacity(a.key());
                    _ = contacts.orderedRemove(c1);
                    c1 -%= 1;
                    break;
                }
            }
        }
    }

    /// 接触 → 约束平面（角色在原点，平面围出能移动的范围）；太陡的坡再加一个挡水平移动的竖直平面（上游 DetermineConstraints）
    fn determineConstraints(c: *const CharacterVirtual, contacts: []CharacterContact, dt: f32, out: *std.ArrayList(Constraint)) void {
        for (contacts) |*x| {
            var contact_velocity = x.linear_velocity;
            // 穿透：加一个按恢复速度把角色推出来的速度
            if (x.distance < 0) contact_velocity -= math.scale(x.contact_normal, x.distance * c.penetration_recovery_speed / dt);
            out.appendAssumeCapacity(.{ .contact = x, .linear_velocity = contact_velocity, .plane = .init(x.contact_normal, x.distance) });
            if (!c.isSlopeTooSteep(x.surface_normal)) continue;
            // 只要朝上的面（用接触法线，滑得更顺；完全水平时已经是竖直平面了）
            const dot = math.dot(x.contact_normal, c.up);
            if (dot <= 1.0e-3) continue;
            out.items[out.items.len - 1].is_steep_slope = true;
            const normal = math.normalize(x.contact_normal - math.scale(c.up, dot));
            // 两个平面推的速度一样：接触速度投到新法线上（不算解穿透的速度，不然四面都是陡坡时会卡住）
            out.appendAssumeCapacity(.{
                .contact = x,
                .linear_velocity = math.scale(normal, math.dot(x.linear_velocity, normal)),
                // 水平走多远会碰到接触平面
                .plane = .init(normal, x.distance / math.dot(normal, x.contact_normal)),
            });
        }
    }

    /// 碰上一个接触：验证、报回调、给动态物体冲量；返回 false 表示忽略这个接触（上游 HandleContact）
    fn handleContact(c: *CharacterVirtual, w: anytype, velocity: Vec3, cons: *Constraint, dt: f32) Allocator.Error!bool {
        const contact = cons.contact;
        if (!c.validateContact(contact)) return false;
        contact.had_collision = true;
        var settings: CharacterContactSettings = .{};
        try c.contactAdded(contact, &settings);
        contact.can_push_character = settings.can_push_character;
        // 传感器只报添加
        if (contact.is_sensor_b) return false;
        if (!settings.can_receive_impulses or contact.motion_type_b != .dynamic) return true;
        const body = contact.body_b;
        const rows = w.bodies.rows.slice();
        if (!w.bodies.isValid(body) or !rows.items(.flags)[body.index].in_broad_phase) return false;
        // 让 B 在接触点的速度变成角色的速度
        const damping: f32 = 0.9;
        const penetration_resolution: f32 = 0.4;
        const relative_velocity = velocity - contact.linear_velocity;
        const projected_velocity = math.dot(relative_velocity, contact.contact_normal);
        const delta_velocity = -projected_velocity * damping - @min(contact.distance, 0) * penetration_resolution / dt;
        // 分开时不加
        if (delta_velocity < 0) return true;
        const m = rows.items(.motion)[body.index];
        const ms = w.bodies.motions.slice();
        const com = rows.items(.position)[body.index];
        const inverse_inertia = bodies_impl.inverseInertiaForRotation(Mat4.fromQuat(rows.items(.rotation)[body.index]), ms.items(.inertia_rotation)[m], ms.items(.inv_inertia_diagonal)[m], ms.items(.allowed_dofs)[m]);
        // B 在接触点沿法线的有效逆质量
        const jacobian = math.cross(math.cast(f32, contact.position - com), contact.contact_normal);
        const inv_effective_mass = math.dot(inverse_inertia.mul3x3Vec(jacobian), jacobian) + ms.items(.inv_mass)[m];
        // P = M·dv，按角色力量限制（P = F·dt）
        const impulse = @min(delta_velocity / inv_effective_mass, c.max_strength * dt);
        var world_impulse = math.scale(contact.contact_normal, -impulse);
        // 向下的部分去掉（重力另外加）
        const impulse_dot_up = math.dot(world_impulse, c.up);
        if (impulse_dot_up < 0) world_impulse -= math.scale(c.up, impulse_dot_up);
        w.addImpulseAt(body, world_impulse, contact.position);
        return true;
    }

    /// 在约束平面之间滑动，算出这段时间能走的位移（上游 SolveConstraints）
    fn solveConstraints(c: *CharacterVirtual, w: anytype, in_velocity: Vec3, dt: f32, time_remaining_in: f32, constraints: []Constraint, ignored: *std.ArrayList(ContactKey), arena: Allocator) Allocator.Error!struct { time_simulated: f32, displacement: Vec3 } {
        var time_remaining = time_remaining_in;
        if (constraints.len == 0) return .{ .time_simulated = time_remaining, .displacement = math.scale(in_velocity, time_remaining) };
        // 按碰撞时刻排的约束（每轮重排）
        const sorted = try arena.alloc(*Constraint, constraints.len);
        for (sorted, constraints) |*s, *x| s.* = x;
        var velocity = in_velocity;
        // 上一次给角色的速度：用来发现速度反向
        var last_velocity = in_velocity;
        var displacement: Vec3 = @splat(0);
        var time_simulated: f32 = 0;
        // 没走多远就又碰上的接触
        const previous = try arena.alloc(*Constraint, c.max_constraint_iterations);
        var num_previous: usize = 0;
        for (0..c.max_constraint_iterations) |_| {
            // 各约束的碰撞时刻
            for (constraints) |*x| {
                x.projected_velocity = math.dot(x.plane.normal(), x.linear_velocity - velocity);
                if (x.projected_velocity < 1.0e-6) {
                    x.toi = max_float;
                } else {
                    const dist = x.plane.signedDistance(displacement);
                    // 穿得太浅：接受这次移动
                    x.toi = if (dist - x.projected_velocity * time_remaining > -1.0e-4) max_float else @max(0, dist / x.projected_velocity);
                }
            }
            quick_sort.quickSort(*Constraint, sorted, {}, struct {
                fn lt(_: void, l: *Constraint, r: *Constraint) bool {
                    // 都在 t = 0 碰上时先处理推得最远的（穿透的接触加了速度，也就是穿得最深的先解）
                    if (l.toi <= 0 and r.toi <= 0) return l.projected_velocity > r.projected_velocity;
                    if (l.toi != r.toi) return l.toi < r.toi;
                    // 一样时静态的先（影响最大）
                    return @intFromEnum(l.contact.motion_type_b) > @intFromEnum(r.contact.motion_type_b);
                }
            }.lt);
            // 第一个有效的约束
            var cons: ?*Constraint = null;
            for (sorted) |x| {
                if (x.toi >= time_remaining) {
                    // 走得到目标
                    return .{ .time_simulated = time_simulated + time_remaining, .displacement = displacement + math.scale(velocity, time_remaining) };
                }
                if (x.contact.was_discarded) continue;
                if (!x.contact.had_collision and !try c.handleContact(w, velocity, x, dt)) {
                    // 忽略这个约束，验证移动时也忽略
                    x.contact.was_discarded = true;
                    try ignored.append(arena, x.contact.key());
                    continue;
                }
                if (!x.contact.can_push_character) x.linear_velocity = @splat(0);
                cons = x;
                break;
            }
            const con = cons orelse return .{ .time_simulated = time_simulated + time_remaining, .displacement = displacement + math.scale(velocity, time_remaining) };
            // 走到接触
            displacement += math.scale(velocity, con.toi);
            time_remaining -= con.toi;
            time_simulated += con.toi;
            if (time_remaining < c.min_time_remaining) break;
            // 走了一段：之前的接触清掉
            if (con.toi > 1.0e-4) num_previous = 0;
            const plane_normal = con.plane.normal();
            // 撞上陡坡时先去掉朝坡的速度，免得沿坡往上滑一点（可能先碰到坡再碰到竖直平面，会抖）
            if (con.is_steep_slope) {
                const vertical_plane_normal = plane_normal - math.scale(c.up, math.dot(plane_normal, c.up));
                const rel = velocity - con.linear_velocity;
                velocity = velocity - math.scale(vertical_plane_normal, @min(0, math.dot(rel, vertical_plane_normal)) / math.lengthSq(vertical_plane_normal));
            }
            // 去掉法线方向的相对速度
            const relative_velocity = velocity - con.linear_velocity;
            var new_velocity = velocity - math.scale(plane_normal, math.dot(relative_velocity, plane_normal));
            // 新方向上最违反的前一个接触
            var highest_penetration: f32 = 0;
            var other: ?*const Constraint = null;
            for (previous[0..num_previous]) |p| {
                if (p == con) continue;
                const other_normal = p.plane.normal();
                const penetration = math.dot(p.linear_velocity - new_velocity, other_normal);
                if (penetration > highest_penetration) {
                    // 不要平行 / 反平行的法线（下面的叉积会是零），大约 10°
                    const dot = math.dot(other_normal, plane_normal);
                    if (dot < 0.984 and dot > -0.984) {
                        highest_penetration = penetration;
                        other = p;
                    }
                }
                // 去掉两个约束速度在对方平面方向上的分量，免得在两个平面之间来回弹
                con.linear_velocity -= math.scale(other_normal, @min(0, math.dot(con.linear_velocity, other_normal)));
                p.linear_velocity -= math.scale(plane_normal, @min(0, math.dot(p.linear_velocity, plane_normal)));
            }
            if (other) |o| {
                // 沿两个平面的交线滑
                const other_normal = o.plane.normal();
                const slide_dir = math.normalize(math.cross(plane_normal, other_normal));
                const velocity_in_slide_dir = math.scale(slide_dir, math.dot(new_velocity, slide_dir));
                const perpendicular_velocity = con.linear_velocity - math.scale(slide_dir, math.dot(con.linear_velocity, slide_dir));
                const other_perpendicular_velocity = o.linear_velocity - math.scale(slide_dir, math.dot(o.linear_velocity, slide_dir));
                new_velocity = velocity_in_slide_dir + perpendicular_velocity + other_perpendicular_velocity;
            }
            if (c.listener) |l| if (l.vtable.solve) |f| f(l.ptr, c, con.contact, velocity, &new_velocity);
            velocity = new_velocity;
            previous[num_previous] = con;
            num_previous += 1;
            // 约束不推、速度也没了
            if (con.projected_velocity < 1.0e-8 and math.lengthSq(velocity) < 1.0e-8) break;
            // 约束有速度时接受新速度，否则看有没有反向
            if (!math.isNearZero(con.linear_velocity, 1.0e-8)) {
                last_velocity = con.linear_velocity;
            } else if (math.dot(velocity, last_velocity) < 0) break;
        }
        return .{ .time_simulated = time_simulated, .displacement = displacement };
    }

    /// 扫一下看位移是否真的走得通，碰到时把比例退回到外壳不碰上；一开始就碰着的忽略（上游 ValidateMovement）
    fn validateMovement(c: *const CharacterVirtual, w: anytype, position: Vec3d, displacement: Vec3, out: *CharacterContact, ignored: []const ContactKey, filters: anytype) bool {
        const len_sq = math.lengthSq(displacement);
        if (len_sq < 1.0e-8) return false;
        const start = c.comPositionAt(position, c.rotation, c.shape);
        const settings: collision.ShapeCastSettings = .{
            .back_face_mode_triangles = c.back_face_mode,
            .back_face_mode_convex = .ignore_back_faces,
            .active_edge_mode = .collide_only_with_active,
            .use_shrunken_shape_and_convex_radius = true,
            .return_deepest_point = false,
        };
        // 比例要多扫一段外壳
        const padding_fraction = c.character_padding / @sqrt(len_sq);
        var contact: CharacterContact = .{ .fraction = 1 + padding_fraction };
        var col: CastCollector(@TypeOf(w), true) = .{ .w = w, .ch = c, .base = start, .displacement = displacement, .ignored = ignored, .contact = &contact, .early_out = contact.fraction };
        w.narrowPhaseQuery().castShape(.{ .shape = c.shape, .position_com = start, .rotation = c.rotation, .direction = displacement }, settings, start, &col, filters.broad_phase, filters.object, c.bodyFilterOf(filters), filters.shape);
        if (c.character_vs_character) |cvc| {
            col.context = null;
            cvc.cast(c, start, c.rotation, displacement, settings, start, &col);
        }
        if (contact.body_b.isInvalid() and contact.character_id_b == .invalid) return false;
        out.* = contact;
        var ts: ?TransformedShape = null;
        var padding = c.character_padding;
        if (out.character_b) |o| {
            const com = o.centerOfMassTransform();
            ts = .{ .position_com = com.position, .rotation = com.rotation, .shape = o.shape };
            // 对方角色的外壳也算上
            padding += o.character_padding;
        } else ts = w.narrowPhaseQuery().transformedShape(out.body_b);
        var corrected = false;
        if (ts) |t| {
            // 碰到的面按外壳放大，比例改成碰到放大的面（而不是里面的形状）
            var face: geometry.convex_support.Face = .{};
            t.supportingFace(out.sub_shape_id_b, -out.contact_normal, start, &face);
            if (face.len >= 2) {
                const polygon: geometry.convex_support.PolygonSupport = .{ .vertices = face.items() };
                const padded = geometry.convex_support.addConvexRadius(&polygon, padding);
                corrected = correctFractionForPadding(c.shape, Mat4.fromQuat(c.rotation), displacement, @splat(1), &padded, &out.fraction);
            }
        }
        // 只有一个接触点或者修正不了：直接把比例退回外壳那么多
        if (!corrected) out.fraction = @max(0, out.fraction - padding_fraction);
        // 浮点误差可能让它超过 1
        out.fraction = @min(out.fraction, 1);
        return true;
    }

    /// 带外壳完整扫一遍，一开始就碰着的也算（上游 GetFirstContactForSweep）
    fn firstContactForSweep(c: *const CharacterVirtual, w: anytype, position: Vec3d, displacement: Vec3, out: *CharacterContact, ignored: []const ContactKey, filters: anytype) bool {
        const start = c.comPositionAt(position, c.rotation, c.shape);
        const settings: collision.ShapeCastSettings = .{
            .extra_convex_radius = c.character_padding,
            .back_face_mode_triangles = c.back_face_mode,
            .back_face_mode_convex = .ignore_back_faces,
            .active_edge_mode = .collide_only_with_active,
            .use_shrunken_shape_and_convex_radius = true,
            .return_deepest_point = false,
        };
        var contact: CharacterContact = .{ .fraction = 1 + std.math.floatMin(f32) };
        var col: CastCollector(@TypeOf(w), false) = .{ .w = w, .ch = c, .base = start, .displacement = displacement, .ignored = ignored, .contact = &contact, .early_out = ShapeCastResult.initial_early_out };
        w.narrowPhaseQuery().castShape(.{ .shape = c.shape, .position_com = start, .rotation = c.rotation, .direction = displacement }, settings, start, &col, filters.broad_phase, filters.object, c.bodyFilterOf(filters), filters.shape);
        if (c.character_vs_character) |cvc| {
            col.context = null;
            cvc.cast(c, start, c.rotation, displacement, settings, start, &col);
        }
        if (contact.body_b.isInvalid() and contact.character_id_b == .invalid) return false;
        out.* = contact;
        return true;
    }

    /// 从 position 按速度移动 dt，沿世界几何滑动（上游 MoveShape）
    fn moveShape(c: *CharacterVirtual, w: anytype, position: *Vec3d, velocity: Vec3, dt: f32, out_active: ?*std.ArrayList(CharacterContact), filters: anytype, arena: Allocator) Allocator.Error!void {
        const movement_direction = math.normalizeOr(velocity, @splat(0));
        var time_remaining = dt;
        var iteration: u32 = 0;
        while (iteration < c.max_collision_iterations and time_remaining >= c.min_time_remaining) : (iteration += 1) {
            // 附近的接触
            var contacts: std.ArrayList(CharacterContact) = try .initCapacity(arena, c.max_num_hits);
            c.contactsAtPosition(w, position.*, movement_direction, c.shape, &contacts, filters);
            // 去掉同一物体上法线冲突的
            var ignored: std.ArrayList(ContactKey) = try .initCapacity(arena, contacts.items.len);
            c.removeConflictingContacts(&contacts, &ignored);
            // 接触 → 约束
            var constraints: std.ArrayList(Constraint) = try .initCapacity(arena, contacts.items.len * 2);
            c.determineConstraints(contacts.items, dt, &constraints);
            // 解出位移
            const solved = try c.solveConstraints(w, velocity, dt, time_remaining, constraints.items, &ignored, arena);
            var displacement = solved.displacement;
            var time_simulated = solved.time_simulated;
            // 碰撞的接触已经标好了，存下来
            if (out_active) |list| {
                list.clearRetainingCapacity();
                try list.appendSlice(c.gpa, contacts.items);
            }
            // 扫一下看路径是否真的通
            var cast_contact: CharacterContact = .{};
            if (c.validateMovement(w, position.*, displacement, &cast_contact, ignored.items, filters)) {
                displacement = math.scale(displacement, cast_contact.fraction);
                time_simulated *= cast_contact.fraction;
            }
            position.* += math.cast(f64, displacement);
            time_remaining -= time_simulated;
            // 位移太小：这次走不动了
            if (math.lengthSq(displacement) < 1.0e-8) break;
        }
    }

    /// 标出碰着的接触，找支撑角色的那个，定地面状态（上游 UpdateSupportingContact）
    fn updateSupportingContact(c: *CharacterVirtual, w: anytype, skip_contact_velocity_check: bool, arena: Allocator) Allocator.Error!void {
        // 够近又不是在离开的接触算碰上（moveShape 标过的保留）
        for (c.active_contacts.items) |*x| {
            if (x.was_discarded or x.had_collision or x.distance >= c.collision_tolerance) continue;
            if (!skip_contact_velocity_check and math.dot(x.surface_normal, c.linear_velocity - x.linear_velocity) > 1.0e-4) continue;
            if (c.validateContact(x)) {
                var dummy: CharacterContactSettings = .{};
                try c.contactAdded(x, &dummy);
                x.had_collision = true;
            } else x.was_discarded = true;
        }
        const inv_rotation = c.rotation.conjugate();
        var num_supported: u32 = 0;
        var num_sliding: u32 = 0;
        var num_avg_normal: u32 = 0;
        var avg_normal: Vec3 = @splat(0);
        var avg_velocity: Vec3 = @splat(0);
        var supporting: ?*const CharacterContact = null;
        var max_cos_angle: f32 = -max_float;
        var deepest: ?*const CharacterContact = null;
        var smallest_distance: f32 = max_float;
        for (c.active_contacts.items) |*x| {
            if (!x.had_collision or x.was_discarded) continue;
            const cos_angle = math.dot(x.surface_normal, c.up);
            if (x.distance < smallest_distance) {
                deepest = x;
                smallest_distance = x.distance;
            }
            // 在支撑平面前面的接触撑不住角色
            if (c.supporting_volume.signedDistance(inv_rotation.rotate(math.cast(f32, x.position - c.position))) > 0) continue;
            // 法线最朝上的
            if (max_cos_angle < cos_angle) {
                supporting = x;
                max_cos_angle = cos_angle;
            }
            const is_supported = c.cos_max_slope_angle > no_max_slope_angle or cos_angle >= c.cos_max_slope_angle;
            if (is_supported) num_supported += 1 else num_sliding += 1;
            // 和上方向夹角小于 85° 的也算进平均法线
            if (cos_angle >= 0.08) {
                avg_normal += x.surface_normal;
                num_avg_normal += 1;
                if (x.motion_type_b != .kinematic or !is_supported) {
                    avg_velocity += x.linear_velocity;
                } else if (w.narrowPhaseQuery().transformedShape(x.body_b)) |_| {
                    // 撑着角色的运动学物体：按角色的位置算速度，才能跟着走
                    const v = c.adjustedBodyVelocity(w, x.body_b);
                    avg_velocity += c.characterGroundVelocity(w.bodies.rows.items(.position)[x.body_b.index], v.linear, v.angular, c.last_delta_time);
                } else avg_velocity += x.linear_velocity;
            }
        }
        // 最撑得住的，没有就最深的
        const best = supporting orelse deepest;
        if (num_avg_normal >= 1) {
            c.ground_normal = math.normalize(avg_normal);
            c.ground_velocity = avg_velocity / @as(Vec3, @splat(@floatFromInt(num_avg_normal)));
        } else if (best) |b| {
            c.ground_normal = b.surface_normal;
            c.ground_velocity = b.linear_velocity;
        } else {
            c.ground_normal = @splat(0);
            c.ground_velocity = @splat(0);
        }
        if (best) |b| {
            c.ground_body_id = b.body_b;
            c.ground_body_sub_shape_id = b.sub_shape_id_b;
            c.ground_position = b.position;
            c.ground_material = b.material;
            c.ground_user_data = b.user_data;
        } else {
            c.ground_body_id = .invalid;
            c.ground_body_sub_shape_id = .empty;
            c.ground_position = .{ 0, 0, 0 };
            c.ground_material = 0;
            c.ground_user_data = 0;
        }
        if (num_supported > 0) {
            c.ground_state = .on_ground;
        } else if (num_sliding > 0) {
            if (math.dot(c.linear_velocity - deepest.?.linear_velocity, c.up) > 1.0e-4) {
                // 相对地面往上走时不算在地上
                c.ground_state = .on_steep_ground;
            } else {
                // 往下滑时可能站在几个陡坡上滑不下去：那也算撑住了。用这些接触解一次向下的移动
                const contacts = try arena.dupe(CharacterContact, c.active_contacts.items);
                var constraints: std.ArrayList(Constraint) = try .initCapacity(arena, contacts.len * 2);
                c.determineConstraints(contacts, c.last_delta_time, &constraints);
                var ignored: std.ArrayList(ContactKey) = try .initCapacity(arena, contacts.len);
                const solved = try c.solveConstraints(w, -c.up, 1, 1, constraints.items, &ignored, arena);
                // 挡住了就是撑住了，否则在滑
                const min_required_displacement_sq = (0.6 * c.last_delta_time) * (0.6 * c.last_delta_time);
                c.ground_state = if (solved.time_simulated < 0.001 or math.lengthSq(solved.displacement) < min_required_displacement_sq) .on_ground else .on_steep_ground;
            }
        } else {
            c.ground_state = if (best != null) .not_supported else .in_air;
        }
    }

    /// 存活动接触并更新地面（上游 StoreActiveContacts）
    fn storeActiveContacts(c: *CharacterVirtual, w: anytype, contacts: []const CharacterContact, arena: Allocator) Allocator.Error!void {
        try c.startTrackingContactChanges();
        defer c.finishTrackingContactChanges();
        c.active_contacts.clearRetainingCapacity();
        try c.active_contacts.appendSlice(c.gpa, contacts);
        try c.updateSupportingContact(w, true, arena);
    }

    /// 移到新位置之后：报这个接触，重新找接触（上游 MoveToContact）
    fn moveToContact(c: *CharacterVirtual, w: anytype, position: Vec3d, contact: *const CharacterContact, filters: anytype, arena: Allocator) Allocator.Error!void {
        c.setPosition(w, position);
        var dummy: CharacterContactSettings = .{};
        try c.contactAdded(contact, &dummy);
        var contacts: std.ArrayList(CharacterContact) = try .initCapacity(arena, c.max_num_hits + 1);
        c.contactsAtPosition(w, c.position, math.normalizeOr(c.linear_velocity, @splat(0)), c.shape, &contacts, filters);
        // 保证这个接触标成碰上了
        var found = false;
        for (contacts.items) |*x| {
            if (x.isSameBody(contact.*) and x.sub_shape_id_b.value == contact.sub_shape_id_b.value) {
                x.had_collision = true;
                found = true;
            }
        }
        if (!found) {
            var copy = contact.*;
            copy.had_collision = true;
            contacts.appendAssumeCapacity(copy);
        }
        try c.storeActiveContacts(w, contacts.items, arena);
        std.debug.assert(c.ground_state != .in_air);
        c.updateInnerBodyTransform(w);
    }

    // ── 公开的操作 ──

    /// 把想要的速度里朝陡坡的水平分量去掉（update 之前用，免得往陡坡上走；上游 CancelVelocityTowardsSteepSlopes）
    pub fn cancelVelocityTowardsSteepSlopes(c: *const CharacterVirtual, desired_velocity: Vec3) Vec3 {
        // 不在陡坡上时原样返回（walkStairs 第一次失败第二次成功时会把状态改成在地上）
        if (c.ground_state == .on_ground or c.ground_state == .in_air) return desired_velocity;
        var v = desired_velocity;
        for (c.active_contacts.items) |*x| {
            if (!x.had_collision or x.was_discarded or !c.isSlopeTooSteep(x.surface_normal)) continue;
            // 用接触法线（表面法线可能和移动方向相反）去掉竖直分量
            var normal = x.contact_normal;
            normal -= math.scale(c.up, math.dot(normal, c.up));
            const len_sq = math.lengthSq(normal);
            if (len_sq > 1.0e-12) {
                const dot = math.dot(normal, v);
                if (dot < 0) v -= math.scale(normal, dot / len_sq);
            }
        }
        return v;
    }

    /// 主更新：按 linear_velocity 移动 dt（像运动学物体，被挡住就沿面滑）。重力自己加到速度上；gravity 只用来给脚下的物体加压力
    pub fn update(c: *CharacterVirtual, w: anytype, dt: f32, gravity: Vec3, filters: anytype, arena: Allocator) Allocator.Error!void {
        if (dt <= 0) return;
        try c.startTrackingContactChanges();
        defer c.finishTrackingContactChanges();
        c.last_delta_time = dt;
        try c.moveShape(w, &c.position, c.linear_velocity, dt, &c.active_contacts, filters, arena);
        try c.updateSupportingContact(w, false, arena);
        c.updateInnerBodyTransform(w);
        // 站在东西上：重力的冲量加给它，P = M·g·dt
        if (!c.ground_body_id.isInvalid() and c.mass > 0) {
            const normal_dot_gravity = math.dot(c.ground_normal, gravity);
            if (normal_dot_gravity < 0) {
                const world_impulse = math.scale(gravity, -(c.mass * normal_dot_gravity / math.length(gravity) * dt));
                w.addImpulseAt(c.ground_body_id, world_impulse, c.ground_position);
            }
        }
    }

    /// 瞬移之后重新找接触（上游 RefreshContacts）
    pub fn refreshContacts(c: *CharacterVirtual, w: anytype, filters: anytype, arena: Allocator) Allocator.Error!void {
        var contacts: std.ArrayList(CharacterContact) = try .initCapacity(arena, c.max_num_hits);
        c.contactsAtPosition(w, c.position, math.normalizeOr(c.linear_velocity, @splat(0)), c.shape, &contacts, filters);
        try c.storeActiveContacts(w, contacts.items, arena);
    }

    /// 地面物体动了、改了速度时按它现在的速度估计地面速度（不做碰撞检测，比 refreshContacts 快得多）
    pub fn updateGroundVelocity(c: *CharacterVirtual, w: anytype) void {
        if (w.narrowPhaseQuery().transformedShape(c.ground_body_id) == null) return;
        const v = c.adjustedBodyVelocity(w, c.ground_body_id);
        c.ground_velocity = c.characterGroundVelocity(w.bodies.rows.items(.position)[c.ground_body_id.index], v.linear, v.angular, c.last_delta_time);
    }

    /// 换形状（比如蹲下）：max_penetration 不是 floatMax 时先查新形状会不会穿进东西超过它，会就不换。返回换成了没有
    pub fn setShape(c: *CharacterVirtual, w: anytype, s: *const Shape, max_penetration: f32, filters: anytype, arena: Allocator) Allocator.Error!bool {
        if (s != c.shape) {
            if (max_penetration < max_float) {
                var contacts: std.ArrayList(CharacterContact) = try .initCapacity(arena, c.max_num_hits);
                c.contactsAtPosition(w, c.position, math.normalizeOr(c.linear_velocity, @splat(0)), s, &contacts, filters);
                for (contacts.items) |*x| {
                    if (x.distance < -max_penetration and !x.is_sensor_b) return false;
                }
                try c.storeActiveContacts(w, contacts.items, arena);
            }
            c.shape = s;
        }
        return true;
    }

    /// 是不是顶着太陡的坡（比如墙）走不动：是的话可以试 walkStairs
    pub fn canWalkStairs(c: *const CharacterVirtual, velocity: Vec3) bool {
        if (!c.isSupported()) return false;
        const horizontal = velocity - math.scale(c.up, math.dot(velocity, c.up));
        if (math.isNearZero(horizontal, 1.0e-6)) return false;
        for (c.active_contacts.items) |*x| {
            if (x.had_collision and !x.was_discarded and math.dot(x.surface_normal, horizontal - x.linear_velocity) < 0 and c.isSlopeTooSteep(x.surface_normal)) return true;
        }
        return false;
    }

    /// 上台阶：往上扫 step_up、往前移 step_forward、再往下扫找地面（step_down_extra 让下降比上升多）；
    /// 帧率高时 step_forward 很短，可能扫到台阶侧面得到太陡的法线，这时从上升后的位置按 step_forward_test 再试一次。返回成功没有
    pub fn walkStairs(c: *CharacterVirtual, w: anytype, dt: f32, step_up: Vec3, step_forward: Vec3, step_forward_test: Vec3, step_down_extra: Vec3, filters: anytype, arena: Allocator) Allocator.Error!bool {
        try c.startTrackingContactChanges();
        defer c.finishTrackingContactChanges();
        // 往上：用 validateMovement（忽略一开始的碰撞和侧面的外壳，上得容易一些）
        var up = step_up;
        var contact: CharacterContact = .{};
        const no_ignored: []const ContactKey = &.{};
        if (c.validateMovement(w, c.position, up, &contact, no_ignored, filters)) {
            if (contact.fraction < 1.0e-6) return false;
            up = math.scale(up, contact.fraction);
        }
        const up_position = c.position + math.cast(f64, up);
        // 要上的陡坡的法线（moveShape 会改活动接触，先收集）
        const character_velocity = step_forward / @as(Vec3, @splat(dt));
        var steep_normals: std.ArrayList(Vec3) = try .initCapacity(arena, c.active_contacts.items.len);
        for (c.active_contacts.items) |*x| {
            if (x.had_collision and !x.was_discarded and math.dot(x.surface_normal, character_velocity - x.linear_velocity) < 0 and c.isSlopeTooSteep(x.surface_normal))
                steep_normals.appendAssumeCapacity(x.surface_normal);
        }
        if (steep_normals.items.len == 0) return false;
        // 水平移动
        var new_position = up_position;
        try c.moveShape(w, &new_position, character_velocity, dt, null, filters, arena);
        const horizontal_movement = math.cast(f32, new_position - up_position);
        const horizontal_movement_sq = math.lengthSq(horizontal_movement);
        if (horizontal_movement_sq < 1.0e-8) return false;
        // 有没有朝哪个陡坡前进：只是沿坡滑的话取消（不然先正常移动再上台阶会走得太快）
        var made_progress = false;
        const step_forward_length = math.length(step_forward);
        const step_forward_normalized = step_forward / @as(Vec3, @splat(step_forward_length));
        for (steep_normals.items) |n| {
            var direction = math.scale(c.up, math.dot(n, c.up)) - n;
            const len = math.length(direction);
            if (len <= 1.0e-6) continue;
            direction /= @as(Vec3, @splat(len));
            // 前进方向和移动夹角超过 45° 算主要在滑；没走到 5% 也取消
            if (math.dot(direction, step_forward_normalized) > 0.707107 and math.dot(direction, horizontal_movement) > 0.05 * step_forward_length) {
                made_progress = true;
                break;
            }
        }
        if (!made_progress) return false;
        // 往下找地面：下降和上升一样多再加 step_down_extra
        const down = -up + step_down_extra;
        if (!c.firstContactForSweep(w, new_position, down, &contact, no_ignored, filters)) return false;
        const final_position = new_position + math.cast(f64, math.scale(down, contact.fraction));
        var surface_normal = contact.surface_normal;
        if (c.isSlopeTooSteep(surface_normal)) {
            // 太陡：没给测试距离就取消，否则在更前面再测一次地面
            if (math.isNearZero(step_forward_test, 1.0e-12)) return false;
            var test_position = up_position;
            try c.moveShape(w, &test_position, step_forward_test / @as(Vec3, @splat(dt)), dt, null, filters, arena);
            if (math.lengthSq(math.cast(f32, test_position - up_position)) <= horizontal_movement_sq + 1.0e-8) return false;
            var test_contact: CharacterContact = .{};
            if (!c.firstContactForSweep(w, test_position, down, &test_contact, no_ignored, filters)) return false;
            surface_normal = test_contact.surface_normal;
            if (c.isSlopeTooSteep(surface_normal)) return false;
        }
        // 比接触没升高：上台阶没意义
        if (math.dot(math.cast(f32, final_position - c.position), surface_normal) < 1.0e-4) return false;
        try c.moveToContact(w, final_position, &contact, filters, arena);
        // 接触法线可能太陡，但测试位置找到了不太陡的：算在地上
        c.ground_state = .on_ground;
        return true;
    }

    /// 贴地：在小台阶上开始水平移动时角色会离开地面，往下扫 step_down 找到地面就把角色放上去。返回放上去了没有
    pub fn stickToFloor(c: *CharacterVirtual, w: anytype, step_down: Vec3, filters: anytype, arena: Allocator) Allocator.Error!bool {
        try c.startTrackingContactChanges();
        defer c.finishTrackingContactChanges();
        var contact: CharacterContact = .{};
        if (!c.firstContactForSweep(w, c.position, step_down, &contact, &.{}, filters)) return false;
        const new_position = c.position + math.cast(f64, math.scale(step_down, contact.fraction));
        try c.moveToContact(w, new_position, &contact, filters, arena);
        return true;
    }

    /// update + stickToFloor + walkStairs 合在一起（上游的示例用法）。调用前设好速度：在地上且不离开地面时
    /// 速度 = 地面速度 + 输入的水平速度 + 跳跃 + dt·重力；否则 = 现在的竖直速度 + 输入的水平速度 + dt·重力
    pub fn extendedUpdate(c: *CharacterVirtual, w: anytype, dt: f32, gravity: Vec3, s: ExtendedUpdateSettings, filters: anytype, arena: Allocator) Allocator.Error!void {
        try c.startTrackingContactChanges();
        defer c.finishTrackingContactChanges();
        const desired_velocity = c.linear_velocity;
        c.linear_velocity = c.cancelVelocityTowardsSteepSlopes(desired_velocity);
        const old_position = c.position;
        // 更新前在地上、更新后不在地上
        var ground_to_air = c.isSupported();
        try c.update(w, dt, gravity, filters, arena);
        if (c.isSupported()) ground_to_air = false;
        if (ground_to_air and !math.isNearZero(s.stick_to_floor_step_down, 1.0e-12)) {
            // 没往上走时贴地
            const velocity = math.dot(math.cast(f32, c.position - old_position), c.up) / dt;
            if (velocity <= 1.0e-6) _ = try c.stickToFloor(w, s.stick_to_floor_step_down, filters, arena);
        }
        if (math.isNearZero(s.walk_stairs_step_up, 1.0e-12)) return;
        // 想水平走多远
        var desired_step = math.scale(desired_velocity, dt);
        desired_step -= math.scale(c.up, math.dot(desired_step, c.up));
        const desired_step_len = math.length(desired_step);
        if (desired_step_len <= 0) return;
        // 实际水平走了多远（只算想走的方向上的：往下坡滑时往上坡走不算走了）
        var achieved = math.cast(f32, c.position - old_position);
        achieved -= math.scale(c.up, math.dot(achieved, c.up));
        const step_forward_normalized = desired_step / @as(Vec3, @splat(desired_step_len));
        achieved = math.scale(step_forward_normalized, @max(0, math.dot(achieved, step_forward_normalized)));
        const achieved_len = math.length(achieved);
        if (!(achieved_len + 1.0e-4 < desired_step_len and c.canWalkStairs(desired_velocity))) return;
        // 最挡住移动的接触：测试改朝那个方向（沿台阶斜着走时也能上去）
        var walk_dir = step_forward_normalized;
        var max_dot = s.walk_stairs_cos_angle_forward_contact;
        for (c.active_contacts.items) |*x| {
            if (!(x.had_collision and !x.was_discarded and math.dot(x.surface_normal, desired_velocity - x.linear_velocity) < 0 and c.isSlopeTooSteep(x.surface_normal))) continue;
            // 去掉表面法线的竖直分量再取反：指向移动方向
            var t = math.scale(c.up, math.dot(x.surface_normal, c.up)) - x.surface_normal;
            const len = math.length(t);
            if (len <= 1.0e-6) continue;
            t /= @as(Vec3, @splat(len));
            const dot = math.dot(t, step_forward_normalized);
            if (dot > max_dot) {
                walk_dir = t;
                max_dot = dot;
            }
        }
        // 往前的距离有个下限：帧率很高时 dt 很小，步子小到上不了台阶
        const step_forward = math.scale(walk_dir, @max(s.walk_stairs_min_step_forward, desired_step_len - achieved_len));
        const step_forward_test = math.scale(walk_dir, s.walk_stairs_step_forward_test);
        _ = try c.walkStairs(w, dt, s.walk_stairs_step_up, step_forward, step_forward_test, s.walk_stairs_step_down_extra, filters, arena);
    }
};

/// 扫掠碰到的面按外壳放大后，用 GJK 把比例改成碰到放大的面（上游 sCorrectFractionForCharacterPadding）；
/// 凸形状直接扫，装饰形状拆到内层，复合形状每个子形状都试
fn correctFractionForPadding(s: *const Shape, start: Mat4, displacement: Vec3, scale: Vec3, polygon: anytype, fraction: *f32) bool {
    if (s.isConvex()) {
        var buf: shape_root.support.Buffer = undefined;
        const support = s.convexSupport(.include_convex_radius, scale, &buf);
        var gjk: geometry.Gjk = .{};
        return gjk.castShape(start, displacement, settings_mod.default_collision_tolerance, &support, polygon, fraction);
    }
    switch (s.kind) {
        inline else => |*k| {
            const T = @TypeOf(k.*);
            if (comptime @hasDecl(T, "innerFrame")) {
                const f = k.innerFrame(scale);
                return correctFractionForPadding(f.shape, start.mul(f.local), displacement, f.scale, polygon, fraction);
            }
            if (comptime @hasDecl(T, "is_compound")) {
                var any = false;
                for (k.subShapes()) |*sub| {
                    if (correctFractionForPadding(sub.shape, start.mul(sub.localTransformNoScale(scale)), displacement, sub.transformScale(scale), polygon, fraction)) any = true;
                }
                return any;
            }
            return false;
        },
    }
}

// ─── 测试（和 C++ 版的逐帧对照结论见 docs/design/physics/rigid.md P6） ───

const testing = std.testing;
const layers = @import("broadphase/root.zig").layers;

/// 对象层 0 静态、其它动；什么都不过滤
const TwoLayers = struct {
    pub fn broadPhaseLayer(_: TwoLayers, l: layers.ObjectLayer) layers.BroadPhaseLayer {
        return if (l == 0) 0 else 1;
    }
};
const TestWorld = @import("world.zig").World(TwoLayers, @TypeOf(layers.allow_all_pairs), @TypeOf(layers.allow_all_pairs));

/// 在地上时速度 = 地面速度 + 想要的水平速度，否则加上重力（上游示例里的用法）
fn driveVelocity(c: *CharacterVirtual, horizontal: Vec3, gravity: Vec3, dt: f32) void {
    var v = if (c.ground_state == .on_ground) c.ground_velocity else c.linear_velocity;
    v = .{ horizontal[0], v[1], horizontal[2] };
    if (c.ground_state != .on_ground) v += math.scale(gravity, dt);
    c.linear_velocity = v;
}

test "虚拟角色：落地站稳、撞墙停下、上台阶、推动动态箱子、接触回调" {
    const gpa = testing.allocator;
    var w: TestWorld = undefined;
    try w.init(gpa, testing.io, .{ .max_bodies = 32 }, .{}, layers.allow_all_pairs, layers.allow_all_pairs);
    defer w.deinit();
    const gravity: Vec3 = .{ 0, -10, 0 };
    w.gravity = gravity;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();

    const ground_shape = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 30, 1, 30 } } });
    defer ground_shape.release();
    const wall_shape = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 0.5, 2, 3 } } });
    defer wall_shape.release();
    const step_shape = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 2, 0.1, 2 } } });
    defer step_shape.release();
    const crate_shape = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(0.3) } });
    defer crate_shape.release();
    // 胶囊半高 0.5、半径 0.3，形状偏移把底部放到原点
    const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 0.5, .radius = 0.3 } });
    defer capsule.release();

    _ = try w.createAndAddBody(.{ .shape = ground_shape, .position = .{ 0, -1, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    // 墙在 x = 5（面在 4.5），台阶顶面在 y = 0.2、从 z = 8 开始
    _ = try w.createAndAddBody(.{ .shape = wall_shape, .position = .{ 5, 2, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    _ = try w.createAndAddBody(.{ .shape = step_shape, .position = .{ 0, 0.1, 10 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    const crate = try w.createAndAddBody(.{ .shape = crate_shape, .position = .{ -3, 0.3, 0 }, .object_layer = 1, .friction = 0, .override_mass_properties = .calculate_inertia, .mass_properties_override = .{ .mass = 10 } }, .activate);

    const Counter = struct {
        num_added: u32 = 0,
        num_removed: u32 = 0,
        pub fn added(n: *@This(), _: *const CharacterVirtual, _: *const CharacterContact, _: *CharacterContactSettings) void {
            n.num_added += 1;
        }
        pub fn removed(n: *@This(), _: *const CharacterVirtual, _: BodyId, _: SubShapeId) void {
            n.num_removed += 1;
        }
    };
    var counter: Counter = .{};
    var c: CharacterVirtual = try .init(gpa, .{ .shape = capsule, .shape_offset = .{ 0, 0.8, 0 } }, .{ 0, 0.5, 0 }, .identity, 0, &w);
    defer c.deinit(&w);
    c.listener = .of(Counter, &counter);
    const filters = defaultFilters(&w, 1);
    const dt: f32 = 1.0 / 60.0;

    // 落地：站在地上（底部离地面一个外壳内），地面法线朝上；站着时只报一次添加
    for (0..60) |_| {
        driveVelocity(&c, @splat(0), gravity, dt);
        try c.extendedUpdate(&w, dt, gravity, .{}, filters, arena_state.allocator());
        _ = arena_state.reset(.retain_capacity);
        try w.step(dt, 1);
    }
    try testing.expectEqual(GroundState.on_ground, c.ground_state);
    try testing.expectApproxEqAbs(@as(f64, 0), c.position[1], 0.03);
    try testing.expect(c.ground_normal[1] > 0.99);
    try testing.expectEqual(@as(u32, 1), counter.num_added);

    // 往 +x 走：撞墙停下（胶囊半径 0.3 + 外壳）
    for (0..180) |_| {
        driveVelocity(&c, .{ 3, 0, 0 }, gravity, dt);
        try c.extendedUpdate(&w, dt, gravity, .{}, filters, arena_state.allocator());
        _ = arena_state.reset(.retain_capacity);
        try w.step(dt, 1);
    }
    try testing.expect(c.position[0] < 4.5 - 0.3 and c.position[0] > 4.5 - 0.4);
    try testing.expectEqual(GroundState.on_ground, c.ground_state);

    // 往 -x 走：推动箱子（10 kg）
    for (0..180) |_| {
        driveVelocity(&c, .{ -3, 0, 0 }, gravity, dt);
        try c.extendedUpdate(&w, dt, gravity, .{}, filters, arena_state.allocator());
        _ = arena_state.reset(.retain_capacity);
        try w.step(dt, 1);
    }
    try testing.expect(w.position(crate)[0] < -3.5);
    try testing.expect(counter.num_removed >= 1);

    // 回到中间往 +z 走：上 0.2 的台阶
    c.setPosition(&w, .{ 0, 0, 5 });
    try c.refreshContacts(&w, filters, arena_state.allocator());
    for (0..120) |_| {
        driveVelocity(&c, .{ 0, 0, 3 }, gravity, dt);
        try c.extendedUpdate(&w, dt, gravity, .{}, filters, arena_state.allocator());
        _ = arena_state.reset(.retain_capacity);
        try w.step(dt, 1);
    }
    try testing.expect(c.position[2] > 8.5);
    try testing.expectApproxEqAbs(@as(f64, 0.2), c.position[1], 0.03);
    try testing.expectEqual(GroundState.on_ground, c.ground_state);
}

test "虚拟角色：太陡的坡上是 on_steep_ground、滑下来，缓坡上站得住" {
    const gpa = testing.allocator;
    var w: TestWorld = undefined;
    try w.init(gpa, testing.io, .{ .max_bodies = 8 }, .{}, layers.allow_all_pairs, layers.allow_all_pairs);
    defer w.deinit();
    const gravity: Vec3 = .{ 0, -10, 0 };
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const slab = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 10, 0.5, 10 } } });
    defer slab.release();
    const capsule = try Shape.create(gpa, .{ .capsule = .{ .half_height = 0.5, .radius = 0.3 } });
    defer capsule.release();
    // 绕 z 转 60° 的斜面在 x = 0，20° 的在 x = 40
    _ = try w.createAndAddBody(.{ .shape = slab, .position = .{ 0, 0, 0 }, .rotation = .fromAxisAngle(.{ 0, 0, 1 }, std.math.pi / 3.0), .motion_type = .static, .object_layer = 0 }, .dont_activate);
    _ = try w.createAndAddBody(.{ .shape = slab, .position = .{ 40, 0, 0 }, .rotation = .fromAxisAngle(.{ 0, 0, 1 }, std.math.pi / 9.0), .motion_type = .static, .object_layer = 0 }, .dont_activate);
    const filters = defaultFilters(&w, 1);
    const dt: f32 = 1.0 / 60.0;
    var steep: CharacterVirtual = try .init(gpa, .{ .shape = capsule, .shape_offset = .{ 0, 0.8, 0 } }, .{ 0, 2.5, 0 }, .identity, 0, &w);
    defer steep.deinit(&w);
    // 缓坡上的带内部刚体（瞬移的运动学刚体，和上游一样速度是 0：动态物体撞上它像撞墙）
    const inner = try Shape.create(gpa, .{ .capsule = .{ .half_height = 0.45, .radius = 0.25 } });
    defer inner.release();
    var gentle: CharacterVirtual = try .init(gpa, .{ .shape = capsule, .shape_offset = .{ 0, 0.8, 0 }, .inner_body_shape = inner, .inner_body_layer = 1 }, .{ 40, 1.5, 0 }, .identity, 0, &w);
    defer gentle.deinit(&w);
    var saw_steep = false;
    for (0..90) |_| {
        for ([_]*CharacterVirtual{ &steep, &gentle }) |c| {
            driveVelocity(c, @splat(0), gravity, dt);
            try c.update(&w, dt, gravity, filters, arena_state.allocator());
            _ = arena_state.reset(.retain_capacity);
        }
        if (steep.ground_state == .on_steep_ground) saw_steep = true;
    }
    // 陡坡上滑下去了（斜面朝 -x 下降），缓坡上基本没动
    try testing.expect(saw_steep);
    try testing.expect(steep.position[1] < 1.5);
    try testing.expectEqual(GroundState.on_ground, gentle.ground_state);
    try testing.expectApproxEqAbs(@as(f64, 40), gentle.position[0], 0.05);
    // 内部刚体跟着角色，射线能打到它（角色自己的查询跳过它）
    const mid = gentle.position + Vec3d{ 0, 0.8, 0 };
    var hit: query.RayCastResult = .{};
    try testing.expect(w.narrowPhaseQuery().castRay(.{ .origin = mid - Vec3d{ 1, 0, 0 }, .direction = .{ 2, 0, 0 } }, &hit, npq.all_broad_phase_layers, npq.all_object_layers, npq.all_bodies));
    try testing.expect(hit.body.eql(gentle.inner_body_id));
}
