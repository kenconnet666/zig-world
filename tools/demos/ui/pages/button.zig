//! Button 按钮页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/button（`zw ui diff button` 逐像素对照）。
//! 每个示例一个文件（`button/*.zig`：效果和源码同一份）。
//!
//! 和对面故意不同（记下）：没有导入那一行（Zig 里组件都在 `kit` 下，示例源码开头就是 `const kit = @import("kit")`）；
//! 没有“表单里的按钮与波纹”（桌面没有 HTML 表单的 submit / reset）和“链接按钮”（没有路由和 a 元素）两节。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "一组操作里只有一个主要操作用默认的实底样式，其余按重要程度依次减弱；破坏性操作放在另一侧。", @import("button/basic.zig"));
            site.example(g, "样式", "六种样式对应不同的强调程度：solid 最醒目，link 像文字链接，放在句子中间。", @import("button/variants.zig"));
            site.example(g, "色调", "六种色调与六种样式任意组合，和 Badge、Alert 等是同一套色调：neutral 用于不需要强调的操作（如“取消”），danger 用于删除这类破坏性操作，info、success、warning 用于和提示信息呼应的操作。", @import("button/tones.zig"));
            site.example(g, "尺寸", "size 对应主题的字号档位，内边距、图标随之按比例缩放；不写时继承所在文字的字号。IconButton 同样适用。", @import("button/sizes.zig"));
            site.example(g, "不可用", "disabled 的按钮不能聚焦；需要说明原因时加 focusable_when_disabled，按钮仍能聚焦，悬停或聚焦时提示照常显示。", @import("button/disabled.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "图标按钮", "IconButton 宽高相等，默认 ghost 样式、中性色（一排图标不会满屏品牌色）；样式、色调、尺寸、圆角同 Button。没有文字，读屏名称是必填的第一个参数。", @import("button/icon_buttons.zig"));
            site.example(g, "按钮组", "ButtonGroup 把相关的按钮连成一条：拆分按钮、翻页、缩放、对齐方式。组上写的 variant、tone、size 是组里按钮的默认值。", @import("button/group.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.button, "Button / IconButton");
    site.propsTable(g, kit.button_group, "ButtonGroup");
}
