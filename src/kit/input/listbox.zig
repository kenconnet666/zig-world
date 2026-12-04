//! 列表框（WAI-ARIA Listbox）：常驻在页面上的选项列表，单选或多选（表格显示哪些列、穿梭框的一侧、设置里的单选）。
//! 对照 vue-tsx-pro input/select/Listbox。Select 的下拉列表用的也是这里的选项行（`optionRow`），主题里改 `listbox` 两处一起变。
//!
//!   var lb = g.listbox("套餐", &app.plan, &plans, .{ .required = true });     // 值是 *T 或 *?T
//!   _ = lb.end();                                                              // 返回这一帧变了没有、点选了哪一项
//!   var lb = g.multiListbox("显示的列", &app.columns, &fields, .{ .raw = .{ .height_px = 256 } });  // 多选：ArrayList(T)
//!   var lb = g.listbox("材质", &app.material, &materials, .{ .grid = true, .min_item_em = 5.5 });
//!   while (lb.next()) |row| { defer row.end(); ...自定义内容... }               // 不写就是图标、文字、说明、勾
//!   if (lb.emptySlot()) { ...自定义的空状态... }
//!
//! 选项是 `kit.ListOption(T)`（值、文字、图标、说明、分组、不可用）；分组同 Select：没有分组的在前，各组按第一次出现的顺序。
//! 点一项：多选切换；单选选中它，再点已选的取消（值可空、没有 required 时）。
//! 键盘：整个列表只占一个 Tab 位置；↑↓ 移动高亮（跳过不可用的）、Home / End、Page Up / Down，按字母跳到以它开头的项，
//! Enter / 空格选中（多选时切换）；网格时 ←→ 前后一项、↑↓ 上下一行的同一列。高亮项滚进视野；指针动了就按悬停改高亮。
//! 虚拟滚动（一行一项时）：按上一帧量出的选项行高和分组标题高算各行的位置，只建可见范围前后各 3 行。
//! 外观同对面：内边距 xs、最高 20em 超出滚动；选项是列表行（高亮浅底、已选品牌色文字和勾、不可用变淡）；
//! 分组标题小一号、次要色、中等字重；网格时一格内容竖排居中，已选的描一圈品牌色。
//!
//! 和 vue-tsx-pro 的不同：值是任意类型的指针（对面是字符串值加 toOption）；自定义内容是迭代器里的行作用域；
//! 点选（onPick）是 `end()` 的返回值；点击在下一帧生效。不做：拼音匹配（用户 2026-12-03 定）。
//! 网格也虚拟滚动（没有分组时：按上一帧量出的行距只建可见的几行）；每项带读屏的位置（同 aria-posinset / setsize，虚拟滚动时也对）。
//! 分页加载：滚到离底两行以内时结果的 reached_end 为真（调用方去取下一页），取的时候 loading_more 在末尾接两行骨架。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");
const field_mod = @import("field.zig");
const options = @import("options.zig");
const delayed_loading = @import("../motion/delayed_loading.zig");
const Option = options.Option;
/// 这个文件本身就是组件
const Component = @This();

pub const Part = enum {
    root,
    /// 虚拟滚动里可见范围前后的占位
    spacer,
    group_label,
    /// 网格时一组选项的容器
    grid,
    option,
    option_icon,
    /// 名称与说明那一块
    option_content,
    option_label,
    option_description,
    /// 已选的勾（没选中时只占位）
    check,
    pub const component = "listbox";
};

pub const Look = struct { grid: bool = false };

pub const Own = struct {
    /// 单选时至少保留一项：再点已选项不取消
    required: ?bool = null,
    disabled: ?bool = null,
    /// 加载中：选项换成几行骨架（很快返回时不显示），列表带 busy
    loading: ?bool = null,
    /// 没有选项时的说明；默认取语言包（暂无数据）
    empty: ?[]const u8 = null,
    /// 排成网格（缩略图、颜色、材质这类按样子挑的）
    grid: ?bool = null,
    /// 网格时每格的最小宽（em），默认 6；放得下几列排几列
    min_item_em: ?f32 = null,
    /// 网格时固定几列
    columns: ?u8 = null,
    /// 正在取下一页：末尾接两行骨架（已有的选项照常能选）
    loading_more: ?bool = null,
};

