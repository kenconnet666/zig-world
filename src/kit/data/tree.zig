//! 树（WAI-ARIA Tree）：可展开的层级列表（文件夹、组织架构、场景层级），单选 / 多选、父子联动的勾选、按需加载子节点、过滤，
//! 始终虚拟滚动（只建看得见的行）。对照 vue-tsx-pro display/list/Tree。
//!
//!   const Files = struct {                                   // 读你自己的数据结构，不用先转换
//!       pub fn key(e: *const Entry) []const u8 { return e.path; }
//!       pub fn label(e: *const Entry) []const u8 { return e.name; }
//!       pub fn children(e: *const Entry) ?[]const Entry { return e.children; }
//!       pub fn icon(e: *const Entry, expanded: bool) ?*const ui.Vector { ... }       // 可选
//!       pub fn hasChildren(e: *const Entry) bool { ... }    // 可选：子节点还没取回来也能展开（按需加载）
//!       pub fn disabled(e: *const Entry) bool { ... }       // 可选：能经过、展开，不能选中
//!   };
//!   var t = g.tree(Entry, Files, "项目文件", &files, &app.tree, .{ .selection = .single });
//!   defer t.end();                                          // 不写循环时 end 按默认样子建各行
//!   while (t.next()) |row| {                                // 自定义文字部分：在行里写内容（不写就是 label）
//!       defer row.end();
//!       _ = g.text(row.node.name, .{});  _ = g.badge("24 人", .{});
//!   }
//!   if (t.load) |node| fetchChildren(node);                 // 刚展开、子节点还没取回来的节点
//!
//! 状态（展开、选中、勾选、加载中）在调用方的 `TreeState` 里，按 key 存（复制一份），调用方能读、能改。
//! - 点一行：有选择时选中（多选时切换），没有选择、能勾选时勾选，都没有时展开或收起；点箭头展开收起、点方框勾选。
//! - 打开节点：双击行或 Enter 之后从 `t.activated` 取节点。箭头、勾选框和不可用项不报告打开。
//! - 键盘：整棵树只占一个 Tab 位置；↑↓ 移动，→ 展开 / 进入第一个子节点，← 收起 / 回到父节点，Home / End、Page Up / Down，
//!   Enter 选中（不能选中时展开或收起），空格勾选（能勾选时）或选中，打字跳到以它开头的节点。当前项滚进视野。
//! - 勾选：勾上父节点会勾上全部子孙，子节点全勾上时父节点也勾上，只勾一部分时父节点半选；`checked` 里是全部勾上的节点。
//!   check_strictly 时父子不联动。
//! - 过滤：留下文字包含它的节点和它们的上级（上级展开），匹配的加粗；清空后回到原来的展开状态。
//! - 虚拟滚动：行高按上一帧量出来的（第一帧估 32px），只建可见范围前后各 3 行，前后各一块占位；高度写 raw.max_height_px。
//! 外观同对面：行是列表行（悬停浅底、选中品牌色浅底和文字、有焦点时当前项浅底、不可用变淡），上下各留 1px；
//! 每层缩进 1.25em；箭头 1.5em 见方、次要色、展开时转 90°；勾选框同 Checkbox。
//!
//! 和 vue-tsx-pro 的不同：取数据的函数放在一个编译期的命名空间里；自定义内容是迭代器里的行作用域（不是 renderItem）；
//! 按需加载是报告要加载的节点（`t.load`），调用方取回后放进数据，不是返回 Promise；点击、展开在下一帧生效。
//! 未做（记下）：拖动和 Alt + 方向键移动节点（onMove / moveNode / canDrop）、拼音匹配、
//! 读屏的层级和位置（aria-level / setsize / posinset，内核的读屏属性还没有）、从右到左。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_box = @import("../base/icon.zig").box;
/// 这个文件本身就是组件（Part、Own、Props……）
const Component = @This();

pub const Part = enum {
    root,
    /// 虚拟滚动里可见范围前后的占位
    spacer,
    /// 一行的外层（上下各 1px）
    row,
    /// 节点（role treeitem）
    item,
    indent,
    /// 展开箭头的格子（叶子只占位；加载中是转圈）
    toggle,
    toggle_icon,
    /// 勾选框（只是外观，勾选状态在节点上）
    checkbox,
    check_mark,
    icon,
    /// 文字部分（自定义内容写在这里）
    label,
    label_text,
    pub const component = "tree";
};

pub const Selection = enum { none, single, multiple };
pub const CheckState = enum { unchecked, checked, mixed };
pub const Look = struct {};

pub const Own = struct {
    /// 选择：none 不能选（默认）、single 单选、multiple 多选
    selection: ?Selection = null,
    /// 每项前有勾选框
    checkable: ?bool = null,
    /// 勾选时父子不联动（权限树里“只给这一级”）
    check_strictly: ?bool = null,
    /// 每一层缩进多少（em），默认 1.25
    indent: ?f32 = null,
    /// 按节点文字过滤（不分大小写）；空串是不过滤
    filter: ?[]const u8 = null,
    /// 全部展开、不能收起（服务端搜索返回的只有命中的节点和它们的上级）；不改 TreeState.expanded
    expand_all: ?bool = null,
    /// 整棵树还没取回来：显示几行骨架
    loading: ?bool = null,
    /// 没有节点时的说明；默认“暂无数据”（过滤时“没有匹配的节点”）
    empty_text: ?[]const u8 = null,
};

