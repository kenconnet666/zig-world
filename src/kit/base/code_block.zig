//! 代码块：等宽字体、语法高亮、长行横向滚动（或自动换行）、复制按钮、标题栏、行号、强调行和 diff 行、长代码折叠。
//! 对照 vue-tsx-pro base/CodeBlock。
//!
//!   g.codeBlock(source, .{ .lang = .zig });
//!   g.codeBlock("zig build test", .{ .copyable = false });
//!   g.codeBlock(source, .{ .lang = .typescript, .title = "main.ts", .line_numbers = true, .highlight_lines = "2,4-5", .max_lines = 20 });
//!   g.codeBlock(patch, .{ .added_lines = "3", .removed_lines = "2" });
//!
//! 外观同对面：淡边框面板；标题栏（通常是文件名）至少一个控件高、左 lg 右 xs、下边框、surface_alt 底、次要色等宽 0.86 倍字号，
//! 标题放不下时省略，有标题时复制按钮在标题栏里；代码 0.9 倍字号、上下 md、每行左右 lg；行号注释色、右对齐、至少两个字宽、右边空 lg；
//! 强调的行 fill 底、新增的行 code_inserted、删除的行 code_deleted（行号写法 "2,4-5"，从 1 起）；
//! 超过 max_lines 行时折叠，底下一条“展开全部 / 收起”的按钮（上边框、surface_alt 底、箭头展开时翻转）。
//!
//! 高亮：Zig 用标准库的 `std.zig.Tokenizer` 分词（和编译器同一个词法），颜色同 vue-tsx-pro 的 code* token：
//! 关键字、字符串、数字和常量（true / false / null / undefined）、函数名（后面跟括号的标识符、@内建函数）、
//! 类型（大写开头的标识符、u8 / f32 / bool 这类原始类型）、注释（`//` 和文档注释）；其余是正文色。
//! TypeScript / JSON 用这里的小分词器（clike）：同样的几类，另外括号和分隔符用注释色（同 vue-tsx-pro CodeEditor 的 CodeMirror 高亮）。
//! 分词器也给 CodeEditor（input/code_editor.zig）用。
//! 一行是一排，相邻同色的词合成一段；代码只在内容变了时重新分词（按内容散列缓存在状态里）。
//!
//! 和 vue-tsx-pro 的不同：高亮器内置（Zig、TypeScript、JSON、纯文本，桌面上没有 Shiki），同步出结果；总是按行建节点；
//! 自动换行时换出来的行缩在行号右边（对面折到行号下面）。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const copy_button = @import("copy_button.zig");

pub const Part = enum {
    root,
    /// 标题栏和里面的标题
    header,
    title,
    body,
    pre,
    /// 各行外面那层：至少和 pre 一样宽、长行更宽时跟着最长的行（横向滚动时短行的底色也铺满）
    lines,
    /// 一行：行号 + 代码段落（里面是各个同色的段）
    line,
    number,
    code,
    seg,
    /// 展开 / 收起长代码的按钮和它的箭头
    expand,
    expand_label,
    expand_icon,
    pub const component = "code_block";
};

/// 代码的语言：决定怎么高亮
pub const Lang = enum { plain, zig, typescript, json, markdown };
pub const Flush = enum { off, on };

pub const Look = struct { flush: Flush = .off, wrap: bool = false };

pub const Own = struct {
    lang: ?Lang = null,
    /// 复制按钮（默认有）：右上角，有标题时在标题栏里
    copyable: ?bool = null,
    /// 嵌在已经有外框的容器里（示例卡片、标签页）：去掉自己的边框、圆角和底色
    flush: ?bool = null,
    /// 标题栏（通常是文件名）
    title: ?[]const u8 = null,
    line_numbers: ?bool = null,
    /// 长行自动换行（不横向滚动）
    wrap: ?bool = null,
    /// 超过这么多行时折叠，底下的按钮展开
    max_lines: ?u32 = null,
    /// 强调的行："2,4-5"（从 1 起）
    highlight_lines: ?[]const u8 = null,
    /// 新增的行（diff）：绿色底
    added_lines: ?[]const u8 = null,
    /// 删除的行（diff）：红色底
    removed_lines: ?[]const u8 = null,
};

pub const docs = .{
    .lang = "语言：zig 按 Zig 的词法高亮，typescript（也用于 JavaScript）、json、markdown（代码围栏里认得的语言按那个语言高亮），plain（默认）是纯文本",
    .copyable = "复制按钮，默认有；有标题时在标题栏里",
    .flush = "嵌在已经有外框的容器里：去掉自己的边框、圆角和底色",
    .title = "标题栏（通常是文件名），放不下时省略",
    .line_numbers = "显示行号",
    .wrap = "长行自动换行，而不是横向滚动",
    .max_lines = "超过这么多行时折叠，底下的按钮展开或收起；不写时不折叠",
    .highlight_lines = "强调的行：\"2,4-5\"（从 1 起）",
    .added_lines = "新增的行（diff）：绿色底",
    .removed_lines = "删除的行（diff）：红色底",
};

