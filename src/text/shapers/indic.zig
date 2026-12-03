//! 印度系整形器（天城文、孟加拉文、古木基文、古吉拉特文、奥里亚文、泰米尔文、泰卢固文、卡纳达文、马拉雅拉姆文），
//! 对照 HarfBuzz 的 hb-ot-shaper-indic.cc，规则见 https://learn.microsoft.com/typography/script-development/devanagari：
//! - 字符类别和位置见 indic_data.zig（gen-unicode 按 gen-indic-table.py 生成，和 HarfBuzz 逐码点一致）；
//! - 切音节（正则同 hb-ot-shaper-indic-machine.rl）；用字体的 blwf / pstf / pref / vatu 判断辅音有没有下方 / 后方形式；
//! - 初始重排：找基字、定 reph、把各字符按音节里的位置稳定排序、按位置开 half / blwf / abvf / pstf / pref；
//! - 基本特性一个一个应用后最终重排：左侧元音移到半形之后、reph 按脚本移到目标位置、pref 前移、词首左侧元音开 init。
//! 新标签 dev2 等和旧标签 deva 等有几处不同（is_old_spec）；*3 标签走 USE。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("../shape/tags.zig");
const tag = tags.tag;
const unicode = @import("../unicode/root.zig");
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Builder = plan_mod.Builder;
const FeatureFlags = plan_mod.FeatureFlags;
const Font = @import("../shape/font.zig").Font;
const Buffer = @import("../shape/buffer.zig").Buffer;
const GlyphInfo = @import("../shape/info.zig").GlyphInfo;
const gsub = @import("../layout/gsub.zig");
const syllables = @import("syllables.zig");
const use = @import("use.zig");
const data = @import("indic_data.zig");

pub const shaper: plan_mod.Shaper = .{
    .collect_features = collectFeatures,
    .override_features = overrideFeatures,
    .data_create = dataCreate,
    .preprocess_text = use.insertVowelConstraintCircles,
    .setup_masks = setupMasks,
    .normalize = .{ .mode = .composed_diacritics_no_short_circuit, .decompose = decompose, .compose = compose },
    .zero_width_marks = .none,
    .fallback_position = false,
};

/// 字符类别（编号同 hb-ot-shaper-indic-machine.rl；高棉、缅甸的专用类别也在同一张表里，编号不重叠）
pub const Category = enum(u8) {
    X = 0, C = 1, V = 2, N = 3, H = 4, ZWNJ = 5, ZWJ = 6, M = 7, SM = 8, A = 9, PLACEHOLDER = 10, DOTTEDCIRCLE = 11,
    RS = 12, MPst = 13, Repha = 14, Ra = 15, CM = 16, Symbol = 17, CS = 18, SMPst = 57,
    _,
};

/// 音节里从左到右的视觉位置（同 HarfBuzz 的 ot_position_t，高棉、缅甸也用）
pub const Position = enum(u8) {
    start = 0,
    ra_to_become_reph = 1,
    pre_m = 2,
    pre_c = 3,
    base_c = 4,
    after_main = 5,
    above_c = 6,
    before_sub = 7,
    below_c = 8,
    after_sub = 9,
    before_post = 10,
    post_c = 11,
    after_post = 12,
    smvd = 13,
    end = 14,
    _,
};

/// 字符的类别和位置（高棉、缅甸整形器也用这张表）
pub fn properties(cp: u32) struct { u8, u8 } {
    if (cp >= 0x110000) return .{ @intFromEnum(Category.X), @intFromEnum(Position.end) };
    const b = data.category_index[cp / data.block];
    return .{ data.category_blocks[b][cp % data.block], data.position_blocks[data.position_index[cp / data.block]][cp % data.block] };
}

const Kind = enum(u8) { consonant, vowel, standalone, symbol, broken, non_indic, joiner_run };

