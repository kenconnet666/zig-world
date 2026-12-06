//! 机械编辑器的面板（布局同 Fusion 360 / Onshape：上面工具栏、左边特征树、中间三维视图、右边属性）。
//! 面板只读解析好的文档、产生 `edit.Op`；改文本、重建在 root.zig。从零建模的路径：
//!   草图（选基准面，先放一个矩形）→ 选中草图 → 拉伸 / 旋转；或者直接加基本体 → 属性面板改参数、加减去 / 并上的形状。
//! 草图里画线、加约束（草图模式）还没做：现在改文本。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const document = @import("document.zig");
const edit = @import("edit.zig");
const Document = document.Document;
const Shape = document.Shape;
const Body = document.Body;

const ap = @import("assembly_panel.zig");
const mate = @import("mate.zig");

pub const Selection = union(enum) { none, parameters, sketch: usize, body: usize, assembly: ap.Item };

/// 视口里点选的工具（开着时点视口不选面）：倒圆角 / 倒角点棱，开口点面（加进 / 移出掏空的开口面）
pub const EdgeTool = enum { fillet, chamfer, open_face };

/// 一个打开的文档的面板状态
pub const Panels = struct {
    selection: Selection = .none,
    tree: kit.TreeState = .{},
    /// 两个分组（草图、体）第一次画时展开
    tree_ready: bool = false,
    /// 工具栏「拉伸」用的距离
    distance: f64 = 10,
    /// 点棱的工具和它的半径 / 距离（调用方在视口里处理点击）
    edge_tool: ?EdgeTool = null,
    edge_size: f64 = 2,
    /// 视口里加配合的工具（开着时悬停推断配合坐标系、先后点两个零件加关节；调用方在视口里处理）
    mate: ?mate.Tool = null,
    /// 点了「编辑草图」：调用方取走、进草图模式
    edit_sketch: ?usize = null,
    /// 撤销 / 重做：调用方画工具栏前设 can_*，工具栏的按钮设 *_requested、调用方取走
    can_undo: bool = false,
    can_redo: bool = false,
    undo_requested: bool = false,
    redo_requested: bool = false,

    pub fn deinit(p: *Panels, gpa: std.mem.Allocator) void {
        p.tree.deinit(gpa);
    }

    /// 对文档 doc（改之前的）做了 op 以后：新建的草图 / 体直接选中（接着拉伸、改参数），删掉的不再选
    pub fn applied(p: *Panels, doc: *const Document, op: edit.Op) void {
        switch (op) {
            .add_sketch => p.selection = .{ .sketch = doc.sketches.len },
            .add_shape, .extrude, .revolve => p.selection = .{ .body = doc.bodies.len },
            .delete_body, .delete_sketch => p.selection = .none,
            .set_body, .set_sketch, .set_parameters => {},
            .set_assembly => |s| if (s) |new| {
                if (ap.added(doc.assembly, new)) |item| p.selection = .{ .assembly = item } else if (p.selection == .assembly and !ap.valid(new, p.selection.assembly)) {
                    p.selection = .none;
                }
            } else {
                p.selection = .none;
            },
        }
    }

    /// 文档变了（删了、外面改了）：选中的没了就不选
    pub fn validate(p: *Panels, doc: *const Document) void {
        switch (p.selection) {
            .none, .parameters => {},
            .sketch => |i| if (i >= doc.sketches.len) {
                p.selection = .none;
            },
            .body => |i| if (i >= doc.bodies.len) {
                p.selection = .none;
            },
            .assembly => |item| if (!ap.valid(doc.assembly, item)) {
                p.selection = .none;
            },
        }
    }
};

/// 面板要的：解析好的文档，和建好的结果（可能还没有、可能是上一版文档的）
pub const Input = struct {
    doc: *const Document,
    /// 文本里参数的原样（参数面板显示、编辑表达式）
    param_sources: []const document.ParamSource = &.{},
    built: ?*const document.Built,
    /// 算例的结果和回放到的时刻（关节载荷、力矩报告）
    study: ?ap.Study = null,

    fn bodyBounds(in: Input, i: usize) ?[2][3]f64 {
        const b = in.built orelse return null;
        if (i >= b.bodies.items.len) return null;
        const r = b.bodies.items[i].bounds;
        return if (r[0][0] <= r[1][0]) r else null;
    }

    fn sketchStatus(in: Input, name: []const u8) ?*const document.BuiltSketch {
        const b = in.built orelse return null;
        for (b.sketches.items) |*s| if (std.mem.eql(u8, s.name, name)) return s;
        return null;
    }
};

const sm: kit.button.Props = .{ .variant = .ghost, .size = .sm };

