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
//!
//! 导入（`read`，M6 的「MJCF 导入」）：MJCF → .mech 文档的全文，和导出反过来：
//! - body 树 → 零件（每个 body 一个体、一个零件，放置是参考姿态下的世界位姿）；body 里的关节 → 和父 body（或地面）之间的关节：
//!   hinge → 转动、slide → 滑动、ball → 球、同一点两个垂直的 hinge → 万向节、同轴 hinge + slide → 圆柱、没有关节 → 固定
//!   （直接在 worldbody 里是固定在地面）、free → 不加关节；关节的 range / stiffness / damping → 作用器的限位和弹簧阻尼；
//! - geom → 体的形状：球、圆柱、胶囊（圆柱 + 两个球）、长方体（斜放的写成矩形草图的拉伸）；椭球按平均半径的球、
//!   内联网格按包围盒近似（文件里的网格不读）；密度 0 的球是接触球（导出就是这么写的）；worldbody 里的 plane 是地面；
//!   密度按 geom 的 density / mass 和 body 的 inertial mass 算一个平均值（这边一个零件一个密度）；
//! - equality 的 connect → 球关节、weld → 固定、joint（一次的 polycoef）→ 关系；actuator 的 position / velocity → PD 作用器；
//! - default 类（含嵌套和 childclass）、compiler 的 angle（默认度）和 eulerseq、option 的 gravity 都认；
//!   传感器、肌腱、相机这些没有对应的，记进说明（写在文档开头的注释里）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const document = @import("document.zig");
const core = @import("core");
const xml = core.xml;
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
                try w.print("<joint name=\"{f}\" type=\"ball\" pos=\"{f}\"", .{ attr(name), meters(origin) });
                // 摆动限位 → range="0 角"：MuJoCo 的球关节限的是相对参考姿态的总转角（含扭转），近似；扭转限位写不出来
                if (jd.swing_limit) |sw| try w.print(" range=\"0 {d}\"", .{std.math.degreesToRadians(sw)});
                try w.writeAll("/>\n");
                if (jd.swing_limit != null) try c.note("关节「{s}」的摆动限位写成 MuJoCo 球关节的 range（那边限的是总转角，含扭转）", .{jd.name});
                if (jd.twist_limit != null) try c.note("关节「{s}」的扭转限位 MuJoCo 的球关节没有，没导出", .{jd.name});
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

// ─── 导入 ───

pub const Import = struct {
    /// .mech 文档的全文（开头的注释写了从哪导入、哪些没导入）
    text: []u8,
    /// 没导入的、近似了的东西（给人看的中文说明）
    notes: []const []const u8,
};

/// XML 的一个元素（读成树：默认类要看祖先的 childclass）
const Node = struct {
    name: []const u8,
    attrs: []const u8,
    parent: ?*Node = null,
    children: std.ArrayList(*Node) = .empty,

    fn first(n: *const Node, name: []const u8) ?*Node {
        for (n.children.items) |c| if (std.mem.eql(u8, c.name, name)) return c;
        return null;
    }
};

fn parseTree(a: Allocator, text: []const u8) !*Node {
    const root = try a.create(Node);
    root.* = .{ .name = "", .attrs = "" };
    var stack: std.ArrayList(*Node) = .empty;
    try stack.append(a, root);
    var r: xml.Reader = .{ .s = text };
    while (r.next()) |t| {
        const top = stack.items[stack.items.len - 1];
        if (t.close) {
            // 对不上的闭标签当成写错了、不理（不让整棵树错位）
            if (stack.items.len > 1 and std.mem.eql(u8, top.name, t.name)) _ = stack.pop();
            continue;
        }
        const n = try a.create(Node);
        n.* = .{ .name = t.name, .attrs = t.attrs, .parent = top };
        try top.children.append(a, n);
        if (!t.self_close) try stack.append(a, n);
    }
    return root;
}

/// 一个 default 类：各种元素的默认属性（原文），没写的顺着 parent 找
const Class = struct {
    parent: ?*const Class,
    elems: std.StringHashMapUnmanaged([]const u8) = .empty,
};

