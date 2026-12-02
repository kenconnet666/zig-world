//! 单行文字的编辑：光标和选区（字节偏移，落在 UTF-8 码点的边界上）、编辑键、输入的文字和粘贴。纯逻辑，输入框组件用它改调用方的缓冲区。
//!
//! 键位同浏览器的 input：←→ 按字符（Ctrl 按词）移动，Shift 扩展选区；有选区时 ←→ 收到选区的一头；Home / End 到行首行尾；
//! 退格 / Delete 删掉选区或前后一个字符（Ctrl 按词）；Ctrl+A 全选；Ctrl+C / X 复制 / 剪切选区（交给宿主放进剪贴板）；
//! Ctrl+V 和输入的文字替换选区。“词”的边界：字母数字下划线连成一段，其他字符（中文、标点、空格）各自是边界（自己定的，比按字典分词简单）。
//!
//! 撤销 / 重做是 History（组件在改之前记下原样，连着打字合并成一步）；双击选词用 wordAt。
//! 未做（记下）：输入法组合中的预编辑文字（现在只收组合结束后的文字）。
//! 多行（Options.multiline）：换行保留、newline 键插入；按行移动（↑↓、本行的 Home / End）要知道折行，由组件按上一帧的字符位置做（Core.textIndexVertical / textLineBounds）。
const std = @import("std");

/// up / down 这里不处理（多行文本框按上一帧的字符位置自己移，见 `Core.textIndexVertical`）；newline 插入换行（多行时的 Enter）
/// undo / redo 这里不处理（组件拿自己的 History 做）
pub const Key = enum { left, right, up, down, home, end, backspace, delete, select_all, copy, cut, paste, newline, undo, redo };

/// 多行：输入、粘贴的换行保留（\r\n 换成 \n），newline 键插入换行；单行时去掉
pub const Options = struct { multiline: bool = false };

/// 一次编辑键：shift 扩展选区，word 按词（Ctrl）
pub const Press = struct { key: Key, shift: bool = false, word: bool = false };

/// 光标和选区的另一头（字节偏移）；两者相等时没有选区
pub const Edit = struct {
    caret: u32 = 0,
    anchor: u32 = 0,

    pub fn hasSelection(e: Edit) bool {
        return e.caret != e.anchor;
    }
    pub fn start(e: Edit) u32 {
        return @min(e.caret, e.anchor);
    }
    pub fn end(e: Edit) u32 {
        return @max(e.caret, e.anchor);
    }
    pub fn collapse(e: *Edit, at: u32) void {
        e.caret = at;
        e.anchor = at;
    }
    /// 文字被别处改短了：夹回范围里
    pub fn clamp(e: *Edit, len: usize) void {
        e.caret = @min(e.caret, @as(u32, @intCast(len)));
        e.anchor = @min(e.anchor, @as(u32, @intCast(len)));
    }
};

pub const Result = struct {
    /// 文字改了
    changed: bool = false,
    /// 光标或选区动了（输入框据此让光标重新亮起）
    moved: bool = false,
    /// 要放进剪贴板的文字（复制、剪切；在 scratch 里）
    copied: ?[]const u8 = null,
};

/// 前一个码点的起点
fn prevBoundary(s: []const u8, i: u32) u32 {
    if (i == 0) return 0;
    var j = i - 1;
    while (j > 0 and (s[j] & 0xC0) == 0x80) j -= 1;
    return j;
}

/// 后一个码点的起点
fn nextBoundary(s: []const u8, i: u32) u32 {
    if (i >= s.len) return @intCast(s.len);
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
    return @intCast(@min(s.len, i + n));
}

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// 按词往前：先跳过空白，再跳过一段字母数字（不是字母数字的字符单独算一步）
fn prevWord(s: []const u8, i: u32) u32 {
    var j = i;
    while (j > 0 and s[prevBoundary(s, j)] == ' ') j = prevBoundary(s, j);
    if (j == 0) return 0;
    const p = prevBoundary(s, j);
    if (!isWordByte(s[p])) return p;
    while (j > 0 and isWordByte(s[prevBoundary(s, j)])) j = prevBoundary(s, j);
    return j;
}

fn nextWord(s: []const u8, i: u32) u32 {
    var j = i;
    if (j < s.len and !isWordByte(s[j]) and s[j] != ' ') return nextBoundary(s, j);
    while (j < s.len and isWordByte(s[j])) j += 1;
    while (j < s.len and s[j] == ' ') j += 1;
    return j;
}

