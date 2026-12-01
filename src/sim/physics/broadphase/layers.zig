//! 对象层和宽相层：对象层决定物体能和哪些对象层碰撞；对象层映射到宽相层，同一个宽相层的物体在宽相里同一棵树里。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/ObjectLayer.h、ObjectLayerPairFilterTable.h、ObjectLayerPairFilterMask.h、
//! BroadPhase/BroadPhaseLayer.h、BroadPhaseLayerInterfaceTable.h / Mask.h、ObjectVsBroadPhaseLayerFilterTable.h / Mask.h（MIT）。
//!
//! 接口都是鸭子类型（上游是虚类）：
//! - 对象层过滤：`shouldCollide(ObjectLayer) bool`；
//! - 对象层对过滤：`shouldCollide(ObjectLayer, ObjectLayer) bool`；
//! - 宽相层接口：`numBroadPhaseLayers() u32`、`broadPhaseLayer(ObjectLayer) BroadPhaseLayer`；
//! - 对象层对宽相层过滤：`shouldCollide(ObjectLayer, BroadPhaseLayer) bool`；
//! - 宽相层过滤：`shouldCollide(BroadPhaseLayer) bool`。
const std = @import("std");
const Allocator = std.mem.Allocator;

/// 自己定的：16 位（上游默认）
pub const ObjectLayer = u16;
pub const object_layer_invalid: ObjectLayer = std.math.maxInt(ObjectLayer);
pub const BroadPhaseLayer = u8;
pub const broad_phase_layer_invalid: BroadPhaseLayer = 0xff;

/// 什么都不过滤（对象层、对象层对、对象层对宽相层、宽相层都能用）
pub const allow_all: struct {
    pub fn shouldCollide(_: @This(), _: anytype) bool {
        return true;
    }
} = .{};

pub const allow_all_pairs: struct {
    pub fn shouldCollide(_: @This(), _: anytype, _: anytype) bool {
        return true;
    }
} = .{};

/// 用对象层对过滤器和一个固定的层过滤（"能和 layer 碰的对象层"）
pub fn DefaultObjectLayerFilter(comptime PairFilter: type) type {
    return struct {
        pair_filter: PairFilter,
        layer: ObjectLayer,
        pub fn shouldCollide(f: @This(), other: ObjectLayer) bool {
            return f.pair_filter.shouldCollide(f.layer, other);
        }
    };
}

/// 只要某一个对象层
pub const SpecifiedObjectLayerFilter = struct {
    layer: ObjectLayer,
    pub fn shouldCollide(f: SpecifiedObjectLayerFilter, other: ObjectLayer) bool {
        return f.layer == other;
    }
};

/// 用对象层对宽相层过滤器和一个固定的对象层过滤宽相层
pub fn DefaultBroadPhaseLayerFilter(comptime ObjectVsBroadPhase: type) type {
    return struct {
        filter: ObjectVsBroadPhase,
        layer: ObjectLayer,
        pub fn shouldCollide(f: @This(), bp: BroadPhaseLayer) bool {
            return f.filter.shouldCollide(f.layer, bp);
        }
    };
}

pub const SpecifiedBroadPhaseLayerFilter = struct {
    layer: BroadPhaseLayer,
    pub fn shouldCollide(f: SpecifiedBroadPhaseLayerFilter, other: BroadPhaseLayer) bool {
        return f.layer == other;
    }
};

/// 用表决定两个对象层能不能碰撞：只存下三角（对称）
pub const ObjectLayerPairFilterTable = struct {
    num_layers: u32,
    table: []u8,

    /// 一开始所有层对都不碰撞
    pub fn init(gpa: Allocator, num_layers: u32) Allocator.Error!ObjectLayerPairFilterTable {
        const t = try gpa.alloc(u8, (@as(usize, num_layers) * (num_layers + 1) / 2 + 7) / 8);
        @memset(t, 0);
        return .{ .num_layers = num_layers, .table = t };
    }
    pub fn deinit(f: *ObjectLayerPairFilterTable, gpa: Allocator) void {
        gpa.free(f.table);
        f.* = undefined;
    }
    fn bit(f: *const ObjectLayerPairFilterTable, a: ObjectLayer, b: ObjectLayer) usize {
        const lo: usize = @min(a, b);
        const hi: usize = @max(a, b);
        std.debug.assert(hi < f.num_layers);
        // 第 hi 行从 hi * (hi + 1) / 2 开始
        return hi * (hi + 1) / 2 + lo;
    }
    pub fn enableCollision(f: *ObjectLayerPairFilterTable, a: ObjectLayer, b: ObjectLayer) void {
        const i = f.bit(a, b);
        f.table[i >> 3] |= @as(u8, 1) << @intCast(i & 7);
    }
    pub fn disableCollision(f: *ObjectLayerPairFilterTable, a: ObjectLayer, b: ObjectLayer) void {
        const i = f.bit(a, b);
        f.table[i >> 3] &= ~(@as(u8, 1) << @intCast(i & 7));
    }
    pub fn shouldCollide(f: *const ObjectLayerPairFilterTable, a: ObjectLayer, b: ObjectLayer) bool {
        const i = f.bit(a, b);
        return f.table[i >> 3] & (@as(u8, 1) << @intCast(i & 7)) != 0;
    }
};