/// 导入的中间状态
const In = struct {
    a: Allocator,
    classes: std.StringHashMapUnmanaged(*Class) = .empty,
    /// compiler angle="degree"（MJCF 的默认）
    degrees: bool = true,
    eulerseq: []const u8 = "xyz",
    meshes: std.StringHashMapUnmanaged(*Node) = .empty,
    notes: std.ArrayList([]const u8) = .empty,
    /// 只说一次的说明
    noted: std.StringHashMapUnmanaged(void) = .empty,
    sketches: std.ArrayList(document.SketchDoc) = .empty,
    bodies: std.ArrayList(document.Body) = .empty,
    parts: std.ArrayList(assembly.Part) = .empty,
    joints: std.ArrayList(assembly.JointDoc) = .empty,
    actuators: std.ArrayList(assembly.ActuatorDoc) = .empty,
    relations: std.ArrayList(assembly.RelationDoc) = .empty,
    /// 各零件的参考姿态（mm），和 parts 对应
    p: std.ArrayList(Vec3) = .empty,
    q: std.ArrayList(pose.Quat) = .empty,
    /// MJCF 的关节名 → 这边的关节（只有一个 MJCF 关节对一个这边关节的才记：关系、作用器按它找）
    joint_of: std.StringHashMapUnmanaged(struct { name: []const u8, slide: bool }) = .empty,
    ground: ?f64 = null,
    gravity: [3]f64 = .{ 0, 0, -9810 },
    unnamed: usize = 0,

    fn note(r: *In, comptime fmt: []const u8, args: anytype) !void {
        try r.notes.append(r.a, try r.a.print(fmt, args));
    }

    /// 同一种东西只说一次
    fn noteOnce(r: *In, key: []const u8, comptime fmt: []const u8, args: anytype) !void {
        const e = try r.noted.getOrPut(r.a, key);
        if (!e.found_existing) try r.note(fmt, args);
    }

    /// 元素的属性：自己写的，没写就顺着默认类（class，没写是祖先 body 的 childclass，再没有是 main）找；解过实体
    fn get(r: *In, n: *const Node, key: []const u8) ?[]const u8 {
        const raw = xml.attr(n.attrs, key) orelse blk: {
            var c = r.classOf(n);
            while (c) |x| : (c = x.parent) if (x.elems.get(n.name)) |at| if (xml.attr(at, key)) |v| break :blk v;
            return null;
        };
        return xml.decode(r.a, raw) catch raw;
    }

    fn classOf(r: *In, n: *const Node) ?*const Class {
        if (xml.attr(n.attrs, "class")) |c| return r.classes.get(c);
        var p = n.parent;
        while (p) |x| : (p = x.parent) if (xml.attr(x.attrs, "childclass")) |c| return r.classes.get(c);
        return r.classes.get("main");
    }

    /// default 元素（可以嵌套）
    fn defaults(r: *In, n: *const Node, parent: ?*const Class) !void {
        const c = try r.a.create(Class);
        c.* = .{ .parent = parent };
        try r.classes.put(r.a, xml.attr(n.attrs, "class") orelse "main", c);
        for (n.children.items) |ch| {
            if (std.mem.eql(u8, ch.name, "default")) try r.defaults(ch, c) else try c.elems.put(r.a, ch.name, ch.attrs);
        }
    }

    fn num(r: *In, n: *const Node, key: []const u8, default: f64) f64 {
        const s = r.get(n, key) orelse return default;
        return std.fmt.parseFloat(f64, std.mem.trim(u8, s, " \t\r\n")) catch default;
    }

    /// 角度属性换成弧度
    fn rad(r: *const In, x: f64) f64 {
        return if (r.degrees) std.math.degreesToRadians(x) else x;
    }

    /// 位姿的转动：quat / axisangle / euler / xyaxes / zaxis（只认一种，同 MuJoCo）
    fn orientation(r: *In, n: *const Node) pose.Quat {
        if (r.get(n, "quat")) |s| if (nums(4, s)) |v| return pose.normalize(v);
        if (r.get(n, "axisangle")) |s| if (nums(4, s)) |v| return pose.axisAngle(unit(.{ v[0], v[1], v[2] }), r.rad(v[3]));
        if (r.get(n, "euler")) |s| if (nums(3, s)) |v| {
            var q = pose.identity;
            for (r.eulerseq[0..@min(3, r.eulerseq.len)], v) |ax, ang| {
                const axis: Vec3 = switch (std.ascii.toLower(ax)) {
                    'x' => .{ 1, 0, 0 },
                    'y' => .{ 0, 1, 0 },
                    else => .{ 0, 0, 1 },
                };
                const step = pose.axisAngle(axis, r.rad(ang));
                // 小写是跟着转的轴（右乘），大写是固定的轴（左乘）
                q = if (std.ascii.isLower(ax)) pose.mul(q, step) else pose.mul(step, q);
            }
            return q;
        };
        if (r.get(n, "xyaxes")) |s| if (nums(6, s)) |v| {
            const x = unit(.{ v[0], v[1], v[2] });
            const y0: Vec3 = .{ v[3], v[4], v[5] };
            const y = unit(y0 - x * pose.splat(pose.dot(x, y0)));
            return pose.fromAxes(x, y, pose.cross(x, y));
        };
        if (r.get(n, "zaxis")) |s| if (nums(3, s)) |v| return pose.fromTo(.{ 0, 0, 1 }, unit(v));
        return pose.identity;
    }

    fn mm(r: *In, n: *const Node, key: []const u8) Vec3 {
        const v = nums(3, r.get(n, key) orelse return .{ 0, 0, 0 }) orelse return .{ 0, 0, 0 };
        return @as(Vec3, v) * pose.splat(1000);
    }

    fn uniqueName(r: *In, given: ?[]const u8, kind: []const u8) ![]const u8 {
        if (given) |g| if (g.len > 0) return g;
        r.unnamed += 1;
        return r.a.print("{s}{d}", .{ kind, r.unnamed });
    }

    /// 一个零件的形状：它的 geom 们（体坐标）。质量和体积（kg、m³）累加到 mass / volume
    const Shapes = struct {
        list: std.ArrayList(document.Shape) = .empty,
        contacts: std.ArrayList([4]f64) = .empty,
        mass: f64 = 0,
        volume: f64 = 0,
        color: ?[3]f32 = null,
    };

    fn geom(r: *In, n: *const Node, part: []const u8, out: *Shapes) !void {
        const t = r.get(n, "type") orelse "sphere";
        const size = numsUpTo(3, r.get(n, "size") orelse "");
        var c = r.mm(n, "pos");
        var q = r.orientation(n);
        var half_len = size[1] * 1000; // 圆柱 / 胶囊的半长（mm）
        if (r.get(n, "fromto")) |s| if (nums(6, s)) |v| {
            const p1 = Vec3{ v[0], v[1], v[2] } * pose.splat(1000);
            const p2 = Vec3{ v[3], v[4], v[5] } * pose.splat(1000);
            c = (p1 + p2) * pose.splat(0.5);
            half_len = pose.len(p2 - p1) / 2;
            q = pose.fromTo(.{ 0, 0, 1 }, unit(p2 - p1));
        };
        const z = pose.rotate(q, .{ 0, 0, 1 });
        const density = r.num(n, "density", 1000);
        const radius = size[0] * 1000;
        var vol: f64 = 0; // m³
        if (std.mem.eql(u8, t, "sphere")) {
            // 密度 0 的球：接触球（导出的写法；半径 1 mm 的是点接触）
            if (density == 0) return out.contacts.append(r.a, .{ tidy1(c[0]), tidy1(c[1]), tidy1(c[2]), if (radius <= 1.0001) 0 else tidy1(radius) });
            try out.list.append(r.a, .{ .sphere = .{ .center = tidy(c), .radius = tidy1(radius) } });
            vol = 4.0 / 3.0 * std.math.pi * std.math.pow(f64, size[0], 3);
        } else if (std.mem.eql(u8, t, "cylinder") or std.mem.eql(u8, t, "capsule")) {
            try out.list.append(r.a, .{ .cylinder = .{ .center = tidy(c - z * pose.splat(half_len)), .axis = tidy(z), .radius = tidy1(radius), .height = tidy1(2 * half_len) } });
            vol = std.math.pi * size[0] * size[0] * 2 * half_len / 1000;
            if (std.mem.eql(u8, t, "capsule")) {
                for ([2]f64{ -1, 1 }) |sgn| try out.list.append(r.a, .{ .sphere = .{ .center = tidy(c + z * pose.splat(sgn * half_len)), .radius = tidy1(radius) } });
                vol += 4.0 / 3.0 * std.math.pi * std.math.pow(f64, size[0], 3);
            }
        } else if (std.mem.eql(u8, t, "box")) {
            const h = Vec3{ size[0], size[1], size[2] } * pose.splat(1000);
            try out.list.append(r.a, try r.box(part, c, q, h));
            vol = 8 * size[0] * size[1] * size[2];
        } else if (std.mem.eql(u8, t, "ellipsoid")) {
            const mean = (size[0] + size[1] + size[2]) / 3;
            try out.list.append(r.a, .{ .sphere = .{ .center = tidy(c), .radius = tidy1(mean * 1000) } });
            vol = 4.0 / 3.0 * std.math.pi * size[0] * size[1] * size[2];
            try r.noteOnce("ellipsoid", "椭球按平均半径的球导入", .{});
        } else if (std.mem.eql(u8, t, "mesh")) {
            const mesh_name = r.get(n, "mesh") orelse return;
            const m = r.meshes.get(mesh_name) orelse return r.note("网格「{s}」在 asset 里没有，跳过", .{mesh_name});
            const verts = xml.attr(m.attrs, "vertex") orelse return r.note("网格「{s}」在外部文件里（没读），跳过", .{mesh_name});
            const scale = nums(3, xml.attr(m.attrs, "scale") orelse "1 1 1") orelse .{ 1, 1, 1 };
            var lo: Vec3 = @splat(std.math.inf(f64));
            var hi: Vec3 = @splat(-std.math.inf(f64));
            var it = std.mem.tokenizeAny(u8, verts, " \t\r\n");
            var k: usize = 0;
            var cur: [3]f64 = undefined;
            while (it.next()) |tok| : (k += 1) {
                cur[k % 3] = (std.fmt.parseFloat(f64, tok) catch 0) * scale[k % 3];
                if (k % 3 == 2) {
                    lo = @min(lo, @as(Vec3, cur));
                    hi = @max(hi, @as(Vec3, cur));
                }
            }
            if (!(lo[0] <= hi[0])) return;
            const h = (hi - lo) * pose.splat(500);
            const mid = (hi + lo) * pose.splat(500);
            try out.list.append(r.a, try r.box(part, c + pose.rotate(q, mid), q, h));
            vol = 8 * h[0] * h[1] * h[2] / 1e9;
            try r.noteOnce("mesh", "网格 geom 按包围盒的长方体近似（质量按包围盒算）", .{});
        } else if (std.mem.eql(u8, t, "plane")) {
            return; // worldbody 里的地面另外处理；body 里的平面没有体积
        } else {
            return r.noteOnce(t, "geom 类型 {s} 不支持，跳过", .{t});
        }
        out.volume += vol;
        out.mass += if (r.get(n, "mass")) |s| std.fmt.parseFloat(f64, s) catch (density * vol) else density * vol;
        if (out.color == null) if (r.get(n, "rgba")) |s| if (nums(4, s)) |v| {
            out.color = .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]) };
        };
    }

    /// 长方体：正放的用 box，斜放的写成矩形草图沿法向拉伸（文档的 box 只有对齐坐标轴的）
    fn box(r: *In, part: []const u8, c: Vec3, q: pose.Quat, h: Vec3) !document.Shape {
        if (pose.len(pose.log(q)) < 1e-9) return .{ .box = .{ .min = tidy(c - h), .max = tidy(c + h) } };
        const name = try r.a.print("{s}·{d}", .{ part, r.sketches.items.len + 1 });
        const z = pose.rotate(q, .{ 0, 0, 1 });
        try r.sketches.append(r.a, .{
            .name = name,
            .plane = .{ .origin = tidy(c - z * pose.splat(h[2])), .x = tidy(pose.rotate(q, .{ 1, 0, 0 })), .normal = tidy(z) },
            .points = try r.a.dupe([2]f64, &.{ .{ -tidy1(h[0]), -tidy1(h[1]) }, .{ tidy1(h[0]), -tidy1(h[1]) }, .{ tidy1(h[0]), tidy1(h[1]) }, .{ -tidy1(h[0]), tidy1(h[1]) } }),
            .lines = try r.a.dupe([2]u32, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 } }),
        });
        return .{ .extrude = .{ .sketch = name, .distance = tidy1(2 * h[2]) } };
    }

    /// 一个 body（和它的子树）：parent 是父零件（null 是地面），p0 / q0 是父坐标系的世界位姿
    fn body(r: *In, n: *const Node, parent: ?usize, p0: Vec3, q0: pose.Quat) !void {
        const name = try r.uniqueName(r.get(n, "name"), "body");
        const p = p0 + pose.rotate(q0, r.mm(n, "pos"));
        const q = pose.mul(q0, r.orientation(n));
        var shapes: Shapes = .{};
        var joints: std.ArrayList(*const Node) = .empty;
        var inertial_mass: ?f64 = null;
        for (n.children.items) |ch| {
            if (std.mem.eql(u8, ch.name, "geom")) try r.geom(ch, name, &shapes) else if (std.mem.eql(u8, ch.name, "joint") or std.mem.eql(u8, ch.name, "freejoint")) try joints.append(r.a, ch) else if (std.mem.eql(u8, ch.name, "inertial")) {
                inertial_mass = r.num(ch, "mass", 0);
            } else if (!std.mem.eql(u8, ch.name, "body")) try r.noteOnce(ch.name, "body 里的 <{s}> 没有对应的，没导入", .{ch.name});
        }
        if (shapes.list.items.len == 0) {
            // 没有外形的 body（只有 inertial 的中间环节）：放个小球当外形，质量按 inertial
            try shapes.list.append(r.a, .{ .sphere = .{ .radius = 5 } });
            shapes.volume = 4.0 / 3.0 * std.math.pi * 125e-9;
            try r.noteOnce("no geom", "没有 geom 的 body 放了半径 5 mm 的球当外形（如 {s}）", .{name});
        }
        if (inertial_mass) |m| {
            shapes.mass = m;
            try r.noteOnce("inertial", "inertial 只用了质量（密度 = 质量 / 外形体积），惯量按外形算", .{});
        }
        const density: f64 = if (shapes.volume > 0 and shapes.mass > 0) shapes.mass / shapes.volume * 1e-9 else 1e-6;
        try r.bodies.append(r.a, .{ .name = name, .shape = shapes.list.items[0], .unite = shapes.list.items[1..], .color = shapes.color });
        const rv = pose.log(q);
        const angle = pose.len(rv);
        const index = r.parts.items.len;
        try r.parts.append(r.a, .{
            .name = name,
            .body = name,
            .position = tidy(p),
            .axis = if (angle > 1e-12) tidy(rv / pose.splat(angle)) else .{ 0, 0, 1 },
            .angle = tidy1(std.math.radiansToDegrees(angle)),
            .density = density,
            .contacts = shapes.contacts.items,
            .grounded = parent == null and joints.items.len == 0,
        });
        try r.p.append(r.a, p);
        try r.q.append(r.a, q);
        try r.bodyJoints(name, index, parent, joints.items);
        for (n.children.items) |ch| if (std.mem.eql(u8, ch.name, "body")) try r.body(ch, index, p, q);
    }

    /// 世界里的点 / 方向换到零件 i（null 是地面：就是世界）的体坐标
    fn toPart(r: *const In, i: ?usize, w: Vec3, point: bool) [3]f64 {
        const k = i orelse return tidy(w);
        const inv = pose.conj(r.q.items[k]);
        return tidy(pose.rotate(inv, if (point) w - r.p.items[k] else w));
    }

    /// body 里的关节 → 父零件和它之间的一个关节
    fn bodyJoints(r: *In, part: []const u8, child: usize, parent: ?usize, list: []const *const Node) !void {
        const pname: ?[]const u8 = if (parent) |k| r.parts.items[k].name else null;
        const qc = r.q.items[child];
        const pc = r.p.items[child];
        // 没有关节：焊在父零件上（在地面上的已经 grounded）
        if (list.len == 0) {
            if (parent == null) return;
            return r.joints.append(r.a, .{ .name = try r.a.print("{s}_weld", .{part}), .kind = .fixed, .a = pname, .b = part, .origin_a = r.toPart(parent, pc, true), .axis_a = r.toPart(parent, pose.rotate(qc, .{ 0, 0, 1 }), false), .xaxis_a = r.toPart(parent, pose.rotate(qc, .{ 1, 0, 0 }), false) });
        }
        const Mj = struct { kind: []const u8, pos: Vec3, axis: Vec3, node: *const Node };
        var mj: std.ArrayList(Mj) = .empty;
        for (list) |n| {
            const kind = if (std.mem.eql(u8, n.name, "freejoint")) "free" else r.get(n, "type") orelse "hinge";
            try mj.append(r.a, .{ .kind = kind, .pos = r.mm(n, "pos"), .axis = unit(nums(3, r.get(n, "axis") orelse "0 0 1") orelse .{ 0, 0, 1 }), .node = n });
        }
        const j0 = mj.items[0];
        if (std.mem.eql(u8, j0.kind, "free")) {
            if (mj.items.len > 1) try r.note("{s}：free 和别的关节写在一起，只当成自由的", .{part});
            return;
        }
        const name = try r.uniqueName(r.get(j0.node, "name"), "joint");
        const world = pc + pose.rotate(qc, j0.pos);
        var jd: assembly.JointDoc = .{ .name = name, .kind = .revolute, .a = pname, .b = part, .origin_a = r.toPart(parent, world, true), .origin_b = tidy(j0.pos), .axis_a = r.toPart(parent, pose.rotate(qc, j0.axis), false), .axis_b = tidy(j0.axis) };
        const is = struct {
            fn f(x: Mj, k: []const u8) bool {
                return std.mem.eql(u8, x.kind, k);
            }
        }.f;
        const same_pos = mj.items.len < 2 or pose.len(mj.items[1].pos - j0.pos) < 1e-6;
        if (mj.items.len == 1) {
            jd.kind = if (is(j0, "slide")) .slider else if (is(j0, "ball")) .ball else .revolute;
            try r.joint_of.put(r.a, r.get(j0.node, "name") orelse name, .{ .name = name, .slide = jd.kind == .slider });
            if (jd.kind == .ball) try r.ballProperties(&jd, j0.node) else try r.jointProperties(name, j0.node, jd.kind == .slider);
        } else if (mj.items.len == 2 and same_pos and is(j0, "hinge") and is(mj.items[1], "hinge") and @abs(pose.dot(j0.axis, mj.items[1].axis)) < 1e-6) {
            // 万向节：第一个轴跟着父零件，第二个跟着自己
            jd.kind = .universal;
            jd.axis_b = tidy(mj.items[1].axis);
        } else if (mj.items.len == 2 and ((is(j0, "hinge") and is(mj.items[1], "slide")) or (is(j0, "slide") and is(mj.items[1], "hinge"))) and @abs(pose.dot(j0.axis, mj.items[1].axis)) > 1 - 1e-6) {
            jd.kind = .cylindrical;
        } else if (mj.items.len == 3 and same_pos and is(j0, "hinge") and is(mj.items[1], "hinge") and is(mj.items[2], "hinge")) {
            jd.kind = .ball;
            try r.note("{s}：同一点三个 hinge 导成球关节", .{part});
        } else {
            jd.kind = if (is(j0, "slide")) .slider else if (is(j0, "ball")) .ball else .revolute;
            try r.note("{s}：{d} 个关节的组合没有对应的，只导入了第一个（{s}）", .{ part, mj.items.len, name });
        }
        try r.joints.append(r.a, jd);
    }

    /// 关节的限位和弹簧阻尼 → 一个作用器（角度按度，位移 mm、N/mm）
    fn jointProperties(r: *In, name: []const u8, n: *const Node, slide: bool) !void {
        var ac: assembly.ActuatorDoc = .{ .joint = name, .coordinate = if (slide) .displacement else .angle };
        var any = false;
        const limited = r.get(n, "limited") orelse "auto";
        if (!std.mem.eql(u8, limited, "false")) if (r.get(n, "range")) |s| if (nums(2, s)) |v| if (v[0] < v[1]) {
            const k: f64 = if (slide) 1000 else if (r.degrees) 1 else std.math.deg_per_rad;
            ac.lower = v[0] * k;
            ac.upper = v[1] * k;
            any = true;
        };
        // 滑动的 N/m → N/mm
        const per: f64 = if (slide) 1e-3 else 1;
        ac.stiffness = r.num(n, "stiffness", 0) * per;
        ac.damping = r.num(n, "damping", 0) * per;
        any = any or ac.stiffness != 0 or ac.damping != 0;
        if (any) try r.actuators.append(r.a, ac);
    }

    /// 球关节的 range（MuJoCo 是 [0, 最大转角]，相对参考姿态的总转角）→ 摆动限位（这边的圆锥摆角，不含扭转：近似，记进说明）。
    /// 原来走 jointProperties，把它当成「转角」作用器的限位，球关节没有那个转角，意思不对
    fn ballProperties(r: *In, jd: *assembly.JointDoc, n: *const Node) !void {
        if (std.mem.eql(u8, r.get(n, "limited") orelse "auto", "false")) return;
        const s = r.get(n, "range") orelse return;
        const v = nums(2, s) orelse return;
        if (!(v[1] > 0)) return;
        jd.swing_limit = v[1] * (if (r.degrees) @as(f64, 1) else std.math.deg_per_rad);
        try r.note("关节「{s}」：球关节的 range 是总转角，导成摆动限位（圆锥，不含扭转）", .{jd.name});
    }

    /// worldbody：平面是地面，其余直接写在里面的 geom 合成一个固定的零件「地面」
    fn worldbody(r: *In, n: *const Node) !void {
        var shapes: Shapes = .{};
        for (n.children.items) |ch| {
            if (std.mem.eql(u8, ch.name, "geom")) {
                if (std.mem.eql(u8, r.get(ch, "type") orelse "", "plane")) {
                    r.ground = r.mm(ch, "pos")[2];
                    if (pose.len(pose.log(r.orientation(ch))) > 1e-9) try r.note("斜的地面按水平的导入（z = {d} mm）", .{r.ground.?});
                } else try r.geom(ch, "地面", &shapes);
            } else if (std.mem.eql(u8, ch.name, "body")) {
                try r.body(ch, null, .{ 0, 0, 0 }, pose.identity);
            } else try r.noteOnce(ch.name, "worldbody 里的 <{s}> 没有对应的，没导入", .{ch.name});
        }
        if (shapes.list.items.len == 0) return;
        try r.bodies.append(r.a, .{ .name = "地面", .shape = shapes.list.items[0], .unite = shapes.list.items[1..], .color = shapes.color });
        try r.parts.append(r.a, .{ .name = "地面", .body = "地面", .grounded = true });
        try r.p.append(r.a, .{ 0, 0, 0 });
        try r.q.append(r.a, pose.identity);
    }

    fn partIndex(r: *const In, name: []const u8) ?usize {
        for (r.parts.items, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return i;
        return null;
    }

    /// equality：connect → 球关节、weld → 固定、joint → 关系
    fn equality(r: *In, n: *const Node) !void {
        for (n.children.items, 0..) |e, k| {
            const ename = r.get(e, "name") orelse try r.a.print("{s}{d}", .{ e.name, k + 1 });
            if (std.mem.eql(u8, e.name, "connect") or std.mem.eql(u8, e.name, "weld")) {
                const b1 = r.get(e, "body1") orelse continue;
                const b2 = r.get(e, "body2") orelse "world";
                const ia: ?usize = if (std.mem.eql(u8, b1, "world")) null else r.partIndex(b1) orelse continue;
                const ib: usize = r.partIndex(b2) orelse continue;
                const pa: ?[]const u8 = if (ia) |x| r.parts.items[x].name else null;
                if (std.mem.eql(u8, e.name, "connect")) {
                    // anchor 是 body1 坐标里的点
                    const anchor = r.mm(e, "anchor");
                    const w = if (ia) |x| r.p.items[x] + pose.rotate(r.q.items[x], anchor) else anchor;
                    try r.joints.append(r.a, .{ .name = ename, .kind = .ball, .a = pa, .b = r.parts.items[ib].name, .origin_a = tidy(anchor), .origin_b = r.toPart(ib, w, true) });
                } else {
                    const qb = r.q.items[ib];
                    try r.joints.append(r.a, .{ .name = ename, .kind = .fixed, .a = pa, .b = r.parts.items[ib].name, .origin_a = r.toPart(ia, r.p.items[ib], true), .axis_a = r.toPart(ia, pose.rotate(qb, .{ 0, 0, 1 }), false), .xaxis_a = r.toPart(ia, pose.rotate(qb, .{ 1, 0, 0 }), false) });
                }
            } else if (std.mem.eql(u8, e.name, "joint")) {
                // joint1 = c0 + c1 · joint2（导出是这么写的：这边的「关节 2 = ratio × 关节 1」）
                const out = r.joint_of.get(r.get(e, "joint1") orelse continue) orelse continue;
                const in = r.joint_of.get(r.get(e, "joint2") orelse continue) orelse continue;
                const coef = numsUpTo(5, r.get(e, "polycoef") orelse "0 1 0 0 0");
                if (coef[2] != 0 or coef[3] != 0 or coef[4] != 0) try r.note("关节的 equality「{s}」不是一次的，只用了一次项", .{ename});
                const rel: ?assembly.RelationDoc = if (!in.slide and !out.slide)
                    .{ .kind = .gear, .joint1 = in.name, .joint2 = out.name, .ratio = coef[1] }
                else if (!in.slide and out.slide)
                    .{ .kind = .rack, .joint1 = in.name, .joint2 = out.name, .ratio = coef[1] * 1000 }
                else if (in.slide and out.slide)
                    .{ .kind = .linear, .joint1 = in.name, .joint2 = out.name, .ratio = coef[1] }
                else
                    null;
                if (rel) |x| try r.relations.append(r.a, x) else try r.note("关节的 equality「{s}」（滑动带转动）没有对应的关系，没导入", .{ename});
            } else try r.noteOnce(e.name, "equality 里的 <{s}> 没有对应的，没导入", .{e.name});
        }
    }

    /// actuator：position → PD（kp、kv），velocity → 速度控制（kd）；motor 这类要控制输入的没有对应的
    fn actuator(r: *In, n: *const Node) !void {
        for (n.children.items) |e| {
            const jn = r.get(e, "joint") orelse {
                try r.noteOnce("actuator target", "只导入了作用在关节上的 actuator", .{});
                continue;
            };
            const j = r.joint_of.get(jn) orelse continue;
            const per: f64 = if (j.slide) 1e-3 else 1;
            var ac: assembly.ActuatorDoc = .{ .joint = j.name, .coordinate = if (j.slide) .displacement else .angle };
            if (std.mem.eql(u8, e.name, "position")) {
                ac.kp = r.num(e, "kp", 1) * per;
                ac.kd = r.num(e, "kv", 0) * per;
            } else if (std.mem.eql(u8, e.name, "velocity")) {
                ac.kd = r.num(e, "kv", 1) * per;
            } else {
                try r.noteOnce(e.name, "actuator <{s}> 要控制输入，这边没有对应的（可以改成驱动或作用器），没导入", .{e.name});
                continue;
            }
            if (r.get(e, "forcerange")) |s| if (nums(2, s)) |v| {
                ac.max_effort = @max(@abs(v[0]), @abs(v[1]));
            };
            try r.actuators.append(r.a, ac);
        }
    }
};

