//! 树（WAI-ARIA Tree）：可展开的层级列表（文件夹、组织架构、场景层级），单选 / 多选、父子联动的勾选、按需加载子节点、过滤，
//! 始终虚拟滚动（只建看得见的行）。对照 vue-tsx-pro display/list/Tree。
//!
//!   const Files = struct {                                   // 读你自己的数据结构，不用先转换
//!       pub fn key(e: *const Entry) []const u8 { return e.path; }
//!       pub fn label(e: *const Entry) []const u8 { return e.name; }
//!       pub fn children(e: *const Entry) ?[]const Entry { return e.children; }
//!       pub fn icon(e: *const Entry, expanded: bool) ?*const ui.Vector { ... }       // 可选
//!       pub fn iconColor(e: *const Entry) ?ui.Color { ... }  // 可选：图标的颜色（文件类型图标），不写跟文字色
//!       pub fn hasChildren(e: *const Entry) bool { ... }    // 可选：子节点还没取回来也能展开（按需加载）
//!       pub fn disabled(e: *const Entry) bool { ... }       // 可选：能经过、展开，不能选中
//!       pub fn canDrop(e: *const Entry, to: kit.TreeMoveTarget) bool { ... }   // 可选：移动时能不能放到这里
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
//! - 移动节点（reorderable，同对面 onMove）：按住一项移出 4px 就是拖（拖着的变淡），指针在一项的上四分之一放在它前面、下四分之一放在后面（画一条线）、
//!   中间放进它里面（描一圈品牌色），放不下的地方（自己和子孙里、canDrop 说不行的）不显示落点；拖到上下边缘自动滚动，在收起的节点里停 0.6 秒展开它。
//!   键盘：Alt + ↑↓ 在同级里挪，Alt + → 放进上一个同级的最后（展开它），Alt + ← 移到父节点后面。松手（或按键）那一帧 `t.moved` 报告
//!   移到哪个节点下的第几位（按移走之后的同级算），调用方改数据；读屏念“X 移到 Y 下第 N 位”。
//! 外观同对面：行是列表行（悬停浅底、选中品牌色浅底和文字、有焦点时当前项浅底、不可用变淡），上下各留 1px；
//! 每层缩进 1.25em；箭头 1.5em 见方、次要色、展开时转 90°；勾选框同 Checkbox。
//! guides：缩进参考线（同 IDEA 的项目树），每一层上级的展开箭头正下方一条 1px 的竖线，贯穿它的子孙各行。
//!
//! 和 vue-tsx-pro 的不同：取数据的函数放在一个编译期的命名空间里；自定义内容是迭代器里的行作用域（不是 renderItem）；
//! 按需加载是报告要加载的节点（`t.load`），调用方取回后放进数据，不是返回 Promise；点击、展开在下一帧生效。
//! 移动是报告（`t.moved`），数据由调用方改（对面还有生成新数组的 moveNode：这边数据结构是调用方自己的）。
//! 未做（记下）：从右到左。不做：拼音匹配（用户 2026-12-03 定）。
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
    /// 拖动时放在一项前面 / 后面的落点线
    drop_line,
    /// 缩进参考线（guides）：一层上级一条竖线，贯穿整行
    guide,
    /// 移动后给读屏念的话（看不见）
    announce,
    pub const component = "tree";
};

