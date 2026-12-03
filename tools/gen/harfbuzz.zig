//! 从 HarfBuzz 的数据文件（third_party/harfbuzz）生成：
//! - src/text/shape/lang_tags.zig：读 hb-ot-tag-table.hh，BCP 47 语言标签 → OpenType 语言系统标签的对照数据。表直接搬数据；
//!   多个子标签的规则（hb_ot_tags_from_complex_language 里一条条的 if）认出四种写法转成数据：任意位置的子标签、整串相等、
//!   前缀匹配到子标签边界、前缀加某个子标签；
//! - src/text/font/cmap_pua.zig：读 ArabicPUASimplified.txt / ArabicPUATraditional.txt，旧的符号编码阿拉伯字体里 Unicode → 私用区的对照。
const std = @import("std");

const Rule = struct {
    first: u8,
    kind: []const u8,
    a: []const u8,
    b: []const u8 = "",
    tags: std.ArrayList(u32) = .empty,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const src = try std.Io.Dir.cwd().readFileAlloc(init.io, "third_party/harfbuzz/hb-ot-tag-table.hh", arena, .limited(4 << 20));

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;
    try w.writeAll(
        \\//! 生成自 HarfBuzz 15.2.0 的 hb-ot-tag-table.hh（OpenType 语言标签登记表 + IANA 语言子标签登记表）。
        \\//! 不要手改，运行 zig build gen-harfbuzz。许可见 third_party/harfbuzz/COPYING。
        \\// zig fmt: off
        \\pub const LangTag = struct { lang: u32, tag: u32 };
        \\pub const LangRange = struct { lang: u32, offset: u16, count: u8 };
        \\pub const RuleKind = enum { subtag, exact, prefix, prefix_subtag };
        \\/// 多个子标签的规则：subtag 在语言标签的任意位置出现（a 是带 '-' 的子标签）；exact 是首字母后整串等于 a；
        \\/// prefix 是首字母后以 a 开头且之后是结尾或 '-'；prefix_subtag 是首字母后以 a 开头且含子标签 b
        \\pub const Rule = struct { first: u8, kind: RuleKind, a: []const u8, b: []const u8 = "", tags: []const u32 };
        \\
    );
    try pairs(w, src, "ot_languages2[]", "languages2");
    try singles(w, src, "ot_languages3_blocked[]", "blocked3");
    try pairs(w, src, "ot_languages3[]", "languages3");
    try singles(w, src, "ot_languages3_multi_values[]", "multi_values");
    try ranges(w, src, "ot_languages3_multi[]", "multi3");
    try complexRules(arena, w, src);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/shape/lang_tags.zig", .data = out.written() });
    try arabicPua(init, arena);
}

/// 两张私用区对照表 → 按 Unicode 排好的 [Unicode, 私用区] 对；同一个 Unicode 出现多次时取最后一行（同 gen-arabic-pua.py 的字典）
fn arabicPua(init: std.process.Init, arena: std.mem.Allocator) !void {
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    const w = &out.writer;
    try w.writeAll(
        \\//! 生成自 HarfBuzz 15.2.0 的 ArabicPUASimplified.txt / ArabicPUATraditional.txt：旧的符号编码（(3,0) cmap）阿拉伯字体，
        \\//! OS/2 字体页是简化 / 传统阿拉伯文时 Unicode → 私用区的对照。不要手改，运行 zig build gen-harfbuzz。许可见 third_party/harfbuzz/COPYING。
        \\// zig fmt: off
        \\
    );
    for ([_][2][]const u8{ .{ "ArabicPUASimplified.txt", "simplified" }, .{ "ArabicPUATraditional.txt", "traditional" } }) |f| {
        const path = try std.fmt.allocPrint(arena, "third_party/harfbuzz/{s}", .{f[0]});
        const src = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(1 << 20));
        var map: std.AutoArrayHashMapUnmanaged(u16, u16) = .empty;
        var lines = std.mem.tokenizeScalar(u8, src, '\n');
        while (lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            var cols = std.mem.tokenizeAny(u8, line, "\t\r ");
            const pua = try std.fmt.parseInt(u16, cols.next() orelse continue, 0);
            const u = try std.fmt.parseInt(u16, cols.next() orelse return error.Malformed, 0);
            try map.put(arena, u, pua);
        }
        const keys = try arena.dupe(u16, map.keys());
        std.mem.sort(u16, keys, {}, std.sort.asc(u16));
        try w.print("pub const {s} = [_][2]u16{{", .{f[1]});
        for (keys, 0..) |k, i| {
            if (i % 8 == 0) try w.writeAll("\n   ");
            try w.print(" .{{ 0x{X:0>4}, 0x{X:0>4} }},", .{ k, map.get(k).? });
        }
        try w.writeAll("\n};\n");
    }
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/font/cmap_pua.zig", .data = out.written() });
}

