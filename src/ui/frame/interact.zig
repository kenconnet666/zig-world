//! 指针交互：按上一帧的排版结果做命中测试，产生下一帧的 `Input`（悬停、按下、点击、焦点、滚轮）。
//! 即时模式的惯例：这一帧的界面代码看到的是上一帧画面上的命中结果。
//!
//! 命中规则：高层先于低层，同层里画在最上面的（先序靠后的）包含指针的节点；再往上找最近的"可交互"祖先
//!（可聚焦，或者设了光标），悬停 / 点击落在它上面（按钮的文字部件被盖在按钮上，悬停的应该是按钮）；
//! 往上找不越过浮层的根（浮层里的空白不算悬停在锚点上）。设了 passthrough 的节点不参与命中；
//! 模态浮层开着时它外面的节点不参与命中。
const std = @import("std");
const node_tree = @import("../node_tree.zig");
const arrange_mod = @import("arrange.zig");
const t_tokens = @import("../style/tokens.zig");
const Core = node_tree.Core;
const scrollbar = @import("../scrollbar.zig");
const text_edit = @import("../text_edit.zig");

/// 命中测试：返回指针下的可交互节点的 id（没有返回 0）
pub fn hitTest(core: *const Core, arranged: arrange_mod.Arranged, x: f32, y: f32) u64 {
    const i = deepestHit(core, &arranged, x, y) orelse return 0;
    // 找最近的可交互祖先（含自己），不越过浮层的根
    const nodes = core.nodes.items;
    var j = i;
    while (true) {
        const inp = nodes[j].props.input;
        if (inp.focusable == .on or inp.cursor != .unset) return nodes[j].id;
        if (nodes[j].parent == node_tree.no_parent or arrange_mod.Arranged.isOverlayRoot(nodes[j].props)) return 0;
        j = nodes[j].parent;
    }
}

/// 指针下最上面的节点（下标）：要在节点里，也要在它能看见的范围里（滚出去、被裁掉的部分不算）
fn deepestHit(core: *const Core, arranged: *const arrange_mod.Arranged, x: f32, y: f32) ?u32 {
    const nodes = core.nodes.items;
    var it = arranged.hitOrder();
    while (it.next()) |i| {
        if (nodes[i].props.input.passthrough == .on or nodes[i].flags.inert) continue;
        if (!inside(arranged.boxes[i], x, y) or !inside(arranged.clips[i], x, y)) continue;
        if (!arranged.reachable(nodes, i)) continue;
        return i;
    }
    return null;
}

/// 外部文件按释放位置命中最上层可见的接收区，浮层隔断身后的接收区。
pub fn fileDropTarget(core: *const Core, arranged: *const arrange_mod.Arranged, point: [2]f32) ?node_tree.FileInput.Zone {
    if (arranged.boxes.len != core.nodes.items.len) return null;
    var i = deepestHit(core, arranged, point[0], point[1]) orelse return null;
    while (true) {
        const n = &core.nodes.items[i];
        if (core.currentState(node_tree.FileInput.Zone, n.id)) |z| {
            if (!node_tree.isDisabled(n) and !n.flags.inert) return z.*;
        }
        if (n.parent == node_tree.no_parent or arrange_mod.Arranged.isOverlayRoot(n.props)) return null;
        i = n.parent;
    }
}

/// 对话框和目录枚举可能晚于页面切换。接收标识按挂载分配，只识别当前仍可用的区域。
pub fn hasFileReceiver(core: *const Core, token: u64) bool {
    for (core.nodes.items) |*n| if (core.currentState(node_tree.FileInput.Zone, n.id)) |z| {
        if (z.token == token) return !node_tree.isDisabled(n) and !n.flags.inert;
    };
    return false;
}

fn inside(b: arrange_mod.Box, x: f32, y: f32) bool {
    return x >= b.x and y >= b.y and x < b.x + b.w and y < b.y + b.h;
}

/// 滚轮的目标：指针下最深的节点往上，第一个在这个方向上还能滚的滚动容器（内层滚到头了就交给外层）；返回节点下标
pub fn scrollTarget(core: *const Core, arranged: arrange_mod.Arranged, x: f32, y: f32, dx: f32, dy: f32) ?u32 {
    const nodes = core.nodes.items;
    var j = deepestHit(core, &arranged, x, y) orelse return null;
    while (true) {
        if (nodes[j].props.input.capture_wheel == .on) return j;
        const axes = arrange_mod.Arranged.scrollAxes(nodes[j].props);
        if (axes[0] or axes[1]) {
            const l = arranged.layouts[j];
            const off = core.scrollOffset(nodes[j].id);
            const can_x = axes[0] and ((dx > 0 and off[0] < l.scrollWidth()) or (dx < 0 and off[0] > 0));
            const can_y = axes[1] and ((dy > 0 and off[1] < l.scrollHeight()) or (dy < 0 and off[1] > 0));
            if (can_x or can_y) return j;
        }
        // 浮层里滚不动就停，不滚下面的页面
        if (nodes[j].parent == node_tree.no_parent or arrange_mod.Arranged.isOverlayRoot(nodes[j].props)) return null;
        j = nodes[j].parent;
    }
}

