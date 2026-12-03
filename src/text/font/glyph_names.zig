//! 字形名：post 表（格式 1、2；3 没有名字）和 CFF 的 charset（字形号 → 字符串号 → 标准字符串或字符串索引）。
//! 整形的验收输出（hb-shape 的格式）按名字写字形，调试时也好认。没有名字的字形由调用方写成 `gid<号>`（同 HarfBuzz）。
//! 按 OpenType 规范的 post 表和 Adobe 的 CFF 规范（技术说明 #5176）写；两张标准名表取自 read-fonts（fontations，MIT / Apache-2.0），
//! 一次性从 read-fonts 的 post.rs 和 ps/string.rs 提取后放在文件末尾（规范里的固定表，不会再变）。
//!
//!   var names = try GlyphNames.init(gpa, &font);
//!   defer names.deinit(gpa);
//!   if (names.get(glyph)) |n| ...
const std = @import("std");
const sfnt = @import("sfnt.zig");
const read = sfnt.read;
const Error = sfnt.Error;

pub const GlyphNames = struct {
    source: union(enum) {
        none,
        /// post 格式 1：前 258 个字形按 Mac 标准顺序
        mac_standard,
        /// post 格式 2：每个字形一个名字号（< 258 是 Mac 标准名，其余按顺序是表里的 Pascal 字符串）
        post2: struct { indices: []const u8, strings: []const []const u8 },
        /// CFF：每个字形的字符串号（< 391 是标准字符串，其余在字符串索引里）
        cff: struct { sids: []u16, strings: Index },
    } = .none,

    /// 先看 post（格式 1 / 2），没有名字再看 CFF 的 charset（同 HarfBuzz 的顺序）
    pub fn init(gpa: std.mem.Allocator, f: *const sfnt.Font) (Error || error{OutOfMemory})!GlyphNames {
        if (try f.table(sfnt.tag("post"))) |post| {
            switch (read(u32, post, 0) catch 0) {
                0x00010000 => return .{ .source = .mac_standard },
                0x00020000 => if (initPost2(gpa, post)) |n| return n else |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => {},
                },
                else => {},
            }
        }
        if (f.hasCff()) if (try f.table(sfnt.tag("CFF "))) |cff| return initCff(gpa, cff) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{},
        };
        return .{};
    }

    pub fn deinit(n: *GlyphNames, gpa: std.mem.Allocator) void {
        switch (n.source) {
            .post2 => |p| gpa.free(p.strings),
            .cff => |c| gpa.free(c.sids),
            else => {},
        }
        n.* = .{};
    }

    /// 字形的名字；没有（或名字是空的）返回 null
    pub fn get(n: *const GlyphNames, glyph: u32) ?[]const u8 {
        const name: []const u8 = switch (n.source) {
            .none => return null,
            .mac_standard => if (glyph < mac_names.len) mac_names[glyph] else return null,
            .post2 => |p| blk: {
                if (glyph >= p.indices.len / 2) return null;
                const i = std.mem.readInt(u16, p.indices[glyph * 2 ..][0..2], .big);
                if (i < mac_names.len) break :blk mac_names[i];
                const k = i - mac_names.len;
                if (k >= p.strings.len) return null;
                break :blk p.strings[k];
            },
            .cff => |c| blk: {
                if (glyph >= c.sids.len) return null;
                const sid = c.sids[glyph];
                if (sid < std_strings.len) break :blk std_strings[sid];
                break :blk c.strings.get(sid - std_strings.len) orelse return null;
            },
        };
        return if (name.len == 0) null else name;
    }

    fn initPost2(gpa: std.mem.Allocator, post: []const u8) (Error || error{OutOfMemory})!GlyphNames {
        const count = try read(u16, post, 32);
        const indices = try sfnt.slice(post, 34, @as(usize, count) * 2);
        // 表里的 Pascal 字符串按顺序编号；先数一遍再切出来
        var list: std.ArrayList([]const u8) = .empty;
        errdefer list.deinit(gpa);
        var at: usize = 34 + @as(usize, count) * 2;
        while (at < post.len) {
            const len = post[at];
            if (at + 1 + len > post.len) break;
            try list.append(gpa, post[at + 1 ..][0..len]);
            at += 1 + len;
        }
        return .{ .source = .{ .post2 = .{ .indices = indices, .strings = try list.toOwnedSlice(gpa) } } };
    }

    fn initCff(gpa: std.mem.Allocator, cff: []const u8) (Error || error{OutOfMemory})!GlyphNames {
        const hdr_size = try read(u8, cff, 2);
        const names = try Index.parse(cff, hdr_size);
        const top = try Index.parse(cff, names.end);
        const strings = try Index.parse(cff, top.end);
        const top_dict = top.get(0) orelse return error.Malformed;
        var charset_offset: ?usize = null;
        var charstrings_offset: ?usize = null;
        var it: DictIterator = .{ .data = top_dict };
        while (try it.next()) |entry| switch (entry.op) {
            15 => charset_offset = @intCast(@max(entry.operand, 0)),
            17 => charstrings_offset = @intCast(@max(entry.operand, 0)),
            // ROS：CID 字体的 charset 是 CID 不是字符串号，没有字形名
            1230 => return .{},
            else => {},
        };
        const charstrings = try Index.parse(cff, charstrings_offset orelse return error.Malformed);
        const glyphs = charstrings.count;
        const sids = try gpa.alloc(u16, glyphs);
        errdefer gpa.free(sids);
        @memset(sids, 0);
        const cs = charset_offset orelse 0;
        // 0、1、2 是预定义的 charset（ISOAdobe、Expert、ExpertSubset）：只有 ISOAdobe 是字符串号的恒等映射，按它处理
        if (cs <= 2) {
            for (sids, 0..) |*s, i| s.* = if (cs == 0 and i < 229) @intCast(i) else 0;
        } else {
            const format = try read(u8, cff, cs);
            var glyph: usize = 1;
            var at = cs + 1;
            switch (format) {
                0 => while (glyph < glyphs) : (glyph += 1) {
                    sids[glyph] = try read(u16, cff, at);
                    at += 2;
                },
                1, 2 => while (glyph < glyphs) {
                    const first = try read(u16, cff, at);
                    const left: usize = if (format == 1) try read(u8, cff, at + 2) else try read(u16, cff, at + 2);
                    at += if (format == 1) 3 else 4;
                    var k: usize = 0;
                    while (k <= left and glyph < glyphs) : ({
                        k += 1;
                        glyph += 1;
                    }) sids[glyph] = @intCast(first + k);
                },
                else => return error.Unsupported,
            }
        }
        return .{ .source = .{ .cff = .{ .sids = sids, .strings = strings } } };
    }
};

