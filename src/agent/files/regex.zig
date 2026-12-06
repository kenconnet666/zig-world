//! 正则表达式：Pike VM（Thompson NFA 带捕获组，线性时间，最左优先的匹配语义同 Rust regex / RE2）。
//! 做法参考 Russ Cox 的 “Regular Expression Matching: the Virtual Machine Approach”。按 UTF-8 码点匹配（不合法的字节当一个 U+FFFD）。
//!
//! 语法是 Rust regex 的常用子集：字面量、`.`、`[…]`（范围、反选、类里的 `\d\w\s`、`[:alpha:]` 这类 POSIX 类）、
//! `\d\D\w\W\s\S\b\B\A\z`、`\n\r\t\f\v\0`、`\xHH`、`\x{…}`、`^ $`、分组 `(…)` `(?:…)` `(?P<名>…)` `(?<名>…)`、
//! 标志 `(?i)` `(?m)` `(?s)` `(?i:…)`、`|`、`* + ? {n} {n,} {n,m}` 和懒惰的 `?`。
//! 不支持前后查找和反向引用（同 Rust regex），写了报错。
//!
//! 自己定的简化：大小写不敏感只管 ASCII；`\d` 只算 ASCII 数字；`\w` 是 ASCII 字母数字下划线加上非 ASCII 的字（中文等，
//! 标点空白除外）；匹配时先用字面量前缀或首字节集合跳过不可能匹配的位置。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    case_insensitive: bool = false,
    /// ^ $ 在每一行的开头结尾都算
    multi_line: bool = false,
    /// . 也匹配换行
    dot_all: bool = false,
    /// $ 也在 \r\n 前面匹配、. 不吃 \r（和逐行匹配时去掉行尾 \r 的结果一致）
    crlf: bool = false,
};

pub const Span = struct { start: usize, end: usize };

const Range = struct { lo: u21, hi: u21 };
const Assert = enum { bol, eol, bot, eot, word, not_word };

const Inst = union(enum) {
    ranges: struct { list: []const Range, negated: bool },
    any: struct { newline: bool },
    split: struct { x: u32, y: u32 },
    jmp: u32,
    save: u32,
    assert: Assert,
    match,
};

pub const Error = error{ OutOfMemory, Syntax };

/// 编译失败时的说明（给人看）
pub const Diagnostic = struct { message: []const u8 = "", at: usize = 0 };

