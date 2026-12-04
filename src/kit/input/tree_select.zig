//! 树形下拉选择：触发框同 Select，弹出的是一棵树（组织机构、产品结构、物料分类）。对照 vue-tsx-pro input/select/TreeSelect。
//!
//!   const Orgs = struct {                                    // 取数据的函数同 Tree（可选 icon / hasChildren / disabled / content）
//!       pub fn key(o: *const Org) []const u8 { return o.id; }
//!       pub fn label(o: *const Org) []const u8 { return o.name; }
//!       pub fn children(o: *const Org) ?[]const Org { return o.children; }
//!   };
//!   _ = g.treeSelect(Org, Orgs, "提出单位", &orgs, &app.org, .{ .searchable = true, .clearable = true });  // org: ?[]const u8
//!   _ = g.treeSelect(Org, Orgs, "通知范围", &orgs, &app.scope, .{ .checked_strategy = .parent });       // scope: kit.KeySet
//!
//! 值的类型决定单选还是多选：`*?[]const u8` 单选（存的是节点的 key，指着你的数据），`*KeySet` 多选（勾选，key 复制一份）。
//! - 单选：点节点或 Enter 选中并关闭，焦点回到触发框；不可用的节点（disabled）只能展开。
//! - 多选：勾选父子联动（同 Tree 的 checkable）。值里放哪些勾上的节点按 checked_strategy：all 全部（默认）、
//!   parent 整枝勾上时只放父节点、child 只放叶子。触发框里是一排标签，只列最上层的整枝（child 时列叶子）；
//!   点 × 取消整枝，触发框上按 Backspace 移除最后一个；max_tag_count、responsive_tags 同 Select。值里有、树里（还）没有的 key 原样保留。
//! - 打开时已选节点的上级自动展开，焦点进到树里（searchable 时进搜索框，搜索框里按 ↓ 进到树）；
//!   Esc 关闭并把焦点还给触发框；搜索框内 Tab / Shift+Tab 关闭面板，从触发框继续前进 / 后退。
//! - searchable：按节点文字过滤（同 Tree 的 filter：留下命中的和上级、展开上级、命中的加粗）。
//!   远程搜索写 filter = false，按返回值的 opened / text_changed 去请求（搜索词在 input_text 里），items 就是结果，
//!   有搜索词时结果全部展开、查询期间写 loading。见过的节点文字记着：结果换掉了已选的节点，触发框里照样显示它的文字。
//! - 按需加载子节点同 Tree：返回值的 load 是刚展开、子节点还没取回来的节点。
//! - 自定义节点内容：命名空间里写 `pub fn content(g: *kit.Gui, n: *const T) void`，在每行的文字部分里画（名字加徽标、人数）；
//!   不写就是 label（同 Tree 的行作用域）。
//! 外观同对面：触发框、标签、弹层同 Select（取 select 的配方），弹层不窄于触发框、至少 16em（放得下几层缩进）；树同 Tree。
//! 在 Field 里时沿用它的出错、不可用、只读；只读时能聚焦、能看，不能打开、不能清空。
//!
//! 和 vue-tsx-pro 的不同：取数据的函数在编译期的命名空间里（同 Tree）；远程搜索按返回值去请求（不是 load 返回 Promise）。
//! 未做（记下）：表单提交（name）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const tag_mod = @import("../base/tag.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");
const placement = @import("../overlay/placement.zig");
const select_mod = @import("select.zig");
const tree_mod = @import("../data/tree.zig");
const KeySet = tree_mod.KeySet;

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
    tree,
    pub const component = "tree_select";
};

pub const Variant = select_mod.Variant;
pub const Size = select_mod.Size;
pub const Look = select_mod.Look;
/// 多选的值里放哪些勾上的节点（同 Ant Design 的 showCheckedStrategy）
pub const CheckedStrategy = enum { all, parent, child };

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
    /// 多选的值里放哪些勾上的节点，默认 all
    checked_strategy: ?CheckedStrategy = null,
    /// 多选：触发框里最多显示几个标签，其余收进“+N”
    max_tag_count: ?u32 = null,
    /// 多选：标签排成一行、按宽度放，放不下的收进“+N”
    responsive_tags: ?bool = null,
    /// 按搜索词本地过滤（默认开）；false 时 items 就是服务端的结果（远程搜索）
    filter: ?bool = null,
    /// 正在取结果（远程搜索、整棵树还没取回来）：树里是骨架行
    loading: ?bool = null,
    /// 搜索框里的文字放在这里（远程搜索时调用方要读）；不给时组件自己存；每次打开清空
    input_text: ?*std.ArrayList(u8) = null,
    /// 没有节点时树里的说明
    empty: ?[]const u8 = null,
};

