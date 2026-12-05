//! 顶层声明（函数、常量、类、接口、类型……）上的重构（同 Rust 版 mat 的 refactor/declarations.rs）：
//! 安全删除（safe_delete）、找没人用的（unused）。都拿语言服务器的 documentSymbol（声明在哪）和 references / 试改名（谁在用），
//! 声明按整行算、带上面紧挨着的注释、装饰器、属性。
//! Zig 的 unused 按文本数（ZigWords）：ZLS 的 references 跟不到编译期反射（`@field(x, "name")`）和构建脚本里按模块名的 import，又慢。
//! 挪声明（move_symbol，TS 专用）在 move_symbol.zig。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const tool = @import("../tool.zig");
const walk = @import("../files/walk.zig");
const text_mod = @import("../files/text.zig");
const lsp = @import("lsp.zig");
const edit = @import("edit.zig");
const toolchain = @import("devtools").toolchain;
const get = lsp.get;
const str = lsp.str;
const Server = lsp.Server;

const slow_ms: u64 = 120_000;

/// 注释、装饰器、属性这类挂在声明上面的行
fn attached(line: []const u8) bool {
    const t = std.mem.trim(u8, line, " \t\r\n");
    return std.mem.startsWith(u8, t, "//") or std.mem.startsWith(u8, t, "/*") or std.mem.startsWith(u8, t, "*") or std.mem.startsWith(u8, t, "@") or std.mem.startsWith(u8, t, "#[");
}

pub const Span = struct { name: []const u8, start: usize, end: usize, exported: bool };

/// 一个文件的顶层声明（documentSymbol）和文本（换成 LF）
pub const Decls = struct {
    path: []const u8,
    text: []const u8,
    crlf: bool,
    uri: []const u8,
    symbols: []const Value,

    pub fn load(ctx: *tool.Ctx, server: *Server, path: []const u8) !Decls {
        const a = ctx.arena;
        var why: []const u8 = "";
        const file = text_mod.read(a, ctx.io, path, &why) catch return ctx.fail("读不了 {s}：{s}", .{ ctx.ws.show(a, path), why });
        const doc = server.open(a, path) catch return ctx.fail("读不了 {s}", .{ctx.ws.show(a, path)});
        defer server.close(doc);
        var rwhy: []const u8 = "";
        const symbols = server.requestWhy(a, "textDocument/documentSymbol", .{ .textDocument = .{ .uri = doc.uri } }, slow_ms, &rwhy) catch return ctx.fail("{s}", .{rwhy});
        return .{ .path = path, .crlf = file.eol == .crlf, .text = try std.mem.replaceOwned(u8, a, file.text, "\r\n", "\n"), .uri = doc.uri, .symbols = lsp.items(symbols) };
    }

    pub fn pos(d: Decls, v: Value) usize {
        return edit.offset(d.text, lsp.int(get(v, "line")), lsp.int(get(v, "character")));
    }

    pub fn find(d: Decls, ctx: *tool.Ctx, name: []const u8) !Value {
        for (d.symbols) |s| if (std.mem.eql(u8, str(get(s, "name")) orelse "", name)) return s;
        var names: std.ArrayList([]const u8) = .empty;
        for (d.symbols) |s| try names.append(ctx.arena, str(get(s, "name")) orelse "?");
        return ctx.fail("{s} 的顶层没有 `{s}`；有：{s}", .{ ctx.ws.show(ctx.arena, d.path), name, try std.mem.join(ctx.arena, "、", names.items) });
    }

    /// 声明的整行区间，往上带上紧挨着的注释、装饰器、属性
    pub fn span(d: Decls, sym: Value) ?Span {
        const t = d.text;
        var start = lineStart(t, d.pos(get(get(sym, "range"), "start")));
        const end = lineEnd(t, d.pos(get(get(sym, "range"), "end")));
        while (start > 0) {
            const prev = lineStart(t, start - 1);
            if (!attached(t[prev..start])) break;
            start = prev;
        }
        var it = std.mem.splitScalar(u8, t[start..end], '\n');
        const head = while (it.next()) |l| {
            if (!attached(l)) break std.mem.trimStart(u8, l, " \t");
        } else "";
        if (std.mem.startsWith(u8, head, "export default")) return null;
        const exported = std.mem.startsWith(u8, head, "export ") or std.mem.startsWith(u8, head, "pub ");
        return .{ .name = str(get(sym, "name")) orelse "", .start = start, .end = end, .exported = exported };
    }

    /// 谁在用（不含声明本身）
    pub fn references(d: Decls, ctx: *tool.Ctx, server: *Server, sym: Value) ![]const Value {
        const doc = server.open(ctx.arena, d.path) catch return &.{};
        defer server.close(doc);
        var why: []const u8 = "";
        const refs = server.requestWhy(ctx.arena, "textDocument/references", .{ .textDocument = .{ .uri = d.uri }, .position = get(get(sym, "selectionRange"), "start"), .context = .{ .includeDeclaration = false } }, slow_ms, &why) catch return error.RequestFailed;
        return lsp.items(refs);
    }

    /// 所有用到它的地方，连导入、再导出的名字一起（TS 的 references 不算 import 里的名字）：问一次改名会改哪些地方，不写。
    /// 结果是 {uri, range}，含声明本身（用 inside 排掉）
    pub fn usages(d: Decls, ctx: *tool.Ctx, server: *Server, sym: Value) ![]const Use {
        const a = ctx.arena;
        const doc = server.open(a, d.path) catch return &.{};
        defer server.close(doc);
        var why: []const u8 = "";
        const e = server.requestWhy(a, "textDocument/rename", .{ .textDocument = .{ .uri = d.uri }, .position = get(get(sym, "selectionRange"), "start"), .newName = "__mat_usage_probe__" }, slow_ms, &why) catch return error.RequestFailed;
        var out: std.ArrayList(Use) = .empty;
        if (get(e, "changes") == .object) {
            var it = get(e, "changes").object.iterator();
            while (it.next()) |kv| for (lsp.items(kv.value_ptr.*)) |x| try out.append(a, .{ .uri = kv.key_ptr.*, .range = get(x, "range") });
        }
        for (lsp.items(get(e, "documentChanges"))) |ch| for (lsp.items(get(ch, "edits"))) |x| try out.append(a, .{ .uri = str(get(get(ch, "textDocument"), "uri")) orelse "", .range = get(x, "range") });
        return out.items;
    }

    /// 引用在不在这个文件的 [start, end) 里
    pub fn inside(d: Decls, a: Allocator, uri: []const u8, range: Value, start: usize, end: usize) bool {
        const f = lsp.fromUri(a, uri) catch return false;
        if (!edit.samePath(f, d.path)) return false;
        const at = d.pos(get(range, "start"));
        return at >= start and at < end;
    }
};

