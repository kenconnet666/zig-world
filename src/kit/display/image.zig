//! 桌面图片。宿主交进当前加载状态和位图，返回 true 表示用户要求重试。
//! 框的尺寸由 layout 或 raw 给定，未指定时按容器宽度占 16:9，三个状态共用同一个框。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");

pub const Source = union(enum) { loading, ready: *const ui.Bitmap, failed };
pub const Part = enum {
    root,
    image,
    fallback,
    fallback_icon,
    caption,
    retry,
    pub const component = "image";
};
pub const Look = struct { radius: ui.Radius = .md };
pub const Own = struct {
    fit: ?ui.ImageFit = null,
    radius: ?ui.Radius = null,
    retry: ?bool = null,
    retry_label: ?[]const u8 = null,
};
pub const docs = .{
    .fit = "位图在框中的放法：cover（默认）、contain、fill、none、scale_down",
    .radius = "圆角，默认 md",
    .retry = "加载失败时提供重试按钮；默认有替代文本时开启",
    .retry_label = "重试动作的文字，默认按语言取值",
};
pub const sub = .{ .retry = @import("../base/button.zig") };
pub const Props = ui.PropsOf(@This());
pub const managed = .{ .root = .{ .a11y = .{ .role, .hidden, .busy } } };
pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .width = .fill, .aspect = .video, .overflow = .clip, .align_items = .center, .justify = .center, .min_height = .none },
            .look = .{ .background = .fill, .foreground = .text_muted },
        },
        .image = .{ .layout = .{ .width = .fill, .height = .fill }, .motion = .{ .enter = .fade, .duration = .fast } },
        .fallback = .{ .layout = .{ .direction = .column, .gap = .xs, .align_items = .center, .justify = .center, .padding = .{ .all = .sm } } },
        .fallback_icon = @import("../base/icon.zig").box,
        .caption = .{ .text = .{ .size = .xs, .@"align" = .center } },
    },
    .variants = .{ .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius) },
};

pub fn image(g: *kit.Gui, source: Source, alt: []const u8, o: Props) bool {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    const retry = source == .failed and (m.retry orelse (alt.len > 0));
    const hidden = alt.len == 0 and !retry;
    el.patchRoot(&.{
        .a11y = .{ .role = if (hidden) .none else if (retry) .group else .image, .label = m.a11y.label orelse alt, .hidden = if (hidden) .on else .unset, .busy = if (source == .loading) .on else .off },
        .motion = .{ .shimmer = if (source == .loading) .on else .unset },
    });
    switch (source) {
        .loading => {},
        .ready => |b| el.bitmapLeafFit(.image, b, m.fit orelse .cover, &.{ .look = .{ .radius = .{ .all = look.radius } }, .a11y = .{ .hidden = .on } }),
        .failed => {
            const fallback = el.child(.fallback, "");
            defer fallback.close();
            fallback.vectorLeaf(.fallback_icon, &kit.lucide.image_off, &.{ .a11y = .{ .hidden = .on } });
            if (alt.len > 0) fallback.leafWith(.caption, alt, &.{ .a11y = .{ .hidden = .on } });
            if (retry) return g.button(m.retry_label orelse g.t(.retry), el.sub(.retry, .{ .size = .xs, .variant = .ghost, .tone = .neutral, .icon = &kit.lucide.refresh_cw })).clicked;
        },
    }
    return false;
}

test "图片：加载、失败和替换图片保留框的尺寸，键盘重试一次，装饰图不进入读屏" {
    const tex: ui.Bitmap = .{ .key = 17, .width = 2, .height = 1, .pixels = &.{ 255, 0, 0, 255, 0, 255, 0, 255 } };
    const Demo = struct {
        source: Source = .loading,
        alt: []const u8 = "支架正面",
        requests: usize = 0,
        fn build(g: *kit.Gui, d: *@This()) void {
            if (g.image(d.source, d.alt, .{ .fit = .contain, .raw = .{ .width_px = 180, .height_px = 135 } })) {
                d.requests += 1;
                d.source = .loading;
            }
        }
    };
    const theme: kit.Theme = .{};
    var g: kit.Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const root: ui.Query = .{ .component = "image", .part = "root" };
    const loading = try h.get(root);
    const box = loading.box;
    const id = loading.id();
    try std.testing.expectEqual(ui.Switch.on, loading.node.props.a11y.busy);
    d.source = .failed;
    try h.frame();
    try std.testing.expectEqualDeep(box, (try h.get(root)).box);
    try h.press(.tab);
    try h.press(.enter);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), d.requests);
    try std.testing.expectEqual(ui.Switch.on, (try h.get(root)).node.props.a11y.busy);
    d.source = .{ .ready = &tex };
    try h.frame();
    try std.testing.expectEqualDeep(box, (try h.get(root)).box);
    try std.testing.expectEqual(id, (try h.get(root)).id());
    const leaf = try h.get(.{ .component = "image", .part = "image" });
    try std.testing.expectEqual(tex.key, leaf.node.bitmap.?.key);
    try std.testing.expectEqual(ui.ImageFit.contain, leaf.node.bitmap_fit);
    d.source = .failed;
    d.alt = "";
    try h.frame();
    try std.testing.expectEqual(ui.Switch.on, (try h.get(root)).node.props.a11y.hidden);
    try std.testing.expect(h.find(.{ .role = .button }) == null);
}
