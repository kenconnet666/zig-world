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
//!
//! 未做（记下）：拖出去（拖到场景、拖到文件夹）、框选、就地改名、列表视图切换。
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
    empty,
    pub const component = "asset_grid";
};

pub const Look = struct {};

pub const Own = struct {
    /// 缩略图的边长（逻辑像素）
    tile_px: ?f32 = null,
    /// 列表区的高度（逻辑像素）；不写时填满父元素
    height_px: ?f32 = null,
    /// 没有项时的说明
    empty_text: ?[]const u8 = null,
};

pub const docs = .{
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

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.selected.deinit(gpa);
        s.* = .{};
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
        if (in.clicked != 0 and in.clicked == cell.id()) {
            const gpa = g.core.gpa;
            if (in.shift) s.selectRange(gpa, grid.keys, index) else if (in.ctrl) s.toggle(gpa, key) else s.selectOnly(gpa, key);
            if (in.click_count == 2) grid.opened = index;
            grid.changed = true;
            g.core.wakeAt(in.time);
        }
        _ = g.core.key(0x7AB);
        const thumb = cell.childWith(.thumb, "", &.{ .raw = .{ .width_px = grid.tile, .height_px = grid.tile } });
        return .{ .grid = grid, .index = index, .key = key, .selected = selected, .el = cell, .thumb = thumb };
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
        grid.el.close();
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

    /// 没有缩略图的项（文件夹、音频、脚本）：居中一个大图标
    pub fn icon(c: Cell, v: *const ui.Vector) void {
        if (c.thumb) |t| t.vectorLeaf(.icon, v, null);
    }

    /// 名字（也是这一格的读屏名称）：关掉缩略图区、写在下面
    pub fn label(c: *Cell, name: []const u8) void {
        if (c.thumb) |t| t.close();
        c.thumb = null;
        c.el.node().text = name;
        c.el.patchRoot(&.{ .a11y = .{ .label = name } });
        c.el.leafWith(.label, name, &.{ .raw = .{ .height_px = label_h } });
    }

    pub fn end(c: Cell) void {
        if (c.thumb) |t| t.close();
        c.el.close();
    }
};

pub fn assetGrid(g: *Gui, label: []const u8, s: *State, keys: []const u64, o: Props) AssetGrid {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    if (m.height_px) |h| el.patchRoot(&.{ .raw = .{ .height_px = h } }) else el.patchRoot(&.{ .layout = .{ .height = .fill } });
    const tile = blk: {
        const t = m.tile_px orelse 96;
        break :blk if (std.math.isFinite(t) and t >= 16) t else 96;
    };
    if (keys.len == 0) {
        s.list_id = 0;
        el.patchRoot(&.{ .layout = .{ .justify = .center } });
        el.leaf(.empty, m.empty_text orelse g.t(.empty));
        return .{ .g = g, .el = el, .s = s, .keys = keys, .list = null, .columns = 1, .tile = tile, .focused = false };
    }
    // 列数按上一帧列表的宽度算（第一帧按 4 列，排完版再画一帧）
    const scale = g.core.media.scale;
    const cell_w = tile + 2 * pad;
    const columns: usize = if (g.core.lastRect(s.list_id)) |r| @max(1, @as(usize, @intFromFloat(@floor((r[2] / scale - 2 * gap + gap) / (cell_w + gap))))) else blk: {
        g.core.wakeAt(g.input().time);
        break :blk 4;
    };
    s.columns = columns;
    const rows = (keys.len + columns - 1) / columns;
    const row_h = tile + 2 * pad + label_gap + label_h + gap;

    var grid: AssetGrid = .{ .g = g, .el = el, .s = s, .keys = keys, .list = null, .columns = columns, .tile = tile, .focused = false };
    _ = g.core.key(0x1157);
    var list = g.virtualList(label, rows, .{ .row_height = row_h, .viewport = m.height_px orelse 384, .overscan = 1, .input = .{ .focusable = .off }, .raw = .{ .padding_px = .{ gap, gap, 0, gap } } });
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

/// 有焦点时的键盘：←→ ↑↓ / 翻页 / Home / End 移动当前格（Shift 扩展选区），Ctrl+A 全选，Enter 打开，Esc 取消
fn keyboard(grid: *AssetGrid, list: *virtual_list.VirtualList, row_h: f32) void {
    const g = grid.g;
    const s = grid.s;
    const in = g.input();
    const gpa = g.core.gpa;
    const n = grid.keys.len;
    const cols = grid.columns;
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
    fn build(g: *Gui, d: *@This()) void {
        var grid = g.assetGrid("材质", &d.s, d.keys, d.o);
        defer grid.end();
        d.built = 0;
        while (grid.next()) |cell| {
            var c = cell;
            defer c.end();
            if (c.index % 3 == 0) c.icon(&kit.lucide.folder) else c.image(.loading);
            c.label(g.core.fmt("材质 {d}", .{c.index + 1}));
            d.built += 1;
        }
        if (grid.opened) |i| d.opened = i;
    }
};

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