pub const Use = struct { uri: []const u8, range: Value };

fn lineStart(t: []const u8, at: usize) usize {
    return if (std.mem.findScalarLast(u8, t[0..@min(at, t.len)], '\n')) |i| i + 1 else 0;
}

fn lineEnd(t: []const u8, at: usize) usize {
    return if (std.mem.findScalarPos(u8, t, @min(at, t.len), '\n')) |i| i + 1 else t.len;
}

/// 引用所在的文件、行号（从 1 起）、那一行
fn referenceLine(ctx: *tool.Ctx, uri: []const u8, range: Value) ?struct { file: []const u8, line: u32, text: []const u8 } {
    const a = ctx.arena;
    const file = lsp.fromUri(a, uri) catch return null;
    const line = lsp.int(get(get(range, "start"), "line"));
    var why: []const u8 = "";
    const t = text_mod.read(a, ctx.io, file, &why) catch return .{ .file = file, .line = line + 1, .text = "" };
    var it = std.mem.splitScalar(u8, t.text, '\n');
    var n: u32 = 0;
    while (it.next()) |l| : (n += 1) if (n == line) return .{ .file = file, .line = line + 1, .text = std.mem.trim(u8, l, " \t\r") };
    return .{ .file = file, .line = line + 1, .text = "" };
}

pub fn collapseBlankLines(a: Allocator, t: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var newlines: usize = 0;
    for (t) |c| {
        if (c == '\n') {
            newlines += 1;
            if (newlines > 2) continue;
        } else newlines = 0;
        try out.append(a, c);
    }
    // 删掉的是开头的声明时，文件也不以空行开头
    const s = std.mem.trim(u8, out.items, "\n");
    return std.mem.concat(a, u8, &.{ s, "\n" });
}

