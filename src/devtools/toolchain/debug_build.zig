//! 调试构建：编出带调试信息的程序给调试器。Zig 自带后端在 Windows 上不写调试信息，而开发构建为了增量编译用它，所以分三步（做法同 my-agent-tools 的 debug_start）：
//!   1. `zig build <步骤> --verbose`：步骤只编译不运行（zig-world 的 build.zig 给每个程序和测试都配了 `build-<名字>`），
//!      从打印出的命令里取最后一条 `zig build-exe` / `zig test`（命中缓存也打印）；
//!   2. 把它换成 LLVM 后端（`-fllvm -flld`）、输出到 `.zig-cache/ide-debug/`，测试只编不跑，在项目根目录重编；
//!   3. 修补 PDB（pdb.zig），LLDB 才认得返回 void 的函数。
//! 两次子进程都在后台跑（build_task.Task），界面每帧 `poll`。
const std = @import("std");
const Allocator = std.mem.Allocator;
const build_task = @import("build_task.zig");
const pdb = @import("pdb.zig");

/// `zig build --verbose` 打印的一行（`info(verbose): "C:\\...\\zig.exe" test -fno-llvm ... --name test ...`）还原成参数。
/// 只要 zig 的 build-exe / test，返回去掉 zig 本身的参数；引号里的转义同 std.zig.SubprocessCommand
/// （`\\` `\"` 这类转义符号、`\n` 这类控制字符、不可打印的字节写成三位八进制——中文的测试过滤串就是这样）
pub fn compileCommand(a: Allocator, line: []const u8) ?[]const []const u8 {
    const prefix = "info(verbose): ";
    if (!std.mem.startsWith(u8, line, prefix)) return null;
    const rest = std.mem.trimEnd(u8, line[prefix.len..], "\r");
    var tokens: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (true) {
        while (i < rest.len and rest[i] == ' ') i += 1;
        if (i >= rest.len) break;
        var tok: std.ArrayList(u8) = .empty;
        if (rest[i] == '"') {
            i += 1;
            while (i < rest.len and rest[i] != '"') : (i += 1) {
                if (rest[i] != '\\' or i + 1 >= rest.len) {
                    tok.append(a, rest[i]) catch return null;
                    continue;
                }
                i += 1;
                const c = rest[i];
                if (c >= '0' and c <= '7' and i + 2 < rest.len) {
                    tok.append(a, std.fmt.parseInt(u8, rest[i .. i + 3], 8) catch return null) catch return null;
                    i += 2;
                    continue;
                }
                tok.append(a, switch (c) {
                    'a' => 7,
                    'b' => 8,
                    't' => '\t',
                    'n' => '\n',
                    'v' => 11,
                    'f' => 12,
                    'r' => '\r',
                    'E' => 27,
                    else => c,
                }) catch return null;
            }
            i += 1;
        } else {
            while (i < rest.len and rest[i] != ' ') : (i += 1) tok.append(a, rest[i]) catch return null;
        }
        tokens.append(a, tok.items) catch return null;
    }
    if (tokens.items.len < 2) return null;
    const sub = tokens.items[1];
    if (!std.mem.eql(u8, sub, "test") and !std.mem.eql(u8, sub, "build-exe")) return null;
    return tokens.items[1..];
}

/// 日志里最后一条编译命令
pub fn lastCompileCommand(a: Allocator, log: []const u8) ?[]const []const u8 {
    var found: ?[]const []const u8 = null;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |l| if (compileCommand(a, l)) |c| {
        found = c;
    };
    return found;
}

/// 把编译命令改成调试用的：LLVM 后端、输出到 exe、测试只编不跑；去掉构建服务器协议（--listen=-）、增量编译和原来的输出设置。
/// 结果以 zig 本身开头
pub fn rebuildArgs(a: Allocator, zig: []const u8, cmd: []const []const u8, exe: []const u8) ![]const []const u8 {
    const drop = [_][]const u8{ "--listen=-", "-fno-llvm", "-fno-lld", "-fllvm", "-flld", "--test-no-exec", "-fno-emit-bin", "-fincremental" };
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, zig);
    next: for (cmd) |arg| {
        for (drop) |d| if (std.mem.eql(u8, arg, d)) continue :next;
        if (std.mem.startsWith(u8, arg, "-femit-bin")) continue;
        try out.append(a, arg);
    }
    try out.appendSlice(a, &.{ "-fllvm", "-flld", try std.mem.concat(a, u8, &.{ "-femit-bin=", exe }) });
    if (std.mem.eql(u8, cmd[0], "test")) try out.append(a, "--test-no-exec");
    return out.items;
}

