//! 一组由调用方管理数据的可排序列表。每帧按显示顺序构建各列表，最后从 group.end() 取得一次移动请求。
//! list 只借用只读切片，拖过其他列表、按 Esc、业务拒绝请求时都不会改动数据。
//! 目标下标表示插入缝隙，同列表时按移除源项后的序列计数。事件里的 key 复制到帧 arena，异步保存时调用方再复制。
const std = @import("std");
const kit = @import("../root.zig");
const ui = @import("ui");
const sort = @import("sortable.zig");
const Gui = kit.Gui;

pub const Move = struct {
    key: []const u8,
    from_group: []const u8,
    from_index: usize,
    to_group: []const u8,
    to_index: usize,
};

const Position = struct { group: u64, index: usize };
const Gesture = struct {
    source: u64,
    key: u64,
    pointer: bool,
    grabbed: bool,
    press: [2]f32,
    target: ?Position,
    scroll_time: f64,
};
const Focus = struct { source_handle: u64, group: u64, key: u64 };
const State = struct {
    drag: ?Gesture = null,
    focus: ?Focus = null,
    announcement: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.announcement.deinit(gpa);
    }
};

const Zone = struct {
    hash: u64,
    key: []const u8,
    label: []const u8,
    view: sort.ListView,
    first: usize,
    count: usize,
};
const Entry = struct { key: []const u8, label: []const u8, hash: u64, handle: u64, item: u64, zone: usize, index: usize };

