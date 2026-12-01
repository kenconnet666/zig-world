//! 任务系统：固定的工作线程 + `parallelFor`（按块并行一段下标）。全程序一个池（docs/design/performance.md "多线程"）。
//!
//! 自己定的：
//! - 任务是"函数 + 上下文 + 范围"，按 grain 切成固定的块（块的边界只由 count 和 grain 决定，各块写自己的输出、
//!   最后按块号合并，结果和线程数无关）；调用的线程自己也干活；不分配内存。
//! - 每个工作线程一个信箱：调用方只把任务交给用得上的那几个线程（块数 - 1 个），等它们都交回信箱才返回。
//!   任务放在调用方的栈上，这样不会有醒得晚的线程去读已经结束的任务。
//! - 块用一个原子计数抢（相当于偷任务）；以后要异构的任务图时再加每线程任务环。
//! - 工作线程做完先自旋一会儿再在 futex 上睡（物理一步里几个阶段接连并行，醒来的延迟比自旋贵）。
//! - 块里再调 parallelFor 时直接串行跑（不嵌套）；几个线程同时调时排队（一次只跑一个任务）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;
const Io = std.Io;

pub const Options = struct {
    /// 工作线程数（不含调用 parallelFor 的线程）；null 是物理核数 - 1
    workers: ?u32 = null,
    /// 没活时自旋多少次再睡（每次一个 spinLoopHint，约几十纳秒）
    spin: u32 = 20_000,
};

const Job = struct {
    run: *const fn (ctx: *const anyopaque, begin: usize, end: usize, worker: u32) void,
    ctx: *const anyopaque,
    count: usize,
    grain: usize,
    num_chunks: usize,
    /// 下一个没人领的块
    next: Atomic(usize) align(std.atomic.cache_line) = .init(0),
    /// 还没交回的工作线程数（futex 字）
    pending: Atomic(u32) align(std.atomic.cache_line),

    fn runChunks(j: *Job, worker: u32) void {
        while (true) {
            const k = j.next.fetchAdd(1, .monotonic);
            if (k >= j.num_chunks) return;
            const begin = k * j.grain;
            j.run(j.ctx, begin, @min(begin + j.grain, j.count), worker);
        }
    }
};

const Worker = struct {
    /// 交来的任务；null 是没有，stop_job 是退出
    slot: Atomic(?*Job) align(std.atomic.cache_line) = .init(null),
    /// 每交一次任务加一（futex 字）
    signal: Atomic(u32) = .init(0),
    thread: std.Thread = undefined,
};

/// 让工作线程退出的信号（不会被解引用）
const stop_job: *Job = @ptrFromInt(std.mem.alignBackward(usize, std.math.maxInt(usize), @alignOf(Job)));

/// 在池里跑的线程（工作线程，或正在跑块的调用方）：再调 parallelFor 时串行跑
threadlocal var in_pool: bool = false;

pub const Pool = struct {
    gpa: Allocator,
    io: Io,
    spin: u32,
    workers: []Worker,
    /// 一次只跑一个任务
    lock: Io.Mutex = .init,

    /// 堆上分配（工作线程拿着它的指针）
    pub fn create(gpa: Allocator, io: Io, options: Options) !*Pool {
        const n = options.workers orelse defaultWorkers();
        const p = try gpa.create(Pool);
        errdefer gpa.destroy(p);
        p.* = .{ .gpa = gpa, .io = io, .spin = options.spin, .workers = try gpa.alloc(Worker, n) };
        errdefer gpa.free(p.workers);
        for (p.workers) |*w| w.* = .{};
        var started: usize = 0;
        errdefer p.stopWorkers(started);
        for (p.workers, 0..) |*w, i| {
            w.thread = try std.Thread.spawn(.{}, workerLoop, .{ p, @as(u32, @intCast(i + 1)) });
            started += 1;
        }
        return p;
    }

    pub fn destroy(p: *Pool) void {
        p.stopWorkers(p.workers.len);
        p.gpa.free(p.workers);
        p.gpa.destroy(p);
    }

    fn stopWorkers(p: *Pool, n: usize) void {
        for (p.workers[0..n]) |*w| p.post(w, stop_job);
        for (p.workers[0..n]) |*w| w.thread.join();
    }

    fn defaultWorkers() u32 {
        const logical = std.Thread.getCpuCount() catch 2;
        // 本机开着超线程，物理核数是逻辑核数的一半；以后由平台层报物理核数
        return @intCast(@max(logical / 2, 1) - 1);
    }

    /// 参与并行的线程数（工作线程 + 调用方）；worker 参数的范围是 0..threads()
    pub fn threads(p: *const Pool) u32 {
        return @intCast(p.workers.len + 1);
    }

    fn post(p: *Pool, w: *Worker, job: *Job) void {
        w.slot.store(job, .release);
        _ = w.signal.fetchAdd(1, .release);
        p.io.futexWake(u32, &w.signal.raw, 1);
    }

    fn workerLoop(p: *Pool, index: u32) void {
        in_pool = true;
        const w = &p.workers[index - 1];
        while (true) {
            const job = p.waitForJob(w);
            if (job == stop_job) return;
            job.runChunks(index);
            // 先交回信箱再减计数：减完之后不能再碰任务（调用方可能已经返回）
            w.slot.store(null, .release);
            if (job.pending.fetchSub(1, .acq_rel) == 1) p.io.futexWake(u32, &job.pending.raw, 1);
        }
    }

    fn waitForJob(p: *Pool, w: *Worker) *Job {
        while (true) {
            const seen = w.signal.load(.acquire);
            if (w.slot.load(.acquire)) |j| return j;
            var i: u32 = 0;
            while (i < p.spin) : (i += 1) {
                if (w.slot.load(.acquire)) |j| return j;
                std.atomic.spinLoopHint();
            }
            // 读 seen 之后来的任务会让 signal 变，futexWait 立刻返回
            p.io.futexWaitUncancelable(u32, &w.signal.raw, seen);
        }
    }

    /// 把 0..count 按 grain 切块，在池里并行调 `f(context, begin, end, worker)`，全部做完才返回。
    /// worker 是 0..threads() 里的编号（同一时刻不重复），各线程写自己的输出用。
    pub fn parallelFor(p: *Pool, count: usize, grain: usize, context: anytype, comptime f: fn (@TypeOf(context), usize, usize, u32) void) void {
        std.debug.assert(grain > 0);
        if (count == 0) return;
        const num_chunks = (count + grain - 1) / grain;
        // 一块、没有工作线程、或者已经在池里：直接在这个线程上跑
        if (num_chunks == 1 or p.workers.len == 0 or in_pool) {
            var begin: usize = 0;
            while (begin < count) : (begin += grain) f(context, begin, @min(begin + grain, count), 0);
            return;
        }
        const C = @TypeOf(context);
        const Wrap = struct {
            fn run(ctx: *const anyopaque, begin: usize, end: usize, worker: u32) void {
                // 安全：ctx 就是下面传进来的 &context，类型是 *const C
                const c: *const C = @ptrCast(@alignCast(ctx));
                f(c.*, begin, end, worker);
            }
        };
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        const helpers: u32 = @intCast(@min(p.workers.len, num_chunks - 1));
        var job: Job = .{ .run = Wrap.run, .ctx = @ptrCast(&context), .count = count, .grain = grain, .num_chunks = num_chunks, .pending = .init(helpers) };
        for (p.workers[0..helpers]) |*w| p.post(w, &job);
        in_pool = true;
        job.runChunks(0);
        in_pool = false;
        // 等交出去的线程都交回来
        var i: u32 = 0;
        while (true) {
            const left = job.pending.load(.acquire);
            if (left == 0) break;
            if (i < p.spin) {
                i += 1;
                std.atomic.spinLoopHint();
            } else p.io.futexWaitUncancelable(u32, &job.pending.raw, left);
        }
    }
};

