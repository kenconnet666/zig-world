//! 形状查询的公共类型：子形状编号、射线和它的设置 / 结果、点测试结果、收集器。
//! 收集器是鸭子类型（Jolt 是虚接口）：任何有 `addHit(hit)`、`earlyOutFraction() f32`、`shouldEarlyOut() bool`、
//! `bodyId() BodyId` 的值都行；这里给出常用的三种：全部、最近、任意一个。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/SubShapeID.h、RayCast.h、CastResult.h、
//! CollisionCollectorImpl.h（MIT）。
const std = @import("std");
const math = @import("core").math;
const Vec3 = math.Vec3;
pub const BodyId = @import("../body/id.zig").BodyId;

/// 子形状编号：从根形状到叶子（一般是三角形）的路径，每一层只占自己需要的位。
/// 例：复合形状 A（5 个子形状，3 位）→ 复合形状 B（3 个，2 位）→ 网格 C（7 位），编号是 CCCCCCCBBAAA。
/// 形状结构变了（比如从复合形状里删掉子形状）之后旧编号无效。
pub const SubShapeId = packed struct(u32) {
    value: u32 = empty_value,

    pub const empty_value: u32 = std.math.maxInt(u32);
    pub const max_bits = 32;
    pub const empty: SubShapeId = .{};

    /// 取出当前一层的编号（先父后子），返回它和剩下的部分。
    pub fn pop(id: SubShapeId, bits: u6) struct { value: u32, rest: SubShapeId } {
        const mask: u32 = @truncate((@as(u64, 1) << bits) - 1);
        // 左边补 1：没有剩余时全是 1（用 u64 做，32 位左移 32 位在 x86 上不变）
        const fill: u32 = @truncate(@as(u64, empty_value) << @intCast(max_bits - @as(u32, bits)));
        const rest: u32 = @as(u32, @truncate(@as(u64, id.value) >> bits)) | fill;
        return .{ .value = id.value & mask, .rest = .{ .value = rest } };
    }

    /// 还有没有没取的位（不是 100% 准：编号可能全是 1，只用于断言）。
    pub fn isEmpty(id: SubShapeId) bool {
        return id.value == empty_value;
    }

    pub fn eql(a: SubShapeId, b: SubShapeId) bool {
        return a.value == b.value;
    }
};

/// 递归下到子形状时往编号里压一层。
pub const SubShapeIdCreator = struct {
    id: SubShapeId = .empty,
    bit: u6 = 0,

    pub fn push(c: SubShapeIdCreator, value: u32, bits: u6) SubShapeIdCreator {
        std.debug.assert(@as(u64, value) < (@as(u64, 1) << bits));
        var out = c;
        const mask: u32 = @truncate(((@as(u64, 1) << bits) - 1) << c.bit);
        out.id.value = (out.id.value & ~mask) | (value << @intCast(c.bit));
        out.bit = c.bit + bits;
        std.debug.assert(out.bit <= SubShapeId.max_bits);
        return out;
    }
};

/// 射线 origin + t·direction，t ∈ [0, 1]（direction 的长度就是射线长度）。
pub const RayCast = struct {
    origin: Vec3,
    direction: Vec3,

    pub fn pointAt(r: RayCast, t: f32) Vec3 {
        return r.origin + math.scale(r.direction, t);
    }

    pub fn transformed(r: RayCast, m: math.Mat4) RayCast {
        const o = m.mulPoint(r.origin);
        return .{ .origin = o, .direction = m.mulPoint(r.origin + r.direction) - o };
    }
};

pub const BackFaceMode = enum { ignore_back_faces, collide_with_back_faces };

pub const RayCastSettings = struct {
    /// 三角形（网格、高度场）的背面要不要算命中
    back_face_mode_triangles: BackFaceMode = .ignore_back_faces,
    /// 凸形状的背面（从里面射出去的那一下）要不要算命中
    back_face_mode_convex: BackFaceMode = .ignore_back_faces,
    /// 凸形状当实心：起点在里面时在 t = 0 命中
    treat_convex_as_solid: bool = true,

    pub fn setBackFaceMode(s: *RayCastSettings, mode: BackFaceMode) void {
        s.back_face_mode_triangles = mode;
        s.back_face_mode_convex = mode;
    }
};

/// 命中类型可以声明：`initial_early_out`（收集器开始时接受多远的命中，默认 FLT_MAX）、
/// `should_early_out`（提前结束的上限降到它就不用再找了，默认 -FLT_MAX）、`earlyOutFraction()`。
/// 对应 Jolt 的 CollisionCollectorTraits*。
const flt_max = std.math.floatMax(f32);

pub const RayCastResult = struct {
    fraction: f32 = 1 + std.math.floatEps(f32),
    sub_shape_id: SubShapeId = .empty,
    /// 哪个物体（宽相 / 窄相查询时填）
    body: BodyId = .invalid,

    /// 只要射线长度以内的命中；fraction 0 的命中没法更近了
    pub const initial_early_out: f32 = 1 + std.math.floatEps(f32);
    pub const should_early_out: f32 = 0;
};

pub const CollidePointResult = struct {
    body: BodyId = .invalid,
    sub_shape_id: SubShapeId = .empty,
};

fn initialEarlyOut(comptime Hit: type) f32 {
    return if (@hasDecl(Hit, "initial_early_out")) Hit.initial_early_out else flt_max;
}

