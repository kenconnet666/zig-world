//! 生成 src/text/shapers/indic_data.zig：印度系、高棉、缅甸整形器共用的字符类别和位置。
//! 规则同 HarfBuzz 的 gen-indic-table.py：只看这几个脚本所在的区块（加上 NBSP、虚线圆），
//! Indic_Syllabic_Category 映射成整形器的类别、Indic_Positional_Category 映射成音节里的位置，再加一批逐字的修正；
//! 元音符号按区块定具体位置（高棉、缅甸的元音符号直接按位置分成 VPre / VAbv / VBlw / VPst 四类）。
//! 类别和位置的编号同 HarfBuzz（hb-ot-shaper-indic.hh 和三个 .rl 的 export）。
const std = @import("std");
const ucd = @import("unicode.zig");

const n = 0x110000;

/// 三个整形器的类别（同名的同号）
const categories = [_]struct { []const u8, u8 }{
    .{ "X", 0 },          .{ "C", 1 },           .{ "V", 2 },        .{ "IV", 2 },       .{ "N", 3 },      .{ "DB", 3 },
    .{ "H", 4 },          .{ "ZWNJ", 5 },        .{ "ZWJ", 6 },      .{ "M", 7 },        .{ "SM", 8 },     .{ "A", 9 },
    .{ "VD", 9 },         .{ "PLACEHOLDER", 10 }, .{ "GB", 10 },     .{ "DOTTEDCIRCLE", 11 }, .{ "RS", 12 }, .{ "MPst", 13 },
    .{ "Repha", 14 },     .{ "Ra", 15 },         .{ "CM", 16 },      .{ "Symbol", 17 },  .{ "CS", 18 },    .{ "VAbv", 20 },
    .{ "VBlw", 21 },      .{ "VPre", 22 },       .{ "VPst", 23 },    .{ "Robatic", 25 }, .{ "Xgroup", 26 }, .{ "Ygroup", 27 },
    .{ "As", 32 },        .{ "MH", 35 },         .{ "MR", 36 },      .{ "MW", 37 },      .{ "MY", 38 },    .{ "PT", 39 },
    .{ "VS", 40 },        .{ "ML", 41 },         .{ "SMPst", 57 },
};

const positions = [_]struct { []const u8, u8 }{
    .{ "PRE_M", 2 },  .{ "PRE_C", 3 },      .{ "BASE_C", 4 },    .{ "AFTER_MAIN", 5 }, .{ "ABOVE_C", 6 }, .{ "BEFORE_SUB", 7 },
    .{ "BELOW_C", 8 }, .{ "AFTER_SUB", 9 }, .{ "POST_C", 11 }, .{ "AFTER_POST", 12 }, .{ "SMVD", 13 },  .{ "END", 14 },
};

fn number(table: anytype, name: []const u8) !u8 {
    for (table) |e| if (eq(e[0], name)) return e[1];
    std.debug.print("unknown indic value {s}\n", .{name});
    return error.UnknownIndicValue;
}

const allowed_singles = [_]u32{ 0x00A0, 0x25CC };
const allowed_blocks = [_][]const u8{
    "Basic Latin",           "Latin-1 Supplement", "Devanagari",            "Bengali",            "Gurmukhi",
    "Gujarati",              "Oriya",              "Tamil",                 "Telugu",             "Kannada",
    "Malayalam",             "Myanmar",            "Khmer",                 "Vedic Extensions",   "General Punctuation",
    "Superscripts and Subscripts", "Devanagari Extended", "Myanmar Extended-B", "Myanmar Extended-A", "Myanmar Extended-C",
    "Devanagari Extended-A", "Bengali Supplement",
};

