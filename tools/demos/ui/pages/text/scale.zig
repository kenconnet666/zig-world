const kit = @import("kit");
pub const source = @embedFile("scale.zig");

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .xl }, .raw = .{ .min_item_em = 18 } });
    defer grid.end();
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        inline for (.{ .xs, .sm, .md, .lg, .xl }) |size| {
            const row = g.flex(.{ .layout = .{ .align_items = .baseline, .gap = .md } });
            defer row.end();
            // 左边一列是档位名：固定宽度，右边的样例对齐
            _ = g.text("size=" ++ @tagName(size), .{ .size = .xs, .tone = .muted, .raw = .{ .width_em = 5 }, .layout = .{ .shrink = .off } });
            _ = g.text("界面里的文字 Typography", .{ .size = size });
        }
    }
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        inline for (.{ .light, .regular, .medium, .semibold, .bold }) |weight| {
            const row = g.flex(.{ .layout = .{ .align_items = .baseline, .gap = .md } });
            defer row.end();
            _ = g.text(@tagName(weight), .{ .size = .xs, .tone = .muted, .raw = .{ .width_em = 5 }, .layout = .{ .shrink = .off } });
            _ = g.text("季度营收 ¥1,280,000", .{ .weight = weight, .size = .lg });
        }
    }
}
