//! 热升级：常驻启动器 + 可替换的工作进程（做法同 Rust 版 mat 的 launch.rs）。
//!
//! Claude Code 连的是启动器（`mat launch`，装在固定路径，基本不改）。启动器起工作进程（`versions/<构建号>/mat.exe serve`），
//! 自己替它做老协议的握手；对 Claude Code 说新协议（2026-07-28，见 protocol.zig：慢的工具调用转成任务），
//! 老协议的客户端也照样能连。消息在 stdio 上一行一条 JSON-RPC。
//!
//! 发布新版：`mat install` 把当前可执行文件复制成新的 `versions/<构建号>/mat.exe`，改写 `current.txt`。启动器每秒看一次
//! `current.txt`，变了就在**没有在途调用、没有做着的任务、工作进程没有 hold** 的时候换：起新工作进程并握手，
//! 结束旧进程，工具列表变了再通知 Claude Code。启动器自己改了要重开会话才生效（`mat install --launcher`）。
//!
//! 自己定的：安装目录默认 `%LOCALAPPDATA%\zig-world\mat`（`MAT_HOME` 覆盖），和 Rust 版的 `my-agent-tools` 分开：
//! 写那边的 current.txt 会让正在用的 Rust 启动器中途换到这边的工作进程。正式替换时（agent.md 阶段 7）再切过去。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const protocol = @import("protocol.zig");
const worker_mod = @import("worker.zig");
const path = std.Io.Dir.path;

/// 安装目录
pub fn home(a: Allocator, env: *const std.process.Environ.Map) ![]const u8 {
    if (env.get("MAT_HOME")) |h| return a.dupe(u8, h);
    const base = env.get("LOCALAPPDATA") orelse env.get("TEMP") orelse ".";
    return path.join(a, &.{ base, "zig-world", "mat" });
}

fn readSmall(a: Allocator, io: std.Io, p: []const u8) ?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, p, a, .limited(4096)) catch null;
}

fn exists(io: std.Io, p: []const u8) bool {
    std.Io.Dir.cwd().access(io, p, .{}) catch return false;
    return true;
}

/// 当前版本的工作进程可执行文件
fn currentWorker(a: Allocator, io: std.Io, home_dir: []const u8) !struct { []const u8, []const u8 } {
    const text = readSmall(a, io, try path.join(a, &.{ home_dir, "current.txt" })) orelse return error.NotInstalled;
    const id = std.mem.trim(u8, text, " \r\n");
    const exe = try path.join(a, &.{ home_dir, "versions", id, "mat.exe" });
    if (!exists(io, exe)) return error.MissingVersion;
    return .{ id, exe };
}

/// 发布：复制当前可执行文件成新版本，改写 current.txt；启动器不在或要求更新时一起复制。返回说明
pub fn install(a: Allocator, io: std.Io, env: *const std.process.Environ.Map, args: []const []const u8) ![]const u8 {
    const home_dir = try home(a, env);
    const me = try std.process.executablePathAlloc(io, a);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, me, a, .limited(512 << 20));
    // 构建号：版本号 + 内容的 FNV 哈希（同一份构建重复发布得到同一个号）
    var h: u64 = 0xcbf2_9ce4_8422_2325;
    for (bytes) |b| {
        h ^= b;
        h *%= 0x0100_0000_01b3;
    }
    var id: []const u8 = try a.print("{s}-{x:0>16}", .{ worker_mod.version, h });
    for (args, 0..) |arg, i| if (std.mem.eql(u8, arg, "--id") and i + 1 < args.len) {
        id = args[i + 1];
    };
    const dir = try path.join(a, &.{ home_dir, "versions", id });
    try std.Io.Dir.cwd().createDirPath(io, dir);
    const target = try path.join(a, &.{ dir, "mat.exe" });
    if (!exists(io, target)) try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = target, .data = bytes });
    // 原子改写 current.txt
    const tmp = try path.join(a, &.{ home_dir, "current.txt.tmp" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = id });
    try std.Io.Dir.rename(std.Io.Dir.cwd(), tmp, std.Io.Dir.cwd(), try path.join(a, &.{ home_dir, "current.txt" }), io);
    var notes: std.ArrayList(u8) = .empty;
    try notes.print(a, "当前版本：{s}\n", .{id});
    const bin = try path.join(a, &.{ home_dir, "bin" });
    const launcher = try path.join(a, &.{ bin, "mat.exe" });
    const update = for (args) |arg| {
        if (std.mem.eql(u8, arg, "--launcher")) break true;
    } else false;
    if (!exists(io, launcher) or update) {
        try std.Io.Dir.cwd().createDirPath(io, bin);
        // 上次挪开的旧启动器：没人用了就删掉
        if (std.Io.Dir.cwd().openDir(io, bin, .{ .iterate = true })) |d_const| {
            var d = d_const;
            defer d.close(io);
            var it = d.iterate();
            while (it.next(io) catch null) |e| if (std.mem.startsWith(u8, e.name, "mat.exe.old-")) d.deleteFile(io, e.name) catch {};
        } else |_| {}
        var result = std.Io.Dir.cwd().writeFile(io, .{ .sub_path = launcher, .data = bytes });
        if (result) |_| {} else |_| if (exists(io, launcher)) {
            // 正在运行的 exe 写不了但能改名：挪开旧的再写新的，下次开会话就用上新启动器
            const stamp = @divTrunc(std.Io.Clock.real.now(io).nanoseconds, std.time.ns_per_s);
            const old = try path.join(a, &.{ bin, try a.print("mat.exe.old-{d}", .{stamp}) });
            if (std.Io.Dir.rename(std.Io.Dir.cwd(), launcher, std.Io.Dir.cwd(), old, io)) |_| {
                result = std.Io.Dir.cwd().writeFile(io, .{ .sub_path = launcher, .data = bytes });
            } else |_| {}
        }
        if (result) |_| try notes.print(a, "启动器：{s}（正在用的会话重开后换上）\n", .{launcher}) else |e| try notes.print(a, "启动器没更新：{t}\n", .{e});
    } else try notes.print(a, "启动器不变：{s}\n", .{launcher});
    try notes.print(a, "清理旧版本：删了 {d} 个\n", .{prune(a, io, home_dir, id)});
    pruneHolds(a, io, home_dir);
    // 正在用的会话手上有调试、终端或没取走结果的后台任务时先不换版：说出来
    if (std.Io.Dir.cwd().openDir(io, try path.join(a, &.{ home_dir, "run" }), .{ .iterate = true })) |d_const| {
        var d = d_const;
        defer d.close(io);
        var it = d.iterate();
        while (it.next(io) catch null) |e| if (std.mem.startsWith(u8, e.name, "hold-")) {
            const text = d.readFileAlloc(io, e.name, a, .limited(64 << 10)) catch continue;
            try notes.print(a, "有会话暂不换版，等这些结束（后台任务用 tasks {{id}} 取走结果）：{s}\n", .{std.mem.trim(u8, text, "\r\n")});
        };
    } else |_| {}
    return notes.items;
}

