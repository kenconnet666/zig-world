//! 无障碍树的数据模型（平台无关）：界面每帧生成一棵给读屏、语音控制和 agent 看的树（`ui.a11y.build`），
//! 平台层把它交给系统的无障碍接口（Windows 是 UIA，`windows/uia.zig`）。移植自 world_engine 的 crates/a11y
//! （模型参考 AccessKit 和 Chromium 的无障碍树）。放在 platform 是因为 UIA 提供者要读它、而 platform 不能依赖界面层
//! （world_engine 也是单独一个 crate，自己定的）。
//!
//! - 节点按先序放在数组里，根（窗口）在最前；父、第一个孩子、下一个兄弟都是下标，UIA 的导航直接查；
//! - 边框是窗口客户区里的物理像素，换成屏幕坐标由平台层做；
//! - 树是不可变的快照，带引用计数：引擎线程建好交给窗口，UIA 在别的线程读，换下来的最后一个读者释放；
//! - 读屏要操作界面（点击、聚焦、设值）时发 `ActionRequest` 事件，界面当普通输入处理，不让外部线程直接改界面状态。
const std = @import("std");

pub const none: u32 = std.math.maxInt(u32);
/// 根节点（窗口）的 id；元素 id 是散列出来的，不会是 0
pub const root_id: u64 = 0;

/// 角色（读屏念"按钮""输入框"的依据）。成员名和界面的 `ui.Role` 一致（界面按名字换过来）；generic 是没写角色
pub const Role = enum(u8) { generic, group, button, link, checkbox, radio, @"switch", textbox, slider, spinbutton, combobox, listbox, option, menu, menuitem, menuitemcheckbox, menuitemradio, toolbar, dialog, alertdialog, tab, tabpanel, tree, treeitem, grid, row, cell, columnheader, heading, image, status, alert, progressbar, meter, tooltip, separator, text, window, banner, navigation, main, complementary, contentinfo, region, list, listitem, tablist, table, rowheader };
/// 三态（勾选、展开、选中）：unset 是这个控件没有这种状态
pub const Tri = enum(u4) { unset, no, yes, mixed };
/// 一组相关项中的当前位置，对应 ARIA current。none 可显式清除配方中的当前标记。
pub const Current = enum(u4) { unset, none, page, step, location, date, time, true };
/// 实时区域：出现、文字变了时读屏主动念
pub const Live = enum(u4) { unset, off, polite, assertive };

pub const Rect = struct { x: f32 = 0, y: f32 = 0, w: f32 = 0, h: f32 = 0 };

/// 读屏可以请求的操作
pub const Actions = packed struct(u8) {
    click: bool = false,
    focus: bool = false,
    set_value: bool = false,
    set_expanded: bool = false,
    scroll_into_view: bool = false,
    _pad: u3 = 0,
};

/// 快照里的逻辑格位，左上角从零起。合并格只存一次，行列范围包含它覆盖的每个位置。
pub const CellRange = struct {
    row: u32,
    column: u32,
    rows: u32 = 1,
    columns: u32 = 1,

    pub fn contains(r: CellRange, row: u32, col: u32) bool {
        return row >= r.row and row - r.row < r.rows and col >= r.column and col - r.column < r.columns;
    }

    pub fn sharesHeader(r: CellRange, h: CellRange, role: Role) bool {
        return if (role == .rowheader)
            r.row < h.row +| h.rows and h.row < r.row +| r.rows
        else
            r.column < h.column +| h.columns and h.column < r.column +| r.columns;
    }
};

/// 范围值使用控件绑定的数据单位，读屏用的格式化文字另外保存在 Node.value。
pub const RangeValue = struct {
    value: ?f64,
    min: f64,
    max: f64,
    small: ?f64 = null,
    large: ?f64 = null,
    readonly: bool,

    pub fn accepts(r: RangeValue, value: f64) bool {
        return std.math.isFinite(value) and value >= r.min and value <= r.max;
    }
};

