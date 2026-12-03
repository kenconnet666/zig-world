//! 韩文整形器（对照 HarfBuzz 的 hb-ot-shaper-hangul.cc）：
//! - 整个音节能预组（字体也有这个字形）就预组，否则完全分解成字母，给初声 / 中声 / 终声分别开 ljmo / vjmo / tjmo；
//! - 方点（U+302E / U+302F）跟在完整音节后面时挪到音节前面（零宽的方点不动，当它是叠印的），没有音节时补虚线圆；
//! - Uniscribe 不给韩文用 calt，有些字体把字母的查找全放在 calt 里：给 calt 单独分配位，只在字母上清掉。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("../shape/tags.zig");
const tag = tags.tag;
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Builder = plan_mod.Builder;
const Font = @import("../shape/font.zig").Font;
const Buffer = @import("../shape/buffer.zig").Buffer;

pub const shaper: plan_mod.Shaper = .{
    .collect_features = collectFeatures,
    .override_features = overrideFeatures,
    .data_create = dataCreate,
    .preprocess_text = preprocessText,
    .setup_masks = setupMasks,
    .normalize = .{ .mode = .none },
    .zero_width_marks = .none,
};

/// 字形的 shaper_aux：0 不开，1..3 是下面三个特性
const features = [3]tags.Tag{ tag("ljmo"), tag("vjmo"), tag("tjmo") };
const ljmo = 1;
const vjmo = 2;
const tjmo = 3;

pub const PlanData = struct {
    masks: [4]u32 = @splat(0),
    calt_mask: u32 = 0,
};

fn collectFeatures(b: *Builder) Allocator.Error!void {
    for (features) |f| try b.addFeature(f, .{}, 1);
}

fn overrideFeatures(b: *Builder) Allocator.Error!void {
    // 非全局的 calt：和前面全局的合并后单独占位、默认仍开
    try b.addFeature(tag("calt"), .{}, 1);
}

fn dataCreate(p: *Plan, _: *const Font) Allocator.Error!void {
    var d: PlanData = .{ .calt_mask = p.oneMask(tag("calt")) };
    for (features, 1..) |f, i| d.masks[i] = p.oneMask(f);
    p.data = .{ .hangul = d };
}

fn setupMasks(p: *const Plan, _: *const Font, buf: *Buffer) void {
    const d = &p.data.hangul;
    for (buf.infos()) |*i| {
        i.mask |= d.masks[@min(i.shaper_aux, 3)];
        if (isL(i.codepoint) or isV(i.codepoint) or isT(i.codepoint)) i.mask &= ~d.calt_mask;
    }
}

// 音节的算法组合 / 分解
const l_base = 0x1100;
const v_base = 0x1161;
const t_base = 0x11A7;
const l_count = 19;
const v_count = 21;
const t_count = 28;
const s_base = 0xAC00;
const n_count = v_count * t_count;
const s_count = l_count * n_count;

fn isCombiningL(u: u32) bool {
    return u >= l_base and u < l_base + l_count;
}
fn isCombiningV(u: u32) bool {
    return u >= v_base and u < v_base + v_count;
}
fn isCombiningT(u: u32) bool {
    return u > t_base and u < t_base + t_count;
}
fn isCombinedS(u: u32) bool {
    return u >= s_base and u < s_base + s_count;
}
fn isL(u: u32) bool {
    return (u >= 0x1100 and u <= 0x115F) or (u >= 0xA960 and u <= 0xA97C);
}
fn isV(u: u32) bool {
    return (u >= 0x1160 and u <= 0x11A7) or (u >= 0xD7B0 and u <= 0xD7C6);
}
fn isT(u: u32) bool {
    return (u >= 0x11A8 and u <= 0x11FF) or (u >= 0xD7CB and u <= 0xD7FB);
}
fn isTone(u: u32) bool {
    return u == 0x302E or u == 0x302F;
}

fn has(font: *const Font, u: u32) bool {
    return font.glyph(@intCast(u)) != null;
}

fn isZeroWidth(font: *const Font, u: u32) bool {
    const g = font.glyph(@intCast(u)) orelse return false;
    return font.hAdvance(g) == 0;
}

