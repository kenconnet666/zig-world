# 总体规划（2026-11-30）

## 0. 用户定的

2026-11-30：
- 引擎和编辑器改用 **Zig** 重新做，仓库在 `C:\code\zig-world`；用 **Zig 0.17.1**（锁定版本，等 0.18.0 正式发布再一次性迁移）。
- **尽量自己用 Zig 做**；用到第三方代码时**克隆进仓库**；**尽量只用 Zig**，加上少量必须的其他语言（理由：agent 能很容易地把其他语言的代码移植过来）。
- 目标是做得**更优雅**；**预留其他平台的接口**，例如 WebGPU、其他平台上的 Vulkan，但**当前只实现 Vulkan 1.4、本机的 AMD 显卡**。
- **所有组件都基于 Div 构建**，属性合并后透传出去，方便使用方覆盖行为和样式；属性**按"改了要付什么代价"分组**（layout / look / text / input / a11y / motion，加 states 和 raw），不必和 Rust 版的分组一致。做法和实测见 [design/ui.md](design/ui.md)。
- **资源格式继续用 jsonc + JSON Schema**（讨论过 Zig 的 ZON，用户选了继续 jsonc）。
- **world_engine（Rust）存档后冻结**：只读，当移植的参考（标签 `rust-final`）。
- **Slang 着色器编译器作为外部工具**（二进制不进仓库）。
- **小的库（meshoptimizer、tinybvh 核心）直接移植成 Zig**；大的 Jolt 原定先编 C++，后来也定了移植（见下）。
- **只用系统字体，做好回退链**（具体的链见 [environment.md](environment.md) 的「字体」）。
- **建 GitHub 仓库，开源，Apache-2.0 协议**。
- **插件化**：参考 deepseek-harness（Cordis）的"一切皆插件"，做法见 [design/plugins.md](design/plugins.md)；生命周期、性能做法、语言边界的结论见 [design/](design/)。
- **Jolt 移植成 Zig**（用户 2026-11-30 定，取代早先的"先搬进仓库编 C++"）：不必和上游完全一致、更适配我们，做完删 C++ 版。
  已做完（`src/physics`，见 [design/physics/rigid.md](design/physics/rigid.md)）；其他按推荐做。

2026-12-01（组件库和文档站）：
- 组件库对照 vue-tsx-pro：行为和样式尽量一致，写法可以不同；**vue-tsx-pro 的组件库或它的文档站有问题，一起在那边改**。
- 文档站和网页两边窗口一样大、像素级对齐（`zw ui diff`），有理由的不同记下；这是介绍 Zig 组件和 Zig 源码的文档站，故意不同的地方要写明。
- 先做文档站要用的组件。rem 跟着 provider 的范围（`text.rem`），不固定在根节点。
- **组件库的配方里允许用 raw 数值**（对面写死的值，如 Kbd 最小宽 1.6em、相对字号 0.86em，照写）；觉得是 vue-tsx-pro 那边的问题就一起改。
- **行内富文本按能做完整的路线做**（方案由我选，见 design/ui.md）。
- **按钮可以开作用域放任意内容**（`g.buttonScope`，`g.button(label)` 不变）。
- 生成 lucide 的全部图标。
- 无人值守时 zig-world 和 vue-tsx-pro 都在阶段完成后推送。

2026-12-05（用户定）：
- Jolt（刚体）、Recast / Detour（导航）、Manifold（网格布尔）三个移植**合成一个包 `physics`**，配合好：**类型和向量运算函数统一**（都用 `core.math`），
  包里互相依赖、不分你我一起用（取代 2026-12-01 的“物理和导航两个包”）。
- 定下整体的架构、模块和文件夹并整理规划：结果见 §3.2、§3.3，做法和步骤见 Z13。

2026-12-02（用户定）：跨列表拖放由组件返回移动事件，调用方校验并写回源列表和目标列表，可接撤销和远程保存。

2026-12-02（用户定）：DataTable 接收只读行。提交单元格编辑时，组件返回带行键、字段和新值的事件，由调用方校验并写回。

沿用 world_engine 时期用户定的（用户没有改，2026-11-26～30）：
- 组件库**参考 vue-tsx-pro 对齐**，写法优雅；发现 vue-tsx-pro 有问题时两边一起修；**不做完整组件库**，做到编辑器要用的为止。
- **只适配这台电脑**，保留以后适配其他平台的接口层。
- 界面**属性和取值类型一一对应**（`.padding = .md`）。

下面标"自己定的"是规划里自己做的决定，理由写在旁边；标"待定"的列在 §8。

## 1. 为什么是 Zig（实测，2026-11-30）

| 量了什么 | 结果 |
|---|---|
| 增量编译（Windows，0.17.1，自带后端 + 自带链接器，3.2 万行） | 改一个函数，保存到编完 **170～230 ms**（单次编译 65～131 ms）；同样的事 Rust 是 1.3 s（界面模块）～ 5 s（组件库） |
| 组件写法原型（`prototypes/ui-sketch`，约 1650 行） | 配方、档位、组合档位、默认值层、上下文、主题定制、虚拟化都用参数结构体 + 编译期反射做到，不需要宏；写错部件名、档位、token、漏写文档都是编译错误 |
| 构建阶段性能（同一原型，ReleaseFast） | 1000 个按钮 0.09 ms、1 万行文字 0.48 ms，每帧 0 次分配（Rust 版 1.83 ms / 8.97 ms，口径不同，见原型 DESIGN.md §3.1） |
| ECS 列存储（`C:\code\lang-bench\zig\ecs-storage`） | 和 Rust 一样快（同一个 LLVM）；快慢主要取决于分配方式 |
| 原型式 ECS + SIMD（`tools/bench/simd_ecs.zig`） | 组件集合编译期已知时完全列存、没有类型擦除；`@Vector` 剔除比普通循环快 2.7 倍，积分受内存带宽限制（约 33 GB/s） |

已知的代价：没有内存安全保证（靠约定、句柄加代数、调试分配器）；语言和标准库每个版本都有破坏性变化（锁 0.17.1）；Windows 上安装步骤复制 exe 很慢（开发时绕开）。

## 2. 目标和量化指标

| 指标 | 目标 |
|---|---|
| 改界面代码到看到（编辑器、文档站） | < 0.5 s，状态保留 |
| 改主题（jsonc）到看到 | < 150 ms，不编译 |
| 改着色器到看到 | < 150 ms（进程内调 Slang） |
| 调试构建冷编译（整个仓库） | < 60 s（待 Z0 后量基线） |
| 1000 个节点的界面构建 + 排版（ReleaseFast） | < 0.3 ms |
| 悬停、按下、聚焦、换色调、换主题 | 不重建、不重排，只重画 |
| 界面稳定时每帧堆分配 | 0 |
| 一万行表格、十万节点的树 | 滚动保持 120 Hz（4K） |
| 编辑器启动到能操作 | < 0.5 s |
| Vulkan 验证层（含同步验证） | 0 报错 |

## 3. 架构

### 3.1 接口和实现：编译期选定，接口编译期检查（自己定的）

用户要求预留 WebGPU、其他平台的 Vulkan 等接口，但只实现 Windows + Vulkan 1.4。做法：

```zig
// src/gpu/root.zig
pub const Backend = enum { vulkan, webgpu };
pub const backend: Backend = build_options.gpu_backend;   // 现在只有 .vulkan
const impl = switch (backend) {
    .vulkan => @import("vulkan/root.zig"),
    .webgpu => @compileError("WebGPU 后端还没实现"),
};
comptime { interface.check(impl); }   // 编译期检查实现有接口要求的每个类型和函数、签名一致
pub const Device = impl.Device;
pub const Buffer = impl.Buffer;
...
```