/// 移动的目标：放到 parent（null 是第一层）下的第 index 位（从 0 数，按移走之后的同级算；last 是最后）
pub const MoveTarget = struct {
    parent: ?[]const u8,
    index: usize,
    pub const last = std.math.maxInt(usize);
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
    /// 能拖动节点（或按 Alt + 方向键）改变层级和顺序：这一帧的移动在 t.moved，调用方改数据
    reorderable: ?bool = null,
    /// 缩进参考线（同 IDEA 的项目树）
    guides: ?bool = null,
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
    .reorderable = "能拖动节点（或 Alt + 方向键）改变层级与顺序；松手那一帧 t.moved 报告移到哪个节点下的第几位，调用方改数据；取数据的命名空间里的 canDrop 可以拒绝某些落点",
    .guides = "缩进参考线（同 IDEA 的项目树）：每一层上级的展开箭头正下方一条 1px 的竖线，贯穿它的子孙各行",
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
        // 缩进参考线：行里绝对定位、整行高（连上下 1px 的内边距，行与行之间不断），横向位置画的时候算
        .guide = .{
            .layout = .{ .position = .absolute },
            .look = .{ .background = .border },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
            .raw = .{ .left_pct = 0, .top_pct = 0, .width_px = 1, .height_pct = 100 },
        },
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
        // 落点线：贴在一项的上边或下边（压在两行之间），从文字的缩进处到结束边，2px 品牌色（同对面 dropLine）
        .drop_line = .{
            .layout = .{ .position = .absolute, .inset = .{ .left = .none, .right = .none } },
            .look = .{ .background = .accent, .radius = .{ .all = .full } },
            .a11y = .{ .hidden = .on },
            .input = .{ .passthrough = .on },
            .raw = .{ .height_px = 2 },
        },
        .announce = .{ .layout = .{ .position = .absolute, .overflow = .clip }, .a11y = .{ .live = .polite }, .raw = .{ .width_px = 0, .height_px = 0 } },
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
    /// 正在拖的节点（key 的散列，0 是没有）和上一帧的落点
    dragging: u64 = 0,
    drop: ?Spot = null,
    /// 在收起的节点里停着：哪个节点、从什么时候开始（停够 0.6 秒展开它）
    hover_expand: u64 = 0,
    hover_since: f64 = 0,
    /// 最近一次移动给读屏念的话
    announce: [256]u8 = undefined,
    announce_len: usize = 0,
};

