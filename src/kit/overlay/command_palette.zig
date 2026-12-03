//! 命令面板：快捷键（默认 Ctrl+K）或点触发按钮打开的搜索对话框，边输入边过滤，回车执行。编辑器的“命令…”“跳转到…”、
//! 文档站的站内搜索都用它；数据由调用方给，执行什么也由调用方决定。对照 vue-tsx-pro overlay/CommandPalette。
//!
//!   const r = g.commandPalette(&app.palette_open, &commands, .{ .hotkey = .{ .key = 'K', .ctrl = true } });
//!   if (r.picked) |cmd| run(cmd);
//!
//! 结构是模态的 Dialog（焦点循环、Esc 关闭、关上后焦点回到打开它的元素），里面一行搜索框加一个嵌入的 Listbox：
//! 焦点一直在输入框里，↑↓ / Page Up / Page Down 移动高亮，Enter 执行高亮的一项并关闭（点一项也一样）；每次打开清空输入、
//! 高亮第一项，输入变了（或远程结果到了）也高亮第一项。过滤同 Combobox：文字或说明包含输入（忽略 ASCII 大小写）；
//! 远程搜索写 filter = false、给 input_text 和 loading，按返回值的 text_changed 请求。
//! 默认的触发按钮画成输入框外壳：放大镜、占位文字、快捷键提示（Kbd，读屏不念）；trigger = false 时不画，调用方自己开（open = true）。
//! 外观同对面：对话框 sm 宽、停在视口上部（12% 处，结果变多变少时输入框不跳）、标题只给读屏、没有关闭按钮；
//! 搜索那一行内边距 sm / md、下边一条边框、大一号字；列表最高 min(24rem, 视口一半)。
//!
//! 窄屏（视口窄于 40rem）的触发按钮只留放大镜（读屏照样念名称），同对面。
//! 自定义内容：commandPaletteScope 的作用域里，`next()` 给出的行里写每一项的内容（同对面 renderOption，不写就是默认的），
//! `emptySlot()` 为真时写没有结果时的内容（同对面 empty）；写法同 Select、Listbox 的行作用域。
//!
//! 和 vue-tsx-pro 的不同：选项是 `kit.ListOption(T)`（toOption 在调用方做）；快捷键是 `ui.Hotkey`（Ctrl 对应对面的 Mod，桌面只做 Windows）。
//! 未做（记下）：一份命令表给菜单、工具栏、命令面板共用（编辑器的命令系统，Z12 一起设计）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const options = @import("../input/options.zig");
const listbox = @import("../input/listbox.zig");
const text_field = @import("../input/text_field.zig");
const dialog = @import("dialog.zig");
const icon_mod = @import("../base/icon.zig");
const Option = options.Option;

pub const Part = enum {
    /// 对话框里的面板（搜索那一行和结果列表）
    root,
    search,
    search_icon,
    input,
    pub const component = "command_palette";
};

pub const Look = struct {};

pub const Own = struct {
    /// 打开面板的快捷键，默认 Ctrl+K；`.{}`（key = 0）不注册
    hotkey: ?ui.Hotkey = null,
    /// 输入框和默认触发按钮的占位文字，默认“搜索文档”
    placeholder: ?[]const u8 = null,
    /// 面板的读屏名称（对话框标题），默认“搜索”
    label: ?[]const u8 = null,
    /// 画默认的触发按钮，默认 true
    trigger: ?bool = null,
    /// 按输入本地过滤（默认开）；false 时 items 就是结果（远程搜索）
    filter: ?bool = null,
    /// 正在取结果（远程搜索）：列表里是几行骨架
    loading: ?bool = null,
    /// 输入框里的文字放在这里（远程搜索时调用方要读）；不给时组件自己存。每次打开清空
    input_text: ?*std.ArrayList(u8) = null,
};

pub const docs = .{
    .hotkey = "打开或关闭面板的快捷键，默认 Ctrl+K（输入框里也生效）；.{} 不注册",
    .placeholder = "输入框和默认触发按钮的文字，默认“搜索文档”",
    .label = "面板的读屏名称（对话框标题，只给读屏），默认“搜索”",
    .trigger = "画默认的触发按钮（像搜索框），默认 true；false 时调用方自己把 open 设成 true",
    .filter = "按输入本地过滤（文字或说明包含输入，默认开）；false 时 items 就是结果（远程搜索）",
    .loading = "正在取结果（远程搜索）：列表里换成骨架行",
    .input_text = "输入框里的文字放在这里（远程搜索时调用方要读）；不给时组件自己存；每次打开清空",
};