- **没有运行时代价**：不用函数表，调用直接落到 Vulkan 实现上，能内联。
- **接口是一份清单**（`interface.zig`）：要求的类型、函数名和签名；新后端缺一个就编译报错。对应 Rust 的 trait，但不需要泛型传染。
- **平台层同样做**：`platform.Os = enum { windows, linux, macos }`，现在只有 windows。窗口句柄、表面创建（`VK_KHR_win32_surface`）放在平台相关的文件里，其他平台的 Vulkan 只需要补表面创建和平台层。
- **按能力分档**（沿用 world_engine `graphics-backends.md` 的思路）：接口按"能力档"描述（bindless、光线查询、mesh shader……），Vulkan 实现只做本机这一档，缺特性直接报错，不写降级路径。
- **真正需要运行时多态的地方**（分配器、剪贴板这类可以替换的服务）用标准库 `std.mem.Allocator` / `std.Io` 的"指针 + 函数表"写法。

### 3.2 分层（只依赖下层；Zig 的模块只能 `@import` 构建脚本声明过的依赖，分层由构建图保证，不需要单独的检查工具）

目标架构（2026-12-05 定，整理的步骤见 Z13；「将来」的还没有）：

| 层 | 包（`src/`） | 内容 | 依赖 |
|---|---|---|---|
| L0 | `platform`（接口 + `windows/`） | 把操作系统包起来：窗口、输入、输入法、剪贴板、拖放、文件监视和对话框、系统设置、系统字体列表、读屏（UIA）、排序规则、进程组、动态库。不知道显卡和界面 | 无 |
| L1 | `core` | mem（句柄池、分配器）、data（jsonc、按类型读写和 Schema、状态搬迁、png）、**math（全仓库唯一的数学库）**、任务池、kernel（插件内核，[design/plugins.md](design/plugins.md)）、hot（热重载） | platform |
| L2 | `gpu`（接口 + `vulkan/`） | Vulkan 1.4 设备层 | platform、core |
| L2 | `text` | 字体解析、整形（harfrust 移植）、双向、换行 | 无 |
| L2 | `physics` | 三维世界的几何和模拟（用户 2026-12-05 定合成一包）：刚体（Jolt 移植）、导航（Recast / Detour 移植）、网格布尔（Manifold 移植）、多体（装配的运动学 / 动力学、步态、逆动力学，Z14）、B-rep 内核 cad（truck 移植：几何、拓扑、建模、布尔、倒圆角、修复、网格化、STEP、草图、标准件；用户 2026-12-05 定并进来）、共用的几何算法和三角网格 | core |
| L2 | `devtools` | 开发工具的底层库：子进程和 Content-Length 分帧（rpc）、伪终端和屏幕模拟（term）、Zig 工具链封装（后台构建、调试构建、PDB 修补） | 无 |
| L3 | `ui`（含 `ui.gfx2d`） | 界面内核（不知道有哪些组件）和二维画布及其 Vulkan 渲染 | gpu、text、core、platform |
| L3 | `render` | 编辑器够用的三维渲染（Z14）：网格、线、地面网格、ID 图拾取、编辑器相机，画到离屏图交给 Viewport；宿主的渲染服务。不知道 CAD | gpu、core |
| L4 | `kit` | 组件库（带组件方法的 `Gui`、主题结构） | ui、core |
| L5 | `host` | 桌面运行时：把一个界面应用跑成桌面程序——交换链和画布渲染器、字体、平台事件 → 界面输入、主题热改、热重载、agent 的控制端口；将来在这里把二维界面和三维视口合在一起 | platform、gpu、text、ui、kit、core |
| L5 | `ide` | IDE 核心：登记表（贡献点）、外壳、文档模型（[design/ide.md](design/ide.md)） | ui、kit、core |
| L6 | `plugins/*`（每个一个包） | IDE 插件：lsp、dap（通用协议客户端）、json、git、zig、mech（机械设计和运动仿真，把 physics（cad、multibody）和 render 接起来） | ide、kit、devtools、core（mech 另加 render、physics） |
| L6 | `agent` | mat 的工具库（mat.exe 和 IDE 的 agent 插件共用，[design/agent.md](design/agent.md)） | devtools、lsp、dap |
| 程序 | `tools/*` | ide（IDE 程序）、mat、cli（zw）、demos（文档站和演示）、bench（全部基准）、gen（生成器） | — |
| 将来 | `scene`、`asset` | ECS 和场景（L3，依赖 physics）、资源管线（meshoptimizer 等移植）；`render` 从编辑器够用长成影视渲染器 | — |

自己定的几条规矩和理由：
- **数学只有一套**：`core.math` 有 f32 和 f64 两组向量（`Vec2/3/4`、`Vec2d/3d/4d`）、矩阵、四元数、变换、包围盒（`Aabb`、`Aabbd`）和运算函数（对向量类型泛型），
  各包不再自己定义向量类型和点积、叉积这类函数；点积按分量从左到右累加（各种构建模式、各个平台结果一致）。与领域有关的小函数（导航的 xz 平面距离、三角形面积）留在各自的地方。
- **平台层和宿主分开**（同 Godot 的 platform/ 和 main/、Bevy 的 bevy_window 和 bevy_winit）：platform 在最底下、换系统只重写它；
  host 在最上面、只是组合。合并会让 platform 反过来依赖 ui、kit、gpu（它们都依赖 platform，成环）。
- **插件目录只放插件**：插件和 agent 都在用的底层库（rpc、term、Zig 工具链）合成 `devtools`。
- **移植来的库不保留上游的分包**：按我们的用法合并（physics），和上游的对照靠回归快照，不靠逐位一致的写法。
  B-rep 内核 cad 也在 physics 里（用户 2026-12-05 定）：和 csg、multibody、刚体共用类型、互相配合，做法见 [design/cad.md](design/cad.md)。

原型里内核 `tree.zig` 反过来 import 了组件登记表（为了 `ui.button()` 和主题类型），这在正式版里改掉：**内核只提供 `Core`**（节点树、状态、上下文、配方缓存），**组件库定义 `kit.Gui`**（包住 `Core`、挂组件方法、由登记表生成主题类型）。

### 3.3 目录

```
zig-world/
  build.zig  build.zig.zon  AGENTS.md  README.md
  docs/            plan.md third-party.md conventions.md environment.md components.md design/（physics/ 三篇放一起）
  src/
    platform/      root.zig a11y.zig files.zig keys.zig windows/
    core/          root.zig tasks.zig mem/ data/ math/ kernel/ hot/
    gpu/           vulkan/
    text/          font/ shape/ shapers/ aat/ layout/ unicode/
    physics/       root.zig mesh.zig（共用的三角网格） world.zig character_virtual.zig …（刚体的顶层文件）
                   geometry/（共用几何：GJK、EPA、凸包、射线、最近点、多边形三角化……）
                   body/ broadphase/ collision/ constraints/ shape/（刚体）
                   navigation/（recast/ detour/ crowd/ tile_cache/ tests/）
                   csg/（boolean/ mesh/；不叫 manifold：刚体里已有 collision/manifold.zig 是接触流形）
                   multibody/（装配的运动学 / 动力学、作用器、目标和步态、平衡、逆动力学）
                   cad/（geom/ topo/ model/ ops/ mesh/ sketch/ parts/ step/：B-rep 内核）
    devtools/      rpc.zig term/ toolchain/
    ui/            frame/ gfx2d/ layout/ style/
    render/        root.zig camera.zig renderer.zig scene.zig scene.slang service.zig
    kit/           base/ chart/ data/ display/ feedback/ input/ layout/ motion/ navigation/ overlay/
    host/          root.zig input.zig graphics.zig control.zig
    ide/           registry.zig shell.zig file_icon.zig jetbrains_theme.zig
    plugins/       lsp.zig dap.zig json.zig git/ zig/ mech/
    agent/         check/ debug/ files/ refactor/ shell/
  tools/           ide/ cli/ demos/ bench/ gen/  mat.zig（mat.exe 的入口）
  third_party/     克隆进来的源码和数据，每个目录一个 UPSTREAM.md
```

Slang 着色器放在用它的组件旁边（如 `src/ui/gfx2d/canvas.slang`），构建时用 slangc 编成 SPIR-V 嵌进去（自己定的：一个组件一个文件夹讲完）。

## 4. 阶段（天数都是估计）

每个阶段：实际跑过、量过，`zig build test` 全绿，文档更新，提交。整理和功能分开提交。

