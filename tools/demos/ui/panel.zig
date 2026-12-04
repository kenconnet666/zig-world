//! 桌面文档站的界面（单独的模块 `panel`）：AppShell 外壳（顶栏、左边按分组的 NavList、正文），正文是当前页（pages/ 里每页一个文件夹：x/root.zig 加各个示例；没有示例的页是 x.zig）。
//! 用户 2026-12-01 定：和 vue-tsx-pro 的文档站一样，只用组件库的组件搭，不自己画基础组件和样式；两边同尺寸比到像素级（`zw ui diff`），
//! 有理由的不同记下来。
//!
//! 故意不同的（用户 2026-12-01 定：这是介绍 Zig 组件、Zig 源码的文档站）：
//! - 站名是 zig-world；导航只列 Zig 这边做了的组件（分组和 vue-tsx-pro 同名），没有指南、演练场这些页；
//! - 导入语句、示例的源码、属性表都是 Zig 的（`g.button(...)`、`Own` + `docs` 生成的表），内容和长度自然和对面不同；
//! - 顶栏里没有 easy-query-ts 链接和 GitHub 按钮（对面站点自己的外链）。
//!
//! 顶栏同对面：搜索是 CommandPalette（Ctrl+K，列出各页），主题切换是 ThemeSwitcher（宿主给 `Ctx.theme` 时）；
//! 没有对面按示例搜索的那一组、字体切换和演练场按钮。示例框同对面 docs-kit 的 CodePreview：Card（outline、padding none）加源码和收起。
//! 属性表（propsTable）、说明表（textTable）是组件库的静态 Table 拼的，对应对面 docs-kit 的 PropsTable、TextTable。
//!
//! `zig build run-ui-demo -Dhot=true` 时由 plugin.zig 编成 DLL（改了这个模块、组件库的代码，后台增量编译、换库，
//! 状态按字段名搬过去）；不开热重载时直接编进程序。两种方式都走 `update`。`zw ui` 也用这里的页面（无头、截图、对照）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");

const pages = struct {
    const image = @import("pages/image/root.zig");
    const data_table = @import("pages/data_table/root.zig");
    const table = @import("pages/table/root.zig");
    const virtual_list = @import("pages/virtual_list/root.zig");
    const material = @import("pages/material.zig");
    const button = @import("pages/button/root.zig");
    const icon = @import("pages/icon.zig");
    const text = @import("pages/text/root.zig");
    const layout = @import("pages/layout.zig");
    const checkbox = @import("pages/checkbox/root.zig");
    const popover = @import("pages/popover/root.zig");
    const text_field = @import("pages/text_field/root.zig");
    const dialog = @import("pages/dialog/root.zig");
    const tabs = @import("pages/tabs/root.zig");
    const alert = @import("pages/alert/root.zig");
    const slider = @import("pages/slider/root.zig");
    const select = @import("pages/select/root.zig");
    const skeleton = @import("pages/skeleton/root.zig");
    const toast = @import("pages/toast/root.zig");
    const number_field = @import("pages/number_field/root.zig");
    const menu = @import("pages/menu/root.zig");
    const toggle_group = @import("pages/toggle_group/root.zig");
    const toolbar = @import("pages/toolbar/root.zig");
    const zoom_controls = @import("pages/zoom_controls.zig");
    const drawer = @import("pages/drawer/root.zig");
    const popconfirm = @import("pages/popconfirm/root.zig");
    const accordion = @import("pages/accordion/root.zig");
    const descriptions = @import("pages/descriptions/root.zig");
    const property_grid = @import("pages/property_grid/root.zig");
    const stat = @import("pages/stat/root.zig");
    const sparkline = @import("pages/sparkline/root.zig");
    const scroll_area = @import("pages/scroll_area/root.zig");
    const file_drop = @import("pages/file_drop/root.zig");
    const timeline = @import("pages/timeline/root.zig");
    const breadcrumbs = @import("pages/breadcrumbs/root.zig");
    const card = @import("pages/card/root.zig");
    const badge = @import("pages/badge/root.zig");
    const progress = @import("pages/progress/root.zig");
    const empty = @import("pages/empty/root.zig");
    const avatar = @import("pages/avatar/root.zig");
    const tree = @import("pages/tree/root.zig");
    const listbox = @import("pages/listbox/root.zig");
    const combobox = @import("pages/combobox/root.zig");
    const color_field = @import("pages/color_field/root.zig");
    const autocomplete = @import("pages/autocomplete/root.zig");
    const inline_edit = @import("pages/inline_edit/root.zig");
    const tags_input = @import("pages/tags_input/root.zig");
    const splitter = @import("pages/splitter/root.zig");
    const item_list = @import("pages/item_list/root.zig");
    const command_palette = @import("pages/command_palette/root.zig");
    const color_picker = @import("pages/color_picker/root.zig");
    const tree_select = @import("pages/tree_select/root.zig");
    const sortable = @import("pages/sortable/root.zig");
    const deadline_badge = @import("pages/deadline_badge/root.zig");
    const json_viewer = @import("pages/json_viewer/root.zig");
    const log_view = @import("pages/log_view/root.zig");
    const asset_grid = @import("pages/asset_grid/root.zig");
    const viewport = @import("pages/viewport.zig");
    const gradient_field = @import("pages/gradient_field/root.zig");
    const curve_field = @import("pages/curve_field/root.zig");
    const track_timeline = @import("pages/track_timeline/root.zig");
    const workbench = @import("pages/workbench/root.zig");
    const bar_chart = @import("pages/bar_chart/root.zig");
    const line_chart = @import("pages/line_chart/root.zig");
    const area_chart = @import("pages/area_chart/root.zig");
    const combo_chart = @import("pages/combo_chart/root.zig");
    const scatter_chart = @import("pages/scatter_chart/root.zig");
    const diagram = @import("pages/diagram/root.zig");
    const histogram_chart = @import("pages/histogram_chart/root.zig");
    const timeline_chart = @import("pages/timeline_chart/root.zig");
    const flame_chart = @import("pages/flame_chart/root.zig");
    const code_editor = @import("pages/code_editor/root.zig");
    const code = @import("pages/code/root.zig");
};

/// 文档站的页
pub const Page = enum { material, button, text, badge, avatar, image, virtual_list, table, data_table, property_grid, icon, layout, splitter, text_field, inline_edit, number_field, select, tree_select, combobox, autocomplete, tags_input, listbox, color_field, color_picker, checkbox, toggle_group, popover, popconfirm, menu, command_palette, dialog, drawer, tabs, toolbar, zoom_controls, breadcrumbs, alert, progress, skeleton, toast, empty, card, accordion, descriptions, stat, timeline, tree, sortable, item_list, slider, sparkline, scroll_area, file_drop, title_bar, nav_list, deadline_badge, json_viewer, log_view, asset_grid, viewport, gradient_field, curve_field, track_timeline, workbench, bar_chart, line_chart, area_chart, combo_chart, scatter_chart, diagram, histogram_chart, timeline_chart, flame_chart, code_editor, code };

