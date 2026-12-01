//! SIMD 和 ECS 存储的实测（Zig 0.17.1）：
//! - 原型式 ECS：组件集合在编译期已知，每个原型一张表，列按"组件_字段"拆开（完全列存），查询按组件集合在编译期筛表；
//!   实体用"下标 + 代数"的句柄，删除时把最后一行挪过来补位并更新被挪实体的槽位。全程没有类型擦除、没有字节块。
//! - 向量化：同一个更新分别用普通循环（交给 LLVM 自动向量化）和 `@Vector(8, f32)` 显式写；再加一个自动向量化做不了的
//!   "剔除并压紧下标"的核（向量比较得到 8 位掩码，整组在外面时一次跳过 8 个）。
//!
//! `zig build bench-ecs -Doptimize=fast -Dcpu=x86_64_v3`（`-Dcpu=baseline` 是 SSE2）。约 105 万个实体，分在两个原型里。
//! 2026-11-30 实测（ns / 实体，AVX2 / SSE2）：
//!
//! | 项 | AVX2 | SSE2 |
//! |---|---|---|
//! | 查询 Position + Velocity 并积分，普通循环 | 1.73 | 1.98 |
//! | 同上，`@Vector(8, f32)` | 1.09 | 1.16 |
//! | 剔除（距离判断）并压紧下标，普通循环 | 1.37 | 1.57 |
//! | 同上，`@Vector` + 掩码 | 0.51 | 0.67 |
//! | 生成实体 | 122 | 112 |
//! | 删除实体（补位 + 更新槽位） | 25 | 26 |
//!
//! 结论：
//! - 积分是内存带宽决定的（每个实体读 24 字节、写 12 字节，1.09 ns 约合 33 GB/s），AVX2 和 SSE2 差不多；
//!   普通循环更慢是因为六个切片可能重叠，LLVM 不敢放开向量化，显式 `@Vector` 没有这个顾虑。
//! - 剔除是计算和分支决定的：显式向量化快 2.7 倍，AVX2 比 SSE2 再快约 30%。
//! - 生成慢是因为每列各自扩容，批量生成时先 `ensureTotalCapacity`。
//! - Zig 的 SIMD 不用内建函数：`@Vector`、`@select`、`@reduce`、`@shuffle` 按 `-mcpu` 编成 AVX2 或 SSE2。
//! - 组件集合在编译期已知时 ECS 不需要字节块和类型擦除；运行时才登记的组件（热重载模块新加的）才按字节存。
//! - 对象池：`std.MultiArrayList`（列存）、`std.heap.MemoryPool`、arena；句柄加代数自己写（几十行）。
const std = @import("std");

// ───────────── 组件 ─────────────
const Position = struct { x: f32, y: f32, z: f32 };
const Velocity = struct { x: f32, y: f32, z: f32 };
const Health = struct { hp: f32 };

// ───────────── 原型表：列按"组件_字段"拆开 ─────────────

/// 把一组组件拍平成一个行类型：Position.x → "Position_x"
fn Row(comptime comps: anytype) type {
    var n = 0;
    for (comps) |C| n += @typeInfo(C).@"struct".field_names.len;
    var names: [n][:0]const u8 = undefined;
    var types: [n]type = undefined;
    var attrs: [n]std.lang.Type.Struct.FieldAttributes = undefined;
    var i = 0;
    for (comps) |C| for (@typeInfo(C).@"struct".field_names, @typeInfo(C).@"struct".field_types) |f, T| {
        names[i] = shortName(C) ++ "_" ++ f;
        types[i] = T;
        attrs[i] = .{};
        i += 1;
    };
    return @Struct(.auto, null, &names, &types, &attrs);
}

fn shortName(comptime C: type) [:0]const u8 {
    const full = @typeName(C);
    return full[(std.mem.lastIndexOfScalar(u8, full, '.') orelse return full) + 1 ..];
}

