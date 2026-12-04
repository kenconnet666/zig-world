//! 输入选择（WAI-ARIA 的 editable combobox）：边输入边筛选的下拉框，选项多时先打几个字缩小范围；可以远程搜索，
//! 也可以允许输入选项之外的文字。对照 vue-tsx-pro input/select/Combobox。
//!
//!   _ = g.combobox("城市", &app.city, &cities, .{ .clearable = true, .placeholder = "输入或选择" });  // city: ?[]const u8
//!   const r = g.combobox("成员", &app.user, results, .{ .input_text = &app.keyword, .filter = false, .loading = busy });
//!   if (r.text_changed) request(app.keyword.items);      // 远程搜索：调用方按输入的文字换选项
//!
//! 值是 `*T` 或 `*?T`，选项是 `kit.ListOption(T)`（同 Select）。焦点一直在输入框里：
//! - 打字：打开列表、按输入过滤（文字或说明包含它，忽略 ASCII 大小写）、高亮第一项；filter = false 时不过滤（调用方按文字换选项）。
//! - ↓ / ↑ 打开（高亮已选的）；打开时 ↑↓、Page Up / Down 移动高亮（Home / End 照常移光标），Enter 选中、把文字填进来并关闭；
//!   Esc 关闭，已经关闭时清空输入和选择。点展开按钮开关列表（焦点留在输入框）。
//! - 失焦：关闭；文字不是选项时恢复成已选项的文字（清空了就是不选）；allow_custom_value 时保留文字、值变成 null。
//! - 调用方改了值：输入框跟着显示它的文字（正在输入时不打断）。
//! 外观同对面：外壳是输入框（样式、尺寸、圆角、只读、出错、不可用同 TextField），右端清空按钮和展开箭头；
//! 弹层同 Select（不窄于外壳、最高到视口剩余的空间），里面是嵌入的 Listbox。在 Field 里时沿用它的出错、不可用、只读。
//!
//! 和 vue-tsx-pro 的不同：远程搜索不内置 load（防抖和中止由调用方做，返回值的 text_changed 告诉他输入变了）；
//! 没有原生表单提交（name）。
//! 匹配忽略大小写和拉丁字母的重音（“cafe”匹配“Café”），`match` 可以换成自己的；输入法正在组的字不进输入框的文字（画在光标处），
//! 组字期间不过滤；过滤后读屏念“N 个结果”（同对面的 aria-live）。不做：拼音匹配（用户 2026-12-03 定）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");
const button = @import("../base/button.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");
const options = @import("options.zig");
const placement = @import("../overlay/placement.zig");
const listbox = @import("listbox.zig");
const Option = options.Option;

pub const Part = enum {
    root,
    icon,
    input,
    clear,
    /// 展开箭头（点了开关列表）
    toggle,
    panel,
    /// 过滤后的结果数（只给读屏：不占位置、不画字）
    status,
    pub const component = "combobox";
};

pub const Variant = text_field.Variant;
pub const Size = text_field.Size;
pub const Look = struct { variant: Variant = .surface, size: Size = .inherit, radius: ui.Radius = .md, readonly: bool = false, invalid: bool = false };

pub const Own = struct {
    placeholder: ?[]const u8 = null,
    clearable: ?bool = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    variant: ?Variant = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 前置图标
    icon: ?*const ui.Vector = null,
    /// 没有选项时列表里的说明；输入了文字时默认“没有匹配的选项”
    empty: ?[]const u8 = null,
    /// 允许输入选项里没有的文字：失焦时保留，值变成 null
    allow_custom_value: ?bool = null,
    /// 按输入本地过滤（默认开）；false 时调用方按文字换选项（远程搜索）
    filter: ?bool = null,
    /// 显示展开按钮（默认显示）
    show_toggle: ?bool = null,
    /// 加载中：列表里是几行骨架
    loading: ?bool = null,
    /// 没有可选的项（也不在加载）时不弹出列表：只当带建议的输入框用时（Autocomplete）
    hide_empty: ?bool = null,
    /// 输入框里的文字放在这里（调用方要读、要清空时给）；不给时组件自己存
    input_text: ?*std.ArrayList(u8) = null,
    /// 自定义匹配：选项的文字、说明和输入的字 → 留不留；不写时是“文字或说明包含”（忽略大小写和重音）
    match: ?options.MatchFn = null,
};

