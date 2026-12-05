//! search：一次调用查多个模式，按模式分组报告（总数、文件数、命中的行和上下文），同 Rust 版 mat 的 files/search.rs。
//! 文件内容缓存在进程里（FileCache 服务，按大小和修改时间判断变没变），重复搜同一个仓库时不再读盘；遍历遵守 .gitignore（walk.zig）。
//!
//! 和 Rust 版的不同（自己定的，先求对、再求快）：单线程；正则逐行跑（自己写的 Pike VM，有字面量前缀时跳过不可能的位置）；
//! 字面量先在整篇里查一遍、没有就跳过逐行。大仓库慢了再按 Rust 版的做法加多线程和整篇预筛（docs/design/agent.md 记着）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const text_mod = @import("text.zig");
const walk = @import("walk.zig");
const regex = @import("regex.zig");

pub const Args = struct {
    queries: []const []const u8,
    regex: bool = false,
    ignore_case: bool = false,
    multiline: bool = false,
    path: ?[]const u8 = null,
    include: []const []const u8 = &.{},
    exclude: []const []const u8 = &.{},
    context: u32 = 0,
    limit: ?u32 = null,
    files_only: bool = false,
    width: ?u32 = null,

    pub const docs = .{
        .queries = "Patterns to search for, one result group per pattern (1–20). Literal text unless regex=true.",
        .regex = "Treat queries as regular expressions (Rust regex syntax).",
        .ignore_case = "Case-insensitive matching.",
        .multiline = "Let a regex match across lines (implies regex): `.` and `[^>]` also match newlines, so a pattern like `<Slider\\b[^>]*\\ssx=` finds attributes of a JSX tag written over several lines. Each match is shown from its first to its last line (up to 12 lines).",
        .path = "Directory or file to search, relative to the project root or absolute. Default: the project root.",
        .include = "Only files matching any of these globs (relative to `path`), e.g. [\"**/*.tsx\", \"src/**/*.rs\"]. A pattern without / (\"Select.tsx\", \"*.tsx\") matches at any depth.",
        .exclude = "Skip files matching any of these globs, e.g. [\"**/.test/**\", \"**/*.d.ts\"]. A bare name (no / or *) skips files of that name and directories of that name at any depth.",
        .context = "Lines of context before and after each match (0–40).",
        .limit = "Max matching lines shown per query (default 40). The totals are always counted in full.",
        .files_only = "Only list files with match counts, no lines.",
        .width = "Max characters shown per line (default 240, up to 4000). Long lines show the part around the match.",
    };
    pub const aliases = .{.{ "paths", "path" }};
};

pub const definition = tool.define(.{
    .name = "search",
    .title = "搜代码",
    .description = "Search the workspace for one or many patterns in one call (literal or regex, optional multi-line), obeying .gitignore. Results are grouped per pattern with totals, file counts, matching lines and optional context. File contents stay cached between calls.",
    .read_only = true,
}, Args, call);

// ───────────── 文件缓存 ─────────────

