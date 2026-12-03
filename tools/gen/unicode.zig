//! 从 Unicode 18 的官方属性文件生成查询表：
//! - `src/text/unicode/grapheme_data.zig`：扩展字素簇的属性（同一页 256 个码点，属性完全一样的页共用）；
//! - `src/text/unicode/data.zig`：整形用的一般类别、组合类、脚本（各一张两级 u8 表，块 128 个码点、相同的块共用），
//!   镜像字符、规范分解（一步）和组合（排好序的数组，二分查；韩文音节按算法、不进表）；
//! - `src/text/shapers/arabic_data.zig`：阿拉伯整形器的连写类型和回退用的呈现形式；
//! - `src/text/shapers/use_data.zig`：USE 类别和元音约束（见 use.zig）；
//! - `src/text/shapers/indic_data.zig`：印度系 / 高棉 / 缅甸的类别和位置（见 indic.zig）。
const std = @import("std");

const Break = enum(u4) { Other, CR, LF, Control, Extend, ZWJ, Regional_Indicator, Prepend, SpacingMark, L, V, T, LV, LVT };
const Indic = enum(u2) { None, Consonant, Extend, Linker };
const Property = packed struct(u8) { kind: Break = .Other, indic: Indic = .None, pictographic: bool = false, padding: u1 = 0 };

fn load(init: std.process.Init, table: []Property, file: []const u8, kind: enum { grapheme, indic, emoji }) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, file, init.gpa, .limited(4 << 20));
    defer init.gpa.free(bytes);
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const content = std.mem.trim(u8, line[0 .. std.mem.findScalar(u8, line, '#') orelse line.len], " \r\t");
        if (content.len == 0) continue;
        var fields = std.mem.tokenizeAny(u8, content, "; \t\r");
        const span = fields.next() orelse return error.MissingRange;
        const name = fields.next() orelse return error.MissingProperty;
        if (kind == .indic and !std.mem.eql(u8, name, "InCB")) continue;
        if (kind == .emoji and !std.mem.eql(u8, name, "Extended_Pictographic")) continue;
        var bounds = std.mem.splitSequence(u8, span, "..");
        const first = try std.fmt.parseInt(u32, bounds.next().?, 16);
        const last = if (bounds.next()) |end| try std.fmt.parseInt(u32, end, 16) else first;
        if (last < first or last >= table.len) return error.InvalidRange;
        const affected = table[first .. last + 1];
        switch (kind) {
            .grapheme => {
                const value = std.meta.stringToEnum(Break, name) orelse return error.UnknownProperty;
                for (affected) |*p| p.kind = value;
            },
            .indic => {
                const value = std.meta.stringToEnum(Indic, fields.next() orelse return error.MissingProperty) orelse return error.UnknownProperty;
                for (affected) |*p| p.indic = value;
            },
            .emoji => for (affected) |*p| {
                p.pictographic = true;
            },
        }
    }
}

pub fn enumDecl(w: *std.Io.Writer, comptime E: type, label: []const u8) !void {
    try w.print("pub const {s} = enum(u{d}) {{ ", .{ label, @bitSizeOf(E) });
    for (@typeInfo(E).@"enum".field_names) |name| try w.print("{s}, ", .{name});
    try w.writeAll("};\n");
}

