//! ItemList 条目列表页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/item-list（`zw ui diff item_list`）。
//!
//! 暂时不同：时限标记是写好文字的 Badge（对面 DeadlineBadge 按工作日算，还没做）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "待办", "`list.item` 的起始边（`start()`）、标题、说明（`description`）、结束边（`trailing()`）排成一行；`divided` 在条目之间画线，`hoverable` 悬停着底色，`align = .start` 让色点（StatusDot）贴着标题那一行，`title_link` 时标题是链接。", @import("item_list/todos.zig"));
            site.example(g, "通知列表：整条是链接", "`action = .link` 时整条是一个链接，点哪里都打开（返回值的 clicked）；悬停着底色，焦点环画在整条上。结束边的操作（标为已读）是独立的按钮，照常可点。", @import("item_list/notifications.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "可选中的行", "`action = .button` 时整条可点；`selected` 是正在看的一条（主从视图左边的列表、收件箱）：选中色的底色，读屏的已选。`disabled` 的一条变淡、点不了。", @import("item_list/selectable.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.item_list, "ItemList");
}
