//! 单行文字的编辑：光标和选区（字节偏移，落在 UTF-8 码点的边界上）、编辑键、输入的文字和粘贴。纯逻辑，输入框组件用它改调用方的缓冲区。
//!
//! 键位同浏览器的 input：←→ 按字符（Ctrl 按词）移动，Shift 扩展选区；有选区时 ←→ 收到选区的一头；Home / End 到行首行尾；
//! 退格 / Delete 删掉选区或前后一个字符（Ctrl 按词）；Ctrl+A 全选；Ctrl+C / X 复制 / 剪切选区（交给宿主放进剪贴板）；
//! Ctrl+V 和输入的文字替换选区。“词”的边界：字母数字下划线连成一段，其他字符（中文、标点、空格）各自是边界（自己定的，比按字典分词简单）。
//!
//! 未做（记下）：撤销 / 重做、双击选词、输入法组合中的预编辑文字（现在只收组合结束后的文字）。
//! 多行（Options.multiline）：换行保留、newline 键插入；按行移动（↑↓、本行的 Home / End）要知道折行，由组件按上一帧的字符位置做（Core.textIndexVertical / textLineBounds）。
const std = @import("std");

/// up / down 这里不处理（多行文本框按上一帧的字符位置自己移，见 `Core.textIndexVertical`）；newline 插入换行（多行时的 Enter）
pub const Key = enum { left, right, up, down, home, end, backspace, delete, select_all, copy, cut, paste, newline };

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
            .up, .down => {},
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
