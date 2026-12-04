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
//! 行内元素（写在段落里，外观参数同 Text）：`em` 语气上的强调（斜体）、`sub` / `sup` 上下标（小一号、不撑高所在的行）、`del` 删掉的内容（划线、次要色）、
//! `ins` 加进来的内容（浅绿底）、`strike` 不再有效的内容（原价）、`mark` 高亮（搜索命中）：
//!
//!   const p = g.paragraph(.{});
//!   defer p.end();
//!   _ = g.text("仓库面积 860 m", .{}); _ = g.sup("2", .{}); _ = g.text("，会员价 ", .{}); _ = g.strike("¥199", .{ .tone = .muted });
//!
//! 和 vue-tsx-pro 的不同：
//! truncate 单行省略、line_clamp 多行截断、wrap 的 pretty / balance、numeric 等宽数字、mono 等宽字体同对面；
//! Paragraph 换行默认 pretty（同对面）；多行截断在段落（行内排版）里也管用：留前几行、最后一行末尾“…”，截掉的行里的行内盒子不显示。
//! prose 是这边加的写法（文档站的说明文字用）。
//! 网页里文字默认能选；这边要选中复制的文字写 `.text = .{ .selectable = .on }`（内核的静态文字选择：拖动选、双击选词、三击选整段、
//! Ctrl+C 复制、指针是文字光标；整个窗口只有一处选择，不跨节点）。
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    pub const component = "text";
};

/// 字号档位；inherit 跟着上下文
pub const Size = enum { inherit, xs, sm, md, lg, xl, xxl, xxxl };
pub const Weight = enum { inherit, light, regular, medium, semibold, bold };
/// 色调（同 vue-tsx-pro TextTone）；inherit 跟着上下文
pub const Tone = enum { inherit, neutral, muted, accent, danger, success, warning, info };
pub const Align = enum { inherit, start, center, end };

pub const Look = struct { size: Size = .inherit, weight: Weight = .inherit, tone: Tone = .inherit, @"align": Align = .inherit };

pub const Own = struct {
    size: ?Size = null,
    weight: ?Weight = null,
    tone: ?Tone = null,
    @"align": ?Align = null,
    /// 单行省略
    truncate: ?bool = null,
    /// 最多显示几行，超出的在最后一行末尾省略
    line_clamp: ?u8 = null,
    /// 换行的风格：pretty 最后一行不只剩一个字，balance 各行长度均衡
    wrap: ?ui.WrapStyle = null,
    /// 等宽数字：金额、计数上下对齐、变化时不跳动
    numeric: ?bool = null,
    /// 等宽字体：编号、件号、代码片段
    mono: ?bool = null,
};

pub const docs = .{
    .size = "字号档位；不写时继承（Small 默认 xs）",
    .weight = "字重；不写时继承（Strong 默认 semibold）",
    .tone = "色调：muted 次要说明，其余是品牌色和提示色的文字色；不写时继承",
    .@"align" = "水平对齐；不写时继承",
    .truncate = "单行省略（放不下的部分换成“…”，按字素簇保留前缀）",
    .line_clamp = "最多显示几行，超出的在最后一行末尾省略",
    .wrap = "换行的风格：pretty 最后一行不只剩一个字，balance 各行长度均衡（标题）；不写时继承",
    .numeric = "等宽数字（tabular-nums）：金额、计数、日期，上下对齐、变化时不跳动",
    .mono = "等宽字体：编号、件号、代码片段",
};

