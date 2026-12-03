//! Workbench 工作台页：章节、示例内容同 vue-tsx-pro 文档站 /components/workbench（`zw ui diff workbench`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "小 IDE", "左边上下各一个（`left`、`left_bottom`），右边一个，下边一个占满整宽；同一处一次显示一个。“运行”窗口的 `available` 跟着运行状态，`show_when_available` 让它运行时自动出来、停止时收起。布局是调用方的 `Layout`（普通的值，要记住就存盘）。把竖条上的图标拖到另一组就把窗口挪过去（同 JetBrains），标题栏的 ⋯ 菜单里还能移到五处中的任一处、浮动（拖标题栏挪、拖左右下三条边和下面两个角改大小）和停靠回去；挪过的、浮动的记在布局的 `placements` 里。", @import("ide.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.workbench, "Workbench");
}
