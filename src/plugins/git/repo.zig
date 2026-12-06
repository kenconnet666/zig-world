//! Git 仓库：在后台线程跑 git 命令行（界面不等），把输出解析成状态、引用、日志、提交详情
//!（行号栏的改动行不走 git diff，在 diff.zig 里拿 HEAD 的内容和缓冲区比）。
//! 自己定的：调 git 命令行，不自己读 .git（git 的格式和功能太多，命令行是最稳的接口；IDEA 也是这么做的）。
//! 命令都带 `-c core.quotepath=false`（中文路径不转义）、机器可读的格式（-z、%x00 分隔），解析函数是纯函数、单独测。
const std = @import("std");
const Allocator = std.mem.Allocator;

/// 一次 git 调用的结果：out / err 是 git 的标准输出、标准错误（gpa 分配，Runner.free 释放）
pub const Result = struct {
    tag: u64,
    ok: bool,
    out: []u8,
    err: []u8,
};

/// 后台跑 git：每次调用一个线程（git 命令都很快，同时在跑的不多），跑完把结果放进队列、叫醒界面
pub const Runner = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    git: []const u8,
    root: []u8,
    notify: ?*const fn () void,
    lock: std.Io.Mutex = .init,
    done: std.ArrayList(Result) = .empty,
    running: std.atomic.Value(u32) = .init(0),

    pub fn create(gpa: Allocator, git: []const u8, root: []const u8, notify: ?*const fn () void) !*Runner {
        const r = try gpa.create(Runner);
        errdefer gpa.destroy(r);
        r.* = .{ .gpa = gpa, .threaded = .init(gpa, .{ .environ = @import("devtools").rpc.inherited_environ }), .git = git, .root = try gpa.dupe(u8, root), .notify = notify };
        return r;
    }

    /// 等在跑的都结束再释放（git 命令很快；推送、拉取最长等它们跑完）
    pub fn destroy(r: *Runner) void {
        const io = r.threaded.io();
        while (r.running.load(.acquire) != 0) io.sleep(.fromMilliseconds(10), .awake) catch {};
        for (r.done.items) |x| freeOne(r.gpa, x);
        r.done.deinit(r.gpa);
        r.threaded.deinit();
        r.gpa.free(r.root);
        r.gpa.destroy(r);
    }

    /// 后台跑 `git <args>`；结果带着 tag 回来（调用方用它认是哪个请求）
    pub fn run(r: *Runner, tag: u64, args: []const []const u8) void {
        const argv = r.gpa.alloc([]const u8, args.len + 3) catch return;
        argv[0] = r.git;
        argv[1] = "-c";
        argv[2] = "core.quotepath=false";
        for (args, argv[3..]) |a, *o| o.* = r.gpa.dupe(u8, a) catch "";
        _ = r.running.fetchAdd(1, .acq_rel);
        const th = std.Thread.spawn(.{}, work, .{ r, tag, argv }) catch {
            _ = r.running.fetchSub(1, .acq_rel);
            freeArgv(r.gpa, argv);
            return;
        };
        th.detach();
    }

    fn freeArgv(gpa: Allocator, argv: []const []const u8) void {
        for (argv[3..]) |a| if (a.len > 0) gpa.free(a);
        gpa.free(argv);
    }

    fn work(r: *Runner, tag: u64, argv: []const []const u8) void {
        defer _ = r.running.fetchSub(1, .acq_rel);
        defer freeArgv(r.gpa, argv);
        const io = r.threaded.io();
        var res: Result = .{ .tag = tag, .ok = false, .out = &.{}, .err = &.{} };
        if (std.process.run(r.gpa, io, .{ .argv = argv, .cwd = .{ .path = r.root }, .stdout_limit = .limited(256 << 20), .stderr_limit = .limited(1 << 20) })) |ran| {
            res.ok = ran.term == .exited and ran.term.exited == 0;
            res.out = ran.stdout;
            res.err = ran.stderr;
        } else |e| {
            res.err = r.gpa.print("git: {t}", .{e}) catch &.{};
        }
        r.lock.lockUncancelable(io);
        r.done.append(r.gpa, res) catch {
            r.gpa.free(res.out);
            r.gpa.free(res.err);
        };
        r.lock.unlock(io);
        if (r.notify) |f| f();
    }

    /// 取走跑完的（调用方处理完用 free 释放）
    pub fn take(r: *Runner) []Result {
        const io = r.threaded.io();
        r.lock.lockUncancelable(io);
        defer r.lock.unlock(io);
        return r.done.toOwnedSlice(r.gpa) catch &.{};
    }

    /// 释放 take 取走的一批
    pub fn free(r: *Runner, results: []const Result) void {
        for (results) |x| freeOne(r.gpa, x);
        r.gpa.free(results);
    }

    fn freeOne(gpa: Allocator, x: Result) void {
        gpa.free(x.out);
        gpa.free(x.err);
    }

    pub fn busy(r: *const Runner) bool {
        return r.running.load(.acquire) != 0;
    }
};

