//! ZoomControls 缩放按钮页。图示和网页相同，按钮返回动作，视口保存变换状态。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "配合平移缩放视口", "`scale` 是当前比例，1 表示原大。`zoom_in`、`zoom_out` 交给视口按步长缩放；到达上限或下限时，将 `can_zoom_in`、`can_zoom_out` 设为 false。开启 `reset` 可点比例回到原大；`fit` 显示复位按钮，在此例中也会清除平移。Tab 进入工具栏，← → 在按钮间移动。拖动头像区域可平移，滚轮或捏合以指针或手势中心缩放。聚焦预览区后，方向键平移，+ 和 - 缩放，0 恢复初始视图。整组和按钮的读屏名称由 `labels` 替换，主题和 provider 可分别定制工具栏、图标按钮和比例。", @import("zoom_picture.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.zoom_controls, "ZoomControls");
}
