//! 机械设计插件（docs/design/mech.md）：`.mech` 文档的编辑器。M0：解析文档、用 cad 建模和布尔、网格化，
//! 在三维视图里看（转、平移、推拉、标准视图），点选面（状态栏显示选中了哪个体的哪个面、什么曲面）。
//! 草图、特征树、装配、运动仿真在后面的阶段加。
//!
//! 三维渲染在宿主（显卡在宿主、插件在热重载的 DLL 里）：IDE 应用每帧把 Ctx 里的渲染服务填进 `State.render`。
const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit");
const ui = @import("ui");
const core = @import("core");
const kernel = core.kernel;
const ide = @import("ide");
const render = @import("render");
pub const document = @import("document.zig");
pub const view3d = @import("view3d.zig");
pub const edit = @import("edit.zig");
pub const panels = @import("panels.zig");
pub const sketch_mode = @import("sketch_mode.zig");
pub const playback = @import("playback.zig");
pub const gltf = @import("gltf.zig");
pub const mjcf = @import("mjcf.zig");
pub const mate = @import("mate.zig");
const View3d = view3d.View3d;

pub const name = "mech";
pub const inject = .{ide.Registry};

pub const Service = struct {
    reg: *ide.Registry,
    /// 宿主的三维渲染服务（IDE 应用每帧填；无头时是 null）
    render: ?render.Service = null,
    /// 叫醒界面（IDE 应用每帧填宿主的 platform.wake）：后台建模做完时叫
    wake: ?*const fn () void = null,
};

/// 一次后台建模：解析 + 建模 + 布尔 + 网格化在自己的线程里做（调试构建下几秒到几十秒），界面不等。
/// 做完设 done、叫醒界面；界面线程看到 done 后 join、接管结果
const Job = struct {
    gpa: Allocator,
    text: []u8,
    /// 解析出的文档和说明文字都在这里（建好的体名引用它）
    arena: std.heap.ArenaAllocator,
    built: ?document.Built = null,
    /// 解析或建模失败的说明
    problem: ?[]const u8 = null,
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    wake: ?*const fn () void,
    /// 界面时间（秒）：第一次画时记下，显示已用的时间
    started: ?f64 = null,

    fn start(gpa: Allocator, text: []const u8, wake: ?*const fn () void) !*Job {
        const j = try gpa.create(Job);
        errdefer gpa.destroy(j);
        j.* = .{ .gpa = gpa, .text = try gpa.dupe(u8, text), .arena = .init(gpa), .wake = wake };
        errdefer gpa.free(j.text);
        j.thread = try std.Thread.spawn(.{}, run, .{j});
        return j;
    }

    fn run(j: *Job) void {
        defer {
            j.done.store(true, .release);
            if (j.wake) |w| w();
        }
        const a = j.arena.allocator();
        var diag: core.jsonc.Diagnostic = .{};
        const doc = document.parse(a, j.text, &diag) catch |err| {
            j.problem = if (err == error.OutOfMemory) "内存不够" else a.dupe(u8, diag.message()) catch "文档写错了";
            return;
        };
        var fail: document.Failure = .{};
        j.built = document.buildReporting(j.gpa, &doc, &fail) catch |err| {
            j.problem = fail.describe(a, err);
            return;
        };
    }

    /// 等线程做完（还在跑就阻塞：关文档时）、释放
    fn destroy(j: *Job) void {
        if (j.thread) |t| t.join();
        if (j.built) |*b| b.deinit();
        j.arena.deinit();
        j.gpa.free(j.text);
        j.gpa.destroy(j);
    }
};

/// 界面修改的撤销 / 重做：每次面板、草图、agent 换掉整篇文本之前存一份改之前的全文（自己定的：文档就是文本，
/// 快照最简单、不会和文本对不上；一份几 KB，留最近 100 步）
const History = struct {
    undo: std.ArrayList([]u8) = .empty,
    redo: std.ArrayList([]u8) = .empty,
    const limit = 100;

    fn deinit(h: *History, gpa: Allocator) void {
        for (h.undo.items) |t| gpa.free(t);
        for (h.redo.items) |t| gpa.free(t);
        h.undo.deinit(gpa);
        h.redo.deinit(gpa);
    }

    /// 要换掉 before 了：记下它，重做的都丢掉
    fn record(h: *History, gpa: Allocator, before: []const u8) void {
        const copy = gpa.dupe(u8, before) catch return;
        h.undo.append(gpa, copy) catch return gpa.free(copy);
        if (h.undo.items.len > limit) gpa.free(h.undo.orderedRemove(0));
        for (h.redo.items) |t| gpa.free(t);
        h.redo.clearRetainingCapacity();
    }

    /// 撤销（back）或重做：返回要换上的文本（调用方拥有），现在的文本放到另一边
    fn step(h: *History, gpa: Allocator, current: []const u8, back: bool) ?[]u8 {
        const from = if (back) &h.undo else &h.redo;
        const to = if (back) &h.redo else &h.undo;
        const next = from.pop() orelse return null;
        const copy = gpa.dupe(u8, current) catch return next;
        to.append(gpa, copy) catch gpa.free(copy);
        return next;
    }
};

