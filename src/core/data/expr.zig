//! 算术表达式求值（机械文档的参数和尺寸：`=w/2 + 5`、`=2*r*cos(30)`）。
//! 递归下降：加减 < 乘除 < 一元负号 < 乘方（`^`，右结合，比一元负号紧：-2^2 = -4，同数学和 Python）< 括号 / 函数。
//! 名字：变量（调用方给）、常数 pi、e；函数 sin cos tan asin acos atan atan2 sqrt abs min max floor ceil round pow，
//! 三角函数按度（自己定的：文档里给人写的角度都是度，同常见 CAD 的参数表）。名字可以是中文。
const std = @import("std");

pub const Var = struct { name: []const u8, value: f64 };

pub const Error = error{ Syntax, UnknownName, BadArgs };

/// 出错时的说明和在表达式里的字节位置
pub const Failure = struct { message: []const u8 = "", at: usize = 0 };

pub fn eval(text: []const u8, vars: []const Var, fail: *Failure) Error!f64 {
    var p: Parser = .{ .src = text, .vars = vars, .fail = fail };
    const v = try p.sum();
    p.skip();
    if (p.pos < text.len) return p.err("多出来的字符", error.Syntax);
    return v;
}

const Parser = struct {
    src: []const u8,
    pos: usize = 0,
    vars: []const Var,
    fail: *Failure,

    fn err(p: *Parser, msg: []const u8, e: Error) Error {
        p.fail.* = .{ .message = msg, .at = p.pos };
        return e;
    }

    fn skip(p: *Parser) void {
        while (p.pos < p.src.len and std.ascii.isWhitespace(p.src[p.pos])) p.pos += 1;
    }

    fn eat(p: *Parser, c: u8) bool {
        p.skip();
        if (p.pos < p.src.len and p.src[p.pos] == c) {
            p.pos += 1;
            return true;
        }
        return false;
    }

    fn sum(p: *Parser) Error!f64 {
        var v = try p.product();
        while (true) {
            if (p.eat('+')) v += try p.product() else if (p.eat('-')) v -= try p.product() else return v;
        }
    }

    fn product(p: *Parser) Error!f64 {
        var v = try p.unary();
        while (true) {
            if (p.eat('*')) v *= try p.unary() else if (p.eat('/')) v /= try p.unary() else return v;
        }
    }

    fn unary(p: *Parser) Error!f64 {
        if (p.eat('-')) return -(try p.unary());
        if (p.eat('+')) return p.unary();
        return p.power();
    }

    fn power(p: *Parser) Error!f64 {
        const base = try p.atom();
        if (p.eat('^')) return std.math.pow(f64, base, try p.unary());
        return base;
    }

    fn atom(p: *Parser) Error!f64 {
        p.skip();
        if (p.pos >= p.src.len) return p.err("表达式没写完", error.Syntax);
        const c = p.src[p.pos];
        if (c == '(') {
            p.pos += 1;
            const v = try p.sum();
            if (!p.eat(')')) return p.err("缺 )", error.Syntax);
            return v;
        }
        if (std.ascii.isDigit(c) or c == '.') return p.number();
        if (std.ascii.isAlphabetic(c) or c == '_' or c >= 0x80) return p.name();
        return p.err("这里应该是数、名字或 (", error.Syntax);
    }

    fn number(p: *Parser) Error!f64 {
        const s = p.pos;
        while (p.pos < p.src.len and (std.ascii.isDigit(p.src[p.pos]) or p.src[p.pos] == '.')) p.pos += 1;
        // 科学计数法：1e-3
        if (p.pos < p.src.len and (p.src[p.pos] == 'e' or p.src[p.pos] == 'E')) {
            var q = p.pos + 1;
            if (q < p.src.len and (p.src[q] == '+' or p.src[q] == '-')) q += 1;
            if (q < p.src.len and std.ascii.isDigit(p.src[q])) {
                p.pos = q;
                while (p.pos < p.src.len and std.ascii.isDigit(p.src[p.pos])) p.pos += 1;
            }
        }
        return std.fmt.parseFloat(f64, p.src[s..p.pos]) catch {
            p.pos = s;
            return p.err("数写得不对", error.Syntax);
        };
    }

    fn name(p: *Parser) Error!f64 {
        const s = p.pos;
        while (p.pos < p.src.len) : (p.pos += 1) {
            const c = p.src[p.pos];
            if (!(std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80)) break;
        }
        const id = p.src[s..p.pos];
        if (p.eat('(')) {
            var args: [2]f64 = undefined;
            var n: usize = 0;
            if (!p.eat(')')) {
                while (true) {
                    if (n == args.len) return p.err("参数太多", error.BadArgs);
                    args[n] = try p.sum();
                    n += 1;
                    if (p.eat(')')) break;
                    if (!p.eat(',')) return p.err("参数之间要 , 或者缺 )", error.Syntax);
                }
            }
            return call(p, id, args[0..n], s);
        }
        for (p.vars) |v| if (std.mem.eql(u8, v.name, id)) return v.value;
        if (std.mem.eql(u8, id, "pi")) return std.math.pi;
        if (std.mem.eql(u8, id, "e")) return std.math.e;
        p.pos = s;
        return p.err("不认识的名字（参数要先定义再用）", error.UnknownName);
    }

    fn call(p: *Parser, id: []const u8, a: []const f64, at: usize) Error!f64 {
        const deg = std.math.pi / 180.0;
        const one = [_]struct { []const u8, *const fn (f64) f64 }{
            .{ "sin", struct {
                fn f(x: f64) f64 {
                    return @sin(x * deg);
                }
            }.f },
            .{ "cos", struct {
                fn f(x: f64) f64 {
                    return @cos(x * deg);
                }
            }.f },
            .{ "tan", struct {
                fn f(x: f64) f64 {
                    return @tan(x * deg);
                }
            }.f },
            .{ "asin", struct {
                fn f(x: f64) f64 {
                    return std.math.asin(x) / deg;
                }
            }.f },
            .{ "acos", struct {
                fn f(x: f64) f64 {
                    return std.math.acos(x) / deg;
                }
            }.f },
            .{ "atan", struct {
                fn f(x: f64) f64 {
                    return std.math.atan(x) / deg;
                }
            }.f },
            .{ "sqrt", struct {
                fn f(x: f64) f64 {
                    return @sqrt(x);
                }
            }.f },
            .{ "abs", struct {
                fn f(x: f64) f64 {
                    return @abs(x);
                }
            }.f },
            .{ "floor", struct {
                fn f(x: f64) f64 {
                    return @floor(x);
                }
            }.f },
            .{ "ceil", struct {
                fn f(x: f64) f64 {
                    return @ceil(x);
                }
            }.f },
            .{ "round", struct {
                fn f(x: f64) f64 {
                    return @round(x);
                }
            }.f },
        };
        for (one) |f| if (std.mem.eql(u8, f[0], id)) {
            if (a.len != 1) return p.errAt("这个函数要一个参数", at, error.BadArgs);
            return f[1](a[0]);
        };
        const two = [_]struct { []const u8, *const fn (f64, f64) f64 }{
            .{ "min", struct {
                fn f(x: f64, y: f64) f64 {
                    return @min(x, y);
                }
            }.f },
            .{ "max", struct {
                fn f(x: f64, y: f64) f64 {
                    return @max(x, y);
                }
            }.f },
            .{ "pow", struct {
                fn f(x: f64, y: f64) f64 {
                    return std.math.pow(f64, x, y);
                }
            }.f },
            .{ "atan2", struct {
                fn f(y: f64, x: f64) f64 {
                    return std.math.atan2(y, x) * 180.0 / std.math.pi;
                }
            }.f },
        };
        for (two) |f| if (std.mem.eql(u8, f[0], id)) {
            if (a.len != 2) return p.errAt("这个函数要两个参数", at, error.BadArgs);
            return f[1](a[0], a[1]);
        };
        return p.errAt("不认识的函数", at, error.UnknownName);
    }

    fn errAt(p: *Parser, msg: []const u8, at: usize, e: Error) Error {
        p.pos = at;
        return p.err(msg, e);
    }
};

