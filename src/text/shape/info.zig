//! 缓冲区里的一项（字形信息）和它的位置，以及整形过程中挂在项上的属性：
//! Unicode 属性（一般类别、可忽略、隐藏、字素延续、组合类等，整形一开始按码点算好）、字形属性（GDEF 类别、替换 / 连字 / 拆分过、连字编号）、
//! 整形器用的音节号和字符类别。语义对照 HarfBuzz 的 hb_glyph_info_t 和 hb-ot-layout.hh；
//! HarfBuzz 用两个 u32 按阶段分配别名，这里拆成有名字的字段（同样 20 字节），只有归一化阶段借用字形属性那 4 字节存字形号。
const std = @import("std");
const unicode = @import("../unicode/root.zig");
const GeneralCategory = unicode.GeneralCategory;

/// 结果里每个字形的标志（同 HarfBuzz 的 hb_glyph_flags_t），存在掩码的低 3 位
pub const GlyphFlags = struct {
    pub const unsafe_to_break: u32 = 0x1;
    pub const unsafe_to_concat: u32 = 0x2;
    pub const safe_to_insert_tatweel: u32 = 0x4;
    pub const defined: u32 = 0x7;
};

/// unicode_props 的位：低 5 位是一般类别（变体选择符改记成 Cf），高字节按类别有不同含义——
/// 标记是修改过的组合类、Cf 是下面几个标志、空格（Zs）是空格回退的类型
pub const UnicodeProps = struct {
    pub const general_category: u16 = 0x1F;
    pub const ignorable: u16 = 0x20;
    /// 蒙古文自由变体选择符、标签字符、CGJ：要隐藏，但 GSUB 匹配时不跳过
    pub const hidden: u16 = 0x40;
    /// 字素簇的延续（标记、ZWJ 后的表情等），组簇和反向时不拆开
    pub const continuation: u16 = 0x80;
    pub const cf_zwj: u16 = 0x100;
    pub const cf_zwnj: u16 = 0x200;
    pub const cf_vs: u16 = 0x400;
    pub const cf_aat_deleted: u16 = 0x800;
};

/// glyph_props 的位（低字节；高字节是 GDEF 的标记附着类）
pub const GlyphProps = struct {
    pub const base_glyph: u16 = 0x02;
    pub const ligature: u16 = 0x04;
    pub const mark: u16 = 0x08;
    pub const class_mask: u16 = base_glyph | ligature | mark;
    /// 下面三个跨查找保留：替换过、连字形成的、多重替换拆出来的
    pub const substituted: u16 = 0x10;
    pub const ligated: u16 = 0x20;
    pub const multiplied: u16 = 0x40;
    pub const preserve: u16 = substituted | ligated | multiplied;
};

/// 缓冲区在整形过程中记下的“有没有出现过”，后面的步骤据此跳过不需要的工作（同 HarfBuzz 的 scratch flags）
pub const Scratch = packed struct(u16) {
    fraction_slash: bool = false,
    default_ignorables: bool = false,
    space_fallback: bool = false,
    gpos_attachment: bool = false,
    cgj: bool = false,
    broken_syllable: bool = false,
    variation_selector_fallback: bool = false,
    continuations: bool = false,
    // ---- 整形器用的 ----
    /// 阿拉伯：stch 拆出了要铺满的部件
    arabic_has_stch: bool = false,
    /// AAT：morx 删了字形（先标成已删除，定位前或后再真正移除）
    aat_has_deleted: bool = false,
    _pad: u6 = 0,
};

