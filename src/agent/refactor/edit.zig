//! 语言服务器给的改动（WorkspaceEdit）：在内存里算好每个文件的新内容，预览或者一起写下去（同 Rust 版 mat 的 refactor/edit.rs）。
//!
//! 位置是 LSP 默认的 UTF-16 码元（行内第几个），换成字节偏移；服务器给的新文本是 `\n`，CRLF 的文件按 CRLF 写；BOM 照旧。
//! documentChanges 里的新建、改名、删除按顺序做：先写已经存在的文件，再做文件操作，最后写新建 / 改名后才有的文件。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const text_mod = @import("../files/text.zig");
const Workspace = @import("../workspace.zig").Workspace;
const lsp = @import("lsp.zig");
const get = lsp.get;
const str = lsp.str;

// ───────────── 位置 ─────────────

/// (行, UTF-16 列) → 字节偏移；超出行尾的按行尾、超出文件的按文件末尾
pub fn offset(text: []const u8, line: u32, character: u32) usize {
    var start: usize = 0;
    var l: u32 = 0;
    while (l < line) : (l += 1) {
        const nl = std.mem.findScalarPos(u8, text, start, '\n') orelse return text.len;
        start = nl + 1;
    }
    var units: u32 = 0;
    var it: std.unicode.Utf8Iterator = .{ .bytes = text, .i = start };
    while (true) {
        const at = it.i;
        const c = it.nextCodepoint() orelse return text.len;
        if (units >= character or c == '\n' or c == '\r') return at;
        units += if (c >= 0x10000) 2 else 1;
    }
}

/// 字节偏移 → UTF-16 列（同一行里）
pub fn utf16Column(line_text: []const u8, byte: usize) u32 {
    var n: u32 = 0;
    var it: std.unicode.Utf8Iterator = .{ .bytes = line_text[0..@min(byte, line_text.len)], .i = 0 };
    while (it.nextCodepoint()) |c| n += if (c >= 0x10000) 2 else 1;
    return n;
}

fn position(v: Value, text: []const u8) usize {
    return offset(text, lsp.int(get(v, "line")), lsp.int(get(v, "character")));
}

// ───────────── 改动 ─────────────

/// 一处字节区间替换（位置按改之前的内容）
pub const Edit = struct { start: usize, end: usize, text: []const u8 };

const Change = struct {
    base: text_mod.TextFile,
    /// 写在文件操作之后（新建、改名后的文件）
    after_ops: bool,
    edits: std.ArrayList(Edit) = .empty,
};

const Op = union(enum) {
    create: []const u8,
    rename: struct { from: []const u8, to: []const u8 },
    delete: []const u8,
};

