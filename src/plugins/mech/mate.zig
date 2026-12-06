//! 视口里加配合（M4，同 Onshape 的配合坐标系推断）：开着工具栏的「配合」时，指针悬停在零件上就按指到的几何推断一个
//! 配合坐标系（原点 + z 轴）并画出来；先后点两个零件，按选的关节种类往装配里加一个关节，两边的坐标系按各自零件的体坐标写。
//!
//! 推断的规则（自己定的，参照 Onshape 的推断点：角点、棱的中点、圆心、面的中心、回转轴）：
//!   1. 指到的面上，离指针 near 以内的角点、直棱中点、圆 / 圆弧的圆心：取最近的；
//!   2. 离指针 near 以内的棱：圆 / 圆弧取圆心，直棱取中点，别的曲线取棱上最近的点；
//!   3. 面本身：旋转面取回转轴上离指针最近的点；平面在某个圆环内（垫圈面、圆柱的端面）取圆心，否则取面的形心；
//!      别的曲面边界上有圆（圆柱面这类）取那个圆的轴上离指针最近的点；都不是就取指到的点。
//! z 轴：平面上取面的朝外法向（圆的轴也翻到和它同向）；回转轴朝指针所在的那一头（面形心指向指针）；直棱和点取指到处的法向。
//! 写进关节时 B 的 z 轴反过来：两个朝外的面贴在一起（同 Onshape 的面对面），转动 / 固定只管轴平行，不影响别的。
//!
//! 拾取在 CPU 上做（射线对各零件的三角形，包围盒先筛）：悬停时每帧都要，渲染服务的 pick 要等显卡、只适合点击。
const std = @import("std");
const Allocator = std.mem.Allocator;
const render = @import("render");
const cad = @import("physics").cad;
const mb = @import("physics").multibody;
const document = @import("document.zig");
const view3d = @import("view3d.zig");
const asmdoc = document.assembly;
const Model = cad.model.Model;
const topo = cad.topo;
const Vec3 = @Vector(3, f64);

/// 推断出的点是什么（画的颜色、测试里核对）
pub const Kind = enum { vertex, edge_middle, circle_center, axis, face_center, point };

/// 配合坐标系（体坐标）：原点、单位 z 轴
pub const Frame = struct { origin: Vec3, axis: Vec3, kind: Kind };

/// 指针下的零件（装配里的下标）和推断的坐标系
pub const Pick = struct { part: usize, frame: Frame };

/// 一个像素对应的世界长度：透视时和到眼睛的距离成正比，正交时是常数
pub const Scale = struct {
    eye: Vec3 = .{ 0, 0, 0 },
    per_distance: f64 = 0,
    constant: f64 = 0,

    pub fn at(s: Scale, p: Vec3) f64 {
        return s.constant + s.per_distance * len(p - s.eye);
    }
};

/// 捕捉距离（像素）
pub const snap_px = 12;

/// 工具的状态（面板持有）：关节种类、已经点了的第一个、这一帧悬停的
pub const Tool = struct {
    kind: mb.joint.Kind = .revolute,
    first: ?Pick = null,
    hover: ?Pick = null,

    /// 这一帧的指针：ray 是指针的视线（指针不在视口里时 null）。点了第二个零件时返回加了关节的装配（arena 分配）；
    /// 点到空白处丢掉第一个，escape 也丢掉第一个
    pub fn pointer(t: *Tool, a: Allocator, built: *const document.Built, asm_doc: *const asmdoc.Assembly, instances: []const view3d.Instance, ray: ?Ray, clicked: bool, escape: bool, scale: Scale) ?asmdoc.Assembly {
        if (escape) t.first = null;
        t.hover = null;
        const r = ray orelse return null;
        const hit = hitTest(built, instances, r) orelse {
            if (clicked) t.first = null;
            return null;
        };
        const b = &built.bodies.items[hit.body];
        const near = snap_px * scale.at(hit.world);
        const pick: Pick = .{ .part = hit.part, .frame = infer(&built.model, b, hit.face, hit.point, hit.normal, near) };
        t.hover = pick;
        if (!clicked) return null;
        const first = t.first orelse {
            t.first = pick;
            return null;
        };
        // 同一个零件上再点：换掉第一个
        if (first.part == pick.part) {
            t.first = pick;
            return null;
        }
        t.first = null;
        return withJoint(a, asm_doc.*, first, pick, t.kind) catch null;
    }
};

