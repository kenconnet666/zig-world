//! 行内排版（CSS 的 inline formatting context 的简化版）：段落里的文字片段和行内盒子排成一行一行。
//! - 文字片段跨片段按 line_break.zig 的换行机会贪心折行（简单规则；接整段整形和 UAX #14 的改法见 plan.md 的待定）；带装饰的片段（行内代码：底色、左右内边距）
//!   可以折开，内边距只在开头和结尾（box-decoration-break: slice）；
//! - 行内盒子（Kbd、Badge 这类有自己排版的孩子）不拆，折行时按 U+FFFC 算（前后都能断）；
//! - 每一行按基线对齐：文字按行高的半行距放（基线 = 行框顶 + (行高 - 上伸 - 下伸) / 2 + 上伸），盒子按自己的第一条基线
//!   （没有就底边）落在基线上；段落自己的样式是每行的支柱（strut），空行、只有小字的行也至少这么高；
//! - 行首的空格不占位置、行尾的空格不算宽度；`\n` 强制换行；按 text.align 在行里对齐。
//! 纯函数：同样的输入和宽度得到同样的结果。排版时用它量尺寸、定孩子的位置，画的时候按最终宽度再排一遍拿每块文字的位置。
//!
//! 和 CSS 不同（自己定的，用到时再补）：没有 vertical-align（全按基线）、文字的两端对齐、双向文字、标点挤压；
//! 行内盒子前后总能断（CSS 里要看相邻的字）。
const std = @import("std");
const arrange = @import("arrange.zig");
const line_break = @import("line_break.zig");
const t = @import("style/tokens.zig");
const TextStyle = arrange.TextStyle;
const TextBackend = arrange.TextBackend;

pub const Item = union(enum) {
    text: Text,
    box: Box,

    pub const Text = struct {
        text: []const u8,
        style: TextStyle,
        /// 文本区保留空格，超过行宽的长词在字素边界续行。
        editable: bool = false,
        /// 装饰的左右内边距（行内代码）：只加在片段的开头和结尾
        pad_start: f32 = 0,
        pad_end: f32 = 0,
    };
    pub const Box = struct {
        w: f32,
        h: f32,
        /// 盒子顶到它的第一条基线；null 按底边对齐基线
        baseline: ?f32 = null,
    };
};

/// 排好的一块：一个条目在一行里的那一段（文字是字节范围 start..end，盒子整个）
pub const Piece = struct {
    item: u32,
    start: u32 = 0,
    end: u32 = 0,
    /// 左边（含开头的内边距）、宽（含两端的内边距）
    x: f32,
    w: f32,
    /// 这一行的基线；盒子另给顶边
    baseline: f32,
    top: f32,
    /// 这一块是不是条目的开头 / 结尾（装饰的圆角、内边距只在这两端）
    first: bool,
    last: bool,
};

pub const Result = struct { width: f32, height: f32, first_baseline: ?f32 };

/// 一行（可编辑的文字用：只有一个文字条目时）：字节范围 start..end（不含换行符；空行 start == end）、
/// 行框的顶和高、对齐后的起点。折行处跳过的行首空格不在任何一行里
pub const Line = struct { start: u32, end: u32, top: f32, height: f32, x: f32 };

/// 折行和排行用到的一个单位：文字的一个扩展字素簇，或一个盒子
const Unit = struct {
    item: u32,
    start: u32,
    end: u32,
    w: f32,
    cp: u21,
};

/// 排一段：max_width 为 null 不折行、0 是每个换行机会都折（最小内容宽度）。给了 pieces 就把每块的位置追加进去
pub fn flow(
    a: std.mem.Allocator,
    backend: TextBackend,
    items: []const Item,
    strut: TextStyle,
    max_width: ?f32,
    text_align: t.TextAlign,
    pieces: ?*std.ArrayList(Piece),
) std.mem.Allocator.Error!Result {
    return flowLines(a, backend, items, strut, max_width, text_align, pieces, null);
}

