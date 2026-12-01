//! Toolbar 工具栏页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/toolbar（`zw ui diff toolbar`）。
//!
//! 暂时不同（等做好再补）：状态点还没有组件（示例里自己画一个圆点）；绘图画布的网格底纹；键盘说明表。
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
    site.apiHeading(g);
    site.propsTable(g, kit.toolbar, "Toolbar");
}
