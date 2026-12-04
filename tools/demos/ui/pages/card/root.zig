//! Card 卡片页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/card（`zw ui diff card`）。
//!
//! 暂时不同：tilt 只放大、不做三维倾斜（等 Viewport 的离屏贴图）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "样式", "`variant` 有 surface（默认）、outline、elevated、ghost，颜色与阴影都取主题；可以在主题里统一改。", @import("variants.zig"));
            site.example(g, "页头与页脚", "按顺序开的 `c.header()`、`c.body()`、`c.footer()` 与正文之间有分隔线；不要的段省掉。", @import("sections.zig"));
            site.example(g, "页头的操作", "`extra` 在页头的结束边（“全部 ↗”、标记、按钮），和标题排在一行、放不下时换行，不用自己在页头里写两端对齐。", @import("extra.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "内边距与加载中", "`padding` 取间距档位；`loading` 时正文换成扫光的骨架（SkeletonText），`skeleton_lines` 改行数。", @import("loading.zig"));
            site.example(g, "装饰效果", "`effect`：spotlight 一团光跟着指针、靠近边框处把边框点亮；tilt 悬停时稍稍浮起、带跟随指针的高光（三维倾斜还没做）；beam 一段品牌色到紫色的光沿边框循环流动。光是盖在内容上的装饰层：不占排版、不接收指针、读屏看不到；减少动态效果时不放大、流光不动。", @import("effects.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.card, "Card");
}
