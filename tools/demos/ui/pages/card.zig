//! Card 卡片页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/card（`zw ui diff card`）。
//!
//! 暂时不同（等做好再补）：装饰效果（tilt / spotlight / beam）——这一节的卡片照样排，只是没有光和倾斜。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "样式", "`variant` 有 surface（默认）、outline、elevated、ghost，颜色与阴影都取主题；可以在主题里统一改。", @import("card/variants.zig"));
            site.example(g, "页头与页脚", "按顺序开的 `c.header()`、`c.body()`、`c.footer()` 与正文之间有分隔线；不要的段省掉。", @import("card/sections.zig"));
            site.example(g, "页头的操作", "`extra` 在页头的结束边（“全部 ↗”、标记、按钮），和标题排在一行、放不下时换行，不用自己在页头里写两端对齐。", @import("card/extra.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "内边距与加载中", "`padding` 取间距档位；`loading` 时正文换成扫光的骨架（SkeletonText），`skeleton_lines` 改行数。", @import("card/loading.zig"));
            site.example(g, "装饰效果", "对面的 `effect`（tilt 跟着指针倾斜、spotlight 一团光跟着指针、beam 一段光沿边框流动）要径向渐变、遮罩和三维变换，这边还没做；卡片先照样排。", @import("card/effects.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.card, "Card");
}
