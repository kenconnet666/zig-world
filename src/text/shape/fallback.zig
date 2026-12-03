//! 字体缺东西时的回退定位（对照 HarfBuzz 的 hb-ot-shape-fallback.cc）：
//! - 空格：字体没有某个 Unicode 空格时用普通空格的字形，这里按空格的种类定宽（em 的几分之一、数字宽、标点宽……）；
//! - 标记：字体没有 GPOS 时按组合类把标记摆到基字的上 / 下 / 左 / 右（用墨水范围），先把组合类按字符细分（重新归类）。
const std = @import("std");
const Buffer = @import("buffer.zig").Buffer;
const Direction = @import("buffer.zig").Direction;
const font_mod = @import("font.zig");
const Font = font_mod.Font;
const Extents = font_mod.Extents;
const info_mod = @import("info.zig");
const GlyphInfo = info_mod.GlyphInfo;
const Plan = @import("plan.zig").Plan;

/// Unicode 组合类里表示位置的值
const Class = struct {
    const attached_below_left = 200;
    const attached_below = 202;
    const attached_above = 214;
    const attached_above_right = 216;
    const below_left = 218;
    const below = 220;
    const below_right = 222;
    const above_left = 228;
    const above = 230;
    const above_right = 232;
    const double_below = 233;
    const double_above = 234;
};

/// 把（修改过的）组合类换成表示位置的类：希伯来、阿拉伯、泰、老挝、藏文的固定位置类各有去处
fn recategorize(u: u32, klass_in: u8) u8 {
    var klass = klass_in;
    if (klass >= 200) return klass;
    if (u & ~@as(u32, 0xFF) == 0x0E00) {
        if (klass == 0) {
            switch (u) {
                0x0E31, 0x0E34, 0x0E35, 0x0E36, 0x0E37, 0x0E47, 0x0E4C, 0x0E4D, 0x0E4E => klass = Class.above_right,
                0x0EB1, 0x0EB4, 0x0EB5, 0x0EB6, 0x0EB7, 0x0EBB, 0x0ECC, 0x0ECD => klass = Class.above,
                0x0EBC => klass = Class.below,
                else => {},
            }
        } else if (u == 0x0E3A) klass = Class.below_right; // 泰文的 virama 在右下
    }
    return switch (klass) {
        // 希伯来（值是修改过的组合类）
        22, 15, 16, 17, 23, 18, 19, 20, 21, 24, 25 => Class.below,
        13 => Class.attached_above, // rafe
        10 => Class.above_right, // shin dot
        11, 14 => Class.above_left, // sin dot、holam
        26 => Class.above, // point varika
        // 阿拉伯、叙利亚
        28, 29, 31, 32, 27, 34, 35, 36 => Class.above,
        30, 33 => Class.below,
        // 泰
        3 => Class.below_right,
        107 => Class.above_right,
        // 老挝
        118 => Class.below,
        122 => Class.above,
        // 藏文
        129 => Class.below,
        132 => Class.above,
        131 => Class.below,
        else => klass,
    };
}

/// 映射字形之前：非间距标记的组合类改成位置类
pub fn recategorizeMarks(buf: *Buffer) void {
    for (buf.infos()) |*i| {
        if (i.generalCategory() != .Mn) continue;
        i.setModifiedCombiningClass(recategorize(i.codepoint, i.modifiedCombiningClass()));
    }
}

fn zeroMarkAdvances(buf: *Buffer, start: usize, end: usize, adjust: bool) void {
    for (buf.info[start..end], buf.pos[start..end]) |i, *p| {
        if (i.generalCategory() != .Mn) continue;
        if (adjust) {
            p.x_offset -|= p.x_advance;
            p.y_offset -|= p.y_advance;
        }
        p.x_advance = 0;
        p.y_advance = 0;
    }
}

fn clampI32(v: i64) i32 {
    return @intCast(std.math.clamp(v, std.math.minInt(i32), std.math.maxInt(i32)));
}

