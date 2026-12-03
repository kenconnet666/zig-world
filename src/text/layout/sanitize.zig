//! 加载时检查 GSUB / GPOS / GDEF 的结构，对照 HarfBuzz 的 sanitize（hb-sanitize.hh 和各结构的 sanitize()）：
//! 从表头走遍所有能到的偏移，任何一处越界就整张表不要。HarfBuzz 以前会把坏偏移清零、其余照用，后来发现数据重叠时
//! 清零会“造出”新规则（https://behdad.github.io/harfbust/），改成了只判断、不修补；这里同样只判断。
//! 运行时的读取仍处处查边界（越界读出 0），这里只管“整张表要不要”。
//!
//! 和 HarfBuzz 一样的细节：未知格式算通过；工作量上限是表长 × 64（至少 16384），每次范围检查按字节数扣；
//! 全表子表数不到 0x4000；GPOS 的锚点矩阵、草书锚点、值记录里的设备表推迟到用时（HarfBuzz 的 lazy_some_gpos）。
//! 不同（自己定的）：1.2 版表头里超过 64K 字形用的 24 位列表只查表头长度、不进去（整形不支持这些列表）。
const std = @import("std");

pub const Table = enum { gsub, gpos };

/// GSUB / GPOS 要不要（空表也算要：等于没有）
pub fn layout(t: []const u8, comptime table: Table) bool {
    if (t.len == 0) return true;
    var s: S = .init(t);
    return s.gsubgpos(table);
}

pub fn gdef(t: []const u8) bool {
    if (t.len == 0) return true;
    var s: S = .init(t);
    return s.gdefTable();
}

const max_ops_factor = 64;
const max_ops_min = 16384;
const max_ops_max = 0x3FFFFFFF;
const max_subtables = 0x4000;
const max_nesting = 64;

