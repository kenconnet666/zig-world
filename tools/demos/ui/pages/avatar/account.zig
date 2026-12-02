// 账号菜单的触发器：顶栏里是头像 + 名字的胶囊，侧栏底部是带一行说明的整行，空间紧时只剩头像；点开是账号菜单
const kit = @import("kit");
const photos = @import("photos.zig");
pub const source = @embedFile("account.zig");

const State = struct { signed_out: bool = false };

fn accountMenu(g: *kit.Gui, s: *State, trigger: anytype, placement: kit.menu.Placement) void {
    const m = g.menu(trigger, .{ .placement = placement }) orelse return;
    defer m.end();
    m.groupLabel("xiaoman@example.com");
    _ = m.item("个人资料", .{ .icon = &kit.lucide.user_round });
    _ = m.item("外观设置", .{ .icon = &kit.lucide.palette });
    m.separator();
    if (m.item("退出登录", .{ .icon = &kit.lucide.log_out, .tone = .danger })) s.signed_out = true;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const me = photos.members[0].name;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md, .wrap = .on } });
        defer row.end();
        accountMenu(g, s, g.userButton(me, .{ .image = photos.photo(0) }), .bottom_start);
        accountMenu(g, s, g.userButton(me, .{ .image = photos.photo(0), .compact = true }), .bottom_start);
    }
    {
        // 侧栏宽 16rem（网页的根字号 16px）
        var c = g.card(.{ .padding = .sm, .raw = .{ .width_px = 256 } });
        defer c.end();
        accountMenu(g, s, g.userButton(me, .{ .image = photos.photo(0), .description = "采购部 · 管理员" }), .top_start);
    }
    _ = g.small(if (s.signed_out) "已退出登录" else "顶栏、只剩头像、侧栏底部三种写法", .{ .tone = .muted });
}
