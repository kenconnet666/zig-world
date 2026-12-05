//! zig 编译器输出里的诊断（同 Rust 版 mat 的 zig.rs）：agent 的 check / lint、构建面板共用。
//!
//!   src\a.zig:3:50: error: no field named 'role' in struct 'X'
//!       const o: O = .{ .a11y = .{ .role = .link } };
//!                                    ^~~~
//!   src\b.zig:9:5: note: struct declared here
//!   referenced by:
//!       main: src\main.zig:12:9
//!
//! note 挂到前一条上，`referenced by` 取前两条；同一处报多次的去重。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Level = enum { @"error", warning, note };

/// 一行 `路径:行:列: 级别: 说明`
pub const Line = struct {
    path: []const u8,
    line: u32,
    col: u32,
    level: Level,
    message: []const u8,
};

/// 认一行（路径里有盘符的冒号：先找 `: error: ` 这样的标记，再从标记往前取行列）
pub fn parseLine(raw: []const u8) ?Line {
    const line = std.mem.trimEnd(u8, raw, "\r");
    var best: ?struct { at: usize, level: Level } = null;
    inline for (.{ Level.@"error", Level.warning, Level.note }) |lv| {
        const mark = ": " ++ @tagName(lv) ++ ": ";
        if (std.mem.find(u8, line, mark)) |i| if (best == null or i < best.?.at) {
            best = .{ .at = i, .level = lv };
        };
    }
    const b = best orelse return null;
    const head = line[0..b.at];
    const c2 = std.mem.findScalarLast(u8, head, ':') orelse return null;
    const c1 = std.mem.findScalarLast(u8, head[0..c2], ':') orelse return null;
    const ln = std.fmt.parseInt(u32, head[c1 + 1 .. c2], 10) catch return null;
    const col = std.fmt.parseInt(u32, head[c2 + 1 ..], 10) catch return null;
    const path = std.mem.trim(u8, head[0..c1], " ");
    if (path.len == 0) return null;
    return .{ .path = path, .line = ln, .col = col, .level = b.level, .message = line[b.at + @tagName(b.level).len + 4 ..] };
}

/// 一行里第一个 `路径:行:列`（编译错误、栈回溯、测试失败的位置都是这个样子）。路径往前取到空白、引号、括号为止，
/// 要带扩展名；盘符的冒号后面不是数字，不会认错
pub fn findLocation(text: []const u8) ?struct { path: []const u8, line: u32, col: u32 } {
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, text, i, ':')) |c1| : (i = c1 + 1) {
        var j = c1 + 1;
        while (j < text.len and std.ascii.isDigit(text[j])) j += 1;
        if (j == c1 + 1 or j >= text.len or text[j] != ':') continue;
        var k = j + 1;
        while (k < text.len and std.ascii.isDigit(text[k])) k += 1;
        if (k == j + 1) continue;
        var s = c1;
        while (s > 0 and std.mem.findScalar(u8, " \t\"'(<[", text[s - 1]) == null) s -= 1;
        const path = text[s..c1];
        if (path.len == 0 or std.mem.findScalar(u8, std.Io.Dir.path.basename(path), '.') == null) continue;
        const line = std.fmt.parseInt(u32, text[c1 + 1 .. j], 10) catch continue;
        const col = std.fmt.parseInt(u32, text[j + 1 .. k], 10) catch continue;
        return .{ .path = path, .line = line, .col = col };
    }
    return null;
}

test "位置：编译错误、带盘符的栈回溯、引号里的；没有行列的不算" {
    const t = std.testing;
    const a = findLocation("src\\a.zig:3:50: error: x").?;
    try t.expectEqualStrings("src\\a.zig", a.path);
    try t.expectEqual(@as(u32, 3), a.line);
    try t.expectEqual(@as(u32, 50), a.col);
    const b = findLocation("C:\\code\\w\\src\\b.zig:12:5: 0x7ff6 in main (x.obj)").?;
    try t.expectEqualStrings("C:\\code\\w\\src\\b.zig", b.path);
    try t.expectEqual(@as(u32, 12), b.line);
    try t.expectEqualStrings("src/c.zig", findLocation("failed at 'src/c.zig:7:1'").?.path);
    try t.expect(findLocation("time 12:30:45 done") == null);
    try t.expect(findLocation("C:\\x\\y") == null);
}

/// 一条诊断（error / warning；note 和“被引用”在 notes 里）
pub const Diag = struct {
    file: []const u8,
    line: u32,
    col: u32,
    level: Level,
    message: []const u8,
    /// 出错的那行源码（编译器原样给的，带缩进）
    source: ?[]const u8 = null,
    notes: []const []const u8 = &.{},
};

