//! 阿拉伯整形器（阿拉伯文、叙利亚文；蒙古文等阿拉伯式连写的脚本由 USE 整形器借用这里的连写）。对照 HarfBuzz 的 hb-ot-shaper-arabic.cc：
//! - 连写：按 ArabicShaping 的连写类型跑状态机，给每个字形定 isol / fina / fin2 / fin3 / medi / med2 / init 哪个特性；
//! - 特性顺序：stch → ccmp、locl → 各连写特性（之间有停顿）→ rlig → calt → liga、clig → mset；
//! - 回退：阿拉伯文的字体没有这些特性时，用 cmap 里的 Unicode 呈现形式合成 GSUB 查找（单个替换 + 连字）；
//! - stch（叙利亚文的伸展）：拆出来的部件按词宽重复铺满；
//! - 修饰组合标记（UAX #53）重排到同组合类的最前面。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("../shape/tags.zig");
const tag = tags.tag;
const unicode = @import("../unicode/root.zig");
const data = @import("arabic_data.zig");
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Builder = plan_mod.Builder;
const Shaper = plan_mod.Shaper;
const Buffer = @import("../shape/buffer.zig").Buffer;
const Font = @import("../shape/font.zig").Font;
const info_mod = @import("../shape/info.zig");
const GlyphInfo = info_mod.GlyphInfo;
const apply = @import("../layout/apply.zig");
const LookupFlag = @import("../layout/common.zig").LookupFlag;

pub const shaper: Shaper = .{
    .collect_features = collectFeatures,
    .data_create = dataCreate,
    .postprocess_glyphs = applyStch,
    .setup_masks = setupMasks,
    .normalize = .{ .reorder_marks = reorderMarks },
    .zero_width_marks = .by_gdef_late,
    .fallback_position = true,
};

/// 连写类型（编号和 gen-unicode 生成的表一致）
pub const JoiningType = enum(u8) { u, l, r, d, alaph, dalath_rish, t, x };

pub fn joiningType(cp: u32, gc: unicode.GeneralCategory) JoiningType {
    const j: JoiningType = if (cp > 0x10FFFF) .x else @enumFromInt(data.joining_blocks[data.joining_index[cp / data.block]][cp % data.block]);
    if (j != .x) return j;
    return if (gc == .Mn or gc == .Me or gc == .Cf) .t else .u;
}

/// 连写动作（和特性数组同序）；同一个字节还用来记 stch 的部件种类
const Action = enum(u8) { isol, fina, fin2, fin3, medi, med2, init, none, stch_fixed, stch_repeating };
const num_features = 7;
const features = [num_features]tags.Tag{ tag("isol"), tag("fina"), tag("fin2"), tag("fin3"), tag("medi"), tag("med2"), tag("init") };

fn isSyriacFeature(t: tags.Tag) bool {
    const last: u8 = @truncate(t);
    return last == '2' or last == '3';
}

