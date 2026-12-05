# IDE 核心（Z12）

用户 2026-12-03 定（plan.md Z12）：编辑器是一个 IDE，核心只依赖 ui；功能由插件提供——Zig 插件（下拉补全、悬停、跳转、调试）、
接入当前的 agent（可能和 mat 有关）、图形编辑、影视创作等。**先做核心（插件接口和宿主），做完就停下，各个插件要重新和用户讨论。**

插件的做法早就定了（用户 2026-11-30，[plugins.md](plugins.md)）：编译期插件和运行期 DLL 插件一套约定（`core.kernel`），
运行期 DLL 插件“和编辑器骨架一起做”。所以 IDE 核心不另起一套，是在 kernel 上加 IDE 的贡献点。下面是自己定的做法和理由。

## 已经有的底座（组件库收尾时做的）

- 命令表 `kit.Command` / `g.commands`：菜单、工具栏、命令面板、快捷键共用一份，按焦点子树生效（`scope`）。
- 撤销 `kit.History(T)`：快照、同键合并、拖动合成一步；PropertyGrid 的 `Edit.phase`。
- 视口 `g.viewport`：宿主贴图、指针锁定。停靠布局 `g.workbench`、代码编辑器 `g.codeEditor`（补全接口 `Completion`）。

## 分层（自己定的）

```text
src/host   桌面宿主：窗口、Vulkan、字体、输入映射（按键、输入法、快捷键、指针锁定）、读屏、文件对话框、热重载循环
           ← 文档站（tools/demos/ui）和 IDE 共用；现在这些全在 tools/demos/ui/main.zig 里（891 行）
src/ide    IDE 核心：工作台外壳（菜单栏、活动栏、侧栏、编辑区标签、底栏、状态栏）和贡献点的登记表
           ← 只依赖 core（kernel、hot）、ui、kit、host；不依赖物理、导航、三维渲染
tools/ide  IDE 程序：编译期插件列表 + 启动时加载的 DLL 插件
```

理由：宿主这部分两个程序一模一样，分开写会有两份输入映射；IDE 核心不碰窗口和 GPU，可以无头测试（和组件一样用 Harness）。

## 贡献点（自己定的，参考 VS Code 的 contributes）

插件在 `init` 里向 `ide.Registry`（kernel 服务）登记，登记都挂在插件的作用域上，卸载（热重载换库）时自动撤掉：

| 贡献点 | 内容 | 谁用 |
|---|---|---|
| 命令 | `kit.Command` + 执行函数 + 生效范围（全局 / 某个视图或编辑器有焦点时） | 菜单栏、命令面板、快捷键；快捷键可在用户配置里改（`Hotkey.tryParse`） |
| 视图 | id、标题、图标、默认位置（左侧栏 / 右侧栏 / 底栏）、画的函数 `fn (ctx, g: *kit.Gui) void` | 资源管理器、大纲、输出、agent 对话 |
| 编辑器 | 认哪些文件（扩展名 / 类型）、打开 / 画 / 保存 / 关闭；每个打开的文档有自己的撤销历史和 dirty | 代码编辑器（内置一个纯文本的）、图形编辑、场景 |
| 状态栏项 | 左 / 右、优先级、画的函数 | 行列号、分支、agent 状态 |
| 设置 | 插件的 `Config`（已有：jsonc 分层、Schema 由类型生成） | 设置页用 PropertyGrid 的 `describe(T)` |

画界面就是组件库的立即模式函数，插件不学另一套 UI；状态放在插件自己的 `State` 里（热重载按字段名搬）。

## 运行期 DLL 插件（自己定的）

用 `core.hot`（Z7）：插件是一个 DLL，导出和编译期插件同样的模块约定；开发时后台 `zig build --watch`，换库时状态按字段名搬、
登记的贡献点重新登记。自带链接器的 DLL 只能装在固定地址（hot.md），所以同一时刻一个插件一个槽位。

## 进度

- [x] `src/ide`：登记表 `ide.Registry`（命令、视图、编辑器、状态栏项、主工具栏项、每帧的 tick；同名报错；挂在 `kernel.Scope` 上，
  关作用域就撤掉；`ide.RegistryPlugin` 是提供它的 kernel 插件）和外壳 `ide.shell`。`zig build test-ide`。
