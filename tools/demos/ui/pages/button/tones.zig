// 六种色调 × 六种样式：第一行是样式名，每行开头是色调名
const kit = @import("kit");
pub const source = @embedFile("tones.zig");

const tones = .{
    .{ .neutral, "取消" },
    .{ .accent, "确定" },
    .{ .info, "详情" },
    .{ .success, "完成" },
    .{ .warning, "注意" },
    .{ .danger, "删除" },
};
const variants = .{ .solid, .soft, .surface, .outline, .ghost, .link };

pub fn demo(g: *kit.Gui) void {
    const grid = g.grid(.{ .layout = .{ .columns = .of(variants.len + 1), .gap = .sm, .align_items = .center, .justify_items = .start } });
    defer grid.end();
    _ = g.small("", .{});
    inline for (variants) |v| _ = g.small(@tagName(v), .{ .tone = .muted });
    inline for (tones) |t| {
        _ = g.small(@tagName(t[0]), .{ .tone = .muted });
        inline for (variants) |v| _ = g.button(t[1], .{ .tone = t[0], .variant = v });
    }
}
