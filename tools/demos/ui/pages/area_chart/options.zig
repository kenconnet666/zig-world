// 格式与坐标：数值格式（百分比）、数值轴的范围；图例、网格线、提示框、加载中、没有数据的开关；
// hidden 是调用方存的位掩码，点图例时写回
const kit = @import("kit");
pub const source = @embedFile("options.zig");

const weeks = [_][]const u8{ "08/03", "08/10", "08/17", "08/24", "08/31", "09/07", "09/14" };
const trial = [_]?f64{ 0.048, 0.051, 0.055, 0.058, 0.054, 0.061, 0.066 };
const paid = [_]?f64{ 0.021, 0.024, 0.022, 0.028, 0.031, 0.029, 0.034 };
const labels = [_][]const u8{ "试用转化", "付费转化" };

const State = struct { legend: bool = true, grid: bool = true, tooltip: bool = true, loading: bool = false, empty: bool = false, hidden: u64 = 0 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on } });
        defer row.end();
        _ = g.switch_("图例", &s.legend, .{});
        _ = g.switch_("网格线", &s.grid, .{});
        _ = g.switch_("提示框", &s.tooltip, .{});
        _ = g.switch_("加载中", &s.loading, .{});
        _ = g.switch_("没有数据", &s.empty, .{});
    }
    _ = g.areaChart("每周转化率", if (s.empty) &.{} else &weeks, &.{
        .{ .label = labels[0], .values = &trial },
        .{ .label = labels[1], .values = &paid },
    }, .{
        .format = .{ .percent = true, .decimals = 1 },
        .value_min = 0,
        .value_max = 0.08,
        .legend = s.legend,
        .grid = s.grid,
        .tooltip = s.tooltip,
        .loading = s.loading,
        .hidden = &s.hidden,
        .empty_text = "这段时间还没有数据",
        .height_px = 240,
    });
    const names = switch (s.hidden & 3) {
        0 => "无",
        1 => labels[0],
        2 => labels[1],
        else => "试用转化、付费转化",
    };
    _ = g.text(g.fmt("隐藏的系列：{s}（点图例切换）", .{names}), .{ .tone = .muted, .size = .sm });
}
