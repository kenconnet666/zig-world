//! 生成 src/text/unicode/segment_data.zig：双向算法（UAX #9）和换行（UAX #14）用的属性。
//! - Bidi_Class：DerivedBidiClass.txt（先按 @missing 行铺默认值，再覆盖列出的）；
//! - 成对括号：BidiBrackets.txt；
//! - Line_Break（低 6 位）+ East_Asian_Width 是 F / W / H（第 6 位）+ Extended_Pictographic（第 7 位）拼成一个字节。
const std = @import("std");
const ucd = @import("unicode.zig");

const n = 0x110000;

/// 双向类别（短名，顺序和 src/text/unicode/bidi.zig 一致）
const BidiClass = enum(u8) { L, R, AL, EN, ES, ET, AN, CS, NSM, BN, B, S, WS, ON, LRE, LRO, RLE, RLO, PDF, LRI, RLI, FSI, PDI };

/// 换行类别（UAX #14 第 57 版，短名）
const LineBreak = enum(u6) { XX, BK, CR, LF, CM, NL, SG, WJ, ZW, GL, SP, ZWJ, B2, BA, BB, HY, CB, CL, CP, EX, IN, NS, OP, QU, IS, NU, PO, PR, SY, AI, AK, AL, AP, AS, CJ, EB, EM, H2, H3, HL, ID, JL, JV, JT, RI, SA, VF, VI, HH };

const east_asian_bit = 0x40;
const pictographic_bit = 0x80;

