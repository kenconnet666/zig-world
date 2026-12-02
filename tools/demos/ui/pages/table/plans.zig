//! 行列标题、题注和只有图标的单元格。
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("plans.zig");

pub fn demo(g: *kit.Gui) void {
    const tb = g.table(.{ .columns = 4, .caption = "三档套餐的功能对比，价格按年付折算", .a11y = .{ .label = "套餐对比" } });
    defer tb.end();
    g.tableHeaderCell("功能", .{});
    g.tableHeaderCell("免费版", .{ .text = .{ .@"align" = .center } });
    {
        const h = g.tableHeaderCellScope("团队版", .{ .layout = .{ .align_items = .center, .justify = .center, .gap = .xs }, .a11y = .{ .label = "团队版 推荐" } });
        defer h.end();
        _ = g.text("团队版", .{});
        _ = g.badge("推荐", .{ .tone = .accent, .radius = .full });
    }
    g.tableHeaderCell("企业版", .{ .text = .{ .@"align" = .center } });
    const rows = [_][4][]const u8{
        .{ "成员数", "3", "50", "不限" },
        .{ "存储空间", "5 GB", "200 GB", "2 TB" },
        .{ "单点登录（SSO）", "不包含", "不包含", "包含" },
        .{ "操作审计", "不包含", "包含", "包含" },
        .{ "专属客服", "不包含", "不包含", "包含" },
        .{ "价格（每月）", "¥0", "¥299", "¥1,999" },
    };
    for (rows) |r| {
        g.tableHeaderCell(r[0], .{ .scope = .row });
        for (r[1..]) |v| {
            const yes = std.mem.eql(u8, v, "包含");
            const mark = yes or std.mem.eql(u8, v, "不包含");
            const c = g.tableCell(.{ .layout = .{ .align_items = .center }, .a11y = .{ .label = if (mark) v else null } });
            defer c.end();
            if (mark) g.icon(if (yes) &kit.lucide.check else &kit.lucide.minus, .{}) else _ = g.text(v, .{});
        }
    }
}
