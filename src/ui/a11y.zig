//! 无障碍树：每帧排版之后从节点树挑出有语义的节点，交给平台层的无障碍接口（读屏、语音控制、agent）。
//! 平台无关；Windows 的 UIA 提供者吃这棵树（platform 层）。规则移植自 world_engine 的 crates/ui/src/a11y.rs
//! 和 crates/a11y（模型参考 AccessKit 和 Chromium 的无障碍树）：
//!
//! - 进树的节点：写了角色、标签、实时区域，能聚焦，或者是有文字的叶子；纯布局用的容器折叠掉，孩子挂到最近的进树的祖先上。
//!   `a11y.hidden` 的整棵子树不进。没写角色的文字叶子当静态文字（`text`）。
//! - 名字：`a11y.label`；没有时静态文字用它自己的文字，按钮这类"名字取自内容"的角色把里面的文字拼起来
//!   （里面的静态文字就不再单独进树，免得读两遍）。
//! - 浮层按层从下到上挂在根（窗口）后面；有模态浮层时只留模态的和更高层的（下面的读屏也看不到）。
//! - 边框是窗口客户区里的物理像素；看得见的范围裁掉了祖先（滚动容器等）以外的部分，完全裁掉的标 offscreen。
//! - 动作：能聚焦的可以聚焦；能聚焦或手形光标、不是输入框、没禁用的可以点击；输入框可以设值；有展开状态的可以展开。
//!
//! 节点按先序放在数组里，根在最前；父、第一个孩子、下一个兄弟都是下标，UIA 的导航直接查。
//! `diff` 比较前后两棵树，平台层据此只发变了的事件。
const std = @import("std");
const core_mod = @import("core.zig");
const arrange_mod = @import("arrange.zig");
const t = @import("style/tokens.zig");
const Core = core_mod.Core;
const Box = arrange_mod.Box;

pub const none: u32 = std.math.maxInt(u32);
/// 根节点（窗口）的 id；元素 id 是散列出来的，不会是 0
pub const root_id: u64 = 0;

/// 读屏可以请求的操作
pub const Actions = packed struct(u8) {
    click: bool = false,
    focus: bool = false,
    set_value: bool = false,
    set_expanded: bool = false,
    scroll_into_view: bool = false,
    _pad: u3 = 0,
};

pub const Node = struct {
    id: u64,
    role: t.Role,
    /// 读屏念的名字
    name: []const u8 = "",
    /// 补充说明（快捷键、权限要求等）
    description: []const u8 = "",
    /// 输入框里的文字、滑块的读数等
    value: ?[]const u8 = null,
    /// 窗口客户区里的边框（物理像素）
    bounds: Box,
    /// 裁掉祖先以外后看得见的部分
    visible: Box,
    parent: u32 = none,
    first_child: u32 = none,
    next_sibling: u32 = none,
    checked: t.Tri = .unset,
    expanded: t.Tri = .unset,
    selected: t.Tri = .unset,
    live: t.Live = .unset,
    disabled: bool = false,
    busy: bool = false,
    focusable: bool = false,
    required: bool = false,
    invalid: bool = false,
    /// 被裁掉了，用户现在看不到（仍在树里，读屏可以请求滚到可见）
    offscreen: bool = false,
    actions: Actions = .{},
};

