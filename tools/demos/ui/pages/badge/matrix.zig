// 样式 × 色调：一行一种样式、一列一种色调，第一列是样式名
const kit = @import("kit");
pub const source = @embedFile("matrix.zig");

const tones = [_]struct { kit.badge.Tone, []const u8 }{ .{ .neutral, "草稿" }, .{ .accent, "新功能" }, .{ .info, "处理中" }, .{ .success, "已完成" }, .{ .warning, "即将到期" }, .{ .danger, "已失败" } };

pub fn demo(g: *kit.Gui) void {
    const sa = g.scrollArea(.{ .axis = .x });
    defer sa.end();
    const grid = g.grid(.{ .layout = .{ .columns = .of(7), .tracks = .auto, .gap = .md, .row_gap = .sm, .align_items = .center, .justify = .start } });
    defer grid.end();
    inline for (.{ .solid, .soft, .surface, .outline }) |v| {
        _ = g.text(@tagName(v), .{ .size = .xs, .tone = .muted });
        for (tones, 0..) |t, i| {
            _ = g.core.key(@as(u64, i));
            _ = g.badge(t[1], .{ .variant = v, .tone = t[0] });
        }
    }
}
