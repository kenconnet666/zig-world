//! 连正在跑的 zig-world 程序（IDE、文档站……）的本机控制端口（src/host/control.zig），转发 ide_* 工具调用：
//! 读屏树、截图、点击、输入、按键。程序每次启动把端口写进发现文件 `%LOCALAPPDATA%\zig-world\control\<应用>-<进程号>.json`。
//!
//! 给 MCP 的是一个 `ide` 工具（自己定的）：程序的工具列表是它自己给的（跟着版本变），而 mat 的工具表是编译期定的，
//! 所以不把每个 ide_* 登记成单独的工具；不给 tool 时列出开着的程序和它们的工具（含参数），给了就转发。没开 IDE 时工具表也不变。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool_mod = @import("tool.zig");
const workspace = @import("workspace.zig");
const text_mod = @import("files/text.zig");

pub const Args = struct {
    tool: ?[]const u8 = null,
    arguments: ?std.json.Value = null,
    app: ?[]const u8 = null,
    pub const docs = .{
        .tool = "The program's tool to call, e.g. \"ide_tree\", \"ide_screenshot\", \"ide_click\", \"ide_type\", \"ide_key\". Leave out to list running programs and their tools with parameters.",
        .arguments = "Arguments for that tool (a JSON object).",
        .app = "Only programs whose app name contains this (default: the newest running one).",
    };
};

pub const definition = tool_mod.define(.{
    .name = "ide",
    .title = "操作 IDE",
    .description = "Drive a running zig-world program (the IDE, demos) through its local control port without screen-scraping: accessibility tree, screenshots to a PNG file, click / focus / set value / expand by node, type text, press keys, pointer and window actions. Call with no `tool` to list programs and their tools.",
    .destructive = true,
}, Args, invoke);

fn invoke(ctx: *tool_mod.Ctx, args: Args) ![]const u8 {
    const a = ctx.arena;
    const lad = @import("devtools").rpc.inherited_environ.getAlloc(a, "LOCALAPPDATA") catch ".";
    const targets = try list(a, ctx.io, lad, args.app);
    if (targets.len == 0) return ctx.fail("没有开着控制端口的 zig-world 程序（IDE 默认开；别的程序设 ZW_CONTROL=1 再启动）", .{});
    const target = targets[0];
    const name = args.tool orelse {
        var out: std.ArrayList(u8) = .empty;
        for (targets) |t| try out.print(a, "{s}  进程 {d}  端口 {d}  {s}\n", .{ t.app, t.pid, t.port, t.cwd });
        const listed = std.json.parseFromSliceLeaky(std.json.Value, a, tools(a, ctx.io, target.port) catch return ctx.fail("取不到 {s} 的工具列表", .{target.app}), .{}) catch return ctx.fail("{s} 的工具列表不是 JSON", .{target.app});
        try out.print(a, "\n{s} 的工具（tool + arguments 调）：\n", .{target.app});
        if (listed == .array) for (listed.array.items) |t| {
            if (t != .object) continue;
            const tn = if (t.object.get("name")) |v| (if (v == .string) v.string else "?") else "?";
            const td = if (t.object.get("description")) |v| (if (v == .string) v.string else "") else "";
            try out.print(a, "- {s}：{s}\n", .{ tn, td });
            if (t.object.get("inputSchema")) |s| if (s == .object) if (s.object.get("properties")) |props| if (props == .object) {
                var it = props.object.iterator();
                while (it.next()) |p| {
                    const desc = if (p.value_ptr.* == .object) (if (p.value_ptr.object.get("description")) |d| (if (d == .string) d.string else "") else "") else "";
                    try out.print(a, "    {s}  {s}\n", .{ p.key_ptr.*, desc });
                }
            };
        };
        return out.items;
    };
    const params = if (args.arguments) |v| try std.json.Stringify.valueAlloc(a, v, .{}) else "{}";
    const r = call(a, ctx.io, target.port, name, params) catch |e| return ctx.fail("调不了 {s} 的 {s}：{t}", .{ target.app, name, e });
    if (r.is_error) return ctx.fail("{s}", .{r.text});
    return r.text;
}

pub const Target = struct {
    pid: u32,
    port: u16,
    app: []const u8,
    cwd: []const u8 = "",
    /// 发现文件的修改时间（几个都活着时取最新的）
    stamp: i96 = 0,
};

pub fn controlDir(a: Allocator, local_app_data: []const u8) ![]u8 {
    return std.Io.Dir.path.join(a, &.{ local_app_data, "zig-world", "control" });
}