/// 产物叫什么：`--name X`（测试加 -test）
fn artifactName(cmd: []const []const u8) struct { []const u8, []const u8 } {
    const suffix: []const u8 = if (std.mem.eql(u8, cmd[0], "test")) "-test" else "";
    for (cmd[0 .. cmd.len - 1], 1..) |arg, k| if (std.mem.eql(u8, arg, "--name")) return .{ cmd[k], suffix };
    return .{ "main", suffix };
}

pub const Phase = enum { configure, compile, ready, failed };

/// 一次调试构建：`start` 后每帧 `poll`，到 ready 时 `exe` 是修补好的程序，failed 时 `log` 是失败那一步的输出
pub const Build = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    zig: []const u8,
    root: []const u8,
    notify: ?*const fn () void,
    phase: Phase = .configure,
    task: ?*build_task.Task = null,
    exe: []const u8 = "",
    /// 失败那一步的输出，或者说明
    log: []const u8 = "",
    started: std.Io.Timestamp,
    seconds: f32 = 0,
    patched: usize = 0,
    extra: []const []const u8 = &.{},
    /// 先试的 build-test-xxx 不存在时退回的原步骤
    fallback_step: ?[]const u8 = null,

    /// 在项目根目录 root 跑 `zig build <step> [extra...] --verbose`。
    /// `test-xxx` 先试只编译不运行的 `build-test-xxx`（zig-world 的构建脚本给每个测试都配了）：`test-xxx` 会连带运行测试，
    /// 测试死循环 / 很慢时配置这一步就一直不结束、调试器起不来——而这正是要调试的时候。没有那个步骤再用原来的
    pub fn start(gpa: Allocator, zig: []const u8, root: []const u8, step: []const u8, extra: []const []const u8, notify: ?*const fn () void) !*Build {
        const b = try gpa.create(Build);
        errdefer gpa.destroy(b);
        b.* = .{ .gpa = gpa, .arena = .init(gpa), .zig = undefined, .root = undefined, .notify = notify, .started = std.Io.Clock.awake.now(std.Io.Threaded.global_single_threaded.io()) };
        errdefer b.arena.deinit();
        const a = b.arena.allocator();
        b.zig = try a.dupe(u8, zig);
        b.root = try a.dupe(u8, root);
        b.extra = try a.dupe([]const u8, extra);
        if (std.mem.startsWith(u8, step, "test-")) {
            b.fallback_step = try a.dupe(u8, step);
            try b.configure(try a.print("build-{s}", .{step}));
        } else try b.configure(step);
        return b;
    }

    fn configure(b: *Build, step: []const u8) !void {
        const a = b.arena.allocator();
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(a, &.{ b.zig, "build", step });
        try argv.appendSlice(a, b.extra);
        try argv.append(a, "--verbose");
        b.task = try build_task.Task.start(b.gpa, argv.items, b.root, b.notify);
    }

    pub fn deinit(b: *Build) void {
        if (b.task) |t| t.deinit();
        b.arena.deinit();
        b.gpa.destroy(b);
    }

    fn fail(b: *Build, log: []const u8) Phase {
        b.log = b.arena.allocator().dupe(u8, log) catch "";
        b.phase = .failed;
        return .failed;
    }

    /// 看一眼后台的子进程，跑完了就进下一步
    pub fn poll(b: *Build) Phase {
        const t = b.task orelse return b.phase;
        if (!t.done()) return b.phase;
        const a = b.arena.allocator();
        const out = t.output(a);
        const ok = t.exit == 0;
        t.deinit();
        b.task = null;
        switch (b.phase) {
            .configure => {
                // 先试的 build-test-xxx 没有这个步骤：退回原来的 test-xxx
                if (!ok and std.mem.find(u8, out, "no step named") != null) if (b.fallback_step) |s| {
                    b.fallback_step = null;
                    b.configure(s) catch return b.fail("起不了 zig");
                    return b.phase;
                };
                // 步骤失败但编译命令已经打印出来：多半是 `test-xxx` 这类步骤连带跑的测试没过 / 崩了——正是要调试的时候，
                // 照样重编；真是编译错误的话重编那一步会失败、报出错误
                const cmd = lastCompileCommand(a, out) orelse
                    return b.fail(if (ok) "步骤没有打印出 zig build-exe / zig test 的编译命令（要用只编译的 build-<名字> 步骤）" else out);
                if (!ok) b.log = "步骤本身失败了（多半是连带运行的测试没过），照样用它的编译命令重编来调试";
                const name, const suffix = artifactName(cmd);
                b.exe = outputPath(a, b.root, name, suffix) catch return b.fail("建不了 .zig-cache/ide-debug");
                const argv = rebuildArgs(a, b.zig, cmd, b.exe) catch return b.fail("内存不够");
                b.task = build_task.Task.start(b.gpa, argv, b.root, b.notify) catch return b.fail("起不了 zig");
                b.phase = .compile;
            },
            .compile => {
                if (!ok) return b.fail(out);
                var threaded: std.Io.Threaded = .init(b.gpa, .{});
                defer threaded.deinit();
                const pdb_path = std.mem.concat(a, u8, &.{ b.exe[0 .. b.exe.len - ".exe".len], ".pdb" }) catch return b.fail("内存不够");
                // 不修补也能调，只是返回 void 的函数看不到变量：失败了记进日志照样往下走
                b.patched = pdb.patchFile(b.gpa, threaded.io(), pdb_path) catch |e| blk: {
                    b.log = a.print("PDB 修补失败：{t}", .{e}) catch "";
                    break :blk 0;
                };
                const io = std.Io.Threaded.global_single_threaded.io();
                b.seconds = @as(f32, @floatFromInt(b.started.untilNow(io, .awake).nanoseconds)) / std.time.ns_per_s;
                b.phase = .ready;
            },
            .ready, .failed => {},
        }
        return b.phase;
    }
};

