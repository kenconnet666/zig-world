//! recastnavigation 的构建：Recast / Detour / DetourCrowd / DetourTileCache 的源文件编成一个静态库，只给对照层用
//!（docs/design/navigation.md；移植完删）。
const std = @import("std");

const dir = "third_party/recastnavigation/";
const libs = [_][]const u8{ "Recast", "Detour", "DetourCrowd", "DetourTileCache" };

/// 给要包含头文件的模块加上包含路径
pub fn configure(b: *std.Build, m: *std.Build.Module) void {
    for (libs) |l| m.addIncludePath(b.path(b.fmt(dir ++ "{s}/Include", .{l})));
}

/// 不合并乘加（和 Zig 默认一样），f32 的结果能和移植版逐位比
pub const cxx_flags: []const []const u8 = &.{ "-std=c++17", "-fno-exceptions", "-ffp-contract=off" };

/// 静态库（总用 fast 编，调试构建里对照也跑得动）
pub fn library(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    const m = b.createModule(.{ .target = target, .optimize = .fast, .link_libcpp = true });
    configure(b, m);
    for (libs) |l| {
        m.addCSourceFiles(.{ .root = b.path(b.fmt(dir ++ "{s}/Source", .{l})), .files = sources(b, l), .flags = cxx_flags, .language = .cpp });
    }
    return b.addLibrary(.{ .name = "recast", .root_module = m });
}

/// 一个库 Source 目录下的 .cpp
fn sources(b: *std.Build, lib: []const u8) []const []const u8 {
    const sub = b.fmt(dir ++ "{s}/Source", .{lib});
    var d = b.root.root_dir.handle.openDir(b.graph.io, sub, .{ .iterate = true }) catch |err| std.debug.panic("打不开 {s}：{t}", .{ sub, err });
    defer d.close(b.graph.io);
    var files: std.ArrayList([]const u8) = .empty;
    var it = d.iterate();
    while (it.next(b.graph.io) catch |err| std.debug.panic("读 {s} 出错：{t}", .{ sub, err })) |e| {
        if (e.kind == .file and std.mem.endsWith(u8, e.name, ".cpp")) files.append(b.graph.arena, b.graph.arena.dupe(u8, e.name) catch @panic("OOM")) catch @panic("OOM");
    }
    std.mem.sort([]const u8, files.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    return files.items;
}
