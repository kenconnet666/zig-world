//! 桌面窗口标题栏（宿主一律自绘窗口边框，用户 2026-12-04 定）。调用方在 titleBar 和 end 之间放自己的按钮或输入框（在窗口按钮左边），
//! end 返回窗口操作。`leading = true` 时先放在图标后面的一段（IDE 的菜单，同 VS Code），`bar.leadEnd()` 之后是标题和拖动区：
//!
//!   var bar = g.titleBar("zig-world ide", .{ .icon = &kit.lucide.box, .leading = true });
//!   ...菜单按钮...
//!   bar.leadEnd();
//!   ...右边的工具...
//!   ctx.window_action = bar.end();
//!
//! 真窗口把 root.index 的排版经 ui.windowChrome 交给 Window.setChrome（拖动区、最大化按钮的位置，平台无关）；键盘和读屏复用 IconButton。
const ui = @import("ui");
const kit = @import("../root.zig");
const button = @import("../base/button.zig");

pub const Part = enum {
    root,
    /// leading 时图标后面那一段（菜单）、放图标的一格（图标居中；IDE 把它设成和活动栏一样宽，上下对齐）
    lead,
    lead_icon,
    drag,
    icon,
    title,
    controls,
    minimize,
    maximize,
    close,
    pub const component = "title_bar";
};
pub const Action = enum { minimize, toggle_maximize, close };
pub const Look = struct {};
pub const Own = struct {
    icon: ?*const ui.Vector = null,
    maximized: ?bool = null,
    resizable: ?bool = null,
    /// 图标后面先留一段给调用方（菜单），`bar.leadEnd()` 之后是标题
    leading: ?bool = null,
};
pub const docs = .{
    .icon = "标题前的装饰图标",
    .leading = "图标后面先留一段给调用方放菜单（同 VS Code），调 bar.leadEnd() 之后是标题和拖动区",
    .maximized = "当前窗口最大化时显示还原图标和名称",
    .resizable = "能否调整窗口大小，默认可以；固定尺寸时禁用最大化",
};
pub const sub = .{ .minimize = button, .maximize = button, .close = button };
pub const Props = ui.PropsOf(@This());
const caption: ui.KitDiv = .{
    .layout = .{ .height = .fill, .min_height = .none, .padding = .{ .all = .none }, .shrink = .off },
    .raw = .{ .width_em = 3.25 },
    .look = .{ .radius = .{ .all = .none }, .ring_place = .inset },
    .motion = .{ .ripple = .off },
};
pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{
        .layout = .{ .direction = .row, .align_items = .center, .width = .fill, .shrink = .off },
        .raw = .{ .height_em = 2.25 },
        .text = .{ .size = .sm, .wrap = .off },
        .look = .{ .background = .surface, .foreground = .text_muted },
        .a11y = .{ .role = .group },
    },
    .drag = .{
        .layout = .{ .direction = .row, .align_items = .center, .height = .fill, .min_width = .none, .grow = .on, .overflow = .clip, .gap = .sm, .padding = .{ .x = .md } },
        .raw = .{ .width_px = 0 },
        .input = .{ .window = .drag },
    },
    .lead = .{ .layout = .{ .direction = .row, .align_items = .center, .height = .fill, .shrink = .off }, .input = .{ .window = .none } },
    .lead_icon = .{ .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .height = .fill, .shrink = .off, .padding = .{ .x = .sm } } },
    .icon = kit.icon.box,
    .title = .{ .text = .{ .weight = .medium }, .look = .{ .foreground = .text } },
    .controls = .{ .layout = .{ .direction = .row, .height = .fill, .align_items = .center, .min_width = .none, .overflow = .clip }, .input = .{ .window = .none } },
    .minimize = caption,
    .maximize = blk: {
        var d = caption;
        d.input.window = .maximize_button;
        break :blk d;
    },
    .close = blk: {
        var d = caption;
        d.states.hover = .{ .background = .danger, .foreground = .danger_contrast };
        d.states.pressed = d.states.hover;
        break :blk d;
    },
} };

