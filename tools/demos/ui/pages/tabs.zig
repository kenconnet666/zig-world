//! Tabs 标签页页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/tabs（`zw ui diff tabs`）。
//!
//! 和对面故意不同（记下）：作用域写法（`g.tabs` 返回作用域，标签、面板是它的方法），值是任意类型；
//! 订单列表用简单的行（对面是 ItemList，没有订单时是 Empty）。
//! 暂时不同（等组件做好再补）：“多页签：关闭、新建、拖动与全部标签页”一节；浅色底一节的 manual 激活；键盘说明表；下划线的滑动动画。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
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
            site.example(g, "浅色底与图标", "`variant = .soft` 像分段控件；`icon` 放在文字前；不可用的标签方向键跳过。", @import("tabs/soft.zig"));
            site.example(g, "竖排", "`orientation = .vertical`：标签在左、内容在右，键盘改用 ↑↓。设置页这类分组多、标签文字长的场景。", @import("tabs/vertical.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.tabs, "Tabs");
}
