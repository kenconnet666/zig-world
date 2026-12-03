//! GPOS 子表：单个调整、成对调整、草书连接、标记附着到基字 / 连字 / 标记、上下文、链式上下文、扩展，
//! 以及定位的开始和收尾（附着链上的偏移累加）。按 OpenType 规范 GPOS 一章，行为对照 HarfBuzz 的 OT/Layout/GPOS/*.hh。
//! 锚点坐标保留小数，直到相减后才取整（同 HarfBuzz 15）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("common.zig");
const u16At = c.u16At;
const i16At = c.i16At;
const apply_mod = @import("apply.zig");
const Context = apply_mod.Context;
const info_mod = @import("../shape/info.zig");
const GlyphPosition = info_mod.GlyphPosition;
const Buffer = @import("../shape/buffer.zig").Buffer;
const Direction = @import("../shape/buffer.zig").Direction;
const Font = @import("../shape/font.zig").Font;
const sfnt = @import("../font/sfnt.zig");

pub const attach_type_mark: u8 = 1;
pub const attach_type_cursive: u8 = 2;

/// 在当前位置应用一个 GPOS 子表；成功返回 true（游标已前进）
pub fn apply(ctx: *Context, kind: u16, st: []const u8) Allocator.Error!bool {
    return switch (kind) {
        1 => applySingle(ctx, st),
        2 => applyPair(ctx, st),
        3 => applyCursive(ctx, st),
        4 => applyMarkBase(ctx, st),
        5 => applyMarkLig(ctx, st),
        6 => applyMarkMark(ctx, st),
        7 => apply_mod.applyContext(ctx, st, false),
        8 => apply_mod.applyContext(ctx, st, true),
        9 => blk: {
            const e = apply_mod.unwrapExtension(st);
            if (e.kind == 9) break :blk false;
            break :blk apply(ctx, e.kind, e.data);
        },
        else => false,
    };
}

// ---- 值记录 ----

const ValueFlag = struct {
    const x_placement: u16 = 0x0001;
    const y_placement: u16 = 0x0002;
    const x_advance: u16 = 0x0004;
    const y_advance: u16 = 0x0008;
    const x_pla_device: u16 = 0x0010;
    const y_pla_device: u16 = 0x0020;
    const x_adv_device: u16 = 0x0040;
    const y_adv_device: u16 = 0x0080;
    const devices: u16 = 0x00F0;
};

/// 值记录占几个 u16（只数规范定义的低 8 位）
fn valueLen(format: u16) usize {
    return @popCount(format & 0xFF);
}

/// 设备表的增量（hinting 按每 em 像素数，变体索引按可变字体坐标）
fn deviceDelta(ctx: *const Context, d: []const u8, horizontal: bool) i32 {
    const f = ctx.font;
    if (u16At(d, 4) == 0x8000) {
        if (!f.hasNonzeroCoords()) return 0;
        const delta = ctx.gdef.var_store.delta((@as(u32, u16At(d, 0)) << 16) | u16At(d, 2), f.coords());
        return @intFromFloat(sfnt.roundHalfUp(delta * (if (horizontal) f.x_multf else f.y_multf)));
    }
    return if (horizontal) c.hintingDelta(d, f.x_ppem, f.x_scale) else c.hintingDelta(d, f.y_ppem, f.y_scale);
}

fn deviceDeltaF(ctx: *const Context, d: []const u8, horizontal: bool) f32 {
    const f = ctx.font;
    if (u16At(d, 4) == 0x8000) {
        if (!f.hasNonzeroCoords()) return 0;
        const delta = ctx.gdef.var_store.delta((@as(u32, u16At(d, 0)) << 16) | u16At(d, 2), f.coords());
        return delta * (if (horizontal) f.x_multf else f.y_multf);
    }
    return @floatFromInt(deviceDelta(ctx, d, horizontal));
}

