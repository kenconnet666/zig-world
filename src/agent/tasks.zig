//! mat 自己的后台任务（做法和文字同 Rust 版 mat 的 tasks.rs），两种用法：
//! - 客户端说新协议但不支持 MCP 任务（桌面版 Claude Code）：构建、测试由启动器标成马上转后台，这里不等就回“已在后台跑”；
//! - 老协议的客户端：只读的慢调用先在前台等一会儿（默认 10 秒），没做完就转后台接着做。
//! 其余调用一直等，界面上点了「转到后台」（`tasks {detach}`）才转。
//!
//! 做完的结果留在这里：`tasks` 工具列出任务、按 id 等某个任务的全文、取走做完的（my-workbench 插件常驻取，
//! 取到就把结果作为一条消息送进会话）。有在跑、或做完还没取走的任务时不热升级（hold）：换版会丢掉它们。
//!
//! 每次调用的工作在自己的线程里跑；前台在一把锁和一个条件变量上等“做完了”或“要转后台”，转后台和做完之间的竞争也在这把锁里排开。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("tool.zig");

/// 什么时候转后台
pub const Budget = union(enum) {
    /// 不等，马上转（客户端不支持 MCP 任务时的构建、测试）
    now,
    /// 前台等这么久（毫秒）还没做完就转
    after_ms: u64,
    /// 一直等，点了「转到后台」才转
    on_request,
};

/// 工作的结果（text 用 Tasks 的 gpa 分配，交给 Tasks）
pub const Outcome = struct { ok: bool, text: []u8 };

/// 一次工作：f 在工作线程里跑，负责释放 ptr 指的东西
pub const Work = struct { ptr: *anyopaque, f: *const fn (*anyopaque) Outcome };

/// 有不能断的东西时告诉启动器别换版（工作进程接到 launch.Holds）
pub const Hold = struct { ptr: *anyopaque, f: *const fn (*anyopaque, owner: []const u8, items: []const []const u8) void };

const tail_lines = 8;
/// 只留最近这么多个转了后台的任务
const keep_tasks = 50;

pub const Task = struct {
    id: u32 = 0,
    tool: []u8,
    label: []u8,
    /// 完整的参数（pwsh 是整条命令）：label 只是开头，窗格点开时看全
    detail: []u8,
    /// 哪个 JSON-RPC 请求（id 的 JSON 文字，终端里直接调的是空）：启动器按它点名要转后台的调用（见 detach）
    request: []u8,
    started: i96,
    work: Work,
    /// 已经在后台（一开始就转的，或者前台等着时转过去的）：长命令据此放宽超时
    background: std.atomic.Value(bool),
    // 下面的都在 Tasks.lock 里改
    /// 转了后台、列在任务表里（没转的是前台在等的调用）
    listed: bool = false,
    detach_requested: bool = false,
    finished: ?Finished = null,
    taken: bool = false,
    tail: [tail_lines][]u8 = undefined,
    tail_len: usize = 0,
    tail_start: usize = 0,

    const Finished = struct { at: i96, ok: bool, text: []u8 };

    fn recent(t: *const Task, i: usize) []const u8 {
        return t.tail[(t.tail_start + i) % tail_lines];
    }
};

threadlocal var current: ?*Task = null;

/// 当前工作线程里的调用已经在后台跑（不在 Tasks.run 的工作线程里时是 false）
pub fn inBackground() bool {
    const t = current orelse return false;
    return t.background.load(.acquire);
}

/// 拿着任务表锁的地方（看门狗报告用）
pub const Site = enum(u8) { none, run, finish, progress, detach, summary, tool };

/// 任务表锁被拿着不放时调（工作进程写记录、结束自己，启动器重启它）：site 是谁拿着、held_ms 拿了多久、labels 是在跑的任务
pub const StuckHook = *const fn (site: Site, held_ms: i64, labels: []const u8) void;


