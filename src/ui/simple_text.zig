//! 简单的文字后端（临时实现，整形做好后换掉：整形的来源待用户定，见 docs/design/text.md）。
//! 逐码点按回退链选字体、按字形前进宽度排；在空格后和中日韩字符前后换行（贪心）；
//! 字形轮廓第一次画时加进画布的路径库（Slug），之后每帧直接引用。
//!
//! 还没做的（等整形一起做）：字距和连字、可变字体的字重（现在都按默认字重画）、彩色表情（按单色轮廓画）、双向文字。
const std = @import("std");
const text = @import("text");
const gfx2d = @import("gfx2d");
const t = @import("style/tokens.zig");
const arrange = @import("arrange.zig");
const lt = @import("layout/root.zig").types;

const GlyphKey = struct { face: text.FaceId, glyph: u16 };
const Glyph = struct {
    /// 轮廓在画布路径库里的 id（空字形没有）；还没加进去时 loaded 为 false
    outline: ?gfx2d.OutlineId = null,
    loaded: bool = false,
    /// 前进宽度占 em 的比例
    advance_em: f32,
};

pub const SimpleText = struct {
    gpa: std.mem.Allocator,
    library: *text.Library,
    chain: text.Chain,
    /// 画字形用的画布（它的路径库存着字形轮廓）
    canvas: *gfx2d.Canvas,
    /// 码点 → 选中的字体和字形
    picks: std.AutoHashMapUnmanaged(u21, GlyphKey) = .empty,
    glyphs: std.AutoHashMapUnmanaged(GlyphKey, Glyph) = .empty,
    builder: gfx2d.path.Builder,
    /// 行高占字号的比例（vue-tsx-pro 单行控件的 tight 行高）
    line_height: f32 = 1.25,

    pub fn init(gpa: std.mem.Allocator, library: *text.Library, chain: text.Chain, canvas: *gfx2d.Canvas) SimpleText {
        return .{ .gpa = gpa, .library = library, .chain = chain, .canvas = canvas, .builder = .init(gpa, 0.5) };
    }

    pub fn deinit(s: *SimpleText) void {
        s.picks.deinit(s.gpa);
        s.glyphs.deinit(s.gpa);
        s.builder.deinit();
    }

    pub fn backend(s: *SimpleText) arrange.TextBackend {
        return .{ .ctx = s, .measure_fn = measureFn, .draw_fn = drawFn };
    }

    fn glyphFor(s: *SimpleText, cp: u21) ?struct { key: GlyphKey, glyph: *Glyph } {
        const key = s.picks.get(cp) orelse blk: {
            const p = s.library.pick(s.chain, cp, .text) orelse return null;
            const k: GlyphKey = .{ .face = p.face, .glyph = p.glyph };
            s.picks.put(s.gpa, cp, k) catch return null;
            break :blk k;
        };
        const gop = s.glyphs.getOrPut(s.gpa, key) catch return null;
        if (!gop.found_existing) {
            const f = s.library.face(key.face).?;
            gop.value_ptr.* = .{ .advance_em = @as(f32, @floatFromInt(f.hmetrics.advance(key.glyph))) / @as(f32, @floatFromInt(f.metrics.units_per_em)) };
        }
        return .{ .key = key, .glyph = gop.value_ptr };
    }

    fn advance(s: *SimpleText, cp: u21, font_px: f32) f32 {
        const g = s.glyphFor(cp) orelse return 0;
        return g.glyph.advance_em * font_px;
    }

    /// 能不能在这个码点前面换行（中日韩字符前后都能断；空格在后面断）
    fn breakBefore(cp: u21) bool {
        return isCjk(cp);
    }
    fn breakAfter(cp: u21) bool {
        return cp == ' ' or isCjk(cp);
    }
    fn isCjk(cp: u21) bool {
        return (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xAC00 and cp <= 0xD7AF) or (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFF00 and cp <= 0xFFEF) or (cp >= 0x20000 and cp <= 0x3FFFF);
    }

    /// 贪心折行：对每一行调用 visit(行的字节范围, 行宽)；返回行数。max_width 为 null 不折行
    fn lines(s: *SimpleText, str: []const u8, font_px: f32, max_width: ?f32, ctx: anytype, comptime visit: fn (@TypeOf(ctx), []const u8, f32) void) usize {
        var count: usize = 0;
        var line_start: usize = 0;
        var line_w: f32 = 0;
        // 最近一个可断点：断在这里时这一行的结束位置和宽度
        var brk: ?struct { end: usize, w: f32 } = null;
        var it = std.unicode.Utf8Iterator{ .bytes = str, .i = 0 };
        while (true) {
            const pos = it.i;
            const cp = it.nextCodepoint() orelse break;
            if (cp == '\n') {
                visit(ctx, str[line_start..pos], line_w);
                count += 1;
                line_start = it.i;
                line_w = 0;
                brk = null;
                continue;
            }
            if (breakBefore(cp) and pos > line_start) brk = .{ .end = pos, .w = line_w };
            const adv = s.advance(cp, font_px);
            if (max_width) |mw| if (line_w + adv > mw and pos > line_start) {
                if (brk) |b| {
                    visit(ctx, str[line_start..b.end], b.w);
                    count += 1;
                    // 从断点重新量（行首的空格不占宽度）
                    var start = b.end;
                    while (start < pos and str[start] == ' ') start += 1;
                    line_start = start;
                    line_w = s.width(str[start..pos], font_px);
                    brk = null;
                    // 正好折在空格上：这个空格也不进新行
                    if (cp == ' ' and line_start == pos) {
                        line_start = it.i;
                        continue;
                    }
                }
            };
            line_w += adv;
            if (breakAfter(cp)) brk = .{ .end = it.i, .w = line_w };
        }
        visit(ctx, str[line_start..], line_w);
        return count + 1;
    }

    fn width(s: *SimpleText, str: []const u8, font_px: f32) f32 {
        var w: f32 = 0;
        var it = std.unicode.Utf8Iterator{ .bytes = str, .i = 0 };
        while (it.nextCodepoint()) |cp| w += s.advance(cp, font_px);
        return w;
    }

    fn measureFn(ctx: *anyopaque, str: []const u8, font_px: f32, _: t.Weight, max_width: ?f32) lt.Size(f32) {
        const s: *SimpleText = @ptrCast(@alignCast(ctx)); // 安全：ctx 只由 backend() 设成 *SimpleText
        var widest: f32 = 0;
        const n = s.lines(str, font_px, max_width, &widest, struct {
            fn f(w: *f32, _: []const u8, line_w: f32) void {
                w.* = @max(w.*, line_w);
            }
        }.f);
        return .{ .width = @ceil(widest), .height = @as(f32, @floatFromInt(n)) * font_px * s.line_height };
    }

    fn drawFn(ctx: *anyopaque, canvas: *gfx2d.Canvas, str: []const u8, content: arrange.Box, font_px: f32, _: t.Weight, color: gfx2d.Color) void {
        const s: *SimpleText = @ptrCast(@alignCast(ctx)); // 安全：同上
        const Ctx = struct { s: *SimpleText, canvas: *gfx2d.Canvas, x: f32, y: f32, font_px: f32, color: gfx2d.Color };
        var c: Ctx = .{ .s = s, .canvas = canvas, .x = content.x, .y = content.y, .font_px = font_px, .color = color };
        _ = s.lines(str, font_px, content.w + 0.5, &c, struct {
            fn f(cc: *Ctx, line: []const u8, _: f32) void {
                cc.s.drawLine(cc.canvas, line, cc.x, cc.y, cc.font_px, cc.color);
                cc.y += cc.font_px * cc.s.line_height;
            }
        }.f);
    }

    /// 画一行：基线放在行框里让字形的上下伸部居中
    fn drawLine(s: *SimpleText, canvas: *gfx2d.Canvas, line: []const u8, x0: f32, top: f32, font_px: f32, color: gfx2d.Color) void {
        var x = x0;
        var it = std.unicode.Utf8Iterator{ .bytes = line, .i = 0 };
        while (it.nextCodepoint()) |cp| {
            const g = s.glyphFor(cp) orelse continue;
            const f = s.library.face(g.key.face).?;
            const upem: f32 = @floatFromInt(f.metrics.units_per_em);
            const k = font_px / upem;
            const asc: f32 = @floatFromInt(f.metrics.ascent);
            const desc: f32 = @floatFromInt(-f.metrics.descent);
            const baseline = top + (font_px * s.line_height - (asc + desc) * k) / 2 + asc * k;
            if (!g.glyph.loaded) {
                g.glyph.loaded = true;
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
            x += g.glyph.advance_em * font_px;
        }
    }
};
