// 按钮配色：取色器平铺在页面上，右边实时预览按钮，并算白字在这个底色上的对比度（AA 要 4.5:1）
const kit = @import("kit");
pub const source = @embedFile("color_picker_button.zig");

const presets = [_]u32{ 0x3E63DDFF, 0x6E56CFFF, 0x12A594FF, 0x30A46CFF, 0xE5484DFF, 0xF76B15FF, 0xFFC53DFF, 0x1C2024FF };

const State = struct { color: u32 = 0x3E63DDFF };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const ratio = kit.color.contrastRatio(0xFFFFFFFF, s.color);
    const ok = ratio >= kit.color.contrast_aa.text;
    const row = g.flex(.{ .layout = .{ .gap = .xl, .wrap = .on, .align_items = .start } });
    defer row.end();
    _ = g.colorPicker("按钮底色", &s.color, .{ .presets = &presets });
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .align_items = .start } });
    defer col.end();
    _ = g.text("立即购买", .{
        .weight = .medium,
        .layout = .{ .padding = .{ .y = .sm } },
        .look = .{ .radius = .{ .all = .md } },
        .raw = .{ .padding_x_em = 1.25, .background_rgba = s.color, .foreground_rgba = 0xFFFFFFFF },
    });
    var buf: [kit.color.max_len]u8 = undefined;
    _ = g.text(g.core.fmt("{s}", .{kit.color.format(&buf, s.color, .hex)}), .{ .text = .{ .family = .mono } });
    const line = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
    defer line.end();
    _ = g.small(g.core.fmt("白字对比度 {d:.2}:1", .{ratio}), .{ .tone = .muted });
    _ = g.badge(if (ok) "达到 AA" else "不够", .{ .tone = if (ok) .success else .danger, .size = .xs });
}
