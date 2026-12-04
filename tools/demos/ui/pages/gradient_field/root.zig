//! GradientField 渐变页：章节、示例内容同 vue-tsx-pro 文档站 /components/gradient-field（`zw ui diff gradient_field`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "颜色随寿命", "颜色是 `0xRRGGBBAA`，透明的地方露出棋盘格。拖动色标改位置（越过别的色标时重新排序），双击渐变条加一个色标（颜色取渐变在那一点的颜色）。`committed` 在一次操作结束时为真。", @import("lifetime.zig"));
    site.keyboard(g, "色标是 role slider，读屏念位置和颜色；聚焦的色标就是下面正在编辑的那个。", &.{
        .{ "← / →", "挪位置（step，按住 Shift 十倍）" },
        .{ "Home / End", "挪到两端" },
        .{ "Delete / Backspace", "删掉这个色标（至少留一个）" },
        .{ "Insert", "在这个和下一个色标中间加一个" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.gradient_field, "GradientField");
}
