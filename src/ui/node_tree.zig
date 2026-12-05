//! 界面内核 `Core`：每帧重建的节点树、帧 arena、按 id 保存的状态、上下文和 provider、配方缓存、属性的层层合并。
//! 不知道有哪些组件：组件库（kit）定义带组件方法的 `Gui`、由登记表生成主题类型，把主题那一层交给 `resolveWith`（docs/plan.md §3.2）。
//!
//! 一个组件的属性从下到上叠这几层（每层都是同一种类型：组件参数 `C.Props`）：
//!   1. 主题里这个组件的定制（`theme.button`）
//!   2. provider 补丁，从外到内（`ui.provider(.{ .button = .{ ... } })`，ButtonGroup 也是这样把外观交给组里的按钮）
//!   3. 调用方写的
//! 合并后：档位（variant、tone……）选出配方，配方给每个部件一份 Div；参数里透传给根的分组盖在根上，`parts` 盖在各部件上；
//! 部件本身是另一个组件时，这一部件的覆盖就是那个组件的参数，原样交给它，它再按同样的规则叠下去。
//! 移自原型 `prototypes/ui-sketch/src/ui/tree.zig`。
const std = @import("std");
const core_lib = @import("core");
const gfx2d = @import("gfx2d/root.zig");
const props = @import("style/props.zig");
const layout = @import("layout/root.zig");
const text_edit = @import("text_edit.zig");

pub const Div = props.Div;
pub const Flags = props.Flags;
const Cursor = @import("style/tokens.zig").Cursor;
const Color = @import("style/tokens.zig").Color;
const Layer = @import("style/tokens.zig").Layer;
const Size = @import("style/tokens.zig").Size;

/// 节点不可用：组件按状态设的（`setDisabled`）或者属性里写的（`input.disabled`）
pub fn isDisabled(n: *const Node) bool {
    return n.flags.disabled or n.props.input.disabled == .on;
}

/// 节点自己是不是浮层的根（脱离父节点的文档流）
pub fn isOverlayRootDiv(d: *const Div) bool {
    return switch (d.layout.layer) {
        .raised, .overlay, .top => true,
        else => false,
    };
}

/// 不可用时仍可聚焦（同网页的 aria-disabled：焦点不跳过它，读屏念“不可用”，点击无效）
pub fn focusableWhenDisabled(n: *const Node) bool {
    return n.props.input.focus_when_disabled == .on;
}

pub const Node = struct {
    id: u64,
    parent: u32,
    depth: u16,
    flags: Flags = .{},
    component: []const u8,
    part: []const u8,
    text: []const u8 = "",
    /// 矢量图标（叶子节点画在内容盒里，尺寸由 layout 定）
    vector: ?*const gfx2d.Vector = null,
    /// 任意路径（图表的折线和面积、曲线、连线）：画在内容盒里、按节点的宽高不等比（见 `Shape`）；在帧 arena 里
    shape: ?*const Shape = null,
    /// 位图（叶子节点铺满内容盒、等比裁掉多的，同 CSS object-fit: cover；圆角跟节点）；宿主的 BitmapCache 画时上传
    bitmap: ?*const gfx2d.Bitmap = null,
    bitmap_fit: gfx2d.ImageFit = .cover,
    /// 浮层的根贴着哪个节点定位（元素 id；0 是逻辑上的父节点）：提示、菜单贴着触发器，而它们不是触发器的孩子（`El.anchorTo`）
    anchor: u64 = 0,
    /// 浮层的根贴着这个点放（物理像素：右键菜单）；写了就盖过 anchor
    anchor_point: ?[2]f32 = null,
    /// 可编辑的文字（输入框的输入区）：绘制画选区底色和光标，并记下字符边界的位置（下一帧点击定位光标用，`Core.textIndexAt`）
    edit: ?EditMark = null,
    /// 输入组件能否接收设值操作。文字输入区和绘制光标的叶子可以是不同节点。
    value_writable: ?bool = null,
    /// 多数节点直接指向配方缓存里的属性（8 字节、不复制）；有覆盖时才在帧 arena 里合成一份
    props: *const Div,
};

pub const no_parent = std.math.maxInt(u32);

test "字符串键：字面量与不同缓冲里的同一内容共享状态，原地改名得到新标识" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var a = [_]u8{ 'a', 'b' };
    var b = [_]u8{ 'a', 'b' };
    const left: []const u8 = &a;
    const right: []const u8 = &b;
    const id = c.key(left).scopeId(0);
    try std.testing.expectEqual(id, c.key("ab").scopeId(0));
    try std.testing.expectEqual(id, c.key(right).scopeId(0));
    b[0] = 'c';
    try std.testing.expect(id != c.key(right).scopeId(0));
    try std.testing.expect(c.key(left.ptr).scopeId(0) != c.key(right.ptr).scopeId(0));
}

/// 文字节点上的光标和选区（字节偏移）；caret_visible 是闪烁里亮的那半（组件按时间算）。
/// runs 给单行的可编辑文字分段上色（代码编辑器的语法高亮），按 end 递增排；行内排版容器里的多行文字不看它
pub const EditMark = struct {
    caret: u32,
    anchor: u32,
    caret_visible: bool = false,
    runs: []const ColorRun = &.{},
    /// 底色和下划线的范围（字节偏移）：搜索命中、选中词的同名高亮、诊断；底色在选区下面，下划线在字下面
    marks: []const TextMark = &.{},
    /// 选区越过了行尾（多行选区里的一行）：选区底色从字的末尾铺到内容盒的右边（同 CodeMirror）
    select_eol: bool = false,
    /// 输入法正在组的字：画在光标处、带下划线，后面的字往右让；空时焦点在这个节点上就用 Input.preedit
    preedit: []const u8 = "",
};

/// 可编辑文字上的一段标记：[start, end) 字节偏移；background 铺底色（unset 不铺），underline 在字下面画一条线（unset 不画）
pub const TextMark = struct { start: u32, end: u32, background: Color = .unset, underline: Color = .unset };

/// 节点上的声明式路径（用户 2026-12-03 定：画任意路径用节点上挂的路径，不用绘制回调）。
/// 命令同矢量图标（move / line / cubic / close），坐标是内容盒里的逻辑像素（units = .px）或 0～1 的比例（.fraction，按内容盒的宽高不等比）；
/// 先填充再描边（都可以没有）；颜色是 token（unset 是节点的文字色）或 rgba，再乘 opacity。
/// 内核按换算后的命令缓存轮廓，数据和尺寸没变不重算。排版、命中、读屏照旧走节点（路径不参与命中）。
pub const Shape = struct {
    cmds: []const gfx2d.vector.Cmd,
    units: Units = .px,
    fill: ?Paint = null,
    stroke: ?Stroke = null,

    pub const Units = enum { px, fraction };
    pub const Paint = struct { color: Color = .unset, rgba: ?u32 = null, opacity: f32 = 1 };
    pub const Stroke = struct {
        /// 线宽（逻辑像素）
        width: f32 = 2,
        paint: Paint = .{},
        /// 只描前面这么多（0～1，折线一笔画出的入场动画）
        progress: f32 = 1,
        /// 虚线：实线段长、间隔长（逻辑像素，同 SVG 的 stroke-dasharray 两个数；每段两端半圆头）；没写是实线
        dash: ?[2]f32 = null,
    };
};

/// 一段文字的颜色：从上一段的 end（第一段从 0）到这一段的 end（字节偏移，不含）；unset 是节点的文字色，最后一段之后的也是
pub const ColorRun = struct { end: u32, color: Color };

/// 上一帧画出来的可编辑文字：各字素边界的字节偏移、屏幕 x 和所在行的顶 y（物理像素），行高。
/// 多行时一行的边界从行首到行尾（含），折行处同一个偏移可能出现两次（上一行末、下一行首）
pub const TextHit = struct { offsets: []const u32, xs: []const f32, ys: []const f32, line_h: f32 };

/// 以元素 id 为键的表：id 已经是均匀的散列值，直接当桶的散列用
const IdContext = struct {
    pub fn hash(_: IdContext, k: u64) u64 {
        return k;
    }
    pub fn eql(_: IdContext, a: u64, b: u64) bool {
        return a == b;
    }
};
/// provider 不挂在元素上，由作用域结束时撤掉
const no_owner = std.math.maxInt(u32) - 1;

/// 静态文字的选择：node 是 0 时没有；锚点和光标是字节偏移（字素边界）
pub const TextSelection = struct {
    node: u64 = 0,
    anchor: u32 = 0,
    caret: u32 = 0,
    dragging: bool = false,

    /// 这个节点上选中的字节范围（空的、不是它的时 null）
    pub fn rangeIn(s: TextSelection, id: u64) ?[2]u32 {
        if (s.node == 0 or s.node != id or s.anchor == s.caret) return null;
        return .{ @min(s.anchor, s.caret), @max(s.anchor, s.caret) };
    }
};

/// 组件要宿主存的一个文件（“另存为”，用户 2026-12-03 定）：宿主弹系统的另存为（文件名预填 stem.extension），选好后写进去。
/// content 是现成的字节（CSV、JSON），或者一个节点的子树画成的 PNG（宿主按屏幕的物理像素离屏画，见 paint 的 subtree）
pub const SaveRequest = struct {
    stem: []const u8,
    extension: []const u8,
    content: Content,
    pub const Content = union(enum) { bytes: []const u8, capture: Capture };
};

/// 要画成 PNG 的一棵子树：region 是画哪一块（以节点盒子左上角为原点的屏幕物理像素 x、y、宽、高，可以超出盒子：画布的世界层
/// 是 0 × 0 的盒子、孩子都在外面），不写是节点的盒子；scale 是输出的像素比屏幕的物理像素（导出和视口缩放无关的两倍图时用；
/// 文字和路径都是矢量，放大不糊）。画的是这棵子树自己：祖先的裁剪（视口）不算
pub const Capture = struct { node: u64, region: ?[4]f32 = null, scale: f32 = 1 };

pub const FileInput = struct {
    pub const Entry = @import("platform").files.Entry;
    pub const Batch = @import("platform").files.Batch;
    pub const Options = @import("platform").OpenOptions;
    pub const Zone = struct { token: u64 = 0, directory: bool = false };
    pub const Request = struct { target: u64, options: Options };
};