pub const Ray = struct { origin: Vec3, dir: Vec3 };

/// 射线打到的零件：part 是实例（零件）的下标，point / normal 是体坐标，world 是世界坐标
pub const Hit = struct { part: usize, body: usize, face: usize, point: Vec3, normal: Vec3, world: Vec3 };

/// 射线和各零件的网格最近的交点
pub fn hitTest(built: *const document.Built, instances: []const view3d.Instance, ray: Ray) ?Hit {
    var best: ?Hit = null;
    var best_t = std.math.inf(f64);
    for (instances, 0..) |inst, i| {
        if (inst.body >= built.bodies.items.len) continue;
        const b = &built.bodies.items[inst.body];
        const x = Rigid.of(inst.transform);
        // 射线换到体坐标（刚体变换：长度不变，t 和世界里的一样）
        const o = x.toBody(ray.origin);
        const d = x.rotateBack(ray.dir);
        if (!hitsBox(o, d, b.bounds, best_t)) continue;
        for (b.triangles.items, 0..) |tri, k| {
            const v0 = f64v(b.positions.items[tri[0]]);
            const v1 = f64v(b.positions.items[tri[1]]);
            const v2 = f64v(b.positions.items[tri[2]]);
            const t = rayTriangle(o, d, v0, v1, v2) orelse continue;
            if (t >= best_t) continue;
            best_t = t;
            const p = o + d * splat(t);
            // 法向：三角形的几何法向，朝向按网格的顶点法向（朝外）定——网格的绕向不保证是逆时针（实际碰到：平面推断的 z 轴朝里）
            var normal = unit(cross(v1 - v0, v2 - v0));
            if (b.normals.items.len == b.positions.items.len) {
                const vn = f64v(b.normals.items[tri[0]]) + f64v(b.normals.items[tri[1]]) + f64v(b.normals.items[tri[2]]);
                if (dot(normal, vn) < 0) normal = -normal;
            }
            best = .{
                .part = i,
                .body = inst.body,
                .face = if (k < b.tags.items.len) b.tags.items[k] else 0,
                .point = p,
                .normal = normal,
                .world = ray.origin + ray.dir * splat(t),
            };
        }
    }
    return best;
}

