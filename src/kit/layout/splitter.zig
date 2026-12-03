//! 分栏：两栏并排（或上下），中间的分隔条拖动调整比例，一侧可以收起。收件箱（左列表、右预览）、主从视图、
//! 编辑与预览、编辑器的场景树与属性面板。对照 vue-tsx-pro layout/Splitter。
//!
//!   var sp = g.splitter(&app.list_size, .{ .collapsible = .end, .collapsed = &app.preview_hidden, .raw = .{ .height_px = 256 } });
//!   defer sp.end();
//!   if (sp.pane(.start)) { ...列表... }     // 两栏依次写；收起的那一栏返回 false（不用建内容）
//!   if (sp.pane(.end)) { ...预览... }
//!
//! size 是起始一栏占的百分比（调用方存着，拖动时夹在 min_size～max_size 之间）；双击分隔条回到第一次见到的比例。
//! 分隔条按 WAI-ARIA 的 Window Splitter 模式：role separator、可聚焦，←/→（上下排列时 ↑/↓）每次调 5%，
//! Home / End 到最小 / 最大，Enter 收起或展开可收起的那一侧；拖动、按键调比例时收着的一侧自动展开。
//! 写了 collapsible 时分隔条中间有收起、展开的小按钮（不进 Tab 顺序）；collapse_control = .external 时不画按钮，
//! 收起时分隔条也不显示（Workbench 两侧的竖条、工具栏上的开关管收起）。两栏各自滚动（浮层滚动条，同 ScrollArea）。
//! 外观同对面：分隔条那一格宽（高）space md，看得见的是中间 1px 的淡边框色细线，悬停、拖动时 3px 深色，键盘聚焦时 3px 强调色；
//! bordered 时外面一圈边框、圆角 lg、表面色。外层要给高度（默认占满父级）。
//!
//! 和 vue-tsx-pro 的不同：两栏是作用域里依次写的段（对面是 start / end 两个插槽）；没做从右到左排版的镜像、触屏扩大命中区。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const scroll_area = @import("scroll_area.zig");

pub const Part = enum {
    root,
    start,
    end,
    /// 一栏里的滚动区域
    scroll,
    /// 分隔条所在的格
    track,
    /// 分隔条（role separator）
    handle,
    /// 看得见的细线
    line,
    /// 收起、展开按钮
    toggle,
    pub const component = "splitter";
};

pub const Orientation = enum { horizontal, vertical };
pub const Side = enum { start, end };
pub const CollapseControl = enum { button, external };
pub const Look = struct { orientation: Orientation = .horizontal, bordered: bool = false };

pub const Own = struct {
    orientation: ?Orientation = null,
    /// 起始一栏最少占多少（百分比），默认 20
    min_size: ?f32 = null,
    /// 起始一栏最多占多少（百分比），默认 80
    max_size: ?f32 = null,
    /// 外面一圈边框、圆角与表面色
    bordered: ?bool = null,
    /// 哪一侧可以收起；不写时不能收起
    collapsible: ?Side = null,
    /// 可收起的那一侧收着（调用方存着）
    collapsed: ?*bool = null,
    /// 收起、展开由谁管：button 分隔条中间的小按钮（默认）；external 外面的控件，收起时分隔条也不显示
    collapse_control: ?CollapseControl = null,
    /// 分隔条的读屏名称，默认“调整分栏”
    label: ?[]const u8 = null,
    /// 两栏各自滚动（默认）；false 时栏不滚动、内容铺满（套分栏、自己管滚动的内容）
    scroll: ?bool = null,
};

pub const docs = .{
    .orientation = "两栏的排法：horizontal 左右并排（默认）、vertical 上下排列",
    .min_size = "起始一栏最少占多少（百分比），默认 20",
    .max_size = "起始一栏最多占多少（百分比），默认 80",
    .bordered = "外面一圈边框、圆角与表面色：独立成块",
    .collapsible = "哪一侧可以收起（start / end）；不写时不能收起",
    .collapsed = "可收起的那一侧收着：调用方存着，组件按按钮、Enter、拖动改它",
    .collapse_control = "收起由谁管：button 分隔条中间的小按钮（默认）；external 外面的控件，收起时分隔条也不显示",
    .label = "分隔条的读屏名称，默认“调整分栏”",
    .scroll = "两栏各自滚动，默认 true；false 时栏不滚动、内容铺满（套分栏、自己管滚动的内容，如 Workbench）",
};