const machine = syllables.Machine(Category, Kind,
    \\c = (C | Ra);
    \\n = ((ZWNJ? RS)? (N N?)?);
    \\z = ZWJ | ZWNJ;
    \\reph = (Ra H | Repha);
    \\sm = SM | SMPst;
    \\cn = c ZWJ? n?;
    \\symbol = Symbol N?;
    \\matra_group = z* (M | sm? MPst) N? H?;
    \\syllable_tail = (z? sm sm? ZWNJ?)? A*;
    \\halant_group = (z? H (ZWJ N?)?);
    \\final_halant_group = halant_group | H ZWNJ;
    \\medial_group = CM?;
    \\halant_or_matra_group = (final_halant_group | matra_group*);
    \\complex_syllable_tail = (halant_group cn)* medial_group halant_or_matra_group syllable_tail;
    \\consonant_syllable = (Repha | CS)? cn complex_syllable_tail;
    \\vowel_syllable = reph? V n? (ZWJ | complex_syllable_tail);
    \\standalone_cluster = ((Repha | CS)? PLACEHOLDER | reph? DOTTEDCIRCLE) n? complex_syllable_tail;
    \\symbol_cluster = symbol syllable_tail;
    \\broken_cluster = reph? n? complex_syllable_tail;
    \\joiner_run = z z+;
, &.{
    .{ "consonant_syllable", .consonant },
    .{ "vowel_syllable", .vowel },
    .{ "standalone_cluster", .standalone },
    .{ "symbol_cluster", .symbol },
    .{ "SMPst", .non_indic },
    .{ "broken_cluster", .broken },
    .{ "joiner_run", .joiner_run },
    .{ "any", .non_indic },
});

const RephMode = enum {
    /// Ra + Halant 形成
    implicit,
    /// Ra + Halant + ZWJ 形成
    explicit,
    /// 单独编码的 repha，要重排
    log_repha,
};

const Config = struct {
    has_old_spec: bool = false,
    virama: u21 = 0,
    reph_pos: Position = .before_post,
    reph_mode: RephMode = .implicit,
    /// 下方形式只用在基字之后（否则前后都用）
    blwf_post_only: bool = false,
};

fn configOf(script: ?tags.Tag) Config {
    const s = script orelse return .{};
    return switch (s) {
        tag("Deva") => .{ .has_old_spec = true, .virama = 0x094D, .reph_pos = .before_post },
        tag("Beng") => .{ .has_old_spec = true, .virama = 0x09CD, .reph_pos = .after_sub },
        tag("Guru") => .{ .has_old_spec = true, .virama = 0x0A4D, .reph_pos = .before_sub },
        tag("Gujr") => .{ .has_old_spec = true, .virama = 0x0ACD, .reph_pos = .before_post },
        tag("Orya") => .{ .has_old_spec = true, .virama = 0x0B4D, .reph_pos = .after_main },
        tag("Taml") => .{ .has_old_spec = true, .virama = 0x0BCD, .reph_pos = .after_post },
        tag("Telu") => .{ .has_old_spec = true, .virama = 0x0C4D, .reph_pos = .after_post, .reph_mode = .explicit, .blwf_post_only = true },
        tag("Knda") => .{ .has_old_spec = true, .virama = 0x0CCD, .reph_pos = .after_post, .blwf_post_only = true },
        tag("Mlym") => .{ .has_old_spec = true, .virama = 0x0D4D, .reph_pos = .after_main, .reph_mode = .log_repha },
        else => .{},
    };
}

/// 特性（顺序和下面的下标一致）：前 11 个是基本特性，初始重排后一个一个应用；后 6 个在最终重排后一起应用
const Feature = struct { tags.Tag, FeatureFlags };
const global_joiners: FeatureFlags = .{ .global = true, .manual_zwnj = true, .manual_zwj = true, .per_syllable = true };
const joiners: FeatureFlags = .{ .manual_zwnj = true, .manual_zwj = true, .per_syllable = true };
const features = [_]Feature{
    .{ tag("nukt"), global_joiners }, .{ tag("akhn"), global_joiners }, .{ tag("rphf"), joiners },        .{ tag("rkrf"), global_joiners },
    .{ tag("pref"), joiners },        .{ tag("blwf"), joiners },        .{ tag("abvf"), joiners },        .{ tag("half"), joiners },
    .{ tag("pstf"), joiners },        .{ tag("vatu"), global_joiners }, .{ tag("cjct"), global_joiners },
    .{ tag("init"), joiners },        .{ tag("pres"), global_joiners }, .{ tag("abvs"), global_joiners }, .{ tag("blws"), global_joiners },
    .{ tag("psts"), global_joiners }, .{ tag("haln"), global_joiners },
};
const rphf = 2;
const pref = 4;
const blwf = 5;
const abvf = 6;
const half = 7;
const pstf = 8;
const init = 11;
const basic_features = 11;

/// 用来问“字体会不会替换”的几个特性
const Probe = enum { rphf, pref, blwf, pstf, vatu };

pub const PlanData = struct {
    config: Config,
    is_old_spec: bool,
    virama_glyph: u32,
    zero_context: bool,
    /// 各探测特性所在的 GSUB 阶段
    probe_stages: [5]?usize,
    masks: [features.len]u32,
};

