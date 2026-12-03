//! Tabs 标签页页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/tabs（`zw ui diff tabs`）。
//!
//! 和对面故意不同（记下）：作用域写法（`g.tabs` 返回作用域，标签、面板是它的方法），值是任意类型；
//! 订单列表用简单的行（对面是 ItemList）。
//! 暂时不同（等组件做好再补）：多页签一节放不下时还没有滚动按钮，中键不关闭；下划线的滑动动画。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "多页签：关闭、新建、拖动与全部标签页", "标签写了 `closable` 就有关闭按钮（不进 Tab 顺序，焦点在标签上时按 Delete 也关）；这一帧关掉的在 `t.closed`，调用方移除它，关掉的是当前标签时选它后面的一个，焦点跟过去。`t.add()` 在标签栏末尾放“新建标签页”，点了返回 true；`t.allMenu()` 在右边放“全部标签页”的菜单。`reorderable` 让标签能拖动排序（键盘：Alt + ← →），这一帧挪动的在 `t.moved`，调用方按它重排。", @import("tabs/workspace.zig"));
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "订单状态", "当前标签绑一个值（枚举、整数都行）；标签里要放计数徽标这类内容时用 `tabScope`。整组只占一个 Tab 位置，方向键移动、到头绕回，焦点到哪个就切到哪个。", @import("tabs/orders.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "浅色底与手动切换", "`variant = .soft` 像分段控件；`activation = .manual` 时按 Enter / 空格才切换，适合切换代价大的内容。`icon` 放在文字前；不可用的标签方向键跳过。", @import("tabs/soft.zig"));
            site.example(g, "竖排", "`orientation = .vertical`：标签在左、内容在右，键盘改用 ↑↓。设置页这类分组多、标签文字长的场景。", @import("tabs/vertical.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "Tab", "标签栏只占一个 Tab 位置（停在当前标签上），再按 Tab 进入面板" },
        .{ "→ / ←", "移到下一个 / 上一个标签并切换（竖排时用 ↓ / ↑），到头后循环" },
        .{ "Home / End", "移到第一个 / 最后一个标签" },
        .{ "Enter / Space", "activation = .manual 时切换到聚焦的标签；默认焦点移到哪个就切换到哪个" },
        .{ "Delete", "关闭聚焦的标签（写了 closable 时）" },
        .{ "Alt + → / ←", "把聚焦的标签往后 / 往前挪一位（写了 reorderable 时）" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.tabs, "Tabs");
}
