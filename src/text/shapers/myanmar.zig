//! 缅甸文整形器，对照 HarfBuzz 的 hb-ot-shaper-myanmar.cc（规则见 https://learn.microsoft.com/typography/script-development/myanmar）：
//! - 字符类别和印度系共用 indic_data；切音节（正则同 hb-ot-shaper-myanmar-machine.rl）；
//! - 初始重排：Kinzi（Ra + Asat + H）放到主辅音后、Medial Ra 和左侧元音放到前面、下方元音和其后的分段定位置，
//!   然后按位置排序（合并移动了的簇）、翻转左侧元音序列；基本特性一个一个应用。
//! Zawgyi（Qaag，用私有编码的旧字体）关掉所有自动处理。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("../shape/tags.zig");
const tag = tags.tag;
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Builder = plan_mod.Builder;
const Font = @import("../shape/font.zig").Font;
const Buffer = @import("../shape/buffer.zig").Buffer;
const GlyphInfo = @import("../shape/info.zig").GlyphInfo;
const syllables = @import("syllables.zig");
const indic = @import("indic.zig");
const Position = indic.Position;

pub const shaper: plan_mod.Shaper = .{
    .collect_features = collectFeatures,
    .setup_masks = setupMasks,
    .normalize = .{ .mode = .composed_diacritics_no_short_circuit },
    .zero_width_marks = .by_gdef_early,
    .fallback_position = false,
};

/// Zawgyi：不归一化、不清零标记宽度、没有任何整形器处理（harfbuzz#1162）
pub const zawgyi: plan_mod.Shaper = .{
    .normalize = .{ .mode = .none },
    .zero_width_marks = .none,
    .fallback_position = false,
};

/// 类别（编号同 hb-ot-shaper-myanmar-machine.rl，和印度系同名的同号；D 归入 GB，P 也归入 GB）
const Category = enum(u8) {
    C = 1, IV = 2, DB = 3, H = 4, ZWNJ = 5, ZWJ = 6, SM = 8, A = 9, GB = 10, DOTTEDCIRCLE = 11, Ra = 15, CS = 18,
    VAbv = 20, VBlw = 21, VPre = 22, VPst = 23,
    /// Asat
    As = 32,
    /// Medial Ha / Ra / Wa / Ya / Mon La
    MH = 35, MR = 36, MW = 37, MY = 38,
    /// Pwo 等声调
    PT = 39,
    /// 变体选择符
    VS = 40,
    ML = 41,
    SMPst = 57,
    _,
};

/// 音节类型（other 是 HarfBuzz 的 non_myanmar_cluster）
const Kind = enum(u8) { consonant, broken, other };

const machine = syllables.Machine(Category, Kind,
    \\j = ZWJ | ZWNJ;
    \\k = (Ra As H);  # Kinzi
    \\sm = SM | SMPst;
    \\c = C | Ra;
    \\medial_group = MY? As? MR? ((MW MH? ML? | MH ML? | ML) As?)?;
    \\main_vowel_group = (VPre VS?)* VAbv* VBlw* A* (DB As?)?;
    \\post_vowel_group = VPst MH? ML? As* VAbv* A* (DB As?)?;
    \\tone_group = sm | PT A* DB? As?;
    \\complex_syllable_tail = As* medial_group main_vowel_group post_vowel_group* tone_group* j?;
    \\syllable_tail = (H (c | IV) VS?)* (H | complex_syllable_tail);
    \\consonant_syllable = (k | CS)? (c | IV | GB | DOTTEDCIRCLE) VS? syllable_tail;
    \\broken_cluster = k? VS? syllable_tail;
, &.{
    .{ "consonant_syllable", .consonant },
    .{ "j | SMPst", .other },
    .{ "broken_cluster", .broken },
    .{ "any", .other },
});

const basic_features = [_]tags.Tag{ tag("rphf"), tag("pref"), tag("blwf"), tag("pstf") };
const other_features = [_]tags.Tag{ tag("pres"), tag("abvs"), tag("blws"), tag("psts") };

fn collectFeatures(b: *Builder) Allocator.Error!void {
    // 在任何查找之前切音节
    try b.addPause(.gsub, setupSyllables);
    try b.enableFeature(tag("locl"), .{ .per_syllable = true }, 1);
    // 规范没要求 ccmp，但用到时一般在最前面
    try b.enableFeature(tag("ccmp"), .{ .per_syllable = true }, 1);
    try b.addPause(.gsub, reorder);
    for (basic_features) |f| {
        try b.enableFeature(f, .{ .manual_zwj = true, .per_syllable = true }, 1);
        try b.addPause(.gsub, null);
    }
    // 不再需要音节
    try b.addPause(.gsub, null);
    for (other_features) |f| try b.enableFeature(f, .{ .manual_zwj = true }, 1);
}