/// 体 b 的第 face 个面上、指到 p（法向 n，体坐标）时推断的配合坐标系；near 是捕捉距离
pub fn infer(m: *const Model, b: *const document.BuiltBody, face: usize, p: Vec3, n: Vec3, near: f64) Frame {
    if (face >= b.faces.items.len) return .{ .origin = p, .axis = n, .kind = .point };
    const f = b.faces.items[face];
    const center = faceCentroid(b, face) orelse p;
    var snap: ?Frame = null;
    var snap_d = near;
    var edge: ?struct { shape: Shape, d: f64, nearest: Vec3 } = null;
    var circles: [16]Circle = undefined;
    var n_circles: usize = 0;
    var verts: [64]topo.VertexId = undefined;
    var n_verts: usize = 0;
    var it = m.faceEdges(f);
    while (it.next()) |e| {
        // 只用棱（画出来的边）：光滑接缝看不见，它的中点、端点不该被捕捉到（实际碰到：孔壁分成两片半圆柱面，
        // 中间那条竖边的中点离得近，推断成了「直棱中点」加水平的轴）
        if (!b.isSharp(e.id)) continue;
        const c = m.curve(e);
        const shape = classify(c);
        for (m.ends(e)) |v| {
            const seen = for (verts[0..n_verts]) |x| {
                if (x.eql(v)) break true;
            } else false;
            if (!seen and n_verts < verts.len) {
                verts[n_verts] = v;
                n_verts += 1;
            }
        }
        switch (shape) {
            .line => |l| consider(&snap, &snap_d, (l[0] + l[1]) * splat(0.5), p, n, .edge_middle),
            .circle => |ci| {
                consider(&snap, &snap_d, ci.center, p, along(ci.normal, n), .circle_center);
                if (n_circles < circles.len) {
                    circles[n_circles] = ci;
                    n_circles += 1;
                }
            },
            .other => {},
        }
        const nearest = nearestOnCurve(c, p);
        const d = len(nearest - p);
        if (d <= near and (edge == null or d < edge.?.d)) edge = .{ .shape = shape, .d = d, .nearest = nearest };
    }
    // 角点
    for (verts[0..n_verts]) |v| if (isCorner(m, b, v)) consider(&snap, &snap_d, m.point(v).*, p, n, .vertex);
    if (snap) |s| return s;
    if (edge) |e| return switch (e.shape) {
        .circle => |ci| .{ .origin = ci.center, .axis = along(ci.normal, n), .kind = .circle_center },
        .line => |l| .{ .origin = (l[0] + l[1]) * splat(0.5), .axis = n, .kind = .edge_middle },
        .other => .{ .origin = e.nearest, .axis = n, .kind = .point },
    };
    const toward = p - center;
    switch (m.surface(f).*) {
        .revolved => |*r| {
            const rev = r.entity.revolution;
            return onAxis(r.transform.mulPoint(rev.origin), r.transform.mulVec(rev.axis), p, toward);
        },
        .plane => {
            // 指针在某个圆里：取圆心（几个套着的取最小的）
            var best: ?Circle = null;
            for (circles[0..n_circles]) |ci| {
                const q = p - ci.center;
                const radial = q - ci.normal * splat(dot(q, ci.normal));
                if (len(radial) <= ci.radius and (best == null or ci.radius < best.?.radius)) best = ci;
            }
            if (best) |ci| return .{ .origin = ci.center, .axis = along(ci.normal, n), .kind = .circle_center };
            return .{ .origin = center, .axis = n, .kind = .face_center };
        },
        else => {
            // 圆柱面这类：边界上的圆的轴（取圆心离指针最近的那个圆）
            var best: ?Circle = null;
            for (circles[0..n_circles]) |ci| if (best == null or len(ci.center - p) < len(best.?.center - p)) {
                best = ci;
            };
            if (best) |ci| return onAxis(ci.center, ci.normal, p, toward);
            return .{ .origin = p, .axis = n, .kind = .point };
        },
    }
}

/// 往装配里加一个关节：A 是第一个点的零件、B 是第二个；名字「配合 k」（k 取没用过的最小的）
pub fn withJoint(a: Allocator, d: asmdoc.Assembly, first: Pick, second: Pick, kind: mb.joint.Kind) !asmdoc.Assembly {
    if (first.part >= d.parts.len or second.part >= d.parts.len) return error.BadPart;
    var k: usize = d.joints.len + 1;
    const name = while (true) : (k += 1) {
        const s = try std.fmt.allocPrint(a, "配合 {d}", .{k});
        for (d.joints) |j| {
            if (std.mem.eql(u8, j.name, s)) break;
        } else break s;
    };
    const joints = try a.alloc(asmdoc.JointDoc, d.joints.len + 1);
    @memcpy(joints[0..d.joints.len], d.joints);
    joints[d.joints.len] = .{
        .name = name,
        .kind = kind,
        .a = d.parts[first.part].name,
        .b = d.parts[second.part].name,
        .origin_a = tidy(first.frame.origin),
        .axis_a = tidy(first.frame.axis),
        .origin_b = tidy(second.frame.origin),
        .axis_b = tidy(-second.frame.axis),
    };
    var next = d;
    next.joints = joints;
    return next;
}

/// 叠在视口上的标记（世界坐标，两两一段，画在最上面）：悬停的黄、已点的第一个绿；一个垂直于 z 轴的小圆和一段 z 轴
pub fn overlay(a: Allocator, t: *const Tool, instances: []const view3d.Instance, scale: Scale) []const render.Lines {
    var out: std.ArrayList(render.Lines) = .empty;
    const marks = [_]struct { ?Pick, [4]f32 }{ .{ t.first, .{ 0.3, 0.95, 0.45, 1 } }, .{ t.hover, .{ 1, 0.85, 0.2, 1 } } };
    for (marks) |mk| {
        const pk = mk[0] orelse continue;
        if (pk.part >= instances.len) continue;
        const x = Rigid.of(instances[pk.part].transform);
        const o = x.toWorld(pk.frame.origin);
        const z = x.rotate(pk.frame.axis);
        const px = scale.at(o);
        const r = 7 * px;
        const u = unit(perpendicular(z));
        const v = cross(z, u);
        var pts: std.ArrayList([3]f32) = .empty;
        const seg = 20;
        for (0..seg) |i| {
            const a0 = std.math.tau * @as(f64, @floatFromInt(i)) / seg;
            const a1 = std.math.tau * @as(f64, @floatFromInt(i + 1)) / seg;
            pts.appendSlice(a, &.{ f32v(o + (u * splat(@cos(a0)) + v * splat(@sin(a0))) * splat(r)), f32v(o + (u * splat(@cos(a1)) + v * splat(@sin(a1))) * splat(r)) }) catch return out.items;
        }
        pts.appendSlice(a, &.{ f32v(o), f32v(o + z * splat(28 * px)) }) catch return out.items;
        out.append(a, .{ .points = pts.items, .color = mk[1], .on_top = true }) catch return out.items;
    }
    return out.items;
}