/// 对象层 → 宽相层的表
pub const BroadPhaseLayerInterfaceTable = struct {
    num_broad_phase_layers: u32,
    object_to_broad_phase: []BroadPhaseLayer,

    pub fn init(gpa: Allocator, num_object_layers: u32, num_broad_phase_layers: u32) Allocator.Error!BroadPhaseLayerInterfaceTable {
        const m = try gpa.alloc(BroadPhaseLayer, num_object_layers);
        @memset(m, 0);
        return .{ .num_broad_phase_layers = num_broad_phase_layers, .object_to_broad_phase = m };
    }
    pub fn deinit(f: *BroadPhaseLayerInterfaceTable, gpa: Allocator) void {
        gpa.free(f.object_to_broad_phase);
        f.* = undefined;
    }
    pub fn map(f: *BroadPhaseLayerInterfaceTable, object_layer: ObjectLayer, bp: BroadPhaseLayer) void {
        std.debug.assert(bp < f.num_broad_phase_layers);
        f.object_to_broad_phase[object_layer] = bp;
    }
    pub fn numBroadPhaseLayers(f: *const BroadPhaseLayerInterfaceTable) u32 {
        return f.num_broad_phase_layers;
    }
    pub fn broadPhaseLayer(f: *const BroadPhaseLayerInterfaceTable, layer: ObjectLayer) BroadPhaseLayer {
        return f.object_to_broad_phase[layer];
    }
};

/// 对象层能不能和宽相层碰撞的表：从宽相层接口和对象层对过滤器算出来（对象层能碰宽相层里任何一个对象层就算能碰）
pub const ObjectVsBroadPhaseLayerFilterTable = struct {
    num_broad_phase_layers: u32,
    table: []u8,

    pub fn init(gpa: Allocator, bp_interface: anytype, num_broad_phase_layers: u32, pair_filter: anytype, num_object_layers: u32) Allocator.Error!ObjectVsBroadPhaseLayerFilterTable {
        const t = try gpa.alloc(u8, (@as(usize, num_broad_phase_layers) * num_object_layers + 7) / 8);
        @memset(t, 0);
        var f: ObjectVsBroadPhaseLayerFilterTable = .{ .num_broad_phase_layers = num_broad_phase_layers, .table = t };
        for (0..num_object_layers) |o1| for (0..num_object_layers) |o2| {
            const b2 = bp_interface.broadPhaseLayer(@intCast(o2));
            std.debug.assert(b2 < num_broad_phase_layers);
            if (pair_filter.shouldCollide(@intCast(o1), @intCast(o2))) {
                const i = f.bit(@intCast(o1), b2);
                f.table[i >> 3] |= @as(u8, 1) << @intCast(i & 7);
            }
        };
        return f;
    }
    pub fn deinit(f: *ObjectVsBroadPhaseLayerFilterTable, gpa: Allocator) void {
        gpa.free(f.table);
        f.* = undefined;
    }
    fn bit(f: *const ObjectVsBroadPhaseLayerFilterTable, a: ObjectLayer, b: BroadPhaseLayer) usize {
        return @as(usize, a) * f.num_broad_phase_layers + b;
    }
    pub fn shouldCollide(f: *const ObjectVsBroadPhaseLayerFilterTable, a: ObjectLayer, b: BroadPhaseLayer) bool {
        const i = f.bit(a, b);
        return f.table[i >> 3] & (@as(u8, 1) << @intCast(i & 7)) != 0;
    }
};

/// 组位 + 掩码位的对象层（类似 Bullet）：低 8 位是组，高 8 位是掩码；两层能碰撞当且仅当 组1 & 掩码2 和 组2 & 掩码1 都不为 0
pub const ObjectLayerPairFilterMask = struct {
    pub const num_bits = @bitSizeOf(ObjectLayer) / 2;
    pub const mask: u32 = (1 << num_bits) - 1;

    pub fn objectLayer(group: u32, collide_mask: u32) ObjectLayer {
        std.debug.assert(group & ~mask == 0 and collide_mask & ~mask == 0);
        return @intCast((group & mask) | (collide_mask << num_bits));
    }
    pub fn groupOf(layer: ObjectLayer) u32 {
        return layer & mask;
    }
    pub fn maskOf(layer: ObjectLayer) u32 {
        return layer >> num_bits;
    }
    pub fn shouldCollide(_: ObjectLayerPairFilterMask, a: ObjectLayer, b: ObjectLayer) bool {
        return groupOf(a) & maskOf(b) != 0 and groupOf(b) & maskOf(a) != 0;
    }
};

