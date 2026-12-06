//! check：类型检查与编译诊断（同 Rust 版 mat 的 check.rs）。Rust 跑 `cargo check` / `cargo clippy`（JSON 输出），
//! TypeScript 跑 TS 7 的 `tsc --noEmit`（tsc.zig），Zig 跑 `zig build`（诊断解析在 zig_toolchain.diagnostics）。
//! 结果按文件分组，每条一行（位置、级别、代码、消息）加出错的那行源码和 help，比原样的编译器输出省很多 token。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const tool = @import("../tool.zig");
const procs = @import("../shell/procs.zig");
const toolchain = @import("devtools").toolchain;
const tsc = @import("tsc.zig");
const zig_watch = @import("zig_watch.zig");
const ide = @import("../ide.zig");

pub const Args = struct {
    lang: ?[]const u8 = null,
    path: ?[]const u8 = null,
    command: ?[]const u8 = null,
    warnings: bool = true,
    limit: u32 = 60,
    all: bool = false,
    watch: bool = true,
    output: bool = false,
    timeout_s: u32 = 600,
    /// 只给启动器看（见 protocol.runsAsTask）：这里不用
    background: ?bool = null,

    pub const docs = .{
        .background = "Run as a background task (the result arrives later as a notification): true for calls you expect to take long, such as a filtered test right after the compiler or build.zig changed (cold compile) or a slow simulation test. Default: only obviously slow ones (whole test suites, build-xxx / run-xxx, watch=false).",
        .lang = "\"rust\", \"ts\" or \"zig\". Default: inferred from the directory (Cargo.toml → rust, build.zig → zig, tsconfig.json → ts).",
        .path = "Directory to check (relative to the project root). Default: project root.",
        .command = "Rust: cargo subcommand and arguments, e.g. \"check\", \"clippy\", \"check --all-targets\", \"clippy -p foo\". Default \"check --all-targets\".\n" ++
            "TS: tsconfig path (relative to `path`). Default: tsconfig.json.\n" ++
            "Zig: zig arguments, e.g. \"build test\", \"build run-sketch\", \"build-exe src/main.zig -fno-emit-bin\", \"ast-check src/a.zig\". " ++
            "Default \"build check\" when build.zig has a check step (the ZLS build-on-save convention: compile without emitting binaries), else \"build test\" when it has a test step, else \"build\". Uses the zig version build.zig.zon asks for.\n" ++
            "Arguments split on whitespace; quote one that contains spaces: \"build test \\\"-Dtest-filter=two words\\\"\".",
        .warnings = "Include warnings. Default true.",
        .limit = "Max diagnostics to list. Default 60.",
        .watch = "Zig `build …` commands: keep a resident `zig build … --watch -fincremental` per command (default true). The first call compiles from scratch; later calls only recompile what changed (usually under a second) and test steps rerun by themselves. `build test-xxx [-Dtest-filter=…]` keeps one resident compile-only `build build-test-xxx` per package and runs the test program itself with the filters, so changing filters never recompiles (needs the build script to print `zw-ready <test exe>`, as zig-world's does; otherwise the whole command is resident as above). false runs once like a plain `zig build`.",
        .output = "Zig `build test-xxx`: also show the end of the test program's output when the tests pass (debug prints, timings). Failing runs always show it.",
        .timeout_s = "Zig `build test-xxx`: end the test program if it has not finished after this many seconds (default 600) and report it as stuck, instead of waiting forever on an endless loop.",
        .all = "TS monorepo: check every package's tsconfig under `path` (pnpm-workspace.yaml / package.json workspaces and each package's typecheck script; skipping node_modules), in parallel, and merge the results.",
    };
};

pub const definition = tool.define(.{
    .name = "check",
    .title = "类型检查",
    .description = "Type-check / compile and list diagnostics compactly, grouped by file with the offending source line: Rust (cargo check/clippy), TypeScript 7 (tsc --noEmit, or a whole monorepo with all: true), Zig (zig build check/test).",
    .read_only = true,
}, Args, call);

