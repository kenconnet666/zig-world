//! 代码块：等宽字体、语法高亮、长行横向滚动、右上角的复制按钮。对照 vue-tsx-pro base/CodeBlock。
//!
//!   g.codeBlock(source, .{ .lang = .zig });
//!   g.codeBlock("zig build test", .{ .copyable = false });
//!
//! 高亮：Zig 用标准库的 `std.zig.Tokenizer` 分词（和编译器同一个词法），颜色同 vue-tsx-pro 的 code* token：
//! 关键字、字符串、数字和常量（true / false / null / undefined）、函数名（后面跟括号的标识符、@内建函数）、
//! 类型（大写开头的标识符、u8 / f32 / bool 这类原始类型）、注释（`//` 和文档注释）；其余是正文色。
//! TypeScript / JSON 用这里的小分词器（clike）：同样的几类，另外括号和分隔符用注释色（同 vue-tsx-pro CodeEditor 的 CodeMirror 高亮）。
//! 分词器也给 CodeEditor（input/code_editor.zig）用。
//! 一行是一排，相邻同色的词合成一段；代码只在内容变了时重新分词（按内容散列缓存在状态里）。
//!
//! 和 vue-tsx-pro 的不同：高亮器内置（Zig、纯文本两种，桌面上没有 Shiki），同步出结果。
//! 没做（记下，用到时做）：标题栏（文件名）、行号、强调行和 diff 行、超过 maxLines 折叠、自动换行；
//! 有复制按钮时右边留的位置是 xxl（对面是 md + 一个控件宽）。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const copy_button = @import("copy_button.zig");

pub const Part = enum {
    root,
    body,
    pre,
    line,
    seg,
    pub const component = "code_block";
};

/// 代码的语言：决定怎么高亮
pub const Lang = enum { plain, zig, typescript, json };
pub const Flush = enum { off, on };

pub const Look = struct { flush: Flush = .off };

pub const Own = struct {
    lang: ?Lang = null,
    /// 右上角的复制按钮（默认有）
    copyable: ?bool = null,
    /// 嵌在已经有外框的容器里（示例卡片、标签页）：去掉自己的边框、圆角和底色
    flush: ?bool = null,
};

pub const docs = .{
    .lang = "语言：zig 按 Zig 的词法高亮，typescript（也用于 JavaScript）、json，plain（默认）是纯文本",
    .copyable = "右上角的复制按钮，默认有",
    .flush = "嵌在已经有外框的容器里：去掉自己的边框、圆角和底色",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 淡边框的面板（vue-tsx-pro surfaceStyles.subtle）；最小宽度 0：放在弹性盒里不被最长的一行撑宽，滚动的是里面的 pre
        .root = .{
            .layout = .{ .direction = .column, .min_width = .none, .overflow = .clip },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border_muted }, .radius = .{ .all = .md } },
        },
        .body = .{ .layout = .{ .direction = .column } },
        // 代码比周围的文字小一点（0.9 倍）、等宽、正文行高、不换行，长行横向滚动
        .pre = .{
            .layout = .{ .direction = .column, .padding = .{ .y = .md, .x = .lg }, .overflow = .scroll_x },
            .look = .{ .foreground = .text },
            .text = .{ .family = .mono, .size = .code, .line_height = .normal, .wrap = .off },
        },
        .line = .{ .layout = .{ .direction = .row } },
        .seg = .{},
    },
    .variants = .{
        .flush = .{ .on = .{ .root = .{ .look = .{ .background = .transparent, .border = .{ .width = .none }, .radius = .{ .all = .none } } } } },
    },
};

/// 一段同色的文字
pub const Seg = struct { text: []const u8, color: ui.Color = .unset };

/// 有复制按钮时代码区右边留出按钮的位置（第一行的末尾不被盖住）
const with_copy: ui.KitDiv = .{ .layout = .{ .padding = .{ .right = .xxl } } };

pub fn codeBlock(g: *Gui, code: []const u8, o: Props) void {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .flush = if (m.flush orelse false) .on else .off }));
    defer el.close();
    const copyable = m.copyable orelse true;
    const body = el.child(.body, "");
    defer body.close();
    {
        const pre = el.child(.pre, "");
        if (copyable) pre.patchRoot(&with_copy);
        defer pre.close();
        const lines = highlight(g.core.arena(), code, m.lang orelse .plain) catch &.{};
        for (lines, 0..) |segs, i| {
            _ = g.core.key(i);
            const row = pre.child(.line, "");
            defer row.close();
            // 空行也占一行高
            if (segs.len == 0) row.leaf(.seg, " ");
            for (segs, 0..) |s, k| {
                _ = g.core.key(k);
                const d: ui.KitDiv = .{ .look = .{ .foreground = s.color } };
                row.leafWith(.seg, s.text, if (s.color != .unset) &d else null);
            }
        }
    }
    if (copyable) {
        // 右上角，不透明的底（横向滚动的长行从下面经过时字不和图标叠在一起）
        _ = copy_button.copyButton(g, code, .{
            .size = .sm,
            .layout = .{ .position = .absolute, .inset = .{ .top = .xs, .right = .xs } },
            .look = .{ .background = .surface },
        });
    }
}