/// Indic_Syllabic_Category → 类别
const category_map = [_][2][]const u8{
    .{ "Other", "X" },                       .{ "Avagraha", "Symbol" },          .{ "Bindu", "SM" },
    .{ "Brahmi_Joining_Number", "PLACEHOLDER" }, .{ "Cantillation_Mark", "A" },  .{ "Consonant", "C" },
    .{ "Consonant_Dead", "C" },              .{ "Consonant_Final", "CM" },       .{ "Consonant_Head_Letter", "C" },
    .{ "Consonant_Initial_Postfixed", "C" }, .{ "Consonant_Killer", "M" },       .{ "Consonant_Medial", "CM" },
    .{ "Consonant_Placeholder", "PLACEHOLDER" }, .{ "Consonant_Preceding_Repha", "Repha" }, .{ "Consonant_Prefixed", "X" },
    .{ "Consonant_Subjoined", "CM" },        .{ "Consonant_Succeeding_Repha", "CM" }, .{ "Consonant_With_Stacker", "CS" },
    .{ "Gemination_Mark", "SM" },            .{ "Invisible_Stacker", "H" },      .{ "Joiner", "ZWJ" },
    .{ "Modifying_Letter", "X" },            .{ "Non_Joiner", "ZWNJ" },          .{ "Nukta", "N" },
    .{ "Number", "PLACEHOLDER" },            .{ "Number_Joiner", "PLACEHOLDER" }, .{ "Pure_Killer", "M" },
    .{ "Register_Shifter", "RS" },           .{ "Syllable_Modifier", "SM" },     .{ "Tone_Letter", "X" },
    .{ "Tone_Mark", "N" },                   .{ "Virama", "H" },                 .{ "Visarga", "SM" },
    .{ "Vowel", "V" },                       .{ "Vowel_Dependent", "M" },        .{ "Vowel_Independent", "V" },
};

/// Indic_Positional_Category → 位置（拆分的取最后一部分的位置）
const position_map = [_][2][]const u8{
    .{ "Not_Applicable", "END" },          .{ "Left", "PRE_C" },                .{ "Top", "ABOVE_C" },
    .{ "Bottom", "BELOW_C" },              .{ "Right", "POST_C" },              .{ "Bottom_And_Right", "POST_C" },
    .{ "Left_And_Right", "POST_C" },       .{ "Top_And_Bottom", "BELOW_C" },    .{ "Top_And_Bottom_And_Left", "BELOW_C" },
    .{ "Top_And_Bottom_And_Right", "POST_C" }, .{ "Top_And_Left", "ABOVE_C" }, .{ "Top_And_Left_And_Right", "POST_C" },
    .{ "Top_And_Right", "POST_C" },        .{ "Overstruck", "AFTER_MAIN" },     .{ "Visual_Order_Left", "PRE_M" },
};

fn lookup(map: []const [2][]const u8, key: []const u8) ![]const u8 {
    for (map) |e| if (eq(e[0], key)) return e[1];
    std.debug.print("no indic mapping for {s}\n", .{key});
    return error.UnknownIndicValue;
}

