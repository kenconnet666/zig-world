//! lint：格式与 lint（同 Rust 版 mat 的 lint.rs）。对改动过的文件（默认 git 里改了、暂存了、新建的）跑项目自己装的
//! prettier、oxlint / eslint，有 Rust 文件时跑 cargo fmt，有 Zig 文件时跑 zig fmt --ast-check；fix 时顺便改好。
//! 结果只列有问题的文件和诊断。
//!
//! 直接用 node 调项目 node_modules 里各工具的入口脚本，不经 `pnpm exec` / `npx`：Windows 上它们是 .cmd，
//! 一组文件名会被拼成一个参数（Rust 版实际踩过），也省掉每次一秒的包管理器启动。
//!
//! IDE 开着、文件改了没保存时（磁盘上是旧内容）：Zig 文件拿编辑器里的内容查，fix 时改好的内容经 IDE 写回（能撤销）；
//! 别的工具只认磁盘上的文件（prettier / eslint 的配置按文件位置找），按磁盘查并说明，fix 时不动这些文件，免得覆盖没保存的改动。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const tool = @import("../tool.zig");
const procs = @import("../shell/procs.zig");
const text_mod = @import("../files/text.zig");
const workspace = @import("../workspace.zig");
const toolchain = @import("devtools").toolchain;
const path = std.Io.Dir.path;

pub const Args = struct {
    path: ?[]const u8 = null,
    files: []const []const u8 = &.{},
    since: ?[]const u8 = null,
    fix: bool = false,

    pub const docs = .{
        .path = "Repository or package directory (relative to the project root or absolute). Default: project root.",
        .files = "Files to check (relative to `path`). Default: files changed in git (modified, staged, untracked).",
        .since = "With no `files`: compare against this git ref instead of the working tree's changes, e.g. \"HEAD~3\" or \"origin/main\".",
        .fix = "Fix what can be fixed: prettier --write, oxlint/eslint --fix, cargo fmt, zig fmt. Default false (only report).",
    };
};

pub const definition = tool.define(.{
    .name = "lint",
    .title = "格式和 lint",
    .description = "Format and lint check of changed files (git: modified, staged, untracked; or `since` a ref; or given `files`) with the project's own prettier, oxlint/eslint, cargo fmt and zig fmt --ast-check; `fix: true` fixes them.",
}, Args, call);

/// 能交给 lint 工具的扩展名（prettier 用 --ignore-unknown 自己挑）
const lint_exts = [_][]const u8{ "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "vue" };

fn extIs(file: []const u8, exts: []const []const u8) bool {
    const ext = path.extension(file);
    if (ext.len < 2) return false;
    for (exts) |e| if (std.ascii.eqlIgnoreCase(ext[1..], e)) return true;
    return false;
}

/// 文件开在 IDE 里、改了没保存时编辑器里的内容（见 files/text.zig 的 overlay）
fn editorText(p: []const u8) ?[]const u8 {
    const o = text_mod.overlay orelse return null;
    return o.read(o.ctx, p);
}

const Shadow = struct { real: []const u8, copy: []const u8 };

/// IDE 里没保存的文件：把编辑器里的内容复制到 <root>/.zig-cache/mat-lint 下（zig fmt 不看配置，换个位置结果一样），
/// files 里换成副本；调用方查完删掉副本
fn shadowUnsaved(a: Allocator, io: std.Io, root: []const u8, files: [][]const u8) ![]const Shadow {
    var out: std.ArrayList(Shadow) = .empty;
    const stamp: u64 = @truncate(@as(u96, @bitCast(std.Io.Clock.awake.now(io).nanoseconds)));
    for (files, 0..) |*f, n| if (editorText(f.*)) |bytes| {
        const dir = try path.join(a, &.{ root, ".zig-cache", "mat-lint" });
        try std.Io.Dir.cwd().createDirPath(io, dir);
        const copy = try path.join(a, &.{ dir, try a.print("{x}-{d}-{s}", .{ stamp, n, path.basename(f.*) }) });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = copy, .data = bytes });
        try out.append(a, .{ .real = f.*, .copy = copy });
        f.* = copy;
    };
    return out.items;
}

