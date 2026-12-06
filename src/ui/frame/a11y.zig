//! 无障碍树的生成：每帧排版之后从节点树挑出有语义的节点，建成 `platform.a11y.Tree`（数据模型和前后比较在 platform，
//! UIA 提供者吃它）。规则移植自 world_engine 的 crates/ui/src/a11y.rs：
//!
//! - 进树的节点：写了角色、标签、实时区域，能聚焦，或者是有文字的叶子；纯布局用的容器折叠掉，孩子挂到最近的进树的祖先上。
//!   `a11y.hidden` 的整棵子树不进。没写角色的文字叶子当静态文字（`text`）。
//! - 名字：`a11y.label`；没有时静态文字用它自己的文字，按钮这类"名字取自内容"的角色把里面的文字拼起来
//!   （里面的静态文字就不再单独进树，免得读两遍）。
//! - 浮层按层从下到上挂在根（窗口）后面；有模态浮层时只留模态的和更高层的（下面的读屏也看不到）。
//! - 边框是窗口客户区里的物理像素；看得见的范围裁掉了祖先（滚动容器等）以外的部分，完全裁掉的标 offscreen。
//! - 动作：能聚焦的可以聚焦；能聚焦或手形光标、不是输入框、没禁用的可以点击；输入框可以设值；有展开状态的可以展开。
const std = @import("std");
const model = @import("platform").a11y;
const node_tree = @import("../node_tree.zig");
const arrange_mod = @import("arrange.zig");
const t = @import("../style/tokens.zig");
const Core = node_tree.Core;
const Arranged = arrange_mod.Arranged;
pub const none = model.none;

pub const Tree = model.Tree;
pub const Node = model.Node;
pub const Change = model.Change;
pub const RangeValue = model.RangeValue;
pub const diff = model.diff;

/// 数值范围随控件状态保活，构建无障碍快照时再复制给平台线程。
pub fn setRange(core: *Core, id: u64, range: RangeValue) void {
    core.state(RangeValue, id, range).* = range;
}

/// 往空树（`Tree.create` 出来的）里建这一帧的无障碍树。`viewport` 是窗口客户区大小（物理像素），`focused` 是键盘焦点的节点 id
pub fn build(tr: *Tree, core: *const Core, arranged: *const Arranged, viewport: [2]f32, focused: u64) !void {
    try tr.addRoot(.{ .w = viewport[0], .h = viewport[1] });
    const nodes = core.nodes.items;
    var b: Builder = .{ .tr = tr, .core = core, .a = arranged, .included = try tr.allocator().alloc(u32, nodes.len) };
    @memset(b.included, none);
    // 主内容：顶层节点（浮层的根另外按层挂）；有模态浮层时主内容和更低的浮层都不进
    const modal_layer: ?t.Layer = if (arranged.modal) |m| arranged.layers[m] else null;
    if (modal_layer == null) {
        for (nodes, 0..) |n, i| if (n.parent == node_tree.no_parent and !Arranged.isOverlayRoot(n.props)) try b.visit(@intCast(i), 0, false, false);
    }
    // 浮层：按层从下到上，同层按先序；模态那一层里只留模态浮层和画在它上面的（先序在它后面的）
    inline for (.{ t.Layer.raised, t.Layer.overlay, t.Layer.top }) |layer| {
        if (modal_layer == null or @backingInt(layer) >= @backingInt(modal_layer.?)) {
            for (nodes, 0..) |n, i| if (Arranged.isOverlayRoot(n.props) and n.props.layout.layer == layer) {
                if (modal_layer != null and layer == modal_layer.? and i < arranged.modal.?) continue;
                try b.visit(@intCast(i), 0, false, false);
            };
        }
    }
    try tr.finish(b.focusOf(focused));
}

