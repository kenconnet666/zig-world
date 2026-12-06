//! check 的 Zig 常驻增量编译：`zig build <步骤…>` 不再每次从头跑，而是给每条命令留一个常驻的
//! `zig build <步骤…> --watch -fincremental --summary all`（devtools.toolchain.build_watch），第一次冷编，之后改了文件只增量重编、
//! 测试步骤自动重跑，check 取最新一轮的结果（改一行之后通常不到一秒；不加常驻时 IDE 这种大模块每次几十秒）。
//!
//! - 状态目录 `<项目>/.zig-cache/mat-watch/<命令>`：常驻进程自己的缓存、日志、pid（见 build_watch.zig）。mat 热升级、重开会话后接上
//!   还活着的常驻进程（增量状态在它的内存里），读它日志里最近一轮的结果；
//! - 什么时候等：项目里最近改过的源文件（.zig / .zon / .slang）比上一轮结束得晚，就等下一轮。改的文件不是这个步骤的输入时
//!   zig 不会开新一轮：改完 2.5 秒后常驻进程树的 CPU 时间 1.5 秒没涨，就认定它没在编，交上一轮的结果；
//! - 改了构建脚本（build.zig / build.zig.zon 比常驻进程新）：官方 0.17 重起（它的 `--watch` 一重新配置就卡死、再也不重编）；
//!   我们 fork 的编译器（版本带 `+zw`）不重起，常驻构建自己重新配置、接着用参数没变的编译服务器（重起会把它们全扔掉、冷编）；
//! - 最多同时常驻 `max_alive` 个（每个占一个编译器进程的内存，大的几个 GB）：起新的时把最久没用的结束掉。
const std = @import("std");
const Allocator = std.mem.Allocator;
const toolchain = @import("devtools").toolchain;
const BuildWatch = toolchain.build_watch.BuildWatch;
const platform = @import("platform");
const walk = @import("../files/walk.zig");

const max_alive = 4;
/// 改完多久、CPU 闲了多久，认定这次改动不是它的输入（zig 的去抖动是 50 毫秒）
const settle_ns = 2500 * std.time.ns_per_ms;
const idle_ns = 1500 * std.time.ns_per_ms;
/// 第一次冷编最多等多久（大程序要几分钟）；已经有过结果的常驻构建，多久没交出新一轮就当它卡住了
/// （Zig 0.17 的增量编译器会死循环：2026-12-05 碰到编译器子进程空转了一个多小时，改完的源码一直没编）
const cold_wait_ns = 15 * std.time.ns_per_min;
const stuck_ns = 4 * std.time.ns_per_min;

pub const Outcome = struct {
    ok: bool,
    /// 这一轮的输出（含 Build Summary 行）
    text: []const u8,
    seq: u64,
    /// 说明（第一次冷编、接上了已有的常驻进程、改动不是这个步骤的输入……）
    note: []const u8,
    /// 最近一次跑了测试的摘要
    tests: ?[]const u8 = null,
    /// 最近一次 zw-ready 报的产物（build-test-xxx 编出的测试程序）
    artifact: ?[]const u8 = null,
};

const Entry = struct { key: []u8, dir: []u8, w: *BuildWatch };

/// 这个进程里开着的（读日志的线程）；常驻进程本身跨 mat 的重启活着
var mutex: std.Io.Mutex = .init;
var entries: std.ArrayList(Entry) = .empty;

