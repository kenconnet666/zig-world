# cad：B-rep 内核（truck 移植）

机械设计的几何内核：精确的曲线曲面（B 样条 / NURBS / 解析几何）、边界表示的拓扑（点、边、环、面、壳、实体）、建模（拉伸、旋转、扫掠）、
布尔和倒圆角、网格化（给显示、物理、导航用）、STEP 读写。总体规划见 [mech.md](mech.md) 的 M2；用户 2026-12-05 定：**移植 truck 做 B-rep**（“按 truck 来”）、
在当前会话里直接做。

## 1. 参考

| 项目 | 许可 | 用法 | 本机 |
|---|---|---|---|
| truck（ricosjp） | Apache-2.0 | **移植**：base、geotrait、geometry、topology、modeling、shapeops、meshalgo、polymesh、stepio；上游 `94a2088` | `C:\code\refs\truck`，对照副本 `third_party/truck` |
| spade | Apache-2.0 / MIT | **移植**约束 Delaunay 三角化（truck 的曲面网格化用它） | `C:\code\refs\spade`（1.9 万行） |
| ruststep | Apache-2.0 | STEP（ISO 10303-21）解析，**移植**用到的部分（truck-stepio 依赖它） | `C:\code\refs\ruststep`（3.3 万行） |
| vcad | Apache-2.0 | 参考 / 可移植：**持久拓扑命名**（`vcad-kernel-naming`：面按生成操作命名，布尔后继承、分裂加序号，边按相邻两面命名，解析失败明确报“丢了 / 有歧义”）、特征、约束、STEP | `C:\code\refs\vcad` |
| curvo | MIT | 参考：NURBS 的插值、拟合、求交、偏移、布尔（曲线） | `C:\code\refs\curvo` |
| verb、tinynurbs、NURBS-Python | MIT、BSD-3、MIT | 参考：NURBS 教科书算法（The NURBS Book 的 A2.x～A5.x）的三种写法，核对边界情况 | `C:\code\refs\verb` 等 |
| brepkit | **AGPL** | 只看思路（不抄代码）：Rust 的句柄（arena）拓扑、带容差的校验、布尔的工程细节 | `C:\code\refs\brepkit` |
| OCCT（TKBO、TKFillet、TKMesh、TKGeomAlgo） | **LGPL** | 只看思路：工业级布尔、倒圆角、网格化怎么处理退化和容差 | `C:\code\refs\OCCT`（稀疏检出） |

## 2. truck 的结构和规模

| crate | 内容 | 源码 | 测试 |
|---|---|---|---|
| base | 容差（`TOLERANCE = 1e-6`，`near` / `near2`）、导数数组（`CurveDers` / `SurfaceDers`）、牛顿法、包围盒、cgmath 扩展 | 2.8 千行 | 18 |
| geotrait | 曲线 / 曲面的 trait（`ParametricCurve`、`BoundedCurve`、`ParametricSurface3D`、`SearchParameter`、`SearchNearestParameter`、`ParameterDivision1D/2D`、`Cut`、`Concat`、`Invertible`、`Transformed`）和通用算法（预搜索 + 牛顿、自适应细分） | 1.8 千行 | 7 |
| geometry | 节点向量、B 样条 / NURBS 曲线曲面；解析几何（直线、圆、平面、球、环面、抛物线、双曲线）；装饰器（变换、旋转体、拉伸体、参数曲线、求交曲线、同伦面、偏移、倒圆角的滚球面） | 1.6 万行 | 52 |
| topology | 点、边、环、面、壳、实体；壳的条件（连通、封闭、定向、流形）；压缩成可序列化的形式 | 5.1 千行 | 8 |
| modeling | 建模：点、线、圆弧、贝塞尔、同伦、平移扫掠、旋转扫掠、贴面；基本体；`Curve` / `Surface` 枚举 | 2.8 千行 | 25 |
| shapeops | 布尔（求交线 → 切环 → 分面 → 按内外拼）、倒圆角、修复 | 6 千行 | 33 |
| meshalgo | 曲面网格化（参数域细分 + 约束 Delaunay）、法线、合并、分析 | 4.8 千行 | 42 |
| polymesh | 多边形网格类型、OBJ / STL | 2.1 千行 | 13 |
| stepio | STEP 读写 | 1.1 万行 | — |