/// 把 MJCF 转成 .mech 文档（a 分配，调用方用 arena）。没有 <mujoco> 时 error.NotMjcf
pub fn read(a: Allocator, text: []const u8) !Import {
    const root = try parseTree(a, text);
    const mj = root.first("mujoco") orelse return error.NotMjcf;
    var r: In = .{ .a = a };
    for (mj.children.items) |ch| if (std.mem.eql(u8, ch.name, "default")) try r.defaults(ch, null);
    if (mj.first("compiler")) |c| {
        if (xml.attr(c.attrs, "angle")) |s| r.degrees = !std.mem.eql(u8, s, "radian");
        if (xml.attr(c.attrs, "eulerseq")) |s| r.eulerseq = s;
    }
    if (mj.first("option")) |o| if (xml.attr(o.attrs, "gravity")) |s| if (nums(3, s)) |g| {
        r.gravity = @as(Vec3, g) * pose.splat(1000);
    };
    for (mj.children.items) |ch| if (std.mem.eql(u8, ch.name, "asset")) for (ch.children.items) |m| if (std.mem.eql(u8, m.name, "mesh")) {
        try r.meshes.put(a, xml.attr(m.attrs, "name") orelse continue, m);
    };
    for (mj.children.items) |ch| if (std.mem.eql(u8, ch.name, "worldbody")) try r.worldbody(ch);
    for (mj.children.items) |ch| {
        if (std.mem.eql(u8, ch.name, "equality")) try r.equality(ch) else if (std.mem.eql(u8, ch.name, "actuator")) try r.actuator(ch) else if (std.mem.eql(u8, ch.name, "tendon") or std.mem.eql(u8, ch.name, "sensor") or std.mem.eql(u8, ch.name, "contact") or std.mem.eql(u8, ch.name, "keyframe") or std.mem.eql(u8, ch.name, "include")) {
            try r.note("<{s}> 没有对应的，没导入", .{ch.name});
        }
    }
    if (r.parts.items.len == 0) return error.EmptyModel;
    const doc: document.Document = .{
        .tessellation = 0.2,
        .sketches = r.sketches.items,
        .bodies = r.bodies.items,
        .assembly = .{
            .parts = r.parts.items,
            .joints = r.joints.items,
            .relations = r.relations.items,
            .actuators = r.actuators.items,
            // 动力学：导进来就能看到它在重力下怎么动（没有驱动时运动学算例是静止的）
            .study = .{ .mode = .dynamic, .duration = 2, .step = 0.01, .gravity = r.gravity, .ground = r.ground },
        },
    };
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    const model = if (xml.attr(mj.attrs, "model")) |m| try xml.decode(a, m) else "";
    try w.print("// 从 MuJoCo 模型「{s}」导入（mjcf.read）：{d} 个零件、{d} 个关节\n", .{ model, r.parts.items.len, r.joints.items.len });
    for (r.notes.items) |nt| try w.print("// - {s}\n", .{nt});
    try core.typed.encode(w, doc, .{ .skip_defaults = true });
    try w.writeByte('\n');
    return .{ .text = out.written(), .notes = r.notes.items };
}

