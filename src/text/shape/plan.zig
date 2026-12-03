//! 整形计划：按字体、脚本、语言、方向和用户特性算出要应用哪些特性、每个特性占掩码的哪几位、
//! GSUB / GPOS 各阶段按顺序应用哪些查找，以及定位由谁负责（GPOS、kern 表或回退）。
//! 对照 HarfBuzz 的 hb-ot-map.cc（特性合并、位分配、阶段）和 hb-ot-shape.cc（收集特性、计划的各项开关）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("tags.zig");
const Tag = tags.Tag;
const tag = tags.tag;
const Buffer = @import("buffer.zig").Buffer;
const Direction = @import("buffer.zig").Direction;
const Font = @import("font.zig").Font;
const normalize = @import("normalize.zig");
const layout = @import("../layout/common.zig");
const GlyphFlags = @import("info.zig").GlyphFlags;
const ot_tags = @import("ot_tags.zig");
const shapers = @import("../shapers/root.zig");
const aat = @import("../aat/root.zig");
const accel = @import("../layout/accel.zig");

pub const max_bits = 8;
pub const max_value: u32 = (1 << max_bits) - 1;

pub const Table = enum(u1) { gsub, gpos };

/// 特性的标志（同 HarfBuzz 的 hb_ot_map_feature_flags_t）
pub const FeatureFlags = packed struct(u8) {
    /// 作用在全部字符上（值是 1 时不单独分配位，用全局位）
    global: bool = false,
    /// 字体没有也分配位（有回退实现，如 kern）
    has_fallback: bool = false,
    /// 匹配上下文时不跳过 ZWNJ
    manual_zwnj: bool = false,
    /// 匹配输入时不跳过 ZWJ
    manual_zwj: bool = false,
    /// 语言系统里没有时在整个特性列表里找
    global_search: bool = false,
    /// AlternateSubst 随机选
    random: bool = false,
    /// 查找只在音节内匹配
    per_syllable: bool = false,
    _pad: u1 = 0,

    pub const manual_joiners: FeatureFlags = .{ .manual_zwnj = true, .manual_zwj = true };
};

