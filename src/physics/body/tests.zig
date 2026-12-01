//! 物体存储的测试：增删和序号、质心和包围盒、激活 / 入睡的顺序（和上游“最后一个填洞”一致）、逆质量和逆惯量、接上真的宽相找物体对。
const std = @import("std");
const math = @import("math");
const root = @import("root.zig");
const Shape = @import("../shape/root.zig").Shape;
const broadphase = @import("../broadphase/root.zig");
const BodyId = @import("../body_id.zig").BodyId;
const Bodies = root.Bodies;
const Vec3 = math.Vec3;
const Quat = math.Quat;
const testing = std.testing;
const gpa = testing.allocator;

/// 对象层 0 是静态的（宽相层 0），其它是动的（宽相层 1）
const TwoLayers = struct {
    pub fn broadPhaseLayer(_: TwoLayers, l: broadphase.ObjectLayer) broadphase.BroadPhaseLayer {
        return if (l == 0) 0 else 1;
    }
};

fn expectVec(want: Vec3, got: Vec3) !void {
    const w: [3]f32 = want;
    const g: [3]f32 = got;
    for (w, g) |x, y| try testing.expectApproxEqAbs(x, y, 1e-5);
}

test "物体：增删、槽位复用时序号加一、旧编号失效、物体数上限" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1) } });
    defer box.release();
    var b = try Bodies.init(gpa, 3);
    defer b.deinit();

    const a = try b.create(.{ .shape = box, .motion_type = .static }, TwoLayers{});
    const c = try b.create(.{ .shape = box, .object_layer = 1 }, TwoLayers{});
    try testing.expectEqual(@as(u32, 0), a.index);
    try testing.expectEqual(@as(u8, 1), a.sequence);
    try testing.expectEqual(@as(u32, 1), c.index);
    try testing.expectEqual(@as(u32, 2), b.num_bodies);
    // 静态的没有运动行，动态的有
    try testing.expectEqual(root.none, b.rows.items(.motion)[0]);
    try testing.expectEqual(@as(u32, 0), b.rows.items(.motion)[1]);
    try testing.expectEqual(@as(broadphase.BroadPhaseLayer, 1), b.broadPhaseLayer(1));

    b.destroy(a);
    try testing.expect(!b.isValid(a));
    const d = try b.create(.{ .shape = box }, TwoLayers{});
    try testing.expectEqual(@as(u32, 0), d.index); // 复用刚空出的槽位
    try testing.expectEqual(@as(u8, 2), d.sequence);
    try testing.expect(b.isValid(d) and !b.isValid(a));
    _ = try b.create(.{ .shape = box }, TwoLayers{});
    try testing.expectError(error.TooManyBodies, b.create(.{ .shape = box }, TwoLayers{}));

    // 删掉中间的运动行：最后一行填洞，回指跟着改
    b.destroy(c);
    for (b.motions.items(.body), 0..) |id, m| try testing.expectEqual(@as(u32, @intCast(m)), b.rows.items(.motion)[id.index]);
    try testing.expectEqual(@as(usize, 2), b.motions.len);
}

