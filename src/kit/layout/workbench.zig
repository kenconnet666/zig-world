//! 工作台（参考 JetBrains IDE 的工具窗口）：中间是主内容（编辑器、画布、视口），四周停着工具窗口——项目树、属性、日志、
//! 时间轴；两侧的窄竖条上是它们的图标，点一下显示、再点收起。对照 vue-tsx-pro patterns/Workbench。
//!
//!   var layout: kit.workbench.Layout = .initDefault(&windows);    // 调用方保留（要记住就存盘：是普通的值）
//!   g.workbench("编辑器", &windows, &layout, &app, .{});
//!
//!   // app 的方法（必须 pub）：main 和 window 必须有，header / footer / actions 可选
//!   pub fn main(app: *App, g: *kit.Gui) void { ...画布... }
//!   pub fn window(app: *App, g: *kit.Gui, w: *const kit.workbench.Window) void { switch (w.id) { ... } }
//!   pub fn actions(app: *App, g: *kit.Gui, w: *const kit.workbench.Window) void { ...标题栏里这个窗口自己的按钮... }
//!
//! 同对面：
//! - 停靠：左、右两边各能上下放两个（left / left_bottom、right / right_bottom），下边一个、占满整宽。同一处一次只显示一个；
//!   窗口挪走后空出来的那一处换回停在那里的另一个，挪到一边的下面而上面空着时上面的也显示出来。
//!   左侧竖条的上面一组是左边的窗口，下面一组是停在下边的；右侧竖条是右边的。
//! - 主内容一直在：三层分栏一直都在，收起一边是把那一栏折叠起来——主内容的节点路径不变，状态（滚动、输入、焦点）留着。
//! - 布局（显示哪些、各占多大、挪过的、浮动的）是调用方的 `Layout`，可以整个存下来。
//! - available = false 的窗口不显示、竖条上也没有它；show_when_available 时它变得可用就自动显示，不可用时自动收起。
//! - 标题栏：名字、detail（补充说明）、actions（这个窗口自己的按钮）、⋯ 菜单（移到五处之一、浮动 / 停靠）、收起按钮。
//!   内容默认放进 ScrollArea；scroll = self 时铺满、自己管滚动。
//! - 挪窗口：把竖条上的按钮拖到另一组（经过的组高亮），或者标题栏菜单的“移到”。“浮动”时窗口浮在工作区上面，
//!   拖标题栏挪、拖左右下三条边和下面两个角改大小（不出工作区、最小 160px），“停靠”放回原处。
//! - 里面的组件经 `g.core.inject(kit.workbench.Control)` 拿到 show / hide / toggle / moveTo / float / dock。
//!
//! 和 vue-tsx-pro 的不同：窗口的内容、按钮、顶栏、底栏是 content 的方法（对面是函数 / 插槽）；窗口标识是 u64；
//! 布局是定长的值（最多 16 个窗口有挪过 / 浮动的记录）；竖条按钮的拖动是指针拖（对面是 HTML 拖放）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const scroll_area = @import("scroll_area.zig");

pub const Part = enum {
    root,
    /// 顶栏、底栏之间那一层（两侧竖条和工作区）
    body,
    stripe,
    /// 竖条上的一组按钮（拖按钮进来就停到这一处）
    group,
    stripe_button,
    /// 工作区（分栏和浮动层）
    work,
    main,
    window,
    window_header,
    window_title,
    window_detail,
    window_actions,
    window_body,
    /// 浮动窗口所在的层（盖满工作区，点穿到下面）
    float_layer,
    float,
    /// 浮动窗口改大小的把手
    resize,
    pub const component = "workbench";
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const sub = .{ .stripe_button = button };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .height = .fill, .min_height = .none, .min_width = .none }, .look = .{ .background = .background, .foreground = .text } },
        .body = .{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none } },
        // 竖条宽 2.25rem，靠工作区的一边一条淡线
        .stripe = .{ .layout = .{ .direction = .column, .align_items = .center, .gap = .xxs, .padding = .{ .y = .xs }, .shrink = .off }, .look = .{ .background = .surface_raised, .border = .{ .width = .xxs, .color = .border_muted } }, .a11y = .{ .role = .navigation }, .raw = .{ .width_px = 36 } },
        .group = .{ .layout = .{ .direction = .column, .align_items = .center, .gap = .xxs, .width = .fill }, .look = .{ .radius = .{ .all = .sm } } },
        .work = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none } },
        .main = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none } },
        .window = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none }, .look = .{ .background = .surface }, .a11y = .{ .role = .region } },
        .window_header = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xxs, .shrink = .off, .padding = .{ .left = .sm, .right = .xxs } }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } }, .raw = .{ .min_height_px = 30 } },
        .window_title = .{ .layout = .{ .shrink = .off }, .text = .{ .weight = .semibold, .size = .sm, .wrap = .off } },
        .window_detail = .{ .layout = .{ .min_width = .none, .margin = .{ .left = .xs } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm, .wrap = .off, .truncate = .on } },
        .window_actions = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xxs, .push_end = .on, .shrink = .off } },
        .window_body = .{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .min_width = .none } },
        .float_layer = .{ .layout = .{ .position = .absolute, .inset = .{ .all = .none } }, .input = .{ .passthrough = .on } },
        .float = .{ .layout = .{ .position = .absolute, .direction = .column, .overflow = .clip }, .look = .{ .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md }, .shadow = .lg }, .raw = .{ .left_pct = 0, .top_pct = 0 } },
        .resize = .{ .layout = .{ .position = .absolute }, .a11y = .{ .hidden = .on } },
    },
};