fn collectFeatures(b: *Builder) Allocator.Error!void {
    // 在任何查找之前切音节
    try b.addPause(.gsub, setupSyllables);
    try b.enableFeature(tag("locl"), .{ .per_syllable = true }, 1);
    // 规范没要求 ccmp，但用到时一般在最前面
    try b.enableFeature(tag("ccmp"), .{ .per_syllable = true }, 1);
    try b.addPause(.gsub, initialReordering);
    for (features[0..basic_features]) |f| {
        try b.addFeature(f[0], f[1], 1);
        try b.addPause(.gsub, null);
    }
    try b.addPause(.gsub, finalReordering);
    for (features[basic_features..]) |f| try b.addFeature(f[0], f[1], 1);
}

fn overrideFeatures(b: *Builder) Allocator.Error!void {
    try b.disableFeature(tag("liga"));
    try b.addPause(.gsub, null);
}

fn dataCreate(p: *Plan, font: *const Font) Allocator.Error!void {
    const config = configOf(p.script);
    const old = config.has_old_spec and (p.chosen_script[0] & 0xFF) != '2';
    var d: PlanData = .{
        .config = config,
        .is_old_spec = old,
        .virama_glyph = if (config.virama != 0) font.glyph(config.virama) orelse 0 else 0,
        // 新规范（和只有一种规范的脚本）按零上下文匹配；马拉雅拉姆文新旧都带上下文（HarfBuzz 按 Windows 实测定的）
        .zero_context = !old and p.script != tag("Mlym"),
        .probe_stages = undefined,
        .masks = undefined,
    };
    for ([_]tags.Tag{ tag("rphf"), tag("pref"), tag("blwf"), tag("pstf"), tag("vatu") }, &d.probe_stages) |t, *s| s.* = p.featureStage(.gsub, t);
    for (features, &d.masks) |f, *m| m.* = if (f[1].global) 0 else p.oneMask(f[0]);
    p.data = .{ .indic = d };
}

/// 字体的这个特性会不会把 glyphs 替换掉（每个查找记一步工作量）
fn wouldSubstitute(p: *const Plan, font: *const Font, buf: *Buffer, probe: Probe, glyphs: []const u32) bool {
    if (!buf.successful) return false;
    const d = &p.data.indic;
    const stage = d.probe_stages[@intFromEnum(probe)] orelse return false;
    const lookups = p.stageLookups(.gsub, stage);
    if (buf.max_ops < @as(i64, @intCast(lookups.len))) {
        buf.successful = false;
        return false;
    }
    buf.max_ops -= @intCast(lookups.len);
    for (lookups) |l| if (gsub.wouldSubstitute(font.gsub, l.index, glyphs, d.zero_context)) return true;
    return false;
}

fn setupMasks(_: *const Plan, _: *const Font, buf: *Buffer) void {
    // 掩码要等切完音节、重排时才能定，这里只记类别和位置
    for (buf.infos()) |*i| {
        const pr = properties(i.codepoint);
        i.shaper_category = pr[0];
        i.shaper_aux = pr[1];
    }
}

fn decompose(_: *const Plan, _: *const Font, ab: u21) ?unicode.Decomposition {
    return switch (ab) {
        // 这几个不分解：天城文 RRA、孟加拉文 RRA / RHA、泰米尔文 AU
        0x0931, 0x09DC, 0x09DD, 0x0B94 => null,
        else => unicode.decompose(ab),
    };
}

fn compose(_: *const Plan, _: *const Font, a: u21, b: u21) ?u21 {
    // 不把拆开的元音符号重新组合
    if (unicode.isMark(unicode.generalCategory(a))) return null;
    // 组合排除里我们仍想组合的
    if (a == 0x09AF and b == 0x09BC) return 0x09DF;
    return unicode.compose(a, b);
}

// ---- 小工具 ----

fn cat(i: GlyphInfo) Category {
    return @enumFromInt(i.shaper_category);
}

fn pos(i: GlyphInfo) Position {
    return @enumFromInt(i.shaper_aux);
}

fn setPos(i: *GlyphInfo, p: Position) void {
    i.shaper_aux = @intFromEnum(p);
}

fn flag(c: Category) u64 {
    const v = @intFromEnum(c);
    return if (v < 64) @as(u64, 1) << @intCast(v) else 0;
}

fn flags(comptime list: []const Category) u64 {
    var m: u64 = 0;
    for (list) |c| m |= flag(c);
    return m;
}

const consonant_flags = flags(&.{ .C, .CS, .Ra, .CM, .V, .PLACEHOLDER, .DOTTEDCIRCLE });
const joiner_flags = flags(&.{ .ZWJ, .ZWNJ });
const matra_flags = flags(&.{ .M, .MPst });

