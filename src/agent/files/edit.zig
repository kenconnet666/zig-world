//! edit_many：一次调用改多个文件的多处，按原文匹配（不靠行号）。同 Rust 版 mat 的 files/edit.rs：
//! - 每处要说清期望出现几次（默认 1）：对不上就整次不写，报告是哪一处、实际几次——不会改错地方；
//! - 全部核对通过才落盘，每个文件原子替换；BOM 和换行风格照旧（old / new 里写 \n，文件是 CRLF 时自动按 CRLF 匹配和写入）；
//! - dry_run 只报告；create 新建文件（overwrite 覆盖已有的）；
//! - regex：old 是正则（多行模式），new 里 `$1` / `${名}` 引用捕获组；path 写成 glob 时改所有匹配的文件（遵守 .gitignore），
//!   等于每个文件写了 all，没有匹配的文件跳过，一个都没有才算对不上；
//! - old 对不上时找原因（只差空白就指出哪一行各缩进几格，不然说从第几行开始不一样），省一次读文件。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const text_mod = @import("text.zig");
const walk = @import("walk.zig");
const regex = @import("regex.zig");
const Workspace = @import("../workspace.zig").Workspace;

pub const Edit = struct {
    /// 不写时用顶层的 path（同一个文件的好几处）
    path: []const u8 = "",
    old: []const u8 = "",
    new: []const u8,
    regex: bool = false,
    count: ?u32 = null,
    all: bool = false,
    create: bool = false,
    overwrite: bool = false,

    pub const docs = .{
        .path = "File path relative to the project root, or absolute (left out: the top-level path). A glob (`src/**/*.ts`) edits every matching file (obeys .gitignore) like `all`, skipping files without a match.",
        .old = "Exact text to find (write line breaks as \\n; the file's CRLF is handled). Omit with create=true.",
        .new = "Replacement text (or the whole content with create=true). With regex=true, `$1` / `${name}` insert capture groups (`$$` is a literal $).",
        .regex = "Treat `old` as a regular expression (Rust regex syntax, multi-line: ^ and $ match at line ends).",
        .count = "How many times `old` must occur (default 1). The edit is refused if the count differs.",
        .all = "Replace every occurrence, however many (at least one).",
        .create = "Create a new file with `new` as its content (fails if it exists unless overwrite=true).",
        .overwrite = "With create=true: replace an existing file.",
    };
};

pub const Args = struct {
    edits: []const Edit = &.{},
    // 只改一处、新建一个文件：直接写在顶层。顶层的字符串参数客户端替调用方转义，写原文就行；
    // edits 数组里的要调用方自己写 JSON 转义，长代码（带 "\n"、'\\' 的）很容易漏一个、整次调用作废
    path: ?[]const u8 = null,
    old: ?[]const u8 = null,
    new: ?[]const u8 = null,
    regex: bool = false,
    count: ?u32 = null,
    all: bool = false,
    create: bool = false,
    overwrite: bool = false,
    dry_run: bool = false,
    pub const docs = .{
        .edits = "Replacements, applied in order per file (1–100). All are checked before anything is written. For a single edit or a new file prefer the top-level path/old/new parameters: they take raw text, no JSON escaping.",
        .path = "Single edit (instead of edits): the file. Top-level parameters take raw text — best for long code and new files. With edits: the file for the edits that leave out their own path.",
        .old = "Single edit: exact text to find.",
        .new = "Single edit: replacement text (or the whole content with create=true).",
        .regex = "Single edit: treat old as a regular expression. With edits and no top-level new: the default for every edit.",
        .count = "Single edit: how many times old must occur (default 1). With edits and no top-level new: the default for edits that leave it out.",
        .all = "Single edit: replace every occurrence. With edits and no top-level new: the default for every edit.",
        .create = "Single edit: create the file with new as its content.",
        .overwrite = "Single edit: with create=true, replace an existing file.",
        .dry_run = "Only report what would change.",
    };
};

