//! Code 代码页：对照 vue-tsx-pro 文档站 base/Code（行内代码、代码块、换行与复制、增删与折叠、嵌在外框里、属性表）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "行内代码", "句子里的命令、文件名、标识符用 `g.code`：等宽字体、浅底，在段落里长了能折行。文案写在数据里时用 `g.codeText`：反引号里的是行内代码，不用拆成多个节点；只认成对的反引号，不是 Markdown。", @import("basic.zig"));
            site.example(g, "代码块", "`g.codeBlock` 的高亮器是内置的（zig、typescript、json），同步出结果；`line_numbers` 行号，`highlight_lines` 强调的行（“2,6”“4-5”），有标题时复制按钮在标题栏里。", @import("block.zig"));
            site.example(g, "换行与复制", "长行默认横向滚动，`wrap` 改成自动换行；`copyable = false` 去掉复制按钮。", @import("options.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "增删与折叠", "`added_lines`、`removed_lines` 标出新增与删除的行；长代码写 `max_lines`，超出的部分折叠，底部的按钮展开或收起。", @import("diff.zig"));
            site.example(g, "嵌在外框里", "`flush` 去掉代码块自己的边框、圆角和底色，放进卡片、标签页这类已经有外框的容器。", @import("flush.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.code, "Code");
    site.propsTable(g, kit.code_block, "CodeBlock");
}