/// 只留最近 3 个版本；正在运行的删不掉，跳过
fn prune(a: Allocator, io: std.Io, home_dir: []const u8, keep: []const u8) usize {
    const vdir = path.join(a, &.{ home_dir, "versions" }) catch return 0;
    var d = std.Io.Dir.cwd().openDir(io, vdir, .{ .iterate = true }) catch return 0;
    defer d.close(io);
    const Entry = struct { mtime: i96, name: []const u8 };
    var list: std.ArrayList(Entry) = .empty;
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (std.mem.eql(u8, e.name, keep)) continue;
        const st = d.statFile(io, e.name, .{}) catch continue;
        list.append(a, .{ .mtime = st.mtime.nanoseconds, .name = a.dupe(u8, e.name) catch continue }) catch continue;
    }
    std.mem.sort(Entry, list.items, {}, struct {
        fn f(_: void, x: Entry, y: Entry) bool {
            return x.mtime > y.mtime;
        }
    }.f);
    var removed: usize = 0;
    if (list.items.len > 2) for (list.items[2..]) |e| {
        d.deleteTree(io, e.name) catch continue;
        removed += 1;
    };
    return removed;
}

/// 删掉启动器已经不在了的 hold 文件（hold-<启动器进程号>-<代>）：会话被强行关掉时留下的，
/// 不删的话 install 会一直说「有会话暂不换版」（实际碰到）
fn pruneHolds(a: Allocator, io: std.Io, home_dir: []const u8) void {
    const run_dir = path.join(a, &.{ home_dir, "run" }) catch return;
    var d = std.Io.Dir.cwd().openDir(io, run_dir, .{ .iterate = true }) catch return;
    defer d.close(io);
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (!std.mem.startsWith(u8, e.name, "hold-")) continue;
        const rest = e.name["hold-".len..];
        const pid = std.fmt.parseInt(u32, rest[0 .. std.mem.findScalar(u8, rest, '-') orelse rest.len], 10) catch continue;
        if (!processAlive(pid)) d.deleteFile(io, e.name) catch {};
    }
}

extern "kernel32" fn OpenProcess(access: u32, inherit: windows.BOOL, pid: u32) callconv(.winapi) ?windows.HANDLE;
extern "kernel32" fn GetExitCodeProcess(process: windows.HANDLE, code: *u32) callconv(.winapi) windows.BOOL;

/// 进程还在不在（打不开就算不在；还在的退出码是 STILL_ACTIVE）
fn processAlive(pid: u32) bool {
    const query_limited = 0x1000;
    const h = OpenProcess(query_limited, .FALSE, pid) orelse return false;
    defer windows.CloseHandle(h);
    var code: u32 = 0;
    if (GetExitCodeProcess(h, &code) == .FALSE) return false;
    return code == 259; // STILL_ACTIVE
}

// ─── hold：工作进程手上有不能断的东西时别换版 ───