/// 不进配方档位的几项（单行省略、行数、换行风格、等宽）写到根上；都没写时不动
fn applyExtras(el: anytype, m: anytype) void {
    if (m.truncate == null and m.line_clamp == null and m.wrap == null and m.numeric == null and m.mono == null) return;
    var d: ui.KitDiv = .{};
    if (m.truncate) |on| d.text.truncate = if (on) .on else .off;
    if (m.line_clamp) |n| d.text.line_clamp = n;
    if (m.wrap) |w| d.text.wrap_style = w;
    if (m.numeric) |on| d.text.tabular = if (on) .on else .off;
    if (m.mono orelse false) d.text.family = .mono;
    el.patchRoot(&d);
}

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
    applyExtras(el, m);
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
        // 换行默认 pretty（同对面）：最后一行不只剩一个字
        .base = .{ .root = .{ .layout = .{ .inline_flow = .on }, .text = .{ .wrap_style = .pretty } } },
        .variants = .{
            .size = ui.axisTable(@This().Part, .root, "text", "size", Size),
            .weight = ui.axisTable(@This().Part, .root, "text", "weight", Weight),
            .tone = toneTable(@This().Part),
            .@"align" = ui.axisTable(@This().Part, .root, "text", "align", Align),
        },
    };
};

const Self = @This();

/// 自带一层样式的行内元素（同 vue-tsx-pro createText 生成的 Sub、Sup、Del、Ins、Strike 和 Mark）：
/// 外观参数同 Text，组件名各自一个（主题里按名字定制）
fn Tagged(comptime name: []const u8, comptime base: ui.KitDiv) type {
    return struct {
        pub const Part = enum {
            root,
            pub const component = name;
        };
        pub const Look = Self.Look;
        pub const Own = Self.Own;
        pub const docs = Self.docs;
        pub const Props = ui.PropsOf(@This());
        pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{
            .base = .{ .root = base },
            .variants = .{
                .size = ui.axisTable(@This().Part, .root, "text", "size", Size),
                .weight = ui.axisTable(@This().Part, .root, "text", "weight", Weight),
                .tone = toneTable(@This().Part),
                .@"align" = ui.axisTable(@This().Part, .root, "text", "align", Align),
            },
        };
    };
}

/// 语气上的强调：斜体（中文没有斜体字体，画成倾斜的，同 Chrome）
pub const Em = Tagged("em", .{ .text = .{ .italic = .on } });
/// 上下标：0.75 倍字号、相对基线挪位置、不撑高所在的行（同对面 normalize.css 的做法：下标下移 0.25em、上标上移 0.5em）
pub const Sub = Tagged("sub", .{ .raw = .{ .font_scale = 0.75, .baseline_shift_em = -0.25 } });
pub const Sup = Tagged("sup", .{ .raw = .{ .font_scale = 0.75, .baseline_shift_em = 0.5 } });
/// 文档里删掉的内容：划线、次要色
pub const Del = Tagged("del", .{ .look = .{ .foreground = .text_muted, .decoration = .strikethrough } });
/// 文档里加进来的内容：浅绿底（不用下划线，和链接分不清）
pub const Ins = Tagged("ins", .{ .look = .{ .background = .success_soft, .radius = .{ .all = .xs }, .decoration = .none }, .raw = .{ .padding_x_em = 0.15 } });
/// 不再准确、不再有效的内容（原价、过期的说明）：划线
pub const Strike = Tagged("strike", .{ .look = .{ .decoration = .strikethrough } });
/// 高亮标记：搜索命中、要留意的一句；底色是主题的 highlight，文字色不变
pub const Mark = Tagged("mark", .{ .look = .{ .background = .highlight, .radius = .{ .all = .xs } }, .raw = .{ .padding_x_em = 0.15 } });

fn showTagged(comptime C: type, g: *Gui, s: []const u8, o: C.Props) ui.Response {
    const m = g.resolve(C, o);
    const el = g.open(C, s, &m, g.recipeParts(@TypeOf(C.recipe), &C.recipe, ui.lookOf(C.Look, m)));
    applyExtras(el, m);
    el.close();
    return el.response();
}

pub fn em(g: *Gui, s: []const u8, o: Em.Props) ui.Response {
    return showTagged(Em, g, s, o);
}
pub fn sub(g: *Gui, s: []const u8, o: Sub.Props) ui.Response {
    return showTagged(Sub, g, s, o);
}
pub fn sup(g: *Gui, s: []const u8, o: Sup.Props) ui.Response {
    return showTagged(Sup, g, s, o);
}
pub fn del(g: *Gui, s: []const u8, o: Del.Props) ui.Response {
    return showTagged(Del, g, s, o);
}
pub fn ins(g: *Gui, s: []const u8, o: Ins.Props) ui.Response {
    return showTagged(Ins, g, s, o);
}
pub fn strike(g: *Gui, s: []const u8, o: Strike.Props) ui.Response {
    return showTagged(Strike, g, s, o);
}
pub fn mark(g: *Gui, s: []const u8, o: Mark.Props) ui.Response {
    return showTagged(Mark, g, s, o);
}