test "物体：存的是质心位置，包围盒跟着旋转，初速度按最大值和自由度限制" {
    const sphere = try Shape.create(gpa, .{ .sphere = .{ .radius = 1 } });
    defer sphere.release();
    const shifted = try Shape.create(gpa, .{ .offset_center_of_mass = .{ .inner = sphere, .offset = .{ 1, 0, 0 } } });
    defer shifted.release();
    var b = try Bodies.init(gpa, 4);
    defer b.deinit();

    // 绕 z 转 90°：本地 +x 的质心偏移变成世界 +y
    const rot = Quat.fromAxisAngle(.{ 0, 0, 1 }, 0.5 * std.math.pi);
    const id = try b.create(.{
        .shape = shifted,
        .position = .{ 10, 0, 0 },
        .rotation = rot,
        .linear_velocity = .{ 1000, 0, 0 },
        .angular_velocity = .{ 1, 2, 3 },
        .allowed_dofs = .plane_2d,
    }, TwoLayers{});
    const p = b.rows.items(.position)[id.index];
    try testing.expectApproxEqAbs(@as(f64, 10), p[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 1), p[1], 1e-6);
    const back = b.position(id.index);
    try testing.expectApproxEqAbs(@as(f64, 10), back[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 0), back[1], 1e-6);
    const bounds = b.worldBounds(id.index);
    // 形状本身还在物体原点（只是质心挪了）：球心 (10, 0, 0)
    try expectVec(.{ 9, -1, -1 }, bounds.min);
    try expectVec(.{ 11, 1, 1 }, bounds.max);

    const m = b.motions.get(b.rows.items(.motion)[id.index]);
    try expectVec(.{ 500, 0, 0 }, m.linear_velocity); // 限到最大线速度
    try expectVec(.{ 0, 0, 3 }, m.angular_velocity); // 二维只留绕 z 转
    // 睡眠检测：第一个点在质心，其它两个点离质心一个半轴（球的半轴是 1）
    try testing.expectEqual(p, m.sleep_test_offset);
    for (m.sleep_test_spheres[1..]) |s| try testing.expectApproxEqAbs(@as(f32, 1), math.length(s.center), 1e-5);
}

test "物体：逆质量和逆惯量（按允许的自由度）、给定质量、惯量倍数" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = .{ 1, 2, 3 } } });
    defer box.release();
    const mp = box.massProperties();
    // 2×4×6 的盒子，密度 1000
    try testing.expectApproxEqRel(@as(f32, 48000), mp.mass, 1e-6);

    const r = root.inverseMass(.all, mp);
    try testing.expectApproxEqRel(@as(f32, 1.0 / 48000.0), r.inv_mass, 1e-6);
    // 主惯量 m/12·(b²+c²)：绕 x 52·m/12、y 40·m/12、z 20·m/12；对角从大到小排
    const k = mp.mass / 12;
    try expectVec(.{ 1 / (52 * k), 1 / (40 * k), 1 / (20 * k) }, r.inv_inertia_diagonal);
    // 本地逆惯量 R·D·R⁻¹ 还是按轴的：绕 x 转的逆惯量是 1/(52k)
    const ax = r.inertia_rotation.rotate(.{ 1, 0, 0 });
    try testing.expectApproxEqAbs(@as(f32, 1), @abs(ax[0]), 1e-5);

    const fixed = root.inverseMass(.{ .rotation_x = false, .rotation_y = false, .rotation_z = false }, mp);
    try expectVec(@splat(0), fixed.inv_inertia_diagonal);
    const no_move = root.inverseMass(.{ .translation_x = false, .translation_y = false, .translation_z = false }, mp);
    try testing.expectEqual(@as(f32, 0), no_move.inv_mass);

    // 给定质量、惯量按形状算再乘倍数
    const s: root.CreationSettings = .{ .shape = box, .override_mass_properties = .calculate_inertia, .mass_properties_override = .{ .mass = 12 }, .inertia_multiplier = 2 };
    const got = s.massProperties();
    try testing.expectApproxEqRel(@as(f32, 12), got.mass, 1e-6);
    try testing.expectApproxEqRel(@as(f32, 2 * 52), got.inertia.cols[0][0], 1e-5);
    try testing.expectEqual(@as(f32, 1), got.inertia.cols[3][3]);
}