pub const docs = .{
    .selection = "选择：none 不能选（默认）、single 单选、multiple 多选；选中的 key 在 TreeState.selected",
    .checkable = "每项前有勾选框；父子联动、半选，勾上的 key 在 TreeState.checked",
    .check_strictly = "勾选时父子不联动，各自勾选",
    .indent = "每一层缩进多少（em），默认 1.25",
    .filter = "按节点文字过滤：留下匹配的节点与它们的上级并展开上级，匹配的加粗；空串不过滤",
    .expand_all = "全部展开、不能收起（服务端搜索的结果）；不改 TreeState.expanded，关掉后回到原来的展开状态",
    .loading = "整棵树还没取回来：显示几行骨架",
    .empty_text = "没有节点时的说明；默认“暂无数据”（过滤时“没有匹配的节点”）",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 滚动容器；焦点在它上面（当前项是树自己记的），焦点环画在里面（外面会被滚动区域裁掉）
        .root = .{
            .layout = .{ .direction = .column, .overflow = .scroll_y, .padding = .{ .all = .xs } },
            .look = .{ .ring_place = .inset },
            .input = .{ .focusable = .on },
            .a11y = .{ .role = .tree },
            .states = .{ .focus = .{ .ring = .accent } },
        },
        .spacer = .{ .layout = .{ .shrink = .off } },
        .row = .{ .layout = .{ .direction = .column, .shrink = .off }, .raw = .{ .padding_px = .{ 1, 0, 1, 0 } } },
        // 列表行（同对面 itemStyles.row + hoverable）：最小高度是点击目标 24px、间距 xs、起始边内边距 xs
        .item = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .width = .fill, .padding = .{ .y = .xs, .left = .xs, .right = .sm } },
            .look = .{ .radius = .{ .all = .sm }, .foreground = .text },
            .text = .{ .line_height = .normal, .@"align" = .start },
            .input = .{ .cursor = .pointer },
            .a11y = .{ .role = .treeitem },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .hover = .{ .background = .fill_hover } },
            .raw = .{ .min_height_px = 24 },
        },
        .indent = .{ .layout = .{ .shrink = .off } },
        .toggle = .{ .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off }, .look = .{ .foreground = .text_muted }, .raw = .{ .width_em = 1.5, .height_em = 1.5 } },
        .toggle_icon = icon_box,
        // 同 Checkbox 的方框：1.125em、圆角 sm、描边；勾上时品牌色实底
        .checkbox = .{
            .layout = .{ .direction = .column, .align_items = .center, .justify = .center, .shrink = .off, .margin = .{ .right = .xs } },
            .look = .{ .background = .surface, .border = .{ .width = .xs, .color = .border_strong }, .radius = .{ .all = .sm } },
            .input = .{ .cursor = .pointer },
            .motion = .{ .transition = .colors, .duration = .fast },
            .raw = .{ .width_em = 1.125, .height_em = 1.125 },
        },
        .check_mark = mark: {
            var d = icon_box;
            d.look.foreground = .accent_contrast;
            d.look.stroke = .xl;
            d.raw.width_em = 0.875;
            d.raw.height_em = 0.875;
            break :mark d;
        },
        .icon = icon_box,
        // 占满剩余宽度，一行放不下时省略
        .label = .{ .layout = .{ .direction = .row, .align_items = .center, .grow = .on, .min_width = .none } },
        .label_text = .{ .text = .{ .wrap = .off, .truncate = .on } },
    },
};

/// 一组 key（复制一份存着）
pub const KeySet = struct {
    map: std.StringArrayHashMapUnmanaged(void) = .empty,

    pub fn has(s: *const KeySet, key: []const u8) bool {
        return s.map.contains(key);
    }

    pub fn put(s: *KeySet, gpa: std.mem.Allocator, key: []const u8) void {
        s.tryPut(gpa, key) catch return;
    }

    pub fn tryPut(s: *KeySet, gpa: std.mem.Allocator, key: []const u8) !void {
        if (s.map.contains(key)) return;
        const owned = try gpa.dupe(u8, key);
        errdefer gpa.free(owned);
        try s.map.put(gpa, owned, {});
    }

    pub fn remove(s: *KeySet, gpa: std.mem.Allocator, key: []const u8) void {
        const i = s.map.getIndex(key) orelse return;
        const owned = s.map.keys()[i];
        s.map.orderedRemoveAt(i);
        gpa.free(owned);
    }

    pub fn set(s: *KeySet, gpa: std.mem.Allocator, key: []const u8, on: bool) void {
        if (on) s.put(gpa, key) else s.remove(gpa, key);
    }

    pub fn clear(s: *KeySet, gpa: std.mem.Allocator) void {
        for (s.map.keys()) |k| gpa.free(k);
        s.map.clearRetainingCapacity();
    }

    pub fn count(s: *const KeySet) usize {
        return s.map.count();
    }

    /// 按放进来的顺序
    pub fn keys(s: *const KeySet) []const []const u8 {
        return s.map.keys();
    }

    pub fn deinit(s: *KeySet, gpa: std.mem.Allocator) void {
        s.clear(gpa);
        s.map.deinit(gpa);
    }
};