- [x] 界面和快捷键按 IntelliJ IDEA 新界面的习惯（用户 2026-12-04 定；键位取自 JetBrains 官方的 Windows 默认键位表）：
  - 标题栏：Lucide square-code logo、菜单（顺序同 IDEA：文件、编辑、视图、导航、代码、重构、构建、运行、工具、窗口、帮助）、标题、
    主工具栏（插件登记：Zig 插件的运行小部件——运行配置下拉、运行、调试、停止）、窗口按钮。
  - 左边工具窗口条：上面一组开关侧栏里的窗口（项目 Alt+1、结构 Alt+7），下面一组开关编辑区下面的窗口
    （查找 Alt+3、运行 Alt+4、调试 Alt+5、问题 Alt+6、构建）；窗口标题行有“隐藏”。状态栏右边：行:列、换行符、编码、语言服务器。
  换行同 IDEA：CRLF 的文件打开时换成 LF（`Document.crlf` 记下），存盘、交给 agent（ide_documents）时换回 CRLF，
  agent 经 ide_apply 给的内容也先换成 LF；编辑器只管 `\n`（自己定的：行尾的 `\r` 会被文字排版当换行，把行撑成两倍高、和行号错位，
  在编辑器里处处提防 `\r` 不如在文档这一层统一换掉）。
  - 外壳的键：查找动作 Ctrl+Shift+A、保存 Ctrl+S、关闭标签页 Ctrl+F4、隐藏所有工具窗口 Ctrl+Shift+F12；
    导航：后退 / 前进 Ctrl+Alt+← / →（跳转前的位置进历史：跳到定义、点问题、切标签、转到行……）、最近的文件 Ctrl+E、转到行:列 Ctrl+G、
    转到文件 Ctrl+Shift+N（资源管理器登记）。跳转框是通用的：插件调 `Registry.pickPlace(标题, 位置)`，外壳画成命令面板、边输边筛。
  - Zig 插件的键：声明 Ctrl+B（及 Ctrl+点击）、快速文档 Ctrl+Q、参数信息 Ctrl+P、查找用法 Alt+F7、重命名 Shift+F6、格式化 Ctrl+Alt+L、
    文件结构 Ctrl+F12、下一个 / 上一个问题 F2 / Shift+F2、构建 Ctrl+F9、
    运行 Shift+F10、调试 Shift+F9、重新运行 Ctrl+F5、停止 Ctrl+F2、继续 F9、单步 F8 / F7 / Shift+F8、断点 Ctrl+F8。
  - 代码编辑器的行编辑（kit code_editor）：Ctrl+D 复制行、Ctrl+Y 删行（重做只认 Ctrl+Shift+Z）、Alt+Shift+↑↓ 移行、Ctrl+Shift+J 合并行、
    Ctrl+Shift+U 切换大小写、Shift+Enter / Ctrl+Alt+Enter 下面 / 上面另起一行、Ctrl+W / Ctrl+Shift+W 扩大 / 缩小选区。
  - 代码辅助（编辑器通用的接口 + Zig 插件的 assist.zig）：参数信息（Ctrl+P，打了开括号自动弹；浮在调用上面、当前参数加粗）、
    光标所在标识符的用法高亮（写入处另一种底色，颜色来自配色方案）、Alt+Enter 意图动作（ZLS 的快速修复、整理导入、字符串互换）。
    自己定的：ZLS 的 codeAction 把整个文件的快速修复都给出来，按修改离光标不超过 2 行筛（“丢掉这个值”插在声明的下一行）。
    插件改当前文档（格式化、改名、意图动作）都经编辑器的 replace_with：算一步用户修改，能撤销、改到的行闪一下。
  - 悬停 / 快速文档：签名等宽逐行、文档注释用正文字体（ZLS 的 Markdown 按代码围栏分开）。
  - 行号栏：断点是实心红圆、当前执行行是警示色箭头（行号左边一列，按行高居中）；调试器把断点挪到别的行时标记跟着挪。
  - 调试工具窗口（底部）：左边竖排重新运行 / 继续 / 暂停 / 停止，上面“调试器 / 控制台”和单步按钮，帧（“函数:行, 文件”）
    和变量（局部变量直接列在顶层、“名字 = 值”、顶上计算表达式）左右并排。
- [x] `src/host`：从 tools/demos/ui/main.zig 抽出桌面宿主（root.zig 的 `host.run(Ui, init, options)`、input.zig 输入映射、graphics.zig 显卡对象），
  应用模块的约定写在 root.zig 文件头；文档站的 main.zig 只剩一句 `host.run(panel, ...)`。`zig build test-host`。