### Z0 仓库和规划（2026-11-30）
- [x] 会话目录搬到 `C:\code\zig-world`；AGENTS.md、本规划、第三方规矩、写法约定、环境。
- [x] 原型搬进 `prototypes/ui-sketch`，根构建脚本能跑演示、测试和基准。
- [x] 用户看过规划、答复后进 Z1（2026-11-30）。

### Z1 基础层（2026-11-30）
- [x] `core`：句柄池（下标 + 代数，过期句柄查得出）、帧 arena（reset 合并成一块、调试构建填垃圾值）、jsonc 解析（移植自 world_engine，值带位置、数字保留原文）。
- [x] 反射：按类型严格解析 jsonc（路径 + 行列号）、写回（可跳过默认值）、生成 JSON Schema、按字段名搬状态（编译期版本；跨 DLL 的运行时版本在 Z7）。
- [x] `math`：`@Vector` 向量、列主序矩阵（Vulkan 裁剪空间、反向深度）、四元数、双精度世界变换（相对相机的矩阵）、包围盒。
- [x] `kernel`：插件内核（用户定的插件化，见 [design/plugins.md](design/plugins.md)）。
- [x] `physics`：Jolt 移植成 Zig（P1～P6，和 C++ 版逐步对照过、多线程比 Jolt 快），确定性和泄漏有测试，步进有基准；C++ 版已删。
- 验收：测试覆盖上面每一项（`zig build test` 全绿）。"`Theme` 从 jsonc 读出并写回"在 Z6 用正式的主题文件类型验了（`src/kit/theme_file.zig` 的测试）。

### Z2 Windows 平台层（约 2.5 天）
- Win32 绑定**手写**需要的部分（自己定的：用到的 API 几百个，手写比整套生成的 win32 绑定编得快、好读；结构体布局用测试对照 SDK 头文件的 `sizeof`）。
- 窗口（无边框 + 自绘标题栏、每显示器 DPI v2、多窗口）、消息循环、键盘鼠标、原始输入、输入法（IMM32 先做，TSF 后做）、剪贴板、光标、高精度计时、文件监视、系统设置（深色、减少动效、高对比度）、排序规则（`CompareStringEx`）、OLE 拖放。
- 验收：窗口能开、事件日志对、拖放和输入法能用；接口清单里 Windows 实现齐全。
- [x] 窗口线程 + 消息循环、双缓冲事件队列（文字切片活到下一次 poll）、命令队列、全局唤醒；每显示器 DPI v2、尺寸 / 移动 / 最小尺寸 / 全屏 / 置顶；键盘（物理键 + 扫描码）、文字（代理对）、鼠标（捕获、离开、侧键、滚轮）、IMM32 输入法、系统光标；`zig build run-window-log` 手动验收。
- [x] 无边框窗口（`setChrome` 给拖动区域和最大化按钮，命中测试、调整大小边缘、最大化时客户区刚好是工作区、DWM 阴影和圆角、Windows 11 贴靠布局）、系统设置（`systemSettings()` + 变了才发的 `settings_changed`）、剪贴板文字（换行统一 `\n`）、显示器工作区；`run-window-log -- --borderless` 用于平台事件，`run-ui-demo -- --page title_bar --borderless` 可复测文档窗口的标题栏与系统贴靠面板。
- [x] 自绘光标（抓手、握拳、放大 / 缩小、复制、链接、竖排文字，距离场抗锯齿、按 DPI 出大小）、排序规则（`Collator`：LCMapStringEx 排序键、CompareStringEx、FindNLSStringEx）。
- [x] 高精度等待（`waitEvents` 超时改纳秒、高精度可等待计时器：要 2 ms 实睡 2.3 ms，改前 15.9 ms）、文件监视（`FileWatcher`：ReadDirectoryChangesW + 完成端口的后台线程，有事件叫醒 `waitEvents`）；`run-window-log -- --watch <目录>` 手动验收。
- [x] 触摸屏捏合（WM_GESTURE → `pinch`；精确式触控板的捏合系统翻成 Ctrl+滚轮）、打开链接（只放行 http / https / mailto）、文件选择与保存对话框（路径用带标识的事件交回）；打开文件、多选或选目录使用 Common Item Dialog，与“另存为”在窗口线程的 OLE 单线程套间内依次显示。
- [x] OLE 拖放的接收方（文件、文字；drag_entered / drag_moved / drag_left / dropped，界面用 `setDropEffect` 决定接不接）。文档站 FileDrop 已用真实资源管理器完成混合文件、目录与禁用接收区拖放；复制操作后源文件保持原位。
- [x] 读屏（UIA）：在 Z6 和界面内核的无障碍树一起做了（见 Z6）。
- [ ] 从窗口往外拖（拖放的发起方）等组件库用到时再做（自己定的）。

### Z3 GPU 接口和 Vulkan 1.4（约 3 天）
- 绑定：用 vk.xml（Vulkan SDK 1.4.363 自带）**生成**，生成器参考 vulkan-zig（Zig 写的，克隆进 `third_party` 后按需裁剪）；加载用自己的 volk 式函数表。
- 实例、设备（只认本机这一档特性：动态渲染、同步 2、描述符缓冲 / 描述符堆、缓冲设备地址、光线查询、mesh shader）、交换链（FIFO_LATEST_READY，没有 MAILBOX）、显存分配（移植 WorldEngine C# 版的分配器思路）、bindless 表、上传环、延迟销毁、时间戳查询。
- 着色器：Slang 编 SPIR-V；先用 `slangc` 工具，Z7 换进程内（Slang 的 COM 式接口从 Zig 调）。
- 验收：4K 全屏 120 Hz 清屏 + 三角形，帧时间稳定；验证层 0 报错。
- [x] 绑定：`tools/gen/vk`（自己写的 XML 解析 + 选取 + 生成）从 `third_party/vulkan/vk.xml` 生成 `src/gpu/vulkan/vk.zig`（核心 1.4 + 20 个扩展，1 万行，生成结果进仓库、两次生成完全一致）；结构体大小对照 C 头文件；加载器（vulkan-1.dll → vkGetInstanceProcAddr → 三张函数表）在真驱动上建了实例。
- [x] 设备（调试构建默认开验证层 + 同步验证、错误计数）、交换链（FIFO_LATEST_READY）、帧循环（两帧并行、时间线信号量、GPU 时间戳）。实测（`run-vk-clear -- --fullscreen`，调试构建、开验证层）：4K 全屏稳定 120 fps，帧间隔中位数 8.320 ms、p99 8.953 ms，清屏 GPU 0.024 ms，验证层 0 报错。
- [x] 三角形：`tools/demos/vk_triangle.slang` 构建时用 slangc 编 SPIR-V（一个模块两个入口）、`@embedFile`；管线不建 ShaderModule（maintenance5），共用设备的管线布局（128 字节推送常量）。实测（`run-vk-triangle -Doptimize=fast -- --fullscreen --seconds 25`）：4K 帧间隔中位数 8.334 ms、p99 9.218 ms，GPU 0.031 ms；开局约 7 秒处有一次掉帧（112 fps，调试 / 发布、开关验证层都在同一时刻，推测是 DWM 把全屏窗口切到独立翻转，待用 PresentMon 核实），之后稳定 120 fps；量的时候 IDE、QQ、微信开着，偶尔掉单帧。调试构建开验证层（含同步验证）0 报错。
- [x] 显存分配（`core.OffsetAllocator` 按内存类型和资源种类分池，缓冲从 2 MiB、图像从 256 KiB 开始，同池扩容按现有块翻倍，单块上限 256 MiB。超过常规半块时单独分配，同池只保留较小的空块，排除 AMD 特殊内存）、缓冲（都能取设备地址）、`submitAndWait`、帧上传环（用超了临时开块、下一轮翻倍）、按时间线值的延迟销毁。实测（发布构建）：40 万个三角形、每帧上传 12.5 MB 到 CPU 可写的显存，稳定 120 fps，GPU 0.19 ms。
- [x] bindless 表（用户 2026-11-24 定先用描述符索引：一个集、采样图像 / 采样器 / 存储图像三个大数组，并进共用管线布局，释放的槽位走延迟销毁）、图像和贴图上传（中转缓冲）、采样器；演示里的三角形按下标采样棋盘贴图（截图看过）。
- [x] 管线缓存（核对头里的厂商 / 设备 / 驱动 UUID，写临时文件再改名；实测第一次存 6 KiB、第二次启动读回）、截图（`FrameLoop.requestCapture` → 回读缓冲 → BGRA，演示 `--capture x.bmp`）。进程内 Slang 在 Z7。Z3 完成。