// ───────────── 状态：git status --porcelain=v1 -z --branch -uall ─────────────

pub const status_args = [_][]const u8{ "status", "--porcelain=v1", "-z", "--branch", "-uall" };

/// 一个改动的文件：index / work 是 porcelain 的 X / Y（' ' 没改、M 改了、A 新增、D 删除、R 改名、? 没跟踪、U 冲突）
pub const FileStatus = struct { path: []const u8, index: u8, work: u8, from: ?[]const u8 = null };

pub const Status = struct {
    branch: []const u8 = "",
    upstream: ?[]const u8 = null,
    ahead: u32 = 0,
    behind: u32 = 0,
    files: []const FileStatus = &.{},
};

pub fn parseStatus(a: Allocator, out: []const u8) !Status {
    var s: Status = .{};
    var files: std.ArrayList(FileStatus) = .empty;
    var it = std.mem.splitScalar(u8, out, 0);
    while (it.next()) |e| {
        if (e.len == 0) continue;
        if (std.mem.startsWith(u8, e, "## ")) {
            parseBranchLine(&s, e[3..]);
            continue;
        }
        if (e.len < 4) continue;
        var f: FileStatus = .{ .index = e[0], .work = e[1], .path = e[3..] };
        // 改名、复制：后面跟着原来的路径
        if (f.index == 'R' or f.index == 'C') f.from = it.next();
        try files.append(a, f);
    }
    s.files = files.items;
    return s;
}

/// "main...origin/main [ahead 1, behind 2]"、"No commits yet on main"、"HEAD (no branch)"
fn parseBranchLine(s: *Status, line: []const u8) void {
    var rest = line;
    if (std.mem.startsWith(u8, rest, "No commits yet on ")) rest = rest["No commits yet on ".len..];
    const bracket = std.mem.findScalar(u8, rest, '[');
    const names = std.mem.trimEnd(u8, rest[0 .. bracket orelse rest.len], " ");
    if (std.mem.find(u8, names, "...")) |dots| {
        s.branch = names[0..dots];
        s.upstream = names[dots + 3 ..];
    } else s.branch = names;
    if (bracket) |b| {
        const inside = std.mem.trim(u8, rest[b + 1 ..], "] ");
        var parts = std.mem.splitSequence(u8, inside, ", ");
        while (parts.next()) |p| {
            if (std.mem.startsWith(u8, p, "ahead ")) s.ahead = std.fmt.parseInt(u32, p[6..], 10) catch 0;
            if (std.mem.startsWith(u8, p, "behind ")) s.behind = std.fmt.parseInt(u32, p[7..], 10) catch 0;
        }
    }
}

// ───────────── 引用：git for-each-ref ─────────────

pub const refs_args = [_][]const u8{ "for-each-ref", "--format=%(refname)%00%(objectname)%00%(HEAD)%00%(upstream:short)", "refs/heads", "refs/remotes", "refs/tags" };

