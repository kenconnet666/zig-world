//! 物理基准：8000 个方块排成 20 × 20 的层叠起来、带一点随机偏移倒塌互撞，量每步耗时和各阶段耗时
//!（`zig build bench-physics -Doptimize=ReleaseFast`；`-- <物体数> <工作线程数>` 只跑一种，给 VTune 采样用）。
//! 量的时候机器上别的东西不要占 CPU。和 C++ 版 Jolt 同一场景的对照数字记在 docs/design/physics/rigid.md。
const std = @import("std");
const physics = @import("physics");
const core = @import("core");

const steps = 600; // 10 秒（60 Hz）

fn percentile(sorted: []const u64, p: f64) f64 {
    const i: usize = @intFromFloat(@as(f64, @floatFromInt(sorted.len - 1)) * p);
    return @as(f64, @floatFromInt(sorted[i])) / 1e6;
}

fn boxPosition(rnd: std.Random, i: usize) [3]f64 {
    const x: f64 = @floatFromInt(i % 20);
    const z: f64 = @floatFromInt((i / 20) % 20);
    const y: f64 = @floatFromInt(i / 400);
    return .{ x * 1.1 - 11 + rnd.float(f64) * 0.2, 1 + y * 1.2, z * 1.1 - 11 + rnd.float(f64) * 0.2 };
}

const Layers = struct {
    pub fn broadPhaseLayer(_: Layers, l: u16) u8 {
        return @intCast(l);
    }
};
/// 静止的（层 0）只和运动的（层 1）碰，运动的和全部碰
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

/// threads：工作线程数（不含调用的线程），0 是单线程
fn run(io: std.Io, gpa: std.mem.Allocator, count: usize, threads: u32) !void {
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
    if (world.last_errors.any()) std.debug.print("step errors {any}\n", .{world.last_errors});
    var total: u64 = 0;
    for (times) |t| total += t;
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    std.debug.print("{d:>6} {d:>8} {d:>9.3} {d:>9.3} {d:>9.3} {d:>9.3} {d:>8}\n", .{
        count,                     threads,                   @as(f64, @floatFromInt(total)) / 1e6 / steps, percentile(&times, 0.5),
        percentile(&times, 0.99), percentile(&times, 1.0), world.bodies.num_active,
    });
    // 各阶段平均每步的毫秒数
    const t = world.timings;
    const k = 1e6 * @as(f64, @floatFromInt(t.steps));
    std.debug.print("       bp {d:.3} gravity {d:.3} collisions {d:.3} islands {d:.3} velocity {d:.3} integrate {d:.3} ccd+cache {d:.3} position {d:.3}\n", .{
        @as(f64, @floatFromInt(t.broad_phase_update)) / k, @as(f64, @floatFromInt(t.gravity)) / k,        @as(f64, @floatFromInt(t.collisions)) / k,
        @as(f64, @floatFromInt(t.islands)) / k,            @as(f64, @floatFromInt(t.solve_velocity)) / k, @as(f64, @floatFromInt(t.integrate)) / k,
        @as(f64, @floatFromInt(t.ccd_and_cache)) / k,      @as(f64, @floatFromInt(t.solve_position)) / k,
    });
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    std.debug.print("600 步 × 1/60 秒，毫秒/步\n{s:>6} {s:>8} {s:>9} {s:>9} {s:>9} {s:>9} {s:>8}\n", .{ "bodies", "threads", "avg", "p50", "p99", "max", "awake" });
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const only: ?usize = if (args.len > 1) try std.fmt.parseInt(usize, args[1], 10) else null;
    const only_threads: ?u32 = if (args.len > 2) try std.fmt.parseInt(u32, args[2], 10) else null;
    for ([_]usize{ 2000, 8000 }) |count| {
        if (only) |o| if (o != count) continue;
        for ([_]u32{ 0, 7, 17, 35 }) |threads| {
            if (only_threads) |th| if (th != threads) continue;
            try run(io, gpa, count, threads);
        }
    }
}
