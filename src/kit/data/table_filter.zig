//! 列筛选。选项的值按文字保存，名称只用于显示；同列多个值取并集，不同列取交集。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const table = @import("data_table.zig");

pub const Option = struct { value: []const u8, label: ?[]const u8 = null };
pub const Mode = union(enum) { values, options: []const Option, text };

pub fn State(comptime Row: type) type {
    const F = std.meta.FieldEnum(Row);
    const Set = @import("tree.zig").KeySet;
    return struct {
        const Self = @This();
        columns: std.enums.EnumArray(F, Set) = .initFill(.{}),

        pub fn deinit(s: *Self, gpa: std.mem.Allocator) void {
            for (&s.columns.values) |*set_| set_.deinit(gpa);
            s.* = .{};
        }
        pub fn get(s: *const Self, column: F) []const []const u8 {
            return s.columns.getPtrConst(column).keys();
        }
        /// 复制调用方的值。调用方可以复用自己的缓冲，包括传入上一次 get 的切片。
        pub fn set(s: *Self, gpa: std.mem.Allocator, column: F, values: []const []const u8) !void {
            var next: Set = .{};
            errdefer next.deinit(gpa);
            for (values) |value| try next.tryPut(gpa, value);
            const current = s.columns.getPtr(column);
            current.deinit(gpa);
            current.* = next;
        }
        pub fn clear(s: *Self, gpa: std.mem.Allocator, column: F) void {
            s.columns.getPtr(column).clear(gpa);
        }
        fn toggle(s: *Self, gpa: std.mem.Allocator, column: F, value: []const u8) void {
            const selected = s.columns.getPtr(column);
            if (selected.has(value)) selected.remove(gpa, value) else selected.tryPut(gpa, value) catch @panic("OOM");
        }
    };
}

pub fn valueText(g: *kit.Gui, value: anytype) []const u8 {
    const T = @TypeOf(value);
    if (T == []const u8 or T == []u8) return value;
    return switch (@typeInfo(T)) {
        .optional => if (value) |v| valueText(g, v) else "",
        .bool => if (value) "true" else "false",
        .int, .float => g.fmt("{d}", .{value}),
        .@"enum" => @tagName(value),
        // 不认识的类型（结构、切片……）不参与筛选
        else => "",
    };
}

pub fn Query(comptime Row: type) type {
    const F = std.meta.FieldEnum(Row);
    return struct {
        const Self = @This();
        state: ?*const State(Row) = null,
        active: std.EnumSet(F) = .{},
        keywords: std.EnumSet(F) = .{},
        signature: u64 = 0,
        match: ?*const fn (*const Row, F, []const []const u8) ?bool = null,

        pub fn init(columns: table.Columns(Row), state: ?*const State(Row), match: @FieldType(Self, "match")) Self {
            var q: Self = .{ .state = state, .match = match };
            const filters = state orelse return q;
            var h = std.hash.Wyhash.init(0xF17E2);
            inline for (@typeInfo(F).@"enum".field_names) |name| {
                const f = @field(F, name);
                if (@field(columns, name)) |col| if (col.filter) |mode| {
                    const values = filters.get(f);
                    if (values.len != 0) {
                        q.active.insert(f);
                        if (mode == .text) q.keywords.insert(f);
                        h.update(name);
                        h.update(std.mem.asBytes(&@backingInt(std.meta.activeTag(mode))));
                        for (values) |value| {
                            h.update(std.mem.asBytes(&value.len));
                            h.update(value);
                        }
                    }
                };
            }
            if (q.active.count() != 0) q.signature = h.final();
            return q;
        }
        pub fn accepts(q: Self, g: *kit.Gui, row: *const Row) bool {
            var it = q.active.iterator();
            while (it.next()) |f| {
                const values = q.state.?.get(f);
                if (q.match) |match| if (match(row, f, values)) |keep| {
                    if (!keep) return false;
                    continue;
                };
                const text = switch (f) {
                    inline else => |tag| valueText(g, @field(row, @tagName(tag))),
                };
                if (q.keywords.contains(f)) {
                    if (!matches(g, text, values[0])) return false;
                } else if (!q.state.?.columns.getPtrConst(f).has(text)) return false;
            }
            return true;
        }
    };
}

fn matches(g: *kit.Gui, text: []const u8, query: []const u8) bool {
    const collator: ui.Collator = .{};
    return collator.contains(g.core.arena(), text, query) catch (std.ascii.findIgnoreCase(text, query) != null);
}

const Panel = struct {
    open: bool = false,
    search: std.ArrayList(u8) = .empty,
    applied: ?u64 = null,
    reset_search: bool = false,
    due: ?f64 = null,
    fn applyKeyword(s: *Panel, g: *kit.Gui, state: anytype, column: anytype) void {
        state.set(g.gpa(), column, if (s.search.items.len == 0) &.{} else &.{s.search.items}) catch @panic("OOM");
        s.applied = std.hash.Wyhash.hash(0, s.search.items);
        s.due = null;
    }
    pub fn deinit(s: *Panel, gpa: std.mem.Allocator) void {
        s.search.deinit(gpa);
    }
};

const Inferred = struct {
    arena: std.heap.ArenaAllocator,
    options: []const Option = &.{},
    source: ?usize = null,
    length: usize = 0,
    version: ?u64 = null,
    hash: u64 = 0,
    pub fn deinit(s: *Inferred, _: std.mem.Allocator) void {
        s.arena.deinit();
    }
};

