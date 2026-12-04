//! 标签页（WAI-ARIA 的 Tabs 模式）：一排标签（role tablist / tab）切换下面的面板（role tabpanel）。对照 vue-tsx-pro navigation/Tabs。
//!
//!   var t = g.tabs(Tab, &app.tab, .{ .label = "订单" });   // 值是任意类型 T（枚举、整数……）
//!   defer t.end();
//!   _ = t.tab("全部", .all, .{});
//!   _ = t.tab("已付款", .paid, .{ .closable = true });      // 可关闭：关闭按钮、标签上按 Delete
//!   if (t.add()) app.newPage();                            // 列表末尾的“新建标签页”按钮（写在标签后面、面板前面）
//!   if (t.panel(.all)) |p| {                                // 只有当前标签的面板会建
//!       defer p.end();
//!       ...
//!   }
//!   // end 之后看 t.closed：这一帧关掉的标签，调用方把它移除
//!
//! 键盘同对面：标签之间用方向键移动（横排左右、竖排上下，到头绕回），Home / End 到两端，整组一个 Tab 位置（当前标签）；
//! activation automatic（默认）时焦点移到哪个标签就切换到哪个，manual 时只移焦点、按 Enter / 空格才切换。
//! 可关闭的标签：末尾一个圆形关闭按钮（只给指针用，读屏隐藏、不进 Tab 顺序），标签上按 Delete、鼠标中键点也关闭；
//! 关掉的是当前标签时选它后面（没有时前面）的一个，焦点在它上面时也跟过去。
//! 外观同对面：line 样式当前标签下方一条 2px 的品牌色线、压在整行 1px 的分隔线上（横排时分隔线画在包着列表和按钮的那一行上，标签少也铺满）；
//! soft 样式像分段控件（浅色底里当前标签是表面色加阴影）；标签文字中等字重、未选中是次要色、悬停和选中是正文色，
//! 一个控件高、左右内边距 md，可关闭的结束边多留 1.25em，焦点环画在里面（列表放不下滚动时不被裁掉）。
//!
//! 和 vue-tsx-pro 的不同：作用域写法，标签和面板是作用域上的方法，关闭和新建是这一帧的结果（`t.closed`、`t.add()`）；
//! 下划线平时画在当前标签自己的底边上（位置和标签一起排版，不用量）；切换时列表里临时画一条指示条，
//! 按旧、新标签上一帧的位置 0.2 秒标准缓动滑过去（同对面 useActiveIndicator），滑完交还给标签自己的底边。
//! `t.allMenu()` 在标签栏右边放“全部标签页”菜单（按显示的顺序，选了就切换）。
//! reorderable：拖动标签越过别的标签的中线就换位（按住移出 4px 才算拖，拖着的变淡），焦点在标签上按 Alt + ←→（竖排 ↑↓）挪一位并念新位置；
//! 这一帧挪动的在 `t.moved`（标签按值给 key，挪了 id、焦点不变）。
//! 横排放不下时列表横向滚动（滚动条藏起来），两头有滚动按钮（只给指针用、到头的不可用），切到或聚焦到滚在外面的标签时把它滚进来。
//! 放不下时还能往哪头滚，哪头渐隐 1.5em（内核 raw.fade_x_em，画布的横向渐隐遮罩，同对面 mask-image）。
//! 未做（记下）：lazy（面板第一次显示后保留）、soft 样式的 xs 阴影档（现在用 sm）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    /// 横排时包着标签列表和右边按钮的一行（line 的分隔线画在它上面）
    bar,
    list,
    tab,
    icon,
    label,
    /// 可关闭标签的关闭按钮
    close,
    /// “新建标签页”按钮
    add,
    /// “全部标签页”菜单的按钮
    all,
    /// 挪动后给读屏念的话（看不见）
    announce,
    /// 横排放不下时两头的滚动按钮
    scroll,
    /// line 样式切换时滑过去的下划线
    indicator,
    panel,
    pub const component = "tabs";
};

pub const Variant = enum { line, soft };
pub const Orientation = enum { horizontal, vertical };
pub const Activation = enum { automatic, manual };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { variant: Variant = .line, orientation: Orientation = .horizontal, size: Size = .inherit };

pub const Own = struct {
    variant: ?Variant = null,
    orientation: ?Orientation = null,
    size: ?Size = null,
    /// 焦点移动时是否同时切换
    activation: ?Activation = null,
    /// 能拖动标签（或在标签上按 Alt + ←→）改变顺序：这一帧挪动的在 `t.moved`，调用方按它重排
    reorderable: ?bool = null,
    /// 这组标签的读屏名称
    label: ?[]const u8 = null,
};

pub const docs = .{
    .variant = "样式：line 下划线（默认），soft 浅色底像分段控件",
    .orientation = "方向：horizontal 横排（默认，左右键切换），vertical 竖排（标签在左侧，上下键切换）",
    .size = "字号档位；inherit 跟着上下文",
    .activation = "automatic 焦点移到哪个标签就切换（默认，面板轻量时）；manual 方向键只移焦点，Enter / 空格才切换（切换要请求数据时）",
    .reorderable = "能拖动标签（或在标签上按 Alt + ←→）改变顺序；这一帧挪动的在 t.moved（哪个标签、挪到第几个），调用方按它重排",
    .label = "这组标签的读屏名称",
};

