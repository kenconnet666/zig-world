//! 时间线：按时间排列的事件（订单进度、操作记录、版本历史、审批流转）。每项一个节点（圆点或图标，带色调）+ 标题、
//! 操作人与时间、说明，节点之间连一条线；可以左右交替；还在进行中时多一项加载指示（pending）。
//! 对照 vue-tsx-pro display/list/Timeline。
//!
//!   var tl = g.timeline("订单进度", .{ .pending = "正在派送" });
//!   defer tl.end();
//!   tl.add("已下单", .{ .time = "10-18 09:12", .icon = &kit.lucide.circle_check });
//!   if (tl.item("修改报价", .{ .actor = "周宁", .time = "10-14 15:40" })) |c| {   说明里放自己的内容
//!       defer c.end();
//!       _ = g.link("比价单.xlsx", .{});
//!       if (c.details()) |d| { defer d.end(); ... }                                “查看详情”点开才建
//!   }
//!
//! 项按显示的顺序写（立即模式）：新的在前时写 `newest_first`（进行中的一项放在最前，收起的旧项在最后）。
//! max_visible 只显示最新的几项，其余收在“展开其余 N 条”后面（按钮在旧的那一端），被收起的项 item 返回 null。
//! 外观同对面：节点列至少 1.5em（圆点、图标、加载指示混排时对齐），圆点 0.75em、图标节点 1.5em 的表面色圆加 2px 色调边；
//! 连接线 2px 淡线；标题中等粗细，操作人（带 1.75em 头像或首字母）和时间小一号次要色；每项下边留 lg。
//! alternate 左右交替（时间在对侧），容器窄于 32em 时排回一侧。
//!
//! 和 vue-tsx-pro 的不同：项是作用域上的方法、按显示顺序写（对面是 items 按时间给、reverse 倒过来）；正序时收起多少按上一帧的
//! 项数算；窄容器按上一帧的宽度算（对面是容器查询）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");
const collapsible = @import("collapsible.zig");

pub const Part = enum {
    root,
    item,
    rail,
    marker,
    marker_icon,
    line,
    content,
    title,
    meta,
    actor,
    /// 操作人的名字
    name,
    time,
    description,
    /// 说明是一段文字时的那段文字
    text,
    opposite,
    toggle_line,
    pub const component = "timeline";
};

pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { size: Size = .inherit };

pub const Own = struct {
    /// 左右交替排布（时间在对侧）；窄的容器里仍是单侧
    alternate: ?bool = null,
    /// 字号档位；不写时继承
    size: ?Size = null,
    /// 还在进行中：多一项，节点是加载指示，内容是它
    pending: ?[]const u8 = null,
    /// 项是新的在前：进行中的一项在最前、收起的旧项在最后（同对面 reverse）
    newest_first: ?bool = null,
    /// 最多显示几项（不算进行中的一项）：只显示最新的这几项，其余收起在“展开其余 N 条”后面
    max_visible: ?u32 = null,
};

pub const docs = .{
    .alternate = "左右交替排布（时间在对侧）；窄的容器里仍是单侧",
    .size = "字号档位；不写时继承",
    .pending = "还在进行中：多一项，节点是加载指示，内容是它",
    .newest_first = "项是新的在前：进行中的一项在最前、收起的旧项在最后",
    .max_visible = "最多显示几项：只显示最新的这几项，其余收起在“展开其余 N 条”后面",
};

pub const managed = .{ .root = .{ .a11y = .{.label} } };
pub const Props = ui.PropsOf(@This());

