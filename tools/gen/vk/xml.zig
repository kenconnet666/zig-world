//! 够读 vk.xml 用的 XML 解析器：元素、属性、文字、注释、`<?...?>`、五个预定义实体和数字字符引用。
//! 不支持 DTD、CDATA、命名空间（vk.xml 里没有）。整棵树分配在调用方给的 arena 里。
const std = @import("std");

pub const Attr = struct { name: []const u8, value: []const u8 };

pub const Node = union(enum) {
    element: *Element,
    text: []const u8,
};

pub const Element = struct {
    tag: []const u8,
    attrs: []const Attr = &.{},
    children: []const Node = &.{},

    pub fn attr(e: *const Element, name: []const u8) ?[]const u8 {
        for (e.attrs) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
        return null;
    }

    /// 第一个叫 tag 的子元素
    pub fn child(e: *const Element, tag: []const u8) ?*Element {
        for (e.children) |c| switch (c) {
            .element => |x| if (std.mem.eql(u8, x.tag, tag)) return x,
            .text => {},
        };
        return null;
    }

    /// 第一个叫 tag 的子元素里的文字
    pub fn childText(e: *const Element, tag: []const u8) ?[]const u8 {
        const c = e.child(tag) orelse return null;
        return c.text();
    }

    /// 直接子节点里的文字拼起来（只取第一段，vk.xml 的叶子元素只有一段）
    pub fn text(e: *const Element) []const u8 {
        for (e.children) |c| switch (c) {
            .text => |t| return t,
            .element => {},
        };
        return "";
    }

    /// 子元素；tag 为 null 时不论名字
    pub fn elements(e: *const Element, tag: ?[]const u8) ElementIterator {
        return .{ .nodes = e.children, .tag = tag };
    }
};

pub const ElementIterator = struct {
    nodes: []const Node,
    tag: ?[]const u8,
    i: usize = 0,

    pub fn next(it: *ElementIterator) ?*Element {
        while (it.i < it.nodes.len) {
            const n = it.nodes[it.i];
            it.i += 1;
            switch (n) {
                .element => |e| if (it.tag == null or std.mem.eql(u8, e.tag, it.tag.?)) return e,
                .text => {},
            }
        }
        return null;
    }
};

pub const Error = error{ OutOfMemory, InvalidXml };

pub fn parse(arena: std.mem.Allocator, src: []const u8) Error!*Element {
    var p: Parser = .{ .arena = arena, .src = src };
    p.skipProlog();
    const root = try p.element();
    return root;
}

const Parser = struct {
    arena: std.mem.Allocator,
    src: []const u8,
    i: usize = 0,

    fn peek(p: *Parser, s: []const u8) bool {
        return std.mem.startsWith(u8, p.src[p.i..], s);
    }

    fn skipWs(p: *Parser) void {
        while (p.i < p.src.len and std.ascii.isWhitespace(p.src[p.i])) p.i += 1;
    }

    /// 跳过 `<?...?>` 和注释
    fn skipProlog(p: *Parser) void {
        while (true) {
            p.skipWs();
            if (p.peek("<?")) {
                p.i = (std.mem.indexOfPos(u8, p.src, p.i, "?>") orelse p.src.len) + 2;
            } else if (p.peek("<!--")) {
                p.i = (std.mem.indexOfPos(u8, p.src, p.i, "-->") orelse p.src.len) + 3;
            } else return;
        }
    }

    fn name(p: *Parser) Error![]const u8 {
        const start = p.i;
        while (p.i < p.src.len) : (p.i += 1) {
            const c = p.src[p.i];
            if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == ':' or c == '.')) break;
        }
        if (p.i == start) return error.InvalidXml;
        return p.src[start..p.i];
    }

    fn element(p: *Parser) Error!*Element {
        if (!p.peek("<")) return error.InvalidXml;
        p.i += 1;
        const e = try p.arena.create(Element);
        e.* = .{ .tag = try p.name() };
        var attrs: std.ArrayList(Attr) = .empty;
        while (true) {
            p.skipWs();
            if (p.peek("/>")) {
                p.i += 2;
                e.attrs = attrs.items;
                return e;
            }
            if (p.peek(">")) {
                p.i += 1;
                break;
            }
            const an = try p.name();
            p.skipWs();
            if (!p.peek("=")) return error.InvalidXml;
            p.i += 1;
            p.skipWs();
            if (p.i >= p.src.len) return error.InvalidXml;
            const q = p.src[p.i];
            if (q != '"' and q != '\'') return error.InvalidXml;
            p.i += 1;
            const end = std.mem.indexOfScalarPos(u8, p.src, p.i, q) orelse return error.InvalidXml;
            try attrs.append(p.arena, .{ .name = an, .value = try decode(p.arena, p.src[p.i..end]) });
            p.i = end + 1;
        }
        e.attrs = attrs.items;
        var children: std.ArrayList(Node) = .empty;
        while (true) {
            if (p.i >= p.src.len) return error.InvalidXml;
            if (p.peek("</")) {
                p.i += 2;
                const close = try p.name();
                if (!std.mem.eql(u8, close, e.tag)) return error.InvalidXml;
                p.skipWs();
                if (!p.peek(">")) return error.InvalidXml;
                p.i += 1;
                e.children = children.items;
                return e;
            }
            if (p.peek("<!--")) {
                p.i = (std.mem.indexOfPos(u8, p.src, p.i, "-->") orelse return error.InvalidXml) + 3;
                continue;
            }
            if (p.peek("<")) {
                try children.append(p.arena, .{ .element = try p.element() });
                continue;
            }
            const end = std.mem.indexOfScalarPos(u8, p.src, p.i, '<') orelse return error.InvalidXml;
            try children.append(p.arena, .{ .text = try decode(p.arena, p.src[p.i..end]) });
            p.i = end;
        }
    }
};

