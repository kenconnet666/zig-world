//! 下拉选择（WAI-ARIA 的 select-only combobox）：点触发框弹出一列选项，选一个（select）或几个（multiSelect）。对照 vue-tsx-pro input/select/Select、ListPopover、Listbox。
//!
//!   const cities = [_]kit.ListOption([]const u8){ .{ .value = "bj", .label = "北京" }, .{ .value = "sh", .label = "上海" } };
//!   _ = g.select("城市", &app.city, &cities, .{ .placeholder = "选择城市", .clearable = true });   // city: ?[]const u8
//!   if (g.select("类型", &issue.kind, &kinds, .{}).changed) save();                               // kind: Kind（枚举）
//!   _ = g.select("供应商", &supplier, &suppliers, .{ .searchable = true });
//!   _ = g.multiSelect("标签", &issue.labels, &labels, .{ .clearable = true });                // labels: std.ArrayList([]const u8)
//!   const r = g.multiSelect("标签", &issue.labels, tags.items, .{ .creatable = true });
//!   if (r.created) |text| try tags.append(gpa, .{ .value = try gpa.dupe(u8, text), .label = ... });   // 新建了一项
//!   const r = g.select("负责人", &owner, results, .{ .searchable = true, .search_text = &keyword, .filter = false, .loading = busy });
//!   if (r.search_changed) request(keyword.items);                                            // 远程加载：按搜索词换选项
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
//! 新建（creatable，值是字符串时）：自带搜索框，输入的文字没有同值或同名（忽略 ASCII 大小写）的选项时，列表末尾多一项“新建“…””；
//! 选中后值就是这段文字、搜索词清空，返回值的 created 报告它。文字由组件保管到它的状态释放：要长期留（加进选项、存服务端）就复制一份；
//! 不加进选项时触发框里照样显示这段文字（字符串值不在选项里时显示值本身）。
//! 远程加载：搜索词绑到 search_text、filter = false 关掉本地过滤，返回值的 search_changed 时调用方发请求、换 items
//!（打开时才取的看 opened），等结果时写 loading（没有选项时列表里是骨架行）。已选的项不在这一批结果里时，触发框用记下的文字。
//! 自定义内容：selectScope / multiSelectScope 的作用域里，`value()` 为真时写触发框里的已选内容（同对面 renderValue），
//! `next()` 给出的行里写选项的内容（同对面子节点的渲染函数，不写就是默认的）；写法同 Listbox 的行作用域。
//!
//! 和 vue-tsx-pro 的不同：值是任意类型的指针（对面是字符串值加 toOption）；高亮项没有 aria-activedescendant（读屏靠选项的 selected）；
//! 远程加载不内置 load（防抖和中止由调用方做，同 Combobox）；新建用返回值的 created（对面是 onCreate）。
//! 分页：列表滚到末尾时返回值的 reached_end 为真，调用方取下一页、取的时候写 loading_more（骨架接在已有的选项后面）。
//! 虚拟滚动（同 Listbox）：按上一帧量出的选项行高和分组标题高算各行的位置，只建可见范围前后各 3 行，前后用占位撑出高度。
//! 不做：拼音匹配（用户 2026-12-03 定）、表单提交（name）、原生下拉框（NativeSelect：桌面端用不上）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");
const button = @import("../base/button.zig");
const tag_mod = @import("../base/tag.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");
const options = @import("options.zig");
const placement = @import("../overlay/placement.zig");
const listbox = @import("listbox.zig");
const Option = options.Option;
const Value = options.Value;
const displayOrder = options.displayOrder;
const nearestEnabled = options.nearestEnabled;
const positionOf = options.positionOf;
const indexOfValue = options.indexOfValue;
const Single = options.Single;
const Many = options.Many;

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
    pub const component = "select";
};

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
    /// 可以新建选项（值是字符串时；自带搜索框）
    creatable: ?bool = null,
    /// 按搜索词本地过滤（默认开）；false 时调用方按搜索词换选项（远程加载）
    filter: ?bool = null,
    /// 加载中：没有选项时列表里是几行骨架
    loading: ?bool = null,
    /// 搜索词放在这里（调用方要读、要清空时给）；不给时组件自己存
    search_text: ?*std.ArrayList(u8) = null,
    /// 正在取下一页：骨架接在已有的选项后面
    loading_more: ?bool = null,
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
    .creatable = "可以新建选项（值是字符串时，自带搜索框）：输入的文字没有对应选项时列表末尾多一项“新建“…””，选中后值就是这段文字，返回值的 created 报告它",
    .filter = "按搜索词本地过滤（默认开）；false 时调用方按搜索词换选项（远程加载，返回值的 search_changed 时发请求）",
    .loading = "加载中：没有选项时列表里是几行骨架",
    .search_text = "搜索词放在这里（调用方要读、要清空时给）；不给时组件自己存",
    .loading_more = "正在取下一页：骨架接在已有的选项后面（分页时按返回值的 reached_end 取下一页）",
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
    },
    .variants = .{
        .variant = .{ .surface = .{}, .soft = .{ .root = tf.variants.variant.soft.root } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .readonly = .{ .true = .{ .root = tf.variants.readonly.true.root } },
        .invalid = .{ .true = .{ .root = tf.variants.invalid.true.root } },
        // 按宽度放：一行、裁掉溢出（收起的标签移出文档流，内核里绝对定位总是相对父节点）
        .responsive_tags = .{ .true = .{ .tags = .{ .layout = .{ .wrap = .off, .overflow = .clip } } } },
    },
};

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
    typeahead: options.Typeahead = .{},
    /// 搜索词
    search: std.ArrayList(u8) = .empty,
    /// 上一帧列表、清空按钮的 id
    list: u64 = 0,
    clear: u64 = 0,
    /// 上一帧量出的选项行高、分组标题高（物理像素；0 是还没量）：虚拟滚动、翻页、滚进视野用
    option_h: f32 = 0,
    group_h: f32 = 0,
    /// 多选的那排标签
    tag_row: TagRow = .{},
    /// 新建的文字（值指向它们，状态释放时一起释放）
    created: std.ArrayList([]u8) = .empty,
    /// 远程加载时已选项的文字（按值的散列）：换了一批结果、已选的不在里面时触发框照样显示它
    labels: std.AutoHashMapUnmanaged(u64, []u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.typeahead.deinit(gpa);
        s.search.deinit(gpa);
        s.tag_row.deinit(gpa);
        for (s.created.items) |t| gpa.free(t);
        s.created.deinit(gpa);
        var it = s.labels.valueIterator();
        while (it.next()) |l| gpa.free(l.*);
        s.labels.deinit(gpa);
    }
};

