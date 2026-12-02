//! 简单的文字后端（临时实现：没有整形、UAX #14 换行和双向）。用户定移植 harfrust，2026-12-02 定组件库这轮修正后就做、整个移完，
//! 做完换掉这个文件（见 docs/design/text.md）。
//! 逐码点按回退链选字体、按字形前进宽度排；按 line_break.zig 的换行机会贪心换行（和行内排版一致）；
//! 字形轮廓第一次画时加进画布的路径库（Slug），之后每帧直接引用。
//!
//! 字重和字体：每种字重档（常规 / medium / 半粗 / 粗）和等宽各一条回退链（`text.uiChain`），用的是系统的静态字体文件，
//! 每个家族取最接近的字重（同 Chrome 在 Windows 上的 DirectWrite，量过），和 Chrome 显示 vue-tsx-pro 时一致。
//! 一行里的字共用链首字体的基线（同浏览器：行框按元素的首选字体算，回退字体的字形落在同一条基线上）。
//!
//! 还没做的（等整形一起做）：字距和连字、彩色表情（按单色轮廓画）、双向文字、比例的亚像素定位和提示（hinting）。
const std = @import("std");
const text = @import("text");
const gfx2d = @import("gfx2d");
const arrange = @import("arrange.zig");
const lt = @import("layout/root.zig").types;
const line_break = @import("line_break.zig");

const TextStyle = arrange.TextStyle;

/// 用哪条回退链：界面字体的四档字重、等宽
const Slot = enum(u3) {
    regular,
    medium,
    semibold,
    bold,
    mono,

    fn of(style: TextStyle) Slot {
        if (style.family == .mono) return .mono;
        const css: u16 = switch (style.weight) {
            .unset, .regular => 400,
            .medium => 500,
            .semibold => 600,
            .bold => 700,
        };
        return switch (text.uiWeight(css)) {
            .regular => .regular,
            .medium => .medium,
            .semibold => .semibold,
            .bold => .bold,
        };
    }
};

const PickKey = struct { cp: u21, slot: Slot };
const GlyphKey = struct { face: text.FaceId, glyph: u16 };
const Glyph = struct {
    /// 轮廓在画布路径库里的 id（空字形没有）；还没加进去时 loaded 为 false
    outline: ?gfx2d.OutlineId = null,
    loaded: bool = false,
    /// 加进去时路径库的代数：路径库超预算清空过（代数变了）就重新加
    generation: u32 = 0,
    /// 前进宽度占 em 的比例
    advance_em: f32,
};

/// 两个内置量宽实现逐码点累加。调用方换掉量宽函数时，沿用它测得的完整前缀，保留连字与字距调整。
pub fn hasIndependentAdvances(backend: arrange.TextBackend) bool {
    return backend.width_fn == SimpleText.widthFn or backend.width_fn == @import("headless.zig").FixedText.width;
}

