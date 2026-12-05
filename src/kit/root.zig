//! 组件库（L4）：组件登记表、由它生成的主题 / provider 补丁类型、带组件方法的 `Gui`（包住内核的 `ui.Core`）。
//! 新组件：加文件、在 `components` 登记、在 `Gui` 上挂方法。
//! 现在的组件是原型搬来的（prototypes/ui-sketch），验证内核的合并规则用；正式组件按 docs/components.md 对照 vue-tsx-pro 重写（Z8～Z11）。
const std = @import("std");
const ui = @import("ui");

pub const button = @import("base/button.zig");
pub const button_group = @import("base/button_group.zig");
pub const card = @import("display/card.zig");
pub const text_field = @import("input/text_field.zig");
pub const collapsible = @import("display/collapsible.zig");
pub const accordion = @import("display/accordion.zig");
pub const descriptions = @import("display/descriptions.zig");
pub const animated_number = @import("display/animated_number.zig");
pub const stat = @import("display/stat.zig");
pub const proportion_bar = @import("display/proportion_bar.zig");
/// 迷你图（没有坐标轴的小折线、面积或柱）
pub const sparkline = @import("display/sparkline.zig");
/// 时限标记和工作日（日期换算、工作日历、deadlineOf）
pub const deadline_badge = @import("display/deadline_badge.zig");
/// JSON 查看器（std.json.Value 的键值树）
pub const json_viewer = @import("display/json_viewer.zig");
/// 日志查看器（十万行虚拟滚动、按级别过滤、搜索、按行选中复制、跟随最新）
pub const log_view = @import("display/log_view.zig");
/// 资源网格（缩略图方格按行虚拟化、多选、双击打开）
pub const asset_grid = @import("data/asset_grid.zig");
/// 渐变编辑（色标、取样）
pub const gradient_field = @import("input/gradient_field.zig");
/// 曲线编辑（关键帧，折线 / 平滑 / 阶梯）
pub const curve_field = @import("input/curve_field.zig");
/// 轨道时间轴（关键帧、片段、标记、播放头）
pub const track_timeline = @import("input/track_timeline.zig");
/// 工作台（IDE 式的整页骨架：主内容和四周停靠、可浮动的工具窗口）
pub const workbench = @import("layout/workbench.zig");
/// 图表的刻度、堆叠、分档
pub const chart_scale = @import("chart/scale.zig");
/// 图表共用的外层（单位、图例、绘图区、提示框）
pub const chart_frame = @import("chart/frame.zig");
/// 直角坐标图表（柱状图、折线图、面积图、组合图、直方图）
pub const xy_chart = @import("chart/xy_chart.zig");
/// 画布（节点图：平移缩放的视口里的节点和连线）
pub const diagram = @import("chart/diagram.zig");
pub const diagram_port_node = @import("chart/diagram_port_node.zig");
/// 时间条图（甘特图式：计划与实际、今天与里程碑）
pub const timeline_chart = @import("chart/timeline_chart.zig");
/// 火焰图（CPU / GPU 分段计时）
pub const flame_chart = @import("chart/flame_chart.zig");
/// 工作日历（法定节假日与调休）：`g.provide(kit.WorkCalendar, cal)` 给范围里的时限标记用
pub const WorkCalendar = deadline_badge.WorkCalendar;
pub const timeline = @import("display/timeline.zig");
pub const virtual_list = @import("data/virtual_list.zig");
pub const tree = @import("data/tree.zig");
/// 树的状态（展开、选中、勾选、加载中的 key）：调用方持有
pub const TreeState = tree.TreeState;
/// 树里移动节点的目标（放到哪个节点下的第几位）
pub const TreeMoveTarget = tree.MoveTarget;
pub const data_table = @import("data/data_table.zig");
pub const property_grid = @import("data/property_grid.zig");
/// 把一张表导出成 CSV（BOM、CRLF、防公式）
pub const csv = @import("data/csv.zig");
/// 属性面板的数据模型：字段描述、动态值、路径修改；编译期的 describe(T)
pub const property = @import("data/property.zig");
pub const text = @import("base/text.zig");
pub const icon = @import("base/icon.zig");
pub const spinner = @import("base/spinner.zig");
pub const heading = @import("base/heading.zig");
pub const flex = @import("layout/flex.zig");
pub const separator = @import("layout/separator.zig");
pub const scroll_area = @import("layout/scroll_area.zig");
pub const resize_handle = @import("layout/resize_handle.zig");
pub const app_shell = @import("layout/app_shell.zig");
pub const grid = @import("layout/grid.zig");
pub const aspect_ratio = @import("layout/aspect_ratio.zig");
pub const nav_list = @import("navigation/nav_list.zig");
pub const nav_bar = @import("navigation/nav_bar.zig");
pub const copy_button = @import("base/copy_button.zig");
pub const badge = @import("base/badge.zig");
/// 路径：在盒子里画几段声明式路径（插件自己画的小图）
pub const shape = @import("base/shape.zig");
/// Markdown：把一篇 Markdown 画成组件（IDE 的预览）
pub const markdown = @import("display/markdown.zig");
pub const kbd = @import("base/kbd.zig");
pub const code = @import("base/code.zig");
pub const table = @import("data/table.zig");
pub const column_table = @import("data/column_table.zig");
pub const tooltip = @import("overlay/tooltip.zig");
pub const popover = @import("overlay/popover.zig");
pub const hover_card = @import("overlay/hover_card.zig");
pub const menu = @import("overlay/menu.zig");
pub const dialog = @import("overlay/dialog.zig");
pub const drawer = @import("overlay/drawer.zig");
pub const popconfirm = @import("overlay/popconfirm.zig");
pub const tabs = @import("navigation/tabs.zig");
pub const alert = @import("feedback/alert.zig");
pub const banner = @import("feedback/banner.zig");
pub const empty = @import("feedback/empty.zig");
pub const progress = @import("feedback/progress.zig");
pub const result = @import("feedback/result.zig");
pub const loading_overlay = @import("feedback/loading_overlay.zig");
pub const loading_bar = @import("feedback/loading_bar.zig");
/// 加载条控制器：应用建一个，`g.loadingBar(&bar, .{})` 显示
pub const LoadingBar = loading_bar.LoadingBar;
pub const link = @import("base/link.zig");
pub const list = @import("base/list.zig");
pub const blockquote = @import("base/blockquote.zig");
pub const abbr = @import("base/abbr.zig");
pub const avatar = @import("display/avatar.zig");
pub const image = @import("display/image.zig");
pub const indicator = @import("base/indicator.zig");
pub const user_button = @import("display/user_button.zig");
pub const tag = @import("base/tag.zig");
pub const skeleton = @import("feedback/skeleton.zig");
pub const toast = @import("feedback/toast.zig");
/// 通知控制器：应用建一次，`g.toaster(&t, .{})` 显示
pub const Toaster = toast.Toaster;
/// 命令式确认（同 vue-tsx-pro useConfirm）：`confirms.ask(...)` 排一个，`g.confirmHost(&confirms)` 弹出来，`confirms.take(t)` 取结果
pub const confirmer = @import("overlay/confirmer.zig");
pub const Confirmer = confirmer.Confirmer;
pub const choice = @import("input/choice.zig");
pub const field = @import("input/field.zig");
pub const slider = @import("input/slider.zig");
pub const select = @import("input/select.zig");
pub const listbox = @import("input/listbox.zig");
pub const combobox = @import("input/combobox.zig");
pub const textarea = @import("input/textarea.zig");
pub const code_editor = @import("input/code_editor.zig");
pub const number_field = @import("input/number_field.zig");
pub const number_range_field = @import("input/number_range_field.zig");
pub const file_drop = @import("input/file_drop.zig");
pub const toggle_group = @import("input/toggle_group.zig");
/// 颜色模型：解析 CSS 颜色、HSV、按写法格式化、WCAG 对比度（颜色值是 0xRRGGBBAA）
pub const color = @import("input/color.zig");
pub const color_picker = @import("input/color_picker.zig");
pub const color_field = @import("input/color_field.zig");
pub const inline_edit = @import("input/inline_edit.zig");
pub const tags_input = @import("input/tags_input.zig");
pub const splitter = @import("layout/splitter.zig");
pub const item_list = @import("display/item_list.zig");
pub const command_palette = @import("overlay/command_palette.zig");
/// 命令表：菜单、工具栏、命令面板、快捷键共用
pub const command = @import("overlay/command.zig");
pub const Command = command.Command;
/// 撤销重做（快照、同键合并、拖动合成一步、保存点）
pub const history = @import("data/history.zig");
pub const History = history.History;
/// 视口：宿主渲染的三维画面放进界面（贴图、拖动、指针锁定、滚轮）
pub const viewport = @import("display/viewport.zig");
pub const tree_select = @import("input/tree_select.zig");
pub const drag_handle = @import("base/drag_handle.zig");
pub const theme_switcher = @import("layout/theme_switcher.zig");
/// 主题切换的内置选择：跟随系统、亮色、暗色
pub const ThemeChoice = theme_switcher.ThemeChoice;
pub const sortable = @import("display/sortable.zig");
pub const SortableGroup = @import("display/sortable_group.zig").Group;
pub const SortableMove = @import("display/sortable_group.zig").Move;
/// 一组 key（复制一份存着）：树的状态、树形选择的多选值
pub const KeySet = tree.KeySet;
/// 标签输入的值：文字由列表持有（`g.tagsInput`）
pub const TagList = tags_input.TagList;
pub const title_bar = @import("navigation/title_bar.zig");
pub const toolbar = @import("navigation/toolbar.zig");
pub const zoom_controls = @import("navigation/zoom_controls.zig");
pub const status_dot = @import("base/status_dot.zig");
pub const breadcrumbs = @import("navigation/breadcrumbs.zig");
pub const pager = @import("navigation/pager.zig");
pub const steps = @import("navigation/steps.zig");
/// 列表类输入（Select 等）的一个选项：`kit.ListOption(T){ .value = …, .label = … }`
pub const ListOption = @import("input/options.zig").Option;
pub const code_block = @import("base/code_block.zig");
pub const table_of_contents = @import("navigation/table_of_contents.zig");
/// lucide 图标（生成的，tools/gen/icons）：`ui.icon(&kit.lucide.search, .{})`
pub const lucide = @import("base/lucide.zig");