pub const Tasks = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    all: std.ArrayList(*Task) = .empty,
    next: u32 = 1,
    hold: ?Hold = null,
    /// 看门狗：锁从什么时候开始被拿着（毫秒，0 是没人拿）、谁拿着；卡住时调 stuck
    held_at: std.atomic.Value(i64) = .init(0),
    held_site: std.atomic.Value(u8) = .init(0),
    stuck: ?StuckHook = null,
    /// 拿锁超过这么久就算卡死（锁里的操作都是毫秒级的）
    stuck_after_ms: i64 = 60_000,
    watchdog_started: std.atomic.Value(bool) = .init(false),
    /// 要写的 hold 内容（在锁里算好、放锁以后再写文件：锁里不做文件读写）
    pending_hold: ?[]u8 = null,

    fn nowMs(ts: *Tasks) i64 {
        return @intCast(@divTrunc(ts.now(), std.time.ns_per_ms));
    }

    /// 拿锁，记下谁、什么时候拿的（第一次顺便起看门狗）
    fn acquire(ts: *Tasks, site: Site) void {
        if (ts.stuck != null and !ts.watchdog_started.swap(true, .acq_rel)) {
            if (std.Thread.spawn(.{}, watchdog, .{ts})) |th| th.detach() else |_| {}
        }
        ts.lock.lockUncancelable(ts.io);
        ts.held_site.store(@intFromEnum(site), .release);
        ts.held_at.store(@max(1, ts.nowMs()), .release);
    }

    /// 放锁；锁里算好的 hold 内容在放锁以后写
    fn release(ts: *Tasks) void {
        const pending = ts.pending_hold;
        ts.pending_hold = null;
        ts.held_at.store(0, .release);
        ts.held_site.store(0, .release);
        ts.lock.unlock(ts.io);
        const text = pending orelse return;
        defer ts.gpa.free(text);
        const h = ts.hold orelse return;
        var arena: std.heap.ArenaAllocator = .init(ts.gpa);
        defer arena.deinit();
        var items: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |l| if (l.len > 0) items.append(arena.allocator(), l) catch return;
        h.f(h.ptr, "tasks", items.items);
    }

    /// 在条件变量上等（等的时候锁是放开的：看门狗不算它拿着）；timeout_ns 为 null 一直等
    fn wait(ts: *Tasks, timeout_ns: ?i96) void {
        const site = ts.held_site.load(.acquire);
        ts.held_at.store(0, .release);
        if (timeout_ns) |ns| {
            ts.changed.waitTimeout(ts.io, &ts.lock, .{ .duration = .{ .raw = .{ .nanoseconds = ns }, .clock = .awake } }) catch {};
        } else ts.changed.waitUncancelable(ts.io, &ts.lock);
        ts.held_site.store(site, .release);
        ts.held_at.store(@max(1, ts.nowMs()), .release);
    }

    /// 每隔一会儿（最多 5 秒）看一次锁：被拿着超过 stuck_after_ms 就报告（工作进程对它的处理是写记录、结束自己）。
    /// 原来这把锁卡住时整个工作进程不再响应，启动器又只在没有在途调用时换版，只能重开会话（2026-12-06 实际碰到）
    fn watchdog(ts: *Tasks) void {
        const interval = @min(5000, @max(10, @divTrunc(ts.stuck_after_ms, 4)));
        while (true) {
            ts.io.sleep(.fromMilliseconds(interval), .awake) catch return;
            const at = ts.held_at.load(.acquire);
            if (at == 0) continue;
            const held = ts.nowMs() - at;
            if (held < ts.stuck_after_ms) continue;
            const site: Site = @enumFromInt(ts.held_site.load(.acquire));
            // 在跑的任务：不拿锁读（锁就是卡住的那把），只拷名字，尽力而为
            var buf: [4096]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            for (ts.all.items) |t| w.print("#{d} {s}{s}\n", .{ t.id, t.label, if (t.finished != null) "（做完了）" else "" }) catch break;
            if (ts.stuck) |f| f(site, held, w.buffered());
            return;
        }
    }

    pub fn init(gpa: Allocator, io: std.Io) Tasks {
        return .{ .gpa = gpa, .io = io };
    }

    /// 进程结束：只释放做完了的（还在跑的线程拿着它们，进程退出时一起没了）
    pub fn deinit(ts: *Tasks) void {
        for (ts.all.items) |t| if (t.finished != null) ts.free(t);
        ts.all.deinit(ts.gpa);
        if (ts.pending_hold) |p| ts.gpa.free(p);
    }

    fn now(ts: *Tasks) i96 {
        return std.Io.Clock.awake.now(ts.io).nanoseconds;
    }

    fn free(ts: *Tasks, t: *Task) void {
        for (0..t.tail_len) |i| ts.gpa.free(t.recent(i));
        if (t.finished) |f| ts.gpa.free(f.text);
        ts.gpa.free(t.tool);
        ts.gpa.free(t.label);
        ts.gpa.free(t.detail);
        ts.gpa.free(t.request);
        ts.gpa.destroy(t);
    }

    /// 在跑的、做完没取走的：有就别换版（在锁里调：只算内容，release 放锁后再写文件）
    fn refreshHold(ts: *Tasks) void {
        if (ts.hold == null) return;
        var out: std.ArrayList(u8) = .empty;
        for (ts.all.items) |t| if (t.listed and (t.finished == null or !t.taken)) {
            out.print(ts.gpa, "#{d} {s}{s}\n", .{ t.id, t.label, if (t.finished != null) "（结果没取走）" else "" }) catch {};
        };
        if (ts.pending_hold) |old| ts.gpa.free(old);
        ts.pending_hold = out.toOwnedSlice(ts.gpa) catch null;
    }

    fn workerMain(ts: *Tasks, t: *Task) void {
        current = t;
        const out = t.work.f(t.work.ptr);
        ts.acquire(.finish);
        defer ts.release();
        t.finished = .{ .at = ts.now(), .ok = out.ok, .text = out.text };
        if (t.listed) ts.refreshHold();
        ts.changed.broadcast(ts.io);
    }

    /// 跑一次调用：按 budget 在前台等，做完就是结果；转了后台就返回说明，结果做完记进任务。
    /// label 是截短的名字，detail 是完整的参数。返回的文字用 a 分配
    pub fn run(ts: *Tasks, a: Allocator, tool_name: []const u8, label: []const u8, detail: []const u8, request: []const u8, budget: Budget, work: Work) !tool.Result {
        const t = try ts.gpa.create(Task);
        t.* = .{
            .tool = try ts.gpa.dupe(u8, tool_name),
            .label = try ts.gpa.dupe(u8, label),
            .detail = try ts.gpa.dupe(u8, detail),
            .request = try ts.gpa.dupe(u8, request),
            .started = ts.now(),
            .work = work,
            .background = .init(budget == .now),
        };
        ts.acquire(.run);
        defer ts.release();
        try ts.all.append(ts.gpa, t);
        const thread = std.Thread.spawn(.{}, workerMain, .{ ts, t }) catch |e| {
            _ = ts.all.pop();
            ts.free(t);
            return e;
        };
        thread.detach();
        const deadline: ?i96 = switch (budget) {
            .now => ts.now(),
            .after_ms => |ms| ts.now() + @as(i96, ms) * std.time.ns_per_ms,
            .on_request => null,
        };
        while (t.finished == null and !t.detach_requested) {
            if (deadline) |d| {
                const left = d - ts.now();
                if (left <= 0) break;
                ts.wait(left);
            } else ts.wait(null);
        }
        if (t.finished) |f| {
            for (ts.all.items, 0..) |x, i| if (x == t) {
                _ = ts.all.orderedRemove(i);
                break;
            };
            const r: tool.Result = .{ .text = try a.dupe(u8, f.text), .is_error = !f.ok };
            ts.free(t);
            return r;
        }
        // 转后台：登记成任务
        t.id = ts.next;
        ts.next += 1;
        t.listed = true;
        t.background.store(true, .release);
        ts.trim();
        ts.refreshHold();
        const secs = @divTrunc(ts.now() - t.started, std.time.ns_per_s);
        var buf: [1024]u8 = undefined;
        const head = (if (t.detach_requested)
            std.mem.print(&buf, "在界面上点了「转到后台」，跑了 {d} 秒的这次调用转后台了：任务 #{d}（{s}）。", .{ secs, t.id, label })
        else switch (budget) {
            .after_ms => |ms| if (ms >= 1000)
                std.mem.print(&buf, "超过 {d} 秒还没做完，转后台了：任务 #{d}（{s}）。", .{ ms / 1000, t.id, label })
            else
                std.mem.print(&buf, "超过 {d} 毫秒还没做完，转后台了：任务 #{d}（{s}）。", .{ ms, t.id, label }),
            else => std.mem.print(&buf, "已在后台跑：任务 #{d}（{s}）。", .{ t.id, label }),
        }) catch "转后台了。";
        return .{ .text = try a.print("{s}\n做完会自动发消息给你（my-workbench 插件把结果送进会话）。现在先做不依赖这个结果、也不改它覆盖的文件的事" ++
            "（读代码、查资料、别处的修改）；没有可做的就结束这一轮，等通知叫醒。立刻要结果：tasks {{\"id\": {d}, \"wait_ms\": 60000}}。", .{ head, t.id }) };
    }

    /// 只留最近 keep_tasks 个转了后台的（先丢最早做完的）
    fn trim(ts: *Tasks) void {
        var listed: usize = 0;
        for (ts.all.items) |t| listed += @intFromBool(t.listed);
        var i: usize = 0;
        while (listed > keep_tasks and i < ts.all.items.len) {
            const t = ts.all.items[i];
            if (t.listed and t.finished != null) {
                _ = ts.all.orderedRemove(i);
                ts.free(t);
                listed -= 1;
            } else i += 1;
        }
    }

    /// 工作线程里有新的一行输出：记下来（不在 run 的工作线程里就什么也不做）
    pub fn progress(ts: *Tasks, line: []const u8) void {
        const t = current orelse return;
        var cut = @min(line.len, 240 * 3);
        while (cut < line.len and cut > 0 and (line[cut] & 0xC0) == 0x80) cut -= 1;
        const copy = ts.gpa.dupe(u8, line[0..cut]) catch return;
        ts.acquire(.progress);
        defer ts.release();
        if (t.tail_len == tail_lines) {
            ts.gpa.free(t.tail[t.tail_start]);
            t.tail[t.tail_start] = copy;
            t.tail_start = (t.tail_start + 1) % tail_lines;
        } else {
            t.tail[(t.tail_start + t.tail_len) % tail_lines] = copy;
            t.tail_len += 1;
        }
    }

    /// 界面上点了「转到后台」：正在前台等的调用（指定了工具就只算那个工具的；requests 不空时只算这些请求，
    /// 启动器已经把别的转成客户端的原生任务）马上转后台；返回叫了几个
    pub fn detach(ts: *Tasks, tool_name: ?[]const u8, requests: []const []const u8) usize {
        ts.acquire(.detach);
        defer ts.release();
        var n: usize = 0;
        for (ts.all.items) |t| {
            if (t.listed or t.finished != null or t.detach_requested) continue;
            if (tool_name) |name| if (!std.mem.eql(u8, name, t.tool)) continue;
            if (requests.len > 0) if (for (requests) |r| {
                if (std.mem.eql(u8, r, t.request)) break false;
            } else true) continue;
            t.detach_requested = true;
            n += 1;
        }
        if (n > 0) ts.changed.broadcast(ts.io);
        return n;
    }

    /// mat_info 用
    pub fn summary(ts: *Tasks, a: Allocator) ?[]const u8 {
        ts.acquire(.summary);
        defer ts.release();
        var running: usize = 0;
        var waiting: usize = 0;
        for (ts.all.items) |t| if (t.listed) {
            if (t.finished == null) running += 1 else if (!t.taken) waiting += 1;
        };
        if (running + waiting == 0) return null;
        return a.print("后台任务：{d} 个在跑，{d} 个做完了结果没取走", .{ running, waiting }) catch null;
    }

    fn find(ts: *Tasks, id: u32) ?*Task {
        for (ts.all.items) |t| if (t.listed and t.id == id) return t;
        return null;
    }

    fn waitUntil(ts: *Tasks, end: i96) bool {
        const left = end - ts.now();
        if (left <= 0) return false;
        ts.wait(left);
        return true;
    }
};

