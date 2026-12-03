//! AAT（苹果高级排版）表共用的部分，对照 HarfBuzz 的 hb-aat-layout-common.hh：
//! - 查找表（格式 0 / 2 / 4 / 6 / 8 / 10：字形 → 值）；
//! - 状态表：morx / kerx 是扩展形式（32 位偏移、查找表当类表、状态按序号），mort / 苹果 kern 是旧形式
//!   （16 位偏移、字节类表、状态按字节偏移，可以是负的）；
//! - 状态机驱动：逐字形取类、查转移、交给子表做动作，算不可断开标志；
//! - 应用上下文：替换 / 插入 / 删除字形时顺带更新 GDEF 字形属性（删除的字形先标记、最后一起移除）。
//! 表都在字体映射的字节上容错地读（越界读出 0）。
const std = @import("std");
const c = @import("../layout/common.zig");
const Buffer = @import("../shape/buffer.zig").Buffer;
const GlyphInfo = @import("../shape/info.zig").GlyphInfo;
const Font = @import("../shape/font.zig").Font;

pub const u8At = c.u8At;
pub const u16At = c.u16At;
pub const i16At = c.i16At;
pub const u32At = c.u32At;

/// 从 d 的 o 处起的切片（越界是空）
pub fn from(d: []const u8, o: usize) []const u8 {
    return if (o <= d.len) d[o..] else &.{};
}

/// 删掉的字形用这个字形号占位
pub const deleted_glyph = 0xFFFF;

// ---- 查找表 ----

/// 查找表里字形对应的值（值宽 size 字节，格式 10 自带宽度）；没有返回 null
pub fn lookup(t: []const u8, glyph: u32, num_glyphs: u32, comptime size: usize) ?u32 {
    switch (u16At(t, 0)) {
        0 => {
            if (glyph >= num_glyphs) return null;
            return readValue(t, 2 + glyph * size, size);
        },
        2 => {
            // 段：last、first、值
            const unit = binSearch(t, glyph, 2, true) orelse return null;
            return readValue(t, unit + 4, size);
        },
        4 => {
            // 段：last、first、值数组的偏移（从查找表开头算）
            const unit = binSearch(t, glyph, 2, true) orelse return null;
            const first = u16At(t, unit + 2);
            return readValue(t, @as(usize, u16At(t, unit + 4)) + (glyph - first) * size, size);
        },
        6 => {
            // 单个：字形、值
            const unit = binSearch(t, glyph, 1, false) orelse return null;
            return readValue(t, unit + 2, size);
        },
        8 => {
            const first = u16At(t, 2);
            const count = u16At(t, 4);
            if (glyph < first or glyph - first >= count) return null;
            return readValue(t, 6 + (glyph - first) * size, size);
        },
        10 => {
            const value_size = u16At(t, 2);
            const first = u16At(t, 4);
            const count = u16At(t, 6);
            if (glyph < first or glyph - first >= count) return 0;
            var v: u32 = 0;
            const at = 8 + (glyph - first) * value_size;
            for (0..value_size) |k| v = (v << 8) | u8At(t, at + k);
            return v;
        },
        else => return null,
    }
}

fn readValue(t: []const u8, o: usize, comptime size: usize) ?u32 {
    if (o + size > t.len) return null;
    return switch (size) {
        2 => u16At(t, o),
        4 => u32At(t, o),
        else => @compileError("lookup value size"),
    };
}

/// VarSizedBinSearchArray：头（unitSize、nUnits…）在 2，单元从 12 起；最后一个单元全是 0xFFFF 时是结束标记、不算。
/// segment：单元是 (last, first, …)，否则是 (glyph, …)。返回命中单元在 t 里的位置
fn binSearch(t: []const u8, glyph: u32, comptime termination_words: usize, comptime segment: bool) ?usize {
    const unit_size: usize = u16At(t, 2);
    var n: usize = u16At(t, 4);
    if (unit_size == 0 or n == 0) return null;
    const base = 12;
    // 结束标记
    const last_unit = base + (n - 1) * unit_size;
    var term = true;
    for (0..termination_words) |k| if (u16At(t, last_unit + k * 2) != 0xFFFF) {
        term = false;
    };
    if (term) n -= 1;
    var lo: usize = 0;
    var hi: usize = n;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const at = base + mid * unit_size;
        if (segment) {
            const last = u16At(t, at);
            const first = u16At(t, at + 2);
            if (glyph < first) hi = mid else if (glyph > last) lo = mid + 1 else return at;
        } else {
            const g = u16At(t, at);
            if (glyph < g) hi = mid else if (glyph > g) lo = mid + 1 else return at;
        }
    }
    return null;
}

// ---- 状态表 ----

/// 预定义的类
pub const class_end_of_text = 0;
pub const class_out_of_bounds = 1;
pub const class_deleted_glyph = 2;

pub const start_of_text = 0;