pub const Regex = struct {
    arena: std.heap.ArenaAllocator,
    prog: []const Inst,
    /// 捕获组个数（含整个匹配的第 0 组）
    groups: u32,
    /// 各组的名字（没名字的是空串）
    names: []const []const u8,
    /// 匹配一定以这段字节开头（空的就没有）
    prefix: []const u8,
    /// 匹配的第一个字节可能是哪些；null 是哪里都可能（能匹配空串、开头是断言）
    first: ?*const [256]bool,
    /// 只能从文字开头匹配（\A 或不带 m 的 ^）
    anchored: bool,
    opts: Options,

    pub fn compile(gpa: Allocator, pattern: []const u8, opts: Options, diag: ?*Diagnostic) Error!Regex {
        var re: Regex = .{ .arena = .init(gpa), .prog = &.{}, .groups = 1, .names = &.{}, .prefix = "", .first = null, .anchored = false, .opts = opts };
        errdefer re.arena.deinit();
        const a = re.arena.allocator();
        var p: Parser = .{ .a = a, .src = pattern, .flags = .{ .i = opts.case_insensitive, .m = opts.multi_line, .s = opts.dot_all } };
        var names: std.ArrayList([]const u8) = .empty;
        try names.append(a, "");
        p.names = &names;
        const ast = p.parseAlt() catch |e| {
            if (diag) |d| d.* = .{ .message = p.message, .at = p.pos };
            return e;
        };
        if (p.pos < pattern.len) {
            if (diag) |d| d.* = .{ .message = "多了一个 )", .at = p.pos };
            return error.Syntax;
        }
        var c: Compiler = .{ .a = a, .opts = opts };
        try c.emit(.{ .save = 0 });
        try c.node(ast);
        try c.emit(.{ .save = 1 });
        try c.emit(.match);
        if (c.prog.items.len > 200_000) {
            if (diag) |d| d.* = .{ .message = "正则太大（重复次数太多）", .at = 0 };
            return error.Syntax;
        }
        re.prog = c.prog.items;
        re.groups = @intCast(names.items.len);
        re.names = names.items;
        re.analyze();
        return re;
    }

    pub fn deinit(re: *Regex) void {
        re.arena.deinit();
    }

    /// 前缀、首字节集合、是不是只能从开头匹配
    fn analyze(re: *Regex) void {
        const a = re.arena.allocator();
        // 字面量前缀：从开头起一串只含一个码点的范围
        var prefix: std.ArrayList(u8) = .empty;
        var pc: usize = 1;
        while (pc < re.prog.len) : (pc += 1) switch (re.prog[pc]) {
            .ranges => |r| {
                if (r.negated or r.list.len != 1 or r.list[0].lo != r.list[0].hi) break;
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(r.list[0].lo, &buf) catch break;
                prefix.appendSlice(a, buf[0..n]) catch break;
            },
            .save => {},
            else => break,
        };
        re.prefix = prefix.items;
        if (re.prog.len > 1) switch (re.prog[1]) {
            .assert => |k| re.anchored = k == .bot or (k == .bol and !re.opts.multi_line),
            else => {},
        };
        // 首字节：从开头沿空转移能到的范围、任意字符；碰到 match 或断言就放弃
        const set = a.create([256]bool) catch return;
        set.* = @splat(false);
        var seen = a.alloc(bool, re.prog.len) catch return;
        @memset(seen, false);
        var stack: std.ArrayList(u32) = .empty;
        stack.append(a, 0) catch return;
        while (stack.pop()) |at| {
            if (seen[at]) continue;
            seen[at] = true;
            switch (re.prog[at]) {
                .ranges => |r| {
                    if (r.negated) return;
                    for (r.list) |rg| addFirstBytes(set, rg);
                },
                .any => set.* = @splat(true),
                .split => |s| {
                    stack.append(a, s.x) catch return;
                    stack.append(a, s.y) catch return;
                },
                .jmp => |t| stack.append(a, t) catch return,
                .save => stack.append(a, at + 1) catch return,
                .assert, .match => return,
            }
        }
        re.first = set;
    }

    /// 从 start 起找下一处匹配（断言看得到 start 前面的字）
    pub fn find(re: *const Regex, vm: *Vm, text: []const u8, start: usize) ?Span {
        if (!vm.run(re, text, start)) return null;
        return .{ .start = vm.caps[0], .end = vm.caps[1] };
    }

    pub fn isMatch(re: *const Regex, vm: *Vm, text: []const u8) bool {
        return vm.run(re, text, 0);
    }

    /// 组名对应的组号
    pub fn groupIndex(re: *const Regex, name: []const u8) ?usize {
        for (re.names, 0..) |n, i| if (n.len > 0 and std.mem.eql(u8, n, name)) return i;
        return null;
    }

    /// 把替换文字里的 `$1`、`${1}`、`${名}`、`$名` 换成捕获到的内容（`$$` 是 $；没有的组是空串，同 Rust regex）
    pub fn expand(re: *const Regex, out: *std.ArrayList(u8), a: Allocator, replacement: []const u8, text: []const u8, caps: []const usize) !void {
        var i: usize = 0;
        while (i < replacement.len) {
            const c = replacement[i];
            if (c != '$' or i + 1 >= replacement.len) {
                try out.append(a, c);
                i += 1;
                continue;
            }
            if (replacement[i + 1] == '$') {
                try out.append(a, '$');
                i += 2;
                continue;
            }
            var name: []const u8 = "";
            var next = i + 1;
            if (replacement[next] == '{') {
                const close = std.mem.findScalarPos(u8, replacement, next, '}') orelse {
                    try out.append(a, c);
                    i += 1;
                    continue;
                };
                name = replacement[next + 1 .. close];
                next = close + 1;
            } else {
                var e = next;
                while (e < replacement.len and (std.ascii.isAlphanumeric(replacement[e]) or replacement[e] == '_')) e += 1;
                name = replacement[next..e];
                next = e;
            }
            if (name.len == 0) {
                try out.append(a, c);
                i += 1;
                continue;
            }
            const g = std.fmt.parseInt(usize, name, 10) catch re.groupIndex(name);
            if (g) |n| if (n < re.groups and caps[2 * n] != none and caps[2 * n + 1] != none) try out.appendSlice(a, text[caps[2 * n]..caps[2 * n + 1]]);
            i = next;
        }
    }
};

const none = std.math.maxInt(usize);

fn addFirstBytes(set: *[256]bool, rg: Range) void {
    if (rg.lo < 0x80) {
        const hi: u21 = @min(rg.hi, 0x7F);
        var b: u21 = rg.lo;
        while (b <= hi) : (b += 1) set[b] = true;
    }
    if (rg.hi >= 0x80) {
        // 非 ASCII：首字节在 0xC2..0xF4 里，粗略地按码点范围的首字节算
        const lo: u21 = @max(rg.lo, 0x80);
        var lob: [4]u8 = undefined;
        var hib: [4]u8 = undefined;
        _ = std.unicode.utf8Encode(lo, &lob) catch 0;
        _ = std.unicode.utf8Encode(@min(rg.hi, 0x10FFFF), &hib) catch 0;
        var b: usize = lob[0];
        while (b <= hib[0]) : (b += 1) set[b] = true;
        set[0xEF] = true; // U+FFFD（不合法的字节）也可能落进范围
    }
}

// ─── 解析 ───

const Node = union(enum) {
    empty,
    ranges: struct { list: []const Range, negated: bool },
    any: bool,
    assert: Assert,
    group: struct { index: ?u32, inner: *const Node },
    concat: []const Node,
    alt: []const Node,
    repeat: struct { inner: *const Node, min: u32, max: ?u32, greedy: bool },
};

const Flags = struct { i: bool, m: bool, s: bool };