/// 结果里副本的路径换回原文件
fn original(shadows: []const Shadow, p: []const u8) []const u8 {
    for (shadows) |s| if (workspace.samePath(s.copy, p)) return s.real;
    return p;
}

fn isFile(io: std.Io, p: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return st.kind != .directory;
}

fn secsSince(io: std.Io, t0: std.Io.Timestamp) f64 {
    return @as(f64, @floatFromInt(t0.untilNow(io, .awake).nanoseconds)) / std.time.ns_per_s;
}

/// 给人看的路径：在仓库根目录下的写相对它（/），否则交给工作区
const Shower = struct {
    ctx: *tool.Ctx,
    root: []const u8,

    fn show(s: Shower, p: []const u8) []const u8 {
        const a = s.ctx.arena;
        const abs = path.resolveAlloc(a, &.{ s.root, p }) catch return p;
        const r = std.mem.trimEnd(u8, s.root, "\\/");
        if (abs.len > r.len + 1 and std.ascii.eqlIgnoreCase(abs[0..r.len], r) and (abs[r.len] == '\\' or abs[r.len] == '/')) {
            const out = a.dupe(u8, abs[r.len + 1 ..]) catch return abs;
            std.mem.replaceScalar(u8, out, '\\', '/');
            return out;
        }
        return s.ctx.ws.show(a, abs);
    }
};

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const io = ctx.io;
    const dir = if (args.path) |p| try ctx.ws.resolve(a, p) else ctx.ws.root;
    const root = gitRoot(a, io, dir) orelse dir;
    var files: std.ArrayList([]const u8) = .empty;
    if (args.files.len == 0) {
        var git_error: []const u8 = "";
        const changed = changedFiles(a, io, root, args.since, &git_error) catch |e| return ctx.fail("{s}", .{if (e == error.GitFailed) git_error else @errorName(e)});
        for (changed) |f| if (under(dir, f)) try files.append(a, f);
    } else for (args.files) |f| try files.append(a, try path.resolveAlloc(a, &.{ dir, f }));
    var existing: std.ArrayList([]const u8) = .empty;
    for (files.items) |f| if (isFile(io, f)) try existing.append(a, f);
    if (existing.items.len == 0) return ctx.print("没有要查的文件（{s}）", .{if (args.files.len == 0) "git 里没有改动" else "给的文件都不存在"});
    const sh: Shower = .{ .ctx = ctx, .root = root };
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "{d} 个文件{s}\n", .{ existing.items.len, if (args.fix) "（fix：能改的已改）" else "" });
    // IDE 里没保存的非 Zig 文件：按磁盘查；fix 时从列表里拿掉
    var unsaved: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < existing.items.len) {
        const f = existing.items[i];
        if (!extIs(f, &.{ "zig", "zon" }) and editorText(f) != null) {
            try unsaved.append(a, f);
            if (args.fix) {
                _ = existing.orderedRemove(i);
                continue;
            }
        }
        i += 1;
    }
    if (unsaved.items.len > 0) {
        try out.print(a, "IDE 里有 {d} 个文件没保存，{s}：\n", .{ unsaved.items.len, if (args.fix) "没去改（先在 IDE 里保存）" else "下面按磁盘上的内容查" });
        for (unsaved.items) |f| try out.print(a, "  {s}\n", .{sh.show(f)});
    }
    var ran = false;

    // prettier
    if (nodeTool(a, io, dir, "prettier", &.{ "bin/prettier.cjs", "bin-prettier.js" })) |prettier| {
        ran = true;
        const t0 = std.Io.Clock.awake.now(io);
        const argv = try std.mem.concat(a, []const u8, &.{ &.{ "node", prettier, if (args.fix) "--write" else "--list-different", "--ignore-unknown" }, existing.items });
        const r = procs.capture(a, io, argv, root) catch |e| return ctx.fail("运行不了 prettier：{t}", .{e});
        var listed: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, r.stdout, '\n');
        while (it.next()) |l| {
            const t = std.mem.trim(u8, l, " \t\r");
            if (t.len > 0) try listed.append(a, t);
        }
        try out.print(a, "\n## prettier（{d:.1} 秒）：", .{secsSince(io, t0)});
        if (args.fix) {
            // --write 把每个文件都列一遍，后面带 "(unchanged)" 的是没改的
            var changed: std.ArrayList([]const u8) = .empty;
            for (listed.items) |l| if (std.mem.find(u8, l, "(unchanged)") == null) try changed.append(a, l);
            if (changed.items.len == 0) try out.appendSlice(a, "格式都对\n") else try out.print(a, "改了 {d} 个\n", .{changed.items.len});
            for (changed.items) |l| try out.print(a, "  {s}\n", .{l[0 .. std.mem.findAny(u8, l, " \t") orelse l.len]});
        } else if (listed.items.len == 0 and r.ok) {
            try out.appendSlice(a, "格式都对\n");
        } else {
            try out.print(a, "{d} 个文件格式不对（fix: true 改好）\n", .{listed.items.len});
            for (listed.items) |l| try out.print(a, "  {s}\n", .{l});
        }
        try stderrLines(a, &out, r.stderr);
    }

    // oxlint，没有时 eslint
    var scripts: std.ArrayList([]const u8) = .empty;
    for (existing.items) |f| if (extIs(f, &lint_exts)) try scripts.append(a, f);
    if (scripts.items.len > 0) {
        const linter: ?struct { name: []const u8, script: []const u8 } = if (nodeTool(a, io, dir, "oxlint", &.{"bin/oxlint"})) |s| .{ .name = "oxlint", .script = s } else if (nodeTool(a, io, dir, "eslint", &.{"bin/eslint.js"})) |s| .{ .name = "eslint", .script = s } else null;
        if (linter) |l| {
            ran = true;
            const t0 = std.Io.Clock.awake.now(io);
            const fix: []const []const u8 = if (args.fix) &.{"--fix"} else &.{};
            const argv = try std.mem.concat(a, []const u8, &.{ &.{ "node", l.script, "--format", "unix" }, fix, scripts.items });
            const r = procs.capture(a, io, argv, root) catch |e| return ctx.fail("运行不了 {s}：{t}", .{ l.name, e });
            try reportUnix(a, &out, l.name, secsSince(io, t0), r, sh);
        }
    }

    // Rust：cargo fmt（rustfmt 单个文件不知道 edition，也会顺着 mod 改到子模块，所以按 crate 查）。
    // 只报改过的文件；fix 只在要改的全是改过的文件时才改——这个 crate 原来就没按 rustfmt 排版时，不去动别人没碰的文件
    var has_rs = false;
    for (existing.items) |f| if (extIs(f, &.{"rs"})) {
        has_rs = true;
    };
    if (has_rs) if (nearest(a, io, dir, "Cargo.toml")) |crate_dir| {
        ran = true;
        try cargoFmt(ctx, &out, crate_dir, existing.items, args.fix, sh);
    };

    // Zig：zig fmt（按文件，fix 时改好）加 --ast-check（没用的变量、语法错误这类不用编译就查得出的）
    var zig_files: std.ArrayList([]const u8) = .empty;
    for (existing.items) |f| if (extIs(f, &.{ "zig", "zon" })) try zig_files.append(a, f);
    if (zig_files.items.len > 0) {
        ran = true;
        const t0 = std.Io.Clock.awake.now(io);
        const zig = toolchain.locate.zigExe(a, io, dir) catch return ctx.fail("找不到 zig：没有 MAT_ZIG，PATH 里没有，%LOCALAPPDATA%\\zig 下也没有", .{});
        const shadows = try shadowUnsaved(a, io, root, zig_files.items);
        defer for (shadows) |s| std.Io.Dir.cwd().deleteFile(io, s.copy) catch {};
        const check: []const []const u8 = if (args.fix) &.{} else &.{"--check"};
        const argv = try std.mem.concat(a, []const u8, &.{ &.{ zig, "fmt", "--ast-check" }, check, zig_files.items });
        const r = procs.capture(a, io, argv, root) catch |e| return ctx.fail("运行不了 {s}：{t}", .{ zig, e });
        var listed: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, r.stdout, '\n');
        while (it.next()) |l| {
            const t = std.mem.trim(u8, l, " \t\r");
            if (t.len == 0) continue;
            try listed.append(a, sh.show(original(shadows, t)));
            // 副本改好了格式：经 IDE 写回原文件（编辑器里当一步修改）
            if (args.fix) for (shadows) |s| if (workspace.samePath(s.copy, t)) {
                const bytes = std.Io.Dir.cwd().readFileAlloc(io, s.copy, a, .limited(text_mod.max_file)) catch continue;
                text_mod.writeAtomic(a, io, s.real, &.{bytes}) catch {};
            };
        }
        const diags = try toolchain.diagnostics.parse(a, r.stderr);
        for (diags) |*d| d.file = original(shadows, d.file);
        if (shadows.len > 0) try out.print(a, "\n（{d} 个 Zig 文件 IDE 里没保存，查的是编辑器里的内容）", .{shadows.len});
        try out.print(a, "\n## zig fmt（{d:.1} 秒）：", .{secsSince(io, t0)});
        if (diags.len == 0 and listed.items.len == 0) {
            try out.appendSlice(a, "格式都对，没有语法问题\n");
        } else {
            if (listed.items.len > 0) {
                try out.print(a, "{d} 个文件{s}\n", .{ listed.items.len, if (args.fix) "改好了格式" else "格式不对（fix: true 改好）" });
                for (listed.items) |l| try out.print(a, "  {s}\n", .{l});
            }
            if (diags.len > 0) {
                try out.print(a, "{d} 个语法问题\n", .{diags.len});
                for (diags) |d| try out.print(a, "  {s}:{d}:{d} {s}\n", .{ sh.show(d.file), d.line, d.col, d.message });
            }
        }
    }
    if (!ran) try out.appendSlice(a, "这里没有装 prettier、oxlint、eslint，也不是 Rust 或 Zig 项目：没有可跑的工具\n");
    return out.items;
}