/// 工具栏：草图（三个基准面）、拉伸 / 旋转（选中草图时）、四种基本体
pub fn toolbar(g: *kit.Gui, p: *Panels, in: Input) ?edit.Op {
    var op: ?edit.Op = null;
    const bar = g.flex(.{ .layout = .{ .direction = .row, .gap = .xxs, .padding = .{ .x = .xs, .y = .xxs }, .shrink = .off, .align_items = .center, .wrap = .on } });
    defer bar.end();
    {
        const u = g.iconButton("撤销", &kit.lucide.undo_2, .{ .variant = .ghost, .size = .sm, .disabled = !p.can_undo });
        g.tooltip(u, "撤销界面上的上一步修改（Ctrl+Z）", .{});
        if (u.clicked) p.undo_requested = true;
        const r = g.iconButton("重做", &kit.lucide.redo_2, .{ .variant = .ghost, .size = .sm, .disabled = !p.can_redo });
        g.tooltip(r, "重做（Ctrl+Y）", .{});
        if (r.clicked) p.redo_requested = true;
    }
    g.separator(.{ .orientation = .vertical });
    {
        var o = sm;
        o.icon = &kit.lucide.pen_line;
        o.icon_end = &kit.lucide.chevron_down;
        const r = g.button("草图", o);
        g.tooltip(r, "新建草图：选一个基准面", .{});
        if (g.menu(r, .{})) |m| {
            defer m.end();
            if (m.item("XY 平面（俯视）", .{})) op = .{ .add_sketch = .xy };
            if (m.item("XZ 平面（前视）", .{})) op = .{ .add_sketch = .xz };
            if (m.item("YZ 平面（右视）", .{})) op = .{ .add_sketch = .yz };
        }
    }
    const sketch: ?[]const u8 = if (p.selection == .sketch) in.doc.sketches[p.selection.sketch].name else null;
    {
        var o = sm;
        o.icon = &kit.lucide.box;
        o.disabled = sketch == null;
        const r = g.button("拉伸", o);
        g.tooltip(r, if (sketch == null) "先在左边选一个草图" else "把选中草图的闭合轮廓拉伸成体", .{});
        if (r.clicked) if (sketch) |s| {
            op = .{ .extrude = .{ .sketch = s, .distance = p.distance } };
        };
        o.icon = &kit.lucide.rotate_3d;
        const v = g.button("旋转", o);
        g.tooltip(v, if (sketch == null) "先在左边选一个草图" else "把选中草图的闭合轮廓绕 Z 轴转一圈（轴在属性里改）", .{});
        if (v.clicked) if (sketch) |s| {
            op = .{ .revolve = .{ .sketch = s } };
        };
    }
    g.separator(.{ .orientation = .vertical });
    const Prim = struct { []const u8, *const ui.Vector, Shape };
    const prims = [_]Prim{
        .{ "长方体", &kit.lucide.box, .{ .box = .{ .min = .{ 0, 0, 0 }, .max = .{ 40, 30, 20 } } } },
        .{ "圆柱", &kit.lucide.cylinder, .{ .cylinder = .{ .center = .{ 0, 0, 0 }, .radius = 10, .height = 30 } } },
        .{ "球", &kit.lucide.globe, .{ .sphere = .{ .radius = 15 } } },
        .{ "环体", &kit.lucide.circle, .{ .torus = .{ .large_radius = 20, .small_radius = 5 } } },
    };
    for (prims) |x| {
        var o = sm;
        o.icon = x[1];
        if (g.button(x[0], o).clicked) op = .{ .add_shape = x[2] };
    }
    g.separator(.{ .orientation = .vertical });
    // 倒圆角 / 倒角：开关，开着时在视口里点棱（按棱两侧面的名字写进文档，尺寸变了也对得上）
    const Et = struct { []const u8, EdgeTool, *const ui.Vector, []const u8 };
    for ([_]Et{
        .{ "倒圆角", .fillet, &kit.lucide.square_round_corner, "开着时在视口里点一条棱就给它倒圆角（半径在旁边改），再点一次按钮关掉" },
        .{ "倒角", .chamfer, &kit.lucide.triangle_right, "开着时在视口里点一条两个平面之间的直棱就给它倒角" },
        .{ "开口", .open_face, &kit.lucide.square_dashed, "开着时在视口里点一个平面：把体掏空（壁厚在右栏改）、这个面开口；再点一次同一个面就封上" },
    }) |t| {
        var o = sm;
        o.icon = t[2];
        const on = p.edge_tool == t[1];
        if (on) o.variant = .soft;
        const r = g.button(t[0], o);
        g.tooltip(r, t[3], .{});
        if (r.clicked) {
            p.edge_tool = if (on) null else t[1];
            p.mate = null;
        }
    }
    if (p.edge_tool) |t| if (t != .open_face) {
        _ = g.numberField(if (t == .fillet) "圆角半径" else "倒角距离", &p.edge_size, .{ .size = .sm, .step = 0.5, .min = 0.01, .unit = " mm", .raw = .{ .width_px = 120 } });
    };
    // 标准件：按标准参数造（cad.parts），放进一个菜单
    {
        var o = sm;
        o.icon = &kit.lucide.cog;
        o.icon_end = &kit.lucide.chevron_down;
        const r = g.button("标准件", o);
        g.tooltip(r, "齿轮、齿条、螺栓、螺母、轴承、液压缸、连杆、弹簧", .{});
        if (g.menu(r, .{})) |m| {
            defer m.end();
            const Part = struct { []const u8, Shape };
            const parts = [_]Part{
                .{ "渐开线齿轮", .{ .gear = .{} } },
                .{ "齿条", .{ .rack = .{} } },
                .{ "六角头螺栓", .{ .bolt = .{} } },
                .{ "六角螺母", .{ .nut = .{} } },
                .{ "深沟球轴承", .{ .bearing = .{} } },
                .{ "液压缸筒", .{ .hydraulic = .{} } },
                .{ "活塞杆", .{ .hydraulic = .{ .member = .rod } } },
                .{ "连杆", .{ .link = .{} } },
                .{ "螺旋弹簧", .{ .spring = .{} } },
            };
            for (parts) |x| if (m.item(x[0], .{})) {
                op = .{ .add_shape = x[1] };
            };
        }
    }
    g.separator(.{ .orientation = .vertical });
    if (ap.menu(g, in.doc, if (p.selection == .body) p.selection.body else null)) |x| op = x;
    mateButton(g, p, in);
    return op;
}