const Parser = struct {
    a: Allocator,
    src: []const u8,
    pos: usize = 0,
    flags: Flags,
    names: *std.ArrayList([]const u8) = undefined,
    message: []const u8 = "",

    fn fail(p: *Parser, msg: []const u8) Error {
        p.message = msg;
        return error.Syntax;
    }

    fn peek(p: *Parser) ?u8 {
        return if (p.pos < p.src.len) p.src[p.pos] else null;
    }

    fn eat(p: *Parser, c: u8) bool {
        if (p.peek() == c) {
            p.pos += 1;
            return true;
        }
        return false;
    }

    fn parseAlt(p: *Parser) Error!Node {
        var branches: std.ArrayList(Node) = .empty;
        try branches.append(p.a, try p.parseConcat());
        while (p.eat('|')) try branches.append(p.a, try p.parseConcat());
        return if (branches.items.len == 1) branches.items[0] else .{ .alt = branches.items };
    }

    fn parseConcat(p: *Parser) Error!Node {
        var items: std.ArrayList(Node) = .empty;
        const saved = p.flags;
        defer p.flags = saved;
        while (p.peek()) |c| {
            if (c == '|' or c == ')') break;
            const atom = try p.parseAtom() orelse continue;
            try items.append(p.a, try p.parseRepeat(atom));
        }
        return switch (items.items.len) {
            0 => .empty,
            1 => items.items[0],
            else => .{ .concat = items.items },
        };
    }

    fn box(p: *Parser, n: Node) Error!*const Node {
        const b = try p.a.create(Node);
        b.* = n;
        return b;
    }

    fn parseRepeat(p: *Parser, atom: Node) Error!Node {
        var node = atom;
        while (p.peek()) |c| {
            var min: u32 = 0;
            var max: ?u32 = null;
            switch (c) {
                '*' => p.pos += 1,
                '+' => {
                    p.pos += 1;
                    min = 1;
                },
                '?' => {
                    p.pos += 1;
                    max = 1;
                },
                '{' => {
                    const save = p.pos;
                    p.pos += 1;
                    min = p.number() orelse {
                        p.pos = save;
                        return node; // 不是重复次数：当字面的 {
                    };
                    max = min;
                    if (p.eat(',')) max = p.number();
                    if (!p.eat('}')) return p.fail("{n,m} 没有写完");
                    if (max) |m| if (m < min) return p.fail("{n,m} 里 m 比 n 小");
                    if (min > 1000 or (max orelse 0) > 1000) return p.fail("重复次数太大（最多 1000）");
                },
                else => return node,
            }
            if (node == .assert or node == .empty) return p.fail("重复的前面没有东西");
            const greedy = !p.eat('?');
            // 先拷出去再赋值：直接写 `node = .{ .repeat = .{ .inner = box(node) } }` 时新值直接写进 node 自己的内存（结果位置），
            // box 读到的是写了一半的值
            const inner = try p.box(node);
            node = .{ .repeat = .{ .inner = inner, .min = min, .max = max, .greedy = greedy } };
        }
        return node;
    }

    fn number(p: *Parser) ?u32 {
        const s = p.pos;
        while (p.peek()) |c| {
            if (!std.ascii.isDigit(c)) break;
            p.pos += 1;
        }
        if (p.pos == s) return null;
        return std.fmt.parseInt(u32, p.src[s..p.pos], 10) catch null;
    }

    fn nextCodepoint(p: *Parser) u21 {
        const len = std.unicode.utf8ByteSequenceLength(p.src[p.pos]) catch 1;
        if (p.pos + len > p.src.len) {
            p.pos += 1;
            return 0xFFFD;
        }
        const cp = std.unicode.utf8Decode(p.src[p.pos .. p.pos + len]) catch 0xFFFD;
        p.pos += len;
        return cp;
    }

    fn literal(p: *Parser, cp: u21) Error!Node {
        var list: std.ArrayList(Range) = .empty;
        try list.append(p.a, .{ .lo = cp, .hi = cp });
        if (p.flags.i) try addOtherCase(p.a, &list);
        return .{ .ranges = .{ .list = list.items, .negated = false } };
    }

    /// 一个原子；只改标志的 (?i) 返回 null
    fn parseAtom(p: *Parser) Error!?Node {
        const c = p.peek().?;
        switch (c) {
            '.' => {
                p.pos += 1;
                return .{ .any = p.flags.s };
            },
            '^' => {
                p.pos += 1;
                return .{ .assert = if (p.flags.m) .bol else .bot };
            },
            '$' => {
                p.pos += 1;
                return .{ .assert = if (p.flags.m) .eol else .eot };
            },
            '[' => return try p.parseClass(),
            '\\' => return try p.parseEscape(false),
            '(' => return try p.parseGroup(),
            '*', '+', '?' => return p.fail("重复的前面没有东西"),
            else => return try p.literal(p.nextCodepoint()),
        }
    }

    fn parseGroup(p: *Parser) Error!?Node {
        p.pos += 1;
        var index: ?u32 = null;
        const saved = p.flags;
        if (p.eat('?')) {
            if (p.eat(':')) {} else if (p.peek() == '=' or p.peek() == '!' or (p.peek() == '<' and p.pos + 1 < p.src.len and (p.src[p.pos + 1] == '=' or p.src[p.pos + 1] == '!'))) {
                return p.fail("不支持前后查找（look-around）：改成两次搜索比对，或者用 [^…] 写死不要的字符");
            } else if (p.eat('P') or p.peek() == '<') {
                if (!p.eat('<')) return p.fail("命名分组写成 (?P<名字>…)");
                const close = std.mem.findScalarPos(u8, p.src, p.pos, '>') orelse return p.fail("命名分组的 > 没有写");
                const name = p.src[p.pos..close];
                p.pos = close + 1;
                index = @intCast(p.names.items.len);
                try p.names.append(p.a, name);
            } else {
                // 标志：(?i) (?-i) (?ims) (?i:…)
                var on = true;
                while (p.peek()) |f| {
                    p.pos += 1;
                    switch (f) {
                        '-' => on = false,
                        'i' => p.flags.i = on,
                        'm' => p.flags.m = on,
                        's' => p.flags.s = on,
                        'x', 'U', 'u', 'R' => {},
                        ')' => return null, // 只改标志：管到这一组（concat）结束
                        ':' => break,
                        else => return p.fail("不认识的分组写法"),
                    }
                } else return p.fail("分组没有写完");
            }
        } else {
            index = @intCast(p.names.items.len);
            try p.names.append(p.a, "");
        }
        const inner = try p.parseAlt();
        p.flags = saved;
        if (!p.eat(')')) return p.fail("少了 )");
        return .{ .group = .{ .index = index, .inner = try p.box(inner) } };
    }

    /// 转义；in_class：在 […] 里（返回的一定是 ranges）
    fn parseEscape(p: *Parser, in_class: bool) Error!Node {
        p.pos += 1;
        const c = p.peek() orelse return p.fail("反斜杠在末尾");
        p.pos += 1;
        const cls: ?Class = switch (c) {
            'd' => .digit,
            'D' => .not_digit,
            'w' => .word,
            'W' => .not_word,
            's' => .space,
            'S' => .not_space,
            else => null,
        };
        if (cls) |k| return classNode(p.a, k);
        if (!in_class) switch (c) {
            'b' => return .{ .assert = .word },
            'B' => return .{ .assert = .not_word },
            'A' => return .{ .assert = .bot },
            'z' => return .{ .assert = .eot },
            else => {},
        };
        if (std.ascii.isDigit(c) and c != '0') return p.fail("不支持反向引用（backreference）：改成两次搜索比对");
        const cp: u21 = switch (c) {
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'f' => 0x0C,
            'v' => 0x0B,
            '0' => 0,
            'x' => try p.hexEscape(),
            'p', 'P' => return p.fail("不支持 \\p{…} Unicode 类"),
            else => if (std.ascii.isAlphanumeric(c)) return p.fail("不认识的转义") else blk: {
                p.pos -= 1;
                break :blk p.nextCodepoint();
            },
        };
        return p.literal(cp);
    }

    fn hexEscape(p: *Parser) Error!u21 {
        if (p.eat('{')) {
            const close = std.mem.findScalarPos(u8, p.src, p.pos, '}') orelse return p.fail("\\x{…} 没有写完");
            const v = std.fmt.parseInt(u21, p.src[p.pos..close], 16) catch return p.fail("\\x{…} 不是十六进制");
            p.pos = close + 1;
            return v;
        }
        if (p.pos + 2 > p.src.len) return p.fail("\\x 后面要两位十六进制");
        const v = std.fmt.parseInt(u21, p.src[p.pos .. p.pos + 2], 16) catch return p.fail("\\x 后面要两位十六进制");
        p.pos += 2;
        return v;
    }

    fn parseClass(p: *Parser) Error!Node {
        p.pos += 1;
        const negated = p.eat('^');
        var list: std.ArrayList(Range) = .empty;
        var first = true;
        while (true) {
            const c = p.peek() orelse return p.fail("[ 没有对应的 ]");
            if (c == ']' and !first) {
                p.pos += 1;
                break;
            }
            first = false;
            // POSIX 类 [:alpha:]
            if (c == '[' and p.pos + 1 < p.src.len and p.src[p.pos + 1] == ':') {
                const close = std.mem.findPos(u8, p.src, p.pos, ":]") orelse return p.fail("[: 没有写完");
                const name = p.src[p.pos + 2 .. close];
                p.pos = close + 2;
                const k: Class = if (std.mem.eql(u8, name, "alpha")) .alpha else if (std.mem.eql(u8, name, "digit")) .digit else if (std.mem.eql(u8, name, "alnum")) .alnum else if (std.mem.eql(u8, name, "space")) .space else if (std.mem.eql(u8, name, "upper")) .upper else if (std.mem.eql(u8, name, "lower")) .lower else if (std.mem.eql(u8, name, "xdigit")) .xdigit else if (std.mem.eql(u8, name, "punct")) .punct else if (std.mem.eql(u8, name, "word")) .word else return p.fail("不认识的 POSIX 类");
                try appendClass(p.a, &list, k);
                continue;
            }
            var lo: u21 = undefined;
            if (c == '\\') {
                const e = try p.parseEscape(true);
                const r = e.ranges;
                if (r.negated or r.list.len != 1 or r.list[0].lo != r.list[0].hi) {
                    // \d \w \s 这类（反选的展开成补集）
                    if (r.negated) try appendComplement(p.a, &list, r.list) else try list.appendSlice(p.a, r.list);
                    continue;
                }
                lo = r.list[0].lo;
            } else lo = p.nextCodepoint();
            var hi = lo;
            if (p.peek() == '-' and p.pos + 1 < p.src.len and p.src[p.pos + 1] != ']') {
                p.pos += 1;
                if (p.peek() == '\\') {
                    const e = try p.parseEscape(true);
                    if (e.ranges.list.len != 1 or e.ranges.negated) return p.fail("范围的终点不能是字符类");
                    hi = e.ranges.list[0].lo;
                } else hi = p.nextCodepoint();
                if (hi < lo) return p.fail("范围写反了");
            }
            try list.append(p.a, .{ .lo = lo, .hi = hi });
        }
        if (p.flags.i) try addOtherCase(p.a, &list);
        return .{ .ranges = .{ .list = list.items, .negated = negated } };
    }
};

