//! 逆动力学：给定一个时刻各刚体的位置、速度、加速度（运动学算出来的），求每个关节传的力和力矩——电机选型、关节力矩报告用。
//! 做法（自己定的）：有电机的关节（lock）在当前姿势下锁死成固定关节，其余关节、关系、驱动照旧，支撑的刚体（着地的脚、
//! 固定的底座）焊在地面上；解 Jᵀ λ = M a + ω × I ω - F_重力（冗余时——双脚着地、空间里过约束的平面机构——取最小范数）。
//! 关节传给 b 的广义力 = 属于这个关节的那些行（关节自己的、驱动它的、关系里它那一侧的）的 J_bᵀ λ，
//! 再换成作用在关节原点的力（世界系）和力矩（a 侧配合坐标系的三根轴上的分量：沿 z 的是转动关节的电机力矩，x、y 是弯矩）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("core").math.solve;
const pose = @import("pose.zig");
const system = @import("system.zig");
const System = system.System;
const Vec3 = pose.Vec3;

/// 一个关节传给 b 的力（世界系，作用在关节原点）和力矩（a 侧配合坐标系的三根轴上的分量）
pub const Load = struct {
    force: [3]f64 = .{ 0, 0, 0 },
    moment: [3]f64 = .{ 0, 0, 0 },
    /// 沿关节轴（a 侧 z）的力：滑动关节、液压缸的推力
    axial_force: f64 = 0,

    /// 沿关节轴（a 侧 z）的力矩：转动关节的电机力矩
    pub fn axial(l: Load) f64 {
        return l.moment[2];
    }
    pub fn forceMagnitude(l: Load) f64 {
        return pose.len(l.force);
    }
    /// 力矩的大小（球关节、万向节的选型看它）
    pub fn momentMagnitude(l: Load) f64 {
        return pose.len(l.moment);
    }
};

/// 各刚体的加速度：质心的线加速度、角加速度（世界系）；速度用 s 里各刚体的 v、w
pub const Accel = struct { lin: [3]f64, ang: [3]f64 };

pub const Options = struct {
    /// 有电机的关节（锁死，传全部 6 个分量）；null 是都没有（只有驱动、关系传沿轴的力）
    lock: ?[]const bool = null,
    /// 焊在地面上的刚体
    support: []const u32 = &.{},
    /// 连续很多帧时传同一个：上一帧的分解接着用（见 Cache）
    cache: ?*Cache = null,
};

/// 跨帧复用的分解：相邻两帧的矩阵只差一点，用上一帧的分解做迭代修正（λ += 旧分解解出的修正量，
/// 残差用当前的 Jᵀ 算），几步内不收敛才重新分解。调试构建下每帧一次稠密 QR 要 40 ms（M7 机甲）
pub const Cache = struct {
    mn: ?nl.MinNorm = null,

    pub fn deinit(c: *Cache, gpa: Allocator) void {
        if (c.mn) |*f| f.deinit(gpa);
        c.mn = null;
    }
};

pub const Loads = struct {
    /// 每个关节一个（gpa 分配）
    loads: []Load,
    /// 没平衡掉的广义力占要的广义力的比例（|Jᵀλ - rhs| / |rhs|）：明显大于 0 是约束托不住这个运动
    /// （没有支撑、悬空的腿却在走），这时的载荷是最小二乘解、不可信
    imbalance: f64,

    pub fn deinit(l: *Loads, gpa: Allocator) void {
        gpa.free(l.loads);
    }
};

