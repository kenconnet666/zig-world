//! 正文文字：字号、字重、色调、对齐。对照 vue-tsx-pro base/Text（Text、Strong、Small、Paragraph 由同一套生成）。
//! 不写的属性都继承上下文；Strong 默认 semibold、Small 默认 xs。
//!
//!   _ = g.text("资源加载完成", .{ .tone = .muted, .size = .sm });
//!   _ = g.strong("¥149", .{});
//!   _ = g.small("© 2026", .{});
//!
//!   const p = g.paragraph(.{});          // 段落：里面的文字、行内代码、Kbd、Badge 排成一行一行（跨片段折行、按基线对齐）
//!   defer p.end();
//!   _ = g.text("运行 ", .{}); g.code("zig build", .{}); _ = g.text(" 编译。", .{});
//!
//!   g.prose("运行 `zig build` 编译，**不要**用安装步骤。", .{});   // 同上，用简单标记写：`行内代码`、**加粗**
//!
//! 和 vue-tsx-pro 的不同：Paragraph 不默认 text-wrap: pretty（等整形）；没有 Em / Sub / Sup / Del / Ins（编辑器用不上，用到再加）；
//! truncate、lineClamp、numeric 等文字整形做好再接（属性里已有位置：text.truncate / tabular）。prose 是这边加的写法（文档站的说明文字用）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    pub const component = "text";
};

/// 字号档位；inherit 跟着上下文
pub const Size = enum { inherit, xs, sm, md, lg, xl, xxl, xxxl };
pub const Weight = enum { inherit, regular, medium, semibold, bold };
/// 色调（同 vue-tsx-pro TextTone）；inherit 跟着上下文
pub const Tone = enum { inherit, neutral, muted, accent, danger, success, warning, info };
pub const Align = enum { inherit, start, center, end };

pub const Look = struct { size: Size = .inherit, weight: Weight = .inherit, tone: Tone = .inherit, @"align": Align = .inherit };

pub const Own = struct {
    size: ?Size = null,
    weight: ?Weight = null,
    tone: ?Tone = null,
    @"align": ?Align = null,
};

pub const docs = .{
    .size = "字号档位；不写时继承（Small 默认 xs）",
    .weight = "字重；不写时继承（Strong 默认 semibold）",
    .tone = "色调：muted 次要说明，其余是品牌色和提示色的文字色；不写时继承",
    .@"align" = "水平对齐；不写时继承",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .weight = ui.axisTable(Part, .root, "text", "weight", Weight),
        .tone = toneTable(Part),
        .@"align" = ui.axisTable(Part, .root, "text", "align", Align),
    },
};

/// 色调 → 根的文字色（Text、Heading 共用）
pub fn toneTable(comptime P: type) std.enums.EnumFieldStruct(Tone, ui.PartDivs(P), .{}) {
    const T = ui.PartDivs(P);
    const one = struct {
        fn f(c: ui.Color) T {
            var ps: T = .{};
            ps.root.look.foreground = c;
            return ps;
        }
    }.f;
    return .{ .neutral = one(.text), .muted = one(.text_muted), .accent = one(.accent_text), .danger = one(.danger_text), .success = one(.success_text), .warning = one(.warning_text), .info = one(.info_text) };
}

const std = @import("std");

