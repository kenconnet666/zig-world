//! 草图模式：在视口里画草图、拖点、加约束（docs/design/mech.md 的「草图模式的方案」）。
//! 整体建模在后台线程，画草图要每帧反馈：编辑器在界面线程上持有自己的一份草图（点、线、圆、圆弧、约束），
//! 改了就用 document.buildSketch 重新求解、生成叠加线（小草图毫秒级）；一笔画完、松开拖动、改完约束时设 `commit`，
//! 调用方把 `view()` 写回文本（edit.Op.set_sketch）、后台重建体。
//!
//! 交互（同 Fusion 360 / Onshape 的习惯）：选择工具下点实体选中（Shift 加选）、按在点上拖动就是拖点（求解器的 drag）、
//! 按在空白处拖动转 / 平移视角；线工具连续点击画折线（点回起点闭合、Esc 结束）；矩形、圆各点两下；圆弧点圆心、起点、终点。
//! 尺寸约束的数字叠在视口上（dimensionLabels）。
//! 靠近已有的点（8 像素）就重合到它（捕捉），接近水平 / 竖直（3°）的线自动加水平 / 竖直（推断约束）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const ui = @import("ui");
const kit = @import("kit");
const cad = @import("physics").cad;
const render = @import("render");
const document = @import("document.zig");
const view3d = @import("view3d.zig");
const SketchDoc = document.SketchDoc;
const Constraint = cad.sketch.Constraint;
const Plane = cad.sketch.Plane;
const Vec3 = @Vector(3, f64);

pub const Tool = enum { select, line, rectangle, circle, arc, spline };

/// 草图里的一个实体（下标）
pub const Entity = union(enum) {
    point: u32,
    line: u32,
    circle: u32,
    arc: u32,
    spline: u32,

    fn eql(a: Entity, b: Entity) bool {
        return std.meta.eql(a, b);
    }
};

/// 一帧的输入：视口里的指针（View3d.draw 的返回值）、相机、Esc / Delete
pub const Input = struct {
    camera: render.Camera,
    at: ?[2]f64 = null,
    size: [2]f64,
    press_started: bool = false,
    held: bool = false,
    clicked: bool = false,
    released: bool = false,
    shift: bool = false,
    escape: bool = false,
    delete: bool = false,
    /// 物理像素 / 逻辑像素：at、size 是物理像素，捕捉距离按逻辑像素乘上它
    scale: f64 = 1,
};

/// 捕捉到点、选中实体的像素距离（逻辑像素）
const snap_px = 8;
const pick_px = 6;
/// 推断水平 / 竖直的角度（弧度）
const infer_angle = std.math.degreesToRadians(3.0);

