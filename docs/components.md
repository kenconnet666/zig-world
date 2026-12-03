# 组件清单（Z8～Z11）

用户定（plan.md §0）：组件库**参考 vue-tsx-pro 对齐**，写法优雅；发现 vue-tsx-pro 有问题时两边一起修；**不做完整组件库，做到编辑器要用的为止**。
范围沿用 world_engine `docs/overhaul-plan.md` §4 的"留 / 新"清单（标"删"的不做），这里是 Zig 版的清单，做一个勾一个。
用户 2026-12-01 定：**不照抄 Rust 版**（world_engine）的写法，按 Zig 的长处做得更好（编译期生成和检查、数据布局、不分配、显式的生命周期）；
对照的是 vue-tsx-pro 的**行为和外观**，不是任何一版的代码结构。
用户 2026-12-01 定：要做**正式的桌面文档站**，组件和 vue-tsx-pro 对齐；规矩和 vue-tsx-pro 一样：文档站用组件库的组件搭，
不自己画基础组件和样式（缺的先临时做、记下来，组件做好后换掉）。文档站在 `tools/demos/ui`（`panel.zig` 是外壳：侧栏按分组导航 +
滚动的内容区；`pages/` 每页一个文件夹（`x/root.zig` 是页面、旁边每个示例一个文件；没有示例的页就是 `x.zig`），示例分节和 vue-tsx-pro 文档站同名；属性表由组件的 `Own` 和 `docs` 编译期生成）。
文档站侧栏使用 NavList，属性表与说明表使用静态 Table。示例框暂用 Card；外壳与网页的差异记在 `panel.zig` 文件头。
全页对照（2026-12-02，`zw ui diff`，1920×1080）：51 页都能渲染、和对面的像素差 3.5%～9.3%（中位约 5.8%）。差得多的页主要是内容整体错位
（对面的导入是两行、说明文字接口名不同）和各页文件头里「暂时不同」列的缺项，其余是文字还没有整形（字距、连字，见 design/text.md）。
百分比只当粗的信号；各页的缺项以文件头为准。
vue-tsx-pro 的路径相对 `C:\Users\lionheart\IdeaProjects\vue-tsx-pro\packages\ui\src\`（1.0.0，2026-11-30 核对过清单里引用的 114 个文件都在）。

## 1. 前置

组件要在这些做完之后才能动手（plan.md §4）：Z2 平台层（窗口、输入、输入法、剪贴板、OLE 拖放）、Z3 Vulkan、Z4 文字、Z5 画布和渲染、
Z6 界面内核（节点树、flex 排版、命中测试、焦点、浮层层、动画、读屏树、无头测试工具）、Z7 热重载。
写法见 [design/ui.md](design/ui.md)（Div 分组属性、配方 / 档位 / 组合档位、主题 → provider → 调用方三层合并、
部件透传、`defer` 作用域、可空作用域、迭代器虚拟化）。

组件之间共用的底座（第一次用到时做，放在 `src/kit` 外面或 `kit/common`）。剩下的组件要哪些、先后顺序见 [design/components-next.md](design/components-next.md)：

| 底座 | 谁用 | vue-tsx-pro 参考 |
|---|---|---|
| 命令表和快捷键（按上下文生效，视口和输入框不冲突） | Menu、Toolbar、CommandPalette、Kbd、编辑器 | `utils/dom/hotkeys.ts`、`overlay/CommandPalette.tsx` |
| 撤销 / 重做和"拖动时合并成一步" | Slider、NumberField 拖标签、ColorPicker、CurveField、PropertyGrid | `utils/data/history.ts` |
| 浮层定位（翻转、偏移、箭头、可用高度）：已做，`ui/floating.zig` + `El.anchorTo` | Popover、Tooltip、Menu、Select | `utils/dom/floating.ts`（移植它，不是 floating-ui） |
| 虚拟化（行高不等、滚动到某项、记住位置） | VirtualList、Tree、DataTable、Listbox、LogView、AssetGrid | `display/list/VirtualList.tsx` |
| 进出场动效（减少动效时跳过） | Dialog、Toast、Popover、Collapsible | `utils/motion/presence.ts` |
| 漫游焦点（方向键在一组里移动） | Toolbar、ToggleGroup、Tabs、Menu、Radio 组 | `utils/dom/roving-focus.ts` |
| 绘图节点（组件交出线段、条带、弧、虚线）：没做 | XyChart、Sparkline、TimelineChart、FlameChart、CurveField、Diagram、TrackTimeline | `charts/plot.tsx`、`charts/marks.tsx` |
| 子树平移缩放（绘制和命中都换算）：没做 | Diagram、FlameChart | `diagram/Diagram.tsx` 的 useDiagram |
| 静态文字可选中复制（`text.selectable` 还没实现） | Text、LogView、JsonViewer、CodeEditor | — |
| 宿主纹理节点、指针锁定：没做 | Viewport | 没有对应 |

## 2. 对照流程

每个组件按这个顺序走，结论写在这一节表格的"结论"列（"对齐" / "桌面差异：……" / "vue-tsx-pro 问题：……"）：

1. **读参考**：组件源码、文档页（`apps/docs/src/components/<分类>/<Name>/`）、浏览器测试、`COMPONENTS.md` 里相关的约定。
2. **API**：属性名（转 snake_case）、默认值、部件名、事件 → 响应（`clicked`、`changed`、`open_changed(reason)`……）、受控 / 只传值 / 自己存三种绑定。
3. **行为**：状态（默认、悬停、键盘焦点、按下、不可用、选中、加载、出错）、键盘、读屏（UIA 对照 ARIA 角色）、焦点管理。
4. **外观**：同一个示例并排截图，亮暗各一张；色调、尺寸档位、间距看起来是同一套设计（不要求像素一致）。
5. **性能**：列表类按一万条量；记重建次数。
6. **差异**三选一，写明证据：对齐；桌面差异（不做从右到左、`Bind` 代替 v-model……）；vue-tsx-pro 的问题（写复现步骤，在 vue-tsx-pro 修好并补测试）。

用户 2026-12-01 定：编辑器要用的核心集（就是第 3 节的清单，用户看过同意按这份推荐做，实际用起来不够再加），**每个和 vue-tsx-pro 一一对照**，写法可以不同；
**注意网页里 attr、DOM、CSS 这些隐藏的属性**（浏览器和样式表默默给了、源码里看不到的行为）；外观用截图并排比对齐。

### 2.1 隐藏属性：怎么取、取什么

**怎么取**（自己定的）：跑 vue-tsx-pro 的文档站（`apps/docs`），用浏览器 MCP 打开组件页，对每个部件、每种状态（默认、悬停、
键盘焦点、鼠标焦点、按下、禁用、选中、加载、出错；亮暗两套主题）导出：① DOM 结构和全部属性（role、aria-*、tabindex、原生属性）；
② 一组固定属性的 `getComputedStyle`（下表）；③ 截图。导出脚本做成浏览器 MCP 的一个功能（不顺手就改工具），
结果存成 `docs/vue-ref/<组件>.json` 当对照依据；Zig 这边的无头测试按同一份清单断言节点属性。

**取什么**（每个组件对照时逐项过一遍，没有的写「不适用」）：

| 类 | 要对的隐藏属性 |
|---|---|
| 盒子和文字 | `box-sizing`；字体、字号、行高从哪里继承；inline-flex 的基线对齐；flex 项 `min-width: auto` 导致的文字挤不下；省略号要 `overflow: hidden` 配合；`white-space`；等宽数字 |
| 指针和选择 | `cursor`（pointer / text / default / not-allowed / grab / 各方向 resize）；`user-select`（按钮不可选、文字可选）；双击选词、三击选行；选中文字的颜色；拖文字 |
| 焦点 | `:focus-visible` 只在键盘时画焦点环、鼠标点不画；`outline` 和 `outline-offset`；焦点环被祖先 `overflow` 裁掉与否；tabindex 顺序；获得焦点时滚进视口；禁用时还能不能聚焦（`disabled` 和 `aria-disabled` 不同） |
| 状态和动效 | `transition` 的属性和时长、缓动；`prefers-reduced-motion`；悬停只在 `(hover: hover)` 的指针上；禁用的透明度和 `pointer-events: none`；按下时的位移 / 缩放 |
| 键盘和激活 | 原生按钮：Enter 按下就触发、空格松开才触发、按住不重复；表单里 Enter 提交；`label` 点了聚焦或切换关联的控件；访问键 |
| 输入框 | 输入法组合期间不提交；插入符和占位字的颜色；原生的撤销 / 重做（Ctrl+Z）、全选、Shift + 方向键、Ctrl + 方向键按词跳；`spellcheck`、`autocomplete`、`inputmode`；右键菜单；粘贴时的换行处理 |
| 属性和读屏 | `role`、`aria-*`（pressed、expanded、controls、describedby、invalid、required、busy、live）；`title` 给的原生提示；隐藏但给读屏的文字（VisuallyHidden） |
| 滚动 | 滚轮步长（行 / 像素）、平滑滚动；`overscroll-behavior`（滚到头不带动外层）；滚动条宽度和 `scrollbar-gutter`；聚焦后方向键 / PageUp / Home 滚动；内容变化时的滚动锚定 |
| 浮层 | 层叠上下文和 `z-index`；焦点困在里面、关了还给原处；Esc 关、点外面关；背景滚动锁定和滚动条宽度补偿；背景 `inert` |
| 拖动 | 指针捕获；开始拖动的距离阈值；Esc 取消；拖动中的光标；靠近边缘自动滚动 |

### 2.2 桌面行为复核（2026-12-01）

本轮检查了 42 对文档页、194 个网页示例，含当时工作区里的 Sortable 草稿。亮暗两套共 84 组视口图。177 对同名部件有 6,812 个样式取值可比；500 对同角色、同名称控件比较了 1,155 个状态。换页或示例内容不同会影响配对，数值差异逐项核实。

- Windows 数值模式按绑定单位发布当前值、上下限和可用的步长，与网页的 `aria-valuenow` / `aria-valuetext` 对照。真实客户端已验证亮度 0.73 按步长变为 0.75，显示 75% 并收到数值变化事件；折扣可按 0～1 写入，也可按百分数文字提交。空评分可设为 4，分隔条按像素或百分比写回，二维色板单独改饱和度时明度保留。只读、禁用、越界和非有限输入均有回归验证，未定进度不发布数值。
- 网页从实际示例取 DOM 属性、Chromium 无障碍树和计算样式。Zig 用 `zw ui tree`、`ui node` 和 `ui a11y` 看同一操作后的节点、尺寸、名称、值和焦点。可编辑组合框、只读框、禁用框在 UIA 的设值能力分别验证。
- 同一部件从键盘打开和从指针打开都要检查，弹层关闭后再查焦点。Windows 读屏客户端持有节点直至关窗是独立的生命周期验收。IME 的组字、确定、取消和失焦各走自己的事件，提交文字经宿主输入通道写入。
- 整页图用同一视口和主题；检查错位时再看组件局部。CSS 的字体栈字符串与桌面的字体族名称、CSS 超大圆角与桌面的实际圆角像素应结合画面判断。命令行的逐项差异保留原值。
- 尚缺按行为专项验收的部分包括可变行高、树的拖放、IME 预编辑的显示，以及 Windows 的 Selection / Text 模式。RangeValue 已在数字框、滑块、色板、分隔条和确定进度上接通。平台的已知差异和每个组件的待办继续记在下表。

## 3. 清单

目录：`src/kit/` 下按模块分子目录（base、input、overlay、data、charts、editor），一个组件一个文件。状态：`[ ]` 没做、`[~]` 做了主要部分（结论里列着还差什么）、`[x]` 做完并对照过。
一个条目可能包含多个组件。已有实现和通过的专项验证记在该行的结论里；DataTable、PropertyGrid 等原型按正式组件要求验收后再勾选。

### Z8 基础、布局、反馈（kit/base）

| 状态 | 组件 | vue-tsx-pro 参考 | 对比重点 | 结论 |
|---|---|---|---|---|
| [x] | Button、IconButton | `base/Button.tsx`、`IconButton.tsx`、`ButtonBase.tsx`、`button-core.ts` | 默认外观（实底强调色 / 图标按钮中性 ghost）、延迟加载 200 / 500 ms、Enter 按下和空格松开激活、波纹 | `zw ui compare` 和文档站“样式”一节的 6 种样式 + 不可用、亮暗两套逐项比过（`docs/vue-ref/button/*.{light,dark}.json`）：默认 / 悬停 / 键盘焦点 / 按下各 103 项一致，只有宽度差 0.5～1.5px（字重，见下）。对齐：波纹（按下处 / 键盘从中心，300ms 扩到最远的角、松开 200ms 淡出、文字色 22%、减少动效时只是按下时变色；桌面差异：画在内容下面，Enter 是闪一下）、尺寸（md 32、xs 24、lg 36、内边距 0.25em / 1em、链接不撑高、图标按钮方形）、36 条样式 × 色调的颜色（亮色逐个和文档站的计算值比过）、焦点环 2px 离边 2px 只在键盘时画、过渡 120ms、不可用半透明 + not-allowed、`focusable_when_disabled`、加载（立即忙碌和拦点击，转圈 0.2 秒延迟、至少 0.5 秒，内容透明保留宽度）、Enter / 空格、图标按钮在按钮组里用强调色。写法不同：没有 content 部件，占满宽度、关波纹直接写 layout.width / motion.ripple。字重 500 按 Segoe UI Semibold + 雅黑 UI 常规体（同 Chrome） |
| [~] | LinkButton、IconLinkButton | `base/LinkButton.tsx`、`IconLinkButton.tsx`、`Link.tsx` | 外部链接图标、右键菜单 | 做了（`kit/base/button.zig` 的 `linkButton` / `iconLinkButton`，外链行为在 `kit/base/link.zig` 的 `external`，Link 加了 `url`）：外观、加载、波纹同 Button / IconButton，读屏角色 link；给了地址是外部链接：文字后 arrow-up-right（没写 icon_end 时）、读屏名称补“（在浏览器中打开）”、点了经 `Core.openUrl` 由宿主交给系统浏览器、右键 / Shift+F10 弹“打开链接、复制链接地址”；地址写 null 是程序里的链接（看 clicked）；不可用时不能聚焦、仍是 link。桌面差异：没有站内路由，href + external 合成一个地址参数。文档站 Button 页加了“链接按钮”一节。未做：和对面逐像素对照这一节 |
| [x] | ButtonGroup | `base/ButtonGroup.tsx` | 相邻边框只占一道接缝；组就是 provider（原型已验证） | 对齐：相连（第二个起往回叠一个边框、相邻一侧没有圆角，跳过绝对定位和浮层的孩子）、横 / 竖排、组上的外观是默认值、图标按钮在组里用强调色、role group。写法不同：相连是内核的 `layout.attached`（ControlGroup 也用）；焦点环一律放在本层最后画（同 CSS outline 的绘制顺序），代替 vue-tsx-pro 的 z-index 提升 |
| [x] | CopyButton | `base/CopyButton.tsx` | 复制成功反馈、失败处理 | 普通文字或点击后按需取值，异步等待显示忙碌并抑制重复点击。`copyButtonWith` 返回一次完成结果，区分取值错误与平台写入错误；成功后打勾、失败显示提示图标，焦点留在原按钮，UIA 分别礼貌或优先播报。已验点击后 800ms 生成邀请链接、计数仅在写入成功后递增，失败重试、多个按钮隔离及超时复原。 |
| [x] | CloseButton、ClearButton | `base/CloseButton.tsx` | Dialog、Tag、Alert、Toast 共用 | 关闭 / 清空使用同一 IconButton 的键盘、焦点和主题样式，默认名称来自语言包，可按操作对象替换。Tag 使用带标签名的关闭按钮，Toast 复用 Alert 的关闭按钮，各类输入共用 ClearButton。桌面与网页对话框的关闭按钮均为 32×32，关闭后焦点回到触发器。 |
| [x] | DragHandle | `base/DragHandle.tsx` | Workbench、Sortable、Splitter 共用 | 带名称和操作说明的按钮，抓取 / 按下 / 禁用光标、焦点环。Sortable 用同一个把手，读屏可直接拿起、键盘移动。 |
| [x] | Spinner | `base/Spinner.tsx` | 减少动效时停 | 对齐：loader-circle 匀速转 0.8 秒一圈；减少动效时**不停、转慢一倍**（1.6 秒，vue-tsx-pro 就是这样，这一行的"停"写错了）；给 label 是 role status、不给对读屏隐藏；部件 root / icon |
| [x] | Badge、Tag（可移除）、StatusDot | `base/Badge.tsx`、`Tag.tsx`、`StatusDot.tsx` | 色调 × 外观的色表、移除后焦点交接 | Badge 做了（`kit/base/badge.zig`）：soft / solid / surface / outline × 六种色调（色表 `statusCompounds`，Tag、Alert 共用）、字号 sm、圆角 sm、一行高 1.75em、图标或同色圆点。状态映射 `StatusMap(E)`（枚举顺序即阶段顺序、order、options() 给 Select）与 `statusBadge`（名字、色调、图标取自映射，默认同色圆点）。未做：label 的 text-box 裁切（字形视觉居中，对面 Chrome 才支持）。Tag 做了（`kit/base/tag.zig`）：外观同 Badge、可移除（返回值 removed，移除按钮 1.5em、颜色跟标签文字）、可选中（`tagToggle`：按钮 + 按下状态、选中实底加对勾）；移除先淡出 0.12 秒、淡完才报告 removed，焦点在里面的交给相邻元素（motion/dismiss，Select、TagsInput、TreeSelect 的标签跟着有）；未做：离场缩到 0.8 倍（内核还没有子树缩放）。StatusDot 做了（`kit/base/status_dot.zig`：六种色调、sm / md、任意颜色、label 时读屏念）。文档站页八节（差 6.87%） |
| [x] | Avatar、AvatarGroup、Indicator、UserButton | `display/media/Avatar.tsx`、`AvatarGroup.tsx`、`base/Indicator.tsx`、`display/UserButton.tsx` | 位图（内核的图片节点，见 design/ui.md §6） | Avatar（`kit/base/avatar.zig`）：图片（`ui.Bitmap`，cover、圆角跟头像）、首字母、没有名字时人像图标、fallback_icon、soft / solid × 六种色调、字号档位、圆角；加载、失败由调用方管（没有位图就是后备内容）。AvatarGroup（同一文件 `avatar.group`）：`next()` 问这一个建不建、超过 max 的折叠成“+N”（total 算 N、读屏“还有 N 人”）、第二个起往前叠 0.5em、一圈页面底色（内核 look.halo）。Indicator（`kit/base/indicator.zig`）：计数 / 圆点、max 显示“99+”、show_zero、四个角（内核 raw.translate_pct 让中心对准角）、circular 收进 14.6%（raw.margin_pct）、读屏念完整的 label；未做从右到左。UserButton（`kit/display/user_button.zig`）：胶囊 / 带说明占满一行 / compact，返回值传给 `g.menu`；未做波纹。文档站页四节（差 4.37%，照片、头像组、角标、用户按钮的尺寸位置同对面） |
| [x] | Kbd | `base/Kbd.tsx` | 和命令系统共用快捷键格式化 | 对齐：表面底、1px 边框底边 2px（内核边框加了 `width_bottom`，四边不等宽时按 CSS 的方式画）、等宽字体、字号 0.86 倍、最小宽 1.6em（raw）、圆角 sm。未做：和命令系统共用的快捷键格式化（等命令系统） |
| [ ] | Text、Heading、Icon、List | `base/Text.tsx`、`Heading.tsx`、`Icon.tsx`、`List.tsx` | 字号档位、截断、可选中复制 | Text（含 Strong、Small）和 Heading 做完：全部继承上下文、Strong semibold、Small xs、标题按级别 xxxl～sm（新增字号 xxxl 30px）、semibold、紧凑行高、读屏 heading；普通文字叶子单行截断已接入；行数限制、等宽数字 / 字体、标题字距等文字整形。List 做了（`kit/base/list.zig`：`g.list` / `g.orderedList`，项是作用域里的 `item` / `text`）：缩进 1.5em、文字再往里 xs、项间距 xs（gap）、嵌套紧贴上一行；编号是文字“N. ”尾部对着项的起始边、start；圆点同 Chrome 的 disc 画成实心圆（0.36em、离起始边 0.61em、上边 0.6em，对面 14px 时量到直径 5、圆心在起始边前 11），颜色用新加的颜色 token `current`（同 CSS currentColor）；图标代替圆点时不缩进、图标 1em 下移 0.2em（内核加了 raw.margin_top_em）、间距 sm、可逐项换图标和色调；尺寸和对面量到的一致。文档站加了 Text 页（字号与字重、色调、列表、图标代替圆点、链接、标题六节，视口差 7.92%，左列和对面对齐、右列少了“行内语义”一节所以错位）；行内元素做了：`em`（斜体：Segoe UI 有斜体文件就用，中文等没有斜体的画成倾斜 0.25 的合成斜体，在对面量过 Chrome 就是这个倾斜）、`sub` / `sup`（0.75 倍字号、基线下移 0.25em / 上移 0.5em、不撑高行）、`del`（划线、次要色）、`ins`（浅绿底）、`strike`、`mark`（新加颜色 token highlight）、`abbr`（点状下划线、帮助光标、能聚焦、全称在 Tooltip 里和读屏描述里）、`blockquote`（起始边竖线、出处一行）；内核配套加了 text.italic、raw.baseline_shift_em、装饰线 dotted、光标 help。Text 页加了“行内语义”一节（和对面逐项对过外观，整页视口差 7.38%）。Text 的 truncate、line_clamp（多行截断，最后一行末尾省略）、wrap = pretty / balance（同 Chrome：balance 对 2～6 行二分出行数不变的最窄宽度，pretty 在最后一行是一个不能再折的字时收窄）、numeric（tnum；Segoe UI 的数字本来就等宽，量过）、mono 做了，Text 页补了“截断与换行”（和对面同尺寸 639×207，pretty 的折行位置和 balance 的两行同对面）“编号与数字”两节（整页视口差 7.34%）。段落（行内排版）也支持 pretty / balance（规则同上），Paragraph 换行默认 pretty（同对面）。未做：字重 light、标题 anchor、reversed、段落里的多行截断。Icon 做完：对齐 1em 见方、不被挤压、线宽五档（xs 1～xl 3，默认 2）、色调同 TextTone、给 label 是图片否则对读屏隐藏；数据是生成的编译期常量（`kit.lucide`，和 vue-tsx-pro 同版本 1.69.0），描边转填充后走 Slug，任意大小都清楚。桌面差异：不做 flipInRtl（不做从右到左）、数字像素的 size；描线动画 draw 用到再加。Text / Heading / List 未对照。Paragraph 做了：内核的行内排版（layout.inline_flow，见 design/ui.md §5），文字、行内代码、Kbd、Badge 跨片段折行、按基线对齐；prose 用简单标记写段落 |
| [ ] | CodeBlock、Code | `base/CodeBlock.tsx`、`base/Code.tsx` | 只读、可复制；显示日志和着色器报错 | CodeBlock 做了 Zig 语法高亮、复制、flush（`kit/base/code_block.zig`）。Code（行内代码）做了（`kit/base/code.zig`）：等宽、浅底、0.9 倍字号、左右 xs、圆角 sm；在段落里能折行、底色每行一段 |
| [x] | Flex、Grid、AspectRatio | `layout/Flex.tsx`、`Grid.tsx`、`AspectRatio.tsx` | 默认值、子项最小宽度、跨列、固定比例 | Flex 默认横排拉伸，grow 允许宽高缩到 0。Grid 支持固定列数、按宽度换列、均衡末行、跨行和跨列；数字跨度在排版本帧按显式列数封顶，120px 容器的回归覆盖收窄和再放宽。Flex / Grid 可直接标记 list / listitem。AspectRatio 默认 16:9，支持任意数值比例、单个内容铺满、超高内容裁切。桌面预览的 280px 宽对应高 158 / 210 / 280px，实际读屏树为一个列表、三项。网页 Figure 页同三种比例在 185.5px 宽时分别高 104.34 / 139.13 / 185.5px。 |
| [x] | ScrollArea | `layout/ScrollArea.tsx` | 浮层滚动条、滚动位置记忆 | 纵向、横向及双向共用一个视口，支持拖滑块、点轨道、键盘翻页与首尾，三个显隐档位及 `hide_delay_ms`。隐藏轨道不会拦截点击。可选 `rememberedScrollArea` 从调用方的逻辑像素位置恢复，DPI 变化后换算，内容变短时夹紧。文档站的收件箱、图纸、明细表和可收起日志经真实 UIA 验证；日志收起再展开为原来的 65%。1920×1080 视口的收件箱两边均为 637×320，整页亮 / 暗像素差 6.92% / 8.38%。桌面宿主自绘各区滚动条；表格的固定行列另见 Table。 |
| [x] | Separator | `layout/Separator.tsx` | — | 对齐：横 / 竖、一条边框粗的淡边框色（新增 token border_muted、尺寸档 line）、默认装饰性对读屏隐藏 / decorative=false 是 separator（读屏树和 UIA 都加了这个角色）、带文字（小一档、次要色、文字位置 start / center / end） |
| [x] | Splitter、ResizeHandle | `layout/Splitter.tsx`、`ResizeHandle.tsx` | 键盘调整、最小尺寸、折叠 | ResizeHandle 做了（`kit/layout/resize_handle.zig`：拖动、← / → 每次 16、双击回到 default_width、起始边反向、role separator）；Splitter 做了（`kit/layout/splitter.zig`）：两栏是作用域里依次写的 `pane(.start)` / `pane(.end)`，按 size : 100 − size 分（内核加了 raw.grow，同 CSS 的 fr）、各自滚动；拖动、←→ / ↑↓ ±5%、Home / End、双击回到初始比例、夹在 min_size～max_size；collapsible + collapsed（Enter、中间的小按钮、拖动即展开）、collapse_control = external、bordered、上下排列；细线 1px 淡色 / 悬停拖动 3px 深色 / 键盘聚焦 3px 强调色。文档站页三节（差 5.27%）。未做：ResizeHandle 的横线（调高度）、从右到左镜像、触屏扩大命中区 |
| [x] | Alert | `feedback/Alert.tsx` | 语气色、可关闭 | 已做：三种样式 × 六种色调（色表同 Badge）、按色调选图标、loading、live、右侧操作、关闭、字号；文档站页四节和对面几乎一致；Banner（`kit/feedback/banner.zig`）：通栏、内容居中、标题和正文同一段折行、soft / solid × 六种色调、操作区、关闭按钮贴结束边竖直居中不参与居中（有关闭时结束边留 3em，内核加了 raw.padding_right_em）、live；“页面顶部的横幅”一节三条横幅和对面逐个一致（637×37 / 40 / 34 vs 对面 34.5，图标、正文、操作区、关闭按钮的位置差 ≤ 1.5）；Link 加了 tone inherit（实底上跟着文字色）；关闭时先淡出 120 ms（exit 缓动）、淡完才报告 closed，焦点在里面的交给后面（没有就前面）能 Tab 到的元素（`kit/motion/dismiss.zig` 共用；内核加了 `Core.focusAfter`） |
| [~] | Toast | `feedback/Toast.tsx` | 堆叠、悬停暂停、朗读 | 做了（`kit/feedback/toast.zig`）：控制器 `kit.Toaster`（show / success / error / warning / info / loading / update / dismiss、同 key 只留一条、关闭事件队列）+ 显示区域 `g.toaster`（贴视口六个位置、每条是 surface 的 Alert 加阴影、悬停和聚焦暂停、max 排队不计时、剩余时间条、Esc 关闭、进场滑入、离场淡出并收起高度）；一条的尺寸和对面一致（336 × 68）；文档站页四节；F8 跳进通知区域（内核加了 Input.function_key）、关掉焦点所在的一条后交给相邻的、最后一条关掉后回到进来之前的位置、窗口切到后台（失焦或最小化，内核加了 Input.window_active）时暂停；stack 叠成一摞（悬停、聚焦展开）、横向滑动过 35% 关闭；文档站补了“叠成一摞”开关和键盘表；未做：展开收起和弹回的动画 |
| [~] | Progress、Skeleton、Empty、Result | `feedback/Progress.tsx`、`Skeleton.tsx`、`Empty.tsx`、`Result.tsx` | 骨架扫光的规则（vue-tsx-pro `COMPONENTS.md` §4.1） | 已做 Progress（`kit/feedback/progress.zig`：条形 / 环形、确定 / 不确定、标签行、目标线、量表区间（角色 meter）、字号档位；环形是运行时生成的矢量弧）、LoadingOverlay（延迟出现、至少显示一会儿、淡入淡出；未做 blur）、LoadingBar（控制器 `kit.LoadingBar`，按帧时间推进；未做光晕）；Progress 文档站页六节（差 9.43%，主要是说明文字长短不同带来的整体错位；进度条 28 / 5、环形 80、小环 65、遮罩里的指示 18 都同对面）、Empty（操作区是 `e.action()` 开的段，不开就没有这一行）、Result（`kit/feedback/result.zig`：结果页，色调选图标与颜色，status forbidden / not_found / server_error 给出图标、色调、状态码（对读屏隐藏）和语言包的默认文案，显式写的优先；未做图标一笔画出）；Empty 文档站页三节（差 3.54%，结果页、空状态卡片的尺寸同对面）、Skeleton（`kit/feedback/skeleton.zig`：七种形状、`skeletonScope` 包着内容（内容 opacity hidden + 内核 input.inert）、`skeletonText` 多行；扫光是内核 motion.shimmer + 画布的 highlight_band，节奏同对面 2 秒一轮；底色 token skeleton = 正文色 9%；文档站页三节）；进度变化时条宽和环的弧长 0.2 秒标准缓动过去（同对面 transition md），骨架出现时淡入、换回内容时淡入（0.3 秒 enter 缓动，同对面 shimmerStyles.reveal；共用 `kit/motion/tween.zig`） |

### Z9 输入（kit/input）

| 状态 | 组件 | vue-tsx-pro 参考 | 对比重点 | 结论 |
|---|---|---|---|---|
| [~] | TextField、SearchField、Textarea（含字数） | `input/text/TextField.tsx`、`SearchField.tsx`、`Textarea.tsx`、`CharacterCount.tsx` | 部件、输入法组合期间不触发、清除按钮、三种绑定 | 已做 TextField（外壳尺寸和对面一致：314 × 28 / 32 / 36）、SearchField（停手 0.3 秒 / 回车 / 清空才 committed）；编辑由内核 ui/text_edit.zig；Textarea（`kit/input/textarea.zig`）：输入区是行内排版容器 + 可编辑的文字孩子，量高和绘制同一套折行（inline_flow.flowLines），内核记下每个字符边界的 x / y 做点击定位、↑↓、Home / End；rows / max_rows / fixed / clearable / show_count，尺寸和对面一致（rows 2 时文本区 49、外壳 58）；CharacterCount；文档站页五节（视口差 6.67%）；单行文字随光标横向滚动，组合音标、旗帜和连写表情按扩展字素选择、移动、删除；单行和多行都保留失焦前的撤销历史。计数组件提供完整的读屏句子。TextField 加了 password（每个字素一个圆点、读屏也只有圆点、不能复制剪切、双击全选，“显示密码”按钮用按下状态）、show_count、max_length（超出的输不进去），文档站注册表单同对面（密码框 297×32、显示密码按钮 24×24 位置差 0.5、字数 34×20 vs 33.2×19.5）；Textarea 的 fixed 右下角有拖柄，上下拖改高度（同对面 resize: vertical，至少 rows 行）；待补 format、读屏的 IsPassword |
| [~] | NumberField、NumberRangeField | `input/text/NumberField.tsx`、`NumberRangeField.tsx` | 只做原生整数和浮点；拖标签微调、步进、格式、提交时机 | NumberField 做了（`kit/input/number_field.zig`）：值是 `*T` / `*?T`（整数或浮点）；失焦 / 回车提交、夹紧、对齐步长（按步长的小数位取整）；格式 decimals / min_decimals / grouping / percent / scale / unit；全角数字、相对输入；↑↓ / Page / Home / End；步进按钮按住连加（内核角色 spinbutton）；编辑和 TextField 共用 text_field.Editor。NumberRangeField 绑定 `[2]T` 或 `[2]?T`，共用格式、边界、步长和样式，两端独立读写，改值后倒序自动对调。组名继承 Field 标签，必填状态只给起始端。真实 UIA 和网页均验证按万元输入 70 后保存 50 万～70 万，清空一端可表示不限。数值页亮色 / 暗色首屏像素差 6.19% / 7.18%；网页另有 Decimal 和 HTML 提交示例。拖动微调 scrub（自己定的，对面没有；同 Blender / Unity：没在编辑时按住左右拖、每 4px 一个 step、Shift 十倍、松手提交，只点不拖进入编辑）；批量相对输入回调待补 |
| [x] | InlineEdit | `input/text/InlineEdit.tsx` | 场景树里直接重命名 | 做了（`kit/input/inline_edit.zig`）：值是 `*std.ArrayList(u8)`；显示时是按钮（读屏“名称，当前值”、悬停 / 键盘聚焦时出现笔、和输入框同高），点一下 / Enter / F2 开始编辑并全选；单行 Enter、多行 Ctrl+Enter 保存，Esc 取消，失焦保存（submit_on_blur），结束后焦点回到文字；deferred + pending / err 做异步保存（对面 onSave 返回 Promise）。内核加了 Input.ctrl（Ctrl+Enter，Textarea 的 committed）和 Input.rename（F2）。未做：renderValue、输入法组合期间的 Enter。文档站页两节加键盘小节（差 3.99%） |
| [x] | Slider（单值 / 范围） | `input/choice/Slider.tsx` | 刻度、键盘步进、拖动时撤销合并；对照后定要不要把范围合进来 | 值是 `*f32`（单值）或 `*[2]f32`（范围，同对面合在一个组件里）：点轨道跳过去并拖动（范围时拖近的那个，重合时往高处去的拿高的）、两个滑块不交叉、名称加“最小值 / 最大值”、取值范围互相限制、松手 committed、←→ / Page / Home / End、色调（状态色用文字色，同对面 toneFillStyles）、只读 / 不可用；刻度 marks（范围里的点换对比色、文字在下方 / 右侧并留出位置）；竖向（底端最小、轨道 10em）；尺寸和对面一致（轨道 0.375em、滑块 1.25em，有刻度文字的根 639×27 vs 对面 621.5 + 17.5 × 26.3，滑块位置差 ≤ 0.5、刻度文字差 1；竖向七列 x 同对面、滑块 1033 vs 1032.9）；内核加了 raw.padding_y_em、height_pct；文档站页四节同对面（整页视口差 6.93%）；未做：从右到左 |
| [~] | Checkbox（组）、Radio（组）、Switch、ToggleGroup | `input/choice/Checkbox.tsx`、`Radio.tsx`、`Switch.tsx`、`ToggleGroup.tsx` | 三态、漫游焦点、只读 | ToggleGroup 做了（`kit/input/toggle_group.zig`：`option` 单选 / `toggle` 开关、required、竖排、只读、整组一个 Tab 位置跟着焦点走；文档站页三节，差 4.28%；未做滑块动画）。已做 Checkbox、Switch、Radio、复选组 / 单选组（共用配方 choice，尺寸、颜色同对面；部件用 follow_parent 跟着根的悬停和焦点；单选组整组一个 Tab 位置、方向键移动并选中）；写法不同：复选组不管值（每项绑自己的 bool）、单选组绑任意类型的 `*T`、主题里组单独写 choice_group；卡片外观、end；文档站 Checkbox 页六节和对面对照过（方框 15.75、轨道 31.5 × 17.5、项占满整行、end 贴右）；单选组、ToggleGroup 方向键到头绕回（同对面 loop）；开关滑块滑动、单选圆点放大（0.12 秒标准缓动）；开关 loading（滑块里转圈、防闪烁、点击无效、busy）、轨道里的文字或图标（checked_content / checked_icon 等，轨道取较宽的一份）；文档站“开关”一节补上暗色模式的图标和云端同步的 loading，和对面量过（轨道 x 1607、宽 31 对 1606.5 / 31.5，y 472 / 533 / 594 / 655 和对面一致，图标 1611 对 1611，滑块 1623 对 1623.1）；未做：对勾描线动画（要内核的描线进度）、“统一定制”一节（等 Rating） |
| [~] | Select（单选、多选） | `input/select/Select.tsx`、`ListPopover.tsx`、`SelectedTags.tsx` | 搜索、分组、标签折叠、虚拟滚动；不做远程分页 | 多选做了（`g.multiSelect`，值是 `std.ArrayList(T)`）：选项切换不关弹层、已选是可移除的 Tag、Backspace 移除最后一项、max_tag_count 和 responsive_tags（按上一帧宽度收进“+N”，和对面同样放 7 个）；单选（`kit/input/select.zig`）：值是 `*T` / `*?T`、选项 `kit.ListOption(T)`（图标、说明、分组、不可用）；触发框取 text_field 的外壳配方（样式、尺寸、圆角、只读、出错），弹层与它同宽、按视口剩余空间限高、列表滚动；焦点留在触发框（内核 focus_on_press = off），键盘同对面（↓ / Enter / 空格打开、↑↓ Home End Page 移动并滚进视野、按字母选中 / 高亮、Esc / Tab / 点外面关闭）；searchable 搜索框；可清空；读屏角色 combobox；文档站页五节，弹层尺寸和对面一致（314 × 184、离触发框 6）；creatable（字符串值，末尾“新建“…””，返回值 created）；远程加载（search_text + filter = false + loading 骨架行，返回值 search_changed / opened，已选的不在结果里还显示记下的文字）；作用域写法 selectScope / multiSelectScope 自定义触发框内容（value()，同 renderValue）和选项内容（next() 的行）；“多选的标签”补了工单标签（三个多选框 639×32、行距 87 / 86 对 86.5），新增“异步加载与自定义显示”，负责人选项带头像（选项 305×37、头像 30，和对面一致）；分页（返回值 reached_end、loading_more 骨架接在后面，文档站“远程搜索与分页”一节）；虚拟滚动（一千个选项只建可见的几行，同 Listbox）；标签点 × 先淡出再移除（Tag 本身做的）；不做：拼音匹配（用户 2026-12-03 定） |
| [x] | Combobox、Autocomplete | `input/select/Combobox.tsx`、`Autocomplete.tsx` | 只做本地搜索；高亮移动时焦点留在输入框 | Combobox 做了（`kit/input/combobox.zig`）：外壳和输入区同 TextField（共用 Editor，↑↓ 不交给文字）、弹层同 Select、列表是嵌入的 Listbox；打字打开并过滤（文字或说明包含）、高亮第一项，↓↑ 打开，↑↓ PageUp/Down 移动，Enter 选中填字，Esc 关闭 / 关着时清空，展开按钮开关（焦点留在输入框）；失焦时不是选项的文字恢复、allow_custom_value 时保留文字值为 null；调用方改值时文字跟着变；filter = false + text_changed 做远程搜索（防抖由调用方做）、loading 骨架、show_toggle。内核顺手改：带编辑标记的节点自己处理 Enter。hide_empty（没有可选的项也不在加载时不弹，这时 Esc 直接清空）。Autocomplete 做了（`g.autocomplete`，同一个文件）：值就是输入框里的文字（`*std.ArrayList(u8)`），建在 Combobox 上（allow_custom_value、无展开按钮、hide_empty），建议是 `ListOption(T)` 或字符串切片，changed 是文字改了；文档站页三节加键盘小节（差 4.81%）。未做：输入法组合期间不过滤、忽略重音、自定义匹配函数、表单提交（name）、结果数播报。Combobox 文档站页三节加键盘小节（差 5.12%） |
| [x] | Listbox | `input/select/Listbox.tsx` | 单选、多选、虚拟化 | 做了（`kit/input/listbox.zig`，选项模型在 `input/options.zig`，Select 共用）：`g.listbox`（*T / *?T）和 `g.multiListbox`（ArrayList）；分组、图标、说明、不可用；单选再点已选的取消、required 时不取消；键盘 ↑↓ Home End PageUp/Down、按字母跳转、Enter / 空格，高亮项滚进视野、指针动了按悬停改高亮；一行一项时虚拟滚动（按上一帧的选项行高和分组标题高）；网格（min_item_em / columns，空列保留 auto-fill，←→ 前后、↑↓ 跨一行，已选描品牌色）；加载中骨架（防闪烁）、`emptySlot` 自定义空状态、迭代器里自定义行内容、`end()` 返回 changed 和 picked（onPick）。Select 的下拉列表是嵌入的 Listbox（主题里改 `listbox` 两处一起变）。未做：网格的虚拟滚动、远程分页末尾的骨架、读屏的位置（拼音匹配用户定不做）。文档站页五节加键盘小节（差 4.89%） |
| [x] | TreeSelect | `input/select/TreeSelect.tsx` | 选资源、选实体引用 | 做了（`kit/input/tree_select.zig`）：`g.treeSelect(T, A, label, items, value, o)`，取数据的命名空间同 Tree；值是 `*?[]const u8` 单选（选中即关、焦点回触发框）、`*KeySet` 多选（父子联动勾选，checked_strategy all / parent / child，标签只列最上层整枝、× 取消整枝、Backspace，标签行和 Select 共用 `TagRow`）；打开时展开已选的上级、焦点进搜索框或树，搜索框 ↓ 进树；本地过滤（Tree 的 filter）或远程（filter = false、opened / text_changed、结果全部展开用 Tree 新加的 expand_all）；同一缓冲区内替换树或后加载子节点会更新勾选；远程结果换掉后保留最近见过的名称和未知 key。搜索框里的 Tab / Shift+Tab 关闭弹层，焦点从触发器的位置继续。文档站页四节加键盘（差 4.91%）。未做：自定义节点内容、表单提交 |
| [x] | ColorPicker、ColorField | `input/color/ColorPicker.tsx`、`ColorField.tsx` | 线性颜色和 sRGB 换算、透明度 | 做了（`kit/input/color.zig`、`color_picker.zig`、`color_field.zig`）：颜色模型 `kit.color`（值是 sRGB 的 0xRRGGBBAA；解析 #hex / rgb() / hsl() / 148 个颜色名、HSV、按 hex / rgb / hsl 写出、WCAG 对比度，公式和写法同 culori）；ColorPicker（色板按下跳过去接着拖、把手方向键与 Shift 10%、HSV 记着灰色时色相不丢、色相 / 不透明度是渐变轨道的 Slider、HEX / RGB / HSL 切换和输入、预设与共用的最近使用）；ColorField（外壳同 TextField、等宽输入、失焦 / Enter 规范成 #hex、写不成标出错、色块弹出取色器、值可以是 `?u32`）。内核加了画布的渐变（sRGB 空间插值）、色相彩虹、棋盘格和对应的 raw 属性。未做：吸管（平台层没有取屏幕像素）、把手内圈暗边、色格悬停放大。文档站两页（ColorPicker 差 5.73%，主要是对面多一个吸管按钮；ColorField 差 3.64%） |
| [x] | FileDrop | `input/media/FileDrop.tsx` | 从资源管理器拖进来（平台层 OLE 拖放） | 真实资源管理器向 CSV 区域拖入一份 CSV 和一份 TXT，接收和拒绝各一份；拖入文件夹保留嵌套相对路径。Enter、空格和 Windows UIA Invoke 都能打开系统选择器，支持单选、多选、选目录及取消，重复选择同一文件有独立批次。区域继承 Field 的名称、说明、必填、出错、只读和不可用状态。可用 `fileDropScope` 写自定义内容。639×112 的接收区与网页等大；逐像素对比（任一通道差大于 40）亮色 3.34%、暗色 3.77%。桌面交付原生路径和类型，文件读取与导入由调用方执行。 |
| [x] | TagsInput | `input/text/TagsInput.tsx` | 资源标签 | 做了（`kit/input/tags_input.zig`）：值是 `kit.TagList`（组件复制、释放文字）；回车、分隔符（默认中英文逗号分号）加标签、粘贴按分隔符和换行拆开、重复的不加、max、空着时退格删最后一个、标签的移除按钮在 Tab 顺序里、失焦加入（accept_on_blur）、清空；建议（ListOption 或字符串）边输入边过滤、↓ 打开、回车加入或去掉高亮项（已选打勾）、allow_custom_value = false 时只能从建议里选；异步建议用 input_text + filter = false + loading。内核顺手改：可编辑的空文字占一行高。未做：标签增删的平移动画、表单提交、自定义过滤和建议内容。文档站页三节加键盘小节（差 5.68%） |

### Z9 浮层、导航、命令（kit/overlay）

| 状态 | 组件 | vue-tsx-pro 参考 | 对比重点 | 结论 |
|---|---|---|---|---|
| [~] | Menu、SubMenu、ContextMenu | `overlay/Menu.tsx`、`ContextMenu.tsx` | 显示快捷键、首字母跳转、子菜单展开收起 | 已做 Menu：普通 / 复选 / 单选项、分隔线、分组标题、危险项、快捷键提示；↓↑ 打开并聚焦第一 / 最后一项、到头绕回、Esc / 点外面 / Tab 关闭；尺寸和对面一致（面板 168 × 202、项 159 × 32、带说明的项 47.5、分组标题 26）；子菜单 `m.sub`（悬停 0.1 秒开、移到别的项 0.25 秒后关、→ / ← / Esc）、菜单项说明、右键菜单 `g.contextMenu`（内核右键 / Shift+F10 / 菜单键输入、浮层贴点放）；子菜单安全三角（按离开点和子菜单近边插值，最多宽限 0.4 秒）、Home / End、名称前缀定位（重复字符轮换）、限高滚动（placement.fitHeight）、链接项 `m.linkItem`（同对面 MenuLinkItem：交给系统打开地址，浏览器地址右端外链图标、读屏补“在浏览器中打开”）；文档站页六节同对面（补了“账户菜单：链接项”：UserButton 110×40 → 111×40、下方说明同在按钮下 50）；菜单项按下有波纹（同对面 useRipple）；未做：关着时按快捷键执行（等命令系统） |
| [~] | Dialog、AlertDialog | `overlay/Dialog.tsx`、`AlertDialog.tsx`、`ModalCore.tsx` | 焦点循环、关闭后还焦点、内嵌按钮是部件 | 已做：遮罩、模态（背后点不到、Tab 只在里面）、焦点进出、Esc / 遮罩 / 关闭 / 取消关闭、confirm + pending、AlertDialog 焦点在取消；按钮是 Button 子组件；关闭按钮负外边距（标题行高 46 同对面）；文档站页三节；模态内核 `dialog.Modal(C)` 和 Drawer 共用；离场动画（关闭后缩回、淡出 120 ms，遮罩一起淡出，这期间不能交互、不再挡背后；内核加了 raw.leave：进场效果反着放）；高度到视口减 2em 为止、内容长时只滚正文（标题、页脚固定）；ask_before_close（同对面 beforeClose：Esc、点遮罩、关闭按钮、取消不直接关，`close_requested` 给出原因，调用方同意就 `close()`；确认不问）；draggable（按住标题栏挪、不超出窗口、每次打开回到正中、关闭按钮照常点；内核加了 move 光标，浮层的 translate 也生效），文档站“可以拖动”一节和对面一致（对话框 720,422 480×236、标题栏 478×46、正文 436×107）；未做：命令式（useDialog / useConfirm） |
| [~] | Drawer | `overlay/Drawer.tsx` | 四边滑入、拖宽度 | `kit/overlay/drawer.zig`：side 四边、宽度档位 / 初始宽度、整块滑入（内核 from_* 进入效果）、正文滚动、靠正文一边拖宽（最窄 48、内容保持 20rem、记住宽度）；文档站页五节（差 6.18%；“命令式”改成从表格一行打开）；离场滑回去（同 Dialog 的离场）；ask_before_close 同 Dialog，文档站“编辑”一节改成同对面的“拖宽度与关闭前确认”（改过没保存时弹“放弃未保存的改动？”）；“详情”一节同对面用 DataTable：正在看的一行高亮（`active`）、点整行打开、编号是链接按钮、状态 / 时限是徽标（`render_cell`）；不做（自己定的）：useDrawer（立即模式里开关就是调用方的一个 bool，从任何地方改它就是“命令式”）；未做：DeadlineBadge 组件（示例里用徽标拼） |
| [x] | Popover | `overlay/Popover.tsx` | 定位、翻转、点外面关闭、焦点进出 | 行为同对面（打开时焦点进第一个可聚焦的、Esc 关闭还焦点、点外面关闭、嵌套按节点树），无头测试覆盖；箭头同对面（0.625em 方块转 45°，只画朝外的边）；没有箭头时面板限高到触发器上下更宽裕的一侧、超出纵向滚动（同对面 fitHeight: !arrow，和菜单共用 placement.fitHeight）。文档站页六节同对面（Popover、Tooltip、自己算位置、HoverCard、位置与箭头、显示的时机）；“自己算位置”用内核的 `ui.floating.computePlacement`，拖动 / 方向键移锚点，锚点、面板、箭头的位置和结果文字和对面逐个一致（(121,61)、(121,106)、(149,102)、“x 120、y 105，落在 bottom 侧”） |
| [x] | HoverCard | `overlay/HoverCard.tsx` | 悬停 / 键盘聚焦打开、可移到卡片上、Tab 进卡片 | 开关时机和 Tooltip 共用 overlay/hover_intent.zig（停 0.7 秒、离开 0.3 秒、同组只开一个）；指针按上一帧矩形、键盘焦点按子树判断在不在卡片里；文档站同对面写在 Popover 页里（“HoverCard”一节和属性表，对面也没有单独的页）；不限高（同对面：HoverCard 不开 fitHeight） |
| [x] | Tooltip | `overlay/Tooltip.tsx` | 延迟、暖启动、按下隐藏、离开留 0.1 秒、不可用仍可聚焦的按钮也显示 | 文档站按钮页「不可用」一节和对面位置、大小一致（349,492 117×26）；Esc 只关最上面的一层（`Core.takeEscape`）；箭头（arrow）；提示文字是触发器的读屏描述（UIA HelpText，同对面 aria-describedby；没显示时也在，和名称相同、不可用时不写） |
| [x] | Popconfirm | `overlay/Popconfirm.tsx` | 删除前确认 | `kit/overlay/popconfirm.zig`：建在 Popover 上、role alertdialog、焦点在取消、返回这一帧的 confirm / cancel（Esc、点外面、取消按钮）；wait + pending 是异步确认（失败保持打开）；色调图标 / no_icon / 位置 / 箭头；弹出层 330×102 同对面；文档站页两节（差 4.95%） |
| [~] | 命令和快捷键、CommandPalette | `utils/dom/hotkeys.ts`、`overlay/CommandPalette.tsx`、`utils/data/history.ts` | 一份命令表给菜单、工具栏、命令面板、MCP 共用 | CommandPalette 做了（`kit/overlay/command_palette.zig`）：`g.commandPalette(&open, items, o)` 返回 picked；模态 Dialog（sm、停在视口 12% 处、标题只给读屏、无关闭按钮）里一行搜索框加嵌入的 Listbox，焦点一直在输入框；打字过滤（文字或说明）并高亮第一项、↑↓ Page 移动跳过不可用、Enter / 点击执行并关闭、每次打开清空；远程搜索（input_text + filter = false + loading）；默认触发按钮画成搜索框（快捷键提示读屏不念）、trigger = false 自己开；快捷键是内核新加的 `Input.hotkeys` / `Core.hotkey`（默认 Ctrl+K）。内核顺手：贴着视口放的浮层尊重外边距。作用域写法 commandPaletteScope：next() 的行里自定义选项内容、emptySlot() 自定义空状态（文档站“任意数据”一节的头像、姓名、邮箱同对面：选项 631×46、y 差 ≤ 0.7、头像 32.5）；窄屏（视口 < 40rem）触发按钮只留放大镜。未做：一份命令表给菜单 / 工具栏共用（Z12 编辑器的命令系统一起设计）。文档站页三节加键盘小节（差 4.92%） |
| [~] | Tabs | `navigation/Tabs.tsx` | 可关闭、溢出滚动、拖动排序 | 已做：line / soft、横排 / 竖排、方向键移动并切换、整组一个 Tab 位置、图标、tabScope；标签尺寸同对面（高 32、间距 md）；文档站页四节（视口差 5.96%）；Home / End、activation manual；可关闭（圆形关闭按钮只给指针用、Delete 关闭、`t.closed` 交调用方移除，关掉当前的选后面的、焦点跟过去；标签按值给 key，前面关掉后 id 不变）、`t.add()` 新建按钮、`t.allMenu()`“全部标签页”菜单（单选项、组标题，选了就切换；按钮位置差 2）；横排时 line 的分隔线画在包着列表和按钮的 bar 上；“多页签”一节和对面一致（整行 1338×32、标签 63 / 138 / 140、关闭按钮 24×24 差 0.5）；reorderable 拖动排序（越过中线换位、拖着的变淡）和 Alt + ←→（内核加了 Input.alt，Alt 按着时方向键不移焦点），`t.moved` 交调用方重排、读屏念新位置；中键关闭（内核加了 Input.middle_clicked，宿主松开中键时给）；横排放不下时列表横向滚动（滚动条藏起来；按上一帧量，放得下时不裁、当前标签的线照样压在分隔线上）、两头的滚动按钮（只给指针用、到头不可用、一次滚八成）、切到或聚焦到滚在外面的标签时滚进来；下划线滑动（切换时列表里临时画一条指示条，按旧、新标签上一帧的位置 0.2 秒标准缓动，滑完交还给标签自己的底边；竖排滑 y 和高；减少动效时不滑）；未做：两头的渐隐遮罩（画布还没有遮罩） |
| [x] | Toolbar | `navigation/Toolbar.tsx` | 方向键漫游；嵌套的 ToggleGroup 并入漫游 | `kit/navigation/toolbar.zig`：`g.toolbar(label, o)` 作用域；整栏一个 Tab 位置（记住上次聚焦的项）、方向键绕回、Home / End；输入框 / 下拉框 / 数字框 / 滑块不参与方向键、单独占 Tab 位置（内核 `ownsArrows`）；里面的 ToggleGroup 并入工具栏（`InToolbar` 上下文）；横排 / 竖排、plain / surface、四边停靠（四边 4px、朝里的边分隔线、不折行）、字号、间距；读屏角色 toolbar（UIA ToolBar）。漫游的 Tab 位置和 ToggleGroup 共用 `rovingStops`。文档站页三节（差 3.73%；主工具栏 637×37、状态栏 29 对面 28.5）；未做：StatusDot 组件、键盘说明表 |
| [x] | Breadcrumb、Steps | `navigation/Breadcrumbs.tsx`、`Steps.tsx` | 折叠 | `kit/navigation/breadcrumbs.zig`：返回点了哪一级（没有路由）、当前页不是链接、max_items 中间收进菜单、自定义分隔符；`kit/navigation/steps.zig`：四种状态、navigable 点回、横排 / 竖排连接线、读屏状态文字；Link 加 icon；文档站页三节（差 5.00%）；当前位置和当前步骤已分别映射到 Windows UIA 的 `current=location`、`current=step`；圆圈换色过渡待补 |
| [~] | NavList、NavSection、NavItem（文档站要用） | `navigation/NavList.tsx` | 当前页、分组、紧凑 | 当前页由调用方指定。紧凑项支持图标、右侧提示、完整读屏名称与计数；无图标项保留文字。展开项支持计数和自定义尾部，单行省略保留字素簇。当前链接变化时仅调整最近的导航滚动区。932px 视口、200% 下，常规文档小节两端均为 448×868 物理像素，紧凑计数小节均为 94×193；明暗截图已复核。NavGroup 做了（`g.navGroup`）：标题行同链接行、箭头展开时转 90°、子列表缩进 lg、高度过渡（Collapsible），组上的 current 变成 true 时自动展开；紧凑时只剩图标（含当前页时高亮），悬停、聚焦时右边弹出卡片（标题加完整的项，最小 12em）。文档站加“后台导航”一节、窄侧栏加审批分组：各行从“概览”起的偏移 35 / 71 / 106 / 142 / 177 / 213 对 35.5 / 71 / 106.5 / 142 / 177.5 / 212.8，子项 x 321、宽 210 一致，计数徽标差 < 1。尚待小节标题字距（内核文字还没有 letter spacing）；对面的 NavMenu、TableOfContents、NavBar 这边还没有。 |
| [x] | TableOfContents、Pager（文档站要用） | `navigation/TableOfContents.tsx`、`Pager.tsx` | 滚动时高亮当前节、点标题、按顺序翻篇 | 目录按标题级别缩进，跟随正文滚动。页尾使用 Pager，按同一份侧栏顺序取相邻文章；卡片可用鼠标或 Enter 打开，窄屏上下排，首尾只建一侧。换页回到正文起点并聚焦新标题。932px 视口中实测两端翻页栏均为 890×67，桌面单卡 440×67；网页翻篇焦点已用三种浏览器验证。 |
| [x] | ZoomControls | `navigation/ZoomControls.tsx` | 视口、节点图、时间轴共用 | 返回缩小、放大、复原比例或适应视图动作，调用方持有变换。可隐藏比例、替换读屏标签、设置上下限；工具栏一个 Tab 位置，方向键在可用动作间移动。预览支持拖动、以指针或手势中心缩放、双击和键盘。1920×1080 亮色整页差 4.26%、暗色 5.11%；预览和按钮的 724×259 区域亮色差 1.76%。 |
| [x] | TitleBar（桌面专有） | `patterns/AppShell.tsx` 的品牌与操作区布局；窗口行为对照 Windows 11 | 拖动区、最大化按钮的命中测试 | 标题与空白可拖动、双击最大化，右键系统菜单可执行窗口命令。自定义操作、页内预览和遮挡浮层各自接收输入。最小化、最大化／还原、关闭支持鼠标、键盘和 Windows UIA；固定尺寸时禁用最大化。200% 缩放下实测标题栏高 59 物理像素，系统贴靠面板在最大化按钮下弹出并随移开收回。明暗真窗口和键盘焦点截图已复核。 |

### Z10 数据（kit/data）

| 状态 | 组件 | vue-tsx-pro 参考 | 对比重点 | 结论 |
|---|---|---|---|---|
| [x] | VirtualList | `display/list/VirtualList.tsx`、`utils/dom/virtualizer.ts` | 行高不等、滚动到指定项、记住滚动位置 | 定长和按实际尺寸测量，支持纵横向、按下标 / 稳定键 / 像素定位、键盘翻页和首尾。变高模式在前插、重新测量、DPI 变化和重新挂载后保留可见键与行内偏移；键重复时保留旧数据，空列表为 group。UIA 序号包括未构建的行。十万行变高日志的 200 帧中位数为构建加排版 0.032ms，稳定帧 0 次堆分配。1920×1080 亮 / 暗整页差 6.02% / 8.20%，联系人卡片 639×399 亮色区域差 3.16%。桌面日志演示前插锚定；网页的 InfiniteList 单独列为排除项。 |
| [~] | Tree | `display/list/Tree.tsx` | 虚拟滚动、按需加载子节点、多选、过滤、拖放、键盘、十万节点 | 做了（`kit/data/tree.zig`）：取数据的函数放在编译期命名空间（key / label / children，可选 icon / hasChildren / disabled），状态在调用方的 `TreeState`（按 key 的 KeySet）；单选 / 多选、父子联动的勾选与半选、check_strictly、按需加载（`t.load` 报告、加载中转圈）、不可用、过滤（上级展开、匹配的加粗、清空回到原来的展开）、自定义行内容（迭代器里的行作用域）、缩进、骨架和空状态；键盘 ↑↓←→ Home End PageUp/Down Enter 空格、打字跳转、当前项滚进视野；虚拟滚动按上一帧的行高和视口只建可见范围前后 3 行（2000 个节点的测试里不到 30 行）。双击行或 Enter 通过 `t.activated` 报告打开的可用节点，单击照常选择。点击、展开在下一帧生效。移动节点（reorderable，同对面 onMove）：拖动（4px 阈值、拖着的变淡、上 / 下四分之一放前后画落点线、中间放进去描品牌色圈、自己和子孙里不放、边缘自动滚动、停 0.6 秒展开收起的节点）和 Alt + 方向键，`t.moved` 报告 key 与目标、读屏念“X 移到 Y 下第 N 位”，可选的 canDrop 拦落点，`kit.tree.moveNode` 生成新数据（只复制改动路径）；文档站“搜索与拖动”一节和键盘表补齐（落点线从 x 353 起、压在两行之间，同对面 depth × indent + 1.75em）。未做：从右到左（拼音匹配用户定不做）。UIA 提供真实层级及过滤后同级序号与总数；在窗口中读取文件树前七项，与浏览器的 aria-level / posinset / setsize 逐项一致。文档站页四节加键盘小节（1920×1080，通道容差 40，亮色整页差 5.66%、暗色 6.65%；亮色文件树卡片 639×313 的区域差 2.11%，剩余差异集中在边缘像素和文字） |
| [x] | Sortable | `display/list/Sortable.tsx`、`utils/dom/sortable.ts` | 跨列表拖放、Esc 取消 | 单列表就地重排；分组 `g.sortableGroup` 借只读切片，放下时返回一次 `SortableMove`（key、源组和下标、目标组和移除源项后的插入下标），调用方校验并写回两边。已验横竖排、空列、禁用、拒绝 / 延迟接受、焦点交接、边缘自动滚动、单列表 120ms 换位动画、减少动效和读屏播报。跨列用插入线预览。桌面文档站另有受控看板示例，1920×1080 亮色整页差 3.90%、暗色 5.25%。 |
| [x] | ItemList | `display/list/ItemList.tsx` | 整条可点、已选、结束边的操作照常可点 | 做了（`kit/display/item_list.zig`）：`g.itemList` 作用域里 `list.item(title, .{ description, align, action, selected, disabled, title_link })`，起始边 `start()`、说明下面的内容 `body()`、结束边 `trailing()` 是依次打开的段，`end()` 报 clicked；divided（除第一条外上面一条淡线）、hoverable、density、inset（可点、悬停时默认 sm）、整条是链接 / 按钮（整条一个可聚焦节点、焦点环画在整条上、结束边的按钮照常可点）、选中色、不可用、align start；内核加了角色 list / listitem（UIA List / ListItem）。文档站页三节（差 5.60%；时限标记是写好文字的 Badge，DeadlineBadge 还没做） |
| [x] | Collapsible、Accordion | `display/disclosure/Collapsible.tsx`、`Accordion.tsx` | — | `kit/display/collapsible.zig`：`collapse` 内容区高度 0.2 秒过渡（过程中限高裁剪、收起中 inert）、`collapsible(trigger, &open)` 触发器在外；`kit/display/accordion.zig`：`item` 单开（?T，collapsible）/ `toggle` 多开（bool）、heading 里的按钮、↑↓ Home End、箭头展开翻转（内核 look.rotate）、图标和计数、不可用半透明；文档站页三节（差 3.67%） |
| [~] | Card、Descriptions、Stat | `display/Card.tsx`、`display/data/Descriptions.tsx`、`Stat.tsx` | — | Card 做了（`kit/display/card.zig`）：页头 / 正文 / 页脚三段、分隔线 border_muted、页脚靠结束边横排、正文撑开；surface / outline / elevated / ghost，内边距、圆角默认 lg，padding none 时页头页脚留 sm / md；各段可传部件属性（同 propsHeader / propsFooter）。写法不同：各段按顺序开（`c.header(.{})` …），title 是页头只有一行文字的简写（正文字重，同对面 header 传字符串；extra 里的链接悬停才有下划线），不开各段时内容直接放在卡片里。extra（`.extra = true` 后开 `c.extra()`，和标题一行两端对齐）、loading（正文换骨架、内容收进 0 高的裁剪层、a11y.busy、防闪）；文档站页五节（差约 7%）。未做：effect（要径向渐变、遮罩、三维变换）。Descriptions 做了（`kit/display/descriptions.zig`：`text` / `item` 两种项、columns 分栏（0 是按宽度自己定）、span 封顶、窄于 32em 排一列、arrange horizontal / vertical / inline、bordered 表格样式（内核 Sides.top_left）、copyable / copy_text、字号档位；带边框的列表 639×72、标签格 112×35 同对面；文档站页三节，差 4.85%）。Stat 做了（`kit/display/stat.zig`：指标名 / 图标 / 变化量一行、数值和单位、说明、body / footer 段；变化量按正负着色带箭头、invert_change、change_absolute；loading 骨架；`statGroup` 竖线分隔；数值滚动用 `kit/display/animated_number.zig`（标准缓动 0.3 秒、中间帧按终值小数位取整、读屏只读终值、trend、前后缀）；文档站页六节，差 6.60%）；出现过骨架之后 Card 的正文、Stat 的数值和变化量换回时淡入（同对面 reveal） |
| [x] | Timeline | `display/list/Timeline.tsx` | 审批流转、操作记录 | `kit/display/timeline.zig`：项按显示顺序写（add / item，内容作用域里接着放、`details()` 点开才建）；圆点 / 图标节点和色调、连接线（最后一项没有）、操作人（首字母头像）和时间、pending、newest_first、max_visible 收起旧项、alternate 左右交替（窄于 32em 排回一侧）、字号档位；文档站页四节（差 5.73%）；未做：收起那段的虚线、图片头像 |
| [x] | Image | `display/media/Image.tsx` | 加载占位不跳动、失败重试；不做图集、Lightbox、动图 | 宿主提供加载状态和 RGBA 位图。五种 fit 复用同一贴图，支持圆角、扫光、减少动效、替代文本和装饰图。失败保留图名，重试按钮支持键盘；实际 PNG 解码成功、等待、解码失败以及重试恢复均保持 180×135。文档站的图纸缩略图取自网页示例的六张 SVG，预先导出为 360×240 PNG。Image 和 ScrollArea 复用相同素材。 |
| [~] | DataTable、Table、ColumnTable | `table/DataTable.tsx`、`DataTableView.tsx`、`Table.tsx`、`ColumnTable.tsx` | 列宽、排序、筛选、单元格编辑、虚拟滚动，grid 与 table 语义 | 静态 Table 已有按内容分列和三档密度。DataTable 使用内核真实滚动，按定长可见区和两侧占位构建行，列头与表体共用尺寸。鼠标或键盘切换升序、降序和原顺序；数字、同地址文字缓冲变化时排序会更新，相同值保留原序。调用方给 `data_version` 时可跳过扫描。1 万行静态版本排序表在 ReleaseFast 下稳定帧构建加排版 0.049ms，0 次堆分配。`editableDataTable(Row, .id, …)` 返回带行键和字段类型的新值；调用方校验并写回。F2、双击或直接打字进入编辑，Enter / Tab 提交，Esc 取消，排序仍按原行键提交。 Windows UIA 已实测区分 Table / DataGrid，Invoke / SetValue 可完成提交，业务拒绝后显示原值。列筛选支持自动去重选项、自定义名称、关键字和自定义匹配；同列取并集，跨列取交集，结果按原行键提交编辑。有数据版本的一万行筛选排序表在本机两轮的构建加排版中位数分别为 0.082ms、0.071ms，稳定帧 0 次堆分配。Windows UIA 已验证勾选两项、活动名称和清除后恢复全部数据。列宽可按字段保存；拖动或左右键调宽，双击恢复。两倍缩放下已验证最小 / 最大值与窄屏横向滚动时表头和表体对齐。ColumnTable 与 DataTable 共用列定义，支持逐层合并相邻同值、单格跨行跨列、自定义内容、按整数精确合计以及相同的列格式。询价示例的供应商跨 3 行、品类跨 2 行、工艺说明跨 2 列，合计 ¥43,400.00，与网页一致。普通 Table 支持题注、行标题、交替底色、窄屏键盘横向滚动。双向视口优先纵向翻页；不折行的数量格保留内容宽度与左右内边距。原生静态表格滚动时固定表头及行号仍待实现。1920×1080 的 Table 文档页逐图复核，亮色整页差 7.03%，暗色 8.25%。静态 Table / ColumnTable 的列宽同对面的 table-layout: auto（内核网格加了 `tracks = .table`：宽度在各列最窄和内容宽之间时按（内容宽 − 最窄）的比例长，都放开后按内容宽的比例分富余；以前是 CSS 网格的平分），Table 页前三张表和对面一致：定价表 236 / 105 / 185 / 111（对面 235.3 / 105.2 / 185.4 / 111.1）、报价表 314 / 69 / 121 / 133（311.6 / 68.8 / 120.7 / 135.9）、询价 ColumnTable 173 / 141 / 204 / 110 / 234 / 258 / 232（173 / 141.5 / 204.5 / 110.1 / 230.5 / 259.5 / 232.9）。Windows UIA 已实测静态 Table / ColumnTable 的 Grid、GridItem、Table、TableItem，按合并区域内任意坐标均可取得同一格，能读取所属表、行列标题和跨度。报价明细合计标题跨三列。虚拟 DataTable 的 Grid 模式包含表头。Windows 客户端按坐标往返读取万行订单、降序后读取末行、筛选后按新边界取格，实测在当前文档视口内保持 71～81 个行和单元格元素。通过 GridItem 获取的数量格可编辑并提交。万行表 ReleaseFast 稳定帧构建加排版 0.061 ms，稳定堆分配为零。文档页按真实类型生成 DataTable、Column 属性表，并说明稳定行键和事件值的生命周期。万行订单支持按订单号或客户搜索，可与列筛选叠加。1920×1080 整页对照亮色差 6.84%、暗色差 8.92%；桌面演示采用四列订单与受控编辑。表体目前按固定行高虚拟化，第 1 节的变高行基础能力尚未接入 DataTable。当前行 `active`（同对面 activeKey + onRowClick：主从视图里正在看的一行品牌色浅底、起始边 3px 竖线、读屏 current，点一行设成当前行，按 rows 的下标认、排序筛选后不变）。行色调 `row_tone`（info / success / warning / danger 整行浅色底、悬停深一档，同对面 rowTone）；自定义单元格 `render_cell`（同 ColumnTable：格子变成按列对齐的横排容器，读屏名称、排序、筛选仍用显示文字）；行类型里可以有结构、切片这类字段（显示为空、不参与排序筛选，以前是编译错）。Drawer “详情”一节改用 DataTable（当前行、链接编号、状态 / 时限徽标），行 1352×32 对对面 32.3。格子样式改成和静态 Table、对面 tablePartStyles 同一套（表头浅底 / 次要色 / sm / medium / 左右 md / 下边框，单元格左右 md / 下边淡线 / 等宽数字），加 `density`（紧凑 / 标准 / 宽松：表头上下内边距 xs / sm / md，默认行高 27 / 36 / 43，紧凑时字号 sm），筛选按钮上下负 0.25em 不撑高表头；表头高紧凑 27（对面 27）、标准 34（对面 33.5）。DataTable 没写宽度的列是“最小宽 + 平分富余”，和对面 flexColumnWidth（table-layout: fixed）一致。 |
| [ ] | PropertyGrid、Property | `form/PropertyGrid.tsx`、`form/property-types.ts` | 发出"路径 + 值"修改；多选时"多个值"、向量、列表、几种之一、可扩展编辑器、可选字段设回默认值时去掉、Begin / Update / Commit 三段 | |
| [ ] | JsonViewer（按需） | `display/data/JsonViewer.tsx` | 调试时看数据 | |

### Z11 图表（kit/charts）和编辑器专用（kit/editor）

| 状态 | 组件 | vue-tsx-pro 参考 | 对比重点 | 结论 |
|---|---|---|---|---|
| [ ] | XyChart（折线、面积、柱、组合合成一个，系列分种类） | `charts/XYChart.tsx`、`LineChart.tsx`、`AreaChart.tsx`、`BarChart.tsx`、`ComboChart.tsx`、`plot.tsx`、`marks.tsx`、`frame.tsx` | 一个文件讲完一张图、共用 plot / marks；帧时间柱子 + 预算线 | |
| [~] | Sparkline、ProportionBar | `display/data/Sparkline.tsx`、`ProportionBar.tsx` | 显存、内存预算条 | ProportionBar 已验收。状态色或自定义 RGBA、两档粗细、可隐藏和换行的图例、按段定制数量和附注，零值留在摘要和图例。932px 视口下工单条为 846×12，三段原生宽 329/53/460，网页为 328.91/52.63/460.47，间距均为 2。明暗截图已对照。Windows UIA 实测预算设为零、图例切换及更新后的图片名称。Sparkline 的折线、面积、柱和缺值断点待实现。 |
| [ ] | TimelineChart | `charts/TimelineChart.tsx` | 一帧里各阶段的耗时 | |
| [ ] | FlameChart | 没有对应 | CPU / GPU 分段计时 | |
| [ ] | HistogramChart（按需） | `charts/HistogramChart.tsx` | 帧时间分布 | |
| [ ] | GradientField、CurveField | `input/color/GradientField.tsx`、`input/CurveField.tsx` | 材质、粒子、动画曲线；拖动时撤销合并 | |
| [ ] | TrackTimeline | `input/TrackTimeline.tsx` | 关键帧、片段、标记、播放头、按帧吸附；曲线编辑区 | |
| [ ] | AppShell（文档站和工具类应用的整窗骨架） | `patterns/AppShell.tsx` | 顶栏、两侧栏、响应式 | 做了（`kit/layout/app_shell.zig`）：顶栏 3rem、侧栏 16rem、右栏 14rem，品牌格和侧栏同宽、竖线接到顶，64rem / 80rem 以下不显示左 / 右栏；内核配套加了页面级尺寸（rem，随范围换基准）、单边边框、视口断点、地标角色。桌面差异：整窗是外壳、各区自己滚动。未做：窄屏抽屉、收起成图标栏、全屏按钮、页脚 |
| [ ] | Workbench（停靠工具窗口） | `patterns/Workbench.tsx` | 左右各两处、下边一处；竖条按钮；挪动、浮动、停靠；布局持久化；主内容不重建 | |
| [ ] | Viewport（视口宿主） | 没有对应 | 渲染图输出的纹理 + 输入转发 + 指针锁定 | |
| [ ] | Diagram（节点图） | `diagram/Diagram.tsx`、`DiagramNode.tsx`、`DiagramPortNode.tsx`、`DiagramMinimap.tsx`、`DiagramControls.tsx` | 端口连线、框选、缩放平移、小地图 | |
| [ ] | LogView | 没有对应 | 十万行虚拟化文本、按级别过滤、可选中复制 | |
| [ ] | AssetGrid | 没有对应 | 缩略图网格虚拟化、异步加载占位 | |
| [ ] | CodeEditor（轻量，放最后） | `code-editor/CodeEditor.tsx` | 先只读加语法高亮 | |

## 4. 不做

沿用 overhaul-plan 的"删 / 挪"：Figure、Rating、Transfer、日历和整个日期模块（时间轴用时间码）、Pagination、Stepper、
FieldCompare、InfiniteList、Lightbox、ImageGroup、Donut / Funnel / Gauge、图表 CSV 导出；
AnchorNav 和 CodePreview 只在文档站里用，不是公开组件。
vue-tsx-pro 1.0 之后新加的、编辑器用不上的（Banner、Marquee、Tour、three/ 背景特效、表单页模式、日期……）也不做，用到时再加进上面的表。
原来列在这里、后来为了文档站和 vue-tsx-pro 逐页对齐做了的（用户 2026-12-01 定：文档站像素对齐）：Avatar（含 AvatarGroup、Indicator、UserButton）、Timeline、AnimatedNumber、StatGroup、LoadingOverlay、ItemList（分栏的主从视图和编辑器的资源列表要用，不再并进 Listbox）。
