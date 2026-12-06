//! 属性的取值：全部是档位 / token 枚举，0 号成员 `unset` 表示"没写"（合并时不覆盖）。
//! 具体数值（像素、字号的倍数、RGBA）只在 `raw` 分组里出现；组件库能用（对面写死的值照写），但先找档位。

pub const Space = enum(u4) { unset, none, xxs, xs, sm, md, lg, xl, xxl };
/// 尺寸档位，三类：
/// - 随字号缩放的（em，`Metrics.size_em`）：xxs～xl 是控件里的小件（圆点、图标、行内小按钮、标记的高），
///   control 是单行控件的高（按字号档取，`Metrics.control`）；
/// - 页面级的（rem 的倍数，`Metrics.size_rem`；rem 是子树的基准字号 `text.rem`，不随所在文字变，
///   但哪个容器写了 text.rem 就从那里往下换；根默认 lg 16px）：bar 顶栏高、rail 图标栏宽、aside / sidebar 两侧栏宽、
///   page_xs～page_xxl 内容的最大宽（同 vue-tsx-pro 的 sizes 和 AppShell 的常量）；item_sm / item_md / item_lg 是网格自动换列时
///   一项的最小宽（layout.min_item；9rem、14rem、16rem，同 vue-tsx-pro 文档和 Grid 示例里的值）；
/// - 特殊的：auto、fill（占满父级）、none（0：Flex 的 grow 要把最小尺寸设成 0，才能缩到比内容窄）、
///   line（一条细边框的宽，和 border 的 xxs 一样，不随字号缩放：分隔线的粗细）。
pub const Size = enum(u5) {
    unset,
    auto,
    fill,
    none,
    line,
    control,
    xxs,
    xs,
    sm,
    md,
    lg,
    xl,
    bar,
    rail,
    aside,
    sidebar,
    page_xs,
    page_sm,
    page_md,
    page_lg,
    page_xl,
    page_xxl,
    item_sm,
    item_md,
    item_lg,

    /// 页面级的档（rem 的倍数）：bar 往后都是
    pub fn isRem(s: Size) bool {
        return @intFromEnum(s) >= @intFromEnum(Size.bar);
    }
};
/// 个数（网格的列数、跨几行）：`.of(n)`，0 是没写
pub const Count = enum(u8) {
    unset = 0,
    _,

    pub fn of(n: u8) Count {
        return @enumFromInt(n);
    }
    pub fn value(c: Count) u8 {
        return @intFromEnum(c);
    }
};
/// 网格项目跨几列：`.of(n)`，或 full 占满一整行（从第一列到最后一列）
pub const Span = enum(u8) {
    unset = 0,
    full = 255,
    _,

    pub fn of(n: u8) Span {
        return @enumFromInt(n);
    }
    pub fn value(s: Span) u8 {
        return @intFromEnum(s);
    }
};
/// 网格的列怎么分宽：equal 等宽（repeat(n, minmax(0, 1fr))，默认）、auto 按内容（repeat(n, auto)，富余平分）、
/// table 按内容且富余像 HTML 表格那样按各列内容宽的比例分（静态表格用）
pub const Tracks = enum(u4) { unset, equal, auto, table };
/// 网格自动放置的方向（grid-auto-flow）；dense 回填前面留下的空位（顺序可能变）
pub const Flow = enum(u4) { unset, row, column, row_dense, column_dense };
/// 圆角档（同 vue-tsx-pro radii，随字号缩放）：xs 控件内的小元素、sm 标签、md 按钮输入框、lg 卡片浮层、xl 对话框、full 全圆
pub const Radius = enum(u4) { unset, none, xs, sm, md, lg, xl, full };
pub const Direction = enum(u4) { unset, row, column };
/// 交叉轴对齐（align_items / align_self）和主轴分布（justify）共用：baseline 只对交叉轴、between / around / evenly 只对主轴有意义
pub const Align = enum(u4) { unset, start, center, end, stretch, between, around, evenly, baseline };
pub const Switch = enum(u4) { unset, off, on };
pub const Aspect = enum(u4) { unset, square, video, wide };
pub const Position = enum(u4) { unset, flow, absolute };
/// 层：raised / overlay / top 的节点脱离父节点的文档流，靠父节点放（见 placement），画在低层上面、先参与命中
pub const Layer = enum(u4) { unset, base, raised, overlay, top };
/// 浮层靠父节点放在哪里（同 vue-tsx-pro 的 FloatingPlacement：一侧 + 对齐，start / end 是逻辑方向）；center 是在视口里居中（对话框），
/// screen_* 是贴着视口的六个位置（通知区域：不管在哪里建，都贴着窗口的角或边的中间）。空间不够时自动翻到对侧，见 ui/floating.zig
pub const Placement = enum(u5) { unset, bottom_start, bottom, bottom_end, top_start, top, top_end, right_start, right, right_end, left_start, left, left_end, center, screen_top_start, screen_top, screen_top_end, screen_bottom_start, screen_bottom, screen_bottom_end };
pub const Overflow = enum(u4) { unset, visible, clip, scroll_x, scroll_y, scroll };

