const kit = @import("kit");
pub const source = @embedFile("sizes.zig");

const sizes = .{ .xs, .sm, .md, .lg, .xl };

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (sizes) |s| _ = g.button(@tagName(s), .{ .size = s, .icon = &kit.lucide.plus });
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (sizes) |s| _ = g.button(@tagName(s), .{ .size = s, .variant = .outline, .tone = .neutral });
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (sizes) |s| _ = g.iconButton("设置（" ++ @tagName(s) ++ "）", &kit.lucide.settings, .{ .size = s, .variant = .soft });
    }
}
