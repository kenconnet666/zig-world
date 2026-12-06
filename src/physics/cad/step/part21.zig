//! ISO 10303-21（STEP 交换文件）的分词和解析：只管语法，不认识实体的含义（含义在 read.zig）。
//! - 头段（HEADER）跳过，只解析 DATA 段的实例：`#12=NAME(参数,…);`，复合实例 `#12=( A(…) B(…) );`；
//! - 参数：`$`（没有）、`*`（派生的）、整数、实数、字符串、枚举 `.T.`、引用 `#3`、列表 `( … )`、带类型的值 `LENGTH_MEASURE(1.)`；
//! - 字符串按 ISO 10303-21 解码：`''` 是一个引号，`\X2\…\X0\` 是 UTF-16、`\X\hh` 是 ISO 8859-1，结果是 UTF-8；
//! - 注释 `/* … */` 跳过。
//! 所有东西在 arena 里，按编号查实例用哈希表。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Param = union(enum) {
    /// `$`
    none,
    /// `*`
    derived,
    int: i64,
    real: f64,
    string: []const u8,
    /// `.T.` 里的 T（不带点）
    enumeration: []const u8,
    ref: u64,
    list: []const Param,
    /// 带类型的值：`LENGTH_MEASURE(1.)`
    typed: Record,

    /// 数（整数也当实数）；带类型的值取里面的第一个
    pub fn number(p: Param) ?f64 {
        return switch (p) {
            .int => |i| @floatFromInt(i),
            .real => |r| r,
            .typed => |t| if (t.params.len > 0) t.params[0].number() else null,
            else => null,
        };
    }
    pub fn reference(p: Param) ?u64 {
        return if (p == .ref) p.ref else null;
    }
    pub fn items(p: Param) []const Param {
        return if (p == .list) p.list else &.{};
    }
    /// `.T.` / `.F.`（`.U.` 当 null）
    pub fn boolean(p: Param) ?bool {
        if (p != .enumeration) return null;
        if (std.mem.eql(u8, p.enumeration, "T")) return true;
        if (std.mem.eql(u8, p.enumeration, "F")) return false;
        return null;
    }
};

/// 一个实体（复合实例里的一段）：名字（大写）和参数
pub const Record = struct {
    name: []const u8,
    params: []const Param,

    pub fn param(r: Record, i: usize) Param {
        return if (i < r.params.len) r.params[i] else .none;
    }
};

pub const Instance = struct {
    id: u64,
    /// 简单实例一段；复合实例几段（按文件里的次序）
    records: []const Record,

    /// 简单实例的那段，或复合实例里名字是 name 的那段
    pub fn record(inst: Instance, name: []const u8) ?Record {
        for (inst.records) |r| if (std.mem.eql(u8, r.name, name)) return r;
        return null;
    }
    pub fn first(inst: Instance) Record {
        return inst.records[0];
    }
    pub fn is(inst: Instance, name: []const u8) bool {
        return inst.record(name) != null;
    }
};

pub const File = struct {
    instances: std.AutoHashMapUnmanaged(u64, Instance) = .empty,
    /// 按文件里的次序
    order: std.ArrayList(u64) = .empty,

    pub fn get(f: *const File, id: u64) ?Instance {
        return f.instances.get(id);
    }
};

pub const Error = error{ Syntax, UnexpectedEnd } || Allocator.Error;

pub const Diagnostic = struct { offset: usize = 0, message: []const u8 = "" };

/// 解析整个文件（结果引用 arena；字符串解码后的也在 arena 里）
pub fn parse(arena: Allocator, text: []const u8, diag: *Diagnostic) Error!File {
    var p: Parser = .{ .a = arena, .s = text, .diag = diag };
    var file: File = .{};
    // 跳到 DATA;
    const data = std.mem.find(u8, text, "DATA;") orelse return p.fail("no DATA section");
    p.i = data + 5;
    while (true) {
        p.skip();
        if (p.i >= p.s.len) return p.fail("missing ENDSEC");
        if (p.startsWith("ENDSEC")) break;
        try p.expect('#');
        const id = try p.integer();
        p.skip();
        try p.expect('=');
        p.skip();
        var records: std.ArrayList(Record) = .empty;
        if (p.peek() == '(') {
            p.i += 1;
            while (true) {
                p.skip();
                if (p.peek() == ')') {
                    p.i += 1;
                    break;
                }
                try records.append(arena, try p.record());
            }
        } else try records.append(arena, try p.record());
        p.skip();
        try p.expect(';');
        try file.instances.put(arena, id, .{ .id = id, .records = records.items });
        try file.order.append(arena, id);
    }
    return file;
}