/// 字号档；code 是相对档：父级字号的 0.9 倍（等宽字体的字面显得大，代码比周围的文字略小，同 vue-tsx-pro 代码块的 0.9em）
pub const TextSize = enum(u4) { unset, xs, sm, md, lg, xl, xxl, xxxl, code };
/// 字重（同 vue-tsx-pro fontWeights）：light 300、regular 400（对面叫 normal）、medium 500、semibold 600、bold 700
pub const Weight = enum(u4) { unset, light, regular, medium, semibold, bold };
pub const Family = enum(u4) { unset, ui, mono };
/// 行高（同 vue-tsx-pro lineHeights）：none 1 图标、单行徽标，tight 1.25 单行控件、标题，snug 1.375 紧凑的多行，normal 1.5 正文，relaxed 1.75 长文
pub const LineHeight = enum(u4) { unset, none, tight, snug, normal, relaxed };
/// 字距（同 vue-tsx-pro letterSpacings，字号的倍数）：tighter -0.02 大标题、tight -0.01 小标题、normal 0 正文、
/// wide 0.02 小字号的标签、wider 0.05 全大写的英文标签；没写继承
pub const LetterSpacing = enum(u4) {
    unset,
    tighter,
    tight,
    normal,
    wide,
    wider,

    pub fn em(s: LetterSpacing) f32 {
        return switch (s) {
            .unset, .normal => 0,
            .tighter => -0.02,
            .tight => -0.01,
            .wide => 0.02,
            .wider => 0.05,
        };
    }
};
pub const TextAlign = enum(u4) { unset, start, center, end };
/// 换行的风格（同 CSS text-wrap-style）：auto 贪心；pretty 最后一行不只剩一个字（一个词）；balance 各行长度均衡（标题）
pub const WrapStyle = enum(u4) { unset, auto, pretty, balance };

pub const Elevation = enum(u4) { unset, none, sm, md, lg };
/// 焦点环画在哪（同 vue-tsx-pro focusRingStyles）：outside 离边框 2px（默认，visible / tight），within 压住 1px 的边框（输入框外壳），
/// inset 画在元素里面（外层会裁掉外面的环：滚动区、标签页面板）
pub const RingPlace = enum(u4) { unset, outside, within, inset };
pub const Opacity = enum(u4) { unset, full, muted, disabled, hidden };
/// 文字的装饰线：dotted 是点状下划线（缩写，和链接的实线分开）
pub const Decoration = enum(u4) { unset, none, underline, strikethrough, dotted };
/// 边框画在哪几边（没写是四边）：x 是左右、y 是上下；只有一边的：顶栏的下边线、侧栏的竖线、表格的行线
pub const Sides = enum(u4) {
    unset,
    all,
    top,
    right,
    bottom,
    left,
    x,
    y,
    /// 上边和左边（表格样式的单元格：每格画上、起始边的线，外框由容器画）
    top_left,

    pub fn has(s: Sides, comptime side: enum { top, right, bottom, left }) bool {
        return switch (s) {
            .unset, .all => true,
            .x => side == .left or side == .right,
            .y => side == .top or side == .bottom,
            .top_left => side == .top or side == .left,
            .top => side == .top,
            .right => side == .right,
            .bottom => side == .bottom,
            .left => side == .left,
        };
    }
};
/// 滚动容器的浮层滚动条什么时候显示（见 scrollbar.zig）：没写就是 hover
pub const ScrollbarMode = enum(u4) { unset, hover, scroll, always, none };
/// 矢量图标的线宽档（图标画布的单位，同 vue-tsx-pro strokeWidths）
pub const Stroke = enum(u4) { unset, xs, sm, md, lg, xl };
/// 矢量图标转多少（顺时针）：展开时向下的箭头朝上（half）、朝行尾的箭头朝下（quarter）
pub const Rotate = enum(u4) { unset, none, quarter, half, three_quarters };