### Z4 文字（约 4 天）
- OpenType 解析（cmap、glyf、CFF、hmtx、GSUB、GPOS、名称表）：自己写，参考 fontations（Rust）、stb_truetype（C）。
- 整形：移植 harfrust 到 Zig。用户 2026-12-02 定：组件库这轮修正整理后就做，一次移完整个 harfrust（全部整形器、AAT、可变字体）加双向和换行，HarfBuzz 的整形用例全部当验收；不机械照搬，筛选能力、自己做同样的功能（同日定）。
- Unicode：扩展字素簇已按 Unicode 18.0.0 实现，`gen-unicode` 从 `third_party/unicode` 生成查询表，853 条官方边界用例通过。词分段、换行（UAX #14）和双向（UAX #9）仍待实现。
- 字体：只用系统字体（用户定）。从注册表 `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts`（和用户字体目录）读字体名 → 文件，按 environment.md 的回退链逐字查 cmap 选字体；链在主题 jsonc 里可改，缺的字体跳过并记日志。
- 文字缓存：`TextId`（内容哈希 + 字体 + 字号）→ 整形和排版结果，按"多少帧没用到"淘汰。
- 验收：HarfBuzz 的 7126 条整形用例全过（`zig build test-shape`）、UCD 的 BidiTest / BidiCharacterTest / LineBreakTest 全过；一万行文字排版有数字。阶段 T1～T6 见 [design/text.md](design/text.md)。
- 用户定：整形移植 harfrust、下载 UCD（已下到 `C:\code\refs\unicode-ucd`），见 [design/text.md](design/text.md)。
- [x] OpenType 解析第一批（`src/text/`）：sfnt 目录和字体集（.ttc）、head / hhea / maxp / hmtx / OS/2 / post 度量（USE_TYPO_METRICS）、name、cmap（格式 4 / 12 / 14）、glyf 轮廓（简单 + 复合）。Segoe UI、Consolas、Arial、微软雅黑、Segoe UI Emoji 每个字形都解得出来。
- [x] 系统字体列表（`platform.systemFonts`，注册表 HKLM + HKCU）；字体库（用到才映射文件、字体集按族名挑）和回退链选字（表情样式先问表情字体）；界面和等宽两条默认链。
- [x] 可变字体：fvar（轴）、avar（分段映射）、gvar（元组变体、共享 / 私有点号、打包增量、没引用的点按 IUP 插值、幻影点算前进宽度、复合字形的部件偏移）。Segoe UI Variable 每个字形在 wght 700 下都解得出来；用临时的扫描线光栅化画过 Regular / Bold 的 Hag 和雅黑的龍看过。
- [x] 彩色字形 COLR v0 + CPAL（临时光栅化看过 😀 ❤ 🚀 🍎 的颜色）。
- [ ] COLR v1（渐变、变换、合成；等 Z5 画布能画渐变）、CFF / CFF2（系统界面字体都是 TrueType，用户装的字体要）、HVAR / MVAR（现在变体宽度按 gvar 幻影点算）、GSUB / GPOS（随 harfrust 的通用整形路径一起做）。

### Z5 二维画布和渲染（约 3 天）
- 画布：从 world_engine `world-canvas` 移植（图元、裁剪、按覆盖范围剔除）。
- 渲染：从 `world-render2d` 移植（实例化矩形、圆角 SDF、边框、阴影、图片），Slug 矢量文字（参考 `C:\code\refs\Slug` 和 C# 版着色器）。
- 验收：截图和 Rust 版逐像素比较（容差内）；一万行文字绘制录制 < 1 ms。
- [x] 画布（`src/ui/gfx2d/`）：矩形（圆角、边框、线性渐变、光带）、水波纹、线段、横 / 竖条带、扇区和圆弧、阴影、路径（Slug）、旋转路径、位图（object-fit、缩放平移、直角旋转、圆角）；变换和裁剪栈、录制时剔除、`visible` 整行剔除。
- [x] 渲染（`render.zig` + `canvas.slang`）：一次实例化绘制；路径数据只追加同步、放不下翻倍换缓冲。位图改成 bindless sRGB 贴图 + 硬件采样（自己定的：贴图存“线性预乘后编码成 sRGB”，解码即线性预乘色，和 Rust 版手算的结果一致，省掉着色器里的四次取像素和 pow）。
- [x] 验收（本机）：world_engine `render2d` 的三个实机像素测试（图表图元和条带接缝、位图、水波纹）移植过来，断言的像素值和 Rust 版一致，全过、验证层 0 报错；一万行文字在滚动区里录制（按行剔除）中位数 0.198 ms（ReleaseFast，`zig build run-canvas-demo -- --bench`；不按行、逐字形剔除是 16.7 ms，花在演示里逐字查哈希表上，整形做完后字形串会缓存）。演示场景 2560×1400 下 GPU 0.2 ms。
- [ ] 离屏快照（Rust 版的 `capture_offscreen` / `render_snapshot`，导出图片用）、COLR v1 要的径向 / 锥形渐变：用到时加。

### Z6 界面内核（约 4 天，最关键）
- 原型变正式：`Core` / `kit.Gui` 分开（§3.2）；节点按列存；Div 属性模型、主题 → provider → 调用方的合并、部件透传、属性指针 + 配方缓存、分组按字节向量合并（原型已验证）。
- 按组比较失效：节点各分组和上一帧比，只有 look / states 变了就不重排，text 没变复用整形结果。
- 排版：自己写 flex（移植 Taffy 的 flexbox 算法，参考 Yoga、Clay）；用 Taffy 的 `test_fixtures`（1300 个 HTML 用例）生成测试对照。
- 命中测试、焦点和键盘导航、滚动、浮层层、动画（减少动效时停）、重画捷径（悬停只重画）、记忆化子树、读屏树（UIA）、主题 jsonc 热改、无头测试工具（按 component / part 查节点）。
- 验收：§2 的界面指标进基准回归（超了算失败）。
- [x] 验收：`zig build bench-ui -Doptimize=ReleaseFast -- --check` 按 §2 检查构建 + 排版（0.3 ms × max(节点数, 1000) / 1000）和界面稳定时每帧 0 次堆分配，超了退出码 1。
  现在：1000 个按钮（2001 个节点）0.39 ms（每千节点 0.19 ms）、表单 177 个节点 0.04 ms、各场景稳定帧 0 次分配；
  一万行不虚拟化的文字是压力场景（3.5 ms），不按时间指标查。悬停 / 按下 / 换色调不重排由 arrange 的跨帧复用测试保证。
- [x] 排版：弹性盒和网格移植自 Taffy 0.16（`src/ui/layout/`：样式和几何、弹性算法含尺寸关键字和基线对齐、网格（`grid/`：放置、轨道尺寸、对齐，不含具名网格线）、缓存、叶子、取整）；Taffy 的 XML 用例和 Chrome 对照：弹性盒 2572 个、网格 2292 个、网格套弹性盒 44 个全过（跳过的是块布局、flex-wrap: balance、具名网格线、static 定位）。
  自己定的：绝对定位的包含块总是父节点（界面里每个节点都是包含块），由父弹性容器自己排，不走 Taffy 0.16 的候选上浮；样式是一个具体结构；临时数组从树给的分配器拿（界面内核给帧 arena）。
  和 Chrome 对照：Taffy 的 2760 个弹性盒 XML 用例里 2552 个全过；跳过 208 个（flex-wrap: balance 136、块布局 44、网格 20、中间节点 position: static 8）。
