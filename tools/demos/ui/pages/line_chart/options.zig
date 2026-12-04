// 线宽、图例、网格线、提示框、加载与空状态；hidden 是调用方存的位掩码，按钮也能切换
const kit = @import("kit");
pub const source = @embedFile("options.zig");

const hours = [_][]const u8{ "8:00", "10:00", "12:00", "14:00", "16:00", "18:00", "20:00", "22:00" };
const api = [_]?f64{ 120, 340, 410, 380, 450, 520, 300, 160 };
const web = [_]?f64{ 80, 210, 260, 240, 310, 290, 220, 140 };

const State = struct { width: f32 = 2, legend: bool = true, grid: bool = true, tooltip: bool = true, loading: bool = false, empty: bool = false, hidden: u64 = 0 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .lg, .wrap = .on } });
        defer row.end();
        {
            var grp = g.toggleGroup("线宽", .{ .required = true, .size = .sm });
            defer grp.end();
            _ = grp.option("细", &s.width, 1, .{});
            _ = grp.option("中", &s.width, 2, .{});
            _ = grp.option("粗", &s.width, 4, .{});
        }
        _ = g.switch_("图例", &s.legend, .{});
        _ = g.switch_("网格线", &s.grid, .{});
        _ = g.switch_("提示框", &s.tooltip, .{});
        _ = g.switch_("加载中", &s.loading, .{});
        _ = g.switch_("没有数据", &s.empty, .{});
    }
    _ = g.lineChart("每小时请求量", if (s.empty) &.{} else &hours, &.{
        .{ .label = "接口", .values = &api },
        .{ .label = "网页", .values = &web },
    }, .{ .unit = "次/分", .line_width = s.width, .legend = s.legend, .grid = s.grid, .tooltip = s.tooltip, .loading = s.loading, .hidden = &s.hidden, .height_px = 240 });
    // 第 1 位是“网页”
    const web_hidden = s.hidden & 2 != 0;
    if (g.button(if (web_hidden) "显示网页" else "只看接口", .{ .size = .sm, .variant = .soft }).clicked) s.hidden = if (web_hidden) 0 else 2;
}
