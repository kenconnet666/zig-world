const kit = @import("kit");
pub const source = @embedFile("variants.zig");

pub fn demo(g: *kit.Gui) void {
    const row = g.flex(.{ .layout = .{ .gap = .md, .wrap = .on, .align_items = .center } });
    defer row.end();
    inline for (.{ .solid, .soft, .surface, .outline, .ghost, .link }) |v| _ = g.button(@tagName(v), .{ .variant = v });
}