const Self = @This();

/// 工具窗口停在哪
pub const Anchor = enum { left, left_bottom, right, right_bottom, bottom };

/// 一个工具窗口
pub const Window = struct {
    /// 标识（布局里记的是它）
    id: u64,
    /// 名字：标题栏、竖条按钮的名称
    title: []const u8,
    /// 竖条上的图标
    icon: *const ui.Vector,
    /// 停在哪
    anchor: Anchor,
    /// 现在能不能用；false 时不显示，竖条上也没有它
    available: bool = true,
    /// 变得可用时自动显示、不可用时自动收起（跟着正在编辑的东西出现的窗口）
    show_when_available: bool = false,
    /// 标题后面的补充说明（打开的文件、编辑的对象）
    detail: ?[]const u8 = null,
    /// 标题栏里有这个窗口自己的按钮（content.actions 画）
    actions: bool = false,
    /// 内容怎么滚动：area 放进 ScrollArea（默认）；self 铺满，内容自己管滚动（树、表格、画布）
    scroll: enum { area, self } = .area,
};

/// 浮动的窗口：在工作区里的位置、大小（逻辑像素，相对工作区的左上角），开没开着
pub const Float = struct { x: f32 = 48, y: f32 = 48, width: f32 = 420, height: f32 = 320, open: bool = true };

/// 左栏占工作区的宽度、左栏里上面那个占的高度、右栏占（左栏以外的）宽度、右栏里上面那个占的高度、下栏占的高度（百分比）
pub const Sizes = struct { left: f32 = 18, left_split: f32 = 55, right: f32 = 24, right_split: f32 = 55, bottom: f32 = 35 };

pub const max_windows = 16;

/// 挪过或浮动过的窗口的记录
pub const Placement = struct { id: u64, anchor: ?Anchor = null, float: ?Float = null };

/// 布局：每一处显示的窗口、各块的大小、挪过的、浮动的窗口（普通的值，可以整个存盘）
pub const Layout = struct {
    /// 每一处显示的窗口；null 是收着
    shown: std.EnumArray(Anchor, ?u64) = .initFill(null),
    placements: [max_windows]Placement = undefined,
    placement_len: u8 = 0,
    sizes: Sizes = .{},

    /// 默认布局：左、右两边各处显示排在前面的那个窗口，下边收着（等它的窗口变得可用）
    pub fn initDefault(windows: []const Window) Layout {
        var l: Layout = .{};
        for (windows) |w| if (w.anchor != .bottom and l.shown.get(w.anchor) == null) l.shown.set(w.anchor, w.id);
        return l;
    }

    pub fn placement(l: *const Layout, id: u64) ?Placement {
        for (l.placements[0..l.placement_len]) |p| if (p.id == id) return p;
        return null;
    }

    fn placementPtr(l: *Layout, id: u64) *Placement {
        for (l.placements[0..l.placement_len]) |*p| if (p.id == id) return p;
        // 满了就复用最后一条（超过 16 个窗口都挪过的情况很少，丢的是最不重要的一条）
        if (l.placement_len == max_windows) l.placement_len -= 1;
        l.placements[l.placement_len] = .{ .id = id };
        l.placement_len += 1;
        return &l.placements[l.placement_len - 1];
    }

    pub fn floatOf(l: *const Layout, id: u64) ?Float {
        return if (l.placement(id)) |p| p.float else null;
    }
};

