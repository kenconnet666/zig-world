//! GDEF：字形类别（基字 / 连字 / 标记 / 组件）、标记附着类、标记集合、变体存储。按 OpenType 规范 GDEF 一章，对照 HarfBuzz 的 GDEF.hh。
const std = @import("std");
const c = @import("common.zig");
const GlyphProps = @import("../shape/info.zig").GlyphProps;

pub const Gdef = struct {
    glyph_classes: []const u8 = &.{},
    mark_attach_classes: []const u8 = &.{},
    mark_glyph_sets: []const u8 = &.{},
    var_store: c.VarStore = .{},

    pub fn init(d: []const u8) Gdef {
        if (c.u16At(d, 0) != 1) return .{};
        const minor = c.u16At(d, 2);
        return .{
            .glyph_classes = c.off16(d, 4),
            .mark_attach_classes = c.off16(d, 10),
            .mark_glyph_sets = if (minor >= 2) c.off16(d, 12) else &.{},
            .var_store = .{ .data = if (minor >= 3) c.off32(d, 14) else &.{} },
        };
    }

    pub fn hasGlyphClasses(g: Gdef) bool {
        return g.glyph_classes.len != 0;
    }

    /// 字形属性：类别位，标记的高字节是附着类；组件和未分类是 0
    pub fn glyphProps(g: Gdef, glyph: u32) u16 {
        return switch (c.classOf(g.glyph_classes, glyph)) {
            1 => GlyphProps.base_glyph,
            2 => GlyphProps.ligature,
            3 => GlyphProps.mark | (c.classOf(g.mark_attach_classes, glyph) << 8),
            else => 0,
        };
    }

    /// 字形在不在第 set 个标记集合里
    pub fn isMarkGlyph(g: Gdef, glyph: u32, set: u16) bool {
        const s = g.mark_glyph_sets;
        if (c.u16At(s, 0) != 1 or set >= c.u16At(s, 2)) return false;
        return c.coverage(c.off32(s, 4 + @as(usize, set) * 4), glyph) != null;
    }
};
