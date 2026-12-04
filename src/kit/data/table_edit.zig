//! 数据表的单元格编辑会话。草稿由组件持有，提交事件借用帧内存，由应用校验并写回。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const table = @import("data_table.zig");
const field = @import("../input/text_field.zig");

pub fn Change(comptime Row: type, comptime key_field: std.meta.FieldEnum(Row)) type {
    const fields = @typeInfo(Row).@"struct";
    const Field = std.meta.FieldEnum(Row);
    return struct {
        row_key: @FieldType(Row, @tagName(key_field)),
        value: @Union(.auto, Field, fields.field_names, fields.field_types, &@splat(.{})),

        pub fn column(change: @This()) Field {
            return std.meta.activeTag(change.value);
        }
    };
}

pub fn Result(comptime Row: type, comptime key_field: std.meta.FieldEnum(Row)) type {
    return struct { response: ui.Response, change: ?Change(Row, key_field) };
}

const Target = struct { key: u64, column: usize, frame: u64 };
const Session = struct {
    editing: u64 = 0,
    last_focus: ?u64 = null,
    pending_focus: ?Target = null,
    draft: std.ArrayList(u8) = .empty,
    original: std.ArrayList(u8) = .empty,
    focus_editor: bool = false,
    select_text: bool = false,
    was_focused: bool = false,
    invalid: bool = false,

    pub fn deinit(s: *Session, allocator: std.mem.Allocator) void {
        s.draft.deinit(allocator);
        s.original.deinit(allocator);
    }
    fn stop(s: *Session) void {
        s.editing = 0;
        s.invalid = false;
        s.was_focused = false;
        s.focus_editor = false;
        s.select_text = false;
    }
};

fn hashKey(key: anytype) u64 {
    const bytes = if (@TypeOf(key) == []const u8 or @TypeOf(key) == []u8) key else std.mem.asBytes(&key);
    return std.hash.Wyhash.hash(0, bytes);
}

fn parse(comptime T: type, g: *kit.Gui, text: []const u8) !T {
    if (T == []const u8 or T == []u8) return try g.core.arena().dupe(u8, text);
    const trimmed = std.mem.trim(u8, text, " \r\n\t");
    return switch (@typeInfo(T)) {
        .optional => |o| if (trimmed.len == 0) null else try parse(o.child, g, text),
        .int => try std.fmt.parseInt(T, trimmed, 10),
        .float => blk: {
            const value = try std.fmt.parseFloat(T, trimmed);
            if (!std.math.isFinite(value)) return error.InvalidNumber;
            break :blk value;
        },
        .bool => if (std.ascii.eqlIgnoreCase(trimmed, "true") or std.mem.eql(u8, trimmed, "是")) true else if (std.ascii.eqlIgnoreCase(trimmed, "false") or std.mem.eql(u8, trimmed, "否")) false else error.InvalidBoolean,
        .@"enum" => std.meta.stringToEnum(T, trimmed) orelse error.InvalidEnum,
        else => @compileError("数据表编辑不支持 " ++ @typeName(T)),
    };
}