/// 「配合」开关和关节种类（装配里有两个以上零件、算例算出了姿态时才能用：要在装配好的样子上点）
fn mateButton(g: *kit.Gui, p: *Panels, in: Input) void {
    const parts = if (in.doc.assembly) |d| d.parts.len else 0;
    const ready = parts >= 2 and in.study != null;
    if (!ready) p.mate = null;
    var o = sm;
    o.icon = &kit.lucide.link;
    o.disabled = !ready;
    if (p.mate != null) o.variant = .soft;
    const r = g.button("配合", o);
    g.tooltip(r, if (!ready) "装配里先放两个以上的零件" else "开着时指针停在零件上推断配合坐标系（角点、棱中点、圆心、面中心、回转轴），先后点两个零件就按右边的种类连一个关节；Esc 重选第一个", .{});
    if (r.clicked) {
        p.mate = if (p.mate == null) .{} else null;
        p.edge_tool = null;
    }
    const t = if (p.mate) |*x| x else return;
    var ko = sm;
    ko.icon_end = &kit.lucide.chevron_down;
    const k = g.button(document.assembly.kindName(t.kind), ko);
    g.tooltip(k, "新关节的种类", .{});
    if (g.menu(k, .{})) |m| {
        defer m.end();
        for (std.enums.values(@TypeOf(t.kind))) |kind| {
            if (m.item(document.assembly.kindName(kind), .{})) t.kind = kind;
        }
    }
    _ = g.text(if (t.first == null) "点第一个零件" else "点第二个零件（Esc 重选）", .{ .size = .sm, .tone = .muted });
}

/// 特征树的一个节点
const Node = struct {
    key: []const u8,
    label: []const u8,
    icon: ?*const ui.Vector = null,
    children: ?[]const Node = null,
    select: Selection = .none,

    pub const Acc = struct {
        pub fn key(n: *const Node) []const u8 {
            return n.key;
        }
        pub fn label(n: *const Node) []const u8 {
            return n.label;
        }
        pub fn children(n: *const Node) ?[]const Node {
            return n.children;
        }
        pub fn icon(n: *const Node, _: bool) ?*const ui.Vector {
            return n.icon;
        }
    };
};

fn keyOf(g: *kit.Gui, s: Selection) []const u8 {
    return switch (s) {
        .none => "",
        .parameters => "params",
        .sketch => |i| g.fmt("s{d}", .{i}),
        .body => |i| g.fmt("b{d}", .{i}),
        .assembly => |item| switch (item) {
            .part => |i| g.fmt("ap{d}", .{i}),
            .joint => |i| g.fmt("aj{d}", .{i}),
            .driver => |i| g.fmt("ad{d}", .{i}),
            .actuator => |i| g.fmt("aa{d}", .{i}),
            .study => "as",
            .bom => "ab",
        },
    };
}

/// 装配一组的节点：零件、关节、驱动、作用器各一组，再加运动算例
fn assemblyNodes(g: *kit.Gui, d: document.assembly.Assembly) ?[]const Node {
    const a = g.core.arena();
    const parts = a.alloc(Node, d.parts.len) catch return null;
    for (d.parts, parts, 0..) |x, *n, i| n.* = .{ .key = keyOf(g, .{ .assembly = .{ .part = i } }), .label = g.fmt("{s}{s}", .{ x.name, if (x.grounded) "（固定）" else "" }), .icon = &kit.lucide.box, .select = .{ .assembly = .{ .part = i } } };
    const joints = a.alloc(Node, d.joints.len) catch return null;
    for (d.joints, joints, 0..) |x, *n, i| n.* = .{ .key = keyOf(g, .{ .assembly = .{ .joint = i } }), .label = g.fmt("{s} · {s}", .{ if (x.name.len > 0) x.name else "关节", document.assembly.kindName(x.kind) }), .icon = &kit.lucide.rotate_cw, .select = .{ .assembly = .{ .joint = i } } };
    const drivers = a.alloc(Node, d.drivers.len) catch return null;
    for (d.drivers, drivers, 0..) |x, *n, i| n.* = .{ .key = keyOf(g, .{ .assembly = .{ .driver = i } }), .label = g.fmt("驱动 {s}", .{x.joint}), .icon = &kit.lucide.play, .select = .{ .assembly = .{ .driver = i } } };
    const acts = a.alloc(Node, d.actuators.len) catch return null;
    for (d.actuators, acts, 0..) |x, *n, i| n.* = .{ .key = keyOf(g, .{ .assembly = .{ .actuator = i } }), .label = g.fmt("作用器 {s}", .{x.joint}), .icon = &kit.lucide.refresh_cw, .select = .{ .assembly = .{ .actuator = i } } };
    return a.dupe(Node, &.{
        .{ .key = "a-parts", .label = g.fmt("零件（{d}）", .{parts.len}), .icon = &kit.lucide.shapes, .children = parts },
        .{ .key = "a-joints", .label = g.fmt("关节（{d}）", .{joints.len}), .icon = &kit.lucide.layers, .children = joints },
        .{ .key = "a-drivers", .label = g.fmt("驱动（{d}）", .{drivers.len}), .icon = &kit.lucide.play, .children = drivers },
        .{ .key = "a-actuators", .label = g.fmt("作用器（{d}）", .{acts.len}), .icon = &kit.lucide.refresh_cw, .children = acts },
        .{ .key = keyOf(g, .{ .assembly = .study }), .label = "运动算例", .icon = &kit.lucide.play, .select = .{ .assembly = .study } },
        .{ .key = keyOf(g, .{ .assembly = .bom }), .label = "零件清单", .icon = &kit.lucide.list, .select = .{ .assembly = .bom } },
    }) catch null;
}

