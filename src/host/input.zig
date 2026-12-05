//! 桌面宿主的输入映射：平台的按键 → 快捷键、光标的种类、输入法的组字、一次轮询里的事件按批交付（同一批按上一帧的命中测试）。
const std = @import("std");
const platform = @import("platform");
const ui = @import("ui");

/// 快捷键的键：字母、数字换成大写 ASCII（按物理位置，和键盘布局无关），空格是 ' '（Ctrl+空格：代码编辑器的补全），
/// 主键盘的符号键是美式布局不按 Shift 时的字符（Ctrl+/ 注释、Ctrl+- 折叠、Ctrl+Shift+[ ……）
pub fn hotkeyChar(k: platform.Key) ?u8 {
    switch (k) {
        .space => return ' ',
        .slash => return '/',
        .backslash => return '\\',
        .minus => return '-',
        .equal => return '=',
        .comma => return ',',
        .period => return '.',
        .semicolon => return ';',
        .quote => return '\'',
        .backquote => return '`',
        .bracket_left => return '[',
        .bracket_right => return ']',
        else => {},
    }
    const i = @backingInt(k);
    if (i >= @backingInt(platform.Key.a) and i <= @backingInt(platform.Key.z)) return 'A' + @as(u8, i - @backingInt(platform.Key.a));
    if (i >= @backingInt(platform.Key.digit0) and i <= @backingInt(platform.Key.digit9)) return '0' + @as(u8, i - @backingInt(platform.Key.digit0));
    return null;
}

/// 不带修饰也算快捷键的键：F1～F24、Delete、Insert（编辑器命令的 F5、删除）
pub fn namedHotkey(k: platform.Key) ?u8 {
    const i = @backingInt(k);
    if (i >= @backingInt(platform.Key.f1) and i <= @backingInt(platform.Key.f24)) return 0x80 + @as(u8, i - @backingInt(platform.Key.f1));
    return switch (k) {
        .delete => ui.Hotkey.delete,
        .insert => ui.Hotkey.insert,
        else => null,
    };
}

pub fn cursorOf(c: ui.Cursor) platform.Cursor {
    return switch (c) {
        .pointer => .pointer,
        .text => .text,
        .not_allowed => .not_allowed,
        .grab => .grab,
        .grabbing => .grabbing,
        .resize_x => .resize_horizontal,
        .resize_y => .resize_vertical,
        .resize_nwse => .resize_nwse,
        .resize_nesw => .resize_nesw,
        .copy => .copy,
        .busy => .progress,
        .crosshair => .crosshair,
        .help => .help,
        .move => .move,
        .unset, .default => .arrow,
    };
}

/// 输入法确定的文字与普通键入共用编辑通道；选词期间的按键留给输入法。正在组的字记着，每帧交给 Keys.preedit（焦点所在的文字画在光标处）。
pub const ImeInput = struct {
    active: bool = false,
    preedit: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *ImeInput, gpa: std.mem.Allocator) void {
        s.preedit.deinit(gpa);
    }

    pub fn consume(s: *ImeInput, e: platform.Event, typed_bytes: *std.ArrayList(u8), gpa: std.mem.Allocator) !bool {
        switch (e) {
            .ime => |ime| {
                switch (ime) {
                    .start => s.active = true,
                    .preedit => |p| {
                        s.active = true;
                        s.preedit.clearRetainingCapacity();
                        try s.preedit.appendSlice(gpa, p.text);
                    },
                    .commit => |committed| {
                        s.preedit.clearRetainingCapacity();
                        try typed_bytes.appendSlice(gpa, committed);
                    },
                    .end => {
                        s.active = false;
                        s.preedit.clearRetainingCapacity();
                    },
                }
                return true;
            },
            .key => |k| return !k.key.isModifier() and (s.active or k.vk == 0xE5), // VK_PROCESSKEY
            .focused => |focused| if (!focused) {
                s.active = false;
                s.preedit.clearRetainingCapacity();
            },
            else => {},
        }
        return false;
    }
};

