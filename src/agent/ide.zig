//! 连正在跑的 zig-world 程序（IDE、文档站……）的本机控制端口（src/host/control.zig），转发 ide_* 工具调用：
//! 读屏树、截图、点击、输入、按键。程序每次启动把端口写进发现文件 `%LOCALAPPDATA%\zig-world\control\<应用>-<进程号>.json`。
//!
//! 给 MCP 的是一个 `ide` 工具（自己定的）：程序的工具列表是它自己给的（跟着版本变），而 mat 的工具表是编译期定的，
//! 所以不把每个 ide_* 登记成单独的工具；不给 tool 时列出开着的程序和它们的工具（含参数），给了就转发。没开 IDE 时工具表也不变。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool_mod = @import("tool.zig");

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
    const lad = @import("rpc").inherited_environ.getAlloc(a, "LOCALAPPDATA") catch ".";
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

/// 发一次 JSON-RPC 请求、等回复（一行一条），返回 result 的 JSON 文字
fn request(a: Allocator, io: std.Io, port: u16, method: []const u8, params: []const u8) ![]const u8 {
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
    if (args.len > 0) {
        const v = std.json.parseFromSliceLeaky(std.json.Value, a, args, .{}) catch return .{ .text = "参数要是 JSON 对象", .is_error = true };
        if (v != .object) return .{ .text = "参数要是 JSON 对象", .is_error = true };
    }
    const params = try a.print("{{\"name\":{f},\"arguments\":{s}}}", .{ std.json.fmt(tool, .{}), if (args.len == 0) "{}" else args });
    const result = try std.json.parseFromSliceLeaky(std.json.Value, a, try request(a, io, port, "tools/call", params), .{});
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
    const result = try std.json.parseFromSliceLeaky(std.json.Value, a, try request(a, io, port, "tools/list", "{}"), .{});
    if (result != .object) return error.BadReply;
    return std.json.Stringify.valueAlloc(a, result.object.get("tools") orelse return error.BadReply, .{});
}
