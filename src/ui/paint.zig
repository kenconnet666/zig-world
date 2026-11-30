//! 把排好版的一帧画到画布上：按先序走节点，每个节点按交互状态求出这一帧的 look（`Div.lookFor`），画阴影、底色、边框、
//! 焦点环、文字；裁剪和滚动容器裁掉子树。文字颜色和不透明度沿树继承（同 CSS 的 color 和 opacity 的视觉效果；
//! 不透明度这里按颜色的透明度相乘近似，不做离屏合成）。
const std = @import("std");
const gfx2d = @import("gfx2d");
const core_mod = @import("core.zig");
const arrange_mod = @import("arrange.zig");
const values = @import("style/values.zig");
const props = @import("style/props.zig");
const t = @import("style/tokens.zig");
const Core = core_mod.Core;
const Box = arrange_mod.Box;

pub const PaintOptions = struct {
    palette: *const values.Palette = &values.light_palette,
    metrics: *const values.Metrics,
    text: arrange_mod.TextBackend,
    /// 文字的默认颜色（根上的 color）
    default_foreground: t.Color = .text,
};

/// 画一帧（调用前画布已经 begin）
pub fn paint(core: *Core, arranged: arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions) error{OutOfMemory}!void {
    const nodes = core.nodes.items;
    const a = core.arena();
    // 每个节点继承下来的文字颜色和不透明度
    const fg = try a.alloc(t.Color, nodes.len);
    const alpha = try a.alloc(f32, nodes.len);
    // 打开的裁剪：节点深度 ≤ 栈顶深度时弹出（先序遍历，深度回落说明子树结束了）
    var clip_depths: std.ArrayList(u16) = .empty;
    defer {
        for (clip_depths.items) |_| canvas.popClip();
        clip_depths.deinit(a);
    }

    // 继承的文字色和不透明度按逻辑上的父节点（和层无关）先算好
    for (nodes, 0..) |node, i| {
        const look = node.props.lookFor(node.flags);
        const has_parent = node.parent != core_mod.no_parent;
        fg[i] = if (look.foreground != .unset) look.foreground else if (has_parent) fg[node.parent] else o.default_foreground;
        alpha[i] = o.metrics.opacity.get(look.opacity) * (if (has_parent) alpha[node.parent] else 1);
    }

    // 按层从低到高各画一遍（浮层画在下层上面，不受下层祖先的裁剪）
    for (1..5) |layer| {
        defer while (clip_depths.pop()) |_| canvas.popClip();
        for (nodes, 0..) |node, i| {
            if (@max(@intFromEnum(arranged.layers[i]), 1) != layer) continue;
            try paintNode(core, arranged, canvas, o, node, i, fg, alpha, &clip_depths);
        }
    }
}

