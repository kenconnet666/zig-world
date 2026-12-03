//! 双向（UAX #9）和换行（UAX #14）验收：逐条跑 Unicode 18.0 的 BidiTest.txt、BidiCharacterTest.txt、LineBreakTest.txt，
//! 按文件报通过 / 失败数，`--show N` 列出前 N 条失败。用法：`zig build test-segment -- --show 5`。
const std = @import("std");
const text = @import("text");
const bidi = text.unicode.bidi;

const Stats = struct { pass: usize = 0, fail: usize = 0 };

var show: usize = 0;
var shown: usize = 0;

fn report(comptime fmt: []const u8, args: anytype) void {
    if (shown < show) std.debug.print(fmt ++ "\n", args);
    shown += 1;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.skip();
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "--show")) show = try std.fmt.parseInt(usize, args.next() orelse "0", 10);
    }
    var failed = false;
    inline for (.{ .{ "BidiTest", bidiTest }, .{ "BidiCharacterTest", bidiCharacterTest }, .{ "LineBreakTest", lineBreakTest } }) |t| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "third_party/unicode/" ++ t[0] ++ ".txt", gpa, .limited(64 << 20));
        defer gpa.free(bytes);
        const s = try t[1](gpa, bytes);
        std.debug.print("{s:<20} pass {d:>7}  fail {d:>5}\n", .{ t[0], s.pass, s.fail });
        if (s.fail > 0) failed = true;
    }
    if (failed) std.process.exit(1);
}

/// 算一行文字（一个段落、一行）的层级（含 L1）和去掉 X9 字符后的视觉顺序
fn run(gpa: std.mem.Allocator, classes: []const bidi.Class, cps: ?[]const u21, dir: bidi.Direction, levels: []u8, order: *std.ArrayList(u32)) !u8 {
    const para = try bidi.resolveParagraph(gpa, classes, cps, dir, levels);
    bidi.resetWhitespace(classes, levels, para, 0, classes.len);
    const all = try gpa.alloc(u32, classes.len);
    defer gpa.free(all);
    bidi.reorder(levels, all);
    order.clearRetainingCapacity();
    for (all) |i| if (!bidi.removed(classes[i])) try order.append(gpa, i);
    return para;
}

fn bidiTest(gpa: std.mem.Allocator, bytes: []const u8) !Stats {
    var s: Stats = .{};
    var expect_levels: std.ArrayList(?u8) = .empty;
    defer expect_levels.deinit(gpa);
    var expect_order: std.ArrayList(u32) = .empty;
    defer expect_order.deinit(gpa);
    var classes: std.ArrayList(bidi.Class) = .empty;
    defer classes.deinit(gpa);
    var levels: std.ArrayList(u8) = .empty;
    defer levels.deinit(gpa);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    var line_no: usize = 0;
    while (lines.next()) |raw| {
        line_no += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.startsWith(u8, line, "@Levels:")) {
            expect_levels.clearRetainingCapacity();
            var it = std.mem.tokenizeAny(u8, line[8..], " \t");
            while (it.next()) |tok| try expect_levels.append(gpa, if (tok[0] == 'x') null else try std.fmt.parseInt(u8, tok, 10));
            continue;
        }
        if (std.mem.startsWith(u8, line, "@Reorder:")) {
            expect_order.clearRetainingCapacity();
            var it = std.mem.tokenizeAny(u8, line[9..], " \t");
            while (it.next()) |tok| try expect_order.append(gpa, try std.fmt.parseInt(u32, tok, 10));
            continue;
        }
        const semi = std.mem.findScalar(u8, line, ';') orelse continue;
        classes.clearRetainingCapacity();
        var it = std.mem.tokenizeAny(u8, line[0..semi], " \t");
        while (it.next()) |tok| try classes.append(gpa, std.meta.stringToEnum(bidi.Class, tok) orelse return error.BadClass);
        const bits = try std.fmt.parseInt(u8, std.mem.trim(u8, line[semi + 1 ..], " \t"), 10);
        try levels.resize(gpa, classes.items.len);
        inline for (.{ .{ 1, bidi.Direction.auto }, .{ 2, bidi.Direction.ltr }, .{ 4, bidi.Direction.rtl } }) |d| {
            if (bits & d[0] != 0) {
                _ = try run(gpa, classes.items, null, d[1], levels.items, &order);
                if (check(expect_levels.items, levels.items, expect_order.items, order.items)) s.pass += 1 else {
                    s.fail += 1;
                    report("BidiTest:{d} {s} dir={s}\n  levels {any}\n  order  {any}", .{ line_no, line, @tagName(d[1]), levels.items, order.items });
                }
            }
        }
    }
    return s;
}