pub const Editor = struct {
    gpa: Allocator,
    /// 文档里第几个草图
    index: usize,
    name: []u8,
    plane: Plane,
    points: std.ArrayList([2]f64) = .empty,
    lines: std.ArrayList([2]u32) = .empty,
    circles: std.ArrayList(SketchDoc.Circle) = .empty,
    arcs: std.ArrayList(SketchDoc.Arc) = .empty,
    /// 样条（控制点下标的切片归编辑器所有）
    splines: std.ArrayList(SketchDoc.Spline) = .empty,
    constraints: std.ArrayList(Constraint) = .empty,
    /// 样条工具正在点的控制点（点回最后一个点、Esc、换工具时完成）
    spline_pts: std.ArrayList(u32) = .empty,
    /// 解好的草图和按约束状态分好的线段（null：建不出来，比如下标错了）
    built: ?document.BuiltSketch = null,
    tool: Tool = .select,
    selection: std.ArrayList(Entity) = .empty,
    /// 指针下的实体、指针在草图上的位置（草图坐标）
    hover: ?Entity = null,
    hover_uv: ?[2]f64 = null,
    /// 线工具：上一个点（接着画）和这一串的第一个点（点回它就闭合）
    chain: ?u32 = null,
    chain_first: ?u32 = null,
    /// 这一串画了线还没写回：一串结束（闭合、Esc、换工具）时才写回，画到一半不触发重建
    chain_dirty: bool = false,
    /// 矩形的第一个角、圆心：草图坐标和捕捉到的已有点
    anchor: ?[2]f64 = null,
    anchor_point: ?u32 = null,
    /// 圆弧工具：点过圆心（anchor）之后的起点
    arc_start: ?u32 = null,
    /// 正在拖的点、这次拖动动过没有
    dragging: ?u32 = null,
    drag_moved: bool = false,
    /// 改完了一步：调用方写回文本后清掉
    commit: bool = false,
    /// 进草图前的相机（完成时恢复）
    saved_camera: ?render.Camera = null,

    pub fn init(gpa: Allocator, index: usize, d: *const SketchDoc) !Editor {
        var e: Editor = .{ .gpa = gpa, .index = index, .name = try gpa.dupe(u8, d.name), .plane = d.plane };
        errdefer e.deinit();
        try e.points.appendSlice(gpa, d.points);
        try e.lines.appendSlice(gpa, d.lines);
        try e.circles.appendSlice(gpa, d.circles);
        try e.arcs.appendSlice(gpa, d.arcs);
        for (d.splines) |sp| try e.splines.append(gpa, .{ .points = try gpa.dupe(u32, sp.points) });
        try e.constraints.appendSlice(gpa, d.constraints);
        e.rebuild();
        return e;
    }

    pub fn deinit(e: *Editor) void {
        const gpa = e.gpa;
        if (e.built) |*b| b.deinit(gpa);
        gpa.free(e.name);
        e.points.deinit(gpa);
        e.lines.deinit(gpa);
        e.circles.deinit(gpa);
        e.arcs.deinit(gpa);
        for (e.splines.items) |sp| gpa.free(sp.points);
        e.splines.deinit(gpa);
        e.spline_pts.deinit(gpa);
        e.constraints.deinit(gpa);
        e.selection.deinit(gpa);
    }

    /// 现在的草图（切片指向编辑器自己的列表：下一次修改前有效）
    pub fn view(e: *const Editor) SketchDoc {
        return .{ .name = e.name, .plane = e.plane, .points = e.points.items, .lines = e.lines.items, .circles = e.circles.items, .arcs = e.arcs.items, .splines = e.splines.items, .constraints = e.constraints.items };
    }

    /// 重新求解：解出来的位置写回点和半径（下一次从这里开始，拖动、加约束都接着现在的样子）
    pub fn rebuild(e: *Editor) void {
        if (e.built) |*b| b.deinit(e.gpa);
        e.built = null;
        const d = e.view();
        var b = document.buildSketch(e.gpa, &d) catch |err| {
            std.log.warn("mech sketch: build: {t}", .{err});
            return;
        };
        if (b.converged) e.takeSolution(&b.sketch);
        e.built = b;
    }

    fn takeSolution(e: *Editor, s: *const cad.sketch.Sketch) void {
        for (e.points.items, 0..) |*p, i| p.* = s.point(@enumFromInt(i));
        for (e.circles.items, 0..) |*c, i| c.radius = s.radius(@enumFromInt(i));
    }

    /// 欠约束的自由度、矛盾的约束个数（建不出来时 null）
    pub fn status(e: *const Editor) ?struct { dof: usize, conflicts: usize, converged: bool } {
        const b = e.built orelse return null;
        return .{ .dof = b.dof, .conflicts = b.conflicts, .converged = b.converged };
    }

    // ─── 坐标 ───

    fn world(e: *const Editor, uv: [2]f64) Vec3 {
        return e.plane.at(uv);
    }

    /// 视口里的像素 → 草图坐标（视线和草图平面的交点；视线和平面平行时 null）
    fn toSketch(e: *const Editor, in: Input, px: [2]f64) ?[2]f64 {
        const r = in.camera.ray(px, in.size);
        const n: Vec3 = e.plane.normal;
        const o: Vec3 = e.plane.origin;
        const denom = @reduce(.Add, r.dir * n);
        if (@abs(denom) < 1e-12) return null;
        const t = @reduce(.Add, (o - r.origin) * n) / denom;
        const w = r.origin + r.dir * @as(Vec3, @splat(t));
        const rel = w - o;
        return .{ @reduce(.Add, rel * @as(Vec3, e.plane.x)), @reduce(.Add, rel * e.plane.yAxis()) };
    }

    fn toScreen(e: *const Editor, in: Input, uv: [2]f64) ?[2]f64 {
        return in.camera.project(e.world(uv), in.size);
    }

    // ─── 拾取 ───

    /// 像素 px 附近的实体：点优先（snap_px 以内），其次线、圆、圆弧（pick_px 以内），取最近的
    fn hit(e: *const Editor, in: Input, px: [2]f64, skip_point: ?u32) ?Entity {
        var best: ?Entity = null;
        var best_d: f64 = snap_px * in.scale;
        for (e.points.items, 0..) |p, i| {
            if (skip_point == @as(u32, @intCast(i))) continue;
            const s = e.toScreen(in, p) orelse continue;
            const d = std.math.hypot(s[0] - px[0], s[1] - px[1]);
            if (d < best_d) {
                best_d = d;
                best = .{ .point = @intCast(i) };
            }
        }
        if (best != null) return best;
        best_d = pick_px * in.scale;
        for (e.lines.items, 0..) |l, i| {
            const a = e.toScreen(in, e.points.items[l[0]]) orelse continue;
            const b = e.toScreen(in, e.points.items[l[1]]) orelse continue;
            const d = segmentDistance(px, a, b);
            if (d < best_d) {
                best_d = d;
                best = .{ .line = @intCast(i) };
            }
        }
        // 圆和圆弧：按草图坐标量到圆周的距离，再换成像素（草图平面正对着时准确，斜着看是近似）
        const uv = e.toSketch(in, px) orelse return best;
        const per_px = pixelSize(e, in);
        for (e.circles.items, 0..) |c, i| {
            const ctr = e.points.items[c.center];
            const d = @abs(std.math.hypot(uv[0] - ctr[0], uv[1] - ctr[1]) - c.radius) / per_px;
            if (d < best_d) {
                best_d = d;
                best = .{ .circle = @intCast(i) };
            }
        }
        for (e.arcs.items, 0..) |a, i| {
            const ctr = e.points.items[a.center];
            const p0 = e.points.items[a.start];
            const p1 = e.points.items[a.end];
            const r = std.math.hypot(p0[0] - ctr[0], p0[1] - ctr[1]);
            const d = @abs(std.math.hypot(uv[0] - ctr[0], uv[1] - ctr[1]) - r) / per_px;
            if (d < best_d and onArc(ctr, p0, p1, uv)) {
                best_d = d;
                best = .{ .arc = @intCast(i) };
            }
        }
        // 样条：采样成折线、按屏幕距离
        for (e.splines.items, 0..) |sp, i| {
            var prev: ?[2]f64 = null;
            for (0..33) |k| {
                const q = e.toScreen(in, e.splineAt(sp, @as(f64, @floatFromInt(k)) / 32)) orelse continue;
                if (prev) |pp| {
                    const d = segmentDistance(px, pp, q);
                    if (d < best_d) {
                        best_d = d;
                        best = .{ .spline = @intCast(i) };
                    }
                }
                prev = q;
            }
        }
        return best;
    }

    /// 样条在 t 处的点（控制点按现在的位置）
    fn splineAt(e: *const Editor, sp: SketchDoc.Spline, t: f64) [2]f64 {
        var buf: [60][2]f64 = undefined;
        const n = @min(sp.points.len, buf.len);
        for (buf[0..n], sp.points[0..n]) |*b, p| b.* = e.points.items[p];
        return cad.sketch.Sketch.evalSpline(buf[0..n], t);
    }

    // ─── 修改 ───

    fn addPoint(e: *Editor, uv: [2]f64) !u32 {
        try e.points.append(e.gpa, uv);
        return @intCast(e.points.items.len - 1);
    }

    /// 在 uv 放一个点，或者用捕捉到的已有点
    fn pointAt(e: *Editor, uv: [2]f64, snapped: ?Entity) !u32 {
        if (snapped) |s| if (s == .point) return s.point;
        return e.addPoint(uv);
    }

    /// 加一条线；接近水平 / 竖直时加上对应的约束
    fn addLine(e: *Editor, a: u32, b: u32) !void {
        try e.lines.append(e.gpa, .{ a, b });
        const l: cad.sketch.LineId = @enumFromInt(e.lines.items.len - 1);
        const pa = e.points.items[a];
        const pb = e.points.items[b];
        const ang = std.math.atan2(@abs(pb[1] - pa[1]), @abs(pb[0] - pa[0]));
        if (ang < infer_angle) try e.constraints.append(e.gpa, .{ .horizontal = l }) else if (ang > std.math.pi / 2.0 - infer_angle) try e.constraints.append(e.gpa, .{ .vertical = l });
    }

    pub fn addConstraint(e: *Editor, c: Constraint) !void {
        try e.constraints.append(e.gpa, c);
        e.rebuild();
        e.commit = true;
    }

    pub fn removeConstraint(e: *Editor, i: usize) void {
        if (i >= e.constraints.items.len) return;
        _ = e.constraints.orderedRemove(i);
        e.rebuild();
        e.commit = true;
    }

    pub fn setConstraint(e: *Editor, i: usize, c: Constraint) void {
        if (i >= e.constraints.items.len) return;
        e.constraints.items[i] = c;
        e.rebuild();
        e.commit = true;
    }

    /// 删掉选中的实体：连带删掉用到被删点的线 / 圆 / 圆弧、引用被删实体的约束，和因此不再被用到的端点；其余的下标重排
    pub fn deleteSelection(e: *Editor) !void {
        if (e.selection.items.len == 0) return;
        const gpa = e.gpa;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const np = e.points.items.len;
        const del_p = try a.alloc(bool, np);
        @memset(del_p, false);
        const del_l = try a.alloc(bool, e.lines.items.len);
        @memset(del_l, false);
        const del_c = try a.alloc(bool, e.circles.items.len);
        @memset(del_c, false);
        const del_a = try a.alloc(bool, e.arcs.items.len);
        @memset(del_a, false);
        const del_s = try a.alloc(bool, e.splines.items.len);
        @memset(del_s, false);
        for (e.selection.items) |s| switch (s) {
            .point => |i| del_p[i] = true,
            .line => |i| del_l[i] = true,
            .circle => |i| del_c[i] = true,
            .arc => |i| del_a[i] = true,
            .spline => |i| del_s[i] = true,
        };
        // 样条：删了控制点就整条删（不自动去掉一个控制点重新拟合：形状会突变）
        for (e.splines.items, del_s) |sp, *d| {
            for (sp.points) |p| d.* = d.* or del_p[p];
        }
        // 用到被删点的实体也删
        for (e.lines.items, del_l) |l, *d| d.* = d.* or del_p[l[0]] or del_p[l[1]];
        for (e.circles.items, del_c) |c, *d| d.* = d.* or del_p[c.center];
        for (e.arcs.items, del_a) |x, *d| d.* = d.* or del_p[x.center] or del_p[x.start] or del_p[x.end];
        // 被删实体的端点、圆心：没有别的实体再用到就一起删
        const used = try a.alloc(bool, np);
        @memset(used, false);
        for (e.lines.items, del_l) |l, d| if (!d) {
            used[l[0]] = true;
            used[l[1]] = true;
        };
        for (e.circles.items, del_c) |c, d| if (!d) {
            used[c.center] = true;
        };
        for (e.arcs.items, del_a) |x, d| if (!d) {
            used[x.center] = true;
            used[x.start] = true;
            used[x.end] = true;
        };
        for (e.splines.items, del_s) |sp, d| if (!d) for (sp.points) |p| {
            used[p] = true;
        };
        for (e.lines.items, del_l) |l, d| if (d) for (l) |p| {
            if (!used[p]) del_p[p] = true;
        };
        for (e.circles.items, del_c) |c, d| if (d and !used[c.center]) {
            del_p[c.center] = true;
        };
        for (e.arcs.items, del_a) |x, d| if (d) for ([_]u32{ x.center, x.start, x.end }) |p| {
            if (!used[p]) del_p[p] = true;
        };
        for (e.splines.items, del_s) |sp, d| if (d) for (sp.points) |p| {
            if (!used[p]) del_p[p] = true;
        };
        const maps: Maps = .{ .points = try remap(a, del_p), .lines = try remap(a, del_l), .circles = try remap(a, del_c), .arcs = try remap(a, del_a) };
        compact([2]f64, &e.points, del_p);
        compact([2]u32, &e.lines, del_l);
        compact(SketchDoc.Circle, &e.circles, del_c);
        compact(SketchDoc.Arc, &e.arcs, del_a);
        for (e.splines.items, del_s) |sp, d| if (d) gpa.free(sp.points);
        compact(SketchDoc.Spline, &e.splines, del_s);
        for (e.splines.items) |sp| for (@constCast(sp.points)) |*p| {
            p.* = maps.points[p.*].?;
        };
        for (e.lines.items) |*l| l.* = .{ maps.points[l[0]].?, maps.points[l[1]].? };
        for (e.circles.items) |*c| c.center = maps.points[c.center].?;
        for (e.arcs.items) |*x| x.* = .{ .center = maps.points[x.center].?, .start = maps.points[x.start].?, .end = maps.points[x.end].? };
        var w: usize = 0;
        for (e.constraints.items) |c| if (remapValue(Constraint, c, maps)) |nc| {
            e.constraints.items[w] = nc;
            w += 1;
        };
        e.constraints.shrinkRetainingCapacity(w);
        e.selection.clearRetainingCapacity();
        e.hover = null;
        e.endChain();
        e.rebuild();
        e.commit = true;
    }

    fn endChain(e: *Editor) void {
        // 样条工具：点了两个以上的控制点就加一条样条
        if (e.spline_pts.items.len >= 2) {
            if (e.gpa.dupe(u32, e.spline_pts.items)) |pts| {
                e.splines.append(e.gpa, .{ .points = pts }) catch e.gpa.free(pts);
                e.rebuild();
                e.commit = true;
            } else |_| {}
        }
        e.spline_pts.clearRetainingCapacity();
        if (e.chain_dirty) e.commit = true;
        e.chain_dirty = false;
        e.chain = null;
        e.chain_first = null;
        e.anchor = null;
        e.anchor_point = null;
        e.arc_start = null;
    }

    pub fn setTool(e: *Editor, t: Tool) void {
        e.tool = t;
        e.endChain();
    }

    fn isSelected(e: *const Editor, x: Entity) ?usize {
        for (e.selection.items, 0..) |s, i| if (s.eql(x)) return i;
        return null;
    }

    fn select(e: *Editor, x: ?Entity, add: bool) void {
        if (!add) e.selection.clearRetainingCapacity();
        const t = x orelse return;
        if (e.isSelected(t)) |i| {
            if (add) _ = e.selection.orderedRemove(i);
        } else e.selection.append(e.gpa, t) catch {};
    }

    // ─── 一帧 ───

    /// 处理这一帧的指针和按键；返回 true 表示这次按下被接住了（按在点上开始拖）：调用方设 View3d.captured，拖动不转视角
    pub fn frame(e: *Editor, in: Input) !bool {
        var captured = false;
        e.hover_uv = if (in.at) |p| e.toSketch(in, p) else null;
        e.hover = if (in.at) |p| e.hit(in, p, e.dragging) else null;
        if (in.escape) {
            if (e.chain != null or e.anchor != null or e.spline_pts.items.len > 0) e.endChain() else if (e.tool != .select) e.setTool(.select) else e.selection.clearRetainingCapacity();
        }
        if (in.delete) try e.deleteSelection();
        switch (e.tool) {
            .select => {
                if (in.press_started) if (e.hover) |h| if (h == .point) {
                    e.dragging = h.point;
                    e.drag_moved = false;
                    captured = true;
                };
                if (e.dragging) |p| {
                    if (in.held) {
                        if (e.hover_uv) |uv| if (e.built) |*b| {
                            const cur = e.points.items[p];
                            if (cur[0] != uv[0] or cur[1] != uv[1]) {
                                try b.sketch.drag(@enumFromInt(p), uv);
                                e.takeSolution(&b.sketch);
                                e.rebuild();
                                e.drag_moved = true;
                            }
                        };
                        captured = true;
                    }
                    if (in.released) {
                        e.dragging = null;
                        if (e.drag_moved) e.commit = true else e.select(.{ .point = p }, in.shift);
                        return captured;
                    }
                }
                if (in.clicked and e.dragging == null) e.select(e.hover, in.shift);
            },
            .line => if (in.clicked) if (e.hover_uv) |uv| {
                const p = try e.pointAt(uv, e.hover);
                if (e.chain) |from| {
                    if (from != p) try e.addLine(from, p);
                    e.rebuild();
                    e.chain_dirty = true;
                    // 点回这一串的起点：闭合，结束
                    if (e.chain_first == p) e.endChain() else e.chain = p;
                } else {
                    e.chain = p;
                    e.chain_first = p;
                }
            },
            .rectangle => if (in.clicked) if (e.hover_uv) |uv| {
                if (e.anchor) |c0| {
                    const p0 = e.anchor_point orelse try e.addPoint(c0);
                    const corner0 = e.points.items[p0];
                    const p2 = try e.pointAt(uv, e.hover);
                    const corner2 = e.points.items[p2];
                    const p1 = try e.addPoint(.{ corner2[0], corner0[1] });
                    const p3 = try e.addPoint(.{ corner0[0], corner2[1] });
                    const base: u32 = @intCast(e.lines.items.len);
                    try e.lines.appendSlice(e.gpa, &.{ .{ p0, p1 }, .{ p1, p2 }, .{ p2, p3 }, .{ p3, p0 } });
                    try e.constraints.appendSlice(e.gpa, &.{
                        .{ .horizontal = @enumFromInt(base) },
                        .{ .vertical = @enumFromInt(base + 1) },
                        .{ .horizontal = @enumFromInt(base + 2) },
                        .{ .vertical = @enumFromInt(base + 3) },
                    });
                    e.endChain();
                    e.rebuild();
                    e.commit = true;
                } else {
                    e.anchor = uv;
                    e.anchor_point = if (e.hover) |h| (if (h == .point) h.point else null) else null;
                }
            },
            .circle => if (in.clicked) if (e.hover_uv) |uv| {
                if (e.anchor) |c0| {
                    const center = e.anchor_point orelse try e.addPoint(c0);
                    const c = e.points.items[center];
                    const r = std.math.hypot(uv[0] - c[0], uv[1] - c[1]);
                    if (r > 1e-9) {
                        try e.circles.append(e.gpa, .{ .center = center, .radius = r });
                        e.rebuild();
                        e.commit = true;
                    }
                    e.endChain();
                } else {
                    e.anchor = uv;
                    e.anchor_point = if (e.hover) |h| (if (h == .point) h.point else null) else null;
                }
            },
            // 样条：依次点控制点（捕捉已有的点），点回最后一个点完成
            .spline => if (in.clicked) if (e.hover_uv) |uv| {
                const p = try e.pointAt(uv, e.hover);
                const n = e.spline_pts.items.len;
                if (n > 0 and e.spline_pts.items[n - 1] == p) e.endChain() else try e.spline_pts.append(e.gpa, p);
            },
            // 圆心 → 起点 → 终点（从起点逆时针转到终点，同常见 CAD 的「圆心、起点、终点」圆弧）；终点投到半径上，捕捉到已有的点就用它
            .arc => if (in.clicked) if (e.hover_uv) |uv| {
                if (e.anchor) |c0| {
                    const center = e.anchor_point orelse try e.addPoint(c0);
                    e.anchor_point = center;
                    const c = e.points.items[center];
                    if (e.arc_start) |start| {
                        const s = e.points.items[start];
                        const r = std.math.hypot(s[0] - c[0], s[1] - c[1]);
                        const d = std.math.hypot(uv[0] - c[0], uv[1] - c[1]);
                        if (d > 1e-9) {
                            const snapped: ?u32 = if (e.hover) |h| (if (h == .point and h.point != start and h.point != center) h.point else null) else null;
                            const end = snapped orelse try e.addPoint(.{ c[0] + (uv[0] - c[0]) * r / d, c[1] + (uv[1] - c[1]) * r / d });
                            try e.arcs.append(e.gpa, .{ .center = center, .start = start, .end = end });
                            e.rebuild();
                            e.commit = true;
                        }
                        e.endChain();
                    } else {
                        const start = try e.pointAt(uv, e.hover);
                        if (start != center) e.arc_start = start;
                    }
                } else {
                    e.anchor = uv;
                    e.anchor_point = if (e.hover) |h| (if (h == .point) h.point else null) else null;
                }
            },
        }
        return captured;
    }

    // ─── 画 ───

    /// 叠加线：按约束状态着色的草图、点的小十字、悬停和选中的高亮、正在画的预览（per_px：一个像素的世界长度）
    pub fn overlays(e: *const Editor, a: Allocator, per_px: f64) ![]render.Lines {
        var out: std.ArrayList(render.Lines) = .empty;
        const colors = [3][4]f32{ .{ 0.3, 0.6, 1, 1 }, .{ 0.92, 0.93, 0.96, 1 }, .{ 1, 0.25, 0.2, 1 } };
        if (e.built) |*b| for (b.lines, colors) |l, c| if (l.items.len > 0) try out.append(a, .{ .points = l.items, .color = c });
        // 点：每个点一个小十字（4 像素）
        var marks: std.ArrayList([3]f32) = .empty;
        for (e.points.items) |p| try e.cross(a, &marks, p, 4 * per_px);
        if (marks.items.len > 0) try out.append(a, .{ .points = marks.items, .color = .{ 0.85, 0.87, 0.9, 1 } });
        // 样条的控制多边形（淡灰，拖控制点改形状时看得见）
        var polys: std.ArrayList([3]f32) = .empty;
        for (e.splines.items) |sp| for (sp.points[0 .. sp.points.len - 1], sp.points[1..]) |p, q| {
            try polys.append(a, document.toWorld(e.plane, e.points.items[p]));
            try polys.append(a, document.toWorld(e.plane, e.points.items[q]));
        };
        if (polys.items.len > 0) try out.append(a, .{ .points = polys.items, .color = .{ 0.5, 0.52, 0.56, 1 } });
        // 选中的（橙色）、悬停的（浅橙）
        var sel: std.ArrayList([3]f32) = .empty;
        for (e.selection.items) |s| try e.entitySegments(a, &sel, s, per_px);
        if (sel.items.len > 0) try out.append(a, .{ .points = sel.items, .color = .{ 1, 0.55, 0.1, 1 } });
        if (e.hover) |h| if (e.isSelected(h) == null) {
            var hov: std.ArrayList([3]f32) = .empty;
            try e.entitySegments(a, &hov, h, per_px);
            if (hov.items.len > 0) try out.append(a, .{ .points = hov.items, .color = .{ 1, 0.75, 0.45, 1 } });
        };
        // 预览：线的橡皮筋、矩形、圆
        if (e.hover_uv) |uv| {
            var pre: std.ArrayList([3]f32) = .empty;
            const target = if (e.hover) |h| (if (h == .point) e.points.items[h.point] else uv) else uv;
            if (e.chain) |from| {
                try pre.append(a, document.toWorld(e.plane, e.points.items[from]));
                try pre.append(a, document.toWorld(e.plane, target));
            }
            // 样条：控制多边形和接上指针的曲线
            if (e.spline_pts.items.len > 0) {
                var ctrl: std.ArrayList([2]f64) = .empty;
                for (e.spline_pts.items) |p| try ctrl.append(a, e.points.items[p]);
                try ctrl.append(a, target);
                for (ctrl.items[0 .. ctrl.items.len - 1], ctrl.items[1..]) |p, q| {
                    try pre.append(a, document.toWorld(e.plane, p));
                    try pre.append(a, document.toWorld(e.plane, q));
                }
                for (0..32) |k| for ([_]usize{ k, k + 1 }) |q| {
                    try pre.append(a, document.toWorld(e.plane, cad.sketch.Sketch.evalSpline(ctrl.items, @as(f64, @floatFromInt(q)) / 32)));
                };
            }
            if (e.anchor) |c0raw| {
                const c0 = if (e.anchor_point) |p| e.points.items[p] else c0raw;
                switch (e.tool) {
                    .rectangle => {
                        const q = [4][2]f64{ c0, .{ target[0], c0[1] }, target, .{ c0[0], target[1] } };
                        for (0..4) |k| {
                            try pre.append(a, document.toWorld(e.plane, q[k]));
                            try pre.append(a, document.toWorld(e.plane, q[(k + 1) % 4]));
                        }
                    },
                    .circle => try document.arcSegments(a, &pre, e.plane, c0, std.math.hypot(target[0] - c0[0], target[1] - c0[1]), 0, std.math.tau),
                    // 圆弧：还没点起点时是圆心到指针的半径线，点了起点后是从起点逆时针转到指针方向的弧
                    .arc => if (e.arc_start) |start| {
                        const s = e.points.items[start];
                        const t0 = std.math.atan2(s[1] - c0[1], s[0] - c0[0]);
                        var sweep = std.math.atan2(target[1] - c0[1], target[0] - c0[0]) - t0;
                        while (sweep <= 1e-9) sweep += std.math.tau;
                        try document.arcSegments(a, &pre, e.plane, c0, std.math.hypot(s[0] - c0[0], s[1] - c0[1]), t0, sweep);
                    } else {
                        try pre.append(a, document.toWorld(e.plane, c0));
                        try pre.append(a, document.toWorld(e.plane, target));
                    },
                    else => {},
                }
            }
            if (pre.items.len > 0) try out.append(a, .{ .points = pre.items, .color = .{ 0.7, 0.72, 0.76, 1 } });
        }
        return out.items;
    }

    /// 尺寸约束的数字（叠在视口上）：线长、两点距离、点线距离放在中点，半径放在圆上 45° 处（圆弧在弧的中间），角度放在两条线中点之间
    pub fn dimensionLabels(e: *const Editor, a: Allocator) ![]view3d.Label {
        var out: std.ArrayList(view3d.Label) = .empty;
        const pts = e.points.items;
        for (e.constraints.items) |c| {
            const at: [2]f64, const text: []const u8 = switch (c) {
                .length => |x| blk: {
                    const l = e.lines.items[@intFromEnum(x.l)];
                    break :blk .{ mid(pts[l[0]], pts[l[1]]), try fmtLen(a, x.value) };
                },
                .distance => |x| .{ mid(pts[@intFromEnum(x.a)], pts[@intFromEnum(x.b)]), try fmtLen(a, x.value) },
                .distance_point_line => |x| blk: {
                    const p = pts[@intFromEnum(x.p)];
                    const l = e.lines.items[@intFromEnum(x.l)];
                    const q0 = pts[l[0]];
                    const q1 = pts[l[1]];
                    const d = [2]f64{ q1[0] - q0[0], q1[1] - q0[1] };
                    const k = ((p[0] - q0[0]) * d[0] + (p[1] - q0[1]) * d[1]) / @max(d[0] * d[0] + d[1] * d[1], 1e-30);
                    break :blk .{ mid(p, .{ q0[0] + d[0] * k, q0[1] + d[1] * k }), try fmtLen(a, @abs(x.value)) };
                },
                .radius => |x| blk: {
                    const c0, const r, const ang = switch (x.r) {
                        .circle => |id| b: {
                            const ci = e.circles.items[@intFromEnum(id)];
                            break :b .{ pts[ci.center], ci.radius, std.math.pi / 4.0 };
                        },
                        .arc => |id| b: {
                            const ar = e.arcs.items[@intFromEnum(id)];
                            const ctr = pts[ar.center];
                            const s = pts[ar.start];
                            const t0 = std.math.atan2(s[1] - ctr[1], s[0] - ctr[0]);
                            var sw = std.math.atan2(pts[ar.end][1] - ctr[1], pts[ar.end][0] - ctr[0]) - t0;
                            while (sw <= 1e-12) sw += std.math.tau;
                            break :b .{ ctr, std.math.hypot(s[0] - ctr[0], s[1] - ctr[1]), t0 + sw / 2 };
                        },
                    };
                    break :blk .{ .{ c0[0] + r * @cos(ang), c0[1] + r * @sin(ang) }, try std.fmt.allocPrint(a, "R{d}", .{round2(x.value)}) };
                },
                .angle => |x| blk: {
                    const la = e.lines.items[@intFromEnum(x.a)];
                    const lb = e.lines.items[@intFromEnum(x.b)];
                    break :blk .{ mid(mid(pts[la[0]], pts[la[1]]), mid(pts[lb[0]], pts[lb[1]])), try std.fmt.allocPrint(a, "{d}°", .{round2(std.math.radiansToDegrees(x.value))}) };
                },
                else => continue,
            };
            const w = e.world(at);
            try out.append(a, .{ .at = .{ w[0], w[1], w[2] }, .text = text });
        }
        return out.toOwnedSlice(a);
    }

    fn cross(e: *const Editor, a: Allocator, list: *std.ArrayList([3]f32), p: [2]f64, h: f64) !void {
        try list.appendSlice(a, &.{
            document.toWorld(e.plane, .{ p[0] - h, p[1] }), document.toWorld(e.plane, .{ p[0] + h, p[1] }),
            document.toWorld(e.plane, .{ p[0], p[1] - h }), document.toWorld(e.plane, .{ p[0], p[1] + h }),
        });
    }

    fn entitySegments(e: *const Editor, a: Allocator, list: *std.ArrayList([3]f32), x: Entity, per_px: f64) !void {
        const pts = e.points.items;
        switch (x) {
            .point => |i| try e.cross(a, list, pts[i], 7 * per_px),
            .line => |i| {
                const l = e.lines.items[i];
                try list.append(a, document.toWorld(e.plane, pts[l[0]]));
                try list.append(a, document.toWorld(e.plane, pts[l[1]]));
            },
            .circle => |i| {
                const c = e.circles.items[i];
                try document.arcSegments(a, list, e.plane, pts[c.center], c.radius, 0, std.math.tau);
            },
            .arc => |i| {
                const r = e.arcs.items[i];
                const c = pts[r.center];
                const p0 = pts[r.start];
                const p1 = pts[r.end];
                const t0 = std.math.atan2(p0[1] - c[1], p0[0] - c[0]);
                var sweep = std.math.atan2(p1[1] - c[1], p1[0] - c[0]) - t0;
                while (sweep <= 1e-12) sweep += std.math.tau;
                try document.arcSegments(a, list, e.plane, c, std.math.hypot(p0[0] - c[0], p0[1] - c[1]), t0, sweep);
            },
            .spline => |i| {
                const sp = e.splines.items[i];
                for (0..48) |k| for ([_]usize{ k, k + 1 }) |q| {
                    try list.append(a, document.toWorld(e.plane, e.splineAt(sp, @as(f64, @floatFromInt(q)) / 48)));
                };
            },
        }
    }

    /// 草图所有点的包围盒（世界坐标；没有点时 null）：进草图时让相机框住它
    pub fn bounds(e: *const Editor) ?[2]Vec3 {
        if (e.points.items.len == 0) return null;
        var lo: Vec3 = @splat(std.math.inf(f64));
        var hi: Vec3 = @splat(-std.math.inf(f64));
        for (e.points.items) |p| {
            const w = e.world(p);
            lo = @min(lo, w);
            hi = @max(hi, w);
        }
        for (e.circles.items) |c| {
            const ctr = e.points.items[c.center];
            for ([_][2]f64{ .{ ctr[0] - c.radius, ctr[1] - c.radius }, .{ ctr[0] + c.radius, ctr[1] + c.radius } }) |q| {
                const w = e.world(q);
                lo = @min(lo, w);
                hi = @max(hi, w);
            }
        }
        return .{ lo, hi };
    }
};

