//! FlameChart 火焰图页：vue-tsx-pro 没有对应的组件，章节按本库文档站的写法（示例、属性表）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "一帧的计时", "每段是名字、开始、耗时（毫秒）、嵌套深度和所在的泳道；泳道上下排，块里按深度一行。颜色按名字取六种浅底（同名的段同色），也可以按段给 `tone`。`budget` 是预算线。滚轮以指针为中心缩放、拖动平移、双击复原；悬停看耗时与自身耗时，点一段选中。", @import("frame.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.flame_chart, "FlameChart");
}
