//! DAP 客户端（通用协议插件，用户 2026-12-04 定：IDE 自己的 DAP 客户端，不经 mat；docs/design/ide.md）：一个 Client 对一次调试会话。
//! 语言插件给出适配器和 launch 参数（适配器自己的格式），每帧 `poll`；停下时客户端自己取调用栈、选中帧的作用域和变量。
//!
//!   const c = try dap.Client.start(gpa, &.{codelldb}, "--port", .{ .type = "lldb", .request = "launch", .program = exe }, .{});
//!   try c.setBreakpoints("C:/w/src/main.zig", &.{ 12, 30 });
//!   c.poll();                                   // 每帧
//!   if (c.state == .stopped) for (c.frames) |f| ...; c.variables(c.scopes[0].ref)
//!   try c.step(.next);
//!
//! 流程：initialize →（答复后）launch → 适配器发 initialized 事件 → 发各文件的断点和 configurationDone → 程序跑起来；
//! stopped 事件 → stackTrace → 选中的帧 scopes → 各作用域 variables。停下时取来的东西都在一个 arena 里，继续运行时整个扔掉
//! （代号 generation 加一，晚到的旧答复不要）。程序的输出（output 事件和适配器的标准输出）、求值结果、失败的请求都进 console。
//! 传输走 TCP（rpc.Transport.spawnTcp）：Windows 上被调试的程序继承适配器的标准输出，走 stdio 会和消息混在一起。
const std = @import("std");
const Allocator = std.mem.Allocator;
const rpc = @import("devtools").rpc;
const Value = std.json.Value;

pub const State = enum { starting, running, stopped, terminated };
pub const Frame = struct { id: i64, name: []const u8, path: ?[]const u8 = null, line: u32 = 0, column: u32 = 0 };
pub const Scope = struct { name: []const u8, ref: i64, expensive: bool = false };
/// ref 不是 0 时有子项（`expand(ref)` 取）
pub const Variable = struct { name: []const u8, value: []const u8, type: ?[]const u8 = null, ref: i64 = 0 };
/// line 是调用方给的行，actual 是适配器实际放的行（设在空行、注释上时会挪到下一句）
pub const Breakpoint = struct { line: u32, verified: bool = false, actual: ?u32 = null };
pub const Step = enum { next, stepIn, stepOut };
/// 求值的场合：watch / hover 按表达式求值；repl 交给适配器的控制台（CodeLLDB 默认当 LLDB 命令，表达式要加 ?）
pub const EvalContext = enum { watch, repl, hover };

pub const Options = struct {
    notify: ?*const fn () void = null,
    adapter_id: []const u8 = "lldb",
};

const Pending = union(enum) {
    initialize,
    launch,
    set_breakpoints: []u8,
    stack_trace: u64,
    scopes: u64,
    variables: struct { generation: u64, ref: i64 },
    evaluate,
    other,
};

/// console 最多留这么多（超了扔掉前一半）
const console_limit = 256 * 1024;