fn inferred(g: *kit.Gui, comptime Row: type, comptime f: std.meta.FieldEnum(Row), rows: []const Row, version: ?u64) []const Option {
    const cache = g.state(Inferred, g.core.scopeId(0xC401CE), .{ .arena = .init(g.gpa()) });
    var h = std.hash.Wyhash.init(0);
    if (version == null) for (rows) |*row| table.hashValue(&h, @field(row, @tagName(f)));
    const hash = h.final();
    if (cache.source == @intFromPtr(rows.ptr) and cache.length == rows.len and cache.version == version and cache.hash == hash) return cache.options;
    _ = cache.arena.reset(.retain_capacity);
    const owned = cache.arena.allocator();
    const arena = g.core.arena();
    var unique: std.StringHashMapUnmanaged(void) = .empty;
    const T = @FieldType(Row, @tagName(f));
    const Scalar = if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
    const numeric = switch (@typeInfo(Scalar)) {
        .int, .float => true,
        else => false,
    };
    const Entry = struct { option: Option, original: T, order: []const u8 };
    var entries: std.ArrayList(Entry) = .empty;
    const collator: ui.Collator = .{};
    for (rows) |*row| {
        const original = @field(row, @tagName(f));
        const value = valueText(g, original);
        if (value.len == 0) continue;
        const found = unique.getOrPut(arena, value) catch @panic("OOM");
        if (!found.found_existing) entries.append(arena, .{ .option = .{ .value = value }, .original = original, .order = if (numeric) "" else collator.sortKey(arena, value) catch value }) catch @panic("OOM");
    }
    std.mem.sort(Entry, entries.items, {}, struct {
        fn less(_: void, a: Entry, b: Entry) bool {
            if (numeric) return table.compare(a.original, b.original) == .lt;
            return std.mem.order(u8, a.order, b.order) == .lt;
        }
    }.less);
    const result = owned.alloc(Option, entries.items.len) catch @panic("OOM");
    for (result, entries.items) |*o, entry| o.* = .{ .value = owned.dupe(u8, entry.option.value) catch @panic("OOM") };
    cache.options = result;
    cache.source = @intFromPtr(rows.ptr);
    cache.length = rows.len;
    cache.version = version;
    cache.hash = hash;
    return result;
}

pub fn button(g: *kit.Gui, owner: anytype, comptime Row: type, comptime f: std.meta.FieldEnum(Row), rows: []const Row, col: table.Column, state: *State(Row), version: ?u64) void {
    const mode = col.filter.?;
    const s = g.state(Panel, g.core.scopeId(0xF17E2), .{});
    if (s.reset_search) {
        s.search.clearRetainingCapacity();
        s.reset_search = false;
    }
    if (mode == .text) {
        const values = state.get(f);
        const applied = if (values.len != 0) values[0] else "";
        const hash = std.hash.Wyhash.hash(0, applied);
        if (s.applied != hash) {
            s.search.clearRetainingCapacity();
            s.search.appendSlice(g.gpa(), applied) catch @panic("OOM");
            s.applied = hash;
            s.due = null;
        } else if (s.due) |deadline| {
            if (g.input().time >= deadline) s.applyKeyword(g, state, f) else g.core.wakeAt(deadline);
        }
    }
    const name = g.tf(.table_filter_column, &.{col.title});
    const active = state.get(f).len > 0;
    const trig = g.key(1).iconButton(if (active) g.tf(.table_filter_active, &.{col.title}) else name, &kit.lucide.funnel, owner.sub(.filter_trigger, .{ .size = .xs, .variant = .ghost, .tone = if (active) .accent else .neutral, .layout = .{ .shrink = .off }, .raw = .{ .margin_px = .{ -3, 0, -3, 0 } } }));
    const pop = g.popover(trig, &s.open, owner.sub(.filter_panel, .{ .placement = .bottom_end, .label = name })) orelse return;
    defer pop.end();
    const panel = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm }, .raw = .{ .min_width_px = 192 } });
    defer panel.end();
    if (mode == .text) {
        const input = g.searchField(&s.search, owner.sub(.filter_search, .{ .size = .sm }));
        if (input.committed) {
            s.applyKeyword(g, state, f);
        } else if (input.changed) {
            s.due = g.input().time + 0.3;
            g.core.wakeAt(s.due.?);
        }
    } else {
        const opts = if (mode == .options) mode.options else inferred(g, Row, f, rows, version);
        if (opts.len > 8) _ = g.searchField(&s.search, owner.sub(.filter_search, .{ .size = .sm }));
        const scroll = g.scrollArea(owner.sub(.filter_options, .{ .layout = .{ .gap = .xs }, .raw = .{ .max_height_px = 256 }, .a11y = .{ .role = .group, .label = col.title } }));
        defer scroll.end();
        for (opts) |opt| {
            const label = opt.label orelse opt.value;
            if (opts.len > 8 and s.search.items.len != 0 and !matches(g, label, s.search.items)) continue;
            var checked = state.columns.getPtrConst(f).has(opt.value);
            if (g.key(opt.value).checkbox(label, &checked, owner.sub(.filter_option, .{})).changed) state.toggle(g.gpa(), f, opt.value);
        }
    }
    if (g.button(g.t(.table_filter_clear), owner.sub(.filter_clear, .{ .size = .sm, .variant = .ghost, .tone = .neutral, .disabled = state.get(f).len == 0, .layout = .{ .align_self = .end } })).clicked) {
        state.clear(g.gpa(), f);
        // 输入节点在本帧排版时还会读取草稿。
        s.reset_search = true;
        s.due = null;
        s.applied = null;
    }
}