/// 写进文档的数去掉变换留下的噪声（249.99999999999997、2.8e-14）：按 1e-9 取整，-0 写成 0
fn tidy1(x: f64) f64 {
    return @round(x * 1e9) / 1e9 + 0.0;
}
fn tidy(v: Vec3) [3]f64 {
    return .{ tidy1(v[0]), tidy1(v[1]), tidy1(v[2]) };
}

/// 正好 n 个数（空格分开）；个数不对或写错是 null
fn nums(comptime n: usize, s: []const u8) ?[n]f64 {
    var out: [n]f64 = undefined;
    var it = std.mem.tokenizeAny(u8, s, " \t\r\n");
    for (&out) |*x| x.* = std.fmt.parseFloat(f64, it.next() orelse return null) catch return null;
    if (it.next() != null) return null;
    return out;
}

/// 最多 n 个数，没写的是 0（size、polycoef 这类可以少写）
fn numsUpTo(comptime n: usize, s: []const u8) [n]f64 {
    var out: [n]f64 = @splat(0);
    var it = std.mem.tokenizeAny(u8, s, " \t\r\n");
    for (&out) |*x| x.* = std.fmt.parseFloat(f64, it.next() orelse break) catch 0;
    return out;
}

const testing = std.testing;

test "MJCF 导入：球关节的 range（总转角）导成摆动限位，不再变成转角作用器的限位" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const im = try read(a,
        \\<mujoco><compiler angle="degree"/><worldbody>
        \\  <body name="head" pos="0 0 1"><joint name="neck" type="ball" range="0 45"/><geom size="0.1"/></body>
        \\</worldbody></mujoco>
    );
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try document.parse(a, im.text, &diag);
    const asm_doc = doc.assembly.?;
    try testing.expectEqual(@as(usize, 1), asm_doc.joints.len);
    try testing.expectEqual(mb_joint.Kind.ball, asm_doc.joints[0].kind);
    try testing.expectEqual(@as(f64, 45), asm_doc.joints[0].swing_limit.?);
    try testing.expectEqual(@as(usize, 0), asm_doc.actuators.len);
}

