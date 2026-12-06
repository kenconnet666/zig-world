//! 运动算例的回放：一行时间轴（播放 / 暂停、拖到某个时刻、机构和驱动后的自由度、各驱动当时的力 / 力矩、能量），
//! 和当前时刻各零件的实例（交给 View3d 画）。时间跟界面时钟走（播放时每帧按真实经过的时间前进，到头回到开始）。
//! 时间轴上的「拖动」开关：视口里按住零件拖，机构按关节跟着走（Drag）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit");
const assembly = @import("assembly.zig");
const view3d = @import("view3d.zig");
const render = @import("render");
const pose = @import("physics").multibody.pose;
const Vec3 = @Vector(3, f64);

pub const Playback = struct {
    /// 当前时刻（s）
    t: f32 = 0,
    playing: bool = false,
    /// 上一帧的界面时间（播放时算经过了多久）
    last: ?f64 = null,
    /// 爆炸图：零件从装配的中心沿各自中心的方向推开，距离是离中心距离的这么多倍（0 是装好的样子）
    explode: f32 = 0,
    drag: Drag = .{},

    /// 现在显示的各零件姿态：拖过就是拖出来的，否则是时刻 t 的那一帧
    pub fn shown(p: *const Playback, r: *const assembly.Result) ?assembly.Pose {
        if (p.drag.current()) |x| if (x.positions.len == r.part_body.len) return x;
        const f = r.frameAt(p.t) orelse return null;
        return f.placement();
    }
};

/// 视口里拖机构（M4）：拖动模式下左键按在零件上拖它，按到的点跟着指针走（在过这一点、正对视线的平面上），
/// 其余零件按关节和关系跟着解（assembly.drag：够不着就停在最近处）。拖出的姿态替换回放的那一帧显示；
/// 动了时间轴、点播放、重新建模就丢掉。按在空白处照样转视角
pub const Drag = struct {
    /// 拖动模式（时间轴上的开关）
    on: bool = false,
    grab: ?Grab = null,
    /// 拖出的各零件姿态（gpa）；空是没拖过
    positions: std.ArrayList([3]f64) = .empty,
    rotations: std.ArrayList(pose.Quat) = .empty,

    /// 按住的零件、体坐标里按到的点、拖动平面（过按到的世界点，法向是按下时的视线）、上次求解的目标（指针没动不再解）
    pub const Grab = struct { part: usize, local: [3]f64, point: [3]f64, normal: [3]f64, last: ?[3]f64 = null };

    pub fn deinit(d: *Drag, gpa: Allocator) void {
        d.positions.deinit(gpa);
        d.rotations.deinit(gpa);
    }

    /// 丢掉拖出的姿态（回到回放）
    pub fn clear(d: *Drag) void {
        d.positions.clearRetainingCapacity();
        d.rotations.clearRetainingCapacity();
        d.grab = null;
    }

    /// 拖出的姿态；没拖过 null
    pub fn current(d: *const Drag) ?assembly.Pose {
        if (d.positions.items.len == 0) return null;
        return .{ .positions = d.positions.items, .rotations = d.rotations.items };
    }

    /// 按下：零件 part 上的世界点 at 被按住（now 是现在显示的姿态，view_dir 是视线方向）
    pub fn begin(d: *Drag, part: usize, at: [3]f64, now: assembly.Pose, view_dir: [3]f64) void {
        if (part >= now.positions.len) return;
        const local = pose.rotate(pose.conj(now.rotations[part]), @as(Vec3, at) - @as(Vec3, now.positions[part]));
        d.grab = .{ .part = part, .local = local, .point = at, .normal = view_dir };
    }

    /// 拖着：视线（origin、dir）和拖动平面的交点是目标，从 now 出发求解、换上新姿态。视线和平面平行时不动
    pub fn move(d: *Drag, gpa: Allocator, doc: *const assembly.Assembly, body_names: []const []const u8, meshes: []const assembly.Mesh, now: assembly.Pose, origin: [3]f64, dir: [3]f64) !void {
        const g = &(d.grab orelse return);
        const n: Vec3 = g.normal;
        const den = @reduce(.Add, @as(Vec3, dir) * n);
        if (@abs(den) < 1e-9) return;
        const s = @reduce(.Add, (@as(Vec3, g.point) - @as(Vec3, origin)) * n) / den;
        const target: [3]f64 = @as(Vec3, origin) + @as(Vec3, dir) * @as(Vec3, @splat(s));
        if (g.last) |l| if (@reduce(.And, @as(Vec3, l) == @as(Vec3, target))) return;
        g.last = target;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const next = try assembly.drag(gpa, arena.allocator(), doc, body_names, meshes, now, g.part, g.local, target);
        // now 可能就是这两个列表：先解完再换
        d.positions.clearRetainingCapacity();
        d.rotations.clearRetainingCapacity();
        try d.positions.appendSlice(gpa, next.positions);
        try d.rotations.appendSlice(gpa, next.rotations);
    }
};