/// CFF 的索引（INDEX）：个数、偏移量的字节数、偏移数组和数据
pub const Index = struct {
    data: []const u8 = &.{},
    count: usize = 0,
    off_size: u8 = 1,
    offsets_at: usize = 0,
    data_at: usize = 0,
    /// 索引之后的位置
    end: usize = 0,

    pub fn parse(cff: []const u8, at: usize) Error!Index {
        const count = try read(u16, cff, at);
        if (count == 0) return .{ .data = cff, .end = at + 2 };
        const off_size = try read(u8, cff, at + 2);
        if (off_size < 1 or off_size > 4) return error.Malformed;
        var ix: Index = .{ .data = cff, .count = count, .off_size = off_size, .offsets_at = at + 3, .data_at = at + 3 + (@as(usize, count) + 1) * off_size - 1 };
        ix.end = ix.data_at + try ix.offset(count);
        if (ix.end > cff.len) return error.Malformed;
        return ix;
    }

    fn offset(ix: *const Index, i: usize) Error!usize {
        const at = ix.offsets_at + i * ix.off_size;
        var v: usize = 0;
        for (0..ix.off_size) |k| v = (v << 8) | try read(u8, ix.data, at + k);
        return v;
    }

    pub fn get(ix: *const Index, i: usize) ?[]const u8 {
        if (i >= ix.count) return null;
        const a = ix.offset(i) catch return null;
        const b = ix.offset(i + 1) catch return null;
        if (b < a or ix.data_at + b > ix.data.len) return null;
        return ix.data[ix.data_at + a .. ix.data_at + b];
    }
};

