//! 生成 src/text/shapers/use_data.zig：通用整形引擎（USE）的字符类别。
//! 判定规则同 HarfBuzz 的 gen-use-table.py：输入是 Unicode 的 Indic_Syllabic_Category、Indic_Positional_Category、
//! 连写类型、Default_Ignorable_Code_Point、一般类别和脚本，再加微软 ms-use 的两份补充表（覆盖前两项）；
//! 先按音节类别等定出 USE 类别，对辅音尾、中缀、元音等再按位置分成 Abv / Blw / Pst / Pre。
//! 类别的编号和 src/text/shapers/use.zig 的 Category 一致（同 HarfBuzz 的 hb-ot-shaper-use-machine.rl）。
const std = @import("std");
const ucd = @import("unicode.zig");

const n = 0x110000;

/// USE 类别名 → 编号
const categories = [_]struct { []const u8, u8 }{
    .{ "O", 0 },      .{ "B", 1 },      .{ "N", 4 },      .{ "GB", 5 },     .{ "CGJ", 6 },    .{ "SUB", 11 },   .{ "H", 12 },
    .{ "HN", 13 },    .{ "ZWNJ", 14 }, .{ "WJ", 16 },    .{ "R", 18 },     .{ "CS", 43 },    .{ "IS", 44 },    .{ "Sk", 48 },
    .{ "G", 49 },     .{ "J", 50 },     .{ "SB", 51 },    .{ "SE", 52 },    .{ "HVM", 53 },   .{ "HM", 54 },    .{ "HR", 55 },
    .{ "RK", 56 },    .{ "SP", 57 },    .{ "FAbv", 24 },  .{ "FBlw", 25 },  .{ "FPst", 26 },  .{ "MAbv", 27 },  .{ "MBlw", 28 },
    .{ "MPst", 29 },  .{ "MPre", 30 },  .{ "CMAbv", 31 }, .{ "CMBlw", 32 }, .{ "VAbv", 33 },  .{ "VBlw", 34 },  .{ "VPst", 35 },
    .{ "VPre", 22 },  .{ "VMAbv", 37 }, .{ "VMBlw", 38 }, .{ "VMPst", 39 }, .{ "VMPre", 23 }, .{ "SMAbv", 41 }, .{ "SMBlw", 42 },
    .{ "FMAbv", 45 }, .{ "FMBlw", 46 }, .{ "FMPst", 47 },
};

fn categoryNumber(name: []const u8) !u8 {
    for (categories) |c| if (std.mem.eql(u8, c[0], name)) return c[1];
    return error.UnknownUseCategory;
}

/// 不走 USE 的脚本（有自己的整形器）
const disabled_scripts = [_][]const u8{ "Arabic", "Lao", "Samaritan", "Syriac", "Thai" };

/// is_BASE_OTHER 列出的通用基字（不在 Unicode 的印度系文件里，补一条记录才有类别）
const generic_bases = [_]u32{ 0x2015, 0x2022, 0x25FB, 0x25FC, 0x25FD, 0x25FE };

const Char = struct {
    isc: []const u8 = "Other",
    ipc: []const u8 = "Not_Applicable",
    jt: u8 = 'X',
    di: bool = false,
    gc: []const u8 = "Cn",
    script: []const u8 = "Unknown",
    /// 在印度系 / 连写 / 可忽略文件里出现过（或是 Zs），才有 USE 类别
    listed: bool = false,
};

const Source = enum { isc, ipc, jt, di, gc, script };

fn load(init: std.process.Init, arena: std.mem.Allocator, chars: []Char, path: []const u8, src: Source, additional: bool) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(8 << 20));
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const f = ucd.Fields.of(line);
        if (f.len < 2 or f.items[0].len == 0) continue;
        // 微软的补充表里夹着不间断空格（U+00A0），和 Python 的 strip() 一样去掉
        const r = try ucd.range(trimSpace(f.items[0]));
        var t = trimSpace(f.items[if (src == .jt or src == .gc) 2 else 1]);
        if (src == .di and !std.mem.eql(u8, t, "Default_Ignorable_Code_Point")) continue;
        if (additional and src == .isc and std.mem.eql(u8, t, "Consonant_Final_Modifier")) t = "Syllable_Modifier";
        if (additional and src == .ipc and std.mem.eql(u8, t, "NA")) t = "Not_Applicable";
        for (r[0]..r[1] + 1) |u| {
            const c = &chars[u];
            switch (src) {
                .isc => c.isc = t,
                .ipc => c.ipc = t,
                .jt => c.jt = t[0],
                .di => c.di = true,
                .gc => c.gc = t,
                .script => c.script = t,
            }
            switch (src) {
                .isc, .ipc, .jt, .di => c.listed = true,
                .gc => if (std.mem.eql(u8, t, "Zs")) {
                    c.listed = true;
                },
                .script => {},
            }
        }
    }
}