/// 树的状态（调用方持有）：展开、选中、勾选的 key；正在按需加载子节点的 key（子节点放进数据后树自己去掉）
pub const TreeState = struct {
    expanded: KeySet = .{},
    selected: KeySet = .{},
    checked: KeySet = .{},
    loading: KeySet = .{},

    pub fn deinit(s: *TreeState, gpa: std.mem.Allocator) void {
        s.expanded.deinit(gpa);
        s.selected.deinit(gpa);
        s.checked.deinit(gpa);
        s.loading.deinit(gpa);
    }
};

/// 树自己记的（按树的 id 存在内核里）
const Internal = struct {
    /// 上一帧量出来的行高（物理像素；0 是还没量）
    row_h: f32 = 0,
    /// 当前项（键盘所在）的 key 的散列；0 是还没有
    active: u64 = 0,
    /// 上一帧点开、要按需加载的节点（这一帧报给调用方）
    pending_load: u64 = 0,
    /// 打字跳转：连着打的字（0.5 秒内）
    typed: [32]u8 = undefined,
    typed_len: u8 = 0,
    typed_at: f64 = -10,
};

fn hashKey(key: []const u8) u64 {
    return std.hash.Wyhash.hash(0x7ee, key) | 1;
}

/// 不分大小写（ASCII）包含 / 开头是
fn lowerEq(a: u8, b: u8) bool {
    return std.ascii.toLower(a) == std.ascii.toLower(b);
}
fn containsFold(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        for (needle, 0..) |c, k| {
            if (!lowerEq(hay[i + k], c)) break;
        } else return true;
    }
    return false;
}
fn startsFold(hay: []const u8, needle: []const u8) bool {
    if (needle.len > hay.len) return false;
    for (needle, 0..) |c, k| if (!lowerEq(hay[k], c)) return false;
    return true;
}

