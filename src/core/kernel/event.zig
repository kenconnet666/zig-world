//! 事件：事件是类型，分发方式是事件约定的一部分（docs/design/plugins.md）。
//!
//! ```zig
//! pub const FrameBegin = kernel.Event("frame/begin", .{ .mode = .emit, .Payload = u64 });
//! pub const Key = kernel.Event("input/key", .{ .mode = .bail, .Payload = KeyEvent, .Result = Handled });
//! ```
//!
//! | 方式 | 监听者 | `fire` 的结果 |
//! |---|---|---|
//! | emit | `fn (ctx, Payload) void` | 无 |
//! | serial | `fn (ctx, Payload) anyerror!void`，按顺序执行 | 第一个错误中止并返回 |
//! | bail | `fn (ctx, Payload) ?Result` | 第一个非空的结果 |
//! | waterfall | `fn (ctx, Payload, Next) Result`，可以包一层或不调 `next` 短路 | `waterfall(E, payload, final)` |
//!
//! 监听者按 `order`（小的先）再按注册顺序执行。分发中途可以注册或删除监听者：删掉的不再被调用，新加的从下一次分发生效。
//! 键是事件名的哈希（不是类型地址），运行期插件的 DLL 里声明的同名事件对得上。热路径不走事件。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Mode = enum { emit, serial, bail, waterfall };

pub const Spec = struct {
    mode: Mode,
    Payload: type,
    /// bail 和 waterfall 的结果类型
    Result: type = void,
};

pub fn Event(comptime name: []const u8, comptime spec: Spec) type {
    return struct {
        pub const event_name = name;
        pub const key: u64 = std.hash.Wyhash.hash(0, name);
        pub const mode = spec.mode;
        pub const Payload = spec.Payload;
        pub const Result = spec.Result;
        /// 类型擦除后的监听函数
        pub const Thunk = switch (spec.mode) {
            .emit => fn (?*anyopaque, Payload) void,
            .serial => fn (?*anyopaque, Payload) anyerror!void,
            .bail => fn (?*anyopaque, Payload) ?Result,
            .waterfall => fn (?*anyopaque, Payload, Next(@This())) Result,
        };
    };
}

/// waterfall 监听者拿到的"后面的链"。
pub fn Next(comptime E: type) type {
    return struct {
        bus: *Bus,
        list: *Bus.List,
        index: usize,
        end: usize,
        final: *const fn (E.Payload) E.Result,

        pub fn call(n: @This(), payload: E.Payload) E.Result {
            var i = n.index;
            while (i < n.end) : (i += 1) {
                const l = n.list.items.items[i];
                if (!l.alive) continue;
                const f: *const E.Thunk = @ptrCast(@alignCast(l.func)); // 安全：同一个键下只存 E.Thunk
                return f(l.ctx, payload, .{ .bus = n.bus, .list = n.list, .index = i + 1, .end = n.end, .final = n.final });
            }
            return n.final(payload);
        }
    };
}

pub const ListenerId = struct { key: u64, id: u32 };

pub const OnOptions = struct {
    /// 小的先执行；一样大时按注册顺序
    order: i32 = 0,
};