pub const sub = .{ .expand_icon = @import("icon.zig") };

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 淡边框的面板（vue-tsx-pro surfaceStyles.subtle）；最小宽度 0：放在弹性盒里不被最长的一行撑宽，滚动的是里面的 pre
        .root = .{
            .layout = .{ .direction = .column, .min_width = .none, .overflow = .clip },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border_muted }, .radius = .{ .all = .md } },
        },
        .header = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .min_height = .control, .padding = .{ .left = .lg, .right = .xs } },
            .look = .{ .background = .surface_alt, .foreground = .text_muted, .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } },
            .text = .{ .family = .mono },
            // 对面是 max(control, minTarget)：标题栏 0.86 倍字号下是 28，加下边框 29
            .raw = .{ .font_scale = 0.86, .min_height_px = 29 },
        },
        .title = .{ .layout = .{ .grow = .on, .min_width = .none }, .text = .{ .truncate = .on, .wrap = .off } },
        .body = .{ .layout = .{ .direction = .column } },
        // 代码比周围的文字小一点（0.9 倍）、等宽、正文行高、不换行，长行横向滚动；左右的 lg 在每一行上（行的底色铺满）
        .pre = .{
            .layout = .{ .direction = .column, .padding = .{ .y = .md }, .overflow = .scroll_x },
            .look = .{ .foreground = .text },
            .text = .{ .family = .mono, .size = .code, .line_height = .normal, .wrap = .off },
        },
        // 同对面 inline-block + min-width 100%：不拉伸（宽是最长的行），最小宽是 pre 的宽；各行拉伸到它的宽
        .lines = .{ .layout = .{ .direction = .column, .align_self = .start, .min_width = .fill } },
        .line = .{ .layout = .{ .direction = .row, .align_items = .start, .padding = .{ .x = .lg } } },
        .number = .{ .layout = .{ .shrink = .off, .margin = .{ .right = .lg } }, .look = .{ .foreground = .code_comment }, .text = .{ .@"align" = .end }, .raw = .{ .min_width_em = 1.2 } },
        .code = .{ .layout = .{ .inline_flow = .on, .grow = .on, .min_width = .none } },
        .seg = .{},
        .expand_label = .{},
        .expand = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .gap = .xs, .width = .fill, .min_height = .control },
            .look = .{ .background = .surface_alt, .foreground = .text_muted, .border = .{ .width = .xxs, .color = .border_muted, .sides = .top }, .ring_place = .inset },
            .text = .{ .size = .sm },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .button },
            .states = .{ .hover = .{ .background = .fill }, .focus = .{ .ring = .accent } },
        },
        // 展开后箭头朝上（跟着按钮的 open 状态）
        .expand_icon = .{ .input = .{ .follow_parent = .on }, .states = .{ .open = .{ .rotate = .half } } },
    },
    .variants = .{
        .flush = .{ .on = .{ .root = .{ .look = .{ .background = .transparent, .border = .{ .width = .none }, .radius = .{ .all = .none } } } } },
        // 自动换行时各行按 pre 的宽折（不跟着最长的行）
        .wrap = .{ .true = .{ .pre = .{ .text = .{ .wrap = .on } }, .lines = .{ .layout = .{ .align_self = .stretch } } } },
    },
};

/// 一段同色的文字
pub const Seg = struct { text: []const u8, color: ui.Color = .unset };

/// 有复制按钮时代码区右边留出按钮的位置（第一行的末尾不被盖住）：同对面 md + max(control, minTarget)，
/// 在代码字号下是 0.75em + 2.25em（字号大于 10.7px 时 control 大于 24px 的最小点击尺寸）
const with_copy: ui.KitDiv = .{ .raw = .{ .padding_right_em = 3 } };

/// 标记的行的底色：强调、新增、删除
const Mark = enum(u2) { none, highlighted, added, removed };
const mark_look = std.EnumArray(Mark, ui.KitDiv).init(.{
    .none = .{},
    .highlighted = .{ .look = .{ .background = .fill } },
    .added = .{ .look = .{ .background = .code_inserted } },
    .removed = .{ .look = .{ .background = .code_deleted } },
});

