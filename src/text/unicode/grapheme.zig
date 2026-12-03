//! UAX #29 的扩展字素簇（Unicode 18.0）。输入为有效 UTF-8，位置是字节偏移；迭代不分配内存。
const std = @import("std");
const data = @import("grapheme_data.zig");

const Property = packed struct(u8) { kind: data.Break, indic: data.Indic, pictographic: bool, padding: u1 };

fn property(cp: u21) Property {
    return @bitCast(data.pages[data.index[cp >> 8]][cp & 255]);
}

/// Extended_Pictographic（表情等图形字符，整形组簇时判断 ZWJ 序列也用）
pub fn isExtendedPictographic(cp: u21) bool {
    return property(cp).pictographic;
}

const Context = struct {
    previous: data.Break = .Other,
    odd_regional: bool = false,
    pictograph_extends: bool = false,
    pictograph_zwj: bool = false,
    indic_linker: bool = false,

    fn accept(s: *Context, p: Property) void {
        s.pictograph_zwj = p.kind == .ZWJ and s.pictograph_extends;
        s.pictograph_extends = p.pictographic or (p.kind == .Extend and s.pictograph_extends);
        s.indic_linker = p.indic == .Linker or (p.indic == .Extend and s.indic_linker);
        s.odd_regional = p.kind == .Regional_Indicator and !s.odd_regional;
        s.previous = p.kind;
    }

    fn joins(s: Context, p: Property) bool {
        const prev = s.previous;
        const k = p.kind;
        if (prev == .CR and k == .LF) return true;
        if (control(prev) or control(k)) return false;
        if (prev == .L and (k == .L or k == .V or k == .LV or k == .LVT)) return true;
        if ((prev == .LV or prev == .V) and (k == .V or k == .T)) return true;
        if ((prev == .LVT or prev == .T) and k == .T) return true;
        if (k == .Extend or k == .ZWJ or k == .SpacingMark or prev == .Prepend) return true;
        return (s.indic_linker and p.indic == .Consonant) or
            (s.pictograph_zwj and p.pictographic) or (s.odd_regional and k == .Regional_Indicator);
    }

    fn control(k: data.Break) bool {
        return k == .CR or k == .LF or k == .Control;
    }
};

pub const Graphemes = struct {
    bytes: []const u8,
    index: usize = 0,

    /// 将任意字节偏移吸附到左边的字素边界。常见字符只看相邻码点，旗帜、连写等按规则向前补足上下文。
    pub fn floor(bytes: []const u8, offset: usize) usize {
        if (offset >= bytes.len) return bytes.len;
        var i = offset;
        while (i > 0 and (bytes[i] & 0xc0) == 0x80) i -= 1;
        while (i > 0 and !boundaryAt(bytes, i)) i = scalarBefore(bytes, i);
        return i;
    }

    pub fn ceil(bytes: []const u8, offset: usize) usize {
        const start = floor(bytes, offset);
        if (start >= offset or start == bytes.len) return start;
        var it: Graphemes = .{ .bytes = bytes, .index = start };
        _ = it.next();
        return it.index;
    }

    fn scalarBefore(bytes: []const u8, index: usize) usize {
        var i = index - 1;
        while (i > 0 and (bytes[i] & 0xc0) == 0x80) i -= 1;
        return i;
    }

    fn at(bytes: []const u8, i: usize) Property {
        var chars: std.unicode.Utf8Iterator = .{ .bytes = bytes, .i = i };
        return property(chars.nextCodepoint().?);
    }

    fn boundaryAt(bytes: []const u8, i: usize) bool {
        if (bytes[i - 1] < 128 and bytes[i] < 128) return bytes[i - 1] != '\r' or bytes[i] != '\n';
        var prev = scalarBefore(bytes, i);
        const left = at(bytes, prev);
        const right = at(bytes, i);
        var s: Context = .{};
        s.accept(left);
        if (right.kind == .Regional_Indicator and left.kind == .Regional_Indicator) {
            while (prev > 0) {
                prev = scalarBefore(bytes, prev);
                if (at(bytes, prev).kind != .Regional_Indicator) break;
                s.odd_regional = !s.odd_regional;
            }
        } else if (right.pictographic and left.kind == .ZWJ) {
            while (prev > 0) {
                prev = scalarBefore(bytes, prev);
                const p = at(bytes, prev);
                if (p.kind == .Extend) continue;
                s.pictograph_zwj = p.pictographic;
                break;
            }
        } else if (right.indic == .Consonant and left.indic == .Extend) {
            while (prev > 0) {
                prev = scalarBefore(bytes, prev);
                const p = at(bytes, prev);
                if (p.indic == .Extend) continue;
                s.indic_linker = p.indic == .Linker;
                break;
            }
        }
        return !s.joins(right);
    }

    pub fn next(it: *Graphemes) ?[]const u8 {
        if (it.index == it.bytes.len) return null;
        const start = it.index;
        if (start + 1 < it.bytes.len and it.bytes[start] < 128 and it.bytes[start + 1] < 128) {
            it.index += if (it.bytes[start] == '\r' and it.bytes[start + 1] == '\n') @as(usize, 2) else 1;
            return it.bytes[start..it.index];
        }
        var chars: std.unicode.Utf8Iterator = .{ .bytes = it.bytes, .i = start };
        var s: Context = .{};
        s.accept(property(chars.nextCodepoint().?));
        it.index = chars.i;
        while (chars.nextCodepoint()) |cp| {
            const p = property(cp);
            if (!s.joins(p)) break;
            s.accept(p);
            it.index = chars.i;
        }
        return it.bytes[start..it.index];
    }
};

test "扩展字素簇：逐条核对 Unicode 18 官方边界用例" {
    const a = std.testing.allocator;
    const file = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "third_party/unicode/GraphemeBreakTest.txt", a, .limited(1 << 20));
    defer a.free(file);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    var boundaries: std.ArrayList(usize) = .empty;
    defer boundaries.deinit(a);
    var lines = std.mem.tokenizeScalar(u8, file, '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line[0 .. std.mem.findScalar(u8, line, '#') orelse line.len], " \r\t");
        const first = fields.next() orelse continue;
        try std.testing.expectEqualStrings("÷", first);
        text.clearRetainingCapacity();
        boundaries.clearRetainingCapacity();
        while (fields.next()) |hex| {
            var buf: [4]u8 = undefined;
            const n = try std.unicode.utf8Encode(try std.fmt.parseInt(u21, hex, 16), &buf);
            try text.appendSlice(a, buf[0..n]);
            const mark = fields.next().?;
            if (std.mem.eql(u8, mark, "÷")) try boundaries.append(a, text.items.len) else try std.testing.expectEqualStrings("×", mark);
        }
        var it: Graphemes = .{ .bytes = text.items };
        for (boundaries.items) |end| {
            const start = it.index;
            try std.testing.expect(it.next() != null);
            try std.testing.expectEqual(end, it.index);
            for (start..end) |i| {
                try std.testing.expectEqual(start, Graphemes.floor(text.items, i));
                try std.testing.expectEqual(if (i == start) start else end, Graphemes.ceil(text.items, i));
            }
        }
        try std.testing.expectEqual(text.items.len, Graphemes.floor(text.items, text.items.len));
        try std.testing.expect(it.next() == null);
        count += 1;
    }
    try std.testing.expectEqual(853, count);
}