/// 物理像素。快照只给至少在一个方向可滚动的容器保存这份数据。
pub const ScrollAxis = struct {
    offset: f32 = 0,
    max: f32 = 0,
    view: f32 = 0,

    pub fn scrollable(s: ScrollAxis) bool {
        return s.max > 0 and s.view > 0;
    }

    pub fn percent(s: ScrollAxis) f64 {
        return if (s.scrollable()) @as(f64, std.math.clamp(s.offset, 0, s.max)) * 100 / s.max else -1;
    }

    pub fn viewPercent(s: ScrollAxis) f64 {
        return if (s.scrollable()) @as(f64, s.view) * 100 / (@as(f64, s.view) + s.max) else 100;
    }
};

pub const Scroll = [2]ScrollAxis;
pub const ScrollAmount = enum(i32) { page_back, line_back, unchanged, page_forward, line_forward };
pub const ScrollRequest = union(enum) {
    /// -1 表示这个方向保持原位。
    percent: [2]f64,
    by: [2]ScrollAmount,

    pub fn validate(req: ScrollRequest, scroll: Scroll) error{ InvalidPercent, UnavailableAxis }!void {
        for (scroll, 0..) |axis, i| {
            switch (req) {
                .percent => |p| {
                    if (p[i] == -1) continue;
                    if (!std.math.isFinite(p[i]) or p[i] < 0 or p[i] > 100) return error.InvalidPercent;
                },
                .by => |steps| if (steps[i] == .unchanged) continue,
            }
            if (!axis.scrollable()) return error.UnavailableAxis;
        }
    }
};

pub const GridCell = struct { id: u64, owner: u64, range: CellRange, role: Role };

pub const Grid = struct {
    rows: u32 = 0,
    columns: u32,
    cells: []const GridCell = &.{},
    has_headers: bool = false,
    /// 定高虚拟表体，表头占第零行。行高以物理像素计，与滚动偏移同单位。
    virtual_body: ?struct { id: u64, row_height: f32 } = null,

    pub fn hasRow(g: *const Grid, row: u32) bool {
        for (g.cells) |cell| if (row >= cell.range.row and row - cell.range.row < cell.range.rows) return true;
        return false;
    }

    pub fn at(g: *const Grid, row: u32, col: u32) ?u64 {
        for (g.cells) |cell| if (cell.range.contains(row, col)) return cell.id;
        return null;
    }
};

pub const Node = struct {
    id: u64,
    role: Role,
    /// 读屏念的名字
    name: []const u8 = "",
    /// 补充说明（快捷键、权限要求等）
    description: []const u8 = "",
    /// 输入框里的文字、滑块的读数等
    value: ?[]const u8 = null,
    /// 标题的级别 1～6（0 是不是标题）
    level: u3 = 0,
    position_in_set: ?i32 = null,
    size_of_set: ?i32 = null,
    hierarchy_level: ?i32 = null,
    grid: ?*const Grid = null,
    grid_cell: ?*const GridCell = null,
    range: ?*const RangeValue = null,
    scroll: ?*const Scroll = null,
    /// 窗口客户区里的边框（物理像素）
    bounds: Rect,
    /// 裁掉祖先（滚动容器等）以外后看得见的部分
    visible: Rect,
    parent: u32 = none,
    first_child: u32 = none,
    next_sibling: u32 = none,
    /// 建树用：最后一个孩子（挂下一个孩子时接到它后面）
    last_child: u32 = none,
    checked: Tri = .unset,
    expanded: Tri = .unset,
    selected: Tri = .unset,
    current: Current = .unset,
    live: Live = .unset,
    disabled: bool = false,
    busy: bool = false,
    focusable: bool = false,
    required: bool = false,
    invalid: bool = false,
    /// 密码框（UIA IsPassword）
    password: bool = false,
    /// 选择容器（列表、树、标签列）可以多选（UIA Selection.CanSelectMultiple，同 aria-multiselectable）
    multiselectable: bool = false,
    /// 被裁掉了，用户现在看不到（仍在树里，读屏可以请求滚到可见）
    offscreen: bool = false,
    actions: Actions = .{},

    pub fn isLive(n: *const Node) bool {
        return n.live == .polite or n.live == .assertive;
    }
};

