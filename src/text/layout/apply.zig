//! 查找的应用：GSUB / GPOS 共用的部分——跳过迭代器（按查找标志、标记过滤集、默认可忽略字符跳过字形）、
//! 输入 / 回溯 / 前瞻序列的匹配、连字形成、上下文规则里的嵌套查找、上下文和链式上下文子表（三种格式），
//! 以及按计划一个阶段一个阶段地把查找应用到整个缓冲区。
//! 语义对照 HarfBuzz 的 hb-ot-layout-gsubgpos.hh 和 hb-ot-layout.cc（apply_string / apply_forward / apply_backward）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("common.zig");
const u16At = c.u16At;
const Gdef = @import("gdef.zig").Gdef;
const info_mod = @import("../shape/info.zig");
const GlyphInfo = info_mod.GlyphInfo;
const GlyphProps = info_mod.GlyphProps;
const Buffer = @import("../shape/buffer.zig").Buffer;
const Direction = @import("../shape/buffer.zig").Direction;
const Font = @import("../shape/font.zig").Font;
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Table = plan_mod.Table;
const gsub = @import("gsub.zig");
const accel = @import("accel.zig");
const gpos = @import("gpos.zig");

pub const max_nesting_level = 64;
pub const max_context_length = 64;

/// 规则里的一个值和字形怎么比：字形号、类（类定义）、覆盖表（值是相对 base 的偏移）；
/// always 是什么都算对上（同 HarfBuzz 的 match_always，快速路径取下一个字形用：可能跳过的字形也停下）
pub const Match = union(enum) {
    glyph,
    class: []const u8,
    coverage: []const u8,
    always,

    pub fn matches(m: Match, g: u32, value: u16) bool {
        return switch (m) {
            .always => true,
            .glyph => g == value,
            .class => |cd| c.classOf(cd, g) == value,
            .coverage => |base| c.coverage(c.sub(base, value), g) != null,
        };
    }
};

/// 规则里一串 u16 值（字形号、类或覆盖表偏移）
pub const Values = struct {
    data: []const u8 = &.{},
    at: usize = 0,
    len: usize = 0,

    pub fn get(v: Values, i: usize) u16 {
        return u16At(v.data, v.at + i * 2);
    }
};

const MatchResult = enum { match, not_match, skip };
const Skip = enum { no, yes, maybe };

/// 跳过迭代器的匹配规则（同 HarfBuzz 的 matcher_t）
const Matcher = struct {
    lookup_props: u32,
    mask: u32,
    ignore_zwnj: bool,
    ignore_zwj: bool,
    ignore_hidden: bool,
    per_syllable: bool,
    syllable: u8 = 0,
};

/// 在缓冲区里向前（输入）或向后（输出区）找下一个不被跳过的字形
pub const Iter = struct {
    ctx: *Context,
    m: Matcher,
    match: ?Match = null,
    idx: usize = 0,
    end: usize = 0,

    pub fn reset(it: *Iter, start: usize) void {
        it.idx = start;
        it.end = it.ctx.buf.len;
        it.m.syllable = it.ctx.buf.cur(0).syllable;
    }

    pub fn resetBack(it: *Iter, start: usize) void {
        it.idx = start;
        it.m.syllable = it.ctx.buf.cur(0).syllable;
    }

    /// 只改位置（GPOS 用：不关心音节、长度不变）
    pub fn resetFast(it: *Iter, start: usize) void {
        it.idx = start;
    }

    pub fn setLookupProps(it: *Iter, props: u32) void {
        it.m.lookup_props = props;
    }

    pub fn maySkip(it: *const Iter, i: GlyphInfo) Skip {
        if (!it.ctx.checkGlyphProperty(i, it.m.lookup_props)) return .yes;
        if (i.isDefaultIgnorable() and (it.m.ignore_zwnj or !i.isZwnj()) and
            (it.m.ignore_zwj or !i.isZwj()) and (it.m.ignore_hidden or !i.isHidden())) return .maybe;
        return .no;
    }

    pub fn matchInfo(it: *const Iter, i: GlyphInfo, value: u16) MatchResult {
        // 不跨音节
        if (it.m.per_syllable and it.m.syllable != 0 and it.m.syllable != i.syllable) return .not_match;
        const skip = it.maySkip(i);
        if (skip == .yes) return .skip;
        const may: enum { no, yes, maybe } = if (i.mask & it.m.mask == 0)
            .no
        else if (it.match) |mt| (if (mt.matches(i.codepoint, value)) .yes else .no) else .maybe;
        if (may == .yes or (may == .maybe and skip == .no)) return .match;
        if (skip == .no) return .not_match;
        return .skip;
    }

    /// 跳过很多字形也要记工作量（每 32 个记一步）
    fn chargeSkipped(it: *Iter, n: usize) void {
        if (n >= 32) _ = it.ctx.buf.charge(n / 32);
    }

    pub fn next(it: *Iter, unsafe_to: ?*usize, value: u16) bool {
        const start = it.idx;
        while (it.idx + 1 < it.end) {
            it.idx += 1;
            switch (it.matchInfo(it.ctx.buf.info[it.idx], value)) {
                .match => {
                    it.chargeSkipped(it.idx - start - 1);
                    return true;
                },
                .not_match => {
                    it.chargeSkipped(it.idx - start - 1);
                    if (unsafe_to) |u| u.* = it.idx + 1;
                    return false;
                },
                .skip => {},
            }
        }
        it.chargeSkipped(it.idx - start);
        if (unsafe_to) |u| u.* = it.end;
        return false;
    }

    pub fn prev(it: *Iter, unsafe_from: ?*usize, value: u16) bool {
        const start = it.idx;
        const out = it.ctx.buf.outInfo();
        while (it.idx > 0) {
            it.idx -= 1;
            switch (it.matchInfo(out[it.idx], value)) {
                .match => {
                    it.chargeSkipped(start - it.idx - 1);
                    return true;
                },
                .not_match => {
                    it.chargeSkipped(start - it.idx - 1);
                    if (unsafe_from) |u| u.* = @max(1, it.idx) - 1;
                    return false;
                },
                .skip => {},
            }
        }
        it.chargeSkipped(start - it.idx);
        if (unsafe_from) |u| u.* = 0;
        return false;
    }
};