const Self = @This();

pub const Bar = struct {
    g: *kit.Gui,
    root: ui.El(Self),
    controls: ui.El(Self) = undefined,
    maximized: bool,
    resizable: bool,
    title: []const u8,
    /// leading 时开着的图标后面那一段（leadEnd 之前）
    lead: ?ui.El(Self) = null,

    /// 结束图标后面那一段：接着是标题和拖动区，之后放的在窗口按钮左边
    pub fn leadEnd(bar: *Bar) void {
        const lead = bar.lead orelse return;
        lead.close();
        bar.lead = null;
        const drag = bar.root.child(.drag, "");
        drag.leaf(.title, bar.title);
        drag.close();
        bar.controls = bar.root.child(.controls, "");
    }

    pub fn end(bar_in: Bar) ?Action {
        var bar = bar_in;
        bar.leadEnd();
        bar.controls.close();
        defer bar.root.close();
        const g = bar.g;
        const small = g.key("minimize").iconButton(g.t(.window_minimize), &kit.lucide.minus, bar.root.sub(.minimize, .{}));
        var middle = bar.root.sub(.maximize, .{});
        middle.disabled = middle.disabled == true or !bar.resizable;
        const toggle = g.key("maximize").iconButton(if (bar.maximized) g.t(.window_restore) else g.t(.window_maximize), if (bar.maximized) &kit.lucide.copy else &kit.lucide.square, middle);
        const close = g.key("close").iconButton(g.t(.close), &kit.lucide.x, bar.root.sub(.close, .{}));
        if (small.clicked) return .minimize;
        if (toggle.clicked) return .toggle_maximize;
        if (close.clicked) return .close;
        return null;
    }
};

pub fn titleBar(g: *kit.Gui, title: []const u8, o: Props) Bar {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), title, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .label = title } });
    const bar: Bar = .{ .g = g, .root = el, .maximized = m.maximized orelse false, .resizable = m.resizable orelse true, .title = title };
    if (m.leading orelse false) {
        const lead = el.child(.lead, "");
        if (m.icon) |v| {
            const slot = lead.child(.lead_icon, "");
            slot.vectorLeaf(.icon, v, null);
            slot.close();
        }
        var out = bar;
        out.lead = lead;
        return out;
    }
    const drag = el.child(.drag, "");
    if (m.icon) |v| drag.vectorLeaf(.icon, v, null);
    drag.leaf(.title, title);
    drag.close();
    var out = bar;
    out.controls = el.child(.controls, "");
    return out;
}