pub const Color = enum(u8) {
    unset,
    transparent,
    /// 这个节点的文字色（同 CSS 的 currentColor）：底色、边框写它就跟着文字色走（列表的圆点）；写在文字色上就是继承
    current,
    background,
    surface,
    surface_alt,
    /// 浮起的表面（elevated 卡片、浮层；同 vue-tsx-pro surfaceRaised）
    surface_raised,
    /// 半透明表面：吸顶的顶栏（页面背景加 80% 不透明，同 vue-tsx-pro surfaceTranslucent）
    surface_translucent,
    /// 罩在内容上的表面：表面色 70% 不透明（加载遮罩，同 vue-tsx-pro LoadingOverlay 的 color-mix(surface 70%)）
    surface_veil,
    fill,
    fill_hover,
    border,
    /// 淡一档的边框：分隔线、卡片里的分区
    border_muted,
    /// 强调的边框：复选框、单选的外圈，关着的开关轨道（同 vue-tsx-pro borderStrong）；悬停时混进一点正文色
    border_strong,
    border_strong_hover,
    /// 模态遮罩（同 vue-tsx-pro overlay：亮色 40%、暗色 60% 的黑）
    backdrop,
    /// 选中文字的底色（同 vue-tsx-pro selection：indigo 5）
    selection,
    /// 高亮标记的底色：搜索命中、Mark（同 vue-tsx-pro highlight：amber 4）
    highlight,
    /// 骨架屏的底色：正文色的 9%（同 vue-tsx-pro Skeleton：叠在任何表面上都深一档）；扫光是它再叠一层
    skeleton,
    /// 色块的内描边：正文色的 14%（同 vue-tsx-pro swatchStyles.ring：亮色、暗色主题里都看得见色块的边界）
    swatch_ring,
    text,
    text_muted,
    inverse_surface,
    inverse_text,
    // 每个色调一组（与 vue-tsx-pro 的 token 同名）：实底、悬停、对比字色、浅底、浅底悬停、文字、描边
    neutral,
    neutral_hover,
    neutral_contrast,
    neutral_soft,
    neutral_soft_hover,
    neutral_text,
    neutral_border,
    accent,
    accent_hover,
    accent_contrast,
    accent_soft,
    accent_soft_hover,
    accent_text,
    accent_border,
    info,
    info_hover,
    info_contrast,
    info_soft,
    info_soft_hover,
    info_text,
    info_border,
    success,
    success_hover,
    success_contrast,
    success_soft,
    success_soft_hover,
    success_text,
    success_border,
    warning,
    warning_hover,
    warning_contrast,
    warning_soft,
    warning_soft_hover,
    warning_text,
    warning_border,
    danger,
    danger_hover,
    danger_contrast,
    danger_soft,
    danger_soft_hover,
    danger_text,
    danger_border,
    // 代码高亮（vue-tsx-pro 的 code* token：在代码块背景上都满足 4.5:1）：关键字、字符串、数字和常量、函数名、类型、注释、属性名（JSON 的键）
    code_keyword,
    code_string,
    code_number,
    code_function,
    code_type,
    code_comment,
    /// 标签名（HTML、JSX）：crimson 11（同 vue-tsx-pro codeTag）
    code_tag,
    code_attribute,
    /// 代码块 diff 的新增行、删除行底色（vue-tsx-pro codeInserted / codeDeleted）
    code_inserted,
    code_deleted,
    // 代码编辑器的语义类别（对照 IDEA 配色方案的 DEFAULT_* 属性；ZLS 的语义标记映射到这里，Rider 主题包转换时也对这张表）。
    // 自己定的（用户 2026-12-04 让无人值守时自行决断）：默认主题里参数、局部变量、运算符和正文同色（同 IDEA 默认）
    /// 代码的默认文字色（IDEA 的 TEXT / DEFAULT_IDENTIFIER）
    code_text,
    /// 字符串里的转义（DEFAULT_VALID_STRING_ESCAPE）
    code_escape,
    /// 常量（DEFAULT_CONSTANT；true、null、全大写的常量）
    code_constant,
    /// 文档注释（DEFAULT_DOC_COMMENT；Zig 的 /// 和 //!）
    code_doc_comment,
    code_parameter,
    code_local,
    /// 字段、结构体成员（DEFAULT_INSTANCE_FIELD）
    code_field,
    /// 容器级的变量和常量声明（DEFAULT_GLOBAL_VARIABLE）
    code_global,
    /// 命名空间 / 模块（@import 得到的）
    code_namespace,
    code_enum_member,
    /// 内建函数（@import、@intCast）和预定义符号（DEFAULT_PREDEFINED_SYMBOL）
    code_builtin,
    code_label,
    code_operator,
    /// 括号、逗号、分号、点
    code_punctuation,
    // 代码编辑器各处的颜色（IDEA 配色方案的 colors）
    editor_background,
    /// 行号栏底色（GUTTER_BACKGROUND）
    editor_gutter,
    editor_line_number,
    editor_line_number_current,
    /// 光标所在行的底色（CARET_ROW_COLOR）
    editor_caret_row,
    /// 行号栏的版本控制标记：新增、修改、删除的行（ADDED / MODIFIED / DELETED_LINES_COLOR）
    editor_vcs_added,
    editor_vcs_modified,
    editor_vcs_deleted,
    /// 光标所在标识符的用法、写入处的底色（IDENTIFIER_UNDER_CARET / WRITE_IDENTIFIER_UNDER_CARET_ATTRIBUTES 的背景）
    editor_usage,
    editor_usage_write,
    // 图表的系列色（vue-tsx-pro 的 chart1～chart8）：系列默认按顺序取，第一个同品牌色
    chart1,
    chart2,
    chart3,
    chart4,
    chart5,
    chart6,
    chart7,
    chart8,
};