const Class = enum { digit, not_digit, word, not_word, space, not_space, alpha, alnum, upper, lower, xdigit, punct };

/// 非 ASCII 里不算“字”的：常见标点和空白
const non_word_high = [_]Range{ .{ .lo = 0x80, .hi = 0xBF }, .{ .lo = 0x2000, .hi = 0x206F }, .{ .lo = 0x3000, .hi = 0x303F }, .{ .lo = 0xFF01, .hi = 0xFF0F }, .{ .lo = 0xFF1A, .hi = 0xFF20 }, .{ .lo = 0xFF3B, .hi = 0xFF40 }, .{ .lo = 0xFF5B, .hi = 0xFF65 } };
const word_ranges = [_]Range{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = '_', .hi = '_' }, .{ .lo = 'a', .hi = 'z' }, .{ .lo = 0xC0, .hi = 0x1FFF }, .{ .lo = 0x2070, .hi = 0x2FFF }, .{ .lo = 0x3040, .hi = 0xFF00 }, .{ .lo = 0xFF10, .hi = 0xFF19 }, .{ .lo = 0xFF21, .hi = 0xFF3A }, .{ .lo = 0xFF41, .hi = 0xFF5A }, .{ .lo = 0xFF66, .hi = 0x10FFFF } };
const space_ranges = [_]Range{ .{ .lo = '\t', .hi = '\r' }, .{ .lo = ' ', .hi = ' ' }, .{ .lo = 0x85, .hi = 0x85 }, .{ .lo = 0xA0, .hi = 0xA0 }, .{ .lo = 0x1680, .hi = 0x1680 }, .{ .lo = 0x2000, .hi = 0x200A }, .{ .lo = 0x2028, .hi = 0x2029 }, .{ .lo = 0x202F, .hi = 0x202F }, .{ .lo = 0x205F, .hi = 0x205F }, .{ .lo = 0x3000, .hi = 0x3000 } };

