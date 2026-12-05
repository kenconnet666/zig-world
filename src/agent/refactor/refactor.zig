//! refactor：借语言服务器（TS 7 的 `tsc --lsp`、rust-analyzer、zls）改名、挪文件 / 目录（引用跟着改；Zig 的相对 @import
//! 由 zig_imports.zig 自己改）、代码操作（快速修复、提取、内联、整理导入……）、Rust 的结构化替换。同 Rust 版 mat 的 refactor/mod.rs。
//!
//! 服务器只算改动（WorkspaceEdit），写文件在这边做（edit.zig）：先预览也行（dry_run），写的时候保留换行与 BOM，
//! 写完告诉服务器哪些文件变了，下一次操作看到的是新的。
//! safe_delete / unused 在 declarations.zig，TS 专用的 move_symbol 在 move_symbol.zig。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const tool = @import("../tool.zig");
const walk = @import("../files/walk.zig");
const lsp = @import("lsp.zig");
const edit = @import("edit.zig");
const zig_imports = @import("zig_imports.zig");
const declarations = @import("declarations.zig");
const move_symbol = @import("move_symbol.zig");
const toolchain = @import("devtools").toolchain;
const Lang = lsp.Lang;
const Server = lsp.Server;
const get = lsp.get;
const str = lsp.str;
const path = std.Io.Dir.path;

pub const Action = enum { rename, move, actions, source, move_symbol, safe_delete, unused, ssr };

pub const MovePair = struct {
    from: []const u8,
    to: []const u8,
    pub const docs = .{ .from = "File or directory to move", .to = "New path. An existing directory means \"into it\" (like mv)." };
};

pub const Args = struct {
    action: Action,
    path: ?[]const u8 = null,
    line: ?u32 = null,
    symbol: ?[]const u8 = null,
    occurrence: ?u32 = null,
    new_name: ?[]const u8 = null,
    end_line: ?u32 = null,
    kind: ?[]const u8 = null,
    apply: ?[]const u8 = null,
    moves: []const MovePair = &.{},
    files: []const []const u8 = &.{},
    symbols: []const []const u8 = &.{},
    with_file: bool = false,
    query: ?[]const u8 = null,
    to: ?[]const u8 = null,
    dry_run: bool = false,

    pub const docs = .{
        .action = "rename: rename `symbol` on `line` of `path` to `new_name` everywhere. move: move / rename files or directories (`moves`), updating imports, `mod` declarations and paths (Zig: relative @import / @embedFile; paths in build.zig are only reported). actions: list the code actions at `path`:`line` (quick fixes, extract / inline / rewrite, source actions); `apply` one. source: whole-file source action on `files` (`kind` default source.organizeImports; also source.removeUnusedImports, source.sortImports, source.fixAll). ssr (Rust): structural search and replace over the crate, `query` like \"foo($a, $b) ==>> $a.foo($b)\". safe_delete: delete top-level declarations `symbols` of `path` (with their doc comments) only if nothing else uses them; otherwise list the usages. unused: find top-level declarations in `path` (a file or directory) that nothing uses, or that only re-export lists (index files) use. move_symbol (TS/JS): move top-level declarations `symbols` from `path` into the file `to` (created if missing), rewriting imports / re-exports everywhere; moving every declaration of a file merges it into `to`.",
        .path = "rename / actions: the file (relative to the project root or absolute)",
        .line = "rename / actions: 1-based line",
        .symbol = "rename: the identifier on that line to rename. actions: narrows the range to it (e.g. an expression or function name to extract / inline).",
        .occurrence = "Which occurrence of `symbol` on the line (1-based). Default 1.",
        .new_name = "rename: the new name",
        .end_line = "actions: last line of the range (1-based, inclusive). Default: `line`.",
        .kind = "actions: only kinds starting with this, e.g. \"quickfix\", \"refactor.extract\", \"refactor.inline\", \"source.organizeImports\"",
        .apply = "actions: apply the action with this number from the list, or the one whose title contains this text",
        .moves = "move: what to move where",
        .files = "source: the files or directories",
        .symbols = "move_symbol / safe_delete: names of the top-level declarations",
        .with_file = "rename: when the file is named after the symbol (DonutChart.tsx for DonutChart), rename the file too, updating imports. Default false.",
        .query = "ssr: the rule, `search ==>> replace`",
        .to = "move_symbol: the destination file",
        .dry_run = "Only show what would change, write nothing. Default false.",
    };
};

