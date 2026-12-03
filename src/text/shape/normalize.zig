//! 整形用的归一化（对照 HarfBuzz 的 hb-ot-shape-normalize）：按 Unicode 归一化的思路分解、按组合类重排、再组合，
//! 但分解和组合只在字体有对应字形时才做：
//! - 字体没有某个字符、但有它的分解，就用分解；字体没有某个标记、但有它和前面基字的预组字符，就用预组字符；
//! - 要组合形式时，字体支持的单字符簇不动（省事，也就不保证和 NFC 完全一致）；
//! - 整形器可以换掉分解 / 组合函数（如印度系不让两个元音符号重新组合）和重排之后的调整。
//! 结果是每项的字形号先存在 normalizerGlyph，由整形流程接着换进 codepoint。
const std = @import("std");
const Allocator = std.mem.Allocator;
const unicode = @import("../unicode/root.zig");
const info_mod = @import("info.zig");
const GlyphInfo = info_mod.GlyphInfo;
const Buffer = @import("buffer.zig").Buffer;
const Font = @import("font.zig").Font;
const Plan = @import("plan.zig").Plan;

pub const Mode = enum {
    none,
    decomposed,
    /// 不把两个基字组合在一起
    composed_diacritics,
    /// 同上，但单字符簇也先完全分解再组合
    composed_diacritics_no_short_circuit,
    auto,
};

/// 一串标记最多这么长才重排（重排是 O(n²)）
pub const max_combining_marks = 32;

/// 整形器可以换的部分
pub const Hooks = struct {
    mode: Mode = .auto,
    decompose: *const fn (plan: *const Plan, font: *const Font, ab: u21) ?unicode.Decomposition = defaultDecompose,
    compose: *const fn (plan: *const Plan, font: *const Font, a: u21, b: u21) ?u21 = defaultCompose,
    /// 按组合类重排之后对 [start, end) 再调整（希伯来、阿拉伯用）
    reorder_marks: ?*const fn (buf: *Buffer, start: usize, end: usize) void = null,
};

fn defaultDecompose(_: *const Plan, _: *const Font, ab: u21) ?unicode.Decomposition {
    return unicode.decompose(ab);
}

fn defaultCompose(_: *const Plan, _: *const Font, a: u21, b: u21) ?u21 {
    return unicode.compose(a, b);
}