/// 时间轴；推进播放的时间（播放时要求下一帧接着画）
pub fn bar(g: *kit.Gui, p: *Playback, r: *const assembly.Result, doc: ?*const assembly.Assembly) void {
    const drivers: []const assembly.DriverDoc = if (doc) |x| x.drivers else &.{};
    const actuators: []const assembly.ActuatorDoc = if (doc) |x| x.actuators else &.{};
    const now = g.input().time;
    const end: f32 = if (r.frames.len > 0) @floatCast(r.frames[r.frames.len - 1].t) else 0;
    if (p.playing) {
        if (p.last) |l| p.t += @floatCast(now - l);
        if (p.t > end) p.t = 0;
        p.last = now;
        g.core.wakeAt(now + 1.0 / 120.0);
    } else p.last = null;
    const row = g.flex(.{ .layout = .{ .direction = .row, .gap = .sm, .padding = .{ .x = .sm, .y = .xxs }, .align_items = .center, .shrink = .off } });
    defer row.end();
    {
        const b = g.iconButton(if (p.playing) "暂停" else "播放", if (p.playing) &kit.lucide.pause else &kit.lucide.play, .{ .variant = .ghost, .size = .sm });
        if (b.clicked) {
            p.playing = !p.playing;
            p.last = null;
            p.drag.clear();
        }
    }
    {
        const b = g.iconButton("拖动机构", &kit.lucide.hand, .{ .variant = if (p.drag.on) .soft else .ghost, .tone = if (p.drag.on) .accent else .neutral, .size = .sm });
        g.tooltip(b, if (p.drag.on) "拖动机构：开（按住零件拖，其余零件按关节跟着走；按空白处转视角）" else "拖动机构：关", .{});
        if (b.clicked) {
            p.drag.on = !p.drag.on;
            if (!p.drag.on) p.drag.clear();
        }
    }
    {
        const w = g.flex(.{ .layout = .{ .grow = .on, .min_width = .none } });
        defer w.end();
        if (g.slider("时刻", &p.t, .{ .min = 0, .max = @max(end, 1e-3), .step = 0.001 }).changed) {
            p.playing = false;
            p.drag.clear();
        }
    }
    {
        _ = g.text("爆炸", .{ .size = .sm, .tone = .muted });
        var o: kit.flex.Props = .{ .layout = .{ .shrink = .off } };
        o.raw = .{ .width_px = 96 };
        const w = g.flex(o);
        defer w.end();
        _ = g.slider("爆炸", &p.explode, .{ .min = 0, .max = 1.5, .step = 0.01 });
    }
    var text: std.Io.Writer.Allocating = .init(g.core.arena());
    const wr = &text.writer;
    wr.print("{d:.2} / {d:.2} s · 自由度 {d}（机构 {d}）", .{ p.t, end, r.dof, r.mobility }) catch {};
    // 拖过：显示的是拖出来的姿态，不是这一帧（力、能量不对应，不写）
    if (p.drag.current() != null) {
        wr.print(" · 拖动中（动时间轴回到算例）", .{}) catch {};
    } else if (r.frameAt(p.t)) |f| {
        for (f.efforts, 0..) |e, i| {
            const d = if (i < drivers.len) drivers[i] else null;
            const unit = if (d != null and d.?.coordinate == .displacement) "N" else "N·m";
            wr.print(" · {s} {d:.3} {s}", .{ if (d) |x| x.joint else "驱动", e, unit }) catch {};
        }
        for (f.actuator_efforts, 0..) |e, i| {
            const ad = if (i < actuators.len) actuators[i] else null;
            const unit = if (ad != null and ad.?.coordinate == .displacement) "N" else "N·m";
            wr.print(" · {s}（作用器）{d:.3} {s}", .{ if (ad) |x| x.joint else "?", e, unit }) catch {};
        }
        wr.print(" · 能量 {d:.3} J", .{f.energy}) catch {};
        if (f.balance) |b| wr.print(" · ZMP 裕度 {d:.0} mm{s}", .{ b.margin, if (b.margin < 0) "（会翻倒）" else "" }) catch {};
    }
    _ = g.text(text.written(), .{ .size = .sm, .tone = .muted, .mono = true });
}

