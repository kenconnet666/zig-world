//! Unicode 双向算法（UAX #9，Unicode 18.0）：按字符的双向类别算出每个字符的嵌入层级，再按行重排成视觉顺序。
//! 规则号和 UAX #9 一致：P2–P3 段落层级；X1–X8 显式嵌入、覆盖、隔离（状态栈深 125）；X9 去掉嵌入类字符和 BN；
//! X10 分隔离运行序列，各自跑 W1–W7、N0（成对括号，栈深 63，含 U+2329/U+3008 等规范等价）、N1–N2、I1–I2；
//! 按行 L1（行尾和分隔符前的空白回到段落层级）和 L2（从最高层级往下逐层反转）。
//! 被 X9 去掉的字符（第 5.2 节“保留 BN 和显式格式字符”的做法）取前一个字符的层级，用 `removed` 判断。
//! 按类别工作（码点只用来配括号），BidiTest 可以直接喂类别序列。
const std = @import("std");
const Allocator = std.mem.Allocator;
const data = @import("segment_data.zig");

pub const Class = data.BidiClass;

pub fn class(cp: u21) Class {
    if (cp > 0x10FFFF) return .L;
    return @enumFromInt(data.bidi_blocks[data.bidi_index[cp / data.block]][cp % data.block]);
}

/// 段落方向：指定，或按 P2–P3 取第一个强字符（没有就是从左到右）
pub const Direction = enum { ltr, rtl, auto };

const max_depth = 125;
const max_bracket_stack = 63;

/// X9 去掉的类别
pub fn removed(c: Class) bool {
    return switch (c) {
        .RLE, .LRE, .RLO, .LRO, .PDF, .BN => true,
        else => false,
    };
}

fn isIsolateInitiator(c: Class) bool {
    return c == .LRI or c == .RLI or c == .FSI;
}

/// 中性和隔离格式字符（N1 / N2 的 NI）
fn isNeutral(c: Class) bool {
    return switch (c) {
        .B, .S, .WS, .ON, .LRI, .RLI, .FSI, .PDI => true,
        else => false,
    };
}

/// P2–P3：[start, end) 里第一个强字符（跳过隔离内容）的方向，0 或 1；没有返回 null
fn firstStrong(classes: []const Class, start: usize, end: usize) ?u1 {
    var depth: usize = 0;
    for (classes[start..end]) |c| switch (c) {
        .LRI, .RLI, .FSI => depth += 1,
        .PDI => depth -|= 1,
        .L => if (depth == 0) return 0,
        .R, .AL => if (depth == 0) return 1,
        // 到段落分隔符为止
        .B => return null,
        else => {},
    };
    return null;
}

/// 按 P2–P3 算段落层级
pub fn paragraphLevel(classes: []const Class, direction: Direction) u8 {
    return switch (direction) {
        .ltr => 0,
        .rtl => 1,
        .auto => firstStrong(classes, 0, classes.len) orelse 0,
    };
}

/// 一个段落（不含中间的段落分隔符，可以以它结尾）的层级写进 levels，返回段落层级。
/// codepoints 给了才做 N0 的成对括号（长度同 classes）。
pub fn resolveParagraph(gpa: Allocator, classes: []const Class, codepoints: ?[]const u21, direction: Direction, levels: []u8) Allocator.Error!u8 {
    std.debug.assert(levels.len == classes.len);
    const para = paragraphLevel(classes, direction);
    const n = classes.len;
    if (n == 0) return para;
    var r: Resolver = try .init(gpa, classes, codepoints, para, levels);
    defer r.deinit();
    r.explicit();
    try r.runSequences();
    r.fillRemoved();
    return para;
}

pub const Bracket = struct { pair: u21, open: bool };

/// 成对括号（Bidi_Paired_Bracket）：配对的码点和是不是开括号；不是括号返回 null
pub fn pairedBracket(cp: u21) ?Bracket {
    const i = std.sort.binarySearch([3]u21, &data.brackets, cp, struct {
        fn cmp(key: u21, e: [3]u21) std.math.Order {
            return std.math.order(key, e[0]);
        }
    }.cmp) orelse return null;
    return .{ .pair = data.brackets[i][1], .open = data.brackets[i][2] == 1 };
}

