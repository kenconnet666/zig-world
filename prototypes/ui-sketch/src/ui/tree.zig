//! 界面内核：每帧重建的节点树、帧 arena、按 id 保存的状态、上下文和 provider、配方缓存、属性的层层合并。
//!
//! 一个组件的属性从下到上叠这几层（每层都是同一种类型：组件参数 `C.Props`）：
//!   1. 主题里这个组件的定制（`theme.button`）
//!   2. provider 补丁，从外到内（`ui.provider(.{ .button = .{ ... } })`，ButtonGroup 也是这样把外观交给组里的按钮）
//!   3. 调用方写的
//! 合并后：档位（variant、tone……）选出配方，配方给每个部件一份 Div；参数里透传给根的分组盖在根上，`parts` 盖在各部件上；
//! 部件本身是另一个组件时，这一部件的覆盖就是那个组件的参数，原样交给它，它再按同样的规则叠下去。
const std = @import("std");
const props = @import("props.zig");
const recipe_mod = @import("recipe.zig");
const meta = @import("meta.zig");
const kit = @import("../kit/root.zig");

pub const Div = props.Div;
pub const Flags = props.Flags;

/// 主题和 provider 补丁的结构由组件登记表生成
pub const Theme = meta.ThemeOf(kit.components);
pub const Patch = meta.PatchOf(kit.components);
pub const KitLang = meta.Lang(kit.Msg);

pub const Node = struct {
    id: u64,
    parent: u32,
    depth: u16,
    flags: Flags = .{},
    component: []const u8,
    part: []const u8,
    text: []const u8 = "",
    /// 多数节点直接指向配方缓存里的属性（8 字节、不复制）；有覆盖时才在帧 arena 里合成一份
    props: *const Div,
};

pub const no_parent = std.math.maxInt(u32);
/// provider 不挂在元素上，由作用域结束时撤掉
const no_owner = std.math.maxInt(u32) - 1;

pub const Input = struct {
    hovered: u64 = 0,
    pressed: u64 = 0,
    clicked: u64 = 0,
    focused: u64 = 0,
    typed: []const u8 = "",
    enter: bool = false,
    scroll: f32 = 0,
};

pub const Response = struct {
    id: u64,
    hovered: bool = false,
    clicked: bool = false,
    changed: bool = false,
    committed: bool = false,
};

