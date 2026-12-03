# 剩下的组件：调研和顺序（Z10～Z11）

2026-12-03 调研。对象是 [components.md](../components.md) 里还是 `[ ]` 的组件（加上 Sparkline 没做完的部分）。
对面的路径相对 `vue-tsx-pro/packages/ui/src/`，文档站示例相对 `apps/docs/src/components/`。

## 1. 结论

- 这批组件大多卡在**同几样内核能力**上，先补内核，再按“底座 → 小组件 → 大组件”的顺序做（§3）。
- 内核要补的（§2）：**绘图节点**（组件交出线段、条带、弧、矩形图元，图表、曲线、连线都靠它）、**子树的平移缩放**（节点图、火焰图）、
  **静态文字可选中**（`text.selectable` 声明了还没实现；LogView、JsonViewer、CodeEditor 要）、**宿主纹理节点和指针锁定**（Viewport）、
  **撤销 / 重做和拖动合并**（components.md 的底座表里一直没做）。
- 图表只做清单里的（直角坐标的折线 / 面积 / 柱 / 组合、时间条、直方图、火焰图、迷你图）；对面的另外十几种（地图、桑基、和弦……）不做。
- 没有对面可对照的四个（FlameChart、LogView、AssetGrid、Viewport）按 kit 现有的写法和外观自己定，文档站照样有页，只是没有像素对照。

## 2. 内核缺口

| 能力 | 现状 | 谁要 | 做法（自己定的，动手前再细化） |
|---|---|---|---|
| 绘图节点 | 画布有 `line`（圆头线段）、`band`（面积条带）、`arc` / `sector`，但组件够不着：节点只能是矩形和矢量（`vectorLeaf`）。运行时矢量走路径库（按内容散列缓存、32 MB 超了整库清空），偶尔变的形状（进度环）够用，每帧都变的数据图会每帧重新描边、频繁清库 | XyChart、Sparkline、TimelineChart、FlameChart、CurveField、Diagram 的连线、TrackTimeline 的曲线区 | 节点上挂一段本帧的图元（arena 里的切片：折线、条带、弧、矩形、圆点、带箭头的线），坐标是节点内容盒里的逻辑像素，画的时候按节点的盒子和裁剪平移；颜色用主题 token。命中由组件按数据算（不进内核的命中） |
| 虚线 | 画布没有 | 目标线、预算线、连线 dashed、今天线 | 绘图节点的线段带 dash 参数，录制时切成段 |
| 子树平移缩放 | 有 `raw.translate_px` / `translate_pct`（只平移）；缩放只在进场效果里用（`pushScaleAbout`） | Diagram（视口）、FlameChart（横向缩放） | 节点加 scale（绕原点），绘制压变换、命中按逆变换换算指针；文字在缩放后按物理像素重新整形（不拉伸位图） |
| 静态文字可选中 | `text.selectable` 声明了没实现；只有输入框能选 | Text（清单里“可选中复制”）、LogView、JsonViewer 的值、CodeEditor 只读 | 先做单个文字节点内拖选、Ctrl+C；再做一个容器内跨节点（按先序连起来），LogView 的多行复制要它 |
| 宿主纹理节点 | 位图走 `BitmapCache`（CPU 像素上传） | Viewport | 节点直接引用宿主给的 `gpu.Image`（渲染图输出），不经 CPU；尺寸变化通知宿主 |
| 指针锁定、原始输入 | 平台层没有 | Viewport（飞行相机） | Windows：ClipCursor + 隐藏光标 + WM_INPUT 相对移动；内核给“这一帧的相对位移” |
| 撤销 / 重做、拖动合并 | 只有文字的 `text_edit.History` | Slider、NumberField 拖标签、ColorPicker、GradientField、CurveField、TrackTimeline、PropertyGrid、Diagram | 对照 `utils/data/history.ts`：调用方存值，组件交出 begin / update / commit 三段（拖动中 update、松手 commit 合成一步）；kit 给一个通用的 History（按值快照或按命令） |

已有、能直接用的：浮层定位（`ui.floating`，提示框跟指针用 `anchor_point`）、虚拟化（VirtualList、Tree）、Tree（JsonViewer 建在上面）、
Splitter、拖动排序（Sortable / SortableGroup）、渐变和棋盘格（`Fill.linear` 两色一段，多色标拼段）、Bitmap + Skeleton、Table（图表给读屏的数据表）、
Empty / Skeleton（图表的空和加载）、ColorField、NumberField、Select、Switch、TextField / Textarea、CodeBlock（Zig 高亮）。

## 3. 顺序