fn setupMasks(_: *const Plan, _: *const Font, buf: *Buffer) void {
    // 没有掩码，只记类别
    for (buf.infos()) |*i| i.shaper_category = indic.properties(i.codepoint)[0];
}

fn cat(i: GlyphInfo) Category {
    return @enumFromInt(i.shaper_category);
}

fn setPos(i: *GlyphInfo, p: Position) void {
    i.shaper_aux = @intFromEnum(p);
}

/// 元音和占位符都当辅音（连字过的不算）
fn isConsonant(i: GlyphInfo) bool {
    if (i.ligated()) return false;
    return switch (cat(i)) {
        .C, .CS, .Ra, .IV, .GB, .DOTTEDCIRCLE => true,
        else => false,
    };
}

fn setupSyllables(_: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    syllables.setup(machine, Kind, buf);
    return false;
}

fn reorder(_: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!bool {
    const ret = try syllables.insertDottedCircles(font, buf, .{
        .broken_kind = @intFromEnum(Kind.broken),
        .category = @intFromEnum(Category.DOTTEDCIRCLE),
    });
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        // 破碎音节已经补了虚线圆，和辅音音节一样处理
        switch (buf.info[r.start].syllable & 0x0F) {
            @intFromEnum(Kind.consonant), @intFromEnum(Kind.broken) => reorderSyllable(buf, r.start, r.end),
            else => {},
        }
    }
    return ret;
}

fn greaterPosition(a: GlyphInfo, b: GlyphInfo) bool {
    return a.shaper_aux > b.shaper_aux;
}

fn reorderSyllable(buf: *Buffer, start: usize, end: usize) void {
    const info = buf.info;
    // 找基字：开头是 Kinzi 就跳过它，第一个辅音
    var base = end;
    var has_reph = false;
    var limit = start;
    if (start + 3 <= end and cat(info[start]) == .Ra and cat(info[start + 1]) == .As and cat(info[start + 2]) == .H) {
        limit += 3;
        base = start;
        has_reph = true;
    }
    if (!has_reph) base = limit;
    for (limit..end) |i| {
        if (isConsonant(info[i])) {
            base = i;
            break;
        }
    }

    // 定位置
    var i = start;
    while (i < start + @as(usize, if (has_reph) 3 else 0)) : (i += 1) setPos(&info[i], .after_main);
    while (i < base) : (i += 1) setPos(&info[i], .pre_c);
    if (i < end) {
        setPos(&info[i], .base_c);
        i += 1;
    }
    var p: Position = .after_main;
    // 缅甸文的重排全在这个循环里
    while (i < end) : (i += 1) {
        const c = cat(info[i]);
        if (c == .MR) {
            // 前置重排
            setPos(&info[i], .pre_c);
        } else if (c == .VPre) {
            // 左侧元音
            setPos(&info[i], .pre_m);
        } else if (c == .VS) {
            info[i].shaper_aux = info[i - 1].shaper_aux;
        } else if (p == .after_main and c == .VBlw) {
            p = .below_c;
            setPos(&info[i], p);
        } else if (p == .below_c and c == .A) {
            setPos(&info[i], .before_sub);
        } else if (p == .below_c and c == .VBlw) {
            setPos(&info[i], p);
        } else if (p == .below_c) {
            p = .after_sub;
            setPos(&info[i], p);
        } else setPos(&info[i], p);
    }

    buf.sort(start, end, greaterPosition);

    // 翻转左侧元音序列（harfbuzz#3863）
    var first_left = end;
    var last_left = end;
    for (start..end) |k| {
        if (info[k].shaper_aux == @intFromEnum(Position.pre_m)) {
            if (first_left == end) first_left = k;
            last_left = k;
        }
    }
    if (first_left < last_left) {
        buf.reverseRange(first_left, last_left + 1);
        // VS 等再反回来
        var k = first_left;
        for (first_left..last_left + 1) |j| {
            if (cat(info[j]) == .VPre) {
                buf.reverseRange(k, j + 1);
                k = j + 1;
            }
        }
    }
}
