//! 下拉选择（WAI-ARIA 的 select-only combobox）：点触发框弹出一列选项，选一个（select）或几个（multiSelect）。对照 vue-tsx-pro input/select/Select、ListPopover、Listbox。
//!
//!   const cities = [_]kit.ListOption([]const u8){ .{ .value = "bj", .label = "北京" }, .{ .value = "sh", .label = "上海" } };
//!   _ = g.select("城市", &app.city, &cities, .{ .placeholder = "选择城市", .clearable = true });   // city: ?[]const u8
//!   if (g.select("类型", &issue.kind, &kinds, .{}).changed) save();                               // kind: Kind（枚举）
//!   _ = g.select("供应商", &supplier, &suppliers, .{ .searchable = true });
//!   _ = g.multiSelect("标签", &issue.labels, &labels, .{ .clearable = true });                // labels: std.ArrayList([]const u8)
//!
//! 第一个参数是读屏名称（看得见的标签用 Field）。值是 `*T` 或 `*?T`：可空时没选显示占位文字、可以清空。
//! 选项是 `ListOption(T)`（值、文字、图标、说明、分组、不可用）；分组同对面：没有分组的在前，各组按第一次出现的顺序。
//!
//! 键盘同对面：关闭时 ↓ / Enter / 空格打开并高亮已选的项（没有时是第一项），↑ 打开并高亮最后一项，按字母直接选中以它开头的项；
//! 打开时 ↑↓、Home / End、Page Up / Down 移动（跳过不可用的、到头不绕），Enter / 空格选中并关闭，按字母高亮匹配的项，Esc、Tab 关闭。
//! 焦点一直在触发框上（选项和弹层设了 focus_on_press = off），高亮项随键盘滚进视野。
//! searchable 时弹层顶部是搜索框：打开后焦点在里面，输入按文字过滤（忽略 ASCII 大小写）并高亮第一个匹配的，↑↓、Enter 同上，
//! Esc 关闭并把焦点还给触发框；已选的项被过滤掉时触发框里照样显示它的文字。
//! 多选：选项是切换、弹层不关；已选的是触发框里一排可移除的标签（只给指针用，读屏从触发框的值里念全部），
//! 触发框上（或空的搜索框里）按 Backspace 移除最后一项；max_tag_count 只显示前几个，responsive_tags 排成一行按宽度放，
//! 其余收进“+N”；关着时按字母不选（同对面）。
//!
//! 外观同对面：触发框就是输入框的外壳（样式、尺寸、圆角、只读、出错一套，取自 text_field 的配方），右端下拉箭头，打开时朝上；
//! 弹层是浮起的表面（同菜单）、不窄于触发框、最高到视口剩余的空间（放不下翻到上方），列表内边距 xs、超出滚动；
//! 选项是一行（图标、文字与说明、已选的勾），高亮是浅底、已选是品牌色文字、不可用变淡；分组标题小一号、次要色。
//! 在 Field 里时沿用它的出错、不可用、只读；只读时能聚焦、能看，不能打开、不能清空。
//!
//! 和 vue-tsx-pro 的不同：值是任意类型的指针（对面是字符串值加 toOption）；高亮项没有 aria-activedescendant（读屏靠选项的 selected）。
//! 未做（记下）：标签移除的淡出动画、creatable、远程加载与分页（load）、自定义选项内容和触发框内容（renderValue）、
//! 拼音匹配、选项虚拟滚动、表单提交（name）、加载中的骨架行、原生下拉框（NativeSelect：桌面端用不上）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");
const button = @import("../base/button.zig");
const tag_mod = @import("../base/tag.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    icon,
    value,
    tags,
    tag,
    more,
    clear,
    chevron,
    panel,
    header,
    search,
    list,
    group_label,
    option,
    option_icon,
    option_content,
    option_label,
    option_description,
    check,
    pub const component = "select";
};

/// 一个选项（Select、以后的 Combobox、Listbox 共用，同对面的 ListboxOption）
pub fn Option(comptime T: type) type {
    return struct {
        value: T,
        label: []const u8,
        icon: ?*const ui.Vector = null,
        /// 文字下面的说明（小一号、次要色）
        description: ?[]const u8 = null,
        /// 分组名：同组的排在一起，组前有标题
        group: ?[]const u8 = null,
        disabled: bool = false,
    };
}

pub const Variant = text_field.Variant;
pub const Size = text_field.Size;
pub const Look = struct { variant: Variant = .surface, size: Size = .inherit, radius: ui.Radius = .md, readonly: bool = false, invalid: bool = false, responsive_tags: bool = false };

pub const Own = struct {
    placeholder: ?[]const u8 = null,
    clearable: ?bool = null,
    searchable: ?bool = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    variant: ?Variant = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 前置图标
    icon: ?*const ui.Vector = null,
    /// 没有选项时列表里的说明
    empty: ?[]const u8 = null,
    /// 多选：触发框里最多显示几个标签，其余收进“+N”
    max_tag_count: ?u32 = null,
    /// 多选：标签排成一行、按宽度放，放不下的收进“+N”
    responsive_tags: ?bool = null,
};

pub const docs = .{
    .placeholder = "没有选择时显示的文字，默认取语言包（请选择）",
    .clearable = "有选择时显示清空按钮（值是可空类型时）",
    .searchable = "弹出层顶部带搜索框，输入过滤选项：选项多（供应商、人员、件号）时用",
    .disabled = "不可用",
    .readonly = "只读：能聚焦、能看到已选的内容，不能打开、不能清空",
    .invalid = "校验未通过：危险色描边和焦点环",
    .variant = "样式：surface 表面色加描边（默认），soft 浅色底没有描边",
    .size = "字号档位，触发框和弹层随之缩放；inherit 跟着上下文",
    .radius = "圆角，默认 md",
    .icon = "前置图标",
    .empty = "没有选项时列表里的说明；搜索没有匹配时是“没有匹配的选项”",
    .max_tag_count = "多选：触发框里最多显示几个标签，其余收进“+N”",
    .responsive_tags = "多选：标签排成一行、按宽度放，放不下的收进“+N”",
};