/// 一个转移：新状态、标志、子表自己的附加数据
pub const Entry = struct {
    new_state: u16,
    flags: u16,
    data: []const u8,

    pub fn u16Data(e: Entry, i: usize) u16 {
        return u16At(e.data, i * 2);
    }
};

/// 状态表。extended：morx / kerx 的形式；否则是 mort / 苹果 kern 的形式。extra 是转移附加数据的字节数
pub fn StateTable(comptime extended: bool) type {
    return struct {
        const Self = @This();
        /// 状态表头开始的数据（偏移都从这里算）
        t: []const u8,
        n_classes: u32,
        class_table: []const u8,
        states_off: u32,
        entries_off: u32,
        entry_size: u32,

        pub fn init(t: []const u8, extra: u32) Self {
            if (extended) return .{
                .t = t,
                .n_classes = u32At(t, 0),
                .class_table = from(t, u32At(t, 4)),
                .states_off = u32At(t, 8),
                .entries_off = u32At(t, 12),
                .entry_size = 4 + extra,
            };
            return .{
                .t = t,
                .n_classes = u16At(t, 0),
                .class_table = from(t, u16At(t, 2)),
                .states_off = u16At(t, 4),
                .entries_off = u16At(t, 6),
                .entry_size = 4 + extra,
            };
        }

        /// 头的字节数（子表自己的字段接在后面）
        pub const header_size = if (extended) 16 else 8;

        pub fn class(s: *const Self, glyph: u32, num_glyphs: u32) u32 {
            if (glyph == deleted_glyph) return class_deleted_glyph;
            if (extended) return lookup(s.class_table, glyph, num_glyphs, 2) orelse class_out_of_bounds;
            // ClassTable：firstGlyph、个数、每个字形一个字节
            const first = u16At(s.class_table, 0);
            const count = u16At(s.class_table, 2);
            const i = glyph -% first;
            if (glyph < first or i >= count) return class_out_of_bounds;
            return u8At(s.class_table, 4 + i);
        }

        pub fn entry(s: *const Self, state: i32, class_in: u32) Entry {
            const n: i64 = s.n_classes;
            const klass: i64 = if (class_in >= s.n_classes) class_out_of_bounds else class_in;
            // 旧形式的状态可以是负的（苹果 kern 用 stateArray 偏移记初始状态）
            const cell = @as(i64, s.states_off) + (@as(i64, state) * n + klass) * (if (extended) 2 else 1);
            const index: u32 = if (cell < 0) 0 else if (extended) u16At(s.t, @intCast(cell)) else u8At(s.t, @intCast(cell));
            const at = @as(usize, s.entries_off) + @as(usize, index) * s.entry_size;
            return .{ .new_state = u16At(s.t, at), .flags = u16At(s.t, at + 2), .data = from(s.t, at + 4)[0..@min(s.entry_size - 4, from(s.t, at + 4).len)] };
        }

        pub fn newState(s: *const Self, ns: u16) i32 {
            if (extended) return ns;
            if (s.n_classes == 0) return 0;
            return @intCast(@divTrunc(@as(i64, ns) - @as(i64, s.states_off), @as(i64, s.n_classes)));
        }
    };
}

// ---- 应用上下文 ----

/// 一段簇范围里开着的子表标志（用户特性只作用在部分文字上时分段）
pub const RangeFlags = struct {
    flags: u32,
    cluster_first: u32,
    cluster_last: u32,
};

pub const Context = struct {
    buf: *Buffer,
    font: *const Font,
    num_glyphs: u32,
    has_glyph_classes: bool,
    /// 当前链的各段标志（只有一段时调用方已经检查过）
    range_flags: []const RangeFlags = &.{},
    subtable_flags: u32 = 0,
    buffer_is_reversed: bool = false,
    // kerx / kern 用：计划里 kern（竖排 vkrn）特性的掩码、有没有要求字距、是不是同时跑 GPOS
    kern_mask: u32 = 0,
    requested_kerning: bool = false,
    apply_gpos: bool = false,

    pub fn init(buf: *Buffer, font: *const Font) Context {
        return .{ .buf = buf, .font = font, .num_glyphs = font.num_glyphs, .has_glyph_classes = font.gdef.hasGlyphClasses() };
    }

    pub fn reverseBuffer(ac: *Context) void {
        ac.buf.reverse();
        ac.buffer_is_reversed = !ac.buffer_is_reversed;
    }

    fn setProps(ac: *Context, i: *GlyphInfo, glyph: u32) void {
        if (glyph == deleted_glyph) {
            ac.buf.scratch.aat_has_deleted = true;
            i.setAatDeleted();
        } else if (ac.has_glyph_classes) {
            i.glyph_props = ac.font.gdef.glyphProps(glyph);
        }
    }

    /// 输出一串字形（插入）；到了结尾时属性拷前一个
    pub fn outputGlyphs(ac: *Context, glyphs: []const u8, count: usize) !void {
        const b = ac.buf;
        for (0..count) |k| {
            const g: u32 = u16At(glyphs, k * 2);
            const at_end = b.idx == b.len;
            if (at_end) try b.outputGlyph(g);
            if (!b.successful) return;
            const info = if (at_end) b.prev() else b.cur(0);
            ac.setProps(info, g);
            if (!at_end) try b.outputGlyph(g);
        }
    }

    pub fn replaceGlyph(ac: *Context, glyph: u32) !void {
        ac.setProps(ac.buf.cur(0), glyph);
        try ac.buf.replaceGlyph(glyph);
    }

    pub fn deleteGlyph(ac: *Context) !void {
        ac.buf.scratch.aat_has_deleted = true;
        ac.buf.cur(0).setAatDeleted();
        try ac.buf.replaceGlyph(deleted_glyph);
    }

    pub fn replaceGlyphInplace(ac: *Context, i: usize, glyph: u32) void {
        const info = &ac.buf.info[i];
        info.codepoint = glyph;
        ac.setProps(info, glyph);
    }

    /// 簇所在段的标志里有没有当前子表的
    pub fn rangeEnabled(ac: *const Context, cluster: u32) bool {
        for (ac.range_flags) |r| {
            if (cluster >= r.cluster_first and cluster <= r.cluster_last) return r.flags & ac.subtable_flags != 0;
        }
        return false;
    }
};

