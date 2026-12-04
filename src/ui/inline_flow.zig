//! 行内排版（CSS 的 inline formatting context 的简化版）：段落里的文字片段和行内盒子排成一行一行。
//! - 各文字片段拼成一段文字（行内盒子算 U+FFFC）：按 UAX #14 在整段上找断行机会（U+FFFC 是 CB，前后都能断），
//!   有从右到左的字时按 UAX #9 算双向层级（基本方向从左到右）；每个片段用后端整段整形的前进量宽（含字距和连字），
//!   跨片段贪心折行；每行按条目和双向层级切成块、按 L2 排成视觉顺序；
//! - 带装饰的片段（行内代码：底色、左右内边距）可以折开，内边距只在开头和结尾（box-decoration-break: slice）；
//! - 行内盒子（Kbd、Badge 这类有自己排版的孩子）不拆；
//! - 每一行按基线对齐：文字按行高的半行距放（基线 = 行框顶 + (行高 - 上伸 - 下伸) / 2 + 上伸），盒子按自己的第一条基线
//!   （没有就底边）落在基线上；段落自己的样式是每行的支柱（strut），空行、只有小字的行也至少这么高；
//! - 行首的空格不占位置、行尾的空格不算宽度；`\n` 强制换行；按 text.align 在行里对齐。
//! 纯函数：同样的输入和宽度得到同样的结果。排版时用它量尺寸、定孩子的位置，画的时候按最终宽度再排一遍拿每块文字的位置。
//!
//! 和 CSS 不同（自己定的，用到时再补）：没有 vertical-align（全按基线）、文字的两端对齐、标点挤压、direction: rtl；
//! 行内盒子前后总能断（CSS 里要看相邻的字）；折行处不重新整形。
const std = @import("std");
const arrange = @import("frame/arrange.zig");
const t = @import("style/tokens.zig");
const unicode = @import("text").unicode;
const bidi = unicode.bidi;
const LineBreaks = unicode.line_break.LineBreaks;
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
        /// 基线上移多少（像素，负的是下移：上下标）；给了就不算进行高
        shift: ?f32 = null,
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
    /// 段落多行截断后的最后一块：末尾画“…”（w 已经算上它）
    ellipsis: bool = false,
};

/// 多行截断的省略号
pub const ellipsis_utf8 = "…";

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
    /// 在拼起来的段落文字里的位置（查断点和双向层级）
    para_at: u32,
};

/// 行内盒子在段落文字里算成的字符（UAX #14 的 CB）
const object_utf8 = "\u{FFFC}";

/// 单行截断时把显式换行显示为间隔。节点本身保留原文，普通无换行的标签直接借用切片
pub fn singleLine(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    const first = std.mem.findAny(u8, text, "\r\n") orelse return text;
    const out = try a.alloc(u8, text.len - std.mem.count(u8, text[first..], "\r\n"));
    @memcpy(out[0..first], text[0..first]);
    var written = first;
    var i = first;
    while (i < text.len) : (i += 1) {
        out[written] = switch (text[i]) {
            '\r', '\n' => ' ',
            else => text[i],
        };
        written += 1;
        if (text[i] == '\r' and i + 1 < text.len and text[i + 1] == '\n') i += 1;
    }
    return out[0..written];
}

