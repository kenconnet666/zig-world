//! 资源网格：缩略图加名字的方格，材质、贴图、模型、音频这类资源浏览器的主体。按行虚拟化（上万个也只建看得见的几行），
//! 列数跟着宽度变；缩略图还没来时是扫光占位（Image 的 loading）。没有 vue-tsx-pro 对应
//!（自己定的形状，参照 Windows 资源管理器的大图标、Unity 的 Project 窗口、Unreal 的 Content Browser）。
//!
//!   var grid = g.assetGrid("材质", &app.grid, keys, .{ .height_px = 400 });   // keys：每项稳定的键（排序、筛选后选中不丢）
//!   defer grid.end();
//!   while (grid.next()) |cell| {
//!       defer cell.end();
//!       cell.image(thumbs.source(cell.index));        // 缩略图区：图片（加载中扫光），或 cell.icon(&kit.lucide.folder)，或自己画
//!       cell.label(items[cell.index].name);
//!   }
//!   if (grid.opened) |i| open(items[i]);              // 双击或 Enter
//!
//! - 方格：缩略图是 tile_px 见方的圆角框（底色 fill），下面一行名字（字号 sm、居中、放不下截断）；悬停浅底，
//!   选中是品牌色浅底加描边（同资源管理器）；列表有焦点时键盘的当前格有焦点环。
//! - 选择：点击只选这一个，Ctrl+点击加入 / 去掉，Shift+点击从上次点的那个选到这个；双击或 Enter 是打开（`opened`）。
//!   键盘：←→ 前后一个、↑↓ 上下一行、PageUp / PageDown 一屏、Home / End（Shift 扩展）、Ctrl+A 全选、Esc 取消。
//!   选中的是键（`State.selected`），换了顺序、筛掉一些再筛回来都还在。
//! - 读屏：列表是可多选的 listbox（UIA Selection.CanSelectMultiple），每格是 option，名字是它的名称、带位置和选中状态（SelectionItem）。
//! - 框选：在空白处按下拖，品牌色的框碰到的格都选上（按住 Ctrl 加进原来的选择），拖到上下边自动滚（同资源管理器）。
//! - 拖出去：在格上按下拖过 4px 就开始拖选中的项（按的那格没选中就只拖它），指针旁边跟着一个写着名字（多个时是个数）的小牌子；
//!   拖着时 `dragging` 是那些键，在网格外面松开时 `dropped` 给出键、松开的点和指针下的节点（拖到场景、拖到文件夹由调用方认）。Esc 取消。
//! - 就地改名：F2（或 `beginRename`）把当前格的名字变成输入框（全选），Enter 或失焦提交、Esc 放弃；提交那一帧 `renamed` 给出键和新名字。
//! - 列表视图（view = list）：一行一项、小图标加名字，`cell.detail` 写在右边（大小、类型）；选择、键盘、框选、拖动、改名都一样。
//!
//! 未做（记下）：网格之间、网格里拖到文件夹格上的高亮（放到哪里由调用方判断）、拖到系统文件管理器。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const virtual_list = @import("virtual_list.zig");

pub const Part = enum {
    root,
    /// 一行方格
    row,
    cell,
    /// 缩略图区（方形）
    thumb,
    /// 缩略图区里的图标（cell.icon）
    icon,
    label,
    /// 列表视图里名字右边的说明（cell.detail）
    detail,
    /// 就地改名的输入框
    rename,
    /// 框选的框、拖出去时跟着指针的小牌子
    marquee,
    drag_badge,
    empty,
    pub const component = "asset_grid";
};

pub const Look = struct {};

/// 怎么排：grid 大图标方格，list 一行一项（小图标、名字、右边的说明）
pub const View = enum { grid, list };

pub const Own = struct {
    view: ?View = null,
    /// 缩略图的边长（逻辑像素）
    tile_px: ?f32 = null,
    /// 列表区的高度（逻辑像素）；不写时填满父元素
    height_px: ?f32 = null,
    /// 没有项时的说明
    empty_text: ?[]const u8 = null,
};

pub const docs = .{
    .view = "怎么排：grid 大图标方格（默认）、list 一行一项（小图标、名字、右边 cell.detail 的说明）",
    .tile_px = "缩略图的边长（逻辑像素），默认 96；列数按宽度算",
    .height_px = "列表区的高度（逻辑像素）；不写时填满父元素（父元素要有确定的高度）",
    .empty_text = "没有项时的说明，默认“没有内容”",
};

pub const Props = ui.PropsOf(@This());

