//! DataTable 页。只读排序表和受控编辑表共用渲染，编辑事件由示例校验写回。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    const cols = site.columns(g);
    defer cols.end();
    {
        const col = site.column(g);
        defer col.end();
        site.example(g, "可编辑单元格", "单击或方向键定位，双击、F2、Enter 或直接输入开始编辑。Enter 提交，Tab 提交后移到相邻格，Esc 取消。组件返回行键、列和该字段类型的新值。示例只接受 1 到 999 的整数数量和非负单价；拒绝时表中保留原值。", @import("editable.zig"));
    }
    {
        const col = site.column(g);
        defer col.end();
        site.example(g, "万行订单", "在客户和状态列勾选筛选值，同一列可多选。订单号支持输入关键字，停手 0.3 秒或按 Enter 生效。点列标题排序，筛选条件保持；点面板里的“清除筛选”恢复该列的全部值。拖动表头边缘或用左右键调整列宽，双击手柄恢复初始宽度。", @import("orders.zig"));
    }
}
