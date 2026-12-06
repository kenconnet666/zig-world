//! MCP 2026-07-28 新协议在启动器里的适配（做法同 Rust 版 mat 的 modern.rs）：工作进程照旧说老协议（initialize 握手），
//! 启动器对客户端说新协议——回答 `server/discover`，请求的 `_meta` 剥掉再转，回复补 `resultType`，
//! 列表补缓存字段，工具列表变化走 `subscriptions/listen` 的订阅。
//!
//! 耗时的调用（跑构建与测试的 pwsh，见 runsAsTask）一开始就作为 tasks 扩展里的任务（`resultType: "task"`）：
//! Claude Code 马上把它放进后台、自己轮询，做完通知模型；别的调用照常等结果。
//! 规范：https://modelcontextprotocol.io/specification/2026-07-28 与 tasks 扩展。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const worker = @import("worker.zig");

pub const version = "2026-07-28";
const meta_version = "io.modelcontextprotocol/protocolVersion";
const meta_capabilities = "io.modelcontextprotocol/clientCapabilities";
const meta_server_info = "io.modelcontextprotocol/serverInfo";
const meta_subscription = "io.modelcontextprotocol/subscriptionId";
const tasks_extension = "io.modelcontextprotocol/tasks";
/// 建议客户端轮询的间隔、任务结果留多久
const poll_ms = 1000;
const ttl_ms = 3600 * 1000;

fn getPath(v: Value, keys: []const []const u8) ?Value {
    var cur = v;
    for (keys) |k| {
        if (cur != .object) return null;
        cur = cur.object.get(k) orelse return null;
    }
    return cur;
}

fn meta(msg: Value) ?Value {
    const m = getPath(msg, &.{ "params", "_meta" }) orelse return null;
    return if (m == .object) m else null;
}

/// 这条消息是不是新协议的：`server/discover` 探测，或请求的 `_meta` 里写了协议版本
pub fn isModern(msg: Value) bool {
    if (worker.str(msg, "method")) |m| if (std.mem.eql(u8, m, "server/discover")) return true;
    const m = meta(msg) orelse return false;
    return m.object.contains(meta_version);
}

/// 请求写的协议版本不是我们支持的：-32022 错误（客户端照 supported 重试）；没写或写对了是 null
pub fn versionError(a: Allocator, msg: Value) ?[]u8 {
    const m = meta(msg) orelse return null;
    const requested = worker.str(m, meta_version) orelse return null;
    if (std.mem.eql(u8, requested, version)) return null;
    return std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = msg.object.get("id"), .@"error" = .{ .code = -32022, .message = "Unsupported protocol version", .data = .{ .supported = .{version}, .requested = requested } } }, .{}) catch null;
}

/// 客户端在这个请求上声明了 tasks 扩展：可以把它作为任务
pub fn acceptsTasks(msg: Value) bool {
    const m = meta(msg) orelse return false;
    return getPath(m, &.{ meta_capabilities, "extensions", tasks_extension }) != null;
}

/// 请求的进度令牌（作为任务的调用，它的进度通知不再往外发）
pub fn progressToken(msg: Value) ?Value {
    const m = meta(msg) orelse return null;
    return m.object.get("progressToken");
}

fn paramsObject(a: Allocator, msg: *Value) ?*std.json.ObjectMap {
    if (msg.* != .object) return null;
    const gop = msg.object.getOrPut(a, "params") catch return null;
    if (!gop.found_existing) gop.value_ptr.* = .{ .object = .empty };
    return if (gop.value_ptr.* == .object) &gop.value_ptr.object else null;
}

/// 作为任务的调用转给工作进程时写明 `background: true`：pwsh 据此放进单独的会话，不堵前台的命令
pub fn markBackground(a: Allocator, msg: *Value) void {
    const params = paramsObject(a, msg) orelse return;
    const name = params.get("name") orelse return;
    if (name != .string or !std.mem.eql(u8, name.string, "pwsh")) return;
    const args = params.getPtr("arguments") orelse return;
    if (args.* == .object) args.object.put(a, "background", .{ .bool = true }) catch {};
}