fn trimSpace(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\xC2\xA0");
}

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn in(v: []const u8, list: []const []const u8) bool {
    for (list) |x| if (eq(v, x)) return true;
    return false;
}

fn isBase(u: u32, c: Char) bool {
    _ = u;
    return in(c.isc, &.{ "Number", "Consonant", "Consonant_Head_Letter", "Tone_Letter", "Vowel_Independent" }) or
        (std.mem.indexOfScalar(u8, "CDLR", c.jt) != null and !eq(c.isc, "Joiner")) or
        (eq(c.gc, "Lo") and in(c.isc, &.{ "Avagraha", "Bindu", "Consonant_Final", "Consonant_Medial", "Consonant_Subjoined", "Vowel", "Vowel_Dependent" }));
}
fn isBaseOther(u: u32, c: Char) bool {
    return eq(c.isc, "Consonant_Placeholder") or std.mem.indexOfScalar(u32, &generic_bases, u) != null;
}
fn isCgj(c: Char) bool {
    return eq(c.isc, "Joiner") or (c.di and in(c.gc, &.{ "Mc", "Me", "Mn" }));
}
fn isSpace(u: u32, c: Char) bool {
    return eq(c.gc, "Zs") and !isBaseOther(u, c);
}
fn isSakot(u: u32) bool {
    return u == 0x1A60;
}
fn isHvm(u: u32) bool {
    return u == 0x0DCA;
}
fn isWordJoiner(u: u32, c: Char) bool {
    const excluded = [_]u32{ 0x115F, 0x1160, 0x3164, 0xFFA0, 0x1BCA0, 0x1BCA1, 0x1BCA2, 0x1BCA3 };
    return (c.di and std.mem.indexOfScalar(u32, &excluded, u) == null and eq(c.isc, "Other") and !isCgj(c)) or eq(c.gc, "Cn");
}

