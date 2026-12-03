//! Button 按钮页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/button（`zw ui diff button` 逐像素对照）。
//! 每个示例一个文件（`button/*.zig`：效果和源码同一份）。
//!
//! 和对面故意不同（记下）：导入那一行是 Zig 的（`const kit = @import("kit");`）；示例里的话题换成 Zig 的（基础用法卡片的文章标题）；没有“表单里的按钮与波纹”一节（桌面没有 HTML 表单的 submit / reset）；“链接按钮”里外部链接用系统浏览器打开（对面是新窗口），
//! 程序里的链接看返回值（对面是站内路由），话题换成 Zig 的地址。
//! 暂时不同（等组件做好再补）：
//! 按钮组外面的 Toolbar（方向键漫游）。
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
            site.example(g, "样式", "六种样式对应不同的强调程度：`solid` 最醒目，`link` 像文字链接，放在句子中间。", @import("button/variants.zig"));
            site.example(g, "色调", "六种色调与六种样式任意组合，和 Badge、Alert 等是同一套色调：`neutral` 用于不需要强调的操作（如“取消”），`danger` 用于删除这类破坏性操作，`info`、`success`、`warning` 用于和提示信息呼应的操作。", @import("button/tones.zig"));
            site.example(g, "尺寸", "`size` 对应主题的字号档位，内边距、图标随之按比例缩放；不写时继承所在文字的字号。IconButton 同样适用。", @import("button/sizes.zig"));
            site.example(g, "圆角", "`radius` 从直角到胶囊形，七档与 Badge、Card、输入框共用（对应主题的 radius，随字号缩放）；图标按钮写 `full` 是圆形。整个应用统一改在主题文件的 `button.radius`。", @import("button/radius.zig"));
            site.example(g, "不可用", "`disabled` 的按钮不能聚焦；需要说明原因时加 `focusable_when_disabled`，按钮仍能聚焦，悬停或聚焦时提示照常显示。", @import("button/disabled.zig"));
            site.example(g, "加载中", "加载中显示旋转指示，宽度不变，点击无效，焦点留在按钮上；很快完成的操作不会闪一下。", @import("button/loading.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "图标", "`icon` 在文字前，`icon_end` 在文字后；文字旁也可以放快捷键、计数。只有图标时用 IconButton，见下一节。", @import("button/with_icon.zig"));
            site.example(g, "图标按钮", "`IconButton` 宽高相等，默认 ghost 样式、中性色（一排图标不会满屏品牌色）；样式、色调、尺寸、圆角同 Button。没有文字，读屏名称是必填的第一个参数。", @import("button/icon_buttons.zig"));
            site.exampleWith(g, "关闭、清空与复制", "常用的几种按钮带好了图标与读屏名称，直接用。", @import("button/presets.zig"), presetsTable);
            site.example(g, "占满宽度", "`full_width` 让按钮占满容器宽度，并排的几个平分：登录框、底部的操作。", @import("button/full_width.zig"));
            site.example(g, "链接按钮", "去别处用 `linkButton` 而不是 Button 加点击：读屏念“链接”，外观同 Button。给了地址是外部链接：用系统浏览器打开、文字后有外链图标和读屏提示，右键能复制地址；地址写 `null` 的是程序里的链接，看返回值的 `clicked`。只有图标的链接用 `iconLinkButton`。", @import("button/links.zig"));
            site.example(g, "按钮组", "ButtonGroup 把相关的按钮连成一条：拆分按钮、翻页、缩放、对齐方式。组上写的 `variant`、`tone`、`size` 是组里按钮的默认值；`orientation = .vertical` 竖排。", @import("button/group.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.button, "Button / IconButton");
    site.propsTable(g, kit.button_group, "ButtonGroup");
}

/// 关闭、清空与复制一节说明下面的对照表（对面同一节的 details）
fn presetsTable(g: *kit.Gui) void {
    site.textTable(g, &.{ "组件", "说明" }, &.{
        &.{ "`closeButton`", "关掉对话框、提示条、标签；读屏名称“关闭”取语言包" },
        &.{ "`clearButton`", "清空输入框；TextField 的 `clearable` 用的就是它" },
        &.{ "`copyButton`", "复制一段文字：成功时换成对勾、读屏播报“已复制”；`copyButtonNamed` 自己给读屏名称" },
    });
}