/// 角色、名称、值、展开状态由组件管
pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .value_text, .expanded } } };
/// 清空按钮是 Button，搜索框是 TextField，多选的标签和“+N”是 Tag
pub const sub = .{ .clear = button, .search = text_field, .tag = tag_mod, .more = tag_mod };
pub const Props = ui.PropsOf(@This());

const tf = text_field.recipe;

/// 触发框：输入框的外壳，能聚焦、指针是手形（焦点环画在它自己身上）
const shell = blk: {
    var d = tf.base.root;
    d.input.cursor = .pointer;
    d.input.focusable = .on;
    d.a11y.role = .combobox;
    break :blk d;
};

/// 列表里的一行（同对面 itemStyles.row）：不能聚焦，按下时焦点留在触发框上
const row: ui.KitDiv = .{
    .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .width = .fill, .min_height = .control, .padding = .{ .y = .xs, .x = .sm } },
    .look = .{ .radius = .{ .all = .sm }, .foreground = .text },
    .text = .{ .line_height = .normal },
    .input = .{ .cursor = .pointer },
    .a11y = .{ .role = .option },
    .motion = .{ .transition = .colors, .duration = .fast },
    .states = .{ .selected = .{ .foreground = .accent_text }, .disabled = .{ .opacity = .disabled } },
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = shell,
        .icon = tf.base.icon,
        // 已选的文字：占满剩余宽度、单行、超出裁掉（同输入框的输入区）
        .value = .{ .layout = .{ .grow = .on, .min_width = .none, .padding = .{ .y = .xs }, .overflow = .clip }, .text = .{ .wrap = .off } },
        // 多选的一排标签：占剩下的宽度、换行；只给指针用（读屏看不到），按在上面焦点留在触发框
        .tags = .{
            .layout = .{ .direction = .row, .wrap = .on, .align_items = .center, .gap = .xs, .grow = .on, .min_width = .none, .padding = .{ .y = .xs } },
            .input = .{ .focus_on_press = .off },
            .a11y = .{ .hidden = .on },
        },
        .clear = tf.base.clear,
        .chevron = .{ .layout = icon_mod.box.layout, .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on } },
        // 弹层：浮起的表面（同菜单），竖排、裁掉溢出，里面的列表自己滚动；按在上面焦点不动
        .panel = .{
            .layout = .{ .layer = .overlay, .direction = .column, .overflow = .clip },
            .look = .{ .background = .surface_raised, .foreground = .text, .radius = .{ .all = .lg }, .shadow = .lg, .border = .{ .width = .xxs, .color = .border } },
            .text = .{ .weight = .regular, .family = .ui, .@"align" = .start, .line_height = .normal },
            .input = .{ .focus_on_press = .off },
            .motion = .{ .enter = .scale, .duration = .fast, .easing = .enter },
        },
        // 列表上方不滚动的一栏（搜索框）：内边距 xs、下边一条淡分隔线（同对面 listPopoverRecipe.header）
        .header = .{ .layout = .{ .direction = .column, .shrink = .off, .padding = .{ .all = .xs } }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } } },
        // 搜索框是浅色底的 TextField（对面 variant soft）
        .search = .{},
        .list = .{
            .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .overflow = .scroll_y, .padding = .{ .all = .xs } },
            .a11y = .{ .role = .listbox },
        },
        // 分组标题：小一号、次要色、中等字重（组名只是视觉上的，读屏不念）
        .group_label = .{ .layout = .{ .padding = .{ .top = .sm, .bottom = .xs, .x = .sm } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm, .weight = .medium }, .a11y = .{ .hidden = .on } },
        .option = row,
        .option_icon = icon_mod.box,
        .option_content = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none } },
        .option_label = .{ .layout = .{ .min_width = .none, .overflow = .clip }, .text = .{ .wrap = .off } },
        .option_description = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        // 已选的勾：没选中时只占位
        .check = icon_mod.box,
    },
    .variants = .{
        .variant = .{ .surface = .{}, .soft = .{ .root = tf.variants.variant.soft.root } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .readonly = .{ .@"true" = .{ .root = tf.variants.readonly.@"true".root } },
        .invalid = .{ .@"true" = .{ .root = tf.variants.invalid.@"true".root } },
        // 按宽度放：一行、裁掉溢出（收起的标签移出文档流，内核里绝对定位总是相对父节点）
        .responsive_tags = .{ .@"true" = .{ .tags = .{ .layout = .{ .wrap = .off, .overflow = .clip } } } },
    },
};

const Self = @This();

/// 值指针 P（`*T` 或 `*?T`）里的 T
pub fn Value(comptime P: type) type {
    const C = @typeInfo(P).pointer.child;
    return switch (@typeInfo(C)) {
        .optional => |o| o.child,
        else => C,
    };
}

fn eql(comptime T: type, a: T, b: T) bool {
    if (T == []const u8) return std.mem.eql(u8, a, b);
    return std.meta.eql(a, b);
}

/// 按字母跳转：停手超过这么久（秒）重新开始攒字（同 React Aria 的 typeahead）
const typeahead_reset = 1.0;

