//! 属性模型：所有组件都从 Div 搭起来；属性按"改了要付什么代价"分成六组，加上状态样式和逃生舱：
//!
//! | 组 | 改了要做什么 |
//! |---|---|
//! | `layout` | 重新排版 |
//! | `look` | 只重画（状态样式只能改这组的子集，类型上就改不了排版） |
//! | `text` | 重新排文字（文字颜色在 look.foreground） |
//! | `input` | 改输入路由 |
//! | `a11y` | 改读屏树 |
//! | `motion` | 改动画 |
//!
//! 约定：每个属性都能表示"没写"——枚举的 `unset`、可空的 null，或者是分组 / 组合值。所以合并只有一个函数 `apply`。
//! 类型运算 `Omit` / `Extend` 对应 TypeScript 的 Omit 和交叉类型：组件去掉自己管的属性、再拼上自己的参数。
const std = @import("std");
const t = @import("tokens.zig");
const Type = std.lang.Type;

// ───────────── 组合值：每条边 / 每个角 ─────────────

/// 简写组：组名和它盖住的两个具体字段（四条边的 x 盖住 left、right；四个角的 top 盖住 top_left、top_right）
const Group = struct { []const u8, [2][]const u8 };

/// 按 CSS 简写的规则合并：后写的 all 盖掉之前更具体的写法，后写的组盖掉之前组里的具体字段
fn mergeShorthand(comptime groups: [2]Group, self: anytype, o: @TypeOf(self.*)) void {
    if (isSet(o.all)) self.* = .{ .all = o.all };
    inline for (groups) |g| if (isSet(@field(o, g[0]))) {
        @field(self, g[0]) = @field(o, g[0]);
        inline for (g[1]) |s| @field(self, s) = .unset;
    };
    inline for (groups) |g| inline for (g[1]) |s| if (isSet(@field(o, s))) {
        @field(self, s) = @field(o, s);
    };
}

/// 整组按字节合并之后的修正（同 mergeShorthand 的规则）
fn fixShorthand(comptime groups: [2]Group, self: anytype, o: @TypeOf(self.*)) void {
    if (isSet(o.all)) inline for (@typeInfo(@TypeOf(o)).@"struct".field_names) |name| {
        if (comptime !std.mem.eql(u8, name, "all")) {
            if (!isSet(@field(o, name))) @field(self, name) = .unset;
        }
    };
    inline for (groups) |g| if (isSet(@field(o, g[0]))) inline for (g[1]) |s| {
        if (!isSet(@field(o, s))) @field(self, s) = .unset;
    };
}

/// 四条边：`.{ .all = .md }`、`.{ .x = .lg, .y = .sm }`、`.{ .top = .xs }`。
/// 合并按 CSS 简写的规则：后写的 all 盖掉之前更具体的写法，后写的 x 盖掉之前的 left / right。
pub fn Edges(comptime T: type) type {
    return struct {
        all: T = .unset,
        x: T = .unset,
        y: T = .unset,
        top: T = .unset,
        right: T = .unset,
        bottom: T = .unset,
        left: T = .unset,

        const Self = @This();
        const groups: [2]Group = .{ .{ "x", .{ "left", "right" } }, .{ "y", .{ "top", "bottom" } } };

        pub fn mergeFrom(self: *Self, o: Self) void {
            mergeShorthand(groups, self, o);
        }

        pub fn fixAfterMerge(self: *Self, o: Self) void {
            fixShorthand(groups, self, o);
        }

        /// 某一边最终的值：这一边 > 所在的轴 > all
        pub fn get(self: Self, comptime side: enum { top, right, bottom, left }) T {
            const own = @field(self, @tagName(side));
            if (isSet(own)) return own;
            const axis = switch (side) {
                .left, .right => self.x,
                .top, .bottom => self.y,
            };
            return if (isSet(axis)) axis else self.all;
        }
    };
}

/// 四个角：`.{ .all = .md }`、`.{ .top = .md }`（上面两个角）、`.{ .top_left = .lg }`
pub fn Corners(comptime T: type) type {
    return struct {
        all: T = .unset,
        top: T = .unset,
        bottom: T = .unset,
        top_left: T = .unset,
        top_right: T = .unset,
        bottom_left: T = .unset,
        bottom_right: T = .unset,

        const Self = @This();
        const groups: [2]Group = .{ .{ "top", .{ "top_left", "top_right" } }, .{ "bottom", .{ "bottom_left", "bottom_right" } } };

        pub fn mergeFrom(self: *Self, o: Self) void {
            mergeShorthand(groups, self, o);
        }

        pub fn fixAfterMerge(self: *Self, o: Self) void {
            fixShorthand(groups, self, o);
        }
    };
}

// ───────────── 六个分组 ─────────────