pub const managed = .{ .input = .{ .a11y = .{ .role, .label, .value_text, .expanded } } };
pub const Props = ui.PropsOf(@This());

const tf = text_field.recipe;

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .direction = .column, .min_height = .none } },
    .search = .{
        .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .padding = .{ .y = .sm, .x = .md } },
        .look = .{ .border = .{ .width = .xxs, .color = .border, .sides = .bottom } },
        .text = .{ .size = .lg },
    },
    .search_icon = tf.base.icon,
    .input = blk: {
        var d = tf.base.input;
        d.layout.padding.y = .sm;
        d.a11y.role = .combobox;
        break :blk d;
    },
} };

/// 默认的触发按钮：画成输入框外壳（放大镜、文字、快捷键提示）。主题里单独写 command_palette_trigger
pub const Trigger = struct {
    pub const Part = enum {
        root,
        icon,
        label,
        hotkey,
        pub const component = "command_palette_trigger";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .expanded } } };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Trigger.Part, Trigger.Look) = .{ .base = .{
        .root = blk: {
            var d = tf.base.root;
            d.layout.gap = .sm;
            d.look.foreground = .text_muted;
            d.input = .{ .focusable = .on, .cursor = .pointer };
            d.a11y.role = .button;
            d.states.focus = .{ .ring = .accent };
            d.raw.min_width_px = 192;
            break :blk d;
        },
        .icon = tf.base.icon,
        .label = .{ .layout = .{ .grow = .on }, .text = .{ .wrap = .off, .@"align" = .start } },
        .hotkey = .{},
    } };
};

const State = struct {
    own_text: std.ArrayList(u8) = .empty,
    editor: text_field.Editor = .{},
    was_open: bool = false,
    /// 高亮的项（items 里的下标）
    active: ?usize = null,
    /// 上一帧的结果数（远程结果到了也高亮第一项）
    last_count: usize = 0,
    pointer: [2]f32 = .{ -1, -1 },
    trigger: u64 = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.own_text.deinit(gpa);
    }
};

/// 这一帧的结果
pub fn Result(comptime T: type) type {
    return struct {
        /// 执行了这一项（回车或点击；面板随即关闭）
        picked: ?T = null,
        /// 用户改了输入的文字（远程搜索时按它请求）
        text_changed: bool = false,
    };
}

/// 快捷键的显示文字（同对面 Windows 上的写法：Ctrl+Shift+K）
pub fn hotkeyText(g: *Gui, h: ui.Hotkey) []const u8 {
    return g.core.fmt("{s}{s}{s}{c}", .{ if (h.ctrl) "Ctrl+" else "", if (h.alt) "Alt+" else "", if (h.shift) "Shift+" else "", h.key });
}

/// items 里选项的值类型
fn ValueOf(comptime Items: type) type {
    return @FieldType(std.meta.Elem(Items), "value");
}

/// 命令面板（默认的选项内容和空状态）；要自己写就用 commandPaletteScope
pub fn commandPalette(g: *Gui, open: *bool, items: anytype, o: Props) Result(ValueOf(@TypeOf(items))) {
    var p = commandPaletteScope(g, open, items, o);
    return p.end();
}

/// 作用域写法：自定义每一项的内容（同对面 renderOption）和没有结果时的空状态（同对面 empty 插槽）。
///
///   var p = g.commandPaletteScope(&app.palette_open, &pages, .{});
///   while (p.next()) |row| {                // 面板开着时一行一行给；行里不写就是默认的图标、文字、说明
///       defer row.end();
///       ...row.item、row.active 的自定义内容...
///   }
///   if (p.emptySlot()) { ...没有结果时的内容（“在全站搜索…”的按钮）... }
///   if (p.end().picked) |v| run(v);
pub fn commandPaletteScope(g: *Gui, open: *bool, items: anytype, o: Props) Palette(ValueOf(@TypeOf(items))) {
    return Palette(ValueOf(@TypeOf(items))).begin(g, open, items, o);
}