/// 这一帧的结果
pub const Result = struct {
    id: u64,
    /// 选择变了
    changed: bool = false,
    /// 搜索词变了（远程加载时按它发请求）
    search_changed: bool = false,
    /// 这一帧打开了弹层（打开时才去取选项的在这时发请求）
    opened: bool = false,
    /// 列表滚到了末尾（剩不到一行，或者放得下全部选项）：分页时取下一页。取的时候每帧都可能为真，调用方自己记“正在取”
    reached_end: bool = false,
    /// 这一帧新建的文字（creatable）：组件保管到它的状态释放，要长期留就复制一份
    created: ?[]const u8 = null,
};

/// 显示的选项：all 是 items（creatable 有新建项时末尾多一项），order 是显示顺序（all 里的下标）
fn View(comptime T: type) type {
    return struct { all: []const Option(T), order: []usize };
}

fn viewOf(comptime T: type, g: *Gui, items: []const Option(T), query: []const u8, filter: bool, creatable: bool) View(T) {
    const a = g.core.arena();
    const order = displayOrder(T, a, items, if (filter) query else "");
    if (comptime T != []const u8) return .{ .all = items, .order = order };
    const text = std.mem.trim(u8, query, " \t");
    if (!creatable or text.len == 0) return .{ .all = items, .order = order };
    for (items) |it| if (std.mem.eql(u8, it.value, text) or std.ascii.eqlIgnoreCase(it.label, text)) return .{ .all = items, .order = order };
    const all = a.alloc(Option(T), items.len + 1) catch @panic("OOM");
    @memcpy(all[0..items.len], items);
    all[items.len] = .{ .value = text, .label = g.core.fmt("{s}{s}{s}", .{ g.t(.select_create), text, g.t(.select_create_end) }), .icon = &kit.lucide.plus };
    const out = a.alloc(usize, order.len + 1) catch @panic("OOM");
    @memcpy(out[0..order.len], order);
    out[order.len] = items.len;
    return .{ .all = all, .order = out };
}

/// 已选值的文字：选项里有就用它（远程加载时记下），没有时用记下的；字符串值最后显示值本身（新建的）
fn labelOf(comptime T: type, g: *Gui, s: *State, items: []const Option(T), v: T, remember: bool) ?[]const u8 {
    const key = options.hashValue(T, v);
    if (indexOfValue(T, items, v)) |i| {
        const label = items[i].label;
        if (remember) {
            const gpa = g.gpa();
            const e = s.labels.getOrPut(gpa, key) catch @panic("OOM");
            if (!e.found_existing or !std.mem.eql(u8, e.value_ptr.*, label)) {
                if (e.found_existing) gpa.free(e.value_ptr.*);
                e.value_ptr.* = gpa.dupe(u8, label) catch @panic("OOM");
            }
        }
        return label;
    }
    if (s.labels.get(key)) |l| return l;
    if (T == []const u8) return v;
    return null;
}

/// 单选（默认的选项内容和触发框内容）；要自己写就用 selectScope
pub fn select(g: *Gui, label: []const u8, value: anytype, items: []const Option(Value(@TypeOf(value))), o: Props) Result {
    var sc = selectScope(g, label, value, items, o);
    return sc.end();
}

/// 多选：已选的值按选中的顺序放在 list 里（用界面的分配器增删），触发框里是一排可移除的标签。
///
///   _ = g.multiSelect("标签", &issue.labels, &labels, .{ .clearable = true });
///   _ = g.multiSelect("抄送", &cc, &people, .{ .responsive_tags = true, .searchable = true });
pub fn multiSelect(g: *Gui, label: []const u8, list: anytype, items: []const Option(ListElem(@TypeOf(list))), o: Props) Result {
    var sc = multiSelectScope(g, label, list, items, o);
    return sc.end();
}

/// 作用域写法：自定义触发框里的已选内容（同对面 renderValue）和每个选项的内容（同对面子节点的渲染函数）。
///
///   var sc = g.selectScope("负责人", &owner, &members, .{ .clearable = true });
///   if (sc.value()) { ...触发框里的已选内容（头像、名字）... }      // 有选中时为真；不写就是默认的文字 / 标签
///   while (sc.next()) |row| {                                          // 弹层开着时一行一行给
///       defer row.end();                                               // 行里什么都不写就是默认的图标、文字、说明、勾
///       ...row.item（选项）、row.selected、row.active 的自定义内容...
///   }
///   const r = sc.end();
pub fn selectScope(g: *Gui, label: []const u8, value: anytype, items: []const Option(Value(@TypeOf(value))), o: Props) Scope(Single(@TypeOf(value))) {
    return .begin(g, label, .{ .value = value }, items, o);
}

/// 多选的作用域写法（同 selectScope）
pub fn multiSelectScope(g: *Gui, label: []const u8, list: anytype, items: []const Option(ListElem(@TypeOf(list))), o: Props) Scope(Many(ListElem(@TypeOf(list)))) {
    return .begin(g, label, .{ .list = list, .gpa = g.gpa() }, items, o);
}

/// `*std.ArrayList(E)` 里的 E
fn ListElem(comptime P: type) type {
    return @typeInfo(@typeInfo(P).pointer.child.Slice).pointer.child;
}

