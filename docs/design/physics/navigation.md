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
| 全用 f32 | 移植和对照时同样 f32（能和 C++ 版逐位比）；删对照层后**里外全换 f64**（用户 2026-12-01 定，见 design/precision.md；2026-12-05 起直接用 f64 和 `math.Vec3d`） | 瓦片存绝对坐标、跨瓦片在同一坐标系里算，大世界里 f32 不够；标量代码用不上 SIMD，f64 代价小 |
| `rcContext`（日志、计时的虚函数） | 去掉日志；计时用可选的回调（阶段名 + 时长，N5 做性能时加） | 出错走 Zig 的错误；计时只在需要时开 |
| 位域（区间高 13 位、连接 24 位……） | 普通字段，取值范围不变 | 好读；内存多一点不要紧（N5 量过再定要不要压） |
| 不稳定的 `qsort`（轮廓的洞、BV 树的划分） | 稳定排序 | 结果和平台无关。BV 树里坐标相同的多边形很常见，对照时把 C++ 版的 `qsort` 也换成稳定排序才逐位一致 |
| `rcAlloc` / `dtAlloc` 全局分配函数 | 每个函数显式传分配器 | 和引擎一致 |
| `dtStatus`（失败位 + 细节位，混在返回值里） | 失败是 Zig 错误（`InvalidParam`、`Failed`）；「缓冲区不够」「节点用完」「结果不完整」放进结果的 `Detail` | 不会忘了检查失败 |
| 输出参数是指针 + 容量 + 数量指针 | 输出缓冲区是切片（容量就是长度），数量在返回的结果里；向量是 `math.Vec3d`，点积、叉积、长度、距离、插值、单位化用 core.math（用户 2026-12-05 定：类型和向量运算统一），Detour 自己只留 xz 平面的小函数；瓦片数据、层头这类字节布局里是 `[3]f64`，顶点数组是 `[]f64` 用 `vert` 取 | 好用，不会越界；点积按分量从左到右累加（和上游逐位一样） |
| 随机数是 `float (*frand)()` | 调用方给一个有 `next() Real` 的对象（编译期鸭子类型） | 没有全局状态 |
| `dtPolyQuery` 虚类 | `queryPolygonsWith(ctx)`：任何有 `process(tile, refs)` 的对象 | 编译期展开，没有虚调用 |
| 瓦片数据是一整块字节（`dtCreateNavMeshData` 打包，加载时修指针） | 先照搬这个布局（一块内存、视图指进去） | 存盘 / 加载、TileCache 都直接用它；不用另写序列化 |
| `dtQueryFilter` 默认不是虚函数 | 普通结构体（区域代价、包含 / 排除标记） | 和上游默认一致；要自定义代价时再加回调 |
| 单线程 | 单个瓦片仍是单线程；`pipeline.TiledBuild.buildAll` 把瓦片放到 `core.TaskPool` 上并行建，再按瓦片顺序加进网格（结果和串行逐字节一样） | 瓦片之间互不相干；和物理一样用全程序一个池 |
| 建网格的整个流程在 RecastDemo 里（不在库里），每个瓦片光栅化时用 chunky mesh 筛三角形 | `pipeline.zig`：`Settings`（世界单位和角色尺寸）换算成 `rc.Config`；三角形初始化时按瓦片分桶（xz 包围盒和含边框的瓦片相交，桶里保持原顺序） | 库自己就能从三角形建网格；不相交的三角形本来就被光栅化跳过，分桶不改结果（对照验过）、省掉遍历 |
| 群体的更新开关是 `unsigned char` 位掩码、角色序号 `int`（满了是 −1） | `UpdateFlags` packed struct（位和上游一致）；序号 `usize`，满了是 `null`；各组件的缓冲区是切片 | 和 Detour 的写法一致 |
| TileCache 的压缩器、建瓦片回调是虚类，临时内存由调用方给的 `dtTileCacheAlloc` 分 | `TileCache(Compressor, MeshProcess)` 编译期选定；临时内存是自带的 arena，每建一个瓦片重置；障碍是带标签的联合 | 和「编译期选定实现」的约定一致，没有虚调用 |
| TileCache 各抄了一份 RecastMesh（字节顶点） | 轮廓直接用 Recast 的 `Contour`，三角化、合并、去顶点和建边共用 recast/mesh.zig 的 `buildPolys`、`buildEdges`、`storeAdjacency` | 少一份几百行的重复；顺带有了 Recast 后来加的「放松的三角化」兜底 |
| 压缩用 RecastDemo 里的 FastLZ（C） | 移植成 Zig（`tile_cache/fastlz.zig`），压出来和 C 版逐字节一样；解压每个读写都查边界 | 层数据大片重复，LZ77 快而够用；不引新的库 |
| 几何输入是三角形 | 输入是 `core.math.TriMesh`（物理包里统一的三角网格类型，标记是每个三角形的区域，用户 2026-12-05 定）；`from_physics.zig` 的 `PhysicsNavMesh` 用 `Shape.appendTriangles` 从物理世界取静态物体的三角形（可按对象层筛；三角形在形状本地用 f32 算、再加 f64 的质心位置），`update` 只重建变了的物体前后包围盒（加瓦片边框）盖到的瓦片，瓦片网格变了时整个重建 | Recast 本身和来源无关；网格布尔挖的关卡、物理世界、读的文件都是同一个类型；编辑器里改关卡后只重建局部 |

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
| `findPolysAroundCircle` / `Shape`、`findLocalNeighbourhood`、`findRandomPointAroundCircle` | `if (!getPortalPoints(...)) continue;` 永远不跳过（`dtStatus` 不会是 0），失败时用了没初始化的端点 | 失败就跳过 |
| `findDistanceToWall` 范围里没有墙时 | 墙上的点没初始化 | 取中心点（文档说这时没意义） |
| `sampleVelocityAdaptive` 方向数是偶数时 | 样式的最后一个点写到了下一个位置（中间留个没初始化的点） | 写在当前位置。默认是 7（奇数），对照里只用奇数 |
| TileCache 的 `removeVertex` | 临时顶点数组按 `48×3` 开、按 `×4` 写，洞大时越界；边、洞定长 48，超了不去顶点或报错 | 用 Recast 的版本（按需分配） |
| TileCache 的单调分区 | 区域的邻居数组 16 个、加的时候不查，会越界 | 满了不再加 |
| `dtTileCache::buildNavMeshTile` | 瓦片序号检查用 `>`，等于 maxTiles 时越界读 | 用 `>=` |
| FastLZ 解压 | 匹配长度 / 距离字节读不查边界，空输入读 `input[0]` | 都查，坏数据报 `error.Corrupt`，空输入返回 0 |

