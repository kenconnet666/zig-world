//! 代数句柄池：长期对象（实体、资源、GPU 资源……）用句柄引用，不存裸指针（docs/design/lifecycle.md）。
//!
//! - 句柄 = 下标 + 代数。槽位释放时代数加一，旧句柄就查不到了（`get` 返回 null），不会误用到复用这个槽位的新对象。
//! - 代数是奇数表示槽位活着、偶数表示空着，所以不用另存标志；代数快要回绕的槽位直接退役不再复用。
//! - 每个池的句柄是自己的类型（`Handle(Tag)`），纹理的句柄传不进网格的池，编译期就拦住。
//! - 值和代数分列存：遍历、查活着没有都只读代数那一列。
const std = @import("std");
const Allocator = std.mem.Allocator;

/// `Tag` 只用来区分类型（一般就是池里存的类型）。
pub fn Handle(comptime Tag: type) type {
    return packed struct(u64) {
        index: u32,
        generation: u32,

        pub const Target = Tag;
        /// 不指向任何东西（代数 0 是偶数，永远查不到）。
        pub const none: @This() = .{ .index = 0, .generation = 0 };

        pub fn eql(a: @This(), b: @This()) bool {
            return @as(u64, @bitCast(a)) == @as(u64, @bitCast(b));
        }

        pub fn isNone(h: @This()) bool {
            return h.generation == 0;
        }

        pub fn format(h: @This(), w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.print("{s}#{d}.{d}", .{ @typeName(Tag), h.index, h.generation });
        }
    };
}

pub fn Pool(comptime T: type) type {
    return TaggedPool(T, T);
}

/// 句柄类型由 Tag 定、和值的类型无关的池：值类型带泛型参数（如 CAD 拓扑的 `EdgeRecord(Curve)`）但句柄要通用时用。
pub fn TaggedPool(comptime T: type, comptime Tag: type) type {
    return struct {
        const Self = @This();
        pub const Id = Handle(Tag);

        values: std.ArrayList(T) = .empty,
        generations: std.ArrayList(u32) = .empty,
        free_list: std.ArrayList(u32) = .empty,
        live: u32 = 0,

        pub const empty: Self = .{};

        pub fn deinit(self: *Self, gpa: Allocator) void {
            self.values.deinit(gpa);
            self.generations.deinit(gpa);
            self.free_list.deinit(gpa);
            self.* = undefined;
        }

        pub fn count(self: *const Self) u32 {
            return self.live;
        }

        /// 放进一个值，优先复用空槽位。
        pub fn add(self: *Self, gpa: Allocator, value: T) Allocator.Error!Id {
            if (self.free_list.pop()) |index| {
                const g = &self.generations.items[index];
                g.* += 1; // 偶 → 奇：活了
                self.values.items[index] = value;
                self.live += 1;
                return .{ .index = index, .generation = g.* };
            }
            // 先把三列的容量都备好，中途失败不留半个槽位
            try self.values.ensureUnusedCapacity(gpa, 1);
            try self.generations.ensureUnusedCapacity(gpa, 1);
            try self.free_list.ensureTotalCapacity(gpa, self.values.items.len + 1);
            const index: u32 = @intCast(self.values.items.len);
            self.values.appendAssumeCapacity(value);
            self.generations.appendAssumeCapacity(1);
            self.live += 1;
            return .{ .index = index, .generation = 1 };
        }

        /// 取出并释放；句柄过期时返回 null（重复释放不会出错，调用方可以自己断言）。
        pub fn remove(self: *Self, h: Id) ?T {
            if (!self.contains(h)) return null;
            const g = &self.generations.items[h.index];
            g.* +%= 1; // 奇 → 偶：空了
            self.live -= 1;
            // 代数用到头的槽位退役：再复用就会回到 1，和很早以前的句柄撞上
            if (g.* != std.math.maxInt(u32) - 1) self.free_list.appendAssumeCapacity(h.index);
            return self.values.items[h.index];
        }

        pub fn contains(self: *const Self, h: Id) bool {
            return h.index < self.generations.items.len and self.generations.items[h.index] == h.generation and h.generation & 1 == 1;
        }

        /// 指针只在下一次 `add` 之前有效（数组可能搬家），不要存下来。
        pub fn get(self: *Self, h: Id) ?*T {
            return if (self.contains(h)) &self.values.items[h.index] else null;
        }

        pub fn getConst(self: *const Self, h: Id) ?*const T {
            return if (self.contains(h)) &self.values.items[h.index] else null;
        }

        pub const Entry = struct { id: Id, value: *T };

        /// 遍历活着的值（按下标顺序）。遍历中可以 `remove` 当前项，不能 `add`。
        pub fn iterator(self: *Self) Iterator {
            return .{ .pool = self };
        }

        pub const Iterator = struct {
            pool: *Self,
            index: u32 = 0,

            pub fn next(it: *Iterator) ?Entry {
                const gens = it.pool.generations.items;
                while (it.index < gens.len) {
                    const i = it.index;
                    it.index += 1;
                    if (gens[i] & 1 == 1) return .{ .id = .{ .index = i, .generation = gens[i] }, .value = &it.pool.values.items[i] };
                }
                return null;
            }
        };

        /// 关闭前报告没销毁的对象（最多列前 8 个），返回个数。资源、GPU 对象这类必须显式销毁的池在 `deinit` 前调。
        pub fn reportLeaks(self: *Self, comptime name: []const u8) u32 {
            if (self.live == 0) return 0;
            std.log.warn("pool " ++ name ++ ": {d} live objects at shutdown", .{self.live});
            var it = self.iterator();
            var shown: u32 = 0;
            while (it.next()) |e| : (shown += 1) {
                if (shown == 8) break;
                std.log.warn("  {f}", .{e.id});
            }
            return self.live;
        }
    };
}