pub const Client = struct {
    gpa: Allocator,
    t: *rpc.Transport,
    seq: i64 = 1,
    pending: std.AutoHashMapUnmanaged(i64, Pending) = .empty,
    /// launch 的参数（JSON），initialize 答复后发
    launch_args: []u8,
    /// 文件 → 断点（调用方给的行，适配器答复后记下是否生效）
    breakpoints: std.StringArrayHashMapUnmanaged([]Breakpoint) = .empty,
    /// 收到 initialized、发过 configurationDone：之后改的断点马上发
    configured: bool = false,
    state: State = .starting,
    exit_code: ?i64 = null,
    thread_id: i64 = 0,
    /// 停下的原因（breakpoint / step / exception / pause ……）
    reason: []const u8 = "",
    /// 停下时取来的东西（继续运行时整个扔掉）
    stop_arena: std.heap.ArenaAllocator,
    generation: u64 = 0,
    frames: []const Frame = &.{},
    selected: usize = 0,
    scopes: []const Scope = &.{},
    vars: std.AutoHashMapUnmanaged(i64, []const Variable) = .empty,
    console: std.ArrayList(u8) = .empty,
    /// 最近一次求值：表达式和结果（或出错的原因），变量窗格顶上显示
    eval_expr: std.ArrayList(u8) = .empty,
    eval_result: std.ArrayList(u8) = .empty,
    eval_failed: bool = false,
    /// 任何界面要刷新的变化都加一
    revision: u64 = 0,

    /// 起适配器（argv 后面接 port_flag 和端口号）、连上、发 initialize；launch_args 是适配器自己的 launch 参数
    pub fn start(gpa: Allocator, argv: []const []const u8, port_flag: []const u8, launch_args: anytype, o: Options) !*Client {
        const c = try gpa.create(Client);
        errdefer gpa.destroy(c);
        const args = try std.json.Stringify.valueAlloc(gpa, launch_args, .{ .emit_null_optional_fields = false });
        errdefer gpa.free(args);
        const t = try rpc.Transport.spawnTcp(gpa, argv, port_flag, .{ .notify = o.notify });
        errdefer t.deinit();
        c.* = .{ .gpa = gpa, .t = t, .launch_args = args, .stop_arena = .init(gpa) };
        try c.request("initialize", .{
            .clientID = "zig-world",
            .clientName = "zig-world IDE",
            .adapterID = o.adapter_id,
            .locale = "zh-cn",
            .linesStartAt1 = true,
            .columnsStartAt1 = true,
            .pathFormat = "path",
            .supportsVariableType = true,
            .supportsRunInTerminalRequest = false,
        }, .initialize);
        return c;
    }

    pub fn deinit(c: *Client) void {
        if (c.state != .terminated) c.request("disconnect", .{ .terminateDebuggee = true }, .other) catch {};
        c.t.deinit();
        var it = c.pending.valueIterator();
        while (it.next()) |p| if (p.* == .set_breakpoints) c.gpa.free(p.set_breakpoints);
        c.pending.deinit(c.gpa);
        for (c.breakpoints.keys(), c.breakpoints.values()) |k, v| {
            c.gpa.free(k);
            c.gpa.free(v);
        }
        c.breakpoints.deinit(c.gpa);
        c.gpa.free(c.launch_args);
        c.stop_arena.deinit();
        c.console.deinit(c.gpa);
        c.eval_expr.deinit(c.gpa);
        c.eval_result.deinit(c.gpa);
        c.gpa.destroy(c);
    }

    /// 适配器还在
    pub fn alive(c: *const Client) bool {
        return c.t.alive.load(.acquire);
    }

    fn request(c: *Client, command: []const u8, args: anytype, p: Pending) !void {
        const seq = c.seq;
        c.seq += 1;
        const body = try std.json.Stringify.valueAlloc(c.gpa, .{ .seq = seq, .type = "request", .command = command, .arguments = args }, .{});
        defer c.gpa.free(body);
        try c.pending.put(c.gpa, seq, p);
        c.t.send(body) catch |e| {
            _ = c.pending.remove(seq);
            return e;
        };
    }

    /// 设一个文件的断点（整个文件的一组，行号从 1 起）；还没配置就先记着，收到 initialized 时一起发
    pub fn setBreakpoints(c: *Client, path: []const u8, lines: []const u32) !void {
        const list = try c.gpa.alloc(Breakpoint, lines.len);
        for (list, lines) |*b, l| b.* = .{ .line = l };
        const gop = try c.breakpoints.getOrPut(c.gpa, path);
        if (gop.found_existing) c.gpa.free(gop.value_ptr.*) else gop.key_ptr.* = try c.gpa.dupe(u8, path);
        gop.value_ptr.* = list;
        c.revision +%= 1;
        if (c.configured) try c.sendBreakpoints(gop.key_ptr.*, list);
    }

    fn sendBreakpoints(c: *Client, path: []const u8, list: []const Breakpoint) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const items = try a.alloc(struct { line: u32 }, list.len);
        for (items, list) |*i, b| i.* = .{ .line = b.line };
        try c.request("setBreakpoints", .{ .source = .{ .path = path }, .breakpoints = items }, .{ .set_breakpoints = try c.gpa.dupe(u8, path) });
    }

    /// 一个文件现在的断点（含是否生效）
    pub fn breakpointsOf(c: *const Client, path: []const u8) []const Breakpoint {
        return c.breakpoints.get(path) orelse &.{};
    }

    /// 停下时取来的东西扔掉（继续运行、再次停下时）
    fn dropStop(c: *Client) void {
        c.generation += 1;
        c.frames = &.{};
        c.scopes = &.{};
        c.selected = 0;
        c.vars = .empty;
        _ = c.stop_arena.reset(.retain_capacity);
        c.revision +%= 1;
    }

    /// 继续运行
    pub fn @"continue"(c: *Client) !void {
        if (c.state != .stopped) return;
        try c.request("continue", .{ .threadId = c.thread_id }, .other);
        c.state = .running;
        c.dropStop();
    }

    /// 单步跳过 / 进入 / 跳出
    pub fn step(c: *Client, s: Step) !void {
        if (c.state != .stopped) return;
        try c.request(@tagName(s), .{ .threadId = c.thread_id }, .other);
        c.state = .running;
        c.dropStop();
    }

    pub fn pause(c: *Client) !void {
        if (c.state != .running) return;
        try c.request("pause", .{ .threadId = c.thread_id }, .other);
    }

    /// 选一帧：取它的作用域和变量
    pub fn selectFrame(c: *Client, index: usize) !void {
        if (index >= c.frames.len) return;
        c.selected = index;
        c.scopes = &.{};
        c.revision +%= 1;
        try c.request("scopes", .{ .frameId = c.frames[index].id }, .{ .scopes = c.generation });
    }

    /// 取一个变量的子项（已经有了就不再取）
    pub fn expand(c: *Client, ref: i64) !void {
        if (ref == 0 or c.vars.contains(ref)) return;
        try c.request("variables", .{ .variablesReference = ref }, .{ .variables = .{ .generation = c.generation, .ref = ref } });
    }

    /// 取到了的子项；还没取到是 null
    pub fn variables(c: *const Client, ref: i64) ?[]const Variable {
        return c.vars.get(ref);
    }

    /// 在选中的帧里求值（调试控制台），结果进 console
    pub fn evaluate(c: *Client, expression: []const u8, context: EvalContext) !void {
        c.appendConsole("> ");
        c.appendConsole(expression);
        c.appendConsole("\n");
        c.eval_expr.clearRetainingCapacity();
        try c.eval_expr.appendSlice(c.gpa, expression);
        c.eval_result.clearRetainingCapacity();
        c.eval_failed = false;
        const frame: ?i64 = if (c.selected < c.frames.len) c.frames[c.selected].id else null;
        try c.request("evaluate", .{ .expression = expression, .frameId = frame, .context = @tagName(context) }, .evaluate);
    }

    /// 结束调试（连被调试的程序一起）
    pub fn disconnect(c: *Client) !void {
        if (c.state == .terminated) return;
        try c.request("disconnect", .{ .terminateDebuggee = true }, .other);
    }

    fn appendConsole(c: *Client, text: []const u8) void {
        if (c.console.items.len + text.len > console_limit) {
            const keep = c.console.items.len / 2;
            @memmove(c.console.items[0..keep], c.console.items[c.console.items.len - keep ..]);
            c.console.shrinkRetainingCapacity(keep);
        }
        rpc.appendValidUtf8(c.gpa, &c.console, text) catch {};
        c.revision +%= 1;
    }

    /// 取消息和程序的输出（每帧调）
    pub fn poll(c: *Client) void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const out = c.t.takeOutput(a);
        if (out.len > 0) c.appendConsole(out);
        for (c.t.take(a)) |body| c.handle(a, body);
        if (!c.alive() and c.state != .terminated) {
            c.state = .terminated;
            c.revision +%= 1;
        }
    }

    fn handle(c: *Client, a: Allocator, body: []const u8) void {
        const msg = std.json.parseFromSliceLeaky(Value, a, body, .{}) catch return;
        if (msg != .object) return;
        const kind = str(msg, "type") orelse return;
        if (std.mem.eql(u8, kind, "response")) {
            const seq = int(msg, "request_seq") orelse return;
            const p = (c.pending.fetchRemove(seq) orelse return).value;
            defer if (p == .set_breakpoints) c.gpa.free(p.set_breakpoints);
            const ok = if (msg.object.get("success")) |s| s == .bool and s.bool else false;
            if (!ok) return c.failed(p, str(msg, "command") orelse "?", str(msg, "message") orelse "");
            c.onResponse(p, msg.object.get("body") orelse .null);
        } else if (std.mem.eql(u8, kind, "event")) {
            c.onEvent(str(msg, "event") orelse return, msg.object.get("body") orelse .null);
        } else if (std.mem.eql(u8, kind, "request")) {
            // 适配器反过来的请求（runInTerminal、startDebugging）：不支持
            const reply = std.json.Stringify.valueAlloc(a, .{ .seq = c.seq, .type = "response", .request_seq = int(msg, "seq") orelse 0, .success = false, .command = str(msg, "command") orelse "" }, .{}) catch return;
            c.seq += 1;
            c.t.send(reply) catch {};
        }
    }

    fn failed(c: *Client, p: Pending, command: []const u8, message: []const u8) void {
        // 停下时自己发的取数请求在继续运行时会被适配器取消（<cancelled>），不算错
        switch (p) {
            .stack_trace, .scopes, .variables => return,
            else => {},
        }
        // 求值失败是常事（名字写错），只写原因
        var buf: [512]u8 = undefined;
        c.appendConsole(if (p == .evaluate) std.mem.print(&buf, "{s}\n", .{message}) catch message else std.mem.print(&buf, "[{s} 失败] {s}\n", .{ command, message }) catch message);
        if (p == .initialize or p == .launch) c.state = .terminated;
        if (p == .evaluate) {
            c.eval_result.clearRetainingCapacity();
            rpc.appendValidUtf8(c.gpa, &c.eval_result, message) catch {};
            c.eval_failed = true;
        }
    }

    fn onResponse(c: *Client, p: Pending, body: Value) void {
        const sa = c.stop_arena.allocator();
        switch (p) {
            .initialize => {
                // 参数是现成的 JSON：直接拼进消息
                const seq = c.seq;
                c.seq += 1;
                const msg = c.gpa.print("{{\"seq\":{d},\"type\":\"request\",\"command\":\"launch\",\"arguments\":{s}}}", .{ seq, c.launch_args }) catch return;
                defer c.gpa.free(msg);
                c.pending.put(c.gpa, seq, .launch) catch return;
                c.t.send(msg) catch {};
            },
            .set_breakpoints => |path| {
                const list = c.breakpoints.get(path) orelse return;
                const got = arr(body, "breakpoints");
                if (got.len != list.len) return;
                for (list, got) |*b, g| {
                    b.verified = if (g == .object) (if (g.object.get("verified")) |v| v == .bool and v.bool else false) else false;
                    if (int(g, "line")) |l| if (l > 0) {
                        b.actual = @intCast(l);
                    };
                }
                c.revision +%= 1;
            },
            .stack_trace => |gen| {
                if (gen != c.generation) return;
                const raw = arr(body, "stackFrames");
                const frames = sa.alloc(Frame, raw.len) catch return;
                var first_source: ?usize = null;
                for (frames, raw, 0..) |*f, r, i| {
                    const source = if (r == .object) r.object.get("source") else null;
                    const path = if (source) |s| str(s, "path") else null;
                    f.* = .{
                        .id = int(r, "id") orelse 0,
                        .name = sa.dupe(u8, str(r, "name") orelse "?") catch "?",
                        .path = if (path) |s| sa.dupe(u8, s) catch null else null,
                        .line = @intCast(@max(0, int(r, "line") orelse 0)),
                        .column = @intCast(@max(0, int(r, "column") orelse 0)),
                    };
                    if (first_source == null and f.path != null) first_source = i;
                }
                c.frames = frames;
                c.revision +%= 1;
                // 默认选第一个有源码的帧（停在系统库里时跳到能看的那帧）
                if (frames.len > 0) c.selectFrame(first_source orelse 0) catch {};
            },
            .scopes => |gen| {
                if (gen != c.generation) return;
                const raw = arr(body, "scopes");
                const scopes = sa.alloc(Scope, raw.len) catch return;
                for (scopes, raw) |*s, r| s.* = .{
                    .name = sa.dupe(u8, str(r, "name") orelse "?") catch "?",
                    .ref = int(r, "variablesReference") orelse 0,
                    .expensive = if (r == .object) (if (r.object.get("expensive")) |v| v == .bool and v.bool else false) else false,
                };
                c.scopes = scopes;
                c.revision +%= 1;
                for (scopes) |s| if (!s.expensive) c.expand(s.ref) catch {};
            },
            .variables => |v| {
                if (v.generation != c.generation) return;
                const raw = arr(body, "variables");
                const list = sa.alloc(Variable, raw.len) catch return;
                for (list, raw) |*x, r| x.* = .{
                    .name = sa.dupe(u8, str(r, "name") orelse "?") catch "?",
                    .value = sa.dupe(u8, str(r, "value") orelse "") catch "",
                    .type = if (str(r, "type")) |s| sa.dupe(u8, s) catch null else null,
                    .ref = int(r, "variablesReference") orelse 0,
                };
                c.vars.put(sa, v.ref, list) catch return;
                c.revision +%= 1;
            },
            .evaluate => {
                const result = str(body, "result") orelse "";
                c.appendConsole(result);
                c.appendConsole("\n");
                c.eval_result.clearRetainingCapacity();
                rpc.appendValidUtf8(c.gpa, &c.eval_result, result) catch {};
            },
            .launch, .other => {},
        }
    }

    fn onEvent(c: *Client, event: []const u8, body: Value) void {
        const eql = std.mem.eql;
        if (eql(u8, event, "initialized")) {
            for (c.breakpoints.keys(), c.breakpoints.values()) |k, v| c.sendBreakpoints(k, v) catch {};
            c.request("setExceptionBreakpoints", .{ .filters = [_][]const u8{} }, .other) catch {};
            c.request("configurationDone", null, .other) catch {};
            c.configured = true;
            c.state = .running;
            c.revision +%= 1;
        } else if (eql(u8, event, "stopped")) {
            c.dropStop();
            c.state = .stopped;
            if (int(body, "threadId")) |id| c.thread_id = id;
            c.reason = c.stop_arena.allocator().dupe(u8, str(body, "reason") orelse "") catch "";
            c.request("stackTrace", .{ .threadId = c.thread_id, .startFrame = 0, .levels = 64 }, .{ .stack_trace = c.generation }) catch {};
        } else if (eql(u8, event, "continued")) {
            if (c.state == .stopped) c.dropStop();
            c.state = .running;
        } else if (eql(u8, event, "output")) {
            const category = str(body, "category") orelse "console";
            if (!eql(u8, category, "telemetry")) c.appendConsole(str(body, "output") orelse "");
        } else if (eql(u8, event, "exited")) {
            c.exit_code = int(body, "exitCode");
            c.revision +%= 1;
        } else if (eql(u8, event, "terminated")) {
            c.state = .terminated;
            c.dropStop();
        } else if (eql(u8, event, "thread")) {
            // 第一个线程当主线程（pause 要线程号）
            if (c.thread_id == 0) if (int(body, "threadId")) |id| {
                c.thread_id = id;
            };
        }
    }
};