fn cargoFmt(ctx: *tool.Ctx, out: *std.ArrayList(u8), crate_dir: []const u8, files: []const []const u8, fix: bool, sh: Shower) !void {
    const a = ctx.arena;
    const t0 = std.Io.Clock.awake.now(ctx.io);
    const r = procs.capture(a, ctx.io, &.{ "cargo", "fmt", "--", "--check", "-l" }, crate_dir) catch |e| return ctx.fail("运行不了 cargo fmt：{t}", .{e});
    // cargo fmt 报的是 \\?\C:\… 的长路径；比较时去掉前缀、统一斜杠和大小写
    var mine: std.ArrayList([]const u8) = .empty;
    var others: usize = 0;
    var it = std.mem.splitScalar(u8, r.stdout, '\n');
    while (it.next()) |l| {
        var p = std.mem.trim(u8, l, " \t\r");
        if (!std.mem.endsWith(u8, p, ".rs")) continue;
        if (std.mem.startsWith(u8, p, "\\\\?\\")) p = p[4..];
        const changed = for (files) |f| {
            if (samePath(f, p)) break true;
        } else false;
        if (changed) try mine.append(a, p) else others += 1;
    }
    var fixed = false;
    if (fix and mine.items.len > 0 and others == 0) {
        _ = procs.capture(a, ctx.io, &.{ "cargo", "fmt" }, crate_dir) catch |e| return ctx.fail("运行不了 cargo fmt：{t}", .{e});
        fixed = true;
    }
    try out.print(a, "\n## cargo fmt（{d:.1} 秒）：", .{secsSince(ctx.io, t0)});
    if (mine.items.len == 0) {
        try out.appendSlice(a, "改过的文件格式都对\n");
    } else if (fixed) {
        try out.print(a, "改好了 {d} 个\n", .{mine.items.len});
    } else {
        try out.print(a, "{d} 个改过的文件格式不对{s}\n", .{ mine.items.len, if (fix) "" else "（fix: true 改好）" });
    }
    if (!fixed) for (mine.items) |p| try out.print(a, "  {s}\n", .{sh.show(p)});
    if (others > 0) try out.print(a, "  另有 {d} 个没改过的文件也不合 rustfmt：这个 crate 原来就没按它排版{s}\n", .{ others, if (fix and mine.items.len > 0) "，所以没改（cargo fmt 会连它们一起改）" else "" });
}

