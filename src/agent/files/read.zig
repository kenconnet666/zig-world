//! read_many：一次调用读多个文件的多个片段（行号从 1 起、两端包含），或文件末尾几行；一个文件出错不影响其余的。
//! 输出格式同 Rust 版 mat 的 files/read.rs（`== 路径 第 a–b 行（共 N 行，LF）`，每行 `行号│内容`）。
//! hints：向语言服务器要类型提示插进源码（refactor/hints.zig），拿不到就说原因、照常给源码。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const text_mod = @import("text.zig");
const hints_mod = @import("../refactor/hints.zig");

pub const File = struct {
    path: []const u8,
    start: ?u32 = null,
    end: ?u32 = null,
    tail: ?u32 = null,

    pub const docs = .{
        .path = "Path relative to the project root, or absolute.",
        .start = "First line (1-based, inclusive).",
        .end = "Last line (inclusive).",
        .tail = "Read the last N lines instead.",
    };

    /// 一项可以只是路径字符串（读整个文件），也认行号后缀：`a.zig:120`（这一行前后各 context_lines 行）、`a.zig:120-180`（读这一段）——
    /// 大家引用代码的习惯写法；Windows 的盘符（`C:`）后面不是数字，不会误认。
    /// `:行号` 原来是「从这行读到 max_lines」：编译报错的 24 个位置一次读，每个几百行、合起来超了结果上限（实际碰到）；
    /// 引用一个行号要的是这一处的上下文
    pub fn jsonParseFromValue(a: Allocator, v: std.json.Value, options: std.json.ParseOptions) !File {
        if (v == .string) return fromPath(v.string);
        const Full = struct { path: []const u8, start: ?u32 = null, end: ?u32 = null, tail: ?u32 = null };
        const f = try std.json.innerParseFromValue(Full, a, v, options);
        return .{ .path = f.path, .start = f.start, .end = f.end, .tail = f.tail };
    }

    fn fromPath(p: []const u8) File {
        const colon = std.mem.findScalarLast(u8, p, ':') orelse return .{ .path = p };
        const head = p[0..colon];
        const range = p[colon + 1 ..];
        const dash = std.mem.findScalar(u8, range, '-');
        const a_s = range[0 .. dash orelse range.len];
        const start = number(a_s) orelse return .{ .path = p };
        if (head.len == 0) return .{ .path = p };
        if (dash) |d| {
            const end = number(range[d + 1 ..]) orelse return .{ .path = p };
            return .{ .path = head, .start = start, .end = end };
        }
        return .{ .path = head, .start = start -| context_lines, .end = start + context_lines };
    }

    /// `路径:行号` 读这一行前后各多少行
    pub const context_lines = 10;

    fn number(s: []const u8) ?u32 {
        if (s.len == 0) return null;
        for (s) |c| if (!std.ascii.isDigit(c)) return null;
        return std.fmt.parseInt(u32, s, 10) catch null;
    }
};

pub const Args = struct {
    files: []const File,
    max_lines: ?u32 = null,
    hints: bool = false,

    pub const docs = .{
        .hints = "Show the language server's inlay hints inline as ⟨…⟩: inferred types and parameter names (TS/JS, Rust, Zig). The server starts in the background on first use, so the first read may come without hints.",
        .files = "Files to read (1–50). Each can give a line range or tail; without them the whole file (up to max_lines). An item can also be just a path string, with an optional :line suffix (that line with 10 lines of context on each side) or :start-end suffix.",
        .max_lines = "Max lines per file when no range is given (default 400).",
    };
    pub const aliases = .{.{ "paths", "files" }};
};

