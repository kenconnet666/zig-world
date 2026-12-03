//! 音节状态机：把 HarfBuzz 各整形器 Ragel 规格里的音节正则在编译期编成 DFA，运行时按 Ragel 扫描器（`|* … *|`）的语义切音节：
//! 从当前位置取最长匹配，一样长时取靠前的规则。USE、印度系、高棉、缅甸共用。
//!
//! 正则写法同 Ragel 的子集：名字（类别枚举的字段名、前面定义过的名字、或 `any`）、括号、后缀 `? * +`、
//! 连接（空白或 `.`）、并 `|`；定义写成 `name = 正则;`，`#` 到行尾是注释。
//! 构造（自己定的）：用 Glushkov 位置自动机（每个类别出现的地方是一个位置，没有空转移），再子集构造成 DFA；
//! 不做最小化（状态数几百，表小）。规格写在各整形器自己的文件里，和 HarfBuzz 的 .rl 一一对应。
const std = @import("std");

/// 类别的取值范围（字母表大小）
pub const alphabet = 64;

pub fn Rule(comptime Kind: type) type {
    return struct { []const u8, Kind };
}

/// 编译好的状态机。Category 是值小于 64 的枚举（字段名就是正则里的类别名），rules 是扫描器的各条规则（越靠前优先级越高）
pub fn Machine(comptime Category: type, comptime Kind: type, comptime definitions: []const u8, comptime rules: []const Rule(Kind)) type {
    @setEvalBranchQuota(200_000_000);
    const dfa = comptime buildDfa(Category, definitions, rules, countPositions(Category, definitions, rules));
    // 按实际状态数裁成紧凑的表（不到 256 个状态时用 u8）
    const State = if (dfa.count <= 256) u8 else u16;
    const tables = comptime blk: {
        var tr: [dfa.count][alphabet]State = undefined;
        var ac: [dfa.count]u8 = undefined;
        for (0..dfa.count) |s| {
            for (0..alphabet) |a| tr[s][a] = @intCast(dfa.trans[s][a]);
            ac[s] = dfa.accept[s];
        }
        break :blk .{ tr, ac };
    };
    return struct {
        pub const state_count = dfa.count;
        const trans = tables[0];
        const accept = tables[1];

        /// 从头切音节。ctx 要有 `category(i) u8` 和 `found(start, end, kind)`（返回 void，或返回 usize 表示从哪里接着扫）；
        /// 可以有 `pub fn skip(i) bool`：
        /// 跳过的字形不参与匹配（同 USE 对 CGJ 等的过滤），开头的不属于任何音节，其余的归入前一个音节
        pub fn scan(ctx: anytype, len: usize) void {
            var p = skipFrom(ctx, 0, len);
            while (p < len) {
                var s: usize = start_state;
                var i = p;
                var end: usize = 0;
                var rule: usize = rules.len - 1;
                while (i < len) {
                    const c = ctx.category(i);
                    s = if (c < alphabet) trans[s][c] else dead_state;
                    if (s == dead_state) break;
                    i = skipFrom(ctx, i + 1, len);
                    if (accept[s] != no_accept) {
                        end = i;
                        rule = accept[s];
                    }
                }
                // 规则里没有 any 时也至少前进一个，归到最后一条规则
                if (end == 0) end = skipFrom(ctx, p + 1, len);
                // found 可以返回从哪里接着扫（印度系的连接符串只切出前面几个，从最后一个重扫）
                const next = ctx.found(p, end, rules[rule][1]);
                p = if (@TypeOf(next) == usize) next else end;
            }
        }

        fn skipFrom(ctx: anytype, from: usize, len: usize) usize {
            var i = from;
            if (comptime @hasDecl(@TypeOf(ctx.*), "skip")) {
                while (i < len and ctx.skip(i)) i += 1;
            }
            return i;
        }
    };
}

// ---- 音节的通用处理（同 HarfBuzz 的 hb-ot-shaper-syllabic 和 foreach_syllable）----

const Buffer = @import("../shape/buffer.zig").Buffer;
const GlyphInfo = @import("../shape/info.zig").GlyphInfo;
const Font = @import("../shape/font.zig").Font;
const Plan = @import("../shape/plan.zig").Plan;

/// 一个音节最多这么长，更长的切成几段
pub const max_length = 64;

/// 从 start 开始的音节的结尾（同 _hb_next_syllable：同一个 syllable 值、最多 max_length 个）
pub fn syllableEnd(buf: *const Buffer, start: usize) usize {
    const limit = start + @min(buf.len - start, max_length);
    const s = buf.info[start].syllable;
    var i = start + 1;
    while (i < limit and buf.info[i].syllable == s) i += 1;
    return i;
}

