//! BarChart 柱状图页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/bar-chart（`zw ui diff bar_chart`）。
//! 对面的“部件属性”“图形的部件属性”两节这边没有：定制走主题里的 chart / xy_chart 组件。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "类目是一组文字，每个系列是和类目一一对应的一组数（`?f64`，null 是空值）。`unit` 显示在数值轴上方，提示框里的数值也会带上；悬停一个类目时提示框列出这一组的全部系列。", @import("basic.zig"));
            site.example(g, "堆叠", "`.stacked = .stacked` 把同一类目的系列叠成一根柱子，看总量与构成；`.percent` 按占比叠满 100%（数值轴是百分比），只看构成的变化，提示框里同时有数值与占比。", @import("stacked.zig"));
            site.example(g, "横向", "类目名较长或类目较多时用 `.orientation = .horizontal`，名称不用折行或倾斜。", @import("horizontal.zig"));
            site.example(g, "圆角、格式与坐标", "`radius` 是柱子末端的圆角（主题的圆角档）；`format` 是数值格式（同 NumberField，这里是百分比）；`value_min` / `value_max` 固定数值轴的范围，柱子不必从 0 起时用。`grid`、`tooltip` 可以关掉。", @import("options.zig"));
            site.example(g, "加载与空状态", "`loading` 时绘图区显示一排高低不一的骨架柱并扫光，图表带 busy；没有数据时显示“暂无数据”，`empty_text` 可以换。", @import("states.zig"));
            site.example(g, "颜色", "系列默认按顺序取主题的图表色板（`chart1`～`chart8`）；`color` 可以指定色板里的一个或语义色，`color_rgba` 是任意颜色。", @import("colors.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "图例", "点图例隐藏、恢复系列；`hidden` 是调用方存着的位掩码，可以记住用户的选择或由外部控制。多于一个系列时才显示图例，`legend` 可以强制显示或隐藏。", @import("legend.zig"));
            site.example(g, "目标线与下钻", "`targets` 在数值轴上画虚线（横向图是竖线），标签后面带上数值，数值轴的范围会包含它；颜色默认 danger。`clickable` 时点一个类目下钻（指针是手形），结果的 `clicked` 是它的位置；点图是鼠标的捷径，同样的去处页面上还要有链接。", @import("targets.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.xy_chart, "BarChart");
}
