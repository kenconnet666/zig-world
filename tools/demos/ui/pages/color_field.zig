//! ColorField 颜色输入页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/color-field（`zw ui diff color_field`）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "品牌配色", "值是 `0xRRGGBBAA`，点色块弹出取色器，拖动时实时写回；`presets` 是取色器里的预设（这里是品牌色板），`alpha = false` 去掉不透明度。外观、Field 关联与 TextField 相同。", @import("color_field/brand.zig"));
            site.example(g, "格式与透明度", "能输入任何 CSS 颜色，失焦或回车时规范成 #hex；写不成颜色时标为出错、值不变，失焦后恢复。", @import("color_field/formats.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "外观与状态", "`variant`、`size`、`radius` 与其他输入框同一套；Field 上的 `required`、`err`、`readonly`、`disabled` 交给里面的 ColorField。值可以是 `?u32`：空着时输入框是空的、标为出错。", @import("color_field/states.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "Enter", "在文字输入框里：按当前文字解析颜色并写回；解析不了时恢复原值" },
        .{ "Enter / Space", "在色块上：打开取色器（键盘操作见 ColorPicker）；Esc 关上，焦点回到色块" },
        .{ "Tab", "色块与文字输入框各占一个 Tab 位置" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.color_field, "ColorField");
}
