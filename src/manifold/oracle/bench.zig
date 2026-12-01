//! Manifold 的基准：同样的操作 C++ 版和 Zig 版各跑几次，比中位数（毫秒）。
//! `zig build bench-manifold -Doptimize=ReleaseFast`（C++ 库总是优化编译）；`-- <名字里的一段>` 只跑匹配的。
//! 两边都是串行（C++ 版 MANIFOLD_PAR=-1）。移植完成删对照层时改成只跑 Zig 版。
const std = @import("std");
const cpp = @import("manifold.zig");
const mf = @import("manifold");

const Vec3 = mf.linalg.Vec3;

const runs = 5;

fn median(xs: []u64) f64 {
    std.mem.sort(u64, xs, {}, std.sort.asc(u64));
    return @as(f64, @floatFromInt(xs[xs.len / 2])) / 1e6;
}

/// 一个用例：C++ 版和 Zig 版各一个函数，返回结果的三角形数（顺便确认两边一样）
const Case = struct {
    name: []const u8,
    c: *const fn () u32,
    z: *const fn (std.mem.Allocator) anyerror!u32,
};

var c_inputs: struct {
    big_a: *cpp.Manifold = undefined,
    big_b: *cpp.Manifold = undefined,
    block: *cpp.Manifold = undefined,
    holes: [100]*cpp.Manifold = undefined,
    balls: [300]*cpp.Manifold = undefined,
} = .{};
var z_inputs: struct {
    big_a: mf.Manifold = undefined,
    big_b: mf.Manifold = undefined,
    block: mf.Manifold = undefined,
    holes: [100]mf.Manifold = undefined,
    balls: [300]mf.Manifold = undefined,
} = .{};
var cloud: [100_000]Vec3 = undefined;
var cloud3: [100_000][3]f64 = undefined;

fn setup(gpa: std.mem.Allocator) !void {
    c_inputs.big_a = cpp.Manifold.sphere(1, 256);
    const b0 = cpp.Manifold.sphere(1, 256);
    defer b0.destroy();
    c_inputs.big_b = b0.transform(.{ 1, 0, 0, 0, 1, 0, 0, 0, 1, 0.3, 0.2, 0.1 });
    z_inputs.big_a = try mf.Manifold.sphere(gpa, 1, 256);
    var zb0 = try mf.Manifold.sphere(gpa, 1, 256);
    defer zb0.deinit();
    z_inputs.big_b = try zb0.translate(.{ 0.3, 0.2, 0.1 });

    c_inputs.block = cpp.Manifold.cube(.{ 10, 10, 1 }, false);
    z_inputs.block = try mf.Manifold.cube(gpa, .{ 10, 10, 1 }, false);
    const cyl_c = cpp.Manifold.cylinder(3, 0.3, -1, 32, true);
    defer cyl_c.destroy();
    var cyl_z = try mf.Manifold.cylinder(gpa, 3, 0.3, -1, 32, true);
    defer cyl_z.deinit();
    for (0..100) |i| {
        const x = 0.5 + @as(f64, @floatFromInt(i % 10));
        const y = 0.5 + @as(f64, @floatFromInt(i / 10));
        c_inputs.holes[i] = cyl_c.transform(.{ 1, 0, 0, 0, 1, 0, 0, 0, 1, x, y, 0.5 });
        z_inputs.holes[i] = try cyl_z.translate(.{ x, y, 0.5 });
    }
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    const ball_c = cpp.Manifold.sphere(0.4, 24);
    defer ball_c.destroy();
    var ball_z = try mf.Manifold.sphere(gpa, 0.4, 24);
    defer ball_z.deinit();
    for (0..300) |i| {
        const p = [3]f64{ rnd.float(f64) * 6, rnd.float(f64) * 6, rnd.float(f64) * 6 };
        c_inputs.balls[i] = ball_c.transform(.{ 1, 0, 0, 0, 1, 0, 0, 0, 1, p[0], p[1], p[2] });
        z_inputs.balls[i] = try ball_z.translate(p);
    }
    for (&cloud, &cloud3) |*z, *c| {
        c.* = .{ rnd.floatNorm(f64), rnd.floatNorm(f64), rnd.floatNorm(f64) };
        z.* = c.*;
    }
}

fn cppTris(m: *cpp.Manifold) u32 {
    defer m.destroy();
    return m.numTri();
}

fn zigTris(m: mf.Manifold) u32 {
    var mm = m;
    defer mm.deinit();
    return @intCast(mm.numTri());
}

