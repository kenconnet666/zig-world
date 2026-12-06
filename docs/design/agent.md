# agent：mat 用 Zig 重写，和 IDE 深度结合

用户 2026-12-04 定：
- my-agent-tools（mat，`C:\code\my-agent-tools`，约 1.25 万行 Rust）用 Zig 重写，**代码放进 zig-world**；原仓库冻结作参考（同 world_engine）。
- **IDE 当 MCP 服务端**：IDE 开着时 Claude Code 的工具直接操作 IDE（未保存的文档、IDE 的 ZLS / CodeLLDB 会话、界面树和截图）；
  IDE 没开时 mat 独立跑。对话面板以后再说。
- Rust 插件暂时不在目标范围。
- 做好后用户卸载旧插件、装新的，需要时帮着重启 Claude Code。

## 架构（自己定的）

```
Claude Code ──stdio MCP──▶ mat.exe（启动器：稳定的入口、热升级、新协议和后台任务）
                              │
                ┌── IDE 开着这个工作区 ──▶ 本机套接字 ──▶ IDE 的 agent 插件（同一套工具，跑在 IDE 进程里）
                └── 没开 ──▶ 本进程里的工作线程直接做
```

- **一套工具，两个宿主**：工具在 `src/agent/` 做成库（不依赖窗口和 GPU），mat.exe 和 IDE 的 agent 插件都链接它。
  工具通过一个接口拿“工作区”：独立时是磁盘，在 IDE 里是 IDE 的文档（开着的文件读写走缓冲区、改完 IDE 立刻看到）。
- **复用已有的包**：`devtools.rpc`（子进程、分帧、TCP）、`lsp`（重构走它）、`dap` + `devtools.toolchain` 的 `debug_build` / `pdb`（调试走它们）。
- **和现在的 mat 兼容**：工具名、参数、结果的文字格式不变，my-workbench（Claude Code 的界面插件，TS）、my-lsp、skill 文档照用；
  替换就是把登记给 Claude Code 的可执行文件换掉。
- **IDE 独有的工具**（IDE 开着时才有，工具列表变化通知客户端）：打开文件并跳到位置、IDE 里的诊断、界面节点树 / 读屏树、
  截图、跑 IDE 命令、看和驱动当前的调试会话（和用户看到的是同一个）。
- 协议：MCP 2026-07-28（`server/discover`、tasks 扩展、工具列表变化的订阅），兼容老的 initialize 握手；
  stdio 上一行一条 JSON。参数的 JSON Schema 从 Zig 类型在编译期生成（字段注释用 `docs` 表，同组件的写法）。
- 热升级照旧：启动器常驻，发布新版时会话中途换到新工作进程（做法照 mat 的 launch.rs）。
- 第三方：Rust 版用的 ignore / globset（.gitignore）、regex、vt100（终端屏幕）、portable-pty（ConPTY）在 Zig 里自己写或移植，
  按 third-party.md 的规矩（正则引擎先找成熟的 Zig / C 实现对照）。

## 阶段

每一步做完都能单独用（mat.exe 可以先登记成另一个名字试用），和 Rust 版对照同一组调用的输出。

1. **框架**：MCP 服务端（stdio、新老协议、tasks）、工具登记表和参数 Schema 生成、启动器和热升级、工作区接口（磁盘实现）。
2. **文件**：search（常驻缓存、.gitignore、多查询、正则、跨行）、read_many、edit_many、file_health、duplicates。
3. **命令**：pwsh（常驻会话、输出折叠、后台任务）、ports / kill_process、term_*（ConPTY + 屏幕解析）、tasks。
4. **检查**：check、lint（zig / cargo / tsc 的诊断解析和去重）。
5. **重构和调试**：refactor（走 lsp 包：zls、rust-analyzer、tsc --lsp）、debug_*（走 dap 包：CodeLLDB、js-debug）。
6. **接 IDE**：IDE 的 agent 插件（工具库跑在 IDE 里、工作区接口接 IDE 的文档）、mat.exe 发现 IDE 并转发、IDE 独有的工具。
7. **替换**：用户卸载旧的 mat、装新的；skill 文档（my-agent-tools）改成指向新源码。

## 进度