/// 空格回退的类型（字体没有这个空格时，用普通空格的字形、按这个宽度排）
pub const SpaceFallback = enum(u8) {
    not_space = 0,
    em = 1,
    em_2 = 2,
    em_3 = 3,
    em_4 = 4,
    em_5 = 5,
    em_6 = 6,
    em_16 = 16,
    /// 4/18 em
    em_4_18 = 17,
    space = 18,
    figure = 19,
    punctuation = 20,
    narrow = 21,
    _,

    pub fn of(cp: u21) SpaceFallback {
        return switch (cp) {
            0x0020, 0x00A0 => .space,
            0x2000, 0x2002 => .em_2,
            0x2001, 0x2003, 0x3000 => .em,
            0x2004 => .em_3,
            0x2005 => .em_4,
            0x2006 => .em_6,
            0x2007 => .figure,
            0x2008 => .punctuation,
            0x2009 => .em_5,
            0x200A => .em_16,
            0x202F => .narrow,
            0x205F => .em_4_18,
            else => .not_space,
        };
    }
};

pub const GlyphInfo = extern struct {
    /// 整形前是码点，整形后是字形号
    codepoint: u32 = 0,
    /// 低 3 位是字形标志，其余是特性掩码
    mask: u32 = 0,
    cluster: u32 = 0,
    glyph_props: u16 = 0,
    /// 连字编号（高 3 位）、是否连字本身（0x10）、分量号或分量数（低 4 位）
    lig_props: u8 = 0,
    /// 整形器分的音节：高 4 位是序号、低 4 位是类型
    syllable: u8 = 0,
    unicode_props: u16 = 0,
    /// 复杂整形器的字符类别和位置（印度系、USE、阿拉伯的连写动作等，各整形器自己解释）
    shaper_category: u8 = 0,
    shaper_aux: u8 = 0,

    // ---- Unicode 属性 ----

    /// 按码点设好 Unicode 属性（同 HarfBuzz 的 _hb_glyph_info_set_unicode_props）
    pub fn initUnicodeProps(i: *GlyphInfo, scratch: *Scratch) void {
        const u: u21 = @intCast(i.codepoint);
        const gc = unicode.generalCategory(u);
        var props: u16 = @intFromEnum(gc);
        if (u >= 0x80) {
            if (isDefaultIgnorableCodepoint(u)) {
                props |= UnicodeProps.ignorable;
                scratch.default_ignorables = true;
                switch (u) {
                    0x200C => props |= UnicodeProps.cf_zwnj,
                    0x200D => props |= UnicodeProps.cf_zwj,
                    // 蒙古文自由变体选择符（GC=Mn）、标签字符：隐藏，但整形时不忽略
                    0x180B...0x180D, 0x180F, 0xE0020...0xE007F => props |= UnicodeProps.hidden,
                    // CGJ 在 GSUB 里也不跳过（是否真的挡住了重排在归一化后再定）
                    0x034F => {
                        props |= UnicodeProps.hidden;
                        scratch.cgj = true;
                    },
                    else => {},
                }
            }
            if (unicode.isMark(gc)) {
                scratch.continuations = true;
                props |= UnicodeProps.continuation;
                props |= @as(u16, modifiedCombiningClassOf(u)) << 8;
            }
        }
        i.unicode_props = props;
    }

    pub fn generalCategory(i: GlyphInfo) GeneralCategory {
        return @enumFromInt(i.unicode_props & UnicodeProps.general_category);
    }

    /// 改一般类别（清掉高字节）
    pub fn setGeneralCategory(i: *GlyphInfo, gc: GeneralCategory) void {
        i.unicode_props = @intFromEnum(gc) | (i.unicode_props & (0xFF & ~UnicodeProps.general_category));
    }

    pub fn isUnicodeMark(i: GlyphInfo) bool {
        return unicode.isMark(i.generalCategory());
    }

    pub fn modifiedCombiningClass(i: GlyphInfo) u8 {
        return if (i.isUnicodeMark()) @intCast(i.unicode_props >> 8) else 0;
    }

    pub fn setModifiedCombiningClass(i: *GlyphInfo, class: u8) void {
        if (!i.isUnicodeMark()) return;
        i.unicode_props = (@as(u16, class) << 8) | (i.unicode_props & 0xFF);
    }

    pub fn isUnicodeSpace(i: GlyphInfo) bool {
        return i.generalCategory() == .Zs;
    }

    pub fn spaceFallback(i: GlyphInfo) SpaceFallback {
        return if (i.isUnicodeSpace()) @enumFromInt(i.unicode_props >> 8) else .not_space;
    }

    pub fn setSpaceFallback(i: *GlyphInfo, s: SpaceFallback) void {
        if (!i.isUnicodeSpace()) return;
        i.unicode_props = (@as(u16, @intFromEnum(s)) << 8) | (i.unicode_props & 0xFF);
    }

    pub fn isUnicodeFormat(i: GlyphInfo) bool {
        return i.generalCategory() == .Cf;
    }

    pub fn isZwj(i: GlyphInfo) bool {
        return i.isUnicodeFormat() and i.unicode_props & UnicodeProps.cf_zwj != 0;
    }

    pub fn isZwnj(i: GlyphInfo) bool {
        return i.isUnicodeFormat() and i.unicode_props & UnicodeProps.cf_zwnj != 0;
    }

    /// 留给 GSUB 的变体选择符（字体没有专门映射时）记成 Cf + 标志位；去掉标记后恢复成 Mn
    pub fn isVariationSelector(i: GlyphInfo) bool {
        return i.isUnicodeFormat() and i.unicode_props & UnicodeProps.cf_vs != 0;
    }

    pub fn setVariationSelector(i: *GlyphInfo, on: bool) void {
        if (on) {
            i.setGeneralCategory(.Cf);
            i.unicode_props |= UnicodeProps.cf_vs;
        } else i.setGeneralCategory(.Mn);
    }

    pub fn isAatDeleted(i: GlyphInfo) bool {
        return i.isUnicodeFormat() and i.unicode_props & UnicodeProps.cf_aat_deleted != 0;
    }

    pub fn setAatDeleted(i: *GlyphInfo) void {
        i.setGeneralCategory(.Cf);
        i.unicode_props |= UnicodeProps.cf_aat_deleted | UnicodeProps.hidden;
    }

    /// 默认可忽略（被替换过的不算：字体把它换成了要显示的字形）
    pub fn isDefaultIgnorable(i: GlyphInfo) bool {
        return i.unicode_props & UnicodeProps.ignorable != 0 and !i.substituted();
    }

    pub fn clearDefaultIgnorable(i: *GlyphInfo) void {
        i.unicode_props &= ~UnicodeProps.ignorable;
    }

    pub fn isHidden(i: GlyphInfo) bool {
        return i.unicode_props & UnicodeProps.hidden != 0;
    }

    pub fn unhide(i: *GlyphInfo) void {
        i.unicode_props &= ~UnicodeProps.hidden;
    }

    pub fn isContinuation(i: GlyphInfo) bool {
        return i.unicode_props & UnicodeProps.continuation != 0;
    }

    pub fn setContinuation(i: *GlyphInfo, scratch: *Scratch) void {
        scratch.continuations = true;
        i.unicode_props |= UnicodeProps.continuation;
    }

    pub fn clearContinuation(i: *GlyphInfo) void {
        i.unicode_props &= ~UnicodeProps.continuation;
    }

    // ---- 字形属性（GSUB / GPOS 阶段） ----

    pub fn isBaseGlyph(i: GlyphInfo) bool {
        return i.glyph_props & GlyphProps.base_glyph != 0;
    }

    pub fn isLigature(i: GlyphInfo) bool {
        return i.glyph_props & GlyphProps.ligature != 0;
    }

    pub fn isMark(i: GlyphInfo) bool {
        return i.glyph_props & GlyphProps.mark != 0;
    }

    pub fn substituted(i: GlyphInfo) bool {
        return i.glyph_props & GlyphProps.substituted != 0;
    }

    pub fn ligated(i: GlyphInfo) bool {
        return i.glyph_props & GlyphProps.ligated != 0;
    }

    pub fn multiplied(i: GlyphInfo) bool {
        return i.glyph_props & GlyphProps.multiplied != 0;
    }

    pub fn clearLigatedAndMultiplied(i: *GlyphInfo) void {
        i.glyph_props &= ~(GlyphProps.ligated | GlyphProps.multiplied);
    }

    pub fn clearSubstituted(i: *GlyphInfo) void {
        i.glyph_props &= ~GlyphProps.substituted;
    }

    // ---- 连字属性（lig_props）----
    // 形成连字时：连字字形和夹在中间的标记拿到同一个新的连字编号；连字字形记分量数，标记记它附在第几个分量上（GPOS 的
    // MarkLigPos 据此附着到对的分量）。多重替换拆出的字形连字编号为 0、分量号依次是 0、1、2……（同 HarfBuzz）

    const is_lig_base: u8 = 0x10;

    pub fn ligId(i: GlyphInfo) u8 {
        return i.lig_props >> 5;
    }

    fn ligatedInternal(i: GlyphInfo) bool {
        return i.lig_props & is_lig_base != 0;
    }

    pub fn ligComp(i: GlyphInfo) u8 {
        return if (i.ligatedInternal()) 0 else i.lig_props & 0x0F;
    }

    pub fn ligNumComps(i: GlyphInfo) u8 {
        return if (i.glyph_props & GlyphProps.ligature != 0 and i.ligatedInternal()) i.lig_props & 0x0F else 1;
    }

    /// 作为连字的一部分时贡献几个分量：多重替换拆出的非第一个字形不算（和 MarkBasePos 只附着第一个一致）
    pub fn ligNumCompsInLigation(i: GlyphInfo) u8 {
        return if (i.multiplied() and i.ligComp() != 0) 0 else i.ligNumComps();
    }

    pub fn setLigPropsForLigature(i: *GlyphInfo, lig_id: u8, num_comps: u8) void {
        i.lig_props = (lig_id << 5) | is_lig_base | (num_comps & 0x0F);
    }

    pub fn setLigPropsForMark(i: *GlyphInfo, lig_id: u8, comp: u8) void {
        i.lig_props = (lig_id << 5) | (comp & 0x0F);
    }

    pub fn setLigPropsForComponent(i: *GlyphInfo, comp: u8) void {
        i.setLigPropsForMark(0, comp);
    }

    // ---- 归一化阶段借用 glyph_props / lig_props / syllable 这 4 字节存字形号（之后才分配给 GSUB） ----

    pub fn normalizerGlyph(i: GlyphInfo) u32 {
        return @as(u32, i.glyph_props) | (@as(u32, i.lig_props) << 16) | (@as(u32, i.syllable) << 24);
    }

    pub fn setNormalizerGlyph(i: *GlyphInfo, g: u32) void {
        i.glyph_props = @truncate(g);
        i.lig_props = @truncate(g >> 16);
        i.syllable = @truncate(g >> 24);
    }
};

