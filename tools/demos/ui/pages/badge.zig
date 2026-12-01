//! Badge 标记页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/badge（`zw ui diff badge`）。
//!
//! 暂时不同（等做好再补）：可移除的标签没有淡出（点了就移掉）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "样式与色调", "`variant` 决定醒目程度：solid 实底最醒目，soft 浅底（默认），surface 浅底加描边，outline 只有描边；`tone` 是状态色调。每种组合在各主题下都满足对比度。", @import("badge/matrix.zig"));
            site.example(g, "尺寸、形状与图标", "`size` 改字号档位；`radius = .full` 是胶囊形，适合计数与在线状态；`icon` 放在文字前。", @import("badge/shapes.zig"));
            site.example(g, "表格里的状态", "状态列用胶囊形的 soft 标记：颜色区分状态，文字说明状态，不只靠颜色。`statusBadge` 的名字与色调取自状态映射，文字前一个同色的圆点（Badge 的 `dot`）。", @import("badge/in_context.zig"));
            site.example(g, "状态色点", "`statusDot` 比 Badge 轻，标出未读、新到、退回、图例。色调与 Badge 同名，`color` 给任意颜色；点本身就是信息时写 `label`，否则对读屏隐藏。", @import("badge/status_dots.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "状态映射", "`StatusMap` 把每种状态的名字、色调、图标与说明写在一处，枚举的顺序就是阶段的顺序（`order`）；`options()` 给筛选的下拉选项。", @import("badge/statuses.zig"));
            site.example(g, "Tag 标签", "`tag` 的外观选项与 Badge 相同；技能、分类、关键词这类成组出现的短文字用它。", @import("badge/tag_basic.zig"));
            site.example(g, "可移除的标签", "写了 `removable` 就有移除按钮，点了返回值的 `removed` 为真；按钮的读屏名称是“移除 + 标签文字”，`remove_label` 可以改。", @import("badge/tag_removable.zig"));
            site.example(g, "可选中的标签", "`tagToggle` 的整个标签是按钮（按下状态），点一下切换：没选中时有描边，选中时实底色、前面一个对勾（不只靠颜色），不写色调时用 accent。筛选条件这类一排可选的短文字用它；要“只能选一个”的分段控件用 ToggleGroup。", @import("badge/tag_selectable.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.badge, "Badge");
    site.propsTable(g, kit.tag, "Tag");
    site.propsTable(g, kit.status_dot, "StatusDot");
}
