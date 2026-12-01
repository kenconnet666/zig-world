// 订单卡片：页头是标题、状态和更多操作，正文是描述列表和实付金额，页脚是时间和两个操作
const kit = @import("kit");
pub const source = @embedFile("sections.zig");

pub fn demo(g: *kit.Gui) void {
    var c = g.card(.{});
    defer c.end();
    {
        const h = c.header(.{});
        defer h.end();
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .sm } });
        defer row.end();
        {
            const l = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
            defer l.end();
            _ = g.heading(3, "订单 #10234", .{ .size = .md });
            _ = g.badge("已发货", .{ .tone = .success, .radius = .full });
        }
        _ = g.iconButton("更多操作", &kit.lucide.ellipsis, .{});
    }
    {
        const b = c.body(.{});
        defer b.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
        defer col.end();
        {
            var d = g.descriptions(.{ .columns = 2 });
            defer d.end();
            d.text("收货人", "林小满 138****0021", .{});
            d.text("配送方式", "顺丰次日达", .{});
            d.text("收货地址", "上海市徐汇区漕溪北路 88 号 12 楼", .{ .span = 2 });
        }
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between } });
        defer row.end();
        _ = g.text("实付", .{ .tone = .muted });
        _ = g.text("¥1,280.00", .{ .size = .lg, .weight = .bold });
    }
    const f = c.footer(.{ .layout = .{ .justify = .between } });
    defer f.end();
    _ = g.small("下单于 10 月 18 日 14:32", .{ .tone = .muted });
    const btns = g.flex(.{ .layout = .{ .gap = .sm } });
    defer btns.end();
    _ = g.button("申请售后", .{ .size = .sm, .variant = .ghost });
    _ = g.button("查看物流", .{ .size = .sm, .icon = &kit.lucide.truck });
}
