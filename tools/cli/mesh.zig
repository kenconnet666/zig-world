//! zw mesh：网格（Manifold）：检查是不是流形、体积面积亏格，布尔运算
const std = @import("std");
const manifold = @import("manifold");
const Ctx = @import("main.zig").Ctx;

pub const name = "mesh";
pub const summary = "网格（Manifold）：读 OBJ 检查流形、体积、面积、亏格；两个网格做布尔并写出 OBJ";
pub const commands = .{ Info, Bool };

const Manifold = manifold.Manifold;
const MeshGL = manifold.MeshGLP(f64);

/// 读 OBJ（v 和 f；多边形按扇形切三角形）成 Manifold
fn load(c: *Ctx, path: []const u8) !Manifold {
    const t = try std.Io.Dir.cwd().readFileAlloc(c.io, path, c.arena, .limited(512 << 20));
    var verts: std.ArrayList(f64) = .empty;
    var tris: std.ArrayList(u32) = .empty;
    var lines = std.mem.tokenizeAny(u8, t, "\r\n");
    while (lines.next()) |line| {
        var it = std.mem.tokenizeAny(u8, line, " \t");
        const head = it.next() orelse continue;
        if (std.mem.eql(u8, head, "v")) {
            for (0..3) |_| try verts.append(c.arena, try std.fmt.parseFloat(f64, it.next() orelse return error.BadObj));
        } else if (std.mem.eql(u8, head, "f")) {
            var face: [64]u32 = undefined;
            var n: usize = 0;
            while (it.next()) |tok| : (n += 1) {
                if (n == face.len) return error.BadObj;
                const end = std.mem.indexOfScalar(u8, tok, '/') orelse tok.len;
                const vi = try std.fmt.parseInt(i64, tok[0..end], 10);
                const nv: i64 = @intCast(verts.items.len / 3);
                face[n] = @intCast(if (vi < 0) vi + nv else vi - 1);
            }
            if (n >= 3) for (2..n) |i| try tris.appendSlice(c.arena, &.{ face[0], face[i - 1], face[i] });
        }
    }
    return Manifold.fromMeshGL(c.gpa, f64, .{ .vert_properties = verts.items, .tri_verts = tris.items });
}

fn report(c: *Ctx, m: *const Manifold) !void {
    try c.out.print("状态 {t}，{d} 个顶点、{d} 个三角形，亏格 {d}\n", .{ m.status(), m.numVert(), m.numTri(), m.genus() });
    if (m.status() != .no_error) return;
    const box = m.boundingBox();
    try c.out.print("体积 {d:.6}，面积 {d:.6}\n包围盒 ({d:.4}, {d:.4}, {d:.4}) ~ ({d:.4}, {d:.4}, {d:.4})，误差 {e:.2}\n", .{ m.volume(), m.surfaceArea(), box.min[0], box.min[1], box.min[2], box.max[0], box.max[1], box.max[2], m.epsilon() });
}

const Info = struct {
    pub const name = "info";
    pub const summary = "读 OBJ，报是不是合格的流形（不是时说原因）、顶点 / 三角形数、亏格、体积、面积、包围盒";
    pub const Args = struct { file: []const u8 = "" };
    pub const positional = .{"file"};
    pub const required = .{"file"};
    pub const docs = .{ .file = "OBJ 文件" };
    pub fn run(c: *Ctx, a: Args) !void {
        var m = try load(c, a.file);
        defer m.deinit();
        try report(c, &m);
    }
};

const Bool = struct {
    pub const name = "bool";
    pub const summary = "两个 OBJ 做布尔（并 / 差 / 交），报结果并写出 OBJ";
    pub const Args = struct { a: []const u8 = "", b: []const u8 = "", op: manifold.OpType = .add, out: ?[]const u8 = null };
    pub const positional = .{ "a", "b" };
    pub const required = .{ "a", "b" };
    pub const docs = .{ .a = "第一个 OBJ", .b = "第二个 OBJ", .op = "add 并、subtract 差（a 减 b）、intersect 交", .out = "结果写到这个 OBJ（不给不写）" };
    pub fn run(c: *Ctx, a: Args) !void {
        var x = try load(c, a.a);
        defer x.deinit();
        var y = try load(c, a.b);
        defer y.deinit();
        const t0 = std.Io.Clock.awake.now(c.io);
        var r = try x.boolean(&y, a.op);
        defer r.deinit();
        try c.out.print("用时 {d:.2} ms（调试构建）\n", .{@as(f64, @floatFromInt(t0.untilNow(c.io, .awake).nanoseconds)) / 1e6});
        try report(c, &r);
        if (a.out) |path| {
            const g = try r.meshGL(f64, -1);
            defer g.deinit(c.gpa);
            var buf: std.Io.Writer.Allocating = .init(c.gpa);
            defer buf.deinit();
            for (0..g.numVert()) |v| {
                const p = g.position(v);
                try buf.writer.print("v {d} {d} {d}\n", .{ p[0], p[1], p[2] });
            }
            var i: usize = 0;
            while (i < g.tri_verts.len) : (i += 3) try buf.writer.print("f {d} {d} {d}\n", .{ g.tri_verts[i] + 1, g.tri_verts[i + 1] + 1, g.tri_verts[i + 2] + 1 });
            try std.Io.Dir.cwd().writeFile(c.io, .{ .sub_path = path, .data = buf.written() });
            try c.out.print("写出 {s}\n", .{path});
        }
    }
};