// ─── 几何 ───

const Circle = struct { center: Vec3, normal: Vec3, radius: f64 };

/// 点 v 是不是角：按整个体的棱看（一个面上可能只有半段弧到这里）。正好两条棱在这里相切相接（整圈的圆分成两段弧、
/// 在接缝上首尾相接；直棱接倒圆角的弧）不算；一条、三条以上、或者两条有折角的算
fn isCorner(m: *const Model, b: *const document.BuiltBody, v: topo.VertexId) bool {
    // 两条棱的切向（都指向棱里面）夹角和 180° 差不到 1° 算相切相接
    const smooth_dot = -0.99985;
    var tangents: [2]Vec3 = undefined;
    var count: usize = 0;
    for (b.sharp.items) |id| {
        const vs = m.ends(.{ .id = id });
        const c = m.curve(.{ .id = id });
        const r = c.range();
        const h = (r[1] - r[0]) * 1e-4;
        // 曲线是绝对方向：vs[0] 在 r[0]、vs[1] 在 r[1]（闭合的棱两端都是 v，算两次）
        for (vs, 0..) |x, k| {
            if (!x.eql(v)) continue;
            if (count == 2) return true;
            tangents[count] = if (k == 0) unit(c.subs(r[0] + h) - c.subs(r[0])) else unit(c.subs(r[1] - h) - c.subs(r[1]));
            count += 1;
        }
    }
    return count != 2 or dot(tangents[0], tangents[1]) > smooth_dot;
}
const Shape = union(enum) { line: [2]Vec3, circle: Circle, other };

/// 棱是直线、圆 / 圆弧还是别的：取 13 个采样点，过三点定圆再核对其余的点
fn classify(c: anytype) Shape {
    const r = c.range();
    var s: [13]Vec3 = undefined;
    for (&s, 0..) |*q, i| q.* = c.subs(r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(i)) / 12);
    var size: f64 = 0;
    for (s) |q| size = @max(size, len(q - s[0]));
    if (size < 1e-12) return .other;
    const tol = 1e-6 * @max(size, 1);
    // 直线：都在首尾连线上（整圈的圆首尾重合，size 用的是到首点的最远距离）
    const chord = s[12] - s[0];
    if (len(chord) > tol) {
        const dir = unit(chord);
        for (s) |q| {
            const w = q - s[0];
            if (len(w - dir * splat(dot(w, dir))) > tol) break;
        } else return .{ .line = .{ s[0], s[12] } };
    }
    const ci = circumcircle(s[0], s[4], s[8]) orelse return .other;
    for (s) |q| {
        if (@abs(len(q - ci.center) - ci.radius) > tol) return .other;
        if (@abs(dot(q - ci.center, ci.normal)) > tol) return .other;
    }
    return .{ .circle = ci };
}

fn circumcircle(p0: Vec3, p1: Vec3, p2: Vec3) ?Circle {
    const a = p1 - p0;
    const b = p2 - p0;
    const n = cross(a, b);
    const nn = dot(n, n);
    if (nn < 1e-24) return null;
    // 外心 = p0 + (|a|² (b × n) + |b|² (n × a)) / 2|n|²，n = a × b
    const c = p0 + (cross(n, a) * splat(dot(b, b)) + cross(b, n) * splat(dot(a, a))) / splat(2 * nn);
    return .{ .center = c, .normal = n / splat(@sqrt(nn)), .radius = len(p0 - c) };
}

