//! 会话表（共享服务）：终端会话（shell/term.zig）、调试会话（debug/debug.zig）共用。
//! 表里每个会话带引用计数：表一份，正在用它的调用各一份（find / add / takeAll 拿到的要 release），
//! 这样停掉一个会话时别的调用还拿着它也不会悬空。
//! T 要有：`id: []const u8`、`refs: std.atomic.Value(u32)`（初值 1，是表的那份）、`fn release(*T) void`（减到 0 时释放自己）、
//! `fn alive(*T) bool`。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn Registry(comptime T: type) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        io: std.Io,
        lock: std.Io.Mutex = .init,
        list: std.ArrayList(*T) = .empty,
        next: std.atomic.Value(u32) = .init(1),

        pub fn init(gpa: Allocator, io: std.Io) Self {
            return .{ .gpa = gpa, .io = io };
        }

        pub fn deinit(s: *Self) void {
            for (s.list.items) |x| x.release();
            s.list.deinit(s.gpa);
        }

        /// 下一个编号（t1、t2……的数字）
        pub fn nextNumber(s: *Self) u32 {
            return s.next.fetchAdd(1, .monotonic);
        }

        /// 按名字找（null 是最新的一个）；拿到的要 release
        pub fn find(s: *Self, id: ?[]const u8) ?*T {
            s.lock.lockUncancelable(s.io);
            defer s.lock.unlock(s.io);
            const found = if (id) |name| for (s.list.items) |x| {
                if (std.mem.eql(u8, x.id, name)) break x;
            } else null else s.list.last();
            if (found) |x| _ = x.refs.fetchAdd(1, .acq_rel);
            return found;
        }

        /// 放进表（表拿走 x 原来的那份引用），再给调用方一份；调用方用完 release
        pub fn add(s: *Self, x: *T) Allocator.Error!void {
            s.lock.lockUncancelable(s.io);
            defer s.lock.unlock(s.io);
            try s.list.append(s.gpa, x);
            _ = x.refs.fetchAdd(1, .acq_rel);
        }

        /// 从表里拿掉（放掉表的那份）
        pub fn remove(s: *Self, x: *T) void {
            s.lock.lockUncancelable(s.io);
            const idx = std.mem.findScalar(*T, s.list.items, x);
            if (idx) |i| _ = s.list.orderedRemove(i);
            s.lock.unlock(s.io);
            if (idx != null) x.release();
        }

        /// 结束了的清掉
        pub fn sweep(s: *Self) void {
            s.lock.lockUncancelable(s.io);
            var dead: std.ArrayList(*T) = .empty;
            defer dead.deinit(s.gpa);
            var i: usize = 0;
            while (i < s.list.items.len) {
                if (!s.list.items[i].alive()) dead.append(s.gpa, s.list.orderedRemove(i)) catch {} else i += 1;
            }
            s.lock.unlock(s.io);
            for (dead.items) |x| x.release();
        }

        /// 全部（各给调用方一份引用，用完 release）
        pub fn takeAll(s: *Self, a: Allocator) Allocator.Error![]const *T {
            s.lock.lockUncancelable(s.io);
            defer s.lock.unlock(s.io);
            const out = try a.dupe(*T, s.list.items);
            for (out) |x| _ = x.refs.fetchAdd(1, .acq_rel);
            return out;
        }

        /// 一个一行（给 mat_info 和启动器的 hold）；only_alive 时只列活着的
        pub fn lines(s: *Self, a: Allocator, only_alive: bool, comptime line: fn (*T, Allocator) []const u8) []const []const u8 {
            s.lock.lockUncancelable(s.io);
            defer s.lock.unlock(s.io);
            var out: std.ArrayList([]const u8) = .empty;
            for (s.list.items) |x| {
                if (only_alive and !x.alive()) continue;
                out.append(a, line(x, a)) catch {};
            }
            return out.items;
        }
    };
}

test "会话表：找、加、拿掉、清掉结束了的，引用计数到 0 才释放" {
    const t = std.testing;
    const Item = struct {
        id: []const u8,
        refs: std.atomic.Value(u32) = .init(1),
        dead: bool = false,
        freed: *u32,
        fn release(x: *@This()) void {
            if (x.refs.fetchSub(1, .acq_rel) == 1) x.freed.* += 1;
        }
        fn alive(x: *@This()) bool {
            return !x.dead;
        }
    };
    var freed: u32 = 0;
    var r: Registry(Item) = .init(t.allocator, t.io);
    defer r.deinit();
    var a1: Item = .{ .id = "a", .freed = &freed };
    var b1: Item = .{ .id = "b", .freed = &freed };
    try r.add(&a1);
    a1.release();
    try r.add(&b1);
    b1.release();
    const got = r.find(null).?;
    try t.expectEqualStrings("b", got.id);
    r.remove(got);
    try t.expectEqual(@as(u32, 0), freed);
    got.release();
    try t.expectEqual(@as(u32, 1), freed);
    a1.dead = true;
    r.sweep();
    try t.expectEqual(@as(u32, 2), freed);
    try t.expect(r.find("a") == null);
}
