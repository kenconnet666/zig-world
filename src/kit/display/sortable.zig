//! 可拖动排序的列表：每项前有一个把手（DragHandle），拖动或用键盘改变顺序，直接改调用方的切片。对照 vue-tsx-pro display/list/Sortable
//! 和 utils/dom/sortable.ts（单列表；跨列表的受控接口见 sortable_group.zig）。
//!
//!   const Tasks = struct {
//!       pub fn key(t: *const Task) []const u8 { return t.id; }
//!       pub fn label(t: *const Task) []const u8 { return t.title; }      // 可选：把手的名称与读屏播报，默认是 key
//!   };
//!   var list = g.sortable(Task, Tasks, "今日待办", app.tasks.items, .{ .disabled = locked });
//!   defer list.end();                                                   // 不写循环时 end 按 label 建各项
//!   while (list.next()) |row| {                                         // 每项的内容
//!       defer row.end();
//!       _ = g.text(row.item.title, .{});
//!   }
//!   if (list.changed) save();                                           // 顺序变了（这一帧 items 已经重排）
//!
//! - 指针：在把手上按下、拖动超过 3px 才开始；被拖的项跟着指针（盖在别的项上面、品牌色边框加阴影），越过别的项的中线时数据立即重排；
//!   松开放下；拖动中按 Esc 取消、回到原来的位置。
//! - 键盘：把手上空格 / Enter 拿起，方向键（竖排 ↑↓，横排 ←→）移动一位，Home / End 移到两端，空格 / Enter 放下，Esc 取消；
//!   焦点离开把手时就地放下。项的 id 按 key 算，重排后焦点还在被移动的项的把手上。
//! - 读屏：把手的名称“移动 某某”、操作说明、拿起时按下；拿起、移动、放下、取消都播报（assertive）。
//! 外观同对面：项是浅描边的表面（圆角 md）、竖排时占满宽、横排时不收缩，间距 xs；把手的点击区域至少 1.75em。
//! 列表自己不滚动：项多时在外面包 ScrollArea。disabled 时把手不可用，列表照常显示。
//!
//! 单列表就地重排切片；需要跨列表、校验或延迟写回时用 g.sortableGroup，见 sortable_group.zig。两种接口共用行与把手的配方。
//! 指针进入滚动区边缘时持续滚动；换位和松手按 120ms 缓动，系统要求减少动效时直接到位。
//! 操作期间调用方插删、调序或换轴时采用新数据并结束旧操作。当前界面按从左到右排版。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const drag_handle = @import("../base/drag_handle.zig");
/// 这个文件本身就是组件（Part、Own、Props……）
const Component = @This();

pub const Part = enum {
    root,
    /// 一项（role listitem）
    item,
    handle,
    /// 内容（自定义内容写在这里）
    content,
    /// 读屏播报（看不见）
    announce,
    /// 分组拖放的插入线
    drop_marker,
    empty,
    pub const component = "sortable";
};

pub const Orientation = enum { vertical, horizontal };
pub const Look = struct { orientation: Orientation = .vertical };

pub const Own = struct {
    /// 排列方向，默认 vertical
    orientation: ?Orientation = null,
    /// 不可用：不能拖动
    disabled: ?bool = null,
};

pub const docs = .{
    .orientation = "排列方向：vertical 竖排（默认，键盘 ↑↓），horizontal 横排（键盘 ←→）",
    .disabled = "不可用：把手不能拖动，列表照常显示",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
/// 把手是 DragHandle
pub const sub = .{ .handle = drag_handle };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xs }, .a11y = .{ .role = .list } },
        // 同对面 surfaceStyles.subtle 加一行：起始边是把手（自带留白），结束边多留一点
        .item = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .padding = .{ .y = .xs, .left = .xs, .right = .sm } },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border_muted }, .radius = .{ .all = .md }, .foreground = .text },
            .a11y = .{ .role = .listitem },
        },
        // 把手的点击区域：max(1.75em, 24px)
        .handle = .{ .raw = .{ .width_em = 1.75, .height_em = 1.75, .min_width_px = 24, .min_height_px = 24 } },
        .content = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none } },
        .empty = .{ .layout = .{ .padding = .{ .all = .sm } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        .drop_marker = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .accent }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        .announce = .{ .layout = .{ .position = .absolute, .overflow = .clip }, .a11y = .{ .live = .assertive }, .raw = .{ .width_px = 0, .height_px = 0 } },
    },
    .variants = .{
        // 横排时项不收缩：放不下就溢出（外面包 ScrollArea 横向滚动）
        .orientation = .{ .vertical = .{}, .horizontal = .{ .root = .{ .layout = .{ .direction = .row } }, .item = .{ .layout = .{ .shrink = .off } } } },
    },
};

