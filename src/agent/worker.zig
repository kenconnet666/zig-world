//! 工作进程：说老协议的 MCP（initialize 握手、tools/list、tools/call），一行一条 JSON-RPC。
//! 启动器（launch.zig）替它对 Claude Code 说新协议；以后 IDE 的 agent 插件也说这套（经本机套接字），
//! 启动器连 IDE 和连子进程是一回事。也能单独当 MCP 服务端用（`mat serve`）。
//!
//! 每个 tools/call 在自己的线程里跑（走 tasks.zig 的前台等 / 转后台），回复写回去时加锁。
//! 什么时候转后台（同 Rust 版 main.rs 的 invoke）：
//! - 启动器在 `_meta` 里标了马上转（客户端不支持 MCP 任务时的构建、测试）：不等；
//! - 老协议客户端的只读慢调用：等 MAT_FOREGROUND_MS（默认 10 秒）；
//! - 其余：一直等，界面上点了「转到后台」才转。tasks 自己不走（插件长轮询它）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const tool = @import("tool.zig");
const tasks = @import("tasks.zig");
const workspace = @import("workspace.zig");
const ide = @import("ide.zig");
const text_mod = @import("files/text.zig");

pub const version = "0.2.0-zig";
/// 启动器在 _meta 里标的“这次马上转后台”
pub const meta_detach = "my-agent-tools/detach";

pub const Options = struct {
    /// 客户端自己管任务（新协议的 Claude Code，启动器设 MAT_CLIENT_TASKS）：长调用不自己转后台
    client_tasks: bool = false,
    /// 只读的慢调用前台等多久；null 是一直等
    foreground_ms: ?u64 = 10_000,
    /// 能不能转后台：MCP 服务里能；终端里直接调一次（`mat <工具>`）不能，进程马上就退了
    detach: bool = true,
};