/// 能在主题和 provider 里定制的组件（数据表按行类型生成，不在这里）
pub const components = .{ button, button_group, card, text_field, collapsible, accordion, descriptions, animated_number, stat, proportion_bar, sparkline, timeline, text, virtual_list, tree, property_grid, icon, spinner, heading, flex, grid, aspect_ratio, separator, scroll_area, resize_handle, app_shell, app_shell.Brand, nav_list, nav_list.Section, nav_list.Item, nav_bar, table_of_contents, code_block, badge, shape, markdown, kbd, code, text.Paragraph, table, table.HeaderCell, table.Cell, tooltip, popover, hover_card, menu, dialog, drawer, popconfirm, tabs, alert, banner, empty, result, progress, loading_overlay, loading_bar, link, avatar, image, avatar.group, indicator, user_button, tag, skeleton, skeleton.Text, toast, choice, choice.Group, field, slider, select, listbox, combobox, textarea, textarea.Count, code_editor, number_field, number_range_field, file_drop, toggle_group, color_picker, color_field, inline_edit, tags_input, splitter, item_list, command_palette, command_palette.Trigger, tree_select, drag_handle, sortable, toolbar, title_bar, zoom_controls, breadcrumbs, pager, steps, status_dot, json_viewer, log_view, asset_grid, gradient_field, curve_field, track_timeline, workbench, chart_frame, xy_chart, timeline_chart, flame_chart, diagram, diagram.Card, diagram_port_node };

/// 主题里各组件的定制、provider 补丁：类型由登记表生成，和组件参数是同一种东西
pub const Theme = ui.ThemeOf(components);
/// 默认主题（组件没有定制）
pub const default_theme: Theme = .{};

/// 打开着的记忆化子树（`g.memo`）：`defer m.end()`
pub const Memo = struct {
    core: *ui.Core,
    pub fn end(m: Memo) void {
        m.core.memoEnd();
    }
};

/// 测试用的界面：默认主题、中文，内存用 testing.allocator（漏了会报）。`var g = kit.testGui(); defer g.deinit();`
pub fn testGui() Gui {
    return .init(std.testing.allocator, &default_theme, &zh_cn);
}
pub const Patch = ui.PatchOf(components);

/// 主题文件（jsonc）：token 覆盖 + 组件定制
pub const theme_file = @import("theme_file.zig");
pub const LoadedTheme = theme_file.LoadedTheme;