/// 拿起时浮起来：盖在别的项上面、品牌色边框、阴影（同对面 active 档位）
const active_item: ui.KitDiv = .{ .look = .{ .border = .{ .color = .accent }, .shadow = .md } };

/// 按下时各项沿排列方向的位置（物理像素，按原来的顺序）：判断越过了谁的中线、算被拖的项该平移多少
const Slot = struct { start: f32, size: f32 };

/// 行的身份与让位动画一起随数据换位。shift 是上一帧实际画出的逻辑像素偏移。
const RowState = struct {
    key: u64,
    item: u64 = 0,
    handle: u64 = 0,
    shift: f32 = 0,
    anim_from: f32 = 0,
    anim_at: f64 = 0,

    fn animate(row: *RowState, from: f32, now: f64) void {
        row.anim_from = from;
        row.anim_at = now;
    }

    fn displacement(row: *RowState, g: *Gui) f32 {
        if (row.anim_from == 0) return 0;
        const progress: f32 = @floatCast((g.input().time - row.anim_at) / 0.12);
        if (g.core.reduced_motion or progress >= 1) {
            row.anim_from = 0;
            return 0;
        }
        g.core.wakeAt(g.input().time);
        return row.anim_from * (1 - ui.ease(.standard, progress));
    }
};

/// 最近可滚祖先的可见范围、同轴上所有祖先的累计滚动量（物理像素）。
pub const Scroll = struct {
    id: u64 = 0,
    offset: f32 = 0,
    max: f32 = 0,
    total: f32 = 0,
    low: f32 = 0,
    high: f32,
    cross_low: f32 = 0,
    cross_high: f32,
};

/// 跨帧的状态（按列表存）
const State = struct {
    /// 拿起的项（key 的散列，0 是没有）、是不是指针拖的、拿起时的位置
    active: u64 = 0,
    by_pointer: bool = false,
    from: usize = 0,
    /// 指针在某个把手上按下了、还没拖过 3px（key 的散列）；按下的位置
    pending: u64 = 0,
    press: [2]f32 = .{ 0, 0 },
    press_scroll: f32 = 0,
    press_shift: f32 = 0,
    scroll_time: f64 = 0,
    horizontal: bool = false,
    slots: std.ArrayList(Slot) = .empty,
    rows: std.ArrayList(RowState) = .empty,
    /// 读屏播报
    announcement: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.slots.deinit(gpa);
        s.rows.deinit(gpa);
        s.announcement.deinit(gpa);
    }
};

pub fn scrollContext(g: *Gui, index: u32, horizontal: bool) Scroll {
    const core = &g.core;
    const axis: usize = @intFromBool(!horizontal);
    var result: Scroll = .{ .high = core.media.viewport_px[axis], .cross_high = core.media.viewport_px[1 - axis] };
    var i = index;
    while (i != ui.no_parent) {
        const n = core.nodes.items[i];
        if (ui.Arranged.scrollAxes(n.props)[axis]) {
            if (core.scrollState(n.id)) |sc| {
                result.total += sc.offset[axis];
                if (result.id == 0 and sc.max[axis] > 0) {
                    result.id = n.id;
                    result.offset = sc.offset[axis];
                    result.max = sc.max[axis];
                }
            }
        }
        if (result.id != 0 and ui.Arranged.clipsChildren(n.props)) {
            if (core.lastRect(n.id)) |r| {
                result.low = @max(result.low, r[axis]);
                result.high = @min(result.high, r[axis] + r[axis + 2]);
                result.cross_low = @max(result.cross_low, r[1 - axis]);
                result.cross_high = @min(result.cross_high, r[1 - axis] + r[3 - axis]);
            }
        }
        if (ui.Arranged.isOverlayRoot(n.props)) break;
        i = n.parent;
    }
    return result;
}