fn samePath(x: []const u8, y: []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |cx, cy| {
        const nx = if (cx == '/') '\\' else std.ascii.toLower(cx);
        const ny = if (cy == '/') '\\' else std.ascii.toLower(cy);
        if (nx != ny) return false;
    }
    return true;
}

fn under(dir: []const u8, p: []const u8) bool {
    const d = std.mem.trimEnd(u8, dir, "\\/");
    return p.len > d.len and samePath(d, p[0..d.len]) and (p[d.len] == '\\' or p[d.len] == '/');
}

/// `file:line:col: message [rule]` 一行一条：按文件分组，路径写短
fn reportUnix(a: Allocator, out: *std.ArrayList(u8), name: []const u8, secs: f64, r: procs.Captured, sh: Shower) !void {
    const Group = struct { file: []const u8, items: std.ArrayList([]const u8) = .empty };
    var groups: std.ArrayList(Group) = .empty;
    var total: usize = 0;
    var it = std.mem.splitScalar(u8, r.stdout, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        // 从 ": " 往前取 行:列（路径里有盘符的冒号）
        const mark = std.mem.find(u8, line, ": ") orelse continue;
        const head = line[0..mark];
        const c2 = std.mem.findScalarLast(u8, head, ':') orelse continue;
        const c1 = std.mem.findScalarLast(u8, head[0..c2], ':') orelse continue;
        _ = std.fmt.parseInt(u32, head[c1 + 1 .. c2], 10) catch continue;
        _ = std.fmt.parseInt(u32, head[c2 + 1 ..], 10) catch continue;
        const file = sh.show(head[0..c1]);
        const item = try a.print("{s}:{s} {s}", .{ head[c1 + 1 .. c2], head[c2 + 1 ..], line[mark + 2 ..] });
        total += 1;
        const g = for (groups.items) |*g| {
            if (std.mem.eql(u8, g.file, file)) break g;
        } else blk: {
            try groups.append(a, .{ .file = file });
            break :blk &groups.items[groups.items.len - 1];
        };
        try g.items.append(a, item);
    }
    try out.print(a, "\n## {s}（{d:.1} 秒）：", .{ name, secs });
    if (total == 0 and r.ok) {
        try out.appendSlice(a, "没有问题\n");
    } else {
        try out.print(a, "{d} 条\n", .{total});
        for (groups.items) |g| {
            try out.print(a, "{s}\n", .{g.file});
            for (g.items.items) |i| try out.print(a, "  {s}\n", .{i});
        }
    }
    try stderrLines(a, out, r.stderr);
}