/// 攒起来的改动：可以来自好几个 WorkspaceEdit（几个服务器、几次请求）。都在 a（调用的 arena）里
pub const Plan = struct {
    a: Allocator,
    io: std.Io,
    files: std.StringArrayHashMapUnmanaged(Change) = .empty,
    ops: std.ArrayList(Op) = .empty,
    /// 出错时给人看的原因
    why: []const u8 = "",

    pub fn init(a: Allocator, io: std.Io) Plan {
        return .{ .a = a, .io = io };
    }

    pub fn isEmpty(p: *const Plan) bool {
        for (p.files.values()) |f| if (f.edits.items.len > 0) return false;
        return p.ops.items.len == 0;
    }

    fn fail(p: *Plan, comptime fmt: []const u8, args: anytype) error{PlanFailed} {
        p.why = p.a.print(fmt, args) catch "内存不够";
        return error.PlanFailed;
    }

    fn readBase(p: *Plan, path: []const u8) !text_mod.TextFile {
        var why: []const u8 = "";
        return text_mod.read(p.a, p.io, path, &why) catch return p.fail("读不了 {s}：{s}", .{ path, why });
    }

    /// 加一个 WorkspaceEdit（`changes` 或 `documentChanges`）
    pub fn add(p: *Plan, edit: Value) !void {
        if (get(edit, "changes") == .object) {
            var it = get(edit, "changes").object.iterator();
            while (it.next()) |e| try p.addTextEdits(e.key_ptr.*, lsp.items(e.value_ptr.*));
        }
        for (lsp.items(get(edit, "documentChanges"))) |change| {
            const kind = str(get(change, "kind")) orelse "";
            if (std.mem.eql(u8, kind, "create")) {
                try p.ops.append(p.a, .{ .create = try p.pathOf(change, "uri") });
            } else if (std.mem.eql(u8, kind, "rename")) {
                try p.ops.append(p.a, .{ .rename = .{ .from = try p.pathOf(change, "oldUri"), .to = try p.pathOf(change, "newUri") } });
            } else if (std.mem.eql(u8, kind, "delete")) {
                try p.ops.append(p.a, .{ .delete = try p.pathOf(change, "uri") });
            } else {
                const uri = str(get(get(change, "textDocument"), "uri")) orelse return p.fail("改动里没有 textDocument.uri", .{});
                try p.addTextEdits(uri, lsp.items(get(change, "edits")));
            }
        }
    }

    fn pathOf(p: *Plan, change: Value, key: []const u8) ![]const u8 {
        const uri = str(get(change, key)) orelse return p.fail("改动里的 {s} 不是文件 uri", .{key});
        return lsp.fromUri(p.a, uri);
    }

    fn entry(p: *Plan, path: []const u8) !*Change {
        if (p.files.getPtr(path)) |c| return c;
        // 新建、改名得来的文件：内容从空的或改名前的文件起，写在文件操作之后
        var renamed_from: ?[]const u8 = null;
        var i = p.ops.items.len;
        while (i > 0) {
            i -= 1;
            switch (p.ops.items[i]) {
                .rename => |r| if (samePath(r.to, path)) {
                    renamed_from = r.from;
                    break;
                },
                else => {},
            }
        }
        var created = false;
        for (p.ops.items) |op| switch (op) {
            .create => |c| if (samePath(c, path)) {
                created = true;
            },
            else => {},
        };
        const exists = if (std.Io.Dir.cwd().statFile(p.io, path, .{})) |_| true else |_| false;
        const base: text_mod.TextFile = if (renamed_from) |from| try p.readBase(from) else if (created and !exists) .{ .text = "", .bom = false, .eol = .none } else try p.readBase(path);
        try p.files.put(p.a, try p.a.dupe(u8, path), .{ .base = base, .after_ops = renamed_from != null or created });
        return p.files.getPtr(path).?;
    }

    /// 一个文件的一组 TextEdit（位置都按改之前的内容）
    pub fn addTextEdits(p: *Plan, uri: []const u8, edits: []const Value) !void {
        const path = try lsp.fromUri(p.a, uri);
        const file = try p.entry(path);
        const crlf = file.base.eol == .crlf;
        for (edits) |e| {
            const range = get(e, "range");
            const start = position(get(range, "start"), file.base.text);
            const end = @max(start, position(get(range, "end"), file.base.text));
            const new = str(get(e, "newText")) orelse "";
            try file.edits.append(p.a, .{ .start = start, .end = end, .text = if (crlf) try text_mod.convertEol(p.a, new, .crlf) else new });
        }
    }

    /// 自己算好的字节区间改动（位置按 text.read 读出的改之前的内容，写在文件操作之前）
    pub fn addByteEdits(p: *Plan, path: []const u8, edits: []const Edit) !void {
        const file = try p.entry(path);
        try file.edits.appendSlice(p.a, edits);
    }

    /// 整个文件换成新内容（自己算好的改动用）：按行比出不同的几段，每段一处改动，预览才看得清；文件不存在就新建
    pub fn setText(p: *Plan, path: []const u8, new: []const u8) !void {
        const exists = if (std.Io.Dir.cwd().statFile(p.io, path, .{})) |_| true else |_| false;
        if (!exists) try p.ops.append(p.a, .{ .create = try p.a.dupe(u8, path) });
        const base: text_mod.TextFile = if (exists) try p.readBase(path) else .{ .text = "", .bom = false, .eol = .none };
        if (std.mem.eql(u8, base.text, new)) return;
        const old_lines = try splitInclusive(p.a, base.text);
        const new_lines = try splitInclusive(p.a, new);
        var head: usize = 0;
        while (head < old_lines.len and head < new_lines.len and std.mem.eql(u8, old_lines[head], new_lines[head])) head += 1;
        const room = @min(old_lines.len, new_lines.len) - head;
        var tail: usize = 0;
        while (tail < room and std.mem.eql(u8, old_lines[old_lines.len - 1 - tail], new_lines[new_lines.len - 1 - tail])) tail += 1;
        const old_at = try lineStarts(p.a, old_lines);
        const new_at = try lineStarts(p.a, new_lines);
        var change: Change = .{ .base = base, .after_ops = !exists };
        for (try lineHunks(p.a, old_lines[head .. old_lines.len - tail], new_lines[head .. new_lines.len - tail])) |h|
            try change.edits.append(p.a, .{ .start = old_at[head + h.o1], .end = old_at[head + h.o2], .text = new[new_at[head + h.n1]..new_at[head + h.n2]] });
        try p.files.put(p.a, try p.a.dupe(u8, path), change);
    }

    /// 文件操作之外，再挪一个文件 / 目录（move 用：改完引用之后挪）
    pub fn renamePath(p: *Plan, from: []const u8, to: []const u8) !void {
        try p.ops.append(p.a, .{ .rename = .{ .from = from, .to = to } });
    }

    const Span = struct { old_start: usize, old_end: usize, new_start: usize, new_end: usize };
    const Rendered = struct { text: []const u8, spans: []const Span };

    /// 算出一个文件的新内容，和每处改动在新内容里的位置（给预览）
    fn render(p: *Plan, change: *const Change) !Rendered {
        const Idx = struct { i: usize, e: Edit };
        const list = try p.a.alloc(Idx, change.edits.items.len);
        for (change.edits.items, list, 0..) |e, *x, i| x.* = .{ .i = i, .e = e };
        // 按起点排；起点相同的照原来的顺序（LSP：同一位置的插入按数组顺序）
        std.mem.sort(Idx, list, {}, struct {
            fn lt(_: void, x: Idx, y: Idx) bool {
                return if (x.e.start != y.e.start) x.e.start < y.e.start else x.i < y.i;
            }
        }.lt);
        const text = change.base.text;
        var out: std.ArrayList(u8) = .empty;
        var spans: std.ArrayList(Span) = .empty;
        var at: usize = 0;
        for (list) |x| {
            if (x.e.start < at) return p.fail("服务器给的改动有重叠（{d} < {d}），没有写", .{ x.e.start, at });
            try out.appendSlice(p.a, text[at..x.e.start]);
            const ns = out.items.len;
            try out.appendSlice(p.a, x.e.text);
            try spans.append(p.a, .{ .old_start = x.e.start, .old_end = x.e.end, .new_start = ns, .new_end = out.items.len });
            at = x.e.end;
        }
        try out.appendSlice(p.a, text[at..]);
        return .{ .text = out.items, .spans = spans.items };
    }

    fn sortedPaths(p: *Plan) ![]const []const u8 {
        const keys = try p.a.dupe([]const u8, p.files.keys());
        std.mem.sort([]const u8, keys, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.lt);
        return keys;
    }

    /// 给人看的改动：每个文件几处，前几处的旧行、新行
    pub fn preview(p: *Plan, ws: Workspace, detail: usize) ![]const u8 {
        const a = p.a;
        var out: std.ArrayList(u8) = .empty;
        var edits: usize = 0;
        var touched: usize = 0;
        for (p.files.values()) |f| if (f.edits.items.len > 0) {
            edits += f.edits.items.len;
            touched += 1;
        };
        try out.print(a, "{d} 个文件、{d} 处改动", .{ touched, edits });
        if (p.ops.items.len > 0) try out.print(a, "，{d} 个文件操作", .{p.ops.items.len});
        try out.append(a, '\n');
        for (p.ops.items) |op| switch (op) {
            .create => |c| try out.print(a, "  新建 {s}\n", .{ws.show(a, c)}),
            .rename => |r| try out.print(a, "  挪 {s} → {s}\n", .{ ws.show(a, r.from), ws.show(a, r.to) }),
            .delete => |d| try out.print(a, "  删 {s}\n", .{ws.show(a, d)}),
        };
        var n: usize = 0;
        for (try p.sortedPaths()) |path| {
            const change = p.files.getPtr(path).?;
            if (change.edits.items.len == 0) continue;
            if (n >= detail) {
                try out.print(a, "\n……还有 {d} 个文件\n", .{touched - detail});
                break;
            }
            n += 1;
            const r = try p.render(change);
            try out.print(a, "\n## {s}（{d} 处）\n", .{ ws.show(a, path), r.spans.len });
            for (r.spans, 0..) |s, shown| {
                if (shown >= 4) {
                    try out.print(a, "  ……还有 {d} 处\n", .{r.spans.len - 4});
                    break;
                }
                const old = try linesAround(a, change.base.text, s.old_start, s.old_end);
                const new = try linesAround(a, r.text, s.new_start, s.new_end);
                if (eqlLines(old.lines, new.lines)) continue;
                // 新建的文件没有旧行
                if (change.base.text.len > 0) for (old.lines[0..@min(old.lines.len, 6)], 0..) |l, i| try out.print(a, "  {d:>5}- {s}\n", .{ old.number + i, clip(a, l) });
                for (new.lines[0..@min(new.lines.len, 6)], 0..) |l, i| try out.print(a, "  {d:>5}+ {s}\n", .{ old.number + i, clip(a, l) });
            }
        }
        return out.items;
    }

    /// 写下去：先算好所有新内容（有一个算不出来就一个都不写），再按顺序写、做文件操作。返回变化（告诉语言服务器用）
    pub fn apply(p: *Plan) ![]const lsp.FileChange {
        const a = p.a;
        const R = struct { path: []const u8, change: *Change, text: []const u8 };
        var rendered: std.ArrayList(R) = .empty;
        for (try p.sortedPaths()) |path| {
            const change = p.files.getPtr(path).?;
            if (change.edits.items.len > 0) try rendered.append(a, .{ .path = path, .change = change, .text = (try p.render(change)).text });
        }
        var changes: std.ArrayList(lsp.FileChange) = .empty;
        for (rendered.items) |r| if (!r.change.after_ops) {
            text_mod.writeAtomic(a, p.io, r.path, &.{ if (r.change.base.bom) "\xEF\xBB\xBF" else "", r.text }) catch |e| return p.fail("写不进 {s}：{t}", .{ r.path, e });
            try changes.append(a, .{ .path = r.path, .kind = .changed });
        };
        const cwd = std.Io.Dir.cwd();
        for (p.ops.items) |op| switch (op) {
            .create => |c| {
                if (cwd.statFile(p.io, c, .{})) |_| {} else |_| text_mod.writeAtomic(a, p.io, c, &.{""}) catch |e| return p.fail("建不了 {s}：{t}", .{ c, e });
                try changes.append(a, .{ .path = c, .kind = .created });
            },
            .rename => |r| {
                if (std.Io.Dir.path.dirname(r.to)) |d| cwd.createDirPath(p.io, d) catch {};
                if (cwd.statFile(p.io, r.to, .{})) |_| return p.fail("{s} 已经存在，没挪 {s}", .{ r.to, r.from }) else |_| {}
                cwd.rename(r.from, cwd, r.to, p.io) catch |e| return p.fail("挪不了 {s} → {s}：{t}", .{ r.from, r.to, e });
                for (try expandRenamed(a, p.io, r.from, r.to)) |pair| {
                    try changes.append(a, .{ .path = pair[0], .kind = .deleted });
                    try changes.append(a, .{ .path = pair[1], .kind = .created });
                }
            },
            .delete => |d| {
                cwd.deleteTree(p.io, d) catch |e| return p.fail("删不了 {s}：{t}", .{ d, e });
                try changes.append(a, .{ .path = d, .kind = .deleted });
            },
        };
        for (rendered.items) |r| if (r.change.after_ops) {
            text_mod.writeAtomic(a, p.io, r.path, &.{ if (r.change.base.bom) "\xEF\xBB\xBF" else "", r.text }) catch |e| return p.fail("写不进 {s}：{t}", .{ r.path, e });
            try changes.append(a, .{ .path = r.path, .kind = .changed });
        };
        return changes.items;
    }
};