/// 打开的一个文档
const Doc = struct {
    text: std.ArrayList(u8) = .empty,
    history: History = .{},
    /// 显示着的结果（做完的那次建模）和正在做的
    current: ?*Job = null,
    building: ?*Job = null,
    /// 建模期间文字又变了：做完再建一次
    queued: bool = false,
    view: View3d = .{},
    bodies: std.ArrayList(view3d.Body) = .empty,
    /// 外面换的整篇内容（agent 改了文件）：下一次画时重建
    pending: ?[]u8 = null,
    panels: panels.Panels = .{},
    /// 面板读的解析结果：文字变了才重新解析（界面线程上，jsonc 解析很快）；解析不了是 null
    parsed: ?document.Document = null,
    /// 文本里参数的原样（参数面板），和 parsed 同一个 arena
    param_sources: []const document.ParamSource = &.{},
    parsed_arena: ?std.heap.ArenaAllocator = null,
    parsed_hash: u64 = 0,
    /// 上一帧视图里点选的体：变了才同步到面板的选中（否则树里选的会被视图盖掉）
    last_pick: ?usize = null,
    /// 草图模式（编辑着的草图）：null 是普通的零件编辑
    sketch: ?sketch_mode.Editor = null,
    /// 运动算例的回放
    playback: playback.Playback = .{},

    /// 进草图模式：记下相机、正视于草图平面（正交）、框住草图
    fn enterSketch(d: *Doc, gpa: Allocator, index: usize, sd: *const document.SketchDoc) void {
        d.leaveSketch();
        var e = sketch_mode.Editor.init(gpa, index, sd) catch return;
        e.saved_camera = d.view.camera;
        d.view.camera.face(sd.plane.normal);
        d.view.camera.ortho = true;
        if (e.bounds()) |b| {
            const pad: @Vector(3, f64) = @splat(@max(@reduce(.Max, b[1] - b[0]) * 0.2, 5));
            d.view.fitBox(b[0] - pad, b[1] + pad);
        } else d.view.camera.target = sd.plane.origin;
        d.view.selected = null;
        d.sketch = e;
    }

    /// 退出草图模式：相机回到进来前
    fn leaveSketch(d: *Doc) void {
        const e = &(d.sketch orelse return);
        if (e.saved_camera) |c| d.view.camera = c;
        e.deinit();
        d.sketch = null;
    }

    /// 文字变了就重新解析
    fn reparse(d: *Doc, gpa: Allocator) void {
        const h = std.hash.Wyhash.hash(0, d.text.items);
        if (d.parsed_arena != null and h == d.parsed_hash) return;
        if (d.parsed_arena) |*a| a.deinit();
        d.parsed_arena = .init(gpa);
        d.parsed_hash = h;
        var diag: core.jsonc.Diagnostic = .{};
        const text = if (std.mem.trim(u8, d.text.items, " \r\n\t").len == 0) "{}" else d.text.items;
        d.parsed = document.parse(d.parsed_arena.?.allocator(), text, &diag) catch null;
        d.param_sources = document.parameterSources(d.parsed_arena.?.allocator(), text);
        if (d.parsed) |*p| d.panels.validate(p);
    }
};

const State = Service;

pub fn init(self: *State, ctx: kernel.Ctx(@This()), _: struct {}) !void {
    self.* = .{ .reg = ctx.get(ide.Registry) };
    try self.reg.addEditor(ctx.scope, .{ .id = "mech", .extensions = &.{"mech"}, .ctx = self, .open = open, .draw = draw, .close = close, .contents = contents, .replace = replace });
    try self.reg.addStatus(ctx.scope, .{ .id = "mech.selection", .side = .left, .draw = .of(self, drawStatus) });
    try self.reg.addCommand(ctx.scope, .{ .command = .{ .id = "mech.new", .label = "新建机械零件", .icon = &kit.lucide.box, .group = "文件" }, .run = .of(self, newPart) });
    try self.reg.addCommand(ctx.scope, .{ .command = .{ .id = "mech.export_gltf", .label = "导出模型和动画（glTF）", .icon = &kit.lucide.download, .group = "文件" }, .run = .of(self, exportGltf) });
    try self.reg.addCommand(ctx.scope, .{ .command = .{ .id = "mech.export_step", .label = "导出 STEP", .icon = &kit.lucide.download, .group = "文件" }, .run = .of(self, exportStep) });
    try self.reg.addCommand(ctx.scope, .{ .command = .{ .id = "mech.export_mjcf", .label = "导出仿真模型（MuJoCo MJCF）", .icon = &kit.lucide.download, .group = "文件" }, .run = .of(self, exportMjcf) });
    try self.reg.addCommand(ctx.scope, .{ .command = .{ .id = "mech.import_mjcf", .label = "导入 MuJoCo 模型（当前的 MJCF .xml）", .icon = &kit.lucide.upload, .group = "文件" }, .run = .of(self, importMjcf) });
}

