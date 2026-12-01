// 包着真实内容：内容照常排版但看不见，占位正好是内容的大小；delay 让几块骨架依次扫过
const kit = @import("kit");
pub const source = @embedFile("wrapping.zig");

const stagger = kit.skeleton.stagger;
const State = struct { loading: bool = true };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    _ = g.switch_("加载中", &s.loading, .{});
    // 最宽 24rem（卡片字号 14px：24 × 16 / 14 em）
    var card = g.card(.{ .raw = .{ .max_width_em = 24.0 * 16.0 / 14.0 } });
    defer card.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .md, .align_items = .center } });
        defer row.end();
        {
            const sk = g.skeletonScope(s.loading, .{ .shape = .circle });
            defer sk.end();
            _ = g.avatar("Ada Lovelace", .{});
        }
        const info = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer info.end();
        {
            const sk = g.skeletonScope(s.loading, .{});
            defer sk.end();
            _ = g.text("Ada Lovelace", .{ .weight = .semibold });
        }
        const sk = g.skeletonScope(s.loading, .{ .delay = stagger });
        defer sk.end();
        _ = g.text("分析机程序员 · 伦敦", .{ .size = .sm, .tone = .muted });
    }
    const gap = g.flex(.{ .layout = .{ .direction = .column, .margin = .{ .top = .md } } });
    defer gap.end();
    const sk = g.skeletonScope(s.loading, .{ .delay = 2 * stagger });
    defer sk.end();
    g.prose("为巴贝奇的分析机写下了计算伯努利数的算法，被认为是世界上第一段程序。", .{});
}