/// 跑（或接上）这条命令的常驻构建，等到反映了最近改动的那一轮。args 是 zig 后面的参数，第一个是 "build"
pub fn run(gpa: Allocator, a: Allocator, io: std.Io, exe: []const u8, root: []const u8, args: []const []const u8) !Outcome {
    // 用户写的 --summary / --watch / -fincremental 去掉，统一加
    var clean: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const x = args[i];
        if (std.mem.eql(u8, x, "--summary")) {
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, x, "--watch") or std.mem.eql(u8, x, "-fincremental")) continue;
        try clean.append(a, x);
    }
    const key = try std.mem.join(a, " ", clean.items);
    const reconfigures = watchReconfigures(toolchain.locate.zigVersion(a, io, exe));
    // 进程表里按（项目根目录、命令）认
    const full_key = try std.mem.concat(a, u8, &.{ root, "\x00", key });
    const t0 = std.Io.Clock.awake.now(io);

    mutex.lockUncancelable(io);
    var found: ?Entry = null;
    for (entries.items, 0..) |e, k| if (std.mem.eql(u8, e.key, full_key)) {
        // 构建脚本比常驻进程新：zig build --watch 不会重新跑构建脚本（步骤图是启动时定的），只能重起
        //（原来接着用旧的，交上一轮的结果、说「改动不是这个步骤的输入」：改了 build.zig 的模块依赖后实际碰到）
        // 读线程退了（常驻进程被外面结束后重起失败）：不会再有新的一轮，丢掉重新起
        //（原来接着用，每次 check 干等 15 分钟才报卡住：实际碰到）
        if (!e.w.usable() or (!reconfigures and scriptNewer(a, io, root, e.dir))) {
            e.w.kill();
            gpa.free(e.key);
            gpa.free(e.dir);
            _ = entries.orderedRemove(k);
        } else found = e;
        break;
    };
    var started_now = false;
    const entry = found orelse blk: {
        const dir = try std.Io.Dir.path.join(gpa, &.{ root, ".zig-cache", "mat-watch", try slug(a, key) });
        errdefer gpa.free(dir);
        evict(gpa, a, io, root, dir);
        // 别的 mat 进程（热升级前、别的会话）起的、还活着的常驻进程：构建脚本比它新时先结束，不接上
        if (!reconfigures and scriptNewer(a, io, root, dir)) if (watchPid(a, io, dir)) |pid| if (platform.processRunning(pid, "zig.exe")) {
            platform.killProcessTree(gpa, io, pid);
        };
        const argv = try std.mem.concat(a, []const u8, &.{ &.{exe}, clean.items, &.{ "--watch", "-fincremental", "--summary", "all" } });
        const w = BuildWatch.start(gpa, io, argv, dir, .{ .replay = true }) catch |e| {
            mutex.unlock(io);
            return e;
        };
        const e: Entry = .{ .key = try gpa.dupe(u8, full_key), .dir = dir, .w = w };
        try entries.append(gpa, e);
        started_now = true;
        break :blk e;
    };
    mutex.unlock(io);
    touch(io, entry.dir);

    const w = entry.w;
    const newest = newestSource(a, io, root);
    // 这次调用之前就有的一轮：是「进程退出了」的那种就不交（读线程已经重起了它，等新的一轮；
    // 原来一直交这一轮「the build exited without a summary」，结束过的常驻构建再也用不上：实际碰到）
    const seen_seq: u64 = if (try w.round(a)) |x| x.seq else 0;
    var last_cpu: ?u64 = w.cpu();
    var last_busy = std.Io.Clock.real.now(io).nanoseconds;
    while (true) {
        const now = std.Io.Clock.real.now(io).nanoseconds;
        const got = try w.round(a);
        const r = if (got) |x| (if (x.exited and x.seq <= seen_seq) null else got) else null;
        // 结束得比最新的改动晚还不够：这一轮可能是改之前开始的（编的是旧源码），zig 编完立刻开新一轮。
        // 看 150 ms 里常驻进程树的 CPU 涨没涨：涨了就是在编新的一轮，等它（原来直接交旧的，删掉的调试代码还在输出里：实际碰到）
        if (r) |x| if (x.at >= newest and !busy(io, w)) return .{ .ok = x.ok, .text = x.text, .seq = x.seq, .note = try note(a, started_now, w.attached, false), .tests = x.tests, .artifact = x.artifact };
        const c = w.cpu();
        if (c == null and !w.alive()) {
            // 常驻进程没了（构建脚本编不过时它会退出）：读线程会重起它；给出它最后的输出
            if (r) |x| return .{ .ok = false, .text = x.text, .seq = x.seq, .note = "常驻构建退出了（正在重起）" };
        }
        if (c != last_cpu) {
            last_cpu = c;
            last_busy = now;
        }
        // 改动不是这个步骤的输入：zig 不会开新一轮
        if (r) |x| if (now - newest > settle_ns and now - last_busy > idle_ns)
            return .{ .ok = x.ok, .text = x.text, .seq = x.seq, .note = try note(a, started_now, w.attached, true), .tests = x.tests, .artifact = x.artifact };
        // 卡住了：结束这个常驻构建（下次重起、从头冷编），调用方改用一次性构建
        const waited = std.Io.Clock.awake.now(io).nanoseconds - t0.nanoseconds;
        const limit: i96 = if (r == null) cold_wait_ns else stuck_ns;
        if (waited > limit) {
            restart(gpa, io, root, args);
            return error.Stuck;
        }
        io.sleep(.fromMilliseconds(100), .awake) catch {};
    }
}

