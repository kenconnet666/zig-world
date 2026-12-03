//! 宽度调整手柄：贴着所在元素结束边（edge = .start 时是起始边，如从右侧滑入的抽屉）的一条细线（role separator），
//! 悬停、拖动时深色，键盘聚焦时强调色。拖动或聚焦后按 ← / →（每次 step）改宽度，双击回到 default_width。
//! 对照 vue-tsx-pro layout/ResizeHandle。
//!
//!   _ = g.resizeHandle("调整侧栏宽度", &app.sidebar_w, .{ .min = 160, .max = 480 });   放在侧栏里（侧栏的宽度用 app.sidebar_w）
//!
//! width 是父元素的宽度（逻辑像素）；null 表示还没拖过（父元素按自己的规则定宽），开始拖时量父元素上一帧的宽。
//! 父元素要是定位的容器（手柄是绝对定位的）。
//!
//! orientation = .horizontal 时是一条横线，贴着父元素的下边（edge = .start 时是上边，如从底部升起的抽屉），
//! 拖动或用 ↑ / ↓ 调的是高度：width、min、max、default_width 这时都指高度（同对面）。
//!
//! 和 vue-tsx-pro 的不同（桌面差异）：不分从右到左排版；触屏上不扩命中区。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    pub const component = "resize_handle";
};

pub const Edge = enum { start, end };
pub const Orientation = enum { vertical, horizontal };
pub const Look = struct { edge: Edge = .end, orientation: Orientation = .vertical };

pub const Own = struct {
    /// 手柄在父元素的哪一边，默认 end；start 时往起始方向拖是变宽；横线时 start 是上边、end 是下边
    edge: ?Edge = null,
    /// vertical（默认）竖线调宽度；horizontal 横线调高度
    orientation: ?Orientation = null,
    /// 最小宽度（逻辑像素），默认 0
    min: ?f32 = null,
    /// 最大宽度（逻辑像素），默认不限
    max: ?f32 = null,
    /// 双击回到的宽度；不写时双击是回到“没拖过”（width = null）
    default_width: ?f32 = null,
    /// 方向键每次调多少（逻辑像素），默认 16
    step: ?f32 = null,
};

pub const docs = .{
    .edge = "手柄在父元素的哪一边，默认 end；start 时往起始方向拖是变宽（从结束边滑入的抽屉）；横线时 start 是上边、end 是下边",
    .orientation = "vertical（默认）竖线，调宽度（← / →）；horizontal 横线，调高度（↑ / ↓），这时 width、min、max、default_width 都指高度",
    .min = "最小宽度（逻辑像素）",
    .max = "最大宽度（逻辑像素）",
    .default_width = "双击回到的宽度；不写时双击回到没拖过的样子",
    .step = "方向键每次调多少，默认 16",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .value_text } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .position = .absolute },
            .input = .{ .focusable = .on },
            .a11y = .{ .role = .separator },
            // 悬停、拖动时深色，键盘聚焦时强调色（同对面 Splitter 的分隔条）
            .states = .{ .hover = .{ .background = .border_strong }, .pressed = .{ .background = .border_strong }, .focus = .{ .background = .accent, .ring = .transparent } },
        },
    },
    .variants = .{ .orientation = .{
        // 竖线：撑满高、宽 0.5em，左右调整的光标
        .vertical = .{ .root = .{ .layout = .{ .inset = .{ .y = .none } }, .input = .{ .cursor = .resize_x, .cursor_pressed = .resize_x }, .raw = .{ .width_em = 0.5 } } },
        // 横线：撑满宽、高 0.5em（对面 space.sm），上下调整的光标
        .horizontal = .{ .root = .{ .layout = .{ .inset = .{ .x = .none } }, .input = .{ .cursor = .resize_y, .cursor_pressed = .resize_y }, .raw = .{ .height_em = 0.5 } } },
    } },
    .compound = &.{
        .{ .when = .{ .orientation = .vertical, .edge = .start }, .parts = .{ .root = .{ .layout = .{ .inset = .{ .left = .none } } } } },
        .{ .when = .{ .orientation = .vertical, .edge = .end }, .parts = .{ .root = .{ .layout = .{ .inset = .{ .right = .none } } } } },
        .{ .when = .{ .orientation = .horizontal, .edge = .start }, .parts = .{ .root = .{ .layout = .{ .inset = .{ .top = .none } } } } },
        .{ .when = .{ .orientation = .horizontal, .edge = .end }, .parts = .{ .root = .{ .layout = .{ .inset = .{ .bottom = .none } } } } },
    },
};

/// 两次点击间隔多久以内算双击（秒）
const double_click = 0.4;

const State = struct { dragging: bool = false, from_w: f32 = 0, from_x: f32 = 0, moved: bool = false, last_click: f64 = -1 };

