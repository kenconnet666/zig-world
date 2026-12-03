//! 文字整形：码点 → 字形和位置。做法和阶段见 docs/design/text.md（移植 harfrust 的能力，按我们自己的结构做）。
//!
//!   var font = try shape.Font.init(data, 0);
//!   var buf = shape.Buffer.init(gpa);
//!   defer buf.deinit();
//!   try buf.addSlice(&.{ 'f', 'i' });
//!   buf.guessSegmentProperties();
//!   try shape.shape(&font, &buf, &.{});
//!
//! 流程对照 HarfBuzz 的 hb_ot_shape_internal：整形计划（plan.zig）→ 字符属性 → 虚线圆 → 组簇 → 转到脚本的书写方向 →
//! 镜像 / 竖排替代 → 归一化 → 掩码 → 映射字形 → GSUB 或 morx → 定位（默认前进、GPOS / kerx / kern、trak、标记宽度清零、
//! 附着偏移、回退标记定位）→ 变体选择符和可忽略字符的收尾 → 标志在簇内传播。
const std = @import("std");
const Allocator = std.mem.Allocator;
const unicode = @import("../unicode/root.zig");
const grapheme = @import("../unicode/grapheme.zig");
pub const tags = @import("tags.zig");
pub const Tag = tags.Tag;
const buffer_mod = @import("buffer.zig");
pub const Buffer = buffer_mod.Buffer;
pub const Direction = buffer_mod.Direction;
pub const ClusterLevel = buffer_mod.ClusterLevel;
pub const BufferFlags = buffer_mod.Flags;
const info_mod = @import("info.zig");
pub const GlyphFlags = info_mod.GlyphFlags;
pub const GlyphInfo = info_mod.GlyphInfo;
pub const GlyphPosition = info_mod.GlyphPosition;
const GlyphProps = info_mod.GlyphProps;
pub const Font = @import("font.zig").Font;
pub const Variation = @import("font.zig").Variation;
pub const serialize = @import("serialize.zig");
const normalize = @import("normalize.zig");
pub const plan_mod = @import("plan.zig");
pub const Plan = plan_mod.Plan;
const apply = @import("../layout/apply.zig");
const gpos = @import("../layout/gpos.zig");
const fallback = @import("fallback.zig");
const aat = @import("../aat/root.zig");

/// 一个特性设置：标签、值、作用的簇范围（[start, end)，默认全部）
pub const Feature = struct {
    tag: Tag,
    value: u32 = 1,
    start: u32 = 0,
    end: u32 = std.math.maxInt(u32),
};

/// 解析一个特性字符串（同 hb_feature_from_string）：`kern`、`+kern`、`-kern`、`kern=0`、`aalt=2`、`kern[3:5]=1`、
/// `kern[3]`、CSS 写法 `"liga" 0`、`liga=on`；不合法返回 null
pub fn parseFeature(s: []const u8) ?Feature {
    var p: FeatureParser = .{ .s = s };
    var f: Feature = .{ .tag = 0 };
    p.space();
    if (p.char('-')) f.value = 0 else _ = p.char('+');
    f.tag = p.parseTag() orelse return null;
    p.space();
    if (p.char('[')) {
        const start = p.uint();
        if (start) |v| f.start = v;
        if (p.char(':') or p.char(';')) {
            if (p.uint()) |v| f.end = v;
        } else if (start) |v| f.end = v +% 1;
        if (!p.char(']')) return null;
    }
    p.space();
    const had_equal = p.char('=');
    var had_value = false;
    if (p.uint()) |v| {
        f.value = v;
        had_value = true;
    } else if (p.word("on")) {
        f.value = 1;
        had_value = true;
    } else if (p.word("off")) {
        f.value = 0;
        had_value = true;
    }
    if (had_equal and !had_value) return null;
    p.space();
    return if (p.i == s.len) f else null;
}