/// 改了要重新排版
pub const Layout = struct {
    width: t.Size = .unset,
    height: t.Size = .unset,
    min_width: t.Size = .unset,
    min_height: t.Size = .unset,
    max_width: t.Size = .unset,
    max_height: t.Size = .unset,
    aspect: t.Aspect = .unset,
    padding: Edges(t.Space) = .{},
    margin: Edges(t.Space) = .{},
    gap: t.Space = .unset,
    row_gap: t.Space = .unset,
    direction: t.Direction = .unset,
    align_items: t.Align = .unset,
    justify: t.Align = .unset,
    wrap: t.Switch = .unset,
    align_self: t.Align = .unset,
    grow: t.Switch = .unset,
    shrink: t.Switch = .unset,
    position: t.Position = .unset,
    inset: Edges(t.Space) = .{},
    overflow: t.Overflow = .unset,
    /// 孩子相连（按钮组、输入框 + 按钮）：相邻一侧没有圆角、边框叠成一条
    attached: t.Switch = .unset,
    /// 段落：孩子按行内排（文字片段跨片段折行、按基线对齐，有自己排版的孩子当一个字），见 ui/inline_flow.zig。
    /// 方向、对齐、间距这些弹性盒的属性对孩子不起作用
    inline_flow: t.Switch = .unset,
    /// 网格容器：列数。写了它或 min_item 就是网格容器（direction、wrap 不再起作用）
    columns: t.Count = .unset,
    /// 网格容器：columns 的列怎么分宽（没写是等宽；auto 按内容，同表格）
    tracks: t.Tracks = .unset,
    /// 网格容器：按宽度自动换列，每项至少这么宽（容器更窄时单列、不溢出）；项目比放得下的列少时空列收起、各项拉宽占满。
    /// 和 columns 都写时以它为准
    min_item: t.Size = .unset,
    /// 网格容器（min_item 自动换列时）：空列也留着（同 CSS repeat(auto-fill)），格子宽度不随项目数变：几组上下排时各组的格子对齐
    auto_fill: t.Switch = .unset,
    /// 网格容器（min_item 自动换列时）：均衡列数，最后一行最多空一格（4 项放得下 3 列 → 2 列；6 项放得下 4 列 → 3 列，
    /// 同 vue-tsx-pro Grid 的 balanced）。按上一帧的宽度算，宽度变了再排一帧
    balanced: t.Switch = .unset,
    /// 网格容器：自动放置的方向
    flow: t.Flow = .unset,
    /// 网格容器：格子里行内方向的对齐（justify-items，没写是拉伸；块方向用 align_items）
    justify_items: t.Align = .unset,
    /// 网格项目：跨几列
    span: t.Span = .unset,
    /// 网格项目：跨几行
    row_span: t.Count = .unset,
    layer: t.Layer = .unset,
    placement: t.Placement = .unset,
    /// 把自己推到主轴的结束边（同 CSS 的 margin-inline-start: auto：勾选项结束边的价格、工具栏右侧的一组）
    push_end: t.Switch = .unset,
    /// 浮层的根：画一个指向锚点的小箭头（0.625em，底色、边框跟着浮层；离锚点多留出箭头的高度）
    arrow: t.Switch = .unset,
};

/// 边框：width 是各边的宽（借用间距的档位名）；width_bottom 单独改底边（按键的底边粗一档，同 vue-tsx-pro Kbd）
pub const Border = struct {
    width: t.Space = .unset,
    color: t.Color = .unset,
    sides: t.Sides = .unset,
    width_bottom: t.Space = .unset,
    /// 虚线沿外框走，间距随边框宽度缩放。
    dashed: t.Switch = .unset,
};

/// 改了只重画（边框宽度例外：它占空间，所以状态样式里没有宽度）
pub const Look = struct {
    background: t.Color = .unset,
    foreground: t.Color = .unset,
    border: Border = .{},
    radius: Corners(t.Radius) = .{},
    shadow: t.Elevation = .unset,
    /// 外面一圈 1px 的这个颜色（同 CSS box-shadow: 0 0 0 1px，不占空间）：叠放的头像、角标用页面底色和下面的东西分开
    halo: t.Color = .unset,
    ring: t.Color = .unset,
    /// 焦点环画在哪（没写是 outside）
    ring_place: t.RingPlace = .unset,
    opacity: t.Opacity = .unset,
    decoration: t.Decoration = .unset,
    /// 矢量图标的线宽
    stroke: t.Stroke = .unset,
    /// 矢量图标转多少（变化时 120ms 过渡，同 vue-tsx-pro disclosureStyles）
    rotate: t.Rotate = .unset,
    /// 滚动容器的浮层滚动条什么时候显示（没写是 hover）
    scrollbar: t.ScrollbarMode = .unset,

    /// 叠上某个状态的样式
    pub fn withState(self: Look, s: LookState) Look {
        var out = self;
        apply(&out, s); // 同名字段直接盖
        if (isSet(s.border_color)) out.border.color = s.border_color;
        return out;
    }
};

