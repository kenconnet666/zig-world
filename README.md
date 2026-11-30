# Zig World

用 Zig 写的游戏引擎和编辑器，正在起步。

- **语言**：Zig 0.17.1（锁定版本）。第三方代码克隆进仓库，优先移植成 Zig；着色器用 Slang。
- **平台**：现在只实现 Windows 11 + Vulkan 1.4（AMD RDNA 4）；平台和图形后端留了接口（WebGPU、其他平台的 Vulkan），编译期选定实现，不付运行时代价。
- **界面**：即时模式的组件库，组件都从 Div 搭起来，写法参考 [vue-tsx-pro](https://vue-tsx-pro.zerodep.dpdns.org)：参数结构体、配方 / 档位 / 组合档位、主题 → provider → 调用方三层合并、部件属性一路透传。

## 现在有什么

还在规划和原型阶段：

| 位置 | 内容 |
|---|---|
| [docs/plan.md](docs/plan.md) | 总体规划：为什么是 Zig（实测）、架构、阶段和验收 |
| [docs/conventions.md](docs/conventions.md) | Zig 写法约定 |
| [docs/third-party.md](docs/third-party.md) | 第三方代码的规矩和清单 |
| [docs/environment.md](docs/environment.md) | 工具链、字体回退链、Zig 在 Windows 上的坑 |
| [prototypes/ui-sketch](prototypes/ui-sketch/DESIGN.md) | 组件写法原型和构建阶段基准（1000 个按钮约 0.16 ms，每帧 0 次分配） |
| [prototypes/simd-ecs](prototypes/simd-ecs/README.md) | 编译期原型表的 ECS 和 `@Vector` 向量化实测 |

## 构建

```
zig build test                               # 测试
zig build run-sketch                         # 组件原型的演示
zig build bench-sketch -Doptimize=fast       # 组件原型的基准
zig build bench-ecs -Doptimize=fast -Dcpu=x86_64_v3
```

开发时加 `-fincremental --watch` 用增量编译；要用调试器时加 `-Dllvm`（Zig 自带的后端在 Windows 上不写调试信息）。

## 许可

[Apache License 2.0](LICENSE)。