- [x] 1 框架（`src/agent`，`zig build test-agent`；可执行文件 `tools/mat.zig`，`zig build run-mat -- tools`，发布用 `zig build mat-release`）：
  - `tool.zig`：工具登记，参数 Schema 从 Zig 类型编译期得出（字段说明在 `docs` 表、旧名字在 `aliases`）；字符串化参数还原、不认识的参数提一句；
    `ctx.fail` 给人看的错误；按类型懒建的共享服务 `ctx.service(T)`。
  - `workspace.zig`（根目录、路径）、`tasks.zig`（mat 自己的后台任务和 `tasks` 工具）、`worker.zig`（老协议 MCP 工作进程、`mat_info`）、
    `protocol.zig`（新协议和 tasks 扩展）、`launch.zig`（启动器、`install`、hold、关闭即结束的作业对象）。
  - 实测：老协议 `serve`、启动器的 `server/discover` / 版本错误 / `tools/list` / `tools/call` / 订阅、热升级换版（工具列表没变不通知）。
  - 后台任务两条路（自己定的）：客户端在请求上声明了 tasks 扩展（2026-12 起的桌面版）时，慢调用（构建、测试、安装、整套测试
    之类的慢 check）一开始就回客户端的原生任务；界面上点「转到后台」（my-workbench 发 `tasks {detach}`）时启动器把声明了的在途调用
    就地转成原生任务（调用的回复还没发出去，换成建好任务的回复），结果走客户端自己的通知和任务面板。没声明的客户端才用 mat 自己的
    任务表，做完由 my-workbench 以「[后台任务完成]」送回会话（启动器把这些请求的 id 写进 `requests` 点名给工作进程，原生任务它不碰）。
  - 自己定的：安装目录默认 `%LOCALAPPDATA%\zig-world\mat`，和 Rust 版分开（写 Rust 版的 current.txt 会让正在用的 Rust 启动器中途换过来）；
    判断慢命令按词做（规则同 Rust 版的正则，另加 zig build / test）。
- [x] 2 文件（`src/agent/files/`；测试共用 `tool.Fixture`）：
  - [x] `regex.zig` 自己写的正则（Pike VM）；`text.zig` 文本读写（BOM、换行、二进制、原子写）；`walk.zig` 遵守 .gitignore 的遍历和 glob。
  - [x] `read.zig` read_many、`edit.zig` edit_many、`search.zig` search（输出格式同 Rust 版）。
    自己定的：search 先单线程、正则逐行跑；大仓库慢了再加 Rust 版的多线程和整篇预筛。read_many 的类型提示（hints）等阶段 5。
  - [x] `health.zig` file_health、`duplicates.zig` duplicates。
- [x] 3 命令（`src/agent/shell/`）：
  - [x] `pwsh.zig` pwsh（常驻会话、输出折叠、后台一次性会话）、`procs.zig` ports / kill_process（还有共用的 splitArgs、capture）。
  - [x] `term.zig` term_start / term_send / term_view / term_stop（会话表带引用计数，和调试会话共用 `registry.zig`；开着时报 hold 不换版）。
    伪终端和屏幕模拟是 `devtools.term`（`src/devtools/term/`：`vt.zig` VT100 / xterm 常用子集、`pty.zig` ConPTY、`keys.zig` 按键），
    以后 IDE 的终端工具窗口也用。自己定的：屏幕模拟自己写（只管文字不记颜色，对照 libvaxis 的解析器状态机），
    不移植 vt100 crate：要的只是文字屏幕，小而好测；IDE 的终端要颜色时再给 Cell 加属性。
- [x] 4 检查（`src/agent/check/`）：`check.zig` check（cargo 的 JSON、zig、结果按文件分组）、`tsc.zig`（TS 7 的 tsc、monorepo 各包并行）、
  `lint.zig` lint（git 里改过的文件；prettier、oxlint / eslint、cargo fmt、zig fmt --ast-check）。
  zig 诊断的解析和找 zig / zls 放在 `devtools.toolchain`（`diagnostics.zig`、`locate.zig`），IDE 的构建面板和找工具链也用它们。
- [x] 5 重构和调试：
  - [x] refactor（`src/agent/refactor/`）：`lsp.zig` 同步的语言服务器（按语言、根目录常驻；分帧复用 rpc.Transport，
    给它加了按 futex 等新消息的 waitMessage；一个服务器的请求排队）、`edit.zig` WorkspaceEdit 的计算和写入（UTF-16 位置、
    保留 CRLF / BOM、文件操作的顺序、预览）、`zig_imports.zig`（挪 Zig 文件时改相对 @import）、`refactor.zig`
    （rename / move / actions / source / ssr）。zls 打开文件后要等它加载构建配置（$/progress），不然跨文件的引用查不到。
  - [x] read_many 的类型提示（`refactor/hints.zig`；服务器没开着就后台起，这次先不给）。
  - [x] safe_delete / unused（`refactor/declarations.zig`；Zig 的 unused 按文本数）。
  - [x] TS 专用的 move_symbol（`refactor/move_symbol.zig`：剪下声明接到目标文件、改引用它的导入 / 再导出、带上要的导入、
    源文件里被用到的声明加 export）。
  - [x] debug_*（`src/agent/debug/`）：`session.zig` CodeLLDB 的 DAP 会话（TCP 复用 rpc.Transport，一个线程取事件和输出，
    工具调用的请求同步等答复）、`view.zig`（状态、折叠库帧的调用栈、源码、变量、新输出）、`debug.zig`（七个工具；Zig 先用
    devtools.toolchain.debug_build / LLVM 编、修补 PDB；cargo 取 JSON 里的可执行文件）。适配器的标准错误（程序继承它）也收，
    滤掉 CodeLLDB 自己的日志行和 Python traceback（rpc.AdapterLogFilter）。
  - [x] debug_* 的 Node / TypeScript（js-debug：根连接 + 每个 Node 进程一条子连接，rpc.Transport.connectTcp；
    runInTerminal 的进程我们起、标准输入输出走管道，输入在进程起来前先攒着）。
  - [x] debug_* 的 tty 模式：适配器的 runInTerminal 放进伪终端（term 包；CodeLLDB 的 terminal: integrated 起 codelldb-launch，
    js-debug 的 Node 进程），view 给程序的终端屏幕，debug_input 能按键。