/// 按经过的时间滚，速度从边缘内 40 逻辑像素处的零逐渐升到每秒 960 像素。
pub fn edgeScroll(sc: Scroll, g: *Gui, horizontal: bool, previous: *f64) f32 {
    const now = g.input().time;
    const dt: f32 = @floatCast(std.math.clamp(now - previous.*, 0, 1.0 / 30.0));
    previous.* = now;
    if (sc.id == 0 or sc.high <= sc.low) return sc.total;
    const axis: u1 = @intFromBool(!horizontal);
    const pointer = g.input().pointer;
    if (pointer[1 - axis] < sc.cross_low or pointer[1 - axis] > sc.cross_high) return sc.total;
    const scale = g.core.media.scale;
    const edge = @min(40 * scale, (sc.high - sc.low) / 2);
    const at = pointer[axis];
    const speed = std.math.clamp((at - (sc.high - edge)) / edge, 0, 1) - std.math.clamp((sc.low + edge - at) / edge, 0, 1);
    if (speed == 0 or (speed < 0 and sc.offset <= 0) or (speed > 0 and sc.offset >= sc.max)) return sc.total;
    const offset = std.math.clamp(sc.offset + speed * 960 * scale * dt, 0, sc.max);
    g.core.scrollTo(sc.id, axis, offset);
    g.core.wakeAt(now);
    return sc.total + offset - sc.offset;
}

pub const ListView = struct { el: ui.El(Component), disabled: bool, horizontal: bool };

