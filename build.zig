//! 构建脚本。开发构建用自带后端（增量编译要它），发布构建走 LLVM；开发时用 `zig build <步骤> -fincremental --watch`，
//! 不走安装步骤（Windows 上安装步骤复制 exe 很慢，见 docs/environment.md）。
const std = @import("std");
const Module = std.Build.Module;
const Import = Module.Import;

/// Slang 源码 → SPIR-V（一个文件里的所有入口编进同一个模块，入口名保留）
fn compileShader(b: *std.Build, slangc: []const u8, source: []const u8) std.Build.LazyPath {
    const cmd = b.addSystemCommand(&.{slangc});
    cmd.addFileArg(b.path(source));
    // 41012：用到导数、贴图查询等能力时 Slang 自动升 profile 的提示（本机都支持），关掉免得每次构建刷屏
    cmd.addArgs(&.{ "-target", "spirv", "-profile", "spirv_1_6", "-fvk-use-entrypoint-name", "-warnings-disable", "41012", "-o" });
    return cmd.addOutputFileArg(b.fmt("{s}.spv", .{std.Io.Dir.path.stem(source)}));
}

/// 每个模块、程序都要的那几步（建模块、测试、check、运行步骤）收在一起，下面只写各自不同的
const Build = struct {
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    /// 调试构建用自带后端（-Dllvm 时也走 LLVM：要调试器时用，自带后端在 Windows 上不写调试信息）
    self_hosted: bool,
    test_filters: []const []const u8,
    test_step: *std.Build.Step,
    check_step: *std.Build.Step,

    fn module(c: Build, path: []const u8, imports: []const Import) *Module {
        return c.b.createModule(.{ .root_source_file = c.b.path(path), .target = c.target, .optimize = c.optimize, .imports = imports });
    }

    /// 测试用自己的 test runner（tools/test_runner.zig：直接运行测试程序时支持 --test-filter= 在运行时挑测试）
    fn testOf(c: Build, m: *Module) *std.Build.Step.Run {
        return c.b.addRunArtifact(c.b.addTest(.{
            .root_module = m,
            .filters = c.test_filters,
            .test_runner = .{ .path = c.b.path("tools/test_runner.zig"), .mode = .server },
            .use_llvm = !c.self_hosted,
            .use_lld = !c.self_hosted,
        }));
    }

    /// 只编译、不运行的步骤 `build-<名字>`：IDE 调试时跑它加 --verbose 拿到编译命令，再换 LLVM 后端重编出带调试信息的程序
    /// （zig build 没有“只打印命令不执行”的开关，跑运行步骤会把程序跑一遍）
    fn compileStep(c: Build, name: []const u8, artifact: *std.Build.Step.Compile) *std.Build.Step {
        const step = c.b.step(c.b.fmt("build-{s}", .{name}), "只编译不运行（IDE 调试拿编译命令用）");
        step.dependOn(&artifact.step);
        return step;
    }

    /// 编好后打印一行 `zw-ready <产物路径>`：后台常驻的 `--watch` 构建（devtools.toolchain.build_watch）认出来。
    /// 热重载拿 DLL 换库，mat check 拿测试程序带过滤条件去跑（用系统的 cmd：自己编的小程序每次起进程 200～370 ms，cmd 40 ms）
    fn readyNotice(c: Build, artifact: *std.Build.Step.Compile) *std.Build.Step {
        const cmd = c.b.addSystemCommand(&.{ "cmd.exe", "/c", "echo", "zw-ready" });
        cmd.addArtifactArg(artifact);
        return &cmd.step;
    }

    /// 一个库模块：`zig build test` 跑它的测试，`test-<name>` 只跑它的，`build-test-<name>` 只编译它的测试（编好打印 zw-ready 和测试程序路径），`check` 编它
    fn lib(c: Build, name: []const u8, path: []const u8, imports: []const Import, desc: []const u8) struct { module: *Module, tests: *std.Build.Step.Run, step: *std.Build.Step } {
        const m = c.module(path, imports);
        const tests = c.testOf(m);
        c.compileStep(c.b.fmt("test-{s}", .{name}), tests.producer.?).dependOn(c.readyNotice(tests.producer.?));
        c.test_step.dependOn(&tests.step);
        const step = c.b.step(c.b.fmt("test-{s}", .{name}), desc);
        step.dependOn(&tests.step);
        c.check_step.dependOn(&c.b.addTest(.{ .root_module = m, .use_llvm = false, .use_lld = false }).step);
        return .{ .module = m, .tests = tests, .step = step };
    }

    fn exe(c: Build, name: []const u8, m: *Module) *std.Build.Step.Compile {
        return c.b.addExecutable(.{ .name = name, .root_module = m, .use_llvm = !c.self_hosted, .use_lld = !c.self_hosted });
    }

    /// 运行程序的步骤（`--` 之后的参数传给程序；cwd_root：在仓库根目录跑，程序按相对路径读仓库里的文件）。
    /// 另有只编译的 `build-<步骤名去掉 run->`（run-ide → build-ide）
    fn run(c: Build, step: []const u8, artifact: *std.Build.Step.Compile, desc: []const u8, opts: struct { cwd_root: bool = false }) *std.Build.Step.Run {
        _ = c.compileStep(if (std.mem.startsWith(u8, step, "run-")) step["run-".len..] else step, artifact);
        const r = c.b.addRunArtifact(artifact);
        r.addPassthruArgs();
        if (opts.cwd_root) r.setCwd(c.b.path("."));
        c.b.step(step, desc).dependOn(&r.step);
        return r;
    }
};

