//! 通用整形引擎（USE，https://learn.microsoft.com/typography/script-development/use），对照 HarfBuzz 的 hb-ot-shaper-use.cc：
//! 藏文、蒙古文、爪哇文等几十种布拉米系和其他复杂脚本（印度系的 *3 新标签也走这里）。
//! - 字符类别见 use_data.zig（gen-unicode 按 gen-use-table.py 的规则生成，和 HarfBuzz 逐码点一致）；
//! - 先切音节（下面的正则同 hb-ot-shaper-use-machine.rl），音节内依次应用预处理、rphf / pref、基本特性，
//!   然后重排（repha 后移到第一个后基字形前、前置元音前移到 halant 之后），再按词内位置开 isol / init / medi / fina，
//!   最后是 abvs / blws / haln / pres / psts；
//! - 用阿拉伯式连写的脚本（蒙古文、西非书面文字等）按阿拉伯整形器的连写定位置特性。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("../shape/tags.zig");
const tag = tags.tag;
const unicode = @import("../unicode/root.zig");
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Builder = plan_mod.Builder;
const Font = @import("../shape/font.zig").Font;
const Buffer = @import("../shape/buffer.zig").Buffer;
const GlyphInfo = @import("../shape/info.zig").GlyphInfo;
const syllables = @import("syllables.zig");
const arabic = @import("arabic.zig");
const data = @import("use_data.zig");

pub const shaper: plan_mod.Shaper = .{
    .collect_features = collectFeatures,
    .data_create = dataCreate,
    .preprocess_text = insertVowelConstraintCircles,
    .setup_masks = setupMasks,
    .normalize = .{ .mode = .composed_diacritics_no_short_circuit, .compose = compose },
    .zero_width_marks = .by_gdef_early,
    .fallback_position = false,
};

/// USE 类别（编号同 hb-ot-shaper-use-machine.rl，gen-unicode 生成的表用同样的编号）
pub const Category = enum(u8) {
    O = 0, B = 1, N = 4, GB = 5, CGJ = 6, SUB = 11, H = 12, HN = 13, ZWNJ = 14, WJ = 16, R = 18,
    VPre = 22, VMPre = 23, FAbv = 24, FBlw = 25, FPst = 26, MAbv = 27, MBlw = 28, MPst = 29, MPre = 30,
    CMAbv = 31, CMBlw = 32, VAbv = 33, VBlw = 34, VPst = 35, VMAbv = 37, VMBlw = 38, VMPst = 39,
    SMAbv = 41, SMBlw = 42, CS = 43, IS = 44, FMAbv = 45, FMBlw = 46, FMPst = 47, Sk = 48, G = 49,
    J = 50, SB = 51, SE = 52, HVM = 53, HM = 54, HR = 55, RK = 56, SP = 57,
    _,
};

pub fn category(cp: u32) Category {
    if (cp >= 0x110000) return .O;
    return @enumFromInt(data.category_blocks[data.category_index[cp / data.block]][cp % data.block]);
}

/// 音节类型（syllable 的低 4 位）
const Kind = enum(u8) {
    virama_terminated,
    sakot_terminated,
    standard,
    number_joiner_terminated,
    numeral,
    symbol,
    hieroglyph,
    broken,
    non_cluster,
};

