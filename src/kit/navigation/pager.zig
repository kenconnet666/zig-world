//! 文章末尾的上一篇 / 下一篇。每张卡片是一个链接，返回方向，由调用方切换文章。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");

pub const Direction = enum { previous, next };
pub const Part = enum {
    root,
    link,
    hint,
    hint_text,
    label,
    arrow,
    pub const component = "pager";
};
pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const Props = ui.PropsOf(@This());
pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .min_item = .item_md, .gap = .md }, .a11y = .{ .role = .navigation } },
    .link = .{
        .layout = .{ .direction = .column, .min_width = .none, .gap = .xs, .padding = .{ .all = .md } },
        .look = .{ .radius = .{ .all = .md }, .border = .{ .width = .xxs, .color = .border } },
        .input = .{ .focusable = .on, .cursor = .pointer },
        .a11y = .{ .role = .link },
        .states = .{ .hover = .{ .border_color = .accent }, .focus = .{ .ring = .accent } },
        .motion = .{ .transition = .colors, .duration = .fast },
    },
    .hint = .{ .layout = .{ .align_items = .center, .gap = .xs }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm }, .a11y = .{ .hidden = .on }, .input = .{ .follow_parent = .on } },
    .hint_text = .{ .input = .{ .follow_parent = .on } },
    .label = .{ .look = .{ .foreground = .accent_text }, .text = .{ .weight = .medium }, .a11y = .{ .hidden = .on }, .input = .{ .follow_parent = .on } },
    .arrow = @import("../base/icon.zig").box,
} };

pub fn pager(g: *kit.Gui, previous: ?[]const u8, next: ?[]const u8, o: Props) ?Direction {
    if (previous == null and next == null) {
        g.core.next_key = null;
        return null;
    }
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    if (m.a11y.label == null) el.patchRoot(&.{ .a11y = .{ .label = g.t(.pager) } });
    var action: ?Direction = null;
    for ([_]Direction{ .previous, .next }, [_]?[]const u8{ previous, next }) |direction, dest| {
        const title = dest orelse continue;
        const is_next = direction == .next;
        const hint = g.t(if (is_next) .pager_next else .pager_previous);
        _ = g.key(@backingInt(direction));
        const link = el.childWith(.link, title, &.{
            .layout = .{ .align_items = if (is_next) .end else .start },
            .text = .{ .@"align" = if (is_next) .end else .start },
            .a11y = .{ .label = g.fmt("{s} {s}", .{ hint, title }) },
        });
        defer link.close();
        {
            const row = link.child(.hint, "");
            defer row.close();
            if (!is_next) row.vectorLeaf(.arrow, &kit.lucide.arrow_left, null);
            row.leaf(.hint_text, hint);
            if (is_next) row.vectorLeaf(.arrow, &kit.lucide.arrow_right, null);
        }
        link.leaf(.label, title);
        if (link.response().clicked) action = direction;
    }
    return action;
}

test "翻页：宽时并排、窄时换行，单侧占满，Tab 和 Enter 打开所指的一篇" {
    const D = struct {
        before: ?[]const u8 = "基础",
        after: ?[]const u8 = "布局",
        width: f32 = 560,
        picked: ?Direction = null,
        fn build(g: *kit.Gui, d: *@This()) void {
            d.picked = g.pager(d.before, d.after, .{ .raw = .{ .width_px = d.width } });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(kit.Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const prev: ui.Query = .{ .component = "pager", .part = "link" };
    const next: ui.Query = .{ .component = "pager", .part = "link", .nth = 1 };
    try std.testing.expect((try h.get(next)).box.x > (try h.get(prev)).box.x);
    try std.testing.expectEqualStrings("下一篇 布局", (try h.get(next)).node.props.a11y.label.?);
    try h.press(.tab);
    try h.press(.tab);
    try h.press(.space);
    try std.testing.expect(d.picked == null);
    try h.press(.enter);
    try std.testing.expectEqual(Direction.next, d.picked.?);
    d.width = 240;
    try h.frame();
    try std.testing.expect((try h.get(next)).box.y > (try h.get(prev)).box.y);
    d.before = null;
    try h.frame();
    try std.testing.expectEqual(@as(f32, 240), (try h.get(prev)).box.w);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .role = .link }));
    d.after = null;
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "pager" }));
}