/// 工作台的控制：布局加窗口表。里面的组件用 `g.core.inject(kit.workbench.Control)` 拿到，在别处打开某个工具窗口
pub const Control = struct {
    layout: *Layout,
    windows: []const Window,

    pub fn byId(c: Control, id: ?u64) ?*const Window {
        const want = id orelse return null;
        for (c.windows) |*w| if (w.id == want) return w;
        return null;
    }

    /// 窗口停在哪：挪过的按布局，没挪过的按它自己的 anchor
    pub fn anchorOf(c: Control, w: *const Window) Anchor {
        return if (c.layout.placement(w.id)) |p| p.anchor orelse w.anchor else w.anchor;
    }

    /// 这一处现在显示的窗口（不可用的、浮动的、挪走了的算收着）
    pub fn shownAt(c: Control, at: Anchor) ?*const Window {
        const w = c.byId(c.layout.shown.get(at)) orelse return null;
        if (!w.available or c.layout.floatOf(w.id) != null or c.anchorOf(w) != at) return null;
        return w;
    }

    pub fn isShown(c: Control, id: u64) bool {
        const w = c.byId(id) orelse return false;
        if (!w.available) return false;
        if (c.layout.floatOf(id)) |f| return f.open;
        return if (c.shownAt(c.anchorOf(w))) |s| s.id == id else false;
    }

    /// 显示（同一处原来的让开）
    pub fn show(c: Control, id: u64) void {
        const w = c.byId(id) orelse return;
        if (c.layout.placementPtr(id).float) |*f| {
            f.open = true;
            return;
        }
        c.layout.shown.set(c.anchorOf(w), id);
    }

    pub fn hide(c: Control, id: u64) void {
        const w = c.byId(id) orelse return;
        if (c.layout.placement(id)) |p| if (p.float != null) {
            c.layout.placementPtr(id).float.?.open = false;
            return;
        };
        const at = c.anchorOf(w);
        if (c.layout.shown.get(at) == id) c.layout.shown.set(at, null);
    }

    pub fn toggle(c: Control, id: u64) void {
        if (c.isShown(id)) c.hide(id) else c.show(id);
    }

    /// 停到另一处并显示（不再浮动）
    pub fn moveTo(c: Control, id: u64, to: Anchor) void {
        const w = c.byId(id) orelse return;
        const l = c.layout;
        const from = c.anchorOf(w);
        const vacated = l.shown.get(from) == id and from != to;
        if (vacated) l.shown.set(from, null);
        l.shown.set(to, id);
        const p = l.placementPtr(id);
        p.float = null;
        p.anchor = to;
        // 原来那一处显示的是它：空出来以后换上那里的另一个，不留一块空着
        if (vacated) c.refill(from, id);
        // 挪到一边的下面而上面空着时，上面的也显示出来：不然它独占一整边，看不出是在“下面”
        if (to == .left_bottom) c.refill(.left, id);
        if (to == .right_bottom) c.refill(.right, id);
    }

    /// 一处空着时显示停在那里的另一个窗口
    fn refill(c: Control, at: Anchor, except: u64) void {
        if (c.layout.shown.get(at) != null) return;
        for (c.windows) |*w| if (w.id != except and w.available and c.layout.floatOf(w.id) == null and c.anchorOf(w) == at) {
            c.layout.shown.set(at, w.id);
            return;
        };
    }

    /// 浮动并显示（位置、大小沿用上次的）
    pub fn float(c: Control, id: u64) void {
        const w = c.byId(id) orelse return;
        const at = c.anchorOf(w);
        if (c.layout.shown.get(at) == id) c.layout.shown.set(at, null);
        const p = c.layout.placementPtr(id);
        var f = p.float orelse Float{};
        f.open = true;
        p.float = f;
    }

    /// 浮动的放回它停的那一处并显示
    pub fn dock(c: Control, id: u64) void {
        const w = c.byId(id) orelse return;
        c.moveTo(id, c.anchorOf(w));
    }
};

/// 浮动窗口改大小的把手：拖哪几条边
const Edge = enum { left, right, bottom, bottom_left, bottom_right };
/// 浮动窗口最小的大小
const float_min = 160;
const max_groups = 3;

/// 跨帧：竖条上三组的 id（拖放的落点）、浮动层的 id；拖着的竖条按钮、浮动窗口；上一帧各窗口可不可用
const State = struct {
    groups: [max_groups]u64 = @splat(0),
    layer: u64 = 0,
    drag: ?struct { id: u64, active: bool } = null,
    over: ?usize = null,
    fdrag: ?struct { id: u64, edge: ?Edge, start: Float, from: [2]f32, active: bool } = null,
    /// 浮动窗口标题栏和把手的 id（按下时认是拖哪个、拖哪条边）
    handles: std.ArrayList(struct { id: u64, window: u64, edge: ?Edge }) = .empty,
    seen: [max_windows]struct { id: u64, available: bool } = undefined,
    seen_len: usize = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.handles.deinit(gpa);
    }
};

/// 竖条的三组：停在哪几处的窗口归这一组、拖进来停到哪
const groups = [max_groups]struct { anchors: []const Anchor, drop: Anchor }{
    .{ .anchors = &.{ .left, .left_bottom }, .drop = .left },
    .{ .anchors = &.{.bottom}, .drop = .bottom },
    .{ .anchors = &.{ .right, .right_bottom }, .drop = .right },
};

fn groupOf(a: Anchor) usize {
    return switch (a) {
        .left, .left_bottom => 0,
        .bottom => 1,
        .right, .right_bottom => 2,
    };
}