pub const docs = .{
    .required = "单选时至少保留一项：再点已选项不取消",
    .disabled = "不可用",
    .loading = "加载中：选项换成几行骨架（很快返回时不显示），列表带 busy",
    .empty = "没有选项时的说明；默认“暂无数据”，要更多内容用 emptySlot 自己写",
    .grid = "排成网格：←→ 前后一项、↑↓ 上下一行的同一列，分组的第一项另起一行",
    .min_item_em = "网格时每格的最小宽（em），默认 6；放得下几列排几列",
    .columns = "网格时固定几列",
    .loading_more = "正在取下一页：末尾接两行骨架；配合结果的 reached_end（滚到离底两行以内）去取",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .busy } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 单独用时自己滚动（最高 20em）、焦点在它上面（高亮项是列表自己记的），焦点环画在里面
        .root = .{
            .layout = .{ .direction = .column, .overflow = .scroll_y, .padding = .{ .all = .xs } },
            .look = .{ .foreground = .text, .ring_place = .inset },
            .text = .{ .line_height = .normal, .@"align" = .start },
            .input = .{ .focusable = .on },
            .a11y = .{ .role = .listbox },
            .states = .{ .focus = .{ .ring = .accent } },
            .raw = .{ .max_height_em = 20 },
        },
        .spacer = .{ .layout = .{ .shrink = .off } },
        // 分组标题：小一号、次要色、中等字重（组名只是视觉上的，读屏不念）
        .group_label = .{ .layout = .{ .shrink = .off, .padding = .{ .top = .sm, .bottom = .xs, .x = .sm } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm, .weight = .medium }, .a11y = .{ .hidden = .on } },
        // 网格的一组：空列也留着（auto-fill），各组的格子一样宽、上下对齐
        .grid = .{ .layout = .{ .gap = .xs, .padding = .{ .bottom = .xs }, .auto_fill = .on } },
        // 列表里的一行（同对面 itemStyles.row + states）：不能聚焦，按下时焦点留在列表（或下拉的触发框）上
        .option = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .width = .fill, .shrink = .off, .min_height = .control, .padding = .{ .y = .xs, .x = .sm } },
            .look = .{ .radius = .{ .all = .sm }, .foreground = .text },
            .text = .{ .line_height = .normal },
            .input = .{ .cursor = .pointer },
            .a11y = .{ .role = .option },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .hover = .{ .background = .fill_hover }, .selected = .{ .foreground = .accent_text }, .disabled = .{ .opacity = .disabled } },
        },
        .option_icon = icon_mod.box,
        .option_content = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none } },
        .option_label = .{ .layout = .{ .min_width = .none }, .text = .{ .wrap = .off, .truncate = .on } },
        .option_description = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        .check = icon_mod.box,
    },
    .variants = .{
        // 网格的一格：内容竖排居中（缩略图在上、名字在下），已选的描一圈品牌色
        .grid = .{ .true = .{ .option = .{
            .layout = .{ .direction = .column, .align_items = .center, .justify = .start, .gap = .xs, .min_width = .none, .padding = .{ .y = .xs, .x = .xs } },
            .look = .{ .ring_place = .within },
            .text = .{ .@"align" = .center },
            .states = .{ .selected = .{ .ring = .accent } },
        } } },
    },
};

