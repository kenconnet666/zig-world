// 订单状态：标签里放计数徽标（tabScope）；方向键在标签之间移动，焦点到哪个就切到哪个
const kit = @import("kit");
pub const source = @embedFile("orders.zig");

const Status = enum { all, unpaid, shipped, done, refund };
const Order = struct { id: []const u8, customer: []const u8, amount: []const u8, status: Status };
const orders = [_]Order{
    .{ .id = "#10234", .customer = "林小满", .amount = "¥1,280.00", .status = .shipped },
    .{ .id = "#10233", .customer = "周一航", .amount = "¥329.00", .status = .unpaid },
    .{ .id = "#10232", .customer = "陈默", .amount = "¥4,299.00", .status = .shipped },
    .{ .id = "#10231", .customer = "许悠", .amount = "¥659.00", .status = .unpaid },
    .{ .id = "#10230", .customer = "王晴", .amount = "¥88.00", .status = .done },
};
const labels = [_]struct { Status, []const u8 }{ .{ .all, "全部" }, .{ .unpaid, "待付款" }, .{ .shipped, "已发货" }, .{ .done, "已完成" }, .{ .refund, "退款" } };

fn count(s: Status) usize {
    var n: usize = 0;
    for (orders) |o| n += @intFromBool(s == .all or o.status == s);
    return n;
}

pub fn demo(g: *kit.Gui) void {
    const tab = g.state(Status, g.core.scopeId(0), .all);
    var t = g.tabs(Status, tab, .{ .label = "订单状态" });
    defer t.end();
    for (labels) |l| {
        const s = t.tabScope(l[1], l[0], .{}) orelse continue;
        defer s.end();
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
        defer row.end();
        _ = g.text(l[1], .{});
        _ = g.badge(g.core.fmt("{d}", .{count(l[0])}), .{ .radius = .full, .tone = if (tab.* == l[0]) .accent else .neutral });
    }
    for (labels) |l| if (t.panel(l[0])) |p| {
        defer p.end();
        if (count(l[0]) == 0) {
            _ = g.text(g.core.fmt("没有{s}的订单", .{l[1]}), .{ .tone = .muted });
        } else for (orders) |o| if (l[0] == .all or o.status == l[0]) {
            const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .padding = .{ .y = .sm } }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } } });
            defer row.end();
            const c = g.flex(.{ .layout = .{ .direction = .column } });
            _ = g.text(o.customer, .{});
            _ = g.text(o.id, .{ .size = .sm, .tone = .muted });
            c.end();
            _ = g.strong(o.amount, .{});
        };
    };
    _ = g.text("方向键在标签之间移动，焦点到哪个就切到哪个", .{ .size = .sm, .tone = .muted });
}