/// 时刻 t 各关节的载荷。s 的展开角要是当前的（begin / 求解之后）
pub fn jointLoads(gpa: Allocator, s: *const System, t: f64, accel: []const Accel, opt: Options) !Loads {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // 解的系统：同样的刚体、关系、驱动；有电机的关节换成在当前姿势下对齐的固定关节；支撑的刚体焊在地面上
    var tmp = System.init(a);
    try tmp.bodies.appendSlice(a, s.bodies.items);
    try tmp.relations.appendSlice(a, s.relations.items);
    try tmp.drivers.appendSlice(a, s.drivers.items);
    try tmp.angles.appendSlice(a, s.angles.items);
    try tmp.angle0.appendSlice(a, s.angle0.items);
    try tmp.disp0.appendSlice(a, s.disp0.items);
    for (s.joints.items, 0..) |j, ji| {
        var x = j;
        if (opt.lock) |l| if (l[ji] and j.kind != .fixed) {
            // b 侧坐标系换成「现在和 a 侧坐标系重合」：qb · rb' = qa · ra，原点同理（滑动、圆柱、平面、距离关节的原点不一定重合）
            const qa = if (j.a) |ai| s.bodies.items[ai].q else pose.identity;
            const pa: Vec3 = if (j.a) |ai| s.bodies.items[ai].p + pose.rotate(qa, j.frame_a.origin) else j.frame_a.origin;
            const b = s.bodies.items[j.b];
            x.kind = .fixed;
            x.frame_b = .{
                .origin = pose.rotate(pose.conj(b.q), pa - b.p),
                .rotation = pose.normalize(pose.mul(pose.conj(b.q), pose.mul(qa, j.frame_a.rotation))),
            };
        };
        try tmp.joints.append(a, x);
    }
    for (opt.support) |bi| {
        const b = s.bodies.items[bi];
        try tmp.joints.append(a, .{ .kind = .fixed, .a = null, .b = bi, .frame_a = .{ .origin = b.p, .rotation = b.q } });
    }
    const m = tmp.rowCount();
    const n = tmp.dofs();
    var jac = try nl.Matrix.init(a, m, n);
    const phi = try a.alloc(f64, m);
    tmp.eval(t, phi, &jac, null);
    // 右边：每个刚体要的合力 m (a - g)、合力矩 I α + ω × I ω
    const rhs = try a.alloc(f64, n);
    for (s.bodies.items, accel, 0..) |b, acc, i| {
        const iw = pose.worldInertia(b.q, b.inertia);
        const f = (@as(Vec3, acc.lin) - s.gravity) * pose.splat(b.mass);
        const tq = pose.mat3Mul(iw, acc.ang) + pose.cross(b.w, pose.mat3Mul(iw, b.w));
        rhs[6 * i ..][0..6].* = .{ f[0], f[1], f[2], tq[0], tq[1], tq[2] };
    }
    const jt = try jac.transpose(a);
    const lambda = try a.alloc(f64, m);
    const back = try a.alloc(f64, n);
    const resid = try a.alloc(f64, n);
    const dl = try a.alloc(f64, m);
    var want: f64 = 0;
    for (rhs) |y| want += y * y;
    // 残差 r = rhs - Jᵀλ 的平方和
    const missOf = struct {
        fn f(jtm: *const nl.Matrix, lam: []const f64, rh: []const f64, bk: []f64, rr: []f64) f64 {
            jtm.mulVec(lam, bk);
            var sum: f64 = 0;
            for (rr, rh, bk) |*x, y, z| {
                x.* = y - z;
                sum += x.* * x.*;
            }
            return sum;
        }
    }.f;
    var miss: f64 = 0;
    var done = false;
    // 先用上一帧的分解迭代修正
    if (opt.cache) |c| if (c.mn) |*old| if (old.rows() == n and old.cols() == m) {
        @memset(lambda, 0);
        @memcpy(resid, rhs);
        for (0..6) |_| {
            old.solve(resid, dl);
            for (lambda, dl) |*x, y| x.* += y;
            miss = missOf(&jt, lambda, rhs, back, resid);
            if (miss <= 1e-20 * want) {
                done = true;
                break;
            }
        }
    };
    if (!done) {
        var mn = try nl.MinNorm.init(gpa, jt, 1e-10);
        mn.solve(rhs, lambda);
        miss = missOf(&jt, lambda, rhs, back, resid);
        if (opt.cache) |c| {
            c.deinit(gpa);
            c.mn = mn;
        } else mn.deinit(gpa);
    }
    // 每个关节传给 b 的广义力：属于它的行的 λ × 雅可比在 b 那 6 列
    const gen = try a.alloc([6]f64, s.joints.items.len);
    @memset(gen, @splat(0));
    const add = struct {
        fn f(g: *[6]f64, jm: *const nl.Matrix, row: usize, body: u32, l: f64) void {
            for (0..6) |c| g[c] += l * jm.ptr(row, 6 * body + c).*;
        }
    }.f;
    var row: usize = 0;
    for (tmp.joints.items[0..s.joints.items.len], 0..) |j, ji| {
        for (0..j.kind.rows()) |k| add(&gen[ji], &jac, row + k, j.b, lambda[row + k]);
        row += j.kind.rows();
    }
    for (opt.support) |_| row += 6;
    for (tmp.relations.items) |r| {
        const j2 = if (r.kind == .screw) r.joint1 else r.joint2;
        add(&gen[j2], &jac, row, s.joints.items[j2].b, lambda[row]);
        // 输入那一侧（b 和输出的 b 是同一个刚体时分不开，算在输出上）
        if (j2 != r.joint1 and s.joints.items[r.joint1].b != s.joints.items[j2].b)
            add(&gen[r.joint1], &jac, row, s.joints.items[r.joint1].b, lambda[row]);
        row += 1;
    }
    for (tmp.drivers.items) |d| {
        add(&gen[d.joint], &jac, row, s.joints.items[d.joint].b, lambda[row]);
        row += 1;
    }
    // 换到关节原点：力矩 M_o = τ - (o - p_b) × F，再分解到 a 侧坐标系的轴上
    const out = try gpa.alloc(Load, s.joints.items.len);
    for (out, s.joints.items, gen) |*l, j, g| {
        const b = s.bodies.items[j.b];
        const f: Vec3 = .{ g[0], g[1], g[2] };
        const r = pose.rotate(b.q, j.frame_b.origin);
        const mo = Vec3{ g[3], g[4], g[5] } - pose.cross(r, f);
        const qa = if (j.a) |ai| s.bodies.items[ai].q else pose.identity;
        const to_local = pose.conj(pose.mul(qa, j.frame_a.rotation));
        const ml = pose.rotate(to_local, mo);
        l.* = .{ .force = f, .moment = ml, .axial_force = pose.rotate(to_local, f)[2] };
    }
    return .{ .loads = out, .imbalance = if (want > 0) @sqrt(miss / want) else 0 };
}