test "物体：唤醒排在活动段末尾、入睡用最后一个填洞（和上游顺序一样），静态的不唤醒" {
    const box = try Shape.create(gpa, .{ .box = .{} });
    defer box.release();
    var b = try Bodies.init(gpa, 16);
    defer b.deinit();
    var ids: [6]BodyId = undefined;
    for (&ids, 0..) |*id, i| {
        id.* = try b.create(.{
            .shape = box,
            .motion_type = if (i == 5) .static else .dynamic,
            .motion_quality = if (i == 2) .linear_cast else .discrete,
            .linear_velocity = .{ 1, 0, 0 },
        }, TwoLayers{});
        b.setInBroadPhase(id.index, true);
    }
    b.activate(&ids);
    try testing.expectEqual(@as(u32, 5), b.num_active);
    try testing.expectEqual(@as(u32, 1), b.num_active_ccd);
    try testing.expect(!b.isActive(ids[5].index));

    // 上游：[0 1 2 3 4] 去掉 1 → [0 4 2 3]；再去掉 0 → [3 4 2]
    b.deactivate(&.{ids[1]});
    b.deactivate(&.{ids[0]});
    const want = [_]u32{ 3, 4, 2 };
    for (b.activeBodies(), want, 0..) |id, w, k| {
        try testing.expectEqual(w, id.index);
        try testing.expectEqual(@as(u32, @intCast(k)), b.activeIndex(id.index));
    }
    // 入睡的速度清零
    const m0 = b.rows.items(.motion)[ids[0].index];
    try expectVec(@splat(0), b.motions.items(.linear_velocity)[m0]);
    try testing.expectEqual(root.none, b.activeIndex(ids[0].index));

    // 重新唤醒的排在末尾；做连续碰撞检测的入睡 / 改质量时计数跟着变
    b.activate(&.{ids[1]});
    try testing.expectEqual(@as(u32, 3), b.activeIndex(ids[1].index));
    b.deactivate(&.{ids[2]});
    try testing.expectEqual(@as(u32, 0), b.num_active_ccd);
    b.setMotionQuality(ids[3].index, .linear_cast);
    try testing.expectEqual(@as(u32, 1), b.num_active_ccd);
    for (b.motions.items(.body), 0..) |id, m| try testing.expectEqual(@as(u32, @intCast(m)), b.rows.items(.motion)[id.index]);
}

test "物体：直接当宽相的物体视图用，找物体对和暴力算的一样（动对动只算一次、静对静不算）" {
    const box = try Shape.create(gpa, .{ .box = .{ .half_extent = @splat(1) } });
    defer box.release();
    const n = 200;
    var b = try Bodies.init(gpa, n);
    defer b.deinit();
    var prng = std.Random.DefaultPrng.init(9);
    const rnd = prng.random();
    var ids: [n]BodyId = undefined;
    for (&ids, 0..) |*id, i| {
        const pos: math.Vec3d = .{ rnd.float(f64) * 30, rnd.float(f64) * 30, rnd.float(f64) * 30 };
        const static = i % 3 == 0;
        id.* = try b.create(.{ .shape = box, .position = pos, .motion_type = if (static) .static else .dynamic, .object_layer = if (static) 0 else 1 }, TwoLayers{});
    }
    var bp: broadphase.BroadPhase = undefined;
    try bp.init(gpa, testing.io, n, 2);
    defer bp.deinit();
    var add = ids;
    const s = try bp.addBodiesPrepare(&b, &add);
    bp.addBodiesFinalize(&b, &add, s);
    b.activate(&ids);

    const Count = struct {
        n: usize = 0,
        pub fn addHit(c: *@This(), _: broadphase.BodyPair) void {
            c.n += 1;
        }
    };
    var count: Count = .{};
    // 宽相会按层重排传进去的数组，和上游一样先抄一份
    var buf: [n]BodyId = undefined;
    const active = buf[0..b.num_active];
    @memcpy(active, b.activeBodies());
    bp.findCollidingPairs(&b, active, 0, broadphase.layers.allow_all_pairs, broadphase.layers.allow_all_pairs, &count);
    var want: usize = 0;
    for (0..n) |i| for (i + 1..n) |j| {
        const si = b.rows.items(.motion_type)[i] == .static;
        const sj = b.rows.items(.motion_type)[j] == .static;
        if (si and sj) continue;
        if (b.worldBounds(@intCast(i)).overlaps(b.worldBounds(@intCast(j)))) want += 1;
    };
    try testing.expect(want > 20);
    try testing.expectEqual(want, count.n);

    b.deactivate(&ids);
    bp.removeBodies(&b, &add);
    for (0..n) |i| try testing.expect(!b.rows.items(.flags)[i].in_broad_phase);
}
