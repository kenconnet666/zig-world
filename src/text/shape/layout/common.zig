//! OpenType 布局表（GSUB / GPOS / GDEF）的公共结构，直接在字体字节上读，不建对象树：
//! 覆盖表、类定义、脚本 / 语言系统 / 特性 / 查找列表、特性变体、设备表。按 OpenType 规范「OpenType Layout Common Table Formats」写，
//! 行为对照 HarfBuzz（hb-ot-layout-common.hh）。
//!
//! 读数不报错：越界读出 0、偏移越界等于空表（HarfBuzz 先 sanitize，坐的偏移被清零、当成空；这里每次读都查边界，效果一样）。
const std = @import("std");

pub const Tag = u32;

/// 没找到的索引（脚本、语言系统、特性）
pub const not_found: u16 = 0xFFFF;

pub fn u8At(d: []const u8, o: usize) u8 {
    return if (o < d.len) d[o] else 0;
}

pub fn u16At(d: []const u8, o: usize) u16 {
    if (o + 2 > d.len) return 0;
    return std.mem.readInt(u16, d[o..][0..2], .big);
}

pub fn i16At(d: []const u8, o: usize) i16 {
    return @bitCast(u16At(d, o));
}

pub fn u24At(d: []const u8, o: usize) u32 {
    if (o + 3 > d.len) return 0;
    return (@as(u32, d[o]) << 16) | (@as(u32, d[o + 1]) << 8) | d[o + 2];
}

pub fn u32At(d: []const u8, o: usize) u32 {
    if (o + 4 > d.len) return 0;
    return std.mem.readInt(u32, d[o..][0..4], .big);
}

/// d 里偏移 off 开始的子表；0 或越界是空表
pub fn sub(d: []const u8, off: usize) []const u8 {
    if (off == 0 or off >= d.len) return &.{};
    return d[off..];
}

/// 位置 at 处的 16 位偏移指向的子表（偏移从 d 的开头算）
pub fn off16(d: []const u8, at: usize) []const u8 {
    return sub(d, u16At(d, at));
}

pub fn off32(d: []const u8, at: usize) []const u8 {
    return sub(d, u32At(d, at));
}

/// 覆盖表：字形在表里的序号；不在返回 null
pub fn coverage(t: []const u8, g: u32) ?u32 {
    switch (u16At(t, 0)) {
        1 => {
            const n = u16At(t, 2);
            var lo: usize = 0;
            var hi: usize = n;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const v = u16At(t, 4 + mid * 2);
                if (g < v) hi = mid else if (g > v) lo = mid + 1 else return @intCast(mid);
            }
            return null;
        },
        2 => {
            const n = u16At(t, 2);
            var lo: usize = 0;
            var hi: usize = n;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const r = 4 + mid * 6;
                const start = u16At(t, r);
                const end = u16At(t, r + 2);
                if (g < start) hi = mid else if (g > end) lo = mid + 1 else return u16At(t, r + 4) + (g - start);
            }
            return null;
        },
        else => return null,
    }
}

/// 类定义：字形的类（不在表里是 0）
pub fn classOf(t: []const u8, g: u32) u16 {
    switch (u16At(t, 0)) {
        1 => {
            const start = u16At(t, 2);
            const n = u16At(t, 4);
            if (g < start or g - start >= n) return 0;
            return u16At(t, 6 + (g - start) * 2);
        },
        2 => {
            const n = u16At(t, 2);
            var lo: usize = 0;
            var hi: usize = n;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const r = 4 + mid * 6;
                const start = u16At(t, r);
                const end = u16At(t, r + 2);
                if (g < start) hi = mid else if (g > end) lo = mid + 1 else return u16At(t, r + 4);
            }
            return 0;
        },
        else => return 0,
    }
}

/// 按 4 字节标签排好序的记录数组（脚本列表、语言系统）里二分找标签，返回序号
fn findRecord(d: []const u8, count_at: usize, record_size: usize, tag: Tag) ?u16 {
    const n = u16At(d, count_at);
    var lo: usize = 0;
    var hi: usize = n;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const v = u32At(d, count_at + 2 + mid * record_size);
        if (tag < v) hi = mid else if (tag > v) lo = mid + 1 else return @intCast(mid);
    }
    return null;
}