pub const Input = struct {
    /// 指针下最近的可交互节点（可聚焦或设了光标）：点击、Response.hovered 按它
    hovered: u64 = 0,
    /// 指针下最深的节点（上一帧的树）：同 CSS 的 :hover，它和它的祖先都算悬停（画悬停样子用，见 Core.bubbleHover）；
    /// 光标也从它往上找（同 CSS 的 cursor 继承）
    hover_deep: u64 = 0,
    pressed: u64 = 0,
    clicked: u64 = 0,
    focused: u64 = 0,
    /// Tab 关闭弹层时的触发器 id。焦点已经按移除弹层后的顺序前进或后退。
    tab_closed: u64 = 0,
    /// 本帧 Tab 的前进 / 后退方向，供单元格编辑器提交后继续到相邻格。
    tab_delta: i2 = 0,
    /// 焦点是键盘移过来的（显示焦点环；鼠标点出来的焦点只有文字输入显示，同 CSS 的 :focus-visible）
    focus_visible: bool = false,
    typed: []const u8 = "",
    /// 输入法正在组的字（预编辑）：焦点所在的可编辑文字自动画在光标处（带下划线）；焦点不在文字叶子上的组件（代码编辑器）放进 EditMark.preedit
    preedit: []const u8 = "",
    enter: bool = false,
    /// Ctrl（Mac 上是 ⌘）和这一帧的键一起按着：Ctrl+Enter 保存多行文字（Textarea 的 committed、InlineEdit）
    ctrl: bool = false,
    /// F2：就地编辑 / 重命名（焦点所在的组件自己响应：InlineEdit、树里的节点）
    rename: bool = false,
    /// Shift 按着（Shift+点击扩展选区）
    shift: bool = false,
    /// Alt 和这一帧的方向键一起按着（标签页 Alt + ←→ 挪位置；这时内核不按方向键移焦点）
    alt: bool = false,
    /// 这一帧在它上面松开了中键的可交互节点（0 是没有）：标签页中键关闭
    middle_clicked: u64 = 0,
    /// 这一帧按的功能键（1～24 是 F1～F24，0 是没有）：通知区域的 F8
    function_key: u8 = 0,
    /// 窗口是活动窗口（有键盘焦点、没有最小化）：通知在窗口切到后台时暂停计时（同网页 document.hidden）
    window_active: bool = true,
    /// 这一帧按的快捷键（带 Ctrl / Alt 的字母、数字、空格，F1～F24、Delete、Insert；见 Hotkey），用 `Core.hotkey` 问
    hotkeys: []const Hotkey = &.{},
    /// 焦点在可编辑的文字上（输入框、文本框、代码编辑器）：命令的快捷键默认不在这里触发（同对面 useHotkeys 的 inInputs = false）
    focus_in_text: bool = false,
    /// 指针锁定中这一帧的相对移动（鼠标的原始计数，和光标加速无关）；没锁定时是 0
    pointer_delta: [2]f32 = .{ 0, 0 },
    /// 按了快捷键的帧：焦点节点连同祖先的 id（上一帧的树），用 `Core.focusWithin` 问；没有快捷键的帧是空的
    focus_path: []const u64 = &.{},
    /// 同一目标上的指针连击次数（1 单击、2 双击、3 三击；键盘和读屏激活是 0）：输入框双击选词、三击全选
    click_count: u8 = 1,
    scroll: f32 = 0,
    /// 自行接收滚轮的控件 id。捏合单独带屏幕中心、增量倍率与接收者。
    wheel_target: u64 = 0,
    pinch: ?Pinch = null,
    /// 程序给输入框设值（读屏的 SetValue、自动化）：target 是输入部件的 id，组件整个换掉自己的文字
    assign: Assign = .{},
    range_assign: RangeAssign = .{},
    /// 读屏明确指定的展开状态。连续请求相同的值时保持幂等。
    expansion: Expansion = .{},
    file_drag: u64 = 0,
    file_batch: ?FileInput.Batch = null,
    /// 这一帧的时间（秒，单调递增）：组件做延迟显示、计时用，要在某个时刻重画就 `wakeAt`
    time: f64 = 0,
    /// 宿主给的本地日期（1970-01-01 起的天数；同网页里按浏览器时区的“今天”）：时限标记默认按它算；
    /// 无头、宿主没给时是 null
    today: ?i32 = null,
    /// 按下的位置（物理像素）；空格按住和松开触发点击的那一帧 press_keyboard 为真。波纹从这里（键盘从中心）开始
    press_point: [2]f32 = .{ 0, 0 },
    press_keyboard: bool = false,
    /// 这一帧被 Enter 激活的节点：没有按着的状态，波纹从中心闪一下
    flash: u64 = 0,
    /// 指针位置（物理像素；不在窗口里是负数）：浮层滚动条按它判断指针在不在容器上
    pointer: [2]f32 = .{ -1, -1 },
    /// 正在拖滑块的滚动容器（0 是没有）
    scroll_drag: u64 = 0,
    /// 指针这一帧刚按下（不在滚动条上）和按到的节点连同祖先的 id（上一帧的树，从里到外）：浮层判断点在了外面用（`pressedOutside`）
    press_started: bool = false,
    press_path: []const u64 = &.{},
    /// 按到的节点所在的层（模态对话框不把按在更高一层上的——顶层的通知——当成点在外面，见 `pressedAbove`）
    press_layer: Layer = .unset,
    /// 这一帧按的方向键（右 / 下是 +1）：组件自己响应的用（菜单的触发器上 ↓ / ↑ 打开）；焦点在导航范围里移动由内核做
    arrow: [2]i2 = .{ 0, 0 },
    /// 焦点是这一帧按方向键移过来的（单选组：方向键移到哪个就选哪个，Tab 进来不选，同原生 radio）
    focus_by_arrow: bool = false,
    /// 这一帧的编辑键（←→ Home End 退格 Delete Ctrl+A/C/X/V）和粘贴的文字：焦点所在的输入框用（ui/text_edit.zig）
    edits: []const text_edit.Press = &.{},
    paste: []const u8 = "",
    /// Page Up -1、Page Down +1
    page: i2 = 0,
    /// Esc 按下：组件不直接看它，用 `Core.takeEscape` 问是不是轮到自己（只有最上面的浮层收到）
    escape: bool = false,
    /// 这一帧要弹右键菜单：弹出的位置（物理像素）和触发的节点连同祖先的 id（上一帧的树；空是没有），用 `Core.contextMenuIn` 问
    context_path: []const u64 = &.{},
    context_point: [2]f32 = .{ 0, 0 },

    pub const Pinch = struct { point: [2]f32, factor: f32, target: u64 = 0 };
    pub const Expansion = struct { target: u64 = 0, open: bool = false };
    pub const RangeAssign = struct {
        target: u64 = 0,
        value: f64 = 0,

        /// 平台请求可能跨帧到达，使用控件此时的标识和边界再核对一次。
        pub fn forNode(request: RangeAssign, id: u64, low: f64, high: f64) ?f64 {
            if (id == 0 or request.target != id or !std.math.isFinite(request.value) or request.value < low or request.value > high) return null;
            return request.value;
        }
    };
    pub const Assign = struct { target: u64 = 0, text: []const u8 = "" };
};

/// 快捷键：key 是大写字母、数字、空格、主键盘的符号键（`/ \ - = , . ; ' ` [ ]`，美式布局不按 Shift 的字符），
/// 或 0x80 起的功能键（`Hotkey.f(n)`、`delete`、`insert`）；0 是没有。
/// 宿主交来的（Input.hotkeys）：带 Ctrl / Alt 的字母、数字、空格、符号键，以及任何修饰下的 F1～F24、Delete、Insert（不带修饰的字母是打字，不进来）。
/// 字母、数字、符号按物理键位（和键盘布局无关，Ctrl+Shift+[ 的键是 '['）。写法和显示同 vue-tsx-pro 的 hotkeys（Windows 上 Mod 就是 Ctrl）：
///
///   const save = ui.Hotkey.parse("Ctrl+S");            // 写错编译期报错；配置文件里的用 tryParse
///   g.core.fmt("{f}", .{save})                         // "Ctrl+S"（菜单、Kbd 显示用）
pub const Hotkey = struct {
    key: u8 = 0,
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,

    /// F1～F24 是 0x80～0x97
    pub fn f(comptime n: u8) u8 {
        if (n < 1 or n > 24) @compileError("F1..F24");
        return 0x7F + n;
    }
    pub const delete: u8 = 0x98;
    pub const insert: u8 = 0x99;
    /// 能当快捷键的符号键（`+` 不在里面：它是连接符，主键盘上的 + 写 `=`）
    pub const symbol_keys = "/\\-=,.;'`[]";

    pub fn eql(a: Hotkey, b: Hotkey) bool {
        return a.key == b.key and a.ctrl == b.ctrl and a.shift == b.shift and a.alt == b.alt;
    }

    /// "Ctrl+Shift+K"、"F5"、"Alt+1"、"Ctrl+Delete"、"Ctrl+Space"：修饰键 Ctrl（Mod 同它）、Shift、Alt 用 + 连，不分大小写；
    /// 不认识的键或重复的修饰键是 null
    pub fn tryParse(s: []const u8) ?Hotkey {
        var h: Hotkey = .{};
        var it = std.mem.splitScalar(u8, s, '+');
        while (it.next()) |raw| {
            const part = std.mem.trim(u8, raw, " ");
            if (it.peek() != null) {
                const m = if (std.ascii.eqlIgnoreCase(part, "ctrl") or std.ascii.eqlIgnoreCase(part, "mod")) &h.ctrl else if (std.ascii.eqlIgnoreCase(part, "shift")) &h.shift else if (std.ascii.eqlIgnoreCase(part, "alt")) &h.alt else return null;
                if (m.*) return null;
                m.* = true;
                continue;
            }
            h.key = keyOf(part) orelse return null;
        }
        return if (h.key == 0) null else h;
    }

    /// 同 tryParse，写错时编译期报错
    pub fn parse(comptime s: []const u8) Hotkey {
        return comptime tryParse(s) orelse @compileError("bad hotkey: " ++ s);
    }

    fn keyOf(name: []const u8) ?u8 {
        if (name.len == 0) return null;
        if (name.len == 1) {
            const c = std.ascii.toUpper(name[0]);
            if (std.ascii.isAlphanumeric(c)) return c;
            return if (std.mem.findScalar(u8, symbol_keys, c) != null) c else null;
        }
        if (std.ascii.eqlIgnoreCase(name, "space")) return ' ';
        if (std.ascii.eqlIgnoreCase(name, "delete") or std.ascii.eqlIgnoreCase(name, "del")) return delete;
        if (std.ascii.eqlIgnoreCase(name, "insert") or std.ascii.eqlIgnoreCase(name, "ins")) return insert;
        if ((name[0] == 'F' or name[0] == 'f') and name.len <= 3) {
            const n = std.fmt.parseInt(u8, name[1..], 10) catch return null;
            return if (n >= 1 and n <= 24) 0x7F + n else null;
        }
        return null;
    }

    /// 显示的键名：字母数字原样、Space、Delete、Insert、F5
    fn keyName(key: u8, buf: *[4]u8) []const u8 {
        return switch (key) {
            ' ' => "Space",
            delete => "Delete",
            insert => "Insert",
            0x80...0x97 => std.mem.print(buf, "F{d}", .{key - 0x7F}) catch unreachable,
            else => blk: {
                buf[0] = key;
                break :blk buf[0..1];
            },
        };
    }

    /// 显示文字（同对面 Windows 上的写法）：Ctrl+Alt+Shift+K、F5、Ctrl+Delete；用 `{f}` 写
    pub fn format(h: Hotkey, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (h.key == 0) return;
        if (h.ctrl) try w.writeAll("Ctrl+");
        if (h.alt) try w.writeAll("Alt+");
        if (h.shift) try w.writeAll("Shift+");
        var buf: [4]u8 = undefined;
        try w.writeAll(keyName(h.key, &buf));
    }
};