/// 方格里缩略图四周的留白、名字行高、缩略图和名字之间、格与格之间（逻辑像素：虚拟化按它们算行高和列数）
const pad = 6;
const label_h = 20;
const label_gap = 4;
const gap = 8;
/// 列表视图一行的高、小图标的边长；拖过多远算开始拖、框选拖到离边多近开始自动滚（逻辑像素）
const list_row = 28;
const list_icon = 20;
const drag_threshold = 4;
const edge_scroll = 24;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .min_width = .none, .min_height = .none, .overflow = .clip }, .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md } } },
        .row = .{ .layout = .{ .direction = .row, .align_items = .start, .width = .fill }, .raw = .{ .gap_px = gap } },
        .cell = .{
            .layout = .{ .direction = .column, .align_items = .center, .shrink = .off, .overflow = .clip },
            .look = .{ .radius = .{ .all = .md }, .border = .{ .width = .xxs, .color = .transparent } },
            .states = .{ .hover = .{ .background = .fill_hover } },
            .input = .{ .cursor = .default },
            .a11y = .{ .role = .option },
        },
        .thumb = .{ .layout = .{ .shrink = .off, .align_items = .center, .justify = .center, .overflow = .clip }, .look = .{ .background = .fill, .foreground = .text_muted, .radius = .{ .all = .sm } } },
        .icon = .{ .raw = .{ .width_em = 2.5, .height_em = 2.5 }, .a11y = .{ .hidden = .on } },
        .label = .{ .layout = .{ .min_width = .none, .width = .fill }, .text = .{ .size = .sm, .line_height = .normal, .truncate = .on, .wrap = .off, .@"align" = .center }, .a11y = .{ .hidden = .on } },
        .detail = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .wrap = .off, .tabular = .on }, .a11y = .{ .hidden = .on } },
        .rename = .{ .layout = .{ .width = .fill, .min_width = .none } },
        // 框选的框：品牌色 1px 加 10% 底（同 Diagram 的框选）；不挡指针
        .marquee = .{
            .layout = .{ .position = .absolute },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
            .raw = .{ .left_pct = 0, .top_pct = 0 },
        },
        // 拖出去时的小牌子：浮在指针右下（浮层），表面色、细边、阴影、字号 sm
        .drag_badge = .{
            .layout = .{ .padding = .{ .x = .sm, .y = .xxs }, .placement = .bottom_start },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .sm }, .shadow = .md },
            .text = .{ .size = .sm, .wrap = .off },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
        },
        // 没有项时：说明在整块中间
        .empty = .{ .layout = .{ .padding = .{ .all = .lg } }, .look = .{ .foreground = .text_muted }, .text = .{ .@"align" = .center } },
    },
};

const Self = @This();

/// 调用方保留的状态：选中的键、Shift 扩展的起点、键盘的当前格
pub const State = struct {
    selected: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    /// Shift 扩展的起点、键盘的当前格（键）
    anchor: ?u64 = null,
    active: ?u64 = null,
    /// 上一帧的列数和列表 id（键盘上下移动、焦点用）
    columns: usize = 0,
    list_id: u64 = 0,
    /// 在格上按下（可能要拖）：哪一格、按在哪（屏幕物理像素）；拖过门槛后 dragging
    press: ?struct { key: u64, at: [2]f32 } = null,
    dragging: bool = false,
    /// 拖的那一帧松开时不算点击
    suppress_click: bool = false,
    /// 框选：起点（内容里的逻辑像素，含滚动）、按住 Ctrl 时原来的选择
    marquee: ?[2]f32 = null,
    marquee_base: std.ArrayList(u64) = .empty,
    /// 就地改名：哪一项、输入框里的字、要不要把焦点放进去、输入框有没有过焦点（失焦提交用）
    rename_key: ?u64 = null,
    rename_buf: std.ArrayList(u8) = .empty,
    rename_focus: bool = false,
    rename_had_focus: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.selected.deinit(gpa);
        s.marquee_base.deinit(gpa);
        s.rename_buf.deinit(gpa);
        s.* = .{};
    }

    /// 开始改这一项的名字（下一帧它的名字变成输入框、全选）
    pub fn beginRename(s: *State, key: u64) void {
        s.rename_key = key;
        s.rename_focus = true;
        s.rename_had_focus = false;
        s.rename_buf.clearRetainingCapacity();
    }

    pub fn isSelected(s: *const State, key: u64) bool {
        return s.selected.contains(key);
    }

    fn selectOnly(s: *State, gpa: std.mem.Allocator, key: u64) void {
        s.selected.clearRetainingCapacity();
        s.selected.put(gpa, key, {}) catch @panic("OOM");
        s.anchor = key;
        s.active = key;
    }

    fn toggle(s: *State, gpa: std.mem.Allocator, key: u64) void {
        if (s.selected.swapRemove(key)) {} else s.selected.put(gpa, key, {}) catch @panic("OOM");
        s.anchor = key;
        s.active = key;
    }

    /// 从起点选到 to（下标），换掉原来的选区；起点不在了就只选 to
    fn selectRange(s: *State, gpa: std.mem.Allocator, keys: []const u64, to: usize) void {
        const from = if (s.anchor) |a| indexOf(keys, a) else null;
        const f = from orelse return s.selectOnly(gpa, keys[to]);
        s.selected.clearRetainingCapacity();
        for (keys[@min(f, to) .. @max(f, to) + 1]) |k| s.selected.put(gpa, k, {}) catch @panic("OOM");
        s.active = keys[to];
    }
};

