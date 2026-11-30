# Jolt Physics

- 上游：https://github.com/jrouwe/JoltPhysics
- 提交：`56d450906bb3774ddd0261a6af0a1c8b089cc835`（2026-11-21，"Replaced tan(asin(x)) with x/sqrt(1-x^2)"）
- 许可：MIT（`LICENSE`，原文保留）
- 用法：源码进仓库、用 Zig 构建系统编 C++、包一层 C 接口（用户 2026-11-30 定：先搬进来编 C++，以后再考虑替换）。

## 拷了什么

`git archive 56d45090 Jolt LICENSE`：`Jolt/` 整个目录原样拷进来（包括不编的 GPU 计算后端和着色器），**没有改任何文件**，同步上游时整个替换。
本机 `C:\code\JoltPhysics` 的 `stride` 分支里 `Jolt/` 和这个提交完全一致（那个分支只改了 `StrideNative/`）。

## 怎么编

- `build_jolt.zig`：从 `Jolt/Jolt.cmake` 读第一段源文件清单（无条件编译的部分），编成静态库；编译开关只在这里定义，库和包装层共用。
- 不编的可选部分：ObjectStream、GPU 计算（DX12 / VK / MTL / CPU，头发模拟用）、调试渲染、剖析。
- 构建选项：`-Djolt-double`（默认开）、`-Djolt-deterministic`（默认关）、`-Djolt-debug`（默认关；关时 Jolt 总是 fast 编）。

## 实测（2026-11-30，ReleaseFast，`zig build bench-physics -Doptimize=fast`）

方块堆，600 步 × 1/60 秒，平均毫秒/步（工作线程数不含调用线程）：

| 物体 | 精度 | 0 | 7 | 17 | 35 |
|---|---|---|---|---|---|
| 2000（约 1 秒后全部睡眠） | 双 | 4.02 | 1.16 | 1.18 | 1.15 |
| 2000 | 单 | 3.75 | 1.13 | 1.02 | 1.16 |
| 8000（20 层，一直醒着） | 双 | 55.9 | 12.2 | 10.3 | 11.4 |
| 8000 | 单 | 51.6 | 12.0 | 10.5 | 11.0 |

结论：双精度单线程慢约 8%，多线程时看不出差别，默认开（自己定的）；超线程没帮助（17 → 35 线程不快），工作线程按物理核数开。

## 包装层

`src/physics/jolt.cpp`（C 接口）+ `src/physics/root.zig`（Zig 绑定和测试）。参考过 `C:\code\JoltPhysics\StrideNative\Source\Physics\PhysicsApi.cpp`。

## 同步上游

1. 在 `C:\code\JoltPhysics` 里 `git fetch upstream`，看 `56d45090..upstream/master -- Jolt` 的差异。
2. 删掉 `third_party/jolt/Jolt`，`git archive <新提交> Jolt LICENSE | tar -x -C third_party/jolt`。
3. `zig build test-physics`；更新本文件的提交号。
