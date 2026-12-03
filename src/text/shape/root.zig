//! 文字整形：码点 → 字形和位置。做法和阶段见 docs/design/text.md（移植 harfrust 的能力，按我们自己的结构做）。
//!
//!   var font = try shape.Font.init(data, 0);
//!   var buf = shape.Buffer.init(gpa);
//!   defer buf.deinit();
//!   try buf.addSlice(&.{ 'f', 'i' });
//!   try shape.shape(&font, &buf, &.{});
//!
//! 现在（T1）只做 cmap 映射和横排前进宽度；GSUB / GPOS、归一化、各整形器在后面的阶段加。
const std = @import("std");
pub const tags = @import("tags.zig");
pub const Tag = tags.Tag;
const buffer_mod = @import("buffer.zig");
pub const Buffer = buffer_mod.Buffer;
pub const Direction = buffer_mod.Direction;
pub const ClusterLevel = buffer_mod.ClusterLevel;
pub const BufferFlags = buffer_mod.Flags;
pub const GlyphFlags = buffer_mod.GlyphFlags;
pub const GlyphInfo = buffer_mod.GlyphInfo;
pub const GlyphPosition = buffer_mod.GlyphPosition;
pub const Font = @import("font.zig").Font;
pub const serialize = @import("serialize.zig");

/// 一个特性设置：标签、值、作用的簇范围（[start, end)，默认全部）
pub const Feature = struct {
    tag: Tag,
    value: u32 = 1,
    start: u32 = 0,
    end: u32 = std.math.maxInt(u32),
};

/// 整形。features 是调用方的特性设置（叠在默认特性上）
pub fn shape(font: *const Font, buf: *Buffer, features: []const Feature) !void {
    _ = features;
    if (buf.direction == .invalid) buf.direction = .ltr;
    // 码点 → 字形
    for (buf.info.items) |*info| {
        info.codepoint = font.glyph(@intCast(info.codepoint)) orelse buf.not_found;
    }
    // 横排前进宽度
    try buf.clearPositions();
    for (buf.info.items, buf.pos.items) |info, *p| p.x_advance = font.hAdvance(info.codepoint);
    if (buf.direction.backward()) {
        std.mem.reverse(GlyphInfo, buf.info.items);
        std.mem.reverse(GlyphPosition, buf.pos.items);
    }
}

test {
    _ = tags;
}