const machine = syllables.Machine(Category, Kind,
    \\h = H | HVM | IS | Sk;
    \\consonant_modifiers = CMAbv* CMBlw* ((h B | SUB) CMAbv* CMBlw*)*;
    \\medial_consonants = MPre? MAbv? MBlw? MPst?;
    \\dependent_vowels = VPre* VAbv* VBlw* VPst* | H;
    \\vowel_modifiers = HVM? VMPre* VMAbv* VMBlw* VMPst*;
    \\final_consonants = FAbv* FBlw* FPst*;
    \\final_modifiers = FMAbv* FMBlw* | FMPst?;
    \\complex_syllable_start = (R | CS)? (B | GB);
    \\complex_syllable_middle = consonant_modifiers medial_consonants dependent_vowels vowel_modifiers (Sk B)*;
    \\complex_syllable_tail = complex_syllable_middle final_consonants final_modifiers;
    \\number_joiner_terminated_cluster_tail = (HN N)* HN;
    \\numeral_cluster_tail = (HN N)+;
    \\symbol_cluster_tail = SMAbv+ SMBlw* | SMBlw+;
    \\virama_terminated_cluster_tail = consonant_modifiers (IS | RK);
    \\virama_terminated_cluster = complex_syllable_start virama_terminated_cluster_tail;
    \\sakot_terminated_cluster_tail = complex_syllable_middle Sk;
    \\sakot_terminated_cluster = complex_syllable_start sakot_terminated_cluster_tail;
    \\standard_cluster = complex_syllable_start complex_syllable_tail;
    \\tail = complex_syllable_tail | sakot_terminated_cluster_tail | symbol_cluster_tail | virama_terminated_cluster_tail;
    \\broken_cluster = R? (tail | number_joiner_terminated_cluster_tail | numeral_cluster_tail);
    \\number_joiner_terminated_cluster = N number_joiner_terminated_cluster_tail;
    \\numeral_cluster = N numeral_cluster_tail?;
    \\symbol_cluster = (O | GB | SB+) tail?;
    \\hieroglyph_cluster = SB* G HR? HM? SE* (J SB* (G HR? HM? SE*)?)*;
, &.{
    .{ "virama_terminated_cluster ZWNJ?", .virama_terminated },
    .{ "sakot_terminated_cluster ZWNJ?", .sakot_terminated },
    .{ "standard_cluster ZWNJ?", .standard },
    .{ "number_joiner_terminated_cluster ZWNJ?", .number_joiner_terminated },
    .{ "numeral_cluster ZWNJ?", .numeral },
    .{ "symbol_cluster ZWNJ?", .symbol },
    .{ "hieroglyph_cluster ZWNJ?", .hieroglyph },
    .{ "FMPst", .non_cluster },
    .{ "broken_cluster ZWNJ?", .broken },
    .{ "any", .non_cluster },
});

const basic_features = [_]tags.Tag{ tag("rkrf"), tag("abvf"), tag("blwf"), tag("half"), tag("pstf"), tag("vatu"), tag("cjct") };
/// 词内位置的特性（下标就是 Form）
const topographical_features = [_]tags.Tag{ tag("isol"), tag("init"), tag("medi"), tag("fina") };
const Form = enum(u8) { isol, init, medi, fina, none };
const other_features = [_]tags.Tag{ tag("abvs"), tag("blws"), tag("haln"), tag("pres"), tag("psts") };

pub const PlanData = struct {
    rphf_mask: u32 = 0,
    /// 用阿拉伯式连写的脚本才有
    arabic: ?arabic.PlanData = null,

    pub fn deinit(d: *PlanData, gpa: Allocator) void {
        if (d.arabic) |*a| a.deinit(gpa);
    }
};

fn collectFeatures(b: *Builder) Allocator.Error!void {
    // 在任何查找之前切音节
    try b.addPause(.gsub, setupSyllables);
    // 默认的字形预处理
    try b.enableFeature(tag("locl"), .{ .per_syllable = true }, 1);
    try b.enableFeature(tag("ccmp"), .{ .per_syllable = true }, 1);
    try b.enableFeature(tag("nukt"), .{ .per_syllable = true }, 1);
    try b.enableFeature(tag("akhn"), .{ .manual_zwj = true, .per_syllable = true }, 1);
    // 重排组
    try b.addPause(.gsub, syllables.clearSubstitutionFlags);
    try b.addFeature(tag("rphf"), .{ .manual_zwj = true, .per_syllable = true }, 1);
    try b.addPause(.gsub, recordRphf);
    try b.addPause(.gsub, syllables.clearSubstitutionFlags);
    try b.enableFeature(tag("pref"), .{ .manual_zwj = true, .per_syllable = true }, 1);
    try b.addPause(.gsub, recordPref);
    // 正字法单位整形
    for (basic_features) |f| try b.enableFeature(f, .{ .manual_zwj = true, .per_syllable = true }, 1);
    try b.addPause(.gsub, reorder);
    try b.addPause(.gsub, null);
    // 词内位置
    for (topographical_features) |f| try b.addFeature(f, .{}, 1);
    try b.addPause(.gsub, null);
    // 标准排版呈现
    for (other_features) |f| try b.enableFeature(f, .{ .manual_zwj = true }, 1);
}