pub const Bus = struct {
    gpa: Allocator,
    /// 值是指针：分发中途注册新事件导致哈希表搬家时，正在分发的列表不动
    lists: std.AutoHashMapUnmanaged(u64, *List) = .empty,
    next_id: u32 = 1,

    pub const List = struct {
        items: std.ArrayList(Listener) = .empty,
        /// 正在分发的层数（分发中删除只做标记，最外层分发结束后压紧）
        dispatching: u32 = 0,
        dead: u32 = 0,
    };

    pub const Listener = struct {
        id: u32,
        order: i32,
        alive: bool = true,
        ctx: ?*anyopaque,
        func: *const anyopaque,
    };

    pub fn init(gpa: Allocator) Bus {
        return .{ .gpa = gpa };
    }

    pub fn deinit(bus: *Bus) void {
        var it = bus.lists.valueIterator();
        while (it.next()) |l| {
            l.*.items.deinit(bus.gpa);
            bus.gpa.destroy(l.*);
        }
        bus.lists.deinit(bus.gpa);
        bus.* = undefined;
    }

    /// 注册监听者。`ctx` 是任意指针（或 `{}`），`f` 的第一个参数是 `@TypeOf(ctx)`（ctx 为 `{}` 时没有这个参数），
    /// 其余参数和返回值按事件的分发方式（见文件头）；不对就是编译错误。
    pub fn on(bus: *Bus, comptime E: type, ctx: anytype, comptime f: anytype, options: OnOptions) Allocator.Error!ListenerId {
        const thunk: *const E.Thunk = &erase(E, @TypeOf(ctx), f);
        const gop = try bus.lists.getOrPut(bus.gpa, E.key);
        if (!gop.found_existing) {
            gop.value_ptr.* = bus.gpa.create(List) catch |err| {
                bus.lists.removeByPtr(gop.key_ptr);
                return err;
            };
            gop.value_ptr.*.* = .{};
        }
        const list = gop.value_ptr.*;
        // 插在同 order 的最后；分发中插入会打乱下标，所以分发中一律追加到末尾（下次压紧时不重排，顺序以追加为准）
        var at = list.items.items.len;
        if (list.dispatching == 0) {
            while (at > 0 and list.items.items[at - 1].order > options.order) at -= 1;
        }
        const id = bus.next_id;
        bus.next_id += 1;
        try list.items.insert(bus.gpa, at, .{ .id = id, .order = options.order, .ctx = if (@TypeOf(ctx) == void) null else @ptrCast(@constCast(ctx)), .func = thunk });
        return .{ .key = E.key, .id = id };
    }

    /// 删除监听者；已经删过的忽略。
    pub fn off(bus: *Bus, id: ListenerId) void {
        const list = bus.lists.get(id.key) orelse return;
        for (list.items.items, 0..) |*l, i| if (l.id == id.id and l.alive) {
            if (list.dispatching > 0) {
                l.alive = false;
                list.dead += 1;
            } else _ = list.items.orderedRemove(i);
            return;
        };
    }

    pub fn listenerCount(bus: *const Bus, comptime E: type) usize {
        const list = bus.lists.get(E.key) orelse return 0;
        return list.items.items.len - list.dead;
    }

    /// 分发 emit / serial / bail 事件；返回类型按方式：void / anyerror!void / ?Result。
    pub fn fire(bus: *Bus, comptime E: type, payload: E.Payload) switch (E.mode) {
        .emit => void,
        .serial => anyerror!void,
        .bail => ?E.Result,
        .waterfall => @compileError("waterfall events use bus.waterfall(E, payload, final)"),
    } {
        const list = bus.lists.get(E.key) orelse return switch (E.mode) {
            .bail => null,
            else => {},
        };
        list.dispatching += 1;
        defer bus.endDispatch(list);
        const end = list.items.items.len; // 分发中新加的不在这次调用
        var i: usize = 0;
        while (i < end) : (i += 1) {
            const l = list.items.items[i]; // 每次重新取：监听者里注册新的会让数组搬家
            if (!l.alive) continue;
            const f: *const E.Thunk = @ptrCast(@alignCast(l.func)); // 安全：同一个键下只存 E.Thunk
            switch (E.mode) {
                .emit => f(l.ctx, payload),
                .serial => try f(l.ctx, payload),
                .bail => if (f(l.ctx, payload)) |r| return r,
                .waterfall => unreachable,
            }
        }
        return switch (E.mode) {
            .bail => null,
            else => {},
        };
    }

    /// 分发 waterfall 事件：第一个监听者拿到 `next`，链的末尾是 `final`。
    pub fn waterfall(bus: *Bus, comptime E: type, payload: E.Payload, final: *const fn (E.Payload) E.Result) E.Result {
        comptime std.debug.assert(E.mode == .waterfall);
        const list = bus.lists.get(E.key) orelse return final(payload);
        list.dispatching += 1;
        defer bus.endDispatch(list);
        const n: Next(E) = .{ .bus = bus, .list = list, .index = 0, .end = list.items.items.len, .final = final };
        return n.call(payload);
    }

    fn endDispatch(bus: *Bus, list: *List) void {
        _ = bus;
        list.dispatching -= 1;
        if (list.dispatching > 0 or list.dead == 0) return;
        var w: usize = 0;
        for (list.items.items) |l| if (l.alive) {
            list.items.items[w] = l;
            w += 1;
        };
        list.items.shrinkRetainingCapacity(w);
        list.dead = 0;
    }
};

/// 把用户的监听函数包成类型擦除的 `E.Thunk`。
fn erase(comptime E: type, comptime Ctx: type, comptime f: anytype) E.Thunk {
    const S = struct {
        fn ctxOf(p: ?*anyopaque) Ctx {
            return if (Ctx == void) {} else @ptrCast(@alignCast(p.?)); // 安全：p 是 on() 存进去的 ctx
        }
        fn emit(p: ?*anyopaque, x: E.Payload) void {
            if (Ctx == void) f(x) else f(ctxOf(p), x);
        }
        fn serial(p: ?*anyopaque, x: E.Payload) anyerror!void {
            return if (Ctx == void) f(x) else f(ctxOf(p), x);
        }
        fn bail(p: ?*anyopaque, x: E.Payload) ?E.Result {
            return if (Ctx == void) f(x) else f(ctxOf(p), x);
        }
        fn waterfall(p: ?*anyopaque, x: E.Payload, n: Next(E)) E.Result {
            return if (Ctx == void) f(x, n) else f(ctxOf(p), x, n);
        }
    };
    return switch (E.mode) {
        .emit => S.emit,
        .serial => S.serial,
        .bail => S.bail,
        .waterfall => S.waterfall,
    };
}