const S = struct {
    t: []const u8,
    ops: i64,
    subtables: u32 = 0,
    depth: u32 = 0,

    fn init(t: []const u8) S {
        const m = std.math.clamp(@as(u64, t.len) * max_ops_factor, max_ops_min, max_ops_max);
        return .{ .t = t, .ops = @intCast(m) };
    }

    // ---- 基本检查（同 hb_sanitize_context_t）----

    /// [at, at + len) 在表内，并扣工作量
    fn range(s: *S, at: usize, len: usize) bool {
        if (at > s.t.len or s.t.len - at < len) return false;
        s.ops -= @intCast(len);
        return s.ops > 0;
    }

    fn array(s: *S, at: usize, count: usize, size: usize) bool {
        const n = std.math.mul(usize, count, size) catch return false;
        return s.range(at, n);
    }

    /// 不占字节的记录也要记工作量（同 check_ops）
    fn checkOps(s: *S, n: usize) bool {
        if (s.ops < 0 or n >= s.ops) {
            s.ops = -1;
            return false;
        }
        s.ops -= @intCast(n);
        return true;
    }

    fn u16At(s: *const S, at: usize) u16 {
        return std.mem.readInt(u16, s.t[at..][0..2], .big);
    }

    fn u32At(s: *const S, at: usize) u32 {
        return std.mem.readInt(u32, s.t[at..][0..4], .big);
    }

    /// 偏移字段（宽 w 字节，从 base 算）指向的对象用 f 检查；0 是空，算通过
    fn off(s: *S, base: usize, at: usize, comptime w: usize, comptime f: anytype, args: anytype) bool {
        if (!s.range(at, w)) return false;
        var v: usize = 0;
        for (s.t[at..][0..w]) |b| v = (v << 8) | b;
        if (v == 0) return true;
        return @call(.auto, f, .{ s, base + v } ++ args);
    }

    /// 偏移数组：在 at 处是数量（cw 字节），后面是 count 个 w 字节的偏移（从 base 算）
    fn offArray(s: *S, base: usize, at: usize, comptime cw: usize, comptime w: usize, comptime f: anytype, args: anytype) bool {
        if (!s.range(at, cw)) return false;
        const n: usize = if (cw == 2) s.u16At(at) else if (cw == 4) s.u32At(at) else s.t[at];
        if (!s.array(at + cw, n, w)) return false;
        for (0..n) |i| if (!s.off(base, at + cw + i * w, w, f, args)) return false;
        return true;
    }

    /// u16 数量加定长记录的数组（不递归）
    fn array16(s: *S, at: usize, size: usize) bool {
        return s.range(at, 2) and s.array(at + 2, s.u16At(at), size);
    }

    fn array32(s: *S, at: usize, size: usize) bool {
        return s.range(at, 4) and s.array(at + 4, s.u32At(at), size);
    }

    /// 前两个字节的格式号（读不到算失败）
    fn format(s: *S, at: usize) ?u16 {
        if (!s.range(at, 2)) return null;
        return s.u16At(at);
    }

    // ---- 公共结构 ----

    fn coverage(s: *S, at: usize) bool {
        return switch (s.format(at) orelse return false) {
            1 => s.array16(at + 2, 2),
            2 => s.array16(at + 2, 6),
            else => true,
        };
    }

    fn classDef(s: *S, at: usize) bool {
        return switch (s.format(at) orelse return false) {
            1 => s.range(at, 6) and s.array(at + 6, s.u16At(at + 4), 2),
            2 => s.array16(at + 2, 6),
            else => true,
        };
    }

    fn device(s: *S, at: usize) bool {
        if (!s.range(at, 6)) return false;
        const f = s.u16At(at + 4);
        return switch (f) {
            1, 2, 3 => blk: {
                const start = s.u16At(at);
                const end = s.u16At(at + 2);
                const size: usize = if (start > end) 6 else 2 * (4 + ((@as(usize, end) - start) >> @intCast(4 - f)));
                break :blk s.range(at, size);
            },
            0x8000 => true,
            else => true,
        };
    }

    fn langSys(s: *S, at: usize) bool {
        return s.range(at, 6) and s.array(at + 6, s.u16At(at + 4), 2);
    }

    fn script(s: *S, at: usize) bool {
        if (!s.off(at, at, 2, langSys, .{})) return false;
        // LangSysRecord：标签 + 偏移（从 Script 算）
        if (!s.array16(at + 2, 6)) return false;
        for (0..s.u16At(at + 2)) |i| if (!s.off(at, at + 4 + i * 6 + 4, 2, langSys, .{})) return false;
        return true;
    }

    fn featureParams(s: *S, at: usize, tag: u32) bool {
        if (tag == std.mem.readInt(u32, "size", .big)) {
            if (!s.range(at, 10)) return false;
            const design = s.u16At(at);
            const sub_id = s.u16At(at + 2);
            const name_id = s.u16At(at + 4);
            const start = s.u16At(at + 6);
            const end = s.u16At(at + 8);
            if (design == 0) return false;
            if (sub_id == 0 and name_id == 0 and start == 0 and end == 0) return true;
            return !(design < start or design > end or name_id < 256 or name_id > 32767);
        }
        if (tag & 0xFFFF0000 == std.mem.readInt(u32, "ss\x00\x00", .big)) return s.range(at, 4);
        if (tag & 0xFFFF0000 == std.mem.readInt(u32, "cv\x00\x00", .big)) return s.range(at, 14) and s.array(at + 14, s.u16At(at + 12), 3);
        return true;
    }

    fn feature(s: *S, at: usize, tag: u32) bool {
        return s.range(at, 4) and s.off(at, at, 2, featureParams, .{tag}) and s.array16(at + 2, 2);
    }

    /// RecordList（脚本列表 / 特性列表）：标签 + 从列表开头算的偏移
    fn recordList(s: *S, at: usize, comptime is_feature: bool) bool {
        if (!s.array16(at, 6)) return false;
        for (0..s.u16At(at)) |i| {
            const rec = at + 2 + i * 6;
            const ok = if (is_feature) s.off(at, rec + 4, 2, feature, .{s.u32At(rec)}) else s.off(at, rec + 4, 2, script, .{});
            if (!ok) return false;
        }
        return true;
    }

    fn condition(s: *S, at: usize) bool {
        if (s.depth >= max_nesting) return false;
        s.depth += 1;
        defer s.depth -= 1;
        return switch (s.format(at) orelse return false) {
            1, 2 => s.range(at, 8),
            // 与 / 或：u8 数量加 24 位偏移
            3, 4 => s.offArray(at, at + 2, 1, 3, condition, .{}),
            5 => s.range(at, 5) and s.off(at, at + 2, 3, condition, .{}),
            else => true,
        };
    }

    fn conditionSet(s: *S, at: usize) bool {
        return s.offArray(at, at, 2, 4, condition, .{});
    }

    fn featureSubstitution(s: *S, at: usize, feature_list: usize) bool {
        if (!s.range(at, 4) or s.u16At(at) != 1) return false;
        if (!s.array16(at + 4, 6)) return false;
        for (0..s.u16At(at + 4)) |i| {
            const rec = at + 6 + i * 6;
            // 替换的特性按被替换的那个的标签检查
            const index = s.u16At(rec);
            const tag: u32 = if (feature_list != 0 and index < s.u16At(feature_list)) s.u32At(feature_list + 2 + @as(usize, index) * 6) else 0;
            if (!s.off(at, rec + 2, 4, feature, .{tag})) return false;
        }
        return true;
    }

    fn lookupIndexList(s: *S, at: usize) bool {
        return s.array16(at, 2);
    }

    fn featureLookups(s: *S, at: usize) bool {
        if (!s.range(at, 4) or s.u16At(at) != 1) return false;
        if (!s.range(at + 6, 4)) return false;
        const n = s.u32At(at + 6);
        if (!s.array(at + 10, n, 8)) return false;
        for (0..n) |i| {
            const rec = at + 10 + i * 8;
            if (!s.off(at, rec, 4, condition, .{}) or !s.off(at, rec + 4, 4, lookupIndexList, .{})) return false;
        }
        return true;
    }

    fn featureVariations(s: *S, at: usize, feature_list: usize) bool {
        if (!s.range(at, 4) or s.u16At(at) != 1) return false;
        if (!s.array32(at + 4, 8)) return false;
        const n = s.u32At(at + 4);
        for (0..n) |i| {
            const rec = at + 8 + i * 8;
            if (!s.off(at, rec, 4, conditionSet, .{}) or !s.off(at, rec + 4, 4, featureSubstitution, .{feature_list})) return false;
        }
        if (s.u16At(at + 2) < 1) return true;
        // 1.1 版：后面是按特性的查找变体记录
        const lv = at + 8 + n * 8;
        if (!s.array32(lv, 6)) return false;
        for (0..s.u32At(lv)) |i| {
            if (!s.off(at, lv + 4 + i * 6 + 2, 4, featureLookups, .{})) return false;
        }
        return true;
    }

    fn varRegionList(s: *S, at: usize) bool {
        return s.range(at, 4) and s.array(at + 4, @as(usize, s.u16At(at)) * s.u16At(at + 2), 6);
    }

    fn varData(s: *S, at: usize) bool {
        if (!s.range(at, 4) or !s.array16(at + 4, 2)) return false;
        const items: usize = s.u16At(at);
        const word_field = s.u16At(at + 2);
        const regions: usize = s.u16At(at + 4);
        const words: usize = word_field & 0x7FFF;
        const long = word_field & 0x8000 != 0;
        if (words > regions) return false;
        const row = if (long) words * 4 + (regions - words) * 2 else words * 2 + (regions - words);
        return s.array(at + 6 + regions * 2, items, row);
    }

    fn varStore(s: *S, at: usize) bool {
        if (!s.range(at, 8) or s.u16At(at) != 1) return false;
        return s.off(at, at + 2, 4, varRegionList, .{}) and s.offArray(at, at + 6, 2, 4, varData, .{});
    }

    // ---- GSUB / GPOS 表头和查找 ----

    fn gsubgpos(s: *S, comptime table: Table) bool {
        if (!s.range(0, 4) or s.u16At(0) != 1) return false;
        const version = s.u32At(0);
        var size: usize = 10;
        if (version >= 0x00010001) size += 4;
        if (version >= 0x00010002) size += 9;
        if (!s.range(0, size)) return false;
        const scripts_ok = s.off(0, 4, 2, recordList, .{false});
        const features_ok = s.off(0, 6, 2, recordList, .{true});
        const lookups_ok = s.off(0, 8, 2, lookupList, .{table});
        if (!(scripts_ok and features_ok and lookups_ok)) return false;
        if (version >= 0x00010001) {
            const feature_list: usize = s.u16At(6);
            if (!s.off(0, 10, 4, featureVariations, .{feature_list})) return false;
        }
        return true;
    }

    fn lookupList(s: *S, at: usize, comptime table: Table) bool {
        return s.offArray(at, at, 2, 2, lookup, .{table});
    }

    fn lookup(s: *S, at: usize, comptime table: Table) bool {
        if (!s.range(at, 6) or !s.array16(at + 4, 2)) return false;
        const kind = s.u16At(at);
        const flag = s.u16At(at + 2);
        const n: usize = s.u16At(at + 4);
        s.subtables += @intCast(n);
        if (s.subtables >= max_subtables) return false;
        if (flag & 0x0010 != 0 and !s.range(at + 6 + n * 2, 2)) return false;
        for (0..n) |i| if (!s.off(at, at + 6 + i * 2, 2, subtable, .{ table, kind })) return false;
        // 扩展查找的子表都要指向同一种类型（反向链式替换混进来尤其危险）
        if (kind == extensionType(table) and n > 0) {
            const first = s.extensionKind(at + s.u16At(at + 6));
            for (1..n) |i| if (s.extensionKind(at + s.u16At(at + 6 + i * 2)) != first) return false;
        }
        return true;
    }

    fn extensionType(comptime table: Table) u16 {
        return if (table == .gsub) 7 else 9;
    }

    /// 扩展子表指向的类型（同 Extension::get_type：不是格式 1 就是 0）
    fn extensionKind(s: *const S, at: usize) u16 {
        if (at + 4 > s.t.len or s.u16At(at) != 1) return 0;
        return s.u16At(at + 2);
    }

    fn subtable(s: *S, at: usize, comptime table: Table, kind: u16) bool {
        const f = s.format(at) orelse return false;
        if (kind == extensionType(table)) {
            if (f != 1) return true;
            if (!s.range(at, 8)) return false;
            const target_kind = s.u16At(at + 2);
            if (target_kind == extensionType(table)) return false;
            return s.subtable(at + s.u32At(at + 4), table, target_kind);
        }
        return switch (table) {
            .gsub => s.gsubSubtable(at, kind, f),
            .gpos => s.gposSubtable(at, kind, f),
        };
    }

    // ---- 上下文（GSUB / GPOS 共用）----

    fn rule(s: *S, at: usize) bool {
        if (!s.range(at, 4)) return false;
        const input: usize = s.u16At(at);
        const lookups: usize = s.u16At(at + 2);
        return s.range(at + 4, 2 * (if (input > 0) input - 1 else 0) + 4 * lookups);
    }

    fn ruleSet(s: *S, at: usize) bool {
        return s.offArray(at, at, 2, 2, rule, .{});
    }

    fn chainRule(s: *S, at: usize) bool {
        // 只查长度字段，中间的数组由后一个长度字段的位置保证（同 HarfBuzz 的 ChainRule::sanitize）
        var p = at;
        if (!s.range(p, 2)) return false;
        p += 2 + @as(usize, s.u16At(p)) * 2;
        if (!s.range(p, 2)) return false;
        const input: usize = s.u16At(p);
        p += 2 + (if (input > 0) input - 1 else 0) * 2;
        if (!s.range(p, 2)) return false;
        p += 2 + @as(usize, s.u16At(p)) * 2;
        if (!s.checkOps(p - at)) return false;
        return s.array16(p, 4);
    }

    fn chainRuleSet(s: *S, at: usize) bool {
        return s.offArray(at, at, 2, 2, chainRule, .{});
    }

    fn context(s: *S, at: usize, f: u16) bool {
        switch (f) {
            1 => return s.off(at, at + 2, 2, coverage, .{}) and s.offArray(at, at + 4, 2, 2, ruleSet, .{}),
            2 => return s.off(at, at + 2, 2, coverage, .{}) and s.off(at, at + 4, 2, classDef, .{}) and
                s.offArray(at, at + 6, 2, 2, ruleSet, .{}) and s.checkOps(@as(usize, s.u16At(at + 6)) * 8),
            3 => {
                if (!s.range(at, 6)) return false;
                const n: usize = s.u16At(at + 2);
                if (n == 0 or !s.array(at + 6, n, 2)) return false;
                for (0..n) |i| if (!s.off(at, at + 6 + i * 2, 2, coverage, .{})) return false;
                return s.array(at + 6 + n * 2, s.u16At(at + 4), 4);
            },
            else => return true,
        }
    }

    fn chainContext(s: *S, at: usize, f: u16) bool {
        switch (f) {
            1 => return s.off(at, at + 2, 2, coverage, .{}) and s.offArray(at, at + 4, 2, 2, chainRuleSet, .{}),
            2 => return s.off(at, at + 2, 2, coverage, .{}) and s.off(at, at + 4, 2, classDef, .{}) and
                s.off(at, at + 6, 2, classDef, .{}) and s.off(at, at + 8, 2, classDef, .{}) and
                s.offArray(at, at + 10, 2, 2, chainRuleSet, .{}) and s.checkOps(@as(usize, s.u16At(at + 10)) * 8),
            3 => {
                var p = at + 2;
                if (!s.offArray(at, p, 2, 2, coverage, .{})) return false;
                p += 2 + @as(usize, s.u16At(p)) * 2;
                if (!s.offArray(at, p, 2, 2, coverage, .{})) return false;
                if (s.u16At(p) == 0) return false;
                p += 2 + @as(usize, s.u16At(p)) * 2;
                if (!s.offArray(at, p, 2, 2, coverage, .{})) return false;
                p += 2 + @as(usize, s.u16At(p)) * 2;
                return s.array16(p, 4);
            },
            else => return true,
        }
    }

    // ---- GSUB ----

    fn glyphArray(s: *S, at: usize) bool {
        return s.array16(at, 2);
    }

    fn ligature(s: *S, at: usize) bool {
        if (!s.range(at, 4)) return false;
        const n: usize = s.u16At(at + 2);
        return n == 0 or s.array(at + 4, n - 1, 2);
    }

    fn ligatureSet(s: *S, at: usize) bool {
        return s.offArray(at, at, 2, 2, ligature, .{});
    }

    fn gsubSubtable(s: *S, at: usize, kind: u16, f: u16) bool {
        return switch (kind) {
            1 => switch (f) {
                1 => s.range(at, 6) and s.off(at, at + 2, 2, coverage, .{}),
                2 => s.off(at, at + 2, 2, coverage, .{}) and s.array16(at + 4, 2),
                else => true,
            },
            // 多重 / 备选：覆盖表 + 字形数组的偏移数组
            2, 3 => if (f == 1) s.off(at, at + 2, 2, coverage, .{}) and s.offArray(at, at + 4, 2, 2, glyphArray, .{}) else true,
            4 => if (f == 1) s.off(at, at + 2, 2, coverage, .{}) and s.offArray(at, at + 4, 2, 2, ligatureSet, .{}) else true,
            5 => s.context(at, f),
            6 => s.chainContext(at, f),
            8 => if (f == 1) blk: {
                if (!s.off(at, at + 2, 2, coverage, .{})) break :blk false;
                var p = at + 4;
                if (!s.offArray(at, p, 2, 2, coverage, .{})) break :blk false;
                p += 2 + @as(usize, s.u16At(p)) * 2;
                if (!s.offArray(at, p, 2, 2, coverage, .{})) break :blk false;
                p += 2 + @as(usize, s.u16At(p)) * 2;
                break :blk s.array16(p, 2);
            } else true,
            else => true,
        };
    }

    // ---- GPOS ----

    fn valueSize(vf: u16) usize {
        return @as(usize, @popCount(vf)) * 2;
    }

    fn anchor(s: *S, at: usize) bool {
        return switch (s.format(at) orelse return false) {
            1 => s.range(at, 6),
            2 => s.range(at, 8),
            3 => s.range(at, 10) and s.off(at, at + 6, 2, device, .{}) and s.off(at, at + 8, 2, device, .{}),
            else => true,
        };
    }

    fn markArray(s: *S, at: usize) bool {
        if (!s.array16(at, 4)) return false;
        for (0..s.u16At(at)) |i| if (!s.off(at, at + 2 + i * 4 + 2, 2, anchor, .{})) return false;
        return true;
    }

    /// 锚点矩阵：只查偏移数组本身，锚点用时再查（lazy_some_gpos）
    fn anchorMatrix(s: *S, at: usize, cols: usize) bool {
        if (!s.range(at, 2)) return false;
        const count = std.math.mul(usize, s.u16At(at), cols) catch return false;
        return s.array(at + 2, count, 2);
    }

    fn ligatureArray(s: *S, at: usize, cols: usize) bool {
        return s.offArray(at, at, 2, 2, anchorMatrix, .{cols});
    }

    fn pairSet(s: *S, at: usize, stride: usize) bool {
        return s.range(at, 2) and s.array(at + 2, s.u16At(at), stride);
    }

    fn gposSubtable(s: *S, at: usize, kind: u16, f: u16) bool {
        return switch (kind) {
            1 => switch (f) {
                1 => s.range(at, 6) and s.off(at, at + 2, 2, coverage, .{}) and s.range(at + 6, valueSize(s.u16At(at + 4))),
                2 => blk: {
                    if (!s.range(at, 8) or !s.off(at, at + 2, 2, coverage, .{})) break :blk false;
                    const size = valueSize(s.u16At(at + 4));
                    const n: usize = s.u16At(at + 6);
                    break :blk s.array(at + 8, n, size) and (size != 0 or s.checkOps(n));
                },
                else => true,
            },
            2 => switch (f) {
                1 => blk: {
                    if (!s.range(at, 10)) break :blk false;
                    // 每个 PairSet 一个查找缓存的摘要（24 字节）
                    if (!s.checkOps(@as(usize, s.u16At(at + 8)) * 24)) break :blk false;
                    const stride = 2 + valueSize(s.u16At(at + 4)) + valueSize(s.u16At(at + 6));
                    break :blk s.off(at, at + 2, 2, coverage, .{}) and s.offArray(at, at + 8, 2, 2, pairSet, .{stride});
                },
                2 => blk: {
                    if (!s.range(at, 16)) break :blk false;
                    if (!s.off(at, at + 2, 2, coverage, .{}) or !s.off(at, at + 8, 2, classDef, .{}) or !s.off(at, at + 10, 2, classDef, .{})) break :blk false;
                    const stride = valueSize(s.u16At(at + 4)) + valueSize(s.u16At(at + 6));
                    const count = @as(usize, s.u16At(at + 12)) * s.u16At(at + 14);
                    break :blk s.array(at + 16, count, stride) and (stride != 0 or s.checkOps(count));
                },
                else => true,
            },
            // 草书：锚点用时再查
            3 => if (f == 1) s.off(at, at + 2, 2, coverage, .{}) and s.array16(at + 4, 4) else true,
            // 标记对基字 / 连字 / 标记
            4, 5, 6 => if (f == 1) blk: {
                if (!s.range(at, 12)) break :blk false;
                const cols: usize = s.u16At(at + 6);
                if (!s.off(at, at + 2, 2, coverage, .{}) or !s.off(at, at + 4, 2, coverage, .{}) or !s.off(at, at + 8, 2, markArray, .{})) break :blk false;
                break :blk if (kind == 5) s.off(at, at + 10, 2, ligatureArray, .{cols}) else s.off(at, at + 10, 2, anchorMatrix, .{cols});
            } else true,
            7 => s.context(at, f),
            8 => s.chainContext(at, f),
            else => true,
        };
    }

    // ---- GDEF ----

    fn attachList(s: *S, at: usize) bool {
        return s.off(at, at, 2, coverage, .{}) and s.offArray(at, at + 2, 2, 2, glyphArray, .{});
    }

    fn caretValue(s: *S, at: usize) bool {
        return switch (s.format(at) orelse return false) {
            1, 2 => s.range(at, 4),
            3 => s.range(at, 6) and s.off(at, at + 4, 2, device, .{}),
            else => true,
        };
    }

    fn ligGlyph(s: *S, at: usize) bool {
        return s.offArray(at, at, 2, 2, caretValue, .{});
    }

    fn ligCaretList(s: *S, at: usize) bool {
        return s.off(at, at, 2, coverage, .{}) and s.offArray(at, at + 2, 2, 2, ligGlyph, .{});
    }

    fn markGlyphSets(s: *S, at: usize) bool {
        return switch (s.format(at) orelse return false) {
            1 => s.offArray(at, at + 2, 2, 4, coverage, .{}),
            else => true,
        };
    }

    fn gdefTable(s: *S) bool {
        if (!s.range(0, 4) or s.u16At(0) != 1) return false;
        const version = s.u32At(0);
        var size: usize = 12;
        if (version >= 0x00010002) size += 2;
        if (version >= 0x00010003) size += 4;
        if (version >= 0x00010004) size += 20;
        if (!s.range(0, size)) return false;
        const classes_ok = s.off(0, 4, 2, classDef, .{});
        const attach_ok = s.off(0, 6, 2, attachList, .{});
        const carets_ok = s.off(0, 8, 2, ligCaretList, .{});
        const mark_classes_ok = s.off(0, 10, 2, classDef, .{});
        const sets_ok = version < 0x00010002 or s.off(0, 12, 2, markGlyphSets, .{});
        return classes_ok and attach_ok and carets_ok and mark_classes_ok and sets_ok and
            (version < 0x00010003 or s.off(0, 14, 4, varStore, .{}));
    }
};

