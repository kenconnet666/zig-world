//! 物理基准：一堆方块从空中落下堆在一起，量每步耗时；C++ 版 Jolt 和移植版跑同一个场景
//!（`zig build bench-jolt-oracle -Doptimize=ReleaseFast`）。量的时候机器上别的东西不要占 CPU。
const std = @import("std");
const jolt = @import("jolt");
const physics = @import("physics");
const core = @import("core");

const steps = 600; // 10 秒（60 Hz）

fn percentile(sorted: []const u64, p: f64) f64 {
    const i: usize = @intFromFloat(@as(f64, @floatFromInt(sorted.len - 1)) * p);
    return @as(f64, @floatFromInt(sorted[i])) / 1e6;
}

fn report(name: []const u8, count: usize, threads: u32, times: *[steps]u64, active: usize) void {
    var total: u64 = 0;
    for (times) |t| total += t;
    std.mem.sort(u64, times, {}, std.sort.asc(u64));
    std.debug.print("{s:<6} {d:>6} {d:>8} {d:>9.3} {d:>9.3} {d:>9.3} {d:>9.3} {d:>8}\n", .{
        name,                                          count,                     threads,
        @as(f64, @floatFromInt(total)) / 1e6 / steps, percentile(times, 0.5),     percentile(times, 0.99),
        percentile(times, 1.0),                        active,
    });
}

/// 方块排成 20 × 20 的层，一层层叠上去，带一点随机偏移让它们倒塌互撞
fn boxPosition(rnd: std.Random, i: usize) [3]f64 {
    const x: f64 = @floatFromInt(i % 20);
    const z: f64 = @floatFromInt((i / 20) % 20);
    const y: f64 = @floatFromInt(i / 400);
    return .{ x * 1.1 - 11 + rnd.float(f64) * 0.2, 1 + y * 1.2, z * 1.1 - 11 + rnd.float(f64) * 0.2 };
}

fn runJolt(io: std.Io, gpa: std.mem.Allocator, count: usize, threads: u32) !void {
    try jolt.init(.{ .allocator = gpa, .worker_threads = threads });
    defer jolt.deinit();
    // Jolt 每步按 max_contact_constraints 从临时内存预留约束缓冲，上限和临时内存要一起放大
    const n: u32 = @intCast(count);
    const world = try jolt.World.create(.{ .max_bodies = n + 1, .max_body_pairs = n * 8, .max_contact_constraints = n * 4, .temp_allocator_bytes = 128 << 20 });
    defer world.destroy();
    _ = try world.addBody(.{ .position = .{ 0, -1, 0 }, .size = .{ 100, 1, 100 }, .motion = .static, .layer = jolt.Layer.static });
    var prng: std.Random.DefaultPrng = .init(7);
    const rnd = prng.random();
    const descs = try gpa.alloc(jolt.BodyDesc, count);
    defer gpa.free(descs);
    for (descs, 0..) |*d, i| d.* = .{ .position = boxPosition(rnd, i), .size = .{ 0.5, 0.5, 0.5 } };
    const ids = try gpa.alloc(jolt.Body, count);
    defer gpa.free(ids);
    _ = world.addBodies(descs, ids);

    var times: [steps]u64 = undefined;
    for (&times) |*t| {
        const t0 = std.Io.Clock.awake.now(io);
        try world.step(1.0 / 60.0, 1);
        t.* = @intCast(t0.untilNow(io, .awake).nanoseconds);
    }
    report("jolt", count, threads, &times, world.activeBodyCount());
}

const Layers = struct {
    pub fn broadPhaseLayer(_: Layers, l: u16) u8 {
        return @intCast(l);
    }
};
/// 静止的只和运动的碰，运动的和全部碰（和 jolt.WorldDesc 的默认一样）
const PairFilter = struct {
    pub fn shouldCollide(_: PairFilter, a: u16, b: u16) bool {
        return a == 1 or b == 1;
    }
};
const OvbFilter = struct {
    pub fn shouldCollide(_: OvbFilter, layer: u16, bp: u8) bool {
        return layer == 1 or bp == 1;
    }
};