/// 时刻 t 的平衡叠加线（世界坐标，两两一段）：支撑多边形（裕度为正绿、负红）、ZMP 的十字、质心到地面的竖线（黄）
pub fn balanceLines(a: Allocator, r: *const assembly.Result, t: f32, ground: f64) []const render.Lines {
    const f = r.frameAt(t) orelse return &.{};
    const b = f.balance orelse return &.{};
    const z: f32 = @floatCast(ground + 0.5);
    var out: std.ArrayList(render.Lines) = .empty;
    var poly: std.ArrayList([3]f32) = .empty;
    for (b.support, 0..) |p, i| {
        const q = b.support[(i + 1) % b.support.len];
        poly.appendSlice(a, &.{ .{ @floatCast(p[0]), @floatCast(p[1]), z }, .{ @floatCast(q[0]), @floatCast(q[1]), z } }) catch return &.{};
    }
    const ok = b.margin >= 0;
    out.append(a, .{ .points = poly.items, .color = if (ok) .{ 0.3, 0.9, 0.4, 1 } else .{ 1, 0.3, 0.25, 1 }, .on_top = true }) catch return &.{};
    var marks: std.ArrayList([3]f32) = .empty;
    if (b.zmp) |p| {
        const x: f32 = @floatCast(p[0]);
        const y: f32 = @floatCast(p[1]);
        const k: f32 = 15;
        marks.appendSlice(a, &.{ .{ x - k, y, z }, .{ x + k, y, z }, .{ x, y - k, z }, .{ x, y + k, z } }) catch return &.{};
    }
    out.append(a, .{ .points = marks.items, .color = if (ok) .{ 0.3, 0.9, 0.4, 1 } else .{ 1, 0.3, 0.25, 1 }, .on_top = true }) catch return &.{};
    const c = b.com;
    const com_line = a.dupe([3]f32, &.{ .{ @floatCast(c[0]), @floatCast(c[1]), @floatCast(c[2]) }, .{ @floatCast(c[0]), @floatCast(c[1]), z } }) catch return &.{};
    out.append(a, .{ .points = com_line, .color = .{ 1, 0.85, 0.2, 1 }, .on_top = true }) catch return &.{};
    return out.items;
}

/// 一个零件在整段算例里的轨迹（体原点走过的折线，两两一段，画在最上面）；回放到的地方画一个小十字
pub fn trajectory(a: Allocator, r: *const assembly.Result, part: usize, t: f32) []const render.Lines {
    if (r.frames.len < 2 or part >= r.part_body.len) return &.{};
    var path: std.ArrayList([3]f32) = .empty;
    for (r.frames[0 .. r.frames.len - 1], r.frames[1..]) |f0, f1| {
        const p0 = f0.positions[part];
        const p1 = f1.positions[part];
        path.appendSlice(a, &.{ .{ @floatCast(p0[0]), @floatCast(p0[1]), @floatCast(p0[2]) }, .{ @floatCast(p1[0]), @floatCast(p1[1]), @floatCast(p1[2]) } }) catch return &.{};
    }
    var mark: std.ArrayList([3]f32) = .empty;
    if (r.frameAt(t)) |f| {
        const p = f.positions[part];
        const x: f32 = @floatCast(p[0]);
        const y: f32 = @floatCast(p[1]);
        const z: f32 = @floatCast(p[2]);
        const k: f32 = 12;
        mark.appendSlice(a, &.{ .{ x - k, y, z }, .{ x + k, y, z }, .{ x, y - k, z }, .{ x, y + k, z }, .{ x, y, z - k }, .{ x, y, z + k } }) catch return &.{};
    }
    return a.dupe(render.Lines, &.{
        .{ .points = path.items, .color = .{ 0.2, 0.85, 0.95, 1 }, .on_top = true },
        .{ .points = mark.items, .color = .{ 1, 1, 1, 1 }, .on_top = true },
    }) catch &.{};
}