/// 改完让语言服务器看一遍：有错误的列出来
pub fn checkFiles(ctx: *tool.Ctx, server: *Server, files: []const []const u8) ![]const u8 {
    const a = ctx.arena;
    server.syncDisk();
    var out: std.ArrayList(u8) = .empty;
    var total: usize = 0;
    for (files) |file| {
        const doc = server.open(a, file) catch continue;
        defer server.close(doc);
        const diags: []const Value = if (get(server.caps, "diagnosticProvider") == .object)
            lsp.items(get(server.request(a, "textDocument/diagnostic", .{ .textDocument = .{ .uri = doc.uri } }, slow_ms) catch .null, "items"))
        else
            server.diagnosticsOf(a, doc.uri, 5000);
        var shown: usize = 0;
        for (diags) |d| {
            const sev = lsp.int(get(d, "severity"));
            if (sev != 0 and sev != 1) continue;
            total += 1;
            if (shown >= 5) continue;
            shown += 1;
            const msg = str(get(d, "message")) orelse "";
            try out.print(a, "  {s}:{d}：{s}\n", .{ ctx.ws.show(a, file), lsp.int(get(get(get(d, "range"), "start"), "line")) + 1, msg[0 .. std.mem.findScalar(u8, msg, '\n') orelse msg.len] });
        }
    }
    if (total == 0) return "语言服务器看过改到的文件：没有错误\n";
    return a.print("改完还有 {d} 个错误（快速修复用 actions）：\n{s}", .{ total, out.items });
}

/// 安全删除：这几个声明没别人用（它们之间互相用不算）才删，连同上面的注释；有人用就列出来，一个都不删
pub fn safeDelete(ctx: *tool.Ctx, server: *Server, file: []const u8, names: []const []const u8, dry_run: bool, finish: anytype) ![]const u8 {
    const a = ctx.arena;
    if (names.len == 0) return ctx.fail("要给 symbols（要删的顶层声明的名字）", .{});
    const decls = try Decls.load(ctx, server, file);
    var spans: std.ArrayList(Span) = .empty;
    var used: std.ArrayList(u8) = .empty;
    var uses_per: std.ArrayList([]const Use) = .empty;
    for (names) |name| {
        const sym = try decls.find(ctx, name);
        try spans.append(a, decls.span(sym) orelse return ctx.fail("`{s}` 是默认导出，先改成具名导出", .{name}));
        // 连只导入没用的也算：删了会让那里的 import 报错
        try uses_per.append(a, decls.usages(ctx, server, sym) catch &.{});
    }
    for (names, uses_per.items) |name, list| {
        var outside: std.ArrayList(Use) = .empty;
        for (list) |u| {
            const in_any = for (spans.items) |s| {
                if (decls.inside(a, u.uri, u.range, s.start, s.end)) break true;
            } else false;
            if (!in_any) try outside.append(a, u);
        }
        if (outside.items.len == 0) continue;
        try used.print(a, "`{s}` 有 {d} 处在用：\n", .{ name, outside.items.len });
        for (outside.items[0..@min(10, outside.items.len)]) |u| if (referenceLine(ctx, u.uri, u.range)) |r| try used.print(a, "  {s}:{d}│ {s}\n", .{ ctx.ws.show(a, r.file), r.line, r.text });
    }
    if (used.items.len > 0) return a.print("没删：还有人用（先改掉这些地方，或者一起删）\n{s}", .{used.items});
    std.mem.sort(Span, spans.items, {}, struct {
        fn lt(_: void, x: Span, y: Span) bool {
            return x.start < y.start;
        }
    }.lt);
    var rest: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    for (spans.items) |s| {
        if (s.start > at) try rest.appendSlice(a, decls.text[at..s.start]);
        at = @max(at, s.end);
    }
    try rest.appendSlice(a, decls.text[at..]);
    var new = try collapseBlankLines(a, rest.items);
    if (decls.crlf) new = try text_mod.convertEol(a, new, .crlf);
    var plan: edit.Plan = .init(a, ctx.io);
    plan.setText(file, new) catch |e| return if (e == error.PlanFailed) ctx.fail("{s}", .{plan.why}) else e;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, try finish(ctx, try a.print("删掉 {s}（没人用）", .{try std.mem.join(a, "、", names)}), &plan, &.{server}, dry_run));
    if (!dry_run) {
        try out.appendSlice(a, try checkFiles(ctx, server, &.{file}));
        try out.appendSlice(a, "只有删掉的代码用的导入现在没用了：可以接着 source（source.organizeImports）整理\n");
    }
    return out.items;
}

