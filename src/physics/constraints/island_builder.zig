//! 模拟岛：互相有接触 / 约束的活动物体连成一个岛，岛之间可以并行求解、整岛入睡。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/IslandBuilder.h / .cpp（MIT）。
//!
//! 物体用"在活动物体里的序号"（我们的运动行号）表示。连接用并查集，每个物体指向同岛里序号更小的物体
//!（原子操作，多个线程可以同时连）。Finalize 后按岛排好物体、接触、约束；岛按约束数从多到少排（大岛先解，并行时负载均衡）。
//! 每步的数组从调用方给的每步 arena 分配，`reset` 时不用逐个释放（上游用 TempAllocator 逐个 Free）。
const std = @import("std");
const BodyId = @import("../body/id.zig").BodyId;
const quick_sort = @import("../quick_sort.zig");
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;

const Link = struct {
    /// 同岛里序号更小的物体（指向自己表示是岛里序号最小的）
    linked_to: Atomic(u32),
    /// Finalize 时填的岛编号
    island: u32 = 0,
};

pub const IslandBuilder = struct {
    gpa: Allocator,
    links: []Link = &.{},

    // 每步的数据（每步 arena 分配）
    contact_links: []u32 = &.{},
    constraint_links: []u32 = &.{},
    num_contacts: u32 = 0,
    num_constraints: u32 = 0,
    num_active_bodies: u32 = 0,
    num_islands: u32 = 0,
    body_islands: []BodyId = &.{},
    body_island_ends: []u32 = &.{},
    contact_islands: []u32 = &.{},
    contact_island_ends: []u32 = &.{},
    constraint_islands: []u32 = &.{},
    constraint_island_ends: []u32 = &.{},
    /// 按约束数从多到少的岛编号；没有接触也没有约束时是空的（岛按原顺序）
    islands_sorted: []u32 = &.{},
    num_position_steps: []u8 = &.{},

    /// max_active_bodies：最多同时有多少活动物体（物体数上限）
    pub fn init(gpa: Allocator, max_active_bodies: u32) Allocator.Error!IslandBuilder {
        const links = try gpa.alloc(Link, max_active_bodies);
        // 每个物体先连自己；buildBodyIslands 用完会恢复成这样，不用每步重置
        for (links, 0..) |*l, i| l.* = .{ .linked_to = .init(@intCast(i)) };
        return .{ .gpa = gpa, .links = links };
    }

    pub fn deinit(b: *IslandBuilder) void {
        b.gpa.free(b.links);
        b.* = undefined;
    }

    /// 每步开始时：给最多 max_contacts 个接触留位置
    pub fn prepareContactConstraints(b: *IslandBuilder, arena: Allocator, max_contacts: u32) Allocator.Error!void {
        std.debug.assert(b.num_contacts == 0 and b.num_islands == 0);
        b.contact_links = try arena.alloc(u32, max_contacts);
    }

    /// 每步开始时：给 num_constraints 个（非接触）约束留位置
    pub fn prepareNonContactConstraints(b: *IslandBuilder, arena: Allocator, num_constraints: u32) Allocator.Error!void {
        std.debug.assert(b.num_constraints == 0 and b.num_islands == 0);
        b.num_constraints = num_constraints;
        b.constraint_links = try arena.alloc(u32, num_constraints);
    }

    fn lowestBodyIndex(b: *const IslandBuilder, active_index: u32) u32 {
        var i = active_index;
        while (true) {
            const to = b.links[i].linked_to.load(.monotonic);
            if (to == i) return i;
            i = to;
        }
    }

    /// 把两个活动物体连进同一个岛（有一个不活动就不连：静态物体不进岛）
    pub fn linkBodies(b: *IslandBuilder, first: u32, second: u32) void {
        if (first >= b.links.len or second >= b.links.len) return;
        var first_to = first;
        var second_to = second;
        while (true) {
            // 顺着链走到序号最小的；下面的比较交换失败时（别的线程改了链）从那里接着找
            first_to = b.lowestBodyIndex(first_to);
            second_to = b.lowestBodyIndex(second_to);
            if (first_to != second_to) {
                // 总是大的连到小的；走到的末端一定指向自己，不是的话说明被别的线程改了，重来
                if (first_to < second_to) {
                    if (b.links[second_to].linked_to.cmpxchgWeak(second_to, first_to, .monotonic, .monotonic)) |_| continue;
                } else {
                    if (b.links[first_to].linked_to.cmpxchgWeak(first_to, second_to, .monotonic, .monotonic)) |_| continue;
                }
            }
            // 链可能很长：让传进来的两个物体直接指向找到的最小序号（只改小不改大）
            const lowest = @min(first_to, second_to);
            _ = b.links[first].linked_to.fetchMin(lowest, .monotonic);
            _ = b.links[second].linked_to.fetchMin(lowest, .monotonic);
            return;
        }
    }

    pub fn linkConstraint(b: *IslandBuilder, constraint_index: u32, active_index: u32) void {
        b.constraint_links[constraint_index] = active_index;
    }

    pub fn linkContact(b: *IslandBuilder, contact_index: u32, active_index: u32) void {
        b.contact_links[contact_index] = active_index;
    }

    /// 连完之后：按岛排好物体、接触、约束，岛按约束数排序
    pub fn finalize(b: *IslandBuilder, arena: Allocator, active_bodies: []const BodyId, num_contacts: u32) Allocator.Error!void {
        b.num_contacts = num_contacts;
        try b.buildBodyIslands(arena, active_bodies);
        if (b.num_constraints > 0) {
            const r = try b.buildConstraintIslands(arena, b.constraint_links[0..b.num_constraints]);
            b.constraint_islands = r.items;
            b.constraint_island_ends = r.ends;
        }
        if (num_contacts > 0) {
            const r = try b.buildConstraintIslands(arena, b.contact_links[0..num_contacts]);
            b.contact_islands = r.items;
            b.contact_island_ends = r.ends;
        }
        try b.sortIslands(arena);
        b.num_position_steps = try arena.alloc(u8, b.num_islands);
    }

    fn buildBodyIslands(b: *IslandBuilder, arena: Allocator, active: []const BodyId) Allocator.Error!void {
        const n: u32 = @intCast(active.len);
        b.num_active_bodies = n;
        b.body_islands = try arena.alloc(BodyId, n);
        // 多分配一个：总是给"下一个岛"的计数加一
        const starts = try arena.alloc(u32, n + 1);
        starts[0] = 0;
        std.debug.assert(b.num_islands == 0);
        for (0..n) |i| {
            const link = &b.links[i];
            const s = link.linked_to.load(.monotonic);
            if (s != i) {
                // 连到序号更小的物体：它的岛编号已经填过（从小到大循环）
                std.debug.assert(s < i);
                link.island = b.links[s].island;
                starts[link.island + 1] += 1;
            } else {
                // 岛里序号最小的：新岛
                link.island = b.num_islands;
                b.num_islands += 1;
                starts[b.num_islands] = 1;
            }
        }
        // 计数变成起点
        var island: u32 = 1;
        while (island < b.num_islands) : (island += 1) starts[island] += starts[island - 1];
        // 按岛排好物体，顺便把链恢复成指向自己
        for (0..n) |i| {
            const link = &b.links[i];
            const start = &starts[link.island];
            b.body_islands[start.*] = active[i];
            start.* += 1;
            link.linked_to.store(@intCast(i), .monotonic);
        }
        std.debug.assert(b.num_islands == 0 or starts[b.num_islands - 1] == n);
        // 每个起点都加到了末尾，现在是终点
        b.body_island_ends = starts;
    }

    fn buildConstraintIslands(b: *const IslandBuilder, arena: Allocator, to_body: []const u32) Allocator.Error!struct { items: []u32, ends: []u32 } {
        const items = try arena.alloc(u32, to_body.len);
        // 多一个：不用在循环里判断边界
        const ends = try arena.alloc(u32, b.num_islands + 1);
        @memset(ends, 0);
        for (to_body) |body| ends[b.links[body].island + 1] += 1;
        var island: u32 = 1;
        while (island < b.num_islands) : (island += 1) ends[island] += ends[island - 1];
        for (to_body, 0..) |body, c| {
            const e = &ends[b.links[body].island];
            items[e.*] = @intCast(c);
            e.* += 1;
        }
        return .{ .items = items, .ends = ends };
    }

    fn sortIslands(b: *IslandBuilder, arena: Allocator) Allocator.Error!void {
        if (b.num_contacts == 0 and b.num_constraints == 0) return;
        b.islands_sorted = try arena.alloc(u32, b.num_islands);
        for (b.islands_sorted, 0..) |*s, i| s.* = @intCast(i);
        const counts = try arena.alloc(u32, b.num_islands);
        for (counts, 0..) |*c, i| c.* = rangeLen(b.constraint_island_ends, i) + rangeLen(b.contact_island_ends, i);
        // 大岛先解：最慢的任务最先开始，各线程更可能同时做完
        quick_sort.quickSort(u32, b.islands_sorted, counts, struct {
            fn more(cs: []const u32, x: u32, y: u32) bool {
                return cs[x] > cs[y];
            }
        }.more);
    }

    fn rangeLen(ends: []const u32, i: usize) u32 {
        if (ends.len == 0) return 0;
        return if (i == 0) ends[0] else ends[i] - ends[i - 1];
    }

    fn sortedIndex(b: *const IslandBuilder, island: u32) u32 {
        std.debug.assert(island < b.num_islands);
        return if (b.islands_sorted.len > 0) b.islands_sorted[island] else island;
    }

    fn range(ends: []const u32, items: anytype, i: u32) @TypeOf(items) {
        const begin = if (i > 0) ends[i - 1] else 0;
        return items[begin..ends[i]];
    }

    /// 第 island 个岛（按排序后的顺序）里的物体
    pub fn bodiesInIsland(b: *const IslandBuilder, island: u32) []BodyId {
        return range(b.body_island_ends, b.body_islands, b.sortedIndex(island));
    }

    /// 岛里的约束下标；没有约束时是空的
    pub fn constraintsInIsland(b: *const IslandBuilder, island: u32) []u32 {
        if (b.num_constraints == 0) return &.{};
        return range(b.constraint_island_ends, b.constraint_islands, b.sortedIndex(island));
    }

    /// 岛里的接触下标（之后会被换成接触约束的存储位置、排序）；没有接触时是空的
    pub fn contactsInIsland(b: *const IslandBuilder, island: u32) []u32 {
        if (b.num_contacts == 0) return &.{};
        return range(b.contact_island_ends, b.contact_islands, b.sortedIndex(island));
    }

    pub fn setNumPositionSteps(b: *IslandBuilder, island: u32, steps: u32) void {
        std.debug.assert(steps < 256);
        b.num_position_steps[island] = @intCast(steps);
    }

    pub fn numPositionSteps(b: *const IslandBuilder, island: u32) u32 {
        return b.num_position_steps[island];
    }

    /// 一步结束：清掉每步的数据（内存在调用方的 arena 里，一起释放）
    pub fn resetIslands(b: *IslandBuilder) void {
        const links = b.links;
        const gpa = b.gpa;
        b.* = .{ .gpa = gpa, .links = links };
    }
};

