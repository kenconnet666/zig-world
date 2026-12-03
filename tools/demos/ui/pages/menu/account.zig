// 账户菜单：触发器是 UserButton；应用里的页面是普通项，帮助文档是链接项（系统浏览器打开），不可用的项方向键跳过
const kit = @import("kit");
pub const source = @embedFile("account.zig");

const L = kit.lucide;
const State = struct { signed_out: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    if (g.menu(g.userButton("林小满", .{}), .{})) |m| {
        defer m.end();
        m.groupLabel("xiaoman@example.com");
        _ = m.item("个人资料", .{ .icon = &L.user_round });
        _ = m.item("外观设置", .{ .icon = &L.palette });
        _ = m.item("账单（团队版可用）", .{ .icon = &L.credit_card, .disabled = true });
        m.separator();
        _ = m.linkItem("帮助文档", "https://ziglang.org/documentation/", .{ .icon = &L.book_open });
        if (m.item("退出登录", .{ .icon = &L.log_out, .tone = .danger })) s.signed_out = true;
    }
    _ = g.small(if (s.signed_out) "已退出登录（示例）" else "链接项交给系统打开地址：浏览器地址右端有外链图标", .{ .tone = .muted });
}