/// 跨帧的指针状态
pub const Interaction = struct {
    /// 按下时指针下的节点（松开时还在它上面就是一次点击）
    pressed: u64 = 0,
    /// 空格按着时的焦点节点（显示按下状态，松开时焦点还在它上面就是一次点击）
    key_pressed: u64 = 0,
    /// 最近一次按下的位置（物理像素）和是不是键盘按的（波纹从按下处或者中心开始）
    press_point: [2]f32 = .{ 0, 0 },
    press_keyboard: bool = false,
    focused: u64 = 0,
    /// 焦点是键盘移过来的（显示焦点环）
    focus_visible: bool = false,
    /// 正在拖的滚动条滑块
    drag: ?scrollbar.Drag = null,
    /// 这一帧按到的节点连同祖先的 id（`Input.press_path` 指向这里，下一帧前有效）；比这更深的只记里面这些层
    press_path: [max_press_depth]u64 = undefined,
    /// 这一帧要弹右键菜单的节点连同祖先的 id（`Input.context_path` 指向这里）
    context_path: [max_press_depth]u64 = undefined,
    /// 按了快捷键的帧：焦点节点连同祖先的 id（`Input.focus_path` 指向这里）
    focus_path: [max_press_depth]u64 = undefined,
    /// 连击：上一次按下的时刻、位置和算到的次数（间隔 0.5 秒、距离 4 像素以内算连着，同 Windows 的双击规则）
    last_click_target: u64 = 0,
    last_press_time: f64 = -1,
    last_press_point: [2]f32 = .{ 0, 0 },
    /// 没有可交互节点时上一次按在哪个节点（最深的）：可选的静态文字也要算双击、三击（同浏览器，连击不管有没有点击处理）
    last_deep_target: u64 = 0,
    click_count: u8 = 1,

    pub const max_press_depth = 128;

    /// 这一帧的键盘输入
    pub const Keys = struct {
        typed: []const u8 = "",
        /// 输入法正在组的字（预编辑，还没确定）：焦点所在的可编辑文字把它画在光标处、带下划线；确定后从 typed 来
        preedit: []const u8 = "",
        /// Enter 按下（含按住不放的重复：同原生按钮，按住 Enter 会连续触发）
        enter: bool = false,
        /// 空格按下（不含重复）、松开：同原生按钮，空格按下时只显示按下状态、松开才触发，按住不重复
        space_down: bool = false,
        space_up: bool = false,
        /// Tab +1、Shift+Tab -1
        tab: i2 = 0,
        /// Esc 按下（给最上面的浮层，见 `Core.takeEscape`）
        escape: bool = false,
        /// Page Up -1、Page Down +1（滑块大步调节、列表翻页）
        page: i2 = 0,
        /// 编辑键和粘贴的文字（宿主按 Ctrl+V 时从剪贴板读）：原样交给组件
        edits: []const text_edit.Press = &.{},
        paste: []const u8 = "",
        /// 方向键：右 / 下为 +1，左 / 上为 -1
        arrow: [2]i2 = .{ 0, 0 },
        /// 程序发起的操作（读屏、自动化）：把焦点移到这个节点（显示焦点环）
        focus: u64 = 0,
        /// 仅使目标在各层滚动区内可见，保留原焦点与选区。
        reveal: u64 = 0,
        /// 点击这个节点（和键盘的 Enter 一样走 clicked）
        activate: u64 = 0,
        /// 给输入框设值（组件自己改它的文字，见 `Input.assign`）
        assign: node_tree.Input.Assign = .{},
        range_assign: node_tree.Input.RangeAssign = .{},
        expansion: node_tree.Input.Expansion = .{},
        /// Shift+F10 或菜单键：从焦点节点弹右键菜单
        context: bool = false,
        /// Ctrl（⌘）和这一帧的键一起按着（Ctrl+Enter）
        ctrl: bool = false,
        /// F2：就地编辑 / 重命名
        rename: bool = false,
        /// Shift 按着（宿主按 Shift 的按下、松开记着）
        shift: bool = false,
        /// Alt 和这一帧的方向键一起按着：组件自己响应（标签页 Alt + ←→ 挪位置），内核不按方向键移焦点
        alt: bool = false,
        /// 带 Ctrl / Alt 的字母、数字键
        hotkeys: []const node_tree.Hotkey = &.{},
        /// 这一帧按的功能键（1～24 是 F1～F24，0 是没有）：F8 跳到通知区域这类全局键；F2、Shift+F10 另有 rename、context
        function_key: u8 = 0,
        /// 窗口是活动窗口（有键盘焦点、没有最小化）；宿主按平台的 focused / status_changed 记着
        window_active: bool = true,
        /// 本地日期（1970-01-01 起的天数）；宿主每帧问系统
        today: ?i32 = null,
    };

    pub const Pointer = struct {
        x: f32,
        y: f32,
        /// 主按钮现在是否按着
        down: bool,
        /// 这一帧之前主按钮是否按着
        was_down: bool,
        /// 滚轮（行数，向下为正）
        scroll: f32 = 0,
        /// 横向滚轮（行数，向右为正）
        scroll_x: f32 = 0,
        pinch: ?node_tree.Input.Pinch = null,
        /// 这一帧松开了右键（弹右键菜单，同 Windows 在松开时发 contextmenu）
        context: bool = false,
        /// 这一帧松开了中键（标签页中键关闭，同浏览器的 auxclick）
        middle: bool = false,
        /// 指针锁定中这一帧的相对移动（平台的 pointer_delta 累加）
        delta: [2]f32 = .{ 0, 0 },
    };

    /// 滚轮一行滚多少：容器字号的行高 × 3（Windows 默认一格滚 3 行）
    pub const lines_per_notch = 3;

    /// 用上一帧的节点和排版、这一帧的指针和键盘算出这一帧的 Input：滚轮直接滚内核里的滚动容器；
    /// Tab / Shift+Tab 按文档顺序（先 first、再普通、最后 last 档，skip 不进）在可聚焦的节点间移动；
    /// 聚焦的不是文字框时 Enter 按下、空格松开等于点击（空格按着时是按下状态；焦点移走就取消）。
    /// time 是这一帧的时间（秒，单调），原样交给组件（延迟显示、计时用）
    pub fn next(s: *Interaction, core: *Core, arranged: ?arrange_mod.Arranged, p: Pointer, keys: Keys, time: f64) node_tree.Input {
        // 浮层滚动条盖在内容上面：拖动中按指针位移设偏移；指针在轨道上时不算悬停在下面的内容上
        if (s.drag) |d| {
            if (p.down) {
                const at = if (d.axis == .y) p.y else p.x;
                core.scrollTo(d.id, @backingInt(d.axis), d.start_offset + (at - d.start_pointer) * d.ratio);
            } else s.drag = null;
        }
        const bar = if (arranged) |*a| scrollbar.hit(core, a, .{ p.x, p.y }) else null;
        const hovered = if (bar != null or s.drag != null) 0 else if (arranged) |a| hitTest(core, a, p.x, p.y) else 0;
        const hover_deep: u64 = if (bar != null or s.drag != null) 0 else if (arranged) |*a| (if (deepestHit(core, a, p.x, p.y)) |i| core.nodes.items[i].id else 0) else 0;
        const prev_focus = s.focused;
        // 焦点节点上一帧不见了（或变成不可聚焦）就放掉焦点
        if (s.focused != 0 and findFocusable(core, s.focused) == null) {
            s.focused = 0;
            s.focus_visible = false;
        }
        // 组件上一帧要求的焦点移动（弹层打开时进去、关闭后回到触发器）
        switch (core.focus_request) {
            .none => {},
            .node => |id| if (findFocusable(core, id) != null) {
                s.focused = id;
            },
            .first_in => |id| if (firstFocusableIn(core, id, .first)) |f| {
                s.focused = f;
            },
            .last_in => |id| if (firstFocusableIn(core, id, .last)) |f| {
                s.focused = f;
            },
            .after => |id| if (focusableAround(core, id)) |f| {
                s.focused = f;
            },
        }
        core.focus_request = .none;
        var tab_closed: u64 = 0;
        if (keys.tab != 0) {
            s.focused = tabNext(core, arranged, s.focused, keys.tab, &tab_closed);
            s.focus_visible = s.focused != 0;
        }
        if (keys.focus != 0 and findFocusable(core, keys.focus) != null) {
            s.focused = keys.focus;
            s.focus_visible = true;
        }
        if (keys.typed.len != 0 or keys.edits.len != 0) if (findFocusable(core, s.focused)) |n| switch (n.props.a11y.role) {
            .menuitem, .menuitemcheckbox, .menuitemradio => s.focus_visible = true,
            else => {},
        };
        var by_arrow = false;
        // 焦点在文字框、滑块、数字框、下拉框上时方向键归它（移光标、调值、移高亮项），不移动焦点
        const in_textbox = if (findFocusable(core, s.focused)) |n| switch (n.props.a11y.role) {
            .textbox, .slider, .spinbutton, .combobox => true,
            else => false,
        } else false;
        if ((keys.arrow[0] != 0 or keys.arrow[1] != 0) and s.focused != 0 and !in_textbox and !keys.alt) {
            if (arrowNext(core, arranged, s.focused, keys.arrow)) |id| {
                s.focused = id;
                s.focus_visible = true;
                by_arrow = true;
            }
        }
        // Home / End：方向键导航范围里的第一个 / 最后一个（同 WAI-ARIA 的标签页、工具栏、分段控件）
        if (s.focused != 0 and !in_textbox) for (keys.edits) |e| switch (e.key) {
            .home, .end => if (arrowEdge(core, s.focused, e.key == .end)) |id| {
                s.focused = id;
                s.focus_visible = true;
                by_arrow = true;
            },
            else => {},
        };
        var wheel_target: u64 = 0;
        if (arranged) |a| if (p.scroll != 0 or p.scroll_x != 0) {
            if (scrollTarget(core, a, p.x, p.y, p.scroll_x, p.scroll)) |j| {
                const n = core.nodes.items[j];
                if (n.props.input.capture_wheel == .on) {
                    wheel_target = n.id;
                } else {
                    const line = a.font_px[j] * 1.25 * lines_per_notch;
                    core.scrollBy(n.id, p.scroll_x * line, p.scroll * line);
                }
            }
        };
        var pinch = p.pinch;
        if (arranged) |a| if (pinch) |*gesture| {
            if (scrollTarget(core, a, gesture.point[0], gesture.point[1], 0, 0)) |j| gesture.target = core.nodes.items[j].id;
        };
        var clicked: u64 = 0;
        const bar_press = p.down and !p.was_down and bar != null;
        const press_started = p.down and !p.was_down and !bar_press;
        var path_len: usize = 0;
        var keep_focus = false;
        var focus_target: u64 = 0;
        var press_layer: t_tokens.Layer = .unset;
        if (press_started) if (arranged) |*a| if (deepestHit(core, a, p.x, p.y)) |i| {
            path_len = pathOf(core, i, &s.press_path);
            if (a.layers.len == core.nodes.items.len) press_layer = a.layers[i];
            keep_focus = keepsFocus(core, i);
            focus_target = focusableAncestor(core, i);
        };
        if (bar_press) {
            // 按在滑块上开始拖；按在轨道空白处朝那边翻 0.9 屏（焦点和按下状态不变）
            const b = bar.?;
            const id = core.nodes.items[b.index].id;
            const off = core.scrollOffset(id)[@backingInt(b.axis)];
            const at = if (b.axis == .y) p.y else p.x;
            if (scrollbar.inside(b.g.thumb, .{ p.x, p.y })) {
                s.drag = .{ .id = id, .axis = b.axis, .start_pointer = at, .start_offset = off, .ratio = b.g.ratio };
            } else {
                const thumb_start = if (b.axis == .y) b.g.thumb.y else b.g.thumb.x;
                const page = (if (at < thumb_start) -b.g.view else b.g.view) * 0.9;
                core.scrollTo(id, @backingInt(b.axis), off + page);
            }
        }
        if (press_started) {
            const near = @abs(p.x - s.last_press_point[0]) <= 4 and @abs(p.y - s.last_press_point[1]) <= 4;
            const again = if (hovered != 0) hovered == s.last_click_target else hover_deep != 0 and hover_deep == s.last_deep_target;
            s.click_count = if (again and time - s.last_press_time <= 0.5 and near) @min(s.click_count + 1, 3) else 1;
            s.last_deep_target = if (hovered == 0) hover_deep else 0;
            s.last_press_time = time;
            s.last_press_point = .{ p.x, p.y };
            s.pressed = hovered;
            s.press_point = .{ p.x, p.y };
            s.press_keyboard = false;
            // 按下即聚焦：按到的节点或它最近的可聚焦祖先（同浏览器：点树里的一行，焦点在树上），都没有就取消焦点；
            // 鼠标点出来的焦点不显示焦点环。focus_on_press = off 的子树里焦点不动
            if (!keep_focus) {
                s.focused = focus_target;
                s.focus_visible = false;
            }
        }
        // 静态文字的选择（text.selectable 的叶子，同浏览器）：按在上面开始选、按着拖动扩展，双击选词、三击选整段；按在别处清掉。
        // 文字位置按上一帧画的（paint 给可选的文字也记了字符边界）
        if (press_started and !bar_press) {
            core.text_selection = .{};
            if (arranged) |*a| if (deepestHit(core, a, p.x, p.y)) |i| {
                const n = core.nodes.items[i];
                if (n.props.text.selectable == .on and n.edit == null and n.text.len > 0 and n.id != 0) if (core.textIndexAtPoint(n.id, p.x, p.y)) |at| {
                    var sel: node_tree.TextSelection = .{ .node = n.id, .anchor = at, .caret = at, .dragging = true };
                    switch (s.click_count) {
                        2 => {
                            const w = text_edit.wordAt(n.text, at);
                            sel = .{ .node = n.id, .anchor = w[0], .caret = w[1] };
                        },
                        3 => sel = .{ .node = n.id, .anchor = 0, .caret = @intCast(n.text.len) },
                        else => {},
                    }
                    core.text_selection = sel;
                };
            };
        } else if (core.text_selection.dragging) {
            if (p.down) {
                if (core.textIndexAtPoint(core.text_selection.node, p.x, p.y)) |at| core.text_selection.caret = at;
            } else core.text_selection.dragging = false;
        }
        // Ctrl+C：焦点不在可编辑的文字上时复制选中的静态文字（编辑框自己复制它的选区）
        if (core.text_selection.node != 0 and core.text_selection.anchor != core.text_selection.caret) for (keys.edits) |e| if (e.key == .copy) {
            const editing = if (findFocusable(core, s.focused)) |n| n.edit != null or n.props.a11y.role == .textbox else false;
            if (!editing) for (core.nodes.items) |n| if (n.id == core.text_selection.node) {
                const r = core.text_selection.rangeIn(n.id).?;
                if (r[1] <= n.text.len) {
                    if (core.selection_copy) |old| core.gpa.free(old);
                    core.selection_copy = core.gpa.dupe(u8, n.text[r[0]..r[1]]) catch null;
                }
                break;
            };
        };
        if (!p.down and p.was_down) {
            if (s.pressed != 0 and s.pressed == hovered) clicked = hovered;
            s.last_click_target = clicked;
            s.pressed = 0;
        }
        // 同浏览器：焦点移到（键盘、程序）滚动容器里看不见的节点时把它滚进视野（按下点出来的焦点不滚）
        if (arranged) |*a| {
            if (s.focused != 0 and s.focused != prev_focus and !press_started) revealNode(core, a, s.focused);
            if (keys.reveal != 0) revealNode(core, a, keys.reveal);
        }
        var enter = keys.enter;
        // 键盘激活只对非文字框的焦点节点（文字框、数字框、可输入的下拉框自己处理 Enter、空格是字）：
        // 按角色认文字框、数字框，另外带编辑标记（可编辑的文字）的节点都算（输入选择框的输入区角色是 combobox）
        const focused_node = findFocusable(core, s.focused);
        const activatable = if (focused_node) |n| (n.props.a11y.role != .textbox and n.props.a11y.role != .spinbutton and n.edit == null) else false;
        if (s.key_pressed != 0 and s.key_pressed != s.focused) s.key_pressed = 0;
        var flash: u64 = 0;
        // 勾选类的控件 Enter 不切换（同原生的 checkbox：只有空格切换）
        const toggles = if (focused_node) |n| switch (n.props.a11y.role) {
            .checkbox, .radio, .@"switch" => true,
            else => false,
        } else false;
        if (keys.enter and activatable and !toggles) {
            clicked = s.focused;
            enter = false;
            flash = s.focused;
        }
        // 原生链接按 Enter 激活，空格保留给滚动。
        if (keys.space_down and activatable and focused_node.?.props.a11y.role != .link) {
            s.key_pressed = s.focused;
            s.press_keyboard = true;
        }
        const space_click = keys.space_up and s.key_pressed != 0 and s.key_pressed == s.focused;
        if (space_click) clicked = s.focused;
        if (keys.space_up) s.key_pressed = 0;
        if (keys.activate != 0) clicked = keys.activate;
        if (keys.expansion.target != 0) if (core.nodeById(keys.expansion.target)) |n| {
            const old = n.props.a11y.expanded;
            if (!node_tree.isDisabled(n) and !n.flags.inert and old != .unset and (old == .yes) != keys.expansion.open) clicked = n.id;
        };
        // 右键菜单：指针松开右键时从指针下最深的节点弹；Shift+F10 / 菜单键从焦点节点的左下角弹（同对面 ContextMenu）
        var context_len: usize = 0;
        var context_point: [2]f32 = .{ 0, 0 };
        if (arranged) |*a| {
            if (p.context) if (deepestHit(core, a, p.x, p.y)) |i| {
                context_len = pathOf(core, i, &s.context_path);
                context_point = .{ p.x, p.y };
            };
            if (keys.context and s.focused != 0) for (core.nodes.items, 0..) |n, i| if (n.id == s.focused) {
                context_len = pathOf(core, @intCast(i), &s.context_path);
                const b = a.boxes[i];
                context_point = .{ b.x, b.y + b.h };
                break;
            };
        }
        const pressed = if (p.down) s.pressed else s.key_pressed;
        const focus_in_text = if (findFocusable(core, s.focused)) |n| n.edit != null or n.props.a11y.role == .textbox else false;
        // 快捷键按局部范围生效要知道焦点在哪棵子树里：只在有快捷键的帧算
        var focus_len: usize = 0;
        if (keys.hotkeys.len > 0 and s.focused != 0) for (core.nodes.items, 0..) |n, i| if (n.id == s.focused) {
            focus_len = pathOf(core, @intCast(i), &s.focus_path);
            break;
        };
        return .{ .pointer_delta = p.delta, .focus_in_text = focus_in_text, .focus_path = s.focus_path[0..focus_len], .hovered = hovered, .hover_deep = hover_deep, .pressed = pressed, .clicked = clicked, .focused = s.focused, .tab_closed = tab_closed, .tab_delta = keys.tab, .focus_visible = s.focus_visible, .typed = keys.typed, .preedit = keys.preedit, .enter = enter, .ctrl = keys.ctrl, .rename = keys.rename, .shift = keys.shift, .alt = keys.alt, .function_key = keys.function_key, .window_active = keys.window_active, .today = keys.today, .middle_clicked = if (p.middle) hovered else 0, .hotkeys = keys.hotkeys, .click_count = if (keys.activate != 0 or flash != 0 or space_click) 0 else s.click_count, .scroll = p.scroll, .wheel_target = wheel_target, .pinch = pinch, .assign = keys.assign, .range_assign = keys.range_assign, .expansion = keys.expansion, .time = time, .press_point = s.press_point, .press_keyboard = (s.press_keyboard and s.key_pressed != 0) or space_click, .flash = flash, .pointer = .{ p.x, p.y }, .scroll_drag = if (s.drag) |d| d.id else 0, .escape = keys.escape, .press_started = press_started, .press_path = s.press_path[0..path_len], .press_layer = press_layer, .focus_by_arrow = by_arrow, .arrow = keys.arrow, .edits = keys.edits, .paste = keys.paste, .page = keys.page, .context_path = s.context_path[0..context_len], .context_point = context_point };
    }
};

