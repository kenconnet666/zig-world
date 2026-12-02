//! Listbox 列表框页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/listbox（`zw ui diff listbox`）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "多选与虚拟滚动", "`multiListbox` 多选，选项多时虚拟滚动（只建看得见的几十个）；焦点在列表上，按字母跳转。列表默认最高 20em，用 `raw` 改。", @import("listbox/columns.zig"));
            site.example(g, "单选、分组与说明", "选项可以带 `icon`、`description`、`group`，`disabled` 的项高亮时跳过。`required` 时单选至少保留一项，再点已选项不取消；在 Field 里时沿用它的不可用。", @import("listbox/plans.zig"));
            site.example(g, "统一定制", "主题和 provider 里的 `listbox` 按部件（root、option、option_content、option_label、option_description、check、group_label、grid）追加样式。", @import("listbox/customize.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "远程搜索：加载、空结果与点选", "`loading` 时选项换成骨架行（很快返回时不显示），不另加进度条；没有选项时 `emptySlot()` 返回 true，接着写自己的空状态。`end()` 的 `picked` 是这一次点选的项（点击或 Enter），再点已选的那项也算，适合“选中即执行”。", @import("listbox/remote.zig"));
            site.example(g, "网格：按样子挑", "`grid` 排成网格，每格不窄于 `min_item_em`、放得下几列排几列（或固定 `columns` 列）；分组的第一项另起一行。← → 前后一项，↑ ↓ 上下一行的同一列；已选的描一圈品牌色。格子里的内容在迭代器的行里自己写。", @import("listbox/materials.zig"));
        }
    }
    site.keyboard(g, "整个列表只占一个 Tab 位置，高亮项是列表自己记的（有焦点时浅底标出）。", &.{
        .{ "↓ / ↑", "移动高亮，跳过不可用的项；网格时上下一行的同一列" },
        .{ "← / →", "网格时前后一项" },
        .{ "Home / End / PageUp / PageDown", "移到第一项、最后一项，或按一屏移动" },
        .{ "字母键", "移到下一个以它开头的项" },
        .{ "Enter / Space", "选中高亮的项；多选时切换勾选" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.listbox, "Listbox");
}