// ───────────── 高亮 ─────────────

/// 按行切成同色的段（在 a 里分配）。结尾的换行不算新的一行
pub fn highlight(a: std.mem.Allocator, code: []const u8, lang: Lang) ![]const []const Seg {
    var segs: std.ArrayList(struct { start: usize, end: usize, color: ui.Color }) = .empty;
    switch (lang) {
        .plain => try segs.append(a, .{ .start = 0, .end = code.len, .color = .unset }),
        .zig => {
            const src = try a.dupeSentinel(u8, code, 0);
            var tokens: std.ArrayList(std.zig.Token) = .empty;
            var tz: std.zig.Tokenizer = .init(src);
            while (true) {
                const t = tz.next();
                if (t.tag == .eof) break;
                try tokens.append(a, t);
            }
            var pos: usize = 0;
            for (tokens.items, 0..) |t, i| {
                try gap(a, &segs, code, pos, t.loc.start);
                const next: ?std.zig.Token.Tag = if (i + 1 < tokens.items.len) tokens.items[i + 1].tag else null;
                try segs.append(a, .{ .start = t.loc.start, .end = t.loc.end, .color = colorOf(t.tag, code[t.loc.start..t.loc.end], next) });
                pos = t.loc.end;
            }
            try gap(a, &segs, code, pos, code.len);
        },
        .typescript, .json => try clike(a, &segs, code, lang == .json),
    }
    // 按换行切成行，行内相邻同色的段合并（空白跟着前一段的颜色，少建节点）
    var lines: std.ArrayList([]const Seg) = .empty;
    var line: std.ArrayList(Seg) = .empty;
    for (segs.items) |s| {
        var start = s.start;
        while (start <= s.end) {
            const nl = std.mem.findScalarPos(u8, code[0..s.end], start, '\n');
            const end = nl orelse s.end;
            if (end > start) {
                const text = code[start..end];
                const blank = std.mem.trim(u8, text, " \t\r").len == 0;
                if (line.items.len > 0 and (line.items[line.items.len - 1].color == s.color or blank)) {
                    const last = &line.items[line.items.len - 1];
                    last.text = code[@intFromPtr(last.text.ptr) - @intFromPtr(code.ptr) .. end];
                } else try line.append(a, .{ .text = text, .color = if (blank) .unset else s.color });
            }
            if (nl == null) break;
            try lines.append(a, try line.toOwnedSlice(a));
            start = end + 1;
        }
    }
    if (line.items.len > 0 or (code.len > 0 and code[code.len - 1] != '\n')) try lines.append(a, try line.toOwnedSlice(a));
    return lines.items;
}

/// 两个词之间的空白和 `//` 注释（Zig 的分词器跳过普通注释）
fn gap(a: std.mem.Allocator, segs: anytype, code: []const u8, from: usize, to: usize) !void {
    var i = from;
    while (i < to) {
        const c = std.mem.findPos(u8, code[0..to], i, "//") orelse {
            try segs.append(a, .{ .start = i, .end = to, .color = .unset });
            return;
        };
        if (c > i) try segs.append(a, .{ .start = i, .end = c, .color = .unset });
        const eol = std.mem.findScalarPos(u8, code[0..to], c, '\n') orelse to;
        try segs.append(a, .{ .start = c, .end = eol, .color = .code_comment });
        i = eol;
    }
}

