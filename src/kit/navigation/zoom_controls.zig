//! 缩放按钮：用 Toolbar 管方向键与 Tab，用 Button、IconButton 画缩小、比例、放大、复位。
//! 调用方给出当前比例和边界，收到动作后更新自己的视口。对照 vue-tsx-pro navigation/ZoomControls。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const button = @import("../base/button.zig");
const toolbar = @import("toolbar.zig");

pub const Part = enum {
    root,
    controls,
    button,
    level,
    static_level,
    pub const component = "zoom_controls";
};
pub const Action = enum { zoom_out, reset, zoom_in, fit };
pub const Labels = struct {
    group: ?[]const u8 = null,
    zoom_out: ?[]const u8 = null,
    zoom_in: ?[]const u8 = null,
    level: ?[]const u8 = null,
    fit: ?[]const u8 = null,
};
pub const Look = struct {};
pub const Own = struct {
    size: ?button.Size = null,
    can_zoom_in: ?bool = null,
    can_zoom_out: ?bool = null,
    show_level: ?bool = null,
    reset: ?bool = null,
    fit: ?bool = null,
    fit_icon: ?*const ui.Vector = null,
    labels: ?Labels = null,
};
pub const docs = .{
    .size = "按钮字号，默认 sm",
    .can_zoom_in = "还能放大，默认 true；到上限时按钮不可用",
    .can_zoom_out = "还能缩小，默认 true；到下限时按钮不可用",
    .show_level = "显示四舍五入后的百分比，默认 true",
    .reset = "点百分比时返回 reset；默认是不可聚焦的静态文字",
    .fit = "显示复位按钮，点它返回 fit；默认隐藏",
    .fit_icon = "复位按钮的图标，默认 maximize",
    .labels = "工具栏和四个按钮的读屏名称，各项默认取语言包",
};
pub const sub = .{ .controls = toolbar, .button = button, .level = button };
pub const Props = ui.PropsOf(@This());
const level_box: ui.KitDiv = .{ .raw = .{ .min_width_em = 3.5 }, .text = .{ .tabular = .on } };
pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .direction = .column, .min_width = .none } },
    .controls = .{ .layout = .{ .gap = .xxs } },
    .level = level_box,
    .static_level = .{
        .layout = .{ .align_items = .center, .justify = .center },
        .look = .{ .foreground = .text_muted },
        .text = .{ .tabular = .on, .@"align" = .center },
        .raw = level_box.raw,
        .a11y = .{ .hidden = .on },
    },
} };