/// 类别在 set 里（连字过的一律不算）
fn isOneOf(i: GlyphInfo, set: u64) bool {
    if (i.ligated()) return false;
    return flag(cat(i)) & set != 0;
}

fn isConsonant(i: GlyphInfo) bool {
    return isOneOf(i, consonant_flags);
}

fn isJoiner(i: GlyphInfo) bool {
    return isOneOf(i, joiner_flags);
}

fn isHalant(i: GlyphInfo) bool {
    return isOneOf(i, flag(.H));
}

fn ligatedNotMultiplied(i: GlyphInfo) bool {
    return i.ligated() and !i.multiplied();
}

// ---- 切音节 ----

const Scan = struct {
    buf: *Buffer,
    marker: syllables.Marker = .{},

    pub fn category(s: *Scan, i: usize) u8 {
        return s.buf.info[i].shaper_category;
    }

    pub fn found(s: *Scan, start: usize, end: usize, kind: Kind) usize {
        if (kind == .joiner_run) {
            // 连接符串：除最后一个外各自成一个非印度系音节，从最后一个重扫（它可能和后面组成音节）。
            // 结果和逐个当 other 一样，只是避免长串连接符的二次方扫描（同 HarfBuzz 的 found_joiner_run）
            for (start..end - 1) |i| s.marker.mark(s.buf, i, i + 1, @intFromEnum(Kind.non_indic));
            return end - 1;
        }
        s.marker.mark(s.buf, start, end, @intFromEnum(kind));
        if (kind == .broken) s.buf.scratch.broken_syllable = true;
        return end;
    }
};

fn kindOf(i: GlyphInfo) Kind {
    return @enumFromInt(@min(i.syllable & 0x0F, @intFromEnum(Kind.non_indic)));
}

fn setupSyllables(_: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    var s: Scan = .{ .buf = buf };
    machine.scan(&s, buf.len);
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        syllables.recordCut(buf, r.start, r.end);
        buf.unsafeToBreak(r.start, r.end);
    }
    return false;
}

// ---- 初始重排 ----

/// 辅音在字体里有没有下方 / 后方形式：旧规范是辅音 + virama，新规范是 virama + 辅音，有些字体把旧规范的查找原样拷到新规范，
/// Uniscribe 也认，所以两种顺序都试；vatu 也算下方
fn consonantPosition(p: *const Plan, font: *const Font, buf: *Buffer, consonant: u32, virama: u32) Position {
    const g = [3]u32{ virama, consonant, virama };
    if (wouldSubstitute(p, font, buf, .blwf, g[0..2]) or wouldSubstitute(p, font, buf, .blwf, g[1..3]) or
        wouldSubstitute(p, font, buf, .vatu, g[0..2]) or wouldSubstitute(p, font, buf, .vatu, g[1..3])) return .below_c;
    if (wouldSubstitute(p, font, buf, .pstf, g[0..2]) or wouldSubstitute(p, font, buf, .pstf, g[1..3])) return .post_c;
    if (wouldSubstitute(p, font, buf, .pref, g[0..2]) or wouldSubstitute(p, font, buf, .pref, g[1..3])) return .post_c;
    return .base_c;
}

fn updateConsonantPositions(p: *const Plan, font: *const Font, buf: *Buffer) void {
    const virama = p.data.indic.virama_glyph;
    if (virama == 0) return;
    for (buf.info[0..buf.len]) |*i| {
        if (pos(i.*) == .base_c) setPos(i, consonantPosition(p, font, buf, i.codepoint, virama));
    }
}

fn initialReordering(p: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!bool {
    updateConsonantPositions(p, font, buf);
    const ret = try syllables.insertDottedCircles(font, buf, .{
        .broken_kind = @intFromEnum(Kind.broken),
        .category = @intFromEnum(Category.DOTTEDCIRCLE),
        .repha_category = @intFromEnum(Category.Repha),
        .position = @intFromEnum(Position.end),
        .ra_category = @intFromEnum(Category.Ra),
        .halant_category = @intFromEnum(Category.H),
    });
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        // locl、ccmp 或插入的虚线圆可能又把一段推过了长度上限；最终重排要看到一样的分段
        syllables.recordCut(buf, r.start, r.end);
        switch (kindOf(buf.info[r.start])) {
            // 元音和占位符、虚线圆都当辅音处理（破碎音节已经补了虚线圆）
            .consonant, .vowel, .standalone, .broken => initialReorderSyllable(p, font, buf, r.start, r.end),
            else => {},
        }
    }
    return ret;
}

