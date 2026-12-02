# 界面内核和组件的写法（Zig 0.17.1）

结合 vue-tsx-pro 的组件模型（配方、档位、组合档位、默认值层、上下文、部件属性）和 Zig 的特性（参数结构体、编译期反射、`@Struct` 造类型、`defer`、可空捕获、`@Vector`），做成即时模式的界面库。
标 **已验证** 的编译、运行、测过；标 **设计** 的还没写代码。最开始在 `prototypes/ui-sketch` 里验证，2026-11-30 搬进正式模块后原型删了。

```
src/ui/style/  属性模型：tokens.zig（取值）props.zig（Div 和分组、合并、类型运算）recipe.zig（配方）meta.zig（组件参数、主题类型、文档）
src/ui/core.zig  内核 Core：节点树、合并的各层、provider、配方缓存、状态（不知道有哪些组件）
src/ui/layout/   排版（弹性盒和网格，移植自 Taffy）
src/kit/theme_file.zig  主题文件（jsonc）：token 覆盖（src/ui/style/overrides.zig）+ 组件定制；Schema 在 docs/theme.schema.json
src/ui/headless.zig  无头测试：`ui.Harness` 按帧跑交互 → 构建 → 排版，模拟点击 / 打字 / 按键，按组件 / 部件 / 文字 / 角色查节点；文字用定宽的 `FixedText` 量
src/kit/       组件：一个组件一个文件；root.zig 是登记表、主题类型和带组件方法的 Gui；tests.zig 是合并规则的测试
tools/bench/ui_build.zig  构建阶段基准
```

在仓库根目录：`zig build test-ui test-kit`、`zig build bench-ui -Doptimize=ReleaseFast`。

## 1. 属性模型：所有组件都从 Div 搭起来（已验证）

用户 2026-11-30 定：所有组件基于 Div 构建，属性透传给使用方覆盖行为和样式；属性按下面的方案分组。

| 组 | 改了要做什么 | 内容 |
|---|---|---|
| `layout` | 重新排版 | 宽高、最小最大、宽高比、`padding` / `margin` / `inset`（四边组合值）、`gap`、方向、对齐、换行、自身对齐、伸缩、定位、溢出和滚动、层 |
| `look` | 只重画 | 背景、前景色、边框（宽度和颜色）、圆角（四角组合值）、阴影、焦点环、透明度、装饰线 |
| `text` | 重新排文字 | 字号、字重、字体、行高、对齐、换行、截断、等宽数字、可选中（文字颜色在 look） |
| `input` | 改输入路由 | 可聚焦（禁用时、按下时、自动）、Tab 档位、方向键导航、光标、穿透、禁用、模态 / 选择范围、窗口命中区 |
| `a11y` | 改读屏树 | 角色、名称、描述、实时区域、隐藏、必填、无效、忙碌、展开 / 选中 / 勾选、值文字 |
| `motion` | 改动画 | 过渡、时长档位、缓动、进入和退出效果 |
| `states` | 只重画 | hover / pressed / focus / selected / disabled / open，每种是 `look` 的子集（**没有边框宽度这类影响排版的字段**） |
| `raw` | 逃生舱 | 像素、字号的倍数（`font_scale`、`min_width_em`）和 RGBA；组件库的配方也能用（用户 2026-12-01 定：对面写死的值照写），先用档位 |

- **每个属性都能表示"没写"**：档位枚举的 0 号成员 `unset`、可空、或者是分组 / 组合值。所以合并只有一个函数 `ui.apply(&目标, 覆盖)`，按字段名递归，两边类型可以不同（只处理同名字段）。
- **组合值**：`.padding = .{ .x = .lg }`、`.radius = .{ .top = .md }`；合并按 CSS 简写的规则（后写的 `all` 盖掉之前的 `x`）。
- **组件自己的参数平铺在顶层**（用户 2026-11-30 定，同 vue-tsx-pro）：`.variant`、`.tone`、`.size`、`.loading`、`.icon` 这类不分组，分组只用于透传给盒子的 Div 属性。
  和 Div 重复的（按钮的 `size` / `radius` / `disabled` 对 `text.size` / `look.radius` / `input.disabled`）保留，组件参数优先。
- **组件参数由类型运算拼出来**：`PropsOf(组件)` = 组件自己的字段（`Own`）+ 去掉受管属性的 Div 分组（`Omit(Div, managed.root)`）+ `parts`。写了受管属性（如按钮的 `a11y.role`）是编译错误。

```zig
_ = u.button("删除", .{
    .tone = .danger,                                    // 按钮自己的
    .layout = .{ .padding = .{ .x = .xl } },            // 透传：排版
    .a11y = .{ .label = "删除材质" },                   // 透传：读屏
    .states = .{ .hover = .{ .background = .danger_hover } },
    .parts = &.{ .icon = .{ .look = .{ .foreground = .danger_text } } },   // 改部件
});
```

## 2. 属性的层层合并（已验证，`src/kit/tests.zig`）

一个组件的参数从下到上叠，每层都是**同一种类型**（组件参数 `C.Props`）：

1. **主题**里这个组件的定制：`theme.button`（真实实现从 `theme.jsonc` 按 `ui.Theme` 的结构严格解析，类型由组件登记表生成，JSON Schema 也从它生成）
2. **provider** 补丁，从外到内：`const p = u.provider(.{ .button = .{ .variant = .ghost }, .text = .{ .tone = .muted } }); defer p.end();`
3. **调用方**写的

合并后：外观档位（variant、tone……）选出**配方**（按选择缓存），配方给每个部件一份 Div；参数里的分组盖在根上，`parts` 盖在各部件上。

- **ButtonGroup 就是 provider**：把自己的外观作为 `button.Props` 补丁提供给子树，元素关闭时撤掉。上下文和 provider 是同一个机制（`u.provide(T, 值)` / `u.inject(T)`）。
- **部件本身是另一个组件时一路透传**：组件声明 `pub const sub = .{ .clear = button }`，`.parts.clear` 的类型就是 `button.Props`。组件内部用 `el.sub(.clear, 组件给的默认)` 得到"组件默认 ← 配方里这个部件的 Div ← 调用方（含主题、provider）对它的覆盖"，交给按钮；按钮再叠它自己的主题、provider、配方。测试里调用方改到了"输入框 → 清除按钮 → 图标"两层深。
- 嵌套 provider 内层盖外层，作用域结束后恢复；显式写的 `.padding = .{ .all = .none }` 盖掉 provider 的 `x`（都有测试）。

## 3. 写组件

