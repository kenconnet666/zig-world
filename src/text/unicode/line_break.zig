//! Unicode 换行算法（UAX #14 第 57 版，Unicode 18.0）：在 UTF-8 文字里找断行机会（强制换行和可以换行的位置），
//! 位置是字节偏移，迭代不分配内存。规则按 LB2–LB31 的顺序逐条判断（用默认的非裁剪规则，LB1 用规范给的默认解析）：
//! - 字符级的规则（LB4–LB9）看前一个字符；LB9 把组合标记和 ZWJ 并进前面的基字符，之后的规则只看“元素”；
//! - 往回看的规则（`OP SP*`、`NU (SY|IS)*`、区域旗帜奇偶等）用几个状态记住；
//! - 往前看的规则（LB15b、LB15c、LB19a、LB25、LB28a）现场往后解码一两个元素。
const std = @import("std");
const data = @import("segment_data.zig");
const unicode = @import("root.zig");

pub const Class = data.LineBreak;

pub fn class(cp: u21) Class {
    return @enumFromInt(raw(cp) & 0x3F);
}

fn raw(cp: u21) u8 {
    if (cp > 0x10FFFF) return @intFromEnum(Class.XX);
    return data.lb_blocks[data.lb_index[cp / data.block]][cp % data.block];
}

/// 一个断行机会：在字节偏移 index 之前可以（mandatory 时是必须）换行
pub const Break = struct { index: usize, mandatory: bool };

/// LB1：默认解析（AI / SG / XX → AL，SA → CM 或 AL，CJ → NS）
fn resolved(cp: u21, c: Class) Class {
    return switch (c) {
        .AI, .SG, .XX => .AL,
        .SA => switch (unicode.generalCategory(cp)) {
            .Mn, .Mc => .CM,
            else => .AL,
        },
        .CJ => .NS,
        else => c,
    };
}

/// LB9 之后规则看的元素：基字符（带着并进来的组合标记）的类别和几个属性
const Elem = struct {
    c: Class,
    /// East_Asian_Width 是 F / W / H
    ea: bool = false,
    /// 一般类别是 Pi / Pf（引号的规则用）
    pi: bool = false,
    pf: bool = false,
    /// U+25CC 虚线圆（LB28a）
    dotted: bool = false,
    /// 没分配的 Extended_Pictographic（LB30b）
    emoji_cn: bool = false,

    fn of(cp: u21) Elem {
        const r = raw(cp);
        const c = resolved(cp, @enumFromInt(r & 0x3F));
        // LB10：没并进前面的 CM / ZWJ 当 AL（一般类别 Lu、宽度 Na、不是表情）
        if (c == .CM or c == .ZWJ) return .{ .c = .AL };
        const gc = unicode.generalCategory(cp);
        return .{
            .c = c,
            .ea = r & data.east_asian_bit != 0,
            .pi = gc == .Pi,
            .pf = gc == .Pf,
            .dotted = cp == 0x25CC,
            .emoji_cn = r & data.pictographic_bit != 0 and gc == .Cn,
        };
    }

    fn is(e: Elem, comptime set: anytype) bool {
        inline for (set) |c| if (e.c == c) return true;
        return false;
    }

    /// LB28a 的 (AK | ◌ | AS)
    fn aksara(e: Elem) bool {
        return e.c == .AK or e.c == .AS or e.dotted;
    }
};

fn isOpt(e: ?Elem, comptime set: anytype) bool {
    return if (e) |x| x.is(set) else false;
}

/// LB9：后面的组合标记 / ZWJ 能不能并进来
fn absorbs(c: Class) bool {
    return switch (c) {
        .BK, .CR, .LF, .NL, .SP, .ZW => false,
        else => true,
    };
}

const NumState = enum { none, number, closed };

