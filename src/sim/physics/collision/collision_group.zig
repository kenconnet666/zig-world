//! 碰撞组：同一个组（比如一个布娃娃）里的物体按子组的表决定碰不碰。
//! 两个物体碰撞，当且仅当：两个都没有组过滤器；或者第一个的过滤器说能碰；或者第一个没有、第二个的过滤器说能碰。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/CollisionGroup.h、GroupFilter.h、GroupFilterTable.h（MIT）。
//! 和上游不同（自己定的）：组过滤器只有表这一种实现（上游是虚类，可以自定义），不引用计数——过滤器由使用方持有，
//! 物体在用时不能释放；要别的规则用物体对过滤（P4）。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const GroupId = u32;
pub const SubGroupId = u32;
pub const invalid_group: GroupId = std.math.maxInt(GroupId);
pub const invalid_sub_group: SubGroupId = std.math.maxInt(SubGroupId);

pub const CollisionGroup = struct {
    filter: ?*const GroupFilterTable = null,
    group: GroupId = invalid_group,
    sub_group: SubGroupId = invalid_sub_group,

    pub const invalid: CollisionGroup = .{};

    pub fn eql(a: CollisionGroup, b: CollisionGroup) bool {
        return a.filter == b.filter and a.group == b.group and a.sub_group == b.sub_group;
    }

    /// 用第一个不为空的过滤器判断
    pub fn canCollide(a: CollisionGroup, b: CollisionGroup) bool {
        if (a.filter) |f| return f.canCollide(a, b);
        if (b.filter) |f| return f.canCollide(b, a);
        return true;
    }
};

/// 规则：有一个在无效组里就碰；不同组就碰；同组但过滤器不同就不碰；同组同过滤器时同子组不碰，否则查表。
/// 表对称、对角线（同子组）不存，只存下三角：N 个子组 N(N-1)/2 位。
pub const GroupFilterTable = struct {
    num_sub_groups: u32,
    table: []u8,

    /// 一开始除了同子组都能碰
    pub fn init(gpa: Allocator, num_sub_groups: u32) Allocator.Error!GroupFilterTable {
        const bits: usize = if (num_sub_groups == 0) 0 else @as(usize, num_sub_groups) * (num_sub_groups - 1) / 2;
        const t = try gpa.alloc(u8, (bits + 7) / 8);
        @memset(t, 0xff);
        return .{ .num_sub_groups = num_sub_groups, .table = t };
    }

    pub fn deinit(f: *GroupFilterTable, gpa: Allocator) void {
        gpa.free(f.table);
        f.* = undefined;
    }

    fn bit(f: *const GroupFilterTable, a: SubGroupId, b: SubGroupId) usize {
        std.debug.assert(a != b);
        const lo: usize = @min(a, b);
        const hi: usize = @max(a, b);
        std.debug.assert(hi < f.num_sub_groups);
        // 第 hi 行从 hi * (hi - 1) / 2 开始
        return hi * (hi - 1) / 2 + lo;
    }

    pub fn disableCollision(f: *GroupFilterTable, a: SubGroupId, b: SubGroupId) void {
        const i = f.bit(a, b);
        f.table[i >> 3] &= ~(@as(u8, 1) << @intCast(i & 7));
    }

    pub fn enableCollision(f: *GroupFilterTable, a: SubGroupId, b: SubGroupId) void {
        const i = f.bit(a, b);
        f.table[i >> 3] |= @as(u8, 1) << @intCast(i & 7);
    }

    pub fn isCollisionEnabled(f: *const GroupFilterTable, a: SubGroupId, b: SubGroupId) bool {
        const i = f.bit(a, b);
        return f.table[i >> 3] & (@as(u8, 1) << @intCast(i & 7)) != 0;
    }

    pub fn canCollide(f: *const GroupFilterTable, g1: CollisionGroup, g2: CollisionGroup) bool {
        _ = f;
        // 第一个在无效组里就碰（下一条保证第二个也不在无效组里时才往下走）
        if (g1.group == invalid_group) return true;
        if (g1.group != g2.group) return true;
        // 同组但过滤器不同：不碰
        if (g1.filter != g2.filter) return false;
        if (g1.sub_group == g2.sub_group) return false;
        return g1.filter.?.isCollisionEnabled(g1.sub_group, g2.sub_group);
    }
};

test "碰撞组：无效组、不同组、同组同子组、查表、过滤器不同" {
    var t = try GroupFilterTable.init(std.testing.allocator, 5);
    defer t.deinit(std.testing.allocator);
    t.disableCollision(1, 3);
    try std.testing.expect(!t.isCollisionEnabled(3, 1));
    try std.testing.expect(t.isCollisionEnabled(0, 4));
    t.enableCollision(3, 1);
    try std.testing.expect(t.isCollisionEnabled(1, 3));
    t.disableCollision(0, 2);

    const a: CollisionGroup = .{ .filter = &t, .group = 7, .sub_group = 0 };
    const b: CollisionGroup = .{ .filter = &t, .group = 7, .sub_group = 2 };
    const c: CollisionGroup = .{ .filter = &t, .group = 7, .sub_group = 4 };
    const other_group: CollisionGroup = .{ .filter = &t, .group = 8, .sub_group = 0 };
    try std.testing.expect(!a.canCollide(b)); // 表里关了
    try std.testing.expect(!b.canCollide(a));
    try std.testing.expect(a.canCollide(c));
    try std.testing.expect(!a.canCollide(a)); // 同子组
    try std.testing.expect(a.canCollide(other_group));
    // 第一个没有过滤器时用第二个的（反过来问）：不同组 → 碰
    try std.testing.expect(CollisionGroup.invalid.canCollide(a));
    // 同组但过滤器不同（另一个没有过滤器也算）→ 不碰
    try std.testing.expect(!a.canCollide(.{ .group = 7, .sub_group = 2 }));
    try std.testing.expect(!(CollisionGroup{ .group = 7, .sub_group = 2 }).canCollide(a));
    // 都没有过滤器
    try std.testing.expect(CollisionGroup.invalid.canCollide(.invalid));
}
