//! LineChart 折线图页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/line-chart（`zw ui diff line_chart`）。

const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "每个类目是一个时间点，每个系列一条线。悬停时十字线在各条线上标出当前点，提示框列出各系列的值；`.dots = .hollow` 画出空心的数据点。", @import("basic.zig"));
            site.example(g, "线的形状", "`curve`：`linear` 折线、`monotone` 平滑（不会越过数据点）、`step` 阶梯（值保持到下一个点才跳变）。", @import("curves.zig"));
            site.example(g, "缺失的数据", "值为 `null` 的点不画，线在这里断开，不会被当成 0。`format` 设成百分比，`value_min` / `value_max` 收窄数值轴，变化更明显。", @import("gaps.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "多个系列", "系列按顺序取图表色板的 8 种颜色，各色在亮色、暗色主题的背景上都满足 3:1 的图形对比度。", @import("palette.zig"));
            site.example(g, "线宽、图例与状态", "`line_width` 是线宽（像素）；`legend` 默认多于一个系列时显示，点图例隐藏、恢复系列；`grid`、`tooltip` 可以关掉。加载中（`loading`）显示骨架，没有数据时显示 `empty_text`（默认“暂无数据”）。", @import("options.zig"));
        }
    }
    site.example(g, "标注与区间", "`annotations` 的每一项标在一个类目（`at`，类目的位置）上：只写文字时是一条竖线（换供应商、调价生效这类事件）；写了 `series` 时圈出这个系列在那里的值，文字在圈的上方。`bands` 是浅色的带：默认在类目轴上（`from`、`to` 是类目的位置，含两端），`.axis = .value` 时在数值轴上（目标区间，数值轴的范围会包含它）。颜色可以写语义色或色板。柱状图、面积图、组合图同样支持，横向的柱状图只画竖线与区间。", @import("annotations.zig"));
    site.example(g, "缩放与导出", "`zoom` 在绘图区下面放一条区间滑块，选一段类目放大看（拖两端，或聚焦后用方向键），“显示全部”恢复；`zoom_range` 是调用方存的区间（类目的位置，含两端，`null` 是全部），可以记住或从外面改。标注、区间跟着平移，结果里悬停、点击的类目位置仍是全部数据里的。`exportable` 在右上角放导出菜单：绘图区存成 PNG（按屏幕的物理像素，主题的颜色与字体照原样），数据存成 CSV（带 BOM，Excel 打开不乱码），文件名默认是图表的名称，`export_name` 可以改；宿主弹另存为、写文件。", @import("zoom.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.xy_chart, "LineChart");
}