pub const definition = tool.define(.{
    .name = "refactor",
    .title = "重构",
    .description = "Refactor through the language server (TypeScript 7 tsc --lsp, rust-analyzer, zls): rename a symbol everywhere, move / rename files and directories with imports updated, list and apply code actions (quick fixes, extract, inline, organize imports), whole-file source actions, Rust structural search-replace. Edits keep line endings and BOM; dry_run previews.",
    .destructive = true,
}, Args, call);

const slow_ms: u64 = 120_000;

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    return switch (args.action) {
        .rename => rename(ctx, args),
        .move => movePaths(ctx, args),
        .actions => actions(ctx, args),
        .source => source(ctx, args),
        .ssr => ssr(ctx, args),
        .safe_delete => blk: {
            const p = try ctx.ws.resolve(ctx.arena, args.path orelse return ctx.fail("要给 path", .{}));
            break :blk declarations.safeDelete(ctx, try readyServer(ctx, p), p, args.symbols, args.dry_run, finish);
        },
        .unused => declarations.unused(ctx, try codeFiles(ctx, &.{args.path orelse return ctx.fail("要给 path（文件或目录）", .{})})),
        .move_symbol => blk: {
            const src = try ctx.ws.resolve(ctx.arena, args.path orelse return ctx.fail("要给 path（源文件）", .{}));
            const dst = try ctx.ws.resolve(ctx.arena, args.to orelse return ctx.fail("要给 to（目标文件）", .{}));
            break :blk move_symbol.moveSymbol(ctx, try readyServer(ctx, src), src, dst, args.symbols, args.dry_run, finish);
        },
    };
}

/// 这个文件的语言服务器，准备好（磁盘上的变化告诉过它、rust-analyzer 等索引建好）
fn readyServer(ctx: *tool.Ctx, p: []const u8) !*Server {
    const lang = Lang.of(p) orelse return ctx.fail("{s} 不是 TypeScript/JavaScript、Rust 或 Zig 文件", .{ctx.ws.show(ctx.arena, p)});
    var why: []const u8 = "";
    const server = ctx.service(lsp.Servers).get(ctx.arena, lang, p, &why) orelse return ctx.fail("{s}", .{why});
    server.syncDisk();
    server.waitReady(slow_ms);
    return server;
}

fn request(ctx: *tool.Ctx, server: *Server, method: []const u8, params: anytype) !Value {
    var why: []const u8 = "";
    return server.requestWhy(ctx.arena, method, params, slow_ms, &why) catch |e| switch (e) {
        error.OutOfMemory => e,
        else => ctx.fail("{s}", .{why}),
    };
}

fn addEdit(ctx: *tool.Ctx, plan: *edit.Plan, e: Value) !void {
    plan.add(e) catch |err| return if (err == error.PlanFailed) ctx.fail("{s}", .{plan.why}) else err;
}

/// 给别的文件里的测试用（直接调 moveSymbol 这类时要传的 finish）
pub const finishForTests = finish;

/// 预览，不是 dry_run 时写下去并告诉服务器
fn finish(ctx: *tool.Ctx, head: []const u8, plan: *edit.Plan, servers: []const *Server, dry_run: bool) ![]const u8 {
    const a = ctx.arena;
    if (plan.isEmpty()) return a.print("{s}\n没有要改的", .{head});
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "{s}\n", .{head});
    try out.appendSlice(a, plan.preview(ctx.ws, if (dry_run) 30 else 12) catch |e| return if (e == error.PlanFailed) ctx.fail("{s}", .{plan.why}) else e);
    if (dry_run) {
        try out.appendSlice(a, "\n（dry_run：没写）\n");
        return out.items;
    }
    const changes = plan.apply() catch |e| return if (e == error.PlanFailed) ctx.fail("{s}", .{plan.why}) else e;
    for (servers) |s| s.changed(a, changes);
    try out.appendSlice(a, "\n已写入\n");
    return out.items;
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '$' or c >= 0x80;
}

/// 行里第 occurrence 个整词 symbol 的位置（UTF-16 起止列）
fn findSymbol(line_text: []const u8, symbol: []const u8, occurrence: u32) ?[2]u32 {
    if (symbol.len == 0) return null;
    var seen: u32 = 0;
    var from: usize = 0;
    while (std.mem.findPos(u8, line_text, from, symbol)) |i| : (from = i + 1) {
        const end = i + symbol.len;
        const whole_start = !isWord(symbol[0]) or i == 0 or !isWord(line_text[i - 1]);
        const whole_end = !isWord(symbol[symbol.len - 1]) or end == line_text.len or !isWord(line_text[end]);
        if (whole_start and whole_end) {
            seen += 1;
            if (seen == occurrence) return .{ edit.utf16Column(line_text, i), edit.utf16Column(line_text, end) };
        }
    }
    return null;
}