pub fn Driver(comptime Row: type, comptime key_field: std.meta.FieldEnum(Row)) type {
    const F = std.meta.FieldEnum(Row);
    const Key = @FieldType(Row, @tagName(key_field));
    return struct {
        const Self = @This();
        change: ?Change(Row, key_field) = null,
        state: *Session = undefined,
        body: u64 = 0,
        rows: []const Row = &.{},
        order: ?[]const u32 = null,
        columns: table.Columns(Row) = .{},
        row_height: f32 = 0,
        viewport: f32 = 0,
        /// 变高行（有折行的列）时表体的行高索引：键盘移到看不见的行时按它滚（否则按 row_height 算）
        measured: ?*@import("virtual_list.zig").MeasuredState = null,
        seen_editor: bool = false,

        pub fn keyOf(r: *const Row) Key {
            return @field(r, @tagName(key_field));
        }

        pub fn bind(d: *Self, g: *kit.Gui, id: u64, rows: []const Row, cols: table.Columns(Row)) void {
            d.state = g.state(Session, id, .{});
            d.rows = rows;
            d.columns = cols;
            if (d.state.pending_focus) |pending| if (g.core.frame_index -| pending.frame > 2) {
                d.state.pending_focus = null;
            };
        }

        pub fn empty(d: *Self) void {
            d.state.stop();
            d.state.pending_focus = null;
        }

        pub fn finish(d: *Self, g: *kit.Gui, body_index: u32) void {
            if (!d.seen_editor and d.state.editing != 0) d.state.stop();
            d.state.last_focus = kit.toolbar.rovingStops(&g.core, body_index, d.state.last_focus);
        }

        fn shownColumn(d: *Self, index: usize) bool {
            return switch (@as(F, @fromBackingInt(@intCast(index)))) {
                inline else => |f| @field(d.columns, @tagName(f)) != null,
            };
        }

        fn move(d: *Self, g: *kit.Gui, row_index: usize, column: F, dx: i2, dy: i2, wrap: bool) bool {
            var i: isize = @intCast(row_index);
            var j: isize = @intCast(@backingInt(column));
            const n: isize = @typeInfo(F).@"enum".field_names.len;
            i += dy;
            if (dx != 0) while (true) {
                j += dx;
                if (j < 0 or j >= n) {
                    if (!wrap) return false;
                    i += dx;
                    j = if (dx > 0) 0 else n - 1;
                }
                if (d.shownColumn(@intCast(j))) break;
            };
            const count = if (d.order) |indices| indices.len else d.rows.len;
            if (i < 0 or i >= count) return false;
            const at: usize = @intCast(i);
            const raw = if (d.order) |order| order[at] else at;
            d.state.pending_focus = .{ .key = hashKey(keyOf(&d.rows[raw])), .column = @intCast(j), .frame = g.core.frame_index };
            if (d.measured) |ms| {
                _ = ms.scrollToKey(ms.sizes.keyAt(at), .nearest);
                g.core.wakeAt(g.input().time);
                return true;
            }
            const scale = g.core.media.scale;
            const offset = g.core.scrollOffset(d.body)[1] / scale;
            const top = @as(f32, @floatFromInt(at)) * d.row_height;
            if (top < offset) g.core.scrollTo(d.body, 1, top * scale) else if (top + d.row_height > offset + d.viewport) g.core.scrollTo(d.body, 1, (top + d.row_height - d.viewport) * scale);
            g.core.wakeAt(g.input().time);
            return true;
        }

        pub fn cell(d: *Self, g: *kit.Gui, row_el: anytype, row: *const Row, index: usize, comptime f: F, col: table.Column, shown: []const u8, size: ui.KitDiv) void {
            const s = d.state;
            var div = size;
            div.input = .{ .focusable = .on, .cursor = if (col.editable) .text else .default };
            div.look.ring_place = .inset;
            div.states.focus.ring = .accent;
            const el = row_el.childWith(.cell, shown, &div);
            defer el.close();
            const id = el.id();
            const in = g.input();
            if (s.pending_focus) |dest| if (dest.column == @backingInt(f) and dest.key == hashKey(keyOf(row))) {
                g.core.requestFocus(id);
                s.pending_focus = null;
                s.last_focus = id;
            };
            if (s.editing != id) {
                const focused = in.focused == id;
                if (focused) s.last_focus = id;
                if (focused and (in.arrow[0] != 0 or in.arrow[1] != 0)) _ = d.move(g, index, f, in.arrow[0], in.arrow[1], false);
                const typed = focused and in.typed.len > 0 and !in.ctrl;
                if (s.editing == 0 and col.editable and ((in.clicked == id and (in.click_count >= 2 or (in.click_count == 0 and !in.press_keyboard))) or (focused and (in.enter or in.rename)) or typed)) {
                    const before = if (@typeInfo(@FieldType(Row, @tagName(f))) == .optional and @field(row, @tagName(f)) == null) "" else table.cellText(g, @field(row, @tagName(f)));
                    s.original.clearRetainingCapacity();
                    s.original.appendSlice(g.gpa(), before) catch @panic("OOM");
                    s.draft.clearRetainingCapacity();
                    s.draft.appendSlice(g.gpa(), if (typed) in.typed else before) catch @panic("OOM");
                    s.editing = id;
                    s.focus_editor = true;
                    s.select_text = !typed;
                    d.seen_editor = true;
                    g.core.wakeAt(in.time);
                } else return;
            }
            if (!col.editable) {
                s.stop();
                return;
            }
            d.seen_editor = true;
            el.patchRoot(&.{ .input = .{ .focusable = .off }, .layout = .{ .padding = .{ .all = .none } } });
            const r = g.textField(col.title, &s.draft, .{
                .size = .sm,
                .invalid = s.invalid,
                .layout = .{ .width = .fill, .height = .fill, .min_height = .none },
                .a11y = .{ .description = if (s.invalid) g.t(.table_invalid_value) else null },
            });
            const focused = field.hasFocus(g, r);
            const escape = g.core.takeEscape(id);
            if (s.focus_editor) {
                field.focusForEditing(g, r, s.select_text);
                s.focus_editor = false;
                return;
            }
            if (r.changed) s.invalid = false;
            if (s.invalid) {
                const live = g.flex(.{ .layout = .{ .position = .absolute, .overflow = .clip }, .raw = .{ .width_px = 0, .height_px = 0 }, .a11y = .{ .role = .alert, .live = .assertive, .label = g.t(.table_invalid_value) } });
                live.end();
            }
            const blurred = s.was_focused and !focused;
            s.was_focused = focused;
            if (escape) {
                s.stop();
                s.pending_focus = .{ .key = hashKey(keyOf(row)), .column = @backingInt(f), .frame = g.core.frame_index };
                g.core.wakeAt(in.time);
                return;
            }
            if (!(focused and in.enter) and !blurred) return;
            const value = parse(@FieldType(Row, @tagName(f)), g, s.draft.items) catch {
                s.invalid = true;
                g.core.wakeAt(in.time);
                if (in.tab_delta != 0) g.core.focusFirstIn(r.id);
                return;
            };
            const original = @field(row, @tagName(f));
            const same = table.compare(value, original) == .eq;
            if (!same and !std.mem.eql(u8, s.draft.items, s.original.items)) {
                const key = keyOf(row);
                d.change = .{
                    .row_key = if (Key == []const u8 or Key == []u8) g.core.arena().dupe(u8, key) catch @panic("OOM") else key,
                    .value = @unionInit(@FieldType(Change(Row, key_field), "value"), @tagName(f), value),
                };
            }
            s.stop();
            if (in.tab_delta != 0) {
                _ = d.move(g, index, f, in.tab_delta, 0, true);
            } else if (!blurred) {
                s.pending_focus = .{ .key = hashKey(keyOf(row)), .column = @backingInt(f), .frame = g.core.frame_index };
                g.core.wakeAt(in.time);
            }
        }
    };
}
