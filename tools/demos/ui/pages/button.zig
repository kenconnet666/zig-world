//! Button 按钮页：示例和 vue-tsx-pro 文档站 /components/button 同名的几节一致（截图并排比、zw ui compare 对照）。
//! 每个示例一个文件（`button/*.zig`：效果和源码同一份）。分两列（同对面写定的分法）：左边样式、色调、尺寸，
//! 右边不可用与加载中、图标按钮、按钮组；最后是 API。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "样式", "六种样式对应不同的强调程度：solid 最醒目（一组操作里最多一个），link 像文字链接、放在句子中间。", @import("button/variants.zig"));
            site.example(g, "色调", "六种色调和六种样式任意组合，和 Badge、Alert 是同一套色调。", @import("button/tones.zig"));
            site.example(g, "尺寸", "size 对应字号档位，内边距、图标随之按比例缩放；不写时继承所在文字的字号。IconButton 同样适用。", @import("button/sizes.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "不可用与加载中", "disabled 不能聚焦、点击无效；focusable_when_disabled 时仍可聚焦。加载中点击无效、读屏得知忙碌，转圈延迟 0.2 秒出现。", @import("button/disabled.zig"));
            site.example(g, "图标按钮", "IconButton 宽高相等，默认 ghost、中性色（一排图标不会满屏品牌色）；没有文字，读屏名称必填。", @import("button/icon_buttons.zig"));
            site.example(g, "按钮组", "ButtonGroup 把几个相关的按钮连成一条：相邻一侧没有圆角、边框叠成一条；组上写的外观是组里按钮的默认值。", @import("button/group.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.button, "Button / IconButton");
    site.propsTable(g, kit.button_group, "ButtonGroup");
}