/// 特征树：草图一组、体一组（体下面列出它减去 / 并上的形状）；点一项选中
fn tree(g: *kit.Gui, p: *Panels, in: Input) void {
    const a = g.core.arena();
    const gpa = g.gpa();
    const sketches = a.alloc(Node, in.doc.sketches.len) catch return;
    for (in.doc.sketches, sketches, 0..) |s, *n, i| {
        const st = in.sketchStatus(s.name);
        const mark = if (st) |x| (if (x.conflicts > 0) "（矛盾）" else if (x.dof > 0) "" else "（全约束）") else "";
        n.* = .{ .key = keyOf(g, .{ .sketch = i }), .label = g.fmt("{s}{s}", .{ s.name, mark }), .icon = &kit.lucide.pen_line, .select = .{ .sketch = i } };
    }
    const bodies = a.alloc(Node, in.doc.bodies.len) catch return;
    for (in.doc.bodies, bodies, 0..) |b, *n, i| {
        const tools = a.alloc(Node, b.subtract.len + b.unite.len) catch return;
        for (b.subtract, tools[0..b.subtract.len], 0..) |s, *t, j| t.* = .{ .key = g.fmt("b{d}-s{d}", .{ i, j }), .label = g.fmt("减去 {s}", .{s.kindName()}), .icon = &kit.lucide.minus, .select = .{ .body = i } };
        for (b.unite, tools[b.subtract.len..], 0..) |s, *t, j| t.* = .{ .key = g.fmt("b{d}-u{d}", .{ i, j }), .label = g.fmt("并上 {s}", .{s.kindName()}), .icon = &kit.lucide.plus, .select = .{ .body = i } };
        const name = if (b.name.len > 0) b.name else g.fmt("体 {d}", .{i + 1});
        n.* = .{ .key = keyOf(g, .{ .body = i }), .label = g.fmt("{s} · {s}", .{ name, b.shape.kindName() }), .icon = &kit.lucide.box, .children = if (tools.len > 0) tools else null, .select = .{ .body = i } };
    }
    const asm_nodes: ?[]const Node = if (in.doc.assembly) |d| assemblyNodes(g, d) else null;
    const all_groups = [_]Node{
        .{ .key = keyOf(g, .parameters), .label = g.fmt("参数（{d}）", .{in.doc.parameters.len}), .icon = &kit.lucide.variable, .select = .parameters },
        .{ .key = "sketches", .label = g.fmt("草图（{d}）", .{sketches.len}), .icon = &kit.lucide.layers, .children = sketches },
        .{ .key = "bodies", .label = g.fmt("体（{d}）", .{bodies.len}), .icon = &kit.lucide.shapes, .children = bodies },
        .{ .key = "assembly", .label = "装配", .icon = &kit.lucide.move_3d, .children = asm_nodes },
    };
    const groups = if (asm_nodes != null) all_groups[0..] else all_groups[0..3];
    if (!p.tree_ready) {
        p.tree_ready = true;
        for ([_][]const u8{ "sketches", "bodies", "assembly", "a-parts", "a-joints", "a-drivers", "a-actuators" }) |k| p.tree.expanded.put(gpa, k);
    }
    // 选中的以 Panels.selection 为准（视图里点选面也会改它）
    p.tree.selected.clear(gpa);
    if (p.selection != .none) p.tree.selected.put(gpa, keyOf(g, p.selection));
    var t = g.tree(Node, Node.Acc, "特征", groups, &p.tree, .{ .selection = .single, .guides = true });
    t.end();
    // 分组节点（select 是 none）只展开收起，不改选中
    if (t.picked) |n| if (n.select != .none) {
        p.selection = n.select;
    };
}

/// 左栏：特征树
pub fn left(g: *kit.Gui, p: *Panels, in: Input) void {
    _ = g.heading(6, "特征", .{});
    tree(g, p, in);
    if (in.doc.sketches.len == 0 and in.doc.bodies.len == 0)
        _ = g.text("还是空的：用上面的「草图」新建一个草图再拉伸，或者点长方体、圆柱加一个基本体。", .{ .size = .sm, .tone = .muted });
}

