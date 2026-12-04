//! check 的 TypeScript 部分（同 Rust 版 mat 的 check.rs）：TS 7 的 `tsc --noEmit`。
//! 一份配置：`one`；整个 monorepo：`all`——按 pnpm-workspace.yaml（或 package.json 的 workspaces）找到工作区的包，
//! 每个包查它 typecheck 脚本里写的那几份 `tsc -p` 配置，并行跑、合并去重，和仓库自己的 `pnpm -r typecheck` 范围一致；
//! 没有工作区定义时查找到的每个 tsconfig.json。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const tool = @import("../tool.zig");
const procs = @import("../shell/procs.zig");
const walk = @import("../files/walk.zig");
const check = @import("check.zig");
const Diag = check.Diag;
const Checked = check.Checked;
const path = std.Io.Dir.path;

fn readJson(a: Allocator, io: std.Io, file: []const u8) ?Value {
    const text = std.Io.Dir.cwd().readFileAlloc(io, file, a, .limited(4 << 20)) catch return null;
    return std.json.parseFromSliceLeaky(Value, a, text, .{}) catch null;
}

fn isFile(io: std.Io, p: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return st.kind != .directory;
}

fn isDir(io: std.Io, p: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return st.kind == .directory;
}

const Tsc = struct { script: []const u8, version: []const u8 };

/// 一个 typescript 包目录里的 tsc（版本 >= 7 才要）
fn tscIn(a: Allocator, io: std.Io, pkg: []const u8) ?Tsc {
    const json = readJson(a, io, path.join(a, &.{ pkg, "package.json" }) catch return null) orelse return null;
    const version = switch (json) {
        .object => |o| if (o.get("version")) |v| (if (v == .string) v.string else return null) else return null,
        else => return null,
    };
    const major = std.fmt.parseInt(u32, version[0 .. std.mem.findScalar(u8, version, '.') orelse version.len], 10) catch return null;
    const script = path.join(a, &.{ pkg, "bin", "tsc" }) catch return null;
    if (major < 7 or !isFile(io, script)) return null;
    return .{ .script = script, .version = version };
}

/// TS 7 的 tsc：项目里的 node_modules/typescript（往上找），没有就用全局的
fn findTsc(a: Allocator, io: std.Io, dir: []const u8) ?Tsc {
    var d: ?[]const u8 = dir;
    while (d) |cur| : (d = path.dirname(cur)) {
        if (tscIn(a, io, path.join(a, &.{ cur, "node_modules", "typescript" }) catch return null)) |t| return t;
    }
    const r = procs.capture(a, io, &.{ "cmd.exe", "/d", "/s", "/c", "npm root -g" }, null) catch return null;
    return tscIn(a, io, path.join(a, &.{ std.mem.trim(u8, r.stdout, " \r\n"), "typescript" }) catch return null);
}

/// tsc 的一行：`path(line,col): error TS2322: message`
fn parseLine(line: []const u8) ?Diag {
    const close = std.mem.find(u8, line, "): ") orelse return null;
    const head = line[0..close];
    const open = std.mem.findScalarLast(u8, head, '(') orelse return null;
    const comma = std.mem.findScalarPos(u8, head, open, ',') orelse return null;
    const ln = std.fmt.parseInt(u32, head[open + 1 .. comma], 10) catch return null;
    const col = std.fmt.parseInt(u32, head[comma + 1 ..], 10) catch return null;
    const rest = line[close + 3 ..];
    const sp = std.mem.findScalar(u8, rest, ' ') orelse return null;
    const level = rest[0..sp];
    if (!std.mem.eql(u8, level, "error") and !std.mem.eql(u8, level, "warning") and !std.mem.eql(u8, level, "message")) return null;
    const after = rest[sp + 1 ..];
    const colon = std.mem.find(u8, after, ": ") orelse return null;
    const code = after[0..colon];
    if (!std.mem.startsWith(u8, code, "TS")) return null;
    _ = std.fmt.parseInt(u32, code[2..], 10) catch return null;
    if (open == 0) return null;
    return .{ .file = head[0..open], .line = ln, .col = col, .level = level, .code = code, .message = after[colon + 2 ..] };
}