/// 嵌在下拉面板里的列表（Select、Combobox、TagsInput；同对面，下拉列表和 Listbox 是同一个列表，主题里改 listbox 两处一起变）：
/// 不自己限高（面板限）、不接焦点（焦点在触发框或输入框上）。返回打开着的列表：`defer list.close()`
pub fn embedded(g: *Gui, label: []const u8) ui.El(Component) {
    _ = g.core.key(0x115);
    const lm = g.resolve(Component, .{});
    const list = g.open(Component, label, &lm, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    list.patchRoot(&.{
        .layout = .{ .grow = .on, .min_height = .none },
        .input = .{ .focusable = .off, .focus_on_press = .off },
        .a11y = .{ .label = label },
        .raw = .{ .max_height_px = 1e6 },
    });
    return list;
}

/// 一项选项的行：图标、名称与说明、已选的勾（Select 的下拉列表也用）。返回打开着的行（调用方 close）；
/// content 为 false 时不建默认内容（调用方在行里自己写）
pub fn optionRow(list: ui.El(Component), comptime T: type, it: Option(T), selected: bool, active: bool, content: bool) ui.El(Component) {
    var d: ui.KitDiv = .{ .a11y = .{ .label = it.label, .selected = if (selected) .yes else .no } };
    if (active) d.look.background = .fill_hover;
    const opt = list.childWith(.option, it.label, &d);
    opt.setDisabled(it.disabled);
    var f = opt.node().flags;
    f.selected = selected;
    opt.setFlags(f);
    if (content) defaultContent(opt, T, it, selected);
    return opt;
}

/// 选项行的默认内容：图标、名称与说明、已选的勾（Select 的行作用域里没写内容时也用它）
pub fn defaultContent(opt: ui.El(Component), comptime T: type, it: Option(T), selected: bool) void {
    if (it.icon) |v| opt.vectorLeaf(.option_icon, v, null);
    {
        const c = opt.child(.option_content, "");
        defer c.close();
        c.leaf(.option_label, it.label);
        if (it.description) |d| c.leaf(.option_description, d);
    }
    opt.vectorLeaf(.check, &kit.lucide.check, if (selected) null else &.{ .look = .{ .opacity = .hidden } });
}

/// 列表自己记的（按列表的 id 存在内核里）
const Internal = struct {
    /// 高亮的项（items 里的下标）
    active: ?usize = null,
    /// 下一次有位置时把高亮项滚进视野
    reveal: bool = false,
    typeahead: options.Typeahead = .{},
    /// 上一帧量出的选项行高、分组标题高（物理像素；0 是还没量）
    option_h: f32 = 0,
    group_h: f32 = 0,
    /// 上一帧的指针位置：指针动了才按悬停改高亮
    pointer: [2]f32 = .{ -1, -1 },
    /// 上一帧点选的项（这一帧报给调用方）
    picked: ?usize = null,
    /// 网格上一帧排了几列（↑↓ 跨一行用）、行距（物理像素，第一行到第二行的顶之差；0 是还没量）、量的时候第一行的顶
    columns: usize = 1,
    grid_pitch: f32 = 0,
    grid_top: f32 = 0,

    pub fn deinit(s: *@This(), gpa: std.mem.Allocator) void {
        s.typeahead.deinit(gpa);
    }
};

/// 这一帧的结果
pub fn Result(comptime T: type) type {
    return struct {
        /// 选择变了
        changed: bool = false,
        /// 点选了哪一项（点击或 Enter，再选已选的也算；同对面的 onPick）
        picked: ?T = null,
        /// 滚到了离底两行以内（分页加载：该取下一页了）
        reached_end: bool = false,
    };
}

/// 打开着的列表框：`while (lb.next()) |row| { defer row.end(); ... }`，最后 `lb.end()`
pub fn Listbox(comptime Sel: type) type {
    const T = Sel.T;
    return struct {
        const Self = @This();

        g: *Gui,
        el: ui.El(Component),
        sel: Sel,
        in: *Internal,
        m: Props,
        items: []const Option(T),
        order: []const usize,
        /// order 里每一项前面有没有分组标题
        heads: []const bool,
        start: usize = 0,
        stop: usize = 0,
        next_k: usize = 0,
        grid: bool,
        /// 网格虚拟滚动（没有分组、量过行距时）
        grid_virtual: bool = false,
        /// 网格时当前打开的一组容器
        cell_group: ?ui.El(Component) = null,
        focused: bool,
        disabled: bool,
        moved: bool,
        showing_skeleton: bool,
        empty_done: bool = false,
        result: Result(T) = .{},
        row_px: f32,
        group_px: f32,

        /// 一行的作用域：在里面写自定义内容（不写就是图标、文字、说明、勾）；`defer row.end()`
        pub const Row = struct {
            lb: *Self,
            item: *const Option(T),
            selected: bool,
            active: bool,
            el: ui.El(Component),
            mark: usize,

            pub fn end(r: Row) void {
                if (r.lb.g.core.nodes.items.len == r.mark) defaultContent(r.el, T, r.item.*, r.selected);
                r.el.close();
            }
        };

        pub fn next(s: *Self) ?Row {
            if (s.next_k >= s.stop) {
                s.closeCells();
                return null;
            }
            const k = s.next_k;
            s.next_k += 1;
            const g = s.g;
            const i = s.order[k];
            const it = &s.items[i];
            // 分组标题（网格时另起一组容器）
            if (s.heads[k] or (s.grid and s.cell_group == null)) {
                s.closeCells();
                if (s.heads[k]) {
                    _ = g.core.key(0x6A0B_0000 + @as(u64, i));
                    const gid = s.el.leafId(.group_label, it.group.?, null);
                    if (!s.grid) if (g.core.lastRect(gid)) |rect| {
                        if (rect[3] > 0 and @abs(rect[3] - s.in.group_h) > 0.5) {
                            s.in.group_h = rect[3];
                            g.core.wakeAt(g.input().time);
                        }
                    };
                }
                if (s.grid) {
                    _ = g.core.key(0x6E1D_0000 + @as(u64, i));
                    var d: ui.KitDiv = .{};
                    if (s.m.columns) |c| d.layout.columns = .of(c) else d.raw.min_item_em = s.m.min_item_em orelse 6;
                    s.cell_group = s.el.childWith(.grid, "", &d);
                }
            }
            const parent = s.cell_group orelse s.el;
            _ = g.core.key(@as(u64, i) + 1);
            const on = s.sel.isSelected(it.value);
            const active = s.focused and s.in.active != null and s.in.active.? == i;
            const opt = optionRow(parent, T, it.*, on, active, false);
            // 读屏的位置：虚拟滚动时没建的项也算在内（同 aria-posinset / setsize）
            opt.patchRoot(&.{ .a11y = .{ .position_in_set = @intCast(@min(k + 1, std.math.maxInt(i32))), .size_of_set = @intCast(@min(s.order.len, std.math.maxInt(i32))) } });
            // 网格上一帧排了几列：第一组的宽 ÷ 第一格的宽；行距：第二行第一格的顶 − 第一行的
            if (s.grid and k == s.start) if (g.core.lastRect(opt.id())) |cell| {
                if (g.core.lastRect(parent.id())) |row| if (cell[2] > 0) {
                    s.in.columns = @max(1, @as(usize, @intFromFloat(@round(row[2] / cell[2]))));
                };
                s.in.grid_top = cell[1];
            };
            if (s.grid and k == s.start + s.in.columns) if (g.core.lastRect(opt.id())) |cell| {
                const pitch = cell[1] - s.in.grid_top;
                if (pitch > 0 and @abs(pitch - s.in.grid_pitch) > 0.5) {
                    s.in.grid_pitch = pitch;
                    g.core.wakeAt(g.input().time);
                }
            };
            // 量行高（第一个可见的选项）
            if (k == s.start and !s.grid) if (g.core.lastRect(opt.id())) |rect| {
                if (rect[3] > 0 and @abs(rect[3] - s.in.option_h) > 0.5) {
                    s.in.option_h = rect[3];
                    g.core.wakeAt(g.input().time);
                }
            };
            const in = g.input();
            if (!it.disabled and !s.disabled) {
                if (s.moved and in.hovered == opt.id()) s.in.active = i;
                if (in.clicked == opt.id()) {
                    s.in.active = i;
                    s.pick(i);
                }
            }
            return .{ .lb = s, .item = it, .selected = on, .active = active, .el = opt, .mark = g.core.nodes.items.len };
        }

        fn closeCells(s: *Self) void {
            if (s.cell_group) |c| c.close();
            s.cell_group = null;
        }

        /// 点选一项：多选切换，单选选中（再点已选的：没有 required 时取消）
        fn pick(s: *Self, i: usize) void {
            s.sel.toggle(s.items[i].value, s.m.required orelse false);
            s.in.picked = i;
        }

        /// 没有选项（且不在加载）时返回 true：调用方接着在列表里写自定义的空状态，`end` 就不再放默认的
        pub fn emptySlot(s: *Self) bool {
            if (s.order.len > 0 or s.showing_skeleton or (s.m.loading orelse false)) return false;
            s.empty_done = true;
            return true;
        }

        pub fn end(s: *Self) Result(T) {
            while (s.next()) |r| r.end();
            const g = s.g;
            const scale = g.core.media.scale;
            const after: f32 = if (s.grid_virtual) s.gridRowsHeight(s.stop, s.order.len) else if (!s.grid) s.heightOf(s.stop, s.order.len) else 0;
            if (after > 0) {
                _ = g.core.key(0xAF7E);
                s.el.leafWith(.spacer, "", &.{ .raw = .{ .height_px = after / scale } });
            }
            // 分页加载：末尾的骨架；滚到离底两行以内告诉调用方
            if ((s.m.loading_more orelse false) and s.order.len > 0) {
                _ = g.core.key(0x10AD);
                kit.skeleton.listRows(g, 2, 10.5);
            }
            if (s.order.len > 0) if (g.core.lastRect(s.el.id())) |view| {
                const total = if (s.grid_virtual) s.gridRowsHeight(0, s.order.len) else if (!s.grid) s.heightOf(0, s.order.len) else 0;
                const off = g.core.scrollOffset(s.el.id())[1];
                const row = if (s.grid_virtual) s.in.grid_pitch else s.row_px;
                if (total > 0 and off + view[3] >= total - 2 * row) s.result.reached_end = true;
            };
            if (s.order.len == 0 and !s.showing_skeleton and !(s.m.loading orelse false) and !s.empty_done) {
                g.empty(.{ .size = .sm, .no_icon = true, .title = s.m.empty orelse g.t(.empty) }).end();
            }
            s.el.close();
            s.result.changed = s.sel.changed;
            return s.result;
        }

        /// 网格里从第 from 项所在的行到第 to 项所在的行（不含）占多高（物理像素）
        fn gridRowsHeight(s: *const Self, from: usize, to: usize) f32 {
            const cols = @max(s.in.columns, 1);
            const r0 = (from + cols - 1) / cols;
            const r1 = (to + cols - 1) / cols;
            return @as(f32, @floatFromInt(r1 -| r0)) * s.in.grid_pitch;
        }

        /// order[from..to] 这几项（连同它们前面的分组标题）占多高（物理像素）
        fn heightOf(s: *const Self, from: usize, to: usize) f32 {
            var h: f32 = 0;
            for (from..to) |k| h += s.row_px + (if (s.heads[k]) s.group_px else 0);
            return h;
        }

        fn moveTo(s: *Self, p: usize, dir: i2) void {
            if (options.nearestEnabled(T, s.items, s.order, p, dir)) |q| s.in.active = s.order[q];
            s.in.reveal = true;
        }

        fn keyboard(s: *Self) void {
            const g = s.g;
            const in = g.input();
            const n = s.order.len;
            if (n == 0) return;
            const cur = options.positionOf(s.order, s.in.active);
            var step: isize = 0;
            if (s.grid) {
                step = @as(isize, in.arrow[0]) + @as(isize, in.arrow[1]) * @as(isize, @intCast(@max(s.in.columns, 1)));
            } else step = in.arrow[1];
            if (in.page != 0) {
                var per: isize = 10;
                if (g.core.lastRect(s.el.id())) |r| if (s.row_px > 0) {
                    per = @max(1, @as(isize, @intFromFloat(@floor(r[3] / s.row_px))) - 1);
                };
                step += in.page * per;
            }
            for (in.edits) |e| switch (e.key) {
                .home => step = -@as(isize, @intCast(n)) - 1,
                .end => step = @as(isize, @intCast(n)) + 1,
                else => {},
            };
            if (step != 0) {
                const target: isize = if (cur) |c| @as(isize, @intCast(c)) + step else if (step > 0) step - 1 else @as(isize, @intCast(n)) + step;
                s.moveTo(@intCast(std.math.clamp(target, 0, @as(isize, @intCast(n)) - 1)), if (step > 0) 1 else -1);
            }
            if (s.in.typeahead.find(g.gpa(), s.items, s.order, cur, in.typed, in.time)) |p| {
                s.in.active = s.order[p];
                s.in.reveal = true;
            }
            // Enter 和空格由内核变成对列表的点击（Enter 时有闪光，空格是键盘按下）
            if (in.clicked == s.el.id() and (in.flash == s.el.id() or in.press_keyboard)) {
                if (s.in.active) |i| if (!s.items[i].disabled) s.pick(i);
            }
        }

        fn scrollIntoView(s: *Self) void {
            if (!s.in.reveal) return;
            const virtual_grid = s.grid and s.in.grid_pitch > 0 and !anyHead(s.heads);
            if (s.grid and !virtual_grid) return;
            const g = s.g;
            const p = options.positionOf(s.order, s.in.active) orelse return;
            const view = g.core.lastRect(s.el.id()) orelse return;
            s.in.reveal = false;
            const pad = 4 * g.core.media.scale;
            // 网格：按行距算那一行的顶；列表：按行高和分组标题高累加
            const row_h = if (virtual_grid) s.in.grid_pitch else s.row_px;
            const top = pad + (if (virtual_grid) @as(f32, @floatFromInt(p / @max(s.in.columns, 1))) * s.in.grid_pitch else s.heightOf(0, p) + (if (s.heads[p]) s.group_px else 0));
            const off = g.core.scrollOffset(s.el.id())[1];
            if (top < off + pad) g.core.scrollTo(s.el.id(), 1, top - pad) else if (top + row_h > off + view[3] - pad) g.core.scrollTo(s.el.id(), 1, top + row_h + pad - view[3]);
        }
    };
}

fn open(g: *Gui, comptime Sel: type, label: []const u8, sel: Sel, items: []const Option(Sel.T), o: Props) Listbox(Sel) {
    const T = Sel.T;
    const m = g.resolve(Component, o);
    const st = .{ .disabled = m.disabled orelse field_mod.stateOf(g).disabled };
    const grid = m.grid orelse false;
    const el = g.open(Component, label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .grid = grid }));
    el.setDisabled(st.disabled);
    const loading = m.loading orelse false;
    const shown = delayed_loading.shown(g, el.id(), loading);
    el.patchRoot(&.{ .a11y = .{ .label = label, .busy = if (loading) .on else .unset } });
    const in = g.state(Internal, el.id() ^ 0x115B_0000, .{});
    const a = g.core.arena();
    const order: []const usize = if (shown) &.{} else options.displayOrder(T, a, items, "");
    const heads = a.alloc(bool, order.len) catch @panic("OOM");
    var group: ?[]const u8 = null;
    for (order, heads) |i, *h| {
        h.* = false;
        if (items[i].group) |gname| if (group == null or !std.mem.eql(u8, group.?, gname)) {
            h.* = true;
            group = gname;
        };
    }
    const scale = g.core.media.scale;
    const input = g.input();
    var s: Listbox(Sel) = .{
        .g = g,
        .el = el,
        .sel = sel,
        .in = in,
        .m = m,
        .items = items,
        .order = order,
        .heads = heads,
        .grid = grid,
        .focused = input.focused == el.id(),
        .disabled = st.disabled,
        .moved = input.pointer[0] != in.pointer[0] or input.pointer[1] != in.pointer[1],
        .showing_skeleton = shown,
        .row_px = if (in.option_h > 0) in.option_h else 36 * scale,
        .group_px = if (in.group_h > 0) in.group_h else 30 * scale,
    };
    in.pointer = input.pointer;
    // 上一帧点选的项：这一帧报给调用方
    if (in.picked) |i| {
        if (i < items.len) s.result.picked = items[i].value;
        in.picked = null;
    }
    // 有焦点但没有高亮时：高亮第一个已选的（没有就是第一个可用的）
    if (s.focused and (in.active == null or options.positionOf(order, in.active) == null)) {
        in.active = for (order) |i| {
            if (sel.isSelected(items[i].value)) break i;
        } else if (options.nearestEnabled(T, items, order, 0, 1)) |p| order[p] else null;
    }
    if (s.focused and !st.disabled) {
        s.keyboard();
        s.scrollIntoView();
    }
    // 虚拟滚动（一行一项时）：按上一帧的视口和滚动位置只建可见的几行；还没排过版先建前 40 行
    const n = order.len;
    if (grid) {
        s.start = 0;
        s.stop = n;
        // 没有分组、量过行距时：只建可见的几行（前后各多 2 行）
        if (in.grid_pitch > 0 and !anyHead(heads)) if (g.core.lastRect(el.id())) |view| {
            const cols = @max(in.columns, 1);
            const off = g.core.scrollOffset(el.id())[1];
            const first_row: usize = @as(usize, @intFromFloat(@max(0, @floor(off / in.grid_pitch)))) -| 2;
            const last_row: usize = @as(usize, @intFromFloat(@max(0, @ceil((off + view[3]) / in.grid_pitch)))) + 2;
            s.start = @min(n, first_row * cols);
            s.stop = @min(n, last_row * cols);
            s.grid_virtual = true;
        };
    } else if (g.core.lastRect(el.id())) |view| {
        const off = g.core.scrollOffset(el.id())[1];
        var y: f32 = 0;
        var k: usize = 0;
        while (k < n) : (k += 1) {
            const h = s.row_px + (if (heads[k]) s.group_px else 0);
            if (y + h >= off) break;
            y += h;
        }
        s.start = k -| 3;
        var bottom = y;
        while (k < n and bottom < off + view[3]) : (k += 1) bottom += s.row_px + (if (heads[k]) s.group_px else 0);
        s.stop = @min(n, k + 3);
    } else {
        s.start = 0;
        s.stop = @min(n, 40);
    }
    s.next_k = s.start;
    if (s.start > 0) {
        _ = g.core.key(0xBEF0);
        const before = if (s.grid_virtual) s.gridRowsHeight(0, s.start) else s.heightOf(0, s.start);
        el.leafWith(.spacer, "", &.{ .raw = .{ .height_px = before / scale } });
    }
    // 加载中：几行骨架（和选项行一样高）
    if (shown) {
        kit.skeleton.listRows(g, 4, 10.5);
    }
    return s;
}