/// 把节点滚进各层滚动容器的视野（就近：只滚到刚好露出来，比容器还大时对齐起始边；同 scrollIntoView({ block: 'nearest' })），
/// 到浮层的根为止。外层按内层滚过之后的位置算
fn revealNode(core: *Core, a: *const arrange_mod.Arranged, id: u64) void {
    const nodes = core.nodes.items;
    const i = for (nodes, 0..) |n, k| {
        if (n.id == id) break k;
    } else return;
    if (arrange_mod.Arranged.isOverlayRoot(nodes[i].props)) return;
    var lo: [2]f32 = .{ a.boxes[i].x, a.boxes[i].y };
    var hi: [2]f32 = .{ a.boxes[i].x + a.boxes[i].w, a.boxes[i].y + a.boxes[i].h };
    var j = nodes[i].parent;
    while (j != node_tree.no_parent) : (j = nodes[j].parent) {
        const axes = arrange_mod.Arranged.scrollAxes(nodes[j].props);
        if (axes[0] or axes[1]) {
            const b = a.boxes[j];
            const l = a.layouts[j];
            const view_lo: [2]f32 = .{ b.x + l.border.left, b.y + l.border.top };
            const view_hi: [2]f32 = .{ b.x + b.w - l.border.right, b.y + b.h - l.border.bottom };
            const off = core.scrollOffset(nodes[j].id);
            const limit = [2]f32{ l.scrollWidth(), l.scrollHeight() };
            var d: [2]f32 = .{ 0, 0 };
            inline for (0..2) |k| if (axes[k]) {
                if (lo[k] < view_lo[k]) {
                    d[k] = lo[k] - view_lo[k];
                } else if (hi[k] > view_hi[k]) {
                    d[k] = @min(hi[k] - view_hi[k], lo[k] - view_lo[k]);
                }
                // 外层应按内层实际能滚动的距离继续定位。
                d[k] = std.math.clamp(off[k] + d[k], 0, limit[k]) - off[k];
            };
            if (d[0] != 0 or d[1] != 0) {
                core.scrollBy(nodes[j].id, d[0], d[1]);
                inline for (0..2) |k| {
                    lo[k] -= d[k];
                    hi[k] -= d[k];
                }
            }
        }
        if (arrange_mod.Arranged.isOverlayRoot(nodes[j].props)) break;
    }
}

