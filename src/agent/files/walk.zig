//! 遍历工作区的文件（search、edit_many 的 glob 路径、duplicates 共用，同 Rust 版 mat 用的 ignore 库的常用行为）：
//! 遵守各层目录的 .gitignore（`!` 取反、结尾 `/` 只认目录、开头或中间有 `/` 的按目录锚定、`**`），跳过 .git；
//! include / exclude 是相对起点目录的 glob（`**/*.zig`、`src/{a,b}/*.ts`；不带 `/` 的模式在任意深度按名字匹配）。
//! 结果按路径排序（输出稳定）。
const std = @import("std");
const Allocator = std.mem.Allocator;

// ───────────── glob ─────────────

/// glob 匹配：`*` 不跨 `/`，`**` 跨任意层（`**/` 也能匹配零层），`?` 一个字符，`[abc]` / `[a-z]` / `[!x]`，`{a,b}` 几选一。
/// 路径分隔符统一用 `/`；ASCII 不分大小写（Windows 的文件名不分大小写）
pub fn globMatch(pattern: []const u8, name: []const u8) bool {
    // {a,b}：展开成几个模式分别试（嵌套的也行）
    if (std.mem.findScalar(u8, pattern, '{')) |open| {
        var depth: usize = 0;
        var close: ?usize = null;
        for (pattern[open..], open..) |c, i| {
            if (c == '{') depth += 1;
            if (c == '}') {
                depth -= 1;
                if (depth == 0) {
                    close = i;
                    break;
                }
            }
        }
        if (close) |cl| {
            var buf: [1024]u8 = undefined;
            var start = open + 1;
            depth = 0;
            var i = open + 1;
            while (i <= cl) : (i += 1) {
                const c = pattern[i];
                if (c == '{') depth += 1;
                if (c == '}' and depth > 0) {
                    depth -= 1;
                    continue;
                }
                if ((c == ',' and depth == 0) or i == cl) {
                    const alt = pattern[start..i];
                    var fba: std.heap.FixedBufferAllocator = .init(&buf);
                    const joined = std.mem.concat(fba.allocator(), u8, &.{ pattern[0..open], alt, pattern[cl + 1 ..] }) catch return false;
                    if (globMatch(joined, name)) return true;
                    start = i + 1;
                }
            }
            return false;
        }
    }
    return matchAt(pattern, name);
}

fn matchAt(p: []const u8, s: []const u8) bool {
    var pi: usize = 0;
    var si: usize = 0;
    // 回溯点：上一个 * 的位置（不跨 /）
    var star_p: ?usize = null;
    var star_s: usize = 0;
    while (si < s.len or pi < p.len) {
        if (pi < p.len) {
            const c = p[pi];
            if (c == '*' and pi + 1 < p.len and p[pi + 1] == '*') {
                // **：跨任意层；后面跟 / 时也能是零层
                var rest = p[pi + 2 ..];
                if (rest.len > 0 and rest[0] == '/') rest = rest[1..];
                if (rest.len == 0) return true;
                var k = si;
                while (k <= s.len) : (k += 1) {
                    if ((k == si or s[k - 1] == '/') and matchAt(rest, s[k..])) return true;
                }
                return false;
            }
            if (c == '*') {
                star_p = pi;
                star_s = si;
                pi += 1;
                continue;
            }
            if (si < s.len) {
                if (c == '?' and s[si] != '/') {
                    pi += 1;
                    si += 1;
                    continue;
                }
                if (c == '[') if (classMatch(p[pi..], s[si])) |len| {
                    pi += len;
                    si += 1;
                    continue;
                };
                if (c != '[' and c != '?' and (std.ascii.toLower(c) == std.ascii.toLower(s[si]) or (c == '/' and s[si] == '\\'))) {
                    pi += 1;
                    si += 1;
                    continue;
                }
            }
        }
        // 对不上：退回上一个 *，让它多吃一个字符（不吃 /）
        if (star_p) |sp| if (star_s < s.len and s[star_s] != '/') {
            star_s += 1;
            si = star_s;
            pi = sp + 1;
            continue;
        };
        return false;
    }
    return true;
}

/// [abc] / [a-z] / [!x]：对上了返回这一段的长度
fn classMatch(p: []const u8, c: u8) ?usize {
    const close = std.mem.findScalarPos(u8, p, 1, ']') orelse return null;
    var body = p[1..close];
    var negate = false;
    if (body.len > 0 and (body[0] == '!' or body[0] == '^')) {
        negate = true;
        body = body[1..];
    }
    var hit = false;
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        if (i + 2 < body.len and body[i + 1] == '-') {
            if (c >= body[i] and c <= body[i + 2]) hit = true;
            i += 2;
        } else if (std.ascii.toLower(body[i]) == std.ascii.toLower(c)) hit = true;
    }
    return if (hit != negate) close + 1 else null;
}

