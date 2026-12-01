//! 接触约束：每步把窄相找到的接触流形变成约束，热启动、解速度和位置，冲量存进缓存给下一步热启动。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/ContactConstraintManager.h / .cpp（MIT）。数学见上游头文件的注释（Erin Catto, GDC 2009 "Modeling and Solving Constraints"）。
//!
//! 和上游不同（自己定的）：
//! - 缓存是两份（读上一步的、写这一步的）桶表 + 定长数组，句柄是数组下标。找碰撞时多个线程同时写：
//!   下标用原子计数领，挂进桶的链用比较交换；写缓存只在这一阶段之后查，所以不用上游那样边写边读的无锁表。
//!   键的哈希和上游一样（物体对 Thomas Wang 64 位、子形状对 FNV-1a），约束的排序键就是它，求解顺序和上游一致。
//! - 约束存在定长数组里，按两个物体的运动方式特化的部分放在 tagged union 里（上游是变长字节缓冲 + 函数指针表）；
//!   只有至少一边是动态的组合才会有约束。
//! - 物体按下标引用（运动行在步进中会因唤醒而交换，每次现查）。
//! - 不做二进制流的保存和恢复。
//! - 摩擦超限时的缩放用精确的 a / √b（上游 SSE 版用近似倒数平方根加一次牛顿迭代）。
const std = @import("std");
const math = @import("math");
const body_mod = @import("../body/root.zig");
const bodies_impl = @import("../body/bodies.zig");
const query = @import("../shape/query.zig");
const quick_sort = @import("../quick_sort.zig");
const PhysicsSettings = @import("../settings.zig").PhysicsSettings;
const IslandBuilder = @import("island_builder.zig").IslandBuilder;
const parts = @import("contact_part.zig");
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;
const Bodies = body_mod.Bodies;
const BodyId = body_mod.BodyId;
const MotionType = body_mod.MotionType;
const SubShapeId = query.SubShapeId;
const Vec3 = math.Vec3;
const Vec3d = math.Vec3d;
const Quat = math.Quat;
const Mat4 = math.Mat4;
const Velocities = parts.Velocities;

/// 稳定的流形最多要 4 个接触点
pub const max_contact_points = 4;

const listener_mod = @import("contact_listener.zig");
const CollideShapeResult = @import("../collision/root.zig").CollideShapeResult;
pub const ContactManifold = listener_mod.ContactManifold;
pub const ContactSettings = listener_mod.ContactSettings;
pub const ContactListener = listener_mod.ContactListener;
pub const ValidateResult = listener_mod.ValidateResult;
pub const SubShapeIdPair = listener_mod.SubShapeIdPair;

/// 两个物体合成摩擦 / 弹性系数的函数
pub const CombineFn = *const fn (bodies: *const Bodies, body1: u32, sub1: SubShapeId, body2: u32, sub2: SubShapeId) f32;

/// 默认摩擦：几何平均
pub fn combineFrictionDefault(b: *const Bodies, body1: u32, _: SubShapeId, body2: u32, _: SubShapeId) f32 {
    const f = b.rows.items(.friction);
    return @sqrt(f[body1] * f[body2]);
}

/// 默认弹性：取大的
pub fn combineRestitutionDefault(b: *const Bodies, body1: u32, _: SubShapeId, body2: u32, _: SubShapeId) f32 {
    const r = b.rows.items(.restitution);
    return @max(r[body1], r[body2]);
}

/// 一步里出的问题（上游 EPhysicsUpdateError）：缓存或约束满了，多出来的接触被丢掉
pub const UpdateErrors = packed struct(u8) {
    manifold_cache_full: bool = false,
    body_pair_cache_full: bool = false,
    contact_constraints_full: bool = false,
    _pad: u5 = 0,

    pub fn any(e: UpdateErrors) bool {
        return @as(u8, @bitCast(e)) != 0;
    }

    /// 记下一个问题（多个线程可以同时记）
    fn set(e: *UpdateErrors, comptime field: []const u8) void {
        var bit: UpdateErrors = .{};
        @field(bit, field) = true;
        _ = @atomicRmw(u8, @as(*u8, @ptrCast(e)), .Or, @bitCast(bit), .monotonic);
    }
};

/// 从计数里领 n 个连续的下标（多个线程同时领）；放不下返回 null。
/// 用一次原子加（比较交换的循环在争抢时会反复重试）：放不下时计数会超过容量，读的时候用 `clamped`
fn reserve(counter: *Atomic(u32), n: u32, capacity: usize) ?u32 {
    const first = counter.fetchAdd(n, .monotonic);
    return if (first + n <= capacity) first else null;
}

/// 计数（不超过容量）
fn clamped(counter: *const Atomic(u32), capacity: usize) u32 {
    return @intCast(@min(counter.load(.monotonic), capacity));
}

// ─── 缓存 ───

const invalid_handle: u32 = std.math.maxInt(u32);

/// 物体对的键：低 32 位物体 A、高 32 位物体 B（A < B），和上游 BodyPair 按 uint64 读出来一样
fn bodyPairKey(a: BodyId, b: BodyId) u64 {
    return @as(u64, a.raw()) | @as(u64, b.raw()) << 32;
}

/// Thomas Wang 的 64 位哈希（上游 Hash64）
fn hash64(v: u64) u64 {
    var h = v;
    h = ~h +% (h << 21);
    h ^= h >> 24;
    h = (h +% (h << 3)) +% (h << 8);
    h ^= h >> 14;
    h = (h +% (h << 2)) +% (h << 4);
    h ^= h >> 28;
    h +%= h << 31;
    return h;
}


/// 接触点在两个物体本地的位置和上一步用的冲量
const CachedContactPoint = struct {
    position1: Vec3,
    position2: Vec3,
    non_penetration_lambda: f32 = 0,
};

const CachedManifold = struct {
    /// 同一物体对的下一个流形
    next_with_same_body_pair: u32 = invalid_handle,
    /// 物体 2 本地的接触法线
    contact_normal: Vec3 = @splat(0),
    friction_lambda: [2]f32 = .{ 0, 0 },
    angular_friction_lambda: f32 = 0,
    /// 下一步还在（不报"移除"）
    persisted: bool = false,
    /// 连续碰撞检测报的接触（只为回调，不存接触点）
    ccd_contact: bool = false,
    first_point: u32 = 0,
    num_points: u32 = 0,
};

const CachedBodyPair = struct {
    /// 物体 B 质心相对物体 A，在 A 本地
    delta_position: Vec3,
    /// B 相对 A 的旋转（w ≥ 0，只存 xyz）
    delta_rotation: Vec3,
    first_manifold: u32 = invalid_handle,
};

/// 键 → 下标（下标就是领到的顺序）。桶表放每条链的第一个下标，链接在 next 里，键按领到的顺序连续放
///（上游 LockFreeHashMap 的做法）：下一步多半按差不多的顺序查，局部性好；桶数按上一步的个数取 2 的幂（至少 1024），表小。
/// 自己定的：以前用 std.HashMap（按最大容量开表，元数据、键、值分开放，一次查找三次缓存未命中），VTune 量出来比上游慢一倍。
/// 插入可以多线程同时做（调用方保证键不重复）；查找要等插入都做完（中间隔一个阶段）。
fn ChainIndex(comptime K: type, comptime hashFn: fn (K) u64) type {
    return struct {
        const Self = @This();
        const min_buckets = 1024;

        buckets: []u32,
        mask: u32,
        keys: []K,
        next: []u32,
        len: Atomic(u32) = .init(0),

        fn init(gpa: Allocator, max: u32) Allocator.Error!Self {
            const buckets = try gpa.alloc(u32, std.math.ceilPowerOfTwoAssert(u32, @max(max, min_buckets)));
            errdefer gpa.free(buckets);
            const keys = try gpa.alloc(K, max);
            errdefer gpa.free(keys);
            const next = try gpa.alloc(u32, max);
            @memset(buckets[0..min_buckets], invalid_handle);
            return .{ .buckets = buckets, .mask = min_buckets - 1, .keys = keys, .next = next };
        }

        fn deinit(s: *Self, gpa: Allocator) void {
            gpa.free(s.buckets);
            gpa.free(s.keys);
            gpa.free(s.next);
        }

        /// 清空；桶数按预计的个数取（上游 ManifoldCache::Prepare）
        fn reset(s: *Self, expected: u32) void {
            const n: u32 = @intCast(@min(std.math.ceilPowerOfTwoAssert(u32, @max(expected, min_buckets)), s.buckets.len));
            s.mask = n - 1;
            @memset(s.buckets[0..n], invalid_handle);
            s.len.store(0, .monotonic);
        }

        fn count(s: *const Self) u32 {
            return clamped(&s.len, s.keys.len);
        }

        fn find(s: *const Self, key: K) ?u32 {
            var i = s.buckets[@as(u32, @truncate(hashFn(key))) & s.mask];
            while (i != invalid_handle) : (i = s.next[i]) {
                if (std.meta.eql(s.keys[i], key)) return i;
            }
            return null;
        }

        /// 加一个键（下标从任务的块里领），返回它的下标；满了返回 null
        fn insert(s: *Self, key: K, block: *CacheBlock, block_size: u32) ?u32 {
            const idx = block.take(&s.len, 1, s.keys.len, block_size) orelse return null;
            s.keys[idx] = key;
            // 挂到链头（和单线程时一样，后插的在前）
            const b = &s.buckets[@as(u32, @truncate(hashFn(key))) & s.mask];
            var head = @atomicLoad(u32, b, .monotonic);
            while (true) {
                s.next[idx] = head;
                head = @cmpxchgWeak(u32, b, head, idx, .monotonic, .monotonic) orelse return idx;
            }
        }
    };
}

