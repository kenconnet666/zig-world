//! 热重载测试插件 A：计数是 u32，名字的默认值是插件里的字符串常量（换库时要从旧库里复制出来）
const std = @import("std");
const hot = @import("core").hot;
const shared = @import("hot_test_shared");

pub const State = struct {
    count: u32 = 0,
    name: []const u8 = "alpha",
    list: std.ArrayList(u8) = .empty,
};

fn update(s: *State, c: *shared.Ctx) void {
    s.count += 1;
    s.list.append(c.gpa, 'a') catch {};
    c.count = s.count;
    c.list_len = s.list.items.len;
    c.setName(s.name);
    c.version = 'A';
}

fn deinit(s: *State, c: *shared.Ctx) void {
    s.list.deinit(c.gpa);
}

comptime {
    hot.exportPlugin(State, shared.Ctx, update, deinit);
}