pub fn samePath(x: []const u8, y: []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |cx, cy| {
        const nx = if (cx == '/') '\\' else std.ascii.toLower(cx);
        const ny = if (cy == '/') '\\' else std.ascii.toLower(cy);
        if (nx != ny) return false;
    }
    return true;
}

/// 挪完的目录：里面每个文件的旧路径、新路径（告诉服务器）；挪的是文件就是它自己
fn expandRenamed(a: Allocator, io: std.Io, from: []const u8, to: []const u8) ![]const [2][]const u8 {
    const st = std.Io.Dir.cwd().statFile(io, to, .{}) catch return &.{};
    if (st.kind != .directory) return try a.dupe([2][]const u8, &.{.{ from, to }});
    var out: std.ArrayList([2][]const u8) = .empty;
    try collectFiles(a, io, to, "", &out, from, to);
    return out.items;
}

fn collectFiles(a: Allocator, io: std.Io, root: []const u8, rel: []const u8, out: *std.ArrayList([2][]const u8), from: []const u8, to: []const u8) !void {
    const dir_path = if (rel.len == 0) root else try std.Io.Dir.path.join(a, &.{ root, rel });
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        const child = if (rel.len == 0) try a.dupe(u8, e.name) else try std.Io.Dir.path.join(a, &.{ rel, e.name });
        if (e.kind == .directory) try collectFiles(a, io, root, child, out, from, to) else try out.append(a, .{ try std.Io.Dir.path.join(a, &.{ from, child }), try std.Io.Dir.path.join(a, &.{ to, child }) });
    }
}