另有约 365 个文档示例（多数是可以直接当测试的小例子）。

## 3. 移植方式（自己定的，2026-12-05）

**不照搬 Rust 的写法，按本仓库的约定重写**（docs/conventions.md），对照 truck 的算法和测试。

### 3.1 位置和依赖

在 `src/physics/cad/`（用户 2026-12-05 定：并进 physics，不单独成包，和刚体、csg、multibody 配合好），用 `physics.cad`，
测试在 `test-physics` 里（`-Dtest-filter` 挑）。不知道界面和显卡。

```
src/physics/cad/
  root.zig
  geom/       曲线曲面：base（容差、导数、牛顿、参数范围）、knot、bspline_curve、bspline_surface、nurbs（曲线和曲面）、
              specified（解析几何）、algo（搜参数、细分）、decorator 各件、curve / surface（建模用的联合）
  topo/       拓扑：store（句柄池）、wire、shell（条件检查）、solid、compress
  model/      建模：builder、sweep、primitive
  ops/        布尔、倒圆角 / 倒角、修复
  mesh/       网格化：cdt（spade 移植）、tessellate、analyze
  sketch/     草图和约束求解、轮廓
  step/       STEP 读写（part21、write、read）
  parts/      标准件（齿轮 / 齿条、螺栓 / 螺母、轴承、液压缸、连杆），在 model 和 ops 之上
```

### 3.1.1 和 physics 其他部分的配合

并进 physics 之后（用户 2026-12-05 定），各部分靠共用的类型配合，各自的内部结构不互相转换：
- **网格只有 `core.math.TriMesh`**：网格化的结果（`ShellMesh.toTriMesh`、`weld`）、`mesh.analyze` 的输入（干涉线、射线内外、体积、
  质量属性）都是它，和 csg（`Manifold.fromTriMesh / toTriMesh`）、刚体的网格形状、导航建网格同一个类型。
  原来 analyze 自己有一个 `Tris` 视图，已删掉。
- **干涉**：装配算例每帧先用 `mesh.analyze.interference`（扫描修剪 + 三角形求交）找第一次碰上的时刻，碰上之后每帧把两个零件的网格
  焊好交给 `csg` 求交，记重叠最多的那一刻的体积（cm³，算例面板里显示）。B-rep 布尔适合建模（精确曲面、面能被引用），
  每帧几十对的干涉量用网格布尔更快、对整个包进去的情况也对。
- **质量属性 → 多体**：`mesh.analyze.massProperties` 的体积、质心、惯量乘密度后就是 `multibody` 刚体的参数。
- **求解器共用**：草图约束和装配约束都用 `core.math.solve`（QR、牛顿 / LM、自由度分析）和 `core.math.dual`（自动求雅可比）。
- 以后（还没做）：B-rep 布尔失败时退回 csg 做预览；零件放进刚体世界（凸包 / 网格形状）做实时演示；两零件的最近距离（GJK）当测量工具。

### 3.2 trait → 编译期鸭子类型

- Rust 的泛型 + trait 换成 `anytype` 参数和编译期检查：曲线是**有 `subs` / `der` / `der2` / `derN` / `range` 方法的任何类型**，
  曲面同理（`subs(u, v)`、`uder`、`vder`、`uuder`、`uvder`、`vvder`、`derMn`）。trait 的默认方法（`ders`、`front`、`back`、`normal`……）
  写成 `geom/base.zig` 里的自由函数，类型自己有同名的 `pub fn` 时用它的（`@hasDecl`），没有走默认实现——没有虚调用。