/// 这一行是不是再导出列表里的一项（`export { A, type B } from`、多行列表里的 `  A,`）
fn reExportLine(line: []const u8) bool {
    const t = std.mem.trim(u8, line, " \t\r");
    if (std.mem.startsWith(u8, t, "export {") or std.mem.startsWith(u8, t, "export type {") or std.mem.startsWith(u8, t, "export *")) return true;
    // ^(type\s+)?[\w$]+(\s+as\s+[\w$]+)?,?$
    var rest = std.mem.trimEnd(u8, t, ",");
    if (std.mem.startsWith(u8, rest, "type ")) rest = std.mem.trimStart(u8, rest[5..], " ");
    var words = std.mem.tokenizeScalar(u8, rest, ' ');
    const first = words.next() orelse return false;
    if (!isIdent(first)) return false;
    const second = words.next() orelse return true;
    if (!std.mem.eql(u8, second, "as")) return false;
    const third = words.next() orelse return false;
    return isIdent(third) and words.next() == null;
}

fn isIdent(w: []const u8) bool {
    if (w.len == 0) return false;
    for (w) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '$')) return false;
    return true;
}

/// Zig 的测试块（`test "说明" { ... }`、`test { ... }`）：ZLS 把它列成顶层符号，但本来就没人引用
fn isTestDecl(line: []const u8) bool {
    const t = std.mem.trimStart(u8, line, " \t");
    return std.mem.startsWith(u8, t, "test \"") or std.mem.startsWith(u8, t, "test {") or std.mem.startsWith(u8, t, "test\"");
}

/// 文件开头几行说了是生成的（如 vk.zig 的“由 tools/gen/vk 生成”、`@generated`、“DO NOT EDIT”）
pub fn isGenerated(a: Allocator, t: []const u8) bool {
    var it = std.mem.splitScalar(u8, t, '\n');
    var n: usize = 0;
    while (it.next()) |l| : (n += 1) {
        if (n >= 5) break;
        const lower = std.ascii.allocLowerString(a, l) catch return false;
        if (std.mem.find(u8, lower, "@generated") != null or std.mem.find(u8, lower, "do not edit") != null or std.mem.find(u8, lower, "auto-generated") != null or std.mem.find(u8, lower, "autogenerated") != null) return true;
        if (std.mem.find(u8, l, "生成") != null and (std.mem.find(u8, l, "不要手改") != null or std.mem.find(u8, l, "别手改") != null or std.mem.find(u8, l, "由 ") != null or std.mem.find(u8, l, "自动生成") != null)) return true;
    }
    return false;
}

const Counts = std.StringHashMapUnmanaged(usize);

/// 一段 Zig 代码里各个词的次数：按行扫，`//` 以后是注释（字符串里的不算、多行字符串的行整行是内容）
fn zigWordCounts(a: Allocator, src: []const u8) !Counts {
    var out: Counts = .empty;
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |b| {
        var end = b.len;
        var in_str = false;
        var i: usize = 0;
        while (i < b.len) : (i += 1) {
            const c = b[i];
            if (c == '\\' and in_str) {
                i += 1;
            } else if (c == '"') {
                in_str = !in_str;
            } else if (c == '\\' and !in_str and i + 1 < b.len and b[i + 1] == '\\') {
                break;
            } else if (c == '/' and !in_str and i + 1 < b.len and b[i + 1] == '/') {
                end = i;
                break;
            }
        }
        const code = b[0..end];
        i = 0;
        while (i < code.len) {
            if (std.ascii.isAlphabetic(code[i]) or code[i] == '_') {
                const s = i;
                while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_')) i += 1;
                const gop = try out.getOrPut(a, code[s..i]);
                gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
            } else if (std.ascii.isDigit(code[i])) {
                while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_')) i += 1;
            } else i += 1;
        }
    }
    return out;
}