/// 名字取自里面的文字的角色（按钮里的文字就是按钮的名字）；这类节点里的静态文字不再单独进树
pub fn namesFromContent(role: model.Role) bool {
    return switch (role) {
        .button, .link, .checkbox, .radio, .@"switch", .menuitem, .menuitemcheckbox, .menuitemradio, .tab, .treeitem, .option, .cell, .columnheader, .rowheader, .heading, .text, .tooltip, .status, .alert => true,
        else => false,
    };
}

/// 界面的角色换成模型的（成员同名；没写是 generic）
fn roleOf(r: t.Role) model.Role {
    return switch (r) {
        .unset, .none => .generic,
        inline else => |x| @field(model.Role, @tagName(x)),
    };
}

fn triOf(v: t.Tri) model.Tri {
    return switch (v) {
        inline else => |x| @field(model.Tri, @tagName(x)),
    };
}

fn liveOf(v: t.Live) model.Live {
    return switch (v) {
        inline else => |x| @field(model.Live, @tagName(x)),
    };
}

/// 静态表格按文档顺序放格子。条纹着色与无障碍树使用相同的行列和合并规则。
pub const TableCursor = struct {
    occupied: []u32,
    row: u32 = 0,
    column: u32 = 0,

    pub fn init(a: std.mem.Allocator, columns: u32) !TableCursor {
        const occupied = try a.alloc(u32, @max(1, columns));
        @memset(occupied, 0);
        return .{ .occupied = occupied };
    }

    pub fn advance(c: *TableCursor, d: *const @import("../style/props.zig").Div) model.CellRange {
        const columns: u32 = @intCast(c.occupied.len);
        const across = if (d.layout.span == .full) columns else @min(columns, @max(1, @as(u32, d.raw.column_span orelse d.layout.span.value())));
        const down: u32 = @max(1, d.raw.row_span orelse d.layout.row_span.value());
        while (true) {
            if (c.column + across > columns) {
                c.row += 1;
                c.column = 0;
            }
            const end = c.column + across;
            for (c.column..end) |i| {
                if (c.occupied[i] > c.row) {
                    c.column = @intCast(i + 1);
                    break;
                }
            } else {
                const range: model.CellRange = .{ .row = c.row, .column = c.column, .rows = down, .columns = across };
                @memset(c.occupied[c.column..end], c.row + down);
                c.column = end;
                return range;
            }
        }
    }
};

fn scrollInfo(core: *const Core, arranged: *const Arranged, i: usize) ?model.Scroll {
    const n = core.nodes.items[i];
    const axes = Arranged.scrollAxes(n.props);
    if (!axes[0] and !axes[1]) return null;
    const layout = arranged.layouts[i];
    const view = arrange_mod.paddingBox(arranged.boxes[i], layout);
    const off = core.scrollOffset(n.id);
    const scroll: model.Scroll = .{
        .{ .offset = off[0], .max = if (axes[0]) layout.scrollWidth() else 0, .view = view.w },
        .{ .offset = off[1], .max = if (axes[1]) layout.scrollHeight() else 0, .view = view.h },
    };
    return if (scroll[0].scrollable() or scroll[1].scrollable()) scroll else null;
}

/// 在界面线程按当前偏移逐条执行。连续两次翻页能累加，未指定的轴和键盘焦点保持原状。
pub fn applyScroll(core: *Core, arranged: *const Arranged, id: u64, request: model.ScrollRequest) void {
    for (core.nodes.items, 0..) |*n, i| {
        if (n.id != id) continue;
        if (node_tree.isDisabled(n) or n.flags.inert or !arranged.reachable(core.nodes.items, @intCast(i))) return;
        const scroll = scrollInfo(core, arranged, i) orelse return;
        request.validate(scroll) catch return;
        for (scroll, 0..) |s, axis| {
            const target: f32 = switch (request) {
                .percent => |p| if (p[axis] == -1) continue else @floatCast(p[axis] / 100 * s.max),
                .by => |amount| s.offset + switch (amount[axis]) {
                    .unchanged => continue,
                    .line_back => -40 * core.media.scale,
                    .line_forward => 40 * core.media.scale,
                    .page_back => -0.9 * s.view,
                    .page_forward => 0.9 * s.view,
                },
            };
            core.scrollTo(id, @intCast(axis), std.math.clamp(target, 0, s.max));
        }
        return;
    }
}