/// 打开着的下拉选择：触发框已经建了根和前置图标，键盘和点触发框已经处理。顺序：`value()`（可选）→ `next()` → `end()`
pub fn Scope(comptime Sel: type) type {
    const T = Sel.T;
    return struct {
        const Self = @This();

        g: *Gui,
        label: []const u8,
        el: ui.El(Component),
        sel: Sel,
        s: *State,
        m: Props,
        items: []const Option(T),
        view: View(T),
        search: *std.ArrayList(u8),
        res: Result,
        locked: bool,
        searchable: bool,
        creatable: bool,
        filter: bool,
        focus_root: bool,
        phase: enum { trigger, custom_value, list, done } = .trigger,
        value_el: ?ui.El(Component) = null,
        panel: ?ui.El(Component) = null,
        list: ?ui.El(listbox) = null,
        rows: []ui.El(listbox) = &.{},
        /// order 里每一项前面有没有分组标题
        heads: []bool = &.{},
        /// 虚拟滚动：这一帧建 order[start..stop]，前后用占位撑出高度
        start: usize = 0,
        stop: usize = 0,
        row_px: f32 = 0,
        group_px: f32 = 0,
        next_k: usize = 0,
        moved: bool = false,

        /// 一行的作用域：在里面写自定义内容（不写就是图标、文字、说明、勾）；`defer row.end()`
        pub const Row = struct {
            g: *Gui,
            item: *const Option(T),
            selected: bool,
            active: bool,
            /// 这一项是“新建“…””（creatable）：没有原始数据，一般照默认的写
            creation: bool,
            el: ui.El(listbox),
            mark: usize,

            pub fn end(r: Row) void {
                if (r.g.core.nodes.items.len == r.mark) listbox.defaultContent(r.el, T, r.item.*, r.selected);
                r.el.close();
            }
        };

        fn begin(g: *Gui, label: []const u8, sel_init: Sel, items: []const Option(T), o: Props) Self {
            var m = g.resolve(Component, o);
            const fs = field_mod.stateOf(g);
            if (m.invalid == null and fs.invalid) m.invalid = true;
            const disabled = m.disabled orelse fs.disabled;
            const readonly = m.readonly orelse fs.readonly;
            if (m.readonly == null and readonly) m.readonly = true;
            const el = g.open(Component, label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
            el.setDisabled(disabled);
            const r = el.response();
            const s = g.state(State, r.id ^ 0x5E1E_C700, .{});
            const creatable = T == []const u8 and (m.creatable orelse false);
            var sc: Self = .{
                .g = g,
                .label = label,
                .el = el,
                .sel = sel_init,
                .s = s,
                .m = m,
                .items = items,
                .view = undefined,
                .search = m.search_text orelse &s.search,
                .res = .{ .id = r.id },
                .locked = disabled or readonly,
                .searchable = (m.searchable orelse false) or creatable,
                .creatable = creatable,
                .filter = m.filter orelse true,
                .focus_root = false,
            };
            sc.handleInput(r, fs);
            return sc;
        }

        /// 键盘、点触发框、清空、点外面关闭，再写触发框的读屏信息和前置图标
        fn handleInput(sc: *Self, r: ui.Response, fs: field_mod.State) void {
            const g = sc.g;
            const s = sc.s;
            const sel = &sc.sel;
            const in = g.input();
            const a = g.core.arena();
            const m = sc.m;
            const search = sc.search;
            const searchable = sc.searchable;
            if (sc.locked) s.open = false;

            sc.view = viewOf(T, g, sc.items, if (s.open and searchable) search.items else "", sc.filter, sc.creatable);
            const view = sc.view;
            // 已选的项里显示顺序最靠前的：打开时高亮它、关着按字母从它往后找
            const first_selected: ?usize = for (view.order) |i| {
                if (sel.isSelected(view.all[i].value)) break i;
            } else null;

            const kb_click = r.clicked and (in.flash == r.id or s.key_press);
            s.key_press = in.press_keyboard and in.pressed == r.id;
            const focus_root = in.focused == r.id and r.id != 0;
            sc.focus_root = focus_root;
            // 键盘在列表上：焦点在触发框上，或打开时在弹层里（搜索框）
            const kb = !sc.locked and (focus_root or (s.open and s.focus_in_panel and in.focused != 0));

            const Ops = struct {
                /// 打开：清掉搜索词（清掉了非空的返回 true）、高亮已选的项（没有时第一项 / 最后一项）
                fn show(st: *State, srch: *std.ArrayList(u8), its: []const Option(T), ord: []const usize, current: ?usize, last: bool, with_search: bool) bool {
                    const had = srch.items.len > 0;
                    st.open = true;
                    srch.clearRetainingCapacity();
                    defer st.typeahead.reset();
                    st.active = if (current != null and !its[current.?].disabled) current else if (nearestEnabled(T, its, ord, if (last) ord.len else 0, if (last) -1 else 1)) |p| ord[p] else null;
                    st.reveal = true;
                    st.focus_search = with_search;
                    return had;
                }
            };

            // 清空（可空的值、多选）
            if (Sel.optional and !sc.locked and in.clicked == s.clear and s.clear != 0) {
                sel.clear();
                g.core.requestFocus(r.id);
            }
            // 点触发框：关着就打开；开着时指针点是关闭、键盘（Enter / 空格）是选中高亮项
            var picked: ?usize = null;
            if (r.clicked and !sc.locked) {
                if (!s.open) {
                    if (Ops.show(s, search, view.all, view.order, first_selected, false, searchable)) sc.res.search_changed = true;
                    sc.res.opened = true;
                } else if (kb_click and s.active != null) {
                    picked = s.active;
                } else s.open = false;
            }
            if (kb) {
                const now = in.time;
                // 多选：触发框上（或空的搜索框里）按 Backspace 移除最后一项
                if (Sel.multiple and (focus_root or search.items.len == 0) and sel.count() > 0) for (in.edits) |e| {
                    if (e.key == .backspace) {
                        sel.removeAt(sel.count() - 1);
                        break;
                    }
                };
                if (!s.open) {
                    if (in.arrow[1] != 0) {
                        if (Ops.show(s, search, view.all, view.order, first_selected, in.arrow[1] < 0 and first_selected == null, searchable)) sc.res.search_changed = true;
                        sc.res.opened = true;
                    }
                } else {
                    var step: isize = in.arrow[1];
                    if (in.page != 0) {
                        // 一页：列表上一帧放得下几行
                        var per: isize = 10;
                        if (g.core.lastRect(s.list)) |lr| if (s.option_h > 0) {
                            per = @max(1, @as(isize, @intFromFloat(@floor(lr[3] / s.option_h))) - 1);
                        };
                        step += in.page * per;
                    }
                    if (focus_root) for (in.edits) |e| switch (e.key) {
                        .home => step = -@as(isize, @intCast(view.order.len)) - 1,
                        .end => step = @as(isize, @intCast(view.order.len)) + 1,
                        else => {},
                    };
                    if (step != 0) {
                        if (options.stepActive(T, view.all, view.order, s.active, step)) |i| s.active = i;
                        s.reveal = true;
                    }
                    // 搜索框里的 Enter（触发框上的 Enter / 空格是上面的键盘点击）
                    if (!focus_root and in.enter and s.active != null) picked = s.active;
                }
                // 按字母跳转（搜索框里打字是搜索）：开着时高亮；关着时单选直接选中（同原生 select），多选不动
                if (focus_root and (s.open or !Sel.multiple)) {
                    const cur = positionOf(view.order, if (s.open) s.active else first_selected);
                    if (s.typeahead.find(g.gpa(), view.all, view.order, cur, in.typed, now)) |p| {
                        if (s.open) {
                            s.active = view.order[p];
                            s.reveal = true;
                        } else sel.pick(view.all[view.order[p]].value);
                    }
                }
            }
            if (picked) |i| sc.pickItem(i);
            // 点在外面关闭（弹层是触发框的子树）
            if (s.open and g.core.pressedOutside(&.{r.id})) s.open = false;

            // 读屏的值：已选的全部文字（多选用顿号连起来，同对面 selectSummary）
            var summary: std.ArrayList(u8) = .empty;
            for (0..sel.count()) |k| if (labelOf(T, g, s, sc.items, sel.at(k), !sc.filter)) |l| {
                if (summary.items.len > 0) summary.appendSlice(a, g.t(.list_separator)) catch @panic("OOM");
                summary.appendSlice(a, l) catch @panic("OOM");
            };
            var p: ui.KitDiv = .{ .a11y = .{ .label = sc.label, .value_text = summary.items, .expanded = if (s.open) .yes else .no } };
            fs.describe(&p, m.invalid);
            sc.el.patchRoot(&p);
            var f = sc.el.node().flags;
            f.open = s.open;
            sc.el.setFlags(f);
            if (m.icon) |v| sc.el.vectorLeaf(.icon, v, null);
        }

        /// 自定义触发框里的已选内容：有选中时返回 true，调用方接着写（写在占满剩余宽度、裁掉溢出的 value 里，
        /// 代替文字或标签）；没有选中时返回 false，照样显示占位文字
        pub fn value(sc: *Self) bool {
            std.debug.assert(sc.phase == .trigger);
            if (sc.sel.count() == 0) return false;
            _ = sc.g.core.key(0x7A1E);
            sc.value_el = sc.el.childWith(.value, "", &.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm } });
            sc.phase = .custom_value;
            return true;
        }

        /// 触发框的已选内容（没自定义时是文字或标签）和末尾；弹层开着就打开弹层和列表
        fn finishTrigger(sc: *Self) void {
            const g = sc.g;
            const s = sc.s;
            const sel = &sc.sel;
            const m = sc.m;
            const a = g.core.arena();
            const n_sel = sel.count();
            if (sc.value_el) |v| {
                v.close();
                sc.value_el = null;
            } else if (Sel.multiple and n_sel > 0) {
                const list = a.alloc(TagItem, n_sel) catch @panic("OOM");
                var n_list: usize = 0;
                for (0..n_sel) |k| if (labelOf(T, g, s, sc.items, sel.at(k), false)) |l| {
                    list[n_list] = .{ .label = l, .key = options.hashValue(T, sel.at(k)), .at = k };
                    n_list += 1;
                };
                const responsive = Sel.multiple and (m.responsive_tags orelse false);
                if (tagRow(g, sc.el, &s.tag_row, list[0..n_list], m.max_tag_count, sc.locked, responsive)) |k| sel.removeAt(list[k].at);
            } else if (if (n_sel > 0) labelOf(T, g, s, sc.items, sel.at(0), false) else null) |l| {
                sc.el.leaf(.value, l);
            } else sc.el.leafWith(.value, m.placeholder orelse g.t(.select_placeholder), &.{ .look = .{ .foreground = .text_muted } });
            trailing(g, sc.el, &s.clear, Sel.optional and (m.clearable orelse false) and sel.count() > 0 and !sc.locked, s.open);
            sc.phase = .list;
            if (!s.open) return;

            // ─── 弹层 ───
            const r_id = sc.res.id;
            const panel = placement.openDropdown(g, sc.el, sc.label, r_id);
            sc.panel = panel;
            if (g.core.takeEscape(panel.id())) {
                s.open = false;
                g.core.requestFocus(r_id);
            }
            if (sc.searchable) {
                const header = searchHeader(g, panel, &s.focus_search);
                defer header.close();
                const sr = g.searchField(sc.search, panel.sub(.search, .{ .variant = .soft }));
                if (sr.changed) {
                    sc.res.search_changed = true;
                    sc.view = viewOf(T, g, sc.items, sc.search.items, sc.filter, sc.creatable);
                    s.active = if (nearestEnabled(T, sc.view.all, sc.view.order, 0, 1)) |p| sc.view.order[p] else null;
                    s.reveal = true;
                }
            }
            const list = listbox.embedded(g, sc.label);
            sc.list = list;
            s.list = list.id();
            if (sc.view.order.len == 0) {
                if (m.loading orelse false) kit.skeleton.listRows(g, 3, 10.5) else {
                    const msg = if (sc.search.items.len > 0) g.t(.select_no_match) else m.empty orelse g.t(.empty);
                    g.empty(.{ .size = .sm, .title = msg }).end();
                }
            }
            // 先建各行，指针动了就按悬停改高亮，最后给高亮的那一行加底色
            const order = sc.view.order;
            const n = order.len;
            sc.rows = a.alloc(ui.El(listbox), n) catch @panic("OOM");
            sc.heads = a.alloc(bool, n) catch @panic("OOM");
            var prev: ?[]const u8 = null;
            for (order, 0..) |i, k| {
                const gname = sc.view.all[i].group;
                sc.heads[k] = gname != null and (prev == null or !std.mem.eql(u8, prev.?, gname.?));
                if (gname != null) prev = gname;
            }
            const scale = g.core.media.scale;
            sc.row_px = if (s.option_h > 0) s.option_h else 36 * scale;
            sc.group_px = if (s.group_h > 0) s.group_h else 30 * scale;
            // 虚拟滚动：按上一帧的视口和滚动位置只建可见的几行（前后各多 3 行）；还没排过版先建前 40 行
            if (g.core.lastRect(list.id())) |vr| {
                const off = g.core.scrollOffset(list.id())[1];
                var y: f32 = 0;
                var k: usize = 0;
                while (k < n) : (k += 1) {
                    const h = sc.rowHeight(k);
                    if (y + h >= off) break;
                    y += h;
                }
                sc.start = k -| 3;
                var bottom = y;
                while (k < n and bottom < off + vr[3]) : (k += 1) bottom += sc.rowHeight(k);
                sc.stop = @min(n, k + 3);
            } else {
                sc.start = 0;
                sc.stop = @min(n, 40);
            }
            sc.next_k = sc.start;
            if (sc.start > 0) {
                _ = g.core.key(0xBEF0);
                list.leafWith(.spacer, "", &.{ .raw = .{ .height_px = sc.heightOf(0, sc.start) / scale } });
            }
            const in = g.input();
            sc.moved = in.pointer[0] != s.pointer[0] or in.pointer[1] != s.pointer[1];
            s.pointer = in.pointer;
        }

        /// order 里第 k 项（连同它前面的分组标题）占多高（物理像素）
        fn rowHeight(sc: *const Self, k: usize) f32 {
            return sc.row_px + (if (sc.heads[k]) sc.group_px else 0);
        }

        /// order[from..to] 这几项占多高（物理像素）
        fn heightOf(sc: *const Self, from: usize, to: usize) f32 {
            var h: f32 = 0;
            for (from..to) |k| h += sc.rowHeight(k);
            return h;
        }

        /// 上一帧量出的高度和记的不一样就记下、再跑一帧（占位和可见范围按新的算）
        fn measure(g: *Gui, slot: *f32, id: u64) void {
            if (g.core.lastRect(id)) |rect| if (rect[3] > 0 and @abs(rect[3] - slot.*) > 0.5) {
                slot.* = rect[3];
                g.core.wakeAt(g.input().time);
            };
        }

        /// 弹层开着时一行一行给（分组标题自动插在前面）；关着时返回 null
        pub fn next(sc: *Self) ?Row {
            if (sc.phase == .trigger or sc.phase == .custom_value) sc.finishTrigger();
            const list = sc.list orelse return null;
            if (sc.phase != .list or sc.next_k >= sc.stop) return null;
            const g = sc.g;
            const s = sc.s;
            const k = sc.next_k;
            sc.next_k += 1;
            const i = sc.view.order[k];
            const it = &sc.view.all[i];
            if (sc.heads[k]) {
                _ = g.core.key(0x6A0B_0000 + @as(u64, i));
                measure(g, &s.group_h, list.leafId(.group_label, it.group.?, null));
            }
            _ = g.core.key(@as(u64, i) + 1);
            const selected = sc.sel.isSelected(it.value);
            const opt = listbox.optionRow(list, T, it.*, selected, false, false);
            sc.rows[k] = opt;
            if (k == sc.start) measure(g, &s.option_h, opt.id());
            const in = g.input();
            if (!it.disabled and sc.moved and in.hovered == opt.id()) s.active = i;
            if (in.clicked == opt.id() and !it.disabled) sc.pickItem(i);
            return .{ .g = g, .item = it, .selected = selected, .active = s.active != null and s.active.? == i, .creation = i >= sc.items.len, .el = opt, .mark = g.core.nodes.items.len };
        }

        /// 剩下的行照默认的写完，给高亮行加底色、滚进视野，关掉弹层和触发框；返回这一帧的结果
        pub fn end(sc: *Self) Result {
            while (sc.next()) |row| row.end();
            const g = sc.g;
            const s = sc.s;
            const in = g.input();
            if (sc.list) |list| {
                const order = sc.view.order;
                const scale = g.core.media.scale;
                if (sc.stop < order.len) {
                    _ = g.core.key(0xAF7E);
                    list.leafWith(.spacer, "", &.{ .raw = .{ .height_px = sc.heightOf(sc.stop, order.len) / scale } });
                }
                if (positionOf(order, s.active)) |k| if (k >= sc.start and k < sc.stop) {
                    sc.rows[k].patchRoot(&.{ .look = .{ .background = .fill_hover } });
                };
                // 高亮项滚进视野：按量出的行高算它的位置（不在可见范围里也能滚过去）；还没排过版就等下一帧
                if (s.reveal) if (positionOf(order, s.active)) |k| {
                    if (g.core.lastRect(list.id())) |lr| {
                        const pad = 4 * scale;
                        const top = pad + sc.heightOf(0, k) + (if (sc.heads[k]) sc.group_px else 0);
                        const off = g.core.scrollOffset(list.id())[1];
                        if (top < off + pad) g.core.scrollTo(list.id(), 1, top - pad) else if (top + sc.row_px > off + lr[3] - pad) g.core.scrollTo(list.id(), 1, top + sc.row_px + pad - lr[3]);
                        s.reveal = false;
                    }
                } else {
                    s.reveal = false;
                };
                // 分页：正在取下一页时骨架接在后面；滚到末尾（剩不到一行）就告诉调用方
                if (order.len > 0) {
                    if (sc.m.loading_more orelse false) {
                        _ = g.core.key(0x9A6E);
                        kit.skeleton.listRows(g, 2, 10.5);
                    }
                    if (g.core.scrollState(list.id())) |ss| {
                        if (ss.max[1] - ss.offset[1] <= sc.row_px) sc.res.reached_end = true;
                    }
                }
                list.close();
            }
            if (sc.panel) |p| p.close();
            sc.phase = .done;
            // 焦点从触发框和弹层里移出去了（Tab）就关掉
            const inside = in.focused != 0 and sc.el.contains(in.focused);
            if (s.open and s.focus_inside and !inside) s.open = false;
            s.focus_inside = inside;
            s.focus_in_panel = inside and !sc.focus_root;
            sc.el.close();
            sc.res.changed = sc.sel.changed;
            return sc.res;
        }

        /// 选中 view.all 里的第 i 项；下标超出 items 的是“新建”那一项：文字复制进状态里保管、值就是它，搜索词清空，报告 created
        fn pickItem(sc: *Self, i: usize) void {
            const g = sc.g;
            if (comptime T == []const u8) if (i >= sc.items.len) {
                const gpa = g.gpa();
                const owned = gpa.dupe(u8, sc.view.all[i].value) catch @panic("OOM");
                sc.s.created.append(gpa, owned) catch @panic("OOM");
                sc.search.clearRetainingCapacity();
                sc.res.created = owned;
                sc.res.search_changed = true;
                choose(g, sc.s, &sc.sel, owned, sc.res.id);
                return;
            };
            choose(g, sc.s, &sc.sel, sc.view.all[i].value, sc.res.id);
        }
    };
}