/// content 是指向调用方的指针，方法（pub）：`main(g)`、`window(g, *const Window)` 必须有；`actions(g, *const Window)`、
/// `header(g)`、`footer(g)` 可选
pub fn workbench(g: *Gui, label: []const u8, windows: []const Window, layout: *Layout, content: anytype, o: Props) void {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const ctl: Control = .{ .layout = layout, .windows = windows };
    g.provide(Control, ctl);
    const s = g.state(State, el.id() ^ 0x3B0C_0000, .{});
    const in = g.input();
    const C = @typeInfo(@TypeOf(content)).pointer.child;

    // ─── 跟着正在编辑的东西出现的窗口：变得可用时显示，不可用时收起 ───
    for (windows) |w| if (w.show_when_available) {
        const before: ?bool = for (s.seen[0..s.seen_len]) |x| {
            if (x.id == w.id) break x.available;
        } else null;
        if (before) |b| if (b != w.available) {
            if (w.available) ctl.show(w.id) else ctl.hide(w.id);
        };
    };
    s.seen_len = 0;
    for (windows) |w| if (s.seen_len < max_windows) {
        s.seen[s.seen_len] = .{ .id = w.id, .available = w.available };
        s.seen_len += 1;
    };

    // ─── 拖竖条按钮：移过 4px 就是拖，经过的组高亮，松开在另一组上就停过去（按上一帧各组的位置） ───
    var suppress_click = false;
    s.over = null;
    if (s.drag) |*d| {
        if (d.active) for (s.groups, 0..) |gid, k| if (g.core.lastRect(gid)) |r| {
            if (in.pointer[0] >= r[0] and in.pointer[0] < r[0] + r[2] and in.pointer[1] >= r[1] and in.pointer[1] < r[1] + r[3]) s.over = k;
        };
        if (in.pressed == 0) {
            if (d.active) {
                suppress_click = true;
                if (s.over) |k| if (ctl.byId(d.id)) |w| if (groupOf(ctl.anchorOf(w)) != k) ctl.moveTo(d.id, groups[k].drop);
            }
            s.drag = null;
            s.over = null;
        } else if (!d.active and @abs(in.pointer[0] - in.press_point[0]) + @abs(in.pointer[1] - in.press_point[1]) > 4 * g.core.media.scale) d.active = true;
    }
    floatDrag(g, s, ctl);

    if (@hasDecl(C, "header")) {
        _ = g.core.key(0x4EAD);
        content.header(g);
    }
    _ = g.core.key(0xB0D1);
    const body = el.child(.body, "");
    {
        defer body.close();
        stripe(g, el, s, ctl, .start, suppress_click);
        {
            _ = g.core.key(0x3047);
            const work = el.child(.work, "");
            defer work.close();
            workArea(g, el, s, ctl, content);
            // 浮动的窗口：盖在分栏上面的一层，点穿到下面
            _ = g.core.key(0xF1A7);
            const layer = el.child(.float_layer, "");
            defer layer.close();
            s.layer = layer.id();
            floats(g, el, s, ctl, content);
        }
        stripe(g, el, s, ctl, .end, suppress_click);
    }
    if (@hasDecl(C, "footer")) {
        _ = g.core.key(0xF007);
        content.footer(g);
    }
}

/// 竖条：start 是左边（上面一组左边的窗口、下面一组下边的），end 是右边
fn stripe(g: *Gui, el: ui.El(Self), s: *State, ctl: Control, side: enum { start, end }, suppress_click: bool) void {
    _ = g.core.key(@as(u64, if (side == .start) 0x57A1 else 0x57A2));
    const nav = el.childWith(.stripe, "", &.{
        .look = .{ .border = .{ .sides = if (side == .start) .right else .left } },
        .a11y = .{ .label = g.t(if (side == .start) .workbench_stripe_start else .workbench_stripe_end) },
    });
    defer nav.close();
    const ks: []const usize = if (side == .start) &.{ 0, 1 } else &.{2};
    for (ks) |k| {
        var d: ui.KitDiv = .{};
        if (k == 1) {
            d.layout.justify = .end;
            d.raw.min_height_px = 40;
        } else d.layout.grow = .on;
        if (s.over == k) d.look.background = .accent_soft;
        _ = g.core.key(0x6E00 + @as(u64, k));
        const grp = nav.childWith(.group, "", &d);
        defer grp.close();
        s.groups[k] = grp.id();
        for (ctl.windows) |*w| {
            if (!w.available or groupOf(ctl.anchorOf(w)) != k) continue;
            const shown = ctl.isShown(w.id);
            var p = el.sub(.stripe_button, .{ .size = .sm, .variant = if (shown) .soft else .ghost, .tone = .neutral });
            p.a11y.checked = if (shown) .yes else .no;
            _ = g.core.key(0x57B0_0000 ^ w.id);
            const r = g.iconButton(w.title, w.icon, p);
            g.tooltip(r, w.title, .{});
            if (g.input().press_started and g.input().pressed == r.id) s.drag = .{ .id = w.id, .active = false };
            if (r.clicked and !suppress_click) ctl.toggle(w.id);
        }
    }
}