fn toneColor(t: Tone) ui.Color {
    return switch (t) {
        .neutral => .border_strong,
        .accent => .accent,
        .info => .info_text,
        .success => .success_text,
        .warning => .warning_text,
        .danger => .danger_text,
    };
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column }, .a11y = .{ .role = .group } },
        .item = .{ .layout = .{ .direction = .row, .gap = .md }, .a11y = .{ .role = .group } },
        // 节点列至少有图标节点那么宽：圆点、图标、加载指示混排时各项对得齐
        .rail = .{ .layout = .{ .direction = .column, .align_items = .center, .shrink = .off }, .a11y = .{ .hidden = .on }, .raw = .{ .min_width_em = 1.5 } },
        .marker = .{ .layout = .{ .shrink = .off, .direction = .row, .align_items = .center, .justify = .center }, .look = .{ .radius = .{ .all = .full } }, .raw = .{ .width_em = 0.75, .height_em = 0.75, .margin_px = .{ 5.25, 0, 5.25, 0 } } },
        .marker_icon = icon_mod.box,
        // 连到下一项的线
        .line = .{ .layout = .{ .grow = .on }, .look = .{ .background = .border_muted }, .raw = .{ .width_px = 2, .min_height_em = 1 } },
        .content = .{ .layout = .{ .direction = .column, .gap = .xs, .grow = .on, .min_width = .none, .padding = .{ .bottom = .lg } } },
        .title = .{ .text = .{ .weight = .medium }, .look = .{ .foreground = .text } },
        // 操作人与时间：一行，放不下时换行
        .meta = .{ .layout = .{ .direction = .row, .wrap = .on, .align_items = .center, .gap = .sm, .row_gap = .xs }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        .actor = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs }, .look = .{ .foreground = .text } },
        .time = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        .description = .{ .layout = .{ .direction = .column, .gap = .xs, .align_items = .start }, .look = .{ .foreground = .text } },
        // 交替时对侧的一格（时间）
        .opposite = .{ .layout = .{ .grow = .on, .width = .none, .min_width = .none }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm }, .raw = .{ .padding_px = .{ 1.75, 0, 0, 0 } } },
        // 收起的那几项的位置：节点列一段虚线（同对面起始边 sm 宽的 dashed 边框）
        .toggle_line = .{ .layout = .{ .grow = .on }, .look = .{ .border = .{ .width = .sm, .color = .border_muted, .sides = .left, .dashed = .on } }, .raw = .{ .width_px = 2, .min_height_em = 2 } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size) },
};

const Self = @This();

/// 一项的参数
pub const Item = struct {
    /// 时间（显示的文字）
    time: ?[]const u8 = null,
    /// 说明（一段文字）
    description: ?[]const u8 = null,
    /// 操作人：显示在时间前面（带头像的首字母）
    actor: ?[]const u8 = null,
    /// 操作人的头像图片；不写（或还没加载好）时是首字母（同对面 item.avatar）
    avatar: ?*const ui.Bitmap = null,
    /// 节点的图标；不写时是圆点
    icon: ?*const ui.Vector = null,
    /// 节点的色调，默认 neutral
    tone: Tone = .neutral,
};

/// 跨帧：上一帧写了几项（正序时算收起多少）、收起的展开了没有
const State = struct { total: u32 = 0, expanded: bool = false };

/// 窄于这个宽度（逻辑像素，同对面容器查询的 32em）时交替排布排回一侧
const narrow = 512;

