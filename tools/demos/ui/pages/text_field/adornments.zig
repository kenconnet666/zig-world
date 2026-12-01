// 框里的图标、前后缀、清空按钮；出错的样子；自己的输入组件用 characterCount 显示字数
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("adornments.zig");

const State = struct {
    keyword: std.ArrayList(u8) = .empty,
    home: std.ArrayList(u8) = .empty,
    user: std.ArrayList(u8) = .empty,
    bio: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.keyword.deinit(gpa);
        s.home.deinit(gpa);
        s.user.deinit(gpa);
        s.bio.deinit(gpa);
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
        s.bio.appendSlice(gpa, "喜欢做小而美的工具，周末在山里跑步。") catch {};
    }
    const grid = g.grid(.{ .layout = .{ .min_item = .item_lg, .gap = .lg } });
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
    const f = g.field("简介", .{ .description = "自己的输入组件（富文本、代码编辑器）用 characterCount 显示字数" });
    defer f.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    _ = g.textarea("简介", &s.bio, .{ .rows = 3 });
    g.characterCount(std.unicode.utf8CountCodepoints(s.bio.items) catch 0, 30, .{});
}