pub const Context = struct {
    table: Table,
    font: *const Font,
    buf: *Buffer,
    layout: c.LayoutTable,
    gdef: *const Gdef,
    direction: Direction,
    lookup_mask: u32 = 1,
    lookup_props: u32 = 0,
    lookup_index: u16 = 0xFFFF,
    auto_zwnj: bool = true,
    auto_zwj: bool = true,
    random: bool = false,
    per_syllable: bool = false,
    random_state: u32 = 1,
    nesting_level_left: u32 = max_nesting_level,
    /// MarkBasePos / MarkLigPos 往回找基字的缓存
    last_base: i32 = -1,
    last_base_until: usize = 0,
    match_positions: [max_context_length]u32 = undefined,
    /// 缓冲区里字形的摘要（只增不减：替换出的新字形加进来），和查找的摘要没有交集就整个跳过这个查找
    digest: accel.Digest = .full,
    /// 带缓存的覆盖表查询（缓存在缓冲区里，按字体失效；值是覆盖序号 + 1，0 是不在）
    pub fn coverageOf(ctx: *Context, cov: []const u8, g: u32) ?u32 {
        const v = ctx.cached(cov, g, 0) orelse blk: {
            const r: u32 = if (c.coverage(cov, g)) |i| i + 1 else 0;
            ctx.store(cov, g, 0, r);
            break :blk r;
        };
        return if (v == 0) null else v - 1;
    }

    /// 带缓存的类定义查询
    pub fn classOf(ctx: *Context, cd: []const u8, g: u32) u16 {
        if (ctx.cached(cd, g, 1)) |v| return @intCast(v);
        const k = c.classOf(cd, g);
        ctx.store(cd, g, 1, k);
        return k;
    }

    fn slotOf(cache: []const @import("../shape/buffer.zig").Caches.LookupEntry, table: []const u8, g: u32, kind: u1) usize {
        const key = @intFromPtr(table.ptr) ^ kind;
        return (g ^ @as(u32, @truncate(key >> 3))) % cache.len;
    }

    fn cached(ctx: *const Context, table: []const u8, g: u32, kind: u1) ?u32 {
        const cache = &ctx.buf.caches.lookup;
        const e = cache[slotOf(cache, table, g, kind)];
        if (e.table == (@intFromPtr(table.ptr) ^ kind) and e.glyph == g) return e.value;
        return null;
    }

    fn store(ctx: *Context, table: []const u8, g: u32, kind: u1, v: u32) void {
        const cache = &ctx.buf.caches.lookup;
        cache[slotOf(cache, table, g, kind)] = .{ .table = @intFromPtr(table.ptr) ^ kind, .glyph = g, .value = v };
    }

    pub fn setLookupMask(ctx: *Context, mask: u32) void {
        ctx.lookup_mask = mask;
        ctx.last_base = -1;
        ctx.last_base_until = 0;
    }

    /// minstd_rand
    pub fn randomNumber(ctx: *Context) u32 {
        // 同 HarfBuzz：u32 乘法回绕后取模
        ctx.random_state = (ctx.random_state *% 48271) % 2147483647;
        return ctx.random_state;
    }

    /// 字形按查找标志要不要跳过（同 HarfBuzz 的 check_glyph_property）
    pub fn checkGlyphProperty(ctx: *const Context, i: GlyphInfo, match_props: u32) bool {
        const props = i.glyph_props;
        const flags: u16 = @truncate(match_props);
        if (props & flags & c.LookupFlag.ignore_flags != 0) return false;
        if (props & GlyphProps.mark != 0) {
            if (flags & c.LookupFlag.use_mark_filtering_set != 0)
                return ctx.gdef.isMarkGlyph(i.codepoint, @intCast(match_props >> 16));
            if (flags & c.LookupFlag.mark_attachment_type != 0)
                return (flags & c.LookupFlag.mark_attachment_type) == (props & c.LookupFlag.mark_attachment_type);
        }
        return true;
    }

    /// 匹配输入（不跳过 ZWJ 等要看 auto_zwj）或上下文（ZWJ 总跳过、不看掩码）用的迭代器
    pub fn iter(ctx: *Context, context_match: bool) Iter {
        return .{ .ctx = ctx, .end = ctx.buf.len, .m = .{
            .lookup_props = ctx.lookup_props,
            .mask = if (context_match) 0xFFFF_FFFF else ctx.lookup_mask,
            .ignore_zwnj = ctx.table == .gpos or (context_match and ctx.auto_zwnj),
            .ignore_zwj = context_match or ctx.auto_zwj,
            .ignore_hidden = ctx.table == .gpos,
            .per_syllable = ctx.table == .gsub and ctx.per_syllable,
        } };
    }

    /// 在当前位置应用一个查找（所有子表依次试，有一个成功就停）
    pub fn applyLookup(ctx: *Context, l: c.Lookup) Allocator.Error!bool {
        for (0..l.subtable_count) |i| {
            if (try ctx.applySubtable(l.kind, l.subtable(i))) return true;
            if (!ctx.buf.successful) return false;
        }
        return false;
    }

    pub fn applySubtable(ctx: *Context, kind: u16, st: []const u8) Allocator.Error!bool {
        return switch (ctx.table) {
            .gsub => gsub.apply(ctx, kind, st),
            .gpos => gpos.apply(ctx, kind, st),
        };
    }

    /// 上下文规则里的嵌套查找
    pub fn recurse(ctx: *Context, index: u16) Allocator.Error!bool {
        if (ctx.nesting_level_left == 0 or !ctx.buf.charge(1)) {
            ctx.buf.successful = false;
            return false;
        }
        if (index >= ctx.layout.lookupCount()) return false;
        ctx.nesting_level_left -= 1;
        defer ctx.nesting_level_left += 1;
        // 嵌套的上下文查找会覆盖 match_positions，外层规则应用完这个记录后还要接着用：保存、恢复（同 HarfBuzz）
        const saved_positions = ctx.match_positions;
        const saved_props = ctx.lookup_props;
        const saved_index = ctx.lookup_index;
        defer {
            ctx.match_positions = saved_positions;
            ctx.lookup_props = saved_props;
            ctx.lookup_index = saved_index;
            ctx.last_base = -1;
            ctx.last_base_until = 0;
        }
        const l = ctx.layout.lookup(index);
        ctx.lookup_index = index;
        ctx.lookup_props = l.props();
        // 换了查找标志，往回找基字的缓存不再有效
        ctx.last_base = -1;
        ctx.last_base_until = 0;
        return ctx.applyLookup(l);
    }

    /// 替换后设字形属性：有 GDEF 用 GDEF 的类别，否则用猜的类别；保留替换 / 连字 / 拆分标志
    fn setGlyphClass(ctx: *Context, glyph: u32, class_guess: u16, ligature: bool, component: bool) void {
        const cur = ctx.buf.cur(0);
        ctx.digest.add(glyph);
        var props = cur.glyph_props | GlyphProps.substituted;
        if (ligature) {
            props |= GlyphProps.ligated;
            // Uniscribe 只在乎最后一次是连字还是拆分：连字时清掉拆分标志
            props &= ~GlyphProps.multiplied;
        }
        if (component) props |= GlyphProps.multiplied;
        if (ctx.gdef.hasGlyphClasses()) {
            props = (props & GlyphProps.preserve) | ctx.gdef.glyphProps(glyph);
        } else if (class_guess != 0) {
            props = (props & GlyphProps.preserve) | class_guess;
        }
        cur.glyph_props = props;
    }

    pub fn replaceGlyph(ctx: *Context, g: u32) Allocator.Error!void {
        ctx.setGlyphClass(g, 0, false, false);
        try ctx.buf.replaceGlyph(g);
    }

    pub fn replaceGlyphInplace(ctx: *Context, g: u32) void {
        ctx.setGlyphClass(g, 0, false, false);
        ctx.buf.cur(0).codepoint = g;
    }

    pub fn replaceGlyphWithLigature(ctx: *Context, g: u32, class_guess: u16) Allocator.Error!void {
        ctx.setGlyphClass(g, class_guess, true, false);
        try ctx.buf.replaceGlyph(g);
    }

    pub fn outputGlyphForComponent(ctx: *Context, g: u32, class_guess: u16) Allocator.Error!void {
        ctx.setGlyphClass(g, class_guess, false, true);
        try ctx.buf.outputGlyph(g);
    }

    // ---- 序列匹配 ----

    /// 从当前字形起匹配 count 个输入（第一个是当前字形，values 是后面的）；
    /// 记下各输入的位置，end 是匹配结束处（失败时是不能拼接的范围的尽头），total 是连字的分量总数
    pub fn matchInput(ctx: *Context, count: usize, values: Values, match: Match, end: *usize, total: ?*u8) bool {
        if (count > max_context_length) return false;
        const b = ctx.buf;
        var it = ctx.iter(false);
        it.match = match;
        it.reset(b.idx);
        const first = b.cur(0).*;
        const first_lig_id = first.ligId();
        const first_lig_comp = first.ligComp();
        var total_comps: u32 = 0;
        var ligbase: enum { not_checked, may_not_skip, may_skip } = .not_checked;
        for (1..count) |i| {
            var unsafe_to: usize = 0;
            if (!it.next(&unsafe_to, values.get(i - 1))) {
                end.* = unsafe_to;
                return false;
            }
            ctx.match_positions[i] = @intCast(it.idx);
            const this = b.info[it.idx];
            const this_lig_id = this.ligId();
            const this_lig_comp = this.ligComp();
            if (first_lig_id != 0 and first_lig_comp != 0) {
                // 第一个附在前面某个连字的分量上：后面的都要附在同一个分量上，除非那个连字本身可以跳过
                if (first_lig_id != this_lig_id or first_lig_comp != this_lig_comp) {
                    if (ligbase == .not_checked) {
                        const out = b.outInfo();
                        var j = b.out_len;
                        var found = false;
                        while (j > 0 and out[j - 1].ligId() == first_lig_id) {
                            j -= 1;
                            if (out[j].ligComp() == 0) {
                                found = true;
                                break;
                            }
                        }
                        _ = b.charge(b.out_len - j);
                        ligbase = if (found and it.maySkip(out[j]) == .yes) .may_skip else .may_not_skip;
                    }
                    if (ligbase == .may_not_skip) return false;
                }
            } else {
                // 第一个没附在连字分量上：后面的也不能附在别的连字的分量上
                if (this_lig_id != 0 and this_lig_comp != 0 and this_lig_id != first_lig_id) return false;
            }
            total_comps += this.ligNumCompsInLigation();
        }
        end.* = it.idx + 1;
        if (total) |t| t.* = @truncate(total_comps + first.ligNumComps());
        ctx.match_positions[0] = @intCast(b.idx);
        return true;
    }

    /// 回溯（在输出区里往前）；start 是匹配到的最前位置，失败时是不能拼接的范围的起点
    pub fn matchBacktrack(ctx: *Context, values: Values, match: Match, start: *usize) bool {
        if (values.len == 0) {
            start.* = ctx.buf.backtrackLen();
            return true;
        }
        var it = ctx.iter(true);
        it.match = match;
        it.resetBack(ctx.buf.backtrackLen());
        for (0..values.len) |i| {
            var unsafe_from: usize = 0;
            if (!it.prev(&unsafe_from, values.get(i))) {
                start.* = unsafe_from;
                return false;
            }
        }
        start.* = it.idx;
        return true;
    }

    /// 前瞻（从 start 往后）；end 是匹配结束处，失败时是不能拼接的范围的尽头
    pub fn matchLookahead(ctx: *Context, values: Values, match: Match, start: usize, end: *usize) bool {
        if (values.len == 0) {
            end.* = start;
            return true;
        }
        var it = ctx.iter(true);
        it.match = match;
        it.reset(start - 1);
        for (0..values.len) |i| {
            var unsafe_to: usize = 0;
            if (!it.next(&unsafe_to, values.get(i))) {
                end.* = unsafe_to;
                return false;
            }
        }
        end.* = it.idx + 1;
        return true;
    }

    /// 把匹配到的 count 个字形（位置在 match_positions）连成一个连字（同 HarfBuzz 的 ligate_input）
    pub fn ligateInput(ctx: *Context, count: usize, match_end: usize, total_comps: u8, lig_glyph: u32) Allocator.Error!void {
        const b = ctx.buf;
        // 基字加标记连起来当基字（后面的标记还能附着）；全是标记的是标记连字（保留原来的连字编号）
        var is_base_ligature = b.info[ctx.match_positions[0]].isBaseGlyph();
        var is_mark_ligature = b.info[ctx.match_positions[0]].isMark();
        for (1..count) |i| {
            if (!b.info[ctx.match_positions[i]].isMark()) {
                is_base_ligature = false;
                is_mark_ligature = false;
            }
        }
        b.mergeClusters(b.idx, match_end);
        const is_ligature = !is_base_ligature and !is_mark_ligature;
        const class: u16 = if (is_ligature) GlyphProps.ligature else 0;
        const lig_id: u8 = if (is_ligature) b.allocateLigId() else 0;
        const first = b.cur(0);
        var last_lig_id = first.ligId();
        var last_num_comps = first.ligNumComps();
        var comps_so_far = last_num_comps;
        if (is_ligature) {
            first.setLigPropsForLigature(lig_id, total_comps);
            if (first.generalCategory() == .Mn) first.setGeneralCategory(.Lo);
        }
        try ctx.replaceGlyphWithLigature(lig_glyph, class);
        for (1..count) |i| {
            // 中间的标记改附到新连字的对应分量上
            while (b.idx < ctx.match_positions[i] and b.successful) {
                if (is_ligature) {
                    const cur = b.cur(0);
                    var this_comp = cur.ligComp();
                    if (this_comp == 0) this_comp = last_num_comps;
                    const new_comp = comps_so_far -| last_num_comps + @min(this_comp, last_num_comps);
                    cur.setLigPropsForMark(lig_id, new_comp);
                }
                try b.nextGlyph();
            }
            const cur = b.cur(0);
            last_lig_id = cur.ligId();
            last_num_comps = cur.ligNumCompsInLigation();
            comps_so_far +%= last_num_comps;
            // 跳过组成连字的这个字形
            b.idx += 1;
        }
        if (!is_mark_ligature and last_lig_id != 0) {
            // 连字后面跟着的、原来附在被连进来的连字上的标记，也改到新的分量号
            var walked: usize = 0;
            var i = b.idx;
            while (i < b.len) : (i += 1) {
                const x = &b.info[i];
                if (last_lig_id != x.ligId()) break;
                walked += 1;
                const this_comp = x.ligComp();
                if (this_comp == 0) break;
                const new_comp = comps_so_far -| last_num_comps + @min(this_comp, last_num_comps);
                x.setLigPropsForMark(lig_id, new_comp);
            }
            _ = b.charge(walked);
        }
    }

    /// 上下文规则匹配后，在匹配到的各位置上应用嵌套查找（同 HarfBuzz 的 apply_lookup）；
    /// records 是 (序列下标, 查找序号) 对，count 是输入个数（含第一个）
    pub fn applyNested(ctx: *Context, input_count: usize, match_end: usize, records: Values) Allocator.Error!void {
        const b = ctx.buf;
        var count = input_count;
        // 位置换成相对输出区开头
        const backtrack_len = b.backtrackLen();
        const delta0: isize = @as(isize, @intCast(backtrack_len)) - @as(isize, @intCast(b.idx));
        for (0..count) |j| ctx.match_positions[j] = @intCast(@as(isize, ctx.match_positions[j]) + delta0);
        var end: isize = @as(isize, @intCast(backtrack_len)) + @as(isize, @intCast(match_end)) - @as(isize, @intCast(b.idx));

        for (0..records.len / 2) |r| {
            if (!b.successful) break;
            const idx: usize = records.get(r * 2);
            const lookup_index = records.get(r * 2 + 1);
            if (idx >= count) {
                _ = b.charge(1);
                continue;
            }
            const orig_len = b.backtrackLen() + b.lookaheadLen();
            // 前面的嵌套查找删掉了很多字形时会出现
            if (ctx.match_positions[idx] >= orig_len) {
                _ = b.charge(1);
                continue;
            }
            if (!try b.moveTo(ctx.match_positions[idx])) break;
            if (b.max_ops <= 0) break;
            if (!try ctx.recurse(lookup_index)) continue;

            const new_len = b.backtrackLen() + b.lookaheadLen();
            var delta: isize = @as(isize, @intCast(new_len)) - @as(isize, @intCast(orig_len));
            if (delta == 0) continue;
            // 嵌套查找改了长度：假定变多的字形紧跟在当前位置后面、变少的是当前位置后面的匹配位置被删了（同 HarfBuzz）
            end += delta;
            const pos_idx: isize = ctx.match_positions[idx];
            if (end < pos_idx) {
                // 删得太多：不把 end 退到当前位置之前
                delta += pos_idx - end;
                end = pos_idx;
            }
            var next: isize = @intCast(idx + 1);
            if (delta > 0) {
                if (@as(usize, @intCast(delta)) + count > max_context_length) break;
            } else {
                delta = @max(delta, next - @as(isize, @intCast(count)));
                next -= delta;
            }
            // 平移
            const from: usize = @intCast(next);
            const to: usize = @intCast(next + delta);
            if (to > from) {
                std.mem.copyBackwards(u32, ctx.match_positions[to .. to + (count - from)], ctx.match_positions[from..count]);
            } else if (to < from) {
                std.mem.copyForwards(u32, ctx.match_positions[to .. to + (count - from)], ctx.match_positions[from..count]);
            }
            next += delta;
            count = @intCast(@as(isize, @intCast(count)) + delta);
            // 填新的
            var j: usize = idx + 1;
            while (j < @as(usize, @intCast(next))) : (j += 1) ctx.match_positions[j] = ctx.match_positions[j - 1] + 1;
            // 修正后面的
            var k: usize = @intCast(next);
            while (k < count) : (k += 1) ctx.match_positions[k] = @intCast(@as(isize, ctx.match_positions[k]) + delta);
        }
        _ = try b.moveTo(@intCast(end));
    }
};