fn initialReorderSyllable(p: *const Plan, font: *const Font, buf: *Buffer, start: usize, end: usize) void {
    const d = &p.data.indic;
    const info = buf.info;

    // 兼容卡纳达文的旧用法：Ra + H + ZWJ 要和 Ra + ZWJ + H 一样
    if (p.script == tag("Knda") and start + 3 <= end and isOneOf(info[start], flag(.Ra)) and
        isOneOf(info[start + 1], flag(.H)) and isOneOf(info[start + 2], flag(.ZWJ)))
    {
        buf.mergeClusters(start + 1, start + 3);
        std.mem.swap(GlyphInfo, &info[start + 1], &info[start + 2]);
    }

    // 1. 找基字：从音节末尾往前，直到一个没有下方 / 后方形式的辅音（后方形式必须在下方形式之后），或到第一个辅音。
    //    音节以 Ra + Halant 开头（脚本有 reph）且不止一个辅音时，Ra 不当基字
    var base = end;
    var has_reph = false;
    {
        var limit = start;
        if (d.masks[rphf] != 0 and start + 3 <= end and
            ((d.config.reph_mode == .implicit and !isJoiner(info[start + 2])) or
            (d.config.reph_mode == .explicit and cat(info[start + 2]) == .ZWJ)))
        {
            // 看 rphf 会不会替换
            const g = [3]u32{ info[start].codepoint, info[start + 1].codepoint, if (d.config.reph_mode == .explicit) info[start + 2].codepoint else 0 };
            if (wouldSubstitute(p, font, buf, .rphf, g[0..2]) or
                (d.config.reph_mode == .explicit and wouldSubstitute(p, font, buf, .rphf, g[0..3])))
            {
                limit += 2;
                while (limit < end and isJoiner(info[limit])) limit += 1;
                base = start;
                has_reph = true;
            }
        } else if (d.config.reph_mode == .log_repha and cat(info[start]) == .Repha) {
            limit += 1;
            while (limit < end and isJoiner(info[limit])) limit += 1;
            base = start;
            has_reph = true;
        }

        var i = end;
        var seen_below = false;
        while (true) {
            i -= 1;
            if (isConsonant(info[i])) {
                if (pos(info[i]) != .below_c and (pos(info[i]) != .post_c or seen_below)) {
                    base = i;
                    break;
                }
                if (pos(info[i]) == .below_c) seen_below = true;
                // 前置重排的 Ra 标成 post_c，上面已经跳过
                base = i;
            } else if (start < i and cat(info[i]) == .ZWJ and cat(info[i - 1]) == .H) {
                // Halant 后的 ZWJ 止住找基字、要显式半形；Halant 前的 ZWJ 要下加形式，继续找（如孟加拉文 Ra,H,Ya）
                break;
            }
            if (i <= limit) break;
        }
        // 只有 Ra 一个辅音：不形成 reph，Ra 当基字
        if (has_reph and base == start and limit - base <= 2) has_reph = false;
    }

    // 2. 元音符号分解和 3. 标记规范顺序已经由归一化做了

    for (info[start..base]) |*x| setPos(x, @enumFromInt(@min(@intFromEnum(Position.pre_c), x.shaper_aux)));
    if (base < end) setPos(&info[base], .base_c);
    if (has_reph) setPos(&info[start], .ra_to_become_reph);

    // 旧规范：基字后的第一个 Halant 移到最后一个辅音之后（卡纳达文已经有 Halant 时不移）
    if (d.is_old_spec) {
        const disallow_double = p.script == tag("Knda");
        var i = base + 1;
        while (i < end) : (i += 1) {
            if (cat(info[i]) != .H) continue;
            var j = end - 1;
            while (j > i) : (j -= 1) {
                if (isConsonant(info[j]) or (disallow_double and cat(info[j]) == .H)) break;
            }
            if (cat(info[j]) != .H and j > i) {
                const t = info[i];
                std.mem.copyForwards(GlyphInfo, info[i..j], info[i + 1 .. j + 1]);
                info[j] = t;
            }
            break;
        }
    }

    // 杂项标记跟着前一个字符走
    {
        var last: Position = .start;
        for (start..end) |i| {
            const c = cat(info[i]);
            if (flag(c) & (joiner_flags | flags(&.{ .N, .RS, .CM, .H })) != 0) {
                setPos(&info[i], last);
                if (c == .H and pos(info[i]) == .pre_m) {
                    // Uniscribe 不让 Halant 跟着左侧元音走（TEST: U+092B,U+093F,U+094D）
                    var j = i;
                    while (j > start) : (j -= 1) {
                        if (pos(info[j - 1]) != .pre_m) {
                            setPos(&info[i], pos(info[j - 1]));
                            break;
                        }
                    }
                }
            } else if (pos(info[i]) != .smvd) {
                if (c == .MPst and i > start and cat(info[i - 1]) == .SM) setPos(&info[i - 1], pos(info[i]));
                last = pos(info[i]);
            }
        }
    }
    // 基字后的辅音拥有它前面（自上一个辅音或元音符号以来）的东西
    {
        var last = base;
        for (base + 1..end) |i| {
            if (isConsonant(info[i])) {
                for (last + 1..i) |j| {
                    if (@intFromEnum(pos(info[j])) < @intFromEnum(Position.smvd)) setPos(&info[j], pos(info[i]));
                }
                last = i;
            } else if (flag(cat(info[i])) & matra_flags != 0) last = i;
        }
    }

    {
        // 暂时用 syllable 记原来的序号，排序后用来合并簇
        const syllable = info[start].syllable;
        for (start..end) |i| info[i].syllable = @intCast(i - start);
        std.sort.insertion(GlyphInfo, info[start..end], {}, struct {
            fn lt(_: void, a: GlyphInfo, b: GlyphInfo) bool {
                return a.shaper_aux < b.shaper_aux;
            }
        }.lt);
        // 重新找基字；顺便把左侧元音序列反过来（harfbuzz#3863）
        var first_left = end;
        var last_left = end;
        base = end;
        for (start..end) |i| {
            if (pos(info[i]) == .base_c) {
                base = i;
                break;
            } else if (pos(info[i]) == .pre_m) {
                if (first_left == end) first_left = i;
                last_left = i;
            }
        }
        if (first_left < last_left) {
            buf.reverseRange(first_left, last_left + 1);
            // nukta 等再反回来
            var i = first_left;
            for (first_left..last_left + 1) |j| {
                if (flag(cat(info[j])) & matra_flags != 0) {
                    buf.reverseRange(i, j + 1);
                    i = j + 1;
                }
            }
        }
        // 基字后的位置可能乱排：旧规范（会挪 Halant）把基字后的全合并，否则按排序的置换环合并必要的簇。
        // 基字前的留给最终重排（harfbuzz#2272）
        if (d.is_old_spec or end - start > 127) {
            buf.mergeClusters(base, end);
        } else {
            for (base..end) |i| {
                if (info[i].syllable == 255) continue;
                var min = i;
                var max = i;
                var j = start + info[i].syllable;
                while (j != i) {
                    min = @min(min, j);
                    max = @max(max, j);
                    const next = start + info[j].syllable;
                    info[j].syllable = 255;
                    j = next;
                }
                buf.mergeClusters(@max(base, min), max + 1);
            }
        }
        for (info[start..end]) |*x| x.syllable = syllable;
    }

    // 掩码
    {
        var i = start;
        while (i < end and pos(info[i]) == .ra_to_become_reph) : (i += 1) info[i].mask |= d.masks[rphf];
        var mask = d.masks[half];
        if (!d.is_old_spec and !d.config.blwf_post_only) mask |= d.masks[blwf];
        for (info[start..base]) |*x| x.mask |= mask;
        mask = d.masks[blwf] | d.masks[abvf] | d.masks[pstf];
        if (base + 1 < end) for (info[base + 1 .. end]) |*x| {
            x.mask |= mask;
        };
    }

    // 旧规范天城文的睹毛 Ra：半形下的 vattu 也开 blwf（Ra,Halant,ZWJ 是正当的睹毛形式，不影响）
    if (d.is_old_spec and p.script == tag("Deva")) {
        var i = start;
        while (i + 1 < base) : (i += 1) {
            if (cat(info[i]) == .Ra and cat(info[i + 1]) == .H and (i + 2 == base or cat(info[i + 2]) != .ZWJ)) {
                info[i].mask |= d.masks[blwf];
                info[i + 1].mask |= d.masks[blwf];
            }
        }
    }

    // 找 Halant,Ra 标上 pref（前置重排）
    const pref_len = 2;
    if (d.masks[pref] != 0 and base + pref_len < end) {
        var i = base + 1;
        while (i + pref_len - 1 < end) : (i += 1) {
            const g = [2]u32{ info[i].codepoint, info[i + 1].codepoint };
            if (wouldSubstitute(p, font, buf, .pref, &g)) {
                info[i].mask |= d.masks[pref];
                info[i + 1].mask |= d.masks[pref];
                break;
            }
        }
    }

    // ZWNJ 关掉前面（到上一个辅音为止）的 half；ZWJ / ZWNJ 只要在那里就挡住 cjct
    for (start + 1..end) |i| {
        if (!isJoiner(info[i])) continue;
        const non_joiner = cat(info[i]) == .ZWNJ;
        var j = i;
        while (true) {
            j -= 1;
            if (non_joiner) info[j].mask &= ~d.masks[half];
            if (!(j > start and !isConsonant(info[j]))) break;
        }
    }
}

