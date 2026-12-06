# 第三方代码

用户 2026-11-30 定：尽量自己用 Zig 做；用到第三方代码时克隆进仓库；尽量只用 Zig，加少量必须的其他语言。

## 规矩

1. **三种用法**，按顺序优先：
   - **移植成 Zig**（默认）：读上游源码，按本仓库的写法重写进 `src/`。文件头写明 `移植自 <项目> <提交>（<许可>）`；上游源码克隆进 `third_party/<名字>/` 作为对照（只留需要的部分）。
   - **源码进仓库、原语言编译**（例外）：体量很大、移植不划算的 C/C++。用 Zig 构建系统直接编，包一层 C 接口给 Zig 调。
   - **外部工具**（例外）：编译器这类巨型程序（Slang），二进制不进仓库，版本和位置记在 environment.md。
2. **只读参考**（不进仓库）：放 `C:\code\refs`，例如 vue-tsx-pro、Taffy、parley、bevy。真要用其中的代码时，按第 1 条走。
3. 每个 `third_party/<名字>/` 有 `UPSTREAM.md`：上游地址、提交、许可、拷了哪些文件、改了什么、移植到了哪里。许可原文保留。
4. **许可**：MIT、Apache-2.0、BSD、zlib、Unlicense、Unicode 许可可以用；GPL、LGPL 不用。移植属于衍生作品，署名和许可声明跟着走。
5. **同步上游**：按 `UPSTREAM.md` 的提交看上游的差异，再把差异移植过来，更新提交号。
6. 生成的代码（Vulkan 绑定、Unicode 表）由 `tools/gen/` 的生成器从 `third_party` 里的数据生成，生成结果进仓库，文件头写明"生成的，不要手改"和生成命令。

## 清单（计划，用到时核对版本和许可）