// ---- 上下文 / 链式上下文 ----

const Rule = struct {
    backtrack: Values = .{},
    /// 输入个数（含第一个）
    input_count: usize = 0,
    input: Values = .{},
    lookahead: Values = .{},
    records: Values = .{},
};

fn parseRule(d: []const u8, chained: bool) Rule {
    if (!chained) {
        const n: usize = u16At(d, 0);
        const lookups: usize = u16At(d, 2);
        const input_len = n -| 1;
        return .{
            .input_count = n,
            .input = .{ .data = d, .at = 4, .len = input_len },
            .records = .{ .data = d, .at = 4 + input_len * 2, .len = lookups * 2 },
        };
    }
    const bt: usize = u16At(d, 0);
    var at: usize = 2 + bt * 2;
    const n: usize = u16At(d, at);
    const input_len = n -| 1;
    const input_at = at + 2;
    at = input_at + input_len * 2;
    const la: usize = u16At(d, at);
    const la_at = at + 2;
    at = la_at + la * 2;
    const lookups: usize = u16At(d, at);
    return .{
        .backtrack = .{ .data = d, .at = 2, .len = bt },
        .input_count = n,
        .input = .{ .data = d, .at = input_at, .len = input_len },
        .lookahead = .{ .data = d, .at = la_at, .len = la },
        .records = .{ .data = d, .at = at + 2, .len = lookups * 2 },
    };
}

