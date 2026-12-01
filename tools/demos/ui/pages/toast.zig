//! Toast 通知页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/toast（`zw ui diff toast`）。
//!
//! 和对面故意不同（记下）：控制器是 `kit.Toaster`（普通结构体），操作是按钮文字、点了哪条在 `g.toaster` 的返回值里，
//! onClose 是事件队列 `nextClosed`；没有 promise（先 loading、完成后用同一个 key 换成结果）；时长用秒。
//! 暂时不同（等做好再补）：“叠成一摘”开关（stack）、最多条数用 Select（对面 NumberField）、滑动关闭、F8、键盘说明表。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "应用里建一次控制器 `kit.Toaster`（普通结构体，哪里都能调），放一个 `g.toaster` 显示区域，然后在任意位置 `show`。每条通知就是 Alert：图标、标题、正文、操作、关闭按钮都一样；点了哪条的操作在 `g.toaster` 的返回值里。默认 5 秒后消失，指针停在上面、焦点在里面时暂停。", @import("toast/basic.zig"));
            site.example(g, "常驻与更新", "`duration` 为无穷大时不自动消失，`closable = false` 去掉关闭按钮——问题解决前一直提醒。`update(id, …)` 把同一条通知换成新的内容，计时按新的 `duration` 重新开始；`icon` 换掉按色调选的图标。", @import("toast/persistent.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "位置与剩余时间", "`placement` 是视口的六个位置；`progress` 在底部显示剩余时间，暂停时一起停；`max` 限制同时显示的条数，更早的先排队、不计时。`Toaster.init(gpa, .{ .duration })` 改默认的显示时长。", @import("toast/layout.zig"));
            site.example(g, "快捷方法、同 key 只留一条、关闭事件", "`success` / `error` / `warning` / `info` / `loading` 第一个参数是标题；`error` 默认读屏立即播报，`loading` 不自动消失。写了 `key` 的通知只有一条：同一个 key 再显示时换掉原来那条并重新计时；先 `loading`，完成后 `success` 原地换成结果。`nextClosed()` 取到关闭事件，里面有原因（到时还是被关掉）。", @import("toast/shortcuts.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.toast, "Toaster");
}