/// 跨帧的状态（按触发框存）
const State = struct {
    open: bool = false,
    /// 高亮的项（items 里的下标）
    active: ?usize = null,
    /// 下一次有位置时把高亮项滚进视野
    reveal: bool = false,
    /// 打开后把焦点交给搜索框（弹层建好后）
    focus_search: bool = false,
    /// 上一帧焦点在弹层里（搜索框）
    focus_in_panel: bool = false,
    /// 上一帧焦点在触发框或弹层里（移出去了：Tab 关闭）
    focus_inside: bool = false,
    /// 上一帧空格按着触发框（松开时的点击是键盘点的）
    key_press: bool = false,
    /// 上一帧的指针位置：指针动了才按悬停改高亮（同对面的 pointermove）
    pointer: [2]f32 = .{ -1, -1 },
    /// 按字母跳转攒的字
    typed: [32]u8 = undefined,
    typed_len: u8 = 0,
    typed_at: f64 = 0,
    /// 搜索词
    search: std.ArrayList(u8) = .empty,
    /// 上一帧列表、清空按钮、高亮的那一行的 id
    list: u64 = 0,
    clear: u64 = 0,
    active_row: u64 = 0,
    /// 多选：上一帧那排标签、各标签（按已选的顺序）、“+N”的 id，标签间距（物理像素）：按宽度收起时用
    tags_row: u64 = 0,
    tag_ids: std.ArrayList(u64) = .empty,
    more_id: u64 = 0,
    tag_gap: f32 = 4,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.search.deinit(gpa);
        s.tag_ids.deinit(gpa);
    }
};

/// 显示顺序：搜索词过滤后，没有分组的在前、各组按第一次出现的顺序、组内保持原顺序（同对面 list-state 的 grouped）
fn displayOrder(comptime T: type, a: std.mem.Allocator, items: []const Option(T), query: []const u8) []usize {
    var shown: std.ArrayList(usize) = .empty;
    for (items, 0..) |it, i| {
        if (query.len == 0 or std.ascii.findIgnoreCase(it.label, query) != null) shown.append(a, i) catch @panic("OOM");
    }
    var out = std.ArrayList(usize).initCapacity(a, shown.items.len) catch @panic("OOM");
    for (shown.items) |i| if (items[i].group == null) out.appendAssumeCapacity(i);
    var k: usize = 0;
    while (k < shown.items.len) : (k += 1) {
        const g = items[shown.items[k]].group orelse continue;
        // 这一组第一次出现时把整组接上
        const first = for (shown.items[0..k]) |j| {
            if (items[j].group) |h| if (std.mem.eql(u8, g, h)) break false;
        } else true;
        if (!first) continue;
        for (shown.items[k..]) |j| if (items[j].group) |h| if (std.mem.eql(u8, g, h)) out.appendAssumeCapacity(j);
    }
    return out.items;
}

/// 不可用的跳过：从位置 at 起朝 dir 找第一个可用的（找不到再朝反方向）
fn nearestEnabled(comptime T: type, items: []const Option(T), order: []const usize, at: usize, dir: i2) ?usize {
    if (order.len == 0) return null;
    var p: isize = @intCast(@min(at, order.len - 1));
    const d: isize = if (dir < 0) -1 else 1;
    for (0..2) |pass| {
        var q = p;
        const step = if (pass == 0) d else -d;
        while (q >= 0 and q < order.len) : (q += step) if (!items[order[@intCast(q)]].disabled) return @intCast(q);
        p = @intCast(@min(at, order.len - 1));
    }
    return null;
}

fn positionOf(order: []const usize, item: ?usize) ?usize {
    const i = item orelse return null;
    return std.mem.findScalar(usize, order, i);
}

/// 单选的选择模型：值是 `*T` 或 `*?T`
fn Single(comptime P: type) type {
    return struct {
        value: P,
        changed: bool = false,
        pub const T = Value(P);
        pub const multiple = false;
        pub const optional = @typeInfo(@typeInfo(P).pointer.child) == .optional;
        const S = @This();
        fn get(s: *const S) ?T {
            return s.value.*;
        }
        fn count(s: *const S) usize {
            return @intFromBool(s.get() != null);
        }
        fn at(s: *const S, _: usize) T {
            return s.get().?;
        }
        fn isSelected(s: *const S, v: T) bool {
            return if (s.get()) |x| eql(T, v, x) else false;
        }
        /// 再选已选的一项不取消（同原生 select；要清空用清空按钮）
        fn pick(s: *S, v: T) void {
            if (s.isSelected(v)) return;
            s.value.* = v;
            s.changed = true;
        }
        fn clear(s: *S) void {
            if (optional and s.get() != null) {
                s.value.* = null;
                s.changed = true;
            }
        }
        fn removeAt(_: *S, _: usize) void {}
    };
}

/// 多选的选择模型：已选的值按选中的顺序放在调用方的列表里
fn Many(comptime E: type) type {
    return struct {
        list: *std.ArrayList(E),
        gpa: std.mem.Allocator,
        changed: bool = false,
        pub const T = E;
        pub const multiple = true;
        pub const optional = true;
        const S = @This();
        fn count(s: *const S) usize {
            return s.list.items.len;
        }
        fn at(s: *const S, k: usize) T {
            return s.list.items[k];
        }
        fn find(s: *const S, v: T) ?usize {
            for (s.list.items, 0..) |x, k| if (eql(T, v, x)) return k;
            return null;
        }
        fn isSelected(s: *const S, v: T) bool {
            return s.find(v) != null;
        }
        /// 切换：已选的取消、没选的加在末尾
        fn pick(s: *S, v: T) void {
            if (s.find(v)) |k| _ = s.list.orderedRemove(k) else s.list.append(s.gpa, v) catch @panic("OOM");
            s.changed = true;
        }
        fn clear(s: *S) void {
            if (s.list.items.len == 0) return;
            s.list.clearRetainingCapacity();
            s.changed = true;
        }
        fn removeAt(s: *S, k: usize) void {
            _ = s.list.orderedRemove(k);
            s.changed = true;
        }
    };
}

pub fn select(g: *Gui, label: []const u8, value: anytype, items: []const Option(Value(@TypeOf(value))), o: Props) ui.Response {
    var sel: Single(@TypeOf(value)) = .{ .value = value };
    return run(g, label, &sel, items, o);
}