/// 把值记录加到位置上；返回是否有非零值（成对调整据此决定标不可断开还是不可拼接）
fn applyValue(ctx: *const Context, format: u16, base: []const u8, at_: usize, pos: *GlyphPosition) bool {
    if (format == 0) return false;
    const f = ctx.font;
    const horizontal = ctx.direction.horizontal();
    var ret = false;
    var at = at_;
    if (format & ValueFlag.x_placement != 0) {
        const v = i16At(base, at);
        ret = ret or v != 0;
        pos.x_offset +|= f.scaleX(v);
        at += 2;
    }
    if (format & ValueFlag.y_placement != 0) {
        const v = i16At(base, at);
        ret = ret or v != 0;
        pos.y_offset +|= f.scaleY(v);
        at += 2;
    }
    if (format & ValueFlag.x_advance != 0) {
        const v = i16At(base, at);
        ret = ret or v != 0;
        if (horizontal) pos.x_advance +|= f.scaleX(v);
        at += 2;
    }
    // 字体空间 y 向上、y_advance 向下，所以取反
    if (format & ValueFlag.y_advance != 0) {
        const v = i16At(base, at);
        ret = ret or v != 0;
        if (!horizontal) pos.y_advance -|= f.scaleY(v);
        at += 2;
    }
    if (format & ValueFlag.devices == 0) return ret;
    const use_x = f.x_ppem != 0 or f.hasNonzeroCoords();
    const use_y = f.y_ppem != 0 or f.hasNonzeroCoords();
    if (!use_x and !use_y) return ret;
    if (format & ValueFlag.x_pla_device != 0) {
        if (use_x) {
            ret = ret or u16At(base, at) != 0;
            pos.x_offset +|= deviceDelta(ctx, c.off16(base, at), true);
        }
        at += 2;
    }
    if (format & ValueFlag.y_pla_device != 0) {
        if (use_y) {
            ret = ret or u16At(base, at) != 0;
            pos.y_offset +|= deviceDelta(ctx, c.off16(base, at), false);
        }
        at += 2;
    }
    if (format & ValueFlag.x_adv_device != 0) {
        if (horizontal and use_x) {
            ret = ret or u16At(base, at) != 0;
            pos.x_advance +|= deviceDelta(ctx, c.off16(base, at), true);
        }
        at += 2;
    }
    if (format & ValueFlag.y_adv_device != 0) {
        if (!horizontal and use_y) {
            ret = ret or u16At(base, at) != 0;
            pos.y_advance -|= deviceDelta(ctx, c.off16(base, at), false);
        }
        at += 2;
    }
    return ret;
}

// ---- 锚点 ----

const Anchor = struct { x: f32 = 0, y: f32 = 0 };

fn anchor(ctx: *const Context, a: []const u8) Anchor {
    const f = ctx.font;
    var r: Anchor = .{};
    switch (u16At(a, 0)) {
        // 格式 2 的轮廓点要 hinting 后的轮廓才有意义，没有 ppem 时和格式 1 一样
        1, 2 => {
            r.x = @as(f32, @floatFromInt(i16At(a, 2))) * f.x_multf;
            r.y = @as(f32, @floatFromInt(i16At(a, 4))) * f.y_multf;
        },
        3 => {
            r.x = @as(f32, @floatFromInt(i16At(a, 2))) * f.x_multf;
            r.y = @as(f32, @floatFromInt(i16At(a, 4))) * f.y_multf;
            if ((f.x_ppem != 0 or f.hasNonzeroCoords()) and u16At(a, 6) != 0) r.x += deviceDeltaF(ctx, c.off16(a, 6), true);
            if ((f.y_ppem != 0 or f.hasNonzeroCoords()) and u16At(a, 8) != 0) r.y += deviceDeltaF(ctx, c.off16(a, 8), false);
        },
        else => {},
    }
    return r;
}

fn roundI32(v: f32) i32 {
    const r = sfnt.roundHalfUp(v);
    if (r >= 2147483647.0) return std.math.maxInt(i32);
    if (r <= -2147483648.0) return std.math.minInt(i32);
    return @intFromFloat(r);
}

// ---- 单个、成对 ----