/// threads：工作线程数（和 Jolt 的 worker_threads 一样不含调用的线程），0 是单线程
fn runPort(io: std.Io, gpa: std.mem.Allocator, count: usize, threads: u32) !void {
    const n: u32 = @intCast(count);
    var world: physics.World(Layers, OvbFilter, PairFilter) = undefined;
    try world.init(gpa, io, .{ .max_bodies = n + 1, .max_body_pairs = n * 8, .max_contact_constraints = n * 4 }, .{}, .{}, .{});
    defer world.deinit();
    const pool: ?*core.TaskPool = if (threads > 0) try core.TaskPool.create(gpa, io, .{ .workers = threads }) else null;
    defer if (pool) |p| p.destroy();
    world.pool = pool;
    const ground = try physics.shape.Shape.create(gpa, .{ .box = .{ .half_extent = .{ 100, 1, 100 } } });
    defer ground.release();
    const box = try physics.shape.Shape.create(gpa, .{ .box = .{ .half_extent = @splat(0.5) } });
    defer box.release();
    _ = try world.createAndAddBody(.{ .shape = ground, .position = .{ 0, -1, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
    var prng: std.Random.DefaultPrng = .init(7);
    const rnd = prng.random();
    const ids = try gpa.alloc(physics.BodyId, count);
    defer gpa.free(ids);
    for (ids, 0..) |*id, i| id.* = try world.createBody(.{ .shape = box, .position = boxPosition(rnd, i), .object_layer = 1 });
    try world.addBodies(ids, .activate);

    var times: [steps]u64 = undefined;
    for (&times) |*t| {
        const t0 = std.Io.Clock.awake.now(io);
        try world.step(1.0 / 60.0, 1);
        t.* = @intCast(t0.untilNow(io, .awake).nanoseconds);
    }
    if (world.last_errors.any()) std.debug.print("port: step errors {any}\n", .{world.last_errors});
    report("zig", count, threads, &times, world.bodies.num_active);
    // 各阶段平均每步的毫秒数
    const t = world.timings;
    const k = 1e6 * @as(f64, @floatFromInt(t.steps));
    std.debug.print("       bp {d:.3} gravity {d:.3} collisions {d:.3} islands {d:.3} velocity {d:.3} integrate {d:.3} ccd+cache {d:.3} position {d:.3}\n", .{
        @as(f64, @floatFromInt(t.broad_phase_update)) / k, @as(f64, @floatFromInt(t.gravity)) / k,   @as(f64, @floatFromInt(t.collisions)) / k,
        @as(f64, @floatFromInt(t.islands)) / k,            @as(f64, @floatFromInt(t.solve_velocity)) / k, @as(f64, @floatFromInt(t.integrate)) / k,
        @as(f64, @floatFromInt(t.ccd_and_cache)) / k,      @as(f64, @floatFromInt(t.solve_position)) / k,
    });
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    std.debug.print("Jolt（{s}）和移植版，600 步 × 1/60 秒，毫秒/步\n", .{if (jolt.doublePrecision()) "双精度" else "单精度"});
    std.debug.print("{s:<6} {s:>6} {s:>8} {s:>9} {s:>9} {s:>9} {s:>9} {s:>8}\n", .{ "impl", "bodies", "threads", "avg", "p50", "p99", "max", "awake" });
    // 只量移植版（调优时省时间）：第一个参数是 port
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const port_only = args.len > 1 and std.mem.eql(u8, args[1], "port");
    // jolt：只跑单线程的 Jolt（给 VTune 采样对照用）
    const jolt_only = args.len > 1 and std.mem.eql(u8, args[1], "jolt");
    // 第二个参数是物体数时只跑这一种，第三个是工作线程数时只跑这一种（给 VTune 采样用）
    const only: ?usize = if (args.len > 2) try std.fmt.parseInt(usize, args[2], 10) else null;
    const only_threads: ?u32 = if (args.len > 3) try std.fmt.parseInt(u32, args[3], 10) else null;
    for ([_]usize{ 2000, 8000 }) |count| {
        if (only) |o| if (o != count) continue;
        for ([_]u32{ 0, 7, 17, 35 }) |threads| {
            if (only_threads) |t| if (t != threads) continue;
            if (!port_only) try runJolt(io, gpa, count, threads);
            if (!jolt_only) try runPort(io, gpa, count, threads);
        }
    }
}