/// 工作进程这边：报告“手上有不能断的东西”（调试会话、终端会话、后台任务……），owner 是哪一类，items 是一行一个的说明，
/// 空的就是这一类没有了。合起来写进启动器给的 `MAT_HOLD_FILE`，全都没有时删掉文件，启动器才换版
pub const Holds = struct {
    gpa: Allocator,
    io: std.Io,
    file: ?[]u8 = null,
    lock: std.Io.Mutex = .init,
    map: std.StringArrayHashMapUnmanaged([]u8) = .empty,

    pub fn init(gpa: Allocator, io: std.Io) Holds {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(h: *Holds) void {
        for (h.map.keys(), h.map.values()) |k, v| {
            h.gpa.free(k);
            h.gpa.free(v);
        }
        h.map.deinit(h.gpa);
        if (h.file) |f| h.gpa.free(f);
    }

    pub fn set(p: *anyopaque, owner: []const u8, items: []const []const u8) void {
        const h: *Holds = @ptrCast(@alignCast(p));
        const file = h.file orelse return;
        h.lock.lockUncancelable(h.io);
        defer h.lock.unlock(h.io);
        if (h.map.fetchOrderedRemove(owner)) |kv| {
            h.gpa.free(kv.key);
            h.gpa.free(kv.value);
        }
        if (items.len > 0) {
            const text = std.mem.join(h.gpa, "\n", items) catch return;
            h.map.put(h.gpa, h.gpa.dupe(u8, owner) catch return, text) catch return;
        }
        if (h.map.count() == 0) {
            std.Io.Dir.cwd().deleteFile(h.io, file) catch {};
            return;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(h.gpa);
        for (h.map.keys(), h.map.values()) |k, v| {
            var lines = std.mem.splitScalar(u8, v, '\n');
            while (lines.next()) |l| out.print(h.gpa, "{s}: {s}\n", .{ k, l }) catch return;
        }
        if (path.dirname(file)) |dir| std.Io.Dir.cwd().createDirPath(h.io, dir) catch {};
        std.Io.Dir.cwd().writeFile(h.io, .{ .sub_path = file, .data = out.items }) catch {};
    }
};

// ─── 关闭即结束的作业对象 ───

const windows = std.os.windows;
const JobLimits = extern struct {
    per_process_user_time: i64 = 0,
    per_job_user_time: i64 = 0,
    limit_flags: u32 = 0,
    min_working_set: usize = 0,
    max_working_set: usize = 0,
    active_process_limit: u32 = 0,
    affinity: usize = 0,
    priority_class: u32 = 0,
    scheduling_class: u32 = 0,
    io: [6]u64 = @splat(0),
    process_memory_limit: usize = 0,
    job_memory_limit: usize = 0,
    peak_process_memory: usize = 0,
    peak_job_memory: usize = 0,
};
const job_object_extended_limit_information = 9;
const job_object_limit_kill_on_job_close = 0x2000;
extern "kernel32" fn CreateJobObjectW(attributes: ?*anyopaque, name: ?[*:0]const u16) callconv(.winapi) ?windows.HANDLE;
extern "kernel32" fn SetInformationJobObject(job: windows.HANDLE, class: c_int, info: *anyopaque, len: u32) callconv(.winapi) windows.BOOL;
extern "kernel32" fn AssignProcessToJobObject(job: windows.HANDLE, process: windows.HANDLE) callconv(.winapi) windows.BOOL;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// 启动器的“关闭即结束”作业对象：启动器不管怎么退出（Claude Code 关会话、强行结束、崩溃），
/// 工作进程和它的全部后代（PowerShell 会话、编译器、语言服务器、调试器——子进程默认留在父进程的作业里）都跟着结束
fn killOnCloseJob() ?windows.HANDLE {
    const job = CreateJobObjectW(null, null) orelse return null;
    var limits: JobLimits = .{ .limit_flags = job_object_limit_kill_on_job_close };
    if (SetInformationJobObject(job, job_object_extended_limit_information, &limits, @sizeOf(JobLimits)) == .FALSE) return null;
    return job;
}

// ─── 启动器 ───

const Event = union(enum) {
    client: []u8,
    client_closed,
    worker: struct { generation: u64, line: []u8 },
    worker_closed: u64,
    tick,
};

const Queue = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    items: std.ArrayList(Event) = .empty,

    fn post(q: *Queue, e: Event) void {
        q.lock.lockUncancelable(q.io);
        defer q.lock.unlock(q.io);
        q.items.append(q.gpa, e) catch return;
        q.cond.signal(q.io);
    }

    fn take(q: *Queue) Event {
        q.lock.lockUncancelable(q.io);
        defer q.lock.unlock(q.io);
        while (q.items.items.len == 0) q.cond.waitUncancelable(q.io, &q.lock);
        return q.items.orderedRemove(0);
    }
};

const Worker = struct {
    generation: u64,
    id: []u8,
    child: std.process.Child,
    hold_file: []u8,
};

/// 客户端发给工作进程、还没回复的请求（JSON 文字都用 gpa 分配）
const Pending = struct {
    id: []u8,
    method: []u8,
    /// 新协议的请求：回复要补 resultType
    modern: bool,
    /// 作为哪个任务：回复收进任务表，不转给客户端
    task: ?[]const u8,
    /// 请求的进度令牌：作为任务时它的进度通知不再往外发
    progress: ?[]u8,
    /// 工具名（tools/call 的）和客户端在这次请求上声明了 tasks 扩展没有：声明了的在途中也能转成原生任务（见 detachToTasks）
    tool: []u8,
    accepts_tasks: bool,
};

const Launcher = struct {
    gpa: Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    home: []const u8,
    queue: *Queue,
    out: *std.Io.Writer,
    job: ?windows.HANDLE,
    pid: u32,
    modern: ?bool = null,
    generation: u64 = 0,
    worker: ?Worker = null,
    /// 工作进程的 initialize 结果（JSON 文字）
    server: ?[]u8 = null,
    handshake: ?struct { generation: u64, sid: []u8 } = null,
    queued: std.ArrayList([]u8) = .empty,
    switched: bool = false,
    tools_text: ?[]u8 = null,
    tools_probe: ?struct { generation: u64, pid: []u8, notify: bool } = null,
    inflight: std.StringArrayHashMapUnmanaged(Pending) = .empty,
    tasks: protocol.Tasks,
    /// 新协议的订阅（subscriptions/listen 的请求号，JSON 文字）
    listen: ?[]u8 = null,
    pending_switch: ?[]u8 = null,
    last_check: i96 = 0,
    hold_logged: bool = false,

    fn deinit(l: *Launcher) void {
        l.stopWorker();
        for (l.inflight.keys(), l.inflight.values()) |k, p| l.freePending(k, p);
        l.inflight.deinit(l.gpa);
        for (l.queued.items) |q| l.gpa.free(q);
        l.queued.deinit(l.gpa);
        if (l.handshake) |hs| l.gpa.free(hs.sid);
        if (l.tools_probe) |p| l.gpa.free(p.pid);
        for ([_]?[]u8{ l.server, l.tools_text, l.listen, l.pending_switch }) |x| if (x) |s| l.gpa.free(s);
        l.tasks.deinit();
        l.queue.lock.lockUncancelable(l.io);
        for (l.queue.items.items) |e| switch (e) {
            .client => |line| l.gpa.free(line),
            .worker => |w| l.gpa.free(w.line),
            else => {},
        };
        l.queue.items.deinit(l.gpa);
        l.queue.lock.unlock(l.io);
    }

    fn writeLine(l: *Launcher, text: []const u8) void {
        l.out.writeAll(text) catch return;
        l.out.writeByte('\n') catch return;
        l.out.flush() catch {};
    }

    fn holdFile(l: *Launcher, a: Allocator, generation: u64) ![]u8 {
        return path.join(a, &.{ l.home, "run", try a.print("hold-{d}-{d}", .{ l.pid, generation }) });
    }

    fn stopWorker(l: *Launcher) void {
        var w = l.worker orelse return;
        w.child.kill(l.io);
        std.Io.Dir.cwd().deleteFile(l.io, w.hold_file) catch {};
        l.gpa.free(w.hold_file);
        l.gpa.free(w.id);
        l.worker = null;
    }

    /// 起当前版本的工作进程并开始握手
    fn start(l: *Launcher, generation: u64) !void {
        var arena: std.heap.ArenaAllocator = .init(l.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const id, const exe = try currentWorker(a, l.io, l.home);
        const hold = try l.holdFile(l.gpa, generation);
        errdefer l.gpa.free(hold);
        std.Io.Dir.cwd().deleteFile(l.io, hold) catch {};
        var env = try l.env.clone(a);
        try env.put("MAT_HOLD_FILE", hold);
        if (l.modern == true) try env.put("MAT_CLIENT_TASKS", "1");
        const child = try std.process.spawn(l.io, .{ .argv = &.{ exe, "serve" }, .environ_map = &env, .stdin = .pipe, .stdout = .pipe, .stderr = .inherit, .create_no_window = true });
        if (l.job) |job| if (child.id) |h| {
            _ = AssignProcessToJobObject(job, h);
        };
        const th = try std.Thread.spawn(.{}, workerReader, .{ l.queue, child.stdout.?, generation });
        th.detach();
        l.worker = .{ .generation = generation, .id = try l.gpa.dupe(u8, id), .child = child, .hold_file = hold };
        const sid = try l.gpa.print("mat-init-{d}", .{generation});
        l.handshake = .{ .generation = generation, .sid = sid };
        const req = try std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = sid, .method = "initialize", .params = .{ .protocolVersion = "2025-06-18", .capabilities = .{}, .clientInfo = .{ .name = "mat-launch", .version = worker_mod.version } } }, .{});
        l.sendWorker(req);
    }

    fn sendWorker(l: *Launcher, text: []const u8) void {
        const w = l.worker orelse return;
        var buf: [4096]u8 = undefined;
        var fw = w.child.stdin.?.writer(l.io, &buf);
        fw.interface.writeAll(text) catch return std.log.err("写不进工作进程", .{});
        fw.interface.writeByte('\n') catch return;
        fw.interface.flush() catch {};
    }

    fn clientLine(l: *Launcher, line: []u8) !void {
        defer l.gpa.free(line);
        var arena: std.heap.ArenaAllocator = .init(l.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len == 0) return;
        var msg = std.json.parseFromSliceLeaky(Value, a, trimmed, .{}) catch return;
        if (msg != .object) return;
        // 客户端说哪一版：第一条消息定（Claude Code 先发 server/discover 探测）；定了才起工作进程
        if (l.modern == null) {
            l.modern = protocol.isModern(msg);
            l.generation += 1;
            try l.start(l.generation);
        }
        if (l.handshake != null) {
            try l.queued.append(l.gpa, try l.gpa.dupe(u8, trimmed));
            return;
        }
        const is_modern = l.modern == true;
        const id = msg.object.get("id");
        const method = worker_mod.str(msg, "method") orelse "";
        const params = msg.object.get("params") orelse Value.null;
        const server = std.json.parseFromSliceLeaky(Value, a, l.server orelse "{}", .{}) catch Value.null;
        const eql = std.mem.eql;
        if (eql(u8, method, "server/discover")) {
            l.writeLine(try protocol.discoverResult(a, id orelse .null, server));
        } else if (eql(u8, method, "initialize")) {
            l.writeLine(try protocol.legacyInitializeResult(a, id orelse .null, server, worker_mod.str(params, "protocolVersion")));
        } else if (eql(u8, method, "notifications/initialized")) {} else if (eql(u8, method, "subscriptions/listen") and is_modern) {
            if (l.listen) |old| l.gpa.free(old);
            l.listen = try std.json.Stringify.valueAlloc(l.gpa, id orelse .null, .{});
            l.writeLine(try protocol.listenAcknowledged(a, id orelse .null));
        } else if (eql(u8, method, "notifications/cancelled") and l.listen != null and params == .object and params.object.get("requestId") != null and
            eql(u8, try std.json.Stringify.valueAlloc(a, params.object.get("requestId").?, .{}), l.listen.?))
        {
            l.gpa.free(l.listen.?);
            l.listen = null;
        } else if (eql(u8, method, "tasks/get")) {
            l.writeLine(try l.tasks.get(a, id orelse .null, worker_mod.str(params, "taskId") orelse ""));
        } else if (eql(u8, method, "tasks/cancel")) {
            const task_id = worker_mod.str(params, "taskId") orelse "";
            const reply, const notify = try l.tasks.cancel(a, id orelse .null, task_id);
            if (notify) |n| l.sendWorker(n);
            var i: usize = 0;
            while (i < l.inflight.count()) {
                const p = l.inflight.values()[i];
                if (p.task != null and eql(u8, p.task.?, task_id)) {
                    l.freePending(l.inflight.keys()[i], p);
                    l.inflight.orderedRemoveAt(i);
                } else i += 1;
            }
            l.writeLine(reply);
        } else if (eql(u8, method, "tasks/update")) {
            l.writeLine(try std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = id orelse .null, .result = .{ .resultType = "complete" } }, .{}));
        } else {
            if (is_modern) if (protocol.versionError(a, msg)) |e| return l.writeLine(e);
            // 耗时的工具调用：客户端声明了 tasks 扩展就马上回一个 MCP 任务，调用照常转给工作进程；
            // 没声明（桌面版默认不声明）就让工作进程马上转进 mat 自己的后台，做完由 my-workbench 送回会话
            const tool_name = worker_mod.str(params, "name") orelse "";
            const args = if (params == .object) params.object.get("arguments") orelse Value.null else Value.null;
            const slow = is_modern and eql(u8, method, "tools/call") and protocol.runsAsTask(tool_name, args);
            const accepts_tasks = protocol.acceptsTasks(msg);
            const as_task = slow and accepts_tasks;
            const detach = slow and !as_task;
            if (is_modern and eql(u8, method, "tools/call") and eql(u8, tool_name, "tasks") and args == .object) {
                const d = args.object.get("detach") orelse Value.null;
                if (d == .bool and d.bool and try l.detachToTasks(a, id orelse .null, &msg, worker_mod.str(args, "tool"))) return;
            }
            if (id) |rid| if (method.len > 0) {
                const key = try std.json.Stringify.valueAlloc(l.gpa, rid, .{});
                var task: ?[]const u8 = null;
                if (as_task) {
                    const tid, const reply = try l.tasks.create(a, rid, rid, tool_name);
                    l.writeLine(reply);
                    task = tid;
                }
                const progress: ?[]u8 = if (protocol.progressToken(msg)) |p| try std.json.Stringify.valueAlloc(l.gpa, p, .{}) else null;
                try l.inflight.put(l.gpa, key, .{ .id = try l.gpa.dupe(u8, key), .method = try l.gpa.dupe(u8, method), .modern = is_modern, .task = task, .progress = progress, .tool = try l.gpa.dupe(u8, tool_name), .accepts_tasks = accepts_tasks });
            };
            if (is_modern) protocol.stripMeta(a, &msg);
            if (slow) protocol.markBackground(a, &msg);
            if (detach) protocol.markDetach(a, &msg);
            l.sendWorker(try std.json.Stringify.valueAlloc(a, msg, .{}));
        }
    }

    fn freePending(l: *Launcher, key: []const u8, p: Pending) void {
        l.gpa.free(key);
        l.gpa.free(p.id);
        l.gpa.free(p.method);
        l.gpa.free(p.tool);
        if (p.progress) |x| l.gpa.free(x);
    }

    /// 界面上点了「转到后台」（my-workbench 发 `tasks {detach}`）：客户端在请求上声明了 tasks 扩展的在途调用，
    /// 就地转成它的原生任务：回一个建好任务的回复（调用的回复还没发出去，可以换成任务），调用在工作进程里照常做完，
    /// 回复收进任务（workerLine 的 tasks.finish）。结果走客户端自己的通知和任务面板，不再靠插件把「[后台任务完成]」
    /// 当用户消息塞回会话。没声明的点名交给工作进程转进 mat 自己的后台（写进参数 requests，转成原生任务的它不再碰）。
    /// 都转完了返回 true：这次 detach 调用就地回复，不再转给工作进程
    fn detachToTasks(l: *Launcher, a: Allocator, id: Value, msg: *Value, only_tool: ?[]const u8) !bool {
        var rest: std.ArrayList([]const u8) = .empty;
        var converted: usize = 0;
        for (l.inflight.values()) |*p| {
            if (p.task != null or !std.mem.eql(u8, p.method, "tools/call") or std.mem.eql(u8, p.tool, "tasks")) continue;
            if (only_tool) |name| if (!std.mem.eql(u8, name, p.tool)) continue;
            if (!p.accepts_tasks) {
                try rest.append(a, p.id);
                continue;
            }
            const rid = try std.json.parseFromSliceLeaky(Value, a, p.id, .{});
            const tid, const reply = try l.tasks.create(a, rid, rid, p.tool);
            l.writeLine(reply);
            p.task = tid;
            converted += 1;
        }
        if (rest.items.len > 0) {
            const params = msg.object.getPtr("params") orelse return false;
            if (params.* != .object) return false;
            const args = params.object.getPtr("arguments") orelse return false;
            if (args.* != .object) return false;
            const list = try std.json.parseFromSliceLeaky(Value, a, try std.json.Stringify.valueAlloc(a, rest.items, .{}), .{});
            try args.object.put(a, "requests", list);
            return false;
        }
        const what = if (only_tool) |t| try a.print(" {s} ", .{t}) else "";
        const text = if (converted == 0)
            try a.print("没有正在前台跑的{s}调用（可能刚做完，或已经在后台）", .{what})
        else
            try a.print("{d} 个正在前台跑的{s}调用转成了客户端的后台任务，做完由客户端通知", .{ converted, what });
        var reply = try std.json.parseFromSliceLeaky(Value, a, try std.json.Stringify.valueAlloc(a, .{ .jsonrpc = "2.0", .id = id, .result = .{ .content = .{.{ .type = "text", .text = text }}, .isError = false } }, .{}), .{});
        protocol.modernReply(a, &reply, "tools/call");
        l.writeLine(try std.json.Stringify.valueAlloc(a, reply, .{}));
        return true;
    }

    fn workerLine(l: *Launcher, generation: u64, line: []u8) !void {
        defer l.gpa.free(line);
        var arena: std.heap.ArenaAllocator = .init(l.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var msg = std.json.parseFromSliceLeaky(Value, a, line, .{}) catch return;
        if (msg != .object) return;
        const id = msg.object.get("id");
        const id_text: ?[]u8 = if (id) |v| try std.json.Stringify.valueAlloc(a, v, .{}) else null;
        if (l.handshake) |hs| if (hs.generation == generation) {
            // 启动器替工作进程做的握手：结果记下来回答 discover / initialize，补发 initialized，放行排队的消息
            if (id != null and id.? == .string and std.mem.eql(u8, id.?.string, hs.sid)) {
                if (l.server) |s| l.gpa.free(s);
                l.server = try std.json.Stringify.valueAlloc(l.gpa, msg.object.get("result") orelse Value.null, .{});
                l.gpa.free(hs.sid);
                l.handshake = null;
                l.sendWorker("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}");
                // 要一次工具列表：第一代记下来，换版后的和上一代比
                const changed = l.switched;
                l.switched = false;
                const pid = try l.gpa.print("mat-tools-{d}", .{generation});
                l.sendWorker(try a.print("{{\"jsonrpc\":\"2.0\",\"id\":\"{s}\",\"method\":\"tools/list\"}}", .{pid}));
                l.tools_probe = .{ .generation = generation, .pid = pid, .notify = changed };
                if (changed) std.log.info("换成版本 {s}", .{if (l.worker) |w| w.id else ""});
                const queued = try l.queued.toOwnedSlice(l.gpa);
                defer l.gpa.free(queued);
                for (queued) |q| l.queue.post(.{ .client = q });
            }
            return;
        };
        if (l.worker == null or l.worker.?.generation != generation) return; // 旧工作进程的残留输出
        // 启动器自己要的工具列表：和上一代逐字比较，换版后变了才通知客户端（工具定义在提示词前缀最前面，
        // 无谓的 list_changed 会让整段会话的提示词缓存失效）
        if (l.tools_probe) |probe| if (probe.generation == generation and id != null and id.? == .string and std.mem.eql(u8, id.?.string, probe.pid)) {
            const result = msg.object.get("result") orelse Value.null;
            const tools_v = if (result == .object) result.object.get("tools") orelse Value.null else Value.null;
            const text = try std.json.Stringify.valueAlloc(l.gpa, tools_v, .{});
            if (probe.notify and (l.tools_text == null or !std.mem.eql(u8, l.tools_text.?, text))) {
                if (l.modern == true) {
                    if (l.listen) |sub| l.writeLine(try protocol.toolsChanged(a, try std.json.parseFromSliceLeaky(Value, a, sub, .{})));
                } else l.writeLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}");
                std.log.info("工具列表变了，已通知客户端", .{});
            }
            if (l.tools_text) |old| l.gpa.free(old);
            l.tools_text = text;
            l.gpa.free(probe.pid);
            l.tools_probe = null;
            return;
        };
        const is_modern = l.modern == true;
        const method = worker_mod.str(msg, "method");
        if (method == null) {
            // 回复：作为任务的收进任务表，其余照客户端的协议转回去
            const key = id_text orelse return l.writeLine(line);
            const kv = l.inflight.fetchOrderedRemove(key) orelse return l.writeLine(line);
            defer l.freePending(kv.key, kv.value);
            if (kv.value.task) |task| return l.tasks.finish(task, msg);
            if (kv.value.modern) {
                protocol.modernReply(a, &msg, kv.value.method);
                return l.writeLine(try std.json.Stringify.valueAlloc(a, msg, .{}));
            }
            return l.writeLine(line);
        }
        const m = method.?;
        if (is_modern) {
            if (std.mem.eql(u8, m, "notifications/tools/list_changed")) {
                if (l.listen) |sub| l.writeLine(try protocol.toolsChanged(a, try std.json.parseFromSliceLeaky(Value, a, sub, .{})));
                return;
            }
            // 新协议：没要日志就不发日志；作为任务的调用不再发进度；服务器不能向客户端发请求
            if (std.mem.eql(u8, m, "notifications/message")) return;
            if (std.mem.eql(u8, m, "notifications/progress")) {
                const params = msg.object.get("params") orelse Value.null;
                const token = if (params == .object) params.object.get("progressToken") else null;
                if (token) |t| {
                    const tt = try std.json.Stringify.valueAlloc(a, t, .{});
                    for (l.inflight.values()) |p| if (p.task != null and p.progress != null and std.mem.eql(u8, p.progress.?, tt)) return;
                }
            }
            if (id != null) return;
        }
        l.writeLine(line);
    }

    fn workerClosed(l: *Launcher, generation: u64) !void {
        if (l.worker == null or l.worker.?.generation != generation) return;
        // 工作进程意外退出：在途的调用回报错误、任务算失败，重启当前版本
        std.log.warn("工作进程退出了，重启", .{});
        const message = "工具进程意外退出，已重启，请重试";
        l.tasks.failAll(message);
        var arena: std.heap.ArenaAllocator = .init(l.gpa);
        defer arena.deinit();
        for (l.inflight.keys(), l.inflight.values()) |k, p| {
            if (p.task == null) l.writeLine(arena.allocator().print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32603,\"message\":\"{s}\"}}}}", .{ p.id, message }) catch continue);
            l.freePending(k, p);
        }
        l.inflight.clearRetainingCapacity();
        l.stopWorker();
        l.generation += 1;
        try l.start(l.generation);
    }

    /// 看要不要换版（每秒一次）；没有在途调用、没有做着的任务、握手做完、工作进程没有 hold 才换
    fn maybeSwitch(l: *Launcher) void {
        const now = std.Io.Clock.awake.now(l.io).nanoseconds;
        if (now - l.last_check >= 900 * std.time.ns_per_ms) {
            l.last_check = now;
            var arena: std.heap.ArenaAllocator = .init(l.gpa);
            defer arena.deinit();
            if (l.worker) |w| if (currentWorker(arena.allocator(), l.io, l.home)) |cw| {
                if (!std.mem.eql(u8, cw[0], w.id)) {
                    if (l.pending_switch) |p| l.gpa.free(p);
                    l.pending_switch = l.gpa.dupe(u8, cw[0]) catch null;
                }
            } else |_| {};
        }
        if (l.pending_switch == null or l.worker == null) return;
        const held = exists(l.io, l.worker.?.hold_file);
        if (held and !l.hold_logged) {
            std.log.info("工作进程手上有调试、终端或后台任务，等结束了再换版", .{});
            l.hold_logged = true;
        }
        if (held or l.inflight.count() > 0 or l.tasks.working() > 0 or l.handshake != null) return;
        l.hold_logged = false;
        l.gpa.free(l.pending_switch.?);
        l.pending_switch = null;
        const old = l.worker;
        l.worker = null;
        l.start(l.generation + 1) catch |e| {
            std.log.err("换版失败，继续用旧版：{t}", .{e});
            l.worker = old;
            return;
        };
        l.generation += 1;
        // 旧的结束
        const new = l.worker;
        l.worker = old;
        l.stopWorker();
        l.worker = new;
        l.switched = true;
    }
};