pub const App = struct {
    gpa: Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    tools: []const tool.Tool,
    services: tool.Services,
    options: Options,
    /// 项目根目录：会话换了目录时由插件告诉（tasks 的 root）。每次调用开始时取一份
    root: []u8,
    root_lock: std.Io.Mutex = .init,
    out_lock: std.Io.Mutex = .init,
    out: ?*std.Io.Writer = null,
    /// 还在跑的调用（退出前等它们）
    inflight: std.atomic.Value(u32) = .init(0),

    pub fn init(gpa: Allocator, io: std.Io, env: *const std.process.Environ.Map, tools: []const tool.Tool, root: []const u8, options: Options) !App {
        var app: App = .{ .gpa = gpa, .io = io, .env = env, .tools = tools, .services = .init(gpa, io), .options = options, .root = try gpa.dupe(u8, root) };
        // executablePathAlloc 给的带 0 结尾：拷成普通切片，释放时长度才对得上
        const exe = std.process.executablePathAlloc(io, gpa) catch null;
        defer if (exe) |e| gpa.free(e);
        app.services.get(Info).* = .{ .exe = try gpa.dupe(u8, exe orelse ""), .gpa = gpa };
        // 启动器给了 hold 文件：后台任务（以后还有调试、终端会话）在时不换版
        if (env.get("MAT_HOLD_FILE")) |file| {
            const holds = app.services.get(@import("launch.zig").Holds);
            holds.file = try gpa.dupe(u8, file);
            app.services.get(tasks.Tasks).hold = .{ .ptr = holds, .f = @import("launch.zig").Holds.set };
            // 由启动器管着的工作进程：任务表锁卡死时写记录、结束自己，启动器重启它（不用重开会话）
            if (std.Io.Dir.path.dirname(file)) |dir| {
                const n = @min(dir.len, stuck_dir_buf.len);
                @memcpy(stuck_dir_buf[0..n], dir[0..n]);
                stuck_dir = stuck_dir_buf[0..n];
            }
            app.services.get(tasks.Tasks).stuck = onStuck;
        }
        return app;
    }

    pub fn deinit(app: *App) void {
        app.services.deinit();
        app.gpa.free(app.root);
    }

    fn currentRoot(app: *App, a: Allocator) []const u8 {
        app.root_lock.lockUncancelable(app.io);
        defer app.root_lock.unlock(app.io);
        return a.dupe(u8, app.root) catch ".";
    }

    /// 会话的目录（插件给的）和现在的根目录不同就换过去、记下来；不是目录的不理
    fn followRoot(app: *App, a: Allocator, dir: []const u8) void {
        const ws: workspace.Workspace = .{ .root = app.currentRoot(a) };
        const root = ws.resolve(a, dir) catch return;
        if (!workspace.isDir(app.io, root)) return;
        app.root_lock.lockUncancelable(app.io);
        defer app.root_lock.unlock(app.io);
        if (std.ascii.eqlIgnoreCase(app.root, root)) return;
        std.log.info("项目根目录 {s} → {s}", .{ app.root, root });
        const copy = app.gpa.dupe(u8, root) catch return;
        app.gpa.free(app.root);
        app.root = copy;
        workspace.saveRoot(a, app.io, app.env, root);
    }

    pub fn find(app: *const App, name: []const u8) ?*const tool.Tool {
        for (app.tools) |*t| if (std.mem.eql(u8, t.spec.name, name)) return t;
        return null;
    }

    /// 跑一次工具；结果的文字用 a 分配。now：启动器说马上转后台；request：请求 id 的 JSON 文字（直接调的是空）
    pub fn invoke(app: *App, a: Allocator, name: []const u8, raw_args: Value, now: bool, request: []const u8) tool.Result {
        const t = app.find(name) orelse return .{ .text = a.print("没有这个工具：{s}", .{name}) catch "没有这个工具", .is_error = true };
        var args = raw_args;
        if (std.mem.eql(u8, name, "tasks")) if (str(args, "root")) |dir| app.followRoot(a, dir);
        if (!app.options.detach or std.mem.eql(u8, name, "tasks")) {
            var ctx: tool.Ctx = .{ .gpa = app.gpa, .arena = a, .io = app.io, .ws = .{ .root = app.currentRoot(a) }, .services = &app.services };
            return run(t, &ctx, args);
        }
        const own_label = if (t.background) |f| f(a, args) else null;
        const budget: tasks.Budget = if (now) .now else if (own_label != null and app.options.foreground_ms != null and !app.options.client_tasks) .{ .after_ms = app.options.foreground_ms.? } else .on_request;
        const label = own_label orelse taskLabel(a, name, args);
        // 一开始就转后台的 pwsh（构建、测试）：按显式的 background=true 跑——一次性的会话，不占 default
        if (now and std.mem.eql(u8, name, "pwsh") and args == .object and !args.object.contains("background") and !args.object.contains("session"))
            args.object.put(a, "background", .{ .bool = true }) catch {};
        const detail = str(args, "command") orelse str(args, "path") orelse label;
        const job = Job.create(app, t, args) catch return .{ .text = "内存不够", .is_error = true };
        return app.services.get(tasks.Tasks).run(a, name, label, detail, request, budget, .{ .ptr = job, .f = Job.work }) catch |e| .{ .text = a.print("起不了工作线程：{t}", .{e}) catch "起不了工作线程", .is_error = true };
    }

    // ─── MCP（老协议）───

    fn writeLine(app: *App, text: []const u8) void {
        const w = app.out orelse return;
        app.out_lock.lockUncancelable(app.io);
        defer app.out_lock.unlock(app.io);
        w.writeAll(text) catch return;
        w.writeByte('\n') catch return;
        w.flush() catch {};
    }

    fn reply(app: *App, a: Allocator, id: Value, result: anytype) void {
        const text = std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = id, .result = result }, .{}) catch return;
        app.writeLine(text);
    }

    fn replyError(app: *App, a: Allocator, id: Value, code: i32, message: []const u8) void {
        const text = std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = code, .message = message } }, .{}) catch return;
        app.writeLine(text);
    }

    /// tools/list 的结果（启动器比较换版前后的工具列表也用它）
    pub fn toolsJson(app: *App, a: Allocator) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(a);
        var w: std.json.Stringify = .{ .writer = &aw.writer };
        try w.beginArray();
        for (app.tools) |t| try t.describe(&w);
        try w.endArray();
        return aw.written();
    }

    /// 读 reader 里的消息、把回复写进 writer，直到读到头；然后等在跑的调用做完
    pub fn serve(app: *App, reader: *std.Io.Reader, writer: *std.Io.Writer) void {
        app.out = writer;
        while (true) {
            const line = (reader.takeDelimiter('\n') catch |e| {
                std.log.err("读消息：{t}", .{e});
                break;
            }) orelse break;
            const trimmed = std.mem.trim(u8, line, " \r\t");
            if (trimmed.len == 0) continue;
            app.handle(trimmed);
        }
        while (app.inflight.load(.acquire) > 0) app.io.sleep(.fromMilliseconds(20), .awake) catch break;
        app.out = null;
    }

    fn handle(app: *App, line: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const msg = std.json.parseFromSliceLeaky(Value, a, line, .{}) catch return;
        if (msg != .object) return;
        const method = str(msg, "method") orelse return;
        const id = msg.object.get("id");
        const params = msg.object.get("params") orelse Value.null;
        const eql = std.mem.eql;
        if (eql(u8, method, "initialize")) {
            const requested = str(params, "protocolVersion") orelse "2025-06-18";
            app.reply(a, id orelse return, .{
                .protocolVersion = requested,
                .capabilities = .{ .tools = .{ .listChanged = true } },
                .serverInfo = .{ .name = "my-agent-tools", .version = version },
                .instructions = instructions(app.options.client_tasks),
            });
        } else if (eql(u8, method, "tools/list")) {
            const list = app.toolsJson(a) catch return;
            const text = a.print("{{\"jsonrpc\":\"2.0\",\"id\":{f},\"result\":{{\"tools\":{s}}}}}", .{ std.json.fmt(id orelse return, .{}), list }) catch return;
            app.writeLine(text);
        } else if (eql(u8, method, "tools/call")) {
            const call_id = id orelse return;
            const copy = app.gpa.dupe(u8, line) catch return;
            _ = app.inflight.fetchAdd(1, .acq_rel);
            const th = std.Thread.spawn(.{}, callThread, .{ app, copy }) catch {
                app.gpa.free(copy);
                _ = app.inflight.fetchSub(1, .acq_rel);
                app.replyError(a, call_id, -32603, "起不了线程");
                return;
            };
            th.detach();
        } else if (eql(u8, method, "ping")) {
            app.reply(a, id orelse return, .{});
        } else if (std.mem.startsWith(u8, method, "notifications/")) {
            // initialized、cancelled：不用回
        } else if (id) |i| app.replyError(a, i, -32601, "Method not found");
    }

    fn callThread(app: *App, line: []u8) void {
        defer _ = app.inflight.fetchSub(1, .acq_rel);
        defer app.gpa.free(line);
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const msg = std.json.parseFromSliceLeaky(Value, a, line, .{}) catch return;
        const id = msg.object.get("id") orelse return;
        const params = msg.object.get("params") orelse Value.null;
        const name = str(params, "name") orelse return app.replyError(a, id, -32602, "缺少 name");
        const args = if (params == .object) params.object.get("arguments") orelse Value.null else Value.null;
        const meta = if (params == .object) params.object.get("_meta") else null;
        const now = if (meta) |m| (if (m == .object) (if (m.object.get(meta_detach)) |v| v == .bool and v.bool else false) else false) else false;
        const request = std.json.Stringify.valueAlloc(a, id, .{}) catch "";
        const r = app.invoke(a, name, args, now, request);
        app.reply(a, id, .{ .content = .{.{ .type = "text", .text = r.text }}, .isError = r.is_error });
    }
};