- truck 为 `&C`、`Box<C>` 重复实现 trait 的样板全部不要：Zig 的方法调用自动解引用。
- 点和向量都是 `core.math` 的 `@Vector`（`Vec2d` / `Vec3d`，NURBS 的齐次坐标 `Vec4d`），`BSplineCurve(P)` 对 P 泛型：
  加减、数乘、`dot`、`lerp` 对三种维度都通用（`core.math.vec` 的函数本来就是泛型的）。cgmath 的 Point / Vector 之分不要。
- 枚举（`Curve`：直线 / B 样条 / NURBS / 求交曲线；`Surface`：平面 / B 样条 / NURBS / 旋转体……）换成 `union(enum)`，方法用
  `switch (self) { inline else => |c| c.subs(t) }` 分派；递归的成员（求交曲线里有曲面）用指针。

### 3.3 内存

- 几何对象自己持有切片（节点、控制点），`deinit(gpa)` / `clone(gpa)` 显式；**求值不分配**：基函数算在栈上的定长数组里
  （`max_degree = 31`，超过报 `error.TooLargeDegree`；truck 是 32 个以内栈上、以上堆上，CAD 里次数超过 9 的几乎没有）。
- 求值类函数（`subs`、`der`、搜参数）不返回错误；会失败的构造和修改返回 Zig 错误（truck 的 `try_xxx` / `xxx` 两套只留一套：调用方 `catch unreachable` 就是 panic 版）。

### 3.4 拓扑：句柄池代替引用计数

truck 的拓扑是 `Arc<Mutex<几何>>`（点、边、面共享几何，按指针当身份，引用计数回收）。换成：

- `topo.Store(P, C, S)`：点、边、面各一个 `core.mem.Pool`（代数句柄，过期句柄查不到）。点存坐标，边存两端点的句柄和曲线，面存边界环、曲面和朝向。
  几何类型是参数（测试用 `void`，同 truck 的 `()`；建模用 `Vec3d` / `geom.Curve` / `geom.Surface`）。
- **有向边**是值：`Edge = struct { id: EdgeId, reversed: bool }`（truck 的 `Edge` 克隆后共享同一个 Arc，`inverse()` 只翻朝向，语义一样）。
  环是有向边的列表，壳是有向面的列表，实体是壳的列表；这三个是普通的值（带列表），不进池。
- 回收：一次建模（特征树重建一遍）用一个 Store；布尔这类操作的中间产物留在里面，结束时 `retain(根)` 标记从结果可达的、删掉其余的
  （代替引用计数，也是特征树重建的自然边界）。
- 并发：网格化只读 Store，可以多线程；修改只在一个线程上（truck 的 Mutex 不需要）。

### 3.5 比 truck 做好的地方（移植时顺手改）

- `KnotVec.floor` 线性倒查、`multiplicity` 每次扫全表：改成二分查找、按区间算。
- 布尔、倒圆角记**来源**（结果的每个面来自哪个输入面、是否被切分），给特征树的持久命名用（vcad 的做法，M3 做命名本身）。
- truck 的 proptest 随机测试改成固定种子的伪随机循环（可复现，次数和 truck 默认一样多）。
- 序列化走 `core.data` 的 jsonc（truck 是 serde JSON），格式跟特征树文档一致。

## 4. 顺序和验收

| 步 | 内容 | 验收 |
|---|---|---|
| a | base、节点向量、B 样条曲线曲面、NURBS、解析几何、搜参数和细分 | geometry 的 nurbs / specifieds 测试和文档示例 |
| b | 装饰器（变换、旋转体、拉伸体、参数曲线、求交曲线、同伦）、`Curve` / `Surface` 联合 | geometry 余下的测试 |
| c | 拓扑 Store、环、壳的条件、实体、压缩 | topology 的测试 |
| d | 建模 builder、基本体 | modeling 的测试（立方体、圆柱、扫掠体的面数、封闭性、体积） |
| e | 约束 Delaunay（spade）、曲面网格化、法线、输出 `core.math` 的三角网格 | meshalgo 的测试；IDE 里看网格化的立方体 / 圆柱 / 环面 |
| f | 布尔、倒圆角、修复 | shapeops 的测试；布尔和倒圆角的回归模型 |
| g | STEP 读写（ruststep 用到的部分） | 读 truck 自带的 STEP 样例、写出再读回 |

