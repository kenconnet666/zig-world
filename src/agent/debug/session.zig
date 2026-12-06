//! 一个调试会话：调试适配器进程 + 一条或几条 DAP 连接（同 Rust 版 mat 的 debug/session.rs）。
//! - CodeLLDB（Zig、Rust）：一条连接；被调试的程序继承适配器的标准输入输出，程序输出就是适配器的输出
//!  （标准错误里 CodeLLDB 自己的日志由 rpc.AdapterLogFilter 滤掉）。
//! - js-debug（Node / TypeScript）：根连接 + 每个被调试的 Node 进程一条子连接（适配器发 startDebugging，我们再连一次同一个端口）；
//!   Node 进程由我们起（runInTerminal，标准输入输出走管道），适配器自己的输出都是日志、不要。
//!
//! 消息经 TCP（rpc.Transport）。一个线程一直取各连接的消息：`initialized` 时另起线程下断点并 `configurationDone`
//!（适配器按顺序处理请求，在取消息的线程里等就互相等死），`stopped` / `terminated` 改状态并叫醒等着的工具调用。
//! 工具调用的请求在自己的线程里发、等答复（默认发给停着的那条连接）。
//! tty 模式：适配器叫我们在终端里起进程（CodeLLDB 的 terminal: integrated 起 codelldb-launch，程序跑在它的控制台里；
//! js-debug 的 Node 进程），我们放进伪终端（term 包），看屏幕、按键。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const rpc = @import("devtools").rpc;
const term = @import("devtools").term;
const procs = @import("../shell/procs.zig");

pub const Lang = enum {
    rust,
    /// Zig：和 Rust 一样走 CodeLLDB（LLVM 后端编出的 PDB）
    zig,
    node,

    pub fn name(l: Lang) []const u8 {
        return @tagName(l);
    }

    /// 本机程序：CodeLLDB 调
    pub fn native(l: Lang) bool {
        return l != .node;
    }
};

pub const Bp = struct {
    line: u32,
    condition: ?[]const u8 = null,
    hit: ?[]const u8 = null,
    log: ?[]const u8 = null,
    /// run_to 用的临时断点，停下后去掉
    temp: bool = false,
};

pub const BpStatus = struct { verified: bool = false, actual_line: ?u32 = null, message: ?[]const u8 = null };

pub const Stop = struct { conn: usize = 0, thread: i64 = 0, reason: []const u8 = "", description: ?[]const u8 = null, text: ?[]const u8 = null };

pub const State = enum { starting, running, stopped, ended, failed };

pub const LaunchSpec = struct {
    lang: Lang,
    target: []const u8,
    /// 适配器的命令（CodeLLDB：[codelldb]，端口用 --port；js-debug：[node, dapDebugServer.js]，端口是位置参数）
    adapter: []const []const u8,
    /// launch 或 attach 的配置（JSON 文字，已经合并好用户给的 config）
    config: []const u8,
    exception_filters: []const []const u8 = &.{},
    breakpoints: []const FileBps = &.{},
    /// 被调试的程序跑在伪终端里（isatty 为真），看屏幕、按键
    tty: bool = false,
};

pub const FileBps = struct { path: []const u8, list: []const Bp };

const output_keep = 2000;
pub const request_ms: u64 = 30_000;

const Conn = struct {
    t: *rpc.Transport,
    launch_seq: i64 = 0,
    /// 答复：请求编号 → 整条消息的 JSON 文字（gpa）
    responses: std.AutoHashMapUnmanaged(i64, []u8) = .empty,
};

/// 我们替 js-debug 起的进程（runInTerminal）
const Launched = struct { child: std.process.Child, pid: u32, readers: [2]?std.Thread = .{ null, null } };

