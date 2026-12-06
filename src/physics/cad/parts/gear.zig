//! 齿轮：渐开线直齿轮、和它啮合的齿条。
//!
//! 直齿轮（标准齿轮、变位系数 0，自己定的写法，公式同机械设计手册 / ISO 21771）：
//! 分度圆 r = m z / 2、基圆 rb = r cos α、齿顶圆 ra = r + m、齿根圆 rf = r - 1.25 m；分度圆上齿厚 = 齿槽 = π m / 2。
//! 齿廓：齿根圆弧 → 齿根过渡曲线 → 渐开线 → 齿顶圆弧 → 另一侧渐开线 → 过渡曲线 → 下一个齿根圆弧，
//! 绕轴逆时针一圈成外边界；有轴孔时加一个反向的圆当内边界；平面封住后沿轴拉伸。
//! 齿根过渡曲线按齿条刀具展成（generatedSide）：刀尖圆角 ρ = 0.38 m（ISO 53 A 型）的圆心随滚动画出摆线，
//! 接触点的公法线必过节点（Willis），所以接触点有闭式；过渡曲线在切点处和渐开线相切地接上。齿数少时切点落到基圆里面，
//! 过渡曲线切进渐开线下段：取两者的交点做接缝，就是根切（不另写规则）。内齿轮是插齿刀加工的，还是径向线接渐开线。
//! 渐开线 I(t) = rb (cos t + t sin t, sin t - t cos t) 换成参数 u = t²（基圆处 dI/du = rb (cos t, sin t) / 2 不为 0，
//! 按 t 在基圆处导数是 0、三次曲线会尖），每个齿面分两段按 u 做 Hermite 三次贝塞尔：模数 1 时和真渐开线差不到 1 µm 量级（测试量）。
//! 齿条：基本齿廓（ISO 53）就是齿数无穷大的渐开线齿轮：齿面是斜率 tan α 的直线，节线到齿顶 m、到齿根 1.25 m，
//! 节线上齿厚 = 齿槽 = π m / 2；和同模数、同压力角的齿轮啮合时，齿轮转一弧度齿条走一个分度圆半径。
//! 没做的：变位、斜齿 / 锥齿、内齿轮的齿根圆角。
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

/// 齿条刀具的刀尖圆角半径 / 模数（ISO 53 A 型基本齿廓 ρ_fP = 0.38 m）
const tip_round = 0.38;

/// 齿条刀具展成的齿根过渡曲线（齿的中线 +x、下侧）：θ 是展成时齿轮转过的角，[theta_s, theta_e] 从接触在刀尖（落在齿根圆上）
/// 到接触在刀尖圆角和侧边的切点。point 给齿轮坐标里的点
const Fillet = struct {
    g: Gear,
    rho: f64,
    xc: f64,
    yc: f64,
    theta_s: f64,
    theta_e: f64,

    fn of(g: Gear, rf: f64) Fillet {
        const r = g.pitchRadius();
        const m = g.module;
        const a = g.pressure_angle;
        // 齿槽中线朝 +x 的坐标里：刀齿的齿顶在 x = rf，上侧边 y = tanα x + k
        const k = std.math.pi * m / 4 - r * @tan(a);
        var rho = tip_round * m;
        // 两个刀尖圆角在中线处碰上：缩到正好相切（全圆弧齿根）
        const full = (@tan(a) * rf + k) / (1 / @cos(a) - @tan(a));
        rho = @min(rho, full);
        const xc = rf + rho;
        const yc = @max(0, @tan(a) * xc + k - rho / @cos(a));
        return .{ .g = g, .rho = rho, .xc = xc, .yc = yc, .theta_s = -yc / r, .theta_e = ((r - xc) / @tan(a) - yc) / r };
    }

    /// 展成到 θ 时的接触点（齿的中线 +x 的坐标）：圆心 c = (xc, yc + rθ)，公法线过节点 I = (r, 0)，接触点 c + ρ (c − I)/|c − I|，
    /// 再转到齿轮坐标（转 −θ）、从齿槽坐标换到齿坐标（再转 −π/z）
    fn point(f: Fillet, theta: f64) Vec2 {
        const r = f.g.pitchRadius();
        const c: Vec2 = .{ f.xc, f.yc + r * theta };
        const d = c - Vec2{ r, 0 };
        const e = c + d * @as(Vec2, @splat(f.rho / @sqrt(d[0] * d[0] + d[1] * d[1])));
        const ang = -theta - std.math.pi / @as(f64, @floatFromInt(f.g.teeth));
        return .{ @cos(ang) * e[0] - @sin(ang) * e[1], @sin(ang) * e[0] + @cos(ang) * e[1] };
    }
};