pub const Group = struct {
    g: *Gui,
    id: u64,
    state: *State,
    zones: std.ArrayList(Zone) = .empty,
    entries: std.ArrayList(Entry) = .empty,

    /// key 在组内唯一；label 是列表的读屏名称。各列表依次建完，组里既可放竖排也可放横排。
    pub fn list(group: *Group, comptime T: type, comptime A: type, key: []const u8, label: []const u8, items: []const T, o: sort.Props) Column(T, A) {
        const hash = sort.hashKey(key);
        _ = group.g.core.key(group.id ^ hash);
        const view = sort.openList(group.g, label, o);
        // 空列表也保留一个完整的放置位置，由使用方的尺寸覆盖。
        if (items.len == 0) view.el.patchRoot(&.{ .layout = .{ .min_height = .control, .min_width = .control } });
        const index = group.zones.items.len;
        group.zones.append(group.g.core.arena(), .{ .key = key, .hash = hash, .label = label, .view = view, .first = group.entries.items.len, .count = items.len }) catch @panic("OOM");
        return .{ .group = group, .zone = index, .items = items };
    }

    fn findZone(group: *const Group, hash: u64) ?usize {
        for (group.zones.items, 0..) |z, i| if (z.hash == hash) return i;
        return null;
    }

    fn findItem(group: *const Group, zone: u64, key: u64) ?Entry {
        const z = group.zones.items[group.findZone(zone) orelse return null];
        for (group.entries.items[z.first..][0..z.count]) |e| if (e.hash == key) return e;
        return null;
    }

    fn handle(group: *const Group, id: u64) ?Entry {
        if (id != 0) for (group.entries.items) |e| if (e.handle == id and !group.zones.items[e.zone].view.disabled) return e;
        return null;
    }

    fn announce(group: *Group, msg: kit.Msg, args: []const []const u8) void {
        const buf = &group.state.announcement;
        buf.clearRetainingCapacity();
        buf.appendSlice(group.g.gpa(), group.g.tf(msg, args)) catch @panic("OOM");
        group.g.core.wakeAt(group.g.input().time);
    }

    fn maxIndex(source: Entry, zone_index: usize, z: Zone) usize {
        return if (source.zone == zone_index) z.count - 1 else z.count;
    }

    fn target(group: *Group, drag: *Gesture, source: Entry, zone_index: usize, index: usize) void {
        const z = group.zones.items[zone_index];
        const next: Position = .{ .group = z.hash, .index = @min(index, maxIndex(source, zone_index, z)) };
        if (drag.target) |old| if (std.meta.eql(old, next)) return;
        drag.target = next;
        group.announce(.sortable_group_over, &.{ source.label, z.label, group.g.fmt("{d}", .{next.index + 1}) });
    }

    /// 用前一帧的屏幕几何定位，裁掉滚动区外的部分。滚动后即使用新的内容坐标判断插入位置。
    fn pointerTarget(group: *Group, drag: *Gesture, source: Entry) void {
        const g = group.g;
        const pt = g.input().pointer;
        var zi = group.zones.items.len;
        while (zi != 0) {
            zi -= 1;
            const z = group.zones.items[zi];
            if (z.view.disabled) continue;
            var bounds = g.core.lastRect(z.view.el.id()) orelse continue;
            var parent = z.view.el.node().parent;
            while (parent != ui.no_parent) {
                const n = g.core.nodes.items[parent];
                if (ui.Arranged.clipsChildren(n.props)) if (g.core.lastRect(n.id)) |r| {
                    const right = @min(bounds[0] + bounds[2], r[0] + r[2]);
                    const bottom = @min(bounds[1] + bounds[3], r[1] + r[3]);
                    bounds[0] = @max(bounds[0], r[0]);
                    bounds[1] = @max(bounds[1], r[1]);
                    bounds[2] = right - bounds[0];
                    bounds[3] = bottom - bounds[1];
                };
                if (ui.Arranged.isOverlayRoot(n.props)) break;
                parent = n.parent;
            }
            if (pt[0] < bounds[0] or pt[0] >= bounds[0] + bounds[2] or pt[1] < bounds[1] or pt[1] >= bounds[1] + bounds[3]) continue;
            const axis: usize = @intFromBool(!z.view.horizontal);
            const sc = sort.scrollContext(g, z.view.el.index, z.view.horizontal);
            const delta = sort.edgeScroll(sc, g, z.view.horizontal, &drag.scroll_time) - sc.total;
            var insertion: usize = 0;
            for (group.entries.items[z.first..][0..z.count]) |e| {
                if (e.handle == source.handle) continue;
                const rect = g.core.lastRect(e.item) orelse continue;
                if (rect[axis] + rect[axis + 2] * 0.5 < pt[axis] + delta) insertion += 1;
            }
            group.target(drag, source, zi, insertion);
            return;
        }
        if (drag.target != null) g.core.wakeAt(g.input().time);
        drag.target = null;
        drag.scroll_time = g.input().time;
    }

    fn keyboardTarget(group: *Group, drag: *Gesture, source: Entry) void {
        const in = group.g.input();
        const current = drag.target orelse return;
        const zi = group.findZone(current.group) orelse {
            group.target(drag, source, source.zone, source.index);
            return;
        };
        const z = group.zones.items[zi];
        const axis: usize = @intFromBool(!group.zones.items[source.zone].view.horizontal);
        const across = in.arrow[1 - axis];
        if (across != 0) {
            var next = zi;
            while (if (across > 0) next + 1 < group.zones.items.len else next > 0) {
                next = if (across > 0) next + 1 else next - 1;
                if (!group.zones.items[next].view.disabled) {
                    group.target(drag, source, next, if (next == source.zone) source.index else current.index);
                    break;
                }
            }
            return;
        }
        var at = @min(current.index, maxIndex(source, zi, z));
        if (in.arrow[axis] > 0) at += 1;
        if (in.arrow[axis] < 0) at -|= 1;
        for (in.edits) |press| switch (press.key) {
            .home => at = 0,
            .end => at = maxIndex(source, zi, z),
            else => {},
        };
        group.target(drag, source, zi, at);
    }

    fn cancel(group: *Group, source: Entry) void {
        group.state.drag = null;
        group.announce(.sortable_cancelled, &.{ source.label, group.g.fmt("{d}", .{source.index + 1}) });
    }

    fn drop(group: *Group, source: Entry, destination: ?Position) ?Move {
        const pos = destination orelse {
            group.cancel(source);
            return null;
        };
        const zi = group.findZone(pos.group) orelse {
            group.cancel(source);
            return null;
        };
        const z = group.zones.items[zi];
        if (z.view.disabled) {
            group.cancel(source);
            return null;
        }
        group.state.drag = null;
        const at = @min(pos.index, maxIndex(source, zi, z));
        if (zi == source.zone and at == source.index) {
            group.announce(.sortable_dropped, &.{ source.label, group.g.fmt("{d}", .{at + 1}), group.g.fmt("{d}", .{z.count}) });
            return null;
        }
        group.announce(.sortable_group_requested, &.{ source.label, z.label, group.g.fmt("{d}", .{at + 1}) });
        group.state.focus = .{ .source_handle = source.handle, .group = z.hash, .key = source.hash };
        const a = group.g.core.arena();
        return .{
            .key = a.dupe(u8, source.key) catch @panic("OOM"),
            .from_group = a.dupe(u8, group.zones.items[source.zone].key) catch @panic("OOM"),
            .from_index = source.index,
            .to_group = a.dupe(u8, z.key) catch @panic("OOM"),
            .to_index = at,
        };
    }

    fn update(group: *Group) ?Move {
        const s = group.state;
        const g = group.g;
        const in = g.input();
        if (s.focus) |req| {
            // 业务可延后确认。只在原把手仍有焦点（或刚随源项消失）时跟随；用户已移焦时立即放弃。
            if (in.focused != 0 and in.focused != req.source_handle) {
                s.focus = null;
            } else if (group.findItem(req.group, req.key)) |moved| {
                if (moved.handle == req.source_handle) {
                    s.focus = null;
                } else if (group.handle(req.source_handle) == null) {
                    g.core.requestFocus(moved.handle);
                    s.focus = null;
                }
            } else if (group.handle(req.source_handle) == null) s.focus = null;
        }
        const activation = in.clicked != 0 and in.click_count == 0;
        if (s.drag == null) {
            const pointer = in.press_started;
            const src = group.handle(if (pointer) in.pressed else if (activation) in.clicked else 0) orelse return null;
            const z = group.zones.items[src.zone];
            s.focus = null;
            s.drag = .{ .source = z.hash, .key = src.hash, .pointer = pointer, .grabbed = !pointer, .press = in.pointer, .target = .{ .group = z.hash, .index = src.index }, .scroll_time = in.time };
            if (!pointer) {
                _ = g.core.takeEscape(group.id);
                if (in.focused != src.handle) g.core.requestFocus(src.handle);
                group.announce(.sortable_grabbed, &.{ src.label, g.fmt("{d}", .{src.index + 1}), g.fmt("{d}", .{z.count}) });
            }
            return null;
        }
        const drag = &s.drag.?;
        const src = group.findItem(drag.source, drag.key) orelse {
            s.drag = null;
            s.announcement.clearRetainingCapacity();
            g.core.wakeAt(in.time);
            return null;
        };
        if (group.zones.items[src.zone].view.disabled or (drag.grabbed and g.core.takeEscape(group.id))) {
            group.cancel(src);
            return null;
        }
        if (!drag.pointer) {
            if (in.focused != src.handle) {
                group.cancel(src);
                return null;
            }
            if (activation and in.clicked == src.handle) return group.drop(src, drag.target);
            group.keyboardTarget(drag, src);
            return null;
        }
        if (!drag.grabbed) {
            if (in.pressed != src.handle) {
                s.drag = null;
                return null;
            }
            const delta = @max(@abs(in.pointer[0] - drag.press[0]), @abs(in.pointer[1] - drag.press[1]));
            if (delta <= 3 * g.core.media.scale) return null;
            drag.grabbed = true;
            _ = g.core.takeEscape(group.id);
            group.announce(.sortable_grabbed, &.{ src.label, g.fmt("{d}", .{src.index + 1}), g.fmt("{d}", .{group.zones.items[src.zone].count}) });
        }
        group.pointerTarget(drag, src);
        if (in.pressed != src.handle) return group.drop(src, drag.target);
        return null;
    }

    /// 所有组建完后调用。只在有效放下的那一帧返回事件；离开、取消、掉回原位返回 null。
    pub fn end(group: *Group) ?Move {
        const result = group.update();
        _ = group.g.core.key(group.id);
        const live = group.g.flex(.{ .layout = .{ .position = .absolute, .overflow = .clip }, .raw = .{ .width_px = 0, .height_px = 0 }, .a11y = .{ .live = .assertive, .label = group.state.announcement.items } });
        live.end();
        return result;
    }
};

