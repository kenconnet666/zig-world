//! 齿轮：渐开线直齿轮、和它啮合的齿条。
//!
//! 直齿轮（标准齿轮、变位系数 0，自己定的写法，公式同机械设计手册 / ISO 21771）：
//! 分度圆 r = m z / 2、基圆 rb = r cos α、齿顶圆 ra = r + m、齿根圆 rf = r - 1.25 m；分度圆上齿厚 = 齿槽 = π m / 2。
//! 齿廓：齿根圆弧 →（齿根圆在基圆里面时）径向线到基圆 → 渐开线 → 齿顶圆弧 → 另一侧渐开线 → 径向线 → 下一个齿根圆弧，
//! 绕轴逆时针一圈成外边界；有轴孔时加一个反向的圆当内边界；平面封住后沿轴拉伸。
//! 渐开线 I(t) = rb (cos t + t sin t, sin t - t cos t) 换成参数 u = t²（基圆处 dI/du = rb (cos t, sin t) / 2 不为 0，
//! 按 t 在基圆处导数是 0、三次曲线会尖），每个齿面分两段按 u 做 Hermite 三次贝塞尔：模数 1 时和真渐开线差不到 1 µm 量级（测试量）。
//! 齿条：基本齿廓（ISO 53）就是齿数无穷大的渐开线齿轮：齿面是斜率 tan α 的直线，节线到齿顶 m、到齿根 1.25 m，
//! 节线上齿厚 = 齿槽 = π m / 2；和同模数、同压力角的齿轮啮合时，齿轮转一弧度齿条走一个分度圆半径。
//! 没做的：齿根过渡圆角（现在齿根是尖角接圆弧）、少齿数的根切、变位、斜齿 / 锥齿。
const std = @import("std");
const math = @import("core").math;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const sweep = @import("../model/sweep.zig");
const builder = @import("../model/builder.zig");
const primitive = @import("../model/primitive.zig");
const profile = @import("profile.zig");
const base = geom.base;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const Model = sweep.Model;
const Edge = sweep.Edge;
const Wire = sweep.Wire;
const Solid = sweep.Solid;

pub const Error = sweep.Error || error{BadGear};

pub const Gear = struct {
    /// 端面的中心（齿宽从这里沿轴方向）和轴向（单位向量）
    center: Vec3 = .{ 0, 0, 0 },
    axis: Vec3 = .{ 0, 0, 1 },
    /// 模数（mm）、齿数、压力角（弧度）、齿宽、轴孔半径（0 是没有孔）
    module: f64,
    teeth: u32,
    pressure_angle: f64 = std.math.degreesToRadians(20.0),
    width: f64,
    bore: f64 = 0,

    pub fn pitchRadius(g: Gear) f64 {
        return g.module * @as(f64, @floatFromInt(g.teeth)) / 2;
    }
    pub fn baseRadius(g: Gear) f64 {
        return g.pitchRadius() * @cos(g.pressure_angle);
    }
    pub fn tipRadius(g: Gear) f64 {
        return g.pitchRadius() + g.module;
    }
    pub fn rootRadius(g: Gear) f64 {
        return g.pitchRadius() - 1.25 * g.module;
    }
};

/// 渐开线函数 inv(α) = tan α - α（用展开角 t 写：基圆上展开 t 的点的极角 = t - atan t）
fn involuteAngle(t: f64) f64 {
    return t - std.math.atan(t);
}

/// 齿上半径 radius 处的展开角
fn rollAngle(rb: f64, radius: f64) f64 {
    return @sqrt(@max(0, (radius / rb) * (radius / rb) - 1));
}

/// 每个齿面分几段三次贝塞尔
const flank_pieces = 4;