test "sanitize：系统字体的 GSUB / GPOS / GDEF 都通过；连字偏移越界时整张表不要" {
    const t = std.testing;
    const sfnt = @import("../font/sfnt.zig");
    inline for (.{ "segoeui.ttf", "arial.ttf", "msyh.ttc", "seguiemj.ttf", "SegUIVar.ttf" }) |name| {
        const bytes = try sfnt.loadSystemFontForTest(name);
        defer t.allocator.free(bytes);
        const f = try sfnt.Font.init(bytes, 0);
        inline for (.{ "GSUB", "GPOS" }, .{ Table.gsub, Table.gpos }) |tag, kind| {
            const d = (try f.table(sfnt.tag(tag))) orelse &.{};
            try t.expect(layout(d, kind));
        }
        try t.expect(gdef((try f.table(sfnt.tag("GDEF"))) orelse &.{}));
    }
    // 最小的 GSUB：一个连字查找，连字偏移指到表外
    var gsub = [_]u8{
        0, 1, 0, 0, 0, 10, 0, 12, 0, 14, // 版本、脚本 / 特性 / 查找列表
        0, 0, // 脚本列表：0 个
        0, 0, // 特性列表：0 个
        0, 1, 0, 4, // 查找列表：1 个，在 +4
        0, 4, 0, 0, 0, 1, 0, 8, // 查找：类型 4、一个子表在 +8
        0, 1, 0, 8, 0, 1, 0, 14, // 子表：格式 1、覆盖表 +8、一个连字集 +14
        0, 1, 0, 1, 0, 5, // 覆盖表：字形 5
        0, 1, 0, 4, // 连字集：一个连字 +4
        0, 9, 0, 2, 0, 6, // 连字：字形 9，两个部件
    };
    try t.expect(layout(&gsub, .gsub));
    gsub[42] = 0x0F; // 连字集里的连字偏移改成 0x0F04，指到表外
    try t.expect(!layout(&gsub, .gsub));
}