/// 客户端不支持 tasks 扩展（桌面版 Claude Code 默认不声明）时，耗时的调用交给 mat 自己的后台：
/// 工作进程马上回“已在后台跑：任务 #n”，做完由 my-workbench 取走送回会话
pub fn markDetach(a: Allocator, msg: *Value) void {
    const params = paramsObject(a, msg) orelse return;
    const gop = params.getOrPut(a, "_meta") catch return;
    if (!gop.found_existing or gop.value_ptr.* != .object) gop.value_ptr.* = .{ .object = .empty };
    gop.value_ptr.object.put(a, worker.meta_detach, .{ .bool = true }) catch {};
}

/// 转给工作进程前剥掉新协议的 `_meta` 键（`io.modelcontextprotocol/…`），progressToken 之类留着
pub fn stripMeta(a: Allocator, msg: *Value) void {
    if (msg.* != .object) return;
    const params = msg.object.getPtr("params") orelse return;
    if (params.* != .object) return;
    const m = params.object.getPtr("_meta") orelse return;
    if (m.* != .object) return;
    var i: usize = 0;
    while (i < m.object.count()) {
        if (std.mem.startsWith(u8, m.object.keys()[i], "io.modelcontextprotocol/")) m.object.orderedRemoveAt(i) else i += 1;
    }
    if (m.object.count() == 0) _ = params.object.orderedRemove("_meta");
    _ = a;
}

/// `server/discover` 的回复：能力、说明、服务器信息取自工作进程的 initialize 结果，再声明 tasks 扩展
pub fn discoverResult(a: Allocator, id: Value, init: Value) ![]u8 {
    var caps: Value = if (getPath(init, &.{"capabilities"})) |c| c else .{ .object = .empty };
    if (caps == .object) {
        var ext: std.json.ObjectMap = .empty;
        try ext.put(a, tasks_extension, .{ .object = .empty });
        try caps.object.put(a, "extensions", .{ .object = ext });
    }
    var info: std.json.ObjectMap = .empty;
    try info.put(a, meta_server_info, getPath(init, &.{"serverInfo"}) orelse .null);
    return std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = id, .result = .{
        .resultType = "complete",
        .supportedVersions = .{version},
        .capabilities = caps,
        ._meta = Value{ .object = info },
        .ttlMs = 60_000,
        .cacheScope = "private",
        .instructions = getPath(init, &.{"instructions"}) orelse .null,
    } }, .{});
}

/// 老协议客户端的 initialize：用工作进程的握手结果回答，版本按客户端要的
pub fn legacyInitializeResult(a: Allocator, id: Value, init: Value, requested: ?[]const u8) ![]u8 {
    var result = init;
    if (requested) |r| if (result == .object) try result.object.put(a, "protocolVersion", .{ .string = r });
    return std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = id, .result = result }, .{});
}

/// 工作进程回的结果改成新协议的：补 `resultType`；`tools/list` 这类列表补缓存字段
pub fn modernReply(a: Allocator, reply: *Value, method: []const u8) void {
    if (reply.* != .object) return;
    const r = reply.object.getPtr("result") orelse return;
    if (r.* != .object) return;
    if (!r.object.contains("resultType")) r.object.put(a, "resultType", .{ .string = "complete" }) catch {};
    if (std.mem.endsWith(u8, method, "/list")) {
        // 工具会随热升级变：缓存短一点，换版时还会经订阅通知
        if (!r.object.contains("ttlMs")) r.object.put(a, "ttlMs", .{ .integer = 10_000 }) catch {};
        if (!r.object.contains("cacheScope")) r.object.put(a, "cacheScope", .{ .string = "private" }) catch {};
    }
}