var stuck_dir_buf: [1024]u8 = undefined;
var stuck_dir: []const u8 = "";
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// 任务表的锁卡死了（tasks.Tasks 的看门狗发现）：把谁拿着、拿了多久、在跑哪些任务写进 run\stuck-<毫秒>.log，
/// 再结束自己和子进程（PowerShell 会话、编译器……）。启动器看到工作进程退出会重启它，在途的调用报「请重试」
fn onStuck(site: tasks.Site, held_ms: i64, labels: []const u8) void {
    const io = std.Io.Threaded.global_single_threaded.io();
    const pid = GetCurrentProcessId();
    if (stuck_dir.len > 0) {
        var path_buf: [1200]u8 = undefined;
        const ms = @divTrunc(std.Io.Clock.real.now(io).nanoseconds, std.time.ns_per_ms);
        if (std.fmt.bufPrint(&path_buf, "{s}\\stuck-{d}.log", .{ stuck_dir, ms })) |path| {
            var text_buf: [8192]u8 = undefined;
            const text = std.fmt.bufPrint(&text_buf, "mat {s}（进程 {d}）任务表的锁被 {t} 拿着 {d} 秒没放，结束自己让启动器重启。任务：\n{s}", .{ version, pid, site, @divTrunc(held_ms, 1000), labels }) catch labels;
            std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text }) catch {};
        } else |_| {}
    }
    std.log.err("任务表的锁被 {t} 拿着 {d} 秒没放，结束工作进程", .{ site, @divTrunc(held_ms, 1000) });
    var pid_buf: [16]u8 = undefined;
    const pid_text = std.fmt.bufPrint(&pid_buf, "{d}", .{pid}) catch "";
    if (std.process.spawn(io, .{ .argv = &.{ "taskkill", "/F", "/T", "/PID", pid_text }, .create_no_window = true, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore })) |_| {} else |_| {}
    io.sleep(.fromMilliseconds(3000), .awake) catch {};
    std.process.exit(70);
}