test "快捷键：解析修饰键和功能键、不认识的是 null、显示文字同对面 Windows 的写法" {
    const t = std.testing;
    try t.expectEqual(Hotkey{ .key = 'K', .ctrl = true, .shift = true }, Hotkey.parse("Mod+Shift+k"));
    try t.expectEqual(Hotkey{ .key = Hotkey.f(5) }, Hotkey.parse("F5"));
    try t.expectEqual(Hotkey{ .key = Hotkey.delete, .ctrl = true }, Hotkey.parse("ctrl + delete"));
    try t.expectEqual(Hotkey{ .key = ' ', .ctrl = true }, Hotkey.parse("Ctrl+Space"));
    try t.expectEqual(Hotkey{ .key = '/', .ctrl = true }, Hotkey.parse("Ctrl+/"));
    try t.expectEqual(Hotkey{ .key = '[', .ctrl = true, .shift = true }, Hotkey.parse("Ctrl+Shift+["));
    try t.expect(Hotkey.tryParse("Ctrl+!") == null);
    try t.expect(Hotkey.tryParse("Ctrl+Ctrl+K") == null);
    try t.expect(Hotkey.tryParse("Hyper+K") == null);
    try t.expect(Hotkey.tryParse("F25") == null);
    try t.expect(Hotkey.tryParse("Ctrl+") == null);
    var buf: [32]u8 = undefined;
    try t.expectEqualStrings("Ctrl+Alt+Shift+K", try std.mem.print(&buf, "{f}", .{Hotkey.parse("Shift+Alt+Ctrl+K")}));
    try t.expectEqualStrings("Shift+F10", try std.mem.print(&buf, "{f}", .{Hotkey.parse("Shift+F10")}));
    try t.expectEqualStrings("Ctrl+Space", try std.mem.print(&buf, "{f}", .{Hotkey.parse("Ctrl+Space")}));
}

pub const Response = struct {
    id: u64,
    hovered: bool = false,
    clicked: bool = false,
    /// 指针在上面（不可用的也算：仍可聚焦的不可用按钮照样显示提示）
    over: bool = false,
    /// 键盘移来的焦点在它上面
    focus_visible: bool = false,
    /// 正按着
    pressed: bool = false,
    changed: bool = false,
    committed: bool = false,
    /// 正拖着改值（数字框的拖动微调）：这几帧的 changed 是过程中的，松手那一帧 committed（撤销只记那一步）
    dragging: bool = false,
};