const Entry = struct { prev: Action, curr: Action, next: u8 };
/// 状态 × 连写类型（U L R D 阿拉夫 达拉特-里什）
const state_table = [7][6]Entry{
    // 0：前一个是 U，不连
    .{ .{ .prev = .none, .curr = .none, .next = 0 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .none, .curr = .isol, .next = 1 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .none, .curr = .isol, .next = 1 }, .{ .prev = .none, .curr = .isol, .next = 6 } },
    // 1：前一个是 R 或孤立的阿拉夫，不连
    .{ .{ .prev = .none, .curr = .none, .next = 0 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .none, .curr = .isol, .next = 1 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .none, .curr = .fin2, .next = 5 }, .{ .prev = .none, .curr = .isol, .next = 6 } },
    // 2：前一个是孤立形式的 D / L，愿意连
    .{ .{ .prev = .none, .curr = .none, .next = 0 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .init, .curr = .fina, .next = 1 }, .{ .prev = .init, .curr = .fina, .next = 3 }, .{ .prev = .init, .curr = .fina, .next = 4 }, .{ .prev = .init, .curr = .fina, .next = 6 } },
    // 3：前一个是词尾形式的 D，愿意连
    .{ .{ .prev = .none, .curr = .none, .next = 0 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .medi, .curr = .fina, .next = 1 }, .{ .prev = .medi, .curr = .fina, .next = 3 }, .{ .prev = .medi, .curr = .fina, .next = 4 }, .{ .prev = .medi, .curr = .fina, .next = 6 } },
    // 4：前一个是词尾的阿拉夫，不连
    .{ .{ .prev = .none, .curr = .none, .next = 0 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .med2, .curr = .isol, .next = 1 }, .{ .prev = .med2, .curr = .isol, .next = 2 }, .{ .prev = .med2, .curr = .fin2, .next = 5 }, .{ .prev = .med2, .curr = .isol, .next = 6 } },
    // 5：前一个是 fin2 / fin3 的阿拉夫，不连
    .{ .{ .prev = .none, .curr = .none, .next = 0 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .isol, .curr = .isol, .next = 1 }, .{ .prev = .isol, .curr = .isol, .next = 2 }, .{ .prev = .isol, .curr = .fin2, .next = 5 }, .{ .prev = .isol, .curr = .isol, .next = 6 } },
    // 6：前一个是达拉特 / 里什，不连
    .{ .{ .prev = .none, .curr = .none, .next = 0 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .none, .curr = .isol, .next = 1 }, .{ .prev = .none, .curr = .isol, .next = 2 }, .{ .prev = .none, .curr = .fin3, .next = 5 }, .{ .prev = .none, .curr = .isol, .next = 6 } },
};

/// 计划里阿拉伯整形器的数据
pub const PlanData = struct {
    /// 每个动作的掩码（none 是 0）
    masks: [num_features + 1]u32 = @splat(0),
    do_fallback: bool = false,
    has_stch: bool = false,
    /// 回退用的合成查找（序列化好的 GSUB 查找字节）和它们的掩码
    fallback: [7]?Fallback = @splat(null),

    pub const Fallback = struct { mask: u32, lookup: []u8 };

    pub fn deinit(d: *PlanData, gpa: Allocator) void {
        for (&d.fallback) |*f| if (f.*) |x| {
            gpa.free(x.lookup);
            f.* = null;
        };
    }
};

fn collectFeatures(b: *Builder) Allocator.Error!void {
    // 按阿拉伯文规范的顺序加特性，中间大多有停顿：init / medi 等和 rlig 之间的停顿是必须的；
    // 阿拉伯文在 rlig 和 calt 之间也停（IranNastaliq 的 ALLAH 连字要这样），蒙古文不停
    try b.enableFeature(tag("stch"), .{}, 1);
    try b.addPause(.gsub, recordStch);
    try b.enableFeature(tag("ccmp"), .{ .manual_zwj = true }, 1);
    try b.enableFeature(tag("locl"), .{ .manual_zwj = true }, 1);
    try b.addPause(.gsub, null);
    const is_arabic = b.props.script == tag("Arab");
    for (features) |f| {
        const has_fallback = is_arabic and !isSyriacFeature(f);
        try b.addFeature(f, .{ .manual_zwj = true, .has_fallback = has_fallback }, 1);
        try b.addPause(.gsub, null);
    }
    try b.addPause(.gsub, null);
    // Unicode 说 ZWNJ 表示不连字；阿拉伯文里 ZWJ 也是，所以主要的连字特性都按 manual_zwj 跑
    try b.enableFeature(tag("rlig"), .{ .manual_zwj = true, .has_fallback = true }, 1);
    if (is_arabic) try b.addPause(.gsub, fallbackShape);
    try b.enableFeature(tag("calt"), .{ .manual_zwj = true }, 1);
    if (!b.hasFeature(tag("rclt"))) try b.addPause(.gsub, null);
    try b.enableFeature(tag("liga"), .{ .manual_zwj = true }, 1);
    try b.enableFeature(tag("clig"), .{ .manual_zwj = true }, 1);
    // cswh 规范说默认关，不开
    try b.enableFeature(tag("mset"), .{ .manual_zwj = true }, 1);
}

