//! Markdown：把一篇 Markdown 画成组件（标题、段落、列表、引用、代码块、表格、分隔线；行内的代码、加粗、斜体、删除线、链接）。
//! IDE 的 Markdown 预览用（用户 2026-12-04 要求 md 等编辑器支持），说明文字、悬停文档也能用。
//!
//!   if (g.markdown(text, .{})) |target| app.open(target);   // 点了站内链接（相对路径、#锚点）：返回它的地址
//!
//! 支持的是 CommonMark 常用的那部分（自己定的：不追求全部规则）：ATX 标题（# ～ ######）、空行分段（段内换行当空格）、
//! - * + 和 1. 的列表（缩进 2 个以上算下一层）、任务框 [ ] / [x]、> 引用（里面递归）、``` / ~~~ 代码块（语言名决定高亮）、
//! | 表格 |（第二行是 |---|）、--- 分隔线；行内 `代码`、**加粗** / __加粗__、*斜体* / _斜体_、~~删除~~、[文字](地址)、![图](地址)（显示成链接）。
//! http / https / mailto 的链接交给系统浏览器；别的（相对路径、锚点）点了从返回值交给调用方。HTML 标签照原样显示成文字。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const code_block = @import("../base/code_block.zig");

pub const Part = enum {
    root,
    /// 表格和它的行、格
    table,
    row,
    cell,
    pub const component = "markdown";
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{ .layout = .{ .direction = .column, .gap = .md, .align_items = .stretch }, .text = .{ .line_height = .normal } },
    .table = .{ .layout = .{ .direction = .column, .align_self = .start }, .look = .{ .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .sm } } },
    .row = .{ .layout = .{ .direction = .row }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .top } } },
    .cell = .{ .layout = .{ .padding = .{ .x = .sm, .y = .xs }, .min_width = .none }, .raw = .{ .width_em = 10 } },
} };

/// 画一篇 Markdown；这一帧点了站内链接时返回它的地址（借用 source）
pub fn markdown(g: *Gui, source: []const u8, o: Props) ?[]const u8 {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    defer el.close();
    var r: Render = .{ .g = g, .el = el };
    r.blocks(source);
    return r.clicked;
}