/// 导出用：当前机械文档显示着的建模结果，和建它的那份文字重新解析出的文档（在 a 里）
const Exporting = struct { stem: []const u8, doc: document.Document, built: *const document.Built };

fn exporting(self: *State, a: Allocator) ?Exporting {
    const doc = self.reg.active orelse return null;
    if (!std.mem.eql(u8, doc.editor, "mech")) return null;
    const d: *Doc = @ptrCast(@alignCast(doc.state));
    const job = d.current orelse return null;
    const built = if (job.built) |*b| b else return null;
    var diag: core.jsonc.Diagnostic = .{};
    const parsed = document.parse(a, job.text, &diag) catch return null;
    const stem = if (std.mem.endsWith(u8, doc.path, ".mech")) doc.path[0 .. doc.path.len - 5] else doc.path;
    return .{ .stem = stem, .doc = parsed, .built = built };
}

/// 当前的机械文档导出成同名的 .glb（建好的体 + 运动算例烘焙的动画，见 gltf.zig）；应用写盘
fn exportGltf(self: *State, _: void) void {
    var arena: std.heap.ArenaAllocator = .init(self.reg.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const e = exporting(self, a) orelse return;
    const glb = gltf.write(a, e.built) catch |err| {
        std.log.warn("mech: export glTF: {t}", .{err});
        return;
    };
    self.reg.requestExport(a.print("{s}.glb", .{e.stem}) catch return, glb);
}

/// 当前的机械文档导出成同名的 .step（每个体一个实体，见 cad.step）；应用写盘
fn exportStep(self: *State, _: void) void {
    var arena: std.heap.ArenaAllocator = .init(self.reg.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const e = exporting(self, a) orelse return;
    const text = document.writeStep(a, e.built, std.Io.Dir.path.basename(e.stem)) catch |err| {
        std.log.warn("mech: export STEP: {t}", .{err});
        return;
    };
    self.reg.requestExport(a.print("{s}.step", .{e.stem}) catch return, text);
}

/// 当前的机械文档导出成同名的 MuJoCo 模型 .xml（零件、关节、闭环、关系，见 mjcf.zig）；没导出的东西记进日志
fn exportMjcf(self: *State, _: void) void {
    var arena: std.heap.ArenaAllocator = .init(self.reg.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const e = exporting(self, a) orelse return;
    const asm_doc = if (e.doc.assembly) |*x| x else {
        std.log.warn("mech: export MJCF: the document has no assembly", .{});
        return;
    };
    const ex = mjcf.write(a, std.Io.Dir.path.basename(e.stem), asm_doc, e.built) catch |err| {
        std.log.warn("mech: export MJCF: {t}", .{err});
        return;
    };
    for (ex.notes) |n| std.log.info("mech: export MJCF: {s}", .{n});
    self.reg.requestExport(a.print("{s}.xml", .{e.stem}) catch return, ex.xml);
}

/// 当前打开的 MJCF（.xml，编辑器里的内容，没存盘的也算）转成同名的 .mech 并打开（mjcf.read）；没导入的东西写在文档开头的注释里
fn importMjcf(self: *State, _: void) void {
    const doc = self.reg.active orelse return;
    if (!std.mem.endsWith(u8, doc.path, ".xml")) {
        std.log.warn("mech: import MJCF: open the MuJoCo .xml first (active: {s})", .{doc.path});
        return;
    }
    const ed = self.reg.editor(doc.editor) orelse return;
    const get = ed.contents orelse return;
    var arena: std.heap.ArenaAllocator = .init(self.reg.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const im = mjcf.read(a, get(ed.ctx, doc.state)) catch |err| {
        std.log.warn("mech: import MJCF: {t}", .{err});
        return;
    };
    for (im.notes) |n| std.log.info("mech: import MJCF: {s}", .{n});
    self.reg.requestCreate(a.print("{s}.mech", .{doc.path[0 .. doc.path.len - 4]}) catch return, im.text);
}

/// 新建一个空的零件文档（应用写在工作目录下、重名时加序号）并打开
fn newPart(self: *State, _: void) void {
    self.reg.requestCreate("零件.mech", edit.template);
}

/// 按现在的文字开始后台建模；正在建就排队（做完再建）
fn requestBuild(self: *const State, gpa: Allocator, d: *Doc) void {
    if (d.building != null) {
        d.queued = true;
        return;
    }
    d.building = Job.start(gpa, d.text.items, self.wake) catch |err| blk: {
        std.log.warn("mech: start build: {t}", .{err});
        break :blk null;
    };
}

/// 后台建模做完了：换上新结果（旧的释放），排着队的接着建
fn collect(self: *const State, gpa: Allocator, d: *Doc) void {
    const j = d.building orelse return;
    if (!j.done.load(.acquire)) return;
    j.thread.?.join();
    j.thread = null;
    d.building = null;
    if (d.current) |c| c.destroy();
    d.current = j;
    d.bodies.clearRetainingCapacity();
    d.view.invalidate();
    d.view.selected = null;
    d.playback.drag.clear();
    if (j.built) |*built| for (built.bodies.items) |*b| d.bodies.append(gpa, .{
        .positions = b.positions.items,
        .normals = b.normals.items,
        .triangles = b.triangles.items,
        .tags = b.tags.items,
        .edges = b.edges.items,
        .color = b.color,
    }) catch {};
    if (d.queued) {
        d.queued = false;
        requestBuild(self, gpa, d);
    }
}

fn open(ctx: *anyopaque, gpa: Allocator, _: []const u8, bytes: []const u8) anyerror!*anyopaque {
    const self: *State = @ptrCast(@alignCast(ctx));
    const d = try gpa.create(Doc);
    errdefer gpa.destroy(d);
    d.* = .{};
    try d.text.appendSlice(gpa, bytes);
    requestBuild(self, gpa, d);
    return d;
}

fn draw(ctx: *anyopaque, g: *kit.Gui, doc: *ide.Document) void {
    const self: *State = @ptrCast(@alignCast(ctx));
    const d: *Doc = @ptrCast(@alignCast(doc.state));
    const gpa = g.gpa();
    if (d.pending) |p| {
        d.text.clearRetainingCapacity();
        d.text.appendSlice(gpa, p) catch {};
        gpa.free(p);
        d.pending = null;
        requestBuild(self, gpa, d);
    }
    collect(self, gpa, d);
    const col = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .min_width = .none } });
    defer col.end();
    if (d.building) |j| {
        // 正在建模：一行转圈 + 已用的秒数（每秒跳一下），旧的模型照样显示
        const now = g.input().time;
        const t0 = j.started orelse now;
        j.started = t0;
        const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .padding = .{ .x = .sm, .y = .xxs }, .shrink = .off } });
        defer row.end();
        g.spinner(.{ .size = .sm, .label = "正在建模" });
        _ = g.text(g.core.fmt("正在建模 · {d} 秒{s}", .{ @as(u64, @intFromFloat(now - t0)), if (d.queued) "（文档又改了，做完再建一次）" else "" }), .{ .size = .sm, .tone = .muted });
        g.core.wakeAt(@floor(now) + 1);
    }
    const study: ?*const document.assembly.Result = if (d.current) |c| (if (c.built) |*b| (if (b.study) |*s| s else null) else null) else null;
    const problem: ?[]const u8 = if (d.current) |c| (c.problem orelse if (study) |s| s.problem else null) else null;
    // 草图：欠约束蓝、全约束白、矛盾红（同常见 CAD 的习惯）；编辑着的那个由草图编辑器画
    var overlays: std.ArrayList(render.Lines) = .empty;
    const built: ?*const document.Built = if (d.current) |c| (if (c.built) |*b| b else null) else null;
    if (built) |b| for (b.sketches.items) |*sk| {
        if (d.sketch) |*e| if (std.mem.eql(u8, e.name, sk.name)) continue;
        const colors = [3][4]f32{ .{ 0.3, 0.6, 1, 1 }, .{ 0.92, 0.93, 0.96, 1 }, .{ 1, 0.25, 0.2, 1 } };
        for (sk.lines, colors) |l, rgba| if (l.items.len > 0) overlays.append(g.core.arena(), .{ .points = l.items, .color = rgba }) catch {};
    };
    d.reparse(gpa);
    // 视图里点选了另一个体：面板跟着选它
    const pick: ?usize = if (d.view.selected) |s| s.body else null;
    if (pick != d.last_pick) {
        d.last_pick = pick;
        if (pick) |b| d.panels.selection = .{ .body = b };
    }
    const parsed = if (d.parsed) |*p| p else {
        // 文本解析不了（上面的提示说了哪里错）：只显示视图，改好文本再用面板
        if (problem) |msg| problemAlert(g, msg);
        _ = d.view.draw(g, self.render, std.hash.Wyhash.hash(0x6D65_6368, doc.path), d.bodies.items, overlays.items, &.{});
        return;
    };
    const in: panels.Input = .{ .doc = parsed, .param_sources = d.param_sources, .built = built, .study = if (study) |s| .{ .result = s, .t = d.playback.t } else null };
    // 进 / 出草图模式
    if (d.panels.edit_sketch) |i| {
        d.panels.edit_sketch = null;
        if (i < parsed.sketches.len) d.enterSketch(gpa, i, &parsed.sketches[i]);
    }
    var finish = false;
    var op: ?edit.Op = null;
    if (d.sketch) |*e| {
        finish = sketch_mode.toolbar(g, e);
        const more = e.overlays(g.core.arena(), d.view.worldPerPixel()) catch &.{};
        overlays.appendSlice(g.core.arena(), more) catch {};
    } else {
        d.panels.can_undo = d.history.undo.items.len > 0;
        d.panels.can_redo = d.history.redo.items.len > 0;
        op = panels.toolbar(g, &d.panels, in);
    }
    // 撤销 / 重做：工具栏的按钮和 Ctrl+Z / Ctrl+Y（Ctrl+Shift+Z），焦点在输入框里时让给输入框；
    // 草图模式里撤销先退出草图（编辑器自己持有一份草图，换了文本就对不上）
    if (op == null) {
        const typing = g.input().focus_in_text;
        const undo = d.panels.undo_requested or (!typing and g.core.hotkey(ui.Hotkey.parse("Ctrl+Z")));
        const redo = d.panels.redo_requested or (!typing and (g.core.hotkey(ui.Hotkey.parse("Ctrl+Y")) or g.core.hotkey(ui.Hotkey.parse("Ctrl+Shift+Z"))));
        d.panels.undo_requested = false;
        d.panels.redo_requested = false;
        if (undo or redo) if (d.history.step(gpa, d.pending orelse d.text.items, undo)) |next| {
            if (d.sketch != null) d.leaveSketch();
            if (d.pending) |p| gpa.free(p);
            d.pending = next;
            doc.dirty = true;
            g.core.wakeAt(0);
        };
    }
    // 特征树里选中的体 / 装配里选中的零件：视图里高亮
    d.view.highlight = switch (d.panels.selection) {
        .body => |b| .{ .body = @intCast(b) },
        .assembly => |it| if (it == .part) .{ .instance = @intCast(it.part) } else .none,
        else => .none,
    };
    // 装配：时间轴和当前时刻各零件的姿态（草图模式里看体本身）
    d.view.instances = null;
    d.view.alarm = &.{};
    if (d.sketch == null) if (study) |s| if (s.frames.len > 0) {
        playback.bar(g, &d.playback, s, if (parsed.assembly) |*asm_doc| asm_doc else null);
        const bounds = g.core.arena().alloc([2][3]f64, d.current.?.built.?.bodies.items.len) catch @panic("OOM");
        for (bounds, d.current.?.built.?.bodies.items) |*bb, b| bb.* = b.bounds;
        if (d.playback.shown(s)) |shown| d.view.instances = playback.instances(g.core.arena(), s, shown, d.playback.explode, bounds);
        d.view.alarm = playback.alarm(g.core.arena(), &d.playback);
        const ground = if (parsed.assembly) |x| x.study.ground orelse 0 else 0;
        overlays.appendSlice(g.core.arena(), playback.balanceLines(g.core.arena(), s, d.playback.t, ground)) catch {};
        // 选中的零件：画它的轨迹
        if (d.panels.selection == .assembly) if (d.panels.selection.assembly == .part) {
            overlays.appendSlice(g.core.arena(), playback.trajectory(g.core.arena(), s, d.panels.selection.assembly.part, d.playback.t)) catch {};
        };
    };
    // 工具接管左键：草图模式、点棱倒圆角 / 倒角（只在看零件本身时：装配里各零件挤到了别处）
    const edge_tool = if (d.sketch == null and d.view.instances == null) d.panels.edge_tool else null;
    // 配合工具：只在装配好的样子上用；悬停推断的配合坐标系和已点的第一个画在上面（上一帧指针的结果）
    const mate_tool: ?*mate.Tool = if (d.sketch == null and d.view.instances != null) (if (d.panels.mate) |*t| t else null) else null;
    if (mate_tool) |t| overlays.appendSlice(g.core.arena(), mate.overlay(g.core.arena(), t, d.view.instances.?, mateScale(d))) catch {};
    d.view.tool = d.sketch != null or edge_tool != null or mate_tool != null;
    {
        const row = g.flex(.{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none, .min_width = .none } });
        defer row.end();
        const side: kit.flex.Props = .{ .layout = .{ .direction = .column, .gap = .sm, .padding = .{ .x = .sm, .y = .sm }, .shrink = .off, .overflow = .clip }, .look = .{ .background = .surface } };
        {
            var o = side;
            o.raw = .{ .width_px = 240 };
            const l = g.flex(o);
            defer l.end();
            panels.left(g, &d.panels, in);
        }
        const labels: []const view3d.Label = if (d.sketch) |*e| e.dimensionLabels(g.core.arena()) catch &.{} else &.{};
        const view_id = std.hash.Wyhash.hash(0x6D65_6368, doc.path);
        const ptr = d.view.draw(g, self.render, view_id, d.bodies.items, overlays.items, labels);
        if (d.sketch == null and mate_tool == null and d.playback.drag.on) if (study) |s| if (parsed.assembly) |*asm_doc| {
            dragMechanism(self, g, d, view_id, ptr, asm_doc, s, built.?);
        };
        {
            // 用滚动区自己的 overflow（side 的 clip 会盖掉 scroll_y，下面的选型表滚不到：实际碰到）
            var lay = side.layout;
            lay.overflow = .unset;
            const r = g.scrollArea(.{ .layout = lay, .look = side.look, .raw = .{ .width_px = 360 } });
            defer r.end();
            // 建模的问题放在右栏顶上：放在视口上方会把视口挤下去，画草图时点歪（实际碰到）
            if (problem) |msg| problemAlert(g, msg);
            if (d.sketch) |*e| sketch_mode.panel(g, e) else if (panels.right(g, &d.panels, in)) |x| {
                op = x;
            }
        }
        if (edge_tool) |t| if (ptr.clicked and op == null) if (built) |b| {
            op = edgeClick(self, g, d, view_id, ptr, parsed, b, t);
        };
        if (mate_tool) |t| if (built) |b| if (parsed.assembly) |*asm_doc| {
            const before = t.hover;
            // Esc 只在点了第一个之后要（重选），否则让给别的
            const esc = t.first != null and g.core.takeEscape(std.hash.Wyhash.hash(0x3A7E, doc.path));
            const ray: ?mate.Ray = if (ptr.at) |at| blk: {
                const r = d.view.camera.ray(at, ptr.size);
                break :blk .{ .origin = r.origin, .dir = r.dir };
            } else null;
            if (t.pointer(g.core.arena(), b, asm_doc, d.view.instances.?, ray, ptr.clicked and op == null, esc, mateScale(d))) |next| op = .{ .set_assembly = next };
            // 推断的变了：再画一帧把标记换过去
            if (!std.meta.eql(before, t.hover)) g.core.wakeAt(0);
        };
        // 草图模式：视口的左键交给草图编辑器；Esc（没有更上层的浮层要它时）、Delete（焦点不在输入框里时）
        if (d.sketch) |*e| {
            const esc = g.core.takeEscape(std.hash.Wyhash.hash(0x5E7C, doc.path));
            const del = g.core.hotkey(ui.Hotkey.parse("Delete")) and !g.input().focus_in_text;
            const captured = e.frame(.{
                .camera = d.view.camera,
                .at = ptr.at,
                .size = ptr.size,
                .press_started = ptr.press_started,
                .held = ptr.held,
                .clicked = ptr.clicked,
                .released = ptr.released,
                .shift = ptr.shift,
                .escape = esc,
                .delete = del,
                .scale = d.view.px_scale,
            }) catch false;
            if (captured) d.view.captured = true;
        }
    }
    if (d.sketch) |*e| {
        if (e.commit) {
            e.commit = false;
            op = .{ .set_sketch = .{ .index = e.index, .sketch = e.view() } };
        }
        if (finish) {
            // 完成：还没写回的也写回（set_sketch 在下面套上文本，编辑器的列表要活到那之后）
            if (op == null) op = .{ .set_sketch = .{ .index = e.index, .sketch = e.view() } };
        }
    }
    defer if (finish) d.leaveSketch();
    if (op) |x| {
        // 新文本下一帧开头再换（走 pending）：这一帧界面节点的文字还引用着解析出的名字，名字引用着现在的文本
        const next = edit.apply(gpa, d.text.items, x) catch |err| {
            std.log.warn("mech: edit: {t}", .{err});
            return;
        };
        d.history.record(gpa, d.pending orelse d.text.items);
        if (d.pending) |p| gpa.free(p);
        d.pending = next;
        doc.dirty = true;
        d.panels.applied(parsed, x);
        g.core.wakeAt(0);
    }
}