fn indexOf(keys: []const u64, key: u64) ?usize {
    return std.mem.findScalar(u64, keys, key);
}

/// 在网格外面松开的一次拖动：拖的项、松开的点（屏幕物理像素）、指针下可交互的节点（场景视口、文件夹树的一项；0 是没有）
pub const Drop = struct { keys: []const u64, point: [2]f32, target: u64 };
pub const Rename = struct { key: u64, name: []const u8 };

/// 打开着的网格：`defer grid.end()`，`while (grid.next()) |cell|` 只交出看得见的格
pub const AssetGrid = struct {
    g: *Gui,
    el: ui.El(Self),
    s: *State,
    keys: []const u64,
    list: ?virtual_list.VirtualList,
    row: ?virtual_list.Row = null,
    row_el: ?ui.El(Self) = null,
    columns: usize,
    tile: f32,
    /// 下一个要交出的格在当前行里的第几列
    column: usize = 0,
    focused: bool,
    /// 这一帧双击或 Enter 打开的项（下标）
    opened: ?usize = null,
    /// 这一帧选中变了
    changed: bool = false,
    view: View = .grid,
    /// 正在拖出去的项（键，帧 arena 里）；没在拖是空的
    dragging: []const u64 = &.{},
    /// 这一帧在网格外面松开的拖动
    dropped: ?Drop = null,
    /// 这一帧提交的改名（名字在帧 arena 里）
    renamed: ?Rename = null,
    /// 拖出去时牌子上写的名字（按下的那一格的，建到它时记下）
    drag_name: []const u8 = "",

    pub fn next(grid: *AssetGrid) ?Cell {
        const list = &(grid.list orelse return null);
        while (true) {
            if (grid.row) |row| {
                const index = row.index * grid.columns + grid.column;
                if (grid.column < grid.columns and index < grid.keys.len) {
                    grid.column += 1;
                    return grid.openCell(index);
                }
                grid.row_el.?.close();
                row.end();
                grid.row = null;
            }
            const row = list.next() orelse return null;
            grid.row = row;
            grid.column = 0;
            _ = grid.g.core.key(0x50A);
            grid.row_el = grid.el.child(.row, "");
        }
    }

    fn openCell(grid: *AssetGrid, index: usize) Cell {
        const g = grid.g;
        const s = grid.s;
        const key = grid.keys[index];
        const selected = s.isSelected(key);
        const active = grid.focused and s.active == key;
        var d: ui.KitDiv = .{
            .a11y = .{ .selected = if (selected) .yes else .no, .position_in_set = @intCast(@min(index + 1, std.math.maxInt(i32))), .size_of_set = @intCast(@min(grid.keys.len, std.math.maxInt(i32))) },
            .raw = .{ .width_px = grid.tile + 2 * pad, .padding_px = .{ pad, pad, pad, pad }, .gap_px = label_gap },
        };
        // 列表视图：整行一项，小图标、名字、说明横着排
        if (grid.view == .list) {
            d.layout = .{ .direction = .row, .align_items = .center, .width = .fill };
            d.raw = .{ .height_px = list_row - 2, .padding_px = .{ 0, pad, 0, pad }, .gap_px = gap };
        }
        if (selected) {
            d.look.background = .accent_soft;
            d.look.border = .{ .color = .accent_border };
            d.states.hover.background = .accent_soft_hover;
        }
        if (active) {
            d.look.ring = .accent;
            d.look.ring_place = .within;
        }
        // id 按键算：滚动、换列数、重排时同一项的 id 不变（点击按上一帧的 id 对）
        _ = g.core.key(key);
        const cell = grid.el.childWith(.cell, "", &d);
        const in = g.input();
        // 按下：记下来（拖过门槛就开始拖）；牌子上写按的这一格的名字
        if (in.press_started and in.pressed == cell.id()) s.press = .{ .key = key, .at = in.pointer };
        if (in.clicked != 0 and in.clicked == cell.id() and !s.suppress_click) {
            const gpa = g.core.gpa;
            if (in.shift) s.selectRange(gpa, grid.keys, index) else if (in.ctrl) s.toggle(gpa, key) else s.selectOnly(gpa, key);
            if (in.click_count == 2) grid.opened = index;
            grid.changed = true;
            g.core.wakeAt(in.time);
        }
        _ = g.core.key(0x7AB);
        const side = grid.thumbSide();
        const thumb = cell.childWith(.thumb, "", &.{ .raw = .{ .width_px = side, .height_px = side } });
        return .{ .grid = grid, .index = index, .key = key, .selected = selected, .el = cell, .thumb = thumb };
    }

    /// 缩略图区的边长：网格是 tile_px，列表是小图标
    fn thumbSide(grid: *const AssetGrid) f32 {
        return if (grid.view == .list) list_icon else grid.tile;
    }

    pub fn end(grid: *AssetGrid) void {
        if (grid.list) |*list| {
            if (grid.row) |row| {
                grid.row_el.?.close();
                row.end();
            }
            // 没迭代完的行也要关上（调用方提前退出循环时）
            list.end();
        }
        grid.overlays();
        grid.el.close();
    }

    /// 框选的框（画在网格上面、不随列表滚）、拖出去时跟着指针的牌子
    fn overlays(grid: *AssetGrid) void {
        const g = grid.g;
        const s = grid.s;
        const in = g.input();
        const px = g.core.media.scale;
        if (s.marquee) |start| if (g.core.lastRect(grid.el.id())) |root| if (g.core.lastRect(s.list_id)) |lr| {
            // 起点在内容里（含滚动）：换回屏幕再换成相对网格根的逻辑像素；终点是指针（限在列表里）
            const scroll = g.core.scrollOffset(s.list_id)[1] / px;
            const sx = (lr[0] - root[0]) / px + start[0];
            const sy = (lr[1] - root[1]) / px + start[1] - scroll;
            const ex = std.math.clamp((in.pointer[0] - root[0]) / px, (lr[0] - root[0]) / px, (lr[0] + lr[2] - root[0]) / px);
            const ey = std.math.clamp((in.pointer[1] - root[1]) / px, (lr[1] - root[1]) / px, (lr[1] + lr[3] - root[1]) / px);
            const top = std.math.clamp(sy, (lr[1] - root[1]) / px, (lr[1] + lr[3] - root[1]) / px);
            const box = g.core.arena().create(ui.Shape) catch @panic("OOM");
            box.* = .{ .cmds = &unit_rect, .units = .fraction, .fill = .{ .color = .accent, .opacity = 0.1 }, .stroke = .{ .width = 1, .paint = .{ .color = .accent } } };
            _ = g.core.key(0x3A2C);
            _ = grid.el.shapeLeaf(.marquee, box, &.{ .raw = .{ .translate_px = .{ @min(sx, ex), @min(top, ey) }, .width_px = @max(1, @abs(ex - sx)), .height_px = @max(1, @abs(ey - top)) } });
        };
        if (grid.dragging.len > 0) {
            _ = g.core.key(0xD2A6);
            const text = if (grid.dragging.len == 1 and grid.drag_name.len > 0) grid.drag_name else g.core.fmt("{d} 项", .{grid.dragging.len});
            const badge = grid.el.child(.drag_badge, text);
            badge.node().anchor_point = .{ in.pointer[0] + 12 * px, in.pointer[1] + 8 * px };
            badge.leaf(.label, text);
            badge.close();
        }
    }
};