fn applySingle(ctx: *Context, st: []const u8) Allocator.Error!bool {
    const b = ctx.buf;
    const index = c.coverage(c.off16(st, 2), b.cur(0).codepoint) orelse return false;
    const format = u16At(st, 4);
    switch (u16At(st, 0)) {
        1 => _ = applyValue(ctx, format, st, 6, b.curPos()),
        2 => {
            if (index >= u16At(st, 6)) return false;
            _ = applyValue(ctx, format, st, 8 + index * valueLen(format) * 2, b.curPos());
        },
        else => return false,
    }
    b.idx += 1;
    return true;
}

fn applyPair(ctx: *Context, st: []const u8) Allocator.Error!bool {
    const b = ctx.buf;
    const index = ctx.coverageOf(c.off16(st, 2), b.cur(0).codepoint) orelse return false;
    const f1 = u16At(st, 4);
    const f2 = u16At(st, 6);
    var it = ctx.iter(false);
    it.resetFast(b.idx);
    var unsafe_to: usize = 0;
    if (!it.next(&unsafe_to, 0)) {
        b.unsafeToConcat(b.idx, unsafe_to);
        return false;
    }
    const len1 = valueLen(f1);
    const len2 = valueLen(f2);
    var pos = it.idx;
    var base: []const u8 = st;
    var at: usize = 0;
    switch (u16At(st, 0)) {
        1 => {
            if (index >= u16At(st, 8)) {
                b.unsafeToConcat(b.idx, pos + 1);
                return false;
            }
            const set = c.off16(st, 10 + index * 2);
            const record_size = 2 + (len1 + len2) * 2;
            const second = b.info[pos].codepoint;
            const n: usize = u16At(set, 0);
            var lo: usize = 0;
            var hi: usize = n;
            const found = while (lo < hi) {
                const mid = (lo + hi) / 2;
                const g = u16At(set, 2 + mid * record_size);
                if (second < g) hi = mid else if (second > g) lo = mid + 1 else break mid;
            } else null;
            const r = found orelse {
                b.unsafeToConcat(b.idx, pos + 1);
                return false;
            };
            base = set;
            at = 2 + r * record_size + 2;
        },
        2 => {
            const klass1 = ctx.classOf(c.off16(st, 8), b.cur(0).codepoint);
            const klass2 = ctx.classOf(c.off16(st, 10), b.info[pos].codepoint);
            const count1 = u16At(st, 12);
            const count2 = u16At(st, 14);
            if (klass1 >= count1 or klass2 >= count2) {
                b.unsafeToConcat(b.idx, pos + 1);
                return false;
            }
            at = 16 + (@as(usize, klass1) * count2 + klass2) * (len1 + len2) * 2;
        },
        else => return false,
    }
    const applied_first = len1 != 0 and applyValue(ctx, f1, base, at, b.curPos());
    const applied_second = len2 != 0 and applyValue(ctx, f2, base, at + len1 * 2, &b.pos[pos]);
    if (applied_first or applied_second) b.unsafeToBreak(b.idx, pos + 1) else b.unsafeToConcat(b.idx, pos + 1);
    if (len2 != 0) {
        pos += 1;
        b.unsafeToBreak(b.idx, pos + 1);
    }
    b.idx = pos;
    return true;
}

// ---- 草书连接 ----

fn applyCursive(ctx: *Context, st: []const u8) Allocator.Error!bool {
    if (u16At(st, 0) != 1) return false;
    const b = ctx.buf;
    const cov = c.off16(st, 2);
    const count = u16At(st, 4);
    const entry = entryExit(st, cov, count, b.cur(0).codepoint, 0);
    if (entry.len == 0) return false;
    var it = ctx.iter(false);
    it.resetFast(b.idx);
    var unsafe_from: usize = 0;
    if (!it.prev(&unsafe_from, 0)) {
        b.unsafeToConcatFromOutbuffer(unsafe_from, b.idx + 1);
        return false;
    }
    const exit = entryExit(st, cov, count, b.info[it.idx].codepoint, 2);
    if (exit.len == 0) {
        b.unsafeToConcatFromOutbuffer(it.idx, b.idx + 1);
        return false;
    }
    cursiveAttach(ctx, anchor(ctx, exit), anchor(ctx, entry), it.idx);
    return true;
}