- [x] 内核搬正：原型的属性模型和节点树进 `src/ui`（`Core`，不知道有哪些组件），组件登记表 / 主题类型 / 带组件方法的 `Gui` 进 `src/kit`；原型删掉。
- [x] token 取值（vue-tsx-pro 亮色主题；间距、圆角、控件尺寸用 em 随字号缩放）、排版桥接（Div → 弹性盒 → 屏幕矩形）、绘制（状态样式、继承的文字色和不透明度、多层阴影、焦点环、裁剪）、
  命中测试和指针交互（用上一帧排版；悬停落到最近的可交互祖先）、文字后端（2026-12-02 换成整形的 `ui/shaped_text.zig`，见 design/text.md 的 T6）。
  `zig build run-ui-demo`：原型组件搭的材质面板一路画到 Vulkan（59 个节点、验证层 0 报错）。
- [x] 滚动容器（偏移按 id 存在内核、按排版的滚动范围夹紧、滚轮找最内层还能滚的容器、命中尊重裁剪）、键盘焦点（Tab 顺序按档位 + 文档顺序、:focus-visible 的焦点环、Enter / 空格激活）。
- [x] 跨帧复用排版：每个节点算子树散列（layout / text 分组、边框宽、像素宽高、字号、叶子文字、孩子的散列），和上一帧同 id 的一样就接着用它的缓存和布局；
  整棵树没变时直接复制上一帧的最终布局。look / states 变了不影响散列，所以悬停、按下、换色调不重排。
  量过（`zig build bench-ui -Doptimize=ReleaseFast`，文字用假的定宽量法）：1000 个按钮（2001 个节点）构建 + 排版 0.37～0.45 ms，1 万行文字（不虚拟化） 3.0～3.5 ms
  （含元素 id 去重：同标签的兄弟原来共用一个 id，状态、焦点、读屏会串；去重让构建多了每个元素约 70 ns，1000 个按钮 0.143 → 0.17 ms）。
- [x] 浮层：layer 为 raised / overlay / top 的节点脱离文档流、按 placement 靠父节点放（`ui/floating.zig`，移植 vue-tsx-pro 的 computePlacement：离锚点 6、离视口 8，放不下翻到对侧、沿对齐方向挪回视口、箭头、可用高度），
  按层分遍绘制、命中从高层往下、不被下层祖先裁掉；模态浮层（input.scope = modal）挡住下层的命中。演示里的提示截图看过。
- [x] 颜色过渡（motion.transition = colors / all）：底色、文字色、边框色从当前显示的颜色缓到新颜色，途中改目标从途中接着过渡；
  文字色继承父节点这一帧显示的颜色；时长和缓动取自 vue-tsx-pro（fast 120 ms 等、Material 3 的曲线）；减少动效时直接到位。
- [x] 进入效果（motion.enter = fade / scale / slide_up / slide_down）：节点第一次画到时淡入，缩放从 95% 放大、滑入 8 逻辑像素，变换套在子树上。
  退出效果要节点在关掉后还画一会儿，由浮层组件在 Z9 管理（自己定的：内核不替组件保留消失的节点）。
- [x] 方向键导航：焦点节点最近的设了 input.arrow_nav 的祖先是范围；horizontal / vertical 按文档顺序走、到头不绕回（WAI-ARIA 工具栏的习惯），
  both 按上一帧的位置找这个方向上最近的（网格；偏离主方向的距离加倍计，自己定的）。组件自己的方向键语义（菜单、树、滑块）在 Z8～Z11 按 vue-tsx-pro 做。
- [x] 无头测试工具（`ui.Harness`）：不开窗口按帧跑交互 → 构建 → 排版，模拟悬停 / 点击 / 滚轮 / 打字 / 按键，按组件 / 部件 / 文字 / 角色查节点；
  文字用定宽的 `FixedText` 量（位置确定）。第一个用例就抓到输入框点清除时节点读到已清掉的文字（已修）。
- [x] 主题 jsonc（`kit.LoadedTheme`）：token 覆盖（颜色、字号、间距、圆角、阴影……只写要改的档位，同 vue-tsx-pro 的 defineTheme）+ 组件定制（就是 `kit.Theme`）；
  写错报路径和行列号；JSON Schema 由类型生成（`zig build gen-schemas` → docs/theme.schema.json）。演示 `--theme` 热改：解析 0.5～0.8 ms，发现文件变化到画出来 8.5 ms（一帧）。
  换了取值表时跨帧复用的排版全部失效（散列种子带着排版用到的取值表）。
- [x] 无障碍树（`ui.a11y`，平台无关）：有语义的节点进树（角色、标签、实时区域、能聚焦、文字叶子），纯布局容器折叠；按钮这类名字取自内容；
  浮层挂在窗口后面、模态时只留模态和更高层；可见范围和 offscreen、动作、命中；`diff` 给出增删改和焦点变化（移植自 world_engine 的规则）。
- [x] Windows 读屏接口（`platform/windows/uia.zig`，移植自 world_engine）：WM_GETOBJECT 返回根提供者并发 accessibility_requested，
  文档窗口在组件树重建时提交无障碍快照（`Window.setAccessibilityTree`），纯绘制帧复用快照；提供者按 id 现读最新快照，实现 Simple / Fragment / FragmentRoot / Invoke / Value / Toggle / ExpandCollapse 以及表格的 Grid / GridItem / Table / TableItem，
  前后两棵树的差别变成焦点、属性、结构事件；读屏的点击 / 聚焦 / 设值变成 accessibility_action 事件，界面当普通输入（Keys.activate / focus / assign）。
  用系统的 UI Automation 客户端（Windows PowerShell 的 UIAutomationClient）对演示实测：列出的控件和界面一致，
  Invoke「保存」后文字变「已保存 1 次」，SetValue 把输入框改成「花岗岩」，边框是屏幕坐标。
  静态合并格和行列标题由坐标关联，定高虚拟表可按逻辑行号取得离屏数据。可滚动容器支持 Scroll，能查询两轴的偏移与可见比例，按指定轴定位或按行、页滚动。后代支持 ScrollItem，系统可将目标滚入嵌套视口并保留键盘焦点。RangeValue 提供数值、有效范围、步长、写入状态和属性变化事件。Selection 与 Text 模式仍待接入。
- [x] 排版基准（`zig build bench-layout -Doptimize=ReleaseFast`，典型列表行：图标 + 伸缩标题 + 次要文字 + 按钮，都有固有尺寸）：
  缓存跨帧保留、每帧一行变了：1000 个节点 0.105 ms、1 万个 1.07 ms（含取整）；冷缓存从头排：1000 个 2.2 ms、1 万个 21 ms
  （每个容器平均被量 6.5 次、叶子 7 次，是弹性算法本身的多遍测量；Taffy 自己的基准树没有固有尺寸、不可直接比）。
  界面内核要保证只有变了的节点清缓存（按组比较失效）；冷排版的单次开销以后用剖析工具再压。
- [x] 可滚动溢出（滚动区的内容范围、`Layout.scrollWidth/scrollHeight`，移植自 Taffy `scrollable_overflow.rs`；反向标记单独存，不塞符号位）：用例里 72 个节点的滚动尺寸和 Chrome 一致。

### Z7 热重载和开发循环（约 1.5 天）
- 界面代码编成 DLL（`export fn update(state, ui) callconv(.c)`），换库时状态按字段名搬迁；编译失败保留旧代码并出横幅。
- 监视源码、增量编译（不走安装步骤）、换库；着色器进程内 Slang 重编；主题文件热改。
- 验收：改界面代码到看到 < 0.5 s、状态保留；换 1000 次不泄漏不崩溃。
- [x] 跨 DLL 的按字段名搬状态（`core.TypeDesc` / `Snapshot` / `migrateFrom`，和编译期版本同一套规则、同样的用例）。
- [x] 热重载宿主（`src/core/hot`，设计和取舍见 [design/hot.md](design/hot.md)）：后台 `zig build <步骤> --watch -fincremental`、认出编好和编译错误、
  换库（自带链接器的 DLL 只能装在固定地址：状态先抄成副本、卸旧库再装新库，装不上就装回旧库）。
  演示 `zig build run-ui-demo -Dhot=true`：改一行到换上 350～476 ms、状态保留，编译失败出横幅、修好自动换上；
  两版状态布局不同的测试插件来回换 1000 次不泄漏不崩溃（`zig build test-hot`，每次 59 ms）。主题热改在 Z6 做了。