const Component = @This();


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

/// 多选的那排已选标签跨帧记的（Select、TreeSelect 共用）：上一帧那排标签、各标签（按显示的顺序）、“+N”的 id，
/// 标签间距（物理像素）：按宽度收起时用
pub const TagRow = struct {
    row: u64 = 0,
    ids: std.ArrayList(u64) = .empty,
    more: u64 = 0,
    gap: f32 = 4,

    pub fn deinit(t: *TagRow, gpa: std.mem.Allocator) void {
        t.ids.deinit(gpa);
    }

    /// 按宽度收起：按上一帧各标签和“+N”的宽度，算这一行放得下几个（至少一个；数量变了先全排一帧量宽度）
    fn fit(t: *const TagRow, g: *Gui, n: usize) usize {
        if (t.ids.items.len != n) return n;
        const row_rect = g.core.lastRect(t.row) orelse return n;
        const more_w = if (g.core.lastRect(t.more)) |rr| rr[2] else 0;
        var total: f32 = 0;
        var k: usize = 0;
        while (k < n) : (k += 1) {
            const w = (g.core.lastRect(t.ids.items[k]) orelse return n)[2];
            const next = total + (if (k > 0) t.gap else 0) + w;
            const rest: f32 = if (k + 1 < n) t.gap + more_w else 0;
            if (next + rest > row_rect[2] + 0.5) break;
            total = next;
        }
        return @max(k, 1);
    }
};