pub const docs = .{
    .placeholder = "没有选择时显示的文字，默认取语言包（请选择）",
    .clearable = "有选择时显示清空按钮",
    .searchable = "弹出层顶部带搜索框：按节点文字过滤，命中节点的上级一起显示并展开",
    .disabled = "不可用",
    .readonly = "只读：能聚焦、能看到已选的内容，不能打开、不能清空",
    .invalid = "校验未通过：危险色描边和焦点环",
    .variant = "样式：surface 表面色加描边（默认），soft 浅色底没有描边",
    .size = "字号档位，触发框和弹层随之缩放；inherit 跟着上下文",
    .radius = "圆角，默认 md",
    .icon = "前置图标",
    .checked_strategy = "多选的值里放哪些勾上的节点：all 全部（默认）、parent 整枝勾上时只放父节点、child 只放叶子",
    .max_tag_count = "多选：触发框里最多显示几个标签，其余收进“+N”",
    .responsive_tags = "多选：标签排成一行、按宽度放，放不下的收进“+N”",
    .filter = "按搜索词本地过滤（默认开）；false 时 items 就是服务端的结果，有搜索词时全部展开（远程搜索）",
    .loading = "正在取结果（远程搜索、整棵树还没取回来）：树里换成骨架行",
    .input_text = "搜索框里的文字放在这里（远程搜索时调用方要读）；不给时组件自己存；每次打开清空",
    .empty = "没有节点时树里的说明；有搜索词时是“没有匹配的选项”",
};

pub const managed = select_mod.managed;
/// 清空按钮是 Button，搜索框是 TextField，标签和“+N”是 Tag，弹出的是 Tree
pub const sub = .{ .clear = button, .search = text_field, .tag = tag_mod, .more = tag_mod, .tree = tree_mod };
pub const Props = ui.PropsOf(@This());

const sr = select_mod.recipe;
const tf = text_field.recipe;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = sr.base.root,
        .icon = sr.base.icon,
        .value = sr.base.value,
        .tags = sr.base.tags,
        .clear = sr.base.clear,
        .chevron = sr.base.chevron,
        // 弹层同 Select，只是焦点要进到里面的树（按在上面照常聚焦）
        .panel = blk: {
            var d = sr.base.panel;
            d.input.focus_on_press = .unset;
            break :blk d;
        },
        .header = sr.base.header,
        .search = .{},
        .tree = .{},
    },
    .variants = .{
        .variant = .{ .surface = .{}, .soft = .{ .root = tf.variants.variant.soft.root } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .readonly = .{ .@"true" = .{ .root = tf.variants.readonly.@"true".root } },
        .invalid = .{ .@"true" = .{ .root = tf.variants.invalid.@"true".root } },
        .responsive_tags = .{ .@"true" = .{ .tags = .{ .layout = .{ .wrap = .off, .overflow = .clip } } } },
    },
};