test "拖动机构：按住曲柄末端、视线打在拖动平面上的一点，末端到那里；指针没动不再解；clear 丢掉拖出的姿态（动时间轴、播放、重新建模时调）" {
    const testing = std.testing;
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const meshes = [_]assembly.Mesh{try assembly.boxMesh(arena.allocator(), .{ 0, -5, -5 }, .{ 100, 5, 5 })};
    const names = [_][]const u8{"曲柄"};
    const doc: assembly.Assembly = .{
        .parts = &.{.{ .name = "曲柄", .body = "曲柄" }},
        .joints = &.{.{ .name = "主轴", .kind = .revolute, .b = "曲柄", .axis_a = .{ 0, 1, 0 }, .axis_b = .{ 0, 1, 0 } }},
    };
    var d: Drag = .{ .on = true };
    defer d.deinit(gpa);
    const start: assembly.Pose = .{ .positions = &.{.{ 0, 0, 0 }}, .rotations = &.{.{ 1, 0, 0, 0 }} };
    // 从 +y 往 -y 看：拖动平面是 y = 0；视线从 (0, 500, 100) 打下来，交点 (0, 0, 100)
    d.begin(0, .{ 100, 0, 0 }, start, .{ 0, -1, 0 });
    try testing.expectEqual(@as(usize, 0), d.grab.?.part);
    try d.move(gpa, &doc, &names, &meshes, start, .{ 0, 500, 100 }, .{ 0, -1, 0 });
    const p = d.current().?;
    const tip = @as(Vec3, p.positions[0]) + pose.rotate(p.rotations[0], .{ 100, 0, 0 });
    try testing.expectApproxEqAbs(@as(f64, 0), tip[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 100), tip[2], 1e-6);
    // 指针没动：不重解（姿态的存储不变）
    const before = d.positions.items.ptr;
    try d.move(gpa, &doc, &names, &meshes, p, .{ 0, 500, 100 }, .{ 0, -1, 0 });
    try testing.expectEqual(before, d.positions.items.ptr);
    d.clear();
    try testing.expect(d.current() == null and d.grab == null);
}

/// 各零件按姿态 p 的实例（arena 分配）。explode > 0 时按爆炸图推开：零件的中心是体的包围盒中心（bounds 按体的下标），
/// 装配的中心是各零件中心的平均
pub fn instances(a: Allocator, r: *const assembly.Result, p: assembly.Pose, explode: f32, bounds: []const [2][3]f64) ?[]const view3d.Instance {
    const n = r.part_body.len;
    if (p.positions.len != n) return null;
    const out = a.alloc(view3d.Instance, n) catch return null;
    for (out, r.part_body, 0..) |*o, body, i| o.* = .{ .body = @intCast(body), .transform = assembly.transform(p, i) };
    if (explode <= 0 or n == 0) return out;
    const centers = a.alloc([3]f32, n) catch return out;
    var mean: [3]f32 = .{ 0, 0, 0 };
    for (out, centers) |o, *c| {
        const bb = if (o.body < bounds.len) bounds[o.body] else [2][3]f64{ @splat(0), @splat(0) };
        const local: [3]f32 = .{ @floatCast((bb[0][0] + bb[1][0]) / 2), @floatCast((bb[0][1] + bb[1][1]) / 2), @floatCast((bb[0][2] + bb[1][2]) / 2) };
        // 变换是列主序：世界点 = M[0..3] x + M[4..7] y + M[8..11] z + M[12..15]
        const m = o.transform;
        for (0..3) |k| c[k] = m[k] * local[0] + m[4 + k] * local[1] + m[8 + k] * local[2] + m[12 + k];
        for (0..3) |k| mean[k] += c[k] / @as(f32, @floatFromInt(n));
    }
    for (out, centers) |*o, c| for (0..3) |k| {
        o.transform[12 + k] += explode * (c[k] - mean[k]);
    };
    return out;
}