fn imp(name: []const u8, m: *Module) Import {
    return .{ .name = name, .module = m };
}

/// RecastDemo 的三个演示网格（`@embedFile("dungeon.obj")` 这样用；导航的回归快照和基准用）
fn addNavDemoMeshes(b: *std.Build, m: *Module) void {
    for ([_][]const u8{ "dungeon", "nav_test", "undulating" }) |name| {
        m.addAnonymousImport(b.fmt("{s}.obj", .{name}), .{ .root_source_file = b.path(b.fmt("third_party/recastnavigation/RecastDemo/Bin/Meshes/{s}.obj", .{name})) });
    }
}

pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{});
    const force_llvm = b.option(bool, "llvm", "调试构建也用 LLVM 后端（要调试器时用）") orelse false;
    const c: Build = .{
        .b = b,
        .target = b.standardTargetOptions(.{}),
        .optimize = optimize,
        .self_hosted = optimize == .debug and !force_llvm,
        // -Dtest-filter=名字里的一段：只跑名字包含它的测试（可以给多个）
        .test_filters = b.option([]const []const u8, "test-filter", "只跑名字包含这段文字的测试") orelse &.{},
        .test_step = b.step("test", "跑全部测试"),
        // check：只编译不出二进制（没人要产物时编译步骤自动加 -fno-emit-bin），最快。ZLS 看到这个步骤就在保存时跑它，
        // 编译错误直接作为语言服务器诊断报出来；mat check 默认也跑它
        .check_step = b.step("check", "只编译纯 Zig 模块的测试，不出二进制、不运行（ZLS 保存时构建用）"),
    };

    // ─── platform：窗口、输入、输入法、剪贴板、系统设置（现在只有 Windows） ───
    const platform = c.lib("platform", "src/platform/root.zig", &.{}, "只跑平台层的测试").module;
    for ([_][]const u8{ "user32", "gdi32", "imm32", "dwmapi", "advapi32", "shell32", "ole32", "comdlg32", "oleaut32", "uiautomationcore", "dwrite" }) |l| platform.linkSystemLibrary(l, .{});
    _ = c.run("run-window-log", c.exe("window-log", c.module("tools/demos/window_log.zig", &.{imp("platform", platform)})), "开一个窗口、把事件打到控制台（平台层手动验收；`-- --borderless` 开无边框窗口）", .{});

    // ─── core：核心包（句柄池、分配器、jsonc 和按类型读写、任务、math、kernel、hot；用户 2026-12-02 定合成一个包） ───
    // devtools：开发工具的底层库（热重载的后台构建也在这里，所以在 core 前面）
    const devtools = c.lib("devtools", "src/devtools/root.zig", &.{imp("platform", platform)}, "只跑开发工具底层库的测试（消息传输、终端真起 cmd、PDB 修补、调试构建的命令改写、编译错误、后台构建分轮）").module;
    const core_lib = c.lib("core", "src/core/root.zig", &.{ imp("platform", platform), imp("devtools", devtools) }, "只跑核心包的测试（句柄池、分配器、jsonc、任务、math、kernel、hot，含两版插件来回换 1000 次）");
    const core = core_lib.module;
    // 热重载的验收测试：两版状态布局不同的测试插件来回换 1000 次（插件 DLL 由这里编好，路径从构建选项传进去）
    const hot_test_shared = c.module("src/core/hot/testdata/shared.zig", &.{});
    const hot_test_paths = b.addOptions();
    for ([_][]const u8{ "plugin_a", "plugin_b" }) |name| {
        const plugin = b.addLibrary(.{ .name = b.fmt("hot-test-{s}", .{name}), .linkage = .dynamic, .root_module = c.module(b.fmt("src/core/hot/testdata/{s}.zig", .{name}), &.{ imp("core", core), imp("hot_test_shared", hot_test_shared) }), .use_llvm = !c.self_hosted, .use_lld = !c.self_hosted });
        hot_test_paths.addOptionPath(name, plugin.getEmittedBin());
    }
    const hot_swap = c.testOf(c.module("src/core/hot/tests.zig", &.{ imp("core", core), imp("hot_test_shared", hot_test_shared), imp("hot_test_paths", hot_test_paths.createModule()) }));
    c.test_step.dependOn(&hot_swap.step);
    core_lib.step.dependOn(&hot_swap.step);

    const text_lib = c.lib("text", "src/text/root.zig", &.{}, "只跑文字的测试（字体解析与字素分段）");
    // 用例字体按仓库根目录的相对路径读（third_party/harfbuzz-shape-tests）
    text_lib.tests.setCwd(b.path("."));
    const text = text_lib.module;
    _ = c.run("test-shape", c.exe("test-shape", c.module("tools/test_shape.zig", &.{imp("text", text)})), "整形验收：逐条跑 HarfBuzz 的 7126 条用例（-- --group in-house / --filter 字体名 / --failures 文件 / --show N）", .{ .cwd_root = true });
    _ = c.run("bench-shape", c.exe("bench-shape", c.module("tools/bench/shape.zig", &.{imp("text", text)})), "整形基准：和 harfrust 的 benches/shaping.rs 同样的字体和文本（配 -Doptimize=ReleaseFast）", .{ .cwd_root = true });
    _ = c.run("test-segment", c.exe("test-segment", c.module("tools/test_segment.zig", &.{imp("text", text)})), "双向和换行验收：逐条跑 Unicode 的 BidiTest / BidiCharacterTest / LineBreakTest（-- --show N）", .{ .cwd_root = true });

    // ─── gpu：图形接口层（现在只有 Vulkan 1.4） ───
    const gpu = c.lib("gpu", "src/gpu/root.zig", &.{ imp("platform", platform), imp("core", core) }, "只跑图形层的测试").module;
    // 着色器：Slang 是外部工具（用户定，二进制不进仓库，位置见 docs/environment.md），构建时编成 SPIR-V 再 @embedFile
    const slangc = b.option([]const u8, "slangc", "slangc.exe 的路径") orelse "C:\\code\\tools\\slang\\bin\\slangc.exe";
    const vk_triangle = c.module("tools/demos/vk_triangle.zig", &.{ imp("platform", platform), imp("gpu", gpu) });
    vk_triangle.addAnonymousImport("triangle.spv", .{ .root_source_file = compileShader(b, slangc, "tools/demos/vk_triangle.slang") });
    _ = c.run("run-vk-triangle", c.exe("vk-triangle", vk_triangle), "清屏 + 三角形并量帧（Z3 验收；-- --fullscreen --immediate --seconds N）", .{});


    // ─── ui：界面内核；kit：组件库 ───
    // ui 包含二维画布和它的 Vulkan 渲染（ui/gfx2d；用户 2026-12-02 定合成一个包）
    const ui_lib = c.lib("ui", "src/ui/root.zig", &.{ imp("gpu", gpu), imp("text", text), imp("core", core), imp("platform", platform) }, "只跑界面包的测试（界面内核和二维画布）");
    ui_lib.module.addAnonymousImport("canvas.spv", .{ .root_source_file = compileShader(b, slangc, "src/ui/gfx2d/canvas.slang") });
    // 排版对照用例按仓库根目录的相对路径读（third_party/taffy/fixtures）
    ui_lib.tests.setCwd(b.path("."));
    const ui = ui_lib.module;
    _ = c.run("run-canvas-demo", c.exe("canvas-demo", c.module("tools/demos/canvas.zig", &.{ imp("platform", platform), imp("gpu", gpu), imp("text", text), imp("ui", ui), imp("core", core) })), "二维画布演示（Z5 验收；-- --capture x.bmp / --bench）", .{ .cwd_root = true });
    const kit = c.lib("kit", "src/kit/root.zig", &.{ imp("ui", ui), imp("core", core) }, "只跑组件库的测试").module;
    // render：编辑器够用的三维渲染（网格、线、地面网格、ID 拾取、相机），画到离屏图交给 Viewport（docs/design/mech.md 的 M0）
    const render_lib = c.lib("render", "src/render/root.zig", &.{ imp("gpu", gpu), imp("core", core) }, "只跑三维渲染的测试（相机、真显卡上画立方体和拾取）");
    render_lib.module.addAnonymousImport("scene.spv", .{ .root_source_file = compileShader(b, slangc, "src/render/scene.slang") });
    const render = render_lib.module;
    // 桌面宿主：窗口、Vulkan、字体、输入映射、读屏、热重载循环、三维渲染服务（文档站和 IDE 共用）
    const host = c.lib("host", "src/host/root.zig", &.{ imp("platform", platform), imp("gpu", gpu), imp("text", text), imp("ui", ui), imp("kit", kit), imp("core", core), imp("render", render) }, "只跑桌面宿主的测试（输入映射）").module;
    // IDE 核心：贡献点登记表和工作台外壳（只依赖 core、ui、kit，docs/design/ide.md）
    // JetBrains 主题包（third_party/rider-theme-pack）的目录：界面主题和配色方案编进程序
    const rider_themes = c.module("third_party/rider-theme-pack/catalog.zig", &.{});
    const ide = c.lib("ide", "src/ide/root.zig", &.{ imp("ui", ui), imp("kit", kit), imp("core", core), imp("rider_themes", rider_themes) }, "只跑 IDE 核心的测试").module;
    // devtools：开发工具的底层库（子进程 + Content-Length 分帧的 rpc、伪终端 term、Zig 工具链封装 toolchain），
    // IDE 插件和 agent 共用、不依赖界面（用户 2026-12-05 定整理：插件目录只留插件）
    // 插件（src/plugins，docs/design/ide.md）。lsp：通用的 LSP 客户端（测试会接本机的 ZLS，没装就跳过）
    const lsp = c.lib("lsp", "src/plugins/lsp.zig", &.{ imp("devtools", devtools), imp("ide", ide), imp("core", core) }, "只跑 LSP 客户端的测试").module;
    const dap = c.lib("dap", "src/plugins/dap.zig", &.{ imp("devtools", devtools), imp("ide", ide), imp("core", core) }, "只跑 DAP 客户端的测试（接 CodeLLDB 真调一次）").module;
    // zig：Zig 语言插件（接 ZLS 的编辑器、问题 / 大纲 / 引用视图、改名和格式化、构建、接 CodeLLDB 调试）
    const zig_plugin = c.lib("zig-plugin", "src/plugins/zig/root.zig", &.{ imp("ui", ui), imp("kit", kit), imp("ide", ide), imp("devtools", devtools), imp("lsp", lsp), imp("dap", dap), imp("core", core) }, "只跑 Zig 插件的测试").module;
    // json：JSON / JSONC 的语言服务（按 $schema 校验、悬停、补全），IDE 的通用编辑器用
    const json_lib = c.lib("json", "src/plugins/json.zig", &.{ imp("kit", kit), imp("core", core) }, "只跑 JSON 语言服务的测试");
    // 示例文档和生成的 Schema 按仓库根目录的相对路径读（用 docs/mech.schema.json 检查 docs/examples/mech）
    json_lib.tests.setCwd(b.path("."));
    const json_service = json_lib.module;
    // physics：三维世界的几何和模拟（用户 2026-12-05 定合成一包）：刚体（Jolt 移植）、navigation（Recast / Detour 移植）、
    // csg（Manifold 移植）、multibody（装配的运动学和动力学）、cad（truck 移植的 B-rep 内核，用户 2026-12-05 定并进来）；
    // 设计见 docs/design/physics/、cad.md、mech.md。导航的回归快照和基准要 RecastDemo 的演示网格；STEP 读入的测试按仓库根目录读 docs/examples/step
    const physics_lib = c.lib("physics", "src/physics/root.zig", &.{imp("core", core)}, "只跑物理的测试（刚体、导航、网格布尔、多体、B-rep）");
    physics_lib.tests.setCwd(b.path("."));
    const physics = physics_lib.module;
    addNavDemoMeshes(b, physics);
    // mech：机械设计插件（.mech 文档的编辑器：建模、三维视图、草图、装配和运动算例；docs/design/mech.md）
    const mech_lib = c.lib("mech-plugin", "src/plugins/mech/root.zig", &.{ imp("ui", ui), imp("kit", kit), imp("ide", ide), imp("core", core), imp("render", render), imp("physics", physics) }, "只跑机械设计插件的测试");
    // 示例文档按仓库根目录的相对路径读（docs/examples/mech）
    mech_lib.tests.setCwd(b.path("."));
    const mech_plugin = mech_lib.module;
    // git：Git 插件（提交日志和提交图、分支、提交 / 推送 / 更新，调 git 命令行）
    const git_plugin = c.lib("git-plugin", "src/plugins/git/root.zig", &.{ imp("ui", ui), imp("kit", kit), imp("ide", ide), imp("devtools", devtools), imp("core", core) }, "只跑 Git 插件的测试").module;
    // agent：mat 用 Zig 重写的工具库（docs/design/agent.md），mat.exe 和 IDE 的 agent 插件共用
    const agent = c.lib("agent", "src/agent/root.zig", &.{ imp("devtools", devtools), imp("platform", platform), imp("lsp", lsp), imp("dap", dap) }, "只跑 agent 工具库的测试").module;
    // mat.exe：给 Claude Code 的 stdio MCP 服务（launch / install / serve / tools / 直接调一次）
    const mat_exe = c.exe("mat", c.module("tools/mat.zig", &.{imp("agent", agent)}));
    _ = c.run("run-mat", mat_exe, "mat（Zig 版 my-agent-tools）：-- tools 列工具，-- <工具> '<JSON>' 调一次，-- install 发布", .{ .cwd_root = true });
    // 发布用的 mat.exe 要快、不带调试检查：ReleaseFast + LLVM，装到 zig-out/bin（`zig build mat-release`）
    const mat_release = b.addExecutable(.{ .name = "mat", .root_module = b.createModule(.{ .root_source_file = b.path("tools/mat.zig"), .target = c.target, .optimize = .ReleaseFast, .imports = &.{imp("agent", agent)} }) });
    b.step("mat-release", "编发布用的 mat.exe（ReleaseFast，装到 zig-out/bin）").dependOn(&b.addInstallArtifact(mat_release, .{}).step);
    // 热重载（-Dhot=true）：文档站和 IDE 共用。界面代码编成 DLL，宿主在后台跑 `zig build hot-<程序> --watch -fincremental`，
    // 改了源码自动换库（docs/design/hot.md）。插件每次编成功后打印一行 `zw-ready <DLL 路径>`（readyNotice），宿主的后台构建认出来换库
    const hot = b.option(bool, "hot", "开热重载（文档站、IDE）：界面代码编成 DLL，改了源码自动换库") orelse false;
    const hot_options = b.addOptions();
    hot_options.addOption(bool, "hot", hot);
    hot_options.addOption([]const u8, "zig_exe", b.graph.zig_exe);
    // 后台构建的参数：平时增量编译；-Dllvm 时插件也走 LLVM（有调试信息、出错时有栈，慢、不支持增量）
    hot_options.addOption([]const []const u8, "hot_args", if (force_llvm) &.{"-Dllvm"} else &.{"-fincremental"});
    const hot_options_module = hot_options.createModule();

    // IDE 程序：桌面宿主 + IDE 核心 + 编译期插件表（tools/ide）；在仓库根目录跑，资源管理器列工作目录。
    // 界面应用（app.zig 和它的插件表）是单独的模块：程序和热重载的 DLL 都导入它（两边的类型名一样，形状散列里有类型名）
    const ide_ui = c.module("tools/ide/app.zig", &.{ imp("ide", ide), imp("ui", ui), imp("kit", kit), imp("core", core), imp("platform", platform), imp("lsp", lsp), imp("dap", dap), imp("zig_plugin", zig_plugin), imp("devtools", devtools), imp("git_plugin", git_plugin), imp("json", json_service), imp("mech", mech_plugin), imp("render", render) });
    const ide_main = c.module("tools/ide/main.zig", &.{ imp("host", host), imp("ide_app", ide_ui), imp("build_options", hot_options_module) });
    _ = c.run("run-ide", c.exe("zig-world-ide", ide_main), "IDE（docs/design/ide.md；-- --capture x.bmp 截图退出；-Dhot=true 开热重载）", .{ .cwd_root = true });
    const ide_plugin = b.addLibrary(.{ .name = "zig-world-ide-app", .linkage = .dynamic, .root_module = c.module("tools/ide/plugin.zig", &.{ imp("core", core), imp("ide_app", ide_ui) }), .use_llvm = !c.self_hosted, .use_lld = !c.self_hosted });
    b.step("hot-ide", "编 IDE 的界面插件并通知宿主（由 run-ide -Dhot=true 在后台带 --watch -fincremental 跑）").dependOn(c.readyNotice(ide_plugin));
    // IDE 程序自己的测试（tools/ide 里的：agent.zig 的路径处理、会话）
    const ide_app_tests = c.testOf(ide_ui);
    c.test_step.dependOn(&ide_app_tests.step);
    b.step("test-ide-app", "只跑 IDE 程序（tools/ide）的测试").dependOn(&ide_app_tests.step);
    _ = c.run("gen-schemas", c.exe("gen-schemas", c.module("tools/gen/schemas.zig", &.{ imp("kit", kit), imp("mech", mech_plugin) })), "从类型重新生成 docs/ 里的 JSON Schema（主题、机械文档）", .{ .cwd_root = true });
    _ = c.run("bench-ui", c.exe("bench-ui", c.module("tools/bench/ui_build.zig", &.{ imp("ui", ui), imp("kit", kit), imp("platform", platform), imp("text", text), imp("core", core) })), "界面基准（配 -Doptimize=ReleaseFast；-- --check 按 plan §2 的指标做回归，超了退出码 1）", .{});
    _ = c.run("bench-layout", c.exe("bench-layout", c.module("tools/bench/layout.zig", &.{imp("ui", ui)})), "排版基准（1000 / 1 万个节点冷缓存排一遍；配 -Doptimize=ReleaseFast）", .{});

    // ─── 界面演示：界面代码是单独的模块，程序和热重载插件都导入它（两边的类型名一样，形状散列里有类型名） ───
    const demo_panel = c.module("tools/demos/ui/panel.zig", &.{ imp("ui", ui), imp("kit", kit), imp("core", core) });
    const demo_host = c.module("tools/demos/ui/main.zig", &.{ imp("host", host), imp("panel", demo_panel), imp("build_options", hot_options_module) });
    _ = c.run("run-ui-demo", c.exe("ui-demo", demo_host), "界面演示（Z6 验收；-- --capture x.bmp / --theme tools/demos/ui/theme.jsonc；-Dhot=true 开热重载）", .{ .cwd_root = true });
    // 演示的界面代码编成 DLL（热重载时演示在后台跑 `zig build hot-ui-demo --watch -fincremental`，通知方式同 IDE 的）
    const demo_plugin = b.addLibrary(.{ .name = "ui-demo-panel", .linkage = .dynamic, .root_module = c.module("tools/demos/ui/plugin.zig", &.{ imp("kit", kit), imp("core", core), imp("panel", demo_panel) }), .use_llvm = !c.self_hosted, .use_lld = !c.self_hosted });
    b.step("hot-ui-demo", "编演示的界面插件并通知宿主（由 run-ui-demo -Dhot=true 在后台带 --watch -fincremental 跑）").dependOn(c.readyNotice(demo_plugin));

    // ─── tools/gen/vk：vk.xml → src/gpu/vulkan/vk.zig（生成结果进仓库，换 vk.xml 或改扩展清单后手动跑） ───
    const gen_vk = c.lib("gen-vk", "tools/gen/vk/main.zig", &.{}, "只跑 Vulkan 绑定生成器的测试").module;
    // 在仓库根目录跑，参数写相对路径（0.17.1 没有 b.pathFromRoot）
    c.run("gen-vk", c.exe("gen-vk", gen_vk), "从 third_party/vulkan/vk.xml 重新生成 src/gpu/vulkan/vk.zig", .{ .cwd_root = true }).addArgs(&.{ "third_party/vulkan/vk.xml", "src/gpu/vulkan/vk.zig" });
    // ─── tools/gen/icons：lucide 的 SVG → src/kit/base/lucide.zig（生成结果进仓库；版本跟 vue-tsx-pro 用的 @lucide/icons 一致） ───
    _ = c.run("gen-unicode", c.exe("gen-unicode", c.module("tools/gen/unicode.zig", &.{})), "从 UCD 重新生成扩展字素簇属性表", .{ .cwd_root = true });
    _ = c.run("gen-harfbuzz", c.exe("gen-harfbuzz", c.module("tools/gen/harfbuzz.zig", &.{})), "从 third_party/harfbuzz 的数据重新生成语言标签对照表和阿拉伯私用区对照表", .{ .cwd_root = true });

    const gen_icons = c.lib("gen-icons", "tools/gen/icons.zig", &.{}, "只跑图标生成器的测试").module;
    const lucide_dir = b.option([]const u8, "lucide", "lucide 仓库 icons 目录（默认 C:/code/refs/lucide-1.69.0/icons）") orelse "C:/code/refs/lucide-1.69.0/icons";
    c.run("gen-icons", c.exe("gen-icons", gen_icons), "从 lucide 的 SVG 重新生成 src/kit/base/lucide.zig", .{ .cwd_root = true }).addArgs(&.{ lucide_dir, "src/kit/base/lucide.zig" });

    // ─── physics（定义在 mech 插件前面）的基准 ───
    // 基准（tools/bench）：物理是 8000 个方块堆倒塌；导航和布尔用 C 的 malloc，和当时比过的 C++ 版一样
    _ = c.run("bench-physics", c.exe("physics-bench", c.module("tools/bench/physics.zig", &.{ imp("physics", physics), imp("core", core) })), "物理步进的基准（加 -Doptimize=ReleaseFast；-- <物体数> <工作线程数> 只跑一种）", .{});
    const nav_bench = c.module("tools/bench/navigation.zig", &.{ imp("physics", physics), imp("core", core) });
    nav_bench.link_libc = true;
    _ = c.run("bench-navigation", c.exe("navigation-bench", nav_bench), "导航的基准（加 -Doptimize=ReleaseFast；-- <名字里的一段> 只跑匹配的）", .{});
    const manifold_bench = c.module("tools/bench/manifold.zig", &.{ imp("physics", physics), imp("core", core) });
    manifold_bench.link_libc = true;
    _ = c.run("bench-manifold", c.exe("manifold-bench", manifold_bench), "网格布尔（Manifold）的基准（加 -Doptimize=ReleaseFast；-- <名字里的一段> 只跑匹配的）", .{});

    // ─── tools/cli：zw 调试命令行（`zig build zw -- <组> <命令>`，在仓库根目录跑；设计见 docs/design/cli.md） ───
    const zw = c.lib("zw", "tools/cli/main.zig", &.{ imp("ui", ui), imp("kit", kit), imp("gpu", gpu), imp("text", text), imp("platform", platform), imp("core", core), imp("panel", demo_panel), imp("physics", physics) }, "只跑调试命令行的测试").module;
    _ = c.run("zw", c.exe("zw", zw), "调试命令行：zig build zw -- <组> <命令> [参数]（zig build zw 列出各组）", .{ .cwd_root = true });

    // ─── SIMD 和 ECS 存储的实测（tools/bench/simd_ecs.zig） ───
    _ = c.run("bench-ecs", c.exe("simd-ecs", c.module("tools/bench/simd_ecs.zig", &.{})), "SIMD 和 ECS 存储的实测（加 -Doptimize=fast -Dcpu=x86_64_v3）", .{});
}