pub const definition = tool.define(.{
    .name = "edit_many",
    .title = "批量改",
    .description = "Exact-text replacements across one or many files in one atomic call: every edit must match exactly `count` times (default 1) or nothing is written. Keeps BOM and CRLF. Also creates files (create=true), regex replacements with capture groups, and glob paths to apply an edit to every matching file.",
    .destructive = true,
}, Args, call);

const Pending = struct {
    path: []const u8,
    text: []const u8,
    bom: bool,
    created: bool,
    changes: std.ArrayList([]const u8) = .empty,
    /// 第一处改动在第几行（给 IDE 跳过去看）
    first_line: usize = 0,
};

const State = struct {
    a: Allocator,
    io: std.Io,
    ws: Workspace,
    files: std.array_hash_map.String(*Pending) = .empty,
    problems: std.ArrayList([]const u8) = .empty,

    fn problem(s: *State, comptime fmt: []const u8, args: anytype) void {
        s.problems.append(s.a, s.a.print(fmt, args) catch return) catch {};
    }
};

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    // edits 里没写 path 的用顶层的；顶层还写了 new 时，顶层的单处修改接在 edits 后面。
    // 顶层没写 new 时，顶层的 regex / all / count 也当 edits 的默认值（原来只管单处修改，写在顶层的 regex 被悄悄忽略、
    // 正则按字面找不到：实际碰到）
    const one: ?Edit = if (args.path) |p| (if (args.new) |nw| Edit{ .path = p, .old = args.old orelse "", .new = nw, .regex = args.regex, .count = args.count, .all = args.all, .create = args.create, .overwrite = args.overwrite } else if (args.edits.len == 0) return ctx.fail("顶层写了 path 就要写 new（或者在 edits 里写好几处、都用这个 path）", .{}) else null) else null;
    const list = try a.alloc(Edit, args.edits.len + @intFromBool(one != null));
    for (args.edits, list[0..args.edits.len], 1..) |e, *x, n| {
        x.* = e;
        if (e.path.len == 0) x.path = args.path orelse return ctx.fail("#{d} 没写 path（顶层也没有）", .{n});
        if (args.new == null) {
            x.regex = e.regex or args.regex;
            x.all = e.all or args.all;
            if (e.count == null) x.count = args.count;
        }
    }
    if (one) |e| list[args.edits.len] = e;
    const edits: []const Edit = list;
    if (edits.len == 0 or edits.len > 100) return ctx.fail("要 1–100 处修改（edits，或者顶层的 path / old / new）", .{});
    var s: State = .{ .a = a, .io = ctx.io, .ws = ctx.ws };
    for (edits, 1..) |e, n| {
        // old 空的、正则写错是这处编辑本身的问题：只报一次（不按 glob 展开的每个文件各报一遍），正则也只编译一次
        var re: ?regex.Regex = null;
        if (!e.create) {
            if (e.old.len == 0) {
                s.problem("#{d} {s}：old 是空的（新建文件用 create: true）", .{ n, e.path });
                continue;
            }
            if (e.regex) {
                var diag: regex.Diagnostic = .{};
                re = regex.Regex.compile(a, e.old, .{ .multi_line = true }, &diag) catch {
                    s.problem("#{d} {s}：正则写得不对：{s}", .{ n, e.path, diag.message });
                    continue;
                };
            }
        }
        if (!e.create and isGlob(e.path)) {
            const targets = expandGlob(&s, e.path) catch |err| {
                s.problem("#{d} {s}：{s}", .{ n, e.path, if (err == error.NoMatch) "glob 没有匹配到文件" else @errorName(err) });
                continue;
            };
            var hits: usize = 0;
            for (targets) |path| {
                const label = try a.print("#{d} {s}", .{ n, s.ws.show(a, path) });
                hits += try apply(&s, label, path, e, if (re) |*r| r else null, true);
            }
            if (hits == 0) s.problem("#{d} {s}：没有文件匹配 old（{s}）", .{ n, e.path, preview(a, e.old) });
            continue;
        }
        const path = try s.ws.resolve(a, e.path);
        const label = try a.print("#{d} {s}", .{ n, s.ws.show(a, path) });
        if (e.create) {
            const exists = fileExists(s.io, path);
            if (exists and !e.overwrite and !s.files.contains(path)) {
                s.problem("{s}：文件已存在（要覆盖加 overwrite: true）", .{label});
                continue;
            }
            const p = try a.create(Pending);
            p.* = .{ .path = path, .text = e.new, .bom = false, .created = !exists };
            try p.changes.append(a, try a.print("新建，{d} 行", .{lineCount(e.new)}));
            try s.files.put(a, path, p);
            continue;
        }
        _ = try apply(&s, label, path, e, if (re) |*r| r else null, false);
    }

    var out: std.ArrayList(u8) = .empty;
    if (s.problems.items.len > 0) {
        try out.print(a, "没有写入任何文件：{d} 处对不上\n", .{s.problems.items.len});
        for (s.problems.items) |p| try out.print(a, "- {s}\n", .{p});
        return out.items;
    }
    // 按路径排序（输出稳定）
    const keys = s.files.keys();
    const order = try a.alloc(usize, keys.len);
    for (order, 0..) |*o, i| o.* = i;
    std.mem.sort(usize, order, keys, struct {
        fn less(k: []const []const u8, x: usize, y: usize) bool {
            return std.mem.lessThan(u8, k[x], k[y]);
        }
    }.less);
    try out.print(a, "{s}{d} 个文件：\n", .{ if (args.dry_run) "（预览，没写）" else "改了 ", keys.len });
    for (order) |i| {
        const p = s.files.values()[i];
        if (!args.dry_run) text_mod.writeAtomic(a, ctx.io, p.path, &.{ if (p.bom) "\xEF\xBB\xBF" else "", p.text }) catch |err|
            return ctx.fail("写不进 {s}：{t}（文件被别的程序占着？）前面的文件可能已经写了", .{ s.ws.show(a, p.path), err });
        if (!args.dry_run and ctx.location == null) ctx.location = .{ .path = p.path, .line = @intCast(@max(p.first_line, 1)) };
        try out.print(a, "{s}{s}\n", .{ s.ws.show(a, p.path), if (p.created) "（新建）" else "" });
        for (p.changes.items) |c| try out.print(a, "  - {s}\n", .{c});
    }
    return out.items;
}

