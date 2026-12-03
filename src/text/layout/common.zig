//! OpenType 布局表（GSUB / GPOS / GDEF）的公共结构，直接在字体字节上读，不建对象树：
//! 覆盖表、类定义、脚本 / 语言系统 / 特性 / 查找列表、特性变体、设备表。按 OpenType 规范「OpenType Layout Common Table Formats」写，
//! 行为对照 HarfBuzz（hb-ot-layout-common.hh）。
//!
//! 读数不报错：越界读出 0、偏移越界等于空表。整张表要不要在加载时由 sanitize.zig 判断（同 HarfBuzz：有一处越界就整张表不要），
//! 这里的边界检查管 GPOS 推迟到用时才查的部分（锚点矩阵、草书锚点、值记录的设备表）和防御性的读取。
const std = @import("std");
const var_tables = @import("../font/variation.zig");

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

/// 已经确认在表内的读数（热路径用：条目数先按表长截过）
inline fn rd16(t: []const u8, o: usize) u16 {
    return std.mem.readInt(u16, t[o..][0..2], .big);
}

/// 从 at 开始、每条 size 字节的数组里最多能读几条（不超过声明的 n）
inline fn fit(t: []const u8, at: usize, size: usize, n: usize) usize {
    return if (t.len <= at) 0 else @min(n, (t.len - at) / size);
}

/// 覆盖表：字形在表里的序号；不在返回 null
pub fn coverage(t: []const u8, g: u32) ?u32 {
    switch (u16At(t, 0)) {
        1 => {
            var lo: usize = 0;
            var hi: usize = fit(t, 4, 2, u16At(t, 2));
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const v = rd16(t, 4 + mid * 2);
                if (g < v) hi = mid else if (g > v) lo = mid + 1 else return @intCast(mid);
            }
            return null;
        },
        2 => {
            var lo: usize = 0;
            var hi: usize = fit(t, 4, 6, u16At(t, 2));
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const r = 4 + mid * 6;
                if (g < rd16(t, r)) hi = mid else if (g > rd16(t, r + 2)) lo = mid + 1 else return rd16(t, r + 4) + (g - rd16(t, r));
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
            const n = fit(t, 6, 2, u16At(t, 4));
            if (g < start or g - start >= n) return 0;
            return rd16(t, 6 + (g - start) * 2);
        },
        2 => {
            var lo: usize = 0;
            var hi: usize = fit(t, 4, 6, u16At(t, 2));
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const r = 4 + mid * 6;
                if (g < rd16(t, r)) hi = mid else if (g > rd16(t, r + 2)) lo = mid + 1 else return rd16(t, r + 4);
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
    pub fn findVariation(t: LayoutTable, vars: Vars) ?u32 {
        const v = t.variations;
        const n = u32At(v, 4);
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            const rec = 8 + @as(usize, i) * 8;
            if (conditionSet(v, u32At(v, rec), vars)) return i;
        }
        return null;
    }

    /// 特性变体 1.1 的查找变体：这个特性有记录时，它用的查找是条件成立（或没有条件）的各组查找、
    /// 再加上（标志位 0 打开时）特性表自己的，去重后按序号排好（同 HarfBuzz 的 get_lookup_variations）。没有记录返回 false
    pub fn lookupVariations(t: LayoutTable, gpa: std.mem.Allocator, feature_index: u16, feat: Feature, vars: Vars, out: *std.ArrayList(u16)) std.mem.Allocator.Error!bool {
        const v = t.variations;
        if (u16At(v, 0) != 1 or u16At(v, 2) < 1) return false;
        const records_at = 8 + @as(usize, u32At(v, 4)) * 8;
        const n = u32At(v, records_at);
        var i: u32 = 0;
        const rec = while (i < n) : (i += 1) {
            const r = records_at + 4 + @as(usize, i) * 6;
            if (u16At(v, r) == feature_index) break r;
        } else return false;
        const fl = off32(v, rec + 2);
        if (u16At(fl, 4) & 1 != 0) {
            for (0..feat.lookupCount()) |k| try out.append(gpa, feat.lookupIndex(k));
        }
        const count = u32At(fl, 6);
        var k: u32 = 0;
        while (k < count) : (k += 1) {
            const r = 10 + @as(usize, k) * 8;
            const cond_off = u32At(fl, r);
            if (cond_off != 0 and !condition(sub(fl, cond_off), vars, 0)) continue;
            const list = off32(fl, r + 4);
            for (0..u16At(list, 0)) |j| try out.append(gpa, u16At(list, 2 + j * 2));
        }
        std.sort.pdq(u16, out.items, {}, std.sort.asc(u16));
        var w: usize = 0;
        for (out.items, 0..) |x, j| {
            if (j != 0 and x == out.items[w - 1]) continue;
            out.items[w] = x;
            w += 1;
        }
        out.shrinkRetainingCapacity(w);
        return true;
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

/// 条件求值用的可变状态：归一化坐标，和格式 2 条件取增量的变体存储（GDEF 的）
pub const Vars = struct {
    coords: []const i16 = &.{},
    store: VarStore = .{},
};

fn conditionSet(v: []const u8, off: u32, vars: Vars) bool {
    const set = sub(v, off);
    const n = u16At(set, 0);
    for (0..n) |i| {
        if (!condition(sub(set, u32At(set, 2 + i * 4)), vars, 0)) return false;
    }
    return true;
}

/// 条件：格式 1 是轴的范围，2 是默认值加变体增量大于 0，3 / 4 / 5 是与 / 或 / 非；空条件为真
fn condition(c: []const u8, vars: Vars, depth: u8) bool {
    if (depth > 64) return false;
    return switch (u16At(c, 0)) {
        0 => true,
        1 => blk: {
            const axis = u16At(c, 2);
            const coord: i32 = if (axis < vars.coords.len) vars.coords[axis] else 0;
            break :blk i16At(c, 4) <= coord and coord <= i16At(c, 6);
        },
        2 => @as(f64, @floatFromInt(i16At(c, 2))) + vars.store.delta(u32At(c, 4), vars.coords) > 0,
        3, 4 => blk: {
            const n = u8At(c, 2);
            const want_all = u16At(c, 0) == 3;
            for (0..n) |i| {
                const r = condition(sub(c, u24At(c, 3 + i * 3)), vars, depth + 1);
                if (want_all and !r) break :blk false;
                if (!want_all and r) break :blk true;
            }
            break :blk want_all;
        },
        5 => !condition(sub(c, u24At(c, 2)), vars, depth + 1),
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

/// 可变字体的增量存储和索引映射（和 HVAR、avar 2 共用，定义在 font/variation.zig）
pub const VarStore = var_tables.VarStore;
pub const deltaSetIndex = var_tables.deltaSetIndex;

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
