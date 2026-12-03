//! morx / mort（字形变形表），对照 HarfBuzz 的 hb-aat-layout-morx-table.hh：
//! 表里若干条链，每条链有默认的子表标志和一组特性（开 / 关哪些标志）、若干子表；子表按标志、方向、处理顺序决定跑不跑、
//! 正着还是倒着跑。五种子表：重排（把标记的首尾几个字形换位置）、上下文替换（标记的和当前的各查一张替换表）、
//! 连字（压栈分量、按动作表算连字号）、无上下文替换（查一张表）、插入（在标记的或当前字形前后插一串字形）。
//! morx 是扩展形式，mort 是旧形式（偏移按字节、状态按偏移），两者共用这里的代码（extended 参数）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const common = @import("common.zig");
const u16At = common.u16At;
const u32At = common.u32At;
const from = common.from;
const Context = common.Context;
const Entry = common.Entry;
const RangeFlags = common.RangeFlags;
const GlyphInfo = @import("../shape/info.zig").GlyphInfo;

/// 子表类型
const rearrangement = 0;
const contextual = 1;
const ligature = 2;
const noncontextual = 4;
const insertion = 5;

/// 子表覆盖范围的位（类型字段的最高字节）
const cov_vertical = 0x80;
const cov_backwards = 0x40;
const cov_all_directions = 0x20;
const cov_logical = 0x10;

