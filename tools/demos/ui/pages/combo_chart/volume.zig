// 采购量与单价：两个供应商的采购量叠成一根柱子（件，左轴），加权单价是平滑的线（元，右轴）；
// 点图例隐藏一个供应商，柱子与左轴跟着变，右轴不动
const kit = @import("kit");
pub const source = @embedFile("volume.zig");

const quarters = [_][]const u8{ "2025 Q1", "2025 Q2", "2025 Q3", "2025 Q4", "2026 Q1", "2026 Q2" };
const huachen = [_]?f64{ 9_800, 10_400, 8_600, 6_200, 4_800, 3_900 };
const hengyuan = [_]?f64{ 0, 0, 2_400, 5_100, 7_300, 8_800 };
const price = [_]?f64{ 128.6, 127.1, 123.9, 120.4, 118.2, 116.8 };

pub fn demo(g: *kit.Gui) void {
    _ = g.comboChart("支架采购量与单价", &quarters, &.{
        .{ .label = "华辰精密", .values = &huachen },
        .{ .label = "恒远五金", .values = &hengyuan },
        .{ .label = "加权单价", .values = &price, .kind = .line, .axis = .secondary, .color = .danger },
    }, .{
        .stacked = .stacked,
        .unit = "件",
        .secondary_unit = "元",
        .secondary_format = .{ .decimals = 1, .min_decimals = 1 },
        .curve = .monotone,
        .dots = .hollow,
    });
}