pub fn row(w: *std.Io.Writer, values: anytype) !void {
    for (values, 0..) |v, i| {
        if (i % 32 == 0) try w.writeAll("\n    ");
        try w.print("{d},", .{v});
    }
    try w.writeByte('\n');
}

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const all = try a.alloc(Property, 0x110000);
    defer a.free(all);
    @memset(all, .{});
    try load(init, all, "third_party/unicode/GraphemeBreakProperty.txt", .grapheme);
    try load(init, all, "third_party/unicode/DerivedCoreProperties.txt", .indic);
    try load(init, all, "third_party/unicode/emoji-data.txt", .emoji);
    var pages: std.array_hash_map.Auto([256]u8, void) = .empty;
    defer pages.deinit(a);
    var indices: [0x1100]u16 = undefined;
    for (&indices, 0..) |*index, i| {
        const key: [256]u8 = std.mem.sliceAsBytes(all[i * 256 ..][0..256])[0..256].*;
        const entry = try pages.getOrPut(a, key);
        index.* = @intCast(entry.index);
    }
    var output: std.Io.Writer.Allocating = .init(a);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! 生成自 Unicode 18.0.0。不要手改，运行 zig build gen-unicode。数据许可见 third_party/unicode/LICENSE.txt。\n// zig fmt: off\n");
    try enumDecl(w, Break, "Break");
    try enumDecl(w, Indic, "Indic");
    const index_bits: usize = if (pages.count() <= 256) 8 else 16;
    try w.print("pub const index = [_]u{d}{{", .{index_bits});
    try row(w, &indices);
    try w.writeAll("};\npub const pages = [_][256]u8{\n");
    for (pages.keys()) |page| {
        try w.writeAll(".{");
        try row(w, &page);
        try w.writeAll("},\n");
    }
    try w.writeAll("};\n");
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/unicode/grapheme_data.zig", .data = output.written() });
    std.debug.print("grapheme: {d} pages, {d} bytes\n", .{ pages.count(), pages.count() * 256 + indices.len * (index_bits / 8) });
    try shapingData(init);
    try arabicData(init);
    try @import("use.zig").generate(init);
    try @import("indic.zig").generate(init);
    try @import("segment.zig").generate(init);
}

// ───────────── 阿拉伯整形器的数据 ─────────────

/// 连写类型的编号（和 src/text/shapers/arabic.zig 的 JoiningType 一致）：U L R D(=C) 阿拉夫组 达拉特-里什组 T X（X 是没列出的，按一般类别取 U 或 T）
const joining_x = 7;

/// HarfBuzz 的回退整形只用这些连字（gen-arabic-table.py 的 LIGATURES）
const fallback_ligatures = [_]u32{
    0xF2EE, 0xFC08, 0xFC0E, 0xFC12, 0xFC32, 0xFC3F, 0xFC40, 0xFC41, 0xFC42, 0xFC43, 0xFC44, 0xFC4E, 0xFC5E, 0xFC60, 0xFC61, 0xFC62,
    0xFC6A, 0xFC6D, 0xFC6F, 0xFC70, 0xFC73, 0xFC75, 0xFC86, 0xFC8F, 0xFC91, 0xFC94, 0xFC9C, 0xFC9D, 0xFC9E, 0xFC9F, 0xFCA1, 0xFCA2,
    0xFCA3, 0xFCA4, 0xFCA8, 0xFCAA, 0xFCAC, 0xFCB0, 0xFCC9, 0xFCCA, 0xFCCB, 0xFCCC, 0xFCCD, 0xFCCE, 0xFCCF, 0xFCD0, 0xFCD1, 0xFCD2,
    0xFCD3, 0xFCD5, 0xFCDA, 0xFCDB, 0xFCDC, 0xFCDD, 0xFD30, 0xFD88, 0xFEF5, 0xFEF6, 0xFEF7, 0xFEF8, 0xFEF9, 0xFEFA, 0xFEFB, 0xFEFC,
    0xF201, 0xF211,
};

/// 三个私用区的连字（旧字体里用，HarfBuzz 补进 UnicodeData 一起处理）
const pua_ligature_lines = [_][]const u8{
    "F201;PUA ARABIC LIGATURE LELLAH ISOLATED FORM;Lo;0;AL;<isolated> 0644 0644 0647;;;;N;;;;;",
    "F211;PUA ARABIC LIGATURE LAM WITH MEEM WITH JEEM INITIAL FORM;Lo;0;AL;<initial> 0644 0645 062C;;;;N;;;;;",
    "F2EE;PUA ARABIC LIGATURE SHADDA WITH FATHATAN ISOLATED FORM;Lo;0;AL;<isolated> 0020 064B 0651;;;;N;;;;;",
};

