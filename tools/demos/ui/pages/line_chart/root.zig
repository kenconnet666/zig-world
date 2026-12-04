//! LineChart 折线图页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/line-chart（`zw ui diff line_chart`）。
//! 对面的“标注与区间”“缩放与导出”两节这边还没做（见 docs/components.md 的 XyChart）。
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
    site.apiHeading(g);
    site.propsTable(g, kit.xy_chart, "LineChart");
}