fn dataCreate(p: *Plan, font: *const Font) Allocator.Error!void {
    var d: PlanData = .{ .rphf_mask = p.oneMask(tag("rphf")) };
    if (arabic.hasJoining(p.script)) d.arabic = try arabic.planData(p, font);
    p.data = .{ .use = d };
}

fn setupMasks(p: *const Plan, _: *const Font, buf: *Buffer) void {
    const d = &p.data.use;
    if (d.arabic) |*a| arabic.setupMasksWith(a, buf, p.script);
    // 掩码要等切完音节才能定（setupSyllables），这里只记类别
    for (buf.infos()) |*i| i.shaper_category = @intFromEnum(category(i.codepoint));
}

fn compose(_: *const Plan, _: *const Font, a: u21, b: u21) ?u21 {
    // 不把拆开的元音符号重新组合
    if (unicode.isMark(unicode.generalCategory(a))) return null;
    return unicode.compose(a, b);
}

fn cat(i: GlyphInfo) Category {
    return @enumFromInt(i.shaper_category);
}

/// 切音节的上下文：CGJ 不参与匹配；ZWNJ 后面（跳过 CGJ）是标记时也不参与
const Scan = struct {
    buf: *Buffer,
    marker: syllables.Marker = .{},

    pub fn category(s: *Scan, i: usize) u8 {
        return s.buf.info[i].shaper_category;
    }

    pub fn skip(s: *Scan, i: usize) bool {
        const items = s.buf.infos();
        switch (cat(items[i])) {
            .CGJ => return true,
            .ZWNJ => {
                for (items[i + 1 ..]) |x| {
                    if (cat(x) != .CGJ) return x.isUnicodeMark();
                }
                return false;
            },
            else => return false,
        }
    }

    pub fn found(s: *Scan, start: usize, end: usize, kind: Kind) void {
        s.marker.mark(s.buf, start, end, @intFromEnum(kind));
        if (kind == .broken) s.buf.scratch.broken_syllable = true;
    }
};

fn kindOf(i: GlyphInfo) Kind {
    return @enumFromInt(@min(i.syllable & 0x0F, @intFromEnum(Kind.non_cluster)));
}

fn setupSyllables(p: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    var s: Scan = .{ .buf = buf };
    machine.scan(&s, buf.len);
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        syllables.recordCut(buf, r.start, r.end);
        buf.unsafeToBreak(r.start, r.end);
    }
    setupRphfMask(p, buf);
    setupTopographicalMasks(p, buf);
    return false;
}

/// rphf 只给音节开头：R 就是第一个，否则最多前三个
fn setupRphfMask(p: *const Plan, buf: *Buffer) void {
    const mask = p.data.use.rphf_mask;
    if (mask == 0) return;
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        const limit: usize = if (cat(buf.info[r.start]) == .R) 1 else @min(3, r.end - r.start);
        for (buf.info[r.start .. r.start + limit]) |*i| i.mask |= mask;
    }
}

