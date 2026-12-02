//! DataTable 页。只读排序表和受控编辑表共用渲染，编辑事件由示例校验写回。
const kit = @import("kit");
const site = @import("../../panel.zig");

const Row = struct { id: u32, quantity: u32 };

pub fn render(g: *kit.Gui) void {
    site.example(g, "一万条订单", "用订单号或客户名称搜索，点列标题排序。表头的筛选按钮可进一步限定结果，同列可多选；清除某列筛选会保留其他列的条件。拖动手柄或按左右键调整列宽，双击恢复初始值。", @import("orders.zig"));
    site.example(g, "可编辑单元格", "方向键定位，双击、F2、Enter 或直接输入开始编辑。Enter 提交，Tab 提交后移到相邻格，Esc 取消。示例按原行键写回，只接受 1 到 999 的整数数量和非负单价。", @import("editable.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.data_table.Table(Row), "DataTable");
    site.propsTable(g, kit.data_table.Column, "Column");
    _ = g.heading(3, "单元格编辑事件", .{ .size = .lg });
    g.prose("用 `editableDataTable(Row, .id, …)` 指定唯一行键。组件解析字段类型，提交帧返回 `change`。应用校验后写回原记录；延迟保存时自行复制文字。", .{});
    site.textTable(g, &.{ "成员", "含义" }, &.{
        &.{ "row_key", "原记录的稳定键，与排序或筛选后的行号无关。" },
        &.{ "value", "以字段名为标签的联合，携带该字段类型的新值。" },
        &.{ "column()", "返回本次修改的字段枚举。" },
    });
}