fn dataCreate(p: *Plan, font: *const Font) Allocator.Error!void {
    p.data = .{ .arabic = try planData(p, font) };
}

/// 连写用的计划数据（USE 整形器给阿拉伯式连写的脚本也用）
pub fn planData(p: *const Plan, font: *const Font) Allocator.Error!PlanData {
    var d: PlanData = .{ .do_fallback = p.script == tag("Arab"), .has_stch = p.oneMask(tag("stch")) != 0 };
    for (features, 0..) |f, i| {
        d.masks[i] = p.oneMask(f);
        d.do_fallback = d.do_fallback and (isSyriacFeature(f) or p.needsFallback(f));
    }
    if (d.do_fallback) try buildFallback(p, font, &d);
    return d;
}

/// 用阿拉伯式连写的脚本（同 HarfBuzz 的 has_arabic_joining）
pub fn hasJoining(script: ?tags.Tag) bool {
    const s = script orelse return false;
    return switch (s) {
        tag("Adlm"), tag("Arab"), tag("Chrs"), tag("Rohg"), tag("Mand"), tag("Mani"), tag("Mong"), tag("Nkoo"), tag("Ougr"), tag("Phag"), tag("Phlp"), tag("Sogd"), tag("Syrc") => true,
        else => false,
    };
}

/// 给每个字形定连写动作（同 HarfBuzz 的 arabic_joining），并按动作加掩码
pub fn setupMasksWith(d: *const PlanData, buf: *Buffer, script: ?tags.Tag) void {
    joining(buf);
    if (script == tag("Mong")) {
        // 蒙古文自由变体选择符跟着前一个字形的动作
        const items = buf.infos();
        for (1..items.len) |i| {
            const u = items[i].codepoint;
            if ((u >= 0x180B and u <= 0x180D) or u == 0x180F) items[i].shaper_aux = items[i - 1].shaper_aux;
        }
    }
    for (buf.infos()) |*i| {
        const a = @min(i.shaper_aux, num_features);
        i.mask |= d.masks[a];
    }
}

fn setupMasks(p: *const Plan, _: *const Font, buf: *Buffer) void {
    setupMasksWith(&p.data.arabic, buf, p.script);
}

fn joining(buf: *Buffer) void {
    const items = buf.infos();
    var prev: ?usize = null;
    var state: u8 = 0;
    // 前文
    for (buf.pre_context[0..buf.pre_len]) |cp| {
        const jt = joiningType(cp, unicode.generalCategory(cp));
        if (jt == .t) continue;
        state = state_table[state][@intFromEnum(jt)].next;
        break;
    }
    for (items, 0..) |*info, i| {
        const jt = joiningType(info.codepoint, info.generalCategory());
        if (jt == .t) {
            info.shaper_aux = @intFromEnum(Action.none);
            continue;
        }
        const e = state_table[state][@intFromEnum(jt)];
        if (e.prev != .none and prev != null) {
            items[prev.?].shaper_aux = @intFromEnum(e.prev);
            buf.safeToInsertTatweel(prev.?, i + 1);
        } else if (prev) |pv| {
            if (@intFromEnum(jt) >= @intFromEnum(JoiningType.r) or (2 <= state and state <= 5)) buf.unsafeToConcat(pv, i + 1);
        } else if (@intFromEnum(jt) >= @intFromEnum(JoiningType.r)) {
            buf.unsafeToConcatFromOutbuffer(0, i + 1);
        }
        info.shaper_aux = @intFromEnum(e.curr);
        prev = i;
        state = e.next;
    }
    // 后文
    for (buf.post_context[0..buf.post_len]) |cp| {
        const jt = joiningType(cp, unicode.generalCategory(cp));
        if (jt == .t) continue;
        const e = state_table[state][@intFromEnum(jt)];
        if (e.prev != .none and prev != null) {
            items[prev.?].shaper_aux = @intFromEnum(e.prev);
            buf.safeToInsertTatweel(prev.?, buf.len);
        } else if (2 <= state and state <= 5) {
            buf.unsafeToConcat(prev, buf.len);
        }
        break;
    }
}