/// 跨帧的状态（按触发框存）
const State = struct {
    open: bool = false,
    /// 打开后把焦点交给搜索框 / 树（弹层建好后）
    focus_search: bool = false,
    focus_tree: bool = false,
    /// 上一帧焦点在触发框或弹层里（移出去了：Tab 关闭）
    focus_inside: bool = false,
    /// 不给 input_text 时自己存的搜索词
    own_text: std.ArrayList(u8) = .empty,
    /// 弹出的树的状态：展开的、单选的、勾上的全部节点（多选时由值按父子联动展开而来）
    ts: tree_mod.TreeState = .{},
    /// 多选：值里有、树里没有的 key（原样保留）
    unknown: KeySet = .{},
    /// 上次按值重算勾选时值和数据的签名：变了才重算
    synced: ?u64 = null,
    topology: u64 = 0,
    tag_row: select_mod.TagRow = .{},
    /// 见过的节点文字（key → 文字，都复制一份）：结果换掉了已选的节点时照样显示
    labels: std.StringHashMapUnmanaged(Seen) = .empty,
    tree: u64 = 0,
    clear: u64 = 0,

    const Seen = struct { text: []const u8, frame: u64 };

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.own_text.deinit(gpa);
        s.ts.deinit(gpa);
        s.unknown.deinit(gpa);
        s.tag_row.deinit(gpa);
        var it = s.labels.iterator();
        while (it.next()) |e| {
            gpa.free(e.key_ptr.*);
            gpa.free(e.value_ptr.text);
        }
        s.labels.deinit(gpa);
    }

    fn remember(s: *State, gpa: std.mem.Allocator, key: []const u8, label: []const u8, frame: u64) void {
        if (s.labels.getPtr(key)) |seen| {
            seen.frame = frame;
            if (!std.mem.eql(u8, seen.text, label)) {
                const copy = gpa.dupe(u8, label) catch return;
                gpa.free(seen.text);
                seen.text = copy;
            }
            return;
        }
        const k = gpa.dupe(u8, key) catch return;
        const l = gpa.dupe(u8, label) catch {
            gpa.free(k);
            return;
        };
        s.labels.put(gpa, k, .{ .text = l, .frame = frame }) catch {
            gpa.free(k);
            gpa.free(l);
        };
    }

    fn labelOf(s: *const State, key: []const u8) []const u8 {
        return if (s.labels.get(key)) |seen| seen.text else key;
    }
};

pub fn Result(comptime T: type) type {
    return struct {
        id: u64,
        /// 值改了
        changed: bool = false,
        /// 这一帧打开了（远程搜索：按空搜索词请求）
        opened: bool = false,
        /// 搜索词改了（远程搜索：去请求；搜索词在 input_text 里）
        text_changed: bool = false,
        /// 刚展开、子节点还没取回来的节点（同 Tree 的 load）
        load: ?*const T = null,
    };
}

/// 遍历整棵树（包括收起的）：找节点、按值展开勾选、按取法整理
fn Walk(comptime T: type, comptime A: type) type {
    return struct {
        fn kids(n: *const T) []const T {
            return A.children(n) orelse &.{};
        }

        /// 找 key 的节点；给了 path 就放上它的各级上级（从上到下）
        fn find(nodes: []const T, key: []const u8, path: *std.ArrayList(*const T), a: std.mem.Allocator) ?*const T {
            for (nodes) |*n| {
                if (std.mem.eql(u8, A.key(n), key)) return n;
                path.append(a, n) catch return null;
                if (find(kids(n), key, path, a)) |f| return f;
                _ = path.pop();
            }
            return null;
        }

        /// 按值算勾上的全部节点（同 Tree 的父子联动）：值里的节点连同子孙勾上，子节点全勾上的父节点也勾上。
        /// 返回这一层是不是全勾上了
        fn closure(out: *KeySet, gpa: std.mem.Allocator, nodes: []const T, value: *const KeySet, forced: bool) bool {
            var all = true;
            for (nodes) |*n| {
                const key = A.key(n);
                var on = forced or value.has(key);
                const ks = kids(n);
                if (ks.len > 0 and closure(out, gpa, ks, value, on)) on = true;
                if (on) out.put(gpa, key) else all = false;
            }
            return all;
        }

        /// 按取法整理勾上的节点（按树的顺序）
        fn collect(out: *std.ArrayList(*const T), a: std.mem.Allocator, set: *const KeySet, nodes: []const T, strategy: CheckedStrategy, parent_on: bool) void {
            for (nodes) |*n| {
                const on = set.has(A.key(n));
                const ks = kids(n);
                const take = on and switch (strategy) {
                    .all => true,
                    .parent => !parent_on,
                    .child => ks.len == 0,
                };
                if (take) out.append(a, n) catch return;
                collect(out, a, set, ks, strategy, on);
            }
        }

        fn setSubtree(set: *KeySet, gpa: std.mem.Allocator, n: *const T, on: bool) void {
            set.set(gpa, A.key(n), on);
            for (kids(n)) |*k| setSubtree(set, gpa, k, on);
        }

        /// 每一层的长度和节点 key 一起标识拓扑，调用方可以原地改树或复用远程结果缓冲。
        fn scan(st: *State, gpa: std.mem.Allocator, nodes: []const T, frame: u64, hash: ?*std.hash.Wyhash) void {
            if (hash) |h| h.update(std.mem.asBytes(&nodes.len));
            for (nodes) |*n| {
                const key = A.key(n);
                st.remember(gpa, key, A.label(n), frame);
                if (hash) |h| {
                    h.update(std.mem.asBytes(&key.len));
                    h.update(key);
                }
                scan(st, gpa, kids(n), frame, hash);
            }
        }
    };
}