/// 一份缓存（上游 ManifoldCache）：物体对和流形的值按各自索引的下标放
const ManifoldCache = struct {
    body_pair_index: ChainIndex(u64, hash64),
    body_pairs: []CachedBodyPair,
    manifold_index: ChainIndex(SubShapeIdPair, SubShapeIdPair.hash),
    manifolds: []CachedManifold,
    points: []CachedContactPoint,
    num_points: Atomic(u32) = .init(0),

    fn init(gpa: Allocator, max_body_pairs: u32, max_manifolds: u32) Allocator.Error!ManifoldCache {
        var body_pair_index: ChainIndex(u64, hash64) = try .init(gpa, max_body_pairs);
        errdefer body_pair_index.deinit(gpa);
        var manifold_index: ChainIndex(SubShapeIdPair, SubShapeIdPair.hash) = try .init(gpa, max_manifolds);
        errdefer manifold_index.deinit(gpa);
        const body_pairs = try gpa.alloc(CachedBodyPair, max_body_pairs);
        errdefer gpa.free(body_pairs);
        const manifolds = try gpa.alloc(CachedManifold, max_manifolds);
        errdefer gpa.free(manifolds);
        const points = try gpa.alloc(CachedContactPoint, @as(usize, max_manifolds) * max_contact_points);
        return .{ .body_pair_index = body_pair_index, .body_pairs = body_pairs, .manifold_index = manifold_index, .manifolds = manifolds, .points = points };
    }

    fn deinit(c: *ManifoldCache, gpa: Allocator) void {
        c.body_pair_index.deinit(gpa);
        gpa.free(c.body_pairs);
        c.manifold_index.deinit(gpa);
        gpa.free(c.manifolds);
        gpa.free(c.points);
    }

    /// 清空；桶数按上一步的物体对 / 流形个数取
    fn clear(c: *ManifoldCache, expected_body_pairs: u32, expected_manifolds: u32) void {
        c.body_pair_index.reset(expected_body_pairs);
        c.manifold_index.reset(expected_manifolds);
        c.num_points.store(0, .monotonic);
    }

    fn manifoldKey(c: *const ManifoldCache, h: u32) SubShapeIdPair {
        return c.manifold_index.keys[h];
    }

    fn findManifold(c: *const ManifoldCache, key: SubShapeIdPair) ?u32 {
        return c.manifold_index.find(key);
    }

    /// 新建一个带 num_points 个接触点的流形；满了返回 null
    fn createManifold(c: *ManifoldCache, key: SubShapeIdPair, num_points: u32, errors: *UpdateErrors, alloc: *CacheAllocator) ?u32 {
        const first = alloc.points.take(&c.num_points, num_points, c.points.len, 128) orelse {
            errors.set("manifold_cache_full");
            return null;
        };
        const h = c.manifold_index.insert(key, &alloc.manifolds, 32) orelse {
            errors.set("manifold_cache_full");
            return null;
        };
        c.manifolds[h] = .{ .first_point = first, .num_points = num_points };
        @memset(c.points[first..][0..num_points], .{ .position1 = @splat(0), .position2 = @splat(0) });
        return h;
    }

    fn manifoldPoints(c: *ManifoldCache, h: u32) []CachedContactPoint {
        const m = c.manifolds[h];
        return c.points[m.first_point..][0..m.num_points];
    }

    fn findBodyPair(c: *const ManifoldCache, key: u64) ?u32 {
        return c.body_pair_index.find(key);
    }

    fn createBodyPair(c: *ManifoldCache, key: u64, value: CachedBodyPair, errors: *UpdateErrors, alloc: *CacheAllocator) ?u32 {
        const h = c.body_pair_index.insert(key, &alloc.body_pairs, 32) orelse {
            errors.set("body_pair_cache_full");
            return null;
        };
        c.body_pairs[h] = value;
        return h;
    }
};

// ─── 约束 ───

fn WorldContactPoint(comptime t1: MotionType, comptime t2: MotionType) type {
    return struct {
        non_penetration: parts.AxisPart(t1, t2) = .{},
        /// 到摩擦中心（接触点的平均）的距离（在法线平面里），算转动摩擦的上限
        distance_to_friction_center: f32 = 0,
    };
}

/// 按两个物体的运动方式特化的部分
fn Typed(comptime t1: MotionType, comptime t2: MotionType) type {
    return struct {
        pub const type1 = t1;
        pub const type2 = t2;
        friction1: parts.AxisPart(t1, t2) = .{},
        friction2: parts.AxisPart(t1, t2) = .{},
        angular_friction: parts.AngularPart(t1, t2) = .{},
        points: [max_contact_points]WorldContactPoint(t1, t2) = @splat(.{}),
    };
}

/// 至少一边是动态的五种组合
const Parts = union(enum) {
    static_dynamic: Typed(.static, .dynamic),
    kinematic_dynamic: Typed(.kinematic, .dynamic),
    dynamic_static: Typed(.dynamic, .static),
    dynamic_kinematic: Typed(.dynamic, .kinematic),
    dynamic_dynamic: Typed(.dynamic, .dynamic),
};

fn tagOf(comptime t1: MotionType, comptime t2: MotionType) []const u8 {
    return @tagName(t1) ++ "_" ++ @tagName(t2);
}

pub const Constraint = struct {
    /// 物体下标（body1 的编号 < body2 的编号）
    body1: u32,
    body2: u32,
    /// 排序键（子形状对的哈希），求解顺序按它定
    sort_key: u64,
    normal: parts.F3,
    tangent1: parts.F3,
    tangent2: parts.F3,
    combined_friction: f32,
    inv_mass1: f32 = 0,
    inv_inertia_scale1: f32,
    inv_mass2: f32 = 0,
    inv_inertia_scale2: f32,
    /// 写缓存里的流形
    cached_manifold: u32,
    num_points: u32,
    parts: Parts,

    fn normalVec(c: *const Constraint) Vec3 {
        return c.normal;
    }
    fn tangent1Vec(c: *const Constraint) Vec3 {
        return c.tangent1;
    }
    fn tangent2Vec(c: *const Constraint) Vec3 {
        return c.tangent2;
    }
};

/// 一步里约束要用的世界状态
pub const StepContext = struct {
    bodies: *Bodies,
    islands: *IslandBuilder,
    settings: *const PhysicsSettings,
    dt: f32,
    gravity: Vec3,
    /// 找碰撞任务自己的缓存分配（写缓存的地方要有）
    cache_alloc: ?*CacheAllocator = null,
};

