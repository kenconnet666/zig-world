//! 标题。对照 vue-tsx-pro base/Heading（H1～H6）：默认字号按级别（H1 xxxl、H2 xxl、H3 xl、H4 lg、H5 md、H6 sm），
//! 字重默认 semibold（微软雅黑没有 500，500 会落成常规、和正文分不出），紧凑行高；size 可以单独改：视觉层级和文档结构分开。
//!
//!   _ = g.heading(1, "订单详情", .{});
//!   _ = g.heading(2, "收货地址", .{ .size = .lg });
//!
//! 级别要连续，不要为了字号跳级（字号用 size 改）。
//! 和 vue-tsx-pro 的不同：级别是参数（vue-tsx-pro 是六个组件，因为它们是不同的 HTML 元素）；没有锚点链接（桌面上没有地址栏）；
//! 大字号收紧字距、balance 换行等文字整形做好再接。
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
};

pub const docs = .{
    .size = "字号档位；不写时按级别（1 xxxl、2 xxl、3 xl、4 lg、5 md、6 sm）",
    .weight = "字重，默认 semibold",
    .tone = "色调；不写时继承",
    .@"align" = "水平对齐；不写时继承",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .level } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .text = .{ .line_height = .tight }, .a11y = .{ .role = .heading } } },
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", text.Size),
        .weight = ui.axisTable(Part, .root, "text", "weight", text.Weight),
        .tone = text.toneTable(Part),
        .@"align" = ui.axisTable(Part, .root, "text", "align", text.Align),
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
    const d: ui.KitDiv = .{ .a11y = .{ .level = comptime ui.Level.of(level) } };
    el.patchRoot(&d);
    el.close();
    return el.response();
}