/// 结束这条命令的常驻构建（增量状态坏了：增量编出的测试崩了、一次性构建却没事），下次 check 重起、从头冷编
pub fn restart(gpa: Allocator, io: std.Io, root: []const u8, args: []const []const u8) void {
    var buf: [4096]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    const a = fba.allocator();
    var clean: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--summary")) {
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, args[i], "--watch") or std.mem.eql(u8, args[i], "-fincremental")) continue;
        clean.append(a, args[i]) catch return;
    }
    const key = std.mem.join(a, " ", clean.items) catch return;
    const full_key = std.mem.concat(a, u8, &.{ root, "\x00", key }) catch return;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    for (entries.items, 0..) |e, k| if (std.mem.eql(u8, e.key, full_key)) {
        e.w.kill();
        gpa.free(e.key);
        gpa.free(e.dir);
        _ = entries.orderedRemove(k);
        return;
    };
}

/// 常驻进程树正在编：150 ms 里用了超过 50 ms 的 CPU（编译时至少占满一个核，空闲几乎是 0）
fn busy(io: std.Io, w: *BuildWatch) bool {
    const c0 = w.cpu() orelse return false;
    io.sleep(.fromMilliseconds(150), .awake) catch {};
    const c1 = w.cpu() orelse return false;
    return c1 -| c0 > 50 * std.time.ns_per_ms / 100;
}

fn note(a: Allocator, started_now: bool, attached: bool, unrelated: bool) ![]const u8 {
    return a.print("常驻增量编译{s}{s}", .{
        if (started_now and !attached) "，第一次冷编" else if (started_now) "，接上了还活着的常驻进程" else "",
        if (unrelated) "；最近的改动不是这个步骤的输入，给的是上一轮的结果" else "",
    });
}

/// 命令 → 目录名：字母数字和 -_ 留着、别的换成 -，截到 60 个字符，加命令的散列（不同的参数不撞）
fn slug(a: Allocator, key: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (key) |ch| {
        if (out.items.len >= 60) break;
        try out.append(a, if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_') ch else '-');
    }
    try out.print(a, "-{x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, key)))});
    return out.items;
}

/// 记下这个常驻构建刚用过（挑最久没用的结束时看）
fn touch(io: std.Io, dir: []const u8) void {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const p = std.mem.print(&buf, "{s}{c}used", .{ dir, std.Io.Dir.path.sep }) catch return;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = "" }) catch {};
}