fn lineOf(text: []const u8, line: u32) ?[]const u8 {
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: u32 = 1;
    while (it.next()) |l| : (n += 1) if (n == line) return std.mem.trimEnd(u8, l, "\r");
    return null;
}

const Target = struct { line: u32, start: u32, end: u32 };

/// path、line、symbol 指的位置（行号从 0 起、UTF-16 起止列）
fn target(ctx: *tool.Ctx, args: Args, text: []const u8) !Target {
    const line = args.line orelse return ctx.fail("要给 line（从 1 起的行号）", .{});
    const line_text = lineOf(text, line) orelse return ctx.fail("文件没有第 {d} 行", .{line});
    if (args.symbol) |symbol| {
        const occurrence = @max(args.occurrence orelse 1, 1);
        if (findSymbol(line_text, symbol, occurrence)) |r| return .{ .line = line - 1, .start = r[0], .end = r[1] };
        // 行号差一两行很常见（刚改过文件）：只给了第一个时，在附近 3 行里找
        if (args.occurrence == null) for ([_]i64{ -1, 1, -2, 2, -3, 3 }) |delta| {
            const near = @as(i64, line) + delta;
            if (near < 1) continue;
            const t = lineOf(text, @intCast(near)) orelse continue;
            if (findSymbol(t, symbol, 1)) |r| return .{ .line = @intCast(near - 1), .start = r[0], .end = r[1] };
        };
        return ctx.fail("第 {d} 行（和附近 3 行）没有第 {d} 个 `{s}`：{s}", .{ line, occurrence, symbol, std.mem.trim(u8, line_text, " \t") });
    }
    const indent = line_text.len - std.mem.trimStart(u8, line_text, " \t").len;
    return .{ .line = line - 1, .start = edit.utf16Column(line_text, indent), .end = edit.utf16Column(line_text, line_text.len) };
}

fn open(ctx: *tool.Ctx, server: *Server, p: []const u8) !Server.Doc {
    return server.open(ctx.arena, p) catch ctx.fail("读不了 {s}", .{ctx.ws.show(ctx.arena, p)});
}

fn rename(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const p = try ctx.ws.resolve(a, args.path orelse return ctx.fail("要给 path", .{}));
    const new_name = args.new_name orelse return ctx.fail("要给 new_name", .{});
    const symbol = args.symbol orelse return ctx.fail("要给 symbol（这一行里要改名的名字）", .{});
    const server = try readyServer(ctx, p);
    var plan: edit.Plan = .init(a, ctx.io);
    // zls 只在加载过的文档里找引用：先把项目里的其他源码都打开，改名才改得全（用完一起关）
    const others = if (server.lang == .zig) server.openProject(a, p, 3000) else &.{};
    defer for (others) |d| server.close(d);
    const doc = try open(ctx, server, p);
    defer server.close(doc);
    server.settle(slow_ms);
    const t = try target(ctx, args, doc.text);
    const pos = .{ .line = t.line, .character = t.start };
    const td = .{ .uri = doc.uri };
    if (lsp.isTrue(get(get(server.caps, "renameProvider"), "prepareProvider"))) {
        const prepared = try request(ctx, server, "textDocument/prepareRename", .{ .textDocument = td, .position = pos });
        if (prepared == .null) return ctx.fail("{s}:{d} 的 `{s}` 不能改名（不是能改名的符号，或者在库里）", .{ ctx.ws.show(a, p), t.line + 1, symbol });
    }
    const e = try request(ctx, server, "textDocument/rename", .{ .textDocument = td, .position = pos, .newName = new_name });
    if (e == .null) return ctx.fail("{s} 没给改动：`{s}` 改不了名", .{ server.lang.name(), symbol });
    try addEdit(ctx, &plan, e);
    var head: std.ArrayList(u8) = .empty;
    try head.print(a, "改名 {s}:{d} 的 `{s}` → `{s}`（{s}）", .{ ctx.ws.show(a, p), t.line + 1, symbol, new_name, server.lang.name() });
    // 文件以符号命名（DonutChart.tsx 里的 DonutChart）：文件也改名，导入路径跟着改
    if (args.with_file) {
        const base = path.basename(p);
        const ext = path.extension(p);
        const stem = base[0 .. base.len - ext.len];
        if (std.mem.eql(u8, stem, symbol)) {
            const renamed = try path.join(a, &.{ path.dirname(p) orelse ".", try a.print("{s}{s}", .{ new_name, ext }) });
            if (std.Io.Dir.cwd().statFile(ctx.io, renamed, .{})) |_| return ctx.fail("{s} 已经存在，文件没法改名", .{ctx.ws.show(a, renamed)}) else |_| {}
            const fe = try request(ctx, server, "workspace/willRenameFiles", .{ .files = .{.{ .oldUri = try lsp.toUri(a, p), .newUri = try lsp.toUri(a, renamed) }} });
            if (fe != .null) try addEdit(ctx, &plan, fe);
            try plan.renamePath(p, renamed);
        } else try head.print(a, "\n文件名 {s} 和符号名不一样，没改文件名", .{stem});
    }
    return finish(ctx, head.items, &plan, &.{server}, args.dry_run);
}

