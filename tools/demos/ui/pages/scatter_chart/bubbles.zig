// 商品的价格、评分与销量：sizes 给成销量，点的大小随销量变（气泡图）；两个系列是两个品类
const kit = @import("kit");
pub const source = @embedFile("bubbles.zig");

const names = [_][]const u8{ "入门耳机", "降噪耳机", "运动耳机", "旗舰耳机", "蓝牙音箱", "桌面音箱", "回音壁", "便携音箱" };
const price = [_]?f64{ 199, 899, 399, 1999, 299, 699, 1499, 149 };
const earphone = [_]?f64{ 4.2, 4.7, 4.4, 4.8, null, null, null, null };
const speaker = [_]?f64{ null, null, null, null, 4.1, 4.5, 4.3, 3.9 };
const sales = [_]f64{ 3200, 1800, 2400, 600, 2100, 900, 500, 2800 };

pub fn demo(g: *kit.Gui) void {
    _ = g.scatterChart("价格、评分与销量", &.{
        .{ .label = "耳机评分", .values = &earphone },
        .{ .label = "音箱评分", .values = &speaker },
    }, .{ .names = &names, .xs = &price, .x_label = "价格（元）", .sizes = &sales }, .{ .format = .{ .min_decimals = 1 } });
}