/// 拖动的落点：放在哪一项（key 的散列）的前面、后面或里面
const Spot = struct {
    hash: u64,
    zone: enum { before, after, inside },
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
        const has_icon_color = @hasDecl(A, "iconColor");
        const has_lazy = @hasDecl(A, "hasChildren");
        const has_disabled = @hasDecl(A, "disabled");
        const has_can_drop = @hasDecl(A, "canDrop");

        /// 一次移动：把 node（key）移到 target
        pub const Move = struct { node: *const T, key: []const u8, target: MoveTarget };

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
        /// 这一帧的移动（reorderable：拖动松手、Alt + 方向键），调用方按它改数据；在建完各行（end）之后看
        moved: ?Move = null,
        /// 这一帧改了状态（结构变了）：再出一帧
        dirty: bool = false,
        row_px: f32 = 0,
        /// 第一层共有几个节点（不管过滤）：读屏念移到第几位时夹住
        items_len: usize = 0,
        /// 拖着的节点在 rows 里的下标（拖动中）；这一帧指针下的落点
        drag_index: ?usize = null,
        spot_now: ?Spot = null,
        /// 拖动松手的那一帧：松开时的点击不算
        suppress_click: bool = false,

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

        // ─── 移动节点 ───

        fn rowIndex(s: *const Self, hash: u64) ?usize {
            for (s.rows, 0..) |r, i| if (r.hash == hash) return i;
            return null;
        }

        fn sameParent(a: ?u32, b: ?u32) bool {
            if (a) |x| return b != null and b.? == x;
            return b == null;
        }

        /// 第 i 行是不是第 ancestor 行自己或它的子孙（看得见的行里，祖先总是看得见的）
        fn isWithin(s: *const Self, i: usize, ancestor: usize) bool {
            var at: ?usize = i;
            while (at) |a| : (at = if (s.rows[a].parent) |p| p else null) if (a == ancestor) return true;
            return false;
        }

        /// 落点换算成移动的目标（按移走之后的同级算）；放不下（自己和子孙里、canDrop 说不行）时 null
        fn targetOf(s: *const Self, moving: usize, spot: Spot) ?MoveTarget {
            const ri = s.rowIndex(spot.hash) orelse return null;
            if (s.isWithin(ri, moving)) return null;
            const row = s.rows[ri];
            const mv = s.rows[moving];
            var target: MoveTarget = undefined;
            if (spot.zone == .inside) {
                target = .{ .parent = row.key, .index = MoveTarget.last };
            } else {
                const offset: usize = if (spot.zone == .before) row.position - 1 else row.position;
                // 同一层里从前面移过来：移走之后，后面的都往前挪了一位
                const shift: usize = if (sameParent(mv.parent, row.parent) and mv.position <= offset) 1 else 0;
                target = .{ .parent = if (row.parent) |p| s.rows[p].key else null, .index = offset - shift };
            }
            if (has_can_drop and !A.canDrop(mv.node, target)) return null;
            return target;
        }

        /// 报告移动，并告诉读屏移到了哪里
        fn emitMove(s: *Self, moving: usize, target: MoveTarget) void {
            const g = s.g;
            const r = s.rows[moving];
            s.moved = .{ .node = r.node, .key = r.key, .target = target };
            const parent: ?usize = if (target.parent) |pk| s.rowIndex(hashKey(pk)) else null;
            // 移走之后的同级个数：同一层里移动时要去掉自己
            const total: usize = if (parent) |p| (if (childrenOf(s.rows[p].node)) |c| c.len else 0) else s.items_len;
            const same = if (parent) |p| r.parent != null and r.parent.? == p else r.parent == null;
            const position = g.fmt("{d}", .{@min(target.index, total -| @intFromBool(same)) + 1});
            const text = if (parent) |p|
                g.tf(.tree_moved, &.{ A.label(r.node), A.label(s.rows[p].node), position })
            else
                g.tf(.tree_moved_root, &.{ A.label(r.node), position });
            s.in.announce_len = @min(text.len, s.in.announce.len);
            @memcpy(s.in.announce[0..s.in.announce_len], text[0..s.in.announce_len]);
            s.dirty = true;
        }

        /// Alt + ↑↓ 在同级里挪一位，Alt + → 放进上一个同级的最后（展开它，移过去之后还看得见），Alt + ← 移到父节点后面
        fn moveByKey(s: *Self) void {
            const in = &s.g.core.input;
            const cur = s.active orelse return;
            const r = s.rows[cur];
            const parent_key: ?[]const u8 = if (r.parent) |p| s.rows[p].key else null;
            const set_size = if (r.parent) |p| s.rows[p].visible_children else s.root_count;
            var target: ?MoveTarget = null;
            if (in.arrow[1] < 0) {
                if (r.position > 1) target = .{ .parent = parent_key, .index = r.position - 2 };
            } else if (in.arrow[1] > 0) {
                if (r.position < set_size) target = .{ .parent = parent_key, .index = r.position };
            } else if (in.arrow[0] > 0) {
                for (s.rows) |x| if (sameParent(x.parent, r.parent) and x.position + 1 == r.position) {
                    target = .{ .parent = x.key, .index = MoveTarget.last };
                    s.state.expanded.put(s.gpa(), x.key);
                    break;
                };
            } else if (in.arrow[0] < 0) {
                if (r.parent) |p| target = .{ .parent = if (s.rows[p].parent) |pp| s.rows[pp].key else null, .index = s.rows[p].position };
            }
            if (target) |t| if (!has_can_drop or A.canDrop(r.node, t)) s.emitMove(cur, t);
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
            // Alt 按着：方向键是移动节点（内核在 Alt 按着时不移焦点）
            if (in.alt and (s.m.reorderable orelse false)) {
                if (in.arrow[0] != 0 or in.arrow[1] != 0) s.moveByKey();
                return;
            }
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
            /// 拖动的落点在这一项前面 / 后面时画线
            drop: ?@FieldType(Spot, "zone") = null,

            pub fn end(r: RowScope) void {
                if (r.s.g.core.nodes.items.len == r.mark) r.label.leaf(.label_text, A.label(r.node));
                r.label.close();
                // 放在前面 / 后面：从文字的缩进处画一条线，压在两行之间（最后一个孩子：出现、消失不影响前面兄弟的 id）
                if (r.drop) |z| if (z != .inside) {
                    const indent = r.s.m.indent orelse 1.25;
                    var line: ui.KitDiv = .{ .raw = .{ .margin_left_em = @as(f32, @floatFromInt(r.depth)) * indent + 1.75 } };
                    if (z == .before) {
                        line.layout.inset = .{ .left = .none, .right = .none, .top = .none };
                        line.raw.translate_px = .{ 0, -1 };
                    } else {
                        line.layout.inset = .{ .left = .none, .right = .none, .bottom = .none };
                        line.raw.translate_px = .{ 0, 1 };
                    }
                    _ = r.s.g.core.key(0xD7_0B);
                    r.item.leafWith(.drop_line, "", &line);
                };
                r.item.close();
                // 缩进参考线：每一层上级的展开箭头正下方。横向位置都是 em（间距档位 xs 是 0.25em）：
                // 项的起始内边距 xs + 上级的缩进 + 缩进和箭头之间的间距 xs（有缩进时）+ 箭头格子的一半
                if (r.s.m.guides orelse false) {
                    const indent = r.s.m.indent orelse 1.25;
                    for (0..r.depth) |lvl| {
                        const d: f32 = @floatFromInt(lvl);
                        _ = r.s.g.core.key(0x6D1D_E000 + lvl);
                        r.row.leafWith(.guide, "", &.{ .raw = .{ .margin_left_em = 0.25 + d * indent + @as(f32, if (lvl > 0) 0.25 else 0) + 0.75 } });
                    }
                }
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
            // 拖动：拖着的变淡；指针在这一行时按上一帧的位置算落点（上四分之一前面、下四分之一后面、中间里面）
            var zone: ?@FieldType(Spot, "zone") = null;
            if (s.drag_index) |mi| {
                if (mi == i) d.look.opacity = .muted;
                if (g.core.lastRect(row.id())) |rect| {
                    const py = g.core.input.pointer[1];
                    if (rect[3] > 0 and py >= rect[1] and py < rect[1] + rect[3]) {
                        const ratio = (py - rect[1]) / rect[3];
                        const spot: Spot = .{ .hash = r.hash, .zone = if (ratio < 0.25) .before else if (ratio > 0.75) .after else .inside };
                        if (s.targetOf(mi, spot) != null) {
                            s.spot_now = spot;
                            zone = spot.zone;
                        }
                    }
                }
            }
            if (zone == .inside) {
                d.look.ring = .accent;
                d.look.ring_place = .within;
            }
            const item = row.childWith(.item, A.label(r.node), &d);
            item.setDisabled(disabled);
            // 按住一项移出 4px 就是拖（同对面 threshold: 4）
            if ((s.m.reorderable orelse false) and s.in.dragging == 0 and g.core.input.pressed == item.id()) {
                const ip = g.core.input;
                const limit = 4 * g.core.media.scale;
                if (@abs(ip.pointer[0] - ip.press_point[0]) > limit or @abs(ip.pointer[1] - ip.press_point[1]) > limit) {
                    s.in.dragging = r.hash;
                    s.dirty = true;
                }
            }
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
            if (has_icon) if (A.icon(r.node, r.expanded)) |v| {
                const color: ?ui.Color = if (has_icon_color) A.iconColor(r.node) else null;
                item.vectorLeaf(.icon, v, if (color) |c| &.{ .look = .{ .foreground = c } } else null);
            };
            const label = item.childWith(.label, "", if (r.matched) &.{ .text = .{ .weight = .semibold } } else null);

            // 读屏的展开 / 收起（UIA 的 ExpandCollapse、控制端口的 ide_expand）：直接设展开状态，不当成点击（点击是选中）
            //（交互层把展开请求也转成了对它的点击，这里忽略那次点击）
            const expanding = g.core.input.expansion.target == item.id();
            if (expanding and r.expandable) {
                s.in.active = r.hash;
                s.setExpanded(i, g.core.input.expansion.open);
            }
            // 上一帧的点击（节点的 id 按 key 算，滚动、增删都不变）
            const clicked = g.core.input.clicked;
            if (clicked != 0 and !s.suppress_click and !expanding) {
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
            return .{ .s = s, .i = i, .node = r.node, .depth = r.depth, .expanded = r.expanded, .selected = selected, .checked = checked, .active = active, .row = row, .item = item, .label = label, .mark = g.core.nodes.items.len, .drop = zone };
        }

        pub fn end(s: *Self) void {
            while (s.next()) |r| r.end();
            const g = s.g;
            const after = s.rows.len - s.stop;
            if (after > 0) {
                _ = g.core.key(0xAF7E);
                s.el.leafWith(.spacer, "", &.{ .raw = .{ .height_px = @as(f32, @floatFromInt(after)) * s.row_px / g.core.media.scale } });
            }
            if (s.in.dragging != 0) s.dragFrame();
            if (s.in.announce_len > 0) {
                _ = g.core.key(0xA77);
                s.el.leaf(.announce, s.in.announce[0..s.in.announce_len]);
            }
            if (s.dirty) g.core.wakeAt(g.core.input.time);
            s.el.close();
        }

        /// 拖动中每帧：记下落点（松手时用）、拖到上下边缘自动滚动、在收起的节点里停 0.6 秒展开它
        fn dragFrame(s: *Self) void {
            const g = s.g;
            const core = &g.core;
            const now = core.input.time;
            s.in.drop = s.spot_now;
            if (core.lastRect(s.el.id())) |rect| {
                const py = core.input.pointer[1];
                const edge = 32 * core.media.scale;
                if (py < rect[1] + edge) core.scrollBy(s.el.id(), 0, -12 * core.media.scale) else if (py > rect[1] + rect[3] - edge) core.scrollBy(s.el.id(), 0, 12 * core.media.scale);
            }
            const hover: ?usize = if (s.spot_now) |sp| (if (sp.zone == .inside) s.rowIndex(sp.hash) else null) else null;
            const collapsed: ?usize = if (hover) |hi| (if (s.rows[hi].expandable and !s.rows[hi].expanded) hi else null) else null;
            if (collapsed) |hi| {
                if (s.in.hover_expand != s.rows[hi].hash) {
                    s.in.hover_expand = s.rows[hi].hash;
                    s.in.hover_since = now;
                } else if (now - s.in.hover_since >= 0.6) {
                    s.setExpanded(hi, true);
                    s.in.hover_expand = 0;
                }
            } else s.in.hover_expand = 0;
            core.wakeAt(now + 1.0 / 60.0);
        }
    };
}

/// 生成移动之后的新数据（同对面 moveNode）：E 有 key / children / withChildren(node, children) T。
/// 只复制改动路径上的节点和切片，其余共用；新的切片从 a 分配（调用方用 arena，旧数据留到 arena 释放）。
/// 找不到节点或目标父节点时返回 null。
///
///   if (t.moved) |mv| if (try kit.tree.moveNode(Section, Sections, arena, app.sections, mv.key, mv.target)) |next| app.sections = next;
pub fn moveNode(comptime T: type, comptime E: type, a: std.mem.Allocator, items: []const T, key: []const u8, target: MoveTarget) !?[]const T {
    const Ops = struct {
        /// 去掉 key 这个节点：找到了返回新切片并写进 out，没找到原样返回
        fn remove(al: std.mem.Allocator, list: []const T, k: []const u8, out: *?T) ![]const T {
            for (list, 0..) |*n, i| {
                if (std.mem.eql(u8, E.key(n), k)) {
                    out.* = n.*;
                    const next = try al.alloc(T, list.len - 1);
                    @memcpy(next[0..i], list[0..i]);
                    @memcpy(next[i..], list[i + 1 ..]);
                    return next;
                }
                if (E.children(n)) |kids| {
                    const nk = try remove(al, kids, k, out);
                    if (out.* != null) return try replaced(al, list, i, E.withChildren(n, nk));
                }
            }
            return list;
        }

        /// 把 node 放进 parent 的子节点的第 index 位（夹在末尾）；没找到 parent 时 done 不变
        fn insert(al: std.mem.Allocator, list: []const T, parent: []const u8, index: usize, node: T, done: *bool) ![]const T {
            for (list, 0..) |*n, i| {
                if (std.mem.eql(u8, E.key(n), parent)) {
                    done.* = true;
                    return try replaced(al, list, i, E.withChildren(n, try insertAt(al, E.children(n) orelse &.{}, index, node)));
                }
                if (E.children(n)) |kids| {
                    const nk = try insert(al, kids, parent, index, node, done);
                    if (done.*) return try replaced(al, list, i, E.withChildren(n, nk));
                }
            }
            return list;
        }

        fn insertAt(al: std.mem.Allocator, list: []const T, index: usize, node: T) ![]const T {
            const at = @min(index, list.len);
            const next = try al.alloc(T, list.len + 1);
            @memcpy(next[0..at], list[0..at]);
            next[at] = node;
            @memcpy(next[at + 1 ..], list[at..]);
            return next;
        }

        fn replaced(al: std.mem.Allocator, list: []const T, i: usize, node: T) ![]const T {
            const next = try al.dupe(T, list);
            next[i] = node;
            return next;
        }
    };
    var node: ?T = null;
    const without = try Ops.remove(a, items, key, &node);
    const moving = node orelse return null;
    const parent = target.parent orelse return try Ops.insertAt(a, without, target.index, moving);
    var done = false;
    const next = try Ops.insert(a, without, parent, target.index, moving, &done);
    return if (done) next else null;
}

pub fn tree(g: *Gui, comptime T: type, comptime A: type, label: []const u8, items: []const T, state: *TreeState, o: Props) Tree(T, A) {
    const S = Tree(T, A);
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const in = g.state(Internal, el.id() ^ 0x7ee5, .{});
    var s: S = .{ .g = g, .el = el, .state = state, .in = in, .m = m, .rows = &.{} };
    if (!(m.loading orelse false)) s.flatten(items);
    s.items_len = items.len;
    // 拖动：松手那一帧按上一帧的落点报告移动（松开时的点击不算）；拖着时记下它在哪一行
    if (in.dragging != 0) {
        if (g.core.input.pressed == 0) {
            if (in.drop) |spot| if (s.rowIndex(in.dragging)) |mi| if (s.targetOf(mi, spot)) |target| s.emitMove(mi, target);
            in.dragging = 0;
            in.drop = null;
            in.hover_expand = 0;
            s.suppress_click = true;
            s.dirty = true;
        } else s.drag_index = s.rowIndex(in.dragging);
    }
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
        kit.skeleton.listRows(g, 4, 8.75);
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

test "树：读屏的展开 / 收起（有选择时也不变成选中）" {
    var g = kit.testGui();
    defer g.deinit();
    const testing = std.testing;
    var d: TestData = .{ .o = .{ .selection = .single } };
    defer d.state.deinit(testing.allocator);
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 400, .height = 400 });
    for (0..2) |_| try h.frame();
    // 节点的 id 先存下来：Found 里的指针下一帧就失效
    const east = (try h.get(.{ .role = .treeitem, .text = "east" })).node.id;
    try h.frameWith(.{ .expansion = .{ .target = east, .open = true } });
    try h.frame();
    try testing.expect(d.state.expanded.has("east"));
    try testing.expect(!d.state.selected.has("east"));
    try testing.expect(h.find(.{ .role = .treeitem, .text = "sh" }) != null);
    try h.frameWith(.{ .expansion = .{ .target = east, .open = false } });
    try h.frame();
    try testing.expect(!d.state.expanded.has("east"));
}