/// 参数里的文件和目录展开成代码文件（守 .gitignore，跳过 .d.ts）
fn codeFiles(ctx: *tool.Ctx, entries: []const []const u8) ![]const []const u8 {
    const a = ctx.arena;
    var out: std.ArrayList([]const u8) = .empty;
    for (entries) |e| {
        const p = try ctx.ws.resolve(a, e);
        const st = std.Io.Dir.cwd().statFile(ctx.io, p, .{}) catch continue;
        if (st.kind != .directory) {
            try out.append(a, p);
            continue;
        }
        const found = try walk.collect(a, ctx.io, p, .{});
        for (found.files) |f| if (Lang.of(f.path) != null and !std.mem.endsWith(u8, f.path, ".d.ts")) try out.append(a, f.path);
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.lt);
    return out.items;
}

/// Rust 的结构化搜索替换（rust-analyzer 的 experimental/ssr）：整个 crate
fn ssr(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const query = args.query orelse return ctx.fail("要给 query：`搜索的样子 ==>> 换成的样子`，$名字 匹配任意表达式", .{});
    if (std.mem.find(u8, query, "==>>") == null) return ctx.fail("query 要写成 `搜索 ==>> 替换`，比如 `foo($a, $b) ==>> $a.foo($b)`", .{});
    // 给哪个文件都行（服务器要个上下文来解析路径）：path，没有就找 crate 的入口
    const anchor = if (args.path) |p| try ctx.ws.resolve(a, p) else for ([_][]const u8{ "src/lib.rs", "src/main.rs" }) |rel| {
        const p = try path.join(a, &.{ ctx.ws.root, rel });
        if (std.Io.Dir.cwd().statFile(ctx.io, p, .{})) |_| break p else |_| {}
    } else return ctx.fail("要给 path（crate 里的一个 .rs 文件）", .{});
    const server = try readyServer(ctx, anchor);
    if (server.lang != .rust) return ctx.fail("ssr 只有 rust-analyzer 有", .{});
    const doc = try open(ctx, server, anchor);
    const e = request(ctx, server, "experimental/ssr", .{ .query = query, .parseOnly = false, .textDocument = .{ .uri = doc.uri }, .position = .{ .line = 0, .character = 0 }, .selections = .{} }) catch |err| {
        server.close(doc);
        return err;
    };
    server.close(doc);
    var plan: edit.Plan = .init(a, ctx.io);
    try addEdit(ctx, &plan, e);
    return finish(ctx, try a.print("结构化替换 `{s}`", .{query}), &plan, &.{server}, args.dry_run);
}

const Pair = struct { from: []const u8, to: []const u8 };

fn exists(io: std.Io, p: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return true;
}

fn isDir(io: std.Io, p: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return st.kind == .directory;
}

/// 每个要挪的（旧路径、新路径）；目录整个挪
fn resolveMoves(ctx: *tool.Ctx, moves: []const MovePair) ![]const Pair {
    const a = ctx.arena;
    if (moves.len == 0) return ctx.fail("要给 moves：[{{from, to}}]", .{});
    var out: std.ArrayList(Pair) = .empty;
    for (moves) |m| {
        const from = try ctx.ws.resolve(a, m.from);
        if (!exists(ctx.io, from)) return ctx.fail("{s} 不存在", .{m.from});
        var to = try ctx.ws.resolve(a, m.to);
        if (isDir(ctx.io, to)) to = try path.join(a, &.{ to, path.basename(from) });
        if (exists(ctx.io, to)) return ctx.fail("{s} 已经存在", .{ctx.ws.show(a, to)});
        if (edit.samePath(from, to[0..@min(to.len, from.len)]) and (to.len == from.len or to[from.len] == '\\' or to[from.len] == '/')) return ctx.fail("不能把 {s} 挪到它自己里面", .{m.from});
        try out.append(a, .{ .from = from, .to = to });
    }
    return out.items;
}

