//! 视口：宿主渲染的三维画面（或任何离屏贴图）放进界面的一块。组件报告自己的物理像素尺寸，宿主按它渲染、
//! 把贴图（bindless 下标）交回来；指针在上面按住拖动时报告移动，滚轮归它（不滚外面的容器），能聚焦（焦点在这里时
//! 宿主把 WASD 之类交给相机）。没有对应的 vue-tsx-pro 组件（编辑器专用）。
//!
//!   const v = g.viewport("场景", .{ .texture = app.scene_texture, .lock_pointer = true });
//!   app.scene_size = v.size;            // 物理像素；宿主按它渲染下一帧、尺寸变了重建贴图
//!   if (v.drag) |d| camera.orbit(d);    // 这一帧拖动了多少
//!   if (v.wheel != 0) camera.dolly(v.wheel);
//!
//! - lock_pointer：按住拖动时锁定指针（光标藏起来、停在按下处，移动是鼠标的原始相对量，转视角不会撞到屏幕边），
//!   松手解除；不锁定时 drag 是指针位置的差（物理像素）。
//! - 没有贴图时（宿主还没渲染、无头测试）显示占位文字；底色是画布的深色。
//! - 读屏是一个有名字的分组（三维内容本身读屏读不到）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    /// 没有贴图时的文字
    placeholder,
    pub const component = "viewport";
};

pub const Look = struct {};

pub const Own = struct {
    /// 宿主渲染好的贴图（bindless 下标和尺寸）；没有时显示占位文字
    texture: ?ui.HostTexture = null,
    /// 按住拖动时锁定指针（光标藏起来不动，移动用原始的相对量）
    lock_pointer: ?bool = null,
    /// 没有贴图时的文字，默认是名称
    placeholder: ?[]const u8 = null,
};

pub const docs = .{
    .texture = "宿主渲染好的贴图（bindless 下标和尺寸，物理像素）；拉伸铺满。没有时显示占位文字",
    .lock_pointer = "按住拖动时锁定指针：光标藏起来、停在按下处，drag 是鼠标的原始相对量（转视角不撞屏幕边），松手解除",
    .placeholder = "没有贴图时的文字，默认是名称",
};

pub const managed = .{ .root = .{ .a11y = .{.label} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{
        .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .min_width = .none, .min_height = .none, .overflow = .clip },
        .look = .{ .background = .inverse_surface, .foreground = .inverse_text, .radius = .{ .all = .md } },
        .input = .{ .focusable = .on, .capture_wheel = .on, .cursor = .default, .focus_on_press = .on },
        .a11y = .{ .role = .group },
        .states = .{ .focus = .{ .ring = .accent } },
    },
    .placeholder = .{ .look = .{ .opacity = .muted }, .text = .{ .size = .sm } },
} };

/// 这一帧的视口
pub const Viewport = struct {
    /// 内容盒的物理像素尺寸（上一帧排版的；第一帧是 0）：宿主按它渲染
    size: [2]u32 = .{ 0, 0 },
    /// 按住拖动时这一帧的移动（锁定时是鼠标的原始计数，不锁定时是物理像素）；没拖是 null
    drag: ?[2]f32 = null,
    /// 滚轮（行数，向下为正）
    wheel: f32 = 0,
    /// 指针在上面、点了、焦点在这里
    hovered: bool = false,
    clicked: bool = false,
    focused: bool = false,
    /// 指针在视口里的位置（物理像素，左上角是原点，上一帧的排版）：悬停或按着时有（编辑器的工具预览、捕捉、拾取）
    pointer: ?[2]f32 = null,
    /// 这一帧在上面刚按下左键、正按着（拖动中指针出了视口也算）
    press_started: bool = false,
    held: bool = false,
    id: u64 = 0,
};

/// 跨帧：上一帧的指针位置（不锁定时算拖动的差）
const State = struct { last: ?[2]f32 = null };