/// 一条诊断（各语言的解析结果统一成这个）
pub const Diag = struct {
    file: []const u8,
    line: u32,
    col: u32,
    /// "error"、"warning"（tsc 还有 "message"）
    level: []const u8,
    code: []const u8 = "",
    message: []const u8,
    source: ?[]const u8 = null,
    notes: []const []const u8 = &.{},

    fn isError(d: Diag) bool {
        return std.mem.eql(u8, d.level, "error");
    }
};

/// 一种语言跑完的结果：标题（命令和版本）和诊断
pub const Checked = struct { title: []const u8, diags: []Diag };

const Lang = enum { rust, ts, zig };

fn exists(io: std.Io, dir: []const u8, name: []const u8, a: Allocator) bool {
    const p = std.Io.Dir.path.join(a, &.{ dir, name }) catch return false;
    _ = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return true;
}

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const dir = if (args.path) |p| try ctx.ws.resolve(a, p) else ctx.ws.root;
    const st = std.Io.Dir.cwd().statFile(ctx.io, dir, .{}) catch return ctx.fail("不是目录：{s}", .{dir});
    if (st.kind != .directory) return ctx.fail("不是目录：{s}", .{dir});
    const lang: Lang = if (args.lang) |l| blk: {
        if (eqlAny(l, &.{ "rust", "rs", "cargo" })) break :blk .rust;
        if (eqlAny(l, &.{ "ts", "typescript", "tsc" })) break :blk .ts;
        if (eqlAny(l, &.{"zig"})) break :blk .zig;
        return ctx.fail("不认识的 lang：{s}（rust、ts 或 zig）", .{l});
    } else if (exists(ctx.io, dir, "Cargo.toml", a)) .rust else if (exists(ctx.io, dir, "build.zig", a)) .zig else if (exists(ctx.io, dir, "tsconfig.json", a) or args.all) .ts else return ctx.fail("{s} 里没有 Cargo.toml、build.zig 或 tsconfig.json：给 lang 或 path", .{ctx.ws.show(a, dir)});

    const t0 = std.Io.Clock.awake.now(ctx.io);
    const checked = switch (lang) {
        .rust => try cargo(ctx, dir, args.command),
        .zig => try zig(ctx, dir, args.command, args.watch, .{ .output = args.output, .timeout_s = args.timeout_s }),
        .ts => if (args.all) try tsc.all(ctx, dir) else try tsc.one(ctx, dir, args.command orelse "tsconfig.json"),
    };
    const secs = @as(f64, @floatFromInt(t0.untilNow(ctx.io, .awake).nanoseconds)) / std.time.ns_per_s;
    const text = try report(ctx, dir, checked, args, secs);
    // IDE 开着、有没保存的文件时，补上 IDE 对它们报的问题
    if (ide.unsavedProblems(a, ctx.ws)) |extra| return std.mem.concat(a, u8, &.{ text, extra });
    return text;
}

fn eqlAny(s: []const u8, names: []const []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, s, n)) return true;
    return false;
}

const Shown = struct { d: Diag, file: []const u8 };

fn shownLess(_: void, x: Shown, y: Shown) bool {
    if (x.d.isError() != y.d.isError()) return x.d.isError();
    switch (std.mem.order(u8, x.file, y.file)) {
        .lt => return true,
        .gt => return false,
        .eq => return if (x.d.line != y.d.line) x.d.line < y.d.line else x.d.col < y.d.col,
    }
}

