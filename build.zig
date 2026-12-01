//! 构建脚本。开发构建用自带后端（增量编译要它），发布构建走 LLVM；开发时用 `zig build <步骤> -fincremental --watch`，
//! 不走安装步骤（Windows 上安装步骤复制 exe 很慢，见 docs/environment.md）。
const std = @import("std");
const recast_build = @import("third_party/recastnavigation/build_recast.zig");

/// Slang 源码 → SPIR-V（一个文件里的所有入口编进同一个模块，入口名保留）
fn compileShader(b: *std.Build, slangc: []const u8, source: []const u8) std.Build.LazyPath {
    const cmd = b.addSystemCommand(&.{slangc});
    cmd.addFileArg(b.path(source));
    // 41012：用到导数、贴图查询等能力时 Slang 自动升 profile 的提示（本机都支持），关掉免得每次构建刷屏
    cmd.addArgs(&.{ "-target", "spirv", "-profile", "spirv_1_6", "-fvk-use-entrypoint-name", "-warnings-disable", "41012", "-o" });
    return cmd.addOutputFileArg(b.fmt("{s}.spv", .{std.fs.path.stem(source)}));
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // -Dllvm：调试构建也用 LLVM 后端。要用调试器时加（自带后端在 Windows 上不写调试信息），代价是编译慢、没有增量
    const force_llvm = b.option(bool, "llvm", "调试构建也用 LLVM 后端（要调试器时用）") orelse false;
    const self_hosted = optimize == .debug and !force_llvm;
    const test_step = b.step("test", "跑全部测试");
    // -Dtest-filter=名字里的一段：只跑名字包含它的测试（可以给多个；物理和数学的测试用）
    const test_filters = b.option([]const []const u8, "test-filter", "只跑名字包含这段文字的测试") orelse &.{};
    // check：只编译不出二进制（没人要产物时编译步骤自动加 -fno-emit-bin），最快。ZLS 看到这个步骤就在保存时跑它，
    // 编译错误直接作为语言服务器诊断报出来；mat check 默认也跑它
    const check_step = b.step("check", "只编译纯 Zig 模块的测试，不出二进制、不运行（ZLS 保存时构建用）");
    const check = struct {
        fn add(bb: *std.Build, step: *std.Build.Step, module: *std.Build.Module) void {
            step.dependOn(&bb.addTest(.{ .root_module = module, .use_llvm = false, .use_lld = false }).step);
        }
    }.add;

    // ─── core：句柄池、帧 arena、jsonc 和按类型读写 ───
    const core = b.createModule(.{ .root_source_file = b.path("src/core/root.zig"), .target = target, .optimize = optimize });
    const core_tests = b.addTest(.{ .root_module = core, .use_llvm = !self_hosted, .use_lld = !self_hosted });
    const run_core_tests = b.addRunArtifact(core_tests);
    test_step.dependOn(&run_core_tests.step);
    b.step("test-core", "只跑 core 的测试").dependOn(&run_core_tests.step);
    check(b, check_step, core);

    // ─── kernel：插件内核（作用域、事件、编译期插件表和生命周期） ───
    const kernel = b.createModule(.{ .root_source_file = b.path("src/kernel/root.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "core", .module = core }} });
    const run_kernel_tests = b.addRunArtifact(b.addTest(.{ .root_module = kernel, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_kernel_tests.step);
    b.step("test-kernel", "只跑 kernel 的测试").dependOn(&run_kernel_tests.step);
    check(b, check_step, kernel);

    // ─── math：向量、矩阵、四元数、双精度变换 ───
    const math = b.createModule(.{ .root_source_file = b.path("src/math/root.zig"), .target = target, .optimize = optimize });
    const run_math_tests = b.addRunArtifact(b.addTest(.{ .root_module = math, .filters = test_filters, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_math_tests.step);
    b.step("test-math", "只跑 math 的测试").dependOn(&run_math_tests.step);
    check(b, check_step, math);

    // ─── platform：窗口、输入、输入法、剪贴板、系统设置（现在只有 Windows） ───
    const platform = b.createModule(.{ .root_source_file = b.path("src/platform/root.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "user32", "gdi32", "imm32", "dwmapi", "advapi32", "shell32", "ole32", "comdlg32", "oleaut32", "uiautomationcore" }) |lib| platform.linkSystemLibrary(lib, .{});
    const run_platform_tests = b.addRunArtifact(b.addTest(.{ .root_module = platform, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_platform_tests.step);
    b.step("test-platform", "只跑平台层的测试").dependOn(&run_platform_tests.step);
    check(b, check_step, platform);
    const window_log = b.addExecutable(.{
        .name = "window-log",
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/window-log/main.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "platform", .module = platform }} }),
        .use_llvm = !self_hosted,
        .use_lld = !self_hosted,
    });
    const run_window_log = b.addRunArtifact(window_log);
    run_window_log.addPassthruArgs();
    b.step("run-window-log", "开一个窗口、把事件打到控制台（平台层手动验收；`-- --borderless` 开无边框窗口）").dependOn(&run_window_log.step);

    // ─── text：字体解析、整形、排版 ───
    const text = b.createModule(.{ .root_source_file = b.path("src/text/root.zig"), .target = target, .optimize = optimize });
    const run_text_tests = b.addRunArtifact(b.addTest(.{ .root_module = text, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_text_tests.step);
    b.step("test-text", "只跑文字的测试").dependOn(&run_text_tests.step);
    check(b, check_step, text);

    // ─── gpu：图形接口层（现在只有 Vulkan 1.4） ───
    const gpu = b.createModule(.{ .root_source_file = b.path("src/gpu/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "platform", .module = platform }, .{ .name = "core", .module = core } } });
    const run_gpu_tests = b.addRunArtifact(b.addTest(.{ .root_module = gpu, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_gpu_tests.step);
    b.step("test-gpu", "只跑图形层的测试").dependOn(&run_gpu_tests.step);
    check(b, check_step, gpu);

    // 着色器：Slang 是外部工具（用户定，二进制不进仓库，位置见 docs/environment.md），构建时编成 SPIR-V 再 @embedFile
    const slangc = b.option([]const u8, "slangc", "slangc.exe 的路径") orelse "C:\\code\\tools\\slang\\bin\\slangc.exe";
    const vk_triangle_module = b.createModule(.{ .root_source_file = b.path("tools/vk-triangle/main.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "platform", .module = platform }, .{ .name = "gpu", .module = gpu } } });
    vk_triangle_module.addAnonymousImport("triangle.spv", .{ .root_source_file = compileShader(b, slangc, "shaders/triangle.slang") });
    const vk_triangle = b.addExecutable(.{ .name = "vk-triangle", .root_module = vk_triangle_module, .use_llvm = !self_hosted, .use_lld = !self_hosted });
    const run_vk_triangle = b.addRunArtifact(vk_triangle);
    run_vk_triangle.addPassthruArgs();
    b.step("run-vk-triangle", "清屏 + 三角形并量帧（Z3 验收；-- --fullscreen --immediate --seconds N）").dependOn(&run_vk_triangle.step);

    // ─── gfx2d：二维画布和它的 Vulkan 渲染 ───
    const gfx2d = b.createModule(.{ .root_source_file = b.path("src/gfx2d/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "math", .module = math }, .{ .name = "gpu", .module = gpu }, .{ .name = "text", .module = text } } });
    // platform 只有实机测试用（开窗口、建交换链）
    gfx2d.addImport("platform", platform);
    gfx2d.addAnonymousImport("canvas.spv", .{ .root_source_file = compileShader(b, slangc, "shaders/canvas.slang") });
    const run_gfx2d_tests = b.addRunArtifact(b.addTest(.{ .root_module = gfx2d, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_gfx2d_tests.step);
    b.step("test-gfx2d", "只跑二维绘制的测试").dependOn(&run_gfx2d_tests.step);
    check(b, check_step, gfx2d);
    // ─── ui：界面内核（排版……）───
    const ui = b.createModule(.{ .root_source_file = b.path("src/ui/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "gfx2d", .module = gfx2d }, .{ .name = "text", .module = text }, .{ .name = "core", .module = core }, .{ .name = "platform", .module = platform } } });
    const run_ui_tests = b.addRunArtifact(b.addTest(.{ .root_module = ui, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    // 对照用例按仓库根目录的相对路径读（third_party/taffy/fixtures）
    run_ui_tests.setCwd(b.path("."));
    test_step.dependOn(&run_ui_tests.step);
    b.step("test-ui", "只跑界面内核的测试").dependOn(&run_ui_tests.step);
    check(b, check_step, ui);
    // ─── kit：组件库 ───
    const kit = b.createModule(.{ .root_source_file = b.path("src/kit/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "ui", .module = ui }, .{ .name = "core", .module = core } } });
    const run_kit_tests = b.addRunArtifact(b.addTest(.{ .root_module = kit, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_kit_tests.step);
    b.step("test-kit", "只跑组件库的测试").dependOn(&run_kit_tests.step);
    check(b, check_step, kit);

    // ─── hot：热重载（插件的二进制接口、装库搬状态、后台增量编译）───
    const hot = b.createModule(.{ .root_source_file = b.path("src/hot/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "core", .module = core }, .{ .name = "platform", .module = platform } } });
    const run_hot_tests = b.addRunArtifact(b.addTest(.{ .root_module = hot, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_hot_tests.step);
    // 验收测试：两版状态布局不同的测试插件来回换 1000 次
    const hot_test_shared = b.createModule(.{ .root_source_file = b.path("src/hot/testdata/shared.zig"), .target = target, .optimize = optimize });
    const hot_test_paths = b.addOptions();
    for ([_][]const u8{ "plugin_a", "plugin_b" }) |name| {
        const lib = b.addLibrary(.{ .name = b.fmt("hot-test-{s}", .{name}), .linkage = .dynamic, .root_module = b.createModule(.{ .root_source_file = b.path(b.fmt("src/hot/testdata/{s}.zig", .{name})), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "hot", .module = hot }, .{ .name = "hot_test_shared", .module = hot_test_shared } } }), .use_llvm = !self_hosted, .use_lld = !self_hosted });
        hot_test_paths.addOptionPath(name, lib.getEmittedBin());
    }
    const run_hot_swap = b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("src/hot/swap_test.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "hot", .module = hot }, .{ .name = "hot_test_shared", .module = hot_test_shared }, .{ .name = "hot_test_paths", .module = hot_test_paths.createModule() } } }), .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    const test_hot_step = b.step("test-hot", "只跑热重载的测试（含两版插件来回换 1000 次）");
    test_hot_step.dependOn(&run_hot_tests.step);
    test_hot_step.dependOn(&run_hot_swap.step);
    test_step.dependOn(&run_hot_swap.step);
    check(b, check_step, hot);

    const hot_demo = b.option(bool, "hot", "界面演示开热重载：界面代码编成 DLL，改了源码自动换库") orelse false;
    const demo_options = b.addOptions();
    demo_options.addOption(bool, "hot", hot_demo);
    demo_options.addOption([]const u8, "zig_exe", b.graph.zig_exe);
    // 演示的界面代码是单独的模块：程序和插件都导入它，两边的类型名一样（形状散列里有类型名）
    const demo_panel_mod = b.createModule(.{ .root_source_file = b.path("tools/ui-demo/panel.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "ui", .module = ui }, .{ .name = "kit", .module = kit } } });
    const demo_imports: []const std.Build.Module.Import = &.{ .{ .name = "platform", .module = platform }, .{ .name = "gpu", .module = gpu }, .{ .name = "text", .module = text }, .{ .name = "gfx2d", .module = gfx2d }, .{ .name = "ui", .module = ui }, .{ .name = "kit", .module = kit }, .{ .name = "core", .module = core }, .{ .name = "hot", .module = hot }, .{ .name = "panel", .module = demo_panel_mod }, .{ .name = "build_options", .module = demo_options.createModule() } };
    const demo_plugin_imports: []const std.Build.Module.Import = &.{ .{ .name = "kit", .module = kit }, .{ .name = "hot", .module = hot }, .{ .name = "panel", .module = demo_panel_mod } };
    const ui_demo = b.addExecutable(.{ .name = "ui-demo", .root_module = b.createModule(.{ .root_source_file = b.path("tools/ui-demo/main.zig"), .target = target, .optimize = optimize, .imports = demo_imports }), .use_llvm = !self_hosted, .use_lld = !self_hosted });
    const run_ui_demo = b.addRunArtifact(ui_demo);
    run_ui_demo.addPassthruArgs();
    run_ui_demo.setCwd(b.path("."));
    b.step("run-ui-demo", "界面演示（Z6 验收；-- --capture x.bmp / --theme tools/ui-demo/theme.jsonc；-Dhot=true 开热重载）").dependOn(&run_ui_demo.step);
    // 演示的界面代码编成 DLL（热重载时演示在后台跑 `zig build hot-ui-demo --watch -fincremental`）
    const demo_panel = b.addLibrary(.{ .name = "ui-demo-panel", .linkage = .dynamic, .root_module = b.createModule(.{ .root_source_file = b.path("tools/ui-demo/plugin.zig"), .target = target, .optimize = optimize, .imports = demo_plugin_imports }), .use_llvm = !self_hosted, .use_lld = !self_hosted });
    // 插件每次编成功后打印一行 `zw-hot-ready <DLL 路径>`，宿主的后台构建认出来换库。用系统的 cmd 而不是自己编的小程序：
    // 实测自己编的 exe 每次起进程 200～370 ms（刚编出的程序要被扫描）
    const notify_demo_panel = b.addSystemCommand(&.{ "cmd.exe", "/c", "echo", "zw-hot-ready" });
    notify_demo_panel.addArtifactArg(demo_panel);
    b.step("hot-ui-demo", "编演示的界面插件并通知宿主（由 run-ui-demo -Dhot=true 在后台带 --watch -fincremental 跑）").dependOn(&notify_demo_panel.step);

    // ─── tools/gen/schemas.zig：资源文件的 JSON Schema（生成结果进仓库 docs/schemas，类型改了手动跑） ───
    const gen_schemas = b.addExecutable(.{ .name = "gen-schemas", .root_module = b.createModule(.{ .root_source_file = b.path("tools/gen/schemas.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "kit", .module = kit }} }), .use_llvm = !self_hosted, .use_lld = !self_hosted });
    const run_gen_schemas = b.addRunArtifact(gen_schemas);
    run_gen_schemas.setCwd(b.path("."));
    b.step("gen-schemas", "从类型重新生成 docs/schemas 里的 JSON Schema（主题……）").dependOn(&run_gen_schemas.step);

    const bench_ui = b.addExecutable(.{ .name = "bench-ui", .root_module = b.createModule(.{ .root_source_file = b.path("tools/bench/ui_build.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "ui", .module = ui }, .{ .name = "kit", .module = kit }, .{ .name = "gfx2d", .module = gfx2d } } }), .use_llvm = !self_hosted, .use_lld = !self_hosted });
    const run_bench_ui = b.addRunArtifact(bench_ui);
    run_bench_ui.addPassthruArgs();
    b.step("bench-ui", "界面基准（配 -Doptimize=ReleaseFast；-- --check 按 plan §2 的指标做回归，超了退出码 1）").dependOn(&run_bench_ui.step);

    const bench_layout = b.addExecutable(.{ .name = "bench-layout", .root_module = b.createModule(.{ .root_source_file = b.path("tools/bench/layout.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "ui", .module = ui }} }), .use_llvm = !self_hosted, .use_lld = !self_hosted });
    b.step("bench-layout", "排版基准（1000 / 1 万个节点冷缓存排一遍；配 -Doptimize=ReleaseFast）").dependOn(&b.addRunArtifact(bench_layout).step);

    const canvas_demo = b.addExecutable(.{ .name = "canvas-demo", .root_module = b.createModule(.{ .root_source_file = b.path("tools/canvas-demo/main.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "platform", .module = platform }, .{ .name = "gpu", .module = gpu }, .{ .name = "text", .module = text }, .{ .name = "gfx2d", .module = gfx2d }, .{ .name = "math", .module = math } } }), .use_llvm = !self_hosted, .use_lld = !self_hosted });
    const run_canvas_demo = b.addRunArtifact(canvas_demo);
    run_canvas_demo.addPassthruArgs();
    run_canvas_demo.setCwd(b.path("."));
    b.step("run-canvas-demo", "二维画布演示（Z5 验收；-- --capture x.bmp / --bench）").dependOn(&run_canvas_demo.step);

    // ─── tools/gen/vk：vk.xml → src/gpu/vulkan/vk.zig（生成结果进仓库，换 vk.xml 或改扩展清单后手动跑） ───
    const gen_vk_module = b.createModule(.{ .root_source_file = b.path("tools/gen/vk/main.zig"), .target = target, .optimize = optimize });
    const gen_vk = b.addExecutable(.{ .name = "gen-vk", .root_module = gen_vk_module, .use_llvm = !self_hosted, .use_lld = !self_hosted });
    const run_gen_vk = b.addRunArtifact(gen_vk);
    // 在仓库根目录跑，参数写相对路径（0.17.1 没有 b.pathFromRoot）
    run_gen_vk.setCwd(b.path("."));
    run_gen_vk.addArgs(&.{ "third_party/vulkan/vk.xml", "src/gpu/vulkan/vk.zig" });
    b.step("gen-vk", "从 third_party/vulkan/vk.xml 重新生成 src/gpu/vulkan/vk.zig").dependOn(&run_gen_vk.step);
    const run_gen_tests = b.addRunArtifact(b.addTest(.{ .root_module = gen_vk_module, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_gen_tests.step);
    check(b, check_step, gen_vk_module);

    // ─── physics：Jolt 的 Zig 移植（docs/design/physics.md），纯 Zig，走自带后端、可以增量编译 ───
    const physics = b.createModule(.{ .root_source_file = b.path("src/physics/root.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "math", .module = math }, .{ .name = "core", .module = core } } });
    const run_physics_tests = b.addRunArtifact(b.addTest(.{ .root_module = physics, .filters = test_filters, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_physics_tests.step);
    b.step("test-physics", "只跑物理的测试").dependOn(&run_physics_tests.step);
    check(b, check_step, physics);

    // 步进的基准（8000 个方块堆倒塌）
    const physics_bench = b.addExecutable(.{
        .name = "physics-bench",
        .root_module = b.createModule(.{ .root_source_file = b.path("src/physics/bench.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "physics", .module = physics }, .{ .name = "core", .module = core } } }),
        .use_llvm = !self_hosted,
        .use_lld = !self_hosted,
    });
    const run_physics_bench = b.addRunArtifact(physics_bench);
    run_physics_bench.addPassthruArgs();
    b.step("bench-physics", "物理步进的基准（加 -Doptimize=ReleaseFast；-- <物体数> <工作线程数> 只跑一种）").dependOn(&run_physics_bench.step);

    // ─── manifold：Manifold（网格布尔运算）的 Zig 移植（docs/design/manifold.md），纯 Zig ───
    const manifold = b.createModule(.{ .root_source_file = b.path("src/manifold/root.zig"), .target = target, .optimize = optimize });
    const run_manifold_tests = b.addRunArtifact(b.addTest(.{ .root_module = manifold, .filters = test_filters, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_manifold_tests.step);
    b.step("test-manifold", "只跑 Manifold 的测试").dependOn(&run_manifold_tests.step);
    check(b, check_step, manifold);

    // 基准（七个典型用例；用 C 的 malloc，和当时比过的 C++ 版一样）
    const manifold_bench = b.addExecutable(.{
        .name = "manifold-bench",
        .root_module = b.createModule(.{ .root_source_file = b.path("src/manifold/bench.zig"), .target = target, .optimize = optimize, .link_libc = true, .imports = &.{.{ .name = "manifold", .module = manifold }} }),
        .use_llvm = !self_hosted,
        .use_lld = !self_hosted,
    });
    const run_manifold_bench = b.addRunArtifact(manifold_bench);
    run_manifold_bench.addPassthruArgs();
    b.step("bench-manifold", "Manifold 的基准（加 -Doptimize=ReleaseFast；-- <名字里的一段> 只跑匹配的）").dependOn(&run_manifold_bench.step);

    // ─── navigation：recastnavigation 的 Zig 移植（docs/design/navigation.md），纯 Zig ───
    const navigation = b.createModule(.{ .root_source_file = b.path("src/navigation/root.zig"), .target = target, .optimize = optimize });
    const run_navigation_tests = b.addRunArtifact(b.addTest(.{ .root_module = navigation, .filters = test_filters, .use_llvm = !self_hosted, .use_lld = !self_hosted }));
    test_step.dependOn(&run_navigation_tests.step);
    b.step("test-navigation", "只跑导航的测试").dependOn(&run_navigation_tests.step);
    check(b, check_step, navigation);

    // ─── navigation-oracle：C++ 版 recastnavigation + C 包装，和移植版对照（compare.zig），移植完成后删 ───
    const nav_oracle = b.createModule(.{ .root_source_file = b.path("src/navigation/oracle/compare.zig"), .target = target, .optimize = optimize, .link_libcpp = true, .imports = &.{.{ .name = "navigation", .module = navigation }} });
    recast_build.configure(b, nav_oracle);
    nav_oracle.addCSourceFile(.{ .file = b.path("src/navigation/oracle/recast.cpp"), .flags = recast_build.cxx_flags });
    nav_oracle.linkLibrary(recast_build.library(b, target));
    for ([_][]const u8{ "dungeon", "nav_test", "undulating" }) |name| {
        nav_oracle.addAnonymousImport(b.fmt("{s}.obj", .{name}), .{ .root_source_file = b.path(b.fmt("third_party/recastnavigation/RecastDemo/Bin/Meshes/{s}.obj", .{name})) });
    }
    // 链接 C++ 的产物总走 LLVM + LLD（自带的 COFF 链接器链 libc++ 报 COMDAT 重复定义，见 environment.md）
    const run_nav_oracle_tests = b.addRunArtifact(b.addTest(.{ .root_module = nav_oracle, .filters = test_filters, .use_llvm = true, .use_lld = true }));
    b.step("test-navigation-oracle", "导航和 C++ 版 recastnavigation 的对照测试").dependOn(&run_nav_oracle_tests.step);

    // ─── 原型：SIMD 和 ECS 存储的实测（prototypes/simd-ecs） ───
    const ecs = b.addExecutable(.{
        .name = "simd-ecs",
        .root_module = b.createModule(.{ .root_source_file = b.path("prototypes/simd-ecs/main.zig"), .target = target, .optimize = optimize }),
        .use_llvm = !self_hosted,
        .use_lld = !self_hosted,
    });
    b.step("bench-ecs", "SIMD 和 ECS 存储的实测（加 -Doptimize=fast -Dcpu=x86_64_v3）").dependOn(&b.addRunArtifact(ecs).step);
}
