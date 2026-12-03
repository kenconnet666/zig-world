//! Text 文字与列表页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/text。
//! 每个示例一个文件（`text/*.zig`：效果和源码同一份）。
//!
//! 暂时不同：没有“行内元素”表；字重没有 light；标题没有 anchor；“截断与换行”里对面的 Paragraph 写成 g.text
//!（段落的行内排版还不支持多行截断和 pretty / balance）。
//! 故意不同：链接一节里的外部链接换成 Zig 的地址、用系统浏览器打开。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "字号与字重", "`size` 对应主题的字号档位，`weight` 对应字重；不写时继承上下文，`small` 默认 xs，`strong` 默认 semibold。", @import("text/scale.zig"));
            site.example(g, "色调", "`tone` 取主题的文字色，与 Button、Badge 的色调同名：neutral 是正文色，muted 用于次要说明，其余是品牌色与提示色的文字色，在每套主题下都通过对比度检查。", @import("text/tones.zig"));
            site.example(g, "截断与换行", "`truncate` 单行省略，`line_clamp` 限制行数；`wrap` 的 pretty 避免最后一行只剩一个字，balance 让标题各行长度均衡。", @import("text/overflow.zig"));
            site.example(g, "列表：无序、有序与嵌套", "正文里的列表：`list` 是圆点，`orderedList` 是编号，`start` 是第一个编号；嵌套的列表紧贴上一项。`gap` 改项与项之间的间距。界面里的列表（待办、通知）用 ItemList。", @import("text/lists.zig"));
            site.example(g, "图标代替圆点", "`icon` 让每项前面画一个图标（功能清单的对勾），`icon_tone` 改颜色；项的 `icon` 逐项覆盖。图标是装饰，读屏照常念“列表，几项”。", @import("text/list_icons.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "行内语义", "一个元素一个组件，读屏认得语义；各自什么时候用见各函数的说明。", @import("text/inline.zig"));
            site.example(g, "链接", "`link` 默认带下划线（WCAG 1.4.1：正文里的链接不能只靠颜色区分）；导航这类上下文明确的地方可以 `underline = .hover` 或 none。给了 `url` 是外部链接：用系统浏览器打开，带图标，读屏会念出“在浏览器中打开”。按钮样式的链接用 linkButton。", @import("text/links.zig"));
            site.example(g, "标题", "`heading(1…6, …)` 是六级标题，默认字号依次减小；级别要连续，视觉层级用 `size` 单独改。", @import("text/headings.zig"));
            site.example(g, "编号与数字", "`mono` 用等宽字体（编号、件号），`numeric` 用等宽数字（金额、计数）：上下对齐、变化时不跳动。表格的单元格默认就是等宽数字。", @import("text/numeric.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.text, "Text / Strong / Small");
    site.propsTable(g, kit.heading, "Heading");
    site.propsTable(g, kit.link, "Link");
    site.propsTable(g, kit.list, "List / OrderedList");
    site.propsTable(g, kit.abbr, "Abbr");
    site.propsTable(g, kit.blockquote, "Blockquote");
}
