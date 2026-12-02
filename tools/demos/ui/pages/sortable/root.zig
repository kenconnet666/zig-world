//! Sortable 拖动排序页：章节、顺序、两列的分法同 vue-tsx-pro 文档站 /components/sortable（`zw ui diff sortable`）。
//!
//! 和对面故意不同（记下）：直接重排调用方的切片（对面 _items 写回新数组）；取数据的函数在编译期的命名空间里。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "待办排序", "传进去的切片就地重排，拖完直接是新顺序（返回值的 `changed` 说这一帧变了）。键盘：Tab 到把手，Space 拿起，↑ ↓ 移动，Space 放下，Esc 取消；读屏用命名空间里 `label` 的文字播报“移到第几位”。`disabled` 时把手不可用，列表照常显示。", @import("tasks.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "横排：调整列顺序", "`orientation = .horizontal` 横排，键盘用 ← →。项多时在外面包 ScrollArea，拖到边缘会自动滚动。", @import("columns.zig"));
        }
    }
    site.keyboard(g, "拿起、移动、放下、取消都会播报给读屏，键盘可完成整套排序操作。", &.{
        .{ "Space / Enter", "在把手上：拿起这一项；拿起后再按：放下" },
        .{ "↓ / ↑", "拿起后：移动一位（横排时用 → / ←）" },
        .{ "Home / End", "拿起后：移到最前 / 最后" },
        .{ "Esc", "取消，回到原来的位置" },
    });
    site.example(g, "跨列表：由调用方写回", "用 `g.sortableGroup` 把几列放在同一组。拿起后用 ← → 换列、↑ ↓ 选位置，也可以直接拖到空列。放下时 `end()` 只返回一次移动请求；调用方可以保存、撤销或拒绝。关掉“允许跨列移动”可验证拒绝后的数据。", @import("board.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.sortable, "Sortable");
}