/// 三个序列各自的比较方式
const Matches = struct { backtrack: Match, input: Match, lookahead: Match };

fn applyRule(ctx: *Context, r: Rule, chained: bool, m: Matches) Allocator.Error!bool {
    const b = ctx.buf;
    if (r.input_count > max_context_length or !b.successful) return false;
    if (!chained) {
        var match_end: usize = 0;
        if (ctx.matchInput(r.input_count, r.input, m.input, &match_end, null)) {
            b.unsafeToBreak(b.idx, match_end);
            try ctx.applyNested(r.input_count, match_end, r.records);
            return true;
        }
        b.unsafeToConcat(b.idx, match_end);
        return false;
    }
    var start_index = b.out_len;
    var end_index = b.idx;
    var match_end: usize = 0;
    const input_ok = ctx.matchInput(r.input_count, r.input, m.input, &match_end, null);
    if (input_ok) end_index = match_end;
    if (!(input_ok and ctx.matchLookahead(r.lookahead, m.lookahead, match_end, &end_index))) {
        b.unsafeToConcat(b.idx, end_index);
        return false;
    }
    if (!ctx.matchBacktrack(r.backtrack, m.backtrack, &start_index)) {
        b.unsafeToConcatFromOutbuffer(start_index, end_index);
        return false;
    }
    b.unsafeToBreakFromOutbuffer(start_index, end_index);
    try ctx.applyNested(r.input_count, match_end, r.records);
    return true;
}

