//! JSON 查看器：接口返回、日志、配置、导入的原始数据，展开收起的键值树。对照 vue-tsx-pro display/data/JsonViewer。
//!
//!   g.jsonViewer("订单详情", &parsed.value, .{ .expand_depth = 2 });   // std.json.Value（parseFromSlice 的结果）
//!
//! 建在 Tree 上：虚拟滚动（上万个节点也只建看得见的行）、树的键盘操作（↑↓ 移动、→ 展开、← 收起、按字母跳）与搜索过滤
//!（留下匹配的项与祖先，匹配的加粗）。
//! - 值按类型着色（代码高亮的 token）：字符串带引号、数字按原文显示（number_string 不丢精度）、null 和布尔是关键字色；
//!   对象、数组可以展开，后面是项数。键名是属性名色，数组序号淡显。等宽字体、字号 sm。
//! - 选中一项（点击、Enter）后，下方的路径栏显示它的路径（JavaScript 写法：$.items[0]["unit-price"]）和两个复制按钮（路径、值）；
//!   对象、数组复制成缩进两格的 JSON，字符串复制原文。
//! - 子节点按需生成：展开到哪一层才建哪一层（缓存在组件的状态里，换了值整个重来）；“全部展开”会建全部。
//!
//! 和 vue-tsx-pro 的不同：值是 std.json.Value（对面是任意 JavaScript 值：Map、Set、Date、bigint、循环引用这边没有，
//! 对应的是数组、字符串和 number_string）；自定义行内容的 propsRow / propsValue 不做（用 Tree 自己写）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const tree_mod = @import("../data/tree.zig");
const copy_button = @import("../base/copy_button.zig");
const json = std.json;

pub const Part = enum {
    root,
    toolbar,
    /// 树里一行的内容（键名、值、项数）
    row,
    /// 键名或序号
    name,
    value,
    /// 对象、数组后面的项数
    summary,
    /// 选中项的路径栏
    path_bar,
    path,
    pub const component = "json_viewer";
};

pub const Look = struct {};

pub const Own = struct {
    /// 一开始展开几层（第一层的对象、数组是展开的）；0 全部收起
    expand_depth: ?u16 = null,
    /// 树的最大高度（逻辑像素），超出后滚动
    max_height_px: ?f32 = null,
    /// 顶部的搜索框与“全部展开 / 收起”
    toolbar: ?bool = null,
};

pub const docs = .{
    .expand_depth = "一开始展开几层（第一层的对象、数组是展开的），默认 1；0 全部收起",
    .max_height_px = "树的最大高度（逻辑像素），超出后滚动，默认 384（24rem）",
    .toolbar = "顶部的搜索框与“全部展开 / 全部收起”，默认 true",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .direction = .column, .gap = .xs, .min_width = .none } },
    .toolbar = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .wrap = .on } },
    .row = .{ .layout = .{ .direction = .row, .align_items = .baseline, .gap = .xs, .min_width = .none }, .text = .{ .wrap = .off } },
    .name = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .code_attribute } },
    .value = .{ .layout = .{ .min_width = .none }, .text = .{ .truncate = .on } },
    .summary = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .code_comment } },
    .path_bar = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .padding = .{ .x = .xs } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm }, .raw = .{ .min_height_em = 2.25 } },
    .path = .{ .layout = .{ .min_width = .none }, .look = .{ .foreground = .text }, .text = .{ .family = .mono, .truncate = .on, .wrap = .off } },
} };

/// 树上的一项：路径（也是 Tree 的 key）、键名或序号、值、一行的文字（搜索、读屏用）、子节点缓存
pub const Node = struct {
    path: []const u8,
    name: []const u8,
    value: *const json.Value,
    text: []const u8,
    cache: *Cache,
    /// 是数组里的一项（序号淡显）
    index: bool = false,
};

