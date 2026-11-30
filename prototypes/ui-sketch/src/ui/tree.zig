//! 界面内核：每帧重建的节点树、帧 arena、按 id 保存的状态、上下文（provide / inject）、配方缓存。
//! 排版和绘制不在原型里；节点只记到"部件 + 样式指针 + 交互标记"为止。
const std = @import("std");
const sx = @import("sx.zig");
const recipe_mod = @import("recipe.zig");
const meta = @import("meta.zig");
const kit = @import("../kit/root.zig");

pub const Style = sx.Style;
pub const Flags = sx.Flags;

/// 主题：组件登记表决定它的结构（见 meta.ThemeOf）
pub const Theme = meta.ThemeOf(kit.components);
pub const KitLang = meta.Lang(kit.Msg);

pub const Node = struct {
    id: u64,
    parent: u32,
    depth: u16,
    flags: Flags = .{},
    /// 部件枚举里声明的组件名和部件名，都是静态字符串
    component: []const u8,
    part: []const u8,
    /// 静态字符串、调用方的数据或帧 arena 里的字符串：节点只活一帧
    text: []const u8 = "",
    /// 多数节点直接指向配方缓存里的样式（8 字节、不复制）；有覆盖时才在帧 arena 里合成一份
    style: *const Style,
};

pub const no_parent = std.math.maxInt(u32);

/// 宿主喂给内核的输入（真实实现由排版后的命中测试得出）
pub const Input = struct {
    hovered: u64 = 0,
    pressed: u64 = 0,
    clicked: u64 = 0,
    focused: u64 = 0,
    typed: []const u8 = "",
    enter: bool = false,
    /// 悬停元素上的滚轮（行数）
    scroll: f32 = 0,
};

/// 组件返回的交互结果：即时模式下用返回值代替回调
pub const Response = struct {
    id: u64,
    hovered: bool = false,
    clicked: bool = false,
    changed: bool = false,
    committed: bool = false,
};

const empty_style: Style = .{};

