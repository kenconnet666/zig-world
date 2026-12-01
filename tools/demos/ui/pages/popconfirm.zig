//! Popconfirm 气泡确认页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/popconfirm（`zw ui diff popconfirm`）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "移出成员", "触发器先建，把它的返回值传给 `popconfirm`（同 Popover）；返回值是这一帧的结果（confirm / cancel）。要等接口时写 `wait = true`：点确认不自动关，设 `pending` 时确认按钮加载中、取消暂不可用，成功后自己关；失败时保持打开，可以再试或取消，失败原因由调用方提示（这里用 Toast）。打开时焦点落在“取消”上，误按 Enter 不会执行。弹出层是 role alertdialog，以问题为名称、说明为描述。", @import("popconfirm/members.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "色调、图标与位置", "`tone` 决定图标与确认按钮的颜色，默认 warning，删除这类用 danger；`icon` 换图标，`no_icon` 不显示。`placement` 默认在上方，`arrow` 加指向触发器的箭头。点取消、点外面、按 Esc 时返回 cancel。后果严重、要多写几句或填理由的用 AlertDialog。", @import("popconfirm/variants.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.popconfirm, "Popconfirm");
}