/// 上一帧里 id 是这个、可聚焦的节点
fn findFocusable(core: *const Core, id: u64) ?*const node_tree.Node {
    if (id == 0) return null;
    for (core.nodes.items) |*n| if (n.id == id) return if (focusable(n)) n else null;
    return null;
}

/// 上一帧里 id 这棵子树先序第一个（last：最后一个）可聚焦的节点；子树里没有时是它自己（能聚焦的话）。
/// 找第一个时先要写了 input.autofocus 的（同浏览器打开 dialog、popover 时的 autofocus）
fn firstFocusableIn(core: *const Core, id: u64, which: enum { first, last }) ?u64 {
    const nodes = core.nodes.items;
    for (nodes, 0..) |*root, i| if (root.id == id) {
        var found: ?u64 = null;
        var auto: ?u64 = null;
        for (nodes[i + 1 ..]) |*n| {
            if (n.depth <= root.depth) break;
            if (focusable(n)) {
                if (which == .first and n.props.input.autofocus == .on) {
                    auto = n.id;
                    break;
                }
                if (which == .last or found == null) found = n.id;
            }
        }
        return auto orelse found orelse if (focusable(root)) id else null;
    };
    return null;
}

/// id 这棵子树后面第一个能 Tab 到的节点，没有就是前面最后一个（都不算子树里的）
fn focusableAround(core: *const Core, id: u64) ?u64 {
    const nodes = core.nodes.items;
    const i = for (nodes, 0..) |*n, k| {
        if (n.id == id) break k;
    } else return null;
    var end = i + 1;
    while (end < nodes.len and nodes[end].depth > nodes[i].depth) end += 1;
    for (nodes[end..]) |*n| if (tabbable(n)) return n.id;
    var k = i;
    while (k > 0) {
        k -= 1;
        if (tabbable(&nodes[k])) return nodes[k].id;
    }
    return null;
}

/// 上一帧里下标 i 的节点连同祖先的 id（从里到外）写进 out，返回个数
fn pathOf(core: *const Core, i: u32, out: []u64) usize {
    const nodes = core.nodes.items;
    var k: usize = 0;
    var j = i;
    while (k < out.len) {
        out[k] = nodes[j].id;
        k += 1;
        if (nodes[j].parent == node_tree.no_parent) break;
        j = nodes[j].parent;
    }
    return k;
}

