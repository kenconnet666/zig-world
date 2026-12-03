//! GSUB 子表：单个、多重、替代、连字、上下文、链式上下文、扩展、反向链式单个替换。
//! 按 OpenType 规范 GSUB 一章，行为对照 HarfBuzz 的 OT/Layout/GSUB/*.hh。
const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("common.zig");
const u16At = c.u16At;
const apply_mod = @import("apply.zig");
const Context = apply_mod.Context;
const GlyphProps = @import("../shape/info.zig").GlyphProps;
const plan_mod = @import("../shape/plan.zig");

/// 在当前位置应用一个 GSUB 子表；成功返回 true（游标已前进）
pub fn apply(ctx: *Context, kind: u16, st: []const u8) Allocator.Error!bool {
    const g = ctx.buf.cur(0).codepoint;
    switch (kind) {
        1 => switch (u16At(st, 0)) {
            1 => {
                _ = c.coverage(c.off16(st, 2), g) orelse return false;
                try ctx.replaceGlyph((g +% u16At(st, 4)) & 0xFFFF);
                return true;
            },
            2 => {
                const index = c.coverage(c.off16(st, 2), g) orelse return false;
                if (index >= u16At(st, 4)) return false;
                try ctx.replaceGlyph(u16At(st, 6 + index * 2));
                return true;
            },
            else => return false,
        },
        2 => {
            if (u16At(st, 0) != 1) return false;
            const index = c.coverage(c.off16(st, 2), g) orelse return false;
            // 序号超出序列个数时按空序列（同 HarfBuzz：越界取到空表）
            const seq = if (index < u16At(st, 4)) c.off16(st, 6 + index * 2) else &.{};
            return applySequence(ctx, seq);
        },
        3 => {
            if (u16At(st, 0) != 1) return false;
            const index = c.coverage(c.off16(st, 2), g) orelse return false;
            if (index >= u16At(st, 4)) return false;
            return applyAlternates(ctx, c.off16(st, 6 + index * 2));
        },
        4 => {
            if (u16At(st, 0) != 1) return false;
            const index = c.coverage(c.off16(st, 2), g) orelse return false;
            if (index >= u16At(st, 4)) return false;
            return applyLigatureSet(ctx, c.off16(st, 6 + index * 2));
        },
        5 => return apply_mod.applyContext(ctx, st, false),
        6 => return apply_mod.applyContext(ctx, st, true),
        7 => {
            const e = apply_mod.unwrapExtension(st);
            if (e.kind == 7) return false;
            return apply(ctx, e.kind, e.data);
        },
        8 => return applyReverseChain(ctx, st),
        else => return false,
    }
}

/// 不动缓冲区地问：第 lookup_index 个 GSUB 查找会不会把 glyphs 整串替换掉（同 HarfBuzz 的
/// hb_ot_layout_lookup_would_substitute：单个 / 多重 / 替代 / 反向只看一个字形、连字要分量完全一致、上下文规则的输入要等长）。
/// 印度系整形器用它判断辅音有没有下方 / 后方形式、有没有 reph
pub fn wouldSubstitute(table: c.LayoutTable, lookup_index: u16, glyphs: []const u32, zero_context: bool) bool {
    if (glyphs.len == 0 or lookup_index >= table.lookupCount()) return false;
    const l = table.lookup(lookup_index);
    // 第一个字形不在任何子表的覆盖范围里就不用看了（HarfBuzz 用摘要做这一步）
    var covered = false;
    for (0..l.subtable_count) |i| {
        if (c.coverage(subtableCoverage(l.kind, l.subtable(i)), glyphs[0]) != null) {
            covered = true;
            break;
        }
    }
    if (!covered) return false;
    for (0..l.subtable_count) |i| if (wouldApply(l.kind, l.subtable(i), glyphs, zero_context)) return true;
    return false;
}

fn subtableCoverage(kind: u16, st: []const u8) []const u8 {
    return switch (kind) {
        5 => apply_mod.contextCoverage(st, false),
        6 => apply_mod.contextCoverage(st, true),
        7 => blk: {
            const e = apply_mod.unwrapExtension(st);
            break :blk if (e.kind == 7) &.{} else subtableCoverage(e.kind, e.data);
        },
        else => c.off16(st, 2),
    };
}

fn wouldApply(kind: u16, st: []const u8, glyphs: []const u32, zero_context: bool) bool {
    const g = glyphs[0];
    switch (kind) {
        1, 2, 3, 8 => return glyphs.len == 1 and c.coverage(c.off16(st, 2), g) != null,
        4 => {
            if (u16At(st, 0) != 1) return false;
            const index = c.coverage(c.off16(st, 2), g) orelse return false;
            if (index >= u16At(st, 4)) return false;
            const set = c.off16(st, 6 + index * 2);
            for (0..u16At(set, 0)) |i| {
                const lig = c.off16(set, 2 + i * 2);
                if (u16At(lig, 2) != glyphs.len) continue;
                for (glyphs[1..], 0..) |x, k| {
                    if (u16At(lig, 4 + k * 2) != x) break;
                } else return true;
            }
            return false;
        },
        5 => return apply_mod.wouldApplyContext(st, false, glyphs, zero_context),
        6 => return apply_mod.wouldApplyContext(st, true, glyphs, zero_context),
        7 => {
            const e = apply_mod.unwrapExtension(st);
            if (e.kind == 7) return false;
            return wouldApply(e.kind, e.data, glyphs, zero_context);
        },
        else => return false,
    }
}