/// 订阅的确认：`subscriptions/listen` 只认工具列表变化
pub fn listenAcknowledged(a: Allocator, id: Value) ![]u8 {
    var m: std.json.ObjectMap = .empty;
    try m.put(a, meta_subscription, id);
    return std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .method = "notifications/subscriptions/acknowledged", .params = .{ .notifications = .{ .toolsListChanged = true }, ._meta = Value{ .object = m } } }, .{});
}

/// 订阅上的工具列表变化通知
pub fn toolsChanged(a: Allocator, subscription: Value) ![]u8 {
    var m: std.json.ObjectMap = .empty;
    try m.put(a, meta_subscription, subscription);
    return std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .method = "notifications/tools/list_changed", .params = .{ ._meta = Value{ .object = m } } }, .{});
}

// ─── 哪些调用一开始就转后台 ───

/// 这次工具调用要不要一开始就放进后台（客户端支持时做成它的原生任务）：`pwsh`——参数写了 `background` 听它的；
/// 没写时看命令是不是构建、测试、类型检查、安装依赖。`check` 只有明显慢的（见 slowCheck）；其余的 check、`lint` 留在前台：
/// 改完代码马上要看结果，增量检查一两秒，做成任务反而要多等一次通知
pub fn runsAsTask(tool: []const u8, args: Value) bool {
    if (std.mem.eql(u8, tool, "check")) return slowCheck(args);
    if (!std.mem.eql(u8, tool, "pwsh")) return false;
    if (args == .object) if (args.object.get("background")) |b| if (b == .bool) return b.bool;
    const cmd = worker.str(args, "command") orelse return false;
    var buf: [16 * 1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    return slowCommand(outsideHereStrings(fba.allocator(), cmd) catch cmd);
}

/// 明显慢的 check（几十秒到几分钟）：整个模块的测试（`zig build test` / `test-xxx` 不带 `-Dtest-filter`）、编出整个程序的步骤
/// （`build-xxx`、`run-xxx`）、`watch: false` 的一次性构建（冷编）、`cargo test` / `cargo build`。
/// 原来 check 一律留在前台，跑整套测试时只能在界面上「转到后台」进 mat 自己的任务表，和 pwsh 的原生任务分在两处
fn slowCheck(args: Value) bool {
    // 参数写了 background 听它的（同 pwsh）：带过滤的测试碰上冷编、几分钟的仿真测试，调用的人知道会久
    if (args == .object) if (args.object.get("background")) |b| if (b == .bool) return b.bool;
    const cmd = worker.str(args, "command") orelse return false; // 默认 build check：常驻增量，快
    if (std.mem.find(u8, cmd, "test-filter") != null) return false;
    if (args == .object) if (args.object.get("watch")) |w| if (w == .bool and !w.bool) return true;
    var words = std.mem.tokenizeAny(u8, cmd, " \t");
    var first = words.next() orelse return false;
    if (std.mem.eql(u8, first, "zig")) first = words.next() orelse return false;
    const cargo = !std.mem.eql(u8, first, "build");
    if (cargo) {
        // cargo 的子命令：test / build 慢，check / clippy 照旧前台
        return std.mem.eql(u8, first, "test") or std.mem.eql(u8, first, "build");
    }
    while (words.next()) |w| {
        if (std.mem.startsWith(u8, w, "-")) continue;
        if (std.mem.eql(u8, w, "test") or std.mem.startsWith(u8, w, "test-") or std.mem.startsWith(u8, w, "build-") or std.mem.startsWith(u8, w, "run-")) return true;
    }
    return false;
}

/// 命令里 here-string（@'…'@、@"…"@）以外的部分：里面是文字不是要跑的命令。
/// 实际碰到：提交说明里写了“cargo test 69 个都过”，git commit 被当成测试转进了后台
fn outsideHereStrings(a: Allocator, command: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var closing: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, command, '\n');
    while (lines.next()) |line| {
        if (closing) |end| {
            // 结束符在行首：'@ 或 "@，后面的又是命令
            if (std.mem.startsWith(u8, line, end)) {
                try out.appendSlice(a, line[end.len..]);
                try out.append(a, '\n');
                closing = null;
            }
            continue;
        }
        const trimmed = std.mem.trimEnd(u8, line, " \t\r");
        if (std.mem.endsWith(u8, trimmed, "@'")) {
            try out.appendSlice(a, trimmed[0 .. trimmed.len - 2]);
            closing = "'@";
        } else if (std.mem.endsWith(u8, trimmed, "@\"")) {
            try out.appendSlice(a, trimmed[0 .. trimmed.len - 2]);
            closing = "\"@";
        } else try out.appendSlice(a, line);
        try out.append(a, '\n');
    }
    return out.items;
}

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn wordIn(w: []const u8, set: []const []const u8) bool {
    for (set) |s| if (std.ascii.eqlIgnoreCase(w, s)) return true;
    return false;
}

