//! AreaChart 面积图页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/area-chart（`zw ui diff area_chart`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "重叠", "默认各系列重叠、半透明（`area_opacity` 默认 0.25），上沿描一条线；曲线默认平滑（`curve` 同折线图）。悬停时十字线在各片面积的上沿标出当前点。", @import("traffic.zig"));
            site.example(g, "堆叠", "`.stacked = .stacked` 时依次叠起，最上面是总额；数值轴按叠起来的总和取范围。点图例隐藏一个系列，其余的重新叠起。", @import("stacked.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "格式、坐标轴与状态", "`format` 是数值格式（这里是百分比），`value_min` / `value_max` 固定数值轴的范围；`grid`、`tooltip` 可以关掉。加载中（`loading`）显示骨架，没有数据时显示 `empty_text`（默认“暂无数据”）。`hidden` 是调用方存着的隐藏系列。", @import("options.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.xy_chart, "AreaChart");
}
