// 柱子的圆角、数值格式与范围；网格线与提示框的开关
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("options.zig");

const months = [_][]const u8{ "4 月", "5 月", "6 月", "7 月", "8 月", "9 月" };
const target = [_]?f64{ 0.85, 0.85, 0.88, 0.88, 0.9, 0.9 };
const actual = [_]?f64{ 0.78, 0.83, 0.91, 0.86, 0.94, 0.89 };

const State = struct { radius: ui.Radius = .sm, grid: bool = true, tooltip: bool = true };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .lg, .wrap = .on } });
        defer row.end();
        {
            var grp = g.toggleGroup("圆角", .{ .required = true, .size = .sm });
            defer grp.end();
            inline for (.{ .none, .xs, .sm, .md, .lg }) |r| _ = grp.option(@tagName(r), &s.radius, @as(ui.Radius, r), .{});
        }
        _ = g.switch_("网格线", &s.grid, .{});
        _ = g.switch_("提示框", &s.tooltip, .{});
    }
    _ = g.barChart("各月目标与完成率", &months, &.{
        .{ .label = "目标", .values = &target },
        .{ .label = "完成", .values = &actual },
    }, .{ .format = .{ .percent = true }, .value_min = 0.6, .value_max = 1, .radius = s.radius, .grid = s.grid, .tooltip = s.tooltip, .height_px = 240 });
}