pub fn sortableGroup(g: *Gui, key: []const u8) Group {
    const id = g.core.scopeId(sort.hashKey(key) ^ 0x67AA_5027);
    return .{ .g = g, .id = id, .state = g.state(State, id, .{}) };
}

pub fn Column(comptime T: type, comptime A: type) type {
    return struct {
        group: *Group,
        zone: usize,
        items: []const T,
        at: usize = 0,

        const Self = @This();
        pub const Row = struct {
            item: *const T,
            index: usize,
            active: bool,
            g: *Gui,
            view: sort.ItemView,
            label: []const u8,
            mark: usize,

            pub fn end(r: Row) void {
                if (r.g.core.nodes.items.len == r.mark) _ = r.g.text(r.label, .{});
                r.view.content.close();
                r.view.li.close();
            }
        };

        pub fn next(col: *Self) ?Row {
            if (col.at == col.items.len) return null;
            const i = col.at;
            col.at += 1;
            const board = col.group;
            const z = board.zones.items[col.zone];
            const item = &col.items[i];
            const key = A.key(item);
            const label = board.g.core.arena().dupe(u8, if (@hasDecl(A, "label")) A.label(item) else key) catch @panic("OOM");
            std.debug.assert(board.entries.items.len == z.first + i);
            const hash = sort.hashKey(key);
            const active = if (board.state.drag) |d| d.grabbed and d.source == z.hash and d.key == hash else false;
            const v = sort.openItem(board.g, z.view.el, hash, label, z.view.disabled, active, 0, z.view.horizontal, .sortable_group_instructions);
            board.entries.append(board.g.core.arena(), .{ .key = key, .label = label, .hash = hash, .item = v.li.id(), .handle = v.handle, .zone = col.zone, .index = i }) catch @panic("OOM");
            return .{ .item = item, .index = i, .active = active, .g = board.g, .view = v, .label = label, .mark = board.g.core.nodes.items.len };
        }

        pub fn end(col: *Self) void {
            while (col.next()) |row| row.end();
            const z = col.group.zones.items[col.zone];
            if (z.count == 0) z.view.el.leaf(.empty, col.group.g.t(.sortable_empty_group));
            if (col.group.state.drag) |drag| if (drag.grabbed) {
                if (drag.target) |pos| if (pos.group == z.hash and !z.view.disabled) {
                    const g = col.group.g;
                    const zone_rect = g.core.lastRect(z.view.el.id());
                    if (zone_rect) |rect| {
                        const axis: usize = @intFromBool(!z.view.horizontal);
                        var insert = pos.index;
                        var offset: f32 = 0;
                        for (col.group.entries.items[z.first..][0..z.count]) |entry| {
                            if (entry.hash == drag.key and z.hash == drag.source) continue;
                            const row = g.core.lastRect(entry.item) orelse continue;
                            offset = row[axis] - rect[axis];
                            if (insert == 0) break;
                            offset += row[2 + axis];
                            insert -= 1;
                        }
                        const px = offset / g.core.media.scale;
                        var marker: ui.KitDiv = .{ .raw = .{ .left_pct = 0, .top_pct = 0 } };
                        marker.raw.translate_px = if (z.view.horizontal) .{ px, 0 } else .{ 0, px };
                        if (z.view.horizontal) {
                            marker.raw.width_px = 2;
                            marker.layout.height = .fill;
                        } else {
                            marker.raw.height_px = 2;
                            marker.layout.width = .fill;
                        }
                        z.view.el.leafWith(.drop_marker, "", &marker);
                    }
                };
            };
            z.view.el.close();
        }
    };
}

