//! 机械文档（`.mech`，jsonc）：M0 的最小形状——几个零件（体），每个是一个基本体减去 / 加上别的基本体。
//! 特征树、草图、参数和装配在 M1～M4 接着加到这个格式里（同一份文档，agent 和人改的是同一份）。
//!
//!   {
//!     "units": "mm",
//!     "bodies": [
//!       { "name": "底座", "shape": { "box": { "min": [0, 0, 0], "max": [100, 60, 20] } },
//!         "subtract": [ { "cylinder": { "center": [50, 30, -1], "axis": [0, 0, 1], "radius": 10, "height": 22 } } ] }
//!     ]
//!   }
//!
//! `build` 在一个 cad.Model 里建出每个体的实体，网格化，交给视图（每个体一个网格，三角形的子编号是面的序号）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core");
const cad = @import("cad");
const Model = cad.model.Model;
const primitive = cad.model.primitive;
const Vec3 = @Vector(3, f64);

pub const Shape = union(enum) {
    box: struct { min: [3]f64, max: [3]f64 },
    cylinder: struct { center: [3]f64, axis: [3]f64 = .{ 0, 0, 1 }, radius: f64, height: f64 },
    sphere: struct { center: [3]f64 = .{ 0, 0, 0 }, radius: f64 },
    torus: struct { center: [3]f64 = .{ 0, 0, 0 }, large_radius: f64, small_radius: f64 },

    pub const docs = .{ .box = "长方体（两个对角点）", .cylinder = "圆柱（底面圆心、轴向、半径、高）", .sphere = "球", .torus = "环体（绕 z 轴）" };

    fn make(s: Shape, m: *Model) !topo.Solid {
        return switch (s) {
            .box => |b| primitive.cuboid(m, b.min, b.max),
            .cylinder => |c| primitive.cylinder(m, c.center, normalized(c.axis), c.radius, c.height),
            .sphere => |p| primitive.sphere(m, p.center, p.radius),
            .torus => |t| primitive.torus(m, t.center, t.large_radius, t.small_radius),
        };
    }
};

const topo = cad.topo;

fn normalized(v: [3]f64) Vec3 {
    const x: Vec3 = v;
    return x / @as(Vec3, @splat(@sqrt(@reduce(.Add, x * x))));
}

pub const Body = struct {
    name: []const u8 = "",
    shape: Shape,
    /// 依次减去的形状
    subtract: []const Shape = &.{},
    /// 依次并上的形状
    unite: []const Shape = &.{},
    /// 显示颜色（sRGB 0～1），不写用默认的钢灰
    color: ?[3]f32 = null,

    pub const docs = .{ .name = "名字", .shape = "基本形状", .subtract = "依次减去的形状", .unite = "依次并上的形状", .color = "显示颜色（sRGB 0～1）" };
};

pub const Document = struct {
    units: enum { mm, m } = .mm,
    bodies: []const Body = &.{},
    /// 网格化的弦高（文档单位）
    tessellation: f64 = 0.05,

    pub const description = "机械文档";
    pub const docs = .{ .units = "长度单位", .bodies = "零件（体）", .tessellation = "网格化的弦高（文档单位）" };
};

/// 解析文档（结果引用 arena 和 text）；出错时 diag 里有行列号和说明
pub fn parse(arena: Allocator, text: []const u8, diag: *core.jsonc.Diagnostic) !Document {
    return core.typed.parseAs(Document, arena, text, diag);
}

/// 一个体建好、网格化之后的样子
pub const BuiltBody = struct {
    name: []const u8,
    color: [3]f32,
    solid: topo.Solid,
    /// 实体的面（按壳的顺序，三角形的子编号就是这里的下标）
    faces: topo.Shell = .empty,
    positions: std.ArrayList([3]f32) = .empty,
    normals: std.ArrayList([3]f32) = .empty,
    triangles: std.ArrayList([3]u32) = .empty,
    tags: std.ArrayList(u32) = .empty,
    /// 边线（两两一段）
    edges: std.ArrayList([3]f32) = .empty,
    bounds: [2][3]f64 = .{ @splat(std.math.inf(f64)), @splat(-std.math.inf(f64)) },

    fn deinit(b: *BuiltBody, gpa: Allocator) void {
        b.solid.deinit(gpa);
        b.faces.deinit(gpa);
        b.positions.deinit(gpa);
        b.normals.deinit(gpa);
        b.triangles.deinit(gpa);
        b.tags.deinit(gpa);
        b.edges.deinit(gpa);
    }
};