const Context = struct {
    buf: *Buffer,
    plan: *const Plan,
    font: *const Font,
    hooks: *const Hooks,

    fn glyph(c: Context, cp: u21) ?u32 {
        return c.buf.cachedGlyph(c.font, cp);
    }

    /// 输出一个字符（属性拷当前项、重新算 Unicode 属性），不前进
    fn outputChar(c: Context, cp: u21, g: u32) Allocator.Error!void {
        c.buf.cur(0).setNormalizerGlyph(g);
        try c.buf.outputGlyph(cp);
        c.buf.prev().initUnicodeProps(&c.buf.scratch);
    }

    fn nextChar(c: Context, g: u32) Allocator.Error!void {
        c.buf.cur(0).setNormalizerGlyph(g);
        try c.buf.nextGlyph();
    }

    fn setCurrentGlyph(c: Context) void {
        const i = c.buf.cur(0);
        i.setNormalizerGlyph(c.glyph(@intCast(i.codepoint)) orelse c.buf.not_found);
    }

    /// 递归分解 ab 并输出；返回输出了几个字符（0 是没分解）。shortest：字体有第一个就不再往下分
    fn decompose(c: Context, shortest: bool, ab: u21) Allocator.Error!u32 {
        const d = c.hooks.decompose(c.plan, c.font, ab) orelse return 0;
        const a_glyph = c.glyph(d.a);
        var b_glyph: ?u32 = null;
        if (d.b != 0) b_glyph = c.glyph(d.b) orelse return 0;

        if (a_glyph != null and shortest) return c.outputPair(d, a_glyph.?, b_glyph);
        const ret = try c.decompose(shortest, d.a);
        if (ret != 0) {
            if (b_glyph) |bg| {
                try c.outputChar(d.b, bg);
                return ret + 1;
            }
            return ret;
        }
        if (a_glyph) |ag| return c.outputPair(d, ag, b_glyph);
        return 0;
    }

    fn outputPair(c: Context, d: unicode.Decomposition, a_glyph: u32, b_glyph: ?u32) Allocator.Error!u32 {
        try c.outputChar(d.a, a_glyph);
        const bg = b_glyph orelse return 1;
        try c.outputChar(d.b, bg);
        return 2;
    }

    fn decomposeCurrent(c: Context, shortest: bool) Allocator.Error!void {
        const u: u21 = @intCast(c.buf.cur(0).codepoint);
        const g = c.glyph(u);
        if (g != null and shortest) return c.nextChar(g.?);
        if (try c.decompose(shortest, u) > 0) return c.buf.skipGlyph();
        if (g) |gg| return c.nextChar(gg);

        // 字体没有的空格：用普通空格的字形，定位时按空格类型定宽
        if (c.buf.cur(0).isUnicodeSpace()) {
            const kind = info_mod.SpaceFallback.of(u);
            if (kind != .not_space) {
                if (c.glyph(' ') orelse c.buf.invisible) |space| {
                    c.buf.cur(0).setSpaceFallback(kind);
                    try c.nextChar(space);
                    c.buf.scratch.space_fallback = true;
                    return;
                }
            }
        }
        // U+2011 不断行连字符是唯一一个“另一个字符的不断行版”又不是空格的，单独回退到 U+2010
        if (u == 0x2011) {
            if (c.glyph(0x2010)) |hyphen| return c.nextChar(hyphen);
        }
        try c.nextChar(c.buf.not_found);
    }

    /// 簇里有变体选择符就不做归一化：字体有专门的变体字形就把两个合成一个，没有就各自输出、留给 GSUB
    fn variationSelectorCluster(c: Context, end: usize) Allocator.Error!void {
        const b = c.buf;
        while (b.idx < end - 1 and b.successful) {
            if (info_mod.isVariationSelectorCodepoint(@intCast(b.cur(1).codepoint))) {
                const base: u21 = @intCast(b.cur(0).codepoint);
                const selector: u21 = @intCast(b.cur(1).codepoint);
                if (c.font.variant(base, selector)) |g| {
                    b.cur(0).setNormalizerGlyph(g);
                    try b.replaceGlyphs(2, 1, &.{b.cur(0).codepoint});
                } else {
                    c.setCurrentGlyph();
                    try b.nextGlyph();
                    b.scratch.variation_selector_fallback = true;
                    b.cur(0).setVariationSelector(true);
                    if (b.not_found_variation_selector != null) b.cur(0).clearDefaultIgnorable();
                    c.setCurrentGlyph();
                    try b.nextGlyph();
                }
                // 后面连着的变体选择符原样输出
                while (b.idx < end and info_mod.isVariationSelectorCodepoint(@intCast(b.cur(0).codepoint))) {
                    c.setCurrentGlyph();
                    try b.nextGlyph();
                }
            } else {
                c.setCurrentGlyph();
                try b.nextGlyph();
            }
        }
        if (b.idx < end) {
            c.setCurrentGlyph();
            try b.nextGlyph();
        }
    }

    fn decomposeMultiCharCluster(c: Context, end: usize, short_circuit: bool) Allocator.Error!void {
        for (c.buf.info[c.buf.idx..end]) |i| {
            if (info_mod.isVariationSelectorCodepoint(@intCast(i.codepoint))) return c.variationSelectorCluster(end);
        }
        while (c.buf.idx < end and c.buf.successful) try c.decomposeCurrent(short_circuit);
    }
};

fn greaterClass(a: GlyphInfo, b: GlyphInfo) bool {
    return a.modifiedCombiningClass() > b.modifiedCombiningClass();
}