fn appendClass(a: Allocator, list: *std.ArrayList(Range), k: Class) !void {
    switch (k) {
        .digit => try list.append(a, .{ .lo = '0', .hi = '9' }),
        .word => try list.appendSlice(a, &word_ranges),
        .space => try list.appendSlice(a, &space_ranges),
        .alpha => try list.appendSlice(a, &.{ .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 'a', .hi = 'z' } }),
        .alnum => try list.appendSlice(a, &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 'a', .hi = 'z' } }),
        .upper => try list.append(a, .{ .lo = 'A', .hi = 'Z' }),
        .lower => try list.append(a, .{ .lo = 'a', .hi = 'z' }),
        .xdigit => try list.appendSlice(a, &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'F' }, .{ .lo = 'a', .hi = 'f' } }),
        .punct => try list.appendSlice(a, &.{ .{ .lo = '!', .hi = '/' }, .{ .lo = ':', .hi = '@' }, .{ .lo = '[', .hi = '`' }, .{ .lo = '{', .hi = '~' } }),
        .not_digit, .not_word, .not_space => {
            var inner: std.ArrayList(Range) = .empty;
            try appendClass(a, &inner, switch (k) {
                .not_digit => .digit,
                .not_word => .word,
                else => .space,
            });
            try appendComplement(a, list, inner.items);
        },
    }
}

fn classNode(a: Allocator, k: Class) !Node {
    var list: std.ArrayList(Range) = .empty;
    try appendClass(a, &list, k);
    return .{ .ranges = .{ .list = list.items, .negated = false } };
}

/// ranges 的补集（先排序合并）
fn appendComplement(a: Allocator, out: *std.ArrayList(Range), ranges: []const Range) !void {
    const sorted = try a.dupe(Range, ranges);
    std.mem.sort(Range, sorted, {}, struct {
        fn f(_: void, x: Range, y: Range) bool {
            return x.lo < y.lo;
        }
    }.f);
    var next: u21 = 0;
    for (sorted) |r| {
        if (r.lo > next) try out.append(a, .{ .lo = next, .hi = r.lo - 1 });
        if (r.hi >= next) next = if (r.hi == 0x10FFFF) 0x10FFFF else r.hi + 1;
        if (r.hi == 0x10FFFF) return;
    }
    try out.append(a, .{ .lo = next, .hi = 0x10FFFF });
}

/// 大小写不敏感：ASCII 字母补上另一种大小写
fn addOtherCase(a: Allocator, list: *std.ArrayList(Range)) !void {
    const n = list.items.len;
    for (0..n) |i| {
        const r = list.items[i];
        const pairs = [_][3]u21{ .{ 'a', 'z', 'A' }, .{ 'A', 'Z', 'a' } };
        for (pairs) |pr| {
            const lo = @max(r.lo, pr[0]);
            const hi = @min(r.hi, pr[1]);
            if (lo <= hi) try list.append(a, .{ .lo = lo - pr[0] + pr[2], .hi = hi - pr[0] + pr[2] });
        }
    }
}

// ─── 编译 ───