/// 结果文字：总数和用时，错误排前面、同一文件放一起
fn report(ctx: *tool.Ctx, dir: []const u8, checked: Checked, args: Args, secs: f64) ![]const u8 {
    const a = ctx.arena;
    var errors: usize = 0;
    var warns: usize = 0;
    var list: std.ArrayList(Shown) = .empty;
    for (checked.diags) |d| {
        if (d.isError()) errors += 1 else if (std.mem.eql(u8, d.level, "warning")) warns += 1;
        if (!args.warnings and !d.isError()) continue;
        try list.append(a, .{ .d = d, .file = showFile(ctx, dir, d.file) });
    }
    std.mem.sort(Shown, list.items, {}, shownLess);
    var out: std.ArrayList(u8) = .empty;
    const summary = if (errors + warns == 0) "没有问题" else try a.print("{d} 个错误、{d} 个警告", .{ errors, warns });
    try out.print(a, "{s}：{s}（{d:.1} 秒）\n", .{ checked.title, summary, secs });
    const shown = list.items[0..@min(list.items.len, args.limit)];
    for (shown, 0..) |s, i| {
        const prev = if (i > 0) shown[i - 1] else null;
        if (prev == null or prev.?.d.isError() != s.d.isError() or !std.mem.eql(u8, prev.?.file, s.file)) try out.print(a, "{s}\n", .{s.file});
        const code = if (s.d.code.len == 0) "" else try a.print("[{s}]", .{s.d.code});
        try out.print(a, "  {d}:{d} {s}{s} {s}\n", .{ s.d.line, s.d.col, s.d.level, code, s.d.message });
        if (s.d.source) |src| try out.print(a, "      │ {s}\n", .{std.mem.trimEnd(u8, src, " \t\r")});
        for (s.d.notes) |n| try out.print(a, "      {s}\n", .{n});
    }
    if (list.items.len > args.limit) try out.print(a, "… 还有 {d} 条没列（limit 调大，或 warnings: false 只看错误）\n", .{list.items.len - args.limit});
    return out.items;
}

/// 诊断里的路径：在项目根目录下的写相对它；查的是别处时写相对被查的目录，不写长长的绝对路径
pub fn showFile(ctx: *tool.Ctx, dir: []const u8, file: []const u8) []const u8 {
    const a = ctx.arena;
    const abs = std.Io.Dir.path.resolveAlloc(a, &.{ dir, file }) catch return file;
    if (relUnder(ctx.ws.root, abs) == null) {
        if (relUnder(dir, abs)) |rel| if (rel.len > 0) {
            const out = a.dupe(u8, rel) catch return rel;
            std.mem.replaceScalar(u8, out, '\\', '/');
            return out;
        };
    }
    return ctx.ws.show(a, abs);
}

/// p 在 dir 下时返回相对的部分（不分大小写、/ 和 \ 一样）
fn relUnder(dir: []const u8, p: []const u8) ?[]const u8 {
    const d = std.mem.trimEnd(u8, dir, "\\/");
    if (p.len < d.len) return null;
    for (d, p[0..d.len]) |x, y| {
        const nx = if (x == '/') '\\' else std.ascii.toLower(x);
        const ny = if (y == '/') '\\' else std.ascii.toLower(y);
        if (nx != ny) return null;
    }
    if (p.len == d.len) return "";
    if (p[d.len] != '\\' and p[d.len] != '/') return null;
    return p[d.len + 1 ..];
}

/// 起不来、或失败却没有诊断时的报错：最后 40 行
fn tail(a: Allocator, lines: []const []const u8) []const u8 {
    const from = lines.len -| 40;
    return std.mem.join(a, "\n", lines[from..]) catch "";
}

// ───────────── Rust ─────────────

/// 把 cargo 自己的参数加进命令：有 `--` 时插在它前面（`--` 后面的交给 rustc / clippy-driver / 测试程序）
fn insertCargoFlag(a: Allocator, args: []const []const u8, flag: []const u8) Allocator.Error![]const []const u8 {
    var at = args.len;
    for (args, 0..) |x, i| if (std.mem.eql(u8, x, "--")) {
        at = i;
        break;
    };
    return std.mem.concat(a, []const u8, &.{ args[0..at], &.{flag}, args[at..] });
}

fn field(v: Value, key: []const u8) Value {
    return switch (v) {
        .object => |o| o.get(key) orelse .null,
        else => .null,
    };
}