/// 打开着的树：`while (t.next()) |row| { defer row.end(); ... }`，`defer t.end()`
pub fn Tree(comptime T: type, comptime A: type) type {
    return struct {
        const Self = @This();
        const has_icon = @hasDecl(A, "icon");
        const has_lazy = @hasDecl(A, "hasChildren");
        const has_disabled = @hasDecl(A, "disabled");

        pub const Row = struct {
            node: *const T,
            key: []const u8,
            hash: u64,
            depth: u16,
            parent: ?u32,
            position: u32,
            visible_children: u32 = 0,
            expandable: bool,
            expanded: bool,
            loading: bool,
            matched: bool,
        };

        g: *Gui,
        el: ui.El(Component),
        state: *TreeState,
        in: *Internal,
        m: Props,
        rows: []Row,
        root_count: u32 = 0,
        start: usize = 0,
        stop: usize = 0,
        next_i: usize = 0,
        active: ?usize = null,
        focused: bool = false,
        filtering: bool = false,
        /// 过滤或 expand_all：展开状态是算出来的，不能收起
        fixed_open: bool = false,
        checks: std.AutoHashMapUnmanaged(*const T, CheckState) = .empty,
        /// 刚展开、子节点还没取回来的节点：调用方去取，取回后放进数据
        load: ?*const T = null,
        /// 这一帧选中（点、Enter、空格）的节点，再选一次已选的也算（下拉里的树选中就关闭用）；在建完各行（end）之后看
        picked: ?*const T = null,
        /// 这一帧双击行或按 Enter 打开的节点，建完各行后读取
        activated: ?*const T = null,
        /// 这一帧改了状态（结构变了）：再出一帧
        dirty: bool = false,
        row_px: f32 = 0,

        fn gpa(s: *const Self) std.mem.Allocator {
            return s.g.core.gpa;
        }

        fn childrenOf(node: *const T) ?[]const T {
            return A.children(node);
        }

        fn expandableOf(node: *const T) bool {
            if (childrenOf(node)) |c| return c.len > 0;
            if (has_lazy) return A.hasChildren(node);
            return false;
        }

        fn disabledOf(node: *const T) bool {
            return if (has_disabled) A.disabled(node) else false;
        }

        // ─── 展平 ───

        fn flatten(s: *Self, items: []const T) void {
            var list: std.ArrayList(Row) = .empty;
            const f = s.m.filter orelse "";
            s.filtering = f.len > 0;
            s.fixed_open = s.filtering or (s.m.expand_all orelse false);
            for (items) |*node| {
                if (s.visit(&list, node, 0, null, s.root_count + 1, f)) s.root_count += 1;
            }
            s.rows = list.items;
        }

        /// 放进这个节点（和展开的子孙）；过滤时它和子孙都不匹配就撤掉，返回留下了没有
        fn visit(s: *Self, list: *std.ArrayList(Row), node: *const T, depth: u16, parent: ?u32, position: u32, f: []const u8) bool {
            const a = s.g.core.arena();
            const key = A.key(node);
            const kids = childrenOf(node);
            // 子节点取回来了：不再是加载中
            if (kids != null and s.state.loading.has(key)) s.state.loading.remove(s.gpa(), key);
            const matched = s.filtering and containsFold(A.label(node), f);
            const expandable = expandableOf(node);
            const expanded = expandable and (s.fixed_open or s.state.expanded.has(key));
            const index: u32 = @intCast(list.items.len);
            list.append(a, .{
                .node = node,
                .key = key,
                .hash = hashKey(key),
                .depth = depth,
                .parent = parent,
                .position = position,
                .expandable = expandable,
                .expanded = expanded,
                .loading = s.state.loading.has(key),
                .matched = matched,
            }) catch return false;
            if (expanded) if (kids) |c| for (c) |*child| {
                const child_position = list.items[index].visible_children + 1;
                if (s.visit(list, child, depth + 1, index, child_position, f)) list.items[index].visible_children = child_position;
            };
            if (s.filtering and !matched and list.items[index].visible_children == 0) {
                list.shrinkRetainingCapacity(index);
                return false;
            }
            return true;
        }

        // ─── 勾选 ───

        /// 节点的勾选状态：叶子（和父子不联动时的每个节点）看自己在不在 checked 里；父节点看子节点。一帧里记住算过的
        fn checkState(s: *Self, node: *const T) CheckState {
            const own: CheckState = if (s.state.checked.has(A.key(node))) .checked else .unchecked;
            if (s.m.check_strictly orelse false) return own;
            const kids = childrenOf(node) orelse return own;
            if (kids.len == 0) return own;
            if (s.checks.get(node)) |c| return c;
            var all = true;
            var some = false;
            for (kids) |*k| switch (s.checkState(k)) {
                .checked => some = true,
                .mixed => {
                    some = true;
                    all = false;
                },
                .unchecked => all = false,
            };
            const out: CheckState = if (all) .checked else if (some) .mixed else .unchecked;
            s.checks.put(s.g.core.arena(), node, out) catch {};
            return out;
        }

        fn setSubtree(s: *Self, node: *const T, on: bool) void {
            s.state.checked.set(s.gpa(), A.key(node), on);
            if (childrenOf(node)) |kids| for (kids) |*k| s.setSubtree(k, on);
        }

        /// 勾选 / 取消第 i 行：联动时连同子孙一起，再按子节点重算各级上级
        fn check(s: *Self, i: usize) void {
            const r = s.rows[i];
            if (disabledOf(r.node)) return;
            const on = s.checkState(r.node) != .checked;
            if (s.m.check_strictly orelse false) {
                s.state.checked.set(s.gpa(), r.key, on);
            } else {
                s.setSubtree(r.node, on);
                var p = r.parent;
                while (p) |pi| : (p = s.rows[pi].parent) {
                    const kids = childrenOf(s.rows[pi].node) orelse break;
                    var all = true;
                    for (kids) |*k| if (!s.state.checked.has(A.key(k))) {
                        all = false;
                        break;
                    };
                    s.state.checked.set(s.gpa(), s.rows[pi].key, all);
                }
            }
            s.dirty = true;
        }

        // ─── 选中、展开 ───

        fn select(s: *Self, i: usize) void {
            const r = s.rows[i];
            if (disabledOf(r.node)) return;
            switch (s.m.selection orelse .none) {
                .none => return,
                .single => {
                    s.state.selected.clear(s.gpa());
                    s.state.selected.put(s.gpa(), r.key);
                },
                .multiple => s.state.selected.set(s.gpa(), r.key, !s.state.selected.has(r.key)),
            }
            s.picked = r.node;
            s.dirty = true;
        }

        fn setExpanded(s: *Self, i: usize, open: bool) void {
            const r = s.rows[i];
            if (!r.expandable or s.fixed_open or open == r.expanded) return;
            s.state.expanded.set(s.gpa(), r.key, open);
            // 展开一个子节点还没取回来的：记上加载中，报给调用方
            if (open and childrenOf(r.node) == null) {
                s.state.loading.put(s.gpa(), r.key);
                s.in.pending_load = r.hash;
            }
            s.dirty = true;
        }

        /// 点一行 / Enter：有选择时选中，没有选择、能勾选时勾选，都没有时展开或收起
        fn activate(s: *Self, i: usize, enter: bool) void {
            const r = s.rows[i];
            if ((s.m.selection orelse .none) != .none) {
                s.select(i);
            } else if (!enter and (s.m.checkable orelse false)) {
                s.check(i);
            } else {
                s.setExpanded(i, !r.expanded);
            }
        }

        // ─── 键盘 ───

        fn moveActive(s: *Self, to: usize) void {
            if (s.rows.len == 0) return;
            const i = @min(to, s.rows.len - 1);
            s.active = i;
            s.in.active = s.rows[i].hash;
            s.scrollIntoView(i);
        }

        fn scrollIntoView(s: *Self, i: usize) void {
            const core = &s.g.core;
            const view = core.lastRect(s.el.id()) orelse return;
            const rh = s.row_px;
            const off = core.scrollOffset(s.el.id())[1];
            const pad = 4 * core.media.scale;
            const top = pad + @as(f32, @floatFromInt(i)) * rh;
            if (top < off) core.scrollTo(s.el.id(), 1, top - pad) else if (top + rh > off + view[3] - pad) core.scrollTo(s.el.id(), 1, top + rh + pad - view[3]);
        }

        fn keyboard(s: *Self) void {
            const in = &s.g.core.input;
            const n = s.rows.len;
            if (n == 0) return;
            const cur = s.active orelse 0;
            if (in.arrow[1] != 0) {
                s.moveActive(if (in.arrow[1] > 0) @min(cur + 1, n - 1) else cur -| 1);
            } else if (in.arrow[0] > 0) {
                const r = s.rows[cur];
                if (r.expandable and !r.expanded) s.setExpanded(cur, true) else if (r.expanded and cur + 1 < n and s.rows[cur + 1].parent == @as(?u32, @intCast(cur))) s.moveActive(cur + 1);
            } else if (in.arrow[0] < 0) {
                const r = s.rows[cur];
                if (r.expanded and !s.fixed_open) s.setExpanded(cur, false) else if (r.parent) |p| s.moveActive(p);
            }
            for (in.edits) |e| switch (e.key) {
                .home => s.moveActive(0),
                .end => s.moveActive(n - 1),
                else => {},
            };
            if (in.page != 0) {
                const view = s.g.core.lastRect(s.el.id());
                const per: usize = if (view) |v| @max(1, @as(usize, @intFromFloat(v[3] / s.row_px)) -| 1) else 10;
                s.moveActive(if (in.page > 0) cur + per else cur -| per);
            }
            // Enter 和空格由内核变成对树的点击：Enter 时有闪光（flash），空格是键盘按下
            if (in.clicked == s.el.id()) {
                const i = s.active orelse 0;
                if (in.flash == s.el.id()) {
                    s.activate(i, true);
                    if (!disabledOf(s.rows[i].node)) s.activated = s.rows[i].node;
                } else if (in.press_keyboard) {
                    if (s.m.checkable orelse false) s.check(i) else s.select(i);
                }
            }
            // 打字跳到以它开头的节点：0.5 秒内连着打的字拼在一起
            const typed = std.mem.trim(u8, in.typed, " ");
            if (typed.len > 0) {
                const t = s.in;
                if (in.time - t.typed_at > 0.5) t.typed_len = 0;
                t.typed_at = in.time;
                const room = t.typed.len - t.typed_len;
                const take = @min(room, typed.len);
                @memcpy(t.typed[t.typed_len..][0..take], typed[0..take]);
                t.typed_len += @intCast(take);
                const needle = t.typed[0..t.typed_len];
                const from = if (t.typed_len == take) cur + 1 else cur;
                for (0..n) |k| {
                    const i = (from + k) % n;
                    if (startsFold(A.label(s.rows[i].node), needle)) {
                        s.moveActive(i);
                        break;
                    }
                }
            }
        }

        // ─── 行 ───

        /// 一行的作用域：在里面写文字部分的内容（不写就是 label）；`defer row.end()`
        pub const RowScope = struct {
            s: *Self,
            i: usize,
            node: *const T,
            depth: u16,
            expanded: bool,
            selected: bool,
            checked: CheckState,
            active: bool,
            row: ui.El(Component),
            item: ui.El(Component),
            label: ui.El(Component),
            mark: usize,

            pub fn end(r: RowScope) void {
                if (r.s.g.core.nodes.items.len == r.mark) r.label.leaf(.label_text, A.label(r.node));
                r.label.close();
                r.item.close();
                r.row.close();
            }
        };

        pub fn next(s: *Self) ?RowScope {
            if (s.next_i >= s.stop) return null;
            const i = s.next_i;
            s.next_i += 1;
            const g = s.g;
            const r = s.rows[i];
            const disabled = disabledOf(r.node);
            const sel_mode = s.m.selection orelse .none;
            const selected = sel_mode != .none and s.state.selected.has(r.key);
            const checkable = s.m.checkable orelse false;
            const checked: CheckState = if (checkable) s.checkState(r.node) else .unchecked;
            const active = s.active != null and s.active.? == i;

            _ = g.core.key(r.hash);
            const row = s.el.child(.row, "");
            if (i == s.start) if (g.core.lastRect(row.id())) |rect| {
                if (rect[3] > 0 and @abs(rect[3] - s.in.row_h) > 0.5) {
                    s.in.row_h = rect[3];
                    s.dirty = true;
                }
            };
            var d: ui.KitDiv = .{ .a11y = .{
                .hierarchy_level = @as(i32, r.depth) + 1,
                .position_in_set = @intCast(@min(r.position, std.math.maxInt(i32))),
                .size_of_set = @intCast(@min(if (r.parent) |p| s.rows[p].visible_children else s.root_count, std.math.maxInt(i32))),
                .expanded = if (r.expandable) (if (r.expanded) .yes else .no) else .unset,
                .selected = if (sel_mode == .none) .unset else if (selected) .yes else .no,
                .checked = if (!checkable) .unset else switch (checked) {
                    .checked => .yes,
                    .unchecked => .no,
                    .mixed => .mixed,
                },
                .busy = if (r.loading) .on else .unset,
            } };
            // 选中的是当前项的外观（品牌色浅底）；键盘的当前项只在树有焦点时浅底
            if (selected) {
                d.look.background = .accent_soft;
                d.look.foreground = .accent_text;
                d.states.hover.background = .accent_soft_hover;
            } else if (active and s.focused) {
                d.look.background = .fill_hover;
            }
            if (disabled) {
                d.look.opacity = .disabled;
                d.input.cursor = .not_allowed;
            }
            const item = row.childWith(.item, A.label(r.node), &d);
            item.setDisabled(disabled);
            if (r.depth > 0) item.leafWith(.indent, "", &.{ .raw = .{ .width_em = @as(f32, @floatFromInt(r.depth)) * (s.m.indent orelse 1.25) } });
            const toggle = item.childWith(.toggle, "", &.{ .input = .{ .cursor = if (r.expandable) .pointer else .unset }, .a11y = .{ .hidden = .on } });
            if (r.loading) {
                g.spinner(.{});
            } else if (r.expandable) {
                toggle.vectorLeaf(.toggle_icon, &kit.lucide.chevron_right, &.{ .look = .{ .rotate = if (r.expanded) .quarter else .none } });
            }
            const toggle_id = toggle.id();
            toggle.close();
            var check_id: u64 = 0;
            if (checkable) {
                const marked = checked != .unchecked;
                const cb = item.childWith(.checkbox, "", if (marked) &.{ .look = .{ .background = .accent, .border = .{ .color = .accent } }, .a11y = .{ .hidden = .on } } else &.{ .a11y = .{ .hidden = .on } });
                cb.vectorLeaf(.check_mark, if (checked == .mixed) &kit.lucide.minus else &kit.lucide.check, if (marked) null else &.{ .look = .{ .opacity = .hidden } });
                check_id = cb.id();
                cb.close();
            }
            if (has_icon) if (A.icon(r.node, r.expanded)) |v| item.vectorLeaf(.icon, v, null);
            const label = item.childWith(.label, "", if (r.matched) &.{ .text = .{ .weight = .semibold } } else null);

            // 上一帧的点击（节点的 id 按 key 算，滚动、增删都不变）
            const clicked = g.core.input.clicked;
            if (clicked != 0) {
                if (clicked == toggle_id and r.expandable) {
                    s.in.active = r.hash;
                    s.setExpanded(i, !r.expanded);
                } else if (check_id != 0 and clicked == check_id) {
                    s.in.active = r.hash;
                    s.check(i);
                } else if (clicked == item.id()) {
                    s.in.active = r.hash;
                    s.activate(i, false);
                    if (!disabled and g.input().click_count == 2) s.activated = r.node;
                }
            }
            return .{ .s = s, .i = i, .node = r.node, .depth = r.depth, .expanded = r.expanded, .selected = selected, .checked = checked, .active = active, .row = row, .item = item, .label = label, .mark = g.core.nodes.items.len };
        }

        pub fn end(s: *Self) void {
            while (s.next()) |r| r.end();
            const g = s.g;
            const after = s.rows.len - s.stop;
            if (after > 0) {
                _ = g.core.key(0xAF7E);
                s.el.leafWith(.spacer, "", &.{ .raw = .{ .height_px = @as(f32, @floatFromInt(after)) * s.row_px / g.core.media.scale } });
            }
            if (s.dirty) g.core.wakeAt(g.core.input.time);
            s.el.close();
        }
    };
}

