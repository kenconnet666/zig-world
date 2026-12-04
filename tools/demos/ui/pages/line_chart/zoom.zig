// 三年的月度数据：zoom 在下面放一条区间滑块，拖两端（或聚焦后用方向键）只看其中一段，“显示全部”恢复；
// 区间由调用方存着（zoom_range），下面写出正在看哪一段；exportable 在右上角放导出菜单：绘图区存成 PNG，数据存成 CSV（文件名用图表的名称）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("zoom.zig");

const n = 36;

/// 按月份算出一组有季节起伏、逐年增长的数据（同对面的公式）
const data = blk: {
    @setEvalBranchQuota(20_000);
    var months: [n][]const u8 = undefined;
    var orders: [n]?f64 = undefined;
    var returns: [n]?f64 = undefined;
    for (0..n) |i| {
        const year = 2024 + i / 12;
        const month = i % 12 + 1;
        months[i] = std.fmt.comptimePrint("{d}-{d:0>2}", .{ year, month });
        const season = @sin(@as(f64, @floatFromInt(month)) / 12 * std.math.pi * 2) * 18;
        orders[i] = @round(120 + @as(f64, @floatFromInt(i)) * 3.2 + season);
        returns[i] = @round(14 + @cos(@as(f64, @floatFromInt(i)) / 3) * 4 + @as(f64, @floatFromInt(i)) * 0.2);
    }
    const m = months;
    const o = orders;
    const r = returns;
    break :blk struct { months: [n][]const u8, orders: [n]?f64, returns: [n]?f64 }{ .months = m, .orders = o, .returns = r };
};

const State = struct { range: ?[2]u32 = .{ 24, 35 } };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.lineChart("月度订单与退货", &data.months, &.{
        .{ .label = "订单", .values = &data.orders },
        .{ .label = "退货", .values = &data.returns, .color = .danger },
    }, .{ .unit = "单", .zoom = true, .zoom_range = &s.range, .exportable = true });
    const shown = if (s.range) |r| g.core.fmt("显示：{s} 到 {s}", .{ data.months[r[0]], data.months[r[1]] }) else "显示：全部 36 个月";
    _ = g.text(shown, .{ .tone = .muted, .size = .sm });
}
