//! 两份文字逐行比较，得出新文字里的改动行（行号栏的版本控制标记用：HEAD 的内容对缓冲区，打字时就更新，不用先保存）。
//! 算法是 Myers 的 O((N+M)D) 贪心 + 回溯（同 git diff 的默认算法）：先去掉相同的开头和结尾，中间段每一步只存用到的那段 V
//!（O(D²) 的内存）；差别太大（D 超过上限）时把中间段整个当成修改。行先散列成 u64 再比。
const std = @import("std");
const Allocator = std.mem.Allocator;

/// 新文字里的一段改动：从第 line 行（0 起）开始 count 行；deleted 时 count 是 0，表示 line 这一行的上边删了行
pub const Change = struct {
    line: u32,
    count: u32,
    kind: Kind,
    pub const Kind = enum { added, modified, deleted };
};

/// 中间段的编辑距离超过它就不细比了（自己定的：几千行的整篇改写没必要逐行标）
const max_d = 4000;

pub fn lineChanges(a: Allocator, old: []const u8, new: []const u8) ![]const Change {
    const xs = try hashLines(a, old);
    const ys = try hashLines(a, new);
    // 相同的开头、结尾
    var pre: usize = 0;
    while (pre < xs.len and pre < ys.len and xs[pre] == ys[pre]) pre += 1;
    var suf: usize = 0;
    while (suf < xs.len - pre and suf < ys.len - pre and xs[xs.len - 1 - suf] == ys[ys.len - 1 - suf]) suf += 1;
    const ax = xs[pre .. xs.len - suf];
    const by = ys[pre .. ys.len - suf];
    var out: std.ArrayList(Change) = .empty;
    if (ax.len == 0 and by.len == 0) return out.items;
    const ops = myers(a, ax, by) catch |e| switch (e) {
        error.TooDifferent => {
            try out.append(a, whole(pre, ax.len, by.len));
            return out.items;
        },
        else => return e,
    };
    // 连续的插入 / 删除合成一段：只有插入是新增，只有删除是删除，都有是修改（新文字里插入的那几行）
    var y: usize = pre;
    var ins: usize = 0;
    var del: usize = 0;
    for (ops) |op| {
        if (op == .equal) {
            if (ins > 0 or del > 0) try out.append(a, hunk(y - ins, ins, del));
            ins = 0;
            del = 0;
            y += 1;
            continue;
        }
        if (op == .insert) {
            ins += 1;
            y += 1;
        } else del += 1;
    }
    if (ins > 0 or del > 0) try out.append(a, hunk(y - ins, ins, del));
    return out.items;
}

fn hunk(at: usize, ins: usize, del: usize) Change {
    return .{ .line = @intCast(at), .count = @intCast(ins), .kind = if (del == 0) .added else if (ins == 0) .deleted else .modified };
}

fn whole(at: usize, del: usize, ins: usize) Change {
    return hunk(at, ins, del);
}

/// 每行（去掉结尾的 \r）的散列；结尾的换行不算新的一行
fn hashLines(a: Allocator, text: []const u8) ![]const u64 {
    var out: std.ArrayList(u64) = .empty;
    if (text.len == 0) return out.items;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| try out.append(a, std.hash.Wyhash.hash(0, std.mem.trimEnd(u8, line, "\r")));
    if (text[text.len - 1] == '\n') _ = out.pop();
    return out.items;
}

const Op = enum { equal, insert, delete };

