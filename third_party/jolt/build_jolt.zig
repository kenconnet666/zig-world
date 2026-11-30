//! Jolt 的构建：把上游 `Jolt/Jolt.cmake` 里无条件编译的那份源文件清单编成静态库（自己定的：清单跟着上游走，
//! 同步上游时不用手改；可选的部分——ObjectStream、GPU 计算、调试渲染、剖析——都不编）。
//! 编译开关只在这里定义一处（docs/design/boundaries.md）：库本身和包装层（src/physics）用同一份，否则两边的
//! 结构体布局对不上（Jolt 的 `VerifyJoltVersionID` 在初始化时也会查）。
const std = @import("std");

pub const Options = struct {
    /// 双精度位置（`JPH_DOUBLE_PRECISION`）：世界坐标用 f64，和 math 的双精度变换一致，大世界不用搬原点
    double_precision: bool = true,
    /// 跨平台确定性（关掉 FMA 合并等）：只有这一个平台，默认关；同一个程序同样输入的确定性 Jolt 本来就保证
    cross_platform_deterministic: bool = false,
    /// 用调试优化编 Jolt 并打开它的断言。默认总用 fast 编（调试构建里物理也要跑得动；Jolt 的目标文件有缓存，只编一次）
    debug: bool = false,
};

const dir = "third_party/jolt/";

/// 给要包含 Jolt 头文件的模块加上包含路径和同一组宏。
pub fn configure(b: *std.Build, m: *std.Build.Module, o: Options) void {
    m.addIncludePath(b.path(dir));
    if (o.double_precision) m.addCMacro("JPH_DOUBLE_PRECISION", "1");
    if (o.cross_platform_deterministic) m.addCMacro("JPH_CROSS_PLATFORM_DETERMINISTIC", "1");
    if (o.debug) {
        m.addCMacro("JPH_DEBUG", "1");
        m.addCMacro("JPH_ENABLE_ASSERTS", "1");
    }
}

/// 编 Jolt 和包装层的 C++ 参数（对照上游 Build/CMakeLists.txt 给 clang 的参数）。
pub fn cxxFlags(o: Options) []const []const u8 {
    // 不用 -ffast-math（上游：clang 下误差太大）；确定性要关掉乘加合并，否则 x86 上保留 FMA
    return if (o.cross_platform_deterministic)
        &.{ "-std=c++17", "-fno-exceptions", "-fno-rtti", "-ffp-contract=off" }
    else
        &.{ "-std=c++17", "-fno-exceptions", "-fno-rtti", "-ffp-contract=fast" };
}

/// Jolt 静态库。CPU 特性（AVX2、FMA、F16C、LZCNT……）由 Jolt 按目标的编译器宏自己判断（`Core/Core.h`），跟随 `-Dcpu`。
pub fn library(b: *std.Build, target: std.Build.ResolvedTarget, o: Options) *std.Build.Step.Compile {
    const m = b.createModule(.{ .target = target, .optimize = if (o.debug) .debug else .fast, .link_libcpp = true });
    configure(b, m, o);
    m.addCSourceFiles(.{ .root = b.path(dir ++ "Jolt"), .files = sources(b), .flags = cxxFlags(o), .language = .cpp });
    return b.addLibrary(.{ .name = "jolt", .root_module = m });
}

/// 从 Jolt.cmake 读第一段 `set(JOLT_PHYSICS_SRC_FILES ...)`（无条件编译的部分）里的 .cpp。
/// 用 `dependOnFileContents` 告诉构建系统配置结果依赖这个文件，不必让每次构建都重新配置。
fn sources(b: *std.Build) []const []const u8 {
    const cmake = dir ++ "Jolt/Jolt.cmake";
    b.dependOnFileContents(b.path(cmake));
    const arena = b.graph.arena;
    const text = b.root.root_dir.handle.readFileAlloc(b.graph.io, cmake, arena, .limited(1 << 20)) catch |err|
        std.debug.panic("读不到 {s}：{t}", .{ cmake, err });
    const begin = std.mem.indexOf(u8, text, "set(JOLT_PHYSICS_SRC_FILES") orelse @panic("Jolt.cmake 里没有源文件清单");
    var files: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, text[begin..], "\r\n");
    _ = lines.next(); // `set(...` 这一行
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (std.mem.eql(u8, line, ")")) break;
        const prefix = "${JOLT_PHYSICS_ROOT}/";
        if (std.mem.startsWith(u8, line, prefix) and std.mem.endsWith(u8, line, ".cpp"))
            files.append(arena, line[prefix.len..]) catch @panic("OOM");
    }
    if (files.items.len < 100) std.debug.panic("Jolt.cmake 的源文件清单只解析出 {d} 个文件，格式可能变了", .{files.items.len});
    return files.items;
}