/// 拖动模式下视口里的左键（playback.Drag）：按下时拾取，按在零件上就接住这次按下（不转视角）、记下按到的点；
/// 按着移动时把那一点拉到指针的视线和拖动平面的交点，装配跟着解；松开放下（姿态留着）
fn dragMechanism(self: *State, g: *kit.Gui, d: *Doc, view_id: u64, ptr: view3d.Pointer, asm_doc: *const document.assembly.Assembly, s: *const document.assembly.Result, built: *const document.Built) void {
    const gpa = g.gpa();
    const drag = &d.playback.drag;
    if (ptr.released or !ptr.held) drag.grab = null;
    const at = ptr.at orelse return;
    const shown = d.playback.shown(s) orelse return;
    if (ptr.press_started) {
        const svc = self.render orelse return;
        if (at[0] < 0 or at[1] < 0) return;
        const hit = svc.pick(view_id, @intFromFloat(at[0]), @intFromFloat(at[1])) orelse return;
        if (hit.id == 0 or hit.id - 1 >= s.part_body.len) return;
        const ray = d.view.camera.ray(at, ptr.size);
        drag.begin(hit.id - 1, .{ hit.point[0], hit.point[1], hit.point[2] }, shown, ray.dir);
        d.playback.playing = false;
        d.view.captured = true;
        return;
    }
    if (drag.grab == null or !ptr.held) return;
    const arena = g.core.arena();
    const n = built.bodies.items.len;
    const names = arena.alloc([]const u8, n) catch return;
    const meshes = arena.alloc(document.assembly.Mesh, n) catch return;
    for (built.bodies.items, names, meshes) |*b, *nm, *ms| {
        nm.* = b.name;
        ms.* = .{ .positions = b.positions.items, .triangles = b.triangles.items };
    }
    const ray = d.view.camera.ray(at, ptr.size);
    drag.move(gpa, asm_doc, s, names, meshes, shown, ray.origin, ray.dir) catch |err| {
        std.log.warn("mech: drag: {t}", .{err});
        drag.grab = null;
    };
}