/// 数组定义开始到 `};` 的那一段
fn section(src: []const u8, name: []const u8) []const u8 {
    const start = std.mem.indexOf(u8, src, name) orelse return "";
    const body = src[start..];
    const open = std.mem.indexOfScalar(u8, body, '{') orelse return "";
    const close = std.mem.indexOf(u8, body, "\n};") orelse return "";
    return body[open + 1 .. close];
}

/// 一行里的 HB_TAG('a','b','c','d') 依次取出
const TagIter = struct {
    s: []const u8,
    i: usize = 0,

    fn next(it: *TagIter) ?u32 {
        const at = std.mem.indexOfPos(u8, it.s, it.i, "HB_TAG(") orelse return null;
        var v: u32 = 0;
        var p = at + 7;
        var n: usize = 0;
        while (n < 4) : (n += 1) {
            while (p < it.s.len and it.s[p] != '\'') p += 1;
            v = (v << 8) | it.s[p + 1];
            p += 3;
        }
        it.i = p;
        return v;
    }
};

fn dataLines(sec: []const u8) std.mem.TokenIterator(u8, .scalar) {
    return std.mem.tokenizeScalar(u8, sec, '\n');
}

fn isComment(line: []const u8) bool {
    return std.mem.startsWith(u8, std.mem.trim(u8, line, " \t\r"), "/*");
}

fn pairs(w: *std.Io.Writer, src: []const u8, name: []const u8, out_name: []const u8) !void {
    try w.print("pub const {s} = [_]LangTag{{\n", .{out_name});
    var lines = dataLines(section(src, name));
    while (lines.next()) |line| {
        if (isComment(line)) continue;
        var it: TagIter = .{ .s = line };
        const lang = it.next() orelse continue;
        const tag = it.next() orelse 0;
        try w.print("    .{{ .lang = 0x{X:0>8}, .tag = 0x{X:0>8} }},\n", .{ lang, tag });
    }
    try w.writeAll("};\n");
}

fn singles(w: *std.Io.Writer, src: []const u8, name: []const u8, out_name: []const u8) !void {
    try w.print("pub const {s} = [_]u32{{\n", .{out_name});
    var lines = dataLines(section(src, name));
    while (lines.next()) |line| {
        if (isComment(line)) continue;
        var it: TagIter = .{ .s = line };
        const t = it.next() orelse continue;
        try w.print("    0x{X:0>8},\n", .{t});
    }
    try w.writeAll("};\n");
}

fn ranges(w: *std.Io.Writer, src: []const u8, name: []const u8, out_name: []const u8) !void {
    try w.print("pub const {s} = [_]LangRange{{\n", .{out_name});
    var lines = dataLines(section(src, name));
    while (lines.next()) |line| {
        if (isComment(line)) continue;
        var it: TagIter = .{ .s = line };
        const lang = it.next() orelse continue;
        const rest = line[it.i..];
        var nums = std.mem.tokenizeAny(u8, rest[0 .. std.mem.indexOf(u8, rest, "/*") orelse rest.len], ",{}() \t");
        const offset = try std.fmt.parseInt(u16, nums.next().?, 10);
        const count = try std.fmt.parseInt(u8, nums.next().?, 10);
        try w.print("    .{{ .lang = 0x{X:0>8}, .offset = {d}, .count = {d} }},\n", .{ lang, offset, count });
    }
    try w.writeAll("};\n");
}

