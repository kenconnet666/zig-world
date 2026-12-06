//! 拓扑命名（用户 2026-12-05 定的做法：面来源标签）：刚建出来的特征给每个面起个名字（存在面的标签里），
//! 布尔、倒圆角、阵列、修复出来的面继承来源面的标签（topo.Store.inheritTag），于是文档能按「两侧面的名字」引用一条棱，
//! 前面的尺寸变了也对得上（原来按点取最近的棱，尺寸一变可能取到别的棱）。
//!
//! 名字（自己定的）：`前缀.角色`。平面按朝外法向是 `+x` / `-x` / `+y` / `-y` / `+z` / `-z`，不对齐坐标轴的平面和曲面是
//! 曲面种类（plane、bspline、nurbs、revolved、fillet）；同一个特征里重名的按面的顺序加 `.1`、`.2`……
//! 特征自己的拓扑在参数不改变结构时顺序是确定的，名字跟着稳定。
//!
//!   try naming.nameFaces(m, &solid, "shape", .feature);     // 长方体：shape.+z、shape.-x ……
//!   const e = naming.edgeBetween(m, &solid, "shape.+z", "shape.-x", null);
const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("../geom/root.zig");
const topo = @import("../topo/root.zig");
const sweep = @import("sweep.zig");
const base = geom.base;
const Model = sweep.Model;
const Face = sweep.Face;
const Solid = sweep.Solid;
const Vec3 = @Vector(3, f64);

pub const Mode = enum {
    /// 全部面：前缀.角色（刚建出来的特征）
    feature,
    /// 只给还没有名字的面，名字就是前缀（倒圆角 / 倒角新出的过渡面：fillet.0）
    new_faces,
};

/// 给实体的面起名（重名的按面的顺序加 .1、.2……）
pub fn nameFaces(m: *Model, solid: *const Solid, prefix: []const u8, mode: Mode) Allocator.Error!void {
    var used: std.StringHashMapUnmanaged(u32) = .empty;
    defer used.deinit(m.gpa);
    var buf: [256]u8 = undefined;
    for (solid.shells.items) |sh| for (sh.items) |f| {
        if (mode == .new_faces and m.faceTag(f) != 0) continue;
        const role = if (mode == .feature) roleOf(m, f) else "";
        const e = try used.getOrPut(m.gpa, role);
        const k = if (e.found_existing) e.value_ptr.* else 0;
        e.value_ptr.* = k + 1;
        const dot = if (prefix.len > 0 and role.len > 0) "." else "";
        const name = (if (k == 0)
            std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ prefix, dot, role })
        else
            std.fmt.bufPrint(&buf, "{s}{s}{s}.{d}", .{ prefix, dot, role, k })) catch continue;
        m.setFaceTag(f, try m.intern(name));
    };
}

/// 面的角色：对齐坐标轴的平面按朝外法向，其余是曲面种类
fn roleOf(m: *const Model, f: Face) []const u8 {
    const s = m.surface(f);
    switch (s.*) {
        .plane => {
            const raw = s.normal(0, 0);
            const n: [3]f64 = if (f.reversed) -raw else raw;
            const names = [3][2][]const u8{ .{ "+x", "-x" }, .{ "+y", "-y" }, .{ "+z", "-z" } };
            for (0..3) |k| if (@abs(n[k]) > 1 - 1e-9) return names[k][if (n[k] > 0) 0 else 1];
            return "plane";
        },
        else => return @tagName(s.*),
    }
}

/// 面的名字（没有名字是 ""）
pub fn faceName(m: *const Model, f: Face) []const u8 {
    return m.tagName(m.faceTag(f));
}