/// 一帧的无障碍树（快照）。名字等文字在自己的 arena 里
pub const Tree = struct {
    arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    /// id → 下标
    index: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// 有键盘焦点的节点
    focus: ?u64 = null,
    refs: std.atomic.Value(u32) = .init(1),

    /// 建一棵空树（引用计数 1）
    pub fn create(gpa: std.mem.Allocator) !*Tree {
        const tr = try gpa.create(Tree);
        tr.* = .{ .arena = .init(gpa) };
        return tr;
    }

    pub fn retain(tr: *Tree) *Tree {
        _ = tr.refs.fetchAdd(1, .monotonic);
        return tr;
    }

    /// 最后一个引用放掉时释放整棵树
    pub fn release(tr: *Tree) void {
        if (tr.refs.fetchSub(1, .acq_rel) != 1) return;
        const gpa = tr.arena.child_allocator;
        tr.nodes.deinit(gpa);
        tr.index.deinit(gpa);
        tr.arena.deinit();
        gpa.destroy(tr);
    }

    /// 文字（拼出来的名字等）分配在这里，和树同生命周期
    pub fn allocator(tr: *Tree) std.mem.Allocator {
        return tr.arena.allocator();
    }

    /// 加根节点（窗口），先序里第一个
    pub fn addRoot(tr: *Tree, bounds: Rect) !void {
        std.debug.assert(tr.nodes.items.len == 0);
        try tr.nodes.append(tr.arena.child_allocator, .{ .id = root_id, .role = .window, .bounds = bounds, .visible = bounds });
    }

    /// 按先序加一个节点，挂到 `parent`（下标）的孩子末尾；返回它的下标
    pub fn add(tr: *Tree, parent: u32, node: Node) !u32 {
        const i: u32 = @intCast(tr.nodes.items.len);
        var n = node;
        n.parent = parent;
        try tr.nodes.append(tr.arena.child_allocator, n);
        const p = &tr.nodes.items[parent];
        if (p.last_child == none) p.first_child = i else tr.nodes.items[p.last_child].next_sibling = i;
        p.last_child = i;
        return i;
    }

    /// 加完节点后调用：建 id 索引、记下焦点
    pub fn finish(tr: *Tree, focus: ?u64) !void {
        try tr.index.ensureTotalCapacity(tr.arena.child_allocator, @intCast(tr.nodes.items.len));
        for (tr.nodes.items, 0..) |n, i| tr.index.putAssumeCapacity(n.id, @intCast(i));
        for (tr.nodes.items) |n| if (n.grid) |grid| {
            for (grid.cells) |*cell| tr.nodes.items[tr.index.get(cell.id).?].grid_cell = cell;
        };
        tr.focus = focus;
    }

    pub fn get(tr: *const Tree, id: u64) ?*const Node {
        const i = tr.index.get(id) orelse return null;
        return &tr.nodes.items[i];
    }

    pub fn indexOf(tr: *const Tree, id: u64) ?u32 {
        return tr.index.get(id);
    }

    pub fn root(tr: *const Tree) ?*const Node {
        return if (tr.nodes.items.len > 0) &tr.nodes.items[0] else null;
    }

    /// 客户区里 (x, y) 处最里层的节点（先序靠后的画在上面）
    pub fn hitTest(tr: *const Tree, x: f32, y: f32) ?u64 {
        var i = tr.nodes.items.len;
        while (i > 1) {
            i -= 1;
            const n = &tr.nodes.items[i];
            const v = n.visible;
            if (!n.offscreen and x >= v.x and x < v.x + v.w and y >= v.y and y < v.y + v.h) return n.id;
        }
        return null;
    }

    pub const WriteOptions = struct {
        /// 边框除以它换成逻辑像素（窗口的缩放比例）
        scale: f32 = 1,
        /// 每个节点写上 `#id`（agent 操作时指定目标用）
        ids: bool = false,
        /// 只写角色、名字、值里包含这段文字的节点和它们的祖先（不分 ASCII 大小写）
        filter: ?[]const u8 = null,
        /// 只写到这一层
        max_depth: ?usize = null,
    };

    /// 整棵树写成文字：一行一个节点，角色「名字」、说明、值、状态、焦点、位置（逻辑像素），孩子缩进两格
    pub fn write(tr: *const Tree, w: *std.Io.Writer, opts: WriteOptions) !void {
        if (tr.nodes.items.len == 0) return;
        var keep: ?[]bool = null;
        var buf: [4096]bool = undefined;
        if (opts.filter) |f| if (tr.nodes.items.len <= buf.len) {
            const k = buf[0..tr.nodes.items.len];
            @memset(k, false);
            for (tr.nodes.items, 0..) |*n, i| if (matches(n, f)) {
                var at: u32 = @intCast(i);
                while (at != none and !k[at]) : (at = tr.nodes.items[at].parent) k[at] = true;
            };
            keep = k;
        };
        try tr.writeNode(w, 0, 0, opts, keep);
    }

    fn matches(n: *const Node, f: []const u8) bool {
        return std.ascii.findIgnoreCase(n.name, f) != null or std.ascii.findIgnoreCase(@tagName(n.role), f) != null or
            (if (n.value) |v| std.ascii.findIgnoreCase(v, f) != null else false);
    }

    fn writeNode(tr: *const Tree, w: *std.Io.Writer, i: u32, depth: usize, opts: WriteOptions, keep: ?[]const bool) !void {
        if (keep) |k| if (!k[i]) return;
        const n = &tr.nodes.items[i];
        const px = struct {
            fn f(v: f32, scale: f32) f32 {
                return @round(v / scale * 10) / 10;
            }
        }.f;
        try w.splatByteAll(' ', 2 * depth);
        try w.print("{t}「{s}」", .{ n.role, n.name });
        if (opts.ids and n.id != root_id) try w.print(" #{x}", .{n.id});
        if (n.description.len != 0) try w.print(" 说明「{s}」", .{n.description});
        inline for (.{ "position_in_set", "size_of_set", "hierarchy_level" }) |field| {
            if (@field(n, field)) |value| try w.print(" {s}={d}", .{ field, value });
        }
        if (n.current != .unset) try w.print(" current={t}", .{n.current});
        if (n.isLive()) try w.print(" live={t}", .{n.live});
        if (n.value) |v| {
            // 一行一个节点：多行或很长的值（编辑器里的整个文件）只显示第一行的开头，标上共几行、多少字节
            const max_shown = 160;
            const first_line = v[0 .. std.mem.findScalar(u8, v, '\n') orelse v.len];
            if (first_line.len == v.len and v.len <= max_shown) {
                try w.print(" 值「{s}」", .{v});
            } else {
                var end = @min(first_line.len, max_shown);
                while (end > 0 and end < first_line.len and first_line[end] & 0xC0 == 0x80) end -= 1;
                try w.print(" 值「{s}…」（{d} 行，{d} 字节）", .{ first_line[0..end], std.mem.countScalar(u8, v, '\n') + 1, v.len });
            }
            if (n.actions.set_value) try w.writeAll(" writable");
        }
        inline for (.{ "disabled", "busy", "focusable", "required", "invalid", "offscreen" }) |flag| {
            if (@field(n, flag)) try w.print(" {s}", .{flag});
        }
        inline for (.{ "checked", "expanded", "selected" }) |tri| {
            if (@field(n, tri) != .unset) try w.print(" {s}={t}", .{ tri, @field(n, tri) });
        }
        if (tr.focus == n.id and n.id != 0) try w.writeAll(" 焦点");
        try w.print("  {d},{d} {d}×{d}\n", .{ px(n.bounds.x, opts.scale), px(n.bounds.y, opts.scale), px(n.bounds.w, opts.scale), px(n.bounds.h, opts.scale) });
        if (opts.max_depth) |m| if (depth >= m) return;
        var ch = n.first_child;
        while (ch != none) : (ch = tr.nodes.items[ch].next_sibling) try tr.writeNode(w, ch, depth + 1, opts, keep);
    }

    /// 按引用找节点：`#十六进制 id`，或者名字（先找名字一样的，再找包含它的，不分 ASCII 大小写）；role 给了就只算这个角色；
    /// nth 是第几个（从 0 起，按先序）。看不见的（offscreen）排在看得见的后面
    pub fn find(tr: *const Tree, ref: []const u8, role: ?[]const u8, nth: usize) ?u64 {
        if (ref.len > 1 and ref[0] == '#') {
            const id = std.fmt.parseInt(u64, ref[1..], 16) catch return null;
            return if (tr.index.contains(id)) id else null;
        }
        for ([_]bool{ true, false }) |exact| for ([_]bool{ false, true }) |hidden| {
            var k: usize = 0;
            for (tr.nodes.items) |*n| {
                if (n.id == root_id or n.offscreen != hidden) continue;
                if (role) |r| if (!std.mem.eql(u8, @tagName(n.role), r)) continue;
                const hit = if (exact) std.ascii.eqlIgnoreCase(n.name, ref) else std.ascii.findIgnoreCase(n.name, ref) != null;
                if (!hit) continue;
                if (k == nth) return n.id;
                k += 1;
            }
        };
        return null;
    }
};