/// 按音节遍历：`var it = syllables.iterate(buf); while (it.next()) |r| ...`
pub fn iterate(buf: *const Buffer) Iterator {
    return .{ .buf = buf };
}

pub const Iterator = struct {
    buf: *const Buffer,
    start: usize = 0,

    pub fn next(it: *Iterator) ?struct { start: usize, end: usize } {
        if (it.start >= it.buf.len) return null;
        const s = it.start;
        it.start = syllableEnd(it.buf, s);
        return .{ .start = s, .end = it.start };
    }
};

/// 把切音节的结果写进 syllable（高 4 位序号 1..15 循环、低 4 位类型），给 Machine.scan 当 found 用
pub const Marker = struct {
    serial: u8 = 1,

    pub fn mark(m: *Marker, buf: *Buffer, start: usize, end: usize, kind: u8) void {
        for (buf.info[start..end]) |*i| i.syllable = (m.serial << 4) | kind;
        m.serial += 1;
        if (m.serial == 16) m.serial = 1;
    }
};

/// 印度系 / 高棉 / 缅甸共用的切音节上下文：类别取 shaper_category，破碎音节（Kind.broken）记到 scratch；
/// Kind 有 joiner_run 时，连接符串除最后一个外各自成一个 Kind.other 音节、从最后一个重扫（它可能和后面组成音节）。
/// 结果和逐个当 other 一样，只是避免长串连接符的二次方扫描（同 HarfBuzz 的 found_joiner_run）
pub fn Scan(comptime Kind: type) type {
    return struct {
        const Self = @This();
        buf: *Buffer,
        marker: Marker = .{},

        pub fn category(s: *Self, i: usize) u8 {
            return s.buf.info[i].shaper_category;
        }

        pub fn found(s: *Self, start: usize, end: usize, kind: Kind) usize {
            if (comptime @hasField(Kind, "joiner_run")) {
                if (kind == .joiner_run) {
                    for (start..end - 1) |i| s.marker.mark(s.buf, i, i + 1, @intFromEnum(Kind.other));
                    return end - 1;
                }
            }
            s.marker.mark(s.buf, start, end, @intFromEnum(kind));
            if (kind == .broken) s.buf.scratch.broken_syllable = true;
            return end;
        }
    };
}

/// 切音节、记下超长音节的切口、音节内不可断开（印度系 / 高棉 / 缅甸的 setup_syllables）
pub fn setup(comptime M: type, comptime Kind: type, buf: *Buffer) void {
    var s: Scan(Kind) = .{ .buf = buf };
    M.scan(&s, buf.len);
    var it = iterate(buf);
    while (it.next()) |r| {
        recordCut(buf, r.start, r.end);
        buf.unsafeToBreak(r.start, r.end);
    }
}

/// 超长音节切成 max_length 的几段时记下切口（同 hb_syllabic_record_cut）：替换出的字形继承 syllable，
/// 后面的遍历看到一样的分段；各段不是独立的音节，不能在中间断开，所以合并成一个簇
pub fn recordCut(buf: *Buffer, start_in: usize, end_in: usize) void {
    if (end_in - start_in < max_length) return;
    const items = buf.info[0..buf.len];
    const syllable = items[start_in].syllable;
    if (end_in == items.len or items[end_in].syllable != syllable) return;
    var syllable_end = end_in;
    while (syllable_end < items.len and items[syllable_end].syllable == syllable) syllable_end += 1;
    buf.mergeClusters(start_in, syllable_end);
    // 两个序号交替用，都不同于前一个音节和最后一段的
    const prev_serial: u8 = if (start_in > 0) items[start_in - 1].syllable >> 4 else 0;
    const last_serial = syllable >> 4;
    var serials: [2]u8 = undefined;
    var serial: u8 = 1;
    for (&serials) |*s| {
        while (serial == prev_serial or serial == last_serial) serial += 1;
        s.* = serial;
        serial += 1;
    }
    var start = start_in;
    var j: usize = 0;
    while (syllable_end - start > max_length) : (j ^= 1) {
        const end = start + max_length;
        const v = (serials[j] << 4) | (syllable & 0x0F);
        for (items[start..end]) |*i| i.syllable = v;
        start = end;
    }
}

/// 暂停：清掉“替换过”标志（同 _hb_clear_substitution_flags，记 rphf / pref 替换前用）
pub fn clearSubstitutionFlags(_: *const Plan, _: *const Font, buf: *Buffer) Allocator.Error!bool {
    for (buf.infos()) |*i| i.clearSubstituted();
    return false;
}