/// 一处编辑用在一个文件上：核对次数、替换、记下改了什么；返回替换了几处。
/// from_glob：这个文件是 glob 展开来的——没有匹配就跳过（不算对不上），有几处改几处
fn apply(s: *State, label: []const u8, path: []const u8, e: Edit, re: ?*const regex.Regex, from_glob: bool) !usize {
    const a = s.a;
    const gop = try s.files.getOrPut(a, path);
    if (!gop.found_existing) {
        var why: []const u8 = "";
        const f = text_mod.read(a, s.io, path, &why) catch {
            _ = s.files.swapRemove(path);
            // glob 展开到的二进制、太大的文件：跳过
            if (!from_glob) s.problem("{s}：{s}", .{ label, why });
            return 0;
        };
        const p = try a.create(Pending);
        p.* = .{ .path = path, .text = f.text, .bom = f.bom, .created = false };
        gop.value_ptr.* = p;
    }
    const p = gop.value_ptr.*;
    // 按文件的换行风格匹配：文件是 CRLF（或混合）而 old 只写了 \n 时，先按原样找，找不到再按 CRLF 找（正则不转：要兼顾两种换行写 \r?\n）
    const eol = text_mod.detectEol(p.text);
    var old = e.old;
    var new = e.new;
    if (re == null and (eol == .crlf or eol == .mixed) and std.mem.find(u8, old, "\r\n") == null and std.mem.findScalar(u8, old, '\n') != null and std.mem.find(u8, p.text, old) == null)
        old = try text_mod.convertEol(a, old, .crlf);
    if (eol == .crlf and std.mem.find(u8, new, "\r\n") == null) new = try text_mod.convertEol(a, new, .crlf);
    // 找出全部匹配
    var spans: std.ArrayList(regex.Span) = .empty;
    var first_caps: ?[]const usize = null;
    var vm: ?regex.Vm = null;
    if (re) |r| {
        vm = try regex.Vm.init(a, r);
        var at: usize = 0;
        while (at <= p.text.len) {
            const m = r.find(&vm.?, p.text, at) orelse break;
            if (first_caps == null) first_caps = try a.dupe(usize, vm.?.caps);
            try spans.append(a, m);
            at = if (m.end > m.start) m.end else m.end + 1;
        }
    } else {
        var at: usize = 0;
        while (std.mem.findPos(u8, p.text, at, old)) |i| : (at = i + old.len) try spans.append(a, .{ .start = i, .end = i + old.len });
    }
    const found = spans.items.len;
    if (found == 0) {
        if (!from_glob) {
            const hint = if (re == null) (if (nearMiss(a, p.text, e.old)) |h| try a.print("；{s}", .{h}) else "") else "";
            s.problem("{s}：找不到 old（{s}）{s}", .{ label, preview(a, e.old), hint });
        }
        // 这次没匹配、之前也没改过的文件不留在待写里（glob 展开时不然会报成“改了”）
        if (p.changes.items.len == 0 and !p.created) _ = s.files.swapRemove(path);
        return 0;
    }
    const expected = e.count orelse 1;
    if (!from_glob and !e.all and found != expected) {
        s.problem("{s}：old 出现 {d} 次，期望 {d} 次（{s}）——给更长的上下文，或写 count / all", .{ label, found, expected, preview(a, e.old) });
        return 0;
    }
    const line = std.mem.countScalar(u8, p.text[0..spans.items[0].start], '\n') + 1;
    if (p.first_line == 0 or line < p.first_line) p.first_line = line;
    // 报告里写实际的原文和替换结果：正则只写模式时看不出会改成什么
    var shown_old = e.old;
    var shown_new = e.new;
    if (re) |r| {
        shown_old = p.text[spans.items[0].start..spans.items[0].end];
        var ex: std.ArrayList(u8) = .empty;
        try r.expand(&ex, a, e.new, p.text, first_caps.?);
        shown_new = ex.items;
    }
    // 替换（正则每处按自己的捕获组展开）
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, p.text.len);
    var last: usize = 0;
    for (spans.items) |m| {
        try out.appendSlice(a, p.text[last..m.start]);
        if (re) |r| {
            _ = r.find(&vm.?, p.text, m.start) orelse unreachable;
            try r.expand(&out, a, new, p.text, vm.?.caps);
        } else try out.appendSlice(a, new);
        last = m.end;
    }
    try out.appendSlice(a, p.text[last..]);
    p.text = out.items;
    const sample = if (re != null and found > 1) "（第一处）" else "";
    try p.changes.append(a, try a.print("第 {d} 行起替换 {d} 处{s}：{s} → {s}", .{ line, found, sample, preview(a, shown_old), preview(a, shown_new) }));
    return found;
}

