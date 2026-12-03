// 链接按钮：外观同 Button、读屏念“链接”；只有图标的链接用 iconLinkButton（页脚的文档、订阅、联系）。
// 给了地址的是外部链接：用系统浏览器打开，右键可复制地址；地址写 null 的是程序里的链接，看返回值的 clicked
const kit = @import("kit");
pub const source = @embedFile("links.zig");

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const head = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer head.end();
        _ = g.strong("还没有订单", .{});
        const p = g.paragraph(.{ .size = .sm, .tone = .muted });
        defer p.end();
        _ = g.text("新建第一张订单，或者先看看怎么批量导入。", .{});
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        _ = g.linkButton("新建订单", null, .{ .icon = &L.plus });
        _ = g.linkButton("导入指南", null, .{ .variant = .soft, .icon = &L.book_open });
        _ = g.linkButton("Zig 文档", "https://ziglang.org/documentation/master/", .{ .variant = .ghost, .icon_end = &L.arrow_right });
    }
    _ = g.separator(.{});
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md, .wrap = .on } });
        defer row.end();
        _ = g.small("© 2026 zig-world", .{ .tone = .muted });
        const icons = g.flex(.{ .layout = .{ .gap = .xs } });
        defer icons.end();
        _ = g.iconLinkButton("文档", &L.book_open, null, .{});
        _ = g.iconLinkButton("订阅", &L.rss, "https://ziglang.org/devlog/index.xml", .{});
        _ = g.iconLinkButton("视频教程", &L.video, "https://www.youtube.com/@ZigSHOWTIME", .{});
        _ = g.iconLinkButton("发邮件", &L.mail, "mailto:hi@example.com", .{});
    }
}