test "树：缩进参考线每层上级一条，在上级的展开箭头正下方，贯穿整行" {
    var g = kit.testGui();
    defer g.deinit();
    const testing = std.testing;
    var d: TestData = .{ .o = .{ .guides = true } };
    defer d.state.deinit(testing.allocator);
    d.state.expanded.put(testing.allocator, "east");
    d.state.expanded.put(testing.allocator, "zj");
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 400, .height = 400 });
    for (0..2) |_| try h.frame();
    // east、sh、zj、hz、nb、south：第 1 层的 sh、zj 各 1 条，第 2 层的 hz、nb 各 2 条
    try testing.expectEqual(@as(usize, 6), h.count(.{ .component = "tree", .part = "guide" }));
    const guides = try h.all(.{ .component = "tree", .part = "guide" });
    const toggles = try h.all(.{ .component = "tree", .part = "toggle" });
    const rows = try h.all(.{ .component = "tree", .part = "row" });
    // 第一条（sh 行）在 east 的箭头中间、和行一样高；第二层的那条在 zj 的箭头中间
    try testing.expectApproxEqAbs(toggles[0].box.x + toggles[0].box.w / 2, guides[0].box.x, 1);
    try testing.expectApproxEqAbs(rows[1].box.h, guides[0].box.h, 0.5);
    try testing.expectApproxEqAbs(toggles[2].box.x + toggles[2].box.w / 2, guides[3].box.x, 1);
}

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