进度记在这里（每步完成时写数字：测试数、耗时）。

- **a、b 完成**（2026-12-05）：`src/physics/cad/geom` 13 个文件约 6100 行、57 个测试全过。base（容差、导数数组和有理化、复合导数、
  牛顿法、确定性哈希、选主元消元）、knot、bspline_curve、bspline_surface、nurbs、specified（直线、圆、平面、球、环面）、
  processor（变换 + 朝向、截取）、swept（旋转体、拉伸体、同伦面）、surface_curve（参数曲线、两曲面交线）、
  algo（搜参数、细分、曲线在曲面上）、geometry（建模用的 `Curve` / `Surface` 联合）。
  没移植的（用到时再做）：抛物线 / 双曲线（STEP）、偏移曲线曲面、倒圆角的滚球面 / 边混合面（做 f 步时一起）。
  顺手修的上游问题：`sectional_curve` 的 v 坐标、`boundary` 多反向一次、旋转体细分的半径量纲、
  反向曲线的奇数阶导数符号、大于 180° 的圆弧转 NURBS 权重变负。
- **c、d 完成**（2026-12-05）：`src/physics/cad/topo`（store、wire、shell）和 `src/physics/cad/model`（sweep、builder、primitive）。
  拓扑：句柄池（`core.TaggedPool`，为此给 core 加了句柄和值类型无关的池）、有向边 / 面是值、面的边界视图不分配、
  壳的四种条件 / 边界 / 连通分量 / 奇异点、切面粘面、实体检查、按根回收。建模：线段 / 圆弧（过三点、给切向）/ 贝塞尔、
  同伦面、贴平面、变换拷贝、tsweep / rsweep（部分和整圈）/ cone、矩形 / 圆 / 长方体，另加了圆柱 / 球 / 环体。
  测试：拓扑 14 个、建模 14 个（立方体、环面、弯管、圆锥、部分环体的朝向和边界绕向、几何一致性）。
  顺手加固：牛顿法发散到非有限值时报不收敛（不再把 NaN 传给节点查找）。
- **e 完成**（2026-12-05，IDE 里看网格留到 M0 的渲染服务）：`src/physics/cad/mesh`。约束 Delaunay 自己写（没用 spade：逐点插入 +
  Lawson 翻边，约束边按 Anglada 重新三角化两侧，谓词先误差界过滤、不确定时 f128 重算）；网格化按 truck 的 triangulation：
  边的折线按边缓存（相邻面共用、端点取拓扑点的坐标，焊接后封闭），边界投到参数域（周期取最近、过极点补点、一条 / 两条跨接缝的开曲线
  沿参数域的边补成环、全是洞时加参数域边框），参数域按弦高采样，三角形按重心是否在边界里过滤，绕向对齐曲面法向、反向面翻转。
  输出每面的位置 / 法线 / uv、合成 `core.math.TriMesh`（tag = 面序号）、`weld`。测试：立方体体积 1、圆柱 / 球 / 环体焊接后
  每条边恰好两个反向三角形、体积误差 < 2%（弦高 0.005～0.01，一共 0.36 秒）。
