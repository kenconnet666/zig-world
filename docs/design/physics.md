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
| Body 对象逐个分配，BodyManager 存指针数组 | 物体列 + 运动列（`MultiArrayList`，活动的排前面），见下文 P4 | performance.md；用户定的方案 B |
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

P4 的任务系统用引擎的（plan.md："引擎的任务系统，P4 做"），还没有就先做最小的（固定线程 + 任务队列 + 依赖计数，参考 Jolt JobSystemThreadPool）。

### 列存的布局（自己定的，在用户定的方案 B 里）

- **物体列**：`std.MultiArrayList`，一行一个物体，按 `BodyId.index` 索引，每个字段一列：位置（f64）、旋转、包围盒、形状、用户数据、碰撞组、
  摩擦 / 弹性、对象层 / 宽相层、运动类型、标志、序号、在运动列里的下标。空槽位走空闲链，复用时序号加一。
- **运动列**：另一个 `MultiArrayList`，只给动态 / 运动学物体（以及允许切换的静态物体）：线 / 角速度、逆惯量对角和旋转、力 / 力矩、
  逆质量、阻尼、速度上限、重力系数、岛编号、运动质量、能不能睡、自由度、迭代次数覆盖、睡眠测试球和计时、回指物体的下标。
  **活动的物体连续排在前面**：唤醒 / 入睡时和分界处的行交换（更新两边的下标），积分、睡眠检测直接循环前 n 行、能 SIMD。
  上游的"活动物体编号数组"就是这一段的回指列。
- **没有逐物体的锁**（上游的 BodyLock）：应用在两步之间改物体，步进里的并行任务按岛 / 按行段分数据；这样省掉一层互斥。
- 分步做：P4a 物体存储和创建（`physics/body/`）→ P4b 只积分的步进，和 C++ 版对照自由落体 → P4c 接触、岛、求解器、睡眠 →
  P4d 连续碰撞检测、传感器 → P4e 任务系统、多线程。
- P4a 做完：`body/settings.zig`（创建设置、运动类型 / 质量 / 自由度、质量和惯量怎么来）、`body/bodies.zig`（两组列、增删、唤醒 / 入睡、逆质量和逆惯量、睡眠检测的球、
  宽相要的物体视图）。宽相找物体对会按层重排传进去的活动物体数组，和上游一样先抄到临时数组（不能直接传运动列的回指列）。
- P4b 做完：`world.zig`（上游 PhysicsSystem + BodyInterface，三个层过滤器是编译期类型参数）、`settings.zig` 的 `PhysicsSettings`。
  步进现在是：宽相更新 → 重力 / 力 / 阻尼 / 陀螺力 → 限速、转、平移 → 包围盒、最后一个子步检测睡眠和清力。
  和 C++ 版逐步对照（`test-jolt-compare`，单线程）：随机四种形状、含运动学和静态物体、给定质量、两个子步、慢物体陆续入睡，
  每步活动物体的顺序逐个相同；两秒内位置最大差 2×10⁻⁶ 米、速度 2×10⁻⁶ m/s、旋转 1 - |q₁·q₂| ≤ 1.5×10⁻⁷。
  对上顺序要的两处：宽相按层排序改用移植来的上游 QuickSort（`quick_sort.zig`；std 的 pdq 排等值的顺序不一样，而一层里全是等值，
  排完的顺序就是唤醒顺序）；睡眠检测丢掉哪个轴用 `math.minComponentIndex`（和上游的相等取法一样）。
  对照场景的位置要加随机偏移：规整格子里各轴跨度只差浮点噪声，建树按哪个轴分取决于包围盒的最后一位（C++ 版开了 FMA）。
- P4c 做完：`constraints/`（`contact_part.zig` 约束部件、`contact_manager.zig` 接触缓存和接触约束、`island_builder.zig` 岛），
  步进按上游单线程的顺序：宽相更新准备 → 重力 → 找碰撞（活动物体 16 个一批在旧树上找对、再逐对窄相，窄相唤醒的物体插队）→ 换树 → 岛 →
  按岛解速度（接触按键排序、热启动、迭代、存冲量）→ 积分 → 接触缓存轮换 → 按岛解位置、包围盒、整岛入睡。
  和 C++ 版对照（`test-jolt-compare`）：球落地停稳入睡位置差 3×10⁻⁷ 米、弹性球 8×10⁻⁷ 米、斜着的盒子 / 胶囊 / 圆柱翻倒 3×10⁻⁵ 米；
  20 个方块的堆偏差从浮点误差起指数增长（30 步 2×10⁻⁷、60 步 6×10⁻⁶、90 步 7.6×10⁻⁴ 米，堆叠本来就是混沌的），
  活动物体的顺序（唤醒、入睡）100 步内每步都一样。
  还没移植：大岛拆分（LargeIslandSplitter，128 个约束以上的岛，和任务系统一起在 P4e）、强化的去内部边（InternalEdgeRemovingCollector，P2 漏了，
  开了也按普通碰撞做）、接触监听器（P6）。

## 正确性

- 上游的单元测试（656 个，其中 Physics 280、Math 243、Geometry 30）按阶段移植成 Zig 测试，是每段的验收。
- **对照**：C++ 版 Jolt 留在 `src/physics/oracle`（构建步骤 `test-jolt-oracle`、`test-jolt-compare`、`bench-jolt-oracle`），移植版功能对齐前不删。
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
  collision/      P2 形状间碰撞
  body/           物体编号（P3 起宽相就用）、创建设置和列存（P4）
  world.zig       P4 物理世界和步进（上游 PhysicsSystem）
  settings.zig    常数和 PhysicsSettings
  quick_sort.zig  上游的排序（等值顺序和上游一样）
  oracle/         C++ 版 Jolt 的对照层和逐步对照测试（移植完成后删）
```