- [ ] 6 接 IDE：
  - [x] 宿主的控制端口（`src/host/control.zig`，读屏树 / 截图 / 点击 / 按键 / 输入 / 窗口，见 ide.md“控制端口”）和 mat 的 `ide` 工具
    （`ide.zig`：发现文件、连最新的程序；不给 tool 列出程序和工具参数，给 tool + arguments 转发；终端里 `mat ide_tree '{}'` 是简写）。
    自己定的：只登记一个 `ide` 工具，不把每个 ide_* 各登记一个——程序的工具列表是它自己给的、跟着版本变，
    mat 的工具表是编译期定的；没开 IDE 时工具表也不变。
  - [x] IDE 开着时的配合（用户 2026-12-04 定）：
    - **IDE 要看得到 agent 的操作**（IDE 开着的话）。
    - agent 改到的文件正好在 IDE 里开着时：**写进编辑器缓冲并保存**（Ctrl+Z 能撤回，磁盘和界面一致）。
    - 首批能力按推荐：读写开着的缓冲、打开文件并跳到位置、IDE 的诊断；接管 IDE 的调试会话放后面。
    自己定的方案（取代上面“工具库跑在 IDE 里、mat 全部转发”的原规划）：**工具仍在 mat 里执行，IDE 经控制端口配合**。
    理由：IDE 卡住或崩溃不影响工具；mat 的热升级照旧（IDE 的插件是编译期的，换工具要重启 IDE）；没开 IDE 时行为不变。做成的样子：
    1. IDE 的控制端口多了应用自己的工具（`tools/ide/agent.zig`，经宿主的 `Ui.control_tools` / `Ui.controlCall` 钩子，在界面线程做）：
       `ide_documents`（开着的文档、改没改、没保存的内容）、`ide_apply`（整篇换掉一个开着的文件并存盘；编辑器的
       `Editor.replace` 在下一帧把它当一步修改，Ctrl+Z 能撤；切到那个标签、光标跳到第一处改动）、`ide_reveal`（打开并跳到行列）、
       `ide_diagnostics`（语言插件用 `Registry.addProblems` 登记的问题来源，现在是 Zig 插件的 ZLS 诊断）、`ide_activity`（记一条操作）。
       自己定的：整篇替换而不是传一组编辑，因为 mat 的写入点（`text.writeAtomic`）来的就是整个文件，编辑器的撤销历史本来就存整篇快照。
    2. mat：`worker.run` 在每次工具调用前找工作目录包含工作区根目录的 IDE（`ide.Session.begin`，取一次 `ide_documents`），
       在本线程装上 `files/text.zig` 的 `overlay`：`text.read` 和 search 的文件缓存对开着、没保存的文件取编辑器里的内容
       （read_many 标出“IDE 里没保存的内容”），`text.writeAtomic` 对开着的文件调 `ide_apply`，没开的照写磁盘。
       调用完把工具名、结果第一行、成败、用时和 `ctx.location`（read_many / edit_many 填的文件和行）报给 `ide_activity`。
       `ide`、`tasks`、`mat_info` 不配合。check 在 IDE 有没保存的文件时，在结果后面补上 IDE 对这些文件报的问题
       （检查读的是磁盘，看不到未保存的改动）。lint 对没保存的 Zig 文件把编辑器里的内容复制到 `.zig-cache/mat-lint` 下跑 zig fmt，
       结果里换回原路径，fix 时改好的内容经 `ide_apply` 写回（能撤销）；别的语言的工具按文件位置找配置，只能查磁盘，
       结果里列出这些文件说明按磁盘查的，fix 时不动它们（免得覆盖没保存的改动）。
       每次请求最多等 1.5 秒，IDE 卡住时这次调用就不配合。Zig 0.17.1 在 Windows 上带超时的 connect 还是 TODO（panic）、
       net_receive 对 TCP 报 INVALID_PARAMETER，所以超时是请求和一个睡眠用 `Io.Select` 并发跑、睡醒先到就取消请求。
    3. IDE 底部的“Agent”工具窗口（Alt+8）：新的在上，每条是工具、位置、结果第一行、用时，点一条跳过去；
       “跟着 agent 打开它读、改的地方”开着时（默认）每条带位置的操作都打开那个文件并跳到那行。
       agent 改开着的文件时，改到的行闪一下：代码编辑器在 `replace_with` 换整篇时自己比出改到的行（去掉相同的开头和结尾），
       品牌色浅底淡入、停 0.8 秒、淡出（颜色过渡）。自己定的：不加接口参数，哪个编辑器用 replace_with 都自动有。
    4. 之后：debug_* 接管 IDE 里开着的调试会话。