pub const definition = tool.define(.{
    .name = "read_many",
    .title = "批量读",
    .description = "Read one or many files in one call, each optionally limited to a line range (start/end) or the last N lines (tail). Output is numbered lines; a missing file only reports an error for that file.",
    .read_only = true,
}, Args, call);

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    if (args.files.len == 0 or args.files.len > 50) return ctx.fail("files 要 1–50 个", .{});
    const max_lines: u32 = @max(args.max_lines orelse 400, 1);
    var out: std.ArrayList(u8) = .empty;
    const a = ctx.arena;
    for (args.files, 0..) |f, index| {
        if (index > 0) try out.append(a, '\n');
        const path = try ctx.ws.resolve(a, f.path);
        const shown = ctx.ws.show(a, path);
        var why: []const u8 = "";
        const file = text_mod.read(a, ctx.io, path, &why) catch {
            try out.print(a, "== {s}：{s}\n", .{ shown, why });
            continue;
        };
        // 按行切（结尾的换行不算新的一行，行尾的 \r 去掉）
        var lines: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, file.text, '\n');
        while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
        if (file.text.len > 0 and file.text[file.text.len - 1] == '\n') _ = lines.pop();
        if (file.text.len == 0) lines.clearRetainingCapacity();
        const total: u32 = @intCast(lines.items.len);
        var start: u32 = undefined;
        var end: u32 = undefined;
        if (f.tail) |t| {
            start = (total -| t) + 1;
            end = total;
        } else {
            start = @max(f.start orelse 1, 1);
            end = @min(f.end orelse (start + max_lines - 1), total);
        }
        var notes = try a.print("共 {d} 行，{s}{s}{s}", .{ total, file.eol.name(), if (file.bom) "，UTF-8 BOM" else "", if (file.from_editor) "，IDE 里没保存的内容" else "" });
        if (ctx.location == null) ctx.location = .{ .path = path, .line = start };
        if (start > total) {
            try out.print(a, "== {s}（{s}）：第 {d} 行超出文件末尾\n", .{ shown, notes, start });
            continue;
        }
        // 类型提示：要了才问语言服务器，拿不到就说原因、照常给源码
        var hint_map: hints_mod.Map = .empty;
        if (args.hints) {
            var hwhy: []const u8 = "";
            if (hints_mod.inlayHints(ctx, path, start, end, &hwhy)) |m| {
                hint_map = m;
                var n: usize = 0;
                var vit = m.valueIterator();
                while (vit.next()) |v| n += v.items.len;
                notes = try a.print("{s}，类型提示 {d} 个（⟨…⟩）", .{ notes, n });
            } else notes = try a.print("{s}，没有类型提示：{s}", .{ notes, hwhy });
        }
        try out.print(a, "== {s} 第 {d}–{d} 行（{s}）\n", .{ shown, start, end, notes });
        var buf: [16]u8 = undefined;
        // 16 字节装得下任何 u32
        const width = (std.mem.print(&buf, "{d}", .{end}) catch unreachable).len;
        var i = start;
        while (i <= end) : (i += 1) {
            const num = std.mem.print(&buf, "{d}", .{i}) catch unreachable;
            for (0..width - num.len) |_| try out.append(a, ' ');
            const line = if (hint_map.get(i)) |h| try hints_mod.insertHints(a, lines.items[i - 1], h.items) else lines.items[i - 1];
            try out.print(a, "{s}│{s}\n", .{ num, line });
        }
        if (end < total and f.end == null and f.tail == null) try out.print(a, "……后面还有 {d} 行（给 start/end 接着读）\n", .{total - end});
    }
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "read_many：路径字符串的行号后缀（盘符不误认）、片段、末尾几行、超出、找不到" {
    try testing.expectEqualDeep(File{ .path = "C:/x/a.zig", .start = 120, .end = 180 }, File.fromPath("C:/x/a.zig:120-180"));
    // 单个行号：前后各 10 行（开头不够的从第 1 行起，读的时候按 1 算）
    try testing.expectEqualDeep(File{ .path = "C:/x/b.zig", .start = 60, .end = 80 }, File.fromPath("C:/x/b.zig:70"));
    try testing.expectEqualDeep(File{ .path = "C:/x/b.zig", .start = 0, .end = 17 }, File.fromPath("C:/x/b.zig:7"));
    try testing.expectEqualStrings("C:/x/c.zig", File.fromPath("C:/x/c.zig").path);
    try testing.expectEqualStrings("d.zig:1-x", File.fromPath("d.zig:1-x").path);

    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const tmp = &f.tmp;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.txt", .data = "一\r\n二\r\n三\r\n四\r\n五\r\n" });
    const ctx = &f.ctx;
    const out = try call(ctx, .{ .files = &.{ .{ .path = "a.txt", .start = 2, .end = 3 }, .{ .path = "a.txt", .tail = 1 }, .{ .path = "a.txt", .start = 9 }, .{ .path = "nope.txt" } } });
    try testing.expect(std.mem.find(u8, out, "== a.txt 第 2–3 行（共 5 行，CRLF）\n2│二\n3│三\n") != null);
    try testing.expect(std.mem.find(u8, out, "5│五\n") != null);
    try testing.expect(std.mem.find(u8, out, "第 9 行超出文件末尾") != null);
    try testing.expect(std.mem.find(u8, out, "== nope.txt：找不到这个文件") != null);
    // 整篇读、只读前 2 行时提示后面还有
    const head = try call(ctx, .{ .files = &.{.{ .path = "a.txt" }}, .max_lines = 2 });
    try testing.expect(std.mem.find(u8, head, "……后面还有 3 行") != null);
}