- [x] `tools/ide`：IDE 程序（`zig build run-ide`）——编译期插件表（登记表 + 资源管理器 + 代码编辑器）按 kernel 生命周期启动；
  插件和外壳不碰文件系统（资源管理器 `Registry.requestOpen`、保存命令 `Shell.takeSave`，由 app.zig 读写）。截图看过、验证层 0 报错。
- [ ] 运行期 DLL 插件：第三方插件的 DLL 接口（ABI 怎么定、同时加载几个、和编译期插件怎么切换）留到插件讨论；
  开发时整个 IDE 界面应用可以像文档站一样整体热重载（host.Options.hot）。

## Zig 插件

用户 2026-12-04 定：
- 协议客户端是**独立的通用插件**：LSP、DAP 各一个，Zig 插件依赖它们、只管配置 ZLS 和 CodeLLDB（以后别的语言复用）。
- 调试用 **IDE 自己的 DAP 客户端**（Zig 写，接 CodeLLDB；PDB 修补从 mat 移植），不经 mat。
- 第一轮**一口气做到调试**：诊断、补全、悬停、跳转、引用、改名、大纲、格式化，构建面板，断点 / 单步 / 调用栈 / 变量。

自己定的：
- 语言功能走 ZLS 0.17.0（和 Zig 0.17.1 配套，本机已装），不自己做分析。
- 代码位置：`src/plugins/` 下每个插件一个包——`lsp`、`dap`（协议）、`zig`（语言）；两个协议共用的
  Content-Length 分帧和子进程传输放在 `devtools.rpc`（`src/devtools/`，和伪终端、Zig 工具链封装一个包，2026-12-05 整理）。资源管理器、代码编辑器这两个内置插件从 tools/ide 搬过去。
- 子进程的输出在后台线程读、放进队列，界面每帧取（有消息时叫醒界面），界面不等。
- 文档同步先用整篇（didChange 带全文），慢了再换增量。

进度（2026-12-04）：
- [x] `rpc`（子进程 + Content-Length 分帧）、`lsp`（Client + kernel 插件 Servers），接本机 ZLS 的测试通过。
- [x] CodeEditor 的 diagnostics / hover / definition_at / markers / gutter_clicked / fill。
- [x] Zig 插件：诊断、补全、悬停、跳转、大纲、引用、改名、格式化、断点标记、构建面板（zig build + 编译错误跳转）。
- [x] 对照 ZigBrains（`C:\code\refs\ZigBrains`，用户 2026-12-04 给的参考）补的：
  - 行号栏的运行标记：顶层的 `test` 和 `pub fn main` 旁边绿色 ▶，点了选运行 / 调试（run.zig）。步骤按构建图找
    （`devtools.toolchain.build_graph`：经 Zig 0.17 的构建系统协议 `zig build --listen=-` 拿配置文件，用 std.Build.Configuration 读，同 ZLS 的 bsp.zig）：
    测试归到根源文件目录包含它、目录最深的测试步骤，项目有 `-Dtest-filter` 时只跑那一个；main 归到 exe 的根源文件就是它的运行步骤。
    自己定的：找到就把选中的运行配置换成它（同 IDEA 从标记建临时配置），重新运行、调试都跟着；找不到时同 ZigBrains 直接 `zig test / zig run <文件>`。
    ZigBrains 自己的构建步骤映射还是 TODO（它只会 `zig test <文件>`，文件用到 build.zig 的模块时编不过）。构建图启动时读一次，
    build.zig 改了会自动重读（见下）。
  - 编辑辅助（kit code_editor）：Ctrl+/ 行注释、Ctrl+- / Ctrl+= 折叠、Enter 的括号缩进和 Zig `\\` 多行字符串续行；
    快捷键表加了主键盘的符号键（`/ \ - = , . ; ' \` [ ]`，按物理键位）。
  - 问题来源：`Registry.addProblems`，Zig 插件把 ZLS 的诊断登记上（agent 的 ide_diagnostics 用）。
  - 没跟的：ZLS / 工具链下载和设置页（只做这台机器）、direnv、新建项目向导、字符串里的语言注入。
    字符串引号 / 多行互换的意图动作由 ZLS 的 codeAction 给（Alt+Enter）。
  - 项目树的“外部库”（同 IDEA 的 External Libraries）：Registry 加了 `addLibraryRoot`，Zig 插件登记 zig.exe 旁边的
    `lib/std`（“Zig 标准库”）和 build.zig.zon 里取到了的依赖（全局缓存 `p/<hash>`，`devtools.toolchain.locate.libraries`）；
    项目树最后一项“外部库”，展开看各个库，里面的文件双击打开。
  - build.zig / build.zig.zon 改了自动重读运行配置和构建图（每 2 秒看一眼修改时间），不用重启 IDE。
  - 运行 / 调试输出里双击（或 Enter）带 `路径:行:列` 的行跳过去（同 ZigBrains 的 ZigSourceFileFilter；
    `devtools.toolchain.diagnostics.findLocation` 认编译错误、栈回溯、测试失败的位置，kit.log_view 的返回值加了 activated）。