/// 进程里的文件缓存（跨调用复用，线程安全）：路径 → 大小、修改时间、文字（二进制或不是 UTF-8 时是 null）
pub const FileCache = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    files: std.StringHashMapUnmanaged(Cached) = .empty,

    const Cached = struct { len: u64, mtime: i96, text: ?[]const u8 };

    pub fn init(gpa: Allocator, io: std.Io) FileCache {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(c: *FileCache) void {
        var it = c.files.iterator();
        while (it.next()) |e| {
            c.gpa.free(e.key_ptr.*);
            if (e.value_ptr.text) |t| c.gpa.free(t);
        }
        c.files.deinit(c.gpa);
    }

    pub fn count(c: *FileCache) usize {
        c.lock.lockUncancelable(c.io);
        defer c.lock.unlock(c.io);
        return c.files.count();
    }

    /// 文件的文字（拷到 a 里；缓存里的可能被别的调用换掉）
    pub fn get(c: *FileCache, a: Allocator, path: []const u8) ?[]const u8 {
        // IDE 里开着、没保存的文件：搜编辑器里的内容（不进缓存）
        if (text_mod.overlay) |o| if (o.read(o.ctx, path)) |bytes| {
            const stripped = if (std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF")) bytes[3..] else bytes;
            if (text_mod.looksBinary(stripped) or !std.unicode.utf8ValidateSlice(stripped)) return null;
            return a.dupe(u8, stripped) catch null;
        };
        const st = std.Io.Dir.cwd().statFile(c.io, path, .{}) catch return null;
        {
            c.lock.lockUncancelable(c.io);
            defer c.lock.unlock(c.io);
            if (c.files.get(path)) |hit| if (hit.len == st.size and hit.mtime == st.mtime.nanoseconds) {
                return if (hit.text) |t| a.dupe(u8, t) catch null else null;
            };
        }
        if (st.size > max_search_file) return null;
        const bytes = std.Io.Dir.cwd().readFileAlloc(c.io, path, c.gpa, .limited(max_search_file)) catch return null;
        var body: ?[]const u8 = bytes;
        const stripped = if (std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF")) bytes[3..] else bytes;
        if (text_mod.looksBinary(stripped) or !std.unicode.utf8ValidateSlice(stripped)) body = null;
        const result: ?[]const u8 = if (body != null) a.dupe(u8, stripped) catch null else null;
        // 大文件（日志）照样搜，但不留在缓存里
        if (st.size > text_mod.max_file) {
            c.gpa.free(bytes);
            return result;
        }
        const keep: ?[]const u8 = if (body != null) c.gpa.dupe(u8, stripped) catch null else null;
        c.gpa.free(bytes);
        c.lock.lockUncancelable(c.io);
        defer c.lock.unlock(c.io);
        const gop = c.files.getOrPut(c.gpa, path) catch {
            if (keep) |k| c.gpa.free(k);
            return result;
        };
        if (gop.found_existing) {
            if (gop.value_ptr.text) |t| c.gpa.free(t);
        } else gop.key_ptr.* = c.gpa.dupe(u8, path) catch {
            _ = c.files.remove(path);
            if (keep) |k| c.gpa.free(k);
            return result;
        };
        gop.value_ptr.* = .{ .len = st.size, .mtime = st.mtime.nanoseconds, .text = keep };
        return result;
    }
};

/// 搜索能读的最大文件；超过缓存上限（16 MB）的照样搜，只是不缓存
const max_search_file: usize = 512 * 1024 * 1024;
/// 一行默认最多显示这么多字符
const line_width: usize = 240;

// ───────────── 匹配 ─────────────

const Matcher = struct {
    query: []const u8,
    ignore_case: bool,
    re: ?regex.Regex = null,
    vm: ?regex.Vm = null,

    fn init(a: Allocator, query: []const u8, is_regex: bool, ignore_case: bool, multiline: bool, why: *[]const u8) !Matcher {
        var m: Matcher = .{ .query = query, .ignore_case = ignore_case };
        if (!is_regex and !multiline) return m;
        var diag: regex.Diagnostic = .{};
        m.re = regex.Regex.compile(a, query, .{ .case_insensitive = ignore_case, .multi_line = multiline, .dot_all = multiline, .crlf = multiline }, &diag) catch |e| {
            why.* = if (e == error.Syntax) diag.message else "内存不够";
            return error.BadPattern;
        };
        m.vm = try regex.Vm.init(a, &m.re.?);
        return m;
    }

    /// 一行（或整篇）里第一处命中的字节范围
    fn find(m: *Matcher, hay: []const u8, from: usize) ?regex.Span {
        if (m.re) |*re| return re.find(&m.vm.?, hay, from);
        if (m.query.len == 0) return .{ .start = from, .end = from };
        const i = if (m.ignore_case) std.ascii.findIgnoreCasePos(hay, from, m.query) else std.mem.findPos(u8, hay, from, m.query);
        return if (i) |s| .{ .start = s, .end = s + m.query.len } else null;
    }

    /// 整篇里可能有命中吗（字面量先查一遍；正则交给逐行）
    fn maybeIn(m: *const Matcher, text: []const u8) bool {
        if (m.re != null) return true;
        if (std.mem.findScalar(u8, m.query, '\n') != null) return false;
        return if (m.ignore_case) std.ascii.findIgnoreCase(text, m.query) != null else std.mem.find(u8, text, m.query) != null;
    }
};

const Hit = struct {
    file: usize,
    line: usize,
    /// 匹配的最后一行（跨行匹配时大于 line）
    last: usize,
};

/// 按行切（结尾的换行不算新的一行，和 Rust 的 str::lines() 一样去掉行尾的 \r）
fn splitLines(a: Allocator, text: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try out.append(a, std.mem.trimEnd(u8, l, "\r"));
    if (text.len == 0 or text[text.len - 1] == '\n') _ = out.pop();
    return out.items;
}

/// 超长的行（JSONL、压缩过的 JS）：只显示命中附近的一段，前后标 …
fn clip(a: Allocator, line: []const u8, focus: ?regex.Span, width: usize) []const u8 {
    const total = std.unicode.utf8CountCodepoints(line) catch line.len;
    if (total <= width) return line;
    const start_char = if (focus) |f| (std.unicode.utf8CountCodepoints(line[0..f.start]) catch f.start) else 0;
    const from = @min(start_char -| @min(width / 3, 120), total - width);
    var it: std.unicode.Utf8Iterator = .{ .bytes = line, .i = 0 };
    var n: usize = 0;
    while (n < from) : (n += 1) _ = it.nextCodepoint();
    const b0 = it.i;
    n = 0;
    while (n < width) : (n += 1) _ = it.nextCodepoint() orelse break;
    return a.print("{s}{s}{s}", .{ if (from > 0) "…" else "", line[b0..it.i], if (from + width < total) "…" else "" }) catch line;
}

/// 本来就不是文字的文件（按扩展名）：读不了是应该的，不用提
fn knownBinary(path: []const u8) bool {
    const exts = [_][]const u8{ "png", "jpg", "jpeg", "gif", "webp", "avif", "ico", "bmp", "tif", "tiff", "mp4", "webm", "mov", "mp3", "wav", "ogg", "flac", "woff", "woff2", "ttf", "otf", "eot", "zip", "gz", "tgz", "7z", "rar", "xz", "zst", "tar", "exe", "dll", "pdb", "lib", "so", "dylib", "rlib", "o", "obj", "wasm", "pdf", "psd", "sqlite", "db", "bin", "node", "vsix", "jar", "class", "pyc", "spv", "ktx2" };
    const ext = std.Io.Dir.path.extension(path);
    if (ext.len < 2) return false;
    for (exts) |e| if (std.ascii.eqlIgnoreCase(ext[1..], e)) return true;
    return false;
}

/// 字面查询里有正则才有的写法：搜不到时提醒开 regex
fn looksLikeRegex(q: []const u8) bool {
    var i: usize = 0;
    while (i + 1 < q.len) : (i += 1) if (q[i] == '\\' and std.mem.findScalar(u8, "()[]{}.|*+?^$wdsbWDSB", q[i + 1]) != null) return true;
    return std.mem.findScalar(u8, q, '|') != null or std.mem.find(u8, q, ".*") != null or std.mem.find(u8, q, ".+") != null or (q.len > 0 and (q[0] == '^' or q[q.len - 1] == '$'));
}

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    if (args.queries.len == 0 or args.queries.len > 20) return ctx.fail("queries 要 1–20 个", .{});
    const a = ctx.arena;
    const base = if (args.path) |p| try ctx.ws.resolve(a, p) else ctx.ws.root;
    const st = std.Io.Dir.cwd().statFile(ctx.io, base, .{}) catch return ctx.fail("没有这个路径：{s}", .{ctx.ws.show(a, base)});
    var matchers = try a.alloc(Matcher, args.queries.len);
    for (args.queries, matchers) |q, *m| {
        var why: []const u8 = "";
        m.* = Matcher.init(a, q, args.regex, args.ignore_case, args.multiline, &why) catch
            return ctx.fail("{s}：{s}", .{ q, why });
    }
    const context: usize = @min(args.context, 40);
    const limit: usize = @max(args.limit orelse 40, 1);
    const width: usize = std.math.clamp(args.width orelse line_width, 40, 4000);
    // 要看的文件
    var files: []const walk.Entry = undefined;
    if (st.kind == .directory) {
        files = (try walk.collect(a, ctx.io, base, .{ .include = args.include, .exclude = args.exclude })).files;
    } else {
        const one = try a.alloc(walk.Entry, 1);
        one[0] = .{ .path = base, .rel = std.Io.Dir.path.basename(base) };
        files = one;
    }
    const cache = ctx.service(FileCache);
    const texts = try a.alloc(?[]const u8, files.len);
    for (files, texts) |f, *t| t.* = cache.get(a, f.path);

    const hits = try a.alloc(std.ArrayList(Hit), matchers.len);
    const file_counts = try a.alloc(std.ArrayList([2]usize), matchers.len);
    for (hits, file_counts) |*h, *fc| {
        h.* = .empty;
        fc.* = .empty;
    }
    for (texts, 0..) |maybe, fi| {
        const text = maybe orelse continue;
        for (matchers, 0..) |*m, q| {
            if (!m.maybeIn(text)) continue;
            const before = hits[q].items.len;
            if (args.multiline) {
                // 整篇上找，字节位置换成行号；同一行开始的几处算一处
                var line: usize = 0;
                var counted: usize = 0;
                var previous: ?usize = null;
                var at: usize = 0;
                while (at <= text.len) {
                    const span = m.find(text, at) orelse break;
                    line += std.mem.countScalar(u8, text[counted..span.start], '\n');
                    counted = span.start;
                    const last = line + std.mem.countScalar(u8, text[span.start..@max(span.start, if (span.end > span.start) span.end - 1 else span.start)], '\n');
                    if (previous != line) try hits[q].append(a, .{ .file = fi, .line = line, .last = last });
                    previous = line;
                    at = if (span.end > span.start) span.end else span.end + 1;
                }
            } else {
                const lines = try splitLines(a, text);
                for (lines, 0..) |l, li| if (m.find(l, 0) != null) try hits[q].append(a, .{ .file = fi, .line = li, .last = li });
            }
            const n = hits[q].items.len - before;
            if (n > 0) try file_counts[q].append(a, .{ fi, n });
        }
    }

    var out: std.ArrayList(u8) = .empty;
    const show = struct {
        fn of(c: *tool.Ctx, b: []const u8, f: walk.Entry) []const u8 {
            // 在项目根目录下的写相对它；搜的是别处的目录时写相对那个目录（开头已经写了是哪）
            const shown = c.ws.show(c.arena, f.path);
            return if (std.Io.Dir.path.isAbsolute(shown) and b.len > 0) f.rel else shown;
        }
    }.of;
    try out.print(a, "在 {s}（{d} 个文件）里搜\n", .{ ctx.ws.show(a, base), files.len });
    var unreadable: std.ArrayList([]const u8) = .empty;
    for (texts, files) |t, f| if (t == null and !knownBinary(f.path)) try unreadable.append(a, show(ctx, base, f));
    if (unreadable.items.len > 0) {
        try out.print(a, "跳过了 {d} 个是二进制或不是 UTF-8 的文件：", .{unreadable.items.len});
        for (unreadable.items[0..@min(5, unreadable.items.len)], 0..) |n, i| try out.print(a, "{s}{s}", .{ if (i > 0) "、" else "", n });
        try out.print(a, "{s}\n", .{if (unreadable.items.len > 5) " ……" else ""});
    }
    for (args.queries, 0..) |query, q| {
        const total = hits[q].items.len;
        try out.print(a, "\n## {s} — {d} 处 / {d} 个文件\n", .{ query, total, file_counts[q].items.len });
        if (total == 0) {
            if (!args.regex and !args.multiline and looksLikeRegex(query)) try out.appendSlice(a, "（按字面搜的；这像正则，要按正则搜加 regex=true）\n");
            continue;
        }
        if (args.files_only) {
            const list = file_counts[q].items;
            std.mem.sort([2]usize, list, {}, struct {
                fn more(_: void, x: [2]usize, y: [2]usize) bool {
                    return x[1] > y[1];
                }
            }.more);
            for (list[0..@min(limit, list.len)]) |item| try out.print(a, "{d: >5}  {s}\n", .{ item[1], show(ctx, base, files[item[0]]) });
            if (list.len > limit) try out.print(a, "……还有 {d} 个文件\n", .{list.len - limit});
            continue;
        }
        var current: ?usize = null;
        var last_line: isize = -10;
        var lines: []const []const u8 = &.{};
        for (hits[q].items[0..@min(limit, total)]) |hit| {
            if (current != hit.file) {
                try out.print(a, "{s}\n", .{show(ctx, base, files[hit.file])});
                current = hit.file;
                last_line = -10;
                lines = try splitLines(a, texts[hit.file] orelse "");
            }
            const start = hit.line -| context;
            const last = @min(hit.last, hit.line + 11);
            const end = @min(last + context, lines.len -| 1);
            if (context > 0 and @as(isize, @intCast(start)) > last_line + 1 and last_line >= 0) try out.appendSlice(a, "  ┄\n");
            var i: usize = @max(start, @as(usize, @intCast(@max(last_line + 1, 0))));
            while (i <= end) : (i += 1) {
                const mark: u8 = if (i >= hit.line and i <= last) ':' else '-';
                const line = if (i < lines.len) lines[i] else "";
                const focus = if (i == hit.line and !args.multiline) matchers[q].find(line, 0) else null;
                try out.print(a, "{d: >6}{c} {s}\n", .{ i + 1, mark, std.mem.trimEnd(u8, clip(a, line, focus, width), " \t") });
            }
            last_line = @intCast(end);
        }
        if (total > limit) try out.print(a, "……还有 {d} 处没显示（加大 limit、收窄 path/include，或 files_only 看分布）\n", .{total - limit});
    }
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "search：多个模式分组、字面量 / 正则 / 不分大小写、上下文、files_only、跨行、像正则的提醒、遵守 .gitignore" {
    const io = testing.io;
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const tmp = &f.tmp;
    try tmp.dir.createDirPath(io, "src");
    try tmp.dir.writeFile(io, .{ .sub_path = "src/a.zig", .data = "const a = 1;\nfn foo(x: u8) void {\n    _ = x;\n}\n// TODO 写完\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "src/b.zig", .data = "fn bar() void {}\r\n// todo\r\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "gen.zig", .data = "fn generated() void {}\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".gitignore", .data = "gen.zig\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "img.png", .data = "\x89PNG\x00\x00" });
    const ctx = &f.ctx;
    var out = try call(ctx, .{ .queries = &.{ "fn \\w+\\(", "TODO" }, .regex = true });
    try testing.expect(std.mem.find(u8, out, "## fn \\w+\\( — 2 处 / 2 个文件") != null);
    try testing.expect(std.mem.find(u8, out, "     2: fn foo(x: u8) void {") != null);
    try testing.expect(std.mem.find(u8, out, "generated") == null);
    // 不分大小写：TODO 和 todo
    out = try call(ctx, .{ .queries = &.{"todo"}, .ignore_case = true, .files_only = true });
    try testing.expect(std.mem.find(u8, out, "— 2 处 / 2 个文件") != null);
    // 上下文
    out = try call(ctx, .{ .queries = &.{"_ = x"}, .context = 1 });
    try testing.expect(std.mem.find(u8, out, "     2- fn foo(x: u8) void {\n     3:     _ = x;\n     4- }") != null);
    // 跨行：fn foo 到 } 显示两行以上
    out = try call(ctx, .{ .queries = &.{"fn foo[^}]*\\}"}, .multiline = true });
    try testing.expect(std.mem.find(u8, out, "— 1 处 / 1 个文件") != null);
    try testing.expect(std.mem.find(u8, out, "     4: }") != null);
    // 字面搜到 0 处且像正则：提醒
    out = try call(ctx, .{ .queries = &.{"foo\\("} });
    try testing.expect(std.mem.find(u8, out, "这像正则") != null);
    // 第二次搜走缓存
    try testing.expect(ctx.service(FileCache).count() >= 2);
}