- **f 的布尔完成**（2026-12-05）：`src/physics/cad/ops/boolean.zig`（交 / 并 / 差），另加 `geom/polyline.zig`（折线曲线，交线的引导曲线）、
  `mesh/analyze.zig`（两网格干涉线的扫描修剪、线段串折线、射线带符号穿越数、封闭网格体积）。和 truck 的不同：只维护一份环
  （折线在按边的缓存里、切边时一起切）、碰过的面一律按环重建、接缝边两处都换、参数域环按周期接续；
  修了 truck 的问题：换点 / 切边只作用于一边的壳，而交线边两边共用，结果拓扑不封闭（改成两个壳一起改）。
  测试：错开的两个立方体交 / 并 / 差（面数 6 / 12 / 9、拓扑封闭、体积误差 < 1e-6）、立方体打通圆孔（体积误差 < 1%）。
  用在 IDE 里后发现并修掉的（2026-12-05）：
  - 自适应细分遇到求值失败（NaN）时一直对半分到深度上限（2^100 次，实际就是死循环）、曲面细分每轮加倍：改成 NaN 也停、曲面细分每方向最多 4096 个分点；
  - 交线每次求值都从曲面的 51×51 预搜索起步（慢，在曲面片的接缝附近还不收敛）：交线带一张「点 → 两个曲面的 uv」初值表（按点查，
    切开、反向不受影响），法平面的法向归一化，双投影失败时退回求交线上离引导点最近的点。一次减圆柱 1300 → 64 ms、网格化 420 → 22 ms（调试构建）；
  - 交线端点换成投到边上的顶点后折线两头可能往回折：去掉往回折的点；引导曲线不再拟合成二次 B 样条（拟合把小折弯放大成弯，
    边的折线点来回跳、边界约束加不上、网格不封闭）；网格化时边的折线去掉贴在一起的点（否则 T 形接缝）。
  - 回归测试：毫米尺度的底板打 r=5 / r=12 的孔（交线在圆柱接缝上相接）、mech 的示例文档整个建出来，拓扑和网格封闭、体积对。
  - **共面**（M7 做机甲时碰到，2026-12-05）：贴面的凸台 / 贴板、齐平的凹槽会让网格干涉得到退化的交线（DivisionFailed）。
    现在按面网格找共面的平面面对，一个整个落在另一个里面时把它的环压印进去、重合区按朝向定去留；贴着已有边界的干涉线不当交线；
    射线取样点改在面内。部分重叠（边界互相穿过，2026-12-05 补）：在穿过点把两边的边切开（共用一个点）、对方边界落在自己里面的段
    当交线加进环，重合区的环（环左侧一点在对方里）按同样的规则定去留；测试：顶面伸出去的块、错开的等高方块（并 / 差 / 交）、
    贴在侧面伸出边外的板（反向），体积精确、实体合法。还不支持：边界共线贴合（报 CoplanarOverlap）、曲面相切。
    同时修的：交线端点投到边曲线上正好落在顶点（按网格折线的参数没认成端点）时按端点处理，原来按参数切边失败（ProjectionFailed，「铁砧」的盾板）。
  - 已知问题：容差是绝对的 1e-6，整体只有零点几的小模型（把上面的底板缩小 100 倍）布尔后两个面会引用
    几何重合但不同的边、网格不封闭。机械文档用毫米，先不处理；做修复（M6）时按模型尺寸定容差。
- **f 的倒圆角完成**（2026-12-05）：`geom/fillet_surface.zig`（滚球的接触圆、接触线和相邻边的交点、近似倒圆角面：截面是有理三次贝塞尔，
  两条边界是参数域的 B 样条 × 相邻面的曲面、精确落在相邻面上，带解析导数）、`ops/fillet.zig`（truck 的 simple_fillet + fillet_with_side：
  裁两个面、加倒圆角面和两头的截面线、改两头的侧面，截面线换成侧面和倒圆角面的交线）；`Curve` 加 `pcurve`（曲面上的参数曲线）、
  `Surface` 加 `fillet`、`algo` 加两曲线求交。滚球面当曲面求值要的高阶导数（truck 的 rbf_surface/algo.rs 大半）近似面用不到，没有移植；
  半径是常数。和 truck 不同：环在面的朝向里改完再按面的朝向存回去（truck 分正反两套下标，反向侧面插入位置差一位）。
  测试：两垂直平面之间的近似面是圆柱（半径误差 < 2e-4、法向 G1）、长方体倒一条棱体积相对差 6e-5、同一顶面两条棱先后倒、L 形内角（凹棱）、
  打孔后四条竖棱都倒。只支持两头各是三个面交于一点的棱；两个倒圆角在角上相遇（要角上的过渡面）、整圈的圆边（多条边一起倒）还不行。
  机械文档的体加 `fillets`（按点选最近的棱、半径，在减去之后做），「铁砧」的躯干竖棱和脚倒了圆角。
  倒角（`chamferEdge`，和倒圆角共用找边 / 裁面 / 改侧面 / 拼实体）：只做两个平面之间的直棱，接触线是棱在各自平面里往里平移的直线、
  倒角面是平面、截面线是直线（都精确）；测试：体积和 d²/2·L 差 1e-9、连续倒、倒角后再倒圆角。机械文档的体加 `chamfers`。
  倒圆角先查接触线碰不碰面上别的边（碰上时倒圆角的边界和那条边贴在一起、网格有缝：「铁砧」躯干 r = 80 的接触线压在背板的边上），碰上就报错。