pub const Core = struct {
    gpa: std.mem.Allocator,
    frame_arena: std.heap.ArenaAllocator,
    retained_arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    stack: std.ArrayList(u32) = .empty,
    provided: std.ArrayList(Provided) = .empty,
    recipe_cache: std.AutoHashMapUnmanaged(CacheKey, *const anyopaque) = .empty,
    states: std.AutoHashMapUnmanaged(u64, StateSlot) = .empty,
    input: Input = .{},
    next_key: ?u64 = null,
    /// 这一帧用过的元素 id → 重复的次数（见 `open`）。id 本来就是散列值，表里不再散列一遍
    used_ids: std.HashMapUnmanaged(u64, u32, IdContext, std.hash_map.default_max_load_percentage) = .empty,
    /// 滚动容器的偏移（按节点 id）：排版时按滚动范围夹紧，这一帧没出现的容器清掉
    scroll_offsets: std.AutoHashMapUnmanaged(u64, ScrollState) = .empty,
    /// 第几帧（清理过期的滚动偏移用）
    frame_index: u64 = 0,
    /// 上一次排版的节点缓存。命中项先拷入本帧工作区，排完后原位重填这张表。
    layout_memo: std.AutoHashMapUnmanaged(u64, LayoutMemo) = .empty,
    /// 上一帧整棵树的散列（排版树 + 节点先序）和最终布局（按节点下标，最后一个是看不见的根）：界面没变时整份复制，不排版
    last_tree_hash: u64 = 0,
    last_final: std.ArrayList(layout.types.Layout) = .empty,
    /// 颜色过渡的状态（按节点 id）；`motion.animating` 为真时宿主要接着出下一帧
    motion: @import("frame/motion.zig").Animator = .{},
    /// 组件要求最晚在这个时刻（`Input.time` 的时钟）再跑一帧；宿主等事件时不要睡过它。每帧清空
    wake_at: ?f64 = null,
    /// 滚动容器的浮层滚动条显隐（按节点 id，见 scrollbar.zig）
    scrollbars: std.AutoHashMapUnmanaged(u64, @import("scrollbar.zig").State) = .empty,
    /// 上一帧排版时的视口（响应式的组件按它决定显示什么，见 `viewportAtLeast`）
    media: Media = .{},
    /// 这一帧组件要放进剪贴板的文字（在帧 arena 里）：宿主画完这一帧后 `takeCopy` 取走，交给平台层的剪贴板。
    /// 组件库不直接碰平台层（无头测试里也能跑，测试看这里就知道复制了什么）
    copy_request: ?[]const u8 = null,
    /// 这一帧组件要用系统浏览器打开的地址（外部链接）：宿主 `takeOpenUrl` 取走交给平台层，同 copy_request
    open_url_request: ?[]const u8 = null,
    file_request: ?FileInput.Request = null,
    last_file_token: u64 = 0,
    /// 静态文字的选择（text.selectable 的叶子，同浏览器只有一处）：哪个节点、锚点和光标的字节偏移，按着拖动中。输入时按上一帧的文字位置算
    text_selection: TextSelection = .{},
    /// Ctrl+C 复制的选中文字（gpa）：输入在 beginFrame 之前算，beginFrame 把它换成这一帧的复制请求
    selection_copy: ?[]u8 = null,
    /// 这一帧组件要存的文件（内容在帧 arena 里）：宿主画完这一帧后 `saveRequests` 取走，同 copy_request
    save_requests: std.ArrayList(SaveRequest) = .empty,
    /// 写进调用方的持久状态。宿主在本帧结束前给出结果，再开始下一帧。
    copy_receipt: ?*?CopyResult = null,
    /// Esc 的接收者：上一帧先序里最后一个登记的（最里面、最上面的浮层）、这一帧正在登记的（见 `takeEscape`）
    escape_owner: u64 = 0,
    escape_next: u64 = 0,
    /// 指针锁定：这一帧有组件要（endFrame 之后宿主读，变了就调平台的 setPointerLock）；见 `requestPointerLock`
    pointer_lock: bool = false,
    pointer_lock_next: bool = false,
    /// 上一帧画出来的可编辑文字的字符边界（按节点 id）：绘制时记下，内存在 text_hit_arena 里，每次绘制重来
    text_hits: std.AutoHashMapUnmanaged(u64, TextHit) = .empty,
    text_hit_arena: ?std.heap.ArenaAllocator = null,
    /// 组件要把焦点移到哪（弹层打开时进去、关闭后回到触发器）：这一帧构建时记下，下一帧算输入时按这一帧的树生效
    focus_request: FocusRequest = .none,
    tab_exits: std.ArrayList(TabExit) = .empty,
    /// 系统或宿主请求减少动效时，组件的布局过渡直接到位。
    reduced_motion: bool = false,
    /// 上一帧每个节点的屏幕矩形（按 id，物理像素 x / y / w / h，已按滚动偏移平移）：本页目录这类要看上一帧位置的组件用（`lastRect`）
    last_rects: std.AutoHashMapUnmanaged(u64, [4]f32) = .empty,
    /// 记忆化的子树（按 memo 的 id）：节点、它们用的属性和文字拷在这里跨帧保留（见 `memoBegin`）
    memos: std.AutoHashMapUnmanaged(u64, Memo) = .empty,
    /// 正在记录的记忆化子树（一次只记一层：里面嵌套的 memo 照常执行，跟着外层一起记）
    recording: ?*Recording = null,
    memo_nest: u32 = 0,
    /// 上一帧的悬停、按下、焦点：离开子树的那一帧它也要重建（悬停样式、提示要收起）
    prev_ids: [3]u64 = .{ 0, 0, 0 },

    /// 视口按根的 rem 算的宽高和页面级尺寸表（同 CSS 媒体查询的 min-width: 64rem）。还没排过版时是无穷大：先按最宽的来
    pub const Media = struct {
        width_rem: f32 = std.math.inf(f32),
        height_rem: f32 = std.math.inf(f32),
        size_rem: std.enums.EnumArray(Size, f32) = .initFill(0),
        /// 物理像素 / 逻辑像素：`lastRect` 的物理像素换成 raw 里的逻辑像素用（下拉弹层与触发框同宽）
        scale: f32 = 1,
        /// 视口的宽高（物理像素）：弹层按剩余的空间限高
        viewport_px: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) },
    };

    /// 滚动容器的状态：偏移、最大偏移（上一次排版算的）、哪一帧还在
    pub const ScrollState = struct { offset: [2]f32 = .{ 0, 0 }, max: [2]f32 = .{ 0, 0 }, seen: u64 = 0 };

    /// 一个节点跨帧留下的排版结果
    pub const LayoutMemo = struct {
        /// 子树里影响排版的一切的散列
        hash: u64,
        cache: layout.Cache,
        unrounded: layout.types.Layout,
    };

    pub fn init(gpa: std.mem.Allocator) Core {
        return .{ .gpa = gpa, .frame_arena = .init(gpa), .retained_arena = .init(gpa) };
    }

    pub fn deinit(ui: *Core) void {
        ui.nodes.deinit(ui.gpa);
        ui.stack.deinit(ui.gpa);
        ui.provided.deinit(ui.gpa);
        ui.recipe_cache.deinit(ui.gpa);
        var it = ui.states.valueIterator();
        while (it.next()) |slot| slot.destroy(ui.gpa);
        ui.states.deinit(ui.gpa);
        ui.scroll_offsets.deinit(ui.gpa);
        ui.used_ids.deinit(ui.gpa);
        ui.layout_memo.deinit(ui.gpa);
        ui.last_final.deinit(ui.gpa);
        ui.motion.deinit(ui.gpa);
        ui.scrollbars.deinit(ui.gpa);
        ui.last_rects.deinit(ui.gpa);
        ui.save_requests.deinit(ui.gpa);
        if (ui.selection_copy) |t| ui.gpa.free(t);
        ui.clearMemos();
        ui.memos.deinit(ui.gpa);
        if (ui.text_hit_arena) |*a| a.deinit();
        ui.retained_arena.deinit();
        ui.frame_arena.deinit();
    }

    pub fn beginFrame(ui: *Core, input: Input) void {
        ui.finishCopy(error.ClipboardUnavailable);
        ui.prev_ids = .{ ui.input.hovered, ui.input.pressed, ui.input.focused };
        _ = ui.frame_arena.reset(.retain_capacity);
        ui.nodes.clearRetainingCapacity();
        ui.tab_exits = .empty;
        ui.provided.clearRetainingCapacity();
        ui.used_ids.clearRetainingCapacity();
        ui.input = input;
        ui.frame_index += 1;
        ui.wake_at = null;
        ui.copy_request = null;
        ui.open_url_request = null;
        ui.file_request = null;
        ui.save_requests.clearRetainingCapacity();
        if (ui.selection_copy) |t| {
            ui.copy_request = ui.arena().dupe(u8, t) catch null;
            ui.gpa.free(t);
            ui.selection_copy = null;
        }
    }

    /// 每次挂载分配一个接收标识；关闭后重开的同名组件不会接到旧对话框的结果。
    pub fn fileZone(ui: *Core, id: u64, directory: bool) FileInput.Zone {
        ui.unmemoizable();
        const z = ui.state(FileInput.Zone, id, .{});
        if (z.token == 0) {
            ui.last_file_token += 1;
            z.token = ui.last_file_token;
        }
        z.directory = directory;
        return z.*;
    }

    /// 把文字放进剪贴板（这一帧画完后由宿主执行）；文字当场复制到帧 arena
    pub fn copyText(ui: *Core, text: []const u8) void {
        ui.unmemoizable();
        ui.finishCopy(error.CopySuperseded);
        ui.copy_request = ui.arena().dupe(u8, text) catch null;
    }

    /// 结果穿过宿主和可热重载的界面 DLL，用固定枚举保存写入失败的原因。
    pub const CopyFailure = enum(u8) { unavailable, denied, invalid_utf8, out_of_memory, superseded };
    pub const CopyResult = union(enum) { copied, failed: CopyFailure };

    /// 需要结果的复制操作。receipt 必须活到下一帧开始。
    pub fn copyTextTracked(ui: *Core, text: []const u8, receipt: *?CopyResult) void {
        ui.copyText(text);
        receipt.* = null;
        ui.copy_receipt = receipt;
        if (ui.copy_request == null) ui.finishCopy(error.OutOfMemory);
    }

    /// 平台写完剪贴板后提交结果。下一帧仍没有结果时按未完成处理。
    pub fn finishCopy(ui: *Core, failure: ?anyerror) void {
        if (ui.copy_receipt) |slot| {
            slot.* = if (failure) |e| .{ .failed = switch (e) {
                error.InvalidUtf8 => .invalid_utf8,
                error.OutOfMemory => .out_of_memory,
                error.AccessDenied => .denied,
                error.CopySuperseded => .superseded,
                else => .unavailable,
            } } else .copied;
            ui.copy_receipt = null;
            ui.wakeAt(ui.input.time);
        }
    }

    /// 宿主用：取走这一帧要放进剪贴板的文字（下一帧开始前有效）
    pub fn takeCopy(ui: *Core) ?[]const u8 {
        defer ui.copy_request = null;
        return ui.copy_request;
    }

    /// 用系统浏览器打开地址（这一帧画完后由宿主执行；平台层只接受 http / https / mailto）；地址当场复制到帧 arena
    pub fn openUrl(ui: *Core, url: []const u8) void {
        ui.unmemoizable();
        ui.open_url_request = ui.arena().dupe(u8, url) catch null;
    }

    /// 请宿主弹“另存为”并写文件（这一帧画完后执行）；文字和字节当场复制到帧 arena。存没存成不回报（自己定的，同对面的导出）
    pub fn requestSave(ui: *Core, req: SaveRequest) void {
        ui.unmemoizable();
        const a = ui.arena();
        var r = req;
        r.stem = a.dupe(u8, req.stem) catch return;
        r.extension = a.dupe(u8, req.extension) catch return;
        if (req.content == .bytes) r.content = .{ .bytes = a.dupe(u8, req.content.bytes) catch return };
        ui.save_requests.append(ui.gpa, r) catch return;
    }

    /// 宿主用：这一帧要存的文件（下一帧开始前有效）
    pub fn saveRequests(ui: *const Core) []const SaveRequest {
        return ui.save_requests.items;
    }

    /// 宿主用：取走这一帧要打开的地址（下一帧开始前有效）
    pub fn takeOpenUrl(ui: *Core) ?[]const u8 {
        defer ui.open_url_request = null;
        return ui.open_url_request;
    }

    /// 这一帧要在 id 这棵子树里弹右键菜单时返回弹出的位置（物理像素）
    pub fn contextMenuIn(ui: *const Core, id: u64) ?[2]f32 {
        ui.unmemoizable();
        if (id == 0) return null;
        for (ui.input.context_path) |p| if (p == id) return ui.input.context_point;
        return null;
    }

    /// 节点 id 上一帧的屏幕矩形（x / y / w / h，物理像素）；上一帧没有它时是 null
    pub fn lastRect(ui: *const Core, id: u64) ?[4]f32 {
        ui.unmemoizable();
        return ui.last_rects.get(id);
    }

    /// 滚动容器 id 现在的偏移和最大偏移（物理像素）；还没排过版时是 null
    pub fn scrollState(ui: *const Core, id: u64) ?ScrollState {
        ui.unmemoizable();
        return ui.scroll_offsets.get(id);
    }

    /// 视口宽度不窄于页面级尺寸 size（page_lg、page_xl…）：响应式布局的断点（同 vue-tsx-pro 的 breakpoints）。
    /// 按上一帧的视口算；窗口改大小时宿主本来就要重画，改变在下一帧生效
    pub fn viewportAtLeast(ui: *const Core, size: Size) bool {
        ui.unmemoizable();
        return ui.media.width_rem >= ui.media.size_rem.get(size);
    }

    /// 屏幕 x（物理像素）落在节点 id 的可编辑文字的哪个字节偏移（最近的字素边界）；上一帧没画过它时是 null
    pub fn textIndexAt(ui: *const Core, id: u64, x: f32) ?u32 {
        return ui.textIndexAtPoint(id, x, null);
    }

    /// 同 textIndexAt，多行时先按 y 选行（指针在哪一行里，超出第一行 / 最后一行的算那一行），再按 x 选最近的边界
    pub fn textIndexAtPoint(ui: *const Core, id: u64, x: f32, y: ?f32) ?u32 {
        ui.unmemoizable();
        const h = ui.text_hits.get(id) orelse return null;
        if (h.offsets.len == 0) return null;
        const line_y: ?f32 = if (y) |py| nearestLine(h, py) else null;
        var best: ?usize = null;
        for (h.xs, 0..) |bx, i| {
            if (line_y) |ly| if (h.ys[i] != ly) continue;
            if (best == null or @abs(bx - x) < @abs(h.xs[best.?] - x)) best = i;
        }
        return h.offsets[best orelse return null];
    }

    /// 离 y 最近的一行的顶（y 落在行里就是那一行）
    fn nearestLine(h: TextHit, y: f32) f32 {
        var best = h.ys[0];
        for (h.ys) |ly| {
            const d = if (y < ly) ly - y else if (y > ly + h.line_h) y - ly - h.line_h else 0;
            const bd = if (y < best) best - y else if (y > best + h.line_h) y - best - h.line_h else 0;
            if (d < bd) best = ly;
        }
        return best;
    }

    /// 偏移 caret 在上一帧是第几个边界（折行处出现两次时取后一个：光标画在下一行首，同浏览器的默认）
    fn hitIndex(h: TextHit, caret: u32) ?usize {
        var found: ?usize = null;
        for (h.offsets, 0..) |o, i| if (o == caret) {
            found = i;
        };
        return found;
    }

    /// 光标在上一帧的位置：x、行顶 y、行高（滚到光标处用）
    pub fn caretRect(ui: *const Core, id: u64, caret: u32) ?[3]f32 {
        const h = ui.text_hits.get(id) orelse return null;
        const i = hitIndex(h, caret) orelse return null;
        return .{ h.xs[i], h.ys[i], h.line_h };
    }

    /// 多行文字里光标往上（dir < 0）、往下一行：那一行里 x 最近的边界；已经在第一行 / 最后一行时到文字的开头 / 末尾（同浏览器）。
    /// goal_x 给了就按它找（连续按 ↑↓ 时保持最初的列）；上一帧没画过时是 null
    pub fn textIndexVertical(ui: *const Core, id: u64, caret: u32, dir: i2, goal_x: ?f32) ?u32 {
        const h = ui.text_hits.get(id) orelse return null;
        const i = hitIndex(h, caret) orelse return null;
        const y = h.ys[i];
        var target: ?f32 = null;
        for (h.ys) |ly| {
            if (dir < 0 and ly < y and (target == null or ly > target.?)) target = ly;
            if (dir > 0 and ly > y and (target == null or ly < target.?)) target = ly;
        }
        const ty = target orelse return if (dir < 0) h.offsets[0] else h.offsets[h.offsets.len - 1];
        return ui.textIndexAtPoint(id, goal_x orelse h.xs[i], ty + h.line_h / 2);
    }

    /// 光标所在的一行的行首、行尾偏移（多行文字里 Home / End 用）
    pub fn textLineBounds(ui: *const Core, id: u64, caret: u32) ?[2]u32 {
        const h = ui.text_hits.get(id) orelse return null;
        const i = hitIndex(h, caret) orelse return null;
        var lo: u32 = std.math.maxInt(u32);
        var hi: u32 = 0;
        for (h.offsets, h.ys) |o, ly| if (ly == h.ys[i]) {
            lo = @min(lo, o);
            hi = @max(hi, o);
        };
        return .{ lo, hi };
    }

    /// 绘制开始时调：清掉上一次记下的字符边界，返回这次记录用的分配器
    pub fn beginTextHits(ui: *Core) std.mem.Allocator {
        if (ui.text_hit_arena == null) ui.text_hit_arena = .init(ui.gpa);
        _ = ui.text_hit_arena.?.reset(.retain_capacity);
        ui.text_hits = .empty;
        return ui.text_hit_arena.?.allocator();
    }

    pub const TabExit = struct { source_start: u32, source_end: u32, popup: u32, trigger: u32 };

    /// source 子树建完时登记：从里面按 Tab，关闭 popup，并从 trigger 所在的位置继续 Tab 顺序。
    pub fn tabLeavesPopup(ui: *Core, source: u32, popup: u32, trigger: u32) void {
        ui.unmemoizable();
        ui.tab_exits.append(ui.arena(), .{ .source_start = source, .source_end = @intCast(ui.nodes.items.len), .popup = popup, .trigger = trigger }) catch @panic("OOM");
    }

    pub const FocusRequest = union(enum) { none, node: u64, first_in: u64, last_in: u64, after: u64 };

    /// 下一帧把焦点交给 id 这棵子树后面第一个能 Tab 到的节点，没有就是前面最后一个（同 vue-tsx-pro focusAfterRemoval：
    /// 提示条、横幅关闭后它要被移除，焦点不丢到窗口上）。按的是这一帧的树：在它被移除前一帧请求
    pub fn focusAfter(ui: *Core, id: u64) void {
        ui.unmemoizable();
        ui.focus_request = .{ .after = id };
    }

    /// 下一帧把焦点移到 id 这棵子树里最后一个可聚焦的节点（菜单用 ↑ 打开时聚焦最后一项）
    pub fn focusLastIn(ui: *Core, id: u64) void {
        ui.unmemoizable();
        ui.focus_request = .{ .last_in = id };
    }

    /// 下一帧把焦点移到 id（不可聚焦就不动）；焦点环显不显示沿用现在的（键盘打开的显示、鼠标打开的不显示，同浏览器的 :focus-visible）
    pub fn requestFocus(ui: *Core, id: u64) void {
        ui.unmemoizable();
        ui.focus_request = .{ .node = id };
    }

    /// 下一帧把焦点移到 id 这棵子树里第一个可聚焦的节点；没有就是 id 自己（同 vue-tsx-pro 的 focusFirst）
    pub fn focusFirstIn(ui: *Core, id: u64) void {
        ui.unmemoizable();
        ui.focus_request = .{ .first_in = id };
    }

    /// 指针这一帧按在了 ids 这几棵子树外面（按在空白处也算）：点外面关闭弹层用。
    /// 按节点树算不按矩形：嵌套的弹层写在外层里面，点子弹层不会关掉外层（同原生 popover 的嵌套）
    pub fn pressedOutside(ui: *const Core, ids: []const u64) bool {
        ui.unmemoizable();
        if (!ui.input.press_started) return false;
        for (ui.input.press_path) |p| for (ids) |id| if (p == id) return false;
        return true;
    }

    /// 这一帧按在了比 layer 更高的层上（模态对话框开着时点顶层的通知：不算点在对话框外面，
    /// 同 vue-tsx-pro 把通知区域移进最上面的模态）
    pub fn pressedAbove(ui: *const Core, layer: Layer) bool {
        ui.unmemoizable();
        return ui.input.press_started and @backingInt(ui.input.press_layer) > @backingInt(layer);
    }

    /// 这一帧已经建了的节点（从后往前找：刚建的触发器很快就找到）：弹层给触发器标上展开状态用
    pub fn nodeById(ui: *Core, id: u64) ?*Node {
        ui.unmemoizable();
        var i = ui.nodes.items.len;
        while (i > 0) {
            i -= 1;
            if (ui.nodes.items[i].id == id) return &ui.nodes.items[i];
        }
        return null;
    }

    /// 打开着、按 Esc 关掉的东西（提示、菜单、对话框）每帧调一次：登记 id 想接 Esc，返回这一帧的 Esc 是不是给它的。
    /// 一次 Esc 只关一层：给上一帧先序里最后登记的（嵌套的浮层写在外层里面、提示写在触发器后面，都是后登记），
    /// 同 WAI-ARIA 里 Esc 关最上面的那个。宿主用 `escapeWanted` 决定没人要的 Esc 做什么
    /// 收到了就当它这帧关掉，不再登记：下一帧轮到外面一层
    pub fn takeEscape(ui: *Core, id: u64) bool {
        ui.unmemoizable();
        if (ui.input.escape and ui.escape_owner == id) return true;
        ui.escape_next = id;
        return false;
    }

    /// 这一帧按了这个快捷键没有（在哪里都算，输入框里也算；同对面 useHotkeys 的 inInputs）
    pub fn hotkey(ui: *const Core, h: Hotkey) bool {
        if (h.key == 0) return false;
        for (ui.input.hotkeys) |x| if (x.eql(h)) return true;
        return false;
    }

    /// 上一帧有没有组件要 Esc（没有时宿主可以自己用，比如演示程序退出）
    pub fn escapeWanted(ui: *const Core) bool {
        return ui.escape_owner != 0;
    }

    /// 要求最晚在 time 秒（`Input.time` 的时钟）再跑一帧：延迟显示的加载指示、定时消失的提示这类
    pub fn wakeAt(ui: *Core, time: f64) void {
        ui.unmemoizable();
        ui.wake_at = if (ui.wake_at) |w| @min(w, time) else time;
    }

    /// 这一帧该显示的光标（endFrame 之后问）：悬停的可交互节点的 cursor，按着时优先 cursor_pressed；
    /// 不可用的节点一律 not_allowed（同 vue-tsx-pro 给不可用控件的 `cursor: not-allowed`，组件不用各写一遍）。
    /// 没有悬停在可交互节点上时是 default
    pub fn cursor(ui: *const Core) Cursor {
        const id = ui.input.hovered;
        const nodes = ui.nodes.items;
        // 指针下是可选的静态文字（不在可交互的节点里）：文字光标（同浏览器的 cursor: auto）
        if (id == 0) {
            if (ui.input.hover_deep != 0) for (nodes) |*n| if (n.id == ui.input.hover_deep) {
                if (n.props.text.selectable == .on and n.text.len > 0) return .text;
                break;
            };
            return .default;
        }
        for (nodes) |*n| if (n.id == id) {
            const inp = n.props.input;
            if (isDisabled(n)) return .not_allowed;
            if (n.flags.pressed and inp.cursor_pressed != .unset) return inp.cursor_pressed;
            if (inp.cursor != .unset) return inp.cursor;
            // 自己没写：同 CSS 的 cursor 继承，用最近的写了的祖先（不越过浮层的根）
            var j = n.parent;
            while (j != no_parent and !isOverlayRootDiv(nodes[j].props)) : (j = nodes[j].parent) {
                if (nodes[j].props.input.cursor != .unset) return nodes[j].props.input.cursor;
            }
            return .default;
        };
        return .default;
    }

    /// 节点这一帧的交互状态（悬停、按下、焦点环）
    pub fn flagsFor(ui: *const Core, id: u64, p: *const Div) Flags {
        const focused = ui.input.focused == id and id != 0;
        return .{
            .hovered = ui.input.hovered == id and id != 0,
            .pressed = ui.input.pressed == id and id != 0,
            .focus_visible = focused and (ui.input.focus_visible or p.input.cursor == .text),
        };
    }

    /// CSS 的 :hover 冒泡：指针下最深的节点和它的祖先都算悬停（画悬停的样子；非交互的行、输入框外壳不用各自处理）。
    /// 到浮层的根为止：浮层同网页里传送出去的内容，悬停在浮层上不算悬停在触发器上。跟着父节点的（follow_parent）重新取父节点的。
    /// 建完整棵树后（endFrame）做：组件建节点时还不知道子树，Response.hovered 仍是只看自己的
    fn bubbleHover(ui: *Core) void {
        const deep = ui.input.hover_deep;
        if (deep == 0) return;
        const nodes = ui.nodes.items;
        const start = for (nodes, 0..) |n, k| {
            if (n.id == deep) break k;
        } else return;
        var j: u32 = @intCast(start);
        var top = j;
        while (true) {
            nodes[j].flags.hovered = true;
            top = j;
            if (nodes[j].parent == no_parent or isOverlayRootDiv(nodes[j].props)) break;
            j = nodes[j].parent;
        }
        // 跟着父节点的孩子（按钮的文字、开关的滑块）：先序里父节点在前，一遍就传到
        for (nodes[top..], top..) |*n, k| {
            if (k > top and n.depth <= nodes[top].depth) break;
            if (n.props.input.follow_parent == .on and n.parent != no_parent and nodes[n.parent].flags.hovered) n.flags.hovered = true;
        }
    }

    /// 这一帧要指针锁定（视口拖动转视角）：每帧要的时候都调，不调的那一帧宿主就解除。锁定时光标藏起来、不动，
    /// 移动在 Input.pointer_delta
    pub fn requestPointerLock(ui: *Core) void {
        ui.pointer_lock_next = true;
    }

    /// 按了快捷键的这一帧，焦点在这个节点或它的子树里（按上一帧的树，节点这一帧还没建也能问）：命令表的局部快捷键
    pub fn focusWithin(ui: *const Core, id: u64) bool {
        for (ui.input.focus_path) |p| if (p == id) return true;
        return false;
    }

    /// 指针在这个节点（这一帧已经建了的，按 id 找）或它的子树上：见 `El.hoverWithin`。刚关上的组件拿返回值的 id 问
    pub fn hoverWithin(ui: *const Core, id: u64) bool {
        if (ui.input.hover_deep == 0) return false;
        const nodes = ui.nodes.items;
        var k = nodes.len;
        while (k > 0) {
            k -= 1;
            if (nodes[k].id == id) return ui.hoverWithinAt(@intCast(k));
        }
        return false;
    }

    fn hoverWithinAt(ui: *const Core, index: u32) bool {
        const deep = ui.input.hover_deep;
        if (deep == 0) return false;
        const nodes = ui.nodes.items;
        const depth = nodes[index].depth;
        for (nodes[index..], index..) |n, k| {
            if (k > index and n.depth <= depth) break;
            if (n.id == deep) return true;
        }
        return false;
    }

    /// flagsFor 加上从父节点继承的 inert（自己写了 input.inert，或者父节点在 inert 的子树里）
    fn flagsWithin(ui: *const Core, id: u64, p: *const Div, parent: u32) Flags {
        var f = ui.flagsFor(id, p);
        f.inert = p.input.inert == .on or (parent != no_parent and ui.nodes.items[parent].flags.inert);
        return f;
    }

    /// 滚动容器现在的偏移（没滚过是 0）
    pub fn scrollOffset(ui: *const Core, id: u64) [2]f32 {
        ui.unmemoizable();
        return if (ui.scroll_offsets.get(id)) |s| s.offset else .{ 0, 0 };
    }

    /// 把一个容器某个方向的滚动偏移设成 value（物理像素；下一次排版时按滚动范围夹紧）
    pub fn scrollTo(ui: *Core, id: u64, axis: u1, value: f32) void {
        const gop = ui.scroll_offsets.getOrPut(ui.gpa, id) catch return;
        if (!gop.found_existing) gop.value_ptr.* = .{ .seen = ui.frame_index };
        gop.value_ptr.offset[axis] = value;
    }

    /// 滚动一个容器（物理像素；下一次排版时按滚动范围夹紧）
    pub fn scrollBy(ui: *Core, id: u64, dx: f32, dy: f32) void {
        const gop = ui.scroll_offsets.getOrPut(ui.gpa, id) catch return;
        if (!gop.found_existing) gop.value_ptr.* = .{ .seen = ui.frame_index };
        gop.value_ptr.offset[0] += dx;
        gop.value_ptr.offset[1] += dy;
    }

    pub fn endFrame(ui: *Core) void {
        if (ui.stack.items.len != 0) {
            const n = ui.nodes.items[ui.stack.items[ui.stack.items.len - 1]];
            std.debug.panic("元素没有关闭：{s}「{s}」（少了 defer .end()？）", .{ n.component, n.text });
        }
        if (ui.recording != null) std.debug.panic("memo 没有结束（少了 defer m.end()？）", .{});
        ui.escape_owner = ui.escape_next;
        ui.escape_next = 0;
        ui.pointer_lock = ui.pointer_lock_next;
        ui.pointer_lock_next = false;
        ui.bubbleHover();
        ui.sweepStates();
        ui.sweepMemos();
    }

    // ─── 记忆化子树 ───

    /// 记录中读了上一帧的排版 / 滚动 / 视口、要了定时重画、焦点、Esc、剪贴板：这棵子树的输出不只由依赖决定，这次不存
    fn unmemoizable(ui: *const Core) void {
        if (ui.recording) |r| r.volatile_ = true;
    }

    /// 记忆化子树的开头：上一帧这里用同样的 key 建过、子树里没有交互（这一帧和上一帧的悬停、按下、点击、焦点都不在里面）、
    /// 也没有读过上一帧的排版和要定时重画时，把上一帧的节点搬过来、返回 true（调用方跳过这段界面代码）；否则开始记录、
    /// 返回 false（调用方照常建，建完 `memoEnd`）。key 是子树用到的全部外部数据的散列，调用方负责算全
    pub fn memoBegin(ui: *Core, deps: u64) bool {
        if (ui.recording != null) {
            ui.memo_nest += 1;
            return false;
        }
        const id = std.hash.Wyhash.hash(ui.currentId() ^ 0x3E3_0000 ^ deps, std.mem.asBytes(&ui.childCount()));
        if (ui.memos.getPtr(id)) |m| if (m.key == deps and m.seen + 1 == ui.frame_index and !ui.memoTouched(m)) {
            ui.pasteMemo(m);
            m.seen = ui.frame_index;
            return true;
        };
        const r = ui.arena().create(Recording) catch return false;
        r.* = .{ .id = id, .key = deps, .start = @intCast(ui.nodes.items.len), .depth = @intCast(ui.stack.items.len) };
        ui.recording = r;
        return false;
    }

    /// 记忆化子树的结尾：记下这一帧建的节点（不能存的丢掉旧记录）
    pub fn memoEnd(ui: *Core) void {
        if (ui.memo_nest > 0) {
            ui.memo_nest -= 1;
            return;
        }
        const r = ui.recording orelse return;
        ui.recording = null;
        if (ui.stack.items.len != r.depth) std.debug.panic("memo 里有元素没关（少了 defer .end()？）", .{});
        if (ui.memos.fetchRemove(r.id)) |kv| {
            var old = kv.value;
            old.destroy(ui.gpa);
        }
        if (r.volatile_) return;
        const m = ui.snapshot(r) catch return;
        ui.memos.put(ui.gpa, r.id, m) catch {
            var mm = m;
            mm.destroy(ui.gpa);
        };
    }

    /// 输入碰到了这棵子树：这一帧和上一帧的悬停、按下、焦点，这一帧的点击、闪光（Enter 激活）在里面；
    /// 右键菜单、读屏设值、Esc 这类少见的输入一律算碰到
    fn memoTouched(ui: *const Core, m: *const Memo) bool {
        const in = &ui.input;
        if (in.context_path.len > 0 or in.assign.target != 0 or in.range_assign.target != 0 or in.escape) return true;
        const ids = [_]u64{ in.hovered, in.pressed, in.clicked, in.focused, in.flash, ui.prev_ids[0], ui.prev_ids[1], ui.prev_ids[2] };
        for (m.nodes) |n| for (ids) |id| if (id != 0 and n.id == id) return true;
        return false;
    }

    /// 把记录搬进这一帧：父节点和深度换算到当前位置、交互状态按这一帧的输入重算、子树里的组件状态算“取过”
    fn pasteMemo(ui: *Core, m: *const Memo) void {
        const base: u32 = @intCast(ui.nodes.items.len);
        const parent_now = ui.currentIndex();
        const depth_now: u16 = @intCast(ui.stack.items.len);
        ui.nodes.ensureUnusedCapacity(ui.gpa, m.nodes.len) catch @panic("OOM");
        for (m.nodes) |src| {
            var n = src;
            n.parent = if (src.parent == memo_outside) parent_now else base + src.parent;
            n.depth = depth_now + src.depth;
            n.flags = ui.flagsWithin(n.id, n.props, n.parent);
            if (src.parent == memo_outside) ui.used_ids.put(ui.gpa, n.id, 0) catch {};
            ui.nodes.appendAssumeCapacity(n);
        }
        for (m.states) |k| if (ui.states.getPtr(k)) |s| {
            s.seen = ui.frame_index;
        };
    }

    /// 拷一份记录：节点（父节点和深度换成相对的）、它们用的属性（同一个指针只拷一次）、节点文字和属性里的读屏文字
    fn snapshot(ui: *Core, r: *const Recording) !Memo {
        const gpa = ui.gpa;
        const src = ui.nodes.items[r.start..];
        const a = ui.arena();
        // 属性指针 → 拷贝里的下标
        var div_of: std.AutoHashMapUnmanaged(usize, u32) = .empty;
        var divs: std.ArrayList(Div) = .empty;
        var text_len: usize = 0;
        for (src) |n| {
            text_len += n.text.len;
            const gop = try div_of.getOrPut(a, @intFromPtr(n.props));
            if (!gop.found_existing) {
                gop.value_ptr.* = @intCast(divs.items.len);
                try divs.append(a, n.props.*);
                const ay = n.props.a11y;
                inline for (.{ ay.label, ay.description, ay.value_text }) |s| if (s) |v| {
                    text_len += v.len;
                };
            }
        }
        const nodes = try gpa.alloc(Node, src.len);
        errdefer gpa.free(nodes);
        const owned_divs = try gpa.alloc(Div, divs.items.len);
        errdefer gpa.free(owned_divs);
        const text = try gpa.alloc(u8, text_len);
        errdefer gpa.free(text);
        var at: usize = 0;
        const take = struct {
            fn f(buf: []u8, pos: *usize, s: []const u8) []const u8 {
                @memcpy(buf[pos.*..][0..s.len], s);
                defer pos.* += s.len;
                return buf[pos.*..][0..s.len];
            }
        }.f;
        for (divs.items, owned_divs) |d, *o| {
            o.* = d;
            if (d.a11y.label) |v| o.a11y.label = take(text, &at, v);
            if (d.a11y.description) |v| o.a11y.description = take(text, &at, v);
            if (d.a11y.value_text) |v| o.a11y.value_text = take(text, &at, v);
        }
        for (src, nodes) |n, *o| {
            o.* = n;
            o.parent = if (n.parent < r.start or n.parent == no_parent) memo_outside else n.parent - r.start;
            o.depth = n.depth - @as(u16, @intCast(r.depth));
            o.text = take(text, &at, n.text);
            o.props = &owned_divs[div_of.get(@intFromPtr(n.props)).?];
        }
        const states = try gpa.dupe(u64, r.states.items);
        return .{ .key = r.key, .seen = ui.frame_index, .nodes = nodes, .divs = owned_divs, .text = text, .states = states };
    }

    /// 这一帧没用到的记录释放掉
    fn sweepMemos(ui: *Core) void {
        var stale: std.ArrayList(u64) = .empty;
        var it = ui.memos.iterator();
        while (it.next()) |e| if (e.value_ptr.seen != ui.frame_index) stale.append(ui.arena(), e.key_ptr.*) catch return;
        for (stale.items) |k| if (ui.memos.fetchRemove(k)) |kv| {
            var m = kv.value;
            m.destroy(ui.gpa);
        };
    }

    /// 丢掉全部记忆化的子树（换主题、热重载时：记录里的属性按旧主题合成、组件名是旧插件里的常量）
    pub fn clearMemos(ui: *Core) void {
        var it = ui.memos.valueIterator();
        while (it.next()) |m| m.destroy(ui.gpa);
        ui.memos.clearRetainingCapacity();
    }

    /// 这一帧没被取过的状态（组件没再建：换了页、关了面板、收起的内容）释放掉，同 Vue / React 卸载组件时丢状态。
    /// 不然状态表只增不减，编辑器开得越久内存越多
    fn sweepStates(ui: *Core) void {
        var stale: std.ArrayList(u64) = .empty;
        var it = ui.states.iterator();
        while (it.next()) |e| if (e.value_ptr.seen != ui.frame_index) stale.append(ui.arena(), e.key_ptr.*) catch return;
        for (stale.items) |k| if (ui.states.fetchRemove(k)) |kv| kv.value.destroy(ui.gpa);
    }

    pub fn arena(ui: *Core) std.mem.Allocator {
        return ui.frame_arena.allocator();
    }

    pub fn fmt(ui: *Core, comptime f: []const u8, args: anytype) []const u8 {
        return ui.arena().print(f, args) catch "…";
    }

    pub fn key(ui: *Core, k: anytype) *Core {
        // 字面量（comptime_int）按 u64 算
        const v = if (@TypeOf(k) == comptime_int) @as(u64, k) else k;
        const text_key = comptime switch (@typeInfo(@TypeOf(v))) {
            .pointer => |p| switch (p.size) {
                .slice => p.child == u8,
                .one => switch (@typeInfo(p.child)) {
                    .array => |a| a.child == u8,
                    else => false,
                },
                else => false,
            },
            else => false,
        };
        // 文字的地址可以逐帧变化。需要按对象地址区分时传指针本身（例如 slice.ptr）。
        ui.next_key = std.hash.Wyhash.hash(0x9e37, if (text_key) v else std.mem.asBytes(&v));
        return ui;
    }

    /// 现在开着的节点已经有几个孩子（组件判断自己是不是第一个：同 CSS 的 :first-child）
    pub fn childCount(ui: *const Core) usize {
        const parent = ui.currentIndex();
        var n: usize = 0;
        const start = if (parent == no_parent) 0 else parent + 1;
        for (ui.nodes.items[start..]) |node| {
            if (node.parent == parent) n += 1;
        }
        return n;
    }

    /// 当前作用域里一个稳定的 id：组件在建节点之前就要读自己的状态时用（状态决定建什么）。
    /// 同一个父节点下 salt 不同就不同；调用方先 `key` 过时用 key
    pub fn scopeId(ui: *Core, salt: u64) u64 {
        const k = ui.next_key orelse salt;
        return std.hash.Wyhash.hash(ui.currentId() ^ 0x5c09e, std.mem.asBytes(&k));
    }

    fn currentId(ui: *Core) u64 {
        return if (ui.stack.items.len > 0) ui.nodes.items[ui.stack.items[ui.stack.items.len - 1]].id else 0;
    }

    fn currentIndex(ui: *const Core) u32 {
        return if (ui.stack.items.len > 0) ui.stack.items[ui.stack.items.len - 1] else no_parent;
    }

    // ─── 热重载 ───

    /// 插件（热重载的界面代码）要卸掉了：清掉可能指着插件代码和常量的东西——配方缓存（键是配方的地址、值里有配方写的字符串；
    /// 连同它的 arena 整块释放）、状态里的 deinit 指针（插件里的函数）、上一帧的节点（文字和组件名是插件里的常量）。
    /// 状态本身都留着（标识按类型名和布局算，新插件接着用：树的展开、输入框的文字换库后还在）；下一帧取到时 deinit
    /// 换成新插件里的。布局变了的旧状态没人再取，下一帧末尾释放自己的内存（它自己持有的分配没法再 deinit，只在开发时发生）
    pub fn forgetPluginData(ui: *Core) void {
        ui.recipe_cache.clearRetainingCapacity();
        _ = ui.retained_arena.reset(.free_all);
        var it = ui.states.valueIterator();
        while (it.next()) |slot| slot.deinit = null;
        ui.clearMemos();
        ui.nodes.clearRetainingCapacity();
        ui.tab_exits = .empty;
        ui.provided.clearRetainingCapacity();
    }

    // ─── 按 id 保存的状态 ───

    /// 按 id 存的状态（第一次取时是 init_value）。要每帧都取：这一帧没取的状态在帧末释放（有 deinit 的先调它）。
    /// 要跨过不显示的帧留住的数据放在应用自己的状态里
    pub fn state(ui: *Core, comptime T: type, id: u64, init_value: T) *T {
        const gop = ui.states.getOrPut(ui.gpa, id ^ typeId(T)) catch @panic("OOM");
        if (!gop.found_existing) {
            const p = ui.gpa.create(T) catch @panic("OOM");
            p.* = init_value;
            gop.value_ptr.* = .{ .ptr = p, .size = @sizeOf(T), .alignment = .of(T), .deinit = null, .seen = 0 };
        }
        const has_deinit = switch (@typeInfo(T)) {
            .@"struct", .@"union", .@"enum" => @hasDecl(T, "deinit"),
            else => false,
        };
        // deinit 每次都重新记：热重载后指向新插件里的函数
        if (has_deinit) gop.value_ptr.deinit = &struct {
            fn f(ptr: *anyopaque, gpa: std.mem.Allocator) void {
                @as(*T, @ptrCast(@alignCast(ptr))).deinit(gpa); // 安全：这个函数只和上面创建的 *T 配对存
            }
        }.f;
        gop.value_ptr.seen = ui.frame_index;
        if (ui.recording) |r| r.states.append(ui.arena(), id ^ typeId(T)) catch {};
        return @ptrCast(@alignCast(gop.value_ptr.ptr)); // 安全：键里混了 typeId(T)，同一个键存的只有 *T
    }

    /// 读取本帧已有的带类型状态。无障碍树只在数值控件上查询，因此其他节点无需为数值范围增加存储。
    pub fn currentState(ui: *const Core, comptime T: type, id: u64) ?*const T {
        const slot = ui.states.get(id ^ typeId(T)) orelse return null;
        if (slot.seen != ui.frame_index) return null;
        return @ptrCast(@alignCast(slot.ptr)); // 安全：键与 state() 的类型和节点标识一致。
    }

    // ─── 上下文和 provider ───

    /// 在当前打开的元素上提供一个 T（元素关闭时撤掉）；值复制进帧 arena
    pub fn provide(ui: *Core, comptime T: type, value: T) void {
        ui.pushProvided(T, value, ui.currentIndex());
    }

    /// 不挂在元素上的提供（provider 补丁）：由 `ProviderScope.end` 撤掉
    pub fn providePatch(ui: *Core, comptime T: type, value: T) void {
        ui.pushProvided(T, value, no_owner);
    }

    /// provider 作用域的起点（先取起点、再 `providePatch`）
    pub fn providerScope(ui: *Core) ProviderScope {
        return .{ .core = ui, .mark = ui.provided.items.len };
    }

    fn pushProvided(ui: *Core, comptime T: type, value: T, owner: u32) void {
        const p = ui.arena().create(T) catch @panic("OOM");
        p.* = value;
        ui.provided.append(ui.gpa, .{ .type_id = typeId(T), .ptr = p, .owner = owner }) catch @panic("OOM");
    }

    /// 取最近一层提供的 T
    pub fn inject(ui: *Core, comptime T: type) ?*const T {
        var i = ui.provided.items.len;
        while (i > 0) {
            i -= 1;
            const e = ui.provided.items[i];
            if (e.type_id == typeId(T)) return @ptrCast(@alignCast(e.ptr)); // 安全：type_id 是 T 的才指向 T
        }
        return null;
    }

    /// 组件参数的前三层：主题（组件库给；主题里没定制时传 null）→ provider（外到内）→ 调用方写的
    pub fn resolveWith(ui: *Core, comptime C: type, theme_layer: ?*const C.Props, explicit: C.Props) C.Props {
        var merged: C.Props = undefined;
        return ui.resolveWithRef(C, theme_layer, &explicit, &merged).*;
    }

    /// 无匹配的覆盖时直接借用 explicit；有覆盖时合并进调用方的 scratch。
    pub fn resolveWithRef(ui: *Core, comptime C: type, theme_layer: ?*const C.Props, explicit: *const C.Props, scratch: *C.Props) *const C.Props {
        if (theme_layer == null and ui.provided.items.len == 0) return explicit;
        const id = typeId(C.Props);
        var parts: ?*const PartsOf(C) = null;
        var owned: ?*PartsOf(C) = null;
        var has_base = false;
        if (theme_layer) |base| {
            scratch.* = base.*;
            parts = base.parts;
            has_base = true;
        }
        for (ui.provided.items) |entry| {
            if (entry.type_id != id) continue;
            const layer: *const C.Props = @ptrCast(@alignCast(entry.ptr));
            if (has_base) {
                props.apply(scratch, layer.*);
                mergeParts(C, ui, &parts, &owned, layer.parts);
            } else {
                scratch.* = layer.*;
                parts = layer.parts;
                has_base = true;
            }
        }
        if (!has_base) return explicit;
        props.apply(scratch, explicit.*);
        mergeParts(C, ui, &parts, &owned, explicit.parts);
        scratch.parts = parts;
        return scratch;
    }

    // ─── 配方缓存 ───

    pub fn recipeParts(ui: *Core, comptime R: type, comptime r: *const R, sel: R.Selection) *const std.enums.EnumArray(R.Part, Div) {
        const k: CacheKey = .{ .recipe = @intFromPtr(r), .selection = R.key(sel) };
        if (ui.recipe_cache.get(k)) |p| return @ptrCast(@alignCast(p)); // 安全：键含配方的地址（配方决定 R），存的就是下面建的 EnumArray
        const out = ui.retained_arena.allocator().create(std.enums.EnumArray(R.Part, Div)) catch @panic("OOM");
        out.* = r.compose(sel);
        ui.recipe_cache.put(ui.gpa, k, out) catch @panic("OOM");
        return out;
    }

    // ─── 元素 ───

    /// 打开组件 C 的根元素。`m` 是合并好的组件参数，`parts` 是配方结果
    pub fn open(ui: *Core, comptime C: type, label: []const u8, m: *const C.Props, parts: *const std.enums.EnumArray(C.Part, Div)) El(C) {
        const salt = ui.next_key orelse std.hash.Wyhash.hash(0, label);
        ui.next_key = null;
        var id = std.hash.Wyhash.hash(ui.currentId() ^ salt, C.Part.component);
        // 同一个父节点下同组件、同标签（或同 key）的兄弟会得到同一个 id：按这一帧里出现的次序混进序号（次序不变 id 就不变；
        // 会增删、换序的列表要用 key）。不然状态、焦点、滚动、动画、排版缓存、读屏都会把两个元素当成一个
        const gop = ui.used_ids.getOrPut(ui.gpa, id) catch @panic("OOM");
        if (gop.found_existing) {
            gop.value_ptr.* += 1;
            id = std.hash.Wyhash.hash(id, std.mem.asBytes(gop.value_ptr));
        } else gop.value_ptr.* = 0;
        const index: u32 = @intCast(ui.nodes.items.len);
        // 根：配方的根 ← 参数里透传给根的分组
        const root: *const Div = if (props.isEmptyLike(Div, m.*)) parts.getPtrConst(.root) else blk: {
            const p = ui.arena().create(Div) catch @panic("OOM");
            p.* = parts.get(.root);
            props.apply(p, m.*);
            break :blk p;
        };
        // 部件的覆盖：可能指向调用方语句里的临时字面量，容器把作用域交还给调用方后还要用，所以复制进帧 arena（只在写了时）
        const over: ?*const PartsOf(C) = if (m.parts) |p| blk: {
            const c = ui.arena().create(PartsOf(C)) catch @panic("OOM");
            c.* = p.*;
            break :blk c;
        } else null;
        const parent = ui.currentIndex();
        const flags = ui.flagsWithin(id, root, parent);
        const destination = ui.nodes.addOne(ui.gpa) catch @panic("OOM");
        destination.* = .{
            .id = id,
            .parent = parent,
            .depth = @intCast(ui.stack.items.len),
            .component = C.Part.component,
            .part = "root",
            .text = label,
            .props = root,
            .flags = flags,
        };
        ui.stack.append(ui.gpa, index) catch @panic("OOM");
        return .{ .core = ui, .index = index, .parts = parts, .over = over };
    }
};