/// 逐字修正类别（同 gen-indic-table.py 的 category_overrides，含其中的注释意图）
const category_overrides = [_]struct { u32, []const u8 }{
    // 变体选择符（只在缅甸文语法里出现）
    .{ 0xFE00, "VS" }, .{ 0xFE01, "VS" }, .{ 0xFE02, "VS" }, .{ 0xFE03, "VS" }, .{ 0xFE04, "VS" }, .{ 0xFE05, "VS" }, .{ 0xFE06, "VS" }, .{ 0xFE07, "VS" },
    .{ 0xFE08, "VS" }, .{ 0xFE09, "VS" }, .{ 0xFE0A, "VS" }, .{ 0xFE0B, "VS" }, .{ 0xFE0C, "VS" }, .{ 0xFE0D, "VS" }, .{ 0xFE0E, "VS" }, .{ 0xFE0F, "VS" },
    // OT 缅甸文规范里的通用基字
    .{ 0x2015, "PLACEHOLDER" }, .{ 0x2022, "PLACEHOLDER" }, .{ 0x25FB, "PLACEHOLDER" }, .{ 0x25FC, "PLACEHOLDER" }, .{ 0x25FD, "PLACEHOLDER" }, .{ 0x25FE, "PLACEHOLDER" },
    // 印度系的 Ra
    .{ 0x0930, "Ra" }, .{ 0x09B0, "Ra" }, .{ 0x09F0, "Ra" }, .{ 0x0A30, "Ra" }, .{ 0x0AB0, "Ra" }, .{ 0x0B30, "Ra" }, .{ 0x0BB0, "Ra" }, .{ 0x0C30, "Ra" },
    .{ 0x0CB0, "Ra" }, .{ 0x0D30, "Ra" },
    // 像 bindu
    .{ 0x0953, "SM" }, .{ 0x0954, "SM" },
    // 古木基文 II 前面可以有 BINDI
    .{ 0x0A40, "MPst" },
    // 像辅音
    .{ 0x0A72, "C" }, .{ 0x0A73, "C" },
    // 先当声调标记
    .{ 0x1CE2, "A" }, .{ 0x1CE3, "A" }, .{ 0x1CE4, "A" }, .{ 0x1CE5, "A" }, .{ 0x1CE6, "A" }, .{ 0x1CE7, "A" }, .{ 0x1CE8, "A" }, .{ 0x1CED, "A" },
    // 在独立簇里带标记，像 avagraha
    .{ 0xA8F2, "Symbol" }, .{ 0xA8F3, "Symbol" }, .{ 0xA8F4, "Symbol" }, .{ 0xA8F5, "Symbol" }, .{ 0xA8F6, "Symbol" }, .{ 0xA8F7, "Symbol" },
    .{ 0x1CE9, "Symbol" }, .{ 0x1CEA, "Symbol" }, .{ 0x1CEB, "Symbol" }, .{ 0x1CEC, "Symbol" }, .{ 0x1CEE, "Symbol" }, .{ 0x1CEF, "Symbol" },
    .{ 0x1CF0, "Symbol" }, .{ 0x1CF1, "Symbol" },
    .{ 0x0A51, "M" },
    // 泰米尔文也用的格兰塔标记
    .{ 0x11301, "SM" }, .{ 0x11302, "SM" }, .{ 0x11303, "SM" }, .{ 0x1133B, "N" }, .{ 0x1133C, "N" },
    .{ 0x0AFB, "N" }, .{ 0x0B55, "N" },
    .{ 0x09FC, "PLACEHOLDER" }, .{ 0x0C80, "PLACEHOLDER" }, .{ 0x0D04, "PLACEHOLDER" },
    .{ 0x25CC, "DOTTEDCIRCLE" },
    // 高棉文
    .{ 0x179A, "Ra" },
    .{ 0x17CC, "Robatic" }, .{ 0x17C9, "Robatic" }, .{ 0x17CA, "Robatic" },
    .{ 0x17C6, "Xgroup" }, .{ 0x17CB, "Xgroup" }, .{ 0x17CD, "Xgroup" }, .{ 0x17CE, "Xgroup" }, .{ 0x17CF, "Xgroup" }, .{ 0x17D0, "Xgroup" }, .{ 0x17D1, "Xgroup" },
    .{ 0x17C7, "Ygroup" }, .{ 0x17C8, "Ygroup" }, .{ 0x17DD, "Ygroup" }, .{ 0x17D3, "Ygroup" },
    .{ 0x17D9, "PLACEHOLDER" },
    // 缅甸文（https://learn.microsoft.com/typography/script-development/myanmar#analyze）
    .{ 0x104E, "C" },
    .{ 0x1004, "Ra" }, .{ 0x101B, "Ra" }, .{ 0x105A, "Ra" },
    .{ 0x1032, "A" }, .{ 0x1036, "A" },
    .{ 0x103A, "As" },
    .{ 0x103E, "MH" }, .{ 0x1060, "ML" }, .{ 0x103C, "MR" }, .{ 0x103D, "MW" }, .{ 0x1082, "MW" }, .{ 0x103B, "MY" }, .{ 0x105E, "MY" }, .{ 0x105F, "MY" },
    .{ 0x1063, "PT" }, .{ 0x1064, "PT" }, .{ 0x1069, "PT" }, .{ 0x106A, "PT" }, .{ 0x106B, "PT" }, .{ 0x106C, "PT" }, .{ 0x106D, "PT" }, .{ 0xAA7B, "PT" },
    .{ 0x1038, "SM" }, .{ 0x1087, "SM" }, .{ 0x1088, "SM" }, .{ 0x1089, "SM" }, .{ 0x108A, "SM" }, .{ 0x108B, "SM" }, .{ 0x108C, "SM" }, .{ 0x108D, "SM" },
    .{ 0x108F, "SM" }, .{ 0x109A, "SM" }, .{ 0x109B, "SM" }, .{ 0x109C, "SM" },
    .{ 0x104A, "PLACEHOLDER" },
};