/// 字形的入口（which = 0）或出口（2）锚点；没有是空
fn entryExit(st: []const u8, cov: []const u8, count: u16, g: u32, which: usize) []const u8 {
    const index = c.coverage(cov, g) orelse return &.{};
    if (index >= count) return &.{};
    return c.off16(st, 6 + index * 4 + which);
}

fn cursiveAttach(ctx: *Context, exit: Anchor, entry: Anchor, i: usize) void {
    const b = ctx.buf;
    const j = b.idx;
    b.unsafeToBreak(i, j + 1);
    const pos = b.positions();
    // 主方向
    switch (ctx.direction) {
        .ltr => {
            pos[i].x_advance = roundI32(exit.x) +| pos[i].x_offset;
            const d = roundI32(entry.x) +| pos[j].x_offset;
            pos[j].x_advance -|= d;
            pos[j].x_offset -|= d;
        },
        .rtl => {
            const d = roundI32(exit.x) +| pos[i].x_offset;
            pos[i].x_advance -|= d;
            pos[i].x_offset -|= d;
            pos[j].x_advance = roundI32(entry.x) +| pos[j].x_offset;
        },
        .ttb => {
            pos[i].y_advance = roundI32(exit.y) +| pos[i].y_offset;
            const d = roundI32(entry.y) +| pos[j].y_offset;
            pos[j].y_advance -|= d;
            pos[j].y_offset -|= d;
        },
        .btt => {
            const d = roundI32(exit.y) +| pos[i].y_offset;
            pos[i].y_advance -|= d;
            pos[i].y_offset -|= d;
            pos[j].y_advance = roundI32(entry.y);
        },
        .invalid => {},
    }
    // 交叉方向：子挂到父上（树根留在基线上）；默认右到左时出口那个是子
    var child = i;
    var parent = j;
    var x_offset = roundI32(entry.x - exit.x);
    var y_offset = roundI32(entry.y - exit.y);
    if (ctx.lookup_props & c.LookupFlag.right_to_left == 0) {
        std.mem.swap(usize, &child, &parent);
        x_offset = negSat(x_offset);
        y_offset = negSat(y_offset);
    }
    // 子原来连着别的，把那条旧链反过来接到新父上
    reverseCursiveMinorOffset(pos, child, ctx.direction, parent, 0);
    const chain = @as(isize, @intCast(parent)) - @as(isize, @intCast(child));
    if (chain < std.math.minInt(i16) or chain > std.math.maxInt(i16)) {
        pos[child].attach_chain = 0;
        b.idx += 1;
        return;
    }
    pos[child].attach_chain = @intCast(chain);
    pos[child].attach_type = attach_type_cursive;
    b.scratch.gpos_attachment = true;
    if (ctx.direction.horizontal()) pos[child].y_offset = y_offset else pos[child].x_offset = x_offset;
    // 父原来挂在子上：拆开
    if (pos[parent].attach_chain == -pos[child].attach_chain) {
        pos[parent].attach_chain = 0;
        if (ctx.direction.horizontal()) pos[parent].y_offset = 0 else pos[parent].x_offset = 0;
    }
    b.idx += 1;
}

fn negSat(v: i32) i32 {
    return if (v == std.math.minInt(i32)) std.math.maxInt(i32) else -v;
}

fn reverseCursiveMinorOffset(pos: []GlyphPosition, i: usize, dir: Direction, new_parent: usize, nesting: u32) void {
    if (nesting > apply_mod.max_nesting_level) return;
    const chain = pos[i].attach_chain;
    const kind = pos[i].attach_type;
    if (chain == 0 or kind & attach_type_cursive == 0) return;
    pos[i].attach_chain = 0;
    const j_signed = @as(isize, @intCast(i)) + chain;
    if (j_signed < 0 or j_signed >= pos.len) return;
    const j: usize = @intCast(j_signed);
    if (j == new_parent) return;
    if (chain == std.math.minInt(i16)) return;
    reverseCursiveMinorOffset(pos, j, dir, new_parent, nesting + 1);
    if (dir.horizontal()) pos[j].y_offset = negSat(pos[i].y_offset) else pos[j].x_offset = negSat(pos[i].x_offset);
    pos[j].attach_chain = -chain;
    pos[j].attach_type = kind;
}