/// 组件库自己的界面文字
pub const Msg = enum { close, clear, loading, expand, collapse, empty, sort_ascending, sort_descending, table_of_contents, copy, copied, show_code, hide_code, code_no_actions, search, cancel, confirm, select_placeholder, select_no_match, select_create, select_create_end, remove, list_separator, toaster_label, number_decrement, number_increment, progress_target, drawer_resize, timeline_show_more, timeline_more_unit, timeline_show_less, timeline_details, breadcrumbs_expand, step_complete, step_current, step_upcoming, step_error, result_403_title, result_403_description, result_404_title, result_404_description, result_500_title, result_500_description, avatar_more_prefix, avatar_more_suffix, indicator_count_suffix, indicator_dot, tree_empty, tree_no_match, tree_moved, tree_moved_root, color_area, color_saturation_prefix, color_brightness_prefix, color_hue, color_alpha, color_format, color_presets, color_recent, color_pick, splitter_resize, splitter_collapse, splitter_expand, character_count, character_count_max, search_placeholder, search_empty, sortable_handle, sortable_instructions, sortable_grabbed, sortable_moved, sortable_dropped, sortable_cancelled, sortable_group_instructions, sortable_group_over, sortable_group_requested, sortable_empty_group, zoom_controls, zoom_out, zoom_in, zoom_level, zoom_fit, retry, copy_failed, pager, pager_previous, pager_next, table_invalid_value, table_filter_column, table_filter_active, table_filter_clear, table_resize_column, table_summary, range_min, range_max, chart_label_separator, chart_item_separator, file_drop_hint, window_minimize, window_maximize, window_restore, theme_label, theme_system, theme_light, theme_dark, link_new_window, link_open, link_copy, tab_add, tab_list, tab_moved, tab_scroll_previous, tab_scroll_next, password_show, deadline_remaining, deadline_remaining_one, deadline_due, deadline_overdue, deadline_overdue_one, deadline_overdue_today, deadline_done, deadline_done_late, deadline_done_late_one, deadline_on, json_items, json_items_one, json_search, json_expand_all, json_collapse_all, json_copy_value, json_copy_path, json_path_hint, log_levels, log_trace, log_debug, log_info, log_warn, log_error, log_search, log_shown, log_wrap, log_copy, log_latest, log_empty, log_no_match, gradient_add_hint, gradient_stop, gradient_stop_value, gradient_stop_color, gradient_stop_offset, gradient_stop_remove, curve_key, property_mixed, property_add, property_set_value, property_default_item, property_clear, property_set_null, property_required, property_remove_item, diagram_fit, workbench_stripe_start, workbench_stripe_end, workbench_hide, workbench_options, workbench_move_to, workbench_left, workbench_left_bottom, workbench_right, workbench_right_bottom, workbench_bottom, workbench_float, workbench_dock, chart_empty, chart_zoom, chart_zoom_reset, chart_category, chart_export, chart_export_image, chart_export_data, chart_export_name, chart_count, chart_today, chart_start, chart_end, chart_days, sparkline_summary, chart_month, chart_date, chart_duration, chart_self_time, chart_compare, chart_compare_new, combobox_results, code_find, code_replace, code_find_next, code_find_previous, code_match_case, code_whole_word, code_replace_one, code_replace_all, code_find_close, code_expand, code_collapse, shell_navigation, shell_navigation_open, shell_sidebar_collapse, shell_sidebar_expand, shell_fullscreen_enter, shell_fullscreen_exit, form_required, nav_bar_more };
pub const Lang = ui.Lang(Msg);

