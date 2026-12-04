// 标注与区间：单价走势上标出“换供应商”这类事件（竖线）、圈出最低点与异常值（圈出某个系列的值），
// 试运行期是类目轴上的一段，目标单价区间是数值轴上的一段
const kit = @import("kit");
pub const source = @embedFile("annotations.zig");

const months = [_][]const u8{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月" };
const price = [_]?f64{ 128.6, 127.9, 126.2, 121.4, 119.35, 118.9, 124.6, 117.5, 116.8, 116.8, 115.2, 114.9 };
const market = [_]?f64{ 131, 130.5, 129.8, 129.2, 128.4, 128.9, 129.6, 128.1, 127.6, 127.2, 126.9, 126.5 };

pub fn demo(g: *kit.Gui) void {
    _ = g.lineChart("支架单价走势", &months, &.{
        .{ .label = "采购单价", .values = &price },
        .{ .label = "市场均价", .values = &market, .color = .text_muted },
    }, .{
        .unit = "元",
        .dots = .hollow,
        .height_px = 280,
        .value_min = 105,
        .value_max = 135,
        .annotations = &.{
            .{ .at = 3, .label = "换 6063-T5" },
            .{ .at = 7, .label = "新供应商切换" },
            .{ .at = 6, .series = 0, .label = "模具维修，临时外协", .color = .danger },
            .{ .at = 11, .series = 0, .label = "年内最低 114.9" },
        },
        .bands = &.{
            .{ .from = 4, .to = 5, .label = "试运行期", .color = .info },
            .{ .axis = .value, .from = 110, .to = 116, .label = "目标区间", .color = .success },
        },
    });
}
