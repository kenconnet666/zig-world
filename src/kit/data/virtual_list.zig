//! 虚拟列表：迭代器只交出看得见的行，看不见的行根本不执行界面代码。
//!
//!   var list = g.virtualList("日志", lines.len, .{ .row_height = 20, .viewport = 600 });
//!   defer list.end();
//!   while (list.next()) |row| {
//!       defer row.end();
//!       _ = g.text(lines[row.index], .{});
//!   }
//!
//! 变高行用调用方保留的 MeasuredState。数据变化时调 replace(gpa, keys, estimate)，每帧
//! 调 g.measuredVirtualList(label, &state, opts)。row.key 是原数据键，scrollToKey 在重排后仍定位到同一项。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
/// 这个文件本身就是组件（Part、Own、Props……都在这里）
const Component = @This();

pub const Part = enum {
    root,
    spacer_before,
    row,
    spacer_after,
    pub const component = "virtual_list";
};

pub const Look = struct {};

pub const Own = struct {
    row_height: ?f32 = null,
    horizontal: ?bool = null,
    viewport: ?f32 = null,
    overscan: ?usize = null,
};

pub const docs = .{
    .row_height = "定长模式每项的逻辑像素尺寸（纵向为高，横向为宽），默认 24",
    .horizontal = "沿横向排布和滚动，按项测宽；默认纵向",
    .viewport = "首帧估计的视口高度（逻辑像素）；排版后使用实际高度",
    .overscan = "可见区外多建的行数，滚动时不闪",
};

pub const managed = .{ .row = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .height = .fill, .overflow = .scroll_y }, .a11y = .{ .role = .list } },
        .row = .{ .layout = .{ .shrink = .off }, .a11y = .{ .role = .listitem } },
        .spacer_before = spacer,
        .spacer_after = spacer,
    },
};

const spacer: ui.KitDiv = .{ .layout = .{ .shrink = .off }, .a11y = .{ .hidden = .on } };

pub const Align = enum { nearest, start, center, end };

fn alignedOffset(top: f64, height: f64, viewport: f64, offset: f64, alignment: Align) f64 {
    return switch (alignment) {
        .start => top,
        .center => top + (height - viewport) / 2,
        .end => top + height - viewport,
        .nearest => if (top < offset) top else if (top + height > offset + viewport) @max(top, top + height - viewport) else offset,
    };
}