fn fileExists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

fn lineCount(t: []const u8) usize {
    if (t.len == 0) return 0;
    return std.mem.countScalar(u8, t, '\n') + @intFromBool(t[t.len - 1] != '\n');
}

/// 路径里有通配符：*、?、[…]、{a,b}
fn isGlob(p: []const u8) bool {
    return std.mem.findAny(u8, p, "*?[{") != null;
}

/// glob → 匹配的文件：从前面不带通配符的那段目录开始遍历（遵守 .gitignore），剩下的部分当 include
fn expandGlob(s: *State, pattern_in: []const u8) ![]const []const u8 {
    const a = s.a;
    const pattern = try a.dupe(u8, pattern_in);
    for (pattern) |*c| if (c.* == '\\') {
        c.* = '/';
    };
    const wild = std.mem.findAny(u8, pattern, "*?[{") orelse pattern.len;
    const split = if (std.mem.findScalarLast(u8, pattern[0..wild], '/')) |i| i + 1 else 0;
    const base = try s.ws.resolve(a, if (split == 0) "." else pattern[0 .. split - 1]);
    const r = try walk.collect(a, s.io, base, .{ .include = &.{pattern[split..]} });
    if (r.files.len == 0) return error.NoMatch;
    const out = try a.alloc([]const u8, r.files.len);
    for (r.files, out) |f, *o| o.* = f.path;
    return out;
}