- [x] 项目树（tools/ide/explorer.zig）换成组件库的树：展开箭头、缩进参考线（kit.tree 的 guides，用户 2026-12-04 要求）、
  带颜色的文件类型图标、键盘导航；点一下选中，双击或 Enter 打开（同 IDEA）。
- [x] 调试（自己定的做法，照 mat 的 src/debug 踩过的坑）：
  - 传输走 TCP：`codelldb.exe --port N`（Windows 上被调试的程序继承 CodeLLDB 的标准输出，走 stdio 会和 DAP 混在一起）；
    `rpc.Transport.spawnTcp`（同样的 Content-Length 分帧），适配器的标准输出就是程序的输出（进调试控制台）。
    CodeLLDB 在 `%LOCALAPPDATA%\my-agent-tools\adapters\codelldb\extension\adapter\codelldb.exe`。
  - 调试构建（`src/devtools/toolchain/debug_build.zig`）：自带后端在 Windows 上不写调试信息，而 zig build 没有“只打印命令不执行”的开关（跑运行步骤会把程序跑一遍），
    所以 build.zig 给每个程序和库测试配了只编译的 `build-<名字>`（run-ide → build-ide，test-kit → build-test-kit）。
    流程：`zig build build-<名字> --verbose` 取最后一条 `zig build-exe` / `zig test`（还原引号和八进制转义）→
    换 `-fllvm -flld`、输出到 `.zig-cache/ide-debug/`、测试加 `--test-no-exec`，在后台重编 → 修补 PDB（`toolchain/pdb.zig`，从 mat 的 zig_pdb.rs 移植：
    Zig 0.17 把 void 返回写成 T_NOTYPE，LLDB 认不出这些函数、看不到局部变量）。
  - DAP 客户端（`src/plugins/dap.zig`，kernel 插件 Sessions 每帧 poll）：initialize →（答复后）launch → initialized 事件时
    按文件 setBreakpoints、configurationDone → stopped 时自己取 stackTrace、默认选第一个有源码的帧、取 scopes 和各作用域的 variables。
    停下时取来的东西在一个 arena 里，继续运行就扔掉（代号加一，晚到的旧答复不要）。适配器反过来的请求一律答不支持。
    launch 的 preRunCommands 导入 `lldb_zig.py`（切片、可空、错误联合、ArrayList 的显示格式，来自 mat 的 mat_zig.py）。
  - 界面（`src/plugins/zig/debug.zig`）：底部“调试”工具窗口（布局和键位见上面“进度”里的 IDEA 一条）；停住时打开源码、
    用 CodeEditor 的 current 标记标出当前行；调试中开关断点马上发给调试器。调哪个步骤、程序参数跟着标题栏的运行配置（`zig build -l` 里的步骤）。

## 开发循环（改 IDE 代码到看到）

现状（2026-12-05 量，调试构建）：
- **热重载**：`zig build run-ide -Dhot=true`。改 IDE 的代码（外壳、插件、组件库）保存到换上新界面 1.1～1.3 秒（增量编译约 0.5 秒、
  换库含插件重启 0.56～0.62 秒；连续换 3 次都好），打开的文档、没保存的内容、光标、工具窗口都留着。
  后台构建是常驻进程（[hot.md](hot.md)）：开机后第一次启动要等插件从头编好 100～150 秒（窗口里是加载页），
  之后关了再开接上它、先装上次的插件，从 `zig build run-ide -Dhot=true` 到能用 4.2 秒，接上后改一行仍是 1.1 秒。
  常驻的编译器进程常驻内存约 430 MB（提交 2.7 GB）。
  `-Dhot=true -Dllvm`：插件也走 LLVM，有调试信息、出错时有栈，换一次库要重编几分钟，只在查崩溃时用。