fn str(v: Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const x = v.object.get(key) orelse return null;
    return if (x == .string) x.string else null;
}

fn int(v: Value, key: []const u8) ?i64 {
    if (v != .object) return null;
    const x = v.object.get(key) orelse return null;
    return if (x == .integer) x.integer else null;
}

fn arr(v: Value, key: []const u8) []const Value {
    if (v != .object) return &.{};
    const x = v.object.get(key) orelse return &.{};
    return if (x == .array) x.array.items else &.{};
}

/// kernel 插件：管着各语言插件起的调试会话，每帧给它们 poll（ide 的 Tick），插件停下时全部结束。
/// 语言插件 inject 它：`const c = try sessions.start(&.{codelldb}, "--port", launch_args);`
pub const Sessions = struct {
    gpa: Allocator,
    notify: ?*const fn () void = null,
    clients: std.ArrayList(*Client) = .empty,

    pub fn start(s: *Sessions, argv: []const []const u8, port_flag: []const u8, launch_args: anytype) !*Client {
        const c = try Client.start(s.gpa, argv, port_flag, launch_args, .{ .notify = s.notify });
        errdefer c.deinit();
        try s.clients.append(s.gpa, c);
        return c;
    }

    /// 结束一个（连被调试的程序）
    pub fn stop(s: *Sessions, c: *Client) void {
        for (s.clients.items, 0..) |x, i| if (x == c) {
            _ = s.clients.swapRemove(i);
            c.deinit();
            return;
        };
    }

    pub fn pollAll(s: *Sessions, _: void) void {
        for (s.clients.items) |c| c.poll();
    }
};