pub fn openList(g: *Gui, label: []const u8, o: Props) ListView {
    const m = g.resolve(Component, o);
    const el = g.open(Component, label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    return .{ .el = el, .disabled = m.disabled orelse false, .horizontal = m.orientation == .horizontal };
}

pub const ItemView = struct { li: ui.El(Component), handle: u64, content: ui.El(Component) };

pub fn openItem(g: *Gui, el: ui.El(Component), key: u64, label: []const u8, disabled: bool, active: bool, shift: f32, horizontal: bool, instructions: kit.Msg) ItemView {
    _ = g.core.key(key);
    var d: ui.KitDiv = if (active) active_item else .{};
    if (active) d.raw.raised = true;
    if (shift != 0) d.raw.translate_px = if (horizontal) .{ shift, 0 } else .{ 0, shift };
    const li = el.childWith(.item, "", &d);
    const hp = el.sub(.handle, .{ .disabled = disabled, .pressed = active, .description = g.t(instructions) });
    const h = drag_handle.dragHandle(g, g.tf(.sortable_handle, &.{label}), hp);
    return .{ .li = li, .handle = h.id, .content = li.child(.content, "") };
}

pub fn hashKey(key: []const u8) u64 {
    const hash = std.hash.Wyhash.hash(0x5027, key);
    return if (hash == 0) 1 else hash;
}

/// 打开着的列表：`while (list.next()) |row| { defer row.end(); ... }`，`defer list.end()`
pub fn Sortable(comptime T: type, comptime A: type) type {
    return struct {
        const Self = @This();

        g: *Gui,
        el: ui.El(Component),
        items: []T,
        s: *State,
        disabled: bool,
        /// 这一帧顺序变了（items 已经重排）
        changed: bool = false,
        next_i: usize = 0,
        /// 被拖的项这一帧的平移（逻辑像素，沿排列方向）
        offset: f32 = 0,
        horizontal: bool,

        pub const Row = struct {
            list: *Self,
            index: usize,
            item: *T,
            /// 正被拖动或被键盘拿起
            active: bool,
            li: ui.El(Component),
            content: ui.El(Component),
            mark: usize,

            pub fn end(r: Row) void {
                if (r.list.g.core.nodes.items.len == r.mark) _ = r.list.g.text(labelOf(r.item), .{});
                r.content.close();
                r.li.close();
            }
        };

        fn labelOf(item: *const T) []const u8 {
            return if (@hasDecl(A, "label")) A.label(item) else A.key(item);
        }

        fn indexOf(self: *const Self, key: u64) ?usize {
            for (self.s.rows.items, 0..) |row, i| if (row.key == key) return i;
            return null;
        }

        fn handleIndex(self: *const Self, id: u64) ?usize {
            if (id == 0) return null;
            for (self.s.rows.items, 0..) |row, i| if (row.handle == id) return i;
            return null;
        }

        /// 外部插删、调序或换轴后，上一轮的手势和几何失效，接受调用方的新顺序。
        fn syncRows(self: *Self) void {
            const s = self.s;
            if (s.horizontal == self.horizontal and s.rows.items.len == self.items.len) {
                for (s.rows.items, self.items) |row, *it| {
                    if (row.key != hashKey(A.key(it))) break;
                } else return;
            }
            s.active = 0;
            s.pending = 0;
            s.announcement.clearRetainingCapacity();
            s.horizontal = self.horizontal;
            s.rows.resize(self.g.gpa(), self.items.len) catch @panic("OOM");
            for (s.rows.items, self.items) |*row, *it| row.* = .{ .key = hashKey(A.key(it)) };
        }

        fn slot(self: *const Self, i: usize) ?Slot {
            const row = self.s.rows.items[i];
            const r = self.g.core.lastRect(row.item) orelse return null;
            const axis: usize = @intFromBool(!self.horizontal);
            return .{ .start = r[axis] - row.shift * self.g.core.media.scale, .size = r[2 + axis] };
        }

        /// 按旧布局的起点和大小求换位前后的差，再从当前显示位置缓到新位置。
        fn animateMove(self: *Self, from: usize, to: usize) void {
            const source = self.slot(from) orelse return;
            const dest = self.slot(to) orelse return;
            const forward = from < to;
            const adjacent = self.slot(if (forward) from + 1 else from - 1) orelse return;
            const moved_to = if (forward) dest.start + dest.size - source.size else dest.start;
            const pushed = if (forward) adjacent.start - source.start else adjacent.start + adjacent.size - source.start - source.size;
            const rows = self.s.rows.items;
            for (@min(from, to)..@max(from, to) + 1) |i| {
                const delta = if (i == from) source.start - moved_to else pushed;
                rows[i].animate(rows[i].shift + delta / self.g.core.media.scale, self.g.input().time);
            }
        }

        fn moveTo(self: *Self, from: usize, to: usize) void {
            if (from == to) return;
            if (!self.g.core.reduced_motion) self.animateMove(from, to);
            const lo = @min(from, to);
            const limit = @max(from, to) + 1;
            const pivot = if (from < to) 1 else from - to;
            std.mem.rotate(T, self.items[lo..limit], pivot);
            std.mem.rotate(RowState, self.s.rows.items[lo..limit], pivot);
            self.changed = true;
        }

        fn announce(self: *Self, m: kit.Msg, i: usize) void {
            const g = self.g;
            const text = g.tf(m, &.{ labelOf(&self.items[i]), g.fmt("{d}", .{i + 1}), g.fmt("{d}", .{self.items.len}) });
            self.s.announcement.clearRetainingCapacity();
            self.s.announcement.appendSlice(g.gpa(), text) catch @panic("OOM");
        }

        fn grab(self: *Self, i: usize, by_pointer: bool) void {
            self.s.active = self.s.rows.items[i].key;
            self.s.by_pointer = by_pointer;
            self.s.from = i;
            self.announce(.sortable_grabbed, i);
        }

        fn drop(self: *Self) void {
            if (self.indexOf(self.s.active)) |i| {
                if (self.s.by_pointer) {
                    const row = &self.s.rows.items[i];
                    row.animate(row.shift, self.g.input().time);
                }
                self.announce(.sortable_dropped, i);
            }
            self.s.active = 0;
            self.s.pending = 0;
        }

        fn cancel(self: *Self) void {
            if (self.indexOf(self.s.active)) |i| {
                if (i == self.s.from and self.s.by_pointer) {
                    const row = &self.s.rows.items[i];
                    row.animate(row.shift, self.g.input().time);
                } else self.moveTo(i, self.s.from);
                self.announce(.sortable_cancelled, self.s.from);
            }
            self.s.active = 0;
            self.s.pending = 0;
        }

        /// 按下时记下各项的位置（上一帧的矩形）
        fn snapshot(self: *Self) bool {
            const s = self.s;
            const g = self.g;
            s.slots.clearRetainingCapacity();
            for (0..self.items.len) |i| {
                s.slots.append(g.gpa(), self.slot(i) orelse return false) catch @panic("OOM");
            }
            return true;
        }

        /// 指针拖动：按被拖的项的中心越过了谁的中线重排数据，算它这一帧的平移
        fn dragTo(self: *Self, delta: f32) void {
            const s = self.s;
            const f = s.from;
            if (f >= s.slots.items.len) return;
            const me = s.slots.items[f];
            const center = me.start + me.size / 2 + delta;
            var target: usize = 0;
            for (s.slots.items, 0..) |sl, k| if (k != f and sl.start + sl.size / 2 < center) {
                target += 1;
            };
            const cur = self.indexOf(s.active) orelse return;
            if (cur != target) {
                self.moveTo(cur, target);
                self.announce(.sortable_moved, target);
            }
            // 被拖的项在新位置上的自然起点：往后挪时和原来第 target 项的末端对齐，往前挪时是它的起点
            const t = target;
            const natural = if (t > f) s.slots.items[t].start + s.slots.items[t].size - me.size else if (t < f) s.slots.items[t].start else me.start;
            self.offset = (me.start + delta - natural) / self.g.core.media.scale;
        }

        fn input(self: *Self) void {
            const g = self.g;
            const s = self.s;
            const in = g.input();
            const scale = g.core.media.scale;
            if (s.active != 0 and in.escape and g.core.takeEscape(self.el.id())) {
                self.cancel();
                return;
            }
            // 不可用：放下正在拖的
            if (self.disabled) {
                if (s.active != 0) self.drop();
                s.pending = 0;
                return;
            }

            // ─── 指针 ───
            if (in.press_started and s.active == 0) {
                if (self.handleIndex(in.pressed)) |i| {
                    if (self.snapshot()) {
                        s.pending = s.rows.items[i].key;
                        s.press = in.pointer;
                        s.press_shift = s.rows.items[i].shift * scale;
                        s.press_scroll = scrollContext(g, self.el.index, self.horizontal).total;
                        s.scroll_time = in.time;
                    }
                }
            }
            if (s.pending != 0) {
                const held = self.handleIndex(in.pressed);
                if (held != null and s.rows.items[held.?].key == s.pending) {
                    const axis: usize = @intFromBool(!self.horizontal);
                    const delta = in.pointer[axis] - s.press[axis];
                    if (s.active == 0 and @abs(delta) > 3 * scale) self.grab(held.?, true);
                    if (s.active != 0 and s.by_pointer) {
                        const sc = scrollContext(g, self.el.index, self.horizontal);
                        const scroll = edgeScroll(sc, g, self.horizontal, &s.scroll_time) - s.press_scroll;
                        self.dragTo(delta + scroll + s.press_shift);
                    }
                } else {
                    // 松开了
                    if (s.active != 0 and s.by_pointer) self.drop();
                    s.pending = 0;
                }
            }

            // ─── 键盘 ───
            // Input.click_count 对键盘和读屏激活都是 0，指针单击把手不等于拿起。
            const kb_click = in.clicked != 0 and in.click_count == 0;
            if (kb_click) if (self.handleIndex(in.clicked)) |i| {
                const key = s.rows.items[i].key;
                if (s.active == key and !s.by_pointer) self.drop() else if (s.active == 0) self.grab(i, false);
            };
            if (s.active != 0 and !s.by_pointer) {
                const i = self.indexOf(s.active) orelse {
                    s.active = 0;
                    return;
                };
                const handle_id = s.rows.items[i].handle;
                if (in.focused != handle_id) {
                    // 读屏可以先调用把手再给焦点；键盘已拿起后移出则就地放下。
                    if (kb_click and in.clicked == handle_id) {
                        g.core.requestFocus(handle_id);
                    } else {
                        self.drop();
                        return;
                    }
                }
                const n = self.items.len;
                const step: isize = if (self.horizontal) in.arrow[0] else in.arrow[1];
                var to: ?usize = null;
                if (step > 0 and i + 1 < n) to = i + 1;
                if (step < 0 and i > 0) to = i - 1;
                for (in.edits) |e| switch (e.key) {
                    .home => to = 0,
                    .end => to = n - 1,
                    else => {},
                };
                if (to) |t| if (t != i) {
                    self.moveTo(i, t);
                    self.announce(.sortable_moved, t);
                };
            }
        }

        pub fn next(self: *Self) ?Row {
            if (self.next_i >= self.items.len) return null;
            const i = self.next_i;
            self.next_i += 1;
            const g = self.g;
            const s = self.s;
            const item = &self.items[i];
            const state = &s.rows.items[i];
            const hash = state.key;
            const active = s.active == hash;
            if (active and s.by_pointer) {
                state.shift = self.offset;
                state.anim_from = 0;
            } else state.shift = state.displacement(g);
            const view = openItem(g, self.el, hash, labelOf(item), self.disabled, active, state.shift, self.horizontal, .sortable_instructions);
            state.item = view.li.id();
            state.handle = view.handle;
            return .{ .list = self, .index = i, .item = item, .active = active, .li = view.li, .content = view.content, .mark = g.core.nodes.items.len };
        }

        pub fn end(self: *Self) void {
            while (self.next()) |r| r.end();
            const g = self.g;
            _ = g.core.key(0xA770);
            self.el.leafWith(.announce, "", &.{ .a11y = .{ .label = self.s.announcement.items } });
            if (self.changed) g.core.wakeAt(g.input().time);
            self.el.close();
        }
    };
}

pub fn sortable(g: *Gui, comptime T: type, comptime A: type, label: []const u8, items: []T, o: Props) Sortable(T, A) {
    const view = openList(g, label, o);
    const el = view.el;
    const s = g.state(State, el.id() ^ 0x5027_AB1E, .{});
    var self: Sortable(T, A) = .{ .g = g, .el = el, .items = items, .s = s, .disabled = view.disabled, .horizontal = view.horizontal };
    self.syncRows();
    self.input();
    if (s.active != 0) _ = g.core.takeEscape(el.id());
    return self;
}

// ───────────── 测试 ─────────────

const testing = std.testing;
const Task = struct { id: []const u8 };
const Tasks = struct {
    pub fn key(t: *const Task) []const u8 {
        return t.id;
    }
};

const Demo = struct {
    tasks: [4]Task = .{ .{ .id = "a" }, .{ .id = "b" }, .{ .id = "c" }, .{ .id = "d" } },
    changes: u32 = 0,
    fn build(g: *Gui, d: *Demo) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill }, .raw = .{ .padding_px = .{ 20, 20, 20, 20 } } });
        defer col.end();
        var list = g.sortable(Task, Tasks, "任务", &d.tasks, .{});
        list.end();
        if (list.changed) d.changes += 1;
        _ = g.button("别处", .{});
    }
    fn order(d: *const Demo) [4]u8 {
        var out: [4]u8 = undefined;
        for (d.tasks, 0..) |t, i| out[i] = t.id[0];
        return out;
    }
};