pub const managed = .{ .list = .{ .a11y = .{.role} }, .tab = .{ .a11y = .{ .role, .selected } }, .panel = .{ .a11y = .{.role} } };
pub const sub = .{ .close = @import("../base/button.zig"), .add = @import("../base/button.zig"), .all = @import("../base/button.zig"), .scroll = @import("../base/button.zig") };
pub const Props = ui.PropsOf(@This());

/// 可关闭的标签结束边多留的位置（关闭按钮 1.25em，同对面 md + 1.25em）
const close_room_em: f32 = 0.75 + 1.25;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .md, .min_width = .none } },
        .bar = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .min_width = .none } },
        .list = .{
            .layout = .{ .direction = .row, .shrink = .off },
            .input = .{ .arrow_nav = .horizontal, .arrow_loop = .on },
            .a11y = .{ .role = .tablist },
        },
        .tab = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .gap = .sm, .min_height = .control, .padding = .{ .x = .md } },
            .look = .{ .foreground = .text_muted, .radius = .{ .all = .sm }, .ring_place = .inset },
            .text = .{ .weight = .medium, .wrap = .off },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .tab },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .hover = .{ .foreground = .text }, .selected = .{ .foreground = .text }, .focus = .{ .ring = .accent }, .disabled = .{ .opacity = .disabled } },
        },
        .icon = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .a11y = .{ .hidden = .on } },
        // 贴结束边、竖直居中（同对面 justify-self end、margin-inline-end xs）；只给指针用
        .close = .{ .layout = .{ .position = .absolute, .inset = .{ .right = .xs } }, .input = .{ .focusable = .off }, .a11y = .{ .hidden = .on }, .raw = .{ .top_pct = 50, .translate_pct = .{ 0, -50 } } },
        .add = .{},
        .all = .{},
        // 只给指针用：键盘在标签之间移动时，当前标签会自己滚进来
        .scroll = .{ .input = .{ .focusable = .off } },
        .announce = .{ .layout = .{ .position = .absolute, .overflow = .clip }, .a11y = .{ .live = .polite }, .raw = .{ .width_px = 0, .height_px = 0 } },
        // 滑动的下划线：绝对定位在列表里，位置和长度按进度写（同对面 indicator：圆角 sm、品牌色）
        .indicator = .{
            .layout = .{ .position = .absolute, .inset = .{ .left = .none, .top = .none } },
            .look = .{ .background = .accent, .radius = .{ .all = .sm } },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
        },
        .panel = .{
            .layout = .{ .direction = .column, .grow = .on, .min_width = .none },
            .look = .{ .radius = .{ .all = .sm } },
            .input = .{ .focusable = .on },
            .a11y = .{ .role = .tabpanel },
            .states = .{ .focus = .{ .ring = .accent } },
        },
    },
    .variants = .{
        .variant = .{
            // 下划线：整行底边一条淡分隔线，当前标签的底边一条 2px 的品牌色线压在它上面
            .line = .{
                .bar = .{ .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } } },
                .list = .{ .layout = .{ .gap = .md } },
                .tab = .{ .look = .{ .border = .{ .width = .xs, .color = .transparent, .sides = .bottom } }, .states = .{ .selected = .{ .border_color = .accent } }, .raw = .{ .margin_px = .{ 0, 0, -1, 0 } } },
            },
            // 浅色底：像分段控件，按内容宽
            .soft = .{
                .bar = .{ .layout = .{ .align_self = .start } },
                .list = .{ .layout = .{ .gap = .xs, .padding = .{ .all = .xs }, .align_self = .start }, .look = .{ .radius = .{ .all = .md }, .background = .fill } },
                .tab = .{ .states = .{ .selected = .{ .background = .surface, .shadow = .sm } } },
            },
        },
        .orientation = .{
            .horizontal = .{},
            // 竖排：标签在左侧一列，面板在右边（没有 bar，分隔线画在列表的结束边）
            .vertical = .{
                .root = .{ .layout = .{ .direction = .row, .align_items = .start } },
                .list = .{ .layout = .{ .direction = .column }, .input = .{ .arrow_nav = .vertical } },
                .tab = .{ .layout = .{ .justify = .start } },
            },
        },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
    },
    .compound = &.{
        // 竖排的下划线在结束边：列表右边一条分隔线，当前标签右边的品牌色线压在它上面
        .{ .when = .{ .variant = .line, .orientation = .vertical }, .parts = .{
            .list = .{ .layout = .{ .gap = .xs }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .right } } },
            .tab = .{ .look = .{ .border = .{ .sides = .right } }, .raw = .{ .margin_px = .{ 0, -1, 0, 0 } } },
        } },
    },
};

const Self = @This();

/// 写自己内容的标签：`defer s.end()`
pub const TabScope = struct {
    el: ui.El(Self),
    response: ui.Response,
    pub fn end(s: TabScope) void {
        s.el.close();
    }
};

