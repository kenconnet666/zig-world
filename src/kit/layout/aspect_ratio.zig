//! 固定宽高比的内容框。列宽由父容器决定，内容和读屏语义由调用方提供。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");

pub const Part = enum {
    root,
    pub const component = "aspect_ratio";
};
pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const Props = ui.PropsOf(@This());

/// 常用比例写 layout.aspect，任意比例写 raw.aspect_ratio（宽除以高）。
pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{ .layout = .{
    .columns = .of(1),
    .width = .fill,
    .aspect = .video,
    .overflow = .clip,
    .min_width = .none,
    .min_height = .none,
} } } };

pub fn aspectRatio(g: *kit.Gui, o: Props) ui.Scope(@This()) {
    const m = g.resolve(@This(), o);
    return g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{})).scope();
}

test "比例框：宽度和比例决定高度、普通内容铺满，大内容裁切且不推开相邻项" {
    const Demo = struct {
        width: f32 = 320,
        opts: Props = .{},
        tall: bool = false,

        fn build(g: *kit.Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column }, .raw = .{ .width_px = d.width } });
            defer col.end();
            {
                const frame = g.aspectRatio(d.opts);
                defer frame.end();
                const child = g.flex(.{ .raw = .{ .height_px = if (d.tall) 640 else null }, .a11y = .{ .role = .group, .label = "内容" } });
                defer child.end();
                _ = g.text("预览", .{});
            }
            _ = g.text("下一项", .{});
        }
    };
    const theme: kit.Theme = .{};
    var g: kit.Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{});
    for ([_]f32{ 180, 240, 320, 160, 160 }, 0..) |height, i| {
        switch (i) {
            1 => d.opts.raw.aspect_ratio = 4.0 / 3.0,
            2 => d.opts = .{ .layout = .{ .aspect = .square } },
            3 => d.width = 160,
            4 => d.tall = true,
            else => {},
        }
        try h.frame();
        const frame = (try h.get(.{ .component = "aspect_ratio" })).box;
        const child = try h.get(.{ .role = .group });
        try std.testing.expectApproxEqAbs(d.width, frame.w, 0.5);
        try std.testing.expectApproxEqAbs(height, frame.h, 0.5);
        try std.testing.expectApproxEqAbs(frame.y + height, (try h.get(.{ .text = "下一项" })).box.y, 0.5);
        try std.testing.expectApproxEqAbs(frame.w, child.box.w, 0.5);
        try std.testing.expectApproxEqAbs(if (d.tall) @as(f32, 640) else height, child.box.h, 0.5);
        try std.testing.expectApproxEqAbs(height, h.arranged.?.clips[child.index].h, 0.5);
    }
}