/// 一个规则集：规则多于 4 条时先用后面两个字形预筛（同 HarfBuzz 的 RuleSet::apply / ChainRuleSet::apply 的快速路径）
fn applyRuleSet(ctx: *Context, set: []const u8, chained: bool, m: Matches) Allocator.Error!bool {
    const b = ctx.buf;
    const n: usize = u16At(set, 0);
    if (n <= 4) return applyRulesSlow(ctx, set, n, chained, m);

    // 同 HarfBuzz：用上下文迭代器（不跳过默认可忽略字符之外的东西，harfbuzz#4813）加“总是匹配”
    var it = ctx.iter(true);
    it.match = .always;
    it.reset(b.idx);
    var unsafe_to1: usize = 0;
    if (!it.next(&unsafe_to1, 0)) {
        // 后面没有字形：只有不需要更多输入、也没有前瞻的规则能匹配
        var unsafe_to_concat = false;
        var ret = false;
        for (0..n) |i| {
            const r = parseRule(c.off16(set, 2 + i * 2), chained);
            if (r.input_count <= 1 and r.lookahead.len == 0) {
                if (try applyRule(ctx, r, chained, m)) {
                    ret = true;
                    break;
                }
            } else unsafe_to_concat = true;
        }
        if (unsafe_to_concat) b.unsafeToConcat(b.idx, unsafe_to1);
        return ret;
    }
    if (it.maySkip(b.info[it.idx]) != .no) return applyRulesSlow(ctx, set, n, chained, m);
    const first = b.info[it.idx];
    unsafe_to1 = it.idx + 1;
    var second: ?GlyphInfo = null;
    var unsafe_to2: usize = 0;
    if (it.next(null, 0)) {
        if (it.maySkip(b.info[it.idx]) != .no) return applyRulesSlow(ctx, set, n, chained, m);
        second = b.info[it.idx];
        unsafe_to2 = it.idx + 1;
    }
    // 后面两个字形在输入 / 前瞻序列里要比的值（字形号或类）先算好，不在每条规则里重查类定义
    const first_in = keyOf(m.input, first.codepoint);
    const first_la = keyOf(m.lookahead, first.codepoint);
    const second_in = if (second) |s| keyOf(m.input, s.codepoint) else 0;
    const second_la = if (second) |s| keyOf(m.lookahead, s.codepoint) else 0;
    var unsafe_to: ?usize = null;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const r = parseRule(c.off16(set, 2 + i * 2), chained);
        const len_p1 = r.input_count;
        const first_ok = if (len_p1 > 1)
            r.input.get(0) == first_in
        else
            r.lookahead.len == 0 or r.lookahead.get(0) == first_la;
        if (first_ok) {
            const lp1 = @max(len_p1, 1);
            const second_ok = if (second != null)
                (if (lp1 > 2) r.input.get(1) == second_in else r.lookahead.len <= 2 - lp1 or r.lookahead.get(2 - lp1) == second_la)
            else
                true;
            if (second_ok) {
                if (try applyRule(ctx, r, chained, m)) {
                    if (unsafe_to) |u| b.unsafeToConcat(b.idx, u);
                    return true;
                }
            } else unsafe_to = unsafe_to2;
        } else {
            if (unsafe_to == null) unsafe_to = unsafe_to1;
            if (len_p1 > 1) {
                // 规则按第一个输入排好序：跳到第一个输入不同的规则
                const first_input = r.input.get(0);
                while (i + 1 < n) : (i += 1) {
                    const r2 = parseRule(c.off16(set, 2 + (i + 1) * 2), chained);
                    if (r2.input_count <= 1 or r2.input.get(0) != first_input) break;
                }
            }
        }
    }
    if (unsafe_to) |u| b.unsafeToConcat(b.idx, u);
    return false;
}