pub const Plugin = struct {
    const ide = @import("ide");
    const kernel = @import("core").kernel;
    pub const name = "dap";
    pub const inject = .{ide.Registry};
    pub const Service = Sessions;
    pub const Config = struct {};
    /// 叫醒界面的函数（IDE 启动前设成 platform.wake）
    pub var wake: ?*const fn () void = null;

    pub fn init(self: *Sessions, ctx: kernel.Ctx(@This()), _: Config) !void {
        self.* = .{ .gpa = ctx.gpa(), .notify = wake };
        try ctx.get(ide.Registry).addTick(ctx.scope, .{ .id = "dap.poll", .run = .of(self, Sessions.pollAll) });
    }

    pub fn deinit(self: *Sessions, _: kernel.Ctx(@This())) void {
        for (self.clients.items) |c| c.deinit();
        self.clients.deinit(self.gpa);
    }
};

// ───────────── 测试 ─────────────

const testing = std.testing;

/// 轮询到 ok(c) 为真，最多等 seconds 秒
fn waitFor(c: *Client, seconds: u32, comptime ok: fn (*Client) bool) !void {
    for (0..seconds * 100) |_| {
        c.poll();
        if (ok(c)) return;
        try testing.io.sleep(.fromMilliseconds(10), .awake);
    }
    std.debug.print("等不到：state={t} console=\n{s}\n", .{ c.state, c.console.items });
    return error.Timeout;
}