// ---- 回退：用 Unicode 呈现形式合成 GSUB 查找 ----

/// 和 shaping 表每行的顺序一样（initial medial final isolated），再是三个 rlig
const fallback_features = [7]tags.Tag{ tag("init"), tag("medi"), tag("fina"), tag("isol"), tag("rlig"), tag("rlig"), tag("rlig") };

fn buildFallback(p: *const Plan, font: *const Font, d: *PlanData) Allocator.Error!void {
    var j: usize = 0;
    for (fallback_features, 0..) |f, i| {
        const mask = p.oneMask(f);
        if (mask == 0) continue;
        const lookup = (if (i < 4) try synthesizeSingle(p.gpa, font, i) else switch (i) {
            4 => try synthesizeLigatures(p.gpa, font, &data.ligatures3, LookupFlag.ignore_marks),
            5 => try synthesizeLigatures(p.gpa, font, &data.ligatures2, LookupFlag.ignore_marks),
            else => try synthesizeLigatures(p.gpa, font, &data.mark_ligatures2, 0),
        }) orelse continue;
        d.fallback[j] = .{ .mask = mask, .lookup = lookup };
        j += 1;
    }
}

const Pair = struct { glyph: u16, sub: u16 };

fn synthesizeSingle(gpa: Allocator, font: *const Font, which: usize) Allocator.Error!?[]u8 {
    var pairs: std.ArrayList(Pair) = .empty;
    defer pairs.deinit(gpa);
    for (data.shaping, 0..) |forms, k| {
        const s = forms[which];
        if (s == 0) continue;
        const u: u21 = @intCast(data.shaping_first + k);
        const ug = font.glyph(u) orelse continue;
        const sg = font.glyph(s) orelse continue;
        if (ug == sg or ug > 0xFFFF or sg > 0xFFFF) continue;
        try pairs.append(gpa, .{ .glyph = @intCast(ug), .sub = @intCast(sg) });
    }
    if (pairs.items.len == 0) return null;
    std.sort.insertion(Pair, pairs.items, {}, struct {
        fn lt(_: void, a: Pair, b: Pair) bool {
            return a.glyph < b.glyph;
        }
    }.lt);
    // 同一个字形只留第一个（覆盖表里不能重复）
    var n: usize = 0;
    for (pairs.items) |x| {
        if (n > 0 and pairs.items[n - 1].glyph == x.glyph) continue;
        pairs.items[n] = x;
        n += 1;
    }
    const items = pairs.items[0..n];
    // 查找：类型 1、IgnoreMarks、一个子表；子表格式 2 + 覆盖表格式 1
    var w: Writer = .{};
    defer w.out.deinit(gpa);
    try w.u16s(gpa, &.{ 1, LookupFlag.ignore_marks, 1, 8 });
    const sub_at = w.out.items.len;
    const cov_off: u16 = @intCast(6 + 2 * n);
    try w.u16s(gpa, &.{ 2, cov_off, @intCast(n) });
    for (items) |x| try w.u16s(gpa, &.{x.sub});
    std.debug.assert(w.out.items.len - sub_at == cov_off);
    try w.u16s(gpa, &.{ 1, @intCast(n) });
    for (items) |x| try w.u16s(gpa, &.{x.glyph});
    return try w.out.toOwnedSlice(gpa);
}