const Compiler = struct {
    a: Allocator,
    opts: Options,
    prog: std.ArrayList(Inst) = .empty,

    fn emit(c: *Compiler, inst: Inst) !void {
        try c.prog.append(c.a, inst);
    }

    fn pc(c: *Compiler) u32 {
        return @intCast(c.prog.items.len);
    }

    fn node(c: *Compiler, n: Node) Error!void {
        switch (n) {
            .empty => {},
            .ranges => |r| try c.emit(.{ .ranges = .{ .list = r.list, .negated = r.negated } }),
            .any => |nl| try c.emit(.{ .any = .{ .newline = nl } }),
            .assert => |k| try c.emit(.{ .assert = k }),
            .group => |g| {
                if (g.index) |i| try c.emit(.{ .save = 2 * i });
                try c.node(g.inner.*);
                if (g.index) |i| try c.emit(.{ .save = 2 * i + 1 });
            },
            .concat => |items| for (items) |it| try c.node(it),
            .alt => |branches| {
                // split L1, next; L1: a; jmp end; next: split L2, …
                var jumps: std.ArrayList(u32) = .empty;
                for (branches, 0..) |b, i| {
                    if (i + 1 < branches.len) {
                        const split = c.pc();
                        try c.emit(.{ .split = .{ .x = split + 1, .y = 0 } });
                        try c.node(b);
                        try jumps.append(c.a, c.pc());
                        try c.emit(.{ .jmp = 0 });
                        c.prog.items[split].split.y = c.pc();
                    } else try c.node(b);
                }
                for (jumps.items) |j| c.prog.items[j].jmp = c.pc();
            },
            .repeat => |r| {
                var i: u32 = 0;
                while (i < r.min) : (i += 1) try c.node(r.inner.*);
                if (r.max) |max| {
                    // 可有可无的 max - min 份：split L1, end; L1: x; split …
                    var holes: std.ArrayList(u32) = .empty;
                    while (i < max) : (i += 1) {
                        const split = c.pc();
                        try c.emit(.{ .split = .{ .x = 0, .y = 0 } });
                        try holes.append(c.a, split);
                        try c.node(r.inner.*);
                    }
                    const end = c.pc();
                    for (holes.items) |h| c.prog.items[h].split = if (r.greedy) .{ .x = h + 1, .y = end } else .{ .x = end, .y = h + 1 };
                } else {
                    // L1: split L2, end; L2: x; jmp L1; end:
                    const split = c.pc();
                    try c.emit(.{ .split = .{ .x = 0, .y = 0 } });
                    try c.node(r.inner.*);
                    try c.emit(.{ .jmp = split });
                    const end = c.pc();
                    c.prog.items[split].split = if (r.greedy) .{ .x = split + 1, .y = end } else .{ .x = end, .y = split + 1 };
                }
            },
        }
    }
};

// ─── 执行（Pike VM）───

