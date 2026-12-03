//! Slider 滑块页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/slider（`zw ui diff slider`）。
//!
//! 和对面故意不同（记下）：值是 `*f32`，松手的提交是返回值的 `committed`（对面是 onValueCommit）；没有表单提交（name）。
//! 暂时不同（等组件做好再补）：“价格区间与刻度”（范围选择、marks）、“竖排的均衡器”两节。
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
        }
        {
            const col = site.column(g);
            defer col.end();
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