/// 跨帧：正在拖的标签（0 是没有）、最近一次键盘挪动给读屏念的话
/// 横排时还记着：上一帧列表的 id、放不放得下、当前 / 聚焦的标签（变了就把它滚进来）
const DragState = struct {
    dragging: u64 = 0,
    announce: [256]u8 = undefined,
    announce_len: usize = 0,
    list: u64 = 0,
    overflowing: bool = false,
    revealed: u64 = 0,
    /// 下划线滑动：上一帧的当前标签；滑向哪个标签、从什么时候开始、起止位置（列表里的逻辑像素：x / y / 宽 / 高）
    sel_id: u64 = 0,
    slide_to: u64 = 0,
    slide_start: f64 = -1,
    slide_from: [4]f32 = .{ 0, 0, 0, 0 },
    slide_end: [4]f32 = .{ 0, 0, 0, 0 },
};

/// 下划线滑动的时长（秒，对面主题时长 md）
const slide_s: f64 = 0.2;

/// 一项标签的选项
pub const Tab = struct {
    disabled: bool = false,
    icon: ?*const ui.Vector = null,
    /// 图标的颜色（文件类型图标）；不写跟着文字色
    icon_color: ?ui.Color = null,
    /// 可以关闭：末尾有关闭按钮、按 Delete 关闭；这一帧关掉的在 `t.closed`
    closable: bool = false,
};

