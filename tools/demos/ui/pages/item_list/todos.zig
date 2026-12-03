// 待办、通知这类界面列表：起始边色点（StatusDot），标题是链接，说明是编号与流程，结束边是时限
const kit = @import("kit");
pub const source = @embedFile("todos.zig");

const Todo = struct { node: []const u8, code: []const u8, due: []const u8, returned: bool };
const today = "2026-10-21";
const todos = [_]Todo{
    .{ .node = "资料审核", .code = "PO-2026-0187", .due = "2026-10-23", .returned = false },
    .{ .node = "方案设计", .code = "PO-2026-0214", .due = "2026-10-16", .returned = true },
    .{ .node = "财务复核", .code = "PO-2026-0233", .due = "2026-11-04", .returned = false },
};

pub fn demo(g: *kit.Gui) void {
    var c = g.card(.{ .variant = .outline, .padding = .sm, .title = "我的待办", .extra = true });
    defer c.end();
    {
        const x = c.extra();
        defer x.end();
        _ = g.link("打开收件箱", .{});
    }
    var list = g.itemList("我的待办", .{ .divided = true, .hoverable = true });
    defer list.end();
    for (todos, 0..) |t, i| {
        _ = g.core.key(i);
        var it = list.item(t.node, .{ .@"align" = .start, .title_link = true, .description = g.core.fmt("{s}{s}", .{ t.code, if (t.returned) " · 被退回" else "" }) });
        if (it.start()) |s| {
            defer s.end();
            g.statusDot(.{ .tone = if (t.returned) .warning else .accent });
        }
        if (it.trailing()) |e| {
            defer e.end();
            _ = g.deadlineBadge(.{ .due = t.due, .today = today }, .{});
        }
        _ = it.end();
    }
}
