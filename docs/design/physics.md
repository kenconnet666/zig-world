# 物理：Jolt 的 Zig 移植

用户 2026-11-30 定：把 Jolt 移植成 Zig，**不必和上游完全一致，而是更适配我们**；持续做到移植完成。
上游：`third_party/jolt`（jrouwe/JoltPhysics `56d45090`，MIT）。每个移植来的文件头写 `移植自 JoltPhysics 56d45090 <原文件>（MIT）`。

## 范围（自己定的，按用户"移植完成"的要求做到 P6）

| 阶段 | 内容 | 上游 |
|---|---|---|
| P1 | 几何：AABox、平面、最近点、凸体支撑函数、GJK、EPA、射线求交、凸包构建、AABB 树构建 | `Geometry/`、`AABBTree/`、`TriangleSplitter/` |
| P2 | 形状和形状间碰撞：球、盒、胶囊、圆柱、凸包、三角形、网格、高度场、复合、缩放 / 平移旋转 / 偏移质心；接触流形 | `Physics/Collision/Shape`、`Collision*.cpp`、`ManifoldBetweenTwoFaces` |
| P3 | 宽相（四叉树）和查询：射线、形状相交、形状扫掠、点 | `Physics/Collision/BroadPhase`、`NarrowPhaseQuery` |
| P4 | 任务系统、物体、积分、岛、接触约束、求解器、睡眠、连续碰撞检测、传感器 | `Physics/Body`、`PhysicsSystem`、`ContactConstraintManager` |
| P5 | 约束：固定、点、距离、铰链、滑动、锥、扭摆、六自由度 | `Physics/Constraints` |
| P6 | CharacterVirtual、接触事件 | `Physics/Character` |

不移植：GPU 计算（Compute、Hair、Shaders）、ObjectStream / RTTI、调试渲染（用我们自己的画布画）。软体、载具、布娃娃用到时再移植。

## 和上游不同的地方（自己定的）

| Jolt | 我们 | 理由 |
|---|---|---|
| 形状是虚函数类层次，碰撞查二维函数表 | 形状种类固定，`union(enum)`，碰撞分派是编译期 `switch` | 能内联；漏写组合是编译错误 |
| 每种形状重写一堆虚函数 | 种类只写自己有的操作，其余用 `shape.zig` 的默认实现（`@hasDecl` 编译期选；凸形状没写射线 / 点测试时退回 GJK） | 少写重复代码，种类文件只讲自己 |
| 凸形状的支撑函数是虚类，放进 SupportBuffer | `Support` 是个小 union（原点、球、线段、胶囊、盒、圆柱、三角形、点集），调用时 `switch`；只有缩过凸半径的凸包用调用方给的 `Buffer` | 比虚调用便宜，GJK / EPA 不用按形状对实例化 |
| 网格：节点包围盒压成半精度、三角形按叶子块编码，子形状编号是块号 + 块内序号 | 4 叉 BVH，包围盒存 f32（SoA），三角形按叶子顺序存下标，子形状编号就是三角形序号；最多 256 种材质、每片叶子 15 个三角形 | 结构简单、不用保守扩大包围盒；内存多一些，等量过大网格再决定要不要压缩 |
| 装饰形状（缩放 / 旋转平移 / 偏移质心）各写一套碰撞、扫掠、包围盒、支撑面；设置里嵌套内层的设置 | 每种只给 `innerFrame(scale)`（内层形状、它的缩放、内层质心到外层质心的刚体变换），分派表里统一拆包；设置直接给内层 `*Shape`（acquire / release） | 三种形状的碰撞代码合成一处；内层形状可以共享 |
| 静态复合形状的树：半精度包围盒、按中点分；只有一个子形状时换成旋转平移形状 | 和网格共用 `shape/bvh.zig`（f32、分桶表面积启发，每片叶子一个子形状）；一个子形状也建复合形状 | 一套树代码；`Shape.create` 返回的种类不能变 |
| 静态 / 可变复合形状各有一套访问者接口（树的 VisitNodes、分组的 TestBlock） | 都是 `visitNodes` + `visitShape`，可变的把每组 4 个当一个节点；射线、点、碰撞、扫掠的访问者各写一个 | 少一半代码；可变的组内也从近到远 |
| 高度场的访问者各自用 min_y ≤ max_y 判断没有碰撞的子节点 | 遍历给访问者每组 4 个子节点的有效掩码；网格和高度场共用逐个三角形的碰撞 / 扫掠访问者（collision/mesh.zig） | 负缩放把反着的盒子翻成有效的，掩码不受影响；少一套访问者 |
| `BodyID`（23 位下标 + 8 位序号 + 宽相位） | 一样，`BodyId` 是 32 位的 packed struct（不用 core 的 64 位句柄） | 宽相的树、物体对、接触缓存都按 32 位存，和上游一致好对拍 |
| 宽相四叉树直接读 `Body`（BodyManager） | 树只认物体编号，包围盒 / 对象层 / 能不能配对从调用方给的 bodies 视图读；节点包围盒是普通 f32，写用 `@atomicStore` / `@atomicRmw(.Min/.Max)`；节点池开新页用原子自旋锁 | 物体怎么存（P4）和树无关；Zig 0.17 的锁要 io，开新页很少走 |
| `PhysicsMaterial` 引用 | 材质是 `u32` 编号 | 上游的材质只有调试名和颜色，摩擦、弹性在物体上 |
| `ShapeSettings::Create` 返回带错误字符串的结果 | `Shape.create(gpa, Settings)` 返回错误联合（错误名就是原因），`acquire` / `release` 显式引用计数 | Zig 的错误处理；设置结构体给编辑器和 jsonc 用 |
| 收集器、过滤器是虚接口 | 编译期泛型（`anytype` 上下文） | 零开销 |
| `Vec3` / `Vec4` / `Mat44` 自己的 SIMD 类 | 我们的 `math`（`@Vector`），缺的运算补进 `math` | 一套数学类型 |
| `Real` 可切单 / 双精度 | 位置固定 f64，其余 f32 | 少一层编译开关；双精度只慢约 8%（实测） |
| `Ref<>` 引用计数、自己的容器和 STL 分配器 | 句柄池（32 位代数）、`std.ArrayList`、显式分配器 | 和引擎其他部分一致 |
| Body 对象逐个存放 | 句柄池；热数据按列存（P4 起） | performance.md |
| TempAllocator 不够就终止进程 | 每步帧 arena，失败返回错误 | lifecycle.md |
| 自带线程池 | 引擎的任务系统（P4 做） | 全程序一个线程池 |
| 接触监听器在工作线程上回调 | 各线程写自己的缓冲，按确定顺序合并，步进后在所有者线程上发 kernel 事件 | lifecycle.md 的跨线程规矩 |
| 设置走 ObjectStream / 二进制流 | 普通结构体，jsonc 读写、Schema 自动生成 | 编辑器属性面板直接用 |
| 断言 | 能出错的返回错误，内部不变量 `std.debug.assert` | |