fn synthesizeLigatures(gpa: Allocator, font: *const Font, comptime table: anytype, flags: u16) Allocator.Error!?[]u8 {
    const comps = table[0].len - 2;
    const First = struct { glyph: u16, start: usize };
    var firsts: std.ArrayList(First) = .empty;
    defer firsts.deinit(gpa);
    // 表按第一个分量排好、同一个第一分量的连着放
    var k: usize = 0;
    while (k < table.len) {
        const first_u = table[k][0];
        var e = k;
        while (e < table.len and table[e][0] == first_u) e += 1;
        if (font.glyph(first_u)) |g| try firsts.append(gpa, .{ .glyph = @intCast(g), .start = k });
        k = e;
    }
    std.sort.insertion(First, firsts.items, {}, struct {
        fn lt(_: void, a: First, b: First) bool {
            return a.glyph < b.glyph;
        }
    }.lt);
    const Lig = struct { lig: u16, comps: [2]u16 };
    var sets: std.ArrayList(std.ArrayList(Lig)) = .empty;
    defer {
        for (sets.items) |*s| s.deinit(gpa);
        sets.deinit(gpa);
    }
    var cover: std.ArrayList(u16) = .empty;
    defer cover.deinit(gpa);
    var total: usize = 0;
    for (firsts.items) |f| {
        var set: std.ArrayList(Lig) = .empty;
        var i = f.start;
        while (i < table.len and table[i][0] == table[f.start][0]) : (i += 1) {
            const row = table[i];
            const lg = font.glyph(row[comps + 1]) orelse continue;
            var l: Lig = .{ .lig = @intCast(lg), .comps = .{ 0, 0 } };
            const ok = for (0..comps) |c| {
                const cu = row[1 + c];
                if (cu == 0) break false;
                l.comps[c] = @intCast(font.glyph(cu) orelse break false);
            } else true;
            if (!ok) continue;
            try set.append(gpa, l);
        }
        total += set.items.len;
        // 和 HarfBuzz 一样：第一个字形就算一个连字都没有也进覆盖表（连字集为空）
        if (cover.items.len > 0 and cover.items[cover.items.len - 1] == f.glyph) {
            // 同一个字形重复：并进前一个集
            try sets.items[sets.items.len - 1].appendSlice(gpa, set.items);
            set.deinit(gpa);
            continue;
        }
        try cover.append(gpa, f.glyph);
        try sets.append(gpa, set);
    }
    if (total == 0) return null;
    // 查找头 + LigatureSubst 格式 1：覆盖表、各连字集（偏移从子表开头算）
    var w: Writer = .{};
    defer w.out.deinit(gpa);
    try w.u16s(gpa, &.{ 4, flags, 1, 8 });
    const sub_at = w.out.items.len;
    const n = cover.items.len;
    try w.u16s(gpa, &.{ 1, 0, @intCast(n) });
    const set_offsets_at = w.out.items.len;
    for (0..n) |_| try w.u16s(gpa, &.{0});
    for (sets.items, 0..) |set, si| {
        w.patch(set_offsets_at + si * 2, @intCast(w.out.items.len - sub_at));
        const set_at = w.out.items.len;
        try w.u16s(gpa, &.{@intCast(set.items.len)});
        const lig_offsets_at = w.out.items.len;
        for (set.items) |_| try w.u16s(gpa, &.{0});
        for (set.items, 0..) |l, li| {
            w.patch(lig_offsets_at + li * 2, @intCast(w.out.items.len - set_at));
            try w.u16s(gpa, &.{ l.lig, @intCast(comps + 1) });
            for (0..comps) |c| try w.u16s(gpa, &.{l.comps[c]});
        }
    }
    w.patch(sub_at + 2, @intCast(w.out.items.len - sub_at));
    try w.u16s(gpa, &.{ 1, @intCast(n) });
    for (cover.items) |g| try w.u16s(gpa, &.{g});
    return try w.out.toOwnedSlice(gpa);
}

/// 大端写 u16
const Writer = struct {
    out: std.ArrayList(u8) = .empty,

    fn u16s(w: *Writer, gpa: Allocator, vs: []const u16) Allocator.Error!void {
        for (vs) |v| {
            var b: [2]u8 = undefined;
            std.mem.writeInt(u16, &b, v, .big);
            try w.out.appendSlice(gpa, &b);
        }
    }

    fn patch(w: *Writer, at: usize, v: u16) void {
        std.mem.writeInt(u16, w.out.items[at..][0..2], v, .big);
    }
};

