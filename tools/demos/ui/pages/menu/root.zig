//! Menu 菜单页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/menu（`zw ui diff menu`）。
//!
//! 和对面故意不同（记下）：触发器先建、菜单按它的返回值开关；菜单项是作用域上的方法（返回这一帧执行了没有）；
//! “账户菜单：链接项”里应用内的页面是普通项（桌面程序没有站内地址），只有帮助文档是外部链接项。
//! 键盘说明对应菜单按钮、子菜单和文件区右键菜单的实际操作。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "操作菜单", "`m.item` 在点击、Enter、空格时返回 true，随后关闭菜单。`shortcut` 显示快捷键；`tone = .danger` 标出破坏性操作；`m.sub` 是子菜单，指针斜着移过去不会误关。", @import("actions.zig"));
            site.example(g, "带说明的菜单项", "`description` 是名称下方的一行说明，弱化显示；读屏先念名称、再把说明作为描述念出。`groupLabel` 是组标题。", @import("create.zig"));
            site.example(g, "复选与单选", "`checkboxItem` 勾选后菜单不关，方便连续勾几项；`radioItem` 选一项后关闭。", @import("view.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "账户菜单：链接项", "触发器可以是任何返回 `ui.Response` 的组件（这里是 UserButton）。`m.linkItem(名称, 地址, …)` 把地址交给系统打开：浏览器地址右端是外链图标，读屏在名称后补“在浏览器中打开”；应用里的页面用普通项。`disabled` 的项方向键跳过。", @import("account.zig"));
            site.example(g, "尺寸与连续操作", "`size` 是菜单的字号档位，菜单项、图标、内边距随之缩放；不写时跟随上下文。`close_on_select = false` 让执行后不关菜单，适合放大、缩小这类要连按几次的操作。", @import("zoom.zig"));
            site.example(g, "命令表", "一份 `kit.Command`（名字、文字、图标、快捷键）给工具栏的 `g.commandButton`、菜单的 `m.command` 和快捷键共用：执行的代码只写在 `c.ran(id)` 里；菜单关着时快捷键也生效，焦点在输入框里时默认不触发（`in_inputs` 改）。`disabled` 的命令灰掉、快捷键不触发。", @import("commands.zig"));
            site.example(g, "右键菜单", "`g.contextMenu(范围, …)` 的菜单项与 Menu 完全相同。在范围里点右键从指针处弹出；键盘用户聚焦里面的元素后按 Shift + F10 或菜单键，从元素左下角弹出；关闭后焦点回到原处。这里的文件是单选组的卡片：方向键换选中的文件，右键先选中再弹菜单。", @import("files.zig"));
        }
    }
    site.keyboard(g, "打开后焦点进入菜单。子菜单的首尾和名称搜索限于当前一级，Tab 从原触发器的位置继续。", &.{
        .{ "Enter / Space / ↓", "在触发器上打开菜单，聚焦第一项" },
        .{ "↑", "在触发器上打开菜单，聚焦最后一项" },
        .{ "↓ / ↑", "跳过不可用项，在本级循环" },
        .{ "Home / End", "聚焦本级第一项或最后一项" },
        .{ "名称前缀", "连续输入定位名称；重复同一字符轮换" },
        .{ "Enter / Space", "执行当前项或切换勾选" },
        .{ "→ / ←", "进入子菜单或回到上一级" },
        .{ "Esc / Tab", "关闭本级并还焦点 / 离开整个菜单" },
        .{ "Shift+F10 / 菜单键", "从聚焦的文件打开右键菜单" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.menu, "Menu");
}