pub const zh_cn: Lang = .init(.{
    .close = "关闭",
    .window_minimize = "最小化",
    .window_maximize = "最大化",
    .window_restore = "还原",
    .clear = "清空",
    .loading = "加载中",
    .expand = "展开",
    .collapse = "收起",
    .empty = "暂无数据",
    .sort_ascending = "升序",
    .sort_descending = "降序",
    .table_of_contents = "本页目录",
    .copy = "复制",
    .copied = "已复制",
    .copy_failed = "复制失败",
    .link_new_window = "（在浏览器中打开）",
    .link_open = "打开链接",
    .link_copy = "复制链接地址",
    .tab_add = "新建标签页",
    .tab_list = "全部标签页",
    .tab_moved = "{0}移到第 {1} 个，共 {2} 个",
    .tab_scroll_previous = "往前滚",
    .tab_scroll_next = "往后滚",
    .password_show = "显示密码",
    .show_code = "显示代码",
    .hide_code = "隐藏代码",
    .code_no_actions = "这里没有可用的动作",
    .search = "搜索",
    .cancel = "取消",
    .confirm = "确定",
    .select_placeholder = "请选择",
    .select_no_match = "没有匹配的选项",
    // 可新建的下拉框末尾那一项：前缀 + 输入的文字 + 后缀（同对面 selectCreate）
    .select_create = "新建“",
    .select_create_end = "”",
    .remove = "移除",
    .list_separator = "、",
    .toaster_label = "通知",
    .number_decrement = "减少",
    .number_increment = "增加",
    .range_min = "最小值",
    .range_max = "最大值",
    .chart_label_separator = "：",
    .chart_item_separator = "，",
    .file_drop_hint = "点击或拖放文件到这里",
    .progress_target = "，目标 ",
    .drawer_resize = "调整抽屉宽度",
    .timeline_show_more = "展开其余",
    .timeline_more_unit = "条",
    .timeline_show_less = "收起",
    .timeline_details = "查看详情",
    .breadcrumbs_expand = "显示被折叠的路径",
    .step_complete = "（已完成）",
    .step_current = "（当前）",
    .step_upcoming = "（未开始）",
    .step_error = "（出错）",
    .result_403_title = "没有访问权限",
    .result_403_description = "这个页面需要更高的权限，可以联系管理员开通。",
    .result_404_title = "找不到这个页面",
    .result_404_description = "地址可能写错了，或者页面已经移走。",
    .result_500_title = "服务出错了",
    .result_500_description = "服务器暂时无法处理请求，请稍后重试；问题持续时请联系管理员。",
    .avatar_more_prefix = "还有 ",
    .avatar_more_suffix = " 人",
    .indicator_count_suffix = " 条新消息",
    .indicator_dot = "有新消息",
    .tree_empty = "暂无数据",
    .tree_no_match = "没有匹配的节点",
    .tree_moved = "{0}移到{1}下第 {2} 位",
    .tree_moved_root = "{0}移到第一层第 {1} 位",
    .deadline_remaining = "剩 {0} 个工作日",
    .deadline_remaining_one = "剩 {0} 个工作日",
    .deadline_due = "今天到期",
    .deadline_overdue = "超时 {0} 个工作日",
    .deadline_overdue_one = "超时 {0} 个工作日",
    .deadline_overdue_today = "已超时",
    .deadline_done = "按时完成",
    .deadline_done_late = "超时 {0} 个工作日完成",
    .deadline_done_late_one = "超时 {0} 个工作日完成",
    .deadline_on = "截止 {0}",
    .json_items = "{0} 项",
    .json_items_one = "{0} 项",
    .json_search = "搜索键或值",
    .json_expand_all = "全部展开",
    .json_collapse_all = "全部收起",
    .json_copy_value = "复制值",
    .json_copy_path = "复制路径",
    .json_path_hint = "选中一项后可以复制它的值与路径",
    .log_levels = "级别",
    .log_trace = "跟踪",
    .log_debug = "调试",
    .log_info = "信息",
    .log_warn = "警告",
    .log_error = "错误",
    .log_search = "搜索日志",
    .log_shown = "{0} / {1} 行",
    .log_wrap = "自动换行",
    .log_copy = "复制选中的行",
    .log_latest = "跳到最新",
    .log_empty = "暂无日志",
    .log_no_match = "没有匹配的日志",
    .gradient_add_hint = "双击加一个色标",
    .gradient_stop = "色标 {0}",
    .gradient_stop_value = "{0}%，{1}",
    .gradient_stop_color = "色标的颜色",
    .gradient_stop_offset = "色标的位置",
    .gradient_stop_remove = "删除色标",
    .curve_key = "关键帧 x {0}，y {1}",
    .property_mixed = "多个值",
    .property_add = "添加",
    .property_set_value = "设置",
    .property_default_item = "默认",
    .property_clear = "去掉{0}",
    .property_set_null = "{0}设为空",
    .property_required = "{0}必填，还没设",
    .property_remove_item = "删掉{0}的第 {1} 项",
    .diagram_fit = "适应画布",
    .workbench_stripe_start = "左侧和下方的工具窗口",
    .workbench_stripe_end = "右侧的工具窗口",
    .workbench_hide = "收起{0}",
    .workbench_options = "{0}的选项",
    .workbench_move_to = "移到",
    .workbench_left = "左上",
    .workbench_left_bottom = "左下",
    .workbench_right = "右上",
    .workbench_right_bottom = "右下",
    .workbench_bottom = "下边",
    .workbench_float = "浮动",
    .workbench_dock = "停靠",
    .chart_empty = "暂无数据",
    .chart_zoom = "显示范围",
    .chart_zoom_reset = "显示全部",
    .chart_category = "类目",
    .chart_export = "导出",
    .chart_export_image = "导出图片（PNG）",
    .chart_export_data = "导出数据（CSV）",
    .chart_export_name = "图表",
    .chart_count = "个数",
    .chart_today = "今天",
    .chart_start = "开始",
    .chart_end = "结束",
    .chart_days = "{0} 天",
    .sparkline_summary = "{0} 个值，从 {1} 到 {2}，最低 {3}，最高 {4}",
    .chart_month = "{0}月",
    .chart_date = "{0}年{1}月{2}日",
    .chart_duration = "时长",
    .chart_self_time = "自身",
    .chart_compare = "比基准",
    .chart_compare_new = "基准里没有",
    .combobox_results = "{0} 个结果",
    .code_find = "查找",
    .code_replace = "替换为",
    .code_find_next = "下一个",
    .code_find_previous = "上一个",
    .code_match_case = "区分大小写",
    .code_whole_word = "整词匹配",
    .code_replace_one = "替换",
    .code_replace_all = "全部替换",
    .code_find_close = "关闭查找",
    .code_expand = "展开全部",
    .code_collapse = "收起",
    .shell_navigation = "导航",
    .shell_navigation_open = "打开导航",
    .shell_sidebar_collapse = "收起侧栏",
    .shell_sidebar_expand = "展开侧栏",
    .shell_fullscreen_enter = "全屏",
    .shell_fullscreen_exit = "退出全屏",
    .form_required = "必填",
    .nav_bar_more = "更多",
    .color_area = "饱和度与明度",
    .color_saturation_prefix = "饱和度 ",
    .color_brightness_prefix = "%，明度 ",
    .color_hue = "色相",
    .color_alpha = "不透明度",
    .color_format = "格式",
    .color_presets = "预设颜色",
    .color_recent = "最近使用",
    .color_pick = "选择颜色",
    .splitter_resize = "调整分栏",
    .splitter_collapse = "收起",
    .splitter_expand = "展开",
    .character_count = "已输入 {0} 个字符",
    .character_count_max = "已输入 {0} 个字符，最多 {1} 个",
    .search_placeholder = "搜索文档",
    .search_empty = "没有找到相关内容",
    .sortable_handle = "移动 {0}",
    .sortable_instructions = "按空格拿起，用方向键移动，再按空格放下，Esc 取消",
    .sortable_grabbed = "已拿起 {0}，在第 {1} 位，共 {2} 项",
    .sortable_moved = "{0} 移到第 {1} 位，共 {2} 项",
    .sortable_dropped = "已放下 {0}，在第 {1} 位，共 {2} 项",
    .sortable_cancelled = "已取消，{0} 回到第 {1} 位",
    .theme_label = "主题",
    .theme_system = "跟随系统",
    .theme_light = "亮色",
    .theme_dark = "暗色",
    .sortable_group_instructions = "空格拿起，沿列表方向调整位置，垂直于列表的方向键换组，空格放下，Esc 取消",
    .sortable_group_over = "{0} 的目标是{1}第 {2} 位",
    .sortable_group_requested = "已请求将{0}放到{1}第 {2} 位",
    .sortable_empty_group = "可拖到这里",
    .zoom_controls = "缩放",
    .zoom_out = "缩小",
    .zoom_in = "放大",
    .zoom_level = "缩放 {0}%，点击回到原大",
    .zoom_fit = "复位",
    .retry = "重试",
    .pager = "翻页",
    .pager_previous = "上一篇",
    .pager_next = "下一篇",
    .table_invalid_value = "输入值与该列的类型不符。",
    .table_filter_column = "筛选“{0}”",
    .table_filter_active = "筛选“{0}”（已筛选）",
    .table_filter_clear = "清除筛选",
    .table_resize_column = "调整“{0}”的列宽",
    .table_summary = "合计",
});

