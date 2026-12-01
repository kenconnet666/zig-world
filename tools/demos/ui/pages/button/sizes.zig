const kit = @import("kit");
pub const source = @embedFile("sizes.zig");

pub fn demo(g: *kit.Gui) void {
    const row = g.flex(.{ .layout = .{ .gap = .md, .wrap = .on, .align_items = .center } });
    defer row.end();
    inline for (.{ .xs, .sm, .md, .lg, .xl }) |s| _ = g.button(@tagName(s), .{ .size = s, .icon = &kit.lucide.plus });
    inline for (.{ .xs, .sm, .md, .lg, .xl }) |s| _ = g.iconButton("设置", &kit.lucide.settings, .{ .size = s, .variant = .soft });
}