/// CFF 字典的遍历：操作数（整数；实数当 0）在前、操作符在后，这里只取每个操作符前最后一个操作数
const DictIterator = struct {
    data: []const u8,
    at: usize = 0,

    const Entry = struct { op: u16, operand: i32 };

    fn next(it: *DictIterator) Error!?Entry {
        var last: i32 = 0;
        while (it.at < it.data.len) {
            const b0 = it.data[it.at];
            switch (b0) {
                0...21 => {
                    it.at += 1;
                    var op: u16 = b0;
                    if (b0 == 12) {
                        op = 1200 + @as(u16, try read(u8, it.data, it.at));
                        it.at += 1;
                    }
                    return .{ .op = op, .operand = last };
                },
                28 => {
                    last = try read(i16, it.data, it.at + 1);
                    it.at += 3;
                },
                29 => {
                    last = try read(i32, it.data, it.at + 1);
                    it.at += 5;
                },
                30 => {
                    // 实数：半字节编码，0xF 结束
                    it.at += 1;
                    while (it.at < it.data.len) : (it.at += 1) {
                        const v = it.data[it.at];
                        if (v & 0x0F == 0x0F or v >> 4 == 0x0F) {
                            it.at += 1;
                            break;
                        }
                    }
                    last = 0;
                },
                32...246 => {
                    last = @as(i32, b0) - 139;
                    it.at += 1;
                },
                247...250 => {
                    last = (@as(i32, b0) - 247) * 256 + @as(i32, try read(u8, it.data, it.at + 1)) + 108;
                    it.at += 2;
                },
                251...254 => {
                    last = -(@as(i32, b0) - 251) * 256 - @as(i32, try read(u8, it.data, it.at + 1)) - 108;
                    it.at += 2;
                },
                else => return error.Malformed,
            }
        }
        return null;
    }
};

fn loadTestFont(comptime name: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(std.testing.io, "third_party/harfbuzz-shape-tests/in-house/fonts/" ++ name, std.testing.allocator, .limited(16 << 20));
}

test "字形名：post 格式 2、CFF 的 charset（名字对照 HarfBuzz 用例的期望输出）；系统字体的 post 格式 3 没有名字" {
    const t = std.testing;
    const Cmap = @import("cmap.zig").Cmap;
    {
        const data = try loadTestFont("187957e1a42ebc0d7dbcdef988433f14e3d3cd48.ttf");
        defer t.allocator.free(data);
        const f = try sfnt.Font.init(data, 0);
        var names = try GlyphNames.init(t.allocator, &f);
        defer names.deinit(t.allocator);
        const cmap = try Cmap.init(&f);
        try t.expectEqualStrings("a", names.get(cmap.glyph('a')).?);
        try t.expectEqualStrings("e", names.get(cmap.glyph('e')).?);
        try t.expectEqual(null, names.get(1_000_000));
    }
    {
        const data = try loadTestFont("FallbackPlus-Javanese-no-GDEF.otf");
        defer t.allocator.free(data);
        const f = try sfnt.Font.init(data, 0);
        try t.expect(f.hasCff());
        var names = try GlyphNames.init(t.allocator, &f);
        defer names.deinit(t.allocator);
        const cmap = try Cmap.init(&f);
        try t.expectEqualStrings("uniA995", names.get(cmap.glyph(0xA995)).?);
        try t.expectEqualStrings(".notdef", names.get(0).?);
    }
    {
        const data = try sfnt.loadSystemFontForTest("segoeui.ttf");
        defer t.allocator.free(data);
        const f = try sfnt.Font.init(data, 0);
        var names = try GlyphNames.init(t.allocator, &f);
        defer names.deinit(t.allocator);
        try t.expectEqual(null, names.get(0));
    }
}

// ─── 规范里的两张标准名表（取自 read-fonts） ───