fn PartsOf(comptime C: type) type {
    return @typeInfo(@typeInfo(@FieldType(C.Props, "parts")).optional.child).pointer.child;
}

fn mergeParts(comptime C: type, ui: *Core, parts: *?*const PartsOf(C), owned: *?*PartsOf(C), next: ?*const PartsOf(C)) void {
    const p = next orelse return;
    if (parts.* == null) {
        parts.* = p;
        return;
    }
    if (owned.* == null) {
        const o = ui.arena().create(PartsOf(C)) catch @panic("OOM");
        o.* = parts.*.?.*;
        owned.* = o;
        parts.* = o;
    }
    props.apply(owned.*.?, p.*);
}

pub const ProviderScope = struct {
    core: *Core,
    mark: usize,
    pub fn end(s: ProviderScope) void {
        s.core.provided.shrinkRetainingCapacity(s.mark);
    }
};

const CacheKey = struct { recipe: usize, selection: u64 };
const Provided = struct { type_id: usize, ptr: *const anyopaque, owner: u32 };
/// 记录里父节点在子树外面（搬进来时是当前打开的元素）
const memo_outside = std.math.maxInt(u32) - 2;

/// 记忆化子树的一份记录（gpa 分配）：节点的父节点和深度是相对子树的，属性和文字指向这里的拷贝
const Memo = struct {
    key: u64,
    /// 最近一次建或搬的帧
    seen: u64,
    nodes: []Node,
    divs: []Div,
    text: []u8,
    /// 子树里的组件状态（搬的时候算取过，不被淘汰）
    states: []u64,

    fn destroy(m: *Memo, gpa: std.mem.Allocator) void {
        gpa.free(m.nodes);
        gpa.free(m.divs);
        gpa.free(m.text);
        gpa.free(m.states);
    }
};

