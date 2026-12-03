//! 高棉文整形器，对照 HarfBuzz 的 hb-ot-shaper-khmer.cc：
//! - 字符类别和印度系共用 indic_data（高棉的元音符号按位置分成 VPre / VAbv / VBlw / VPst，Robatic / Xgroup / Ygroup 是专用类别）；
//! - 切音节（正则同 hb-ot-shaper-khmer-machine.rl）后就重排：Coeng + Ro 移到音节最前并开 pref、其后的开 cfar，
//!   左侧元音部件移到最前；基本特性之间不停顿（同 Uniscribe）；
//! - 规范要求 clig、不用 liga。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("../shape/tags.zig");
const tag = tags.tag;
const unicode = @import("../unicode/root.zig");
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Builder = plan_mod.Builder;
const FeatureFlags = plan_mod.FeatureFlags;
const Font = @import("../shape/font.zig").Font;
const Buffer = @import("../shape/buffer.zig").Buffer;
const GlyphInfo = @import("../shape/info.zig").GlyphInfo;
const syllables = @import("syllables.zig");
const indic = @import("indic.zig");

pub const shaper: plan_mod.Shaper = .{
    .collect_features = collectFeatures,
    .override_features = overrideFeatures,
    .data_create = dataCreate,
    .setup_masks = setupMasks,
    .normalize = .{ .mode = .composed_diacritics_no_short_circuit, .decompose = decompose, .compose = compose },
    .zero_width_marks = .none,
    .fallback_position = false,
};

/// 类别（编号同 hb-ot-shaper-khmer-machine.rl，和印度系同名的同号；H 是规范里的 Coeng）
const Category = enum(u8) {
    C = 1, V = 2, H = 4, ZWNJ = 5, ZWJ = 6, PLACEHOLDER = 10, DOTTEDCIRCLE = 11, Ra = 15,
    VAbv = 20, VBlw = 21, VPre = 22, VPst = 23, Robatic = 25, Xgroup = 26, Ygroup = 27,
    _,
};

/// 音节类型（other 是 HarfBuzz 的 non_khmer_cluster）
const Kind = enum(u8) { consonant, broken, other, joiner_run };

const machine = syllables.Machine(Category, Kind,
    \\c = (C | Ra | V);
    \\cn = c ((ZWJ | ZWNJ)? Robatic)?;
    \\joiner = (ZWJ | ZWNJ);
    \\xgroup = (joiner* Xgroup)*;
    \\ygroup = Ygroup*;
    \\# 这套语法是从 Uniscribe 允许的序列里实测出来的
    \\matra_group = VPre? xgroup VBlw? xgroup (joiner? VAbv)? xgroup VPst?;
    \\syllable_tail = xgroup matra_group xgroup (H c)? ygroup;
    \\broken_cluster = Robatic? (H cn)* (H | syllable_tail);
    \\consonant_syllable = (cn | PLACEHOLDER | DOTTEDCIRCLE) broken_cluster;
    \\joiner_run = joiner joiner+;
, &.{
    .{ "consonant_syllable", .consonant },
    .{ "broken_cluster", .broken },
    .{ "joiner_run", .joiner_run },
    .{ "any", .other },
});

const joiners: FeatureFlags = .{ .manual_zwnj = true, .manual_zwj = true, .per_syllable = true };
const global_joiners: FeatureFlags = .{ .global = true, .manual_zwnj = true, .manual_zwj = true };
/// 前 5 个是基本特性（重排后一起应用），后 4 个在不再需要音节后应用
const features = [_]struct { tags.Tag, FeatureFlags }{
    .{ tag("pref"), joiners },        .{ tag("blwf"), joiners },        .{ tag("abvf"), joiners },        .{ tag("pstf"), joiners },
    .{ tag("cfar"), joiners },        .{ tag("pres"), global_joiners }, .{ tag("abvs"), global_joiners }, .{ tag("blws"), global_joiners },
    .{ tag("psts"), global_joiners },
};
const pref = 0;
const blwf = 1;
const abvf = 2;
const pstf = 3;
const cfar = 4;
const basic_features = 5;

pub const PlanData = struct { masks: [features.len]u32 };