// ─── tasks 工具 ───

pub const Args = struct {
    id: ?u32 = null,
    wait_ms: ?u64 = null,
    take_finished: bool = false,
    detach: bool = false,
    tool: ?[]const u8 = null,
    requests: []const []const u8 = &.{},
    root: ?[]const u8 = null,
    pub const docs = .{
        .requests = "Set by the mat launcher: with detach, only these JSON-RPC requests (ids as JSON text).",
        .id = "Show this task's full result, waiting up to wait_ms for it to finish.",
        .wait_ms = "How long to wait (ms) for the task (with id) or for any task to finish (with take_finished). Default 0, max 120000.",
        .take_finished = "For the my-workbench plugin: wait up to wait_ms until some background task finished, return the finished ones not yet taken (and the running ones) as JSON, and mark them taken.",
        .detach = "For the my-workbench \"转到后台\" button: move the calls now running in the foreground (only those of `tool` when given) to the background; each returns a task id at once and its result is delivered later.",
        .tool = "With detach: only calls of this tool (e.g. \"pwsh\").",
        .root = "For the my-workbench plugin: the session's current directory. Relative paths in every tool resolve against it from now on (the session may have moved to another folder or worktree since the server started).",
    };
};

pub const definition = tool.define(.{
    .name = "tasks",
    .title = "后台任务",
    .description = "Background tasks: read-only calls that take longer than 10 s (check, lint, duplicates, search, refactor previews / unused) switch to the " ++
        "background and return a task id at once; the result arrives later as a message in the session (the my-workbench plugin delivers it). " ++
        "Without arguments lists the tasks; id (+ wait_ms) shows one task's full result, waiting for it to finish. take_finished and root are for the plugin.",
    .read_only = true,
}, Args, call);

