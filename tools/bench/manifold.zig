//! Manifold 的基准：七个典型用例各跑 5 次取中位数（毫秒）。
//! `zig build bench-manifold -Doptimize=ReleaseFast`；`-- <名字里的一段>` 只跑匹配的，`-- - smp` 换成 smp_allocator（默认 C 的 malloc）。
//! 和 C++ 版（串行）比过的数字记在 docs/design/physics/csg.md。
const std = @import("std");
const mf = @import("physics").csg;

const Vec3 = @import("core").math.Vec3d;
const Manifold = mf.Manifold;
const runs = 5;

var inputs: struct {
    big_a: Manifold = undefined,
    big_b: Manifold = undefined,
    block: Manifold = undefined,
    holes: [100]Manifold = undefined,
    balls: [300]Manifold = undefined,
} = .{};
var cloud: [100_000]Vec3 = undefined;

fn setup(gpa: std.mem.Allocator) !void {
    inputs.big_a = try Manifold.sphere(gpa, 1, 256);
    inputs.big_b = try inputs.big_a.translate(.{ 0.3, 0.2, 0.1 });
    inputs.block = try Manifold.cube(gpa, .{ 10, 10, 1 }, false);
    var cyl = try Manifold.cylinder(gpa, 3, 0.3, -1, 32, true);
    defer cyl.deinit();
    for (&inputs.holes, 0..) |*h, i| h.* = try cyl.translate(.{ 0.5 + @as(f64, @floatFromInt(i % 10)), 0.5 + @as(f64, @floatFromInt(i / 10)), 0.5 });
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    var ball = try Manifold.sphere(gpa, 0.4, 24);
    defer ball.deinit();
    for (&inputs.balls) |*b| b.* = try ball.translate(.{ rnd.float(f64) * 6, rnd.float(f64) * 6, rnd.float(f64) * 6 });
    for (&cloud) |*p| p.* = .{ rnd.floatNorm(f64), rnd.floatNorm(f64), rnd.floatNorm(f64) };
}

fn tris(m: Manifold) usize {
    var mm = m;
    defer mm.deinit();
    return mm.numTri();
}

const Case = struct { name: []const u8, run: *const fn (std.mem.Allocator) anyerror!usize };

const cases = [_]Case{
    .{ .name = "球 256 段 - 球 256 段", .run = struct {
        fn f(_: std.mem.Allocator) !usize {
            return tris(try inputs.big_a.boolean(&inputs.big_b, .subtract));
        }
    }.f },
    .{ .name = "球 256 段 ∪ 球 256 段", .run = struct {
        fn f(_: std.mem.Allocator) !usize {
            return tris(try inputs.big_a.boolean(&inputs.big_b, .add));
        }
    }.f },
    .{ .name = "板子挖 100 个孔（批量差）", .run = struct {
        fn f(gpa: std.mem.Allocator) !usize {
            var list: [101]*const Manifold = undefined;
            list[0] = &inputs.block;
            for (&inputs.holes, 1..) |*h, i| list[i] = h;
            return tris(try Manifold.batchBoolean(gpa, &list, .subtract));
        }
    }.f },
    .{ .name = "300 个球的并（批量并）", .run = struct {
        fn f(gpa: std.mem.Allocator) !usize {
            var list: [300]*const Manifold = undefined;
            for (&inputs.balls, 0..) |*b, i| list[i] = b;
            return tris(try Manifold.batchBoolean(gpa, &list, .add));
        }
    }.f },
    .{ .name = "构造球 512 段", .run = struct {
        fn f(gpa: std.mem.Allocator) !usize {
            return tris(try Manifold.sphere(gpa, 1, 512));
        }
    }.f },
    .{ .name = "10 万个点的凸包", .run = struct {
        fn f(gpa: std.mem.Allocator) !usize {
            return tris(try Manifold.hullPoints(gpa, &cloud));
        }
    }.f },
    .{ .name = "法线（球 256 段，60°）", .run = struct {
        fn f(_: std.mem.Allocator) !usize {
            return tris(try inputs.big_a.calculateNormals(0, 60));
        }
    }.f },
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const filter: ?[]const u8 = if (args.len > 1 and !std.mem.eql(u8, args[1], "-")) args[1] else null;
    const use_smp = args.len > 2 and std.mem.eql(u8, args[2], "smp");
    const gpa = if (use_smp) std.heap.smp_allocator else std.heap.c_allocator;
    try setup(gpa);
    std.debug.print("分配器：{s}\n{s:<28} {s:>10} {s:>9}\n", .{ if (use_smp) "smp_allocator" else "c_allocator", "用例（中位数，毫秒）", "Zig", "三角形" });
    for (cases) |c| {
        if (filter) |f| {
            if (std.mem.find(u8, c.name, f) == null) continue;
        }
        var t: [runs]u64 = undefined;
        var n: usize = 0;
        for (&t) |*x| {
            const t0 = std.Io.Clock.awake.now(io);
            n = try c.run(gpa);
            x.* = @intCast(t0.untilNow(io, .awake).nanoseconds);
        }
        std.mem.sort(u64, &t, {}, std.sort.asc(u64));
        std.debug.print("{s:<28} {d:>10.2} {d:>9}\n", .{ c.name, @as(f64, @floatFromInt(t[runs / 2])) / 1e6, n });
    }
}