// ─── 下标重排 ───

const Maps = struct { points: []const ?u32, lines: []const ?u32, circles: []const ?u32, arcs: []const ?u32 };

/// 删掉标记的之后，旧下标 → 新下标（被删的是 null）
fn remap(a: Allocator, deleted: []const bool) ![]?u32 {
    const out = try a.alloc(?u32, deleted.len);
    var n: u32 = 0;
    for (deleted, out) |d, *m| {
        m.* = if (d) null else n;
        if (!d) n += 1;
    }
    return out;
}

fn compact(comptime T: type, list: *std.ArrayList(T), deleted: []const bool) void {
    var w: usize = 0;
    for (list.items, deleted) |x, d| if (!d) {
        list.items[w] = x;
        w += 1;
    };
    list.shrinkRetainingCapacity(w);
}

/// 按 maps 换掉值里所有实体下标（约束的各种字段，递归）；引用了被删的实体返回 null
fn remapValue(comptime T: type, v: T, maps: Maps) ?T {
    const Id = struct {
        fn map(comptime E: type, x: E, m: []const ?u32) ?E {
            const i = @intFromEnum(x);
            if (i >= m.len) return null;
            return @enumFromInt(m[i] orelse return null);
        }
    };
    if (T == cad.sketch.PointId) return Id.map(T, v, maps.points);
    if (T == cad.sketch.LineId) return Id.map(T, v, maps.lines);
    if (T == cad.sketch.CircleId) return Id.map(T, v, maps.circles);
    if (T == cad.sketch.ArcId) return Id.map(T, v, maps.arcs);
    switch (@typeInfo(T)) {
        .@"union" => switch (v) {
            inline else => |payload, tag| {
                const P = @TypeOf(payload);
                return @unionInit(T, @tagName(tag), remapValue(P, payload, maps) orelse return null);
            },
        },
        .@"struct" => |info| {
            var out = v;
            inline for (info.field_names) |name| @field(out, name) = remapValue(@FieldType(T, name), @field(v, name), maps) orelse return null;
            return out;
        },
        .array => {
            var out = v;
            for (&out, v) |*o, x| o.* = remapValue(@TypeOf(x), x, maps) orelse return null;
            return out;
        },
        else => return v,
    }
}