pub const docs = .{
    .placeholder = "空的时候显示的提示",
    .clearable = "有内容时显示清空按钮（清空文字和选择）",
    .disabled = "不可用",
    .readonly = "只读：能聚焦、能看，不能输入、不能打开",
    .invalid = "校验未通过：危险色描边和焦点环",
    .variant = "样式：surface 表面色加描边（默认），soft 浅色底没有描边",
    .size = "字号档位，输入框和弹层随之缩放；inherit 跟着上下文",
    .radius = "圆角，默认 md",
    .icon = "前置图标",
    .empty = "没有选项时列表里的说明；输入了文字时默认“没有匹配的选项”",
    .allow_custom_value = "允许输入选项里没有的文字：失焦时保留，值变成 null、文字在 text 里",
    .filter = "按输入本地过滤（文字或说明包含输入的文字）；false 时调用方按文字换选项（远程搜索）",
    .show_toggle = "显示展开按钮（默认显示）；选项少、主要靠输入时可以去掉",
    .loading = "加载中：列表里是几行骨架",
    .hide_empty = "没有可选的项（也不在加载）时不弹出列表，不显示“没有匹配的选项”（Autocomplete 用）",
    .input_text = "输入框里的文字放在这里（调用方要读、要清空时给）；不给时组件自己存",
    .match = "自定义匹配（选项的文字、说明、输入的字 → 留不留）：按别名、前缀匹配时给；不写时文字或说明包含输入的字就留（忽略大小写和拉丁字母的重音）",
};

pub const managed = .{ .input = .{ .a11y = .{ .role, .label, .value_text, .expanded } } };
pub const sub = .{ .clear = button };
pub const Props = ui.PropsOf(@This());

const tf = text_field.recipe;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = tf.base.root,
        .icon = tf.base.icon,
        .input = blk: {
            var d = tf.base.input;
            d.a11y.role = .combobox;
            break :blk d;
        },
        .clear = tf.base.clear,
        // 展开箭头：次要色、可点；按下时焦点留在输入框（对面 pointerdown preventDefault）
        .toggle = blk: {
            var d = icon_mod.box;
            d.look.foreground = .text_muted;
            d.input.cursor = .pointer;
            d.input.focus_on_press = .off;
            break :blk d;
        },
        // 弹层同 Select：浮起的表面、竖排、裁掉溢出；按在上面焦点不动
        .panel = kit.select.recipe.base.panel,
        // 只给读屏的状态：绝对定位、没有大小、不接指针（名称在 a11y 上，节点文字留空）
        .status = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .role = .status, .live = .polite }, .raw = .{ .width_px = 0, .height_px = 0 } },
    },
    .variants = .{
        .variant = .{ .surface = .{}, .soft = .{ .root = tf.variants.variant.soft.root } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .readonly = .{ .@"true" = .{ .root = tf.variants.readonly.@"true".root } },
        .invalid = .{ .@"true" = .{ .root = tf.variants.invalid.@"true".root } },
    },
};

const State = struct {
    editor: text_field.Editor = .{},
    /// 没给 Own.input_text 时的文字
    own_text: std.ArrayList(u8) = .empty,
    open: bool = false,
    /// 用户在输入（按文字过滤）；选中、打开、失焦时回到 false
    typing: bool = false,
    /// 高亮的项（items 里的下标）
    active: ?usize = null,
    /// 上一帧的值的散列：变了（调用方改的）就把文字换成它的
    value_hash: ?u64 = null,
    pointer: [2]f32 = .{ -1, -1 },
    clear: u64 = 0,
    toggle: u64 = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.own_text.deinit(gpa);
    }
};