| 名字 | 是什么 | 上游语言 | 用法 | 阶段 | 本机参考 |
|---|---|---|---|---|---|
| Vulkan-Headers（vk.xml） | Vulkan 注册表 | XML | **已进 `third_party/vulkan`**（1.4.363，见其 UPSTREAM.md），`tools/gen/vk` 生成 `src/gpu/vulkan/vk.zig` | Z3 | `C:\VulkanSDK\1.4.363.1\share\vulkan\registry\vk.xml`、`C:\code\refs\Vulkan-Headers` |
| vk.xml → Zig 的生成器 | 绑定生成 | Zig | **自己写的 `tools/gen/vk`**（自己定的：原定裁剪 vulkan-zig，但要从网上克隆；对照本机 ash 的生成器和规范写，约 1000 行） | Z3 | `C:\code\refs\ash\generator` |
| volk | Vulkan 函数加载 | C | 移植成 Zig（很小） | Z3 | `C:\code\refs\volk` |
| Slang | 着色器编译器 | C++ | 外部工具 + 进程内调 `slang.dll`。用户 2026-12-01 定：源码只读克隆到 refs 方便参考，不进仓库、不自己编（上游约 26 MB C++、二十来个子模块、多段自举构建）。自己定的：Z7 做进程内绑定时只把 `slang.h` 放进 `third_party/slang` 作绑定的依据 | Z3、Z7 | `C:\code\tools\slang`（二进制）、`C:\code\refs\slang`（v2026.22.1 源码，`a4d69f8`，浅克隆不带子模块） |
| harfrust | OpenType 文字整形 | Rust | 用户已定移植为 Zig：整个能力都做、不机械照搬；验收对照 HarfBuzz 的 7126 条整形用例（用例和字体复制进 `third_party/harfbuzz-shape-tests`），见 [文字方案](design/text.md) | Z4 | `C:\code\refs\harfrust`、`C:\code\refs\harfbuzz` |
| fontations、stb_truetype | OpenType 解析 | Rust、C | 只读参考，自己写 | Z4 | `C:\code\refs\fontations` |
| Unicode 数据文件（UCD） | 字素、换行、双向、东亚宽度 | 文本 | 扩展字素簇使用 Unicode 18.0.0 的原始属性与测试文件，位于 `third_party/unicode`；`zig build gen-unicode` 生成 Zig 表 | Z4 | `C:\code\refs\unicode-ucd` |
| Slug | GPU 矢量文字 | C++ / 着色器 | 移植（算法和着色器） | Z5 | `C:\code\refs\Slug` |
| Taffy | 布局（flexbox、grid） | Rust | **弹性盒和网格已移植成 Zig**（`src/ui/layout`，v0.16.0；网格没有具名网格线和区域）；上游在 Chrome 里量好期望值的 XML 用例（flex、grid、gridflex）进 `third_party/taffy/fixtures`（见其 UPSTREAM.md） | Z6 | `C:\code\refs\taffy` |
| Yoga、Clay | 布局 | C++、C | 只读参考 | Z6 | `C:\code\refs\yoga` |
| floating-ui | 浮层定位 | TS | **不移植**（自己定的，2026-12-01）：vue-tsx-pro 早先用 @floating-ui/dom，后来换成了自己的 `utils/dom/floating.ts` 的 computePlacement（坐标对齐到像素、两侧都放不下时选溢出少的一侧再限高）；我们对齐对面的行为，移植的是那一份（`src/ui/floating.zig`）。floating-ui 只读参考 | Z9 | `C:\code\refs\floating-ui` |
| TanStack Virtual | 虚拟列表（行高不等） | TS | 只读参考 | Z10 | `C:\code\refs\tanstack-virtual` |
| lucide | 图标 | SVG | **数据已生成进仓库**：`tools/gen/icons` 读 SVG（圆弧、圆、矩形换成三次曲线）写出 `src/kit/base/lucide.zig`（文件头带 ISC 许可和上游版本）；版本跟 vue-tsx-pro 用的 @lucide/icons 一致（1.69.0），全部生成（2024 个，加 293 个旧名别名；用户 2026-12-01 定）。描边转填充在 `ui/gfx2d/vector.zig`（做法参考 kurbo 的 stroke） | Z8 | `C:\code\refs\lucide`（主线）、`C:\code\refs\lucide-1.69.0`（同一仓库检出 1.69.0 的 worktree，生成器默认读它）、`C:\code\refs\kurbo` |
| Radix Colors | 色板 | TS / CSS | 数据进仓库 | Z8 | `C:\code\refs\radix-colors` |
| rider-theme-pack | JetBrains 的界面主题和编辑器配色方案（Rider / ReSharper / Visual Studio / Visual Assist / Melon） | JSON / XML | **数据已进 `third_party/rider-theme-pack`**（Apache-2.0，`b420921`，见其 UPSTREAM.md）；`src/ide/jetbrains_theme.zig` 转换成组件库的主题（用户 2026-12-04 要求 IDE 支持这些主题） | IDE | `C:\code\refs\rider-theme-pack` |
| AccessKit | 读屏树的设计 | Rust | 只读参考（UIA 自己写） | Z6 | `C:\code\refs\accesskit` |
| meshoptimizer | 网格优化 | C++ | 移植成 Zig（用户定；src 1.4 万行） | 三维阶段 | `C:\code\refs\meshoptimizer` |
| JoltPhysics | 物理 | C++ | **已移植成 Zig**（`src/physics`，用户 2026-11-30 定；上游 `56d45090`）；上游源码留在 `third_party/jolt` 作对照、不再编译，移植时用的 C++ 对照层已删（见其 UPSTREAM.md） | Z1、物理移植 | `C:\code\JoltPhysics`（`stride` 分支，Jolt 本体 8.8 万行；`StrideNative` 可参考） |
| Manifold | 网格布尔运算 | C++ | **已移植成 Zig**（`src/physics/csg`，用户 2026-11-30 定：不搬 C++，也不照搬，按我们的需要取舍；和 Jolt 一样做性能优化和对照测试）；v3.5.2 源码留在 `third_party/manifold` 作对照、不再编译，移植时用的 C++ 对照层已删（见其 UPSTREAM.md），方案见 design/physics/csg.md | 物理移植完之后（自己定的顺序） | `C:\code\refs\manifold` |
| recastnavigation | 导航（Recast 建导航网格、Detour 寻路、DetourCrowd 群体、DetourTileCache 动态障碍） | C++ | **已移植成 Zig**（`src/physics/navigation`，用户 2026-11-30 定：找完善的参考库移植，适配我们自己、不照抄）；四个库 46 个文件约 86 万字节，加 RecastDemo 里的 FastLZ；上游源码留在 `third_party/recastnavigation` 作对照、不再编译，移植时用的 C++ 对照层已删（见其 UPSTREAM.md）。自己定的：选它是因为 Unity、Unreal、Godot 都用它，是事实标准；Rust 的 oxidized_navigation 对照看另一种写法（ECS 里按瓦片异步生成） | Manifold 之后（自己定的顺序） | `C:\code\refs\recastnavigation`（`9f4ce64`）、`C:\code\refs\oxidized_navigation` |
| truck | B-rep 内核（NURBS 几何、拓扑、建模、布尔、倒圆角、网格化、STEP） | Rust | **移植成 Zig**（`src/physics/cad`，用户 2026-12-05 定）；`94a2088` 的移植范围内的 crate 进 `third_party/truck` 作对照（见其 UPSTREAM.md），方案见 [design/cad.md](design/cad.md) | Z14 M2 | `C:\code\refs\truck` |
| spade、ruststep | 约束 Delaunay 三角化、STEP 解析（truck 的依赖） | Rust | 移植用到的部分（Apache-2.0 / MIT），用到时进 `third_party` | Z14 M2 | `C:\code\refs\spade`、`C:\code\refs\ruststep` |
| vcad、curvo、verb、tinynurbs、NURBS-Python | CAD 内核 / NURBS 库 | Rust、Haxe、C++、Python | 参考（Apache-2.0 / MIT / BSD）：vcad 的持久拓扑命名、其余核对 NURBS 算法 | Z14 | `C:\code\refs\` 下同名 |
| brepkit、OCCT | B-rep 内核 | Rust、C++ | **只看思路不抄代码**（AGPL、LGPL） | Z14 | `C:\code\refs\brepkit`、`C:\code\refs\OCCT`（稀疏） |
| tinybvh | BVH | C++ | 核心移植成 Zig（用户定；仓库 14.8 万行多半是演示和测试，只移核心） | 三维阶段 | `C:\code\refs\tinybvh` |

不需要第三方的：PNG / zlib 用标准库的 `std.compress.flate` 加自己的解码；JSON / jsonc、ECS、热重载、Win32 绑定、UIA、显存分配器都自己写。
