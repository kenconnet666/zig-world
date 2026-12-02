//! 头像：图片，没有图片时显示后备内容（名字的首字母，没有名字时是人像图标）；头像组叠放并折叠成“+N”。
//! 对照 vue-tsx-pro display/media/Avatar、AvatarGroup。
//!
//!   _ = g.avatar("周一航", .{ .image = &photo });
//!   _ = g.avatar("Ada Lovelace", .{ .size = .lg, .radius = .md, .variant = .solid, .tone = .success });
//!   _ = g.avatar("设计中心", .{ .radius = .md, .fallback_icon = &kit.lucide.building_2 });
//!
//!   var grp = g.avatarGroup("协作者", .{ .max = 4 });     // 头像组：超过 max 的折叠成“+N”
//!   defer grp.end();
//!   for (members) |m| if (grp.next()) { _ = g.avatar(m.name, .{ .image = m.photo }); };
//!
//! 边长是字号的 2.5 倍，默认圆形、浅色底、accent 色调；首字母：中文取最后一个字（通常是名），其他语言取前两个词的首字母。
//! 图片铺满、等比裁掉多的（cover）。读屏念名字（role image）；没有名字、decorative 时（名字已经写在旁边）对读屏隐藏。
//! 头像组：头像的大小随组的 size；第二个起往前叠 0.5em，一圈页面底色的描边把相邻的分开；“+N”和头像一样大、一样叠放，
//! 读屏念“还有 N 人”；total 给了时按它算 N（列表只拿到了一部分时）。
//!
//! 和 vue-tsx-pro 的不同：图片是已经解码好的位图（`ui.Bitmap`），不是地址；加载、失败由调用方管（没有位图就是后备内容）。
//! 头像组的头像是调用方在作用域里建的（立即模式），`next()` 告诉这一个要不要建。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    image,
    fallback,
    /// 后备内容是图标时（没有名字、写了 fallback_icon）
    fallback_icon,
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
    /// 图片；不写（还没加载好、加载失败）时显示后备内容
    image: ?*const ui.Bitmap = null,
    /// 后备内容用这个图标（团队、组织），不用首字母
    fallback_icon: ?*const ui.Vector = null,
};

pub const docs = .{
    .image = "图片（解码好的位图）；不写时显示后备内容",
    .fallback_icon = "后备内容用这个图标（团队、组织）；没有名字时默认是人像图标",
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
        .image = .{ .layout = .{ .width = .fill, .height = .fill } },
        .fallback = .{ .text = .{ .weight = .medium, .line_height = .none } },
        .fallback_icon = icon_box,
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

const icon_box = @import("../base/icon.zig").box;

/// 在头像组里（AvatarGroup 提供）：头像据此叠放
const InGroup = struct {};

/// 叠在组里的外层：一圈页面底色把相邻的分开，第二个起往前叠 0.5em（“+N”也用）
fn stacked(first: bool) ui.KitDiv {
    return .{ .look = .{ .halo = .background }, .raw = .{ .margin_left_em = if (first) null else -0.5 } };
}

pub fn avatar(g: *Gui, name: []const u8, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const first = g.core.childCount() == 0;
    const el = g.open(@This(), name, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    const hidden = (m.decorative orelse false) or name.len == 0;
    var root: ui.KitDiv = if (g.core.inject(InGroup) != null) stacked(first) else .{};
    root.a11y = .{ .role = if (hidden) .none else .image, .hidden = if (hidden) .on else .unset };
    el.patchRoot(&root);
    if (m.image) |b| {
        el.bitmapLeaf(.image, b, &.{ .look = .{ .radius = .{ .all = look.radius } }, .a11y = .{ .hidden = .on } });
    } else if (m.fallback_icon != null or name.len == 0) {
        el.vectorLeaf(.fallback_icon, m.fallback_icon orelse &kit.lucide.user, &.{ .a11y = .{ .hidden = .on } });
    } else {
        var buf: [16]u8 = undefined;
        el.leafWith(.fallback, g.core.fmt("{s}", .{initials(name, &buf)}), &.{ .a11y = .{ .hidden = .on } });
    }
    return el.response();
}

// ───────────── 头像组 ─────────────

/// 头像组：一排头像叠放，超过 max 的折叠成“+N”。协作者、参与人、点赞的人
pub const group = struct {
    pub const Part = enum {
        root,
        /// “+N”的圆（和组里的头像一样大、一样叠放）
        more,
        /// 圆里的文字（对读屏隐藏，读屏念 more 的名称）
        more_text,
        pub const component = "avatar_group";
    };
    pub const Look = struct { size: Size = .inherit };
    pub const Own = struct {
        /// 最多显示几个头像，其余折叠成“+N”；不写时全部显示
        max: ?u32 = null,
        /// 总人数：列表只拿到前几个时给出，“+N”按它算
        total: ?u32 = null,
        size: ?Size = null,
    };
    pub const docs = .{
        .max = "最多显示几个头像，其余折叠成“+N”；不写时全部显示",
        .total = "总人数：列表只拿到前几个时给出，“+N”按它算",
        .size = "字号档位，头像边长是它的 2.5 倍；不写时继承",
    };
    pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(group.Part, group.Look) = .{
        .base = .{
            .root = .{ .layout = .{ .direction = .row, .align_items = .center, .shrink = .off }, .a11y = .{ .role = .group } },
            .more = .{
                .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off },
                .look = .{ .background = .fill, .foreground = .text, .radius = .{ .all = .full } },
                .a11y = .{ .role = .image },
                .raw = .{ .width_em = 2.5, .height_em = 2.5 },
            },
            // 字号缩在文字上：“+N”的圆仍和头像一样大
            .more_text = .{ .text = .{ .weight = .medium, .line_height = .none }, .a11y = .{ .hidden = .on }, .raw = .{ .font_scale = 0.86 } },
        },
        .variants = .{ .size = ui.axisTable(group.Part, .root, "text", "size", Size) },
    };

    /// 打开着的头像组：每个头像前问 `next()`（超过 max 的不建），`defer grp.end()` 补上“+N”
    pub const Scope = struct {
        g: *Gui,
        el: ui.El(group),
        max: ?u32,
        total: ?u32,
        seen: u32 = 0,
        shown: u32 = 0,

        /// 下一个头像要不要建：前 max 个要，之后的只计数
        pub fn next(s: *Scope) bool {
            s.seen += 1;
            if (s.max) |mx| if (s.seen > mx) return false;
            s.shown += 1;
            return true;
        }

        pub fn end(s: Scope) void {
            const hidden = (s.total orelse s.seen) -| s.shown;
            if (hidden > 0) {
                const g = s.g;
                var d = stacked(s.shown == 0);
                d.a11y.label = g.core.fmt("{s}{d}{s}", .{ g.t(.avatar_more_prefix), hidden, g.t(.avatar_more_suffix) });
                const more = s.el.childWith(.more, "", &d);
                more.leaf(.more_text, g.core.fmt("+{d}", .{hidden}));
                more.close();
            }
            s.el.close();
        }
    };
};

/// 头像组：label 是这组人的名称（读屏念“协作者，组”）
pub fn avatarGroup(g: *Gui, label: []const u8, o: group.Props) group.Scope {
    const m = g.resolve(group, o);
    const el = g.open(group, label, &m, g.recipeParts(@TypeOf(group.recipe), &group.recipe, ui.lookOf(group.Look, m)));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    g.provide(InGroup, .{});
    return .{ .g = g, .el = el, .max = m.max, .total = m.total };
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
