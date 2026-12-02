// 三种显示时机都使用同一段内容；隐藏或显示滚动条不会改变文字宽度。
const kit = @import("kit");
pub const source = @embedFile("types.zig");
const text = "浮层滚动条不占位，出现和消失都不会改变内容宽度。可用滚轮和键盘滚动，也可以拖动滑块或点轨道翻页。读屏能查询可见比例，或把视口滚到指定位置。";

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .gap = .md }, .raw = .{ .min_item_em = 11.43 } });
    defer grid.end();
    inline for (.{ kit.scroll_area.Type.hover, kit.scroll_area.Type.scroll, kit.scroll_area.Type.always }, .{ "指针在上面或正在滚动时显示（默认）", "只在滚动时显示，停下后淡出", "内容超出时一直显示" }) |mode, desc| {
        var card = g.key(@tagName(mode)).card(.{ .padding = .sm });
        defer card.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        g.code("type=\"" ++ @tagName(mode) ++ "\"", .{});
        _ = g.small(desc, .{ .tone = .muted });
        const area = g.scrollArea(.{ .type = mode, .hide_delay_ms = 600, .raw = .{ .height_px = 144 }, .a11y = .{ .role = .region, .label = @tagName(mode) } });
        defer area.end();
        _ = g.text(text ++ text ++ text, .{ .size = .sm, .layout = .{ .padding = .{ .right = .md } } });
    }
}
