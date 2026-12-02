//! Table、ColumnTable 的桌面文档页。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "套餐对比", "`tableHeaderCell` 的 `scope = .row` 将功能名标为行标题。套餐名称和推荐标记可以放在同一列标题中；只显示勾或横线的格子另有“包含”或“不包含”的读屏名称。`caption` 在表格上方说明计价方式。", @import("plans.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "报价明细", "用 `density` 切换三档行高，`striped` 显示交替底色，`ghost` 隐去外框。数量和金额按列右对齐，小计和合计使用整数分计算，再显示为两位小数。", @import("invoice.zig"));
        }
    }
    site.example(g, "列定义与合并单元格：询价比价单", "`ColumnTable` 与 `DataTable` 共用列定义。`merge_repeated` 先按供应商合并相邻记录，再在各供应商内合并品类。`cell_span` 让未报价记录的“单价”横跨“小计”，`render_cell` 在这两列显示工艺说明。标记为 `sum` 的列对非空数值求和，页脚金额与单价使用同一格式。", @import("quotes.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.table, "Table");
    site.propsTable(g, kit.column_table.Options(struct { id: u64 }), "ColumnTable");
    site.propsTable(g, kit.table.HeaderCell, "TableHeaderCell");
    site.propsTable(g, kit.table.Cell, "TableCell");
}