fn preprocessText(_: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!void {
    for (buf.infos()) |*i| i.shaper_aux = 0;
    buf.clearOutput();
    // 最近一个音节在输出里的范围（start < end 时有效）
    var start: usize = 0;
    var end: usize = 0;
    const count = buf.len;
    buf.idx = 0;
    while (buf.idx < count and buf.successful) {
        const u = buf.cur(0).codepoint;
        if (isTone(u)) {
            if (start < end and end == buf.out_len) {
                // 方点跟在完整音节后面：挪到前面（零宽的不动）
                buf.unsafeToBreakFromOutbuffer(start, buf.idx);
                try buf.nextGlyph();
                if (!buf.successful) break;
                if (!isZeroWidth(font, u)) {
                    buf.mergeOutClusters(start, end + 1);
                    const out = buf.outInfo();
                    const tone = out[end];
                    std.mem.copyBackwards(@TypeOf(tone), out[start + 1 .. end + 1], out[start..end]);
                    out[start] = tone;
                }
            } else if (!buf.flags.do_not_insert_dotted_circle and has(font, 0x25CC)) {
                // 没有音节做基字：补虚线圆（零宽的方点放在虚线圆后面）
                const zero = isZeroWidth(font, u);
                const chars: [2]u32 = if (zero) .{ 0x25CC, u } else .{ u, 0x25CC };
                try buf.replaceGlyphs(1, 2, &chars);
                if (!buf.successful) break;
                const dc = buf.out_len - @as(usize, if (zero) 2 else 1);
                buf.outInfo()[dc].initUnicodeProps(&buf.scratch);
            } else {
                try buf.nextGlyph();
            }
            start = buf.out_len;
            end = buf.out_len;
            continue;
        }

        // 可能的音节开头，只有后面把 end 设到更后才算数
        start = buf.out_len;
        if (isL(u) and buf.idx + 1 < count) {
            const l = u;
            const v = buf.cur(1).codepoint;
            if (isV(v)) {
                // <L,V> 或 <L,V,T>
                var t: u32 = 0;
                var tindex: u32 = 0;
                if (buf.idx + 2 < count) {
                    t = buf.cur(2).codepoint;
                    if (isT(t)) tindex = t -% t_base else t = 0;
                }
                const len: usize = if (t != 0) 3 else 2;
                buf.unsafeToBreak(buf.idx, buf.idx + len);
                if (isCombiningL(l) and isCombiningV(v) and (t == 0 or isCombiningT(t))) {
                    const s = s_base + (l - l_base) * n_count + (v - v_base) * t_count + tindex;
                    if (has(font, s)) {
                        try buf.replaceGlyphs(len, 1, &.{s});
                        end = start + 1;
                        continue;
                    }
                }
                // 不能预组（古韩文音节，或字体没有）：各字母开对应的特性
                buf.cur(0).shaper_aux = ljmo;
                try buf.nextGlyph();
                buf.cur(0).shaper_aux = vjmo;
                try buf.nextGlyph();
                if (t != 0) {
                    buf.cur(0).shaper_aux = tjmo;
                    try buf.nextGlyph();
                }
                end = start + len;
                if (!buf.successful) break;
                buf.mergeOutGraphemeClusters(start, end);
                continue;
            }
        } else if (isCombinedS(u)) {
            // <LV>、<LVT> 或 <LV,T>
            const s = u;
            const has_glyph = has(font, s);
            const lindex = (s - s_base) / n_count;
            const nindex = (s - s_base) % n_count;
            const vindex = nindex / t_count;
            const tindex = nindex % t_count;
            const next_t = tindex == 0 and buf.idx + 1 < count and isT(buf.cur(1).codepoint);
            if (tindex == 0 and buf.idx + 1 < count and isCombiningT(buf.cur(1).codepoint)) {
                // <LV,T>：试着合成 <LVT>
                const new_s = s + (buf.cur(1).codepoint - t_base);
                if (has(font, new_s)) {
                    try buf.replaceGlyphs(2, 1, &.{new_s});
                    end = start + 1;
                    continue;
                }
                buf.unsafeToBreak(buf.idx, buf.idx + 2);
            }
            // 字体没有这个预组字形，或后面跟着不能合成的 T：分解
            if (!has_glyph or next_t) {
                const decomposed = [3]u32{ l_base + lindex, v_base + vindex, t_base + tindex };
                if (has(font, decomposed[0]) and has(font, decomposed[1]) and (tindex == 0 or has(font, decomposed[2]))) {
                    var s_len: usize = if (tindex != 0) 3 else 2;
                    try buf.replaceGlyphs(1, s_len, &decomposed);
                    // 因为后面的 T 才分解的 LV，把这个 T 也算进音节
                    if (has_glyph and tindex == 0) {
                        try buf.nextGlyph();
                        s_len += 1;
                    }
                    if (!buf.successful) break;
                    end = start + s_len;
                    const out = buf.outInfo();
                    out[start].shaper_aux = ljmo;
                    out[start + 1].shaper_aux = vjmo;
                    if (start + 2 < end) out[start + 2].shaper_aux = tjmo;
                    buf.mergeOutGraphemeClusters(start, end);
                    continue;
                } else if (next_t) {
                    buf.unsafeToBreak(buf.idx, buf.idx + 2);
                }
            }
            // 没分解：跳过它，当一个音节
            if (has_glyph) end = start + 1;
        } else if (u == 0x25CC) {
            // 虚线圆本来就是方点的占位基字
            end = start + 1;
        }
        // 没认出音节时 end <= start，后面的方点不重排
        try buf.nextGlyph();
    }
    _ = try buf.sync();
}