/// 多重替换的一个序列：一个换多个（拆出来的记分量号）；一个是就地替换、零个是删除（规范不许，Uniscribe 允许）
fn applySequence(ctx: *Context, seq: []const u8) Allocator.Error!bool {
    const b = ctx.buf;
    const n: usize = u16At(seq, 0);
    if (n == 1) {
        try ctx.replaceGlyph(u16At(seq, 2));
        return true;
    }
    if (n == 0) {
        b.deleteGlyph();
        return true;
    }
    const klass: u16 = if (b.cur(0).isLigature()) GlyphProps.base_glyph else 0;
    const lig_id = b.cur(0).ligId();
    for (0..n) |i| {
        // 附在连字上的不动它的连字属性
        if (lig_id == 0) b.cur(0).setLigPropsForComponent(@truncate(i));
        try ctx.outputGlyphForComponent(u16At(seq, 2 + i * 2), klass);
    }
    b.skipGlyph();
    return true;
}

/// 替代：特性的值选第几个替代字形；rand 特性的最大值表示随机选
fn applyAlternates(ctx: *Context, set: []const u8) Allocator.Error!bool {
    const n: u32 = u16At(set, 0);
    if (n == 0) return false;
    const lookup_mask = ctx.lookup_mask;
    const shift: u5 = @intCast(@ctz(lookup_mask));
    var alt = (lookup_mask & ctx.buf.cur(0).mask) >> shift;
    if (alt == plan_mod.max_value and ctx.random) {
        ctx.buf.unsafeToBreak(0, ctx.buf.len);
        alt = ctx.randomNumber() % n + 1;
    }
    if (alt > n or alt == 0) return false;
    try ctx.replaceGlyph(u16At(set, 2 + (alt - 1) * 2));
    return true;
}

fn applyLigature(ctx: *Context, lig: []const u8) Allocator.Error!bool {
    const b = ctx.buf;
    if (!b.successful) return false;
    const count: usize = u16At(lig, 2);
    if (count == 0) return false;
    // 一个分量的连字是就地替换，不算连字
    if (count == 1) {
        try ctx.replaceGlyph(u16At(lig, 0));
        return true;
    }
    if (count > apply_mod.max_context_length) return false;
    var match_end: usize = 0;
    var total: u8 = 0;
    if (!ctx.matchInput(count, .{ .data = lig, .at = 4, .len = count - 1 }, .glyph, &match_end, &total)) {
        b.unsafeToConcat(b.idx, match_end);
        return false;
    }
    try ctx.ligateInput(count, match_end, total, u16At(lig, 0));
    return true;
}

/// 连字集：多于一个连字时先看下一个字形，第二个分量对不上的直接跳过（同 HarfBuzz 的 LigatureSet::apply）
fn applyLigatureSet(ctx: *Context, set: []const u8) Allocator.Error!bool {
    const b = ctx.buf;
    const n: usize = u16At(set, 0);
    if (n > 1) fast: {
        // 同 HarfBuzz：上下文迭代器加“总是匹配”；可能跳过的字形会停下来转慢路径
        var it = ctx.iter(true);
        it.match = .always;
        it.reset(b.idx);
        var unsafe_to: usize = 0;
        if (!it.next(&unsafe_to, 0)) break :fast;
        const second = b.info[it.idx].codepoint;
        unsafe_to = it.idx + 1;
        if (it.maySkip(b.info[it.idx]) != .no) break :fast;
        var unsafe_to_concat = false;
        for (0..n) |i| {
            const lig = c.off16(set, 2 + i * 2);
            const comps = u16At(lig, 2);
            if (comps <= 1 or u16At(lig, 4) == second) {
                if (try applyLigature(ctx, lig)) {
                    if (unsafe_to_concat) b.unsafeToConcat(b.idx, unsafe_to);
                    return true;
                }
            } else unsafe_to_concat = true;
        }
        if (unsafe_to_concat) b.unsafeToConcat(b.idx, unsafe_to);
        return false;
    }
    for (0..n) |i| {
        if (try applyLigature(ctx, c.off16(set, 2 + i * 2))) return true;
    }
    return false;
}

/// 反向链式单个替换：从后往前就地替换，看回溯和前瞻的覆盖表；不能被上下文查找嵌套调用
fn applyReverseChain(ctx: *Context, st: []const u8) Allocator.Error!bool {
    if (u16At(st, 0) != 1) return false;
    const b = ctx.buf;
    const index = c.coverage(c.off16(st, 2), b.cur(0).codepoint) orelse return false;
    if (ctx.nesting_level_left != apply_mod.max_nesting_level) return false;
    const bt: usize = u16At(st, 4);
    const la_at = 6 + bt * 2;
    const la: usize = u16At(st, la_at);
    const sub_at = la_at + 2 + la * 2;
    if (index >= u16At(st, sub_at)) return false;
    const cov: apply_mod.Match = .{ .coverage = st };
    var start: usize = 0;
    var end: usize = 0;
    if (ctx.matchBacktrack(.{ .data = st, .at = 6, .len = bt }, cov, &start) and
        ctx.matchLookahead(.{ .data = st, .at = la_at + 2, .len = la }, cov, b.idx + 1, &end))
    {
        b.unsafeToBreakFromOutbuffer(start, end);
        ctx.replaceGlyphInplace(u16At(st, sub_at + 2 + index * 2));
        // 游标由主循环往回移
        return true;
    }
    b.unsafeToConcatFromOutbuffer(start, end);
    return false;
}