fn stderrLines(a: Allocator, out: *std.ArrayList(u8), bytes: []const u8) !void {
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |l| {
        const t = std.mem.trim(u8, l, " \t\r");
        if (t.len == 0 or std.mem.startsWith(u8, t, "Checking formatting") or std.mem.find(u8, t, "Code style issues") != null) continue;
        try out.print(a, "  ! {s}\n", .{t});
        n += 1;
        if (n == 10) break;
    }
}

/// 从 dir 往上找到含 name 的目录
fn nearest(a: Allocator, io: std.Io, dir: []const u8, name: []const u8) ?[]const u8 {
    var d: ?[]const u8 = dir;
    while (d) |cur| : (d = path.dirname(cur)) {
        if (isFile(io, path.join(a, &.{ cur, name }) catch return null)) return cur;
    }
    return null;
}

/// 项目里装的某个 node 工具的入口脚本：往上找 node_modules/<name>，先看 package.json 的 bin，再试常见路径
fn nodeTool(a: Allocator, io: std.Io, dir: []const u8, name: []const u8, fallbacks: []const []const u8) ?[]const u8 {
    var d: ?[]const u8 = dir;
    while (d) |cur| : (d = path.dirname(cur)) {
        const pkg = path.join(a, &.{ cur, "node_modules", name }) catch return null;
        const st = std.Io.Dir.cwd().statFile(io, pkg, .{}) catch continue;
        if (st.kind != .directory) continue;
        if (std.Io.Dir.cwd().readFileAlloc(io, path.join(a, &.{ pkg, "package.json" }) catch return null, a, .limited(1 << 20))) |text| {
            if (std.json.parseFromSliceLeaky(Value, a, text, .{})) |json| {
                const bin: ?[]const u8 = switch (json) {
                    .object => |o| if (o.get("bin")) |b| switch (b) {
                        .string => |s| s,
                        .object => |m| if (m.get(name)) |v| (if (v == .string) v.string else null) else null,
                        else => null,
                    } else null,
                    else => null,
                };
                if (bin) |b| {
                    const p = path.join(a, &.{ pkg, b }) catch return null;
                    if (isFile(io, p)) return p;
                }
            } else |_| {}
        } else |_| {}
        for (fallbacks) |f| {
            const p = path.join(a, &.{ pkg, f }) catch return null;
            if (isFile(io, p)) return p;
        }
        return null;
    }
    return null;
}