/// 多选：已选的值按选中的顺序放在 list 里（用界面的分配器增删），触发框里是一排可移除的标签。
///
///   _ = g.multiSelect("标签", &issue.labels, &labels, .{ .clearable = true });
///   _ = g.multiSelect("抄送", &cc, &people, .{ .responsive_tags = true, .searchable = true });
pub fn multiSelect(g: *Gui, label: []const u8, list: anytype, items: []const Option(@typeInfo(@typeInfo(@TypeOf(list)).pointer.child.Slice).pointer.child), o: Props) ui.Response {
    var sel: Many(@typeInfo(@typeInfo(@TypeOf(list)).pointer.child.Slice).pointer.child) = .{ .list = list, .gpa = g.gpa() };
    return run(g, label, &sel, items, o);
}

fn indexOfValue(comptime T: type, items: []const Option(T), v: T) ?usize {
    for (items, 0..) |it, i| if (eql(T, it.value, v)) return i;
    return null;
}

/// 按宽度收起的标签：按上一帧各标签和“+N”的宽度，算这一行放得下几个（至少一个；数量变了先全排一帧量宽度）
fn fitTags(g: *Gui, s: *State, n: usize) usize {
    if (s.tag_ids.items.len != n) return n;
    const row_rect = g.core.lastRect(s.tags_row) orelse return n;
    const more_w = if (g.core.lastRect(s.more_id)) |rr| rr[2] else 0;
    const gap = s.tag_gap;
    var total: f32 = 0;
    var k: usize = 0;
    while (k < n) : (k += 1) {
        const w = (g.core.lastRect(s.tag_ids.items[k]) orelse return n)[2];
        const next = total + (if (k > 0) gap else 0) + w;
        const rest: f32 = if (k + 1 < n) gap + more_w else 0;
        if (next + rest > row_rect[2] + 0.5) break;
        total = next;
    }
    return @max(k, 1);
}