/// help 是带问号的箭头（缩写：停上去看全称）；move 是四向箭头（拖动对话框的标题栏）；
/// resize_nwse / resize_nesw 是斜向的改大小（浮动窗口的右下、左下角）；copy 是箭头加小加号（双击会加一项：渐变条）
pub const Cursor = enum(u8) { unset, default, pointer, text, grab, grabbing, resize_x, resize_y, resize_nwse, resize_nesw, not_allowed, busy, crosshair, help, move, copy };
pub const ArrowNav = enum(u4) { unset, none, horizontal, vertical, both };
/// Tab 顺序：不用任意数字，只分几档
pub const TabStop = enum(u4) { unset, skip, first, normal, last };
pub const FocusScope = enum(u4) { unset, none, modal, select };
pub const WindowHit = enum(u4) { unset, none, drag, maximize_button };

/// 读屏角色（同 ARIA）。text 是静态文字（没写角色的文字叶子在无障碍树里就是它），window 只给无障碍树的根；
/// list / listitem 是界面里的条目列表（ItemList，不是选择用的 listbox）；banner / navigation / main / complementary / contentinfo 是地标（顶栏、导航、正文、辅助栏、页脚，读屏能按地标跳）
pub const Role = enum(u8) { unset, none, group, button, link, checkbox, radio, @"switch", textbox, slider, spinbutton, combobox, listbox, option, menu, menuitem, menuitemcheckbox, menuitemradio, toolbar, dialog, alertdialog, tab, tabpanel, tree, treeitem, grid, row, cell, columnheader, heading, image, status, alert, progressbar, meter, tooltip, separator, text, window, banner, navigation, main, complementary, contentinfo, region, list, listitem, tablist, table, rowheader };
pub const Live = enum(u4) { unset, off, polite, assertive };
/// 标题的级别（h1～h6）：读屏按级别跳、本页目录按它收集和缩进
pub const Level = enum(u4) {
    unset,
    h1,
    h2,
    h3,
    h4,
    h5,
    h6,

    pub fn of(n: u3) Level {
        return @enumFromInt(@min(@max(n, 1), 6));
    }
    /// 1～6；没写是 0
    pub fn number(l: Level) u3 {
        return @intCast(@intFromEnum(l));
    }
};
/// 三态（读屏的勾选、展开、选中）
pub const Tri = enum(u4) { unset, no, yes, mixed };

pub const Transition = enum(u4) { unset, none, colors, all };
pub const Duration = enum(u4) { unset, instant, fast, normal, slow };
pub const Easing = enum(u4) { unset, standard, enter, exit };
/// 进入效果：fade 淡入、scale 从 96% 放大、slide_up / slide_down 滑动 8 像素（弹层）；
/// from_start / from_end / from_top / from_bottom 是整块从那一边外滑进来（贴边的抽屉）
pub const Effect = enum(u4) { unset, none, fade, scale, slide_up, slide_down, from_start, from_end, from_top, from_bottom };