/// 曲线上离 p 最近的点（64 段的折线上找，再在最近的那段两头之间二分细化）
fn nearestOnCurve(c: anytype, p: Vec3) Vec3 {
    const r = c.range();
    const steps = 64;
    var best_i: usize = 0;
    var best_d = std.math.inf(f64);
    for (0..steps + 1) |i| {
        const d = len(c.subs(r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(i)) / steps) - p);
        if (d < best_d) {
            best_d = d;
            best_i = i;
        }
    }
    const h = (r[1] - r[0]) / steps;
    var lo = r[0] + h * @as(f64, @floatFromInt(if (best_i > 0) best_i - 1 else 0));
    var hi = r[0] + h * @as(f64, @floatFromInt(@min(best_i + 1, steps)));
    // 三分法（最近距离在相邻两段里是单峰的）
    for (0..40) |_| {
        const m1 = lo + (hi - lo) / 3;
        const m2 = hi - (hi - lo) / 3;
        if (len(c.subs(m1) - p) < len(c.subs(m2) - p)) hi = m2 else lo = m1;
    }
    return c.subs((lo + hi) / 2);
}

/// 面的形心（面网格的三角形按面积加权）
fn faceCentroid(b: *const document.BuiltBody, face: usize) ?Vec3 {
    var sum: Vec3 = @splat(0);
    var area: f64 = 0;
    for (b.triangles.items, 0..) |tri, k| {
        if (k >= b.tags.items.len or b.tags.items[k] != face) continue;
        const v0 = f64v(b.positions.items[tri[0]]);
        const v1 = f64v(b.positions.items[tri[1]]);
        const v2 = f64v(b.positions.items[tri[2]]);
        const w = len(cross(v1 - v0, v2 - v0)) / 2;
        sum += (v0 + v1 + v2) * splat(w / 3);
        area += w;
    }
    return if (area > 0) sum / splat(area) else null;
}

/// 轴（过 o、方向 dir）上离 p 最近的点；轴朝 toward 那一头
fn onAxis(o: Vec3, dir: Vec3, p: Vec3, toward: Vec3) Frame {
    const z = unit(dir);
    return .{ .origin = o + z * splat(dot(p - o, z)), .axis = if (dot(z, toward) < 0) -z else z, .kind = .axis };
}

fn consider(best: *?Frame, best_d: *f64, q: Vec3, p: Vec3, axis: Vec3, kind: Kind) void {
    const d = len(q - p);
    if (d > best_d.*) return;
    // 同样近时（直棱的端点也是相邻棱的端点）先来的留着
    if (best.* != null and d == best_d.*) return;
    best_d.* = d;
    best.* = .{ .origin = q, .axis = axis, .kind = kind };
}

/// v 翻到和 ref 同向
fn along(v: Vec3, ref: Vec3) Vec3 {
    return if (dot(v, ref) < 0) -v else v;
}

/// 刚体变换（视图实例的列主序 4×4）
const Rigid = struct {
    cols: [3]Vec3,
    t: Vec3,

    fn of(m: [16]f32) Rigid {
        return .{
            .cols = .{ .{ m[0], m[1], m[2] }, .{ m[4], m[5], m[6] }, .{ m[8], m[9], m[10] } },
            .t = .{ m[12], m[13], m[14] },
        };
    }
    fn rotate(x: Rigid, v: Vec3) Vec3 {
        return x.cols[0] * splat(v[0]) + x.cols[1] * splat(v[1]) + x.cols[2] * splat(v[2]);
    }
    fn rotateBack(x: Rigid, v: Vec3) Vec3 {
        return .{ dot(x.cols[0], v), dot(x.cols[1], v), dot(x.cols[2], v) };
    }
    fn toWorld(x: Rigid, p: Vec3) Vec3 {
        return x.rotate(p) + x.t;
    }
    fn toBody(x: Rigid, p: Vec3) Vec3 {
        return x.rotateBack(p - x.t);
    }
};

