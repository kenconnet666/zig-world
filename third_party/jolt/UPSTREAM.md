# Jolt Physics

- 上游：https://github.com/jrouwe/JoltPhysics
- 提交：`56d450906bb3774ddd0261a6af0a1c8b089cc835`（2026-11-21，"Replaced tan(asin(x)) with x/sqrt(1-x^2)"）
- 许可：MIT（`LICENSE`，原文保留；移植来的文件头都写 `移植自 JoltPhysics 56d45090 <原文件>（MIT）`）
- 用法：**已移植成 Zig**（`src/sim/physics`，用户 2026-11-30 定：把 Jolt 移植成 Zig、移植完删 C++ 版）。
  这里的 `Jolt/` 只作移植和同步上游时的对照源码（docs/third-party.md 第 1 条），**不再编译**。

## 拷了什么

`git archive 56d45090 Jolt LICENSE`：`Jolt/` 整个目录原样拷进来，**没有改任何文件**，同步上游时整个替换。
本机 `C:\code\JoltPhysics` 的 `stride` 分支里 `Jolt/` 和这个提交完全一致。

## 移植到了哪里

阶段和取舍见 docs/design/physics.md：几何（P1）、形状和碰撞（P2）、宽相和查询（P3）、物体 / 步进 / 接触 / 岛 / 多线程（P4）、
关节约束（P5）、接触监听器 / 世界查询 / 虚拟角色（P6）。软体、载具、布娃娃、GPU 计算、ObjectStream、调试渲染没移植。

## C++ 版（已删）

移植时 C++ 版 Jolt 用 Zig 构建系统编成静态库、包一层 C 接口，和移植版逐步对照（`test-jolt-compare`）、跑同一个基准（`bench-jolt-oracle`）。
移植完成后删掉（提交 `28d5723` 是最后一个带对照层的版本：`src/sim/physics/oracle/`、`third_party/jolt/build_jolt.zig`；
要重新对照同步来的上游改动时从那里拿回来）。对照和基准的结论记在 docs/design/physics.md。

当时量的 C++ 版自身（2026-11-30，ReleaseFast，方块堆，600 步 × 1/60 秒，平均毫秒/步，工作线程数不含调用线程）：

| 物体 | 精度 | 0 | 7 | 17 | 35 |
|---|---|---|---|---|---|
| 2000（约 1 秒后全部睡眠） | 双 | 4.02 | 1.16 | 1.18 | 1.15 |
| 2000 | 单 | 3.75 | 1.13 | 1.02 | 1.16 |
| 8000（20 层，一直醒着） | 双 | 55.9 | 12.2 | 10.3 | 11.4 |
| 8000 | 单 | 51.6 | 12.0 | 10.5 | 11.0 |

结论：双精度单线程慢约 8%，多线程时看不出差别，移植版位置固定用 f64（自己定的）；超线程没帮助（17 → 35 线程不快）。