/// 按组合类把标记 i 摆到 base（会随摆放更新：同类的下一个标记接着往外摆）
fn positionMark(font: *const Font, buf: *Buffer, base: *Extents, i: usize, klass: u8) void {
    const mark = font.extents(buf.info[i].codepoint) orelse return;
    const y_gap = @divTrunc(font.y_scale, 16);
    const pos = &buf.pos[i];
    pos.x_offset = 0;
    pos.y_offset = 0;
    const bx: i64 = base.x_bearing;
    const bw: i64 = base.width;
    // 横向：没有专门位置的居中
    switch (klass) {
        Class.double_below, Class.double_above => if (buf.direction == .ltr) {
            pos.x_offset = clampI32(bx + bw - @divTrunc(mark.width, 2) - mark.x_bearing);
        } else if (buf.direction == .rtl) {
            pos.x_offset = clampI32(bx - @divTrunc(mark.width, 2) - mark.x_bearing);
        } else {
            pos.x_offset = clampI32(bx + @divTrunc(bw - mark.width, 2) - mark.x_bearing);
        },
        Class.attached_below_left, Class.below_left, Class.above_left => pos.x_offset = base.x_bearing -| mark.x_bearing,
        Class.attached_above_right, Class.below_right, Class.above_right => pos.x_offset = clampI32(bx + bw - mark.width - mark.x_bearing),
        else => pos.x_offset = clampI32(bx + @divTrunc(bw - mark.width, 2) - mark.x_bearing),
    }
    // 纵向
    switch (klass) {
        Class.double_below, Class.below_left, Class.below, Class.below_right, Class.attached_below_left, Class.attached_below => {
            if (klass != Class.attached_below_left and klass != Class.attached_below) base.height -|= y_gap;
            pos.y_offset = clampI32(@as(i64, base.y_bearing) + base.height - mark.y_bearing);
            // 下面的标记不往上挪
            if ((y_gap > 0) == (pos.y_offset > 0)) {
                base.height -|= pos.y_offset;
                pos.y_offset = 0;
            }
            base.height +|= mark.height;
        },
        Class.double_above, Class.above_left, Class.above, Class.above_right, Class.attached_above, Class.attached_above_right => {
            if (klass != Class.attached_above and klass != Class.attached_above_right) {
                base.y_bearing +|= y_gap;
                base.height -|= y_gap;
            }
            pos.y_offset = clampI32(@as(i64, base.y_bearing) - mark.y_bearing - mark.height);
            // 上面的标记不往下挪太多
            if ((y_gap > 0) != (pos.y_offset > 0)) {
                const correction = -@divTrunc(pos.y_offset, 2);
                base.y_bearing +|= correction;
                base.height -|= correction;
                pos.y_offset +|= correction;
            }
            base.y_bearing -|= mark.height;
            base.height +|= mark.height;
        },
        else => {},
    }
}

fn positionAroundBase(plan: *const Plan, font: *const Font, buf: *Buffer, base: usize, end: usize, adjust: bool) void {
    buf.unsafeToBreak(base, end);
    var base_extents = font.extents(buf.info[base].codepoint) orelse {
        // 量不到范围：只把标记宽度清零
        zeroMarkAdvances(buf, base + 1, end, adjust);
        return;
    };
    base_extents.y_bearing +|= buf.pos[base].y_offset;
    // 横向用前进宽度（也适用于没有墨水的字形）
    base_extents.x_bearing = buf.pos[base].x_offset;
    base_extents.width = font.hAdvance(buf.info[base].codepoint);

    const lig_id = buf.info[base].ligId();
    const num_comps: i32 = buf.info[base].ligNumComps();
    var x_offset: i32 = 0;
    var y_offset: i32 = 0;
    if (buf.direction.forward()) {
        x_offset = negSat(buf.pos[base].x_advance);
        y_offset = negSat(buf.pos[base].y_advance);
    }
    var horiz_dir: Direction = .invalid;
    var component_extents = base_extents;
    var last_comp: i32 = -1;
    var last_class: u8 = 255;
    var cluster_extents = base_extents;
    var i = base + 1;
    while (i < end) : (i += 1) {
        const info = buf.info[i];
        const klass = info.modifiedCombiningClass();
        if (klass == 0) {
            if (buf.direction.forward()) {
                x_offset -|= buf.pos[i].x_advance;
                y_offset -|= buf.pos[i].y_advance;
            } else {
                x_offset +|= buf.pos[i].x_advance;
                y_offset +|= buf.pos[i].y_advance;
            }
            continue;
        }
        if (num_comps > 1) {
            var comp: i32 = @as(i32, info.ligComp()) - 1;
            // 附到最后一个分量的情况
            if (lig_id == 0 or lig_id != info.ligId() or comp >= num_comps) comp = num_comps - 1;
            if (last_comp != comp) {
                last_comp = comp;
                last_class = 255;
                component_extents = base_extents;
                if (horiz_dir == .invalid) {
                    horiz_dir = if (plan.direction.horizontal()) plan.direction else if (plan.script) |s| Direction.ofScript(s) else .ltr;
                }
                const cw: i64 = component_extents.width;
                if (horiz_dir == .ltr) {
                    component_extents.x_bearing = clampI32(@as(i64, component_extents.x_bearing) + @divTrunc(@as(i64, comp) * cw, num_comps));
                } else {
                    component_extents.x_bearing = clampI32(@as(i64, component_extents.x_bearing) + @divTrunc(@as(i64, num_comps - 1 - comp) * cw, num_comps));
                }
                component_extents.width = @divTrunc(component_extents.width, num_comps);
            }
        }
        if (last_class != klass) {
            last_class = klass;
            cluster_extents = component_extents;
        }
        positionMark(font, buf, &cluster_extents, i, klass);
        const p = &buf.pos[i];
        p.x_advance = 0;
        p.y_advance = 0;
        p.x_offset +|= x_offset;
        p.y_offset +|= y_offset;
    }
}

