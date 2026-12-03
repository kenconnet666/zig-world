//! CodeEditor 代码编辑器页：对照 vue-tsx-pro 文档站 input/CodeEditor（编辑 JSON 配置、工具栏与只读、键盘、属性表）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "编辑 JSON 配置", "文字是调用方的 `std.ArrayList(u8)`，第一个参数是读屏名称；高度由 `height_px` 给（默认 320）。`lang` 选高亮的语言（typescript 默认、json、zig、plain）。返回值是句柄：`changed` 这一帧改了，`goTo(行, 列)` 把光标移过去、滚到中间并聚焦。", @import("config.zig"));
    site.example(g, "工具栏与只读", "句柄的 `undo`、`redo` 给外面的按钮用（`canUndo`、`canRedo` 给不可用状态）；`insert` 在光标处插入一段，当作用户的修改（进撤销历史）。都在下一帧生效。`readonly` 的编辑器能选中、复制，不能改。", @import("toolbar.zig"));
    site.keyboard(g, "编辑区是读屏的 textbox。Tab 把焦点移出编辑器（不缩进）；焦点在编辑区里时：", &.{
        .{ "← / →（Ctrl 按词）", "按字移动光标；按住 Shift 扩展选区" },
        .{ "↑ / ↓", "到上一行、下一行的同一列（连续按时保持最初的列）" },
        .{ "PageUp / PageDown", "往上、往下翻一屏" },
        .{ "Home / End", "Home 先到缩进后的第一个字符、再按到行首；End 到行尾" },
        .{ "Ctrl+Home / Ctrl+End", "开头、末尾" },
        .{ "Enter", "换行并沿用本行的缩进" },
        .{ "Ctrl+Z / Ctrl+Y", "撤销 / 重做" },
        .{ "Ctrl+A / C / X / V", "全选、复制、剪切、粘贴" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.code_editor, "CodeEditor");
}