pub const GlyphPosition = extern struct {
    x_advance: i32 = 0,
    y_advance: i32 = 0,
    x_offset: i32 = 0,
    y_offset: i32 = 0,
    /// GPOS 附着：相对附着到的字形的距离（0 是没附着），和附着类型（标记 / 草书）
    attach_chain: i16 = 0,
    attach_type: u8 = 0,
};

comptime {
    std.debug.assert(@sizeOf(GlyphInfo) == 20);
    std.debug.assert(@sizeOf(GlyphPosition) == 20);
}

/// HarfBuzz 修改过的默认可忽略字符：U+115F、U+1160、U+3164、U+FFA0（韩文填充符，字体按普通有宽度的字形做）
/// 和 U+1BCA0..1BCA3（速记格式符）不算
pub fn isDefaultIgnorableCodepoint(cp: u21) bool {
    const plane = cp >> 16;
    if (plane == 0) return switch (cp >> 8) {
        0x00 => cp == 0x00AD,
        0x03 => cp == 0x034F,
        0x06 => cp == 0x061C,
        0x17 => cp >= 0x17B4 and cp <= 0x17B5,
        0x18 => cp >= 0x180B and cp <= 0x180F,
        0x20 => (cp >= 0x200B and cp <= 0x200F) or (cp >= 0x202A and cp <= 0x202E) or (cp >= 0x2060 and cp <= 0x206F),
        0xFE => (cp >= 0xFE00 and cp <= 0xFE0F) or cp == 0xFEFF,
        0xFF => cp >= 0xFFF0 and cp <= 0xFFF8,
        else => false,
    };
    return switch (plane) {
        0x01 => cp >= 0x1D173 and cp <= 0x1D17A,
        0x0E => cp >= 0xE0000 and cp <= 0xE0FFF,
        else => false,
    };
}