- 不开热重载：冷编 48 秒，常驻的 `zig build build-ide --watch -fincremental` 第一次 80 秒、之后改一行 0.7 秒
  （不带 `--watch` 加 `-fincremental` 反而每次 77 秒）；重开后按会话恢复。
- 会话（tools/ide/session.zig）：打开的文档（含没保存的内容）、当前标签、光标、左侧 / 底部工具窗口和尺寸，
  写进 `%LOCALAPPDATA%\zig-world\ide\sessions\<工作目录的散列>.json`，退出和换库前存、启动时读回。

- 启动到能用（调试构建、默认开 Vulkan 验证层）：进程启动到控制端口打开 2.8～3.2 秒、到界面画出来 3.6～5.0 秒（离 plan §2 的 0.5 秒很远，另外查时间花在哪）。

做法（自己定的）：进程内的“热重启”。热重载难在运行中的状态挂在旧代码上（后台线程、长期保存的回调、类型可能变了的堆对象），
自带链接器的 DLL 又必须先卸旧库（[hot.md](hot.md)）。所以整个 IDE 界面应用（外壳和插件，`tools/ide/app.zig` 这个模块）编成一个 DLL，
窗口、Vulkan 设备、字体、画布留在宿主 exe；换库前（插件的 `unloading` 钩子）存会话、关外壳、`kernel.stop()`（每个插件停线程、撤登记、关子进程），
换库后第一帧照常启动、读回会话。不按字段名搬状态：留下来的只有会话数据和路径字串，类型怎么改都不怕。
IDE 自己的控制端口工具（`ide_documents` 等）开着热重载时经插件的 `control` 钩子转。
代价：ZLS 这类子进程每次换库跟着重启，诊断晚一两秒；宿主和插件共用的结构（上下文、组件库的数据结构）变了时新库装不上，
出“要重启”的提示、继续用旧版，重开后按会话恢复。
只改组件库的组件和样式时，文档站 `zig build run-ui-demo -Dhot=true` 换得更快（350～476 ms），无头的 `zw ui shot` 也能截图看。

## agent 插件

用户 2026-12-04 定：mat 用 Zig 重写、放进 zig-world，IDE 当 MCP 服务端；Rust 插件暂时不做。方案和进度见 [agent.md](agent.md)。

## 控制端口（agent 不用 computer-use 也能看和操作）

用户 2026-12-04 要求：编辑器接读屏树和截图，方便 agent 不用 computer-use 也能操作。自己定的做法：
- `src/host/control.zig`：宿主在 127.0.0.1 的空闲端口上听（`host.Options.control`，IDE 默认开；别的程序设环境变量 `ZW_CONTROL=1`），
  端口写进发现文件 `%LOCALAPPDATA%\zig-world\control\<应用>-<进程号>.json`。协议同 mat 工作进程（一行一条 JSON-RPC：
  initialize、tools/list、tools/call）。
- 工具：`ide_tree`（读屏树，和 Windows UIA 看到的是同一棵，带 #id，可按字过滤；多行或很长的值只显示开头）、
  `ide_screenshot`（下一帧的画面存 PNG；编码在后台线程、用快的 RLE 压缩，4K 窗口一张约 0.75 秒，原来 2.9 秒且卡界面；
  看动画：`frames` + `step_ms` 或 `times` 按界面时钟的时刻截多帧，`sheet` 拼成一张接触表）、
  `ide_clock`（界面时钟：暂停、步进、拨到某个时间；停着时动画和过渡不动，截图是确定的时刻、和机器快慢无关）、
  `ide_click` / `ide_focus` / `ide_set_value` / `ide_expand`（读屏动作，目标写 #id 或名字）、`ide_type`、`ide_key`（"Ctrl+B"、"Shift+F9"）、`ide_pointer`。
- 操作合成成平台事件插进宿主的事件流，和真实输入走同一条路；等处理它们的界面建完两次再回复（回复时界面已经是操作后的样子）。
- mat 里 `mat ide` 列出开着的程序和工具，`mat ide_tree '{}'` 转给最新的那个（`MAT_IDE_APP` 按应用名挑）。
- 应用自己的工具：程序的 Ui 声明 `control_tools`（tools/list 里加的几项 JSON）和 `controlCall`（界面线程里先问它，不认的再走宿主的）。
  IDE 用它提供和 agent 配合的 `ide_documents` / `ide_apply` / `ide_reveal` / `ide_diagnostics` / `ide_activity`（`tools/ide/agent.zig`，见 agent.md 阶段 6）。