/// 规则集（格式 1 / 2）里字形和规则值比的是什么：字形号，或它在类定义里的类（只有这两种；格式 3 不走规则集）
fn keyOf(m: Match, g: u32) u32 {
    return switch (m) {
        .class => |cd| c.classOf(cd, g),
        .glyph => g,
        else => unreachable,
    };
}

fn applyRulesSlow(ctx: *Context, set: []const u8, n: usize, chained: bool, m: Matches) Allocator.Error!bool {
    for (0..n) |i| {
        if (try applyRule(ctx, parseRule(c.off16(set, 2 + i * 2), chained), chained, m)) return true;
    }
    return false;
}

/// 上下文（GSUB 5 / GPOS 7）和链式上下文（GSUB 6 / GPOS 8）子表
pub fn applyContext(ctx: *Context, st: []const u8, chained: bool) Allocator.Error!bool {
    const b = ctx.buf;
    const g = b.cur(0).codepoint;
    switch (u16At(st, 0)) {
        1 => {
            const index = c.coverage(c.off16(st, 2), g) orelse return false;
            if (index >= u16At(st, 4)) return false;
            return applyRuleSet(ctx, c.off16(st, 6 + index * 2), chained, .{ .backtrack = .glyph, .input = .glyph, .lookahead = .glyph });
        },
        2 => {
            _ = c.coverage(c.off16(st, 2), g) orelse return false;
            if (!chained) {
                const cd = c.off16(st, 4);
                const klass = c.classOf(cd, g);
                if (klass >= u16At(st, 6)) return false;
                return applyRuleSet(ctx, c.off16(st, 8 + @as(usize, klass) * 2), false, .{ .backtrack = .glyph, .input = .{ .class = cd }, .lookahead = .glyph });
            }
            const bt = c.off16(st, 4);
            const in = c.off16(st, 6);
            const la = c.off16(st, 8);
            const klass = c.classOf(in, g);
            if (klass >= u16At(st, 10)) return false;
            return applyRuleSet(ctx, c.off16(st, 12 + @as(usize, klass) * 2), true, .{ .backtrack = .{ .class = bt }, .input = .{ .class = in }, .lookahead = .{ .class = la } });
        },
        3 => {
            const cov: Match = .{ .coverage = st };
            if (!chained) {
                const n: usize = u16At(st, 2);
                const lookups: usize = u16At(st, 4);
                if (n == 0) return false;
                _ = c.coverage(c.off16(st, 6), g) orelse return false;
                const r: Rule = .{
                    .input_count = n,
                    .input = .{ .data = st, .at = 8, .len = n - 1 },
                    .records = .{ .data = st, .at = 6 + n * 2, .len = lookups * 2 },
                };
                return applyRule(ctx, r, false, .{ .backtrack = cov, .input = cov, .lookahead = cov });
            }
            const bt: usize = u16At(st, 2);
            var at: usize = 4 + bt * 2;
            const n: usize = u16At(st, at);
            if (n == 0) return false;
            const input_at = at + 2;
            _ = c.coverage(c.off16(st, input_at), g) orelse return false;
            at = input_at + n * 2;
            const la: usize = u16At(st, at);
            const la_at = at + 2;
            at = la_at + la * 2;
            const lookups: usize = u16At(st, at);
            const r: Rule = .{
                .backtrack = .{ .data = st, .at = 4, .len = bt },
                .input_count = n,
                .input = .{ .data = st, .at = input_at + 2, .len = n - 1 },
                .lookahead = .{ .data = st, .at = la_at, .len = la },
                .records = .{ .data = st, .at = at + 2, .len = lookups * 2 },
            };
            return applyRule(ctx, r, true, .{ .backtrack = cov, .input = cov, .lookahead = cov });
        },
        else => return false,
    }
}

