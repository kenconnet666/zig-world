//! 滚动区域：按网页的四个示例比较视口、浮层滚动条和键盘行为。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const columns = site.columns(g);
        defer columns.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "纵向滚动", "用高度或最大高度限定视口。内容超出时可用 Tab 聚焦，方向键滚动；读屏从视口得到名称、当前位置和可见比例。", @import("inbox.zig"));
            site.example(g, "横向滚动", "`axis = .x` 让图纸向横向排开，纵向溢出被裁剪。滚动条浮在图纸下方留出的空间。", @import("horizontal.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "两个方向", "表格的视口使用 `layout.overflow = .scroll` 并限高。三十行、十四个数据列可在两个方向独立滚动；表头吸顶（`sticky_header`）、行号固定在起始边（格子的 `sticky`），滚到哪都看得到；Windows 读屏可以读出两个方向的可见比例，按比例定位或按页滚动。", @import("sheet.zig"));
            site.example(g, "什么时候显示滚动条", "`type` 控制显示时机，`hide_delay_ms` 控制停止滚动或离开后的停留时间。窗口正文也使用同一套滚动条。", @import("types.zig"));
        }
    }
    site.example(g, "记住阅读位置", "滚动日志后收起，再展开。由面板持有的 `Position` 记录逻辑像素偏移，重开视口时恢复。", @import("remember.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.scroll_area, "ScrollArea");
}