pub fn codeBlock(g: *Gui, code: []const u8, o: Props) void {
    const m = g.resolve(@This(), o);
    const wrap = m.wrap orelse false;
    const el = g.open(@This(), m.title orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .flush = if (m.flush orelse false) .on else .off, .wrap = wrap }));
    defer el.close();
    const copyable = m.copyable orelse true;
    const arena = g.core.arena();
    const lines = highlight(arena, code, m.lang orelse .plain) catch &.{};
    // 折叠：超过 max_lines 行时只显示前面那些（按行高限高），底下的按钮展开
    const State = struct { expanded: bool = false, expand: u64 = 0 };
    const s = g.state(State, el.id() ^ 0xC0DE_B10C, .{});
    if (s.expand != 0 and g.input().clicked == s.expand) s.expanded = !s.expanded;
    const collapsible = if (m.max_lines) |n| lines.len > n else false;
    const collapsed = collapsible and !s.expanded;
    // 每行的标记（后写的盖前面的：删除 > 新增 > 强调，同对面样式的叠放顺序）
    const marks = arena.alloc(Mark, lines.len) catch @panic("OOM");
    @memset(marks, .none);
    markLines(marks, m.highlight_lines, .highlighted);
    markLines(marks, m.added_lines, .added);
    markLines(marks, m.removed_lines, .removed);
    if (m.title) |title| {
        _ = g.core.key(0x4EAD);
        const header = el.child(.header, "");
        defer header.close();
        header.leaf(.title, title);
        if (copyable) _ = copy_button.copyButton(g, code, .{ .size = .sm, .tone = .neutral, .variant = .ghost });
    }
    {
        _ = g.core.key(0xB0D);
        const body = el.child(.body, "");
        defer body.close();
        {
            const pre = el.child(.pre, "");
            defer pre.close();
            if (copyable and m.title == null) pre.patchRoot(&with_copy);
            // 折叠后的高：N 行加上下各 0.75em（同对面的 calc(N * 1lh + 2 * 0.75em)）
            if (collapsed) pre.patchRoot(&.{ .raw = .{ .max_height_em = @as(f32, @floatFromInt(m.max_lines.?)) * 1.5 + 1.5 } });
            const line_numbers = m.line_numbers orelse false;
            const rows = pre.child(.lines, "");
            defer rows.close();
            for (lines, 0..) |segs, i| {
                _ = g.core.key(i);
                const row = rows.child(.line, "");
                defer row.close();
                if (marks[i] != .none) row.patchRoot(mark_look.getPtrConst(marks[i]));
                if (line_numbers) row.leafWith(.number, g.fmt("{d}", .{i + 1}), &.{ .a11y = .{ .hidden = .on } });
                const para = row.child(.code, "");
                defer para.close();
                // 空行也占一行高
                if (segs.len == 0) para.leaf(.seg, " ");
                for (segs, 0..) |seg, k| {
                    _ = g.core.key(k);
                    const d: ui.KitDiv = .{ .look = .{ .foreground = seg.color } };
                    para.leafWith(.seg, seg.text, if (seg.color != .unset) &d else null);
                }
            }
        }
        if (copyable and m.title == null) {
            // 右上角，不透明的底（横向滚动的长行从下面经过时字不和图标叠在一起）
            _ = copy_button.copyButton(g, code, .{
                .size = .sm,
                .tone = .neutral,
                .variant = .ghost,
                .layout = .{ .position = .absolute, .inset = .{ .top = .xs, .right = .xs } },
                .look = .{ .background = .surface },
            });
        }
    }
    s.expand = 0;
    if (collapsible) {
        _ = g.core.key(0xE7A);
        const label = g.t(if (s.expanded) .code_collapse else .code_expand);
        const ex = el.child(.expand, label);
        defer ex.close();
        ex.patchRoot(&.{ .a11y = .{ .label = label, .expanded = if (s.expanded) .yes else .no } });
        ex.setFlags(.{ .open = s.expanded });
        ex.leaf(.expand_label, label);
        g.icon(&@import("lucide.zig").chevron_down, el.sub(.expand_icon, .{}));
        s.expand = ex.id();
    }
}

/// 把 "2,4-5" 写到的行（从 1 起）标成 mark；写错的一段跳过
fn markLines(marks: []Mark, spec: ?[]const u8, mark: Mark) void {
    var parts = std.mem.splitScalar(u8, spec orelse return, ',');
    while (parts.next()) |part| {
        var ends = std.mem.splitScalar(u8, part, '-');
        const from = std.fmt.parseInt(usize, std.mem.trim(u8, ends.first(), " "), 10) catch continue;
        const to = if (ends.next()) |t| std.fmt.parseInt(usize, std.mem.trim(u8, t, " "), 10) catch continue else from;
        var line = @max(from, 1);
        while (line <= to and line <= marks.len) : (line += 1) marks[line - 1] = mark;
    }
}

// ───────────── 高亮 ─────────────

