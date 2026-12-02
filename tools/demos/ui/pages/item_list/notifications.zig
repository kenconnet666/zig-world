// 通知列表：整条是链接，点哪里都打开；结束边的“标为已读”是独立的按钮，叠在上面照常可点
const kit = @import("kit");
pub const source = @embedFile("notifications.zig");

const Notice = struct { title: []const u8, from: []const u8, time: []const u8 };
const notices = [_]Notice{
    .{ .title = "新的待办：资料审核", .from = "PO-2026-0187 · 办公椅供应商切换", .time = "09:42" },
    .{ .title = "被退回：方案设计", .from = "验收报告缺少试验报告", .time = "08:10" },
    .{ .title = "已通过：财务复核", .from = "PO-2026-0233 · 显示器支架", .time = "昨天" },
};

const State = struct { read: [notices.len]bool = .{ false, false, true }, opened: ?usize = null };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var c = g.card(.{ .padding = .xs });
    defer c.end();
    var list = g.itemList("通知", .{ .divided = true, .inset = .sm });
    defer list.end();
    for (notices, 0..) |n, i| {
        _ = g.core.key(i);
        var it = list.item(n.title, .{ .@"align" = .start, .action = .link, .description = n.from });
        if (it.start()) |st| {
            defer st.end();
            g.statusDot(.{ .tone = if (s.read[i]) .neutral else .accent, .label = if (s.read[i]) null else "未读" });
        }
        if (it.trailing()) |e| {
            defer e.end();
            _ = g.small(n.time, .{ .tone = .muted });
            if (!s.read[i] and kit.button.iconButton(g, g.core.fmt("把“{s}”标为已读", .{n.title}), &kit.lucide.check, .{ .size = .sm, .variant = .ghost }).clicked) s.read[i] = true;
        }
        if (it.end().clicked) s.opened = i;
    }
}
