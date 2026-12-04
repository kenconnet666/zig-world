const kit = @import("kit");
pub const source = @embedFile("basic.zig");

const months = [_][]const u8{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月" };
const planned = [_]?f64{ 120, 120, 170, 190, 200, 160, 200, 195, 230, 250, 300, 330 };
const actual = [_]?f64{ 40, 70, 150, 205, 180, 150, 185, 150, 190, 205, 270, 360 };

pub fn demo(g: *kit.Gui) void {
    _ = g.lineChart("月度销售趋势", &months, &.{
        .{ .label = "预期销售", .values = &planned },
        .{ .label = "实际销售", .values = &actual },
    }, .{ .unit = "万元", .dots = .hollow });
}