/// 射线和包围盒（slab），比 limit 近才算
fn hitsBox(ov: Vec3, dv: Vec3, box: [2][3]f64, limit: f64) bool {
    const o: [3]f64 = ov;
    const d: [3]f64 = dv;
    var lo: f64 = 0;
    var hi = limit;
    const pad = 1e-6 * @max(len(@as(Vec3, box[1]) - @as(Vec3, box[0])), 1);
    for (0..3) |k| {
        const b0 = box[0][k] - pad;
        const b1 = box[1][k] + pad;
        if (@abs(d[k]) < 1e-300) {
            if (o[k] < b0 or o[k] > b1) return false;
            continue;
        }
        var t0 = (b0 - o[k]) / d[k];
        var t1 = (b1 - o[k]) / d[k];
        if (t0 > t1) std.mem.swap(f64, &t0, &t1);
        lo = @max(lo, t0);
        hi = @min(hi, t1);
        if (lo > hi) return false;
    }
    return true;
}

/// Möller–Trumbore（双面），交在射线前方时返回 t
fn rayTriangle(o: Vec3, d: Vec3, v0: Vec3, v1: Vec3, v2: Vec3) ?f64 {
    const e1 = v1 - v0;
    const e2 = v2 - v0;
    const pv = cross(d, e2);
    const det = dot(e1, pv);
    if (@abs(det) < 1e-18) return null;
    const inv = 1 / det;
    const tv = o - v0;
    const u = dot(tv, pv) * inv;
    if (u < 0 or u > 1) return null;
    const qv = cross(tv, e1);
    const v = dot(d, qv) * inv;
    if (v < 0 or u + v > 1) return null;
    const t = dot(e2, qv) * inv;
    return if (t > 0) t else null;
}

fn perpendicular(v: Vec3) Vec3 {
    return if (@abs(v[0]) < 0.9) cross(v, .{ 1, 0, 0 }) else cross(v, .{ 0, 1, 0 });
}

/// 写进文档的数：舍到 1e-6（网格化、拟合带来的 19.9999999 写成 20）
fn tidy(vv: Vec3) [3]f64 {
    const v: [3]f64 = vv;
    var out: [3]f64 = undefined;
    for (&out, 0..) |*o, k| {
        const x = @round(v[k] * 1e6) / 1e6;
        o.* = if (x == 0) 0 else x; // 不写 -0
    }
    return out;
}

fn splat(x: f64) Vec3 {
    return @splat(x);
}
fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}
fn len(a: Vec3) f64 {
    return @sqrt(dot(a, a));
}
fn unit(a: Vec3) Vec3 {
    const l = len(a);
    return if (l > 1e-300) a / splat(l) else .{ 0, 0, 1 };
}
fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
fn f64v(p: [3]f32) Vec3 {
    return .{ p[0], p[1], p[2] };
}
fn f32v(p: Vec3) [3]f32 {
    return .{ @floatCast(p[0]), @floatCast(p[1]), @floatCast(p[2]) };
}

// ─── 测试 ───

const testing = std.testing;
const core = @import("core");

fn buildText(gpa: Allocator, a: Allocator, text: []const u8) !document.Built {
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try document.parse(a, text, &diag);
    return document.build(gpa, &doc);
}

fn faceNamed(built: *const document.Built, body: usize, name: []const u8) usize {
    for (built.bodies.items[body].faces.items, 0..) |_, i| if (std.mem.eql(u8, document.faceName(built, body, i), name)) return i;
    unreachable;
}

fn expectVec(want: [3]f64, gv: Vec3, tol: f64) !void {
    const got: [3]f64 = gv;
    for (0..3) |k| try testing.expectApproxEqAbs(want[k], got[k], tol);
}

test "配合推断：长方体顶面中间取面的形心、角点旁取角点、棱旁取中点，z 轴是朝外法向" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var built = try buildText(gpa, arena.allocator(),
        \\{ "tessellation": 0.2, "bodies": [ { "shape": { "box": { "min": [0, 0, 0], "max": [40, 20, 10] } } } ] }
    );
    defer built.deinit();
    const b = &built.bodies.items[0];
    const top = faceNamed(&built, 0, "shape.+z");
    const up: Vec3 = .{ 0, 0, 1 };
    const c = infer(&built.model, b, top, .{ 13, 7, 10 }, up, 1);
    try testing.expectEqual(Kind.face_center, c.kind);
    try expectVec(.{ 20, 10, 10 }, c.origin, 1e-6);
    try expectVec(.{ 0, 0, 1 }, c.axis, 1e-12);
    const v = infer(&built.model, b, top, .{ 39.5, 0.4, 10 }, up, 1);
    try testing.expectEqual(Kind.vertex, v.kind);
    try expectVec(.{ 40, 0, 10 }, v.origin, 1e-9);
    const e = infer(&built.model, b, top, .{ 25, 19.6, 10 }, up, 1);
    try testing.expectEqual(Kind.edge_middle, e.kind);
    try expectVec(.{ 20, 20, 10 }, e.origin, 1e-9);
    // 离棱中点也近（1 以内）：中点比棱优先
    const m = infer(&built.model, b, top, .{ 20.5, 19.6, 10 }, up, 1);
    try testing.expectEqual(Kind.edge_middle, m.kind);
}

