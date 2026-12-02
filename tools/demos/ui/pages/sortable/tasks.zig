// 待办排序：拖动把手或用键盘改变顺序，直接重排数组；锁定时把手不可用
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("tasks.zig");

const Task = struct { id: []const u8, title: []const u8, tone: kit.badge.Tone, priority: []const u8 };
const Tasks = struct {
    pub fn key(t: *const Task) []const u8 {
        return t.id;
    }
    pub fn label(t: *const Task) []const u8 {
        return t.title;
    }
};

const State = struct {
    tasks: [5]Task = .{
        .{ .id = "review", .title = "评审首页改版设计稿", .tone = .danger, .priority = "紧急" },
        .{ .id = "invoice", .title = "处理 9 月发票报销", .tone = .warning, .priority = "重要" },
        .{ .id = "interview", .title = "面试前端候选人", .tone = .warning, .priority = "重要" },
        .{ .id = "docs", .title = "补充接口文档", .tone = .info, .priority = "一般" },
        .{ .id = "weekly", .title = "写周报", .tone = .info, .priority = "一般" },
    },
    locked: bool = false,
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    _ = g.switch_("锁定顺序", &s.locked, .{});
    {
        var list = g.sortable(Task, Tasks, "今日待办", &s.tasks, .{ .disabled = s.locked });
        defer list.end();
        while (list.next()) |row| {
            defer row.end();
            const line = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .sm } });
            defer line.end();
            _ = g.text(row.item.title, .{});
            _ = g.badge(row.item.priority, .{ .tone = row.item.tone, .variant = .soft });
        }
    }
    var ids: [5][]const u8 = undefined;
    for (s.tasks, 0..) |t, i| ids[i] = t.id;
    _ = g.small(g.fmt("顺序：{s}", .{std.mem.join(g.core.arena(), " → ", &ids) catch ""}), .{ .tone = .muted });
}
