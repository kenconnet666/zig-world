//! Timeline 时间线页：章节、顺序、分栏（两列，下面一节占满一行）和示例内容同 vue-tsx-pro 文档站 /components/timeline（`zw ui diff timeline`）。
//!
//! 暂时不同（等做好再补）：操作记录里的字段差异用文字和静态表格拼（还没有 FieldCompare），头像都是首字母（还没有图片头像）。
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
                site.example(g, "审批流转记录", "流程的流转事件每条一项：`actor` 是处理人，标题写在哪个节点做了什么，处理结果按种类换 `icon` 与 `tone`（同意、退回、催办、超时自动处理），意见写在 `description`，附件做成链接。`newest_first` 新的在前，项按显示的顺序写。", @import("timeline/approval.zig"));
            }
            {
                const col = site.column(g);
                defer col.end();
                site.example(g, "订单进度", "每项一个节点（圆点或 `icon`）与标题、时间、说明；`pending` 是还在进行中的最后一项。", @import("timeline/order.zig"));
                site.example(g, "版本记录：左右交替、小一号", "`alternate` 让事件左右交替排布，`tone` 给节点着色，`size` 小一号；容器窄时自动排回一侧。", @import("timeline/releases.zig"));
            }
        }
        site.example(g, "操作记录：操作人、字段差异、收起", "项写 `actor` 是操作人，显示在时间前面（带首字母头像）；改了哪些字段写在项的内容里，长的内容（完整的对比表、附件、原文）放 `c.details()`，项里一个“查看详情”的按钮点开才建。`max_visible` 只显示最新的几项，其余收起在“展开其余 N 条”后面，按钮在旧的那一端（新的在前时在最后），展开后变成“收起”。", @import("timeline/change_log.zig"));
    }
    site.apiHeading(g);
    site.propsTable(g, kit.timeline, "Timeline");
}