// ---- 最终重排 ----

fn finalReordering(p: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    if (buf.len == 0) return false;
    var it = syllables.iterate(buf);
    while (it.next()) |r| finalReorderSyllable(p, buf, r.start, r.end);
    return false;
}

fn finalReorderSyllable(p: *const Plan, buf: *Buffer, start: usize, end: usize) void {
    const d = &p.data.indic;
    const info = buf.info;
    const script = p.script;

    // 前面的连字和多重替换可能丢了 Halant 的类别：是 virama 字形、又是连字拆出来的，就认回 H
    if (d.virama_glyph != 0) {
        for (info[start..end]) |*x| {
            if (x.codepoint == d.virama_glyph and x.ligated() and x.multiplied()) {
                x.shaper_category = @intFromEnum(Category.H);
                x.clearLigatedAndMultiplied();
            }
        }
    }

    var try_pref = d.masks[pref] != 0;

    // 重新找基字
    var base = start;
    while (base < end) : (base += 1) {
        if (@intFromEnum(pos(info[base])) < @intFromEnum(Position.base_c)) continue;
        if (try_pref and base + 1 < end) {
            for (base + 1..end) |i| {
                if (info[i].mask & d.masks[pref] == 0) continue;
                if (!(info[i].substituted() and ligatedNotMultiplied(info[i]))) {
                    // pref 候选没形成：基字就在这附近
                    base = i;
                    while (base < end and isHalant(info[base])) base += 1;
                    if (base < end) setPos(&info[base], .base_c);
                    try_pref = false;
                }
                break;
            }
            if (base == end) break;
        }
        // 马拉雅拉姆文：跳过没形成的下方（不是后方）形式
        if (script == tag("Mlym")) {
            var i = base + 1;
            while (i < end) : (i += 1) {
                while (i < end and isJoiner(info[i])) i += 1;
                if (i == end or !isHalant(info[i])) break;
                i += 1;
                while (i < end and isJoiner(info[i])) i += 1;
                if (i < end and isConsonant(info[i]) and pos(info[i]) == .below_c) {
                    base = i;
                    setPos(&info[base], .base_c);
                }
            }
        }
        if (start < base and @intFromEnum(pos(info[base])) > @intFromEnum(Position.base_c)) base -= 1;
        break;
    }
    if (base == end and start < base and isOneOf(info[base - 1], flag(.ZWJ))) base -= 1;
    if (base < end) {
        while (start < base and isOneOf(info[base], flag(.N) | flag(.H))) base -= 1;
    }

    // 左侧元音：按半形的形成情况移到“最后一个独立 Halant 之后、主辅音之前”。实测 Uniscribe：Halant 后是 ZWJ 时不移到它后面，
    // 是 ZWNJ 时移到它后面（状态机已经把 Halant,ZWNJ 当音节结尾）（harfbuzz#1070）
    if (start + 1 < end and start < base) {
        var new_pos = if (base == end) base - 2 else base - 1;
        // 马拉雅拉姆文 / 泰米尔文没有半形，half 形成的是 chillu 或连字的显式 virama，元音放在它们后面
        if (script != tag("Mlym") and script != tag("Taml")) {
            while (true) {
                while (new_pos > start and !isOneOf(info[new_pos], matra_flags | flag(.H))) new_pos -= 1;
                // 找到的 Halant 不是元音自己的，才算
                if (isHalant(info[new_pos]) and pos(info[new_pos]) != .pre_m) {
                    if (new_pos + 1 < end and cat(info[new_pos + 1]) == .ZWJ and new_pos > start) {
                        // ZWJ 跟在后面：继续往前找
                        new_pos -= 1;
                        continue;
                    }
                } else new_pos = start; // 不移
                break;
            }
        }
        if (start < new_pos and pos(info[new_pos]) != .pre_m) {
            var i = new_pos;
            while (i > start) : (i -= 1) {
                if (pos(info[i - 1]) != .pre_m) continue;
                const old_pos = i - 1;
                if (old_pos < base and base <= new_pos) base -= 1;
                const tmp = info[old_pos];
                std.mem.copyForwards(GlyphInfo, info[old_pos..new_pos], info[old_pos + 1 .. new_pos + 1]);
                info[new_pos] = tmp;
                // 合并簇故意放在重排之后
                buf.mergeClusters(new_pos, @min(end, base + 1));
                new_pos -= 1;
            }
        } else {
            for (start..base) |i| {
                if (pos(info[i]) == .pre_m) {
                    buf.mergeClusters(i, @min(end, base + 1));
                    break;
                }
            }
        }
    }

    // reph：由字符序列（Ra,H / Ra,H,ZWJ）形成的，只在连成 reph 形式后移动；单独编码的 repha，只在没连字时移动
    if (start + 1 < end and pos(info[start]) == .ra_to_become_reph and
        ((cat(info[start]) == .Repha) != ligatedNotMultiplied(info[start])))
    {
        const reph_pos = d.config.reph_pos;
        const new_reph_pos = blk: {
            // 步骤 2（不是 after_post 时）和步骤 5：第一个显式 Halant 之后（后面跟着 ZWJ / ZWNJ 时在它后面）
            const after_halant = struct {
                fn f(info_: []GlyphInfo, start_: usize, base_: usize) ?usize {
                    var q = start_ + 1;
                    while (q < base_ and !isHalant(info_[q])) q += 1;
                    if (q < base_ and isHalant(info_[q])) {
                        if (q + 1 < base_ and isJoiner(info_[q + 1])) q += 1;
                        return q;
                    }
                    return null;
                }
            }.f;
            if (reph_pos != .after_post) {
                if (after_halant(info, start, base)) |q| break :blk q;
                // 步骤 3：主辅音之后
                if (reph_pos == .after_main) {
                    var q = base;
                    while (q + 1 < end and @intFromEnum(pos(info[q + 1])) <= @intFromEnum(Position.after_main)) q += 1;
                    if (q < end) break :blk q;
                }
                // 步骤 4：后方辅音之前
                if (reph_pos == .after_sub) {
                    var q = base;
                    while (q + 1 < end) : (q += 1) {
                        switch (pos(info[q + 1])) {
                            .post_c, .after_post, .smvd => break,
                            else => {},
                        }
                    }
                    if (q < end) break :blk q;
                }
            }
            // 步骤 5
            if (after_halant(info, start, base)) |q| break :blk q;
            // 步骤 6：音节末尾（跳过 SMVD）；落在元音,Halant 后面时放在那个 Halant 前面，好和元音作用
            var q = end - 1;
            while (q > start and pos(info[q]) == .smvd) q -= 1;
            if (isHalant(info[q])) {
                // 同 HarfBuzz：循环上界跟着 q 一起变
                var i = base + 1;
                while (i < q) : (i += 1) {
                    if (flag(cat(info[i])) & matra_flags != 0) q -= 1;
                }
            }
            break :blk q;
        };
        buf.mergeClusters(start, new_reph_pos + 1);
        const reph = info[start];
        std.mem.copyForwards(GlyphInfo, info[start..new_reph_pos], info[start + 1 .. new_reph_pos + 1]);
        info[new_reph_pos] = reph;
        if (start < base and base <= new_reph_pos) base -= 1;
    }

    // 前置重排的辅音（pref）：只移 pref 连成的字形，目标位置同左侧元音，找不到就放在主辅音前
    if (try_pref and base + 1 < end) {
        for (base + 1..end) |i| {
            if (info[i].mask & d.masks[pref] == 0) continue;
            if (ligatedNotMultiplied(info[i])) {
                var new_pos = base;
                if (script != tag("Mlym") and script != tag("Taml")) {
                    while (new_pos > start and !isOneOf(info[new_pos - 1], matra_flags | flag(.H))) new_pos -= 1;
                }
                if (new_pos > start and isHalant(info[new_pos - 1])) {
                    if (new_pos < end and isJoiner(info[new_pos])) new_pos += 1;
                }
                const old_pos = i;
                buf.mergeClusters(new_pos, old_pos + 1);
                const tmp = info[old_pos];
                std.mem.copyBackwards(GlyphInfo, info[new_pos + 1 .. old_pos + 1], info[new_pos..old_pos]);
                info[new_pos] = tmp;
                if (new_pos <= base and base < old_pos) base += 1;
            }
            break;
        }
    }

    // 词首的左侧元音开 init
    if (pos(info[start]) == .pre_m) {
        const prev: unicode.GeneralCategory = if (start > 0)
            info[start - 1].generalCategory()
        else if (buf.pre_len > 0)
            unicode.generalCategory(buf.pre_context[0])
        else
            .Zs;
        // 前一个不是 Cf..Mn（格式、未分配、私用、代理、字母、标记）就是词首
        const v = @intFromEnum(prev);
        if (!(v >= @intFromEnum(unicode.GeneralCategory.Cf) and v <= @intFromEnum(unicode.GeneralCategory.Mn)))
            info[start].mask |= d.masks[init]
        else if (start > 0)
            buf.unsafeToBreak(start - 1, start + 1);
    }
}
