// 可以拖动的对话框：核对数据时把它挪开，看后面被挡住的表格；按住标题栏拖，不超出窗口，下次打开回到正中
const kit = @import("kit");
pub const source = @embedFile("draggable.zig");

pub fn demo(g: *kit.Gui) void {
    const open = g.state(bool, g.core.scopeId(0), false);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .align_items = .start } });
    defer col.end();
    if (g.button("核对付款信息", .{ .variant = .outline }).clicked) open.* = true;
    _ = g.small("打开后按住标题栏拖动", .{ .tone = .muted });
    var d = g.dialog("付款信息", open, .{ .draggable = true }) orelse return;
    defer d.end();
    {
        var info = g.descriptions(.{ .columns = 1, .size = .sm });
        defer info.end();
        info.text("收款单位", "华辰精密机械有限公司", .{});
        info.text("开户行", "招商银行上海张江支行", .{});
        info.text("账号", "6214 8301 2233 4455", .{});
        info.text("金额", "¥128,000.00", .{});
    }
    d.footer();
    if (g.button("确认无误", .{}).clicked) d.close();
}
