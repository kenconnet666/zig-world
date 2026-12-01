// 订单进度：每项一个图标节点，运输中的那项着色；正在派送是进行中的最后一项
const kit = @import("kit");
pub const source = @embedFile("order.zig");

const L = kit.lucide;

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{});
    defer card.end();
    var tl = g.timeline("订单进度", .{ .pending = "正在派送，预计今天 18:00 前送达" });
    defer tl.end();
    tl.add("已下单", .{ .time = "10-18 09:12", .icon = &L.circle_check });
    tl.add("已付款", .{ .time = "10-18 09:13", .icon = &L.credit_card, .description = "微信支付 ¥1,280.00" });
    tl.add("已出库", .{ .time = "10-18 15:40", .icon = &L.package });
    tl.add("运输中", .{ .time = "10-19 06:20", .icon = &L.truck, .tone = .accent, .description = "快件已到达【上海徐汇营业部】" });
}