/// 一格：先往缩略图区里放东西（image / icon / 自己画），再 label 写名字；`defer cell.end()`
pub const Cell = struct {
    grid: *AssetGrid,
    index: usize,
    key: u64,
    selected: bool,
    el: ui.El(Self),
    thumb: ?ui.El(Self),

    /// 缩略图：加载中是扫光占位、失败是图标（同 Image）；铺满方框、按 cover 裁
    pub fn image(c: Cell, source: kit.image.Source) void {
        _ = c.grid.g.image(source, "", .{ .radius = .sm, .retry = false, .layout = .{ .aspect = .square }, .raw = .{ .width_px = c.grid.tile, .height_px = c.grid.tile } });
    }

    /// 没有缩略图的项（文件夹、音频、脚本）：居中一个大图标（列表视图里是小图标）
    pub fn icon(c: Cell, v: *const ui.Vector) void {
        if (c.thumb) |t| t.vectorLeaf(.icon, v, if (c.grid.view == .list) &.{ .raw = .{ .width_em = 1.15, .height_em = 1.15 } } else null);
    }

    /// 名字（也是这一格的读屏名称）：关掉缩略图区、写在下面（列表视图里写在右边）；正在改名的那一项是输入框
    pub fn label(c: *Cell, name: []const u8) void {
        const grid = c.grid;
        const g = grid.g;
        const s = grid.s;
        if (c.thumb) |t| t.close();
        c.thumb = null;
        c.el.node().text = name;
        c.el.patchRoot(&.{ .a11y = .{ .label = name } });
        if (s.press) |p| if (p.key == c.key) {
            grid.drag_name = name;
        };
        const list = grid.view == .list;
        if (s.rename_key == c.key) {
            if (s.rename_focus and s.rename_buf.items.len == 0) s.rename_buf.appendSlice(g.core.gpa, name) catch @panic("OOM");
            _ = g.core.key(0x2E4A);
            const box = c.el.child(.rename, "");
            defer box.close();
            const r = g.textField(name, &s.rename_buf, .{ .size = .sm });
            if (s.rename_focus) {
                kit.text_field.focusForEditing(g, r, true);
                s.rename_focus = false;
                g.core.wakeAt(g.input().time);
            } else {
                const has = kit.text_field.hasFocus(g, r);
                // Esc 放弃；Enter 或失焦（有过焦点以后）提交；两种都把焦点还给网格
                if (has and g.core.takeEscape(r.id)) {
                    s.rename_key = null;
                    if (s.list_id != 0) g.core.requestFocus(s.list_id);
                } else if (r.committed or (s.rename_had_focus and !has)) {
                    grid.renamed = .{ .key = c.key, .name = g.core.arena().dupe(u8, s.rename_buf.items) catch @panic("OOM") };
                    s.rename_key = null;
                    if (r.committed and s.list_id != 0) g.core.requestFocus(s.list_id);
                }
                if (has) s.rename_had_focus = true;
            }
            return;
        }
        if (list) {
            c.el.leafWith(.label, name, &.{ .layout = .{ .grow = .on }, .text = .{ .@"align" = .start } });
        } else c.el.leafWith(.label, name, &.{ .raw = .{ .height_px = label_h } });
    }

    /// 名字右边的说明（大小、类型、修改时间）：只在列表视图里显示；在 label 之后调
    pub fn detail(c: Cell, text: []const u8) void {
        if (c.grid.view == .list) c.el.leaf(.detail, text);
    }

    pub fn end(c: Cell) void {
        if (c.thumb) |t| t.close();
        c.el.close();
    }
};

