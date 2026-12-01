// 四种样式放在同一块有底色的舞台上对比：outline 没有底色、ghost 连边框也没有，在白底上看不出区别
const kit = @import("kit");
pub const source = @embedFile("variants.zig");

const variants = [_]struct { kit.card.Variant, []const u8 }{
    .{ .surface, "表面色加描边（默认）：页面上最常见的卡片" },
    .{ .outline, "只有描边、没有底色：放在有底色的区域里" },
    .{ .elevated, "浮起的表面加阴影：可点击、可拖动的卡片" },
    .{ .ghost, "没有边框与底色：只用来分组与留白" },
};

pub fn demo(g: *kit.Gui) void {
    const stage = g.flex(.{ .layout = .{ .direction = .column, .padding = .{ .all = .lg } }, .look = .{ .background = .surface_alt, .radius = .{ .all = .lg } } });
    defer stage.end();
    const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 11 } });
    defer grid.end();
    for (variants, 0..) |v, i| {
        _ = g.core.key(@as(u64, i));
        var c = g.card(.{ .variant = v[0] });
        defer c.end();
        _ = g.strong(@tagName(v[0]), .{});
        g.prose(v[1], .{ .size = .sm, .tone = .muted });
    }
}
