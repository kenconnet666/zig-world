//! mat（my-agent-tools 的 Zig 版，docs/design/agent.md）：给 Claude Code 用的本地工具，stdio MCP 服务。
//!
//! - `mat launch`：常驻启动器（登记给 Claude Code 的是它），转给当前版本的工作进程；发布新版时会话中途换过去
//! - `mat install [--launcher]`：把这个可执行文件发布成新版本
//! - `mat serve`（或不带参数）：工作进程本身（老协议的 stdio MCP）
//! - `mat ide`：列出开着控制端口的 zig-world 程序和它们的工具；`mat ide_tree '{}'`：转给最新的那个（MAT_IDE_APP 按应用名挑）
//! - `mat tools`：列出工具；`mat <工具> '<JSON 参数>'`（`-` 从标准输入读）：在终端里直接调一次（调试用）
const std = @import("std");
const agent = @import("agent");

pub const std_options: std.Options = .{ .log_level = .info };

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const env = init.environ_map;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var out_buf: [64 * 1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(io, &out_buf);
    defer out.interface.flush() catch {};
    const cmd: []const u8 = if (args.len > 1) args[1] else "serve";
    const eql = std.mem.eql;
    if (eql(u8, cmd, "launch")) return agent.launch.launch(gpa, io, env);
    if (eql(u8, cmd, "--version")) return out.interface.print("my-agent-tools {s}\n", .{agent.worker.version});
    if (eql(u8, cmd, "install")) {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        return out.interface.writeAll(try agent.launch.install(arena.allocator(), io, env, args[2..]));
    }
    if (eql(u8, cmd, "tools")) {
        for (agent.catalog) |t| try out.interface.print("{s}（{s}）：{s}\n", .{ t.spec.name, t.spec.title, t.spec.description });
        return;
    }
    if (eql(u8, cmd, "ide") or std.mem.startsWith(u8, cmd, "ide_")) return ideCommand(init, &out.interface, cmd, args[2..]);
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
    const value = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch {
        try out.interface.writeAll("参数要是 JSON\n");
        return error.BadArguments;
    };
    const r = app.invoke(a, cmd, value, false);
    try out.interface.print("{s}\n", .{r.text});
}

/// `mat ide`：列目标；`mat ide_xxx '<JSON>'`：转给最新的目标
fn ideCommand(init: std.process.Init, out: *std.Io.Writer, cmd: []const u8, rest: []const []const u8) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const lad = init.environ_map.get("LOCALAPPDATA") orelse ".";
    const targets = try agent.ide.list(a, io, lad, init.environ_map.get("MAT_IDE_APP"));
    if (targets.len == 0) return out.writeAll("没有开着控制端口的 zig-world 程序（IDE 默认开；别的程序设 ZW_CONTROL=1 再启动）\n");
    if (std.mem.eql(u8, cmd, "ide")) {
        for (targets) |t| try out.print("{s}  进程 {d}  端口 {d}  {s}\n", .{ t.app, t.pid, t.port, t.cwd });
        const list = try std.json.parseFromSliceLeaky(std.json.Value, a, try agent.ide.tools(a, io, targets[0].port), .{});
        try out.print("\n{s} 的工具：\n", .{targets[0].app});
        if (list == .array) for (list.array.items) |t| {
            const name = t.object.get("name").?.string;
            try out.print("  {s}：{s}\n", .{ name, t.object.get("description").?.string });
        };
        return;
    }
    const r = try agent.ide.call(a, io, targets[0].port, cmd, if (rest.len > 0) rest[0] else "{}");
    try out.print("{s}{s}\n", .{ if (r.is_error) "出错：" else "", r.text });
}