const Tests = struct {
    const Item = struct { id: []const u8 };
    const Access = struct {
        pub fn key(item: *const Item) []const u8 {
            return item.id;
        }
    };
    const left = [_]Item{ .{ .id = "A" }, .{ .id = "B" } };
    const right = [_]Item{.{ .id = "C" }};
    const after = [_]Item{ .{ .id = "C" }, .{ .id = "A" } };
    accepted: bool = false,
    accept_request: bool = false,
    disabled: bool = false,
    empty: bool = false,
    requests: usize = 0,
    to: usize = 0,
    from: usize = 0,
    key_ok: bool = false,

    fn build(g: *Gui, d: *@This()) void {
        const row = g.flex(.{ .layout = .{ .width = .fill, .align_items = .start, .gap = .md } });
        defer row.end();
        var board = g.sortableGroup("board");
        const opts: sort.Props = .{ .raw = .{ .width_px = 150, .min_height_px = 110 } };
        var a = board.list(Item, Access, "left", "待办", if (d.accepted) left[1..] else &left, opts);
        a.end();
        var other = opts;
        other.disabled = d.disabled;
        var b = board.list(Item, Access, "right", "完成", if (d.accepted) &after else if (d.empty) &.{} else &right, other);
        b.end();
        if (board.end()) |m| {
            d.requests += 1;
            d.to = m.to_index;
            d.from = m.from_index;
            d.key_ok = std.mem.eql(u8, m.key, "A") and std.mem.eql(u8, m.from_group, "left") and std.mem.eql(u8, m.to_group, "right");
            if (d.accept_request) d.accepted = true;
        }
    }
};