test "标题栏：拖动区避开工具按钮和窗口按钮，缩放后按物理像素命中，切换名称保持焦点" {
    const t = @import("std").testing;
    const Demo = struct {
        large: bool = false,
        fixed: bool = false,
        last: ?Action = null,
        fn build(g: *kit.Gui, d: *@This()) void {
            const bar = g.titleBar("编辑器", .{ .maximized = d.large, .resizable = !d.fixed, .icon = &kit.lucide.box });
            _ = g.button("自定义操作", .{});
            if (bar.end()) |act| {
                d.last = act;
                if (act == .toggle_maximize) d.large = !d.large;
            }
            const preview = g.titleBar("页内预览", .{});
            _ = preview.end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1200 });
    for ([_]f32{ 1, 2 }) |scale| {
        h.options.metrics.scale = scale;
        try h.frame();
        const root = try h.get(.{ .component = "title_bar", .text = "编辑器" });
        const controls = try h.get(.{ .role = .button, .text = "自定义操作" });
        const max = try h.get(.{ .role = .button, .text = "最大化" });
        const map = try ui.windowChrome(&g.core, &h.arranged.?, root.index);
        try t.expectEqual(1, map.drag.len);
        try t.expectEqual(@as(f32, 0), map.drag[0].x);
        try t.expect(map.drag[0].width <= controls.box.x);
        try t.expectEqual(max.box.x, map.maximize_button.?.x);
        try t.expectEqual(max.box.y, map.maximize_button.?.y);
        try t.expectEqual(max.box.w, map.maximize_button.?.width);
        try t.expectEqual(root.box.h, max.box.h);
        try t.expectApproxEqAbs(@as(f32, 3.25) * h.arranged.?.font_px[max.index], max.box.w, 1);
    }
    try h.press(.tab);
    try t.expectEqualStrings("自定义操作", h.focused().?.node.text);
    try h.press(.tab);
    try t.expectEqualStrings("最小化", h.focused().?.node.text);
    try h.press(.enter);
    try t.expectEqual(Action.minimize, d.last.?);
    try h.press(.tab);
    const id = h.focused().?.id();
    try h.press(.space);
    try h.frame();
    try t.expectEqual(Action.toggle_maximize, d.last.?);
    try t.expectEqual(id, h.focused().?.id());
    try t.expectEqualStrings("还原", h.focused().?.node.props.a11y.label.?);
    try h.press(.tab);
    try h.press(.enter);
    try t.expectEqual(Action.close, d.last.?);
    d.fixed = true;
    try h.frame();
    const root = try h.get(.{ .component = "title_bar", .text = "编辑器" });
    try t.expect((try h.get(.{ .role = .button, .text = "还原" })).node.flags.disabled);
    try t.expect((try ui.windowChrome(&g.core, &h.arranged.?, root.index)).maximize_button == null);
}

test "标题栏：遮住的拖动区留给浮层，模态开启时撤销系统命中" {
    const t = @import("std").testing;
    const Demo = struct {
        modal: bool = false,
        passthrough: bool = false,
        x: f32 = 30,
        width: f32 = 40,
        height: f32 = 16,
        fn build(g: *kit.Gui, d: *@This()) void {
            _ = g.titleBar("窗口", .{}).end();
            const layer = g.flex(.{ .layout = .{ .layer = .overlay, .placement = .screen_top_start }, .raw = .{ .width_px = d.width, .height_px = d.height, .margin_px = .{ 0, 0, 0, d.x } }, .input = .{ .scope = if (d.modal) .modal else .none, .passthrough = if (d.passthrough) .on else .off } });
            layer.end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const cover = (try h.get(.{ .component = "flex" })).box;
    const root = try h.get(.{ .component = "title_bar", .text = "窗口" });
    const drag = (try h.get(.{ .component = "title_bar", .part = "drag" })).box;
    const map = try ui.windowChrome(&g.core, &h.arranged.?, root.index);
    var area: f32 = 0;
    for (map.drag) |r| {
        try t.expect(r.x >= cover.x + cover.w or r.y >= cover.y + cover.h or r.x + r.width <= cover.x or r.y + r.height <= cover.y);
        area += r.width * r.height;
    }
    try t.expectEqual(drag.w * drag.h - cover.w * cover.h, area);
    const max = (try h.get(.{ .role = .button, .text = "最大化" })).box;
    d.x = max.x + 10;
    d.width = 12;
    d.height = max.h;
    try h.frame();
    const front = (try h.get(.{ .component = "flex" })).box;
    const split = (try ui.windowChrome(&g.core, &h.arranged.?, root.index)).maximize_button.?;
    try t.expectEqual(front.x + front.w, split.x);
    try t.expectEqual(max.x + max.w, split.x + split.width);
    d.passthrough = true;
    try h.frame();
    const through = (try ui.windowChrome(&g.core, &h.arranged.?, root.index)).maximize_button.?;
    try t.expectEqual(max.w, through.width);
    d.passthrough = false;
    d.modal = true;
    try h.frame();
    const blocked = try ui.windowChrome(&g.core, &h.arranged.?, root.index);
    try t.expectEqual(0, blocked.drag.len);
    try t.expect(blocked.maximize_button == null);
}