const Parser = struct {
    a: Allocator,
    s: []const u8,
    i: usize = 0,
    diag: *Diagnostic,

    fn fail(p: *Parser, msg: []const u8) Error {
        p.diag.* = .{ .offset = p.i, .message = msg };
        return error.Syntax;
    }

    fn peek(p: *Parser) u8 {
        return if (p.i < p.s.len) p.s[p.i] else 0;
    }

    fn startsWith(p: *Parser, word: []const u8) bool {
        return std.mem.startsWith(u8, p.s[p.i..], word);
    }

    /// 空白和注释
    fn skip(p: *Parser) void {
        while (p.i < p.s.len) {
            const c = p.s[p.i];
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
                p.i += 1;
            } else if (c == '/' and p.i + 1 < p.s.len and p.s[p.i + 1] == '*') {
                const end = std.mem.findPos(u8, p.s, p.i + 2, "*/") orelse (p.s.len - 2);
                p.i = end + 2;
            } else break;
        }
    }

    fn expect(p: *Parser, c: u8) Error!void {
        if (p.peek() != c) return p.fail("unexpected character");
        p.i += 1;
    }

    fn integer(p: *Parser) Error!u64 {
        const start = p.i;
        while (p.i < p.s.len and std.ascii.isDigit(p.s[p.i])) p.i += 1;
        return std.fmt.parseInt(u64, p.s[start..p.i], 10) catch p.fail("bad integer");
    }

    fn keyword(p: *Parser) Error![]const u8 {
        const start = p.i;
        while (p.i < p.s.len and (std.ascii.isAlphanumeric(p.s[p.i]) or p.s[p.i] == '_' or p.s[p.i] == '!')) p.i += 1;
        if (p.i == start) return p.fail("expected a keyword");
        return p.s[start..p.i];
    }

    /// NAME(参数,…)
    fn record(p: *Parser) Error!Record {
        const name = try p.keyword();
        p.skip();
        try p.expect('(');
        return .{ .name = name, .params = try p.paramList() };
    }

    /// 已经读过 '('：读到对应的 ')'
    fn paramList(p: *Parser) Error![]const Param {
        var out: std.ArrayList(Param) = .empty;
        p.skip();
        if (p.peek() == ')') {
            p.i += 1;
            return out.items;
        }
        while (true) {
            p.skip();
            try out.append(p.a, try p.param());
            p.skip();
            const c = p.peek();
            p.i += 1;
            if (c == ')') break;
            if (c != ',') return p.fail("expected , or )");
        }
        return out.items;
    }

    fn param(p: *Parser) Error!Param {
        const c = p.peek();
        switch (c) {
            0 => return error.UnexpectedEnd,
            '$' => {
                p.i += 1;
                return .none;
            },
            '*' => {
                p.i += 1;
                return .derived;
            },
            '#' => {
                p.i += 1;
                return .{ .ref = try p.integer() };
            },
            '(' => {
                p.i += 1;
                return .{ .list = try p.paramList() };
            },
            '\'' => return .{ .string = try p.string() },
            '.' => {
                p.i += 1;
                const start = p.i;
                while (p.i < p.s.len and p.s[p.i] != '.') p.i += 1;
                const e = p.s[start..p.i];
                p.i += 1;
                return .{ .enumeration = e };
            },
            '"' => {
                // 二进制（几乎不用）：当字符串
                p.i += 1;
                const start = p.i;
                while (p.i < p.s.len and p.s[p.i] != '"') p.i += 1;
                p.i += 1;
                return .{ .string = p.s[start .. p.i - 1] };
            },
            else => {
                if (c == '-' or c == '+' or std.ascii.isDigit(c)) return p.numberParam();
                if (std.ascii.isAlphabetic(c)) {
                    const name = try p.keyword();
                    p.skip();
                    try p.expect('(');
                    return .{ .typed = .{ .name = name, .params = try p.paramList() } };
                }
                return p.fail("unexpected parameter");
            },
        }
    }

    fn numberParam(p: *Parser) Error!Param {
        const start = p.i;
        if (p.peek() == '-' or p.peek() == '+') p.i += 1;
        var real = false;
        while (p.i < p.s.len) : (p.i += 1) {
            const c = p.s[p.i];
            if (std.ascii.isDigit(c)) continue;
            if (c == '.' or c == 'E' or c == 'e') {
                real = true;
                continue;
            }
            if ((c == '-' or c == '+') and (p.s[p.i - 1] == 'E' or p.s[p.i - 1] == 'e')) continue;
            break;
        }
        const t = p.s[start..p.i];
        if (!real) return .{ .int = std.fmt.parseInt(i64, t, 10) catch return p.fail("bad integer") };
        // STEP 的 `1.` `1.E-5` Zig 都认
        return .{ .real = std.fmt.parseFloat(f64, t) catch return p.fail("bad real") };
    }

    /// '…'：解码成 UTF-8
    fn string(p: *Parser) Error![]const u8 {
        p.i += 1;
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            if (p.i >= p.s.len) return error.UnexpectedEnd;
            const c = p.s[p.i];
            if (c == '\'') {
                if (p.i + 1 < p.s.len and p.s[p.i + 1] == '\'') {
                    try out.append(p.a, '\'');
                    p.i += 2;
                    continue;
                }
                p.i += 1;
                return out.items;
            }
            if (c == '\\' and p.i + 1 < p.s.len) {
                if (p.startsWith("\\X2\\")) {
                    // UTF-16 的 4 位十六进制一组，到 \X0\ 为止
                    p.i += 4;
                    var units: std.ArrayList(u16) = .empty;
                    while (p.i + 4 <= p.s.len and !p.startsWith("\\X0\\")) : (p.i += 4) {
                        try units.append(p.a, std.fmt.parseInt(u16, p.s[p.i .. p.i + 4], 16) catch return p.fail("bad \\X2\\"));
                    }
                    p.i += 4;
                    var it = std.unicode.Utf16LeIterator.init(units.items);
                    while (it.nextCodepoint() catch null) |cp| {
                        var buf: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(cp, &buf) catch continue;
                        try out.appendSlice(p.a, buf[0..n]);
                    }
                    continue;
                }
                if (p.startsWith("\\X\\") and p.i + 5 <= p.s.len) {
                    const b = std.fmt.parseInt(u8, p.s[p.i + 3 .. p.i + 5], 16) catch return p.fail("bad \\X\\");
                    var buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(b, &buf) catch 1;
                    try out.appendSlice(p.a, buf[0..n]);
                    p.i += 5;
                    continue;
                }
                if (p.s[p.i + 1] == '\\') {
                    try out.append(p.a, '\\');
                    p.i += 2;
                    continue;
                }
            }
            if (c != '\r' and c != '\n') try out.append(p.a, c);
            p.i += 1;
        }
    }
};

