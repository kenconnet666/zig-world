# 网格布尔运算：Manifold 的 Zig 移植

用户 2026-11-30 定：把 Manifold（`C:\code\refs\manifold`）移植成 Zig；**不搬 C++、不照搬，按我们的需要取舍**；
和 Jolt 一样做性能优化（VTune）和对照测试。顺序（自己定的）：Jolt 移植做完之后、导航之前。
上游：elalish/manifold v3.5.2（`11235e6`，Apache-2.0）。每个移植来的文件头写 `移植自 Manifold v3.5.2 <原文件>（Apache-2.0）`。

## 用来做什么（决定取舍）

编辑器里的关卡几何（CSG 刷子：并、差、交，挖洞、开门窗）、程序化建模（拉伸、旋转、凸包、按平面切）、
导入网格的修复和检查（是不是流形、体积、亏格）。顶点带的属性（UV、法线、颜色）要跟着布尔运算走，
所以属性通道（MeshGL 的 `vertProperties`、`mergeFromVert`、运行 / 原始网格编号）保留。

## 算法（上游的做法，照搬结论）

- 网格是带半边的三角形网格（`Impl`：顶点位置 f64、半边、属性、每个三角形的来源 `TriRef`），保证是 2 流形。
- 布尔（Julian Smith 的论文 "Robust Boolean Operations"）：所有判断都是"阴影"测试加**符号扰动**（按顶点法线方向无穷小地推开，
  不会出现退化的相交），所以对任意浮点输入都给出流形结果。
  1. 两个网格的三角形各建一棵包围盒树（按莫顿码排序的基数树 `Collider`），找边对面的候选。
  2. `Kernel11`（边对边投影的交点和符号）、`Kernel02`（点对面）、`Kernel12`（边对面）→ 交点和缠绕数增量 `x12 / x21`。
  3. 顶点的缠绕数 `w03 / w30`：沿连通分量传播（并查集）。
  4. `BooleanResult`：按运算保留的顶点、新交点；每个面上的新边按顺序连成多边形，三角化（`Face2Tri` → `Triangulate`）；
     再简化拓扑（去掉短边、共线边、退化三角形）。
- 很多个网格的并：CSG 树把不相交的直接合成（Compose），相交的按大小用优先队列两两做。

## 取舍（自己定的）

| 上游 | 我们 | 理由 |
|---|---|---|
| `Manifold` 是惰性的 CSG 树（`shared_ptr<CsgNode>`，用到时才算） | `Manifold` 直接持有算好的网格；批量布尔是显式的 `batchBoolean(list, op)`（里面照上游：不相交的合成、相交的按优先队列两两做） | 少一层隐式状态；编辑器自己管什么时候算 |
| `ExecutionContext`（取消、进度） | 先不做 | 编辑器里用到时加 |
| TBB 并行 / 串行两套 `parallel.h` | 串行写对，热点用 `core.TaskPool` 并行（和物理一样） | 一套线程池 |
| `Vec<T>`、`std::map` 等容器 | `std.ArrayList`、显式分配器 | 和引擎一致 |
| 2D 的 CrossSection 靠 Clipper2 | 后面做（上游有不依赖 Clipper2 的实验后端 `cross_section_boolean2.cpp` 可以参考） | 先做三维 |
| 光滑（smoothing、半边切线）、SDF 等值面、闵可夫斯基和、OBJ 读写、`MeshGL::Merge` | 后面用到时做 | 核心先做对 |
| 细分里的「四边形」（靠半边切线标记） | 只移植三角形的划分 | 没有切线就没有四边形；球和以后的 Refine 够用 |
| `math.h` 里的确定性三角函数；球的顶点映射上游用 libm 的 `cos` | `trig.zig` 移植同一套（来自 musl），球也用它 | `@sin` / `@cos` 在 LLVM 后端可能变成 libc 调用，各家末位不同；要结果和平台、后端无关 |
| `SpectralNorm` 走完整 SVD | AᵀA 的最大特征值（循环 Jacobi）开方 | 只用来缩放 epsilon，不需要和上游逐位一致 |
| `FlipTris`（镜像变换时三角形翻面）把旧半边的属性顶点留在反向后的半边上 | 属性顶点跟着起点走 | 半边的属性顶点属于它的起点（`CreateHalfedges`、`GetMeshGL` 都这么用），上游翻面后对不上，是上游的问题（带属性的镜像才会遇到；对照测试里镜像一个带属性的立方体，C++ 版 16 个属性顶点和位置对不上，我们 0 个） |
| 稳定排序 | 「键 << 32 \| 序号」的整数排序 | 结果和稳定排序一样，快 |
| 三角化的耳朵队列 `std::multiset` | 带插入序号的堆 + 惰性删除 | 等价（同代价先插入的先出），不用平衡树 |

