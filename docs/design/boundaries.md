# 语言和进程边界

总规矩：每种边界只归一个模块管；跨边界只用 C 接口（不让 C++ 接口越过边界）；写明数据归谁、回调在哪个线程来；错误转成返回码，panic 不越边界；外部结构体布局有测试，外部输入做模糊测试。（2026-11-30 讨论定下）

| 边界 | 形式 | 风险 | 规矩 | 归哪个模块 |
|---|---|---|---|---|
| Zig ↔ Win32 | C 接口，`callconv(.winapi)` | UTF-16、HRESULT / GetLastError、窗口过程重入 | 手写需要的声明；布局用测试对照 SDK 头文件 | `platform` |
| Zig ↔ COM（UIA、OLE 拖放、TSF、Slang） | 函数表 + 引用计数 | 单线程套间；读屏查询从 RPC 线程来 | 标明每个对象在哪个线程用；引用计数有测试 | `platform`、`gpu`（Slang） |
| Zig ↔ Vulkan | 加载的函数指针 | `pNext` 链；验证层回调在驱动线程；对齐 | 绑定从 vk.xml 生成；验证层常开 | `gpu` |
| Zig ↔ C++（Jolt） | 一层 C 包装（`src/physics`） | 异常关掉；分配器转给我们；任务系统接我们的池；接触回调在 Jolt 工作线程；向量 16 字节对齐；双精度、确定性等编译开关两边一致 | 包装层薄，只有 `physics` 用；编译开关只在构建脚本里一处定义 | `physics` |
| Zig ↔ Slang 和着色器 | 外部进程（slangc），以后进程内 COM | 着色器结构体布局（std430 / scalar）和 Zig `extern struct` 对不上 | Slang 反射信息生成或校验 Zig 一侧 | `gpu` |
| CPU ↔ GPU | 共享内存 + 同步 | 归属、同步时机 | 时间线信号量；帧资源成套轮换；延迟销毁 | `gpu` |
| Zig ↔ Zig DLL（运行期插件） | C 接口入口 | 谁分配谁释放；全局变量各一份；类型布局随版本变 | 只返回错误码；类型形状哈希检查版本；注册一律可撤销 | `hot` |
| 进程之间 | MCP（JSON-RPC）、zig 编译器、slangc、文件监视 | 协议版本、对方崩溃、超时 | 参数的 JSON Schema 从 Zig 类型生成 | 各自 |
| 数据和文件 | jsonc + JSON Schema、glTF、图片、系统字体 | 格式版本；外部输入不可信 | 带版本号和迁移；解析器越界检查、模糊测试 | `config`、`assets`、`text` |
| 移植来的代码 | meshoptimizer、tinybvh、Taffy、floating-ui、kb_text_shape | Zig 调试构建整数溢出报错（C 里回绕）、浮点精度、原来的未定义行为 | 保留原版测试；溢出明确写回绕或检查运算 | 各自 |
| 剪贴板、拖放、输入法 | `CF_UNICODETEXT`、`HDROP`、组合输入 | 编码、组合状态 | 收在平台层 | `platform` |