/// 建好的整个文档：一个 cad.Model 和每个体
pub const Built = struct {
    model: Model,
    bodies: std.ArrayList(BuiltBody) = .empty,

    pub fn deinit(b: *Built) void {
        const gpa = b.model.gpa;
        for (b.bodies.items) |*x| x.deinit(gpa);
        b.bodies.deinit(gpa);
        b.model.deinit();
    }

    /// 所有体的包围盒
    pub fn bounds(b: *const Built) [2][3]f64 {
        var r: [2][3]f64 = .{ @splat(std.math.inf(f64)), @splat(-std.math.inf(f64)) };
        for (b.bodies.items) |x| for (0..3) |k| {
            r[0][k] = @min(r[0][k], x.bounds[0][k]);
            r[1][k] = @max(r[1][k], x.bounds[1][k]);
        };
        return r;
    }
};

/// 默认的钢灰（sRGB）
const default_color: [3]f32 = .{ 0.62, 0.66, 0.72 };

/// 建模、布尔、网格化
pub fn build(gpa: Allocator, doc: *const Document) !Built {
    var out: Built = .{ .model = Model.init(gpa) };
    errdefer out.deinit();
    const m = &out.model;
    for (doc.bodies) |body| {
        var solid = try body.shape.make(m);
        errdefer solid.deinit(gpa);
        for (body.subtract) |tool_shape| {
            var tool = try tool_shape.make(m);
            defer tool.deinit(gpa);
            const next = try cad.ops.subtract(m, &solid, &tool, doc.tessellation);
            solid.deinit(gpa);
            solid = next;
        }
        for (body.unite) |tool_shape| {
            var tool = try tool_shape.make(m);
            defer tool.deinit(gpa);
            const next = try cad.ops.unite(m, &solid, &tool, doc.tessellation);
            solid.deinit(gpa);
            solid = next;
        }
        try out.bodies.append(gpa, .{ .name = body.name, .color = body.color orelse default_color, .solid = solid });
        try tessellate(m, &out.bodies.items[out.bodies.items.len - 1], doc.tessellation);
    }
    return out;
}

fn tessellate(m: *Model, b: *BuiltBody, tol: f64) !void {
    const gpa = m.gpa;
    for (b.solid.shells.items) |sh| try b.faces.appendSlice(gpa, sh.items);
    var cache: cad.mesh.tessellate.EdgeCache = .{ .m = m, .tol = tol };
    defer cache.deinit();
    var sm = try cad.mesh.tessellate.tessellateShellWith(m, b.faces.items, .exact, &cache);
    defer sm.deinit(gpa);
    for (sm.faces.items, 0..) |fm_opt, fi| {
        const fm = fm_opt orelse continue;
        const base: u32 = @intCast(b.positions.items.len);
        for (fm.positions.items, fm.normals.items) |p, n| {
            try b.positions.append(gpa, .{ @floatCast(p[0]), @floatCast(p[1]), @floatCast(p[2]) });
            try b.normals.append(gpa, .{ @floatCast(n[0]), @floatCast(n[1]), @floatCast(n[2]) });
            for (0..3) |k| {
                b.bounds[0][k] = @min(b.bounds[0][k], p[k]);
                b.bounds[1][k] = @max(b.bounds[1][k], p[k]);
            }
        }
        for (fm.triangles.items) |t| {
            try b.triangles.append(gpa, .{ t[0] + base, t[1] + base, t[2] + base });
            try b.tags.append(gpa, @intCast(fi));
        }
    }
    // 边线：只画棱（两侧面不光滑相接的边，圆柱接缝这类不画），用网格化时的折线（和三角形严丝合缝）
    var sharp = try cad.mesh.tessellate.featureEdges(m, b.faces.items, std.math.degreesToRadians(1.0));
    defer sharp.deinit(gpa);
    for (sharp.items) |e| {
        const poly = try cache.polyline(e);
        for (0..poly.len -| 1) |k| {
            const a = poly[k];
            const c = poly[k + 1];
            try b.edges.append(gpa, .{ @floatCast(a[0]), @floatCast(a[1]), @floatCast(a[2]) });
            try b.edges.append(gpa, .{ @floatCast(c[0]), @floatCast(c[1]), @floatCast(c[2]) });
        }
    }
}