除了 `sampleVelocityAdaptive` 那条，这些在对照的用例里都没碰到（结果逐位一致）。TileCache 共用 Recast 的三角化后多了「放松的三角化」兜底，
只在轮廓乱了（C++ 版会出不完整的三角形）时和 C++ 版不同，对照里也没碰到。

删对照层后修的（改了瓦片数据，和 C++ 版不再逐字节一样）：`dtCreateNavMeshData` 给 BV 树留 2n 个节点、只用 2n−1 个，
多出的全 0 节点在遍历时是「多边形 0、包围盒在瓦片原点」的叶子，查询框盖到瓦片原点时多边形 0 会出现两次。
现在只留 2n−1 个（读的时候按头里的节点数，上游建的数据也能加载）；回归快照里只有瓦片数据的哈希变了。

## 进度

- **N1 Recast 完成**（2026-12-01）：`src/physics/navigation/recast/` 九个组件文件（heightfield、rasterization、filter、area、region、contour、mesh、mesh_detail、layers），
  `recast/root.zig` 是对外接口。对照（C++ 对照层，N5 已删）：三个演示网格 × 三种分区，整网格和
  32 格瓦片（带边框，和 Sample_TileMesh 一样）两种建法，高度场区间、紧凑高度场（格、区间、区域类型、距离场、区域）、轮廓、
  多边形网格、细节网格（f32 逐位）、高度场分层全部和 C++ 版一致。