/// 目录里的文件（旧路径、新路径），文件就是它自己
fn filesIn(a: Allocator, io: std.Io, from: []const u8, to: []const u8) ![]const Pair {
    if (!isDir(io, from)) return try a.dupe(Pair, &.{.{ .from = from, .to = to }});
    var out: std.ArrayList(Pair) = .empty;
    const found = try walk.collect(a, io, from, .{});
    for (found.files) |f| {
        const rel = try a.dupe(u8, f.rel);
        std.mem.replaceScalar(u8, rel, '/', '\\');
        try out.append(a, .{ .from = f.path, .to = try path.join(a, &.{ to, rel }) });
    }
    return out.items;
}

fn movePaths(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const moves = try resolveMoves(ctx, args.moves);
    var plan: edit.Plan = .init(a, ctx.io);
    var servers: std.ArrayList(*Server) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    var unhandled: std.ArrayList([]const u8) = .empty;
    for ([_]Lang{ .typescript, .rust }) |lang| {
        // 交给这个服务器的：TS 按文件（它只认文件），rust-analyzer 目录整个给（它改 mod 声明）
        var pairs: std.ArrayList(Pair) = .empty;
        for (moves) |m| {
            const inside = try filesIn(a, ctx.io, m.from, m.to);
            if (lang == .rust and isDir(ctx.io, m.from)) {
                for (inside) |f| if (Lang.of(f.from) == .rust) {
                    try pairs.append(a, m);
                    break;
                };
                continue;
            }
            for (inside) |f| {
                const mine = Lang.of(f.from) == lang or (lang == .typescript and std.ascii.endsWithIgnoreCase(f.from, ".json"));
                if (mine) try pairs.append(a, f);
            }
        }
        if (pairs.items.len == 0) continue;
        var why: []const u8 = "";
        const server = ctx.service(lsp.Servers).get(a, lang, pairs.items[0].from, &why) orelse {
            try unhandled.append(a, try a.print("{s}：{s}", .{ lang.name(), why }));
            continue;
        };
        server.syncDisk();
        server.waitReady(slow_ms);
        const Item = struct { oldUri: []const u8, newUri: []const u8 };
        var files: std.ArrayList(Item) = .empty;
        for (pairs.items) |pr| try files.append(a, .{ .oldUri = try lsp.toUri(a, pr.from), .newUri = try lsp.toUri(a, pr.to) });
        const e = try request(ctx, server, "workspace/willRenameFiles", .{ .files = files.items });
        if (e != .null) try addEdit(ctx, &plan, e);
        try servers.append(a, server);
        try names.append(a, lang.name());
    }
    // Zig：zls 不算挪文件的改动，自己改 @import / @embedFile 的相对路径；build.zig 里按根目录写的路径只提醒
    var zig_notes: std.ArrayList([]const u8) = .empty;
    if (toolchain.locate.projectRoot(a, ctx.io, moves[0].from)) |root| {
        var all: std.ArrayList(zig_imports.Move) = .empty;
        for (moves) |m| for (try filesIn(a, ctx.io, m.from, m.to)) |f| try all.append(a, .{ .from = f.from, .to = f.to });
        for (try zig_imports.rewrites(a, ctx.io, root, all.items)) |fe| plan.addByteEdits(fe.path, fe.edits) catch |e| return if (e == error.PlanFailed) ctx.fail("{s}", .{plan.why}) else e;
        const mentioned = try zig_imports.buildScriptMentions(a, ctx.io, root, all.items);
        if (mentioned.len > 0) try zig_notes.append(a, try a.print("build.zig 里按路径提到了 {s}，要手动改", .{try std.mem.join(a, "、", mentioned)}));
        try names.append(a, "Zig 的相对 @import");
    }
    // 别的文件（css、图片……）里的引用服务器不管
    var others: std.ArrayList([]const u8) = .empty;
    for (moves) |m| for (try filesIn(a, ctx.io, m.from, m.to)) |f| {
        if (Lang.of(f.from) == null and !std.ascii.endsWithIgnoreCase(f.from, ".json")) try others.append(a, ctx.ws.show(a, f.from));
    };
    for (moves) |m| try plan.renamePath(m.from, m.to);
    const head = try a.print("挪 {d} 处（引用由 {s} 改）", .{ moves.len, if (names.items.len == 0) "—" else try std.mem.join(a, "、", names.items) });
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, try finish(ctx, head, &plan, servers.items, args.dry_run));
    if (!args.dry_run) {
        const Item = struct { oldUri: []const u8, newUri: []const u8 };
        var files: std.ArrayList(Item) = .empty;
        for (moves) |m| try files.append(a, .{ .oldUri = try lsp.toUri(a, m.from), .newUri = try lsp.toUri(a, m.to) });
        for (servers.items) |s| s.notify("workspace/didRenameFiles", .{ .files = files.items }) catch {};
        // 挪空了的目录删掉
        for (moves) |m| if (path.dirname(m.from)) |dir| {
            std.Io.Dir.cwd().deleteDir(ctx.io, dir) catch continue;
            try out.print(a, "挪空了的目录 {s} 删掉了\n", .{ctx.ws.show(a, dir)});
        };
    }
    if (others.items.len > 0) try out.print(a, "注意：{d} 个非代码文件（{s}{s}）的引用语言服务器不改，用 search 查一下\n", .{ others.items.len, try std.mem.join(a, "、", others.items[0..@min(5, others.items.len)]), if (others.items.len > 5) "……" else "" });
    for (unhandled.items) |l| try out.print(a, "没改引用：{s}\n", .{l});
    for (zig_notes.items) |l| try out.print(a, "注意：{s}\n", .{l});
    return out.items;
}