pub const RefKind = enum { local, remote, tag };
pub const Ref = struct { name: []const u8, kind: RefKind, hash: []const u8, head: bool, upstream: []const u8 };

pub fn parseRefs(a: Allocator, out: []const u8) ![]const Ref {
    var refs: std.ArrayList(Ref) = .empty;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, 0);
        const full = f.next() orelse continue;
        const hash = f.next() orelse continue;
        const head = f.next() orelse "";
        const upstream = f.next() orelse "";
        const Prefix = struct { []const u8, RefKind };
        for ([_]Prefix{ .{ "refs/heads/", .local }, .{ "refs/remotes/", .remote }, .{ "refs/tags/", .tag } }) |p| if (std.mem.startsWith(u8, full, p[0])) {
            const name = full[p[0].len..];
            // origin/HEAD 是指向默认分支的符号引用，不列
            if (p[1] == .remote and std.mem.endsWith(u8, name, "/HEAD")) break;
            try refs.append(a, .{ .name = name, .kind = p[1], .hash = hash, .head = std.mem.eql(u8, head, "*"), .upstream = upstream });
            break;
        };
    }
    return refs.items;
}

// ───────────── 日志：git log ─────────────

/// 字段用 NUL 分隔、提交之间用 RS（0x1e）分隔：哈希、父提交、作者、作者日期、引用名、标题。
/// 日期让 git 按本地时区格式化（date_format，和格式一起传），插件里不用管时区
pub const log_format = "--format=%H%x00%P%x00%an%x00%ad%x00%D%x00%s%x1e";
pub const date_format = "--date=format-local:%Y/%m/%d %H:%M";

pub const Commit = struct {
    hash: []const u8,
    parents: []const []const u8,
    author: []const u8,
    /// 本地时区的“2026/11/24 08:40”
    date: []const u8,
    /// "HEAD -> main, origin/main, tag: v1"
    refs: []const u8,
    subject: []const u8,
};

pub fn parseLog(a: Allocator, out: []const u8) ![]const Commit {
    var commits: std.ArrayList(Commit) = .empty;
    var recs = std.mem.splitScalar(u8, out, 0x1e);
    while (recs.next()) |raw| {
        const rec = std.mem.trimStart(u8, raw, "\r\n");
        if (rec.len == 0) continue;
        var f = std.mem.splitScalar(u8, rec, 0);
        const hash = f.next() orelse continue;
        const parents_s = f.next() orelse "";
        const author = f.next() orelse "";
        const date = f.next() orelse "";
        const refs = f.next() orelse "";
        const subject = f.next() orelse "";
        var parents: std.ArrayList([]const u8) = .empty;
        var ps = std.mem.tokenizeScalar(u8, parents_s, ' ');
        while (ps.next()) |p| try parents.append(a, p);
        try commits.append(a, .{ .hash = hash, .parents = parents.items, .author = author, .date = date, .refs = refs, .subject = subject });
    }
    return commits.items;
}

// ───────────── 提交详情：git show ─────────────

/// 提交说明和改动的文件：`git show <format> --name-status <hash>`
pub const show_format = "--format=%H%x00%an <%ae>%x00%ad%x00%B%x1e";

pub const Change = struct { status: u8, path: []const u8, from: ?[]const u8 = null };
pub const Detail = struct { hash: []const u8 = "", author: []const u8 = "", date: []const u8 = "", message: []const u8 = "", files: []const Change = &.{} };

pub fn parseShow(a: Allocator, out: []const u8) !Detail {
    const rs = std.mem.findScalar(u8, out, 0x1e) orelse return error.BadOutput;
    var f = std.mem.splitScalar(u8, out[0..rs], 0);
    var d: Detail = .{
        .hash = f.next() orelse "",
        .author = f.next() orelse "",
        .date = f.next() orelse "",
        .message = std.mem.trimEnd(u8, f.next() orelse "", "\r\n "),
    };
    d.files = try parseNameStatus(a, out[rs + 1 ..]);
    return d;
}

