//! 位置换算和改字：LSP 的行 / 列（和 ZLS 商定成 UTF-8 字节）↔ 文字里的字节偏移；套用一组 TextEdit（格式化、改名）；
//! 工作区里的绝对路径换成相对路径（文档的路径统一用 / ，资源管理器、跳转、问题列表打开的是同一个标签）。
const std = @import("std");
const lsp = @import("lsp");

/// 第 line 行第 character 字节处的偏移（超出夹到行尾 / 文末）
pub fn offsetOf(text: []const u8, pos: lsp.Position) u32 {
    var line: u32 = 0;
    var i: usize = 0;
    while (line < pos.line) : (line += 1) {
        const nl = std.mem.findScalarPos(u8, text, i, '\n') orelse return @intCast(text.len);
        i = nl + 1;
    }
    const end = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
    return @intCast(@min(i + pos.character, end));
}

/// 偏移处是第几行、第几个字节（都从 0 起）
pub fn positionOf(text: []const u8, offset: u32) lsp.Position {
    const at = @min(offset, text.len);
    const line: u32 = @intCast(std.mem.countScalar(u8, text[0..at], '\n'));
    const start = if (std.mem.findScalarLast(u8, text[0..at], '\n')) |nl| nl + 1 else 0;
    return .{ .line = line, .character = @intCast(at - start) };
}

pub const Edit = struct { range: lsp.Range, newText: []const u8 };

/// 套用一组互不重叠的修改（位置都按改之前的文字算，从后往前改）
pub fn apply(gpa: std.mem.Allocator, text: *std.ArrayList(u8), edits: []const Edit) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const Spot = struct { from: u32, to: u32, with: []const u8 };
    const spots = try arena.allocator().alloc(Spot, edits.len);
    for (edits, spots) |e, *s| s.* = .{ .from = offsetOf(text.items, e.range.start), .to = offsetOf(text.items, e.range.end), .with = e.newText };
    std.mem.sort(Spot, spots, {}, struct {
        fn f(_: void, x: Spot, y: Spot) bool {
            return x.from > y.from;
        }
    }.f);
    for (spots) |s| try text.replaceRange(gpa, s.from, @max(s.to, s.from) - s.from, s.with);
}

/// 一行 Markdown 去掉样式记号接到 out（悬停、参数信息的说明）：`[文字](链接)` 只留文字、反引号去掉
pub fn appendPlainMarkdown(gpa: std.mem.Allocator, out: *std.ArrayList(u8), line: []const u8) !void {
    var i: usize = 0;
    while (i < line.len) {
        if (line[i] == '`') {
            i += 1;
            continue;
        }
        if (line[i] == '[') if (std.mem.findScalarPos(u8, line, i + 1, ']')) |rb| {
            if (rb + 1 < line.len and line[rb + 1] == '(') if (std.mem.findScalarPos(u8, line, rb + 2, ')')) |end| {
                try out.appendSlice(gpa, line[i + 1 .. rb]);
                i = end + 1;
                continue;
            };
        };
        try out.append(gpa, line[i]);
        i += 1;
    }
}

test "Markdown 去掉记号：链接只留文字、去掉反引号" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try appendPlainMarkdown(std.testing.allocator, &out, "比较 `a` 和 [b](file:///x.zig#L3)，[不是链接]");
    try std.testing.expectEqualStrings("比较 a 和 b，[不是链接]", out.items);
}

/// 工作区里的路径换成相对的、用 / ；不在工作区里的保持绝对（也换成 /）
pub fn relativize(a: std.mem.Allocator, root: []const u8, path: []const u8) std.mem.Allocator.Error![]const u8 {
    const out = try a.dupe(u8, path);
    for (out) |*c| if (c.* == '\\') {
        c.* = '/';
    };
    if (out.len > root.len and out[root.len] == '/' and sameIgnoringSeparators(out[0..root.len], root)) return out[root.len + 1 ..];
    return out;
}

fn sameIgnoringSeparators(x: []const u8, y: []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| {
        const np = if (p == '\\') '/' else std.ascii.toLower(p);
        const nq = if (q == '\\') '/' else std.ascii.toLower(q);
        if (np != nq) return false;
    }
    return true;
}

test "位置换算、套用修改、路径相对化" {
    const t = std.testing;
    const s = "ab\n中文x\n";
    try t.expectEqual(@as(u32, 9), offsetOf(s, .{ .line = 1, .character = 6 }));
    try t.expectEqual(@as(u32, 10), offsetOf(s, .{ .line = 1, .character = 99 }));
    try t.expectEqual(lsp.Position{ .line = 1, .character = 6 }, positionOf(s, 9));
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(t.allocator);
    try text.appendSlice(t.allocator, "const a=1;\nconst b=2;\n");
    try apply(t.allocator, &text, &.{
        .{ .range = .{ .start = .{ .line = 0, .character = 7 }, .end = .{ .line = 0, .character = 8 } }, .newText = " = " },
        .{ .range = .{ .start = .{ .line = 1, .character = 7 }, .end = .{ .line = 1, .character = 8 } }, .newText = " = " },
    });
    try t.expectEqualStrings("const a = 1;\nconst b = 2;\n", text.items);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("src/main.zig", try relativize(arena.allocator(), "C:\\code\\w", "c:/code/w/src/main.zig"));
    try t.expectEqualStrings("D:/x.zig", try relativize(arena.allocator(), "C:\\code\\w", "D:\\x.zig"));
}