/// 一个滚动视口的持久状态。调用方在数据增删或重排时提交唯一的键；在普通帧不需要扫描数据。
pub const MeasuredState = struct {
    const Sizes = @import("virtual_sizes.zig");
    const Watched = struct { key: u64, id: u64 };
    const Anchor = struct { key: u64, index: usize, within: f64 };
    sizes: Sizes = .{},
    watched: std.ArrayList(Watched) = .empty,
    anchor: ?Anchor = null,
    seek: ?struct { key: u64, alignment: Align } = null,
    last_offset: f64 = 0,
    cross_size: ?f32 = null,
    axis: u1 = 1,
    scale: f32 = 0,
    reordered: bool = false,

    pub fn deinit(s: *MeasuredState, gpa: std.mem.Allocator) void {
        s.sizes.deinit(gpa);
        s.watched.deinit(gpa);
        s.* = .{};
    }

    pub fn replace(s: *MeasuredState, gpa: std.mem.Allocator, keys: []const u64, estimate: f32) !void {
        try s.sizes.replace(gpa, keys, estimate);
        s.reordered = true;
        if (keys.len == 0) {
            s.anchor = null;
            s.seek = null;
        } else if (s.anchor) |*anchor| {
            if (s.sizes.indexOf(anchor.key)) |index| {
                anchor.index = index;
            } else {
                anchor.index = @min(anchor.index, keys.len - 1);
                anchor.key = keys[anchor.index];
                anchor.within = 0;
            }
        }
    }

    /// 字体或行模板整体变化时重估，随后按实际排版补回可见行的高度。
    pub fn invalidate(s: *MeasuredState) void {
        s.sizes.invalidate();
        s.watched.clearRetainingCapacity();
        s.reordered = true;
    }

    pub fn count(s: *const MeasuredState) usize {
        return s.sizes.count();
    }

    pub fn scrollToKey(s: *MeasuredState, key: u64, alignment: Align) bool {
        if (s.sizes.indexOf(key) == null) return false;
        s.seek = .{ .key = key, .alignment = alignment };
        return true;
    }

    fn anchorAt(s: *MeasuredState, offset: f64) ?Anchor {
        const i = s.sizes.indexAt(offset);
        if (i == s.sizes.count()) return null;
        return .{ .key = s.sizes.keyAt(i), .index = i, .within = offset - s.sizes.offset(i) };
    }

    /// 记下这一帧建的一行（原数据键、行节点）：下一帧开头按它上一帧排出来的高量一次；还没量过时醒一帧补上
    pub fn watch(s: *MeasuredState, core: *ui.Core, index: usize, id: u64) void {
        s.watched.append(core.gpa, .{ .key = s.sizes.keyAt(index), .id = id }) catch @panic("OOM");
        if (!s.sizes.isMeasured(index)) core.wakeAt(core.input.time);
    }

    /// 从 offset 开始、viewport 长的可见区要建的行（前后各多 overscan 行），stop 不包含在内
    pub fn window(s: *const MeasuredState, offset: f64, viewport: f64, overscan: usize) struct { start: usize, stop: usize } {
        const count_ = s.sizes.count();
        const start = s.sizes.indexAt(offset) -| overscan;
        const bottom = offset + viewport;
        const last = s.sizes.indexAt(bottom);
        return .{ .start = start, .stop = @min(count_, (last + @intFromBool(last < count_ and s.sizes.offset(last) < bottom)) +| overscan) };
    }

    /// 每帧建行之前调：按上一帧的排版补上可见行的高，重排、改高度、缩放变了时保持首行不动，处理 scrollToKey；
    /// 返回这一帧的滚动位置（逻辑像素）。id 是滚动容器
    pub fn reconcile(s: *MeasuredState, core: *ui.Core, id: u64, viewport: f64, scale: f32, axis: u1) f64 {
        const rect = core.lastRect(id);
        const current = @as(f64, core.scrollOffset(id)[axis]) / scale;
        const scale_changed = s.scale > 0 and s.scale != scale;
        const restore = s.reordered or rect == null or scale_changed;
        const anchor = if (restore) s.anchor else s.anchorAt(current);
        if (rect) |r| {
            const cross = r[2 + @as(usize, 1 - axis)] / scale;
            if (s.axis != axis) {
                s.invalidate();
                s.axis = axis;
            } else if (s.cross_size != null and (cross != s.cross_size.? or scale != s.scale)) s.sizes.invalidate();
            s.cross_size = cross;
            s.scale = scale;
        }
        for (s.watched.items) |w| if (core.lastRect(w.id)) |r| {
            _ = s.sizes.measure(w.key, r[2 + @as(usize, axis)] / scale);
        };
        s.watched.clearRetainingCapacity();

        var target = current;
        if (anchor) |a| if (s.sizes.indexOf(a.key)) |i| {
            const delta = if (restore and rect != null and !scale_changed) current - s.last_offset else 0;
            target = s.sizes.offset(i) + @min(a.within, s.sizes.sizeAt(i)) + delta;
        };
        if (s.seek) |request| {
            if (s.sizes.indexOf(request.key)) |i| {
                target = alignedOffset(s.sizes.offset(i), s.sizes.sizeAt(i), viewport, target, request.alignment);
                if (s.sizes.isMeasured(i) and rect != null) s.seek = null;
            } else s.seek = null;
        }
        target = std.math.clamp(target, 0, @max(0, s.sizes.offset(s.sizes.count()) - viewport));
        if (@abs(current - target) > 0.01) core.scrollTo(id, axis, @floatCast(target * scale));
        s.last_offset = target;
        s.anchor = s.anchorAt(target);
        s.reordered = false;
        return target;
    }
};