/// 一个阶段结束后调用的函数（整形器用来在特性之间重排、改掩码）；返回是否可能引入了新字形
pub const PauseFn = *const fn (plan: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!bool;

pub const ZeroWidthMarks = enum { none, by_gdef_early, by_gdef_late };

/// 整形器（默认、阿拉伯、印度系……）能定制的部分（同 HarfBuzz 的 hb_ot_shaper_t）
pub const Shaper = struct {
    collect_features: ?*const fn (b: *Builder) Allocator.Error!void = null,
    override_features: ?*const fn (b: *Builder) Allocator.Error!void = null,
    preprocess_text: ?*const fn (plan: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!void = null,
    postprocess_glyphs: ?*const fn (plan: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!void = null,
    setup_masks: ?*const fn (plan: *const Plan, font: *const Font, buf: *Buffer) void = null,
    /// 计划编译完后建整形器自己的数据（放在 plan.data，计划释放时一起释放）
    data_create: ?*const fn (plan: *Plan, font: *const Font) Allocator.Error!void = null,
    normalize: normalize.Hooks = .{},
    /// 不是 0 时，只有 GPOS 选中的脚本标签是它才用 GPOS，否则走回退定位
    gpos_tag: Tag = 0,
    zero_width_marks: ZeroWidthMarks = .by_gdef_late,
    fallback_position: bool = true,
};

pub const default_shaper: Shaper = .{};

/// 用 morx 时代替复杂整形器：和默认的一样，只是不清零标记宽度、不回退定位（harfbuzz#1528）
pub const dumber_shaper: Shaper = .{ .zero_width_marks = .none, .fallback_position = false };

pub const LookupMap = struct {
    index: u16,
    mask: u32,
    auto_zwnj: bool = true,
    auto_zwj: bool = true,
    random: bool = false,
    per_syllable: bool = false,
    feature_tag: Tag = tag("    "),
};

pub const FeatureMap = struct {
    tag: Tag,
    index: [2]u16,
    stage: [2]u16,
    shift: u5,
    mask: u32,
    /// 值为 1 时的掩码
    one_mask: u32,
    needs_fallback: bool,
    is_global: bool,
    auto_zwnj: bool,
    auto_zwj: bool,
    random: bool,
    per_syllable: bool,
};

pub const Stage = struct {
    /// 到这个阶段为止的查找个数（累计）
    last_lookup: usize,
    pause: ?PauseFn,
};

pub const Plan = struct {
    gpa: Allocator,
    shaper: *const Shaper,
    direction: Direction,
    script: ?Tag,
    features: std.ArrayList(FeatureMap) = .empty,
    lookups: [2]std.ArrayList(LookupMap) = .{ .empty, .empty },
    /// 和 lookups 一一对应的加速数据（展开的子表和覆盖摘要）
    accels: [2][]accel.Lookup = .{ &.{}, &.{} },
    stages: [2]std.ArrayList(Stage) = .{ .empty, .empty },
    global_mask: u32 = 0,
    chosen_script: [2]Tag = .{ 0, 0 },
    found_script: [2]bool = .{ false, false },
    /// 特性变体选中的记录（GSUB / GPOS）
    variations: [2]?u32 = .{ null, null },
    /// 整形器的数据
    data: shapers.Data = .none,
    /// 用 morx / mort 代替 GSUB（字体有 morx，且横排或没有 GSUB，harfbuzz#2124）
    apply_morx: bool = false,
    /// morx 各条链按簇范围的子表标志
    aat_chain_flags: [][]aat.RangeFlags = &.{},

    frac_mask: u32 = 0,
    numr_mask: u32 = 0,
    dnom_mask: u32 = 0,
    has_frac: bool = false,
    rtlm_mask: u32 = 0,
    has_vert: bool = false,
    kern_mask: u32 = 0,
    requested_kerning: bool = false,

    fallback_glyph_classes: bool = false,
    apply_gpos: bool = false,
    apply_kerx: bool = false,
    apply_kern: bool = false,
    apply_trak: bool = false,
    apply_fallback_kern: bool = false,
    zero_marks: bool = false,
    has_gpos_mark: bool = false,
    adjust_mark_positioning_when_zeroing: bool = false,
    fallback_mark_positioning: bool = false,

    pub const Props = struct {
        direction: Direction,
        script: ?Tag = null,
        language: ?[]const u8 = null,
    };

    pub fn init(gpa: Allocator, font: *const Font, props: Props, user_features: anytype) Allocator.Error!Plan {
        var b: Builder = .{ .gpa = gpa, .font = font, .props = props };
        defer b.deinit();
        b.selectLangSys();
        const apply_morx = font.aat.hasSubstitution() and (props.direction.horizontal() or !font.gsub.present());
        var shaper = shapers.categorize(props.script, props.direction, b.chosen_script[0]);
        if (apply_morx and shaper != &default_shaper) shaper = &dumber_shaper;
        b.shaper = shaper;
        try collectFeatures(&b, user_features);
        var plan: Plan = .{ .gpa = gpa, .shaper = shaper, .direction = props.direction, .script = props.script, .apply_morx = apply_morx };
        errdefer plan.deinit();
        try b.compile(&plan);
        // 每个查找的加速数据（展开扩展、覆盖摘要）
        inline for (.{ Table.gsub, Table.gpos }, .{ accel.Table.gsub, accel.Table.gpos }) |t, at| {
            const maps = plan.lookups[@intFromEnum(t)].items;
            const list = try gpa.alloc(accel.Lookup, maps.len);
            @memset(list, .{});
            plan.accels[@intFromEnum(t)] = list;
            const lt = if (t == .gsub) font.gsub else font.gpos;
            for (maps, list) |m, *a| a.* = try accel.build(gpa, at, lt.lookup(m.index));
        }
        if (apply_morx) plan.aat_chain_flags = try aat.compileMap(gpa, font.aat, props.language, user_features);
        plan.decide(font, b.shaper);
        if (shaper.data_create) |f| try f(&plan, font);
        return plan;
    }

    pub fn deinit(p: *Plan) void {
        p.features.deinit(p.gpa);
        for (&p.lookups) |*l| l.deinit(p.gpa);
        for (p.accels) |list| {
            for (list) |*a| a.deinit(p.gpa);
            p.gpa.free(list);
        }
        for (&p.stages) |*s| s.deinit(p.gpa);
        p.data.deinit(p.gpa);
        if (p.apply_morx) aat.map.free(p.gpa, p.aat_chain_flags);
    }

    fn find(p: *const Plan, t: Tag) ?*const FeatureMap {
        const i = std.sort.binarySearch(FeatureMap, p.features.items, t, struct {
            fn cmp(k: Tag, f: FeatureMap) std.math.Order {
                return std.math.order(k, f.tag);
            }
        }.cmp) orelse return null;
        return &p.features.items[i];
    }

    pub fn mask(p: *const Plan, t: Tag) u32 {
        return if (p.find(t)) |f| f.mask else 0;
    }

    pub fn maskAndShift(p: *const Plan, t: Tag) struct { u32, u5 } {
        return if (p.find(t)) |f| .{ f.mask, f.shift } else .{ 0, 0 };
    }

    pub fn isGlobal(p: *const Plan, t: Tag) bool {
        return if (p.find(t)) |f| f.is_global else false;
    }

    pub fn oneMask(p: *const Plan, t: Tag) u32 {
        return if (p.find(t)) |f| f.one_mask else 0;
    }

    pub fn needsFallback(p: *const Plan, t: Tag) bool {
        return if (p.find(t)) |f| f.needs_fallback else false;
    }

    /// 特性所在的阶段（配 stageLookups 用）
    pub fn featureStage(p: *const Plan, table: Table, t: Tag) ?usize {
        return if (p.find(t)) |f| f.stage[@intFromEnum(table)] else null;
    }

    pub fn featureIndex(p: *const Plan, table: Table, t: Tag) u16 {
        return if (p.find(t)) |f| f.index[@intFromEnum(table)] else layout.not_found;
    }

    /// 第 stage 个阶段的查找
    pub fn stageLookups(p: *const Plan, table: Table, stage: usize) []const LookupMap {
        const st = p.stages[@intFromEnum(table)].items;
        const all = p.lookups[@intFromEnum(table)].items;
        const start = if (stage == 0) 0 else st[stage - 1].last_lookup;
        const end = if (stage < st.len) st[stage].last_lookup else all.len;
        return all[start..end];
    }

    /// 定位由谁负责（GPOS、kerx、kern 表或回退）、标记怎么处理（同 hb_ot_shape_planner_t::compile 的后半段）
    fn decide(p: *Plan, font: *const Font, shaper: *const Shaper) void {
        p.frac_mask = p.oneMask(tag("frac"));
        p.numr_mask = p.oneMask(tag("numr"));
        p.dnom_mask = p.oneMask(tag("dnom"));
        p.has_frac = p.frac_mask != 0 or (p.numr_mask != 0 and p.dnom_mask != 0);
        p.rtlm_mask = p.oneMask(tag("rtlm"));
        p.has_vert = p.oneMask(tag("vert")) != 0;
        const kern_tag = if (p.direction.horizontal()) tag("kern") else tag("vkrn");
        p.kern_mask = p.mask(kern_tag);
        p.requested_kerning = p.kern_mask != 0;
        const disable_gpos = shaper.gpos_tag != 0 and shaper.gpos_tag != p.chosen_script[1];
        p.fallback_glyph_classes = !font.gdef.hasGlyphClasses();
        const has_kerx = font.aat.hasPositioning();
        const has_gsub = !p.apply_morx and font.gsub.present();
        const has_gpos = !disable_gpos and font.gpos.present();
        p.apply_gpos = has_gpos;
        // 有 GSUB 时 GPOS 优先于 kerx（harfbuzz#3008）
        if (has_kerx and !(has_gsub and has_gpos)) {
            p.apply_kerx = true;
            p.apply_gpos = false;
        }
        const has_gpos_kern = p.featureIndex(.gpos, kern_tag) != layout.not_found;
        const needs_kerning = !has_gpos_kern or !p.apply_gpos;
        if (needs_kerning and has_kerx) p.apply_kerx = true;
        // 不是所有整形器都用旧的 kern 表
        if (needs_kerning and !p.apply_kerx and font.aat.hasKerning()) p.apply_kern = shaper.fallback_position;
        p.apply_fallback_kern = shaper.fallback_position and !(p.apply_gpos or p.apply_kerx or p.apply_kern);
        const script_zero_marks = shaper.zero_width_marks != .none;
        p.zero_marks = script_zero_marks and (!p.apply_kerx or p.apply_gpos) and (!p.apply_kern or !font.aat.hasMachineKerning());
        p.has_gpos_mark = p.apply_gpos and p.oneMask(tag("mark")) != 0;
        p.adjust_mark_positioning_when_zeroing = !p.apply_gpos and !p.apply_kerx and (!p.apply_kern or !font.aat.hasCrossKerning());
        p.fallback_mark_positioning = p.adjust_mark_positioning_when_zeroing and shaper.fallback_position;
        // 用 morx 时不调整标记位置：苹果彩色表情拼序列时不指望这一步（harfbuzz#2967）
        if (p.apply_morx) p.adjust_mark_positioning_when_zeroing = false;
        // “现代字体”（有 STAT 表）默认应用 trak
        p.apply_trak = font.aat.hasTracking() and font.aat.has_stat;
    }
};

const FeatureInfo = struct {
    tag: Tag,
    seq: u32,
    max_value: u32,
    flags: FeatureFlags,
    default_value: u32,
    stage: [2]u16,
};

const StageInfo = struct { index: u16, pause: ?PauseFn };

/// 收集特性用的构建器（整形器的 collect_features 拿到它）
pub const Builder = struct {
    gpa: Allocator,
    font: *const Font,
    props: Plan.Props,
    shaper: *const Shaper = &default_shaper,
    feature_infos: std.ArrayList(FeatureInfo) = .empty,
    stages: [2]std.ArrayList(StageInfo) = .{ .empty, .empty },
    current_stage: [2]u16 = .{ 0, 0 },
    script_index: [2]u16 = .{ layout.not_found, layout.not_found },
    language_index: [2]u16 = .{ layout.not_found, layout.not_found },
    chosen_script: [2]Tag = .{ 0, 0 },
    found_script: [2]bool = .{ false, false },

    fn deinit(b: *Builder) void {
        b.feature_infos.deinit(b.gpa);
        for (&b.stages) |*s| s.deinit(b.gpa);
    }

    fn table(b: *const Builder, t: usize) layout.LayoutTable {
        return if (t == 0) b.font.gsub else b.font.gpos;
    }

    pub fn addFeature(b: *Builder, t: Tag, flags: FeatureFlags, value: u32) Allocator.Error!void {
        if (t == 0) return;
        try b.feature_infos.append(b.gpa, .{
            .tag = t,
            .seq = @intCast(b.feature_infos.items.len + 1),
            .max_value = value,
            .flags = flags,
            .default_value = if (flags.global) value else 0,
            .stage = b.current_stage,
        });
    }

    pub fn enableFeature(b: *Builder, t: Tag, flags: FeatureFlags, value: u32) Allocator.Error!void {
        var f = flags;
        f.global = true;
        try b.addFeature(t, f, value);
    }

    pub fn disableFeature(b: *Builder, t: Tag) Allocator.Error!void {
        try b.addFeature(t, .{ .global = true }, 0);
    }

    pub fn addPause(b: *Builder, which: Table, pause: ?PauseFn) Allocator.Error!void {
        const t = @intFromEnum(which);
        try b.stages[t].append(b.gpa, .{ .index = b.current_stage[t], .pause = pause });
        b.current_stage[t] += 1;
    }

    /// 字体在选中的语言系统里有没有这个特性
    pub fn hasFeature(b: *const Builder, t: Tag) bool {
        for (0..2) |ti| {
            const tb = b.table(ti);
            const ls = tb.script(b.script_index[ti]).langSys(b.language_index[ti]);
            for (0..ls.featureCount()) |i| if (tb.featureTag(ls.featureIndex(i)) == t) return true;
        }
        return false;
    }

    /// 选脚本和语言系统（同 hb_ot_shape_langsys_t::init）
    fn selectLangSys(b: *Builder) void {
        const ot = ot_tags.fromScriptAndLanguage(b.props.script, b.props.language);
        for (0..2) |ti| {
            const tb = b.table(ti);
            const r = selectScript(tb, ot.scripts[0..ot.script_count]);
            b.script_index[ti] = r.index;
            b.chosen_script[ti] = r.tag;
            b.found_script[ti] = r.found;
            const s = tb.script(r.index);
            b.language_index[ti] = for (ot.languages[0..ot.language_count]) |lt| {
                if (s.findLangSys(lt)) |i| break i;
            } else s.findLangSys(tag("dflt")) orelse layout.not_found;
        }
    }

    /// 合并重复的特性、分配掩码位、按阶段收集查找（同 hb_ot_map_builder_t::compile）
    fn compile(b: *Builder, p: *Plan) Allocator.Error!void {
        const global_shift: u5 = 31;
        const global_bit: u32 = 1 << global_shift;
        p.global_mask = global_bit;
        p.chosen_script = b.chosen_script;
        p.found_script = b.found_script;
        for (0..2) |ti| p.variations[ti] = b.table(ti).findVariation(b.vars());

        var required_index: [2]u16 = undefined;
        var required_tag: [2]Tag = undefined;
        var required_stage: [2]u16 = .{ 0, 0 };
        for (0..2) |ti| {
            const tb = b.table(ti);
            required_index[ti] = tb.script(b.script_index[ti]).langSys(b.language_index[ti]).requiredFeature();
            required_tag[ti] = tb.featureTag(required_index[ti]);
        }

        // 排序（按标签、再按加入顺序）并合并重复
        const infos = b.feature_infos.items;
        std.sort.pdq(FeatureInfo, infos, {}, struct {
            fn lt(_: void, x: FeatureInfo, y: FeatureInfo) bool {
                return if (x.tag != y.tag) x.tag < y.tag else x.seq < y.seq;
            }
        }.lt);
        var n: usize = 0;
        for (infos, 0..) |f, i| {
            if (i != 0 and f.tag == infos[n - 1].tag) {
                const j = &infos[n - 1];
                if (f.flags.global) {
                    j.flags.global = true;
                    j.max_value = f.max_value;
                    j.default_value = f.default_value;
                } else {
                    j.flags.global = false;
                    j.max_value = @max(j.max_value, f.max_value);
                }
                j.flags.has_fallback = j.flags.has_fallback or f.flags.has_fallback;
                j.stage = .{ @min(j.stage[0], f.stage[0]), @min(j.stage[1], f.stage[1]) };
                continue;
            }
            infos[n] = f;
            n += 1;
        }

        // 分配位：低 3 位是字形标志，最高位是全局位
        var next_bit: u32 = @popCount(GlyphFlags.defined) + 1;
        for (infos[0..n]) |info| {
            const bits_needed: u32 = if (info.flags.global and info.max_value == 1) 0 else @min(max_bits, bitStorage(info.max_value));
            if (info.max_value == 0 or next_bit + bits_needed > global_shift) continue;
            var found = false;
            var index: [2]u16 = .{ layout.not_found, layout.not_found };
            for (0..2) |ti| {
                if (required_tag[ti] == info.tag) required_stage[ti] = info.stage[ti];
                if (b.langSysFeature(ti, info.tag)) |fi| {
                    index[ti] = fi;
                    found = true;
                }
            }
            if (!found and info.flags.global_search) {
                for (0..2) |ti| {
                    if (b.table(ti).findFeature(info.tag)) |fi| {
                        index[ti] = fi;
                        found = true;
                    }
                }
            }
            if (!found and !info.flags.has_fallback) continue;
            var m: FeatureMap = .{
                .tag = info.tag,
                .index = index,
                .stage = info.stage,
                .shift = 0,
                .mask = 0,
                .one_mask = 0,
                .needs_fallback = !found,
                .is_global = info.flags.global,
                .auto_zwnj = !info.flags.manual_zwnj,
                .auto_zwj = !info.flags.manual_zwj,
                .random = info.flags.random,
                .per_syllable = info.flags.per_syllable,
            };
            if (info.flags.global and info.max_value == 1) {
                m.shift = global_shift;
                m.mask = global_bit;
            } else {
                m.shift = @intCast(next_bit);
                m.mask = @truncate((@as(u64, 1) << @intCast(next_bit + bits_needed)) - (@as(u64, 1) << @intCast(next_bit)));
                next_bit += bits_needed;
                p.global_mask |= (info.default_value << m.shift) & m.mask;
            }
            m.one_mask = (@as(u32, 1) << m.shift) & m.mask;
            try p.features.append(p.gpa, m);
        }
        // features 已按标签排好（infos 是排过序的）

        try b.addPause(.gsub, null);
        try b.addPause(.gpos, null);

        for (0..2) |ti| {
            const lookups = &p.lookups[ti];
            var stage_index: usize = 0;
            var last: usize = 0;
            var stage: u16 = 0;
            while (stage < b.current_stage[ti]) : (stage += 1) {
                if (required_index[ti] != layout.not_found and required_stage[ti] == stage)
                    try b.addLookups(p, ti, required_index[ti], .{ .index = 0, .mask = global_bit });
                for (p.features.items) |f| {
                    if (f.stage[ti] != stage) continue;
                    try b.addLookups(p, ti, f.index[ti], .{
                        .index = 0,
                        .mask = f.mask,
                        .auto_zwnj = f.auto_zwnj,
                        .auto_zwj = f.auto_zwj,
                        .random = f.random,
                        .per_syllable = f.per_syllable,
                        .feature_tag = f.tag,
                    });
                }
                // 这个阶段的查找按序号排序、合并重复
                const stage_items = lookups.items[last..];
                if (stage_items.len > 1) {
                    std.sort.pdq(LookupMap, stage_items, {}, struct {
                        fn lt(_: void, x: LookupMap, y: LookupMap) bool {
                            return x.index < y.index;
                        }
                    }.lt);
                    var j: usize = 0;
                    for (stage_items[1..]) |l| {
                        if (l.index != stage_items[j].index) {
                            j += 1;
                            stage_items[j] = l;
                        } else {
                            stage_items[j].mask |= l.mask;
                            stage_items[j].auto_zwnj = stage_items[j].auto_zwnj and l.auto_zwnj;
                            stage_items[j].auto_zwj = stage_items[j].auto_zwj and l.auto_zwj;
                        }
                    }
                    lookups.shrinkRetainingCapacity(last + j + 1);
                }
                last = lookups.items.len;
                const st = b.stages[ti].items;
                if (stage_index < st.len and st[stage_index].index == stage) {
                    try p.stages[ti].append(p.gpa, .{ .last_lookup = last, .pause = st[stage_index].pause });
                    stage_index += 1;
                }
            }
        }
    }

    /// 选中的语言系统里这个标签的特性（重复时取靠前的）
    fn langSysFeature(b: *const Builder, ti: usize, t: Tag) ?u16 {
        const tb = b.table(ti);
        const ls = tb.script(b.script_index[ti]).langSys(b.language_index[ti]);
        for (0..ls.featureCount()) |i| {
            const fi = ls.featureIndex(i);
            if (tb.featureTag(fi) == t) return fi;
        }
        return null;
    }

    fn vars(b: *const Builder) layout.Vars {
        return .{ .coords = b.font.coords(), .store = b.font.gdef.var_store };
    }

    fn addLookups(b: *const Builder, p: *Plan, ti: usize, feature_index: u16, proto: LookupMap) Allocator.Error!void {
        const tb = b.table(ti);
        const lookup_count = tb.lookupCount();
        const f = tb.feature(feature_index, p.variations[ti]);
        var varied: std.ArrayList(u16) = .empty;
        defer varied.deinit(b.gpa);
        const indices: []const u16 = if (try tb.lookupVariations(b.gpa, feature_index, f, b.vars(), &varied)) varied.items else blk: {
            for (0..f.lookupCount()) |i| try varied.append(b.gpa, f.lookupIndex(i));
            break :blk varied.items;
        };
        for (indices) |li| {
            if (li >= lookup_count) continue;
            var l = proto;
            l.index = li;
            try p.lookups[ti].append(p.gpa, l);
        }
    }
};

fn bitStorage(v: u32) u32 {
    return 32 - @clz(v);
}

const common_features = [_]struct { Tag, FeatureFlags }{
    .{ tag("abvm"), .{ .global = true } },
    .{ tag("blwm"), .{ .global = true } },
    .{ tag("ccmp"), .{ .global = true } },
    .{ tag("locl"), .{ .global = true } },
    .{ tag("mark"), .{ .global = true, .manual_zwnj = true, .manual_zwj = true } },
    .{ tag("mkmk"), .{ .global = true, .manual_zwnj = true, .manual_zwj = true } },
    .{ tag("rlig"), .{ .global = true } },
};

const horizontal_features = [_]struct { Tag, FeatureFlags }{
    .{ tag("calt"), .{ .global = true } },
    .{ tag("clig"), .{ .global = true } },
    .{ tag("curs"), .{ .global = true } },
    .{ tag("dist"), .{ .global = true } },
    .{ tag("kern"), .{ .global = true, .has_fallback = true } },
    .{ tag("liga"), .{ .global = true } },
    .{ tag("rclt"), .{ .global = true } },
};

/// 收集特性（同 hb_ot_shape_collect_features）；user_features 是有 tag / value / start / end 的切片
fn collectFeatures(b: *Builder, user_features: anytype) Allocator.Error!void {
    try b.enableFeature(tag("rvrn"), .{}, 1);
    try b.addPause(.gsub, null);
    switch (b.props.direction) {
        .ltr => {
            try b.enableFeature(tag("ltra"), .{}, 1);
            try b.enableFeature(tag("ltrm"), .{}, 1);
        },
        .rtl => {
            try b.enableFeature(tag("rtla"), .{}, 1);
            try b.addFeature(tag("rtlm"), .{}, 1);
        },
        else => {},
    }
    // 自动分数
    try b.addFeature(tag("frac"), .{}, 1);
    try b.addFeature(tag("numr"), .{}, 1);
    try b.addFeature(tag("dnom"), .{}, 1);
    try b.enableFeature(tag("rand"), .{ .random = true }, max_value);
    // HarfBuzz 私有的测试特性：Harf / Buzz 当必需，HARF / BUZZ 当可选
    try b.enableFeature(tag("Harf"), .{}, 1);
    try b.enableFeature(tag("HARF"), .{}, 1);
    if (b.shaper.collect_features) |f| try f(b);
    try b.enableFeature(tag("Buzz"), .{}, 1);
    try b.enableFeature(tag("BUZZ"), .{}, 1);
    for (common_features) |f| try b.addFeature(f[0], f[1], 1);
    if (b.props.direction.horizontal()) {
        for (horizontal_features) |f| try b.addFeature(f[0], f[1], 1);
    } else {
        // 竖排只用 vert，哪个脚本 / 语言系统下的都行
        try b.addFeature(tag("vkrn"), .{ .global = true, .has_fallback = true }, 0);
        try b.enableFeature(tag("vert"), .{ .global_search = true }, 1);
    }
    for (user_features) |f| {
        const global = f.start == 0 and f.end == std.math.maxInt(u32);
        try b.addFeature(f.tag, .{ .global = global }, f.value);
    }
    if (b.shaper.override_features) |f| try f(b);
}

fn selectScript(tb: layout.LayoutTable, script_tags: []const Tag) struct { index: u16, tag: Tag, found: bool } {
    for (script_tags) |t| if (tb.findScript(t)) |i| return .{ .index = i, .tag = t, .found = true };
    for ([_]Tag{ tag("DFLT"), tag("dflt"), tag("latn") }) |t| {
        if (tb.findScript(t)) |i| return .{ .index = i, .tag = t, .found = false };
    }
    return .{ .index = layout.not_found, .tag = 0, .found = false };
}

test "计划：特性的位数" {
    try std.testing.expectEqual(@as(u32, 8), bitStorage(255));
    try std.testing.expectEqual(@as(u32, 1), bitStorage(1));
}