/// 同 flow，另外把每一行（含空行）追加进 lines：可编辑的多行文字画选区、光标和记下字符位置用（只有一个文字条目时字节范围才有意义）
pub fn flowLines(
    a: std.mem.Allocator,
    backend: TextBackend,
    items: []const Item,
    strut: TextStyle,
    max_width: ?f32,
    text_align: t.TextAlign,
    pieces: ?*std.ArrayList(Piece),
    out_lines: ?*std.ArrayList(Line),
) std.mem.Allocator.Error!Result {
    const editable = items.len == 1 and items[0] == .text and items[0].text.editable;
    // 拆成单位（字素 / 盒子）；装饰的内边距加在条目的第一个、最后一个单位上
    var units: std.ArrayList(Unit) = .empty;
    for (items, 0..) |it, idx| switch (it) {
        .text => |tx| {
            const first = units.items.len;
            var iter: @import("text").Graphemes = .{ .bytes = tx.text };
            while (iter.next()) |cluster| {
                var chars: std.unicode.Utf8Iterator = .{ .bytes = cluster, .i = 0 };
                const cp = if (cluster[0] == '\r') @as(u21, '\n') else chars.nextCodepoint().?;
                const w = if (cp == '\n') 0 else backend.width(cluster, tx.style);
                try units.append(a, .{ .item = @intCast(idx), .start = @intCast(iter.index - cluster.len), .end = @intCast(iter.index), .w = w, .cp = cp });
            }
            if (units.items.len > first) {
                units.items[first].w += tx.pad_start;
                units.items[units.items.len - 1].w += tx.pad_end;
            }
        },
        .box => |b| try units.append(a, .{ .item = @intCast(idx), .start = 0, .end = 0, .w = b.w, .cp = line_break.object }),
    };

    // 贪心折行：先求出每一行的单位范围
    const Span = struct { start: usize, end: usize };
    var lines: std.ArrayList(Span) = .empty;
    var line_start: usize = 0;
    var line_w: f32 = 0;
    var brk: ?usize = null;
    var k: usize = 0;
    while (k < units.items.len) : (k += 1) {
        const u = units.items[k];
        if (u.cp == '\n') {
            try lines.append(a, .{ .start = line_start, .end = k });
            line_start = k + 1;
            line_w = 0;
            brk = null;
            continue;
        }
        if (k > line_start and line_break.canBreak(units.items[k - 1].cp, u.cp)) brk = k;
        const boundary: ?usize = brk orelse if (editable) @as(?usize, k) else null;
        if (max_width) |mw| if (line_w + u.w > mw and k > line_start) if (boundary) |at| {
            try lines.append(a, .{ .start = line_start, .end = at });
            // 正文折行跳过行首空格；编辑区保留它们和对应的光标位置。
            var s = at;
            while (!editable and s < k and units.items[s].cp == ' ') s += 1;
            line_start = s;
            line_w = 0;
            for (units.items[s..k]) |x| line_w += x.w;
            brk = null;
            if (!editable and u.cp == ' ' and line_start == k) {
                line_start = k + 1;
                continue;
            }
        };
        line_w += u.w;
    }
    try lines.append(a, .{ .start = line_start, .end = units.items.len });

    // 各行的宽（不算行尾的空格）
    const widths = try a.alloc(f32, lines.items.len);
    var widest: f32 = 0;
    for (lines.items, widths) |ln, *w| {
        var e = ln.end;
        while (!editable and e > ln.start and units.items[e - 1].cp == ' ') e -= 1;
        w.* = 0;
        for (units.items[ln.start..e]) |x| w.* += x.w;
        widest = @max(widest, w.*);
    }
    const avail = max_width orelse widest;

    // 每一行：基线以上、以下取各项和支柱的最大
    const strut_above = backend.baseline(strut);
    const strut_h = strut.size * strut.line_height;
    var y: f32 = 0;
    var first_baseline: ?f32 = null;
    for (lines.items, widths) |ln, lw| {
        var above = strut_above;
        var below = strut_h - strut_above;
        for (units.items[ln.start..ln.end]) |u| switch (items[u.item]) {
            .text => |tx| {
                const ab = backend.baseline(tx.style);
                above = @max(above, ab);
                below = @max(below, tx.style.size * tx.style.line_height - ab);
            },
            .box => |b| {
                const ab = b.baseline orelse b.h;
                above = @max(above, ab);
                below = @max(below, b.h - ab);
            },
        };
        const baseline = y + above;
        if (first_baseline == null) first_baseline = baseline;
        const offset: f32 = switch (text_align) {
            .unset, .start => 0,
            .center => @max(avail - lw, 0) / 2,
            .end => @max(avail - lw, 0),
        };
        if (out_lines) |ol| {
            const total: u32 = if (items.len > 0 and items[0] == .text) @intCast(items[0].text.text.len) else 0;
            const s: u32 = if (ln.start < units.items.len) units.items[ln.start].start else total;
            const e: u32 = if (ln.end > ln.start) units.items[ln.end - 1].end else s;
            try ol.append(a, .{ .start = s, .end = e, .top = y, .height = above + below, .x = offset });
        }
        if (pieces) |out| {
            var x = offset;
            // 行首的空格不占位置（折行时已跳过；强制换行后的行首空格照常占）
            var p = ln.start;
            var e = ln.end;
            while (!editable and e > p and units.items[e - 1].cp == ' ') e -= 1;
            while (p < e) {
                const item = units.items[p].item;
                var q = p;
                var w: f32 = 0;
                while (q < e and units.items[q].item == item) : (q += 1) w += units.items[q].w;
                const first_unit = units.items[p];
                const last_unit = units.items[q - 1];
                const piece: Piece = switch (items[item]) {
                    .text => |tx| .{
                        .item = item,
                        .start = first_unit.start,
                        .end = last_unit.end,
                        .x = x,
                        .w = w,
                        .baseline = baseline,
                        .top = baseline - backend.baseline(tx.style),
                        .first = first_unit.start == 0,
                        .last = last_unit.end == tx.text.len,
                    },
                    .box => |b| .{ .item = item, .x = x, .w = w, .baseline = baseline, .top = baseline - (b.baseline orelse b.h), .first = true, .last = true },
                };
                try out.append(a, piece);
                x += w;
                p = q;
            }
        }
        y += above + below;
    }
    return .{ .width = @ceil(widest), .height = y, .first_baseline = first_baseline };
}