/// 生成 src/text/shapers/arabic_data.zig：连写类型表（ArabicShaping.txt），和回退整形用的呈现形式与连字
/// （UnicodeData 里 <initial> / <medial> / <final> / <isolated> 的兼容分解，同 HarfBuzz 的 gen-arabic-table.py）
fn arabicData(init: std.process.Init) !void {
    const a = init.gpa;
    const jt = try a.alloc(u8, 0x110000);
    defer a.free(jt);
    @memset(jt, joining_x);
    {
        const bytes = try readFile(init, "third_party/unicode/ArabicShaping.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = Fields.of(line);
            if (f.len < 4 or f.items[0].len == 0) continue;
            const cp = try std.fmt.parseInt(u32, f.items[0], 16);
            jt[cp] = if (std.mem.eql(u8, f.items[3], "ALAPH")) 4 else if (std.mem.eql(u8, f.items[3], "DALATH RISH")) 5 else switch (f.items[2][0]) {
                'U' => 0,
                'L' => 1,
                'R' => 2,
                'D', 'C' => 3,
                'T' => 6,
                else => return error.UnknownJoiningType,
            };
        }
    }

    // 呈现形式：基字符 → [initial, medial, final, isolated]；连字：分量序列 → 各形式的连字字符（保持在 UnicodeData 里出现的顺序）
    const Shape = enum { initial, medial, final, isolated, mark };
    var shapes: std.AutoArrayHashMapUnmanaged(u32, [4]u32) = .empty;
    defer shapes.deinit(a);
    const LigKey = struct { cps: [3]u32, len: u8 };
    const LigForms = std.ArrayList(struct { shape: Shape, c: u32 });
    var ligatures: std.AutoArrayHashMapUnmanaged(LigKey, LigForms) = .empty;
    defer {
        for (ligatures.values()) |*v| v.deinit(a);
        ligatures.deinit(a);
    }
    const ud = try readFile(init, "third_party/unicode/UnicodeData.txt");
    defer a.free(ud);
    var all_lines: std.ArrayList([]const u8) = .empty;
    defer all_lines.deinit(a);
    var ud_lines = std.mem.tokenizeScalar(u8, ud, '\n');
    while (ud_lines.next()) |l| try all_lines.append(a, l);
    for (pua_ligature_lines) |l| try all_lines.append(a, l);
    for (all_lines.items) |line| {
        const f = Fields.of(line);
        if (f.len < 6 or f.items[5].len == 0 or f.items[5][0] != '<') continue;
        var parts = std.mem.tokenizeScalar(u8, f.items[5], ' ');
        const tag_str = parts.next().?;
        var shape: Shape = if (std.mem.eql(u8, tag_str, "<initial>")) .initial else if (std.mem.eql(u8, tag_str, "<medial>")) .medial else if (std.mem.eql(u8, tag_str, "<final>")) .final else if (std.mem.eql(u8, tag_str, "<isolated>")) .isolated else continue;
        var key: LigKey = .{ .cps = .{ 0, 0, 0 }, .len = 0 };
        var items: [32]u32 = undefined;
        var n: usize = 0;
        while (parts.next()) |p| : (n += 1) {
            if (n == items.len) return error.LongDecomposition;
            items[n] = try std.fmt.parseInt(u32, p, 16);
        }
        const c = try std.fmt.parseInt(u32, f.items[0], 16);
        if (n != 1) {
            // 标记连字以空格开头、按视觉顺序：去掉空格、反过来
            if (items[0] == 0x20) {
                std.mem.reverse(u32, items[1..n]);
                std.mem.copyForwards(u32, items[0 .. n - 1], items[1..n]);
                n -= 1;
                shape = .mark;
            }
            if (std.mem.indexOfScalar(u32, &fallback_ligatures, c) == null) continue;
            if (n > 3) return error.LongLigature;
            @memcpy(key.cps[0..n], items[0..n]);
            key.len = @intCast(n);
            const gop = try ligatures.getOrPut(a, key);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(a, .{ .shape = shape, .c = c });
        } else {
            const gop = try shapes.getOrPut(a, items[0]);
            if (!gop.found_existing) gop.value_ptr.* = .{ 0, 0, 0, 0 };
            gop.value_ptr[@intFromEnum(shape)] = c;
        }
    }
    var min_u: u32 = std.math.maxInt(u32);
    var max_u: u32 = 0;
    for (shapes.keys()) |k| {
        min_u = @min(min_u, k);
        max_u = @max(max_u, k);
    }
    // 连字换成呈现形式之间的替换：两个分量的、两个分量的标记连字、三个分量的
    const Lig = struct { first: u32, rest: [2]u32, lig: u32 };
    var lig2: std.ArrayList(Lig) = .empty;
    defer lig2.deinit(a);
    var lig_mark2: std.ArrayList(Lig) = .empty;
    defer lig_mark2.deinit(a);
    var lig3: std.ArrayList(Lig) = .empty;
    defer lig3.deinit(a);
    const form = struct {
        fn f(s: *const std.AutoArrayHashMapUnmanaged(u32, [4]u32), cp: u32, which: Shape) u32 {
            return (s.get(cp) orelse return 0)[@intFromEnum(which)];
        }
    }.f;
    for (ligatures.keys(), ligatures.values()) |k, forms| {
        for (forms.items) |fm| {
            if (k.len == 3) {
                const l: Lig = switch (fm.shape) {
                    .isolated => .{ .first = form(&shapes, k.cps[0], .initial), .rest = .{ form(&shapes, k.cps[1], .medial), form(&shapes, k.cps[2], .final) }, .lig = fm.c },
                    .final => .{ .first = form(&shapes, k.cps[0], .medial), .rest = .{ form(&shapes, k.cps[1], .medial), form(&shapes, k.cps[2], .final) }, .lig = fm.c },
                    .initial => .{ .first = form(&shapes, k.cps[0], .initial), .rest = .{ form(&shapes, k.cps[1], .medial), form(&shapes, k.cps[2], .medial) }, .lig = fm.c },
                    else => return error.UnexpectedShape,
                };
                try lig3.append(a, l);
            } else if (k.len == 2) {
                const l: Lig = switch (fm.shape) {
                    .mark => {
                        try lig_mark2.append(a, .{ .first = k.cps[0], .rest = .{ k.cps[1], 0 }, .lig = fm.c });
                        continue;
                    },
                    .isolated => .{ .first = form(&shapes, k.cps[0], .initial), .rest = .{ form(&shapes, k.cps[1], .final), 0 }, .lig = fm.c },
                    .final => .{ .first = form(&shapes, k.cps[0], .medial), .rest = .{ form(&shapes, k.cps[1], .final), 0 }, .lig = fm.c },
                    .initial => .{ .first = form(&shapes, k.cps[0], .initial), .rest = .{ form(&shapes, k.cps[1], .medial), 0 }, .lig = fm.c },
                    else => return error.UnexpectedShape,
                };
                try lig2.append(a, l);
            } else return error.UnexpectedLigature;
        }
    }
    // 按第一个分量稳定排序（同一个第一分量的连字保持原来的先后，先匹配的先试）
    for ([_]*std.ArrayList(Lig){ &lig2, &lig_mark2, &lig3 }) |list| std.sort.insertion(Lig, list.items, {}, struct {
        fn lt(_: void, x: Lig, y: Lig) bool {
            return x.first < y.first;
        }
    }.lt);

    var output: std.Io.Writer.Allocating = .init(a);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! 生成自 Unicode 18.0.0（阿拉伯整形器：连写类型、回退整形用的呈现形式和连字）。不要手改，运行 zig build gen-unicode。数据许可见 third_party/unicode/LICENSE.txt。\n// zig fmt: off\n");
    try w.print("pub const block = {d};\n", .{block});
    const jt_bytes = try emitTable(a, w, "joining", jt);
    try w.print("/// 呈现形式：U+{X:0>4}..U+{X:0>4} 每个字符的 [initial, medial, final, isolated]（0 是没有）\npub const shaping_first = 0x{X};\npub const shaping = [_][4]u16{{", .{ min_u, max_u, min_u });
    var u = min_u;
    while (u <= max_u) : (u += 1) {
        if ((u - min_u) % 4 == 0) try w.writeAll("\n    ");
        const s = shapes.get(u) orelse [4]u32{ 0, 0, 0, 0 };
        try w.print(".{{0x{X},0x{X},0x{X},0x{X}}},", .{ s[0], s[1], s[2], s[3] });
    }
    try w.writeAll("\n};\n");
    const lists = [_]struct { []const u8, []const u8, []const Lig, usize }{
        .{ "两个分量的连字（分量是呈现形式）：[第一, 第二, 连字]", "ligatures2", lig2.items, 2 },
        .{ "两个分量的标记连字（分量是普通字符）：[第一, 第二, 连字]", "mark_ligatures2", lig_mark2.items, 2 },
        .{ "三个分量的连字：[第一, 第二, 第三, 连字]", "ligatures3", lig3.items, 3 },
    };
    inline for (lists) |l| {
        try w.print("/// {s}，按第一个分量排好\npub const {s} = [_][{d}]u16{{", .{ l[0], l[1], l[3] + 1 });
        for (l[2], 0..) |x, i| {
            if (i % 4 == 0) try w.writeAll("\n    ");
            if (l[3] == 2) try w.print(".{{0x{X},0x{X},0x{X}}},", .{ x.first, x.rest[0], x.lig }) else try w.print(".{{0x{X},0x{X},0x{X},0x{X}}},", .{ x.first, x.rest[0], x.rest[1], x.lig });
        }
        try w.writeAll("\n};\n");
    }
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/shapers/arabic_data.zig", .data = output.written() });
    std.debug.print("arabic: joining {d} bytes, {d} shapes, {d}+{d}+{d} ligatures\n", .{ jt_bytes, max_u - min_u + 1, lig2.items.len, lig_mark2.items.len, lig3.items.len });
}

