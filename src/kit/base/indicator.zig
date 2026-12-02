//! 角标：叠在头像、图标按钮角上的计数或小圆点（未读消息、在线状态）。对照 vue-tsx-pro base/Indicator。
//!
//!   const ind = g.indicator(.{ .count = unread });
//!   defer ind.end();
//!   _ = g.iconButton("通知", &kit.lucide.bell, .{});            // 作用域里写被标记的元素
//!   g.indicator(.{ .dot = true, .tone = .success, .placement = .bottom_end, .overlap = .circular, .label = "在线" })
//!
//! 计数超过 max（默认 99）显示“99+”；0 且没有 show_zero、也没有 dot 时不显示。角标的中心对准角（自己宽高的一半往外移），
//! circular 时收进边长的 14.6%（圆形头像的角落到圆边的距离）。外观：实底色调（默认 danger）、胶囊形、一圈页面底色；
//! 计数 0.75em 半粗等宽数字、最小 1.6em 见方，圆点 0.625em。角标不接指针（点到的是下面的元素）。
//! 读屏：数字不念，念一句完整的 label（默认“N 条新消息”“有新消息”），在被标记的元素之后。
//!
//! 和 vue-tsx-pro 的不同：被标记的元素写在作用域里，角标在 `end()` 时建（画在它上面）；从右到左的排版不做。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    /// 角标（圆点时就是它自己）
    badge,
    /// 角标里的计数（读屏念的是 label）
    count,
    pub const component = "indicator";
};

pub const Tone = enum { accent, info, success, warning, danger, neutral };
/// 角标在被标记元素的哪个角
pub const Placement = enum { top_end, bottom_end, top_start, bottom_start };
/// 被标记元素的形状：方形时角标中心在角上，圆形时收到圆的边上
pub const Overlap = enum { rectangular, circular };
pub const Look = struct { tone: Tone = .danger };

pub const Own = struct {
    tone: ?Tone = null,
    /// 计数；超过 max 显示“max+”
    count: ?u32 = null,
    /// 计数的上限，默认 99
    max: ?u32 = null,
    /// 只显示小圆点（不显示数字）
    dot: ?bool = null,
    /// count 为 0 时也显示
    show_zero: ?bool = null,
    placement: ?Placement = null,
    overlap: ?Overlap = null,
    /// 给读屏的说明；默认取语言包（“N 条新消息”“有新消息”）
    label: ?[]const u8 = null,
};

pub const docs = .{
    .tone = "色调（实底），默认 danger",
    .count = "计数；超过 max 显示“max+”，0 时不显示（show_zero 时显示）",
    .max = "计数的上限，默认 99",
    .dot = "只显示小圆点（不显示数字）",
    .show_zero = "count 为 0 时也显示",
    .placement = "位置：top_end（默认）、bottom_end（头像的在线状态）、top_start、bottom_start",
    .overlap = "被标记元素的形状：rectangular（默认，角标中心在角上）、circular（圆形头像，收到圆的边上）",
    .label = "给读屏的说明；默认取语言包（“N 条新消息”“有新消息”）",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .row, .shrink = .off } },
        .badge = .{
            .layout = .{ .position = .absolute, .direction = .row, .align_items = .center, .justify = .center },
            .look = .{ .radius = .{ .all = .full }, .halo = .background },
            .text = .{ .weight = .semibold, .line_height = .none, .tabular = .on, .wrap = .off },
            .input = .{ .passthrough = .on },
        },
        .count = .{ .a11y = .{ .hidden = .on } },
    },
};

const Self = @This();