fn run(g: *Gui, label: []const u8, sel: anytype, items: []const Option(@TypeOf(sel.*).T), o: Props) ui.Response {
    const Sel = @TypeOf(sel.*);
    const T = Sel.T;
    var m = g.resolve(@This(), o);
    const fs = field_mod.stateOf(g);
    if (m.invalid == null and fs.invalid) m.invalid = true;
    const disabled = m.disabled orelse fs.disabled;
    const readonly = m.readonly orelse fs.readonly;
    if (m.readonly == null and readonly) m.readonly = true;
    const searchable = m.searchable orelse false;
    const responsive = Sel.multiple and (m.responsive_tags orelse false);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    var r = el.response();
    const s = g.state(State, r.id ^ 0x5E1E_C700, .{});
    const in = g.input();
    const a = g.core.arena();
    const locked = disabled or readonly;
    if (locked) s.open = false;

    var order = displayOrder(T, a, items, if (s.open and searchable) s.search.items else "");
    // 已选的项里显示顺序最靠前的：打开时高亮它、关着按字母从它往后找
    const first_selected: ?usize = for (order) |i| {
        if (sel.isSelected(items[i].value)) break i;
    } else null;

    const kb_click = r.clicked and (in.flash == r.id or s.key_press);
    s.key_press = in.press_keyboard and in.pressed == r.id;
    const focus_root = in.focused == r.id and r.id != 0;
    // 键盘在列表上：焦点在触发框上，或打开时在弹层里（搜索框）
    const kb = !locked and (focus_root or (s.open and s.focus_in_panel and in.focused != 0));

    const Ops = struct {
        fn show(st: *State, its: []const Option(T), ord: []const usize, current: ?usize, last: bool, search: bool) void {
            st.open = true;
            st.search.clearRetainingCapacity();
            st.active = if (current != null and !its[current.?].disabled) current else if (nearestEnabled(T, its, ord, if (last) ord.len else 0, if (last) -1 else 1)) |p| ord[p] else null;
            st.reveal = true;
            st.focus_search = search;
            st.typed_len = 0;
        }
    };

    // 清空（可空的值、多选）
    if (Sel.optional and !locked and in.clicked == s.clear and s.clear != 0) {
        sel.clear();
        g.core.requestFocus(r.id);
    }
    // 点触发框：关着就打开；开着时指针点是关闭、键盘（Enter / 空格）是选中高亮项
    var picked: ?usize = null;
    if (r.clicked and !locked) {
        if (!s.open) {
            Ops.show(s, items, order, first_selected, false, searchable);
        } else if (kb_click and s.active != null) {
            picked = s.active;
        } else s.open = false;
    }
    if (kb) {
        const now = in.time;
        // 多选：触发框上（或空的搜索框里）按 Backspace 移除最后一项
        if (Sel.multiple and (focus_root or s.search.items.len == 0) and sel.count() > 0) for (in.edits) |e| {
            if (e.key == .backspace) {
                sel.removeAt(sel.count() - 1);
                break;
            }
        };
        if (!s.open) {
            if (in.arrow[1] != 0) Ops.show(s, items, order, first_selected, in.arrow[1] < 0 and first_selected == null, searchable);
        } else {
            var step: isize = in.arrow[1];
            if (in.page != 0) {
                // 一页：列表上一帧放得下几行
                var per: isize = 10;
                if (g.core.lastRect(s.list)) |lr| if (g.core.lastRect(s.active_row)) |orect| if (orect[3] > 0) {
                    per = @max(1, @as(isize, @intFromFloat(@floor(lr[3] / orect[3]))) - 1);
                };
                step += in.page * per;
            }
            if (focus_root) for (in.edits) |e| switch (e.key) {
                .home => step = -@as(isize, @intCast(order.len)) - 1,
                .end => step = @as(isize, @intCast(order.len)) + 1,
                else => {},
            };
            if (step != 0) {
                const cur = positionOf(order, s.active);
                const target: isize = if (cur) |c| @as(isize, @intCast(c)) + step else if (step > 0) step - 1 else @as(isize, @intCast(order.len)) + step;
                const clamped: usize = @intCast(std.math.clamp(target, 0, @max(@as(isize, @intCast(order.len)) - 1, 0)));
                if (nearestEnabled(T, items, order, clamped, if (step > 0) 1 else -1)) |p| s.active = order[p];
                s.reveal = true;
            }
            // 搜索框里的 Enter（触发框上的 Enter / 空格是上面的键盘点击）
            if (!focus_root and in.enter and s.active != null) picked = s.active;
        }
        // 按字母跳转（搜索框里打字是搜索）：开着时高亮；关着时单选直接选中（同原生 select），多选不动
        if (focus_root and in.typed.len > 0 and (s.open or !Sel.multiple) and !(s.typed_len == 0 and std.mem.eql(u8, in.typed, " "))) {
            if (now - s.typed_at > typeahead_reset) s.typed_len = 0;
            s.typed_at = now;
            const n = @min(in.typed.len, s.typed.len - s.typed_len);
            @memcpy(s.typed[s.typed_len..][0..n], in.typed[0..n]);
            s.typed_len += @intCast(n);
            // 同一个字重复按（含只按了一个）：按这一个字从下一项开始找，在同一个字母开头的项间轮换（同原生 select）
            const all_typed = s.typed[0..s.typed_len];
            const repeated = n > 0 and all_typed.len % n == 0 and for (0..all_typed.len / n) |k| {
                if (!std.mem.eql(u8, all_typed[k * n ..][0..n], in.typed[0..n])) break false;
            } else true;
            const word = if (repeated) all_typed[0..n] else all_typed;
            const cur = positionOf(order, if (s.open) s.active else first_selected);
            const start = if (cur) |c| (if (repeated) c + 1 else c) else 0;
            for (0..order.len) |k| {
                const idx = order[(start + k) % order.len];
                const it = items[idx];
                if (!it.disabled and std.ascii.startsWithIgnoreCase(it.label, word)) {
                    if (s.open) {
                        s.active = idx;
                        s.reveal = true;
                    } else sel.pick(it.value);
                    break;
                }
            }
        }
    }
    if (picked) |i| choose(g, s, sel, items[i].value, r.id);
    // 点在外面关闭（弹层是触发框的子树）
    if (s.open and g.core.pressedOutside(&.{r.id})) s.open = false;

    // ─── 触发框 ───
    const n_sel = sel.count();
    {
        // 读屏的值：已选的全部文字（多选用顿号连起来，同对面 selectSummary）
        var summary: std.ArrayList(u8) = .empty;
        for (0..n_sel) |k| if (indexOfValue(T, items, sel.at(k))) |i| {
            if (summary.items.len > 0) summary.appendSlice(a, g.t(.list_separator)) catch @panic("OOM");
            summary.appendSlice(a, items[i].label) catch @panic("OOM");
        };
        var p: ui.KitDiv = .{ .a11y = .{ .label = label, .value_text = summary.items, .expanded = if (s.open) .yes else .no } };
        el.patchRoot(&p);
        var f = el.node().flags;
        f.open = s.open;
        el.setFlags(f);
    }
    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    if (Sel.multiple and n_sel > 0) {
        tags(g, el, s, sel, items, m, locked, responsive);
    } else if (n_sel > 0 and indexOfValue(T, items, sel.at(0)) != null) {
        el.leaf(.value, items[indexOfValue(T, items, sel.at(0)).?].label);
    } else el.leafWith(.value, m.placeholder orelse g.t(.select_placeholder), &.{ .look = .{ .foreground = .text_muted } });
    s.clear = 0;
    if (Sel.optional and (m.clearable orelse false) and sel.count() > 0 and !locked) {
        s.clear = g.clearButton(el.sub(.clear, .{ .size = .sm, .radius = .full })).id;
        if (in.hovered == s.clear) el.node().flags.hovered = true;
    }
    el.vectorLeaf(.chevron, if (s.open) &kit.lucide.chevron_up else &kit.lucide.chevron_down, null);

    // ─── 弹层 ───
    if (s.open) {
        // 固定的 key：触发框里的孩子（标签、清空按钮）数量变了，弹层和选项的 id 也不变（按下、松开要落在同一个 id 上）
        _ = g.core.key(0x9A4E);
        const panel = el.child(.panel, label);
        defer panel.close();
        // 不窄于触发框；最高到视口里上下更宽裕的一侧（放不下时浮层翻到上方；离锚点 6、离视口边缘 8，同 ui/arrange.zig 的 place）
        if (g.core.lastRect(r.id)) |rect| {
            const md = g.core.media;
            const below = md.viewport_px[1] - (rect[1] + rect[3]);
            const room = @max(below, rect[1]) - 14 * md.scale;
            panel.patchRoot(&.{ .raw = .{ .min_width_px = rect[2] / md.scale, .max_height_px = if (std.math.isFinite(room)) @max(room / md.scale, 80) else null } });
        }
        if (g.core.takeEscape(panel.id())) {
            s.open = false;
            g.core.requestFocus(r.id);
        }
        if (searchable) {
            _ = g.core.key(0x5EA);
            const header = panel.child(.header, "");
            defer header.close();
            if (s.focus_search) {
                g.core.focusFirstIn(header.id());
                s.focus_search = false;
            }
            const sr = g.searchField(&s.search, panel.sub(.search, .{ .variant = .soft }));
            if (sr.changed) {
                order = displayOrder(T, a, items, s.search.items);
                s.active = if (nearestEnabled(T, items, order, 0, 1)) |p| order[p] else null;
                s.reveal = true;
            }
        }
        _ = g.core.key(0x115);
        const list = panel.child(.list, label);
        defer list.close();
        list.patchRoot(&.{ .a11y = .{ .label = label } });
        s.list = list.id();
        if (order.len == 0) {
            const msg = if (s.search.items.len > 0) g.t(.select_no_match) else m.empty orelse g.t(.empty);
            g.empty(.{ .size = .sm, .title = msg }).end();
        }
        // 先建各行，指针动了就按悬停改高亮，最后给高亮的那一行加底色
        const rows = a.alloc(ui.El(Self), order.len) catch @panic("OOM");
        const moved = in.pointer[0] != s.pointer[0] or in.pointer[1] != s.pointer[1];
        s.pointer = in.pointer;
        var group: ?[]const u8 = null;
        for (order, 0..) |i, k| {
            const it = items[i];
            if (it.group) |gname| if (group == null or !std.mem.eql(u8, group.?, gname)) {
                _ = g.core.key(0x6A0B_0000 + @as(u64, i));
                list.leaf(.group_label, gname);
                group = gname;
            };
            _ = g.core.key(@as(u64, i) + 1);
            const opt = list.child(.option, it.label);
            defer opt.close();
            rows[k] = opt;
            const on = sel.isSelected(it.value);
            opt.patchRoot(&.{ .a11y = .{ .label = it.label, .selected = if (on) .yes else .no } });
            opt.setDisabled(it.disabled);
            var f = opt.node().flags;
            f.selected = on;
            opt.setFlags(f);
            if (!it.disabled and moved and in.hovered == opt.id()) s.active = i;
            if (opt.response().clicked) choose(g, s, sel, it.value, r.id);
            if (it.icon) |v| opt.vectorLeaf(.option_icon, v, null);
            {
                const content = opt.child(.option_content, "");
                defer content.close();
                content.leaf(.option_label, it.label);
                if (it.description) |d| content.leaf(.option_description, d);
            }
            opt.vectorLeaf(.check, &kit.lucide.check, if (on) null else &.{ .look = .{ .opacity = .hidden } });
        }
        s.active_row = 0;
        if (positionOf(order, s.active)) |k| {
            rows[k].patchRoot(&.{ .look = .{ .background = .fill_hover } });
            s.active_row = rows[k].id();
        }
        // 高亮项滚进视野（按上一帧的位置；还没排过版就等下一帧）
        if (s.reveal) if (positionOf(order, s.active)) |k| {
            if (g.core.lastRect(list.id())) |lr| if (g.core.lastRect(rows[k].id())) |orect| {
                const pad = 4 * g.core.media.scale;
                const top = lr[1] + pad;
                const bottom = lr[1] + lr[3] - pad;
                if (orect[1] < top) g.core.scrollBy(list.id(), 0, orect[1] - top) else if (orect[1] + orect[3] > bottom) g.core.scrollBy(list.id(), 0, orect[1] + orect[3] - bottom);
                s.reveal = false;
            };
        } else {
            s.reveal = false;
        };
    }
    // 焦点从触发框和弹层里移出去了（Tab）就关掉
    const inside = in.focused != 0 and el.contains(in.focused);
    if (s.open and s.focus_inside and !inside) s.open = false;
    s.focus_inside = inside;
    s.focus_in_panel = inside and !focus_root;
    if (sel.changed) r.changed = true;
    return r;
}