const testing = std.testing;

test "STEP 交换文件：简单 / 复合实例、各种参数、注释、字符串解码" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text =
        \\ISO-10303-21;
        \\HEADER; FILE_NAME('x;y','',(''),(''),'','',''); ENDSEC;
        \\DATA;
        \\#1=CARTESIAN_POINT('',(1.,-2.5E-3,3));
        \\/* 注释 */ #2 = ( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) );
        \\#3=UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-07),#2,'it''s','\X2\5757\X0\ \X\E9');
        \\#4=EDGE_CURVE('',#1,#1,$,.T.);
        \\ENDSEC;
        \\END-ISO-10303-21;
    ;
    var diag: Diagnostic = .{};
    const f = try parse(arena.allocator(), text, &diag);
    try testing.expectEqual(@as(usize, 4), f.order.items.len);
    const p = f.get(1).?.first();
    try testing.expectEqualStrings("CARTESIAN_POINT", p.name);
    const xyz = p.param(1).items();
    try testing.expectEqual(@as(f64, -2.5e-3), xyz[1].number().?);
    try testing.expectEqual(@as(f64, 3), xyz[2].number().?);
    const unit = f.get(2).?;
    try testing.expectEqual(@as(usize, 3), unit.records.len);
    try testing.expectEqualStrings("MILLI", unit.record("SI_UNIT").?.param(0).enumeration);
    const u = f.get(3).?.first();
    try testing.expectEqual(@as(f64, 1e-7), u.param(0).number().?);
    try testing.expectEqual(@as(u64, 2), u.param(1).reference().?);
    try testing.expectEqualStrings("it's", u.param(2).string);
    try testing.expectEqualStrings("块 é", u.param(3).string);
    const e = f.get(4).?.first();
    try testing.expect(e.param(3) == .none);
    try testing.expectEqual(true, e.param(4).boolean().?);
}