/// 整段文字：按 P1 在段落分隔符后切段，每段各自算层级（auto 时每段各自定方向）
pub fn resolve(gpa: Allocator, classes: []const Class, codepoints: ?[]const u21, direction: Direction, levels: []u8) Allocator.Error!void {
    var start: usize = 0;
    while (start < classes.len) {
        var end = start;
        while (end < classes.len and classes[end] != .B) end += 1;
        if (end < classes.len) end += 1;
        _ = try resolveParagraph(gpa, classes[start..end], if (codepoints) |c| c[start..end] else null, direction, levels[start..end]);
        start = end;
    }
}

const Resolver = struct {
    gpa: Allocator,
    classes: []const Class,
    codepoints: ?[]const u21,
    para: u8,
    levels: []u8,
    /// 当前类别（W / N 规则改它）
    types: []Class,
    /// 隔离发起符的匹配 PDI（没有是 n）；PDI 处记是否被匹配
    match: []u32,
    matched_pdi: []bool,
    /// X1–X8 算出的嵌入层级（I 规则改 levels 之前，算 sos / eos 用）
    embedding: []u8 = &.{},

    fn init(gpa: Allocator, classes: []const Class, codepoints: ?[]const u21, para: u8, levels: []u8) Allocator.Error!Resolver {
        const n = classes.len;
        const types = try gpa.dupe(Class, classes);
        errdefer gpa.free(types);
        const match = try gpa.alloc(u32, n);
        errdefer gpa.free(match);
        const matched_pdi = try gpa.alloc(bool, n);
        errdefer gpa.free(matched_pdi);
        @memset(match, @intCast(n));
        @memset(matched_pdi, false);
        // BD9：用栈配隔离发起符和 PDI
        var stack: std.ArrayList(u32) = .empty;
        defer stack.deinit(gpa);
        for (classes, 0..) |c, i| switch (c) {
            .LRI, .RLI, .FSI => try stack.append(gpa, @intCast(i)),
            .PDI => if (stack.pop()) |o| {
                match[o] = @intCast(i);
                matched_pdi[i] = true;
            },
            .B => stack.clearRetainingCapacity(),
            else => {},
        };
        return .{ .gpa = gpa, .classes = classes, .codepoints = codepoints, .para = para, .levels = levels, .types = types, .match = match, .matched_pdi = matched_pdi };
    }

    fn deinit(r: *Resolver) void {
        r.gpa.free(r.embedding);
        r.gpa.free(r.types);
        r.gpa.free(r.match);
        r.gpa.free(r.matched_pdi);
    }

    // ---- X1–X8 ----

    const Override = enum { neutral, ltr, rtl };
    const Entry = struct { level: u8, override: Override, isolate: bool };

    fn explicit(r: *Resolver) void {
        var stack: [max_depth + 2]Entry = undefined;
        var depth: usize = 1;
        stack[0] = .{ .level = r.para, .override = .neutral, .isolate = false };
        var overflow_isolate: usize = 0;
        var overflow_embedding: usize = 0;
        var valid_isolate: usize = 0;
        for (r.classes, 0..) |c, i| {
            const top = stack[depth - 1];
            switch (c) {
                .RLE, .LRE, .RLO, .LRO => {
                    r.levels[i] = top.level;
                    const odd = c == .RLE or c == .RLO;
                    const level = if (odd) (top.level + 1) | 1 else (top.level + 2) & ~@as(u8, 1);
                    if (level <= max_depth and overflow_isolate == 0 and overflow_embedding == 0) {
                        stack[depth] = .{ .level = level, .override = if (c == .RLO) .rtl else if (c == .LRO) .ltr else .neutral, .isolate = false };
                        depth += 1;
                    } else if (overflow_isolate == 0) overflow_embedding += 1;
                },
                .RLI, .LRI, .FSI => {
                    r.levels[i] = top.level;
                    r.applyOverride(i, top.override);
                    const rtl = switch (c) {
                        .RLI => true,
                        .LRI => false,
                        // FSI：看到匹配的 PDI（或段落结束）为止的第一个强字符
                        else => (firstStrong(r.classes, i + 1, r.match[i]) orelse 0) == 1,
                    };
                    const level = if (rtl) (top.level + 1) | 1 else (top.level + 2) & ~@as(u8, 1);
                    if (level <= max_depth and overflow_isolate == 0 and overflow_embedding == 0) {
                        valid_isolate += 1;
                        stack[depth] = .{ .level = level, .override = .neutral, .isolate = true };
                        depth += 1;
                    } else overflow_isolate += 1;
                },
                .PDI => {
                    if (overflow_isolate > 0) {
                        overflow_isolate -= 1;
                    } else if (valid_isolate > 0) {
                        overflow_embedding = 0;
                        while (!stack[depth - 1].isolate) depth -= 1;
                        depth -= 1;
                        valid_isolate -= 1;
                    }
                    const t = stack[depth - 1];
                    r.levels[i] = t.level;
                    r.applyOverride(i, t.override);
                },
                .PDF => {
                    r.levels[i] = top.level;
                    if (overflow_isolate > 0) {} else if (overflow_embedding > 0) {
                        overflow_embedding -= 1;
                    } else if (!top.isolate and depth >= 2) depth -= 1;
                },
                .B => r.levels[i] = r.para,
                .BN => r.levels[i] = top.level,
                else => {
                    r.levels[i] = top.level;
                    r.applyOverride(i, top.override);
                },
            }
        }
    }

    fn applyOverride(r: *Resolver, i: usize, o: Override) void {
        switch (o) {
            .neutral => {},
            .ltr => r.types[i] = .L,
            .rtl => r.types[i] = .R,
        }
    }

    // ---- X10：隔离运行序列 ----

    fn runSequences(r: *Resolver) Allocator.Error!void {
        const gpa = r.gpa;
        const n = r.classes.len;
        // 没被 X9 去掉的字符，和它们在里面的位置
        var kept: std.ArrayList(u32) = .empty;
        defer kept.deinit(gpa);
        const kept_pos = try gpa.alloc(u32, n);
        defer gpa.free(kept_pos);
        for (r.classes, 0..) |c, i| {
            kept_pos[i] = @intCast(kept.items.len);
            if (!removed(c)) try kept.append(gpa, @intCast(i));
        }
        const k = kept.items;
        if (k.len == 0) return;
        r.embedding = try gpa.dupe(u8, r.levels);
        // 层级运行（kept 里的范围），每个字符属于哪个运行
        var runs: std.ArrayList([2]u32) = .empty;
        defer runs.deinit(gpa);
        const run_of = try gpa.alloc(u32, n);
        defer gpa.free(run_of);
        var s: usize = 0;
        for (1..k.len + 1) |j| {
            if (j == k.len or r.levels[k[j]] != r.levels[k[s]]) {
                for (k[s..j]) |ci| run_of[ci] = @intCast(runs.items.len);
                try runs.append(gpa, .{ @intCast(s), @intCast(j) });
                s = j;
            }
        }
        // 把以有匹配 PDI 的隔离发起符结尾的运行和从那个 PDI 开始的运行串起来
        var seq: std.ArrayList(u32) = .empty;
        defer seq.deinit(gpa);
        for (runs.items) |run| {
            const first = k[run[0]];
            if (r.classes[first] == .PDI and r.matched_pdi[first]) continue;
            seq.clearRetainingCapacity();
            var cur = run;
            while (true) {
                try seq.appendSlice(gpa, k[cur[0]..cur[1]]);
                const last = k[cur[1] - 1];
                if (!isIsolateInitiator(r.classes[last]) or r.match[last] >= n) break;
                cur = runs.items[run_of[r.match[last]]];
            }
            try r.sequence(seq.items, k, kept_pos);
        }
    }

    /// 一个隔离运行序列（字符下标，按逻辑顺序）跑 W1–I2
    fn sequence(r: *Resolver, idx: []const u32, kept: []const u32, kept_pos: []const u32) Allocator.Error!void {
        const emb = r.embedding;
        const level = emb[idx[0]];
        const first = idx[0];
        const last = idx[idx.len - 1];
        const before: u8 = if (kept_pos[first] == 0) r.para else emb[kept[kept_pos[first] - 1]];
        const after: u8 = if (isIsolateInitiator(r.classes[last]) or kept_pos[last] + 1 >= kept.len) r.para else emb[kept[kept_pos[last] + 1]];
        const sos: Class = if (@max(level, before) & 1 != 0) .R else .L;
        const eos: Class = if (@max(level, after) & 1 != 0) .R else .L;
        const t = r.types;

        // W1：NSM 取前一个的类别（前面是隔离发起符或 PDI 时是 ON，开头取 sos）
        var prev: Class = sos;
        for (idx) |i| {
            if (t[i] == .NSM) t[i] = switch (prev) {
                .LRI, .RLI, .FSI, .PDI => .ON,
                else => prev,
            };
            prev = t[i];
        }
        // W2：EN 前面最近的强类别是 AL 就改 AN；W3：AL 改 R
        var strong: Class = sos;
        for (idx) |i| switch (t[i]) {
            .L, .R, .AL => strong = t[i],
            .EN => if (strong == .AL) {
                t[i] = .AN;
            },
            else => {},
        };
        for (idx) |i| if (t[i] == .AL) {
            t[i] = .R;
        };
        // W4：两个 EN 之间的单个 ES / CS → EN，两个 AN 之间的单个 CS → AN
        if (idx.len >= 3) for (1..idx.len - 1) |j| {
            const c = t[idx[j]];
            const a = t[idx[j - 1]];
            const b = t[idx[j + 1]];
            if (c == .ES and a == .EN and b == .EN) t[idx[j]] = .EN else if (c == .CS and a == b and (a == .EN or a == .AN)) t[idx[j]] = a;
        };
        // W5：挨着 EN 的一串 ET → EN
        var j: usize = 0;
        while (j < idx.len) {
            if (t[idx[j]] != .ET) {
                j += 1;
                continue;
            }
            const s = j;
            while (j < idx.len and t[idx[j]] == .ET) j += 1;
            if ((s > 0 and t[idx[s - 1]] == .EN) or (j < idx.len and t[idx[j]] == .EN)) {
                for (idx[s..j]) |i| t[i] = .EN;
            }
        }
        // W6：剩下的 ES / ET / CS → ON
        for (idx) |i| switch (t[i]) {
            .ES, .ET, .CS => t[i] = .ON,
            else => {},
        };
        // W7：EN 前面最近的强类别是 L 就改 L
        strong = sos;
        for (idx) |i| switch (t[i]) {
            .L, .R => strong = t[i],
            .EN => if (strong == .L) {
                t[i] = .L;
            },
            else => {},
        };

        if (r.codepoints) |cps| try r.brackets(idx, cps, level, sos);

        // N1 / N2：一串中性字符两边强方向相同就取那个方向（EN / AN 算 R），否则取嵌入方向
        const e: Class = if (level & 1 != 0) .R else .L;
        j = 0;
        while (j < idx.len) {
            if (!isNeutral(t[idx[j]])) {
                j += 1;
                continue;
            }
            const s = j;
            while (j < idx.len and isNeutral(t[idx[j]])) j += 1;
            const lead = if (s == 0) sos else strongOf(t[idx[s - 1]]);
            const trail = if (j == idx.len) eos else strongOf(t[idx[j]]);
            const dir = if (lead == trail) lead else e;
            for (idx[s..j]) |i| t[i] = dir;
        }

        // I1 / I2
        for (idx) |i| {
            const lv = r.levels[i];
            if (lv & 1 == 0) {
                switch (t[i]) {
                    .R => r.levels[i] = lv + 1,
                    .AN, .EN => r.levels[i] = lv + 2,
                    else => {},
                }
            } else switch (t[i]) {
                .L, .EN, .AN => r.levels[i] = lv + 1,
                else => {},
            }
        }
    }

    /// N1 里的强方向：EN / AN 算 R
    fn strongOf(c: Class) Class {
        return switch (c) {
            .L => .L,
            .R, .EN, .AN => .R,
            else => c,
        };
    }

    /// 括号配对用的码点（U+2329 / U+232A 和 U+3008 / U+3009 规范等价）
    fn canonicalBracket(cp: u21) u21 {
        return switch (cp) {
            0x2329 => 0x3008,
            0x232A => 0x3009,
            else => cp,
        };
    }


    /// N0：成对括号取括号内强方向 / 前文方向（BD16 找配对）
    fn brackets(r: *Resolver, idx: []const u32, cps: []const u21, level: u8, sos: Class) Allocator.Error!void {
        const gpa = r.gpa;
        const t = r.types;
        const Pair = struct { open: u32, close: u32 };
        var pairs: std.ArrayList(Pair) = .empty;
        defer pairs.deinit(gpa);
        var stack: [max_bracket_stack]struct { closer: u21, pos: u32 } = undefined;
        var depth: usize = 0;
        for (idx, 0..) |i, p| {
            if (t[i] != .ON) continue;
            const info = pairedBracket(cps[i]) orelse continue;
            if (info.open) {
                if (depth == max_bracket_stack) break;
                stack[depth] = .{ .closer = canonicalBracket(info.pair), .pos = @intCast(p) };
                depth += 1;
            } else {
                const me = canonicalBracket(cps[i]);
                var d = depth;
                while (d > 0) : (d -= 1) {
                    if (stack[d - 1].closer == me) {
                        try pairs.append(gpa, .{ .open = stack[d - 1].pos, .close = @intCast(p) });
                        depth = d - 1;
                        break;
                    }
                }
            }
        }
        std.mem.sort(Pair, pairs.items, {}, struct {
            fn lt(_: void, a: Pair, b: Pair) bool {
                return a.open < b.open;
            }
        }.lt);
        const e: Class = if (level & 1 != 0) .R else .L;
        for (pairs.items) |pr| {
            var found_e = false;
            var found_opposite = false;
            for (idx[pr.open + 1 .. pr.close]) |i| {
                const s = strongOf(t[i]);
                if (s == e) {
                    found_e = true;
                    break;
                }
                if (s == .L or s == .R) found_opposite = true;
            }
            var dir: ?Class = null;
            if (found_e) {
                dir = e;
            } else if (found_opposite) {
                // 按括号前最近的强方向（到 sos）定上下文
                var before = sos;
                var q = pr.open;
                while (q > 0) {
                    q -= 1;
                    const s = strongOf(t[idx[q]]);
                    if (s == .L or s == .R) {
                        before = s;
                        break;
                    }
                }
                dir = if (before != e) before else e;
            }
            const d = dir orelse continue;
            t[idx[pr.open]] = d;
            t[idx[pr.close]] = d;
            // 括号后面紧跟的原本是 NSM 的字符跟着改
            inline for (.{ pr.open, pr.close }) |b| {
                var q = b + 1;
                while (q < idx.len and r.classes[idx[q]] == .NSM) : (q += 1) t[idx[q]] = d;
            }
        }
    }

    /// 被 X9 去掉的字符取前一个字符的层级（开头取段落层级）
    fn fillRemoved(r: *Resolver) void {
        var prev = r.para;
        for (r.classes, 0..) |c, i| {
            if (removed(c)) r.levels[i] = prev else prev = r.levels[i];
        }
    }
};