/// 右栏：选中的草图或体的属性
pub fn right(g: *kit.Gui, p: *Panels, in: Input) ?edit.Op {
    return switch (p.selection) {
        .none => {
            _ = g.heading(6, "属性", .{});
            _ = g.text("在左边的特征树或视图里选一个草图、体。", .{ .size = .sm, .tone = .muted });
            return null;
        },
        .parameters => paramProps(g, in),
        .sketch => |i| sketchProps(g, p, in, i),
        .body => |i| bodyProps(g, in, i),
        .assembly => |item| if (in.doc.assembly) |d| ap.props(g, d, item, in.study) else null,
    };
}

fn planeName(pl: anytype) []const u8 {
    const n = pl.normal;
    if (@abs(n[2]) > 0.999) return "XY 平面";
    if (@abs(n[1]) > 0.999) return "XZ 平面";
    if (@abs(n[0]) > 0.999) return "YZ 平面";
    return "斜平面";
}

fn sketchProps(g: *kit.Gui, p: *Panels, in: Input, i: usize) ?edit.Op {
    var op: ?edit.Op = null;
    const s = in.doc.sketches[i];
    _ = g.heading(6, s.name, .{});
    _ = g.text(g.fmt("{s} · {d} 个点、{d} 条线、{d} 个圆、{d} 段圆弧、{d} 个约束", .{ planeName(s.plane), s.points.len, s.lines.len, s.circles.len, s.arcs.len, s.constraints.len }), .{ .size = .sm, .tone = .muted });
    if (in.sketchStatus(s.name)) |st| {
        const msg = if (st.conflicts > 0) g.fmt("{d} 个矛盾的约束（红色）", .{st.conflicts}) else if (st.dof > 0) g.fmt("还有 {d} 个自由度（蓝色的没定住）", .{st.dof}) else "全约束";
        _ = g.text(msg, .{ .size = .sm, .tone = if (st.conflicts > 0) .danger else if (st.dof > 0) .muted else .success });
    }
    {
        const r = g.button("编辑草图", .{ .size = .sm, .variant = .solid, .tone = .accent, .icon = &kit.lucide.pen_line });
        g.tooltip(r, "进草图模式：正视于草图平面，在视口里画线、矩形、圆，拖点，加约束", .{});
        if (r.clicked) p.edit_sketch = i;
    }
    {
        const row = g.flex(.{ .layout = .{ .direction = .row, .gap = .sm, .align_items = .center } });
        defer row.end();
        _ = g.text("拉伸距离", .{ .size = .sm });
        _ = g.numberField("拉伸距离", &p.distance, .{ .step = 1, .unit = " mm" });
    }
    {
        const row = g.flex(.{ .layout = .{ .direction = .row, .gap = .xs, .wrap = .on } });
        defer row.end();
        if (g.button("拉伸", .{ .size = .sm, .icon = &kit.lucide.box }).clicked) op = .{ .extrude = .{ .sketch = s.name, .distance = p.distance } };
        if (g.button("旋转", .{ .size = .sm, .icon = &kit.lucide.rotate_3d }).clicked) op = .{ .revolve = .{ .sketch = s.name } };
    }
    g.separator(.{});
    if (g.button("删除草图", .{ .size = .sm, .variant = .ghost, .tone = .danger, .icon = &kit.lucide.trash }).clicked) op = .{ .delete_sketch = i };
    return op;
}

/// 参数表：每行名字、值的原文（数，或 "=表达式"，只能引用前面的参数）都能就地改，右边灰的是算好的数；可加可删。
/// 算不了的不写回、在那一行下面提示（参数的状态放在界面的按 id 状态里）
fn paramProps(g: *kit.Gui, in: Input) ?edit.Op {
    const a = g.core.arena();
    _ = g.heading(6, "参数", .{});
    _ = g.text("文档里的数字写成 \"=名字\" 或 \"=表达式\"（如 \"=w / 2 + 5\"）就跟着这里的值变。值可以写数，也可以写 \"=表达式\" 引用前面的参数。", .{ .size = .sm, .tone = .muted });
    const src = in.param_sources;
    const Bad = struct { row: ?usize = null };
    const bad = g.state(Bad, 0x7061_7261_6D73, .{});
    var op: ?edit.Op = null;
    for (src, 0..) |p, i| {
        const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } });
        defer row.end();
        var name: std.ArrayList(u8) = .empty;
        name.appendSlice(a, p.name) catch {};
        var value: std.ArrayList(u8) = .empty;
        value.appendSlice(a, p.text) catch {};
        const rn = g.inlineEdit(g.fmt("参数 {d} 的名字", .{i + 1}), &name, .{ .deferred = true, .raw = .{ .width_px = 120 } });
        _ = g.text("=", .{ .size = .sm, .tone = .muted });
        const rv = g.inlineEdit(g.fmt("参数 {d} 的值", .{i + 1}), &value, .{ .deferred = true, .err = if (bad.row == i) "算不了（写数，或 =表达式，只能引用前面的参数）" else null, .layout = .{ .grow = .on, .min_width = .none } });
        if (i < in.doc.parameters.len and p.text.len > 0 and p.text[0] == '=') _ = g.text(g.fmt("{d}", .{@round(in.doc.parameters[i].value * 1e4) / 1e4}), .{ .size = .sm, .tone = .muted });
        if (g.iconButton(g.fmt("删除参数 {s}", .{p.name}), &kit.lucide.trash, .{ .variant = .ghost, .size = .sm, .tone = .danger }).clicked) {
            const out = a.alloc(document.ParamSource, src.len - 1) catch return null;
            @memcpy(out[0..i], src[0..i]);
            @memcpy(out[i..], src[i + 1 ..]);
            op = .{ .set_parameters = out };
        }
        const new_name = rn.submit;
        const new_value = rv.submit;
        if (new_name != null or new_value != null) {
            const out = a.dupe(document.ParamSource, src) catch return null;
            if (new_name) |n| out[i].name = a.dupe(u8, std.mem.trim(u8, n, " ")) catch return null;
            if (new_value) |v| out[i].text = a.dupe(u8, std.mem.trim(u8, v, " ")) catch return null;
            var which: usize = 0;
            if ((document.evalParameters(a, out, &which) catch null) == null) {
                bad.row = which;
            } else {
                bad.row = null;
                op = .{ .set_parameters = out };
            }
        }
    }
    if (g.button("添加参数", .{ .size = .sm, .variant = .outline, .icon = &kit.lucide.plus }).clicked) {
        const out = a.alloc(document.ParamSource, src.len + 1) catch return null;
        @memcpy(out[0..src.len], src);
        out[src.len] = .{ .name = g.fmt("p{d}", .{src.len + 1}), .text = "0" };
        op = .{ .set_parameters = out };
    }
    return op;
}