/// 三层分栏一直在，收起是折叠（分栏的结构一变，里面的主内容就换了节点路径）
fn workArea(g: *Gui, el: ui.El(Self), s: *State, ctl: Control, content: anytype) void {
    const sizes = &ctl.layout.sizes;
    const bottom = ctl.shownAt(.bottom);
    var top: f32 = 100 - sizes.bottom;
    var bottom_hidden = bottom == null;
    _ = g.core.key(0x5B07);
    var outer = g.splitter(&top, .{ .orientation = .vertical, .min_size = 15, .max_size = 95, .collapsible = .end, .collapsed = &bottom_hidden, .collapse_control = .external, .scroll = false });
    if (outer.pane(.start)) {
        const has_left = ctl.shownAt(.left) != null or ctl.shownAt(.left_bottom) != null;
        var left = sizes.left;
        var left_hidden = !has_left;
        _ = g.core.key(0x5B1E);
        var sl = g.splitter(&left, .{ .min_size = 5, .max_size = 60, .collapsible = .start, .collapsed = &left_hidden, .collapse_control = .external, .scroll = false });
        if (sl.pane(.start)) sideWindows(g, el, s, ctl, content, .left, .left_bottom, &sizes.left_split);
        if (sl.pane(.end)) {
            const has_right = ctl.shownAt(.right) != null or ctl.shownAt(.right_bottom) != null;
            var mid = 100 - sizes.right;
            var right_hidden = !has_right;
            _ = g.core.key(0x5B2E);
            var sr = g.splitter(&mid, .{ .min_size = 30, .max_size = 95, .collapsible = .end, .collapsed = &right_hidden, .collapse_control = .external, .scroll = false });
            if (sr.pane(.start)) {
                _ = g.core.key(0x3A1);
                const main = el.child(.main, "");
                content.main(g);
                main.close();
            }
            if (sr.pane(.end)) sideWindows(g, el, s, ctl, content, .right, .right_bottom, &sizes.right_split);
            sr.end();
            sizes.right = 100 - mid;
            if (right_hidden and has_right) hideAt(ctl, &.{ .right, .right_bottom });
        }
        sl.end();
        sizes.left = left;
        if (left_hidden and has_left) hideAt(ctl, &.{ .left, .left_bottom });
    }
    if (outer.pane(.end)) if (bottom) |w| frame(g, el, s, ctl, content, w, false);
    outer.end();
    sizes.bottom = 100 - top;
    if (bottom_hidden) if (bottom) |w| ctl.hide(w.id);
}

/// 分隔条上按 Enter 收起了一边：那边显示的窗口都收起
fn hideAt(ctl: Control, anchors: []const Anchor) void {
    for (anchors) |a| if (ctl.shownAt(a)) |w| ctl.hide(w.id);
}

/// 一边（左或右）：上下两个都显示时上下分开
fn sideWindows(g: *Gui, el: ui.El(Self), s: *State, ctl: Control, content: anytype, top: Anchor, bottom: Anchor, split: *f32) void {
    const a = ctl.shownAt(top);
    const b = ctl.shownAt(bottom);
    if (a != null and b != null) {
        var size = split.*;
        _ = g.core.key(0x5B5D ^ @as(u64, @intFromEnum(top)));
        var sp = g.splitter(&size, .{ .orientation = .vertical, .min_size = 15, .max_size = 85, .scroll = false });
        if (sp.pane(.start)) frame(g, el, s, ctl, content, a.?, false);
        if (sp.pane(.end)) frame(g, el, s, ctl, content, b.?, false);
        sp.end();
        split.* = size;
    } else if (a orelse b) |w| frame(g, el, s, ctl, content, w, false);
}

