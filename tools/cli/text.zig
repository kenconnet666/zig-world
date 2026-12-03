//! zw text：字体回退链、每个字选到哪个字体、量文字
const std = @import("std");
const text = @import("text");
const platform = @import("platform");
const ui = @import("ui");
const gfx2d = @import("ui").gfx2d;
const Ctx = @import("main.zig").Ctx;

pub const name = "text";
pub const summary = "文字：界面字体的回退链、每个字选到哪个字体和字形、量一段文字的宽高";
pub const commands = .{ Fonts, Glyph, Measure };

/// 哪条回退链：界面字体的各档字重（同文字后端按字重选的；ui 是常规）、等宽
const Chain = enum { ui, light, medium, semibold, bold, mono };

/// 系统字体 + 字体库 + 一条回退链
const Fonts_ = struct {
    fonts: platform.FontList,
    library: text.Library,
    chain: text.Chain,

    fn init(s: *Fonts_, c: *Ctx, which: Chain) !void {
        s.fonts = try platform.systemFonts(c.gpa);
        s.library = .init(c.gpa, c.io);
        s.chain = try s.library.addChain(c.gpa, switch (which) {
            .ui => text.uiChain(.regular),
            .light => text.uiChain(.light),
            .medium => text.uiChain(.medium),
            .semibold => text.uiChain(.semibold),
            .bold => text.uiChain(.bold),
            .mono => &text.default_mono_chain,
        }, &s.fonts);
    }

    fn deinit(s: *Fonts_, gpa: std.mem.Allocator) void {
        s.chain.deinit(gpa);
        s.library.deinit();
        s.fonts.deinit();
    }

    fn label(s: *Fonts_, id: text.FaceId) []const u8 {
        const f = &s.library.faces.items[@intFromEnum(id)];
        return std.Io.Dir.path.basename(f.path);
    }
};

const Fonts = struct {
    pub const name = "fonts";
    pub const summary = "回退链里的字体（按顺序；装了的才在链里）";
    pub const Args = struct { chain: Chain = .ui };
    pub const docs = .{ .chain = "哪条链：ui（界面常规体）、medium（500）、semibold（600）、bold（700）、mono（等宽）" };
    pub fn run(c: *Ctx, a: Args) !void {
        var f: Fonts_ = undefined;
        try f.init(c, a.chain);
        defer f.deinit(c.gpa);
        for (f.chain.faces, f.chain.emoji, 0..) |id, emoji, i| {
            const face = &f.library.faces.items[@intFromEnum(id)];
            try c.out.print("{d:>2}. {s}", .{ i + 1, face.path });
            if (face.family) |fam| try c.out.print("（族 {s}）", .{fam});
            if (emoji) try c.out.writeAll(" 表情");
            try c.out.writeAll("\n");
        }
    }
};

const Glyph = struct {
    pub const name = "glyph";
    pub const summary = "一段文字里每个字选到的字体、字形号、前进宽度（em）";
    pub const Args = struct { text: []const u8 = "", chain: Chain = .ui, emoji: bool = false };
    pub const positional = .{"text"};
    pub const required = .{"text"};
    pub const docs = .{ .text = "文字", .chain = "哪条链", .emoji = "按表情样式选（先问彩色表情字体）" };
    pub fn run(c: *Ctx, a: Args) !void {
        var f: Fonts_ = undefined;
        try f.init(c, a.chain);
        defer f.deinit(c.gpa);
        var it = std.unicode.Utf8Iterator{ .bytes = a.text, .i = 0 };
        while (true) {
            const start = it.i;
            const cp = it.nextCodepoint() orelse break;
            const s = a.text[start..it.i];
            const p = f.library.pick(f.chain, cp, if (a.emoji) .emoji else .text) orelse {
                try c.out.print("U+{X:0>4} {s}  没有字体\n", .{ cp, s });
                continue;
            };
            const face = f.library.face(p.face);
            const adv: f32 = if (face) |fc| @as(f32, @floatFromInt(fc.hmetrics.advance(p.glyph))) / @as(f32, @floatFromInt(fc.metrics.units_per_em)) else 0;
            try c.out.print("U+{X:0>4} {s}  {s} 字形 {d}{s}  前进 {d:.3}em\n", .{ cp, s, f.label(p.face), p.glyph, if (p.glyph == 0) "（.notdef）" else "", adv });
        }
    }
};

const Measure = struct {
    pub const name = "measure";
    pub const summary = "用界面的文字后端量一段文字（和排版用的同一套）：宽、高、行数";
    pub const Args = struct { text: []const u8 = "", size: f32 = 14, width: ?f32 = null, weight: ui.Weight = .regular, line_height: f32 = 1.25, mono: bool = false };
    pub const positional = .{"text"};
    pub const required = .{"text"};
    pub const docs = .{
        .text = "文字",
        .size = "字号（像素）",
        .width = "按这个宽度换行（不给不换行）",
        .weight = "字重：regular、medium、semibold、bold",
        .line_height = "行高（字号的倍数）",
        .mono = "等宽字体",
    };
    pub fn run(c: *Ctx, a: Args) !void {
        var fonts = try platform.systemFonts(c.gpa);
        defer fonts.deinit();
        var library: text.Library = .init(c.gpa, c.io);
        defer library.deinit();
        var canvas: gfx2d.Canvas = .init(c.gpa);
        defer canvas.deinit();
        var simple: ui.ShapedText = try .init(c.gpa, &library, &fonts, &canvas);
        defer simple.deinit();
        const s = simple.backend().measure(a.text, .{ .size = a.size, .weight = a.weight, .line_height = a.line_height, .family = if (a.mono) .mono else .unset }, a.width);
        try c.out.print("宽 {d}  高 {d}  行 {d}\n", .{ s.width, s.height, @round(s.height / (a.size * a.line_height)) });
    }
};