fn str(v: Value) ?[]const u8 {
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn int(v: Value) u32 {
    return switch (v) {
        .integer => |i| std.math.cast(u32, i) orelse 0,
        else => 0,
    };
}

fn items(v: Value) []const Value {
    return switch (v) {
        .array => |l| l.items,
        else => &.{},
    };
}

fn cargo(ctx: *tool.Ctx, dir: []const u8, command: ?[]const u8) !Checked {
    const a = ctx.arena;
    var args = try procs.splitArgs(a, command orelse "check --all-targets");
    if (args.len > 0 and std.mem.eql(u8, args[0], "cargo")) args = args[1..];
    if (args.len == 0) args = &.{"check"};
    const title = try a.print("cargo {s}", .{try std.mem.join(a, " ", args)});
    const argv = try std.mem.concat(a, []const u8, &.{ &.{"cargo"}, try insertCargoFlag(a, args, "--message-format=json") });
    const r = procs.capture(a, ctx.io, argv, dir) catch |e| return ctx.fail("运行不了 cargo：{t}", .{e});
    var diags: std.ArrayList(Diag) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, r.stdout, '\n');
    while (lines.next()) |line| {
        const msg = std.json.parseFromSliceLeaky(Value, a, line, .{}) catch continue;
        if (!std.mem.eql(u8, str(field(msg, "reason")) orelse "", "compiler-message")) continue;
        const m = field(msg, "message");
        const level = str(field(m, "level")) orelse "";
        if (!std.mem.eql(u8, level, "error") and !std.mem.eql(u8, level, "warning")) continue;
        const message = str(field(m, "message")) orelse "";
        // "N warnings emitted" 之类的汇总没有位置，跳过
        const span = for (items(field(m, "spans"))) |s| {
            if (field(s, "is_primary") == .bool and field(s, "is_primary").bool) break s;
        } else continue;
        const file = str(field(span, "file_name")) orelse "";
        const line_no = int(field(span, "line_start"));
        const col = int(field(span, "column_start"));
        // 同一个文件在多个目标（lib、test）里都报一次：去重
        const key = try a.print("{s}:{d}:{d}:{s}", .{ file, line_no, col, message });
        if ((try seen.getOrPut(a, key)).found_existing) continue;
        const text = items(field(span, "text"));
        const source = if (text.len > 0) str(field(text[0], "text")) else null;
        var notes: std.ArrayList([]const u8) = .empty;
        if (str(field(span, "label"))) |label| if (label.len > 0) try notes.append(a, try a.print("↑ {s}", .{label}));
        for (items(field(m, "children"))) |child| {
            const kind = str(field(child, "level")) orelse "";
            const t = str(field(child, "message")) orelse "";
            if (t.len == 0 or std.mem.startsWith(u8, t, "`#[") or std.mem.find(u8, t, "on by default") != null or std.mem.startsWith(u8, t, "for further information visit")) continue;
            const spans = items(field(child, "spans"));
            const suggestion: ?[]const u8 = if (spans.len > 0) str(field(spans[0], "suggested_replacement")) else null;
            if (suggestion) |s| if (s.len > 0 and s.len < 120) {
                try notes.append(a, try a.print("{s}: {s}：`{s}`", .{ kind, t, s }));
                if (notes.items.len >= 4) break;
                continue;
            };
            try notes.append(a, try a.print("{s}: {s}", .{ kind, t }));
            if (notes.items.len >= 4) break;
        }
        try diags.append(a, .{ .file = file, .line = line_no, .col = col, .level = level, .code = str(field(field(m, "code"), "code")) orelse "", .message = message, .source = source, .notes = notes.items });
    }
    if (diags.items.len == 0 and !r.ok) {
        // 没有诊断却失败了（Cargo.toml 写错、依赖下载失败……）：给 cargo 自己的错误
        var kept: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, r.stderr, '\n');
        while (it.next()) |l| {
            const t = std.mem.trimStart(u8, l, " ");
            if (std.mem.startsWith(u8, t, "Compiling") or std.mem.startsWith(u8, t, "Checking")) continue;
            try kept.append(a, std.mem.trimEnd(u8, l, "\r"));
        }
        return ctx.fail("{s} 失败：\n{s}", .{ title, tail(a, kept.items) });
    }
    return .{ .title = title, .diags = diags.items };
}