/// 按音节在词里的位置开 isol / init / medi / fina（阿拉伯式连写的脚本已经按连写定过，不用）
fn setupTopographicalMasks(p: *const Plan, buf: *Buffer) void {
    if (p.data.use.arabic != null) return;
    var masks: [4]u32 = undefined;
    var all: u32 = 0;
    for (topographical_features, &masks) |f, *m| {
        m.* = p.oneMask(f);
        if (m.* == p.global_mask) m.* = 0;
        all |= m.*;
    }
    if (all == 0) return;
    const others = ~all;
    var last_start: usize = 0;
    var last_form: Form = .none;
    const items = buf.info;
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        var kind = kindOf(items[r.start]);
        // 通用基字可以带标记，但不和相邻的词连
        var base = r.start;
        if (cat(items[base]) == .R or cat(items[base]) == .CS) base += 1;
        if (base < r.end and cat(items[base]) == .GB) kind = .non_cluster;
        switch (kind) {
            .hieroglyph, .non_cluster, .symbol => {
                if (last_form != .none) buf.unsafeToConcat(last_start, r.end);
                last_form = .none;
            },
            else => {
                const join = last_form == .fina or last_form == .isol;
                buf.unsafeToConcat(last_start, r.end);
                if (join) {
                    buf.unsafeToBreak(last_start, r.end);
                    // 改前一个音节的位置
                    last_form = if (last_form == .fina) .medi else .init;
                    for (items[last_start..r.start]) |*i| i.mask = (i.mask & others) | masks[@intFromEnum(last_form)];
                }
                last_form = if (join) .fina else .isol;
                for (items[r.start..r.end]) |*i| i.mask = (i.mask & others) | masks[@intFromEnum(last_form)];
            },
        }
        last_start = r.start;
        // ZWNJ 可以留在前一个音节里，它断开连接
        for (items[r.start..r.end]) |i| if (cat(i) == .ZWNJ) {
            last_form = .none;
            break;
        };
    }
}

/// 替换出的 repha 记成 R
fn recordRphf(p: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    const mask = p.data.use.rphf_mask;
    if (mask == 0) return false;
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        for (buf.info[r.start..r.end]) |*i| {
            if (i.mask & mask == 0) break;
            if (i.substituted()) {
                i.shaper_category = @intFromEnum(Category.R);
                break;
            }
        }
    }
    return false;
}

/// 替换出的 pref 记成 VPre（行为一样）
fn recordPref(_: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        for (buf.info[r.start..r.end]) |*i| if (i.substituted()) {
            i.shaper_category = @intFromEnum(Category.VPre);
            break;
        };
    }
    return false;
}

fn isHalant(i: GlyphInfo) bool {
    return switch (cat(i)) {
        .H, .HVM, .IS => !i.ligated(),
        else => false,
    };
}

fn isPostBase(c: Category) bool {
    return switch (c) {
        .FAbv, .FBlw, .FPst, .FMAbv, .FMBlw, .FMPst, .MAbv, .MBlw, .MPst, .MPre, .VAbv, .VBlw, .VPst, .VPre, .VMAbv, .VMBlw, .VMPst, .VMPre => true,
        else => false,
    };
}

fn reorderSyllable(buf: *Buffer, start: usize, end: usize) void {
    switch (kindOf(buf.info[start])) {
        .virama_terminated, .sakot_terminated, .standard, .symbol, .broken => {},
        else => return,
    }
    const items = buf.info;
    // repha 往后挪：挪到第一个后基字形之前，没有就挪到最后
    if (cat(items[start]) == .R and end - start > 1) {
        var i = start + 1;
        while (i < end) : (i += 1) {
            const post = isPostBase(cat(items[i])) or isHalant(items[i]);
            if (post or i == end - 1) {
                if (post) i -= 1;
                buf.mergeClusters(start, i + 1);
                const t = items[start];
                std.mem.copyForwards(GlyphInfo, items[start..i], items[start + 1 .. i + 1]);
                items[i] = t;
                break;
            }
        }
    }
    // 前置元音 / 前置元音修饰往前挪：挪到最近的 halant 之后，没有就挪到音节开头
    var j = start;
    for (start..end) |i| {
        if (isHalant(items[i])) {
            j = i + 1;
        } else if ((cat(items[i]) == .VPre or cat(items[i]) == .VMPre) and items[i].ligComp() == 0 and j < i) {
            // 只挪多重替换的第一个分量
            buf.mergeClusters(j, i + 1);
            const t = items[i];
            std.mem.copyBackwards(GlyphInfo, items[j + 1 .. i + 1], items[j..i]);
            items[j] = t;
        }
    }
}