// ─── 几何小工具 ───

fn segmentDistance(p: [2]f64, a: [2]f64, b: [2]f64) f64 {
    const d = [2]f64{ b[0] - a[0], b[1] - a[1] };
    const len2 = d[0] * d[0] + d[1] * d[1];
    const t = if (len2 > 0) std.math.clamp(((p[0] - a[0]) * d[0] + (p[1] - a[1]) * d[1]) / len2, 0, 1) else 0;
    return std.math.hypot(p[0] - a[0] - t * d[0], p[1] - a[1] - t * d[1]);
}

/// uv 的方向在圆弧（逆时针从 p0 到 p1）的角度范围里
fn onArc(c: [2]f64, p0: [2]f64, p1: [2]f64, uv: [2]f64) bool {
    const t0 = std.math.atan2(p0[1] - c[1], p0[0] - c[0]);
    var sweep = std.math.atan2(p1[1] - c[1], p1[0] - c[0]) - t0;
    while (sweep <= 1e-12) sweep += std.math.tau;
    var t = std.math.atan2(uv[1] - c[1], uv[0] - c[0]) - t0;
    while (t < 0) t += std.math.tau;
    return t <= sweep;
}

/// 草图平面上一个像素的长度（目标点处）
fn pixelSize(e: *const Editor, in: Input) f64 {
    _ = e;
    return 2 * in.camera.distance * @tan(@as(f64, in.camera.fov_y) / 2) / @max(in.size[1], 1);
}

