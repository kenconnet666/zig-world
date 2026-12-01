# recastnavigation

- 上游：https://github.com/recastnavigation/recastnavigation
- 提交：`9f4ce64`（"Fix crash on large-scale navmesh generation (assert triggered) (#796)"）
- 许可：zlib（`License.txt`，原文保留；移植来的文件头写 `移植自 recastnavigation 9f4ce64 <原文件>（zlib）`）
- 用法：**移植成 Zig**（`src/sim/navigation`，用户 2026-11-30 定：找完善的参考库移植，适配我们自己、不照抄；做性能优化和对照测试），
  方案见 docs/design/navigation.md。这里的源码是移植的对照，**不再编译**：移植期间的 C++ 对照层和构建脚本
  在 N5（2026-12-01）删了，回归靠 `src/sim/navigation/tests/snapshot.zig`。

## 拷了什么

`git archive 9f4ce64 Recast Detour DetourCrowd DetourTileCache License.txt RecastDemo/Bin/Meshes RecastDemo/Contrib/fastlz`
（本机 `C:\code\refs\recastnavigation`），**没有改任何文件**，同步上游时整个替换。`RecastDemo/Bin/Meshes` 的三个 .obj 是演示用的关卡网格，
回归快照和基准拿它们当输入。`RecastDemo/Contrib/fastlz` 是 TileCache 示例用的压缩库 FastLZ（Ariya Hidayat，MIT，许可在 fastlz.c 的文件头），
移植成了 `src/sim/navigation/tile_cache/fastlz.zig`（压缩结果和 C 版比过，逐字节一样）。
没拷：RecastDemo 的其余部分、DebugUtils、Tests、Docs。

## 移植时怎么对照的（已删，要重新对照时参考）

四个库的 `Source/*.cpp` 加 fastlz.c 用 Zig 构建系统编成静态库（`-std=c++17 -fno-exceptions -ffp-contract=off`：不合并乘加，
和 Zig 一样，f32 结果能逐位比），再包一层 C 接口（里面把 `qsort` 换成稳定排序，和 Zig 版一致）；链接 libc++ 要走 LLVM + LLD。
代码在 git 历史里（删之前最后一版是提交 `aa0eec3` 的 `src/sim/navigation/oracle/`、`third_party/recastnavigation/build_recast.zig`）。