test "拖动排序：键盘空格拿起、↓ 移动、空格放下；Esc 取消回到原位；焦点跟着被移动的项；读屏播报" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 400, .height = 400 });
    try h.frame();
    const handle_q: ui.Query = .{ .component = "drag_handle", .part = "root" };
    try testing.expectEqualStrings("移动 a", (try h.get(handle_q)).node.props.a11y.label.?);
    try h.press(.tab);
    try h.press(.space);
    try h.frame();
    try testing.expectEqual(ui.Tri.yes, (try h.get(handle_q)).node.props.a11y.checked);
    try testing.expectEqualStrings("已拿起 a，在第 1 位，共 4 项", (try h.get(.{ .component = "sortable", .part = "announce" })).node.props.a11y.label.?);
    try h.press(.down);
    try h.press(.down);
    try h.frame();
    try testing.expectEqualSlices(u8, "bcad", &d.order());
    // 焦点还在 a 的把手上
    const a_handle = try h.get(.{ .component = "drag_handle", .part = "root", .nth = 2 });
    try testing.expectEqualStrings("移动 a", a_handle.node.props.a11y.label.?);
    try testing.expectEqual(a_handle.id(), h.input.focused);
    try h.press(.space);
    try h.frame();
    try testing.expectEqualStrings("已放下 a，在第 3 位，共 4 项", (try h.get(.{ .component = "sortable", .part = "announce" })).node.props.a11y.label.?);
    // 再拿起、End 到最后、Esc 取消：回到第 3 位
    try h.press(.space);
    try h.press(.end);
    try h.frame();
    try testing.expectEqualSlices(u8, "bcda", &d.order());
    try h.press(.escape);
    try h.frame();
    try testing.expectEqualSlices(u8, "bcad", &d.order());
    try testing.expect(d.changes >= 3);
}