// ─── 面板 ───

/// 草图模式的工具栏：工具、完成草图；返回 true 表示点了「完成草图」
pub fn toolbar(g: *kit.Gui, e: *Editor) bool {
    var done = false;
    const bar = g.flex(.{ .layout = .{ .direction = .row, .gap = .xxs, .padding = .{ .x = .xs, .y = .xxs }, .shrink = .off, .align_items = .center, .wrap = .on } });
    defer bar.end();
    {
        const r = g.button("完成草图", .{ .size = .sm, .variant = .solid, .tone = .accent, .icon = &kit.lucide.check });
        g.tooltip(r, "写回草图、退出草图模式", .{});
        done = r.clicked;
    }
    g.separator(.{ .orientation = .vertical });
    const T = struct { []const u8, Tool, *const ui.Vector, []const u8 };
    for ([_]T{
        .{ "选择", .select, &kit.lucide.mouse_pointer, "点实体选中（Shift 加选）、按在点上拖动；Delete 删除" },
        .{ "线", .line, &kit.lucide.pen_line, "连续点击画折线，点回起点闭合，Esc 结束" },
        .{ "矩形", .rectangle, &kit.lucide.square, "点两个对角" },
        .{ "圆", .circle, &kit.lucide.circle, "先点圆心，再点圆上一点" },
        .{ "圆弧", .arc, &kit.lucide.rotate_ccw, "点圆心、起点、终点（从起点逆时针转到终点）" },
        .{ "样条", .spline, &kit.lucide.spline, "依次点控制点（曲线经过第一个和最后一个），点回最后一个点或 Esc 完成；拖控制点改形状" },
    }) |t| {
        const r = g.button(t[0], .{ .size = .sm, .variant = if (e.tool == t[1]) .soft else .ghost, .icon = t[2] });
        g.tooltip(r, t[3], .{});
        if (r.clicked) e.setTool(t[1]);
    }
    return done;
}