test "配合推断：圆柱的端面取圆心、侧面取轴（朝指针那一头）、端面的圆棱旁也取圆心" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var built = try buildText(gpa, arena.allocator(),
        \\{ "tessellation": 0.1, "bodies": [ { "shape": { "cylinder": { "center": [5, 5, 0], "radius": 10, "height": 30 } } } ] }
    );
    defer built.deinit();
    const b = &built.bodies.items[0];
    // 端面和侧面：按法向找
    var top: ?usize = null;
    var side: ?usize = null;
    for (b.faces.items, 0..) |_, i| {
        const kind = document.surfaceKind(&built, 0, i);
        const cen = faceCentroid(b, i).?;
        if (std.mem.eql(u8, kind, "平面") and cen[2] > 29) top = i;
        if (!std.mem.eql(u8, kind, "平面")) side = i;
    }
    const t = infer(&built.model, b, top.?, .{ 8, 6, 30 }, .{ 0, 0, 1 }, 1);
    try testing.expectEqual(Kind.circle_center, t.kind);
    try expectVec(.{ 5, 5, 30 }, t.origin, 1e-6);
    try expectVec(.{ 0, 0, 1 }, t.axis, 1e-9);
    const rim = infer(&built.model, b, top.?, .{ 14.6, 5, 30 }, .{ 0, 0, 1 }, 1);
    try testing.expectEqual(Kind.circle_center, rim.kind);
    try expectVec(.{ 5, 5, 30 }, rim.origin, 1e-6);
    // 侧面靠下的地方：轴上 z = 4 的点，轴朝下
    const s = infer(&built.model, b, side.?, .{ 15, 5, 4 }, .{ 1, 0, 0 }, 1);
    try testing.expectEqual(Kind.axis, s.kind);
    try expectVec(.{ 5, 5, 4 }, s.origin, 1e-6);
    try expectVec(.{ 0, 0, -1 }, s.axis, 1e-9);
}

test "配合推断：孔壁上点在光滑接缝旁边也取孔的轴（只用棱，相切相接的弧的端点不算角）" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var built = try buildText(gpa, arena.allocator(),
        \\{ "tessellation": 0.2, "bodies": [ { "shape": { "link": { "start": [0, 0, 0], "end": [150, 0, 0], "width": 20, "hole": 8 } } } ] }
    );
    defer built.deinit();
    const b = &built.bodies.items[0];
    // 起点那个孔的孔壁：网格顶点到 z 轴的距离都是孔半径 4 的面（孔壁可能分成几片）
    var wall: ?usize = null;
    for (b.faces.items, 0..) |_, i| {
        var all = true;
        var any = false;
        for (b.triangles.items, 0..) |tri, k| if (b.tags.items[k] == i) for (tri) |vi| {
            const q = b.positions.items[vi];
            any = true;
            if (@abs(std.math.hypot(q[0], q[1]) - 4) > 0.01) all = false;
        };
        if (any and all and !std.mem.eql(u8, document.surfaceKind(&built, 0, i), "平面")) wall = i;
    }
    // 孔半径 4，点在孔壁 (4, 0, z) 附近——接缝往往就在这里；捕捉距离给得很大
    var z: f64 = 0;
    for (b.triangles.items, 0..) |tri, k| if (b.tags.items[k] == wall.?) {
        z = b.positions.items[tri[0]][2];
        break;
    };
    const s = infer(&built.model, b, wall.?, .{ 4, 0.01, z }, .{ -1, 0, 0 }, 3);
    // 离孔口的圆棱近就是圆心，否则是轴上的点：都在轴上
    try testing.expect(s.kind == .circle_center or s.kind == .axis);
    try expectVec(.{ 0, 0, 0 }, .{ s.origin[0], s.origin[1], 0 }, 1e-6);
    try testing.expect(@abs(s.axis[2]) > 0.999);
}