/// vue: vue-tsx-pro 文档站里对应的页（`zw ui diff` 逐像素对照用）
const Info = struct { title: []const u8, group: Group, desc: []const u8, vue: ?[]const u8 = null, max_width: ui.Size = .page_xxl };

/// 每页的标题、分组、一句说明（导航按分组的先后排）
const info = std.enums.EnumArray(Page, Info).init(.{
    .material = .{ .title = "材质面板（演示）", .group = .demo, .desc = "Z6 的验收演示：输入框、按钮组、提示浮层、折叠、属性表、数据表拼成的一块编辑器面板。" },
    .button = .{ .title = "Button 按钮", .group = .base, .desc = "触发一个操作：提交表单、打开对话框、删除一项。只有图标时用 IconButton；几个相关的按钮连成一条用 ButtonGroup。", .vue = "/components/button" },
    .table = .{ .title = "Table 表格", .group = .tables, .desc = "说明、套餐对比和报价明细使用静态表格。ColumnTable 按字段生成列，可合并单元格、设置对齐与格式，并显示合计。", .vue = "/components/table" },
    .property_grid = .{ .title = "PropertyGrid 属性面板", .group = .input, .desc = "按字段描述画一组“名字加编辑器”的行，改了马上交出“路径加值”：编辑器的检查器、设计器的属性栏、调参面板。没有提交和校验，值由使用方存。", .vue = "/components/property-grid" },
    .data_table = .{ .title = "DataTable 数据表格", .group = .tables, .desc = "只读行支持排序与虚拟滚动，可编辑列按稳定行键提交修改。", .vue = "/components/data-table" },
    .virtual_list = .{ .title = "VirtualList 虚拟列表", .group = .display, .desc = "只构建可见范围内的项。联系人、图纸缩略图和运行日志可以按编号跳转，数据重排时按稳定键保留阅读位置。", .vue = "/components/virtual-list" },
    .image = .{ .title = "Image 图片", .group = .display, .desc = "加载、裁切和重试静态图片。图纸缩略图在加载前占好位置，读屏可通过替代文本识别内容。", .vue = "/components/image" },
    .text = .{ .title = "Text 文字与列表", .group = .base, .desc = "正文、链接、标题与列表：字号、字重、色调；Text、Strong、Small、Paragraph、Link、Heading，正文里的 List、OrderedList。", .vue = "/components/text" },
    .icon = .{ .title = "Icon 图标", .group = .base, .desc = "渲染 lucide 格式的矢量图标：默认 1em 见方、跟随所在文字的大小和颜色。加载中的旋转指示用 Spinner。", .vue = "/components/icon" },
    .scroll_area = .{ .title = "ScrollArea 滚动区域", .group = .layout, .desc = "浮层滚动条覆盖在内容上，不占布局空间。视口支持纵向、横向和双向滚动，键盘与 Windows 无障碍客户端都能控制位置。", .vue = "/components/scroll-area" },
    .layout = .{ .title = "Flex 布局与文字", .group = .layout, .desc = "弹性布局、网格与固定比例预览，配合分隔线、滚动区域、标题和正文。", .vue = "/components/flex" },
    .splitter = .{ .title = "Splitter 分栏与宽度调整", .group = .layout, .desc = "两栏并排或上下，中间的分隔条拖动调比例，一侧可以收起：收件箱的列表与预览、主从视图、编辑与预览；只拖宽一个元素用 ResizeHandle。", .vue = "/components/splitter" },
    .text_field = .{ .title = "TextField 文本框", .group = .input, .desc = "单行的 TextField 与搜索框 SearchField：前后图标、固定的前后缀、一键清空；光标、选区和编辑键由界面内核给；放进 Field 自动关联标签、说明与错误。", .vue = "/components/text-field" },
    .nav_list = .{ .title = "NavList 导航菜单", .group = .navigation, .desc = "侧栏里的导航链接、按主题分组的小节、当前页和图标模式。", .vue = "/components/nav-list" },
    .title_bar = .{ .title = "TitleBar 窗口标题栏", .group = .navigation, .desc = "桌面窗口的标题、拖动区域和系统按钮。可在标题和窗口按钮之间放置自己的操作。" },
    .file_drop = .{ .title = "FileDrop 文件选择", .group = .input, .desc = "从资源管理器拖入文件，或用键盘打开系统选择器。按文件类型筛选，目录模式保留相对路径。", .vue = "/components/upload" },
    .inline_edit = .{ .title = "InlineEdit 原地编辑", .group = .input, .desc = "平时是一段文字，点一下就地变成输入框，回车保存、Esc 取消：标题、备注、属性面板里的一个值，不必为改一个字弹出对话框。", .vue = "/components/inline-edit" },
    .checkbox = .{ .title = "Checkbox 复选、单选与开关", .group = .input, .desc = "选择：多选的 Checkbox 与复选组、单选的 Radio 与单选组、立即生效的 Switch。键盘（空格切换、单选组的方向键）和读屏的角色、勾选状态由界面内核给。", .vue = "/components/checkbox" },
    .toggle_group = .{ .title = "ToggleGroup 分段控件", .group = .input, .desc = "一组切换按钮：单选（视图切换、时间范围）或多选（字形）。方向键在组内移动，整组只占一个 Tab 位置。", .vue = "/components/toggle-group" },
    .sortable = .{ .title = "Sortable 拖动排序", .group = .display, .desc = "拖动把手或用键盘改变顺序，数据双向绑定：竖排、横排，拖到边缘自动滚动，换位有动画，读屏播报位置。", .vue = "/components/sortable" },
    .tree_select = .{ .title = "TreeSelect 树形选择", .group = .input, .desc = "触发框同 Select，弹出的是一棵树：组织机构、产品结构、物料分类。单选一个节点，或勾选多个（父子联动），可以搜索。", .vue = "/components/tree-select" },
    .command_palette = .{ .title = "CommandPalette 命令面板", .group = .overlay, .desc = "快捷键或按钮打开的搜索对话框：边输入边过滤，回车执行。站内搜索、后台的“跳转到…”、提及成员都用它。", .vue = "/components/command-palette" },
    .menu = .{ .title = "Menu 菜单", .group = .overlay, .desc = "按钮弹出的一列操作：普通项、复选项、单选组、子菜单；contextMenu 是从指针位置弹出的同一套菜单。", .vue = "/components/menu" },
    .number_field = .{ .title = "NumberField 数字输入框", .group = .input, .desc = "输入数字，方向键与按钮加减，按格式显示；失焦时夹到范围、对齐步长。", .vue = "/components/number-field" },
    .select = .{ .title = "Select 下拉选择", .group = .input, .desc = "点开一列选项选一个，同原生 select 的交互：图标、说明、分组、不可用的项，选项多时可以搜索。外壳与输入框同一套。", .vue = "/components/select" },
    .combobox = .{ .title = "Combobox 输入选择", .group = .input, .desc = "边输入边筛选的下拉框：选项多时先打几个字缩小范围；可以远程搜索，也可以允许输入选项之外的文字。", .vue = "/components/combobox" },
    .autocomplete = .{ .title = "Autocomplete 自动完成", .group = .input, .desc = "带建议的输入框：值就是输入的文字，列表只是建议（邮箱后缀、常用地址、供应商名称），选一项就是把它填进来。", .vue = "/components/autocomplete" },
    .tags_input = .{ .title = "TagsInput 标签输入", .group = .input, .desc = "输入多个值，每个显示成可移除的标签：话题、关键词、收件人；可以带建议列表。", .vue = "/components/tags-input" },
    .listbox = .{ .title = "Listbox 列表框", .group = .input, .desc = "常驻在页面上的选项列表：表格显示哪些列、穿梭框的一侧、设置里的单选。一千个选项也只建看得见的几十个。", .vue = "/components/listbox" },
    .color_field = .{ .title = "ColorField 颜色输入", .group = .input, .desc = "颜色输入：色块点开取色器（ColorPicker），后面可以直接输入颜色值。", .vue = "/components/color-field" },
    .color_picker = .{ .title = "ColorPicker 取色器", .group = .input, .desc = "饱和度与明度的色板、色相与不透明度滑块、吸管、按格式输入、预设与最近使用。平铺在页面上，或放进 ColorField 的弹出层。", .vue = "/components/color-picker" },
    .slider = .{ .title = "Slider 滑块", .group = .input, .desc = "在一个范围里拖动选值：音量、进度、亮度。色调、步长；键盘与读屏同 WAI-ARIA Slider 模式。", .vue = "/components/slider" },
    .toast = .{ .title = "Toast 通知", .group = .feedback, .desc = "操作结果的短暂提示，几秒后自动消失：控制器 Toaster 在哪里都能调，g.toaster 是显示区域；可撤销、同 key 只留一条。", .vue = "/components/toast" },
    .skeleton = .{ .title = "Skeleton 骨架屏", .group = .feedback, .desc = "内容加载时的占位：大致勾出将要出现的布局，一道光带扫过表示内容正在来。", .vue = "/components/skeleton" },
    .empty = .{ .title = "Empty 空状态与结果", .group = .feedback, .desc = "没有内容时的说明（Empty）与操作完成后的整块反馈（Result）：图标、标题、说明、操作居中排列。", .vue = "/components/empty" },
    .alert = .{ .title = "Alert 提示条", .group = .feedback, .desc = "在页面或区块里显示说明、成功、警告和错误。图标随色调变化，可放操作按钮，也可显示加载状态或关闭提示。静态说明默认静默，操作结果可以交给读屏播报。", .vue = "/components/alert" },
    .tabs = .{ .title = "Tabs 标签页", .group = .navigation, .desc = "同一区域里切换几组内容：标签和面板是作用域上的方法。下划线、浅色底两种样式，横排、竖排。", .vue = "/components/tabs" },
    .breadcrumbs = .{ .title = "Breadcrumbs 面包屑与步骤条", .group = .navigation, .desc = "面包屑（Breadcrumbs）表示当前页在层级里的位置；步骤条（Steps）表示多步流程里的位置，已完成的步骤可以点回去。", .vue = "/components/breadcrumbs" },
    .item_list = .{ .title = "ItemList 条目列表", .group = .display, .desc = "界面里的列表：起始边是图标、色点或头像，中间是标题与说明，结束边是标记、数字或操作。待办、通知、收件箱、主从视图左边的列表；整条可以是链接或按钮。正文里的圆点、编号列表见 Text 页。", .vue = "/components/item-list" },
    .tree = .{ .title = "Tree 树", .group = .display, .desc = "可展开的层级列表（文件夹、组织架构、分类）：单选、多选、父子联动的勾选、懒加载子节点，始终虚拟滚动。", .vue = "/components/tree" },
    .timeline = .{ .title = "Timeline 时间线", .group = .display, .desc = "按时间排列的事件：订单进度、操作记录、版本历史、审批流转。每项一个节点（圆点或图标）与标题、操作人、时间、说明，可以左右交替、收起旧的记录。", .vue = "/components/timeline" },
    .sparkline = .{ .title = "Sparkline 小图", .group = .charts, .desc = "嵌在指标卡和工作台里的小图。比例条按各部分的数量分段，用图例说明工单、存储空间和资源预算的构成。", .vue = "/components/sparkline" },
    .stat = .{ .title = "Stat 统计数值", .group = .display, .desc = "指标名、数值与单位、可选的图标与环比变化。仪表盘顶部的一排卡片、详情页的关键指标；数值变化时滚动到新值。", .vue = "/components/stat" },
    .descriptions = .{ .title = "Descriptions 描述列表", .group = .display, .desc = "键值对的详情：订单信息、用户资料。可分栏、可跨列，标签在左或在上，也可以是带边框的表格样式。", .vue = "/components/descriptions" },
    .code = .{ .title = "Code 代码", .group = .base, .desc = "行内代码（Code、文案里的 codeText）与代码块（CodeBlock：标题、行号、高亮行、增删、折叠）。", .vue = "/components/code" },
    .badge = .{ .title = "Badge 标记", .group = .base, .desc = "状态、计数、分类等短文字：Badge 只展示，Tag 可以移除、可以选中，StatusDot 是更轻的色点；状态映射把名字与色调写在一处。", .vue = "/components/badge" },
    .avatar = .{ .title = "Avatar 头像", .group = .display, .desc = "用户、团队的头像：没有图片时显示首字母；头像组叠放并折叠成“+N”；角标（Indicator）标出未读数与在线状态；用户按钮（UserButton）做账号菜单的触发器。", .vue = "/components/avatar" },
    .card = .{ .title = "Card 卡片", .group = .display, .desc = "把一组相关内容放在一块表面上：可选的页头、页脚与正文之间有分隔线，正文可以显示加载骨架。", .vue = "/components/card" },
    .accordion = .{ .title = "Accordion 手风琴", .group = .display, .desc = "一组可展开收起的项：单开（常见问题）或多开（设置分组）。标题是 heading 里的按钮，↑ ↓ 在标题之间移动；单个可展开的区域用 Collapsible。", .vue = "/components/accordion" },
    .popconfirm = .{ .title = "Popconfirm 气泡确认", .group = .overlay, .desc = "在触发按钮旁边问一句再执行：删除一行、撤回、移出成员这类轻量确认，比确认对话框轻。点外面、Esc 等于取消，打开时焦点在“取消”上。", .vue = "/components/popconfirm" },
    .drawer = .{ .title = "Drawer 抽屉", .group = .overlay, .desc = "贴着视口一侧滑入的模态面板：详情、编辑、筛选这类不离开当前页面的流程。内核与 Dialog 相同（焦点、Esc、关闭后焦点回到触发器），左右两侧靠正文的一边可以拖动调宽。", .vue = "/components/drawer" },
    .progress = .{ .title = "Progress 进度与加载", .group = .feedback, .desc = "进度条（Progress）、加载中的旋转指示（Spinner）、盖住一块区域的加载遮罩（LoadingOverlay）与窗口顶部的加载条（LoadingBar）；内容还没来时的占位用 Skeleton。", .vue = "/components/progress" },
    .zoom_controls = .{ .title = "ZoomControls 缩放按钮", .group = .navigation, .desc = "缩小、当前比例、放大、适应：平移缩放的内容（画布、地图、网络图）配一组按钮，键盘与读屏用户不靠滚轮、手势也能缩放。", .vue = "/components/zoom-controls", .max_width = .page_md },
    .toolbar = .{ .title = "Toolbar 工具栏", .group = .navigation, .desc = "一组相关的按钮：整组只占一个 Tab 位置，组内用方向键移动（WAI-ARIA Toolbar 模式），键盘用户不必一个个 Tab 过去。", .vue = "/components/toolbar" },
    .dialog = .{ .title = "Dialog 对话框", .group = .overlay, .desc = "模态面板：居中的 Dialog 与需要确认的 AlertDialog。焦点进出、Esc、遮罩和背景不可操作由界面内核给。", .vue = "/components/dialog" },
    .json_viewer = .{ .title = "JsonViewer JSON 查看器", .group = .display, .desc = "看接口返回、日志、配置、导入的原始数据：展开收起的键值树，值按类型着色，可以搜索，选中一项复制它的值与路径。", .vue = "/components/json-viewer" },
    .bar_chart = .{ .title = "BarChart 柱状图", .group = .charts, .desc = "比较各类目的数值：分组或堆叠，竖向或横向。自己画，颜色、字体、提示框都跟随主题，没有第三方依赖。", .vue = "/components/bar-chart" },
    .line_chart = .{ .title = "LineChart 折线图", .group = .charts, .desc = "看数值随时间的变化趋势：直线、平滑或阶梯，可带数据点。自己画，跟随主题，没有第三方依赖。", .vue = "/components/line-chart" },
    .area_chart = .{ .title = "AreaChart 面积图", .group = .charts, .desc = "折线下面填上颜色：看总量随时间的变化，堆叠时还能看出构成。自己画，跟随主题，没有第三方依赖。", .vue = "/components/area-chart" },
    .combo_chart = .{ .title = "ComboChart 组合图", .group = .charts, .desc = "同一组类目上既有柱又有线（金额与比率、数量与单价）；单位不同的系列画在右侧的第二数值轴上，两条轴的刻度对齐。", .vue = "/components/combo-chart" },
    .scatter_chart = .{ .title = "ScatterChart 散点图", .group = .charts, .desc = "看两个数值之间的关系：每一行一个点，点的大小可以再表示第三个数值（气泡图）。自己画，跟随主题，没有第三方依赖。", .vue = "/components/scatter-chart" },
    .diagram = .{ .title = "Diagram 画布", .group = .charts, .desc = "能平移、缩放的视口里摆放节点与连线：画布负责定位、选择、拖动、键盘与读屏，节点常用 DiagramNode。流程图、组织架构图、关系图都建在它上面。", .vue = "/components/diagram" },
    .flame_chart = .{ .title = "FlameChart 火焰图", .group = .charts, .desc = "一帧里 CPU / GPU 各段计时的嵌套时间条：按泳道分块、按深度一行，滚轮缩放、拖动平移，悬停看耗时与自身耗时。" },
    .timeline_chart = .{ .title = "TimelineChart 时间条图", .group = .charts, .desc = "甘特图式的时间条：每行一个任务，横轴是时间；计划画成浅色轨道、实际画在上面，标出今天与里程碑。", .vue = "/components/timeline-chart" },
    .histogram_chart = .{ .title = "HistogramChart 直方图", .group = .charts, .desc = "一组数值分成等宽的几档，每档一根柱子，高度是落在这一档里的个数：看订单金额、交付天数、响应时间怎么分布。", .vue = "/components/histogram-chart" },
    .workbench = .{ .title = "Workbench 工作台", .group = .patterns, .desc = "IDE 式的整页骨架：中间是主内容，四周停着工具窗口，两侧竖条上的图标显示、收起它们，拖到别的边挪窗口，也能浮动。主内容在开关工具窗口时不重建。", .vue = "/components/workbench" },
    .track_timeline = .{ .title = "TrackTimeline 轨道时间轴", .group = .input, .desc = "剪辑、动画、过场编辑的时间轴：左边轨道名，右边时间尺和每条轨道上的关键帧、片段、标记，一根播放头；拖着定位、改关键帧的时刻，按帧吸附。", .vue = "/components/track-timeline" },
    .code_editor = .{ .title = "CodeEditor 代码编辑器", .group = .input, .desc = "写代码、改配置：行号、语法高亮、当前行底色、撤销重做，外壳同输入框，颜色和字体跟着主题；只建看得见的行。", .vue = "/components/code-editor" },
    .curve_field = .{ .title = "CurveField 曲线", .group = .input, .desc = "拖动关键帧编辑一条曲线：粒子随寿命的变化、缓动、包络。折线、平滑（单调三次）、阶梯三种插值，Curve.evaluate 按同样的规则取值。", .vue = "/components/curve-field" },
    .gradient_field = .{ .title = "GradientField 渐变", .group = .input, .desc = "编辑一条颜色渐变：拖动色标、双击加色标、选中的改颜色（带透明度）和位置。Gradient.sample 取某一点的颜色。", .vue = "/components/gradient-field" },
    .asset_grid = .{ .title = "AssetGrid 资源网格", .group = .display, .desc = "缩略图加名字的方格：材质、贴图、模型这类资源的浏览。上万项只建看得见的行，缩略图没来时是扫光占位；多选、键盘二维移动、双击打开。" },
    .viewport = .{ .title = "Viewport 视口", .group = .display, .desc = "宿主渲染的三维画面放进界面：报告物理像素尺寸、画宿主交回的贴图；按住拖动（可锁定指针）、滚轮和键盘焦点交给相机。" },
    .log_view = .{ .title = "LogView 日志查看器", .group = .display, .desc = "运行日志、构建输出、服务端的日志流：十万行也只建看得见的行，按级别过滤、搜索高亮、按行选中复制，停在底部时跟随最新。" },
    .deadline_badge = .{ .title = "DeadlineBadge 时限标记", .group = .patterns, .desc = "按工作日算还剩几天、今天到期、超时几天，颜色随状态：收件箱、待办、各种有时限的列表。", .vue = "/components/deadline-badge" },
    .popover = .{ .title = "Popover 弹出框", .group = .overlay, .desc = "贴着触发器弹出的非模态浮层：点击打开的 Popover、悬停打开的 HoverCard 与 Tooltip。位置由界面内核算（翻转、贴边、箭头）。", .vue = "/components/popover" },
});