pub const Ui = struct {
    gpa: std.mem.Allocator,
    frame_arena: std.heap.ArenaAllocator,
    retained_arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    stack: std.ArrayList(u32) = .empty,
    provided: std.ArrayList(Provided) = .empty,
    recipe_cache: std.AutoHashMapUnmanaged(CacheKey, *const anyopaque) = .empty,
    states: std.AutoHashMapUnmanaged(u64, StateSlot) = .empty,
    theme: *const Theme,
    /// 主题里哪些组件没有定制（换主题时算一次，按登记表的顺序）
    theme_empty: [kit.components.len]bool = undefined,
    lang: *const KitLang,
    input: Input = .{},
    next_key: ?u64 = null,

    // ─── 组件登记（原型里放在内核；正式版由 kit 定义带组件方法的 Ui，见 docs/plan.md §3.2）───
    pub const button = kit.button.button;
    pub const buttonGroup = kit.button_group.buttonGroup;
    pub const card = kit.card.card;
    pub const textField = kit.text_field.textField;
    pub const collapsible = kit.collapsible.collapsible;
    pub const virtualList = kit.virtual_list.virtualList;
    pub const dataTable = kit.data_table.dataTable;
    pub const propertyGrid = kit.property_grid.propertyGrid;
    pub const text = kit.text.text;

    pub fn init(gpa: std.mem.Allocator, theme: *const Theme, lang: *const KitLang) Ui {
        var u: Ui = .{ .gpa = gpa, .frame_arena = .init(gpa), .retained_arena = .init(gpa), .theme = theme, .lang = lang };
        u.setTheme(theme);
        return u;
    }

    fn themeEmpty(ui: *const Ui, comptime C: type) bool {
        inline for (kit.components, 0..) |K, i| if (K == C) return ui.theme_empty[i];
        return true;
    }

    pub fn deinit(ui: *Ui) void {
        ui.nodes.deinit(ui.gpa);
        ui.stack.deinit(ui.gpa);
        ui.provided.deinit(ui.gpa);
        ui.recipe_cache.deinit(ui.gpa);
        var it = ui.states.valueIterator();
        while (it.next()) |slot| if (slot.deinit) |f| f(slot.ptr, ui.gpa);
        ui.states.deinit(ui.gpa);
        ui.retained_arena.deinit();
        ui.frame_arena.deinit();
    }

    /// 换主题：配方缓存不受影响（主题的定制叠在缓存之后）
    pub fn setTheme(ui: *Ui, theme: *const Theme) void {
        ui.theme = theme;
        inline for (kit.components, 0..) |C, i| ui.theme_empty[i] = props.isEmpty(@field(theme, C.Part.component));
    }

    pub fn beginFrame(ui: *Ui, input: Input) void {
        _ = ui.frame_arena.reset(.retain_capacity);
        ui.nodes.clearRetainingCapacity();
        ui.provided.clearRetainingCapacity();
        ui.input = input;
    }

    pub fn endFrame(ui: *Ui) void {
        if (ui.stack.items.len != 0) {
            const n = ui.nodes.items[ui.stack.items[ui.stack.items.len - 1]];
            std.debug.panic("元素没有关闭：{s}「{s}」（少了 defer .end()？）", .{ n.component, n.text });
        }
    }

    pub fn arena(ui: *Ui) std.mem.Allocator {
        return ui.frame_arena.allocator();
    }

    pub fn fmt(ui: *Ui, comptime f: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(ui.arena(), f, args) catch "…";
    }

    pub fn t(ui: *Ui, m: kit.Msg) []const u8 {
        return ui.lang.get(m);
    }

    pub fn key(ui: *Ui, k: anytype) *Ui {
        ui.next_key = std.hash.Wyhash.hash(0x9e37, std.mem.asBytes(&k));
        return ui;
    }

    fn currentId(ui: *Ui) u64 {
        return if (ui.stack.items.len > 0) ui.nodes.items[ui.stack.items[ui.stack.items.len - 1]].id else 0;
    }

    fn currentIndex(ui: *Ui) u32 {
        return if (ui.stack.items.len > 0) ui.stack.items[ui.stack.items.len - 1] else no_parent;
    }

    // ─── 按 id 保存的状态 ───

    pub fn state(ui: *Ui, comptime T: type, id: u64, init_value: T) *T {
        const gop = ui.states.getOrPut(ui.gpa, id ^ typeId(T)) catch @panic("OOM");
        if (!gop.found_existing) {
            const p = ui.retained_arena.allocator().create(T) catch @panic("OOM");
            p.* = init_value;
            const has_deinit = switch (@typeInfo(T)) {
                .@"struct", .@"union", .@"enum" => @hasDecl(T, "deinit"),
                else => false,
            };
            gop.value_ptr.* = .{ .ptr = p, .deinit = if (has_deinit) &struct {
                fn f(ptr: *anyopaque, gpa: std.mem.Allocator) void {
                    @as(*T, @ptrCast(@alignCast(ptr))).deinit(gpa);
                }
            }.f else null };
        }
        return @ptrCast(@alignCast(gop.value_ptr.ptr));
    }

    // ─── 上下文和 provider ───

    /// 在当前打开的元素上提供一个 T（元素关闭时撤掉）；值复制进帧 arena
    pub fn provide(ui: *Ui, comptime T: type, value: T) void {
        ui.pushProvided(T, value, ui.currentIndex());
    }

    fn pushProvided(ui: *Ui, comptime T: type, value: T, owner: u32) void {
        const p = ui.arena().create(T) catch @panic("OOM");
        p.* = value;
        ui.provided.append(ui.gpa, .{ .type_id = typeId(T), .ptr = p, .owner = owner }) catch @panic("OOM");
    }

    /// 取最近一层提供的 T
    pub fn inject(ui: *Ui, comptime T: type) ?*const T {
        var i = ui.provided.items.len;
        while (i > 0) {
            i -= 1;
            const e = ui.provided.items[i];
            if (e.type_id == typeId(T)) return @ptrCast(@alignCast(e.ptr));
        }
        return null;
    }

    /// 覆盖一棵子树里组件的属性：`const p = ui.provider(.{ .button = .{ .variant = .ghost } }); defer p.end();`
    /// 补丁的写法和主题、组件参数完全一样；嵌套时内层盖外层
    pub fn provider(ui: *Ui, patch: Patch) ProviderScope {
        const mark = ui.provided.items.len;
        inline for (kit.components) |C| {
            if (@field(patch, C.Part.component)) |p| ui.pushProvided(C.Props, p, no_owner);
        }
        return .{ .ui = ui, .mark = mark };
    }

    /// 组件参数的前三层：主题 → provider（外到内）→ 调用方写的
    pub fn resolve(ui: *Ui, comptime C: type, explicit: C.Props) C.Props {
        // 按行类型生成的组件（数据表）不在主题的登记表里
        const themed = comptime @hasField(Theme, C.Part.component) and @FieldType(Theme, C.Part.component) == C.Props;
        const id = typeId(C.Props);
        // 参与合并的各层，从下到上（主题是否为空在换主题时算好）
        var layers: [16]*const C.Props = undefined;
        var n: usize = 0;
        if (themed and !ui.themeEmpty(C)) {
            layers[n] = &@field(ui.theme, C.Part.component);
            n += 1;
        }
        for (ui.provided.items) |e| if (e.type_id == id and n < layers.len) {
            layers[n] = @ptrCast(@alignCast(e.ptr));
            n += 1;
        };
        // 没有主题定制、也没有 provider 时（最常见），调用方写的就是结果
        if (n == 0) return explicit;
        var m: C.Props = layers[0].*;
        for (layers[1..n]) |l| props.apply(&m, l.*);
        props.apply(&m, explicit);
        // 部件覆盖是指针：apply 只会整个替换，这里把各层的部件覆盖逐字段合并（不止一层写了才分配）
        var parts: ?*const PartsOf(C) = null;
        var owned: ?*PartsOf(C) = null;
        for (layers[0..n]) |l| mergeParts(C, ui, &parts, &owned, l.parts);
        mergeParts(C, ui, &parts, &owned, explicit.parts);
        m.parts = parts;
        return m;
    }

    // ─── 配方缓存 ───

    pub fn recipeParts(ui: *Ui, comptime R: type, comptime r: *const R, sel: R.Selection) *const std.enums.EnumArray(R.Part, Div) {
        const k: CacheKey = .{ .recipe = @intFromPtr(r), .selection = R.key(sel) };
        if (ui.recipe_cache.get(k)) |p| return @ptrCast(@alignCast(p));
        const out = ui.retained_arena.allocator().create(std.enums.EnumArray(R.Part, Div)) catch @panic("OOM");
        out.* = r.compose(sel);
        ui.recipe_cache.put(ui.gpa, k, out) catch @panic("OOM");
        return out;
    }

    // ─── 元素 ───

    /// 打开组件 C 的根元素。`m` 是合并好的组件参数，`parts` 是配方结果
    pub fn open(ui: *Ui, comptime C: type, label: []const u8, m: *const C.Props, parts: *const std.enums.EnumArray(C.Part, Div)) El(C) {
        const salt = ui.next_key orelse std.hash.Wyhash.hash(0, label);
        ui.next_key = null;
        const id = std.hash.Wyhash.hash(ui.currentId() ^ salt, C.Part.component);
        const index: u32 = @intCast(ui.nodes.items.len);
        // 根：配方的根 ← 参数里透传给根的分组
        const root: *const Div = if (props.isEmptyLike(Div, m.*)) parts.getPtrConst(.root) else blk: {
            const p = ui.arena().create(Div) catch @panic("OOM");
            p.* = parts.get(.root);
            props.apply(p, m.*);
            break :blk p;
        };
        // 部件的覆盖：可能指向调用方语句里的临时字面量，容器把作用域交还给调用方后还要用，所以复制进帧 arena（只在写了时）
        const over: ?*const PartsOf(C) = if (m.parts) |p| blk: {
            const c = ui.arena().create(PartsOf(C)) catch @panic("OOM");
            c.* = p.*;
            break :blk c;
        } else null;
        ui.nodes.append(ui.gpa, .{
            .id = id,
            .parent = ui.currentIndex(),
            .depth = @intCast(ui.stack.items.len),
            .component = C.Part.component,
            .part = "root",
            .text = label,
            .props = root,
            .flags = .{ .hovered = ui.input.hovered == id, .pressed = ui.input.pressed == id, .focus_visible = ui.input.focused == id },
        }) catch @panic("OOM");
        ui.stack.append(ui.gpa, index) catch @panic("OOM");
        return .{ .ui = ui, .index = index, .parts = parts, .over = over };
    }
};