/// 一帧的无障碍树。名字等文字在自己的 arena 里（拼出来的名字要分配），重建时整块重用
pub const Tree = struct {
    arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    /// id → 下标
    index: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// 有键盘焦点的节点（焦点在折叠掉的节点上时是最近的进树的祖先）
    focus: ?u64 = null,

    pub fn init(gpa: std.mem.Allocator) Tree {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(tr: *Tree) void {
        const gpa = tr.arena.child_allocator;
        tr.nodes.deinit(gpa);
        tr.index.deinit(gpa);
        tr.arena.deinit();
    }

    pub fn get(tr: *const Tree, id: u64) ?*const Node {
        const i = tr.index.get(id) orelse return null;
        return &tr.nodes.items[i];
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

    /// 从这一帧的节点和排版重建。`viewport` 是窗口客户区大小（物理像素），`focused` 是键盘焦点的节点 id
    pub fn build(tr: *Tree, core: *const Core, arranged: *const arrange_mod.Arranged, viewport: [2]f32, focused: u64) !void {
        const gpa = tr.arena.child_allocator;
        _ = tr.arena.reset(.retain_capacity);
        tr.nodes.clearRetainingCapacity();
        tr.index.clearRetainingCapacity();
        const screen: Box = .{ .x = 0, .y = 0, .w = viewport[0], .h = viewport[1] };
        try tr.nodes.append(gpa, .{ .id = root_id, .role = .window, .bounds = screen, .visible = screen });

        var b: Builder = .{ .tr = tr, .gpa = gpa, .core = core, .a = arranged, .included = try tr.arena.allocator().alloc(u32, core.nodes.items.len) };
        @memset(b.included, none);
        const nodes = core.nodes.items;
        // 主内容：顶层节点（浮层的根另外按层挂）；有模态浮层时主内容和更低的浮层都不进
        const modal_layer: ?t.Layer = if (arranged.modal) |m| arranged.layers[m] else null;
        if (modal_layer == null) {
            for (nodes, 0..) |n, i| if (n.parent == core_mod.no_parent and !arrange_mod.Arranged.isOverlayRoot(n.props)) try b.visit(@intCast(i), 0, false);
        }
        // 浮层：按层从下到上，同层按先序
        inline for (.{ t.Layer.raised, t.Layer.overlay, t.Layer.top }) |layer| {
            if (modal_layer == null or @intFromEnum(layer) >= @intFromEnum(modal_layer.?)) {
                for (nodes, 0..) |n, i| if (arrange_mod.Arranged.isOverlayRoot(n.props) and n.props.layout.layer == layer) {
                    // 模态那一层里只留模态浮层自己（同层更早的浮层在它下面）
                    if (modal_layer != null and layer == modal_layer.? and arranged.modal.? != i and !afterModal(arranged, @intCast(i))) continue;
                    try b.visit(@intCast(i), 0, false);
                };
            }
        }
        try tr.index.ensureTotalCapacity(gpa, @intCast(tr.nodes.items.len));
        for (tr.nodes.items, 0..) |n, i| tr.index.putAssumeCapacity(n.id, @intCast(i));
        tr.focus = b.focusOf(focused);
    }
};

/// 和模态浮层同层、先序在它后面的浮层画在它上面（如对话框里弹出的菜单）
fn afterModal(a: *const arrange_mod.Arranged, i: u32) bool {
    return i > a.modal.?;
}

const Builder = struct {
    tr: *Tree,
    gpa: std.mem.Allocator,
    core: *const Core,
    a: *const arrange_mod.Arranged,
    /// 节点下标 → 它在树里的下标（没进树是 none）
    included: []u32,
    /// 每个树节点最后一个孩子（挂孩子时接到它的 next_sibling 上）
    last_child: std.AutoHashMapUnmanaged(u32, u32) = .empty,

    fn visit(b: *Builder, i: u32, parent: u32, pruned: bool) !void {
        const nodes = b.core.nodes.items;
        const n = &nodes[i];
        const d = n.props;
        if (d.a11y.hidden == .on) return;
        const leaf_text = b.a.text_leaf[i] and n.text.len > 0;
        const role: t.Role = switch (d.a11y.role) {
            .unset, .none => if (leaf_text) .text else .none,
            else => |r| r,
        };
        const focusable = d.input.focusable == .on and !n.flags.disabled and d.input.disabled != .on;
        const semantic = role != .none or d.a11y.label != null or focusable or (d.a11y.live != .unset and d.a11y.live != .off);
        // 静态文字已经并进了父节点的名字
        if (pruned and role == .text) return;
        if (!semantic) {
            for (nodes[i + 1 ..], i + 1..) |c, j| if (c.parent == i and !arrange_mod.Arranged.isOverlayRoot(c.props)) try b.visit(@intCast(j), parent, pruned);
            return;
        }

        const box = b.a.boxes[i];
        const visible = arrange_mod.intersect(box, b.a.clips[i]);
        const disabled = n.flags.disabled or d.input.disabled == .on;
        var node: Node = .{
            .id = n.id,
            .role = role,
            .name = try b.nameOf(i, role),
            .description = d.a11y.description orelse "",
            .value = d.a11y.value_text,
            .bounds = box,
            .visible = visible,
            .parent = parent,
            .checked = d.a11y.checked,
            .expanded = d.a11y.expanded,
            .selected = d.a11y.selected,
            .live = d.a11y.live,
            .disabled = disabled,
            .busy = d.a11y.busy == .on,
            .focusable = focusable,
            .required = d.a11y.required == .on,
            .invalid = d.a11y.invalid == .on,
            .offscreen = visible.w <= 0 or visible.h <= 0,
        };
        if (role == .textbox and node.value == null) node.value = n.text;
        node.actions = .{
            .focus = focusable,
            .click = !disabled and role != .textbox and (focusable or d.input.cursor == .pointer),
            .set_value = !disabled and role == .textbox,
            .set_expanded = !disabled and d.a11y.expanded != .unset,
        };
        const tr = b.tr;
        const this: u32 = @intCast(tr.nodes.items.len);
        try tr.nodes.append(b.gpa, node);
        b.included[i] = this;
        // 接到父节点的孩子链上
        const gop = try b.last_child.getOrPut(tr.arena.allocator(), parent);
        if (gop.found_existing) tr.nodes.items[gop.value_ptr.*].next_sibling = this else tr.nodes.items[parent].first_child = this;
        gop.value_ptr.* = this;

        const child_pruned = pruned or namesFromContent(role);
        for (nodes[i + 1 ..], i + 1..) |c, j| {
            if (c.depth <= n.depth) break;
            if (c.parent == i and !arrange_mod.Arranged.isOverlayRoot(c.props)) try b.visit(@intCast(j), this, child_pruned);
        }
    }

    fn nameOf(b: *Builder, i: u32, role: t.Role) ![]const u8 {
        const n = &b.core.nodes.items[i];
        if (n.props.a11y.label) |l| return l;
        if (role == .text) return n.text;
        if (role == .textbox) return "";
        if (!namesFromContent(role) and (n.props.a11y.live == .unset or n.props.a11y.live == .off)) return "";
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
            if (out.items.len > 0) try out.append(b.tr.arena.allocator(), ' ');
            try out.appendSlice(b.tr.arena.allocator(), s);
            return;
        }
        for (nodes[i + 1 ..], i + 1..) |c, j| {
            if (c.depth <= n.depth) break;
            if (c.parent == i and !arrange_mod.Arranged.isOverlayRoot(c.props)) try b.collectText(@intCast(j), out);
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
            cur = if (nodes[i].parent == core_mod.no_parent) null else nodes[i].parent;
        }
        return null;
    }
};

/// 名字取自里面的文字的角色（按钮里的文字就是按钮的名字）；这类节点里的静态文字不再单独进树
pub fn namesFromContent(role: t.Role) bool {
    return switch (role) {
        .button, .link, .checkbox, .radio, .switch_, .menuitem, .tab, .treeitem, .option, .cell, .columnheader, .heading, .text, .tooltip, .status, .alert => true,
        else => false,
    };
}

// ─── 前后两棵树的变化 ───

/// 一个节点哪些方面变了
pub const Changed = packed struct(u8) {
    role: bool = false,
    name: bool = false,
    value: bool = false,
    bounds: bool = false,
    /// 禁用、可聚焦、勾选 / 展开 / 选中、看不见、必填、出错、忙、动作
    state: bool = false,
    children: bool = false,
    description: bool = false,
    _pad: u1 = 0,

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

fn changed(old_tree: *const Tree, o: *const Node, new_tree: *const Tree, n: *const Node) Changed {
    const eql = std.mem.eql;
    const optEql = struct {
        fn f(a: ?[]const u8, b: ?[]const u8) bool {
            return if (a) |x| (if (b) |y| eql(u8, x, y) else false) else b == null;
        }
    }.f;
    return .{
        .role = o.role != n.role,
        .name = !eql(u8, o.name, n.name),
        .description = !eql(u8, o.description, n.description),
        .value = !optEql(o.value, n.value),
        .bounds = !std.meta.eql(o.bounds, n.bounds) or !std.meta.eql(o.visible, n.visible),
        .state = o.disabled != n.disabled or o.focusable != n.focusable or o.checked != n.checked or o.expanded != n.expanded or
            o.selected != n.selected or o.offscreen != n.offscreen or o.required != n.required or o.invalid != n.invalid or
            o.busy != n.busy or o.live != n.live or o.actions != n.actions,
        .children = !sameChildren(old_tree, o, new_tree, n),
    };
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

const recipe_mod = @import("style/recipe.zig");
const meta = @import("style/meta.zig");
const values = @import("style/values.zig");
const FixedText = @import("headless.zig").FixedText;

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
    var tr: Tree = .init(gpa);
    defer tr.deinit();
    const m: values.Metrics = .{};
    const tst = std.testing;

    buildPage(&c, false);
    var a = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, FixedText.backend);
    try tr.build(&c, &a, .{ 400, 300 }, 0);
    // 窗口 → 按钮「删除」、静态文字；页面本身没有语义，折叠掉
    try tst.expectEqual(@as(usize, 3), tr.nodes.items.len);
    const first = &tr.nodes.items[tr.nodes.items[0].first_child];
    try tst.expectEqual(t.Role.button, first.role);
    try tst.expectEqualStrings("删除", first.name);
    const second = &tr.nodes.items[first.next_sibling];
    try tst.expectEqual(t.Role.text, second.role);
    try tst.expectEqualStrings("删除后不能恢复", second.name);
    try tst.expectEqual(none, second.next_sibling);

    buildPage(&c, true);
    a = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, FixedText.backend);
    try tr.build(&c, &a, .{ 400, 300 }, 0);
    // 模态：窗口下只有对话框，里面是「确定」
    const dialog = &tr.nodes.items[tr.nodes.items[0].first_child];
    try tst.expectEqual(t.Role.dialog, dialog.role);
    try tst.expectEqualStrings("确认删除", dialog.name);
    try tst.expectEqual(none, dialog.next_sibling);
    try tst.expectEqualStrings("确定", tr.nodes.items[dialog.first_child].name);
    try tst.expectEqual(@as(usize, 3), tr.nodes.items.len);
}
