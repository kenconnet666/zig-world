//! sfnt 容器：TrueType / OpenType 字体文件的表目录，字体集（.ttc）里取第几个字体。
//! 字体数据不拷贝，所有表都是对原始字节的视图；读数一律大端、带边界检查，坏文件返回 error.Malformed 不越界。
//! 按 OpenType 规范（https://learn.microsoft.com/typography/opentype/spec/otff）写，对照 read-fonts（fontations，MIT / Apache-2.0）的 table_directory / collections。
const std = @import("std");

pub const Error = error{
    /// 数据不完整或自相矛盾
    Malformed,
    /// 要的表不在这个字体里
    MissingTable,
    /// 认得但还没实现的格式
    Unsupported,
};

/// 四字节表名
pub const Tag = u32;

pub fn tag(comptime s: *const [4]u8) Tag {
    return std.mem.readInt(u32, s, .big);
}

// ─── 大端读数（越界返回 Malformed） ───

pub fn read(comptime T: type, data: []const u8, offset: usize) Error!T {
    const n = @sizeOf(T);
    if (offset > data.len or data.len - offset < n) return error.Malformed;
    return std.mem.readInt(T, data[offset..][0..n], .big);
}

pub fn slice(data: []const u8, offset: usize, len: usize) Error![]const u8 {
    if (offset > data.len or data.len - offset < len) return error.Malformed;
    return data[offset..][0..len];
}

/// 四舍五入，正好一半时往 +∞ 进（-4.5 → -4）。HarfBuzz 把 roundf 全部换成 floor(x + 0.5)，整形结果要和它一致就都用这个
pub fn roundHalfUp(x: f32) f32 {
    return @floatCast(@floor(@as(f64, x) + 0.5));
}

/// F2Dot14 定点数（复合字形的缩放矩阵）
pub fn f2dot14(v: i16) f32 {
    return @as(f32, @floatFromInt(v)) / 16384.0;
}

const TableRecord = struct { tag: Tag, offset: u32, length: u32 };

/// 一个字体：原始字节（整个文件，字体集里的偏移也相对文件头）+ 表目录
pub const Font = struct {
    data: []const u8,
    records: []const u8,
    num_tables: u16,

    /// 版本号：0x00010000 或 'true' 是 TrueType 轮廓，'OTTO' 是 CFF 轮廓
    sfnt_version: u32,

    /// `data` 是整个文件；`index` 只对字体集有意义（单个字体文件只能是 0）
    pub fn init(data: []const u8, index: u32) Error!Font {
        const offset: usize = if (try read(u32, data, 0) == tag("ttcf")) blk: {
            const fonts = try read(u32, data, 8);
            if (index >= fonts) return error.Malformed;
            break :blk try read(u32, data, 12 + 4 * @as(usize, index));
        } else blk: {
            if (index != 0) return error.Malformed;
            break :blk 0;
        };
        const version = try read(u32, data, offset);
        if (version != 0x00010000 and version != tag("true") and version != tag("OTTO")) return error.Malformed;
        const num = try read(u16, data, offset + 4);
        return .{ .data = data, .records = try slice(data, offset + 12, @as(usize, num) * 16), .num_tables = num, .sfnt_version = version };
    }

    /// 文件里有几个字体（字体集 > 1，单个字体 1）
    pub fn count(data: []const u8) Error!u32 {
        return if (try read(u32, data, 0) == tag("ttcf")) try read(u32, data, 8) else 1;
    }

    fn record(f: *const Font, i: usize) TableRecord {
        const r = f.records[i * 16 ..][0..16];
        return .{ .tag = std.mem.readInt(u32, r[0..4], .big), .offset = std.mem.readInt(u32, r[8..12], .big), .length = std.mem.readInt(u32, r[12..16], .big) };
    }

    /// 表的字节；没有返回 null，越界返回 Malformed
    pub fn table(f: *const Font, t: Tag) Error!?[]const u8 {
        // 表目录按 tag 升序排好的（规范要求），二分查
        var lo: usize = 0;
        var hi: usize = f.num_tables;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const r = f.record(mid);
            if (r.tag == t) return try slice(f.data, r.offset, r.length);
            if (r.tag < t) lo = mid + 1 else hi = mid;
        }
        // 个别字体没排序：退回线性查
        for (0..f.num_tables) |i| {
            const r = f.record(i);
            if (r.tag == t) return try slice(f.data, r.offset, r.length);
        }
        return null;
    }

    pub fn requireTable(f: *const Font, t: Tag) Error![]const u8 {
        return (try f.table(t)) orelse error.MissingTable;
    }

    /// 轮廓是 TrueType 二次曲线（glyf）还是 CFF 三次曲线
    pub fn hasCff(f: *const Font) bool {
        return f.sfnt_version == tag("OTTO");
    }
};

/// 测试用：读系统字体（不在就跳过）
pub fn loadSystemFontForTest(name: []const u8) ![]u8 {
    const path = try std.testing.allocator.print("C:\\Windows\\Fonts\\{s}", .{name});
    defer std.testing.allocator.free(path);
    return std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, std.testing.allocator, .limited(64 << 20)) catch return error.SkipZigTest;
}

test "sfnt：单个字体和字体集的表目录" {
    const t = std.testing;
    const segoe = try loadSystemFontForTest("segoeui.ttf");
    defer t.allocator.free(segoe);
    try t.expectEqual(1, try Font.count(segoe));
    const f = try Font.init(segoe, 0);
    try t.expect(!f.hasCff());
    try t.expect((try f.table(tag("cmap"))) != null);
    try t.expect((try f.table(tag("glyf"))) != null);
    try t.expectEqual(null, try f.table(tag("CFF ")));
    try t.expectError(error.Malformed, Font.init(segoe, 1));

    const yahei = try loadSystemFontForTest("msyh.ttc");
    defer t.allocator.free(yahei);
    // 微软雅黑字体集：雅黑和雅黑 UI
    try t.expectEqual(2, try Font.count(yahei));
    for (0..2) |i| {
        const y = try Font.init(yahei, @intCast(i));
        try t.expect((try y.table(tag("head"))) != null);
    }
    try t.expectError(error.Malformed, Font.init(yahei, 2));
    // 截断的文件不越界
    try t.expectError(error.Malformed, Font.init(segoe[0..20], 0));
}