/// 放在要调宽的元素里；返回这一帧改了宽度没有
pub fn resizeHandle(g: *Gui, label: []const u8, width: *?f32, o: Props) bool {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const core = &g.core;
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    const id = el.id();
    const parent_id = core.nodes.items[el.node().parent].id;
    const s = g.state(State, id ^ 0x5E_51, .{});
    const in = g.input();
    const min = m.min orelse 0;
    const max = m.max orelse std.math.inf(f32);
    // 往起始方向拖是变宽（手柄在起始边）
    const sign: f32 = if (look.edge == .start) -1 else 1;
    // 横线按 y 量、调高度：下面的 axis 是指针和上一帧矩形里用哪一维
    const axis: usize = if (look.orientation == .horizontal) 1 else 0;
    // 上一帧的位置和指针是物理像素，宽度是逻辑像素
    const scale = core.media.scale;
    const current = width.* orelse if (core.lastRect(parent_id)) |r| r[2 + axis] / scale else 0;
    const before = width.*;
    const upper = @min(max, std.math.floatMax(f32));
    const step = m.step orelse 16;
    if (in.range_assign.forNode(id, min, upper)) |requested| width.* = @floatCast(requested);
    if (in.pressed == id) {
        if (!s.dragging) {
            s.* = .{ .dragging = true, .from_w = current, .from_x = in.pointer[axis], .last_click = s.last_click };
        } else if (in.pointer[axis] != s.from_x) {
            s.moved = true;
            width.* = std.math.clamp(s.from_w + sign * (in.pointer[axis] - s.from_x) / scale, min, max);
        }
    } else s.dragging = false;
    // 双击（没拖动的两次点击）回到初始宽度
    if (in.clicked == id and !s.moved) {
        if (in.time - s.last_click <= double_click) {
            width.* = m.default_width;
            s.last_click = -1;
        } else s.last_click = in.time;
    }
    if (in.clicked == id) s.moved = false;
    if (in.focused == id) {
        for (in.edits) |e| {
            const d: f32 = if (axis == 0) switch (e.key) {
                .right => step,
                .left => -step,
                else => continue,
            } else switch (e.key) {
                .down => step,
                .up => -step,
                else => continue,
            };
            width.* = std.math.clamp((width.* orelse current) + d * sign, min, max);
        }
    }
    el.patchRoot(&.{ .a11y = .{ .label = label, .value_text = core.fmt("{d}", .{@round(width.* orelse current)}) } });
    ui.a11y.setRange(core, id, .{ .value = width.* orelse current, .min = min, .max = upper, .small = @max(0, step), .readonly = false });
    return !std.meta.eql(before, width.*);
}

test "宽度调整手柄：拖动改宽度（起始边的手柄反向）、夹在最小最大之间；方向键；双击回到初始宽度" {
    const D = struct {
        w: ?f32 = null,
        fn build(g: *Gui, d: *@This()) void {
            const row = g.flex(.{ .layout = .{ .justify = .end } });
            defer row.end();
            const panel = g.flex(.{ .raw = .{ .width_px = d.w orelse 200, .height_px = 100 } });
            defer panel.end();
            _ = g.resizeHandle("调整宽度", &d.w, .{ .edge = .start, .min = 100, .max = 300 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 200 });
    const t = std.testing;
    try h.frame();
    const hd = try h.get(.{ .component = "resize_handle" });
    try t.expectEqual(ui.Role.separator, hd.node.props.a11y.role);
    // 手柄在面板的起始边：往左拖 50 是变宽
    h.pointer.x = hd.box.x + 2;
    h.pointer.y = hd.box.y + 10;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x -= 50;
    try h.frame();
    try t.expectApproxEqAbs(@as(f32, 250), d.w.?, 0.5);
    h.pointer.x -= 500;
    try h.frame();
    try t.expectEqual(@as(f32, 300), d.w.?);
    h.pointer.down = false;
    try h.frame();
    // 方向键：起始边的手柄 → 是变窄
    h.input.focused = (try h.get(.{ .component = "resize_handle" })).id();
    try h.press(.right);
    try t.expectEqual(@as(f32, 284), d.w.?);
    // 双击回到没拖过（先把指针移上去：按下的那一帧才移过来的不算点击）
    try h.hover(.{ .component = "resize_handle" });
    try h.click(.{ .component = "resize_handle" });
    try h.click(.{ .component = "resize_handle" });
    try t.expectEqual(@as(?f32, null), d.w);
}

test "高度调整手柄（横线）：贴着下边、撑满宽；往下拖变高，↓ / ↑ 调高度" {
    const D = struct {
        h: ?f32 = null,
        fn build(g: *Gui, d: *@This()) void {
            const panel = g.flex(.{ .raw = .{ .width_px = 300, .height_px = d.h orelse 120 } });
            defer panel.end();
            _ = g.resizeHandle("调整高度", &d.h, .{ .orientation = .horizontal, .min = 80, .max = 200 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    const t = std.testing;
    try h.frame();
    const hd = try h.get(.{ .component = "resize_handle" });
    try t.expectApproxEqAbs(@as(f32, 300), hd.box.w, 0.5);
    try t.expectApproxEqAbs(@as(f32, 7), hd.box.h, 0.5);
    try t.expectApproxEqAbs(@as(f32, 120), hd.box.y + hd.box.h, 0.5);
    try t.expectEqual(ui.Cursor.resize_y, hd.node.props.input.cursor);
    h.pointer.x = hd.box.x + 50;
    h.pointer.y = hd.box.y + 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.y += 40;
    try h.frame();
    try t.expectApproxEqAbs(@as(f32, 160), d.h.?, 0.5);
    h.pointer.down = false;
    try h.frame();
    h.input.focused = (try h.get(.{ .component = "resize_handle" })).id();
    try h.press(.up);
    try t.expectEqual(@as(f32, 144), d.h.?);
}