test "拖动排序：指针在把手上按下拖过下一项的中线就重排，被拖的项跟着指针、画在上层；松开放下" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 400, .height = 400 });
    try h.frame();
    try h.frame();
    const first = try h.get(.{ .component = "sortable", .part = "item" });
    const handle = try h.get(.{ .component = "drag_handle", .part = "root" });
    const step = (try h.get(.{ .component = "sortable", .part = "item", .nth = 1 })).box.y - first.box.y;
    h.pointer.x = handle.box.x + handle.box.w / 2;
    h.pointer.y = handle.box.y + handle.box.h / 2;
    try h.frame();
    h.pointer.down = true;
    try h.frame();
    // 往下拖 1.2 项：越过 b 的中线，顺序变成 b a c d
    h.pointer.y += step * 1.2;
    try h.frame();
    try h.frame();
    try testing.expectEqualSlices(u8, "bacd", &d.order());
    const moving = try h.get(.{ .component = "sortable", .part = "item", .nth = 1 });
    try testing.expect(moving.node.props.raw.raised.?);
    // 跟着指针：起点比按下时低 1.2 项
    try testing.expectApproxEqAbs(first.box.y + step * 1.2, moving.box.y, 1);
    h.pointer.down = false;
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(?bool, null), (try h.get(.{ .component = "sortable", .part = "item", .nth = 1 })).node.props.raw.raised);
    try testing.expectEqualSlices(u8, "bacd", &d.order());
}

