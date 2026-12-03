//! Toolbar 工具栏页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/toolbar（`zw ui diff toolbar`）。
//!
//! 暂时不同（等做好再补）：绘图画布的网格底纹。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "编辑器工具栏", "Tab 进入工具栏，← → 在按钮之间移动，Home / End 到两端，再按 Tab 离开。里面可以放 ToggleGroup、Select 和分隔线；名称是 `g.toolbar` 的第一个参数。", @import("toolbar/editor.zig"));
            site.example(g, "停靠的工具条和状态栏", "`docked` 是停在区域的哪条边上：朝里的那条边画分隔线、留出内边距、不折行。`variant = .surface` 是抬高一层的表面色，状态栏用 `size = .sm`；一个 `grow` 的空 Flex 把后面的项推到结束边。", @import("toolbar/docked.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "竖排的绘图工具", "`orientation = .vertical` 时用 ↑ ↓ 移动。选中的工具用 `a11y.checked` 告诉读屏（按下状态）；图标按钮配 Tooltip 说明用途。", @import("toolbar/tools.zig"));
        }
    }
    site.keyboard(g, "里面的 ToggleGroup 不再自己管焦点，它的按钮和其他按钮一起用方向键移动（同 WAI-ARIA 的文字格式工具栏示例）。", &.{
        .{ "Tab", "整组只占一个 Tab 位置；里面的输入框单独占 Tab 位置" },
        .{ "→ / ←", "在按钮之间移动（竖排时用 ↓ / ↑），到头后循环" },
        .{ "Home / End", "移到第一项 / 最后一项" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.toolbar, "Toolbar");
}