pub const Ui = struct {
    gpa: std.mem.Allocator,
    frame_arena: std.heap.ArenaAllocator,
    /// 跨帧的内存：配方缓存、按 id 保存的状态
    retained_arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    /// 打开着的元素（节点下标）
    stack: std.ArrayList(u32) = .empty,
    provided: std.ArrayList(Provided) = .empty,
    recipe_cache: std.AutoHashMapUnmanaged(CacheKey, *const anyopaque) = .empty,
    states: std.AutoHashMapUnmanaged(u64, StateSlot) = .empty,
    theme: *const Theme,
    lang: *const KitLang,
    input: Input = .{},
    next_key: ?u64 = null,

    // ─── 组件登记：一行一个，用起来是 `ui.button(...)`（Zig 没有 usingnamespace，组件不能自己往 Ui 上加方法）───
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
        return .{ .gpa = gpa, .frame_arena = .init(gpa), .retained_arena = .init(gpa), .theme = theme, .lang = lang };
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

    /// 换主题：配方缓存作废（下一次用到时按新主题重算）
    pub fn setTheme(ui: *Ui, theme: *const Theme) void {
        ui.theme = theme;
        ui.recipe_cache.clearRetainingCapacity();
    }

    pub fn beginFrame(ui: *Ui, input: Input) void {
        _ = ui.frame_arena.reset(.retain_capacity);
        ui.nodes.clearRetainingCapacity();
        ui.input = input;
    }

    /// 帧末检查：忘了 `defer x.end()` 时指出是哪个元素没关
    pub fn endFrame(ui: *Ui) void {
        if (ui.stack.items.len != 0) {
            const n = ui.nodes.items[ui.stack.items[ui.stack.items.len - 1]];
            std.debug.panic("元素没有关闭：{s}「{s}」（少了 defer .end()？）", .{ n.component, n.text });
        }
    }

    pub fn arena(ui: *Ui) std.mem.Allocator {
        return ui.frame_arena.allocator();
    }

    /// 这一帧用的字符串：`ui.fmt("实体 {d}", .{i})`，下一帧开始时整体释放
    pub fn fmt(ui: *Ui, comptime f: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(ui.arena(), f, args) catch "…";
    }

    /// 组件库的界面文字：`ui.t(.clear)`
    pub fn t(ui: *Ui, m: kit.Msg) []const u8 {
        return ui.lang.get(m);
    }

    /// 给下一个元素指定身份（循环里用）：`ui.key(i).button(...)`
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

    // ─── 按 id 保存的状态（展开、滚动、排序后的下标……）───

    /// 取（或第一次时建）元素 id 上的 T 类型状态；跨帧保留。T 有 `deinit(*T, Allocator)` 时元素状态清理时调用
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

    // ─── 上下文：容器给子孙传值（ButtonGroup → Button），容器关闭时自动撤掉 ───

    /// 在当前打开的元素上提供一个 T；值复制进帧 arena
    pub fn provide(ui: *Ui, comptime T: type, value: T) void {
        const p = ui.arena().create(T) catch @panic("OOM");
        p.* = value;
        ui.provided.append(ui.gpa, .{ .type_id = typeId(T), .ptr = p, .owner = ui.currentIndex() }) catch @panic("OOM");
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

    // ─── 配方：按"档位选择 + 主题"缓存各部件的样式 ───

    /// 配方算出的各部件样式，叠上主题定制；同样的选择第二次起只查一次表
    pub fn recipeParts(ui: *Ui, comptime R: type, comptime r: *const R, sel: R.Selection) *const sx.PartArray(R.Part) {
        const P = R.Part;
        const k: CacheKey = .{ .recipe = @intFromPtr(r), .selection = R.key(sel) };
        if (ui.recipe_cache.get(k)) |p| return @ptrCast(@alignCast(p));
        const out = ui.retained_arena.allocator().create(sx.PartArray(P)) catch @panic("OOM");
        out.* = r.compose(sel);
        sx.applyParts(P, out, @field(ui.theme, P.component).styles);
        ui.recipe_cache.put(ui.gpa, k, out) catch @panic("OOM");
        return out;
    }

    /// 主题里这个组件的外观默认值
    pub fn themeDefaults(ui: *Ui, comptime C: type) recipe_mod.Partial(C.Look) {
        return @field(ui.theme, C.Part.component).defaults;
    }

    // ─── 元素 ───

    /// 打开一个组件元素。`parts` 是配方结果，`over_sx` / `over_parts` 是调用方的覆盖
    pub fn open(ui: *Ui, comptime P: type, label: []const u8, parts: *const sx.PartArray(P), over_sx: sx.Sx, over_parts: sx.PartStyles(P)) El(P) {
        const salt = ui.next_key orelse std.hash.Wyhash.hash(0, label);
        ui.next_key = null;
        const id = std.hash.Wyhash.hash(ui.currentId() ^ salt, P.component);
        const index: u32 = @intCast(ui.nodes.items.len);
        const el: El(P) = .{ .ui = ui, .index = index, .parts = parts, .over_parts = over_parts };
        const root_over: Style = blk: {
            var s = over_parts.root;
            s.base = s.base.then(over_sx);
            break :blk s;
        };
        ui.nodes.append(ui.gpa, .{
            .id = id,
            .parent = ui.currentIndex(),
            .depth = @intCast(ui.stack.items.len),
            .component = P.component,
            .part = "root",
            .text = label,
            .style = ui.compose(parts.getPtrConst(.root), root_over, null),
            .flags = .{ .hovered = ui.input.hovered == id, .pressed = ui.input.pressed == id, .focus_visible = ui.input.focused == id },
        }) catch @panic("OOM");
        ui.stack.append(ui.gpa, index) catch @panic("OOM");
        return el;
    }

    /// 样式合成：没有覆盖时直接用配方缓存里的指针，有覆盖才在帧 arena 里合成
    fn compose(ui: *Ui, base: *const Style, over: Style, extra: ?*const Style) *const Style {
        const plain = isEmptyStyle(over);
        if (plain and extra == null) return base;
        const p = ui.arena().create(Style) catch @panic("OOM");
        p.* = base.*;
        if (extra) |e| p.* = p.then(e.*);
        if (!plain) p.* = p.then(over);
        return p;
    }
};

fn isEmptyStyle(s: Style) bool {
    const words: *const [5]u128 = @ptrCast(&s);
    return (words[0] | words[1] | words[2] | words[3] | words[4]) == 0;
}

const CacheKey = struct { recipe: usize, selection: u64 };
const Provided = struct { type_id: usize, ptr: *const anyopaque, owner: u32 };
const StateSlot = struct { ptr: *anyopaque, deinit: ?*const fn (*anyopaque, std.mem.Allocator) void };

/// 每个类型一个唯一的地址，当作类型 id（上下文、状态按类型区分）
fn typeId(comptime T: type) usize {
    return @intFromPtr(&struct {
        comptime {
            _ = T;
        }
        var byte: u8 = 0;
    }.byte);
}

/// 组件元素句柄：`P` 是该组件的部件枚举，部件名写错在编译期报错
pub fn El(comptime P: type) type {
    return struct {
        ui: *Ui,
        index: u32,
        parts: *const sx.PartArray(P),
        over_parts: sx.PartStyles(P),

        const Self = @This();

        pub fn node(el: Self) *Node {
            return &el.ui.nodes.items[el.index];
        }

        pub fn id(el: Self) u64 {
            return el.node().id;
        }

        /// 叶子部件（图标、文字、加载圈……）；部件样式 = 配方 → 主题 → 调用方的 parts
        pub fn leaf(el: Self, comptime p: P, text: []const u8) void {
            el.leafWith(p, text, null);
        }

        /// 带额外样式的叶子（组件按状态加的，如加载中隐藏文字）；额外样式排在调用方覆盖之前
        pub fn leafWith(el: Self, comptime p: P, text: []const u8, extra: ?*const Style) void {
            _ = el.leafId(p, text, extra);
        }

        /// 同 leafWith，返回叶子的 id（表头单元格这类要单独响应点击的）
        pub fn leafId(el: Self, comptime p: P, text: []const u8, extra: ?*const Style) u64 {
            const ui = el.ui;
            const id_ = el.childId(p);
            ui.nodes.append(ui.gpa, .{
                .id = id_,
                .parent = el.index,
                .depth = el.node().depth + 1,
                .component = P.component,
                .part = @tagName(p),
                .text = text,
                .style = ui.compose(el.parts.getPtrConst(p), @field(el.over_parts, @tagName(p)), extra),
                .flags = .{ .hovered = ui.input.hovered == id_, .pressed = ui.input.pressed == id_ },
            }) catch @panic("OOM");
            return id_;
        }

        /// 组件内部的子容器（行、面板……）：用部件 p 的样式打开一个嵌套元素，调用方在里面建内容后 close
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
                .style = ui.compose(el.parts.getPtrConst(p), @field(el.over_parts, @tagName(p)), null),
                .flags = .{ .hovered = ui.input.hovered == id_, .pressed = ui.input.pressed == id_ },
            }) catch @panic("OOM");
            ui.stack.append(ui.gpa, index) catch @panic("OOM");
            return .{ .ui = ui, .index = index, .parts = el.parts, .over_parts = el.over_parts };
        }

        /// 子节点的 id：有 `ui.key(..)` 用它，否则用在元素里的序号（同一个部件出现多次也不重复）
        fn childId(el: Self, comptime p: P) u64 {
            const ui = el.ui;
            const salt = ui.next_key orelse (ui.nodes.items.len - el.index);
            ui.next_key = null;
            return std.hash.Wyhash.hash(el.id() ^ salt, @tagName(p));
        }

        pub fn setDisabled(el: Self, disabled: bool) void {
            el.node().flags.disabled = disabled;
        }

        pub fn response(el: Self) Response {
            const n = el.node();
            const live = !n.flags.disabled;
            return .{ .id = n.id, .hovered = live and n.flags.hovered, .clicked = live and el.ui.input.clicked == n.id };
        }

        /// 关闭元素，撤掉它提供的上下文；容器类组件把它包进 `Scope` 交给调用方 `defer`
        pub fn close(el: Self) void {
            const ui = el.ui;
            while (ui.provided.items.len > 0 and ui.provided.items[ui.provided.items.len - 1].owner == el.index) _ = ui.provided.pop();
            const top = ui.stack.pop() orelse unreachable;
            std.debug.assert(top == el.index); // 关的顺序和开的顺序不一致
        }

        pub fn scope(el: Self) Scope(P) {
            return .{ .el = el };
        }
    };
}

/// 容器的作用域：`const c = ui.card(.{}); defer c.end();`
pub fn Scope(comptime P: type) type {
    return struct {
        el: El(P),
        pub fn end(s: @This()) void {
            s.el.close();
        }
    };
}
