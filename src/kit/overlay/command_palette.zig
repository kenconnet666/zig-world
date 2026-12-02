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
//! 和 vue-tsx-pro 的不同：选项是 `kit.ListOption(T)`（toOption 在调用方做）；没有自定义选项内容（renderOption）和自定义空状态；
//! 快捷键是 `ui.Hotkey`（Ctrl 对应对面的 Mod，桌面只做 Windows）。窄屏只留图标的触发按钮没做（编辑器窗口不会那么窄）。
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

pub fn commandPalette(g: *Gui, open: *bool, items: anytype, o: Props) Result(@FieldType(std.meta.Elem(@TypeOf(items)), "value")) {
    const T = @FieldType(std.meta.Elem(@TypeOf(items)), "value");
    const opts: []const Option(T) = items;
    const m = g.resolve(@This(), o);
    var res: Result(T) = .{};
    const label = m.label orelse g.t(.search);
    const placeholder = m.placeholder orelse g.t(.search_placeholder);
    const hotkey = m.hotkey orelse ui.Hotkey{ .key = 'K', .ctrl = true };
    const s = g.state(State, g.core.scopeId(std.hash.Wyhash.hash(0xC0AA, label)) ^ @intFromPtr(open), .{});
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
        t.patchRoot(&.{ .a11y = .{ .label = placeholder, .expanded = if (open.*) .yes else .no } });
        s.trigger = t.id();
        t.vectorLeaf(.icon, &kit.lucide.search, null);
        t.leaf(.label, placeholder);
        if (hotkey.key != 0) {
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
    if (!open.*) {
        // 让对话框把焦点还回去（关着时它返回 null）
        _ = dialog.dialog(g, label, open, .{});
        return res;
    }

    // ─── 对话框：停在视口上部，标题只给读屏，没有关闭按钮，正文贴边 ───
    const vh = g.core.media.viewport_px[1] / g.core.media.scale;
    var d = dialog.dialog(g, label, open, .{
        .size = .sm,
        .closable = false,
        .layout = .{ .placement = .screen_top },
        .raw = .{ .margin_px = .{ if (std.math.isFinite(vh)) vh * 0.12 else 0, 0, 0, 0 } },
        .parts = &.{
            .header = .{ .layout = .{ .position = .absolute }, .look = .{ .opacity = .hidden }, .input = .{ .passthrough = .on } },
            .body = .{ .layout = .{ .padding = .{ .all = .none } } },
        },
    }) orelse return res;
    defer d.end();

    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();

    const f = s.editor.update(g, text, .{ .up_down = false });
    if (f.changed) res.text_changed = true;
    const filter = m.filter orelse true;
    const order = options.displayOrderWith(T, a, opts, if (filter) text.items else "", true);
    // 输入变了、结果数变了（远程结果到了）：高亮第一项
    if (f.changed or order.len != s.last_count) {
        s.active = if (options.nearestEnabled(T, opts, order, 0, 1)) |p| order[p] else null;
        s.last_count = order.len;
    }
    // 焦点一直在输入框里：↑↓ / Page 移动高亮，Enter 执行
    var picked: ?usize = null;
    if (f.focused) {
        var step: isize = in.arrow[1];
        step += @as(isize, in.page) * 8;
        if (step != 0 and order.len > 0) {
            const cur = options.positionOf(order, s.active);
            const target: isize = if (cur) |c| @as(isize, @intCast(c)) + step else if (step > 0) step - 1 else @as(isize, @intCast(order.len)) + step;
            const clamped: usize = @intCast(std.math.clamp(target, 0, @as(isize, @intCast(order.len)) - 1));
            if (options.nearestEnabled(T, opts, order, clamped, if (step > 0) 1 else -1)) |p| s.active = order[p];
        }
        if (f.enter) picked = s.active;
    }

    {
        _ = g.core.key(0x5EA2);
        const row = el.child(.search, "");
        defer row.close();
        row.vectorLeaf(.search_icon, &kit.lucide.search, null);
        s.editor.leaf(g, row, .input, text.items, .{ .placeholder = placeholder, .label = label, .extra = .{ .a11y = .{ .expanded = .yes } } });
    }

    // ─── 结果列表（嵌入的 Listbox，焦点不进去） ───
    {
        _ = g.core.key(0x115);
        const lm = g.resolve(listbox, .{});
        const list = g.open(listbox, label, &lm, g.recipeParts(@TypeOf(listbox.recipe), &listbox.recipe, .{}));
        defer list.close();
        const max_h = @min(384, if (std.math.isFinite(vh)) vh * 0.5 else 384);
        list.patchRoot(&.{ .input = .{ .focusable = .off, .focus_on_press = .off }, .a11y = .{ .label = label }, .raw = .{ .max_height_px = max_h } });
        if (m.loading orelse false) {
            inline for (0..3) |k| g.skeleton(.{ .shape = .text, .delay = @as(f32, k) * 0.12, .raw = .{ .width_pct = 85 - @as(f32, k) * 15, .margin_px = .{ 10.5, 8, 10.5, 8 } } });
        } else if (order.len == 0) {
            g.empty(.{ .size = .sm, .no_icon = true, .description = g.t(.search_empty) }).end();
        } else {
            const moved = in.pointer[0] != s.pointer[0] or in.pointer[1] != s.pointer[1];
            var group: ?[]const u8 = null;
            for (order) |i| {
                const it = opts[i];
                if (it.group) |gname| if (group == null or !std.mem.eql(u8, group.?, gname)) {
                    _ = g.core.key(0x6A0B_0000 + @as(u64, i));
                    list.leaf(.group_label, gname);
                    group = gname;
                };
                _ = g.core.key(@as(u64, i) + 1);
                const row = listbox.optionRow(list, T, it, false, s.active != null and s.active.? == i, true);
                defer row.close();
                if (!it.disabled and moved and in.hovered == row.id()) s.active = i;
                if (!it.disabled and row.response().clicked) picked = i;
            }
        }
    }
    s.pointer = in.pointer;

    if (picked) |i| if (!opts[i].disabled) {
        res.picked = opts[i].value;
        open.* = false;
    };
    return res;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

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
