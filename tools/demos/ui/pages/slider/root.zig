//! Slider 滑块页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/slider（`zw ui diff slider`）。
//!
//! 和对面故意不同（记下）：值是 `*f32` / `*[2]f32`，松手的提交是返回值的 `committed`（对面是 onValueCommit）；没有表单提交（name），
//! 最后一节叫“松手提交与不可用”。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "播放器", "`value_text` 是读屏念的值（“1:12 / 4:05”）。← → 按 `step` 走，Page Up / Page Down 按 `big_step`（默认十分之一），Home / End 到两端；点轨道任意位置直接跳过去并接着拖。", @import("player.zig"));
            site.example(g, "价格区间与刻度", "值是 `[2]f32`（[低, 高]）时选一个范围：两个滑块各自可聚焦、不能交叉，读屏名称后面加上“最小值”“最大值”，`value_texts` 是各自念的值。`marks` 是刻度；拖动时实时写回，返回值的 `committed` 在松手时为真，适合去查询接口。", @import("price.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "竖排的均衡器", "`orientation = .vertical`：↑ 增大、↓ 减小，底端是最小值，轨道长 10em。值是 f32：需要精确小数或超大整数的输入用 NumberField。", @import("equalizer.zig"));
            site.example(g, "松手提交与不可用", "拖动过程中值一直在变，返回值的 `committed` 只在松手（或键盘改完）时为真，适合保存到服务端。Field 的 `disabled` 交给里面的滑块。", @import("form.zig"));
        }
    }
    site.keyboard(g, "滑块是 role slider，占一个 Tab 位置。", &.{
        .{ "→ / ↑", "加一个 step" },
        .{ "← / ↓", "减一个 step" },
        .{ "PageUp / PageDown", "加减一个 big_step（默认是范围的十分之一）" },
        .{ "Home / End", "到最小值 / 最大值" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.slider, "Slider");
}
