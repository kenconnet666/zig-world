const kit = @import("kit");
pub const source = @embedFile("tones.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    inline for (.{ .neutral, .accent, .info, .success, .warning, .danger }) |t| {
        const row = g.flex(.{ .layout = .{ .gap = .md, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (.{ .solid, .soft, .surface, .outline, .ghost, .link }) |v| _ = g.button(@tagName(t), .{ .variant = v, .tone = t });
    }
}