/// 跑构建、测试、类型检查、安装依赖的命令：动辄几十秒到几分钟。规则同 Rust 版的正则（不分大小写，按词），另加 zig build / test：
/// cargo build|test|check|clippy|nextest|bench|doc|install；pnpm|npm|yarn|bun 同一句里后面有 test|build|typecheck|lint|e2e|install|ci；
/// vitest jest playwright tsc tsgo mocha pytest gradle(w) mvn msbuild ninja；dotnet build|test|publish；go build|test；zig build|test
fn slowCommand(cmd: []const u8) bool {
    var statements = std.mem.tokenizeAny(u8, cmd, "\n;|&");
    while (statements.next()) |st| {
        var words: [64][]const u8 = undefined;
        var n: usize = 0;
        var i: usize = 0;
        while (i < st.len and n < words.len) {
            while (i < st.len and !isWordChar(st[i])) i += 1;
            const s = i;
            while (i < st.len and isWordChar(st[i])) i += 1;
            if (i > s) {
                words[n] = st[s..i];
                n += 1;
            }
        }
        for (words[0..n], 0..) |w, k| {
            const next: []const u8 = if (k + 1 < n) words[k + 1] else "";
            if (std.ascii.eqlIgnoreCase(w, "cargo") and wordIn(next, &.{ "build", "test", "check", "clippy", "nextest", "bench", "doc", "install" })) return true;
            if (wordIn(w, &.{ "pnpm", "npm", "yarn", "bun" })) for (words[k + 1 .. n]) |later| if (wordIn(later, &.{ "test", "build", "typecheck", "lint", "e2e", "install", "ci" })) return true;
            if (wordIn(w, &.{ "vitest", "jest", "playwright", "tsc", "tsgo", "mocha", "pytest", "gradle", "gradlew", "mvn", "msbuild", "ninja" })) return true;
            if (std.ascii.eqlIgnoreCase(w, "dotnet") and wordIn(next, &.{ "build", "test", "publish" })) return true;
            if (std.ascii.eqlIgnoreCase(w, "go") and wordIn(next, &.{ "build", "test" })) return true;
            if ((std.ascii.eqlIgnoreCase(w, "zig") or std.ascii.eqlIgnoreCase(w, "exe")) and wordIn(next, &.{ "build", "test" })) return true;
        }
    }
    return false;
}

// ─── tasks 扩展的任务表（启动器里）───