/// 一个工具窗口：标题栏（名字、补充说明、自己的按钮、⋯ 菜单、收起）和内容。按窗口 id 给 key：一处换了窗口时整个框换新的。
/// floating 时标题栏可以拖（记下它的 id）
fn frame(g: *Gui, el: ui.El(Self), s: *State, ctl: Control, content: anytype, w: *const Window, floating: bool) void {
    const C = @typeInfo(@TypeOf(content)).pointer.child;
    _ = g.core.key(0xF7A0_0000 ^ w.id);
    const sec = el.childWith(.window, "", &.{ .a11y = .{ .label = w.title } });
    defer sec.close();
    {
        _ = g.core.key(0x4EAD);
        const hd = el.childWith(.window_header, "", if (floating) &.{ .input = .{ .cursor = .move } } else null);
        defer hd.close();
        if (floating) s.handles.append(g.core.gpa, .{ .id = hd.id(), .window = w.id, .edge = null }) catch @panic("OOM");
        hd.leaf(.window_title, w.title);
        if (w.detail) |d| {
            const id = hd.leafId(.window_detail, d, null);
            g.tooltip(.{ .id = id }, d, .{});
        }
        _ = g.core.key(0xAC75);
        const acts = el.child(.window_actions, "");
        defer acts.close();
        if (@hasDecl(C, "actions")) if (w.actions) content.actions(g, w);
        // ⋯ 菜单：移到五处之一、浮动 / 停靠
        const options = g.tf(.workbench_options, &.{w.title});
        _ = g.core.key(0x0E7);
        const mr = g.iconButton(options, &kit.lucide.ellipsis, .{ .size = .sm, .variant = .ghost, .tone = .neutral });
        g.tooltip(mr, options, .{});
        if (g.menu(mr, .{})) |menu| {
            defer menu.end();
            menu.groupLabel(g.t(.workbench_move_to));
            const names = [_]kit.Msg{ .workbench_left, .workbench_left_bottom, .workbench_right, .workbench_right_bottom, .workbench_bottom };
            for (std.enums.values(Anchor), names) |a, msg| if (menu.item(g.t(msg), .{})) ctl.moveTo(w.id, a);
            if (ctl.layout.floatOf(w.id) != null) {
                if (menu.item(g.t(.workbench_dock), .{})) ctl.dock(w.id);
            } else if (menu.item(g.t(.workbench_float), .{})) ctl.float(w.id);
        }
        const hide = g.tf(.workbench_hide, &.{w.title});
        _ = g.core.key(0x41DE);
        const hr = g.iconButton(hide, &kit.lucide.minus, .{ .size = .sm, .variant = .ghost, .tone = .neutral });
        g.tooltip(hr, hide, .{});
        if (hr.clicked) ctl.hide(w.id);
    }
    _ = g.core.key(0xB0D7);
    switch (w.scroll) {
        .area => {
            const sc = scroll_area.scrollArea(g, .{ .layout = .{ .grow = .on, .min_height = .none } });
            content.window(g, w);
            sc.end();
        },
        .self => {
            const b = el.child(.window_body, "");
            content.window(g, w);
            b.close();
        },
    }
}

/// 浮动窗口的拖动：拖标题栏挪（移过 3px 才算）、拖边和角改大小；不出工作区（按上一帧浮动层的大小）
fn floatDrag(g: *Gui, s: *State, ctl: Control) void {
    const in = g.input();
    const scale = g.core.media.scale;
    if (in.press_started) for (s.handles.items) |h| if (in.pressed == h.id) {
        if (ctl.layout.floatOf(h.window)) |f| s.fdrag = .{ .id = h.window, .edge = h.edge, .start = f, .from = in.pointer, .active = h.edge != null };
    };
    s.handles.clearRetainingCapacity();
    const d = &(s.fdrag orelse return);
    if (in.pressed == 0) {
        s.fdrag = null;
        return;
    }
    const dx = (in.pointer[0] - d.from[0]) / scale;
    const dy = (in.pointer[1] - d.from[1]) / scale;
    if (!d.active and @abs(dx) + @abs(dy) > 3) d.active = true;
    if (!d.active) return;
    const layer = g.core.lastRect(s.layer);
    const max_x: f32 = if (layer) |r| r[2] / scale else std.math.floatMax(f32);
    const max_y: f32 = if (layer) |r| r[3] / scale else std.math.floatMax(f32);
    // 从画出来的大小开始（收进工作区的窗口比记下的小）
    var st = d.start;
    st.width = @min(st.width, max_x - st.x);
    st.height = @min(st.height, max_y - st.y);
    var f = st;
    if (d.edge) |e| {
        const left = e == .left or e == .bottom_left;
        const right = e == .right or e == .bottom_right;
        const down = e == .bottom or e == .bottom_left or e == .bottom_right;
        if (left) {
            // 左边往里拖到最小宽度为止、往外拖到工作区的左边为止，右边不动
            f.x = std.math.clamp(st.x + dx, 0, st.x + st.width - float_min);
            f.width = st.width + st.x - f.x;
        }
        if (right) f.width = std.math.clamp(st.width + dx, float_min, @max(float_min, max_x - st.x));
        if (down) f.height = std.math.clamp(st.height + dy, float_min, @max(float_min, max_y - st.y));
    } else {
        f.x = std.math.clamp(st.x + dx, 0, @max(0, max_x - st.width));
        f.y = std.math.clamp(st.y + dy, 0, @max(0, max_y - st.height));
    }
    ctl.layout.placementPtr(d.id).float = f;
}