/// 一个形状的参数（属性面板，按种类的字段生成）；改了返回 true
fn shapeGrid(g: *kit.Gui, label: []const u8, s: *Shape) bool {
    return switch (s.*) {
        inline else => |*v| g.propertyGridOf(label, v, .{ .decimals = 4 }),
    };
}

/// 减去 / 并上时新加的形状：放在体的包围盒中间，大小按包围盒（还没建好时按原点 40 mm）
fn toolShape(kind: enum { box, cylinder, sphere }, bounds: ?[2][3]f64) Shape {
    const b: [2][3]f64 = bounds orelse .{ .{ 0, 0, 0 }, .{ 40, 40, 40 } };
    const c: [3]f64 = .{ (b[0][0] + b[1][0]) / 2, (b[0][1] + b[1][1]) / 2, (b[0][2] + b[1][2]) / 2 };
    const d: [3]f64 = .{ b[1][0] - b[0][0], b[1][1] - b[0][1], b[1][2] - b[0][2] };
    const small = @max(@min(d[0], d[1]), 1e-3);
    return switch (kind) {
        // 穿透的孔（上下各多 1）
        .cylinder => .{ .cylinder = .{ .center = .{ c[0], c[1], b[0][2] - 1 }, .radius = small / 5, .height = d[2] + 2 } },
        // 从顶面往下一半的槽
        .box => .{ .box = .{ .min = .{ c[0] - d[0] / 4, c[1] - d[1] / 4, c[2] }, .max = .{ c[0] + d[0] / 4, c[1] + d[1] / 4, b[1][2] + 1 } } },
        .sphere => .{ .sphere = .{ .center = .{ c[0], c[1], b[1][2] }, .radius = small / 4 } },
    };
}