/// 触发框末尾（Select、TreeSelect 共用；el 的组件要有 clear、chevron 两个部件）：能清空时一个圆形清空按钮
/// （指针停在它上面时触发框也算悬停），再是展开 / 收起的箭头。clear 记下清空按钮的 id（没有是 0）
pub fn trailing(g: *Gui, el: anytype, clear: *u64, show_clear: bool, open: bool) void {
    clear.* = 0;
    if (show_clear) {
        clear.* = g.clearButton(el.sub(.clear, .{ .size = .sm, .radius = .full })).id;
        if (g.input().hovered == clear.*) el.node().flags.hovered = true;
    }
    el.vectorLeaf(.chevron, if (open) &kit.lucide.chevron_up else &kit.lucide.chevron_down, null);
}

/// 下拉面板顶上放搜索框的那一行（Select、TreeSelect 共用；panel 的组件要有 header 部件）：搜索词只筛选选项，
/// 外层字段的必填和错误属于选择值、不传进来；focus 为真时（刚打开）把焦点移进搜索框。返回打开着的一行：`defer header.close()`
pub fn searchHeader(g: *Gui, panel: anytype, focus: *bool) @TypeOf(panel) {
    _ = g.core.key(0x5EA);
    const header = panel.child(.header, "");
    g.core.provide(field_mod.State, .{});
    if (focus.*) {
        g.core.focusFirstIn(header.id());
        focus.* = false;
    }
    return header;
}