fn negSat(v: i32) i32 {
    return if (v == std.math.minInt(i32)) std.math.maxInt(i32) else -v;
}

fn skippedInCluster(i: GlyphInfo) bool {
    return i.isHidden() or i.isDefaultIgnorable();
}

fn positionCluster(plan: *const Plan, font: *const Font, buf: *Buffer, start: usize, end: usize, adjust: bool) void {
    if (end - start < 2) return;
    var i = start;
    while (i < end) : (i += 1) {
        if (buf.info[i].isUnicodeMark()) continue;
        // 基字后面的标记（跳过隐藏和可忽略的）
        var j = i + 1;
        while (j < end) : (j += 1) {
            if (skippedInCluster(buf.info[j])) continue;
            if (!buf.info[j].isUnicodeMark()) break;
        }
        positionAroundBase(plan, font, buf, i, j, adjust);
        i = j - 1;
    }
}

/// 没有 GPOS 时按组合类摆放标记
pub fn positionMarks(plan: *const Plan, font: *const Font, buf: *Buffer, adjust: bool) void {
    var start: usize = 0;
    var i: usize = 1;
    while (i < buf.len) : (i += 1) {
        const info = buf.info[i];
        if (!info.isUnicodeMark() and !skippedInCluster(info)) {
            positionCluster(plan, font, buf, start, i, adjust);
            start = i;
        }
    }
    positionCluster(plan, font, buf, start, buf.len, adjust);
}

/// 用普通空格字形代替的各种空格按种类定宽
pub fn spaces(font: *const Font, buf: *Buffer) void {
    const horizontal = buf.direction.horizontal();
    for (buf.infos(), buf.positions()) |i, *p| {
        if (!i.isUnicodeSpace() or i.ligated()) continue;
        // 字体连 ASCII 空格都没有、用了不可见字形：给 1/4 em
        if (buf.invisible) |inv| if (i.codepoint == inv) {
            if (horizontal) p.x_advance = @divTrunc(font.x_scale, 4) else p.y_advance = -@as(i32, @intCast(@divTrunc(@as(i64, font.y_scale), 4)));
        };
        const kind = i.spaceFallback();
        switch (kind) {
            .em, .em_2, .em_3, .em_4, .em_5, .em_6, .em_16 => {
                const n: i64 = @intFromEnum(kind);
                if (horizontal) p.x_advance = @intCast(@divTrunc(@as(i64, font.x_scale) + @divTrunc(n, 2), n)) else p.y_advance = -@as(i32, @intCast(@divTrunc(@as(i64, font.y_scale) + @divTrunc(n, 2), n)));
            },
            .em_4_18 => if (horizontal) {
                p.x_advance = @intCast(@divTrunc(@as(i64, font.x_scale) * 4, 18));
            } else {
                p.y_advance = -@as(i32, @intCast(@divTrunc(@as(i64, font.y_scale) * 4, 18)));
            },
            .figure => {
                var d: u21 = '0';
                while (d <= '9') : (d += 1) if (font.glyph(d)) |g| {
                    if (horizontal) p.x_advance = font.hAdvance(g) else p.y_advance = font.vAdvance(g);
                    break;
                };
            },
            .punctuation => if (font.glyph('.') orelse font.glyph(',')) |g| {
                if (horizontal) p.x_advance = font.hAdvance(g) else p.y_advance = font.vAdvance(g);
            },
            .narrow => if (horizontal) {
                p.x_advance = @divTrunc(p.x_advance, 2);
            } else {
                p.y_advance = @divTrunc(p.y_advance, 2);
            },
            else => {},
        }
    }
}
