//! 按键：键盘快捷键的说明，组合键写成几个 Kbd（`g.kbd("Ctrl", .{}); _ = g.text(" + ", .{}); g.kbd("K", .{});`）。
//! 对照 vue-tsx-pro base/Kbd：表面底色、细边框、底边粗一档，等宽字体，字号是所在文字的 0.86 倍，单个字母的键也接近方形（最小宽 1.6em）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    pub const component = "kbd";
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{
        .layout = .{ .direction = .row, .justify = .center, .padding = .{ .x = .xs }, .shrink = .off },
        .look = .{ .background = .surface, .foreground = .text, .border = .{ .width = .xxs, .width_bottom = .xs, .color = .border }, .radius = .{ .all = .sm } },
        .text = .{ .family = .mono, .line_height = .snug, .wrap = .off },
        // 对面写死的值（用户 2026-12-01 定：照写）：相对字号 0.86em、最小宽 1.6em
        .raw = .{ .font_scale = 0.86, .min_width_em = 1.6 },
    },
} };

pub fn kbd(g: *Gui, key: []const u8, o: Props) void {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), key, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.close();
}

test "按键：在段落里是行内块，边框、内边距、最小宽都算上，和前后的文字在同一行" {
    const std = @import("std");
    const kit = @import("../root.zig");
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            const p = g.paragraph(.{});
            defer p.end();
            _ = g.text("按 ", .{});
            kbd(g, "K", .{});
            _ = g.text(" 搜索", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const k = try h.get(.{ .component = "kbd" });
    const font = h.arranged.?.font_px[k.index];
    // 单个字母也有 1.6em 宽，高含上下边框（底边粗一档）
    try std.testing.expectApproxEqAbs(font * 1.6, k.box.w, 0.5);
    try std.testing.expect(k.box.h > font * 1.375);
    const before = try h.get(.{ .text = "按 " });
    try std.testing.expect(k.box.x >= before.box.x and k.box.y < before.box.y + before.box.h);
}
