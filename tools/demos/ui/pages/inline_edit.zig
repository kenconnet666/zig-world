//! InlineEdit 原地编辑页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/inline-edit（`zw ui diff inline_edit`）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "标题与备注", "值是 `*std.ArrayList(u8)`，保存后才写回；文字是一个按钮，读屏念“名称，当前值”，右边的笔在悬停、聚焦时出现。`multiline` 时编辑用 Textarea，Ctrl + Enter 保存；空着时显示 `placeholder`。失去焦点默认也保存（`submit_on_blur`）。", @import("inline_edit/task.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "保存要请求后端", "`deferred` 时返回值的 `submit` 是草稿：请求期间传 `pending`，转圈、不能再改；失败时传 `err`，留在编辑状态、下面写出原因，值不改；成功时自己写回值。没有改动时保存等于取消，不交出草稿。", @import("inline_edit/save.zig"));
        }
    }
    site.keyboard(g, "保存、取消后焦点回到文字上。", &.{
        .{ "Enter / F2", "在文字上：开始编辑" },
        .{ "Enter", "单行：保存（多行时是换行）" },
        .{ "Ctrl + Enter", "多行：保存" },
        .{ "Esc", "取消，回到原来的值" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.inline_edit, "InlineEdit");
}