/// 解析整段输出（结果在 a 里）
pub fn parse(a: Allocator, text: []const u8) Allocator.Error![]Diag {
    var out: std.ArrayList(Diag) = .empty;
    var notes: std.ArrayList([]const u8) = .empty;
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    var in_refs: usize = 0;
    var i: usize = 0;
    while (i < lines.items.len) : (i += 1) {
        const line = lines.items[i];
        if (parseLine(line)) |p| {
            in_refs = 0;
            // 紧跟着的缩进行是源码，再下一行是 ^~~ 标记
            var source: ?[]const u8 = null;
            if (i + 1 < lines.items.len and (std.mem.startsWith(u8, lines.items[i + 1], "    ") or std.mem.startsWith(u8, lines.items[i + 1], "\t"))) {
                source = lines.items[i + 1];
                i += 1;
                if (i + 1 < lines.items.len and std.mem.startsWith(u8, std.mem.trimStart(u8, lines.items[i + 1], " \t"), "^")) i += 1;
            }
            if (p.level == .note) {
                if (out.items.len > 0 and notes.items.len < 4) try notes.append(a, try a.print("note: {s}（{s}:{d}）", .{ p.message, std.Io.Dir.path.basename(p.path), p.line }));
                continue;
            }
            try flushNotes(a, &out, &notes);
            const dup = for (out.items) |o| {
                if (o.line == p.line and o.col == p.col and std.mem.eql(u8, o.file, p.path) and std.mem.eql(u8, o.message, p.message)) break true;
            } else false;
            if (dup) {
                // 重复的那条：后面跟着的 note 不要挂到上一条上
                try out.append(a, .{ .file = "", .line = 0, .col = 0, .level = .note, .message = "" });
                continue;
            }
            try out.append(a, .{ .file = p.path, .line = p.line, .col = p.col, .level = p.level, .message = p.message, .source = source });
        } else if (std.mem.eql(u8, std.mem.trim(u8, line, " \t"), "referenced by:")) {
            in_refs = 1;
        } else if (in_refs > 0 and std.mem.startsWith(u8, line, "    ")) {
            if (in_refs <= 2 and out.items.len > 0) try notes.append(a, try a.print("被引用：{s}", .{std.mem.trim(u8, line, " \t")}));
            in_refs += 1;
        } else {
            in_refs = 0;
        }
    }
    try flushNotes(a, &out, &notes);
    // 去掉重复条目留下的占位
    var n: usize = 0;
    for (out.items) |d| if (d.level != .note) {
        out.items[n] = d;
        n += 1;
    };
    return out.items[0..n];
}

fn flushNotes(a: Allocator, out: *std.ArrayList(Diag), notes: *std.ArrayList([]const u8)) Allocator.Error!void {
    if (notes.items.len == 0) return;
    if (out.items.len > 0) {
        const last = &out.items[out.items.len - 1];
        last.notes = try std.mem.concat(a, []const u8, &.{ last.notes, notes.items });
    }
    notes.clearRetainingCapacity();
}

/// zig 自己的错误（没有位置的）：构建脚本的报错、找不到步骤……去掉构建摘要和失败命令那些噪音
pub fn generalErrors(a: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trimEnd(u8, raw, " \t\r");
        if (l.len == 0) continue;
        const noise = std.mem.startsWith(u8, l, "Build Summary") or
            std.mem.startsWith(u8, l, "failed command:") or
            std.mem.startsWith(u8, l, "+") or
            std.mem.startsWith(u8, l, "   +") or
            std.mem.find(u8, l, "transitive failure") != null or
            std.mem.startsWith(u8, l, "error: the following build command") or
            std.mem.find(u8, l, "maker.exe build") != null or
            std.mem.find(u8, l, "--listen=-") != null;
        if (!noise) try out.append(a, l);
    }
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "诊断：源码行、note、被引用取前两条、重复的去掉，总的错误去掉噪音" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "src\\ui\\props.zig:368:29: error: @reduce operation requires a vector with nonzero length\n" ++
        "        return @reduce(.Or, bytes) == 0;\n" ++
        "                            ^~~~~\n" ++
        "referenced by:\n" ++
        "    open__func_1037: src\\ui\\tree.zig:247:59\n" ++
        "    buttonGroup: src\\kit\\button_group.zig:43:22\n" ++
        "    main: src\\main.zig:1:1\n" ++
        "C:\\w\\src\\a.zig:3:5: error: no field named 'role'\n" ++
        "    x\n" ++
        "    ^\n" ++
        "src\\b.zig:9:5: note: struct declared here\n" ++
        "C:\\w\\src\\a.zig:3:5: error: no field named 'role'\n" ++
        "src\\b.zig:9:5: note: struct declared here\n" ++
        "error: 2 compilation errors\n" ++
        "Build Summary: 0/3 steps succeeded (1 failed)\n";
    const d = try parse(a, text);
    try testing.expectEqual(@as(usize, 2), d.len);
    try testing.expectEqualStrings("src\\ui\\props.zig", d[0].file);
    try testing.expectEqual(@as(u32, 368), d[0].line);
    try testing.expectEqual(@as(u32, 29), d[0].col);
    try testing.expectEqualStrings("        return @reduce(.Or, bytes) == 0;", d[0].source.?);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "被引用：open__func_1037: src\\ui\\tree.zig:247:59", "被引用：buttonGroup: src\\kit\\button_group.zig:43:22" }), d[0].notes);
    try testing.expectEqualStrings("C:\\w\\src\\a.zig", d[1].file);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"note: struct declared here（b.zig:9）"}), d[1].notes);
    const general = try generalErrors(a, text);
    var has = false;
    for (general) |g| {
        if (std.mem.eql(u8, g, "error: 2 compilation errors")) has = true;
        try testing.expect(!std.mem.startsWith(u8, g, "Build Summary"));
    }
    try testing.expect(has);
}