const TagParts = @typeInfo(@typeInfo(@FieldType(tag_mod.Props, "parts")).optional.child).pointer.child;
/// 标签的移除按钮不进 Tab 顺序；收起的标签里的按钮也点不到
const tag_parts: TagParts = .{ .remove = .{ .input = .{ .tab_stop = .skip } } };
const tag_parts_hidden: TagParts = .{ .remove = .{ .input = .{ .tab_stop = .skip, .passthrough = .on } } };

/// 选中一项：单选随后关闭并把焦点还给触发框；多选是切换、弹层开着（常连续勾几项）
fn choose(g: *Gui, s: *State, sel: anytype, v: @TypeOf(sel.*).T, root: u64) void {
    sel.pick(v);
    if (!@TypeOf(sel.*).multiple) {
        s.open = false;
        g.core.requestFocus(root);
    }
}

/// 多选的已选标签：只给指针用（读屏从触发框的值里念全部，键盘在列表里取消勾选或按 Backspace）；
/// 移除按钮不进 Tab 顺序、按下不抢焦点。max_tag_count 只显示前几个，responsive_tags 排成一行按宽度放，其余收进“+N”。
/// 按宽度放时收起的标签和没有收起时的“+N”仍然排版（移出文档流、看不见、点不到），下一帧拿它们的宽度重算
fn tags(g: *Gui, el: ui.El(Self), s: *State, sel: anytype, items: []const Option(@TypeOf(sel.*).T), m: Props, locked: bool, responsive: bool) void {
    const T = @TypeOf(sel.*).T;
    const n = sel.count();
    _ = g.core.key(0x7A65);
    const row_el = el.child(.tags, "");
    defer row_el.close();
    s.tags_row = row_el.id();
    var shown = n;
    if (m.max_tag_count) |c| shown = @min(n, c);
    if (responsive) {
        // 间距按上一帧前两个标签的位置量（都在文档流里时）
        if (s.tag_ids.items.len >= 2) if (g.core.lastRect(s.tag_ids.items[0])) |r0| if (g.core.lastRect(s.tag_ids.items[1])) |r1| {
            const gap = r1[0] - (r0[0] + r0[2]);
            if (gap > 0 and gap < 4 * r0[3]) s.tag_gap = gap;
        };
        shown = fitTags(g, s, n);
        // 数量变了：这一帧全排量宽度，下一帧再收起
        if (s.tag_ids.items.len != n) g.core.wakeAt(g.input().time);
    }
    s.tag_ids.resize(g.gpa(), n) catch @panic("OOM");
    var removed: ?usize = null;
    for (0..n) |k| {
        s.tag_ids.items[k] = 0;
        const idx = indexOfValue(T, items, sel.at(k)) orelse continue;
        const hidden = k >= shown;
        if (hidden and !responsive) continue;
        _ = g.core.key(0x7A6_0000 + @as(u64, idx));
        var p = el.sub(.tag, .{ .size = .sm, .variant = .soft, .removable = !locked, .parts = if (hidden) &tag_parts_hidden else &tag_parts });
        if (hidden) {
            p.layout.position = .absolute;
            p.look.opacity = .hidden;
            p.input.passthrough = .on;
        }
        const res = g.tag(items[idx].label, p);
        s.tag_ids.items[k] = res.response.id;
        if (res.removed and !hidden) removed = k;
    }
    const rest = n - shown;
    s.more_id = 0;
    if (responsive or rest > 0) {
        _ = g.core.key(0x7A65_0000);
        var p = el.sub(.more, .{ .size = .sm, .variant = .soft });
        if (rest == 0) {
            p.layout.position = .absolute;
            p.look.opacity = .hidden;
        }
        s.more_id = g.tag(g.fmt("+{d}", .{@max(rest, 1)}), p).response.id;
    }
    if (removed) |k| sel.removeAt(k);
}