/// USE 类别（不含位置后缀）；规则同 gen-use-table.py 的 is_*，恰好有一个成立
fn classify(u: u32, c: Char) ![]const u8 {
    var found: ?[]const u8 = null;
    var count: usize = 0;
    const Rule = struct { []const u8, bool };
    const rules = [_]Rule{
        .{ "B", isBase(u, c) },
        .{ "N", eq(c.isc, "Brahmi_Joining_Number") },
        .{ "GB", isBaseOther(u, c) },
        .{ "CGJ", isCgj(c) },
        .{ "F", (eq(c.isc, "Consonant_Final") and !eq(c.gc, "Lo")) or eq(c.isc, "Consonant_Succeeding_Repha") },
        .{ "FM", eq(c.isc, "Syllable_Modifier") },
        .{ "M", (eq(c.isc, "Consonant_Medial") and !eq(c.gc, "Lo")) or eq(c.isc, "Consonant_Initial_Postfixed") },
        .{ "CM", in(c.isc, &.{ "Nukta", "Gemination_Mark", "Consonant_Killer" }) },
        .{ "SUB", eq(c.isc, "Consonant_Subjoined") and !eq(c.gc, "Lo") },
        .{ "CS", eq(c.isc, "Consonant_With_Stacker") },
        .{ "H", eq(c.isc, "Virama") and !isHvm(u) },
        .{ "HVM", isHvm(u) },
        .{ "HN", eq(c.isc, "Number_Joiner") },
        .{ "IS", eq(c.isc, "Invisible_Stacker") and !isSakot(u) },
        .{ "G", eq(c.isc, "Hieroglyph") },
        .{ "HM", eq(c.isc, "Hieroglyph_Modifier") },
        .{ "HR", eq(c.isc, "Hieroglyph_Mirror") },
        .{ "J", eq(c.isc, "Hieroglyph_Joiner") },
        .{ "SB", in(c.isc, &.{ "Hieroglyph_Mark_Begin", "Hieroglyph_Segment_Begin" }) },
        .{ "SE", in(c.isc, &.{ "Hieroglyph_Mark_End", "Hieroglyph_Segment_End" }) },
        .{ "ZWNJ", eq(c.isc, "Non_Joiner") },
        .{ "O", (eq(c.gc, "Po") or in(c.isc, &.{ "Consonant_Dead", "Joiner", "Modifying_Letter", "Other" })) and
            !isBase(u, c) and !isBaseOther(u, c) and !isCgj(c) and !isSpace(u, c) and !eq(c.isc, "Symbol_Modifier") and !isWordJoiner(u, c) },
        .{ "SP", isSpace(u, c) },
        .{ "RK", eq(c.isc, "Reordering_Killer") },
        .{ "R", in(c.isc, &.{ "Consonant_Preceding_Repha", "Consonant_Prefixed" }) },
        .{ "Sk", isSakot(u) },
        .{ "SM", eq(c.isc, "Symbol_Modifier") },
        .{ "V", eq(c.isc, "Pure_Killer") or (!eq(c.gc, "Lo") and in(c.isc, &.{ "Vowel", "Vowel_Dependent" })) },
        .{ "VM", in(c.isc, &.{ "Tone_Mark", "Cantillation_Mark", "Register_Shifter", "Visarga" }) or (!eq(c.gc, "Lo") and eq(c.isc, "Bindu")) },
        .{ "WJ", isWordJoiner(u, c) },
    };
    for (rules) |r| if (r[1]) {
        found = r[0];
        count += 1;
    };
    if (count != 1) {
        std.debug.print("U+{X:0>4}: {d} USE categories ({s} {s} {c} {s})\n", .{ u, count, c.isc, c.gc, c.jt, c.ipc });
        return error.AmbiguousUseCategory;
    }
    return found.?;
}

/// 有位置子类的类别：后缀 → 哪些 Indic_Positional_Category
const Position = struct { []const u8, []const []const u8 };
fn positions(cat: []const u8) ?[]const Position {
    const table = [_]struct { []const u8, []const Position }{
        .{ "F", &.{ .{ "Abv", &.{"Top"} }, .{ "Blw", &.{"Bottom"} }, .{ "Pst", &.{"Right"} } } },
        .{ "M", &.{ .{ "Abv", &.{"Top"} }, .{ "Blw", &.{ "Bottom", "Bottom_And_Left", "Bottom_And_Right" } }, .{ "Pst", &.{"Right"} }, .{ "Pre", &.{ "Left", "Top_And_Bottom_And_Left" } } } },
        .{ "CM", &.{ .{ "Abv", &.{"Top"} }, .{ "Blw", &.{ "Bottom", "Overstruck" } } } },
        .{ "V", &.{
            .{ "Abv", &.{ "Top", "Top_And_Bottom", "Top_And_Bottom_And_Right", "Top_And_Right" } },
            .{ "Blw", &.{ "Bottom", "Overstruck", "Bottom_And_Right" } },
            .{ "Pst", &.{"Right"} },
            .{ "Pre", &.{ "Left", "Top_And_Left", "Top_And_Left_And_Right", "Left_And_Right" } },
        } },
        .{ "VM", &.{ .{ "Abv", &.{"Top"} }, .{ "Blw", &.{ "Bottom", "Overstruck" } }, .{ "Pst", &.{"Right"} }, .{ "Pre", &.{"Left"} } } },
        .{ "SM", &.{ .{ "Abv", &.{"Top"} }, .{ "Blw", &.{"Bottom"} } } },
        .{ "FM", &.{ .{ "Abv", &.{"Top"} }, .{ "Blw", &.{"Bottom"} }, .{ "Pst", &.{"Not_Applicable"} } } },
    };
    for (table) |t| if (eq(t[0], cat)) return t[1];
    return null;
}