/// 声明顺序就是侧栏顺序，和网页文档的对应组一致。页面只要属于某个组就会出现在侧栏。
const Group = enum {
    base,
    layout,
    display,
    feedback,
    overlay,
    navigation,
    input,
    tables,
    charts,
    patterns,
    demo,

    fn label(group: Group) []const u8 {
        return switch (group) {
            .base => "基础",
            .layout => "布局",
            .display => "展示",
            .feedback => "反馈",
            .overlay => "浮层",
            .navigation => "导航",
            .input => "输入",
            .tables => "表格",
            .charts => "图表",
            .patterns => "页面组合",
            .demo => "演示",
        };
    }
};

/// 文章顺序和侧栏共用分组与页面的声明顺序。
const page_order = blk: {
    @setEvalBranchQuota(16000);
    var order: [std.enums.values(Page).len]Page = undefined;
    var count: usize = 0;
    for (std.enums.values(Group)) |group| {
        for (std.enums.values(Page)) |p| {
            if (info.get(p).group != group) continue;
            order[count] = p;
            count += 1;
        }
    }
    std.debug.assert(count == order.len);
    break :blk order;
};

/// 这一页在 vue-tsx-pro 文档站里的路径（没有对应页时是 null）
pub fn vuePath(p: Page) ?[]const u8 {
    return info.get(p).vue;
}