fn readLines(queue: *Queue, file: std.Io.File, comptime make: fn ([]u8, u64) Event, closed: Event, generation: u64) void {
    const io = queue.io;
    const buf = queue.gpa.alloc(u8, 32 << 20) catch return queue.post(closed);
    defer queue.gpa.free(buf);
    var r = file.readerStreaming(io, buf);
    while (true) {
        const line = (r.interface.takeDelimiter('\n') catch break) orelse break;
        const copy = queue.gpa.dupe(u8, std.mem.trimEnd(u8, line, "\r")) catch break;
        queue.post(make(copy, generation));
    }
    queue.post(closed);
}

fn workerReader(queue: *Queue, file: std.Io.File, generation: u64) void {
    readLines(queue, file, struct {
        fn f(line: []u8, g: u64) Event {
            return .{ .worker = .{ .generation = g, .line = line } };
        }
    }.f, .{ .worker_closed = generation }, generation);
}

fn clientReader(queue: *Queue) void {
    readLines(queue, std.Io.File.stdin(), struct {
        fn f(line: []u8, _: u64) Event {
            return .{ .client = line };
        }
    }.f, .client_closed, 0);
}

fn ticker(queue: *Queue) void {
    while (true) {
        queue.io.sleep(.fromMilliseconds(1000), .awake) catch return;
        queue.post(.tick);
    }
}