/// 过渡曲线分几段三次贝塞尔
const fillet_pieces = 6;

/// 一侧齿廓的一段（齿的中线 +x、下侧，从齿根往齿顶）
const Seg = union(enum) { line: [2]Vec2, bezier: [4]Vec2 };

/// 一侧齿廓：几段直线 / 贝塞尔，首尾相接
const Side = struct {
    segs: [fillet_pieces + flank_pieces + 1]Seg = undefined,
    len: usize = 0,

    fn add(s: *Side, x: Seg) void {
        s.segs[s.len] = x;
        s.len += 1;
    }
    fn items(s: *const Side) []const Seg {
        return s.segs[0..s.len];
    }
    fn start(s: *const Side) Vec2 {
        return switch (s.segs[0]) {
            .line => |l| l[0],
            .bezier => |b| b[0],
        };
    }
};

/// 外齿轮的一侧齿廓（齿条刀具展成）：过渡曲线 + 渐开线。基圆以上过渡曲线在渐开线里面（离齿中线更近）就是根切，
/// 接缝取过渡曲线穿回渐开线的点；没有根切时在过渡曲线的终点（刀尖圆角和侧边的切点）相切地接上
fn generatedSide(g: Gear, ra: f64) Side {
    const rb = g.baseRadius();
    const f = Fillet.of(g, g.rootRadius());
    const half = std.math.pi / (2 * @as(f64, @floatFromInt(g.teeth))) + involuteAngle(@tan(g.pressure_angle));
    // 过渡曲线上 θ 处的点在渐开线的哪一侧：正的是比渐开线离齿中线更近（切进了齿里），基圆里面没有渐开线
    const Gap = struct {
        fn of(ff: Fillet, rbb: f64, hh: f64, theta: f64) ?f64 {
            const p = ff.point(theta);
            const rr = @sqrt(p[0] * p[0] + p[1] * p[1]);
            if (rr < rbb) return null;
            return std.math.atan2(p[1], p[0]) - (-hh + involuteAngle(rollAngle(rbb, rr)));
        }
    };
    var theta_end = f.theta_e;
    const samples = 200;
    var prev: ?struct { t: f64, d: f64 } = null;
    for (0..samples + 1) |i| {
        const t = f.theta_s + (f.theta_e - f.theta_s) * @as(f64, @floatFromInt(i)) / samples;
        const d = Gap.of(f, rb, half, t) orelse continue;
        if (prev) |pv| if (pv.d > 0 and d <= 0) {
            // 根切：二分找穿回渐开线的点
            var lo = pv.t;
            var hi = t;
            for (0..60) |_| {
                const mid = (lo + hi) / 2;
                if ((Gap.of(f, rb, half, mid) orelse 1) > 0) lo = mid else hi = mid;
            }
            theta_end = hi;
            break;
        };
        prev = .{ .t = t, .d = d };
    }
    var side: Side = .{};
    // 过渡曲线：按 θ 均匀分段，每段用两头的点和切向（数值导数）做 Hermite 三次贝塞尔
    const dt = (theta_end - f.theta_s) / fillet_pieces;
    const h = dt * 1e-4;
    for (0..fillet_pieces) |i| {
        const ta = f.theta_s + dt * @as(f64, @floatFromInt(i));
        const tb = ta + dt;
        const pa = f.point(ta);
        const pb = f.point(tb);
        const da = (f.point(ta + h) - f.point(ta - h)) / @as(Vec2, @splat(2 * h));
        const db = (f.point(tb + h) - f.point(tb - h)) / @as(Vec2, @splat(2 * h));
        const k: Vec2 = @splat(dt / 3);
        side.add(.{ .bezier = .{ pa, pa + da * k, pb - db * k, pb } });
    }
    // 渐开线从接缝的半径到齿顶
    const join = f.point(theta_end);
    for (flank(g, @max(rb, @sqrt(join[0] * join[0] + join[1] * join[1])), ra, flank_pieces)) |seg| side.add(.{ .bezier = seg });
    // 接缝处两段首尾对齐（数值误差）
    switch (side.segs[fillet_pieces]) {
        .bezier => |*b| {
            const shift = join - b[0];
            b[0] = join;
            b[1] += shift;
        },
        .line => {},
    }
    return side;
}