/// 解析一个可变轴设置（同 hb_variation_from_string）：`wght=600`、`"wdth" 75`；不合法返回 null
pub fn parseVariation(s: []const u8) ?Variation {
    var p: FeatureParser = .{ .s = s };
    const t = p.parseTag() orelse return null;
    _ = p.char('=');
    p.space();
    const start = p.i;
    while (p.i < s.len and (std.ascii.isDigit(s[p.i]) or s[p.i] == '.' or s[p.i] == '-' or s[p.i] == '+' or s[p.i] == 'e' or s[p.i] == 'E')) p.i += 1;
    const v = std.fmt.parseFloat(f32, s[start..p.i]) catch return null;
    p.space();
    return if (p.i == s.len) .{ .tag = t, .value = v } else null;
}

const FeatureParser = struct {
    s: []const u8,
    i: usize = 0,

    fn space(p: *FeatureParser) void {
        while (p.i < p.s.len and (p.s[p.i] == ' ' or p.s[p.i] == '\t')) p.i += 1;
    }

    fn char(p: *FeatureParser, ch: u8) bool {
        p.space();
        if (p.i < p.s.len and p.s[p.i] == ch) {
            p.i += 1;
            return true;
        }
        return false;
    }

    fn uint(p: *FeatureParser) ?u32 {
        p.space();
        const start = p.i;
        while (p.i < p.s.len and std.ascii.isDigit(p.s[p.i])) p.i += 1;
        if (p.i == start) return null;
        return std.fmt.parseInt(u32, p.s[start..p.i], 10) catch null;
    }

    fn word(p: *FeatureParser, w: []const u8) bool {
        p.space();
        if (!std.mem.startsWith(u8, p.s[p.i..], w)) return false;
        p.i += w.len;
        return true;
    }

    /// 标签：字母数字和下划线，可以加引号（加引号时必须正好 4 个字符）
    fn parseTag(p: *FeatureParser) ?Tag {
        p.space();
        var quote: u8 = 0;
        if (p.i < p.s.len and (p.s[p.i] == '\'' or p.s[p.i] == '"')) {
            quote = p.s[p.i];
            p.i += 1;
        }
        const start = p.i;
        while (p.i < p.s.len and (std.ascii.isAlphanumeric(p.s[p.i]) or p.s[p.i] == '_')) p.i += 1;
        if (p.i == start or p.i - start > 4) return null;
        const t = tags.parse(p.s[start..p.i]);
        if (quote != 0) {
            if (p.i - start != 4 or p.i >= p.s.len or p.s[p.i] != quote) return null;
            p.i += 1;
        }
        return t;
    }
};

test "特性字符串：前缀、范围、值、CSS 写法" {
    const t = std.testing;
    try t.expectEqual(Feature{ .tag = tags.tag("kern") }, parseFeature("kern").?);
    try t.expectEqual(Feature{ .tag = tags.tag("kern"), .value = 0 }, parseFeature("-kern").?);
    try t.expectEqual(Feature{ .tag = tags.tag("aalt"), .value = 2 }, parseFeature("aalt=2").?);
    try t.expectEqual(Feature{ .tag = tags.tag("liga"), .value = 0, .start = 3, .end = 5 }, parseFeature("liga[3:5]=0").?);
    try t.expectEqual(Feature{ .tag = tags.tag("liga"), .start = 3, .end = 4 }, parseFeature("liga[3]").?);
    try t.expectEqual(Feature{ .tag = tags.tag("liga"), .value = 0 }, parseFeature("\"liga\" 0").?);
    try t.expectEqual(Feature{ .tag = tags.tag("cv1 ") }, parseFeature("cv1").?);
    try t.expectEqual(@as(?Feature, null), parseFeature("kern="));
}

/// 整形。features 是调用方的特性设置（叠在默认特性上）。缓冲区的方向没设时按从左到右
pub fn shape(font: *const Font, buf: *Buffer, features: []const Feature) Allocator.Error!void {
    if (buf.direction == .invalid) buf.direction = .ltr;
    var plan = try Plan.init(buf.gpa, font, .{ .direction = buf.direction, .script = buf.script, .language = buf.language }, features);
    defer plan.deinit();
    try shapeWithPlan(&plan, font, buf, features);
}

