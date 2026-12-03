//! 字距：AAT 的 kerx 和 kern 表（OpenType 的 kern 0 版和苹果的 kern 1 版），对照 HarfBuzz 的
//! hb-aat-layout-kerx-table.hh、hb-ot-kern-table.hh、hb-kern.hh。三种表共用子表格式：
//! - 0：排好序的字形对；2：左右两张类表加一个值数组；3（只有 kern）：字节类表和索引；6（只有 kerx）：行列查找表加值数组；
//!   这几种按相邻字形对（跳过标记）调整前进，交叉方向的改纵向偏移；
//! - 1：状态机压栈，到动作时给栈里的字形加值（kerx 是 8 格的环，kern 是会弹出的栈，最后一个值的最低位表示结束）；
//! - 4（只有 kerx）：状态机标记字形，按控制点、ankr 锚点或坐标把当前字形附着到标记的字形上。
//! 交叉方向的子表把所有字形先串成草书链，让纵向偏移沿链传下去。
const std = @import("std");
const Allocator = std.mem.Allocator;
const common = @import("common.zig");
const u16At = common.u16At;
const u32At = common.u32At;
const i16At = common.i16At;
const from = common.from;
const Context = common.Context;
const Entry = common.Entry;
const layout_apply = @import("../layout/apply.zig");
const gpos = @import("../layout/gpos.zig");
const LookupFlag = @import("../layout/common.zig").LookupFlag;
const Buffer = @import("../shape/buffer.zig").Buffer;

pub const Kind = enum { kerx, kern_ot, kern_aat };