/// 移动的测试：记下最近一次移动（key、目标父节点、位置）
const MoveData = struct {
    state: TreeState = .{},
    moved: ?struct { key: []const u8, parent: ?[]const u8, index: usize } = null,
    fn build(g: *Gui, d: *@This()) void {
        var t = g.tree(Node, Acc, "地区", &sample, &d.state, .{ .reorderable = true, .raw = .{ .max_height_px = 300 } });
        t.end();
        if (t.moved) |mv| d.moved = .{ .key = mv.key, .parent = mv.target.parent, .index = mv.target.index };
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

test "树移动：Alt + ↓ 同级里往后挪、Alt + → 放进上一个同级的最后（展开它）、Alt + ← 移到父节点后面；读屏念移到哪里" {
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: MoveData = .{};
    defer d.state.deinit(t.allocator);
    d.state.expanded.put(t.allocator, "east");
    var h = ui.Harness(Gui, *MoveData).init(&g, &d, MoveData.build, .{ .width = 400, .height = 400 });
    try h.frame();
    // 行：east、sh、zj、south；焦点到树上、↓ 到 sh
    try h.press(.tab);
    try h.press(.down);
    try h.press(.alt_down);
    try t.expectEqualStrings("sh", d.moved.?.key);
    try t.expectEqualStrings("east", d.moved.?.parent.?);
    try t.expectEqual(@as(usize, 1), d.moved.?.index);
    try h.frame();
    _ = try h.get(.{ .component = "tree", .part = "announce", .text = "sh移到east下第 2 位" });
    // zj 的上一个同级是 sh：放进 sh 的最后，sh 展开
    try h.press(.down);
    try h.press(.alt_right);
    try t.expectEqualStrings("zj", d.moved.?.key);
    try t.expectEqualStrings("sh", d.moved.?.parent.?);
    try t.expectEqual(MoveTarget.last, d.moved.?.index);
    try t.expect(d.state.expanded.has("sh"));
    // zj 的父节点是 east（第一层第 1 位）：Alt + ← 移到 east 后面
    try h.press(.alt_left);
    try t.expect(d.moved.?.parent == null);
    try t.expectEqual(@as(usize, 1), d.moved.?.index);
    try h.frame();
    _ = try h.get(.{ .component = "tree", .part = "announce", .text = "zj移到第一层第 2 位" });
}

test "树移动：拖动一项到另一项的下半部是放在后面、中间是放进里面（描品牌色圈）；拖到自己的子孙上不放；松手不算点击" {
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: MoveData = .{};
    defer d.state.deinit(t.allocator);
    d.state.expanded.put(t.allocator, "east");
    var h = ui.Harness(Gui, *MoveData).init(&g, &d, MoveData.build, .{ .width = 400, .height = 400 });
    try h.frame();
    try h.frame();
    const sh = try h.get(.{ .component = "tree", .part = "item", .text = "sh" });
    const south = try h.get(.{ .component = "tree", .part = "item", .text = "south" });
    // 按住 sh、拖到 south 的下四分之一：落点线，松手放在 south 后面（第一层第 2 位）
    h.pointer.x = sh.box.x + 40;
    h.pointer.y = sh.box.y + sh.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.y = south.box.y + south.box.h * 0.9;
    try h.frame();
    try h.frame();
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "tree", .part = "drop_line" }));
    h.pointer.down = false;
    try h.frame();
    try t.expectEqualStrings("sh", d.moved.?.key);
    try t.expect(d.moved.?.parent == null);
    try t.expectEqual(@as(usize, 2), d.moved.?.index);
    try t.expectEqual(@as(usize, 0), d.state.selected.count());
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "tree", .part = "drop_line" }));
    // 按住 east、拖到 south 中间：放进 south（它描品牌色圈）；拖到自己的子孙 zj 上没有落点
    d.moved = null;
    const east = try h.get(.{ .component = "tree", .part = "item", .text = "east" });
    const zj = try h.get(.{ .component = "tree", .part = "item", .text = "zj" });
    h.pointer.x = east.box.x + 40;
    h.pointer.y = east.box.y + east.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.y = zj.box.y + zj.box.h / 2;
    try h.frame();
    try h.frame();
    try t.expectEqual(ui.Color.unset, (try h.get(.{ .component = "tree", .part = "item", .text = "zj" })).node.props.look.ring);
    h.pointer.y = south.box.y + south.box.h / 2;
    try h.frame();
    try h.frame();
    try t.expectEqual(ui.Color.accent, (try h.get(.{ .component = "tree", .part = "item", .text = "south" })).node.props.look.ring);
    h.pointer.down = false;
    try h.frame();
    try t.expectEqualStrings("east", d.moved.?.key);
    try t.expectEqualStrings("south", d.moved.?.parent.?);
    try t.expectEqual(MoveTarget.last, d.moved.?.index);
}

