//! 物理基准：一堆方块从空中落下堆在一起，量每步耗时（`zig build bench-physics -Doptimize=fast`）。
//! 量的时候机器上别的东西不要占 CPU。
const std = @import("std");
const physics = @import("physics");

fn percentile(sorted: []const u64, p: f64) f64 {
    const i: usize = @intFromFloat(@as(f64, @floatFromInt(sorted.len - 1)) * p);
    return @as(f64, @floatFromInt(sorted[i])) / 1e6;
}

fn run(io: std.Io, gpa: std.mem.Allocator, count: usize, threads: u32) !void {
    try physics.init(.{ .allocator = gpa, .worker_threads = threads });
    defer physics.deinit();
    // Jolt 每步按 max_contact_constraints 从临时内存预留约束缓冲，上限和临时内存要一起放大
    const n: u32 = @intCast(count);
    const world = try physics.World.create(.{ .max_bodies = n + 1, .max_body_pairs = n * 8, .max_contact_constraints = n * 4, .temp_allocator_bytes = 128 << 20 });
    defer world.destroy();
    _ = try world.addBody(.{ .position = .{ 0, -1, 0 }, .size = .{ 100, 1, 100 }, .motion = .static, .layer = physics.Layer.static });

    // 方块排成 20 × 20 的层，一层层叠上去，带一点随机偏移让它们倒塌互撞
    var prng: std.Random.DefaultPrng = .init(7);
    const rnd = prng.random();
    const descs = try gpa.alloc(physics.BodyDesc, count);
    defer gpa.free(descs);
    for (descs, 0..) |*d, i| {
        const x: f64 = @floatFromInt(i % 20);
        const z: f64 = @floatFromInt(i / 20 % 20);
        const y: f64 = @floatFromInt(i / 400);
        d.* = .{ .position = .{ x * 1.1 - 11 + rnd.float(f64) * 0.2, 1 + y * 1.2, z * 1.1 - 11 + rnd.float(f64) * 0.2 }, .size = .{ 0.5, 0.5, 0.5 } };
    }
    const ids = try gpa.alloc(physics.Body, count);
    defer gpa.free(ids);
    _ = world.addBodies(descs, ids);

    const steps = 600; // 10 秒（60 Hz）
    var times: [steps]u64 = undefined;
    for (&times) |*t| {
        const t0 = std.Io.Clock.awake.now(io);
        try world.step(1.0 / 60.0, 1);
        t.* = @intCast(t0.untilNow(io, .awake).nanoseconds);
    }
    const active = world.activeBodyCount();
    var total: u64 = 0;
    for (times) |t| total += t;
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    std.debug.print("{d:>6} {d:>8} {d:>9.3} {d:>9.3} {d:>9.3} {d:>9.3} {d:>8}\n", .{
        count,                                                            threads,
        @as(f64, @floatFromInt(total)) / 1e6 / steps,                      percentile(&times, 0.5),
        percentile(&times, 0.99),                                         percentile(&times, 1.0),
        active,
    });
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    std.debug.print("Jolt（{s}），600 步 × 1/60 秒，毫秒/步\n", .{if (physics.doublePrecision()) "双精度" else "单精度"});
    std.debug.print("{s:>6} {s:>8} {s:>9} {s:>9} {s:>9} {s:>9} {s:>8}\n", .{ "bodies", "threads", "avg", "p50", "p99", "max", "awake" });
    for ([_]usize{ 2000, 8000 }) |count| {
        for ([_]u32{ 0, 7, 17, 35 }) |threads| try run(io, gpa, count, threads);
    }
}
