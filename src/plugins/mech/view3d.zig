//! 三维视图：一块 Viewport 显示若干网格体（宿主的渲染服务画），左键拖动转视角、Shift + 拖动平移、滚轮推拉，
//! 点击拾取选面（再点空白取消），上面一排标准视图和「适应窗口」按钮。零件、草图、装配的编辑器都用它。
//!
//!   var v: View3d = .{};
//!   v.draw(g, svc, view_id, bodies);       // bodies：每个体的网格（CPU 上的一份，显卡代数变了自动重传）
//!   if (v.selected) |s| ...;               // 选中的 (体, 面)
const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit");
const ui = @import("ui");
const render = @import("render");

/// 一个体的网格（CPU 上，调用方持有）
pub const Body = struct {
    positions: []const [3]f32,
    normals: []const [3]f32,
    triangles: []const [3]u32,
    tags: []const u32,
    edges: []const [3]f32,
    /// sRGB 0～1
    color: [3]f32,
};

/// 叠在视口上的文字（草图的尺寸数字）：世界里的一点和文字，按相机投影到像素位置绝对定位，不挡指针
pub const Label = struct { at: [3]f64, text: []const u8 };

/// 选中的面：body 是体的下标（有 instances 时是实例的下标）
pub const Selection = struct { body: u32, face: u32 };

/// 一个实例：用哪个体的网格、放在哪（列主序 4×4）。装配里的零件、运动算例的一帧
pub const Instance = struct { body: u32, transform: [16]f32 };

/// 高亮哪些：选中的体颜色往高亮色混一些、棱线画成高亮色（不动渲染接口：选中的面是单独的高亮）
pub const Highlight = union(enum) { none, body: u32, instance: u32 };
const highlight_rgb: [3]f32 = .{ 0.95, 0.55, 0.12 };
const alarm_rgb: [3]f32 = .{ 0.95, 0.18, 0.15 };

fn apply(t: [16]f32, p: [3]f32) [3]f32 {
    return .{
        t[0] * p[0] + t[4] * p[1] + t[8] * p[2] + t[12],
        t[1] * p[0] + t[5] * p[1] + t[9] * p[2] + t[13],
        t[2] * p[0] + t[6] * p[1] + t[10] * p[2] + t[14],
    };
}

/// 这一帧视口里的指针（草图这类工具用）：at 是视口里的物理像素（左上角为原点），悬停或按着时有
pub const Pointer = struct {
    at: ?[2]f64 = null,
    size: [2]f64 = .{ 0, 0 },
    press_started: bool = false,
    held: bool = false,
    /// 松开且没拖过（单击）
    clicked: bool = false,
    /// 松开的那一帧（不管拖没拖）
    released: bool = false,
    shift: bool = false,
};