/// 下标 i 的节点或它最近的可聚焦祖先（到浮层的根为止）的 id；没有是 0
fn focusableAncestor(core: *const Core, i: u32) u64 {
    const nodes = core.nodes.items;
    var j = i;
    while (true) {
        if (focusable(&nodes[j])) return nodes[j].id;
        if (nodes[j].parent == node_tree.no_parent or arrange_mod.Arranged.isOverlayRoot(nodes[j].props)) return 0;
        j = nodes[j].parent;
    }
}

/// 下标 i 的节点或它的祖先（到浮层的根为止）设了 focus_on_press = off：按在这里焦点不动
fn keepsFocus(core: *const Core, i: u32) bool {
    const nodes = core.nodes.items;
    var j = i;
    while (true) {
        if (nodes[j].props.input.focus_on_press == .off) return true;
        if (nodes[j].parent == node_tree.no_parent or arrange_mod.Arranged.isOverlayRoot(nodes[j].props)) return false;
        j = nodes[j].parent;
    }
}

/// 能聚焦（点击、方向键、程序都能把焦点移过来）
pub fn focusable(n: *const node_tree.Node) bool {
    const inp = n.props.input;
    return inp.focusable == .on and !n.flags.inert and (node_tree.focusableWhenDisabled(n) or !node_tree.isDisabled(n));
}

/// 自己用方向键的节点（文本框、数字框、下拉框、滑块）：方向键导航不把焦点移进来（工具栏里的输入框用 Tab 进出，同 WAI-ARIA Toolbar）
pub fn ownsArrows(n: *const node_tree.Node) bool {
    return switch (n.props.a11y.role) {
        .textbox, .slider, .spinbutton, .combobox => true,
        else => false,
    };
}

/// 在 Tab 顺序里：tab_stop = skip 的能聚焦但 Tab 不停（同 tabindex=-1：单选组里没选中的项、工具栏里的漫游焦点）
fn tabbable(n: *const node_tree.Node) bool {
    return focusable(n) and n.props.input.tab_stop != .skip;
}

/// 方向键导航：焦点节点最近的设了 arrow_nav 的祖先是导航范围，在它里面的可聚焦节点间移动。
/// horizontal / vertical 按文档顺序走对应方向的键（到头不绕回，同 WAI-ARIA 工具栏的习惯）；
/// both 按上一帧的位置找这个方向上最近的（网格）。没有可去的返回 null
/// 焦点节点的方向键导航范围：最近的设了 arrow_nav 的祖先（none 时没有范围）
const ArrowScope = struct { current: u32, scope: u32, mode: t_tokens.ArrowNav };

fn arrowScope(nodes: []const node_tree.Node, current: u64) ?ArrowScope {
    const c: u32 = for (nodes, 0..) |n, i| {
        if (n.id == current) break @intCast(i);
    } else return null;
    var scope: u32 = c;
    const mode = while (true) {
        if (nodes[scope].parent == node_tree.no_parent) return null;
        scope = nodes[scope].parent;
        const m = nodes[scope].props.input.arrow_nav;
        if (m != .unset) break m;
    };
    if (mode == .none) return null;
    return .{ .current = c, .scope = scope, .mode = mode };
}

/// Home / End：范围里第一个 / 最后一个可聚焦、不是不可用的节点（标签页、工具栏、分段控件、菜单）（跳过嵌在里面的浮层和自己用方向键的输入框）；已经在那里、没有范围时 null
fn arrowEdge(core: *const Core, current: u64, last: bool) ?u64 {
    const nodes = core.nodes.items;
    const sc = arrowScope(nodes, current) orelse return null;
    // 单选组不认 Home / End（同原生 radio；这里方向键移过去会顺手选中）
    if (nodes[sc.current].props.a11y.role == .radio) return null;
    var found: ?u64 = null;
    var i = sc.scope + 1;
    while (i < nodes.len and nodes[i].depth > nodes[sc.scope].depth) : (i += 1) {
        if (arrange_mod.Arranged.isOverlayRoot(nodes[i].props)) {
            const depth = nodes[i].depth;
            while (i + 1 < nodes.len and nodes[i + 1].depth > depth) i += 1;
            continue;
        }
        if (!focusable(&nodes[i]) or node_tree.isDisabled(&nodes[i]) or (i != sc.current and ownsArrows(&nodes[i]))) continue;
        found = nodes[i].id;
        if (!last) break;
    }
    return if (found != null and found.? != current) found else null;
}

fn arrowNext(core: *const Core, arranged: ?arrange_mod.Arranged, current: u64, arrow: [2]i2) ?u64 {
    const nodes = core.nodes.items;
    const sc = arrowScope(nodes, current) orelse return null;
    const c = sc.current;
    const scope = sc.scope;
    const mode = sc.mode;
    const d: i2 = switch (mode) {
        .horizontal => arrow[0],
        .vertical => arrow[1],
        else => 0,
    };
    if (mode != .both) {
        if (d == 0) return null;
        // 范围里的可聚焦节点：先序里 scope 之后、深度大于 scope 的连续一段。
        // 到头时范围设了 arrow_loop 就绕到另一头（菜单、单选组）
        var best: ?u64 = null;
        var first: ?u64 = null;
        var last: ?u64 = null;
        var i = scope + 1;
        while (i < nodes.len and nodes[i].depth > nodes[scope].depth) : (i += 1) {
            if (arrange_mod.Arranged.isOverlayRoot(nodes[i].props)) {
                const depth = nodes[i].depth;
                while (i + 1 < nodes.len and nodes[i + 1].depth > depth) i += 1;
                continue;
            }
            if (!focusable(&nodes[i]) or (i != c and ownsArrows(&nodes[i]))) continue;
            if (first == null) first = nodes[i].id;
            last = nodes[i].id;
            if (i == c) continue;
            if (d > 0 and i > c) return nodes[i].id;
            if (d < 0 and i < c) best = nodes[i].id;
        }
        if (best == null and nodes[scope].props.input.arrow_loop == .on) {
            const wrap = if (d > 0) first else last;
            if (wrap != null and wrap.? != current) return wrap;
        }
        return best;
    }
    // 网格：这个方向上（中心在前方）距离最近的，偏离主方向的距离加倍计
    const a = arranged orelse return null;
    const from = a.boxes[c];
    const fx = from.x + from.w / 2;
    const fy = from.y + from.h / 2;
    var best: ?u64 = null;
    var best_score = std.math.inf(f32);
    var i = scope + 1;
    while (i < nodes.len and nodes[i].depth > nodes[scope].depth) : (i += 1) {
        if (!focusable(&nodes[i]) or i == c or ownsArrows(&nodes[i])) continue;
        const b = a.boxes[i];
        const dx = b.x + b.w / 2 - fx;
        const dy = b.y + b.h / 2 - fy;
        const along = @as(f32, @floatFromInt(arrow[0])) * dx + @as(f32, @floatFromInt(arrow[1])) * dy;
        if (along <= 0.5) continue;
        const across = if (arrow[0] != 0) @abs(dy) else @abs(dx);
        const score = along + 2 * across;
        if (score < best_score) {
            best_score = score;
            best = nodes[i].id;
        }
    }
    return best;
}