test "拖动排序：外部删除或重排后结束旧操作，Esc 不改新的顺序" {
    const D = struct {
        items: [4]Task = .{ .{ .id = "a" }, .{ .id = "b" }, .{ .id = "c" }, .{ .id = "d" } },
        len: usize = 4,
        fn build(g: *Gui, d: *@This()) void {
            var list = g.sortable(Task, Tasks, "列表", d.items[0..d.len], .{});
            list.end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    try h.frameWith(.{ .focus = (try h.get(.{ .component = "drag_handle", .nth = 3, .part = "root" })).id() });
    try h.press(.space);
    try h.press(.home);
    try testing.expectEqualStrings("d", d.items[0].id);
    d.len = 2;
    try h.frame();
    try testing.expectEqual(ui.Tri.no, (try h.get(.{ .component = "drag_handle", .part = "root" })).node.props.a11y.checked);
    try h.press(.escape);
    try testing.expectEqualStrings("d", d.items[0].id);
}

test "拖动排序：换位由原位置缓到新位置，抬高的行先命中；减少动效时直接到位" {
    for ([_]bool{ false, true }) |reduced| {
        var g = kit.testGui();
        defer g.deinit();
        var d: Demo = .{};
        var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 400, .height = 400, .reduced_motion = reduced });
        try h.frame();
        const first: ui.Query = .{ .component = "sortable", .part = "item" };
        const second: ui.Query = .{ .component = "sortable", .part = "item", .nth = 1 };
        const start = (try h.get(first)).box.y;
        const finish = (try h.get(second)).box.y;
        const handle = (try h.get(.{ .component = "drag_handle", .part = "root" })).id();
        // 读屏直接调用 Toggle，没有先把键盘焦点移到把手。
        try h.frameWith(.{ .activate = handle });
        try h.frame();
        try testing.expectEqual(handle, h.input.focused);
        try h.press(.down);
        try testing.expectEqualSlices(u8, "bacd", &d.order());
        try testing.expectApproxEqAbs(if (reduced) finish else start, (try h.get(second)).box.y, 1);
        const layout_hash = g.core.last_tree_hash;
        try h.advance(0.04);
        try testing.expectEqual(layout_hash, g.core.last_tree_hash);
        const moving = try h.get(second);
        if (!reduced) try testing.expect(moving.box.y > start and moving.box.y < finish);
        const sibling = try h.get(first);
        var hit_order = h.arranged.?.hitOrder();
        while (hit_order.next()) |i| {
            try testing.expect(i != sibling.index);
            if (i == moving.index) break;
        } else return error.TestExpectedEqual;
        try h.advance(0.09);
        try testing.expectApproxEqAbs(finish, (try h.get(second)).box.y, 1);
        try h.press(.escape);
        try h.frame();
        try testing.expectEqualSlices(u8, "abcd", &d.order());
        try testing.expectEqualStrings("已取消，a 回到第 1 位", (try h.get(.{ .component = "sortable", .part = "announce" })).node.props.a11y.label.?);
    }
}