/// 状态样式能改的：look 里不影响排版的那部分
pub const LookState = struct {
    background: t.Color = .unset,
    foreground: t.Color = .unset,
    border_color: t.Color = .unset,
    shadow: t.Elevation = .unset,
    ring: t.Color = .unset,
    opacity: t.Opacity = .unset,
    decoration: t.Decoration = .unset,
    /// 展开时箭头翻转（open 状态）
    rotate: t.Rotate = .unset,
};

/// 改了要重新排文字
pub const Text = struct {
    size: t.TextSize = .unset,
    /// 这棵子树的基准字号（页面级尺寸 bar、sidebar、page_* 按它的倍数算，相当于 CSS 的 rem）。
    /// 和网页不同：不是固定在根节点，哪个容器（provider 的范围）写了就从那里往下换基准；没写继承父节点，根是 `Metrics.rem`
    rem: t.TextSize = .unset,
    weight: t.Weight = .unset,
    family: t.Family = .unset,
    /// 斜体（Em）：字体有斜体就用它（Segoe UI Italic），没有的（中文）画成倾斜 0.25 的斜体（同 Chrome）；没写继承
    italic: t.Switch = .unset,
    line_height: t.LineHeight = .unset,
    @"align": t.TextAlign = .unset,
    wrap: t.Switch = .unset,
    /// 换行的风格（pretty / balance）；没写继承
    wrap_style: t.WrapStyle = .unset,
    truncate: t.Switch = .unset,
    /// 最多显示几行，超出的在最后一行末尾省略（没写不限；只管这个节点，不继承）
    line_clamp: ?u8 = null,
    /// 等宽数字（OpenType tnum）：金额、计数上下对齐；没写继承
    tabular: t.Switch = .unset,
    /// 字距（每个字后面加多少，同 CSS letter-spacing）；没写继承
    letter_spacing: t.LetterSpacing = .unset,
    selectable: t.Switch = .unset,
};

/// 怎么接受输入（事件结果在组件的返回值里）
pub const Input = struct {
    focusable: t.Switch = .unset,
    focus_when_disabled: t.Switch = .unset,
    /// off：按在它（或它的子树）上时焦点不动（同网页里 pointerdown 时 preventDefault）：下拉选项、选项弹层，
    /// 焦点一直留在触发框上
    focus_on_press: t.Switch = .unset,
    /// 控件自行处理滚轮和捏合，不把这次滚轮交给外层滚动容器（画布、视口）。
    capture_wheel: t.Switch = .unset,
    autofocus: t.Switch = .unset,
    tab_stop: t.TabStop = .unset,
    arrow_nav: t.ArrowNav = .unset,
    /// 方向键导航到头时绕到另一头（菜单、单选组；工具栏不绕，同 WAI-ARIA 的习惯）
    arrow_loop: t.Switch = .unset,
    cursor: t.Cursor = .unset,
    cursor_pressed: t.Cursor = .unset,
    passthrough: t.Switch = .unset,
    /// 部件的交互状态（悬停、按下、焦点环、不可用、选中、打开）跟着父部件（一层层到组件的根）：整块可点的控件里，
    /// 方框、轨道在指针停在文字上时也显示悬停、键盘聚焦时画焦点环（同网页里悬停 label 时它的控件也是 :hover）
    follow_parent: t.Switch = .unset,
    /// 子树看得见，但点不到、不能聚焦（同 HTML 的 inert）：骨架屏包着的内容
    inert: t.Switch = .unset,
    disabled: t.Switch = .unset,
    scope: t.FocusScope = .unset,
    window: t.WindowHit = .unset,
};

/// 读屏和 agent 看到的
pub const A11y = struct {
    role: t.Role = .unset,
    label: ?[]const u8 = null,
    description: ?[]const u8 = null,
    live: t.Live = .unset,
    hidden: t.Switch = .unset,
    required: t.Switch = .unset,
    invalid: t.Switch = .unset,
    busy: t.Switch = .unset,
    /// 密码框：读屏按密码处理（UIA IsPassword，不念输入的字符）
    password: t.Switch = .unset,
    expanded: t.Tri = .unset,
    selected: t.Tri = .unset,
    /// 选择容器可以多选（同 aria-multiselectable；列表、树、资源网格）
    multiselectable: t.Switch = .unset,
    current: @import("platform").a11y.Current = .unset,
    checked: t.Tri = .unset,
    value_text: ?[]const u8 = null,
    /// 标题的级别（角色是 heading 时）
    level: t.Level = .unset,
    /// 整个集合中的序号（从 1 起）、同级总数；虚拟列表包括尚未建界面的各项。
    position_in_set: ?i32 = null,
    size_of_set: ?i32 = null,
    /// 树项的深度，从 1 起；和限于 1～6 的标题级别分别存储。
    hierarchy_level: ?i32 = null,
};