/// 按行切成同色的段（在 a 里分配）。结尾的换行不算新的一行
pub fn highlight(a: std.mem.Allocator, code: []const u8, lang: Lang) ![]const []const Seg {
    var segs: std.ArrayList(struct { start: usize, end: usize, color: ui.Color }) = .empty;
    switch (lang) {
        .plain => try segs.append(a, .{ .start = 0, .end = code.len, .color = .unset }),
        .zig => try zigRange(a, &segs, code, 0, code.len),
        .typescript, .json => try clike(a, &segs, code, 0, code.len, lang == .json),
        .markdown => try markdown(a, &segs, code),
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

/// Zig 的分词（标准库的分词器）：只分 [from, to) 这一段（Markdown 里的 zig 代码块用）
fn zigRange(a: std.mem.Allocator, segs: anytype, code: []const u8, from: usize, to: usize) !void {
    const src = try a.dupeSentinel(u8, code[from..to], 0);
    var tokens: std.ArrayList(std.zig.Token) = .empty;
    var tz: std.zig.Tokenizer = .init(src);
    while (true) {
        const t = tz.next();
        if (t.tag == .eof) break;
        try tokens.append(a, t);
    }
    var pos: usize = from;
    for (tokens.items, 0..) |t, i| {
        const s = from + t.loc.start;
        const e = from + t.loc.end;
        try gap(a, segs, code, pos, s);
        const next: ?std.zig.Token.Tag = if (i + 1 < tokens.items.len) tokens.items[i + 1].tag else null;
        try segs.append(a, .{ .start = s, .end = e, .color = colorOf(t.tag, code[s..e], next) });
        pos = e;
    }
    try gap(a, segs, code, pos, to);
}

/// Markdown 的分词（按行；配色对照 IDEA 的 Markdown 高亮）：标题整行关键字色；引用整行注释色；分隔线、表格的 `|---|` 行和竖线是标点色；
/// 列表符号（- * + 1.）和任务框是关键字色；代码围栏的 ``` 是标点色、语言名是类型色，里面认得的语言（zig、ts / js、json）按那个语言高亮、
/// 不认得的是字符串色；行内代码字符串色；链接 [文字](地址) 的文字是函数色、地址字符串色；**粗体**、*斜体* 的记号是标点色；HTML 注释注释色
fn markdown(a: std.mem.Allocator, segs: anytype, code: []const u8) !void {
    var fence: ?struct { mark: u8, lang: ?Lang } = null;
    var comment = false;
    var ls: usize = 0;
    while (ls < code.len) {
        const le = std.mem.findScalarPos(u8, code, ls, '\n') orelse code.len;
        const line = code[ls..le];
        const body = std.mem.trimStart(u8, line, " \t");
        const indent = ls + (line.len - body.len);
        const next = @min(le + 1, code.len);
        defer ls = next;
        if (fence) |f| {
            if (body.len >= 3 and body[0] == f.mark and std.mem.allEqual(u8, std.mem.trimEnd(u8, body, " \t\r"), f.mark)) {
                fence = null;
                try segs.append(a, .{ .start = ls, .end = le, .color = .code_punctuation });
            } else if (f.lang) |l| switch (l) {
                .zig => try zigRange(a, segs, code, ls, le),
                .typescript, .json => try clike(a, segs, code, ls, le, l == .json),
                else => try segs.append(a, .{ .start = ls, .end = le, .color = .code_string }),
            } else try segs.append(a, .{ .start = ls, .end = le, .color = .code_string });
            if (le < code.len) try segs.append(a, .{ .start = le, .end = next, .color = .unset });
            continue;
        }
        if (comment or std.mem.startsWith(u8, body, "<!--")) {
            comment = std.mem.find(u8, line, "-->") == null;
            try segs.append(a, .{ .start = ls, .end = next, .color = .code_comment });
            continue;
        }
        if (ls < indent) try segs.append(a, .{ .start = ls, .end = indent, .color = .unset });
        if (body.len >= 3 and (std.mem.startsWith(u8, body, "```") or std.mem.startsWith(u8, body, "~~~"))) {
            const name = std.mem.trim(u8, std.mem.trimStart(u8, body, body[0..1]), " \t\r");
            fence = .{ .mark = body[0], .lang = fenceLang(name) };
            const mark_end = indent + (body.len - std.mem.trimStart(u8, body, body[0..1]).len);
            try segs.append(a, .{ .start = indent, .end = mark_end, .color = .code_punctuation });
            try segs.append(a, .{ .start = mark_end, .end = next, .color = .code_type });
            continue;
        }
        const whole: ?ui.Color = if (body.len > 0 and body[0] == '#' and heading(body))
            .code_keyword
        else if (body.len > 0 and body[0] == '>')
            .code_comment
        else if (rule(body))
            .code_punctuation
        else
            null;
        if (whole) |c| {
            try segs.append(a, .{ .start = indent, .end = next, .color = c });
            continue;
        }
        // 列表符号和任务框
        var i = indent;
        const marker = listMarker(body);
        if (marker > 0) {
            var e = indent + marker;
            if (std.mem.startsWith(u8, code[e..le], "[ ] ") or std.mem.startsWith(u8, code[e..le], "[x] ") or std.mem.startsWith(u8, code[e..le], "[X] ")) e += 3;
            try segs.append(a, .{ .start = indent, .end = e, .color = .code_keyword });
            i = e;
        }
        try inlineMarkdown(a, segs, code, i, le);
        if (le < code.len) try segs.append(a, .{ .start = le, .end = next, .color = .unset });
    }
}

/// 代码围栏后面的语言名 → 认得的语言
fn fenceLang(name: []const u8) ?Lang {
    const word = name[0 .. std.mem.findAny(u8, name, " \t{") orelse name.len];
    const eql = std.ascii.eqlIgnoreCase;
    if (eql(word, "zig") or eql(word, "zon")) return .zig;
    if (eql(word, "ts") or eql(word, "typescript") or eql(word, "js") or eql(word, "javascript") or eql(word, "tsx") or eql(word, "jsx")) return .typescript;
    if (eql(word, "json") or eql(word, "jsonc")) return .json;
    return null;
}

/// `# 标题`：1～6 个 # 后面是空格或行尾
fn heading(body: []const u8) bool {
    var n: usize = 0;
    while (n < body.len and body[n] == '#') n += 1;
    return n <= 6 and (n == body.len or body[n] == ' ' or body[n] == '\t' or body[n] == '\r');
}

/// 分隔线（--- *** ___）和表格的对齐行（|---|:--:|）
fn rule(body: []const u8) bool {
    const t = std.mem.trimEnd(u8, body, " \t\r");
    if (t.len < 3) return false;
    if (std.mem.findNone(u8, t, "-* _") == null and (std.mem.countScalar(u8, t, '-') >= 3 or std.mem.countScalar(u8, t, '*') >= 3 or std.mem.countScalar(u8, t, '_') >= 3)) return true;
    return t[0] == '|' and std.mem.findNone(u8, t, "|-: ") == null;
}

/// 列表符号的长度（含后面的空格）；不是列表项是 0
fn listMarker(body: []const u8) usize {
    if (body.len >= 2 and (body[0] == '-' or body[0] == '*' or body[0] == '+') and body[1] == ' ') return 2;
    var n: usize = 0;
    while (n < body.len and std.ascii.isDigit(body[n])) n += 1;
    if (n > 0 and n + 1 < body.len and (body[n] == '.' or body[n] == ')') and body[n + 1] == ' ') return n + 2;
    return 0;
}

/// 一行里的行内记号：`代码`、[文字](地址) / ![图](地址)、**粗体** / *斜体* / ~~删除~~ 的记号、表格的竖线
fn inlineMarkdown(a: std.mem.Allocator, segs: anytype, code: []const u8, from: usize, to: usize) !void {
    var i = from;
    var plain = from;
    while (i < to) {
        const c = code[i];
        const start = i;
        var pieces: [3]struct { usize, usize, ui.Color } = undefined;
        var n: usize = 0;
        if (c == '`') {
            var ticks: usize = 0;
            while (i + ticks < to and code[i + ticks] == '`') ticks += 1;
            const close = std.mem.findPos(u8, code[0..to], i + ticks, code[i .. i + ticks]) orelse {
                i += ticks;
                continue;
            };
            pieces[0] = .{ start, close + ticks, .code_string };
            n = 1;
        } else if ((c == '[' or (c == '!' and i + 1 < to and code[i + 1] == '[')) and linkEnd(code, i, to) != null) {
            const l = linkEnd(code, i, to).?;
            const open = if (c == '!') i + 2 else i + 1;
            pieces[0] = .{ start, open, .code_punctuation };
            pieces[1] = .{ open, l.text_end, .code_function };
            pieces[2] = .{ l.text_end, l.end, .code_string };
            n = 3;
        } else if (c == '*' or c == '_' or c == '~') {
            var k: usize = 0;
            while (i + k < to and code[i + k] == c) k += 1;
            // _ 在词中间（snake_case）不算；~ 要两个
            const in_word = c == '_' and i > from and std.ascii.isAlphanumeric(code[i - 1]);
            if (!in_word and !(c == '~' and k < 2)) {
                pieces[0] = .{ start, i + k, .code_punctuation };
                n = 1;
            } else {
                i += k;
                continue;
            }
        } else if (c == '|') {
            pieces[0] = .{ start, i + 1, .code_punctuation };
            n = 1;
        } else {
            i += 1;
            continue;
        }
        if (plain < start) try segs.append(a, .{ .start = plain, .end = start, .color = .unset });
        for (pieces[0..n]) |p| try segs.append(a, .{ .start = p[0], .end = p[1], .color = p[2] });
        i = pieces[n - 1][1];
        plain = i;
    }
    if (plain < to) try segs.append(a, .{ .start = plain, .end = to, .color = .unset });
}

/// [文字](地址)：文字的结尾（] 的位置）和整个链接的结尾；不是链接是 null
fn linkEnd(code: []const u8, at: usize, to: usize) ?struct { text_end: usize, end: usize } {
    const open = if (code[at] == '!') at + 1 else at;
    const close = std.mem.findScalarPos(u8, code[0..to], open + 1, ']') orelse return null;
    if (close + 1 >= to or code[close + 1] != '(') return null;
    const paren = std.mem.findScalarPos(u8, code[0..to], close + 2, ')') orelse return null;
    return .{ .text_end = close, .end = paren + 1 };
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
/// 运算符是正文色（同 CodeMirror 的 punctuation）。JSON 的键也是字符串色（同对面），只认 true / false / null。
/// JSX 的标签（`<Button size="sm">`）：尖括号是标点色、标签名 code_tag、属性名 code_attribute，属性里的 `{…}` 按表达式再分词（同对面
/// tagName / attributeName）。只分 [from, to) 这一段（属性里的表达式递归用）
fn clike(a: std.mem.Allocator, segs: anytype, code: []const u8, from: usize, to: usize, json: bool) error{OutOfMemory}!void {
    var i: usize = from;
    // 上一个不是空白的字节：`<` 前面是标识符、数字、`)`、`]` 时是比较或泛型，不是 JSX
    var prev: u8 = 0;
    while (i < to) {
        const start = i;
        const c = code[i];
        const next: u8 = if (i + 1 < to) code[i + 1] else 0;
        var color: ui.Color = .unset;
        if (c == '/' and next == '/') {
            i = std.mem.findScalarPos(u8, code[0..to], i, '\n') orelse to;
            color = .code_comment;
        } else if (c == '/' and next == '*') {
            i = if (std.mem.findPos(u8, code[0..to], i + 2, "*/")) |e| e + 2 else to;
            color = .code_comment;
        } else if (c == '"' or c == '\'' or c == '`') {
            i = stringEnd(code[0..to], i);
            color = .code_string;
        } else if (!json and c == '<' and (std.ascii.isAlphabetic(next) or (next == '/' and i + 2 < to and std.ascii.isAlphabetic(code[i + 2]))) and !(std.ascii.isAlphanumeric(prev) or prev == '_' or prev == '$' or prev == ')' or prev == ']')) {
            i = try jsxTag(a, segs, code, i, to);
            prev = '>';
            continue;
        } else if (std.ascii.isDigit(c) or (c == '.' and std.ascii.isDigit(next))) {
            while (i < to and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_' or code[i] == '.')) i += 1;
            color = .code_number;
        } else if (std.ascii.isAlphabetic(c) or c == '_' or c == '$') {
            while (i < to and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_' or code[i] == '$')) i += 1;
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
        // 「上一个字节」取这一段里最后一个不是空白的（关键字 return 后面可以是 JSX）
        const word = code[start..i];
        if (std.mem.trim(u8, word, " \t\r\n").len > 0) prev = if (color == .code_keyword) '(' else word[word.len - 1];
    }
}

/// 引号串的结尾（跳过转义）：单双引号没关上时到行尾，模板字符串可以跨行
fn stringEnd(code: []const u8, at: usize) usize {
    const q = code[at];
    var i = at + 1;
    while (i < code.len) : (i += 1) {
        const d = code[i];
        if (d == '\\') {
            i += 1;
            continue;
        }
        if (d == q) return i + 1;
        if (d == '\n' and q != '`') return i;
    }
    return code.len;
}

/// 一个 JSX 标签（从 `<` 到 `>`）：`<`、`</`、`>`、`/>` 是标点色，标签名 code_tag，属性名 code_attribute，引号串是字符串，
/// `{…}` 里按表达式分词；返回标签之后的位置
fn jsxTag(a: std.mem.Allocator, segs: anytype, code: []const u8, at: usize, to: usize) error{OutOfMemory}!usize {
    var i = at + 1;
    if (i < to and code[i] == '/') i += 1;
    try segs.append(a, .{ .start = at, .end = i, .color = .code_comment });
    const name_start = i;
    while (i < to and (std.ascii.isAlphanumeric(code[i]) or std.mem.findScalar(u8, "_.:-$", code[i]) != null)) i += 1;
    try segs.append(a, .{ .start = name_start, .end = i, .color = .code_tag });
    while (i < to) {
        const s = i;
        const c = code[i];
        if (c == '>' or (c == '/' and i + 1 < to and code[i + 1] == '>')) {
            i += if (c == '>') 1 else 2;
            try segs.append(a, .{ .start = s, .end = i, .color = .code_comment });
            return i;
        }
        if (std.ascii.isWhitespace(c)) {
            while (i < to and std.ascii.isWhitespace(code[i])) i += 1;
            try segs.append(a, .{ .start = s, .end = i, .color = .unset });
        } else if (std.ascii.isAlphabetic(c) or c == '_' or c == '$') {
            while (i < to and (std.ascii.isAlphanumeric(code[i]) or std.mem.findScalar(u8, "_:-$", code[i]) != null)) i += 1;
            try segs.append(a, .{ .start = s, .end = i, .color = .code_attribute });
        } else if (c == '"' or c == '\'') {
            i = stringEnd(code[0..to], i);
            try segs.append(a, .{ .start = s, .end = i, .color = .code_string });
        } else if (c == '{') {
            // 属性里的表达式：到配对的 }（按嵌套、跳过字符串），里面按普通代码分
            var depth: usize = 0;
            var j = i;
            while (j < to) {
                const d = code[j];
                if (d == '"' or d == '\'' or d == '`') {
                    j = stringEnd(code[0..to], j);
                    continue;
                }
                if (d == '{') depth += 1;
                if (d == '}') {
                    depth -= 1;
                    if (depth == 0) break;
                }
                j += 1;
            }
            try segs.append(a, .{ .start = i, .end = i + 1, .color = .code_comment });
            try clike(a, segs, code, i + 1, j, false);
            if (j < to) try segs.append(a, .{ .start = j, .end = j + 1, .color = .code_comment });
            i = @min(to, j + 1);
        } else {
            i += 1;
            try segs.append(a, .{ .start = s, .end = i, .color = .unset });
        }
    }
    return i;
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

/// 一种语言的关键字、内置类型和常量（代码编辑器的默认补全用）：每组一个切片
pub fn wordSets(lang: Lang) []const []const []const u8 {
    return switch (lang) {
        .typescript => &ts_words,
        .zig => &zig_words,
        .json => &json_words,
        .plain, .markdown => &.{},
    };
}

// 容器级的常量在编译期求值（写在函数里的 &.{ keys() } 是栈上的临时数组，返回后就悬空）
const ts_words = [_][]const []const u8{ js_keywords.keys(), js_types.keys(), js_constants.keys() };
const zig_words = [_][]const []const u8{ std.zig.Token.keywords.keys(), primitive_types.keys(), constants.keys() };
const json_words = [_][]const []const u8{constants.keys()};

fn colorOf(tag: std.zig.Token.Tag, text: []const u8, next: ?std.zig.Token.Tag) ui.Color {
    return switch (tag) {
        .string_literal, .multiline_string_literal_line, .char_literal => .code_string,
        .number_literal => .code_number,
        .builtin => .code_builtin,
        .doc_comment, .container_doc_comment => .code_doc_comment,
        .identifier => if (next == .l_paren)
            .code_function
        else if (constants.has(text))
            .code_constant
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

test "高亮：Markdown 的标题、列表符号、行内代码、链接、表格竖线；代码围栏里的 zig 按 Zig 高亮，不认得的语言是字符串色" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const src =
        \\# 标题
        \\- 看 `zig build` 和 [文档](docs/a.md)
        \\| a | b |
        \\|---|---|
        \\```zig
        \\const x = 1;
        \\```
        \\```text
        \\const y
        \\```
        \\snake_case 和 **粗**
    ;
    const lines = try highlight(arena.allocator(), src, .markdown);
    try testing.expectEqual(@as(usize, 11), lines.len);
    const Find = struct {
        fn color(line: []const Seg, text: []const u8) ?ui.Color {
            for (line) |s| if (std.mem.find(u8, s.text, text) != null) return s.color;
            return null;
        }
    };
    try testing.expectEqual(ui.Color.code_keyword, Find.color(lines[0], "标题").?);
    try testing.expectEqual(ui.Color.code_keyword, Find.color(lines[1], "-").?);
    try testing.expectEqual(ui.Color.code_string, Find.color(lines[1], "zig build").?);
    try testing.expectEqual(ui.Color.code_function, Find.color(lines[1], "文档").?);
    try testing.expectEqual(ui.Color.code_string, Find.color(lines[1], "docs/a.md").?);
    try testing.expectEqual(ui.Color.code_punctuation, Find.color(lines[2], "|").?);
    try testing.expectEqual(ui.Color.code_punctuation, Find.color(lines[3], "|---|").?);
    try testing.expectEqual(ui.Color.code_type, Find.color(lines[4], "zig").?);
    try testing.expectEqual(ui.Color.code_keyword, Find.color(lines[5], "const").?);
    try testing.expectEqual(ui.Color.code_number, Find.color(lines[5], "1").?);
    try testing.expectEqual(ui.Color.code_string, Find.color(lines[8], "const y").?);
    try testing.expectEqual(ui.Color.unset, Find.color(lines[10], "snake_case").?);
    try testing.expectEqual(ui.Color.code_punctuation, Find.color(lines[10], "**").?);
}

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

test "高亮 JSX：标签名 code_tag、属性名 code_attribute、尖括号标点色、属性里的表达式照常分词；比较和泛型不是标签" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const lines = try highlight(arena.allocator(), "return <Button size=\"sm\" onClick={() => save(1)}>保存</Button>;\nconst ok = a < b;\nlet xs: Array<Item> = [];", .typescript);
    const Find = struct {
        fn color(l: []const Seg, text: []const u8) ui.Color {
            for (l) |s| if (std.mem.eql(u8, std.mem.trim(u8, s.text, " "), text)) return s.color;
            return .unset;
        }
    };
    try testing.expectEqual(ui.Color.code_tag, Find.color(lines[0], "Button"));
    try testing.expectEqual(ui.Color.code_attribute, Find.color(lines[0], "size"));
    try testing.expectEqual(ui.Color.code_attribute, Find.color(lines[0], "onClick"));
    try testing.expectEqual(ui.Color.code_string, Find.color(lines[0], "\"sm\""));
    try testing.expectEqual(ui.Color.code_function, Find.color(lines[0], "save"));
    try testing.expectEqual(ui.Color.code_comment, Find.color(lines[0], "</"));
    // a < b 和 Array<Item> 里没有标签色
    for (lines[1..]) |l| for (l) |s| try testing.expect(s.color != .code_tag);
}

const Demo = struct {
    fn build(g: *Gui, _: *Demo) void {
        g.codeBlock("const a = 1;\nconst b = 2;", .{ .lang = .zig });
    }
};

const test_theme: kit.Theme = .{};

test "代码块：标题栏里放复制按钮、行号、强调和 diff 行的底色、超过 max_lines 折叠并能展开、自动换行" {
    const D = struct {
        wrap: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            g.codeBlock("a\nb\nc\nd\ne\nf\n", .{ .title = "main.ts", .line_numbers = true, .highlight_lines = "2", .added_lines = "3-4", .removed_lines = "5, x, 9", .max_lines = 4 });
            if (d.wrap) g.codeBlock("const words = alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon phi chi psi omega;", .{ .wrap = true, .copyable = false });
        }
    };
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 600 });
    try h.frame();
    // 标题栏：标题和复制按钮在同一行，代码区里没有复制按钮
    const title = try h.get(.{ .component = "code_block", .part = "title", .text = "main.ts" });
    const copy = try h.get(.{ .component = "button", .part = "root" });
    try testing.expectApproxEqAbs(title.box.y + title.box.h / 2, copy.box.y + copy.box.h / 2, 1);
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "button", .part = "root" }));
    // 六行都建了、行号从 1 起；底色按标记（写错的一段和超出的行跳过）
    const rows = try h.all(.{ .component = "code_block", .part = "line" });
    try testing.expectEqual(@as(usize, 6), rows.len);
    const want = [_]ui.Color{ .unset, .fill, .code_inserted, .code_inserted, .code_deleted, .unset };
    for (rows, want) |r, c| try testing.expectEqual(c, r.node.props.look.background);
    try testing.expect(h.find(.{ .component = "code_block", .part = "number", .text = "6" }) != null);
    // 折叠：代码区限高（不到六行），按钮“展开全部”；点了展开、按钮变“收起”、箭头翻转
    const pre = try h.get(.{ .component = "code_block", .part = "pre" });
    const line_h = rows[0].box.h;
    try testing.expect(pre.box.h < line_h * 5.5);
    try h.click(.{ .component = "code_block", .part = "expand" });
    try h.frame();
    const open = try h.get(.{ .component = "code_block", .part = "expand" });
    try testing.expectEqual(ui.Tri.yes, open.node.props.a11y.expanded);
    try testing.expect(h.find(.{ .component = "code_block", .part = "expand_label", .text = "收起" }) != null);
    try testing.expect((try h.get(.{ .component = "code_block", .part = "pre" })).box.h > line_h * 6);
    // 自动换行：一行很长的代码折成好几行，不超出容器
    d.wrap = true;
    try h.frame();
    try h.frame();
    const para = (try h.all(.{ .component = "code_block", .part = "code" }))[6];
    try testing.expect(para.box.h > line_h * 2);
    try testing.expect(para.box.w <= 400);
}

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

test "代码块：横向滚动时短行的底色铺到最长的行；短代码的行铺满 pre；复制按钮留 md + control（3em）" {
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .fill } });
            defer col.end();
            g.codeBlock("a\nconst long_name = some_function(first_argument, second_argument, third_argument);", .{ .highlight_lines = "1" });
            g.codeBlock("x", .{ .copyable = false });
        }
    };
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 300, .height = 300 });
    try h.frame();
    const rows = try h.all(.{ .component = "code_block", .part = "line" });
    const pres = try h.all(.{ .component = "code_block", .part = "pre" });
    const lists = try h.all(.{ .component = "code_block", .part = "lines" });
    // 第一块：两行一样宽，比视口宽（长行撑开），强调的短行底色跟着铺满
    try testing.expectApproxEqAbs(rows[0].box.w, rows[1].box.w, 0.5);
    try testing.expect(rows[0].box.w > pres[0].box.w);
    try testing.expectEqual(ui.Color.fill, rows[0].node.props.look.background);
    // 第二块：短代码的行宽是 pre 的内容宽
    try testing.expectApproxEqAbs(pres[1].box.w, lists[1].box.w, 0.5);
    try testing.expectApproxEqAbs(lists[1].box.w, rows[2].box.w, 0.5);
    // 复制按钮留的位置：3 × 代码字号
    try testing.expectEqual(@as(?f32, 3), pres[0].node.props.raw.padding_right_em);
}
