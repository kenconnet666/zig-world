// 角标：未读计数（超过 max 显示“99+”、0 时不显示）、小圆点、头像右下角的在线状态
const kit = @import("kit");
const photos = @import("photos.zig");
pub const source = @embedFile("indicators.zig");

const State = struct { unread: u32 = 8 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .lg, .wrap = .on } });
        defer row.end();
        {
            const ind = g.indicator(.{ .count = s.unread });
            defer ind.end();
            _ = g.iconButton("通知", &kit.lucide.bell, .{ .variant = .surface });
        }
        {
            const ind = g.indicator(.{ .count = 120, .max = 99, .tone = .accent });
            defer ind.end();
            _ = g.iconButton("收件箱", &kit.lucide.inbox, .{ .variant = .surface });
        }
        {
            const ind = g.indicator(.{ .count = 0, .show_zero = true, .tone = .neutral });
            defer ind.end();
            _ = g.iconButton("待办", &kit.lucide.list_todo, .{ .variant = .surface });
        }
        {
            const ind = g.indicator(.{ .dot = true, .tone = .warning, .label = "有新回复" });
            defer ind.end();
            _ = g.iconButton("评论", &kit.lucide.message_circle, .{ .variant = .surface });
        }
        if (g.button("来一条消息", .{ .size = .sm, .variant = .soft }).clicked) s.unread += 1;
        if (g.button("全部已读", .{ .size = .sm, .variant = .ghost, .disabled = s.unread == 0 }).clicked) s.unread = 0;
    }
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .lg, .wrap = .on } });
    defer row.end();
    _ = g.text("在线状态", .{ .size = .xs, .tone = .muted });
    for (0..4) |i| {
        _ = g.core.key(@as(u64, i));
        const ind = g.indicator(.{
            .dot = true,
            .tone = if (i == 3) .neutral else if (i == 2) .warning else .success,
            .placement = .bottom_end,
            .overlap = .circular,
            .label = if (i == 3) "离线" else if (i == 2) "忙碌" else "在线",
        });
        defer ind.end();
        _ = g.avatar(photos.members[i].name, .{ .size = .lg, .image = photos.photo(i) });
    }
}
