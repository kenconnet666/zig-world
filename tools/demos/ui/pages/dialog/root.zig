//! Dialog 对话框页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/dialog（`zw ui diff dialog`）。
//!
//! 和对面故意不同（记下）：作用域写法，确认的结果是这一帧的 `d.confirmed`，异步提交时调用方设 `pending`、完成后再关；
//! 正文里的“部门”“简介”用 TextField（对面是 Select、Textarea）。
//! 命令式的确认（Confirmer，同对面 useConfirm）在“确认操作”一节（同对面的示例）。
//! 暂时不同：“命令式与关闭的原因”（useDialog）、“进行中的任务”（Progress）两节；
//! 长内容只滚正文（ScrollArea）和 full 档；宽度档位用按钮组代替 ToggleGroup。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "编辑表单", "打开状态绑一个 `bool`；标题与 `description` 是对话框的读屏名称与描述。写了 `confirm` 页脚就有“取消 / 确认”，点确认这一帧 `d.confirmed` 为真、随后关闭；校验没过时调用方把它重新设成打开。打开时焦点落在第一个可聚焦的元素上，关闭后回到打开它的按钮。", @import("profile.zig"));
            site.example(g, "确认操作", "AlertDialog 用于不可撤销的操作：role alertdialog，焦点先落在取消上，点遮罩不关闭。确认要等接口时设 `pending`：确认按钮加载中、这期间关不掉，完成后再关。不想自己放对话框时用 `kit.Confirmer`：`ask` 问一句、`g.confirmHost` 弹出来、`take(票号)` 取结果；写了 `reason` 时多一个理由输入框，得到填的理由。", @import("confirm.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "宽度与页脚", "`size` 与页面宽度同档（xs–xl）。`d.footer()` 开页脚，里面的内容靠结束边排；要撑满一行时给它 `grow`。", @import("terms.zig"));
            site.example(g, "可以拖动", "`draggable` 时按住标题栏能把对话框挪开（核对数据时看后面被挡住的内容），拖到哪都不超出窗口，下次打开回到正中；标题栏上的关闭按钮照常点。位移用 `raw.translate_px`，不影响进场动画。", @import("draggable.zig"));
        }
    }
    site.keyboard(g, "打开时焦点落在写了 `input.autofocus` 的元素上，没有就是第一个可聚焦的元素。", &.{
        .{ "Tab / Shift+Tab", "在对话框里的可聚焦元素之间移动；页面其余部分不可操作（模态）" },
        .{ "Esc", "关闭对话框（AlertDialog 相当于取消），焦点回到打开它的元素" },
        .{ "Enter / Space", "按下聚焦的按钮；AlertDialog 打开时焦点在取消上，误按 Enter 不会执行" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.dialog, "Dialog / AlertDialog");
}