/// 实体和字符引用 → 原文；没有 `&` 时直接返回原切片
fn decode(arena: std.mem.Allocator, s: []const u8) Error![]const u8 {
    if (std.mem.indexOfScalar(u8, s, '&') == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] != '&') {
            try out.append(arena, s[i]);
            i += 1;
            continue;
        }
        const semi = std.mem.indexOfScalarPos(u8, s, i, ';') orelse return error.InvalidXml;
        const ent = s[i + 1 .. semi];
        const table = [_]struct { []const u8, u8 }{ .{ "lt", '<' }, .{ "gt", '>' }, .{ "amp", '&' }, .{ "quot", '"' }, .{ "apos", '\'' } };
        const ch: ?u8 = for (table) |t| {
            if (std.mem.eql(u8, ent, t[0])) break t[1];
        } else null;
        if (ch) |c| {
            try out.append(arena, c);
        } else if (ent.len > 1 and ent[0] == '#') {
            const cp = (if (ent[1] == 'x') std.fmt.parseInt(u21, ent[2..], 16) else std.fmt.parseInt(u21, ent[1..], 10)) catch return error.InvalidXml;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &buf) catch return error.InvalidXml;
            try out.appendSlice(arena, buf[0..n]);
        } else return error.InvalidXml;
        i = semi + 1;
    }
    return out.items;
}

test "XML：元素、属性、文字、注释、实体、自闭合" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const src =
        \\<?xml version='1.0'?>
        \\<!-- 头注释 -->
        \\<registry a="1">
        \\  <!-- 注释 -->
        \\  <member optional="true">const <type>void</type>* <name>pNext</name></member>
        \\  <enum value="&quot;VK_KHR_surface&quot;" name="X"/>
        \\  <t>a &lt; b &#x4E2D;</t>
        \\</registry>
    ;
    const root = try parse(arena.allocator(), src);
    try std.testing.expectEqualStrings("registry", root.tag);
    try std.testing.expectEqualStrings("1", root.attr("a").?);
    const m = root.child("member").?;
    try std.testing.expectEqualStrings("true", m.attr("optional").?);
    try std.testing.expectEqualStrings("void", m.childText("type").?);
    try std.testing.expectEqualStrings("pNext", m.childText("name").?);
    try std.testing.expectEqualStrings("const ", m.text());
    try std.testing.expectEqualStrings("\"VK_KHR_surface\"", root.child("enum").?.attr("value").?);
    try std.testing.expectEqualStrings("a < b 中", root.childText("t").?);
}