pub const managed = .{ .handle = .{ .a11y = .{ .role, .label, .value_text } } };
pub const sub = .{ .scroll = scroll_area, .toggle = button };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .row, .width = .fill, .height = .fill, .min_width = .none, .min_height = .none } },
        .start = .{ .layout = .{ .direction = .column, .min_width = .none, .min_height = .none, .overflow = .clip } },
        .end = .{ .layout = .{ .direction = .column, .min_width = .none, .min_height = .none, .overflow = .clip } },
        .scroll = .{ .layout = .{ .grow = .on, .min_height = .none } },
        // 分隔条所在的格：分隔条铺满它，收起按钮叠在中间
        .track = .{ .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off } },
        .handle = .{
            .layout = .{ .position = .absolute, .inset = .{ .all = .none } },
            .input = .{ .focusable = .on },
            .a11y = .{ .role = .separator },
            .states = .{ .focus = .{ .ring = .transparent } },
        },
        .line = .{ .input = .{ .passthrough = .on } },
        // 收起按钮叠在分隔线上：不透明的底遮住线
        .toggle = .{ .look = .{ .background = .surface }, .states = .{ .hover = .{ .background = .fill_hover } } },
    },
    .variants = .{
        .orientation = .{
            .horizontal = .{ .track = .{ .raw = .{ .width_em = 0.75 } }, .handle = .{ .input = .{ .cursor = .resize_x, .cursor_pressed = .resize_x } } },
            .vertical = .{ .root = .{ .layout = .{ .direction = .column } }, .track = .{ .raw = .{ .height_em = 0.75 } }, .handle = .{ .input = .{ .cursor = .resize_y, .cursor_pressed = .resize_y } } },
        },
        .bordered = .{ .true = .{ .root = .{
            .look = .{ .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .lg }, .background = .surface },
            .layout = .{ .overflow = .clip },
        } } },
    },
};

/// 键盘每按一次调多少（百分比）
const step = 5;
/// 两次点击间隔多久以内算双击（秒）
const double_click = 0.4;

const State = struct {
    initial: ?f32 = null,
    handle: u64 = 0,
    toggle: u64 = 0,
    dragging: bool = false,
    from_size: f32 = 0,
    from_pointer: [2]f32 = .{ 0, 0 },
    moved: bool = false,
    last_click: f64 = -1,
};

const Self = @This();