/// 外部勾选集合与顺序无关；树的顺序和层级已包含在 topology 中。
fn signature(value: *const KeySet, topology: u64) u64 {
    var h = topology;
    for (value.keys()) |k| h +%= std.hash.Wyhash.hash(0x7EE, k);
    return h +% (@as(u64, value.count()) << 40);
}

/// value 是 `*?[]const u8`（单选）或 `*KeySet`（多选）
pub fn treeSelect(g: *Gui, comptime T: type, comptime A: type, label: []const u8, items: []const T, value: anytype, o: Props) Result(T) {
    const multiple = comptime @TypeOf(value) == *KeySet;
    comptime if (!multiple and @TypeOf(value) != *?[]const u8) @compileError("treeSelect: value 要是 *?[]const u8（单选）或 *KeySet（多选）");
    const W = Walk(T, A);
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const searchable = m.searchable orelse false;
    const strategy = m.checked_strategy orelse .all;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    const r = el.response();
    var res: Result(T) = .{ .id = r.id };
    const s = g.state(State, r.id ^ 0x7EE5_E1EC, .{});
    const in = g.input();
    const a = g.core.arena();
    const gpa = g.gpa();
    const locked = disabled or readonly;
    if (locked or in.tab_closed == r.id) s.open = false;
    const text = m.input_text orelse &s.own_text;
    const remote = m.filter == false;

    // ─── 值 → 树的状态 ───
    var topology: std.hash.Wyhash = .init(0x75E1);
    W.scan(s, gpa, items, g.core.frame_index, if (multiple) &topology else null);
    if (multiple) {
        s.topology = topology.final();
        const sig = signature(value, s.topology);
        if (sig != s.synced) {
            s.ts.checked.clear(gpa);
            _ = W.closure(&s.ts.checked, gpa, items, value, false);
            s.unknown.clear(gpa);
            for (value.keys()) |k| {
                if (s.labels.get(k)) |seen| if (seen.frame == g.core.frame_index) continue;
                s.unknown.put(gpa, k);
            }
            s.synced = sig;
        }
    } else {
        const sel = &s.ts.selected;
        if (value.*) |v| {
            if (sel.count() != 1 or !sel.has(v)) {
                sel.clear(gpa);
                sel.put(gpa, v);
            }
        } else if (sel.count() > 0) sel.clear(gpa);
    }

    const Ops = struct {
        /// 勾选变了（树、移除标签）：按取法写回值，树里没有的 key 保留
        fn write(st: *State, gp: std.mem.Allocator, ar: std.mem.Allocator, v: *KeySet, its: []const T, strat: CheckedStrategy) void {
            var out: std.ArrayList(*const T) = .empty;
            W.collect(&out, ar, &st.ts.checked, its, strat, false);
            v.clear(gp);
            for (out.items) |n| v.put(gp, A.key(n));
            for (st.unknown.keys()) |k| v.put(gp, k);
            st.synced = signature(v, st.topology);
        }
    };

    // 触发框里显示的：单选是值；多选只列最上层的整枝（child 时列叶子），树里没有的跟在后面
    var shown: std.ArrayList(select_mod.TagItem) = .empty;
    var shown_keys: std.ArrayList([]const u8) = .empty;
    if (multiple) {
        var nodes: std.ArrayList(*const T) = .empty;
        W.collect(&nodes, a, &s.ts.checked, items, if (strategy == .child) .child else .parent, false);
        for (nodes.items) |n| {
            shown.append(a, .{ .label = A.label(n), .key = std.hash.Wyhash.hash(0, A.key(n)) }) catch @panic("OOM");
            shown_keys.append(a, A.key(n)) catch @panic("OOM");
        }
        for (s.unknown.keys()) |k| {
            shown.append(a, .{ .label = s.labelOf(k), .key = std.hash.Wyhash.hash(0, k) }) catch @panic("OOM");
            shown_keys.append(a, k) catch @panic("OOM");
        }
        for (shown.items, 0..) |*t, k| t.at = k;
    } else if (value.*) |v| {
        const lbl = s.labelOf(v);
        shown.append(a, .{ .label = lbl, .key = 0 }) catch @panic("OOM");
        shown_keys.append(a, v) catch @panic("OOM");
    }

    // 多选：取消一整枝（移除标签、Backspace）
    const Remove = struct {
        fn run(st: *State, gp: std.mem.Allocator, ar: std.mem.Allocator, v: *KeySet, its: []const T, strat: CheckedStrategy, key_in: []const u8) void {
            const key = ar.dupe(u8, key_in) catch return;
            var path: std.ArrayList(*const T) = .empty;
            if (W.find(its, key, &path, ar)) |n| {
                W.setSubtree(&st.ts.checked, gp, n, false);
                for (path.items) |p| st.ts.checked.remove(gp, A.key(p));
            } else st.unknown.remove(gp, key);
            Ops.write(st, gp, ar, v, its, strat);
        }
    };

    const focus_root = in.focused == r.id and r.id != 0;
    // 打开：清空搜索词、展开已选节点的上级（已选的看得见）、焦点进到搜索框或树里
    const Show = struct {
        fn run(st: *State, gp: std.mem.Allocator, ar: std.mem.Allocator, txt: *std.ArrayList(u8), its: []const T, keys: []const []const u8, search: bool) void {
            st.open = true;
            txt.clearRetainingCapacity();
            for (keys) |k| {
                var path: std.ArrayList(*const T) = .empty;
                if (W.find(its, k, &path, ar) != null) for (path.items) |p| st.ts.expanded.put(gp, A.key(p));
            }
            st.focus_search = search;
            st.focus_tree = !search;
        }
    };
    const selected_keys: []const []const u8 = if (multiple) value.keys() else shown_keys.items;

    // 清空
    if (!locked and in.clicked == s.clear and s.clear != 0) {
        if (multiple) {
            value.clear(gpa);
            s.unknown.clear(gpa);
            s.ts.checked.clear(gpa);
            s.synced = signature(value, s.topology);
        } else value.* = null;
        res.changed = true;
        g.core.requestFocus(r.id);
    }
    // 点触发框（指针或 Enter / 空格）：开关
    if (r.clicked and !locked) {
        if (s.open) s.open = false else {
            Show.run(s, gpa, a, text, items, selected_keys, searchable);
            res.opened = true;
        }
    }
    if (focus_root and !locked) {
        if (!s.open and in.arrow[1] > 0) {
            Show.run(s, gpa, a, text, items, selected_keys, searchable);
            res.opened = true;
        }
        // 多选：Backspace 移除最后一个标签
        if (multiple and shown_keys.items.len > 0) for (in.edits) |e| if (e.key == .backspace) {
            Remove.run(s, gpa, a, value, items, strategy, shown_keys.items[shown_keys.items.len - 1]);
            res.changed = true;
            break;
        };
    }
    // 点在外面关闭（弹层是触发框的子树）
    if (s.open and g.core.pressedOutside(&.{r.id})) s.open = false;

    // ─── 触发框 ───
    {
        var summary: std.ArrayList(u8) = .empty;
        for (shown.items) |t| {
            if (summary.items.len > 0) summary.appendSlice(a, g.t(.list_separator)) catch @panic("OOM");
            summary.appendSlice(a, t.label) catch @panic("OOM");
        }
        var patch: ui.KitDiv = .{ .a11y = .{ .label = label, .value_text = summary.items, .expanded = if (s.open) .yes else .no } };
        field_mod.stateOf(g).describe(&patch, m.invalid);
        el.patchRoot(&patch);
        var f = el.node().flags;
        f.open = s.open;
        el.setFlags(f);
    }
    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    if (multiple and shown.items.len > 0) {
        const responsive = m.responsive_tags orelse false;
        if (select_mod.tagRow(g, el, &s.tag_row, shown.items, m.max_tag_count, locked, responsive)) |k| {
            Remove.run(s, gpa, a, value, items, strategy, shown_keys.items[k]);
            res.changed = true;
        }
    } else if (shown.items.len > 0) {
        el.leaf(.value, shown.items[0].label);
    } else el.leafWith(.value, m.placeholder orelse g.t(.select_placeholder), &.{ .look = .{ .foreground = .text_muted } });
    select_mod.trailing(g, el, &s.clear, (m.clearable orelse false) and shown.items.len > 0 and !locked, s.open);

    // ─── 弹层 ───
    if (s.open) {
        const panel = placement.openDropdown(g, el, label, r.id);
        defer panel.close();
        if (g.core.takeEscape(panel.id())) {
            s.open = false;
            g.core.requestFocus(r.id);
        }
        if (searchable) {
            const header = select_mod.searchHeader(g, panel, &s.focus_search);
            defer header.close();
            if (g.searchField(text, panel.sub(.search, .{ .variant = .soft })).changed) res.text_changed = true;
            g.core.tabLeavesPopup(header.index, panel.index, el.index);
            // 搜索框里 ↓ 进到树
            if (in.focused != 0 and in.focused != s.tree and header.contains(in.focused) and in.arrow[1] > 0 and s.tree != 0) g.core.requestFocus(s.tree);
        }
        const search = std.mem.trim(u8, text.items, " ");
        // 树：占满弹层剩下的高度、自己滚动；至少 16em 宽（弹层比触发框窄时也放得下几层缩进）
        _ = g.core.key(0x7EE);
        var tp = el.sub(.tree, .{
            .selection = if (multiple) null else .single,
            .checkable = if (multiple) true else null,
            .filter = if (searchable and !remote) search else null,
            .expand_all = if (remote and search.len > 0) true else null,
            .loading = m.loading,
            .empty_text = if (search.len > 0) g.t(.select_no_match) else m.empty,
        });
        tp.layout.grow = .on;
        tp.layout.min_height = .none;
        if (tp.raw.min_width_em == null) tp.raw.min_width_em = 16;
        const before = s.ts.checked.count();
        var t = tree_mod.tree(g, T, A, label, items, &s.ts, tp);
        s.tree = t.el.id();
        if (s.focus_tree) {
            g.core.requestFocus(s.tree);
            s.focus_tree = false;
        }
        // 自定义节点内容：在每行的文字部分里画
        if (comptime @hasDecl(A, "content")) while (t.next()) |row| {
            defer row.end();
            A.content(g, row.node);
        };
        t.end();
        res.load = t.load;
        if (multiple) {
            if (s.ts.checked.count() != before) {
                Ops.write(s, gpa, a, value, items, strategy);
                res.changed = true;
            }
        } else if (t.picked) |n| {
            if (value.* == null or !std.mem.eql(u8, value.*.?, A.key(n))) res.changed = true;
            value.* = A.key(n);
            s.open = false;
            g.core.requestFocus(r.id);
        }
    }
    // 焦点从触发框和弹层里移出去了（Tab）就关掉
    const inside = in.focused != 0 and el.contains(in.focused);
    if (s.open and s.focus_inside and !inside) s.open = false;
    s.focus_inside = inside;
    return res;
}