```zig
pub const Part = enum { root, icon, label, icon_end, spinner, pub const component = "button"; };
pub const Look = struct { variant: Variant = .solid, tone: Tone = .accent, size: Size = .inherit, radius: ui.Radius = .md };
pub const Own = struct { variant: ?Variant = null, tone: ?Tone = null, ..., loading: ?bool = null };
pub const docs = .{ .variant = "样式……", ... };                       // 漏写编译不过
pub const managed = .{ .root = .{ .a11y = .{ .role, .busy }, .input = .{.disabled} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .layout = .{ .direction = .row, .gap = .sm }, .a11y = .{ .role = .button }, ... } },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size), ... },
    .compound = &tone_compounds,   // 样式 × 色调 36 条按 token 命名规律编译期生成，少一个 token 编译不过
};

pub fn button(g: *kit.Gui, label: []const u8, o: Props) ui.Response {
    const m = u.resolve(@This(), o);                       // 主题 → provider → 调用方
    const el = u.open(@This(), label, &m, u.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    ...
}
```

**组件状态的生命周期**（自己定的，2026-12-01 系统检查时改）：`g.state(T, id, 初值)` 每份单独从 gpa 分配；这一帧没被取的在 `endFrame` 释放
（有 `deinit` 的先调它），同 Vue / React 卸载组件时丢状态——换页、关面板、收起的内容、滚出可见范围的行。之前放在 retained arena 里只增不减。
要跨过不显示的帧留住的数据放在应用自己的状态里（如 `TreeState`、文档站的 `App`）。热重载换库时状态都留着（按类型名和布局对上），
只清掉指向旧插件的 deinit，下一帧取到时换成新的；配方缓存和它的 arena 整块释放。

其余写法：子元素用 `defer x.end()` 的作用域；可空作用域 `if (u.collapsible(..)) |s|` 收起时整段不执行；虚拟列表 `while (list.next()) |row|`；数据表的列按行类型字段编译期生成；属性表 `ui.propsDoc(组件)` 编译期生成。

变高或变宽的列表用 `measuredVirtualList`。自己定的：调用方在键顺序变化时用 `MeasuredState.replace` 提交一次，保留各键已测得的尺寸；每帧只读取上一帧实际建过的项。树状数组按 O(log n) 更新某项尺寸、按偏移找首项，定长模式仍按公式定位。估计尺寸和滚动 API 均用逻辑像素；同一视口对应一份状态，保留它可以在重进页面时恢复阅读位置。

DataTable 的只读和编辑入口都借用行切片。编辑入口的第二个编译期参数是唯一行键的字段名，例如 `.id`。提交的 `change.row_key` 保留键类型；`change.value` 是按字段名标记的联合，`change.column()` 取字段枚举。组件在本帧内拥有事件中的文字，应用若要延迟保存应当复制文字。组件只解析字段类型，业务校验和写回由调用方完成。

列的 `filter` 取 `.values` 自动收集非空值，`.options` 提供值与显示名，`.text` 输入关键字。`FilterState(Row).set` 复制传入的条件，调用方可保存、恢复和清除各列的值。关键字匹配使用 Windows 的语言比较，忽略大小写与重音。`filter_match` 返回 `null` 时采用该列默认规则。查询先筛选原始行号，再稳定排序并取可见区。调用方传 `data_version` 时，应在数据或自定义匹配所依赖的状态变化时递增。

`resizable` 可对整表或单列开启。`column_widths` 借用按字段命名的可空宽度，单位是逻辑像素；写 `null` 可恢复列定义。列宽放不下时，表头和表体跟随同一个横向滚动区，表体单独纵向滚动。

静态 `columnTable` 共用列定义和显示格式。`merge_repeated` 从左到右建立分组边界，`cell_span` 可覆盖单格跨度，`render_cell` 可在格中放入现有组件。整数列合计按加宽整数运算，价格示例从输入到合计都用整数分，最后才按货币格式显示。斑马纹在表格子节点建完后按实际位置着色，经过记忆化复用的格子也计入行号。

数值控件把 RangeValue 按节点标识存入已有的类型化状态，读屏快照持有自己的副本。数值设值在提供者与控件两端均检查边界，Slider 和 NumberField 经正常吸附与提交路径写回。NumberField 的数值采用绑定单位，文字采用显示单位；可空数字没有值时返回 NaN。进度只读，无确定值时省略数值模式。控件仍可用独立的文字播报单位或二维色板的明度。