// ---- would apply：不动缓冲区地问“这串字形会不会被整个匹配”（同 HarfBuzz 的 hb_would_apply_context_t）----

/// 上下文 / 链式上下文子表：规则的输入长度等于 glyphs 的长度且逐个对上；zero_context 时不许有回溯和前瞻。
/// 同 HarfBuzz：格式 2、3 不看第一个字形的覆盖表（调用方先按整个查找的覆盖范围筛过）
pub fn wouldApplyContext(st: []const u8, chained: bool, glyphs: []const u32, zero_context: bool) bool {
    const g = glyphs[0];
    switch (u16At(st, 0)) {
        1 => {
            const index = c.coverage(c.off16(st, 2), g) orelse return false;
            if (index >= u16At(st, 4)) return false;
            return wouldApplyRuleSet(c.off16(st, 6 + index * 2), chained, .glyph, glyphs, zero_context);
        },
        2 => {
            const cd = c.off16(st, if (chained) 6 else 4);
            const count_at: usize = if (chained) 10 else 6;
            const klass = c.classOf(cd, g);
            if (klass >= u16At(st, count_at)) return false;
            return wouldApplyRuleSet(c.off16(st, count_at + 2 + @as(usize, klass) * 2), chained, .{ .class = cd }, glyphs, zero_context);
        },
        3 => {
            const cov: Match = .{ .coverage = st };
            if (!chained) {
                const n: usize = u16At(st, 2);
                return wouldMatchInput(n, .{ .data = st, .at = 8, .len = n -| 1 }, cov, glyphs);
            }
            const bt: usize = u16At(st, 2);
            const at: usize = 4 + bt * 2;
            const n: usize = u16At(st, at);
            const la: usize = u16At(st, at + 2 + n * 2);
            if (zero_context and (bt != 0 or la != 0)) return false;
            return wouldMatchInput(n, .{ .data = st, .at = at + 4, .len = n -| 1 }, cov, glyphs);
        },
        else => return false,
    }
}

fn wouldApplyRuleSet(set: []const u8, chained: bool, input: Match, glyphs: []const u32, zero_context: bool) bool {
    for (0..u16At(set, 0)) |i| {
        const r = parseRule(c.off16(set, 2 + i * 2), chained);
        if (chained and zero_context and (r.backtrack.len != 0 or r.lookahead.len != 0)) continue;
        if (wouldMatchInput(r.input_count, r.input, input, glyphs)) return true;
    }
    return false;
}

fn wouldMatchInput(count: usize, input: Values, m: Match, glyphs: []const u32) bool {
    if (count != glyphs.len) return false;
    for (1..count) |i| if (!m.matches(glyphs[i], input.get(i - 1))) return false;
    return true;
}

/// 上下文子表的（第一个）覆盖表
pub fn contextCoverage(st: []const u8, chained: bool) []const u8 {
    if (u16At(st, 0) != 3) return c.off16(st, 2);
    if (!chained) return c.off16(st, 6);
    return c.off16(st, 6 + @as(usize, u16At(st, 2)) * 2);
}

/// 扩展子表：换成真正的类型和偏移
pub fn unwrapExtension(st: []const u8) struct { kind: u16, data: []const u8 } {
    if (u16At(st, 0) != 1) return .{ .kind = 0, .data = &.{} };
    return .{ .kind = u16At(st, 2), .data = c.off32(st, 4) };
}

// ---- 整张表 ----

