// 勾选：勾上父节点勾上全部子孙，子节点只勾一部分时父节点半选
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("checkable.zig");

const Region = struct { code: []const u8, name: []const u8, children: ?[]const Region = null };

const regions = [_]Region{
    .{ .code = "east", .name = "华东", .children = &.{
        .{ .code = "sh", .name = "上海" },
        .{ .code = "zj", .name = "浙江", .children = &.{ .{ .code = "hz", .name = "杭州" }, .{ .code = "nb", .name = "宁波" }, .{ .code = "wz", .name = "温州" } } },
        .{ .code = "js", .name = "江苏", .children = &.{ .{ .code = "nj", .name = "南京" }, .{ .code = "su", .name = "苏州" } } },
    } },
    .{ .code = "south", .name = "华南", .children = &.{ .{ .code = "gz", .name = "广州" }, .{ .code = "sz", .name = "深圳" } } },
};

const Regions = struct {
    pub fn key(r: *const Region) []const u8 {
        return r.code;
    }
    pub fn label(r: *const Region) []const u8 {
        return r.name;
    }
    pub fn children(r: *const Region) ?[]const Region {
        return r.children;
    }
};

const State = struct {
    tree: kit.TreeState = .{},
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.tree.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.ready = true;
        for ([_][]const u8{ "east", "zj" }) |k| s.tree.expanded.put(g.core.gpa, k);
        for ([_][]const u8{ "sh", "hz", "nb" }) |k| s.tree.checked.put(g.core.gpa, k);
    }
    var c = g.card(.{ .padding = .sm });
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var t = g.tree(Region, Regions, "配送范围", &regions, &s.tree, .{ .checkable = true, .raw = .{ .max_height_px = 17 * 16 } });
        t.end();
    }
    _ = g.small(g.core.fmt("已勾选 {d} 个节点", .{s.tree.checked.count()}), .{ .tone = .muted });
}