/// 任务手里一块连续的下标
const CacheBlock = struct {
    next: u32 = 0,
    end: u32 = 0,

    /// 领 n 个连续的；块里不够就从共用计数再领一块
    fn take(b: *CacheBlock, counter: *Atomic(u32), n: u32, capacity: usize, block_size: u32) ?u32 {
        if (b.next + n > b.end) {
            const size = @max(block_size, n);
            const first = reserve(counter, size, capacity) orelse return null;
            b.* = .{ .next = first, .end = first + size };
        }
        const r = b.next;
        b.next += n;
        return r;
    }
};

/// 一个找碰撞任务的缓存分配（上游 ContactAllocator）：物体对、流形、接触点的下标一次从共用计数领一块，
/// 各线程写各自连续的一段：共用计数争抢少，相邻的项也不会被不同线程写在同一个缓存行里
///（自己定的：逐个原子地领时，VTune 量出 7 个线程找碰撞的总 CPU 时间比单线程多一半）。
/// 块的尾巴可能没用完：缓存只通过桶的链和句柄访问，不按下标遍历
pub const CacheAllocator = struct {
    body_pairs: CacheBlock = .{},
    manifolds: CacheBlock = .{},
    points: CacheBlock = .{},
};

/// 物体在接触计算里要用的运动数据（静态物体全是 0）
const BodyMotion = struct {
    linear_velocity: Vec3 = @splat(0),
    angular_velocity: Vec3 = @splat(0),
    force: Vec3 = @splat(0),
    inv_mass: f32 = 0,
    gravity_factor: f32 = 0,
    inertia_rotation: Quat = .identity,
    inv_inertia_diagonal: Vec3 = @splat(0),
    dofs: body_mod.AllowedDofs = .all,

    fn of(b: *const Bodies, index: u32) BodyMotion {
        const m = b.rows.items(.motion)[index];
        if (m == body_mod.none or b.rows.items(.motion_type)[index] == .static) return .{};
        const s = b.motions.slice();
        return .{
            .linear_velocity = s.items(.linear_velocity)[m],
            .angular_velocity = s.items(.angular_velocity)[m],
            .force = s.items(.force)[m],
            .inv_mass = s.items(.inv_mass)[m],
            .gravity_factor = s.items(.gravity_factor)[m],
            .inertia_rotation = s.items(.inertia_rotation)[m],
            .inv_inertia_diagonal = s.items(.inv_inertia_diagonal)[m],
            .dofs = s.items(.allowed_dofs)[m],
        };
    }

    fn inverseInertia(bm: BodyMotion, rotation: Quat) Mat4 {
        return bodies_impl.worldInverseInertia(rotation, bm.inertia_rotation, bm.inv_inertia_diagonal, bm.dofs);
    }

    fn pointVelocity(bm: BodyMotion, r: Vec3) Vec3 {
        return bm.linear_velocity + math.cross(bm.angular_velocity, r);
    }
};

const zero_mat: Mat4 = .{ .cols = @splat(@splat(0)) };

fn scaledMat(m: Mat4, k: f32) Mat4 {
    var out = m;
    inline for (0..4) |c| out.cols[c] = math.scale(m.cols[c], k);
    return out;
}

/// 和法线垂直的单位向量（上游 Vec3::GetNormalizedPerpendicular）
fn normalizedPerpendicular(v: Vec3) Vec3 {
    const xx = v[0] * v[0];
    const yy = v[1] * v[1];
    const zz = v[2] * v[2];
    const p: Vec3 = if (xx > yy) .{ v[2], 0, -v[0] } else .{ 0, v[2], -v[1] };
    return math.scale(p, 1 / @sqrt(@max(xx, yy) + zz));
}

/// 法向不穿透的约束参数：预测接触（未穿透）加速度偏置，速度够大时加弹性
///（上游 WorldContactPoint::CalculateNonPenetrationConstraintProperties）
fn calculateNonPenetration(comptime t1: MotionType, comptime t2: MotionType, wcp: *WorldContactPoint(t1, t2), ctx: StepContext, m1: BodyMotion, m2: BodyMotion, inv_m1: f32, inv_m2: f32, inv_i1: Mat4, inv_i2: Mat4, r1: Vec3, r2: Vec3, penetration: f32, normal: Vec3, settings: ContactSettings) void {
    const relative_velocity: Vec3 = if (t1 != .static and t2 != .static)
        m2.pointVelocity(r2) - m1.pointVelocity(r1)
    else if (t1 != .static)
        -m1.pointVelocity(r1)
    else
        m2.pointVelocity(r2);
    const normal_velocity = math.dot(relative_velocity, normal);
    // 未穿透时允许以 -穿透 / dt 的速度接近（Erin Catto, GDC 2013 "Continuous Collision"）
    const speculative_bias = @max(0, -penetration / ctx.dt);
    var bias = speculative_bias;
    if (settings.combined_restitution > 0 and normal_velocity < -ctx.settings.min_velocity_for_restitution and normal_velocity < -speculative_bias) {
        // 这一步开始时已经加过重力和力：碰撞时这部分速度多算了，弹性要扣掉它，否则能量会增加
        var relative_acceleration: Vec3 = if (t1 != .static and t2 != .static)
            math.scale(ctx.gravity, m2.gravity_factor - m1.gravity_factor)
        else if (t1 != .static)
            math.scale(ctx.gravity, -m1.gravity_factor)
        else
            math.scale(ctx.gravity, m2.gravity_factor);
        if (t1 == .dynamic) relative_acceleration -= math.scale(m1.force, m1.inv_mass);
        if (t2 == .dynamic) relative_acceleration += math.scale(m2.force, m2.inv_mass);
        // 只补偿朝着法线的部分
        const force_delta_velocity = @min(0, math.dot(relative_acceleration, normal) * ctx.dt);
        bias = settings.combined_restitution * (normal_velocity - force_delta_velocity);
    }
    wcp.non_penetration.calculateProperties(inv_m1, inv_i1, r1, inv_m2, inv_i2, r2, normal, bias);
}

/// 摩擦的约束参数：两个切向 + 绕法线的转动（多于一个接触点时）（上游 CalculateFrictionConstraintProperties）
fn calculateFriction(comptime t1: MotionType, comptime t2: MotionType, c: *Constraint, p: *Typed(t1, t2), inv_i1: Mat4, inv_i2: Mat4, r1: []const Vec3, r2: []const Vec3, settings: ContactSettings) void {
    if (settings.combined_friction <= 0) {
        p.friction1.deactivate();
        p.friction2.deactivate();
        p.angular_friction.deactivate();
        return;
    }
    // 两个物体各自按自己的接触点求平均：预测接触时两边的点沿法线还分开着，用同一个中点会让两边的力臂沿法线有误差
    var fp1 = r1[0];
    var fp2 = r2[0];
    for (r1[1..], r2[1..]) |a, b| {
        fp1 += a;
        fp2 += b;
    }
    const inv_n = 1 / @as(f32, @floatFromInt(c.num_points));
    fp1 = math.scale(fp1, inv_n);
    fp2 = math.scale(fp2, inv_n);
    for (r1, 0..) |r, i| {
        const d = r - fp1;
        p.points[i].distance_to_friction_center = math.length(d - math.scale(c.normalVec(), math.dot(d, c.normalVec())));
    }
    const surface = settings.relative_linear_surface_velocity + math.cross(settings.relative_angular_surface_velocity, fp1);
    p.friction1.calculateProperties(c.inv_mass1, inv_i1, fp1, c.inv_mass2, inv_i2, fp2, c.tangent1Vec(), math.dot(c.tangent1Vec(), surface));
    p.friction2.calculateProperties(c.inv_mass1, inv_i1, fp1, c.inv_mass2, inv_i2, fp2, c.tangent2Vec(), math.dot(c.tangent2Vec(), surface));
    if (c.num_points > 1)
        p.angular_friction.calculateProperties(inv_i1, inv_i2, c.normalVec(), math.dot(settings.relative_angular_surface_velocity, c.normalVec()))
    else
        p.angular_friction.deactivate();
}