const testing = std.testing;

test "逆动力学：水平伸出的杆（电机关节）静止时关节力矩 = m g L/2、力 = m g，加速转动时多 I_关节 α；改成驱动出力矩一样" {
    var s = System.init(testing.allocator);
    defer s.deinit();
    const l: f64 = 2;
    const mass: f64 = 3;
    const rod = try s.addBody(.{ .mass = mass, .p = .{ l / 2, 0, 0 }, .inertia = .{ .{ 1e-3, 0, 0 }, .{ 0, mass * l * l / 12.0, 0 }, .{ 0, 0, 1e-3 } } });
    _ = try s.addJoint(.{ .kind = .revolute, .a = null, .b = rod, .frame_a = .at(.{ 0, 0, 0 }, .{ 0, 1, 0 }), .frame_b = .at(.{ -l / 2, 0, 0 }, .{ 0, 1, 0 }) });
    try s.begin();
    const lock = [_]bool{true};
    const still = [_]Accel{.{ .lin = .{ 0, 0, 0 }, .ang = .{ 0, 0, 0 } }};
    var r0 = try jointLoads(testing.allocator, &s, 0, &still, .{ .lock = &lock });
    defer r0.deinit(testing.allocator);
    const loads = r0.loads;
    try testing.expect(r0.imbalance < 1e-9);
    // 关节轴 +y：重力矩绕 +y 是 +m g L/2（往下拉），关节给杆的力矩反向
    try testing.expectApproxEqAbs(-mass * 9.81 * l / 2, loads[0].axial(), 1e-9);
    try testing.expectApproxEqAbs(mass * 9.81, loads[0].force[2], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0), loads[0].moment[0], 1e-9);
    // 绕 +y 以 α 加速转（x 往 -z 转，质心加速度 (0, 0, -α L/2)）：力矩多 I_关节 α
    const alpha = 2.0;
    const acc = [_]Accel{.{ .lin = .{ 0, 0, -alpha * l / 2 }, .ang = .{ 0, alpha, 0 } }};
    const i_joint = mass * l * l / 3.0;
    var r1 = try jointLoads(testing.allocator, &s, 0, &acc, .{ .lock = &lock });
    defer r1.deinit(testing.allocator);
    const moving = r1.loads;
    // 没有电机也没有驱动：关节托不住静止的杆，报不平衡
    var free = try jointLoads(testing.allocator, &s, 0, &still, .{});
    defer free.deinit(testing.allocator);
    try testing.expect(free.imbalance > 0.1);
    try testing.expectApproxEqAbs(i_joint * alpha - mass * 9.81 * l / 2, moving[0].axial(), 1e-6);
    // 不锁、改成驱动：驱动那一行传沿轴的力矩，结果一样
    try s.addDriver(.{ .joint = 0, .coordinate = .angle, .motion = .{ .value = 0 } });
    var r2 = try jointLoads(testing.allocator, &s, 0, &acc, .{});
    defer r2.deinit(testing.allocator);
    const driven = r2.loads;
    try testing.expectApproxEqAbs(moving[0].axial(), driven[0].axial(), 1e-6);
    try testing.expectApproxEqAbs(moving[0].force[2], driven[0].force[2], 1e-6);
}