fn PartsOf(comptime C: type) type {
    return @typeInfo(@typeInfo(@FieldType(C.Props, "parts")).optional.child).pointer.child;
}

fn mergeParts(comptime C: type, ui: *Ui, parts: *?*const PartsOf(C), owned: *?*PartsOf(C), next: ?*const PartsOf(C)) void {
    const p = next orelse return;
    if (parts.* == null) {
        parts.* = p;
        return;
    }
    if (owned.* == null) {
        const o = ui.arena().create(PartsOf(C)) catch @panic("OOM");
        o.* = parts.*.?.*;
        owned.* = o;
        parts.* = o;
    }
    props.apply(owned.*.?, p.*);
}

pub const ProviderScope = struct {
    ui: *Ui,
    mark: usize,
    pub fn end(s: ProviderScope) void {
        s.ui.provided.shrinkRetainingCapacity(s.mark);
    }
};

const CacheKey = struct { recipe: usize, selection: u64 };
const Provided = struct { type_id: usize, ptr: *const anyopaque, owner: u32 };
const StateSlot = struct { ptr: *anyopaque, deinit: ?*const fn (*anyopaque, std.mem.Allocator) void };

fn typeId(comptime T: type) usize {
    return @intFromPtr(&struct {
        comptime {
            _ = T;
        }
        var byte: u8 = 0;
    }.byte);
}