// ───────────── 测试 ─────────────

const FixedText = @import("headless.zig").FixedText;

fn style(size: f32) TextStyle {
    return .{ .size = size, .line_height = 1.5 };
}

test "行内排版：跨片段折行，中文逐字能断，行尾的空格不算宽" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 定宽假字：ASCII 0.5em、中文 1em；字号 10 → "ab " 15、"中文" 20
    const items = [_]Item{ .{ .text = .{ .text = "ab ", .style = style(10) } }, .{ .text = .{ .text = "cd 中文", .style = style(10) } } };
    const one = try flow(a, FixedText.backend, &items, style(10), null, .start, null);
    try std.testing.expectEqual(@as(f32, 15 + 15 + 20), one.width);
    try std.testing.expectEqual(@as(f32, 15), one.height);
    // 宽 32：第一行 "ab cd "（行尾空格不算，宽 25），第二行 "中文"
    var pieces: std.ArrayList(Piece) = .empty;
    const two = try flow(a, FixedText.backend, &items, style(10), 32, .start, &pieces);
    try std.testing.expectEqual(@as(f32, 30), two.height);
    try std.testing.expectEqual(@as(f32, 25), two.width);
    try std.testing.expectEqual(@as(usize, 3), pieces.items.len);
    try std.testing.expectEqual(@as(f32, 15), pieces.items[1].x);
    try std.testing.expectEqual(@as(f32, 0), pieces.items[2].x);
    try std.testing.expectEqual(@as(f32, 15), pieces.items[2].top);
    // 最小内容宽度：最长的不可断片段
    const min = try flow(a, FixedText.backend, &items, style(10), 0, .start, null);
    try std.testing.expectEqual(@as(f32, 10), min.width);
}

test "编辑区窄行保留所有空格，在完整字素之间折行，末尾换行有光标位置" {
    const value = "a  e\u{301}👩🏽‍💻xyz\n";
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var lines: std.ArrayList(Line) = .empty;
    const tx = [_]Item{.{ .text = .{ .text = value, .style = style(10), .editable = true } }};
    _ = try flowLines(arena.allocator(), FixedText.backend, &tx, style(10), 11, .start, null, &lines);
    try std.testing.expect(lines.items.len >= 5);
    var end: usize = 0;
    for (lines.items[0 .. lines.items.len - 1]) |line| {
        try std.testing.expectEqual(end, line.start);
        try std.testing.expectEqual(line.end, @import("text").Graphemes.floor(value, line.end));
        end = line.end;
    }
    try std.testing.expectEqual(value.len - 1, end);
    const empty = lines.items[lines.items.len - 1];
    try std.testing.expectEqual(value.len, empty.start);
    try std.testing.expectEqual(empty.start, empty.end);
}

test "行内排版：盒子按基线放，撑高所在的行；装饰片段的内边距只在两端" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = [_]Item{
        .{ .text = .{ .text = "a", .style = style(10) } },
        .{ .box = .{ .w = 20, .h = 30, .baseline = 25 } },
        .{ .text = .{ .text = "bc", .style = style(10), .pad_start = 2, .pad_end = 3 } },
    };
    var pieces: std.ArrayList(Piece) = .empty;
    const r = try flow(a, FixedText.backend, &items, style(10), null, .start, &pieces);
    // 文字的基线在行框顶下 (15 - 10) / 2 + 8 = 10.5；盒子基线 25 更高：行高 = 25 + max(30 - 25, 15 - 10.5)
    try std.testing.expectEqual(@as(f32, 25), r.first_baseline.?);
    try std.testing.expectEqual(@as(f32, 30), r.height);
    try std.testing.expectEqual(@as(f32, 0), pieces.items[1].top);
    try std.testing.expectEqual(@as(f32, 5 + 20), pieces.items[2].x);
    try std.testing.expectEqual(@as(f32, 2 + 10 + 3), pieces.items[2].w);
    try std.testing.expect(pieces.items[2].first and pieces.items[2].last);
}

test "行内排版：居中、强制换行、空段落按支柱的高" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = [_]Item{.{ .text = .{ .text = "ab\ncd", .style = style(10) } }};
    var pieces: std.ArrayList(Piece) = .empty;
    const r = try flow(a, FixedText.backend, &items, style(10), 40, .center, &pieces);
    try std.testing.expectEqual(@as(f32, 30), r.height);
    try std.testing.expectEqual(@as(f32, 15), pieces.items[0].x);
    try std.testing.expectEqual(@as(u32, 3), pieces.items[1].start);
    const empty = try flow(a, FixedText.backend, &.{}, style(10), 40, .start, null);
    try std.testing.expectEqual(@as(f32, 15), empty.height);
}