pub const Session = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    id: []const u8,
    lang: Lang,
    target: []const u8,
    started: std.Io.Timestamp,
    pump: std.Thread,
    quit: std.atomic.Value(bool) = .init(false),
    /// 会话表一份，正在用它的调用各一份；减到 0 时释放
    refs: std.atomic.Value(u32) = .init(1),

    lock: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    /// 长期的东西（断点、停下的原因……）
    arena: std.heap.ArenaAllocator,
    conns: std.ArrayList(*Conn) = .empty,
    seq: i64 = 1,
    state: State = .starting,
    stop: Stop = .{},
    failure: []const u8 = "",
    exit_code: ?i64 = null,
    /// 每次停下、结束、失败加一：等的人比较它
    changes: u64 = 0,
    /// 程序输出（gpa），只留最近 output_keep 行；seen 是看过的（绝对行号）
    output: std.ArrayList([]u8) = .empty,
    dropped: usize = 0,
    seen: usize = 0,
    partial: std.ArrayList(u8) = .empty,
    /// 原生调试 repl 求值时 LLDB 命令的输出：CodeLLDB 把它当 console 输出事件发（先于求值的回复），平时丢掉，求值期间收在这里（gpa）
    console: ?std.ArrayList(u8) = null,
    notes: std.ArrayList([]u8) = .empty,
    breakpoints: std.ArrayList(FileBps) = .empty,
    bp_status: std.ArrayList(struct { path: []const u8, line: u32, status: BpStatus }) = .empty,
    exception_filters: []const []const u8 = &.{},
    launched: std.ArrayList(*Launched) = .empty,
    /// 标准输入还没接上（Node 的进程要等 js-debug 来要）时先攒着
    stdin_pending: std.ArrayList(u8) = .empty,
    stdin_eof: bool = false,
    stdin_closed: bool = false,
    tty: bool = false,
    /// tty 模式下被调试程序所在的伪终端
    pty: ?*term.Pty = null,

    fn io(s: *Session) std.Io {
        return s.threaded.io();
    }

    /// 起适配器、连上、initialize、发 launch / attach（不等它的答复：CodeLLDB 要等 configurationDone 才回）
    pub fn start(gpa: Allocator, id: []const u8, spec: LaunchSpec, why: *[]const u8, why_a: Allocator) !*Session {
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);
        s.* = .{ .gpa = gpa, .threaded = .init(gpa, .{ .environ = rpc.inherited_environ }), .id = undefined, .lang = spec.lang, .target = undefined, .started = undefined, .pump = undefined, .arena = .init(gpa) };
        errdefer s.threaded.deinit();
        errdefer s.arena.deinit();
        const sa = s.arena.allocator();
        s.started = std.Io.Clock.awake.now(s.io());
        s.id = try sa.dupe(u8, id);
        s.target = try sa.dupe(u8, spec.target);
        s.exception_filters = try dupeStrings(sa, spec.exception_filters);
        s.tty = spec.tty;
        for (spec.breakpoints) |fb| try s.breakpoints.append(sa, .{ .path = try sa.dupe(u8, fb.path), .list = try dupeBps(sa, fb.list) });
        const t = (if (spec.lang.native())
            rpc.Transport.spawnTcp(gpa, spec.adapter, "--port", .{})
        else
            rpc.Transport.spawnTcp(gpa, spec.adapter, "", .{ .after_port = &.{"127.0.0.1"} })) catch |e| {
            why.* = try why_a.print("起不来调试适配器（{s}）：{t}", .{ spec.adapter[spec.adapter.len - 1], e });
            return error.AdapterFailed;
        };
        const root = try gpa.create(Conn);
        root.* = .{ .t = t };
        try s.conns.append(gpa, root);
        errdefer s.closeConns();
        s.pump = try std.Thread.spawn(.{}, pumpLoop, .{s});
        errdefer {
            s.quit.store(true, .release);
            s.pump.join();
        }
        try s.openConn(0, spec.config, why, why_a);
        return s;
    }

    /// 连接 index 上 initialize，再发 launch / attach（不等答复）
    fn openConn(s: *Session, index: usize, config_json: []const u8, why: *[]const u8, why_a: Allocator) !void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        _ = try s.requestOn(a, index, "initialize", .{
            .clientID = "mat",
            .clientName = "my-agent-tools",
            .adapterID = if (s.lang.native()) "lldb" else "pwa-node",
            .locale = "zh-cn",
            .linesStartAt1 = true,
            .columnsStartAt1 = true,
            .pathFormat = "path",
            .supportsVariableType = true,
            .supportsVariablePaging = false,
            .supportsRunInTerminalRequest = s.lang == .node or s.tty,
            .supportsStartDebuggingRequest = true,
            .supportsProgressReporting = false,
            .supportsMemoryReferences = false,
        }, 20_000, why, why_a);
        const config = try std.json.parseFromSliceLeaky(Value, a, config_json, .{});
        const kind = if (get(config, "request") == .string) get(config, "request").string else "launch";
        s.lock.lockUncancelable(s.io());
        const c = s.conns.items[index];
        c.launch_seq = s.seq;
        s.seq += 1;
        const seq = c.launch_seq;
        s.lock.unlock(s.io());
        const body = try std.json.Stringify.valueAlloc(a, .{ .seq = seq, .type = "request", .command = kind, .arguments = config }, .{});
        c.t.send(body) catch return error.AdapterExited;
    }

    fn closeConns(s: *Session) void {
        for (s.conns.items) |c| {
            c.t.deinit();
            var it = c.responses.valueIterator();
            while (it.next()) |v| s.gpa.free(v.*);
            c.responses.deinit(s.gpa);
            s.gpa.destroy(c);
        }
        s.conns.deinit(s.gpa);
    }

    /// 放掉一份引用；最后一份时结束适配器（连同被调试的程序）、释放
    pub fn release(s: *Session) void {
        if (s.refs.fetchSub(1, .acq_rel) != 1) return;
        s.end();
        s.quit.store(true, .release);
        s.pump.join();
        // 子连接先关（根连接的进程已经结束）
        std.mem.reverse(*Conn, s.conns.items);
        s.closeConns();
        for (s.launched.items) |l| {
            for (l.readers) |r| if (r) |th| th.join();
            s.gpa.destroy(l);
        }
        s.launched.deinit(s.gpa);
        if (s.pty) |p| p.deinit();
        for (s.output.items) |l| s.gpa.free(l);
        s.output.deinit(s.gpa);
        s.partial.deinit(s.gpa);
        if (s.console) |*c| c.deinit(s.gpa);
        s.stdin_pending.deinit(s.gpa);
        for (s.notes.items) |n| s.gpa.free(n);
        s.notes.deinit(s.gpa);
        s.arena.deinit();
        s.threaded.deinit();
        s.gpa.destroy(s);
    }

    /// 结束调试：各连接 disconnect（terminateDebuggee），再结束我们起的进程和适配器的进程树
    pub fn end(s: *Session) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        s.lock.lockUncancelable(s.io());
        const n = s.conns.items.len;
        s.lock.unlock(s.io());
        var i = n;
        while (i > 0) {
            i -= 1;
            if (!s.connAlive(i)) continue;
            var why: []const u8 = "";
            _ = s.requestOn(arena.allocator(), i, "disconnect", .{ .terminateDebuggee = true }, 3000, &why, arena.allocator()) catch {};
        }
        s.lock.lockUncancelable(s.io());
        for (s.launched.items) |l| if (l.pid != 0) procs.killTree(s.gpa, s.io(), l.pid);
        if (s.pty) |p| procs.killTree(s.gpa, s.io(), p.pid);
        const root = s.conns.items[0].t;
        s.lock.unlock(s.io());
        if (procs.pidOf(&root.child)) |pid| procs.killTree(s.gpa, s.io(), pid);
    }

    fn connAlive(s: *Session, index: usize) bool {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        return index < s.conns.items.len and s.conns.items[index].t.alive.load(.acquire);
    }

    pub fn alive(s: *Session) bool {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        return s.state != .ended and s.state != .failed and s.conns.items[0].t.alive.load(.acquire);
    }

    // ───────────── 收发 ─────────────

    /// 请求默认发给哪条连接：停着的那条，否则最后开的还活着的（js-debug 真正跑程序的是子连接）
    fn currentConn(s: *Session) usize {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        if (s.state == .stopped) return s.stop.conn;
        var i = s.conns.items.len;
        while (i > 0) {
            i -= 1;
            if (s.conns.items[i].t.alive.load(.acquire)) return i;
        }
        return 0;
    }

    pub fn request(s: *Session, a: Allocator, command: []const u8, args: anytype, timeout_ms: u64, why: *[]const u8, why_a: Allocator) !Value {
        return s.requestOn(a, s.currentConn(), command, args, timeout_ms, why, why_a);
    }

    /// 在连接 index 上发请求等答复，返回 body（在 a 里）；失败时 why 里是适配器给的说明
    pub fn requestOn(s: *Session, a: Allocator, index: usize, command: []const u8, args: anytype, timeout_ms: u64, why: *[]const u8, why_a: Allocator) !Value {
        s.lock.lockUncancelable(s.io());
        const seq = s.seq;
        s.seq += 1;
        const c = s.conns.items[index];
        s.lock.unlock(s.io());
        const body = try std.json.Stringify.valueAlloc(a, .{ .seq = seq, .type = "request", .command = command, .arguments = args }, .{});
        c.t.send(body) catch {
            why.* = "调试连接已经断开了";
            return error.AdapterExited;
        };
        const t0 = std.Io.Clock.awake.now(s.io());
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        while (true) {
            if (c.responses.fetchRemove(seq)) |kv| {
                defer s.gpa.free(kv.value);
                const msg = try std.json.parseFromSliceLeaky(Value, a, kv.value, .{ .allocate = .alloc_always });
                if (get(msg, "success") != .bool or !get(msg, "success").bool) {
                    const m = str(get(get(get(msg, "body"), "error"), "format")) orelse str(get(msg, "message")) orelse "没有说明";
                    why.* = try why_a.print("{s} 失败：{s}", .{ command, m });
                    return error.RequestFailed;
                }
                return get(msg, "body");
            }
            if (!c.t.alive.load(.acquire)) {
                why.* = try why_a.print("调试连接断开了（{s}）", .{command});
                return error.AdapterExited;
            }
            const elapsed = msSince(s.io(), t0);
            if (elapsed >= timeout_ms) {
                why.* = try why_a.print("{s} {d} 秒内没回复", .{ command, timeout_ms / 1000 });
                return error.Timeout;
            }
            s.changed.waitTimeout(s.io(), &s.lock, .{ .duration = .{ .raw = .fromMilliseconds(@intCast(@min(timeout_ms - elapsed, 500))), .clock = .awake } }) catch {};
        }
    }

    fn pumpLoop(s: *Session) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        while (!s.quit.load(.acquire)) {
            _ = arena.reset(.retain_capacity);
            const a = arena.allocator();
            s.lock.lockUncancelable(s.io());
            const conns = a.dupe(*Conn, s.conns.items) catch &.{};
            s.lock.unlock(s.io());
            const root = conns[0].t;
            const seen = root.received.load(.acquire);
            for (conns, 0..) |c, i| for (c.t.take(a)) |raw| s.handle(a, i, raw);
            // 本机程序的输出就是适配器的输出；js-debug 的输出都是它自己的日志
            const out = root.takeOutput(a);
            if (out.len > 0 and s.lang.native()) s.addOutput(out, "");
            if (!root.alive.load(.acquire)) {
                s.lock.lockUncancelable(s.io());
                if (s.state != .ended and s.state != .failed) {
                    s.state = .ended;
                    s.changes += 1;
                }
                s.changed.broadcast(s.io());
                s.lock.unlock(s.io());
                const rest = root.takeOutput(a);
                if (rest.len > 0 and s.lang.native()) s.addOutput(rest, "");
                return;
            }
            // 只等根连接的新消息；子连接的消息最多晚 50 毫秒
            root.waitMessage(seen, if (conns.len > 1) 50 else 100);
        }
    }

    fn handle(s: *Session, a: Allocator, index: usize, raw: []const u8) void {
        const msg = std.json.parseFromSliceLeaky(Value, a, raw, .{}) catch return;
        const kind = str(get(msg, "type")) orelse "";
        if (std.mem.eql(u8, kind, "response")) return s.onResponse(index, msg, raw);
        if (std.mem.eql(u8, kind, "request")) return s.onReverseRequest(a, index, msg);
        s.onEvent(index, str(get(msg, "event")) orelse "", get(msg, "body"));
    }

    fn onResponse(s: *Session, index: usize, msg: Value, raw: []const u8) void {
        const seq: i64 = if (get(msg, "request_seq") == .integer) get(msg, "request_seq").integer else return;
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        const c = s.conns.items[index];
        if (seq == c.launch_seq) {
            // launch / attach 的答复：根连接失败就是启动失败
            const ok = get(msg, "success") == .bool and get(msg, "success").bool;
            const m = str(get(get(get(msg, "body"), "error"), "format")) orelse str(get(msg, "message")) orelse "启动失败";
            if (!ok and index == 0) {
                s.state = .failed;
                s.failure = s.arena.allocator().dupe(u8, m) catch "启动失败";
                s.changes += 1;
            } else if (!ok) {
                s.addNote(m);
            } else if (index == 0 and s.state == .starting) s.state = .running;
            s.changed.broadcast(s.io());
            return;
        }
        const copy = s.gpa.dupe(u8, raw) catch return;
        c.responses.put(s.gpa, seq, copy) catch s.gpa.free(copy);
        s.changed.broadcast(s.io());
    }

    fn reply(s: *Session, a: Allocator, index: usize, msg: Value, ok: bool, body: anytype) void {
        const text = std.json.Stringify.valueAlloc(a, .{ .seq = 0, .type = "response", .request_seq = get(msg, "seq"), .command = get(msg, "command"), .success = ok, .body = body }, .{}) catch return;
        s.lock.lockUncancelable(s.io());
        const t = s.conns.items[index].t;
        s.lock.unlock(s.io());
        t.send(text) catch {};
    }

    fn note(s: *Session, comptime fmt: []const u8, args: anytype) void {
        const text = std.fmt.allocPrint(s.gpa, fmt, args) catch return;
        defer s.gpa.free(text);
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        s.addNote(text);
    }

    /// 适配器反过来的请求：startDebugging（js-debug 的子进程，再开一条连接）、runInTerminal（我们起 Node 进程）
    fn onReverseRequest(s: *Session, a: Allocator, index: usize, msg: Value) void {
        const command = str(get(msg, "command")) orelse "";
        const args = get(msg, "arguments");
        if (std.mem.eql(u8, command, "startDebugging")) {
            s.reply(a, index, msg, true, Empty{});
            const config = std.json.Stringify.valueAlloc(s.gpa, get(args, "configuration"), .{}) catch return;
            const th = std.Thread.spawn(.{}, childThread, .{ s, config }) catch {
                s.gpa.free(config);
                return;
            };
            th.detach();
        } else if (std.mem.eql(u8, command, "runInTerminal")) {
            if (s.runInTerminal(a, args)) |pid| {
                s.reply(a, index, msg, true, .{ .processId = pid });
            } else |e| {
                s.note("起不来被调试的进程：{t}", .{e});
                s.reply(a, index, msg, false, .{ .@"error" = .{ .id = 2, .format = @errorName(e) } });
            }
        } else s.reply(a, index, msg, false, .{ .@"error" = .{ .id = 1, .format = "my-agent-tools 不支持这个请求" } });
    }

    /// js-debug 的子会话：连同一个端口，initialize + launch（配置是它给的）
    fn childThread(s: *Session, config: []u8) void {
        defer s.gpa.free(config);
        s.lock.lockUncancelable(s.io());
        const port = s.conns.items[0].t.port;
        s.lock.unlock(s.io());
        const t = rpc.Transport.connectTcp(s.gpa, port, .{}) catch |e| return s.note("子会话连不上：{t}", .{e});
        const c = s.gpa.create(Conn) catch return t.deinit();
        c.* = .{ .t = t };
        s.lock.lockUncancelable(s.io());
        s.conns.append(s.gpa, c) catch {
            s.lock.unlock(s.io());
            t.deinit();
            s.gpa.destroy(c);
            return;
        };
        const index = s.conns.items.len - 1;
        s.lock.unlock(s.io());
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        var why: []const u8 = "";
        s.openConn(index, config, &why, arena.allocator()) catch s.note("子会话启动失败：{s}", .{why});
    }

    /// 起 runInTerminal 要的进程（参数、工作目录、环境变量照给，值为 null 的删掉），标准输入输出走管道；
    /// pnpm、npx 这类是 .cmd，直接起不来时经 cmd.exe 再试
    fn runInTerminal(s: *Session, a: Allocator, args: Value) !u32 {
        var argv: std.ArrayList([]const u8) = .empty;
        if (get(args, "args") == .array) for (get(args, "args").array.items) |x| if (x == .string) try argv.append(a, x.string);
        if (argv.items.len == 0) return error.NoCommand;
        var env = try rpc.inherited_environ.createMap(a);
        if (get(args, "env") == .object) {
            var it = get(args, "env").object.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.* == .string) try env.put(kv.key_ptr.*, kv.value_ptr.string) else _ = env.swapRemove(kv.key_ptr.*);
            }
        }
        const cwd = str(get(args, "cwd"));
        if (s.tty) return s.runInPty(a, argv.items, cwd, args);
        const opts = struct {
            fn f(av: []const []const u8, cw: ?[]const u8, em: *const std.process.Environ.Map) std.process.SpawnOptions {
                return .{ .argv = av, .cwd = if (cw) |d| (if (d.len > 0) .{ .path = d } else .inherit) else .inherit, .environ_map = em, .stdin = .pipe, .stdout = .pipe, .stderr = .pipe, .create_no_window = true };
            }
        }.f;
        const child = std.process.spawn(s.io(), opts(argv.items, cwd, &env)) catch blk: {
            const via = try std.mem.concat(a, []const u8, &.{ &.{ "cmd.exe", "/d", "/s", "/c" }, argv.items });
            break :blk try std.process.spawn(s.io(), opts(via, cwd, &env));
        };
        const l = try s.gpa.create(Launched);
        l.* = .{ .child = child, .pid = procs.pidOf(&child) orelse 0 };
        l.readers[0] = std.Thread.spawn(.{}, readLaunched, .{ s, l.child.stdout.?, "" }) catch null;
        l.readers[1] = std.Thread.spawn(.{}, readLaunched, .{ s, l.child.stderr.?, "! " }) catch null;
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        try s.launched.append(s.gpa, l);
        s.flushStdin() catch {};
        return l.pid;
    }

    /// tty 模式：在伪终端里起（起不来经 cmd.exe 再试）
    fn runInPty(s: *Session, a: Allocator, argv: []const []const u8, cwd: ?[]const u8, args: Value) !u32 {
        var env: std.ArrayList(term.pty.EnvVar) = .empty;
        if (get(args, "env") == .object) {
            var it = get(args, "env").object.iterator();
            while (it.next()) |kv| try env.append(a, .{ .name = kv.key_ptr.*, .value = if (kv.value_ptr.* == .string) kv.value_ptr.string else null });
        }
        const cmd: term.pty.Command = .{ .argv = argv, .cwd = if (cwd) |d| (if (d.len > 0) d else null) else null, .env = env.items };
        const p = term.Pty.spawn(s.gpa, cmd) catch blk: {
            var via = cmd;
            via.argv = try std.mem.concat(a, []const u8, &.{ &.{ "cmd.exe", "/d", "/s", "/c" }, argv });
            break :blk try term.Pty.spawn(s.gpa, via);
        };
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        s.pty = p;
        s.flushStdin() catch {};
        return p.pid;
    }

    /// tty 模式的屏幕快照和终端里进程的状态（在 a 里）
    pub fn screen(s: *Session, a: Allocator) ?struct { snap: term.pty.Snapshot, status: []const u8 } {
        s.lock.lockUncancelable(s.io());
        const p = s.pty orelse {
            s.lock.unlock(s.io());
            return null;
        };
        s.lock.unlock(s.io());
        const snap = p.snapshot(a, 200) catch return null;
        const status = if (p.exitCode()) |code| a.print("进程 {d} 已退出，退出码 {d}", .{ p.pid, code }) catch "" else a.print("进程 {d}", .{p.pid}) catch "";
        return .{ .snap = snap, .status = status };
    }

    /// 按键（tty 模式按应用光标模式发方向键）；程序还没起来时先攒着
    pub fn press(s: *Session, a: Allocator, keys: []const []const u8) !void {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        const app_cursor = if (s.pty) |p| p.appCursor() else false;
        for (keys) |k| try s.stdin_pending.appendSlice(s.gpa, try term.keys.bytes(a, k, app_cursor));
        try s.flushStdin();
    }

    /// 按块读而不是按行：交互程序的提示符（"请输入："）没有换行也要看得到
    fn readLaunched(s: *Session, file: std.Io.File, prefix: []const u8) void {
        var buf: [8192]u8 = undefined;
        while (true) {
            const n = file.readStreaming(s.io(), &.{&buf}) catch break;
            if (n == 0) break;
            s.addOutput(buf[0..n], prefix);
        }
    }

    fn onEvent(s: *Session, index: usize, event: []const u8, body: Value) void {
        if (std.mem.eql(u8, event, "initialized")) {
            const th = std.Thread.spawn(.{}, configureThread, .{ s, index }) catch return;
            th.detach();
        } else if (std.mem.eql(u8, event, "stopped")) {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            const sa = s.arena.allocator();
            s.state = .stopped;
            s.stop = .{
                .conn = index,
                .thread = if (get(body, "threadId") == .integer) get(body, "threadId").integer else 0,
                .reason = sa.dupe(u8, str(get(body, "reason")) orelse "") catch "",
                .description = if (str(get(body, "description"))) |d| sa.dupe(u8, d) catch null else null,
                .text = if (str(get(body, "text"))) |d| sa.dupe(u8, d) catch null else null,
            };
            s.changes += 1;
            s.changed.broadcast(s.io());
        } else if (std.mem.eql(u8, event, "continued")) {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            if (s.state == .stopped and s.stop.conn == index) s.state = .running;
        } else if (std.mem.eql(u8, event, "exited")) {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            if (get(body, "exitCode") == .integer) s.exit_code = get(body, "exitCode").integer;
        } else if (std.mem.eql(u8, event, "terminated")) {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            if (index == 0) {
                if (s.state != .failed and s.state != .ended) {
                    s.state = .ended;
                    s.changes += 1;
                }
            } else if (s.state == .stopped and s.stop.conn == index) s.state = .running;
            s.changed.broadcast(s.io());
        } else if (std.mem.eql(u8, event, "output")) {
            s.onOutput(body);
        } else if (std.mem.eql(u8, event, "breakpoint")) {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            s.updateStatus(get(body, "breakpoint"));
        }
    }

    fn onOutput(s: *Session, body: Value) void {
        const cat = str(get(body, "category")) orelse "console";
        const text = str(get(body, "output")) orelse return;
        if (std.mem.eql(u8, cat, "telemetry")) return;
        if (std.mem.eql(u8, cat, "important")) return s.note("{s}", .{std.mem.trim(u8, text, " \r\n")});
        const program = std.mem.eql(u8, cat, "stdout") or std.mem.eql(u8, cat, "stderr");
        const prefix: []const u8 = if (std.mem.eql(u8, cat, "stderr")) "! " else "";
        if (s.lang.native()) {
            // CodeLLDB：程序的输出从适配器的标准输出来；console 是它自己的提示，repl 求值期间是命令的输出
            if (program) return s.addOutput(text, prefix);
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            if (s.console) |*c| c.appendSlice(s.gpa, text) catch {};
            return;
        }
        // js-debug：进程是我们起的时，程序的输出从管道读，它转发的那份不要（免得重复）；console 里是它自己的提示
        s.lock.lockUncancelable(s.io());
        const ours = s.launched.items.len > 0;
        s.lock.unlock(s.io());
        if (program and ours) return;
        if (!program) {
            const noise = [_][]const u8{ "Debugger attached.", "Waiting for the debugger to disconnect", "js-debug/launch" };
            for (noise) |p| if (std.mem.startsWith(u8, text, p)) return;
            // 启动时回显的命令行（node.exe 程序 参数）
            if (std.mem.find(u8, text, "node") != null and (std.mem.find(u8, text, ".exe ") != null or std.mem.startsWith(u8, text, "node "))) return;
        }
        s.addOutput(text, prefix);
    }

    fn addOutput(s: *Session, text: []const u8, prefix: []const u8) void {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        for (text) |c| {
            if (c != '\n') {
                s.partial.append(s.gpa, c) catch return;
                continue;
            }
            const line = std.mem.trimEnd(u8, s.partial.items, "\r");
            defer s.partial.clearRetainingCapacity();
            // Node 被调试时自己往错误输出打的提示
            if (s.lang == .node) {
                const noise = [_][]const u8{ "Debugger attached.", "Waiting for the debugger to disconnect...", "Debugger listening on ws://", "For help, see: https://nodejs.org/" };
                const skip = for (noise) |p| {
                    if (std.mem.startsWith(u8, line, p)) break true;
                } else false;
                if (skip) continue;
            }
            var valid: std.ArrayList(u8) = .empty;
            valid.appendSlice(s.gpa, prefix) catch return;
            rpc.appendValidUtf8(s.gpa, &valid, line) catch {};
            s.output.append(s.gpa, valid.toOwnedSlice(s.gpa) catch return) catch return;
            if (s.output.items.len > output_keep) {
                s.gpa.free(s.output.orderedRemove(0));
                s.dropped += 1;
            }
        }
    }

    /// 记一条注意（在锁里调）
    pub fn addNote(s: *Session, text: []const u8) void {
        if (text.len == 0) return;
        const copy = s.gpa.dupe(u8, text) catch return;
        s.notes.append(s.gpa, copy) catch s.gpa.free(copy);
    }

    // ───────────── 断点 ─────────────

    fn configureThread(s: *Session, index: usize) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var why: []const u8 = "";
        s.lock.lockUncancelable(s.io());
        const files = a.dupe(FileBps, s.breakpoints.items) catch &.{};
        s.lock.unlock(s.io());
        for (files) |fb| s.sendBreakpoints(a, index, fb.path, fb.list) catch |e| s.note("下断点失败（{s}）：{t}", .{ fb.path, e });
        _ = s.requestOn(a, index, "setExceptionBreakpoints", .{ .filters = s.exception_filters }, request_ms, &why, a) catch {};
        _ = s.requestOn(a, index, "configurationDone", Empty{}, request_ms, &why, a) catch {};
    }

    fn sendBreakpoints(s: *Session, a: Allocator, index: usize, path: []const u8, list: []const Bp) !void {
        const Src = struct { line: u32, condition: ?[]const u8 = null, hitCondition: ?[]const u8 = null, logMessage: ?[]const u8 = null };
        var bps: std.ArrayList(Src) = .empty;
        for (list) |b| try bps.append(a, .{ .line = b.line, .condition = b.condition, .hitCondition = b.hit, .logMessage = b.log });
        var why: []const u8 = "";
        const body_json = try std.json.Stringify.valueAlloc(a, .{ .source = .{ .path = path, .name = std.Io.Dir.path.basename(path) }, .breakpoints = bps.items }, .{ .emit_null_optional_fields = false });
        const args = try std.json.parseFromSliceLeaky(Value, a, body_json, .{});
        const body = try s.requestOn(a, index, "setBreakpoints", args, request_ms, &why, a);
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        const results = if (get(body, "breakpoints") == .array) get(body, "breakpoints").array.items else &.{};
        for (list, 0..) |b, i| s.setStatus(path, b.line, if (i < results.len) results[i] else .null);
    }

    fn setStatus(s: *Session, path: []const u8, line: u32, r: Value) void {
        const sa = s.arena.allocator();
        const verified = get(r, "verified") == .bool and get(r, "verified").bool;
        const actual: ?u32 = if (get(r, "line") == .integer) @intCast(@max(0, get(r, "line").integer)) else null;
        for (s.bp_status.items) |*x| if (std.ascii.eqlIgnoreCase(x.path, path) and x.line == line) {
            // 几条连接各报一次：有一条生效就算生效
            if (verified) x.status = .{ .verified = true, .actual_line = actual orelse x.status.actual_line };
            return;
        };
        s.bp_status.append(sa, .{ .path = sa.dupe(u8, path) catch return, .line = line, .status = .{
            .verified = verified,
            .actual_line = actual,
            .message = if (str(get(r, "message"))) |m| sa.dupe(u8, m) catch null else null,
        } }) catch {};
    }

    /// breakpoint 事件：按适配器给的行号对上（只更新已经认得的）
    fn updateStatus(s: *Session, bp: Value) void {
        const line: u32 = if (get(bp, "line") == .integer) @intCast(@max(0, get(bp, "line").integer)) else return;
        const path = str(get(get(bp, "source"), "path")) orelse return;
        for (s.bp_status.items) |*x| if (std.ascii.eqlIgnoreCase(x.path, path) and (x.line == line or x.status.actual_line == line)) {
            if (get(bp, "verified") == .bool and get(bp, "verified").bool) x.status.verified = true;
            x.status.actual_line = line;
        };
    }

    pub fn statusOf(s: *Session, path: []const u8, line: u32) BpStatus {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        for (s.bp_status.items) |x| if (std.ascii.eqlIgnoreCase(x.path, path) and x.line == line) return x.status;
        return .{};
    }

    /// 现在的断点（拷进 a）
    pub fn breakpointList(s: *Session, a: Allocator) ![]const FileBps {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        const out = try a.alloc(FileBps, s.breakpoints.items.len);
        for (s.breakpoints.items, out) |fb, *o| o.* = .{ .path = try a.dupe(u8, fb.path), .list = try dupeBps(a, fb.list) };
        return out;
    }

    /// 换掉一个文件的断点，发给所有还开着的连接（js-debug 的根连接和子连接都要；一个不剩也要发空列表才撤得掉）
    pub fn updateBreakpoints(s: *Session, a: Allocator, path: []const u8, list: []const Bp) !void {
        var n: usize = 0;
        {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            const sa = s.arena.allocator();
            const copy: FileBps = .{ .path = try sa.dupe(u8, path), .list = try dupeBps(sa, list) };
            for (s.breakpoints.items) |*fb| if (std.ascii.eqlIgnoreCase(fb.path, path)) {
                fb.* = copy;
                break;
            } else try s.breakpoints.append(sa, copy);
            var i: usize = 0;
            while (i < s.bp_status.items.len) {
                if (std.ascii.eqlIgnoreCase(s.bp_status.items[i].path, path)) _ = s.bp_status.orderedRemove(i) else i += 1;
            }
            n = s.conns.items.len;
        }
        for (0..n) |i| if (s.connAlive(i)) try s.sendBreakpoints(a, i, path, list);
    }

    // ───────────── 运行控制 ─────────────

    pub fn changeCount(s: *Session) u64 {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        return s.changes;
    }

    /// 等到停下 / 结束 / 失败（changes 变了），最多 ms
    pub fn waitChange(s: *Session, since: u64, ms: u64) void {
        const t0 = std.Io.Clock.awake.now(s.io());
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        while (s.changes == since) {
            const elapsed = msSince(s.io(), t0);
            if (elapsed >= ms) return;
            s.changed.waitTimeout(s.io(), &s.lock, .{ .duration = .{ .raw = .fromMilliseconds(@intCast(@min(ms - elapsed, 500))), .clock = .awake } }) catch {};
        }
    }

    pub fn snapshot(s: *Session) struct { state: State, stop: Stop, exit_code: ?i64, failure: []const u8 } {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        return .{ .state = s.state, .stop = s.stop, .exit_code = s.exit_code, .failure = s.failure };
    }

    /// continue / next / stepIn / stepOut（在停着的连接上）；没执行成功就恢复停着的状态
    pub fn resumeWith(s: *Session, a: Allocator, command: []const u8, thread: ?i64, why: *[]const u8) !void {
        const snap = s.snapshot();
        if (snap.state != .stopped) {
            why.* = "程序没停着：先 pause，或者等它停在断点";
            return error.NotStopped;
        }
        s.lock.lockUncancelable(s.io());
        s.state = .running;
        s.lock.unlock(s.io());
        const tid = thread orelse snap.stop.thread;
        const result = if (std.mem.eql(u8, command, "continue"))
            s.requestOn(a, snap.stop.conn, command, .{ .threadId = tid }, request_ms, why, a)
        else
            s.requestOn(a, snap.stop.conn, command, .{ .threadId = tid, .granularity = "line" }, request_ms, why, a);
        _ = result catch |e| {
            s.lock.lockUncancelable(s.io());
            if (s.state == .running) s.state = .stopped;
            s.lock.unlock(s.io());
            return e;
        };
    }

    /// 暂停正在跑的程序（js-debug：最后开的子连接；CodeLLDB 先问线程）
    pub fn pause(s: *Session, a: Allocator, why: *[]const u8) !void {
        const index = s.currentConn();
        var thread: i64 = 0;
        if (s.lang.native()) {
            const threads = try s.requestOn(a, index, "threads", Empty{}, request_ms, why, a);
            const list = if (get(threads, "threads") == .array) get(threads, "threads").array.items else &.{};
            if (list.len > 0 and get(list[0], "id") == .integer) thread = get(list[0], "id").integer;
        }
        _ = try s.requestOn(a, index, "pause", .{ .threadId = thread }, request_ms, why, a);
    }

    /// 写进程序的标准输入（eof：写完关掉，程序读到 EOF）；Node 的进程还没起来时先攒着，起来后补写。返回接上了没有
    pub fn writeStdin(s: *Session, text: []const u8, eof: bool) !bool {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        if (s.stdin_closed or s.stdin_eof) return error.StdinClosed;
        if (s.tty) {
            // 终端里按 Enter 发的是回车；eof 是 Windows 控制台的 Ctrl+Z 回车
            var arena: std.heap.ArenaAllocator = .init(s.gpa);
            defer arena.deinit();
            try s.stdin_pending.appendSlice(s.gpa, try term.keys.text(arena.allocator(), text));
            if (eof) try s.stdin_pending.appendSlice(s.gpa, "\x1a\r");
        } else {
            try s.stdin_pending.appendSlice(s.gpa, text);
            s.stdin_eof = eof;
        }
        const connected = if (s.tty) s.pty != null else s.lang.native() or s.launched.items.len > 0;
        try s.flushStdin();
        return connected;
    }

    /// 把攒着的输入写给程序（在锁里）
    fn flushStdin(s: *Session) !void {
        if (s.tty) {
            const p = s.pty orelse return;
            if (s.stdin_pending.items.len > 0) {
                p.write(s.stdin_pending.items) catch return error.StdinClosed;
                s.stdin_pending.clearRetainingCapacity();
            }
            return;
        }
        const f: *?std.Io.File = if (s.lang.native()) &s.conns.items[0].t.child.stdin else if (s.launched.items.len > 0) &s.launched.items[s.launched.items.len - 1].child.stdin else return;
        const file = f.* orelse return error.StdinClosed;
        if (s.stdin_pending.items.len > 0) {
            file.writeStreamingAll(s.io(), s.stdin_pending.items) catch return error.StdinClosed;
            s.stdin_pending.clearRetainingCapacity();
        }
        if (s.stdin_eof) {
            file.close(s.io());
            f.* = null;
            s.stdin_closed = true;
        }
    }

    /// 开始收 console 输出（repl 求值前调）
    pub fn captureConsole(s: *Session) void {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        if (s.console) |*c| c.clearRetainingCapacity() else s.console = .empty;
    }

    /// 停止收 console 输出，取走收到的（在 a 里）
    pub fn takeConsole(s: *Session, a: Allocator) ![]const u8 {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        var c = s.console orelse return "";
        defer c.deinit(s.gpa);
        s.console = null;
        return a.dupe(u8, c.items);
    }

    /// 取走新的程序输出：最近 limit 行（在 a 里）和更早没给的行数
    pub fn takeOutput(s: *Session, a: Allocator, limit: usize) !struct { lines: []const []const u8, skipped: usize } {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        const total = s.dropped + s.output.items.len;
        const fresh = total - @max(s.seen, s.dropped);
        const take = @min(fresh, limit);
        const from = total - take - s.dropped;
        const out = try a.alloc([]const u8, take);
        for (out, s.output.items[from..]) |*o, l| o.* = try a.dupe(u8, l);
        const skipped = fresh - take + (s.dropped -| s.seen);
        s.seen = total;
        return .{ .lines = out, .skipped = skipped };
    }

    /// 程序结束时：最后的输出可能比 terminated 事件晚到，等一下再把传输层里的收进来
    pub fn drainOutput(s: *Session, wait_ms: u64) void {
        s.io().sleep(.fromMilliseconds(@intCast(wait_ms)), .awake) catch {};
        if (!s.lang.native()) return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const out = s.conns.items[0].t.takeOutput(arena.allocator());
        if (out.len > 0) s.addOutput(out, "");
    }

    /// 还没换行的最后一段输出（多半是等输入的提示符）
    pub fn partialOutput(s: *Session, a: Allocator) []const u8 {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        return a.dupe(u8, s.partial.items) catch "";
    }

    /// 全部留着的输出（找 panic 的消息用）
    pub fn outputText(s: *Session, a: Allocator) []const u8 {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        return std.mem.join(a, "\n", s.output.items) catch "";
    }

    pub fn takeNotes(s: *Session, a: Allocator) []const []const u8 {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        const out = a.alloc([]const u8, s.notes.items.len) catch return &.{};
        for (out, s.notes.items) |*o, n| {
            o.* = a.dupe(u8, n) catch "";
            s.gpa.free(n);
        }
        s.notes.clearRetainingCapacity();
        return out;
    }

    pub fn ageSeconds(s: *Session) i64 {
        return @intCast(@divTrunc(s.started.untilNow(s.io(), .awake).nanoseconds, std.time.ns_per_s));
    }
};

