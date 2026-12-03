//! HistogramChart 直方图页：章节和示例内容同 vue-tsx-pro 文档站 /components/histogram-chart（`zw ui diff histogram_chart`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        const col = site.column(g);
        defer col.end();
        site.example(g, "直方图", "`values` 是一组数，非有限的值不算。档数默认按 Sturges 规则（⌈log₂ n⌉ + 1），档宽取“好看”的步长；`bins` 改档数，`bin_width` 直接给档宽。每档含下界、不含上界，最后一档两头都含。它就是一张柱状图：坐标轴、提示框同 BarChart，定制跟着主题里的 xy_chart。", @import("amounts.zig"));
    }
    site.apiHeading(g);
    site.propsTable(g, kit.xy_chart, "HistogramChart");
}
