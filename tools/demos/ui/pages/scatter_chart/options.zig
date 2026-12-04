// 数值轴的范围与单位、高度；图例、网格线、提示框、加载与空状态；hidden 是调用方存的位掩码
// 每次会话只属于一个系列：另一个留空，那个系列上就不画点
const kit = @import("kit");
pub const source = @embedFile("options.zig");

const names = [_][]const u8{ "会话 A1", "会话 A2", "会话 A3", "会话 A4", "会话 A5", "会话 A6", "会话 A7", "会话 A8" };
const minutes = [_]?f64{ 3, 8, 12, 5, 15, 21, 2, 10 };
const fresh = [_]?f64{ 4, 9, 11, null, null, null, 2, null };
const returning = [_]?f64{ null, null, null, 7, 18, 22, null, 14 };
const labels = [_][]const u8{ "新访客", "回访" };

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
    _ = g.scatterChart("访问时长与浏览页数", &.{
        .{ .label = labels[0], .values = &fresh },
        .{ .label = labels[1], .values = &returning },
    }, .{ .names = if (s.empty) &.{} else &names, .xs = &minutes, .x_label = "停留（分钟）" }, .{
        .unit = "页",
        .value_min = 0,
        .value_max = 25,
        .legend = s.legend,
        .grid = s.grid,
        .tooltip = s.tooltip,
        .loading = s.loading,
        .hidden = &s.hidden,
        .height_px = 260,
    });
    const names_hidden = switch (s.hidden & 3) {
        0 => "无",
        1 => labels[0],
        2 => labels[1],
        else => "新访客、回访",
    };
    _ = g.text(g.fmt("隐藏的系列：{s}", .{names_hidden}), .{ .tone = .muted, .size = .sm });
}
