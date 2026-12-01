//! zw phys：物理（Jolt 移植）：跑一个方块倒塌的场景，看每步耗时、各阶段耗时、醒着的物体、错误
const std = @import("std");
const physics = @import("physics");
const core = @import("core");
const Ctx = @import("main.zig").Ctx;

pub const name = "phys";
pub const summary = "物理：跑方块堆倒塌的场景（同 bench-physics），打印每步耗时、各阶段、醒着的物体、步进的错误";
pub const commands = .{Drop};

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

const Drop = struct {
    pub const name = "drop";
    pub const summary = "N 个方块 20 × 20 一层叠起来、带随机偏移倒塌；量性能请用 ReleaseFast（zig build zw -Doptimize=ReleaseFast -- …）";
    pub const Args = struct { bodies: u32 = 2000, steps: u32 = 300, threads: u32 = 0, every: u32 = 0 };
    pub const docs = .{
        .bodies = "方块数",
        .steps = "步数（每步 1/60 秒）",
        .threads = "工作线程数（不含调用的线程；0 是单线程）",
        .every = "每隔这么多步打印一行进度（0 不打印）",
    };
    pub fn run(c: *Ctx, a: Args) !void {
        const n = a.bodies;
        var world: physics.World(Layers, OvbFilter, PairFilter) = undefined;
        try world.init(c.gpa, c.io, .{ .max_bodies = n + 1, .max_body_pairs = n * 8, .max_contact_constraints = n * 4 }, .{}, .{}, .{});
        defer world.deinit();
        const pool: ?*core.TaskPool = if (a.threads > 0) try core.TaskPool.create(c.gpa, c.io, .{ .workers = a.threads }) else null;
        defer if (pool) |p| p.destroy();
        world.pool = pool;
        const ground = try physics.shape.Shape.create(c.gpa, .{ .box = .{ .half_extent = .{ 100, 1, 100 } } });
        defer ground.release();
        const box = try physics.shape.Shape.create(c.gpa, .{ .box = .{ .half_extent = @splat(0.5) } });
        defer box.release();
        _ = try world.createAndAddBody(.{ .shape = ground, .position = .{ 0, -1, 0 }, .motion_type = .static, .object_layer = 0 }, .dont_activate);
        var prng: std.Random.DefaultPrng = .init(7);
        const rnd = prng.random();
        const ids = try c.arena.alloc(physics.BodyId, n);
        for (ids, 0..) |*id, i| {
            const x: f64 = @floatFromInt(i % 20);
            const z: f64 = @floatFromInt((i / 20) % 20);
            const y: f64 = @floatFromInt(i / 400);
            id.* = try world.createBody(.{ .shape = box, .position = .{ x * 1.1 - 11 + rnd.float(f64) * 0.2, 1 + y * 1.2, z * 1.1 - 11 + rnd.float(f64) * 0.2 }, .object_layer = 1 });
        }
        try world.addBodies(ids, .activate);
        const times = try c.arena.alloc(u64, a.steps);
        for (times, 0..) |*t, i| {
            const t0 = std.Io.Clock.awake.now(c.io);
            try world.step(1.0 / 60.0, 1);
            t.* = @intCast(t0.untilNow(c.io, .awake).nanoseconds);
            if (a.every > 0 and (i + 1) % a.every == 0) try c.out.print("第 {d} 步：{d:.3} ms，醒着 {d}\n", .{ i + 1, @as(f64, @floatFromInt(t.*)) / 1e6, world.bodies.num_active });
        }
        if (world.last_errors.any()) try c.out.print("步进报错：{any}\n", .{world.last_errors});
        var total: u64 = 0;
        for (times) |t| total += t;
        std.mem.sort(u64, times, {}, std.sort.asc(u64));
        const pct = struct {
            fn f(s: []const u64, p: f64) f64 {
                return @as(f64, @floatFromInt(s[@intFromFloat(@as(f64, @floatFromInt(s.len - 1)) * p)])) / 1e6;
            }
        }.f;
        try c.out.print("{d} 个方块、{d} 步、{d} 个工作线程：平均 {d:.3} ms/步，p50 {d:.3}，p99 {d:.3}，最慢 {d:.3}；最后醒着 {d}\n", .{ n, a.steps, a.threads, @as(f64, @floatFromInt(total)) / 1e6 / @as(f64, @floatFromInt(a.steps)), pct(times, 0.5), pct(times, 0.99), pct(times, 1), world.bodies.num_active });
        const t = world.timings;
        const k = 1e6 * @as(f64, @floatFromInt(@max(t.steps, 1)));
        try c.out.print("各阶段（ms/步）：宽相 {d:.3}  重力 {d:.3}  碰撞 {d:.3}  分岛 {d:.3}  速度 {d:.3}  积分 {d:.3}  CCD 和缓存 {d:.3}  位置 {d:.3}\n", .{
            @as(f64, @floatFromInt(t.broad_phase_update)) / k, @as(f64, @floatFromInt(t.gravity)) / k,        @as(f64, @floatFromInt(t.collisions)) / k,
            @as(f64, @floatFromInt(t.islands)) / k,            @as(f64, @floatFromInt(t.solve_velocity)) / k, @as(f64, @floatFromInt(t.integrate)) / k,
            @as(f64, @floatFromInt(t.ccd_and_cache)) / k,      @as(f64, @floatFromInt(t.solve_position)) / k,
        });
    }
};