pub const Tasks = struct {
    gpa: Allocator,
    io: std.Io,
    map: std.StringArrayHashMapUnmanaged(Task) = .empty,

    pub const Status = enum { working, completed, failed, cancelled };

    pub const Task = struct {
        /// 转给工作进程时的请求号（取消时用，JSON 文字）
        request: []u8,
        tool: []u8,
        status: Status = .working,
        created_ms: i64,
        updated_ms: i64,
        /// 做完的结果："result" 或 "error" 和它的 JSON 文字
        outcome_key: []const u8 = "",
        outcome: []u8 = &.{},
    };

    pub fn init(gpa: Allocator, io: std.Io) Tasks {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(t: *Tasks) void {
        for (t.map.keys(), t.map.values()) |k, *v| {
            t.gpa.free(k);
            t.freeTask(v);
        }
        t.map.deinit(t.gpa);
    }

    fn freeTask(t: *Tasks, v: *Task) void {
        t.gpa.free(v.request);
        t.gpa.free(v.tool);
        t.gpa.free(v.outcome);
    }

    fn nowMs(t: *Tasks) i64 {
        return @intCast(@divTrunc(std.Io.Clock.real.now(t.io).nanoseconds, std.time.ns_per_ms));
    }

    /// 任务的公共字段（创建时与 tasks/get 都带）
    fn writeFields(w: *std.json.Stringify, id: []const u8, task: *const Task) !void {
        try w.objectField("taskId");
        try w.write(id);
        try w.objectField("status");
        try w.write(@tagName(task.status));
        var b1: [32]u8 = undefined;
        var b2: [32]u8 = undefined;
        try w.objectField("createdAt");
        try w.write(iso(&b1, task.created_ms));
        try w.objectField("lastUpdatedAt");
        try w.write(iso(&b2, task.updated_ms));
        try w.objectField("ttlMs");
        try w.write(ttl_ms);
        try w.objectField("pollIntervalMs");
        try w.write(poll_ms);
        if (task.status == .working) {
            var b3: [128]u8 = undefined;
            try w.objectField("statusMessage");
            try w.write(std.mem.print(&b3, "mat {s} 还在做", .{task.tool}) catch "mat 还在做");
        }
    }

    /// 登记一个任务，返回任务号和回给客户端的 `resultType: "task"`；调用本身照常转给工作进程，它的回复收进任务（finish）
    pub fn create(t: *Tasks, a: Allocator, client_id: Value, request: Value, tool: []const u8) !struct { []const u8, []u8 } {
        var raw: [16]u8 = undefined;
        t.io.random(&raw);
        const id = try t.gpa.dupe(u8, &std.fmt.bytesToHex(raw, .lower));
        errdefer t.gpa.free(id);
        const now = t.nowMs();
        const task: Task = .{ .request = try std.json.Stringify.valueAlloc(t.gpa, request, .{}), .tool = try t.gpa.dupe(u8, tool), .created_ms = now, .updated_ms = now };
        try t.map.put(t.gpa, id, task);
        var aw: std.Io.Writer.Allocating = .init(a);
        var w: std.json.Stringify = .{ .writer = &aw.writer };
        try w.beginObject();
        try w.objectField("jsonrpc");
        try w.write("2.0");
        try w.objectField("id");
        try w.write(client_id);
        try w.objectField("result");
        try w.beginObject();
        try writeFields(&w, id, t.map.getPtr(id).?);
        try w.objectField("resultType");
        try w.write("task");
        try w.endObject();
        try w.endObject();
        return .{ id, aw.written() };
    }

    /// 工作进程回了：结果收进任务（工具报错也是 completed，带 isError；JSON-RPC 错误是 failed）
    pub fn finish(t: *Tasks, id: []const u8, reply: Value) void {
        const task = t.map.getPtr(id) orelse return;
        if (task.status != .working) return; // 已经取消
        task.updated_ms = t.nowMs();
        if (reply == .object) if (reply.object.get("error")) |e| {
            task.status = .failed;
            task.outcome_key = "error";
            task.outcome = std.json.Stringify.valueAlloc(t.gpa, e, .{}) catch &.{};
            return;
        };
        task.status = .completed;
        task.outcome_key = "result";
        var arena: std.heap.ArenaAllocator = .init(t.gpa);
        defer arena.deinit();
        var result: Value = if (reply == .object) reply.object.get("result") orelse .{ .object = .empty } else .{ .object = .empty };
        if (result == .object and !result.object.contains("resultType")) result.object.put(arena.allocator(), "resultType", .{ .string = "complete" }) catch {};
        task.outcome = std.json.Stringify.valueAlloc(t.gpa, result, .{}) catch &.{};
    }

    /// 工作进程意外退出：还在做的任务都算失败
    pub fn failAll(t: *Tasks, message: []const u8) void {
        for (t.map.values()) |*task| if (task.status == .working) {
            task.status = .failed;
            task.updated_ms = t.nowMs();
            task.outcome_key = "error";
            task.outcome = std.json.Stringify.valueAlloc(t.gpa, .{ .code = -32603, .message = message }, .{}) catch &.{};
        };
    }

    /// `tasks/get` 的回复
    pub fn get(t: *Tasks, a: Allocator, client_id: Value, id: []const u8) ![]u8 {
        const task = t.map.getPtr(id) orelse return notFound(a, client_id);
        var aw: std.Io.Writer.Allocating = .init(a);
        var w: std.json.Stringify = .{ .writer = &aw.writer };
        try w.beginObject();
        try w.objectField("jsonrpc");
        try w.write("2.0");
        try w.objectField("id");
        try w.write(client_id);
        try w.objectField("result");
        try w.beginObject();
        try writeFields(&w, id, task);
        try w.objectField("resultType");
        try w.write("complete");
        if (task.outcome.len > 0) {
            try w.objectField(task.outcome_key);
            try w.beginWriteRaw();
            try w.writer.writeAll(task.outcome);
            w.endWriteRaw();
        }
        try w.endObject();
        try w.endObject();
        return aw.written();
    }

    /// `tasks/cancel`：标成取消，返回回复和要发给工作进程的取消通知（还在做的才有）
    pub fn cancel(t: *Tasks, a: Allocator, client_id: Value, id: []const u8) !struct { []u8, ?[]u8 } {
        const task = t.map.getPtr(id) orelse return .{ try notFound(a, client_id), null };
        var notify: ?[]u8 = null;
        if (task.status == .working) {
            task.status = .cancelled;
            task.updated_ms = t.nowMs();
            notify = try a.print("{{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{{\"requestId\":{s},\"reason\":\"客户端取消了任务\"}}}}", .{task.request});
        }
        return .{ try std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = client_id, .result = .{ .resultType = "complete" } }, .{}), notify };
    }

    /// 还在做的任务（换版要等它们做完）
    pub fn working(t: *Tasks) usize {
        var n: usize = 0;
        for (t.map.values()) |task| n += @intFromBool(task.status == .working);
        return n;
    }

    /// 过了留存期的删掉
    pub fn purge(t: *Tasks) void {
        const now = t.nowMs();
        var i: usize = 0;
        while (i < t.map.count()) {
            const task = &t.map.values()[i];
            if (task.status != .working and now - task.created_ms > ttl_ms) {
                t.gpa.free(t.map.keys()[i]);
                t.freeTask(task);
                t.map.orderedRemoveAt(i);
            } else i += 1;
        }
    }
};