/// Zig 工程里每个文件各个词出现的次数
const ZigWords = struct {
    per_file: std.StringHashMapUnmanaged(Counts) = .empty,
    total: Counts = .empty,

    fn build(a: Allocator, io: std.Io, root: []const u8) !ZigWords {
        var w: ZigWords = .{};
        const found = try walk.collect(a, io, root, .{ .include = &.{"**/*.zig"} });
        for (found.files) |f| {
            var why: []const u8 = "";
            const t = text_mod.read(a, io, f.path, &why) catch continue;
            const counts = try zigWordCounts(a, t.text);
            var it = counts.iterator();
            while (it.next()) |kv| {
                const gop = try w.total.getOrPut(a, kv.key_ptr.*);
                gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + kv.value_ptr.* else kv.value_ptr.*;
            }
            try w.per_file.put(a, try std.ascii.allocLowerString(a, f.path), counts);
        }
        return w;
    }

    fn inFile(w: *const ZigWords, a: Allocator, file: []const u8, name: []const u8) usize {
        const key = std.ascii.allocLowerString(a, file) catch return 0;
        const counts = w.per_file.get(key) orelse return 0;
        return counts.get(name) orelse 0;
    }
};

const Found = struct { file: []const u8, name: []const u8, line: u32, export_lists: ?[]const u8 = null };