## 后续计划

用户 2026-12-04 要求纳入（对照 IDEA）：
- [x] 项目树和标签页的**文件类型图标**（`src/ide/file_icon.zig`：Lucide 图形 + 主题颜色，按文件名 / 扩展名；
  文件夹按 IDEA 的习惯标出源码根、测试、第三方 / 构建产物、文档）。
- [x] **Git 可视化**（`src/plugins/git`：`repo.zig` 后台跑 git 命令行并解析、`graph.zig` 提交图分道、`diff.zig` 逐行比较、`root.zig` 界面）：
  标题栏分支小部件（领先 / 落后，点开签出）；底部 Git 工具窗口 Alt+9（分支 | 带提交图的日志、按文字 / 哈希 / 作者过滤 |
  说明和改动的文件、点文件看差异）；提交工具窗口 Alt+0 / Ctrl+K（勾选、说明、提交 / 提交并推送、看差异）；Git 菜单推送 Ctrl+Shift+K、
  更新 Ctrl+T、获取；编辑器行号栏的改动标记（HEAD 内容和缓冲区比，打字就更新）。
  自己定的：更新用 `pull --ff-only`（分叉了报错、不替用户选合并还是变基）；提交是 `add -A -- 勾选的` 再 `commit -- 勾选的`；
  状态每 5 秒刷新；日志取最近 2000 个。
  用户 2026-12-04 要求补全（对照 IDEA）后加了：日志里提交的右键菜单（复制修订号、优选、签出修订、重置到此处的软 / 混合 / 保留 / 硬、
  还原、撤销（只有没推送的 HEAD，改动和说明回到提交窗口）、编辑消息、推送到此、新建分支 / 标记、
  转到父 / 子提交）；分支和标记的右键菜单（签出、从它新建分支、合并到当前、把当前变基到它、推送、重命名、删除；单击不再签出，双击才签）；
  提交窗口的全选、修正（amend，说明空着时取上一次的；修正后推送用 --force-with-lease）、文件的右键菜单（显示差异、打开、回滚）；
  提交详情改成上面改动的文件树（kit.tree + 参考线，只套一层的目录连成“docs\design”，目录后面写文件数）、下面说明。
  会丢东西的（硬重置、删除分支 / 标记、回滚）先问，要名字的弹输入框；都用 kit.Confirmer（给它加了 initial / single_line）。
  再加的：复制为补丁（format-patch 放进剪贴板）、与本地比较（详情面板列出和工作区不同的文件树，点文件看这个提交到工作区的差异）、
  删除提交（当前分支上不是合并的，rebase --onto 父提交 它，先问）；日志工具栏显示上一个操作的结果（失败红字，悬停看全文）。
  改写旧提交（同 IDEA 日志里的编辑消息、压缩）：当前分支上、到 HEAD 一路没有合并提交的提交能“编辑提交消息…”
  和“与父提交合并…”（消息预填两个的、可以改）。HEAD 直接 `commit --amend --only`；更早的用不开编辑器的交互式变基：
  `-c sequence.editor="sed -i <行>s/^pick/<动作>/" -c core.editor=true rebase -i --autostash HEAD~n`，合并是先 fixup 进父提交、
  再在合起来的提交上 edit 停下、`--amend` 改消息、`rebase --continue`。自己定的：不做 IDEA 那样的交互式变基对话框
  （拖动重排、一次改多个），两个最常用的操作做成右键菜单项就够了；序列编辑器用 Git for Windows 自带的 sed，不自己写脚本。
  中途冲突时停下、工具栏显示 git 的提示（解决后 rebase --continue 或 --abort）。
  以后可以加：按分支 / 日期 / 路径过滤、日志翻页、左右对照的差异、变基进行中的状态和继续 / 放弃按钮。