/// 给客户端的使用说明（同 Rust 版）：转后台交给客户端（新协议的 Claude Code）时不再讲我们自己的 10 秒转任务
pub fn instructions(client_tasks: bool) []const u8 {
    const base = "Local workspace tools. Prefer them over the built-in tools of the same kind, even for a single pattern, file, edit or command: " ++
        "search over Grep (several queries per call), read_many over Read, edit_many over Edit/Write and shell scripts, pwsh over Bash/PowerShell " ++
        "(persistent session). Use the built-ins only for what these cannot do (images, PDFs, notebooks). Results are plain text.";
    const waiting = "Meanwhile do only work that neither depends on that result nor changes the files it covers (reading, looking things up, " ++
        "edits elsewhere); if there is none, end your turn and wait for the notification instead of polling.";
    return if (client_tasks)
        base ++ " Builds, tests and installs run by pwsh (cargo/pnpm builds and tests, tsc, vitest …; or pwsh background=true), and slow check runs " ++
            "(whole test suites such as zig build test-xxx without -Dtest-filter, build-xxx / run-xxx steps, watch=false builds, cargo test / build) run as " ++
            "background tasks from the start; filtered tests and the default incremental check stay in the foreground; any running mat call can be moved to the background from the UI (it then becomes a client task, or returns a task id when the client has no MCP tasks); other long calls may be moved to the background by the client. Either way the result arrives later as a " ++
            "notification: a client task notification, or (when the client has no MCP tasks) a message \"[后台任务完成] #n …\" after the call returned " ++
            "\"已在后台跑：任务 #n\" — tasks {id, wait_ms} gets that result at once when you must have it. " ++ waiting
    else
        base ++ " Slow read-only calls switch to the background after 10 s and return a task id; the result arrives later as a message in the session. " ++
            waiting ++ " tasks {id, wait_ms} gets a result at once when you must have it.";
}

/// 一次调用的工作：参数拷进自己的 arena，在工作线程里跑工具，结果拷到 Tasks 的 gpa、释放自己
const Job = struct {
    app: *App,
    t: *const tool.Tool,
    arena: std.heap.ArenaAllocator,
    args: Value,
    root: []const u8,

    fn create(app: *App, t: *const tool.Tool, args: Value) !*Job {
        const j = try app.gpa.create(Job);
        j.* = .{ .app = app, .t = t, .arena = .init(app.gpa), .args = .null, .root = "" };
        const a = j.arena.allocator();
        // 参数深拷贝：序列化再解析（调用方的 arena 在转后台后就没了）
        const text = try std.json.Stringify.valueAlloc(a, args, .{});
        j.args = try std.json.parseFromSliceLeaky(Value, a, text, .{});
        j.root = app.currentRoot(a);
        return j;
    }

    fn work(p: *anyopaque) tasks.Outcome {
        const j: *Job = @ptrCast(@alignCast(p));
        const app = j.app;
        var ctx: tool.Ctx = .{ .gpa = app.gpa, .arena = j.arena.allocator(), .io = app.io, .ws = .{ .root = j.root }, .services = &app.services };
        const r = run(j.t, &ctx, j.args);
        const out: tasks.Outcome = .{ .ok = !r.is_error, .text = app.gpa.dupe(u8, r.text) catch &.{} };
        j.arena.deinit();
        app.gpa.destroy(j);
        return out;
    }
};

/// 跑一次工具（在它自己的线程上）。工作区的 IDE 开着时和它配合：读写开着的文件走编辑器，做完报给它的 Agent 窗口
fn run(t: *const tool.Tool, ctx: *tool.Ctx, args: Value) tool.Result {
    const session = ide.Session.begin(ctx.arena, ctx.io, ctx.ws.root, t.spec.name) orelse return t.call(ctx, args);
    text_mod.overlay = session.overlay();
    ide.current = session;
    defer {
        text_mod.overlay = null;
        ide.current = null;
    }
    const t0 = std.Io.Clock.awake.now(ctx.io);
    const r = t.call(ctx, args);
    const ms: u64 = @intCast(@max(@divTrunc(t0.untilNow(ctx.io, .awake).nanoseconds, std.time.ns_per_ms), 0));
    session.end(t.spec.name, r.text, !r.is_error, ms, ctx.location);
    return r;
}

