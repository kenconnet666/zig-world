# Zig World

用户 2026-11-30 定：引擎和编辑器改用 **Zig 0.17.1** 重新做，仓库在 `C:\code\zig-world`。
前身是 Rust 的 world_engine（`C:\code\world_engine`，冻结为参考），再往前是 C# + Vulkan 的 WorldEngine（`~\RiderProjects\WorldEngine`）和 TS + WebGPU 的 stride-ts（`C:\code\stride-ts`）。
为什么换 Zig、量过什么，见 [docs/plan.md](docs/plan.md) §1。

开工前先读：
- [docs/plan.md](docs/plan.md)：**总体规划**：用户定的、目标和量化指标、架构和目录、阶段（Z0～Z12）和验收、待用户定的事。
- [docs/third-party.md](docs/third-party.md)：第三方代码的规矩（移植成 Zig 优先、源码进仓库、记上游）和清单。
- [docs/conventions.md](docs/conventions.md)：Zig 代码的写法约定：组件写法、内存和生命周期、错误处理、接口（多实现）、注释和提交。
- [docs/environment.md](docs/environment.md)：这台机器、工具链、Zig 在 Windows 上踩过的坑。
- skill `zig-0.17`（`~/.claude/skills/zig-0.17`）：Zig 0.17.1 的语言、标准库、构建系统和旧版的不同（对照源码核实过）；写 Zig 前看，发现新的差异就补进去。
- [docs/design/cli.md](docs/design/cli.md)：调试命令行 `zw`（`zig build zw -- <组> <命令>`）：无头看界面节点树 / 属性 / 读屏树、和 vue-tsx-pro 对照、离屏截图、显卡和主题信息。调试时先用它，缺的功能加进去，不自己写临时脚本。
- [docs/design/ide.md](docs/design/ide.md)、[docs/design/agent.md](docs/design/agent.md)：IDE（核心 + 插件：LSP / DAP / Zig）和 agent（mat 用 Zig 重写、IDE 当 MCP 服务端）的方案和进度。
- [docs/design/ui.md](docs/design/ui.md)：界面内核和组件的写法（Div 分组属性、配方、档位、主题、上下文、虚拟化）和构建阶段的实测数字。

项目约定（用户另有指示时以新指示为准）：
- 和用户用中文沟通。Git 提交说明、代码注释（含 `///`、`//!` 文档注释）、项目文档、测试名用中文。标识符、文件名、路径、运行时的报错和日志用英文。保留上游原始署名和许可声明。
- 尽量自己用 Zig 写；用到第三方代码时**克隆进仓库**（`third_party/`），优先**移植成 Zig**，只有少量必须的其他语言（着色器用 Slang；体量很大的 C/C++ 库按 docs/third-party.md 例外处理）。
- 只实现**这台电脑**（Windows 11、Vulkan 1.4、AMD RX 9070 GRE、4K 120 Hz）；平台、图形后端**留接口**（WebGPU、其他平台的 Vulkan 等），但不写别的实现，也不付运行时代价（编译期选定实现）。
- 工作区检索、读文件、批量修改和跑命令用 `mat` MCP（`C:\code\my-agent-tools`）：搜代码用 `search`（几个查询一次发），读多处用 `read_many`，改文件用 `edit_many`，命令用 `pwsh`（构建、测试放后台）。工具不顺手时改进工具本身。
- 开发构建用增量编译、**不走安装步骤**（Windows 上安装步骤复制 exe 很慢，见 docs/environment.md）。
- 先弄清现状再动手，参考成熟实现（`C:\code\refs`），查官方文档和 Zig 0.17.1 源码（完整源码 `C:\code\refs\zig-0.17.1`，标准库也在 `%LOCALAPPDATA%\zig\0.17.1\lib`），不凭印象；修根因；看到的问题顺手修，在总结里列出。
- 大的架构取舍、改公共接口、跨模块的重构，先给方案和取舍，等用户定。
- "用户定"只写用户自己说过的；自己做的决定写"自己定的"，记进文档并写理由。
- 说完成之前要实际跑过、看过、量过；性能结论记数字。量帧时间、GPU 时间时机器上别的东西不能同时占显卡。
- 文档只留结论，被取代的内容改写原处；整理和功能改动分开提交；做到一个阶段就提交。
- 按组件和职责整理文件层级；一个文件把一个组件讲完；文件夹里少于 3 个文件时合并或上提。