/// Tab 顺序里的下一个（dir = -1 是上一个）：先 first 档、再普通、最后 last 档，同档按文档顺序；到头绕回去。
/// 模态浮层开着时只在它里面（和更高的层）循环（同原生 dialog.showModal 的焦点循环）
fn tabNext(core: *const Core, arranged: ?arrange_mod.Arranged, current: u64, dir: i2, closed: *u64) u64 {
    const nodes = core.nodes.items;
    var best: ?struct { key: u64, id: u64 } = null;
    var first: ?struct { key: u64, id: u64 } = null;
    var cur_key: ?u64 = null;
    var skip_start: usize = 0;
    var skip_end: usize = 0;
    for (nodes, 0..) |*n, i| if (n.id == current and focusable(n)) {
        cur_key = tabKey(n, i);
        // 搜索框的 Tab 等效于先关面板，再从触发器做默认导航。按文档深度优先采用最内层登记。
        var source: ?u32 = null;
        for (core.tab_exits.items) |route| {
            if (i < route.source_start or i >= route.source_end or (source != null and route.source_start <= source.?)) continue;
            source = route.source_start;
            skip_start = route.popup;
            skip_end = skip_start + 1;
            while (skip_end < nodes.len and nodes[skip_end].depth > nodes[skip_start].depth) skip_end += 1;
            cur_key = tabKey(&nodes[route.trigger], route.trigger);
            closed.* = nodes[route.trigger].id;
        }
        break;
    };
    for (nodes, 0..) |*n, i| {
        if ((i >= skip_start and i < skip_end) or !tabbable(n)) continue;
        if (arranged) |*a| if (a.modal != null and a.boxes.len == nodes.len and !a.reachable(nodes, @intCast(i))) continue;
        const k = tabKey(n, i);
        // 绕回去时用的：往前是最小的，往后是最大的
        if (first == null or (if (dir > 0) k < first.?.key else k > first.?.key)) first = .{ .key = k, .id = n.id };
        if (cur_key) |c| {
            const after = if (dir > 0) k > c else k < c;
            if (after and (best == null or (if (dir > 0) k < best.?.key else k > best.?.key))) best = .{ .key = k, .id = n.id };
        }
    }
    if (best) |b| return b.id;
    return if (first) |f| f.id else 0;
}

fn tabKey(n: *const node_tree.Node, index: usize) u64 {
    const tier: u64 = switch (n.props.input.tab_stop) {
        .first => 0,
        .last => 2,
        else => 1,
    };
    return (tier << 32) | index;
}

const recipe_mod = @import("../style/recipe.zig");
const meta = @import("../style/meta.zig");
const values = @import("../style/values.zig");

/// 测试用：可聚焦的按钮样子的盒子，里面一个文字部件
const TestButton = struct {
    pub const Part = enum {
        root,
        label,
        pub const component = "test_button";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .layout = .{ .padding = .{ .all = .lg } }, .input = .{ .focusable = .on, .cursor = .pointer } },
    } };
};

const FixedText = @import("../headless.zig").FixedText;

test "键盘：Tab / Shift+Tab 按档位和文档顺序移动、绕回去；键盘焦点显示焦点环；空格等于点击" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var it: Interaction = .{};
    const B = struct {
        fn frame(core: *Core, input: node_tree.Input, ids: *[3]u64) void {
            core.beginFrame(input);
            const props_: TestButton.Props = .{};
            const last_props: TestButton.Props = .{ .input = .{ .tab_stop = .first } };
            for (0..3) |k| {
                _ = core.key(k);
                // 第 3 个标了 first：Tab 先到它
                const el = core.open(TestButton, "b", if (k == 2) &last_props else &props_, core.recipeParts(@TypeOf(TestButton.recipe), &TestButton.recipe, .{}));
                ids[k] = el.id();
                el.close();
            }
            core.endFrame();
        }
    };
    var ids: [3]u64 = undefined;
    const p: Interaction.Pointer = .{ .x = -1, .y = -1, .down = false, .was_down = false };
    B.frame(&c, it.next(&c, null, p, .{}, 0), &ids);
    const t = std.testing;
    var input = it.next(&c, null, p, .{ .tab = 1 }, 0);
    try t.expectEqual(ids[2], input.focused);
    try t.expect(input.focus_visible);
    B.frame(&c, input, &ids);
    try t.expect(c.nodes.items[2].flags.focus_visible);
    input = it.next(&c, null, p, .{ .tab = 1 }, 0);
    try t.expectEqual(ids[0], input.focused);
    B.frame(&c, input, &ids);
    input = it.next(&c, null, p, .{ .tab = -1 }, 0);
    try t.expectEqual(ids[2], input.focused);
    B.frame(&c, input, &ids);
    input = it.next(&c, null, p, .{ .tab = -1 }, 0);
    try t.expectEqual(ids[1], input.focused); // 从 first 档往前绕到最后一个普通的
    B.frame(&c, input, &ids);
    // 空格：按下时是按下状态、不触发，松开才触发；按住的重复不算（同原生按钮）
    input = it.next(&c, null, p, .{ .space_down = true }, 0);
    try t.expectEqual(@as(u64, 0), input.clicked);
    try t.expectEqual(ids[1], input.pressed);
    B.frame(&c, input, &ids);
    input = it.next(&c, null, p, .{ .space_up = true }, 0);
    try t.expectEqual(ids[1], input.clicked);
    try t.expectEqual(@as(u64, 0), input.pressed);
    // Enter 按下就触发
    B.frame(&c, input, &ids);
    input = it.next(&c, null, p, .{ .enter = true }, 0);
    try t.expectEqual(ids[1], input.clicked);
}

/// 测试用：工具栏（横向方向键导航）
const TestToolbar = struct {
    pub const Part = enum {
        root,
        item,
        pub const component = "test_toolbar";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .input = .{ .arrow_nav = .horizontal } },
        .item = .{ .input = .{ .focusable = .on } },
    } };
};

test "Esc：只给上一帧先序里最后登记的（最上面的浮层），一次关一层" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var it: Interaction = .{};
    const p: Interaction.Pointer = .{ .x = -1, .y = -1, .down = false, .was_down = false };
    // 第一帧：外层 1、里层 2 都登记，还没有接收者
    c.beginFrame(it.next(&c, null, p, .{ .escape = true }, 0));
    try std.testing.expect(!c.takeEscape(1));
    try std.testing.expect(!c.takeEscape(2));
    c.endFrame();
    try std.testing.expect(c.escapeWanted());
    // 按 Esc：只有里层收到；它关掉不再登记，下一次轮到外层
    c.beginFrame(it.next(&c, null, p, .{ .escape = true }, 0));
    try std.testing.expect(!c.takeEscape(1));
    try std.testing.expect(c.takeEscape(2));
    c.endFrame();
    c.beginFrame(it.next(&c, null, p, .{ .escape = true }, 0));
    try std.testing.expect(c.takeEscape(1));
    c.endFrame();
    c.beginFrame(it.next(&c, null, p, .{}, 0));
    c.endFrame();
    try std.testing.expect(!c.escapeWanted());
}

test "方向键：工具栏里左右键按文档顺序移动焦点、到头停住、上下键不动" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var it: Interaction = .{};
    var ids: [3]u64 = undefined;
    const build = struct {
        fn f(core: *Core, input: node_tree.Input, out: *[3]u64) void {
            core.beginFrame(input);
            const p: TestToolbar.Props = .{};
            const el = core.open(TestToolbar, "工具栏", &p, core.recipeParts(@TypeOf(TestToolbar.recipe), &TestToolbar.recipe, .{}));
            for (0..3) |k| {
                _ = core.key(k);
                out[k] = el.leafId(.item, "x", null);
            }
            el.close();
            core.endFrame();
        }
    }.f;
    const p: Interaction.Pointer = .{ .x = -1, .y = -1, .down = false, .was_down = false };
    build(&c, it.next(&c, null, p, .{}, 0), &ids);
    const t = std.testing;
    const steps = [_]struct { keys: Interaction.Keys, want: usize }{
        .{ .keys = .{ .tab = 1 }, .want = 0 },
        .{ .keys = .{ .arrow = .{ 1, 0 } }, .want = 1 },
        .{ .keys = .{ .arrow = .{ 1, 0 } }, .want = 2 },
        .{ .keys = .{ .arrow = .{ 1, 0 } }, .want = 2 },
        .{ .keys = .{ .arrow = .{ 0, 1 } }, .want = 2 },
        .{ .keys = .{ .arrow = .{ -1, 0 } }, .want = 1 },
    };
    for (steps) |s| {
        const input = it.next(&c, null, p, s.keys, 0);
        try t.expectEqual(ids[s.want], input.focused);
        build(&c, input, &ids);
    }
}

