//! Toast 通知页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/toast（`zw ui diff toast`）。
//!
//! 和对面故意不同（记下）：控制器是 `kit.Toaster`（普通结构体），操作是按钮文字、点了哪条在 `g.toaster` 的返回值里，
//! onClose 是事件队列 `nextClosed`；没有 promise（先 loading、完成后用同一个 key 换成结果）；时长用秒。
//! 最多条数用 Select（对面 NumberField）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "应用里建一次控制器 `kit.Toaster`（普通结构体，哪里都能调），放一个 `g.toaster` 显示区域，然后在任意位置 `show`。每条通知就是 Alert：图标、标题、正文、操作、关闭按钮都一样；点了哪条的操作在 `g.toaster` 的返回值里。默认 5 秒后消失，指针停在上面、焦点在里面、窗口切到后台时暂停；横向滑动可以关掉。", @import("basic.zig"));
            site.example(g, "常驻与更新", "`duration` 为无穷大时不自动消失，`closable = false` 去掉关闭按钮——问题解决前一直提醒。`update(id, …)` 把同一条通知换成新的内容，计时按新的 `duration` 重新开始；`icon` 换掉按色调选的图标。", @import("persistent.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "位置、叠放与剩余时间", "`placement` 是视口的六个位置；`stack` 叠成一摞，悬停或聚焦时展开；`progress` 在底部显示剩余时间，暂停时一起停；`max` 限制同时显示的条数，更早的先排队、不计时。`Toaster.init(gpa, .{ .duration })` 改默认的显示时长。", @import("layout.zig"));
            site.example(g, "快捷方法、同 key 只留一条、关闭事件", "`success` / `error` / `warning` / `info` / `loading` 第一个参数是标题；`error` 默认读屏立即播报，`loading` 不自动消失。写了 `key` 的通知只有一条：同一个 key 再显示时换掉原来那条并重新计时；先 `loading`，完成后 `success` 原地换成结果。`nextClosed()` 取到关闭事件，里面有原因（到时还是被关掉）。", @import("shortcuts.zig"));
        }
    }
    site.keyboard(g, "通知区域的新通知由读屏自动念出，焦点不会被抢走；按 F8 才进入区域。", &.{
        .{ "F8", "有通知时焦点跳到通知区域；区域里有焦点时计时暂停" },
        .{ "Tab / Shift+Tab", "在通知的操作、关闭按钮之间移动" },
        .{ "Esc", "关闭焦点所在的通知，焦点交给相邻的通知，没有时回到进入区域之前的位置" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.toast, "Toaster");
}