/// 正在记录的子树（帧 arena 里）
const Recording = struct {
    id: u64,
    key: u64,
    start: u32,
    depth: u16,
    volatile_: bool = false,
    states: std.ArrayList(u64) = .empty,
};

/// 一份状态：单独从 gpa 分配（释放时不用插件里的代码：大小和对齐记在这里）；seen 是最近一次被取的帧
const StateSlot = struct {
    ptr: *anyopaque,
    size: usize,
    alignment: std.mem.Alignment,
    deinit: ?*const fn (*anyopaque, std.mem.Allocator) void,
    seen: u64,

    fn destroy(s: StateSlot, gpa: std.mem.Allocator) void {
        if (s.deinit) |f| f(s.ptr, gpa);
        if (s.size > 0) gpa.rawFree(@as([*]u8, @ptrCast(s.ptr))[0..s.size], s.alignment, @returnAddress());
    }
};

/// 类型的标识：类型名 + 形状散列（不用静态变量的地址：热重载的插件和宿主、新旧两版插件里同一个类型得到同一个标识，
/// 状态接得上；布局变了标识就变，不会拿新类型去读旧布局的状态）
fn typeId(comptime T: type) usize {
    return comptime std.hash.Wyhash.hash(core_lib.shapeHash(T), core_lib.stableName(T));
}