test "方向键范围里 Home / End 到第一个 / 最后一个（跳过不可用的）；进子树时先要 autofocus 的" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var it: Interaction = .{};
    var ids: [4]u64 = undefined;
    var root: u64 = 0;
    const Build = struct {
        fn f(core: *Core, input: node_tree.Input, out: *[4]u64, root_id: *u64, focus_first: bool) void {
            core.beginFrame(input);
            const p: TestToolbar.Props = .{};
            const el = core.open(TestToolbar, "工具栏", &p, core.recipeParts(@TypeOf(TestToolbar.recipe), &TestToolbar.recipe, .{}));
            root_id.* = el.id();
            for (0..4) |k| {
                _ = core.key(k);
                // 最后一个不可用（仍可聚焦），第三个写了 autofocus
                const d: node_tree.Div = .{ .input = .{ .disabled = if (k == 3) .on else .unset, .focus_when_disabled = if (k == 3) .on else .unset, .autofocus = if (k == 2) .on else .unset } };
                out[k] = el.leafId(.item, "x", &d);
            }
            if (focus_first) core.focusFirstIn(el.id());
            el.close();
            core.endFrame();
        }
    };
    const p: Interaction.Pointer = .{ .x = -1, .y = -1, .down = false, .was_down = false };
    Build.f(&c, it.next(&c, null, p, .{}, 0), &ids, &root, false);
    const t = std.testing;
    var input = it.next(&c, null, p, .{ .tab = 1 }, 0);
    try t.expectEqual(ids[0], input.focused);
    Build.f(&c, input, &ids, &root, false);
    input = it.next(&c, null, p, .{ .edits = &.{.{ .key = .end }} }, 0);
    try t.expectEqual(ids[2], input.focused);
    try t.expect(input.focus_visible);
    Build.f(&c, input, &ids, &root, false);
    input = it.next(&c, null, p, .{ .edits = &.{.{ .key = .home }} }, 0);
    try t.expectEqual(ids[0], input.focused);
    // 要求把焦点放进这棵子树：落在 autofocus 的第三个，不是第一个
    Build.f(&c, input, &ids, &root, true);
    input = it.next(&c, null, p, .{}, 0);
    try t.expectEqual(ids[2], input.focused);
}

/// 测试用：网格（方向键按位置导航），每行是一个 TestRow
const TestGrid = struct {
    pub const Part = enum {
        root,
        pub const component = "test_grid";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .layout = .{ .direction = .column }, .input = .{ .arrow_nav = .both } },
    } };
};

const TestRow = struct {
    pub const Part = enum {
        root,
        cell,
        pub const component = "test_row";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .layout = .{ .direction = .row } },
        .cell = .{ .layout = .{ .padding = .{ .all = .lg } }, .input = .{ .focusable = .on } },
    } };
};

test "方向键：网格里按上一帧的位置找这个方向上最近的、跨行也能走、边上停住" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var it: Interaction = .{};
    const m: values.Metrics = .{};
    const backend = FixedText.backend;
    var ids: [2][2]u64 = undefined;
    const build = struct {
        fn f(core: *Core, input: node_tree.Input, out: *[2][2]u64) void {
            core.beginFrame(input);
            const gp: TestGrid.Props = .{};
            const g = core.open(TestGrid, "网格", &gp, core.recipeParts(@TypeOf(TestGrid.recipe), &TestGrid.recipe, .{}));
            for (0..2) |r| {
                _ = core.key(r);
                const rp: TestRow.Props = .{};
                const row = core.open(TestRow, "行", &rp, core.recipeParts(@TypeOf(TestRow.recipe), &TestRow.recipe, .{}));
                for (0..2) |k| {
                    _ = core.key(k);
                    out[r][k] = row.leafId(.cell, "x", null);
                }
                row.close();
            }
            g.close();
            core.endFrame();
        }
    }.f;
    const p: Interaction.Pointer = .{ .x = -1, .y = -1, .down = false, .was_down = false };
    build(&c, it.next(&c, null, p, .{}, 0), &ids);
    var last = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, backend);
    const t = std.testing;
    const steps = [_]struct { keys: Interaction.Keys, want: [2]usize }{
        .{ .keys = .{ .tab = 1 }, .want = .{ 0, 0 } },
        .{ .keys = .{ .arrow = .{ 1, 0 } }, .want = .{ 0, 1 } },
        .{ .keys = .{ .arrow = .{ 0, 1 } }, .want = .{ 1, 1 } },
        .{ .keys = .{ .arrow = .{ -1, 0 } }, .want = .{ 1, 0 } },
        .{ .keys = .{ .arrow = .{ 0, -1 } }, .want = .{ 0, 0 } },
        .{ .keys = .{ .arrow = .{ 0, -1 } }, .want = .{ 0, 0 } },
        .{ .keys = .{ .arrow = .{ -1, 0 } }, .want = .{ 0, 0 } },
    };
    for (steps) |s| {
        const input = it.next(&c, last, p, s.keys, 0);
        try t.expectEqual(ids[s.want[0]][s.want[1]], input.focused);
        build(&c, input, &ids);
        last = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, backend);
    }
}

/// 测试用：按钮 + 弹出菜单（浮层）
const TestMenu = struct {
    pub const Part = enum {
        root,
        menu,
        item,
        pub const component = "test_menu";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .layout = .{ .padding = .{ .all = .lg }, .align_self = .start }, .input = .{ .focusable = .on } },
        .menu = .{ .layout = .{ .layer = .overlay, .placement = .bottom_start, .direction = .column } },
        .item = .{ .layout = .{ .padding = .{ .all = .sm } }, .input = .{ .focusable = .on, .cursor = .pointer } },
    } };
};

fn buildMenu(c: *Core, input: node_tree.Input, modal: bool) [3]u64 {
    c.beginFrame(input);
    const props_: TestMenu.Props = .{};
    const el = c.open(TestMenu, "文件", &props_, c.recipeParts(@TypeOf(TestMenu.recipe), &TestMenu.recipe, .{}));
    const button = el.id();
    el.leaf(.item, "按钮里的字");
    const menu = el.child(.menu, "");
    if (modal) menu.node().props = blk: {
        const d = c.arena().create(node_tree.Div) catch @panic("OOM");
        d.* = menu.node().props.*;
        d.input.scope = .modal;
        d.layout.placement = .center;
        break :blk d;
    };
    _ = c.key(1);
    const first = menu.leafId(.item, "新建", null);
    _ = c.key(2);
    _ = menu.leafId(.item, "打开", null);
    menu.close();
    el.close();
    c.endFrame();
    return .{ button, first, menu.id() };
}

