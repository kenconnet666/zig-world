//! AssetGrid 资源网格页：vue-tsx-pro 没有对应的组件，章节按本库文档站的写法（示例、键盘、属性表）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.wideColumn(g);
            defer col.end();
            site.example(g, "资源浏览", "每项给一个稳定的键（选中按键记，筛选、排序后不丢）。缩略图区用 `cell.image`（还没加载好是扫光占位）、`cell.icon`（文件夹、音频这类没有缩略图的），或自己画；`cell.label` 是名字，也是读屏名称。点击单选、Ctrl+点击加选、Shift+点击连选，双击或 Enter 打开（`opened`）。两千项只建看得见的几行，列数跟着宽度和 `tile_px` 变。在空白处拖动框选（Ctrl 加选）；把选中的拖出去，在网格外松开时 `dropped` 给出键和指针下的节点（这里拖进下面的“场景”）；F2 改名，`renamed` 给出新名字；`view = .list` 是列表视图，`cell.detail` 写在右边。", @import("browser.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "空文件夹", "没有项时显示 `empty_text`（默认“没有内容”）。", @import("empty.zig"));
        }
    }
    site.keyboard(g, "列表是 role listbox，每格是 option（名称是名字，带位置和选中状态）；焦点在列表上时：", &.{
        .{ "← / →", "前一个、后一个（按住 Shift 扩展选区）" },
        .{ "↑ / ↓", "上一行、下一行" },
        .{ "PageUp / PageDown", "往上、往下一屏" },
        .{ "Home / End", "第一个、最后一个" },
        .{ "Ctrl+A", "全选" },
        .{ "Enter", "打开当前格" },
        .{ "Esc", "取消选中（拖动中是取消拖动，改名时是放弃改名）" },
        .{ "F2", "改当前格的名字（Enter 提交）" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.asset_grid, "AssetGrid");
}
