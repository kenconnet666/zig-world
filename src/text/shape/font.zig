//! 整形用的字体：在字体字节上直接读 cmap、hmtx 等表，按设定的缩放把字体单位换成输出单位（取整同 HarfBuzz 的 em_mult）。
//! 字形名只在要的时候建（序列化、调试用）。
const std = @import("std");
const sfnt = @import("../sfnt.zig");
const Cmap = @import("../cmap.zig").Cmap;
const metrics = @import("../metrics.zig");
const GlyphNames = @import("../glyph_names.zig").GlyphNames;
const layout = @import("layout/common.zig");
const Gdef = @import("layout/gdef.zig").Gdef;

pub const Font = struct {
    face: sfnt.Font,
    cmap: ?Cmap,
    hmtx: ?metrics.HMetrics,
    upem: u16,
    num_glyphs: u16,
    /// 缩放：字体单位 × mult >> 16（同 HarfBuzz：没设缩放时是 1 << 16，输出就是字体单位）
    x_mult: i64 = 1 << 16,
    y_mult: i64 = 1 << 16,
    /// 同上的浮点版（锚点坐标保留小数用）
    x_multf: f32 = 1,
    y_multf: f32 = 1,
    x_scale: i32,
    y_scale: i32,
    /// 点大小（trak、光学尺寸用）和每 em 像素数（设备表用）；0 是没设
    ptem: f32 = 0,
    x_ppem: u32 = 0,
    y_ppem: u32 = 0,
    names: ?GlyphNames = null,
    gdef: Gdef = .{},
    gsub: layout.LayoutTable = .{},
    gpos: layout.LayoutTable = .{},
    /// 可变字体的归一化坐标（F2Dot14）；空是默认实例
    coords: []const i16 = &.{},

    /// 缺表也能整形（同 HarfBuzz）：没有 head 时每 em 按 1000 单位，没有 maxp 时字形数按 hmtx 算，没有 hhea / hmtx 时前进是 0
    pub fn init(data: []const u8, index: u32) sfnt.Error!Font {
        const face = try sfnt.Font.init(data, index);
        const head = face.table(sfnt.tag("head")) catch null;
        const upem: u16 = blk: {
            const h = head orelse break :blk 1000;
            const u = sfnt.read(u16, h, 18) catch break :blk 1000;
            break :blk if (u >= 16 and u <= 16384) u else 1000;
        };
        const num_glyphs: u16 = blk: {
            const maxp = (face.table(sfnt.tag("maxp")) catch null) orelse break :blk 0xFFFF;
            break :blk sfnt.read(u16, maxp, 4) catch 0xFFFF;
        };
        return .{
            .face = face,
            .cmap = Cmap.init(&face) catch null,
            .hmtx = metrics.HMetrics.init(&face, num_glyphs) catch null,
            .upem = upem,
            .num_glyphs = num_glyphs,
            .x_scale = upem,
            .y_scale = upem,
            .gdef = .init((face.table(sfnt.tag("GDEF")) catch null) orelse &.{}),
            .gsub = .init((face.table(sfnt.tag("GSUB")) catch null) orelse &.{}),
            .gpos = .init((face.table(sfnt.tag("GPOS")) catch null) orelse &.{}),
        };
    }

    pub fn deinit(f: *Font, gpa: std.mem.Allocator) void {
        if (f.names) |*n| n.deinit(gpa);
        f.names = null;
    }

    /// 设缩放（同 hb_font_set_scale）：输出单位里一个 em 是多少
    pub fn setScale(f: *Font, x: i32, y: i32) void {
        f.x_scale = x;
        f.y_scale = y;
        f.x_mult = multFromScale(x, f.upem);
        f.y_mult = multFromScale(y, f.upem);
        f.x_multf = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(f.upem));
        f.y_multf = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(f.upem));
    }

    fn multFromScale(scale: i32, upem: u16) i64 {
        const s: i64 = scale;
        return if (s < 0) -(@divTrunc((-s) << 16, upem)) else @divTrunc(s << 16, upem);
    }

    pub fn scaleX(f: *const Font, v: i32) i32 {
        return @intCast((@as(i64, v) * f.x_mult + 32768) >> 16);
    }

    pub fn scaleY(f: *const Font, v: i32) i32 {
        return @intCast((@as(i64, v) * f.y_mult + 32768) >> 16);
    }

    /// 码点的字形；没有返回 null
    pub fn glyph(f: *const Font, cp: u21) ?u32 {
        const c = f.cmap orelse return null;
        const g = c.glyph(cp);
        return if (g == 0) null else g;
    }

    /// 变体选择符指定的字形；没有专门的映射返回 null
    pub fn variant(f: *const Font, cp: u21, selector: u21) ?u32 {
        const c = f.cmap orelse return null;
        const g = c.variant(cp, selector) orelse return null;
        return if (g == 0) null else g;
    }

    /// 横排的前进宽度（输出单位）
    pub fn hAdvance(f: *const Font, g: u32) i32 {
        const h = f.hmtx orelse return 0;
        if (g >= f.num_glyphs) return 0;
        return f.scaleX(h.advance(@intCast(g)));
    }

    /// 字形名（第一次用时建表）；没有返回 null
    pub fn glyphName(f: *Font, gpa: std.mem.Allocator, g: u32) ?[]const u8 {
        if (f.names == null) f.names = GlyphNames.init(gpa, &f.face) catch return null;
        return f.names.?.get(g);
    }
};