/// 启动器主循环：客户端说新协议或老协议都行，工作进程由启动器自己握手
pub fn launch(gpa: Allocator, io: std.Io, env: *const std.process.Environ.Map) !void {
    var queue: Queue = .{ .gpa = gpa, .io = io };
    var out_buf: [64 * 1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(io, &out_buf);
    const home_dir = try home(gpa, env);
    defer gpa.free(home_dir);
    var l: Launcher = .{ .gpa = gpa, .io = io, .env = env, .home = home_dir, .queue = &queue, .out = &out.interface, .job = killOnCloseJob(), .pid = GetCurrentProcessId(), .tasks = .init(gpa, io) };
    {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        pruneHolds(arena.allocator(), io, home_dir);
    }
    (try std.Thread.spawn(.{}, clientReader, .{&queue})).detach();
    (try std.Thread.spawn(.{}, ticker, .{&queue})).detach();
    while (true) {
        switch (queue.take()) {
            .client => |line| try l.clientLine(line),
            .client_closed => break,
            .worker => |w| try l.workerLine(w.generation, w.line),
            .worker_closed => |g| try l.workerClosed(g),
            .tick => l.tasks.purge(),
        }
        l.maybeSwitch();
    }
    l.deinit();
}

test "启动器：安装目录和 Rust 版分开、hold 文件按一类一组写、全没了就删" {
    const gpa = std.testing.allocator;
    var env: std.process.Environ.Map = .init(gpa);
    defer env.deinit();
    try env.put("LOCALAPPDATA", "C:\\Users\\x\\AppData\\Local");
    const h = try home(gpa, &env);
    defer gpa.free(h);
    try std.testing.expectEqualStrings("C:\\Users\\x\\AppData\\Local\\zig-world\\mat", h);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", gpa);
    defer gpa.free(dir);
    var holds: Holds = .init(gpa, std.testing.io);
    defer holds.deinit();
    holds.file = try path.join(gpa, &.{ dir, "run", "hold-1-1" });
    Holds.set(&holds, "tasks", &.{ "#1 check", "#2 lint" });
    Holds.set(&holds, "debug", &.{"d1 main.exe"});
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, holds.file.?, gpa, .limited(4096));
    defer gpa.free(text);
    try std.testing.expectEqualStrings("tasks: #1 check\ntasks: #2 lint\ndebug: d1 main.exe\n", text);
    Holds.set(&holds, "tasks", &.{});
    Holds.set(&holds, "debug", &.{});
    try std.testing.expect(!exists(std.testing.io, holds.file.?));
}