fn Table(comptime comps: anytype) type {
    return struct {
        pub const components = comps;
        rows: std.MultiArrayList(Row(comps)) = .empty,
        entities: std.ArrayList(Entity) = .empty,

        const Self = @This();

        pub fn has(comptime C: type) bool {
            for (comps) |K| if (K == C) return true;
            return false;
        }

        /// 某个组件某个字段的整列
        pub fn column(self: *Self, comptime C: type, comptime field: []const u8) []@FieldType(C, field) {
            return self.rows.items(@field(std.meta.FieldEnum(Row(comps)), shortName(C) ++ "_" ++ field));
        }

        fn push(self: *Self, gpa: std.mem.Allocator, e: Entity, values: anytype) u32 {
            var r: Row(comps) = undefined;
            inline for (comps) |C| {
                const v: C = @field(values, shortName(C));
                inline for (@typeInfo(C).@"struct".field_names) |f| @field(r, shortName(C) ++ "_" ++ f) = @field(v, f);
            }
            self.rows.append(gpa, r) catch @panic("OOM");
            self.entities.append(gpa, e) catch @panic("OOM");
            return @intCast(self.rows.len - 1);
        }

        /// 删掉一行，最后一行挪过来补位；返回被挪过来的实体（要更新它的槽位）
        fn swapRemove(self: *Self, row: u32) ?Entity {
            const last: u32 = @intCast(self.rows.len - 1);
            self.rows.swapRemove(row);
            _ = self.entities.swapRemove(row);
            return if (row != last) self.entities.items[row] else null;
        }
    };
}

/// 实体句柄：下标 + 代数；删除后代数加一，旧句柄查得出过期
const Entity = struct { index: u32, gen: u32 };