/// 浮动的窗口：按记下的位置大小放在浮动层里（工作区比它小时收进来），左、右、下三条边和下面两个角是改大小的把手
fn floats(g: *Gui, el: ui.El(Self), s: *State, ctl: Control, content: anytype) void {
    const scale = g.core.media.scale;
    const layer = g.core.lastRect(s.layer);
    for (ctl.windows) |*w| {
        if (!w.available) continue;
        const f = ctl.layout.floatOf(w.id) orelse continue;
        if (!f.open) continue;
        const width = if (layer) |r| @min(f.width, r[2] / scale - f.x) else f.width;
        const height = if (layer) |r| @min(f.height, r[3] / scale - f.y) else f.height;
        _ = g.core.key(0xF100_0000 ^ w.id);
        const box = el.childWith(.float, "", &.{ .raw = .{ .translate_px = .{ f.x, f.y }, .width_px = @max(0, width), .height_px = @max(0, height) } });
        defer box.close();
        frame(g, el, s, ctl, content, w, true);
        const edges = [_]struct { e: Edge, d: ui.KitDiv }{
            .{ .e = .left, .d = .{ .input = .{ .cursor = .resize_x }, .raw = .{ .left_pct = 0, .top_pct = 0, .width_px = 6, .height_pct = 100 } } },
            .{ .e = .right, .d = .{ .input = .{ .cursor = .resize_x }, .raw = .{ .left_pct = 100, .top_pct = 0, .width_px = 6, .height_pct = 100, .translate_pct = .{ -100, 0 } } } },
            .{ .e = .bottom, .d = .{ .input = .{ .cursor = .resize_y }, .raw = .{ .left_pct = 0, .top_pct = 100, .width_pct = 100, .height_px = 6, .translate_pct = .{ 0, -100 } } } },
            .{ .e = .bottom_left, .d = .{ .input = .{ .cursor = .resize_nesw }, .raw = .{ .left_pct = 0, .top_pct = 100, .width_px = 12, .height_px = 12, .translate_pct = .{ 0, -100 } } } },
            .{ .e = .bottom_right, .d = .{ .input = .{ .cursor = .resize_nwse }, .raw = .{ .left_pct = 100, .top_pct = 100, .width_px = 12, .height_px = 12, .translate_pct = .{ -100, -100 } } } },
        };
        for (edges, 0..) |e, k| {
            _ = g.core.key(0x3E5_0000 + @as(u64, k));
            const id = box.leafId(.resize, "", &e.d);
            s.handles.append(g.core.gpa, .{ .id = id, .window = w.id, .edge = e.e }) catch @panic("OOM");
        }
    }
}

// ───────────── 测试 ─────────────

const testing = std.testing;
const L = kit.lucide;

const TestApp = struct {
    running: bool = false,
    layout: Layout = .{},
    main_builds: u32 = 0,
    windows: [4]Window = undefined,

    fn init() TestApp {
        var a: TestApp = .{};
        a.windows = .{
            .{ .id = 1, .title = "文件", .icon = &L.file_text, .anchor = .left },
            .{ .id = 2, .title = "大纲", .icon = &L.list_tree, .anchor = .left_bottom },
            .{ .id = 3, .title = "属性", .icon = &L.sliders_horizontal, .anchor = .right, .detail = "Button.tsx" },
            .{ .id = 4, .title = "运行", .icon = &L.scroll_text, .anchor = .bottom, .show_when_available = true, .actions = true },
        };
        a.layout = .initDefault(&a.windows);
        return a;
    }
    pub fn main(a: *TestApp, g: *Gui) void {
        a.main_builds += 1;
        _ = g.text("编辑区", .{});
    }
    pub fn window(_: *TestApp, g: *Gui, w: *const Window) void {
        _ = g.text(g.core.fmt("{s}的内容", .{w.title}), .{});
    }
    pub fn actions(a: *TestApp, g: *Gui, _: *const Window) void {
        if (g.button("停止", .{ .size = .sm, .variant = .ghost }).clicked) a.running = false;
    }
    fn build(g: *Gui, a: *TestApp) void {
        a.windows[3].available = a.running;
        g.workbench("小 IDE", &a.windows, &a.layout, a, .{});
    }
};