/// 删掉选区（有的话），光标留在原来选区的开头
fn deleteSelection(e: *Edit, buf: *std.ArrayList(u8)) bool {
    if (!e.hasSelection()) return false;
    const a = e.start();
    buf.replaceRangeAssumeCapacity(a, e.end() - a, &.{});
    e.collapse(a);
    return true;
}

/// 在光标处插入（先替换掉选区）；只收合法的 UTF-8、去掉控制字符（单行时连换行一起去掉，多行时保留 \n、去掉 \r）
fn insert(e: *Edit, gpa: std.mem.Allocator, buf: *std.ArrayList(u8), text: []const u8, multiline: bool) error{OutOfMemory}!bool {
    var clean: std.ArrayList(u8) = .empty;
    defer clean.deinit(gpa);
    var it = (std.unicode.Utf8View.init(text) catch return false).iterator();
    while (it.nextCodepointSlice()) |cp| {
        if (cp.len == 1 and (cp[0] < 0x20 or cp[0] == 0x7F) and !(multiline and cp[0] == '\n')) continue;
        try clean.appendSlice(gpa, cp);
    }
    const removed = deleteSelection(e, buf);
    if (clean.items.len == 0) return removed;
    try buf.insertSlice(gpa, e.caret, clean.items);
    e.collapse(e.caret + @as(u32, @intCast(clean.items.len)));
    return true;
}

/// 按顺序处理这一帧的编辑键、输入的文字和粘贴（粘贴在 paste 键时插入）
pub fn apply(e: *Edit, gpa: std.mem.Allocator, scratch: std.mem.Allocator, buf: *std.ArrayList(u8), presses: []const Press, typed: []const u8, paste: []const u8) error{OutOfMemory}!Result {
    return applyWith(e, gpa, scratch, buf, presses, typed, paste, .{});
}