const testing = std.testing;

const Tick = Event("test/tick", .{ .mode = .emit, .Payload = u32 });
const Save = Event("test/save", .{ .mode = .serial, .Payload = u32 });
const Key = Event("test/key", .{ .mode = .bail, .Payload = u8, .Result = []const u8 });
const Render = Event("test/render", .{ .mode = .waterfall, .Payload = u32, .Result = u32 });

test "事件：emit 按 order 再按注册顺序，删掉的不再调用" {
    var bus: Bus = .init(testing.allocator);
    defer bus.deinit();
    var log: std.ArrayList(u8) = .empty;
    defer log.deinit(testing.allocator);
    const L = struct {
        list: *std.ArrayList(u8),
        c: u8,
        fn on(l: *const @This(), _: u32) void {
            l.list.append(testing.allocator, l.c) catch {};
        }
    };
    const a: L = .{ .list = &log, .c = 'a' };
    const b: L = .{ .list = &log, .c = 'b' };
    const c: L = .{ .list = &log, .c = 'c' };
    _ = try bus.on(Tick, &a, L.on, .{});
    const id_b = try bus.on(Tick, &b, L.on, .{});
    _ = try bus.on(Tick, &c, L.on, .{ .order = -1 });
    bus.fire(Tick, 1);
    try testing.expectEqualStrings("cab", log.items);
    bus.off(id_b);
    bus.off(id_b);
    bus.fire(Tick, 1);
    try testing.expectEqualStrings("cabca", log.items);
    try testing.expectEqual(2, bus.listenerCount(Tick));
}

test "事件：serial 遇到错误中止，bail 取第一个结果，waterfall 可以包一层或短路" {
    var bus: Bus = .init(testing.allocator);
    defer bus.deinit();
    var calls: u32 = 0;
    const S = struct {
        fn ok(n: *u32, _: u32) anyerror!void {
            n.* += 1;
        }
        fn fail(n: *u32, _: u32) anyerror!void {
            n.* += 1;
            return error.Nope;
        }
        fn ignore(_: u8) ?[]const u8 {
            return null;
        }
        fn takeA(k: u8) ?[]const u8 {
            return if (k == 'a') "ui" else null;
        }
        fn takeAll(_: u8) ?[]const u8 {
            return "viewport";
        }
        fn double(x: u32, next: Next(Render)) u32 {
            return next.call(x) * 2;
        }
        fn shortIfZero(x: u32, next: Next(Render)) u32 {
            return if (x == 0) 100 else next.call(x + 1);
        }
        fn final(x: u32) u32 {
            return x;
        }
    };
    _ = try bus.on(Save, &calls, S.ok, .{});
    _ = try bus.on(Save, &calls, S.fail, .{});
    _ = try bus.on(Save, &calls, S.ok, .{});
    try testing.expectError(error.Nope, bus.fire(Save, 0));
    try testing.expectEqual(2, calls);

    try testing.expectEqual(null, bus.fire(Key, 'x'));
    _ = try bus.on(Key, {}, S.ignore, .{});
    _ = try bus.on(Key, {}, S.takeA, .{});
    _ = try bus.on(Key, {}, S.takeAll, .{});
    try testing.expectEqualStrings("ui", bus.fire(Key, 'a').?);
    try testing.expectEqualStrings("viewport", bus.fire(Key, 'b').?);

    try testing.expectEqual(5, bus.waterfall(Render, 5, S.final));
    _ = try bus.on(Render, {}, S.double, .{});
    _ = try bus.on(Render, {}, S.shortIfZero, .{});
    try testing.expectEqual(12, bus.waterfall(Render, 5, S.final)); // (5 + 1) * 2
    try testing.expectEqual(200, bus.waterfall(Render, 0, S.final)); // 短路得 100，外层再乘 2
}

test "事件：分发中删除和注册监听者是安全的" {
    var bus: Bus = .init(testing.allocator);
    defer bus.deinit();
    const Self = struct {
        bus: *Bus,
        other: ListenerId = undefined,
        hits: u32 = 0,
        added: u32 = 0,
        fn first(s: *@This(), _: u32) void {
            s.bus.off(s.other); // 删掉排在后面的
            _ = s.bus.on(Tick, s, second, .{}) catch {}; // 新加的这次不调用
            s.added += 1;
        }
        fn second(s: *@This(), _: u32) void {
            s.hits += 1;
        }
    };
    var s: Self = .{ .bus = &bus };
    _ = try bus.on(Tick, &s, Self.first, .{});
    s.other = try bus.on(Tick, &s, Self.second, .{});
    bus.fire(Tick, 0);
    try testing.expectEqual(0, s.hits);
    try testing.expectEqual(2, bus.listenerCount(Tick)); // first + 新加的 second
    s.other = .{ .key = Tick.key, .id = 0 };
    bus.fire(Tick, 0);
    try testing.expectEqual(1, s.hits);
}
