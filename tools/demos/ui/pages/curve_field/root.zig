//! CurveField 曲线页：章节、示例内容同 vue-tsx-pro 文档站 /components/curve-field（`zw ui diff curve_field`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "大小随寿命", "拖动关键帧改形状（左右不越过相邻的帧），空处双击加一帧，右键删一帧。值拖动中实时写回，`committed` 在松手、按键、加删时为真一次，适合存盘或记进撤销。没给 `y_min` / `y_max` 时纵轴按关键帧自动定，拖动期间冻住不跳。", @import("lifetime.zig"));
    site.keyboard(g, "关键帧按顺序各占一个 Tab 位置，读屏念它的坐标。Tab 在帧之间走。", &.{
        .{ "← / →", "挪横坐标（x_step，按住 Shift 十倍）" },
        .{ "↑ / ↓", "挪纵坐标（y_step，按住 Shift 十倍）" },
        .{ "Delete / Backspace", "删掉这一帧（至少留一帧）" },
        .{ "Insert", "在这一帧和下一帧中间加一帧" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.curve_field, "CurveField");
}