pub const LineBreaks = struct {
    bytes: []const u8,
    pos: usize = 0,
    done: bool = false,
    /// 前一个字符的类别（LB1 解析后，未按 LB10 改）
    prev_raw: Class = .XX,
    /// 前一个和再前一个元素（null 是文字开头）
    p: ?Elem = null,
    pp: ?Elem = null,
    /// 最近一个不是 SP 的元素和它前面的元素（`X SP*` 类规则）
    last_nonsp: ?Elem = null,
    before_nonsp: ?Elem = null,
    num: NumState = .none,
    /// 以前一个元素结尾的连续区域旗帜是奇数个
    ri_odd: bool = false,

    pub fn init(bytes: []const u8) LineBreaks {
        return .{ .bytes = bytes };
    }

    fn decode(it: *const LineBreaks, at: usize) struct { cp: u21, end: usize } {
        const b = it.bytes;
        const len = std.unicode.utf8ByteSequenceLength(b[at]) catch 1;
        if (at + len > b.len) return .{ .cp = 0xFFFD, .end = b.len };
        const cp = std.unicode.utf8Decode(b[at..][0..len]) catch 0xFFFD;
        return .{ .cp = cp, .end = at + len };
    }

    /// 从 at 开始的一个元素（基字符 + 并进来的组合标记）及其结束位置；到结尾返回 null
    fn elementAt(it: *const LineBreaks, at: usize) ?struct { e: Elem, end: usize } {
        if (at >= it.bytes.len) return null;
        const d = it.decode(at);
        const e = Elem.of(d.cp);
        var end = d.end;
        if (absorbs(resolved(d.cp, class(d.cp)))) {
            while (end < it.bytes.len) {
                const n = it.decode(end);
                const c = resolved(n.cp, class(n.cp));
                if (c != .CM and c != .ZWJ) break;
                end = n.end;
            }
        }
        return .{ .e = e, .end = end };
    }

    fn peek(it: *const LineBreaks, at: usize) ?Elem {
        return if (it.elementAt(at)) |x| x.e else null;
    }

    pub fn next(it: *LineBreaks) ?Break {
        while (true) {
            if (it.pos >= it.bytes.len) {
                // LB3：结尾总是强制断开（空文字没有）
                if (it.done or it.bytes.len == 0) return null;
                it.done = true;
                return .{ .index = it.bytes.len, .mandatory = true };
            }
            const at = it.pos;
            const d = it.decode(at);
            const c = resolved(d.cp, class(d.cp));
            // LB2：开头不断
            if (at == 0) {
                it.consume(d.cp, c, d.end, false);
                continue;
            }
            const pr = it.prev_raw;
            var verdict: ?Break = null;
            var absorbed = false;
            if (pr == .BK or (pr == .CR and c != .LF) or pr == .LF or pr == .NL) {
                verdict = .{ .index = at, .mandatory = true }; // LB4、LB5
            } else if (pr == .CR) {
                // LB5：CR × LF
            } else if (c == .BK or c == .CR or c == .LF or c == .NL or c == .SP or c == .ZW) {
                // LB6、LB7
            } else if (isOpt(it.last_nonsp, .{.ZW})) {
                verdict = .{ .index = at, .mandatory = false }; // LB8：ZW SP* ÷
            } else if (pr == .ZWJ) {
                // LB8a：ZWJ 后不断（后面是组合标记时同时按 LB9 并进去）
                absorbed = c == .CM or c == .ZWJ;
            } else if ((c == .CM or c == .ZWJ) and absorbs(pr)) {
                absorbed = true; // LB9
            } else if (it.rules(Elem.of(d.cp), d.end)) {
                verdict = .{ .index = at, .mandatory = false };
            }
            it.consume(d.cp, c, d.end, absorbed);
            if (verdict) |v| return v;
        }
    }

    /// 吃掉 at 处的字符：并进前面的元素只更新前一个字符，否则是新元素
    fn consume(it: *LineBreaks, cp: u21, c: Class, end: usize, absorbed: bool) void {
        it.pos = end;
        // LB8a 的 ZWJ 要留着给下一个字符看；并进来的 CM 继续保持“能并”（它自己的类别不在 LB9 的排除里）
        it.prev_raw = c;
        if (absorbed) return;
        const e = Elem.of(cp);
        it.ri_odd = e.c == .RI and !(it.ri_odd and isOpt(it.p, .{.RI}));
        it.num = switch (e.c) {
            .NU => .number,
            .SY, .IS => if (it.num == .number) .number else .none,
            .CL, .CP => if (it.num == .number) .closed else .none,
            else => .none,
        };
        if (e.c != .SP) {
            it.before_nonsp = it.p;
            it.last_nonsp = e;
        }
        it.pp = it.p;
        it.p = e;
    }

    /// LB10–LB31：前一个元素 a 和当前元素 b 之间是否断开（b 从当前位置开始，b_end 是它字符的结尾）
    fn rules(it: *const LineBreaks, b: Elem, char_end: usize) bool {
        const a = it.p orelse return false;
        // b 这个元素（含并进来的组合标记）之后的位置，往前看用
        const after_b = blk: {
            var end = char_end;
            if (absorbs(b.c)) while (end < it.bytes.len) {
                const n = it.decode(end);
                const c = resolved(n.cp, class(n.cp));
                if (c != .CM and c != .ZWJ) break;
                end = n.end;
            };
            break :blk end;
        };
        // LB11、LB12、LB12a、LB13
        if (b.c == .WJ or a.c == .WJ) return false;
        if (a.c == .GL) return false;
        if (b.c == .GL and !a.is(.{ .SP, .HY, .HH })) return false;
        if (b.is(.{ .CL, .CP, .EX, .SY })) return false;
        // LB14：OP SP* ×
        if (isOpt(it.last_nonsp, .{.OP})) return false;
        // LB15a：(sot | BK | CR | LF | NL | OP | QU | GL | SP | ZW) [Pi&QU] SP* ×
        if (it.last_nonsp) |q| if (q.c == .QU and q.pi) {
            if (it.before_nonsp == null or isOpt(it.before_nonsp, .{ .BK, .CR, .LF, .NL, .OP, .QU, .GL, .SP, .ZW })) return false;
        };
        // LB15b：× [Pf&QU] (SP | GL | WJ | CL | QU | CP | EX | IS | SY | BK | CR | LF | NL | ZW | eot)
        if (b.c == .QU and b.pf) {
            const n = it.peek(after_b);
            if (n == null or n.?.is(.{ .SP, .GL, .WJ, .CL, .QU, .CP, .EX, .IS, .SY, .BK, .CR, .LF, .NL, .ZW })) return false;
        }
        // LB15c：SP ÷ IS NU；LB15d：× IS
        if (b.c == .IS) {
            if (a.c == .SP and isOpt(it.peek(after_b), .{.NU})) return true;
            return false;
        }
        // LB16、LB17
        if (b.c == .NS and isOpt(it.last_nonsp, .{ .CL, .CP })) return false;
        if (b.c == .B2 and isOpt(it.last_nonsp, .{.B2})) return false;
        // LB18
        if (a.c == .SP) return true;
        // LB19
        if (b.c == .QU and !b.pi) return false;
        if (a.c == .QU and !a.pf) return false;
        // LB19a
        if (b.c == .QU) {
            if (!a.ea) return false;
            const n = it.peek(after_b);
            if (n == null or !n.?.ea) return false;
        }
        if (a.c == .QU) {
            if (!b.ea) return false;
            if (it.pp == null or !it.pp.?.ea) return false;
        }
        // LB20
        if (b.c == .CB or a.c == .CB) return true;
        // LB20a：(sot | BK | CR | LF | NL | SP | ZW | CB | GL) (HY | HH) × (AL | HL)
        if (a.is(.{ .HY, .HH }) and b.is(.{ .AL, .HL }) and (it.pp == null or isOpt(it.pp, .{ .BK, .CR, .LF, .NL, .SP, .ZW, .CB, .GL }))) return false;
        // LB21、LB21a、LB21b、LB22
        if (b.is(.{ .BA, .HH, .HY, .NS }) or a.c == .BB) return false;
        if (a.is(.{ .HY, .HH }) and isOpt(it.pp, .{.HL}) and b.c != .HL) return false;
        if (a.c == .SY and b.c == .HL) return false;
        if (b.c == .IN) return false;
        // LB23、LB23a、LB24
        if (a.is(.{ .AL, .HL }) and b.c == .NU) return false;
        if (a.c == .NU and b.is(.{ .AL, .HL })) return false;
        if (a.c == .PR and b.is(.{ .ID, .EB, .EM })) return false;
        if (a.is(.{ .ID, .EB, .EM }) and b.c == .PO) return false;
        if (a.is(.{ .PR, .PO }) and b.is(.{ .AL, .HL })) return false;
        if (a.is(.{ .AL, .HL }) and b.is(.{ .PR, .PO })) return false;
        // LB25
        if (b.is(.{ .PO, .PR }) and it.num != .none) return false;
        if (a.is(.{ .PO, .PR }) and b.c == .OP) {
            if (it.elementAt(after_b)) |n| {
                if (n.e.c == .NU) return false;
                if (n.e.c == .IS and isOpt(it.peek(n.end), .{.NU})) return false;
            }
        }
        if (a.is(.{ .PO, .PR, .HY, .IS }) and b.c == .NU) return false;
        if (b.c == .NU and it.num == .number) return false;
        // LB26、LB27
        if (a.c == .JL and b.is(.{ .JL, .JV, .H2, .H3 })) return false;
        if (a.is(.{ .JV, .H2 }) and b.is(.{ .JV, .JT })) return false;
        if (a.is(.{ .JT, .H3 }) and b.c == .JT) return false;
        if (a.is(.{ .JL, .JV, .JT, .H2, .H3 }) and b.c == .PO) return false;
        if (a.c == .PR and b.is(.{ .JL, .JV, .JT, .H2, .H3 })) return false;
        // LB28
        if (a.is(.{ .AL, .HL }) and b.is(.{ .AL, .HL })) return false;
        // LB28a
        if (a.c == .AP and b.aksara()) return false;
        if (a.aksara() and b.is(.{ .VF, .VI })) return false;
        if (a.c == .VI and it.pp != null and it.pp.?.aksara() and (b.c == .AK or b.dotted)) return false;
        if (a.aksara() and b.aksara() and isOpt(it.peek(after_b), .{.VF})) return false;
        // LB29、LB30
        if (a.c == .IS and b.is(.{ .AL, .HL })) return false;
        if (a.is(.{ .AL, .HL, .NU }) and b.c == .OP and !b.ea) return false;
        if (a.c == .CP and !a.ea and b.is(.{ .AL, .HL, .NU })) return false;
        // LB30a：区域旗帜两两成对
        if (a.c == .RI and b.c == .RI and it.ri_odd) return false;
        // LB30b
        if (b.c == .EM and (a.c == .EB or a.emoji_cn)) return false;
        // LB31
        return true;
    }
};

test "换行：英文在空格后、汉字之间、换行符后断" {
    const t = std.testing;
    var it: LineBreaks = .init("Hi 你好。\nok");
    var got: [8]Break = undefined;
    var n: usize = 0;
    while (it.next()) |b| : (n += 1) got[n] = b;
    // "Hi " | "你" | "好。\n"（强制）| "ok"（结尾强制）
    try t.expectEqualSlices(Break, &.{
        .{ .index = 3, .mandatory = false },
        .{ .index = 6, .mandatory = false },
        .{ .index = 13, .mandatory = true },
        .{ .index = 15, .mandatory = true },
    }, got[0..n]);
}