// ───────────── 测试 ─────────────

const Kind = enum { bug, feature, chore, question };
const kinds = [_]Option(Kind){
    .{ .value = .bug, .label = "缺陷" },
    .{ .value = .feature, .label = "需求" },
    .{ .value = .chore, .label = "杂项", .group = "其他" },
    .{ .value = .question, .label = "咨询", .disabled = true },
};
const cities = [_]Option([]const u8){
    .{ .value = "bj", .label = "Beijing" },
    .{ .value = "sh", .label = "Shanghai" },
    .{ .value = "sz", .label = "Shenzhen" },
    .{ .value = "gz", .label = "Guangzhou" },
};

const Demo = struct {
    kind: Kind = .feature,
    city: ?[]const u8 = null,
    changes: u32 = 0,
    fn build(g: *Gui, d: *Demo) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md }, .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
        defer col.end();
        if (g.select("类型", &d.kind, &kinds, .{}).changed) d.changes += 1;
        _ = g.select("城市", &d.city, &cities, .{ .searchable = true, .clearable = true, .placeholder = "选择城市" });
        _ = g.button("别处", .{});
    }
};

fn harness(g: *Gui, d: *Demo) ui.Harness(Gui, *Demo) {
    return .init(g, d, Demo.build, .{ .width = 500, .height = 600 });
}

test "下拉选择：点触发框打开、弹层与它同宽贴在下方；点选项选中并关闭，焦点一直在触发框上；分组的排在后面" {
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    const trig = try h.get(.{ .component = "select", .part = "root" });
    const trig_id = trig.id();
    try std.testing.expectEqual(ui.Role.combobox, trig.node.props.a11y.role);
    try std.testing.expectEqualStrings("需求", trig.node.props.a11y.value_text.?);
    try h.click(.{ .component = "select", .part = "root" });
    try h.frame();
    const panel = try h.get(.{ .component = "select", .part = "panel" });
    try std.testing.expectApproxEqAbs(trig.box.x, panel.box.x, 1);
    try std.testing.expectApproxEqAbs(trig.box.w, panel.box.w, 1);
    try std.testing.expect(panel.box.y >= trig.box.y + trig.box.h);
    try std.testing.expectEqual(trig_id, h.input.focused);
    // 已选的是品牌色、带勾；分组的“杂项”排在不分组的后面、前面有组名
    const opts = try h.all(.{ .component = "select", .part = "option" });
    try std.testing.expectEqual(@as(usize, 4), opts.len);
    try std.testing.expectEqualStrings("咨询", opts[2].node.text);
    try std.testing.expectEqualStrings("杂项", opts[3].node.text);
    try std.testing.expectEqual(ui.Tri.yes, opts[1].node.props.a11y.selected);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "select", .part = "group_label", .text = "其他" }));
    // 点“缺陷”：选中、关闭、焦点还在触发框上
    try h.click(.{ .component = "select", .part = "option", .text = "缺陷" });
    try std.testing.expectEqual(Kind.bug, d.kind);
    try std.testing.expectEqual(@as(u32, 1), d.changes);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "select", .part = "panel" }));
    try std.testing.expectEqual(trig_id, h.input.focused);
    // 不可用的项点了不选
    try h.click(.{ .component = "select", .part = "root" });
    try h.click(.{ .component = "select", .part = "option", .text = "咨询" });
    try std.testing.expectEqual(Kind.bug, d.kind);
    // 点外面关闭
    try h.click(.{ .component = "button", .text = "别处" });
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "select", .part = "panel" }));
}

test "下拉选择：↓ 打开并高亮已选的、↑↓ 跳过不可用的、Enter 选中关闭；Esc 关闭；关着时按字母直接选中" {
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.press(.tab);
    try h.press(.down);
    try h.frame();
    const highlighted = struct {
        fn f(hh: anytype) ![]const u8 {
            for (try hh.all(.{ .component = "select", .part = "option" })) |o| if (o.node.props.look.background == .fill_hover) return o.node.text;
            return "";
        }
    }.f;
    try std.testing.expectEqualStrings("需求", try highlighted(&h));
    // ↓：“咨询”不可用，跳到“杂项”；再 ↓ 到头不绕
    try h.press(.down);
    try std.testing.expectEqualStrings("杂项", try highlighted(&h));
    try h.press(.down);
    try std.testing.expectEqualStrings("杂项", try highlighted(&h));
    try h.press(.home);
    try std.testing.expectEqualStrings("缺陷", try highlighted(&h));
    try h.press(.enter);
    try std.testing.expectEqual(Kind.bug, d.kind);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "select", .part = "panel" }));
    // 空格打开、Esc 关闭，焦点还在触发框上
    try h.press(.space);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "select", .part = "panel" }));
    try h.press(.escape);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "select", .part = "panel" }));
    try std.testing.expectEqual((try h.get(.{ .component = "select", .part = "root" })).id(), h.input.focused);
    // 下一个下拉框（城市）关着时按字母：S 选中 Shanghai，再按 S 轮到 Shenzhen
    try h.press(.tab);
    try h.typeText("s");
    try std.testing.expectEqualStrings("sh", d.city.?);
    try h.typeText("s");
    try std.testing.expectEqualStrings("sz", d.city.?);
}