/// 开着的分栏：依次 `pane(.start)`、`pane(.end)`，最后 `end()`
pub const Splitter = struct {
    g: *Gui,
    el: ui.El(Self),
    s: *State,
    size: f32,
    horizontal: bool,
    collapsible: ?Side,
    collapsed: bool,
    external: bool,
    label: []const u8,
    min: f32,
    max: f32,
    open: ?ui.El(Self) = null,
    scroll: ?ui.Scope(scroll_area) = null,
    /// 栏里套滚动区域（scroll 参数）
    scrolls: bool = true,
    built_track: bool = false,

    /// 开始一栏：之后写的内容放进这一栏（各自滚动），到下一个 pane 或 end 为止。收起的那一栏返回 false
    pub fn pane(sp: *Splitter, side: Side) bool {
        sp.closePane();
        if (side == .end and !sp.built_track) sp.track();
        const hidden = sp.collapsed and sp.collapsible == side;
        if (hidden) return false;
        const g = sp.g;
        // 收起了另一栏：这一栏占满；否则按比例分（基准 0，同 CSS 的 fr）
        const other_hidden = sp.collapsed and sp.collapsible != null and sp.collapsible.? != side;
        const weight: f32 = if (other_hidden) 1 else if (side == .start) sp.size else 100 - sp.size;
        const extra: ui.KitDiv = .{ .raw = .{ .grow = @max(weight, 0.001) } };
        const p = switch (side) {
            .start => blk: {
                _ = g.core.key(0x5A71);
                break :blk sp.el.childWith(.start, "", &extra);
            },
            .end => blk: {
                _ = g.core.key(0x5A72);
                break :blk sp.el.childWith(.end, "", &extra);
            },
        };
        sp.open = p;
        if (sp.scrolls) sp.scroll = scroll_area.scrollArea(g, sp.el.sub(.scroll, .{ .axis = .both }));
        return true;
    }

    fn closePane(sp: *Splitter) void {
        if (sp.scroll) |sc| sc.end();
        if (sp.open) |p| p.close();
        sp.scroll = null;
        sp.open = null;
    }

    /// 分隔条那一格：分隔条（细线在里面）和收起按钮
    fn track(sp: *Splitter) void {
        sp.built_track = true;
        const g = sp.g;
        if (sp.external and sp.collapsed and sp.collapsible != null) {
            sp.s.handle = 0;
            sp.s.toggle = 0;
            return;
        }
        const in = g.input();
        const s = sp.s;
        _ = g.core.key(0x5A7A);
        const tr = sp.el.child(.track, "");
        defer tr.close();
        // 细线：平时 1px 淡色；悬停、拖动 3px 深色；键盘聚焦 3px 强调色
        const focused = s.handle != 0 and in.focused == s.handle and in.focus_visible;
        const active = s.handle != 0 and (in.hovered == s.handle or s.dragging);
        const thick: f32 = if (focused or active) 3 else 1;
        const color: ui.Color = if (focused) .accent else if (active) .border_strong else .border_muted;
        const value: f32 = if (sp.collapsed and sp.collapsible == .start) 0 else if (sp.collapsed and sp.collapsible == .end) 100 else sp.size;
        {
            const h = tr.childWith(.handle, "", &.{ .a11y = .{ .label = sp.label, .value_text = g.core.fmt("{d}", .{@round(value)}) } });
            defer h.close();
            s.handle = h.id();
            ui.a11y.setRange(&g.core, s.handle, .{ .value = value, .min = sp.min, .max = sp.max, .small = step, .readonly = false });
            var line: ui.KitDiv = .{ .look = .{ .background = color } };
            if (sp.horizontal) {
                line.layout = .{ .height = .fill };
                line.raw = .{ .width_px = thick, .left_pct = 50, .translate_pct = .{ -50, 0 } };
            } else {
                line.layout = .{ .width = .fill };
                line.raw = .{ .height_px = thick, .top_pct = 50, .left_pct = 0, .translate_pct = .{ 0, -50 } };
            }
            h.leafWith(.line, "", &line);
        }
        s.toggle = 0;
        if (sp.collapsible) |side| if (!sp.external) {
            const toward_start = (side == .start) != sp.collapsed;
            const icon = if (sp.horizontal) (if (toward_start) &kit.lucide.chevron_left else &kit.lucide.chevron_right) else if (toward_start) &kit.lucide.chevron_up else &kit.lucide.chevron_down;
            var p = sp.el.sub(.toggle, .{ .size = .xs, .variant = .outline, .tone = .neutral });
            p.a11y.expanded = if (sp.collapsed) .no else .yes;
            p.input.tab_stop = .skip;
            s.toggle = button.iconButton(g, g.t(if (sp.collapsed) .splitter_expand else .splitter_collapse), icon, p).id;
        };
    }

    pub fn end(sp: *Splitter) void {
        sp.closePane();
        if (!sp.built_track) sp.track();
        sp.el.close();
    }
};