fn check(expect_levels: []const ?u8, levels: []const u8, expect_order: []const u32, order: []const u32) bool {
    if (expect_levels.len != levels.len) return false;
    for (expect_levels, levels) |e, l| if (e) |v| if (v != l) return false;
    return std.mem.eql(u32, expect_order, order);
}

/// 「× 0023 ÷ 0020 × … ÷」：÷ 是断行机会（不分强制与否），开头总是 ×、结尾总是 ÷
fn lineBreakTest(gpa: std.mem.Allocator, bytes: []const u8) !Stats {
    const lb = text.unicode.line_break;
    var s: Stats = .{};
    var utf8: std.ArrayList(u8) = .empty;
    defer utf8.deinit(gpa);
    var expect: std.ArrayList(usize) = .empty;
    defer expect.deinit(gpa);
    var got: std.ArrayList(usize) = .empty;
    defer got.deinit(gpa);
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    var line_no: usize = 0;
    while (lines.next()) |raw| {
        line_no += 1;
        const line = std.mem.trim(u8, raw[0 .. std.mem.findScalar(u8, raw, '#') orelse raw.len], " \t\r");
        if (line.len == 0) continue;
        utf8.clearRetainingCapacity();
        expect.clearRetainingCapacity();
        var it = std.mem.tokenizeAny(u8, line, " \t");
        while (it.next()) |tok| {
            if (std.mem.eql(u8, tok, "÷")) {
                if (utf8.items.len > 0) try expect.append(gpa, utf8.items.len);
            } else if (std.mem.eql(u8, tok, "×")) {} else {
                var buf: [4]u8 = undefined;
                const n = try std.unicode.utf8Encode(try std.fmt.parseInt(u21, tok, 16), &buf);
                try utf8.appendSlice(gpa, buf[0..n]);
            }
        }
        got.clearRetainingCapacity();
        var br: lb.LineBreaks = .init(utf8.items);
        while (br.next()) |b| try got.append(gpa, b.index);
        if (std.mem.eql(usize, expect.items, got.items)) s.pass += 1 else {
            s.fail += 1;
            report("LineBreakTest:{d} {s}\n  expect {any}\n  got    {any}", .{ line_no, raw, expect.items, got.items });
        }
    }
    return s;
}

fn bidiCharacterTest(gpa: std.mem.Allocator, bytes: []const u8) !Stats {
    var s: Stats = .{};
    var cps: std.ArrayList(u21) = .empty;
    defer cps.deinit(gpa);
    var classes: std.ArrayList(bidi.Class) = .empty;
    defer classes.deinit(gpa);
    var expect_levels: std.ArrayList(?u8) = .empty;
    defer expect_levels.deinit(gpa);
    var expect_order: std.ArrayList(u32) = .empty;
    defer expect_order.deinit(gpa);
    var levels: std.ArrayList(u8) = .empty;
    defer levels.deinit(gpa);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    var line_no: usize = 0;
    while (lines.next()) |raw| {
        line_no += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var fields = std.mem.splitScalar(u8, line, ';');
        cps.clearRetainingCapacity();
        classes.clearRetainingCapacity();
        var it = std.mem.tokenizeScalar(u8, fields.next().?, ' ');
        while (it.next()) |tok| {
            const cp = try std.fmt.parseInt(u21, tok, 16);
            try cps.append(gpa, cp);
            try classes.append(gpa, bidi.class(cp));
        }
        const dir: bidi.Direction = switch (try std.fmt.parseInt(u8, fields.next().?, 10)) {
            0 => .ltr,
            1 => .rtl,
            else => .auto,
        };
        const expect_para = try std.fmt.parseInt(u8, fields.next().?, 10);
        expect_levels.clearRetainingCapacity();
        it = std.mem.tokenizeScalar(u8, fields.next().?, ' ');
        while (it.next()) |tok| try expect_levels.append(gpa, if (tok[0] == 'x') null else try std.fmt.parseInt(u8, tok, 10));
        expect_order.clearRetainingCapacity();
        it = std.mem.tokenizeScalar(u8, fields.next().?, ' ');
        while (it.next()) |tok| try expect_order.append(gpa, try std.fmt.parseInt(u32, tok, 10));
        try levels.resize(gpa, cps.items.len);
        const para = try run(gpa, classes.items, cps.items, dir, levels.items, &order);
        if (para == expect_para and check(expect_levels.items, levels.items, expect_order.items, order.items)) s.pass += 1 else {
            s.fail += 1;
            report("BidiCharacterTest:{d} {s}\n  para {d} levels {any}\n  order {any}", .{ line_no, line, para, levels.items, order.items });
        }
    }
    return s;
}
