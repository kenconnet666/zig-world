//! Popover 弹出框页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/popover（`zw ui diff popover`）。
//!
//! 和对面故意不同（记下）：触发器先建、浮层按它的返回值开关（立即模式），不是把属性展开到触发器上（没有 mergeProps）；
//! 提示里放快捷键用 `tooltipScope`。
//! “自己算位置”一节用内核的 `ui.floating.computePlacement`（对面导出 computePlacement / anchorFloating / autoUpdate，
//! 这边贴着节点定位由内核做，组件库只露出纯函数）。
//! 暂时不同（等组件做好再补）：分享链接的输入框只读（等 TextField 按对面重写）；资料卡的链接写在段落里跟着文字折行（等段落里的链接）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "Popover", "写在触发器后面，传触发器的返回值和打开状态：点击开关、`arrow` 画箭头。打开时焦点移进去，点外面、Esc 关闭，焦点回到触发器；`p.close()` 从里面关。弹出层是 role dialog，名称默认取触发器的文字。", @import("popover/share.zig"));
            site.example(g, "Tooltip", "给图标按钮补一句用途和快捷键。指针停一会儿显示，在一排按钮上移动时不用每次都等；键盘聚焦立即显示，Esc 隐藏。提示里要放快捷键时用 `tooltipScope`，触发器自己要有名称，提示里不放可交互的内容。", @import("popover/toolbar.zig"));
            site.example(g, "自己算位置", "定位规则是一个纯函数 `ui.floating.computePlacement`：给锚点的矩形、浮层的大小和边界，返回左上角、最后落在哪一侧、箭头的位置与可用高度，不碰节点树。想要的一侧放不下换对侧，都放不下选空间大的一侧，再沿边缘挪回边界里。贴着节点的浮层不用自己算：写 `layout.placement`，排版时内核按同一个函数放。", @import("popover/compute.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "HoverCard", "悬停或聚焦链接时弹出一张富内容卡片：可以移到卡片上，卡片里能放按钮（键盘 Tab 进入）。卡片只是预览，里面的信息在别处也要能拿到——触屏没有悬停。", @import("popover/profile.zig"));
            site.example(g, "位置与箭头", "`placement` 是边加对齐，共 12 种；空间不够时自动翻到另一边、贴着视口平移。`arrow` 显示指向触发器的小箭头。", @import("popover/placements.zig"));
            site.example(g, "显示的时机", "Tooltip 的 `delay` 是指针停多久才显示（默认 0.5 秒），工具栏这类连续的按钮可以设成 0；`disabled` 时只有触发器。HoverCard 的 `delay` / `close_delay` 分别控制打开与离开后关闭的等待。", @import("popover/timing.zig"));
        }
    }
    site.keyboard(g, "焦点离开 HoverCard 的触发器与卡片时卡片关闭；Tooltip 不可交互，焦点不会进入提示。", &.{
        .{ "Enter / Space", "Popover 的触发器：打开或关闭；打开后焦点移到第一个可聚焦元素（写了 autofocus 的优先）" },
        .{ "Tab", "聚焦 Tooltip 的触发器时立即显示提示；聚焦 HoverCard 的触发器时打开卡片，再按 Tab 进入卡片" },
        .{ "Esc", "关闭弹出层或隐藏提示；Popover 关闭后焦点回到触发器" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.popover, "Popover");
    site.propsTable(g, kit.tooltip, "Tooltip");
    site.propsTable(g, kit.hover_card, "HoverCard");
}