/// 宿主每帧传进来的上下文（它的形状决定新编的 DLL 能不能换上）
pub const Ctx = struct {
    ui: *kit.Gui,
    /// `--tip`：一直显示提示（截图看浮层用）
    force_tip: bool = false,
    /// `--page <名字>`：一开始显示哪一页
    page: Page = .material,
    borderless: bool = false,
    maximized: bool = false,
    resizable: bool = true,
    chrome_root: ?u32 = null,
    window_action: ?kit.title_bar.Action = null,
    /// 窗口现在是不是全屏（宿主每帧填；无头工具没有窗口，是 null）；外壳要进入 / 退出全屏时填 fullscreen_request，宿主照做
    window_fullscreen: ?bool = null,
    fullscreen_request: ?bool = null,
    /// 宿主持有的主题选择：给了就在顶栏放主题切换，宿主按它换调色板（无头工具不给）
    theme: ?*kit.ThemeChoice = null,

    /// 热重载卸旧插件之前（宿主调）：清掉界面内核里指着插件代码和常量的东西
    pub fn pluginUnloading(c: *Ctx) void {
        c.ui.core.forgetPluginData();
    }
};

/// 文档站自己的命令行参数（宿主逐个问）：`--page <名字>` 一开始显示哪一页，`--tip` 一直显示提示
pub fn parseArg(ctx: *Ctx, args: anytype, i: usize) !bool {
    if (std.mem.eql(u8, args[i], "--tip")) {
        ctx.force_tip = true;
        return true;
    }
    if (std.mem.eql(u8, args[i], "--page") and i + 1 < args.len) {
        ctx.page = std.meta.stringToEnum(Page, args[i + 1]) orelse return error.UnknownPage;
        return true;
    }
    return false;
}

