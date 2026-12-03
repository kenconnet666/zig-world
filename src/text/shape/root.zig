//! 文字整形：码点 → 字形和位置。做法和阶段见 docs/design/text.md（移植 harfrust 的能力，按我们自己的结构做）。
//!
//!   var font = try shape.Font.init(data, 0);
//!   var buf = shape.Buffer.init(gpa);
//!   defer buf.deinit();
//!   try buf.addSlice(&.{ 'f', 'i' });
//!   buf.guessSegmentProperties();
//!   try shape.shape(&font, &buf, &.{});
//!
//! 流程对照 HarfBuzz 的 hb_ot_shape_internal：字符属性 → 虚线圆 → 组簇 → 转到脚本的书写方向 →
//! 镜像 / 竖排替代 → 归一化 → 掩码 → 映射字形 → GSUB → 定位（默认前进、GPOS、标记宽度清零）→ 变体选择符和可忽略字符的收尾 → 标志在簇内传播。
//! 还没做的：特性规划和掩码、GDEF / GSUB / GPOS、空格回退的定位、竖排前进、各整形器（见 text.md 的阶段）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const unicode = @import("../unicode.zig");
const grapheme = @import("../grapheme.zig");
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
pub const serialize = @import("serialize.zig");
const normalize = @import("normalize.zig");

/// 一个特性设置：标签、值、作用的簇范围（[start, end)，默认全部）
pub const Feature = struct {
    tag: Tag,
    value: u32 = 1,
    start: u32 = 0,
    end: u32 = std.math.maxInt(u32),
};

/// 整形。features 是调用方的特性设置（叠在默认特性上）。缓冲区的方向没设时按从左到右
pub fn shape(font: *const Font, buf: *Buffer, features: []const Feature) Allocator.Error!void {
    _ = features;
    if (buf.direction == .invalid) buf.direction = .ltr;
    buf.enter();
    defer buf.leave();
    if (buf.len == 0) return;
    const target = buf.direction;
    var ctx: Context = .{ .font = font, .buf = buf, .target_direction = target };
    try ctx.run();
    buf.direction = target;
}

const Context = struct {
    font: *const Font,
    buf: *Buffer,
    target_direction: Direction,
    /// 全局特性的掩码、镜像特性 rtlm 的掩码（特性规划接入后由计划给出）
    global_mask: u32 = 0,
    rtlm_mask: u32 = 0,
    has_vert: bool = false,

    fn run(c: *Context) Allocator.Error!void {
        c.setUnicodeProps();
        try c.insertDottedCircle();
        c.formClusters();
        c.ensureNativeDirection();

        // 替换前的默认处理
        c.rotateChars();
        try normalize.normalize(c.buf, c.font, &.{});
        for (c.buf.infos()) |*i| i.codepoint = i.normalizerGlyph();
        // 还没有 GDEF：按一般类别合成字形类别
        synthesizeGlyphClasses(c.buf);

        c.position();

        dealWithVariationSelectors(c.buf);
        c.hideDefaultIgnorables();
        propagateFlags(c.buf);
    }

    /// 每项设全局掩码和 Unicode 属性；顺带实现够用的字素规则（标记、肤色修饰、旗帜对、ZWJ 序列、其他延续符），
    /// 把延续的项标出来，反向整形时不拆开字素
    fn setUnicodeProps(c: *Context) void {
        const b = c.buf;
        const items = b.infos();
        var i: usize = 0;
        while (i < items.len) : (i += 1) {
            const x = &items[i];
            x.mask = c.global_mask;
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
                    items[i].mask = c.global_mask;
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
                i.mask |= c.rtlm_mask;
            }
        }
        if (c.target_direction.vertical() and !c.has_vert) {
            for (b.infos()) |*i| {
                if (verticalForm(@intCast(i.codepoint))) |v| {
                    if (c.font.glyph(v) != null) i.codepoint = v;
                }
            }
        }
    }

    fn position(c: *Context) void {
        const b = c.buf;
        b.clearPositions();
        if (b.direction.horizontal()) {
            for (b.infos(), b.positions()) |i, *p| p.x_advance = c.font.hAdvance(i.codepoint);
        }
        // 没有 GPOS 时标记宽度清零；顺向时把标记往回挪一个前进，悬在前一个字形上
        zeroMarkWidthsByGdef(b, b.direction.forward());
        c.zeroWidthDefaultIgnorables();
        if (b.direction.backward()) b.reverse();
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
}