/// 用现成的计划整形（同一字体、方向、脚本、语言、特性的多次整形可以共用一个计划）
pub fn shapeWithPlan(plan: *const Plan, font: *const Font, buf: *Buffer, features: []const Feature) Allocator.Error!void {
    buf.enter();
    defer buf.leave();
    if (buf.len == 0) return;
    const target = buf.direction;
    var ctx: Context = .{ .plan = plan, .font = font, .buf = buf, .features = features, .target_direction = target };
    try ctx.run();
    buf.direction = target;
}

const Context = struct {
    plan: *const Plan,
    font: *const Font,
    buf: *Buffer,
    features: []const Feature,
    target_direction: Direction,

    fn run(c: *Context) Allocator.Error!void {
        c.setUnicodeProps();
        try c.insertDottedCircle();
        c.formClusters();
        c.ensureNativeDirection();
        if (c.plan.shaper.preprocess_text) |f| try f(c.plan, c.font, c.buf);

        // 替换：默认处理、GSUB
        c.rotateChars();
        try normalize.normalize(c.buf, c.plan, c.font);
        c.setupMasks();
        // 要回退摆放标记时先把组合类换成位置类（还是码点时做）
        if (c.plan.fallback_mark_positioning) fallback.recategorizeMarks(c.buf);
        for (c.buf.infos()) |*i| i.codepoint = i.normalizerGlyph();
        c.substituteStart();
        if (c.plan.apply_morx) {
            try aat.substitute(c.font, c.buf, c.plan.aat_chain_flags);
            if (c.plan.apply_gpos) aat.removeDeletedGlyphs(c.buf);
        } else try apply.applyTable(c.plan, c.font, c.buf, .gsub);

        try c.position();
        if (c.buf.direction.backward()) c.buf.reverse();

        if (c.plan.apply_morx and !c.plan.apply_gpos) aat.removeDeletedGlyphs(c.buf);
        dealWithVariationSelectors(c.buf);
        c.hideDefaultIgnorables();
        if (c.plan.shaper.postprocess_glyphs) |f| try f(c.plan, c.font, c.buf);
        propagateFlags(c.buf);
    }

    /// 掩码：自动分数、整形器的掩码、用户特性的簇范围
    fn setupMasks(c: *Context) void {
        c.setupFractionMasks();
        if (c.plan.shaper.setup_masks) |f| f(c.plan, c.font, c.buf);
        for (c.features) |f| {
            const global = f.start == 0 and f.end == std.math.maxInt(u32);
            if (global or c.plan.isGlobal(f.tag)) continue;
            const ms = c.plan.maskAndShift(f.tag);
            c.buf.setMasks(f.value << ms[1], ms[0], f.start, f.end);
        }
    }

    /// 分数斜线 U+2044 两边的数字：前面的当分子、后面的当分母（从右到左时反过来）
    fn setupFractionMasks(c: *Context) void {
        const b = c.buf;
        const p = c.plan;
        if (!b.scratch.fraction_slash or !p.has_frac) return;
        const pre_mask = if (b.direction.forward()) p.numr_mask | p.frac_mask else p.frac_mask | p.dnom_mask;
        const post_mask = if (b.direction.forward()) p.frac_mask | p.dnom_mask else p.numr_mask | p.frac_mask;
        const items = b.infos();
        var i: usize = 0;
        while (i < items.len) {
            if (items[i].codepoint != 0x2044) {
                i += 1;
                continue;
            }
            var start = i;
            while (start > 0 and items[start - 1].generalCategory() == .Nd) start -= 1;
            var end = i + 1;
            while (end < items.len and items[end].generalCategory() == .Nd) end += 1;
            if (start == i or end == i + 1) {
                if (start == i) b.unsafeToConcat(start, start + 1);
                if (end == i + 1) b.unsafeToConcat(end - 1, end);
                i += 1;
                continue;
            }
            b.unsafeToBreak(start, end);
            for (items[start..i]) |*x| x.mask |= pre_mask;
            items[i].mask |= p.frac_mask;
            for (items[i + 1 .. end]) |*x| x.mask |= post_mask;
            i = end;
        }
    }

    /// GSUB 之前：字形属性取 GDEF 的类别（没有就按一般类别合成），连字属性清零
    fn substituteStart(c: *Context) void {
        for (c.buf.infos()) |*i| {
            i.glyph_props = c.font.gdef.glyphProps(i.codepoint);
            i.lig_props = 0;
        }
        if (c.plan.fallback_glyph_classes) synthesizeGlyphClasses(c.buf);
    }

    /// 每项设全局掩码和 Unicode 属性；顺带实现够用的字素规则（标记、肤色修饰、旗帜对、ZWJ 序列、其他延续符），
    /// 把延续的项标出来，反向整形时不拆开字素
    fn setUnicodeProps(c: *Context) void {
        const b = c.buf;
        const items = b.infos();
        var i: usize = 0;
        while (i < items.len) : (i += 1) {
            const x = &items[i];
            x.mask = c.plan.global_mask;
            x.initUnicodeProps(&b.scratch);
            if (x.codepoint < 0x80) continue;
            switch (x.generalCategory()) {
                .Ll, .Lu, .Lt, .Lo, .Zs => continue,
                else => {},
            }
            const u = x.codepoint;
            if (x.generalCategory() == .Sk and u >= 0x1F3FB and u <= 0x1F3FF) {
                x.setContinuation(&b.scratch); // 肤色修饰
            } else if (i != 0 and u >= 0x1F1E6 and u <= 0x1F1FF) {
                // 区域指示符：两个一对
                const p = items[i - 1];
                if (p.codepoint >= 0x1F1E6 and p.codepoint <= 0x1F1FF and !p.isContinuation()) x.setContinuation(&b.scratch);
            } else if (x.isZwj()) {
                x.setContinuation(&b.scratch);
                if (i + 1 < items.len and grapheme.isExtendedPictographic(@intCast(items[i + 1].codepoint))) {
                    i += 1;
                    items[i].mask = c.plan.global_mask;
                    items[i].initUnicodeProps(&b.scratch);
                    items[i].setContinuation(&b.scratch);
                }
            } else if ((u >= 0xFF9E and u <= 0xFF9F) or (u >= 0xE0020 and u <= 0xE007F)) {
                // Other_Grapheme_Extend 里不是标记的（ZWNJ 除外：分开的簇更细）
                x.setContinuation(&b.scratch);
            } else if (u == 0x2044) {
                b.scratch.fraction_slash = true;
            }
        }
    }

    /// 文本开头就是标记时，前面插一个虚线圆 U+25CC 给它做基字（字体有这个字形时）
    fn insertDottedCircle(c: *Context) Allocator.Error!void {
        const b = c.buf;
        if (b.flags.do_not_insert_dotted_circle or !b.flags.beginning_of_text or b.pre_len != 0) return;
        if (!b.info[0].isUnicodeMark() or c.font.glyph(0x25CC) == null) return;
        b.clearOutput();
        var dotted: GlyphInfo = .{ .codepoint = 0x25CC, .mask = b.info[0].mask, .cluster = b.info[0].cluster };
        dotted.initUnicodeProps(&b.scratch);
        try b.outputInfo(dotted);
        _ = try b.sync();
    }

    fn formClusters(c: *Context) void {
        const b = c.buf;
        if (!b.scratch.continuations) return;
        var start: usize = 0;
        while (start < b.len) {
            const end = b.graphemeEnd(start);
            b.mergeGraphemeClusters(start, end);
            start = end;
        }
    }

    /// 内部按脚本的书写方向整形：要的方向和它相反时按字素反转，定位完再转回来。
    /// 从右到左的脚本里只有数字（或区域指示符）、没有字母的一段，当成从左到右
    fn ensureNativeDirection(c: *Context) void {
        const b = c.buf;
        const dir = b.direction;
        var hor: Direction = if (b.script) |s| Direction.ofScript(s) else .ltr;
        if (hor == .rtl and dir == .ltr) {
            var found_number = false;
            var found_letter = false;
            var found_ri = false;
            for (b.infos()) |i| {
                switch (i.generalCategory()) {
                    .Nd => found_number = true,
                    .Ll, .Lm, .Lo, .Lt, .Lu => {
                        found_letter = true;
                        break;
                    },
                    else => if (i.codepoint >= 0x1F1E6 and i.codepoint <= 0x1F1FF) {
                        found_ri = true;
                    },
                }
            }
            if ((found_number or found_ri) and !found_letter) hor = .ltr;
        }
        if ((dir.horizontal() and dir != hor and hor != .invalid) or (dir.vertical() and dir != .ttb)) {
            b.reverseGraphemes();
            b.direction = dir.reverse();
        }
    }

    /// 从右到左时换镜像字符（字体没有就留给 rtlm 特性）；竖排且字体没有 vert 特性时换竖排形式的标点
    fn rotateChars(c: *Context) void {
        const b = c.buf;
        if (c.target_direction.backward()) {
            for (b.infos()) |*i| {
                if (unicode.mirror(@intCast(i.codepoint))) |m| {
                    if (c.font.glyph(m) != null) {
                        i.codepoint = m;
                        continue;
                    }
                }
                i.mask |= c.plan.rtlm_mask;
            }
        }
        if (c.target_direction.vertical() and !c.plan.has_vert) {
            for (b.infos()) |*i| {
                if (verticalForm(@intCast(i.codepoint))) |v| {
                    if (c.font.glyph(v) != null) i.codepoint = v;
                }
            }
        }
    }

    fn position(c: *Context) Allocator.Error!void {
        const b = c.buf;
        const p = c.plan;
        b.clearPositions();
        if (b.direction.horizontal()) {
            for (b.infos(), b.positions()) |i, *pos| pos.x_advance = c.font.hAdvance(i.codepoint);
        } else {
            for (b.infos(), b.positions()) |i, *pos| {
                pos.y_advance = c.font.vAdvance(i.codepoint);
                const o = c.font.vOrigin(i.codepoint);
                pos.x_offset -|= o.x;
                pos.y_offset -|= o.y;
            }
        }
        if (b.scratch.space_fallback) fallback.spaces(c.font, b);
        // 字体没有 GPOS 时，顺向清零标记宽度时把标记往回挪一个前进，悬在前一个字形上；逆向不挪，反转后就悬在后一个上
        const adjust = p.adjust_mark_positioning_when_zeroing and b.direction.forward();
        gpos.positionStart(b);
        if (p.zero_marks and p.shaper.zero_width_marks == .by_gdef_early) zeroMarkWidthsByGdef(b, adjust);
        if (p.apply_gpos) try apply.applyTable(p, c.font, b, .gpos);
        const ko: aat.KernOptions = .{ .kern_mask = p.kern_mask, .requested_kerning = p.requested_kerning, .apply_gpos = p.apply_gpos };
        if (p.apply_kerx) try aat.position(c.font, b, ko);
        // 回退字距要字体函数给字距对，OpenType 字体没有（同 HarfBuzz 的 hb-ot-font），不做
        if (p.apply_kern) try aat.kern(c.font, b, ko);
        if (p.apply_trak) aat.track(c.font, b);
        if (p.zero_marks and p.shaper.zero_width_marks == .by_gdef_late) zeroMarkWidthsByGdef(b, adjust);
        c.zeroWidthDefaultIgnorables();
        gpos.positionFinishOffsets(b);
        if (p.fallback_mark_positioning) fallback.positionMarks(p, c.font, b, adjust);
    }

    fn zeroWidthDefaultIgnorables(c: *Context) void {
        const b = c.buf;
        if (!b.scratch.default_ignorables or b.flags.preserve_default_ignorables or b.flags.remove_default_ignorables) return;
        const horizontal = b.direction.horizontal();
        for (b.infos(), b.positions()) |i, *p| {
            if (!i.isDefaultIgnorable()) continue;
            p.x_advance = 0;
            p.y_advance = 0;
            if (horizontal) p.x_offset = 0 else p.y_offset = 0;
        }
    }

    /// 默认可忽略字符：换成不可见字形（默认用空格的）；没有或要求去掉时从结果里删掉
    fn hideDefaultIgnorables(c: *Context) void {
        const b = c.buf;
        if (!b.scratch.default_ignorables or b.flags.preserve_default_ignorables) return;
        if (!b.flags.remove_default_ignorables) {
            if (b.invisible orelse c.font.glyph(' ')) |invisible| {
                for (b.infos()) |*i| {
                    if (i.isDefaultIgnorable()) i.codepoint = invisible;
                }
                return;
            }
        }
        b.deleteGlyphsInplace(GlyphInfo.isDefaultIgnorable);
    }
};