test "浮层：不占父节点的文档流、放在锚点下方、先参与命中；模态浮层挡住下层" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    const m: values.Metrics = .{};
    const backend = FixedText.backend;
    const t = std.testing;

    var ids = buildMenu(&c, .{}, false);
    var r = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, backend);
    const button = r.boxes[0];
    // 按钮高 = 文字行高 17.5 + 文字部件的内边距 sm 7×2 + 按钮内边距 lg 14×2 = 59.5，取整 60；菜单不撑高它
    try t.expectEqual(@as(f32, 60), button.h);
    const menu = r.boxes[2];
    // 离锚点 6、离视口边缘至少 8（同 vue-tsx-pro 的浮层定位）：按钮贴着视口左边，菜单挪进 8 像素
    try t.expectEqual(@as(f32, 8), menu.x);
    try t.expectEqual(button.y + button.h + 6, menu.y);
    try t.expectEqual(node_tree.Div, @TypeOf(c.nodes.items[2].props.*));
    try t.expectEqual(@import("../style/tokens.zig").Layer.overlay, r.layers[3]);
    // 点在菜单第一项上：命中菜单项（不是下面的按钮）
    try t.expectEqual(ids[1], hitTest(&c, r, menu.x + 2, menu.y + 2));
    // 点在按钮上：按钮
    try t.expectEqual(ids[0], hitTest(&c, r, button.x + 2, button.y + 2));

    // 模态：菜单居中、按钮点不到
    ids = buildMenu(&c, .{}, true);
    r = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, backend);
    try t.expectEqual(@as(u64, 0), hitTest(&c, r, r.boxes[0].x + 2, r.boxes[0].y + 2));
    try t.expectEqual(ids[1], hitTest(&c, r, r.boxes[3].x + 2, r.boxes[3].y + 2));
    try t.expectEqual(@round((400 - r.boxes[2].w) / 2), r.boxes[2].x);
}

/// 测试用：固定高度的竖向滚动区
const TestScroll = struct {
    pub const Part = enum {
        root,
        row,
        pub const component = "test_scroll";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .layout = .{ .direction = .column, .height = .xl, .overflow = .scroll_y } },
    } };
};

test "滚动：滚轮滚指针下的滚动区、子树跟着平移、偏移夹在滚动范围里" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var it: Interaction = .{};
    const m: values.Metrics = .{};
    const backend = FixedText.backend;
    var last: ?arrange_mod.Arranged = null;
    // 帧 1 滚一格，帧 2 滚很多格（夹到底）
    const scrolls = [_]f32{ 0, 1, 100 };
    var first_row_y: [3]f32 = undefined;
    var id: u64 = 0;
    for (scrolls, 0..) |sc, frame| {
        const input = it.next(&c, last, .{ .x = 10, .y = 10, .down = false, .was_down = false, .scroll = sc }, .{}, 0);
        c.beginFrame(input);
        const props_: TestScroll.Props = .{};
        const el = c.open(TestScroll, "列表", &props_, c.recipeParts(@TypeOf(TestScroll.recipe), &TestScroll.recipe, .{}));
        for (0..10) |k| {
            _ = c.key(k);
            el.leaf(.row, "row");
        }
        id = el.id();
        el.close();
        c.endFrame();
        last = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, backend);
        first_row_y[frame] = last.?.boxes[1].y;
    }
    const t = std.testing;
    // 容器高 3.5em = 49，10 行各 17.5：滚动范围 175 - 49 = 126
    try t.expectEqual(@as(f32, 126), last.?.layouts[0].scrollHeight());
    // 一格 = 3 行 × 14 × 1.25 = 52.5
    try t.expectEqual(@as(f32, -52.5), first_row_y[1] - first_row_y[0]);
    try t.expectEqual(@as(f32, -126), first_row_y[2] - first_row_y[0]);
    try t.expectEqual(@as(f32, 126), c.scrollOffset(id)[1]);
    // 滚出可见范围的第一行：裁剪范围是容器，它的盒子在容器上方
    try t.expect(last.?.boxes[1].y + last.?.boxes[1].h <= last.?.clips[1].y);
    // 可滚动的纯布局容器提供 Scroll，子行同时能请求 ScrollItem。
    const access = @import("a11y.zig");
    const tree = try access.Tree.create(t.allocator);
    defer tree.release();
    try access.build(tree, &c, &last.?, .{ 400, 300 }, it.focused);
    const scroller = tree.get(id).?;
    try t.expect(!scroller.actions.click);
    const metrics = scroller.scroll.?.*;
    try t.expectEqual(@as(f64, -1), metrics[0].percent());
    try t.expectEqual(@as(f64, 100), metrics[0].viewPercent());
    try t.expectEqual(@as(f64, 100), metrics[1].percent());
    try t.expectApproxEqAbs(@as(f64, 28), metrics[1].viewPercent(), 0.01);
    access.applyScroll(&c, &last.?, id, .{ .percent = .{ -1, 0 } });
    access.applyScroll(&c, &last.?, id, .{ .by = .{ .unchanged, .line_forward } });
    access.applyScroll(&c, &last.?, id, .{ .by = .{ .unchanged, .line_forward } });
    try t.expectEqual(@as(f32, 80), c.scrollOffset(id)[1]);
    access.applyScroll(&c, &last.?, id, .{ .percent = .{ 30, 50 } });
    try t.expectEqual(@as(f32, 80), c.scrollOffset(id)[1]);
    access.applyScroll(&c, &last.?, id, .{ .by = .{ .unchanged, .page_forward } });
    try t.expectApproxEqAbs(@as(f32, 124.1), c.scrollOffset(id)[1], 0.01);
    const first = c.nodes.items[1].id;
    try t.expect(tree.get(first).?.actions.scroll_into_view);
    try t.expect(!tree.root().?.actions.scroll_into_view);
    const revealed = it.next(&c, last, .{ .x = -1, .y = -1, .down = false, .was_down = false }, .{ .reveal = first }, 1);
    try t.expectEqual(@as(f32, 0), c.scrollOffset(id)[1]);
    try t.expectEqual(@as(u64, 0), revealed.focused);
    try t.expectEqual(@as(u64, 0), revealed.clicked);
}

test "命中：悬停文字部件落到可交互的按钮上；按下、在同一个节点上松开才算点击" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var it: Interaction = .{};
    const m: values.Metrics = .{};
    const backend = FixedText.backend;
    var last: ?arrange_mod.Arranged = null;
    var clicked: u64 = 0;
    var button_id: u64 = 0;
    // 帧 0：没有排版；帧 1：指针在文字上按下；帧 2：松开
    const pointers = [_]Interaction.Pointer{
        .{ .x = -1, .y = -1, .down = false, .was_down = false },
        .{ .x = 20, .y = 20, .down = true, .was_down = false },
        .{ .x = 20, .y = 20, .down = false, .was_down = true },
    };
    for (pointers, 0..) |p, frame| {
        const input = it.next(&c, last, p, .{}, 0);
        if (frame == 1) {
            try std.testing.expectEqual(button_id, input.hovered);
            try std.testing.expectEqual(button_id, input.pressed);
            try std.testing.expectEqual(@as(u64, 0), input.clicked);
        }
        if (frame == 2) clicked = input.clicked;
        c.beginFrame(input);
        const props_: TestButton.Props = .{};
        const el = c.open(TestButton, "确定", &props_, c.recipeParts(@TypeOf(TestButton.recipe), &TestButton.recipe, .{}));
        el.leaf(.label, "OK");
        button_id = el.id();
        el.close();
        c.endFrame();
        last = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, backend);
    }
    try std.testing.expectEqual(button_id, clicked);
    try std.testing.expectEqual(button_id, it.focused);
}