pub fn splitter(g: *Gui, size: *f32, o: Props) Splitter {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const horizontal = look.orientation == .horizontal;
    const min = m.min_size orelse 20;
    const max = @max(m.max_size orelse 80, min);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    const root = el.response();
    const s = g.state(State, root.id ^ 0x5B11_0000, .{});
    const in = g.input();
    if (s.initial == null) s.initial = size.*;
    var collapsed = if (m.collapsed) |c| c.* else false;
    const fit = struct {
        fn f(v: f32, lo: f32, hi: f32) f32 {
            return @round(std.math.clamp(v, lo, hi) * 10) / 10;
        }
    }.f;

    // 拖分隔条：按上一帧整个分栏的宽（高）换算；拖动即展开收着的一侧
    if (s.handle != 0 and in.pressed == s.handle) {
        if (!s.dragging) {
            s.dragging = true;
            s.from_size = size.*;
            s.from_pointer = in.pointer;
            s.moved = false;
        } else if (g.core.lastRect(root.id)) |r| {
            const k: usize = if (horizontal) 0 else 1;
            const total = if (horizontal) r[2] else r[3];
            const delta = in.pointer[k] - s.from_pointer[k];
            if (delta != 0 and total > 0) {
                s.moved = true;
                size.* = fit(s.from_size + delta / total * 100, min, max);
                collapsed = false;
            }
        }
    } else s.dragging = false;
    // 双击（没拖动的两次点击）回到初始比例
    if (s.handle != 0 and in.clicked == s.handle and in.flash != s.handle) {
        if (!s.moved and in.time - s.last_click <= double_click) {
            size.* = fit(s.initial.?, min, max);
            s.last_click = -1;
        } else s.last_click = in.time;
        s.moved = false;
    }
    if (in.range_assign.forNode(s.handle, min, max)) |requested| {
        size.* = fit(@floatCast(requested), min, max);
        collapsed = false;
    }
    // 键盘：方向键 ±5%、Home / End 到两端（收着的一侧展开），Enter 收起或展开
    if (s.handle != 0 and in.focused == s.handle) {
        var next: ?f32 = null;
        const d = if (horizontal) in.arrow[0] else in.arrow[1];
        if (d != 0) next = size.* + @as(f32, @floatFromInt(d)) * step;
        for (in.edits) |e| switch (e.key) {
            .home => next = min,
            .end => next = max,
            else => {},
        };
        if (next) |v| {
            size.* = fit(v, min, max);
            collapsed = false;
        }
        if (m.collapsible != null and in.flash == s.handle) collapsed = !collapsed;
    }
    if (m.collapsible != null and s.toggle != 0 and in.clicked == s.toggle) collapsed = !collapsed;
    if (m.collapsed) |c| c.* = collapsed;

    return .{
        .g = g,
        .el = el,
        .s = s,
        .size = size.*,
        .horizontal = horizontal,
        .collapsible = m.collapsible,
        .collapsed = collapsed and m.collapsible != null,
        .external = (m.collapse_control orelse .button) == .external,
        .label = m.label orelse g.t(.splitter_resize),
        .min = min,
        .max = max,
        .scrolls = m.scroll orelse true,
    };
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "分栏：两栏按比例分宽；拖分隔条改比例并夹在范围里；方向键 ±5%、Home / End；Enter 收起、按钮展开；收起的一栏不建" {
    const D = struct {
        size: f32 = 40,
        hidden: bool = false,
        built_end: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            var sp = g.splitter(&d.size, .{ .collapsible = .end, .collapsed = &d.hidden, .raw = .{ .width_px = 512, .height_px = 200 } });
            defer sp.end();
            if (sp.pane(.start)) _ = g.text("列表", .{});
            d.built_end = sp.pane(.end);
            if (d.built_end) _ = g.text("详情", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 300 });
    try h.frame();
    try h.frame();
    const start = try h.get(.{ .component = "splitter", .part = "start" });
    const end = try h.get(.{ .component = "splitter", .part = "end" });
    try testing.expectApproxEqAbs(@as(f32, 40.0 / 60.0), start.box.w / end.box.w, 0.02);
    const handle = try h.get(.{ .component = "splitter", .part = "handle" });
    try testing.expectEqual(ui.Role.separator, handle.node.props.a11y.role);
    // 拖动：往右 10% 的宽
    const root = try h.get(.{ .component = "splitter", .part = "root" });
    h.pointer.x = handle.box.x + handle.box.w / 2;
    h.pointer.y = handle.box.y + 50;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += root.box.w * 0.1;
    try h.frame();
    try testing.expectApproxEqAbs(@as(f32, 50), d.size, 0.2);
    h.pointer.x += root.box.w;
    try h.frame();
    try testing.expectEqual(@as(f32, 80), d.size);
    h.pointer.down = false;
    try h.frame();
    // 键盘（按下时焦点已经给了分隔条）
    try h.press(.left);
    try testing.expectEqual(@as(f32, 75), d.size);
    try h.press(.home);
    try testing.expectEqual(@as(f32, 20), d.size);
    // Enter：收起右栏，右栏不建、左栏占满
    try h.press(.enter);
    try h.frame();
    try testing.expect(d.hidden);
    try testing.expect(!d.built_end);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "splitter", .part = "end" }));
    // 按钮：展开
    try h.hover(.{ .component = "button", .text = "展开" });
    try h.click(.{ .component = "button", .text = "展开" });
    try h.frame();
    try testing.expect(!d.hidden);
    try testing.expect(d.built_end);
}