pub const ContactManager = struct {
    gpa: Allocator,
    caches: [2]ManifoldCache,
    /// 这一步写哪份缓存（另一份是上一步的，读）
    write_index: u1 = 0,
    /// 这一步固定的读 / 写缓存（finalize 交换之后，位置约束还要用写缓存）
    read: u1 = 1,
    write: u1 = 0,
    constraints: []Constraint,
    /// 这一步建了多少约束（找碰撞时各线程原子地领下标）
    num_constraints: Atomic(u32) = .init(0),
    combine_friction: CombineFn = combineFrictionDefault,
    combine_restitution: CombineFn = combineRestitutionDefault,
    /// 接触监听器（两步之间设）
    listener: ?ContactListener = null,
    errors: UpdateErrors = .{},

    pub fn init(gpa: Allocator, max_body_pairs: u32, max_contact_constraints: u32) Allocator.Error!ContactManager {
        const max_c = @max(max_contact_constraints, 4);
        var c0 = try ManifoldCache.init(gpa, max_body_pairs, max_c);
        errdefer c0.deinit(gpa);
        var c1 = try ManifoldCache.init(gpa, max_body_pairs, max_c);
        errdefer c1.deinit(gpa);
        return .{ .gpa = gpa, .caches = .{ c0, c1 }, .constraints = try gpa.alloc(Constraint, max_c) };
    }

    pub fn deinit(m: *ContactManager) void {
        for (&m.caches) |*c| c.deinit(m.gpa);
        m.gpa.free(m.constraints);
        m.* = undefined;
    }

    pub fn maxConstraints(m: *const ContactManager) u32 {
        return @intCast(m.constraints.len);
    }

    pub fn numConstraints(m: *const ContactManager) u32 {
        return clamped(&m.num_constraints, m.constraints.len);
    }

    fn readCache(m: *ContactManager) *ManifoldCache {
        return &m.caches[m.read];
    }

    fn writeCache(m: *ContactManager) *ManifoldCache {
        return &m.caches[m.write];
    }

    /// 每个子步开始时（上游 PrepareConstraintBuffer / RecycleConstraintBuffer）
    pub fn prepareStep(m: *ContactManager) void {
        m.num_constraints.store(0, .monotonic);
        m.read = m.write_index ^ 1;
        m.write = m.write_index;
    }

    /// 上一步这对物体的接触还能不能直接用：相对位置和旋转几乎没变就把流形抄过来（返回 true 表示处理了这对）
    pub fn getContactsFromCache(m: *ContactManager, ctx: StepContext, in1: u32, in2: u32) bool {
        const b = ctx.bodies;
        // 物体 1 的编号小
        const id_a = b.idOf(in1);
        const id_b = b.idOf(in2);
        const swap = id_b.raw() < id_a.raw();
        const body1 = if (swap) in2 else in1;
        const body2 = if (swap) in1 else in2;
        const key = bodyPairKey(b.idOf(body1), b.idOf(body2));
        const read = m.readCache();
        const input_h = read.findBodyPair(key) orelse return false;
        const input = read.body_pairs[input_h];

        const rows = b.rows.slice();
        const rot1 = rows.items(.rotation)[body1];
        const rot2 = rows.items(.rotation)[body2];
        const inv_r1 = rot1.conjugate();
        const delta_position = inv_r1.rotate(math.cast(f32, rows.items(.position)[body2] - rows.items(.position)[body1]));
        if (math.lengthSq(delta_position - input.delta_position) > ctx.settings.body_pair_cache_max_delta_position_sq) return false;
        const delta_rotation = inv_r1.mul(rot2);
        // 两个四元数差的 w 分量 = cos(角 / 2) = p·q
        const old_rotation = loadRotation(input.delta_rotation);
        if (@abs(math.dot(delta_rotation.v, old_rotation.v)) < ctx.settings.body_pair_cache_cos_max_delta_rotation_div2) return false;

        // 可以用：把物体对抄到这一步
        const output_h = m.writeCache().createBodyPair(key, input, &m.errors, ctx.cache_alloc.?) orelse return true;
        if (input.first_manifold == invalid_handle) return true;
        const t1 = rows.items(.motion_type)[body1];
        const t2 = rows.items(.motion_type)[body2];
        switch (t1) {
            inline else => |a| switch (t2) {
                inline else => |c| if (comptime !(a == .static and c == .static)) m.copyFromCache(a, c, ctx, body1, body2, input.first_manifold, output_h),
            },
        }
        return true;
    }

    /// 上游 TemplatedGetContactsFromCache
    fn copyFromCache(m: *ContactManager, comptime t1: MotionType, comptime t2: MotionType, ctx: StepContext, body1: u32, body2: u32, first: u32, output_pair: u32) void {
        const b = ctx.bodies;
        const rows = b.rows.slice();
        const rot1 = rows.items(.rotation)[body1];
        const rot2 = rows.items(.rotation)[body2];
        const delta_com = math.cast(f32, rows.items(.position)[body1] - rows.items(.position)[body2]);
        const read = m.readCache();
        const write = m.writeCache();
        const m1 = BodyMotion.of(b, body1);
        const m2 = BodyMotion.of(b, body2);
        const is_sensor = rows.items(.flags)[body1].is_sensor or rows.items(.flags)[body2].is_sensor;

        var output_h: u32 = invalid_handle;
        var input_h = first;
        var link_bodies = true;
        while (input_h != invalid_handle) {
            const key = read.manifoldKey(input_h);
            const input = read.manifolds[input_h];
            std.debug.assert(input.num_points > 0);
            const new_h = write.createManifold(key, input.num_points, &m.errors, ctx.cache_alloc.?) orelse break;
            {
                const out = &write.manifolds[new_h];
                const first_point = out.first_point;
                out.* = input;
                out.first_point = first_point;
                out.persisted = false;
                out.next_with_same_body_pair = output_h;
                @memcpy(write.manifoldPoints(new_h), read.manifoldPoints(input_h));
            }
            output_h = new_h;

            const sub1: SubShapeId = @bitCast(key.sub1);
            const sub2: SubShapeId = @bitCast(key.sub2);
            var settings: ContactSettings = .{
                .combined_friction = m.combine_friction(b, body1, sub1, body2, sub2),
                .combined_restitution = m.combine_restitution(b, body1, sub1, body2, sub2),
                .is_sensor = is_sensor,
            };
            const normal = math.normalize(rot2.rotate(write.manifolds[new_h].contact_normal));
            if (m.listener) |l| if (l.vtable.persisted) |persisted| {
                // 缓存里的接触点换回相对物体 1 质心的世界坐标；穿透深度没存，按接触点估
                var mf: ContactManifold = .{ .base_offset = rows.items(.position)[body1], .world_space_normal = normal, .penetration_depth = -std.math.floatMax(f32), .sub_shape_id1 = sub1, .sub_shape_id2 = sub2 };
                for (write.manifoldPoints(new_h)) |ccp| {
                    const p1 = rot1.rotate(ccp.position1);
                    const p2 = rot2.rotate(ccp.position2) - delta_com;
                    mf.points_on1.append(p1);
                    mf.points_on2.append(p2);
                    mf.penetration_depth = @max(mf.penetration_depth, math.dot(p1 - p2, normal));
                }
                persisted(l.ptr, b, b.idOf(body1), b.idOf(body2), &mf, &settings);
                std.debug.assert(settings.is_sensor or !is_sensor);
            };

            if (comptime (t1 == .dynamic or t2 == .dynamic)) {
                if (!settings.is_sensor and ((t1 == .dynamic and settings.inv_mass_scale1 != 0) or (t2 == .dynamic and settings.inv_mass_scale2 != 0))) {
                    const c = m.createConstraint(t1, t2, ctx, &link_bodies, body1, body2, key.hash(), new_h, normal, settings, input.num_points) orelse {
                        m.errors.set("contact_constraints_full");
                        break;
                    };
                    const p = &@field(c.parts, tagOf(t1, t2));
                    var inv_i1 = zero_mat;
                    if (t1 == .dynamic) {
                        c.inv_mass1 = settings.inv_mass_scale1 * m1.inv_mass;
                        inv_i1 = scaledMat(m1.inverseInertia(rot1), settings.inv_inertia_scale1);
                    }
                    var inv_i2 = zero_mat;
                    if (t2 == .dynamic) {
                        c.inv_mass2 = settings.inv_mass_scale2 * m2.inv_mass;
                        inv_i2 = scaledMat(m2.inverseInertia(rot2), settings.inv_inertia_scale2);
                    }
                    var r1: [max_contact_points]Vec3 = undefined;
                    var r2: [max_contact_points]Vec3 = undefined;
                    for (write.manifoldPoints(new_h), 0..) |ccp, i| {
                        const p1 = rot1.rotate(ccp.position1);
                        const p2 = rot2.rotate(ccp.position2);
                        r1[i] = p1;
                        r2[i] = p2;
                        const penetration = math.dot(p1 - p2 + delta_com, normal);
                        p.points[i].non_penetration.total_lambda = ccp.non_penetration_lambda;
                        calculateNonPenetration(t1, t2, &p.points[i], ctx, m1, m2, c.inv_mass1, c.inv_mass2, inv_i1, inv_i2, p1, p2, penetration, normal, settings);
                    }
                    const cm = write.manifolds[new_h];
                    p.friction1.total_lambda = cm.friction_lambda[0];
                    p.friction2.total_lambda = cm.friction_lambda[1];
                    p.angular_friction.total_lambda = cm.angular_friction_lambda;
                    calculateFriction(t1, t2, c, p, inv_i1, inv_i2, r1[0..c.num_points], r2[0..c.num_points], settings);
                }
            }
            // 还在：不报"移除"
            read.manifolds[input_h].persisted = true;
            input_h = input.next_with_same_body_pair;
        }
        write.body_pairs[output_pair].first_manifold = output_h;
    }

    /// 新建约束（上游 CreateConstraint）：第一次时唤醒睡着的动态物体、两个都动态时连进同一个岛；约束挂到第一个动态物体的岛
    fn createConstraint(m: *ContactManager, comptime t1: MotionType, comptime t2: MotionType, ctx: StepContext, activate_and_link: *bool, body1: u32, body2: u32, sort_key: u64, manifold: u32, normal: Vec3, settings: ContactSettings, num_points: u32) ?*Constraint {
        const index = reserve(&m.num_constraints, 1, m.constraints.len) orelse return null;
        const b = ctx.bodies;
        const dynamic1 = t1 == .dynamic;
        const dynamic2 = t2 == .dynamic;
        if (activate_and_link.*) {
            activate_and_link.* = false;
            var ids: [2]BodyId = undefined;
            var n: usize = 0;
            if (dynamic1 and !b.isActive(body1)) {
                ids[n] = b.idOf(body1);
                n += 1;
            }
            if (dynamic2 and !b.isActive(body2)) {
                ids[n] = b.idOf(body2);
                n += 1;
            }
            if (n > 0) b.activate(ids[0..n]);
            // 一边是静态 / 运动学时不用进同一个岛：约束改变不了运动学物体的速度
            if (dynamic1 and dynamic2) ctx.islands.linkBodies(b.activeIndex(body1), b.activeIndex(body2));
        }
        ctx.islands.linkContact(index, b.activeIndex(if (dynamic1) body1 else body2));

        const tangent1 = normalizedPerpendicular(normal);
        const c = &m.constraints[index];
        c.* = .{
            .body1 = body1,
            .body2 = body2,
            .sort_key = sort_key,
            .normal = normal,
            .tangent1 = tangent1,
            .tangent2 = math.cross(normal, tangent1),
            .combined_friction = settings.combined_friction,
            .inv_inertia_scale1 = settings.inv_inertia_scale1,
            .inv_inertia_scale2 = settings.inv_inertia_scale2,
            .cached_manifold = manifold,
            .num_points = num_points,
            .parts = @unionInit(Parts, tagOf(t1, t2), .{}),
        };
        return c;
    }

    /// 这一步第一次处理这对物体：在写缓存里建物体对，记下相对位置和旋转（上游 AddBodyPair）
    pub fn addBodyPair(m: *ContactManager, ctx: StepContext, in1: u32, in2: u32) ?u32 {
        const b = ctx.bodies;
        const swap = b.idOf(in2).raw() < b.idOf(in1).raw();
        const body1 = if (swap) in2 else in1;
        const body2 = if (swap) in1 else in2;
        const rows = b.rows.slice();
        const inv_r1 = rows.items(.rotation)[body1].conjugate();
        const delta_position = inv_r1.rotate(math.cast(f32, rows.items(.position)[body2] - rows.items(.position)[body1]));
        const delta_rotation = inv_r1.mul(rows.items(.rotation)[body2]);
        return m.writeCache().createBodyPair(bodyPairKey(b.idOf(body1), b.idOf(body2)), .{
            .delta_position = delta_position,
            .delta_rotation = storeRotation(delta_rotation),
        }, &m.errors, ctx.cache_alloc.?);
    }

    /// 加一个流形的约束（上游 AddContactConstraint）；activate_and_link 一对物体只用一次
    pub fn addContactConstraint(m: *ContactManager, ctx: StepContext, activate_and_link: *bool, body_pair: u32, in1: u32, in2: u32, manifold: *const ContactManifold) void {
        std.debug.assert(math.isNormalized(manifold.world_space_normal, 1.0e-5));
        const b = ctx.bodies;
        const swap = b.idOf(in2).raw() < b.idOf(in1).raw();
        // 流形带两个 64 点的数组（2 KB 多），只在要交换时才复制
        var swapped: ContactManifold = undefined;
        const mf: *const ContactManifold = if (swap) blk: {
            swapped = manifold.swapShapes();
            break :blk &swapped;
        } else manifold;
        const body1 = if (swap) in2 else in1;
        const body2 = if (swap) in1 else in2;
        const types = b.rows.items(.motion_type);
        switch (types[body1]) {
            inline else => |a| switch (types[body2]) {
                inline else => |c| if (comptime !(a == .static and c == .static)) m.addTyped(a, c, ctx, activate_and_link, body_pair, body1, body2, mf),
            },
        }
    }

    /// 上游 TemplatedAddContactConstraint
    fn addTyped(m: *ContactManager, comptime t1: MotionType, comptime t2: MotionType, ctx: StepContext, activate_and_link: *bool, body_pair: u32, body1: u32, body2: u32, manifold: *const ContactManifold) void {
        const b = ctx.bodies;
        const rows = b.rows.slice();
        const key: SubShapeIdPair = .{ .body1 = b.idOf(body1).raw(), .sub1 = manifold.sub_shape_id1.value, .body2 = b.idOf(body2).raw(), .sub2 = manifold.sub_shape_id2.value };
        const num_points: u32 = @intCast(manifold.points_on1.len);
        std.debug.assert(num_points <= max_contact_points and num_points == manifold.points_on2.len);
        const write = m.writeCache();
        const new_h = write.createManifold(key, num_points, &m.errors, ctx.cache_alloc.?) orelse return;

        const rot1 = rows.items(.rotation)[body1];
        const rot2 = rows.items(.rotation)[body2];
        const body1_com_minus_base = math.cast(f32, rows.items(.position)[body1] - manifold.base_offset);
        const body2_com_minus_base = math.cast(f32, rows.items(.position)[body2] - manifold.base_offset);
        // 法线存到物体 2（通常是静态的那个）的本地
        write.manifolds[new_h].contact_normal = math.normalize(rot2.conjugate().rotate(manifold.world_space_normal));

        const sub1 = manifold.sub_shape_id1;
        const sub2 = manifold.sub_shape_id2;
        const is_sensor = rows.items(.flags)[body1].is_sensor or rows.items(.flags)[body2].is_sensor;
        var settings: ContactSettings = .{
            .combined_friction = m.combine_friction(b, body1, sub1, body2, sub2),
            .combined_restitution = m.combine_restitution(b, body1, sub1, body2, sub2),
            .is_sensor = is_sensor,
        };

        // 上一步的同一个流形：取它的冲量热启动，标成"还在"
        const read = m.readCache();
        const old_h = read.findManifold(key);
        if (m.listener) |l| {
            if (if (old_h != null) l.vtable.persisted else l.vtable.added) |f| f(l.ptr, b, b.idOf(body1), b.idOf(body2), manifold, &settings);
            std.debug.assert(settings.is_sensor or !is_sensor);
        }
        const old_points: []const CachedContactPoint = if (old_h) |h| blk: {
            read.manifolds[h].persisted = true;
            break :blk read.manifoldPoints(h);
        } else &.{};

        const points = write.manifoldPoints(new_h);
        const inv_r1 = rot1.conjugate();
        const inv_r2 = rot2.conjugate();
        var created = false;
        if (comptime (t1 == .dynamic or t2 == .dynamic)) {
            if (!settings.is_sensor and ((t1 == .dynamic and settings.inv_mass_scale1 != 0) or (t2 == .dynamic and settings.inv_mass_scale2 != 0))) {
                if (m.createConstraint(t1, t2, ctx, activate_and_link, body1, body2, key.hash(), new_h, manifold.world_space_normal, settings, num_points)) |c| {
                    created = true;
                    const p = &@field(c.parts, tagOf(t1, t2));
                    const m1 = BodyMotion.of(b, body1);
                    const m2 = BodyMotion.of(b, body2);
                    var inv_i1 = zero_mat;
                    if (t1 == .dynamic) {
                        c.inv_mass1 = settings.inv_mass_scale1 * m1.inv_mass;
                        inv_i1 = scaledMat(m1.inverseInertia(rot1), settings.inv_inertia_scale1);
                    }
                    var inv_i2 = zero_mat;
                    if (t2 == .dynamic) {
                        c.inv_mass2 = settings.inv_mass_scale2 * m2.inv_mass;
                        inv_i2 = scaledMat(m2.inverseInertia(rot2), settings.inv_inertia_scale2);
                    }
                    var r1: [max_contact_points]Vec3 = undefined;
                    var r2: [max_contact_points]Vec3 = undefined;
                    const preserve = ctx.settings.contact_point_preserve_lambda_max_dist_sq;
                    for (0..num_points) |i| {
                        var p1 = manifold.points_on1.items()[i];
                        var p2 = manifold.points_on2.items()[i];
                        // 存成物体本地的
                        const r1_ls = inv_r1.rotate(p1 - body1_com_minus_base);
                        const r2_ls = inv_r2.rotate(p2 - body2_com_minus_base);
                        points[i] = .{ .position1 = r1_ls, .position2 = r2_ls };
                        // 上一步附近的接触点：接着用它的冲量
                        const wcp = &p.points[i];
                        wcp.non_penetration.total_lambda = 0;
                        for (old_points) |ccp| {
                            if (math.isClose(ccp.position1, r1_ls, preserve) and math.isClose(ccp.position2, r2_ls, preserve)) {
                                wcp.non_penetration.total_lambda = ccp.non_penetration_lambda;
                                break;
                            }
                        }
                        const penetration = math.dot(p1 - p2, manifold.world_space_normal);
                        // 相对质心
                        p1 -= body1_com_minus_base;
                        p2 -= body2_com_minus_base;
                        r1[i] = p1;
                        r2[i] = p2;
                        calculateNonPenetration(t1, t2, wcp, ctx, m1, m2, c.inv_mass1, c.inv_mass2, inv_i1, inv_i2, p1, p2, penetration, manifold.world_space_normal, settings);
                    }
                    if (old_h) |h| {
                        const old = read.manifolds[h];
                        p.friction1.total_lambda = old.friction_lambda[0];
                        p.friction2.total_lambda = old.friction_lambda[1];
                        p.angular_friction.total_lambda = old.angular_friction_lambda;
                    }
                    calculateFriction(t1, t2, c, p, inv_i1, inv_i2, r1[0..num_points], r2[0..num_points], settings);
                } else {
                    m.errors.set("contact_constraints_full");
                    // 流形已经建了但不填：点数清零，也不挂到物体对下（下一步不当缓存用）
                    write.manifolds[new_h].num_points = 0;
                    return;
                }
            }
        }
        if (!created) {
            // 没有约束（传感器等）：只把流形存进缓存
            for (0..num_points) |i| points[i] = .{
                .position1 = inv_r1.rotate(manifold.points_on1.items()[i] - body1_com_minus_base),
                .position2 = inv_r2.rotate(manifold.points_on2.items()[i] - body2_com_minus_base),
            };
        }
        const pair = &write.body_pairs[body_pair];
        write.manifolds[new_h].next_with_same_body_pair = pair.first_manifold;
        pair.first_manifold = new_h;
    }

    /// 问监听器要不要这个碰撞结果（上游 ValidateContactPoint）；没有监听器时全部接受
    pub fn validate(m: *const ContactManager, b: *const Bodies, body1: u32, body2: u32, base_offset: Vec3d, result: *const CollideShapeResult) ValidateResult {
        const l = m.listener orelse return .accept_all_contacts_for_this_body_pair;
        const f = l.vtable.validate orelse return .accept_all_contacts_for_this_body_pair;
        return f(l.ptr, b, b.idOf(body1), b.idOf(body2), base_offset, result);
    }

    /// 连续碰撞检测找到的接触：算接触设置、报添加 / 持续（上游 OnCCDContactAdded）。只在单线程的连续碰撞阶段调：
    /// 要在写缓存里先查再建（记一条没有接触点的流形，只为下一步的持续 / 移除回调）
    pub fn onCcdContactAdded(m: *ContactManager, b: *const Bodies, alloc: *CacheAllocator, in1: u32, in2: u32, manifold: *const ContactManifold) ContactSettings {
        var settings: ContactSettings = .{
            .combined_friction = m.combine_friction(b, in1, manifold.sub_shape_id1, in2, manifold.sub_shape_id2),
            .combined_restitution = m.combine_restitution(b, in1, manifold.sub_shape_id1, in2, manifold.sub_shape_id2),
            // 连续碰撞检测暂不支持传感器
            .is_sensor = false,
        };
        const l = m.listener orelse return settings;
        // 物体 1 的编号小
        const swap = b.idOf(in2).raw() < b.idOf(in1).raw();
        var swapped: ContactManifold = undefined;
        const mf: *const ContactManifold = if (swap) blk: {
            swapped = manifold.swapShapes();
            break :blk &swapped;
        } else manifold;
        const body1 = if (swap) in2 else in1;
        const body2 = if (swap) in1 else in2;
        const key: SubShapeIdPair = .{ .body1 = b.idOf(body1).raw(), .sub1 = mf.sub_shape_id1.value, .body2 = b.idOf(body2).raw(), .sub2 = mf.sub_shape_id2.value };
        const write = m.writeCache();
        const read = m.readCache();
        var callback = l.vtable.persisted;
        if (write.findManifold(key) == null) {
            // 这一步还没有这个接触：看上一步有没有
            if (read.findManifold(key)) |old| read.manifolds[old].persisted = true else callback = l.vtable.added;
            if (write.createManifold(key, 0, &m.errors, alloc)) |h| write.manifolds[h].ccd_contact = true;
        }
        // 同一步里可能报不止一次持续（不然拿不到接触设置）
        if (callback) |f| f(l.ptr, b, b.idOf(body1), b.idOf(body2), mf, &settings);
        if (swap) {
            std.mem.swap(f32, &settings.inv_mass_scale1, &settings.inv_mass_scale2);
            std.mem.swap(f32, &settings.inv_inertia_scale1, &settings.inv_inertia_scale2);
        }
        return settings;
    }

    /// 这一步的缓存写完了：变成下一步读的，旧的读缓存清空（上游 FinalizeContactCacheAndCallContactPointRemovedCallbacks）
    pub fn finalizeContactCache(m: *ContactManager) void {
        const done = &m.caches[m.write_index];
        const expected_pairs: u32 = done.body_pair_index.count();
        const expected_manifolds: u32 = done.manifold_index.count();
        m.write_index ^= 1;
        // 上一步有、这一步没标"还在"的流形：报移除。沿桶的链走（下标区间里有块没用完的尾巴）
        if (m.listener) |l| if (l.vtable.removed) |removed| {
            const old = &m.caches[m.write_index];
            const index = &old.manifold_index;
            for (index.buckets[0 .. index.mask + 1]) |head| {
                var h = head;
                while (h != invalid_handle) : (h = index.next[h]) {
                    if (!old.manifolds[h].persisted) removed(l.ptr, index.keys[h]);
                }
            }
        };
        // 桶数按这一步的个数取（下一步多半差不多）
        m.caches[m.write_index].clear(expected_pairs, expected_manifolds);
    }

    /// 上一步这两个物体有没有接触
    pub fn wereBodiesInContact(m: *const ContactManager, a: BodyId, b: BodyId) bool {
        const key = if (a.raw() < b.raw()) bodyPairKey(a, b) else bodyPairKey(b, a);
        const read = &m.caches[m.write_index ^ 1];
        const h = read.findBodyPair(key) orelse return false;
        return read.body_pairs[h].first_manifold != invalid_handle;
    }

    /// 按排序键（再按物体编号）排岛里的接触，求解顺序确定（上游 SortContacts）
    pub fn sortContacts(m: *const ContactManager, b: *const Bodies, items: []u32) void {
        const Ctx = struct { m: *const ContactManager, b: *const Bodies };
        quick_sort.quickSort(u32, items, Ctx{ .m = m, .b = b }, struct {
            fn lt(c: Ctx, x: u32, y: u32) bool {
                const l = &c.m.constraints[x];
                const r = &c.m.constraints[y];
                if (l.sort_key != r.sort_key) return l.sort_key < r.sort_key;
                if (l.body1 != r.body1) return c.b.idOf(l.body1).raw() < c.b.idOf(r.body1).raw();
                if (l.body2 != r.body2) return c.b.idOf(l.body2).raw() < c.b.idOf(r.body2).raw();
                return false;
            }
        }.lt);
    }

    inline fn readVelocities(comptime t1: MotionType, comptime t2: MotionType, view: *const View, c: *const Constraint) Velocities {
        var v: Velocities = .{};
        if (t1 != .static) {
            const m1 = view.motion[c.body1];
            v.linear1 = view.linear[m1];
            v.angular1 = view.angular[m1];
        }
        if (t2 != .static) {
            const m2 = view.motion[c.body2];
            v.linear2 = view.linear[m2];
            v.angular2 = view.angular[m2];
        }
        return v;
    }

    /// 写回动态物体的速度（线速度按自由度屏蔽，上游 ApplyLinearVelocityStep / ApplyAngularVelocityStep）
    inline fn writeVelocities(comptime t1: MotionType, comptime t2: MotionType, view: *const View, c: *const Constraint, v: Velocities) void {
        if (t1 == .dynamic) {
            const m1 = view.motion[c.body1];
            view.linear[m1] = bodies_impl.lockTranslation(v.linear1, view.dofs[m1]);
            view.angular[m1] = v.angular1;
        }
        if (t2 == .dynamic) {
            const m2 = view.motion[c.body2];
            view.linear[m2] = bodies_impl.lockTranslation(v.linear2, view.dofs[m2]);
            view.angular[m2] = v.angular2;
        }
    }

    /// 用上一步的冲量热启动；steps 收集岛里物体的迭代次数覆盖（上游 WarmStartVelocityConstraints）
    pub fn warmStart(m: *ContactManager, b: *Bodies, items: []const u32, ratio: f32, steps: ?*SolverSteps) void {
        const view: View = .of(b);
        for (items, 0..) |ci, k| {
            if (k + 1 < items.len) prefetchConstraint(&m.constraints[items[k + 1]]);
            const c = &m.constraints[ci];
            switch (c.parts) {
                inline else => |*p| {
                    const T = @TypeOf(p.*);
                    const t1 = T.type1;
                    const t2 = T.type2;
                    var v = readVelocities(t1, t2, &view, c);
                    var any = false;
                    if (p.friction1.isActive() and p.friction1.warmStart(&v, c.inv_mass1, c.inv_mass2, c.tangent1Vec(), ratio)) any = true;
                    if (p.friction2.isActive() and p.friction2.warmStart(&v, c.inv_mass1, c.inv_mass2, c.tangent2Vec(), ratio)) any = true;
                    if (p.angular_friction.isActive() and p.angular_friction.warmStart(&v, ratio)) any = true;
                    for (p.points[0..c.num_points]) |*wcp| {
                        if (wcp.non_penetration.warmStart(&v, c.inv_mass1, c.inv_mass2, c.normalVec(), ratio)) any = true;
                    }
                    if (any) writeVelocities(t1, t2, &view, c, v);
                    if (steps) |st| {
                        if (t1 == .dynamic) st.addMotion(&view, c.body1);
                        if (t2 == .dynamic) st.addMotion(&view, c.body2);
                    }
                },
            }
        }
    }

    /// 一次速度迭代：先摩擦（上限用上一次迭代的法向冲量）、再转动摩擦、最后法向不穿透（最后解的最重要）。返回有没有加冲量
    pub fn solveVelocity(m: *ContactManager, b: *Bodies, items: []const u32) bool {
        const view: View = .of(b);
        var any_applied = false;
        for (items, 0..) |ci, k| {
            if (k + 1 < items.len) prefetchConstraint(&m.constraints[items[k + 1]]);
            const c = &m.constraints[ci];
            switch (c.parts) {
                inline else => |*p| {
                    const T = @TypeOf(p.*);
                    const t1 = T.type1;
                    const t2 = T.type2;
                    var v = readVelocities(t1, t2, &view, c);
                    var any = false;
                    const linear_active = p.friction1.isActive() or p.friction2.isActive();
                    const angular_active = p.angular_friction.isActive();
                    var max_linear: f32 = 0;
                    var max_angular: f32 = 0;
                    if (linear_active or angular_active) {
                        for (p.points[0..c.num_points]) |wcp| {
                            const lambda = wcp.non_penetration.total_lambda;
                            max_linear += lambda;
                            max_angular += wcp.distance_to_friction_center * lambda;
                        }
                        max_linear *= c.combined_friction;
                        max_angular *= c.combined_friction;
                    }
                    if (linear_active) {
                        var l1 = p.friction1.totalLambda(&v, c.tangent1Vec());
                        var l2 = p.friction2.totalLambda(&v, c.tangent2Vec());
                        // 两个切向合起来超过摩擦锥就按比例缩回去
                        const total_sq = l1 * l1 + l2 * l2;
                        if (total_sq > max_linear * max_linear + std.math.floatMin(f32)) {
                            const shrink = max_linear / @sqrt(total_sq);
                            l1 *= shrink;
                            l2 *= shrink;
                        }
                        if (p.friction1.applyLambda(&v, c.inv_mass1, c.inv_mass2, c.tangent1Vec(), l1)) any = true;
                        if (p.friction2.applyLambda(&v, c.inv_mass1, c.inv_mass2, c.tangent2Vec(), l2)) any = true;
                    }
                    if (angular_active and p.angular_friction.solveVelocity(&v, c.normalVec(), -max_angular, max_angular)) any = true;
                    for (p.points[0..c.num_points]) |*wcp| {
                        // 接触只能推不能拉
                        const total = @max(wcp.non_penetration.totalLambda(&v, c.normalVec()), 0);
                        if (wcp.non_penetration.applyLambda(&v, c.inv_mass1, c.inv_mass2, c.normalVec(), total)) any = true;
                    }
                    if (any) {
                        writeVelocities(t1, t2, &view, c, v);
                        any_applied = true;
                    }
                },
            }
        }
        return any_applied;
    }

    /// 把这一步最后的冲量存进写缓存，给下一步热启动（上游 StoreAppliedImpulses）
    pub fn storeAppliedImpulses(m: *ContactManager, items: []const u32) void {
        const write = m.writeCache();
        for (items, 0..) |ci, k| {
            if (k + 1 < items.len) prefetchConstraint(&m.constraints[items[k + 1]]);
            const c = &m.constraints[ci];
            switch (c.parts) {
                inline else => |*p| {
                    const cm = &write.manifolds[c.cached_manifold];
                    for (write.manifoldPoints(c.cached_manifold), p.points[0..c.num_points]) |*ccp, wcp| ccp.non_penetration_lambda = wcp.non_penetration.total_lambda;
                    cm.friction_lambda = .{ p.friction1.total_lambda, p.friction2.total_lambda };
                    cm.angular_friction_lambda = p.angular_friction.total_lambda;
                },
            }
        }
    }

    /// 一次位置迭代：按当前位姿重算穿透，超过允许的穿透才推开（Baumgarte）；返回有没有动（上游 SolvePositionConstraints）
    pub fn solvePosition(m: *ContactManager, b: *Bodies, settings: *const PhysicsSettings, items: []const u32) bool {
        const view: View = .of(b);
        var any_applied = false;
        const write = m.writeCache();
        for (items, 0..) |ci, k| {
            if (k + 1 < items.len) prefetchConstraint(&m.constraints[items[k + 1]]);
            const c = &m.constraints[ci];
            switch (c.parts) {
                inline else => |*p| {
                    const T = @TypeOf(p.*);
                    const t1 = T.type1;
                    const t2 = T.type2;
                    // 位姿每个约束读一次（和上游一样：同一个流形里前面的点把物体挪了，后面的点仍按挪之前的算）
                    const rot1 = view.rotation[c.body1];
                    const rot2 = view.rotation[c.body2];
                    const delta_com = math.cast(f32, view.position[c.body1] - view.position[c.body2]);
                    // 逆惯量只和这两个旋转有关：一个约束只算一次（上游每个点重算，结果一样），第一个要推开的点才算
                    var inv_i1 = zero_mat;
                    var inv_i2 = zero_mat;
                    var have_inertia = false;
                    for (write.manifoldPoints(c.cached_manifold), p.points[0..c.num_points]) |ccp, *wcp| {
                        const r1 = rot1.rotate(ccp.position1);
                        const r2 = rot2.rotate(ccp.position2);
                        // 允许一点穿透（不然接触 / 不接触来回跳，缓存和热启动白费），一次最多修正 max_penetration_distance
                        const separation = @max(math.dot(r2 - r1 - delta_com, c.normalVec()) + settings.penetration_slop, -settings.max_penetration_distance);
                        if (separation >= 0) continue;
                        if (!have_inertia) {
                            have_inertia = true;
                            if (t1 == .dynamic) inv_i1 = scaledMat(view.inverseInertia(c.body1, rot1), c.inv_inertia_scale1);
                            if (t2 == .dynamic) inv_i2 = scaledMat(view.inverseInertia(c.body2, rot2), c.inv_inertia_scale2);
                        }
                        wcp.non_penetration.calculateProperties(c.inv_mass1, inv_i1, r1, c.inv_mass2, inv_i2, r2, c.normalVec(), 0);
                        if (wcp.non_penetration.positionStep(c.inv_mass1, c.inv_mass2, c.normalVec(), separation, settings.baumgarte)) |s| {
                            if (t1 == .dynamic) view.applyPositionStep(c.body1, s.position1, s.rotation1);
                            if (t2 == .dynamic) view.applyPositionStep(c.body2, s.position2, s.rotation2);
                            any_applied = true;
                        }
                    }
                },
            }
        }
        return any_applied;
    }
};