/// 段落文字每个字节的双向层级（基本方向从左到右）；没有从右到左的字时是 null（全是 0，不用算）
fn byteLevels(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!?[]u8 {
    var cps: std.ArrayList(u21) = .empty;
    var classes: std.ArrayList(bidi.Class) = .empty;
    var rtl = false;
    var it: std.unicode.Utf8Iterator = .{ .bytes = text, .i = 0 };
    while (it.nextCodepoint()) |cp| {
        const k = bidi.class(cp);
        switch (k) {
            .R, .AL, .AN, .RLE, .RLO, .RLI, .FSI => rtl = true,
            else => {},
        }
        try cps.append(a, cp);
        try classes.append(a, k);
    }
    if (!rtl) return null;
    const levels = try a.alloc(u8, cps.items.len);
    try bidi.resolve(a, classes.items, cps.items, .ltr, levels);
    const out = try a.alloc(u8, text.len);
    it = .{ .bytes = text, .i = 0 };
    var k: usize = 0;
    while (true) : (k += 1) {
        const at = it.i;
        _ = it.nextCodepoint() orelse break;
        @memset(out[at..it.i], levels[k]);
    }
    return out;
}

const LinePiece = struct { piece: Piece, level: u8 };

/// 一行的单位范围
const Span = struct { start: usize, end: usize };

/// 贪心折行：每一行的单位范围（max_width 为 null 不折）
fn breakLines(a: std.mem.Allocator, units: []const Unit, can_break: []const bool, editable: bool, max_width: ?f32) std.mem.Allocator.Error!std.ArrayList(Span) {
    var lines: std.ArrayList(Span) = .empty;
    var line_start: usize = 0;
    var line_w: f32 = 0;
    var brk: ?usize = null;
    var k: usize = 0;
    while (k < units.len) : (k += 1) {
        const u = units[k];
        if (u.cp == '\n') {
            try lines.append(a, .{ .start = line_start, .end = k });
            line_start = k + 1;
            line_w = 0;
            brk = null;
            continue;
        }
        if (k > line_start and can_break[u.para_at]) brk = k;
        const boundary: ?usize = brk orelse if (editable) @as(?usize, k) else null;
        if (max_width) |mw| if (line_w + u.w > mw and k > line_start) if (boundary) |at| {
            try lines.append(a, .{ .start = line_start, .end = at });
            // 正文折行跳过行首空格；编辑区保留它们和对应的光标位置。
            var s = at;
            while (!editable and s < k and units[s].cp == ' ') s += 1;
            line_start = s;
            line_w = 0;
            for (units[s..k]) |x| line_w += x.w;
            brk = null;
            if (!editable and u.cp == ' ' and line_start == k) {
                line_start = k + 1;
                continue;
            }
        };
        line_w += u.w;
    }
    try lines.append(a, .{ .start = line_start, .end = units.len });
    return lines;
}

/// 一行里还能不能再折：中间有换行机会（不算行尾的空格）
fn breakable(units: []const Unit, can_break: []const bool, l: Span) bool {
    var e = l.end;
    while (e > l.start and units[e - 1].cp == ' ') e -= 1;
    if (e <= l.start + 1) return false;
    for (units[l.start + 1 .. e]) |u| if (can_break[u.para_at]) return true;
    return false;
}

/// 按换行风格定折行用的宽度（同整形后端独立文字的规则）：只改在哪里断，行数不变。
/// balance（同 Chrome：2～6 行）二分出行数不变的最窄宽度；pretty 在最后一行是一个不能再折的字（词）时，
/// 按 0.25em 一步步收窄（至多到四分之三），直到最后一行多分到字
fn wrapWidth(a: std.mem.Allocator, units: []const Unit, can_break: []const bool, editable: bool, mw: f32, para_style: TextStyle) std.mem.Allocator.Error!f32 {
    if (editable) return mw;
    switch (para_style.wrap_style) {
        .balance => {
            const n = (try breakLines(a, units, can_break, false, mw)).items.len;
            if (n < 2 or n > 6) return mw;
            var lo: f32 = 0;
            var hi: f32 = mw;
            for (0..14) |_| {
                const mid = (lo + hi) / 2;
                if ((try breakLines(a, units, can_break, false, mid)).items.len > n) lo = mid else hi = mid;
            }
            return hi;
        },
        .pretty => {
            const first = try breakLines(a, units, can_break, false, mw);
            const n = first.items.len;
            if (n < 2 or breakable(units, can_break, first.items[n - 1])) return mw;
            var w = mw;
            while (w > mw * 0.75) {
                w -= para_style.size * 0.25;
                const next = try breakLines(a, units, can_break, false, w);
                if (next.items.len != n) return mw;
                if (breakable(units, can_break, next.items[n - 1])) return w;
            }
            return mw;
        },
        else => return mw,
    }
}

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
    // 段落文字：各条目拼起来（盒子算 U+FFFC），在它上面找断点、算双向层级
    var para: std.ArrayList(u8) = .empty;
    const item_at = try a.alloc(u32, items.len);
    for (items, item_at) |it, *at| {
        at.* = @intCast(para.items.len);
        try para.appendSlice(a, switch (it) {
            .text => |tx| tx.text,
            .box => object_utf8,
        });
    }
    const text = para.items;
    const can_break = try a.alloc(bool, text.len + 1);
    @memset(can_break, false);
    var br: LineBreaks = .init(text);
    while (br.next()) |b| can_break[b.index] = true;
    const levels = try byteLevels(a, text);

    // 拆成单位（字素 / 盒子）；文字的宽是整段整形后字素里各簇前进之和；装饰的内边距加在条目的第一个、最后一个单位上
    var units: std.ArrayList(Unit) = .empty;
    for (items, 0..) |it, idx| switch (it) {
        .text => |tx| {
            const first = units.items.len;
            const adv = try a.alloc(f32, tx.text.len);
            backend.advances(tx.text, tx.style, adv);
            var iter: @import("text").Graphemes = .{ .bytes = tx.text };
            while (iter.next()) |cluster| {
                var chars: std.unicode.Utf8Iterator = .{ .bytes = cluster, .i = 0 };
                const cp = if (cluster[0] == '\r') @as(u21, '\n') else chars.nextCodepoint().?;
                const start = iter.index - cluster.len;
                var w: f32 = 0;
                if (cp != '\n') for (adv[start..iter.index]) |x| {
                    w += x;
                };
                try units.append(a, .{ .item = @intCast(idx), .start = @intCast(start), .end = @intCast(iter.index), .w = w, .cp = cp, .para_at = item_at[idx] + @as(u32, @intCast(start)) });
            }
            if (units.items.len > first) {
                units.items[first].w += tx.pad_start;
                units.items[units.items.len - 1].w += tx.pad_end;
            }
        },
        .box => |b| try units.append(a, .{ .item = @intCast(idx), .start = 0, .end = 0, .w = b.w, .cp = 0xFFFC, .para_at = item_at[idx] }),
    };

    // 折行：按换行风格（段落自己的样式）定折行用的宽度，再贪心求出每一行的单位范围；对齐仍按原来的宽度
    const at_width = if (max_width) |mw| try wrapWidth(a, units.items, can_break, editable, mw, strut) else null;
    const broken = try breakLines(a, units.items, can_break, editable, at_width);

    // 多行截断（段落自己的 line_clamp）：只留前几行，最后一行末尾放“…”（放不下时从行尾往前去掉字素），
    // 省略号用最后一个文字条目的样式（行尾是盒子时不画）
    var lines = broken.items;
    var ell_w: f32 = 0;
    var ell_item: ?u32 = null;
    if (!editable and strut.max_lines > 0 and lines.len > strut.max_lines) {
        lines = lines[0..strut.max_lines];
        const last = &lines[lines.len - 1];
        const avail = max_width orelse std.math.inf(f32);
        var e = last.end;
        while (true) {
            while (e > last.start and units.items[e - 1].cp == ' ') e -= 1;
            const tail = if (e > last.start) units.items[e - 1].item else null;
            ell_item = if (tail) |it| (if (items[it] == .text) it else null) else null;
            ell_w = if (ell_item) |it| backend.width(ellipsis_utf8, items[it].text.style) else 0;
            var w: f32 = 0;
            for (units.items[last.start..e]) |x| w += x.w;
            if (w + ell_w <= avail or e == last.start) break;
            e -= 1;
        }
        last.end = e;
    }

    // 各行的宽（不算行尾的空格；截断的最后一行算上省略号）
    const widths = try a.alloc(f32, lines.len);
    var widest: f32 = 0;
    for (lines, widths, 0..) |ln, *w, li| {
        var e = ln.end;
        while (!editable and e > ln.start and units.items[e - 1].cp == ' ') e -= 1;
        w.* = if (ell_item != null and li == lines.len - 1) ell_w else 0;
        for (units.items[ln.start..e]) |x| w.* += x.w;
        widest = @max(widest, w.*);
    }
    const avail = max_width orelse widest;

    // 每一行：基线以上、以下取各项和支柱的最大
    const strut_above = backend.baseline(strut);
    const strut_h = strut.size * strut.line_height;
    var y: f32 = 0;
    var first_baseline: ?f32 = null;
    for (lines, widths, 0..) |ln, lw, li| {
        var above = strut_above;
        var below = strut_h - strut_above;
        for (units.items[ln.start..ln.end]) |u| switch (items[u.item]) {
            .text => |tx| if (tx.shift == null) {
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
            // 行首的空格不占位置（折行时已跳过；强制换行后的行首空格照常占）
            var p = ln.start;
            var e = ln.end;
            while (!editable and e > p and units.items[e - 1].cp == ' ') e -= 1;
            // 按条目和双向层级切成块（逻辑顺序），再按 L2 排成视觉顺序
            var line_pieces: std.ArrayList(LinePiece) = .empty;
            var mixed = false;
            while (p < e) {
                const item = units.items[p].item;
                const level: u8 = if (levels) |lv| lv[units.items[p].para_at] else 0;
                var q = p;
                var w: f32 = 0;
                while (q < e and units.items[q].item == item and (if (levels) |lv| lv[units.items[q].para_at] == level else true)) : (q += 1) w += units.items[q].w;
                if (level != 0) mixed = true;
                const first_unit = units.items[p];
                const last_unit = units.items[q - 1];
                const piece: Piece = switch (items[item]) {
                    .text => |tx| .{
                        .item = item,
                        .start = first_unit.start,
                        .end = last_unit.end,
                        .x = 0,
                        .w = w,
                        .baseline = baseline - (tx.shift orelse 0),
                        .top = baseline - (tx.shift orelse 0) - backend.baseline(tx.style),
                        .first = first_unit.start == 0,
                        .last = last_unit.end == tx.text.len,
                    },
                    .box => |b| .{ .item = item, .x = 0, .w = w, .baseline = baseline, .top = baseline - (b.baseline orelse b.h), .first = true, .last = true },
                };
                try line_pieces.append(a, .{ .piece = piece, .level = level });
                p = q;
            }
            // 截断的最后一行：省略号接在逻辑顺序的最后一块后面
            if (ell_item != null and li == lines.len - 1 and line_pieces.items.len > 0) {
                const lp = &line_pieces.items[line_pieces.items.len - 1];
                if (lp.piece.item == ell_item.?) {
                    lp.piece.ellipsis = true;
                    lp.piece.w += ell_w;
                }
            }
            if (mixed) bidi.reorderByLevel(LinePiece, line_pieces.items);
            var x = offset;
            for (line_pieces.items) |*lp| {
                lp.piece.x = x;
                x += lp.piece.w;
                try out.append(a, lp.piece);
            }
        }
        y += above + below;
    }
    return .{ .width = @ceil(widest), .height = y, .first_baseline = first_baseline };
}

// ───────────── 测试 ─────────────

const FixedText = @import("headless.zig").FixedText;

test "换行风格：pretty 不让最后一行只剩一个字，balance 各行均衡，行数都不变" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 定宽假字 10px：11 个字、宽 100 → 贪心是 10 + 1
    const items = [_]Item{.{ .text = .{ .text = "一二三四五六七八九十甲", .style = style(10) } }};
    var strut = style(10);
    var lines: std.ArrayList(Line) = .empty;
    _ = try flowLines(a, FixedText.backend, &items, strut, 100, .start, null, &lines);
    try std.testing.expectEqual(@as(usize, 2), lines.items.len);
    try std.testing.expectEqual(@as(u32, 30), lines.items[1].start);
    strut.wrap_style = .pretty;
    lines.clearRetainingCapacity();
    _ = try flowLines(a, FixedText.backend, &items, strut, 100, .start, null, &lines);
    try std.testing.expectEqual(@as(usize, 2), lines.items.len);
    try std.testing.expect(lines.items[1].end - lines.items[1].start >= 6);
    strut.wrap_style = .balance;
    lines.clearRetainingCapacity();
    _ = try flowLines(a, FixedText.backend, &items, strut, 100, .start, null, &lines);
    try std.testing.expectEqual(@as(usize, 2), lines.items.len);
    // 11 个字分成 6 + 5
    try std.testing.expectEqual(@as(u32, 18), lines.items[1].start);
}