pub fn tree(g: *Gui, comptime T: type, comptime A: type, label: []const u8, items: []const T, state: *TreeState, o: Props) Tree(T, A) {
    const S = Tree(T, A);
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const in = g.state(Internal, el.id() ^ 0x7ee5, .{});
    var s: S = .{ .g = g, .el = el, .state = state, .in = in, .m = m, .rows = &.{} };
    if (!(m.loading orelse false)) s.flatten(items);
    const scale = g.core.media.scale;
    s.row_px = if (in.row_h > 0) in.row_h else 32 * scale;

    // 当前项：记着的那个，没有（或已经看不见）时是第一个选中的、再不然是第一行
    for (s.rows, 0..) |r, i| if (r.hash == in.active) {
        s.active = i;
        break;
    };
    if (s.active == null and s.rows.len > 0) {
        s.active = 0;
        for (s.rows, 0..) |r, i| if (state.selected.has(r.key)) {
            s.active = i;
            break;
        };
    }
    // 上一帧点开、要按需加载的节点
    if (in.pending_load != 0) {
        for (s.rows) |r| if (r.hash == in.pending_load) {
            s.load = r.node;
            break;
        };
        in.pending_load = 0;
    }
    s.focused = g.core.input.focused == el.id();
    if (s.focused) {
        s.keyboard();
        if (in.pending_load != 0) for (s.rows) |r| if (r.hash == in.pending_load) {
            s.load = r.node;
            in.pending_load = 0;
            break;
        };
    }

    // 虚拟滚动：只建可见范围前后各 3 行；还没排过版时先建前 40 行
    const n = s.rows.len;
    const overscan: usize = 3;
    if (g.core.lastRect(el.id())) |view| {
        const off = g.core.scrollOffset(el.id())[1];
        const first: usize = @intFromFloat(@max(0, @floor(off / s.row_px)));
        const last: usize = @intFromFloat(@max(0, @ceil((off + view[3]) / s.row_px)));
        s.start = @min(n, first -| overscan);
        s.stop = @min(n, last + overscan);
    } else {
        s.start = 0;
        s.stop = @min(n, 40);
    }
    s.next_i = s.start;
    if (s.start > 0) {
        _ = g.core.key(0xBEF0);
        el.leafWith(.spacer, "", &.{ .raw = .{ .height_px = @as(f32, @floatFromInt(s.start)) * s.row_px / scale } });
    }

    // 没有行：加载中是几行骨架，否则是空状态
    if (m.loading orelse false) {
        inline for (0..4) |k| g.skeleton(.{ .shape = .text, .delay = @as(f32, k) * 0.12, .raw = .{ .width_pct = 85 - @as(f32, k) * 15, .margin_px = .{ 8.75, 8, 8.75, 8 } } });
    } else if (n == 0) {
        const msg = m.empty_text orelse if (s.filtering) g.t(.tree_no_match) else g.t(.tree_empty);
        g.empty(.{ .size = .sm, .no_icon = true, .description = msg }).end();
    }
    return s;
}

