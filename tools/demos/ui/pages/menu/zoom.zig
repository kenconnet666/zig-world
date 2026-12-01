// size 是菜单的字号档位；close_on_select = false 让放大、缩小执行后不关菜单，可以连着按
const kit = @import("kit");
pub const source = @embedFile("zoom.zig");

const L = kit.lucide;
const Size = kit.menu.Size;
const State = struct { zoom: i32 = 100, size: Size = .md };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .md, .align_items = .center, .wrap = .on } });
        defer row.end();
        {
            // 菜单的尺寸（对面是 ToggleGroup）
            const grp = g.buttonGroup(.{ .variant = .outline, .tone = .neutral });
            defer grp.end();
            inline for (.{ Size.sm, Size.md, Size.lg }) |sz| {
                if (g.button(@tagName(sz), .{ .variant = if (s.size == sz) .soft else .outline }).clicked) s.size = sz;
            }
        }
        const trigger = g.button(g.fmt("缩放 {d}%", .{s.zoom}), .{ .variant = .outline, .tone = .neutral, .icon_end = &L.chevron_down });
        if (g.menu(trigger, .{ .size = s.size })) |m| {
            defer m.end();
            if (m.item("放大", .{ .icon = &L.zoom_in, .close_on_select = false })) s.zoom = @min(400, s.zoom + 25);
            if (m.item("缩小", .{ .icon = &L.zoom_out, .close_on_select = false })) s.zoom = @max(25, s.zoom - 25);
            m.separator();
            if (m.item("实际大小", .{ .icon = &L.maximize })) s.zoom = 100;
        }
    }
    _ = g.small("放大、缩小执行后菜单不关，可以连着按；“实际大小”执行后关闭", .{ .tone = .muted });
}
