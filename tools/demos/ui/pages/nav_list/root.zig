//! 侧栏导航示例。紧凑图标和文档小节使用与网页相同的条目。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "窄侧栏：只显示图标", "图标下的名称保留给读屏。悬停或用 Tab 聚焦时显示提示；有计数的项在紧凑状态显示圆点。切回展开模式可看完整文字和计数。", @import("compact.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "文档站导航", "小节标题命名下面的链接组。当前页有独立的读屏状态，禁用项跳过键盘焦点。可以在导航项末尾放置状态标记。", @import("sections.zig"));
            site.example(g, "定位当前章节", "从正文换页时，导航会把当前链接滚入最近的滚动区。长标题按完整字素簇省略，读屏能读取全名。", @import("reveal.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.nav_list, "NavList");
    site.propsTable(g, kit.nav_list.Section, "NavSection");
    site.propsTable(g, kit.nav_list.Item, "NavItem");
}