fn notFound(a: Allocator, client_id: Value) ![]u8 {
    return std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = client_id, .@"error" = .{ .code = -32602, .message = "Failed to retrieve task: Task not found" } }, .{});
}

/// ISO 8601 的 UTC 时间（2026-11-29T08:30:00.123Z）：按天数推公历日期（Howard Hinnant 的 civil_from_days）
fn iso(buf: []u8, ms: i64) []const u8 {
    const secs = @divFloor(ms, 1000);
    const days = @divFloor(secs, 86_400);
    const rest = secs - days * 86_400;
    const z = days + 719_468;
    const era = @divFloor(z, 146_097);
    const doe = z - era * 146_097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36_524) - @divFloor(doe, 146_096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const day = doy - @divFloor(153 * mp + 2, 5) + 1;
    const month = if (mp < 10) mp + 3 else mp - 9;
    const year = yoe + era * 400 + @as(i64, @intFromBool(month <= 2));
    return std.mem.print(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        @as(u64, @intCast(year)),              @as(u64, @intCast(month)),            @as(u64, @intCast(day)),
        @as(u64, @intCast(@divFloor(rest, 3600))), @as(u64, @intCast(@mod(@divFloor(rest, 60), 60))), @as(u64, @intCast(@mod(rest, 60))),
        @as(u64, @intCast(@mod(ms, 1000))),
    }) catch "";
}