/// 找没人用的顶层声明：每个文件的每个顶层声明问一遍 references（它自己里面的递归不算）。
/// Zig 按文本数：私有的只看本文件，`pub` 的看整个工程，除了它自己的定义以外没出现过才算没人用。测试块、生成的文件不列
pub fn unused(ctx: *tool.Ctx, files: []const []const u8) ![]const u8 {
    const a = ctx.arena;
    if (files.len == 0) return ctx.fail("给的路径里没有 TS/JS、Rust 或 Zig 文件", .{});
    const t0 = std.Io.Clock.awake.now(ctx.io);
    const budget_ms: u64 = 100_000;
    var ready: std.ArrayList(*Server) = .empty;
    var found: std.ArrayList(Found) = .empty;
    var zig_words: std.StringHashMapUnmanaged(ZigWords) = .empty;
    var checked: usize = 0;
    var skipped: usize = 0;
    for (files) |file| {
        if (@divTrunc(t0.untilNow(ctx.io, .awake).nanoseconds, std.time.ns_per_ms) > budget_ms) {
            skipped += 1;
            continue;
        }
        const lang = lsp.Lang.of(file) orelse continue;
        var why: []const u8 = "";
        const server = ctx.service(lsp.Servers).get(a, lang, file, &why) orelse return ctx.fail("{s}", .{why});
        if (std.mem.findScalar(*Server, ready.items, server) == null) {
            server.syncDisk();
            server.waitReady(slow_ms);
            try ready.append(a, server);
        }
        const decls = Decls.load(ctx, server, file) catch continue;
        // 生成的代码里没人用的声明是正常的，不列
        if (isGenerated(a, decls.text)) continue;
        for (decls.symbols) |sym| {
            const name = str(get(sym, "name")) orelse "";
            // impl 块、模块、main、测试模块不算
            if (name.len == 0 or std.mem.findScalar(u8, name, ' ') != null or std.mem.eql(u8, name, "main") or std.mem.eql(u8, name, "tests") or lsp.int(get(sym, "kind")) == 2) continue;
            // index 里 `export { A } from './a'` 的项也列成顶层符号：那是别名，不是声明
            const line = lsp.int(get(get(get(sym, "selectionRange"), "start"), "line")) + 1;
            const line_text = nthLine(decls.text, line - 1);
            if (reExportLine(line_text) or isTestDecl(line_text)) continue;
            const span = decls.span(sym) orelse continue;
            if (lang == .zig) {
                const root = toolchain.locate.projectRoot(a, ctx.io, file) orelse ctx.ws.root;
                const gop = try zig_words.getOrPut(a, root);
                if (!gop.found_existing) gop.value_ptr.* = try ZigWords.build(a, ctx.io, root);
                const own = (try zigWordCounts(a, decls.text[span.start..span.end])).get(name) orelse 0;
                const seen = if (span.exported) gop.value_ptr.total.get(name) orelse 0 else gop.value_ptr.inFile(a, file, name);
                checked += 1;
                if (seen <= own) try found.append(a, .{ .file = file, .name = name, .line = line });
                continue;
            }
            const refs = decls.references(ctx, server, sym) catch continue;
            checked += 1;
            var outside: std.ArrayList(Use) = .empty;
            for (refs) |r| if (!decls.inside(a, str(get(r, "uri")) orelse "", get(r, "range"), span.start, span.end)) try outside.append(a, .{ .uri = str(get(r, "uri")) orelse "", .range = get(r, "range") });
            if (outside.items.len == 0) {
                // references 不算导入、再导出里的名字：再按试改名看一遍，只在导出表里的就是对外 API
                for (decls.usages(ctx, server, sym) catch &.{}) |u| if (!decls.inside(a, u.uri, u.range, span.start, span.end)) try outside.append(a, u);
            }
            if (outside.items.len == 0) {
                try found.append(a, .{ .file = file, .name = name, .line = line });
                continue;
            }
            // 只在 index 文件的导出表里
            var lists: std.ArrayList([]const u8) = .empty;
            for (outside.items) |u| if (referenceLine(ctx, u.uri, u.range)) |r| {
                const base = std.Io.Dir.path.basename(r.file);
                const stem = base[0 .. base.len - std.Io.Dir.path.extension(base).len];
                if (std.mem.eql(u8, stem, "index") and std.mem.findScalar(u8, r.text, '(') == null) try lists.append(a, try a.print("{s}:{d}", .{ ctx.ws.show(a, r.file), r.line }));
            };
            if (lists.items.len == outside.items.len) try found.append(a, .{ .file = file, .name = name, .line = line, .export_lists = try std.mem.join(a, "、", lists.items) });
        }
    }
    var none: usize = 0;
    var export_only: usize = 0;
    for (found.items) |f| if (f.export_lists == null) {
        none += 1;
    } else {
        export_only += 1;
    };
    var out: std.ArrayList(u8) = .empty;
    const secs = @as(f64, @floatFromInt(t0.untilNow(ctx.io, .awake).nanoseconds)) / std.time.ns_per_s;
    try out.print(a, "查了 {d} 个文件、{d} 个顶层声明（{d:.1} 秒）：{d} 个没人用，{d} 个只在 index 的导出表里（对外 API？）\n", .{ files.len - skipped, checked, secs, none, export_only });
    var last: []const u8 = "";
    for (found.items) |f| {
        if (!std.mem.eql(u8, f.file, last)) try out.print(a, "\n## {s}\n", .{ctx.ws.show(a, f.file)});
        last = f.file;
        if (f.export_lists) |l| try out.print(a, "  {d:>5}  {s}  只在导出表：{s}\n", .{ f.line, f.name, l }) else try out.print(a, "  {d:>5}  {s}  没人用\n", .{ f.line, f.name });
    }
    if (skipped > 0) try out.print(a, "\n超过 {d} 秒，还有 {d} 个文件没查：path 给小一点的目录\n", .{ budget_ms / 1000, skipped });
    try out.appendSlice(a, "确实不要的用 safe_delete 删（会再确认一遍没人用）\n");
    return out.items;
}

fn nthLine(t: []const u8, n: u32) []const u8 {
    var it = std.mem.splitScalar(u8, t, '\n');
    var i: u32 = 0;
    while (it.next()) |l| : (i += 1) if (i == n) return l;
    return "";
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "再导出行、测试块、生成的文件、Zig 的词数（注释不算、字符串里的算）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(reExportLine("export { A, type B } from './a';"));
    try testing.expect(reExportLine("  type Foo as Bar,"));
    try testing.expect(!reExportLine("const x = 1;"));
    try testing.expect(isTestDecl("test \"名字\" {"));
    try testing.expect(isGenerated(a, "//! 由 tools/gen/vk 生成，不要手改\nconst x = 1;\n"));
    try testing.expect(!isGenerated(a, "const x = 1;\n"));
    const c = try zigWordCounts(a, "const foo = bar(\"foo\"); // foo\nconst s = \\\\ foo foo\n");
    // 第一行：名字和字符串里的各一次（注释不算）；第二行是多行字符串，整行算
    try testing.expectEqual(@as(usize, 4), c.get("foo").?);
    try testing.expectEqualStrings("a\n\nb\n", try collapseBlankLines(a, "\n\na\n\n\n\nb\n\n"));
}