/// 跑一次 tsc（不碰 ctx：并行跑时各用各的 arena）。失败时返回给人看的一句话
const Outcome = union(enum) { ok: Checked, failed: []const u8 };

fn runTsc(a: Allocator, io: std.Io, dir: []const u8, project: []const u8) Outcome {
    const t = findTsc(a, io, dir) orelse return .{ .failed = "找不到 TypeScript 7+：项目里没有，全局也没有（npm i -g typescript@next）" };
    const r = procs.capture(a, io, &.{ "node", t.script, "--noEmit", "--pretty", "false", "-p", project }, dir) catch |e|
        return .{ .failed = a.print("运行不了 node：{t}", .{e}) catch "运行不了 node" };
    const text = std.mem.concat(a, u8, &.{ r.stdout, "\n", r.stderr }) catch return .{ .failed = "内存不够" };
    var diags: std.ArrayList(Diag) = .empty;
    var notes: std.ArrayList([]const u8) = .empty;
    var general: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (parseLine(line)) |parsed| {
            if (diags.items.len > 0) diags.items[diags.items.len - 1].notes = notes.toOwnedSlice(a) catch &.{};
            var d = parsed;
            // 出错的那行源码
            if (std.Io.Dir.cwd().readFileAlloc(io, path.join(a, &.{ dir, d.file }) catch "", a, .limited(16 << 20))) |src| {
                var lines = std.mem.splitScalar(u8, src, '\n');
                var n: u32 = 1;
                while (lines.next()) |l| : (n += 1) if (n == d.line) {
                    d.source = std.mem.trimEnd(u8, l, "\r");
                    break;
                };
            } else |_| {}
            diags.append(a, d) catch break;
        } else if (std.mem.startsWith(u8, line, " ") and std.mem.trim(u8, line, " ").len > 0) {
            // 缩进的行是上一条的补充
            if (diags.items.len > 0 and notes.items.len < 4) notes.append(a, std.mem.trim(u8, line, " ")) catch {};
        } else if (std.mem.trim(u8, line, " ").len > 0) {
            general.append(a, line) catch {};
        }
    }
    if (diags.items.len > 0) diags.items[diags.items.len - 1].notes = notes.toOwnedSlice(a) catch &.{};
    if (diags.items.len == 0 and !r.ok) return .{ .failed = a.print("tsc 失败：\n{s}", .{std.mem.join(a, "\n", general.items) catch ""}) catch "tsc 失败" };
    return .{ .ok = .{ .title = a.print("tsc {s} -p {s}", .{ t.version, project }) catch "tsc", .diags = diags.items } };
}

/// 一份配置
pub fn one(ctx: *tool.Ctx, dir: []const u8, project: []const u8) !Checked {
    return switch (runTsc(ctx.arena, ctx.io, dir, project)) {
        .ok => |c| c,
        .failed => |m| ctx.fail("{s}", .{m}),
    };
}

// ───────────── monorepo ─────────────

