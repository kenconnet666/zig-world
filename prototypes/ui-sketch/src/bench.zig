//! 构建阶段的基准：和 world_engine 的 tools/ui-bench 同样的场景，量每帧"执行界面代码、建出节点树"的耗时和堆分配次数。
//! 只有构建阶段（原型没有排版和绘制）；Rust 那边的"构建"列也只是这一段，但节点里的东西更多，见 README。
//!
//!   zig build bench-sketch -Doptimize=fast（仓库根目录）
const std = @import("std");
const ui = @import("ui/root.zig");
const kit = @import("kit/root.zig");
const sx = @import("ui/sx.zig");

/// 数分配次数的分配器：原样转交，只多一次计数
const Counting = struct {
    child: std.mem.Allocator,
    count: usize = 0,

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(ctx: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.count += 1;
        return self.child.rawAlloc(len, a, ra);
    }
    fn resize(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, n: usize, ra: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        return self.child.rawResize(m, a, n, ra);
    }
    fn remap(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.count += 1;
        return self.child.rawRemap(m, a, n, ra);
    }
    fn free(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, ra: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.child.rawFree(m, a, ra);
    }
};

const Entity = struct { id: u32, name: []const u8, kind: enum { mesh, light, camera } };

const State = struct {
    entities: []Entity,
    text: [25]std.ArrayList(u8),
    numbers: [25]f32 = @splat(1.5),
    flags: [25]bool = @splat(false),
    sort: kit.data_table.Sort(Entity) = .{ .by = .name },
};

const Scenario = struct {
    name: []const u8,
    build: *const fn (*ui.Ui, *State) void,
};

const log_line = "2026-11-30 12:00:00 [info] 资源加载完成：textures/ground_albedo.png";

const scenarios = [_]Scenario{
    .{ .name = "buttons-1000", .build = struct {
        fn f(u: *ui.Ui, _: *State) void {
            const c = u.card(.{});
            defer c.end();
            for (0..1000) |i| _ = u.key(i).button("按钮", .{});
        }
    }.f },
    .{ .name = "buttons-1000-mixed", .build = struct {
        // 每个按钮外观不同：配方缓存要按 36 种组合各算一次，之后命中
        fn f(u: *ui.Ui, _: *State) void {
            const c = u.card(.{});
            defer c.end();
            for (0..1000) |i| _ = u.key(i).button("按钮", .{
                .variant = @enumFromInt(i % 6),
                .tone = @enumFromInt((i / 6) % 6),
                .icon = if (i % 3 == 0) .plus else null,
            });
        }
    }.f },
    .{ .name = "text-10000", .build = struct {
        // 不虚拟化：一万行都建节点（和 Rust 的同名场景一样）
        fn f(u: *ui.Ui, _: *State) void {
            const c = u.card(.{});
            defer c.end();
            for (0..10_000) |i| _ = u.key(i).text(log_line, .{});
        }
    }.f },
    .{ .name = "text-10000-virtual", .build = struct {
        fn f(u: *ui.Ui, _: *State) void {
            var list = u.virtualList("日志", 10_000, .{ .row_height = 20, .viewport = 900 });
            defer list.end();
            while (list.next()) |row| {
                defer row.end();
                _ = u.text(log_line, .{});
            }
        }
    }.f },
    .{ .name = "data-table-10000", .build = struct {
        fn f(u: *ui.Ui, s: *State) void {
            _ = u.dataTable(Entity, "实体", s.entities, .{
                .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true } },
                .sort = &s.sort,
                .viewport = 900,
            });
        }
    }.f },
    .{ .name = "form-100", .build = struct {
        fn f(u: *ui.Ui, s: *State) void {
            const c = u.card(.{ .title = "属性" });
            defer c.end();
            for (0..25) |i| {
                _ = u.key(i).textField("名称", &s.text[i], .{});
                _ = u.key(i + 100).text(u.fmt("位置 {d}", .{s.numbers[i]}), .{});
                _ = u.key(i + 200).button(if (s.flags[i]) "开" else "关", .{ .variant = .soft });
                _ = u.key(i + 300).text("强度 0.5", .{ .tone = .muted });
            }
        }
    }.f },
};

fn median(v: []u64) u64 {
    std.mem.sort(u64, v, {}, std.sort.asc(u64));
    return v[v.len / 2];
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var counting: Counting = .{ .child = std.heap.smp_allocator };
    const gpa = counting.allocator();

    var entities = try gpa.alloc(Entity, 10_000);
    defer gpa.free(entities);
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(gpa);
    try names.ensureTotalCapacity(gpa, 10_000 * 12);
    for (0..10_000) |i| {
        const start = names.items.len;
        names.printAssumeCapacity("实体 {d}", .{(i * 7919) % 10_000});
        entities[i] = .{ .id = @intCast(i), .name = names.items[start..], .kind = @enumFromInt(i % 3) };
    }
    var state: State = .{ .entities = entities, .text = undefined };
    for (&state.text, 0..) |*t, i| {
        t.* = .empty;
        try t.print(gpa, "名称 {d}", .{i});
    }
    defer for (&state.text) |*t| t.deinit(gpa);

    std.debug.print("构建阶段基准（中位数，200 帧；要加 -Doptimize=fast）\n", .{});
    std.debug.print("{s:<20} {s:>7} {s:>10} {s:>10} {s:>12}\n", .{ "场景", "节点", "构建 ms", "分配/帧", "每节点 ns" });
    const theme: ui.Theme = .{};
    for (scenarios) |s| {
        var u: ui.Ui = .init(gpa, &theme, &kit.zh_cn);
        defer u.deinit();
        // 预热 30 帧：配方缓存、状态、arena 和节点数组的容量都就位
        for (0..30) |_| {
            u.beginFrame(.{});
            s.build(&u, &state);
            u.endFrame();
        }
        var times: [200]u64 = undefined;
        var allocs: [200]u64 = undefined;
        for (&times, &allocs) |*t, *a| {
            const before = counting.count;
            const t0 = std.Io.Clock.awake.now(io);
            u.beginFrame(.{});
            s.build(&u, &state);
            u.endFrame();
            t.* = @intCast(t0.untilNow(io, .awake).nanoseconds);
            a.* = counting.count - before;
        }
        const ns = median(&times);
        const nodes = u.nodes.items.len;
        std.debug.print("{s:<20} {d:>7} {d:>10.3} {d:>10} {d:>12.1}\n", .{ s.name, nodes, @as(f64, @floatFromInt(ns)) / 1e6, median(&allocs), @as(f64, @floatFromInt(ns)) / @as(f64, @floatFromInt(nodes)) });
    }

    // 样式叠加：SWAR 和逐字段
    {
        var prng = std.Random.DefaultPrng.init(7);
        var xs: [4096]sx.Sx = undefined;
        for (&xs, 0..) |*x, i| x.* = sx.randomSx(prng.random(), i % 2 == 0);
        inline for (.{ "then", "thenNaive" }) |method| {
            var acc: sx.Sx = .{};
            const t0 = std.Io.Clock.awake.now(io);
            for (0..2000) |_| for (xs) |x| {
                acc = @field(sx.Sx, method)(acc, x);
            };
            const ns: f64 = @floatFromInt(t0.untilNow(io, .awake).nanoseconds);
            std.mem.doNotOptimizeAway(acc);
            std.debug.print("Sx.{s:<10} 每次 {d:.2} ns\n", .{ method, ns / (2000.0 * 4096.0) });
        }
    }
}