/// 这一帧的结果
pub const Result = struct {
    id: u64,
    /// 选择变了
    changed: bool = false,
    /// 用户改了输入的文字（远程搜索时按它发请求）
    text_changed: bool = false,
};

fn valueHash(comptime T: type, v: ?T) u64 {
    return options.hashValue(T, v orelse return 0);
}

pub fn combobox(g: *Gui, label: []const u8, value: anytype, items: []const Option(options.Value(@TypeOf(value))), o: Props) Result {
    const Sel = options.Single(@TypeOf(value));
    const T = Sel.T;
    var sel: Sel = .{ .value = value };
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const locked = disabled or readonly;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    const root = el.response();
    var res: Result = .{ .id = root.id };
    const s = g.state(State, root.id ^ 0xC0B0_0000, .{});
    const text = m.input_text orelse &s.own_text;
    const in = g.input();
    const a = g.core.arena();
    if (locked) s.open = false;

    const selected_label: []const u8 = if (sel.get()) |v| (if (options.indexOfValue(T, items, v)) |i| items[i].label else "") else "";
    const allow_custom = m.allow_custom_value orelse false;
    // 调用方改了值：文字跟着显示它的（正在输入时不打断；自由输入且没选时留着文字）
    const vh = valueHash(T, sel.get());
    if (s.value_hash == null or s.value_hash.? != vh) {
        if (!s.typing and (!allow_custom or sel.get() != null)) s.editor.set(g, text, selected_label);
        s.value_hash = vh;
    }

    const f = s.editor.update(g, text, .{ .disabled = disabled, .readonly = readonly, .up_down = false });
    const filter = m.filter orelse true;
    var order = options.displayOrderMatch(T, a, items, if (s.typing and filter) text.items else "", true, m.match);
    const first_enabled: ?usize = if (options.nearestEnabled(T, items, order, 0, 1)) |p| order[p] else null;
    // 打字：打开、按输入过滤、高亮第一项
    if (f.changed) {
        res.text_changed = true;
        s.typing = true;
        if (!readonly and f.focused) s.open = true;
        order = options.displayOrderMatch(T, a, items, if (filter) text.items else "", true, m.match);
        s.active = if (options.nearestEnabled(T, items, order, 0, 1)) |p| order[p] else null;
    }
    const Ops = struct {
        fn show(st: *State, its: []const Option(T), ord: []const usize, sl: *Sel) void {
            st.open = true;
            st.typing = false;
            const cur: ?usize = if (sl.get()) |v| options.indexOfValue(T, its, v) else null;
            st.active = if (cur != null and !its[cur.?].disabled) cur else if (options.nearestEnabled(T, its, ord, 0, 1)) |p| ord[p] else null;
        }
    };
    var picked: ?usize = null;
    if (f.focused and !locked) {
        if (!s.open) {
            if (in.arrow[1] != 0) {
                order = options.displayOrder(T, a, items, "");
                Ops.show(s, items, order, &sel);
            }
        } else {
            if (options.stepActive(T, items, order, s.active, @as(isize, in.arrow[1]) + @as(isize, in.page) * 8)) |i| s.active = i;
            if (f.enter and s.active != null) picked = s.active;
        }
        // 关着时 Esc 清空输入和选择（开着时是弹层接 Esc 关闭；hide_empty 时没有建议、列表没弹出来也算关着）
        if (s.open and (m.hide_empty orelse false) and order.len == 0 and !(m.loading orelse false)) s.open = false;
        if (!s.open and text.items.len > 0 and s.editor.input != 0 and g.core.takeEscape(s.editor.input)) {
            s.editor.set(g, text, "");
            sel.clear();
            s.typing = false;
            res.text_changed = true;
        }
    }
    // 展开按钮：开关列表，焦点给输入框
    if (!locked and in.clicked == s.toggle and s.toggle != 0) {
        if (s.open) s.open = false else {
            order = options.displayOrder(T, a, items, "");
            Ops.show(s, items, order, &sel);
        }
        g.core.requestFocus(s.editor.input);
    }
    // 清空：文字和选择
    if (!locked and in.clicked == s.clear and s.clear != 0) {
        s.editor.set(g, text, "");
        sel.clear();
        s.typing = false;
        res.text_changed = true;
        g.core.requestFocus(s.editor.input);
    }
    // 点在外壳的空白处：焦点交给输入区
    if (root.clicked and !f.focused and s.editor.input != 0) g.core.requestFocus(s.editor.input);
    if (picked) |i| pick(g, s, &sel, text, items[i]);
    // 失焦：关闭；文字不是选项时恢复（自由输入时留着文字、值变成 null）
    if (f.lost) {
        s.open = false;
        const now_label: []const u8 = if (sel.get()) |v| (if (options.indexOfValue(T, items, v)) |i| items[i].label else "") else "";
        if (allow_custom) {
            if (!std.mem.eql(u8, text.items, now_label)) sel.clear();
        } else if (text.items.len == 0) sel.clear() else s.editor.set(g, text, now_label);
        s.typing = false;
    }
    if (s.open and g.core.pressedOutside(&.{root.id})) s.open = false;
    // 列表是否真的弹出：hide_empty 时没有可选的项（也不在加载）就不弹
    const shown = s.open and (!(m.hide_empty orelse false) or order.len > 0 or (m.loading orelse false));

    // ─── 外壳 ───
    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    s.editor.leaf(g, el, .input, text.items, .{
        .placeholder = m.placeholder orelse "",
        .label = label,
        .invalid = m.invalid,
        .extra = .{ .a11y = .{ .expanded = if (shown) .yes else .no } },
    });
    s.clear = 0;
    if ((m.clearable orelse false) and text.items.len > 0 and !locked) {
        s.clear = g.clearButton(el.sub(.clear, .{ .size = .sm, .radius = .full })).id;
    }
    s.toggle = 0;
    if (m.show_toggle orelse true) {
        s.toggle = el.leafId(.toggle, "", null);
        el.node().flags.open = s.open;
        if (g.core.nodeById(s.toggle)) |n| n.vector = if (s.open) &kit.lucide.chevron_up else &kit.lucide.chevron_down;
    }

    // 打字过滤时读屏念结果数（同对面的 aria-live 区域）
    if (shown and s.typing and filter and text.items.len > 0 and !(m.loading orelse false)) {
        _ = g.core.key(0x57A7);
        el.leafWith(.status, "", &.{ .a11y = .{ .label = g.tf(.combobox_results, &.{g.core.fmt("{d}", .{order.len})}) } });
    }
    // ─── 弹层 ───
    if (shown) {
        const panel = placement.openDropdown(g, el, label, root.id);
        defer panel.close();
        if (g.core.takeEscape(panel.id())) s.open = false;
        const list = listbox.embedded(g, label);
        defer list.close();
        if (m.loading orelse false) {
            kit.skeleton.listRows(g, 3, 10.5);
        } else if (order.len == 0) {
            const msg = m.empty orelse if (s.typing and text.items.len > 0) g.t(.select_no_match) else g.t(.empty);
            g.empty(.{ .size = .sm, .no_icon = true, .title = msg }).end();
        } else {
            const moved = in.pointer[0] != s.pointer[0] or in.pointer[1] != s.pointer[1];
            var group: ?[]const u8 = null;
            for (order) |i| {
                const it = items[i];
                if (it.group) |gname| if (group == null or !std.mem.eql(u8, group.?, gname)) {
                    _ = g.core.key(0x6A0B_0000 + @as(u64, i));
                    list.leaf(.group_label, gname);
                    group = gname;
                };
                _ = g.core.key(@as(u64, i) + 1);
                const opt = listbox.optionRow(list, T, it, sel.isSelected(it.value), s.active != null and s.active.? == i, true);
                defer opt.close();
                if (!it.disabled and moved and in.hovered == opt.id()) s.active = i;
                if (!it.disabled and opt.response().clicked) {
                    pick(g, s, &sel, text, it);
                    g.core.requestFocus(s.editor.input);
                }
            }
        }
    }
    s.pointer = in.pointer;
    _ = first_enabled;
    el.reflectChildren();
    res.changed = sel.changed;
    return res;
}

