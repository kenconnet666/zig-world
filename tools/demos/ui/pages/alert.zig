//! Alert 提示条页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/alert（`zw ui diff alert`）。
//!
//! 和对面故意不同（记下）：作用域写法，右侧的操作用 `a.action()` 开，关闭是这一帧的 `closed`；说明是一段文字（对面能放链接）。
//! 暂时不同（等组件做好再补）：关闭时的淡出（Alert、Banner 都是），关闭后焦点交给相邻元素。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "色调", "`tone` 决定颜色与默认图标，`icon` 可以换，`no_icon` 去掉。页面加载时就在的提示不打断读屏；操作后才出现的写 `live` 让读屏播报。", @import("alert/tones.zig"));
            site.example(g, "进行中、播报与尺寸", "操作后才出现的提示写 `live = .polite`（role status），读屏念完当前内容再念；错误等紧急信息用 `assertive`。`loading` 时图标换成加载指示，结果出来后换掉内容即可。`size` 是字号档位。", @import("alert/status.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "样式、操作与关闭", "`variant` 有 soft、surface、outline；`a.action()` 之后写的放在右侧，`loading` 时图标换成旋转指示，写了 `closable` 就有关闭按钮。", @import("alert/variants.zig"));
            site.example(g, "页面顶部的横幅", "系统维护、试用到期、只读模式这类整页都相关的消息用 `g.banner`：占满宽度、内容居中，`title` 是加粗的开头，`b.action()` 之后写的跟在正文后面（链接或小按钮）。`variant = .solid` 最醒目，用于必须先看到的消息；默认浅色底。写了 `closable` 才有关闭按钮：这一帧 `closed` 为真，调用方移除并记住“已关闭”。运行中才出现的写 `live`。", @import("alert/banner.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.alert, "Alert");
    site.propsTable(g, kit.banner, "Banner");
}