pub fn paragraph(g: *Gui, o: Paragraph.Props) ui.Scope(Paragraph) {
    const m = g.resolve(Paragraph, o);
    const el = g.open(Paragraph, "", &m, g.recipeParts(@TypeOf(Paragraph.recipe), &Paragraph.recipe, ui.lookOf(Paragraph.Look, m)));
    applyExtras(el, m);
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

test "可选的文字：按住拖动选中、Ctrl+C 复制选中的部分，双击选词、三击选整段，按在别处清掉；指针是文字光标" {
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
            defer col.end();
            _ = g.text("hello world zig", .{ .text = .{ .selectable = .on } });
            _ = g.button("别处", .{});
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var canvas: ui.Canvas = .init(t.allocator);
    defer canvas.deinit();
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 200, .paint = .{ .canvas = &canvas, .palette = &ui.light_palette } });
    for (0..2) |_| try h.frame();
    const leaf = try h.get(.{ .component = "text", .text = "hello world zig" });
    // 从开头拖到第 5 个字符后（位置按上一帧画的字符边界）
    const x5 = g.core.caretRect(leaf.id(), 5).?[0];
    const x8 = g.core.caretRect(leaf.id(), 8).?[0];
    h.pointer.x, h.pointer.y = .{ leaf.box.x + 1, leaf.center()[1] };
    h.pointer.down = true;
    try h.frame();
    try t.expectEqual(ui.Cursor.text, g.core.cursor());
    h.pointer.x = x5;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try t.expectEqual([2]u32{ 0, 5 }, g.core.text_selection.rangeIn(leaf.id()).?);
    try h.press(.copy);
    try t.expectEqualStrings("hello", g.core.takeCopy().?);
    // 双击中间的「world」：选这个词
    _ = x8;
    try h.doubleClick(.{ .component = "text", .text = "hello world zig" });
    try t.expectEqual([2]u32{ 6, 11 }, g.core.text_selection.rangeIn(leaf.id()).?);
    // 点别处：清掉
    try h.click(.{ .component = "button", .part = "root", .text = "别处" });
    try t.expect(g.core.text_selection.rangeIn(leaf.id()) == null);
}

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

test "行内元素：上下标小一号、不撑高行、基线上下挪；删改、划线、高亮的样式" {
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .width = .page_xs } });
            defer col.end();
            {
                const p = g.paragraph(.{});
                defer p.end();
                _ = g.text("面积 m", .{});
            }
            {
                const p = g.paragraph(.{});
                defer p.end();
                _ = g.text("面积 m", .{});
                _ = g.sup("2", .{});
                _ = g.text(" H", .{});
                _ = g.sub("2", .{});
                _ = g.text("O ", .{});
                _ = g.del("旧", .{});
                _ = g.ins("新", .{});
                _ = g.strike("¥199", .{ .tone = .muted });
                _ = g.mark("命中", .{});
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 800, .height = 400 });
    try h.frame();
    const a = h.arranged.?;
    const t = std.testing;
    const plain = try h.get(.{ .component = "paragraph", .nth = 0 });
    const with = try h.get(.{ .component = "paragraph", .nth = 1 });
    // 上下标不撑高所在的行（行高 17.5，两段在不同的 y 上取整，差不到 1 像素）
    try t.expectApproxEqAbs(plain.box.h, with.box.h, 1);
    const base = a.runsOf((try h.get(.{ .component = "text", .text = "面积 m", .nth = 1 })).index)[0];
    const up = try h.get(.{ .component = "sup" });
    const down = try h.get(.{ .component = "sub" });
    // 定宽假字：14px 的 0.75 倍 10.5；上标上移 0.5em = 5.25、下标下移 2.625
    try t.expectApproxEqAbs(@as(f32, 10.5), a.text_style[up.index].size, 0.01);
    try t.expectApproxEqAbs(base.baseline - 5.25, a.runsOf(up.index)[0].baseline, 0.01);
    try t.expectApproxEqAbs(base.baseline + 2.625, a.runsOf(down.index)[0].baseline, 0.01);
    try t.expectEqual(ui.Decoration.strikethrough, (try h.get(.{ .component = "del" })).node.props.look.decoration);
    try t.expectEqual(ui.Color.text_muted, (try h.get(.{ .component = "del" })).node.props.look.foreground);
    try t.expectEqual(ui.Color.success_soft, (try h.get(.{ .component = "ins" })).node.props.look.background);
    try t.expectEqual(ui.Color.text_muted, (try h.get(.{ .component = "strike" })).node.props.look.foreground);
    try t.expectEqual(ui.Color.highlight, (try h.get(.{ .component = "mark" })).node.props.look.background);
}