pub fn assetGrid(g: *Gui, label: []const u8, s: *State, keys: []const u64, o: Props) AssetGrid {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    const view = m.view orelse .grid;
    if (m.height_px) |h| el.patchRoot(&.{ .raw = .{ .height_px = h } }) else el.patchRoot(&.{ .layout = .{ .height = .fill } });
    const tile = blk: {
        const t = m.tile_px orelse 96;
        break :blk if (std.math.isFinite(t) and t >= 16) t else 96;
    };
    if (keys.len == 0) {
        s.list_id = 0;
        el.patchRoot(&.{ .layout = .{ .justify = .center } });
        el.leaf(.empty, m.empty_text orelse g.t(.empty));
        return .{ .g = g, .el = el, .s = s, .keys = keys, .list = null, .columns = 1, .tile = tile, .focused = false, .view = view };
    }
    // 列数按上一帧列表的宽度算（第一帧按 4 列，排完版再画一帧）；列表视图一列
    const scale = g.core.media.scale;
    const cell_w = tile + 2 * pad;
    const columns: usize = if (view == .list) 1 else if (g.core.lastRect(s.list_id)) |r| @max(1, @as(usize, @intFromFloat(@floor((r[2] / scale - 2 * gap + gap) / (cell_w + gap))))) else blk: {
        g.core.wakeAt(g.input().time);
        break :blk 4;
    };
    s.columns = columns;
    const rows = (keys.len + columns - 1) / columns;
    const row_h: f32 = if (view == .list) list_row else tile + 2 * pad + label_gap + label_h + gap;

    var grid: AssetGrid = .{ .g = g, .el = el, .s = s, .keys = keys, .list = null, .columns = columns, .tile = tile, .focused = false, .view = view };
    pointerGestures(&grid, row_h, cell_w);
    _ = g.core.key(0x1157);
    const list_pad: [4]f32 = if (view == .list) .{ 4, 4, 4, 4 } else .{ gap, gap, 0, gap };
    var list = g.virtualList(label, rows, .{ .row_height = row_h, .viewport = m.height_px orelse 384, .overscan = 1, .input = .{ .focusable = .off }, .raw = .{ .padding_px = list_pad } });
    list.el.patchRoot(&.{
        .input = .{ .focusable = .on },
        .look = .{ .ring_place = .inset },
        .states = .{ .focus = .{ .ring = .accent } },
        .a11y = .{ .role = .listbox, .multiselectable = .on },
    });
    s.list_id = list.el.id();
    grid.focused = g.input().focused == s.list_id;
    if (grid.focused) keyboard(&grid, &list, row_h);
    grid.list = list;
    return grid;
}

