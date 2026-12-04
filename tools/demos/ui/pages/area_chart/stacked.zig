// 各渠道的销售额依次叠起：上沿是总额，每一层是一个渠道的贡献；点图例隐藏一个渠道，总额跟着变。
// 切到“占比”是 .stacked = .percent：叠满 100%，看线上的份额怎样逐月变大
const kit = @import("kit");
pub const source = @embedFile("stacked.zig");

const months = [_][]const u8{ "1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月" };
const online = [_]?f64{ 120, 135, 160, 178, 190, 230, 246, 260 };
const store = [_]?f64{ 80, 76, 90, 88, 95, 102, 98, 110 };
const partner = [_]?f64{ 40, 46, 52, 61, 70, 78, 85, 92 };

const State = struct { mode: kit.xy_chart.Stacked = .stacked };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var grp = g.toggleGroup("显示方式", .{ .required = true, .size = .sm });
        defer grp.end();
        _ = grp.option("金额", &s.mode, .stacked, .{});
        _ = grp.option("占比", &s.mode, .percent, .{});
    }
    _ = g.areaChart("各渠道销售额", &months, &.{
        .{ .label = "线上商城", .values = &online },
        .{ .label = "门店", .values = &store },
        .{ .label = "合作渠道", .values = &partner },
    }, .{ .stacked = s.mode, .unit = "万元", .curve = .linear });
}
