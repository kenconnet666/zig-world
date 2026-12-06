//! 导出 MuJoCo 的 MJCF（.xml）：装配的零件和关节写成 MuJoCo 能直接加载、仿真的模型（M5 的「URDF / MJCF 导出」）。
//! 选 MJCF 不选 URDF（自己定的）：MJCF 有球关节、闭环（equality 的 connect / weld）、关节之间的线性关系，网格还能内联在同一个文件里；
//! 要 URDF 的可以用 MuJoCo 或别的工具再转。
//! - 单位：毫米 → 米，密度 kg/mm³ → kg/m³，重力 mm/s² → m/s²；z 朝上和 MuJoCo 一样；
//! - 关节图（地面 + 零件）挑一棵生成树写成嵌套的 body：先挑闭环里表达不了的关节（滑动、圆柱、平面）进树，转动、球、万向节、固定放在
//!   后面，成环的那些写成 equality（转动 / 球 / 万向节 → connect 只约束点重合，固定 → weld），距离关节没有对应的，跳过并说明；
//!   没连到地面的那一组（两足）以骨盆（步态里的，没有就是第一个零件）为根、加 freejoint；
//! - 参考姿态（qpos = 0）取算例第 0 帧（装配好的姿势），没有算例时取零件的放置；
//! - 每个体一个内联网格（`inertia="exact"`：质量和惯量按封闭网格算，和这边的质量属性一致），零件的 geom 带密度；
//!   碰撞只和地面平面：接触球（contype 1）是这边的接触模型，零件网格（contype 2，MuJoCo 按凸包碰）防止没控制时瘫下去穿过地面；
//!   零件之间不碰（干涉检查在这边做）；
//! - 关系（齿轮 / 齿条 / 螺旋 / 线性）写成 joint 的 equality（polycoef 的一次项）；驱动、步态、作用器不导出（MuJoCo 里要自己加控制），
//!   在说明里列出。
//! 格式见 MuJoCo 文档的 XML Reference（mujoco.readthedocs.io）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const document = @import("document.zig");
const assembly = document.assembly;
const pose = @import("physics").multibody.pose;
const Vec3 = pose.Vec3;
const mb_joint = @import("physics").multibody.joint;
const Kind = mb_joint.Kind;

pub const Export = struct {
    xml: []u8,
    /// 没导出的、近似了的东西（给人看的中文说明）
    notes: []const []const u8,
};

const Error = Allocator.Error || std.Io.Writer.Error;

/// 一条树边：关节（null 是「固定在地面」的零件）连着的 parent（null 是地面）
const Edge = struct { joint: ?usize, parent: ?usize };

/// 文档里一个关节导出成的 MuJoCo 关节名；sign 是这边的关节坐标 = sign × MuJoCo 的（树里子零件是关节的 a 侧时反号）
const Exported = struct { hinge: ?[]const u8 = null, slide: ?[]const u8 = null, sign: f64 = 1 };