/// 按需建出的节点：按父节点的路径存子节点、按路径找节点；换了值整个清空
pub const Cache = struct {
    arena: std.heap.ArenaAllocator,
    root: ?*const json.Value = null,
    roots: []Node = &.{},
    kids: std.StringHashMapUnmanaged([]Node) = .empty,
    by_path: std.StringHashMapUnmanaged(*const Node) = .empty,

    fn reset(c: *Cache, value: *const json.Value) void {
        c.kids = .empty;
        c.by_path = .empty;
        _ = c.arena.reset(.retain_capacity);
        c.root = value;
        const root: Node = .{ .path = "$", .name = "$", .value = value, .text = "", .cache = c };
        c.roots = if (isContainer(value.*)) c.build(&root) else blk: {
            const one = c.arena.allocator().alloc(Node, 1) catch @panic("OOM");
            one[0] = c.node("$", "$", value, false);
            c.remember(&one[0]);
            break :blk one;
        };
    }

    fn node(c: *Cache, path: []const u8, name: []const u8, value: *const json.Value, index: bool) Node {
        const a = c.arena.allocator();
        return .{ .path = path, .name = name, .value = value, .index = index, .cache = c, .text = a.print("{s}: {s}", .{ name, display(a, value.*) }) catch @panic("OOM") };
    }

    fn remember(c: *Cache, n: *const Node) void {
        c.by_path.put(c.arena.allocator(), n.path, n) catch @panic("OOM");
    }

    /// 建一个容器的子节点（只建一次）
    fn build(c: *Cache, parent: *const Node) []Node {
        if (c.kids.get(parent.path)) |k| return k;
        const a = c.arena.allocator();
        const out: []Node = switch (parent.value.*) {
            .object => |o| blk: {
                const list = a.alloc(Node, o.count()) catch @panic("OOM");
                var it = o.iterator();
                var i: usize = 0;
                while (it.next()) |e| : (i += 1) list[i] = c.node(memberPath(a, parent.path, e.key_ptr.*), e.key_ptr.*, e.value_ptr, false);
                break :blk list;
            },
            .array => |arr| blk: {
                const list = a.alloc(Node, arr.items.len) catch @panic("OOM");
                for (arr.items, 0..) |*item, i| list[i] = c.node(a.print("{s}[{d}]", .{ parent.path, i }) catch @panic("OOM"), a.print("{d}", .{i}) catch @panic("OOM"), item, true);
                break :blk list;
            },
            else => &.{},
        };
        for (out) |*n| c.remember(n);
        c.kids.put(a, parent.path, out) catch @panic("OOM");
        return out;
    }

    fn deinit(c: *Cache) void {
        c.arena.deinit();
    }
};

fn isContainer(v: json.Value) bool {
    return v == .object or v == .array;
}

/// 取数据的命名空间（给 Tree）
const Acc = struct {
    pub fn key(n: *const Node) []const u8 {
        return n.path;
    }
    pub fn label(n: *const Node) []const u8 {
        return n.text;
    }
    pub fn children(n: *const Node) ?[]const Node {
        if (!isContainer(n.value.*)) return null;
        return n.cache.build(n);
    }
};

/// 对象的键接在路径后面：标识符用点，别的写成 ["…"]（同对面）
fn memberPath(a: std.mem.Allocator, parent: []const u8, k: []const u8) []const u8 {
    const ident = k.len > 0 and !std.ascii.isDigit(k[0]) and for (k) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '$')) break false;
    } else true;
    if (ident) return a.print("{s}.{s}", .{ parent, k }) catch @panic("OOM");
    return a.print("{s}[{f}]", .{ parent, std.json.fmt(k, .{}) }) catch @panic("OOM");
}

/// 一行里值的写法
fn display(a: std.mem.Allocator, v: json.Value) []const u8 {
    return switch (v) {
        .object => "{…}",
        .array => "[…]",
        .string => |s| a.print("{f}", .{std.json.fmt(s, .{})}) catch @panic("OOM"),
        .integer => |i| a.print("{d}", .{i}) catch @panic("OOM"),
        .float => |f| a.print("{d}", .{f}) catch @panic("OOM"),
        .number_string => |s| s,
        .bool => |b| if (b) "true" else "false",
        .null => "null",
    };
}

/// 值的颜色（代码高亮的 token，同对面 KIND_TONES）
fn toneOf(v: json.Value) ui.Color {
    return switch (v) {
        .string => .code_string,
        .integer, .float, .number_string => .code_number,
        .bool, .null => .code_keyword,
        .object, .array => .code_comment,
    };
}

fn sizeOf(v: json.Value) usize {
    return switch (v) {
        .object => |o| o.count(),
        .array => |arr| arr.items.len,
        else => 0,
    };
}