/// 一个齿的下侧齿面（齿的中线是 +x，极角从负往 0 走）：从半径 r0 到 r1 的渐开线分成 pieces 段，每段一个三次贝塞尔的 4 个控制点（平面坐标）
fn flank(g: Gear, r0: f64, r1: f64, comptime pieces: usize) [pieces][4]Vec2 {
    const rb = g.baseRadius();
    // 分度圆上半个齿厚对的角 + inv(α)：基圆上渐开线起点的极角（取负：下侧）
    const half = std.math.pi / (2 * @as(f64, @floatFromInt(g.teeth))) + involuteAngle(@tan(g.pressure_angle));
    const c = @cos(-half);
    const s = @sin(-half);
    const at = struct {
        fn point(rbb: f64, cc: f64, ss: f64, u: f64) Vec2 {
            const t = @sqrt(u);
            const p: Vec2 = .{ rbb * (@cos(t) + t * @sin(t)), rbb * (@sin(t) - t * @cos(t)) };
            return .{ cc * p[0] - ss * p[1], ss * p[0] + cc * p[1] };
        }
        fn der(rbb: f64, cc: f64, ss: f64, u: f64) Vec2 {
            const t = @sqrt(u);
            const d: Vec2 = .{ rbb * @cos(t) / 2, rbb * @sin(t) / 2 };
            return .{ cc * d[0] - ss * d[1], ss * d[0] + cc * d[1] };
        }
    };
    // 分段点按 t 均匀（基圆附近曲率趋于无穷、y ∝ (x - rb)^1.5：按 u 均匀分时第一段差到 1% 模数，实际量到）
    const t0 = rollAngle(rb, r0);
    const t1 = rollAngle(rb, r1);
    const dt = (t1 - t0) / pieces;
    var out: [pieces][4]Vec2 = undefined;
    for (&out, 0..) |*seg, i| {
        const ta = t0 + dt * @as(f64, @floatFromInt(i));
        const tb = ta + dt;
        const ua = ta * ta;
        const ub = tb * tb;
        const pa = at.point(rb, c, s, ua);
        const pb = at.point(rb, c, s, ub);
        const k: Vec2 = @splat((ub - ua) / 3);
        seg.* = .{ pa, pa + at.der(rb, c, s, ua) * k, pb - at.der(rb, c, s, ub) * k, pb };
    }
    return out;
}

/// 渐开线直齿轮的实体
pub fn spurGear(m: *Model, g: Gear) Error!Solid {
    if (g.teeth < 6 or !(g.module > 0) or !(g.width > 0)) return error.BadGear;
    if (g.bore >= g.rootRadius()) return error.BadGear;
    const gpa = m.gpa;
    var w = try outline(m, g, g.tipRadius(), g.rootRadius());
    defer w.deinit(gpa);
    const axis = math.normalize(g.axis);
    var hole: Wire = .empty;
    defer hole.deinit(gpa);
    if (g.bore > 0) hole = try primitive.circle(m, g.center + base.mulS(perpendicular(axis), g.bore), g.center, -axis, 2);
    const face = if (g.bore > 0) try builder.attachPlane(m, &.{ w.items, hole.items }) else try builder.attachPlane(m, &.{w.items});
    return builder.tsweep(m, face, base.mulS(axis, g.width));
}

/// 内齿轮（齿圈，行星齿轮用）：外面是半径 rim 的圆，里面一圈朝里的齿。分度圆、齿厚同外齿轮，齿顶圆 r - m（朝里）、齿根圆 r + 1.25 m。
/// 齿槽的形状就是同模数、同齿数外齿轮的齿（齿顶、齿根互换），所以里面的边界就用外齿轮的轮廓、齿顶圆取 r + 1.25 m、齿根圆取 r - m。
/// 不查和行星轮的齿顶干涉（齿数差小于 10 时会有，实际要变位或削齿顶）
pub fn internalGear(m: *Model, g: Gear, rim: f64) Error!Solid {
    const r = g.pitchRadius();
    if (g.teeth < 6 or !(g.module > 0) or !(g.width > 0) or !(rim > r + 1.5 * g.module)) return error.BadGear;
    const gpa = m.gpa;
    var w = try outline(m, g, r + 1.25 * g.module, r - g.module);
    defer w.deinit(gpa);
    var inner = try topo.wire.inverse(gpa, w.items);
    defer inner.deinit(gpa);
    const axis = math.normalize(g.axis);
    var outer = try primitive.circle(m, g.center + base.mulS(perpendicular(axis), rim), g.center, axis, 2);
    defer outer.deinit(gpa);
    const face = try builder.attachPlane(m, &.{ outer.items, inner.items });
    return builder.tsweep(m, face, base.mulS(axis, g.width));
}