// ───────────── 测试 ─────────────

const Node = struct { name: []const u8, children: ?[]const Node = null, disabled: bool = false };
const Acc = struct {
    pub fn key(n: *const Node) []const u8 {
        return n.name;
    }
    pub fn label(n: *const Node) []const u8 {
        return n.name;
    }
    pub fn children(n: *const Node) ?[]const Node {
        return n.children;
    }
    pub fn disabled(n: *const Node) bool {
        return n.disabled;
    }
};
const sample = [_]Node{
    .{ .name = "east", .children = &.{ .{ .name = "sh" }, .{ .name = "zj", .children = &.{ .{ .name = "hz" }, .{ .name = "nb" } } } } },
    .{ .name = "south", .children = &.{.{ .name = "gz" }} },
};

const TestData = struct {
    items: []const Node = &sample,
    opened: ?*const Node = null,
    state: TreeState = .{},
    o: Props = .{},
    fn build(g: *Gui, d: *@This()) void {
        var t = g.tree(Node, Acc, "地区", d.items, &d.state, d.o);
        t.end();
        d.opened = t.activated;
    }
};

fn harness(g: *Gui, d: *TestData) ui.Harness(Gui, *TestData) {
    return ui.Harness(Gui, *TestData).init(g, d, TestData.build, .{ .width = 400, .height = 400 });
}