fn bodyProps(g: *kit.Gui, in: Input, i: usize) ?edit.Op {
    const a = g.core.arena();
    var body = in.doc.bodies[i];
    var changed = false;
    var removed: ?struct { which: enum { subtract, unite }, j: usize } = null;
    _ = g.heading(6, if (body.name.len > 0) body.name else g.fmt("体 {d}", .{i + 1}), .{});
    changed = shapeGrid(g, g.fmt("形状 · {s}", .{body.shape.kindName()}), &body.shape) or changed;
    // 抽壳（长方体、圆柱、球、拉伸）：开关和壁厚、开口
    switch (body.shape) {
        .box, .cylinder, .sphere, .extrude => {
            g.separator(.{});
            var on = body.shell != null;
            if (g.switch_("抽壳", &on, .{}).changed) {
                body.shell = if (on) .{ .open = if (body.shape == .sphere) .none else .top } else null;
                changed = true;
            }
            if (body.shell) |*sh| changed = g.propertyGridOf("抽壳参数", sh, .{ .decimals = 3 }) or changed;
        },
        else => {},
    }
    // 减去 / 并上的形状：各自一块（种类、删除按钮、参数）
    const sub = a.dupe(Shape, body.subtract) catch return null;
    const uni = a.dupe(Shape, body.unite) catch return null;
    inline for (.{ .{ "减去", sub, .subtract }, .{ "并上", uni, .unite } }) |sec| {
        for (sec[1], 0..) |*s, j| {
            const box = g.key(g.fmt("{s}{d}", .{ sec[0], j })).flex(.{ .layout = .{ .direction = .column, .gap = .xxs } });
            defer box.end();
            g.separator(.{});
            {
                const head = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } });
                defer head.end();
                {
                    const t = g.flex(.{ .layout = .{ .grow = .on, .min_width = .none } });
                    defer t.end();
                    _ = g.text(g.fmt("{s} {s}", .{ sec[0], s.kindName() }), .{ .weight = .medium });
                }
                const r = g.iconButton(g.fmt("删掉这个{s}的形状", .{sec[0]}), &kit.lucide.trash, .{ .variant = .ghost, .size = .xs });
                if (r.clicked) removed = .{ .which = sec[2], .j = j };
            }
            changed = shapeGrid(g, g.fmt("{s} {s} 的参数", .{ sec[0], s.kindName() }), s) or changed;
        }
    }
    body.subtract = sub;
    body.unite = uni;
    // 倒圆角 / 倒角：一行一个（棱两侧面的名字、半径 / 距离、删除）；加是工具栏的「倒圆角」「倒角」在视口里点棱
    const fil = a.dupe(document.FilletDoc, body.fillets) catch return null;
    const cha = a.dupe(document.ChamferDoc, body.chamfers) catch return null;
    var cut: ?struct { chamfer: bool, j: usize } = null;
    inline for (.{ .{ "倒圆角", fil, "radius", "半径", false }, .{ "倒角", cha, "distance", "距离", true } }) |sec| {
        if (sec[1].len > 0) g.separator(.{});
        for (sec[1], 0..) |*x, j| {
            const row = g.key(g.fmt("{s}{d}", .{ sec[0], j })).flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } });
            defer row.end();
            {
                const t = g.flex(.{ .layout = .{ .grow = .on, .min_width = .none, .overflow = .clip } });
                defer t.end();
                const where = if (x.edge) |e| g.fmt("{s} / {s}", .{ e[0], e[1] }) else if (x.near) |p| g.fmt("靠近 ({d:.1}, {d:.1}, {d:.1})", .{ p[0], p[1], p[2] }) else "？";
                _ = g.text(g.fmt("{s} {d} · {s}", .{ sec[0], j, where }), .{ .size = .sm, .truncate = true });
            }
            if (g.numberField(g.fmt("{s} {d} 的{s}", .{ sec[0], j, sec[3] }), &@field(x, sec[2]), .{ .size = .sm, .step = 0.5, .min = 0.01, .unit = " mm", .raw = .{ .width_px = 110 } }).changed) changed = true;
            if (g.iconButton(g.fmt("删掉{s} {d}", .{ sec[0], j }), &kit.lucide.trash, .{ .variant = .ghost, .size = .xs }).clicked) cut = .{ .chamfer = sec[4], .j = j };
        }
    }
    body.fillets = fil;
    body.chamfers = cha;
    // 掏空（任意形状，最后做）：开关、壁厚、开口面（工具栏「开口」在视口里点面加减）
    {
        g.separator(.{});
        var on = body.hollow != null;
        if (g.switch_("掏空", &on, .{}).changed) {
            body.hollow = if (on) .{} else null;
            changed = true;
        }
        if (body.hollow) |*h| {
            if (g.numberField("掏空的壁厚", &h.thickness, .{ .size = .sm, .step = 0.5, .min = 0.01, .unit = " mm" }).changed) changed = true;
            var gone: ?usize = null;
            for (h.open, 0..) |name, j| {
                const row = g.key(g.fmt("开口{d}", .{j})).flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } });
                defer row.end();
                {
                    const t = g.flex(.{ .layout = .{ .grow = .on, .min_width = .none, .overflow = .clip } });
                    defer t.end();
                    _ = g.text(g.fmt("开口 · {s}", .{name}), .{ .size = .sm, .truncate = true });
                }
                if (g.iconButton(g.fmt("封上 {s}", .{name}), &kit.lucide.trash, .{ .variant = .ghost, .size = .xs }).clicked) gone = j;
            }
            if (h.open.len == 0) _ = g.text("封闭的空心；工具栏「开口」在视口里点面开口", .{ .size = .sm, .tone = .muted });
            if (gone) |j| {
                h.open = std.mem.concat(a, []const u8, &.{ h.open[0..j], h.open[j + 1 ..] }) catch return null;
                changed = true;
            }
        }
    }
    if (cut) |c| {
        if (c.chamfer) body.chamfers = std.mem.concat(a, document.ChamferDoc, &.{ cha[0..c.j], cha[c.j + 1 ..] }) catch return null else body.fillets = std.mem.concat(a, document.FilletDoc, &.{ fil[0..c.j], fil[c.j + 1 ..] }) catch return null;
        changed = true;
    }
    // 加减去 / 并上的形状
    g.separator(.{});
    var added: ?struct { which: enum { subtract, unite }, shape: Shape } = null;
    {
        const row = g.flex(.{ .layout = .{ .direction = .row, .gap = .xs, .wrap = .on } });
        defer row.end();
        inline for (.{ .{ "减去", .subtract, &kit.lucide.minus }, .{ "并上", .unite, &kit.lucide.plus } }) |x| {
            const r = g.button(x[0], .{ .size = .sm, .variant = .outline, .icon = x[2], .icon_end = &kit.lucide.chevron_down });
            if (g.menu(r, .{})) |m| {
                defer m.end();
                const bounds = in.bodyBounds(i);
                if (m.item("圆柱（孔）", .{})) added = .{ .which = x[1], .shape = toolShape(.cylinder, bounds) };
                if (m.item("长方体（槽）", .{})) added = .{ .which = x[1], .shape = toolShape(.box, bounds) };
                if (m.item("球", .{})) added = .{ .which = x[1], .shape = toolShape(.sphere, bounds) };
            }
        }
    }
    if (removed) |r| {
        const list = if (r.which == .subtract) &body.subtract else &body.unite;
        const out = a.alloc(Shape, list.len - 1) catch return null;
        @memcpy(out[0..r.j], list.*[0..r.j]);
        @memcpy(out[r.j..], list.*[r.j + 1 ..]);
        list.* = out;
        changed = true;
    }
    if (added) |x| {
        const list = if (x.which == .subtract) &body.subtract else &body.unite;
        const out = a.alloc(Shape, list.len + 1) catch return null;
        @memcpy(out[0..list.len], list.*);
        out[list.len] = x.shape;
        list.* = out;
        changed = true;
    }
    g.separator(.{});
    if (g.button("删除体", .{ .size = .sm, .variant = .ghost, .tone = .danger, .icon = &kit.lucide.trash }).clicked) return .{ .delete_body = i };
    return if (changed) .{ .set_body = .{ .index = i, .body = body } } else null;
}