/// 语言系统：必需特性和特性序号列表
pub const LangSys = struct {
    data: []const u8 = &.{},

    pub fn requiredFeature(l: LangSys) u16 {
        return if (l.data.len == 0) not_found else u16At(l.data, 2);
    }
    pub fn featureCount(l: LangSys) u16 {
        return u16At(l.data, 4);
    }
    pub fn featureIndex(l: LangSys, i: usize) u16 {
        return u16At(l.data, 6 + i * 2);
    }
};

pub const Script = struct {
    data: []const u8 = &.{},

    pub fn findLangSys(s: Script, tag: Tag) ?u16 {
        return findRecord(s.data, 2, 6, tag);
    }

    /// 第 i 个语言系统；not_found 是默认语言系统
    pub fn langSys(s: Script, i: u16) LangSys {
        if (i == not_found) return .{ .data = off16(s.data, 0) };
        if (i >= u16At(s.data, 2)) return .{};
        return .{ .data = sub(s.data, u16At(s.data, 4 + @as(usize, i) * 6 + 4)) };
    }
};

/// 一个查找：类型、标志、子表、标记过滤集
pub const Lookup = struct {
    data: []const u8,
    kind: u16,
    flag: u16,
    subtable_count: u16,
    mark_filtering_set: u16,

    pub fn init(d: []const u8) Lookup {
        const flag = u16At(d, 2);
        const n = u16At(d, 4);
        return .{
            .data = d,
            .kind = u16At(d, 0),
            .flag = flag,
            .subtable_count = n,
            .mark_filtering_set = if (flag & LookupFlag.use_mark_filtering_set != 0) u16At(d, 6 + @as(usize, n) * 2) else 0,
        };
    }

    /// 匹配时用的属性：低 16 位是标志、高 16 位是标记过滤集（同 HarfBuzz 的 lookup props）
    pub fn props(l: Lookup) u32 {
        return @as(u32, l.flag) | (@as(u32, l.mark_filtering_set) << 16);
    }

    pub fn subtable(l: Lookup, i: usize) []const u8 {
        return off16(l.data, 6 + i * 2);
    }
};

pub const LookupFlag = struct {
    pub const right_to_left: u16 = 0x0001;
    pub const ignore_base_glyphs: u16 = 0x0002;
    pub const ignore_ligatures: u16 = 0x0004;
    pub const ignore_marks: u16 = 0x0008;
    pub const ignore_flags: u16 = 0x000E;
    pub const use_mark_filtering_set: u16 = 0x0010;
    pub const mark_attachment_type: u16 = 0xFF00;
};

/// GSUB 或 GPOS 表头：脚本列表、特性列表、查找列表、特性变体
pub const LayoutTable = struct {
    data: []const u8 = &.{},
    scripts: []const u8 = &.{},
    features: []const u8 = &.{},
    lookups: []const u8 = &.{},
    variations: []const u8 = &.{},

    pub fn init(d: []const u8) LayoutTable {
        if (u16At(d, 0) != 1) return .{};
        return .{
            .data = d,
            .scripts = off16(d, 4),
            .features = off16(d, 6),
            .lookups = off16(d, 8),
            .variations = if (u16At(d, 2) >= 1) off32(d, 10) else &.{},
        };
    }

    pub fn present(t: LayoutTable) bool {
        return t.data.len != 0;
    }

    pub fn findScript(t: LayoutTable, tag: Tag) ?u16 {
        return findRecord(t.scripts, 0, 6, tag);
    }

    pub fn script(t: LayoutTable, i: u16) Script {
        if (i >= u16At(t.scripts, 0)) return .{};
        return .{ .data = sub(t.scripts, u16At(t.scripts, 2 + @as(usize, i) * 6 + 4)) };
    }

    pub fn featureCount(t: LayoutTable) u16 {
        return u16At(t.features, 0);
    }

    pub fn featureTag(t: LayoutTable, i: u16) Tag {
        if (i >= t.featureCount()) return 0;
        return u32At(t.features, 2 + @as(usize, i) * 6);
    }

    /// 特性表（按特性变体替换过；variation 是 findVariation 的结果）
    pub fn feature(t: LayoutTable, i: u16, variation: ?u32) Feature {
        if (i >= t.featureCount()) return .{};
        if (variation) |v| if (t.substituteFeature(v, i)) |f| return f;
        return .{ .data = sub(t.features, u16At(t.features, 2 + @as(usize, i) * 6 + 4)) };
    }

    /// 不管语言系统，在整个特性列表里找第一个这个标签的特性
    pub fn findFeature(t: LayoutTable, tag: Tag) ?u16 {
        const n = t.featureCount();
        for (0..n) |i| if (t.featureTag(@intCast(i)) == tag) return @intCast(i);
        return null;
    }

    pub fn lookupCount(t: LayoutTable) u16 {
        return u16At(t.lookups, 0);
    }

    pub fn lookup(t: LayoutTable, i: u16) Lookup {
        return .init(off16(t.lookups, 2 + @as(usize, i) * 2));
    }

    /// 特性变体：第一个条件集成立的记录（坐标是归一化的 F2Dot14，缺的轴按 0）
    pub fn findVariation(t: LayoutTable, coords: []const i16) ?u32 {
        const v = t.variations;
        const n = u32At(v, 4);
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            const rec = 8 + @as(usize, i) * 8;
            if (conditionSet(v, u32At(v, rec), coords)) return i;
        }
        return null;
    }

    fn substituteFeature(t: LayoutTable, variation: u32, feature_index: u16) ?Feature {
        const v = t.variations;
        if (variation >= u32At(v, 4)) return null;
        const subst = off32(v, 8 + @as(usize, variation) * 8 + 4);
        const n = u16At(subst, 4);
        var lo: usize = 0;
        var hi: usize = n;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const r = 6 + mid * 6;
            const fi = u16At(subst, r);
            if (feature_index < fi) hi = mid else if (feature_index > fi) lo = mid + 1 else return .{ .data = sub(subst, u32At(subst, r + 2)) };
        }
        return null;
    }
};