test "配合工具：射线拾取放好的零件，先后点两个零件加一个关节，B 的轴反过来；同一零件再点换掉第一个，Esc 丢掉" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try buildText(gpa, a,
        \\{ "tessellation": 0.2, "bodies": [ { "name": "板", "shape": { "box": { "min": [0, 0, 0], "max": [40, 20, 10] } } } ] }
    );
    defer built.deinit();
    const asm_doc: asmdoc.Assembly = .{ .parts = &.{ .{ .name = "下", .body = "板" }, .{ .name = "上", .body = "板" } } };
    // 第二个零件放在 x + 100 处
    var moved = render.scene.identity;
    moved[12] = 100;
    const insts = [_]view3d.Instance{ .{ .body = 0, .transform = render.scene.identity }, .{ .body = 0, .transform = moved } };
    const down: Vec3 = .{ 0, 0, -1 };
    const scale: Scale = .{ .constant = 0.05 };
    var t: Tool = .{ .kind = .fixed };
    // 悬停：只记 hover
    try testing.expect(t.pointer(a, &built, &asm_doc, &insts, .{ .origin = .{ 13, 7, 50 }, .dir = down }, false, false, scale) == null);
    try testing.expectEqual(@as(usize, 0), t.hover.?.part);
    try testing.expect(t.first == null);
    // 打在顶面上：法向朝外（+z），推断的 z 轴也是
    const hit = hitTest(&built, &insts, .{ .origin = .{ 13, 7, 50 }, .dir = down }).?;
    try expectVec(.{ 0, 0, 1 }, hit.normal, 1e-9);
    try expectVec(.{ 0, 0, 1 }, t.hover.?.frame.axis, 1e-9);
    _ = t.pointer(a, &built, &asm_doc, &insts, .{ .origin = .{ 13, 7, 50 }, .dir = down }, true, false, scale);
    try testing.expectEqual(@as(usize, 0), t.first.?.part);
    // Esc 丢掉；再点一次
    _ = t.pointer(a, &built, &asm_doc, &insts, null, false, true, scale);
    try testing.expect(t.first == null);
    _ = t.pointer(a, &built, &asm_doc, &insts, .{ .origin = .{ 13, 7, 50 }, .dir = down }, true, false, scale);
    // 第二个零件的顶面（世界 x = 113）：零件的体坐标里是顶面中心 (20, 10, 10)
    const next = t.pointer(a, &built, &asm_doc, &insts, .{ .origin = .{ 113, 7, 50 }, .dir = down }, true, false, scale).?;
    try testing.expectEqual(@as(usize, 1), next.joints.len);
    const j = next.joints[0];
    try testing.expectEqualStrings("配合 1", j.name);
    try testing.expectEqual(mb.joint.Kind.fixed, j.kind);
    try testing.expectEqualStrings("下", j.a.?);
    try testing.expectEqualStrings("上", j.b);
    try testing.expectEqual([3]f64{ 20, 10, 10 }, j.origin_a);
    try testing.expectEqual([3]f64{ 0, 0, 1 }, j.axis_a);
    try testing.expectEqual([3]f64{ 20, 10, 10 }, j.origin_b);
    try testing.expectEqual([3]f64{ 0, 0, -1 }, j.axis_b);
    try testing.expect(t.first == null);
    // 名字不重：已有「配合 2」时下一个跳过它
    const two: asmdoc.Assembly = .{ .parts = asm_doc.parts, .joints = &.{ .{ .name = "配合 2", .kind = .fixed, .b = "上" } } };
    const n3 = try withJoint(a, two, .{ .part = 0, .frame = j0() }, .{ .part = 1, .frame = j0() }, .revolute);
    try testing.expectEqualStrings("配合 3", n3.joints[1].name);
    // 画的标记：悬停的一组线
    try testing.expect(overlay(a, &t, &insts, scale).len == 1);
}

fn j0() Frame {
    return .{ .origin = .{ 0, 0, 0 }, .axis = .{ 0, 0, 1 }, .kind = .point };
}