const testing = std.testing;

test "面板从零建模：加长方体 → 减去圆柱 → 新建草图 → 树里选草图 → 拉伸；每步写回的文本都能解析" {
    const core = @import("core");
    const Demo = struct {
        text: []u8,
        /// 做完操作的新文本：下一帧开头再换（同 root.zig：这一帧的界面文字还引用着旧文本）
        pending: ?[]u8 = null,
        p: Panels = .{},
        arena: std.heap.ArenaAllocator,

        fn build(g: *kit.Gui, d: *@This()) void {
            d.swap();
            _ = d.arena.reset(.retain_capacity);
            var diag: core.jsonc.Diagnostic = .{};
            const doc = document.parse(d.arena.allocator(), d.text, &diag) catch unreachable;
            d.p.validate(&doc);
            const in: Input = .{ .doc = &doc, .built = null };
            var op = toolbar(g, &d.p, in);
            left(g, &d.p, in);
            if (right(g, &d.p, in)) |x| op = x;
            if (op) |x| {
                d.pending = edit.apply(testing.allocator, d.text, x) catch unreachable;
                d.p.applied(&doc, x);
            }
        }

        fn swap(d: *@This()) void {
            const next = d.pending orelse return;
            testing.allocator.free(d.text);
            d.text = next;
            d.pending = null;
        }

        fn parsed(d: *@This()) !Document {
            d.swap();
            var diag: core.jsonc.Diagnostic = .{};
            return document.parse(d.arena.allocator(), d.text, &diag);
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{ .text = try testing.allocator.dupe(u8, edit.template), .arena = .init(testing.allocator) };
    defer {
        testing.allocator.free(d.text);
        d.p.deinit(testing.allocator);
        d.arena.deinit();
    }
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1400, .height = 1000 });
    try h.frame();
    try h.click(.{ .role = .button, .text = "长方体" });
    try h.frame();
    try testing.expectEqual(Selection{ .body = 0 }, d.p.selection);
    try testing.expect(h.find(.{ .role = .treeitem, .text = "体 1 · 长方体" }) != null);
    // 属性面板：减去 → 圆柱（孔）
    try h.click(.{ .role = .button, .text = "减去" });
    try h.frame();
    try h.click(.{ .role = .menuitem, .text = "圆柱（孔）" });
    try h.frame();
    var doc = try d.parsed();
    try testing.expectEqual(@as(usize, 1), doc.bodies[0].subtract.len);
    try testing.expect(doc.bodies[0].subtract[0] == .cylinder);
    // 新建草图（XZ）→ 选中它 → 拉伸
    try h.click(.{ .role = .button, .text = "草图" });
    try h.frame();
    try h.click(.{ .role = .menuitem, .text = "XZ 平面（前视）" });
    try h.frame();
    try testing.expectEqual(Selection{ .sketch = 0 }, d.p.selection);
    // 先选体、再在树里点回草图
    try h.click(.{ .role = .treeitem, .text = "体 1 · 长方体" });
    try h.frame();
    try testing.expectEqual(Selection{ .body = 0 }, d.p.selection);
    try h.click(.{ .role = .treeitem, .text = "草图 1" });
    try h.frame();
    try testing.expectEqual(Selection{ .sketch = 0 }, d.p.selection);
    try h.click(.{ .role = .button, .text = "拉伸" });
    try h.frame();
    doc = try d.parsed();
    try testing.expectEqual(@as(usize, 2), doc.bodies.len);
    try testing.expectEqualStrings("草图 1", doc.bodies[1].shape.extrude.sketch);
    try testing.expectEqual(Selection{ .body = 1 }, d.p.selection);
    // 改拉伸距离（属性面板的数字框）
    // 拉伸体的属性只有草图名（文字）和距离一个数
    try testing.expectEqual(@as(usize, 1), h.count(.{ .role = .spinbutton }));
    const field = try h.get(.{ .role = .spinbutton });
    try h.frameWith(.{ .range_assign = .{ .target = field.id(), .value = 25 } });
    try h.frame();
    doc = try d.parsed();
    try testing.expectEqual(@as(f64, 25), doc.bodies[1].shape.extrude.distance);
    // 删除体
    try h.click(.{ .role = .button, .text = "删除体" });
    try h.frame();
    doc = try d.parsed();
    try testing.expectEqual(@as(usize, 1), doc.bodies.len);
    try testing.expectEqual(Selection.none, d.p.selection);
}