const Render = struct {
    g: *Gui,
    el: ui.El(Component),
    clicked: ?[]const u8 = null,
    key: u64 = 0,

    fn nextKey(r: *Render) void {
        r.key += 1;
        _ = r.g.core.key(0x3D00_0000 + r.key);
    }

    /// 一段文字里的块（引用里递归）
    fn blocks(r: *Render, src: []const u8) void {
        var lines = Lines{ .s = src };
        var para: std.ArrayList(u8) = .empty;
        const a = r.g.core.arena();
        while (lines.peek()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            const body = std.mem.trimStart(u8, line, " \t");
            const indent = line.len - body.len;
            // 空行：段落结束
            if (body.len == 0) {
                r.flush(&para);
                _ = lines.next();
                continue;
            }
            // 代码块
            if (indent < 4 and (std.mem.startsWith(u8, body, "```") or std.mem.startsWith(u8, body, "~~~"))) {
                r.flush(&para);
                _ = lines.next();
                const mark = body[0..3];
                const lang = std.mem.trim(u8, body[3..], " \t`~");
                var code: std.ArrayList(u8) = .empty;
                while (lines.next()) |l| {
                    if (std.mem.startsWith(u8, std.mem.trimStart(u8, l, " \t"), mark)) break;
                    if (code.items.len > 0) code.append(a, '\n') catch {};
                    code.appendSlice(a, std.mem.trimEnd(u8, l, "\r")) catch {};
                }
                r.nextKey();
                r.g.codeBlock(code.items, .{ .lang = langOf(lang) });
                continue;
            }
            // 标题
            if (headingLevel(body)) |level| {
                r.flush(&para);
                _ = lines.next();
                const text = std.mem.trim(u8, std.mem.trimEnd(u8, std.mem.trim(u8, body[level..], " \t"), "#"), " \t");
                r.nextKey();
                switch (level) {
                    inline 1...6 => |lv| _ = r.g.heading(lv, text, .{}),
                    else => {},
                }
                continue;
            }
            // 分隔线
            if (isRule(body)) {
                r.flush(&para);
                _ = lines.next();
                r.nextKey();
                r.g.separator(.{});
                continue;
            }
            // 引用：连续的 > 行，去掉 > 后递归
            if (body[0] == '>') {
                r.flush(&para);
                var inner: std.ArrayList(u8) = .empty;
                while (lines.peek()) |l| {
                    const t = std.mem.trimStart(u8, std.mem.trimEnd(u8, l, "\r"), " \t");
                    if (t.len == 0 or t[0] != '>') break;
                    _ = lines.next();
                    const rest = if (t.len > 1 and t[1] == ' ') t[2..] else t[1..];
                    inner.appendSlice(a, rest) catch {};
                    inner.append(a, '\n') catch {};
                }
                r.nextKey();
                const q = r.g.blockquote(.{});
                defer q.end();
                const col = r.g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
                defer col.end();
                r.blocks(inner.items);
                continue;
            }
            // 表格：| 开头且下一行是对齐行
            if (body[0] == '|' and lines.peekSecond() != null and isTableRule(std.mem.trim(u8, lines.peekSecond().?, " \t\r"))) {
                r.flush(&para);
                r.table(&lines);
                continue;
            }
            // 列表
            if (listMarker(body) != null) {
                r.flush(&para);
                r.list(&lines, indent);
                continue;
            }
            // 段落：接着攒
            _ = lines.next();
            if (para.items.len > 0) para.append(a, ' ') catch {};
            para.appendSlice(a, body) catch {};
        }
        r.flush(&para);
    }

    fn flush(r: *Render, para: *std.ArrayList(u8)) void {
        if (para.items.len == 0) return;
        r.nextKey();
        const p = r.g.paragraph(.{});
        r.inlines(para.items);
        p.end();
        para.* = .empty;
    }

    /// 一层列表：同一缩进的项；缩进更深的行是上一项里的下一层
    fn list(r: *Render, lines: *Lines, base: usize) void {
        const first = std.mem.trimStart(u8, std.mem.trimEnd(u8, lines.peek().?, "\r"), " \t");
        const ordered = std.ascii.isDigit(first[0]);
        r.nextKey();
        var l = if (ordered) r.g.orderedList(.{}) else r.g.list(.{});
        defer l.end();
        while (lines.peek()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            const body = std.mem.trimStart(u8, line, " \t");
            const indent = line.len - body.len;
            if (body.len == 0 or indent < base) break;
            const mk = listMarker(body) orelse break;
            if (indent > base + 1) break; // 交给上一项的下一层（调用方）
            _ = lines.next();
            var text = body[mk..];
            var task: ?bool = null;
            if (std.mem.startsWith(u8, text, "[ ] ")) {
                task = false;
                text = text[4..];
            } else if (std.mem.startsWith(u8, text, "[x] ") or std.mem.startsWith(u8, text, "[X] ")) {
                task = true;
                text = text[4..];
            }
            r.nextKey();
            const it = l.item(if (task) |done| .{ .icon = if (done) &kit.lucide.square_check else &kit.lucide.square, .icon_tone = if (done) .success else .muted } else .{});
            defer it.end();
            const col = r.g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
            defer col.end();
            const p = r.g.paragraph(.{});
            r.inlines(text);
            p.end();
            // 下一层
            while (lines.peek()) |next_raw| {
                const nl = std.mem.trimEnd(u8, next_raw, "\r");
                const nb = std.mem.trimStart(u8, nl, " \t");
                const ni = nl.len - nb.len;
                if (nb.len == 0 or ni <= base + 1 or listMarker(nb) == null) break;
                r.list(lines, ni);
            }
        }
    }

    fn table(r: *Render, lines: *Lines) void {
        const header = std.mem.trim(u8, lines.next().?, " \t\r");
        _ = lines.next(); // 对齐行
        r.nextKey();
        const t = r.el.child(.table, "");
        defer t.close();
        r.tableRow(t, header, true);
        while (lines.peek()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] != '|') break;
            _ = lines.next();
            r.tableRow(t, line, false);
        }
    }

    fn tableRow(r: *Render, t: ui.El(Component), line: []const u8, header: bool) void {
        r.nextKey();
        const row = t.child(.row, "");
        defer row.close();
        if (header) row.patchRoot(&.{ .look = .{ .background = .surface_alt, .border = .{ .width = .none } } });
        var cells = std.mem.splitScalar(u8, std.mem.trim(u8, line, "|"), '|');
        while (cells.next()) |cell| {
            r.nextKey();
            const c = row.child(.cell, "");
            defer c.close();
            const p = r.g.paragraph(.{ .text = .{ .weight = if (header) .semibold else .unset } });
            r.inlines(std.mem.trim(u8, cell, " \t"));
            p.end();
        }
    }

    /// 行内：代码、加粗、斜体、删除线、链接、图片，其余是文字（没配对的记号照原样）
    fn inlines(r: *Render, s: []const u8) void {
        const g = r.g;
        var it: InlineIterator = .{ .s = s };
        while (it.next()) |span| {
            r.nextKey();
            switch (span.kind) {
                .text => _ = g.text(span.text, .{}),
                .code => g.code(span.text, .{}),
                .strong => _ = g.strong(span.text, .{}),
                .em => _ = g.em(span.text, .{}),
                .strike => _ = g.strike(span.text, .{}),
                .link, .image => {
                    const label = if (span.kind == .image) g.core.fmt("图片：{s}", .{span.text}) else span.text;
                    const external = std.mem.startsWith(u8, span.url, "http://") or std.mem.startsWith(u8, span.url, "https://") or std.mem.startsWith(u8, span.url, "mailto:");
                    const res = g.link(label, .{ .url = if (external) span.url else null });
                    if (res.clicked and !external) r.clicked = span.url;
                },
            }
        }
    }
};