/// 活着的常驻构建（这个项目的，含别的会话起的）超过 max_alive - 1 个：结束最久没用的，给新的腾地方
fn evict(gpa: Allocator, a: Allocator, io: std.Io, root: []const u8, keep: []const u8) void {
    const base = std.Io.Dir.path.join(a, &.{ root, ".zig-cache", "mat-watch" }) catch return;
    var dir = std.Io.Dir.cwd().openDir(io, base, .{ .iterate = true }) catch return;
    defer dir.close(io);
    const Alive = struct { dir: []const u8, pid: u32, used: i96 };
    var alive: std.ArrayList(Alive) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind != .directory) continue;
        const d = std.Io.Dir.path.join(a, &.{ base, e.name }) catch continue;
        if (std.mem.eql(u8, d, keep)) continue;
        const pid = watchPid(a, io, d) orelse continue;
        if (!platform.processRunning(pid, "zig.exe")) continue;
        const used = (std.Io.Dir.cwd().statFile(io, std.Io.Dir.path.join(a, &.{ d, "used" }) catch continue, .{}) catch continue).mtime.nanoseconds;
        alive.append(a, .{ .dir = d, .pid = pid, .used = used }) catch return;
    }
    if (alive.items.len < max_alive) return;
    std.mem.sort(Alive, alive.items, {}, struct {
        fn less(_: void, x: Alive, y: Alive) bool {
            return x.used < y.used;
        }
    }.less);
    for (alive.items[0 .. alive.items.len - (max_alive - 1)]) |x| {
        // 这个进程里开着的连读线程一起停
        for (entries.items, 0..) |e, k| if (std.mem.eql(u8, e.dir, x.dir)) {
            e.w.kill();
            gpa.free(e.key);
            gpa.free(e.dir);
            _ = entries.orderedRemove(k);
            break;
        } else platform.killProcessTree(gpa, io, x.pid);
        std.log.info("mat check: stopped the idle build watch {s}", .{x.dir});
    }
}

/// 常驻进程的 pid（状态目录里 watch.pid 的第一行）
fn watchPid(a: Allocator, io: std.Io, dir: []const u8) ?u32 {
    const p = std.Io.Dir.path.join(a, &.{ dir, "watch.pid" }) catch return null;
    const text = std.Io.Dir.cwd().readFileAlloc(io, p, a, .limited(8192)) catch return null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    return std.fmt.parseInt(u32, std.mem.trim(u8, lines.first(), " \r"), 10) catch null;
}

/// 这个 zig 的 `--watch` 改了构建脚本后自己重新配置得了：我们 fork 的（版本带 `+zw`，修了 Windows 上重新配置时卡死、
/// 保留参数没变的编译服务器）。官方的只能重起
fn watchReconfigures(version: []const u8) bool {
    return std.mem.find(u8, version, "+zw") != null;
}

/// build.zig / build.zig.zon 比这个常驻进程启动得晚（按 watch.pid 的修改时间算启动时刻；没有 pid 文件是还没起过）
fn scriptNewer(a: Allocator, io: std.Io, root: []const u8, dir: []const u8) bool {
    const p = std.Io.Dir.path.join(a, &.{ dir, "watch.pid" }) catch return false;
    const started = (std.Io.Dir.cwd().statFile(io, p, .{}) catch return false).mtime.nanoseconds;
    for ([_][]const u8{ "build.zig", "build.zig.zon" }) |name| {
        const s = std.Io.Dir.path.join(a, &.{ root, name }) catch continue;
        const st = std.Io.Dir.cwd().statFile(io, s, .{}) catch continue;
        if (st.mtime.nanoseconds > started) return true;
    }
    return false;
}

/// 项目里最近改过的源文件的修改时间（std.Io.Clock.real 的纳秒；遵守 .gitignore，缓存和产物不算）
fn newestSource(a: Allocator, io: std.Io, root: []const u8) i96 {
    const found = walk.collect(a, io, root, .{ .include = &.{ "**/*.zig", "**/*.zon", "**/*.slang" } }) catch return 0;
    var newest: i96 = 0;
    for (found.files) |f| {
        const st = std.Io.Dir.cwd().statFile(io, f.path, .{}) catch continue;
        newest = @max(newest, st.mtime.nanoseconds);
    }
    return newest;
}

test "常驻构建的目录名：可读、不同参数不撞" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s1 = try slug(a, "build test-mech-plugin -Dtest-filter=面板");
    const s2 = try slug(a, "build test-mech-plugin -Dtest-filter=草图");
    try std.testing.expect(std.mem.startsWith(u8, s1, "build-test-mech-plugin--Dtest-filter-"));
    try std.testing.expect(!std.mem.eql(u8, s1, s2));
}