const Ctx = struct {
    a: Allocator,
    w: *std.Io.Writer,
    d: *const assembly.Assembly,
    built: *const document.Built,
    part_body: []const usize,
    p: []const Vec3,
    q: []const pose.Quat,
    edge: []?Edge,
    children: []std.ArrayList(usize),
    exported: []Exported,
    notes: *std.ArrayList([]const u8),

    fn note(c: *Ctx, comptime fmt: []const u8, args: anytype) Error!void {
        try c.notes.append(c.a, try c.a.print(fmt, args));
    }

    fn jointName(c: *const Ctx, j: usize) []const u8 {
        const n = c.d.joints[j].name;
        return if (n.len > 0) n else c.a.print("joint{d}", .{j}) catch "joint";
    }

    /// 零件 i 的一个 body（连同它的关节、geom 和子树）
    fn body(c: *Ctx, i: usize, depth: usize) Error!void {
        const w = c.w;
        const part = c.d.parts[i];
        const e = c.edge[i];
        // 相对 parent 的姿态
        var rp = c.p[i];
        var rq = c.q[i];
        if (e) |x| if (x.parent) |pi| {
            const inv = pose.conj(c.q[pi]);
            rp = pose.rotate(inv, c.p[i] - c.p[pi]);
            rq = pose.mul(inv, c.q[i]);
        };
        try indent(w, depth);
        try w.print("<body name=\"{f}\" pos=\"{f}\" quat=\"{f}\">\n", .{ attr(part.name), meters(rp), quat(rq) });
        if (e == null) {
            try indent(w, depth + 1);
            try w.writeAll("<freejoint/>\n");
        } else if (e.?.joint) |j| try c.joint(i, j, depth + 1);
        // 外形：体的网格（带密度）；接触球（不算质量，只和地面碰）
        const bi = c.part_body[i];
        try indent(w, depth + 1);
        try w.print("<geom type=\"mesh\" mesh=\"{f}\" material=\"{f}\" density=\"{d}\" contype=\"2\" conaffinity=\"0\"/>\n", .{ attr(c.built.bodies.items[bi].name), attr(c.built.bodies.items[bi].name), part.density * 1e9 });
        for (part.contacts) |s| {
            try indent(w, depth + 1);
            try w.print("<geom type=\"sphere\" size=\"{d}\" pos=\"{f}\" density=\"0\" contype=\"1\" conaffinity=\"0\" group=\"3\" friction=\"{d} 0.005 0.0001\"/>\n", .{ @max(s[3], 1) / 1000, meters(.{ s[0], s[1], s[2] }), part.friction }); // 点接触（半径 0）按 1 mm 的球
        }
        for (c.children[i + 1].items) |ch| try c.body(ch, depth + 1);
        try indent(w, depth);
        try w.writeAll("</body>\n");
    }

    /// 销槽的槽方向（A 上配合坐标系的 x 轴）换到子零件 i 的体坐标里
    fn slotAxis(c: *const Ctx, j: usize, i: usize, child_is_b: bool) Vec3 {
        const jd = c.d.joints[j];
        const f: mb_joint.Frame = if (jd.xaxis_a) |x| .atX(jd.origin_a, jd.axis_a, x) else .at(jd.origin_a, jd.axis_a);
        const in_a = pose.rotate(f.rotation, .{ 1, 0, 0 });
        if (!child_is_b) return in_a;
        const qa = if (jd.a) |n| c.q[c.indexOf(n).?] else pose.identity;
        return pose.rotate(pose.conj(c.q[i]), pose.rotate(qa, in_a));
    }

    /// 树边上的关节，写在子零件 i 的 body 里（坐标是子零件的体坐标）
    fn joint(c: *Ctx, i: usize, j: usize, depth: usize) Error!void {
        const w = c.w;
        const jd = c.d.joints[j];
        const child_is_b = std.mem.eql(u8, jd.b, c.d.parts[i].name);
        const origin: Vec3 = if (child_is_b) jd.origin_b else jd.origin_a;
        const axis = unit(if (child_is_b) jd.axis_b else jd.axis_a);
        const name = c.jointName(j);
        var ex: Exported = .{ .sign = if (child_is_b) 1 else -1 };
        switch (jd.kind) {
            .fixed => {},
            .revolute, .cylindrical => {
                ex.hinge = name;
                try indent(w, depth);
                try w.print("<joint name=\"{f}\" type=\"hinge\" pos=\"{f}\" axis=\"{f}\"/>\n", .{ attr(name), meters(origin), vec(axis) });
                if (jd.kind == .cylindrical) {
                    ex.slide = try c.a.print("{s}_slide", .{name});
                    try indent(w, depth);
                    try w.print("<joint name=\"{f}\" type=\"slide\" pos=\"{f}\" axis=\"{f}\"/>\n", .{ attr(ex.slide.?), meters(origin), vec(axis) });
                }
            },
            .slider => {
                ex.slide = name;
                try indent(w, depth);
                try w.print("<joint name=\"{f}\" type=\"slide\" pos=\"{f}\" axis=\"{f}\"/>\n", .{ attr(name), meters(origin), vec(axis) });
            },
            .ball => {
                try indent(w, depth);
                try w.print("<joint name=\"{f}\" type=\"ball\" pos=\"{f}\"/>\n", .{ attr(name), meters(origin) });
            },
            .universal => {
                // 两个转轴：先绕对面（parent 那侧）的轴，再绕自己的轴；对面的轴按参考姿态换到子零件的坐标里
                const other: Vec3 = if (child_is_b) jd.axis_a else jd.axis_b;
                const other_part = if (child_is_b) jd.a else @as(?[]const u8, jd.b);
                const oq = if (other_part) |n| c.q[c.indexOf(n).?] else pose.identity;
                const other_local = pose.rotate(pose.conj(c.q[i]), pose.rotate(oq, unit(other)));
                for ([_]Vec3{ other_local, axis }, 0..) |ax, k| {
                    try indent(w, depth);
                    try w.print("<joint name=\"{f}_{d}\" type=\"hinge\" pos=\"{f}\" axis=\"{f}\"/>\n", .{ attr(name), k + 1, meters(origin), vec(ax) });
                }
            },
            .planar => {
                // 平面内两个滑动 + 绕法向转
                const u = unit(perpendicular(axis));
                const v = pose.cross(axis, u);
                for ([_]Vec3{ u, v }, [_][]const u8{ "x", "y" }) |ax, s| {
                    try indent(w, depth);
                    try w.print("<joint name=\"{f}_{s}\" type=\"slide\" pos=\"{f}\" axis=\"{f}\"/>\n", .{ attr(name), s, meters(origin), vec(ax) });
                }
                try indent(w, depth);
                try w.print("<joint name=\"{f}_rz\" type=\"hinge\" pos=\"{f}\" axis=\"{f}\"/>\n", .{ attr(name), meters(origin), vec(axis) });
            },
            .pin_slot => {
                // 沿槽（A 上配合坐标系的 x 轴）滑动 + 绕销转
                const slot = c.slotAxis(j, i, child_is_b);
                ex.slide = try c.a.print("{s}_slide", .{name});
                ex.hinge = name;
                try indent(w, depth);
                try w.print("<joint name=\"{f}\" type=\"slide\" pos=\"{f}\" axis=\"{f}\"/>\n", .{ attr(ex.slide.?), meters(origin), vec(slot) });
                try indent(w, depth);
                try w.print("<joint name=\"{f}\" type=\"hinge\" pos=\"{f}\" axis=\"{f}\"/>\n", .{ attr(name), meters(origin), vec(axis) });
            },
            .distance, .parallel, .perpendicular, .angle => unreachable, // 不进树
        }
        c.exported[j] = ex;
    }

    fn indexOf(c: *const Ctx, name: []const u8) ?usize {
        for (c.d.parts, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return i;
        return null;
    }
};

/// 生成树先挑谁（小的先）：闭环里表达不了的先进树，能写成 connect / weld 的放后面
fn priority(k: Kind) u8 {
    return switch (k) {
        .slider, .cylindrical, .planar => 1,
        .fixed => 2,
        .universal => 3,
        .revolute => 4,
        .ball => 5,
        .pin_slot => 1,
        .distance, .parallel, .perpendicular, .angle => 9,
    };
}

/// 把装配写成 MJCF（a 分配，调用方用 arena）；model 是模型名（一般是文件名）
pub fn write(a: Allocator, model: []const u8, d: *const assembly.Assembly, built: *const document.Built) !Export {
    var notes: std.ArrayList([]const u8) = .empty;
    const n = d.parts.len;
    // 每个零件用哪个体、参考姿态
    const part_body = try a.alloc(usize, n);
    const p = try a.alloc(Vec3, n);
    const q = try a.alloc(pose.Quat, n);
    const frame0: ?*const assembly.Frame = if (built.study) |*s| (if (s.frames.len > 0 and s.frames[0].positions.len == n) &s.frames[0] else null) else null;
    for (d.parts, 0..) |part, i| {
        part_body[i] = for (built.bodies.items, 0..) |b, bi| {
            if (std.mem.eql(u8, b.name, part.body)) break bi;
        } else return error.UnknownBody;
        if (frame0) |f| {
            p[i] = f.positions[i];
            q[i] = f.rotations[i];
        } else {
            const ax: Vec3 = part.axis;
            p[i] = part.position;
            q[i] = pose.axisAngle(unit(ax), std.math.degreesToRadians(part.angle));
        }
    }
    const indexOf = struct {
        fn f(dd: *const assembly.Assembly, name: []const u8) ?usize {
            for (dd.parts, 0..) |pp, i| if (std.mem.eql(u8, pp.name, name)) return i;
            return null;
        }
    }.f;
    // 关节图的边：按 priority 排（同级保持文档顺序），并查集挑生成树；节点 0 是地面，零件 i 是 i + 1
    const Cand = struct { joint: ?usize, a: usize, b: usize, prio: u8 };
    var cands: std.ArrayList(Cand) = .empty;
    for (d.parts, 0..) |part, i| if (part.grounded) try cands.append(a, .{ .joint = null, .a = 0, .b = i + 1, .prio = 0 });
    for (d.joints, 0..) |jd, j| {
        const ja: usize = if (jd.a) |name| (if (indexOf(d, name)) |x| x + 1 else {
            try notes.append(a, try a.print("关节「{s}」的零件「{s}」不存在，没导出", .{ jd.name, name }));
            continue;
        }) else 0;
        const jb = (indexOf(d, jd.b) orelse {
            try notes.append(a, try a.print("关节「{s}」的零件「{s}」不存在，没导出", .{ jd.name, jd.b }));
            continue;
        }) + 1;
        switch (jd.kind) {
            .distance, .parallel, .perpendicular, .angle => {
                try notes.append(a, try a.print("{s}关节「{s}」在 MJCF 里没有对应的约束，没导出", .{ assembly.kindName(jd.kind), jd.name }));
                continue;
            },
            else => {},
        }
        try cands.append(a, .{ .joint = j, .a = ja, .b = jb, .prio = priority(jd.kind) });
    }
    std.mem.sort(Cand, cands.items, {}, struct {
        fn less(_: void, x: Cand, y: Cand) bool {
            return x.prio < y.prio;
        }
    }.less);
    const root = try a.alloc(usize, n + 1);
    for (root, 0..) |*r, i| r.* = i;
    const find = struct {
        fn f(r: []usize, x0: usize) usize {
            var x = x0;
            while (r[x] != x) {
                r[x] = r[r[x]];
                x = r[x];
            }
            return x;
        }
    }.f;
    var tree: std.ArrayList(Cand) = .empty;
    var closures: std.ArrayList(Cand) = .empty;
    for (cands.items) |cd| {
        const ra = find(root, cd.a);
        const rb = find(root, cd.b);
        if (ra == rb) {
            try closures.append(a, cd);
        } else {
            root[ra] = rb;
            try tree.append(a, cd);
        }
    }
    // 给树定方向：从地面出发，再从每个没连到地面的组的根（骨盆或第一个零件）出发
    const edge = try a.alloc(?Edge, n);
    @memset(edge, null);
    const visited = try a.alloc(bool, n + 1);
    @memset(visited, false);
    const children = try a.alloc(std.ArrayList(usize), n + 1);
    @memset(children, .empty);
    var tops: std.ArrayList(usize) = .empty; // 没连到地面的组的根（零件下标）
    var queue: std.ArrayList(usize) = .empty;
    const pelvis: ?usize = if (d.gait) |g| indexOf(d, g.pelvis) else null;
    var start: usize = 0;
    while (true) {
        // 下一个出发点：先是地面，然后是骨盆，然后是第一个没走到的零件
        const s0: usize = if (!visited[0]) 0 else if (pelvis != null and !visited[pelvis.? + 1]) pelvis.? + 1 else blk: {
            while (start < n and visited[start + 1]) start += 1;
            if (start == n) break;
            break :blk start + 1;
        };
        visited[s0] = true;
        if (s0 != 0) try tops.append(a, s0 - 1);
        queue.clearRetainingCapacity();
        try queue.append(a, s0);
        var head: usize = 0;
        while (head < queue.items.len) : (head += 1) {
            const u = queue.items[head];
            for (tree.items) |t| {
                const v = if (t.a == u) t.b else if (t.b == u) t.a else continue;
                if (visited[v]) continue;
                visited[v] = true;
                edge[v - 1] = .{ .joint = t.joint, .parent = if (u == 0) null else u - 1 };
                try children[u].append(a, v - 1);
                try queue.append(a, v);
            }
        }
    }
    // 写 XML
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    const exported = try a.alloc(Exported, d.joints.len);
    @memset(exported, .{});
    var c: Ctx = .{ .a = a, .w = w, .d = d, .built = built, .part_body = part_body, .p = p, .q = q, .edge = edge, .children = children, .exported = exported, .notes = &notes };
    const g = d.study.gravity;
    var mass: f64 = 0;
    if (built.study) |s| for (s.part_mass) |m| {
        mass += m;
    };
    try w.print("<!-- zig-world mech 导出（docs/design/mech.md）：长度 m、质量 kg；{d} 个零件，总质量 {d:.3} kg -->\n<mujoco model=\"{f}\">\n", .{ n, mass, attr(model) });
    try w.writeAll("  <compiler angle=\"radian\" autolimits=\"true\"/>\n");
    try w.print("  <option timestep=\"0.001\" gravity=\"{f}\"/>\n", .{meters(g)});
    try w.writeAll("  <asset>\n");
    for (built.bodies.items) |b| {
        try w.print("    <material name=\"{f}\" rgba=\"{d} {d} {d} 1\"/>\n", .{ attr(b.name), b.color[0], b.color[1], b.color[2] });
        try w.print("    <mesh name=\"{f}\" inertia=\"exact\" vertex=\"", .{attr(b.name)});
        for (b.positions.items, 0..) |v, k| try w.print("{s}{d} {d} {d}", .{ if (k > 0) " " else "", v[0] / 1000, v[1] / 1000, v[2] / 1000 });
        try w.writeAll("\" face=\"");
        for (b.triangles.items, 0..) |t, k| try w.print("{s}{d} {d} {d}", .{ if (k > 0) " " else "", t[0], t[1], t[2] });
        try w.writeAll("\"/>\n");
    }
    try w.writeAll("  </asset>\n  <worldbody>\n");
    if (d.study.ground) |z| try w.print("    <geom name=\"ground\" type=\"plane\" size=\"0 0 1\" pos=\"0 0 {d}\" rgba=\"0.75 0.77 0.8 1\" contype=\"0\" conaffinity=\"3\"/>\n", .{z / 1000});
    for (children[0].items) |i| try c.body(i, 2);
    for (tops.items) |i| try c.body(i, 2);
    try w.writeAll("  </worldbody>\n");
    // 闭环和关系
    var eq: std.Io.Writer.Allocating = .init(a);
    const ew = &eq.writer;
    for (closures.items) |cd| {
        const j = cd.joint orelse continue; // 两个固定在地面的零件：本来就都在地面上
        const jd = d.joints[j];
        const b1 = if (jd.a) |x| x else "world";
        switch (jd.kind) {
            .fixed => try ew.print("    <weld name=\"{f}\" body1=\"{f}\" body2=\"{f}\"/>\n", .{ attr(c.jointName(j)), attr(b1), attr(jd.b) }),
            .revolute, .ball, .universal => {
                try ew.print("    <connect name=\"{f}\" body1=\"{f}\" body2=\"{f}\" anchor=\"{f}\"/>\n", .{ attr(c.jointName(j)), attr(b1), attr(jd.b), meters(jd.origin_a) });
                if (jd.kind != .ball) try c.note("「{s}」（{s}）是闭环里的，写成 connect（只约束点重合，轴的方向靠环里别的关节）", .{ c.jointName(j), assembly.kindName(jd.kind) });
            },
            else => try c.note("「{s}」（{s}）是闭环里的，MJCF 的 equality 表达不了，没导出", .{ c.jointName(j), assembly.kindName(jd.kind) }),
        }
    }
    for (d.relations) |r| {
        const j1 = jointIndex(d, r.joint1);
        const j2 = if (r.kind == .screw) j1 else jointIndex(d, r.joint2);
        const e1 = if (j1) |x| exported[x] else Exported{};
        const e2 = if (j2) |x| exported[x] else Exported{};
        // 关节 2 的坐标 = k × 关节 1 的坐标（MuJoCo 里写成 joint1 = poly(joint2)）
        const pr: struct { out: ?[]const u8, in: ?[]const u8, k: f64 } = switch (r.kind) {
            .gear => .{ .out = e2.hinge, .in = e1.hinge, .k = r.ratio },
            .rack => .{ .out = e2.slide, .in = e1.hinge, .k = r.ratio / 1000 },
            .screw => .{ .out = e1.slide, .in = e1.hinge, .k = r.ratio / 1000 },
            .linear => .{ .out = e2.slide, .in = e1.slide, .k = r.ratio },
        };
        if (r.carrier != null) {
            try c.note("行星齿轮的关系（{s} → {s}，行星架 {s}）要三个关节的线性关系，MJCF 的 joint equality 只能写两个，没导出", .{ r.joint1, r.joint2, r.carrier.? });
            continue;
        }
        if (pr.out == null or pr.in == null) {
            try c.note("关系 {t}（{s} → {s}）的关节没在树里或种类不对，没导出", .{ r.kind, r.joint1, r.joint2 });
            continue;
        }
        const k = pr.k * e1.sign * (if (r.kind == .screw) e1.sign else e2.sign);
        try ew.print("    <joint joint1=\"{f}\" joint2=\"{f}\" polycoef=\"0 {d} 0 0 0\"/>\n", .{ attr(pr.out.?), attr(pr.in.?), k });
    }
    if (eq.written().len > 0) try w.print("  <equality>\n{s}  </equality>\n", .{eq.written()});
    try w.writeAll("</mujoco>\n");
    if (d.drivers.len > 0 or d.gait != null or d.targets.len > 0 or d.actuators.len > 0)
        try notes.append(a, "驱动、步态、目标和作用器没导出：MuJoCo 里要自己加控制（actuator）");
    return .{ .xml = out.written(), .notes = notes.items };
}

fn jointIndex(d: *const assembly.Assembly, name: []const u8) ?usize {
    for (d.joints, 0..) |j, i| if (std.mem.eql(u8, j.name, name)) return i;
    return null;
}

fn unit(v: Vec3) Vec3 {
    const l = pose.len(v);
    return if (l > 0) v / pose.splat(l) else .{ 0, 0, 1 };
}

/// 和 v 垂直的一个方向
fn perpendicular(v: Vec3) Vec3 {
    const t: Vec3 = if (@abs(v[0]) < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    return pose.cross(v, t);
}

fn indent(w: *std.Io.Writer, depth: usize) !void {
    for (0..depth) |_| try w.writeAll("  ");
}

/// 写进 XML 属性的文字（转义 & < > "）
const Attr = struct {
    s: []const u8,
    pub fn format(x: Attr, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (x.s) |ch| switch (ch) {
            '&' => try w.writeAll("&amp;"),
            '<' => try w.writeAll("&lt;"),
            '>' => try w.writeAll("&gt;"),
            '"' => try w.writeAll("&quot;"),
            else => try w.writeByte(ch),
        };
    }
};
fn attr(s: []const u8) Attr {
    return .{ .s = s };
}

/// 三个数（空格分开，f32 的最短写法）；scale 把毫米换成米
const Nums = struct {
    v: [4]f64,
    len: usize,
    scale: f64,
    pub fn format(x: Nums, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (x.v[0..x.len], 0..) |e, k| {
            // 解出来的 1e-15 这类数值噪声写成 0
            const y: f32 = @floatCast(if (@abs(e) < 1e-9) 0 else e * x.scale);
            try w.print("{s}{d}", .{ if (k > 0) " " else "", y });
        }
    }
};
fn meters(v: Vec3) Nums {
    return .{ .v = .{ v[0], v[1], v[2], 0 }, .len = 3, .scale = 0.001 };
}
fn vec(v: Vec3) Nums {
    return .{ .v = .{ v[0], v[1], v[2], 0 }, .len = 3, .scale = 1 };
}
fn quat(q: pose.Quat) Nums {
    return .{ .v = q, .len = 4, .scale = 1 };
}

const testing = std.testing;

test "MJCF：示例导出——每个零件一个 body，闭环（曲柄滑块、白隼的液压缸）写成 equality、齿轮写成关系，两足的骨盆是带 freejoint 的根" {
    const gpa = testing.allocator;
    const Case = struct { name: []const u8, connects: usize, relations: usize, free: usize };
    const cases = [_]Case{
        .{ .name = "slider_crank", .connects = 1, .relations = 0, .free = 0 },
        .{ .name = "gear_pair", .connects = 0, .relations = 1, .free = 0 },
        .{ .name = "biped", .connects = 0, .relations = 0, .free = 1 },
        .{ .name = "mecha_falcon", .connects = 2, .relations = 0, .free = 1 },
    };
    const io = testing.io;
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, ".zig-cache/mjcf") catch {};
    for (cases) |cs| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try a.print("docs/examples/mech/{s}.mech", .{cs.name});
        const text = try cwd.readFileAlloc(io, path, a, .limited(1 << 20));
        var diag: @import("core").jsonc.Diagnostic = .{};
        const doc = try document.parse(a, text, &diag);
        var built = try document.build(gpa, &doc);
        defer built.deinit();
        const ex = try write(a, cs.name, &doc.assembly.?, &built);
        // 落一份给 MuJoCo 加载核对（不进仓库）
        cwd.writeFile(io, .{ .sub_path = try a.print(".zig-cache/mjcf/{s}.xml", .{cs.name}), .data = ex.xml }) catch {};
        const xml = ex.xml;
        try testing.expectEqual(doc.assembly.?.parts.len, std.mem.count(u8, xml, "<body "));
        try testing.expectEqual(std.mem.count(u8, xml, "<body "), std.mem.count(u8, xml, "</body>"));
        try testing.expectEqual(cs.connects, std.mem.count(u8, xml, "<connect "));
        try testing.expectEqual(cs.relations, std.mem.count(u8, xml, "<joint joint1="));
        try testing.expectEqual(cs.free, std.mem.count(u8, xml, "<freejoint/>"));
        try testing.expect(std.mem.find(u8, xml, "nan") == null);
        try testing.expect(std.mem.endsWith(u8, xml, "</mujoco>\n"));
    }
}
