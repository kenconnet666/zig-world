// 技能标签与各种样式
const kit = @import("kit");
pub const source = @embedFile("tag_basic.zig");

const L = kit.lucide;

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .wrap = .on } });
        defer row.end();
        _ = g.text("技能", .{ .size = .xs, .tone = .muted });
        _ = g.tag("TypeScript", .{ .icon = &L.code_xml });
        _ = g.tag("设计系统", .{ .icon = &L.palette, .tone = .accent });
        _ = g.tag("PostgreSQL", .{ .icon = &L.database, .tone = .info });
        _ = g.tag("移动端", .{ .icon = &L.smartphone, .tone = .success });
        _ = g.tag("国际化", .{ .icon = &L.globe, .tone = .warning });
    }
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .wrap = .on } });
    defer row.end();
    _ = g.text("样式", .{ .size = .xs, .tone = .muted });
    inline for (.{ .solid, .soft, .surface, .outline }) |v| _ = g.tag(@tagName(v), .{ .variant = v, .tone = .accent });
    _ = g.tag("胶囊形", .{ .radius = .full, .tone = .neutral });
    _ = g.tag("size=sm", .{ .size = .sm, .tone = .neutral, .variant = .surface });
}