// ───────────── Zig ─────────────

/// 直接跑测试程序时的选项（Args.output / Args.timeout_s）
const TestOpts = struct { output: bool = false, timeout_s: u32 = 600 };

/// 跑 `zig <命令>`，解析输出里的诊断。用项目 build.zig.zon 要求的那个 zig
fn zig(ctx: *tool.Ctx, dir: []const u8, command: ?[]const u8, watch: bool, output: TestOpts) !Checked {
    const a = ctx.arena;
    const exe = toolchain.locate.zigExe(a, ctx.io, dir) catch return ctx.fail("找不到 zig：没有 MAT_ZIG，PATH 里没有，%LOCALAPPDATA%\\zig 下也没有", .{});
    const root = toolchain.locate.projectRoot(a, ctx.io, dir) orelse dir;
    const default = if (toolchain.locate.hasStep(a, ctx.io, root, "check")) "build check" else if (toolchain.locate.hasStep(a, ctx.io, root, "test")) "build test" else "build";
    var args = try procs.splitArgs(a, command orelse default);
    if (args.len > 0 and std.mem.eql(u8, args[0], "zig")) args = args[1..];
    if (args.len == 0) args = &.{"build"};
    const title = try a.print("zig {s}（{s}）", .{ try std.mem.join(a, " ", args), toolchain.locate.zigVersion(a, ctx.io, exe) });
    if (watch and args.len >= 2 and std.mem.eql(u8, args[0], "build") and std.mem.startsWith(u8, args[1], "test-")) {
        if (try testByArtifact(ctx, exe, root, title, args, output)) |res| switch (res) {
            .done => |c| return c,
            // 测试程序崩了（panic，没有摘要）：Zig 0.17 的增量编译偶尔编出错的程序，用一次性构建复核（同下面常驻整条命令的做法）
            .crashed => |x| {
                if (zig(ctx, dir, command, false, output)) |again| {
                    zig_watch.restart(ctx.gpa, ctx.io, root, x.watch_args);
                    return .{ .title = try a.print("{s} · 增量编出的测试程序崩了、一次性构建复核没事：增量状态坏了（Zig 0.17 增量编译的问题），已重启常驻构建", .{again.title}), .diags = again.diags };
                } else |e| if (e != error.ToolFailed) return e;
                return ctx.fail("{s}：测试程序崩了（一次性构建复核也失败）：\n{s}", .{ x.title, x.output });
            },
        };
    }
    if (watch and std.mem.eql(u8, args[0], "build")) {
        // 常驻增量编译（zig_watch.zig）：标题里带上这一轮的摘要（几步成功、测试过了几个）
        const o = zig_watch.run(ctx.gpa, a, ctx.io, exe, root, args) catch |e| switch (e) {
            // 常驻构建卡住了（已经结束它）：这次用一次性构建
            error.Stuck => {
                const once = try zig(ctx, dir, command, false, output);
                return .{ .title = try a.print("{s} · 常驻增量编译卡住了（Zig 0.17 的增量编译器死循环），已结束它、这次用一次性构建", .{once.title}), .diags = once.diags };
            },
            else => return ctx.fail("{s} 的常驻构建出错：{t}", .{ title, e }),
        };
        const summary = if (std.mem.find(u8, o.text, "Build Summary:")) |at| std.mem.trimEnd(u8, o.text[at..][0 .. std.mem.findScalar(u8, o.text[at..], '\n') orelse (o.text.len - at)], " \r") else "";
        // 这一轮测试是缓存的（编译结果没变）：带上最近一次跑测试的结果
        const tests_note = if (o.ok and std.mem.find(u8, summary, " tests ") == null) if (o.tests) |s| try a.print("（测试没变，上次：{s}）", .{if (std.mem.findScalar(u8, s, ';')) |k| std.mem.trim(u8, s[k + 1 ..], " ") else s}) else "" else "";
        const wtitle = try a.print("{s} · 第 {d} 轮 · {s}{s}{s}{s}", .{ title, o.seq, o.note, if (summary.len > 0) " · " else "", summary, tests_note });
        const parsed = try toolchain.diagnostics.parse(a, o.text);
        const diags = try a.alloc(Diag, parsed.len);
        for (parsed, diags) |p, *d| d.* = .{ .file = p.file, .line = p.line, .col = p.col, .level = @tagName(p.level), .message = p.message, .source = p.source, .notes = p.notes };
        // 测试崩了（panic）：Zig 0.17 的增量编译偶尔编出错的程序（同样的源码一次性构建没事，2026-12-05 实测：崩在未初始化的下标上）。
        // 用一次性构建复核：复核没事就是增量状态坏了，重启这个常驻构建，交复核的结果
        const crashed = !o.ok and diags.len == 0 and (crashedOutput(o.text) or std.mem.find(u8, o.text, "crashed") != null);
        if (crashed) {
            if (zig(ctx, dir, command, false, output)) |again| {
                zig_watch.restart(ctx.gpa, ctx.io, root, args);
                return .{ .title = try a.print("{s} · 常驻增量编译的测试崩了、一次性构建复核没事：增量状态坏了（Zig 0.17 增量编译的问题），已重启常驻构建", .{again.title}), .diags = again.diags };
            } else |e| if (e != error.ToolFailed) return e;
            return ctx.fail("{s} 失败（一次性构建复核也失败）：\n{s}", .{ wtitle, ctx.message });
        }
        if (diags.len == 0 and !o.ok) return ctx.fail("{s} 失败：\n{s}", .{ wtitle, tail(a, try toolchain.diagnostics.generalErrors(a, o.text)) });
        return .{ .title = wtitle, .diags = diags };
    }
    // 构建摘要只要一行（失败时仍会列出失败的步骤）
    const has_summary = for (args) |x| {
        if (std.mem.eql(u8, x, "--summary")) break true;
    } else false;
    const extra: []const []const u8 = if (std.mem.eql(u8, args[0], "build") and !has_summary) &.{ "--summary", "none" } else &.{};
    const argv = try std.mem.concat(a, []const u8, &.{ &.{exe}, args, extra });
    // 一次性构建也限时（从头编译留 20 分钟，再加测试的 timeout_s）：里面跑的测试死循环时不跟着一直等
    const limit_s = @as(i64, output.timeout_s) + 1200;
    const r = procs.captureWithin(a, ctx.io, argv, dir, .{ .duration = .{ .raw = .fromSeconds(limit_s), .clock = .awake } }) catch |e| switch (e) {
        error.Timeout => return ctx.fail("{s}：跑了 {d} 秒还没完，结束了它（测试死循环或慢得异常）", .{ title, limit_s }),
        else => return ctx.fail("运行不了 {s}：{t}", .{ exe, e }),
    };
    const text = try std.mem.concat(a, u8, &.{ r.stderr, "\n", r.stdout });
    const parsed = try toolchain.diagnostics.parse(a, text);
    const diags = try a.alloc(Diag, parsed.len);
    for (parsed, diags) |p, *d| d.* = .{ .file = p.file, .line = p.line, .col = p.col, .level = @tagName(p.level), .message = p.message, .source = p.source, .notes = p.notes };
    if (diags.len == 0 and !r.ok) return ctx.fail("{s} 失败：\n{s}", .{ title, tail(a, try toolchain.diagnostics.generalErrors(a, text)) });
    return .{ .title = title, .diags = diags };
}

