# 导航：Recast / Detour 的 Zig 移植

用户 2026-11-30 定：导航也移植成 Zig，**找比较完善的参考库选合适的移植，适配我们自己而不是照抄**；
和 Jolt、Manifold 一样做性能优化和对照测试（长任务第 3 步）。

参考库（自己定的，理由见 third-party.md）：

- **recastnavigation**（`C:\code\refs\recastnavigation`，提交 `9f4ce64`，zlib 许可）：Unity、Unreal、Godot 都用它，是事实标准。
  Recast 从三角形建导航网格，Detour 存导航网格和寻路，DetourCrowd 管一群角色，DetourTileCache 管动态障碍。
- **oxidized_navigation**（`C:\code\refs\oxidized_navigation`，`8ae3f24`，MIT / Apache-2.0）：Rust 写的同一套 Recast 流程，
  按瓦片异步生成、几何变了只重建脏瓦片、查询精简；看它怎么把「碰撞体 → 三角形 → 瓦片」接到引擎里。

每个移植来的文件头写 `移植自 recastnavigation 9f4ce64 <原文件>（zlib）`。

## 用来做什么（决定取舍）

游戏里的角色寻路：关卡几何（编辑器的网格、物理世界的形状）建导航网格；门、箱子这类会动的东西改动局部（重建瓦片或者 TileCache 的障碍）；
一群角色（DetourCrowd：路径走廊、局部避让）。编辑器里改关卡后能很快重建受影响的瓦片。

## 取舍（自己定的）

| 上游 | 我们 | 理由 |
|---|---|---|
| 全用 f32 | 同样 f32 | 导航的精度够；和 C++ 版对照时能逐位比 |
| `rcContext`（日志、计时的虚函数） | 去掉日志；计时用可选的回调（阶段名 + 时长，N5 做性能时加） | 出错走 Zig 的错误；计时只在需要时开 |
| 位域（区间高 13 位、连接 24 位……） | 普通字段，取值范围不变 | 好读；内存多一点不要紧（N5 量过再定要不要压） |
| 不稳定的 `qsort` | 稳定排序 | 结果和平台无关；对照时结果一样（参与排序的键没有相等的） |
| `rcAlloc` / `dtAlloc` 全局分配函数 | 每个函数显式传分配器 | 和引擎一致 |
| `dtStatus`（失败位 + 细节位，混在返回值里） | 失败是 Zig 错误；「结果不完整」「缓冲区不够」这类细节放进结果里 | 不会忘了检查失败 |
| 瓦片数据是一整块字节（`dtCreateNavMeshData` 打包，加载时修指针） | 先照搬这个布局（一块内存、视图指进去） | 存盘 / 加载、TileCache 都直接用它；不用另写序列化 |
| `dtQueryFilter` 默认不是虚函数 | 普通结构体（区域代价、包含 / 排除标记） | 和上游默认一致；要自定义代价时再加回调 |
| 单线程 | 先单线程写对；瓦片之间互不相干，建网格以后放到 `core.TaskPool` 上 | 和物理一样 |
| 几何输入是三角形 | 同样三角形 + 每个三角形的区域；另写从物理世界取三角形的适配（N5） | Recast 本身和来源无关 |

## 阶段

| 阶段 | 内容 | 上游 | 验收 |
|---|---|---|---|
| N1 | Recast：高度场、光栅化、过滤、标区域（凸体、腐蚀、中值）、紧凑高度场、距离场、分区（分水岭 / 单调 / 层）、轮廓、多边形网格、细节网格、合并、高度场分层 | `Recast/` | 三个演示网格 × 几种参数，多边形网格和细节网格和 C++ 版逐个一样 |
| N2 | Detour：导航网格（瓦片、连接、离网连接）、建瓦片数据（BV 树）、查询（找最近多边形、A* 找路、拉直路径、切片寻路、射线、沿表面移动、到墙距离、随机点……）、节点池 | `Detour/` | 随机起终点的查询结果和 C++ 版一样 |
| N3 | DetourCrowd：群体、路径走廊、局部边界、避让、邻近格、路径队列 | `DetourCrowd/` | 一群角色走 N 步的轨迹和 C++ 版一样 |
| N4 | DetourTileCache：压缩层、障碍（圆柱、盒子、斜盒）的增删、重建 | `DetourTileCache/` | 加减障碍后的瓦片和 C++ 版一样 |
| N5 | 性能（VTune 对照、瓦片并行建）、从物理世界取几何、删对照层、回归快照 | — | 基准和 C++ 版比 |

## 和上游不同的地方（上游的问题，自己定的修法）

| 地方 | 上游 | 我们 |
|---|---|---|
| `mergeRegionHoles`（轮廓合并洞） | 取对角线的端点用了 `diags[i]`，应该是 `diags[j]`（可能读到没初始化的数据） | 用 `diags[j]` |
| `sweepRegions` / 单调分区的扫描段数组 | 按宽度分配，极端情况下会越界 | 按需加长 |
| `rcBuildHeightfieldLayers` 的扫描段编号 | 字节，一行超过 255 段时回绕、结果错 | 报 `error.RegionIdOverflow` |
| `buildPolyDetail` 在 `sample_dist = 0` 时 | 外壳是空的，`triangulateHull` 读越界、可能死循环 | 外壳就是原多边形的顶点 |
| 细节网格边上采样时顶点已满（`nn = 0`） | `0/0` 得 NaN | 取 0 |

这些在对照的用例里都没碰到（结果逐位一致）。

## 进度

- **N1 Recast 完成**（2026-12-01）：`src/navigation/recast/` 九个组件文件（heightfield、rasterization、filter、area、region、contour、mesh、mesh_detail、layers），
  `recast/root.zig` 是对外接口。对照（`zig build test-navigation-oracle`）：三个演示网格 × 三种分区，整网格和
  32 格瓦片（带边框，和 Sample_TileMesh 一样）两种建法，高度场区间、紧凑高度场（格、区间、区域类型、距离场、区域）、轮廓、
  多边形网格、细节网格（f32 逐位）、高度场分层全部和 C++ 版一致。

## 对照

和 Manifold 一样：上游源码拷进 `third_party/recastnavigation`（见其 UPSTREAM.md），移植期间用 Zig 构建系统编成静态库、
包一层 C 接口放在 `src/navigation/oracle/`，同样的输入两边各算一遍比结果；编译参数 `-ffp-contract=off`（和 Zig 一样不合并乘加），
这样 f32 的结果能逐位比。移植完删对照层和 C++ 构建，删之前生成一组回归快照。

## 目录

```text
src/navigation/
  root.zig        对外接口和测试入口
  recast/         建导航网格（每个上游源文件一个组件文件）
  detour/         导航网格和查询
  crowd/          群体
  tile_cache/     动态障碍
  oracle/         C++ 版对照层（移植完删）
```
