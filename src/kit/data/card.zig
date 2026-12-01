//! 卡片：把一组相关内容放在一块表面上，可选的页头、页脚和正文之间有分隔线。对照 vue-tsx-pro display/Card。
//!
//!   var c = g.card(.{ .title = "岩石材质" });     // 有 title 时页头是这行标题，接着进正文
//!   defer c.end();
//!   ...正文...
//!
//!   var c = g.card(.{});                          // 自己写页头、页脚：按顺序开各段（不要的省掉）
//!   defer c.end();
//!   { const h = c.header(.{}); defer h.end(); ... }   // 参数是这一段的部件属性（同 propsHeader）
//!   { const b = c.body(.{}); defer b.end(); ... }
//!   { const f = c.footer(.{}); defer f.end(); ... }   // 页脚默认靠结束边横排、间距 sm
//!
//! 没有 title、也不开各段时，内容直接放在卡片里（卡片自己带内边距），等于只有正文。
//! 默认值同 vue-tsx-pro：surface 样式、内边距 lg、圆角 lg；padding = none 时正文贴边，页头、页脚仍留 sm / md。
//! 和 vue-tsx-pro 的不同（写法）：页头 / 页脚是按顺序开的段，不是传进来的插槽；title 是页头只有一行标题时的简写。
//! 未做（记下，用到再加）：extra（页头结束边的操作，现在写在自己的页头里）、loading 骨架、装饰效果 effect。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    header,
    title,
    body,
    footer,
    pub const component = "card";
};

pub const Variant = enum { surface, outline, elevated, ghost };
pub const Padding = enum { none, xs, sm, md, lg, xl };
pub const Look = struct { variant: Variant = .surface, padding: Padding = .lg, radius: ui.Radius = .lg };

pub const Own = struct {
    title: ?[]const u8 = null,
    variant: ?Variant = null,
    padding: ?Padding = null,
    radius: ?ui.Radius = null,
};

pub const docs = .{
    .title = "页头的标题（页头只有一行标题时的简写）；不写没有页头",
    .variant = "样式：surface 表面色加细边框，outline 只有边框，elevated 浮起的表面加阴影，ghost 没有底色和边框",
    .padding = "内边距档位（页头、正文、页脚各自的）；none 时正文贴边（表格、列表），页头、页脚仍留 sm / md",
    .radius = "圆角",
};

pub const Props = ui.PropsOf(@This());

/// 一条淡边框（只画在某一边）
fn muted(comptime sides: ui.Sides) ui.Border {
    return .{ .width = .xxs, .color = .border_muted, .sides = sides };
}

/// 某一档内边距落到页头、正文、页脚和根（不开各段时内容直接在根里）上
fn pad(comptime s: ui.Space) ui.PartDivs(Part) {
    const d: ui.KitDiv = .{ .layout = .{ .padding = .{ .all = s } } };
    return .{ .root = d, .header = d, .body = d, .footer = d };
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .column, .min_width = .none, .overflow = .clip },
            .look = .{ .foreground = .text, .border = .{ .width = .xxs, .color = .transparent } },
            .a11y = .{ .role = .group },
        },
        .header = .{ .layout = .{ .direction = .column }, .look = .{ .border = muted(.bottom) } },
        .title = .{ .text = .{ .weight = .semibold }, .a11y = .{ .role = .heading } },
        // 正文撑开：网格里被拉齐的几张卡片，页脚都贴着底边
        .body = .{ .layout = .{ .direction = .column, .grow = .on } },
        .footer = .{ .layout = .{ .direction = .row, .justify = .end, .align_items = .center, .gap = .sm }, .look = .{ .border = muted(.top) } },
    },
    .variants = .{
        .variant = .{
            .surface = .{ .root = .{ .look = .{ .background = .surface, .border = .{ .color = .border } } } },
            .outline = .{ .root = .{ .look = .{ .border = .{ .color = .border } } } },
            // 一圈弱边框：深色主题里阴影看不见，卡片仍和页面分得开
            .elevated = .{ .root = .{ .look = .{ .background = .surface_raised, .border = .{ .color = .border_muted }, .shadow = .md } } },
        },
        .padding = .{
            .none = .{
                .root = .{ .layout = .{ .padding = .{ .all = .none } } },
                .header = .{ .layout = .{ .padding = .{ .y = .sm, .x = .md } } },
                .body = .{ .layout = .{ .padding = .{ .all = .none } } },
                .footer = .{ .layout = .{ .padding = .{ .y = .sm, .x = .md } } },
            },
            .xs = pad(.xs),
            .sm = pad(.sm),
            .md = pad(.md),
            .lg = pad(.lg),
            .xl = pad(.xl),
        },
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
    },
};

const Self = @This();

/// 卡片的作用域：`var c = g.card(.{}); defer c.end();`，各段按页头、正文、页脚的顺序开
pub const Card = struct {
    g: *Gui,
    root: ui.El(Self),
    /// 开过段（页头 / 正文 / 页脚）：根不再带内边距
    sectioned: bool = false,
    /// 有 title 时自动开着的正文
    auto_body: ?ui.El(Self) = null,

    /// 页头；o 是这一段的部件属性（同 vue-tsx-pro 的 propsHeader），不改写 `.{}`
    pub fn header(c: *Card, o: ui.KitDiv) ui.Scope(Self) {
        return c.section(.header, &o);
    }
    pub fn body(c: *Card, o: ui.KitDiv) ui.Scope(Self) {
        return c.section(.body, &o);
    }
    /// 页脚：默认靠结束边横排、间距 sm；`.{ .layout = .{ .justify = .between } }` 把操作分到两侧
    pub fn footer(c: *Card, o: ui.KitDiv) ui.Scope(Self) {
        return c.section(.footer, &o);
    }

    pub fn end(c: Card) void {
        if (c.auto_body) |b| b.close();
        c.root.close();
    }

    fn section(c: *Card, comptime p: Part, o: *const ui.KitDiv) ui.Scope(Self) {
        if (c.auto_body) |b| {
            b.close();
            c.auto_body = null;
        }
        if (!c.sectioned) {
            c.sectioned = true;
            c.root.patchRoot(&.{ .layout = .{ .padding = .{ .all = .none } } });
        }
        _ = c.g.core.key(@intFromEnum(p));
        const el = c.root.child(p, "");
        if (!ui.isEmpty(o.*)) el.patchRoot(o);
        return el.scope();
    }
};

pub fn card(g: *Gui, o: Props) Card {
    const m = g.resolve(@This(), o);
    const title = m.title orelse "";
    const el = g.open(@This(), title, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    var c: Card = .{ .g = g, .root = el };
    if (title.len > 0) {
        const h = c.header(.{});
        h.el.leaf(.title, title);
        h.end();
        _ = g.core.key(@intFromEnum(Part.body));
        c.auto_body = el.child(.body, "");
    }
    return c;
}