/// 点棱工具（panels.EdgeTool）：点在棱附近（12 像素内）就给这条棱加一个倒圆角 / 倒角，按棱两侧面的名字写进文档
fn edgeClick(self: *State, g: *kit.Gui, d: *Doc, view_id: u64, ptr: view3d.Pointer, parsed: *const document.Document, built: *const document.Built, tool: panels.EdgeTool) ?edit.Op {
    const at = ptr.at orelse return null;
    if (at[0] < 0 or at[1] < 0) return null;
    const svc = self.render orelse return null;
    const hit = svc.pick(view_id, @intFromFloat(at[0]), @intFromFloat(at[1])) orelse return null;
    if (hit.id == 0 or hit.id - 1 >= parsed.bodies.len) return null;
    const bi = hit.id - 1;
    if (tool == .open_face) {
        // 开口：点到的面的名字加进 / 移出掏空的开口面（点到内腔的面按它对应的外面算；口沿面继承开口面的名字，再点就封上）
        if (bi >= built.bodies.items.len or hit.tag >= built.bodies.items[bi].faces.items.len) return null;
        const raw = document.faceName(built, bi, hit.tag);
        const prefix = @import("physics").cad.ops.hollow.name_prefix;
        const fname = if (std.mem.startsWith(u8, raw, prefix)) raw[prefix.len..] else raw;
        if (fname.len == 0) return null;
        var body = parsed.bodies[bi];
        var h = body.hollow orelse document.HollowDoc{};
        const arena = g.core.arena();
        const at_i = for (h.open, 0..) |x, j| {
            if (std.mem.eql(u8, x, fname)) break j;
        } else null;
        h.open = if (at_i) |j| std.mem.concat(arena, []const u8, &.{ h.open[0..j], h.open[j + 1 ..] }) catch return null else std.mem.concat(arena, []const u8, &.{ h.open, &.{arena.dupe(u8, fname) catch return null} }) catch return null;
        body.hollow = h;
        d.panels.selection = .{ .body = bi };
        return .{ .set_body = .{ .index = bi, .body = body } };
    }
    const p: [3]f64 = .{ hit.point[0], hit.point[1], hit.point[2] };
    // 点处一个像素的世界长度：worldPerPixel 是目标点处的，按到眼睛的距离换算
    const eye = d.view.camera.eye();
    const off = @as(@Vector(3, f64), p) - eye;
    const scale = @sqrt(@reduce(.Add, off * off)) / @max(d.view.camera.distance, 1e-9);
    const e = document.pickEdge(built, bi, p, d.view.worldPerPixel() * scale * 12) orelse return null;
    var body = parsed.bodies[bi];
    const arena = g.core.arena();
    const size = d.panels.edge_size;
    switch (tool) {
        .fillet => body.fillets = std.mem.concat(arena, document.FilletDoc, &.{ body.fillets, &.{.{ .edge = e.edge, .near = e.near, .radius = size }} }) catch return null,
        .chamfer => body.chamfers = std.mem.concat(arena, document.ChamferDoc, &.{ body.chamfers, &.{.{ .edge = e.edge, .near = e.near, .distance = size }} }) catch return null,
        .open_face => unreachable,
    }
    d.panels.selection = .{ .body = bi };
    return .{ .set_body = .{ .index = bi, .body = body } };
}