pub fn applyWith(e: *Edit, gpa: std.mem.Allocator, scratch: std.mem.Allocator, buf: *std.ArrayList(u8), presses: []const Press, typed: []const u8, paste: []const u8, o: Options) error{OutOfMemory}!Result {
    var r: Result = .{};
    e.clamp(buf.items.len);
    for (presses) |p| {
        const s = buf.items;
        const before = e.*;
        switch (p.key) {
            .left, .right => {
                if (e.hasSelection() and !p.shift) {
                    e.collapse(if (p.key == .left) e.start() else e.end());
                } else {
                    const to = if (p.key == .left)
                        (if (p.word) prevWord(s, e.caret) else prevBoundary(s, e.caret))
                    else if (p.word) nextWord(s, e.caret) else nextBoundary(s, e.caret);
                    e.caret = to;
                    if (!p.shift) e.anchor = to;
                }
            },
            .home, .end => {
                e.caret = if (p.key == .home) 0 else @intCast(s.len);
                if (!p.shift) e.anchor = e.caret;
            },
            .backspace, .delete => {
                if (!deleteSelection(e, buf)) {
                    const a = if (p.key == .backspace) (if (p.word) prevWord(s, e.caret) else prevBoundary(s, e.caret)) else e.caret;
                    const b = if (p.key == .delete) (if (p.word) nextWord(s, e.caret) else nextBoundary(s, e.caret)) else e.caret;
                    if (b > a) {
                        buf.replaceRangeAssumeCapacity(a, b - a, &.{});
                        e.collapse(a);
                        r.changed = true;
                    }
                } else r.changed = true;
            },
            .select_all => {
                e.anchor = 0;
                e.caret = @intCast(s.len);
            },
            .copy, .cut => if (e.hasSelection()) {
                r.copied = try scratch.dupe(u8, s[e.start()..e.end()]);
                if (p.key == .cut and deleteSelection(e, buf)) r.changed = true;
            },
            .paste => if (try insert(e, gpa, buf, paste, o.multiline)) {
                r.changed = true;
            },
            .newline => if (o.multiline and try insert(e, gpa, buf, "\n", true)) {
                r.changed = true;
            },
            .up, .down, .undo, .redo => {},
        }
        if (before.caret != e.caret or before.anchor != e.anchor) r.moved = true;
    }
    if (typed.len > 0 and try insert(e, gpa, buf, typed, o.multiline)) {
        r.changed = true;
        r.moved = true;
    }
    return r;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

fn run(e: *Edit, buf: *std.ArrayList(u8), presses: []const Press, typed: []const u8) !Result {
    return apply(e, testing.allocator, testing.allocator, buf, presses, typed, "");
}

test "编辑：输入插在光标处，←→ 按码点移动（中文 3 字节），退格 / Delete 删一个码点" {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(testing.allocator);
    var e: Edit = .{};
    _ = try run(&e, &buf, &.{}, "ab中文");
    try testing.expectEqualStrings("ab中文", buf.items);
    try testing.expectEqual(@as(u32, 8), e.caret);
    _ = try run(&e, &buf, &.{.{ .key = .left }}, "");
    try testing.expectEqual(@as(u32, 5), e.caret);
    _ = try run(&e, &buf, &.{.{ .key = .backspace }}, "");
    try testing.expectEqualStrings("ab文", buf.items);
    _ = try run(&e, &buf, &.{ .{ .key = .home }, .{ .key = .delete } }, "X");
    try testing.expectEqualStrings("Xb文", buf.items);
    try testing.expectEqual(@as(u32, 1), e.caret);
}

test "编辑：Shift 扩展选区、输入替换选区；Ctrl 按词移动和删除；全选、剪切交出文字" {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(testing.allocator);
    var e: Edit = .{};
    _ = try run(&e, &buf, &.{}, "hello big world");
    _ = try run(&e, &buf, &.{.{ .key = .left, .word = true }}, "");
    try testing.expectEqual(@as(u32, 10), e.caret);
    _ = try run(&e, &buf, &.{ .{ .key = .left, .word = true, .shift = true } }, "");
    try testing.expectEqual(@as(u32, 6), e.caret);
    _ = try run(&e, &buf, &.{}, "small ");
    try testing.expectEqualStrings("hello small world", buf.items);
    _ = try run(&e, &buf, &.{.{ .key = .backspace, .word = true }}, "");
    try testing.expectEqualStrings("hello world", buf.items);
    const r = try apply(&e, testing.allocator, testing.allocator, &buf, &.{ .{ .key = .select_all }, .{ .key = .cut } }, "", "");
    defer testing.allocator.free(r.copied.?);
    try testing.expectEqualStrings("hello world", r.copied.?);
    try testing.expectEqualStrings("", buf.items);
}

test "编辑：粘贴去掉换行；有选区时 ← 收到开头" {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(testing.allocator);
    var e: Edit = .{};
    _ = try apply(&e, testing.allocator, testing.allocator, &buf, &.{.{ .key = .paste }}, "", "a\nb\tc");
    try testing.expectEqualStrings("abc", buf.items);
    _ = try run(&e, &buf, &.{ .{ .key = .left, .shift = true }, .{ .key = .left, .shift = true }, .{ .key = .left } }, "");
    try testing.expectEqual(@as(u32, 1), e.caret);
    try testing.expect(!e.hasSelection());
}

/// 双击选中的那一段（同浏览器）：字母数字连成的词、一串空格，其他字符（中文、标点）单独一个
/// （中文不分词，自己定的；同上面的“词”边界）。at 在末尾时取前一个字符所在的一段
pub fn wordAt(s: []const u8, at: u32) [2]u32 {
    if (s.len == 0) return .{ 0, 0 };
    const i: u32 = if (at >= s.len) prevBoundary(s, @intCast(s.len)) else at;
    const c = s[i];
    if (isWordByte(c) or c == ' ') {
        const space = c == ' ';
        var a = i;
        while (a > 0) {
            const p = prevBoundary(s, a);
            if ((space and s[p] != ' ') or (!space and !isWordByte(s[p]))) break;
            a = p;
        }
        var b = i;
        while (b < s.len and ((space and s[b] == ' ') or (!space and isWordByte(s[b])))) b += 1;
        return .{ a, b };
    }
    return .{ i, nextBoundary(s, i) };
}

/// 撤销 / 重做：组件在文字改之前把原样记下（`record`），Ctrl+Z / Ctrl+Y 时换回来。连着打字（1 秒内）合并成一步，
/// 最多记 100 步（同浏览器的输入框；程序设的值不记）
pub const History = struct {
    undo_stack: std.ArrayList(Snap) = .empty,
    redo_stack: std.ArrayList(Snap) = .empty,
    /// 上一次记下的是打字的时刻（合并用；-1 是上一步不是打字）和打完时光标的位置（光标挪过、替换选区就不再合并）
    last_typing: f64 = -1,
    typed_end: u32 = 0,

    pub const Snap = struct { text: []u8, edit: Edit };
    const max_steps = 100;

    pub fn deinit(h: *History, gpa: std.mem.Allocator) void {
        for (h.undo_stack.items) |s| gpa.free(s.text);
        for (h.redo_stack.items) |s| gpa.free(s.text);
        h.undo_stack.deinit(gpa);
        h.redo_stack.deinit(gpa);
    }

    /// 一次改动之前的样子（edit 是改之前的光标和选区，after_caret 是改完的光标，typing：这次是打字）；新的改动清掉重做。
    /// 接着上次打字的位置、没有选区、1 秒内的打字合并成一步
    pub fn record(h: *History, gpa: std.mem.Allocator, before: []const u8, edit: Edit, after_caret: u32, typing: bool, now: f64) error{OutOfMemory}!void {
        for (h.redo_stack.items) |s| gpa.free(s.text);
        h.redo_stack.clearRetainingCapacity();
        if (typing and h.last_typing >= 0 and now - h.last_typing < 1 and !edit.hasSelection() and edit.caret == h.typed_end) {
            h.last_typing = now;
            h.typed_end = after_caret;
            return;
        }
        h.last_typing = if (typing) now else -1;
        h.typed_end = after_caret;
        if (h.undo_stack.items.len >= max_steps) gpa.free(h.undo_stack.orderedRemove(0).text);
        try h.undo_stack.append(gpa, .{ .text = try gpa.dupe(u8, before), .edit = edit });
    }

    /// 换回上一步；返回换了没有
    pub fn undo(h: *History, gpa: std.mem.Allocator, buf: *std.ArrayList(u8), edit: *Edit) error{OutOfMemory}!bool {
        return swap(gpa, &h.undo_stack, &h.redo_stack, buf, edit, &h.last_typing);
    }

    pub fn redo(h: *History, gpa: std.mem.Allocator, buf: *std.ArrayList(u8), edit: *Edit) error{OutOfMemory}!bool {
        return swap(gpa, &h.redo_stack, &h.undo_stack, buf, edit, &h.last_typing);
    }

    fn swap(gpa: std.mem.Allocator, from: *std.ArrayList(Snap), to: *std.ArrayList(Snap), buf: *std.ArrayList(u8), edit: *Edit, last_typing: *f64) error{OutOfMemory}!bool {
        const s = from.pop() orelse return false;
        defer gpa.free(s.text);
        try to.append(gpa, .{ .text = try gpa.dupe(u8, buf.items), .edit = edit.* });
        buf.clearRetainingCapacity();
        try buf.appendSlice(gpa, s.text);
        edit.* = s.edit;
        edit.clamp(buf.items.len);
        last_typing.* = -1;
        return true;
    }
};

test "双击选词：字母数字连成一段、空格一串、中文和标点单个；撤销重做：连着打字合并，新改动清掉重做" {
    try testing.expectEqual([2]u32{ 6, 9 }, wordAt("hello big world", 7));
    try testing.expectEqual([2]u32{ 5, 6 }, wordAt("hello big", 5));
    try testing.expectEqual([2]u32{ 3, 6 }, wordAt("ab 中文", 3));
    try testing.expectEqual([2]u32{ 0, 2 }, wordAt("ab", 2));
    var h: History = .{};
    defer h.deinit(testing.allocator);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(testing.allocator);
    var e: Edit = .{};
    try h.record(testing.allocator, "", .{}, 1, true, 0);
    try buf.appendSlice(testing.allocator, "a");
    try h.record(testing.allocator, "a", .{ .caret = 1, .anchor = 1 }, 2, true, 0.5);
    try buf.appendSlice(testing.allocator, "b");
    try h.record(testing.allocator, "ab", .{ .caret = 2, .anchor = 2 }, 2, false, 0.6);
    buf.clearRetainingCapacity();
    // 两次打字合成一步：撤销两次回到空
    try testing.expect(try h.undo(testing.allocator, &buf, &e));
    try testing.expectEqualStrings("ab", buf.items);
    try testing.expect(try h.undo(testing.allocator, &buf, &e));
    try testing.expectEqualStrings("", buf.items);
    try testing.expect(!try h.undo(testing.allocator, &buf, &e));
    try testing.expect(try h.redo(testing.allocator, &buf, &e));
    try testing.expectEqualStrings("ab", buf.items);
}