fn anyHead(heads: []const bool) bool {
    return std.mem.findScalar(bool, heads, true) != null;
}

/// 单选列表框：值是 `*T` 或 `*?T`
pub fn listbox(g: *Gui, label: []const u8, value: anytype, items: []const Option(options.Value(@TypeOf(value))), o: Props) Listbox(options.Single(@TypeOf(value))) {
    return open(g, options.Single(@TypeOf(value)), label, .{ .value = value }, items, o);
}

/// 多选列表框：已选的值按选中的顺序放在 list 里（用界面的分配器增删）
pub fn multiListbox(g: *Gui, label: []const u8, list: anytype, items: []const Option(@typeInfo(@typeInfo(@TypeOf(list)).pointer.child.Slice).pointer.child), o: Props) Listbox(options.Many(@typeInfo(@typeInfo(@TypeOf(list)).pointer.child.Slice).pointer.child)) {
    const E = @typeInfo(@typeInfo(@TypeOf(list)).pointer.child.Slice).pointer.child;
    return open(g, options.Many(E), label, .{ .list = list, .gpa = g.core.gpa }, items, o);
}

// ───────────── 测试 ─────────────

const plans = [_]Option([]const u8){
    .{ .value = "free", .label = "免费版", .group = "个人" },
    .{ .value = "pro", .label = "专业版", .group = "个人" },
    .{ .value = "team", .label = "团队版", .group = "团队" },
    .{ .value = "ent", .label = "企业版", .group = "团队", .disabled = true },
};