/// TypeScript / JavaScript 和 JSON 的分词：字符串（单双引号、模板字符串可以跨行）、数字、注释（`//`、`/* */`）、
/// 标识符（关键字、常量、后面跟括号的是函数名、大写开头和 number / string 这类是类型）；括号和分隔符用注释色，
/// 运算符是正文色（同 CodeMirror 的 punctuation）。JSON 的键也是字符串色（同对面），只认 true / false / null
fn clike(a: std.mem.Allocator, segs: anytype, code: []const u8, json: bool) !void {
    var i: usize = 0;
    while (i < code.len) {
        const start = i;
        const c = code[i];
        const next: u8 = if (i + 1 < code.len) code[i + 1] else 0;
        var color: ui.Color = .unset;
        if (c == '/' and next == '/') {
            i = std.mem.findScalarPos(u8, code, i, '\n') orelse code.len;
            color = .code_comment;
        } else if (c == '/' and next == '*') {
            i = if (std.mem.findPos(u8, code, i + 2, "*/")) |e| e + 2 else code.len;
            color = .code_comment;
        } else if (c == '"' or c == '\'' or c == '`') {
            // 到配对的引号为止（跳过转义）；单双引号没关上时到行尾
            i += 1;
            while (i < code.len) : (i += 1) {
                const d = code[i];
                if (d == '\\') {
                    i += 1;
                    continue;
                }
                if (d == c) {
                    i += 1;
                    break;
                }
                if (d == '\n' and c != '`') break;
            }
            i = @min(i, code.len);
            color = .code_string;
        } else if (std.ascii.isDigit(c) or (c == '.' and std.ascii.isDigit(next))) {
            while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_' or code[i] == '.')) i += 1;
            color = .code_number;
        } else if (std.ascii.isAlphabetic(c) or c == '_' or c == '$') {
            while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_' or code[i] == '$')) i += 1;
            const word = code[start..i];
            color = if (js_constants.has(word))
                .code_number
            else if (json)
                .unset
            else if (js_keywords.has(word))
                .code_keyword
            else if (nextNonSpace(code, i) == '(')
                .code_function
            else if (js_types.has(word) or std.ascii.isUpper(c))
                .code_type
            else
                .unset;
        } else {
            i += 1;
            if (std.mem.findScalar(u8, "{}[](),;:", c) != null) color = .code_comment;
        }
        try segs.append(a, .{ .start = start, .end = i, .color = color });
    }
}

/// i 之后第一个不是空白的字节（没有是 0）
fn nextNonSpace(code: []const u8, i: usize) u8 {
    var j = i;
    while (j < code.len and std.ascii.isWhitespace(code[j])) j += 1;
    return if (j < code.len) code[j] else 0;
}

const js_keywords = std.StaticStringMap(void).initComptime(.{
    .{"abstract"}, .{"as"},       .{"async"},     .{"await"},     .{"break"},   .{"case"},      .{"catch"},   .{"class"},
    .{"const"},    .{"continue"}, .{"debugger"},  .{"declare"},   .{"default"}, .{"delete"},    .{"do"},      .{"else"},
    .{"enum"},     .{"export"},   .{"extends"},   .{"finally"},   .{"for"},     .{"from"},      .{"function"}, .{"get"},
    .{"if"},       .{"implements"}, .{"import"},  .{"in"},        .{"infer"},   .{"instanceof"}, .{"interface"}, .{"is"},
    .{"keyof"},    .{"let"},      .{"module"},    .{"namespace"}, .{"new"},     .{"of"},        .{"private"}, .{"protected"},
    .{"public"},   .{"readonly"}, .{"return"},    .{"satisfies"}, .{"set"},     .{"static"},    .{"super"},   .{"switch"},
    .{"this"},     .{"throw"},    .{"try"},       .{"type"},      .{"typeof"},  .{"var"},       .{"void"},    .{"while"},
    .{"with"},     .{"yield"},
});

const js_types = std.StaticStringMap(void).initComptime(.{
    .{"number"}, .{"string"}, .{"boolean"}, .{"any"}, .{"unknown"}, .{"never"}, .{"object"}, .{"symbol"}, .{"bigint"},
});

const js_constants = std.StaticStringMap(void).initComptime(.{ .{"true"}, .{"false"}, .{"null"}, .{"undefined"}, .{"NaN"}, .{"Infinity"} });

const primitive_types = std.StaticStringMap(void).initComptime(.{
    .{"u8"},          .{"u16"},    .{"u32"},          .{"u64"},          .{"u128"},  .{"usize"},    .{"i8"},    .{"i16"},
    .{"i32"},         .{"i64"},    .{"i128"},         .{"isize"},        .{"f16"},   .{"f32"},      .{"f64"},   .{"f80"},
    .{"f128"},        .{"bool"},   .{"void"},         .{"type"},         .{"anyerror"}, .{"anytype"}, .{"noreturn"}, .{"comptime_int"},
    .{"comptime_float"}, .{"anyopaque"}, .{"c_int"},
});

const constants = std.StaticStringMap(void).initComptime(.{ .{"true"}, .{"false"}, .{"null"}, .{"undefined"} });