/// 动画；减少动效时内核把时长当 instant
pub const Motion = struct {
    transition: t.Transition = .unset,
    duration: t.Duration = .unset,
    easing: t.Easing = .unset,
    enter: t.Effect = .unset,
    exit: t.Effect = .unset,
    /// 一直匀速转（加载指示）；减少动效时转慢一倍（不停：转本身就是“还在加载”）
    spin: t.Switch = .unset,
    /// 按下时的波纹（从按下处扩散、松开后淡出）；不可用时没有
    ripple: t.Switch = .unset,
    /// 骨架屏的扫光：一道光带从起始边扫到结束边（2 秒一轮，1.4 秒扫过、停 0.6 秒；光带是底色再叠一层），
    /// 延迟见 raw.shimmer_delay；减少动效时不扫
    shimmer: t.Switch = .unset,
    /// 排版位置变了就从旧位置移过去（同网页的 FLIP 布局动画：叠放的通知展开收起、前面的一项删掉后面的上移）；
    /// 时长、缓动按 duration / easing（没写是 normal、standard）。位置按扣掉祖先滚动偏移的坐标算，滚动、窗口变大小不动画；
    /// 只移位置，尺寸直接变；减少动效时直接到位
    layout: t.Switch = .unset,
};

/// 状态样式：只能改 look 的子集，悬停、按下不会重新排版
pub const States = struct {
    hover: LookState = .{},
    pressed: LookState = .{},
    focus: LookState = .{},
    selected: LookState = .{},
    disabled: LookState = .{},
    open: LookState = .{},
};