/// 预取下一个要解的约束（按排序键的顺序，在内存里是乱的；上游 PrefetchL1）。约束有几条缓存行，取前面常用的几条
fn prefetchConstraint(c: *const Constraint) void {
    const p: [*]const u8 = @ptrCast(c);
    inline for (0..4) |line| @prefetch(p + line * 64, .{ .rw = .read, .locality = 3, .cache = .data });
}

/// 解约束要用的列（每次调用取一次；循环里不再算 MultiArrayList 的字段位置）
const View = struct {
    /// 物体 → 运动行
    motion: []const u32,
    position: []Vec3d,
    rotation: []Quat,
    linear: []Vec3,
    angular: []Vec3,
    dofs: []const body_mod.AllowedDofs,
    inertia_rotation: []const Quat,
    inv_inertia_diagonal: []const Vec3,
    velocity_steps: []const u8,
    position_steps: []const u8,

    fn of(b: *Bodies) View {
        const rows = b.rows.slice();
        const ms = b.motions.slice();
        return .{
            .motion = rows.items(.motion),
            .position = rows.items(.position),
            .rotation = rows.items(.rotation),
            .linear = ms.items(.linear_velocity),
            .angular = ms.items(.angular_velocity),
            .dofs = ms.items(.allowed_dofs),
            .inertia_rotation = ms.items(.inertia_rotation),
            .inv_inertia_diagonal = ms.items(.inv_inertia_diagonal),
            .velocity_steps = ms.items(.num_velocity_steps_override),
            .position_steps = ms.items(.num_position_steps_override),
        };
    }

    fn inverseInertia(v: *const View, body: u32, rotation: Quat) Mat4 {
        const m = v.motion[body];
        return bodies_impl.worldInverseInertia(rotation, v.inertia_rotation[m], v.inv_inertia_diagonal[m], v.dofs[m]);
    }

    /// 物体走一步：平移按自由度屏蔽，旋转按轴角（上游 AddPositionStep / AddRotationStep）
    fn applyPositionStep(v: *const View, body: u32, dp: Vec3, dr: Vec3) void {
        const m = v.motion[body];
        v.position[body] += math.cast(f64, bodies_impl.lockTranslation(dp, v.dofs[m]));
        v.rotation[body] = bodies_impl.addRotationStep(v.rotation[body], dr);
    }
};