pub const en_us: Lang = .init(.{
    .close = "Close",
    .window_minimize = "Minimize",
    .window_maximize = "Maximize",
    .window_restore = "Restore",
    .clear = "Clear",
    .loading = "Loading",
    .expand = "Expand",
    .collapse = "Collapse",
    .empty = "No data",
    .sort_ascending = "Ascending",
    .sort_descending = "Descending",
    .table_of_contents = "On this page",
    .copy = "Copy",
    .copied = "Copied",
    .copy_failed = "Copy failed",
    .link_new_window = " (opens in browser)",
    .link_open = "Open link",
    .link_copy = "Copy link address",
    .tab_add = "New tab",
    .tab_list = "All tabs",
    .tab_moved = "{0} moved to position {1} of {2}",
    .tab_scroll_previous = "Scroll back",
    .tab_scroll_next = "Scroll forward",
    .password_show = "Show password",
    .show_code = "Show code",
    .hide_code = "Hide code",
    .code_no_actions = "No actions available here",
    .search = "Search",
    .cancel = "Cancel",
    .confirm = "OK",
    .select_placeholder = "Select…",
    .select_no_match = "No matching options",
    .select_create = "Create “",
    .select_create_end = "”",
    .remove = "Remove",
    .list_separator = ", ",
    .toaster_label = "Notifications",
    .number_decrement = "Decrease",
    .number_increment = "Increase",
    .range_min = "Minimum",
    .range_max = "Maximum",
    .chart_label_separator = ": ",
    .chart_item_separator = ", ",
    .file_drop_hint = "Click or drop files here",
    .progress_target = ", target ",
    .drawer_resize = "Resize drawer",
    .timeline_show_more = "Show",
    .timeline_more_unit = "more",
    .timeline_show_less = "Show less",
    .timeline_details = "Details",
    .breadcrumbs_expand = "Show collapsed path",
    .step_complete = " (completed)",
    .step_current = " (current)",
    .step_upcoming = " (not started)",
    .step_error = " (error)",
    .result_403_title = "No access",
    .result_403_description = "This page needs more permissions. Ask an administrator to grant access.",
    .result_404_title = "Page not found",
    .result_404_description = "The address may be wrong, or the page has moved.",
    .result_500_title = "Something went wrong",
    .result_500_description = "The server couldn't handle the request. Try again later; contact an administrator if it keeps happening.",
    .avatar_more_prefix = "",
    .avatar_more_suffix = " more",
    .indicator_count_suffix = " new",
    .indicator_dot = "New",
    .tree_empty = "No data",
    .tree_no_match = "No matching items",
    .tree_moved = "{0} moved into {1}, position {2}",
    .tree_moved_root = "{0} moved to the top level, position {1}",
    .deadline_remaining = "{0} workdays left",
    .deadline_remaining_one = "{0} workday left",
    .deadline_due = "Due today",
    .deadline_overdue = "{0} workdays overdue",
    .deadline_overdue_one = "{0} workday overdue",
    .deadline_overdue_today = "Overdue",
    .deadline_done = "Done on time",
    .deadline_done_late = "Done {0} workdays late",
    .deadline_done_late_one = "Done {0} workday late",
    .deadline_on = "Due {0}",
    .json_items = "{0} items",
    .json_items_one = "{0} item",
    .json_search = "Search keys or values",
    .json_expand_all = "Expand all",
    .json_collapse_all = "Collapse all",
    .json_copy_value = "Copy value",
    .json_copy_path = "Copy path",
    .json_path_hint = "Select an item to copy its value or path",
    .log_levels = "Levels",
    .log_trace = "Trace",
    .log_debug = "Debug",
    .log_info = "Info",
    .log_warn = "Warning",
    .log_error = "Error",
    .log_search = "Search logs",
    .log_shown = "{0} / {1} lines",
    .log_wrap = "Word wrap",
    .log_copy = "Copy selected lines",
    .log_latest = "Jump to latest",
    .log_empty = "No logs yet",
    .log_no_match = "No matching logs",
    .gradient_add_hint = "Double-click to add a stop",
    .gradient_stop = "Stop {0}",
    .gradient_stop_value = "{0}%, {1}",
    .gradient_stop_color = "Stop color",
    .gradient_stop_offset = "Stop position",
    .gradient_stop_remove = "Remove stop",
    .curve_key = "Key x {0}, y {1}",
    .property_mixed = "Mixed",
    .property_add = "Add",
    .property_set_value = "Set",
    .property_default_item = "Default",
    .property_clear = "Remove {0}",
    .property_set_null = "Clear {0}",
    .property_required = "{0} is required and not set",
    .property_remove_item = "Remove item {1} of {0}",
    .diagram_fit = "Fit to view",
    .workbench_stripe_start = "Left and bottom tool windows",
    .workbench_stripe_end = "Right tool windows",
    .workbench_hide = "Hide {0}",
    .workbench_options = "{0} options",
    .workbench_move_to = "Move to",
    .workbench_left = "Left top",
    .workbench_left_bottom = "Left bottom",
    .workbench_right = "Right top",
    .workbench_right_bottom = "Right bottom",
    .workbench_bottom = "Bottom",
    .workbench_float = "Float",
    .workbench_dock = "Dock",
    .chart_empty = "No data",
    .chart_zoom = "Visible range",
    .chart_zoom_reset = "Show all",
    .chart_category = "Category",
    .chart_export = "Export",
    .chart_export_image = "Export image (PNG)",
    .chart_export_data = "Export data (CSV)",
    .chart_export_name = "Chart",
    .chart_count = "Count",
    .chart_today = "Today",
    .chart_start = "Start",
    .chart_end = "End",
    .chart_days = "{0} days",
    .sparkline_summary = "{0} values, from {1} to {2}, low {3}, high {4}",
    .chart_month = "{0}",
    .chart_date = "{0}-{1}-{2}",
    .chart_duration = "Duration",
    .chart_self_time = "Self",
    .chart_compare = "vs. baseline",
    .chart_compare_new = "Not in baseline",
    .combobox_results = "{0} results",
    .code_find = "Find",
    .code_replace = "Replace with",
    .code_find_next = "Next",
    .code_find_previous = "Previous",
    .code_match_case = "Match case",
    .code_whole_word = "Whole word",
    .code_replace_one = "Replace",
    .code_replace_all = "Replace all",
    .code_find_close = "Close find",
    .code_expand = "Expand all",
    .code_collapse = "Collapse",
    .shell_navigation = "Navigation",
    .shell_navigation_open = "Open navigation",
    .shell_sidebar_collapse = "Collapse sidebar",
    .shell_sidebar_expand = "Expand sidebar",
    .shell_fullscreen_enter = "Fullscreen",
    .shell_fullscreen_exit = "Exit fullscreen",
    .form_required = "Required",
    .nav_bar_more = "More",
    .color_area = "Saturation and brightness",
    .color_saturation_prefix = "Saturation ",
    .color_brightness_prefix = "%, brightness ",
    .color_hue = "Hue",
    .color_alpha = "Opacity",
    .color_format = "Format",
    .color_presets = "Preset colors",
    .color_recent = "Recently used",
    .color_pick = "Pick a color",
    .splitter_resize = "Resize panes",
    .splitter_collapse = "Collapse",
    .splitter_expand = "Expand",
    .character_count = "{0} characters",
    .character_count_max = "{0} of {1} characters",
    .search_placeholder = "Search docs",
    .search_empty = "No results found",
    .sortable_handle = "Move {0}",
    .sortable_instructions = "Press Space to pick up, use the arrow keys to move, Space again to drop, Escape to cancel",
    .sortable_grabbed = "Picked up {0}, position {1} of {2}",
    .sortable_moved = "{0} moved to position {1} of {2}",
    .sortable_dropped = "Dropped {0}, position {1} of {2}",
    .sortable_cancelled = "Cancelled, {0} returned to position {1}",
    .theme_label = "Theme",
    .theme_system = "System",
    .theme_light = "Light",
    .theme_dark = "Dark",
    .sortable_group_instructions = "Press Space to pick up, use arrows along the list to choose a position and perpendicular arrows to change lists, Space to drop, Escape to cancel",
    .sortable_group_over = "{0} targets {1}, position {2}",
    .sortable_group_requested = "Requested moving {0} to {1}, position {2}",
    .sortable_empty_group = "Drop items here",
    .zoom_controls = "Zoom",
    .zoom_out = "Zoom out",
    .zoom_in = "Zoom in",
    .zoom_level = "Zoom {0}%, click to reset to 100%",
    .zoom_fit = "Fit to view",
    .retry = "Retry",
    .pager = "Page navigation",
    .pager_previous = "Previous",
    .pager_next = "Next",
    .table_invalid_value = "Enter a value of the column type.",
    .table_filter_column = "Filter “{0}”",
    .table_filter_active = "Filter “{0}” (filtered)",
    .table_filter_clear = "Clear filter",
    .table_resize_column = "Resize “{0}” column",
    .table_summary = "Total",
});

