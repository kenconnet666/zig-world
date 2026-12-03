// computePlacement 是定位规则的纯函数（ui.floating）：给锚点的矩形、浮层的大小和边界，算出浮层的左上角、最后落在哪一侧、箭头的位置。
// 拖动锚点（或聚焦后按方向键）看它翻面、贴边；这里的“视口”就是虚线框，坐标全是框里的坐标——画布、视口里也能这样用
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("compute.zig");

const P = kit.tooltip.Placement;
const anchor_size = [2]f32{ 64, 32 };
const panel_size = [2]f32{ 148, 72 };
const arrow = 10;
/// 方向键一次挪多少
const step = 12;

const placements = blk: {
    const names = @typeInfo(P).@"enum".field_names;
    var out: [names.len]kit.ListOption(P) = undefined;
    for (names, &out) |n, *o| {
        var label: [n.len]u8 = n[0..n.len].*;
        for (&label) |*c| if (c.* == '_') {
            c.* = '-';
        };
        const final = label;
        o.* = .{ .value = @field(P, n), .label = &final };
    }
    break :blk out;
};

const State = struct {
    placement: P = .bottom_start,
    cross: bool = false,
    /// 锚点的左上角（框里的逻辑像素）
    at: [2]f32 = .{ 120, 60 },
    press_at: [2]f32 = .{ 0, 0 },
};

/// 组件库的 12 个方向 → 定位函数的一侧 + 对齐
fn toFloating(p: P) ui.floating.Placement {
    const name = @tagName(p);
    const side = std.meta.stringToEnum(ui.floating.Side, name[0 .. std.mem.findScalar(u8, name, '_') orelse name.len]).?;
    const al: ui.floating.Align = if (std.mem.endsWith(u8, name, "_start")) .start else if (std.mem.endsWith(u8, name, "_end")) .end else .center;
    return .{ .side = side, .@"align" = al };
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .md, .align_items = .center, .wrap = .on } });
        defer row.end();
        _ = g.select("想要的位置", &s.placement, &placements, .{ .size = .sm });
        _ = g.switch_("上下都放不下时试左右（cross_axis_fallback）", &s.cross, .{ .size = .sm });
    }
    var size: [2]f32 = .{ 0, 0 };
    var result: ui.floating.Result = undefined;
    {
        const stage = g.flex(.{
            .layout = .{ .overflow = .clip },
            .look = .{ .border = .{ .width = .xxs, .color = .border, .dashed = .on }, .radius = .{ .all = .md } },
            // 对面是内容高 17rem 加上下两道 1px 的虚线边框
            .raw = .{ .height_px = 17 * 16 + 2 },
        });
        defer stage.end();
        const dpi = g.core.media.scale;
        if (g.core.lastRect(stage.el.id())) |rect| size = .{ rect[2] / dpi, rect[3] / dpi };
        const anchor = g.flex(.{
            .layout = .{ .align_items = .center, .justify = .center },
            .look = .{ .background = .accent_soft, .foreground = .accent_text, .radius = .{ .all = .sm } },
            .text = .{ .size = .xs },
            .input = .{ .focusable = .on, .cursor = .grab, .cursor_pressed = .grabbing },
            .a11y = .{ .role = .button, .label = "锚点：拖动，或用方向键移动" },
            .states = .{ .focus = .{ .ring = .accent } },
            .raw = .{ .top_pct = 0, .left_pct = 0, .width_px = anchor_size[0], .height_px = anchor_size[1], .translate_px = s.at },
        });
        const id = anchor.el.id();
        _ = g.text("锚点", .{});
        anchor.end();
        // 拖动和方向键：锚点夹在框里
        const in = g.input();
        var next = s.at;
        if (in.pressed == id) {
            if (in.press_started) s.press_at = s.at;
            next = .{ s.press_at[0] + (in.pointer[0] - in.press_point[0]) / dpi, s.press_at[1] + (in.pointer[1] - in.press_point[1]) / dpi };
        }
        if (in.focused == id) {
            next[0] += step * @as(f32, @floatFromInt(in.arrow[0]));
            next[1] += step * @as(f32, @floatFromInt(in.arrow[1]));
        }
        // 第一帧还不知道框多大（没有上一帧的矩形）：先不夹
        if (size[0] > 0) s.at = .{ std.math.clamp(next[0], 0, @max(0, size[0] - anchor_size[0])), std.math.clamp(next[1], 0, @max(0, size[1] - anchor_size[1])) };

        result = ui.floating.computePlacement(.{
            .anchor = .{ .x = s.at[0], .y = s.at[1], .w = anchor_size[0], .h = anchor_size[1] },
            .w = panel_size[0],
            .h = panel_size[1],
            .viewport = .{ .x = 0, .y = 0, .w = size[0], .h = size[1] },
            .placement = toFloating(s.placement),
            .gap = 6 + arrow * 0.7,
            .padding = 8,
            .cross_axis_fallback = s.cross,
            .arrow = .{ .size = arrow, .padding = arrow },
        });
        const panel = g.flex(.{
            .layout = .{ .align_items = .center, .justify = .center },
            .look = .{ .background = .surface_raised, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md }, .shadow = .lg },
            .text = .{ .size = .sm },
            .input = .{ .passthrough = .on },
            .raw = .{ .top_pct = 0, .left_pct = 0, .width_px = panel_size[0], .height_px = panel_size[1], .translate_px = .{ result.x, result.y } },
        });
        defer panel.end();
        _ = g.text(g.core.fmt("{t}-{t}", .{ result.side, result.@"align" }), .{});
        // 箭头在浮层朝着锚点的那条边上
        const a = result.arrow orelse 0;
        const half = arrow / 2.0;
        const pos: [2]f32 = switch (result.side) {
            .bottom => .{ a, -half },
            .top => .{ a, panel_size[1] - half },
            .right => .{ -half, a },
            .left => .{ panel_size[0] - half, a },
        };
        _ = g.flex(.{
            .look = .{ .background = .accent_text, .radius = .{ .all = .full } },
            .a11y = .{ .hidden = .on },
            .raw = .{ .top_pct = 0, .left_pct = 0, .width_px = arrow, .height_px = arrow, .translate_px = pos },
        }).end();
    }
    const wanted = toFloating(s.placement).side;
    _ = g.small(g.core.fmt("结果：x {d}、y {d}，落在 {t} 侧{s}", .{ @round(result.x), @round(result.y), result.side, if (result.side == wanted) "" else "（原来的一侧放不下，换了）" }), .{ .tone = .muted });
}