// ───────────── 整形用的属性 ─────────────

/// 一般类别：顺序同 HarfBuzz 的 hb_unicode_general_category_t（整形器按这个数值比较、拼位掩码）
const Gc = enum(u8) { Cc, Cf, Cn, Co, Cs, Ll, Lm, Lo, Lt, Lu, Mc, Me, Mn, Nd, Nl, No, Pc, Pd, Pe, Pf, Pi, Po, Ps, Sc, Sk, Sm, So, Zl, Zp, Zs };

pub const block = 128;

pub fn readFile(init: std.process.Init, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(8 << 20));
}

/// 每行去掉注释、按分号切字段（去空格）
pub const Fields = struct {
    items: [16][]const u8 = undefined,
    len: usize = 0,
    pub fn of(line: []const u8) Fields {
        var f: Fields = .{};
        const content = line[0 .. std.mem.findScalar(u8, line, '#') orelse line.len];
        var it = std.mem.splitScalar(u8, content, ';');
        while (it.next()) |raw| {
            if (f.len == f.items.len) break;
            f.items[f.len] = std.mem.trim(u8, raw, " \t\r");
            f.len += 1;
        }
        return f;
    }
};

pub fn range(s: []const u8) ![2]u32 {
    var b = std.mem.splitSequence(u8, s, "..");
    const first = try std.fmt.parseInt(u32, b.next().?, 16);
    const last = if (b.next()) |e| try std.fmt.parseInt(u32, e, 16) else first;
    return .{ first, last };
}