pub fn generate(init: std.process.Init) !void {
    var arena_state = std.heap.ArenaAllocator.init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const chars = try arena.alloc(Char, n);
    @memset(chars, .{});
    try load(init, arena, chars, "third_party/unicode/IndicSyllabicCategory.txt", .isc, false);
    try load(init, arena, chars, "third_party/unicode/IndicPositionalCategory.txt", .ipc, false);
    try load(init, arena, chars, "third_party/unicode/ArabicShaping.txt", .jt, false);
    try load(init, arena, chars, "third_party/unicode/DerivedCoreProperties.txt", .di, false);
    try load(init, arena, chars, "third_party/unicode/UnicodeData.txt", .gc, false);
    try load(init, arena, chars, "third_party/unicode/Scripts.txt", .script, false);
    try load(init, arena, chars, "third_party/harfbuzz/ms-use/IndicSyllabicCategory-Additional.txt", .isc, true);
    try load(init, arena, chars, "third_party/harfbuzz/ms-use/IndicPositionalCategory-Additional.txt", .ipc, true);
    for (generic_bases) |u| chars[u].listed = true;

    const table = try arena.alloc(u8, n);
    @memset(table, 0);
    var assigned: usize = 0;
    for (chars, 0..) |c0, ui| {
        if (!c0.listed or in(c0.script, &disabled_scripts)) continue;
        const u: u32 = @intCast(ui);
        var c = c0;
        // Unicode 没给音节类别但有位置类别的几个（同 gen-use-table.py 的 TODO 修正）
        if (u >= 0x1CE2 and u <= 0x1CE8) c.isc = "Cantillation_Mark";
        if ((u >= 0x0F18 and u <= 0x0F19) or (u >= 0x0F3E and u <= 0x0F3F)) c.isc = "Vowel_Dependent";
        if (u == 0x1CED) c.isc = "Tone_Mark";
        const cat = try classify(u, c);
        if (u == 0x11302 or u == 0x11303 or u == 0x114C1) c.ipc = "Top";
        var name_buf: [16]u8 = undefined;
        var name: []const u8 = cat;
        if (positions(cat)) |ps| {
            const suffix = for (ps) |p| {
                if (in(c.ipc, p[1])) break p[0];
            } else {
                std.debug.print("U+{X:0>4}: no position for {s} ({s})\n", .{ u, cat, c.ipc });
                return error.UnknownUsePosition;
            };
            name = try std.fmt.bufPrint(&name_buf, "{s}{s}", .{ cat, suffix });
        }
        table[u] = try categoryNumber(name);
        assigned += 1;
    }

    var output: std.Io.Writer.Allocating = .init(init.gpa);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! 生成自 Unicode 18.0.0 和微软 ms-use 的补充表（USE 类别，编号同 src/text/shapers/use.zig 的 Category）。" ++
        "不要手改，运行 zig build gen-unicode。数据许可见 third_party/unicode/LICENSE.txt 和 third_party/harfbuzz/ms-use/COPYING。\n// zig fmt: off\n");
    try w.print("pub const block = {d};\n", .{ucd.block});
    const bytes = try ucd.emitTable(arena, w, "category", table);
    const constraints = try vowelConstraints(init, arena, w);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/shapers/use_data.zig", .data = output.written() });
    std.debug.print("use: {d} characters, {d} bytes, {d} vowel constraints\n", .{ assigned, bytes, constraints });
}

// ---- 元音约束（同 gen-vowel-constraints.py）----

