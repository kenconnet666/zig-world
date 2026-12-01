//! Progress 进度与加载页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/progress（`zw ui diff progress`）。
//!
//! 和对面故意不同（记下）：没有“加载条接上路由”的代码块（这边没有路由，控制器在换页的地方自己调）。
//! 暂时不同（等做好再补）：加载遮罩的 blur；加载条的光晕。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "进度条", "`value` 与 `max`（默认 100）算完成比例，超出时夹住；`tone` 表示状态。`label` 显示在上方，同时是进度条的名称；右侧默认是百分比，`value_label` 换成自己的文字（只是显示），读屏念的用 `value_text` 改，`show_value_label = false` 不显示。`bands` 是量表的用法（磁盘占用、配额、评分这类量出来的数）：值落在哪一段就用哪一段的色调，角色换成 meter。", @import("progress/bars.zig"));
            site.example(g, "环形与目标", "`shape = .circle` 是环形：中间显示数值，`label` 在下方，直径随 `size` 缩放，适合仪表盘与卡片里的完成率；不写 `value` 时一段弧一直转。`target` 是目标值：条上画一条竖线、环上画一道刻度，读屏念成“60%，目标 80%”。", @import("progress/rings.zig"));
            site.example(g, "旋转指示", "`spinner` 默认跟随所在文字的大小与颜色，旁边有文字时是装饰；单独出现时写 `label`（role status）。按钮的加载用 Button 的 `loading`。", @import("progress/spinners.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "加载遮罩", "`loadingOverlay` 盖住一块区域，内容保留在下面，外层带 a11y.busy；很快完成时不出现，出现后至少显示一会儿，淡入淡出。", @import("progress/overlay.zig"));
            site.example(g, "粗细与不确定进度", "`size` 跟字号档位缩放粗细，`radius` 改圆角；不写 `value` 是不确定进度，循环滑动。", @import("progress/shapes.zig"));
            site.example(g, "换页时的加载条", "`loadingBar` 是窗口顶部的一条细线，控制器加显示（同 Toaster）：`kit.LoadingBar` 是控制器，`start` 开始、`finish` 走满后淡出、`error` 变成危险色走满。不知道真实进度，所以先快后慢地涨，停在 90% 前等完成；`delay`（默认 0.2 秒）之内就完成的不显示。它只是视觉提示：读屏读到的是内容区域的 a11y.busy。示例把加载条放进了框里，平时它贴在窗口顶部。", @import("progress/loading_bar.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.progress, "Progress");
    site.propsTable(g, kit.spinner, "Spinner");
    site.propsTable(g, kit.loading_overlay, "LoadingOverlay");
}