/// `--name-status` 的输出：一行一个文件，“状态\t路径”，改名、复制是“状态\t原路径\t新路径”（`git diff --name-status <提交>` 也是）
pub fn parseNameStatus(a: Allocator, out: []const u8) ![]const Change {
    var files: std.ArrayList(Change) = .empty;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len < 2) continue;
        var cols = std.mem.splitScalar(u8, line, '\t');
        const st = cols.next() orelse continue;
        const first = cols.next() orelse continue;
        if (cols.next()) |second| {
            try files.append(a, .{ .status = st[0], .path = second, .from = first });
        } else try files.append(a, .{ .status = st[0], .path = first });
    }
    return files.items;
}

// ───────────── 差异：git show <哈希> -- <文件>、git diff HEAD -- <文件> ─────────────

/// 显示用的差异：去掉 +/- 前缀的文字（区段的 @@ 行留着），和新增 / 删除的行号（从 1 起，写成 code_block 的 "1,3-5"）
pub const DiffView = struct { text: []const u8 = "", added: []const u8 = "", removed: []const u8 = "" };

pub fn parseUnified(a: Allocator, out: []const u8) !DiffView {
    var text: std.ArrayList(u8) = .empty;
    var added: std.ArrayList(u32) = .empty;
    var removed: std.ArrayList(u32) = .empty;
    var started = false;
    var n: u32 = 0;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, line, "@@")) started = true;
        if (!started or (line.len == 0 and lines.peek() == null)) continue;
        // 新的文件头（多个文件时）
        if (std.mem.startsWith(u8, line, "diff --git")) {
            started = false;
            continue;
        }
        if (line.len > 0 and line[0] == '\\') continue; // \ No newline at end of file
        n += 1;
        if (text.items.len > 0) try text.append(a, '\n');
        if (line.len > 0 and (line[0] == '+' or line[0] == '-' or line[0] == ' ')) {
            if (line[0] == '+') try added.append(a, n);
            if (line[0] == '-') try removed.append(a, n);
            try text.appendSlice(a, line[1..]);
        } else try text.appendSlice(a, line);
    }
    return .{ .text = text.items, .added = try lineSpec(a, added.items), .removed = try lineSpec(a, removed.items) };
}

/// 排好的行号 → "1,3-5,9"
fn lineSpec(a: Allocator, nums: []const u32) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < nums.len) {
        var j = i;
        while (j + 1 < nums.len and nums[j + 1] == nums[j] + 1) j += 1;
        if (out.items.len > 0) try out.append(a, ',');
        if (j == i) try out.print(a, "{d}", .{nums[i]}) else try out.print(a, "{d}-{d}", .{ nums[i], nums[j] });
        i = j + 1;
    }
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "Git：状态的分支行（上游、领先落后）、改动的文件、改名带原路径、没跟踪的" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = "## main...origin/main [ahead 2, behind 1]\x00 M src/a.zig\x00A  新文件.md\x00R  b.zig\x00old.zig\x00?? x.txt\x00";
    const s = try parseStatus(arena.allocator(), out);
    try testing.expectEqualStrings("main", s.branch);
    try testing.expectEqualStrings("origin/main", s.upstream.?);
    try testing.expectEqual(@as(u32, 2), s.ahead);
    try testing.expectEqual(@as(u32, 1), s.behind);
    try testing.expectEqual(@as(usize, 4), s.files.len);
    try testing.expectEqual(@as(u8, 'M'), s.files[0].work);
    try testing.expectEqualStrings("新文件.md", s.files[1].path);
    try testing.expectEqualStrings("old.zig", s.files[2].from.?);
    try testing.expectEqual(@as(u8, '?'), s.files[3].index);
    const fresh = try parseStatus(arena.allocator(), "## No commits yet on dev\x00");
    try testing.expectEqualStrings("dev", fresh.branch);
    try testing.expect(fresh.upstream == null);
}

