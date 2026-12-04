// 月度销售：计划与实际是柱（万元，左轴），完成率是线（百分比，右侧的第二数值轴），两条轴的刻度落在同一组网格线上；
// 月均目标线在主轴上；8 月换了供应商（事件竖线）
const kit = @import("kit");
pub const source = @embedFile("savings.zig");

const months = [_][]const u8{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月" };
const planned = [_]?f64{ 120, 120, 150, 160, 180, 180, 200, 210, 220 };
const actual = [_]?f64{ 86, 98, 141, 172, 165, 193, 176, 236, 241 };
const rate = [_]?f64{ 0.72, 0.82, 0.94, 1.08, 0.92, 1.07, 0.88, 1.12, 1.1 };

pub fn demo(g: *kit.Gui) void {
    _ = g.comboChart("月度销售与完成率", &months, &.{
        .{ .label = "计划销售", .values = &planned, .color = .chart3 },
        .{ .label = "实际销售", .values = &actual },
        .{ .label = "完成率", .values = &rate, .kind = .line, .axis = .secondary, .color = .warning },
    }, .{
        .unit = "万元",
        .secondary_format = .{ .percent = true, .decimals = 0 },
        .height_px = 300,
        .targets = &.{.{ .value = 200, .label = "月均目标", .color = .success }},
        .annotations = &.{.{ .at = 7, .label = "新供应商切换" }},
    });
}