/// morx（extended）或 mort 表
pub fn Table(comptime extended: bool) type {
    return struct {
        const Self = @This();
        const St = common.StateTable(extended);
        /// HBUINT 的字节数
        const word = if (extended) 4 else 2;

        data: []const u8,

        pub fn init(data: []const u8) ?Self {
            if (data.len < 8 or u16At(data, 0) == 0) return null;
            return .{ .data = data };
        }

        fn readWord(d: []const u8, o: usize) u32 {
            return if (extended) u32At(d, o) else u16At(d, o);
        }

        pub fn chainCount(t: Self) u32 {
            return u32At(t.data, 4);
        }

        /// 链的迭代：从第一条起按长度往后走
        pub const Chain = struct {
            d: []const u8,

            pub fn defaultFlags(ch: Chain) u32 {
                return u32At(ch.d, 0);
            }
            fn length(ch: Chain) u32 {
                return u32At(ch.d, 4);
            }
            pub fn featureCount(ch: Chain) u32 {
                return readWord(ch.d, 8);
            }
            fn subtableCount(ch: Chain) u32 {
                return readWord(ch.d, 8 + word);
            }
            /// 第 i 个特性：类型、设置、开的标志、关的标志的补
            pub fn feature(ch: Chain, i: usize) struct { type: u16, setting: u16, enable: u32, disable: u32 } {
                const at = 8 + 2 * word + i * 12;
                return .{ .type = u16At(ch.d, at), .setting = u16At(ch.d, at + 2), .enable = u32At(ch.d, at + 4), .disable = u32At(ch.d, at + 8) };
            }
            fn firstSubtable(ch: Chain) usize {
                return 8 + 2 * word + @as(usize, ch.featureCount()) * 12;
            }
        };

        pub fn chain(t: Self, i: usize) ?Chain {
            var at: usize = 8;
            for (0..i) |_| {
                const len = u32At(t.data, at + 4);
                if (len < 8) return null;
                at += len;
            }
            if (at + 8 > t.data.len) return null;
            const len = u32At(t.data, at + 4);
            return .{ .d = t.data[at..@min(t.data.len, at + @max(len, 8))] };
        }

        /// 整张表应用到缓冲区；chain_flags[i] 是第 i 条链各段的子表标志
        pub fn apply(t: Self, ac: *Context, chain_flags: []const []const RangeFlags) !void {
            if (!ac.buf.successful) return;
            ac.buf.unsafeToConcat(null, null);
            const n = t.chainCount();
            for (0..n) |i| {
                const ch = t.chain(i) orelse return;
                ac.range_flags = if (i < chain_flags.len) chain_flags[i] else &.{};
                try applyChain(ch, ac);
                if (!ac.buf.successful) return;
            }
        }

        fn applyChain(ch: Chain, ac: *Context) !void {
            var at = ch.firstSubtable();
            const count = ch.subtableCount();
            for (0..count) |_| {
                if (at + 2 * word + 4 > ch.d.len) break;
                const length = readWord(ch.d, at);
                const coverage_word = readWord(ch.d, at + word);
                const sub_flags = u32At(ch.d, at + 2 * word);
                const sub = ch.d[at..@min(ch.d.len, at + @max(length, 2 * word + 4))];
                defer at += @max(length, 2 * word + 4);
                const kind = coverage_word & 0xFF;
                const coverage = coverage_word >> (word * 8 - 8);

                var any = false;
                for (ac.range_flags) |r| if (r.flags & sub_flags != 0) {
                    any = true;
                };
                if (!any) continue;
                if (coverage & cov_all_directions == 0 and ac.buf.direction.vertical() != (coverage & cov_vertical != 0)) continue;
                ac.subtable_flags = sub_flags;
                // 缓冲区总是逻辑顺序；按子表要求的处理顺序决定要不要先倒过来
                const reverse = if (coverage & cov_logical != 0)
                    coverage & cov_backwards != 0
                else
                    (coverage & cov_backwards != 0) != ac.buf.direction.backward();
                if (reverse != ac.buffer_is_reversed) ac.reverseBuffer();
                const body = from(sub, 2 * word + 4);
                switch (kind) {
                    rearrangement => try applyRearrangement(body, ac),
                    contextual => try applyContextual(body, ac),
                    ligature => try applyLigature(body, ac),
                    noncontextual => applyNoncontextual(body, ac),
                    insertion => try applyInsertion(body, ac),
                    else => {},
                }
                if (!ac.buf.successful) break;
            }
            if (ac.buffer_is_reversed) ac.reverseBuffer();
        }

        // ---- 重排 ----

        fn applyRearrangement(body: []const u8, ac: *Context) !void {
            const machine = St.init(body, 0);
            var dc: struct {
                start: usize = 0,
                end: usize = 0,

                pub const in_place = true;
                const mark_first = 0x8000;
                const mark_last = 0x2000;
                const verb = 0x000F;

                pub fn isActionable(_: *@This(), e: Entry) bool {
                    return e.flags & verb != 0;
                }

                pub fn transition(s: *@This(), a: *Context, e: Entry) !void {
                    const b = a.buf;
                    if (e.flags & mark_first != 0) s.start = b.idx;
                    if (e.flags & mark_last != 0) s.end = @min(b.idx + 1, b.len);
                    if (e.flags & verb != 0 and s.start < s.end) s.perform(a, e.flags);
                }

                fn perform(s: *@This(), a: *Context, flags: u16) void {
                    // 两个半字节：开头一侧、结尾一侧；0 / 1 / 2 是挪几个到另一侧，3 是挪 2 个并对调
                    const map = [16]u8{ 0x00, 0x10, 0x01, 0x11, 0x20, 0x30, 0x02, 0x03, 0x12, 0x13, 0x21, 0x31, 0x22, 0x32, 0x23, 0x33 };
                    const m = map[flags & verb];
                    const l: usize = @min(2, m >> 4);
                    const r: usize = @min(2, m & 0x0F);
                    const reverse_l = m >> 4 == 3;
                    const reverse_r = m & 0x0F == 3;
                    const start = s.start;
                    const end = s.end;
                    if (end - start < l + r or end - start > 64) return;
                    const b = a.buf;
                    b.mergeClusters(start, @min(b.idx + 1, b.len));
                    b.mergeClusters(start, end);
                    const info = b.info;
                    var tmp: [4]GlyphInfo = undefined;
                    @memcpy(tmp[0..l], info[start .. start + l]);
                    @memcpy(tmp[2 .. 2 + r], info[end - r .. end]);
                    if (l != r) {
                        const n = end - start - l - r;
                        if (r > l) std.mem.copyBackwards(GlyphInfo, info[start + r .. start + r + n], info[start + l .. start + l + n]) else std.mem.copyForwards(GlyphInfo, info[start + r .. start + r + n], info[start + l .. start + l + n]);
                    }
                    @memcpy(info[start .. start + r], tmp[2 .. 2 + r]);
                    @memcpy(info[end - l .. end], tmp[0..l]);
                    if (reverse_l) std.mem.swap(GlyphInfo, &info[end - 1], &info[end - 2]);
                    if (reverse_r) std.mem.swap(GlyphInfo, &info[start], &info[start + 1]);
                }
            } = .{};
            try common.drive(&machine, &dc, ac);
        }

        // ---- 上下文替换 ----

        fn applyContextual(body: []const u8, ac: *Context) !void {
            const machine = St.init(body, 4);
            var dc: struct {
                body: []const u8,
                subs: []const u8,
                mark_set: bool = false,
                mark: usize = 0,

                pub const in_place = true;
                const set_mark = 0x8000;

                pub fn isActionable(_: *@This(), e: Entry) bool {
                    if (extended) return e.u16Data(0) != 0xFFFF or e.u16Data(1) != 0xFFFF;
                    return e.u16Data(0) != 0 or e.u16Data(1) != 0;
                }

                pub fn transition(s: *@This(), a: *Context, e: Entry) !void {
                    const b = a.buf;
                    // CoreText 在文末、没显式设过标记时两种替换都不做
                    if (b.idx == b.len and !s.mark_set) return;
                    if (s.isActionable(e)) s.perform(a, e);
                    if (e.flags & set_mark != 0) {
                        s.mark_set = true;
                        s.mark = b.idx;
                    }
                }

                fn replacement(s: *@This(), a: *Context, index: u16, glyph: u32) ?u32 {
                    if (extended) {
                        if (index == 0xFFFF) return null;
                        const lk = from(s.subs, u32At(s.subs, @as(usize, index) * 4));
                        return common.lookup(lk, glyph, a.num_glyphs, 2);
                    }
                    if (index == 0) return null;
                    // 旧形式：有符号的字偏移加字形号，从子表开头算，必须落在替换表里且非 0
                    const offset: i64 = @as(i64, @as(i16, @bitCast(index))) + glyph;
                    const subs_off: i64 = @intCast(@intFromPtr(s.subs.ptr) - @intFromPtr(s.body.ptr));
                    if (2 * offset < subs_off) return null;
                    const at: usize = @intCast(2 * offset);
                    if (at + 2 > s.body.len) return null;
                    const v = u16At(s.body, at);
                    return if (v == 0) null else v;
                }

                fn perform(s: *@This(), a: *Context, e: Entry) void {
                    const b = a.buf;
                    // 不前进的转移可以无限重复替换：记工作量
                    if (e.flags & common.dont_advance != 0) {
                        b.max_ops -= 64;
                        if (b.max_ops <= 0) {
                            b.successful = false;
                            return;
                        }
                    }
                    if (s.mark < b.len) {
                        if (s.replacement(a, e.u16Data(0), b.info[s.mark].codepoint)) |g| {
                            b.unsafeToBreak(s.mark, @min(b.idx + 1, b.len));
                            a.replaceGlyphInplace(s.mark, g);
                        }
                    }
                    if (b.len == 0) return;
                    const idx = @min(b.idx, b.len - 1);
                    if (s.replacement(a, e.u16Data(1), b.info[idx].codepoint)) |g| a.replaceGlyphInplace(idx, g);
                }
            } = .{ .body = body, .subs = from(body, if (extended) u32At(body, St.header_size) else u16At(body, St.header_size)) };
            try common.drive(&machine, &dc, ac);
        }

        // ---- 连字 ----

        fn applyLigature(body: []const u8, ac: *Context) !void {
            const machine = St.init(body, if (extended) 2 else 0);
            const off_action = readWord(body, St.header_size);
            const off_component = readWord(body, St.header_size + word);
            const off_ligature = readWord(body, St.header_size + 2 * word);
            var dc: struct {
                body: []const u8,
                off_action: u32,
                off_component: u32,
                off_ligature: u32,
                match_length: usize = 0,
                match_positions: [64]usize = undefined,

                pub const in_place = false;
                const set_component = 0x8000;
                const perform_flag = 0x2000;
                const offset_mask = 0x3FFF;
                const action_last = 0x80000000;
                const action_store = 0x40000000;
                const action_offset = 0x3FFFFFFF;

                fn performAction(e: Entry) bool {
                    return if (extended) e.flags & perform_flag != 0 else e.flags & offset_mask != 0;
                }

                pub fn isActionable(_: *@This(), e: Entry) bool {
                    return performAction(e);
                }

                pub fn transition(s: *@This(), a: *Context, e: Entry) !void {
                    const b = a.buf;
                    if (e.flags & set_component != 0) {
                        // 不前进时同一位置不重复压栈
                        if (s.match_length > 0 and s.match_positions[(s.match_length - 1) % 64] == b.out_len) s.match_length -= 1;
                        s.match_positions[s.match_length % 64] = b.out_len;
                        s.match_length += 1;
                    }
                    if (performAction(e)) try s.perform(a, e);
                }

                /// 旧形式的字节偏移 → 数组下标（落在数组之前就是无效）
                fn index(s: *@This(), offset: i64, array_off: u32, comptime size: i64) ?usize {
                    if (extended) return if (offset < 0) null else @intCast(offset);
                    _ = s;
                    if (offset < array_off) return null;
                    return @intCast(@divTrunc(offset - array_off, size));
                }

                fn perform(s: *@This(), a: *Context, e: Entry) !void {
                    const b = a.buf;
                    const end = b.out_len;
                    if (s.match_length == 0) return;
                    if (b.idx >= b.len) return;
                    if (e.flags & common.dont_advance != 0) {
                        b.max_ops -= 16;
                        if (b.max_ops <= 0) return;
                    }
                    var cursor = s.match_length;
                    const raw_action: i64 = if (extended) e.u16Data(0) else e.flags & offset_mask;
                    var action_i = s.index(raw_action, s.off_action, 4) orelse return;
                    var ligature_idx: u32 = 0;
                    while (true) {
                        if (cursor == 0) {
                            // 栈空了：清掉
                            s.match_length = 0;
                            break;
                        }
                        cursor -= 1;
                        if (!try b.moveTo(s.match_positions[cursor % 64])) return;
                        const action_at = @as(usize, s.off_action) + action_i * 4;
                        if (action_at + 4 > s.body.len) break;
                        const action = u32At(s.body, action_at);
                        var uoffset = action & action_offset;
                        if (uoffset & 0x20000000 != 0) uoffset |= 0xC0000000;
                        const offset: i32 = @bitCast(uoffset);
                        const component_raw: u32 = b.cur(0).codepoint +% @as(u32, @bitCast(offset));
                        const comp_i = if (extended) component_raw else (s.index(2 * @as(i64, component_raw), s.off_component, 2) orelse break);
                        const comp_at = @as(usize, s.off_component) + @as(usize, comp_i) * 2;
                        if (comp_at + 2 > s.body.len) break;
                        ligature_idx +%= u16At(s.body, comp_at);
                        if (action & (action_store | action_last) != 0) {
                            const lig_i = s.index(ligature_idx, s.off_ligature, 2) orelse break;
                            // 同 HarfBuzz：累加值换成下标后接着累加（旧形式里两者不同）
                            ligature_idx = @intCast(lig_i);
                            const lig_at = @as(usize, s.off_ligature) + lig_i * 2;
                            if (lig_at + 2 > s.body.len) break;
                            const lig = u16At(s.body, lig_at);
                            try a.replaceGlyph(lig);
                            if (!b.successful) return;
                            const lig_end = s.match_positions[(s.match_length - 1) % 64] + 1;
                            // 删掉后面的分量
                            while (s.match_length - 1 > cursor) {
                                s.match_length -= 1;
                                if (!try b.moveTo(s.match_positions[s.match_length % 64])) return;
                                try a.deleteGlyph();
                                if (!b.successful) return;
                            }
                            if (!try b.moveTo(lig_end)) return;
                            b.mergeOutClusters(s.match_positions[cursor % 64], b.out_len);
                        }
                        action_i += 1;
                        if (action & action_last != 0) break;
                    }
                    _ = try b.moveTo(end);
                }
            } = .{ .body = body, .off_action = off_action, .off_component = off_component, .off_ligature = off_ligature };
            try common.drive(&machine, &dc, ac);
        }

        // ---- 无上下文替换 ----

        fn applyNoncontextual(body: []const u8, ac: *Context) void {
            const b = ac.buf;
            const multi = ac.range_flags.len > 1;
            for (0..b.len) |i| {
                if (multi and !ac.rangeEnabled(b.info[i].cluster)) continue;
                if (common.lookup(body, b.info[i].codepoint, ac.num_glyphs, 2)) |g| ac.replaceGlyphInplace(i, g);
            }
        }

        // ---- 插入 ----

        fn applyInsertion(body: []const u8, ac: *Context) !void {
            const machine = St.init(body, 4);
            var dc: struct {
                actions: []const u8,
                mark: usize = 0,

                pub const in_place = false;
                const set_mark = 0x8000;
                const current_before = 0x0800;
                const marked_before = 0x0400;
                const current_count = 0x3E0;
                const marked_count = 0x001F;

                pub fn isActionable(_: *@This(), e: Entry) bool {
                    return e.flags & (current_count | marked_count) != 0 and (e.u16Data(0) != 0xFFFF or e.u16Data(1) != 0xFFFF);
                }

                pub fn transition(s: *@This(), a: *Context, e: Entry) !void {
                    if (e.u16Data(1) != 0xFFFF or e.u16Data(0) != 0xFFFF) {
                        try s.perform(a, e);
                    } else if (e.flags & set_mark != 0) s.mark = a.buf.out_len;
                }

                /// 插入表里从 start 起 count 个字形（越界就是 0 个）
                fn glyphs(s: *@This(), start: u16, count: usize) struct { []const u8, usize } {
                    const at = @as(usize, start) * 2;
                    if (at + count * 2 > s.actions.len) return .{ &.{}, 0 };
                    return .{ s.actions[at..], count };
                }

                fn perform(s: *@This(), a: *Context, e: Entry) !void {
                    const b = a.buf;
                    const flags = e.flags;
                    const mark_loc = b.out_len;
                    if (e.u16Data(1) != 0xFFFF) {
                        const count0: usize = flags & marked_count;
                        b.max_ops -= @intCast(count0);
                        if (b.max_ops <= 0) return;
                        const g = s.glyphs(e.u16Data(1), count0);
                        const before = flags & marked_before != 0;
                        const end = b.out_len;
                        if (!try b.moveTo(s.mark)) return;
                        if (b.idx < b.len and !before) try b.copyGlyph();
                        try a.outputGlyphs(g[0], g[1]);
                        if (b.idx < b.len and !before) b.skipGlyph();
                        if (!try b.moveTo(end + g[1])) return;
                        b.unsafeToBreakFromOutbuffer(s.mark, @min(b.idx + 1, b.len));
                    }
                    if (flags & set_mark != 0) s.mark = mark_loc;
                    if (e.u16Data(0) != 0xFFFF) {
                        const count0: usize = (flags & current_count) >> 5;
                        b.max_ops -= @intCast(count0);
                        if (b.max_ops <= 0) return;
                        const g = s.glyphs(e.u16Data(0), count0);
                        const before = flags & current_before != 0;
                        const end = b.out_len;
                        if (b.idx < b.len and !before) try b.copyGlyph();
                        try a.outputGlyphs(g[0], g[1]);
                        if (b.idx < b.len and !before) b.skipGlyph();
                        // 不前进时停在插入的第一个字形上，让它们也被处理（harfbuzz#1224）
                        _ = try b.moveTo(if (flags & common.dont_advance != 0) end else end + g[1]);
                    }
                }
            } = .{ .actions = from(body, readWord(body, St.header_size)) };
            try common.drive(&machine, &dc, ac);
        }
    };
}

pub const Morx = Table(true);
pub const Mort = Table(false);
