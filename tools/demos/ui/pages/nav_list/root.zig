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
            site.example(g, "后台导航", "当前页由应用指定（`current`），读屏念“当前页面”并高亮；`navGroup` 是可展开的一组，组上的 `current` 变成 true 时自动展开。`navItemScope` 的作用域里放计数之类的尾部内容。", @import("admin.zig"));
            site.example(g, "窄侧栏：只显示图标", "图标下的名称保留给读屏。悬停或用 Tab 聚焦时显示提示；有计数的项在紧凑状态显示圆点。紧凑时分组只剩图标，悬停、聚焦时子项从右边弹出来（完整的文字），组里有当前页时图标高亮。切回展开模式可看完整文字和计数。", @import("compact.zig"));
            site.example(g, "按菜单数据渲染：NavMenu", "菜单是一棵树（后端按角色返回、配置文件里写的）：交给 `g.navMenu`，不用自己递归。有 `children` 的项是一组：顶层显示成小节（`top_level = .section`，默认）或可收起的分组（`.group`），更深的都是分组（含当前页的自动展开）；标了 `group`、下面没有能显示的项的目录不显示。项的类型同 NavBar，同一份菜单数据两边都能用。", @import("menu_tree.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "文档站导航", "小节标题命名下面的链接组。当前页有独立的读屏状态，禁用项跳过键盘焦点。可以在导航项末尾放置状态标记。", @import("sections.zig"));
            site.example(g, "定位当前章节", "从正文换页时，导航会把当前链接滚入最近的滚动区。长标题按完整字素簇省略，读屏能读取全名。", @import("reveal.zig"));
            site.example(g, "本页目录", "TableOfContents 列出各节标题，滚动时高亮正在读的一节，当前节读屏念“当前位置”。目录项用 `kit.table_of_contents.mark` / `collect` 从正文里的标题收集（也可以手写）。正文在自己的滚动区里时给 `scroll_root`。", @import("contents.zig"));
            site.example(g, "顶栏一行：NavBar", "后台的顶栏、门户的主导航：`g.navBar` 一行链接，有 `children` 的是下拉菜单（↑↓ 移动、Esc 关闭），`badge` 是待办角标。当前页品牌色文字加底线（子项是当前页时它的菜单按钮也高亮）。放不下时后面的项收进“更多”菜单（有子项的按分组列出）。返回点了的那一项。", @import("top_bar.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.nav_list, "NavList");
    site.propsTable(g, kit.nav_list.Section, "NavSection");
    site.propsTable(g, kit.nav_list.Group, "NavGroup");
    site.propsTable(g, kit.nav_list.Item, "NavItem");
    site.propsTable(g, kit.nav_bar, "NavBar");
}