fn splitInclusive(a: Allocator, text: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    while (std.mem.findScalarPos(u8, text, start, '\n')) |nl| {
        try out.append(a, text[start .. nl + 1]);
        start = nl + 1;
    }
    if (start < text.len) try out.append(a, text[start..]);
    return out.items;
}

fn lineStarts(a: Allocator, lines: []const []const u8) ![]const usize {
    const at = try a.alloc(usize, lines.len + 1);
    at[0] = 0;
    for (lines, 0..) |l, i| at[i + 1] = at[i] + l.len;
    return at;
}

const Hunk = struct { o1: usize, o2: usize, n1: usize, n2: usize };

/// 两组行的不同之处（行号区间），按最长公共子序列对齐；太大（两边行数乘积超过 400 万）就整段算一处
fn lineHunks(a: Allocator, old: []const []const u8, new: []const []const u8) ![]const Hunk {
    const n = old.len;
    const m = new.len;
    if (n == 0 and m == 0) return &.{};
    if (n == 0 or m == 0 or n * m > 4_000_000) return try a.dupe(Hunk, &.{.{ .o1 = 0, .o2 = n, .n1 = 0, .n2 = m }});
    // lcs[i][j]：old[i..] 与 new[j..] 的最长公共子序列长度
    const lcs = try a.alloc(u32, (n + 1) * (m + 1));
    @memset(lcs, 0);
    const w = m + 1;
    var i = n;
    while (i > 0) {
        i -= 1;
        var j = m;
        while (j > 0) {
            j -= 1;
            lcs[i * w + j] = if (std.mem.eql(u8, old[i], new[j])) lcs[(i + 1) * w + j + 1] + 1 else @max(lcs[(i + 1) * w + j], lcs[i * w + j + 1]);
        }
    }
    var hunks: std.ArrayList(Hunk) = .empty;
    var oi: usize = 0;
    var nj: usize = 0;
    var open: ?[2]usize = null;
    while (oi < n or nj < m) {
        if (oi < n and nj < m and std.mem.eql(u8, old[oi], new[nj])) {
            if (open) |o| try hunks.append(a, .{ .o1 = o[0], .o2 = oi, .n1 = o[1], .n2 = nj });
            open = null;
            oi += 1;
            nj += 1;
            continue;
        }
        if (open == null) open = .{ oi, nj };
        if (nj < m and (oi == n or lcs[oi * w + nj + 1] >= lcs[(oi + 1) * w + nj])) nj += 1 else oi += 1;
    }
    if (open) |o| try hunks.append(a, .{ .o1 = o[0], .o2 = n, .n1 = o[1], .n2 = m });
    return hunks.items;
}