test "列表框：网格虚拟滚动（三百格只建可见的几行，End 滚到最后）；每项带读屏位置；滚到底报 reached_end、loading_more 接骨架" {
    var items: [300]Option(u32) = undefined;
    var names: [300][8]u8 = undefined;
    for (&items, &names, 0..) |*it, *nm, i| {
        const s = std.fmt.bufPrint(nm, "第{d}", .{i + 1}) catch unreachable;
        it.* = .{ .value = @intCast(i), .label = s };
    }
    const D = struct {
        items: []const Option(u32),
        pick: ?u32 = null,
        more: bool = false,
        reached: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            var lb = g.listbox("颜色", &d.pick, d.items, .{ .grid = true, .columns = 4, .loading_more = d.more, .raw = .{ .height_px = 240, .max_height_em = null } });
            const r = lb.end();
            d.reached = r.reached_end;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .items = &items };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 400 });
    const t = std.testing;
    for (0..4) |_| try h.frame();
    const built = h.count(.{ .component = "listbox", .part = "option" });
    try t.expect(built < 80);
    const first = try h.get(.{ .component = "listbox", .part = "option", .text = "第1" });
    try t.expectEqual(@as(?i32, 1), first.node.props.a11y.position_in_set);
    try t.expectEqual(@as(?i32, 300), first.node.props.a11y.size_of_set);
    try t.expect(!d.reached);
    // 聚焦后 End：最后一格建出来、滚进视野；滚到底报 reached_end
    try h.click(.{ .component = "listbox", .part = "option", .text = "第1" });
    try h.press(.end);
    for (0..4) |_| try h.frame();
    const last = try h.get(.{ .component = "listbox", .part = "option", .text = "第300" });
    try t.expectEqual(@as(?i32, 300), last.node.props.a11y.position_in_set);
    try t.expect(h.count(.{ .component = "listbox", .part = "option" }) < 80);
    try t.expect(d.reached);
    d.more = true;
    try h.frame();
    try t.expect(h.count(.{ .component = "skeleton", .part = "root" }) >= 2);
}

