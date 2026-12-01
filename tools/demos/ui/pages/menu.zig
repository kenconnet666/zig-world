//! Menu 菜单页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/menu（`zw ui diff menu`）。
//!
//! 和对面故意不同（记下）：触发器先建、菜单按它的返回值开关；菜单项是作用域上的方法（返回这一帧执行了没有）；
//! 没有“账户菜单：链接项”一节（桌面端没有链接导航和 UserButton，用普通项）。
//! 暂时不同（等做好再补）：尺寸切换用 ButtonGroup（对面 ToggleGroup）；文件卡片里的图标；键盘说明表。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "操作菜单", "`m.item` 在点击、Enter、空格时返回 true，随后关闭菜单。`shortcut` 显示快捷键；`tone = .danger` 标出破坏性操作；`m.sub` 是子菜单，指针斜着移过去不会误关。", @import("menu/actions.zig"));
            site.example(g, "带说明的菜单项", "`description` 是名称下方的一行说明，弱化显示；读屏先念名称、再把说明作为描述念出。`groupLabel` 是组标题。", @import("menu/create.zig"));
            site.example(g, "复选与单选", "`checkboxItem` 勾选后菜单不关，方便连续勾几项；`radioItem` 选一项后关闭。", @import("menu/view.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "尺寸与连续操作", "`size` 是菜单的字号档位，菜单项、图标、内边距随之缩放；不写时跟随上下文。`close_on_select = false` 让执行后不关菜单，适合放大、缩小这类要连按几次的操作。", @import("menu/zoom.zig"));
            site.example(g, "右键菜单", "`g.contextMenu(范围, …)` 的菜单项与 Menu 完全相同。在范围里点右键从指针处弹出；键盘用户聚焦里面的元素后按 Shift + F10 或菜单键，从元素左下角弹出；关闭后焦点回到原处。这里的文件是单选组的卡片：方向键换选中的文件，右键先选中再弹菜单。", @import("menu/files.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.menu, "Menu");
}
