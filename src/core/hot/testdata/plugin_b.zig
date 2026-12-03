//! 热重载测试插件 B：计数换成 u64、多一个字段、字段顺序变了（状态布局和 A 不一样，换库时按字段名搬）
const std = @import("std");
const hot = @import("core").hot;
const shared = @import("hot_test_shared");

pub const State = struct {
    list: std.ArrayList(u8) = .empty,
    extra: bool = true,
    name: []const u8 = "beta",
    count: u64 = 0,
};

fn update(s: *State, c: *shared.Ctx) void {
    s.count += 1;
    s.list.append(c.gpa, 'b') catch {};
    c.count = s.count;
    c.list_len = s.list.items.len;
    c.setName(s.name);
    c.version = 'B';
}

fn deinit(s: *State, c: *shared.Ctx) void {
    s.list.deinit(c.gpa);
}

comptime {
    hot.exportPlugin(State, shared.Ctx, update, deinit);
}