pub const VirtualList = struct {
    el: ui.El(Component),
    next_index: usize,
    end_index: usize,
    count: usize,
    row_height: f32,
    viewport: f32,
    measured: ?*MeasuredState = null,
    axis: u1 = 1,

    pub fn scrollToIndex(list: *VirtualList, index: usize, alignment: Align) bool {
        if (index >= list.count) return false;
        const core = list.el.core;
        if (list.measured) |state| {
            _ = state.scrollToKey(state.sizes.keyAt(index), alignment);
        } else {
            const scale = core.media.scale;
            const top = @as(f64, @floatFromInt(index)) * list.row_height;
            const target = alignedOffset(top, list.row_height, list.viewport, core.scrollOffset(list.el.id())[list.axis] / scale, alignment);
            core.scrollTo(list.el.id(), list.axis, @floatCast(@max(0, target) * scale));
        }
        core.wakeAt(core.input.time);
        return true;
    }

    /// 按逻辑像素定位；随后开始的按键或指针滚动以新位置为起点。
    pub fn scrollToOffset(list: *VirtualList, offset: f32) void {
        if (!std.math.isFinite(offset)) return;
        const core = list.el.core;
        if (list.measured) |s| {
            s.seek = null;
            s.reordered = false;
        }
        core.scrollTo(list.el.id(), list.axis, @max(0, offset) * core.media.scale);
        core.wakeAt(core.input.time);
    }

    pub fn next(list: *VirtualList) ?Row {
        if (list.next_index >= list.end_index) return null;
        const i = list.next_index;
        list.next_index += 1;
        const key = if (list.measured) |s| s.sizes.keyAt(i) else @as(u64, i);
        _ = list.el.core.key(key);
        var div: ui.KitDiv = if (list.measured == null) sized(list.axis, list.row_height) else .{};
        div.a11y = .{ .position_in_set = @intCast(@min(i + 1, std.math.maxInt(i32))), .size_of_set = @intCast(@min(list.count, std.math.maxInt(i32))) };
        const el = list.el.childWith(.row, "", &div);
        if (list.measured) |s| s.watch(el.core, i, el.id());
        return .{ .index = i, .key = key, .el = el };
    }

    pub fn end(list: *VirtualList) void {
        if (list.end_index < list.count) {
            const remaining: f32 = if (list.measured) |s| @floatCast(s.sizes.offset(list.count) - s.sizes.offset(list.end_index)) else @as(f32, @floatFromInt(list.count - list.end_index)) * list.row_height;
            list.el.leafWith(.spacer_after, "", &sized(list.axis, remaining));
        }
        list.el.close();
    }
};

fn sized(axis: u1, extent: f32) ui.KitDiv {
    return if (axis == 0) .{ .raw = .{ .width_px = extent } } else .{ .raw = .{ .height_px = extent } };
}

pub const Row = struct {
    index: usize,
    key: u64,
    el: ui.El(Component),
    pub fn end(r: Row) void {
        r.el.close();
    }
};

fn rowIndex(index: f32, count: usize) usize {
    return if (index >= @as(f32, @floatFromInt(count))) count else @intFromFloat(index);
}

/// 列表和数据表共用的定长区间，stop 不包含在内。滚动的物理坐标由调用方换为逻辑像素。
pub fn fixedRange(count: usize, extent: f32, viewport: f32, scroll: f32, overscan: usize) struct { start: usize, stop: usize } {
    const total = @as(f32, @floatFromInt(count)) * extent;
    const offset = std.math.clamp(scroll, 0, @max(0, total - viewport));
    const first = rowIndex(@floor(offset / extent), count);
    const last = rowIndex(@ceil((offset + viewport) / extent), count);
    return .{ .start = first -| overscan, .stop = @min(count, last +| overscan) };
}

pub fn virtualList(g: *Gui, label: []const u8, count: usize, o: Props) VirtualList {
    return open(g, label, count, null, o);
}

pub fn measuredVirtualList(g: *Gui, label: []const u8, state: *MeasuredState, o: Props) VirtualList {
    return open(g, label, state.sizes.count(), state, o);
}

