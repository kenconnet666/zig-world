//! Breadcrumbs 面包屑与步骤条页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/breadcrumbs（`zw ui diff breadcrumbs`）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "面包屑", "最后一项是当前页，不是链接；前面各级点了返回它的位置。路径太长时 `max_items` 把中间几级收进菜单（同 Radix Themes），不会把布局撑乱。", @import("breadcrumbs/paths.zig"));
            site.example(g, "下单流程", "`current` 是当前步骤的序号；写了 `navigable` 时已完成的步骤可以点回去。已完成的显示对勾，各步的状态另有读屏文字；图标可以自定义，`status` 改写某一步的状态（出错的一步）。", @import("breadcrumbs/checkout.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "竖排与出错", "`orientation = .vertical` 适合说明文字长的流程，步骤之间有竖的连接线；`status = .error` 标出出错的步骤，`disabled` 的步骤不能点。", @import("breadcrumbs/deploy.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.breadcrumbs, "Breadcrumbs");
    site.propsTable(g, kit.steps, "Steps");
}
