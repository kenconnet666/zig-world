# Zig World

用 Zig 写的游戏引擎和编辑器，正在起步。

- **语言**：Zig 0.17.1（锁定版本）。第三方代码克隆进仓库，优先移植成 Zig；着色器用 Slang。
- **平台**：现在只实现 Windows 11 + Vulkan 1.4（AMD RDNA 4）；平台和图形后端留了接口（WebGPU、其他平台的 Vulkan），编译期选定实现，不付运行时代价。
- **界面**：即时模式的组件库，组件都从 Div 搭起来，写法参考 [vue-tsx-pro](https://vue-tsx-pro.zerodep.dpdns.org)：参数结构体、配方 / 档位 / 组合档位、主题 → provider → 调用方三层合并、部件属性一路透传。

## 现在有什么

引擎各阶段的验收见 [总体规划](docs/plan.md) §4，组件库和桌面文档站逐项记录在[组件清单](docs/components.md)。

| 位置 | 内容 |
|---|---|
| `src/core` `src/math` | 句柄池、帧 arena、jsonc、反射；向量、矩阵、四元数 |
| `src/platform` | 窗口、输入、输入法、剪贴板、拖放、文件监视、读屏（Windows 实现） |
| `src/gpu` `src/gfx2d` `src/text` | Vulkan 设备层；二维画布和它的渲染；字体解析 |
| `src/ui` `src/kit` `src/kernel` `src/hot` | 界面内核、组件库、应用内核、热重载 |
| `src/physics` | Jolt 的 Zig 移植（[docs/design/physics.md](docs/design/physics.md)） |
| `src/manifold` | Manifold（网格布尔运算）的 Zig 移植（[docs/design/manifold.md](docs/design/manifold.md)） |
| `src/navigation` | Recast / Detour 导航的 Zig 移植，N1～N5 已完成（[docs/design/navigation.md](docs/design/navigation.md)） |
| `tools/demos` `tools/bench` `tools/gen` | 演示（手动验收）、基准、生成器 |
| [docs/conventions.md](docs/conventions.md) | Zig 写法约定 |
| [docs/third-party.md](docs/third-party.md) | 第三方代码的规矩和清单 |
| [docs/environment.md](docs/environment.md) | 工具链、字体回退链、Zig 在 Windows 上的坑 |

## 构建

```
zig build test                               # 全部测试（test-<模块> 只跑一个模块）
zig build run-ui-demo                        # 界面演示（-Dhot=true 开热重载）
zig build run-canvas-demo                    # 二维画布演示
zig build bench-physics -Doptimize=ReleaseFast
zig build -l                                 # 所有步骤
```

开发时加 `-fincremental --watch` 用增量编译；要用调试器时加 `-Dllvm`（Zig 自带的后端在 Windows 上不写调试信息）。

## 许可

[Apache License 2.0](LICENSE)。