fn open(g: *Gui, label: []const u8, count: usize, measured: ?*MeasuredState, o: Props) VirtualList {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    if (count == 0) el.node().text = "";
    el.patchRoot(&.{ .a11y = .{ .label = label, .role = if (count == 0) .group else .list } });
    const axis: u1 = if (m.horizontal orelse false) 0 else 1;
    if (axis == 0) el.patchRoot(&.{ .layout = .{ .direction = .row, .overflow = .scroll_x } });
    if (m.input.focusable != .off) @import("../layout/scroll_area.zig").keyboardScroll(g, el, axis);
    const height = m.row_height orelse 24;
    const row_height = if (std.math.isFinite(height) and height > 0) height else 24;
    const scale = g.core.media.scale;
    const viewport = if (g.core.lastRect(el.id())) |r| r[2 + @as(usize, axis)] / scale else @max(0, m.viewport orelse 480);
    const overscan = m.overscan orelse 4;
    if (measured) |s| {
        const offset = s.reconcile(&g.core, el.id(), viewport, scale, axis);
        const w = s.window(offset, viewport, overscan);
        if (w.start > 0) el.leafWith(.spacer_before, "", &sized(axis, @floatCast(s.sizes.offset(w.start))));
        return .{ .el = el, .next_index = w.start, .end_index = w.stop, .count = count, .row_height = s.sizes.estimate, .measured = s, .viewport = viewport, .axis = axis };
    }
    const range = fixedRange(count, row_height, viewport, g.core.scrollOffset(el.id())[axis] / scale, overscan);
    if (range.start > 0) el.leafWith(.spacer_before, "", &sized(axis, @as(f32, @floatFromInt(range.start)) * row_height));
    return .{ .el = el, .next_index = range.start, .end_index = range.stop, .count = count, .row_height = row_height, .viewport = viewport, .axis = axis };
}

test "变高虚拟列表：两倍缩放、按键跳转、前插和改高度保持首行，卸下再挂回恢复位置" {
    const kit = @import("../root.zig");
    const D = struct {
        state: MeasuredState = .{},
        show: bool = true,
        tall_key: ?u64 = null,
        built: usize = 0,
        fn build(g: *Gui, d: *@This()) void {
            if (!d.show) return;
            var list = g.measuredVirtualList("事件", &d.state, .{ .overscan = 2, .viewport = 100, .raw = .{ .height_px = 100 } });
            defer list.end();
            d.built = 0;
            while (list.next()) |row| {
                defer row.end();
                const key = d.state.sizes.keyAt(row.index);
                const height: f32 = if (key == d.tall_key) 90 else if (key % 2 == 0) 20 else 40;
                g.flex(.{ .raw = .{ .height_px = height } }).end();
                d.built += 1;
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    const gpa = std.testing.allocator;
    defer d.state.deinit(gpa);
    const keys = try gpa.alloc(u64, 10001);
    defer gpa.free(keys);
    for (keys, 0..) |*key, i| key.* = i;
    try d.state.replace(gpa, keys[1..], 30);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 200, .metrics = .{ .scale = 2 } });
    for (0..4) |_| try h.frame();
    try std.testing.expectEqual(@as(f32, 40), d.state.sizes.sizeAt(0));
    try std.testing.expect(d.built <= 10);
    try std.testing.expect(d.state.scrollToKey(5000, .start));
    for (0..5) |_| try h.frame();
    try std.testing.expectEqual(@as(u64, 5000), d.state.anchor.?.key);
    try std.testing.expectApproxEqAbs(@as(f64, 0), d.state.anchor.?.within, 0.1);
    try std.testing.expect(d.built <= 10);
    try d.state.replace(gpa, keys, 30);
    d.tall_key = 4999;
    for (0..4) |_| try h.frame();
    try std.testing.expectEqual(@as(u64, 5000), d.state.anchor.?.key);
    const id = (try h.get(.{ .component = "virtual_list", .part = "root" })).id();
    try std.testing.expectApproxEqAbs(d.state.sizes.offset(5000) * 2, @as(f64, g.core.scrollOffset(id)[1]), 1);
    h.options.metrics.scale = 1.5;
    for (0..4) |_| try h.frame();
    try std.testing.expectEqual(@as(u64, 5000), d.state.anchor.?.key);
    d.show = false;
    try h.frame();
    d.show = true;
    for (0..3) |_| try h.frame();
    try std.testing.expectEqual(@as(u64, 5000), d.state.anchor.?.key);
    try d.state.replace(gpa, keys[0..4], 30);
    for (0..3) |_| try h.frame();
    try std.testing.expect(d.state.anchor.?.key < 4);
    try std.testing.expect(!d.state.scrollToKey(5000, .end));
    try d.state.replace(gpa, &.{}, 30);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), d.built);
}

