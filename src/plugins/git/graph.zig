//! 提交图的分道（同 IDEA 的 Git 日志、`git log --graph`）：提交按日志的顺序一行一个，每行算出提交的点在第几道、
//! 上半行和下半行各有哪些线段（直通的道、合进这个提交的分支、分出去的合并父提交）。界面按行画（只画看得见的行）。
//!
//! 做法：从上往下扫，每一道记着“下面等哪个提交”。轮到一个提交时，它落在等它的第一道（没人等就占第一条空道）；
//! 别的也在等它的道在上半行斜着合过来；第一个父提交接着走这一道，其余父提交各占一道（已经有道在等它就连过去），下半行斜着分出去。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Commit = @import("repo.zig").Commit;

/// 一段线：从第 from 道到第 to 道（上半行是行顶 → 点的高度，下半行是点的高度 → 行底）
pub const Segment = struct { from: u16, to: u16 };

pub const Row = struct {
    /// 提交的点在第几道
    lane: u16,
    top: []const Segment,
    bottom: []const Segment,
    /// 这一行用到的道数（画图的宽）
    width: u16,
};

/// 按日志的顺序算每一行（都在 a 里）；父提交不在日志里的（日志截断了）那一道往下走到底
pub fn layout(a: Allocator, commits: []const Commit) ![]const Row {
    const rows = try a.alloc(Row, commits.len);
    var lanes: std.ArrayList(?[]const u8) = .empty;
    var top: std.ArrayList(Segment) = .empty;
    var bottom: std.ArrayList(Segment) = .empty;
    var fresh: std.ArrayList(bool) = .empty;
    for (commits, rows) |c, *row| {
        top.clearRetainingCapacity();
        bottom.clearRetainingCapacity();
        // 落在等它的第一道；没人等就占第一条空道
        var col: ?usize = null;
        for (lanes.items, 0..) |want, i| if (want) |h| if (std.mem.eql(u8, h, c.hash)) {
            col = i;
            break;
        };
        const at = col orelse free: {
            for (lanes.items, 0..) |want, i| if (want == null) break :free i;
            try lanes.append(a, null);
            break :free lanes.items.len - 1;
        };
        // 上半行：等它的道合到点上，别的直通
        for (lanes.items, 0..) |want, i| if (want) |h| {
            const to = if (std.mem.eql(u8, h, c.hash)) at else i;
            try top.append(a, .{ .from = @intCast(i), .to = @intCast(to) });
        };
        for (lanes.items) |*want| if (want.*) |h| if (std.mem.eql(u8, h, c.hash)) {
            want.* = null;
        };
        // 下半行：第一个父提交接着走这一道，其余的各占一道
        try fresh.resize(a, lanes.items.len);
        @memset(fresh.items, false);
        lanes.items[at] = if (c.parents.len > 0) c.parents[0] else null;
        for (c.parents[@min(1, c.parents.len)..]) |p| {
            var j: ?usize = null;
            for (lanes.items, 0..) |want, i| if (want) |h| if (std.mem.eql(u8, h, p)) {
                j = i;
                break;
            };
            const lane = j orelse free: {
                for (lanes.items, 0..) |want, i| if (want == null and i != at) break :free i;
                try lanes.append(a, null);
                try fresh.append(a, false);
                break :free lanes.items.len - 1;
            };
            if (j == null) {
                lanes.items[lane] = p;
                fresh.items[lane] = true;
            }
            try bottom.append(a, .{ .from = @intCast(at), .to = @intCast(lane) });
        }
        for (lanes.items, 0..) |want, i| if (want != null and !fresh.items[i]) {
            try bottom.append(a, .{ .from = @intCast(i), .to = @intCast(i) });
        };
        // 末尾的空道不算宽
        while (lanes.items.len > 0 and lanes.items[lanes.items.len - 1] == null) _ = lanes.pop();
        var width: usize = at + 1;
        for (top.items) |s| width = @max(width, @as(usize, s.from) + 1);
        for (bottom.items) |s| width = @max(width, @as(usize, @max(s.from, s.to)) + 1);
        row.* = .{ .lane = @intCast(at), .top = try a.dupe(Segment, top.items), .bottom = try a.dupe(Segment, bottom.items), .width = @intCast(width) };
    }
    return rows;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

fn commit(hash: []const u8, parents: []const []const u8) Commit {
    return .{ .hash = hash, .parents = parents, .author = "", .date = "", .refs = "", .subject = "" };
}

test "提交图：一条直线都在第 0 道；合并提交分出第二道、分支的提交在第 1 道、最后合回第 0 道" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // m 合并了 b（dev 上的）和 a2（main 上的），两条线都来自 a1
    const log = [_]Commit{
        commit("m", &.{ "a2", "b" }),
        commit("b", &.{"a1"}),
        commit("a2", &.{"a1"}),
        commit("a1", &.{}),
    };
    const rows = try layout(arena.allocator(), &log);
    try testing.expectEqual(@as(u16, 0), rows[0].lane);
    // m：下半行第 0 道直通（等 a2），分出第 1 道（等 b）
    try testing.expectEqual(@as(usize, 2), rows[0].bottom.len);
    try testing.expectEqual(Segment{ .from = 0, .to = 1 }, rows[0].bottom[0]);
    // b 在第 1 道，接着等 a1
    try testing.expectEqual(@as(u16, 1), rows[1].lane);
    // a2 在第 0 道
    try testing.expectEqual(@as(u16, 0), rows[2].lane);
    // a1：第 0、1 道都在等它，第 1 道在上半行合到第 0 道
    try testing.expectEqual(@as(u16, 0), rows[3].lane);
    var merged = false;
    for (rows[3].top) |s| if (s.from == 1 and s.to == 0) {
        merged = true;
    };
    try testing.expect(merged);
    try testing.expectEqual(@as(usize, 0), rows[3].bottom.len);
    try testing.expectEqual(@as(u16, 2), rows[1].width);
}

test "提交图：没人等的提交（另一个分支的头）占空道；父提交不在日志里的道一直走到底" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const log = [_]Commit{
        commit("x", &.{"base"}),
        commit("y", &.{"base"}),
    };
    const rows = try layout(arena.allocator(), &log);
    try testing.expectEqual(@as(u16, 0), rows[0].lane);
    // y 没人等，第 0 道在等 base，所以 y 占第 1 道
    try testing.expectEqual(@as(u16, 1), rows[1].lane);
    try testing.expectEqual(@as(usize, 2), rows[1].bottom.len);
}
