//! 标记：状态、计数、分类等短文字，只展示、不可交互（能关闭或选择的用 Tag）。对照 vue-tsx-pro base/Badge。
//!
//!   _ = g.badge("已发货", .{ .tone = .success });
//!   _ = g.badge("12", .{ .variant = .solid, .tone = .danger, .radius = .full });
//!   _ = g.badge("待审核", .{ .tone = .warning, .dot = true });   文字前一个同色的圆点：表格里的状态
//!
//! 默认值同 vue-tsx-pro：soft 样式、中性色、字号 sm、圆角 sm；一行高 1.75em，不随内容的图标撑高。
//! 样式 × 色调的色表（`status_compounds`）和 Tag、Alert 共用（同 vue-tsx-pro 的 statusToneCompound）。
//!
//! 状态映射（`StatusMap(E)`，同 vue-tsx-pro createStatusMap）：一处写好每种状态的名字、色调、图标、说明，标记、表格的状态列、
//! 筛选的选项共用，枚举的顺序就是阶段的顺序：
//!
//!   const tasks: kit.badge.StatusMap(Task) = .init(.{ .pending = .{ .label = "待启动", .tone = .neutral }, ... });
//!   _ = g.statusBadge(tasks, task.status, .{ .radius = .full });    名字和色调取自映射，文字前一个同色的圆点
//!   _ = g.select("状态", &filter, &tasks.options(), .{});
//!
//! 和 vue-tsx-pro 的不同：状态是枚举（对面是字符串 key，不认识的 key 显示成中性色；枚举没有不认识的）。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const icon_mod = @import("icon.zig");

pub const Part = enum {
    root,
    icon,
    dot,
    label,
    pub const component = "badge";
};

/// 标记和提示的样式：实底（最醒目，计数、状态点）、浅色底（默认）、浅色底加描边、只有描边
pub const Variant = enum { solid, soft, surface, outline };
pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl };

pub const Look = struct { variant: Variant = .soft, tone: Tone = .neutral, size: Size = .sm, radius: ui.Radius = .sm };

pub const Own = struct {
    variant: ?Variant = null,
    tone: ?Tone = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 文字前的图标
    icon: ?*const ui.Vector = null,
    /// 文字前一个同色的圆点（没有图标时）
    dot: ?bool = null,
};

pub const docs = .{
    .variant = "样式：solid 实底最醒目（计数、状态点）、soft 浅色底（默认）、surface 浅色底加描边、outline 只有描边",
    .tone = "色调，与 Button、Alert 同一套；默认 neutral",
    .size = "字号档位，默认 sm；表格、密集列表里可以用 xs",
    .radius = "圆角，默认 sm；表格里的状态常用 none，和表格的直线对齐",
    .icon = "文字前的图标",
    .dot = "文字前一个同色的圆点（没有图标时）：表格、列表里的状态，比整块底色更轻",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 每种样式都留出边框的位置（实底、浅色底时透明），切换样式时尺寸不变
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .padding = .{ .x = .sm }, .min_height = .md, .shrink = .off },
            .look = .{ .border = .{ .width = .xxs, .color = .transparent } },
            .text = .{ .weight = .medium, .line_height = .tight, .wrap = .off },
        },
        .icon = icon_mod.box,
        .dot = .{ .layout = .{ .width = .xxs, .height = .xxs, .shrink = .off }, .look = .{ .radius = .{ .all = .full } }, .a11y = .{ .hidden = .on } },
        .label = .{ .layout = .{ .min_width = .none } },
    },
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
    },
    .compound = &status_compounds(Part, Look, .root, .dot),
};