test "段落多行截断：只留 max_lines 行、高度只算留下的；最后一行往前去掉字素放下“…”" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 定宽假字 10px：25 个字、宽 100 → 3 行；截成 2 行
    const items = [_]Item{.{ .text = .{ .text = "一二三四五六七八九十一二三四五六七八九十一二三四五", .style = style(10) } }};
    var strut = style(10);
    const full = try flow(a, FixedText.backend, &items, strut, 100, .start, null);
    strut.max_lines = 2;
    var pieces: std.ArrayList(Piece) = .empty;
    const r = try flow(a, FixedText.backend, &items, strut, 100, .start, &pieces);
    try std.testing.expectApproxEqAbs(full.height * 2 / 3, r.height, 0.01);
    try std.testing.expectEqual(@as(usize, 2), pieces.items.len);
    // 第二行放不下 10 个字 + 省略号：去掉一个字，块宽含省略号不超过 100
    const last = pieces.items[1];
    try std.testing.expect(last.ellipsis);
    try std.testing.expectEqual(@as(u32, 30 + 27), last.end);
    try std.testing.expect(last.w <= 100);
}

test "上下标：基线按 shift 挪，不撑高所在的行" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = [_]Item{.{ .text = .{ .text = "m", .style = style(10) } }};
    const r0 = try flow(a, FixedText.backend, &plain, style(10), null, .start, null);
    // 大一号的上标：不撑高行，基线上移 5
    const items = [_]Item{
        .{ .text = .{ .text = "m", .style = style(10) } },
        .{ .text = .{ .text = "2", .style = style(20), .shift = 5 } },
    };
    var pieces: std.ArrayList(Piece) = .empty;
    const r = try flow(a, FixedText.backend, &items, style(10), null, .start, &pieces);
    try std.testing.expectEqual(r0.height, r.height);
    try std.testing.expectEqual(pieces.items[0].baseline - 5, pieces.items[1].baseline);
}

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