fn World(comptime archetypes: anytype) type {
    // 每个原型一张表，作为结构体的字段 t0、t1……
    var names: [archetypes.len][:0]const u8 = undefined;
    var types: [archetypes.len]type = undefined;
    var attrs: [archetypes.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (archetypes, 0..) |comps, i| {
        names[i] = std.fmt.comptimePrint("t{d}", .{i});
        types[i] = Table(comps);
        attrs[i] = .{ .default_value_ptr = @ptrCast(&Table(comps){}) };
    }
    const Tables = @Struct(.auto, null, &names, &types, &attrs);
    const Slot = struct { gen: u32 = 0, table: u8 = 0, row: u32 = 0, alive: bool = false };

    return struct {
        gpa: std.mem.Allocator,
        tables: Tables = .{},
        slots: std.ArrayList(Slot) = .empty,
        free: std.ArrayList(u32) = .empty,

        const Self = @This();

        /// 按给的组件集合找原型（编译期），放进去
        pub fn spawn(self: *Self, values: anytype) Entity {
            const ti = comptime tableFor(@TypeOf(values));
            const index: u32 = self.free.pop() orelse blk: {
                self.slots.append(self.gpa, .{}) catch @panic("OOM");
                break :blk @intCast(self.slots.items.len - 1);
            };
            const slot = &self.slots.items[index];
            const e: Entity = .{ .index = index, .gen = slot.gen };
            const row = @field(self.tables, std.fmt.comptimePrint("t{d}", .{ti})).push(self.gpa, e, values);
            slot.* = .{ .gen = slot.gen, .table = ti, .row = row, .alive = true };
            return e;
        }

        pub fn alive(self: *const Self, e: Entity) bool {
            const s = self.slots.items[e.index];
            return s.alive and s.gen == e.gen;
        }

        pub fn despawn(self: *Self, e: Entity) void {
            if (!self.alive(e)) return;
            const slot = &self.slots.items[e.index];
            inline for (0..archetypes.len) |ti| if (slot.table == ti) {
                if (@field(self.tables, std.fmt.comptimePrint("t{d}", .{ti})).swapRemove(slot.row)) |moved| self.slots.items[moved.index].row = slot.row;
            };
            slot.alive = false;
            slot.gen +%= 1;
            self.free.append(self.gpa, e.index) catch @panic("OOM");
        }

        /// 查询：对每张含有 needs 里全部组件的表调用 f(ctx, table)。筛表在编译期完成
        pub fn each(self: *Self, comptime needs: anytype, ctx: anytype, comptime f: anytype) void {
            inline for (0..archetypes.len) |ti| {
                const T = Table(archetypes[ti]);
                const ok = comptime blk: {
                    for (needs) |C| if (!T.has(C)) break :blk false;
                    break :blk true;
                };
                if (ok) f(ctx, &@field(self.tables, std.fmt.comptimePrint("t{d}", .{ti})));
            }
        }

        fn tableFor(comptime Values: type) u8 {
            const fields = @typeInfo(Values).@"struct".field_names;
            for (archetypes, 0..) |comps, i| {
                if (comps.len != fields.len) continue;
                var all = true;
                for (comps) |C| {
                    if (!@hasField(Values, shortName(C))) all = false;
                }
                if (all) return i;
            }
            @compileError("没有这样的原型：" ++ @typeName(Values));
        }

        pub fn deinit(self: *Self) void {
            inline for (0..archetypes.len) |ti| {
                const t = &@field(self.tables, std.fmt.comptimePrint("t{d}", .{ti}));
                t.rows.deinit(self.gpa);
                t.entities.deinit(self.gpa);
            }
            self.slots.deinit(self.gpa);
            self.free.deinit(self.gpa);
        }
    };
}

// ───────────── 核 ─────────────

const V = 8; // AVX2 一次 8 个 f32
const F8 = @Vector(V, f32);

/// 普通循环：交给 LLVM 自动向量化
fn integrateScalar(px: []f32, py: []f32, pz: []f32, vx: []const f32, vy: []const f32, vz: []const f32, dt: f32) void {
    for (px, py, pz, vx, vy, vz) |*x, *y, *z, a, b, c| {
        x.* += a * dt;
        y.* += b * dt;
        z.* += c * dt;
    }
}

/// 显式 @Vector：8 个一组，尾巴用普通循环
fn integrateVector(px: []f32, py: []f32, pz: []f32, vx: []const f32, vy: []const f32, vz: []const f32, dt: f32) void {
    const n = px.len - px.len % V;
    const d: F8 = @splat(dt);
    var i: usize = 0;
    while (i < n) : (i += V) {
        px[i..][0..V].* = @as(F8, px[i..][0..V].*) + @as(F8, vx[i..][0..V].*) * d;
        py[i..][0..V].* = @as(F8, py[i..][0..V].*) + @as(F8, vy[i..][0..V].*) * d;
        pz[i..][0..V].* = @as(F8, pz[i..][0..V].*) + @as(F8, vz[i..][0..V].*) * d;
    }
    integrateScalar(px[n..], py[n..], pz[n..], vx[n..], vy[n..], vz[n..], dt);
}

/// 剔除：球心到原点的距离 < r 的留下，把下标压紧写进 out。分支 + 压紧，自动向量化做不了
fn cullScalar(px: []const f32, py: []const f32, pz: []const f32, r2: f32, out: []u32) usize {
    var k: usize = 0;
    for (px, py, pz, 0..) |x, y, z, i| {
        if (x * x + y * y + z * z < r2) {
            out[k] = @intCast(i);
            k += 1;
        }
    }
    return k;
}

fn cullVector(px: []const f32, py: []const f32, pz: []const f32, r2: f32, out: []u32) usize {
    const n = px.len - px.len % V;
    const r: F8 = @splat(r2);
    const lane: @Vector(V, u32) = std.simd.iota(u32, V);
    var k: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += V) {
        const x: F8 = px[i..][0..V].*;
        const y: F8 = py[i..][0..V].*;
        const z: F8 = pz[i..][0..V].*;
        const inside = x * x + y * y + z * z < r;
        const bits: u8 = @bitCast(inside);
        if (bits == 0) continue; // 整组都在外面（常见）：一次比较跳过 8 个
        if (bits == 0xff) {
            out[k..][0..V].* = lane + @as(@Vector(V, u32), @splat(@intCast(i)));
            k += V;
            continue;
        }
        var b = bits;
        while (b != 0) : (b &= b - 1) {
            out[k] = @intCast(i + @ctz(b));
            k += 1;
        }
    }
    // 尾巴不满 8 个：逐个算
    for (px[n..], py[n..], pz[n..], n..) |x, y, z, j| if (x * x + y * y + z * z < r2) {
        out[k] = @intCast(j);
        k += 1;
    };
    return k;
}

/// 这个文件本身（按名字取上面的核）
const kernels = @This();

// ───────────── 实测 ─────────────