/// 编辑脚本（按旧 → 新的顺序）
fn myers(a: Allocator, xs: []const u64, ys: []const u64) ![]const Op {
    const n: isize = @intCast(xs.len);
    const m: isize = @intCast(ys.len);
    const max: isize = n + m;
    const off: usize = @intCast(max + 1);
    const v = try a.alloc(isize, @intCast(2 * max + 3));
    @memset(v, 0);
    // trace[d] 是第 d 步开始时 V 在 [-d, d] 的值
    var trace: std.ArrayList([]const isize) = .empty;
    var found: ?isize = null;
    var d: isize = 0;
    outer: while (d <= max) : (d += 1) {
        if (d > max_d) return error.TooDifferent;
        const lo: usize = off - @as(usize, @intCast(d));
        try trace.append(a, try a.dupe(isize, v[lo .. lo + @as(usize, @intCast(2 * d + 1))]));
        var k: isize = -d;
        while (k <= d) : (k += 2) {
            const ki: usize = @intCast(@as(isize, @intCast(off)) + k);
            var x: isize = if (k == -d or (k != d and v[ki - 1] < v[ki + 1])) v[ki + 1] else v[ki - 1] + 1;
            var y = x - k;
            while (x < n and y < m and xs[@intCast(x)] == ys[@intCast(y)]) {
                x += 1;
                y += 1;
            }
            v[ki] = x;
            if (x >= n and y >= m) {
                found = d;
                break :outer;
            }
        }
    }
    const total = found orelse return error.TooDifferent;
    // 回溯
    var ops: std.ArrayList(Op) = .empty;
    var x = n;
    var y = m;
    var step = total;
    while (step > 0) : (step -= 1) {
        const saved = trace.items[@intCast(step)];
        const at = struct {
            fn get(s: []const isize, dd: isize, k: isize) isize {
                return s[@intCast(k + dd)];
            }
        }.get;
        const k = x - y;
        const prev_k = if (k == -step or (k != step and at(saved, step, k - 1) < at(saved, step, k + 1))) k + 1 else k - 1;
        const prev_x = at(saved, step, prev_k);
        const prev_y = prev_x - prev_k;
        while (x > prev_x and y > prev_y) {
            try ops.append(a, .equal);
            x -= 1;
            y -= 1;
        }
        try ops.append(a, if (x == prev_x) .insert else .delete);
        x = prev_x;
        y = prev_y;
    }
    while (x > 0 and y > 0) {
        try ops.append(a, .equal);
        x -= 1;
        y -= 1;
    }
    std.mem.reverse(Op, ops.items);
    return ops.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "逐行比较：新增、修改、删除各是一段；相同的开头结尾不算；CRLF 和 LF 一样" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const old = "a\nb\nc\nd\ne\nf\n";
    // 在 b 后加两行、改 d、删 f
    const new = "a\nb\nx\ny\nc\nD\ne\n";
    const ch = try lineChanges(a, old, new);
    try testing.expectEqual(@as(usize, 3), ch.len);
    try testing.expectEqual(Change{ .line = 2, .count = 2, .kind = .added }, ch[0]);
    try testing.expectEqual(Change{ .line = 5, .count = 1, .kind = .modified }, ch[1]);
    try testing.expectEqual(Change{ .line = 7, .count = 0, .kind = .deleted }, ch[2]);
    try testing.expectEqual(@as(usize, 0), (try lineChanges(a, "a\r\nb\r\n", "a\nb\n")).len);
    // 全新的文件：整篇新增
    const fresh = try lineChanges(a, "", "x\ny\n");
    try testing.expectEqual(Change{ .line = 0, .count = 2, .kind = .added }, fresh[0]);
}

test "逐行比较：散布的多处修改和大文件里的一处修改" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var old: std.ArrayList(u8) = .empty;
    var new: std.ArrayList(u8) = .empty;
    for (0..5000) |i| {
        try old.print(a, "line {d}\n", .{i});
        if (i == 2500) try new.appendSlice(a, "changed\n") else try new.print(a, "line {d}\n", .{i});
        if (i == 4000) try new.appendSlice(a, "inserted\n");
    }
    const ch = try lineChanges(a, old.items, new.items);
    try testing.expectEqual(@as(usize, 2), ch.len);
    try testing.expectEqual(Change{ .line = 2500, .count = 1, .kind = .modified }, ch[0]);
    try testing.expectEqual(Change{ .line = 4001, .count = 1, .kind = .added }, ch[1]);
}
