# 这台机器和工具链（2026-11-30 核对）

## 硬件和系统

- CPU：Intel Xeon E5-2686 v4，18 核 36 线程，单核慢（编译吃并行，单线程的东西要当心）。
- 显卡：AMD Radeon RX 9070 GRE（RDNA 4，gfx1201），驱动 26.11.2，Vulkan 1.4：光线查询、加速结构、mesh shader、描述符索引、描述符缓冲、`VK_EXT_descriptor_heap`、shader_object、device_generated_commands、host_image_copy 都有；可调整大小的 BAR 开着。
- 屏：4K 120 Hz（量帧时间前在 AMD 软件里关 FreeSync，否则 FIFO_LATEST_READY 的节奏会掉到约 12 ms）。
- AMD Radeon Software 的覆盖层会注入开无边框（WS_POPUP）窗口的进程，它用的 libpng16 往我们的 stderr 打
  `libpng warning: iCCP: known incorrect sRGB profile`（平台层「无边框窗口」的测试、gfx2d 开实机窗口和交换链的测试会碰到，构建摘要里多一行 failed command）。
  和我们的代码无关，在 Radeon 设置里关掉覆盖层就没了（2026-12-01 查的：`tasklist /m libpng*` 只有 RadeonSoftware.exe、AMDRSSrcExt.exe）。
- 系统：Windows 11 Pro。
- 详细的踩坑记录（任务着色器让 GPU 挂起、没有 MAILBOX 呈现模式等）见 `C:\code\world_engine\docs\environment.md`，用到时搬过来。

## Zig