const testing = std.testing;

test "任务：每个下标正好做一次，各线程的部分和合起来对；块里再调 parallelFor 串行跑" {
    const pool = try Pool.create(testing.allocator, testing.io, .{ .workers = 7 });
    defer pool.destroy();
    try testing.expectEqual(@as(u32, 8), pool.threads());

    const n = 100_000;
    const hits = try testing.allocator.alloc(Atomic(u32), n);
    defer testing.allocator.free(hits);
    for (hits) |*h| h.* = .init(0);
    var partial: [8]u64 align(std.atomic.cache_line) = @splat(0);
    const Ctx = struct {
        hits: []Atomic(u32),
        partial: *[8]u64,
        pool: *Pool,
        nested: *Atomic(u32),
        fn run(c: @This(), begin: usize, end: usize, worker: u32) void {
            for (begin..end) |i| {
                _ = c.hits[i].fetchAdd(1, .monotonic);
                c.partial[worker] += i;
            }
            // 嵌套调用在这个线程上串行跑完
            if (begin == 0) c.pool.parallelFor(10, 3, c.nested, struct {
                fn inner(x: *Atomic(u32), b: usize, e: usize, wk: u32) void {
                    _ = wk;
                    _ = x.fetchAdd(@intCast(e - b), .monotonic);
                }
            }.inner);
        }
    };
    var nested: Atomic(u32) = .init(0);
    for (0..20) |_| {
        for (hits) |*h| h.store(0, .monotonic);
        partial = @splat(0);
        nested.store(0, .monotonic);
        pool.parallelFor(n, 1000, Ctx{ .hits = hits, .partial = &partial, .pool = pool, .nested = &nested }, Ctx.run);
        for (hits) |h| try testing.expectEqual(@as(u32, 1), h.load(.monotonic));
        var sum: u64 = 0;
        for (partial) |s| sum += s;
        try testing.expectEqual(@as(u64, n * (n - 1) / 2), sum);
        try testing.expectEqual(@as(u32, 10), nested.load(.monotonic));
    }
}

test "任务：接连很多次小任务不卡死；没有工作线程的池也能用" {
    const pool = try Pool.create(testing.allocator, testing.io, .{ .workers = 3, .spin = 100 });
    defer pool.destroy();
    var total: Atomic(u64) = .init(0);
    const add = struct {
        fn f(t: *Atomic(u64), b: usize, e: usize, _: u32) void {
            _ = t.fetchAdd(e - b, .monotonic);
        }
    }.f;
    for (0..5000) |i| pool.parallelFor(i % 7 + 1, 1, &total, add);
    var want: u64 = 0;
    for (0..5000) |i| want += i % 7 + 1;
    try testing.expectEqual(want, total.load(.monotonic));

    const solo = try Pool.create(testing.allocator, testing.io, .{ .workers = 0 });
    defer solo.destroy();
    total.store(0, .monotonic);
    solo.parallelFor(100, 7, &total, add);
    try testing.expectEqual(@as(u64, 100), total.load(.monotonic));
}