/// 自动完成：带建议的输入框，值就是文字（`text`），列表只是建议（邮箱后缀、常用地址、供应商名称），选一项等于把它的文字填进来，
/// 不选也行。建在 Combobox 上（allow_custom_value、不显示展开按钮、hide_empty），参数、外观、主题同 Combobox（主题里写 combobox）。
/// items 是 `[]const kit.ListOption(T)`（label 是填进来的文字，说明、图标、分组照常显示）或字符串切片。返回值的 changed 是文字改了。对照 vue-tsx-pro Autocomplete。
///
///   _ = g.autocomplete("邮箱", &app.email, suggest(app.email.items), .{ .filter = false, .icon = &kit.lucide.mail });
///   _ = g.autocomplete("城市", &app.city, &[_][]const u8{ "杭州", "宁波" }, .{});
pub fn autocomplete(g: *Gui, label: []const u8, text: *std.ArrayList(u8), items: anytype, o: Props) Result {
    const E = std.meta.Elem(@TypeOf(items));
    const T = if (E == []const u8) []const u8 else @FieldType(E, "value");
    const opts: []const Option(T) = if (E == []const u8) blk: {
        const out = g.core.arena().alloc(Option(T), items.len) catch @panic("OOM");
        for (items, out) |it, *op| op.* = .{ .value = it, .label = it };
        break :blk out;
    } else items;
    // 选中的项只在组件里记着（调用方只关心文字）
    const Picked = struct { v: ?T = null };
    const picked = g.state(Picked, g.core.scopeId(std.hash.Wyhash.hash(0xA070, label)), .{});
    var p = o;
    p.allow_custom_value = true;
    p.show_toggle = false;
    p.hide_empty = true;
    p.input_text = text;
    const before = std.hash.Wyhash.hash(0, text.items);
    var r = combobox(g, label, &picked.v, opts, p);
    r.changed = std.hash.Wyhash.hash(0, text.items) != before;
    return r;
}