fn collectFeatures(b: *Builder) Allocator.Error!void {
    // 在任何查找之前切音节、重排
    try b.addPause(.gsub, setupSyllables);
    try b.addPause(.gsub, reorder);
    // 实测 Uniscribe 在基本特性之间不停顿（harfbuzz#974）
    try b.enableFeature(tag("locl"), .{ .per_syllable = true }, 1);
    try b.enableFeature(tag("ccmp"), .{ .per_syllable = true }, 1);
    for (features[0..basic_features]) |f| try b.addFeature(f[0], f[1], 1);
    // 不再需要音节（harfbuzz#3531）
    try b.addPause(.gsub, null);
    for (features[basic_features..]) |f| try b.addFeature(f[0], f[1], 1);
}

fn overrideFeatures(b: *Builder) Allocator.Error!void {
    // 高棉文规范把 clig 列为必需的整形特性
    try b.enableFeature(tag("clig"), .{}, 1);
    try b.disableFeature(tag("liga"));
}

fn dataCreate(p: *Plan, _: *const Font) Allocator.Error!void {
    var d: PlanData = undefined;
    for (features, &d.masks) |f, *m| m.* = if (f[1].global) 0 else p.oneMask(f[0]);
    p.data = .{ .khmer = d };
}

fn setupMasks(_: *const Plan, _: *const Font, buf: *Buffer) void {
    // 掩码要等切完音节才能定，这里只记类别
    for (buf.infos()) |*i| i.shaper_category = indic.properties(i.codepoint)[0];
}

fn decompose(_: *const Plan, _: *const Font, ab: u21) ?unicode.Decomposition {
    return switch (ab) {
        // 没有 Unicode 分解的拆分元音：前面部分都是 U+17C1
        0x17BE, 0x17BF, 0x17C0, 0x17C4, 0x17C5 => .{ .a = 0x17C1, .b = ab },
        else => unicode.decompose(ab),
    };
}

fn compose(_: *const Plan, _: *const Font, a: u21, b: u21) ?u21 {
    // 不把拆开的元音符号重新组合
    if (unicode.isMark(unicode.generalCategory(a))) return null;
    return unicode.compose(a, b);
}

fn cat(i: GlyphInfo) Category {
    return @enumFromInt(i.shaper_category);
}

fn setupSyllables(_: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    syllables.setup(machine, Kind, buf);
    return false;
}

fn reorder(p: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!bool {
    const ret = try syllables.insertDottedCircles(font, buf, .{
        .broken_kind = @intFromEnum(Kind.broken),
        .category = @intFromEnum(Category.DOTTEDCIRCLE),
    });
    var it = syllables.iterate(buf);
    while (it.next()) |r| {
        // 破碎音节已经补了虚线圆，和辅音音节一样处理
        switch (buf.info[r.start].syllable & 0x0F) {
            @intFromEnum(Kind.consonant), @intFromEnum(Kind.broken) => reorderSyllable(p, buf, r.start, r.end),
            else => {},
        }
    }
    return ret;
}

fn reorderSyllable(p: *const Plan, buf: *Buffer, start: usize, end: usize) void {
    const d = &p.data.khmer;
    const info = buf.info;
    // 基字之后的开 blwf / abvf / pstf
    const post = d.masks[blwf] | d.masks[abvf] | d.masks[pstf];
    for (info[start + 1 .. end]) |*x| x.mask |= post;

    var num_coengs: usize = 0;
    var i = start + 1;
    while (i < end) : (i += 1) {
        if (cat(info[i]) == .H and num_coengs < 2 and i + 1 < end) {
            // Coeng + 辅音 / 独立元音（下标不到两个）按后面字符的下标类型处理；
            // 类型 2（Coeng + Ro）：移到基字前并开 pref
            num_coengs += 1;
            if (cat(info[i + 1]) == .Ra) {
                info[i].mask |= d.masks[pref];
                info[i + 1].mask |= d.masks[pref];
                buf.mergeClusters(start, i + 2);
                const t0 = info[i];
                const t1 = info[i + 1];
                std.mem.copyBackwards(GlyphInfo, info[start + 2 .. i + 2], info[start..i]);
                info[start] = t0;
                info[start + 1] = t1;
                // 后面的开 cfar，让微软的高棉字体分得清 U+1784,U+17D2,U+179A,U+17D2,U+1782 和 U+1784,U+17D2,U+1782,U+17D2,U+179A
                if (d.masks[cfar] != 0) {
                    for (info[i + 2 .. end]) |*x| x.mask |= d.masks[cfar];
                }
                num_coengs = 2;
            }
        } else if (cat(info[i]) == .VPre) {
            // 左侧元音部件移到最前
            buf.mergeClusters(start, i + 1);
            const t = info[i];
            std.mem.copyBackwards(GlyphInfo, info[start + 1 .. i + 1], info[start..i]);
            info[start] = t;
        }
    }
}
