//! CommandPalette 命令面板页：章节、顺序、两列的分法同 vue-tsx-pro 文档站 /components/command-palette（`zw ui diff command_palette`）。
//!
//! 和对面故意不同：“任意数据”一节的邮箱放在选项的说明里（过滤认说明，对面是自定义 filter 函数）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "命令与页面", "选项按 `group` 分组，可以带图标、说明、不可用。焦点一直在输入框里：↑ ↓ 移动高亮，Enter 执行，Esc 关闭。`hotkey` 默认是 Ctrl+K（本站的搜索占用了），这里换成 Ctrl+J。", @import("commands.zig"));
            site.example(g, "远程搜索", "与 Combobox 相同的写法：`input_text` 拿到输入去服务端查，`filter = false` 表示 `items` 就是结果、不再本地过滤；查询期间 `loading` 为 true，列表里是骨架行。晚到的旧请求要自己丢掉。", @import("remote.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "任意数据", "后端数据换成 `kit.ListOption(T)`：值、文字、说明和分组（说明也能搜，这里姓名、邮箱都能搜）；`trigger = false` 用自己的按钮打开（把 open 设成 true），`hotkey = .{}` 不注册快捷键。", @import("people.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "Ctrl+K", "打开或关闭面板（hotkey，默认 Ctrl+K；输入框里也生效）" },
        .{ "↓ / ↑", "移动高亮，焦点留在输入框里" },
        .{ "PageDown / PageUp", "按一屏移动高亮" },
        .{ "Enter", "执行高亮的一项，随后关闭面板" },
        .{ "Esc", "关闭面板，焦点回到打开它的元素" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.command_palette, "CommandPalette");
}