/// 按计划把 GSUB 或 GPOS 的查找一个阶段一个阶段应用到缓冲区（同 hb_ot_map_t::apply）
pub fn applyTable(plan: *const Plan, font: *const Font, buf: *Buffer, table: Table) Allocator.Error!void {
    const lt = if (table == .gsub) font.gsub else font.gpos;
    var ctx: Context = .{ .table = table, .font = font, .buf = buf, .layout = lt, .gdef = &font.gdef, .direction = buf.direction };
    const lookups = plan.lookups[@intFromEnum(table)].items;
    const accels = plan.accels[@intFromEnum(table)];
    ctx.digest = bufferDigest(buf);
    buf.caches.use(font.id);
    var i: usize = 0;
    for (plan.stages[@intFromEnum(table)].items) |stage| {
        while (i < stage.last_lookup and buf.successful) : (i += 1) {
            const lm = lookups[i];
            // 缓冲区里没有这个查找可能覆盖的字形：整个跳过（同 HarfBuzz 的 accel->digest.may_intersect (c.digest)）
            if (!accels[i].digest.mayIntersect(ctx.digest)) {
                if (buf.trace) |t| t.f(t.ctx, buf, @tagName(table), lm.index);
                continue;
            }
            ctx.lookup_index = lm.index;
            ctx.setLookupMask(lm.mask);
            ctx.auto_zwj = lm.auto_zwj;
            ctx.auto_zwnj = lm.auto_zwnj;
            ctx.random = lm.random;
            ctx.per_syllable = lm.per_syllable;
            try applyString(&ctx, lt.lookup(lm.index), &accels[i]);
            if (buf.trace) |t| t.f(t.ctx, buf, @tagName(table), lm.index);
        }
        if (stage.pause) |p| {
            _ = try p(plan, font, buf);
            // 整形器的停顿可能插入字形（虚线圆等）：重算摘要
            ctx.digest = bufferDigest(buf);
        }
    }
}

fn bufferDigest(buf: *const Buffer) accel.Digest {
    var d: accel.Digest = .{};
    for (buf.infos()) |info| d.add(info.codepoint);
    return d;
}

/// 单独应用一个不在字体里的 GSUB 查找（整形器合成的，如阿拉伯文的回退）；只支持不嵌套的查找类型
pub fn applySynthesized(font: *const Font, buf: *Buffer, lookup: []const u8, mask: u32) Allocator.Error!void {
    var ctx: Context = .{ .table = .gsub, .font = font, .buf = buf, .layout = .{}, .gdef = &font.gdef, .direction = buf.direction };
    ctx.setLookupMask(mask);
    try applyString(&ctx, .init(lookup), null);
}

/// 按加速数据在当前位置应用一个查找：子表已展开扩展，字形不在子表的摘要里就不解析它
fn applyAccel(ctx: *Context, a: *const accel.Lookup) Allocator.Error!bool {
    const g = ctx.buf.cur(0).codepoint;
    for (a.subtables) |s| {
        if (!s.digest.mayHave(g)) continue;
        if (try ctx.applySubtable(s.kind, s.data)) return true;
        if (!ctx.buf.successful) return false;
    }
    return false;
}

fn applyString(ctx: *Context, l: c.Lookup, a: ?*const accel.Lookup) Allocator.Error!void {
    const b = ctx.buf;
    if (b.len == 0 or ctx.lookup_mask == 0) return;
    // 每遍都记走一遍缓冲区的工作量（跳过字形很便宜，所以除以 16）
    if (!b.charge(b.len / 16)) return;
    ctx.lookup_props = l.props();
    if (!isReverse(ctx, l)) {
        if (ctx.table == .gsub) b.clearOutput();
        b.idx = 0;
        try applyForward(ctx, l, a);
        if (ctx.table == .gsub) _ = try b.sync();
    } else {
        std.debug.assert(!b.have_output);
        b.idx = b.len - 1;
        while (true) {
            const cur = b.cur(0).*;
            if (cur.mask & ctx.lookup_mask != 0 and ctx.checkGlyphProperty(cur, ctx.lookup_props)) {
                if (a) |acc| {
                    if (acc.digest.mayHave(cur.codepoint)) _ = try applyAccel(ctx, acc);
                } else _ = try ctx.applyLookup(l);
            }
            // 反向查找不移动游标
            if (b.idx == 0 or !b.successful) break;
            b.idx -= 1;
        }
    }
}

fn applyForward(ctx: *Context, l: c.Lookup, a: ?*const accel.Lookup) Allocator.Error!void {
    const b = ctx.buf;
    const digest = if (a) |acc| acc.digest else accel.Digest.full;
    while (b.successful) {
        // 跳过不开这个特性、被查找标志忽略、不可能被覆盖的字形
        var j = b.idx;
        while (j < b.len) : (j += 1) {
            const info = b.info[j];
            if (info.mask & ctx.lookup_mask != 0 and digest.mayHave(info.codepoint) and ctx.checkGlyphProperty(info, ctx.lookup_props)) break;
        }
        if (j > b.idx) try b.nextGlyphs(j - b.idx);
        if (b.idx >= b.len) break;
        const applied = if (a) |acc| try applyAccel(ctx, acc) else try ctx.applyLookup(l);
        if (!applied) try b.nextGlyph();
    }
}

/// 反向链式单个替换（GSUB 8，或包在扩展里的）是反向查找
fn isReverse(ctx: *const Context, l: c.Lookup) bool {
    if (ctx.table != .gsub) return false;
    if (l.kind == 8) return true;
    if (l.kind == 7 and l.subtable_count > 0) return unwrapExtension(l.subtable(0)).kind == 8;
    return false;
}