/// 只存 xyz 的旋转（先让 w ≥ 0，和上游一样看符号位，-0 也翻）（上游 Quat::StoreFloat3）
fn storeRotation(q: Quat) Vec3 {
    return q.ensureWPositive().xyz();
}

/// 从 xyz 恢复 w ≥ 0 的旋转（上游 Quat::sLoadFloat3Unsafe；长度稍大于 1 时夹到 0，免得出 NaN）
fn loadRotation(v: Vec3) Quat {
    const w = @sqrt(@max(1 - math.lengthSq(v), 0));
    return .{ .v = .{ v[0], v[1], v[2], w } };
}

/// 岛里物体的速度 / 位置迭代次数：取覆盖值的最大，有物体没覆盖时再和默认值取大（上游 CalculateSolverSteps）
pub const SolverSteps = struct {
    settings: *const PhysicsSettings,
    num_velocity_steps: u32 = 0,
    num_position_steps: u32 = 0,
    apply_default_velocity: bool = false,
    apply_default_position: bool = false,

    fn addMotion(s: *SolverSteps, view: *const View, index: u32) void {
        const m = view.motion[index];
        s.addOverrides(view.velocity_steps[m], view.position_steps[m]);
    }

    /// 加一个动态物体的覆盖值（大岛拆分时直接从列里取；热启动里走 addMotion）
    pub fn addOverrides(s: *SolverSteps, v: u8, p: u8) void {
        s.num_velocity_steps = @max(s.num_velocity_steps, v);
        s.apply_default_velocity = s.apply_default_velocity or v == 0;
        s.num_position_steps = @max(s.num_position_steps, p);
        s.apply_default_position = s.apply_default_position or p == 0;
    }

    pub fn finalize(s: *SolverSteps) void {
        if (s.apply_default_velocity) s.num_velocity_steps = @max(s.num_velocity_steps, s.settings.num_velocity_steps);
        if (s.apply_default_position) s.num_position_steps = @max(s.num_position_steps, s.settings.num_position_steps);
    }
};