pub const SimpleText = struct {
    gpa: std.mem.Allocator,
    library: *text.Library,
    /// 每种字重档和等宽各一条回退链（按 Slot 的顺序）
    chains: [5]text.Chain,
    /// 画字形用的画布（它的路径库存着字形轮廓）
    canvas: *gfx2d.Canvas,
    /// 字形表只追加。下标在扩容后仍有效，不同回退链选到同一字形时共用一份轮廓。
    picks: std.AutoHashMapUnmanaged(PickKey, u32) = .empty,
    glyphs: std.AutoArrayHashMapUnmanaged(GlyphKey, Glyph) = .empty,
    /// 已选字体的 head 全局字形边界（em）。保留越过前进宽度的字形和附加符号。
    min_x_em: f32 = 0,
    max_x_em: f32 = 0,
    min_y_em: f32 = 0,
    max_y_em: f32 = 0,
    builder: gfx2d.path.Builder,

    /// 登记各条回退链：`resolver.find(file)` 把文件名换成完整路径（`platform.FontList` 就是），字体用到才打开
    pub fn init(gpa: std.mem.Allocator, library: *text.Library, resolver: anytype, canvas: *gfx2d.Canvas) error{OutOfMemory}!SimpleText {
        var chains: [5]text.Chain = undefined;
        var made: usize = 0;
        errdefer for (chains[0..made]) |*c| c.deinit(gpa);
        inline for (.{ text.uiChain(.regular), text.uiChain(.medium), text.uiChain(.semibold), text.uiChain(.bold), &text.default_mono_chain }, 0..) |entries, i| {
            chains[i] = try library.addChain(gpa, entries, resolver);
            made += 1;
        }
        return .{ .gpa = gpa, .library = library, .chains = chains, .canvas = canvas, .builder = .init(gpa, 0.5) };
    }

    pub fn deinit(s: *SimpleText) void {
        for (&s.chains) |*c| c.deinit(s.gpa);
        s.picks.deinit(s.gpa);
        s.glyphs.deinit(s.gpa);
        s.builder.deinit();
    }

    pub fn backend(s: *SimpleText) arrange.TextBackend {
        return .{ .ctx = s, .measure_fn = measureFn, .width_fn = widthFn, .metrics_fn = metricsFn, .draw_fn = drawFn };
    }

    /// 这条链的首选字体（链里第一个打得开的）：行框和基线按它的度量算
    fn primary(s: *SimpleText, slot: Slot) ?*text.Face {
        for (s.chains[@backingInt(slot)].faces) |id| if (s.library.face(id)) |f| return f;
        return null;
    }

    fn glyphFor(s: *SimpleText, cp: u21, slot: Slot) ?struct { key: GlyphKey, glyph: *Glyph } {
        const pk: PickKey = .{ .cp = cp, .slot = slot };
        const index = s.picks.get(pk) orelse blk: {
            const pick = s.library.pick(s.chains[@backingInt(slot)], cp, .text) orelse return null;
            const key: GlyphKey = .{ .face = pick.face, .glyph = pick.glyph };
            const entry = s.glyphs.getOrPut(s.gpa, key) catch return null;
            if (!entry.found_existing) {
                const face = s.library.face(key.face).?;
                const em: f32 = @floatFromInt(face.metrics.units_per_em);
                entry.value_ptr.* = .{ .advance_em = @as(f32, @floatFromInt(face.hmetrics.advance(key.glyph))) / em };
                s.min_x_em = @min(s.min_x_em, @as(f32, @floatFromInt(face.metrics.bbox[0])) / em);
                s.max_x_em = @max(s.max_x_em, @as(f32, @floatFromInt(face.metrics.bbox[2])) / em);
                s.min_y_em = @min(s.min_y_em, @as(f32, @floatFromInt(face.metrics.bbox[1])) / em);
                s.max_y_em = @max(s.max_y_em, @as(f32, @floatFromInt(face.metrics.bbox[3])) / em);
            }
            const i: u32 = @intCast(entry.index);
            s.picks.put(s.gpa, pk, i) catch return null;
            break :blk i;
        };
        return .{ .key = s.glyphs.keys()[index], .glyph = &s.glyphs.values()[index] };
    }

    fn advance(s: *SimpleText, cp: u21, style: TextStyle) f32 {
        const g = s.glyphFor(cp, Slot.of(style)) orelse return 0;
        return g.glyph.advance_em * style.size;
    }

    /// 贪心折行：对每一行调用 visit(行的字节范围, 行宽)；返回行数。max_width 为 null 不折行
    fn lines(s: *SimpleText, str: []const u8, style: TextStyle, max_width: ?f32, ctx: anytype, comptime visit: fn (@TypeOf(ctx), []const u8, f32) void) usize {
        var count: usize = 0;
        var line_start: usize = 0;
        var line_w: f32 = 0;
        // 最近一个可断点：断在这里时这一行的结束位置和宽度
        var brk: ?struct { end: usize, w: f32 } = null;
        var prev: u21 = 0;
        var it = std.unicode.Utf8Iterator{ .bytes = str, .i = 0 };
        while (true) {
            const pos = it.i;
            const cp = it.nextCodepoint() orelse break;
            defer prev = cp;
            if (cp == '\n') {
                visit(ctx, str[line_start..pos], line_w);
                count += 1;
                line_start = it.i;
                line_w = 0;
                brk = null;
                continue;
            }
            if (pos > line_start and line_break.canBreak(prev, cp)) brk = .{ .end = pos, .w = line_w };
            const adv = s.advance(cp, style);
            if (max_width) |mw| if (line_w + adv > mw and pos > line_start) {
                if (brk) |b| {
                    visit(ctx, str[line_start..b.end], b.w);
                    count += 1;
                    // 从断点重新量（行首的空格不占宽度）
                    var start = b.end;
                    while (start < pos and str[start] == ' ') start += 1;
                    line_start = start;
                    line_w = s.width(str[start..pos], style);
                    brk = null;
                    // 正好折在空格上：这个空格也不进新行
                    if (cp == ' ' and line_start == pos) {
                        line_start = it.i;
                        continue;
                    }
                }
            };
            line_w += adv;
        }
        visit(ctx, str[line_start..], line_w);
        return count + 1;
    }

    fn width(s: *SimpleText, str: []const u8, style: TextStyle) f32 {
        var w: f32 = 0;
        var it = std.unicode.Utf8Iterator{ .bytes = str, .i = 0 };
        while (it.nextCodepoint()) |cp| w += s.advance(cp, style);
        return w;
    }

    fn measureFn(ctx: *anyopaque, str: []const u8, style: TextStyle, max_width: ?f32) lt.Size(f32) {
        const s: *SimpleText = @ptrCast(@alignCast(ctx)); // 安全：ctx 只由 backend() 设成 *SimpleText
        var widest: f32 = 0;
        const n = s.lines(str, style, max_width, &widest, struct {
            fn f(w: *f32, _: []const u8, line_w: f32) void {
                w.* = @max(w.*, line_w);
            }
        }.f);
        return .{ .width = @ceil(widest), .height = @as(f32, @floatFromInt(n)) * style.size * style.line_height };
    }

    fn widthFn(ctx: *anyopaque, str: []const u8, style: TextStyle) f32 {
        const s: *SimpleText = @ptrCast(@alignCast(ctx)); // 安全：ctx 只由 backend() 设成 *SimpleText
        return s.width(str, style);
    }

    /// 首选字体的上伸、下伸（画字的基线也按它算，见 drawLine）
    fn metricsFn(ctx: *anyopaque, style: TextStyle) arrange.LineMetrics {
        const s: *SimpleText = @ptrCast(@alignCast(ctx)); // 安全：同上
        const pf = s.primary(Slot.of(style)) orelse return .{ .ascent = 0.8 * style.size, .descent = 0.2 * style.size };
        const k = style.size / @as(f32, @floatFromInt(pf.metrics.units_per_em));
        return .{ .ascent = @as(f32, @floatFromInt(pf.metrics.ascent)) * k, .descent = @as(f32, @floatFromInt(-pf.metrics.descent)) * k };
    }

    fn drawFn(ctx: *anyopaque, canvas: *gfx2d.Canvas, str: []const u8, content: arrange.Box, style: TextStyle, color: gfx2d.Color) void {
        const s: *SimpleText = @ptrCast(@alignCast(ctx)); // 安全：同上
        const Ctx = struct { s: *SimpleText, canvas: *gfx2d.Canvas, x: f32, y: f32, style: TextStyle, color: gfx2d.Color };
        var c: Ctx = .{ .s = s, .canvas = canvas, .x = content.x, .y = content.y, .style = style, .color = color };
        _ = s.lines(str, style, content.w + 0.5, &c, struct {
            fn f(cc: *Ctx, line: []const u8, line_width: f32) void {
                cc.s.drawLine(cc.canvas, line, cc.x + cc.style.lineOffset(line_width), cc.y, cc.style, cc.color);
                cc.y += cc.style.size * cc.style.line_height;
            }
        }.f);
    }

    /// 画一行：基线按首选字体的上下伸部在行框里居中（CSS 的半行距），回退字体的字也画在这条基线上
    fn drawLine(s: *SimpleText, canvas: *gfx2d.Canvas, line: []const u8, x0: f32, top: f32, style: TextStyle, color: gfx2d.Color) void {
        const slot = Slot.of(style);
        const font_px = style.size;
        const pf = s.primary(slot) orelse return;
        const pk = font_px / @as(f32, @floatFromInt(pf.metrics.units_per_em));
        const asc: f32 = @floatFromInt(pf.metrics.ascent);
        const desc: f32 = @floatFromInt(-pf.metrics.descent);
        const baseline = top + (font_px * style.line_height - (asc + desc) * pk) / 2 + asc * pk;
        // lines 已量过这一行的所有字。把各字体可能画到的上下界变到设备坐标，每边留一个抗锯齿像素。
        const clip = canvas.clip();
        const ink = canvas.mapRect(.{ .min = .{ 0, baseline - font_px * s.max_y_em }, .max = .{ 0, baseline - font_px * s.min_y_em } });
        if (clip.isEmpty() or ink.max[1] + 1 < clip.min[1] or ink.min[1] - 1 > clip.max[1]) return;
        // 把裁剪框换回文字坐标。前进宽非负，越过右界后，余下的字形也不可能进入视口。
        const left = (clip.min[0] - 1 - canvas.offset[0]) / canvas.scale - font_px * s.max_x_em;
        const right = (clip.max[0] + 1 - canvas.offset[0]) / canvas.scale - font_px * s.min_x_em;
        var x = x0;
        var it = std.unicode.Utf8Iterator{ .bytes = line, .i = 0 };
        while (it.nextCodepoint()) |cp| {
            if (x > right) break;
            const g = s.glyphFor(cp, slot) orelse continue;
            defer x += g.glyph.advance_em * font_px;
            if (x < left) continue;
            const f = s.library.face(g.key.face).?;
            const k = font_px / @as(f32, @floatFromInt(f.metrics.units_per_em));
            if (!g.glyph.loaded or g.glyph.generation != canvas.outlines.generation) {
                g.glyph.loaded = true;
                g.glyph.generation = canvas.outlines.generation;
                g.glyph.outline = null;
                s.builder.reset();
                const glyf = text.Glyf.init(&f.font, f.metrics) catch null;
                if (glyf) |gl| {
                    gl.outline(s.gpa, g.key.glyph, &s.builder) catch {};
                    if (s.builder.finish()) |curves| {
                        g.glyph.outline = canvas.outlines.add(curves) catch null;
                    } else |_| {}
                }
            }
            if (g.glyph.outline) |id| canvas.path(id, .{ .scale = .{ k, -k }, .translate = .{ x, baseline } }, color);
        }
    }
};