/// 复制的值（点了才算）：字符串原样，容器写成缩进两格的 JSON，其余同一行里的写法
const CopyValue = struct {
    node: *const Node,
    a: std.mem.Allocator,
    pub fn read(c: CopyValue, _: copy_button.Phase) error{}!?[]const u8 {
        return switch (c.node.value.*) {
            .string => |s| s,
            .object, .array => json.Stringify.valueAlloc(c.a, c.node.value.*, .{ .whitespace = .indent_2 }) catch "",
            else => display(c.a, c.node.value.*),
        };
    }
};

/// 跨帧：节点缓存、树的状态、搜索词、按哪个深度展开过
const State = struct {
    cache: Cache,
    tree: tree_mod.TreeState = .{},
    query: std.ArrayList(u8) = .empty,
    depth: ?u16 = null,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.cache.deinit();
        s.tree.deinit(gpa);
        s.query.deinit(gpa);
    }

    /// 展开到第 depth 层的容器（null 是全部）
    fn expandTo(s: *State, gpa: std.mem.Allocator, depth: ?u16) void {
        s.tree.expanded.clear(gpa);
        s.visit(gpa, s.cache.roots, 0, depth);
    }

    fn visit(s: *State, gpa: std.mem.Allocator, nodes: []const Node, level: u16, depth: ?u16) void {
        for (nodes) |*n| {
            if (!isContainer(n.value.*)) continue;
            if (depth) |d| if (level >= d) continue;
            s.tree.expanded.put(gpa, n.path);
            s.visit(gpa, s.cache.build(n), level + 1, depth);
        }
    }
};