const Component = @This();

/// 按行走，能看下一行、下下行
const Lines = struct {
    s: []const u8,
    i: usize = 0,

    fn lineAt(l: *const Lines, at: usize) ?[]const u8 {
        if (at > l.s.len or (at == l.s.len and (l.s.len == 0 or l.s[l.s.len - 1] == '\n'))) return null;
        const end = std.mem.findScalarPos(u8, l.s, at, '\n') orelse l.s.len;
        return l.s[at..end];
    }

    fn peek(l: *const Lines) ?[]const u8 {
        return l.lineAt(l.i);
    }

    fn peekSecond(l: *const Lines) ?[]const u8 {
        const first = l.peek() orelse return null;
        return l.lineAt(l.i + first.len + 1);
    }

    fn next(l: *Lines) ?[]const u8 {
        const line = l.peek() orelse return null;
        l.i += line.len + 1;
        return line;
    }
};

fn langOf(name: []const u8) code_block.Lang {
    const eql = std.ascii.eqlIgnoreCase;
    if (eql(name, "zig") or eql(name, "zon")) return .zig;
    if (eql(name, "ts") or eql(name, "typescript") or eql(name, "js") or eql(name, "javascript") or eql(name, "tsx") or eql(name, "jsx")) return .typescript;
    if (eql(name, "json") or eql(name, "jsonc")) return .json;
    if (eql(name, "md") or eql(name, "markdown")) return .markdown;
    return .plain;
}

fn headingLevel(body: []const u8) ?usize {
    var n: usize = 0;
    while (n < body.len and body[n] == '#') n += 1;
    if (n == 0 or n > 6) return null;
    if (n < body.len and body[n] != ' ' and body[n] != '\t') return null;
    return n;
}

fn isRule(body: []const u8) bool {
    const t = std.mem.trimEnd(u8, body, " \t");
    if (t.len < 3) return false;
    const c = t[0];
    if (c != '-' and c != '*' and c != '_') return false;
    var n: usize = 0;
    for (t) |x| {
        if (x == c) n += 1 else if (x != ' ') return false;
    }
    return n >= 3;
}

fn isTableRule(line: []const u8) bool {
    return line.len >= 3 and line[0] == '|' and std.mem.findNone(u8, line, "|-: ") == null and std.mem.findScalar(u8, line, '-') != null;
}

/// 列表符号的长度（含后面的空格），不是列表项是 null
fn listMarker(body: []const u8) ?usize {
    if (body.len >= 2 and (body[0] == '-' or body[0] == '*' or body[0] == '+') and body[1] == ' ') return 2;
    var n: usize = 0;
    while (n < body.len and std.ascii.isDigit(body[n])) n += 1;
    if (n > 0 and n + 1 < body.len and (body[n] == '.' or body[n] == ')') and body[n + 1] == ' ') return n + 2;
    return null;
}

