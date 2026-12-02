//! Empty 空状态与结果页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/empty（`zw ui diff empty`）。
//!
//! 暂时不同（等做好再补）：结果页的图标没有“一笔画出”；“试试 button”的链接不跳转。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "空状态", "列表、表格、搜索结果没有内容时用 `empty`：说清楚为什么空、接下来能做什么；`size` 跟字号档位缩放，下拉选项里用 sm。", @import("empty/empties.zig"));
            site.example(g, "结果", "`result` 是提交、支付这类操作后的整块反馈：`tone` 决定图标与颜色；作用域里先是说明之后的内容，`r.action()` 之后是操作。", @import("empty/results.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "403、404、500", "`status` 给出常见出错页的图标、色调与状态码，标题、说明取语言包，显式写的优先：403 补一句缺的是什么权限，比通用的说明更有用。状态码只是装饰，读屏念标题。", @import("empty/statuses.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.empty, "Empty");
    site.propsTable(g, kit.result, "Result");
}