/// 内齿轮的一侧齿廓（不展成）：齿根圆在基圆里面时径向线到基圆，再渐开线
fn plainSide(g: Gear, ra: f64, rf: f64) Side {
    const rb = g.baseRadius();
    const top = flank(g, @max(rf, rb), ra, flank_pieces);
    var side: Side = .{};
    const start = top[0][0];
    if (rf < rb) side.add(.{ .line = .{ start * @as(Vec2, @splat(rf / @sqrt(start[0] * start[0] + start[1] * start[1]))), start } });
    for (top) |seg| side.add(.{ .bezier = seg });
    return side;
}

/// 渐开线直齿轮的实体
pub fn spurGear(m: *Model, g: Gear) Error!Solid {
    if (g.teeth < 6 or !(g.module > 0) or !(g.width > 0)) return error.BadGear;
    if (g.bore >= g.rootRadius()) return error.BadGear;
    const gpa = m.gpa;
    var w = try outline(m, g, g.tipRadius(), g.rootRadius(), generatedSide(g, g.tipRadius()));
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
    var w = try outline(m, g, r + 1.25 * g.module, r - g.module, plainSide(g, r + 1.25 * g.module, r - g.module));
    defer w.deinit(gpa);
    var inner = try topo.wire.inverse(gpa, w.items);
    defer inner.deinit(gpa);
    const axis = math.normalize(g.axis);
    var outer = try primitive.circle(m, g.center + base.mulS(perpendicular(axis), rim), g.center, axis, 2);
    defer outer.deinit(gpa);
    const face = try builder.attachPlane(m, &.{ outer.items, inner.items });
    return builder.tsweep(m, face, base.mulS(axis, g.width));
}

