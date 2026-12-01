// 订单信息：三栏、地址跨三栏；值可以是徽标、链接、带复制按钮的文字
const kit = @import("kit");
pub const source = @embedFile("basic.zig");

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{});
    defer card.end();
    var d = g.descriptions(.{ .title = "订单信息", .columns = 3 });
    defer d.end();
    {
        const v = d.item("订单号", .{});
        defer v.end();
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
        defer row.end();
        _ = g.text("A-10234", .{});
        _ = kit.copy_button.copyButtonNamed(g, "A-10234", "复制订单号", .{ .size = .xs });
    }
    {
        const v = d.item("状态", .{});
        defer v.end();
        _ = g.badge("已发货", .{ .tone = .success, .radius = .full });
    }
    d.text("下单时间", "2026-10-18 14:32", .{});
    d.text("收货人", "林小满", .{});
    d.text("电话", "138****0021", .{});
    {
        const v = d.item("物流", .{});
        defer v.end();
        _ = g.link("SF1234567890", .{});
    }
    d.text("收货地址", "上海市徐汇区漕溪北路 88 号 12 楼 1203 室", .{ .span = 3 });
}