// ─── 测试 ───

const testing = std.testing;

test "表达式：优先级、右结合的乘方、一元负号、变量（含中文名）、按度的三角函数、两个参数的函数；错误给位置" {
    const vars = [_]Var{ .{ .name = "w", .value = 120 }, .{ .name = "厚", .value = 15 } };
    var f: Failure = .{};
    const Case = struct { []const u8, f64 };
    for ([_]Case{
        .{ "1 + 2 * 3", 7 },        .{ "(1 + 2) * 3", 9 },    .{ "2 ^ 3 ^ 2", 512 },  .{ "-2 ^ 2", -4 },
        .{ "w / 2 + 厚", 75 },     .{ "2 * cos(60)", 1 },     .{ "atan2(1, 1)", 45 }, .{ "max(w, 3) - min(1, 2)", 119 },
        .{ "1.5e1 + .5", 15.5 },    .{ "sqrt(9) + abs(-1)", 4 }, .{ "2 * pi", std.math.tau },
    }) |c| try testing.expectApproxEqAbs(c[1], try eval(c[0], &vars, &f), 1e-12);
    try testing.expectError(error.UnknownName, eval("w + h", &vars, &f));
    try testing.expectEqual(@as(usize, 4), f.at);
    try testing.expectError(error.Syntax, eval("(1 + 2", &vars, &f));
    try testing.expectError(error.BadArgs, eval("min(1)", &vars, &f));
    try testing.expectError(error.Syntax, eval("1 2", &vars, &f));
}
