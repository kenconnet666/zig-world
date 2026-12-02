//! NumberField 数字输入框页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/number-field（`zw ui diff number_field`）。
//!
//! 和对面故意不同（记下）：格式是 decimals / min_decimals / percent / scale / unit（对面是 Intl.NumberFormat）；值是整数或浮点。
//! 原生页使用 Zig 数值绑定。网页的 Decimal / bigint、HTML 表单提交和 onRelative 的批量业务示例另见参考页。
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
            site.example(g, "数值区间", "两个数字框绑定一对值，任一端可以为 `null`（不限）。两端都填了、起比止大时自动对调。范围、格式、单位和外观两端共用；组以 Field 标签为名称，两个框各自念“最小值”“最大值”。", @import("number_field/range.zig"));
        }
    }
    site.keyboard(g, "两个端点分别接受键盘焦点。加减按钮跳过 Tab 顺序，指针按住时连续加减。", &.{
        .{ "↑ / ↓", "加减一个 step" },
        .{ "PageUp / PageDown", "加减一个 big_step" },
        .{ "Home / End", "到 min / max（有设时）" },
        .{ "Enter", "按当前输入格式化并写回" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.number_field, "NumberField");
    site.propsTable(g, kit.number_range_field, "NumberRangeField");
}
