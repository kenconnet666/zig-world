//! Recast 的对照：同一个网格、同样的参数，C++ 版（oracle.cpp 的 rco_build）和 Zig 版各跑一遍整个流程，
//! 每一步的结果逐位比（f32 也是：两边都不合并乘加）。网格是上游 RecastDemo 的三个示例。
const std = @import("std");
const nav = @import("navigation");
const c = @import("common.zig");
const rc = nav.recast;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Result = c.Result;
const n = c.n;
const same = c.same;
const sameValue = c.sameValue;

fn compareAll(gpa: Allocator, z: *const c.ZigResult, cr: *const Result) !void {
    try sameValue("做到的步骤", c.rco_stage(cr), 6);
    // 实心高度场
    {
        const cn = n(c.rco_hf_spans(cr, null));
        const cbuf = try gpa.alloc(u32, cn * 4);
        defer gpa.free(cbuf);
        _ = c.rco_hf_spans(cr, cbuf.ptr);
        var zbuf: std.ArrayList(u32) = .empty;
        defer zbuf.deinit(gpa);
        for (z.hf.spans, 0..) |first, i| {
            var s = first;
            while (s) |sp| : (s = sp.next) try zbuf.appendSlice(gpa, &.{ @intCast(i), sp.smin, sp.smax, sp.area });
        }
        try same(u32, "高度场区间（列, smin, smax, area）", zbuf.items, cbuf);
    }
    // 紧凑高度场
    {
        var v: c.ChfView = undefined;
        c.rco_chf(cr, &v);
        const chf = &z.chf;
        try sameValue("chf.width", chf.width, v.width);
        try sameValue("chf.height", chf.height, v.height);
        try sameValue("chf.span_count", chf.span_count, v.span_count);
        try sameValue("chf.border_size", chf.border_size, v.border_size);
        try sameValue("chf.max_distance", @as(c_int, chf.max_distance), v.max_distance);
        try sameValue("chf.max_regions", @as(c_int, chf.max_regions), v.max_regions);
        const ncell = n(v.width * v.height);
        const nspan = n(v.span_count);
        const index = try gpa.alloc(u32, ncell);
        defer gpa.free(index);
        const count = try gpa.alloc(u8, ncell);
        defer gpa.free(count);
        c.rco_chf_cells(cr, index.ptr, count.ptr);
        const y = try gpa.alloc(u16, nspan);
        defer gpa.free(y);
        const reg = try gpa.alloc(u16, nspan);
        defer gpa.free(reg);
        const con = try gpa.alloc(u32, nspan);
        defer gpa.free(con);
        const h = try gpa.alloc(u8, nspan);
        defer gpa.free(h);
        c.rco_chf_spans(cr, y.ptr, reg.ptr, con.ptr, h.ptr);
        for (chf.cells, 0..) |cell, i| {
            try sameValue("chf.cells.index", cell.index, index[i]);
            try sameValue("chf.cells.count", cell.count, count[i]);
        }
        for (chf.spans, 0..) |s, i| {
            try sameValue("chf.spans.y", s.y, y[i]);
            try sameValue("chf.spans.con", s.con, con[i]);
            try sameValue("chf.spans.h", s.h, h[i]);
        }
        try same(u8, "chf.areas", chf.areas, v.areas[0..nspan]);
        if (v.dist) |d| try same(u16, "chf.dist", chf.dist, d[0..nspan]);
        for (chf.spans, 0..) |s, i| {
            if (s.reg != reg[i]) {
                std.debug.print("chf.spans.reg[{d}]：Zig {d} / C++ {d}\n", .{ i, s.reg, reg[i] });
                return error.Mismatch;
            }
        }
    }
    // 轮廓
    {
        try sameValue("轮廓数", z.cset.conts.items.len, n(c.rco_ncontours(cr)));
        for (z.cset.conts.items, 0..) |zc, i| {
            var v: c.ContourView = undefined;
            c.rco_contour(cr, @intCast(i), &v);
            try sameValue("轮廓.reg", @as(c_int, zc.reg), v.reg);
            try sameValue("轮廓.area", @as(c_int, zc.area), v.area);
            try same(i32, "轮廓.verts", zc.verts, v.verts[0 .. n(v.nverts) * 4]);
            try same(i32, "轮廓.rverts", zc.rverts, v.rverts[0 .. n(v.nrverts) * 4]);
        }
    }
    // 多边形网格
    {
        var v: c.PmeshView = undefined;
        c.rco_pmesh(cr, &v);
        const m = &z.pmesh;
        try sameValue("pmesh.nverts", m.nverts, n(v.nverts));
        try sameValue("pmesh.npolys", m.npolys, n(v.npolys));
        try sameValue("pmesh.maxpolys", m.maxpolys, n(v.maxpolys));
        try sameValue("pmesh.nvp", m.nvp, n(v.nvp));
        try same(u16, "pmesh.verts", m.verts[0 .. m.nverts * 3], v.verts[0 .. m.nverts * 3]);
        try same(u16, "pmesh.polys", m.polys[0 .. m.npolys * 2 * m.nvp], v.polys[0 .. m.npolys * 2 * m.nvp]);
        try same(u16, "pmesh.regs", m.regs[0..m.npolys], v.regs[0..m.npolys]);
        try same(u8, "pmesh.areas", m.areas[0..m.npolys], v.areas[0..m.npolys]);
        try same(u16, "pmesh.flags", m.flags[0..m.npolys], v.flags[0..m.npolys]);
    }
    // 细节网格
    {
        var v: c.DmeshView = undefined;
        c.rco_dmesh(cr, &v);
        const d = &z.dmesh;
        try sameValue("dmesh.nmeshes", d.nmeshes(), n(v.nmeshes));
        try sameValue("dmesh.nverts", d.nverts(), n(v.nverts));
        try sameValue("dmesh.ntris", d.ntris(), n(v.ntris));
        if (v.nmeshes > 0) {
            try same(u32, "dmesh.meshes", d.meshes, v.meshes.?[0 .. d.meshes.len]);
            try same(f32, "dmesh.verts", d.verts, v.verts.?[0..d.verts.len]);
            try same(u8, "dmesh.tris", d.tris, v.tris.?[0..d.tris.len]);
        }
    }
    // 分层
    {
        try sameValue("层数", z.lset.layers.len, n(c.rco_nlayers(cr)));
        for (z.lset.layers, 0..) |l, i| {
            var v: c.LayerView = undefined;
            c.rco_layer(cr, @intCast(i), &v);
            try same(f32, "层.bmin", &l.bmin, &v.bmin);
            try same(f32, "层.bmax", &l.bmax, &v.bmax);
            try same(i32, "层的整数字段", &.{ l.width, l.height, l.minx, l.maxx, l.miny, l.maxy, l.hmin, l.hmax }, &.{ v.width, v.height, v.minx, v.maxx, v.miny, v.maxy, v.hmin, v.hmax });
            const gs = n(v.width * v.height);
            try same(u8, "层.heights", l.heights, v.heights[0..gs]);
            try same(u8, "层.areas", l.areas, v.areas[0..gs]);
            try same(u8, "层.cons", l.cons, v.cons[0..gs]);
        }
    }
}