const position_overrides = [_]struct { u32, []const u8 }{
    .{ 0x0A51, "BELOW_C" },
    // 奥里亚文的 bindu 在规范里是 BeforeSub
    .{ 0x0B01, "BEFORE_SUB" },
};

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn in(v: []const u8, list: []const []const u8) bool {
    for (list) |x| if (eq(v, x)) return true;
    return false;
}

/// 元音符号按区块定具体位置（同 matra_pos_*）
fn matraPosition(u: u32, pos: []const u8, block: []const u8) ![]const u8 {
    if (eq(pos, "PRE_C")) return "PRE_M";
    if (eq(pos, "POST_C")) {
        if (eq(block, "Devanagari")) return "AFTER_SUB";
        if (in(block, &.{ "Bengali", "Gurmukhi", "Gujarati", "Oriya", "Tamil", "Malayalam" })) return "AFTER_POST";
        if (eq(block, "Telugu")) return if (u <= 0x0C42) "BEFORE_SUB" else "AFTER_SUB";
        if (eq(block, "Kannada")) return if (u < 0x0CC3 or u > 0x0CD6) "BEFORE_SUB" else "AFTER_SUB";
        return "AFTER_SUB";
    }
    if (eq(pos, "ABOVE_C")) {
        if (eq(block, "Gurmukhi")) return "AFTER_POST";
        if (eq(block, "Oriya")) return "AFTER_MAIN";
        if (in(block, &.{ "Telugu", "Kannada" })) return "BEFORE_SUB";
        return "AFTER_SUB";
    }
    if (eq(pos, "BELOW_C")) {
        if (in(block, &.{ "Gurmukhi", "Gujarati", "Tamil", "Malayalam" })) return "AFTER_POST";
        if (in(block, &.{ "Telugu", "Kannada" })) return "BEFORE_SUB";
        return "AFTER_SUB";
    }
    std.debug.print("U+{X:0>4}: matra at {s}\n", .{ u, pos });
    return error.BadMatraPosition;
}

fn positionCategory(pos: []const u8) ![]const u8 {
    if (eq(pos, "PRE_C")) return "VPre";
    if (eq(pos, "ABOVE_C")) return "VAbv";
    if (eq(pos, "BELOW_C")) return "VBlw";
    if (eq(pos, "POST_C")) return "VPst";
    return error.BadMatraPosition;
}

const Entry = struct { cat: []const u8, pos: []const u8, block: []const u8, present: bool = false };

fn readLines(init: std.process.Init, arena: std.mem.Allocator, path: []const u8, comptime f: anytype, ctx: anytype) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(8 << 20));
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const fl = ucd.Fields.of(line);
        if (fl.len < 2 or fl.items[0].len == 0) continue;
        const r = try ucd.range(fl.items[0]);
        for (r[0]..r[1] + 1) |u| f(ctx, u, fl.items[1]);
    }
}

