// 框里的图标、前后缀、清空按钮；出错的样子
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("adornments.zig");

const State = struct {
    keyword: std.ArrayList(u8) = .empty,
    home: std.ArrayList(u8) = .empty,
    user: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.keyword.deinit(gpa);
        s.home.deinit(gpa);
        s.user.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const s = g.state(State, g.core.scopeId(0), .{});
    const gpa = g.core.gpa;
    if (s.keyword.items.len == 0 and s.home.items.len == 0) {
        s.keyword.appendSlice(gpa, "设计规范") catch {};
        s.home.appendSlice(gpa, "github.com/linxiaoman") catch {};
        s.user.appendSlice(gpa, "xiaoman") catch {};
    }
    const grid = g.grid(.{ .layout = .{ .min_item = .item_md, .gap = .lg } });
    defer grid.end();
    {
        const f = g.field("搜索", .{});
        defer f.end();
        _ = g.textField("搜索", &s.keyword, .{ .icon = &L.search, .clearable = true, .radius = .full });
    }
    {
        const f = g.field("个人主页", .{ .description = "prefix 是不算在值里的固定文字，icon_end 在框尾" });
        defer f.end();
        _ = g.textField("个人主页", &s.home, .{ .prefix = "https://", .icon_end = &L.link_2 });
    }
    {
        const f = g.field("用户名", .{ .err = "用户名已被占用，换一个试试" });
        defer f.end();
        _ = g.textField("用户名", &s.user, .{ .icon = &L.at_sign });
    }
}