/// 文档站的状态（每个字段都要有默认值：换库时新字段用默认值）
pub const App = struct {
    /// 在导航里选过的页（没选过用 Ctx.page）
    page: ?Page = null,
    shown: ?Page = null,
    material: pages.material.State = .{},
    /// 顶栏的搜索面板开着
    search_open: bool = false,
};

/// 顶栏靠结束边的工具：搜索页面的命令面板（Ctrl+K，默认触发框是带快捷键提示的搜索框）、主题切换（同对面 App.tsx 的 tools）
fn headerTools(g: *kit.Gui, app: *App, ctx: *Ctx) void {
    // 占满顶栏剩下的宽、内容靠结束边（对面是 margin-inline-start: auto）
    const tools = g.flex(.{ .layout = .{ .align_items = .center, .justify = .end, .gap = .md, .grow = .on, .min_width = .none } });
    defer tools.end();
    const all = std.enums.values(Page);
    const items = g.core.arena().alloc(kit.ListOption(Page), all.len) catch @panic("OOM");
    for (all, items) |p, *it| it.* = .{ .value = p, .label = info.get(p).title, .description = info.get(p).desc, .group = info.get(p).group.label() };
    if (g.commandPalette(&app.search_open, items, .{ .label = g.t(.search_placeholder), .placeholder = g.t(.search_placeholder) }).picked) |p| app.page = p;
    if (ctx.theme) |t| _ = g.themeSwitcher(t, .{});
}