fn colorOf(tag: std.zig.Token.Tag, text: []const u8, next: ?std.zig.Token.Tag) ui.Color {
    return switch (tag) {
        .string_literal, .multiline_string_literal_line, .char_literal => .code_string,
        .number_literal => .code_number,
        .builtin => .code_function,
        .doc_comment, .container_doc_comment => .code_comment,
        .identifier => if (next == .l_paren)
            .code_function
        else if (constants.has(text))
            .code_number
        else if (primitive_types.has(text) or (text.len > 0 and std.ascii.isUpper(text[0])))
            .code_type
        else
            .unset,
        else => if (std.mem.startsWith(u8, @tagName(tag), "keyword_")) .code_keyword else .unset,
    };
}

// ───────────── 测试 ─────────────

const kit = @import("../root.zig");
const testing = std.testing;

test "高亮：关键字、字符串、数字、函数、类型、注释各自的颜色；空白并进前一段；按行切、结尾换行不多一行" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const lines = try highlight(arena.allocator(), "const x: u8 = foo(1); // 注释\n\n_ = \"hi\";\n", .zig);
    try testing.expectEqual(@as(usize, 3), lines.len);
    const l0 = lines[0];
    try testing.expectEqualStrings("const ", l0[0].text);
    try testing.expectEqual(ui.Color.code_keyword, l0[0].color);
    var saw: std.EnumSet(ui.Color) = .empty;
    for (l0) |s| saw.insert(s.color);
    for ([_]ui.Color{ .code_type, .code_function, .code_number, .code_comment }) |c| try testing.expect(saw.contains(c));
    try testing.expectEqual(@as(usize, 0), lines[1].len);
    try testing.expectEqual(ui.Color.code_string, for (lines[2]) |s| {
        if (s.color == .code_string) break s.color;
    } else .unset);
}

test "高亮 TypeScript / JSON：关键字、函数名、类型、括号用注释色；块注释和模板字符串跨行；JSON 的键和值都是字符串色" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Find = struct {
        fn color(lines: []const []const Seg, line: usize, text: []const u8) ui.Color {
            for (lines[line]) |s| if (std.mem.find(u8, s.text, text) != null) return s.color;
            return .unset;
        }
    };
    const ts = try highlight(a, "export function total(items: Item[]): number {\n  /* 多\n行 */ return `a\nb`;\n}", .typescript);
    try testing.expectEqual(@as(usize, 5), ts.len);
    try testing.expectEqual(ui.Color.code_keyword, Find.color(ts, 0, "export"));
    try testing.expectEqual(ui.Color.code_function, Find.color(ts, 0, "total"));
    try testing.expectEqual(ui.Color.code_type, Find.color(ts, 0, "Item"));
    try testing.expectEqual(ui.Color.code_type, Find.color(ts, 0, "number"));
    try testing.expectEqual(ui.Color.code_comment, Find.color(ts, 0, "("));
    try testing.expectEqual(ui.Color.unset, Find.color(ts, 0, "items"));
    try testing.expectEqual(ui.Color.code_comment, Find.color(ts, 2, "行 */"));
    try testing.expectEqual(ui.Color.code_keyword, Find.color(ts, 2, "return"));
    try testing.expectEqual(ui.Color.code_string, Find.color(ts, 3, "b`"));
    const js = try highlight(a, "{\n  \"name\": \"采购\",\n  \"days\": 3, \"ok\": true\n}", .json);
    try testing.expectEqual(ui.Color.code_string, Find.color(js, 1, "\"name\""));
    try testing.expectEqual(ui.Color.code_string, Find.color(js, 1, "采购"));
    try testing.expectEqual(ui.Color.code_number, Find.color(js, 2, "3"));
    try testing.expectEqual(ui.Color.code_number, Find.color(js, 2, "true"));
    try testing.expectEqual(ui.Color.code_comment, Find.color(js, 0, "{"));
}

const Demo = struct {
    fn build(g: *Gui, _: *Demo) void {
        g.codeBlock("const a = 1;\nconst b = 2;", .{ .lang = .zig });
    }
};

const test_theme: kit.Theme = .{};

test "代码块：每行一排、等宽 0.9 倍字号；复制按钮在右上角、点了复制整段代码" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "code_block", .part = "line" }));
    const arr = h.arranged.?;
    const seg = try h.get(.{ .component = "code_block", .part = "seg" });
    try testing.expectApproxEqAbs(@as(f32, 14 * 0.9), arr.font_px[seg.index], 0.01);
    try testing.expectEqual(ui.Family.mono, arr.text_style[seg.index].family);
    try h.click(.{ .component = "button", .part = "root" });
    try testing.expectEqualStrings("const a = 1;\nconst b = 2;", g.core.copy_request.?);
}