// ───────────── 小工具 ─────────────

/// 空对象 `{}`（匿名的 `.{}` 写出来是 `[]`）
const Empty = struct {};

fn msSince(io: std.Io, t0: std.Io.Timestamp) u64 {
    return @intCast(@max(0, @divTrunc(t0.untilNow(io, .awake).nanoseconds, std.time.ns_per_ms)));
}

pub fn get(v: Value, key: []const u8) Value {
    return switch (v) {
        .object => |o| o.get(key) orelse .null,
        else => .null,
    };
}

pub fn str(v: Value) ?[]const u8 {
    return if (v == .string) v.string else null;
}

fn dupeStrings(a: Allocator, list: []const []const u8) ![]const []const u8 {
    const out = try a.alloc([]const u8, list.len);
    for (list, out) |x, *o| o.* = try a.dupe(u8, x);
    return out;
}

fn dupeBps(a: Allocator, list: []const Bp) ![]const Bp {
    const out = try a.alloc(Bp, list.len);
    for (list, out) |b, *o| o.* = .{
        .line = b.line,
        .temp = b.temp,
        .condition = if (b.condition) |x| try a.dupe(u8, x) else null,
        .hit = if (b.hit) |x| try a.dupe(u8, x) else null,
        .log = if (b.log) |x| try a.dupe(u8, x) else null,
    };
    return out;
}