/// 齿轮端面的外轮廓（绕轴逆时针）：齿顶圆 ra、齿根圆 rf（外齿轮用标准的；内齿轮把两个互换成 r + 1.25 m、r - m），
/// side 是一个齿的下侧齿廓（从齿根圆到齿顶圆），上侧是它的镜像
fn outline(m: *Model, g: Gear, ra: f64, rf: f64, side: Side) Error!Wire {
    const segs = side.items();
    const tip_lo = switch (segs[segs.len - 1]) {
        .line => |l| l[1],
        .bezier => |b| b[3],
    };
    if (!(tip_lo[1] < 0)) return error.BadGear; // 齿顶变尖（压力角太大 / 齿数太少）
    // 平面坐标 → 世界：端面上的两根轴和轴向
    const axis = math.normalize(g.axis);
    const x = perpendicular(axis);
    const y = math.cross(axis, x);
    const z: usize = g.teeth;
    const gpa = m.gpa;
    var w: Wire = .empty;
    errdefer w.deinit(gpa);
    // 每个齿：下侧齿根点（第一个齿的留着，最后一个齿根圆弧连回去）
    var first: ?topo.VertexId = null;
    var prev: ?topo.VertexId = null;
    const pitch = std.math.tau / @as(f64, @floatFromInt(z));
    const root_lo = side.start();
    // 两侧的齿廓在齿槽中线上碰在一起（全圆弧齿根）：没有齿根圆弧，共用一个点
    const shared_root = @abs(std.math.atan2(root_lo[1], root_lo[0]) + pitch / 2) < 1e-9;
    for (0..z) |k| {
        const phi = pitch * @as(f64, @floatFromInt(k));
        // 齿根上的点：下侧齿廓的起点；上一个齿的上侧终点到这里是齿根圆弧（经过齿槽中线上的点）
        const v_root = if (shared_root and prev != null) prev.? else try m.addVertex(toWorld(g.center, x, y, root_lo, phi, false));
        if (prev) |pv| {
            if (!shared_root) {
                const mid = rot.of(.{ rf, 0 }, phi - pitch / 2);
                try w.append(gpa, try builder.circleArc(m, pv, v_root, .{ .transit = world(g.center, x, y, mid) }));
            }
        } else first = v_root;
        var cur = v_root;
        // 下侧往上
        for (segs) |seg| cur = try addSeg(m, &w, cur, seg, g.center, x, y, phi, false, null);
        // 齿顶圆弧到上侧
        const v_tip = try m.addVertex(toWorld(g.center, x, y, tip_lo, phi, true));
        try w.append(gpa, try builder.circleArc(m, cur, v_tip, .{ .transit = world(g.center, x, y, rot.of(.{ ra, 0 }, phi)) }));
        cur = v_tip;
        // 上侧往下（镜像，倒着走）
        var i: usize = segs.len;
        while (i > 0) {
            i -= 1;
            // 全圆弧齿根时最后一个齿的最后一段直接接回第一个齿的齿根点
            const end: ?topo.VertexId = if (shared_root and k + 1 == z and i == 0) first else null;
            cur = try addSeg(m, &w, cur, segs[i], g.center, x, y, phi, true, end);
        }
        prev = cur;
    }
    // 最后一个齿的齿根圆弧连回第一个齿
    if (!shared_root) try w.append(gpa, try builder.circleArc(m, prev.?, first.?, .{ .transit = world(g.center, x, y, rot.of(.{ rf, 0 }, -pitch / 2)) }));
    return w;
}

/// 齿廓平面坐标的点转到第 a 角的齿上（mir：上侧，先镜像）、换到世界
fn toWorld(c: Vec3, x: Vec3, y: Vec3, p: Vec2, a: f64, mir: bool) Vec3 {
    return world(c, x, y, rot.of(if (mir) rot.mirror(p) else p, a));
}

const rot = struct {
    fn of(p: Vec2, a: f64) Vec2 {
        return .{ @cos(a) * p[0] - @sin(a) * p[1], @sin(a) * p[0] + @cos(a) * p[1] };
    }
    fn mirror(p: Vec2) Vec2 {
        return .{ p[0], -p[1] };
    }
};

fn world(c: Vec3, xx: Vec3, yy: Vec3, p: Vec2) Vec3 {
    return c + base.mulS(xx, p[0]) + base.mulS(yy, p[1]);
}