/// 齿轮端面的外轮廓（绕轴逆时针）：齿顶圆 ra、齿根圆 rf（外齿轮用标准的；内齿轮把两个互换成 r + 1.25 m、r - m）
fn outline(m: *Model, g: Gear, ra: f64, rf: f64) Error!Wire {
    const rb = g.baseRadius();
    // 齿顶的半角：齿顶圆上渐开线的极角
    const top = flank(g, @max(rf, rb), ra, flank_pieces);
    if (!(top[flank_pieces - 1][3][1] < 0)) return error.BadGear; // 齿顶变尖（压力角太大 / 齿数太少）
    // 平面坐标 → 世界：端面上的两根轴和轴向
    const axis = math.normalize(g.axis);
    const x = perpendicular(axis);
    const y = math.cross(axis, x);
    const world = struct {
        fn of(c: Vec3, xx: Vec3, yy: Vec3, p: Vec2) Vec3 {
            return c + base.mulS(xx, p[0]) + base.mulS(yy, p[1]);
        }
    }.of;
    const z: usize = g.teeth;
    const gpa = m.gpa;
    var w: Wire = .empty;
    errdefer w.deinit(gpa);
    // 每个齿：下侧齿根点（第一个齿的留着，最后一个齿根圆弧连回去）
    var first: ?topo.VertexId = null;
    var prev: ?topo.VertexId = null;
    const rot = struct {
        fn of(p: Vec2, a: f64) Vec2 {
            return .{ @cos(a) * p[0] - @sin(a) * p[1], @sin(a) * p[0] + @cos(a) * p[1] };
        }
        fn mirror(p: Vec2) Vec2 {
            return .{ p[0], -p[1] };
        }
    };
    const pitch = std.math.tau / @as(f64, @floatFromInt(z));
    for (0..z) |k| {
        const phi = pitch * @as(f64, @floatFromInt(k));
        const start2 = top[0][0];
        // 齿根上的点：渐开线起点的极角、齿根圆半径
        const root_dir = start2 / @as(Vec2, @splat(math.length(Vec3{ start2[0], start2[1], 0 })));
        const root_lo = rot.of(root_dir * @as(Vec2, @splat(rf)), phi);
        const v_root = try m.addVertex(world(g.center, x, y, root_lo));
        if (prev) |pv| {
            // 上一个齿的齿根点到这个齿的齿根点：齿根圆弧（经过齿槽中线上的点）
            const mid = rot.of(.{ rf, 0 }, phi - pitch / 2);
            try w.append(gpa, try builder.circleArc(m, pv, v_root, .{ .transit = world(g.center, x, y, mid) }));
        } else first = v_root;
        var cur = v_root;
        // 齿根圆在基圆里面：径向线到渐开线起点
        if (rf < rb) {
            const v = try m.addVertex(world(g.center, x, y, rot.of(start2, phi)));
            try w.append(gpa, try builder.line(m, cur, v));
            cur = v;
        }
        // 下侧渐开线往上
        for (top) |seg| {
            const v = try m.addVertex(world(g.center, x, y, rot.of(seg[3], phi)));
            try w.append(gpa, try builder.bezier(m, cur, v, &.{ world(g.center, x, y, rot.of(seg[1], phi)), world(g.center, x, y, rot.of(seg[2], phi)) }));
            cur = v;
        }
        // 齿顶圆弧到上侧
        const tip_hi = rot.of(rot.mirror(top[flank_pieces - 1][3]), phi);
        const v_tip = try m.addVertex(world(g.center, x, y, tip_hi));
        try w.append(gpa, try builder.circleArc(m, cur, v_tip, .{ .transit = world(g.center, x, y, rot.of(.{ ra, 0 }, phi)) }));
        cur = v_tip;
        // 上侧渐开线往下（镜像，控制点倒过来）
        var i: usize = top.len;
        while (i > 0) {
            i -= 1;
            const seg = top[i];
            const v = try m.addVertex(world(g.center, x, y, rot.of(rot.mirror(seg[0]), phi)));
            try w.append(gpa, try builder.bezier(m, cur, v, &.{ world(g.center, x, y, rot.of(rot.mirror(seg[2]), phi)), world(g.center, x, y, rot.of(rot.mirror(seg[1]), phi)) }));
            cur = v;
        }
        if (rf < rb) {
            const v = try m.addVertex(world(g.center, x, y, rot.of(rot.mirror(root_dir * @as(Vec2, @splat(rf))), phi)));
            try w.append(gpa, try builder.line(m, cur, v));
            cur = v;
        }
        prev = cur;
    }
    // 最后一个齿根圆弧连回第一个齿
    try w.append(gpa, try builder.circleArc(m, prev.?, first.?, .{ .transit = world(g.center, x, y, rot.of(.{ rf, 0 }, -pitch / 2)) }));
    return w;
}

