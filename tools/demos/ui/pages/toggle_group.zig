//! ToggleGroup 分段控件页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/toggle-group（`zw ui diff toggle_group`）。
//!
//! 和对面故意不同（记下）：项自己说是单选（option）还是开关（toggle）。
//! 暂时不同（等做好再补）：选中底色滑过去的动画；字形预览里的斜体和两端对齐（内核还没有斜体和 justify）、下划线与删除线同时开。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "视图切换", "`option` 是单选的一项，绑一个值；`required` 时至少保留一项（分段控件）。`icon` 放在文字前；选中项是 accent 的浅底加描边。", @import("toggle_group/views.zig"));
            site.example(g, "多选的字形", "`toggle` 是开关的一项，绑一个 bool，每一项各自按下或弹起。只有图标的项写 `icon_only`，名称只给读屏。", @import("toggle_group/format.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "竖排与不可用", "`orientation = .vertical` 竖排，键盘改用 ↑↓。放进 Field 时沿用 Field 的不可用、只读；单项可以单独不可用。", @import("toggle_group/vertical.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "Tab", "整组只占一个 Tab 位置，进来时落在已按下（或第一个）的项上" },
        .{ "→ / ↓ / ← / ↑", "按排列方向在组内移动焦点，到头后循环；不改变选择" },
        .{ "Home / End", "移到第一项 / 最后一项" },
        .{ "Enter / Space", "按下或弹起聚焦的项；required 的单选组不能把唯一按下的项弹起" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.toggle_group, "ToggleGroup");
}