/// 行内记号拆成片段
pub const InlineIterator = struct {
    s: []const u8,
    i: usize = 0,

    pub const Kind = enum { text, code, strong, em, strike, link, image };
    pub const Span = struct { kind: Kind, text: []const u8, url: []const u8 = "" };

    pub fn next(it: *InlineIterator) ?Span {
        if (it.i >= it.s.len) return null;
        const s = it.s;
        const start = it.i;
        var j = start;
        while (j < s.len) : (j += 1) {
            if (special(s, j)) |hit| {
                // 前面还有文字：先交文字，下次从记号处接着看
                if (j > start) {
                    it.i = j;
                    return .{ .kind = .text, .text = s[start..j] };
                }
                it.i = hit.end;
                return hit.span;
            }
        }
        it.i = s.len;
        return .{ .kind = .text, .text = s[start..] };
    }

    const Hit = struct { span: Span, end: usize };

    /// j 处是一个配好对的记号：片段和它的结尾
    fn special(s: []const u8, j: usize) ?Hit {
        const c = s[j];
        if (c == '`') {
            const close = std.mem.findScalarPos(u8, s, j + 1, '`') orelse return null;
            return .{ .end = close + 1, .span = .{ .kind = .code, .text = s[j + 1 .. close] } };
        }
        if ((c == '!' and j + 1 < s.len and s[j + 1] == '[') or c == '[') {
            const open = if (c == '!') j + 1 else j;
            const close = std.mem.findScalarPos(u8, s, open + 1, ']') orelse return null;
            if (close + 1 >= s.len or s[close + 1] != '(') return null;
            const paren = std.mem.findScalarPos(u8, s, close + 2, ')') orelse return null;
            return .{ .end = paren + 1, .span = .{ .kind = if (c == '!') .image else .link, .text = s[open + 1 .. close], .url = s[close + 2 .. paren] } };
        }
        const Pair = struct { []const u8, Kind };
        for ([_]Pair{ .{ "**", .strong }, .{ "__", .strong }, .{ "~~", .strike }, .{ "*", .em }, .{ "_", .em } }) |p| {
            if (!std.mem.startsWith(u8, s[j..], p[0])) continue;
            // _ 在词中间（snake_case）不算
            if (p[0][0] == '_' and j > 0 and std.ascii.isAlphanumeric(s[j - 1])) return null;
            const from = j + p[0].len;
            if (from >= s.len or s[from] == ' ') return null;
            const close = std.mem.findPos(u8, s, from, p[0]) orelse return null;
            if (close == from) return null;
            return .{ .end = close + p[0].len, .span = .{ .kind = p[1], .text = s[from..close] } };
        }
        return null;
    }
};

// ───────────── 测试 ─────────────

const testing = std.testing;

test "Markdown：行内记号拆成片段（代码、加粗、斜体、删除、链接、图片；snake_case 和没配对的照原样）" {
    var it: InlineIterator = .{ .s = "看 `zig build` 和 **加粗**、*斜体*、~~删~~，[文档](docs/a.md) ![图](x.png) snake_case 2*3" };
    var kinds: std.ArrayList(InlineIterator.Kind) = .empty;
    defer kinds.deinit(testing.allocator);
    var link_url: []const u8 = "";
    while (it.next()) |s| {
        try kinds.append(testing.allocator, s.kind);
        if (s.kind == .link) link_url = s.url;
    }
    const K = InlineIterator.Kind;
    try testing.expectEqualSlices(K, &.{ .text, .code, .text, .strong, .text, .em, .text, .strike, .text, .link, .text, .image, .text }, kinds.items);
    try testing.expectEqualStrings("docs/a.md", link_url);
}

test "Markdown：标题、段落、列表（嵌套和任务框）、引用、代码块、表格、分隔线都画出来；点站内链接返回地址" {
    const D = struct {
        src: []const u8,
        clicked: ?[]const u8 = null,
        fn build(g: *Gui, d: *@This()) void {
            if (g.markdown(d.src, .{})) |t| d.clicked = t;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{ .src =
    \\# 标题
    \\
    \\第一段的
    \\第二行，看[文档](docs/plan.md)。
    \\
    \\- 一
    \\  - 一点一
    \\- [x] 做完的
    \\
    \\1. 第一步
    \\2. 第二步
    \\
    \\> 引用里的 **字**
    \\
    \\```zig
    \\const x = 1;
    \\```
    \\
    \\| 名字 | 说明 |
    \\|---|---|
    \\| a | b |
    \\
    \\---
    };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 800, .height = 1200 });
    try h.frame();
    _ = try h.get(.{ .component = "heading", .text = "标题" });
    // 无序、它里面的下一层、有序
    try testing.expectEqual(@as(usize, 3), h.count(.{ .component = "list", .part = "root" }));
    _ = try h.get(.{ .component = "blockquote", .part = "root" });
    _ = try h.get(.{ .component = "code_block", .part = "root" });
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "markdown", .part = "row" }));
    try testing.expectEqual(@as(usize, 4), h.count(.{ .component = "markdown", .part = "cell" }));
    _ = try h.get(.{ .component = "separator" });
    try h.click(.{ .component = "link", .text = "文档" });
    try testing.expectEqualStrings("docs/plan.md", d.clicked.?);
}