/// 第 n 个双引号字符串
fn quoted(s: []const u8, n: usize) []const u8 {
    var i: usize = 0;
    var k: usize = 0;
    while (std.mem.indexOfScalarPos(u8, s, i, '"')) |q| {
        const end = std.mem.indexOfScalarPos(u8, s, q + 1, '"') orelse return "";
        if (k == n) return s[q + 1 .. end];
        k += 1;
        i = end + 1;
    }
    return "";
}

fn complexRules(arena: std.mem.Allocator, w: *std.Io.Writer, src: []const u8) !void {
    const start = std.mem.indexOf(u8, src, "hb_ot_tags_from_complex_language (const char") orelse return error.NoComplex;
    const end = std.mem.indexOfPos(u8, src, start, "hb_ot_ambiguous_tag_to_language") orelse return error.NoComplex;
    var lines = std.mem.splitScalar(u8, src[start..end], '\n');
    var rules: std.ArrayList(Rule) = .empty;
    var first: u8 = 0;
    var cond: std.ArrayList(u8) = .empty;
    var collecting = false;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (collecting) {
            // 规则体：收 HB_TAG 直到 return true
            const r = &rules.items[rules.items.len - 1];
            var it: TagIter = .{ .s = line };
            while (it.next()) |t| try r.tags.append(arena, t);
            if (std.mem.startsWith(u8, line, "return true;")) collecting = false;
            continue;
        }
        if (std.mem.startsWith(u8, line, "case '")) {
            first = line[6];
        } else if (std.mem.startsWith(u8, line, "if (")) {
            cond.clearRetainingCapacity();
            try cond.appendSlice(arena, line);
        } else if (std.mem.startsWith(u8, line, "&&") or std.mem.startsWith(u8, line, "||")) {
            try cond.append(arena, ' ');
            try cond.appendSlice(arena, line);
        } else if (std.mem.eql(u8, line, "{") and cond.items.len > 0) {
            const c = try arena.dupe(u8, cond.items);
            cond.clearRetainingCapacity();
            const rule: ?Rule = if (std.mem.indexOf(u8, c, "subtag_matches (p,") != null)
                .{ .first = 0, .kind = "subtag", .a = quoted(c, 0) }
            else if (std.mem.indexOf(u8, c, "strncmp") != null and std.mem.indexOf(u8, c, "subtag_matches (lang_str") != null)
                .{ .first = first, .kind = "prefix_subtag", .a = quoted(c, 0), .b = quoted(c, 1) }
            else if (std.mem.indexOf(u8, c, "0 == strcmp (&lang_str[1]") != null)
                .{ .first = first, .kind = "exact", .a = quoted(c, 0) }
            else if (std.mem.indexOf(u8, c, "lang_matches (&lang_str[1]") != null)
                .{ .first = first, .kind = "prefix", .a = quoted(c, 0) }
            else
                null;
            if (rule) |r| {
                if (std.mem.indexOf(u8, c, "||") != null) return error.UnsupportedRule;
                try rules.append(arena, r);
                collecting = true;
            }
        }
    }
    try w.writeAll("pub const complex = [_]Rule{\n");
    for (rules.items) |r| {
        try w.print("    .{{ .first = {d}, .kind = .{s}, .a = \"{s}\"", .{ r.first, r.kind, r.a });
        if (r.b.len > 0) try w.print(", .b = \"{s}\"", .{r.b});
        try w.writeAll(", .tags = &.{ ");
        for (r.tags.items, 0..) |t, i| try w.print("{s}0x{X:0>8}", .{ if (i == 0) "" else ", ", t });
        try w.writeAll(" } },\n");
    }
    try w.writeAll("};\n");
}