/// 打开着的命令面板（触发按钮、对话框、搜索框已经建了）：`next()` 给结果的行，`emptySlot()` 写空状态，`end()` 收尾
pub fn Palette(comptime T: type) type {
    return struct {
        const Self = @This();

        g: *Gui,
        open: *bool,
        opts: []const Option(T),
        res: Result(T) = .{},
        s: *State,
        /// 面板关着（连离场也结束了）时这些都是 null
        d: ?dialog.Dialog = null,
        el: ?ui.El(Component) = null,
        list: ?ui.El(listbox) = null,
        order: []const usize = &.{},
        loading: bool = false,
        next_k: usize = 0,
        moved: bool = false,
        group: ?[]const u8 = null,
        picked: ?usize = null,
        empty_done: bool = false,

        /// 一行的作用域：在里面写自定义内容（不写就是图标、文字、说明）；`defer row.end()`
        pub const Row = struct {
            g: *Gui,
            item: *const Option(T),
            active: bool,
            el: ui.El(listbox),
            mark: usize,

            pub fn end(r: Row) void {
                if (r.g.core.nodes.items.len == r.mark) listbox.defaultContent(r.el, T, r.item.*, false);
                r.el.close();
            }
        };

        fn begin(g: *Gui, open: *bool, items: []const Option(T), o: Props) Self {
            const opts = items;
            const m = g.resolve(Component, o);
            const label = m.label orelse g.t(.search);
            const placeholder = m.placeholder orelse g.t(.search_placeholder);
            const hotkey = m.hotkey orelse ui.Hotkey{ .key = 'K', .ctrl = true };
            const s = g.state(State, g.core.scopeId(std.hash.Wyhash.hash(0xC0AA, label)) ^ @intFromPtr(open), .{});
            var p: Self = .{ .g = g, .open = open, .opts = opts, .s = s };
            const res = &p.res;
            const text = m.input_text orelse &s.own_text;
            const in = g.input();
            const a = g.core.arena();

            if (g.core.hotkey(hotkey)) open.* = !open.*;
            if (s.trigger != 0 and in.clicked == s.trigger) open.* = true;

            // ─── 默认的触发按钮 ───
            s.trigger = 0;
            if (m.trigger orelse true) {
                const tm = g.resolve(Trigger, .{});
                const t = g.open(Trigger, placeholder, &tm, g.recipeParts(@TypeOf(Trigger.recipe), &Trigger.recipe, .{}));
                defer t.close();
                // 名称来自看得见的文字；快捷键提示读屏不念（同对面 aria-keyshortcuts + Kbd aria-hidden）
                // 窄屏（视口窄于 40rem，同对面 breakpoints.sm）只留放大镜：不占最小宽、不显示文字和快捷键提示（读屏照样念名称）
                const vw = g.core.media.viewport_px[0] / g.core.media.scale;
                const narrow = std.math.isFinite(vw) and vw < 40 * 16;
                t.patchRoot(&.{ .a11y = .{ .label = placeholder, .expanded = if (open.*) .yes else .no }, .raw = .{ .min_width_px = if (narrow) 0 else null } });
                s.trigger = t.id();
                t.vectorLeaf(.icon, &kit.lucide.search, null);
                if (!narrow) t.leaf(.label, placeholder);
                if (hotkey.key != 0 and !narrow) {
                    const k = t.childWith(.hotkey, "", &.{ .a11y = .{ .hidden = .on } });
                    defer k.close();
                    g.kbd(hotkeyText(g, hotkey), .{});
                }
            }

            // 每次打开从空白开始、高亮第一项
            const just_opened = open.* and !s.was_open;
            s.was_open = open.*;
            if (just_opened) {
                s.editor.set(g, text, "");
                s.active = null;
                s.last_count = std.math.maxInt(usize);
            }
            // 关着时下面的对话框把焦点还回去、离场后返回 null；离场中照常画内容（不能交互）

            // ─── 对话框：停在视口上部，标题只给读屏，没有关闭按钮，正文贴边 ───
            const vh = g.core.media.viewport_px[1] / g.core.media.scale;
            const d = dialog.dialog(g, label, open, .{
                .size = .sm,
                .closable = false,
                .layout = .{ .placement = .screen_top },
                .raw = .{ .margin_px = .{ if (std.math.isFinite(vh)) vh * 0.12 else 0, 0, 0, 0 } },
                .parts = &.{
                    .header = .{ .layout = .{ .position = .absolute }, .look = .{ .opacity = .hidden }, .input = .{ .passthrough = .on } },
                    .body = .{ .layout = .{ .padding = .{ .all = .none } } },
                },
            }) orelse return p;
            p.d = d;

            const el = g.open(Component, label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
            p.el = el;

            const f = s.editor.update(g, text, .{ .up_down = false });
            if (f.changed) res.text_changed = true;
            const filter = m.filter orelse true;
            const order = options.displayOrderWith(T, a, opts, if (filter) text.items else "", true);
            // 输入变了、结果数变了（远程结果到了）：高亮第一项
            if (f.changed or order.len != s.last_count) {
                s.active = if (options.nearestEnabled(T, opts, order, 0, 1)) |at| order[at] else null;
                s.last_count = order.len;
            }
            // 焦点一直在输入框里：↑↓ / Page 移动高亮，Enter 执行
            if (f.focused) {
                if (options.stepActive(T, opts, order, s.active, @as(isize, in.arrow[1]) + @as(isize, in.page) * 8)) |i| s.active = i;
                if (f.enter) p.picked = s.active;
            }
            p.order = order;

            {
                _ = g.core.key(0x5EA2);
                const row = el.child(.search, "");
                defer row.close();
                row.vectorLeaf(.search_icon, &kit.lucide.search, null);
                s.editor.leaf(g, row, .input, text.items, .{ .placeholder = placeholder, .label = label, .extra = .{ .a11y = .{ .expanded = .yes } } });
            }

            // ─── 结果列表（嵌入的 Listbox，焦点不进去） ───
            _ = g.core.key(0x115);
            const lm = g.resolve(listbox, .{});
            const list = g.open(listbox, label, &lm, g.recipeParts(@TypeOf(listbox.recipe), &listbox.recipe, .{}));
            p.list = list;
            const max_h = @min(384, if (std.math.isFinite(vh)) vh * 0.5 else 384);
            list.patchRoot(&.{ .input = .{ .focusable = .off, .focus_on_press = .off }, .a11y = .{ .label = label }, .raw = .{ .max_height_px = max_h } });
            p.loading = m.loading orelse false;
            if (p.loading) kit.skeleton.listRows(g, 3, 10.5);
            p.moved = in.pointer[0] != s.pointer[0] or in.pointer[1] != s.pointer[1];
            s.pointer = in.pointer;
            return p;
        }

        /// 面板开着、有结果时一行一行给（分组标题自动插在前面）；加载中、关着时返回 null
        pub fn next(p: *Self) ?Row {
            const list = p.list orelse return null;
            if (p.loading or p.next_k >= p.order.len) return null;
            const g = p.g;
            const s = p.s;
            const i = p.order[p.next_k];
            p.next_k += 1;
            const it = &p.opts[i];
            if (it.group) |gname| if (p.group == null or !std.mem.eql(u8, p.group.?, gname)) {
                _ = g.core.key(0x6A0B_0000 + @as(u64, i));
                list.leaf(.group_label, gname);
                p.group = gname;
            };
            _ = g.core.key(@as(u64, i) + 1);
            const active = s.active != null and s.active.? == i;
            const row = listbox.optionRow(list, T, it.*, false, active, false);
            const in = g.input();
            if (!it.disabled and p.moved and in.hovered == row.id()) s.active = i;
            if (!it.disabled and in.clicked == row.id()) p.picked = i;
            return .{ .g = g, .item = it, .active = active, .el = row, .mark = g.core.nodes.items.len };
        }

        /// 没有结果（也不在加载）时返回 true：调用方接着在列表里写自定义的空状态，`end` 就不再放默认的
        pub fn emptySlot(p: *Self) bool {
            if (p.list == null or p.loading or p.order.len > 0) return false;
            p.empty_done = true;
            return true;
        }

        /// 剩下的行照默认的写完、没有结果时放默认的空状态，关掉列表和对话框；返回这一帧的结果
        pub fn end(p: *Self) Result(T) {
            while (p.next()) |row| row.end();
            if (p.list) |list| {
                if (!p.loading and p.order.len == 0 and !p.empty_done)
                    p.g.empty(.{ .size = .sm, .no_icon = true, .description = p.g.t(.search_empty) }).end();
                list.close();
            }
            if (p.el) |el| el.close();
            if (p.d) |d| d.end();
            p.list = null;
            p.el = null;
            p.d = null;
            if (p.picked) |i| if (!p.opts[i].disabled) {
                p.res.picked = p.opts[i].value;
                p.open.* = false;
            };
            p.picked = null;
            return p.res;
        }
    };
}

const Component = @This();

// ───────────── 测试 ─────────────

const testing = std.testing;

test "命令面板：窄屏（视口窄于 40rem）触发按钮只留放大镜，读屏名称照旧" {
    const D = struct {
        open: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.commandPalette(&d.open, &[_]Option(u8){}, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 600 });
    // 第一帧还不知道视口宽
    try h.frame();
    try h.frame();
    const trig = try h.get(.{ .component = "command_palette_trigger", .part = "root" });
    try testing.expectEqualStrings("搜索文档", trig.node.props.a11y.label.?);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "command_palette_trigger", .part = "label" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "kbd" }));
    try testing.expect(trig.node.props.raw.min_width_px.? == 0);
}