- [ ] 着色器进程内用 Slang 重编：现在只有二维画布一个着色器（构建时编好），等三维渲染开始时一起做（自己定的）。

### Z8～Z11 组件库（约 16 天）
- 组件范围、对照流程和进度见 [components.md](components.md)（从 world_engine `docs/overhaul-plan.md` §4 搬过来，标"删"的不做），逐个打勾。
- Z8 基础、布局、反馈（Button 家族、Badge、Text、Flex、ScrollArea、Splitter、Alert、Toast、Progress……）约 3 天。
- Z9 输入、浮层、命令系统（TextField、NumberField、Slider、Select、Combobox、ColorPicker、Menu、Dialog、Popover、Tooltip、命令和快捷键、CommandPalette……）约 5 天。
- Z10 数据（VirtualList、Tree、DataTable、PropertyGrid、Sortable……）约 4 天。
- Z11 编辑器专用和图表（TrackTimeline、CurveField、GradientField、性能图表、剖析……）约 4 天。
- 每个组件：对照 vue-tsx-pro 的部件、默认值、键盘、读屏；文档站有示例和属性表（编译期生成）；无头测试；需要时截图对照。

### Z12 编辑器骨架（约 4 天）
- ECS、场景、撤销 / 命令、编辑器停靠布局、视口接入（先清屏 + 网格），文档站成型。
- 用户 2026-12-03 定：组件库按 components.md §0 的收尾清单清空后接着做 Z12；清单第 2 类（命令表和快捷键、通用撤销的拖动合并、Viewport）在这里做。
- 用户 2026-12-03 定（修改后的 IDE 目标）：编辑器是一个 IDE，核心只依赖 ui；功能由插件提供——Zig 插件（Zig 代码的下拉补全、悬停、跳转、
  调试等 IDE 功能）、接入当前的 agent（可能和 mat 有关）、图形编辑插件、影视创作插件等。**先做相关的核心（插件接口和宿主），做完就停下，
  各个插件要重新和用户讨论再做。**上面一条的 ECS、场景、视口属于以后的插件，核心按这条定。
  核心的分层、贡献点和待定的事见 [design/ide.md](design/ide.md)。已做（2026-12-04）：命令表和快捷键、撤销历史和 PropertyGrid 三段、Viewport（宿主贴图、指针锁定）。
- 之后（不在本规划内）：三维渲染（移植 WorldEngine 的 GPU 驱动渲染和 Slang 着色器）、物理、地形等，另立计划。

### Z13 架构整理（2026-12-05 起）
目标是 §3.2、§3.3。每步单独提交（搬家和改动分开），整套测试全过、基准量过再进下一步。
- [x] 1. **physics 合并（纯搬家）**：`src/navigation` → `src/physics/navigation`、`src/manifold` → `src/physics/csg`（`git mv`），导入改成包内相对路径，
  build.zig 只剩一个 `physics` 包（`test-physics` 覆盖三部分），三个基准源文件挖到 `tools/bench/`（步骤名不变），zw 只导入 physics，
  设计文档搬进 `docs/design/physics/`。验收：回归快照一个不变。
- [x] 2. **数学统一**：`core.math` 补 `Vec2d`、`Vec4d`、f64 的 3×3 / 3×4 矩阵、`Aabbd`、按度数的精确三角函数；点积改成从左到右累加。
  csg 的 `linalg.zig`、导航的 `real.zig` 和 Detour 的 `vsub / vdot / vdist …` 删掉，全部改用 `core.math`。
  验收：快照变了的逐个核对（顶点 / 三角形 / 多边形数和寻路成功数不变、几何量的相对差在 1e-9 内）后更新并在提交说明里写原因；
  物理、导航、布尔三个基准量前后的数字。
  做完（a153c80、03fee8f）：网格布尔的回归一个数没变；导航快照只有单位化最后一位的舍入变了（queries、crowd）。
  基准（ReleaseFast，中位数毫秒，前 → 后）：导航串行建瓦片两边交替跑了三轮都在 162～184 的波动里、并行 19～21、
  找路 129 → 126、群体 419 → 402、TileCache 108 → 108；网格布尔七项都在波动内（300 个球的并 654 → 599）。
  物理只用到 core.math 里没改的函数，没重量。
- [x] 3. **同一个三角网格类型和共用几何**：`core.math.TriMesh`（顶点 `[]const [3]f64`、三角形 `[]const [3]u32`、可选的每个三角形一个标记 `u32`：
  导航的区域、物理材质、布尔的来源面共用）是三个系统**接口上唯一的网格类型**，不另写转换：导航建网格直接收它（删掉 `pipeline.Geometry`）、
  刚体的网格形状和凸包形状从它建（给原点，按精度规矩减去原点再转 f32）、物理世界的静态几何导出成它、`Manifold.fromTriMesh / toTriMesh`
  是布尔运算的主接口（`MeshGL` 只在要带顶点属性时用）。各系统的内部结构（刚体的压缩 BVH、布尔的半边网格、导航的高度场）
  是从它建出来的索引，不是互相转换的格式。放在 `core.math` 是因为将来的 render / asset / scene 也用；顶点存 `[3]f64`（24 字节，
  `Vec3d` 按 32 字节对齐），计算时和 `Vec3d` 直接互相赋值。csg 的 `polygon.zig`（三角化）、`quickhull.zig` 并进 `physics/geometry/`。
  验收：一个串起全程的测试——布尔运算挖出关卡 → 放进物理世界当静态体 → 建导航网格 → 找路。
  做完：`src/physics/integration_test.zig`（关卡放在 x ≈ 1000、z ≈ 2000，路径穿过墙上挖的门）；导航快照没变；
  csg 的 trig 也搬进了 core.math（`math.trig`），csg/geometry/ 只剩 common.zig 时上提成 csg/common.zig。
- [x] 4. **devtools**：`src/plugins/rpc.zig`、`src/plugins/term/`、`src/plugins/zig/toolchain/` 合成 `src/devtools`（`test-devtools` 取代
  test-rpc / test-term / test-zig-toolchain）。
- [x] 5. **tools 和文档**：`tools/mat`（1 个文件）并成 `tools/mat.zig`；README、third-party.md、设计文档里的路径；整套测试的命令。
- [x] 6. **IDE 热重载**：会话保存和恢复 → 进程内的“热重启”（存会话、`kernel.stop()`、换 DLL、`kernel.start()`、恢复），做法和数字见
  [design/ide.md](design/ide.md) 的“开发循环”。实测改一行到换上 1.1～1.3 秒；后台构建常驻、启动先装上次的插件，
  重开 IDE 4.2 秒能用。顺手修了关 IDE 时的崩溃和泄漏（登记表撤登记、agent 插件、控制端口）。

合计约 40 天（估计）。

### Z14 机械设计和运动仿真
- 用户 2026-12-05 定：机械设计和运动仿真先做好，需要的基础部分可以先做，在 IDE 里能进行机械设计和运动仿真的编辑设计；
  先调研成熟软件、克隆开源参考，再规划。长远目标是拍未来世界的连续剧（机甲、开放世界的各种场景、人物、配音）。
- 用户 2026-12-05 定：移植 truck 做 B-rep 内核；动力学用最大坐标 + 隐式积分 + 约束投影；交互的特征树和代码建模都要、同一份文档；
  分层：`core.math.solve`、`render`、`cad`、`physics` 里的 `kinematics` 和 `multibody`、`plugins/mech`，三维渲染这一阶段只做编辑器够用的；
  人物、动物先不做。