test "列表框：分组标题、点选、required 时再点不取消、不可用的跳过；键盘 ↓ 和 Enter；点选报给调用方" {
    const D = struct {
        plan: ?[]const u8 = "pro",
        required: bool = false,
        picked: ?[]const u8 = null,
        fn build(g: *Gui, d: *@This()) void {
            var lb = g.listbox("套餐", &d.plan, &plans, .{ .required = d.required });
            const r = lb.end();
            if (r.picked) |p| d.picked = p;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 400 });
    const t = std.testing;
    try h.frame();
    try t.expectEqual(@as(usize, 2), h.count(.{ .component = "listbox", .part = "group_label" }));
    try t.expectEqual(@as(usize, 4), h.count(.{ .component = "listbox", .part = "option" }));
    // 点团队版：选中，下一帧报给调用方
    try h.click(.{ .component = "listbox", .part = "option", .text = "团队版" });
    try h.frame();
    try t.expectEqualStrings("team", d.plan.?);
    try t.expectEqualStrings("team", d.picked.?);
    // 再点：取消；required 时不取消
    try h.click(.{ .component = "listbox", .part = "option", .text = "团队版" });
    try t.expect(d.plan == null);
    d.required = true;
    try h.click(.{ .component = "listbox", .part = "option", .text = "专业版" });
    try h.click(.{ .component = "listbox", .part = "option", .text = "专业版" });
    try t.expectEqualStrings("pro", d.plan.?);
    // 焦点在列表上：高亮已选的专业版，↓ 到团队版、再 ↓ 跳过不可用的企业版（停在团队版），Enter 选中
    try h.press(.down);
    try h.press(.down);
    try h.press(.enter);
    try h.frame();
    try t.expectEqualStrings("team", d.plan.?);
    const ent = try h.get(.{ .component = "listbox", .part = "option", .text = "企业版" });
    try t.expect(ent.node.flags.disabled);
}

