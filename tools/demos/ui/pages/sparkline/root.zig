//! 编辑器里的小图：工单构成与可调的资源预算。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "比例条：一个总数的构成", "每段表示同一总数的一部分，横条的读屏名称包含每一段及其原始数量。图例可以补单位和说明；数量为零时仍保留图例。", @import("proportions.zig"));
    site.example(g, "显存预算", "调整渲染目标的预留量，或收起图例。横条一直提供完整的数值摘要。", @import("budget.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.proportion_bar, "ProportionBar");
}