fn runCase(gpa: Allocator, m: *const c.Mesh, cfg: c.Config, label: []const u8) !void {
    const cr = c.rco_build(m.verts.items.ptr, @intCast(m.verts.items.len / 3), m.tris.items.ptr, @intCast(m.tris.items.len / 3), &cfg);
    defer c.rco_free(cr);
    var z = try c.zigBuild(gpa, m, cfg);
    defer z.deinit(gpa);
    compareAll(gpa, &z, cr) catch |err| {
        std.debug.print("不一致：{s}\n", .{label});
        return err;
    };
}

test "Recast 整个网格：三个示例 × 三种分区和 C++ 版逐位一致" {
    const gpa = testing.allocator;
    for (c.meshes) |entry| {
        var m = try c.loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        const b = rc.calcBounds(m.verts.items);
        for (0..3) |p| {
            var label_buf: [64]u8 = undefined;
            const label = try std.fmt.bufPrint(&label_buf, "{s} {s}", .{ entry.name, c.partition_names[p] });
            try runCase(gpa, &m, c.defaultConfig(b.bmin, b.bmax, @intCast(p)), label);
        }
    }
}

test "Recast 分块：每个瓦片（带边框）和 C++ 版逐位一致" {
    const gpa = testing.allocator;
    for (c.meshes) |entry| {
        var m = try c.loadObj(gpa, entry.text);
        defer m.deinit(gpa);
        const b = rc.calcBounds(m.verts.items);
        for (0..3) |p| {
            const tiling = c.Tiling.init(b.bmin, b.bmax, @intCast(p), 32);
            var ty: i32 = 0;
            while (ty < tiling.th) : (ty += 1) {
                var tx: i32 = 0;
                while (tx < tiling.tw) : (tx += 1) {
                    var label_buf: [64]u8 = undefined;
                    const label = try std.fmt.bufPrint(&label_buf, "{s} {s} 瓦片 ({d},{d})", .{ entry.name, c.partition_names[p], tx, ty });
                    try runCase(gpa, &m, tiling.config(tx, ty), label);
                }
            }
        }
    }
}