pub fn generate(init: std.process.Init) !void {
    var arena_state = std.heap.ArenaAllocator.init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const isc = try arena.alloc(?[]const u8, n);
    const ipc = try arena.alloc(?[]const u8, n);
    const blocks = try arena.alloc([]const u8, n);
    @memset(isc, null);
    @memset(ipc, null);
    @memset(blocks, "No_Block");
    const set = struct {
        fn f(t: []?[]const u8, u: usize, v: []const u8) void {
            t[u] = v;
        }
        fn b(t: [][]const u8, u: usize, v: []const u8) void {
            t[u] = v;
        }
    };
    try readLines(init, arena, "third_party/unicode/IndicSyllabicCategory.txt", set.f, isc);
    try readLines(init, arena, "third_party/unicode/IndicPositionalCategory.txt", set.f, ipc);
    try readLines(init, arena, "third_party/unicode/Blocks.txt", set.b, blocks);

    const data = try arena.alloc(Entry, n);
    for (data, 0..) |*e, u| {
        e.* = .{ .cat = "X", .pos = "END", .block = blocks[u] };
        if (isc[u] == null and ipc[u] == null) continue;
        if (std.mem.indexOfScalar(u32, &allowed_singles, @intCast(u)) == null and !in(blocks[u], &allowed_blocks)) continue;
        var cat = try lookup(&category_map, isc[u] orelse "Other");
        const raw_pos = ipc[u] orelse "Not_Applicable";
        if (eq(cat, "SM") and eq(raw_pos, "Not_Applicable")) cat = "SMPst";
        e.* = .{ .cat = cat, .pos = try lookup(&position_map, raw_pos), .block = blocks[u], .present = true };
    }
    for (category_overrides) |o| {
        const e = &data[o[0]];
        e.cat = o[1];
        e.present = true;
    }
    const positioned = [_][]const u8{ "CM", "SM", "RS", "H", "M", "MPst" };
    for (data, 0..) |*e, u| {
        if (!e.present) continue;
        if (!in(e.cat, &positioned)) e.pos = "END";
        if (in(e.cat, &.{ "C", "CS", "Ra", "CM", "V", "PLACEHOLDER", "DOTTEDCIRCLE" })) {
            e.pos = "BASE_C";
        } else if (in(e.cat, &.{ "M", "MPst" })) {
            if (std.mem.startsWith(u8, e.block, "Khmer") or std.mem.startsWith(u8, e.block, "Myanmar"))
                e.cat = try positionCategory(e.pos)
            else
                e.pos = try matraPosition(@intCast(u), e.pos, e.block);
        } else if (in(e.cat, &.{ "SM", "SMPst", "VD", "A", "Symbol" })) {
            e.pos = "SMVD";
        }
    }
    for (position_overrides) |o| {
        data[o[0]].pos = o[1];
        data[o[0]].present = true;
    }

    const cat_table = try arena.alloc(u8, n);
    const pos_table = try arena.alloc(u8, n);
    var count: usize = 0;
    for (data, 0..) |e, u| {
        cat_table[u] = try number(categories, e.cat);
        pos_table[u] = try number(positions, e.pos);
        if (e.present) count += 1;
    }
    var output: std.Io.Writer.Allocating = .init(init.gpa);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! 生成自 Unicode 18.0.0（印度系 / 高棉 / 缅甸整形器的字符类别和音节位置，编号同 src/text/shapers/indic.zig）。" ++
        "不要手改，运行 zig build gen-unicode。数据许可见 third_party/unicode/LICENSE.txt。\n// zig fmt: off\n");
    try w.print("pub const block = {d};\n", .{ucd.block});
    var bytes = try ucd.emitTable(arena, w, "category", cat_table);
    bytes += try ucd.emitTable(arena, w, "position", pos_table);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/shapers/indic_data.zig", .data = output.written() });
    std.debug.print("indic: {d} characters, {d} bytes\n", .{ count, bytes });
}