/// 配合工具用的像素尺度：透视时一个逻辑像素的世界长度和到眼睛的距离成正比（worldPerPixel 是目标点处的）
fn mateScale(d: *const Doc) mate.Scale {
    const wpp = d.view.worldPerPixel();
    if (d.view.camera.ortho) return .{ .constant = wpp };
    return .{ .eye = d.view.camera.eye(), .per_distance = wpp / @max(d.view.camera.distance, 1e-9) };
}

/// 建模的问题（右栏顶上的红框）
fn problemAlert(g: *kit.Gui, msg: []const u8) void {
    var a = g.alert(.{ .tone = .danger, .variant = .surface, .title = "文档有问题" });
    defer a.end();
    _ = g.text(msg, .{ .mono = true, .size = .sm });
}

/// 状态栏左边：选中的面
fn drawStatus(self: *State, g: *kit.Gui) void {
    const doc = self.reg.active orelse return;
    if (!std.mem.eql(u8, doc.editor, "mech")) return;
    const d: *Doc = @ptrCast(@alignCast(doc.state));
    const cur = d.current orelse return;
    const built = cur.built orelse return;
    const sel = d.view.selected orelse {
        var w: std.Io.Writer.Allocating = .init(g.core.arena());
        w.writer.print("{d} 个体", .{built.bodies.items.len}) catch {};
        for (built.sketches.items) |sk| {
            w.writer.print(" · 草图 {s}：", .{sk.name}) catch {};
            if (sk.conflicts > 0) w.writer.print("{d} 个矛盾的约束", .{sk.conflicts}) catch {} else if (sk.dof > 0) w.writer.print("还有 {d} 个自由度", .{sk.dof}) catch {} else w.writer.writeAll("全约束") catch {};
            if (!sk.converged) w.writer.writeAll("（没解出来）") catch {};
        }
        _ = g.text(w.written(), .{ .size = .sm, .tone = .muted });
        return;
    };
    if (sel.body >= built.bodies.items.len) return;
    const b = built.bodies.items[sel.body];
    if (sel.face >= b.faces.items.len) return;
    // 面的名字（拓扑命名）：倒圆角 / 倒角的 edge 写棱两侧面的名字
    const fname = document.faceName(&built, sel.body, sel.face);
    _ = g.text(g.core.fmt("选中：{s} · 面 {d}{s}{s}（{s}）", .{ if (b.name.len > 0) b.name else "未命名", sel.face, if (fname.len > 0) " · " else "", fname, document.surfaceKind(&built, sel.body, sel.face) }), .{ .size = .sm, .tone = .muted });
}