/// 指针的拖动（在建格之前，按上一帧的位置）：在格上按下拖过门槛是拖出去；在空白处按下拖是框选
fn pointerGestures(grid: *AssetGrid, row_h: f32, cell_w: f32) void {
    const g = grid.g;
    const s = grid.s;
    const in = g.input();
    const gpa = g.core.gpa;
    const px = g.core.media.scale;
    s.suppress_click = false;
    // ─── 拖出去 ───
    if (s.press) |p| {
        if (in.pressed == 0) {
            if (s.dragging) {
                // 松开在网格外面：交给调用方；在里面松开什么也不做；都不算点击
                const inside = if (g.core.lastRect(grid.el.id())) |r| in.pointer[0] >= r[0] and in.pointer[0] < r[0] + r[2] and in.pointer[1] >= r[1] and in.pointer[1] < r[1] + r[3] else false;
                if (!inside) grid.dropped = .{ .keys = selectedInOrder(g, s, grid.keys), .point = in.pointer, .target = in.hovered };
                s.suppress_click = true;
            }
            s.press = null;
            s.dragging = false;
        } else if (!s.dragging and @abs(in.pointer[0] - p.at[0]) + @abs(in.pointer[1] - p.at[1]) > drag_threshold * px) {
            // 按的那格没选中：只拖它（同资源管理器）
            if (!s.isSelected(p.key)) s.selectOnly(gpa, p.key);
            s.dragging = true;
            grid.changed = true;
        }
        if (s.dragging and g.core.takeEscape(grid.el.id())) {
            s.dragging = false;
            s.press = null;
            s.suppress_click = true;
        }
        if (s.dragging) grid.dragging = selectedInOrder(g, s, grid.keys);
    }
    // ─── 框选 ───
    const lr = g.core.lastRect(s.list_id) orelse return;
    const scroll = g.core.scrollOffset(s.list_id)[1] / px;
    const local: [2]f32 = .{ (in.pointer[0] - lr[0]) / px, (in.pointer[1] - lr[1]) / px + scroll };
    if (in.press_started and in.pressed == s.list_id and s.list_id != 0) {
        s.marquee = local;
        s.marquee_base.clearRetainingCapacity();
        if (in.ctrl) s.marquee_base.appendSlice(gpa, s.selected.keys()) catch @panic("OOM");
    }
    const start = s.marquee orelse return;
    if (in.pressed == 0) {
        s.marquee = null;
        return;
    }
    // 拖到上下边附近自动滚
    const y_view = (in.pointer[1] - lr[1]) / px;
    const view_h = lr[3] / px;
    if (y_view < edge_scroll) g.core.scrollBy(s.list_id, 0, -(edge_scroll - y_view) / 2 * px) else if (y_view > view_h - edge_scroll) g.core.scrollBy(s.list_id, 0, (y_view - view_h + edge_scroll) / 2 * px);
    if (y_view < edge_scroll or y_view > view_h - edge_scroll) g.core.wakeAt(in.time + 1.0 / 60.0);
    // 框（内容里的逻辑像素）碰到的格：只看框跨过的行、列
    const x0 = @min(start[0], local[0]);
    const x1 = @max(start[0], local[0]);
    const y0 = @min(start[1], local[1]);
    const y1 = @max(start[1], local[1]);
    const list_view = grid.view == .list;
    const pad_top: f32 = if (list_view) 4 else gap;
    const pad_left: f32 = if (list_view) 4 else gap;
    const w: f32 = if (list_view) lr[2] / px - 8 else cell_w;
    const step_x: f32 = if (list_view) w else cell_w + gap;
    const cols = grid.columns;
    const rows = (grid.keys.len + cols - 1) / cols;
    const r0: usize = @intFromFloat(@max(0, @floor((y0 - pad_top) / row_h)));
    const r1: usize = @min(rows, @as(usize, @intFromFloat(@max(0, @floor((y1 - pad_top) / row_h)))) + 1);
    s.selected.clearRetainingCapacity();
    for (s.marquee_base.items) |k| s.selected.put(gpa, k, {}) catch @panic("OOM");
    var r = r0;
    while (r < r1) : (r += 1) for (0..cols) |c| {
        const i = r * cols + c;
        if (i >= grid.keys.len) break;
        const cx = pad_left + @as(f32, @floatFromInt(c)) * step_x;
        const cy = pad_top + @as(f32, @floatFromInt(r)) * row_h;
        const ch = row_h - @as(f32, if (list_view) 2 else gap);
        if (cx < x1 and cx + w > x0 and cy < y1 and cy + ch > y0) s.selected.put(gpa, grid.keys[i], {}) catch @panic("OOM");
    };
    grid.changed = true;
}

/// 选中的键，按 keys 里的顺序（帧 arena）
fn selectedInOrder(g: *Gui, s: *const State, keys: []const u64) []const u64 {
    var out: std.ArrayList(u64) = .empty;
    for (keys) |k| if (s.isSelected(k)) out.append(g.core.arena(), k) catch @panic("OOM");
    return out.items;
}

/// 框选的矩形（按比例铺满）
const unit_rect = [_]ui.PathCmd{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 1, 0 } }, .{ .line = .{ 1, 1 } }, .{ .line = .{ 0, 1 } }, .close };

