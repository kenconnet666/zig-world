//! DeadlineBadge 时限标记页：章节、顺序、分列和示例内容同 vue-tsx-pro 文档站 /components/deadline-badge（`zw ui diff deadline_badge`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "状态", "`due` 是截止日。还早是中性色；剩下的工作日不多于 `soon`（默认 2）和今天到期是警示色；超时是危险色。写了 `done` 按完成那天算，显示按时或超时完成。悬停看截止日，读屏也会念。演示固定了 `today`，业务以服务器日期为准时也这样传。", @import("states.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "待办列表", "最常见的用法：列表每条的结束边（ItemList 的 `trailing()`）放一个时限标记，超时、快到期的一眼看出来；已完成的写 `done`，显示按时还是超时完成。", @import("todos.zig"));
        }
        {
            const col = site.wideColumn(g);
            defer col.end();
            site.example(g, "开始日加工作日、节假日", "`start` + `workdays` 算截止日。工作日按范围里提供的 `kit.WorkCalendar`（`g.provide`，带上法定节假日与调休补班），没给时只按周末；算法见 `deadlineOf`。", @import("calendar.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.deadline_badge, "DeadlineBadge");
}
