//! mat（my-agent-tools 的 Zig 版，docs/design/agent.md）：给 Claude Code 用的本地工具，stdio MCP 服务。
//!
//! - `mat launch`：常驻启动器（登记给 Claude Code 的是它），转给当前版本的工作进程；发布新版时会话中途换过去
//! - `mat install [--launcher]`：把这个可执行文件发布成新版本
//! - `mat serve`（或不带参数）：工作进程本身（老协议的 stdio MCP）
//! - `mat ide`：列出开着控制端口的 zig-world 程序和它们的工具；`mat ide_tree '{}'`：是 `mat ide '{"tool":"ide_tree","arguments":{}}'` 的简写
//! - `mat tools`：列出工具；`mat <工具> '<JSON 参数>'`（`-` 从标准输入读）：在终端里直接调一次（调试用）
const std = @import("std");
const agent = @import("agent");

pub const std_options: std.Options = .{ .log_level = .info };

/// 工作进程 panic 时先把消息写进 %LOCALAPPDATA%\zig-world\mat\run\crash-<毫秒>.log，再按默认的处理（打栈、退出）。
/// 启动器重启它时只回报「工具进程意外退出」，工作进程的 stderr 进了客户端自己的日志，原来查不到原因
///（2026-12-05 一个会话里碰到三次）
pub const panic = std.debug.FullPanic(crashPanic);

var crash_dir_buf: [1024]u8 = undefined;
var crash_dir: []const u8 = "";

fn crashPanic(msg: []const u8, first: ?usize) noreturn {
    @branchHint(.cold);
    writeCrash(msg, first orelse @returnAddress());
    std.debug.defaultPanic(msg, first);
}

fn writeCrash(msg: []const u8, addr: usize) void {
    if (crash_dir.len == 0) return;
    const io = std.Io.Threaded.global_single_threaded.io();
    var path_buf: [1200]u8 = undefined;
    const ms = @divTrunc(std.Io.Clock.real.now(io).nanoseconds, std.time.ns_per_ms);
    const path = std.fmt.bufPrint(&path_buf, "{s}\\crash-{d}.log", .{ crash_dir, ms }) catch return;
    var text_buf: [4096]u8 = undefined;
    const text = std.fmt.bufPrint(&text_buf, "mat {s} panic（线程 {d}，地址 0x{x}）：\n{s}\n", .{ agent.worker.version, std.Thread.getCurrentId(), addr, msg }) catch return;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text }) catch {};
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const env = init.environ_map;
    if (env.get("LOCALAPPDATA")) |base| {
        crash_dir = std.fmt.bufPrint(&crash_dir_buf, "{s}\\zig-world\\mat\\run", .{base}) catch "";
        if (crash_dir.len > 0) std.Io.Dir.cwd().createDirPath(io, crash_dir) catch {};
    }
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var out_buf: [64 * 1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(io, &out_buf);
    defer out.interface.flush() catch {};
    const cmd: []const u8 = if (args.len > 1) args[1] else "serve";
    const eql = std.mem.eql;
    if (eql(u8, cmd, "launch")) return agent.launch.launch(gpa, io, env);
    if (eql(u8, cmd, "--version")) return out.interface.print("my-agent-tools {s}\n", .{agent.worker.version});
    // 验证崩溃记录（run\crash-*.log）
    if (eql(u8, cmd, "--panic-test")) @panic("panic test");
    if (eql(u8, cmd, "install")) {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        return out.interface.writeAll(try agent.launch.install(arena.allocator(), io, env, args[2..]));
    }
    if (eql(u8, cmd, "tools")) {
        for (agent.catalog) |t| try out.interface.print("{s}（{s}）：{s}\n", .{ t.spec.name, t.spec.title, t.spec.description });
        return;
    }
    const root = try agent.workspace.fromEnv(init.arena.allocator(), io, env);
    const foreground: ?u64 = if (env.get("MAT_FOREGROUND_MS")) |v| (std.fmt.parseInt(u64, v, 10) catch 10_000) else 10_000;
    const serving = eql(u8, cmd, "serve");
    var app = try agent.worker.App.init(gpa, io, env, &agent.catalog, root, .{
        .client_tasks = env.get("MAT_CLIENT_TASKS") != null,
        .foreground_ms = if (foreground == 0) null else foreground,
        .detach = serving,
    });
    defer app.deinit();
    if (serving) {
        const buf = try gpa.alloc(u8, 32 << 20);
        defer gpa.free(buf);
        var in = std.Io.File.stdin().readerStreaming(io, buf);
        app.serve(&in.interface, &out.interface);
        return;
    }
    // 终端里直接调一次
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const input: []const u8 = if (args.len > 2) args[2] else "{}";
    const text = if (eql(u8, input, "-")) blk: {
        var buf: [64 * 1024]u8 = undefined;
        var in = std.Io.File.stdin().readerStreaming(io, &buf);
        break :blk try in.interface.allocRemaining(a, .limited(64 << 20));
    } else input;
    var value = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch {
        try out.interface.writeAll("参数要是 JSON\n");
        return error.BadArguments;
    };
    // `mat ide_tree '{…}'`：简写，转成 ide 工具的 {tool, arguments}
    var name = cmd;
    if (std.mem.startsWith(u8, cmd, "ide_")) {
        var obj: std.json.ObjectMap = .empty;
        try obj.put(a, "tool", .{ .string = cmd });
        try obj.put(a, "arguments", value);
        value = .{ .object = obj };
        name = "ide";
    }
    const r = app.invoke(a, name, value, false, "");
    try out.interface.print("{s}\n", .{r.text});
}