fn gitRoot(a: Allocator, io: std.Io, dir: []const u8) ?[]const u8 {
    const r = procs.capture(a, io, &.{ "git", "rev-parse", "--show-toplevel" }, dir) catch return null;
    if (!r.ok) return null;
    const out = a.dupe(u8, std.mem.trim(u8, r.stdout, " \r\n")) catch return null;
    std.mem.replaceScalar(u8, out, '/', '\\');
    return out;
}

/// git 里改动过的文件（绝对路径，排好序）：工作区的改动、暂存的、新建的（不含删除的）；给了 since 时是和它比改了的。
/// git 报错时返回 error.GitFailed，说明写进 git_error
fn changedFiles(a: Allocator, io: std.Io, root: []const u8, since: ?[]const u8, git_error: *[]const u8) ![]const []const u8 {
    var files: std.ArrayList([]const u8) = .empty;
    if (since) |ref| {
        const r = try procs.capture(a, io, &.{ "git", "diff", "--name-only", "--diff-filter=d", ref }, root);
        if (!r.ok) {
            git_error.* = try a.print("git diff {s} 失败：{s}", .{ ref, std.mem.trim(u8, r.stderr, " \r\n") });
            return error.GitFailed;
        }
        var it = std.mem.splitScalar(u8, r.stdout, '\n');
        while (it.next()) |l| {
            const t = std.mem.trim(u8, l, " \r");
            if (t.len > 0) try files.append(a, try joinWin(a, root, t));
        }
    } else {
        // -z：路径不加引号；改名的条目后面跟着旧名，跳过
        const r = try procs.capture(a, io, &.{ "git", "status", "--porcelain", "-z", "--untracked-files=all" }, root);
        if (!r.ok) {
            git_error.* = try a.print("git status 失败：{s}", .{std.mem.trim(u8, r.stderr, " \r\n")});
            return error.GitFailed;
        }
        var it = std.mem.tokenizeScalar(u8, r.stdout, 0);
        while (it.next()) |entry| {
            if (entry.len < 4) continue;
            const status = entry[0..2];
            if (status[0] == 'R' or status[0] == 'C') _ = it.next();
            if (std.mem.findScalar(u8, status, 'D') == null) try files.append(a, try joinWin(a, root, entry[3..]));
        }
    }
    std.mem.sort([]const u8, files.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.lt);
    var n: usize = 0;
    for (files.items) |f| {
        if (n > 0 and std.mem.eql(u8, files.items[n - 1], f)) continue;
        files.items[n] = f;
        n += 1;
    }
    return files.items[0..n];
}