fn show(g: *Gui, s: []const u8, o: Props, comptime defaults: Look) ui.Response {
    const m = g.resolve(@This(), o);
    var look = ui.lookOf(Look, m);
    if (m.size == null) look.size = defaults.size;
    if (m.weight == null) look.weight = defaults.weight;
    const el = g.open(@This(), s, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.close();
    return el.response();
}

/// 文字：不加任何默认样式，全部继承上下文
pub fn text(g: *Gui, s: []const u8, o: Props) ui.Response {
    return show(g, s, o, .{});
}

/// 重要的内容：默认字重 semibold
pub fn strong(g: *Gui, s: []const u8, o: Props) ui.Response {
    return show(g, s, o, .{ .weight = .semibold });
}

/// 附注、版权、细则：默认字号 xs
pub fn small(g: *Gui, s: []const u8, o: Props) ui.Response {
    return show(g, s, o, .{ .size = .xs });
}

/// 段落：孩子按行内排（内核的 layout.inline_flow，见 ui/inline_flow.zig）；外观参数同 Text（设在段落上，孩子继承）
pub const Paragraph = struct {
    pub const Part = enum {
        root,
        pub const component = "paragraph";
    };
    pub const Look = Self.Look;
    pub const Own = Self.Own;
    pub const docs = Self.docs;
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{
        .base = .{ .root = .{ .layout = .{ .inline_flow = .on } } },
        .variants = .{
            .size = ui.axisTable(@This().Part, .root, "text", "size", Size),
            .weight = ui.axisTable(@This().Part, .root, "text", "weight", Weight),
            .tone = toneTable(@This().Part),
            .@"align" = ui.axisTable(@This().Part, .root, "text", "align", Align),
        },
    };
};

const Self = @This();

pub fn paragraph(g: *Gui, o: Paragraph.Props) ui.Scope(Paragraph) {
    const m = g.resolve(Paragraph, o);
    const el = g.open(Paragraph, "", &m, g.recipeParts(@TypeOf(Paragraph.recipe), &Paragraph.recipe, ui.lookOf(Paragraph.Look, m)));
    return el.scope();
}

/// 用简单标记写的段落：`行内代码`、**加粗**，其余是文字（没配对的标记照原样显示）。文字借用 markup，这一帧里要一直有效
pub fn prose(g: *Gui, markup: []const u8, o: Paragraph.Props) void {
    const p = paragraph(g, o);
    defer p.end();
    var it: ProseIterator = .{ .s = markup };
    while (it.next()) |span| switch (span.kind) {
        .text => _ = text(g, span.text, .{}),
        .code => @import("code.zig").code(g, span.text, .{}),
        .strong => _ = strong(g, span.text, .{}),
    };
}

/// 标记拆成片段：`code`、**strong**、其余文字
pub const ProseIterator = struct {
    s: []const u8,
    i: usize = 0,

    pub const Span = struct { kind: enum { text, code, strong }, text: []const u8 };

    pub fn next(it: *ProseIterator) ?Span {
        if (it.i >= it.s.len) return null;
        const rest = it.s[it.i..];
        if (rest[0] == '`') if (std.mem.findScalarPos(u8, rest, 1, '`')) |e| {
            it.i += e + 1;
            return .{ .kind = .code, .text = rest[1..e] };
        };
        if (std.mem.startsWith(u8, rest, "**")) if (std.mem.findPos(u8, rest, 2, "**")) |e| {
            it.i += e + 2;
            return .{ .kind = .strong, .text = rest[2..e] };
        };
        // 文字到下一个能配对的标记为止（单独的 ` 或 ** 也算文字）
        var j: usize = 1;
        while (j < rest.len) : (j += 1) {
            if (rest[j] == '`' and std.mem.findScalarPos(u8, rest, j + 1, '`') != null) break;
            if (std.mem.startsWith(u8, rest[j..], "**") and std.mem.findPos(u8, rest, j + 2, "**") != null) break;
        }
        it.i += j;
        return .{ .kind = .text, .text = rest[0..j] };
    }
};

test "简单标记：行内代码、加粗、没配对的照原样" {
    var it: ProseIterator = .{ .s = "运行 `zig build`，**别**用 ` 和 **x" };
    const s1 = it.next().?;
    try std.testing.expectEqualStrings("运行 ", s1.text);
    const s2 = it.next().?;
    try std.testing.expect(s2.kind == .code);
    try std.testing.expectEqualStrings("zig build", s2.text);
    try std.testing.expectEqualStrings("，", it.next().?.text);
    const s4 = it.next().?;
    try std.testing.expect(s4.kind == .strong);
    try std.testing.expectEqualStrings("别", s4.text);
    const s5 = it.next().?;
    try std.testing.expect(s5.kind == .text);
    try std.testing.expectEqualStrings("用 ` 和 **x", s5.text);
    try std.testing.expect(it.next() == null);
}

test "段落：文字和行内代码跨片段折行，行内盒子按基线放，文字孩子的外包围覆盖它的各块" {
    const kit = @import("../root.zig");
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const box = g.flex(.{ .layout = .{ .direction = .column, .width = .page_xs } });
            defer box.end();
            const p = g.paragraph(.{ .size = .md });
            defer p.end();
            // 定宽假字：md 14px，ASCII 7px、中文 14px
            _ = g.text("一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十一二三四五 ", .{});
            g.code("abcdefgh", .{});
            _ = g.text(" 尾巴", .{});
            g.kbd("K", .{});
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 800, .height = 400 });
    try h.frame();
    const a = h.arranged.?;
    const para = try h.get(.{ .component = "paragraph" });
    const first = try h.get(.{ .component = "text", .nth = 0 });
    const code_node = try h.get(.{ .component = "code" });
    // 480px 宽、一行放 34 个中文：第一段文字折成两行
    try std.testing.expectEqual(@as(usize, 2), a.runsOf(first.index).len);
    // 行内代码接在第二行后面，和第一段的第二块在同一行
    const code_runs = a.runsOf(code_node.index);
    try std.testing.expect(code_runs.len >= 1);
    try std.testing.expectEqual(a.runsOf(first.index)[1].baseline, code_runs[0].baseline);
    // Kbd 是盒子：在段落里，和最后一行的文字同一条基线
    const key = try h.get(.{ .component = "kbd" });
    try std.testing.expect(key.box.x > para.box.x);
    try std.testing.expect(key.box.y >= para.box.y);
    try std.testing.expect(para.box.h > 30);
}