const Allocator = std.mem.Allocator;

pub const DottedCircle = struct {
    broken_kind: u8,
    category: u8,
    repha_category: ?u8 = null,
    position: ?u8 = null,
    /// 以 Ra + Halant 写的 reph（印度系）
    ra_category: ?u8 = null,
    halant_category: ?u8 = null,
};

/// 给破碎音节补虚线圆当基字（放在可能的 repha 之后，同 hb_syllabic_insert_dotted_circles）；返回是否插了
pub fn insertDottedCircles(font: *const Font, buf: *Buffer, opt: DottedCircle) Allocator.Error!bool {
    if (buf.flags.do_not_insert_dotted_circle or !buf.scratch.broken_syllable) return false;
    const glyph = font.glyph(0x25CC) orelse return false;
    var dc: GlyphInfo = .{ .codepoint = glyph, .shaper_category = opt.category };
    if (opt.position) |p| dc.shaper_aux = p;
    buf.clearOutput();
    buf.idx = 0;
    var last_syllable: u8 = 0;
    while (buf.idx < buf.len and buf.successful) {
        const syllable = buf.cur(0).syllable;
        if (last_syllable != syllable and (syllable & 0x0F) == opt.broken_kind) {
            last_syllable = syllable;
            var g = dc;
            g.cluster = buf.cur(0).cluster;
            g.mask = buf.cur(0).mask;
            g.syllable = syllable;
            if (opt.repha_category) |r| {
                while (buf.idx < buf.len and buf.successful and buf.cur(0).syllable == last_syllable and buf.cur(0).shaper_category == r)
                    try buf.nextGlyph();
            }
            if (opt.ra_category) |ra| {
                if (buf.idx + 1 < buf.len and buf.successful and buf.cur(0).shaper_category == ra and
                    buf.cur(1).syllable == last_syllable and buf.cur(1).shaper_category == opt.halant_category.?)
                {
                    try buf.nextGlyph();
                    try buf.nextGlyph();
                }
            }
            try buf.outputInfo(g);
        } else try buf.nextGlyph();
    }
    _ = try buf.sync();
    return true;
}

const dead_state = 0;
const start_state = 1;
const no_accept = 0xFF;

fn countPositions(comptime Category: type, comptime definitions: []const u8, comptime rules: anytype) usize {
    var g: Glushkov(1) = .{ .counting = true };
    for (rules) |r| _ = parseRule(Category, definitions, &g, r[0]);
    return g.count;
}

const max_states = 1024;

fn buildDfa(comptime Category: type, comptime definitions: []const u8, comptime rules: anytype, comptime positions: usize) struct {
    count: usize,
    trans: [max_states][alphabet]u16,
    accept: [max_states]u8,
} {
    @setEvalBranchQuota(200_000_000);
    const G = Glushkov(positions);
    const Set = G.Set;
    var g: G = .{};
    var first_all = Set.empty;
    var lasts: [rules.len]Set = undefined;
    for (rules, 0..) |r, i| {
        const node = parseRule(Category, definitions, &g, r[0]);
        first_all.setUnion(node.first);
        lasts[i] = node.last;
    }
    // 每个符号能匹配哪些位置
    var by_symbol: [alphabet]Set = @splat(Set.empty);
    for (0..g.count) |p| {
        for (0..alphabet) |a| if (g.sym[p] & (@as(u64, 1) << @intCast(a)) != 0) by_symbol[a].set(p);
    }

    var sets: [max_states]Set = undefined;
    var trans: [max_states][alphabet]u16 = undefined;
    var accept: [max_states]u8 = @splat(no_accept);
    // 开放寻址的哈希表：状态号 + 1（0 是空）
    var table: [max_states * 2]u16 = @splat(0);
    sets[dead_state] = Set.empty;
    sets[start_state] = Set.empty;
    trans[dead_state] = @splat(dead_state);
    var count: usize = 2;
    var i: usize = start_state;
    while (i < count) : (i += 1) {
        // 读完这些位置之后可能到的位置
        var reach = if (i == start_state) first_all else Set.empty;
        if (i != start_state) {
            var it = sets[i].iterator(.{});
            while (it.next()) |p| reach.setUnion(g.follow[p]);
        }
        for (0..alphabet) |a| {
            const target = reach.intersectWith(by_symbol[a]);
            if (target.count() == 0) {
                trans[i][a] = dead_state;
                continue;
            }
            var h: usize = hashSet(Set, target) % table.len;
            const found: usize = while (table[h] != 0) : (h = (h + 1) % table.len) {
                if (sets[table[h] - 1].eql(target)) break table[h] - 1;
            } else blk: {
                if (count == max_states) @compileError("syllable machine: too many states");
                sets[count] = target;
                for (lasts, 0..) |l, r| if (target.intersectWith(l).count() != 0) {
                    accept[count] = r;
                    break;
                };
                table[h] = @intCast(count + 1);
                count += 1;
                break :blk count - 1;
            };
            trans[i][a] = @intCast(found);
        }
    }
    return .{ .count = count, .trans = trans, .accept = accept };
}