// ───────────── 测试 ─────────────

const testing = std.testing;
const Org = struct { id: []const u8, name: []const u8, children: ?[]const Org = null };
const Orgs = struct {
    pub fn key(o: *const Org) []const u8 {
        return o.id;
    }
    pub fn label(o: *const Org) []const u8 {
        return o.name;
    }
    pub fn children(o: *const Org) ?[]const Org {
        return o.children;
    }
};
const orgs = [_]Org{
    .{ .id = "hq", .name = "HQ", .children = &.{
        .{ .id = "finance", .name = "Finance", .children = &.{ .{ .id = "budget", .name = "Budget" }, .{ .id = "settle", .name = "Settle" } } },
    } },
    .{ .id = "mfg", .name = "Mfg", .children = &.{ .{ .id = "assembly", .name = "Assembly" }, .{ .id = "testing", .name = "Testing" } } },
    .{ .id = "purchase", .name = "Purchase" },
};

const Demo = struct {
    one: ?[]const u8 = "settle",
    many: KeySet = .{},
    strategy: CheckedStrategy = .all,
    changes: u32 = 0,
    fn build(g: *Gui, d: *Demo) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .width = .fill }, .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
        defer col.end();
        if (g.treeSelect(Org, Orgs, "单位", &orgs, &d.one, .{ .searchable = true, .clearable = true }).changed) d.changes += 1;
        if (g.treeSelect(Org, Orgs, "团队", &orgs, &d.many, .{ .checked_strategy = d.strategy, .clearable = true }).changed) d.changes += 1;
    }
};