test "Git：引用分本地、远程、标签，当前分支和上游；origin/HEAD 不列" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = "refs/heads/main\x00aaa\x00*\x00origin/main\nrefs/heads/dev\x00bbb\x00 \x00\nrefs/remotes/origin/HEAD\x00aaa\x00 \x00\nrefs/remotes/origin/main\x00aaa\x00 \x00\nrefs/tags/v1\x00ccc\x00 \x00\n";
    const refs = try parseRefs(arena.allocator(), out);
    try testing.expectEqual(@as(usize, 4), refs.len);
    try testing.expect(refs[0].head and refs[0].kind == .local);
    try testing.expectEqualStrings("origin/main", refs[0].upstream);
    try testing.expectEqual(RefKind.remote, refs[2].kind);
    try testing.expectEqualStrings("v1", refs[3].name);
}

test "Git：日志的字段、多个父提交、没有父提交的根" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = "h3\x00h1 h2\x00张三\x002026/11/24 08:40\x00HEAD -> main\x00合并 dev\x1e\nh2\x00h1\x00李四\x002026/11/24 08:39\x00\x00加功能\x1e\nh1\x00\x00张三\x002026/11/23 01:00\x00tag: v1\x00初始\x1e\n";
    const log = try parseLog(arena.allocator(), out);
    try testing.expectEqual(@as(usize, 3), log.len);
    try testing.expectEqual(@as(usize, 2), log[0].parents.len);
    try testing.expectEqualStrings("合并 dev", log[0].subject);
    try testing.expectEqualStrings("2026/11/24 08:39", log[1].date);
    try testing.expectEqual(@as(usize, 0), log[2].parents.len);
    try testing.expectEqualStrings("tag: v1", log[2].refs);
}

test "Git：提交详情的说明和改动的文件（改名有原路径）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = "h1\x00张三 <z@x>\x001700000000\x00标题\n\n正文\n\x1e\n\nM\tsrc/a.zig\nA\tdocs/b.md\nR100\told.zig\tnew.zig\n";
    const d = try parseShow(arena.allocator(), out);
    try testing.expectEqualStrings("标题\n\n正文", d.message);
    try testing.expectEqual(@as(usize, 3), d.files.len);
    try testing.expectEqual(@as(u8, 'R'), d.files[2].status);
    try testing.expectEqualStrings("new.zig", d.files[2].path);
    try testing.expectEqualStrings("old.zig", d.files[2].from.?);
}

test "Git：统一格式的差异——去掉前缀、保留 @@ 行、新增和删除的行号合成区间" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const out = "diff --git a/x b/x\nindex 1..2 100644\n--- a/x\n+++ b/x\n@@ -1,3 +1,4 @@\n a\n-b\n+B\n+B2\n c\n\\ No newline at end of file\n";
    const d = try parseUnified(arena.allocator(), out);
    try testing.expectEqualStrings("@@ -1,3 +1,4 @@\na\nb\nB\nB2\nc", d.text);
    try testing.expectEqualStrings("4-5", d.added);
    try testing.expectEqualStrings("3", d.removed);
}

test "Git：在本仓库后台跑 git log，结果回来能解析（没有 git 时跳过）" {
    const r = try Runner.create(testing.allocator, "git", ".", null);
    defer r.destroy();
    r.run(7, &.{ "log", "-n", "3", log_format, date_format });
    var waited: u32 = 0;
    while (r.busy() and waited < 200) : (waited += 1) try testing.io.sleep(.fromMilliseconds(25), .awake);
    const results = r.take();
    defer r.free(results);
    try testing.expectEqual(@as(usize, 1), results.len);
    if (!results[0].ok) return error.SkipZigTest;
    try testing.expectEqual(@as(u64, 7), results[0].tag);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const log = try parseLog(arena.allocator(), results[0].out);
    try testing.expectEqual(@as(usize, 3), log.len);
    try testing.expectEqual(@as(usize, 40), log[0].hash.len);
}