/// 列出活着的目标（连得上端口的），新的在前；app 不为空时只要应用名含它的。连不上的发现文件删掉（程序没正常退出留下的）
pub fn list(a: Allocator, io: std.Io, local_app_data: []const u8, app: ?[]const u8) ![]Target {
    const dir_path = try controlDir(a, local_app_data);
    var dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return &.{};
    defer dir.close(io);
    var out: std.ArrayList(Target) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".json")) continue;
        const text = dir.readFileAlloc(io, e.name, a, .limited(64 * 1024)) catch continue;
        var t = std.json.parseFromSliceLeaky(Target, a, text, .{ .ignore_unknown_fields = true }) catch continue;
        if (app) |want| if (std.mem.find(u8, t.app, want) == null) continue;
        const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(t.port) };
        const s = addr.connect(io, .{ .mode = .stream }) catch {
            dir.deleteFile(io, e.name) catch {};
            continue;
        };
        s.close(io);
        const st = dir.statFile(io, e.name, .{}) catch continue;
        t.stamp = st.mtime.nanoseconds;
        try out.append(a, t);
    }
    std.mem.sort(Target, out.items, {}, struct {
        fn newer(_: void, x: Target, y: Target) bool {
            return x.stamp > y.stamp;
        }
    }.newer);
    return out.items;
}

pub const Reply = struct { text: []const u8, is_error: bool };

/// 发一次 JSON-RPC 请求、等回复（一行一条），返回 result 的 JSON 文字。
/// timeout_ms：等回复的上限（程序卡住时不跟着卡）；null 一直等（截图这类慢的调用）。
/// 0.17.1 在 Windows 上带超时的 connect 还没实现（panic TODO）、net_receive 对 TCP 报 INVALID_PARAMETER，
/// 所以超时的做法是：请求和一个睡眠并发跑，睡醒先到就取消请求（读 socket 是重叠 I/O，能取消）
fn request(a: Allocator, io: std.Io, port: u16, method: []const u8, params: []const u8, timeout_ms: ?i64) ![]const u8 {
    const ms = timeout_ms orelse return requestNow(a, io, port, method, params);
    const R = union(enum) { reply: anyerror![]const u8, timeout: void };
    var buf: [2]R = undefined;
    var sel: std.Io.Select(R) = .init(io, &buf);
    sel.concurrent(.reply, requestNow, .{ a, io, port, method, params }) catch return requestNow(a, io, port, method, params);
    sel.concurrent(.timeout, sleep, .{ io, ms }) catch {
        const r = try sel.await();
        return r.reply;
    };
    const first = sel.await() catch |e| {
        sel.cancelDiscard();
        return e;
    };
    sel.cancelDiscard();
    return switch (first) {
        .reply => |r| r,
        .timeout => error.Timeout,
    };
}

fn sleep(io: std.Io, ms: i64) void {
    io.sleep(.fromMilliseconds(ms), .awake) catch {};
}

fn requestNow(a: Allocator, io: std.Io, port: u16, method: []const u8, params: []const u8) anyerror![]const u8 {
    const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const stream = try addr.connect(io, .{ .mode = .stream });
    defer stream.close(io);
    var wbuf: [4096]u8 = undefined;
    var w = stream.writer(io, &wbuf);
    try w.interface.print("{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"{s}\",\"params\":{s}}}\n", .{ method, params });
    try w.interface.flush();
    const rbuf = try a.alloc(u8, 4 << 20);
    var r = stream.reader(io, rbuf);
    const line = (try r.interface.takeDelimiter('\n')) orelse return error.ConnectionClosed;
    const msg = try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{});
    if (msg != .object) return error.BadReply;
    if (msg.object.get("error")) |e| {
        const m = if (e == .object) e.object.get("message") else null;
        std.log.warn("control: {s}", .{if (m) |v| (if (v == .string) v.string else "?") else "?"});
        return error.RemoteError;
    }
    return std.json.Stringify.valueAlloc(a, msg.object.get("result") orelse return error.BadReply, .{});
}

/// 调目标的一个工具（args 是 JSON 文字）
pub fn call(a: Allocator, io: std.Io, port: u16, tool: []const u8, args: []const u8) !Reply {
    return callTimeout(a, io, port, tool, args, null);
}

