//! 头像：显示名字的首字母（以后加上图片：图片没加载好或失败时显示首字母）。对照 vue-tsx-pro display/media/Avatar。
//!
//!   _ = g.avatar("周一航", .{});
//!   _ = g.avatar("Ada Lovelace", .{ .size = .lg, .radius = .md, .variant = .solid, .tone = .success });
//!
//! 边长是字号的 2.5 倍，默认圆形、浅色底、accent 色调；首字母：中文取最后一个字（通常是名），其他语言取前两个词的首字母。
//! 读屏念名字（role image）；decorative 时（名字已经写在旁边）对读屏隐藏。
//!
//! 未做（记下）：图片（src，要等图片加载和纹理上传）、没有名字时的人像图标、头像组（AvatarGroup）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    fallback,
    pub const component = "avatar";
};

pub const Variant = enum { soft, solid };
pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl, xxl, xxxl };
pub const Look = struct { variant: Variant = .soft, tone: Tone = .accent, size: Size = .inherit, radius: ui.Radius = .full };

pub const Own = struct {
    variant: ?Variant = null,
    tone: ?Tone = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 只是装饰：名字已经写在旁边时对读屏隐藏
    decorative: ?bool = null,
};

pub const docs = .{
    .variant = "后备内容的底色：soft 浅色底（默认），solid 实底",
    .tone = "后备内容的色调，默认 accent",
    .size = "字号档位，头像边长是它的 2.5 倍；inherit 跟着上下文",
    .radius = "圆角，默认 full（圆形）；团队、组织的图标常用 md",
    .decorative = "只是装饰：名字已经写在旁边时对读屏隐藏",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .hidden } } };
pub const Props = ui.PropsOf(@This());

/// 样式 × 色调的底色和字色（同 vue-tsx-pro statusToneStyles 的 soft / solid）
fn toneCompounds() [2 * @typeInfo(Tone).@"enum".field_names.len]ui.Recipe(Part, Look).Compound {
    @setEvalBranchQuota(5000);
    var list: [2 * @typeInfo(Tone).@"enum".field_names.len]ui.Recipe(Part, Look).Compound = undefined;
    for (@typeInfo(Tone).@"enum".field_names, 0..) |name, i| {
        const tone = @field(Tone, name);
        const neutral = tone == .neutral;
        list[2 * i] = .{ .when = .{ .variant = .soft, .tone = tone }, .parts = .{ .root = .{ .look = .{
            .background = if (neutral) .fill else @field(ui.Color, name ++ "_soft"),
            .foreground = if (neutral) .text else @field(ui.Color, name ++ "_text"),
        } } } };
        list[2 * i + 1] = .{ .when = .{ .variant = .solid, .tone = tone }, .parts = .{ .root = .{ .look = .{
            .background = if (neutral) .inverse_surface else @field(ui.Color, name),
            .foreground = if (neutral) .inverse_text else @field(ui.Color, name ++ "_contrast"),
        } } } };
    }
    return list;
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off, .overflow = .clip },
            .raw = .{ .width_em = 2.5, .height_em = 2.5 },
        },
        .fallback = .{ .text = .{ .weight = .medium, .line_height = .none } },
    },
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
    },
    .compound = &toneCompounds(),
};

/// 名字的首字母：中文取最后一个字（通常是名），其他语言取前两个词的首字母（大写）；写进 buf
pub fn initials(name: []const u8, buf: *[16]u8) []const u8 {
    const trimmed = std.mem.trim(u8, name, " \t");
    if (trimmed.len == 0) return "";
    var it = std.unicode.Utf8View.initUnchecked(trimmed).iterator();
    var last: []const u8 = "";
    var cjk = false;
    while (it.nextCodepointSlice()) |s| {
        const cp = std.unicode.utf8Decode(s) catch continue;
        if (cp >= 0x3400 and cp <= 0x9FFF) cjk = true;
        last = s;
    }
    if (cjk) return last;
    var n: usize = 0;
    var words = std.mem.tokenizeAny(u8, trimmed, " \t");
    const first = words.next().?;
    var last_word: ?[]const u8 = null;
    while (words.next()) |w| last_word = w;
    for ([_]?[]const u8{ first, last_word }) |maybe| if (maybe) |w| {
        const len = std.unicode.utf8ByteSequenceLength(w[0]) catch 1;
        for (w[0..@min(len, w.len)]) |c| {
            buf[n] = std.ascii.toUpper(c);
            n += 1;
        }
    };
    return buf[0..n];
}

pub fn avatar(g: *Gui, name: []const u8, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), name, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    const hidden = (m.decorative orelse false) or name.len == 0;
    el.patchRoot(&.{ .a11y = .{ .role = if (hidden) .none else .image, .hidden = if (hidden) .on else .unset } });
    var buf: [16]u8 = undefined;
    el.leafWith(.fallback, g.core.fmt("{s}", .{initials(name, &buf)}), &.{ .a11y = .{ .hidden = .on } });
    return el.response();
}

test "头像：首字母（中文取最后一个字、英文取前两个词的首字母）、边长 2.5em、读屏念名字" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("航", initials("周一航", &buf));
    try std.testing.expectEqualStrings("AL", initials("ada lovelace", &buf));
    try std.testing.expectEqualStrings("A", initials(" Ada ", &buf));
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            _ = g.avatar("周一航", .{});
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{});
    try h.frame();
    const a = try h.get(.{ .component = "avatar" });
    try std.testing.expectApproxEqAbs(@as(f32, 35), a.box.w, 0.5);
    try std.testing.expectEqual(ui.Role.image, a.node.props.a11y.role);
    try std.testing.expectEqualStrings("航", (try h.get(.{ .component = "avatar", .part = "fallback" })).node.text);
}