pub fn generate(init: std.process.Init) !void {
    const a = init.gpa;
    const bidi = try a.alloc(u8, n);
    defer a.free(bidi);
    @memset(bidi, @intFromEnum(BidiClass.L));
    const lb = try a.alloc(u8, n);
    defer a.free(lb);
    @memset(lb, @intFromEnum(LineBreak.XX));

    // 双向类别的长名 → 短名（@missing 行用长名）
    const aliases = try ucd.readFile(init, "third_party/unicode/PropertyValueAliases.txt");
    defer a.free(aliases);
    var long_names: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer long_names.deinit(a);
    {
        var lines = std.mem.tokenizeScalar(u8, aliases, '\n');
        while (lines.next()) |line| {
            const f = ucd.Fields.of(line);
            if (f.len >= 3 and std.mem.eql(u8, f.items[0], "bc")) try long_names.put(a, f.items[2], f.items[1]);
        }
    }
    {
        const bytes = try ucd.readFile(init, "third_party/unicode/DerivedBidiClass.txt");
        defer a.free(bytes);
        // 两遍：先 @missing 行的默认值（后面的覆盖前面的），再列出的
        inline for (.{ true, false }) |missing| {
            var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
            while (lines.next()) |line| {
                const prefix = "# @missing: ";
                const content = if (missing) (if (std.mem.startsWith(u8, line, prefix)) line[prefix.len..] else continue) else line;
                const f = ucd.Fields.of(content);
                if (f.len < 2 or f.items[0].len == 0) continue;
                const name = long_names.get(f.items[1]) orelse f.items[1];
                const c = std.meta.stringToEnum(BidiClass, name) orelse {
                    std.debug.print("unknown bidi class {s}\n", .{f.items[1]});
                    return error.UnknownBidiClass;
                };
                const r = try ucd.range(f.items[0]);
                @memset(bidi[r[0] .. r[1] + 1], @intFromEnum(c));
            }
        }
    }
    {
        const bytes = try ucd.readFile(init, "third_party/unicode/LineBreak.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = ucd.Fields.of(line);
            if (f.len < 2 or f.items[0].len == 0) continue;
            const c = std.meta.stringToEnum(LineBreak, f.items[1]) orelse {
                std.debug.print("unknown line break class {s}\n", .{f.items[1]});
                return error.UnknownLineBreak;
            };
            const r = try ucd.range(f.items[0]);
            @memset(lb[r[0] .. r[1] + 1], @intFromEnum(c));
        }
    }
    {
        const bytes = try ucd.readFile(init, "third_party/unicode/EastAsianWidth.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = ucd.Fields.of(line);
            if (f.len < 2 or f.items[0].len == 0) continue;
            const w = f.items[1];
            if (!(std.mem.eql(u8, w, "F") or std.mem.eql(u8, w, "W") or std.mem.eql(u8, w, "H"))) continue;
            const r = try ucd.range(f.items[0]);
            for (lb[r[0] .. r[1] + 1]) |*v| v.* |= east_asian_bit;
        }
    }
    {
        const bytes = try ucd.readFile(init, "third_party/unicode/emoji-data.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = ucd.Fields.of(line);
            if (f.len < 2 or !std.mem.eql(u8, f.items[1], "Extended_Pictographic")) continue;
            const r = try ucd.range(f.items[0]);
            for (lb[r[0] .. r[1] + 1]) |*v| v.* |= pictographic_bit;
        }
    }
    // Emoji_Presentation：默认按表情显示的字（分段时定显示样式用），合并相邻的范围
    var emoji_presentation: std.ArrayList([2]u32) = .empty;
    defer emoji_presentation.deinit(a);
    {
        const bytes = try ucd.readFile(init, "third_party/unicode/emoji-data.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = ucd.Fields.of(line);
            if (f.len < 2 or !std.mem.eql(u8, f.items[1], "Emoji_Presentation")) continue;
            const r = try ucd.range(f.items[0]);
            if (emoji_presentation.items.len > 0 and emoji_presentation.items[emoji_presentation.items.len - 1][1] + 1 == r[0]) {
                emoji_presentation.items[emoji_presentation.items.len - 1][1] = r[1];
            } else try emoji_presentation.append(a, r);
        }
    }
    std.mem.sort([2]u32, emoji_presentation.items, {}, struct {
        fn lt(_: void, x: [2]u32, y: [2]u32) bool {
            return x[0] < y[0];
        }
    }.lt);
    var brackets: std.ArrayList([3]u32) = .empty;
    defer brackets.deinit(a);
    {
        const bytes = try ucd.readFile(init, "third_party/unicode/BidiBrackets.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = ucd.Fields.of(line);
            if (f.len < 3 or f.items[0].len == 0) continue;
            try brackets.append(a, .{ try std.fmt.parseInt(u32, f.items[0], 16), try std.fmt.parseInt(u32, f.items[1], 16), @intFromBool(std.mem.eql(u8, f.items[2], "o")) });
        }
    }

    var output: std.Io.Writer.Allocating = .init(a);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! 生成自 Unicode 18.0.0（双向和换行用的属性）。不要手改，运行 zig build gen-unicode。数据许可见 third_party/unicode/LICENSE.txt。\n// zig fmt: off\n");
    try w.print("pub const block = {d};\n", .{ucd.block});
    try ucd.enumDecl(w, BidiClass, "BidiClass");
    try ucd.enumDecl(w, LineBreak, "LineBreak");
    try w.print("/// lb 表每个字节：低 6 位是 LineBreak，第 6 位是 East_Asian_Width 为 F / W / H，第 7 位是 Extended_Pictographic\npub const east_asian_bit = 0x{X};\npub const pictographic_bit = 0x{X};\n", .{ east_asian_bit, pictographic_bit });
    var bytes: usize = 0;
    bytes += try ucd.emitTable(a, w, "bidi", bidi);
    bytes += try ucd.emitTable(a, w, "lb", lb);
    try w.writeAll("/// 成对括号：(码点, 配对的码点, 1 是开括号)；按码点排好序\npub const brackets = [_][3]u21{");
    for (brackets.items, 0..) |b, i| {
        if (i % 8 == 0) try w.writeAll("\n    ");
        try w.print(".{{0x{X},0x{X},{d}}},", .{ b[0], b[1], b[2] });
    }
    try w.writeAll("\n};\n/// Emoji_Presentation 的范围（含两端）；按起点排好序\npub const emoji_presentation = [_][2]u21{");
    for (emoji_presentation.items, 0..) |r, i| {
        if (i % 8 == 0) try w.writeAll("\n    ");
        try w.print(".{{0x{X},0x{X}}},", .{ r[0], r[1] });
    }
    try w.writeAll("\n};\n");
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/unicode/segment_data.zig", .data = output.written() });
    std.debug.print("segment: tables {d} bytes, {d} brackets\n", .{ bytes, brackets.items.len });
}