pub fn update(app: *App, ctx: *Ctx) void {
    const g = ctx.ui;
    const page = app.page orelse ctx.page;
    const navigated = app.shown != null and app.shown.? != page;
    app.shown = page;
    // 无边框窗口的顶栏是标题栏（自己有最大化等窗口按钮）：不再放全屏按钮
    var shell = g.appShell(if (ctx.borderless) .{ .fullscreenable = false, .parts = &.{
        .header = .{ .layout = .{ .padding = .{ .all = .none, .x = .none, .left = .none }, .gap = .none }, .look = .{ .border = .{ .width = .none } }, .raw = .{ .height_em = 2.25 }, .text = .{ .size = .sm } },
        .header_content = .{ .layout = .{ .height = .fill } },
    } } else .{});
    defer shell.end();
    // 外壳的全屏按钮让窗口全屏；窗口被别处还原了（系统快捷键），外壳也退出
    if (shell.fullscreen_changed) ctx.fullscreen_request = shell.fullscreen else if (ctx.window_fullscreen) |on| if (shell.fullscreen and !on) shell.setFullscreen(false);
    if (ctx.borderless) {
        if (shell.header()) |header| {
            defer header.end();
            const bar = g.key("window").titleBar("zig-world ui", .{ .icon = &kit.lucide.box, .maximized = ctx.maximized, .resizable = ctx.resizable, .layout = .{ .height = .fill } });
            ctx.chrome_root = bar.root.index;
            if (g.iconButton("文档首页", &kit.lucide.house, .{ .size = .sm }).clicked) app.page = .material;
            headerTools(g, app, ctx);
            ctx.window_action = bar.end();
        }
    } else {
        if (shell.brand()) |b| {
            defer b.end();
            if (g.appShellBrand("zig-world", &kit.lucide.box, .{}).clicked) app.page = .material;
        }
        if (shell.header()) |header| {
            defer header.end();
            headerTools(g, app, ctx);
        }
    }
    if (shell.sidebar()) |side| {
        defer side.end();
        const nav = g.navList("文档", .{});
        defer nav.end();
        for (std.enums.values(Group)) |group| {
            const sec = g.key(@backingInt(group)).navSection(group.label(), .{});
            defer sec.end();
            for (std.enums.values(Page)) |p| {
                if (info.get(p).group != group) continue;
                if (g.key(@backingInt(p)).navItem(info.get(p).title, .{ .current = p == page }).clicked) app.page = p;
            }
        }
    }
    var toc: []const kit.table_of_contents.Entry = &.{};
    {
        const main = shell.main();
        defer main.end();
        // 正文里的 2、3 级标题进右栏的本页目录（同对面 App.tsx 的 useHeadings）
        const start = kit.table_of_contents.mark(g);
        // 示例框（暂时是 Card）里的标题是示例内容，不进目录
        defer toc = kit.table_of_contents.collect(g, start, kit.card.Part.component);
        // 正文的上下距：同对面 App.tsx 的 styles.main（上 2.5rem、下 4rem）；外壳的正文已有 xl（21px），这里补上差的
        const page_pad = g.flex(.{ .layout = .{ .direction = .column, .width = .fill }, .raw = .{ .padding_px = .{ 40 - 21, 0, 64 - 21, 0 } } });
        defer page_pad.end();
        // 文章：限宽 96rem 居中（对面 DocPage 的 Container size="xxl"）；字号 15px、行距宽松，头部和正文之间、节与节之间 3rem
        //（对面 DocArticle 的 article：calc(md × 15 / 14)、relaxed、BLOCK_GAP）
        const article = g.key(@backingInt(page)).flex(.{
            .layout = .{ .direction = .column, .width = .fill, .max_width = info.get(page).max_width, .align_self = .center, .min_width = .none },
            .text = .{ .line_height = .relaxed },
            .raw = .{ .gap_px = 48, .font_px = 15 },
        });
        {
            // 头部：一级标题、简介（lg、次要色、限宽 48rem、宽松行距），间距 lg
            const header = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
            defer header.end();
            const heading = g.heading(1, info.get(page).title, .{ .input = .{ .focusable = .on, .tab_stop = .skip } });
            if (navigated) {
                g.core.scrollTo(shell.mainId(), 1, 0);
                g.core.requestFocus(heading.id);
            }
            _ = g.text(info.get(page).desc, .{ .tone = .muted, .size = .lg, .layout = .{ .max_width = .page_md } });
            // 组件页的导入（对面 DocPage 的 imports）：Zig 里组件都在 kit 下，每页都是这一行
            if (info.get(page).vue != null) g.codeBlock("const kit = @import(\"kit\");", .{ .lang = .zig });
        }
        switch (page) {
            .material => pages.material.render(&app.material, g, ctx.force_tip),
            .button => pages.button.render(g),
            .icon => pages.icon.render(g),
            .text => pages.text.render(g),
            .image => pages.image.render(g),
            .data_table => pages.data_table.render(g),
            .table => pages.table.render(g),
            .virtual_list => pages.virtual_list.render(g),
            .checkbox => pages.checkbox.render(g),
            .text_field => pages.text_field.render(g),
            .popover => pages.popover.render(g),
            .dialog => pages.dialog.render(g),
            .tabs => pages.tabs.render(g),
            .alert => pages.alert.render(g),
            .slider => pages.slider.render(g),
            .select => pages.select.render(g),
            .skeleton => pages.skeleton.render(g),
            .toast => pages.toast.render(g),
            .number_field => pages.number_field.render(g),
            .menu => pages.menu.render(g),
            .toggle_group => pages.toggle_group.render(g),
            .toolbar => pages.toolbar.render(g),
            .zoom_controls => pages.zoom_controls.render(g),
            .drawer => pages.drawer.render(g),
            .popconfirm => pages.popconfirm.render(g),
            .accordion => pages.accordion.render(g),
            .descriptions => pages.descriptions.render(g),
            .property_grid => pages.property_grid.render(g),
            .stat => pages.stat.render(g),
            .sparkline => pages.sparkline.render(g),
            .timeline => pages.timeline.render(g),
            .breadcrumbs => pages.breadcrumbs.render(g),
            .card => pages.card.render(g),
            .badge => pages.badge.render(g),
            .deadline_badge => pages.deadline_badge.render(g),
            .json_viewer => pages.json_viewer.render(g),
            .log_view => pages.log_view.render(g),
            .asset_grid => pages.asset_grid.render(g),
            .viewport => pages.viewport.render(g),
            .gradient_field => pages.gradient_field.render(g),
            .curve_field => pages.curve_field.render(g),
            .track_timeline => pages.track_timeline.render(g),
            .workbench => pages.workbench.render(g),
            .bar_chart => pages.bar_chart.render(g),
            .line_chart => pages.line_chart.render(g),
            .area_chart => pages.area_chart.render(g),
            .combo_chart => pages.combo_chart.render(g),
            .scatter_chart => pages.scatter_chart.render(g),
            .diagram => pages.diagram.render(g),
            .histogram_chart => pages.histogram_chart.render(g),
            .timeline_chart => pages.timeline_chart.render(g),
            .flame_chart => pages.flame_chart.render(g),
            .code_editor => pages.code_editor.render(g),
            .code => pages.code.render(g),
            .empty => pages.empty.render(g),
            .avatar => pages.avatar.render(g),
            .tree => pages.tree.render(g),
            .listbox => pages.listbox.render(g),
            .combobox => pages.combobox.render(g),
            .color_field => pages.color_field.render(g),
            .autocomplete => pages.autocomplete.render(g),
            .inline_edit => pages.inline_edit.render(g),
            .file_drop => pages.file_drop.render(g),
            .tags_input => pages.tags_input.render(g),
            .splitter => pages.splitter.render(g),
            .item_list => pages.item_list.render(g),
            .command_palette => pages.command_palette.render(g),
            .color_picker => pages.color_picker.render(g),
            .tree_select => pages.tree_select.render(g),
            .sortable => pages.sortable.render(g),
            .progress => pages.progress.render(g),
            .layout => pages.layout.render(g),
            .nav_list => @import("pages/nav_list/root.zig").render(g),
            .title_bar => @import("pages/title_bar.zig").render(g),
            .scroll_area => pages.scroll_area.render(g),
        }
        article.end();
        const at = std.mem.findScalar(Page, &page_order, page).?;
        const previous = if (at > 0) info.get(page_order[at - 1]).title else null;
        const next = if (at + 1 < page_order.len) info.get(page_order[at + 1]).title else null;
        if (g.pager(previous, next, .{ .layout = .{ .width = .fill, .max_width = .page_xl, .align_self = .center, .margin = .{ .top = .xl } } })) |direction| {
            app.page = page_order[if (direction == .previous) at - 1 else at + 1];
        }
    }
    if (shell.aside()) |aside| {
        defer aside.end();
        g.tableOfContents(toc, .{ .scroll_root = shell.mainId() });
    }
}

pub fn deinit(app: *App, ctx: *Ctx) void {
    pages.material.deinit(&app.material, ctx.ui);
}

// ───────────── 页面共用 ─────────────

