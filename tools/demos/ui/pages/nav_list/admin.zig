// 后台导航：分组可以展开收起，含当前页的分组自动展开；项的末尾放计数
const kit = @import("kit");
pub const source = @embedFile("admin.zig");
const L = kit.lucide;

const Page = enum { home, orders_all, orders_refund, orders_invoice, products, inventory, customers, reports, settings };

fn item(g: *kit.Gui, current: *Page, page: Page, label: []const u8, icon: ?*const @TypeOf(L.house), end: ?[]const u8) void {
    const it = g.key(@intFromEnum(page)).navItemScope(label, .{ .icon = icon, .current = current.* == page });
    if (end) |text| _ = g.badge(text, .{ .radius = .full });
    if (it.end().clicked) current.* = page;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(Page, g.core.scopeId(0), .orders_all);
    var card = g.card(.{ .padding = .sm, .raw = .{ .width_px = 15 * 16 } });
    defer card.end();
    const nav = g.navList("后台", .{});
    defer nav.end();
    item(g, s, .home, "概览", &L.house, null);
    // 组里有当前页时自动展开（当前页由应用自己知道）
    if (g.navGroup("订单", .{ .icon = &L.shopping_cart, .current = switch (s.*) {
        .orders_all, .orders_refund, .orders_invoice => true,
        else => false,
    } })) |grp| {
        defer grp.end();
        item(g, s, .orders_all, "全部订单", null, "12");
        item(g, s, .orders_refund, "退款售后", null, "3");
        item(g, s, .orders_invoice, "发票", null, null);
    }
    if (g.navGroup("商品", .{ .icon = &L.package, .current = s.* == .products or s.* == .inventory })) |grp| {
        defer grp.end();
        item(g, s, .products, "商品列表", null, null);
        item(g, s, .inventory, "库存", null, null);
    }
    item(g, s, .customers, "客户", &L.users, null);
    item(g, s, .reports, "报表", &L.chart_line, null);
    item(g, s, .settings, "设置", &L.settings, null);
}
