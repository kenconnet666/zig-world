# Manifold

- 上游：https://github.com/elalish/manifold
- 提交：`11235e6`（v3.5.2）
- 许可：Apache-2.0（`LICENSE`，原文保留；移植来的文件头写 `移植自 Manifold v3.5.2 <原文件>（Apache-2.0）`）
- 用法：**移植成 Zig**（`src/manifold`，用户 2026-11-30 定：不搬 C++、不照搬，按我们的需要取舍；和 Jolt 一样做性能优化和对照测试），
  方案见 docs/design/manifold.md。这里的源码是移植的对照；移植期间 `build_manifold.zig` 把它编成静态库给对照层
  （`src/manifold/oracle/`）用，移植完删对照层和这个构建脚本，源码留作对照。

## 拷了什么

`git archive 11235e6 src include LICENSE`（本机 `C:\code\refs\manifold`），**没有改任何文件**，同步上游时整个替换。
没拷：绑定（C / Python / wasm）、测试、示例、extras。

## 怎么编

- `build_manifold.zig`：从 `src/CMakeLists.txt` 读 `MANIFOLD_SRCS`，编成静态库；不带 TBB（上游的串行实现）、不带 CrossSection（要 Clipper2）。
- 编译参数照上游：`-std=c++17 -ffp-contract=off -fexcess-precision=standard`；上游只在 `MANIFOLD_DEBUG` 下用异常，所以 `-fno-exceptions`。