const Builder = struct {
    tr: *Tree,
    core: *const Core,
    a: *const Arranged,
    /// 节点下标 → 它在树里的下标（没进树是 none）
    included: []u32,

    fn visit(b: *Builder, i: u32, parent: u32, pruned: bool, can_reveal: bool) error{OutOfMemory}!void {
        const nodes = b.core.nodes.items;
        const n = &nodes[i];
        const d = n.props;
        if (d.a11y.hidden == .on) return;
        const leaf_text = b.a.text_leaf[i] and n.text.len > 0;
        const role: model.Role = if (d.a11y.role == .unset or d.a11y.role == .none) (if (leaf_text) .text else .generic) else roleOf(d.a11y.role);
        const disabled = node_tree.isDisabled(n);
        const focusable = d.input.focusable == .on and (!disabled or node_tree.focusableWhenDisabled(n));
        const live = d.a11y.live == .polite or d.a11y.live == .assertive;
        const scroll = scrollInfo(b.core, b.a, i);
        const semantic = role != .generic or (d.a11y.current != .unset and d.a11y.current != .none) or d.a11y.label != null or focusable or live or scroll != null;
        // 静态文字已经并进了父节点的名字
        if (pruned and role == .text) return;
        if (!semantic) return b.visitChildren(i, parent, pruned, can_reveal);

        const box = b.a.boxes[i];
        const visible = arrange_mod.intersect(box, b.a.clips[i]);
        // 文字都复制进树自己的 arena：树交给别的线程（UIA）读，而节点里的文字可能是热重载插件里的常量（插件会卸）
        const a = b.tr.allocator();
        var node: model.Node = .{
            .id = n.id,
            .role = role,
            .name = try a.dupe(u8, try b.nameOf(i, role)),
            .description = try a.dupe(u8, d.a11y.description orelse ""),
            .value = if (d.a11y.value_text) |v| try a.dupe(u8, v) else null,
            .level = d.a11y.level.number(),
            .position_in_set = d.a11y.position_in_set,
            .size_of_set = d.a11y.size_of_set,
            .hierarchy_level = d.a11y.hierarchy_level,
            .bounds = .{ .x = box.x, .y = box.y, .w = box.w, .h = box.h },
            .visible = .{ .x = visible.x, .y = visible.y, .w = visible.w, .h = visible.h },
            .checked = triOf(d.a11y.checked),
            .expanded = triOf(d.a11y.expanded),
            .selected = triOf(d.a11y.selected),
            .multiselectable = d.a11y.multiselectable == .on,
            .current = if (d.a11y.current == .none) .unset else d.a11y.current,
            .live = liveOf(d.a11y.live),
            .disabled = disabled,
            .busy = d.a11y.busy == .on,
            .focusable = focusable,
            .required = d.a11y.required == .on,
            .invalid = d.a11y.invalid == .on,
            .password = d.a11y.password == .on,
            .offscreen = visible.w <= 0 or visible.h <= 0,
        };
        if (scroll) |s| {
            const saved = try a.create(model.Scroll);
            saved.* = s;
            node.scroll = saved;
        }
        // 文字框、数字框：值是文字、能设值、不算可点
        const editable_text = n.value_writable != null or role == .textbox or role == .spinbutton;
        if (editable_text and node.value == null) node.value = try a.dupe(u8, n.text);
        const activatable = switch (role) {
            .cell => d.input.cursor == .text or d.input.cursor == .pointer,
            .table, .grid => d.input.cursor == .pointer,
            .generic, .region, .group, .main, .complementary, .contentinfo, .navigation => (focusable and scroll == null) or d.input.cursor == .pointer,
            else => focusable or d.input.cursor == .pointer,
        };
        node.actions = .{
            .focus = focusable,
            .click = !disabled and !editable_text and activatable,
            .set_value = !disabled and (n.value_writable orelse editable_text),
            .set_expanded = !disabled and d.a11y.expanded != .unset,
            .scroll_into_view = can_reveal,
        };
        switch (role) {
            .slider, .spinbutton, .progressbar, .meter, .separator => if (b.core.currentState(RangeValue, n.id)) |range| {
                const saved = try a.create(RangeValue);
                saved.* = range.*;
                saved.readonly = saved.readonly or disabled;
                node.range = saved;
            },
            else => {},
        }
        const this = try b.tr.add(parent, node);
        b.included[i] = this;
        try b.visitChildren(i, this, pruned or namesFromContent(role), can_reveal);
        if (role == .table or role == .grid) {
            if (d.layout.tracks != .unset) try b.staticGrid(i, this) else try b.rowGrid(i, this);
        }
    }

    fn staticGrid(b: *Builder, source: u32, target: u32) !void {
        const a = b.tr.allocator();
        const nodes = b.core.nodes.items;
        const root = nodes[source];
        const columns = @max(1, root.props.raw.grid_columns orelse @as(u16, root.props.layout.columns.value()));
        const grid = try a.create(model.Grid);
        grid.* = .{ .columns = columns };
        var cursor = try TableCursor.init(a, columns);
        var cells: std.ArrayList(model.GridCell) = .empty;
        for (nodes[source + 1 ..], source + 1..) |n, i| {
            if (n.depth <= root.depth) break;
            if (n.parent != source) continue;
            const role = roleOf(n.props.a11y.role);
            if (role != .cell and role != .columnheader and role != .rowheader) continue;
            const range = cursor.advance(n.props);
            grid.rows = @max(grid.rows, range.row + range.rows);
            if (b.included[i] == none) continue;
            if (role == .columnheader or role == .rowheader) grid.has_headers = true;
            try cells.append(a, .{ .id = n.id, .owner = root.id, .range = range, .role = role });
        }
        grid.cells = cells.items;
        b.tr.nodes.items[target].grid = grid;
    }

    /// 带语义行的表格按当前筛选、排序后的绝对行号建索引。快照只拥有已实例化的格子。
    fn rowGrid(b: *Builder, source: u32, target: u32) !void {
        const a = b.tr.allocator();
        const nodes = b.core.nodes.items;
        const root = nodes[source];
        var dimensions: model.Grid = .{ .columns = 0 };
        var cells: std.ArrayList(model.GridCell) = .empty;
        var parent_row: u32 = none;
        var row: u32 = 0;
        var column: u32 = 0;
        var next_row: u32 = 0;
        var skip_depth: ?u16 = null;
        for (nodes[source + 1 ..], source + 1..) |n, i| {
            if (n.depth <= root.depth) break;
            if (skip_depth) |depth| {
                if (n.depth > depth) continue;
                skip_depth = null;
            }
            const role = roleOf(n.props.a11y.role);
            if (role == .table or role == .grid or n.props.a11y.hidden == .on or Arranged.isOverlayRoot(n.props)) {
                skip_depth = n.depth;
                continue;
            }
            if (role == .row) {
                if (b.included[i] == none) continue;
                parent_row = @intCast(i);
                row = if (n.props.a11y.position_in_set) |pos| @intCast(@max(1, pos) - 1) else next_row;
                next_row = row + 1;
                column = 0;
                dimensions.rows = @max(dimensions.rows, row + 1);
                if (n.props.a11y.size_of_set) |count| dimensions.rows = @max(dimensions.rows, @as(u32, @intCast(@max(0, count))));
                if (row > 0 and n.props.a11y.position_in_set != null and nodes[n.parent].props.layout.overflow == .scroll_y) {
                    if (n.props.raw.height_px) |height| dimensions.virtual_body = .{ .id = nodes[n.parent].id, .row_height = height * b.core.media.scale };
                }
                continue;
            }
            if (n.parent != parent_row or (role != .cell and role != .columnheader and role != .rowheader)) continue;
            skip_depth = n.depth;
            const range: model.CellRange = .{ .row = row, .column = column };
            column += 1;
            dimensions.columns = @max(dimensions.columns, column);
            if (b.included[i] == none) continue;
            if (role != .cell) dimensions.has_headers = true;
            try cells.append(a, .{ .id = n.id, .owner = root.id, .range = range, .role = role });
        }
        if (dimensions.rows == 0) return;
        dimensions.cells = cells.items;
        const grid = try a.create(model.Grid);
        grid.* = dimensions;
        b.tr.nodes.items[target].grid = grid;
    }

    /// 文档流里的孩子（浮层的根另外挂）
    fn visitChildren(b: *Builder, i: u32, parent: u32, pruned: bool, can_reveal: bool) error{OutOfMemory}!void {
        const nodes = b.core.nodes.items;
        const axes = Arranged.scrollAxes(nodes[i].props);
        const layout = b.a.layouts[i];
        const child_reveal = can_reveal or (axes[0] and layout.scrollWidth() > 0) or (axes[1] and layout.scrollHeight() > 0);
        for (nodes[i + 1 ..], i + 1..) |c, j| {
            if (c.depth <= nodes[i].depth) break;
            if (c.parent == i and !Arranged.isOverlayRoot(c.props)) try b.visit(@intCast(j), parent, pruned, child_reveal);
        }
    }

    fn nameOf(b: *Builder, i: u32, role: model.Role) ![]const u8 {
        const n = &b.core.nodes.items[i];
        if (n.props.a11y.label) |l| return l;
        if (role == .text) return n.text;
        // 非模态对话框和菜单默认由触发器命名。复用读屏取名规则，也能读出只有图标或自定义内容的按钮名称。
        if (n.anchor != 0 and (role == .dialog or role == .menu)) {
            for (b.core.nodes.items, 0..) |candidate, j| {
                if (candidate.id == n.anchor) return b.contentName(@intCast(j));
            }
        }
        const live = n.props.a11y.live == .polite or n.props.a11y.live == .assertive;
        if (role == .textbox or role == .spinbutton or !(namesFromContent(role) or live)) return "";
        return b.contentName(i);
    }

    fn contentName(b: *Builder, i: u32) ![]const u8 {
        // 子树里的文字（有标签的用标签），空格隔开
        var out: std.ArrayList(u8) = .empty;
        try b.collectText(i, &out);
        return out.items;
    }

    fn collectText(b: *Builder, i: u32, out: *std.ArrayList(u8)) !void {
        const nodes = b.core.nodes.items;
        const n = &nodes[i];
        if (n.props.a11y.hidden == .on) return;
        const piece: ?[]const u8 = n.props.a11y.label orelse if (b.a.text_leaf[i] and n.text.len > 0) n.text else null;
        if (piece) |s| {
            const a = b.tr.allocator();
            if (out.items.len > 0) try out.append(a, ' ');
            try out.appendSlice(a, s);
            return;
        }
        for (nodes[i + 1 ..], i + 1..) |c, j| {
            if (c.depth <= n.depth) break;
            if (c.parent == i and !Arranged.isOverlayRoot(c.props)) try b.collectText(@intCast(j), out);
        }
    }

    /// 焦点在折叠掉的节点上时取最近的进树的祖先
    fn focusOf(b: *const Builder, focused: u64) ?u64 {
        if (focused == 0) return null;
        const nodes = b.core.nodes.items;
        var cur: ?u32 = for (nodes, 0..) |n, i| {
            if (n.id == focused) break @intCast(i);
        } else null;
        while (cur) |i| {
            if (b.included[i] != none) return b.tr.nodes.items[b.included[i]].id;
            cur = if (nodes[i].parent == node_tree.no_parent) null else nodes[i].parent;
        }
        return null;
    }
};

