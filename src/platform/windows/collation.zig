//! Windows NLS 的语言排序：中文按拼音、数字按数值（"第2章" < "第10章"）、忽略大小写和重音；子串搜索同样忽略大小写和重音。
//! 排序键只在当前系统、当前语言的一次排序里用（系统升级后键可能变），不要存盘。
//! 移植自 world_engine `platform/windows/collation.rs`。
//!
//! 和 Rust 版不同（自己定的）：多了 `order`（CompareStringEx，排少量条目时不用先算键）；locale 为 null 时用用户的默认语言。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");
const Allocator = std.mem.Allocator;

const flags = win.NORM_IGNORECASE | win.NORM_IGNORENONSPACE | win.SORT_DIGITSASNUMBERS;

pub const Collator = struct {
    /// 语言名（以 0 结尾的宽字符）；null 是用户的默认语言
    locale: ?[win.LOCALE_NAME_MAX_LENGTH:0]u16 = null,

    /// 按语言名（"zh-CN"、"en-US"）建；null 用用户的默认语言
    pub fn init(locale: ?[]const u8) root.CollationError!Collator {
        const tag = locale orelse return .{};
        var buf: [win.LOCALE_NAME_MAX_LENGTH:0]u16 = @splat(0);
        if (tag.len >= buf.len or std.mem.findScalar(u8, tag, 0) != null) return error.InvalidLocale;
        const n = std.unicode.utf8ToUtf16Le(&buf, tag) catch return error.InvalidLocale;
        buf[n] = 0;
        if (win.IsValidLocaleName(&buf) == 0) return error.InvalidLocale;
        return .{ .locale = buf };
    }

    fn name(self: *const Collator) ?[*:0]const u16 {
        return if (self.locale) |*l| l else null;
    }

    /// 排序键：按字节比较键的大小就是按语言比较原文。调用方用 gpa 释放
    pub fn sortKey(self: *const Collator, gpa: Allocator, text: []const u8) root.CollationError![]u8 {
        const w = try std.unicode.utf8ToUtf16LeAllocZ(gpa, text);
        defer gpa.free(w);
        // 空串传 1 个单元（结尾的 0），长度 0 会被当成参数错误
        const len: i32 = std.math.cast(i32, @max(w.len, 1)) orelse return error.OutOfMemory;
        const count = win.LCMapStringEx(self.name(), win.LCMAP_SORTKEY | flags, w.ptr, len, null, 0, null, null, 0);
        if (count <= 0) return error.CollationFailed;
        const key = try gpa.alloc(u8, @intCast(count));
        errdefer gpa.free(key);
        // LCMAP_SORTKEY 的输出容量和返回值都以字节计
        const written = win.LCMapStringEx(self.name(), win.LCMAP_SORTKEY | flags, w.ptr, len, key.ptr, count, null, null, 0);
        if (written <= 0) return error.CollationFailed;
        return gpa.realloc(key, @intCast(written)) catch key[0..@intCast(written)];
    }

    /// 直接比两段文字（排少量条目时用；多的先算 `sortKey`）
    pub fn order(self: *const Collator, gpa: Allocator, a: []const u8, b: []const u8) root.CollationError!std.math.Order {
        const wa = try std.unicode.utf8ToUtf16LeAllocZ(gpa, a);
        defer gpa.free(wa);
        const wb = try std.unicode.utf8ToUtf16LeAllocZ(gpa, b);
        defer gpa.free(wb);
        return switch (win.CompareStringEx(self.name(), flags, wa.ptr, -1, wb.ptr, -1, null, null, 0)) {
            win.CSTR_LESS_THAN => .lt,
            win.CSTR_EQUAL => .eq,
            win.CSTR_GREATER_THAN => .gt,
            else => error.CollationFailed,
        };
    }

    /// 菜单和列表按名称前缀定位。保留重音差别，按本机语言忽略大小写。
    pub fn startsWith(self: *const Collator, gpa: Allocator, text: []const u8, prefix: []const u8) root.CollationError!bool {
        return self.find(gpa, text, prefix, win.FIND_STARTSWITH | win.NORM_IGNORECASE);
    }

    /// `text` 里有没有 `keyword`（忽略大小写和重音）；空关键字算有
    pub fn contains(self: *const Collator, gpa: Allocator, text: []const u8, keyword: []const u8) root.CollationError!bool {
        return self.find(gpa, text, keyword, win.FIND_FROMSTART | win.NORM_IGNORECASE | win.NORM_IGNORENONSPACE);
    }

    fn find(self: *const Collator, gpa: Allocator, text: []const u8, keyword: []const u8, mode: win.DWORD) root.CollationError!bool {
        if (keyword.len == 0) return true;
        if (text.len == 0) return false;
        const wt = try std.unicode.utf8ToUtf16LeAllocZ(gpa, text);
        defer gpa.free(wt);
        const wk = try std.unicode.utf8ToUtf16LeAllocZ(gpa, keyword);
        defer gpa.free(wk);
        return win.FindNLSStringEx(self.name(), mode, wt.ptr, @intCast(wt.len), wk.ptr, @intCast(wk.len), null, null, null, 0) >= 0;
    }
};

test "排序规则：中文按拼音、数字按数值、忽略大小写和重音；搜索也忽略" {
    const gpa = std.testing.allocator;
    const col = try Collator.init("zh-CN");
    const S = struct {
        fn key(c: *const Collator, s: []const u8) ![]u8 {
            return c.sortKey(std.testing.allocator, s);
        }
        fn less(c: *const Collator, a: []const u8, b: []const u8) !bool {
            const ka = try key(c, a);
            defer std.testing.allocator.free(ka);
            const kb = try key(c, b);
            defer std.testing.allocator.free(kb);
            return std.mem.order(u8, ka, kb) == .lt;
        }
    };
    try std.testing.expect(try S.less(&col, "第2章", "第10章"));
    try std.testing.expect(try S.less(&col, "陈", "林"));
    const a = try S.key(&col, "Ångström");
    defer gpa.free(a);
    const b = try S.key(&col, "ANGSTROM");
    defer gpa.free(b);
    try std.testing.expectEqualSlices(u8, a, b);
    const empty = try S.key(&col, "");
    defer gpa.free(empty);

    try std.testing.expectEqual(std.math.Order.lt, try col.order(gpa, "第2章", "第10章"));
    try std.testing.expectEqual(std.math.Order.eq, try col.order(gpa, "Ångström", "angstrom"));
    try std.testing.expect(try col.contains(gpa, "海运 Ångström", "ang"));
    try std.testing.expect(!try col.contains(gpa, "订单", "物流"));
    try std.testing.expect(try col.contains(gpa, "订单", ""));

    // 格式对的 BCP-47 标签（哪怕不存在，如 "not-a-locale-xx"）系统都认，只有格式错的不认
    try std.testing.expectError(error.InvalidLocale, Collator.init("zh CN!"));
    try std.testing.expectError(error.InvalidLocale, Collator.init("a\x00b"));
    const user = try Collator.init(null);
    try std.testing.expectEqual(std.math.Order.lt, try user.order(gpa, "a", "b"));
}