// ---- 标记附着 ----

/// 基字的交叉方向偏移：沿草书连接链累加（同 HarfBuzz 的 resolve_cross_offset）。
/// reversed：AAT kerx 在倒过来的缓冲区上调用，链仍是原顺序的
pub fn resolveCrossOffset(b: *Buffer, glyph_pos: usize, dir: Direction, reversed: bool) i32 {
    const pos = b.positions();
    const horizontal = dir.horizontal();
    var p = glyph_pos;
    var offset = if (horizontal) pos[p].y_offset else pos[p].x_offset;
    var count: usize = 0;
    while (count + 1 < pos.len and pos[p].attach_type & attach_type_cursive != 0) : (count += 1) {
        const chain = pos[p].attach_chain;
        if (chain == 0) break;
        const parent = @as(isize, @intCast(p)) + (if (reversed) -@as(isize, chain) else chain);
        if (parent < 0 or parent >= pos.len) break;
        p = @intCast(parent);
        offset +|= if (horizontal) pos[p].y_offset else pos[p].x_offset;
    }
    if (b.max_ops < @as(i64, @intCast(count))) {
        b.successful = false;
        b.max_ops = -1;
        return 0;
    }
    b.max_ops -= @intCast(count);
    return offset;
}

/// 标记数组里当前标记的记录对上 anchors 矩阵（行 row、类 class）的锚点；没有锚点返回 false 让后面的子表试
fn markArrayApply(ctx: *Context, mark_array: []const u8, mark_index: u32, matrix: []const u8, row: u32, class_count: u16, glyph_pos: usize) bool {
    const b = ctx.buf;
    if (mark_index >= u16At(mark_array, 0)) return false;
    const rec = 2 + @as(usize, mark_index) * 4;
    const mark_class = u16At(mark_array, rec);
    const mark_anchor = c.off16(mark_array, rec + 2);
    // 锚点矩阵：行数 + 行 × 类数个偏移
    if (row >= u16At(matrix, 0) or mark_class >= class_count) return false;
    const off = u16At(matrix, 2 + (@as(usize, row) * class_count + mark_class) * 2);
    if (off == 0 or off >= matrix.len) return false;
    const glyph_anchor = matrix[off..];

    b.unsafeToBreak(glyph_pos, b.idx + 1);
    const ma = anchor(ctx, mark_anchor);
    const ga = anchor(ctx, glyph_anchor);
    const base_offset = resolveCrossOffset(b, glyph_pos, ctx.direction, false);
    const mark = b.curPos();
    const chain = @as(isize, @intCast(glyph_pos)) - @as(isize, @intCast(b.idx));
    if (chain < std.math.minInt(i16) or chain > std.math.maxInt(i16)) {
        mark.attach_chain = 0;
        b.idx += 1;
        return true;
    }
    mark.attach_chain = @intCast(chain);
    mark.attach_type = attach_type_mark;
    mark.x_offset = roundI32(ga.x - ma.x);
    mark.y_offset = roundI32(ga.y - ma.y);
    if (ctx.direction.horizontal()) mark.y_offset +|= base_offset else mark.x_offset +|= base_offset;
    b.scratch.gpos_attachment = true;
    b.idx += 1;
    return true;
}

/// 往回找标记要附着的字形（跳过标记）；带缓存，游标往前走时不重复找
fn findBase(ctx: *Context, base_cov: []const u8, comptime accept: fn (b: *const Buffer, idx: usize) bool) ?usize {
    const b = ctx.buf;
    var it = ctx.iter(false);
    it.setLookupProps(c.LookupFlag.ignore_marks);
    if (ctx.last_base_until > b.idx) {
        ctx.last_base_until = 0;
        ctx.last_base = -1;
    }
    var j = b.idx;
    while (j > ctx.last_base_until) : (j -= 1) {
        var m = it.matchInfo(b.info[j - 1], 0);
        if (m == .match) {
            if (!accept(b, j - 1) and c.coverage(base_cov, b.info[j - 1].codepoint) == null) m = .skip;
        }
        if (m != .skip) {
            ctx.last_base = if (m == .match) @intCast(j - 1) else -1;
            break;
        }
    }
    // 上下文查找乱序地嵌套调用时会从头再找：记工作量
    if (!b.charge(b.idx - j)) return null;
    ctx.last_base_until = b.idx;
    if (ctx.last_base == -1) {
        b.unsafeToConcatFromOutbuffer(0, b.idx + 1);
        return null;
    }
    return @intCast(ctx.last_base);
}