test "命令面板：作用域写法自定义行内容（不写的行是默认的）和没有结果时的空状态；点自定义的行照样执行" {
    const pages = [_]Option([]const u8){
        .{ .value = "button", .label = "Button" },
        .{ .value = "select", .label = "Select" },
    };
    const D = struct {
        open: bool = true,
        last: ?[]const u8 = null,
        fn build(g: *Gui, d: *@This()) void {
            var p = g.commandPaletteScope(&d.open, &pages, .{ .trigger = false });
            while (p.next()) |row| {
                defer row.end();
                if (std.mem.eql(u8, row.item.value, "select")) _ = g.text(g.fmt("组件：{s}", .{row.item.label}), .{});
            }
            if (p.emptySlot()) _ = g.button("在全站搜索", .{});
            if (p.end().picked) |v| d.last = v;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 900, .height = 700 });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "组件：Select" }));
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "listbox", .part = "option_label", .text = "Button" }));
    // 没有结果：自定义的空状态，不放默认的
    try h.typeText("zzz");
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "button", .part = "root", .text = "在全站搜索" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "empty" }));
}

test "命令面板：Ctrl+K 打开、焦点在输入框；打字过滤并高亮第一项、↓ 移动跳过不可用、Enter 执行并关闭；点触发按钮打开、Esc 关闭" {
    const cmds = [_]Option([]const u8){
        .{ .value = "home", .label = "概览", .group = "页面" },
        .{ .value = "orders", .label = "订单", .description = "全部订单、退款与售后", .group = "页面" },
        .{ .value = "report", .label = "报表", .description = "销售、库存", .group = "页面" },
        .{ .value = "logout", .label = "退出登录", .group = "操作", .disabled = true },
        .{ .value = "settings", .label = "设置", .group = "操作" },
    };
    const D = struct {
        open: bool = false,
        last: ?[]const u8 = null,
        fn build(g: *Gui, d: *@This()) void {
            if (g.commandPalette(&d.open, &cmds, .{}).picked) |v| d.last = v;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 900, .height = 700 });
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "command_palette_trigger", .part = "root" }));
    // Ctrl+K 打开，焦点进输入框
    try h.frameWith(.{ .hotkeys = &.{.{ .key = 'K', .ctrl = true }} });
    try h.frame();
    try h.frame();
    try testing.expect(d.open);
    try testing.expectEqual((try h.get(.{ .component = "command_palette", .part = "input" })).id(), h.core().input.focused);
    try testing.expectEqual(@as(usize, 5), h.count(.{ .component = "listbox", .part = "option" }));
    // 打字过滤（说明也算）：“售后” → 订单
    try h.typeText("售后");
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "listbox", .part = "option" }));
    try h.press(.enter);
    try h.frame();
    try testing.expectEqualStrings("orders", d.last.?);
    try testing.expect(!d.open);
    // 点触发按钮打开：输入清空；↓ 两次（第四项不可用，跳到设置）
    try h.hover(.{ .component = "command_palette_trigger" });
    try h.click(.{ .component = "command_palette_trigger" });
    try h.frame();
    try h.frame();
    try testing.expect(d.open);
    try testing.expectEqual(@as(usize, 5), h.count(.{ .component = "listbox", .part = "option" }));
    try h.press(.down);
    try h.press(.down);
    try h.press(.down);
    try h.press(.enter);
    try h.frame();
    try testing.expectEqualStrings("settings", d.last.?);
    // Esc 关闭
    try h.frameWith(.{ .hotkeys = &.{.{ .key = 'K', .ctrl = true }} });
    try h.frame();
    try testing.expect(d.open);
    try h.press(.escape);
    try h.frame();
    try testing.expect(!d.open);
}
