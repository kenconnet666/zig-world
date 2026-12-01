//! 导航测试共用的：RecastDemo 的三个演示网格（构建脚本以 `dungeon.obj` 这样的名字嵌进来）、读 OBJ、确定的随机数。
const std = @import("std");
const Real = @import("../real.zig").Real;
const dt = @import("../detour/root.zig");
const tc = @import("../tile_cache/root.zig");
const Allocator = std.mem.Allocator;

/// TileCache 建瓦片前按区域填标志：可走的是 1
pub const WalkFlags = struct {
    pub fn process(_: *WalkFlags, _: *dt.CreateParams, areas: []u8, flags: []u16) void {
        for (areas, flags) |a, *f| f.* = if (a == tc.walkable_area) 1 else 0;
    }
};

/// 测试用的随机数（LCG，和上游测试、对照层的 C++ 版同一个序列）
pub const Lcg = struct {
    state: u32 = 1,
    pub fn next(r: *Lcg) Real {
        r.state = r.state *% 1664525 +% 1013904223;
        return @as(Real, @floatFromInt(r.state >> 8)) / 16777216.0;
    }
};

pub const Mesh = struct {
    verts: std.ArrayList(Real) = .empty,
    tris: std.ArrayList(i32) = .empty,

    pub fn deinit(m: *Mesh, gpa: Allocator) void {
        m.verts.deinit(gpa);
        m.tris.deinit(gpa);
    }
};

/// 读 OBJ 的顶点和面（多边形按扇形切三角形，和上游 rcMeshLoaderObj 一样）
pub fn loadObj(gpa: Allocator, text: []const u8) !Mesh {
    var m: Mesh = .{};
    errdefer m.deinit(gpa);
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        var it = std.mem.tokenizeAny(u8, line, " \t");
        const head = it.next() orelse continue;
        if (std.mem.eql(u8, head, "v")) {
            for (0..3) |_| try m.verts.append(gpa, try std.fmt.parseFloat(Real, it.next() orelse return error.BadObj));
        } else if (std.mem.eql(u8, head, "f")) {
            var face: [32]i32 = undefined;
            var nf: usize = 0;
            while (it.next()) |tok| {
                if (nf == face.len) return error.BadObj;
                const end = std.mem.indexOfScalar(u8, tok, '/') orelse tok.len;
                const vi = try std.fmt.parseInt(i32, tok[0..end], 10);
                const nv: i32 = @intCast(m.verts.items.len / 3);
                face[nf] = if (vi < 0) vi + nv else vi - 1;
                nf += 1;
            }
            if (nf >= 3) for (2..nf) |i| try m.tris.appendSlice(gpa, &.{ face[0], face[i - 1], face[i] });
        }
    }
    return m;
}

pub const demo_meshes = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "dungeon", .text = @embedFile("dungeon.obj") },
    .{ .name = "nav_test", .text = @embedFile("nav_test.obj") },
    .{ .name = "undulating", .text = @embedFile("undulating.obj") },
};