- **N2 Detour 完成**（2026-12-01）：`src/physics/navigation/detour/`：common（向量和几何）、node（节点池、开放表）、nav_mesh（瓦片、连接、
  离网连接、编号、瓦片状态）、builder（建瓦片数据、BV 树）、query（全部查询）。瓦片数据是 extern 布局，和 C++ 版逐字节一样。
  对照：三个演示网格按 32 格瓦片建（41～121 个瓦片、每个网格 5～6 个离网连接、136～497 条跨瓦片连接），
  新建的瓦片数据、连好后的瓦片数据（连接、离网连接端点）、去掉一个瓦片再加回来都逐字节一致；每个网格 200 + 30 组随机起终点
  （同一个 LCG）上的随机点、最近多边形、范围查询、最近点 / 边界点 / 高度、A* 找路（平均 13～18 个多边形，含走不到的）、
  拉直路径（三种选项）、射线（带代价）、沿表面移动、圆 / 形状内 Dijkstra 和由它取路径、局部邻域、到墙距离、墙段、
  圆内随机点、分片找路（普通和任意角度）全部逐位一致（含状态的细节位）。
- **N3 DetourCrowd 完成**（2026-12-01）：`src/physics/navigation/crowd/`：proximity_grid（邻近格）、path_queue（寻路队列）、
  local_boundary（附近的墙）、path_corridor（路径走廊）、obstacle_avoidance（速度采样避让）、crowd（群体）。
  对照：避让采样 300 组随机的圆 / 墙段 / 参数，网格和自适应采样的速度、采样数逐位一致（`@cos` / `@sin` 和 C 的
  `cosf` / `sinf` 在这些角度上也一样）；群体在三个演示网格上各放 18 个半径 / 速度 / 开关 / 避让档位轮换的角色（几个从离网连接
  起点走到另一头、其余去随机目标或按速度走），走 600 帧，中途换目标、去掉和加回角色、取消目标；每帧后每个角色的位置、
  各种速度、走廊、拐点、邻居、附近的墙、请求状态和计时、采样总数全部逐位一致（共 150 角色帧在走离网连接，nav_test 上 13 个角色的
  路径是不完整的）。
- **N4 DetourTileCache 完成**（2026-12-01）：`src/physics/navigation/tile_cache/`：fastlz（压缩）、layer（层的头、压缩 / 解压、盖障碍）、
  layer_mesh（单调分区、轮廓、多边形网格和门口）、tile_cache（瓦片、障碍、请求队列、重建）。对照：FastLZ 九种长度（含走 2 级的
  64 KB 以上）压出来逐字节一样；三个演示网格按 48 格瓦片分层（30～60 层），每层压缩后的数据、缓存的瓦片编号、建好的导航网格逐字节一致；
  每个网格三轮各在随机位置加 8 个障碍（圆柱 / 盒子 / 转过的盒子轮换）、再去掉一半，`update` 每走一步两边的「做完了吗」和整个导航网格逐字节一致
 （多边形数随障碍变，比如 dungeon 142 → 157 → 154）。集成测试：小场景的地面和桥两层入缓存，放盒子堵路后路径绕远、去掉后恢复。