/// MarkBasePos 只附着到多重替换拆出来的第一个字形上（但拆出来的序列里遇到标记就停）
fn acceptBase(b: *const Buffer, idx: usize) bool {
    const i = b.info[idx];
    if (!i.multiplied() or i.ligComp() == 0) return true;
    if (idx == 0) return true;
    const p = b.info[idx - 1];
    return p.isMark() or !p.multiplied() or i.ligId() != p.ligId() or i.ligComp() != p.ligComp() + 1;
}

fn acceptLig(b: *const Buffer, idx: usize) bool {
    const i = b.info[idx];
    return !i.multiplied() or i.ligComp() == 0;
}

fn applyMarkBase(ctx: *Context, st: []const u8) Allocator.Error!bool {
    if (u16At(st, 0) != 1) return false;
    const b = ctx.buf;
    const mark_index = c.coverage(c.off16(st, 2), b.cur(0).codepoint) orelse return false;
    const base_cov = c.off16(st, 4);
    const idx = findBase(ctx, base_cov, acceptBase) orelse return false;
    const base_index = c.coverage(base_cov, b.info[idx].codepoint) orelse {
        b.unsafeToConcatFromOutbuffer(idx, b.idx + 1);
        return false;
    };
    return markArrayApply(ctx, c.off16(st, 8), mark_index, c.off16(st, 10), base_index, u16At(st, 6), idx);
}

fn applyMarkLig(ctx: *Context, st: []const u8) Allocator.Error!bool {
    if (u16At(st, 0) != 1) return false;
    const b = ctx.buf;
    const mark_index = c.coverage(c.off16(st, 2), b.cur(0).codepoint) orelse return false;
    const lig_cov = c.off16(st, 4);
    const idx = findBase(ctx, lig_cov, acceptLig) orelse return false;
    const lig_index = c.coverage(lig_cov, b.info[idx].codepoint) orelse {
        b.unsafeToConcatFromOutbuffer(idx, b.idx + 1);
        return false;
    };
    const lig_array = c.off16(st, 10);
    const lig_attach = if (lig_index < u16At(lig_array, 0)) c.off16(lig_array, 2 + lig_index * 2) else &.{};
    const comp_count = u16At(lig_attach, 0);
    if (comp_count == 0) {
        b.unsafeToConcatFromOutbuffer(idx, b.idx + 1);
        return false;
    }
    // 标记和连字是同一个连字编号就附到它记的分量上，否则附到最后一个分量
    const lig_id = b.info[idx].ligId();
    const mark_id = b.cur(0).ligId();
    const mark_comp = b.cur(0).ligComp();
    const comp_index: u32 = if (lig_id != 0 and lig_id == mark_id and mark_comp > 0) @min(comp_count, mark_comp) - 1 else comp_count - 1;
    return markArrayApply(ctx, c.off16(st, 8), mark_index, lig_attach, comp_index, u16At(st, 6), idx);
}