/// 一张 kerx / kern 表
pub fn Table(comptime kind: Kind) type {
    return struct {
        const Self = @This();
        const extended = kind == .kerx;
        const St = common.StateTable(extended);
        /// HBUINT 的字节数（子表里的偏移、计数）
        const word = if (extended) 4 else 2;
        const header_size = switch (kind) {
            .kerx => 12,
            .kern_ot => 6,
            .kern_aat => 8,
        };

        data: []const u8,
        count: u32,
        first: usize,

        pub fn init(data: []const u8) ?Self {
            switch (kind) {
                .kerx => {
                    if (data.len < 8 or u16At(data, 0) < 2) return null;
                    return .{ .data = data, .count = u32At(data, 4), .first = 8 };
                },
                .kern_ot => {
                    if (data.len < 4 or u16At(data, 0) != 0) return null;
                    return .{ .data = data, .count = u16At(data, 2), .first = 4 };
                },
                .kern_aat => {
                    if (data.len < 8 or u32At(data, 0) < 0x00010000) return null;
                    return .{ .data = data, .count = u32At(data, 4), .first = 8 };
                },
            }
        }

        const Sub = struct {
            st: []const u8,
            kind: u8,
            vertical: bool,
            cross_stream: bool,
            variation: bool,
            backwards: bool,
            tuple_count: u32,
            /// 子表头之后（状态表等从这里开始）
            body: []const u8,

            fn machineKern(s: Sub) bool {
                return s.kind == 1 or (extended and s.kind == 4);
            }
        };

        fn sub(t: Self, at: usize, last: bool) ?struct { Sub, usize } {
            if (at + header_size > t.data.len) return null;
            const d = t.data[at..];
            var length: usize = undefined;
            var s: Sub = undefined;
            switch (kind) {
                .kerx => {
                    length = u32At(d, 0);
                    const cov = u32At(d, 4);
                    s = .{ .st = undefined, .kind = @truncate(cov), .vertical = cov & 0x80000000 != 0, .cross_stream = cov & 0x40000000 != 0, .variation = cov & 0x20000000 != 0, .backwards = cov & 0x10000000 != 0, .tuple_count = u32At(d, 8), .body = undefined };
                },
                .kern_ot => {
                    length = u16At(d, 2);
                    const cov = d[5];
                    s = .{ .st = undefined, .kind = d[4], .vertical = cov & 0x01 == 0, .cross_stream = cov & 0x04 != 0, .variation = false, .backwards = false, .tuple_count = 0, .body = undefined };
                },
                .kern_aat => {
                    length = u32At(d, 0);
                    const cov = d[4];
                    s = .{ .st = undefined, .kind = d[5], .vertical = cov & 0x80 != 0, .cross_stream = cov & 0x40 != 0, .variation = cov & 0x20 != 0, .backwards = false, .tuple_count = 0, .body = undefined };
                },
            }
            if (length < header_size and !last) return null;
            // OpenType kern 的子表长度只有 16 位，超过 64KB 的表（如 Calibri）就是错的：最后一个子表不看长度（同 HarfBuzz）
            const end = if (last) d.len else @min(d.len, length);
            s.st = d[0..end];
            s.body = from(s.st, header_size);
            return .{ s, @max(length, header_size) };
        }

        /// 有状态机子表（kern 用：影响标记宽度清零）
        pub fn hasStateMachine(t: Self) bool {
            var at = t.first;
            for (0..t.count) |i| {
                const r = t.sub(at, i + 1 == t.count) orelse return false;
                if (r[0].kind == 1) return true;
                at += r[1];
            }
            return false;
        }

        pub fn hasCrossStream(t: Self) bool {
            var at = t.first;
            for (0..t.count) |i| {
                const r = t.sub(at, i + 1 == t.count) orelse return false;
                if (r[0].cross_stream) return true;
                at += r[1];
            }
            return false;
        }

        pub fn apply(t: Self, ac: *Context) Allocator.Error!void {
            const b = ac.buf;
            b.unsafeToConcat(null, null);
            var seen_cross = false;
            var at = t.first;
            for (0..t.count) |i| {
                const r = t.sub(at, i + 1 == t.count) orelse break;
                at += r[1];
                const s = r[0];
                // 只有简单的顺向字距能和 GPOS 一起跑
                if (ac.apply_gpos and (s.machineKern() or s.cross_stream)) continue;
                if (!extended and s.variation) continue;
                if (b.direction.horizontal() == s.vertical) continue;
                const reverse = s.backwards != b.direction.backward();
                if (!seen_cross and s.cross_stream) {
                    // 所有字形串成一条链
                    seen_cross = true;
                    for (b.positions()) |*p| {
                        p.attach_type = gpos.attach_type_cursive;
                        p.attach_chain = if (b.direction.forward()) -1 else 1;
                    }
                }
                if (reverse != ac.buffer_is_reversed) ac.reverseBuffer();
                switch (s.kind) {
                    0 => if (ac.requested_kerning and !s.backwards) kernPairs(ac, s.cross_stream, Format0{ .s = s, .ac = ac }),
                    1 => if (ac.requested_kerning or s.cross_stream) try format1(s, ac),
                    2 => if (ac.requested_kerning and !s.backwards) kernPairs(ac, s.cross_stream, Format2{ .s = s, .ac = ac }),
                    3 => if (!extended and ac.requested_kerning) kernPairs(ac, s.cross_stream, Format3{ .s = s }),
                    4 => if (extended) try format4(s, ac),
                    6 => if (extended and ac.requested_kerning and !s.backwards) kernPairs(ac, s.cross_stream, Format6{ .s = s, .ac = ac }),
                    else => {},
                }
                if (!b.successful) break;
            }
            if (ac.buffer_is_reversed) ac.reverseBuffer();
            // 交叉方向的偏移会沿链传到配对之外
            if (seen_cross and b.scratch.gpos_attachment) b.unsafeToBreak(null, null);
        }

        // ---- 按字形对的格式 ----

        /// kerx 的元组：值是到 FWORD 数组的偏移（从 base 算）
        fn tupleKern(value: i32, tuple_count: u32, base: []const u8) i32 {
            if (tuple_count == 0) return value;
            const off: usize = @as(u32, @bitCast(value));
            if (off + 2 * @as(usize, tuple_count) > base.len) return 0;
            return i16At(base, off);
        }

        const Format0 = struct {
            s: Sub,
            ac: *Context,

            fn get(f: Format0, left: u32, right: u32) i32 {
                // BinSearchArrayOf<KernPair>：nPairs、searchRange…（各 HBUINT），然后每对 6 字节
                const d = f.s.body;
                const n: usize = if (extended) u32At(d, 0) else u16At(d, 0);
                const pairs = 4 * word;
                var lo: usize = 0;
                var hi: usize = n;
                const key = (@as(u64, left) << 16) | right;
                while (lo < hi) {
                    const mid = (lo + hi) / 2;
                    const at = pairs + mid * 6;
                    const k = (@as(u64, u16At(d, at)) << 16) | u16At(d, at + 2);
                    if (key < k) hi = mid else if (key > k) lo = mid + 1 else return tupleKern(i16At(d, at + 4), f.s.tuple_count, f.s.st);
                }
                return 0;
            }
        };

        const Format2 = struct {
            s: Sub,
            ac: *Context,

            fn classOf(table: []const u8, glyph: u32, num_glyphs: u32) u32 {
                if (extended) return common.lookup(table, glyph, num_glyphs, 2) orelse 0;
                // ClassTable<HBUINT16>
                const first = u16At(table, 0);
                const count = u16At(table, 2);
                if (glyph < first or glyph - first >= count) return 0;
                return u16At(table, 4 + (glyph - first) * 2);
            }

            fn get(f: Format2, left: u32, right: u32) i32 {
                const st = f.s.st;
                const b0 = header_size;
                const left_table = from(st, readWord(st, b0 + word));
                const right_table = from(st, readWord(st, b0 + 2 * word));
                const array_off = readWord(st, b0 + 3 * word);
                const l = classOf(left_table, left, f.ac.num_glyphs);
                const r = classOf(right_table, right, f.ac.num_glyphs);
                const off: usize = l + r;
                // 扩展形式：(l + r) 是字节偏移的一半…其实就是下标；旧形式：从子表开头算的字节偏移，要落在数组里
                const at: usize = if (extended) array_off + (off / 2) * 2 else blk: {
                    if (off < array_off) return 0;
                    break :blk array_off + ((off - array_off) / 2) * 2;
                };
                if (at + 2 > st.len) return 0;
                return tupleKern(i16At(st, at), f.s.tuple_count, st);
            }
        };

        const Format3 = struct {
            s: Sub,

            fn get(f: Format3, left: u32, right: u32) i32 {
                const d = f.s.body;
                const glyph_count: usize = u16At(d, 0);
                const value_count: usize = common.u8At(d, 2);
                const lc: usize = common.u8At(d, 3);
                const rc: usize = common.u8At(d, 4);
                const values = 6;
                const left_class = values + value_count * 2;
                const right_class = left_class + glyph_count;
                const kern_index = right_class + glyph_count;
                const l: usize = if (left < glyph_count) common.u8At(d, left_class + left) else 0;
                const r: usize = if (right < glyph_count) common.u8At(d, right_class + right) else 0;
                if (l >= lc or r >= rc) return 0;
                const ki: usize = common.u8At(d, kern_index + l * rc + r);
                if (ki >= value_count) return 0;
                return i16At(d, values + ki * 2);
            }
        };

        const Format6 = struct {
            s: Sub,
            ac: *Context,

            fn get(f: Format6, left: u32, right: u32) i32 {
                const st = f.s.st;
                const b0 = header_size;
                const long = u32At(st, b0) & 1 != 0;
                const rows = from(st, u32At(st, b0 + 8));
                const cols = from(st, u32At(st, b0 + 12));
                const array_off: usize = u32At(st, b0 + 16);
                const vector = from(st, u32At(st, b0 + 20));
                const n = f.ac.num_glyphs;
                if (long) {
                    const l = common.lookup(rows, left, n, 4) orelse 0;
                    const r = common.lookup(cols, right, n, 4) orelse 0;
                    const off = l +% r;
                    if (off < l) return 0;
                    const at = array_off + @as(usize, off) * 4;
                    if (at + 4 > st.len) return 0;
                    return tupleKern(@bitCast(u32At(st, at)), f.s.tuple_count, vector);
                }
                const l = common.lookup(rows, left, n, 2) orelse 0;
                const r = common.lookup(cols, right, n, 2) orelse 0;
                const at = array_off + @as(usize, l + r) * 2;
                if (at + 2 > st.len) return 0;
                return tupleKern(i16At(st, at), f.s.tuple_count, vector);
            }
        };

        fn readWord(d: []const u8, o: usize) u32 {
            return if (extended) u32At(d, o) else u16At(d, o);
        }

        /// 相邻字形对（跳过标记和不开 kern 的）查字距（同 HarfBuzz 的 hb_kern_machine_t）
        fn kernPairs(ac: *Context, cross: bool, getter: anytype) void {
            const b = ac.buf;
            b.unsafeToConcat(null, null);
            var ctx: layout_apply.Context = .{ .table = .gpos, .font = ac.font, .buf = b, .layout = .{}, .gdef = &ac.font.gdef, .direction = b.direction };
            ctx.setLookupMask(ac.kern_mask);
            ctx.lookup_props = LookupFlag.ignore_marks;
            const horizontal = b.direction.horizontal();
            const count = b.len;
            const info = b.info;
            const pos = b.pos;
            var idx: usize = 0;
            while (idx < count) {
                if (info[idx].mask & ac.kern_mask == 0) {
                    idx += 1;
                    continue;
                }
                const i = idx;
                var j = i + 1;
                if (j == count or info[j].mask & ac.kern_mask == 0 or info[j].isMark() or info[j].isDefaultIgnorable()) {
                    var it = ctx.iter(false);
                    it.resetFast(i);
                    var unsafe_to: usize = 0;
                    if (!it.next(&unsafe_to, 0)) {
                        idx = unsafe_to;
                        continue;
                    }
                    j = it.idx;
                }
                var kern = getter.get(info[i].codepoint, info[j].codepoint);
                if (kern != 0) {
                    if (cross and kern == -0x8000) {
                        pos[j].attach_type = 0;
                        pos[j].attach_chain = 0;
                        if (horizontal) pos[j].y_offset = 0 else pos[j].x_offset = 0;
                    } else if (horizontal) {
                        if (cross) {
                            // 交叉方向按垂直于行的轴缩放
                            pos[j].y_offset = ac.font.scaleY(kern);
                            b.scratch.gpos_attachment = true;
                        } else {
                            kern = ac.font.scaleX(kern);
                            const k1 = kern >> 1;
                            const k2 = kern - k1;
                            pos[i].x_advance +|= k1;
                            pos[j].x_advance +|= k2;
                            pos[j].x_offset +|= k2;
                        }
                    } else {
                        if (cross) {
                            pos[j].x_offset = ac.font.scaleX(kern);
                            b.scratch.gpos_attachment = true;
                        } else {
                            // 正值让字形分开；竖排前进是负的，所以减
                            kern = ac.font.scaleY(kern);
                            const k1 = kern >> 1;
                            const k2 = kern - k1;
                            pos[i].y_advance -|= k1;
                            pos[j].y_advance -|= k2;
                            pos[j].y_offset -|= k2;
                        }
                    }
                    b.unsafeToBreak(i, j + 1);
                }
                idx = j;
            }
        }

        // ---- 格式 1：状态机压栈 ----

        fn format1(s: Sub, ac: *Context) Allocator.Error!void {
            const machine = St.init(s.body, if (extended) 2 else 0);
            // kernAction 的偏移从状态表开头算（不像别的 kerx 子表从子表开头算，HarfBuzz 实测）
            const action_off = readWord(s.body, St.header_size);
            var dc: struct {
                body: []const u8,
                action_off: u32,
                tuple_count: u32,
                cross: bool,
                stack: [8]usize = @splat(0),
                depth: usize = 0,
                stack_pos: usize = 0,

                pub const in_place = true;
                const push = 0x8000;
                const offset_mask = 0x3FFF;

                fn performAction(e: Entry) bool {
                    return if (extended) e.u16Data(0) != 0xFFFF else e.flags & offset_mask != 0;
                }

                pub fn isActionable(_: *@This(), e: Entry) bool {
                    return performAction(e);
                }

                pub fn transition(d: *@This(), a: *Context, e: Entry) !void {
                    const b = a.buf;
                    // CoreText 不管 Reset 标志
                    if (e.flags & push != 0) {
                        if (extended) {
                            d.stack[d.stack_pos] = b.idx;
                            d.stack_pos = (d.stack_pos + 1) % 8;
                            d.depth = @min(d.depth + 1, 8);
                        } else if (d.depth < 8) {
                            d.stack[d.depth] = b.idx;
                            d.depth += 1;
                        } else d.depth = 0;
                    }
                    if (performAction(e) and d.depth > 0) d.perform(a, e);
                }

                fn perform(d: *@This(), a: *Context, e: Entry) void {
                    const b = a.buf;
                    const tc: usize = @max(1, d.tuple_count);
                    // 动作值数组的位置：扩展形式是下标，旧形式是从状态表开头算的字节偏移
                    var at: usize = if (extended) @as(usize, d.action_off) + @as(usize, e.u16Data(0)) * 2 else blk: {
                        const off = e.flags & offset_mask;
                        if (off < d.action_off) {
                            d.depth = 0;
                            return;
                        }
                        break :blk d.action_off + ((off - d.action_off) / 2) * 2;
                    };
                    if (!extended and at + d.depth * tc * 2 > d.body.len) {
                        d.depth = 0;
                        return;
                    }
                    // CoreText 保留 8 格的历史，每个动作表都从头走一遍（不是规范说的弹出）
                    var cursor = d.stack_pos;
                    var last = false;
                    while (!last and d.depth > 0) {
                        if (extended) {
                            if (b.max_ops <= 0) {
                                b.successful = false;
                                return;
                            }
                            b.max_ops -= 1;
                            if (at + 2 > d.body.len) {
                                d.depth = 0;
                                return;
                            }
                            // kerx 用一个 0xFFFF 结束，不弹字形
                            if (i16At(d.body, at) == -1) break;
                            if (tc > 1 and at + tc * 2 > d.body.len) {
                                d.depth = 0;
                                return;
                            }
                        }
                        var idx: usize = undefined;
                        if (extended) {
                            cursor = (cursor + 8 - 1) % 8;
                            idx = d.stack[cursor];
                        } else {
                            d.depth -= 1;
                            idx = d.stack[d.depth];
                        }
                        var v: i32 = i16At(d.body, at);
                        at += tc * 2;
                        if (idx >= b.len) continue;
                        if (extended) b.unsafeToBreak(idx, b.idx + 1);
                        // kern 用最后一个值的最低位当结束标记
                        if (!extended) {
                            last = v & 1 != 0;
                            v &= ~@as(i32, 1);
                        }
                        const o = &b.pos[idx];
                        if (b.direction.horizontal()) {
                            if (d.cross) {
                                // 规范没写、kern 表的例子里有的标志
                                if (v == -0x8000) {
                                    o.attach_type = 0;
                                    o.attach_chain = 0;
                                    o.y_offset = 0;
                                } else if (o.attach_type != 0) {
                                    o.y_offset +|= a.font.scaleY(v);
                                    b.scratch.gpos_attachment = true;
                                }
                            } else if (b.info[idx].mask & a.kern_mask != 0) {
                                const scaled = a.font.scaleX(v);
                                o.x_advance +|= scaled;
                                o.x_offset +|= scaled;
                            }
                        } else {
                            if (d.cross) {
                                // CoreText 竖排不做交叉方向字距，HarfBuzz 做
                                if (v == -0x8000) {
                                    o.attach_type = 0;
                                    o.attach_chain = 0;
                                    o.x_offset = 0;
                                } else if (o.attach_type != 0) {
                                    o.x_offset +|= a.font.scaleX(v);
                                    b.scratch.gpos_attachment = true;
                                }
                            } else if (b.info[idx].mask & a.kern_mask != 0) {
                                const scaled = a.font.scaleY(v);
                                o.y_advance -|= scaled;
                                o.y_offset -|= scaled;
                            }
                        }
                    }
                }
            } = .{ .body = s.body, .action_off = action_off, .tuple_count = s.tuple_count, .cross = s.cross_stream };
            try common.drive(&machine, &dc, ac);
        }

        // ---- 格式 4：附着 ----

        fn format4(s: Sub, ac: *Context) Allocator.Error!void {
            const machine = St.init(s.body, 2);
            const flags = u32At(s.body, St.header_size);
            var dc: struct {
                action_type: u32,
                ankr_data: []const u8,
                mark_set: bool = false,
                mark: usize = 0,

                pub const in_place = true;
                const mark_flag = 0x8000;

                pub fn isActionable(_: *@This(), e: Entry) bool {
                    return e.u16Data(0) != 0xFFFF;
                }

                pub fn transition(d: *@This(), a: *Context, e: Entry) !void {
                    if (d.mark_set and e.u16Data(0) != 0xFFFF and a.buf.idx < a.buf.len) {
                        if (!d.perform(a, e)) return;
                    }
                    if (e.flags & mark_flag != 0) {
                        d.mark_set = true;
                        d.mark = a.buf.idx;
                    }
                }

                fn perform(d: *@This(), a: *Context, e: Entry) bool {
                    const b = a.buf;
                    const o = b.curPos();
                    var chain: i64 = @as(i64, @intCast(d.mark)) - @as(i64, @intCast(b.idx));
                    if (a.buffer_is_reversed) chain = -chain;
                    if (chain < std.math.minInt(i16) or chain > std.math.maxInt(i16)) {
                        // 16 位的附着链够不着：不附着（同 GPOS 的标记和草书）
                        o.attach_chain = 0;
                        return true;
                    }
                    const index: usize = e.u16Data(0);
                    switch (d.action_type) {
                        0 => {
                            // 控制点：要字形轮廓的点，还没做（同 HarfBuzz 取不到点时一样当失败）
                            if (index * 4 + 4 > d.ankr_data.len) return false;
                            b.max_ops -= 2 * 256;
                            if (b.max_ops <= 0) return false;
                            return false;
                        },
                        1 => {
                            // ankr 锚点
                            const at = index * 4;
                            if (at + 4 > d.ankr_data.len) return false;
                            const mark_anchor = anchor(a, b.info[d.mark].codepoint, u16At(d.ankr_data, at));
                            const curr_anchor = anchor(a, b.cur(0).codepoint, u16At(d.ankr_data, at + 2));
                            o.x_offset = a.font.scaleX(mark_anchor[0]) -| a.font.scaleX(curr_anchor[0]);
                            o.y_offset = a.font.scaleY(mark_anchor[1]) -| a.font.scaleY(curr_anchor[1]);
                        },
                        2 => {
                            // 直接给坐标
                            const at = index * 8;
                            if (at + 8 > d.ankr_data.len) return false;
                            o.x_offset = a.font.scaleX(i16At(d.ankr_data, at)) -| a.font.scaleX(i16At(d.ankr_data, at + 4));
                            o.y_offset = a.font.scaleY(i16At(d.ankr_data, at + 2)) -| a.font.scaleY(i16At(d.ankr_data, at + 6));
                        },
                        else => {},
                    }
                    const base_offset = gpos.resolveCrossOffset(b, d.mark, b.direction, a.buffer_is_reversed);
                    if (b.direction.horizontal()) o.y_offset +|= base_offset else o.x_offset +|= base_offset;
                    o.attach_type = gpos.attach_type_mark;
                    o.attach_chain = @intCast(chain);
                    b.scratch.gpos_attachment = true;
                    return true;
                }

                /// ankr 表里字形的第 i 个锚点
                fn anchor(a: *Context, glyph: u32, i: u16) [2]i32 {
                    const t = a.font.aat.ankr;
                    if (t.len < 12 or u16At(t, 0) != 0) return .{ 0, 0 };
                    const lk_off = u32At(t, 4);
                    if (lk_off == 0) return .{ 0, 0 };
                    const off = common.lookup(from(t, lk_off), glyph, a.num_glyphs, 2) orelse return .{ 0, 0 };
                    const anchors = from(from(t, u32At(t, 8)), off);
                    if (i >= u32At(anchors, 0)) return .{ 0, 0 };
                    const at = 4 + @as(usize, i) * 4;
                    return .{ i16At(anchors, at), i16At(anchors, at + 2) };
                }
            } = .{ .action_type = flags >> 30, .ankr_data = from(s.body, flags & 0x00FFFFFF) };
            try common.drive(&machine, &dc, ac);
        }
    };
}

pub const Kerx = Table(.kerx);
pub const KernOt = Table(.kern_ot);
pub const KernAat = Table(.kern_aat);

/// kern 表：0 版是 OpenType 的，1 版是苹果的
pub fn kernKind(data: []const u8) ?Kind {
    if (data.len < 4 or u32At(data, 0) == 0) return null;
    return switch (u16At(data, 0)) {
        0 => .kern_ot,
        1 => .kern_aat,
        else => null,
    };
}
