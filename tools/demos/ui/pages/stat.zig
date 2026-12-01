//! Stat 统计数值页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/stat（`zw ui diff stat`）。
//!
//! 暂时不同（等做好再补）：实时指标里的迷你柱状图是示例自己拼的（还没有 Sparkline）；卡片的 loading 用骨架文字拼；
//! 余额、下载数用 f64（对面是 Decimal、bigint）；网格没有 balanced（变化量一节对面是 2 × 2，这边是 3 + 1）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "Stat 只是内容，放进 Card、Grid 里组合。`decimals`、`min_decimals`、`percent`、`scale` 控制格式：金额以元给出、按万元显示时写 `scale = 10000` 并配 `unit = \"万元\"`。读屏按“名称：数值”成对朗读，图标对读屏隐藏。", @import("stat/basic.zig"));
            site.example(g, "变化量", "`change` 默认按百分比显示，上升为成功色、下降为危险色；成本、耗时这类越低越好的指标写 `invert_change`。变化量是绝对数时写 `change_absolute`。", @import("stat/change.zig"));
            site.example(g, "数值变化", "数值变化时从旧值滚动到新值（AnimatedNumber），读屏只读终值。下方的迷你趋势是示例自己拼的最近 12 次取值，装饰性、对读屏隐藏。", @import("stat/live.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "AnimatedNumber 单独使用", "值变化时从旧值滚到新值，等宽数字不抖动。格式同 Stat（小数位、百分比、缩放、`signed` 带符号）；中间帧按终值的小数位取整。`trend` 按正负着色；`prefix`、`suffix` 放在数字前后。", @import("stat/numbers.zig"));
            site.example(g, "一排指标", "`statGroup` 把几个 Stat 排成一排，按宽度换行（每个至少 9rem），同一行里之间一条竖线。超时、缺漏这类要引起注意的数写 `tone = .danger`，数值换成危险色。", @import("stat/group.zig"));
            site.example(g, "加载中", "`loading` 时数值与变化量换成骨架，一道光带从起始边扫过，指标名照常显示。骨架对读屏隐藏，外层带 a11y.busy；很快完成的加载不出现骨架。", @import("stat/loading.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.stat, "Stat");
    site.propsTable(g, kit.animated_number, "AnimatedNumber");
}