/// 一次匹配用的线程表和捕获槽（每个搜索线程一个，反复用）
pub const Vm = struct {
    a: Allocator,
    lists: [2]List,
    stack: std.ArrayList(Frame) = .empty,
    work: []usize,
    /// 最近一次匹配的捕获（2 * groups 个，没匹配到的组是 none）
    caps: []usize,
    slots: usize,

    const List = struct { pcs: []u32, caps: []usize, len: usize = 0, mark: []u32, gen: u32 = 0 };
    const Frame = struct { pc: u32, slot: u32 = none32, value: usize = 0 };
    const none32 = std.math.maxInt(u32);

    pub fn init(a: Allocator, re: *const Regex) !Vm {
        const n = re.prog.len;
        const slots = 2 * @as(usize, re.groups);
        var vm: Vm = .{ .a = a, .lists = undefined, .work = try a.alloc(usize, slots), .caps = try a.alloc(usize, slots), .slots = slots };
        for (&vm.lists) |*l| l.* = .{ .pcs = try a.alloc(u32, n), .caps = try a.alloc(usize, n * slots), .mark = try a.alloc(u32, n) };
        for (&vm.lists) |*l| @memset(l.mark, 0);
        return vm;
    }

    pub fn deinit(vm: *Vm) void {
        for (&vm.lists) |*l| {
            vm.a.free(l.pcs);
            vm.a.free(l.caps);
            vm.a.free(l.mark);
        }
        vm.stack.deinit(vm.a);
        vm.a.free(vm.work);
        vm.a.free(vm.caps);
    }

    fn clear(l: *List) void {
        l.len = 0;
        l.gen +%= 1;
        if (l.gen == 0) {
            @memset(l.mark, 0);
            l.gen = 1;
        }
    }

    /// 从 pc 起沿空转移把线程加进表（显式栈；保存的槽回溯时还原）
    fn add(vm: *Vm, re: *const Regex, l: *List, start_pc: u32, text: []const u8, pos: usize) void {
        vm.stack.clearRetainingCapacity();
        vm.stack.append(vm.a, .{ .pc = start_pc }) catch return;
        while (vm.stack.pop()) |f| {
            if (f.slot != none32) {
                vm.work[f.slot] = f.value;
                continue;
            }
            const at = f.pc;
            if (l.mark[at] == l.gen) continue;
            l.mark[at] = l.gen;
            switch (re.prog[at]) {
                .jmp => |t| vm.stack.append(vm.a, .{ .pc = t }) catch return,
                .split => |s| {
                    vm.stack.append(vm.a, .{ .pc = s.y }) catch return;
                    vm.stack.append(vm.a, .{ .pc = s.x }) catch return;
                },
                .save => |slot| if (slot < vm.slots) {
                    vm.stack.append(vm.a, .{ .pc = 0, .slot = slot, .value = vm.work[slot] }) catch return;
                    vm.work[slot] = pos;
                    vm.stack.append(vm.a, .{ .pc = at + 1 }) catch return;
                } else vm.stack.append(vm.a, .{ .pc = at + 1 }) catch return,
                .assert => |k| if (check(k, re.opts, text, pos)) vm.stack.append(vm.a, .{ .pc = at + 1 }) catch return,
                .ranges, .any, .match => {
                    l.pcs[l.len] = at;
                    @memcpy(l.caps[l.len * vm.slots ..][0..vm.slots], vm.work);
                    l.len += 1;
                },
            }
        }
    }

    /// 从 start 起找最左的匹配；找到时 caps 是它的捕获
    pub fn run(vm: *Vm, re: *const Regex, text: []const u8, start: usize) bool {
        var cur = &vm.lists[0];
        var nxt = &vm.lists[1];
        clear(cur);
        var matched = false;
        var pos = start;
        if (re.anchored and start > 0 and !(re.opts.multi_line)) return false;
        while (true) {
            if (!matched) {
                if (cur.len == 0) {
                    // 没有在跑的线程：跳到下一个可能开始匹配的位置
                    if (re.anchored and pos > 0 and !re.opts.multi_line) break;
                    pos = skip(re, text, pos) orelse break;
                    // 空表也要清标记：上一次在这张表上走过的指令不算“已经加过”
                    clear(cur);
                }
                @memset(vm.work, none);
                vm.add(re, cur, 0, text, pos);
                if (cur.len == 0) {
                    // 这个位置连开头的断言都过不了（比如不在行首的 ^）：往后挪一个字接着试
                    if (pos >= text.len) break;
                    pos += std.unicode.utf8ByteSequenceLength(text[pos]) catch 1;
                    if (pos > text.len) pos = text.len;
                    continue;
                }
            }
            if (cur.len == 0) break;
            // 当前字符
            var cp: u21 = 0;
            var width: usize = 0;
            if (pos < text.len) {
                width = std.unicode.utf8ByteSequenceLength(text[pos]) catch 1;
                cp = if (pos + width <= text.len) std.unicode.utf8Decode(text[pos .. pos + width]) catch blk: {
                    width = 1;
                    break :blk 0xFFFD;
                } else blk: {
                    width = 1;
                    break :blk 0xFFFD;
                };
            }
            clear(nxt);
            var i: usize = 0;
            while (i < cur.len) : (i += 1) {
                const at = cur.pcs[i];
                const caps = cur.caps[i * vm.slots ..][0..vm.slots];
                const ok = switch (re.prog[at]) {
                    .ranges => |r| pos < text.len and inRanges(r.list, cp) != r.negated,
                    .any => |an| pos < text.len and (an.newline or (cp != '\n' and !(re.opts.crlf and cp == '\r'))),
                    .match => {
                        // 最左优先：记下这个匹配，优先级比它低的线程不要了
                        @memcpy(vm.caps, caps);
                        matched = true;
                        break;
                    },
                    else => false,
                };
                if (ok) {
                    @memcpy(vm.work, caps);
                    vm.add(re, nxt, at + 1, text, pos + width);
                }
            }
            if (pos >= text.len) {
                std.mem.swap(*List, &cur, &nxt);
                // 末尾：剩下的线程里在 match 上的
                for (0..cur.len) |k| if (re.prog[cur.pcs[k]] == .match) {
                    @memcpy(vm.caps, cur.caps[k * vm.slots ..][0..vm.slots]);
                    matched = true;
                    break;
                };
                break;
            }
            std.mem.swap(*List, &cur, &nxt);
            pos += width;
            if (matched and cur.len == 0) break;
        }
        return matched;
    }
};

/// 没有线程时跳到下一个可能开始匹配的位置（字面量前缀用 find，否则看首字节集合）；到头了是 null
fn skip(re: *const Regex, text: []const u8, pos: usize) ?usize {
    if (pos > text.len) return null;
    if (re.prefix.len > 0) return std.mem.findPos(u8, text, pos, re.prefix);
    const set = re.first orelse return pos;
    var i = pos;
    while (i < text.len) : (i += 1) if (set[text[i]]) return i;
    // 末尾也试一次（只有能匹配空串的才会成，而那种 first 是 null）
    return null;
}

fn inRanges(list: []const Range, cp: u21) bool {
    for (list) |r| if (cp >= r.lo and cp <= r.hi) return true;
    return false;
}

fn isWord(cp: u21) bool {
    return inRanges(&word_ranges, cp);
}

fn prevCodepoint(text: []const u8, pos: usize) ?u21 {
    if (pos == 0) return null;
    var s = pos - 1;
    while (s > 0 and pos - s < 4 and (text[s] & 0xC0) == 0x80) s -= 1;
    return std.unicode.utf8Decode(text[s..pos]) catch 0xFFFD;
}

fn nextCodepointAt(text: []const u8, pos: usize) ?u21 {
    if (pos >= text.len) return null;
    const len = std.unicode.utf8ByteSequenceLength(text[pos]) catch return 0xFFFD;
    if (pos + len > text.len) return 0xFFFD;
    return std.unicode.utf8Decode(text[pos .. pos + len]) catch 0xFFFD;
}

