//! Accordion 手风琴页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/accordion（`zw ui diff accordion`）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "常见问题", "`item` 是单开的一项（绑一个 ?T），一次只展开一项，再点可以收起（`collapsible`）；标题是 heading 里的按钮，↑ ↓ 在标题之间移动，Home / End 到两端。", @import("accordion/faq.zig"));
            site.example(g, "单个展开区域", "`collapsible` 是触发器加 `collapse`：触发器先建，把它的返回值传进来，点它开关、标上展开状态；箭头用 `look.rotate` 翻过来。", @import("accordion/disclosure.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "多开", "`toggle` 是多开的一项（绑一个 bool），每项独立展开；标题前可以放图标、后面放计数；`heading_level` 按所在页面的大纲选。", @import("accordion/settings.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.accordion, "Accordion");
    site.propsTable(g, kit.collapsible, "Collapse");
}
