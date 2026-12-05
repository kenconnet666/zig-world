//! zw nav：读网格建导航网格、看统计、找路
const std = @import("std");
const nav = @import("physics").navigation;
const Ctx = @import("main.zig").Ctx;

pub const name = "nav";
pub const summary = "导航：读 OBJ（或演示网格 dungeon / nav_test / undulating）建瓦片导航网格、统计、找路";
pub const commands = .{ Build, Path };

const dt = nav.detour;
const util = nav.testing;

const mesh_doc = "OBJ 文件，或演示网格的名字（dungeon / nav_test / undulating）";

fn loadMesh(c: *Ctx, src: []const u8) !@import("core").math.TriMesh.Builder {
    for (util.demo_meshes) |m| if (std.mem.eql(u8, m.name, src)) return util.loadObj(c.gpa, m.text);
    const t = try std.Io.Dir.cwd().readFileAlloc(c.io, src, c.arena, .limited(256 << 20));
    return util.loadObj(c.gpa, t);
}

/// 建好的导航网格（连同建它的流程，查询要用参数）
const Built = struct {
    mesh: @import("core").math.TriMesh.Builder,
    nav: dt.NavMesh,
    tiles: usize,
    ms: f64,

    fn init(c: *Ctx, src: []const u8) !Built {
        var mesh = try loadMesh(c, src);
        errdefer mesh.deinit(c.gpa);
        const t0 = std.Io.Clock.awake.now(c.io);
        var build = try nav.pipeline.TiledBuild.init(c.gpa, mesh.mesh(), .{});
        defer build.deinit();
        var navmesh = try dt.NavMesh.init(c.gpa, build.navMeshParams(1));
        errdefer navmesh.deinit();
        const tiles = try build.buildAll(c.gpa, null, &navmesh);
        const ms = @as(f64, @floatFromInt(t0.untilNow(c.io, .awake).nanoseconds)) / 1e6;
        return .{ .mesh = mesh, .nav = navmesh, .tiles = tiles, .ms = ms };
    }

    fn deinit(b: *Built, gpa: std.mem.Allocator) void {
        b.nav.deinit();
        b.mesh.deinit(gpa);
    }
};

const Build = struct {
    pub const name = "build";
    pub const summary = "建瓦片导航网格（默认参数，串行），打印用时、瓦片数、多边形数、顶点数、数据大小";
    pub const Args = struct { mesh: []const u8 = "nav_test" };
    pub const positional = .{"mesh"};
    pub const docs = .{ .mesh = mesh_doc };
    pub fn run(c: *Ctx, a: Args) !void {
        var b = try Built.init(c, a.mesh);
        defer b.deinit(c.gpa);
        var polys: usize = 0;
        var verts: usize = 0;
        var bytes: usize = 0;
        var used: usize = 0;
        for (b.nav.tiles) |*t| if (t.header != null) {
            used += 1;
            polys += t.polys.len;
            verts += t.verts.len / 3;
            bytes += t.data.len;
        };
        try c.out.print("输入：{d} 个顶点、{d} 个三角形\n", .{ b.mesh.vertices.items.len, b.mesh.triangles.items.len });
        try c.out.print("建了 {d} 个瓦片（有数据的 {d}），{d} 个多边形，{d} 个顶点，瓦片数据 {d} KB，用时 {d:.1} ms（调试构建；量性能用 bench-navigation）\n", .{ b.tiles, used, polys, verts, bytes / 1024, b.ms });
    }
};

const Path = struct {
    pub const name = "path";
    pub const summary = "两点之间找路：最近的多边形、多边形路径、拉直后的路点和总长";
    pub const Args = struct { mesh: []const u8 = "nav_test", from: [3]f64 = .{ 0, 0, 0 }, to: [3]f64 = .{ 0, 0, 0 }, extents: [3]f64 = .{ 2, 4, 2 } };
    pub const positional = .{"mesh"};
    pub const required = .{ "from", "to" };
    pub const docs = .{ .mesh = mesh_doc, .from = "起点 x,y,z", .to = "终点 x,y,z", .extents = "找最近多边形的查询框半边长 x,y,z" };
    pub fn run(c: *Ctx, a: Args) !void {
        var b = try Built.init(c, a.mesh);
        defer b.deinit(c.gpa);
        var q = try dt.Query.init(c.gpa, &b.nav, 2048);
        defer q.deinit();
        const filter: dt.QueryFilter = .{};
        const from: @import("core").math.Vec3d = a.from;
        const to: @import("core").math.Vec3d = a.to;
        const ext: @import("core").math.Vec3d = a.extents;
        const s = try q.findNearestPoly(from, ext, &filter);
        const e = try q.findNearestPoly(to, ext, &filter);
        if (s.ref == 0 or e.ref == 0) {
            try c.out.print("{s}附近没有可走的多边形（加大 --extents 试试）\n", .{if (s.ref == 0) "起点" else "终点"});
            return;
        }
        var path: [512]dt.PolyRef = undefined;
        const r = try q.findPath(s.ref, e.ref, s.pt, e.pt, &filter, &path);
        var pts: [512]@import("core").math.Vec3d = undefined;
        const sp = try q.findStraightPath(s.pt, e.pt, path[0..r.count], .{ .points = &pts }, 0);
        try c.out.print("多边形路径 {d} 个{s}；拉直后 {d} 个路点：\n", .{ r.count, if (r.detail.partial_result) "（走不到终点，到最近的地方为止）" else "", sp.count });
        var len: f64 = 0;
        for (pts[0..sp.count], 0..) |p, i| {
            if (i > 0) len += @import("core").math.distance(pts[i - 1], p);
            try c.out.print("  {d:.3}, {d:.3}, {d:.3}\n", .{ p[0], p[1], p[2] });
        }
        try c.out.print("总长 {d:.3}\n", .{len});
    }
};