- [x] **Markdown / JSON 等编辑器支持**（用户 2026-12-04 要求）：
  - [x] Markdown 高亮（`code_block.zig` 的 markdown：标题、列表、引用、表格、行内代码、链接、强调记号；代码围栏里的 zig / ts / json 按那个语言高亮），
    JSON 沿用已有的高亮；通用编辑器按扩展名选语言。
  - [x] Markdown 预览（IDEA 的“编辑器 | 分屏 | 预览”三档，默认分屏）：组件库新加 `kit/display/markdown.zig`（标题、段落、嵌套列表和任务框、
    引用、代码块、表格、分隔线，行内代码 / 加粗 / 斜体 / 删除 / 链接）；点站内链接按文档所在目录打开文件。还没做：图片（现在显示成链接）、
    锚点跳转、编辑器和预览同步滚动；预览里代码块下面多一截空白（要查 code_block 的高度）。
  - [x] JSON：按 `$schema` 做校验、补全和悬停说明（`src/plugins/json.zig`，支持的 schema 写法见文件头）；折叠沿用编辑器的。
    还没做：格式化、http 的 schema、pattern / 范围 / 格式的校验。
  - [x] 状态栏的语言跟着当前文件（Zig 文档 Zig 插件画、其余通用编辑器画：行:列、换行符、编码、语言）。
- [x] **主题和代码高亮配色**：支持 [JetBrains/rider-theme-pack](https://github.com/JetBrains/rider-theme-pack) 里的主题，特别是代码高亮要做好。
  做完了（自己定的，用户 2026-12-04 让无人值守时自行决断，按下面的方案 1～3）：颜色令牌扩了 22 个；ZLS 语义高亮；
  `src/ide/jetbrains_theme.zig` 转换 20 套界面主题和 11 套配色方案；视图菜单“切换主题…”，选择记在 `%LOCALAPPDATA%\zig-world\ide\settings.json`；
  宿主按应用给的 `ctx.loaded_theme` 画。还没做：字重 / 斜体（FONT_TYPE，分段只带颜色）、界面主题和配色方案分开选。原方案：
  它（Apache 2.0，已克隆到 `C:\code\refs\rider-theme-pack` 看过）有 20 套界面主题 `*.theme.json`（Rider / ReSharper / Visual Studio / Visual Assist /
  Melon × Dark / Light / Day / Night；颜色写成 `$变量` 引用）和 11 套编辑器配色 `colorSchemes/*.xml`（IDEA 格式：`colors` 里是编辑器各处的颜色，
  `attributes` 里是 `DEFAULT_KEYWORD`、`DEFAULT_PARAMETER`、`DEFAULT_INSTANCE_FIELD` 这类语法类别的前景 / 字重 / 波浪线）。
  方案（待用户定，要扩 ui 的颜色令牌）：
  1. 代码高亮令牌从 6 个（`code_keyword` 等）扩到约 22 个，分类照 IDEA 的 DEFAULT_* 属性：关键字、字符串、转义、数字、常量、行注释、文档注释、
     函数声明、函数调用、类型、枚举成员、命名空间、参数、局部变量、字段、全局变量、内建（@import 等）、标签、运算符、括号标点、标签名、属性名；
     另加编辑器颜色令牌：编辑区底色、行号栏底色、行号 / 当前行号、当前行底色、选区、缩进线、增 / 改 / 删行标记。亮暗两套默认值沿用现在的色阶。
     （另一个做法是不动 ui 令牌、给 CodeEditor 单独一张配色表，分段带原始颜色；但主题文件要另开一节、代码块组件用不上，不推荐。）
  2. 主题包进 `third_party/rider-theme-pack/`（只要 theme.json、colorSchemes、LICENSE）；自己写转换：theme.json（解 `$变量`）→ 界面颜色令牌，
     配色 xml（自己写的小 XML 读取，处理 `baseAttributes` 继承和 `parent_scheme`）→ 代码 / 编辑器令牌，得到 `kit.LoadedTheme`，和现在的 jsonc 主题走同一条路。
  3. 语义高亮：LSP 客户端加 `textDocument/semanticTokens/full`（文字变了再请求），Zig 插件把 ZLS 的标记类型和修饰（declaration、static……）
     映射到上面的令牌，盖在词法高亮上（没回来时先显示词法的）。
  4. IDE 设置里像 IDEA 一样分“界面主题”和“编辑器配色方案”，切换即生效；对照 Rider 的截图和同一份代码看颜色对不对。

## 待用户定（插件讨论时）

- IDE 里的对话面板（后面跑 Claude Code）要不要做、什么时候做。
- 图形编辑、影视创作插件的范围。