// ---- 元音约束 ----

/// 在看起来像另一个元音的序列（如天城文 अ + ा 像 आ）里插虚线圆，防止用字母拼出来冒充；数据是 use_data 的 vowel_constraints
/// （ms-use 的 IndicShapingInvalidCluster）。同 HarfBuzz 的 _hb_preprocess_text_vowel_constraints：默认可忽略字符在序列里是透明的，
/// 虚线圆插在序列最后一个码点前。印度系整形器也用
pub fn insertVowelConstraintCircles(_: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!void {
    if (buf.flags.do_not_insert_dotted_circle) return;
    const script = buf.script orelse return;
    const all = &data.vowel_constraints;
    var first: usize = 0;
    while (first < all.len and tags.fromBytes(all[first].script) != script) first += 1;
    var last = first;
    while (last < all.len and tags.fromBytes(all[last].script) == script) last += 1;
    if (first == last) return;
    const list = all[first..last];

    buf.clearOutput();
    const count = buf.len;
    buf.idx = 0;
    while (buf.idx + 1 < count and buf.successful) {
        const start = buf.out_len;
        const len = matchConstraint(buf, list);
        // 虚线圆插在最后一个码点前：先走过前面的（没匹配就只走一个）
        for (0..@max(len, 2) - 1) |_| try nextConstraintGlyph(buf);
        if (len != 0) {
            try buf.outputGlyph(0x25CC);
            if (!buf.successful) break;
            buf.prev().initUnicodeProps(&buf.scratch);
            buf.prev().clearContinuation();
            try nextConstraintGlyph(buf);
            // 虚线圆取决于前后文，这一串（可能被透明的可忽略字符分成几个簇）不能拆开或拼接
            buf.unsafeToBreakInOutbuffer(start, buf.out_len);
        }
    }
    _ = try buf.sync();
}

/// 从当前位置开始匹配上的约束的长度（0 是没有）
fn matchConstraint(buf: *const Buffer, list: []const data.VowelConstraint) usize {
    const c0 = constraintGlyph(buf, 0);
    for (list) |c| {
        if (c.seq[0] != c0) continue;
        for (c.seq[1..], 1..) |cp, k| {
            if (constraintGlyph(buf, k) != cp) break;
        } else return c.seq.len;
    }
    return 0;
}

/// 跳过默认可忽略字符后的第 k 个码点（到结尾是 0）
fn constraintGlyph(buf: *const Buffer, k: usize) u32 {
    var pos = buf.idx;
    var j: usize = 0;
    while (j < k and pos < buf.len) : (j += 1) {
        pos += 1;
        while (pos < buf.len and buf.info[pos].isDefaultIgnorable()) pos += 1;
    }
    return if (pos < buf.len) buf.info[pos].codepoint else 0;
}

fn nextConstraintGlyph(buf: *Buffer) Allocator.Error!void {
    if (!buf.successful) return;
    try buf.nextGlyph();
    while (buf.successful and buf.idx < buf.len and buf.cur(0).isDefaultIgnorable()) try buf.nextGlyph();
}

fn reorder(_: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!bool {
    const ret = try syllables.insertDottedCircles(font, buf, .{
        .broken_kind = @intFromEnum(Kind.broken),
        .category = @intFromEnum(Category.B),
        .repha_category = @intFromEnum(Category.R),
    });
    var it = syllables.iterate(buf);
    while (it.next()) |r| reorderSyllable(buf, r.start, r.end);
    return ret;
}
