// 各种状态：今天固定在 2026-10-21（周三），截止日不同；完成了的按完成那天算
const kit = @import("kit");
pub const source = @embedFile("states.zig");

const today = "2026-10-21";
const rows = [_]struct { label: []const u8, due: []const u8, done: ?[]const u8 = null }{
    .{ .label = "还早", .due = "2026-11-04" },
    .{ .label = "快到期（2 个工作日内）", .due = "2026-10-23" },
    .{ .label = "今天到期", .due = today },
    .{ .label = "超时", .due = "2026-10-15" },
    .{ .label = "按时完成", .due = "2026-10-20", .done = "2026-10-19" },
    .{ .label = "超时完成", .due = "2026-10-14", .done = "2026-10-20" },
};

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    for (rows, 0..) |r, i| {
        _ = g.core.key(i);
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md } });
        defer row.end();
        _ = g.small(g.core.fmt("{s} · 截止 {s}", .{ r.label, r.due }), .{ .tone = .muted });
        _ = g.deadlineBadge(.{ .due = r.due, .done = r.done, .today = today }, .{});
    }
}