/// 打开着的角标：作用域里写被标记的元素，`end()` 建角标
pub const Indicator = struct {
    g: *Gui,
    el: ui.El(Self),
    m: Props,

    pub fn end(s: Indicator) void {
        defer s.el.close();
        const m = s.m;
        const dot = m.dot orelse false;
        const count = m.count;
        const visible = dot or (count != null and (count.? > 0 or (m.show_zero orelse false)));
        if (!visible) return;
        const g = s.g;
        const tone = m.tone orelse .danger;
        var d: ui.KitDiv = .{ .look = .{
            .background = if (tone == .neutral) .inverse_surface else switch (tone) {
                inline else => |t| @field(ui.Color, @tagName(t)),
            },
            .foreground = if (tone == .neutral) .inverse_text else switch (tone) {
                inline else => |t| @field(ui.Color, @tagName(t) ++ "_contrast"),
            },
        } };
        // 中心对准角：贴着那两条边、再按自己宽高的一半往外移
        const pl = m.placement orelse .top_end;
        const top = pl == .top_end or pl == .top_start;
        const end_side = pl == .top_end or pl == .bottom_end;
        if (top) d.layout.inset.top = .none else d.layout.inset.bottom = .none;
        if (end_side) d.layout.inset.right = .none else d.layout.inset.left = .none;
        d.raw.translate_pct = .{ if (end_side) 50 else -50, if (top) -50 else 50 };
        if ((m.overlap orelse .rectangular) == .circular) d.raw.margin_pct = 14.6;
        const label = m.label orelse if (dot) g.t(.indicator_dot) else g.core.fmt("{d}{s}", .{ count orelse 0, g.t(.indicator_count_suffix) });
        if (dot) {
            d.raw.width_em = 0.625;
            d.raw.height_em = 0.625;
            d.a11y.label = label;
            s.el.leafWith(.badge, "", &d);
            return;
        }
        d.raw.font_scale = 0.75;
        d.raw.min_width_em = 1.6;
        d.raw.height_em = 1.6;
        d.raw.padding_x_em = 0.4;
        const mx = m.max orelse 99;
        const text = if (count.? > mx) g.core.fmt("{d}+", .{mx}) else g.core.fmt("{d}", .{count.?});
        const b = s.el.childWith(.badge, "", &d);
        b.leafWith(.count, text, &.{ .a11y = .{ .label = label } });
        b.close();
    }
};

pub fn indicator(g: *Gui, o: Props) Indicator {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    return .{ .g = g, .el = el, .m = m };
}

test "角标：计数超过 max 显示“99+”、0 不显示（show_zero 显示）、中心对准右上角、读屏念完整的说明；圆点 0.625em" {
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            const row = g.flex(.{ .layout = .{ .gap = .xl } });
            defer row.end();
            inline for (.{ Props{ .count = 120 }, Props{ .count = 0 }, Props{ .count = 0, .show_zero = true }, Props{ .dot = true, .placement = .bottom_end, .tone = .success } }) |p| {
                const ind = g.indicator(p);
                defer ind.end();
                _ = g.iconButton("通知", &kit.lucide.bell, .{});
            }
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{ .width = 600, .height = 200 });
    const t = std.testing;
    try h.frame();
    try t.expectEqual(@as(usize, 3), h.count(.{ .component = "indicator", .part = "badge" }));
    const c99 = try h.get(.{ .component = "indicator", .part = "count", .text = "99+" });
    try t.expectEqualStrings("120 条新消息", c99.node.props.a11y.label.?);
    const root = try h.get(.{ .component = "indicator", .part = "root" });
    const badge = try h.get(.{ .component = "indicator", .part = "badge" });
    try t.expectApproxEqAbs(root.box.x + root.box.w, badge.box.x + badge.box.w / 2, 0.5);
    try t.expectApproxEqAbs(root.box.y, badge.box.y + badge.box.h / 2, 0.5);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "indicator", .part = "count", .text = "0" }));
    const dot = try h.get(.{ .component = "indicator", .part = "badge", .nth = 2 });
    try t.expectApproxEqAbs(@as(f32, 14 * 0.625), dot.box.w, 0.5);
    try t.expectEqual(ui.Color.success, dot.node.props.look.background);
}
