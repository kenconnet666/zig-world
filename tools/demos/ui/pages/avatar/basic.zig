// 尺寸、后备内容（首字母、没有名字时的人像、图标）、色调
const kit = @import("kit");
const photos = @import("photos.zig");
pub const source = @embedFile("basic.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md, .wrap = .on } });
        defer row.end();
        _ = g.text("尺寸", .{ .size = .xs, .tone = .muted });
        inline for (.{ .xs, .sm, .md, .lg, .xl }) |s| {
            _ = g.avatar("林小满（" ++ @tagName(s) ++ "）", .{ .size = s, .image = photos.photo(0) });
        }
    }
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md, .wrap = .on } });
        defer row.end();
        _ = g.text("后备内容", .{ .size = .xs, .tone = .muted });
        _ = g.avatar("吴悠", .{});
        _ = g.avatar("Zhao Qing", .{});
        // 图片没加载出来：不给位图，显示首字母
        _ = g.avatar("陈默", .{});
        _ = g.avatar("", .{});
        _ = g.avatar("设计中心", .{ .radius = .md, .fallback_icon = &kit.lucide.building_2 });
    }
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md, .wrap = .on } });
    defer row.end();
    _ = g.text("色调", .{ .size = .xs, .tone = .muted });
    const tones = .{ .accent, .info, .success, .warning, .danger, .neutral };
    inline for (tones) |t| _ = g.avatar(@tagName(t), .{ .tone = t });
    inline for (tones) |t| _ = g.avatar(@tagName(t), .{ .tone = t, .variant = .solid });
}