/// 样式 × 色调 → 文字色、底色、描边（中性色的实底是反色表面、浅底是填充、描边是普通边框）；圆点跟着文字色。
/// L 是组件的档位（要有 variant: Variant、tone: Tone），part 是上色的部件，dot 是跟着文字色的圆点部件（没有就写 null）。
/// Tag、Alert 用同一张表
pub fn status_compounds(comptime P: type, comptime L: type, comptime part: P, comptime dot: ?P) [@typeInfo(Variant).@"enum".field_names.len * @typeInfo(Tone).@"enum".field_names.len]ui.Recipe(P, L).Compound {
    @setEvalBranchQuota(10_000);
    const C = ui.Recipe(P, L).Compound;
    var list: [@typeInfo(Variant).@"enum".field_names.len * @typeInfo(Tone).@"enum".field_names.len]C = undefined;
    var i = 0;
    for (@typeInfo(Variant).@"enum".field_names) |v| for (@typeInfo(Tone).@"enum".field_names) |t| {
        const tok = struct {
            fn c(comptime suffix: []const u8) ui.Color {
                return @field(ui.Color, t ++ suffix);
            }
        }.c;
        const neutral = @field(Tone, t) == .neutral;
        const look: ui.Look = switch (@field(Variant, v)) {
            .solid => .{ .background = tok(""), .foreground = tok("_contrast") },
            .soft => .{ .background = tok("_soft"), .foreground = tok("_text") },
            .surface => .{ .background = if (neutral) .surface else tok("_soft"), .foreground = tok("_text"), .border = .{ .color = tok("_border") } },
            .outline => .{ .foreground = tok("_text"), .border = .{ .color = tok("_border") } },
        };
        var parts: ui.PartDivs(P) = .{};
        @field(parts, @tagName(part)) = .{ .look = look };
        if (dot) |d| @field(parts, @tagName(d)) = .{ .look = .{ .background = look.foreground } };
        list[i] = .{ .when = .{ .variant = @field(Variant, v), .tone = @field(Tone, t) }, .parts = parts };
        i += 1;
    };
    return list;
}

/// 一种状态的外观与文案
pub const Status = struct {
    label: []const u8,
    tone: Tone = .neutral,
    /// 名字前的图标；不写时 statusBadge 画一个同色的圆点
    icon: ?*const ui.Vector = null,
    /// 说明：筛选项里显示
    description: ?[]const u8 = null,
};

/// 状态映射：E 是状态枚举，枚举的顺序就是阶段的顺序
pub fn StatusMap(comptime E: type) type {
    return struct {
        defs: std.enums.EnumArray(E, Status),

        const M = @This();
        const count = @typeInfo(E).@"enum".field_names.len;

        pub fn init(defs: std.enums.EnumFieldStruct(E, Status, null)) M {
            return .{ .defs = .init(defs) };
        }
        pub fn get(m: M, e: E) Status {
            return m.defs.get(e);
        }
        /// 在阶段里的位置（从 0 起）
        pub fn order(_: M, e: E) usize {
            return std.enums.EnumIndexer(E).indexOf(e);
        }
        /// 给 Select、筛选用的选项：value 是状态，带名字、图标与说明
        pub fn options(m: M) [count]@import("../input/select.zig").Option(E) {
            var out: [count]@import("../input/select.zig").Option(E) = undefined;
            for (&out, 0..) |*o, i| {
                const e = std.enums.EnumIndexer(E).keyForIndex(i);
                const d = m.defs.get(e);
                o.* = .{ .value = e, .label = d.label, .icon = d.icon, .description = d.description };
            }
            return out;
        }
    };
}

/// 按状态映射显示的标记：名字、色调、图标取自映射，没有图标时文字前一个同色的圆点（o 里可以改样式、形状）
pub fn statusBadge(g: *Gui, map: anytype, value: anytype, o: Props) ui.Response {
    const s = map.get(value);
    var p = o;
    if (p.tone == null) p.tone = s.tone;
    if (p.icon == null) p.icon = s.icon;
    if (p.dot == null) p.dot = true;
    return badge(g, s.label, p);
}

pub fn badge(g: *Gui, label: []const u8, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    if (m.icon) |v| el.vectorLeaf(.icon, v, null) else if (m.dot orelse false) el.leaf(.dot, "");
    if (label.len > 0) el.leaf(.label, label);
    return el.response();
}

test "标记：默认 soft 中性、字号 sm；solid danger 是实底反白；圆点跟着文字色" {
    const kit = @import("../root.zig");
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const row = g.flex(.{});
            defer row.end();
            _ = g.badge("草稿", .{});
            _ = g.badge("12", .{ .variant = .solid, .tone = .danger, .radius = .full });
            _ = g.badge("待审核", .{ .tone = .warning, .dot = true });
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 400, .height = 100 });
    try h.frame();
    const draft = try h.get(.{ .component = "badge", .text = "草稿" });
    try std.testing.expectEqual(ui.Color.neutral_soft, draft.node.props.look.background);
    try std.testing.expectEqual(ui.TextSize.sm, draft.node.props.text.size);
    const count = try h.get(.{ .component = "badge", .text = "12" });
    try std.testing.expectEqual(ui.Color.danger, count.node.props.look.background);
    try std.testing.expectEqual(ui.Color.danger_contrast, count.node.props.look.foreground);
    const dot = try h.get(.{ .component = "badge", .part = "dot" });
    try std.testing.expectEqual(ui.Color.warning_text, dot.node.props.look.background);
}