pub fn Tabs(comptime T: type) type {
    return struct {
        g: *Gui,
        root: ui.El(Self),
        bar: ?ui.El(Self),
        list: ?ui.El(Self),
        value: *T,
        activation: Activation,
        count: u32 = 0,
        selected_label: ?[]const u8 = null,
        /// 这一帧的标签（按顺序）：关掉当前标签时选旁边的、Home / End 用
        entries: std.ArrayList(Entry) = .empty,
        /// 这一帧关掉的标签：调用方在 end 之后把它移除
        closed: ?T = null,
        /// 这一帧挪动的标签（reorderable 时）：调用方把 v 挪到第 to 个（按显示的顺序，从 0 数）
        moved: ?Move = null,
        reorderable: bool = false,
        /// line 样式、竖排（下划线滑动用）
        line: bool = false,
        vertical: bool = false,
        s: *DragState,

        const Me = @This();
        pub const Move = struct { v: T, to: usize };
        const Entry = struct { v: T, id: u64, disabled: bool, label: []const u8 };

        /// 一个标签；changed 表示这一帧切换到了它
        pub fn tab(t: *Me, label: []const u8, v: T, o: Tab) ui.Response {
            const s = t.tabScope(label, v, o) orelse return .{ .id = 0 };
            // 有图标或关闭按钮时文字是孩子（没有时标签自己就是文字）
            if (o.icon != null or o.closable) {
                if (o.icon) |ic| s.el.vectorLeaf(.icon, ic, if (o.icon_color) |c| &.{ .look = .{ .foreground = c } } else null);
                s.el.leaf(.label, label);
            }
            if (o.closable) t.closeButton(s.el, label, v, o.disabled);
            s.el.close();
            return s.response;
        }

        /// 标签里放自己的内容（文字加计数徽标）：label 是读屏名称，内容写在作用域里、横排
        pub fn tabScope(t: *Me, label: []const u8, v: T, o: Tab) ?TabScope {
            const list = t.list orelse return null;
            const g = t.g;
            // 按值给 key：前面的标签关掉、拖动换了顺序，同一个标签的 id（焦点、状态）不变
            var hasher = std.hash.Wyhash.init(0x7AB2);
            std.hash.autoHashStrat(&hasher, v, .Deep);
            _ = g.core.key(hasher.final());
            t.count += 1;
            const selected = std.meta.eql(t.value.*, v);
            const el = list.child(.tab, label);
            el.setDisabled(o.disabled);
            el.setFlags(.{ .selected = selected });
            // 整组一个 Tab 位置：当前标签
            var patch: ui.KitDiv = .{ .a11y = .{ .selected = if (selected) .yes else .no }, .input = .{ .tab_stop = if (selected) .unset else .skip } };
            if (o.closable) patch.raw.padding_right_em = close_room_em;
            const in = g.input();
            const id = el.id();
            // 下划线正滑向它：先不画它自己底边的线（滑完再交还）
            if (t.s.slide_start >= 0 and t.s.slide_to == id) patch.states.selected.border_color = .transparent;
            // 拖动排序：按住标签移出 4px 才算拖（同对面 threshold: 4）；拖着的标签变淡
            if (t.reorderable and !o.disabled) {
                if (in.pressed == id and t.s.dragging == 0) {
                    const d = [2]f32{ in.pointer[0] - in.press_point[0], in.pointer[1] - in.press_point[1] };
                    if (@abs(d[0]) > 4 * g.core.media.scale or @abs(d[1]) > 4 * g.core.media.scale) t.s.dragging = id;
                }
                if (t.s.dragging == id) patch.look.opacity = .muted;
            }
            el.patchRoot(&patch);
            var r = el.response();
            // 点击（Enter / 空格）切换；automatic 时方向键把焦点移过来也切换
            if (!selected and !o.disabled and (r.clicked or (t.activation == .automatic and in.focus_by_arrow and in.focused == r.id))) {
                t.value.* = v;
                r.changed = true;
            }
            // Delete 关闭（同对面 aria-keyshortcuts Delete）、鼠标中键关闭（同浏览器的标签页）
            if (o.closable and !o.disabled) {
                if (in.middle_clicked == r.id) t.closed = v;
                if (in.focused == r.id) for (in.edits) |e| if (e.key == .delete) {
                    t.closed = v;
                };
            }
            if (selected or r.changed) t.selected_label = el.node().props.a11y.label orelse label;
            t.entries.append(g.core.arena(), .{ .v = v, .id = r.id, .disabled = o.disabled, .label = label }) catch @panic("OOM");
            return .{ .el = el, .response = r };
        }

        /// 关闭按钮（tabScope 里自己写内容时也可以调）：圆形、xs、只给指针用
        pub fn closeButton(t: *Me, tab_el: ui.El(Self), label: []const u8, v: T, disabled: bool) void {
            const g = t.g;
            _ = g.core.key(0xC105E);
            const r = g.closeButtonNamed(g.core.fmt("{s} {s}", .{ g.t(.close), label }), tab_el.sub(.close, .{ .size = .xs, .variant = .ghost, .radius = .full, .disabled = disabled }));
            if (r.clicked and !disabled) t.closed = v;
        }

        /// 列表末尾的“新建标签页”按钮（写在标签后面、面板前面）：这一帧点了返回 true
        pub fn add(t: *Me) bool {
            // 列表关了以后当前打开的是 bar（竖排时是根）：按钮建在列表后面
            t.closeList();
            _ = t.g.core.key(0xADD);
            return t.g.iconButton(t.g.t(.tab_add), &kit.lucide.plus, t.root.sub(.add, .{ .size = .sm, .variant = .ghost })).clicked;
        }

        /// 标签栏右边“全部标签页”的菜单（标签多、放不下时一眼找到并切过去）：按显示的顺序列出，选了就切换；写在标签后面、面板前面
        pub fn allMenu(t: *Me) void {
            t.closeList();
            const g = t.g;
            _ = g.core.key(0xA11);
            const name = g.t(.tab_list);
            const trigger = g.iconButton(name, &kit.lucide.chevron_down, t.root.sub(.all, .{ .size = .sm, .variant = .ghost }));
            const m = g.menu(trigger, .{ .placement = .bottom_end }) orelse return;
            defer m.end();
            m.groupLabel(name);
            for (t.entries.items) |e| _ = m.radioItem(e.label, t.value, e.v, .{ .disabled = e.disabled });
        }

        /// 当前标签的面板（不是当前的返回 null，里面的界面代码不执行）
        pub fn panel(t: *Me, v: T) ?ui.Scope(Self) {
            t.closeBar();
            if (!std.meta.eql(t.value.*, v)) return null;
            _ = t.g.core.key(0xA4E1);
            const panel_el = t.root.child(.panel, "");
            if (panel_el.node().props.a11y.label == null) panel_el.patchRoot(&.{ .a11y = .{ .label = t.selected_label } });
            return panel_el.scope();
        }

        pub fn end(t: *Me) void {
            t.closeBar();
            if (t.s.announce_len > 0) {
                _ = t.g.core.key(0xA77);
                t.root.leaf(.announce, t.s.announce[0..t.s.announce_len]);
            }
            t.root.close();
        }

        /// 标签都建完了：Home / End、关掉当前标签后选旁边的
        fn closeList(t: *Me) void {
            const l = t.list orelse return;
            if (t.line) t.slide(l);
            l.close();
            t.list = null;
            const g = t.g;
            const in = g.input();
            const items = t.entries.items;
            if (t.bar != null) t.overflow(items);
            // Home / End：焦点在某个标签上时到第一个 / 最后一个可用的（automatic 时同时切换）
            for (items) |e| if (e.id == in.focused) {
                for (in.edits) |p| if (p.key == .home or p.key == .end) {
                    var k: usize = 0;
                    while (k < items.len) : (k += 1) {
                        const target = items[if (p.key == .home) k else items.len - 1 - k];
                        if (target.disabled) continue;
                        g.core.requestFocus(target.id);
                        if (t.activation == .automatic) t.value.* = target.v;
                        break;
                    }
                };
                break;
            };
            if (t.reorderable) t.reorder(items);
            // 关掉的是当前标签：选后面的（没有时前面的），焦点在它上面时跟过去
            const c = t.closed orelse return;
            if (!std.meta.eql(c, t.value.*)) return;
            for (items, 0..) |e, i| if (std.meta.eql(e.v, c)) {
                const next = if (i + 1 < items.len) items[i + 1] else if (i > 0) items[i - 1] else return;
                t.value.* = next.v;
                if (in.focused == e.id) g.core.requestFocus(next.id);
                return;
            };
        }

        /// 横排：按上一帧量放不放得下（下一帧决定开不开滚动）、往后滚的按钮、切到或聚焦到滚在外面的标签时把它滚进来
        fn overflow(t: *Me, items: []const Entry) void {
            const g = t.g;
            const s = t.s;
            if (s.overflowing) scrollButton(g, t.root, s, 1);
            const list = g.core.lastRect(s.list) orelse return;
            if (items.len == 0) {
                s.overflowing = false;
                return;
            }
            const first = g.core.lastRect(items[0].id) orelse return;
            const last = g.core.lastRect(items[items.len - 1].id) orelse return;
            s.overflowing = last[0] + last[2] - first[0] > list[2] + 1;
            if (!s.overflowing) return;
            const in = g.input();
            var target: u64 = 0;
            for (items) |e| {
                if (e.id == in.focused) target = e.id;
                if (target == 0 and std.meta.eql(e.v, t.value.*)) target = e.id;
            }
            if (target == 0 or target == s.revealed) return;
            const r = g.core.lastRect(target) orelse return;
            const margin = 16 * g.core.media.scale;
            if (r[0] < list[0]) g.core.scrollBy(s.list, r[0] - list[0] - margin, 0) else if (r[0] + r[2] > list[0] + list[2]) g.core.scrollBy(s.list, r[0] + r[2] - list[0] - list[2] + margin, 0);
            s.revealed = target;
        }

        /// 拖动：越过别的标签的中线就换位（同 Sortable）；键盘：焦点在标签上按 Alt + ←→（竖排 ↑↓）往后、往前挪一位，读屏念新位置
        fn reorder(t: *Me, items: []const Entry) void {
            const g = t.g;
            const in = g.input();
            if (in.pressed == 0) t.s.dragging = 0;
            if (t.s.dragging != 0) {
                const from = for (items, 0..) |e, i| {
                    if (e.id == t.s.dragging) break i;
                } else return;
                const vertical = t.root.node().props.layout.direction == .row;
                const p = in.pointer[@intFromBool(vertical)];
                for (items, 0..) |e, j| {
                    if (j == from) continue;
                    const rect = g.core.lastRect(e.id) orelse continue;
                    const lo = rect[@intFromBool(vertical)];
                    const size = rect[2 + @as(usize, @intFromBool(vertical))];
                    if (p < lo or p > lo + size) continue;
                    // 往后挪时要过了它的中线，往前挪时要回到中线之前
                    if ((j > from) == (p > lo + size / 2)) t.moved = .{ .v = items[from].v, .to = j };
                    break;
                }
                return;
            }
            if (!in.alt) return;
            const step: i32 = if (in.arrow[0] != 0) in.arrow[0] else in.arrow[1];
            if (step == 0) return;
            for (items, 0..) |e, i| if (e.id == in.focused) {
                const to = @as(i32, @intCast(i)) + step;
                if (to < 0 or to >= items.len) return;
                t.moved = .{ .v = e.v, .to = @intCast(to) };
                const text = g.tf(.tab_moved, &.{ e.label, g.fmt("{d}", .{to + 1}), g.fmt("{d}", .{items.len}) });
                t.s.announce_len = @min(text.len, t.s.announce.len);
                @memcpy(t.s.announce[0..t.s.announce_len], text[0..t.s.announce_len]);
                return;
            };
        }

        /// 下划线滑动：当前标签换了就从旧标签的位置滑到新标签（位置取上一帧，换算成列表里的逻辑像素，算上横向滚动）；
        /// 滑的时候在列表里画指示条，滑完交还给标签自己的底边
        fn slide(t: *Me, list: ui.El(Self)) void {
            const g = t.g;
            const core = &g.core;
            const s = t.s;
            const now = core.input.time;
            const cur: u64 = for (t.entries.items) |e| {
                if (std.meta.eql(e.v, t.value.*)) break e.id;
            } else 0;
            const rel = struct {
                fn of(c: *ui.Core, list_id: u64, id: u64) ?[4]f32 {
                    const r = c.lastRect(id) orelse return null;
                    const lr = c.lastRect(list_id) orelse return null;
                    const off = c.scrollOffset(list_id);
                    const k = c.media.scale;
                    return .{ (r[0] - lr[0] + off[0]) / k, (r[1] - lr[1] + off[1]) / k, r[2] / k, r[3] / k };
                }
            };
            if (cur != 0 and cur != s.sel_id) {
                const reduced = core.reduced_motion;
                if (!reduced and s.sel_id != 0) if (rel.of(core, list.id(), s.sel_id)) |from| if (rel.of(core, list.id(), cur)) |to| {
                    s.slide_from = from;
                    s.slide_end = to;
                    s.slide_to = cur;
                    s.slide_start = now;
                };
                s.sel_id = cur;
            }
            if (s.slide_start < 0) return;
            const k: f32 = @floatCast((now - s.slide_start) / slide_s);
            if (k >= 1 or s.slide_to != cur) {
                s.slide_start = -1;
                core.wakeAt(now);
                return;
            }
            core.wakeAt(now + 1.0 / 60.0);
            const e = ui.ease(.standard, k);
            const a = s.slide_from;
            const b = s.slide_end;
            const lerp = struct {
                fn f(x: f32, y: f32, p: f32) f32 {
                    return x + (y - x) * p;
                }
            }.f;
            // 横排：压在标签底边（2px），滑 x 和宽；竖排：压在标签结束边，滑 y 和高
            var d: ui.KitDiv = .{};
            if (t.vertical) {
                d.raw.translate_px = .{ b[0] + b[2] - 2, lerp(a[1], b[1], e) };
                d.raw.width_px = 2;
                d.raw.height_px = lerp(a[3], b[3], e);
            } else {
                d.raw.translate_px = .{ lerp(a[0], b[0], e), b[1] + b[3] - 2 };
                d.raw.width_px = lerp(a[2], b[2], e);
                d.raw.height_px = 2;
            }
            _ = core.key(0x1D1C);
            list.leafWith(.indicator, "", &d);
        }

        fn closeBar(t: *Me) void {
            t.closeList();
            if (t.bar) |b| b.close();
            t.bar = null;
        }
    };
}