fn fallbackShape(p: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!bool {
    const d = &p.data.arabic;
    if (!d.do_fallback) return false;
    for (d.fallback) |f| if (f) |x| try apply.applySynthesized(font, buf, x.lookup, x.mask);
    return true;
}

// ---- stch ----

/// stch 刚应用完：拆出来的部件记下是固定的还是重复的（分量号单数是重复）
fn recordStch(p: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    if (!p.data.arabic.has_stch) return false;
    for (buf.infos()) |*i| {
        if (!i.multiplied()) continue;
        i.shaper_aux = @intFromEnum(if (i.ligComp() % 2 != 0) Action.stch_repeating else Action.stch_fixed);
        buf.scratch.arabic_has_stch = true;
    }
    return false;
}

fn isStch(i: GlyphInfo) bool {
    return i.shaper_aux == @intFromEnum(Action.stch_fixed) or i.shaper_aux == @intFromEnum(Action.stch_repeating);
}

/// 词里算宽度的字形（同 HarfBuzz 的 HB_ARABIC_GENERAL_CATEGORY_IS_WORD）
fn isWord(gc: unicode.GeneralCategory) bool {
    return switch (gc) {
        .Cn, .Co, .Lm, .Lo, .Mc, .Me, .Mn, .Nd, .Nl, .No, .Sc, .Sk, .Sm, .So => true,
        else => false,
    };
}

/// 定位之后把 stch 的部件按左边的词宽重复铺满（两遍：先量需要加几个字形，扩容后再从后往前铺）
fn applyStch(p: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!void {
    _ = p;
    if (!buf.scratch.arabic_has_stch) return;
    const rtl = buf.direction == .rtl;
    if (!rtl) buf.reverse();
    defer if (!rtl) buf.reverse();
    const sign: i64 = if (font.x_scale < 0) -1 else 1;
    var extra: usize = 0;
    const max_glyphs = 256;
    for ([_]bool{ false, true }) |cut| {
        const count = buf.len;
        const new_len = count + extra;
        var j = new_len;
        var i = count;
        while (i > 0) {
            if (!isStch(buf.info[i - 1])) {
                if (cut) {
                    j -= 1;
                    buf.info[j] = buf.info[i - 1];
                    buf.pos[j] = buf.pos[i - 1];
                }
                i -= 1;
                continue;
            }
            var w_total: i32 = 0;
            var w_fixed: i32 = 0;
            var w_repeating: i32 = 0;
            var n_fixed: i64 = 0;
            var n_repeating: i64 = 0;
            const end = i;
            while (i > 0 and isStch(buf.info[i - 1])) {
                i -= 1;
                const width = font.hAdvance(buf.info[i].codepoint);
                if (buf.info[i].shaper_aux == @intFromEnum(Action.stch_fixed)) {
                    w_fixed +|= width;
                    n_fixed += 1;
                } else {
                    w_repeating +|= width;
                    n_repeating += 1;
                }
            }
            const start = i;
            var context = i;
            while (context > 0 and !isStch(buf.info[context - 1]) and
                (buf.info[context - 1].isDefaultIgnorable() or isWord(buf.info[context - 1].generalCategory())))
            {
                context -= 1;
                w_total +|= buf.pos[context].x_advance;
            }
            i += 1; // 抵消下面的 i -= 1（同 HarfBuzz 的 for 循环）
            var n_copies: i64 = 0;
            var w_remaining_signed: i64 = @as(i64, w_total) - w_fixed;
            var w_repeating_signed: i64 = w_repeating;
            if (sign < 0) {
                w_remaining_signed = -w_remaining_signed;
                w_repeating_signed = -w_repeating_signed;
            }
            var w_remaining: i32 = w_total -| w_fixed;
            if (w_remaining_signed > w_repeating_signed and w_repeating_signed > 0)
                n_copies = @divTrunc(w_remaining_signed, w_repeating_signed) - 1;
            // 多铺一份再挤一点，看能不能更贴合
            var extra_overlap: i32 = 0;
            const shortfall = w_remaining_signed - w_repeating_signed * (n_copies + 1);
            if (shortfall <= 0) w_remaining = clampI32(-shortfall * sign);
            if (shortfall > 0 and n_repeating > 0) {
                n_copies += 1;
                const excess = (n_copies + 1) * w_repeating_signed - w_remaining_signed;
                if (excess > 0) {
                    extra_overlap = clampI32(@divTrunc(excess, n_copies * n_repeating));
                    w_remaining = 0;
                }
            }
            var max_copies: i64 = 0;
            if (n_repeating > 0) {
                const base_glyphs = n_fixed + n_repeating;
                if (base_glyphs < max_glyphs) max_copies = @divTrunc(max_glyphs - base_glyphs, n_repeating);
            }
            n_copies = @min(n_copies, max_copies);
            if (!cut) {
                extra += @intCast(n_copies * n_repeating);
            } else {
                buf.unsafeToBreak(context, end);
                var x_offset: i32 = @divTrunc(w_remaining, 2);
                if (!rtl) x_offset = -x_offset;
                var k = end;
                while (k > start) : (k -= 1) {
                    const width = font.hAdvance(buf.info[k - 1].codepoint);
                    var repeat: i64 = 1;
                    if (buf.info[k - 1].shaper_aux == @intFromEnum(Action.stch_repeating)) repeat += n_copies;
                    buf.pos[k - 1].x_advance = 0;
                    var n: i64 = 0;
                    while (n < repeat) : (n += 1) {
                        if (rtl) {
                            x_offset -|= width;
                            if (n > 0) x_offset +|= extra_overlap;
                        }
                        buf.pos[k - 1].x_offset = x_offset;
                        j -= 1;
                        buf.info[j] = buf.info[k - 1];
                        buf.pos[j] = buf.pos[k - 1];
                        if (!rtl) {
                            x_offset +|= width;
                            if (n > 0) x_offset -|= extra_overlap;
                        }
                    }
                }
            }
            i -= 1;
        }
        if (!cut) {
            if (!try buf.ensure(count + extra)) return;
        } else {
            std.debug.assert(j == 0);
            buf.len = new_len;
        }
    }
}

fn clampI32(v: i64) i32 {
    return @intCast(std.math.clamp(v, std.math.minInt(i32), std.math.maxInt(i32)));
}

// ---- 修饰组合标记（UAX #53）----

const modifier_combining_marks = [_]u32{ 0x0654, 0x0655, 0x0658, 0x06DC, 0x06E3, 0x06E7, 0x06E8, 0x08CA, 0x08CB, 0x08CD, 0x08CE, 0x08CF, 0x08D3, 0x08F3 };

fn isMcm(i: GlyphInfo) bool {
    return std.mem.indexOfScalar(u32, &modifier_combining_marks, i.codepoint) != null;
}

/// 组合类 220 / 230 的修饰组合标记挪到这串标记的最前面；挪过的组合类改成 25 / 26（HarfBuzz 修改过的 ccc22 / ccc26）（比阿拉伯文所有的类都小，回退定位时再折回去），
/// 让归一化里处理 CGJ 的逻辑看到的仍是递增的序列
fn reorderMarks(buf: *Buffer, start_in: usize, end: usize) void {
    var start = start_in;
    const items = buf.info;
    var i = start;
    var cc: u8 = 220;
    while (cc <= 230) : (cc += 10) {
        while (i < end and items[i].modifiedCombiningClass() < cc) i += 1;
        if (i == end) break;
        if (items[i].modifiedCombiningClass() > cc) continue;
        var j = i;
        while (j < end and items[j].modifiedCombiningClass() == cc and isMcm(items[j])) j += 1;
        if (i == j) continue;
        buf.mergeClusters(start, j);
        var temp: [32]GlyphInfo = undefined;
        const n = j - i;
        @memcpy(temp[0..n], items[i..j]);
        std.mem.copyBackwards(GlyphInfo, items[start + n .. j], items[start..i]);
        @memcpy(items[start .. start + n], temp[0..n]);
        const new_start = start + n;
        const new_cc: u8 = if (cc == 220) 25 else 26;
        while (start < new_start) : (start += 1) items[start].setModifiedCombiningClass(new_cc);
        i = j;
    }
}