/// 一条棱两侧面的名字（视口里点棱加倒圆角时写进文档）；不是两个面共用的、或面没有名字时 null
pub fn edgeFaceNames(m: *const Model, solid: *const Solid, edge: topo.EdgeId) ?[2][]const u8 {
    var out: [2][]const u8 = undefined;
    var n: usize = 0;
    for (solid.shells.items) |sh| for (sh.items) |f| {
        var it = m.faceEdges(f);
        const has = while (it.next()) |e| {
            if (e.id.eql(edge)) break true;
        } else false;
        if (!has) continue;
        if (n == 2) return null;
        out[n] = faceName(m, f);
        if (out[n].len == 0) return null;
        n += 1;
    };
    return if (n == 2) out else null;
}

/// 两侧面的名字是 a 和 b 的棱（不分先后）；有好几条时取离 near 最近的（没给 near 取第一条）。没有时 null
pub fn edgeBetween(m: *const Model, solid: *const Solid, a: []const u8, b: []const u8, near: ?Vec3) ?topo.EdgeId {
    const ta = m.findTag(a) orelse return null;
    const tb = m.findTag(b) orelse return null;
    var best: ?topo.EdgeId = null;
    var best_d = std.math.inf(f64);
    for (solid.shells.items) |sh| for (sh.items) |f| {
        if (m.faceTag(f) != ta) continue;
        var it = m.faceEdges(f);
        while (it.next()) |e| {
            // 这条边的另一侧：同一个壳里别的用它的面
            const other = for (sh.items) |g| {
                if (g.sameAs(f)) continue;
                var it2 = m.faceEdges(g);
                const has = while (it2.next()) |e2| {
                    if (e2.sameAs(e)) break true;
                } else false;
                if (has) break g;
            } else continue;
            if (m.faceTag(other) != tb) continue;
            const p = near orelse return e.id;
            const c = m.curve(e);
            const r = c.range();
            const t = c.searchNearestParameter(p, .{ .range = r }, 100) orelse ((r[0] + r[1]) / 2);
            const d = base.dist2(c.subs(std.math.clamp(t, r[0], r[1])), p);
            if (d < best_d) {
                best_d = d;
                best = e.id;
            }
        }
    };
    return best;
}

const testing = std.testing;
const primitive = @import("primitive.zig");

test "拓扑命名：长方体的六个面按朝外法向起名，按两侧面的名字找到棱；平移拷贝继承名字" {
    var m = Model.init(testing.allocator);
    defer m.deinit();
    var box = try primitive.cuboid(&m, .{ 0, 0, 0 }, .{ 10, 20, 30 });
    defer box.deinit(testing.allocator);
    try nameFaces(&m, &box, "shape", .feature);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(testing.allocator);
    for (box.shells.items[0].items) |f| try names.append(testing.allocator, faceName(&m, f));
    for ([_][]const u8{ "shape.+x", "shape.-x", "shape.+y", "shape.-y", "shape.+z", "shape.-z" }) |want| {
        const found = for (names.items) |n| {
            if (std.mem.eql(u8, n, want)) break true;
        } else false;
        try testing.expect(found);
    }
    // 顶面和 +x 面之间的棱：x = 10、z = 30、沿 y
    const e = edgeBetween(&m, &box, "shape.+z", "shape.+x", null).?;
    const c = m.curve(.{ .id = e });
    const r = c.range();
    const mid = c.subs((r[0] + r[1]) / 2);
    try testing.expect(base.near(mid, Vec3{ 10, 10, 30 }));
    try testing.expect(edgeBetween(&m, &box, "shape.+z", "shape.-z", null) == null);
    try testing.expect(edgeBetween(&m, &box, "shape.+z", "nothing", null) == null);
    // 拷贝（阵列用的 Mapper）继承名字
    var moved = try @import("builder.zig").transformed(&m, &box, @import("core").math.Mat3x4d.translation(.{ 100, 0, 0 }));
    defer moved.deinit(testing.allocator);
    for (moved.shells.items[0].items, box.shells.items[0].items) |f, g| try testing.expectEqualStrings(faceName(&m, g), faceName(&m, f));
}