pub fn tabs(g: *Gui, comptime T: type, value: *T, o: Props) Tabs(T) {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const el = g.open(@This(), m.label orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    const s = g.state(DragState, el.id() ^ 0x7AB3_0000, .{});
    var bar: ?ui.El(Self) = null;
    if (look.orientation == .horizontal) {
        _ = g.core.key(0x7AB0);
        bar = el.child(.bar, "");
        if (s.overflowing) scrollButton(g, el, s, -1);
    }
    _ = g.core.key(0x7AB1);
    const list = (bar orelse el).child(.list, m.label orelse "");
    if (list.node().props.a11y.label == null) list.patchRoot(&.{ .a11y = .{ .label = m.label } });
    // 横排放不下时收缩并横向滚动（滚动条藏起来，滚轮、触控板照样能滚）；放得下时不裁，当前标签的线压在分隔线上
    if (bar != null) list.patchRoot(if (s.overflowing) &.{ .layout = .{ .shrink = .on, .min_width = .none, .overflow = .scroll_x }, .look = .{ .scrollbar = .none } } else &.{ .layout = .{ .shrink = .on, .min_width = .none } });
    // 放不下时还能往哪头滚，哪头渐隐 1.5em（被截断的标签不是生硬地切开，同对面 fadeMask）
    if (bar != null and s.overflowing) {
        // 还没有滚动状态（没滚过、还没量过范围）时当在开头：放不下说明结束边还有
        const st = g.core.scrollState(list.id()) orelse ui.Core.ScrollState{};
        const start: f32 = if (st.offset[0] > 1) 1.5 else 0;
        const end: f32 = if (st.max[0] == 0 or st.offset[0] < st.max[0] - 1) 1.5 else 0;
        if (start > 0 or end > 0) list.patchRoot(&.{ .raw = .{ .fade_x_em = .{ start, end } } });
    }
    s.list = list.id();
    return .{ .g = g, .root = el, .bar = bar, .list = list, .value = value, .activation = m.activation orelse .automatic, .reorderable = m.reorderable orelse false, .line = look.variant == .line, .vertical = look.orientation == .vertical, .s = s };
}

/// 横排放不下时两头的滚动按钮：往前（-1）或往后（1）滚列表宽的八成；到头的那一头不可用
fn scrollButton(g: *Gui, root: ui.El(Self), s: *DragState, direction: i2) void {
    const st = g.core.scrollState(s.list) orelse ui.Core.ScrollState{};
    const can = if (direction < 0) st.offset[0] > 1 else st.offset[0] < st.max[0] - 1;
    _ = g.core.key(if (direction < 0) @as(u64, 0x5C01) else 0x5C02);
    const r = g.iconButton(g.t(if (direction < 0) .tab_scroll_previous else .tab_scroll_next), if (direction < 0) &kit.lucide.chevron_left else &kit.lucide.chevron_right, root.sub(.scroll, .{ .size = .sm, .variant = .ghost, .disabled = !can }));
    if (r.clicked and can) if (g.core.lastRect(s.list)) |rect| g.core.scrollBy(s.list, @as(f32, @floatFromInt(direction)) * rect[2] * 0.8, 0);
}

// ───────────── 测试 ─────────────

const Which = enum { all, paid, shipped };

const Demo = struct {
    tab: Which = .all,
    fn build(g: *Gui, d: *Demo) void {
        var t = g.tabs(Which, &d.tab, .{ .label = "订单" });
        defer t.end();
        _ = t.tab("全部", .all, .{});
        _ = t.tab("已付款", .paid, .{});
        _ = t.tab("已发货", .shipped, .{ .disabled = true });
        if (t.panel(.all)) |p| {
            defer p.end();
            _ = g.text("全部订单", .{});
        }
        if (t.panel(.paid)) |p| {
            defer p.end();
            _ = g.text("已付款的订单", .{});
        }
    }
};

test "标签页：点击切换、只建当前面板；方向键移动并切换、到头绕回；整组一个 Tab 位置；当前标签底边是品牌色线" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "全部订单" }));
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "text", .text = "已付款的订单" }));
    const all = try h.get(.{ .component = "tabs", .part = "tab", .text = "全部" });
    try std.testing.expectEqual(ui.Tri.yes, all.node.props.a11y.selected);
    const list = try h.get(.{ .component = "tabs", .part = "list" });
    try std.testing.expectEqual(ui.Role.tablist, list.node.props.a11y.role);
    try std.testing.expectEqualStrings("订单", list.node.props.a11y.label.?);
    const panel_el = try h.get(.{ .component = "tabs", .part = "panel" });
    try std.testing.expectEqualStrings("全部", panel_el.node.props.a11y.label.?);
    try std.testing.expectEqual(ui.Color.accent, all.node.props.lookFor(all.node.flags).border.color);
    // 当前标签的品牌色线压在整行的分隔线上（底边对齐）
    const bar = try h.get(.{ .component = "tabs", .part = "bar" });
    try std.testing.expectApproxEqAbs(bar.box.y + bar.box.h, all.box.y + all.box.h, 0.5);
    try h.click(.{ .component = "tabs", .part = "tab", .text = "已付款" });
    try std.testing.expectEqual(Which.paid, d.tab);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "已付款的订单" }));
    // 方向键：右移到“已发货”不可用（不可用的不能聚焦）→ 绕回“全部”
    try h.press(.right);
    try std.testing.expectEqual(Which.all, d.tab);
    try h.press(.left);
    try std.testing.expectEqual(Which.paid, d.tab);
    // Home 到第一个
    try h.press(.home);
    try h.frame();
    try std.testing.expectEqual(Which.all, d.tab);
}

