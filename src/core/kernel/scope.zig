//! 作用域：登记"怎么撤销"的副作用，关闭时按注册的相反顺序撤销（docs/design/lifecycle.md，借 Cordis 的 effect）。
//! 插件激活期间做的每一项注册（提供服务、挂事件、开子作用域……）都在它的作用域里登记一个撤销函数，
//! 卸载、失败回滚、重启都只是"关作用域"。撤销函数不能失败（出错只记日志）。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Scope = struct {
    gpa: Allocator,
    name: []const u8,
    parent: ?*Scope = null,
    effects: std.ArrayList(Effect) = .empty,

    pub const Effect = struct {
        /// 说明（打印副作用树时用）；要活得比作用域久，一般是字符串字面量
        label: []const u8,
        ctx: ?*anyopaque,
        /// 随副作用存的小参数（比如事件监听者的编号），省得为它单独分配
        arg: [2]u64 = .{ 0, 0 },
        run: *const fn (?*anyopaque, [2]u64) void,
        /// 这一项是子作用域时指向它（打印时展开）
        child: ?*Scope = null,
    };

    pub fn init(gpa: Allocator, name: []const u8) Scope {
        return .{ .gpa = gpa, .name = name };
    }

    /// 根作用域用：关闭并释放列表。子作用域用 `dispose`。
    pub fn deinit(s: *Scope) void {
        s.close();
        s.effects.deinit(s.gpa);
    }

    /// 登记一个副作用的撤销函数。`ctx` 是任意指针（或 `{}`），`func` 是 `fn (@TypeOf(ctx)) void`（ctx 为 `{}` 时是 `fn () void`）。
    pub fn effect(s: *Scope, label: []const u8, ctx: anytype, comptime func: anytype) Allocator.Error!void {
        const P = @TypeOf(ctx);
        const Thunk = struct {
            fn run(p: ?*anyopaque, _: [2]u64) void {
                if (P == void) func() else func(@as(P, @ptrCast(@alignCast(p.?)))); // 安全：p 就是下面存进去的 ctx
            }
        };
        try s.effects.append(s.gpa, .{ .label = label, .ctx = if (P == void) null else @ptrCast(@constCast(ctx)), .run = Thunk.run });
    }

    /// 同 `effect`，另带两个 u64 的参数：`func` 是 `fn (@TypeOf(ctx), [2]u64) void`。
    pub fn effectArg(s: *Scope, label: []const u8, ctx: anytype, arg: [2]u64, comptime func: anytype) Allocator.Error!void {
        const P = @TypeOf(ctx);
        const Thunk = struct {
            fn run(p: ?*anyopaque, a: [2]u64) void {
                func(@as(P, @ptrCast(@alignCast(p.?))), a); // 安全：p 就是下面存进去的 ctx
            }
        };
        try s.effects.append(s.gpa, .{ .label = label, .ctx = @ptrCast(@constCast(ctx)), .arg = arg, .run = Thunk.run });
    }

    /// 开一个子作用域：父作用域关闭时它也关闭并释放；也可以提前 `dispose`。
    pub fn child(s: *Scope, name: []const u8) Allocator.Error!*Scope {
        const c = try s.gpa.create(Scope);
        c.* = .{ .gpa = s.gpa, .name = name, .parent = s };
        errdefer s.gpa.destroy(c);
        try s.effects.append(s.gpa, .{ .label = name, .ctx = c, .run = closeAndFree, .child = c });
        return c;
    }

    fn closeAndFree(p: ?*anyopaque, _: [2]u64) void {
        const c: *Scope = @ptrCast(@alignCast(p.?)); // 安全：child() 存进去的就是 *Scope
        c.deinit();
        c.gpa.destroy(c);
    }

    /// 提前关闭并释放子作用域（从父作用域的列表里拿掉，之后 c 不能再用）。
    pub fn dispose(c: *Scope) void {
        const parent = c.parent orelse return c.deinit();
        for (parent.effects.items, 0..) |e, i| if (e.child == c) {
            _ = parent.effects.orderedRemove(i);
            break;
        };
        closeAndFree(c, .{ 0, 0 });
    }

    /// 按注册的相反顺序撤销全部副作用；之后作用域还能接着用（重启时）。
    /// 一项一项弹出再执行，撤销函数里关别的作用域也安全。
    pub fn close(s: *Scope) void {
        while (s.effects.pop()) |e| e.run(e.ctx, e.arg);
    }

    pub fn count(s: *const Scope) usize {
        return s.effects.items.len;
    }

    /// 打印副作用树（像 Cordis 的 getEffects）。
    pub fn dump(s: *const Scope, w: *std.Io.Writer, depth: usize) std.Io.Writer.Error!void {
        try w.splatByteAll(' ', depth * 2);
        try w.print("{s} ({d})\n", .{ s.name, s.effects.items.len });
        for (s.effects.items) |e| {
            if (e.child) |c| {
                try c.dump(w, depth + 1);
            } else {
                try w.splatByteAll(' ', depth * 2 + 2);
                try w.print("- {s}\n", .{e.label});
            }
        }
    }
};

const testing = std.testing;

test "作用域：按注册的相反顺序撤销，子作用域随父作用域关闭" {
    var log: std.ArrayList(u8) = .empty;
    defer log.deinit(testing.allocator);
    const Rec = struct {
        list: *std.ArrayList(u8),
        c: u8,
        fn undo(r: *const @This()) void {
            r.list.append(testing.allocator, r.c) catch {};
        }
    };
    var root: Scope = .init(testing.allocator, "root");
    const a: Rec = .{ .list = &log, .c = 'a' };
    const b: Rec = .{ .list = &log, .c = 'b' };
    const c: Rec = .{ .list = &log, .c = 'c' };
    const d: Rec = .{ .list = &log, .c = 'd' };
    try root.effect("a", &a, Rec.undo);
    const sub = try root.child("sub");
    try sub.effect("b", &b, Rec.undo);
    try sub.effect("c", &c, Rec.undo);
    try root.effect("d", &d, Rec.undo);

    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try root.dump(&w, 0);
    try testing.expectEqualStrings("root (3)\n  - a\n  sub (2)\n    - b\n    - c\n  - d\n", w.buffered());

    root.deinit();
    try testing.expectEqualStrings("dcba", log.items);
}

test "作用域：子作用域可以提前释放，父作用域不再重复关闭" {
    var n: u32 = 0;
    const Inc = struct {
        fn run(p: *u32) void {
            p.* += 1;
        }
    };
    var root: Scope = .init(testing.allocator, "root");
    defer root.deinit();
    const sub = try root.child("sub");
    try sub.effect("inc", &n, Inc.run);
    sub.dispose();
    try testing.expectEqual(1, n);
    try testing.expectEqual(0, root.count());
    root.close();
    try testing.expectEqual(1, n);
}