/// `zig build test-xxx [-Dtest-filter=…]…`：常驻构建只编译 `build-test-xxx`（不带过滤、带全部测试；一个包一个），
/// 编好后按构建脚本打印的 `zw-ready <测试程序>` 直接跑它、带 `--test-filter=`（tools/test_runner.zig 在运行时过滤）。
/// 原来每种过滤条件是一条不同的命令、一个新的常驻进程，换一次就从头冷编（mech 插件 100～380 秒），好几个常驻进程还会
/// 在每次存盘后一起重编、重跑各自的测试抢 CPU（2026-12-05 实际碰到）。
/// 项目没有 build-test-xxx 步骤、或它不打印 zw-ready 时返回 null，照原来的方式跑整条命令
const ByArtifact = union(enum) {
    done: Checked,
    /// 测试程序崩了：调用方用一次性构建复核（带着常驻构建的参数，复核没事时重启它）
    crashed: struct { title: []const u8, output: []const u8, watch_args: []const []const u8 },
};

fn testByArtifact(ctx: *tool.Ctx, exe: []const u8, root: []const u8, title: []const u8, args: []const []const u8, opts: TestOpts) !?ByArtifact {
    const a = ctx.arena;
    const output = opts.output;
    const timeout_s = opts.timeout_s;
    var filters: std.ArrayList([]const u8) = .empty;
    var wargs: std.ArrayList([]const u8) = .empty;
    try wargs.appendSlice(a, &.{ "build", try a.print("build-{s}", .{args[1]}) });
    for (args[2..]) |x| {
        // 多出来的不带 - 的词会被当成构建步骤：常驻构建报「没有这个步骤」后等文件变化、一直不回（过滤条件里有空格没加引号时碰到，卡了 8 分钟）
        if (x.len > 0 and x[0] != '-') return ctx.fail("{s}：多出来的参数「{s}」。过滤条件里有空格要加引号：\"-Dtest-filter=两个 词\"；一次只跑一个测试步骤", .{ title, x });
        if (std.mem.startsWith(u8, x, "-Dtest-filter=")) try filters.append(a, x["-Dtest-filter=".len..]) else try wargs.append(a, x);
    }
    const o = zig_watch.run(ctx.gpa, a, ctx.io, exe, root, wargs.items) catch |e| switch (e) {
        error.Stuck => return null, // 常驻构建卡住了（已经结束它）：按原来的方式跑
        else => return ctx.fail("{s} 的常驻构建出错：{t}", .{ title, e }),
    };
    const wtitle = try a.print("{s} · 第 {d} 轮 · {s}（只编译 build-{s}，测试程序带过滤直接跑）", .{ title, o.seq, o.note, args[1] });
    if (!o.ok) {
        // 项目没有 build-test-xxx 步骤（0.17 报「no such step」，老版本「no step named」）：结束这个常驻构建，按整条命令跑
        if (std.mem.find(u8, o.text, "no such step") != null or std.mem.find(u8, o.text, "no step named") != null) {
            zig_watch.restart(ctx.gpa, ctx.io, root, wargs.items);
            return null;
        }
        const parsed = try toolchain.diagnostics.parse(a, o.text);
        const diags = try a.alloc(Diag, parsed.len);
        for (parsed, diags) |p, *d| d.* = .{ .file = p.file, .line = p.line, .col = p.col, .level = @tagName(p.level), .message = p.message, .source = p.source, .notes = p.notes };
        if (diags.len == 0) return ctx.fail("{s} 失败：\n{s}", .{ wtitle, tail(a, try toolchain.diagnostics.generalErrors(a, o.text)) });
        return .{ .done = .{ .title = wtitle, .diags = diags } };
    }
    // zw-ready 给的是相对构建根目录的路径（.\.zig-cache\o\…\test.exe）：Windows 起进程时相对路径按父进程的当前目录找，拼成绝对的
    const program = if (o.artifact) |p| (if (std.Io.Dir.path.isAbsolute(p)) p else try std.Io.Dir.path.join(a, &.{ root, p })) else return null;
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(a, program);
    for (filters.items) |f| try argv.append(a, try a.print("--test-filter={s}", .{f}));
    // 测试死循环时不能一直等（掏空的测试卡了 27 分钟没有任何提示：实际碰到）
    const r = procs.captureWithin(a, ctx.io, argv.items, root, .{ .duration = .{ .raw = .fromSeconds(timeout_s), .clock = .awake } }) catch |e| switch (e) {
        error.Timeout => return ctx.fail("{s}：测试程序跑了 {d} 秒还没完，结束了它（多半是死循环或慢得异常；确实要跑更久就加大 timeout_s）", .{ wtitle, timeout_s }),
        else => return ctx.fail("{s}：起不了测试程序 {s}：{t}", .{ wtitle, program, e }),
    };
    const out = try std.mem.concat(a, u8, &.{ r.stderr, if (r.stdout.len > 0) "\n" else "", r.stdout });
    const summary: ?[]const u8 = if (std.mem.find(u8, out, "zw-tests: ")) |at| blk: {
        const rest = out[at + "zw-tests: ".len ..];
        break :blk std.mem.trimEnd(u8, rest[0 .. std.mem.findScalar(u8, rest, '\n') orelse rest.len], " \r");
    } else null;
    var lines = std.mem.splitScalar(u8, out, '\n');
    var list: std.ArrayList([]const u8) = .empty;
    while (lines.next()) |l| try list.append(a, std.mem.trimEnd(u8, l, "\r"));
    // 没有摘要：panic / 段错误才算崩溃（增量编译编出了错的程序，用一次性构建复核）；被结束的（死循环时手动结束、超时）
    // 不复核：复核会把死循环的测试再跑一遍，又卡住（实际碰到）
    const s = summary orelse {
        if (crashedOutput(out)) return .{ .crashed = .{ .title = wtitle, .output = tail(a, list.items), .watch_args = wargs.items } };
        return ctx.fail("{s}：测试程序没跑完就退出了（退出码 {?d}，没有 panic：多半是被结束了）：\n{s}", .{ wtitle, r.code, tail(a, list.items) });
    };
    const none = std.mem.find(u8, s, "; 0 matched") != null;
    // 过了也把慢的、跳过的测试带上（test_runner 打印的 SLOW / SKIP 行）：测试慢到拖累反复改的节奏时要看得见
    var notes: std.ArrayList(u8) = .empty;
    for (list.items) |l| if (std.mem.startsWith(u8, l, "SLOW ") or std.mem.startsWith(u8, l, "SKIP ")) {
        try notes.appendSlice(a, "\n  ");
        try notes.appendSlice(a, l);
    };
    const t2 = try a.print("{s} · {s}{s}{s}", .{ wtitle, s, if (none) "（没有名字含这些过滤条件的测试）" else "", notes.items });
    if (!r.ok) return ctx.fail("{s} 失败：\n{s}", .{ t2, tail(a, list.items) });
    if (output) return .{ .done = .{ .title = try a.print("{s}\n测试程序的输出（末尾）：\n{s}", .{ t2, tail(a, list.items) }), .diags = &.{} } };
    return .{ .done = .{ .title = t2, .diags = &.{} } };
}