test "MJCF 导入：默认类和 childclass、fromto 胶囊、斜放的长方体、滑动带限位、自由体的接触球、connect、作用器；建得出来、能装配" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\<mujoco model="test&amp;arm">
        \\  <compiler angle="degree"/>
        \\  <option gravity="0 0 -9.81"/>
        \\  <default>
        \\    <joint damping="0.5"/>
        \\    <default class="link"><geom type="capsule" size="0.02" density="2000"/></default>
        \\  </default>
        \\  <worldbody>
        \\    <geom type="plane" size="1 1 0.1" pos="0 0 -0.5"/>
        \\    <geom name="post" type="box" size="0.05 0.05 0.2" pos="0.5 0 0" euler="0 0 45"/>
        \\    <body name="upper" childclass="link">
        \\      <joint name="shoulder" axis="0 1 0" range="-90 90"/>
        \\      <geom fromto="0 0 0 0.3 0 0"/>
        \\      <body name="lower" pos="0.3 0 0">
        \\        <joint name="elbow" axis="0 1 0"/>
        \\        <geom fromto="0 0 0 0.25 0 0" rgba="0.8 0.2 0.2 1"/>
        \\      </body>
        \\    </body>
        \\    <body name="cart" pos="0 0.3 0">
        \\      <joint name="rail" type="slide" axis="1 0 0" range="-0.2 0.2"/>
        \\      <geom type="box" size="0.05 0.03 0.02"/>
        \\    </body>
        \\    <body name="ball" pos="0 -0.3 0.2"><freejoint/><geom size="0.03"/><geom size="0.001" density="0"/></body>
        \\  </worldbody>
        \\  <equality><connect body1="lower" body2="cart" anchor="0.25 0 0"/></equality>
        \\  <actuator><position joint="elbow" kp="10"/><motor joint="shoulder"/></actuator>
        \\  <sensor><jointpos joint="elbow"/></sensor>
        \\</mujoco>
    ;
    const im = try read(a, src);
    var diag: core.jsonc.Diagnostic = .{};
    const doc = document.parse(a, im.text, &diag) catch |err| {
        std.log.warn("{s}\n{s}", .{ diag.message(), im.text });
        return err;
    };
    const asm_doc = doc.assembly.?;
    try testing.expectEqual(@as(usize, 5), asm_doc.parts.len);
    try testing.expectEqualStrings("地面", asm_doc.parts[4].name);
    try testing.expect(asm_doc.parts[4].grounded);
    try testing.expectApproxEqAbs(@as(f64, 300), asm_doc.parts[1].position[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 2e-6), asm_doc.parts[0].density, 1e-12);
    try testing.expectEqual(@as(usize, 1), asm_doc.parts[3].contacts.len);
    try testing.expectEqual(@as(f64, -500), asm_doc.study.ground.?);
    try testing.expectEqual(@as(f64, -9810), asm_doc.study.gravity[2]);
    // 关节：肩、肘（转动）、导轨（滑动）、connect（球）
    const kinds = [_]mb_joint.Kind{ .revolute, .revolute, .slider, .ball };
    try testing.expectEqual(kinds.len, asm_doc.joints.len);
    for (asm_doc.joints, kinds) |j, k| try testing.expectEqual(k, j.kind);
    try testing.expect(asm_doc.joints[0].a == null);
    try testing.expectEqualStrings("upper", asm_doc.joints[1].a.?);
    // 作用器：肩（限位 ±90° + 阻尼）、肘（阻尼）、导轨（±200 mm + 阻尼 0.5 N·s/m = 5e-4 N·s/mm）、肘的 PD；motor 没导入
    try testing.expectEqual(@as(usize, 4), asm_doc.actuators.len);
    try testing.expectEqual(@as(f64, 90), asm_doc.actuators[0].upper.?);
    try testing.expectEqual(@as(f64, 200), asm_doc.actuators[2].upper.?);
    try testing.expectApproxEqAbs(@as(f64, 5e-4), asm_doc.actuators[2].damping, 1e-12);
    try testing.expectEqual(@as(f64, 10), asm_doc.actuators[3].kp);
    // 胶囊 = 圆柱 + 两个球；斜放的柱子写成草图拉伸
    try testing.expectEqual(@as(usize, 2), doc.bodies[0].unite.len);
    try testing.expectEqual(@as(usize, 1), doc.sketches.len);
    try testing.expect(doc.bodies[4].shape == .extrude);
    var saw_motor = false;
    var saw_sensor = false;
    for (im.notes) |nt| {
        saw_motor = saw_motor or std.mem.find(u8, nt, "motor") != null;
        saw_sensor = saw_sensor or std.mem.find(u8, nt, "sensor") != null;
    }
    try testing.expect(saw_motor and saw_sensor);
    // 建得出来、装配得上：两节臂 2 + 小车 1 + 自由球 6，connect 去掉 2（臂和小车都在 y = 0 的平面里，y 那行冗余）
    var built = try document.build(gpa, &doc);
    defer built.deinit();
    const s = built.study.?;
    // 装配上了、算出了整段（自由球在下落，关节力矩报告会说「没有支撑」：那是对的，不当失败）
    try testing.expect(s.frames.len > 100);
    try testing.expectEqual(@as(usize, 7), s.mobility);
}