test "岛：并查集连成岛，岛号按最小序号排，接触按岛分组，岛按接触数从多到少排" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var b = try IslandBuilder.init(gpa, 8);
    defer b.deinit();
    try b.prepareContactConstraints(arena.allocator(), 8);
    // 0-3-5 一个岛，1-4 一个岛，2、6 各自一个；7 不活动
    b.linkBodies(5, 3);
    b.linkBodies(3, 0);
    b.linkBodies(4, 1);
    b.linkBodies(2, 99); // 一边不活动：不连
    // 接触：岛 {0,3,5} 三个，岛 {1,4} 一个
    const contact_body = [_]u32{ 0, 4, 5, 3 };
    for (contact_body, 0..) |body, c| b.linkContact(@intCast(c), body);
    var active: [7]BodyId = undefined;
    for (&active, 0..) |*id, i| id.* = .init(@intCast(i), 1);
    try b.finalize(arena.allocator(), &active, contact_body.len);
    try std.testing.expectEqual(@as(u32, 4), b.num_islands);

    // 排序后：接触最多的岛 {0,3,5} 在最前，然后 {1,4}，再然后没有接触的
    const first = b.bodiesInIsland(0);
    try std.testing.expectEqual(@as(usize, 3), first.len);
    try std.testing.expectEqual(@as(u32, 0), first[0].index);
    try std.testing.expectEqual(@as(u32, 3), first[1].index);
    try std.testing.expectEqual(@as(u32, 5), first[2].index);
    try std.testing.expectEqualSlices(u32, &.{ 0, 2, 3 }, b.contactsInIsland(0));
    try std.testing.expectEqualSlices(u32, &.{1}, b.contactsInIsland(1));
    try std.testing.expectEqual(@as(usize, 0), b.contactsInIsland(2).len);
    try std.testing.expectEqual(@as(usize, 2), b.bodiesInIsland(1).len);

    // 用完链恢复成指向自己，下一步重新开始
    b.resetIslands();
    for (b.links, 0..) |l, i| try std.testing.expectEqual(@as(u32, @intCast(i)), l.linked_to.load(.monotonic));
}
