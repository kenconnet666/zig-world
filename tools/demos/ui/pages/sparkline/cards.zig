// 指标卡里的迷你图：Stat 的补充内容占满数值下面的一行；折线看走势、面积看总量的起伏、柱看每月的多少。
// 读屏念成一句话（几个值、从哪到哪、最低最高），label 写在前面
const kit = @import("kit");
pub const source = @embedFile("cards.zig");

const savings = [_]?f64{ 40, 70, 150, 205, 180, 150, 185, 150, 190, 205, 270, 360 };
const visits = [_]?f64{ 820, 932, 901, 934, 1290, 1330, 1320, 1180, 1420, 1510, 1490, 1680 };
const overdue = [_]?f64{ 6, 4, 7, 3, 2, 5, 1, 0, 2, 1, 3, 1 };

pub fn demo(g: *kit.Gui) void {
    const gr = g.grid(.{ .layout = .{ .min_item = .item_md, .gap = .md, .balanced = .on } });
    defer gr.end();
    {
        var card = g.card(.{});
        defer card.end();
        var s = g.stat("实际销售", .{ .value = 360, .unit = "万元", .change = 0.333, .change_label = "较上月" });
        defer s.end();
        s.body();
        g.sparkline(&savings, .{ .label = "近 12 个月实际销售", .format = .{ .unit = "万元" } });
    }
    {
        var card = g.card(.{});
        defer card.end();
        var s = g.stat("门户访问", .{ .value = 1680, .unit = "次", .change = 0.127, .change_label = "较上月" });
        defer s.end();
        s.body();
        g.sparkline(&visits, .{ .kind = .area, .tone = .info, .label = "近 12 个月门户访问" });
    }
    {
        var card = g.card(.{});
        defer card.end();
        var s = g.stat("超时任务", .{ .value = 1, .unit = "项", .tone = .danger, .change = -0.667, .invert_change = true });
        defer s.end();
        s.body();
        g.sparkline(&overdue, .{ .kind = .bar, .tone = .danger, .label = "近 12 个月超时任务" });
    }
}