- 调研、参考、架构、基础设施怎么用、阶段 M0～M6 见 [design/mech.md](design/mech.md)。
- 进度（细节和剩下的见 mech.md「进度」）：
  - [x] M0 基础（solve、render、宿主渲染服务、mech 插件骨架）
  - [x] M2 B-rep 内核（含提前做的 STEP 读写和修复）
  - [x] M7 编辑器实践（「铁砧」「白隼」两台机甲，问题清单修完）
  - [x] M1 草图：约束求解、草图模式（含圆弧工具、尺寸叠加层）、撤销、上千约束的稀疏求解（发布构建拖一次 2 ms）
  - [x] M3 零件建模：拉伸 / 旋转 / 放样 / 螺旋扫掠 / 沿路径扫掠 / 布尔 / 倒圆角 / 倒角（视口里点棱）/ 孔和螺纹孔 / 阵列 / 镜像 / 抽壳 / 任意实体掏空 / 参数和表达式（面板里直接写）/ 拓扑命名（面来源标签）
  - [ ] M4 装配、M5 运动仿真：核心（关节含销槽 / 平行 / 垂直 / 角度、关系含行星架、驱动、作用器和速度控制、接触摩擦、目标和步态、逆动力学、干涉体积、
    零件清单、爆炸图、能量和约束误差曲线、视口里拖动机构、关节伺服 + 前馈 + 踝策略的动力学步行）和验收示例（四连杆、曲柄滑块、行星齿轮）做了；
    差动力学步行双支撑期的力控（抬脚时支撑脚滑动，横向漂约 130 mm）
  - [x] M6 机甲专题：标准件（含内齿轮、弹簧）、选型报告、MJCF 导入导出、glTF / STEP 导出

### Z15 性能调试和优化
- 用户 2026-12-05 定：最后一节做性能调试，优化组件库文档站的 CPU、显卡、内存、显存、时间等参数，适当取舍（例如适当空间换时间）。
- 已有的基础（数字见 [design/ui.md](design/ui.md)「实测」）：分池的显存分配和按需扩容、静止页复用画布、最小化一秒后释放设备、
  `zw gpu usage <PID>` 按进程查显存、Radeon 工具（RGP / RMV，见 [environment.md](environment.md)）、`zw ui soak` 反复切页看堆。
- **口径**（自己定的，和 ui.md 一致）：发布版（ReleaseFast）单独启动、验证层和热重载关；4K 最大化和默认窗口两种尺寸；每页稳定 5 秒后
  采样取中位数；机器上别的程序不能同时占显卡。量的东西：
  | 参数 | 怎么量 |
  |---|---|
  | CPU 时间 | 每帧分阶段计时（输入 / 构建 / 排版 / 画布更新 / 上传 / 录命令 / 呈现等待），进程 CPU 占用（单核百分比，静止和滚动各一组） |
  | GPU 时间 | Vulkan 时间戳查询（每个通道），Windows GPU 引擎运行时间；可疑的帧用 RGP 抓 |
  | 内存 | 独占驻留、私有提交、每帧堆分配次数和字节（稳定时目标 0）、峰值；切页 / 长时间静置看涨不涨 |
  | 显存 | `D3DKMTQueryVideoMemoryInfo` 按进程的本地 / 非本地、`VK_EXT_memory_budget` 的预算和用量、各池的块数和占用；RMV 看碎片 |
  | 时间 | 冷启动到首帧、到能操作；切页到画完；改代码到看到（热重载）；构建时间（冷 / 增量） |
- **先做的工具**：文档站和 IDE 共用的性能面板（一个组件页 + `zw perf` 无头采样）：上面各项按帧画曲线、出中位数 / p99、导出 JSON 对比两个版本；
  `zw perf diff` 对比两次采样的每项变化，超过阈值报出来，进回归检查。
- **取舍原则**（自己定的，逐项实测后再定）：
  - 空间换时间：文字的整形和字形缓存（按字体、字号、文本内容）、排版结果按输入哈希缓存（没变的子树跳过）、静止节点的几何和画布
    分块保留、图标 / SVG 按尺寸栅格化缓存、组件文档的属性表编译期生成；缓存都有上限和按最近使用淘汰，记命中率。
  - 时间换空间：看不见的页面和标签释放显卡资源、只保留 CPU 侧可重建的数据；大列表、大树只建可见行（已有虚拟化）；纹理图集按需扩、
    空闲时收缩；上传环按峰值增长、长时间低于一半时缩回。
  - 驱动的特殊情况（AMD 驱动在停止呈现时忙等，见 ui.md）按设备 / 驱动组合启用，记实测依据。
  - 每一项写清楚换了什么（多用多少 MiB 换少多少 ms），结论和数字记进 ui.md，不划算的改回去。
- **先做的清单**：
  1. 切页 90 次独占驻留从 122 涨到 131 MiB 没有归因：做每帧分配计数和按调用点的堆统计，找出来修掉（目标：切页不涨，或涨到上限就停）。
  2. 4K 最大化下的首页、表格、图标、树：每帧 CPU 分阶段和 GPU 时间，找最慢的阶段。
  3. 冷启动到首帧（现在没有成体系的数字）：量、拆分（窗口、设备、字体、首次构建），可并行的放后台线程。
  4. 显存：各池实际占用对预算，图集和上传环的峰值；看能不能再降首页的 142 MiB 本地显存。
  5. 同样的方法用到 IDE 和机械设计插件（建模、布尔、网格化、运动算例的时间：现在调试构建 15 s、发布 2 s，见 mech.md）。
- 验收：§2 的指标都量过、记数字；稳定时每帧堆分配 0；切页 / 静置不涨；文档站 4K 最大化各页稳定 120 Hz；每项优化前后都有数字。

## 5. 第三方

规矩和清单见 [third-party.md](third-party.md)。要点：克隆进 `third_party/`、记上游提交和许可；**默认移植成 Zig**；体量很大的 C/C++（Slang 编译器）例外；只读参考的不进仓库，放 `C:\code\refs`。

## 6. 质量和验证

- `zig build test`：每个模块的单元测试；界面用无头工具跑几帧、按部件断言。
- 基准回归：`zig build bench`，§2 的指标超了算失败。
- 调试构建用标准库的调试分配器查泄漏、越界、二次释放；开发时跑 ReleaseSafe。
- Vulkan 验证层常开（开发构建），同步验证定期开。
- 截图对照：和 Rust 版、和 vue-tsx-pro（浏览器）比，给出差异。

## 7. 写法

见 [conventions.md](conventions.md)。组件写法见 [design/ui.md](design/ui.md)。

## 8. 待用户定（附建议）

- 已定（用户 2026-12-01）：
  1. 导航的向量从 `[3]f32` 里外全换成向量类型；精度按 [design/precision.md](design/precision.md) 执行（绝对量 f64、相对量 f32，导航里外 f64，已换完、没变慢）。
  2. 从物理世界取几何建导航网格（静态形状按瓦片喂给 pipeline，物体动了只重建覆盖到的瓦片）。
     当时定的“物理和导航两个包”已由用户 2026-12-05 改成三个移植合成一个包 `physics`（见 §0、Z13）。
  3. 组件库：先做编辑器要用的核心集，每个和 vue-tsx-pro 一一对照（写法不同），注意网页里 attr、DOM、CSS 这些隐藏的属性；
     样式用截图并排比对齐；清单按 components.md 的推荐做（用户看过同意，实际用起来不够再加）。
     不照抄 Rust 版，按 Zig 的长处做；发现 vue-tsx-pro 的问题一起改。
  4. 要做正式的桌面文档站：和 vue-tsx-pro 一样只用组件库的组件搭，不自己画基础组件和样式（可以先临时、后期改）。
- 已定：Manifold（网格布尔运算）和 Recast / Detour（导航）都移植成 Zig（用户 2026-11-30 定，适配我们自己、不照抄），见 third-party.md；
  顺序（自己定的）：Jolt 移植做完（2026-11-30 完成）→ Manifold（2026-12-01 完成，见 design/physics/csg.md）→ 导航（2026-12-01：
  N1～N5 完成，见 design/physics/navigation.md）→ 组件库。