/// 按用户写的模式匹配相对路径：不带 `/` 的模式在任意深度按名字匹配（`*.zig`、`.test`），带 `/` 的按整个相对路径
pub fn patternMatch(pattern: []const u8, rel: []const u8) bool {
    if (std.mem.findAny(u8, pattern, "/\\") == null) {
        const base = rel[if (std.mem.findScalarLast(u8, rel, '/')) |i| i + 1 else 0..];
        if (globMatch(pattern, base)) return true;
        // 不带通配符的名字也匹配中间的目录（`node_modules`、`.test`）
        if (std.mem.findAny(u8, pattern, "*?[{") == null) {
            var it = std.mem.splitScalar(u8, rel, '/');
            while (it.next()) |part| if (std.ascii.eqlIgnoreCase(part, pattern)) return true;
        }
        return false;
    }
    return globMatch(std.mem.trimStart(u8, pattern, "./"), rel);
}

// ───────────── .gitignore ─────────────

const Rule = struct {
    pattern: []const u8,
    negate: bool,
    dir_only: bool,
    /// 按所在目录锚定（模式里有 /）
    anchored: bool,
    /// 规则所在目录（相对起点，`` 是起点）
    base: []const u8,
};

fn parseIgnore(a: Allocator, text: []const u8, base: []const u8, out: *std.ArrayList(Rule)) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        var line = std.mem.trimEnd(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var r: Rule = .{ .pattern = "", .negate = false, .dir_only = false, .anchored = false, .base = base };
        if (line[0] == '!') {
            r.negate = true;
            line = line[1..];
        }
        if (line.len > 0 and line[line.len - 1] == '/') {
            r.dir_only = true;
            line = line[0 .. line.len - 1];
        }
        if (std.mem.findScalar(u8, line, '/') != null) r.anchored = true;
        line = std.mem.trimStart(u8, line, "/");
        if (line.len == 0) continue;
        r.pattern = try a.dupe(u8, line);
        try out.append(a, r);
    }
}

/// 最后一条对得上的规则说了算
fn ignored(rules: []const Rule, rel: []const u8, is_dir: bool) bool {
    var result = false;
    for (rules) |r| {
        if (r.dir_only and !is_dir) continue;
        // 只管规则所在目录下面的
        var sub = rel;
        if (r.base.len > 0) {
            if (!(rel.len > r.base.len and std.mem.startsWith(u8, rel, r.base) and rel[r.base.len] == '/')) continue;
            sub = rel[r.base.len + 1 ..];
        }
        const hit = if (r.anchored) globMatch(r.pattern, sub) or globMatch(r.pattern, sub[0 .. std.mem.findScalar(u8, sub, '/') orelse sub.len]) else blk: {
            const name = sub[if (std.mem.findScalarLast(u8, sub, '/')) |i| i + 1 else 0..];
            break :blk globMatch(r.pattern, name);
        };
        if (hit) result = !r.negate;
    }
    return result;
}

// ───────────── 遍历 ─────────────

pub const Options = struct {
    include: []const []const u8 = &.{},
    exclude: []const []const u8 = &.{},
    /// 最多收集多少个文件（防止误扫整个磁盘）
    limit: usize = 200_000,
};

pub const Entry = struct {
    /// 绝对路径（在 a 里，反斜杠）
    path: []const u8,
    /// 相对起点的路径，用 /
    rel: []const u8,
};

pub const Result = struct { files: []const Entry, truncated: bool };

/// 从 root（绝对路径的目录）开始收集文件
pub fn collect(a: Allocator, io: std.Io, root: []const u8, o: Options) !Result {
    var rules: std.ArrayList(Rule) = .empty;
    var out: std.ArrayList(Entry) = .empty;
    var truncated = false;
    try walkDir(a, io, root, "", &rules, &out, o, &truncated);
    std.mem.sort(Entry, out.items, {}, struct {
        fn less(_: void, x: Entry, y: Entry) bool {
            return std.mem.lessThan(u8, x.rel, y.rel);
        }
    }.less);
    return .{ .files = out.items, .truncated = truncated };
}