/// 包住 [start, end) 的整行：第一行的行号（从 1 起）和这些行
fn linesAround(a: Allocator, text: []const u8, start: usize, end: usize) !struct { number: usize, lines: []const []const u8 } {
    const line_start = if (std.mem.findScalarLast(u8, text[0..start], '\n')) |i| i + 1 else 0;
    const line_end = if (std.mem.findScalarPos(u8, text, end, '\n')) |i| i else text.len;
    const number = std.mem.countScalar(u8, text[0..line_start], '\n') + 1;
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text[line_start..line_end], '\n');
    while (it.next()) |l| try lines.append(a, std.mem.trimEnd(u8, l, "\r"));
    return .{ .number = number, .lines = lines.items };
}

fn eqlLines(x: []const []const u8, y: []const []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |l, r| if (!std.mem.eql(u8, l, r)) return false;
    return true;
}

fn clip(a: Allocator, line: []const u8) []const u8 {
    const t = std.mem.trimEnd(u8, line, " \t\r");
    const n = std.unicode.utf8CountCodepoints(t) catch return t;
    if (n <= 160) return t;
    var it: std.unicode.Utf8Iterator = .{ .bytes = t, .i = 0 };
    var k: usize = 0;
    while (k < 160) : (k += 1) _ = it.nextCodepoint();
    return std.mem.concat(a, u8, &.{ t[0..it.i], "…" }) catch t;
}