/// post 表的 258 个 Mac 标准字形名
pub const mac_names = [_][]const u8{
    ".notdef", ".null", "nonmarkingreturn", "space", "exclam", "quotedbl", "numbersign", "dollar",
    "percent", "ampersand", "quotesingle", "parenleft", "parenright", "asterisk", "plus", "comma",
    "hyphen", "period", "slash", "zero", "one", "two", "three", "four",
    "five", "six", "seven", "eight", "nine", "colon", "semicolon", "less",
    "equal", "greater", "question", "at", "A", "B", "C", "D",
    "E", "F", "G", "H", "I", "J", "K", "L",
    "M", "N", "O", "P", "Q", "R", "S", "T",
    "U", "V", "W", "X", "Y", "Z", "bracketleft", "backslash",
    "bracketright", "asciicircum", "underscore", "grave", "a", "b", "c", "d",
    "e", "f", "g", "h", "i", "j", "k", "l",
    "m", "n", "o", "p", "q", "r", "s", "t",
    "u", "v", "w", "x", "y", "z", "braceleft", "bar",
    "braceright", "asciitilde", "Adieresis", "Aring", "Ccedilla", "Eacute", "Ntilde", "Odieresis",
    "Udieresis", "aacute", "agrave", "acircumflex", "adieresis", "atilde", "aring", "ccedilla",
    "eacute", "egrave", "ecircumflex", "edieresis", "iacute", "igrave", "icircumflex", "idieresis",
    "ntilde", "oacute", "ograve", "ocircumflex", "odieresis", "otilde", "uacute", "ugrave",
    "ucircumflex", "udieresis", "dagger", "degree", "cent", "sterling", "section", "bullet",
    "paragraph", "germandbls", "registered", "copyright", "trademark", "acute", "dieresis", "notequal",
    "AE", "Oslash", "infinity", "plusminus", "lessequal", "greaterequal", "yen", "mu",
    "partialdiff", "summation", "product", "pi", "integral", "ordfeminine", "ordmasculine", "Omega",
    "ae", "oslash", "questiondown", "exclamdown", "logicalnot", "radical", "florin", "approxequal",
    "Delta", "guillemotleft", "guillemotright", "ellipsis", "nonbreakingspace", "Agrave", "Atilde", "Otilde",
    "OE", "oe", "endash", "emdash", "quotedblleft", "quotedblright", "quoteleft", "quoteright",
    "divide", "lozenge", "ydieresis", "Ydieresis", "fraction", "currency", "guilsinglleft", "guilsinglright",
    "fi", "fl", "daggerdbl", "periodcentered", "quotesinglbase", "quotedblbase", "perthousand", "Acircumflex",
    "Ecircumflex", "Aacute", "Edieresis", "Egrave", "Iacute", "Icircumflex", "Idieresis", "Igrave",
    "Oacute", "Ocircumflex", "apple", "Ograve", "Uacute", "Ucircumflex", "Ugrave", "dotlessi",
    "circumflex", "tilde", "macron", "breve", "dotaccent", "ring", "cedilla", "hungarumlaut",
    "ogonek", "caron", "Lslash", "lslash", "Scaron", "scaron", "Zcaron", "zcaron",
    "brokenbar", "Eth", "eth", "Yacute", "yacute", "Thorn", "thorn", "minus",
    "multiply", "onesuperior", "twosuperior", "threesuperior", "onehalf", "onequarter", "threequarters", "franc",
    "Gbreve", "gbreve", "Idotaccent", "Scedilla", "scedilla", "Cacute", "cacute", "Ccaron",
    "ccaron", "dcroat",
};