test "接 CodeLLDB：在断点停下，调用栈、局部变量、求值、单步、继续到结束、程序输出（没装 CodeLLDB 时跳过）" {
    const gpa = testing.allocator;
    const io = testing.io;
    const local = testing.environ.getAlloc(gpa, "LOCALAPPDATA") catch return error.SkipZigTest;
    defer gpa.free(local);
    const codelldb = try std.Io.Dir.path.join(gpa, &.{ local, "my-agent-tools", "adapters", "codelldb", "extension", "adapter", "codelldb.exe" });
    defer gpa.free(codelldb);
    const zig = try std.Io.Dir.path.join(gpa, &.{ local, "zig", "0.17.1", "zig.exe" });
    defer gpa.free(zig);
    std.Io.Dir.cwd().access(io, codelldb, .{}) catch return error.SkipZigTest;
    std.Io.Dir.cwd().access(io, zig, .{}) catch return error.SkipZigTest;

    // 被调试的小程序（LLVM 后端才有调试信息；断点在返回非 void 的函数里，不修补 PDB 也看得到变量）
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\const std = @import("std");
        \\fn add(a: i32, b: i32) i32 {
        \\    const sum = a + b;
        \\    return sum * 2;
        \\}
        \\pub fn main(init: std.process.Init) !void {
        \\    const r = add(1, 2);
        \\    try std.Io.File.stdout().writeStreamingAll(init.io, if (r == 6) "dap-ok\n" else "dap-bad\n");
        \\}
        \\
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "dbg.zig", .data = source });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir);
    const src = try std.Io.Dir.path.join(gpa, &.{ dir, "dbg.zig" });
    defer gpa.free(src);
    const exe = try std.Io.Dir.path.join(gpa, &.{ dir, "dbg.exe" });
    defer gpa.free(exe);
    const emit = try std.mem.concat(gpa, u8, &.{ "-femit-bin=", exe });
    defer gpa.free(emit);
    const built = try std.process.run(gpa, io, .{ .argv = &.{ zig, "build-exe", src, "-fllvm", "-flld", emit }, .cwd = .{ .path = dir } });
    defer gpa.free(built.stdout);
    defer gpa.free(built.stderr);
    if (!built.term.success()) {
        std.debug.print("{s}\n", .{built.stderr});
        return error.BuildFailed;
    }

    const c = try Client.start(gpa, &.{codelldb}, "--port", .{ .type = "lldb", .request = "launch", .program = exe, .cwd = dir, .terminal = "console", .stopOnEntry = false }, .{});
    defer c.deinit();
    errdefer {
        std.debug.print("state={t} reason={s} exit={?d} selected={d}\n", .{ c.state, c.reason, c.exit_code, c.selected });
        for (c.frames) |f| std.debug.print("  frame {s} {?s}:{d}\n", .{ f.name, f.path, f.line });
        for (c.breakpointsOf(src)) |b| std.debug.print("  bp {d} verified={}\n", .{ b.line, b.verified });
        std.debug.print("console:\n{s}\n", .{c.console.items});
    }
    try c.setBreakpoints(src, &.{3});
    try waitFor(c, 30, struct {
        fn f(x: *Client) bool {
            return x.state == .stopped and x.frames.len > 0 and x.scopes.len > 0 and x.variables(x.scopes[0].ref) != null;
        }
    }.f);
    try testing.expect(c.breakpointsOf(src)[0].verified);
    const top = c.frames[c.selected];
    try testing.expect(std.mem.find(u8, top.name, "add") != null);
    try testing.expectEqual(@as(u32, 3), top.line);
    const locals = c.variables(c.scopes[0].ref).?;
    var a_value: ?[]const u8 = null;
    for (locals) |v| if (std.mem.eql(u8, v.name, "a")) {
        a_value = v.value;
    };
    try testing.expectEqualStrings("1", a_value orelse return error.NoLocal);
    // 单步到下一行：sum 算好了
    try c.step(.next);
    try waitFor(c, 20, struct {
        fn f(x: *Client) bool {
            return x.state == .stopped and x.frames.len > 0 and x.frames[x.selected].line == 4;
        }
    }.f);
    const before = c.console.items.len;
    try c.evaluate("sum", .watch);
    try waitFor(c, 10, struct {
        fn f(x: *Client) bool {
            return std.mem.find(u8, x.console.items, "> sum\n3") != null;
        }
    }.f);
    try testing.expect(c.console.items.len > before);
    try c.@"continue"();
    try waitFor(c, 20, struct {
        fn f(x: *Client) bool {
            return x.state == .terminated and std.mem.find(u8, x.console.items, "dap-ok") != null;
        }
    }.f);
    try testing.expectEqual(@as(?i64, 0), c.exit_code);
}