- **N5 性能和建网格的流程**（2026-12-01）：`pipeline.zig`（见上面的取舍），对照里三个演示网格 × 三种分区、
  300 多个瓦片的数据和 C++ 版全部三角形建的逐字节一致；串行和并行建出的网格逐字节一样。
  删对照层前和 C++ 版同输入比的基准（ReleaseFast，两边都用 C 的 malloc，5 次中位数，毫秒；并行 18 线程；
  找路和群体用的是带离网连接的 nav_test）：

  | 用例 | Zig | C++ | Zig / C++ |
  |---|---|---|---|
  | Recast 整网格 ×3（分水岭，含细节网格和分层） | 237～273 | 250～283 | 0.95 |
  | 建瓦片网格 ×3（32 格，串行，含加进网格） | 169 | 249 | 0.68 |
  | 同上，Zig 并行 | 20 | 248（串行） | 0.08 |
  | 找路 + 拉直 1 万对（nav_test） | 143 | 148 | 0.96 |
  | 群体 100 个角色 600 帧 | 369～390 | 430～452 | 0.84～0.88 |
  | TileCache 建全部瓦片 + 32 个障碍 ×3 | 16.5～17.0 | 15.4～17.1 | 0.99～1.09 |

  串行建瓦片快在分桶（C++ 版每个瓦片遍历全部三角形）。VTune（`vtune -collect hotspots -knob sampling-mode=sw -- navigation-bench.exe 整网格`）
  看整网格：两边的热点一一对应（细节网格的 distPtTri / completeFacet / distToTriMesh、光栅化的 dividePoly、区域生长），
  每项 Zig 都不慢，单线程再快要改算法（自己定的：不做，并行已经拿到大头）。
  pipeline 还有 `buildTileLayers`（TileCache 的分层，压缩后和 C++ 版自己的分层逐字节一致）、`tileCacheParams`。
  之后删了 C++ 对照层和 C++ 构建；删前在三个演示网格上把建瓦片、查询、群体、TileCache 的结果记成哈希
 （`tests/snapshot.zig`）。纯 Zig 的基准是 `zig build bench-navigation -Doptimize=ReleaseFast`（`bench.zig`），删完时的数（毫秒，
  18 线程）：建瓦片网格 ×3 串行 183、并行 19；找路 + 拉直 1 万对 139；群体 100 个 600 帧 382；TileCache 分层 + 建全部 +
  32 个障碍 ×3 106（比上表多了分层）。找路和群体改用 pipeline 建的 nav_test（没有离网连接），数和上表不直接可比。
- **向量换成 `@Vector`**（2026-12-01，用户定里外全换）：点和向量（参数、返回值、字段、局部变量）都是向量，
  顶点数组和瓦片数据、层头里的字节布局用数组，整数的格坐标（轮廓、多边形网格的顶点）不变。先换成 f32 向量时回归快照没变（结果逐位一样）。
- **坐标换 f64**（2026-12-01，用户定，见 design/precision.md）：全用 f64（当时叫 `Real`，2026-12-05 统一到 core.math 后直接写 f64 / `Vec3d`），瓦片数据各段 8 字节对齐（网格数据版本 8）、
  TileCache 层头版本 2；物理适配不再要 `origin`。换前换后比过：三个演示网格的多边形数、顶点数、3 × 300 对随机点的寻路成功数一样，
  路径总长相对差百万分之五；回归快照重算。基准没有变慢（数字见 precision.md §5），瓦片数据多约 17%。
  基准换前 / 换后接连跑：建瓦片串行 183 / 186、并行 19 / 18、找路 139 / 134、群体 382 / 382、TileCache 125～132 / 136～138
 （这台机器上波动 ±5%，按持平算）。

## 对照

和 Manifold 一样：上游源码拷进 `third_party/recastnavigation`（见其 UPSTREAM.md），移植期间用 Zig 构建系统编成静态库、
包一层 C 接口（当时的 `src/physics/navigation/oracle/`），同样的输入两边各算一遍比结果；编译参数 `-ffp-contract=off`
（和 Zig 一样不合并乘加），这样 f32 的结果能逐位比。N5（2026-12-01）删了对照层和 C++ 构建，上游源码留作参考；
之后靠 `tests/snapshot.zig` 的回归快照（删前算的哈希）发现结果变化。

## 目录

```text
src/physics/navigation/
  root.zig        对外接口和测试入口
  pipeline.zig    从三角形建导航网格的整个流程（按瓦片、三角形分桶、并行）
  from_physics.zig 从物理世界的静态几何建网格、按变化局部重建
  tests/          集成测试：scene.zig（小场景跑 Recast 整个流程、建 Detour 网格、各种查询、一群角色绕开台子、TileCache 加减障碍）、
                  snapshot.zig（演示网格上的回归快照）、testutil.zig（演示网格、读 OBJ、LCG；对外是 `navigation.testing`）
  recast/         建导航网格（每个上游源文件一个组件文件）
  detour/         导航网格和查询（common、node、nav_mesh、builder、query）
  crowd/          群体（proximity_grid、path_queue、local_boundary、path_corridor、obstacle_avoidance、crowd）
  tile_cache/     动态障碍（fastlz、layer、layer_mesh、tile_cache）
```
