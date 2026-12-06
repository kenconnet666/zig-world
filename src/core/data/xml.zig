//! 只认标签和属性的 XML 读取：一个个吐出开标签、闭标签（注释、<?xml?>、<!DOCTYPE> 跳过；属性值里可以有 >）。
//! 标签之间的文字、CDATA 不认：用到的格式（JetBrains 配色方案、MuJoCo MJCF）内容都在属性里。
//!
//!   var x: xml.Reader = .{ .s = text };
//!   while (x.next()) |t| if (!t.close and std.mem.eql(u8, t.name, "body")) {
//!       const name = xml.attr(t.attrs, "name") orelse "";   // 原文（不解实体）
//!       const nice = try xml.decode(a, name);              // 解 &amp; &lt; &gt; &quot; &apos; &#…;
//!   };
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Tag = struct {
    name: []const u8,
    /// 标签名后面到 > 之前的原文（用 attr 取）
    attrs: []const u8,
    /// </name>
    close: bool,
    /// <name ... />：没有对应的闭标签
    self_close: bool,
};

pub const Reader = struct {
    s: []const u8,
    i: usize = 0,

    /// 下一个标签；到头或者标签没写完是 null
    pub fn next(x: *Reader) ?Tag {
        while (true) {
            const lt = std.mem.findScalarPos(u8, x.s, x.i, '<') orelse return null;
            const rest = x.s[lt..];
            if (std.mem.startsWith(u8, rest, "<!--")) {
                x.i = (std.mem.findPos(u8, x.s, lt, "-->") orelse return null) + 3;
                continue;
            }
            if (std.mem.startsWith(u8, rest, "<?") or std.mem.startsWith(u8, rest, "<!")) {
                x.i = (std.mem.findScalarPos(u8, x.s, lt, '>') orelse return null) + 1;
                continue;
            }
            // 找配对的 >（跳过引号里的）
            var j = lt + 1;
            var quote: u8 = 0;
            while (j < x.s.len) : (j += 1) {
                const c = x.s[j];
                if (quote != 0) {
                    if (c == quote) quote = 0;
                } else if (c == '"' or c == '\'') quote = c else if (c == '>') break;
            }
            if (j >= x.s.len) return null;
            x.i = j + 1;
            var body = x.s[lt + 1 .. j];
            const close = body.len > 0 and body[0] == '/';
            if (close) body = body[1..];
            const self_close = body.len > 0 and body[body.len - 1] == '/';
            if (self_close) body = body[0 .. body.len - 1];
            const name_end = std.mem.findAny(u8, body, " \t\r\n") orelse body.len;
            return .{ .name = body[0..name_end], .attrs = body[name_end..], .close = close, .self_close = self_close };
        }
    }
};

/// 属性值的原文（不解实体；要解用 decode）
pub fn attr(attrs: []const u8, key: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < attrs.len) {
        while (i < attrs.len and std.ascii.isWhitespace(attrs[i])) i += 1;
        const eq = std.mem.findScalarPos(u8, attrs, i, '=') orelse return null;
        const name = std.mem.trim(u8, attrs[i..eq], " \t\r\n");
        var q = eq + 1;
        while (q < attrs.len and std.ascii.isWhitespace(attrs[q])) q += 1;
        if (q >= attrs.len) return null;
        const quote = attrs[q];
        const end = std.mem.findScalarPos(u8, attrs, q + 1, quote) orelse return null;
        if (std.mem.eql(u8, name, key)) return attrs[q + 1 .. end];
        i = end + 1;
    }
    return null;
}

/// 解实体：五个预定义的和 &#十进制; / &#x十六进制;（写成 UTF-8）。没有 & 时原样返回（不分配），认不出的原样留着
pub fn decode(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (std.mem.findScalar(u8, s, '&') == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '&') if (std.mem.findScalarPos(u8, s, i, ';')) |semi| {
            const name = s[i + 1 .. semi];
            const named = [_]struct { []const u8, u8 }{ .{ "amp", '&' }, .{ "lt", '<' }, .{ "gt", '>' }, .{ "quot", '"' }, .{ "apos", '\'' } };
            const one: ?u8 = for (named) |n| {
                if (std.mem.eql(u8, name, n[0])) break n[1];
            } else null;
            if (one) |c| {
                try out.append(a, c);
                i = semi + 1;
                continue;
            }
            if (name.len > 1 and name[0] == '#') {
                const code = if (name[1] == 'x' or name[1] == 'X') std.fmt.parseInt(u21, name[2..], 16) else std.fmt.parseInt(u21, name[1..], 10);
                if (code) |cp| {
                    var buf: [4]u8 = undefined;
                    if (std.unicode.utf8Encode(cp, &buf)) |n| {
                        try out.appendSlice(a, buf[0..n]);
                        i = semi + 1;
                        continue;
                    } else |_| {}
                } else |_| {}
            }
        };
        try out.append(a, s[i]);
        i += 1;
    }
    return out.items;
}

test "XML 读取：跳过声明和注释，开 / 闭 / 自闭标签，属性值里的 > 和两种引号，实体解开" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var x: Reader = .{ .s =
        \\<?xml version="1.0"?>
        \\<!-- 注释 <b> -->
        \\<mujoco model='a&amp;b'><body name="x>y" pos="1 2 3"/></mujoco>
    };
    const m = x.next().?;
    try t.expectEqualStrings("mujoco", m.name);
    try t.expectEqualStrings("a&b", try decode(arena.allocator(), attr(m.attrs, "model").?));
    const b = x.next().?;
    try t.expect(b.self_close and !b.close);
    try t.expectEqualStrings("x>y", attr(b.attrs, "name").?);
    try t.expectEqualStrings("1 2 3", attr(b.attrs, "pos").?);
    try t.expect(attr(b.attrs, "quat") == null);
    try t.expect(x.next().?.close);
    try t.expect(x.next() == null);
    try t.expectEqualStrings("é<", try decode(arena.allocator(), "&#xE9;&lt;"));
    try t.expectEqualStrings("&bogus;", try decode(arena.allocator(), "&bogus;"));
}