/// 组件元素句柄：部件名写错在编译期报错
pub fn El(comptime C: type) type {
    const P = C.Part;
    return struct {
        ui: *Ui,
        index: u32,
        parts: *const std.enums.EnumArray(P, Div),
        over: ?*const PartsOf(C),

        const Self = @This();

        pub fn node(el: Self) *Node {
            return &el.ui.nodes.items[el.index];
        }

        pub fn id(el: Self) u64 {
            return el.node().id;
        }

        /// 部件 p 的最终属性：配方 ← 组件按状态加的 `extra` ← 调用方（含主题、provider）对这个部件的覆盖
        fn partProps(el: Self, comptime p: P, extra: ?*const props.KitDiv) *const Div {
            const base = el.parts.getPtrConst(p);
            const over = if (el.over) |o| @field(o.*, @tagName(p)) else null;
            const has_over = if (el.over != null) !props.isEmpty(over.?) else false;
            if (extra == null and !has_over) return base;
            const out = el.ui.arena().create(Div) catch @panic("OOM");
            out.* = base.*;
            if (extra) |e| props.apply(out, e.*);
            if (has_over) props.apply(out, over.?);
            return out;
        }

        pub fn leaf(el: Self, comptime p: P, text: []const u8) void {
            _ = el.leafId(p, text, null);
        }

        pub fn leafWith(el: Self, comptime p: P, text: []const u8, extra: ?*const props.KitDiv) void {
            _ = el.leafId(p, text, extra);
        }

        pub fn leafId(el: Self, comptime p: P, text: []const u8, extra: ?*const props.KitDiv) u64 {
            const ui = el.ui;
            const id_ = el.childId(p);
            ui.nodes.append(ui.gpa, .{
                .id = id_,
                .parent = el.index,
                .depth = el.node().depth + 1,
                .component = P.component,
                .part = @tagName(p),
                .text = text,
                .props = el.partProps(p, extra),
                .flags = .{ .hovered = ui.input.hovered == id_, .pressed = ui.input.pressed == id_ },
            }) catch @panic("OOM");
            return id_;
        }

        /// 部件本身是另一个组件（`C.sub`）时，它的参数：组件代码给的默认 ← 配方里这个部件的 Div ← 调用方对这个部件的覆盖。
        /// 拿去调那个组件，它再叠自己的主题、provider 和配方
        pub fn sub(el: Self, comptime p: P, opinion: @FieldType(PartsOf(C), @tagName(p))) @FieldType(PartsOf(C), @tagName(p)) {
            var s = opinion;
            props.apply(&s, el.parts.get(p));
            if (el.over) |o| props.apply(&s, @field(o.*, @tagName(p)));
            return s;
        }

        /// 组件内部的子容器（行、面板……）
        pub fn child(el: Self, comptime p: P, text: []const u8) Self {
            const ui = el.ui;
            const id_ = el.childId(p);
            const index: u32 = @intCast(ui.nodes.items.len);
            ui.nodes.append(ui.gpa, .{
                .id = id_,
                .parent = ui.currentIndex(),
                .depth = @intCast(ui.stack.items.len),
                .component = P.component,
                .part = @tagName(p),
                .text = text,
                .props = el.partProps(p, null),
                .flags = .{ .hovered = ui.input.hovered == id_, .pressed = ui.input.pressed == id_ },
            }) catch @panic("OOM");
            ui.stack.append(ui.gpa, index) catch @panic("OOM");
            return .{ .ui = ui, .index = index, .parts = el.parts, .over = el.over };
        }

        fn childId(el: Self, comptime p: P) u64 {
            const ui = el.ui;
            const salt = ui.next_key orelse (ui.nodes.items.len - el.index);
            ui.next_key = null;
            return std.hash.Wyhash.hash(el.id() ^ salt, @tagName(p));
        }

        pub fn setDisabled(el: Self, disabled: bool) void {
            el.node().flags.disabled = disabled;
        }

        pub fn setFlags(el: Self, f: Flags) void {
            var n = el.node();
            n.flags.selected = f.selected;
            n.flags.open = f.open;
        }

        pub fn response(el: Self) Response {
            const n = el.node();
            const live = !n.flags.disabled;
            return .{ .id = n.id, .hovered = live and n.flags.hovered, .clicked = live and el.ui.input.clicked == n.id };
        }

        pub fn close(el: Self) void {
            const ui = el.ui;
            while (ui.provided.items.len > 0 and ui.provided.items[ui.provided.items.len - 1].owner == el.index) _ = ui.provided.pop();
            const top = ui.stack.pop() orelse unreachable;
            std.debug.assert(top == el.index);
        }

        pub fn scope(el: Self) Scope(C) {
            return .{ .el = el };
        }
    };
}

pub fn Scope(comptime C: type) type {
    return struct {
        el: El(C),
        pub fn end(s: @This()) void {
            s.el.close();
        }
    };
}