/// 逃生舱：具体数值（像素、字号的倍数）和颜色。组件库的配方也能用（用户 2026-12-01 定：对面写死的值照写），尽量先用档位
pub const Raw = struct {
    width_px: ?f32 = null,
    height_px: ?f32 = null,
    /// 最小宽度（逻辑像素）：写了就盖过 layout.min_width
    min_width_px: ?f32 = null,
    /// 最小高度（逻辑像素）：写了就盖过 layout.min_height
    min_height_px: ?f32 = null,
    /// 最大高度（逻辑像素）：写了就盖过 layout.max_height（下拉弹层按视口剩余的空间限高）
    max_width_px: ?f32 = null,
    max_height_px: ?f32 = null,
    /// 最小、最大高度（当前字号的倍数：多行文本框的 rows / max_rows 行）：写了就盖过 layout 的（像素的优先）
    min_height_em: ?f32 = null,
    max_height_em: ?f32 = null,
    /// 网格自动换列时一项的最小宽（当前字号的倍数，同对面 Grid 的 minItemWidth="14em"）：写了就盖过 layout.min_item
    min_item_em: ?f32 = null,
    /// 任意数量的跨行，用于静态明细表的大分组。
    row_span: ?u16 = null,
    column_span: ?u16 = null,
    grid_columns: ?u16 = null,
    /// 四边的内边距（上、右、下、左，逻辑像素）：写了就盖过 layout.padding
    padding_px: ?[4]f32 = null,
    /// 间距（两个方向，逻辑像素）：写了就盖过 layout.gap
    gap_px: ?f32 = null,
    /// 换行后行与行之间的间距（逻辑像素）：写了就盖过 layout.row_gap 和 gap_px 的那一半
    row_gap_px: ?f32 = null,
    /// 字号（逻辑像素）：写了就盖过 text.size，子树继承
    font_px: ?f32 = null,
    /// 字号是父级的几倍（同 vue-tsx-pro 的相对字号 0.86em 等）：写了就盖过 text.size，子树继承
    font_scale: ?f32 = null,
    /// 最小宽（当前字号的倍数，如按键的 1.6em）：写了就盖过 layout.min_width
    min_width_em: ?f32 = null,
    /// 最大宽（当前字号的倍数，如提示的 20em）：写了就盖过 layout.max_width
    max_width_em: ?f32 = null,
    /// 宽、高（当前字号的倍数，如复选框的 1.125em）：写了就盖过 layout.width / height（像素的优先）
    width_em: ?f32 = null,
    height_em: ?f32 = null,
    /// 左外边距（当前字号的倍数，可以是负的：滑块往左挪半个、中心对准取值）：写了就盖过左外边距
    margin_left_em: ?f32 = null,
    /// 上外边距（当前字号的倍数：列表里的图标下移 0.2em 和第一行文字对齐）：写了就盖过上外边距
    margin_top_em: ?f32 = null,
    /// 段落里的文字把基线上移多少（自己字号的倍数，负的是下移：上标 0.5、下标 -0.25）：写了就不算进行高（不撑高所在的行，
    /// 同 vue-tsx-pro 上下标的 position: relative + line-height: 0）
    baseline_shift_em: ?f32 = null,
    /// 左右外边距（当前字号的倍数，可以是负的：输入框里的小按钮各负 0.25em）：写了就盖过左右的外边距（margin_left_em 再盖左边）
    margin_x_em: ?f32 = null,
    /// 宽是父级内容宽的百分之几（0～100：进度条的着色部分）：写了就盖过 layout.width
    width_pct: ?f32 = null,
    /// 高是父级内容高的百分之几（0～100：竖向滑块的已选范围）：写了就盖过 layout.height
    height_pct: ?f32 = null,
    /// 绝对定位到父级内容宽的百分之几（可以是负的：不确定进度里从左边外滑进来的色块）：写了就是绝对定位、上边贴父级
    left_pct: ?f32 = null,
    /// 绝对定位到父级内容高的百分之几（取色器色板上的把手）：写了就是绝对定位，盖过 left_pct 的上边贴父级
    top_pct: ?f32 = null,
    /// 按比例分剩余空间的权重（flex-grow）：没写宽时基准取 0（同 CSS 的 fr：分栏的两栏 40 : 60），
    /// 写了 width_px / width_em 时它就是基准（同 flex: 1 1 14rem）；写了就盖过 layout.grow
    grow: ?f32 = null,
    /// 宽高比（宽 / 高，同 CSS aspect-ratio: 4 / 3 写 4.0 / 3.0）：写了就盖过 layout.aspect
    aspect_ratio: ?f32 = null,
    /// 排好之后再按自己宽、高的百分之几平移（可以是负的，同 CSS translate: 50% -50%：角标的中心对准角）：不影响排版，子树跟着动
    translate_pct: ?[2]f32 = null,
    /// 排好之后再平移多少（逻辑像素，同 CSS translate: 0 12px：拖动排序时被拖的项跟着指针）：不影响排版，子树跟着动，命中按平移后的位置
    translate_px: ?[2]f32 = null,
    /// 整棵子树在同层的普通兄弟之后绘制、先参与命中；保留父节点的裁剪、变换和文档顺序。
    raised: ?bool = null,
    /// 粘住（同 CSS position: sticky; top: 0 / left: 0）：最近的滚动祖先滚过它时停在滚动区的上边 / 左边，
    /// 不出父节点的内容盒（父节点就是滚动容器时不限）；子树跟着动，画在同层的普通兄弟之后（同 raised）。
    /// 表格的表头、行标题，代码的行号栏
    sticky_top: ?bool = null,
    sticky_left: ?bool = null,
    /// 四边的外边距是包含块宽的百分之几（同 CSS margin: 14.6%：圆形头像上的角标收到圆的边上）：写了就盖过 layout.margin
    margin_pct: ?f32 = null,
    /// 四边的外边距（上、右、下、左，逻辑像素，可以是负的：标签的下划线压在列表的分隔线上用 -1）：写了就盖过 layout.margin
    margin_px: ?[4]f32 = null,
    /// 左右内边距（当前字号的倍数，如开关轨道的 0.1875em）：写了就盖过左右的内边距
    padding_x_em: ?f32 = null,
    /// 右内边距（当前字号的倍数，横幅给关闭按钮留的 lg + 2em = 3em）：写了就盖过右内边距（在 padding_x_em 之后）
    padding_right_em: ?f32 = null,
    /// 上下内边距（当前字号的倍数，竖向滑块两端各留半个滑块的 0.625em）：写了就盖过上下的内边距
    padding_y_em: ?f32 = null,
    background_rgba: ?u32 = null,
    foreground_rgba: ?u32 = null,
    /// 边框颜色（取色器把手的白边：亮色、暗色主题里都是白的）：写了就盖过 look.border.color
    border_rgba: ?u32 = null,
    /// 外面一圈 1px 的颜色（同 look.halo）：写了就画，盖过 look.halo
    halo_rgba: ?u32 = null,
    /// 外面一圈的宽（逻辑像素，没写是 1）和不透明度（没写是 1）：同 CSS box-shadow: 0 0 0 4px color-mix(… 24%)，流程节点“正在进行”的光晕
    halo_px: ?f32 = null,
    halo_opacity: ?f32 = null,
    /// 文字外面描一圈表面色（描边宽，逻辑像素；同 SVG 的 paint-order: stroke 加表面色的 stroke）：图表的标注压在线和带上也看得清。
    /// 只给单行的短标签用（画法是把字在八个方向上偏半个宽度先画一遍）
    text_halo_px: ?f32 = null,
    /// 背景模糊（逻辑像素，同 CSS backdrop-filter: blur）：节点盒子（圆角）里先画它下面已经画好的内容模糊后的样子，再画自己的底色；
    /// 加载遮罩下的内容用（每个模糊节点要拷一次目标，别大量用）
    backdrop_blur_px: ?f32 = null,
    /// 棋盘格垫底（一格的边长，当前字号的倍数）：画在底色下面，颜色是主题的 fill 和 surface（同 vue-tsx-pro swatchStyles.checkerboard：
    /// repeating-conic-gradient 铺 0.5em 的图块，一格是 0.25em）。半透明的颜色叠在上面看得出来
    checker_em: ?f32 = null,
    /// 网格线底纹（一格的边长，逻辑像素）：底色上每隔这么远一条 1px 的淡边框色横线和竖线，从内边距盒的左上角开始铺
    ///（同 CSS 两层 1px 的 linear-gradient + background-size：绘图画布、节点图的底）
    grid_lines_px: ?f32 = null,
    /// 裁剪 / 滚动容器的左右两端渐隐（起始边、结束边各多宽，当前字号的倍数，0 是这头不渐隐）：子树在这两段里由实渐到透明
    ///（同 CSS mask-image: linear-gradient：标签页放不下时还能往哪头滚哪头淡出）
    fade_x_em: ?[2]f32 = null,
    /// 矢量图标的描线进度（0～1）：每一笔只画从起点起的这么多（同 SVG pathLength = 1 的 stroke-dashoffset：勾上时对勾一笔画出）
    draw_progress: ?f32 = null,
    /// 矢量画成实心：闭合的子路径直接填满、不描边（轨道时间轴的关键帧菱形）
    fill_vector: ?bool = null,
    /// 光晕：按节点自己的底色画一圈模糊（模糊半径，逻辑像素；同 CSS box-shadow: 0 0 N 底色：加载条的 8px 品牌色光晕）
    glow_px: ?f32 = null,
    /// 渐变层（同 CSS 的 background-image）：画在底色上面、内容下面，圆角跟节点；gradient_top 再叠在 gradient 上面（取色器的色板：白 → 色相、再压一层透明 → 黑）
    gradient: ?Gradient = null,
    gradient_top: ?Gradient = null,
    /// 盖在子树上面的光（同 CSS 叠在内容上的装饰层）：不占排版、不接收指针、读屏看不到，不被自己的裁剪裁掉（祖先的照样裁），
    /// 圆角跟节点。卡片的聚光、流光、倾斜高光用；light_top 再叠在 light 上面
    light: ?Light = null,
    light_top: ?Light = null,
    /// 宿主登记进 bindless 表的贴图（三维视口渲染的结果）：拉伸铺满内容盒、圆角跟节点。格式同位图（sRGB、预乘）
    texture: ?HostTexture = null,
    /// 扫光的延迟（秒）：几块骨架依次扫过、连成一道波
    shimmer_delay: ?f32 = null,
    /// 不透明度（0～1），乘在 look.opacity 上、子树继承：组件自己做的淡出（通知离场）、半透明的细条
    opacity: ?f32 = null,
    /// 离场进度（0～1，组件按时间和缓动算好）：进场效果（motion.enter）反着放，连同淡出和模态遮罩（对话框缩回 96%、抽屉滑出去）
    leave: ?f32 = null,
    /// 画的时候绕中心等比缩放这个节点和它的子树（不影响排版和命中，同 CSS 的 scale）：标签移除时缩到 0.8 倍
    scale: ?f32 = null,
    /// 子树缩放（用户 2026-12-03 定：内核加子树变换）：这个节点和它的子树绕它自己的左上角等比缩放
    /// （同 CSS transform: scale(s) 加 transform-origin: 0 0）。排版不变（孩子按没缩放的坐标排），绘制、命中、读屏、lastRect
    /// 都按缩放后的；文字按放大后的字号重新整形（清楚，不拉伸）。和 translate_px 一起是节点图的平移缩放
    zoom: ?f32 = null,
};

