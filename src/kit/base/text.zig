//! 正文文字：字号、字重、色调、对齐。对照 vue-tsx-pro base/Text（Text、Strong、Small 由同一套生成）。
//! 不写的属性都继承上下文；Strong 默认 semibold、Small 默认 xs。
//!
//!   _ = ui.text("资源加载完成", .{ .tone = .muted, .size = .sm });
//!   _ = ui.strong("¥149", .{});
//!   _ = ui.small("© 2026", .{});
//!
//! 和 vue-tsx-pro 的不同：没有 Paragraph（段落之间的距离交给 Flex 的 gap，换行方式 pretty 等整形）、Em / Sub / Sup / Del / Ins（编辑器用不上，
//! 用到再加）；truncate、lineClamp、numeric、mono 等文字整形做好再接（属性里已有位置：text.truncate / tabular / family）。
const ui = @import("ui");
const Context = @import("../root.zig").Context;

pub const Part = enum {
    root,
    pub const component = "text";
};

/// 字号档位；inherit 跟着上下文
pub const Size = enum { inherit, xs, sm, md, lg, xl, xxl, xxxl };
pub const Weight = enum { inherit, regular, medium, semibold, bold };
/// 色调（同 vue-tsx-pro TextTone）；inherit 跟着上下文
pub const Tone = enum { inherit, neutral, muted, accent, danger, success, warning, info };
pub const Align = enum { inherit, start, center, end };

pub const Look = struct { size: Size = .inherit, weight: Weight = .inherit, tone: Tone = .inherit, @"align": Align = .inherit };

pub const Own = struct {
    size: ?Size = null,
    weight: ?Weight = null,
    tone: ?Tone = null,
    @"align": ?Align = null,
};

pub const docs = .{
    .size = "字号档位；不写时继承（Small 默认 xs）",
    .weight = "字重；不写时继承（Strong 默认 semibold）",
    .tone = "色调：muted 次要说明，其余是品牌色和提示色的文字色；不写时继承",
    .@"align" = "水平对齐；不写时继承",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .weight = ui.axisTable(Part, .root, "text", "weight", Weight),
        .tone = toneTable(Part),
        .@"align" = ui.axisTable(Part, .root, "text", "align", Align),
    },
};

/// 色调 → 根的文字色（Text、Heading 共用）
pub fn toneTable(comptime P: type) std.enums.EnumFieldStruct(Tone, ui.PartDivs(P), .{}) {
    const T = ui.PartDivs(P);
    const one = struct {
        fn f(c: ui.Color) T {
            var ps: T = .{};
            ps.root.look.foreground = c;
            return ps;
        }
    }.f;
    return .{ .neutral = one(.text), .muted = one(.text_muted), .accent = one(.accent_text), .danger = one(.danger_text), .success = one(.success_text), .warning = one(.warning_text), .info = one(.info_text) };
}

const std = @import("std");

fn show(u: *Context, s: []const u8, o: Props, comptime defaults: Look) ui.Response {
    const m = u.resolve(@This(), o);
    var look = ui.lookOf(Look, m);
    if (m.size == null) look.size = defaults.size;
    if (m.weight == null) look.weight = defaults.weight;
    const el = u.open(@This(), s, &m, u.recipeParts(@TypeOf(recipe), &recipe, look));
    el.close();
    return el.response();
}

/// 文字：不加任何默认样式，全部继承上下文
pub fn text(u: *Context, s: []const u8, o: Props) ui.Response {
    return show(u, s, o, .{});
}

/// 重要的内容：默认字重 semibold
pub fn strong(u: *Context, s: []const u8, o: Props) ui.Response {
    return show(u, s, o, .{ .weight = .semibold });
}

/// 附注、版权、细则：默认字号 xs
pub fn small(u: *Context, s: []const u8, o: Props) ui.Response {
    return show(u, s, o, .{ .size = .xs });
}