/// 配合 ObjectLayerPairFilterMask：宽相层按"包含的组、排除的组"配置，按顺序取第一个匹配的，都不匹配用最后一层
pub const BroadPhaseLayerInterfaceMask = struct {
    mappings: []Mapping,

    const Mapping = struct { include: u32 = 0, exclude: u32 = ~@as(u32, 0) };

    pub fn init(gpa: Allocator, num_broad_phase_layers: u32) Allocator.Error!BroadPhaseLayerInterfaceMask {
        std.debug.assert(num_broad_phase_layers > 0);
        const m = try gpa.alloc(Mapping, num_broad_phase_layers);
        @memset(m, .{});
        return .{ .mappings = m };
    }
    pub fn deinit(f: *BroadPhaseLayerInterfaceMask, gpa: Allocator) void {
        gpa.free(f.mappings);
        f.* = undefined;
    }
    pub fn configureLayer(f: *BroadPhaseLayerInterfaceMask, bp: BroadPhaseLayer, include: u32, exclude: u32) void {
        f.mappings[bp] = .{ .include = include, .exclude = exclude };
    }
    pub fn numBroadPhaseLayers(f: *const BroadPhaseLayerInterfaceMask) u32 {
        return @intCast(f.mappings.len);
    }
    pub fn broadPhaseLayer(f: *const BroadPhaseLayerInterfaceMask, layer: ObjectLayer) BroadPhaseLayer {
        const group = ObjectLayerPairFilterMask.groupOf(layer);
        for (f.mappings, 0..) |m, i| {
            if (group & m.include != 0 and group & m.exclude == 0) return @intCast(i);
        }
        return @intCast(f.mappings.len - 1);
    }
    /// 对象层能不能和宽相层碰撞（最后一层什么都可能有）
    pub fn shouldCollide(f: *const BroadPhaseLayerInterfaceMask, layer: ObjectLayer, bp: BroadPhaseLayer) bool {
        return bp == f.mappings.len - 1 or f.mappings[bp].include & ObjectLayerPairFilterMask.maskOf(layer) != 0;
    }
};

const testing = std.testing;

test "层：表过滤器对称、对象层对宽相层表、组 / 掩码" {
    var pairs = try ObjectLayerPairFilterTable.init(testing.allocator, 5);
    defer pairs.deinit(testing.allocator);
    pairs.enableCollision(1, 3);
    pairs.enableCollision(4, 4);
    try testing.expect(pairs.shouldCollide(3, 1));
    try testing.expect(pairs.shouldCollide(4, 4));
    try testing.expect(!pairs.shouldCollide(0, 1));
    pairs.disableCollision(3, 1);
    try testing.expect(!pairs.shouldCollide(1, 3));
    pairs.enableCollision(0, 2);

    var bpi = try BroadPhaseLayerInterfaceTable.init(testing.allocator, 5, 2);
    defer bpi.deinit(testing.allocator);
    bpi.map(2, 1);
    bpi.map(4, 1);
    var ovb = try ObjectVsBroadPhaseLayerFilterTable.init(testing.allocator, &bpi, 2, &pairs, 5);
    defer ovb.deinit(testing.allocator);
    try testing.expect(ovb.shouldCollide(0, 1)); // 0 能碰 2，2 在宽相层 1
    try testing.expect(!ovb.shouldCollide(0, 0));
    try testing.expect(ovb.shouldCollide(4, 1));
    try testing.expect(!ovb.shouldCollide(1, 0));

    const M = ObjectLayerPairFilterMask;
    const a = M.objectLayer(0b01, 0b10);
    const b = M.objectLayer(0b10, 0b01);
    const c = M.objectLayer(0b10, 0b00);
    try testing.expect((M{}).shouldCollide(a, b));
    try testing.expect(!(M{}).shouldCollide(a, c));
    var bpm = try BroadPhaseLayerInterfaceMask.init(testing.allocator, 2);
    defer bpm.deinit(testing.allocator);
    bpm.configureLayer(0, 0b01, 0);
    try testing.expectEqual(0, bpm.broadPhaseLayer(a));
    try testing.expectEqual(1, bpm.broadPhaseLayer(b));
    try testing.expect(bpm.shouldCollide(b, 0)); // b 的掩码 0b01 包含层 0 的组
    try testing.expect(!bpm.shouldCollide(a, 0));
    try testing.expect(bpm.shouldCollide(a, 1)); // 最后一层
}