fn callTimeout(a: Allocator, io: std.Io, port: u16, tool: []const u8, args: []const u8, timeout_ms: ?i64) !Reply {
    if (args.len > 0) {
        const v = std.json.parseFromSliceLeaky(std.json.Value, a, args, .{}) catch return .{ .text = "参数要是 JSON 对象", .is_error = true };
        if (v != .object) return .{ .text = "参数要是 JSON 对象", .is_error = true };
    }
    const params = try a.print("{{\"name\":{f},\"arguments\":{s}}}", .{ std.json.fmt(tool, .{}), if (args.len == 0) "{}" else args });
    const result = try std.json.parseFromSliceLeaky(std.json.Value, a, try request(a, io, port, "tools/call", params, timeout_ms), .{});
    if (result != .object) return error.BadReply;
    var text: std.ArrayList(u8) = .empty;
    if (result.object.get("content")) |c| if (c == .array) for (c.array.items) |item| {
        if (item != .object) continue;
        const t = item.object.get("text") orelse continue;
        if (t != .string) continue;
        if (text.items.len > 0) try text.append(a, '\n');
        try text.appendSlice(a, t.string);
    };
    const is_error = if (result.object.get("isError")) |v| v == .bool and v.bool else false;
    return .{ .text = text.items, .is_error = is_error };
}

/// 目标的工具列表（tools/list 的 tools，JSON 文字）
pub fn tools(a: Allocator, io: std.Io, port: u16) ![]const u8 {
    const result = try std.json.parseFromSliceLeaky(std.json.Value, a, try request(a, io, port, "tools/list", "{}", 5000), .{});
    if (result != .object) return error.BadReply;
    return std.json.Stringify.valueAlloc(a, result.object.get("tools") orelse return error.BadReply, .{});
}

// ─── 工具调用和开着的 IDE 配合（docs/design/agent.md 阶段 6）───

/// 等 IDE 回一次配合请求的上限：IDE 卡住时工具照常干活（这次不配合），不跟着卡
const cooperate_timeout_ms = 1500;

/// 一次工具调用期间和 IDE 的配合：开始时取 IDE 开着的文档，读写钩子（files/text.zig 的 overlay）用它；
/// 结束时把这次调用报给 IDE 的 Agent 窗口。只和工作目录包含工作区根目录的 IDE 配合（别的仓库的 IDE 不打扰）。
pub const Session = struct {
    a: Allocator,
    io: std.Io,
    port: u16,
    docs: []Doc,
    /// IDE 没响应时关掉：这次调用里不再问它
    alive: bool = true,

    const Doc = struct { path: []const u8, dirty: bool = false, text: ?[]const u8 = null };

    /// 自己就是操作 IDE 或管后台任务的工具不配合
    fn quiet(tool: []const u8) bool {
        for ([_][]const u8{ "ide", "tasks", "mat_info" }) |q| if (std.mem.eql(u8, q, tool)) return true;
        return false;
    }

    /// 有工作区对得上的 IDE 开着就连上它；没有（或它没响应）返回 null，工具照旧只和磁盘打交道
    pub fn begin(a: Allocator, io: std.Io, root: []const u8, tool: []const u8) ?*Session {
        if (quiet(tool)) return null;
        const lad = @import("devtools").rpc.inherited_environ.getAlloc(a, "LOCALAPPDATA") catch return null;
        const targets = list(a, io, lad, null) catch return null;
        for (targets) |t| {
            if (t.cwd.len == 0 or workspace.under(t.cwd, root) == null) continue;
            const r = callTimeout(a, io, t.port, "ide_documents", "", cooperate_timeout_ms) catch continue;
            // 不认 ide_documents 的是别的 zig-world 程序（演示、文档站）
            if (r.is_error) continue;
            const listed = std.json.parseFromSliceLeaky(struct { documents: []Doc = &.{} }, a, r.text, .{ .ignore_unknown_fields = true }) catch continue;
            const s = a.create(Session) catch return null;
            s.* = .{ .a = a, .io = io, .port = t.port, .docs = listed.documents };
            return s;
        }
        return null;
    }

    pub fn overlay(s: *Session) text_mod.Overlay {
        return .{ .ctx = s, .read = readHook, .write = writeHook };
    }

    fn find(s: *Session, path: []const u8) ?*Doc {
        for (s.docs) |*d| if (workspace.samePath(d.path, path)) return d;
        return null;
    }

    fn readHook(ctx: *anyopaque, path: []const u8) ?[]const u8 {
        const s: *Session = @ptrCast(@alignCast(ctx));
        const d = s.find(path) orelse return null;
        return if (d.dirty) d.text else null;
    }

    fn writeHook(ctx: *anyopaque, a: Allocator, path: []const u8, bytes: []const u8) bool {
        const s: *Session = @ptrCast(@alignCast(ctx));
        if (!s.alive) return false;
        const d = s.find(path) orelse return false;
        const args = std.json.Stringify.valueAlloc(a, .{ .path = path, .text = bytes }, .{}) catch return false;
        const r = callTimeout(a, s.io, s.port, "ide_apply", args, cooperate_timeout_ms) catch {
            s.alive = false;
            return false;
        };
        if (r.is_error) return false;
        // IDE 存了盘：这次调用后面再读就读盘
        d.dirty = false;
        d.text = null;
        return true;
    }

    /// 把这次调用报给 IDE 的 Agent 窗口：summary 取结果的第一行
    pub fn end(s: *Session, tool: []const u8, result_text: []const u8, ok: bool, ms: u64, at: ?tool_mod.Ctx.Location) void {
        if (!s.alive) return;
        const first = std.mem.trimEnd(u8, result_text[0 .. std.mem.findScalar(u8, result_text, '\n') orelse result_text.len], "\r ");
        const args = std.json.Stringify.valueAlloc(s.a, .{
            .tool = tool,
            .summary = clip(first, 200),
            .ok = ok,
            .ms = ms,
            .path = if (at) |l| l.path else null,
            .line = if (at) |l| l.line else 0,
        }, .{}) catch return;
        _ = callTimeout(s.a, s.io, s.port, "ide_activity", args, cooperate_timeout_ms) catch {};
    }
};