/// 一个已选标签：文字、稳定的 key（算标签的 id）、调用方自己的序号（移除时按它找）
pub const TagItem = struct { label: []const u8, key: u64, at: usize = 0 };

/// 多选的已选标签（Select、TreeSelect 共用；el 的组件要有 tags、tag、more 三个部件）：只给指针用
/// （读屏从触发框的值里念全部，键盘在列表里取消勾选或按 Backspace）；移除按钮不进 Tab 顺序、按下不抢焦点。
/// max_tag_count 只显示前几个，responsive 排成一行按宽度放，其余收进“+N”。
/// 按宽度放时收起的标签和没有收起时的“+N”仍然排版（移出文档流、看不见、点不到），下一帧拿它们的宽度重算。
/// 返回这一帧点了 × 的是 items 里的第几个
pub fn tagRow(g: *Gui, el: anytype, t: *TagRow, items: []const TagItem, max_tag_count: ?u32, locked: bool, responsive: bool) ?usize {
    const n = items.len;
    _ = g.core.key(0x7A65);
    const row_el = el.child(.tags, "");
    defer row_el.close();
    t.row = row_el.id();
    var shown = n;
    if (max_tag_count) |c| shown = @min(n, c);
    if (responsive) {
        // 间距按上一帧前两个标签的位置量（都在文档流里时）
        if (t.ids.items.len >= 2) if (g.core.lastRect(t.ids.items[0])) |r0| if (g.core.lastRect(t.ids.items[1])) |r1| {
            const gap = r1[0] - (r0[0] + r0[2]);
            if (gap > 0 and gap < 4 * r0[3]) t.gap = gap;
        };
        shown = t.fit(g, n);
        // 数量变了：这一帧全排量宽度，下一帧再收起
        if (t.ids.items.len != n) g.core.wakeAt(g.input().time);
    }
    t.ids.resize(g.gpa(), n) catch @panic("OOM");
    var removed: ?usize = null;
    for (items, 0..) |it, k| {
        t.ids.items[k] = 0;
        const hidden = k >= shown;
        if (hidden and !responsive) continue;
        _ = g.core.key(0x7A6_0000 +% it.key);
        var p = el.sub(.tag, .{ .size = .sm, .variant = .soft, .removable = !locked, .parts = if (hidden) &tag_parts_hidden else &tag_parts });
        if (hidden) {
            p.layout.position = .absolute;
            p.look.opacity = .hidden;
            p.input.passthrough = .on;
        }
        const res = g.tag(it.label, p);
        t.ids.items[k] = res.response.id;
        if (res.removed and !hidden) removed = k;
    }
    const rest = n - shown;
    t.more = 0;
    if (responsive or rest > 0) {
        _ = g.core.key(0x7A65_0000);
        var p = el.sub(.more, .{ .size = .sm, .variant = .soft });
        if (rest == 0) {
            p.layout.position = .absolute;
            p.look.opacity = .hidden;
        }
        t.more = g.tag(g.fmt("+{d}", .{@max(rest, 1)}), p).response.id;
    }
    return removed;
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
    var g = kit.testGui();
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
    const opts = try h.all(.{ .component = "listbox", .part = "option" });
    try std.testing.expectEqual(@as(usize, 4), opts.len);
    try std.testing.expectEqualStrings("咨询", opts[2].node.text);
    try std.testing.expectEqualStrings("杂项", opts[3].node.text);
    try std.testing.expectEqual(ui.Tri.yes, opts[1].node.props.a11y.selected);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "listbox", .part = "group_label", .text = "其他" }));
    // 点“缺陷”：选中、关闭、焦点还在触发框上
    try h.click(.{ .component = "listbox", .part = "option", .text = "缺陷" });
    try std.testing.expectEqual(Kind.bug, d.kind);
    try std.testing.expectEqual(@as(u32, 1), d.changes);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "select", .part = "panel" }));
    try std.testing.expectEqual(trig_id, h.input.focused);
    // 不可用的项点了不选
    try h.click(.{ .component = "select", .part = "root" });
    try h.click(.{ .component = "listbox", .part = "option", .text = "咨询" });
    try std.testing.expectEqual(Kind.bug, d.kind);
    // 点外面关闭
    try h.click(.{ .component = "button", .text = "别处" });
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "select", .part = "panel" }));
}