/// L1：一行（段落里的 [start, end)）里分隔符、分隔符前和行尾的空白 / 隔离格式字符回到段落层级（按原始类别）
pub fn resetWhitespace(classes: []const Class, levels: []u8, para: u8, start: usize, end: usize) void {
    var trailing = true;
    var i = end;
    while (i > start) {
        i -= 1;
        switch (classes[i]) {
            .S, .B => {
                levels[i] = para;
                trailing = true;
            },
            .WS, .LRI, .RLI, .FSI, .PDI => if (trailing) {
                levels[i] = para;
            },
            else => if (removed(classes[i])) {
                if (trailing) levels[i] = para;
            } else {
                trailing = false;
            },
        }
    }
}

/// L2：一行层级的视觉顺序，order[k] 是左起第 k 个位置上的字符（下标相对 levels 开头）
pub fn reorder(levels: []const u8, order: []u32) void {
    std.debug.assert(order.len == levels.len);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    if (levels.len == 0) return;
    var highest: u8 = 0;
    var lowest: u8 = 255;
    for (levels) |l| {
        highest = @max(highest, l);
        lowest = @min(lowest, l);
    }
    // 从最高层级到“最低的奇数层级”（最低层级是偶数时取它加一，包括文字里没有的中间层级）
    const lowest_odd = lowest | 1;
    var level = highest;
    while (level >= lowest_odd and level > 0) : (level -= 1) {
        var i: usize = 0;
        while (i < levels.len) {
            if (levels[order[i]] < level) {
                i += 1;
                continue;
            }
            const s = i;
            while (i < levels.len and levels[order[i]] >= level) i += 1;
            std.mem.reverse(u32, order[s..i]);
        }
    }
}