fn conditionSet(v: []const u8, off: u32, coords: []const i16) bool {
    const set = sub(v, off);
    const n = u16At(set, 0);
    for (0..n) |i| {
        if (!condition(sub(set, u32At(set, 2 + i * 4)), coords, 0)) return false;
    }
    return true;
}

/// 条件：格式 1 是轴的范围，3 / 4 / 5 是与 / 或 / 非（格式 2 要变体存储，没做，按默认值算）；空条件为真
fn condition(c: []const u8, coords: []const i16, depth: u8) bool {
    if (depth > 64) return false;
    return switch (u16At(c, 0)) {
        0 => true,
        1 => blk: {
            const axis = u16At(c, 2);
            const coord: i32 = if (axis < coords.len) coords[axis] else 0;
            break :blk i16At(c, 4) <= coord and coord <= i16At(c, 6);
        },
        2 => i16At(c, 2) > 0,
        3, 4 => blk: {
            const n = u8At(c, 2);
            const want_all = u16At(c, 0) == 3;
            for (0..n) |i| {
                const r = condition(sub(c, u24At(c, 3 + i * 3)), coords, depth + 1);
                if (want_all and !r) break :blk false;
                if (!want_all and r) break :blk true;
            }
            break :blk want_all;
        },
        5 => !condition(sub(c, u24At(c, 2)), coords, depth + 1),
        else => false,
    };
}

/// 特性表：查找序号列表
pub const Feature = struct {
    data: []const u8 = &.{},

    pub fn lookupCount(f: Feature) u16 {
        return u16At(f.data, 2);
    }
    pub fn lookupIndex(f: Feature, i: usize) u16 {
        return u16At(f.data, 4 + i * 2);
    }
};

/// 设备表（格式 1～3 按每 em 像素数微调）的增量，单位是输出单位；变体索引（0x8000）由调用方处理
pub fn hintingDelta(d: []const u8, ppem: u32, scale: i32) i32 {
    if (ppem == 0) return 0;
    const f = u16At(d, 4);
    if (f < 1 or f > 3) return 0;
    const start = u16At(d, 0);
    const end = u16At(d, 2);
    if (ppem < start or ppem > end) return 0;
    const s: u32 = ppem - start;
    const shift: u5 = @intCast(4 - f);
    const word: u32 = u16At(d, 6 + (s >> shift) * 2);
    const fb: u5 = @intCast(f);
    const bits = word >> @intCast(16 - (((s & ((@as(u32, 1) << shift) - 1)) + 1) << fb));
    const mask: u32 = @as(u32, 0xFFFF) >> @intCast(16 - (@as(u32, 1) << fb));
    var delta: i32 = @intCast(bits & mask);
    if (delta >= @as(i32, @intCast((mask + 1) >> 1))) delta -= @intCast(mask + 1);
    if (delta == 0) return 0;
    return @intCast(@divTrunc(@as(i64, delta) * scale, ppem));
}