// ───────────── 测试 ─────────────

const testing = std.testing;
const tool = @import("../tool.zig");

test "UTF-16 位置换成字节偏移" {
    const text = "a😀b\r\n中c\n";
    try testing.expectEqual("a😀".len, offset(text, 0, 3));
    try testing.expectEqual("a😀b".len, offset(text, 0, 99));
    try testing.expectEqual("a😀b\r\n中".len, offset(text, 1, 1));
    try testing.expectEqual(text.len, offset(text, 9, 0));
    try testing.expectEqual(@as(u32, 3), utf16Column("a😀b", "a😀".len));
}

test "改动：按行比出几段、保留 CRLF、文件操作的顺序" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const a = f.ctx.arena;
    const io = testing.io;
    const root = f.ctx.ws.root;
    try testing.expectEqualDeep(@as([]const Hunk, &.{ .{ .o1 = 1, .o2 = 2, .n1 = 1, .n2 = 2 }, .{ .o1 = 4, .o2 = 4, .n1 = 4, .n2 = 5 } }), try lineHunks(a, &.{ "a\n", "b\n", "c\n", "d\n", "e\n" }, &.{ "a\n", "B\n", "c\n", "d\n", "x\n", "e\n" }));
    try f.write("f.ts", "a\nb\nc\nd\ne\n");
    var plan: Plan = .init(a, io);
    try plan.setText(try std.Io.Dir.path.join(a, &.{ root, "f.ts" }), "a\nB\nc\nd\nx\ne\n");
    try testing.expect(std.mem.find(u8, try plan.preview(f.ctx.ws, 5), "f.ts（2 处）") != null);
    _ = try plan.apply();
    try testing.expectEqualStrings("a\nB\nc\nd\nx\ne\n", try f.read("f.ts"));

    try f.write("a.ts", "const foo = 1;\r\nfoo + foo;\r\n");
    const a_path = try std.Io.Dir.path.join(a, &.{ root, "a.ts" });
    const uri = try lsp.toUri(a, a_path);
    const edit_json = try a.print(
        \\{{"changes":{{"{s}":[
        \\{{"range":{{"start":{{"line":0,"character":6}},"end":{{"line":0,"character":9}}}},"newText":"bar"}},
        \\{{"range":{{"start":{{"line":1,"character":0}},"end":{{"line":1,"character":3}}}},"newText":"bar"}},
        \\{{"range":{{"start":{{"line":1,"character":6}},"end":{{"line":1,"character":9}}}},"newText":"bar\n"}}]}}}}
    , .{uri});
    var plan2: Plan = .init(a, io);
    try plan2.add(try std.json.parseFromSliceLeaky(Value, a, edit_json, .{}));
    const moved = try std.Io.Dir.path.join(a, &.{ root, "sub", "b.ts" });
    try plan2.renamePath(a_path, moved);
    const shown = try plan2.preview(f.ctx.ws, 10);
    try testing.expect(std.mem.find(u8, shown, "1- const foo = 1;") != null);
    try testing.expect(std.mem.find(u8, shown, "1+ const bar = 1;") != null);
    try testing.expect(std.mem.find(u8, shown, "挪 a.ts → sub/b.ts") != null);
    _ = try plan2.apply();
    try testing.expectEqualStrings("const bar = 1;\r\nbar + bar\r\n;\r\n", try f.read("sub/b.ts"));
}