/// 示例分左右两列（对面 Examples：列间距 2rem、上下两个示例 3rem，每页在代码里写定哪些示例在哪一列）：
///   { const cols = site.columns(g); defer cols.end(); { const c = site.column(g); defer c.end(); ... } ... }
/// 对面在示例区窄于 54rem 时上下排（容器查询）：这里用换行做同样的效果——每列至少 26rem（(54 − 2) / 2），
/// 放不下两列就各占一行、行间距 3rem，没有一帧的滞后
pub fn columns(g: *kit.Gui) ui.Scope(kit.flex) {
    return g.flex(.{ .layout = .{ .direction = .row, .align_items = .start, .width = .fill, .wrap = .on }, .raw = .{ .gap_px = 32, .row_gap_px = 48 } });
}

/// 两列里的一列：两列平分宽度，至少 26rem（窄了就换行、占满整行）
pub fn column(g: *kit.Gui) ui.Scope(kit.flex) {
    return g.flex(.{ .grow = true, .layout = .{ .direction = .column, .width = .none }, .raw = .{ .gap_px = 48, .min_width_px = 26 * 16 } });
}

/// 占满整行的一列（对面 ExampleColumn wide）：宽的表格这类示例
pub fn wideColumn(g: *kit.Gui) ui.Scope(kit.flex) {
    return g.flex(.{ .layout = .{ .direction = .column, .width = .fill }, .raw = .{ .gap_px = 48 } });
}

/// 一节示例的作用域：结束时先关示例框再关这一节
pub const Section = struct {
    card: kit.card.Card,
    outer: ui.Scope(kit.flex),
    pub fn end(s: Section) void {
        s.card.end();
        s.outer.end();
    }
};

/// 一节示例（对面 Example = DocSection：二级标题 xl、说明、示例卡片，间距 md）。示例框暂时用 Card（等 CodePreview）
pub fn section(g: *kit.Gui, title: []const u8, desc: []const u8) Section {
    const outer = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .min_width = .none } });
    _ = g.heading(2, title, .{ .size = .xl });
    if (desc.len > 0) g.prose(desc, .{ .tone = .muted });
    const card = g.card(.{ .layout = .{ .padding = .{ .all = .lg }, .gap = .md, .width = .auto } });
    return .{ .card = card, .outer = outer };
}

/// 一节示例（对面 Example：DocSection + CodePreview）：二级标题、说明，下面是示例卡片——
/// 上面是运行中的效果（页面底色衬底、界面默认字号），下面一条工具栏（显示代码、复制），展开后是示例的 Zig 源码。
/// `Demo` 是示例文件（`pages/<页>/<示例>.zig`）：`pub fn demo(g)` 画效果，`pub const source = @embedFile(本文件)` 给源码，
/// 同一个文件，效果和源码永远一致（对面用 Vite 的 ?raw 导入同一个文件）。
/// 故意不同：没有“在演练场里编辑”和示例工具菜单（宽度、从右到左、反色、缩放），桌面文档站没有演练场。
pub fn example(g: *kit.Gui, title: []const u8, desc: []const u8, comptime Demo: type) void {
    exampleWith(g, title, desc, Demo, null);
}

/// 同 example，说明下面再放一段内容（对面 Example 的 details：对照表之类）
pub fn exampleWith(g: *kit.Gui, title: []const u8, desc: []const u8, comptime Demo: type, details: ?*const fn (*kit.Gui) void) void {
    const outer = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .min_width = .none } });
    defer outer.end();
    _ = g.heading(2, title, .{ .size = .xl });
    if (desc.len > 0) g.prose(desc, .{ .tone = .muted });
    if (details) |d| d(g);
    // 卡片：细边框、大圆角，裁掉溢出（对面 Card variant=outline、padding=none）
    var card = g.card(.{ .variant = .outline, .padding = .none, .layout = .{ .gap = .none, .min_width = .none, .overflow = .clip }, .look = .{ .radius = .{ .all = .lg } } });
    defer card.end();
    {
        // 效果区：页面底色衬底、字号行高改回界面默认、最小高度 7rem、效果上下居中，内边距 xl
        const preview = g.flex(.{
            .layout = .{ .direction = .column, .justify = .center, .padding = .{ .all = .xl } },
            .look = .{ .background = .background },
            .text = .{ .size = .md, .line_height = .normal },
            .raw = .{ .min_height_px = 112 },
        });
        defer preview.end();
        Demo.demo(g);
    }
    const code = comptime demoSource(Demo.source);
    const shown = g.state(bool, g.core.scopeId(std.hash.Wyhash.hash(0, title)), false);
    {
        // 工具栏：靠右，ghost 中性色的小按钮
        const bar = g.flex(.{ .layout = .{ .direction = .row, .justify = .end, .align_items = .center, .gap = .xs, .padding = .{ .all = .xs } }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .top } } });
        defer bar.end();
        if (g.button(if (shown.*) g.t(.hide_code) else g.t(.show_code), .{ .variant = .ghost, .tone = .neutral, .size = .sm, .icon = &kit.lucide.code }).clicked) shown.* = !shown.*;
        _ = g.copyButton(code, .{ .size = .sm });
    }
    // 源码贴着卡片：去掉代码块自己的外框，只留和工具栏之间的分隔线
    if (shown.*) g.codeBlock(code, .{ .lang = .zig, .copyable = false, .flush = true, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .top } } });
}

/// 示例文件的源码去掉 `@embedFile` 那一行（那是给文档站取源码用的，不是示例的内容）
fn demoSource(comptime src: []const u8) []const u8 {
    @setEvalBranchQuota(src.len * 20);
    var out: []const u8 = "";
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |line| {
        if (std.mem.find(u8, line, "@embedFile") != null) continue;
        out = out ++ line ++ "\n";
    }
    return std.mem.trimEnd(u8, out, "\n") ++ "\n";
}

/// API 小节的标题（对面 ApiReference：二级标题“API”，下面每个组件一组表）
pub fn apiHeading(g: *kit.Gui) void {
    _ = g.heading(2, "API", .{ .size = .xl });
}