// ───────────── 测试 ─────────────

const testing = std.testing;

fn parse(a: Allocator, text: []const u8) Value {
    return std.json.parseFromSliceLeaky(Value, a, text, .{}) catch unreachable;
}

test "新协议：ISO 时间" {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("1970-01-01T00:00:00.000Z", iso(&buf, 0));
    try testing.expectEqualStrings("2026-11-29T14:32:25.187Z", iso(&buf, 1_795_962_745_187));
}

test "新协议：慢的调用作为任务（同 Rust 版的用例，另加 zig build）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pwsh = struct {
        fn f(al: Allocator, command: []const u8) bool {
            var obj: std.json.ObjectMap = .empty;
            obj.put(al, "command", .{ .string = command }) catch unreachable;
            return runsAsTask("pwsh", .{ .object = obj });
        }
    }.f;
    for ([_][]const u8{ "cargo build --release", "cd x; cargo test -q", "pnpm test packages/ui", "pnpm -C apps/docs test:browser", "npx tsc -p .", "npm run build", "pnpm install", "dotnet test", "go test ./...", "pnpm -s lint", "& \"$env:LOCALAPPDATA\\zig\\0.17.1\\zig.exe\" build test-kit" }) |slow| {
        if (!pwsh(a, slow)) {
            std.debug.print("应该算慢：{s}\n", .{slow});
            return error.TestUnexpectedResult;
        }
    }
    for ([_][]const u8{ "git status", "cargo --version", "Get-ChildItem", "pnpm --version", "node -e 1", "Start-Sleep 5", "zig version" }) |quick| {
        if (pwsh(a, quick)) {
            std.debug.print("应该算快：{s}\n", .{quick});
            return error.TestUnexpectedResult;
        }
    }
    try testing.expect(!runsAsTask("check", .{ .object = .empty }) and !runsAsTask("lint", .{ .object = .empty }));
    // check：整个模块的测试、编整个程序、一次性的冷编、cargo test / build 做成任务；带过滤的单测、build check、cargo check 留在前台
    for ([_][]const u8{
        "{\"command\": \"build test-physics test-mech-plugin\"}",
        "{\"command\": \"build test\"}",
        "{\"command\": \"build build-ide\"}",
        "{\"command\": \"build check\", \"watch\": false}",
        "{\"command\": \"test --workspace\"}",
        "{\"command\": \"zig build test-ui\"}",
    }) |slow| try testing.expect(runsAsTask("check", parse(a, slow)));
    for ([_][]const u8{
        "{\"command\": \"build test-physics -Dtest-filter=摆动\"}",
        "{\"command\": \"build check\"}",
        "{\"command\": \"check --all-targets\"}",
        "{\"command\": \"tsconfig.json\"}",
    }) |quick| try testing.expect(!runsAsTask("check", parse(a, quick)));
    // 写了 background 听它的：带过滤的测试碰上冷编时调用的人自己说
    try testing.expect(runsAsTask("check", parse(a, "{\"command\": \"build test-physics -Dtest-filter=摆动\", \"background\": true}")));
    try testing.expect(!runsAsTask("check", parse(a, "{\"command\": \"build test-ui\", \"background\": false}")));
    try testing.expect(!pwsh(a, "git add -A; git commit -q -F - @'\n修好了\n\ncargo test 69 个都过\n'@"));
    try testing.expect(!pwsh(a, "$m = @\"\npnpm test 过了\n\"@\ngit commit -m $m"));
    try testing.expect(pwsh(a, "$m = @'\n说明\n'@; cargo test"));
    try testing.expect(runsAsTask("pwsh", parse(a, "{\"command\": \"Start-Sleep 60\", \"background\": true}")));
    try testing.expect(!runsAsTask("pwsh", parse(a, "{\"command\": \"cargo test\", \"background\": false}")));
    var marked = parse(a, "{\"params\":{\"name\":\"pwsh\",\"arguments\":{\"command\":\"cargo test\"}}}");
    markBackground(a, &marked);
    try testing.expect(getPath(marked, &.{ "params", "arguments", "background" }).?.bool);
    var detached = parse(a, "{\"params\":{\"name\":\"check\",\"_meta\":{\"progressToken\":\"p\"}}}");
    markDetach(a, &detached);
    try testing.expectEqualStrings("p", getPath(detached, &.{ "params", "_meta", "progressToken" }).?.string);
    try testing.expect(getPath(detached, &.{ "params", "_meta", worker.meta_detach }).?.bool);
}