pub const View3d = struct {
    camera: render.Camera = .{},
    /// 上一帧视口的物理像素尺寸
    size: [2]u32 = .{ 0, 0 },
    /// 物理像素 / 逻辑像素（显示缩放，每帧从界面取）：标记大小、捕捉距离按逻辑像素定，高分屏上不变小
    px_scale: f64 = 1,
    /// 显卡上的网格（下标对应 bodies）和上传时的代数
    meshes: std.ArrayList(render.MeshId) = .empty,
    generation: u32 = 0,
    /// 网格换了（重新建模）：下一次画时重传
    stale: bool = true,
    selected: ?Selection = null,
    /// 这次按下后拖过（松开时不算点击）
    dragged: bool = false,
    /// 还没按包围盒居中过
    fitted: bool = false,
    /// 工具接管左键（草图模式）：点击不拾取面；每帧由调用方设
    tool: bool = false,
    /// 这次按下被工具接住了（按在草图的点上）：拖动不转视角；松手后自动清掉
    captured: bool = false,
    /// 上一帧按着（判断松开的那一帧）
    was_held: bool = false,
    /// 每帧由调用方设：装配里各零件（哪个体、放在哪，运动算例回放时每帧不同）；null 是各个体原样显示
    instances: ?[]const Instance = null,
    /// 每帧由调用方设：高亮的体（特征树里选中的）——某个体的所有实例，或某一个实例（装配里选中的零件）
    highlight: Highlight = .none,
    /// 每帧由调用方设：标红的实例（拖机构时干涉着的零件），压过高亮
    alarm: []const u32 = &.{},

    pub fn deinit(v: *View3d, gpa: Allocator, svc: ?render.Service) void {
        v.releaseMeshes(svc);
        v.meshes.deinit(gpa);
    }

    /// 网格换了（重新建模之后调）
    pub fn invalidate(v: *View3d) void {
        v.stale = true;
    }

    fn releaseMeshes(v: *View3d, svc: ?render.Service) void {
        if (svc) |s| if (s.generation == v.generation) for (v.meshes.items) |id| s.release(id);
        v.meshes.clearRetainingCapacity();
    }

    fn sync(v: *View3d, gpa: Allocator, s: render.Service, bodies: []const Body) void {
        if (!v.stale and s.generation == v.generation and v.meshes.items.len == bodies.len) return;
        v.releaseMeshes(s);
        v.generation = s.generation;
        v.stale = false;
        for (bodies) |b| {
            const id = s.upload(&.{ .positions = b.positions, .normals = b.normals, .triangles = b.triangles, .tags = b.tags }) orelse .none;
            v.meshes.append(gpa, id) catch return;
        }
    }

    /// 所有体的包围盒居中
    pub fn fit(v: *View3d, bodies: []const Body) void {
        var lo: @Vector(3, f64) = @splat(std.math.inf(f64));
        var hi: @Vector(3, f64) = @splat(-std.math.inf(f64));
        if (v.instances) |list| {
            for (list) |inst| if (inst.body < bodies.len) for (bodies[inst.body].positions) |p| {
                const w = apply(inst.transform, p);
                const q: @Vector(3, f64) = .{ w[0], w[1], w[2] };
                lo = @min(lo, q);
                hi = @max(hi, q);
            };
        } else for (bodies) |b| for (b.positions) |p| {
            const q: @Vector(3, f64) = .{ p[0], p[1], p[2] };
            lo = @min(lo, q);
            hi = @max(hi, q);
        };
        if (!(lo[0] <= hi[0])) return;
        v.fitBox(lo, hi);
    }

    /// 框住一个包围盒（世界坐标）
    pub fn fitBox(v: *View3d, lo: @Vector(3, f64), hi: @Vector(3, f64)) void {
        const aspect: f32 = if (v.size[1] > 0) @as(f32, @floatFromInt(v.size[0])) / @as(f32, @floatFromInt(v.size[1])) else 1.5;
        v.camera.fit(lo, hi, aspect);
        v.fitted = true;
    }

    fn toolbar(v: *View3d, g: *kit.Gui, bodies: []const Body) void {
        const bar = g.flex(.{ .layout = .{ .direction = .row, .gap = .xxs, .padding = .{ .x = .xs, .y = .xxs }, .shrink = .off, .align_items = .center } });
        defer bar.end();
        const Btn = struct { []const u8, ?render.StandardView };
        for ([_]Btn{ .{ "等轴", .iso }, .{ "前", .front }, .{ "后", .back }, .{ "左", .left }, .{ "右", .right }, .{ "顶", .top }, .{ "底", .bottom } }) |b| {
            if (g.button(b[0], .{ .variant = .ghost, .size = .sm }).clicked) {
                v.camera.setView(b[1].?);
                v.fit(bodies);
            }
        }
        const r = g.iconButton("适应窗口", &kit.lucide.maximize, .{ .variant = .ghost, .size = .sm });
        g.tooltip(r, "适应窗口", .{});
        if (r.clicked) v.fit(bodies);
        const o = g.button(if (v.camera.ortho) "正交" else "透视", .{ .variant = .ghost, .size = .sm });
        if (o.clicked) v.camera.ortho = !v.camera.ortho;
    }

    /// 画视图；view_id 是这个视图在渲染服务里的编号（同一个文档每帧一样）
    /// overlays：叠在上面的线（草图这类，不参与拾取）；labels：叠在上面的文字。返回这一帧的指针（工具用）
    pub fn draw(v: *View3d, g: *kit.Gui, svc: ?render.Service, view_id: u64, bodies: []const Body, overlays: []const render.Lines, labels: []const Label) Pointer {
        const col = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .min_width = .none } });
        defer col.end();
        v.toolbar(g, bodies);
        const arena = g.core.arena();
        var tex: ?ui.HostTexture = null;
        if (svc) |s| if (s.version == render.scene.version) {
            v.sync(g.gpa(), s, bodies);
            if (!v.fitted and v.size[1] > 0) v.fit(bodies);
            const aspect: f32 = if (v.size[1] > 0) @as(f32, @floatFromInt(v.size[0])) / @as(f32, @floatFromInt(v.size[1])) else 1;
            // 没有实例时每个体一个（原位）
            const plain = arena.alloc(Instance, bodies.len) catch return .{};
            for (plain, 0..) |*x, i| x.* = .{ .body = @intCast(i), .transform = render.scene.identity };
            const insts = v.instances orelse plain;
            const items = arena.alloc(render.Item, insts.len) catch return .{};
            const lines = arena.alloc(render.Lines, insts.len + overlays.len) catch return .{};
            @memcpy(lines[insts.len..], overlays);
            for (insts, items, lines[0..insts.len], 0..) |inst, *it, *l, i| {
                if (inst.body >= bodies.len or inst.body >= v.meshes.items.len) {
                    it.* = .{ .mesh = .none };
                    l.* = .{ .points = &.{} };
                    continue;
                }
                const b = bodies[inst.body];
                const sel: ?Selection = if (v.selected) |x| (if (x.body == i) x else null) else null;
                const lit = switch (v.highlight) {
                    .none => false,
                    .body => |bi| bi == inst.body,
                    .instance => |ii| ii == i,
                };
                var rgb = b.color;
                const alarmed = std.mem.findScalar(u32, v.alarm, @intCast(i)) != null;
                if (alarmed) {
                    for (&rgb, alarm_rgb) |*c, h| c.* = c.* * 0.25 + h * 0.75;
                } else if (lit) for (&rgb, highlight_rgb) |*c, h| {
                    c.* = c.* * 0.55 + h * 0.45;
                };
                it.* = .{ .mesh = v.meshes.items[inst.body], .transform = inst.transform, .id = @intCast(i + 1), .color = linear(rgb), .highlight = if (sel) |x| x.face else render.scene.no_tag };
                // 边线没有变换：按实例的变换在 CPU 上转过去（原位的直接用）
                const pts = if (v.instances == null) b.edges else blk: {
                    const out = arena.alloc([3]f32, b.edges.len) catch return .{};
                    for (out, b.edges) |*o, p| o.* = apply(inst.transform, p);
                    break :blk out;
                };
                l.* = .{ .points = pts, .color = if (alarmed) linear(alarm_rgb) else if (lit) linear(highlight_rgb) else .{ 0.02, 0.02, 0.03, 1 } };
            }
            const sc: render.Scene = .{
                .camera = v.camera.matrices(aspect),
                .items = items,
                .lines = lines,
                .grid_spacing = gridSpacing(v.camera.distance),
            };
            if (s.draw(view_id, v.size, &sc)) |t| tex = .{ .index = t.index, .width = t.width, .height = t.height };
        };
        // 视口和叠在上面的文字：文字按上一帧的视口尺寸投影，按百分比绝对定位在视口里（穿透指针）
        const stack = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .min_width = .none } });
        const vp = g.viewport("三维视图", .{ .texture = tex, .placeholder = if (svc == null) "没有三维渲染服务（无头或宿主太旧）" else null, .raw = .{ .grow = 1 } });
        if (v.size[0] > 0 and v.size[1] > 0) {
            const sz: [2]f64 = .{ @floatFromInt(v.size[0]), @floatFromInt(v.size[1]) };
            for (labels) |l| if (v.camera.project(l.at, sz)) |px| if (px[0] >= 0 and px[1] >= 0 and px[0] < sz[0] and px[1] < sz[1]) {
                _ = g.badge(l.text, .{
                    .variant = .solid,
                    .tone = .accent,
                    .size = .sm,
                    .input = .{ .passthrough = .on },
                    // 文字的中心对准那一点
                    .raw = .{ .left_pct = @floatCast(100 * px[0] / sz[0]), .top_pct = @floatCast(100 * px[1] / sz[1]), .translate_pct = .{ -50, -50 } },
                });
            };
        }
        stack.end();
        v.size = vp.size;
        v.px_scale = g.core.media.scale;
        const in = g.input();
        var ptr: Pointer = .{
            .at = if (vp.pointer) |p| .{ p[0], p[1] } else null,
            .size = .{ @floatFromInt(vp.size[0]), @floatFromInt(vp.size[1]) },
            .press_started = vp.press_started,
            .held = vp.held,
            .released = v.was_held and !vp.held,
            .shift = in.shift,
        };
        v.was_held = vp.held;
        if (vp.press_started) v.dragged = false;
        if (vp.drag) |d| {
            v.dragged = true;
            if (!v.captured) {
                if (in.shift) v.camera.pan(d[0], d[1], @floatFromInt(@max(v.size[1], 1))) else v.camera.orbit(d[0], d[1]);
            }
        }
        if (vp.wheel != 0) v.camera.dolly(vp.wheel);
        if (vp.clicked and !v.dragged) {
            ptr.clicked = true;
            if (!v.tool) if (svc) |s| if (ptr.at) |p| if (p[0] >= 0 and p[1] >= 0) {
                const hit = s.pick(view_id, @intFromFloat(p[0]), @intFromFloat(p[1]));
                v.selected = if (hit) |h| .{ .body = h.id - 1, .face = h.tag } else null;
            };
        }
        if (!vp.held) v.captured = false;
        return ptr;
    }

    /// 视口里一个逻辑像素对应的世界长度（目标点处）：画固定像素大小的标记、按像素定捕捉距离。
    /// 按逻辑像素：200% 缩放下按物理像素算的标记和捕捉距离只有一半大（配合工具的标记实际碰到）
    pub fn worldPerPixel(v: *const View3d) f64 {
        return v.px_scale * 2 * v.camera.distance * @tan(@as(f64, v.camera.fov_y) / 2) / @max(@as(f64, @floatFromInt(v.size[1])), 1);
    }
};

/// 格距：按相机距离取 10 的整数次幂，屏幕上大致每格几十像素
fn gridSpacing(distance: f64) f32 {
    return @floatCast(std.math.pow(f64, 10, @floor(std.math.log10(@max(distance, 1e-6) / 20))));
}

/// sRGB → 线性
fn linear(c: [3]f32) [4]f32 {
    var out: [4]f32 = .{ 0, 0, 0, 1 };
    for (c, 0..) |x, i| out[i] = if (x <= 0.04045) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
    return out;
}