/// 输出里有崩溃的迹象（panic、段错误）
fn crashedOutput(text: []const u8) bool {
    return std.mem.find(u8, text, "panic") != null or std.mem.find(u8, text, "Segmentation fault") != null;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "cargo 自己的参数插在 -- 前面" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try insertCargoFlag(a, &.{ "clippy", "--workspace", "--", "-D", "warnings" }, "--message-format=json");
    try testing.expectEqualStrings("clippy --workspace --message-format=json -- -D warnings", try std.mem.join(a, " ", got));
    const got2 = try insertCargoFlag(a, &.{"check"}, "--message-format=json");
    try testing.expectEqualStrings("check --message-format=json", try std.mem.join(a, " ", got2));
}

test "check：真跑 zig ast-check，按文件分组、带源码行" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.write("build.zig", "");
    try f.write("bad.zig", "pub fn main() void {\n    const x = 1;\n}\n");
    const out = call(&f.ctx, .{ .lang = "zig", .command = "ast-check bad.zig" }) catch |e| {
        if (std.mem.find(u8, f.ctx.message, "找不到 zig") != null) return error.SkipZigTest;
        std.debug.print("{s}\n", .{f.ctx.message});
        return e;
    };
    try testing.expect(std.mem.find(u8, out, "1 个错误、0 个警告") != null);
    try testing.expect(std.mem.find(u8, out, "bad.zig\n  2:11 error unused local constant") != null);
    try testing.expect(std.mem.find(u8, out, "│     const x = 1;") != null);
}