/// 工作区里的包：pnpm-workspace.yaml 的 `packages:`，或 package.json 的 `workspaces`（npm、yarn）。没有工作区定义时 null。
/// 和 `pnpm -r` 一致：只算列出来的包，脚手架模板、测试用的小项目这类有 tsconfig 却不装依赖的不算
fn workspacePackages(a: Allocator, io: std.Io, dir: []const u8) !?struct { source: []const u8, packages: []const []const u8 } {
    var patterns: std.ArrayList([]const u8) = .empty;
    var source: []const u8 = "pnpm-workspace.yaml";
    if (std.Io.Dir.cwd().readFileAlloc(io, try path.join(a, &.{ dir, "pnpm-workspace.yaml" }), a, .limited(1 << 20))) |yaml| {
        // 只读 packages: 下面的列表（不引入 YAML 解析器：这一块就是一串 "- 通配符"）
        var in_packages = false;
        var it = std.mem.splitScalar(u8, yaml, '\n');
        while (it.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            const trimmed = std.mem.trim(u8, line, " \t");
            if (line.len > 0 and line[0] != ' ' and line[0] != '\t' and line[0] != '-' and trimmed.len > 0 and trimmed[0] != '#') {
                in_packages = std.mem.startsWith(u8, trimmed, "packages:");
                continue;
            }
            if (in_packages and std.mem.startsWith(u8, trimmed, "- ")) {
                var item = trimmed[2..];
                if (std.mem.find(u8, item, " #")) |i| item = item[0..i];
                try patterns.append(a, std.mem.trim(u8, item, " \t'\""));
            }
        }
    } else |_| {
        const pkg = readJson(a, io, try path.join(a, &.{ dir, "package.json" })) orelse return null;
        const ws = switch (pkg) {
            .object => |o| o.get("workspaces") orelse return null,
            else => return null,
        };
        const list = switch (ws) {
            .array => |l| l.items,
            .object => |o| if (o.get("packages")) |p| (if (p == .array) p.array.items else return null) else return null,
            else => return null,
        };
        for (list) |v| if (v == .string) try patterns.append(a, v.string);
        source = "package.json 的 workspaces";
    }
    const found = try walk.collect(a, io, dir, .{ .include = &.{"**/package.json"}, .exclude = &.{"node_modules"} });
    var packages: std.ArrayList([]const u8) = .empty;
    for (found.files) |f| {
        const rel = path.dirname(f.rel) orelse continue;
        if (std.mem.count(u8, rel, "/") >= 5) continue;
        var included = false;
        var excluded = false;
        for (patterns.items) |p| {
            if (std.mem.startsWith(u8, p, "!")) {
                if (walk.globMatch(std.mem.trimEnd(u8, p[1..], "/"), rel)) excluded = true;
            } else if (walk.globMatch(std.mem.trimEnd(u8, p, "/"), rel)) included = true;
        }
        if (included and !excluded) try packages.append(a, path.dirname(f.path) orelse continue);
    }
    return .{ .source = source, .packages = packages.items };
}

/// 一个包要查哪些 tsconfig：它的 typecheck 脚本里写的 `tsc -p 配置`（一个包可能不止一份，比如另外查模板）；
/// 没有 typecheck 脚本时是 tsconfig.json（有的话）。和仓库自己的 `pnpm -r typecheck` 查的一致
fn packageConfigs(a: Allocator, io: std.Io, pkg: []const u8) ![]const []const u8 {
    var configs: std.ArrayList([]const u8) = .empty;
    const script: ?[]const u8 = if (readJson(a, io, try path.join(a, &.{ pkg, "package.json" }))) |json| blk: {
        const scripts = switch (json) {
            .object => |o| o.get("scripts") orelse break :blk null,
            else => break :blk null,
        };
        const tc = switch (scripts) {
            .object => |o| o.get("typecheck") orelse break :blk null,
            else => break :blk null,
        };
        break :blk if (tc == .string) tc.string else null;
    } else null;
    if (script) |s| {
        var it = std.mem.tokenizeAny(u8, s, " \t");
        while (it.next()) |tok| {
            const value: ?[]const u8 = if (std.mem.eql(u8, tok, "-p") or std.mem.eql(u8, tok, "--project")) it.next() else if (std.mem.startsWith(u8, tok, "--project=")) tok["--project=".len..] else if (std.mem.startsWith(u8, tok, "-p=")) tok[3..] else null;
            const raw = std.mem.trim(u8, value orelse continue, "'\"");
            // 目录就是里面的 tsconfig.json
            const config = if (std.mem.eql(u8, raw, ".") or isDir(io, try path.join(a, &.{ pkg, raw }))) try path.join(a, &.{ raw, "tsconfig.json" }) else raw;
            const norm = try normalize(a, config);
            const dup = for (configs.items) |c| {
                if (std.mem.eql(u8, c, norm)) break true;
            } else false;
            if (!dup) try configs.append(a, norm);
        }
    }
    if (configs.items.len == 0 and isFile(io, try path.join(a, &.{ pkg, "tsconfig.json" }))) try configs.append(a, "tsconfig.json");
    return configs.items;
}

