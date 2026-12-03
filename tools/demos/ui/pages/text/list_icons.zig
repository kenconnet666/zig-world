// 功能清单：图标代替圆点；项可以逐项换图标与颜色。size、gap 调字号与间距
const kit = @import("kit");
pub const source = @embedFile("list_icons.zig");

const Plan = struct { name: []const u8, price: []const u8, features: []const struct { []const u8, bool } };

const plans = [_]Plan{
    .{ .name = "专业版", .price = "¥39 / 月", .features = &.{ .{ "不限项目数", true }, .{ "100 GB 存储", true }, .{ "版本历史 30 天", true }, .{ "单点登录", false } } },
    .{ .name = "团队版", .price = "¥99 / 人 / 月", .features = &.{ .{ "专业版的全部功能", true }, .{ "共享空间与权限", true }, .{ "版本历史 1 年", true }, .{ "单点登录", true } } },
};

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const grid = g.grid(.{ .layout = .{ .gap = .md }, .raw = .{ .min_item_em = 14.0 * 16.0 / 15.0 } });
    defer grid.end();
    for (plans, 0..) |p, k| {
        _ = g.core.key(k);
        var c = g.card(.{});
        defer c.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
        defer col.end();
        {
            const head = g.flex(.{ .layout = .{ .direction = .column } });
            defer head.end();
            _ = g.strong(p.name, .{ .size = .lg });
            _ = g.text(p.price, .{ .tone = .muted, .size = .sm });
        }
        var l = g.list(.{ .icon = &L.check, .icon_tone = .success, .gap = .sm, .size = .sm });
        defer l.end();
        for (p.features) |f| {
            const it = l.item(if (f[1]) .{} else .{ .icon = &L.minus, .icon_tone = .muted });
            defer it.end();
            _ = g.text(f[0], .{ .tone = if (f[1]) .inherit else .muted });
        }
    }
}