const cases = [_]Case{
    .{ .name = "球 256 段 - 球 256 段", .c = struct {
        fn f() u32 {
            return cppTris(c_inputs.big_a.boolean(c_inputs.big_b, .subtract));
        }
    }.f, .z = struct {
        fn f(gpa: std.mem.Allocator) !u32 {
            _ = gpa;
            return zigTris(try z_inputs.big_a.boolean(&z_inputs.big_b, .subtract));
        }
    }.f },
    .{ .name = "球 256 段 ∪ 球 256 段", .c = struct {
        fn f() u32 {
            return cppTris(c_inputs.big_a.boolean(c_inputs.big_b, .add));
        }
    }.f, .z = struct {
        fn f(gpa: std.mem.Allocator) !u32 {
            _ = gpa;
            return zigTris(try z_inputs.big_a.boolean(&z_inputs.big_b, .add));
        }
    }.f },
    .{ .name = "板子挖 100 个孔（批量差）", .c = struct {
        fn f() u32 {
            var list: [101]*const cpp.Manifold = undefined;
            list[0] = c_inputs.block;
            for (c_inputs.holes, 1..) |h, i| list[i] = h;
            return cppTris(cpp.Manifold.batchBoolean(&list, .subtract));
        }
    }.f, .z = struct {
        fn f(gpa: std.mem.Allocator) !u32 {
            var list: [101]*const mf.Manifold = undefined;
            list[0] = &z_inputs.block;
            for (&z_inputs.holes, 1..) |*h, i| list[i] = h;
            return zigTris(try mf.Manifold.batchBoolean(gpa, &list, .subtract));
        }
    }.f },
    .{ .name = "300 个球的并（批量并）", .c = struct {
        fn f() u32 {
            var list: [300]*const cpp.Manifold = undefined;
            for (c_inputs.balls, 0..) |b, i| list[i] = b;
            return cppTris(cpp.Manifold.batchBoolean(&list, .add));
        }
    }.f, .z = struct {
        fn f(gpa: std.mem.Allocator) !u32 {
            var list: [300]*const mf.Manifold = undefined;
            for (&z_inputs.balls, 0..) |*b, i| list[i] = b;
            return zigTris(try mf.Manifold.batchBoolean(gpa, &list, .add));
        }
    }.f },
    .{ .name = "构造球 512 段", .c = struct {
        fn f() u32 {
            return cppTris(cpp.Manifold.sphere(1, 512));
        }
    }.f, .z = struct {
        fn f(gpa: std.mem.Allocator) !u32 {
            return zigTris(try mf.Manifold.sphere(gpa, 1, 512));
        }
    }.f },
    .{ .name = "10 万个点的凸包", .c = struct {
        fn f() u32 {
            return cppTris(cpp.Manifold.hullPoints(&cloud3));
        }
    }.f, .z = struct {
        fn f(gpa: std.mem.Allocator) !u32 {
            return zigTris(try mf.Manifold.hullPoints(gpa, &cloud));
        }
    }.f },
    .{ .name = "法线（球 256 段，60°）", .c = struct {
        fn f() u32 {
            return cppTris(c_inputs.big_a.calculateNormals(0, 60));
        }
    }.f, .z = struct {
        fn f(gpa: std.mem.Allocator) !u32 {
            _ = gpa;
            return zigTris(try z_inputs.big_a.calculateNormals(0, 60));
        }
    }.f },
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const filter: ?[]const u8 = if (args.len > 1 and !std.mem.eql(u8, args[1], "-")) args[1] else null;
    // 第二个参数 smp：用 Zig 的 smp_allocator（默认 C 的 malloc，和 C++ 版一样，只比算法）
    const use_smp = args.len > 2 and std.mem.eql(u8, args[2], "smp");
    const gpa = if (use_smp) std.heap.smp_allocator else std.heap.c_allocator;
    std.debug.print("Zig 版分配器：{s}\n", .{if (use_smp) "smp_allocator" else "c_allocator"});
    try setup(gpa);
    std.debug.print("{s:<28} {s:>10} {s:>10} {s:>8} {s:>9}\n", .{ "用例（中位数，毫秒）", "C++", "Zig", "Zig/C++", "三角形" });
    for (cases) |c| {
        if (filter) |f| {
            if (std.mem.indexOf(u8, c.name, f) == null) continue;
        }
        var tc: [runs]u64 = undefined;
        var tz: [runs]u64 = undefined;
        var nc: u32 = 0;
        var nz: u32 = 0;
        for (0..runs) |i| {
            const t0 = std.Io.Clock.awake.now(io);
            nc = c.c();
            tc[i] = @intCast(t0.untilNow(io, .awake).nanoseconds);
            const t1 = std.Io.Clock.awake.now(io);
            nz = try c.z(gpa);
            tz[i] = @intCast(t1.untilNow(io, .awake).nanoseconds);
        }
        const mc = median(&tc);
        const mz = median(&tz);
        std.debug.print("{s:<28} {d:>10.2} {d:>10.2} {d:>8.2} {d:>9}{s}\n", .{ c.name, mc, mz, mz / mc, nz, if (nc != nz) "  三角形数和 C++ 不一样！" else "" });
    }
}