pub const Rack = struct {
    /// 节线的起点（在齿宽一侧的端面上）、长度方向、齿尖朝向；齿宽沿 direction × up
    origin: Vec3 = .{ 0, 0, 0 },
    direction: Vec3 = .{ 1, 0, 0 },
    up: Vec3 = .{ 0, 0, 1 },
    /// 模数、齿数、压力角（弧度）、齿宽、节线到底面的距离（大于齿根深 1.25 m）
    module: f64,
    teeth: u32,
    pressure_angle: f64 = std.math.degreesToRadians(20.0),
    width: f64,
    height: f64,

    /// 齿距 π m；齿条长 = 齿距 × 齿数
    pub fn pitch(r: Rack) f64 {
        return std.math.pi * r.module;
    }
};

/// 齿条的实体：端面轮廓（底边 + 一串梯形齿）沿齿宽拉伸
pub fn rack(m: *Model, r: Rack) Error!Solid {
    const mm = r.module;
    const tan = @tan(r.pressure_angle);
    // 节线上、齿顶、齿根处的半齿厚
    const half = std.math.pi * mm / 4;
    const top = half - mm * tan;
    const root = half + 1.25 * mm * tan;
    if (r.teeth < 1 or !(mm > 0) or !(r.width > 0) or !(r.height > 1.25 * mm) or !(top > 0) or !(2 * root < r.pitch())) return error.BadGear;
    const z = math.cross(r.direction, r.up);
    const f = profile.Frame.withX(r.origin, z, r.direction);
    const n: usize = r.teeth;
    const len = r.pitch() * @as(f64, @floatFromInt(n));
    var pts: std.ArrayList(Vec2) = .empty;
    defer pts.deinit(m.gpa);
    // 绕 z 逆时针：底边从左到右，再从右往左一个个齿
    try pts.appendSlice(m.gpa, &.{ .{ 0, -r.height }, .{ len, -r.height }, .{ len, -1.25 * mm } });
    var k = n;
    while (k > 0) {
        k -= 1;
        const c = r.pitch() * (@as(f64, @floatFromInt(k)) + 0.5);
        try pts.appendSlice(m.gpa, &.{ .{ c + root, -1.25 * mm }, .{ c + top, mm }, .{ c - top, mm }, .{ c - root, -1.25 * mm } });
    }
    try pts.append(m.gpa, .{ 0, -1.25 * mm });
    return profile.polygonPrism(m, f, pts.items, 0, r.width);
}