/// 一层渐变（没有填充字节：逐字节进散列）。颜色是 sRGB 的 0xRRGGBBAA，同浏览器在 sRGB 空间插值
pub const Gradient = extern struct {
    kind: Kind = .linear,
    from: u32 = 0,
    to: u32 = 0,
    /// 方向（度，同 CSS linear-gradient 的角度：90 从左到右、180 从上到下、0 从下到上）
    angle: f32 = 90,

    pub const Kind = enum(u32) {
        /// from → to
        linear,
        /// 色相彩虹（红黄绿青蓝品红回到红，不看 from / to）
        hue,
    };
};

/// 宿主的贴图：bindless 表里的下标和尺寸（物理像素）
pub const HostTexture = extern struct { index: u32 = 0, width: u32 = 0, height: u32 = 0 };

/// 一层光（没有填充字节：逐字节进散列）。颜色是主题的 token（跟着换主题），同浏览器在 sRGB 空间插值
pub const Light = extern struct {
    kind: Kind = .radial,
    /// radial：中心的颜色（到 stop 处透明）；beam：中段的颜色（尾部渐到透明）
    color: t.Color = .accent,
    /// beam：头部的颜色
    head_color: t.Color = .accent,
    _pad: [2]u8 = .{ 0, 0 },
    /// color 的不透明度（同 CSS 的 color-mix(in oklab, color N%, transparent)）
    color_alpha: f32 = 1,
    /// radial：中心在盒子里的位置（百分比，同 CSS 的 circle at x% y%）
    x_pct: f32 = 50,
    y_pct: f32 = 50,
    /// radial：圆的大小（当前字号的倍数）；0 是到最远的角（同 CSS 的 farthest-corner）
    size_em: f32 = 0,
    /// radial：在大小的几成处变透明（同 CSS 的 transparent 70%）
    stop: f32 = 1,
    /// 只画离外边这么宽的一圈（逻辑像素，按圆角；0 是整个盒子）：同 CSS mask 用内容盒减去边框盒
    ring_px: f32 = 0,
    /// beam：光带头部在周长上的位置（0～1，从顶边中点顺时针）和长度（逻辑像素）
    head: f32 = 0,
    length_px: f32 = 0,
    /// 整层的不透明度
    opacity: f32 = 1,

    pub const Kind = enum(u32) {
        /// 圆形的光斑：color → 透明
        radial,
        /// 沿边框走的光带：头 head_color → color → 透明（配 ring_px）
        beam,
    };
};