/// 和这几行有交集的诊断（快速修复要带上它们）
fn diagnosticsFor(ctx: *tool.Ctx, server: *Server, uri: []const u8, first: u32, last: u32) ![]const Value {
    const a = ctx.arena;
    const list: []const Value = if (get(server.caps, "diagnosticProvider") == .object)
        lsp.items(get(server.request(a, "textDocument/diagnostic", .{ .textDocument = .{ .uri = uri } }, slow_ms) catch .null, "items"))
    else
        server.diagnosticsOf(a, uri, 5000);
    var out: std.ArrayList(Value) = .empty;
    for (list) |d| {
        const s = lsp.int(get(get(get(d, "range"), "start"), "line"));
        const e = lsp.int(get(get(get(d, "range"), "end"), "line"));
        if (s <= last and e >= first) try out.append(a, d);
    }
    return out.items;
}

fn actions(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const p = try ctx.ws.resolve(a, args.path orelse return ctx.fail("要给 path", .{}));
    const server = try readyServer(ctx, p);
    const doc = try open(ctx, server, p);
    defer server.close(doc);
    const t = try target(ctx, args, doc.text);
    const Pos = struct { line: u32, character: u32 };
    var range: struct { start: Pos, end: Pos } = .{ .start = .{ .line = t.line, .character = t.start }, .end = .{ .line = t.line, .character = t.end } };
    if (args.symbol == null) if (args.end_line) |last| if (last > t.line + 1) {
        const last_text = lineOf(doc.text, last) orelse return ctx.fail("文件没有第 {d} 行", .{last});
        range = .{ .start = .{ .line = t.line, .character = 0 }, .end = .{ .line = last - 1, .character = edit.utf16Column(last_text, last_text.len) } };
    };
    const diagnostics = try diagnosticsFor(ctx, server, doc.uri, t.line, range.end.line);
    const only: []const []const u8 = if (args.kind) |k| try a.dupe([]const u8, &.{k}) else &.{};
    const result = if (args.kind != null)
        try request(ctx, server, "textDocument/codeAction", .{ .textDocument = .{ .uri = doc.uri }, .range = range, .context = .{ .diagnostics = diagnostics, .triggerKind = 1, .only = only } })
    else
        try request(ctx, server, "textDocument/codeAction", .{ .textDocument = .{ .uri = doc.uri }, .range = range, .context = .{ .diagnostics = diagnostics, .triggerKind = 1 } });
    var list: std.ArrayList(Value) = .empty;
    for (lsp.items(result)) |x| {
        if (args.kind) |k| if (!std.mem.startsWith(u8, str(get(x, "kind")) orelse "", k)) continue;
        try list.append(a, x);
    }
    const place = try a.print("{s}:{d}", .{ ctx.ws.show(a, p), t.line + 1 });
    const choice = args.apply orelse {
        var out: std.ArrayList(u8) = .empty;
        if (list.items.len == 0) {
            try out.print(a, "{s} 没有可用的代码操作（{s}）\n", .{ place, server.lang.name() });
        } else {
            try out.print(a, "{s} 可用的代码操作（{s}）：\n", .{ place, server.lang.name() });
            for (list.items, 0..) |x, i| try out.print(a, "  {d}. [{s}] {s}{s}\n", .{ i + 1, str(get(x, "kind")) orelse "command", str(get(x, "title")) orelse "?", if (lsp.isTrue(get(x, "isPreferred"))) " ★" else "" });
            try out.appendSlice(a, "用 apply 给编号或标题里的字执行（dry_run 先看改动）\n");
        }
        for (diagnostics) |d| try out.print(a, "  诊断 {d}:{d}：{s}\n", .{ lsp.int(get(get(get(d, "range"), "start"), "line")) + 1, lsp.int(get(get(get(d, "range"), "start"), "character")) + 1, str(get(d, "message")) orelse "" });
        return out.items;
    };
    const picked = try pick(ctx, list.items, choice);
    const title = str(get(picked, "title")) orelse "?";
    const action = if (get(picked, "edit") == .null and get(picked, "data") != .null and lsp.isTrue(get(get(server.caps, "codeActionProvider"), "resolveProvider")))
        try request(ctx, server, "codeAction/resolve", picked)
    else
        picked;
    var plan: edit.Plan = .init(a, ctx.io);
    if (get(action, "edit") != .null) try addEdit(ctx, &plan, get(action, "edit"));
    // 命令：服务器执行时反过来让客户端改（workspace/applyEdit）
    const command: Value = if (get(action, "command") == .object) get(action, "command") else if (get(action, "command") == .string) action else .null;
    if (str(get(command, "command"))) |cmd_name| {
        _ = server.takeApplied(a);
        _ = try request(ctx, server, "workspace/executeCommand", .{ .command = cmd_name, .arguments = get(command, "arguments") });
        for (server.takeApplied(a)) |e| try addEdit(ctx, &plan, e);
    }
    return finish(ctx, try a.print("{s}：{s}", .{ place, title }), &plan, &.{server}, args.dry_run);
}

