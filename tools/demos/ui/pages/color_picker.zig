//! ColorPicker 取色器页：章节、顺序和示例内容同 vue-tsx-pro 文档站 /components/color-picker（`zw ui diff color_picker`）。
//!
//! 暂时不同：没有吸管（对面在 Chromium 里有，从屏幕上取色；这边平台层还不能取屏幕像素）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "按钮配色", "值是 `0xRRGGBBAA`，拖动时实时写回；内部按 HSV 记着，拖到灰色、黑色时色相不丢。色相、不透明度是 Slider，轨道画成渐变；`alpha = false` 去掉不透明度。输入框按 HEX、RGB、HSL 显示，写任何 CSS 颜色都认，回车或失焦写回。`presets` 是预设，最近使用的颜色在同一个界面的取色器之间共用。表单里要一个输入框时用 ColorField，点色块弹出的就是它。", @import("color_picker/button.zig"));
    site.keyboard(g, "色板是 role slider，读屏念“饱和度 80%，明度 45%”；预设与最近使用的每一格是按钮，名称是颜色值，选中的标为按下。", &.{
        .{ "← / →", "在色板上：降低、提高饱和度（按住 Shift 一次 10%）" },
        .{ "↓ / ↑", "在色板上：降低、提高明度" },
        .{ "← / → / Home / End", "在色相、不透明度滑块上：同 Slider" },
        .{ "Enter", "在输入框里：按当前文字解析颜色并写回" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.color_picker, "ColorPicker");
}