test "下拉选择：↓ 打开并高亮已选的、↑↓ 跳过不可用的、Enter 选中关闭；Esc 关闭；关着时按字母直接选中" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.press(.tab);
    try h.press(.down);
    try h.frame();
    const highlighted = struct {
        fn f(hh: anytype) ![]const u8 {
            for (try hh.all(.{ .component = "listbox", .part = "option" })) |o| if (o.node.props.look.background == .fill_hover) return o.node.text;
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
    var g = kit.testGui();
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
    const opts = try h.all(.{ .component = "listbox", .part = "option" });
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
    var g = kit.testGui();
    defer g.deinit();
    var d: Multi = .{};
    defer d.picked.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *Multi).init(&g, &d, Multi.build, .{ .width = 500, .height = 600 });
    try h.frame();
    try h.click(.{ .component = "select", .part = "root" });
    try h.click(.{ .component = "listbox", .part = "option", .text = "Shanghai" });
    try h.click(.{ .component = "listbox", .part = "option", .text = "Beijing" });
    try std.testing.expectEqual(@as(usize, 2), d.picked.items.len);
    try std.testing.expectEqualStrings("sh", d.picked.items[0]);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "select", .part = "panel" }));
    // 再点一次取消
    try h.click(.{ .component = "listbox", .part = "option", .text = "Shanghai" });
    try std.testing.expectEqual(@as(usize, 1), d.picked.items.len);
    try h.click(.{ .component = "listbox", .part = "option", .text = "Shenzhen" });
    try std.testing.expectEqual(@as(usize, 2), d.picked.items.len);
    // 弹层盖住了下面的按钮：用 Esc 关
    try h.press(.escape);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 2), h.count(.{ .component = "tag", .part = "root" }));
    const root = try h.get(.{ .component = "select", .part = "root" });
    const root_id = root.id();
    try std.testing.expectEqualStrings("Beijing、Shenzhen", root.node.props.a11y.value_text.?);
    // 标签的 ×：淡出后移除、焦点留在触发框上
    try h.click(.{ .component = "button", .text = "移除 Beijing" });
    try h.advance(0.2);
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

test "下拉选择：作用域写法自定义触发框里的已选内容和选项内容，行里不写就是默认的；点自定义的行照样选中" {
    const D = struct {
        kind: Kind = .bug,
        fn build(g: *Gui, d: *@This()) void {
            var sc = g.selectScope("类型", &d.kind, &kinds, .{});
            if (sc.value()) _ = g.text(g.fmt("已选：{t}", .{d.kind}), .{});
            while (sc.next()) |row| {
                defer row.end();
                if (row.item.value == .feature) _ = g.text(g.fmt("★ {s}", .{row.item.label}), .{});
            }
            _ = sc.end();
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 600 });
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "已选：bug" }));
    // 读屏的值照样是选项的文字
    try t.expectEqualStrings("缺陷", (try h.get(.{ .component = "select", .part = "root" })).node.props.a11y.value_text.?);
    try h.click(.{ .component = "select", .part = "root" });
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "text", .text = "★ 需求" }));
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "listbox", .part = "option_label", .text = "缺陷" }));
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "listbox", .part = "option_label", .text = "需求" }));
    try h.click(.{ .component = "listbox", .part = "option", .text = "需求" });
    try t.expectEqual(Kind.feature, d.kind);
}