fn perpendicular(n: Vec3) Vec3 {
    const a = @abs(n);
    const e: Vec3 = if (a[0] < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    return math.normalize(math.cross(e, n));
}

// ─── 测试 ───

const testing = std.testing;

test "齿轮：齿面的贝塞尔贴着真渐开线（模数 1 差不到 1 µm），分度圆上齿厚 = π m / 2" {
    const g: Gear = .{ .module = 1, .teeth = 20, .width = 1 };
    const rb = g.baseRadius();
    const segs = flank(g, rb, g.tipRadius(), flank_pieces);
    const half = std.math.pi / 40.0 + involuteAngle(@tan(g.pressure_angle));
    var worst: f64 = 0;
    for (segs) |p| for (0..21) |i| {
        const s = @as(f64, @floatFromInt(i)) / 20;
        const q = p[0] * @as(Vec2, @splat((1 - s) * (1 - s) * (1 - s))) + p[1] * @as(Vec2, @splat(3 * s * (1 - s) * (1 - s))) + p[2] * @as(Vec2, @splat(3 * s * s * (1 - s))) + p[3] * @as(Vec2, @splat(s * s * s));
        // 这个半径上真渐开线的极角
        const r = @sqrt(q[0] * q[0] + q[1] * q[1]);
        const want = -half + involuteAngle(rollAngle(rb, r));
        worst = @max(worst, @abs(std.math.atan2(q[1], q[0]) - want) * r);
    };
    if (worst >= 1e-3) std.debug.print("齿面误差 {e}\n", .{worst});
    try testing.expect(worst < 1e-3);
    // 分度圆上：下侧齿面的极角 = -π / (2z)（齿厚的一半）
    const at_pitch = -half + involuteAngle(rollAngle(rb, g.pitchRadius()));
    try testing.expectApproxEqAbs(-std.math.pi / 40.0, at_pitch, 1e-12);
}

test "齿轮：20 齿、模数 2、齿宽 10、轴孔 5 的实体几何一致、网格封闭，面积在齿根圆和齿顶圆之间、接近分度圆面积" {
    const mesh = @import("../mesh/root.zig");
    const analyze = @import("../mesh/analyze.zig");
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const g: Gear = .{ .module = 2, .teeth = 20, .width = 10, .bore = 5 };
    var s = try spurGear(&m, g);
    defer s.deinit(testing.allocator);
    try testing.expect(try builder.shellIsGeometricConsistent(&m, s.shells.items[0].items));
    var sm = try mesh.tessellateSolid(&m, &s, 0.01, .exact);
    defer sm.deinit(testing.allocator);
    var vol: f64 = 0;
    for (sm.faces.items) |*fm| if (fm.*) |*f| {
        vol += analyze.signedVolume(.{ .vertices = f.positions.items, .triangles = f.triangles.items });
    };
    const hole = std.math.pi * 25.0 * 10;
    const area = (vol + hole) / 10;
    const pi = std.math.pi;
    try testing.expect(area > pi * g.rootRadius() * g.rootRadius() and area < pi * g.tipRadius() * g.tipRadius());
    try testing.expectApproxEqRel(pi * g.pitchRadius() * g.pitchRadius(), area, 0.03);
    // 齿数太少、齿顶变尖：报错
    try testing.expectError(error.BadGear, spurGear(&m, .{ .module = 1, .teeth = 4, .width = 1 }));
}

test "内齿轮：40 齿、模数 1、齿宽 5、外圆 26 的齿圈几何一致；体积 = 外圆柱 - 同参数外齿轮轮廓（齿顶 r + 1.25m、齿根 r - m）" {
    const mesh = @import("../mesh/root.zig");
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const g: Gear = .{ .module = 1, .teeth = 40, .width = 5 };
    var s = try internalGear(&m, g, 26);
    defer s.deinit(testing.allocator);
    try testing.expect(try builder.shellIsGeometricConsistent(&m, s.shells.items[0].items));
    const vol = (try mesh.tessellate.solidVolume(&m, &s, 0.005)) orelse return error.TestUnexpectedResult;
    // 齿槽占的面积在 π(r-m)² 和 π(r+1.25m)² 之间、接近分度圆面积
    const pi = std.math.pi;
    const cut = pi * 26 * 26 - vol / 5;
    try testing.expect(cut > pi * 19 * 19 and cut < pi * 21.25 * 21.25);
    try testing.expectApproxEqRel(pi * 20 * 20, cut, 0.03);
    try testing.expectError(error.BadGear, internalGear(&m, g, 21));
    // 行星示例的齿圈：模数 2、66 齿、外圆 80。里面的齿形孔比外圆的采样多边形面积大，原来贴平面的法向按所有环算、
    // 被孔压反，两个端面网格化成 0 个三角形（builder.fitPlane 改成只按外边界）
    var big = try internalGear(&m, .{ .module = 2, .teeth = 66, .width = 10 }, 80);
    defer big.deinit(testing.allocator);
    const bv = (try mesh.tessellate.solidVolume(&m, &big, 0.05)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(pi * (80 * 80 - 66 * 66) * 10, bv, 0.03);
}

test "齿条：体积 = 底座 + 齿数 × 梯形齿（齿高 2.25 m），实体几何一致；参数不对报错" {
    const mesh = @import("../mesh/root.zig");
    var m = Model.init(testing.allocator);
    defer m.deinit();
    const r: Rack = .{ .module = 2, .teeth = 10, .width = 8, .height = 6, .direction = .{ 0, 1, 0 }, .up = .{ 1, 0, 0 } };
    var s = try rack(&m, r);
    defer s.deinit(testing.allocator);
    try testing.expect(try builder.shellIsGeometricConsistent(&m, s.shells.items[0].items));
    const tan = @tan(r.pressure_angle);
    const top = std.math.pi / 2.0 - 2 * tan;
    const root = std.math.pi / 2.0 + 2.5 * tan;
    // 底座：长 × (高 - 齿根深)；每个齿：梯形 (上底 + 下底) / 2 × 齿高
    const area = r.pitch() * 10 * (6 - 2.5) + 10 * (top + root) * 4.5;
    const vol = (try mesh.tessellate.solidVolume(&m, &s, 0.01)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(area * 8, vol, 1e-9);
    try testing.expectError(error.BadGear, rack(&m, .{ .module = 2, .teeth = 3, .width = 1, .height = 2 }));
}