- 已做（用户 2026-12-02 定，2026-12-03 做完）：整理整个仓库——core / hot / kernel / math 合成核心包 `core`，gfx2d 并进 `ui`；
  manifold 分 boolean / geometry / mesh，ui 分 text / frame / overlay（`core.zig` 改名 `node_tree.zig`）；重复的函数合并
  （双向 L2 重排、下拉面板尺寸、高亮移动、列表骨架行、字段状态继承）；函数名统一成驼峰。
- 已做（用户 2026-12-02 同意提议）：行内排版（`ui/inline_flow.zig`）接整形——各文字条目拼成一段，按 UAX #14 找断点、按双向层级重排每行的片段，
  宽度用 `TextBackend.advances_fn`（可选，没给的退回逐码点量宽）给的整段前进；可编辑文字的光标定位也用整行的前进。
- 已定（用户 2026-12-03）：选项过滤的拼音匹配不做（对面 createUi 的 `textMatcher: createPinyinMatcher()`，Select / Combobox / Tree / CommandPalette
  的搜索认全拼和首字母）。这边的过滤只按字面（忽略 ASCII 大小写），文档站里对面“试试 bj”这类拼音的提示不照搬。
- **已定（用户 2026-12-03 定：按建议的第 3 种，两层）：PropertyGrid（属性面板）的数据模型**。对面是运行时的字段描述（`PropertyField`：number / bool / string / enum /
  vector / color / list / object / union / json + 使用方自己的种类）加 JSON 式的值，修改是“路径 + 值（或按原值算的函数）”，多选时不同的地方是
  `PROPERTY_MIXED`。这边有三种做法：
  1. 只做编译期反射：绑 `*T`（结构体），字段类型决定编辑器，标签、范围、单位写在 `T` 的声明里。写法最短、类型安全、零分配；
     但引擎里运行时才知道的结构（脚本组件、着色器参数、插件配置）和多选做不了。
  2. 只做运行时描述（同对面）：字段描述是数据，值是一个动态值类型（类似 std.json.Value，加 MIXED），修改发“路径 + 值”给调用方；
     编辑器、脚本、多选都能用，但普通 Zig 结构体要先转换。
  3. **建议：两层**——底层是 2（运行时描述 + 路径修改 + MIXED，Z12 的检查器、撤销按路径记录），另有一个编译期的
     `describe(T)` 从结构体生成描述、把路径修改写回 `*T`，普通结构体一行接上。代价是底层多一个动态值类型。

  已做（2026-12-03）：`kit/data/property.zig`（Field / Type / Value / Edit、apply、merge、describe / toValue / store、Owned）和
  `kit/data/property_grid.zig`（propertyGrid / propertyGridWith / propertyEditor / propertyGridOf）。更新是几种写明的运算
  （set、相对输入、只换 RGB、删一项、换种类），不是任意函数（自己定的：能序列化进撤销记录、多选时逐个套用）。
- **已定（用户 2026-12-03 定：第 2 种，内核加子树变换）：Diagram（节点图）的视口平移缩放**。已做：`raw.zoom`（同 CSS transform: scale 加
  transform-origin: 0 0）——排版不变，排完后每个节点有一个从排版坐标到屏幕的等比变换，盒子、裁剪、布局（边框、内外边距、滚动范围）、
  字号都换算到屏幕，绘制、命中、读屏、lastRect 自然一致，文字按放大后的字号重新整形；浮层靠锚点的屏幕位置放、自己不缩。
  自己定的：滚动偏移仍在排版坐标里（缩放子树里的滚动区滚轮速度跟着缩放变，节点图里用不到）。当时的三种做法：对面的节点是 HTML，整层用 CSS transform 平移缩放（文字由浏览器按缩放后的大小重画）。
  这边节点是普通节点，连线用 node.shape。三种做法：
  1. **建议：缩放就是改这棵子树的字号**（不动内核）。组件库的尺寸几乎都是 em（内边距、圆角、控件高、图标），Diagram 把视口里的字号设成
     基准 × 缩放、节点位置按缩放算成屏幕坐标，排版、命中、读屏、文字照常（文字按新字号整形，清楚）。边框、阴影这类按像素的不跟着缩
     （和地图、Figma 的细线一样，反而好看）；缩放档位取整（如 1/16），整形缓存不会无限涨。FlameChart 已经是按数据缩放，不受影响。
  2. 内核加子树变换（`raw.scale` 绕原点）：排版在局部坐标，绘制压变换，命中、lastRect、读屏包围盒都按变换换算，文字按物理像素重新整形。
     最通用（任意子树都能缩），但动到排版、绘制、命中、读屏四处的坐标系，是跨模块的大改。
  3. 子树画到离屏图像再缩放：实现简单，但放大发虚、每次缩放要重画图像，不建议。
- **已定（用户 2026-12-03 定：按建议的第 1 种，节点上挂声明式的路径）：图表、曲线、连线要的“画任意路径”的节点**。现在节点只能画盒子（底色、边框、两色渐变、网格线）、文字、
  位图和图标（`Vector`：画在正方形画布上、等比缩放、按指针缓存）。XyChart / Sparkline 的折线和面积、CurveField 的曲线、Diagram 的连线、
  FlameChart 以外的图表都要按节点的宽高不等比地画每帧都可能变的路径。三种做法：
  1. **建议：节点上挂声明式的路径**（`node.shape: ?*const Shape`，帧 arena 里）：命令同 `Vector`，坐标是节点内容盒里的逻辑像素
     （或 0～1 的比例），带描边（线宽、虚线、颜色 token）和填充（颜色 token 或两色渐变）；内核按内容的散列缓存轮廓，数据没变不重算。
     无头测试能直接查路径数据，排版、命中、读屏照旧走节点。柱子、色块、点这类矩形仍然用普通节点（能悬停、能聚焦）。
  2. 节点上挂绘制回调（`paint_fn(ctx, *Canvas, box)`）：最灵活，但测试看不到画了什么、热重载时要护住函数指针、主题颜色要组件自己解析。
  3. 不动内核，全用节点拼：柱子可以，折线只能拆成旋转的细条，面积和曲线做不了。

  已做（84c8dba）：`ui.Shape`（命令、px / fraction 单位、填充、描边的线宽和进度，颜色是 token / rgba 加不透明度）、`El.shapeLeaf`，
  轮廓按换算成物理像素后的命令散列存在画布的路径库里（描边进度按 1/32 取整）。虚线和两色渐变填充还没做（自己定的：用到再加，
  图表的虚线暂时是节点的虚线边框）。XyChart 的线 / 面积 / 点、Sparkline 已经用上。描边虚线后来做了（6fc1513，`stroke.dash`）。
- **已定（用户 2026-12-03 定：按建议的第 1 种，内核加存文件的请求队列）：图表的导出（对面 `exportable`：右上角菜单，绘图区存 PNG、数据存 CSV）和以后 Diagram 的导出**。
  自己定的细节：截图按屏幕的物理像素（这台机器 4K 200% 就是对面的两倍分辨率；不另按 2 倍重新排版），只画那个节点的子树（外面盖着的浮层、祖先的裁剪都不算），
  底色用主题的表面色；存没存成不回报给组件（同对面，失败写日志）。
  现在组件没有办法让宿主弹“另存为”、写文件（平台层已有异步的 `requestSavePath(tag, stem, extension)`，结果以 `save_path` 事件回来），
  也没有把一个节点的子树画到离屏图像的接口（`zw ui shot` 是整帧离屏画、读回、存 PNG）。三种做法：
  1. **建议：内核加“存文件”的请求队列**——组件在帧里写 `core.requestSave(.{ .stem, .extension, .content = .{ .bytes = csv } / .{ .capture = .{ .node = id, .scale = 2 } } })`，
     帧的输出带上这些请求；宿主（文档站 / 编辑器）弹另存为、拿到路径后写字节，capture 时让渲染器把那棵子树按 2 倍画到离屏图像（用主题的颜色和字体）再存 PNG。
     无头测试能直接查请求；以后 Diagram、LogView、DataTable 的导出都走它。代价：内核、宿主、渲染器三处各加一点。
  2. 只做 CSV（字节请求），PNG 不做：不动渲染器，桌面上截图用系统工具。
  3. 都不做：编辑器里的图表是看数据的，导出交给数据来源。

