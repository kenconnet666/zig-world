const kit = @import("kit");
pub const source = @embedFile("headings.zig");

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .xl }, .raw = .{ .min_item_em = 20 } });
    defer grid.end();
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        _ = g.heading(1, "H1 页面标题", .{});
        _ = g.heading(2, "H2 一节", .{});
        _ = g.heading(3, "H3 小节", .{});
        _ = g.heading(4, "H4 段落标题", .{});
        _ = g.heading(5, "H5 卡片标题", .{});
        _ = g.heading(6, "H6 最小的标题", .{});
    }
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        // 文档结构与视觉层级分开：级别要连续，字号用 size 改
        _ = g.heading(2, "账户设置", .{ .size = .lg });
        g.prose("H2 但用 lg 字号：放在卡片里不至于太大。", .{ .tone = .muted });
        _ = g.heading(3, "安全与登录", .{});
        g.prose("修改密码、管理已登录的设备。", .{ .tone = .muted });
        _ = g.heading(3, "危险操作", .{ .tone = .danger });
        g.prose("注销账户后数据不可恢复。", .{ .tone = .muted });
    }
}
