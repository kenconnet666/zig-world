# 插件化

用户 2026-11-30 定：参考 deepseek-harness（`C:\code\refs\deepseek-harness`，底层 Cordis）的"一切皆插件"。下面是搬到 Zig 引擎的做法（自己定的，理由在各条后面）。生命周期见 [lifecycle.md](lifecycle.md)。

## 两层插件，一套约定

- **编译期插件**：引擎内核（平台、GPU、文字、二维、界面、ECS……），静态链接。依赖在编译期检查有人提供、排好激活顺序，缺了编译报错（Cordis 在运行时等；Zig 能提前到编译期）。
- **运行期插件**：编辑器面板、导入器、游戏逻辑、用户工具，编成 DLL，可热插拔。
- 两层用同一套约定，运行期插件成熟后可以直接改成编译期的。
- **热路径不走插件分发**：每帧对每个实体 / 节点跑的代码直接调用；插件只负责组装和挂钩子。服务指针在 `init` 时取一次存进插件自己的状态，之后零开销。

## 插件模块的约定

```zig
pub const name = "gfx2d";
pub const inject = .{ gpu.Device, text.Fonts };   // 依赖的服务（类型）；可选依赖写 kernel.Optional(T)
pub const Config = struct { msaa: u8 = 4 };       // 配置；JSON Schema 由它生成
pub const Service = Canvas;                       // 可选：对外提供的服务，就是插件的状态；不对外的写 `State`
pub fn init(self: *Canvas, ctx: kernel.Ctx(@This()), config: Config) !void { ... }  // self 是状态在 App 里的最终地址
pub fn deinit(self: *Canvas, ctx: kernel.Ctx(@This())) void { ... }        // 可选
pub fn reconfigure(self: *Canvas, ctx: kernel.Ctx(@This()), config: Config) bool { ... }  // 可选：能就地更新返回 true
```

- 实现在核心包的 `src/core/kernel`（`core.kernel`，2026-11-30；2026-12-02 并进核心包）。`init` 的第三个参数类型就是配置类型（没有配置写 `_: struct {}`），字段都要有默认值。
- `ctx.get(T)`：`T` 必须在 `inject` 里，否则编译错误；`kernel.Optional(T)` 的返回 `?*T`。
- `ctx.on(Event, self, handler, .{})` / `ctx.effect(说明, ptr, 撤销函数)` / `ctx.child(名字)`：都登记在插件的作用域里，卸载时按相反顺序撤销；服务由 App 在 `init` 成功后登记。
- 按需激活（用户 2026-12-01 定要做，写法自己定的）：插件写 `pub const activation = .on_demand`，`app.start()` 不启动它；别的插件启动时必需的依赖是它就先拉起来，
  代码里要用时 `app.require(P)`。可选依赖不拉。没做：最后一个依赖者停了以后自动停掉它（用到再加）。
- 失败不中断程序：`app.statusOf(P)` 是 `.failed`，`app.errorOf(P)` 是错误，改配置（`reconfigure` / `applyConfig`）后再试。
- 还没做的：运行期 DLL 插件（`hot`，和编辑器骨架一起做）、同一插件多个实例、`parallel` 分发。

## 事件

事件是类型：`pub const FrameBegin = kernel.Event("frame/begin", .emit, struct { frame: u64 })`。分发方式是事件约定的一部分：

| 方式 | 用途 |
|---|---|
| `emit` | 通知，监听者只看 |
| `serial` | 按注册顺序执行，可以返回错误中止 |
| `bail` | 第一个给出结果的监听者胜出（输入：界面先拿，没被消费才给视口） |
| `waterfall` | 中间件，监听者拿到 `next`，可以包装或短路（命令执行前的拦截、渲染图的包装）；用 `bus.waterfall(E, payload, final)` 分发 |
| `parallel` | 并行扇出（有了任务系统后加） |

## 能力接缝

一项可替换的能力 = 声明接口的服务定义 + 实现 + 使用方。平台（Windows）、图形后端（Vulkan）是编译期选定的接缝；物理、资源加载器、日志输出是运行期可换的接缝。

## 配置树（jsonc，分层）

程序是一棵插件树，每一行 `{ "id", "plugin", "config", "disabled" }`。按顺序叠：`engine.jsonc` → `editor.jsonc` → 项目补丁 → 用户补丁 → 命令行 `--patch`；后面的层按 `id` 替换整行或新增行。`--dump-config` 打印最终的树。编译期插件被 `disabled` 时它的服务不存在，依赖它的插件要声明成可选，否则启动时报出断了哪条依赖。整棵树的 JSON Schema 由插件列表和各自的 `Config` 生成。

## 一帧的事件顺序（示意）

```text
frame/begin
  input/*         bail
  frame/update    serial：ECS 系统按调度执行
  ui/build
  frame/render    waterfall
frame/end
```