pub fn jsonViewer(g: *Gui, label: []const u8, value: *const json.Value, o: Props) void {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    const gpa = g.core.gpa;
    const s = g.state(State, el.id() ^ 0x150E_7EE0, .{ .cache = .{ .arena = .init(gpa) } });
    const depth = m.expand_depth orelse 1;
    // 换了值或展开深度：节点重建、按深度展开、清掉选中
    if (s.cache.root != value or s.depth != depth) {
        s.cache.reset(value);
        s.depth = depth;
        s.expandTo(gpa, depth);
        s.tree.selected.clear(gpa);
    }
    // ─── 工具栏 ───
    if (m.toolbar orelse true) {
        _ = g.core.key(0x7001);
        const bar = el.child(.toolbar, "");
        defer bar.close();
        _ = g.searchField(&s.query, .{ .size = .sm, .placeholder = g.t(.json_search), .a11y = .{ .label = g.t(.json_search) }, .raw = .{ .grow = 1, .width_em = 12 }, .layout = .{ .min_width = .none } });
        if (g.button(g.t(.json_expand_all), .{ .size = .sm, .variant = .ghost, .tone = .neutral, .icon = &kit.lucide.chevrons_up_down }).clicked) s.expandTo(gpa, null);
        if (g.button(g.t(.json_collapse_all), .{ .size = .sm, .variant = .ghost, .tone = .neutral, .icon = &kit.lucide.chevrons_down_up }).clicked) s.tree.expanded.clear(gpa);
    }
    // ─── 键值树：等宽、字号 sm；行是键名、值、项数 ───
    _ = g.core.key(0x7EE);
    var t = g.tree(Node, Acc, label, s.cache.roots, &s.tree, .{ .selection = .single, .indent = 1, .filter = s.query.items, .text = .{ .family = .mono, .size = .sm }, .raw = .{ .max_height_px = m.max_height_px orelse 384 } });
    while (t.next()) |row| {
        defer row.end();
        const n = row.node;
        const line = el.child(.row, "");
        defer line.close();
        line.leafWith(.name, g.core.fmt("{s}:", .{n.name}), if (n.index) &.{ .look = .{ .foreground = .code_comment } } else null);
        line.leafWith(.value, display(g.core.arena(), n.value.*), &.{ .look = .{ .foreground = toneOf(n.value.*) } });
        if (isContainer(n.value.*)) {
            const count = sizeOf(n.value.*);
            line.leaf(.summary, g.tf(if (count == 1) .json_items_one else .json_items, &.{g.core.fmt("{d}", .{count})}));
        }
    }
    t.end();
    // ─── 路径栏：选中项的路径和两个复制按钮（图标一样，提示说各复制什么） ───
    _ = g.core.key(0x9A7B);
    const bar = el.child(.path_bar, "");
    defer bar.close();
    const keys = s.tree.selected.map.keys();
    const current: ?*const Node = if (keys.len > 0) s.cache.by_path.get(keys[0]) else null;
    if (current) |n| {
        bar.leaf(.path, n.path);
        const rp = copy_button.copyButtonNamed(g, n.path, g.t(.json_copy_path), .{ .size = .sm });
        g.tooltip(rp, g.t(.json_copy_path), .{});
        const rv = copy_button.copyButtonWith(g, CopyValue{ .node = n, .a = g.core.arena() }, .{ .label = g.t(.json_copy_value), .button = .{ .size = .sm } }).response;
        g.tooltip(rv, g.t(.json_copy_value), .{});
    } else _ = g.text(g.t(.json_path_hint), .{});
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const sample =
    \\{"code":"ok","data":{"id":9007199254740993,"total":1288.50,"remark":null,"vip":true,
    \\"delivery-window":["09:00","12:00"],"items":[{"sku":"MUG-01","qty":2},{"sku":"TEA-12","qty":1}]}}
;

test "JSON 查看器：第一层展开、值按类型着色、容器带项数；全部展开、搜索留下祖先；选中后路径栏显示路径" {
    const parsed = try json.parseFromSlice(json.Value, testing.allocator, sample, .{ .parse_numbers = false });
    defer parsed.deinit();
    const D = struct {
        v: *const json.Value,
        fn build(g: *Gui, d: *@This()) void {
            g.jsonViewer("订单", d.v, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .v = &parsed.value };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 700, .height = 600 });
    try h.frame();
    try h.frame();
    // 第一层：code、data（展开），data 下的 6 项
    const names = try h.all(.{ .component = "json_viewer", .part = "name" });
    try testing.expectEqual(@as(usize, 2 + 6), names.len);
    const code = try h.get(.{ .component = "json_viewer", .part = "value", .text = "\"ok\"" });
    try testing.expectEqual(ui.Color.code_string, code.node.props.look.foreground);
    // 数字按原文（不丢精度、不丢尾部的 0）
    _ = try h.get(.{ .component = "json_viewer", .part = "value", .text = "1288.50" });
    _ = try h.get(.{ .component = "json_viewer", .part = "value", .text = "9007199254740993" });
    _ = try h.get(.{ .component = "json_viewer", .part = "summary", .text = "6 项" });
    // 不是标识符的键写成 ["…"]
    try testing.expect(d.v.object.get("data") != null);
    // 全部展开：多出 delivery-window 的 2 项、items 的 2 项和各 2 个字段
    try h.click(.{ .component = "button", .part = "root", .text = "全部展开" });
    try h.frame();
    try testing.expectEqual(@as(usize, 8 + 2 + 2 + 4), h.count(.{ .component = "json_viewer", .part = "name" }));
    // 搜索 TEA-12：留下匹配的项和祖先（data、items、1、sku）
    try h.click(.{ .component = "text_field", .part = "input" });
    try h.typeText("TEA-12");
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 4), h.count(.{ .component = "json_viewer", .part = "name" }));
    // 选中 sku：路径栏显示 $.data.items[1].sku 和两个复制按钮
    try h.click(.{ .component = "json_viewer", .part = "value", .text = "\"TEA-12\"" });
    try h.frame();
    _ = try h.get(.{ .component = "json_viewer", .part = "path", .text = "$.data.items[1].sku" });
    _ = try h.get(.{ .component = "button", .part = "root", .text = "复制值" });
    _ = try h.get(.{ .component = "button", .part = "root", .text = "复制路径" });
}

test "JSON 查看器：不是标识符的键写成 [\"…\"]；五千条只建看得见的行" {
    var a: std.heap.ArenaAllocator = .init(testing.allocator);
    defer a.deinit();
    try testing.expectEqualStrings("$.data[\"delivery-window\"]", memberPath(a.allocator(), "$.data", "delivery-window"));
    try testing.expectEqualStrings("$.ok_1", memberPath(a.allocator(), "$", "ok_1"));
    var items: json.Array = .init(testing.allocator);
    defer items.deinit();
    for (0..5000) |i| try items.append(.{ .integer = @intCast(i) });
    const D = struct {
        v: json.Value,
        fn build(g: *Gui, d: *@This()) void {
            g.jsonViewer("很多", &d.v, .{ .expand_depth = 0, .toolbar = false });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .v = .{ .array = items } };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 700, .height = 600 });
    try h.frame();
    try h.frame();
    const n = h.count(.{ .component = "json_viewer", .part = "name" });
    try testing.expect(n > 5 and n < 60);
}