| 工具 | 位置 / 版本 | 说明 |
|---|---|---|
| **Zig 0.17.1+zw.N（我们的 fork）** | `%LOCALAPPDATA%\zig\0.17.1+zw.1\zig.exe`；源码 `C:\code\zig-fork-for-quarry` 分支 `zw-0.17`（基于 0.17.1 正式版，远端只有上游、不推） | 本仓库用的编译器（用户定 2026-12-06；`build.zig.zon` 的 `minimum_zig_version = "0.17.1+zw.1"`，「+zw.N」是构建元数据、不参与版本比较，官方 0.17.1 也认）。修了的：常驻编译器拿着 compiler_rt / crt 清单的锁让别的编译永远卡住、运行中的产物删不掉时构建失败、std 改名要 GENERIC_WRITE（运行中的 exe 改不了名）；自带链接器生成 `.reloc`（DLL 能装到任意基址，热重载可以先装新的）；弱外部符号的 value（不带 LLVM 的工具链编不出 compiler_rt）；**`--watch` 改了 build.zig / build.zig.zon 后卡死、再也不重编**（std 的 Windows 批量 I/O 用 APC，跨线程等不到：改成完成事件）。加的：重新配置时保留启动参数没变的编译服务器（改 build.zig 后 230 ms，原来冷编 17 秒）；**编译守护进程**（`maker.exe compile-daemon`，管道 `\\.\pipe\zig-compile-daemon-v1-<用户名>`，日志在全局缓存的 `zig-compile-daemon.log`）：`--watch` 下的编译服务器由它起、跨 `zig build` 进程活着，常驻构建被淘汰、被杀后重起接着用（实测 279 ms，冷编 17 秒）；不想用时设 `ZIG_NO_COMPILE_DAEMON`。构建：改 fork 时用 Debug、不带 LLVM 的编译器迭代（`zig build --prefix C:\code\zig-fork-deps\stage-dev -Denable-llvm=false -Duse-llvm=false -Dno-lib "-Dversion-string=0.17.1+zw.1"`，约 2 分钟，`stage-dev\lib` 联接到 fork 的 `lib`）；一个目标做完才编带 LLVM 的正式版（devkit 在 `C:\code\zig-fork-deps`，`--search-prefix <devkit> -Dtarget=x86_64-windows-gnu -Dcpu=native -Doptimize=ReleaseFast -Dstrip -Duse-zig-libcxx -Denable-llvm -Dno-lib`，约 18 分钟），装进 `0.17.1+zw.N`（lib 用 robocopy 拷一份，不联接）。试 fork 的 lib 时用单独的全局缓存（`ZIG_GLOBAL_CACHE_DIR`），不和正在用的工具链共用 |
| Zig 0.17.1 | `%LOCALAPPDATA%\zig\0.17.1\zig.exe` | 官方版，fork 的基线；对照测试和个别测试（dap / lsp 的测试拿它编被调试的程序）还在用；标准库源码在同目录 `lib\` |
| Zig 0.18.0-dev | `%LOCALAPPDATA%\zig\0.18.0-dev.1311+3a0e028c5`、`…1339+1ca205940`、`…1452+1261d08ff` | 只做对比测试，不用于本仓库。2026-12-06 用 dev.1452 在工作树 `C:\code\zig-world-next`（分支 zig-next）试过：改 19 个文件的 `packed`→`bitpack`、24 处运算符优先级歧义加括号、png 的编译期表改具名类型、`std.json.Array` 变非托管、`Child.Term.success` 变常量后全部编过，机械插件测试全过。冷编 check 78 秒 / 0.17.1 79 秒，改一行 22 秒 / 22 秒，机械插件测试 298 秒 / 301 秒：**没有可测的收益**；我们在 Windows 上的痛点（自带链接器的 DLL 没有重定位、自带后端不写 PDB、`--watch` 在 Windows 上会漏事件）这一段都没动（`src/link/Coff.zig` 只有改名）。结论（自己定的）：留在 0.17.1，等 0.18.0 正式版、上面三件有一件修了再换 |
| ZLS 0.17.0 | `%LOCALAPPDATA%\zls\0.17.0\zls.exe` | 和 Zig 0.17.1 配套；mat 和 my-lsp 按主次版本自动选它。zls 不执行编译期代码：`@Struct` 造出来的类型（如组件的 `PropsOf`）推不出，类型提示显示 `(unknown type)`（2026-11-30 用 0.17.0 和 0.18-dev 都试过） |
| ZLS 0.18.0-dev.71 | `%LOCALAPPDATA%\zls\0.18.0-dev.71+37a0d598\zls.exe` | 要求 Zig ≥ 0.18.0-dev.1260，只配 0.18 测试版 |
| **Zig 0.17.1 源码** | `C:\code\refs\zig-0.17.1` | 官网源码包 `zig-0.17.1.tar.xz`（SHA-256 和 `ziglang.org/download/index.json` 一致，`lib/std` 和本机安装的逐字节相同）。查标准库、构建系统、编译器（`src/`）行为都以它为准，不凭印象 |
| **ZLS 0.17.0 源码** | `C:\code\refs\zls-0.17.0` | `C:\code\refs\zls` 的 worktree，检出标签 `0.17.0` |
| Zig 和 ZLS 主线源码 | `C:\code\refs\zig`、`C:\code\refs\zls` | 2026-11-30 克隆（0.18 开发版）。zig 是不带文件内容的部分克隆，检出旧版本要连 Codeberg；Codeberg 偶尔 504（服务器端，和账号无关），这时用官网源码包；GitHub 的 ziglang/zig 镜像停在迁移前，没有 0.17.x |
| IDE | IntelliJ + ZigBrains（`.idea/`，不进仓库）；源码在 `C:\code\refs\ZigBrains`（codeberg.org/FalsePattern/ZigBrains，2026-11-30 克隆） | 几种做法搬进了我们的工具：见下面两行 |
| 跑测试 | 一个模块：`zig build test-<模块>`（`test-physics`、`test-ui test-kit`……）；全部：`zig build test`。`-Dtest-filter=` 按**测试名**里的一段筛，测试名是中文的，写模块名几乎什么都不跑、还是通过（2026-12-01 踩过） | 只想跑某一条时才用 `-Dtest-filter=测试名里的字` |
| 保存时构建 | `zig build check`：只编译纯 Zig 模块的测试、不出二进制（约 3 秒）。ZLS 看到 `check` 步骤就在保存时跑它，编译错误作为语言服务器诊断报出来；mat `check` 默认也跑它 | 新加纯 Zig 模块时在 build.zig 里 `check(b, check_step, 模块)` |
| 调试 | mat 的 `debug_start`（CodeLLDB）：`zig: "build-exe 文件"`、`"test 文件"`，或本仓库的测试步骤 `"build test-physics"`（步骤没装出 exe 时，mat 拿 `--verbose` 打印的编译命令改 LLVM 后端重编一份来调，和 ZigBrains 调试测试的做法一样）；装 exe 的步骤加 `-Dllvm` | 自带后端在 Windows 上不写调试信息（连 Zig 自己的栈回溯都是 `???`） |

## Zig 0.17.1 在 Windows 上的坑

- **安装步骤很慢**：增量链接器给 exe 预留空间（hello world 也有 27 MB），安装步骤用 1 KB 缓冲复制（`std.Io.Dir.updateFile`，Windows 没有快速复制路径），每次多 2 秒左右。开发时**不走安装步骤**：用 `zig build run`（从缓存目录运行）或只依赖编译步骤的自定义步骤。
- **LLVM 后端写的 PDB 里返回 void 的函数 LLDB 认不出**（2026-11-30 查实）：`src/codegen/llvm.zig` 1718 行把 void 返回类型写成大小 0 的 `DIBasicType "void"`（LLVM 约定是 null），CodeView 里变成 T_NOTYPE，LLDB 的两种 PDB 读取器都因此建不出函数：栈帧名退成 `wWinMainCRTStartup`、没有参数和局部变量（经 sret 返回结构体的函数也算，占大多数）。mat 的 `debug_start` 启动前把 PDB 里这些返回类型改成 T_VOID（`my-agent-tools/src/debug/zig_pdb.rs`），用别的调试器时会碰到。
- **自带后端在 Windows 上不是默认**：调试构建要显式写 `.use_llvm = false, .use_lld = false` 才能用增量编译。
- **链接 C++ 的产物只能走 LLVM + LLD**（2026-11-30 用 Jolt 实测）：自带的 COFF 链接器链 libc++ 报 `multiple definitions of '.weak._Znwy...'`（COMDAT 重复），自带后端又不支持配 LLD。要在增量编译的程序里用 C++ 时把它编成单独的 DLL：已验证 LLVM + LLD 编的 C++ DLL（用了 libc++）配 `-femit-implib` 出导入库，自带后端 + 自带链接器的 Zig 程序能链接它并正常调用。物理已经移植成 Zig，不再有这个问题。
- 0.17 去掉了数组的 `**` 运算符：`.{0} ** n` 写成 `@as([n]T, @splat(0))`。
- `zig build check`、`test-zw` 不编译 zw 各命令的 `run`（懒分析：只有真调到的函数才分析），改了命令要实际跑一下这个命令才算编过。
- mat 的 `pwsh` 新开的后台会话里 PATH 没有 zig：命令里写全路径 `& "$env:LOCALAPPDATA\zig\0.17.1\zig.exe"`。
- **增量编译实测**：`zig build <只编译的步骤> -fincremental --watch`，改一个函数保存到编完 170～230 ms（3.2 万行的测试工程）。
- **`-fincremental` 只和 `--watch` 一起用**（2026-12-05 量，IDE 程序 `build-ide`）：不带 `--watch` 时它让缓存失效，每次从头编 77 秒
  （没改动也是）；不加它冷编 48 秒、没改动 2.2 秒；`--watch -fincremental` 第一次 80 秒、之后改一行 0.7 秒。
  所以一次性的构建、测试不加 `-fincremental`，要快速反复改就开一个常驻的 `--watch -fincremental`。
- **mat 的 check 默认就是常驻增量编译**（2026-12-05，用户要求）：`check`（`command: "build test-xxx"` 也一样）给每条命令留一个
  常驻的 `zig build … --watch -fincremental --summary all`（状态在 `.zig-cache/mat-watch/<命令>`，自己的缓存），第一次冷编，之后只增量重编、
  测试自己重跑；mat 热升级、重开会话后接上还活着的常驻进程。最多同时常驻 4 个（按最久没用的结束）。写 `watch: false` 跑一次性的。
  `build test-xxx [-Dtest-filter=…]` 另走一条路（2026-12-05，原来每种过滤条件一个常驻进程、换一次就冷编几分钟）：每个包只常驻
  `build build-test-xxx`（只编译、不带过滤、带全部测试，编好打印 `zw-ready <测试程序>`），mat 拿到测试程序后自己带
  `--test-filter=…` 直接跑（`tools/test_runner.zig` 支持运行时过滤，终端模式只报失败 / 跳过 / 泄漏 / 超过 3 秒的测试，
  最后一行 `zw-tests: …` 摘要）。换过滤条件不用重编；存盘后常驻进程只增量编译，不自动跑测试。
  要手动全停：结束 `.zig-cache\mat-watch\*\watch.pid` 里的进程树。
  改了 build.zig / build.zig.zon：官方 0.17 的 `--watch` 重新配置时会卡死（再也不重编、mat 接着交旧结果），所以那时 mat 重起常驻构建；
  fork 的编译器（`+zw`）修好了，常驻构建自己重新配置并接着用参数没变的编译服务器（`build-test-json` 230 ms，重起要冷编 17 秒），mat 不再重起。
- **常驻的 `--watch` 占着源码目录**（2026-12-05 搬 src/cad 时碰到）：它监视的目录不能改名，`git mv <目录>` 报 Permission denied
  （IDE 的 ZLS 也可能占着）。搬目录时逐个文件 `git mv`（目录里的文件可以搬走），留下的空目录等占着的进程退出后再删。
- **Zig 0.17 的增量编译偶尔编出错的程序**（2026-12-05 碰到：改了 physics.multibody 的 dynamics.zig 之后，增量编出的测试一直
  panic「index out of bounds: index 0xAAAA…（未初始化）, len 0」，同样的源码一次性构建和 LLVM 都没事）。mat check 遇到测试崩溃
  会自动用一次性构建复核，复核没事就重启那个常驻构建、交复核的结果。
- **Zig 0.17 的增量编译器会死循环**（2026-12-05 碰到：kit.property 里一处 `@compileError` 分支改了以后，常驻的编译器子进程
  空转了一个多小时、一直没交出新一轮）。mat check 对已经有过结果的常驻构建等 4 分钟没新一轮就结束它，这次改用一次性构建。
- 0.17 的变化（写代码时注意）：`@typeInfo(T).@"struct"` 是 `field_names` / `field_types` / `field_attrs` 三个数组；造类型用 `@Struct(...)`；`std.lang.Optimize` 的成员是小写（`.debug`、`.fast`）；`main` 可以收 `std.process.Init`（带 `gpa`、`io`）；计时用 `std.Io.Clock.awake.now(io)`；没有 `usingnamespace`；`@cImport` 移除了（C 头文件用外部的 translate-c 包或手写声明）。

## 字体（用户定：只用系统字体，做好回退链；2026-11-30 核对过下面的文件都在 `C:\Windows\Fonts`）

按字逐个查 cmap，前面的字体没有这个字就往后找。要按表情显示的字（Emoji_Presentation 或跟着 U+FE0F）先问 Segoe UI Emoji：
Segoe UI Symbol 也有 😀 等的单色字形，只按顺序会拿到它（实现见 `src/text/library.zig`）。

| 用途 | 回退链 |
|---|---|
| 界面文字 | Segoe UI（静态字体：常规 `segoeui.ttf`、Semibold `seguisb.ttf`、粗 `segoeuib.ttf`）→ 微软雅黑 UI（`msyh.ttc`；粗 `msyhbd.ttc`）→ 等线（`Deng*.ttf`）→ 宋体-ExtB / SimSun-ExtG（`simsunb.ttf`、`SimsunExtG.ttf`，罕用汉字扩展 B～G 区）→ Segoe UI Symbol（`seguisym.ttf`）→ Segoe UI Emoji（`seguiemj.ttf`，彩色表情）→ Yu Gothic（日文）→ Malgun Gothic（韩文）→ Nirmala UI（印度文字）→ Ebrima |
| 等宽（代码、日志） | Cascadia Code（Windows Terminal 随带）→ JetBrains Mono（装了的话）→ Consolas（`consola.ttf`）→ 微软雅黑（中文按两格宽）→ Segoe UI Symbol |

Cascadia Code 不在注册表里，是 Windows Terminal 应用包的共享字体（`C:\Program Files\WindowsApps\Microsoft.WindowsTerminal_<版本>\CascadiaCode.ttf`），DirectWrite 能看到：Chrome 显示 vue-tsx-pro 的等宽字体栈时用的就是它（2026-12-01 用 CDP 的 CSS.getPlatformFontsForNode 量过，早先以为落到 Consolas 是错的）。回退链条目写 `system_family = "Cascadia Code"`，注册表里没有时平台层按家族名向 DirectWrite 现查（`FontList.findFamily`，几毫秒；一次列出 DirectWrite 全部字体要 700 ms，不这么做）。系统字体的许可只允许在 Windows 上用，不进仓库。

界面字体和 Chrome 显示 vue-tsx-pro 时用的一样（用户 2026-12-01 定：文档站和网页像素级对齐；2026-12-01 用 CDP 的
`CSS.getPlatformFontsForNode` 量过）：`system-ui` 是静态的 Segoe UI（不是 Segoe UI Variable），中文回退到微软雅黑 UI。
字重由 DirectWrite 在每个家族里取最接近的、一样近取粗的：500 是 Segoe UI Semibold + 雅黑 UI 常规体，600 是 Segoe UI Semibold + 雅黑 UI 粗体，
700 是两边的粗体（`text.uiWeight`、`text.uiChain`，每档一条链）。浏览器在 sRGB 空间混合文字边缘，这边在线性空间，
画布的着色器把不透明度换算成 sRGB 混合的等效值（`canvas.slang` 的 `browserCoverage`）：不知道底色，深色当它叠在白底上、
浅色当它叠在黑底上，带着颜色自己的 sRGB 值在 sRGB 里混合再反解，中间灰度平滑过渡。字和图标把覆盖率乘上颜色的不透明度一起换算
（2026-12-02 改：之前只换算覆盖率、且按纯黑 / 纯白算，菜单里不可用项的字（正文色 × opacity 0.5）白底上是 189、浏览器 143，
改后一致；Button / Card / Menu 三页和对面的像素差各降 0.1～0.25 个百分点）。半透明的底色、边框、波纹用同一个换算
（`Color.browserBlended`，在 `Canvas.rect` / `ripple` 里）。阴影没换（各层参数当时按线性混合对照调过）。

## 图形和着色器

| 工具 | 位置 / 版本 | 说明 |
|---|---|---|
| Vulkan SDK | `C:\VulkanSDK\1.4.363.1` | 验证层登记在 HKLM；`share\vulkan\registry\vk.xml` 是生成绑定的输入；`VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation` 开验证层 |
| Slang 2026.22.1 | `C:\code\tools\slang\bin`（`slangc.exe`、`slang.dll`、`slang-glslang.dll`） | 进程内用时要告诉它下游编译器的目录，否则不优化。同版本源码只读克隆在 `C:\code\refs\slang`（标签 v2026.22.1） |
| Radeon Developer Tool Suite 2026-10-02 | `C:\soft\RadeonDeveloperToolSuite-2026-10-02-1872`（用户级环境变量 `RDTS_HOME`） | AMD 的一套工具，下面几行是里面用得上的；每个都有环境变量，PowerShell 里 `& $env:RGA ...` |
| Radeon GPU Analyzer 2.15 | `$env:RGA`（rga.exe） | 把 SPIR-V 编成 RDNA4 机器指令，看寄存器和占用率：`& $env:RGA -s vk-spv-offline -c gfx1201 --isa out.isa --livereg out.txt x.spv`（RX 9070 GRE 是 gfx1201；取代了 `C:\code\tools\rga` 的旧版） |
| Radeon GPU Profiler | `$env:RGP`（看）、`$env:RDP_CLI`（抓） | GPU 时间线和逐个绘制 / 调度的耗时：先开着程序，`& $env:RDP_CLI -m profiling -p ui-demo -a frame:60 -o x.rgp` 抓第 60 帧，再用 RGP 打开 |
| Radeon Memory Visualizer | `$env:RMV`（抓：`$env:RDP_CLI -m memory`） | 显存分配和堆的情况 |
| Radeon GPU Detective | `$env:RGD`（抓：`$env:RDP_CLI -m crash`） | 设备丢失（VK_ERROR_DEVICE_LOST）时定位出事的命令 |
| 套件里的 Vulkan 小工具 | `$env:RDTS_HOME\utils\vulkan`（spirv-dis、spirv-as、glslangValidator） | 看 / 改 SPIR-V 文本 |
| LLVM 23.1.7 | `C:\Program Files\LLVM\bin`（clang-cl、lld-link、llvm-mt；不在 PATH 里） | 2026-12-06 装来评估改用 C23 / C++。配 VS Build Tools 2026（MSVC 14.51）的头文件和库：MSVC ABI + PDB。CLion 里是工具链「Visual Studio clang-cl」（`%APPDATA%\JetBrains\CLion2026.3\options\windows\toolchains.xml`）+ 调试器 LLDB；CMake 用预设指定（`"vendor": {"jetbrains.com/clion": {"toolchain": "Visual Studio clang-cl"}}`，`CMAKE_LINKER_TYPE=LLD`），样板在 `C:\code\untitled1\CMakePresets.json`。CLion 自带的 MinGW GCC 出的是 DWARF、只能配 GDB，不用 |
| Intel VTune 2026.7 | `C:\Program Files (x86)\Intel\oneAPI\vtune\2026.7\bin64\vtune.exe`（不在 PATH 里） | CPU 热点：`-collect hotspots -knob sampling-mode=sw -r <目录> -- <exe>`，`-report hotspots` / `-report gprof-cc` 看结果 |
