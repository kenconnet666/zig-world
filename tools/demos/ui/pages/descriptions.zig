//! Descriptions 描述列表页：章节、顺序、分栏（两列，下面一节占满一行）和示例内容同 vue-tsx-pro 文档站 /components/descriptions（`zw ui diff descriptions`）。
//!
//! 和对面故意不同（记下）：供应商档案的可拖宽区域用 ResizeHandle（对面是浏览器的 resize 手柄），边框是实线（内核还没有虚线）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const all = g.flex(.{ .layout = .{ .direction = .column, .width = .fill }, .raw = .{ .gap_px = 48 } });
        defer all.end();
        {
            const cols = site.columns(g);
            defer cols.end();
            {
                const col = site.column(g);
                defer col.end();
                site.example(g, "边框、竖排与尺寸", "`bordered` 是表格样式，`arrange = .vertical` 标签在上，`arrange = .inline` 各项一行排开、放不下换行（详情页页头里的编号、团队、主办），`size` 跟字号档位缩放。", @import("descriptions/layouts.zig"));
            }
            {
                const col = site.column(g);
                defer col.end();
                site.example(g, "基础用法", "`text` 是值为文字的一项，`item` 的值是任意内容（写在返回的作用域里）；`columns` 分栏，`span` 跨列。读屏按“名称、值”念；容器窄于 32em 时自动排成一列。", @import("descriptions/basic.zig"));
            }
        }
        site.example(g, "自适应栏数与复制：供应商档案", "`columns = 0` 时按容器的宽度定栏数：每栏不窄于 `min_item_width`（默认 240），最多 `max_columns`（默认 4）栏，同一份详情放在抽屉、整页里各自合适；跨列（`span`）按算出的栏数封顶。项写 `copyable` 时值后面有复制按钮（名称“复制 + 标签”），复制的是值的文字，要复制完整写法时用 `copy_text` 指定。", @import("descriptions/supplier.zig"));
    }
    site.apiHeading(g);
    site.propsTable(g, kit.descriptions, "Descriptions");
}