/// 面的曲面种类（状态栏、agent 看选中了什么）
pub fn surfaceKind(built: *const Built, body: usize, face: usize) []const u8 {
    const f = built.bodies.items[body].faces.items[face];
    return switch (built.model.surface(f).*) {
        .plane => "平面",
        .bspline => "B 样条曲面",
        .nurbs => "NURBS 曲面",
        .revolved => "旋转面",
    };
}

const testing = std.testing;

test "机械文档：示例 base_plate（底座五个孔 + 轴承座）建得出来，拓扑和网格封闭、体积对" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/base_plate.mech", arena.allocator(), .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    const t0 = std.Io.Clock.awake.now(testing.io);
    var built = try build(gpa, &doc);
    defer built.deinit();
    std.log.info("base_plate built in {d} ms", .{@divTrunc(t0.untilNow(testing.io, .awake).nanoseconds, 1_000_000)});
    try testing.expectEqual(@as(usize, 2), built.bodies.items.len);
    // 轴承座的棱：上下各两个圆（内外）；圆柱的接缝不算，所以所有边线点的 z 只有 15 和 45
    for (built.bodies.items[1].edges.items) |p| try testing.expect(@abs(p[2] - 15) < 1e-6 or @abs(p[2] - 45) < 1e-6);
    const pi = std.math.pi;
    const plate = 120.0 * 80 * 15 - pi * (4 * 25 + 144) * 15;
    for (built.bodies.items) |b| try cad.topo.shell.checkSolid(&built.model, &.{b.solid.shells.items[0].items});
    const v = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, doc.tessellation)) orelse return error.PlateMeshNotClosed;
    try testing.expectApproxEqRel(plate, v, 2e-3);
    // 轴承座：外径 25、内径 16、高 30 的管（网格的多边形比圆小：弦高 0.2 时外圆少的比内孔多，约 0.6%）
    const seat = pi * (25 * 25 - 16 * 16) * 30;
    const v2 = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[1].solid, doc.tessellation)) orelse return error.SeatMeshNotClosed;
    try testing.expectApproxEqRel(seat, v2, 1e-2);
}

test "机械文档：解析、建模（长方体打孔）、网格化，面的子编号和面数对得上" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{
        \\  // 底座打一个通孔
        \\  "bodies": [
        \\    { "name": "底座", "shape": { "box": { "min": [0, 0, 0], "max": [100, 60, 20] } },
        \\      "subtract": [ { "cylinder": { "center": [50, 30, -1], "radius": 10, "height": 22 } } ] }
        \\  ],
        \\  "tessellation": 0.2
        \\}
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var built = try build(gpa, &doc);
    defer built.deinit();
    try testing.expectEqual(@as(usize, 1), built.bodies.items.len);
    const b = built.bodies.items[0];
    try testing.expectEqual(@as(usize, 8), b.faces.items.len);
    try testing.expect(b.triangles.items.len > 0 and b.edges.items.len > 0);
    for (b.tags.items) |t| try testing.expect(t < b.faces.items.len);
    try testing.expectApproxEqAbs(@as(f64, 100), b.bounds[1][0], 1e-9);
    // 坏文档：报行列号
    try testing.expectError(error.InvalidValue, parse(arena.allocator(), "{ \"bodies\": [ { \"shape\": { \"cone\": {} } } ] }", &diag));
}