test "下拉选择：分页——列表滚到末尾时 reached_end，正在取下一页时骨架接在选项后面" {
    const many = comptime blk: {
        var out: [40]Option(u32) = undefined;
        for (&out, 0..) |*o, k| o.* = .{ .value = k, .label = std.fmt.comptimePrint("供应商 {d}", .{k}) };
        break :blk out;
    };
    const D = struct {
        picked: ?u32 = null,
        more: bool = false,
        at_end: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            d.at_end = g.select("供应商", &d.picked, &many, .{ .loading_more = d.more }).reached_end;
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 500 });
    try h.frame();
    try h.click(.{ .component = "select", .part = "root" });
    try h.frame();
    try h.frame();
    try t.expect(!d.at_end);
    try h.scroll(.{ .component = "listbox", .part = "root" }, 100);
    try h.frame();
    try h.frame();
    try t.expect(d.at_end);
    d.more = true;
    try h.frame();
    try t.expect(h.count(.{ .component = "skeleton" }) > 0);
}

test "下拉选择：虚拟滚动——一千个选项只建看得见的几行，End 跳到最后一项并滚过去、Enter 选中" {
    var names: [1000][16]u8 = undefined;
    var thousand: [1000]Option(u32) = undefined;
    for (&thousand, &names, 0..) |*o, *nb, k| o.* = .{ .value = @intCast(k), .label = try std.mem.print(nb, "件号 {d}", .{k}) };
    const D = struct {
        picked: ?u32 = null,
        items: []const Option(u32),
        fn build(g: *Gui, d: *@This()) void {
            _ = g.select("件号", &d.picked, d.items, .{});
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .items = &thousand };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 500 });
    try h.frame();
    try h.press(.tab);
    try h.press(.down);
    try h.frame();
    try h.frame();
    try t.expect(h.count(.{ .component = "listbox", .part = "option" }) < 40);
    try h.press(.end);
    try h.frame();
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "listbox", .part = "option", .text = "件号 999" }));
    try t.expect(h.count(.{ .component = "listbox", .part = "option" }) < 40);
    try h.press(.enter);
    try t.expectEqual(@as(u32, 999), d.picked.?);
}

test "下拉选择：creatable 输入没有对应选项的文字时末尾多一项“新建”，选中后值就是它、报告 created、搜索词清空；同值的不出现" {
    const D = struct {
        tags: std.ArrayList([]const u8) = .empty,
        created: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const r = g.multiSelect("标签", &d.tags, &cities, .{ .creatable = true });
            if (r.created) |t| {
                d.created += 1;
                std.debug.assert(std.mem.eql(u8, t, "shx"));
            }
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.tags.deinit(t.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 600 });
    try h.frame();
    try h.click(.{ .component = "select", .part = "root" });
    try h.frame();
    try h.frame();
    // “sh”是已有的值：没有“新建”
    try h.typeText("sh");
    try t.expectEqual(@as(usize, 2), (try h.all(.{ .component = "listbox", .part = "option" })).len);
    // “shx”没有对应的：只剩“新建“shx””，高亮它，Enter 选中
    try h.typeText("x");
    const opts = try h.all(.{ .component = "listbox", .part = "option" });
    try t.expectEqual(@as(usize, 1), opts.len);
    try t.expectEqualStrings("新建“shx”", opts[0].node.text);
    try h.press(.enter);
    try t.expectEqual(@as(u32, 1), d.created);
    try t.expectEqual(@as(usize, 1), d.tags.items.len);
    try t.expectEqualStrings("shx", d.tags.items[0]);
    try h.frame();
    // 搜索词清空、触发框里的标签是这段文字（不在选项里也显示）
    try t.expectEqual(@as(usize, 4), (try h.all(.{ .component = "listbox", .part = "option" })).len);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "tag", .part = "root", .text = "shx" }));
}

test "下拉选择：远程加载——搜索词变了报告 search_changed、不本地过滤；加载中没有选项是骨架；已选的不在这一批里还显示记下的文字" {
    const D = struct {
        owner: ?Kind = null,
        keyword: std.ArrayList(u8) = .empty,
        results: []const Option(Kind) = &kinds,
        loading: bool = false,
        requests: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const r = g.select("类型", &d.owner, d.results, .{ .searchable = true, .search_text = &d.keyword, .filter = false, .loading = d.loading });
            if (r.search_changed) d.requests += 1;
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.keyword.deinit(t.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 600 });
    try h.frame();
    try h.click(.{ .component = "select", .part = "root" });
    try h.click(.{ .component = "listbox", .part = "option", .text = "缺陷" });
    try t.expectEqual(Kind.bug, d.owner.?);
    // 打开、输入：报告搜索词变了，不过滤（四项都在）
    try h.click(.{ .component = "select", .part = "root" });
    try h.frame();
    try h.frame();
    try h.typeText("zz");
    try t.expect(d.requests >= 1);
    try t.expectEqualStrings("zz", d.keyword.items);
    try t.expectEqual(@as(usize, 4), (try h.all(.{ .component = "listbox", .part = "option" })).len);
    // 等结果：没有选项、加载中是骨架；触发框里照样是“缺陷”
    d.results = &.{};
    d.loading = true;
    try h.frame();
    try t.expect(h.count(.{ .component = "skeleton" }) > 0);
    try t.expectEqualStrings("缺陷", (try h.get(.{ .component = "select", .part = "value" })).node.text);
}

test "多选：responsive_tags 排成一行，放不下的收进 +N（窄的触发框里只留放得下的）" {
    var g = kit.testGui();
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
