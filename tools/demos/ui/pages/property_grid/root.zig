//! PropertyGrid 属性面板页：章节、示例内容同 vue-tsx-pro 文档站 /components/property-grid（`zw ui diff property_grid`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "灯光的属性", "`fields` 是普通数据（能从引擎的组件、着色器参数生成）：数、开关、文字、枚举、向量、颜色、列表、对象、几种之一（`variant`，换种类时留下共有的字段）、JSON。可选字段没写时名字淡一点，设回 `default` 时去掉这个键；没写的一组设置（阴影）先点“添加”。返回值是这一帧的修改（路径和更新），`property.apply` 把它落到值上。自己的种类（这里的贴图）是 `custom`，编辑器经 `propertyGridWith` 的 Renderer 给，也能嵌在列表、对象里。多选时用 `Value.merge` 把几个值合成一个（不一样的地方是 `mixed`，显示“多个值”），修改套到每一个上，相对输入各算各的。", @import("light.zig"));
    site.example(g, "检查器：一个组件一节", "编辑器的检查器把每个组件放进可以收起的一节，标题栏结束边是去掉它的按钮；节里是这个组件的 PropertyGrid。普通结构体用 `propertyGridOf`：描述在编译期生成（标签、范围写在 `T.property`），改动直接写回结构体。", @import("inspector.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.property_grid, "PropertyGrid");
}