fn check(k: Assert, opts: Options, text: []const u8, pos: usize) bool {
    return switch (k) {
        .bot => pos == 0,
        .eot => pos == text.len,
        .bol => pos == 0 or text[pos - 1] == '\n',
        .eol => pos == text.len or text[pos] == '\n' or (opts.crlf and text[pos] == '\r' and pos + 1 < text.len and text[pos + 1] == '\n'),
        .word, .not_word => blk: {
            const before = if (prevCodepoint(text, pos)) |c| isWord(c) else false;
            const after = if (nextCodepointAt(text, pos)) |c| isWord(c) else false;
            break :blk (before != after) == (k == .word);
        },
    };
}

/// 把字面文字转义成正则
pub fn escape(a: Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text) |c| {
        if (std.mem.findScalar(u8, "\\.+*?()|[]{}^$#&-~", c) != null) try out.append(a, '\\');
        try out.append(a, c);
    }
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

fn findIn(pattern: []const u8, opts: Options, text: []const u8) !?[]const u8 {
    var re = try Regex.compile(testing.allocator, pattern, opts, null);
    defer re.deinit();
    var vm = try Vm.init(testing.allocator, &re);
    defer vm.deinit();
    const m = re.find(&vm, text, 0) orelse return null;
    return text[m.start..m.end];
}

test "正则：字面量、类、重复、懒惰、分支的最左优先、锚点、词边界、大小写、中文" {
    const Case = struct { []const u8, Options, []const u8, ?[]const u8 };
    const cases = [_]Case{
        .{ "fn \\w+\\(", .{}, "pub fn add(a: i32)", "fn add(" },
        .{ "a+", .{}, "baaab", "aaa" },
        .{ "a+?", .{}, "baaab", "a" },
        .{ "<.+?>", .{}, "<b>x</b>", "<b>" },
        .{ "<.+>", .{}, "<b>x</b>", "<b>x</b>" },
        .{ "abc|abcd", .{}, "abcd", "abc" },
        .{ "abcd|abc", .{}, "abcd", "abcd" },
        .{ "^b", .{}, "ab\nb", null },
        .{ "^b", .{ .multi_line = true }, "ab\nb", "b" },
        .{ "y$", .{ .multi_line = true, .crlf = true }, "xy\r\nz", "y" },
        .{ "\\bif\\b", .{}, "elif x", null },
        .{ "\\bif\\b", .{}, "x if y", "if" },
        .{ "alpha", .{ .case_insensitive = true }, "x ALPHA", "ALPHA" },
        .{ "(?i)beta", .{}, "Beta", "Beta" },
        .{ "中.", .{}, "这是中文", "中文" },
        .{ "[0-9]{2,3}", .{}, "a1234", "123" },
        .{ "x\\s+y", .{}, "ax  yb", "x  y" },
        .{ "<Slider\\b[^>]*\\ssx=", .{}, "<Slider\n  value={1}\n  sx={x}\n/>", "<Slider\n  value={1}\n  sx=" },
        .{ "a.c", .{}, "a\nc", null },
        .{ "a.c", .{ .dot_all = true }, "a\nc", "a\nc" },
        .{ "^\\s*$", .{ .multi_line = true }, "", "" },
        .{ "\\[[^\\]]*\\]", .{}, "a[x]b", "[x]" },
        .{ "[[:alpha:]]+", .{}, "12xx3", "xx" },
        .{ "a{", .{}, "a{", "a{" },
        .{ "x*", .{}, "abc", "" },
        .{ "(a|b)*c", .{}, "zababc", "ababc" },
        .{ "调试球\" .", .{ .multi_line = true }, "test \"调试球\" {\n", "调试球\" {" },
        .{ "Debug;\\n", .{ .multi_line = true }, "error.Debug;\n}", "Debug;\n" },
        .{ "Debug;\\n\\}", .{ .multi_line = true }, "error.Debug;\n}", "Debug;\n}" },
    };
    var bad: usize = 0;
    for (cases) |c| {
        const got = try findIn(c[0], c[1], c[2]);
        const same = if (got) |g| (c[3] != null and std.mem.eql(u8, g, c[3].?)) else c[3] == null;
        if (!same) {
            std.debug.print("对不上：/{s}/ 在 {s}：期望 {?s}，得到 {?s}\n", .{ c[0], c[2], c[3], got });
            bad += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), bad);
}

test "正则：捕获组和替换展开（$1、${name}、$$）、语法错误和不支持的写法" {
    var re = try Regex.compile(testing.allocator, "defaults\\.(?P<name>\\w+)", .{}, null);
    defer re.deinit();
    var vm = try Vm.init(testing.allocator, &re);
    defer vm.deinit();
    const text = "// defaults.Button 与 defaults.Card";
    const m = re.find(&vm, text, 0).?;
    try testing.expectEqualStrings("defaults.Button", text[m.start..m.end]);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try re.expand(&out, testing.allocator, "components.$1.${name}.$$", text, vm.caps);
    try testing.expectEqualStrings("components.Button.Button.$", out.items);
    const m2 = re.find(&vm, text, m.end).?;
    try testing.expectEqualStrings("defaults.Card", text[m2.start..m2.end]);
    var diag: Diagnostic = .{};
    try testing.expectError(error.Syntax, Regex.compile(testing.allocator, "(?![^>]*wide)", .{}, &diag));
    try testing.expect(std.mem.find(u8, diag.message, "前后查找") != null);
    try testing.expectError(error.Syntax, Regex.compile(testing.allocator, "(a)\\1", .{}, &diag));
    try testing.expectError(error.Syntax, Regex.compile(testing.allocator, "(", .{}, &diag));
}