/// 读屏请求的操作（当普通输入交给界面）
pub const Action = union(enum) {
    click,
    focus,
    /// 文字在事件缓冲里，活到下一次 poll
    set_value: []const u8,
    set_range: f64,
    set_expanded: bool,
    scroll_into_view,
    scroll: ScrollRequest,
    /// 将定高虚拟容器滚到逻辑行对应的纵向偏移，交由引擎线程处理。
    scroll_to_y: f32,
};

pub const ActionRequest = struct { target: u64, action: Action };

// ─── 前后两棵树的变化 ───

/// 一个节点哪些方面变了
pub const Changed = packed struct(u8) {
    role: bool = false,
    name: bool = false,
    value: bool = false,
    bounds: bool = false,
    /// 禁用、可聚焦、勾选 / 展开 / 选中、看不见、必填、出错、忙、实时、动作
    state: bool = false,
    children: bool = false,
    description: bool = false,
    grid_item: bool = false,

    pub fn any(c: Changed) bool {
        return @as(u8, @bitCast(c)) != 0;
    }
};

pub const Change = union(enum) {
    added: u64,
    removed: u64,
    updated: struct { id: u64, what: Changed },
    /// 键盘焦点换了
    focus: struct { from: ?u64, to: ?u64 },
};

/// `old` 到 `new` 的变化：先是移除，再是新增和更新（按新树的先序），最后是焦点
pub fn diff(old: *const Tree, new: *const Tree, gpa: std.mem.Allocator, out: *std.ArrayList(Change)) !void {
    for (old.nodes.items) |n| if (new.get(n.id) == null) try out.append(gpa, .{ .removed = n.id });
    for (new.nodes.items) |*n| {
        const o = old.get(n.id) orelse {
            try out.append(gpa, .{ .added = n.id });
            continue;
        };
        const what = changed(old, o, new, n);
        if (what.any()) try out.append(gpa, .{ .updated = .{ .id = n.id, .what = what } });
    }
    if (old.focus != new.focus) try out.append(gpa, .{ .focus = .{ .from = old.focus, .to = new.focus } });
}

