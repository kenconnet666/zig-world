//! Autocomplete 自动完成页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/autocomplete（`zw ui diff autocomplete`）。
//!
//! 暂时不同：没有原生表单（name）；远程建议由调用方按返回值的 text_changed 防抖请求（对面是 load）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "邮箱后缀", "`text` 就是输入框里的文字，不选建议也行；要从固定的选项里选一个（值是选项的 value）时用 Combobox。建议可以随输入算出来，配 `filter = false` 不再本地过滤；没有可选的建议时不弹出列表。", @import("autocomplete/email.zig"));
            site.example(g, "对象数据、外观与状态", "建议可以是 `kit.ListOption(T)`：`label` 是填进输入框的文字，`description`、`icon`、`group` 照常显示在列表里。`variant`、`size`、`radius` 与其他输入框同一套；必填、出错、只读、不可用可以写在外面的 Field 上，也可以直接写在组件上。", @import("autocomplete/options.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "远程建议", "返回值的 `text_changed` 说输入变了：调用方停手 300 ms 后请求、只采用最后一次，配合 `filter = false` 和 `loading`（同 Combobox）。系统里还没有的名称直接写全称，提交时再建。", @import("autocomplete/remote.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "↓", "打开建议" },
        .{ "↑ / ↓", "在建议之间移动（焦点留在输入框里）" },
        .{ "Enter", "把高亮的建议填进来" },
        .{ "Esc", "关闭建议；已关闭时清空输入" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.combobox, "Autocomplete（参数同 Combobox）");
}