/// 一段文字的简短预览（单行、截断到 60 个字）
fn preview(a: Allocator, t: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(a, "「") catch return t;
    var n: usize = 0;
    var i: usize = 0;
    while (i < t.len) {
        if (n == 60) {
            out.appendSlice(a, "…") catch {};
            break;
        }
        if (t[i] == '\r' and i + 1 < t.len and t[i + 1] == '\n') i += 1;
        if (t[i] == '\n') {
            out.appendSlice(a, "⏎") catch {};
            i += 1;
        } else {
            const len = std.unicode.utf8ByteSequenceLength(t[i]) catch 1;
            out.appendSlice(a, t[i..@min(i + len, t.len)]) catch {};
            i += len;
        }
        n += 1;
    }
    out.appendSlice(a, "」") catch {};
    return out.items;
}

/// old 对不上时找原因：只差空白就指出哪一行、各缩进几格；不然找 old 的第一行在哪、从第几行开始不一样。
/// old 可以从一行中间开始、在一行中间结束
fn nearMiss(a: Allocator, text: []const u8, old: []const u8) ?[]const u8 {
    const file = splitLines(a, text) catch return null;
    const want = splitLines(a, old) catch return null;
    const first = for (want, 0..) |l, i| {
        if (std.mem.trim(u8, l, " \t").len > 0) break i;
    } else return null;
    const key = std.mem.trim(u8, want[first], " \t");
    var best: ?struct { i: usize, n: usize } = null;
    for (file, 0..) |line, i| {
        if (!std.mem.endsWith(u8, std.mem.trim(u8, line, " \t"), key)) continue;
        var n: usize = 1;
        while (first + n < want.len and i + n < file.len) {
            const w = std.mem.trim(u8, want[first + n], " \t");
            const f = std.mem.trim(u8, file[i + n], " \t");
            const last = first + n == want.len - 1;
            if (std.mem.eql(u8, w, f) or (last and std.mem.startsWith(u8, f, w))) n += 1 else break;
        }
        if (best == null or n > best.?.n) best = .{ .i = i, .n = n };
    }
    const b = best orelse return null;
    const indent = struct {
        fn of(s: []const u8) usize {
            return s.len - std.mem.trimStart(u8, s, " \t").len;
        }
    }.of;
    if (first + b.n == want.len) {
        // 第一处缩进不同的行：old 的第一行常从一行中间开始（没有前导空白），那时不比它
        var k: usize = 0;
        while (k < b.n) : (k += 1) {
            const w = want[first + k];
            if (k == 0 and indent(w) == 0) continue;
            if (indent(w) != indent(file[b.i + k])) {
                return a.print("第 {d} 行起只差空白：第 {d} 行文件里缩进 {d} 格，old 里 {d} 格", .{ b.i + 1, b.i + k + 1, indent(file[b.i + k]), indent(w) }) catch null;
            }
        }
        return a.print("第 {d} 行起只差空白：缩进格数都一样，差在制表符 / 空格或行尾空格", .{b.i + 1}) catch null;
    }
    const actual = if (b.i + b.n < file.len) preview(a, std.mem.trim(u8, file[b.i + b.n], " \t")) else "";
    return a.print("第 {d} 行起对得上 {d} 行，接下来 old 是{s}，文件里是{s}", .{ b.i + 1, b.n, preview(a, std.mem.trim(u8, want[first + b.n], " \t")), actual }) catch null;
}