fn optEql(a: ?[]const u8, b: ?[]const u8) bool {
    return if (a) |x| (if (b) |y| std.mem.eql(u8, x, y) else false) else b == null;
}

fn changed(old_tree: *const Tree, o: *const Node, new_tree: *const Tree, n: *const Node) Changed {
    const eql = std.mem.eql;
    return .{
        .role = o.role != n.role,
        .name = !eql(u8, o.name, n.name),
        .description = !eql(u8, o.description, n.description),
        .value = !optEql(o.value, n.value),
        .bounds = !std.meta.eql(o.bounds, n.bounds) or !std.meta.eql(o.visible, n.visible),
        .state = (if (o.scroll) |old| (if (n.scroll) |new| !std.meta.eql(old.*, new.*) else true) else n.scroll != null) or (if (o.range) |old| (if (n.range) |new| !std.meta.eql(old.*, new.*) else true) else n.range != null) or o.disabled != n.disabled or o.focusable != n.focusable or o.checked != n.checked or o.expanded != n.expanded or
            o.selected != n.selected or o.current != n.current or o.offscreen != n.offscreen or o.required != n.required or o.invalid != n.invalid or o.password != n.password or
            o.busy != n.busy or o.live != n.live or o.actions != n.actions or o.level != n.level or
            o.position_in_set != n.position_in_set or o.size_of_set != n.size_of_set or o.hierarchy_level != n.hierarchy_level,
        .children = !sameChildren(old_tree, o, new_tree, n) or !sameGrid(o.grid, n.grid),
        .grid_item = if (o.grid_cell) |old| (if (n.grid_cell) |new| old.owner != new.owner or !std.meta.eql(old.range, new.range) else true) else n.grid_cell != null,
    };
}

