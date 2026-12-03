//! Checkbox 复选、单选与开关页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/checkbox（`zw ui diff checkbox`）。
//!
//! 和对面故意不同（记下）：组的写法是 Zig 的（复选组每项绑自己的 bool、单选组绑 `*T`，没有 items / toOption / name）；
//! 没有原生 input 和表单提交，“必选与出错”用按钮代替 submit。
//! 暂时不同（等组件做好再补）：开关的轨道里放图标、loading（云端同步那一行）；“统一定制”一节（等 Slider、Rating、ToggleGroup）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "复选框", "单个复选框绑一个 `bool`；一组用 `checkboxGroup` 包起来，组上的 `disabled`、`readonly`、`invalid` 传给每一项。全选框部分勾选时写 `indeterminate`，读屏念“部分选中”。放进 Field 时关联标签、说明与错误。", @import("checkbox/permissions.zig"));
            site.example(g, "选项来自数据", "选项来自字典、接口时循环生成，不用一个个写。`description` 显示在文字下方；单独的复选框、单选也能写。", @import("checkbox/items.zig"));
            site.example(g, "卡片外观", "组上写 `card`：每个选项是一张卡片，整块可点，选中时边框与底色换成色调色（`tone`），组里的每一项都跟着（单项也能写 `card`）。横排时按宽度分列。`end` 放在结束边（价格、标记）。", @import("checkbox/cards.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "开关", "Switch 是立即生效的设置（需要提交才生效的用 Checkbox）。只放开关、不显示文字时，用 `a11y.label` 给读屏名称。", @import("checkbox/settings.zig"));
            site.example(g, "单选", "单选组绑一个值（枚举、整数都行）：Tab 只停在选中项，方向键在组内移动并选中，同原生 radio。说明写在 `description`，价格这类放在结束边的写 `end`；`orientation = .horizontal` 横排。", @import("checkbox/shipping.zig"));
            site.example(g, "必选与出错", "提交时才检查：Field 的 `required` 标出必填，`err` 让整组标红并显示错误；单个复选框（同意条款）同样包在 Field 里显示错误。", @import("checkbox/validation.zig"));
        }
    }
    site.keyboard(g, "角色、勾选状态和键盘由界面内核给（对面是原生 input）；样式自己画。", &.{
        .{ "Space", "复选框、开关：切换勾选" },
        .{ "↓ / → / ↑ / ←", "单选组里：移到下一个 / 上一个选项并选中，到头绕回（整组一个 Tab 位置）" },
        .{ "Tab", "复选框、开关各占一个 Tab 位置；单选组只停在已选（或第一个）选项上" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.choice, "Checkbox / Radio / Switch");
    site.propsTable(g, kit.choice.Group, "CheckboxGroup / RadioGroup");
    site.propsTable(g, kit.field, "Field");
}