const recipe_mod = @import("../style/recipe.zig");
const meta = @import("../style/meta.zig");
const values = @import("../style/values.zig");
const FixedText = @import("../headless.zig").FixedText;

/// 测试用：页面（一个按钮、一段给读屏藏起来的文字、一段静态文字）
const TestPage = struct {
    pub const Part = enum {
        root,
        action,
        secret,
        note,
        pub const component = "test_page";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .action = .{ .input = .{ .focusable = .on }, .a11y = .{ .role = .button } },
        .secret = .{ .a11y = .{ .hidden = .on } },
    } };
};

/// 测试用：模态对话框（浮层）
const TestDialog = struct {
    pub const Part = enum {
        root,
        ok,
        pub const component = "test_dialog";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .layout = .{ .layer = .overlay, .placement = .center }, .input = .{ .scope = .modal }, .a11y = .{ .role = .dialog, .label = "确认删除" } },
        .ok = .{ .input = .{ .focusable = .on }, .a11y = .{ .role = .button } },
    } };
};

fn buildPage(c: *Core, dialog: bool) void {
    c.beginFrame(.{});
    const pp: TestPage.Props = .{};
    const page = c.open(TestPage, "页面", &pp, c.recipeParts(@TypeOf(TestPage.recipe), &TestPage.recipe, .{}));
    page.leaf(.action, "删除");
    page.leaf(.secret, "不该读到");
    page.leaf(.note, "删除后不能恢复");
    if (dialog) {
        const dp: TestDialog.Props = .{};
        const d = c.open(TestDialog, "对话框", &dp, c.recipeParts(@TypeOf(TestDialog.recipe), &TestDialog.recipe, .{}));
        d.leaf(.ok, "确定");
        d.close();
    }
    page.close();
    c.endFrame();
}

