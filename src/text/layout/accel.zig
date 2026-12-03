//! 查找的加速数据（同 HarfBuzz 的 hb_ot_layout_lookup_accelerator_t）：建计划时把扩展子表展开，给每个子表和整个查找
//! 各建一份覆盖摘要（同 hb_set_digest_t：三个 64 位掩码，字形号分别右移 4 / 0 / 6 位后取低 6 位定位）。
//! 应用时字形不在摘要里就一定不被覆盖，直接跳过，不用解析子表、二分查覆盖表（摘要有假阳性、没有假阴性）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("common.zig");
const u16At = c.u16At;

pub const Table = enum { gsub, gpos };

pub const Digest = struct {
    masks: [3]u64 = .{ 0, 0, 0 },

    const shifts = [3]u6{ 4, 0, 6 };
    pub const full: Digest = .{ .masks = .{ ~@as(u64, 0), ~@as(u64, 0), ~@as(u64, 0) } };

    pub fn add(d: *Digest, g: u32) void {
        inline for (shifts, 0..) |s, i| d.masks[i] |= @as(u64, 1) << @truncate(g >> s);
    }

    /// 加一段 [a, b]：跨度超过 64 格的层整层设满，否则设上从 a 到 b 的那几位（可能绕回）
    pub fn addRange(d: *Digest, a: u32, b: u32) void {
        inline for (shifts, 0..) |s, i| {
            const lo = a >> s;
            const hi = b >> s;
            if (hi - lo >= 63) {
                d.masks[i] = ~@as(u64, 0);
            } else {
                const ma = @as(u64, 1) << @truncate(lo);
                const mb = @as(u64, 1) << @truncate(hi);
                // 同 hb_set_digest_t::add_range：从 ma 到 mb 的所有位，绕回时取两端
                d.masks[i] |= mb +% (mb -% ma) -% @intFromBool(mb < ma);
            }
        }
    }

    pub fn mayHave(d: Digest, g: u32) bool {
        inline for (shifts, 0..) |s, i| {
            if (d.masks[i] & (@as(u64, 1) << @truncate(g >> s)) == 0) return false;
        }
        return true;
    }

    /// 两个摘要可能有共同的字形（三层都有交集）
    pub fn mayIntersect(d: Digest, o: Digest) bool {
        inline for (0..3) |i| if (d.masks[i] & o.masks[i] == 0) return false;
        return true;
    }

    pub fn merge(d: *Digest, o: Digest) void {
        for (&d.masks, o.masks) |*m, x| m.* |= x;
    }

    /// 覆盖表里的字形（格式 1 / 2）；认不得的格式当成什么都可能有
    pub fn addCoverage(d: *Digest, cov: []const u8) void {
        switch (u16At(cov, 0)) {
            1 => for (0..u16At(cov, 2)) |i| d.add(u16At(cov, 4 + i * 2)),
            2 => for (0..u16At(cov, 2)) |i| {
                const a = u16At(cov, 4 + i * 6);
                const b = u16At(cov, 4 + i * 6 + 2);
                if (a <= b) d.addRange(a, b);
            },
            else => d.* = full,
        }
    }
};

pub const Subtable = struct {
    /// 展开扩展后的类型和数据
    kind: u16,
    data: []const u8,
    digest: Digest,
};

pub const Lookup = struct {
    digest: Digest = .{},
    subtables: []Subtable = &.{},

    pub fn deinit(l: *Lookup, gpa: Allocator) void {
        gpa.free(l.subtables);
    }
};

/// 建一个查找的加速数据
pub fn build(gpa: Allocator, table: Table, l: c.Lookup) Allocator.Error!Lookup {
    const subs = try gpa.alloc(Subtable, l.subtable_count);
    var digest: Digest = .{};
    const ext: u16 = if (table == .gsub) 7 else 9;
    for (subs, 0..) |*s, i| {
        var kind = l.kind;
        var data = l.subtable(i);
        if (kind == ext and u16At(data, 0) == 1) {
            kind = u16At(data, 2);
            data = c.off32(data, 4);
        }
        s.* = .{ .kind = kind, .data = data, .digest = .{} };
        if (coverage(table, kind, data)) |cov| s.digest.addCoverage(cov) else s.digest = .full;
        digest.merge(s.digest);
    }
    return .{ .digest = digest, .subtables = subs };
}

/// 子表的主覆盖表（当前字形必须在里面子表才可能应用）；认不得的返回 null（当成什么都可能有）
fn coverage(table: Table, kind: u16, st: []const u8) ?[]const u8 {
    const f = u16At(st, 0);
    const context_kind: u16 = if (table == .gsub) 5 else 7;
    if (kind == context_kind or kind == context_kind + 1) {
        const chained = kind == context_kind + 1;
        return switch (f) {
            1, 2 => c.off16(st, 2),
            3 => if (!chained) c.off16(st, 6) else c.off16(st, 6 + @as(usize, u16At(st, 2)) * 2),
            else => null,
        };
    }
    return switch (table) {
        // 单个 / 多重 / 替代 / 连字 / 反向链式：覆盖表都在偏移 2
        .gsub => switch (kind) {
            1, 2, 3, 4, 8 => c.off16(st, 2),
            else => null,
        },
        // 单个 / 成对 / 草书 / 标记对基字 / 连字 / 标记：第一个覆盖表在偏移 2（标记类是标记的覆盖）
        .gpos => switch (kind) {
            1, 2, 3, 4, 5, 6 => c.off16(st, 2),
            else => null,
        },
    };
}

test "覆盖摘要：加进去的都在、大多数没加的不在，范围和单个一致" {
    const t = std.testing;
    var d: Digest = .{};
    d.add(100);
    d.addRange(1000, 1020);
    try t.expect(d.mayHave(100));
    for (1000..1021) |g| try t.expect(d.mayHave(@intCast(g)));
    var misses: usize = 0;
    for (0..5000) |g| misses += @intFromBool(!d.mayHave(@intCast(g)));
    try t.expect(misses > 4500);
    // 范围和逐个加的结果一样
    var e: Digest = .{};
    for (1000..1021) |g| e.add(@intCast(g));
    var r: Digest = .{};
    r.addRange(1000, 1020);
    try t.expectEqual(e.masks, r.masks);
    // 绕回的范围：60～70 在 shift 0 层跨过 63
    var w: Digest = .{};
    w.addRange(60, 70);
    var we: Digest = .{};
    for (60..71) |g| we.add(@intCast(g));
    try t.expectEqual(we.masks, w.masks);
}
