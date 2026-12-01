# Zig 写法约定

以正式模块里验证过的写法为准（界面写法见 design/ui.md）；做完一部分就更新这里。

## 命名和文件

- 遵循 Zig 官方风格：类型 `TitleCase`，函数 `camelCase`，变量和字段 `snake_case`，文件名 `snake_case.zig`；返回类型的函数（泛型）也用 `TitleCase`（`PartStyles(P)`）。
- 一个文件把一个组件 / 模块讲完：类型、配方、辅助函数、内部小组件写在自己的文件里；多处在用的才抽出去。
- 每个模块有 `root.zig` 作对外入口，只导出公开的东西；模块之间只经 `root.zig` 互相引用。
- 文件夹里少于 3 个文件时合并或上提；层级尽量平。

## 组件写法（摘要，详见原型 DESIGN.md）

- 所有组件从 Div 搭起来；属性分组 layout / look / text / input / a11y / motion / states / raw，按"改了要付什么代价"归组。
- 每个属性都能表示"没写"：档位枚举的 0 号成员是 `unset`、可空、或者是分组；组件自己的字段（`Own`）也一样（bool 写成 `?bool`）。
- 组件声明 `Part`、`Own`、`docs`、`managed`（受管属性）、`sub`（哪些部件本身是组件），参数写 `pub const Props = ui.PropsOf(@This())`。
- 主题、provider、调用方写的是同一种类型（组件参数），按 主题 → provider（外到内）→ 调用方 合并。
- 配方里的 Div 用 `KitDiv`（没有 raw）；各分组里的档位字段保持 1 字节（合并和判空走字节向量）。

- 一次调用一个参数结构体：`ui.button("保存", .{ .icon = .save })`；字段带默认值；外观字段写成可空（null = 没写，交给上下文、主题、默认值）。
- 部件枚举第一个成员是 `root`，声明 `pub const component = "button"`；配方 `Recipe(Part, Look)` 是编译期常量。
- 组件模块声明 `pub const docs = .{ ... }`，`Own` 的每个字段一句说明（漏写编译不过，文档站的属性表由它生成）。
- 部件覆盖写 `.parts = &.{ ... }`（指针：参数小、不写时判空快）。
- 交互结果用返回值（`.clicked`、`.changed`、`.committed`），不用回调。
- 子元素用作用域 + `defer x.end()`；可能不显示的内容用可空作用域 `if (ui.collapsible(..)) |s| { defer s.end(); ... }`；列表用迭代器 `while (list.next()) |row|`。
- 双向绑定传指针；受控 / 非受控用可空指针（不传时状态按元素 id 存在内核里）。

## 内存和生命周期

- 不藏分配：要分配的函数收 `std.mem.Allocator` 参数，或明确用某个 arena。
- 三种寿命：
  - **帧内**：节点、帧内字符串（`ui.fmt`）、上下文的值，放帧 arena，下一帧开始整体释放。**帧内拿到的切片不能留到下一帧。**
  - **跨帧**：元素状态（`ui.state`）、配方缓存、文字缓存，放跨帧 arena 或各自的池。
  - **长期**：资源、实体，用**句柄（下标 + 代数）**引用，不存裸指针；过期句柄在调试构建里报错。
- 调试构建用 `std.heap.DebugAllocator` 查泄漏、越界、二次释放；测试里用 `std.testing.allocator`。
- 界面稳定时每帧不分配：数组保留容量，arena `reset(.retain_capacity)`。

## 错误处理

- 能失败的用错误联合（`!T`），错误集合写清楚；不在库代码里 `catch unreachable` 吞掉能发生的错误。
- 分配失败：库函数往上返回 `error.OutOfMemory`；界面每帧的构建路径里统一 `@panic("OOM")`（自己定的：界面代码到处 `try` 会毁掉写法，而这台机器上界面分配失败本来就无法恢复）。
- 设备丢失、编译失败这类可恢复的错误要有路径：热重载编译失败保留旧代码、着色器写坏保留旧管线。

## 接口（多实现）

- 平台、图形后端：编译期选定实现，`interface.check(impl)` 编译期核对接口清单（见 plan.md §3.1）；不用函数表。
- 可替换的服务（分配器、剪贴板、日志接收端）：`ptr + vtable` 结构体，和 `std.mem.Allocator` 同样的写法。
- 平台相关的代码只放在 `platform/<os>/`、`gpu/<backend>/`；其他模块不直接调系统 API。

## 指针转换和外部调用（相当于 Rust 的 unsafe 边界）

- `@ptrCast`、`@alignCast`、`@intFromPtr`、`extern` 调用只放在 `core`、`platform`、`gpu` 的实现文件和 `ptr + vtable` 接口的生成函数里，旁边写 `// 安全：<为什么成立>`。
- 外部结构体（Win32、Vulkan）的布局用测试对照官方头文件的大小和偏移。

## 注释、测试和提交

- 注释、文档注释（`//!`、`///`）、测试名用中文；标识符、日志、报错用英文。
- 测试写在被测文件末尾（`test "说明" { ... }`）；跨模块的界面测试放 `tests/`。
- 提交说明用中文，做到一个阶段就提交；整理和功能改动分开提交。