const testing = std.testing;

test "句柄：放进、取出、过期句柄查不到，槽位复用时代数不同" {
    var pool: Pool(u32) = .empty;
    defer pool.deinit(testing.allocator);

    const a = try pool.add(testing.allocator, 10);
    const b = try pool.add(testing.allocator, 20);
    try testing.expectEqual(20, pool.get(b).?.*);
    try testing.expectEqual(10, pool.remove(a));
    try testing.expectEqual(null, pool.remove(a));
    try testing.expectEqual(null, pool.get(a));

    const c = try pool.add(testing.allocator, 30);
    try testing.expectEqual(a.index, c.index);
    try testing.expect(!a.eql(c));
    try testing.expectEqual(null, pool.get(a));
    try testing.expectEqual(30, pool.get(c).?.*);
    try testing.expectEqual(2, pool.count());
    try testing.expect(!pool.contains(.none));
}

test "句柄：遍历只给活着的，遍历中可以删当前项" {
    var pool: Pool(u8) = .empty;
    defer pool.deinit(testing.allocator);
    var ids: [5]Pool(u8).Id = undefined;
    for (&ids, 0..) |*id, i| id.* = try pool.add(testing.allocator, @intCast(i));
    _ = pool.remove(ids[1]);

    var sum: u32 = 0;
    var it = pool.iterator();
    while (it.next()) |e| {
        sum += e.value.*;
        if (e.value.* == 2) _ = pool.remove(e.id);
    }
    try testing.expectEqual(0 + 2 + 3 + 4, sum);
    try testing.expectEqual(3, pool.count());
    try testing.expectEqual(3, pool.reportLeaks("test"));
}

test "句柄：不同池的句柄是不同类型" {
    const Mesh = struct { a: u8 };
    const Texture = struct { b: u8 };
    try testing.expect(Handle(Mesh) != Handle(Texture));
    try testing.expectEqual(8, @sizeOf(Handle(Mesh)));
}

test "句柄：带标签的池，句柄类型和值类型无关" {
    const EdgeTag = struct {};
    var a: TaggedPool(struct { x: u8 }, EdgeTag) = .empty;
    defer a.deinit(testing.allocator);
    var b: TaggedPool(struct { y: f64 }, EdgeTag) = .empty;
    defer b.deinit(testing.allocator);
    try testing.expect(@TypeOf(a).Id == @TypeOf(b).Id);
    const h = try a.add(testing.allocator, .{ .x = 3 });
    try testing.expectEqual(3, a.get(h).?.x);
}

test "句柄：代数用到头的槽位退役" {
    var pool: Pool(u8) = .empty;
    defer pool.deinit(testing.allocator);
    const a = try pool.add(testing.allocator, 1);
    pool.generations.items[a.index] = std.math.maxInt(u32) - 2; // 模拟用过很多次
    _ = pool.remove(.{ .index = a.index, .generation = std.math.maxInt(u32) - 2 });
    const b = try pool.add(testing.allocator, 2);
    try testing.expect(b.index != a.index);
}