/// 按编号或标题里的字选一个
fn pick(ctx: *tool.Ctx, list: []const Value, choice: []const u8) !Value {
    const a = ctx.arena;
    if (std.fmt.parseInt(usize, std.mem.trim(u8, choice, " "), 10)) |n| {
        if (n == 0 or n > list.len) return ctx.fail("没有第 {d} 个（共 {d} 个）", .{ n, list.len });
        return list[n - 1];
    } else |_| {}
    var titles: std.ArrayList([]const u8) = .empty;
    var matched: std.ArrayList(Value) = .empty;
    for (list) |x| {
        const t = str(get(x, "title")) orelse "";
        try titles.append(a, t);
        if (std.mem.find(u8, t, choice) != null) try matched.append(a, x);
    }
    if (matched.items.len == 1) return matched.items[0];
    if (matched.items.len == 0) return ctx.fail("没有标题里带 `{s}` 的操作；有：{s}", .{ choice, try std.mem.join(a, " / ", titles.items) });
    for (matched.items) |x| if (std.mem.eql(u8, str(get(x, "title")) orelse "", choice)) return x;
    var names: std.ArrayList([]const u8) = .empty;
    for (matched.items) |x| try names.append(a, str(get(x, "title")) orelse "");
    return ctx.fail("`{s}` 对上好几个：{s}", .{ choice, try std.mem.join(a, " / ", names.items) });
}

/// 整个文件的源操作（整理导入、去掉没用的导入、修好能自动修的），可以一次给一片目录
fn source(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const files = try codeFiles(ctx, args.files);
    if (files.len == 0) return ctx.fail("要给 files（文件或目录）", .{});
    const kind = args.kind orelse "source.organizeImports";
    var plan: edit.Plan = .init(a, ctx.io);
    var servers: std.ArrayList(*Server) = .empty;
    var none: std.ArrayList([]const u8) = .empty;
    for (files) |p| {
        const server = try readyServer(ctx, p);
        const doc = try open(ctx, server, p);
        defer server.close(doc);
        const lines: u32 = @intCast(std.mem.countScalar(u8, doc.text, '\n') + 1);
        const result = try request(ctx, server, "textDocument/codeAction", .{
            .textDocument = .{ .uri = doc.uri },
            .range = .{ .start = .{ .line = 0, .character = 0 }, .end = .{ .line = lines, .character = 0 } },
            .context = .{ .diagnostics = .{}, .only = .{kind}, .triggerKind = 1 },
        });
        const found = for (lsp.items(result)) |x| {
            if (std.mem.startsWith(u8, str(get(x, "kind")) orelse "", kind)) break x;
        } else null;
        if (found) |x| {
            const resolved = if (get(x, "edit") == .null and get(x, "data") != .null) try request(ctx, server, "codeAction/resolve", x) else x;
            if (get(resolved, "edit") == .object) try addEdit(ctx, &plan, get(resolved, "edit"));
        } else try none.append(a, ctx.ws.show(a, p));
        if (std.mem.findScalar(*Server, servers.items, server) == null) try servers.append(a, server);
    }
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, try finish(ctx, try a.print("{s}：{d} 个文件", .{ kind, files.len }), &plan, servers.items, args.dry_run));
    if (none.items.len > 0) try out.print(a, "语言服务器没给 {s} 的 {d} 个文件：{s}{s}\n", .{ kind, none.items.len, try std.mem.join(a, "、", none.items[0..@min(10, none.items.len)]), if (none.items.len > 10) "……" else "" });
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "行里找整词：第几个、不算单词的一部分、中文" {
    const line = "const fooBar = foo(foo, $foo);";
    try testing.expectEqual(@as(?[2]u32, .{ 15, 18 }), findSymbol(line, "foo", 1));
    try testing.expectEqual(@as(?[2]u32, .{ 19, 22 }), findSymbol(line, "foo", 2));
    try testing.expectEqual(@as(?[2]u32, null), findSymbol(line, "foo", 3));
    try testing.expectEqual(@as(?[2]u32, .{ 9, 11 }), findSymbol("let 名字 = 名字;", "名字", 2));
}