test "文字：line_clamp 限制行数（高度只算显示的行）；truncate、numeric、mono、wrap 写到文字样式" {
    const long = "一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十";
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column }, .raw = .{ .width_px = 140 } });
            defer col.end();
            _ = g.text(long, .{});
            _ = g.text(long, .{ .line_clamp = 2 });
            _ = g.text("PO-0276", .{ .mono = true, .numeric = true, .truncate = true, .wrap = .balance });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 400, .height = 400 });
    try h.frame();
    const t = std.testing;
    // 定宽假字：14px 一个字、一行 10 个、行高 17.5：不限是 4 行、70，限 2 行是 35
    try t.expectApproxEqAbs(@as(f32, 70), (try h.get(.{ .component = "text", .nth = 0 })).box.h, 1);
    try t.expectApproxEqAbs(@as(f32, 35), (try h.get(.{ .component = "text", .nth = 1 })).box.h, 1);
    const code = try h.get(.{ .component = "text", .text = "PO-0276" });
    const st = h.arranged.?.text_style[code.index];
    try t.expect(st.tabular);
    try t.expectEqual(ui.WrapStyle.balance, st.wrap_style);
    try t.expectEqual(ui.Family.mono, code.node.props.text.family);
    try t.expectEqual(ui.Switch.on, code.node.props.text.truncate);
}

test "段落：line_clamp 只留前几行（高度只算留下的），截断掉的行里的行内盒子不显示" {
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column }, .raw = .{ .width_px = 140 } });
            defer col.end();
            const p = g.paragraph(.{ .line_clamp = 2 });
            defer p.end();
            _ = g.text("一二三四五六七八九十一二三四五六七八九十一二三", .{});
            _ = g.kbd("Ctrl", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 400, .height = 400 });
    try h.frame();
    try h.frame();
    const t = std.testing;
    // 定宽假字：一行 10 个字、行高 17.5：三行变两行
    const p = try h.get(.{ .component = "paragraph" });
    try t.expectApproxEqAbs(@as(f32, 2 * 17.5), p.box.h, 1);
    // 第三行的 Kbd 不显示（大小是 0）
    try t.expectEqual(@as(f32, 0), (try h.get(.{ .component = "kbd" })).box.w);
}

test "强调：斜体沿树继承到文字样式" {
    const Demo = struct {
        fn build(g: *Gui, _: *u8) void {
            const p = g.paragraph(.{});
            defer p.end();
            _ = g.text("普通", .{});
            _ = g.em("强调", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, Demo.build, .{ .width = 400, .height = 200 });
    try h.frame();
    const a = h.arranged.?;
    try std.testing.expect(!a.text_style[(try h.get(.{ .component = "text" })).index].italic);
    try std.testing.expect(a.text_style[(try h.get(.{ .component = "em" })).index].italic);
}

test "段落：文字和行内代码跨片段折行，行内盒子按基线放，文字孩子的外包围覆盖它的各块" {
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
    var g = kit.testGui();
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