fn shouldEarlyOutAt(comptime Hit: type) f32 {
    return if (@hasDecl(Hit, "should_early_out")) Hit.should_early_out else -flt_max;
}

/// 收集全部命中。不提前结束。
pub fn AllHits(comptime Hit: type) type {
    return struct {
        gpa: std.mem.Allocator,
        hits: std.ArrayList(Hit) = .empty,
        /// 给结果填的物体编号（宽相设置）
        body: BodyId = .invalid,
        /// 内存不够时丢弃命中并记下（addHit 没有错误返回值）
        out_of_memory: bool = false,

        pub fn init(gpa: std.mem.Allocator) @This() {
            return .{ .gpa = gpa };
        }
        pub fn deinit(c: *@This()) void {
            c.hits.deinit(c.gpa);
        }
        pub fn addHit(c: *@This(), hit: Hit) void {
            c.hits.append(c.gpa, hit) catch {
                c.out_of_memory = true;
            };
        }
        pub fn earlyOutFraction(_: *const @This()) f32 {
            return initialEarlyOut(Hit);
        }
        pub fn shouldEarlyOut(_: *const @This()) bool {
            return false;
        }
        pub fn bodyId(c: *const @This()) BodyId {
            return c.body;
        }
        /// 按距离从近到远排（Hit 要有 fraction 或 penetration_depth 字段）
        pub fn sort(c: *@This()) void {
            std.mem.sort(Hit, c.hits.items, {}, struct {
                fn lt(_: void, a: Hit, b: Hit) bool {
                    return earlyOutOf(a) < earlyOutOf(b);
                }
            }.lt);
        }
    };
}

/// 只留最近的命中；提前结束的上限随命中收紧。
pub fn ClosestHit(comptime Hit: type) type {
    return struct {
        hit: ?Hit = null,
        early_out: f32 = initialEarlyOut(Hit),
        body: BodyId = .invalid,

        pub fn addHit(c: *@This(), hit: Hit) void {
            const f = earlyOutOf(hit);
            if (c.hit == null or f < c.early_out) {
                c.early_out = f;
                c.hit = hit;
            }
        }
        pub fn earlyOutFraction(c: *const @This()) f32 {
            return c.early_out;
        }
        pub fn shouldEarlyOut(c: *const @This()) bool {
            return c.early_out <= shouldEarlyOutAt(Hit);
        }
        pub fn bodyId(c: *const @This()) BodyId {
            return c.body;
        }
    };
}

/// 有一个命中就停。
pub fn AnyHit(comptime Hit: type) type {
    return struct {
        hit: ?Hit = null,
        body: BodyId = .invalid,

        pub fn addHit(c: *@This(), hit: Hit) void {
            c.hit = hit;
        }
        pub fn earlyOutFraction(c: *const @This()) f32 {
            return if (c.hit != null) shouldEarlyOutAt(Hit) else initialEarlyOut(Hit);
        }
        pub fn shouldEarlyOut(c: *const @This()) bool {
            return c.hit != null;
        }
        pub fn bodyId(c: *const @This()) BodyId {
            return c.body;
        }
    };
}

/// 命中的"距离"（越小越优先）：类型自己定义的 earlyOutFraction()（碰撞是 -穿透深度，扫掠在 fraction 0 时也是）；
/// 没有就用 fraction 字段（射线）；点测试一律 0。
pub fn earlyOutOf(hit: anytype) f32 {
    const H = @TypeOf(hit);
    if (@hasDecl(H, "earlyOutFraction")) return hit.earlyOutFraction();
    if (@hasField(H, "fraction")) return hit.fraction;
    return 0;
}

const testing = std.testing;

test "子形状编号：逐层压入、先父后子取出" {
    const c = SubShapeIdCreator{};
    const c1 = c.push(5, 3); // 复合形状 A
    const c2 = c1.push(2, 2); // 复合形状 B
    const c3 = c2.push(99, 7); // 网格 C
    try testing.expectEqual(12, c3.bit);
    const a = c3.id.pop(3);
    try testing.expectEqual(5, a.value);
    const b = a.rest.pop(2);
    try testing.expectEqual(2, b.value);
    const m = b.rest.pop(7);
    try testing.expectEqual(99, m.value);
    try testing.expect(m.rest.isEmpty());
    try testing.expect(SubShapeId.empty.isEmpty());
    try testing.expect(SubShapeId.empty.pop(32).rest.isEmpty());
}

test "收集器：最近的、全部排序、任意一个" {
    var closest: ClosestHit(RayCastResult) = .{};
    closest.addHit(.{ .fraction = 0.5 });
    closest.addHit(.{ .fraction = 0.7 });
    closest.addHit(.{ .fraction = 0.2 });
    try testing.expectEqual(0.2, closest.hit.?.fraction);
    try testing.expectEqual(0.2, closest.earlyOutFraction());

    var all: AllHits(RayCastResult) = .init(testing.allocator);
    defer all.deinit();
    all.addHit(.{ .fraction = 0.5 });
    all.addHit(.{ .fraction = 0.1 });
    all.sort();
    try testing.expectEqual(0.1, all.hits.items[0].fraction);

    var any: AnyHit(CollidePointResult) = .{};
    try testing.expect(!any.shouldEarlyOut());
    any.addHit(.{});
    try testing.expect(any.shouldEarlyOut());
}
