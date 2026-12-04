//! ScatterChart 散点图页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/scatter-chart（`zw ui diff scatter_chart`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "`xs` 是各行的横坐标，`series` 的每一项是纵轴的一组值；纵轴不强制从 0 起。悬停一个点，提示框列出这一行的名称（`names`）、横轴与各系列的值。", @import("cities.zig"));
            site.example(g, "气泡图", "`sizes` 给了时，点的大小在 6–32px 之间随它缩放；几个系列各用一个颜色，某一行在某个系列上没有值就不画那个点。", @import("bubbles.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "坐标、单位与状态", "`x_label` 显示在横轴下方，`unit` 显示在数值轴上方、提示框里跟在数值后面；`value_min` / `value_max` 固定数值轴的范围。图例、网格线、提示框都能关。加载中（`loading`）显示骨架，没有数据时显示 `empty_text`（默认“暂无数据”）。", @import("options.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.xy_chart, "ScatterChart");
}