fn replace(_: *anyopaque, gpa: Allocator, state: *anyopaque, bytes: []const u8) void {
    const d: *Doc = @ptrCast(@alignCast(state));
    // agent 换的也能撤销（内容没变的不记：存盘后从磁盘重读）
    if (!std.mem.eql(u8, d.pending orelse d.text.items, bytes)) d.history.record(gpa, d.pending orelse d.text.items);
    if (d.pending) |p| gpa.free(p);
    d.pending = gpa.dupe(u8, bytes) catch null;
}

fn close(ctx: *anyopaque, gpa: Allocator, state: *anyopaque) void {
    const self: *State = @ptrCast(@alignCast(ctx));
    const d: *Doc = @ptrCast(@alignCast(state));
    d.leaveSketch();
    d.view.deinit(gpa, self.render);
    d.panels.deinit(gpa);
    d.history.deinit(gpa);
    d.playback.drag.deinit(gpa);
    if (d.parsed_arena) |*a| a.deinit();
    if (d.pending) |p| gpa.free(p);
    // 还在建的等它做完（建模不能中途停）
    if (d.building) |j| j.destroy();
    if (d.current) |j| j.destroy();
    d.bodies.deinit(gpa);
    d.text.deinit(gpa);
    gpa.destroy(d);
}