/// 一行里同层级的连续字符按视觉顺序排好的段（排版按段整形用）
pub const Run = struct { start: u32, end: u32, level: u8 };

/// 按 L2 把一行分成视觉顺序的段；返回的切片归调用方
pub fn visualRuns(gpa: Allocator, levels: []const u8) Allocator.Error![]Run {
    var runs: std.ArrayList(Run) = .empty;
    errdefer runs.deinit(gpa);
    var s: usize = 0;
    for (1..levels.len + 1) |i| {
        if (i == levels.len or levels[i] != levels[s]) {
            try runs.append(gpa, .{ .start = @intCast(s), .end = @intCast(i), .level = levels[s] });
            s = i;
        }
    }
    const items = runs.items;
    if (items.len > 1) {
        var highest: u8 = 0;
        var lowest: u8 = 255;
        for (items) |r| {
            highest = @max(highest, r.level);
            lowest = @min(lowest, r.level);
        }
        const lowest_odd = lowest | 1;
        var level = highest;
        while (level >= lowest_odd and level > 0) : (level -= 1) {
            var i: usize = 0;
            while (i < items.len) {
                if (items[i].level < level) {
                    i += 1;
                    continue;
                }
                const st = i;
                while (i < items.len and items[i].level >= level) i += 1;
                std.mem.reverse(Run, items[st..i]);
            }
        }
    }
    return runs.toOwnedSlice(gpa);
}