fn splitLines(a: Allocator, t: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| try out.append(a, std.mem.trimEnd(u8, l, "\r"));
    if (t.len > 0 and t[t.len - 1] == '\n') _ = out.pop();
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const Fixture = tool.Fixture;

test "edit_many：只差空白时指出哪一行和缩进；中间一行写错时指出" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "fn a() {\n    if x {\n        call(1);\n    }\n}\n";
    try testing.expectEqualStrings("第 2 行起只差空白：第 2 行文件里缩进 4 格，old 里 2 格", nearMiss(a, text, "  if x {\n      call(1);").?);
    try testing.expectEqualStrings("第 2 行起只差空白：第 3 行文件里缩进 8 格，old 里 6 格", nearMiss(a, text, "x {\n      call(1);").?);
    try testing.expectEqualStrings("第 1 行起只差空白：缩进格数都一样，差在制表符 / 空格或行尾空格", nearMiss(a, "a {\n\tb;\n}\n", "a {\n b;").?);
    try testing.expectEqualStrings("第 2 行起对得上 1 行，接下来 old 是「call(2);」，文件里是「call(1);」", nearMiss(a, text, "    if x {\n        call(2);").?);
    try testing.expect(nearMiss(a, text, "nothing here") == null);
}

test "edit_many：顶层的单处修改写原文（新建、替换）；edits 的 JSON 漏了转义时说清第几行第几列" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const a = f.ctx.arena;
    const Value = std.json.Value;
    // 走完整的调用（客户端给的是 JSON 对象）：代码里的引号、反斜杠、中文原样写进去
    const code = "const s = \"a\\n中文\";\nconst c = '\\\\';\n";
    var obj: std.json.ObjectMap = .empty;
    try obj.put(a, "path", .{ .string = "n.zig" });
    try obj.put(a, "new", .{ .string = code });
    try obj.put(a, "create", .{ .bool = true });
    var r = definition.call(&f.ctx, .{ .object = obj });
    try testing.expect(!r.is_error);
    try testing.expectEqualStrings(code, try f.read("n.zig"));
    var obj2: std.json.ObjectMap = .empty;
    try obj2.put(a, "path", .{ .string = "n.zig" });
    try obj2.put(a, "old", .{ .string = "中文" });
    try obj2.put(a, "new", .{ .string = "英文" });
    r = definition.call(&f.ctx, .{ .object = obj2 });
    try testing.expect(!r.is_error);
    try testing.expect(std.mem.find(u8, try f.read("n.zig"), "英文") != null);
    // edits 是字符串（客户端按说明里的 ["array","string"] 传过来），其中一个反斜杠没转义
    var obj3: std.json.ObjectMap = .empty;
    try obj3.put(a, "edits", .{ .string = "[{\"path\": \"n.zig\",\n \"old\": \"x\", \"new\": \"bad \\q here\"}]" });
    r = definition.call(&f.ctx, .{ .object = obj3 });
    try testing.expect(r.is_error);
    try testing.expect(std.mem.find(u8, r.text, "第 2 行") != null);
    try testing.expect(std.mem.find(u8, r.text, "edits") != null);
    // 同一个文件的好几处：edits 里不写 path，用顶层的
    const out = try call(&f.ctx, .{ .path = "n.zig", .edits = &.{ .{ .old = "英文", .new = "中文" }, .{ .old = "const c", .new = "const ch" } } });
    try testing.expect(std.mem.find(u8, out, "改了 1 个文件") != null);
    try testing.expect(std.mem.find(u8, try f.read("n.zig"), "const ch = ") != null);
    // 顶层也没有 path：说清是第几处
    try testing.expectError(error.ToolFailed, call(&f.ctx, .{ .edits = &.{.{ .old = "x", .new = "y" }} }));
    try testing.expect(std.mem.find(u8, f.ctx.message, "#1 没写 path") != null);
    _ = Value;
}