/// CFF 的 391 个标准字符串
pub const std_strings = [_][]const u8{
    ".notdef", "space", "exclam", "quotedbl", "numbersign", "dollar", "percent", "ampersand",
    "quoteright", "parenleft", "parenright", "asterisk", "plus", "comma", "hyphen", "period",
    "slash", "zero", "one", "two", "three", "four", "five", "six",
    "seven", "eight", "nine", "colon", "semicolon", "less", "equal", "greater",
    "question", "at", "A", "B", "C", "D", "E", "F",
    "G", "H", "I", "J", "K", "L", "M", "N",
    "O", "P", "Q", "R", "S", "T", "U", "V",
    "W", "X", "Y", "Z", "bracketleft", "backslash", "bracketright", "asciicircum",
    "underscore", "quoteleft", "a", "b", "c", "d", "e", "f",
    "g", "h", "i", "j", "k", "l", "m", "n",
    "o", "p", "q", "r", "s", "t", "u", "v",
    "w", "x", "y", "z", "braceleft", "bar", "braceright", "asciitilde",
    "exclamdown", "cent", "sterling", "fraction", "yen", "florin", "section", "currency",
    "quotesingle", "quotedblleft", "guillemotleft", "guilsinglleft", "guilsinglright", "fi", "fl", "endash",
    "dagger", "daggerdbl", "periodcentered", "paragraph", "bullet", "quotesinglbase", "quotedblbase", "quotedblright",
    "guillemotright", "ellipsis", "perthousand", "questiondown", "grave", "acute", "circumflex", "tilde",
    "macron", "breve", "dotaccent", "dieresis", "ring", "cedilla", "hungarumlaut", "ogonek",
    "caron", "emdash", "AE", "ordfeminine", "Lslash", "Oslash", "OE", "ordmasculine",
    "ae", "dotlessi", "lslash", "oslash", "oe", "germandbls", "onesuperior", "logicalnot",
    "mu", "trademark", "Eth", "onehalf", "plusminus", "Thorn", "onequarter", "divide",
    "brokenbar", "degree", "thorn", "threequarters", "twosuperior", "registered", "minus", "eth",
    "multiply", "threesuperior", "copyright", "Aacute", "Acircumflex", "Adieresis", "Agrave", "Aring",
    "Atilde", "Ccedilla", "Eacute", "Ecircumflex", "Edieresis", "Egrave", "Iacute", "Icircumflex",
    "Idieresis", "Igrave", "Ntilde", "Oacute", "Ocircumflex", "Odieresis", "Ograve", "Otilde",
    "Scaron", "Uacute", "Ucircumflex", "Udieresis", "Ugrave", "Yacute", "Ydieresis", "Zcaron",
    "aacute", "acircumflex", "adieresis", "agrave", "aring", "atilde", "ccedilla", "eacute",
    "ecircumflex", "edieresis", "egrave", "iacute", "icircumflex", "idieresis", "igrave", "ntilde",
    "oacute", "ocircumflex", "odieresis", "ograve", "otilde", "scaron", "uacute", "ucircumflex",
    "udieresis", "ugrave", "yacute", "ydieresis", "zcaron", "exclamsmall", "Hungarumlautsmall", "dollaroldstyle",
    "dollarsuperior", "ampersandsmall", "Acutesmall", "parenleftsuperior", "parenrightsuperior", "twodotenleader", "onedotenleader", "zerooldstyle",
    "oneoldstyle", "twooldstyle", "threeoldstyle", "fouroldstyle", "fiveoldstyle", "sixoldstyle", "sevenoldstyle", "eightoldstyle",
    "nineoldstyle", "commasuperior", "threequartersemdash", "periodsuperior", "questionsmall", "asuperior", "bsuperior", "centsuperior",
    "dsuperior", "esuperior", "isuperior", "lsuperior", "msuperior", "nsuperior", "osuperior", "rsuperior",
    "ssuperior", "tsuperior", "ff", "ffi", "ffl", "parenleftinferior", "parenrightinferior", "Circumflexsmall",
    "hyphensuperior", "Gravesmall", "Asmall", "Bsmall", "Csmall", "Dsmall", "Esmall", "Fsmall",
    "Gsmall", "Hsmall", "Ismall", "Jsmall", "Ksmall", "Lsmall", "Msmall", "Nsmall",
    "Osmall", "Psmall", "Qsmall", "Rsmall", "Ssmall", "Tsmall", "Usmall", "Vsmall",
    "Wsmall", "Xsmall", "Ysmall", "Zsmall", "colonmonetary", "onefitted", "rupiah", "Tildesmall",
    "exclamdownsmall", "centoldstyle", "Lslashsmall", "Scaronsmall", "Zcaronsmall", "Dieresissmall", "Brevesmall", "Caronsmall",
    "Dotaccentsmall", "Macronsmall", "figuredash", "hypheninferior", "Ogoneksmall", "Ringsmall", "Cedillasmall", "questiondownsmall",
    "oneeighth", "threeeighths", "fiveeighths", "seveneighths", "onethird", "twothirds", "zerosuperior", "foursuperior",
    "fivesuperior", "sixsuperior", "sevensuperior", "eightsuperior", "ninesuperior", "zeroinferior", "oneinferior", "twoinferior",
    "threeinferior", "fourinferior", "fiveinferior", "sixinferior", "seveninferior", "eightinferior", "nineinferior", "centinferior",
    "dollarinferior", "periodinferior", "commainferior", "Agravesmall", "Aacutesmall", "Acircumflexsmall", "Atildesmall", "Adieresissmall",
    "Aringsmall", "AEsmall", "Ccedillasmall", "Egravesmall", "Eacutesmall", "Ecircumflexsmall", "Edieresissmall", "Igravesmall",
    "Iacutesmall", "Icircumflexsmall", "Idieresissmall", "Ethsmall", "Ntildesmall", "Ogravesmall", "Oacutesmall", "Ocircumflexsmall",
    "Otildesmall", "Odieresissmall", "OEsmall", "Oslashsmall", "Ugravesmall", "Uacutesmall", "Ucircumflexsmall", "Udieresissmall",
    "Yacutesmall", "Thornsmall", "Ydieresissmall", "001.000", "001.001", "001.002", "001.003", "Black",
    "Bold", "Book", "Light", "Medium", "Regular", "Roman", "Semibold",
};