fn paintNode(core: *Core, arranged: arrange_mod.Arranged, canvas: *gfx2d.Canvas, o: PaintOptions, node: core_mod.Node, i: usize, fg: []const t.Color, alpha: []const f32, clip_depths: *std.ArrayList(u16)) error{OutOfMemory}!void {
    {
        while (clip_depths.items.len > 0 and node.depth <= clip_depths.items[clip_depths.items.len - 1]) {
            _ = clip_depths.pop();
            canvas.popClip();
        }
        const look = node.props.lookFor(node.flags);
        const box = arranged.boxes[i];
        if (alpha[i] <= 0 or box.w <= 0 or box.h <= 0) return;

        const r: gfx2d.Rect = .xywh(box.x, box.y, box.w, box.h);
        const radii = cornerRadii(look.radius, box, arranged.font_px[i], o.metrics);
        const scale = o.metrics.scale;

        // 阴影（从最底下一层开始画）
        for (o.metrics.shadows.get(look.shadow)) |layer| {
            const sr = r.translate(.{ layer.x * scale, layer.y * scale });
            canvas.shadow(sr, radii, color(layer.rgba, alpha[i]), layer.blur * scale, layer.spread * scale);
        }

        // 底色和边框
        const l = arranged.layouts[i];
        const bw = l.border.left;
        const bg = o.palette.get(look.background);
        const bc = o.palette.get(look.border.color);
        if ((bg & 0xFF) != 0 or (bw > 0 and (bc & 0xFF) != 0)) {
            canvas.rect(r, .{
                .fill = .{ .solid = color(bg, alpha[i]) },
                .radii = radii,
                .border = if (bw > 0) .{ .width = bw, .color = color(bc, alpha[i]) } else null,
            });
        }

        // 焦点环：边框外 offset 处一圈 width 宽的描边
        if (look.ring != .unset) {
            const off = o.metrics.focus_ring_offset * scale;
            const w = o.metrics.focus_ring_width * scale;
            const grow = off + w;
            var rr = radii;
            inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }) |f| {
                if (@field(rr, f) > 0) @field(rr, f) += grow;
            }
            canvas.rect(r.inflate(grow), .{ .fill = .{ .solid = .transparent }, .radii = rr, .border = .{ .width = w, .color = color(o.palette.get(look.ring), alpha[i]) } });
        }

        // 文字：只有没有子节点的节点显示自己的文字（有子节点的文字是标识）
        if (arranged.text_leaf[i] and node.text.len > 0) {
            const content: Box = .{
                .x = box.x + l.padding.left + l.border.left,
                .y = box.y + l.padding.top + l.border.top,
                .w = box.w - l.padding.left - l.padding.right - l.border.left - l.border.right,
                .h = box.h - l.padding.top - l.padding.bottom - l.border.top - l.border.bottom,
            };
            const text_color = color(o.palette.get(fg[i]), alpha[i]);
            o.text.draw(canvas, node.text, content, arranged.font_px[i], node.props.text.weight, text_color);
            if (look.decoration == .underline or look.decoration == .strikethrough) {
                const size = o.text.measure(node.text, arranged.font_px[i], node.props.text.weight, content.w);
                const y = content.y + (if (look.decoration == .underline) size.height * 0.92 else size.height * 0.55);
                canvas.line(.{ content.x, y }, .{ content.x + size.width, y }, @max(1, scale), text_color);
            }
        }

        // 裁剪 / 滚动容器：子树裁到内边距盒
        if (node.props.layout.overflow != .unset and node.props.layout.overflow != .visible) {
            canvas.pushClip(.xywh(box.x + l.border.left, box.y + l.border.top, box.w - l.border.left - l.border.right, box.h - l.border.top - l.border.bottom));
            try clip_depths.append(core.arena(), node.depth);
        }
    }
}

/// 四个角的半径（物理像素）：em 档位乘字号；full 是全圆
fn cornerRadii(c: props.Corners(t.Radius), box: Box, font_px: f32, m: *const values.Metrics) gfx2d.Radii {
    const one = struct {
        fn f(v: t.Radius, b: Box, em: f32, mm: *const values.Metrics) f32 {
            return if (v == .full) @min(b.w, b.h) * 0.5 else mm.radius_em.get(v) * em;
        }
    }.f;
    const pick = struct {
        fn f(own: t.Radius, edge: t.Radius, all: t.Radius) t.Radius {
            return if (own != .unset) own else if (edge != .unset) edge else all;
        }
    }.f;
    return .{
        .top_left = one(pick(c.top_left, c.top, c.all), box, font_px, m),
        .top_right = one(pick(c.top_right, c.top, c.all), box, font_px, m),
        .bottom_right = one(pick(c.bottom_right, c.bottom, c.all), box, font_px, m),
        .bottom_left = one(pick(c.bottom_left, c.bottom, c.all), box, font_px, m),
    };
}

/// sRGB RGBA → 画布的线性颜色，乘上继承的不透明度
fn color(rgba: values.Rgba, alpha: f32) gfx2d.Color {
    const a: f32 = @floatFromInt(rgba & 0xFF);
    return .srgb(@truncate(rgba >> 24), @truncate(rgba >> 16), @truncate(rgba >> 8), a / 255 * alpha);
}

test "圆角：档位按字号换算，full 是短边的一半，具体的角盖过边和全部" {
    const m: values.Metrics = .{};
    const r = cornerRadii(.{ .all = .md, .top_left = .full }, .{ .x = 0, .y = 0, .w = 100, .h = 40 }, 10, &m);
    try std.testing.expectEqual(@as(f32, 20), r.top_left);
    try std.testing.expectEqual(@as(f32, 4), r.bottom_right);
}