fn mid(p: [2]f64, q: [2]f64) [2]f64 {
    return .{ (p[0] + q[0]) / 2, (p[1] + q[1]) / 2 };
}

fn round2(x: f64) f64 {
    return @round(x * 100) / 100;
}

/// 尺寸的文字：两位小数以内、不写多余的 0
fn fmtLen(a: Allocator, x: f64) ![]const u8 {
    return std.fmt.allocPrint(a, "{d}", .{round2(x)});
}

fn lineLength(e: *const Editor, l: u32) f64 {
    const ab = e.lines.items[l];
    const a = e.points.items[ab[0]];
    const b = e.points.items[ab[1]];
    return std.math.hypot(b[0] - a[0], b[1] - a[1]);
}

fn lineAngle(e: *const Editor, l: u32) f64 {
    const ab = e.lines.items[l];
    const a = e.points.items[ab[0]];
    const b = e.points.items[ab[1]];
    return std.math.atan2(b[1] - a[1], b[0] - a[0]);
}

fn roundOf(x: Entity) ?cad.sketch.Round {
    return switch (x) {
        .circle => |i| .{ .circle = @enumFromInt(i) },
        .arc => |i| .{ .arc = @enumFromInt(i) },
        else => null,
    };
}

fn roundRadius(e: *const Editor, r: cad.sketch.Round) f64 {
    return switch (r) {
        .circle => |i| e.circles.items[@intFromEnum(i)].radius,
        .arc => |i| blk: {
            const x = e.arcs.items[@intFromEnum(i)];
            const c = e.points.items[x.center];
            const s = e.points.items[x.start];
            break :blk std.math.hypot(s[0] - c[0], s[1] - c[1]);
        },
    };
}

fn roundCenter(e: *const Editor, r: cad.sketch.Round) [2]f64 {
    return switch (r) {
        .circle => |i| e.points.items[e.circles.items[@intFromEnum(i)].center],
        .arc => |i| e.points.items[e.arcs.items[@intFromEnum(i)].center],
    };
}

/// 按选中的实体能加的约束（名字和约束；尺寸类按现在的值）。结果和中间的列表都在 a 上（用 arena）
pub fn applicable(e: *const Editor, a: Allocator) ![]const struct { []const u8, Constraint } {
    var ps: std.ArrayList(cad.sketch.PointId) = .empty;
    var ls: std.ArrayList(u32) = .empty;
    var rs: std.ArrayList(cad.sketch.Round) = .empty;
    for (e.selection.items) |s| switch (s) {
        .point => |i| try ps.append(a, @enumFromInt(i)),
        .line => |i| try ls.append(a, i),
        .spline => {},
        else => try rs.append(a, roundOf(s).?),
    };
    const C = struct { []const u8, Constraint };
    var out: std.ArrayList(C) = .empty;
    const np = ps.items.len;
    const nl = ls.items.len;
    const nr = rs.items.len;
    const L = struct {
        fn id(i: u32) cad.sketch.LineId {
            return @enumFromInt(i);
        }
    };
    if (np == 0 and nr == 0 and nl == 1) {
        const l = ls.items[0];
        try out.appendSlice(a, &.{
            .{ "水平", .{ .horizontal = L.id(l) } },
            .{ "竖直", .{ .vertical = L.id(l) } },
            .{ "长度", .{ .length = .{ .l = L.id(l), .value = lineLength(e, l) } } },
        });
    }
    if (np == 0 and nr == 0 and nl == 2) {
        const l0 = ls.items[0];
        const l1 = ls.items[1];
        var ang = lineAngle(e, l1) - lineAngle(e, l0);
        while (ang < 0) ang += std.math.tau;
        try out.appendSlice(a, &.{
            .{ "平行", .{ .parallel = .{ L.id(l0), L.id(l1) } } },
            .{ "垂直", .{ .perpendicular = .{ L.id(l0), L.id(l1) } } },
            .{ "等长", .{ .equal_length = .{ L.id(l0), L.id(l1) } } },
            .{ "角度", .{ .angle = .{ .a = L.id(l0), .b = L.id(l1), .value = ang } } },
        });
    }
    if (np == 2 and nl == 0 and nr == 0) {
        const p0 = e.points.items[@intFromEnum(ps.items[0])];
        const p1 = e.points.items[@intFromEnum(ps.items[1])];
        try out.appendSlice(a, &.{
            .{ "重合", .{ .coincident = .{ ps.items[0], ps.items[1] } } },
            .{ "水平对齐", .{ .horizontal_points = .{ ps.items[0], ps.items[1] } } },
            .{ "竖直对齐", .{ .vertical_points = .{ ps.items[0], ps.items[1] } } },
            .{ "距离", .{ .distance = .{ .a = ps.items[0], .b = ps.items[1], .value = std.math.hypot(p1[0] - p0[0], p1[1] - p0[1]) } } },
        });
    }
    if (np == 1 and nl == 0 and nr == 0) try out.append(a, .{ "固定", .{ .fixed = .{ .p = ps.items[0], .at = e.points.items[@intFromEnum(ps.items[0])] } } });
    if (np == 1 and nl == 1 and nr == 0) try out.appendSlice(a, &.{
        .{ "点在线上", .{ .point_on_line = .{ .p = ps.items[0], .l = L.id(ls.items[0]) } } },
        .{ "中点", .{ .midpoint = .{ .p = ps.items[0], .l = L.id(ls.items[0]) } } },
    });
    if (np == 2 and nl == 1 and nr == 0) try out.append(a, .{ "对称", .{ .symmetric = .{ .a = ps.items[0], .b = ps.items[1], .l = L.id(ls.items[0]) } } });
    if (np == 1 and nl == 0 and nr == 1) try out.append(a, .{ "点在圆上", .{ .point_on_round = .{ .p = ps.items[0], .r = rs.items[0] } } });
    if (np == 0 and nl == 0 and nr == 1) try out.append(a, .{ "半径", .{ .radius = .{ .r = rs.items[0], .value = roundRadius(e, rs.items[0]) } } });
    if (np == 0 and nl == 0 and nr == 2) {
        const c0 = roundCenter(e, rs.items[0]);
        const c1 = roundCenter(e, rs.items[1]);
        const d = std.math.hypot(c1[0] - c0[0], c1[1] - c0[1]);
        const inner = d < @max(roundRadius(e, rs.items[0]), roundRadius(e, rs.items[1]));
        try out.appendSlice(a, &.{
            .{ "等半径", .{ .equal_radius = .{ rs.items[0], rs.items[1] } } },
            .{ "相切", .{ .tangent_rounds = .{ .a = rs.items[0], .b = rs.items[1], .inner = inner } } },
        });
    }
    if (np == 0 and nl == 1 and nr == 1) if (e.built) |*b|
        try out.append(a, .{ "相切", b.sketch.tangentLine(L.id(ls.items[0]), rs.items[0]) });
    return out.items;
}

/// 约束的显示名（同 Constraint.docs 的说法，短一些）
fn constraintName(c: Constraint) []const u8 {
    return switch (c) {
        .coincident => "重合",
        .fixed => "固定",
        .horizontal => "水平",
        .vertical => "竖直",
        .horizontal_points => "水平对齐",
        .vertical_points => "竖直对齐",
        .distance => "距离",
        .distance_point_line => "点到线距离",
        .point_on_line => "点在线上",
        .point_on_round => "点在圆上",
        .parallel => "平行",
        .perpendicular => "垂直",
        .equal_length => "等长",
        .equal_radius => "等半径",
        .tangent_line, .tangent_rounds => "相切",
        .length => "长度",
        .radius => "半径",
        .angle => "角度",
        .midpoint => "中点",
        .symmetric => "对称",
        .arc_end => "圆弧端点",
    };
}