/// 组件库的外观类型：内核 + 主题 + 语言 + 组件方法
pub const Gui = struct {
    core: ui.Core,
    theme: *const Theme,
    /// 主题里哪些组件没有定制（换主题时算一次，按登记表的顺序）：没定制时不参与合并
    theme_empty: [components.len]bool = undefined,
    lang: *const Lang,

    // ─── 组件 ───
    pub const button = @import("base/button.zig").button;
    pub const iconButton = @import("base/button.zig").iconButton;
    pub const linkButton = @import("base/button.zig").linkButton;
    pub const iconLinkButton = @import("base/button.zig").iconLinkButton;
    pub const buttonScope = @import("base/button.zig").buttonScope;
    pub const buttonGroup = button_group.buttonGroup;
    pub const card = @import("display/card.zig").card;
    pub const textField = text_field.textField;
    pub const searchField = text_field.searchField;
    pub const collapsible = @import("display/collapsible.zig").collapsible;
    pub const collapse = @import("display/collapsible.zig").collapse;
    pub const accordion = @import("display/accordion.zig").accordion;
    pub const descriptions = @import("display/descriptions.zig").descriptions;
    pub const animatedNumber = @import("display/animated_number.zig").animatedNumber;
    pub const stat = @import("display/stat.zig").stat;
    pub const statGroup = @import("display/stat.zig").statGroup;
    pub const timeline = @import("display/timeline.zig").timeline;
    pub const virtualList = virtual_list.virtualList;
    pub const measuredVirtualList = virtual_list.measuredVirtualList;
    pub const tree = @import("data/tree.zig").tree;
    pub const dataTable = data_table.dataTable;
    pub const editableDataTable = data_table.editableDataTable;
    pub const propertyGrid = property_grid.propertyGrid;
    pub const propertyGridWith = property_grid.propertyGridWith;
    pub const propertyGridOf = property_grid.propertyGridOf;
    pub const propertyEditor = property_grid.propertyEditor;
    pub const text = @import("base/text.zig").text;
    pub const strong = @import("base/text.zig").strong;
    pub const small = @import("base/text.zig").small;
    pub const heading = @import("base/heading.zig").heading;
    pub const flex = @import("layout/flex.zig").flex;
    pub const separator = @import("layout/separator.zig").separator;
    pub const scrollArea = @import("layout/scroll_area.zig").scrollArea;
    pub const rememberedScrollArea = scroll_area.rememberedScrollArea;
    pub const resizeHandle = @import("layout/resize_handle.zig").resizeHandle;
    pub const appShell = @import("layout/app_shell.zig").appShell;
    pub const appShellBrand = @import("layout/app_shell.zig").appShellBrand;
    pub const grid = @import("layout/grid.zig").grid;
    pub const aspectRatio = aspect_ratio.aspectRatio;
    pub const navList = @import("navigation/nav_list.zig").navList;
    pub const navBar = nav_bar.navBar;
    pub const navMenu = nav_list.navMenu;
    pub const navSection = @import("navigation/nav_list.zig").navSection;
    pub const navGroup = @import("navigation/nav_list.zig").navGroup;
    pub const navItem = @import("navigation/nav_list.zig").navItem;
    pub const navItemScope = @import("navigation/nav_list.zig").navItemScope;
    pub const tableOfContents = @import("navigation/table_of_contents.zig").tableOfContents;
    pub const copyButton = @import("base/copy_button.zig").copyButton;
    pub const copyButtonNamed = @import("base/copy_button.zig").copyButtonNamed;
    pub const copyButtonWith = @import("base/copy_button.zig").copyButtonWith;
    pub const closeButton = @import("base/close_button.zig").closeButton;
    pub const closeButtonNamed = @import("base/close_button.zig").closeButtonNamed;
    pub const clearButtonNamed = @import("base/close_button.zig").clearButtonNamed;
    pub const clearButton = @import("base/close_button.zig").clearButton;
    pub const badge = @import("base/badge.zig").badge;
    pub const shape = @import("base/shape.zig").shape;
    pub const markdown = @import("display/markdown.zig").markdown;
    pub const kbd = @import("base/kbd.zig").kbd;
    pub const code = @import("base/code.zig").code;
    pub const codeText = @import("base/code.zig").codeText;
    pub const paragraph = @import("base/text.zig").paragraph;
    pub const prose = @import("base/text.zig").prose;
    pub const table = @import("data/table.zig").table;
    pub const columnTable = column_table.columnTable;
    pub const tableHeaderCell = @import("data/table.zig").tableHeaderCell;
    pub const tableHeaderCellScope = @import("data/table.zig").tableHeaderCellScope;
    pub const tableCell = @import("data/table.zig").tableCell;
    pub const tooltip = @import("overlay/tooltip.zig").tooltip;
    pub const tooltipScope = @import("overlay/tooltip.zig").tooltipScope;
    pub const popover = @import("overlay/popover.zig").popover;
    pub const hoverCard = @import("overlay/hover_card.zig").hoverCard;
    pub const menu = @import("overlay/menu.zig").menu;
    pub const contextMenu = @import("overlay/menu.zig").contextMenu;
    pub const dialog = @import("overlay/dialog.zig").dialog;
    pub const alertDialog = @import("overlay/dialog.zig").alertDialog;
    pub const confirmHost = @import("overlay/confirmer.zig").confirmHost;
    pub const drawer = @import("overlay/drawer.zig").drawer;
    pub const popconfirm = @import("overlay/popconfirm.zig").popconfirm;
    pub const tabs = @import("navigation/tabs.zig").tabs;
    pub const alert = @import("feedback/alert.zig").alert;
    pub const banner = @import("feedback/banner.zig").banner;
    pub const empty = @import("feedback/empty.zig").empty;
    pub const progress = @import("feedback/progress.zig").progress;
    pub const result = @import("feedback/result.zig").result;
    pub const loadingOverlay = @import("feedback/loading_overlay.zig").loadingOverlay;
    pub const loadingBar = @import("feedback/loading_bar.zig").loadingBar;
    pub const link = @import("base/link.zig").link;
    pub const list = @import("base/list.zig").list;
    pub const blockquote = @import("base/blockquote.zig").blockquote;
    pub const abbr = @import("base/abbr.zig").abbr;
    pub const em = @import("base/text.zig").em;
    pub const sub = @import("base/text.zig").sub;
    pub const sup = @import("base/text.zig").sup;
    pub const del = @import("base/text.zig").del;
    pub const ins = @import("base/text.zig").ins;
    pub const strike = @import("base/text.zig").strike;
    pub const mark = @import("base/text.zig").mark;
    pub const orderedList = @import("base/list.zig").orderedList;
    pub const avatar = @import("display/avatar.zig").avatar;
    pub const image = @import("display/image.zig").image;
    pub const avatarGroup = @import("display/avatar.zig").avatarGroup;
    pub const indicator = @import("base/indicator.zig").indicator;
    pub const userButton = @import("display/user_button.zig").userButton;
    pub const tag = @import("base/tag.zig").tag;
    pub const skeleton = @import("feedback/skeleton.zig").skeleton;
    pub const skeletonScope = @import("feedback/skeleton.zig").skeletonScope;
    pub const skeletonText = @import("feedback/skeleton.zig").skeletonText;
    pub const toaster = @import("feedback/toast.zig").toaster;
    pub const checkbox = @import("input/checkbox.zig").checkbox;
    pub const switch_ = @import("input/switch.zig").switch_;
    pub const checkboxGroup = @import("input/checkbox.zig").checkboxGroup;
    pub const radioGroup = @import("input/radio.zig").radioGroup;
    pub const field = @import("input/field.zig").field;
    pub const slider = @import("input/slider.zig").slider;
    pub const select = @import("input/select.zig").select;
    pub const multiSelect = @import("input/select.zig").multiSelect;
    pub const selectScope = @import("input/select.zig").selectScope;
    pub const multiSelectScope = @import("input/select.zig").multiSelectScope;
    pub const listbox = @import("input/listbox.zig").listbox;
    pub const multiListbox = @import("input/listbox.zig").multiListbox;
    pub const combobox = @import("input/combobox.zig").combobox;
    pub const autocomplete = @import("input/combobox.zig").autocomplete;
    pub const textarea = @import("input/textarea.zig").textarea;
    pub const characterCount = @import("input/textarea.zig").characterCount;
    pub const codeEditor = code_editor.codeEditor;
    pub const numberField = @import("input/number_field.zig").numberField;
    pub const fileDrop = file_drop.fileDrop;
    pub const fileDropScope = file_drop.fileDropScope;
    pub const numberRangeField = number_range_field.numberRangeField;
    pub const toggleGroup = @import("input/toggle_group.zig").toggleGroup;
    pub const colorPicker = @import("input/color_picker.zig").colorPicker;
    pub const colorField = @import("input/color_field.zig").colorField;
    pub const inlineEdit = @import("input/inline_edit.zig").inlineEdit;
    pub const tagsInput = @import("input/tags_input.zig").tagsInput;
    pub const splitter = @import("layout/splitter.zig").splitter;
    pub const itemList = @import("display/item_list.zig").itemList;
    pub const commandPalette = @import("overlay/command_palette.zig").commandPalette;
    pub const commands = @import("overlay/command.zig").commands;
    pub const viewport = @import("display/viewport.zig").viewport;
    pub const commandButton = @import("overlay/command.zig").commandButton;
    pub const commandPaletteScope = @import("overlay/command_palette.zig").commandPaletteScope;
    pub const treeSelect = @import("input/tree_select.zig").treeSelect;
    pub const dragHandle = @import("base/drag_handle.zig").dragHandle;
    pub const themeSwitcher = @import("layout/theme_switcher.zig").themeSwitcher;
    pub const themeSwitcherOf = @import("layout/theme_switcher.zig").themeSwitcherOf;
    pub const sortable = @import("display/sortable.zig").sortable;
    pub const sortableGroup = @import("display/sortable_group.zig").sortableGroup;
    pub const titleBar = @import("navigation/title_bar.zig").titleBar;
    pub const toolbar = @import("navigation/toolbar.zig").toolbar;
    pub const zoomControls = zoom_controls.zoomControls;
    pub const proportionBar = proportion_bar.proportionBar;
    pub const proportionBarWith = proportion_bar.proportionBarWith;
    pub const sparkline = @import("display/sparkline.zig").sparkline;
    pub const statusDot = @import("base/status_dot.zig").statusDot;
    pub const statusBadge = @import("base/badge.zig").statusBadge;
    pub const deadlineBadge = deadline_badge.deadlineBadge;
    pub const jsonViewer = json_viewer.jsonViewer;
    pub const logView = log_view.logView;
    pub const assetGrid = asset_grid.assetGrid;
    pub const gradientField = gradient_field.gradientField;
    pub const curveField = curve_field.curveField;
    pub const trackTimeline = track_timeline.trackTimeline;
    pub const workbench = @import("layout/workbench.zig").workbench;
    pub const xyChart = xy_chart.xyChart;
    pub const barChart = xy_chart.barChart;
    pub const lineChart = xy_chart.lineChart;
    pub const areaChart = xy_chart.areaChart;
    pub const comboChart = xy_chart.comboChart;
    pub const scatterChart = xy_chart.scatterChart;
    pub const diagram = @import("chart/diagram.zig").diagram;
    pub const diagramNode = @import("chart/diagram.zig").diagramNode;
    pub const diagramPortNode = @import("chart/diagram_port_node.zig").diagramPortNode;
    pub const histogramChart = xy_chart.histogramChart;
    pub const timelineChart = timeline_chart.timelineChart;
    pub const flameChart = flame_chart.flameChart;
    pub const tagToggle = @import("base/tag.zig").tagToggle;
    pub const breadcrumbs = @import("navigation/breadcrumbs.zig").breadcrumbs;
    pub const pager = @import("navigation/pager.zig").pager;
    pub const steps = @import("navigation/steps.zig").steps;
    pub const codeBlock = @import("base/code_block.zig").codeBlock;
    pub const icon = @import("base/icon.zig").icon;
    pub const spinner = @import("base/spinner.zig").spinner;

    pub fn init(allocator: std.mem.Allocator, theme: *const Theme, lang: *const Lang) Gui {
        var g: Gui = .{ .core = .init(allocator), .theme = theme, .lang = lang };
        g.setTheme(theme);
        return g;
    }

    pub fn deinit(g: *Gui) void {
        g.core.deinit();
    }

    /// 换主题：配方缓存不受影响（主题的定制叠在缓存之后）
    pub fn setTheme(g: *Gui, theme: *const Theme) void {
        g.theme = theme;
        // 记忆化子树里的属性是按旧主题合成的
        g.core.clearMemos();
        inline for (components, 0..) |C, i| g.theme_empty[i] = ui.isEmpty(@field(theme, C.Part.component));
    }

    pub fn beginFrame(g: *Gui, frame_input: ui.Input) void {
        g.core.beginFrame(frame_input);
    }

    pub fn endFrame(g: *Gui) void {
        g.core.endFrame();
    }

    /// 组件参数的前三层：主题 → provider（外到内）→ 调用方写的
    pub fn resolve(g: *Gui, comptime C: type, explicit: C.Props) C.Props {
        return g.core.resolveWith(C, g.themeLayer(C), explicit);
    }

    /// 常用组件借用没有主题或 provider 覆盖的实参，避免逐个复制整套 Div 属性。
    pub fn resolveRef(g: *Gui, comptime C: type, explicit: *const C.Props, scratch: *C.Props) *const C.Props {
        return g.core.resolveWithRef(C, g.themeLayer(C), explicit, scratch);
    }

    fn themeLayer(g: *const Gui, comptime C: type) ?*const C.Props {
        // 按行类型生成的组件（数据表）不在登记表里
        inline for (components, 0..) |K, i| if (K == C) return if (g.theme_empty[i]) null else &@field(g.theme, C.Part.component);
        return null;
    }

    /// 覆盖一棵子树里组件的属性：`const p = g.provider(.{ .button = .{ .variant = .ghost } }); defer p.end();`
    /// 补丁的写法和主题、组件参数完全一样；嵌套时内层盖外层
    pub fn provider(g: *Gui, patch: Patch) ui.ProviderScope {
        const scope = g.core.providerScope();
        inline for (components) |C| {
            if (@field(patch, C.Part.component)) |p| g.core.providePatch(C.Props, p);
        }
        return scope;
    }

    /// 记忆化子树：deps（子树用到的全部外部数据，按内容深度散列）没变、子树里没有交互时直接用上一帧的节点，
    /// 不执行这段界面代码（返回 null）；否则返回作用域，照常建、`defer m.end()`。
    /// `if (g.memo(.{ rows, filter })) |m| { defer m.end(); ...大块不常变的界面... }`
    /// 子树里读了上一帧的排版 / 滚动、要了定时重画、开着浮层时不存（每帧照常建）；外面的 provider 变了要算进 deps
    pub fn memo(g: *Gui, deps: anytype) ?Memo {
        var h: std.hash.Wyhash = .init(0x3E3);
        std.hash.autoHashStrat(&h, deps, .Deep);
        if (g.core.memoBegin(h.final())) return null;
        return .{ .core = &g.core };
    }

    pub fn t(g: *const Gui, m: Msg) []const u8 {
        return g.lang.get(m);
    }

    /// 语言包里带参数的句子：{0}、{1}……换成 args 里对应的文字（放在这一帧的分配器里）；数字参数先用 g.fmt 写成文字
    pub fn tf(g: *Gui, m: Msg, args: []const []const u8) []const u8 {
        const tpl = g.lang.get(m);
        var out: std.ArrayList(u8) = .empty;
        const a = g.core.arena();
        var i: usize = 0;
        while (i < tpl.len) {
            if (i + 2 < tpl.len and tpl[i] == '{' and tpl[i + 2] == '}' and tpl[i + 1] >= '0' and tpl[i + 1] - '0' < args.len) {
                out.appendSlice(a, args[tpl[i + 1] - '0']) catch @panic("OOM");
                i += 3;
            } else {
                out.append(a, tpl[i]) catch @panic("OOM");
                i += 1;
            }
        }
        return out.items;
    }

    // ─── 转给内核（组件代码用）───

    pub fn open(g: *Gui, comptime C: type, label: []const u8, m: *const C.Props, parts: *const std.enums.EnumArray(C.Part, ui.Div)) ui.El(C) {
        return g.core.open(C, label, m, parts);
    }
    pub fn recipeParts(g: *Gui, comptime R: type, comptime r: *const R, sel: R.Selection) *const std.enums.EnumArray(R.Part, ui.Div) {
        return g.core.recipeParts(R, r, sel);
    }
    pub fn provide(g: *Gui, comptime T: type, value: T) void {
        g.core.provide(T, value);
    }
    pub fn state(g: *Gui, comptime T: type, id: u64, init_value: T) *T {
        return g.core.state(T, id, init_value);
    }
    pub fn key(g: *Gui, k: anytype) *Gui {
        _ = g.core.key(k);
        return g;
    }
    pub fn fmt(g: *Gui, comptime f: []const u8, args: anytype) []const u8 {
        return g.core.fmt(f, args);
    }
    pub fn input(g: *const Gui) *const ui.Input {
        return &g.core.input;
    }
    pub fn gpa(g: *const Gui) std.mem.Allocator {
        return g.core.gpa;
    }
    pub fn nodes(g: *Gui) []ui.Node {
        return g.core.nodes.items;
    }
};