/// 打开着的时间线：`defer tl.end()`
pub const Timeline = struct {
    g: *Gui,
    el: ui.El(Self),
    m: Props,
    s: *State,
    alternate: bool,
    /// 写到第几项（不算进行中的一项）、显示了几项（交替用）
    index: u32 = 0,
    shown: u32 = 0,
    /// 上一个画了的项的连接线（最后一项没有线，end 里藏掉）
    last_line: ?usize = null,

    /// 一项（说明是文字或没有）
    pub fn add(tl: *Timeline, title: []const u8, o: Item) void {
        if (tl.item(title, o)) |c| c.end();
    }

    /// 一项；返回的作用域在说明后面接着放内容（链接、字段差异、详情）；被收起的旧项返回 null
    pub fn item(tl: *Timeline, title: []const u8, o: Item) ?Content {
        const i = tl.index;
        tl.index += 1;
        if (tl.folded(i)) return null;
        return tl.row(title, o, false);
    }

    /// 这一项收不收起：只显示最新的 max_visible 项
    fn folded(tl: *const Timeline, i: u32) bool {
        const max = tl.m.max_visible orelse return false;
        if (tl.s.expanded) return false;
        if (tl.m.newest_first orelse false) return i >= max;
        return tl.s.total > max and i < tl.s.total - max;
    }

    fn hidden(tl: *const Timeline, total: u32) u32 {
        const max = tl.m.max_visible orelse return 0;
        return if (total > max) total - max else 0;
    }

    fn row(tl: *Timeline, title: []const u8, o: Item, pending: bool) Content {
        const g = tl.g;
        const n = tl.shown;
        tl.shown += 1;
        _ = g.core.key((@as(u64, tl.index) << 8) | @intFromBool(pending));
        const it = tl.el.child(.item, title);
        if (pending) it.patchRoot(&.{ .a11y = .{ .busy = .on } });
        // 交替：奇数项左侧放时间、内容在右；偶数项内容在左（靠右对齐）、时间在右
        const end_side = tl.alternate and n % 2 == 1;
        if (tl.alternate and !end_side) it.leaf(.opposite, o.time orelse "");
        if (end_side) tl.contentBox(it, title, o, true).end();
        {
            const rail = it.child(.rail, "");
            defer rail.close();
            if (pending) {
                g.spinner(.{ .look = .{ .foreground = .accent }, .raw = .{ .margin_px = .{ 3.5, 0, 3.5, 0 } } });
            } else if (o.icon) |v| {
                // 图标节点：大一些、表面色底、色调描边
                const mk = rail.child(.marker, "");
                defer mk.close();
                mk.patchRoot(&.{ .look = .{ .foreground = toneColor(o.tone), .background = .surface, .border = .{ .width = .xs, .color = toneColor(o.tone) } }, .raw = .{ .width_em = 1.5, .height_em = 1.5, .margin_px = .{ 0, 0, 0, 0 } } });
                mk.vectorLeaf(.marker_icon, v, null);
            } else {
                rail.leafWith(.marker, "", &.{ .look = .{ .background = toneColor(o.tone) } });
            }
            tl.last_line = g.core.nodes.items.len;
            rail.leaf(.line, "");
        }
        if (end_side) {
            it.leaf(.opposite, o.time orelse "");
            return .{ .g = g, .item = it, .body = null };
        }
        const c = tl.contentBox(it, title, o, false);
        return .{ .g = g, .item = it, .body = c };
    }

    /// 内容：标题、操作人与时间、说明；返回还开着的内容盒（调用方接着放）
    fn contentBox(tl: *Timeline, it: ui.El(Self), title: []const u8, o: Item, end_side: bool) ContentBox {
        const g = tl.g;
        const c = it.child(.content, "");
        if (end_side) c.patchRoot(&.{ .layout = .{ .align_items = .end, .width = .none }, .text = .{ .@"align" = .end } });
        if (tl.alternate and !end_side) c.patchRoot(&.{ .layout = .{ .width = .none } });
        c.leaf(.title, title);
        // 交替时时间在对侧；不交替时在内容里（有操作人时跟在它后面）
        const inline_time = if (tl.alternate) null else o.time;
        if (o.actor) |who| {
            const meta = c.child(.meta, "");
            defer meta.close();
            {
                const a = c.child(.actor, "");
                defer a.close();
                _ = g.avatar(who, .{ .image = o.avatar, .raw = .{ .width_em = 1.75, .height_em = 1.75 } });
                a.leaf(.name, who);
            }
            if (inline_time) |t| meta.leaf(.time, t);
        } else if (inline_time) |t| c.leaf(.time, t);
        const d = c.child(.description, "");
        if (end_side) d.patchRoot(&.{ .layout = .{ .align_items = .end } });
        if (o.description) |text| d.leaf(.text, text);
        return .{ .content = c, .description = d };
    }

    pub fn end(tl: Timeline) void {
        const g = tl.g;
        const total = tl.index;
        tl.s.total = total;
        const newest_first = tl.m.newest_first orelse false;
        // 正序时收起多少按上一帧的项数算：项数变了再排一帧
        var t = tl;
        if (!newest_first) {
            if (tl.m.pending) |p| t.row(p, .{}, true).end();
        }
        const hide = tl.hidden(total);
        if (hide > 0 and newest_first) t.toggleRow(hide);
        // 最后一项没有连接线（倒序时连到收起的按钮）
        if (t.last_line) |li| if (!(hide > 0 and newest_first)) {
            const n = &g.core.nodes.items[li];
            const d = g.core.arena().create(ui.Div) catch @panic("OOM");
            d.* = n.props.*;
            d.look.background = .transparent;
            n.props = d;
        };
        tl.el.close();
    }

    /// 收起的那几项的位置：节点列一段线，内容是展开 / 收起的按钮
    fn toggleRow(tl: *Timeline, hide: u32) void {
        const g = tl.g;
        _ = g.core.key(0x7066_6C65);
        const it = tl.el.child(.item, "");
        defer it.close();
        {
            const rail = it.child(.rail, "");
            defer rail.close();
            rail.leaf(.toggle_line, "");
        }
        const c = it.child(.content, "");
        defer c.close();
        const ex = tl.s.expanded;
        const label = if (ex) g.t(.timeline_show_less) else g.core.fmt("{s} {d} {s}", .{ g.t(.timeline_show_more), hide, g.t(.timeline_more_unit) });
        const r = g.button(label, .{ .variant = .link, .size = .sm, .icon_end = if (ex) &kit.lucide.chevron_up else &kit.lucide.chevron_down, .layout = .{ .align_self = .start }, .a11y = .{ .expanded = if (ex) .yes else .no } });
        if (r.clicked) tl.s.expanded = !ex;
    }
};

