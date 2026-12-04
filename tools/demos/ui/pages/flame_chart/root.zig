//! FlameChart 火焰图页：vue-tsx-pro 没有对应的组件，章节按本库文档站的写法（示例、属性表）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "一帧的计时", "每段是名字、开始、耗时（毫秒）、嵌套深度和所在的泳道；泳道上下排，块里按深度一行。颜色按名字取六种浅底（同名的段同色），也可以按段给 `tone`。`budget` 是预算线。滚轮以指针为中心缩放、拖动平移、双击复原；悬停看耗时与自身耗时，点一段选中。", @import("frame.zig"));
    site.example(g, "按类别、和上一帧对比", "段写了 `category` 时同类同色（按第一次出现的顺序轮着取六种色调，不撞色），图例列出各类，点一项藏起那一类。`compare` 给基准帧的段（按泳道、深度、名字对上）：慢了一成以上的段描危险色边、快了一成以上的描成功色边，悬停时提示框写比基准多了多少。图能用 Tab 聚焦：+ / − 以中间为中心缩放，← / → 平移，0 复原。", @import("compare.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.flame_chart, "FlameChart");
}