test {
    _ = @import("tests.zig");
    _ = theme_file;
    _ = button;
    _ = button_group;
    _ = card;
    _ = collapsible;
    _ = accordion;
    _ = descriptions;
    _ = animated_number;
    _ = stat;
    _ = proportion_bar;
    _ = property;
    _ = sparkline;
    _ = deadline_badge;
    _ = json_viewer;
    _ = log_view;
    _ = asset_grid;
    _ = gradient_field;
    _ = curve_field;
    _ = track_timeline;
    _ = workbench;
    _ = chart_scale;
    _ = chart_frame;
    _ = xy_chart;
    _ = diagram;
    _ = csv;
    _ = @import("chart/curve.zig");
    _ = @import("chart/diagram_route.zig");
    _ = diagram_port_node;
    _ = timeline_chart;
    _ = flame_chart;
    _ = timeline;
    _ = scroll_area;
    _ = resize_handle;
    _ = app_shell;
    _ = grid;
    _ = aspect_ratio;
    _ = nav_list;
    _ = nav_bar;
    _ = table_of_contents;
    _ = copy_button;
    _ = code_block;
    _ = badge;
    _ = shape;
    _ = markdown;
    // 这些文件以前没在这里引用：只有别的测试碰巧用到它们的函数时才编译它们的测试（list.zig 的测试因此坏了很久没人知道）
    _ = text_field;
    _ = virtual_list;
    _ = property_grid;
    _ = icon;
    _ = spinner;
    _ = heading;
    _ = flex;
    _ = separator;
    _ = list;
    _ = blockquote;
    _ = abbr;
    _ = choice;
    _ = number_range_field;
    _ = status_dot;
    _ = lucide;
    _ = kbd;
    _ = code;
    _ = table;
    _ = column_table;
    _ = data_table;
    _ = tooltip;
    _ = popover;
    _ = hover_card;
    _ = menu;
    _ = dialog;
    _ = drawer;
    _ = popconfirm;
    _ = tabs;
    _ = alert;
    _ = banner;
    _ = empty;
    _ = progress;
    _ = result;
    _ = indicator;
    _ = user_button;
    _ = tree;
    _ = listbox;
    _ = combobox;
    _ = loading_overlay;
    _ = loading_bar;
    _ = link;
    _ = avatar;
    _ = image;
    _ = tag;
    _ = skeleton;
    _ = toast;
    _ = @import("input/checkbox.zig");
    _ = @import("input/switch.zig");
    _ = @import("input/radio.zig");
    _ = field;
    _ = slider;
    _ = select;
    _ = textarea;
    _ = code_editor;
    _ = confirmer;
    _ = number_field;
    _ = file_drop;
    _ = toggle_group;
    _ = color;
    _ = color_picker;
    _ = color_field;
    _ = inline_edit;
    _ = tags_input;
    _ = splitter;
    _ = item_list;
    _ = command_palette;
    _ = command;
    _ = history;
    _ = viewport;
    _ = tree_select;
    _ = drag_handle;
    _ = theme_switcher;
    _ = sortable;
    _ = @import("display/sortable_group.zig");
    _ = title_bar;
    _ = toolbar;
    _ = zoom_controls;
    _ = breadcrumbs;
    _ = pager;
    _ = steps;
    _ = text;
}