test "edit_many：CRLF 和 BOM 照旧、次数对不上不写、跨文件全有或全无、新建" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "a.txt", .data = "\xEF\xBB\xBFone\r\ntwo\r\ntwo\r\n" });
    var out = try call(&f.ctx, .{ .edits = &.{.{ .path = "a.txt", .old = "two", .new = "2" }} });
    try testing.expect(std.mem.find(u8, out, "出现 2 次，期望 1 次") != null);
    out = try call(&f.ctx, .{ .edits = &.{.{ .path = "a.txt", .old = "one\ntwo", .new = "ONE\nTWO" }} });
    try testing.expect(std.mem.find(u8, out, "改了 1 个文件") != null);
    try testing.expectEqualStrings("\xEF\xBB\xBFONE\r\nTWO\r\ntwo\r\n", try f.read("a.txt"));
    try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "b.txt", .data = "y\n" });
    out = try call(&f.ctx, .{ .edits = &.{ .{ .path = "a.txt", .old = "ONE", .new = "1" }, .{ .path = "b.txt", .old = "nope", .new = "N" } } });
    try testing.expect(std.mem.find(u8, out, "没有写入任何文件") != null);
    try testing.expectEqualStrings("\xEF\xBB\xBFONE\r\nTWO\r\ntwo\r\n", try f.read("a.txt"));
    out = try call(&f.ctx, .{ .edits = &.{.{ .path = "new/c.txt", .new = "hi\n", .create = true }} });
    try testing.expect(std.mem.find(u8, out, "（新建）") != null);
    try testing.expectEqualStrings("hi\n", try f.read("new/c.txt"));
    out = try call(&f.ctx, .{ .edits = &.{.{ .path = "new/c.txt", .new = "x", .create = true }} });
    try testing.expect(std.mem.find(u8, out, "文件已存在") != null);
}

test "edit_many：正则配 glob——捕获组、没匹配的文件跳过、扩展名不对的不碰、{a,b}、正则写错只报一次" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const io = testing.io;
    try f.tmp.dir.createDirPath(io, "src/a");
    try f.tmp.dir.writeFile(io, .{ .sub_path = "src/x.ts", .data = "// defaults.Button 与 defaults.Card\n" });
    try f.tmp.dir.writeFile(io, .{ .sub_path = "src/a/y.ts", .data = "// defaults.Input\n" });
    try f.tmp.dir.writeFile(io, .{ .sub_path = "src/a/z.ts", .data = "// 没有\n" });
    try f.tmp.dir.writeFile(io, .{ .sub_path = "src/a/w.md", .data = "defaults.Md\n" });
    var out = try call(&f.ctx, .{ .edits = &.{.{ .path = "src/**/*.ts", .old = "defaults\\.(\\w+)", .new = "components.$1.defaults", .regex = true }} });
    try testing.expect(std.mem.find(u8, out, "改了 2 个文件") != null);
    try testing.expect(std.mem.find(u8, out, "替换 2 处（第一处）：「defaults.Button」 → 「components.Button.defaults」") != null);
    try testing.expectEqualStrings("// components.Button.defaults 与 components.Card.defaults\n", try f.read("src/x.ts"));
    try testing.expectEqualStrings("defaults.Md\n", try f.read("src/a/w.md"));
    out = try call(&f.ctx, .{ .edits = &.{.{ .path = "src/{x.ts,a/y.ts}", .old = "components", .new = "comps" }} });
    try testing.expect(std.mem.find(u8, out, "改了 2 个文件") != null);
    // 顶层的 regex 当 edits 的默认值
    out = try call(&f.ctx, .{ .regex = true, .path = "src/a/y.ts", .edits = &.{.{ .old = "\\.defaults\\n", .new = "\n" }} });
    try testing.expect(std.mem.find(u8, out, "改了 1 个文件") != null);
    try testing.expectEqualStrings("// comps.Input\n", try f.read("src/a/y.ts"));
    out = try call(&f.ctx, .{ .edits = &.{.{ .path = "src/**/*.ts", .old = "nothing", .new = "x", .regex = true }} });
    try testing.expect(std.mem.find(u8, out, "没有文件匹配") != null);
    out = try call(&f.ctx, .{ .edits = &.{.{ .path = "src/**/*.ts", .old = "(", .new = "x", .regex = true }} });
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, out, "正则写得不对"));
}