/// 变体选择符（蒙古文的自由变体选择符由阿拉伯整形器处理，不算在这里）
pub fn isVariationSelectorCodepoint(cp: u21) bool {
    return (cp >= 0xFE00 and cp <= 0xFE0F) or (cp >= 0xE0100 and cp <= 0xE01EF);
}

/// 整形用的组合类：在 Unicode 组合类上做了几处调整，让重排结果符合字体的习惯（同 HarfBuzz 的 modified combining class）
pub fn modifiedCombiningClassOf(cp: u21) u8 {
    return switch (cp) {
        // 泰傣文 SAKOT 排在声调之后、藏文 PADMA 排在元音之后
        0x1A60, 0x0FC6 => 254,
        // 藏文 TSA-PHRU 排在 U+0F74 之前
        0x0F39 => 127,
        else => modifiedClass(unicode.combiningClass(cp)),
    };
}

fn modifiedClass(ccc: u8) u8 {
    return switch (ccc) {
        // 希伯来文：固定位置类 10..26 按 SBL Hebrew 手册的顺序重排
        10 => 22, // sheva
        11 => 15, // hataf segol
        12 => 16, // hataf patah
        13 => 17, // hataf qamats
        14 => 23, // hiriq
        15 => 18, // tsere
        16 => 19, // segol
        17 => 20, // patah
        18 => 21, // qamats
        19 => 14, // holam
        20 => 24, // qubuts
        21 => 12, // dagesh
        22 => 25, // meteg
        23 => 13, // rafe
        24 => 10, // shin dot
        25 => 11, // sin dot
        // 阿拉伯文：shadda（33）挪到其他标记前面
        27 => 28,
        28 => 29,
        29 => 30,
        30 => 31,
        31 => 32,
        32 => 33,
        33 => 27,
        // 泰卢固文的长音符号（84、91）和 halant（9）不重排：给没用到的 4、5
        84 => 4,
        91 => 5,
        // 泰文 U+0E38、U+0E39（103）排到 U+0E3A（9）之前
        103 => 3,
        // 藏文：多个元音符号时 u 在前
        130 => 132,
        132 => 131,
        else => ccc,
    };
}