实际有滚动范围的容器提供 Windows Scroll，后代提供 ScrollItem。两轴独立查询偏移百分比、可见比例与可滚动性；不可滚的轴返回 -1 和 100%。客户端可按百分比、逻辑 40 像素或视口的 90% 请求移动。界面线程逐条按最新偏移执行，保留未指定的轴；百分比或方向无效时整次请求失败。快照只为实际可滚动的容器保存这些数据。调用 `ScrollIntoView` 则从内向外显示目标，浮层有独立的滚动边界。UIA 客户端关闭自动聚焦后，连续操作其他容器仍保留原焦点。[Windows Scroll 模式](https://learn.microsoft.com/en-us/windows/win32/winauto/uiauto-implementingscroll) · [客户端 AutoSetFocus](https://learn.microsoft.com/en-us/windows/win32/api/uiautomationclient/nf-uiautomationclient-iuiautomation2-get_autosetfocus)

普通 `scrollArea` 随视口回收内核的偏移。需跨挂载记住位置时用 `g.rememberedScrollArea(&position, options)`；`kit.scroll_area.Position` 由面板持有，以逻辑像素记录两个方向。程序可写入其中一轴定位。窗口 DPI 变化、内容缩短和面板重新打开都有无头回归；真窗口日志在 UIA 设为 65% 后收起再展开，读回 65.000001%。

Windows UI Automation 的表格坐标从零起，表头占第零行，与网页 `aria-rowcount` 计入表头的约定对应。Grid / GridItem 提供行列数、格位、跨度和所属表。Table / TableItem 关联同一表内覆盖该格的行、列标题。静态合并格在快照中只占一项。

定高虚拟表按筛选、排序后的绝对行号发布已实例化的格子。客户端读取远处的坐标时，窗口将滚动请求交给引擎线程，等新快照包含目标格后返回它的真实提供者。多个请求依次处理。表消失、筛选后坐标越界、窗口关闭或两秒内未得到所需快照时，调用会带相应错误返回。这个取格行为参考了 [WPF DataGridAutomationPeer](https://github.com/dotnet/wpf/blob/main/src/Microsoft.DotNet.Wpf/src/PresentationFramework/System/Windows/Automation/Peers/DataGridAutomationPeer.cs)，Zig 组件仍使用原有的只读行与类型化编辑事件。

## 4. 性能（已验证）

`zig build bench-ui -Doptimize=ReleaseFast`，本机，200 帧中位数，只量构建阶段（排版另见 `zig build bench-layout`，plan.md Z6）。
原型里量的和搬进正式模块后（2026-11-30，kit.Gui 多一层转发）的：

| 场景 | 节点 | 构建 ms（原型） | 构建 ms（正式） | 每帧分配 |
|---|---|---|---|---|
| 1000 个按钮 | 2001 | 0.159 | 0.190 | 0 |
| 1000 个按钮，36 种外观混排 | 2335 | 0.168 | 0.199 | 0 |
| 1 万行文字（不虚拟化） | 10001 | 1.352 | 1.569 | 0 |
| 1 万行文字（虚拟列表） | 100 | 0.008 | 0.010 | 0 |
| 1 万行数据表（排序 + 虚拟滚动） | 110 | 0.004 | 0.006 | 0 |
| 100 行表单 | 177 | 0.015 | 0.020 | 0 |

**组件库做起来以后变慢了**（2026-12-01 系统检查时量，同一台机器、同一个基准，沿历史抽 7 个提交）：1000 个按钮的构建 + 排版
0.45 ms（Z6）→ 0.58（NavList）→ 0.85（Field）→ 1.04（Skeleton）→ 1.17 ms（现在），只看构建 0.18 → 0.35 ms。节点数没变，
是每个节点变贵：构建 90 → 176 ns，排版约 135 → 410 ns。用户 2026-12-01 定：压回去。
VTune（`zig build bench-ui -Doptimize=ReleaseFast -- --profile buttons-1000` 下采样）看到一半时间在排版的子树散列：
raw 的四十几个字段逐个 `Wyhash.update`（做组件库时 raw 一直在加字段）。改成：raw 编码进栈上的缓冲区一次散列；属性的散列每帧按指针
记住（多数节点共用配方缓存里的同一份）；节点自己的取值装进一个小数组一次散列，子节点用 mum 混合折进来。结果：1000 个按钮
1.17 → 0.505 ms（每千节点 0.253 ms，回到 plan.md §2 的 0.3 ms 指标内），一万行文字 6.4 → 3.5 ms；每帧仍是零分配。
2026-12-02 用 VTune 对 1000 个混合样式按钮采样，找到 `Gui.resolve` 返回整份属性和追加节点的拷贝。按钮在没有匹配覆盖时直接借用实参，有覆盖时按外到内合并，超过 16 层的 provider 也全部生效。根和部件节点直接写入数组的最终位置。
同机交替运行改动前后的 ReleaseFast 可执行文件，每轮取 200 帧中位数。混合样式按钮（2335 个节点）的构建加排版由 0.632 / 0.723 ms 降至 0.542 / 0.551 ms；普通按钮（2001 个节点）由 0.565 / 0.574 ms 降至 0.453 / 0.399 ms。新版两轮通过原门槛，稳定帧均为零分配。
每个阶段提交前跑 `zig build bench-ui -Doptimize=ReleaseFast -- --check`，超指标退出码为 1。

让它快的做法：
1. **节点只存属性指针**：没有覆盖的部件直接指向配方缓存里的 Div；有覆盖才在帧 arena 里合成。
2. **分组按字节向量合并**：除 a11y 的字符串和 raw 外，各分组的字段都是 1 字节的档位、0 = 没写，所以整组当字节数组用 `@Vector` + `@select` 一次合并、`@reduce` 一次判空（`props.zig` 的 `apply` / `isEmpty`）。
3. **部件覆盖放在指针后面**（`.parts = &.{ ... }`）：多数调用不写，判空只看一个指针；按钮参数从 1128 字节降到约 232 字节。改之前同样的 1000 个按钮要 0.96 ms，剖析显示每次判空部件和主题各约 430 ns。
4. **主题各组件是否为空**在换主题时算一次；没有主题定制和 provider 时，调用方写的参数直接就是结果。
5. 每帧零分配、迭代器虚拟化、排序结果跨帧缓存（同前）。

一个 Div 224 字节；`apply` 一个 Div 约 2 ns。

`zig build bench-ui -- --memory` 单独核对界面堆内存。六帧交替改变视口宽度以触发重排，扣除调用方已有的数据，按成功申请、改长和释放的字节记账。每个场景销毁后都检查余额回到起点。排版先将命中项读入工作区，计算完再重填原缓存表，省去了第二张长期持有的散列表。1000 个按钮从 11118.7 降至 8842.7 KiB，未虚拟化的一万行文字从 49644.8 降至 40540.8 KiB，一万行虚拟数据表从 636.1 降至 493.8 KiB。

### 桌面文档站的运行资源

**当前发布版与 `582fa47` 的对照。** Windows 11、RX 9070 GRE、200% 缩放，默认客户区 1800×1440。每个页面单独启动 ReleaseFast 可执行文件，关闭热重载与验证层，等待 5 秒。RAM 取接下来 12 个半秒样本的中位数，CPU 按该进程在整个采样窗口消耗的单核时间计算。显存按 PID 向主显示适配器查询。单位为 MiB，箭头左侧是改动前。

| 场景 | 独占驻留 RAM | 总工作集 | 私有提交 | 本地显存 | 非本地显存 |
|---|---:|---:|---:|---:|---:|
| 首页，加载指示可见 | 118.90 → 118.52 | 182.41 | 251.17 → 249.25 | 142.66 → 140.66 | 34.25 |
| Table 报价表 | 121.02 → 120.77 | 185.38 | 257.55 → 255.00 | 144.66 → 142.66 | 34.25 |
| DataTable 万行订单 | 121.62 → 121.37 | 185.74 | 257.64 → 255.75 | 144.66 → 142.66 | 34.25 |
| 首页最小化，设备已释放 | 32.69 → 32.67 | 85.37 | 79.91 → 80.18 | 0 → 0 | 0 |

同一轮的 CPU 读数依次是 7.65%、5.36%、9.67%、0.00% 单核。同尺寸、同后端、只画一个带贴图三角形的发布版对照程序，两次独占驻留分别为 116.71 和 116.47 MiB，本地显存均为 141.16 MiB，非本地均为 34.25 MiB。这个对照包含窗口、呈现、驱动及程序本身的资源。复测单个进程可用 `zw gpu usage <PID> --sample-ms 3000`。

#### 早期分配与呈现优化

2026-12-02 在本机 Windows 11、RX 9070 GRE、200% 缩放下对照 `9d910c6` 和优化后的发布版。两边均用 `zig build run-ui-demo -Doptimize=ReleaseFast` 构建，再单独启动可执行文件。热重载与验证层关闭，默认客户区为 1800×1440 物理像素。每页独立启动，初始化后等 5 秒，驻留量与提交量取 9 个样本的中位数。表内单位为 MiB，箭头左侧为改动前。

| 页面 | 独占驻留 RAM | 私有提交量 | 专用显存 |
|---|---:|---:|---:|
| 默认首页（可见加载动画） | 121.4 → 118.7 | 505.7 → 278.9 | 456.7 → 232.2 |
| Table 报价与比价 | 124.1 → 121.7 | 510.4 → 285.4 | 456.7 → 234.2 |
| DataTable（一万行订单） | 121.8 → 120.3 | 507.5 → 283.4 | 456.7 → 234.2 |

表中这一轮将首页的 18 MiB 初始缓冲放入一块 32 MiB 显存；当前版本的轻载预留和扩容见下文。40 万个三角形、每帧上传 12500 KiB 的发布版实测中，两份上传环都扩到了 16 MiB；2560×1440 下稳定约 120 fps，帧间隔中位数 8.291 ms、GPU 平均 0.184 ms。切页时不再等待 600 次绘制才释放图片，当前画布使用的贴图保留，过期贴图按 GPU 时间线回收。

发布版把组件构建、画布更新和呈现分开。输入、定时任务和窗口变化触发构建；纯绘制动画复用排版；静止页复用画布。Windows 无障碍客户端继续读取最近一次构建的快照。对 RX 9070 GRE 的 26.11.2 (LLPC) 驱动，完全停止呈现会使 `amdvlk64.dll` 的线程占满约一个逻辑核。等设备空闲、改用 FIFO 和销毁交换链均未消除忙等。自己定的处理只对实测的设备和驱动组合启用，按垂直同步呈现已有像素，并每 125 ms 将保留的画布重新画入各张交换链图像，以限制驱动的额外内存。其他设备和驱动组合使用事件与组件定时器唤醒。对交换链遮挡区域保留完整像素，最小化时检查 Vulkan 表面的实际尺寸，恢复后再重建。[Vulkan 呈现图像内容规则](https://docs.vulkan.org/spec/latest/chapters/VK_KHR_surface/wsi.html) · [同系列驱动上的独立复现](https://github.com/GPUOpen-Drivers/AMD-Gfx-Drivers/issues/106)

窗口静止后另取 5 秒，用进程 CPU 时间与 Windows GPU 引擎运行时间对照。Table 的 CPU 从 26.79% 单核降至 10.28%，3D 引擎从 2.261% 降至 0.670%；DataTable 分别从 14.05% 降至 5.61%、从 2.544% 降至 0.745%。复制引擎仍参与呈现，Table 这轮为 2.077% → 2.264%。100% 单核表示占用一个逻辑处理器。首页有持续可见的加载动画，同法测得 CPU 为 15.58% → 14.95%，3D 引擎为 3.412% → 3.443%。

另将默认尺寸的 Table 页静置 90 秒。第 20 至第 90 秒独占驻留 RAM 为 122.1～122.2 MiB，专用显存为 236.15 MiB；旧版在第 90 秒分别为 123.8、456.66 MiB。

最大化后经 Windows UI Automation 连续切页 90 次，进程独占驻留 RAM 从 122.57 增至 131.09 MiB，增长来源尚未完全归因。中途最小化采样为 0.00% 单核。恢复后的报价表、加载动画、定时通知及遮挡恢复均经真窗口验证；两张表页的 1800×1440 截图逐像素对照，每页 2592000 个像素全部一致。

#### 轻载显存与文字绘制

自己定的分配策略是按内存类型分池，缓冲池首块 2 MiB，图像池首块 256 KiB。画布的曲线缓冲从 1 MiB 起步，打包后的条带索引缓冲从 256 KiB 起步。容量不足时按同池最大块翻倍，大请求直接跨档，单块最多 256 MiB。下表记录两种池首块均为 4 MiB 时的实测。两份帧上传区各从 256 KiB 起步，首次溢出临时分配，下一轮按实际峰值增长。截图保存 BMP 时顺序写 54 字节文件头和已有的 BGRA 像素。一个 1800×1440 窗口因此少申请并复制 9.89 MiB 临时内存。[Vulkan Memory Allocator 的分池和自动扩容](https://gpuopen-librariesandsdks.github.io/VulkanMemoryAllocator/html/custom_memory_pools.html)

同一工作区新旧 ReleaseFast 单独启动，每页稳定 5 秒后每 0.5 秒读取进程内存，共 12 个样本取中位数；专用与共享显存取该 PID 的 WDDM 计数。窗口为 1800×1440，单位均为 MiB。

| 页面 | 独占驻留 RAM | 私有提交量 | 专用显存 |
|---|---:|---:|---:|
| 首页（可见加载动画） | 118.68 → 118.61 | 278.32 → 251.01 | 232.15 → 204.15 |
| Table 报价与比价 | 121.62 → 121.25 | 285.85 → 257.46 | 234.15 → 206.15 |
| DataTable 万行订单 | 122.26 → 121.40 | 286.29 → 257.61 | 234.15 → 206.15 |

三页共享显存均为 34.60 MiB。Table 静置 90 秒时独占驻留 120.9 MiB、专用显存 206.15 MiB。两张表的截图各 259.2 万个像素与改前一致。最大化后经 UIA 切换 90 次页面，独占驻留从 122.36 到 130.64 MiB，期间报价行密度、窗口恢复和可见动画均正常。40 万个三角形实测每帧上传 12500 KiB，两份上传区都扩到 16 MiB；2560×1440 下稳定约 120 fps，帧间隔中位数 8.298 ms、GPU 平均 0.211 ms。

**显存统计口径。** 上表「专用显存」取自 Windows 的 GPU Process Memory 性能计数器。用同一主显示适配器的 `D3DKMTQueryVideoMemoryInfo` 直接按 PID 查询，发布版首页的本地显存是 170.66 → 142.66 MiB，Table 和 DataTable 都是 172.66 → 144.66 MiB；三页的非本地显存均为 34.25 MiB。两种读数都测出可见页节省 28 MiB。反复释放、重建设备时，性能计数器还会逐轮累加，此时用显存管理器的进程查询和整卡读数交叉核对。[Windows 显存查询结构](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/d3dkmthk/ns-d3dkmthk-_d3dkmt_queryvideomemoryinfo) · [微软对 GPU Process Memory 计数器的说明](https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/gpu-process-memory-counters-report-wrong-value)

**最小化。** 旧版在首页加载动画已经呈现后最小化，AMD 驱动线程有时会持续占用一个逻辑核。两份发布构建每份重复两次，初始化后等 0.12 秒或 2 秒再最小化，均在 `amdvlk64.dll` 线程测到约 98%～100% 单核。自己定的处理是最小化一秒后释放该窗口的 Vulkan 设备、交换链和 GPU 缓存，组件、CPU 字形和无障碍快照继续保留。不到一秒的切换复用设备，恢复时重新上传当前页面。首页单独启动后最小化的本轮采样为独占驻留 118.80 → 32.83 MiB、私有提交 278.59 → 80.38 MiB、显存管理器本地 / 非本地 170.66 / 34.25 → 0 / 0 MiB、单核 CPU 99.49% → 0.00%。曾浏览或反复恢复过的进程，其 RAM 与这个冷启动样本不同。

报价表和带贴图的头像页各经过一次短切换、三次完整释放和恢复；每次恢复时都取得与原客户区逐像素相同的截图。三次完整恢复从发出恢复请求到观测到相同画面为 454～483 ms（含 Windows 窗口动画和截屏采样）。在隐藏期间用 Windows UIA 将区间端点写为 90 万元，恢复后仍显示 90。

连续 16 次让设备完全释放再恢复，两个独立进程在第 16 次恢复 1.45 秒后分别有 145.0、181.9 MiB 独占驻留；继续跟踪第一轮，90 秒后为 136.9 MiB。保留设备的旧版同脚本第 16 次为 126.0 MiB。新版每次隐藏的本地和非本地显存均归零。去掉组件、排版和文字，仅反复建立 Vulkan 设备、交换链并呈现，也能复现 RAM 波动；只反复建设备时，20 轮销毁后的独占驻留为 28.3～29.0 MiB。尚未将剩余 RAM 精确分摊到驱动、窗口系统或堆缓存。

可见静止页的 CPU 要分次看。发布版同口径六秒采样中，首页为 11.97% 单核、Table 为 10.93%、DataTable 为 3.54%；改前依次为 11.20%、8.67%、1.53%。单独测 GPU 3D 引擎，首页为 3.428% → 3.416%，Table 为 0.806% → 0.805%。本轮能稳定复现的 CPU 改善在屏外文字绘制、以及命中驱动忙等的最小化窗口。

文字按码点和回退链缓存字形表下标。排版量宽时照常处理所有文字，绘制时用当前字体默认实例的全局字形上下界和画布变换判断一行能否落进裁剪区，完全在外面的行跳过轮廓生成。界面仍为滚动目标、键盘输入和读屏保留排版。[OpenType 字体全局边界](https://learn.microsoft.com/en-us/typography/opentype/spec/head)

`zig build bench-ui -Doptimize=ReleaseFast -- --paint text-10000` 采用真实系统字体、1800×1440 视口和 200% 缩放，预先构建和排版，首帧预热后量 120 帧 CPU 画布录制。同机新、旧、旧、新交替运行，1 万行非虚拟文字的两次中位数为 75.908 / 84.558 → 29.921 / 34.599 ms，四次均输出 2312 个图元。100 项表单为 0.157 / 0.157 → 0.109 / 0.127 ms，缓存的路径数据从 28.3 降到 23.6 KiB；万行虚拟表为 0.083 / 0.084 → 0.073 / 0.085 ms。

#### 排版缓存、字形条带与屏外动画

和 `582fa47` 的 ReleaseFast 对照，排版缓存仍给每个节点保留九个量尺寸槽，用有效条数记录已经填过的前缀。访问顺序与淘汰策略沿用原来的实现。用 `bench-ui --memory` 交替改变视口宽度六次，未虚拟化的一万行文字，界面堆驻留 40540.8 → 34348.7 KiB，峰值 40599.5 → 34407.4 KiB。1000 个按钮的驻留为 8842.7 → 8554.7 KiB，万行虚拟表为 498.2 → 480.2 KiB。各场景销毁后的计数均归零。

字形与矢量图标的每条路径记录自己的起始曲线，条带里存相对下标。自己定的打包规则按一条路径包含的曲线数选 8、16 或 32 位，曲线坐标沿用单精度。实机着色器覆盖 256、257、65536、65537 条曲线四个边界。相同的 2312 个文字图元所用路径数据（CPU 与 GPU 共用格式）从 31.1 降到 24.5 KiB，万行虚拟表的 243 个图元从 22.0 降到 17.1 KiB。[Slug 作者说明的条带数据布局](https://terathon.com/blog/decade-slug.html)

实测把曲线与条带缓冲一起缩到 256 KiB 会在切页时扩容。经 Windows UIA 连续切页 15 次，诊断构建的四个在用缓冲合计 1.75 MiB，先后占到 2 MiB 和 4 MiB 两块。曲线首份改回 1 MiB、条带仍为 256 KiB，同路线只占一块 2 MiB，其中四个缓冲用 1.75 MiB，剩余 256 KiB。

缓冲与图像先按资源的字节数尝试分配，偏移已满足驱动要求就直接使用。只有起点未对齐时才归还试取的段、额外留出前缀。实机测试中，两个按 256 字节对齐的 1 MiB 请求共用一块 2 MiB 显存；13 字节占用后的下一个同类请求从偏移 256 开始。

八位 sRGB 共 256 个通道值，绘制颜色与位图预乘共用编译期解码表。颜色和旋转都已在目标值时直接返回。转圈离开裁剪区后，用控制点到旋转中心的最远距离和描边宽度判断整周是否可见，重新进入视口时按当前时间恢复。自定义图标画到图标框外的部分也参与判断。

真实 Icon 窗口经 Windows UIA 从页首滚到页底的 API 表格，再回到页首。页底静置时画面稳定，页首的三个指示器恢复旋转。旧、新、新、旧各启一个独立进程，在页底采样五秒，旧版两次分别为 12.81%、11.87% 单核，新版为 7.19%、3.75%；WDDM 3D 引擎分别为 1.430%、1.434% 和 0.517%、0.521%。复制引擎仍约 3.2%。持续滚动时的 CPU 在采样间波动，此项没有确认可重复的降低。

同窗口最大化到 3840×2051 后，通过 UIA 在万行订单、报价表、材质首页之间连续切换 15 次。与最初对照进程相比，末次本地显存同为 262.66 MiB，独占驻留 RAM 为 124.93 → 125.77 MiB。Table、DataTable、Avatar 的明暗六组真实窗口都固定同一指针位置，关闭系统圆角混入的桌面背景，等动画结束再截客户端。每组 2592000 个像素逐一比对，差异均为零。40 万三角形每帧上传 12500 KiB，两份上传区各扩到 16 MiB；2560×1440 下统计 945 帧，帧间隔中位数 8.270 ms，GPU 平均 0.211 ms，验证层 0 报错。

头像和报价表各经过一次 0.15 秒最小化、两次 1.8 秒最小化。长切换的四次本地和非本地显存都归零，恢复后 498～528 ms 观测到与各自起始画面逐像素相同的客户区。最后一次恢复后用 `zw gpu usage` 实测，报价表独占驻留 134.72 MiB，头像页 151.23 MiB。设备重建后 RAM 可能高于单独冷启动的首页与表格，当前仍未把这部分精确分摊到驱动、窗口系统和堆缓存。

## 5. 行内排版（段落里的文字、行内代码、Kbd、Badge）

用户 2026-12-01 定"行内富文本按能做完整的路线做"，方案自己定的：

- **内核**：Div 写 `layout.inline_flow = .on` 的节点是段落。排版树对它说"自己量孩子"（`Tree.measuresChildren`，layout/tree.zig 的可选钩子），
  弹性盒 / 网格把它当叶子，孩子由段落排：`ui/inline_flow.zig` 是纯函数（条目 + 宽度 → 尺寸、第一条基线、每块的位置）。
  - 只有文字的叶子是**文字片段**，跨片段按 `ui/line_break.zig` 的换行机会贪心折行（简单文字后端也用这份规则，两边折得一样）；
    有底色、左右内边距的是**带装饰的片段**（行内代码）：能折开，底色每行一段、只盖字的上伸到下伸，圆角和内边距只在首尾（同 CSS 行内元素）。
  - 别的孩子是**行内盒子**（Kbd、Badge）：先按最大内容量尺寸和第一条基线，整块不拆，折行时当 U+FFFC。
  - 每行按基线对齐：文字按半行距放，盒子按自己的第一条基线；段落自己的样式是支柱（空行也有高）。text.align 在行里对齐。
- **缓存**：段落命中排版缓存时不会重排，所以画字要的"每块在哪"不在排版时存，而是画之前按最终宽度把段落再排一遍
  （`arrange.inlineRuns`，结果放 `Arranged.runs`）。为此段落给盒子孩子设布局时把它的第一条基线记进 `Layout.first_baseline`，
  装饰片段的左右内边距记在它的 `Layout.padding`——这两样跟着跨帧缓存走，重排的输入和排版时一致。
- **文字后端**加了 `width`（不折行的精确宽度）和 `metrics`（上伸、下伸）；文字叶子顺带报出第一条基线，弹性盒的 `align_items = baseline` 也能用了。
- **组件**：`g.paragraph` 是段落的作用域，`g.code` 是行内代码，`g.prose("运行 `zig build`，**不要**…")` 用简单标记写一段（文档站的说明文字用它）。
- 没做（用到再做）：vertical-align（全按基线）、两端对齐、双向文字、标点挤压；行内盒子前后总能断（CSS 要看相邻的字）；
  行内代码按换行机会折（对面 overflow-wrap: break-word 是任意位置）。

## 6. 位图（头像、图片）

自己定的（理由：组件库和界面内核不碰 GPU，热重载的界面 DLL 也不用拿设备）：

- **数据**：`gfx2d.Bitmap`（也是 `ui.Bitmap`）是 CPU 侧的非预乘 sRGB RGBA8 加一个稳定的 key，内容变了换 key。
  节点借用 `*const Bitmap`。`El.bitmapLeaf` 默认 cover；Image 用 `El.bitmapLeafFit` 选择 cover、contain、fill、none 或 scale_down，同一内容共用贴图，圆角跟节点。
- **上传**：宿主把自己的 `gfx2d.BitmapCache` 交给 `ui.paint`（`PaintOptions.bitmaps`），第一次画到时按 key 预乘、传上 GPU、登记进 bindless；
  传失败的也记下、不每帧重试。没有缓存时（无头测试）不画位图。
- 已有的 `BitmapCache.sweep` 按最近使用的帧淘汰。Image 借用宿主的 loading / ready / failed 状态，失败返回一次重试动作。文档站用 `core.png` 解码静态图纸，页面退出时释放 CPU 像素。大图异步上传和通用文件解码由资源层继续实现。

**圆角裁剪容器里贴角的孩子**（自己定的）：裁剪只有矩形，卡片里带底色的效果区曾经用方角盖住卡片的圆角边框（文档站每个示例框的上角都缺一块）。
现在绘制时记下带圆角的裁剪容器（内边距盒和内圈圆角），孩子的角和它的角重合时用内圈圆角（`paint.roundedByClip`）；
不贴角的内容（滚动中的列表行压在角上）仍是方角裁掉，用到再做着色器里的圆角裁剪。

**渐变和棋盘格**（取色器用；自己定的：着色器里算，不生成位图，色相变了不用重传贴图）：画布的矩形填充有 linear（同浏览器在 sRGB 空间预乘插值，
半透明处换成 sRGB 空间混合的等效不透明度，叠一层「透明 → 黑」才和网页一样深）、hue（色相彩虹）、checker（棋盘格）。节点上是逃生舱
`raw.checker_em`（垫在底色下面，主题的 fill / surface）、`raw.gradient` / `gradient_top`（底色上面两层，角度同 CSS）。
踩过的坑（2026-12-01）：把新的填充写进 shadeRect 的 if / else 链里时，这块显卡上整个矩形分支（水波纹也在里面）都画不出来，
拆成单独的 `rectFill` 函数、每种提前 return 就好了；实机测试「线性渐变在 sRGB 空间插值、色相彩虹、棋盘格」看着。

## 7. 记忆化子树和按组失效

用户 2026-12-01 定要做，做法自己定的：

- **按组失效**：排版的子树散列只算影响排版的分组（layout、text、边框宽、raw、继承来的字号和文字样式、叶子的文字），
  换颜色、悬停、按下这类只改 look / states 的变化不重排；整棵树散列不变时直接用上一帧的最终布局，子树不变时用它的排版缓存
  （整形结果跟着缓存走）。属性散列每帧按指针记住（见 §4）。
- **记忆化子树**（`if (g.memo(deps)) |m| { defer m.end(); ... }`，内核 `Core.memoBegin` / `memoEnd`）：deps 按内容深度散列；
  上一帧同一位置用同样的 deps 建过、子树里没有交互（这一帧和上一帧的悬停、按下、焦点，这一帧的点击、Enter 激活都不在里面；
  右键菜单、读屏设值、Esc 一律算有）时，把记录的节点搬进这一帧（父节点、深度换算、交互状态按这一帧重算、子树里的组件状态算取过），
  不执行这段界面代码。记录拷一份节点、它们用的属性（同一个指针只拷一次）、节点文字和读屏文字，所以文字可以来自帧 arena。
  子树里读了上一帧的排版 / 滚动 / 视口、要了定时重画、焦点、Esc、剪贴板时这次不存（输出不只由 deps 决定）。没用到的记录帧末释放，
  换主题、热重载时全部丢掉；嵌套的 memo 跟着外层一起记。外面的 provider 变了要算进 deps。
  量过：1000 个按钮包在 memo 里，构建 0.305 → 0.091 ms、构建 + 排版 0.59 → 0.31 ms（`buttons-1000-memo`）。文档站的 API 属性表用上了。

## 8. 网页里隐含的行为

用户 2026-12-01 要求注意 attr / DOM / CSS / JS 隐含的属性：vue-tsx-pro 的组件很多行为没写在组件里，是浏览器默认给的，
移植时要显式做出来。对照过的（内核给所有组件的写在前面）：

| 网页里的 | 这边 |
|---|---|
| CSS `:hover` 冒泡到祖先 | 内核做（`Input.hover_deep` + `Core.bubbleHover`）：指针下最深的节点和祖先都算悬停，到浮层的根为止（浮层同传送出去的内容）；`Response.hovered` 仍只看自己 |
| CSS `cursor` 继承 | 内核做：可交互节点没写光标时取最近写了的祖先 |
| CSS 的 color / font 继承、opacity 作用于子树、`pointer-events: none`、`inert` | 内核做（前景色、文字样式、alpha 继承；passthrough；inert） |
| `:focus-within` | 组件按需调 `reflectChildren`（不全局冒泡：焦点环只该画在有焦点的节点或输入框外壳上） |
| 聚焦时滚进视野（Tab、`focus()`） | 内核做（`interact.revealFocused`，同 `block: 'nearest'`）；按下点出来的焦点不滚 |
| 内容超出的滚动区域可以聚焦、方向键 / Page / Home / End 滚动（Chrome 的默认，对面 ScrollArea 的 focusable） | ScrollArea 做（focusable，默认开；一次 40 像素、一页 90%） |
| `disabled` 不进 Tab、不响应；`aria-disabled` 仍可聚焦；`cursor: not-allowed` | 内核做（focus_when_disabled、不可用一律 not_allowed） |
| 点击 = 同一个元素上按下再松开；Enter 按下、空格松开激活；拖动时指针捕获 | 内核做 |
| `MouseEvent.detail`（双击、三击）、Shift 按着 | 内核做（`Input.click_count`：0.5 秒、4 像素以内算连击；`Input.shift`） |
| 原生 input / textarea：Shift+点击扩展选区、双击选词、三击全选（textarea 选一段）、Ctrl+Z / Ctrl+Y 撤销重做 | TextField 的 Editor 和 Textarea 做（`text_edit.wordAt`、`text_edit.History`：接着打的字 1 秒内合并，光标挪过、替换选区就断开） |
| `<label for>` 点标签聚焦控件 | Field 做（点标签聚焦字段里第一个可聚焦的） |
| VisuallyHidden 只给读屏的文字、`aria-hidden` 看得见但读屏不念 | 写在 a11y.label / a11y.hidden 上，**不能当叶子节点的文字**（叶子的文字会画出来；StatusDot、Icon 的 label 曾经画了出来）；字数计数念完整的句子 |
| 未做（记下） | 普通文字可以选中复制（user-select）、输入框的右键菜单（剪切复制粘贴：内核还不能读剪贴板）、`title` 属性的原生提示（只有还没做的 RelativeTime 等用）、拖放文字、输入法预编辑、双击后按词拖动扩展 |

### 外部文件接收与系统选择器

`g.fileDrop(label, options)` 和 `g.fileDropScope` 使用同一个可聚焦的接收区。资源管理器拖入时按上一次真实布局命中，考虑祖先裁剪、模态浮层和不可用状态；在放下时重新检查坐标。键盘和 UIA 走同一条按钮激活路径。一个挂载实例使用一个接收标识，晚到的结果无法写入卸载后重开的同名组件。

自己定的原生接口按批次交付 `selection.accepted` / `selection.rejected`，取消与读取失败有单独状态。结果里的文件系统路径是 WTF-8，借用到下次构建，延迟使用时由调用方复制。目录的 `relative_path` 用正斜线；`displayName` 生成用于显示的 UTF-8。单选取第一个合格文件，仍报告同批被拒的文件。扩展名、完整 MIME 和媒体通配符共用校验；系统对话框的文件类型筛选只作选择提示。[Windows Common Item Dialog](https://learn.microsoft.com/en-us/windows/win32/shell/common-file-dialog)

宿主按发起顺序交付文件批次，同时最多一个工作线程枚举目录，只读取元数据。目录内按相对路径排序，读取失败的条目进入拒绝列表。文件链接保留其路径，递归时将嵌套的目录链接列为拒绝项，以免沿目录环继续枚举。没有待处理批次时不创建工作线程。打开和保存共用一个模态队列，关闭窗口后不留活动对话框。

2026-12-02 本机 ReleaseFast 文档站连接 UIA 后，文件选择页空闲时独占驻留 120.18 MiB、本地显存 144.66 MiB。用系统对话框连续三次选择同一批 1,200 个文件，每次都收到完整数量，示例只保留前八项名称。每次完成后等待两秒再采样，独占驻留依次为 127.91、128.02、128.61 MiB，本地显存均为 146.66 MiB。这是包含系统选择器、目录枚举与文档界面的整进程读数。

### 侧边导航的当前项与紧凑模式

`g.navList` 的 `compact` 可以覆盖外层设置。NavItem、NavSection 有图标时缩成图标行，无图标时保留标题或链接文字。展开的 `badge` 在末尾显示，超过 99 显示 99+；紧凑时角标变成圆点，链接读屏名称带完整计数。自定义尾部放在 `g.navItemScope` 的 `show_end` 范围内。导航成为当前项时，若它超出最近的纵向滚动容器，就将它居中并夹在可滚范围内；用户接着手动滚动或键盘阅读时保持原位。桌面文档正文同网页 body 一样作为自动定位的边界。

语义树的 `a11y.current` 区分当前页、位置和步骤。UIA 通过 `AriaProperties` 提供 `current=page/location/step`，状态变动会发属性通知；`zw ui a11y` 可读到同一个值。导航链接沿用 Enter 激活，空格留给滚动；禁用项不进入 Tab 顺序。网页的 DOM、计算样式与强制状态快照在 `docs/components/nav-list/`。[W3C 当前项的平台映射](https://www.w3.org/TR/core-aam-1.2/#ariaCurrent)

在 932 逻辑像素宽、200% 缩放下，真实网页与桌面截图中，文档小节区域均为 448×868 物理像素，紧凑的收益小节均为 94×193。按任一 RGB 通道相差超过 16 计，亮色／暗色文档小节分别有 3.80%／3.97% 的像素不同，紧凑小节分别为 2.32%／3.06%。禁用行文字与尾标的淡化、字形边缘仍有差异。ReleaseFast 的一万条普通导航链接共 20001 个节点，稳定构建加排版中位数 4.273 ms，每帧零次堆分配。组内当前项改变时实测 Windows UIA 旧链接清空 AriaProperties，新链接收到 `current=page`；切换紧凑外观后仍是同一可访问元素。

### 桌面窗口标题栏

本机实现参考包括冻结的 `C:\code\world_engine\crates\components\src\nav\title_bar.rs`、Zed 的 `C:\code\refs\zed\crates\gpui_windows\src\events.rs`、`C:\code\refs\nativeapi-core\src\platform\windows\window_windows.cpp` 和 `C:\code\refs\win32-window-custom-titlebar\main.c`。网页的品牌、工具操作分区见 `C:\Users\lionheart\IdeaProjects\vue-tsx-pro\packages\ui\src\patterns\AppShell.tsx`。

`g.titleBar(title, options)` 打开标题栏，标题、图标和空白构成拖动区。在返回的作用域里放工具按钮或输入框，`bar.end()` 关闭作用域，并返回可选的最小化、切换最大化或关闭请求。宿主提供当前的 `maximized` 和 `resizable` 状态，再决定是否执行请求。调用方可覆盖各部件和三个 IconButton，窗口按钮的名称随语言和最大化状态更新。标题会变化的窗口用 `g.key(window_id)` 保持整栏标识。

自绘窗口排版后，将 `try ui.windowChrome(&g.core, &arranged, bar.root.index)` 交给 `Window.setChrome`。区域借用当前帧，平台在调用时复制。只登记这一个根，按绘制层次扣除遮挡和裁剪；透传层保留其下的命中区。模态对话框盖住标题栏时拖动和最大化区域同时撤销。系统接口只接收一个最大化矩形，遇到部分遮挡时选面积最大的露出矩形，其余露出部分仍可作为普通按钮激活。

鼠标在已登记的系统最大化矩形按下后，由 Win32 捕获并在原按钮上松开时切换窗口状态；拖出松开或丢失捕获取消。宿主记住按下是否落在这个矩形，键盘／UIA 激活（`click_count == 0`）和从普通客户区按下的按钮交给组件请求处理。文档窗口按顺序交付同一次轮询中的左键按下和松开；连续十次快速点击从漏掉十次恢复到逐次激活。

Windows 11 25H2（26200.10075）在自绘按钮上收到了 `HTMAXBUTTON`，但 DWM 扩展顶边一个像素时仍未显示贴靠布局。对同一窗口分别实测四边、仅顶边、仅底边、零延伸。自己定的处理是仅在底边保留一个物理像素，实机确认系统的 `Xaml_WindowedPopupClass` 出现在按钮下方，移开后消失；窗口保留原有缩放边缘和圆角。网页参考的 AppShell 在 932 CSS 像素宽时顶栏为 48 像素、品牌链接可返回首页；桌面的窗口命令和贴靠布局由 Windows 接收。[微软的自绘窗口贴靠说明](https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/ui/apply-snap-layout-menu)

## 9. 设计（没写代码）

- **表单**：结构体 + `rules` 声明代替 zod；校验、必填、长度、范围都从声明里推出来，错误按 `FieldEnum` 存。
- **浮层**：可空作用域 `if (u.dialog(&open, .{..})) |d|`；浮层节点进单独的层。贴着别的节点定位用 `el.anchorTo(锚点 id)`：锚点要在先序里更早（提示写在触发器后面），排版时按锚点这一帧的盒子和 `layout.placement` 走 `ui/floating.zig`。
- **相邻按钮的圆角**、延迟显示加载、读屏树（UIA）、热重载（DLL + 按字段名搬状态）。

## 10. 代价和约定

- **没有闭包**：渲染回调写成作用域或迭代器。
- **生成的类型不带声明**：属性说明放在组件模块的 `docs`，透传分组的说明在 props.zig 里写一次。
- **组件挂到 `Gui` 上要登记一行**（没有 `usingnamespace`）；能在主题里定制的组件还要进 `kit/root.zig` 的登记表。按行类型生成的组件（数据表）不进主题。
- **部件覆盖要写 `&`**：`.parts = &.{ ... }`，换来参数小、判空快。嵌套在 `el.sub` 里的子组件部件覆盖按整体替换（不逐字段合并）。
- **IDE 补全**：分组结构体是手写的，`Omit` / `PropsOf` 生成的类型 ZLS 能不能补全还没验证（要配 0.17.1 的 ZLS）。
- **内存安全靠约定**：节点、帧 arena 里的东西只活一帧；跨帧的放 `u.state`。
- **主题文件分两块**（自己定的）：`tokens` 对应 vue-tsx-pro 的主题（token 取值，只写要改的档位），`components` 对应它 createUi 的组件默认值；
  键名就是档位名和字段名（和代码里写的一样），类型由档位枚举和组件登记表生成，加了档位 / 组件 / 参数不用改读写代码。
  换主题时旧的晚一帧释放（上一帧的节点还借着它的文字）。
- **节点只借用文字**（不复制）：组件建了引用调用方数据的节点之后，这一帧里不能再改那份数据（排版在构建之后读它；
  Zig 0.17 的 `clearRetainingCapacity` 在调试构建里会把旧内容填成 0xAA）。要按本帧输入改数据，就把部件 id 记在状态里、建节点之前先判断
  （`text_field` 的打字和清除就是这样；无头测试点清除按钮时抓到过这个问题）。