/// 有焦点时的键盘：←→ ↑↓ / 翻页 / Home / End 移动当前格（Shift 扩展选区），Ctrl+A 全选，Enter 打开，Esc 取消，F2 改名
fn keyboard(grid: *AssetGrid, list: *virtual_list.VirtualList, row_h: f32) void {
    const g = grid.g;
    const s = grid.s;
    const in = g.input();
    const gpa = g.core.gpa;
    const n = grid.keys.len;
    const cols = grid.columns;
    if (in.rename) if (s.active) |a| {
        s.beginRename(a);
        return;
    };
    if (s.selected.count() > 0 and g.core.takeEscape(s.list_id)) {
        s.selected.clearRetainingCapacity();
        grid.changed = true;
        return;
    }
    const cur: ?usize = if (s.active) |a| indexOf(grid.keys, a) else null;
    var target: ?usize = null;
    var shift = in.shift;
    if (in.arrow[0] != 0 or in.arrow[1] != 0) {
        if (cur) |c| {
            const step: isize = @as(isize, in.arrow[0]) + @as(isize, in.arrow[1]) * @as(isize, @intCast(cols));
            const t = @as(isize, @intCast(c)) + step;
            // 往上 / 往前到头停在第一个，往下越过最后一行停在最后一个
            target = if (t < 0) (if (in.arrow[1] < 0) c else 0) else @min(@as(usize, @intCast(t)), n - 1);
        } else target = 0;
    }
    if (in.page != 0) {
        const view = if (g.core.lastRect(s.list_id)) |r| r[3] / g.core.media.scale else 384;
        const per = @max(1, @as(usize, @intFromFloat(view / row_h))) * cols;
        const c = cur orelse 0;
        target = if (in.page > 0) @min(c + per, n - 1) else c -| per;
    }
    for (in.edits) |e| {
        if (e.shift) shift = true;
        switch (e.key) {
            .home => target = 0,
            .end => target = n - 1,
            .select_all => {
                for (grid.keys) |k| s.selected.put(gpa, k, {}) catch @panic("OOM");
                grid.changed = true;
            },
            else => {},
        }
    }
    // Enter 由内核变成对列表的点击（带闪光）：打开当前格
    if (in.clicked == s.list_id and in.flash == s.list_id) if (cur) |c| {
        grid.opened = c;
    };
    const t = target orelse return;
    if (shift and s.anchor != null) s.selectRange(gpa, grid.keys, t) else s.selectOnly(gpa, grid.keys[t]);
    grid.changed = true;
    _ = list.scrollToIndex(t / cols, .nearest);
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const TestData = struct {
    s: State = .{},
    keys: []const u64,
    opened: ?usize = null,
    built: usize = 0,
    o: Props = .{ .height_px = 300 },
    /// 这一帧在拖的个数、松开时拖了几个、改名提交的名字（拷出来）
    dragging: usize = 0,
    dropped: ?usize = null,
    renamed: [32]u8 = undefined,
    renamed_len: ?usize = null,
    fn build(g: *Gui, d: *@This()) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill }, .raw = .{ .padding_px = .{ 0, 0, 60, 0 } } });
        defer col.end();
        var grid = g.assetGrid("材质", &d.s, d.keys, d.o);
        defer grid.end();
        d.built = 0;
        while (grid.next()) |cell| {
            var c = cell;
            defer c.end();
            if (c.index % 3 == 0) c.icon(&kit.lucide.folder) else c.image(.loading);
            c.label(g.core.fmt("材质 {d}", .{c.index + 1}));
            c.detail("12 KB");
            d.built += 1;
        }
        if (grid.opened) |i| d.opened = i;
        d.dragging = grid.dragging.len;
        if (grid.dropped) |dr| d.dropped = dr.keys.len;
        if (grid.renamed) |r| {
            @memcpy(d.renamed[0..r.name.len], r.name);
            d.renamed_len = r.name.len;
        }
    }
};

test "资源网格：空白处拖动框选、拖选中的项出去（牌子写个数、在外面松开是 dropped）、F2 改名 Enter 提交、列表视图一行一项" {
    const keys = try testKeys(40);
    defer testing.allocator.free(keys);
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .keys = keys };
    defer d.s.deinit(testing.allocator);
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 600, .height = 420 });
    for (0..3) |_| try h.frame();
    // 从材质 1 左上角外的空白处拖到材质 7 里：框到 1、2、6、7
    const c1 = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 1" });
    const c7 = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 7" });
    const c7_center = c7.center();
    h.pointer.x, h.pointer.y = .{ c1.box.x - 4, c1.box.y - 4 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.x, h.pointer.y = c7_center;
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "asset_grid", .part = "marquee" }));
    try testing.expectEqual(@as(usize, 4), d.s.selected.count());
    h.pointer.down = false;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "asset_grid", .part = "marquee" }));
    try testing.expectEqual(@as(usize, 4), d.s.selected.count());
    // 按在选中的材质 7 上拖：拖四个，牌子写“4 项”；拖到网格下面松开
    h.pointer.x, h.pointer.y = c7_center;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x, h.pointer.y = .{ c7_center[0] + 20, c7_center[1] + 20 };
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 4), d.dragging);
    _ = try h.get(.{ .component = "asset_grid", .part = "drag_badge", .text = "4 项" });
    const root = try h.get(.{ .component = "asset_grid", .part = "root" });
    h.pointer.x, h.pointer.y = .{ root.box.x + 20, root.box.y + root.box.h + 30 };
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(?usize, 4), d.dropped);
    try h.frame();
    try testing.expectEqual(@as(usize, 0), d.dragging);
    // F2 改名：先点材质 2（当前格），再 F2，输入框里全选了原名，打字替换、Enter 提交
    try h.click(.{ .component = "asset_grid", .part = "cell", .text = "材质 2" });
    try h.frameWith(.{ .rename = true });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "asset_grid", .part = "rename" }));
    try h.typeText("铜");
    try h.press(.enter);
    try h.frame();
    try testing.expectEqualStrings("铜", d.renamed[0..d.renamed_len.?]);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "asset_grid", .part = "rename" }));
    // 列表视图：一行一项，说明在右边
    d.o.view = .list;
    for (0..3) |_| try h.frame();
    try testing.expectEqual(@as(usize, 1), d.s.columns);
    const l1 = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 1" });
    const l2 = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 2" });
    try testing.expectApproxEqAbs(l1.box.y + list_row, l2.box.y, 0.5);
    try testing.expect(l1.box.w > 500);
    try testing.expect(h.count(.{ .component = "asset_grid", .part = "detail" }) > 0);
}