fn sameGrid(old: ?*const Grid, new: ?*const Grid) bool {
    const a = old orelse return new == null;
    const b = new orelse return false;
    if (a.rows != b.rows or a.columns != b.columns or a.has_headers != b.has_headers or a.cells.len != b.cells.len) return false;
    for (a.cells, b.cells) |left, right| if (!std.meta.eql(left, right)) return false;
    return true;
}

fn sameChildren(old_tree: *const Tree, o: *const Node, new_tree: *const Tree, n: *const Node) bool {
    var a = o.first_child;
    var b = n.first_child;
    while (a != none and b != none) {
        if (old_tree.nodes.items[a].id != new_tree.nodes.items[b].id) return false;
        a = old_tree.nodes.items[a].next_sibling;
        b = new_tree.nodes.items[b].next_sibling;
    }
    return a == none and b == none;
}

const testing = std.testing;

fn testTree(buttons: []const struct { u64, []const u8 }, focus: ?u64) !*Tree {
    const tr = try Tree.create(testing.allocator);
    errdefer tr.release();
    try tr.addRoot(.{ .w = 100, .h = 100 });
    for (buttons) |b| _ = try tr.add(0, .{ .id = b[0], .role = .button, .name = b[1], .focusable = true, .bounds = .{}, .visible = .{} });
    try tr.finish(focus);
    return tr;
}

test "无障碍树的变化：没变没有；改名只报名字；增删时父节点的孩子也变；焦点" {
    var out: std.ArrayList(Change) = .empty;
    defer out.deinit(testing.allocator);
    const a = try testTree(&.{.{ 2, "保存" }}, null);
    defer a.release();
    try diff(a, a, testing.allocator, &out);
    try testing.expectEqual(@as(usize, 0), out.items.len);

    const b = try testTree(&.{.{ 2, "另存为" }}, null);
    defer b.release();
    try diff(a, b, testing.allocator, &out);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expectEqual(Changed{ .name = true }, out.items[0].updated.what);

    out.clearRetainingCapacity();
    const c = try testTree(&.{.{ 3, "删除" }}, 3);
    defer c.release();
    try diff(a, c, testing.allocator, &out);
    try testing.expectEqual(@as(u64, 2), out.items[0].removed);
    try testing.expectEqual(Changed{ .children = true }, out.items[1].updated.what);
    try testing.expectEqual(@as(u64, 3), out.items[2].added);
    try testing.expectEqual(@as(?u64, 3), out.items[3].focus.to);
    // 引用计数：多拿一份再放掉，树还在
    _ = c.retain();
    c.release();
    try testing.expectEqualStrings("删除", c.get(3).?.name);
}
