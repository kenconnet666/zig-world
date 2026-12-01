//! NumberField 数字输入框页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/number-field（`zw ui diff number_field`）。
//!
//! 和对面故意不同（记下）：格式是 decimals / min_decimals / percent / scale / unit（对面是 Intl.NumberFormat）；值是整数或浮点。
//! 暂时不同（等做好再补）：“精确数值”（Decimal / bigint）、“表单提交”、“数值区间”三节；相对输入里“三家门店一起改”（onRelative）；
//! 键盘说明表。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "输入时是普通文字，失焦或回车时解析、夹到 `min`–`max`、对齐到 `step`；解析不了时恢复原值，清空写回 `null`。没在编辑时按格式显示（千分位、`percent`、`unit`），也认中文输入法打出的全角数字。", @import("number_field/basic.zig"));
            site.example(g, "单位与缩放", "`suffix`、`prefix` 把单位放进输入框。值以元保存、按万元输入时写 `scale = 10_000`：显示与编辑都是万元，写回时换算回元；`min`、`max`、`step` 仍按值本身的单位。只读时不显示加减按钮。", @import("number_field/units.zig"));
            site.example(g, "相对的输入", "输入 `+=5`、`-=5`、`*=1.1`、`/=2` 按当前值算（同 Unity、Blender 的数值框），再夹到范围、对齐步长。", @import("number_field/relative.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "外观与状态", "外观同 TextField：`variant`、`size`、`radius`；减少、增加按钮不在 Tab 顺序里，按住时连续加减。", @import("number_field/appearance.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.number_field, "NumberField");
}