test "横向列表：键盘按视口宽度翻页、Home 和 End 定位，始终只建附近的缩略图" {
    const kit = @import("../root.zig");
    const D = struct {
        first: usize = 0,
        stop: usize = 0,
        fn build(g: *Gui, d: *@This()) void {
            var list = g.virtualList("相册", 1000, .{ .horizontal = true, .row_height = 100, .overscan = 2, .raw = .{ .width_px = 300, .height_px = 120 } });
            defer list.end();
            d.first = list.next_index;
            d.stop = list.end_index;
            while (list.next()) |row| {
                defer row.end();
                _ = g.text(g.fmt("第 {d} 张", .{row.key + 1}), .{});
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try h.frame();
    try h.press(.tab);
    try h.press(.page_down);
    const id = (try h.get(.{ .component = "virtual_list", .part = "root" })).id();
    try std.testing.expectApproxEqAbs(@as(f32, 270), g.core.scrollOffset(id)[0], 1);
    try h.press(.end);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 1000), d.stop);
    try std.testing.expect(d.first >= 995);
    try h.press(.home);
    try h.frame();
    try std.testing.expectEqual(@as(usize, 0), d.first);
    try std.testing.expectEqual(@as(usize, 5), d.stop);
}

test "定高虚拟列表：两倍缩放滚到末行，只构建可见行和缓冲行；数据缩短后回到有效范围" {
    const kit = @import("../root.zig");
    const D = struct {
        count: usize = 10_000,
        first: usize = 0,
        stop: usize = 0,
        fn build(g: *Gui, d: *@This()) void {
            var list = g.virtualList("日志", d.count, .{ .row_height = 20, .overscan = 2, .raw = .{ .height_px = 100 } });
            defer list.end();
            d.first = list.next_index;
            d.stop = list.end_index;
            while (list.next()) |row| {
                defer row.end();
                _ = g.text(g.fmt("行{d}", .{row.index}), .{});
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 200, .metrics = .{ .scale = 2 } });
    try h.frame();
    try h.frame();
    const root = try h.get(.{ .component = "virtual_list", .part = "root" });
    try std.testing.expectEqual(ui.Role.list, root.node.props.a11y.role);
    try std.testing.expectEqual(7, d.stop);
    try std.testing.expectApproxEqAbs(@as(f32, 399_800), g.core.scrollState(root.id()).?.max[1], 1);
    try h.scroll(.{ .component = "virtual_list", .part = "row" }, 2);
    try std.testing.expect(d.first > 0);
    const id = (try h.get(.{ .component = "virtual_list", .part = "root" })).id();
    g.core.scrollTo(id, 1, 399_800);
    try h.frame();
    try std.testing.expectEqual(9_993, d.first);
    try std.testing.expectEqual(10_000, d.stop);
    const row = try h.get(.{ .component = "virtual_list", .part = "row" });
    try std.testing.expectEqual(ui.Role.listitem, row.node.props.a11y.role);
    try std.testing.expectEqual(@as(i32, 9994), row.node.props.a11y.position_in_set.?);
    try std.testing.expectEqual(@as(i32, 10_000), row.node.props.a11y.size_of_set.?);
    try std.testing.expectEqual(@as(f32, 40), row.box.h);
    d.count = 2;
    try h.frame();
    try std.testing.expectEqual(0, d.first);
    try std.testing.expectEqual(2, d.stop);
    try std.testing.expectEqual(@as(f32, 0), g.core.scrollOffset(id)[1]);
    d.count = 0;
    try h.frame();
    try std.testing.expectEqual(ui.Role.group, (try h.get(.{ .component = "virtual_list", .part = "root" })).node.props.a11y.role);
    try std.testing.expectEqual(0, h.count(.{ .component = "virtual_list", .part = "row" }));
}