/// 所有组件的根：一个盒子能有的全部属性
pub const Div = struct {
    layout: Layout = .{},
    look: Look = .{},
    text: Text = .{},
    input: Input = .{},
    a11y: A11y = .{},
    motion: Motion = .{},
    states: States = .{},
    raw: Raw = .{},

    /// 按交互状态求出这一帧要画的样子（绘制时调用）
    pub fn lookFor(self: *const Div, f: Flags) Look {
        var out = self.look;
        // 不可用：没有悬停、按下的样子；仍可聚焦的（focus_when_disabled）键盘移过来时照样画焦点环（同网页的 aria-disabled）
        if (f.disabled) {
            out = out.withState(self.states.disabled);
            if (f.focus_visible) out = out.withState(self.states.focus);
            return out;
        }
        if (f.selected) out = out.withState(self.states.selected);
        if (f.open) out = out.withState(self.states.open);
        if (f.hovered) out = out.withState(self.states.hover);
        if (f.pressed) out = out.withState(self.states.pressed);
        if (f.focus_visible) out = out.withState(self.states.focus);
        return out;
    }
};

/// 组件库里用的盒子：没有逃生舱
/// 组件库的配方、部件属性、主题里用的 Div：和 Div 一样（早先去掉了 raw，用户 2026-12-01 定组件库也能用）
pub const KitDiv = Div;

pub const Flags = packed struct(u8) {
    hovered: bool = false,
    pressed: bool = false,
    focus_visible: bool = false,
    disabled: bool = false,
    selected: bool = false,
    open: bool = false,
    /// 在 input.inert 的子树里（创建时从父节点继承）：不参与命中、不能聚焦
    inert: bool = false,
    _pad: u1 = 0,
};

// ───────────── 合并 ─────────────

fn isSet(v: anytype) bool {
    return @backingInt(v) != 0;
}

/// 把 `over` 里写了的值按字段名递归盖到 `out` 上。两边类型可以不同：只处理同名字段
/// （`over` 可以是 Omit 之后的子集、组件参数、配方里的 Div……），组件自己的字段在 Div 里没有，自然跳过。
pub fn apply(out: anytype, over: anytype) void {
    const T = @typeInfo(@TypeOf(out)).pointer.child;
    const O = @TypeOf(over);
    if (T == O and @hasDecl(T, "mergeFrom")) return out.mergeFrom(over);
    // 全是 1 字节档位的分组：当字节数组用向量指令一次合并（over 里非 0 的字节取 over），再修正组合值的简写规则
    if (T == O and comptime byteTokens(T)) {
        const N = @sizeOf(T);
        const dst: *[N]u8 = std.mem.asBytes(out);
        const src: *const [N]u8 = std.mem.asBytes(&over);
        const a: @Vector(N, u8) = dst.*;
        const b: @Vector(N, u8) = src.*;
        dst.* = @select(u8, b != @as(@Vector(N, u8), @splat(0)), b, a);
        fixShorthands(out, over);
        return;
    }
    inline for (@typeInfo(O).@"struct".field_names) |name| {
        if (comptime !@hasField(T, name)) continue;
        const o = @field(over, name);
        const dst = &@field(out, name);
        switch (@typeInfo(@TypeOf(o))) {
            .@"struct" => apply(dst, o),
            .optional => if (o) |v| {
                dst.* = v;
            },
            .@"enum" => if (@backingInt(o) != 0) {
                dst.* = o;
            },
            else => @compileError("属性 " ++ name ++ " 要能表示没写：用带 unset 的枚举、可空，或者分组（bool 写成 ?bool）"),
        }
    }
}

/// 类型里是不是全是 1 字节的档位（枚举）和这样的分组：是就没有填充字节，"没写"就是全 0
fn byteTokens(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"enum" => @sizeOf(T) == 1,
        .@"struct" => |s| blk: {
            if (@sizeOf(T) == 0) break :blk false; // 空结构体走逐字段（什么都不做）
            for (s.field_types) |F| if (!byteTokens(F)) break :blk false;
            break :blk allNestedBytes(T);
        },
        else => false,
    };
}

fn allNestedBytes(comptime T: type) bool {
    var n = 0;
    for (@typeInfo(T).@"struct".field_types) |F| n += @sizeOf(F);
    return n == @sizeOf(T); // 没有填充
}

/// 字节合并之后，按 CSS 简写的规则修正组合值（Edges / Corners）：over 写了 all，就清掉 over 没写的更具体的字段
fn fixShorthands(out: anytype, over: anytype) void {
    const T = @TypeOf(over);
    if (@hasDecl(T, "fixAfterMerge")) return out.fixAfterMerge(over);
    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| {
        if (@typeInfo(F) == .@"struct") fixShorthands(&@field(out, name), @field(over, name));
    }
}

