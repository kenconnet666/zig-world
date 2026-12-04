const kit = @import("kit");
pub const source = @embedFile("gaps.zig");

// 6 月设备检修，没有数据：线在这里断开
const months = [_][]const u8{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月" };
const yield = [_]?f64{ 0.962, 0.958, 0.971, 0.968, 0.975, null, 0.981, 0.979 };

pub fn demo(g: *kit.Gui) void {
    _ = g.lineChart("月度良品率", &months, &.{.{ .label = "良品率", .values = &yield }}, .{
        .format = .{ .percent = true, .decimals = 1 },
        .value_min = 0.9,
        .value_max = 1,
        .dots = .filled,
    });
}