pub fn viewport(g: *Gui, label: []const u8, o: Props) Viewport {
    const m = g.resolve(@This(), o);
    // 标签只用来算 id 和读屏：根节点不带文字（没有子节点的根会把文字画出来，叠在贴图上）
    _ = g.key(label);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const r = el.response();
    const in = g.input();
    var out: Viewport = .{ .id = r.id, .hovered = r.hovered, .clicked = r.clicked, .focused = in.focused == r.id, .held = in.pressed == r.id };
    out.press_started = out.held and in.press_started;
    if (g.core.lastRect(r.id)) |rect| {
        out.size = .{ @intFromFloat(@max(rect[2], 0)), @intFromFloat(@max(rect[3], 0)) };
        if (r.hovered or out.held) out.pointer = .{ in.pointer[0] - rect[0], in.pointer[1] - rect[1] };
    }
    if (in.wheel_target == r.id) out.wheel = in.scroll;
    const s = g.state(State, r.id ^ 0x71E3_9047, .{});
    if (in.pressed == r.id) {
        if (m.lock_pointer orelse false) {
            g.core.requestPointerLock();
            if (in.pointer_delta[0] != 0 or in.pointer_delta[1] != 0) out.drag = in.pointer_delta;
        } else {
            const last = s.last orelse in.pointer;
            const d: [2]f32 = .{ in.pointer[0] - last[0], in.pointer[1] - last[1] };
            if (d[0] != 0 or d[1] != 0) out.drag = d;
            s.last = in.pointer;
        }
    } else s.last = null;
    if (m.texture) |t| el.patchRoot(&.{ .raw = .{ .texture = t } }) else el.leaf(.placeholder, m.placeholder orelse label);
    return out;
}

// ───────────── 测试 ─────────────

test "视口：报告物理像素尺寸；按住拖动报告移动（锁定时用原始相对量并要锁定，松手就不要）；滚轮归它；没有贴图显示占位、有就画贴图" {
    const D = struct {
        lock: bool = false,
        tex: ?ui.HostTexture = null,
        last: Viewport = .{},
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            d.last = g.viewport("场景", .{ .lock_pointer = d.lock, .texture = d.tex, .raw = .{ .width_px = 320, .height_px = 180 } });
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 300 });
    try h.frame();
    try h.frame();
    try t.expectEqual([2]u32{ 320, 180 }, d.last.size);
    try t.expectEqualStrings("场景", (try h.get(.{ .component = "viewport", .part = "placeholder" })).node.text);
    // 不锁定：按住拖，drag 是指针位置的差
    const box = (try h.get(.{ .component = "viewport" })).box;
    h.pointer.x, h.pointer.y = .{ box.x + 100, box.y + 50 };
    h.pointer.down = true;
    try h.frame();
    // 按下的那一帧；指针位置以视口左上角为原点
    try t.expect(d.last.press_started and d.last.held);
    try t.expectEqual([2]f32{ 100, 50 }, d.last.pointer.?);
    h.pointer.x += 7;
    try h.frame();
    try t.expectEqual([2]f32{ 7, 0 }, d.last.drag.?);
    try t.expect(!d.last.press_started and d.last.held);
    try t.expectEqual([2]f32{ 107, 50 }, d.last.pointer.?);
    try t.expect(!g.core.pointer_lock);
    h.pointer.down = false;
    try h.frame();
    try t.expect(d.last.drag == null);
    // 锁定：按着时要锁定，drag 是原始相对量；松手不要
    d.lock = true;
    h.pointer.down = true;
    try h.frame();
    h.pointer.delta = .{ 3, -2 };
    try h.frame();
    try t.expectEqual([2]f32{ 3, -2 }, d.last.drag.?);
    try t.expect(g.core.pointer_lock);
    h.pointer.delta = .{ 0, 0 };
    h.pointer.down = false;
    try h.frame();
    try t.expect(!g.core.pointer_lock);
    // 滚轮归它
    h.pointer.scroll = 2;
    try h.frame();
    try t.expectEqual(@as(f32, 2), d.last.wheel);
    h.pointer.scroll = 0;
    // 有贴图：根上带着贴图、没有占位文字
    d.tex = .{ .index = 5, .width = 320, .height = 180 };
    try h.frame();
    try t.expectEqual(@as(u32, 5), (try h.get(.{ .component = "viewport" })).node.props.raw.texture.?.index);
    try t.expectEqualStrings("", (try h.get(.{ .component = "viewport" })).node.text);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "viewport", .part = "placeholder" }));
}