test "无障碍树：藏起来的不进、静态文字进、纯布局容器折叠；模态对话框开着时只读得到它" {
    const gpa = std.testing.allocator;
    var c: Core = .init(gpa);
    defer c.deinit();
    const m: values.Metrics = .{};
    const tst = std.testing;

    buildPage(&c, false);
    var a = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, FixedText.backend);
    const tr = try Tree.create(gpa);
    defer tr.release();
    try build(tr, &c, &a, .{ 400, 300 }, 0);
    // 窗口 → 按钮「删除」、静态文字；页面本身没有语义，折叠掉
    try tst.expectEqual(@as(usize, 3), tr.nodes.items.len);
    const first = &tr.nodes.items[tr.nodes.items[0].first_child];
    try tst.expectEqual(model.Role.button, first.role);
    try tst.expectEqualStrings("删除", first.name);
    const second = &tr.nodes.items[first.next_sibling];
    try tst.expectEqual(model.Role.text, second.role);
    try tst.expectEqualStrings("删除后不能恢复", second.name);
    try tst.expectEqual(none, second.next_sibling);

    buildPage(&c, true);
    a = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, FixedText.backend);
    const tr2 = try Tree.create(gpa);
    defer tr2.release();
    try build(tr2, &c, &a, .{ 400, 300 }, 0);
    // 模态：窗口下只有对话框，里面是「确定」
    const dialog = &tr2.nodes.items[tr2.nodes.items[0].first_child];
    try tst.expectEqual(model.Role.dialog, dialog.role);
    try tst.expectEqualStrings("确认删除", dialog.name);
    try tst.expectEqual(none, dialog.next_sibling);
    try tst.expectEqualStrings("确定", tr2.nodes.items[dialog.first_child].name);
    try tst.expectEqual(@as(usize, 3), tr2.nodes.items.len);
}
