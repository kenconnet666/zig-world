//! Drawer 抽屉页：章节、顺序、分栏（详情占满一行，下面两列）和示例内容同 vue-tsx-pro 文档站 /components/drawer（`zw ui diff drawer`）。
//!
//! 和对面故意不同（记下）：“命令式”一节改成“从表格的一行打开”——立即模式下不需要 useDrawer，开关就是一个 bool。
//! 暂时不同（等做好再补）：表格没有正在看的那一行的高亮和点整行打开（DataTable 还没有 activeKey、自定义单元格，
//! 这里用静态表格）；状态、时限徽标用徽标拼；关闭前确认（beforeClose）；数值范围、日期范围输入。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const all = g.flex(.{ .layout = .{ .direction = .column, .width = .fill }, .raw = .{ .gap_px = 48 } });
        defer all.end();
        site.example(g, "详情：列表留在原处", "点编号按钮（键盘也能打开）从结束边滑出详情：状态与时限、关键信息、流转记录，列表不跳走。`title` 与 `description` 是抽屉的名称与描述，`d.footer()` 里放“打开完整详情”这类去处；关上后焦点回到打开它的按钮。", @import("detail.zig"));
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "编辑：拖宽度与关闭前确认", "左右两侧的抽屉靠正文的一边默认可以拖动（也能聚焦后用方向键，双击回到初始宽度），一直拖到只剩一窄条、让出后面的页面，再拖回来接着填；内容不会挤成一列，多出的部分被裁掉。`width` 是初始宽度，拖过的宽度组件自己记住；`resizable = false` 关掉。`pending` 时保存按钮加载中、关不掉。`ask_before_close` 时 Esc、点遮罩、关闭按钮、取消只在这一帧的 `close_requested` 里给出原因：没改过就 `d.close()`，改过先弹确认。", @import("edit.zig"));
            site.example(g, "方向与宽度", "`side` 取 start、end（默认）、top、bottom；`size` 与 Dialog 同档，只管左右两侧的宽度，上下两侧的高度随内容。", @import("sides.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "筛选", "条件多、页面放不下时收进抽屉：改的是一份草稿，点确认（查看结果）时才生效，关掉就放弃；页脚里的“重置”排在取消、确认前面，确认按钮上写着已设几项。", @import("filters.zig"));
            site.example(g, "从表格的一行打开", "每一行的“编辑”记下是哪一行、复制一份草稿、打开抽屉；保存（confirmed）时写回表格，关掉就放弃。", @import("rows.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.drawer, "Drawer");
    site.propsTable(g, kit.resize_handle, "ResizeHandle");
}