/// 选中一项：值、文字换成它的，关闭（再选已选的不取消）
fn pick(g: *Gui, s: *State, sel: anytype, text: *std.ArrayList(u8), it: anytype) void {
    sel.pick(it.value);
    s.editor.set(g, text, it.label);
    s.typing = false;
    s.open = false;
    s.value_hash = valueHash(@TypeOf(sel.*).T, sel.get());
}

// ───────────── 测试 ─────────────

const cities = [_]Option([]const u8){
    .{ .value = "bj", .label = "Beijing" },
    .{ .value = "sh", .label = "Shanghai" },
    .{ .value = "sz", .label = "Shenzhen" },
    .{ .value = "hz", .label = "Hangzhou" },
};

test "输入选择：匹配忽略重音、读屏念结果数；自定义匹配按开头算" {
    const places = [_]Option([]const u8){
        .{ .value = "c", .label = "Café du Monde" },
        .{ .value = "m", .label = "Montréal" },
        .{ .value = "z", .label = "Zürich" },
    };
    const Prefix = struct {
        fn match(label: []const u8, _: ?[]const u8, q: []const u8) bool {
            return label.len >= q.len and std.ascii.eqlIgnoreCase(label[0..q.len], q);
        }
    };
    const D = struct {
        place: ?[]const u8 = null,
        prefix: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.combobox("地点", &d.place, &places, .{ .match = if (d.prefix) Prefix.match else null });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 500 });
    const t = std.testing;
    try h.frame();
    try h.click(.{ .component = "combobox", .part = "input" });
    // “cafe”匹配“Café”，“montre”匹配“Montréal”
    try h.typeText("cafe");
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "listbox", .part = "option" }));
    const status = try h.get(.{ .component = "combobox", .part = "status" });
    try t.expectEqualStrings("1 个结果", status.node.props.a11y.label.?);
    try t.expect(status.node.props.a11y.live == .polite);
    // 默认是包含：“r”有 Montréal、Zürich 两个；换成开头匹配后“z”只有 Zürich
    try h.press(.select_all);
    try h.typeText("r");
    try h.frame();
    try t.expectEqual(@as(usize, 2), h.count(.{ .component = "listbox", .part = "option" }));
    d.prefix = true;
    try h.press(.select_all);
    try h.typeText("z");
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "listbox", .part = "option" }));
}

