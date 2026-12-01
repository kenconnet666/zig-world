// 状态写在一处：表格、筛选、详情里都是同一个名字与颜色
const kit = @import("kit");
pub const source = @embedFile("in_context.zig");

const Order = enum { pending, packing, shipped, refunded, cancelled };
const statuses: kit.badge.StatusMap(Order) = .init(.{
    .pending = .{ .label = "待付款", .tone = .warning },
    .packing = .{ .label = "备货中", .tone = .info },
    .shipped = .{ .label = "已发货", .tone = .success },
    .refunded = .{ .label = "已退款", .tone = .danger },
    .cancelled = .{ .label = "已取消", .tone = .neutral },
});
const orders = [_]struct { []const u8, []const u8, []const u8, Order }{
    .{ "#10234", "林小满", "¥1,280.00", .shipped },
    .{ "#10233", "周一航", "¥459.00", .packing },
    .{ "#10232", "陈默", "¥2,099.00", .pending },
    .{ "#10231", "吴悠", "¥89.00", .refunded },
    .{ "#10230", "赵晴", "¥320.00", .cancelled },
};

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{ .padding = .none });
    defer card.end();
    const tb = g.table(.{ .columns = 4, .variant = .ghost });
    defer tb.end();
    g.tableHeaderCell("订单", .{});
    g.tableHeaderCell("客户", .{});
    g.tableHeaderCell("金额", .{ .layout = .{ .justify = .end } });
    g.tableHeaderCell("状态", .{});
    for (orders, 0..) |o, i| {
        _ = g.core.key(@as(u64, i));
        {
            const c = g.tableCell(.{});
            defer c.end();
            _ = g.strong(o[0], .{});
        }
        {
            const c = g.tableCell(.{});
            defer c.end();
            _ = g.text(o[1], .{});
        }
        {
            const c = g.tableCell(.{ .layout = .{ .justify = .end } });
            defer c.end();
            _ = g.text(o[2], .{ .tone = .muted });
        }
        const c = g.tableCell(.{});
        defer c.end();
        _ = g.statusBadge(statuses, o[3], .{ .radius = .full });
    }
}