/// 去掉相对路径里的 `.` 和 `..`、统一成 /（只按字面）
fn normalize(a: Allocator, p: []const u8) ![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, p, "/\\");
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..") and parts.items.len > 0 and !std.mem.eql(u8, parts.items[parts.items.len - 1], "..")) {
            _ = parts.pop();
            continue;
        }
        try parts.append(a, part);
    }
    return std.mem.join(a, "/", parts.items);
}

const Job = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    project: []const u8,
    config: []const u8,
    outcome: Outcome = .{ .failed = "没跑" },

    fn run(j: *Job) void {
        j.outcome = runTsc(j.arena.allocator(), j.io, j.project, j.config);
    }
};

/// 整个 monorepo：每个包的每份配置各跑一次 tsc（并行），诊断合在一起、去重（路径改成相对 dir）
pub fn all(ctx: *tool.Ctx, dir: []const u8) !Checked {
    const a = ctx.arena;
    var scope: []const u8 = "没有工作区定义，查找到的每个 tsconfig.json";
    var jobs: std.ArrayList(*Job) = .empty;
    defer for (jobs.items) |j| {
        j.arena.deinit();
        ctx.gpa.destroy(j);
    };
    const add = struct {
        fn f(c: *tool.Ctx, list: *std.ArrayList(*Job), project: []const u8, config: []const u8) !void {
            const j = try c.gpa.create(Job);
            j.* = .{ .arena = .init(c.gpa), .io = c.io, .project = project, .config = config };
            try list.append(c.arena, j);
        }
    }.f;
    if (try workspacePackages(a, ctx.io, dir)) |ws| {
        scope = try a.print("按 {s} 和各包的 typecheck 脚本", .{ws.source});
        for (ws.packages) |p| for (try packageConfigs(a, ctx.io, p)) |c| try add(ctx, &jobs, p, c);
    } else {
        const found = try walk.collect(a, ctx.io, dir, .{ .include = &.{"**/tsconfig.json"}, .exclude = &.{ "node_modules", "dist", "target" } });
        for (found.files) |f| if (std.mem.count(u8, f.rel, "/") < 4) try add(ctx, &jobs, path.dirname(f.path) orelse dir, "tsconfig.json");
    }
    if (jobs.items.len == 0) return ctx.fail("{s} 下面没找到要查的 tsconfig.json（{s}）", .{ ctx.ws.show(a, dir), scope });
    var group: std.Io.Group = .init;
    for (jobs.items) |j| group.async(ctx.io, Job.run, .{j});
    group.await(ctx.io) catch {};

    var diags: std.ArrayList(Diag) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var failed: std.ArrayList([]const u8) = .empty;
    var version: []const u8 = "";
    for (jobs.items) |j| switch (j.outcome) {
        .ok => |c| {
            // 标题是 "tsc 7.0.0 -p x"
            var words = std.mem.splitScalar(u8, c.title, ' ');
            _ = words.next();
            version = try a.dupe(u8, words.next() orelse "");
            for (c.diags) |d| {
                const abs = try path.resolveAlloc(a, &.{ j.project, d.file });
                const rel = check.showFile(ctx, dir, abs);
                // 同一个文件进了几份配置（模板的检查配置也收着组件库源码）：同一条只报一次
                const key = try a.print("{s}:{d}:{d}:{s}", .{ rel, d.line, d.col, d.code });
                if ((try seen.getOrPut(a, key)).found_existing) continue;
                try diags.append(a, try dupeDiag(a, d, abs));
            }
        },
        .failed => |m| {
            var lines = std.mem.splitScalar(u8, m, '\n');
            var short: std.ArrayList(u8) = .empty;
            var n: usize = 0;
            while (lines.next()) |l| : (n += 1) {
                if (n == 3) break;
                if (n > 0) try short.append(a, ' ');
                try short.appendSlice(a, l);
            }
            try failed.append(a, try a.print("{s}/{s}：{s}", .{ check.showFile(ctx, dir, j.project), j.config, short.items }));
        },
    };
    var title = try a.print("tsc {s}，{d} 份配置（{s}）", .{ version, jobs.items.len, scope });
    if (failed.items.len > 0) title = try a.print("{s}（{d} 个没跑成：{s}）", .{ title, failed.items.len, try std.mem.join(a, "；", failed.items) });
    return .{ .title = title, .diags = diags.items };
}