test "字形信息：Unicode 属性的位、修改过的组合类、借用的字形号" {
    const t = std.testing;
    var s: Scratch = .{};
    var i: GlyphInfo = .{ .codepoint = 0x05B0 }; // 希伯来 sheva，ccc 10
    i.initUnicodeProps(&s);
    try t.expect(i.isUnicodeMark() and i.isContinuation() and s.continuations);
    try t.expectEqual(@as(u8, 22), i.modifiedCombiningClass());
    i = .{ .codepoint = 0x200D };
    i.initUnicodeProps(&s);
    try t.expect(i.isZwj() and i.isDefaultIgnorable() and s.default_ignorables);
    i = .{ .codepoint = 0x034F };
    i.initUnicodeProps(&s);
    try t.expect(i.isHidden() and s.cgj);
    i = .{ .codepoint = 0x3164 }; // 韩文填充符不算可忽略
    i.initUnicodeProps(&s);
    try t.expect(!i.isDefaultIgnorable());
    i = .{ .codepoint = 0x2003 };
    i.initUnicodeProps(&s);
    i.setSpaceFallback(.em);
    try t.expectEqual(SpaceFallback.em, i.spaceFallback());
    i.setNormalizerGlyph(0x12345678);
    try t.expectEqual(@as(u32, 0x12345678), i.normalizerGlyph());
    try t.expectEqual(GeneralCategory.Zs, i.generalCategory());
}