fn harness(g: *Gui, d: *Demo) ui.Harness(Gui, *Demo) {
    return .init(g, d, Demo.build, .{ .width = 500, .height = 700 });
}

test "树形选择：显示已选节点的文字；打开时已选的上级展开、焦点进搜索框；搜索过滤；点节点选中关闭、焦点回触发框；Esc 关闭" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    defer d.many.deinit(testing.allocator);
    var h = harness(&g, &d);
    try h.frame();
    const root_q: ui.Query = .{ .component = "tree_select", .part = "root" };
    try testing.expectEqualStrings("Settle", (try h.get(.{ .component = "tree_select", .part = "value" })).node.text);
    try h.click(root_q);
    try h.frame();
    try h.frame();
    // 已选的 Settle 的上级 HQ、Finance 展开了：看得见 Settle
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tree", .part = "item", .text = "Settle" }));
    try testing.expectEqual((try h.get(.{ .component = "text_field", .part = "input" })).id(), h.input.focused);
    // 搜索 "ass"：只剩 Mfg 和 Assembly
    try h.typeText("ass");
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "tree", .part = "item" }));
    // ↓ 进到树，Enter 选中当前项（第一行 Mfg）
    try h.press(.down);
    try h.frame();
    try testing.expectEqual((try h.get(.{ .component = "tree", .part = "root" })).id(), h.input.focused);
    try h.click(.{ .component = "tree", .part = "label_text", .text = "Assembly" });
    try h.frame();
    try testing.expectEqualStrings("assembly", d.one.?);
    try testing.expectEqual(@as(u32, 1), d.changes);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "tree_select", .part = "panel" }));
    try testing.expectEqual((try h.get(root_q)).id(), h.input.focused);
    // 键盘：↓ 打开，Esc 关闭、焦点回触发框
    try h.press(.down);
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tree_select", .part = "panel" }));
    try h.press(.escape);
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "tree_select", .part = "panel" }));
    try testing.expectEqual((try h.get(root_q)).id(), h.input.focused);
    // 清空
    try h.click(.{ .component = "button", .text = "清空" });
    try testing.expect(d.one == null);
}

