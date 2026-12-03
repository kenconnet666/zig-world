const kit = @import("kit");
pub const source = @embedFile("colors.zig");

const months = [_][]const u8{ "7月", "8月", "9月", "10月" };
const income = [_]?f64{ 82, 95, 88, 104 };
const expense = [_]?f64{ 64, 71, 93, 76 };

pub fn demo(g: *kit.Gui) void {
    _ = g.barChart("月度收支", &months, &.{
        .{ .label = "收入", .values = &income, .color = .chart7 },
        .{ .label = "支出", .values = &expense, .color = .danger },
    }, .{ .unit = "万元" });
}