test "下拉选择：searchable 打开后焦点在搜索框、输入过滤并高亮第一个匹配的、Enter 选中；清空按钮清掉" {
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try std.testing.expectEqualStrings("选择城市", (try h.get(.{ .component = "select", .part = "value", .nth = 1 })).node.text);
    try h.click(.{ .component = "select", .part = "root", .nth = 1 });
    try h.frame();
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "text_field", .part = "input" })).id(), h.input.focused);
    try h.typeText("zh");
    try h.frame();
    const opts = try h.all(.{ .component = "select", .part = "option" });
    try std.testing.expectEqual(@as(usize, 2), opts.len);
    try h.press(.down);
    try h.press(.enter);
    try std.testing.expectEqualStrings("gz", d.city.?);
    try h.frame();
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "select", .part = "panel" }));
    try std.testing.expectEqual((try h.get(.{ .component = "select", .part = "root", .nth = 1 })).id(), h.input.focused);
    try h.click(.{ .component = "button", .text = "清空" });
    try std.testing.expect(d.city == null);
}

const Multi = struct {
    picked: std.ArrayList([]const u8) = .empty,
    max: ?u32 = null,
    responsive: bool = false,
    fn build(g: *Gui, d: *Multi) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .width = .fill }, .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
        defer col.end();
        _ = g.multiSelect("城市", &d.picked, &cities, .{ .clearable = true, .max_tag_count = d.max, .responsive_tags = d.responsive });
        _ = g.button("别处", .{});
    }
};

test "多选：点选项切换、弹层不关；已选的是标签、读屏念全部；标签的 × 移除且焦点不动；Backspace 移除最后一项；max_tag_count 收进 +N" {
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Multi = .{};
    defer d.picked.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *Multi).init(&g, &d, Multi.build, .{ .width = 500, .height = 600 });
    try h.frame();
    try h.click(.{ .component = "select", .part = "root" });
    try h.click(.{ .component = "select", .part = "option", .text = "Shanghai" });
    try h.click(.{ .component = "select", .part = "option", .text = "Beijing" });
    try std.testing.expectEqual(@as(usize, 2), d.picked.items.len);
    try std.testing.expectEqualStrings("sh", d.picked.items[0]);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "select", .part = "panel" }));
    // 再点一次取消
    try h.click(.{ .component = "select", .part = "option", .text = "Shanghai" });
    try std.testing.expectEqual(@as(usize, 1), d.picked.items.len);
    try h.click(.{ .component = "select", .part = "option", .text = "Shenzhen" });
    try std.testing.expectEqual(@as(usize, 2), d.picked.items.len);
    // 弹层盖住了下面的按钮：用 Esc 关
    try h.press(.escape);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 2), h.count(.{ .component = "tag", .part = "root" }));
    const root = try h.get(.{ .component = "select", .part = "root" });
    const root_id = root.id();
    try std.testing.expectEqualStrings("Beijing、Shenzhen", root.node.props.a11y.value_text.?);
    // 标签的 ×：移除、焦点留在触发框上
    try h.click(.{ .component = "button", .text = "移除 Beijing" });
    try std.testing.expectEqual(@as(usize, 1), d.picked.items.len);
    try std.testing.expectEqual(root_id, h.input.focused);
    // Backspace 移除最后一项
    try h.press(.backspace);
    try std.testing.expectEqual(@as(usize, 0), d.picked.items.len);
    // max_tag_count = 1：一个标签加 +2
    try d.picked.appendSlice(std.testing.allocator, &.{ "bj", "sh", "sz" });
    d.max = 1;
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tag", .part = "root", .text = "Beijing" }));
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "tag", .part = "root", .text = "Shanghai" }));
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tag", .part = "root", .text = "+2" }));
}

test "多选：responsive_tags 排成一行，放不下的收进 +N（窄的触发框里只留放得下的）" {
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: Multi = .{ .responsive = true };
    defer d.picked.deinit(std.testing.allocator);
    try d.picked.appendSlice(std.testing.allocator, &.{ "bj", "sh", "sz", "gz" });
    var h = ui.Harness(Gui, *Multi).init(&g, &d, Multi.build, .{ .width = 260, .height = 300 });
    try h.frame();
    try h.frame();
    try h.frame();
    const tag_row = try h.get(.{ .component = "select", .part = "tags" });
    // 看得见的标签（在文档流里的）都在这一行里，而且不是全部
    var visible: usize = 0;
    for (try h.all(.{ .component = "tag", .part = "root" })) |t| {
        if (t.node.props.look.opacity == .hidden) continue;
        if (std.mem.startsWith(u8, t.node.text, "+")) continue;
        visible += 1;
        try std.testing.expect(t.box.x + t.box.w <= tag_row.box.x + tag_row.box.w + 0.5);
    }
    try std.testing.expect(visible >= 1 and visible < 4);
    const plus = try h.get(.{ .component = "tag", .part = "root", .text = g.core.fmt("+{d}", .{4 - visible}) });
    try std.testing.expect(plus.node.props.look.opacity != .hidden);
}

