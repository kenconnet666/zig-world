// 缩放按钮把动作交回视口；缩放时指针下的内容保持原位，工具栏缩放以视口中心为准。
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("zoom_picture.zig");

const people = [_][]const u8{ "林小满", "周明远", "陈思雨", "王建国", "赵一凡", "孙悦", "李想", "吴佳", "郑一鸣" };
const min_scale = 0.5;
const max_scale = 3;
const step = 1.25;

const View = struct {
    scale: f32 = 1,
    offset: [2]f32 = .{ 0, 0 },
    press_offset: [2]f32 = .{ 0, 0 },
    dragging: bool = false,

    fn zoom(v: *View, scale: f32, origin: [2]f32) void {
        const next = std.math.clamp(scale, min_scale, max_scale);
        if (next == v.scale) return;
        const ratio = next / v.scale;
        for (0..2) |i| v.offset[i] = origin[i] - (origin[i] - v.offset[i]) * ratio;
        v.scale = next;
    }
};

pub fn demo(g: *kit.Gui) void {
    const view = g.state(View, g.core.scopeId(0), .{});
    const column = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer column.end();
    var center: [2]f32 = .{ 0, 0 };
    {
        var card = g.card(.{ .variant = .outline, .padding = .none, .layout = .{ .overflow = .clip }, .raw = .{ .height_px = 224 }, .input = .{ .cursor = .grab, .cursor_pressed = .grabbing, .capture_wheel = .on, .focusable = .on }, .a11y = .{ .role = .region, .label = "头像预览" }, .states = .{ .focus = .{ .ring = .accent } } });
        defer card.end();
        const id = card.root.id();
        const in = g.input();
        const dpi = g.core.media.scale;
        if (g.core.lastRect(id)) |rect| {
            center = .{ rect[2] / (2 * dpi), rect[3] / (2 * dpi) };
            const mouse: [2]f32 = .{ (in.pointer[0] - rect[0]) / dpi, (in.pointer[1] - rect[1]) / dpi };
            if (in.focused == id) {
                if (std.mem.eql(u8, in.typed, "+") or std.mem.eql(u8, in.typed, "=")) view.zoom(view.scale * step, center);
                if (std.mem.eql(u8, in.typed, "-")) view.zoom(view.scale / step, center);
                if (std.mem.eql(u8, in.typed, "0")) view.* = .{};
                view.offset[0] -= 40 * @as(f32, @floatFromInt(in.arrow[0]));
                view.offset[1] -= 40 * @as(f32, @floatFromInt(in.arrow[1]));
            }
            if (in.wheel_target == id) view.zoom(view.scale * @exp(-0.2 * in.scroll), mouse);
            if (in.pinch) |pinch| if (pinch.target == id) {
                view.zoom(view.scale * pinch.factor, .{ (pinch.point[0] - rect[0]) / dpi, (pinch.point[1] - rect[1]) / dpi });
            };
            if (in.pressed == id) {
                if (in.press_started) {
                    view.press_offset = view.offset;
                    view.dragging = false;
                }
                const dx = (in.pointer[0] - in.press_point[0]) / dpi;
                const dy = (in.pointer[1] - in.press_point[1]) / dpi;
                if (view.dragging or @max(@abs(dx), @abs(dy)) > 3) {
                    view.dragging = true;
                    view.offset = .{ view.press_offset[0] + dx, view.press_offset[1] + dy };
                }
            } else if (in.clicked == id and in.click_count == 2 and !view.dragging) {
                if (view.scale > 1) view.* = .{} else view.zoom(view.scale * step * step, mouse);
            }
        }
        const pad = 24 * view.scale;
        const grid = g.grid(.{ .layout = .{ .columns = .of(3) }, .raw = .{
            .width_pct = 100 * view.scale,
            .translate_px = view.offset,
            .top_pct = 0,
            .left_pct = 0,
            .gap_px = 10.5 * view.scale,
            .padding_px = .{ pad, pad, pad, pad },
        } });
        defer grid.end();
        for (people) |name| _ = g.avatar(name, .{ .size = .lg, .raw = .{ .font_px = 16 * view.scale } });
    }
    if (g.zoomControls(view.scale, .{ .can_zoom_in = view.scale < max_scale, .can_zoom_out = view.scale > min_scale, .reset = true, .fit = true })) |action| {
        switch (action) {
            .zoom_in => view.zoom(view.scale * step, center),
            .zoom_out => view.zoom(view.scale / step, center),
            .reset => view.zoom(1, center),
            .fit => view.* = .{},
        }
        g.core.wakeAt(g.input().time);
    }
}