## 阶段

| 阶段 | 内容 | 上游 | 验收 |
|---|---|---|---|
| M1 | 半边网格、MeshGL 导入导出（合并顶点、属性）、排序（莫顿码）、碰撞树、构造（四面体、立方体、球、圆柱、拉伸、旋转，含多边形三角化）、变换、属性（体积、面积、亏格、包围盒、是不是流形） | `impl`、`shared.h`、`sort`、`collider.h`、`constructors`、`polygon`、`properties` | 上游对应测试；和 C++ 版对照导出的 MeshGL |
| M2 | 布尔：相交核、缠绕数、结果组装、面三角化、拓扑简化、批量布尔、合成 / 分解 | `boolean3`、`boolean_result`、`face_op`、`edge_op`、`csg_tree`、`disjoint_sets.h` | 上游 boolean 测试；和 C++ 版对照（顶点 / 三角形数、亏格、体积、面积、导出的网格）；基准 |
| M3 | 按平面切 / 分开、凸包（quickhull）、切片 / 投影、射线、简化 | `manifold.cpp`、`quickhull`、`face_op` | 同上 |
| M4 | 性能：VTune 对照找热点，热点并行 | — | 基准和 C++ 版比 |

## 对照

和 Jolt 一样：C++ 版拷进 `third_party/manifold`（只留 `src`、`include`、`LICENSE`，见其 UPSTREAM.md），
Zig 构建系统编成静态库（不带 TBB、不带 CrossSection），包一层 C 接口放在 `src/manifold/oracle/`，同样的输入两边各算一遍比结果。
移植完删对照层和 C++ 构建（上游源码留作对照）。

## 目录

```text
src/manifold/
  root.zig            对外接口（Manifold、MeshGL、Quality、三角化）和测试入口
  manifold.zig        Manifold 类型：查询、变换（平移 / 缩放 / 旋转 / 镜像）、AsOriginal
  impl.zig            半边网格（上游 Impl、shared.h）：建半边、法线和共面分组、变换、体积 / 面积
  mesh_gl.zig         MeshGL 格式和导入 / 导出
  sort.zig            按莫顿码排序、去掉删除的顶点和三角形、压缩属性
  edge_op.zig         拓扑清理：捏点、重复边、折叠短边 / 共线边、翻转退化三角形
  collider.zig        碰撞树（莫顿码基数树）
  polygon.zig         多边形三角化（凸快速路径 + 耳切法）
  subdivision.zig     细分（球用）
  constructors.zig    构造：四面体、立方体、圆柱 / 圆锥、球、拉伸、旋转体；默认段数
  linalg.zig          双精度向量、矩阵、包围盒、投影、CCW
  trig.zig            确定性的三角函数
  oracle/             C++ 版对照层和对照测试 compare.zig（移植完删）
```

## 进度

- M1 完成（2026-12-01）：对照测试（`zig build test-manifold-oracle`）里四面体、立方体、圆柱 / 圆锥、球（4～64 段）、
  拉伸（带洞、扭转、尖顶）、旋转体（整圈 / 半圈）、三种变换、五组多边形三角化和 C++ 版比：
  顶点和三角形的顺序完全一致，位置差 ≤ 1e-14（球的 cos 两边不是同一个实现）。
  没做的：Decompose 和 properties.cpp 里的自相交 / 曲率 / 最小间距等检查（归到 M3）。
- M2 完成（2026-12-01）：`boolean3.zig`（相交核、缠绕数）、`boolean_result.zig`（结果组装、属性）、`face_op.zig`（面三角化）、
  `csg.zig`（合成、批量并 / 交 / 差）。对照测试：立方体 / 球 / 圆柱两两 18 种布尔、旋转后的链式布尔、七个网格的批量并 / 差 / 交、
  带属性的网格做布尔和变换，和 C++ 版导出的 MeshGL（属性、三角形、合并表、分段）完全一致，位置和属性差 ≤ 1e-12。
  合成时上游用变换后的近似包围盒（Arvo）判断不相交，我们的变换已经做过、用精确的包围盒：旋转过的输入在包围盒刚好贴着时，
  两边可能一个走合成、一个走布尔（结果几何一样）。
