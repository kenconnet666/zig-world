//! Combobox 输入选择页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/combobox（`zw ui diff combobox`）。
//!
//! 暂时不同：没有原生表单，“表单提交”是按钮拼出要提交的值；自定义匹配用“说明里放编号”代替 filter 函数。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "本地筛选与远程搜索", "默认本地筛选（文字或说明包含输入的文字，忽略大小写）。远程搜索写 `filter = false`：返回值的 `text_changed` 说输入变了，调用方停手后请求、只采用最后一次，按 `input_text` 换选项、配合 `loading`。", @import("combobox/cities.zig"));
            site.example(g, "自由输入、图标与状态", "`allow_custom_value` 允许输入选项里没有的文字：失焦时保留，值为 null、文字在 `input_text` 里。`icon`、`variant`、`radius` 与只读、不可用同其他输入框。", @import("combobox/freeform.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "表单提交与自定义匹配", "值是选中项的值（编号），不是输入框里显示的文字。编号、别名放在选项的 `description` 里，输入它也能匹配。`show_toggle = false` 去掉展开按钮；必填没选时把错误交给外面的 Field。", @import("combobox/submit.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "↓", "打开列表" },
        .{ "↓ / ↑ / PageDown / PageUp", "移动高亮；焦点留在输入框里" },
        .{ "Enter", "选中高亮的项，填进输入框并关闭" },
        .{ "Esc", "关闭列表；已经关闭时清空输入" },
        .{ "Home / End", "照常移动光标（不移动高亮）" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.combobox, "Combobox");
}
