# Manifold

- 上游：https://github.com/elalish/manifold
- 提交：`11235e6`（v3.5.2）
- 许可：Apache-2.0（`LICENSE`，原文保留；移植来的文件头写 `移植自 Manifold v3.5.2 <原文件>（Apache-2.0）`）
- 用法：**已移植成 Zig**（`src/manifold`，用户 2026-11-30 定：不搬 C++、不照搬，按我们的需要取舍；和 Jolt 一样做性能优化和对照测试），
  方案和取舍见 docs/design/manifold.md。这里的源码只作移植和同步上游时的对照（docs/third-party.md 第 1 条），**不再编译**。

## 拷了什么

`git archive 11235e6 src include LICENSE`（本机 `C:\code\refs\manifold`），**没有改任何文件**，同步上游时整个替换。
没拷：绑定（C / Python / wasm）、测试、示例、extras。

## 移植到了哪里

半边网格、MeshGL、排序、碰撞树、拓扑清理、三角化、细分、构造（M1）；布尔、合成、批量布尔（M2）；
平面切割、简化、变形、属性、细分、拆分、截面、投影、射线、凸包、顶点法线（M3）；基数排序等性能优化（M4）。
没移植：CrossSection（二维，要 Clipper2）、光滑（半边切线）、SDF、闵可夫斯基和、OBJ 读写、曲率 / 最小间距等检查、取消和进度。

## C++ 版（已删）

移植时 C++ 版用 Zig 构建系统编成静态库（`build_manifold.zig`：读 `src/CMakeLists.txt` 的 `MANIFOLD_SRCS`，不带 TBB、不带 CrossSection，
`-std=c++17 -fno-exceptions -ffp-contract=off -fexcess-precision=standard`），包一层 C 接口和移植版逐步对照（`test-manifold-oracle`）、
跑同一个基准（`bench-manifold`）。移植完成后删掉（提交 `f2cc77a` 是最后一个带对照层的版本：`src/manifold/oracle/`、
`third_party/manifold/build_manifold.zig`；要重新对照同步来的上游改动时从那里拿回来）。
对照的结论（顶点 / 三角形顺序完全一致等）和性能数字记在 docs/design/manifold.md；
`src/manifold/regression.zig` 里留了一组由对照测试生成的 C++ 结果快照。