test "树形选择：命名空间里的 content 画自定义节点内容" {
    const Rich = struct {
        pub fn key(o: *const Org) []const u8 {
            return o.id;
        }
        pub fn label(o: *const Org) []const u8 {
            return o.name;
        }
        pub fn children(o: *const Org) ?[]const Org {
            return o.children;
        }
        pub fn content(g: *Gui, o: *const Org) void {
            _ = g.text(o.name, .{});
            _ = g.badge(if (o.children) |c| g.core.fmt("{d} 个", .{c.len}) else "叶", .{ .size = .sm });
        }
    };
    const D = struct {
        value: ?[]const u8 = null,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.treeSelect(Org, Rich, "单位", &orgs, &d.value, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 600 });
    try h.frame();
    try h.click(.{ .component = "tree_select", .part = "root" });
    for (0..2) |_| try h.frame();
    // 三个顶层节点：HQ（1 个）、Mfg（2 个）、Purchase（叶）
    _ = try h.get(.{ .component = "badge", .text = "2 个" });
    _ = try h.get(.{ .component = "badge", .text = "叶" });
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "tree", .part = "label_text" }));
}

test "树形选择：搜索框的 Tab 从触发器继续到清空，Shift+Tab 回到前一控件" {
    const D = struct {
        value: ?[]const u8 = "purchase",
        fn build(g: *Gui, d: *@This()) void {
            _ = g.button("之前", .{});
            _ = g.treeSelect(Org, Orgs, "单位", &orgs, &d.value, .{ .searchable = true, .clearable = true });
            _ = g.button("之后", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const trigger: ui.Query = .{ .component = "tree_select", .part = "root" };
    const panel: ui.Query = .{ .component = "tree_select", .part = "panel" };
    for ([_]ui.HarnessKey{ .tab, .shift_tab }) |key| {
        try h.click(trigger);
        try h.frame();
        try testing.expectEqual((try h.get(.{ .component = "text_field", .part = "input" })).id(), h.input.focused);
        try h.press(key);
        try testing.expectEqual(0, h.count(panel));
        const destination = try h.get(.{ .component = "button", .part = "root", .text = if (key == .tab) "清空" else "之前" });
        try testing.expectEqual(destination.id(), h.input.focused);
    }
    d.value = null;
    try h.frame();
    try h.click(trigger);
    try h.frame();
    try h.press(.tab);
    try testing.expectEqual(0, h.count(panel));
    try testing.expectEqual((try h.get(.{ .component = "button", .text = "之后" })).id(), h.input.focused);
}

test "树形选择：原地替换同长的远程结果、改名和后加载的子节点都反映在标签中" {
    const D = struct {
        items: [1]Org = .{.{ .id = "p", .name = "旧部门" }},
        single: ?[]const u8 = null,
        many: KeySet = .{},
        fn build(g: *Gui, d: *@This()) void {
            _ = g.treeSelect(Org, Orgs, "单选", &d.items, &d.single, .{ .filter = false });
            _ = g.treeSelect(Org, Orgs, "多选", &d.items, &d.many, .{ .checked_strategy = .child, .filter = false });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.many.deinit(testing.allocator);
    d.many.put(testing.allocator, "p");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    d.items[0].name = "新部门";
    d.items[0].children = &.{.{ .id = "team", .name = "测试组" }};
    try h.frame();
    try testing.expectEqual(1, h.count(.{ .component = "tag", .part = "root", .text = "测试组" }));
    // 用户先见过新名字，再切到另一批结果后从外部设值。
    d.items[0] = .{ .id = "other", .name = "另一个部门" };
    d.single = "p";
    try h.frame();
    try testing.expectEqualStrings("新部门", (try h.get(.{ .component = "tree_select", .part = "value" })).node.text);
    try testing.expectEqual(1, h.count(.{ .component = "tag", .part = "root", .text = "新部门" }));
}

test "树形选择多选：勾上父节点勾上整枝，值按取法整理；标签只列最上层的整枝；× 取消整枝；Backspace 移除最后一个" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    defer d.many.deinit(testing.allocator);
    d.many.put(testing.allocator, "budget");
    var h = harness(&g, &d);
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tag", .part = "root", .text = "Budget" }));
    try h.click(.{ .component = "tree_select", .part = "root", .nth = 1 });
    try h.frame();
    try h.frame();
    // 焦点在树上；勾上 Mfg：整枝勾上，值（all）是 budget、mfg、assembly、testing
    try testing.expectEqual((try h.get(.{ .component = "tree", .part = "root" })).id(), h.input.focused);
    try h.click(.{ .component = "tree", .part = "label_text", .text = "Mfg" });
    try h.frame();
    try testing.expectEqual(@as(usize, 4), d.many.count());
    try testing.expect(d.many.has("mfg") and d.many.has("assembly") and d.many.has("testing"));
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tree_select", .part = "panel" }));
    try h.press(.escape);
    try h.frame();
    // 标签：Budget 和 Mfg（整枝只列父节点）
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "tag", .part = "root" }));
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tag", .part = "root", .text = "Mfg" }));
    // × 取消 Budget
    try h.click(.{ .component = "button", .text = "移除 Budget" });
    try h.advance(0.2);
    try testing.expect(!d.many.has("budget"));
    try testing.expectEqual(@as(usize, 3), d.many.count());
    // Backspace 移除最后一个（Mfg 整枝）
    try h.press(.backspace);
    try testing.expectEqual(@as(usize, 0), d.many.count());
    // parent 取法：勾上 Assembly、Testing（Mfg 整枝）时值只有 mfg
    d.strategy = .parent;
    d.many.put(testing.allocator, "assembly");
    d.many.put(testing.allocator, "testing");
    try h.frame();
    try h.click(.{ .component = "tree_select", .part = "root", .nth = 1 });
    try h.frame();
    try h.click(.{ .component = "tree", .part = "label_text", .text = "Purchase" });
    try h.frame();
    try testing.expectEqual(@as(usize, 2), d.many.count());
    try testing.expect(d.many.has("mfg") and d.many.has("purchase"));
    // 值里有、树里没有的 key 原样保留
    d.many.put(testing.allocator, "ghost");
    try h.frame();
    try h.click(.{ .component = "tree", .part = "label_text", .text = "Purchase" });
    try h.frame();
    try testing.expect(d.many.has("ghost") and d.many.has("mfg") and !d.many.has("purchase"));
}