/// 1 表示原大；按钮不替使用方决定缩放步长、范围、中心或适应视口的算法。
pub fn zoomControls(g: *kit.Gui, scale: f32, o: Props) ?Action {
    const m = g.resolve(@This(), o);
    const names = m.labels orelse Labels{};
    const name = names.group orelse g.t(.zoom_controls);
    const el = g.open(@This(), name, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    const bar = g.toolbar(name, el.sub(.controls, .{}));
    defer bar.end();
    const size = m.size orelse .sm;
    var action: ?Action = null;
    var smaller = el.sub(.button, .{ .size = size, .tone = .neutral, .variant = .ghost });
    smaller.disabled = smaller.disabled == true or m.can_zoom_out == false;
    if (g.key(1).iconButton(names.zoom_out orelse g.t(.zoom_out), &kit.lucide.minus, smaller).clicked) action = .zoom_out;
    if (m.show_level != false) {
        const percent = g.fmt("{d}", .{@round(@as(f64, scale) * 100)});
        const text = g.fmt("{s}%", .{percent});
        if (m.reset == true) {
            const props = el.sub(.level, .{ .size = size, .tone = .neutral, .variant = .ghost });
            const reset_button = g.key(2).buttonScope(names.level orelse g.tf(.zoom_level, &.{percent}), props);
            reset_button.content.leaf(.label, text);
            if (reset_button.clicked) action = .reset;
            reset_button.end();
        } else {
            // 叶子属于当前工具栏的子树，根部件的默认字号由 Toolbar 透传。
            const label = el.child(.static_level, text);
            label.close();
        }
    }
    var larger = el.sub(.button, .{ .size = size, .tone = .neutral, .variant = .ghost });
    larger.disabled = larger.disabled == true or m.can_zoom_in == false;
    if (g.key(3).iconButton(names.zoom_in orelse g.t(.zoom_in), &kit.lucide.plus, larger).clicked) action = .zoom_in;
    if (m.fit == true) {
        if (g.key(4).iconButton(names.fit orelse g.t(.zoom_fit), m.fit_icon orelse &kit.lucide.maximize, el.sub(.button, .{ .size = size, .tone = .neutral, .variant = .ghost })).clicked) action = .fit;
    }
    return action;
}

test "视口接收自己的滚轮和双指捏合，外围滚动区保持位置" {
    const D = struct {
        viewport: u64 = 0,
        fn build(g: *kit.Gui, d: *@This()) void {
            const outer = g.scrollArea(.{ .raw = .{ .height_px = 100, .width_px = 240 } });
            defer outer.end();
            const view = g.flex(.{ .raw = .{ .height_px = 80 }, .layout = .{ .shrink = .off }, .input = .{ .capture_wheel = .on } });
            d.viewport = view.el.id();
            view.end();
            g.flex(.{ .raw = .{ .height_px = 400 }, .layout = .{ .shrink = .off } }).end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try h.frame();
    const outer = (try h.get(.{ .component = "scroll_area", .part = "root" })).id();
    h.pointer.x = 25;
    h.pointer.y = 25;
    h.pointer.scroll = 1;
    try h.frame();
    try std.testing.expectEqual(d.viewport, h.input.wheel_target);
    try std.testing.expectEqual(@as(f32, 0), g.core.scrollOffset(outer)[1]);
    // 手势中心独立于鼠标位置。
    h.pointer.x = -1;
    h.pointer.y = -1;
    h.pointer.pinch = .{ .point = .{ 30, 36 }, .factor = 1.4 };
    try h.frame();
    try std.testing.expectEqual(d.viewport, h.input.pinch.?.target);
    try std.testing.expectApproxEqAbs(@as(f32, 1.4), h.input.pinch.?.factor, 0.001);
    try h.frame();
    try std.testing.expect(h.input.pinch == null);
    h.pointer.x = 25;
    h.pointer.y = 95;
    h.pointer.scroll = 1;
    try h.frame();
    try std.testing.expectEqual(0, h.input.wheel_target);
    try std.testing.expect(g.core.scrollOffset(outer)[1] > 0);
}

test "缩放按钮：漫游焦点跳过禁用项，比例名称跟随更新，静态比例不进读屏树" {
    const D = struct {
        scale: f32 = 1,
        reset: bool = true,
        fit: bool = true,
        level: bool = true,
        last: ?Action = null,
        fn build(g: *kit.Gui, d: *@This()) void {
            if (g.zoomControls(d.scale, .{ .reset = d.reset, .fit = d.fit, .show_level = d.level, .can_zoom_out = d.scale > 1, .can_zoom_in = d.scale < 1.25 })) |action| {
                d.last = action;
                d.scale = switch (action) {
                    .zoom_in => 1.25,
                    .zoom_out, .reset => 1,
                    .fit => 1.1,
                };
            }
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try std.testing.expect((try h.get(.{ .component = "button", .text = "缩小" })).node.flags.disabled);
    try h.press(.tab);
    try std.testing.expectEqualStrings("缩放 100%，点击回到原大", h.focused().?.node.props.a11y.label.?);
    try h.press(.right);
    try h.press(.enter);
    try h.frame();
    try std.testing.expectEqual(Action.zoom_in, d.last.?);
    try std.testing.expect((try h.get(.{ .component = "button", .text = "放大" })).node.flags.disabled);
    try h.click(.{ .component = "button", .part = "root", .text = "缩放 125%，点击回到原大" });
    try std.testing.expectEqual(Action.reset, d.last.?);
    try h.click(.{ .component = "button", .text = "复位" });
    try std.testing.expectEqual(Action.fit, d.last.?);
    d.reset = false;
    d.fit = false;
    try h.frame();
    const level = try h.get(.{ .component = "zoom_controls", .part = "static_level" });
    try std.testing.expectEqualStrings("110%", level.node.text);
    try std.testing.expectEqual(.on, level.node.props.a11y.hidden);
    try std.testing.expectEqual(0, h.count(.{ .component = "button", .text = "复位" }));
    d.level = false;
    try h.frame();
    try std.testing.expectEqual(0, h.count(.{ .component = "zoom_controls", .part = "static_level" }));
}