/// 同 gen-vowel-constraints.py 的 ConstraintSet：要么是一个序列，要么是“第一个码点 → 子集”的字典。
/// 插入规则照抄（含它和插入顺序有关的地方），得到的序列集合才和 HarfBuzz 生成的代码一致
const Constraint = struct {
    seq: ?[]const u32,
    children: std.AutoArrayHashMapUnmanaged(u32, *Constraint) = .empty,

    fn add(c: *Constraint, arena: std.mem.Allocator, s: []const u32) !void {
        if (s.len == 0) return;
        if (c.seq) |l| {
            if (l.len >= s.len and std.mem.eql(u32, l[0..s.len], s)) {
                c.seq = s;
                return;
            } else if (!(s.len >= l.len and std.mem.eql(u32, s[0..l.len], l))) {
                const child = try arena.create(Constraint);
                child.* = .{ .seq = l[1..] };
                c.seq = null;
                try c.children.put(arena, l[0], child);
            } else return;
        }
        if (c.children.get(s[0])) |child| return child.add(arena, s[1..]);
        const child = try arena.create(Constraint);
        child.* = .{ .seq = s[1..] };
        try c.children.put(arena, s[0], child);
    }

    /// 所有完整的序列（prefix 是到这个节点为止的码点）
    fn collect(c: *const Constraint, arena: std.mem.Allocator, prefix: []const u32, out: *std.ArrayList([]const u32)) !void {
        if (c.seq) |l| return out.append(arena, try std.mem.concat(arena, u32, &.{ prefix, l }));
        const keys = try arena.dupe(u32, c.children.keys());
        std.mem.sort(u32, keys, {}, std.sort.asc(u32));
        for (keys) |k| try c.children.get(k).?.collect(arena, try std.mem.concat(arena, u32, &.{ prefix, &.{k} }), out);
    }
};

/// ms-use 的 IndicShapingInvalidCluster.txt：看起来像另一个元音的序列，整形时在最后一个码点前插虚线圆。
/// 按第一个码点的脚本分组、组内同生成器的前缀合并，输出「脚本标签 + 序列」
fn vowelConstraints(init: std.process.Init, arena: std.mem.Allocator, w: *std.Io.Writer) !usize {
    // 脚本长名 → 四字母代码
    var short: std.StringHashMapUnmanaged([]const u8) = .empty;
    {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "third_party/unicode/PropertyValueAliases.txt", arena, .limited(4 << 20));
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = ucd.Fields.of(line);
            if (f.len >= 3 and eq(f.items[0], "sc")) try short.put(arena, f.items[2], f.items[1]);
        }
    }
    const scripts = try arena.alloc([]const u8, n);
    @memset(scripts, "Unknown");
    {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "third_party/unicode/Scripts.txt", arena, .limited(4 << 20));
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = ucd.Fields.of(line);
            if (f.len < 2 or f.items[0].len == 0) continue;
            const r = try ucd.range(f.items[0]);
            @memset(scripts[r[0] .. r[1] + 1], f.items[1]);
        }
    }
    var sets: std.StringArrayHashMapUnmanaged(*Constraint) = .empty;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "third_party/harfbuzz/ms-use/IndicShapingInvalidCluster.txt", arena, .limited(1 << 20));
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const content = line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len];
        const field = content[0 .. std.mem.indexOfScalar(u8, content, ';') orelse content.len];
        var cps: std.ArrayList(u32) = .empty;
        var it = std.mem.tokenizeAny(u8, field, " \t\r");
        while (it.next()) |t| try cps.append(arena, try std.fmt.parseInt(u32, t, 16));
        if (cps.items.len == 0) continue;
        if (cps.items.len < 2) return error.ShortConstraint;
        const script = short.get(scripts[cps.items[0]]) orelse return error.UnknownScript;
        const gop = try sets.getOrPut(arena, script);
        if (!gop.found_existing) {
            gop.value_ptr.* = try arena.create(Constraint);
            gop.value_ptr.*.* = .{ .seq = cps.items };
        } else try gop.value_ptr.*.add(arena, cps.items);
    }
    try w.writeAll("/// 元音约束（ms-use 的 IndicShapingInvalidCluster.txt）：脚本里这些序列在最后一个码点前插虚线圆；同一脚本的连着放\n" ++
        "pub const VowelConstraint = struct { script: *const [4]u8, seq: []const u21 };\npub const vowel_constraints = [_]VowelConstraint{\n");
    var total: usize = 0;
    for (sets.keys(), sets.values()) |script, set| {
        var seqs: std.ArrayList([]const u32) = .empty;
        try set.collect(arena, &.{}, &seqs);
        for (seqs.items) |s| {
            try w.print("    .{{ .script = \"{s}\", .seq = &.{{", .{script});
            for (s, 0..) |cp, i| try w.print("{s}0x{X:0>4}", .{ if (i == 0) " " else ", ", cp });
            try w.writeAll(" } },\n");
            total += 1;
        }
    }
    try w.writeAll("};\n");
    return total;
}
