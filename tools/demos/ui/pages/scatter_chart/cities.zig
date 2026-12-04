// 城市的人均 GDP 与平均通勤时间：每座城市一个点，横纵轴都是数值；悬停看城市名与两个值
const kit = @import("kit");
pub const source = @embedFile("cities.zig");

const names = [_][]const u8{ "北京", "上海", "深圳", "广州", "杭州", "南京", "成都", "武汉", "西安", "重庆", "苏州", "长沙" };
const gdp = [_]?f64{ 20.0, 19.0, 18.3, 15.4, 15.3, 17.4, 10.4, 14.0, 9.2, 9.4, 18.6, 13.2 };
const commute = [_]?f64{ 47, 45, 37, 40, 36, 35, 38, 39, 37, 40, 30, 33 };

pub fn demo(g: *kit.Gui) void {
    _ = g.scatterChart("人均 GDP 与通勤时间", &.{.{ .label = "平均通勤（分钟）", .values = &commute }}, .{
        .names = &names,
        .xs = &gdp,
        .x_label = "人均 GDP（万元）",
        .x_format = .{ .decimals = 1 },
    }, .{});
}