/// `<root>/.zig-cache/ide-debug/<name><suffix>.exe`；旧文件还被占着（上次调试的程序没退出）就换 `-2`、`-3`……（同 my-agent-tools）
pub fn outputPath(a: Allocator, root: []const u8, name: []const u8, suffix: []const u8) ![]const u8 {
    const io = std.Io.Threaded.global_single_threaded.io();
    const dir = try std.Io.Dir.path.join(a, &.{ root, ".zig-cache", "ide-debug" });
    try std.Io.Dir.cwd().createDirPath(io, dir);
    for (1..20) |n| {
        const file = if (n == 1) try a.print("{s}{s}.exe", .{ name, suffix }) else try a.print("{s}{s}-{d}.exe", .{ name, suffix, n });
        const exe = try std.Io.Dir.path.join(a, &.{ dir, file });
        std.Io.Dir.cwd().deleteFile(io, exe) catch |e| if (e != error.FileNotFound) continue;
        return exe;
    }
    return error.Busy;
}

test "调试构建：还原 --verbose 打印的编译命令（引号、反斜杠、八进制的中文），改成 LLVM 后端、输出到指定位置、测试不跑" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const log =
        \\info(verbose): "C:\\zig\\zig.exe" build-exe -fno-llvm -Mroot=tools/x.zig --name other --listen=-
        \\info(verbose): "C:\\zig\\zig.exe" test -fno-llvm -fno-lld -Odebug "-Mroot=src\\plugins\\rpc.zig" --test-filter "\350\217\234" --name test -fno-emit-bin --listen=-
        \\Build Summary: 3/3 steps succeeded
    ;
    const cmd = lastCompileCommand(a, log).?;
    try t.expectEqualStrings("test", cmd[0]);
    try t.expectEqualStrings("-Mroot=src\\plugins\\rpc.zig", cmd[4]);
    try t.expectEqualStrings("菜", cmd[6]);
    try t.expect(compileCommand(a, "info(verbose): \"zig.exe\" build-lib x") == null);
    try t.expect(compileCommand(a, "Build Summary") == null);
    const name, const suffix = artifactName(cmd);
    try t.expectEqualStrings("test", name);
    try t.expectEqualStrings("-test", suffix);
    const argv = try rebuildArgs(a, "zig.exe", cmd, "C:\\out\\test-test.exe");
    const joined = try std.mem.join(a, " ", argv);
    try t.expectEqualStrings("zig.exe test -Odebug -Mroot=src\\plugins\\rpc.zig --test-filter 菜 --name test -fllvm -flld -femit-bin=C:\\out\\test-test.exe --test-no-exec", joined);
}