fn hashSet(comptime Set: type, s: Set) usize {
    var h: u64 = 0xcbf29ce484222325;
    for (s.masks) |m| h = (h ^ m) *% 0x100000001b3;
    return @truncate(h ^ (h >> 29));
}

/// Glushkov 构造的状态：位置（各自能匹配的符号集）和 follow 集；counting 时只数位置
fn Glushkov(comptime n: usize) type {
    return struct {
        const Self = @This();
        pub const Set = std.bit_set.Array(u64, n);
        counting: bool = false,
        count: usize = 0,
        sym: [n]u64 = undefined,
        follow: [n]Set = undefined,

        const Node = struct { nullable: bool, first: Set, last: Set };

        fn symbol(g: *Self, mask: u64) Node {
            const p = g.count;
            g.count += 1;
            if (g.counting) return empty(false);
            g.sym[p] = mask;
            g.follow[p] = Set.empty;
            var s = Set.empty;
            s.set(p);
            return .{ .nullable = false, .first = s, .last = s };
        }

        fn empty(nullable: bool) Node {
            return .{ .nullable = nullable, .first = Set.empty, .last = Set.empty };
        }

        /// last 里的每个位置后面都可以接 first
        fn link(g: *Self, last: Set, first: Set) void {
            if (g.counting) return;
            var it = last.iterator(.{});
            while (it.next()) |p| g.follow[p].setUnion(first);
        }

        fn concat(g: *Self, a: Node, b: Node) Node {
            g.link(a.last, b.first);
            return .{
                .nullable = a.nullable and b.nullable,
                .first = if (a.nullable) a.first.unionWith(b.first) else a.first,
                .last = if (b.nullable) b.last.unionWith(a.last) else b.last,
            };
        }

        fn alt(a: Node, b: Node) Node {
            return .{ .nullable = a.nullable or b.nullable, .first = a.first.unionWith(b.first), .last = a.last.unionWith(b.last) };
        }

        fn repeat(g: *Self, a: Node, op: u8) Node {
            if (op != '?') g.link(a.last, a.first);
            return .{ .nullable = a.nullable or op != '+', .first = a.first, .last = a.last };
        }
    };
}

fn parseRule(comptime Category: type, comptime definitions: []const u8, g: anytype, comptime pattern: []const u8) @TypeOf(g.*).Node {
    var p: Parser(Category, definitions, @TypeOf(g.*)) = .{ .src = pattern, .g = g };
    const node = p.alternation();
    p.skipSpace();
    if (p.at != p.src.len) @compileError("syllable machine: unexpected '" ++ p.src[p.at..] ++ "' in " ++ pattern);
    return node;
}