/// 把齿廓的一段转到第 phi 角的齿上（mir：上侧，镜像、倒着走）、接在 cur 后面，返回新的终点（end 给了就用现成的点）
fn addSeg(m: *Model, w: *Wire, cur: topo.VertexId, seg: Seg, c: Vec3, x: Vec3, y: Vec3, phi: f64, mir: bool, end: ?topo.VertexId) Error!topo.VertexId {
    switch (seg) {
        .line => |l| {
            const v = end orelse try m.addVertex(toWorld(c, x, y, if (mir) l[0] else l[1], phi, mir));
            try w.append(m.gpa, try builder.line(m, cur, v));
            return v;
        },
        .bezier => |b| {
            const p_end = if (mir) b[0] else b[3];
            const c1 = if (mir) b[2] else b[1];
            const c2 = if (mir) b[1] else b[2];
            const v = end orelse try m.addVertex(toWorld(c, x, y, p_end, phi, mir));
            try w.append(m.gpa, try builder.bezier(m, cur, v, &.{ toWorld(c, x, y, c1, phi, mir), toWorld(c, x, y, c2, phi, mir) }));
            return v;
        },
    }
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

fn bezierAt(b: [4]Vec2, s: f64) Vec2 {
    const k = struct {
        fn f(x: f64) Vec2 {
            return @splat(x);
        }
    }.f;
    return b[0] * k((1 - s) * (1 - s) * (1 - s)) + b[1] * k(3 * s * (1 - s) * (1 - s)) + b[2] * k(3 * s * s * (1 - s)) + b[3] * k(s * s * s);
}

test "齿轮的齿根过渡曲线：40 齿没有根切——从齿根圆起、在切点和渐开线相切地接上；10 齿根切——基圆稍上的齿比渐开线薄" {
    {
        const g: Gear = .{ .module = 2, .teeth = 40, .width = 1 };
        const side = generatedSide(g, g.tipRadius());
        const s0 = side.start();
        try testing.expectApproxEqAbs(g.rootRadius(), @sqrt(s0[0] * s0[0] + s0[1] * s0[1]), 1e-9);
        // 接缝：过渡曲线最后一段的终切向和渐开线第一段的起切向夹角不到 0.5°
        const a = side.segs[fillet_pieces - 1].bezier;
        const b = side.segs[fillet_pieces].bezier;
        const ta = a[3] - a[2];
        const tb = b[1] - b[0];
        const cosang = (ta[0] * tb[0] + ta[1] * tb[1]) / @sqrt((ta[0] * ta[0] + ta[1] * ta[1]) * (tb[0] * tb[0] + tb[1] * tb[1]));
        try testing.expect(cosang > @cos(std.math.degreesToRadians(0.5)));
        try testing.expect(@sqrt((a[3] - b[0])[0] * (a[3] - b[0])[0] + (a[3] - b[0])[1] * (a[3] - b[0])[1]) < 1e-9);
        // 过渡曲线的贝塞尔贴着展成出的曲线：每段中点和真曲线上最近的采样点差不到 1 µm
        const f = Fillet.of(g, g.rootRadius());
        var worst: f64 = 0;
        for (side.segs[0..fillet_pieces]) |seg| {
            const q = bezierAt(seg.bezier, 0.5);
            var best = std.math.inf(f64);
            for (0..4001) |i| {
                const p = f.point(f.theta_s + (f.theta_e - f.theta_s) * @as(f64, @floatFromInt(i)) / 4000);
                best = @min(best, @sqrt((p[0] - q[0]) * (p[0] - q[0]) + (p[1] - q[1]) * (p[1] - q[1])));
            }
            worst = @max(worst, best);
        }
        try testing.expect(worst < 1e-3);
    }
    {
        // 10 齿：基圆以上 0.01 m 处，齿廓的极角比渐开线离齿中线更近（根切吃掉一点齿厚）
        const g: Gear = .{ .module = 1, .teeth = 10, .width = 1 };
        const side = generatedSide(g, g.tipRadius());
        const rb = g.baseRadius();
        const target = rb + 0.005;
        const half = std.math.pi / 20.0 + involuteAngle(@tan(g.pressure_angle));
        var found = false;
        for (side.segs[0..fillet_pieces]) |seg| for (0..2001) |i| {
            const p = bezierAt(seg.bezier, @as(f64, @floatFromInt(i)) / 2000);
            const rr = @sqrt(p[0] * p[0] + p[1] * p[1]);
            if (@abs(rr - target) > 2e-4) continue;
            try testing.expect(std.math.atan2(p[1], p[0]) > -half + involuteAngle(rollAngle(rb, rr)));
            found = true;
        };
        try testing.expect(found);
    }
}

test "齿轮：8、17、60 齿的实体几何一致、网格封闭、体积接近分度圆柱（少齿数根切、多齿数齿根圆在基圆外面）" {
    const mesh = @import("../mesh/root.zig");
    for ([_]u32{ 8, 17, 60 }) |z| {
        var m = Model.init(testing.allocator);
        defer m.deinit();
        var s = try spurGear(&m, .{ .module = 1, .teeth = z, .width = 2 });
        defer s.deinit(testing.allocator);
        try testing.expect(try builder.shellIsGeometricConsistent(&m, s.shells.items[0].items));
        const vol = (try mesh.tessellate.solidVolume(&m, &s, 0.03)) orelse return error.TestUnexpectedResult;
        const r = @as(f64, @floatFromInt(z)) / 2;
        try testing.expectApproxEqRel(std.math.pi * r * r * 2, vol, 0.08);
    }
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