test "树移动：moveNode 生成新数据：同级里挪、放进别的节点、移到第一层；没动的子树共用" {
    const Edit = struct {
        pub fn key(n: *const Node) []const u8 {
            return n.name;
        }
        pub fn children(n: *const Node) ?[]const Node {
            return n.children;
        }
        pub fn withChildren(n: *const Node, kids: []const Node) Node {
            var out = n.*;
            out.children = kids;
            return out;
        }
    };
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // sh 挪到 east 下第 2 位：east 的子节点变成 zj、sh；south 没动（共用）
    const a1 = (try moveNode(Node, Edit, a, &sample, "sh", .{ .parent = "east", .index = 1 })).?;
    try t.expectEqualStrings("zj", a1[0].children.?[0].name);
    try t.expectEqualStrings("sh", a1[0].children.?[1].name);
    try t.expectEqual(sample[1].children.?.ptr, a1[1].children.?.ptr);
    // hz 放进 south 的最后
    const a2 = (try moveNode(Node, Edit, a, a1, "hz", .{ .parent = "south", .index = MoveTarget.last })).?;
    try t.expectEqualStrings("hz", a2[1].children.?[1].name);
    try t.expectEqual(@as(usize, 1), a2[0].children.?[0].children.?.len);
    // zj 移到第一层最前面
    const a3 = (try moveNode(Node, Edit, a, a2, "zj", .{ .parent = null, .index = 0 })).?;
    try t.expectEqualStrings("zj", a3[0].name);
    try t.expectEqual(@as(usize, 3), a3.len);
    // 找不到节点或目标
    try t.expect((try moveNode(Node, Edit, a, a3, "没有", .{ .parent = null, .index = 0 })) == null);
    try t.expect((try moveNode(Node, Edit, a, a3, "sh", .{ .parent = "没有", .index = 0 })) == null);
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