/// 右栏：草图状态、按选中的能加的约束、已有约束（尺寸能改、能删）
pub fn panel(g: *kit.Gui, e: *Editor) void {
    const a = g.core.arena();
    _ = g.heading(6, g.fmt("草图 · {s}", .{e.name}), .{});
    if (e.status()) |st| {
        const msg = if (st.conflicts > 0) g.fmt("{d} 个矛盾的约束（红色）", .{st.conflicts}) else if (st.dof > 0) g.fmt("还有 {d} 个自由度（蓝色的没定住）", .{st.dof}) else "全约束";
        _ = g.text(msg, .{ .size = .sm, .tone = if (st.conflicts > 0) .danger else if (st.dof > 0) .muted else .success });
    } else _ = g.text("草图建不出来（看上面的提示）", .{ .size = .sm, .tone = .danger });
    _ = g.text(g.fmt("{d} 个点、{d} 条线、{d} 个圆、{d} 段圆弧", .{ e.points.items.len, e.lines.items.len, e.circles.items.len, e.arcs.items.len }), .{ .size = .sm, .tone = .muted });
    g.separator(.{});
    // 选中的和能加的约束
    if (e.selection.items.len == 0) {
        _ = g.text("在视口里选实体（Shift 加选）再加约束。", .{ .size = .sm, .tone = .muted });
    } else {
        _ = g.text(g.fmt("选中 {d} 个", .{e.selection.items.len}), .{ .weight = .medium });
        const options = applicable(e, a) catch &.{};
        if (options.len == 0) _ = g.text("这样的组合没有能加的约束", .{ .size = .sm, .tone = .muted });
        {
            const row = g.flex(.{ .layout = .{ .direction = .row, .gap = .xs, .wrap = .on } });
            defer row.end();
            for (options) |o| if (g.button(o[0], .{ .size = .sm, .variant = .outline }).clicked) {
                e.addConstraint(o[1]) catch {};
                e.selection.clearRetainingCapacity();
            };
        }
        if (g.button("删除选中的", .{ .size = .sm, .variant = .ghost, .tone = .danger, .icon = &kit.lucide.trash }).clicked) e.deleteSelection() catch {};
    }
    g.separator(.{});
    _ = g.text(g.fmt("约束（{d}）", .{e.constraints.items.len}), .{ .weight = .medium });
    var remove: ?usize = null;
    var set: ?struct { usize, Constraint } = null;
    for (e.constraints.items, 0..) |c, i| {
        const row = g.key(i).flex(.{ .layout = .{ .direction = .row, .gap = .xs, .align_items = .center } });
        defer row.end();
        {
            const t = g.flex(.{ .layout = .{ .grow = .on, .min_width = .none } });
            defer t.end();
            _ = g.text(constraintName(c), .{ .size = .sm });
        }
        // 尺寸：数字框（角度按度显示）
        var nc = c;
        const changed = switch (nc) {
            .length => |*x| dimension(g, "长度", &x.value, .{ .min = 0 }),
            .distance => |*x| dimension(g, "距离", &x.value, .{ .min = 0 }),
            .distance_point_line => |*x| dimension(g, "距离", &x.value, .{}),
            .radius => |*x| dimension(g, "半径", &x.value, .{ .min = 0 }),
            .angle => |*x| blk: {
                var deg = std.math.radiansToDegrees(x.value);
                const ch = dimension(g, "角度", &deg, .{ .unit = "°" });
                x.value = std.math.degreesToRadians(deg);
                break :blk ch;
            },
            else => false,
        };
        if (changed) set = .{ i, nc };
        if (g.iconButton(g.fmt("删掉约束 {d}", .{i + 1}), &kit.lucide.trash, .{ .variant = .ghost, .size = .xs }).clicked) remove = i;
    }
    if (set) |s| e.setConstraint(s[0], s[1]);
    if (remove) |i| e.removeConstraint(i);
}

fn dimension(g: *kit.Gui, label: []const u8, v: *f64, o: struct { min: ?f64 = null, unit: ?[]const u8 = null }) bool {
    const r = g.numberField(label, v, .{ .size = .sm, .min = o.min, .step = 1, .decimals = 4, .unit = o.unit, .raw = .{ .width_px = 110 } });
    return r.changed or r.committed;
}

// ─── 测试 ───

const testing = std.testing;

/// 测试用：把草图坐标换成视口像素，按一次（按下、松开）
const Clicker = struct {
    e: *Editor,
    cam: render.Camera,
    size: [2]f64 = .{ 1000, 800 },

    fn px(c: *const Clicker, uv: [2]f64) [2]f64 {
        return c.cam.project(c.e.plane.at(uv), c.size).?;
    }
    fn base(c: *const Clicker, uv: [2]f64) Input {
        return .{ .camera = c.cam, .at = c.px(uv), .size = c.size };
    }
    fn click(c: *const Clicker, uv: [2]f64, shift: bool) !void {
        var i = c.base(uv);
        i.shift = shift;
        _ = try c.e.frame(i);
        i.press_started = true;
        i.held = true;
        _ = try c.e.frame(i);
        i.press_started = false;
        i.held = false;
        i.clicked = true;
        i.released = true;
        _ = try c.e.frame(i);
    }
    /// 从 a 按下拖到 b 松开；返回按下时有没有被接住
    fn drag(c: *const Clicker, a: [2]f64, b: [2]f64) !bool {
        var i = c.base(a);
        _ = try c.e.frame(i);
        i.press_started = true;
        i.held = true;
        const captured = try c.e.frame(i);
        i.press_started = false;
        for (1..6) |k| {
            const t = @as(f64, @floatFromInt(k)) / 5;
            i.at = c.px(.{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t });
            _ = try c.e.frame(i);
        }
        i.held = false;
        i.released = true;
        _ = try c.e.frame(i);
        return captured;
    }
};

test "草图模式：线工具画闭合的四边形（捕捉起点、推断水平竖直）→ 拖角点保持矩形 → 加长度 → 删一条线连带约束" {
    const gpa = testing.allocator;
    const sd: SketchDoc = .{ .name = "草图 1" };
    var e = try Editor.init(gpa, 0, &sd);
    defer e.deinit();
    var cam: render.Camera = .{ .target = .{ 30, 25, 0 }, .distance = 120, .ortho = true };
    cam.face(.{ 0, 0, 1 });
    const c: Clicker = .{ .e = &e, .cam = cam };
    e.setTool(.line);
    for ([_][2]f64{ .{ 10, 10 }, .{ 50, 10.5 }, .{ 50.4, 40 }, .{ 10, 40 }, .{ 10.3, 10.2 } }) |p| try c.click(p, false);
    // 最后一下捕捉到起点：4 个点、4 条线，闭合后这一串结束
    try testing.expectEqual(@as(usize, 4), e.points.items.len);
    try testing.expectEqual(@as(usize, 4), e.lines.items.len);
    try testing.expect(e.chain == null);
    try testing.expectEqual(@as(usize, 4), e.constraints.items.len);
    try testing.expect(e.commit);
    e.commit = false;
    // 水平 / 竖直解完以后是矩形；4 个点 8 个参数 - 4 个约束 = 4 个自由度
    try testing.expectEqual(@as(usize, 4), e.status().?.dof);
    try testing.expectApproxEqAbs(e.points.items[0][1], e.points.items[1][1], 1e-9);
    // 选择工具：拖右上角，保持矩形
    e.setTool(.select);
    const corner = e.points.items[2];
    try testing.expect(try c.drag(corner, .{ 60, 50 }));
    try testing.expect(e.commit);
    try testing.expectApproxEqAbs(@as(f64, 60), e.points.items[2][0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 50), e.points.items[2][1], 1e-6);
    try testing.expectApproxEqAbs(e.points.items[1][0], e.points.items[2][0], 1e-9);
    try testing.expectApproxEqAbs(e.points.items[3][1], e.points.items[2][1], 1e-9);
    // 按在空白处拖：不接住（转视角）
    try testing.expect(!try c.drag(.{ 30, 25 }, .{ 35, 28 }));
    // 选底边 → 能加长度 → 加 40
    try c.click(.{ 30, e.points.items[0][1] }, false);
    try testing.expectEqual(@as(usize, 1), e.selection.items.len);
    try testing.expect(e.selection.items[0] == .line);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const opts = try applicable(&e, arena.allocator());
    var length: ?Constraint = null;
    for (opts) |o| if (std.mem.eql(u8, o[0], "长度")) {
        length = o[1];
    };
    var lc = length.?;
    lc.length.value = 40;
    try e.addConstraint(lc);
    try testing.expectEqual(@as(usize, 3), e.status().?.dof);
    try testing.expectApproxEqAbs(@as(f64, 40), lineLength(&e, e.selection.items[0].line), 1e-6);
    // 删掉选中的底边：它的水平和长度约束一起没了，两个端点还被别的线用着，不删
    try e.deleteSelection();
    try testing.expectEqual(@as(usize, 3), e.lines.items.len);
    try testing.expectEqual(@as(usize, 4), e.points.items.len);
    try testing.expectEqual(@as(usize, 3), e.constraints.items.len);
    for (e.constraints.items) |k| try testing.expect(k == .horizontal or k == .vertical);
    // 写回的文本能再建出来
    const text = try @import("edit.zig").apply(gpa, "{}", .{ .add_sketch = .xy });
    defer gpa.free(text);
    const next = try @import("edit.zig").apply(gpa, text, .{ .set_sketch = .{ .index = 0, .sketch = e.view() } });
    defer gpa.free(next);
    try testing.expect(std.mem.find(u8, next, "草图 1") != null);
}

