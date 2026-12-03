// 待办列表：每条结束边一个时限标记，超时、快到期的一眼看出来；完成的按完成那天显示按时或超时
const kit = @import("kit");
pub const source = @embedFile("todos.zig");

const today = "2026-10-21";
const todos = [_]struct { code: []const u8, name: []const u8, owner: []const u8, due: []const u8, done: ?[]const u8 = null }{
    .{ .code = "PO-2026-0233", .name = "财务复核", .owner = "韩笑", .due = "2026-10-16" },
    .{ .code = "PO-2026-0187", .name = "资料审核：办公椅供应商切换", .owner = "林小满", .due = today },
    .{ .code = "PO-2026-0214", .name = "方案评审：门店陈列方案", .owner = "周宁", .due = "2026-10-22" },
    .{ .code = "PO-2026-0179", .name = "费用核算：包装纸箱第二供应商", .owner = "陆川", .due = "2026-10-30" },
    .{ .code = "PO-2026-0308", .name = "试点实施：线束卡箍合并规格", .owner = "方圆", .due = "2026-10-19", .done = "2026-10-19" },
};

pub fn demo(g: *kit.Gui) void {
    var c = g.card(.{ .padding = .none });
    defer c.end();
    var list = g.itemList("待办", .{ .divided = true, .inset = .md });
    defer list.end();
    for (todos, 0..) |t, i| {
        _ = g.core.key(i);
        var it = list.item(t.name, .{ .title_link = true, .description = g.core.fmt("{s} · 主办 {s}", .{ t.code, t.owner }) });
        if (it.start()) |s| {
            defer s.end();
            _ = g.avatar(t.owner, .{ .size = .sm });
        }
        if (it.trailing()) |e| {
            defer e.end();
            _ = g.deadlineBadge(.{ .due = t.due, .done = t.done, .today = today }, .{});
        }
        _ = it.end();
    }
}