/// 这个线程上正在跑的工具调用配合的 IDE（worker 设）
pub threadlocal var current: ?*Session = null;

/// IDE 里有没保存的文件时，IDE 的语言服务器对它们报的问题（check 读的是磁盘，看不到这些改动）；没有就是 null
pub fn unsavedProblems(a: Allocator, ws: workspace.Workspace) ?[]const u8 {
    const s = current orelse return null;
    if (!s.alive) return null;
    var dirty: usize = 0;
    for (s.docs) |d| if (d.dirty) {
        dirty += 1;
    };
    if (dirty == 0) return null;
    const r = callTimeout(a, s.io, s.port, "ide_diagnostics", "", cooperate_timeout_ms) catch return null;
    if (r.is_error) return null;
    const P = struct { path: []const u8, line: u32 = 0, column: u32 = 0, severity: []const u8 = "err", message: []const u8 = "", source: []const u8 = "" };
    const parsed = std.json.parseFromSliceLeaky(struct { problems: []P = &.{} }, a, r.text, .{ .ignore_unknown_fields = true }) catch return null;
    var out: std.ArrayList(u8) = .empty;
    out.print(a, "\nIDE 里有 {d} 个没保存的文件（上面的检查读的是磁盘，看不到这些改动），IDE 对它们报的问题：\n", .{dirty}) catch return null;
    for (s.docs) |d| if (d.dirty) {
        out.print(a, "{s}\n", .{ws.show(a, d.path)}) catch return null;
        var n: usize = 0;
        for (parsed.problems) |p| if (workspace.samePath(p.path, d.path)) {
            n += 1;
            const level = if (std.mem.eql(u8, p.severity, "err")) "error" else p.severity;
            out.print(a, "  {d}:{d} {s}[{s}] {s}\n", .{ p.line, p.column, level, p.source, p.message }) catch return null;
        };
        if (n == 0) out.appendSlice(a, "  （没报问题）\n") catch return null;
    };
    return out.items;
}

/// 截到最多 n 个字节（不切开 UTF-8 字符）
fn clip(s: []const u8, n: usize) []const u8 {
    if (s.len <= n) return s;
    var end = n;
    while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1;
    return s[0..end];
}

test "和 IDE 配合：IDE 连得上但不回话时，带超时的请求按时返回（工具调用不跟着卡）" {
    const io = std.testing.io;
    // 只监听不接受：连接进内核的队列，写得进去，读一直等不到回复（界面线程忙着的 IDE 就是这样）
    const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try addr.listen(io, .{});
    defer server.deinit(io);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const t0 = std.Io.Clock.awake.now(io);
    try std.testing.expectError(error.Timeout, request(arena.allocator(), io, server.socket.address.getPort(), "tools/call", "{}", 300));
    const ms = @divTrunc(t0.untilNow(io, .awake).nanoseconds, std.time.ns_per_ms);
    try std.testing.expect(ms < 3000);
}

test "和 IDE 配合：读钩子只给没保存的开着的文件；截断不切开字符" {
    var docs = [_]Session.Doc{
        .{ .path = "C:\\w\\a.zig", .dirty = true, .text = "缓冲" },
        .{ .path = "C:\\w\\b.zig" },
    };
    var s: Session = .{ .a = std.testing.allocator, .io = std.testing.io, .port = 0, .docs = &docs };
    const o = s.overlay();
    try std.testing.expectEqualStrings("缓冲", o.read(o.ctx, "c:/w/A.zig").?);
    try std.testing.expect(o.read(o.ctx, "C:\\w\\b.zig") == null);
    try std.testing.expect(o.read(o.ctx, "C:\\w\\c.zig") == null);
    try std.testing.expectEqualStrings("中", clip("中文", 4));
}