fn synthesizeGlyphClasses(b: *Buffer) void {
    for (b.infos()) |*i| {
        // 默认可忽略字符不当标记（蒙古文自由变体选择符、CGJ 在 Uniscribe 里也不是标记）
        i.glyph_props = if (i.generalCategory() != .Mn or i.isDefaultIgnorable()) GlyphProps.base_glyph else GlyphProps.mark;
    }
}

fn zeroMarkWidthsByGdef(b: *Buffer, adjust_offsets: bool) void {
    for (b.infos(), b.positions()) |i, *p| {
        if (!i.isMark()) continue;
        if (adjust_offsets) {
            p.x_offset -|= p.x_advance;
            p.y_offset -|= p.y_advance;
        }
        p.x_advance = 0;
        p.y_advance = 0;
    }
}

/// 留给 GSUB 的变体选择符没被用掉：设了 not_found_variation_selector 就换成它、宽度清零
fn dealWithVariationSelectors(b: *Buffer) void {
    if (!b.scratch.variation_selector_fallback) return;
    const nf = b.not_found_variation_selector orelse return;
    for (b.infos(), b.positions()) |*i, *p| {
        if (!i.isVariationSelector()) continue;
        i.codepoint = nf;
        p.* = .{};
        i.setVariationSelector(false);
    }
}