test "标签页下划线：切换时从旧标签滑到新标签（0.2 秒），滑的时候新标签不画自己的线，滑完交还" {
    const D = struct {
        tab: u8 = 0,
        fn build(g: *Gui, d: *@This()) void {
            var t = g.tabs(u8, &d.tab, .{ .label = "订单" });
            _ = t.tab("全部", 0, .{});
            _ = t.tab("已付款的订单", 1, .{});
            _ = t.tab("退款", 2, .{});
            t.end();
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600 });
    try h.frame();
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "tabs", .part = "indicator" }));
    const a = try h.get(.{ .component = "tabs", .part = "tab", .text = "全部" });
    const c = try h.get(.{ .component = "tabs", .part = "tab", .text = "退款" });
    try h.click(.{ .component = "tabs", .part = "tab", .text = "退款" });
    try h.advance(0.1);
    const ind = try h.get(.{ .component = "tabs", .part = "indicator" });
    try t.expect(ind.box.x > a.box.x + 1 and ind.box.x < c.box.x - 1);
    try t.expectApproxEqAbs(c.box.y + c.box.h - 2, ind.box.y, 1);
    try t.expectEqual(ui.Color.transparent, (try h.get(.{ .component = "tabs", .part = "tab", .text = "退款" })).node.props.states.selected.border_color);
    try h.advance(0.2);
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "tabs", .part = "indicator" }));
    try t.expectEqual(ui.Color.accent, (try h.get(.{ .component = "tabs", .part = "tab", .text = "退款" })).node.props.states.selected.border_color);
}