test "桌面宿主：组字的回车不提交控件，确定文字只交一次，取消和失焦清掉组字状态" {
    const gpa = std.testing.allocator;
    var typed_bytes: std.ArrayList(u8) = .empty;
    defer typed_bytes.deinit(gpa);
    var ime: ImeInput = .{};
    defer ime.deinit(gpa);
    const enter: platform.Event = .{ .key = .{ .key = .enter, .pressed = true, .repeat = false, .modifiers = .{} } };
    _ = try ime.consume(.{ .ime = .start }, &typed_bytes, gpa);
    _ = try ime.consume(.{ .ime = .{ .preedit = .{ .text = "zhong", .cursor = 5 } } }, &typed_bytes, gpa);
    try std.testing.expectEqualStrings("zhong", ime.preedit.items);
    try std.testing.expect(try ime.consume(enter, &typed_bytes, gpa));
    try std.testing.expectEqual(0, typed_bytes.items.len);
    _ = try ime.consume(.{ .ime = .{ .commit = "中" } }, &typed_bytes, gpa);
    try std.testing.expectEqual(0, ime.preedit.items.len);
    _ = try ime.consume(.{ .ime = .end }, &typed_bytes, gpa);
    try std.testing.expect(!(try ime.consume(enter, &typed_bytes, gpa)));
    _ = try ime.consume(.{ .ime = .start }, &typed_bytes, gpa);
    _ = try ime.consume(.{ .ime = .end }, &typed_bytes, gpa);
    try std.testing.expectEqualStrings("中", typed_bytes.items);
    _ = try ime.consume(.{ .ime = .start }, &typed_bytes, gpa);
    _ = try ime.consume(.{ .focused = false }, &typed_bytes, gpa);
    try std.testing.expect(!ime.active);
}

/// 普通连续输入一起交付；光标操作必须在前面的文字之后处理。改变焦点、使用上一帧几何或单独使用剪贴板的操作各占一批。
pub fn takeInputBatch(remaining: *[]const platform.Event) []const platform.Event {
    const all = remaining.*;
    var text_seen = false;
    var edit_seen = false;
    for (all, 0..) |event, i| {
        const Order = enum { other, text, edit, separate };
        const order: Order = switch (event) {
            .text => .text,
            .ime => |ime| if (ime == .commit) .text else .other,
            .pointer_button => |b| if (b.button == .left) .separate else .other,
            .accessibility_action => .separate,
            .key => |k| if (!k.pressed) .other else switch (k.key) {
                .tab, .enter, .escape, .f2, .home, .end, .arrow_up, .arrow_down => .separate,
                .v, .z, .y => if (k.modifiers.ctrl) .separate else .other,
                .a, .c, .x => if (k.modifiers.ctrl) .edit else .other,
                .arrow_left, .arrow_right, .delete, .backspace => .edit,
                else => .other,
            },
            else => .other,
        };
        if ((order == .separate and edit_seen) or ((order == .separate or order == .edit) and text_seen)) {
            remaining.* = all[i..];
            return all[0..i];
        }
        if (order == .separate) {
            remaining.* = all[i + 1 ..];
            return all[0 .. i + 1];
        }
        edit_seen = edit_seen or order == .edit;
        text_seen = text_seen or order == .text;
    }
    remaining.* = &.{};
    return all;
}

test "一次轮询里的快速按下、松开与后续移动分别在原坐标交付" {
    var pending: []const platform.Event = &.{
        .{ .pointer_moved = .{ 2, 4 } },
        .{ .pointer_button = .{ .button = .left, .pressed = true, .x = 2, .y = 4 } },
        .{ .pointer_button = .{ .button = .left, .pressed = false, .x = 3, .y = 5 } },
        .{ .pointer_moved = .{ 7, 8 } },
    };
    const down = takeInputBatch(&pending);
    try std.testing.expectEqual(2, down.len);
    try std.testing.expect(down[1].pointer_button.pressed);
    const up = takeInputBatch(&pending);
    try std.testing.expectEqual(1, up.len);
    try std.testing.expect(!up[0].pointer_button.pressed);
    try std.testing.expectEqual(3, up[0].pointer_button.x);
    try std.testing.expectEqual(7, takeInputBatch(&pending)[0].pointer_moved[0]);
    try std.testing.expectEqual(0, pending.len);
}

test "同批文字、删除、撤销与再次输入按原顺序送到编辑器" {
    var pending: []const platform.Event = &.{
        .{ .text = "A" },
        .{ .text = "中" },
        .{ .key = .{ .key = .backspace, .pressed = true, .repeat = false, .modifiers = .{} } },
        .{ .key = .{ .key = .z, .pressed = true, .repeat = false, .modifiers = .{ .ctrl = true } } },
        .{ .text = "B" },
    };
    try std.testing.expectEqual(2, takeInputBatch(&pending).len);
    try std.testing.expectEqual(platform.Key.backspace, takeInputBatch(&pending)[0].key.key);
    try std.testing.expectEqual(platform.Key.z, takeInputBatch(&pending)[0].key.key);
    try std.testing.expectEqualStrings("B", takeInputBatch(&pending)[0].text);
}