fn walkDir(a: Allocator, io: std.Io, root: []const u8, rel_dir: []const u8, rules: *std.ArrayList(Rule), out: *std.ArrayList(Entry), o: Options, truncated: *bool) !void {
    const abs_dir = if (rel_dir.len == 0) root else try std.Io.Dir.path.join(a, &.{ root, rel_dir });
    var dir = std.Io.Dir.cwd().openDir(io, abs_dir, .{ .iterate = true }) catch return;
    defer dir.close(io);
    // 这一层的 .gitignore
    const saved = rules.items.len;
    defer rules.shrinkRetainingCapacity(saved);
    if (dir.readFileAlloc(io, ".gitignore", a, .limited(1 << 20))) |text| {
        try parseIgnore(a, text, rel_dir, rules);
    } else |_| {}
    var names: std.ArrayList(struct { name: []const u8, is_dir: bool }) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (std.mem.eql(u8, e.name, ".git")) continue;
        const is_dir = e.kind == .directory;
        if (!is_dir and e.kind != .file and e.kind != .sym_link) continue;
        try names.append(a, .{ .name = try a.dupe(u8, e.name), .is_dir = is_dir });
    }
    for (names.items) |e| {
        if (out.items.len >= o.limit) {
            truncated.* = true;
            return;
        }
        const rel = if (rel_dir.len == 0) e.name else try std.mem.concat(a, u8, &.{ rel_dir, "/", e.name });
        if (ignored(rules.items, rel, e.is_dir)) continue;
        if (excludedBy(o.exclude, rel)) continue;
        if (e.is_dir) {
            try walkDir(a, io, root, rel, rules, out, o, truncated);
            continue;
        }
        if (o.include.len > 0) {
            const hit = for (o.include) |p| {
                if (patternMatch(p, rel)) break true;
            } else false;
            if (!hit) continue;
        }
        // 绝对路径统一用 Windows 的反斜杠（rel 里是 /）
        const abs = try std.Io.Dir.path.join(a, &.{ root, rel });
        std.mem.replaceScalar(u8, abs, '/', '\\');
        try out.append(a, .{ .path = abs, .rel = rel });
    }
}

fn excludedBy(patterns: []const []const u8, rel: []const u8) bool {
    for (patterns) |p| if (patternMatch(p, rel)) return true;
    return false;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "glob：* 不跨目录、** 跨任意层（含零层）、? [] {a,b}、不分大小写" {
    try testing.expect(globMatch("*.zig", "main.zig"));
    try testing.expect(!globMatch("*.zig", "src/main.zig"));
    try testing.expect(globMatch("**/*.zig", "main.zig"));
    try testing.expect(globMatch("**/*.zig", "src/a/main.zig"));
    try testing.expect(globMatch("src/**/x.ts", "src/x.ts"));
    try testing.expect(globMatch("src/**", "src/a/b"));
    try testing.expect(globMatch("a?c", "abc"));
    try testing.expect(!globMatch("a?c", "a/c"));
    try testing.expect(globMatch("[a-c]x", "bx"));
    try testing.expect(!globMatch("[!a-c]x", "bx"));
    try testing.expect(globMatch("src/{x.ts,a/y.ts}", "src/a/y.ts"));
    try testing.expect(globMatch("*.{ts,tsx}", "A.TSX"));
    try testing.expect(patternMatch("*.zig", "src/a/main.zig"));
    try testing.expect(patternMatch("node_modules", "a/node_modules/b.js"));
    try testing.expect(!patternMatch("src/*.zig", "src/a/main.zig"));
}

test "遍历：遵守各层的 .gitignore（取反、只认目录、锚定），include / exclude，跳过 .git，按路径排序" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const files = [_][]const u8{ ".gitignore", "a.zig", "b.txt", "out/x.zig", "src/c.zig", "src/keep.log", "src/d.log", "src/sub/.gitignore", "src/sub/e.zig", "src/sub/gen.zig", ".git/config", "docs/out/y.zig" };
    for (files) |f| {
        if (std.Io.Dir.path.dirname(f)) |d| try tmp.dir.createDirPath(io, d);
        try tmp.dir.writeFile(io, .{ .sub_path = f, .data = "x" });
    }
    try tmp.dir.writeFile(io, .{ .sub_path = ".gitignore", .data = "/out/\n*.log\n!keep.log\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "src/sub/.gitignore", .data = "gen.zig\n" });
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    const all = try collect(a, io, root, .{});
    var names: std.ArrayList(u8) = .empty;
    for (all.files) |f| {
        try names.appendSlice(a, f.rel);
        try names.append(a, ' ');
    }
    // /out/ 只忽略根下的 out，docs/out 留着；*.log 忽略但 keep.log 取反；子目录的 .gitignore 只管它下面
    try testing.expectEqualStrings(".gitignore a.zig b.txt docs/out/y.zig src/c.zig src/keep.log src/sub/.gitignore src/sub/e.zig ", names.items);
    const zig_only = try collect(a, io, root, .{ .include = &.{"*.zig"}, .exclude = &.{"docs"} });
    try testing.expectEqual(@as(usize, 3), zig_only.files.len);
}