const ContentBox = struct {
    content: ui.El(Self),
    description: ui.El(Self),

    fn end(c: ContentBox) void {
        c.description.close();
        c.content.close();
    }
};

/// 一项的内容：在说明后面接着放；`defer c.end()`
pub const Content = struct {
    g: *Gui,
    item: ui.El(Self),
    /// 内容在节点右侧时（交替的偶数项内容已经建完、关上了）
    body: ?ContentBox,

    /// “查看详情”：按钮点开才建（长的内容：完整的对比表、附件、原文）
    pub fn details(c: Content) ?collapsible.Collapse {
        const g = c.g;
        const open = g.state(bool, c.item.id() ^ 0xDE7A_115, false);
        const r = g.button(g.t(.timeline_details), .{ .variant = .link, .size = .sm, .icon_end = if (open.*) &kit.lucide.chevron_up else &kit.lucide.chevron_down, .layout = .{ .align_self = .start } });
        return collapsible.collapsible(g, r, open, .{});
    }

    pub fn end(c: Content) void {
        if (c.body) |b| b.end();
        c.item.close();
    }
};

pub fn timeline(g: *Gui, label: []const u8, o: Props) Timeline {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const s = g.state(State, el.id() ^ 0x7111_E11E, .{});
    const wide = if (g.core.lastRect(el.id())) |r| r[2] / g.core.media.scale >= narrow else true;
    var tl: Timeline = .{ .g = g, .el = el, .m = m, .s = s, .alternate = (m.alternate orelse false) and wide };
    // 新的在前：进行中的一项在最前
    if (m.newest_first orelse false) if (m.pending) |p| tl.row(p, .{}, true).end();
    // 正序且有收起：按钮在最前（旧的那一端）
    if (!(m.newest_first orelse false)) {
        const hide = tl.hidden(s.total);
        if (hide > 0) tl.toggleRow(hide);
    }
    return tl;
}

// ───────────── 测试 ─────────────

test "时间线：节点在左、内容在右；最后一项没有连接线；pending 在最后是加载指示；新的在前 + max_visible 收起旧项、按钮展开" {
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xl } });
            defer col.end();
            {
                var tl = g.timeline("订单", .{ .pending = "正在派送" });
                defer tl.end();
                tl.add("已下单", .{ .time = "10-18 09:12" });
                tl.add("运输中", .{ .time = "10-19 06:20", .icon = &kit.lucide.truck, .tone = .accent, .description = "已到达营业部" });
            }
            var tl = g.timeline("记录", .{ .newest_first = true, .max_visible = 2 });
            defer tl.end();
            for ([_][]const u8{ "第四次", "第三次", "第二次", "第一次" }) |t| {
                if (tl.item(t, .{ .actor = "周宁", .time = "10-14" })) |c| c.end();
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{ .width = 600, .height = 800 });
    const t = std.testing;
    try h.frame();
    const title = try h.get(.{ .component = "timeline", .part = "title", .text = "已下单" });
    const marker = try h.get(.{ .component = "timeline", .part = "marker" });
    try t.expect(marker.box.x + marker.box.w < title.box.x);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "spinner", .part = "root" }));
    const pend = try h.get(.{ .component = "timeline", .part = "title", .text = "正在派送" });
    try t.expect(pend.box.y > title.box.y);
    // 收起：只有最新的两项，按钮写着其余 2 条
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "timeline", .part = "title", .text = "第二次" }));
    // 收起那段的节点列是虚线
    try t.expectEqual(ui.Switch.on, (try h.get(.{ .component = "timeline", .part = "toggle_line" })).node.props.look.border.dashed);
    try h.click(.{ .component = "button", .text = "展开其余 2 条" });
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "timeline", .part = "title", .text = "第一次" }));
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "button", .part = "root", .text = "收起" }));
}