/// ItemVariationStore（可变字体的增量存储：GDEF 的设备表变体索引、HVAR 等共用）。索引是 outer << 16 | inner，
/// 增量是各区域增量乘以区域在当前坐标下的比例之和（字体单位，带小数）。同 HarfBuzz 的 ItemVariationStore::get_delta。
pub const VarStore = struct {
    data: []const u8 = &.{},

    pub fn delta(s: VarStore, index: u32, coords: []const i16) f32 {
        if (s.data.len == 0 or coords.len == 0) return 0;
        const outer = index >> 16;
        const inner = index & 0xFFFF;
        if (outer >= u16At(s.data, 6)) return 0;
        const regions = off32(s.data, 2);
        const axis_count = u16At(regions, 0);
        const region_count = u16At(regions, 2);
        const item = off32(s.data, 8 + @as(usize, outer) * 4);
        const item_count = u16At(item, 0);
        if (inner >= item_count) return 0;
        const word_field = u16At(item, 2);
        const long_words = word_field & 0x8000 != 0;
        const word_count: usize = word_field & 0x7FFF;
        const region_index_count: usize = u16At(item, 4);
        const word_size: usize = if (long_words) 4 else 2;
        const small_size: usize = if (long_words) 2 else 1;
        const row_size = word_count * word_size + (region_index_count -| word_count) * small_size;
        const row = 6 + region_index_count * 2 + @as(usize, inner) * row_size;
        var sum: f32 = 0;
        var at = row;
        for (0..region_index_count) |i| {
            const region = u16At(item, 6 + i * 2);
            const d: i32 = if (i < word_count)
                (if (long_words) @as(i32, @bitCast(u32At(item, at))) else i16At(item, at))
            else if (long_words) i16At(item, at) else @as(i8, @bitCast(u8At(item, at)));
            at += if (i < word_count) word_size else small_size;
            if (d == 0 or region >= region_count) continue;
            const scalar = regionScalar(regions, region, axis_count, coords);
            sum += @as(f32, @floatFromInt(d)) * scalar;
        }
        return sum;
    }

    fn regionScalar(regions: []const u8, region: u16, axis_count: u16, coords: []const i16) f32 {
        var v: f32 = 1;
        for (0..axis_count) |a| {
            const r = 4 + (@as(usize, region) * axis_count + a) * 6;
            const start: i32 = i16At(regions, r);
            const peak: i32 = i16At(regions, r + 2);
            const end: i32 = i16At(regions, r + 4);
            const coord: i32 = if (a < coords.len) coords[a] else 0;
            if (start > peak or peak > end) continue;
            if (start < 0 and end > 0 and peak != 0) continue;
            if (peak == 0 or coord == peak) continue;
            if (coord <= start or end <= coord) return 0;
            v *= if (coord < peak)
                @as(f32, @floatFromInt(coord - start)) / @as(f32, @floatFromInt(peak - start))
            else
                @as(f32, @floatFromInt(end - coord)) / @as(f32, @floatFromInt(end - peak));
        }
        return v;
    }
};

test "布局公共表：覆盖表两种格式、类定义、越界当空" {
    const t = std.testing;
    // 格式 1：字形 3、7、9
    const c1 = [_]u8{ 0, 1, 0, 3, 0, 3, 0, 7, 0, 9 };
    try t.expectEqual(@as(?u32, 1), coverage(&c1, 7));
    try t.expectEqual(@as(?u32, null), coverage(&c1, 8));
    // 格式 2：10..12 从序号 5 起
    const c2 = [_]u8{ 0, 2, 0, 1, 0, 10, 0, 12, 0, 5 };
    try t.expectEqual(@as(?u32, 7), coverage(&c2, 12));
    try t.expectEqual(@as(?u32, null), coverage(&c2, 13));
    // 类定义格式 1：从 4 起两个，类 2、3
    const k1 = [_]u8{ 0, 1, 0, 4, 0, 2, 0, 2, 0, 3 };
    try t.expectEqual(@as(u16, 3), classOf(&k1, 5));
    try t.expectEqual(@as(u16, 0), classOf(&k1, 6));
    // 截断的表不越界
    try t.expectEqual(@as(?u32, null), coverage(c1[0..5], 7));
    try t.expectEqual(@as(u16, 0), u16At(&c1, 9));
}