/// 把 job 的 arena 里的诊断搬到调用的 arena（job 的 arena 随后就释放）
fn dupeDiag(a: Allocator, d: Diag, file: []const u8) !Diag {
    const notes = try a.alloc([]const u8, d.notes.len);
    for (d.notes, notes) |n, *o| o.* = try a.dupe(u8, n);
    return .{
        .file = file,
        .line = d.line,
        .col = d.col,
        .level = try a.dupe(u8, d.level),
        .code = try a.dupe(u8, d.code),
        .message = try a.dupe(u8, d.message),
        .source = if (d.source) |s| try a.dupe(u8, s) else null,
        .notes = notes,
    };
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "tsc 的一行：路径里有括号也认" {
    const d = parseLine("src/a (1).ts(12,5): error TS2322: Type 'string' is not assignable to type 'number'.").?;
    try testing.expectEqualStrings("src/a (1).ts", d.file);
    try testing.expectEqual(@as(u32, 12), d.line);
    try testing.expectEqual(@as(u32, 5), d.col);
    try testing.expectEqualStrings("TS2322", d.code);
    try testing.expectEqualStrings("Type 'string' is not assignable to type 'number'.", d.message);
    try testing.expect(parseLine("Found 2 errors.") == null);
}

test "工作区的包和它们 typecheck 脚本里的配置" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const a = f.ctx.arena;
    try f.write("pnpm-workspace.yaml", "# 注释\npackages:\n  - packages/core\n  - 'apps/*'\n  - '!apps/skip'\n\ncatalog:\n  vue: 3.5.0\n");
    for ([_][]const u8{ "packages/core", "packages/core/template", "apps/web", "apps/skip", "tests/app" }) |p| {
        try f.write(try path.join(a, &.{ p, "package.json" }), "{}");
        try f.write(try path.join(a, &.{ p, "tsconfig.json" }), "{}");
    }
    try f.write("packages/core/package.json", "{\"scripts\":{\"typecheck\":\"tsc -p . --incremental && tsc -p tsconfig.template.json\"}}");
    const ws = (try workspacePackages(a, testing.io, f.ctx.ws.root)).?;
    try testing.expectEqualStrings("pnpm-workspace.yaml", ws.source);
    // 只认列出来的：模板、测试用的应用、排除的都不算（walk 的结果按路径排好序）
    try testing.expectEqual(@as(usize, 2), ws.packages.len);
    try testing.expect(std.mem.endsWith(u8, ws.packages[0], "apps\\web"));
    try testing.expect(std.mem.endsWith(u8, ws.packages[1], "packages\\core"));
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "tsconfig.json", "tsconfig.template.json" }), try packageConfigs(a, testing.io, ws.packages[1]));
    try testing.expectEqualDeep(@as([]const []const u8, &.{"tsconfig.json"}), try packageConfigs(a, testing.io, ws.packages[0]));
    try testing.expectEqualStrings("c/d.ts", try normalize(a, "a/b/../../c/./d.ts"));
}
