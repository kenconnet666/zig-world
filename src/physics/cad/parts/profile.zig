//! 标准件共用的造形步骤：局部坐标系、直线 / 圆弧连成的轮廓环、拉伸（带孔）、绕轴一圈（闭合轮廓 / 两头在轴上的开轮廓）、
//! 几个实体拼成一个多块的实体。轮廓都在世界坐标里给（用 Frame 换算），这里不管参数的含义。
const std = @import("std");
const math = @import("core").math;
const topo = @import("../topo/root.zig");
const sweep = @import("../model/sweep.zig");
const builder = @import("../model/builder.zig");
const primitive = @import("../model/primitive.zig");
const base = @import("../geom/root.zig").base;
const Vec2 = @Vector(2, f64);
const Vec3 = @Vector(3, f64);
const Model = sweep.Model;
const Edge = sweep.Edge;
const Wire = sweep.Wire;
const Solid = sweep.Solid;
pub const Error = sweep.Error;

/// 局部坐标系：原点和三根正交的单位轴（z 是件的轴向 / 拉伸方向）
pub const Frame = struct {
    origin: Vec3,
    x: Vec3,
    y: Vec3,
    z: Vec3,

    /// z 沿 axis，x 任取一根垂直的
    pub fn init(origin: Vec3, axis: Vec3) Frame {
        const z = math.normalize(axis);
        const a = @abs(z);
        const e: Vec3 = if (a[0] < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
        return withX(origin, axis, math.cross(z, math.cross(e, z)));
    }

    /// z 沿 axis，x 取 x_hint 垂直于 z 的部分
    pub fn withX(origin: Vec3, axis: Vec3, x_hint: Vec3) Frame {
        const z = math.normalize(axis);
        const x = math.normalize(x_hint - base.mulS(z, @reduce(.Add, x_hint * z)));
        return .{ .origin = origin, .x = x, .y = math.cross(z, x), .z = z };
    }

    /// xy 平面上的点（平移 h 到 z 方向）
    pub fn at(f: Frame, p: Vec2, h: f64) Vec3 {
        return f.origin + base.mulS(f.x, p[0]) + base.mulS(f.y, p[1]) + base.mulS(f.z, h);
    }

    /// 过轴的半平面（x 一侧）上半径 r、轴向高 h 的点：旋转件的轮廓写在这里
    pub fn rz(f: Frame, r: f64, h: f64) Vec3 {
        return f.origin + base.mulS(f.x, r) + base.mulS(f.z, h);
    }
};

/// 轮廓的一段：到 to 的直线，或经过 via 的圆弧
pub const Seg = struct { to: Vec3, via: ?Vec3 = null };

/// 从 start 起一串段连成的线；最后一段回到 start 时闭合（共用起点）
pub fn wire(m: *Model, start: Vec3, segs: []const Seg) Error!Wire {
    const gpa = m.gpa;
    var w: Wire = .empty;
    errdefer w.deinit(gpa);
    const first = try m.addVertex(start);
    var cur = first;
    for (segs, 0..) |s, i| {
        const closes = i + 1 == segs.len and base.soSmall(s.to - start);
        const next = if (closes) first else try m.addVertex(s.to);
        try w.append(gpa, if (s.via) |q| try builder.circleArc(m, cur, next, .{ .transit = q }) else try builder.line(m, cur, next));
        cur = next;
    }
    return w;
}

/// 圆孔的环（绕 axis 顺时针，给 attachPlane 当内边界）
pub fn hole(m: *Model, f: Frame, center: Vec2, radius: f64, h: f64) Error!Wire {
    const c = f.at(center, h);
    return primitive.circle(m, c + base.mulS(f.x, radius), c, -f.z, 2);
}

/// 外边界和孔封成平面，沿 f.z 拉伸 height（孔的绕向和外边界相反）
pub fn prism(m: *Model, f: Frame, outer: []const Edge, holes: []const Wire, height: f64) Error!Solid {
    var loops: [9][]const Edge = undefined;
    std.debug.assert(holes.len < loops.len);
    loops[0] = outer;
    for (holes, 1..) |h, i| loops[i] = h.items;
    const face = try builder.attachPlane(m, loops[0 .. holes.len + 1]);
    const dir = base.mulS(f.z, height);
    return builder.tsweep(m, try facing(m, face, dir), dir);
}

/// 平面面片的法向和 dir 同侧时原样、反侧时反过来：扫掠的方向和面的法向同侧，得到的实体才朝外
/// （这样轮廓的绕向不用调用方管）
pub fn facing(m: *Model, face: topo.Face, dir: Vec3) Error!topo.Face {
    var s = try m.orientedSurface(face);
    defer s.deinit(m.gpa);
    return if (@reduce(.Add, s.normal(0, 0) * dir) < 0) face.inverse() else face;
}

/// xy 平面上的多边形（逆时针）拉伸
pub fn polygonPrism(m: *Model, f: Frame, pts: []const Vec2, h0: f64, height: f64) Error!Solid {
    const segs = try m.gpa.alloc(Seg, pts.len);
    defer m.gpa.free(segs);
    for (pts[1..], 0..) |p, i| segs[i] = .{ .to = f.at(p, h0) };
    segs[pts.len - 1] = .{ .to = f.at(pts[0], h0) };
    var w = try wire(m, f.at(pts[0], h0), segs);
    defer w.deinit(m.gpa);
    return prism(m, f, w.items, &.{}, height);
}

/// 过轴半平面（x 一侧）上不碰轴的闭合轮廓绕 f.z 转一圈（环形件：轴承圈），绕向不限
pub fn ring(m: *Model, f: Frame, outer: []const Edge) Error!Solid {
    const face = try builder.attachPlane(m, &.{outer});
    // x 轴上的点绕 z 转时朝 +y 走
    return builder.rsweep(m, try facing(m, face, f.y), f.origin, f.z, std.math.tau, 4);
}

/// 过轴半平面上两头都在轴上的开轮廓绕 f.z 转一圈（实心的回转件：缸筒、活塞杆）。
/// 轮廓不能有贴在轴上的段；从哪头走都行（从轴上高的一头往低的一头走时壳朝外，反了就先倒过来）
pub fn solidOfRevolution(m: *Model, f: Frame, profile: []const Edge) Error!Solid {
    const h0 = @reduce(.Add, (m.point(m.front(profile[0])).* - f.origin) * f.z);
    const h1 = @reduce(.Add, (m.point(m.back(profile[profile.len - 1])).* - f.origin) * f.z);
    var rev: Wire = .empty;
    defer rev.deinit(m.gpa);
    if (h0 < h1) rev = try topo.wire.inverse(m.gpa, profile);
    var sh = try builder.cone(m, if (h0 < h1) rev.items else profile, f.z, std.math.tau, 4);
    defer sh.deinit(m.gpa);
    return topo.shell.makeSolid(m, &.{sh.items});
}

/// 几个实体的壳挑到一个多块的实体里（不求并：各块互不相交时用，轴承的圈和钢球）；传进来的实体被清空
pub fn gather(gpa: std.mem.Allocator, parts: []Solid) std.mem.Allocator.Error!Solid {
    var out: Solid = .{};
    errdefer out.deinit(gpa);
    for (parts) |*p| {
        try out.shells.appendSlice(gpa, p.shells.items);
        p.shells.clearRetainingCapacity();
    }
    return out;
}