fn Parser(comptime Category: type, comptime definitions: []const u8, comptime G: type) type {
    return struct {
        const Self = @This();
        const Node = G.Node;
        src: []const u8,
        at: usize = 0,
        g: *G,
        depth: usize = 0,

        fn skipSpace(p: *Self) void {
            while (p.at < p.src.len) {
                const c = p.src[p.at];
                if (c == '#') {
                    while (p.at < p.src.len and p.src[p.at] != '\n') p.at += 1;
                } else if (std.ascii.isWhitespace(c)) p.at += 1 else break;
            }
        }

        fn peek(p: *Self) u8 {
            p.skipSpace();
            return if (p.at < p.src.len) p.src[p.at] else 0;
        }

        fn alternation(p: *Self) Node {
            var node = p.concatenation();
            while (p.peek() == '|') {
                p.at += 1;
                node = G.alt(node, p.concatenation());
            }
            return node;
        }

        fn concatenation(p: *Self) Node {
            var node = p.postfix();
            while (true) {
                const c = p.peek();
                if (c == '.') {
                    p.at += 1;
                    node = p.g.concat(node, p.postfix());
                } else if (c == '(' or isNameStart(c)) {
                    node = p.g.concat(node, p.postfix());
                } else break;
            }
            return node;
        }

        fn postfix(p: *Self) Node {
            var node = p.atom();
            while (true) {
                const c = p.peek();
                if (c != '?' and c != '*' and c != '+') break;
                p.at += 1;
                node = p.g.repeat(node, c);
            }
            return node;
        }

        fn atom(p: *Self) Node {
            const c = p.peek();
            if (c == '(') {
                p.at += 1;
                const node = p.alternation();
                if (p.peek() != ')') @compileError("syllable machine: missing ')' in " ++ p.src);
                p.at += 1;
                return node;
            }
            if (!isNameStart(c)) @compileError("syllable machine: unexpected '" ++ p.src[p.at..] ++ "'");
            const begin = p.at;
            while (p.at < p.src.len and (std.ascii.isAlphanumeric(p.src[p.at]) or p.src[p.at] == '_')) p.at += 1;
            return p.name(p.src[begin..p.at]);
        }

        fn name(p: *Self, comptime_name: []const u8) Node {
            if (std.mem.eql(u8, comptime_name, "any")) return p.g.symbol(std.math.maxInt(u64));
            const info = @typeInfo(Category).@"enum";
            for (info.field_names, info.field_values) |field, value| {
                if (std.mem.eql(u8, field, comptime_name)) {
                    if (value >= alphabet) @compileError("syllable machine: category value too large: " ++ field);
                    return p.g.symbol(@as(u64, 1) << value);
                }
            }
            // 定义过的名字：展开成它的正则（每次引用都是新的位置）
            const body = definition(comptime_name) orelse @compileError("syllable machine: unknown name " ++ comptime_name);
            if (p.depth > 32) @compileError("syllable machine: definitions nested too deep");
            var sub: Self = .{ .src = body, .g = p.g, .depth = p.depth + 1 };
            const node = sub.alternation();
            sub.skipSpace();
            if (sub.at != body.len) @compileError("syllable machine: bad definition of " ++ comptime_name);
            return node;
        }

        /// 在 definitions 里找 `name = 正则;`
        fn definition(n: []const u8) ?[]const u8 {
            var i: usize = 0;
            const d = definitions;
            while (i < d.len) {
                // 跳过空白和注释
                if (d[i] == '#') {
                    while (i < d.len and d[i] != '\n') i += 1;
                    continue;
                }
                if (std.ascii.isWhitespace(d[i])) {
                    i += 1;
                    continue;
                }
                const begin = i;
                while (i < d.len and (std.ascii.isAlphanumeric(d[i]) or d[i] == '_')) i += 1;
                const def_name = d[begin..i];
                const eq = std.mem.indexOfScalarPos(u8, d, i, '=') orelse return null;
                const semi = std.mem.indexOfScalarPos(u8, d, eq, ';') orelse return null;
                if (std.mem.eql(u8, def_name, n)) return d[eq + 1 .. semi];
                i = semi + 1;
            }
            return null;
        }

        fn isNameStart(c: u8) bool {
            return std.ascii.isAlphabetic(c) or c == '_';
        }
    };
}

test "音节状态机：最长匹配、同长取靠前的规则、跳过的字形归入前一个音节" {
    const Cat = enum(u8) { X = 0, C = 1, H = 2, M = 3, J = 4 };
    const Kind = enum { syllable, broken, other };
    const M = Machine(Cat, Kind,
        \\tail = (H C)* M?;  # 半音连接的辅音、元音
    , &.{
        .{ "C tail", .syllable },
        .{ "tail", .broken },
        .{ "any", .other },
    });
    const Ctx = struct {
        cats: []const Cat,
        out: [16][3]usize = undefined,
        n: usize = 0,
        pub fn category(c: *@This(), i: usize) u8 {
            return @intFromEnum(c.cats[i]);
        }
        pub fn skip(c: *@This(), i: usize) bool {
            return c.cats[i] == .J;
        }
        pub fn found(c: *@This(), s: usize, e: usize, k: Kind) void {
            c.out[c.n] = .{ s, e, @intFromEnum(k) };
            c.n += 1;
        }
    };
    var ctx: Ctx = .{ .cats = &.{ .J, .C, .H, .J, .C, .M, .J, .X, .M, .H } };
    M.scan(&ctx, ctx.cats.len);
    const t = std.testing;
    try t.expectEqual(@as(usize, 4), ctx.n);
    try t.expectEqual([3]usize{ 1, 7, 0 }, ctx.out[0]); // C H J C M J
    try t.expectEqual([3]usize{ 7, 8, 2 }, ctx.out[1]); // X
    try t.expectEqual([3]usize{ 8, 9, 1 }, ctx.out[2]); // M（broken 和 other 一样长，取靠前的）
    try t.expectEqual([3]usize{ 9, 10, 2 }, ctx.out[3]); // H 后面没有 C，只能是 other
}