test "工作台：默认布局、竖条按钮开关、收起一边时主内容的节点不变、不可用的窗口没有按钮、show_when_available 自动出来和收起" {
    var g = kit.testGui();
    defer g.deinit();
    var a: TestApp = .init();
    var h = ui.Harness(Gui, *TestApp).init(&g, &a, TestApp.build, .{ .width = 1000, .height = 600 });
    for (0..2) |_| try h.frame();
    // 左边上下两个、右边一个，下边收着；“运行”不可用，竖条上没有它
    try testing.expectEqual(@as(usize, 3), h.count(.{ .component = "workbench", .part = "window" }));
    _ = try h.get(.{ .component = "text", .text = "大纲的内容" });
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "button", .text = "运行" }));
    _ = try h.get(.{ .component = "workbench", .part = "window_detail", .text = "Button.tsx" });
    const main_id = (try h.get(.{ .component = "text", .text = "编辑区" })).id();
    const main_box = (try h.get(.{ .component = "workbench", .part = "main" })).box;
    // 竖条按钮：收起“文件”→ 左边只剩大纲；再收起“大纲”→ 左栏折叠，主内容变宽、节点 id 不变
    try h.click(.{ .component = "button", .text = "文件" });
    try h.frame();
    try testing.expect(!Control.isShown(.{ .layout = &a.layout, .windows = &a.windows }, 1));
    try h.click(.{ .component = "button", .text = "大纲" });
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "workbench", .part = "window" }));
    try testing.expectEqual(main_id, (try h.get(.{ .component = "text", .text = "编辑区" })).id());
    try testing.expect((try h.get(.{ .component = "workbench", .part = "main" })).box.w > main_box.w + 100);
    // 运行起来：“运行”窗口自动在下边出来，标题栏里有它自己的“停止”；停止后自动收起
    a.running = true;
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "text", .text = "运行的内容" });
    try h.click(.{ .component = "button", .text = "停止" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "text", .text = "运行的内容" }));
    try testing.expectEqual(main_id, (try h.get(.{ .component = "text", .text = "编辑区" })).id());
}

test "工作台：挪窗口补位（移走后换上另一个、挪到下面时上面的显示出来）、浮动与停靠、拖竖条按钮到右边、拖浮动窗口的标题栏和右下角" {
    var g = kit.testGui();
    defer g.deinit();
    var a: TestApp = .init();
    const ctl: Control = .{ .layout = &a.layout, .windows = &a.windows };
    // 把“文件”挪到右下：左上空了——没有别的停在左上；右上本来就是属性
    ctl.moveTo(1, .right_bottom);
    try testing.expect(ctl.isShown(1) and ctl.isShown(3));
    try testing.expect(ctl.shownAt(.left) == null);
    // 属性收起后把“大纲”挪到右下：文件让开，右上空着 → 属性显示出来
    ctl.hide(3);
    ctl.moveTo(2, .right_bottom);
    try testing.expect(ctl.isShown(2) and ctl.isShown(3) and !ctl.isShown(1));
    // 浮动 / 停靠
    ctl.float(3);
    try testing.expect(ctl.isShown(3) and ctl.shownAt(.right) == null);
    var h = ui.Harness(Gui, *TestApp).init(&g, &a, TestApp.build, .{ .width = 1000, .height = 600 });
    for (0..2) |_| try h.frame();
    const fl = try h.get(.{ .component = "workbench", .part = "float" });
    try testing.expectApproxEqAbs(@as(f32, 420), fl.box.w, 0.5);
    // 拖标题栏右移 100、下移 20
    // 浮动层在分栏后面：最后一个标题栏是浮动窗口的
    const headers = try h.all(.{ .component = "workbench", .part = "window_header" });
    const hd = headers[headers.len - 1];
    const x0 = fl.box.x;
    h.pointer.x, h.pointer.y = .{ hd.box.x + 60, hd.box.y + hd.box.h / 2 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += 100;
    h.pointer.y += 20;
    try h.frame();
    h.pointer.down = false;
    for (0..2) |_| try h.frame();
    try testing.expectApproxEqAbs(@as(f32, 148), a.layout.floatOf(3).?.x, 0.5);
    try testing.expectApproxEqAbs(x0 + 100, (try h.get(.{ .component = "workbench", .part = "float" })).box.x, 0.5);
    // 拖右下角：宽高各 -300 → 夹到最小 160
    const corner = (try h.all(.{ .component = "workbench", .part = "resize" }))[4];
    h.pointer.x, h.pointer.y = corner.center();
    h.pointer.down = true;
    try h.frame();
    h.pointer.x -= 300;
    h.pointer.y -= 300;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(f32, 160), a.layout.floatOf(3).?.width);
    try testing.expectEqual(@as(f32, 160), a.layout.floatOf(3).?.height);
    ctl.dock(3);
    try testing.expect(ctl.layout.floatOf(3) == null and ctl.shownAt(.right).?.id == 3);
    // 拖左侧竖条上的“文件”按钮（现在停在右下，在右侧竖条）到左侧竖条的上面一组 → 停回左上
    for (0..2) |_| try h.frame();
    const btn = try h.get(.{ .component = "button", .text = "文件" });
    const grp = (try h.all(.{ .component = "workbench", .part = "group" }))[0];
    h.pointer.x, h.pointer.y = btn.center();
    h.pointer.down = true;
    try h.frame();
    h.pointer.x, h.pointer.y = .{ grp.box.x + grp.box.w / 2, grp.box.y + 100 };
    try h.frame();
    try h.frame();
    try testing.expectEqual(ui.Color.accent_soft, (try h.all(.{ .component = "workbench", .part = "group" }))[0].node.props.look.background);
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(Anchor.left, ctl.anchorOf(&a.windows[0]));
    try testing.expect(ctl.isShown(1));
}