fn secsBetween(from: i96, to: i96) i96 {
    return @divTrunc(@max(0, to - from), std.time.ns_per_s);
}

fn firstLine(text: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| if (std.mem.trim(u8, l, " \r\t").len > 0) return std.mem.trimEnd(u8, l, "\r");
    return "";
}

fn call(ctx: *tool.Ctx, args: Args) ![]const u8 {
    const ts = ctx.service(Tasks);
    const a = ctx.arena;
    if (args.detach) {
        const what = if (args.tool) |t| try a.print(" {s} ", .{t}) else "";
        const n = ts.detach(args.tool, args.requests);
        return if (n == 0) a.print("没有正在前台跑的{s}调用（可能刚做完，或已经在后台）", .{what}) else a.print("{d} 个正在前台跑的{s}调用转到后台了，做完的结果会送回会话", .{ n, what });
    }
    const wait: i96 = @as(i96, @min(args.wait_ms orelse 0, 120_000)) * std.time.ns_per_ms;
    ts.acquire(.tool);
    defer ts.release();
    const end = ts.now() + wait;

    if (args.id) |id| while (true) {
        const t = ts.find(id) orelse return ctx.fail("没有任务 #{d}（只留最近的 {d} 个）", .{ id, keep_tasks });
        if (t.finished) |f| {
            t.taken = true;
            ts.refreshHold();
            return a.print("任务 #{d}（{s}）{s}，用时 {d} 秒\n{s}", .{ id, t.label, if (f.ok) "做完了" else "出错了", secsBetween(t.started, f.at), f.text });
        }
        if (!ts.waitUntil(end)) {
            var recent: std.ArrayList(u8) = .empty;
            for (0..t.tail_len) |i| {
                if (i > 0) try recent.append(a, '\n');
                try recent.appendSlice(a, t.recent(i));
            }
            return a.print("任务 #{d}（{s}）还在跑，已经 {d} 秒。最近的输出：\n{s}", .{ id, t.label, secsBetween(t.started, ts.now()), if (t.tail_len == 0) "（还没有输出）" else recent.items });
        }
    };

    if (args.take_finished) {
        while (true) {
            const any = for (ts.all.items) |t| {
                if (t.listed and t.finished != null and !t.taken) break true;
            } else false;
            if (any or !ts.waitUntil(end)) break;
        }
        var aw: std.Io.Writer.Allocating = .init(a);
        var w: std.json.Stringify = .{ .writer = &aw.writer };
        try w.beginObject();
        try w.objectField("finished");
        try w.beginArray();
        for (ts.all.items) |t| if (t.listed and !t.taken) if (t.finished) |f| {
            var cut = @min(f.text.len, 6000 * 3);
            while (cut < f.text.len and cut > 0 and (f.text[cut] & 0xC0) == 0x80) cut -= 1;
            try w.write(.{ .id = t.id, .tool = t.tool, .label = t.label, .detail = t.detail, .ok = f.ok, .secs = secsBetween(t.started, f.at), .summary = firstLine(f.text), .text = f.text[0..cut], .truncated = cut < f.text.len });
            t.taken = true;
        };
        try w.endArray();
        try w.objectField("running");
        try w.beginArray();
        const now = ts.now();
        for (ts.all.items) |t| if (t.listed and t.finished == null) {
            const recent = try a.alloc([]const u8, t.tail_len);
            for (recent, 0..) |*r, i| r.* = t.recent(i);
            try w.write(.{ .id = t.id, .tool = t.tool, .label = t.label, .detail = t.detail, .secs = secsBetween(t.started, now), .tail = if (t.tail_len > 0) recent[t.tail_len - 1] else null, .recent = recent });
        };
        try w.endArray();
        try w.endObject();
        ts.refreshHold();
        return aw.written();
    }

    var listed = false;
    var out: std.ArrayList(u8) = .empty;
    const now = ts.now();
    var i = ts.all.items.len;
    while (i > 0) {
        i -= 1;
        const t = ts.all.items[i];
        if (!t.listed) continue;
        listed = true;
        if (t.finished) |f| {
            try out.print(a, "#{d} {s}（{d} 秒{s}）  {s}  —  {s}\n", .{ t.id, if (f.ok) "做完了" else "出错了", secsBetween(t.started, f.at), if (t.taken) "" else "，结果没取走", t.label, firstLine(f.text) });
        } else {
            try out.print(a, "#{d} 在跑（{d} 秒）  {s}  —  {s}\n", .{ t.id, secsBetween(t.started, now), t.label, if (t.tail_len > 0) t.recent(t.tail_len - 1) else "还没有输出" });
        }
    }
    if (!listed) return "没有后台任务\n";
    try out.appendSlice(a, "看某个的全文：tasks {\"id\": n}\n");
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

/// 测试用的工作：睡 ms 毫秒、中间报几行进度、结果是 text
const Sleepy = struct {
    ts: *Tasks,
    ms: u64,
    text: []const u8,
    ok: bool = true,
    lines: usize = 0,
    fn work(p: *anyopaque) Outcome {
        const s: *Sleepy = @ptrCast(@alignCast(p));
        for (0..s.lines) |i| {
            var buf: [32]u8 = undefined;
            s.ts.progress(std.mem.print(&buf, "第 {d} 行", .{i + 1}) catch "");
        }
        s.ts.io.sleep(.fromMilliseconds(@intCast(s.ms)), .awake) catch {};
        const out: Outcome = .{ .ok = s.ok, .text = s.ts.gpa.dupe(u8, s.text) catch &.{} };
        s.ts.gpa.destroy(s);
        return out;
    }
    fn start(ts: *Tasks, ms: u64, text: []const u8) Work {
        const s = ts.gpa.create(Sleepy) catch unreachable;
        s.* = .{ .ts = ts, .ms = ms, .text = text };
        return .{ .ptr = s, .f = work };
    }
};

fn idOf(note: []const u8) u32 {
    const at = std.mem.find(u8, note, "任务 #").? + "任务 #".len;
    var end = at;
    while (std.ascii.isDigit(note[end])) end += 1;
    return std.fmt.parseInt(u32, note[at..end], 10) catch unreachable;
}

fn tasksCall(services: *tool.Services, a: Allocator, args: Args) []const u8 {
    var ctx: tool.Ctx = .{ .gpa = testing.allocator, .arena = a, .io = testing.io, .ws = .{ .root = "." }, .services = services };
    return call(&ctx, args) catch ctx.message;
}

test "后台任务：快的直接返回、慢的转后台、按 id 等全文、取过的不再取、在跑的看得到最近 8 行" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var services: tool.Services = .init(testing.allocator, testing.io);
    defer services.deinit();
    const ts = services.get(Tasks);
    const quick = try ts.run(a, "t", "快的", "", "", .{ .after_ms = 2000 }, Sleepy.start(ts, 0, "结果"));
    try testing.expectEqualStrings("结果", quick.text);
    const slow = try ts.run(a, "t", "慢的", "", "", .{ .after_ms = 50 }, Sleepy.start(ts, 300, "慢的结果"));
    try testing.expect(std.mem.find(u8, slow.text, "转后台") != null);
    const full = tasksCall(&services, a, .{ .id = idOf(slow.text), .wait_ms = 5000 });
    try testing.expect(std.mem.find(u8, full, "做完了") != null and std.mem.find(u8, full, "慢的结果") != null);
    const taken = tasksCall(&services, a, .{ .wait_ms = 0, .take_finished = true });
    try testing.expect(std.mem.find(u8, taken, "慢的结果") == null);
    // 在跑的：最近 8 行
    const w = try ts.gpa.create(Sleepy);
    w.* = .{ .ts = ts, .ms = 400, .text = "完", .lines = 10 };
    const note = try ts.run(a, "t", "有进度", "", "", .now, .{ .ptr = w, .f = Sleepy.work });
    try testing.io.sleep(.fromMilliseconds(100), .awake);
    const running = tasksCall(&services, a, .{ .id = idOf(note.text), .wait_ms = 0 });
    try testing.expect(std.mem.find(u8, running, "还在跑") != null and std.mem.find(u8, running, "第 10 行") != null and std.mem.find(u8, running, "第 3 行") != null and std.mem.find(u8, running, "第 2 行") == null);
    const list = tasksCall(&services, a, .{});
    try testing.expect(std.mem.find(u8, list, "有进度  —  第 10 行") != null);
    _ = tasksCall(&services, a, .{ .id = idOf(note.text), .wait_ms = 5000 });
}