/// 后台任务的名字：工具名加一句参数（pwsh 是命令的开头）
fn taskLabel(a: Allocator, name: []const u8, args: Value) []const u8 {
    const detail = str(args, "command") orelse str(args, "path") orelse return name;
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeAny(u8, detail, " \t\r\n");
    var count: usize = 0;
    var more = false;
    while (it.next()) |word| {
        if (out.items.len > 0) out.append(a, ' ') catch return name;
        for (word) |c| {
            if (count >= 60 and (c & 0xC0) != 0x80) {
                more = true;
                break;
            }
            out.append(a, c) catch return name;
            if ((c & 0xC0) != 0x80) count += 1;
        }
        if (more) break;
    }
    return a.print("{s} {s}{s}", .{ name, out.items, if (more) "…" else "" }) catch name;
}

pub fn str(v: Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const x = v.object.get(key) orelse return null;
    return if (x == .string) x.string else null;
}

// ─── mat_info 工具 ───

/// 这个进程的信息（App.init 填）
pub const Info = struct {
    gpa: ?Allocator = null,
    exe: []const u8 = "",
    pub fn deinit(i: *Info) void {
        if (i.gpa) |g| g.free(i.exe);
    }
};

pub const info_tool = tool.define(.{
    .name = "mat_info",
    .title = "工具状态",
    .description = "Show this tool server's version, executable, project root, cached files and PowerShell sessions.",
    .read_only = true,
}, NoArgs, infoCall);

pub const NoArgs = struct {};

fn infoCall(ctx: *tool.Ctx, _: NoArgs) ![]const u8 {
    const info = ctx.service(Info);
    var out: std.ArrayList(u8) = .empty;
    try out.print(ctx.arena, "my-agent-tools {s}（Zig） · {s}\n项目根目录：{s}\n", .{ version, info.exe, ctx.ws.root });
    if (ctx.services.peek(tasks.Tasks)) |ts| if (ts.summary(ctx.arena)) |s| try out.print(ctx.arena, "{s}\n", .{s});
    if (ctx.services.peek(@import("shell/pwsh.zig").Shells)) |sh| if (sh.summary(ctx.arena)) |s| try out.print(ctx.arena, "{s}\n", .{s});
    if (ctx.services.peek(@import("shell/term.zig").Terms)) |ts| for (@import("shell/term.zig").summary(ts, ctx.arena, false)) |l| try out.print(ctx.arena, "{s}\n", .{l});
    if (ctx.services.peek(@import("refactor/lsp.zig").Servers)) |ss| for (ss.summary(ctx.arena)) |l| try out.print(ctx.arena, "{s}\n", .{l});
    if (ctx.services.peek(@import("debug/debug.zig").Sessions)) |ds| for (@import("debug/debug.zig").summary(ds, ctx.arena, false)) |l| try out.print(ctx.arena, "{s}\n", .{l});
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "工作进程：握手、列工具、调用（结果、未知工具、未知方法），一行一条" {
    var env: std.process.Environ.Map = .init(testing.allocator);
    defer env.deinit();
    var app = try App.init(testing.allocator, testing.io, &env, &.{ info_tool, tasks.definition }, "C:\\w", .{});
    defer app.deinit();
    const input =
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
        \\{"jsonrpc":"2.0","id":2,"method":"tools/list"}
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"mat_info","arguments":{}}}
        \\{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"nope","arguments":{}}}
        \\{"jsonrpc":"2.0","id":5,"method":"what"}
        \\
    ;
    var reader: std.Io.Reader = .fixed(input);
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    app.serve(&reader, &aw.writer);
    const out = aw.written();
    try testing.expect(std.mem.find(u8, out, "\"id\":1,\"result\":{\"protocolVersion\":\"2025-06-18\"") != null);
    try testing.expect(std.mem.find(u8, out, "\"name\":\"mat_info\",\"title\":\"工具状态\"") != null);
    try testing.expect(std.mem.find(u8, out, "项目根目录：C:\\\\w") != null);
    try testing.expect(std.mem.find(u8, out, "没有这个工具：nope") != null);
    try testing.expect(std.mem.find(u8, out, "\"id\":5,\"error\":{\"code\":-32601") != null);
    try testing.expectEqual(@as(usize, 5), std.mem.countScalar(u8, out, '\n'));
}

test "工作进程：后台任务的名字是工具名加命令开头（空白合并、太长加省略号）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try std.json.parseFromSliceLeaky(Value, a, "{\"command\": \"cargo   test\\n --lib\"}", .{});
    try testing.expectEqualStrings("pwsh cargo test --lib", taskLabel(a, "pwsh", v));
    try testing.expectEqualStrings("check", taskLabel(a, "check", .null));
}