test "树：只显示展开的层级；点箭头展开、点行选中；键盘 ↓ → ← 移动和展开收起；缩进按层" {
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .o = .{ .selection = .single } };
    defer d.state.deinit(std.testing.allocator);
    d.state.expanded.put(std.testing.allocator, "east");
    var h = harness(&g, &d);
    const t = std.testing;
    try h.frame();
    try t.expectEqual(@as(usize, 4), h.count(.{ .component = "tree", .part = "item" }));
    // 缩进：第二层比第一层右移 1.25em 加一个间距 xs（缩进块也是行里的一项，同对面）
    const east = try h.get(.{ .component = "tree", .part = "label_text", .text = "east" });
    const sh = try h.get(.{ .component = "tree", .part = "label_text", .text = "sh" });
    try t.expectApproxEqAbs(east.box.x + 14 * 1.25 + 3.5, sh.box.x, 0.5);
    // 点 zj 的箭头：下一帧展开
    const zj = try h.get(.{ .component = "tree", .part = "item", .text = "zj" });
    const toggles = h.count(.{ .component = "tree", .part = "toggle" });
    try t.expectEqual(@as(usize, 4), toggles);
    h.pointer.x = zj.box.x + 4 + 14 * 1.25 + 10;
    h.pointer.y = zj.box.y + zj.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try h.frame();
    try t.expect(d.state.expanded.has("zj"));
    try t.expectEqual(@as(usize, 6), h.count(.{ .component = "tree", .part = "item" }));
    // 点 sh 选中，焦点在树上
    try h.click(.{ .component = "tree", .part = "label_text", .text = "sh" });
    try h.frame();
    try t.expect(d.state.selected.has("sh"));
    const tree_root = try h.get(.{ .component = "tree", .part = "root" });
    try t.expectEqual(tree_root.node.id, g.core.input.focused);
    const sel = try h.get(.{ .component = "tree", .part = "item", .text = "sh" });
    try t.expectEqual(ui.Color.accent_soft, sel.node.props.look.background);
    // ↓ 到 zj，← 收起 zj，Enter 选中 zj
    try h.press(.down);
    try h.press(.left);
    try h.frame();
    try t.expect(!d.state.expanded.has("zj"));
    try h.press(.enter);
    try h.frame();
    try t.expect(d.state.selected.has("zj"));
    try t.expect(!d.state.selected.has("sh"));
}

test "树：只在双击行和 Enter 时报打开；空格勾选，双击箭头、勾选框和不可用项不打开" {
    const items = [_]Node{ sample[0], .{ .name = "locked", .children = &.{sample[1]}, .disabled = true } };
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .items = &items, .o = .{ .selection = .single, .checkable = true } };
    defer d.state.deinit(std.testing.allocator);
    var h = harness(&g, &d);
    try h.frame();
    const q: ui.Query = .{ .component = "tree", .part = "label_text", .text = "east" };
    try h.click(q);
    try std.testing.expect(d.state.selected.has("east"));
    try std.testing.expect(d.opened == null);
    try h.click(q);
    try std.testing.expectEqualStrings("east", d.opened.?.name);
    try h.frame();
    try std.testing.expect(d.opened == null);
    try h.press(.space);
    try std.testing.expect(d.state.checked.has("east"));
    try std.testing.expect(d.opened == null);
    try h.press(.enter);
    try std.testing.expectEqualStrings("east", d.opened.?.name);
    inline for (.{ "toggle", "checkbox" }) |part| {
        const control: ui.Query = .{ .component = "tree", .part = part };
        try h.click(control);
        try h.click(control);
        try std.testing.expect(d.opened == null);
    }
    const locked: ui.Query = .{ .component = "tree", .part = "label_text", .text = "locked" };
    try h.click(locked);
    try h.click(locked);
    try std.testing.expect(d.opened == null);
    try h.press(.enter);
    try std.testing.expect(d.opened == null);
    try std.testing.expect(!d.state.expanded.has("locked"));
    const disabled_row = try h.get(.{ .component = "tree", .part = "item", .text = "locked" });
    try std.testing.expect(disabled_row.node.flags.disabled);
}