var stuck_seen: std.atomic.Value(u8) = .init(0);

test "后台任务：任务表的锁被拿着不放时看门狗报出是谁拿着；等待条件变量时不算拿着" {
    var ts: Tasks = .init(testing.allocator, testing.io);
    defer ts.deinit();
    ts.stuck_after_ms = 200;
    ts.stuck = struct {
        fn f(site: Site, held_ms: i64, _: []const u8) void {
            if (held_ms >= 200) stuck_seen.store(@intFromEnum(site), .release);
        }
    }.f;
    // 在条件变量上等 500 毫秒：锁是放开的，不报
    ts.acquire(.tool);
    ts.wait(500 * std.time.ns_per_ms);
    ts.release();
    try testing.expectEqual(@as(u8, 0), stuck_seen.load(.acquire));
    // 拿着锁 600 毫秒：报出是 .tool 拿着
    ts.acquire(.tool);
    testing.io.sleep(.fromMilliseconds(600), .awake) catch {};
    ts.release();
    try testing.expectEqual(@intFromEnum(Site.tool), stuck_seen.load(.acquire));
}

test "后台任务：一直等的调用点了「转到后台」才转；工作里知道自己在不在后台" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var services: tool.Services = .init(testing.allocator, testing.io);
    defer services.deinit();
    const ts = services.get(Tasks);
    const Caller = struct {
        fn run(t: *Tasks, out: *tool.Result) void {
            out.* = t.run(testing.allocator, "detach-test", "点了才转", "", "7", .on_request, Sleepy.start(t, 400, "后来做完了")) catch unreachable;
        }
    };
    var result: tool.Result = undefined;
    const th = try std.Thread.spawn(.{}, Caller.run, .{ ts, &result });
    try testing.io.sleep(.fromMilliseconds(100), .awake);
    try testing.expectEqual(@as(usize, 0), ts.detach("nothing", &.{}));
    // 启动器点了名的只转那几个请求
    try testing.expectEqual(@as(usize, 0), ts.detach("detach-test", &.{"8"}));
    try testing.expectEqual(@as(usize, 1), ts.detach("detach-test", &.{"7"}));
    th.join();
    defer testing.allocator.free(result.text);
    try testing.expect(std.mem.find(u8, result.text, "点了「转到后台」") != null);
    const full = tasksCall(&services, a, .{ .id = idOf(result.text), .wait_ms = 5000 });
    try testing.expect(std.mem.find(u8, full, "后来做完了") != null);
    try testing.expect(!inBackground());
}