test "列表框：多选切换；一千项只建看得见的；网格按列排" {
    const Many = struct {
        var items: [1000]Option(u32) = undefined;
        var names: [1000][12]u8 = undefined;
        picked: std.ArrayList(u32) = .empty,
        grid: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            var lb = g.multiListbox("列", &d.picked, if (d.grid) items[0..8] else &items, .{ .raw = .{ .height_px = 256 }, .grid = d.grid, .min_item_em = 6 });
            _ = lb.end();
        }
    };
    for (&Many.items, 0..) |*it, i| it.* = .{ .value = @intCast(i), .label = std.mem.print(&Many.names[i], "字段{d}", .{i}) catch unreachable };
    var g = kit.testGui();
    defer g.deinit();
    var d: Many = .{};
    defer d.picked.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *Many).init(&g, &d, Many.build, .{ .width = 400, .height = 600 });
    const t = std.testing;
    try h.frame();
    try h.frame();
    try h.frame();
    try t.expect(h.count(.{ .component = "listbox", .part = "option" }) < 20);
    try h.click(.{ .component = "listbox", .part = "option", .text = "字段3" });
    try h.click(.{ .component = "listbox", .part = "option", .text = "字段1" });
    try t.expectEqualSlices(u32, &.{ 3, 1 }, d.picked.items);
    try h.click(.{ .component = "listbox", .part = "option", .text = "字段3" });
    try t.expectEqualSlices(u32, &.{1}, d.picked.items);
    // 网格：同一行的两格 y 相同
    d.grid = true;
    try h.frame();
    try h.frame();
    const a = try h.get(.{ .component = "listbox", .part = "option", .text = "字段0" });
    const b = try h.get(.{ .component = "listbox", .part = "option", .text = "字段1" });
    try t.expectApproxEqAbs(a.box.y, b.box.y, 0.5);
    try t.expect(b.box.x > a.box.x);
}
