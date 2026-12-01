# recastnavigation

- 上游：https://github.com/recastnavigation/recastnavigation
- 提交：`9f4ce64`（"Fix crash on large-scale navmesh generation (assert triggered) (#796)"）
- 许可：zlib（`License.txt`，原文保留；移植来的文件头写 `移植自 recastnavigation 9f4ce64 <原文件>（zlib）`）
- 用法：**移植成 Zig**（`src/navigation`，用户 2026-11-30 定：找完善的参考库移植，适配我们自己、不照抄；做性能优化和对照测试），
  方案见 docs/design/navigation.md。这里的源码是移植的对照；移植期间 `build_recast.zig` 把它编成静态库给对照层
  （`src/navigation/oracle/`）用，移植完删对照层和这个构建脚本，源码留作对照。

## 拷了什么

`git archive 9f4ce64 Recast Detour DetourCrowd DetourTileCache License.txt RecastDemo/Bin/Meshes RecastDemo/Contrib/fastlz`
（本机 `C:\code\refs\recastnavigation`），**没有改任何文件**，同步上游时整个替换。`RecastDemo/Bin/Meshes` 的三个 .obj 是演示用的关卡网格，
测试和对照拿它们当输入。`RecastDemo/Contrib/fastlz` 是 TileCache 示例用的压缩库 FastLZ（Ariya Hidayat，MIT，许可在 fastlz.c 的文件头），
移植成了 `src/navigation/tile_cache/fastlz.zig`，C 版给对照层比压缩结果。
没拷：RecastDemo 的其余部分、DebugUtils、Tests、Docs。

## 怎么编

- `build_recast.zig`：四个库的 `Source/*.cpp` 编成一个静态库，`-std=c++17 -fno-exceptions -ffp-contract=off`
  （不合并乘加，和 Zig 一样，f32 结果能逐位比）。
- 对照层：`src/navigation/oracle/oracle.cpp`（四个库的 C 包装；里面把 `qsort` 换成了稳定排序，和 Zig 版一致）+ fastlz.c
  + `recast.zig`、`detour.zig`、`crowd.zig`、`tile_cache.zig`（对照测试），`zig build test-navigation-oracle` 跑。