test "标签页排序：Alt + → 往后挪一位、焦点留在它上面、读屏念新位置；拖过别的标签的中线就换位" {
    const D = struct {
        order: [3]u8 = .{ 0, 1, 2 },
        tab: u8 = 0,
        fn build(g: *Gui, d: *@This()) void {
            var t = g.tabs(u8, &d.tab, .{ .label = "文件", .reorderable = true });
            const names = [_][]const u8{ "甲", "乙", "丙" };
            for (d.order) |i| _ = t.tab(names[i], i, .{});
            t.end();
            if (t.moved) |mv| {
                const from = std.mem.findScalar(u8, &d.order, mv.v).?;
                const v = d.order[from];
                if (from < mv.to) @memmove(d.order[from..mv.to], d.order[from + 1 .. mv.to + 1]) else @memmove(d.order[mv.to + 1 .. from + 1], d.order[mv.to..from]);
                d.order[mv.to] = v;
            }
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600 });
    try h.frame();
    try h.click(.{ .component = "tabs", .part = "tab", .text = "乙" });
    const yi = (try h.get(.{ .component = "tabs", .part = "tab", .text = "乙" })).id();
    try h.press(.alt_right);
    try t.expectEqual([3]u8{ 0, 2, 1 }, d.order);
    try h.frame();
    try t.expectEqual(yi, h.input.focused);
    try t.expectEqual(@as(u8, 1), d.tab);
    _ = try h.get(.{ .component = "tabs", .part = "announce", .text = "乙移到第 3 个，共 3 个" });
    // 拖“甲”过“丙”（现在第二个）的中线：甲到第二个
    const jia = try h.get(.{ .component = "tabs", .part = "tab", .text = "甲" });
    const bing = try h.get(.{ .component = "tabs", .part = "tab", .text = "丙" });
    h.pointer.x = jia.box.x + jia.box.w / 2;
    h.pointer.y = jia.box.y + jia.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x = bing.box.x + bing.box.w * 0.75;
    try h.frame();
    try h.frame();
    try t.expectEqual([3]u8{ 2, 0, 1 }, d.order);
    h.pointer.down = false;
    try h.frame();
}

test "标签页放不下：列表横向滚动、两头有滚动按钮（到头的不可用）；切到滚在外面的标签时把它滚进来" {
    const D = struct {
        tab: u8 = 0,
        fn build(g: *Gui, d: *@This()) void {
            var t = g.tabs(u8, &d.tab, .{ .label = "文件" });
            defer t.end();
            const names = [_][]const u8{ "采购单 PO-2401", "采购单 PO-2402", "供应商：远山精密", "第三季度销售报表", "来料检验 IQC-88", "合同审批 CT-5" };
            for (names, 0..) |n, i| _ = t.tab(n, @intCast(i), .{});
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400 });
    try h.frame();
    try h.frame();
    try h.frame();
    const list = try h.get(.{ .component = "tabs", .part = "list" });
    const bar = try h.get(.{ .component = "tabs", .part = "bar" });
    try t.expect(list.box.x + list.box.w <= bar.box.x + bar.box.w + 0.5);
    const prev = try h.get(.{ .component = "button", .part = "root", .text = "往前滚" });
    try t.expect(prev.node.flags.disabled);
    // 在最开头：只有结束边渐隐
    try t.expectEqual([2]f32{ 0, 1.5 }, list.node.props.raw.fade_x_em.?);
    try h.click(.{ .component = "button", .part = "root", .text = "往后滚" });
    try h.frame();
    try t.expect(g.core.scrollOffset(list.id())[0] > 0);
    // 滚过一点：起始边也渐隐
    try h.frame();
    try t.expectEqual(@as(f32, 1.5), (try h.get(.{ .component = "tabs", .part = "list" })).node.props.raw.fade_x_em.?[0]);
    // End 切到最后一个：它滚进来（右边在列表里）
    try h.press(.tab);
    try h.press(.end);
    try h.frame();
    try h.frame();
    try h.frame();
    try t.expectEqual(@as(u8, 5), d.tab);
    const last = try h.get(.{ .component = "tabs", .part = "tab", .text = "合同审批 CT-5" });
    const l2 = try h.get(.{ .component = "tabs", .part = "list" });
    try t.expect(last.box.x + last.box.w <= l2.box.x + l2.box.w + 0.5);
    try t.expect(last.box.x >= l2.box.x);
}