fn joinWin(a: Allocator, root: []const u8, rel: []const u8) ![]const u8 {
    const p = try path.join(a, &.{ root, rel });
    std.mem.replaceScalar(u8, p, '/', '\\');
    return p;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "git 里改动过的文件：改了的、新建的（带空格），删掉的不算" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const a = f.ctx.arena;
    const io = testing.io;
    const root = f.ctx.ws.root;
    const git = struct {
        fn run(al: Allocator, d: []const u8, argv: []const []const u8) !void {
            const full = try std.mem.concat(al, []const u8, &.{ &.{ "git", "-c", "user.email=t@example.com", "-c", "user.name=t" }, argv });
            const r = try procs.capture(al, testing.io, full, d);
            if (!r.ok) return error.GitFailed;
        }
    }.run;
    git(a, root, &.{ "init", "-q" }) catch return error.SkipZigTest;
    try f.write("a.ts", "1\n");
    try f.write("gone.ts", "1\n");
    try git(a, root, &.{ "add", "." });
    try git(a, root, &.{ "commit", "-qm", "init" });
    try f.write("a.ts", "2\n");
    try f.write("new file.ts", "3\n");
    try f.tmp.dir.deleteFile(io, "gone.ts");
    const r = gitRoot(a, io, root).?;
    var err: []const u8 = "";
    const files = try changedFiles(a, io, r, null, &err);
    try testing.expectEqual(@as(usize, 2), files.len);
    try testing.expectEqualStrings("a.ts", path.basename(files[0]));
    try testing.expectEqualStrings("new file.ts", path.basename(files[1]));
}

test "lint：zig fmt 查出格式不对和语法问题" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.write("build.zig", "");
    try f.write("ugly.zig", "pub fn main() void {\n    const x = 1;\n}\n");
    try f.write("bad_fmt.zig", "pub fn  main() void {}\n");
    const out = call(&f.ctx, .{ .files = &.{ "ugly.zig", "bad_fmt.zig" } }) catch |e| {
        if (std.mem.find(u8, f.ctx.message, "找不到 zig") != null) return error.SkipZigTest;
        std.debug.print("{s}\n", .{f.ctx.message});
        return e;
    };
    try testing.expect(std.mem.find(u8, out, "## zig fmt") != null);
    try testing.expect(std.mem.find(u8, out, "1 个语法问题") != null);
    try testing.expect(std.mem.find(u8, out, "unused local constant") != null);
}

test "lint：IDE 里没保存的 Zig 文件查编辑器里的内容，fix 经 IDE 写回" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.write("build.zig", "");
    try f.write("a.zig", "pub fn main() void {}\n"); // 磁盘上格式是对的
    const Fake = struct {
        written: ?[]const u8 = null,
        fn read(_: *anyopaque, p: []const u8) ?[]const u8 {
            return if (std.mem.endsWith(u8, p, "a.zig")) "pub fn  main() void {}\n" else null;
        }
        fn write(ctx: *anyopaque, al: Allocator, p: []const u8, bytes: []const u8) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (!std.mem.endsWith(u8, p, "a.zig")) return false;
            self.written = al.dupe(u8, bytes) catch return false;
            return true;
        }
    };
    var fake: Fake = .{};
    text_mod.overlay = .{ .ctx = &fake, .read = Fake.read, .write = Fake.write };
    defer text_mod.overlay = null;
    const out = call(&f.ctx, .{ .files = &.{"a.zig"}, .fix = true }) catch |e| {
        if (std.mem.find(u8, f.ctx.message, "找不到 zig") != null) return error.SkipZigTest;
        return e;
    };
    try testing.expect(std.mem.find(u8, out, "查的是编辑器里的内容") != null);
    try testing.expect(std.mem.find(u8, out, "a.zig") != null);
    try testing.expect(std.mem.find(u8, out, "mat-lint") == null); // 结果里是原文件，不是副本
    try testing.expectEqualStrings("pub fn main() void {}\n", fake.written.?);
}