test "MJCF 导入：导出的齿轮副再导回来，零件、齿轮关系、自由度和原来的一样" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/gear_pair.mech", a, .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try document.parse(a, text, &diag);
    var built = try document.build(gpa, &doc);
    defer built.deinit();
    const ex = try write(a, "gear_pair", &doc.assembly.?, &built);
    const im = try read(a, ex.xml);
    const back = try document.parse(a, im.text, &diag);
    try testing.expectEqual(doc.assembly.?.parts.len, back.assembly.?.parts.len);
    try testing.expectEqual(@as(usize, 1), back.assembly.?.relations.len);
    try testing.expectApproxEqAbs(doc.assembly.?.relations[0].ratio, back.assembly.?.relations[0].ratio, 1e-6);
    var rebuilt = try document.build(gpa, &back);
    defer rebuilt.deinit();
    try testing.expect(rebuilt.study.?.problem == null);
    try testing.expectEqual(built.study.?.mobility, rebuilt.study.?.mobility);
}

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
        const out = ex.xml;
        try testing.expectEqual(doc.assembly.?.parts.len, std.mem.count(u8, out, "<body "));
        try testing.expectEqual(std.mem.count(u8, out, "<body "), std.mem.count(u8, out, "</body>"));
        try testing.expectEqual(cs.connects, std.mem.count(u8, out, "<connect "));
        try testing.expectEqual(cs.relations, std.mem.count(u8, out, "<joint joint1="));
        try testing.expectEqual(cs.free, std.mem.count(u8, out, "<freejoint/>"));
        try testing.expect(std.mem.find(u8, out, "nan") == null);
        try testing.expect(std.mem.endsWith(u8, out, "</mujoco>\n"));
    }
}