fn testKeys(n: usize) ![]u64 {
    const keys = try testing.allocator.alloc(u64, n);
    for (keys, 0..) |*k, i| k.* = 1000 + i;
    return keys;
}

test "资源网格：列数跟着宽度、一万项只建看得见的几行；点击单选、Ctrl 加选、Shift 连选、双击打开" {
    const keys = try testKeys(10_000);
    defer testing.allocator.free(keys);
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .keys = keys };
    defer d.s.deinit(testing.allocator);
    // 宽 600：(600 - 2 - 16 + 8) / (108 + 8) = 5 列（去掉两侧描边）
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 600, .height = 400 });
    for (0..3) |_| try h.frame();
    try testing.expectEqual(@as(usize, 5), d.s.columns);
    try testing.expect(d.built >= 10 and d.built <= 25);
    const first = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 1" });
    try testing.expectEqual(ui.Role.option, first.node.props.a11y.role);
    const second = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 2" });
    try testing.expectApproxEqAbs(first.box.x + 116, second.box.x, 0.5);
    // 第二行第一个（材质 6）在第一个正下方，行距 96 + 12 + 4 + 20 + 8
    const sixth = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 6" });
    try testing.expectApproxEqAbs(first.box.y + 140, sixth.box.y, 0.5);
    try testing.expectApproxEqAbs(first.box.x, sixth.box.x, 0.5);
    // 点击单选
    try h.click(.{ .component = "asset_grid", .part = "cell", .text = "材质 2" });
    try testing.expect(d.s.isSelected(1001) and d.s.selected.count() == 1);
    try h.frame();
    try testing.expectEqual(ui.Color.accent_soft, (try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 2" })).node.props.look.background);
    // Shift+点击材质 7：选中 2～7
    const c7 = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 7" });
    h.pointer.x, h.pointer.y = c7.center();
    h.pointer.down = true;
    try h.frameWith(.{ .shift = true });
    h.pointer.down = false;
    try h.frameWith(.{ .shift = true });
    try testing.expectEqual(@as(usize, 6), d.s.selected.count());
    // 双击材质 3：只选它、打开
    try h.doubleClick(.{ .component = "asset_grid", .part = "cell", .text = "材质 3" });
    try testing.expectEqual(@as(?usize, 2), d.opened);
    try testing.expectEqual(@as(usize, 1), d.s.selected.count());
}

test "资源网格：方向键按行列移动、Shift 扩展、Ctrl+A 全选、Enter 打开、Esc 取消；没有项时显示说明" {
    const keys = try testKeys(40);
    defer testing.allocator.free(keys);
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .keys = keys };
    defer d.s.deinit(testing.allocator);
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 600, .height = 400 });
    for (0..3) |_| try h.frame();
    try h.click(.{ .component = "asset_grid", .part = "cell", .text = "材质 1" });
    try h.frame();
    // → 到 2，↓ 到下一行的 7
    try h.press(.right);
    try h.press(.down);
    try testing.expectEqual(@as(?u64, 1006), d.s.active);
    // Shift+←：选中 6、7
    try h.frameWith(.{ .arrow = .{ -1, 0 }, .edits = &.{.{ .key = .left, .shift = true }} });
    try testing.expectEqual(@as(usize, 2), d.s.selected.count());
    try h.press(.select_all);
    try testing.expectEqual(@as(usize, 40), d.s.selected.count());
    try h.press(.enter);
    try testing.expectEqual(@as(?usize, 5), d.opened);
    try h.press(.escape);
    try h.frame();
    try testing.expectEqual(@as(usize, 0), d.s.selected.count());
    // End：最后一个滚进来
    try h.press(.end);
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "asset_grid", .part = "cell", .text = "材质 40" });
    d.keys = &.{};
    try h.frame();
    _ = try h.get(.{ .component = "asset_grid", .part = "empty" });
}