test "行内排版：从右到左的两个片段在行里倒过来排；句号不放行首；盒子前后能断" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 两个条目都是希伯来文（转义写）：视觉上后一个在左边
    const rtl = [_]Item{ .{ .text = .{ .text = "\u{05D0}\u{05D1} ", .style = style(10) } }, .{ .text = .{ .text = "\u{05D2}\u{05D3}", .style = style(10) } } };
    var pieces: std.ArrayList(Piece) = .empty;
    _ = try flow(a, FixedText.backend, &rtl, style(10), null, .start, &pieces);
    try std.testing.expectEqual(@as(usize, 2), pieces.items.len);
    try std.testing.expectEqual(@as(u32, 1), pieces.items[0].item);
    try std.testing.expectEqual(@as(f32, 0), pieces.items[0].x);
    try std.testing.expect(pieces.items[1].x > 0);
    // 窄到每个机会都折：“文。”连在一起（句号是 CL，前面不断）
    const zh = [_]Item{.{ .text = .{ .text = "中文。", .style = style(10) } }};
    const min = try flow(a, FixedText.backend, &zh, style(10), 0, .start, null);
    try std.testing.expectEqual(@as(f32, 20), min.width);
    // 盒子前后都能断：最小宽度是最宽的那一块
    const boxed = [_]Item{ .{ .text = .{ .text = "ab", .style = style(10) } }, .{ .box = .{ .w = 30, .h = 10 } }, .{ .text = .{ .text = "cd", .style = style(10) } } };
    try std.testing.expectEqual(@as(f32, 30), (try flow(a, FixedText.backend, &boxed, style(10), 0, .start, null)).width);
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