// 跨文件的引用在这里查不到：临时目录在 zig-world 的 .zig-cache 下，zls 也要等外层 build.zig 的构建配置（没好时不给跨文件的结果），
// 所以只看同文件的改名；跨文件在真仓库上实测（run-mat refactor rename splitArgs，dry_run）。
test "refactor：zls 改名（真起 zls）" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    // 像真项目一样登记模块：zls 按模块找跨文件的引用（没登记时会去问外层 zig-world 的 build.zig）
    try f.write("build.zig", "const std = @import(\"std\");\npub fn build(b: *std.Build) void {\n    const exe = b.addExecutable(.{ .name = \"x\", .root_module = b.createModule(.{ .root_source_file = b.path(\"src/main.zig\"), .target = b.graph.host }) });\n    b.installArtifact(exe);\n}\n");
    try f.write("build.zig.zon", ".{ .name = .x, .version = \"0.0.0\", .minimum_zig_version = \"0.17.1\", .paths = .{\"\"} }\n");
    try f.write("src/main.zig", "pub fn helper() u32 {\n    return 1;\n}\npub fn main() void {\n    _ = helper();\n}\n");
    const out = call(ctx, .{ .action = .rename, .path = "src/main.zig", .line = 1, .symbol = "helper", .new_name = "assist" }) catch |e| {
        if (std.mem.find(u8, ctx.message, "找不到 zls") != null or std.mem.find(u8, ctx.message, "找不到 zig") != null) return error.SkipZigTest;
        std.debug.print("{s}\n", .{ctx.message});
        return e;
    };
    try testing.expect(std.mem.find(u8, out, "已写入") != null);
    try testing.expectEqualStrings("pub fn assist() u32 {\n    return 1;\n}\npub fn main() void {\n    _ = assist();\n}\n", try f.read("src/main.zig"));
}

test "refactor：unused 和 safe_delete（真起 zls）" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    try f.write("build.zig", "const std = @import(\"std\");\npub fn build(b: *std.Build) void {\n    const exe = b.addExecutable(.{ .name = \"x\", .root_module = b.createModule(.{ .root_source_file = b.path(\"main.zig\"), .target = b.graph.host }) });\n    b.installArtifact(exe);\n}\n");
    try f.write("main.zig", "fn used() void {}\n\n/// 没人用\nfn lonely() void {}\n\npub fn main() void {\n    used();\n}\n");
    const found = call(ctx, .{ .action = .unused, .path = "main.zig" }) catch |e| {
        if (std.mem.find(u8, ctx.message, "找不到 zls") != null) return error.SkipZigTest;
        std.debug.print("{s}\n", .{ctx.message});
        return e;
    };
    errdefer std.debug.print("{s}\n", .{found});
    try testing.expect(std.mem.find(u8, found, "lonely  没人用") != null);
    try testing.expect(std.mem.find(u8, found, "used  没人用") == null);
    const refused = try call(ctx, .{ .action = .safe_delete, .path = "main.zig", .symbols = &.{"used"} });
    try testing.expect(std.mem.find(u8, refused, "没删") != null);
    const deleted = try call(ctx, .{ .action = .safe_delete, .path = "main.zig", .symbols = &.{"lonely"} });
    errdefer std.debug.print("{s}\n", .{deleted});
    try testing.expectEqualStrings("fn used() void {}\n\npub fn main() void {\n    used();\n}\n", try f.read("main.zig"));
}

test "refactor：挪 Zig 文件（不用语言服务器）" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    try f.write("build.zig", "");
    try f.write("src/a.zig", "const b = @import(\"b.zig\");\n");
    try f.write("src/b.zig", "pub const x = 1;\n");
    const out = try call(ctx, .{ .action = .move, .moves = &.{.{ .from = "src/b.zig", .to = "src/lib/b.zig" }} });
    try testing.expect(std.mem.find(u8, out, "已写入") != null);
    try testing.expectEqualStrings("const b = @import(\"lib/b.zig\");\n", try f.read("src/a.zig"));
    try testing.expectEqualStrings("pub const x = 1;\n", try f.read("src/lib/b.zig"));
}