/// 按计划里整形器的归一化设置归一化
pub fn normalize(buf: *Buffer, plan: *const Plan, font: *const Font) Allocator.Error!void {
    if (buf.len == 0) return;
    const hooks = &plan.shaper.normalize;
    // auto：HarfBuzz 曾经在字体有 GPOS 标记定位时用分解形式，现在一律用组合形式
    const mode: Mode = if (hooks.mode == .auto) .composed_diacritics else hooks.mode;
    const c: Context = .{ .buf = buf, .plan = plan, .font = font, .hooks = hooks };
    const always_short_circuit = mode == .none;
    const might_short_circuit = always_short_circuit or (mode != .decomposed and mode != .composed_diacritics_no_short_circuit);

    // 第一轮：分解
    var all_simple = true;
    buf.clearOutput();
    const count = buf.len;
    while (true) {
        // 从 idx 到 end 是没有标记的简单簇（留一个基字给后面的标记）
        var end = buf.idx + 1;
        while (end < count and !buf.info[end].isUnicodeMark()) end += 1;
        if (end < count) end -= 1;
        if (might_short_circuit) {
            // 字体直接有的字符整段过，遇到没有的停下来逐个处理
            var done: usize = 0;
            for (buf.info[buf.idx..end]) |*i| {
                const g = buf.cachedGlyph(font, @intCast(i.codepoint)) orelse break;
                i.setNormalizerGlyph(g);
                done += 1;
            }
            try buf.nextGlyphs(done);
        }
        while (buf.idx < end and buf.successful) try c.decomposeCurrent(might_short_circuit);
        if (buf.idx == count or !buf.successful) break;
        all_simple = false;
        // 一个基字和它后面的标记
        end = buf.idx + 1;
        while (end < count and buf.info[end].isUnicodeMark()) end += 1;
        try c.decomposeMultiCharCluster(end, always_short_circuit);
        if (buf.idx >= count or !buf.successful) break;
    }
    // 分解可能在简单的输入里引入标记
    if (buf.successful and buf.out_len != count) all_simple = false;
    _ = try buf.sync();

    // 第二轮：连续的标记按组合类稳定排序（就地）
    if (!all_simple) {
        const n = buf.len;
        var i: usize = 0;
        while (i < n) {
            if (buf.info[i].modifiedCombiningClass() == 0) {
                i += 1;
                continue;
            }
            var end = i + 1;
            while (end < n and buf.info[end].modifiedCombiningClass() != 0) end += 1;
            if (end - i <= max_combining_marks) {
                buf.sort(i, end, greaterClass);
                if (hooks.reorder_marks) |f| f(buf, i, end);
            }
            i = end + 1;
        }
    }
    // CGJ 如果没有挡住任何重排（前后顺序本来就对），就让它可以被跳过
    if (buf.scratch.cgj and buf.len > 2) {
        const items = buf.infos();
        for (1..items.len - 1) |i| {
            if (items[i].codepoint != 0x034F) continue;
            const last = items[i - 1].modifiedCombiningClass();
            const next = items[i + 1].modifiedCombiningClass();
            if (next == 0 or last <= next) items[i].unhide();
        }
    }

    // 第三轮：组合（只把标记合进前面的起始字符，不合两个基字；韩文字体也不喜欢预组音节和字母混用）
    if (all_simple or !buf.successful or (mode != .composed_diacritics and mode != .composed_diacritics_no_short_circuit)) return;
    const n = buf.len;
    var starter: usize = 0;
    buf.clearOutput();
    try buf.nextGlyph();
    while (buf.idx < n and buf.successful) {
        const cur = buf.cur(0).*;
        // 起始字符和它之间的字符组合类都要更小，否则被挡住
        if (cur.isUnicodeMark() and (starter == buf.out_len - 1 or buf.prev().modifiedCombiningClass() < cur.modifiedCombiningClass())) {
            const s = buf.outInfo()[starter];
            if (hooks.compose(plan, font, @intCast(s.codepoint), @intCast(cur.codepoint))) |composed| {
                if (buf.cachedGlyph(font, composed)) |g| {
                    try buf.nextGlyph();
                    if (!buf.successful) return;
                    // 合并簇、去掉第二个，改起始字符
                    buf.mergeOutClusters(starter, buf.out_len);
                    buf.out_len -= 1;
                    const si = &buf.outInfo()[starter];
                    si.codepoint = composed;
                    si.setNormalizerGlyph(g);
                    si.initUnicodeProps(&buf.scratch);
                    continue;
                }
            }
        }
        try buf.nextGlyph();
        if (buf.prev().modifiedCombiningClass() == 0) starter = buf.out_len - 1;
    }
    _ = try buf.sync();
}