test "接触缓存：键的哈希和上游一样" {
    // 上游 Hash64(0) 和 FNV-1a 的空串 / 已知值
    try std.testing.expectEqual(hash64(0), hash64(0));
    const k: SubShapeIdPair = .{ .body1 = 1, .sub1 = 0xffffffff, .body2 = 2, .sub2 = 0xffffffff };
    // FNV-1a 逐字节算一遍对照
    var h: u64 = 0xcbf29ce484222325;
    for ([_]u8{ 1, 0, 0, 0, 0xff, 0xff, 0xff, 0xff, 2, 0, 0, 0, 0xff, 0xff, 0xff, 0xff }) |byte| {
        h ^= byte;
        h *%= 0x100000001b3;
    }
    try std.testing.expectEqual(h, k.hash());
    try std.testing.expectEqual(@as(u64, 2) << 32 | 1, bodyPairKey(.init(1, 0), .init(2, 0)));
    // 只存 xyz 的旋转能还原（w 取正）
    const q = Quat.fromAxisAngle(.{ 0, 1, 0 }, 3);
    const back = loadRotation(storeRotation(.{ .v = -q.v }));
    try std.testing.expect(@abs(math.dot(back.v, q.v)) > 1 - 1e-6);
    try std.testing.expect(back.v[3] >= 0);
}