/// 键盘小节（对面 KeyboardReference）：二级标题“键盘”、次要色的说明、带边框的描述列表（按键 → 作用）。
/// 按键写成 "Shift+Tab"，几种按法效果相同时用 " / " 隔开；每个键画成一个键帽，中间是小号次要色的“或”“+”
pub fn keyboard(g: *kit.Gui, comptime desc: ?[]const u8, comptime keys: []const [2][]const u8) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    _ = g.heading(2, "键盘", .{ .size = .xl });
    if (desc) |d| g.prose(d, .{ .tone = .muted });
    // 按键一栏定宽 15em（各行的作用对齐），长的组合在栏里换行
    var d = g.descriptions(.{ .bordered = true, .parts = &.{ .label = .{ .raw = .{ .width_em = 15 } } } });
    defer d.end();
    inline for (keys) |k| {
        const l = d.labeled(k[0], .{});
        {
            const caps = g.flex(.{ .layout = .{ .wrap = .on, .align_items = .center }, .raw = .{ .gap_px = 0.3 * 14 } });
            defer caps.end();
            comptime var combos = std.mem.splitSequence(u8, k[0], " / ");
            comptime var first = true;
            inline while (comptime combos.next()) |combo| {
                if (!first) _ = g.text("或", .{ .size = .xs, .tone = .muted });
                first = false;
                // 只有 "+" 一个字时它就是那个键
                if (comptime std.mem.eql(u8, combo, "+")) {
                    g.kbd("+", .{});
                } else {
                    comptime var parts = std.mem.splitScalar(u8, combo, '+');
                    comptime var head = true;
                    inline while (comptime parts.next()) |key| {
                        if (!head) _ = g.text("+", .{ .size = .xs, .tone = .muted, .a11y = .{ .hidden = .on } });
                        head = false;
                        g.kbd(key, .{});
                    }
                }
            }
        }
        const v = l.value();
        defer v.end();
        g.prose(k[1], .{});
    }
}

/// 一排示例：横排、居中对齐、间距 md、放不下换行（参数里写的盖过这些）
pub fn row(g: *kit.Gui, p: kit.flex.Props) ui.Scope(kit.flex) {
    var q = p;
    if (q.layout.align_items == .unset) q.layout.align_items = .center;
    if (q.layout.gap == .unset) q.layout.gap = .md;
    if (q.layout.wrap == .unset) q.layout.wrap = .on;
    return g.flex(q);
}

/// 组件的属性表（对面 PropsTable）：名称、类型、默认值、说明四列，紧凑密度。取自组件的 Own（参数）、docs（说明）和
/// Look（档位的默认值：Own 里同名的参数不写时就是它）
pub fn propsTable(g: *kit.Gui, comptime C: type, comptime title: []const u8) void {
    // 属性表全是编译期的内容，不常变：记忆化（组件的属性很多时表有上百个节点）
    const m = g.memo(.{ @typeName(C), title }) orelse return;
    defer m.end();
    _ = g.heading(3, title, .{ .size = .lg });
    const tb = g.table(.{ .columns = 4, .density = .compact });
    defer tb.end();
    inline for (.{ "名称", "类型", "默认值", "说明" }) |h| g.tableHeaderCell(h, .{});
    const Fields = if (@hasDecl(C, "Own")) C.Own else C;
    inline for (@typeInfo(Fields).@"struct".field_names, @typeInfo(Fields).@"struct".field_types) |name, T| {
        {
            const c = g.tableCell(.{ .nowrap = true });
            defer c.end();
            g.code(name, .{});
        }
        {
            const c = g.tableCell(.{});
            defer c.end();
            g.code(comptime shortType(T), .{ .look = .{ .foreground = .code_type } });
        }
        {
            const c = g.tableCell(.{ .nowrap = true });
            defer c.end();
            if (comptime defaultOf(C, name)) |v| g.code(v, .{}) else _ = g.text("—", .{ .tone = .muted });
        }
        {
            // 说明是最长的一列：至少留出一段可读的宽度（对面 18rem）
            const c = g.tableCell(.{ .raw = .{ .min_width_px = 18 * 16 } });
            defer c.end();
            g.prose(@field(C.docs, name), .{});
        }
    }
}

/// 参数的类型名：去掉可空和模块路径（?kit.base.button.Variant → Variant）
fn shortType(comptime T: type) []const u8 {
    const U = switch (@typeInfo(T)) {
        .optional => |o| o.child,
        else => T,
    };
    if (@typeInfo(U) == .pointer and @typeInfo(@typeInfo(U).pointer.child) == .@"fn") {
        const f = @typeInfo(@typeInfo(U).pointer.child).@"fn";
        comptime var sig: []const u8 = "*const fn (";
        inline for (f.param_types, 0..) |param, i| {
            if (i != 0) sig = sig ++ ", ";
            sig = sig ++ (if (param) |P| signatureType(P) else "anytype");
        }
        return sig ++ ") " ++ (if (f.return_type) |R| signatureType(R) else "anytype");
    }
    const name = @typeName(U);
    const full = name[0 .. std.mem.findScalar(u8, name, '(') orelse name.len];
    const dot = std.mem.findScalarLast(u8, full, '.') orelse return full;
    return full[dot + 1 ..];
}

/// 回调的参数和返回类型保留可空、指针、切片以及 const，便于直接按文档写出匹配的函数。
fn signatureType(comptime T: type) []const u8 {
    return switch (@typeInfo(T)) {
        .optional => |opt| "?" ++ signatureType(opt.child),
        .pointer => |ptr| blk: {
            const canonical = switch (ptr.size) {
                .one => if (ptr.attrs.@"const") *const ptr.child else *ptr.child,
                .slice => if (ptr.attrs.@"const") []const ptr.child else []ptr.child,
                else => break :blk @typeName(T),
            };
            if (T != canonical) break :blk @typeName(T);
            break :blk (if (ptr.size == .one) "*" else "[]") ++ (if (ptr.attrs.@"const") "const " else "") ++ signatureType(ptr.child);
        },
        else => shortType(T),
    };
}

/// 档位以 Look 为准；普通选项直接读 Zig 字段声明的布尔、数字或枚举默认值。
fn defaultOf(comptime C: type, comptime name: []const u8) ?[]const u8 {
    // 字段多的组件（直角坐标图表近 30 个）：按名字找字段的内联循环超过默认的 1000 次分支
    @setEvalBranchQuota(20_000);
    if (@hasDecl(C, "Look") and @hasField(C.Look, name)) return defaultLiteral(@field(C.Look{}, name));
    const Fields = if (@hasDecl(C, "Own")) C.Own else C;
    const attrs = @typeInfo(Fields).@"struct".field_attrs[std.meta.fieldIndex(Fields, name).?];
    const v = attrs.defaultValue(@FieldType(Fields, name)) orelse return "必填";
    return defaultLiteral(v);
}

fn defaultLiteral(comptime v: anytype) ?[]const u8 {
    return switch (@typeInfo(@TypeOf(v))) {
        .@"enum" => "." ++ @tagName(v),
        .bool => if (v) "true" else "false",
        .int, .float => std.fmt.comptimePrint("{d}", .{v}),
        else => null,
    };
}

/// 说明里的对照表（对面 docs-kit TextTable）：表头和单元格都是文字，反引号里的是行内代码；第一列不折行
pub fn textTable(g: *kit.Gui, comptime head: []const []const u8, comptime rows: []const []const []const u8) void {
    const tb = g.table(.{ .columns = head.len });
    defer tb.end();
    inline for (head) |h| g.tableHeaderCell(h, .{});
    inline for (rows) |r| inline for (r, 0..) |cell, k| {
        const c = g.tableCell(.{ .nowrap = k == 0 });
        defer c.end();
        g.prose(cell, .{});
    };
}