test "标签页：manual 时方向键只移焦点、Enter 才切换；End 到最后一个可用的" {
    const D = struct {
        tab: Which = .all,
        fn build(g: *Gui, d: *@This()) void {
            var t = g.tabs(Which, &d.tab, .{ .label = "订单", .activation = .manual });
            defer t.end();
            _ = t.tab("全部", .all, .{});
            _ = t.tab("已付款", .paid, .{});
            _ = t.tab("已发货", .shipped, .{});
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try h.click(.{ .component = "tabs", .part = "tab", .text = "全部" });
    try h.press(.right);
    try t.expectEqual(Which.all, d.tab);
    try t.expectEqual((try h.get(.{ .component = "tabs", .part = "tab", .text = "已付款" })).id(), h.input.focused);
    try h.press(.enter);
    try t.expectEqual(Which.paid, d.tab);
    try h.press(.end);
    try h.frame();
    try t.expectEqual(Which.paid, d.tab);
    try t.expectEqual((try h.get(.{ .component = "tabs", .part = "tab", .text = "已发货" })).id(), h.input.focused);
}

test "标签页：可关闭的标签点关闭按钮或按 Delete 关闭；关掉当前的选后面的、焦点跟过去；新建按钮" {
    const E = struct {
        open: [4]bool = .{ true, true, true, true },
        tab: u8 = 1,
        added: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            var t = g.tabs(u8, &d.tab, .{ .label = "打开的页面" });
            const names = [_][]const u8{ "工作台", "采购单", "供应商", "报表" };
            for (names, 0..) |n, i| {
                if (!d.open[i]) continue;
                _ = t.tab(n, @intCast(i), .{ .closable = i != 0 });
            }
            t.allMenu();
            if (t.add()) d.added += 1;
            t.end();
            if (t.closed) |c| d.open[c] = false;
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: E = .{};
    var h = ui.Harness(Gui, *E).init(&g, &d, E.build, .{ .width = 800 });
    try h.frame();
    // 工作台不能关：三个关闭按钮；关闭按钮读屏隐藏、贴在标签结束边里
    try t.expectEqual(@as(usize, 3), h.count(.{ .component = "button", .part = "root", .text = "关闭 采购单" }) + h.count(.{ .component = "button", .part = "root", .text = "关闭 供应商" }) + h.count(.{ .component = "button", .part = "root", .text = "关闭 报表" }));
    const tab1 = try h.get(.{ .component = "tabs", .part = "tab", .text = "采购单" });
    const close1 = try h.get(.{ .component = "button", .part = "root", .text = "关闭 采购单" });
    try t.expect(close1.box.x + close1.box.w <= tab1.box.x + tab1.box.w);
    try t.expect(close1.box.x > tab1.box.x + tab1.box.w / 2);
    // 点当前标签（采购单）的关闭：选后面的供应商
    try h.click(.{ .component = "button", .part = "root", .text = "关闭 采购单" });
    try h.frame();
    try t.expect(!d.open[1]);
    try t.expectEqual(@as(u8, 2), d.tab);
    // 焦点在供应商上按 Delete：关掉，选后面的报表，焦点跟过去
    try h.click(.{ .component = "tabs", .part = "tab", .text = "供应商" });
    try h.press(.delete);
    try h.frame();
    try t.expect(!d.open[2]);
    try t.expectEqual(@as(u8, 3), d.tab);
    try h.frame();
    try t.expectEqual((try h.get(.{ .component = "tabs", .part = "tab", .text = "报表" })).id(), h.input.focused);
    // 新建
    try h.click(.{ .component = "button", .part = "root", .text = "新建标签页" });
    try t.expectEqual(@as(u32, 1), d.added);
    // 全部标签页：菜单按顺序列出剩下的标签，当前的勾上，选了就切换
    try h.click(.{ .component = "button", .part = "root", .text = "全部标签页" });
    const items = try h.all(.{ .component = "menu", .part = "item" });
    try t.expectEqual(@as(usize, 2), items.len);
    try t.expectEqual(ui.Tri.yes, items[1].node.props.a11y.checked);
    try h.click(.{ .component = "menu", .part = "item", .text = "工作台" });
    try t.expectEqual(@as(u8, 0), d.tab);
    // 中键关闭（不是当前标签：当前的不变）
    try h.frame();
    try h.middleClick(.{ .component = "tabs", .part = "tab", .text = "报表" });
    try t.expect(!d.open[3]);
    try t.expectEqual(@as(u8, 0), d.tab);
}
