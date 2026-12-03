//! 把整形结果写成 hb-shape 的文本格式（验收对照 HarfBuzz 用例用，调试时也好看）：
//! `[名字=簇@x偏移,y偏移+x前进,y前进#标志<x起点,y起点,宽,高>|…]`，各段按选项省略；不输出前进时偏移按累计位置写（同 HarfBuzz）。
const std = @import("std");
const Buffer = @import("buffer.zig").Buffer;
const GlyphFlags = @import("info.zig").GlyphFlags;
const Font = @import("font.zig").Font;

pub const Options = struct {
    glyph_names: bool = true,
    clusters: bool = true,
    positions: bool = true,
    advances: bool = true,
    flags: bool = false,
    extents: bool = false,
};

pub fn write(w: *std.Io.Writer, gpa: std.mem.Allocator, buf: *const Buffer, font: *Font, o: Options) std.Io.Writer.Error!void {
    if (buf.len == 0) return;
    var x: i32 = 0;
    var y: i32 = 0;
    for (buf.infos(), buf.positions(), 0..) |info, p, i| {
        try w.writeByte(if (i == 0) '[' else '|');
        if (o.glyph_names) {
            if (font.glyphName(gpa, info.codepoint)) |n| try w.writeAll(n) else try w.print("gid{d}", .{info.codepoint});
        } else try w.print("{d}", .{info.codepoint});
        if (o.clusters) try w.print("={d}", .{info.cluster});
        if (o.positions) {
            const dx = x +| p.x_offset;
            const dy = y +| p.y_offset;
            if (dx != 0 or dy != 0) try w.print("@{d},{d}", .{ dx, dy });
            if (o.advances) {
                try w.print("+{d}", .{p.x_advance});
                if (p.y_advance != 0) try w.print(",{d}", .{p.y_advance});
            }
        }
        if (o.flags) {
            const fl = info.mask & GlyphFlags.defined;
            if (fl != 0) try w.print("#{X}", .{fl});
        }
        if (o.extents) {
            if (font.extents(info.codepoint)) |e| try w.print("<{d},{d},{d},{d}>", .{ e.x_bearing, e.y_bearing, e.width, e.height });
        }
        if (!o.advances) {
            x +|= p.x_advance;
            y +|= p.y_advance;
        }
    }
    try w.writeByte(']');
}