fn applyMarkMark(ctx: *Context, st: []const u8) Allocator.Error!bool {
    if (u16At(st, 0) != 1) return false;
    const b = ctx.buf;
    const mark1_index = c.coverage(c.off16(st, 2), b.cur(0).codepoint) orelse return false;
    // 往回找前一个标记（不忽略标记，但遵守标记过滤）
    var it = ctx.iter(false);
    it.resetFast(b.idx);
    it.setLookupProps(ctx.lookup_props & ~@as(u32, c.LookupFlag.ignore_flags));
    var unsafe_from: usize = 0;
    if (!it.prev(&unsafe_from, 0)) {
        b.unsafeToConcatFromOutbuffer(unsafe_from, b.idx + 1);
        return false;
    }
    const j = it.idx;
    if (!b.info[j].isMark()) {
        b.unsafeToConcatFromOutbuffer(j, b.idx + 1);
        return false;
    }
    const id1 = b.cur(0).ligId();
    const id2 = b.info[j].ligId();
    const comp1 = b.cur(0).ligComp();
    const comp2 = b.info[j].ligComp();
    const good = if (id1 == id2)
        // 同一个基字的标记，或同一个连字分量上的标记
        id1 == 0 or comp1 == comp2
    else
        // 连字编号不同时，其中一个标记本身是连字也算
        (id1 > 0 and comp1 == 0) or (id2 > 0 and comp2 == 0);
    if (!good) {
        b.unsafeToConcatFromOutbuffer(j, b.idx + 1);
        return false;
    }
    const mark2_index = c.coverage(c.off16(st, 4), b.info[j].codepoint) orelse {
        b.unsafeToConcatFromOutbuffer(j, b.idx + 1);
        return false;
    };
    return markArrayApply(ctx, c.off16(st, 8), mark1_index, c.off16(st, 10), mark2_index, u16At(st, 6), j);
}

// ---- 开始和收尾 ----

pub fn positionStart(b: *Buffer) void {
    for (b.positions()) |*p| {
        p.attach_chain = 0;
        p.attach_type = 0;
    }
}

/// 附着的字形累加它附着到的字形的偏移（草书只加交叉方向，标记还要减去中间字形的前进）
pub fn positionFinishOffsets(b: *Buffer) void {
    if (!b.scratch.gpos_attachment) return;
    const pos = b.positions();
    const dir = b.direction;
    if (dir.forward()) {
        var i: usize = 0;
        while (i < pos.len and b.successful) : (i += 1) {
            if (pos[i].attach_chain != 0) propagateAttachmentOffsets(b, pos, i, dir, apply_mod.max_nesting_level);
        }
    } else {
        var i = pos.len;
        while (i > 0 and b.successful) {
            i -= 1;
            if (pos[i].attach_chain != 0) propagateAttachmentOffsets(b, pos, i, dir, apply_mod.max_nesting_level);
        }
    }
}

fn propagateAttachmentOffsets(b: *Buffer, pos: []GlyphPosition, i: usize, dir: Direction, nesting: u32) void {
    const chain = pos[i].attach_chain;
    const kind = pos[i].attach_type;
    pos[i].attach_chain = 0;
    const j_signed = @as(isize, @intCast(i)) + chain;
    if (j_signed < 0 or j_signed >= pos.len) return;
    const j: usize = @intCast(j_signed);
    if (nesting == 0) return;
    if (pos[j].attach_chain != 0) propagateAttachmentOffsets(b, pos, j, dir, nesting - 1);
    if (kind & attach_type_cursive != 0) {
        if (dir.horizontal()) pos[i].y_offset +|= pos[j].y_offset else pos[i].x_offset +|= pos[j].x_offset;
        return;
    }
    if (dir.horizontal()) pos[i].x_offset +|= pos[j].x_offset else pos[i].y_offset +|= pos[j].y_offset;
    if (!b.charge(if (j < i) i - j else j - i)) return;
    if (j < i) {
        // 常见情况：标记在基字后面
        if (dir.forward()) {
            for (j..i) |k| {
                pos[i].x_offset -|= pos[k].x_advance;
                pos[i].y_offset -|= pos[k].y_advance;
            }
        } else {
            for (j + 1..i + 1) |k| {
                pos[i].x_offset +|= pos[k].x_advance;
                pos[i].y_offset +|= pos[k].y_advance;
            }
        }
    } else {
        if (dir.forward()) {
            for (i..j) |k| {
                pos[i].x_offset +|= pos[k].x_advance;
                pos[i].y_offset +|= pos[k].y_advance;
            }
        } else {
            for (i + 1..j + 1) |k| {
                pos[i].x_offset -|= pos[k].x_advance;
                pos[i].y_offset -|= pos[k].y_advance;
            }
        }
    }
}