test "双向：英文里夹希伯来文和数字" {
    const t = std.testing;
    // ab、空格、两个希伯来字母（阿莱夫、贝特）、空格、12
    const cps = [_]u21{ 'a', 'b', ' ', 0x05D0, 0x05D1, ' ', '1', '2' };
    var classes: [cps.len]Class = undefined;
    for (cps, &classes) |c, *k| k.* = class(c);
    var levels: [cps.len]u8 = undefined;
    const para = try resolveParagraph(t.allocator, &classes, &cps, .auto, &levels);
    try t.expectEqual(@as(u8, 0), para);
    // 希伯来文和数字之间的空格两边都算 R（N1 里 EN 算 R），数字在偶数层级上加 2（I1）
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 1, 1, 1, 2, 2 }, &levels);
    var order: [cps.len]u32 = undefined;
    reorder(&levels, &order);
    // 视觉上数字在希伯来文左边
    try t.expectEqualSlices(u32, &.{ 0, 1, 2, 6, 7, 5, 4, 3 }, &order);
    const runs = try visualRuns(t.allocator, &levels);
    defer t.allocator.free(runs);
    try t.expectEqual(@as(usize, 3), runs.len);
    try t.expectEqual(Run{ .start = 6, .end = 8, .level = 2 }, runs[1]);
}