/// 一个值里有没有写任何属性（没写就不必合成，直接用配方缓存里的）
pub fn isEmpty(v: anytype) bool {
    const T = @TypeOf(v);
    if (comptime byteTokens(T)) {
        const N = @sizeOf(T);
        const bytes: @Vector(N, u8) = std.mem.asBytes(&v).*;
        return @reduce(.Or, bytes) == 0;
    }
    inline for (@typeInfo(@TypeOf(v)).@"struct".field_names) |name| {
        const f = @field(v, name);
        switch (@typeInfo(@TypeOf(f))) {
            .@"struct" => if (!isEmpty(f)) return false,
            .optional => if (f != null) return false,
            .@"enum" => if (@backingInt(f) != 0) return false,
            else => {},
        }
    }
    return true;
}

/// 只看 `v` 里和 `T` 同名的字段（组件参数里透传给根的那些分组）有没有写
pub fn isEmptyLike(comptime T: type, v: anytype) bool {
    inline for (@typeInfo(@TypeOf(v)).@"struct".field_names) |name| {
        if (comptime !@hasField(T, name)) continue;
        if (!isEmpty(@field(v, name))) return false;
    }
    return true;
}

// ───────────── 类型运算 ─────────────

/// 去掉组件自己管的属性：`Omit(Div, .{ .a11y = .{ .role }, .input = .{ .disabled } })`；整组去掉写 `.raw = .all`
pub fn Omit(comptime T: type, comptime spec: anytype) type {
    const info = @typeInfo(T).@"struct";
    var names: [info.field_names.len][:0]const u8 = undefined;
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]Type.Struct.FieldAttributes = undefined;
    var n = 0;
    for (info.field_names, info.field_types, info.field_attrs) |name, F, a| {
        if (@hasField(@TypeOf(spec), name)) {
            const sub = @field(spec, name);
            if (@TypeOf(sub) == @TypeOf(.enum_literal)) {
                if (sub != .all) @compileError("Omit：整组去掉写 .all");
                continue;
            }
            const G = OmitFields(F, sub);
            names[n] = name;
            types[n] = G;
            attrs[n] = .{ .default_value_ptr = @ptrCast(&G{}) };
        } else {
            names[n] = name;
            types[n] = F;
            attrs[n] = a;
        }
        n += 1;
    }
    for (@typeInfo(@TypeOf(spec)).@"struct".field_names) |s| if (!@hasField(T, s)) @compileError("Omit：" ++ @typeName(T) ++ " 没有分组 " ++ s);
    return @Struct(.auto, null, names[0..n], types[0..n], attrs[0..n]);
}

fn OmitFields(comptime G: type, comptime drop: anytype) type {
    const info = @typeInfo(G).@"struct";
    var names: [info.field_names.len][:0]const u8 = undefined;
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]Type.Struct.FieldAttributes = undefined;
    var n = 0;
    outer: for (info.field_names, info.field_types, info.field_attrs) |name, F, a| {
        for (drop) |d| if (std.mem.eql(u8, @tagName(d), name)) continue :outer;
        names[n] = name;
        types[n] = F;
        attrs[n] = a;
        n += 1;
    }
    for (drop) |d| if (!@hasField(G, @tagName(d))) @compileError("Omit：" ++ @typeName(G) ++ " 没有属性 " ++ @tagName(d));
    return @Struct(.auto, null, names[0..n], types[0..n], attrs[0..n]);
}

/// 拼接两个结构体的字段；重名是编译错误
pub fn Extend(comptime A: type, comptime B: type) type {
    const a = @typeInfo(A).@"struct";
    const b = @typeInfo(B).@"struct";
    for (a.field_names) |name| if (@hasField(B, name)) @compileError("Extend：字段 " ++ name ++ " 重名");
    return @Struct(.auto, null, a.field_names ++ b.field_names, a.field_types ++ b.field_types, a.field_attrs ++ b.field_attrs);
}

test "边的合并按 CSS 简写：后写的 all 盖掉之前的 x" {
    var p: Edges(t.Space) = .{ .x = .lg };
    p.mergeFrom(.{ .all = .none });
    try std.testing.expectEqual(t.Space.none, p.get(.left));
    p.mergeFrom(.{ .x = .sm });
    try std.testing.expectEqual(t.Space.sm, p.get(.left));
    try std.testing.expectEqual(t.Space.none, p.get(.top));
}

test "状态样式叠到 look 上，边框颜色换名对上" {
    const d: Div = .{ .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border } }, .states = .{ .hover = .{ .background = .fill_hover, .border_color = .accent } } };
    const l = d.lookFor(.{ .hovered = true });
    try std.testing.expectEqual(t.Color.fill_hover, l.background);
    try std.testing.expectEqual(t.Color.accent, l.border.color);
    try std.testing.expectEqual(t.Space.xxs, l.border.width);
}