- **g 的 STEP 读写完成**（2026-12-05）：`src/physics/cad/step/`（自己写的，没有移植 ruststep：只要 Part 21 的语法和用到的几十个实体，
  ruststep 按整个 schema 生成代码，太重）。
  - `part21.zig`：分词和解析（简单 / 复合实例、各种参数、注释、`\X2\` 字符串）；
  - `write.zig`：AP214 结构，MANIFOLD_SOLID_BREP / ADVANCED_FACE；直线、B 样条、NURBS、平面、旋转面照实写，交线 / 参数曲线 / 折线
    按弦长参数最小二乘拟合成三次 B 样条（交线的引导折线顶点做采样点），倒圆角面自适应网格插值成 B 样条曲面（误差 1e-3 mm）；
  - `read.zig`：认识常见的曲线曲面（含 CIRCLE、圆柱 / 圆锥 / 球 / 环面、旋转面、拉伸面）和拓扑，单位换算；边按端点重新造或切出来，
    平面、母线按面边界定大小（这边的参数范围是 [0, 1]），面朝向按法向比；只有顶点环的整球换成这边的球。
    碰轴的旋转面（液压缸筒的端面）导出再读回时修过三处：边界采样要含每条边的终点（不然采不到极点、母线不到轴）、
    母线的余量不越过轴（圆锥不越过锥顶）、直线的起点在轴上时母线的半平面取直线上离轴远的点。
  - 验证：OpenCascade 读我们写的文件，倒圆角块 / 球 / 环体的体积和解析值差 1e-6 以内、BRep 合法，五个示例全部合法；
    读 OpenCascade 写的文件（`docs/examples/step/occ_parts.step`），四个实体的体积和 OpenCascade 算的差 2e-3 以内；
    五个示例写出再读回，体积差 1% 以内。读入的边不一定严格在面上，网格化用 `.robust`（`solidVolumeWith`）。
  - 还没做：ELLIPSE、TRIMMED_CURVE、OFFSET_SURFACE 等；装配结构（NEXT_ASSEMBLY_USAGE_OCCURRENCE 的放置）读写；机械文档引用 STEP 文件当体。
- **f 的修复完成**（2026-12-05）：`ops/heal.zig`，STEP 读入后自动做。`splitClosedEdges` 把首尾同点的边（整圆）从中间切开
  （truck 的 split_closed_edges）；`splitClosedFaces` 给周期曲面上两个环各绕一整圈、没有接缝的面（圆柱带）补接缝：
  按参数域里的绕圈数判断，在一个环的顶点处取周期参数、另一个环上找同一参数的点切开，接缝是曲面上的参数直线
  （truck 只做了圆柱、在压缩形式上改下标；这里任何周期曲面都行）。顺手修：`topo.shell.cutEdge` 原来每个环只换第一次出现的边，
  接缝边（同一个环里正反出现两次）切开后另一处还是旧边、壳不再封闭（读 OpenCascade 的环面时碰到）。
  测试：两条整圆边围的圆柱带修复后封闭、体积对。还没做：按模型尺寸定容差、合并几何重合的点和边。