test "新协议：任务的一生（创建、做完、取消、找不到）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ts: Tasks = .init(testing.allocator, testing.io);
    defer ts.deinit();
    const id, const reply = try ts.create(a, .{ .integer = 7 }, .{ .integer = 7 }, "check");
    const r = parse(a, reply);
    try testing.expectEqualStrings("task", getPath(r, &.{ "result", "resultType" }).?.string);
    try testing.expectEqualStrings("working", getPath(r, &.{ "result", "status" }).?.string);
    try testing.expectEqual(@as(usize, 1), ts.working());
    ts.finish(id, parse(a, "{\"id\":7,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"通过\"}]}}"));
    const got = parse(a, try ts.get(a, .{ .integer = 9 }, id));
    try testing.expectEqualStrings("completed", getPath(got, &.{ "result", "status" }).?.string);
    try testing.expectEqualStrings("通过", getPath(got, &.{ "result", "result", "content" }).?.array.items[0].object.get("text").?.string);
    try testing.expectEqual(@as(usize, 0), ts.working());
    const other, _ = try ts.create(a, .{ .integer = 10 }, .{ .integer = 10 }, "pwsh");
    _, const notify = try ts.cancel(a, .{ .integer = 11 }, other);
    try testing.expectEqual(@as(i64, 10), getPath(parse(a, notify.?), &.{ "params", "requestId" }).?.integer);
    try testing.expectEqualStrings("cancelled", getPath(parse(a, try ts.get(a, .{ .integer = 12 }, other)), &.{ "result", "status" }).?.string);
    try testing.expectEqual(@as(i64, -32602), getPath(parse(a, try ts.get(a, .{ .integer = 13 }, "nope")), &.{ "error", "code" }).?.integer);
}

test "新协议：_meta 的处理、discover 和列表的回复" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var call = parse(a, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"search\",\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{\"extensions\":{\"io.modelcontextprotocol/tasks\":{}}},\"progressToken\":\"p1\"}}}");
    try testing.expect(isModern(call) and acceptsTasks(call) and versionError(a, call) == null);
    stripMeta(a, &call);
    try testing.expectEqual(@as(usize, 1), getPath(call, &.{ "params", "_meta" }).?.object.count());
    const old = parse(a, "{\"id\":1,\"method\":\"tools/call\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2025-01-01\"}}}");
    try testing.expect(std.mem.find(u8, versionError(a, old).?, "-32022") != null);
    const init = parse(a, "{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"tools\":{\"listChanged\":true}},\"serverInfo\":{\"name\":\"my-agent-tools\",\"version\":\"0\"}}");
    const discover = parse(a, try discoverResult(a, .{ .integer = 1 }, init));
    try testing.expectEqualStrings(version, getPath(discover, &.{ "result", "supportedVersions" }).?.array.items[0].string);
    try testing.expectEqualStrings("my-agent-tools", getPath(discover, &.{ "result", "_meta", meta_server_info, "name" }).?.string);
    try testing.expect(getPath(discover, &.{ "result", "capabilities", "extensions", tasks_extension }) != null);
    var list = parse(a, "{\"id\":2,\"result\":{\"tools\":[]}}");
    modernReply(a, &list, "tools/list");
    try testing.expectEqualStrings("complete", getPath(list, &.{ "result", "resultType" }).?.string);
    try testing.expectEqualStrings("private", getPath(list, &.{ "result", "cacheScope" }).?.string);
}
