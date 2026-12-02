//! Splitter 分栏与宽度调整页：章节、顺序、两列的分法同 vue-tsx-pro 文档站 /components/splitter（`zw ui diff splitter`）。
//!
//! 暂时不同：主从视图的列表用 Listbox（对面是 ItemList，还没做）；预览不渲染有序列表（每行一段）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "主从视图", "两栏是作用域里依次写的 `pane(.start)`、`pane(.end)`，`size` 是起始一栏的百分比（调用方存着）。`collapsible` 让一侧可以收起：分隔条中间有小按钮，收起的一栏不建、另一栏占满；拖动或用键盘调比例时自动展开。两栏各自滚动，外层要给高度。", @import("splitter/master_detail.zig"));
            site.example(g, "上下排列", "`orientation = .vertical` 上下排，分隔条横着、用 ↑ / ↓；`min_size`、`max_size` 限定比例的范围。", @import("splitter/vertical.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "只拖宽一个元素：ResizeHandle", "`resizeHandle` 是贴着元素结束边的一条细线：放在要调整的元素里，`width` 是当前宽度（逻辑像素，null 是还没拖过），拖动时夹在 `min`、`max` 之间；聚焦后按 ← / → 每次调整 `step`（默认 16），写了 `default_width` 时双击回到它。手柄是 role separator，名称是第一个参数。", @import("splitter/resize.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "← / →", "起始一栏变窄、变宽 5%；ResizeHandle 每次一个 step" },
        .{ "↑ / ↓", "上下排列时：上栏变矮、变高 5%" },
        .{ "Home / End", "到最小、最大比例" },
        .{ "Enter", "收起或展开可收起的那一侧" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.splitter, "Splitter");
    site.propsTable(g, kit.resize_handle, "ResizeHandle");
}
