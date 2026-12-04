//! Sparkline 小图页：迷你图（指标卡里、表格里）、比例条与可调的资源预算。对照 vue-tsx-pro 文档站 /components/sparkline
//!（对面的仪表盘 Gauge 两节这边还没做）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "迷你图：指标卡里", "放进 Stat 的补充内容（`s.body()`）：占满数值下面的一行。`kind` 是 `line`（默认）、`area`（下面填一层浅色）或 `bar`（每个值一根柱，从 0 起），`tone` 是色调。默认标出最后一个点（`show_last`）。读屏念成一句话：几个值、从哪到哪、最低最高，按 `format` 格式化，`label` 写在前面。", @import("cards.zig"));
    site.example(g, "迷你图：表格里", "宽度占满容器，高度默认 2em（随字号缩放，`.raw.height_em` 可以改），表格里配合行高调小。空值（`null`）处断开。`min` / `max` 固定纵向的范围（几行一起比较时用同一个范围）。", @import("in_table.zig"));
    site.example(g, "比例条：一个总数的构成", "每段表示同一总数的一部分，横条的读屏名称包含每一段及其原始数量。图例可以补单位和说明；数量为零时仍保留图例。", @import("proportions.zig"));
    site.example(g, "显存预算", "调整渲染目标的预留量，或收起图例。横条一直提供完整的数值摘要。", @import("budget.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.sparkline, "Sparkline");
    site.propsTable(g, kit.proportion_bar, "ProportionBar");
}