test "树：勾选父子联动、半选；过滤留下匹配的和上级、匹配的加粗；没有匹配时显示空状态" {
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .o = .{ .checkable = true } };
    defer d.state.deinit(std.testing.allocator);
    d.state.expanded.put(std.testing.allocator, "east");
    d.state.expanded.put(std.testing.allocator, "zj");
    d.state.checked.put(std.testing.allocator, "hz");
    var h = harness(&g, &d);
    const t = std.testing;
    try h.frame();
    const neighbor = (try h.get(.{ .component = "tree", .part = "item", .text = "nb" })).node.props.a11y;
    try t.expectEqual(@as(i32, 3), neighbor.hierarchy_level.?);
    try t.expectEqual(@as(i32, 2), neighbor.position_in_set.?);
    try t.expectEqual(@as(i32, 2), neighbor.size_of_set.?);
    // hz 勾上：zj 半选、east 半选
    try t.expectEqual(ui.Tri.mixed, (try h.get(.{ .component = "tree", .part = "item", .text = "zj" })).node.props.a11y.checked);
    try t.expectEqual(ui.Tri.mixed, (try h.get(.{ .component = "tree", .part = "item", .text = "east" })).node.props.a11y.checked);
    // 点 nb 的行（没有选择时勾选）：zj 全勾上，east 还是半选（sh 没勾）
    try h.click(.{ .component = "tree", .part = "label_text", .text = "nb" });
    try h.frame();
    try t.expect(d.state.checked.has("zj"));
    try t.expectEqual(ui.Tri.mixed, (try h.get(.{ .component = "tree", .part = "item", .text = "east" })).node.props.a11y.checked);
    // 点 east：全部子孙勾上
    try h.click(.{ .component = "tree", .part = "label_text", .text = "east" });
    try h.frame();
    try t.expect(d.state.checked.has("sh") and d.state.checked.has("east"));
    // 过滤 "G"：只剩 south 和 gz，gz 加粗
    d.o.filter = "G";
    try h.frame();
    try t.expectEqual(@as(usize, 2), h.count(.{ .component = "tree", .part = "item" }));
    try t.expectEqual(ui.Weight.semibold, (try h.get(.{ .component = "tree", .part = "label", .nth = 1 })).node.props.text.weight);
    const match = (try h.get(.{ .component = "tree", .part = "item", .text = "gz" })).node.props.a11y;
    const parent = (try h.get(.{ .component = "tree", .part = "item", .text = "south" })).node.props.a11y;
    try t.expectEqual(@as(i32, 2), match.hierarchy_level.?);
    try t.expectEqual(@as(i32, 1), parent.size_of_set.?);
    try t.expectEqual(@as(i32, 1), parent.position_in_set.?);
    d.o.filter = "xyz";
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "empty", .part = "description", .text = "没有匹配的节点" }));
}

test "树：虚拟滚动只建看得见的行，前后是占位" {
    const Many = struct {
        var nodes: [2000]Node = undefined;
        var names: [2000][8]u8 = undefined;
        state: TreeState = .{},
        fn build(g: *Gui, d: *@This()) void {
            var t = g.tree(Node, Acc, "很多", &nodes, &d.state, .{ .raw = .{ .max_height_px = 300 } });
            t.end();
        }
    };
    for (&Many.nodes, 0..) |*n, i| n.* = .{ .name = std.mem.print(&Many.names[i], "n{d}", .{i}) catch unreachable };
    var g = kit.testGui();
    defer g.deinit();
    var d: Many = .{};
    defer d.state.deinit(std.testing.allocator);
    var h = ui.Harness(Gui, *Many).init(&g, &d, Many.build, .{ .width = 400, .height = 600 });
    const t = std.testing;
    try h.frame();
    try h.frame();
    try h.frame();
    const rows = h.count(.{ .component = "tree", .part = "item" });
    try t.expect(rows < 30);
    try t.expectEqual(@as(i32, 2000), (try h.get(.{ .role = .treeitem })).node.props.a11y.size_of_set.?);
    const root = try h.get(.{ .component = "tree", .part = "root" });
    try t.expectApproxEqAbs(@as(f32, 300), root.box.h, 0.5);
    try h.scroll(.{ .component = "tree", .part = "root" }, 100);
    try h.frame();
    try t.expect(h.count(.{ .component = "tree", .part = "item", .text = "n0" }) == 0);
    try t.expect(h.count(.{ .component = "tree", .part = "item" }) < 30);
}