test "拖动排序：横排不等宽的行在两倍缩放下跟随指针，放下后滑回" {
    const D = struct {
        items: [3]Task = .{ .{ .id = "a" }, .{ .id = "b" }, .{ .id = "c" } },
        fn build(g: *Gui, d: *@This()) void {
            var list = g.sortable(Task, Tasks, "列", &d.items, .{ .orientation = .horizontal });
            defer list.end();
            while (list.next()) |row| {
                defer row.end();
                row.li.patchRoot(&.{ .raw = .{ .width_px = if (row.item.id[0] == 'a') 60 else 110 } });
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 720, .height = 200, .metrics = .{ .scale = 2 } });
    try h.frame();
    try h.frame();
    const qa: ui.Query = .{ .component = "sortable", .part = "item" };
    const qb: ui.Query = .{ .component = "sortable", .part = "item", .nth = 1 };
    const a = (try h.get(qa)).box;
    const b = (try h.get(qb)).box;
    const delta = b.x + b.w / 2 - (a.x + a.w / 2) + 6;
    try h.pressAt(.{ .component = "drag_handle", .part = "root" });
    h.pointer.x += delta;
    try h.frame();
    try testing.expectEqualStrings("a", d.items[1].id);
    try testing.expectApproxEqAbs(a.x + delta, (try h.get(qb)).box.x, 1);
    try h.release();
    const released = (try h.get(qb)).box.x;
    try h.advance(0.14);
    const settled = (try h.get(qb)).box.x;
    try testing.expectApproxEqAbs(b.x + b.w - a.w, settled, 1);
    try testing.expect(@abs(released - settled) > 1);
}

test "拖动排序：边缘自动滚动，指针静止时继续换位；Esc 还原数据并停止滚动" {
    const D = struct {
        items: [20]Task = undefined,
        fn build(g: *Gui, d: *@This()) void {
            const scroller = g.scrollArea(.{ .axis = .y, .raw = .{ .height_px = 150, .width_px = 300 } });
            defer scroller.end();
            var list = g.sortable(Task, Tasks, "长列表", &d.items, .{});
            list.end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    const letters = "abcdefghijklmnopqrst";
    for (&d.items, 0..) |*item, i| item.* = .{ .id = letters[i..][0..1] };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 250 });
    try h.frame();
    try h.frame();
    const scroller = try h.get(.{ .component = "scroll_area", .part = "root" });
    const scroll_id = scroller.id();
    const edge = scroller.box.y + scroller.box.h - 2;
    try h.pressAt(.{ .component = "drag_handle", .part = "root" });
    h.pointer.y = edge;
    try h.run(0.35);
    try testing.expect(g.core.scrollOffset(scroll_id)[1] > 160);
    try testing.expect(d.items[6].id[0] != letters[6]);
    try h.press(.escape);
    const stopped = g.core.scrollOffset(scroll_id)[1];
    try h.run(0.1);
    try testing.expectEqual(stopped, g.core.scrollOffset(scroll_id)[1]);
    for (d.items, letters) |item, ch| try testing.expectEqual(ch, item.id[0]);
    try h.release();
}