修掉的上游问题：扁平凸包的射线测试读了面末尾之后的顶点下标（越界）；三角形包围盒在缩放为负时把半径扩展变成收缩；缩放形状在缩放为负时内切半径变负（改成取绝对值）。
还没移植的形状功能：浮力用的浸没体积（`GetSubmergedVolume`）、软体顶点碰撞、取三角形（`GetTrianglesStart`）、高度场和可变复合形状的
`Clone`、叶子形状 / 子形状用户数据（`GetLeafShape`、`GetSubShapeUserData`）——用到时加。
高度场的 GetHeights / SetHeights / GetMaterials / SetMaterials 行步长不能为负（自己定的，倒着的数据先翻过来）。

## P4 物体存储（用户定：一开始就列存，方案 B）

用户 2026-11-30 定：P4 一开始就按列存做（下表的 B），不先照上游。对照测试照样要过：差异难定位时按子系统（积分、岛、求解器）逐步和 C++ 版比中间结果。

P3 做完时的状态：宽相的树只认 `BodyId`，物体的包围盒 / 对象层 / 宽相层 / "能不能配对"从调用方的 bodies 视图读；
窄相查询（NarrowPhaseQuery）要锁物体、取 TransformedShape，和物体怎么存绑在一起，留到 P4 一起做。

上游：`Body`（双精度约 160 字节：位置、旋转、包围盒、形状、`MotionProperties*`、摩擦、弹性、层、标志……）逐个分配，
`BodyManager` 存指针数组；`MotionProperties`（速度、逆惯性、力、阻尼……约 3 条缓存行）另外分配，只有动态 / 运动学物体有。
求解器按岛遍历约束，约束里存 `Body*`。

| 方案 | 做法 | 好处 | 代价 |
|---|---|---|---|
| A 照上游 | `Body` 结构体 + 按下标的连续数组（不再逐个分配）；`MotionProperties` 另一个池 | 移植快、和对照版逐步比好查；性能先和上游齐平 | 不是列存，积分 / 睡眠检测的循环读整个 `Body` |
| B 列存 | 每个字段一列（按 `BodyId.index`）；运动数据另一组列，只给动态 / 运动学物体，按活动物体连续存 | 积分、睡眠、宽相更新能 SIMD、只读用到的列 | 上游每处 `Body&` 都要改写，和对照版的差异难定位，P4 要多花很多时间 |
| C 先 A 后 B（推荐） | P4 先按 A 做到对照测试通过、基准和上游齐平；再按基准看哪些循环值得列存，单独一步改（整理提交） | 符合"先量再优化"和本文"单线程先追平再靠列存超过"的顺序；每一步都可验证 | 列存晚一步 |

还要一起定：P4 的任务系统用引擎的（plan.md 里写了"引擎的任务系统，P4 做"），还没有的话先做一个最小的（固定线程 + 任务队列 + 依赖计数，参考 Jolt JobSystemThreadPool）。

## 正确性

- 上游的单元测试（656 个，其中 Physics 280、Math 243、Geometry 30）按阶段移植成 Zig 测试，是每段的验收。
- **对照**：C++ 版 Jolt 留在 `src/physics/oracle`（构建步骤 `test-jolt-oracle`、`bench-jolt-oracle`），移植版功能对齐前不删。
  同一批场景两边各跑一遍逐步比较物体状态，按容差比（自己定的：SIMD 指令选择不同，求和顺序不同，逐位相同做不到也没必要）；
  我们自己的版本保证"同一程序、同样的输入，结果逐位相同"。
- 性能：`bench-physics` 和 `bench-jolt-oracle` 同一个场景对比，单线程先追平（差距 ≤ 10%），再靠列存和任务系统超过。

## 目录

```text
src/physics/
  root.zig        对外接口
  geometry/       P1
  shape/          P2
  broadphase/     P3（查询也在这里）
  body/ ...       P4 起
  oracle/         C++ 版 Jolt 的对照层（移植完成后删）
```