/// 两级 u8 表：块索引（u16）+ 去重后的块
pub fn emitTable(a: std.mem.Allocator, w: *std.Io.Writer, name: []const u8, values: []const u8) !usize {
    var blocks: std.array_hash_map.Auto([block]u8, void) = .empty;
    defer blocks.deinit(a);
    var idx: std.ArrayList(u16) = .empty;
    defer idx.deinit(a);
    var i: usize = 0;
    while (i < values.len) : (i += block) {
        const e = try blocks.getOrPut(a, values[i..][0..block].*);
        try idx.append(a, @intCast(e.index));
    }
    try w.print("pub const {s}_index = [_]u16{{", .{name});
    try row(w, idx.items);
    try w.print("}};\npub const {s}_blocks = [_][{d}]u8{{\n", .{ name, block });
    for (blocks.keys()) |bk| {
        try w.writeAll(".{");
        try row(w, &bk);
        try w.writeAll("},\n");
    }
    try w.writeAll("};\n");
    return idx.items.len * 2 + blocks.count() * block;
}

fn shapingData(init: std.process.Init) !void {
    const a = init.gpa;
    const n = 0x110000;
    const gc = try a.alloc(u8, n);
    defer a.free(gc);
    @memset(gc, @intFromEnum(Gc.Cn));
    const ccc = try a.alloc(u8, n);
    defer a.free(ccc);
    @memset(ccc, 0);
    const sc = try a.alloc(u8, n);
    defer a.free(sc);
    @memset(sc, 0);
    const Decomp = struct { cp: u32, a: u32, b: u32 };
    var decomps: std.ArrayList(Decomp) = .empty;
    defer decomps.deinit(a);

    // UnicodeData：码点;名字;类别;组合类;双向;分解;…；「<…, First>」和「<…, Last>」是一段范围
    {
        const bytes = try readFile(init, "third_party/unicode/UnicodeData.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        var range_start: ?u32 = null;
        while (lines.next()) |line| {
            const f = Fields.of(line);
            if (f.len < 6) continue;
            const cp = try std.fmt.parseInt(u32, f.items[0], 16);
            const cat = std.meta.stringToEnum(Gc, f.items[2]) orelse return error.UnknownCategory;
            const class = try std.fmt.parseInt(u8, f.items[3], 10);
            const first = if (std.mem.endsWith(u8, f.items[1], ", Last>")) range_start orelse cp else cp;
            range_start = if (std.mem.endsWith(u8, f.items[1], ", First>")) cp else null;
            for (first..cp + 1) |c| {
                gc[c] = @intFromEnum(cat);
                ccc[c] = class;
            }
            // 规范分解（不带 <标签> 的）：一到两个码点
            const dm = f.items[5];
            if (dm.len > 0 and dm[0] != '<') {
                var parts = std.mem.tokenizeScalar(u8, dm, ' ');
                const x = try std.fmt.parseInt(u32, parts.next().?, 16);
                const y = if (parts.next()) |p| try std.fmt.parseInt(u32, p, 16) else 0;
                try decomps.append(a, .{ .cp = cp, .a = x, .b = y });
            }
        }
    }

    // 脚本：Scripts.txt 用长名字，PropertyValueAliases 的「sc ; Latn ; Latin」换成四字母代码；编号 0 是 Zzzz（Unknown）
    var script_tags: std.ArrayList([]const u8) = .empty;
    defer script_tags.deinit(a);
    var long_to_short: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer long_to_short.deinit(a);
    const aliases = try readFile(init, "third_party/unicode/PropertyValueAliases.txt");
    defer a.free(aliases);
    {
        var lines = std.mem.tokenizeScalar(u8, aliases, '\n');
        while (lines.next()) |line| {
            const f = Fields.of(line);
            if (f.len < 3 or !std.mem.eql(u8, f.items[0], "sc")) continue;
            try long_to_short.put(a, f.items[2], f.items[1]);
        }
    }
    try script_tags.append(a, "Zzzz");
    {
        const bytes = try readFile(init, "third_party/unicode/Scripts.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = Fields.of(line);
            if (f.len < 2 or f.items[0].len == 0) continue;
            const short = long_to_short.get(f.items[1]) orelse return error.UnknownScript;
            const id: u8 = for (script_tags.items, 0..) |t, i| {
                if (std.mem.eql(u8, t, short)) break @intCast(i);
            } else blk: {
                try script_tags.append(a, short);
                break :blk @intCast(script_tags.items.len - 1);
            };
            const r = try range(f.items[0]);
            @memset(sc[r[0] .. r[1] + 1], id);
        }
    }

    // 镜像：BidiMirroring.txt 的「0028; 0029」
    var mirrors: std.ArrayList([2]u32) = .empty;
    defer mirrors.deinit(a);
    {
        const bytes = try readFile(init, "third_party/unicode/BidiMirroring.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = Fields.of(line);
            if (f.len < 2 or f.items[0].len == 0) continue;
            try mirrors.append(a, .{ try std.fmt.parseInt(u32, f.items[0], 16), try std.fmt.parseInt(u32, f.items[1], 16) });
        }
    }

    // 组合：两个码点的规范分解反过来，去掉 Full_Composition_Exclusion 的
    const exclusion = try a.alloc(bool, n);
    defer a.free(exclusion);
    @memset(exclusion, false);
    {
        const bytes = try readFile(init, "third_party/unicode/DerivedNormalizationProps.txt");
        defer a.free(bytes);
        var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            const f = Fields.of(line);
            if (f.len < 2 or !std.mem.eql(u8, f.items[1], "Full_Composition_Exclusion")) continue;
            const r = try range(f.items[0]);
            @memset(exclusion[r[0] .. r[1] + 1], true);
        }
    }
    const Comp = struct { a: u32, b: u32, c: u32 };
    var comps: std.ArrayList(Comp) = .empty;
    defer comps.deinit(a);
    for (decomps.items) |d| if (d.b != 0 and !exclusion[d.cp]) try comps.append(a, .{ .a = d.a, .b = d.b, .c = d.cp });
    std.mem.sort(Comp, comps.items, {}, struct {
        fn lt(_: void, x: Comp, y: Comp) bool {
            return if (x.a != y.a) x.a < y.a else x.b < y.b;
        }
    }.lt);

    var output: std.Io.Writer.Allocating = .init(a);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! 生成自 Unicode 18.0.0（整形用的属性）。不要手改，运行 zig build gen-unicode。数据许可见 third_party/unicode/LICENSE.txt。\n// zig fmt: off\n");
    try w.print("pub const block = {d};\n", .{block});
    try enumDecl(w, Gc, "GeneralCategory");
    try w.writeAll("/// 脚本编号 → ISO 15924 四字母代码（0 是 Zzzz）\npub const script_tags = [_]*const [4]u8{");
    for (script_tags.items, 0..) |t, i| {
        if (i % 16 == 0) try w.writeAll("\n    ");
        try w.print("\"{s}\",", .{t});
    }
    try w.writeAll("\n};\n");
    var bytes: usize = 0;
    bytes += try emitTable(a, w, "gc", gc);
    bytes += try emitTable(a, w, "ccc", ccc);
    bytes += try emitTable(a, w, "sc", sc);
    try w.writeAll("/// 镜像字符：按码点排好序\npub const mirrors = [_][2]u21{");
    for (mirrors.items, 0..) |m, i| {
        if (i % 8 == 0) try w.writeAll("\n    ");
        try w.print(".{{0x{X},0x{X}}},", .{ m[0], m[1] });
    }
    try w.writeAll("\n};\n/// 规范分解一步：码点 → (a, b)，b 是 0 表示单个；按码点排好序\npub const decompositions = [_][3]u21{");
    for (decomps.items, 0..) |d, i| {
        if (i % 6 == 0) try w.writeAll("\n    ");
        try w.print(".{{0x{X},0x{X},0x{X}}},", .{ d.cp, d.a, d.b });
    }
    try w.writeAll("\n};\n/// 规范组合：(a, b) → c；按 (a, b) 排好序\npub const compositions = [_][3]u21{");
    for (comps.items, 0..) |c, i| {
        if (i % 6 == 0) try w.writeAll("\n    ");
        try w.print(".{{0x{X},0x{X},0x{X}}},", .{ c.a, c.b, c.c });
    }
    try w.writeAll("\n};\n");
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = "src/text/unicode/data.zig", .data = output.written() });
    std.debug.print("shaping: {d} scripts, tables {d} bytes, {d} mirrors, {d} decompositions, {d} compositions\n", .{ script_tags.items.len, bytes, mirrors.items.len, decomps.items.len, comps.items.len });
}
