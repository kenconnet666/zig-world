//! 一个调试会话：调试适配器（CodeLLDB）进程 + 一条 DAP 连接（同 Rust 版 mat 的 debug/session.rs 的本机程序部分）。
//!
//! 消息经 TCP（rpc.Transport.spawnTcp：Windows 上被调试的程序继承适配器的标准输出，走 stdio 会和消息混在一起）。
//! 一个线程一直取消息：`initialized` 时另起线程下断点并 `configurationDone`（CodeLLDB 按顺序处理请求，在取消息的线程里等
//! 就互相等死），`stopped` / `terminated` 改状态并叫醒等着的工具调用；适配器的标准输出（= 程序的输出）收进来，看的时候只给新的。
//! 工具调用的请求在自己的线程里发、等答复。被调试程序的标准输入是适配器的标准输入（程序继承它）。
//! 还没做的（Rust 版有）：js-debug（Node：子会话、runInTerminal）、tty 模式（程序跑在伪终端里）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const rpc = @import("rpc");

pub const Lang = enum {
    rust,
    /// Zig：和 Rust 一样走 CodeLLDB（LLVM 后端编出的 PDB）
    zig,

    pub fn name(l: Lang) []const u8 {
        return @tagName(l);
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

pub const Stop = struct { thread: i64 = 0, reason: []const u8 = "", description: ?[]const u8 = null, text: ?[]const u8 = null };

pub const State = enum { starting, running, stopped, ended, failed };

pub const LaunchSpec = struct {
    lang: Lang,
    target: []const u8,
    /// launch 或 attach 的配置（JSON 文字，已经合并好用户给的 config）
    config: []const u8,
    exception_filters: []const []const u8 = &.{},
    breakpoints: []const FileBps = &.{},
};

pub const FileBps = struct { path: []const u8, list: []const Bp };

const output_keep = 2000;
pub const request_ms: u64 = 30_000;

pub const Session = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    id: []const u8,
    lang: Lang,
    target: []const u8,
    started: std.Io.Timestamp,
    t: *rpc.Transport,
    pump: std.Thread,
    quit: std.atomic.Value(bool) = .init(false),
    /// 会话表一份，正在用它的调用各一份；减到 0 时释放
    refs: std.atomic.Value(u32) = .init(1),

    lock: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    /// 长期的东西（断点、停下的原因……）
    arena: std.heap.ArenaAllocator,
    seq: i64 = 1,
    /// 答复：请求编号 → 整条消息的 JSON 文字（gpa）
    responses: std.AutoHashMapUnmanaged(i64, []u8) = .empty,
    launch_seq: i64 = 0,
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
    notes: std.ArrayList([]u8) = .empty,
    breakpoints: std.ArrayList(FileBps) = .empty,
    bp_status: std.ArrayList(struct { path: []const u8, line: u32, status: BpStatus }) = .empty,
    exception_filters: []const []const u8 = &.{},
    stdin_closed: bool = false,

    fn io(s: *Session) std.Io {
        return s.threaded.io();
    }

    /// 起适配器、连上、initialize、发 launch / attach（不等它的答复：CodeLLDB 要等 configurationDone 才回）
    pub fn start(gpa: Allocator, id: []const u8, codelldb: []const u8, spec: LaunchSpec, why: *[]const u8, why_a: Allocator) !*Session {
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);
        s.* = .{
            .gpa = gpa,
            .threaded = .init(gpa, .{ .environ = rpc.inherited_environ }),
            .id = undefined,
            .lang = spec.lang,
            .target = undefined,
            .started = undefined,
            .t = undefined,
            .pump = undefined,
            .arena = .init(gpa),
        };
        errdefer s.threaded.deinit();
        errdefer s.arena.deinit();
        const sa = s.arena.allocator();
        s.started = std.Io.Clock.awake.now(s.io());
        s.id = try sa.dupe(u8, id);
        s.target = try sa.dupe(u8, spec.target);
        s.exception_filters = try dupeStrings(sa, spec.exception_filters);
        for (spec.breakpoints) |fb| try s.breakpoints.append(sa, .{ .path = try sa.dupe(u8, fb.path), .list = try dupeBps(sa, fb.list) });
        s.t = rpc.Transport.spawnTcp(gpa, &.{codelldb}, "--port", .{}) catch |e| {
            why.* = try why_a.print("起不来 CodeLLDB（{s}）：{t}", .{ codelldb, e });
            return error.AdapterFailed;
        };
        errdefer s.t.deinit();
        s.pump = try std.Thread.spawn(.{}, pumpLoop, .{s});
        errdefer {
            s.quit.store(true, .release);
            s.pump.join();
        }
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        _ = s.request(a, "initialize", .{
            .clientID = "mat",
            .clientName = "my-agent-tools",
            .adapterID = "lldb",
            .locale = "zh-cn",
            .linesStartAt1 = true,
            .columnsStartAt1 = true,
            .pathFormat = "path",
            .supportsVariableType = true,
            .supportsVariablePaging = false,
            .supportsRunInTerminalRequest = false,
            .supportsStartDebuggingRequest = false,
            .supportsProgressReporting = false,
            .supportsMemoryReferences = false,
        }, 20_000, why, why_a) catch |e| return e;
        const config = try std.json.parseFromSliceLeaky(Value, a, spec.config, .{});
        const request_kind = if (get(config, "request") == .string) get(config, "request").string else "launch";
        s.lock.lockUncancelable(s.io());
        s.launch_seq = s.seq;
        s.lock.unlock(s.io());
        try s.send(a, request_kind, config);
        return s;
    }

    /// 放掉一份引用；最后一份时结束适配器（连同被调试的程序）、释放
    pub fn release(s: *Session) void {
        if (s.refs.fetchSub(1, .acq_rel) != 1) return;
        s.end();
        s.quit.store(true, .release);
        s.pump.join();
        s.t.deinit();
        var it = s.responses.valueIterator();
        while (it.next()) |v| s.gpa.free(v.*);
        s.responses.deinit(s.gpa);
        for (s.output.items) |l| s.gpa.free(l);
        s.output.deinit(s.gpa);
        s.partial.deinit(s.gpa);
        for (s.notes.items) |n| s.gpa.free(n);
        s.notes.deinit(s.gpa);
        s.arena.deinit();
        s.threaded.deinit();
        s.gpa.destroy(s);
    }

    /// 结束调试：disconnect（terminateDebuggee），再结束适配器的进程树
    pub fn end(s: *Session) void {
        if (s.alive()) {
            var arena: std.heap.ArenaAllocator = .init(s.gpa);
            defer arena.deinit();
            var why: []const u8 = "";
            _ = s.request(arena.allocator(), "disconnect", .{ .terminateDebuggee = true }, 3000, &why, arena.allocator()) catch {};
        }
        if (s.t.child.id) |h| {
            const pid = GetProcessId(h);
            if (pid != 0) killTree(s.gpa, s.io(), pid);
        }
    }

    pub fn alive(s: *Session) bool {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        return s.state != .ended and s.state != .failed and s.t.alive.load(.acquire);
    }

    // ───────────── 收发 ─────────────

    fn send(s: *Session, a: Allocator, command: []const u8, args: anytype) !void {
        s.lock.lockUncancelable(s.io());
        const seq = s.seq;
        s.seq += 1;
        s.lock.unlock(s.io());
        const body = try std.json.Stringify.valueAlloc(a, .{ .seq = seq, .type = "request", .command = command, .arguments = args }, .{});
        s.t.send(body) catch return error.AdapterExited;
    }

    /// 发请求等答复，返回 body（在 a 里）；失败时 why 里是适配器给的说明
    pub fn request(s: *Session, a: Allocator, command: []const u8, args: anytype, timeout_ms: u64, why: *[]const u8, why_a: Allocator) !Value {
        s.lock.lockUncancelable(s.io());
        const seq = s.seq;
        s.seq += 1;
        s.lock.unlock(s.io());
        const body = try std.json.Stringify.valueAlloc(a, .{ .seq = seq, .type = "request", .command = command, .arguments = args }, .{});
        s.t.send(body) catch {
            why.* = "调试适配器已经断开了";
            return error.AdapterExited;
        };
        const t0 = std.Io.Clock.awake.now(s.io());
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        while (true) {
            if (s.responses.fetchRemove(seq)) |kv| {
                defer s.gpa.free(kv.value);
                const msg = try std.json.parseFromSliceLeaky(Value, a, kv.value, .{ .allocate = .alloc_always });
                if (get(msg, "success") != .bool or !get(msg, "success").bool) {
                    const m = str(get(get(get(msg, "body"), "error"), "format")) orelse str(get(msg, "message")) orelse "没有说明";
                    why.* = try why_a.print("{s} 失败：{s}", .{ command, m });
                    return error.RequestFailed;
                }
                return get(msg, "body");
            }
            if (!s.t.alive.load(.acquire)) {
                why.* = try why_a.print("调试适配器断开了（{s}）", .{command});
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
            const seen = s.t.received.load(.acquire);
            for (s.t.take(a)) |raw| s.handle(a, raw);
            const out = s.t.takeOutput(a);
            if (out.len > 0) s.addOutput(out);
            if (!s.t.alive.load(.acquire)) {
                s.lock.lockUncancelable(s.io());
                if (s.state != .ended and s.state != .failed) {
                    s.state = .ended;
                    s.changes += 1;
                }
                s.changed.broadcast(s.io());
                s.lock.unlock(s.io());
                // 适配器没了：把最后的输出收完再走
                const rest = s.t.takeOutput(a);
                if (rest.len > 0) s.addOutput(rest);
                return;
            }
            s.t.waitMessage(seen, 100);
        }
    }

    fn handle(s: *Session, a: Allocator, raw: []const u8) void {
        const msg = std.json.parseFromSliceLeaky(Value, a, raw, .{}) catch return;
        const kind = str(get(msg, "type")) orelse "";
        if (std.mem.eql(u8, kind, "response")) {
            const seq: i64 = if (get(msg, "request_seq") == .integer) get(msg, "request_seq").integer else return;
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            if (seq == s.launch_seq) {
                // launch / attach 的答复：失败就是启动失败
                const ok = get(msg, "success") == .bool and get(msg, "success").bool;
                if (!ok) {
                    s.state = .failed;
                    s.failure = s.arena.allocator().dupe(u8, str(get(get(get(msg, "body"), "error"), "format")) orelse str(get(msg, "message")) orelse "启动失败") catch "启动失败";
                    s.changes += 1;
                } else if (s.state == .starting) s.state = .running;
                s.changed.broadcast(s.io());
                return;
            }
            const copy = s.gpa.dupe(u8, raw) catch return;
            s.responses.put(s.gpa, seq, copy) catch s.gpa.free(copy);
            s.changed.broadcast(s.io());
            return;
        }
        if (std.mem.eql(u8, kind, "request")) {
            // 适配器反过来的请求（runInTerminal、startDebugging）：还不支持
            const reply = std.json.Stringify.valueAlloc(a, .{ .seq = 0, .type = "response", .request_seq = get(msg, "seq"), .command = get(msg, "command"), .success = false, .message = "my-agent-tools（Zig 版）不支持这个请求" }, .{}) catch return;
            s.t.send(reply) catch {};
            return;
        }
        const body = get(msg, "body");
        const event = str(get(msg, "event")) orelse "";
        if (std.mem.eql(u8, event, "initialized")) {
            const th = std.Thread.spawn(.{}, configureThread, .{s}) catch return;
            th.detach();
        } else if (std.mem.eql(u8, event, "stopped")) {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            const sa = s.arena.allocator();
            s.state = .stopped;
            s.stop = .{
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
            if (s.state == .stopped) s.state = .running;
        } else if (std.mem.eql(u8, event, "exited")) {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            if (get(body, "exitCode") == .integer) s.exit_code = get(body, "exitCode").integer;
        } else if (std.mem.eql(u8, event, "terminated")) {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            if (s.state != .failed) s.state = .ended;
            s.changes += 1;
            s.changed.broadcast(s.io());
        } else if (std.mem.eql(u8, event, "output")) {
            const cat = str(get(body, "category")) orelse "console";
            const text = str(get(body, "output")) orelse return;
            if (std.mem.eql(u8, cat, "stdout") or std.mem.eql(u8, cat, "stderr")) s.addOutput(text) else if (std.mem.eql(u8, cat, "important")) s.addNote(std.mem.trim(u8, text, " \r\n"));
        } else if (std.mem.eql(u8, event, "breakpoint")) {
            const bp = get(body, "breakpoint");
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            s.updateStatus(bp);
        }
    }

    fn addOutput(s: *Session, text: []const u8) void {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        for (text) |c| {
            if (c == '\n') {
                const line = s.gpa.dupe(u8, std.mem.trimEnd(u8, s.partial.items, "\r")) catch return;
                var valid: std.ArrayList(u8) = .empty;
                rpc.appendValidUtf8(s.gpa, &valid, line) catch {};
                s.gpa.free(line);
                s.output.append(s.gpa, valid.toOwnedSlice(s.gpa) catch return) catch return;
                s.partial.clearRetainingCapacity();
                if (s.output.items.len > output_keep) {
                    s.gpa.free(s.output.orderedRemove(0));
                    s.dropped += 1;
                }
            } else s.partial.append(s.gpa, c) catch return;
        }
    }

    pub fn addNote(s: *Session, text: []const u8) void {
        if (text.len == 0) return;
        const copy = s.gpa.dupe(u8, text) catch return;
        s.notes.append(s.gpa, copy) catch s.gpa.free(copy);
    }

    // ───────────── 断点 ─────────────

    fn configureThread(s: *Session) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var why: []const u8 = "";
        s.lock.lockUncancelable(s.io());
        const files = a.dupe(FileBps, s.breakpoints.items) catch &.{};
        s.lock.unlock(s.io());
        for (files) |fb| s.sendBreakpoints(a, fb.path, fb.list) catch |e| {
            s.lock.lockUncancelable(s.io());
            s.addNote(a.print("下断点失败（{s}）：{t}", .{ fb.path, e }) catch "下断点失败");
            s.lock.unlock(s.io());
        };
        _ = s.request(a, "setExceptionBreakpoints", .{ .filters = s.exception_filters }, request_ms, &why, a) catch {};
        _ = s.request(a, "configurationDone", Empty{}, request_ms, &why, a) catch {};
    }

    fn sendBreakpoints(s: *Session, a: Allocator, path: []const u8, list: []const Bp) !void {
        const Src = struct { line: u32, condition: ?[]const u8 = null, hitCondition: ?[]const u8 = null, logMessage: ?[]const u8 = null };
        var bps: std.ArrayList(Src) = .empty;
        for (list) |b| try bps.append(a, .{ .line = b.line, .condition = b.condition, .hitCondition = b.hit, .logMessage = b.log });
        var why: []const u8 = "";
        const body_json = try std.json.Stringify.valueAlloc(a, .{ .source = .{ .path = path }, .breakpoints = bps.items }, .{ .emit_null_optional_fields = false });
        const args = try std.json.parseFromSliceLeaky(Value, a, body_json, .{});
        const body = try s.request(a, "setBreakpoints", args, request_ms, &why, a);
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        const results = if (get(body, "breakpoints") == .array) get(body, "breakpoints").array.items else &.{};
        for (list, 0..) |b, i| {
            const r: Value = if (i < results.len) results[i] else .null;
            s.setStatus(path, b.line, r);
        }
    }

    fn setStatus(s: *Session, path: []const u8, line: u32, r: Value) void {
        const sa = s.arena.allocator();
        const status: BpStatus = .{
            .verified = get(r, "verified") == .bool and get(r, "verified").bool,
            .actual_line = if (get(r, "line") == .integer) @intCast(@max(0, get(r, "line").integer)) else null,
            .message = if (str(get(r, "message"))) |m| sa.dupe(u8, m) catch null else null,
        };
        for (s.bp_status.items) |*x| if (std.ascii.eqlIgnoreCase(x.path, path) and x.line == line) {
            x.status = status;
            return;
        };
        s.bp_status.append(sa, .{ .path = sa.dupe(u8, path) catch return, .line = line, .status = status }) catch {};
    }

    /// breakpoint 事件：按适配器给的行号对上（只更新已经认得的）
    fn updateStatus(s: *Session, bp: Value) void {
        const line: u32 = if (get(bp, "line") == .integer) @intCast(@max(0, get(bp, "line").integer)) else return;
        const path = str(get(get(bp, "source"), "path")) orelse return;
        for (s.bp_status.items) |*x| if (std.ascii.eqlIgnoreCase(x.path, path) and (x.line == line or x.status.actual_line == line)) {
            x.status.verified = get(bp, "verified") == .bool and get(bp, "verified").bool;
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

    /// 换掉一个文件的断点（会话在跑时马上发给适配器）
    pub fn updateBreakpoints(s: *Session, a: Allocator, path: []const u8, list: []const Bp) !void {
        {
            s.lock.lockUncancelable(s.io());
            defer s.lock.unlock(s.io());
            const sa = s.arena.allocator();
            const copy: FileBps = .{ .path = try sa.dupe(u8, path), .list = try dupeBps(sa, list) };
            for (s.breakpoints.items) |*fb| if (std.ascii.eqlIgnoreCase(fb.path, path)) {
                fb.* = copy;
                break;
            } else try s.breakpoints.append(sa, copy);
        }
        try s.sendBreakpoints(a, path, list);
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

    /// continue / next / stepIn / stepOut
    pub fn resumeWith(s: *Session, a: Allocator, command: []const u8, thread: ?i64, why: *[]const u8) !void {
        const snap = s.snapshot();
        const tid = thread orelse snap.stop.thread;
        _ = try s.request(a, command, .{ .threadId = tid }, request_ms, why, a);
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        if (s.state == .stopped) s.state = .running;
    }

    pub fn pause(s: *Session, a: Allocator, why: *[]const u8) !void {
        _ = try s.request(a, "pause", .{ .threadId = s.snapshot().stop.thread }, request_ms, why, a);
    }

    /// 写进程序的标准输入（eof：写完关掉，程序读到 EOF）
    pub fn writeStdin(s: *Session, text: []const u8, eof: bool) !void {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        if (s.stdin_closed) return error.StdinClosed;
        const f = s.t.child.stdin orelse return error.StdinClosed;
        if (text.len > 0) f.writeStreamingAll(s.io(), text) catch return error.StdinClosed;
        if (eof) {
            f.close(s.io());
            s.t.child.stdin = null;
            s.stdin_closed = true;
        }
    }

    /// 取走新的程序输出：最近 limit 行（在 a 里）和更早没给的行数
    pub fn takeOutput(s: *Session, a: Allocator, limit: usize) !struct { lines: []const []const u8, skipped: usize } {
        s.lock.lockUncancelable(s.io());
        defer s.lock.unlock(s.io());
        const total = s.dropped + s.output.items.len;
        const fresh_from = @max(s.seen, s.dropped);
        const fresh = total - fresh_from;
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
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const out = s.t.takeOutput(arena.allocator());
        if (out.len > 0) s.addOutput(out);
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

extern "kernel32" fn GetProcessId(process: std.os.windows.HANDLE) callconv(.winapi) u32;

fn killTree(gpa: Allocator, io: std.Io, pid: u32) void {
    var buf: [16]u8 = undefined;
    const p = std.mem.print(&buf, "{d}", .{pid}) catch return;
    const r = std.process.run(gpa, io, .{ .argv = &.{ "taskkill", "/PID", p, "/T", "/F" } }) catch return;
    gpa.free(r.stdout);
    gpa.free(r.stderr);
}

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