fn contents(_: *anyopaque, state: *anyopaque) []const u8 {
    const d: *Doc = @ptrCast(@alignCast(state));
    return d.pending orelse d.text.items;
}

test "机械编辑器的撤销 / 重做：按快照来回走，新的修改丢掉重做；最多留 100 步" {
    const gpa = std.testing.allocator;
    var h: History = .{};
    defer h.deinit(gpa);
    h.record(gpa, "v1");
    h.record(gpa, "v2");
    // 现在是 v3：撤销两次回到 v1，重做一次到 v2
    const a = h.step(gpa, "v3", true).?;
    defer gpa.free(a);
    try std.testing.expectEqualStrings("v2", a);
    const b = h.step(gpa, a, true).?;
    defer gpa.free(b);
    try std.testing.expectEqualStrings("v1", b);
    try std.testing.expect(h.step(gpa, b, true) == null);
    const c = h.step(gpa, b, false).?;
    defer gpa.free(c);
    try std.testing.expectEqualStrings("v2", c);
    // 新的修改：重做丢掉
    h.record(gpa, c);
    try std.testing.expectEqual(@as(usize, 0), h.redo.items.len);
    for (0..150) |_| h.record(gpa, "x");
    try std.testing.expectEqual(@as(usize, History.limit), h.undo.items.len);
}

test {
    _ = document;
    _ = view3d;
    _ = edit;
    _ = panels;
    _ = sketch_mode;
    _ = document.assembly;
    _ = playback;
    _ = gltf;
    _ = mjcf;
    _ = mate;
    _ = &exportGltf;
    _ = &exportMjcf;
    _ = &exportStep;
    _ = &importMjcf;
    // 取地址让编辑器的界面代码也参与分析（不然只有编 IDE 时才报错）
    _ = &init;
    _ = &draw;
}