test "分组排序：键盘跨列只返回事件，允许忽略；接受后焦点跟随，空列也能放入" {
    for ([_]bool{ false, true }) |accept| {
        var g = kit.testGui();
        defer g.deinit();
        var d: Tests = .{ .accept_request = accept, .empty = !accept };
        var h = ui.Harness(Gui, *Tests).init(&g, &d, Tests.build, .{ .width = 420, .height = 250 });
        try h.frame();
        try h.press(.tab);
        try h.press(.space);
        try h.press(.right);
        try h.press(.end);
        try h.frame();
        try std.testing.expectEqual(1, h.count(.{ .component = "sortable", .part = "drop_marker" }));
        try std.testing.expectEqual(0, d.requests);
        try h.press(.space);
        try h.frame();
        try h.frame();
        try std.testing.expect(d.key_ok);
        try std.testing.expectEqual(1, d.requests);
        try std.testing.expectEqual(0, d.from);
        try std.testing.expectEqual(@as(usize, @intFromBool(accept)), d.to);
        try std.testing.expectEqualStrings("移动 A", h.focused().?.node.props.a11y.label.?);
        try std.testing.expectEqual(@as(usize, if (accept) 3 else 2), h.count(.{ .component = "sortable", .part = "item" }));
        try std.testing.expectEqual(0, h.count(.{ .component = "sortable", .part = "drop_marker" }));
    }
}

test "分组排序：调用方延迟写回时不重发请求，焦点随同一个任务交接" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Tests = .{};
    var h = ui.Harness(Gui, *Tests).init(&g, &d, Tests.build, .{ .width = 420, .height = 250 });
    try h.frame();
    try h.press(.tab);
    const old_handle = h.input.focused;
    try h.press(.space);
    try h.press(.right);
    try h.press(.end);
    try h.press(.space);
    try h.run(0.2);
    try std.testing.expectEqual(1, d.requests);
    try std.testing.expectEqual(old_handle, h.input.focused);
    d.accepted = true;
    try h.frame();
    try h.frame();
    try std.testing.expectEqual(1, d.requests);
    try std.testing.expect(old_handle != h.input.focused);
    try std.testing.expectEqualStrings("移动 A", h.focused().?.node.props.a11y.label.?);
}

test "分组排序：指针跨列在松手时发出一次请求，禁用、Esc 和放在组外都不转移" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Tests = .{};
    var h = ui.Harness(Gui, *Tests).init(&g, &d, Tests.build, .{ .width = 420, .height = 250 });
    try h.frame();
    try h.frame();
    const first: ui.Query = .{ .component = "drag_handle", .part = "root" };
    for (0..4) |attempt| {
        d.disabled = attempt == 1;
        try h.frame();
        const target = (try h.get(.{ .component = "sortable", .part = "root", .nth = 1 })).box;
        try h.pressAt(first);
        h.pointer.x = if (attempt == 3) 410 else target.x + 15;
        h.pointer.y = target.y + target.h - 4;
        try h.frame();
        try h.frame();
        if (attempt == 2) try h.press(.escape);
        try h.release();
        try h.frame();
        try std.testing.expectEqual(1, d.requests);
        try std.testing.expect(d.key_ok);
        try std.testing.expectEqual(1, d.to);
        try std.testing.expect(!d.accepted);
    }
}