/// 组件元素句柄：部件名写错在编译期报错
pub fn El(comptime C: type) type {
    const P = C.Part;
    return struct {
        core: *Core,
        index: u32,
        parts: *const std.enums.EnumArray(P, Div),
        over: ?*const PartsOf(C),

        const Self = @This();

        pub fn node(el: Self) *Node {
            return &el.core.nodes.items[el.index];
        }

        pub fn id(el: Self) u64 {
            return el.node().id;
        }

        /// 部件 p 的最终属性：配方 ← 组件按状态加的 `extra` ← 调用方（含主题、provider）对这个部件的覆盖
        fn partProps(el: Self, comptime p: P, extra: ?*const props.KitDiv) *const Div {
            const base = el.parts.getPtrConst(p);
            const over = if (el.over) |o| @field(o.*, @tagName(p)) else null;
            const has_over = if (el.over != null) !props.isEmpty(over.?) else false;
            if (extra == null and !has_over) return base;
            const out = el.core.arena().create(Div) catch @panic("OOM");
            out.* = base.*;
            if (extra) |e| props.apply(out, e.*);
            if (has_over) props.apply(out, over.?);
            return out;
        }

        pub fn leaf(el: Self, comptime p: P, text: []const u8) void {
            _ = el.leafId(p, text, null);
        }

        pub fn leafWith(el: Self, comptime p: P, text: []const u8, extra: ?*const props.KitDiv) void {
            _ = el.leafId(p, text, extra);
        }

        pub fn leafId(el: Self, comptime p: P, text: []const u8, extra: ?*const props.KitDiv) u64 {
            return el.addLeaf(p, text, null, extra);
        }

        /// 矢量图标的叶子（部件的 layout 给尺寸，颜色跟文字色）
        pub fn vectorLeaf(el: Self, comptime p: P, v: *const gfx2d.Vector, extra: ?*const props.KitDiv) void {
            _ = el.addLeaf(p, "", v, extra);
        }

        /// 同 vectorLeaf，返回叶子的 id（组件下一帧要知道按在了它上面：拖柄）
        pub fn vectorLeafId(el: Self, comptime p: P, v: *const gfx2d.Vector, extra: ?*const props.KitDiv) u64 {
            return el.addLeaf(p, "", v, extra);
        }

        /// 路径的叶子（部件的 layout 给尺寸，路径画在内容盒里）：shape 要活到这一帧画完（放在帧 arena 里）
        pub fn shapeLeaf(el: Self, comptime p: P, shape: *const Shape, extra: ?*const props.KitDiv) u64 {
            const id_ = el.addLeaf(p, "", null, extra);
            el.core.nodes.items[el.core.nodes.items.len - 1].shape = shape;
            return id_;
        }

        /// 位图的叶子（部件的 layout 给尺寸，位图等比铺满、裁掉多的）
        pub fn bitmapLeaf(el: Self, comptime p: P, b: *const gfx2d.Bitmap, extra: ?*const props.KitDiv) void {
            el.bitmapLeafFit(p, b, .cover, extra);
        }

        /// 同一张位图可按不同方式放进各自的框，共用宿主的贴图缓存。
        pub fn bitmapLeafFit(el: Self, comptime p: P, b: *const gfx2d.Bitmap, fit: gfx2d.ImageFit, extra: ?*const props.KitDiv) void {
            _ = el.addLeaf(p, "", null, extra);
            const bitmap_node = &el.core.nodes.items[el.core.nodes.items.len - 1];
            bitmap_node.bitmap = b;
            bitmap_node.bitmap_fit = fit;
        }

        fn addLeaf(el: Self, comptime p: P, text: []const u8, v: ?*const gfx2d.Vector, extra: ?*const props.KitDiv) u64 {
            const ui = el.core;
            const id_ = el.childId(p);
            const props_ = el.partProps(p, extra);
            const depth = el.node().depth + 1;
            const flags = if (props_.input.follow_parent == .on) el.node().flags else ui.flagsWithin(id_, props_, el.index);
            const destination = ui.nodes.addOne(ui.gpa) catch @panic("OOM");
            destination.* = .{
                .id = id_,
                .parent = el.index,
                .depth = depth,
                .component = P.component,
                .part = @tagName(p),
                .text = text,
                .vector = v,
                .props = props_,
                .flags = flags,
            };
            return id_;
        }

        /// 部件本身是另一个组件（`C.sub`）时，它的参数：组件代码给的默认 ← 配方里这个部件的 Div ← 调用方对这个部件的覆盖。
        /// 拿去调那个组件，它再叠自己的主题、provider 和配方
        pub fn sub(el: Self, comptime p: P, opinion: @FieldType(PartsOf(C), @tagName(p))) @FieldType(PartsOf(C), @tagName(p)) {
            var s = opinion;
            props.apply(&s, el.parts.get(p));
            if (el.over) |o| props.apply(&s, @field(o.*, @tagName(p)));
            return s;
        }

        /// 组件内部的子容器（行、面板……）
        pub fn child(el: Self, comptime p: P, text: []const u8) Self {
            return el.childWith(p, text, null);
        }

        /// 同 child，组件按状态给这个容器加一层 extra（叠在配方之上、调用方的覆盖之下）
        pub fn childWith(el: Self, comptime p: P, text: []const u8, extra: ?*const props.KitDiv) Self {
            const ui = el.core;
            const id_ = el.childId(p);
            const props_ = el.partProps(p, extra);
            const index: u32 = @intCast(ui.nodes.items.len);
            const parent = ui.currentIndex();
            const flags = if (props_.input.follow_parent == .on and parent != no_parent) ui.nodes.items[parent].flags else ui.flagsWithin(id_, props_, parent);
            const destination = ui.nodes.addOne(ui.gpa) catch @panic("OOM");
            destination.* = .{
                .id = id_,
                .parent = parent,
                .depth = @intCast(ui.stack.items.len),
                .component = P.component,
                .part = @tagName(p),
                .text = text,
                .props = props_,
                .flags = flags,
            };
            ui.stack.append(ui.gpa, index) catch @panic("OOM");
            return .{ .core = ui, .index = index, .parts = el.parts, .over = el.over };
        }

        fn childId(el: Self, comptime p: P) u64 {
            const ui = el.core;
            const salt = ui.next_key orelse (ui.nodes.items.len - el.index);
            ui.next_key = null;
            return std.hash.Wyhash.hash(el.id() ^ salt, @tagName(p));
        }

        /// 组件按状态改根的属性（叠在已合并的根上：配方 ← 透传 ← 这里），组件自己管的属性（角色、读屏名称……）用它写。
        /// extra 当场复制，可以指向局部变量
        pub fn patchRoot(el: Self, extra: *const props.KitDiv) void {
            const n = el.node();
            const p = el.core.arena().create(Div) catch @panic("OOM");
            p.* = n.props.*;
            props.apply(p, extra.*);
            n.props = p;
            // 交互状态按新属性重算，组件设的（不可用、选中、打开）保留
            const keep = n.flags;
            n.flags = el.core.flagsFor(n.id, p);
            n.flags.disabled = keep.disabled;
            n.flags.inert = keep.inert or p.input.inert == .on;
            n.flags.selected = keep.selected;
            n.flags.open = keep.open;
        }

        /// 浮层的根贴着 target 这个节点定位（它要先建：先序在前）；不调就贴着逻辑上的父节点
        pub fn anchorTo(el: Self, target: u64) void {
            el.node().anchor = target;
        }

        /// 浮层的根贴着屏幕上的一个点放（物理像素：右键菜单从指针处弹出）
        pub fn anchorAt(el: Self, point: [2]f32) void {
            el.node().anchor_point = point;
        }

        /// 节点 id 在这个元素的子树里（含自己；这一帧已经建了的部分，关闭前调）：焦点在不在浮层里
        pub fn contains(el: Self, target: u64) bool {
            const nodes = el.core.nodes.items;
            const depth = nodes[el.index].depth;
            if (nodes[el.index].id == target) return true;
            for (nodes[el.index + 1 ..]) |n| {
                if (n.depth <= depth) break;
                if (n.id == target) return true;
            }
            return false;
        }

        /// 子树里有节点悬停 / 有焦点时，自己也算悬停 / 显示焦点环（同 CSS 的 :hover 冒泡和 :focus-within：输入框的外壳跟着里面的输入区）。
        /// 建完子树、关闭之前调
        pub fn reflectChildren(el: Self) void {
            const in = el.core.input;
            var n = el.node();
            if (in.hovered != 0 and el.contains(in.hovered)) n.flags.hovered = true;
            if (in.focused != 0 and el.contains(in.focused)) n.flags.focus_visible = true;
        }

        pub fn setDisabled(el: Self, disabled: bool) void {
            el.node().flags.disabled = disabled;
        }

        pub fn setFlags(el: Self, f: Flags) void {
            var n = el.node();
            n.flags.selected = f.selected;
            n.flags.open = f.open;
        }

        /// 指针在这个节点或它的子树上（同 CSS 的 :hover，上一帧的命中），不要求节点可交互：给不可交互的标记做悬停提示
        /// （同网页的 title），又不抢走外层可点的行的点击。子节点都建完后问（close 前后都行）
        pub fn hoverWithin(el: Self) bool {
            return el.core.hoverWithinAt(el.index);
        }

        pub fn response(el: Self) Response {
            const n = el.node();
            const live = !isDisabled(n);
            return .{ .id = n.id, .hovered = live and n.flags.hovered, .clicked = live and el.core.input.clicked == n.id, .over = n.flags.hovered, .focus_visible = n.flags.focus_visible, .pressed = n.flags.pressed };
        }

        pub fn close(el: Self) void {
            const ui = el.core;
            while (ui.provided.items.len > 0 and ui.provided.items[ui.provided.items.len - 1].owner == el.index) _ = ui.provided.pop();
            const top = ui.stack.pop() orelse unreachable;
            std.debug.assert(top == el.index);
        }

        pub fn scope(el: Self) Scope(C) {
            return .{ .el = el };
        }
    };
}

pub fn Scope(comptime C: type) type {
    return struct {
        el: El(C),
        pub fn end(s: @This()) void {
            if (@hasDecl(C, "finishScope")) C.finishScope(s.el);
            s.el.close();
        }
    };
}