test "文字绘制：裁剪外的行只量宽，平移回视口后生成中文回退字形，路径库清空后可重建" {
    const Resolver = struct {
        pub fn find(_: *@This(), file: []const u8) ?struct { path: []const u8 } {
            if (std.mem.eql(u8, file, "segoeui.ttf")) return .{ .path = "C:/Windows/Fonts/segoeui.ttf" };
            if (std.mem.eql(u8, file, "msyh.ttc")) return .{ .path = "C:/Windows/Fonts/msyh.ttc" };
            return null;
        }
    };
    const gpa = std.testing.allocator;
    var lib: text.Library = .init(gpa, std.testing.io);
    defer lib.deinit();
    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    var resolver: Resolver = .{};
    var simple = try SimpleText.init(gpa, &lib, &resolver, &canvas);
    defer simple.deinit();
    const backend = simple.backend();
    const style: TextStyle = .{ .size = 20 };
    const line: arrange.Box = .{ .x = 0, .y = 500, .w = 160, .h = 40 };
    canvas.begin(160, 80);
    backend.draw(&canvas, "A中g", line, style, .black);
    try std.testing.expectEqual(0, canvas.outlines.bytes());
    try std.testing.expect(backend.width("A中g", style) > 20);
    // 横向越界的字形不进路径库；平移后进入视野仍然会生成，负边距和缩放都由裁剪框换算。
    canvas.pushScaleAbout(.{ 0, 0 }, 1.5);
    const far: arrange.Box = .{ .x = -500, .y = 0, .w = 800, .h = 40 };
    backend.draw(&canvas, "A中g", far, style, .black);
    try std.testing.expectEqual(0, canvas.outlines.bytes());
    canvas.pushOffset(.{ 500, 0 });
    backend.draw(&canvas, "A中g", far, style, .black);
    try std.testing.expectEqual(3, canvas.prims.items.len);
    canvas.popTransform();
    canvas.popTransform();
    canvas.outline_budget = 0;
    canvas.begin(160, 80);
    backend.draw(&canvas, "A中g", .{ .x = 500, .y = 0, .w = 800, .h = 40 }, style, .black);
    try std.testing.expectEqual(0, canvas.outlines.bytes());
    for (0..2) |_| {
        canvas.pushOffset(.{ 0, -500 });
        backend.draw(&canvas, "A中g", line, style, .black);
        canvas.popTransform();
        try std.testing.expectEqual(3, canvas.prims.items.len);
        try std.testing.expect(canvas.outlines.bytes() > 0);
        canvas.outline_budget = 0;
        canvas.begin(160, 80);
    }
}