fn medianNs(io: std.Io, reps: usize, ctx: anytype, comptime f: anytype) f64 {
    var times: [64]u64 = undefined;
    for (times[0..reps]) |*t| {
        const t0 = std.Io.Clock.awake.now(io);
        f(ctx);
        t.* = @intCast(t0.untilNow(io, .awake).nanoseconds);
    }
    std.mem.sort(u64, times[0..reps], {}, std.sort.asc(u64));
    return @floatFromInt(times[reps / 2]);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    const N = 1 << 20; // 约 100 万实体
    const W = World(.{ .{ Position, Velocity }, .{ Position, Velocity, Health } });
    var w: W = .{ .gpa = gpa };
    defer w.deinit();

    var prng = std.Random.DefaultPrng.init(1);
    const r = prng.random();
    const handles = try gpa.alloc(Entity, N);
    defer gpa.free(handles);

    const t_spawn = std.Io.Clock.awake.now(io);
    for (handles, 0..) |*h, i| {
        const p: Position = .{ .x = r.float(f32) * 200 - 100, .y = r.float(f32) * 200 - 100, .z = r.float(f32) * 200 - 100 };
        const v: Velocity = .{ .x = r.float(f32), .y = r.float(f32), .z = r.float(f32) };
        h.* = if (i % 2 == 0) w.spawn(.{ .Position = p, .Velocity = v }) else w.spawn(.{ .Position = p, .Velocity = v, .Health = Health{ .hp = 100 } });
    }
    const spawn_ns: f64 = @floatFromInt(t_spawn.untilNow(io, .awake).nanoseconds);
    std.debug.print("ECS：{d} 个实体，两个原型；生成每个 {d:.1} ns\n", .{ N, spawn_ns / N });

    const Ctx = struct { w: *W, out: []u32, count: *usize };
    const out = try gpa.alloc(u32, N);
    defer gpa.free(out);
    var count: usize = 0;
    const c: Ctx = .{ .w = &w, .out = out, .count = &count };

    inline for (.{ "integrateScalar", "integrateVector" }) |name| {
        const ns = medianNs(io, 31, c, struct {
            fn f(x: Ctx) void {
                x.w.each(.{ Position, Velocity }, {}, struct {
                    fn g(_: void, t: anytype) void {
                        @field(kernels, name)(t.column(Position, "x"), t.column(Position, "y"), t.column(Position, "z"), t.column(Velocity, "x"), t.column(Velocity, "y"), t.column(Velocity, "z"), 0.016);
                    }
                }.g);
            }
        }.f);
        std.debug.print("  查询 Position+Velocity 并积分（{s}）：每实体 {d:.3} ns\n", .{ name, ns / N });
    }

    inline for (.{ "cullScalar", "cullVector" }) |name| {
        const ns = medianNs(io, 31, c, struct {
            fn f(x: Ctx) void {
                x.count.* = 0;
                x.w.each(.{Position}, x, struct {
                    fn g(y: Ctx, t: anytype) void {
                        y.count.* += @field(kernels, name)(t.column(Position, "x"), t.column(Position, "y"), t.column(Position, "z"), 30 * 30, y.out[y.count.*..]);
                    }
                }.g);
            }
        }.f);
        std.debug.print("  剔除并压紧下标（{s}）：每实体 {d:.3} ns，留下 {d}\n", .{ name, ns / N, count });
    }

    // 删一半，旧句柄要能认出过期；挪过来补位的实体句柄仍然有效
    const t_del = std.Io.Clock.awake.now(io);
    for (handles, 0..) |h, i| if (i % 2 == 1 or i % 3 == 0) w.despawn(h);
    const del_ns: f64 = @floatFromInt(t_del.untilNow(io, .awake).nanoseconds);
    var stale: usize = 0;
    var live: usize = 0;
    for (handles, 0..) |h, i| {
        const should = !(i % 2 == 1 or i % 3 == 0);
        if (w.alive(h) != should) @panic("句柄状态不对");
        if (should) live += 1 else stale += 1;
    }
    std.debug.print("  删除 {d} 个：每个 {d:.1} ns；过期句柄全部认出，剩下 {d} 个仍有效\n", .{ stale, del_ns / @as(f64, @floatFromInt(stale)), live });
}
