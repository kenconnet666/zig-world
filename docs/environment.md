# 这台机器和工具链（2026-11-30 核对）

## 硬件和系统

- CPU：Intel Xeon E5-2686 v4，18 核 36 线程，单核慢（编译吃并行，单线程的东西要当心）。
- 显卡：AMD Radeon RX 9070 GRE（RDNA 4，gfx1201），驱动 26.11.2，Vulkan 1.4：光线查询、加速结构、mesh shader、描述符索引、描述符缓冲、`VK_EXT_descriptor_heap`、shader_object、device_generated_commands、host_image_copy 都有；可调整大小的 BAR 开着。
- 屏：4K 120 Hz（量帧时间前在 AMD 软件里关 FreeSync，否则 FIFO_LATEST_READY 的节奏会掉到约 12 ms）。
- 系统：Windows 11 Pro。
- 详细的踩坑记录（任务着色器让 GPU 挂起、没有 MAILBOX 呈现模式等）见 `C:\code\world_engine\docs\environment.md`，用到时搬过来。

## Zig

| 工具 | 位置 / 版本 | 说明 |
|---|---|---|
| Zig 0.17.1 | `%LOCALAPPDATA%\zig\0.17.1\zig.exe` | 本仓库锁定的版本（`build.zig.zon` 的 `minimum_zig_version`）；标准库源码在同目录 `lib\` |
| Zig 0.18.0-dev | `%LOCALAPPDATA%\zig\0.18.0-dev.1311+3a0e028c5`、`…1339+1ca205940` | 只做对比测试，不用于本仓库 |
| ZLS 0.17.0 | `%LOCALAPPDATA%\zls\0.17.0\zls.exe` | 和 Zig 0.17.1 配套；mat 和 my-lsp 按主次版本自动选它。zls 不执行编译期代码：`@Struct` 造出来的类型（如组件的 `PropsOf`）推不出，类型提示显示 `(unknown type)`（2026-11-30 用 0.17.0 和 0.18-dev 都试过） |
| ZLS 0.18.0-dev.71 | `%LOCALAPPDATA%\zls\0.18.0-dev.71+37a0d598\zls.exe` | 要求 Zig ≥ 0.18.0-dev.1260，只配 0.18 测试版 |
| Zig 和 ZLS 源码 | `C:\code\refs\zig`、`C:\code\refs\zls` | 2026-11-30 克隆（主线） |
| IDE | IntelliJ + ZigBrains（`.idea/`，不进仓库） | |
| 调试 | mat 的 `debug_start`（CodeLLDB）：`zig: "build-exe 文件"` 或 `"test 文件"`，它用 LLVM 后端编；走本仓库的步骤时加 `-Dllvm` | 自带后端在 Windows 上不写调试信息（连 Zig 自己的栈回溯都是 `???`） |

## Zig 0.17.1 在 Windows 上的坑

- **安装步骤很慢**：增量链接器给 exe 预留空间（hello world 也有 27 MB），安装步骤用 1 KB 缓冲复制（`std.Io.Dir.updateFile`，Windows 没有快速复制路径），每次多 2 秒左右。开发时**不走安装步骤**：用 `zig build run`（从缓存目录运行）或只依赖编译步骤的自定义步骤。
- **自带后端在 Windows 上不是默认**：调试构建要显式写 `.use_llvm = false, .use_lld = false` 才能用增量编译。
- **增量编译实测**：`zig build <只编译的步骤> -fincremental --watch`，改一个函数保存到编完 170～230 ms（3.2 万行的测试工程）。
- 0.17 的变化（写代码时注意）：`@typeInfo(T).@"struct"` 是 `field_names` / `field_types` / `field_attrs` 三个数组；造类型用 `@Struct(...)`；`std.lang.Optimize` 的成员是小写（`.debug`、`.fast`）；`main` 可以收 `std.process.Init`（带 `gpa`、`io`）；计时用 `std.Io.Clock.awake.now(io)`；没有 `usingnamespace`；`@cImport` 移除了（C 头文件用外部的 translate-c 包或手写声明）。

## 字体（用户定：只用系统字体，做好回退链；2026-11-30 核对过下面的文件都在 `C:\Windows\Fonts`）

按字逐个查 cmap，前面的字体没有这个字就往后找：

| 用途 | 回退链 |
|---|---|
| 界面文字 | Segoe UI Variable（`SegUIVar.ttf`，西文，可变字重）→ 微软雅黑（`msyh.ttc`，中文；粗 `msyhbd.ttc`、细 `msyhl.ttc`）→ 等线（`Deng*.ttf`）→ 宋体-ExtB / SimSun-ExtG（`simsunb.ttf`、`SimsunExtG.ttf`，罕用汉字扩展 B～G 区）→ Segoe UI Symbol（`seguisym.ttf`）→ Segoe UI Emoji（`seguiemj.ttf`，彩色表情）→ Yu Gothic（日文）→ Malgun Gothic（韩文）→ Nirmala UI（印度文字）→ Ebrima |
| 等宽（代码、日志） | Consolas（`consola.ttf`）→ 微软雅黑（中文按两格宽）→ Segoe UI Symbol |

Cascadia Mono / Code 没装到系统（只在 Windows Terminal 的包里，路径带版本号），不用。系统字体的许可只允许在 Windows 上用，不进仓库。

## 图形和着色器

| 工具 | 位置 / 版本 | 说明 |
|---|---|---|
| Vulkan SDK | `C:\VulkanSDK\1.4.363.1` | 验证层登记在 HKLM；`share\vulkan\registry\vk.xml` 是生成绑定的输入；`VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation` 开验证层 |
| Slang 2026.22.1 | `C:\code\tools\slang\bin`（`slangc.exe`、`slang.dll`、`slang-glslang.dll`） | 进程内用时要告诉它下游编译器的目录，否则不优化 |
| AMD Radeon GPU Analyzer | `C:\code\tools\rga\rga.exe` | 看着色器的寄存器占用（`-c gfx1201`） |