/// 去掉 morx 标成已删除的字形
pub fn removeDeletedGlyphs(buf: *Buffer) void {
    if (!buf.scratch.aat_has_deleted) return;
    buf.deleteGlyphsInplace(struct {
        fn f(i: GlyphInfo) bool {
            return i.isAatDeleted();
        }
    }.f);
}

// ---- 状态机驱动 ----

pub const dont_advance = 0x4000;

/// 跑一遍状态机（同 HarfBuzz 的 StateTableDriver::drive）。Machine 是 StateTable(…)；
/// ctx 要有 `in_place: bool`（常量）、`isActionable(Entry) bool`、`transition(*Context, Entry) !void`
pub fn drive(machine: anytype, ctx: anytype, ac: *Context) !void {
    const Ctx = @TypeOf(ctx.*);
    const b = ac.buf;
    if (!Ctx.in_place) b.clearOutput();
    var state: i32 = start_of_text;
    const multi_range = ac.range_flags.len > 1;
    const start_safe_eot = !ctx.isActionable(machine.entry(start_of_text, class_end_of_text));
    b.idx = 0;
    var klass: u32 = 0;
    var have_class = false;
    while (b.successful) {
        if (!have_class) klass = if (b.idx < b.len) machine.class(b.cur(0).codepoint, ac.num_glyphs) else class_end_of_text;
        have_class = false;
        const e = machine.entry(state, klass);
        const next_state = machine.newState(e.new_state);
        const advances = e.flags & dont_advance == 0;
        const not_actionable = !ctx.isActionable(e);

        if (multi_range) {
            const enabled = if (b.idx < b.len) ac.rangeEnabled(b.cur(0).cluster) else ac.rangeEnabled(if (b.len > 0) b.info[b.len - 1].cluster else 0);
            if (!enabled) {
                if (b.idx == b.len) break;
                state = start_of_text;
                try b.nextGlyph();
                continue;
            }
        } else if (state == start_of_text and next_state == start_of_text and start_safe_eot and not_actionable and advances) {
            // 从起始状态到起始状态、没有动作、前进：同一个类连着走
            const old = klass;
            while (true) {
                try ctx.transition(ac, e);
                if (b.idx == b.len or !b.successful) break;
                try b.nextGlyph();
                klass = if (b.idx < b.len) machine.class(b.cur(0).codepoint, ac.num_glyphs) else class_end_of_text;
                if (klass != old) break;
            }
            if (b.idx == b.len or !b.successful) break;
            have_class = true;
            continue;
        }

        // 能不能在当前字形前断开（同 HarfBuzz 的三条件）
        const safe = blk: {
            if (!not_actionable) break :blk false;
            const cond2 = state == start_of_text or
                (!advances and next_state == start_of_text) or
                blk2: {
                    const would = machine.entry(start_of_text, klass);
                    break :blk2 !ctx.isActionable(would) and next_state == machine.newState(would.new_state) and
                        (e.flags & dont_advance) == (would.flags & dont_advance);
                };
            if (!cond2) break :blk false;
            break :blk !ctx.isActionable(machine.entry(state, class_end_of_text));
        };
        if (!safe and b.backtrackLen() > 0 and b.idx < b.len) b.unsafeToBreakFromOutbuffer(b.backtrackLen() - 1, b.idx + 1);

        try ctx.transition(ac, e);
        state = next_state;
        if (b.idx == b.len) break;
        if (advances) {
            try b.nextGlyph();
        } else {
            if (b.max_ops <= 0) {
                // 一直不前进、工作量用完：整形失败（和 OpenType 查找用完预算时一样）
                b.successful = false;
                break;
            }
            b.max_ops -= 1;
        }
    }
    if (!Ctx.in_place) _ = try b.sync();
}