test "输入选择：打字打开并过滤、↓ 移动、Enter 选中并填字；失焦时不是选项的文字恢复；关着时 Esc 清空" {
    const D = struct {
        city: ?[]const u8 = null,
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            _ = g.combobox("城市", &d.city, &cities, .{ .input_text = &d.text });
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 500 });
    const t = std.testing;
    try h.frame();
    try h.click(.{ .component = "combobox", .part = "input" });
    try h.typeText("sh");
    try h.frame();
    // 包含 sh：Shanghai、Shenzhen
    try t.expectEqual(@as(usize, 2), h.count(.{ .component = "listbox", .part = "option" }));
    try h.press(.down);
    try h.press(.enter);
    try h.frame();
    try t.expectEqualStrings("sz", d.city.?);
    try t.expectEqualStrings("Shenzhen", d.text.items);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "listbox", .part = "option" }));
    // 改成不是选项的文字、失焦：恢复成 Shenzhen
    try h.typeText("x");
    try h.press(.tab);
    try h.frame();
    try t.expectEqualStrings("Shenzhen", d.text.items);
    try t.expectEqualStrings("sz", d.city.?);
    // 回到输入框，关着时 Esc：清空
    try h.click(.{ .component = "combobox", .part = "input" });
    try h.press(.escape);
    try h.frame();
    try t.expectEqual(@as(usize, 0), d.text.items.len);
    try t.expect(d.city == null);
}

test "自动完成：值就是文字；没有建议时不弹出、Esc 先算关着再清空；↓ Enter 把建议填进来；不选也保留；没有展开按钮" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        changes: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            if (g.autocomplete("城市", &d.text, &[_][]const u8{ "Hangzhou", "Ningbo", "Suzhou" }, .{}).changed) d.changes += 1;
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 500 });
    const t = std.testing;
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "combobox", .part = "toggle" }));
    try h.click(.{ .component = "combobox", .part = "input" });
    // 没有匹配的建议：不弹出
    try h.typeText("xyz");
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "combobox", .part = "panel" }));
    try t.expectEqualStrings("xyz", d.text.items);
    // Esc：列表没弹出来算关着，直接清空
    try h.press(.escape);
    try h.frame();
    try t.expectEqual(@as(usize, 0), d.text.items.len);
    // 打字有建议时弹出；↓ Enter 填进来
    try h.typeText("zhou");
    try h.frame();
    try t.expectEqual(@as(usize, 2), h.count(.{ .component = "listbox", .part = "option" }));
    try h.press(.down);
    try h.press(.enter);
    try h.frame();
    try t.expectEqualStrings("Suzhou", d.text.items);
    // 接着打字、失焦：保留输入的文字
    try h.typeText(" Park");
    try h.press(.tab);
    try h.frame();
    try t.expectEqualStrings("Suzhou Park", d.text.items);
    try t.expect(d.changes >= 3);
}

test "输入选择：自由输入失焦时保留文字、值为 null；点展开按钮打开全部选项" {
    const D = struct {
        city: ?[]const u8 = "bj",
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            _ = g.combobox("城市", &d.city, &cities, .{ .input_text = &d.text, .allow_custom_value = true });
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 500 });
    const t = std.testing;
    try h.frame();
    try t.expectEqualStrings("Beijing", d.text.items);
    try h.hover(.{ .component = "combobox", .part = "toggle" });
    try h.click(.{ .component = "combobox", .part = "toggle" });
    try h.frame();
    try t.expectEqual(@as(usize, 4), h.count(.{ .component = "listbox", .part = "option" }));
    try h.typeText("er");
    try h.press(.tab);
    try h.frame();
    try t.expectEqualStrings("Beijinger", d.text.items);
    try t.expect(d.city == null);
}
