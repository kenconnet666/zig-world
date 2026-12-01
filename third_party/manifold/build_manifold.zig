//! Manifold 的构建：把上游 `src/CMakeLists.txt` 里 `MANIFOLD_SRCS` 的源文件编成静态库，只给对照层用
//!（docs/design/manifold.md；移植完删）。不带 TBB（上游的串行实现）、不带 CrossSection（要 Clipper2）。
//! 编译参数照上游 CMakeLists.txt：关掉乘加合并（`-ffp-contract=off`，和 Zig 默认一样）、`-fexcess-precision=standard`。
const std = @import("std");

const dir = "third_party/manifold/";

/// 给要包含 Manifold 头文件的模块加上包含路径。
pub fn configure(b: *std.Build, m: *std.Build.Module) void {
    m.addIncludePath(b.path(dir ++ "include"));
    m.addIncludePath(b.path(dir ++ "src"));
    // 串行实现（上游要求显式定义：1 并行、-1 串行）
    m.addCMacro("MANIFOLD_PAR", "-1");
}

pub const cxx_flags: []const []const u8 = &.{ "-std=c++17", "-fno-exceptions", "-ffp-contract=off", "-fexcess-precision=standard" };

/// Manifold 静态库（总用 fast 编：调试构建里对照也要跑得动，目标文件有缓存）
pub fn library(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    const m = b.createModule(.{ .target = target, .optimize = .fast, .link_libcpp = true });
    configure(b, m);
    m.addCSourceFiles(.{ .root = b.path(dir ++ "src"), .files = sources(b), .flags = cxx_flags, .language = .cpp });
    return b.addLibrary(.{ .name = "manifold", .root_module = m });
}

/// 从 src/CMakeLists.txt 读 `set(MANIFOLD_SRCS ...)` 里的 .cpp（跳过 `${...}` 变量）
fn sources(b: *std.Build) []const []const u8 {
    const cmake = dir ++ "src/CMakeLists.txt";
    b.dependOnFileContents(b.path(cmake));
    const arena = b.graph.arena;
    const text = b.root.root_dir.handle.readFileAlloc(b.graph.io, cmake, arena, .limited(1 << 20)) catch |err|
        std.debug.panic("读不到 {s}：{t}", .{ cmake, err });
    const begin = std.mem.indexOf(u8, text, "MANIFOLD_SRCS\n") orelse std.mem.indexOf(u8, text, "MANIFOLD_SRCS\r\n") orelse @panic("CMakeLists.txt 里没有 MANIFOLD_SRCS");
    var files: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, text[begin..], "\r\n");
    _ = lines.next(); // `MANIFOLD_SRCS` 这一行
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (std.mem.eql(u8, line, ")")) break;
        if (std.mem.endsWith(u8, line, ".cpp")) files.append(arena, line) catch @panic("OOM");
    }
    if (files.items.len < 10) std.debug.panic("MANIFOLD_SRCS 只解析出 {d} 个文件，格式可能变了", .{files.items.len});
    return files.items;
}