/// 簇级的字形标志传到簇里每个字形上（并清掉掩码里的特性位）。要产出“可插入 tatweel”时，不可断开的地方不能插，能插的地方也不可断开
fn propagateFlags(b: *Buffer) void {
    var and_mask = GlyphFlags.defined;
    if (!b.flags.produce_unsafe_to_concat) and_mask &= ~GlyphFlags.unsafe_to_concat;
    var start: usize = 0;
    while (start < b.len) {
        const end = b.clusterEnd(start);
        const items = b.info[start..end];
        var mask: u32 = 0;
        for (items) |i| mask |= i.mask;
        if (b.flags.produce_safe_to_insert_tatweel) {
            mask &= GlyphFlags.defined;
            if (mask & GlyphFlags.unsafe_to_break != 0) mask &= ~GlyphFlags.safe_to_insert_tatweel;
            if (mask & GlyphFlags.safe_to_insert_tatweel != 0) mask |= GlyphFlags.unsafe_to_break | GlyphFlags.unsafe_to_concat;
        }
        mask &= and_mask;
        for (items) |*i| i.mask = mask;
        start = end;
    }
}

/// 竖排时的标点替代字符（CJK 兼容形式）
fn verticalForm(cp: u21) ?u21 {
    return switch (cp) {
        0x2013 => 0xFE32,
        0x2014 => 0xFE31,
        0x2025 => 0xFE30,
        0x2026 => 0xFE19,
        0x3001 => 0xFE11,
        0x3002 => 0xFE12,
        0x3008 => 0xFE3F,
        0x3009 => 0xFE40,
        0x300A => 0xFE3D,
        0x300B => 0xFE3E,
        0x300C => 0xFE41,
        0x300D => 0xFE42,
        0x300E => 0xFE43,
        0x300F => 0xFE44,
        0x3010 => 0xFE3B,
        0x3011 => 0xFE3C,
        0x3014 => 0xFE39,
        0x3015 => 0xFE3A,
        0x3016 => 0xFE17,
        0x3017 => 0xFE18,
        0xFE4F => 0xFE34,
        0xFF01 => 0xFE15,
        0xFF08 => 0xFE35,
        0xFF09 => 0xFE36,
        0xFF0C => 0xFE10,
        0xFF1A => 0xFE13,
        0xFF1B => 0xFE14,
        0xFF1F => 0xFE16,
        0xFF3B => 0xFE47,
        0xFF3D => 0xFE48,
        0xFF3F => 0xFE33,
        0xFF5B => 0xFE37,
        0xFF5D => 0xFE38,
        else => null,
    };
}

test {
    _ = tags;
    _ = info_mod;
    _ = buffer_mod;
    _ = normalize;
    _ = plan_mod;
    _ = fallback;
    _ = @import("ot_tags.zig");
}
