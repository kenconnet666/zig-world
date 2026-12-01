// 字号、胶囊与计数、图标
const kit = @import("kit");
pub const source = @embedFile("shapes.zig");

const L = kit.lucide;

fn row(g: *kit.Gui, label: []const u8) @import("ui").Scope(kit.flex) {
    const r = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .wrap = .on } });
    _ = g.text(label, .{ .size = .xs, .tone = .muted });
    return r;
}

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const r = row(g, "字号");
        defer r.end();
        inline for (.{ .xs, .sm, .md, .lg }) |s| _ = g.badge("size=" ++ @tagName(s), .{ .size = s, .tone = .accent });
    }
    {
        const r = row(g, "胶囊与计数");
        defer r.end();
        _ = g.badge("12", .{ .radius = .full, .variant = .solid, .tone = .danger });
        _ = g.badge("99+", .{ .radius = .full, .variant = .solid });
        _ = g.badge("在线", .{ .radius = .full, .tone = .success });
        _ = g.badge("v2.4.0", .{ .radius = .full, .variant = .outline });
    }
    const r = row(g, "图标");
    defer r.end();
    _ = g.badge("已通过", .{ .icon = &L.circle_check, .tone = .success });
    _ = g.badge("待审核", .{ .icon = &L.clock, .tone = .warning });
    _ = g.badge("3 个错误", .{ .icon = &L.triangle_alert, .tone = .danger, .variant = .surface });
    _ = g.badge("Beta", .{ .icon = &L.sparkles, .tone = .accent, .variant = .solid });
    _ = g.badge("热门", .{ .icon = &L.flame, .tone = .warning, .variant = .outline, .radius = .full });
}