test "草图模式：在示例的 L 截面（XZ 平面、全约束）旁边画折线（IDE 里第三下点击崩过）" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/bracket.mech", arena.allocator(), .limited(1 << 20));
    var diag: @import("core").jsonc.Diagnostic = .{};
    const doc = try document.parse(arena.allocator(), text, &diag);
    var e = try Editor.init(gpa, 0, &doc.sketches[0]);
    defer e.deinit();
    var cam: render.Camera = .{ .ortho = true };
    cam.face(e.plane.normal);
    const b = e.bounds().?;
    cam.target = (b[0] + b[1]) * @as(Vec3, @splat(0.5));
    cam.distance = 150;
    const c: Clicker = .{ .e = &e, .cam = cam };
    e.setTool(.line);
    const n0 = e.points.items.len;
    for ([_][2]f64{ .{ 80, 60 }, .{ 100, 30 }, .{ 70, 30.2 }, .{ 80.2, 60.1 } }) |p| try c.click(p, false);
    try testing.expectEqual(n0 + 3, e.points.items.len);
    try testing.expect(e.commit);
}

test "草图模式：矩形、圆工具；删圆心连带删圆" {
    const gpa = testing.allocator;
    const sd: SketchDoc = .{ .name = "s" };
    var e = try Editor.init(gpa, 0, &sd);
    defer e.deinit();
    var cam: render.Camera = .{ .distance = 100, .ortho = true };
    cam.face(.{ 0, 0, 1 });
    const c: Clicker = .{ .e = &e, .cam = cam };
    e.setTool(.rectangle);
    try c.click(.{ -20, -10 }, false);
    try c.click(.{ 20, 15 }, false);
    try testing.expectEqual(@as(usize, 4), e.lines.items.len);
    try testing.expectEqual(@as(usize, 4), e.status().?.dof);
    e.setTool(.circle);
    try c.click(.{ 0, 0 }, false);
    try c.click(.{ 5, 0 }, false);
    try testing.expectEqual(@as(usize, 1), e.circles.items.len);
    try testing.expectApproxEqAbs(@as(f64, 5), e.circles.items[0].radius, 1e-6);
    // 选圆心删掉：圆跟着删
    e.setTool(.select);
    try c.click(.{ 0, 0 }, false);
    try testing.expect(e.selection.items[0] == .point);
    try e.deleteSelection();
    try testing.expectEqual(@as(usize, 0), e.circles.items.len);
    try testing.expectEqual(@as(usize, 4), e.points.items.len);
}

test "草图模式：样条工具依次点控制点、点回最后一个完成；和一条线围成的轮廓能拉伸，写回的文档带 splines；删一个控制点整条删掉" {
    const gpa = testing.allocator;
    const sd: SketchDoc = .{ .name = "s" };
    var e = try Editor.init(gpa, 0, &sd);
    defer e.deinit();
    var cam: render.Camera = .{ .distance = 100, .ortho = true };
    cam.face(.{ 0, 0, 1 });
    const c: Clicker = .{ .e = &e, .cam = cam };
    e.setTool(.spline);
    for ([_][2]f64{ .{ 0, 0 }, .{ 10, 20 }, .{ 30, 20 }, .{ 40, 0 }, .{ 40, 0 } }) |p| try c.click(p, false);
    try testing.expectEqual(@as(usize, 1), e.splines.items.len);
    try testing.expectEqual(@as(usize, 4), e.splines.items[0].points.len);
    try testing.expect(e.commit);
    // 两端用一条线连起来：闭合的轮廓
    e.setTool(.line);
    try c.click(.{ 40, 0 }, false);
    try c.click(.{ 0, 0 }, false);
    var m = cad.model.Model.init(gpa);
    defer m.deinit();
    const b = e.built orelse return error.TestUnexpectedResult;
    var fs = try cad.sketch.profile.faces(&m, &b.sketch, e.plane, false);
    defer fs.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), fs.items.len);
    try testing.expectEqual(@as(usize, 1), e.view().splines.len);
    // 点中样条能选中；删掉一个中间控制点：整条样条删掉，没别人用的控制点也删
    e.setTool(.select);
    e.selection.clearRetainingCapacity();
    try e.selection.append(gpa, .{ .point = e.splines.items[0].points[1] });
    try e.deleteSelection();
    try testing.expectEqual(@as(usize, 0), e.splines.items.len);
    try testing.expectEqual(@as(usize, 2), e.points.items.len);
}

test "草图模式：圆弧工具（圆心、起点、终点）把终点投到半径上；接在矩形的边上做圆角缺口的轮廓能拉伸" {
    const gpa = testing.allocator;
    const sd: SketchDoc = .{ .name = "s" };
    var e = try Editor.init(gpa, 0, &sd);
    defer e.deinit();
    var cam: render.Camera = .{ .distance = 100, .ortho = true };
    cam.face(.{ 0, 0, 1 });
    const c: Clicker = .{ .e = &e, .cam = cam };
    e.setTool(.arc);
    try c.click(.{ 0, 0 }, false); // 圆心
    try c.click(.{ 10, 0 }, false); // 起点
    try c.click(.{ 0, 20 }, false); // 终点方向：投到半径 10 上
    try testing.expectEqual(@as(usize, 1), e.arcs.items.len);
    const a = e.arcs.items[0];
    const end = e.points.items[a.end];
    try testing.expectApproxEqAbs(@as(f64, 0), end[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 10), end[1], 1e-6);
    try testing.expect(e.commit);
    // 弧的两端用线连回圆心：四分之一圆的扇形，轮廓能拉伸
    e.setTool(.line);
    try c.click(.{ 0, 10 }, false);
    try c.click(.{ 0, 0 }, false);
    try c.click(.{ 10, 0 }, false);
    var m = cad.model.Model.init(gpa);
    defer m.deinit();
    const b = e.built orelse return error.TestUnexpectedResult;
    var fs = try cad.sketch.profile.faces(&m, &b.sketch, e.plane, false);
    defer fs.deinit(gpa);
    try testing.expectEqual(@as(usize, 1), fs.items.len);
    // 加一个半径尺寸和一个线长：叠在视口上的数字是 R10 和 10，线长放在线的中点
    try e.addConstraint(.{ .radius = .{ .r = .{ .arc = @enumFromInt(0) }, .value = 10 } });
    try e.addConstraint(.{ .length = .{ .l = @enumFromInt(0), .value = 10 } });
    const labels = try e.dimensionLabels(testing.allocator);
    defer testing.allocator.free(labels);
    defer for (labels) |l| testing.allocator.free(l.text);
    try testing.expectEqual(@as(usize, 2), labels.len);
    try testing.expectEqualStrings("R10", labels[0].text);
    try testing.expectEqualStrings("10", labels[1].text);
    try testing.expectApproxEqAbs(@as(f64, 0), labels[1].at[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 5), labels[1].at[1], 1e-6);
}
