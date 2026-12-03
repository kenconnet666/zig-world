//! Unicode 字符属性（Unicode 18.0）：一般类别、规范组合类、脚本（ISO 15924 四字母代码）、镜像字符、规范分解（一步）与组合。
//! 整形、双向、换行共用；表由 `zig build gen-unicode` 从 third_party/unicode 生成（data.zig、双向和换行的 segment_data.zig）。
//! 韩文音节的分解和组合按 Unicode 规范第 3.12 节的算法算，不进表。
const std = @import("std");
const data = @import("data.zig");
const segment_data = @import("segment_data.zig");
/// 双向算法（UAX #9）
pub const bidi = @import("bidi.zig");
/// 换行（UAX #14）
pub const line_break = @import("line_break.zig");

pub const GeneralCategory = data.GeneralCategory;

inline fn lookup(comptime index: anytype, comptime blocks: anytype, cp: u21) u8 {
    if (cp > 0x10FFFF) return 0;
    return blocks[index[cp / data.block]][cp % data.block];
}

pub fn generalCategory(cp: u21) GeneralCategory {
    if (cp > 0x10FFFF) return .Cn;
    return @enumFromInt(lookup(data.gc_index, data.gc_blocks, cp));
}

pub fn combiningClass(cp: u21) u8 {
    return lookup(data.ccc_index, data.ccc_blocks, cp);
}

/// 脚本的四字母代码（大端拼成的 u32，同 OpenType 标签：`Latn`、`Hani`；没分配的码点是 `Zzzz`）
pub fn script(cp: u21) u32 {
    return std.mem.readInt(u32, data.script_tags[lookup(data.sc_index, data.sc_blocks, cp)], .big);
}

/// Emoji_Presentation：默认按表情（彩色）显示的字
pub fn emojiPresentation(cp: u21) bool {
    const r = &segment_data.emoji_presentation;
    var lo: usize = 0;
    var hi: usize = r.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (cp < r[mid][0]) hi = mid else if (cp > r[mid][1]) lo = mid + 1 else return true;
    }
    return false;
}

pub fn isMark(c: GeneralCategory) bool {
    return c == .Mn or c == .Mc or c == .Me;
}

/// 双向镜像的字符（`(` → `)`）；没有返回 null
pub fn mirror(cp: u21) ?u21 {
    const i = std.sort.binarySearch([2]u21, &data.mirrors, cp, struct {
        fn cmp(k: u21, e: [2]u21) std.math.Order {
            return std.math.order(k, e[0]);
        }
    }.cmp) orelse return null;
    return data.mirrors[i][1];
}

// 韩文音节（Unicode 第 3.12 节）
const s_base = 0xAC00;
const l_base = 0x1100;
const v_base = 0x1161;
const t_base = 0x11A7;
const l_count = 19;
const v_count = 21;
const t_count = 28;
const n_count = v_count * t_count;
const s_count = l_count * n_count;

pub const Decomposition = struct { a: u21, b: u21 = 0 };

/// 规范分解的一步：两个码点，或一个（b 是 0）；没有分解返回 null
pub fn decompose(cp: u21) ?Decomposition {
    if (cp >= s_base and cp < s_base + s_count) {
        const si = cp - s_base;
        if (si % t_count != 0) return .{ .a = @intCast(s_base + (si / t_count) * t_count), .b = @intCast(t_base + si % t_count) };
        return .{ .a = @intCast(l_base + si / n_count), .b = @intCast(v_base + (si % n_count) / t_count) };
    }
    const i = std.sort.binarySearch([3]u21, &data.decompositions, cp, struct {
        fn cmp(k: u21, e: [3]u21) std.math.Order {
            return std.math.order(k, e[0]);
        }
    }.cmp) orelse return null;
    const e = data.decompositions[i];
    return .{ .a = e[1], .b = e[2] };
}

/// 规范组合：a + b → 一个码点（排除了 Full_Composition_Exclusion）；不能组合返回 null
pub fn compose(a: u21, b: u21) ?u21 {
    if (a >= l_base and a < l_base + l_count and b >= v_base and b < v_base + v_count)
        return @intCast(s_base + (@as(u32, a) - l_base) * n_count + (@as(u32, b) - v_base) * t_count);
    if (a >= s_base and a <= s_base + s_count - t_count and b > t_base and b < t_base + t_count and (a - s_base) % t_count == 0)
        return @intCast(@as(u32, a) + (b - t_base));
    const i = std.sort.binarySearch([3]u21, &data.compositions, [2]u21{ a, b }, struct {
        fn cmp(k: [2]u21, e: [3]u21) std.math.Order {
            if (k[0] != e[0]) return std.math.order(k[0], e[0]);
            return std.math.order(k[1], e[1]);
        }
    }.cmp) orelse return null;
    return data.compositions[i][2];
}

test {
    _ = bidi;
    _ = line_break;
}

test "Unicode 属性：类别、组合类、脚本、镜像、分解与组合（含韩文音节）" {
    const t = std.testing;
    try t.expectEqual(GeneralCategory.Lu, generalCategory('A'));
    try t.expectEqual(GeneralCategory.Mn, generalCategory(0x0301));
    try t.expectEqual(GeneralCategory.Cn, generalCategory(0x0378));
    try t.expectEqual(GeneralCategory.Lo, generalCategory(0x4E00)); // 统一汉字是范围行
    try t.expectEqual(@as(u8, 230), combiningClass(0x0301));
    try t.expectEqual(@as(u8, 0), combiningClass('a'));
    const tag = struct {
        fn f(comptime s: *const [4]u8) u32 {
            return std.mem.readInt(u32, s, .big);
        }
    }.f;
    try t.expectEqual(tag("Latn"), script('a'));
    try t.expectEqual(tag("Hani"), script(0x4E00));
    try t.expectEqual(tag("Hebr"), script(0x05D0));
    try t.expectEqual(tag("Zinh"), script(0x0301));
    try t.expectEqual(tag("Zyyy"), script(' '));
    try t.expectEqual(tag("Zzzz"), script(0x0378));
    try t.expectEqual(@as(?u21, ')'), mirror('('));
    try t.expectEqual(@as(?u21, null), mirror('a'));
    try t.expectEqual(Decomposition{ .a = 'e', .b = 0x0301 }, decompose(0x00E9).?);
    try t.expectEqual(@as(?u21, 0x00E9), compose('e', 0x0301));
    // 单个码点的分解（U+212B 埃 → U+00C5）不能反过来组合
    try t.expectEqual(Decomposition{ .a = 0x00C5 }, decompose(0x212B).?);
    // 组合排除（U+0958 天城文 qa 有分解、但不组合）
    try t.expect(decompose(0x0958) != null);
    try t.expectEqual(@as(?u21, null), compose(0x0915, 0x093C));
    // 韩文：한 = ᄒ + ᅡ + ᆫ
    try t.expectEqual(Decomposition{ .a = 0xD558, .b = 0x11AB }, decompose(0xD55C).?);
    try t.expectEqual(Decomposition{ .a = 0x1112, .b = 0x1161 }, decompose(0xD558).?);
    try t.expectEqual(@as(?u21, 0xD558), compose(0x1112, 0x1161));
    try t.expectEqual(@as(?u21, 0xD55C), compose(0xD558, 0x11AB));
}
