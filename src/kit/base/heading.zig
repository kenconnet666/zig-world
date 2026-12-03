//! 标题。对照 vue-tsx-pro base/Heading（H1～H6）：默认字号按级别（H1 xxxl、H2 xxl、H3 xl、H4 lg、H5 md、H6 sm），
//! 字重默认 semibold（微软雅黑没有 500，500 会落成常规、和正文分不出），紧凑行高；size 可以单独改：视觉层级和文档结构分开。
//!
//!   _ = g.heading(1, "订单详情", .{});
//!   _ = g.heading(2, "收货地址", .{ .size = .lg });
//!
//! 级别要连续，不要为了字号跳级（字号用 size 改）。
//! 外观同对面：紧凑行高、默认 semibold、换行默认 balance（各行长度均衡）、大字号收紧字距；truncate / line_clamp / wrap 同 Text。
//! 和 vue-tsx-pro 的不同：级别是参数（vue-tsx-pro 是六个组件，因为它们是不同的 HTML 元素）；
//! 没有锚点链接 anchor（自己定的：桌面上没有地址栏可复制，本页目录已经能跳到各节）。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const text = @import("text.zig");

pub const Part = enum {
    root,
    pub const component = "heading";
};

pub const Look = struct { size: text.Size = .inherit, weight: text.Weight = .semibold, tone: text.Tone = .inherit, @"align": text.Align = .inherit };

pub const Own = struct {
    size: ?text.Size = null,
    weight: ?text.Weight = null,
    tone: ?text.Tone = null,
    @"align": ?text.Align = null,
    truncate: ?bool = null,
    line_clamp: ?u8 = null,
    wrap: ?ui.WrapStyle = null,
};

pub const docs = .{
    .size = "字号档位；不写时按级别（1 xxxl、2 xxl、3 xl、4 lg、5 md、6 sm）",
    .weight = "字重，默认 semibold",
    .tone = "色调；不写时继承",
    .@"align" = "水平对齐；不写时继承",
    .truncate = "单行省略",
    .line_clamp = "最多显示几行，超出的省略（同 Text）",
    .wrap = "换行方式，默认 balance（各行长度均衡）；同 Text 的 wrap",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .level } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .text = .{ .line_height = .tight, .wrap_style = .balance }, .a11y = .{ .role = .heading } } },
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", text.Size),
        .weight = ui.axisTable(Part, .root, "text", "weight", text.Weight),
        .tone = text.toneTable(Part),
        .@"align" = ui.axisTable(Part, .root, "text", "align", text.Align),
    },
    // 大字号略收紧字距（同对面：xxl tight -0.01em、xxxl tighter -0.02em）
    .compound = &.{
        .{ .when = .{ .size = .xxl }, .parts = .{ .root = .{ .text = .{ .letter_spacing = .tight } } } },
        .{ .when = .{ .size = .xxxl }, .parts = .{ .root = .{ .text = .{ .letter_spacing = .tighter } } } },
    },
};

/// level：1～6
pub fn heading(g: *Gui, comptime level: u3, s: []const u8, o: Props) ui.Response {
    comptime std.debug.assert(level >= 1 and level <= 6);
    const m = g.resolve(@This(), o);
    var look = ui.lookOf(Look, m);
    if (m.size == null) look.size = switch (level) {
        1 => .xxxl,
        2 => .xxl,
        3 => .xl,
        4 => .lg,
        5 => .md,
        else => .sm,
    };
    const el = g.open(@This(), s, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    // 级别给读屏（按级别跳）和本页目录（收集 2、3 级）
    var d: ui.KitDiv = .{ .a11y = .{ .level = comptime ui.Level.of(level) } };
    if (m.truncate) |on| d.text.truncate = if (on) .on else .off;
    if (m.line_clamp) |n| d.text.line_clamp = n;
    if (m.wrap) |w| d.text.wrap_style = w;
    el.patchRoot(&d);
    el.close();
    return el.response();
}

test "标题：大字号收紧字距——H1（xxxl）-0.02em、H2（xxl）-0.01em、H3 不变" {
    const kit = @import("../root.zig");
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .align_items = .start } });
            defer col.end();
            _ = g.heading(1, "标题", .{});
            _ = g.heading(2, "标题", .{});
            _ = g.heading(3, "标题", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{ .width = 600, .height = 300 });
    try h.frame();
    const hs = try h.all(.{ .component = "heading" });
    // 定宽文字：汉字 1em；xxxl 30px、xxl 24px、xl 18px
    try std.testing.expectApproxEqAbs(@as(f32, 2 * (1 - 0.02) * 30), hs[0].box.w, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 2 * (1 - 0.01) * 24), hs[1].box.w, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 2 * 18), hs[2].box.w, 0.5);
}