1. **内核：绘图节点 + 虚线**——后面一半的组件都等它。
2. **Sparkline 补完**（折线 / 面积 / 柱，对面 `display/data/Sparkline.tsx` 281 行，示例 5 节）：最小的用例，顺便把绘图节点磨好。
3. **XyChart**（对面 `charts/XYChart.tsx` 1340 + `plot.tsx` 560 + `frame.tsx` 474 + `marks.tsx` 420 行）：比例尺和“好看”的刻度、
   类目轴 / 数值轴、网格、十字线和提示框、图例开关、目标线、标注和区间、空 / 加载、读屏数据表；系列种类 line / area / bar，组合图是同一个组件的
   几个系列加第二数值轴。对面分成 Line / Area / Bar / Combo 四个组件，这边一个 `g.xyChart` 加系列种类（清单里用户定的“合成一个”）。
   示例：BarChart 10 节、LineChart 7 节、AreaChart 3 节、ComboChart 2 节。帧时间柱 + 预算线是编辑器要的用法。
4. **HistogramChart**（101 行，就是一张柱状图 + 分档：Sturges 档数、好看的档宽）——XyChart 做完顺手。
5. **TimelineChart**（502 行，甘特式：每行一个任务、计划轨道 + 实际条、今天线、里程碑、时间刻度）和 **FlameChart**（没有对面：
   CPU / GPU 分段计时，嵌套条、横向缩放平移、悬停看耗时）——都要时间刻度，FlameChart 还要子树缩放。
6. **撤销底座**，然后 **GradientField**（418 行：渐变条 + 色标是 role slider、双击加、Delete 删、编辑行是 ColorField + NumberField）
   和 **CurveField**（430 行：关键帧拖动不越过相邻的、linear / smooth（单调三次）/ step、空处双击加、↑↓←→ 微调）。
7. **PropertyGrid**：这边已有一个 46 行的雏形（编译期遍历结构体字段）。对面 742 + `property-types.ts` 238 行是数据驱动的字段描述；
   这边保留编译期反射（Zig 的长处），字段的范围、单位、说明、可选 / 默认值用结构体里的 `pub const property = .{ ... }` 声明；
   种类：数（向量的分量不带加减）、开关、文字、枚举、向量、颜色（线性 ↔ sRGB）、列表（增删）、对象（缩进一层）、几种之一（tagged union）；
   多选时“多个值”；修改交出“路径 + 值”和 begin / update / commit。示例 2 节（Inspector、Light）。
8. **JsonViewer**（526 行，建在 Tree 上：按类型着色、收起显示项数、选中后底部路径栏 + 复制、全部展开 / 收起、搜索）：值用 `std.json.Value`；
   要静态文字可选中。示例 2 节。
9. **TrackTimeline**（556 行：轨道名一列、时间尺、关键帧菱形 / 片段条 / 标记、播放头、按帧吸附、Alt + ←→ 挪关键帧、detail 换成曲线区）：
   要绘图节点、撤销。示例 1 节（过场）。
10. **LogView**（没有对面：十万行虚拟化、按级别过滤、等宽、可选中复制、跟随末尾）和 **AssetGrid**（没有对面：缩略图网格虚拟化、异步加载的骨架占位）：
    虚拟化底座要补“网格”（现在 Listbox 的网格不虚拟化）。
11. **Workbench**（843 行：左右各两处 + 下边一处、竖条按钮、挪到别处 / 浮动 / 停靠、布局持久化、主内容不重建）：Splitter + 拖放 + 浮层，
    kit 层就能做；布局存成 JSONC（core/data/jsonc.zig）。示例 1 节（Ide）。
12. **Diagram**（对面 1889 + 节点 314 + 端口 259 + 小地图 186 + 泳道 164 + 控件 127 行）：视口平移缩放、节点 HTML（这边是普通节点）+ 连线、
    选择 / 框选、拖动吸附和对齐线、端口连线、正交路由、小地图。要子树缩放、绘图节点。示例 6 节。
13. **Viewport**：内核纹理节点、指针锁定之后做，属于 Z12 编辑器骨架。
14. **CodeEditor**（做了）：对面是包了 CodeMirror（113 行）。这边直接做成可编辑的：每个可见行一个可编辑的文字叶子，
    内核加了 `EditMark.runs`（单行文字分段上色），选区按行切、点击按那一行的字符位置定列。文字仍是一整块 `ArrayList(u8)`（每帧扫一遍换行），
    高亮按内容散列缓存、变了整篇重分词；分块存储和增量高亮等量到慢了再做。

## 4. 风险和待定

- 绘图节点是内核公共接口的扩展（plan.md 里“改公共接口先给方案”）：动手前把节点上的图元类型、坐标、裁剪、命中的约定写成方案给用户定。
- 子树缩放后文字怎么画（重新整形还是缩放字形）影响节点图的清晰度和性能，做 Diagram 前量。
- PropertyGrid 用编译期反射还是数据描述：反射只能编辑编译期已知的类型；引擎的组件、着色器参数是运行时的，要两种都支持（反射生成描述，
  再走同一套编辑器）。做之前和用户确认。
