//! TagsInput 标签输入页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/tags-input（`zw ui diff tags_input`）。
//!
//! 暂时不同：没有原生表单（name）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "输入与建议", "回车、逗号或分号加一个标签（`delimiters` 可以改），粘贴时自动拆开，重复的不加；输入框空着时退格删掉最后一个。给了 `items` 就有建议列表；`allow_custom_value = false` 只能从建议里选。值是 `kit.TagList`，文字由它持有。", @import("tags_input/tags.zig"));
            site.example(g, "异步建议", "`input_text` 拿到输入框的文字，按返回值的 `text_changed` 请求建议；`filter = false` 不再本地过滤，`loading` 时建议列表显示加载中。", @import("tags_input/remote.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "上限、图标与状态", "`max` 限制个数，满了以后输入框不再接受新的标签。`icon`、`variant`、`size`、`radius` 与其他输入框同一套；只读时标签不能移除。失焦时输入框里没确认的文字默认加成标签，`accept_on_blur = false` 时留在框里。", @import("tags_input/states.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "Enter / , / ;", "把输入的文字加成标签（有建议列表且高亮了一项时，加入或移除那一项）" },
        .{ "Backspace", "输入框空着时删掉最后一个标签" },
        .{ "↓ / ↑", "有建议列表时移动高亮" },
        .{ "Esc", "关闭建议列表" },
        .{ "Tab", "标签的移除按钮在 Tab 顺序里，可以逐个删除" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.tags_input, "TagsInput");
}
