//! 应用外壳：顶栏、左侧栏（导航）、正文、右侧栏（本页目录），文档站与工具类应用的整窗骨架。对照 vue-tsx-pro patterns/AppShell。
//!
//!   var shell = g.appShell(.{ .sidebar_collapsible = true });
//!   defer shell.end();
//!   if (shell.brand()) |b| {             // 品牌格：有侧栏时和侧栏同宽，竖线接到顶；侧栏收起时只剩展开按钮（返回 null）
//!       defer b.end();
//!       _ = g.appShellBrand("zig-world", &kit.lucide.box, .{});
//!   }
//!   if (shell.nav()) |n| { defer n.end(); _ = g.navBar("主导航", &items, .{}); }   // 顶栏的导航（可省）：顶部导航 / 混合布局
//!   if (shell.header()) |h| { defer h.end(); ... }                     // 顶栏的其余内容：搜索、主题切换……
//!   if (shell.sidebar()) |s| { defer s.end(); ... }                    // 窄于 64rem 时在抽屉里（关着时返回 null）
//!   { const m = shell.main(); defer m.end(); ... }                     // 正文：和页脚一起滚动
//!   if (shell.footer()) |f| { defer f.end(); ... }                     // 页脚（可省）
//!   if (shell.aside()) |a| { defer a.end(); ... }                      // 窄于 80rem 时返回 null
//!   if (shell.fullscreen_changed) window.setFullscreen(shell.fullscreen);   宿主跟着让窗口全屏
//!
//! 各区按上面的顺序写（品牌、顶栏、侧栏、正文、页脚、右栏，不要的省掉）。尺寸同 vue-tsx-pro：顶栏 3rem、侧栏 16rem、图标栏 3.5rem、
//! 右栏 14rem，rem 是所在范围的基准字号（`text.rem`，默认 16px），响应式的断点也按它（`Core.viewportAtLeast`）。
//!
//! 同对面的几种状态：
//! - 窄于 64rem：侧栏收进从起始边滑出的抽屉（标题“导航”），顶栏最前面是打开它的菜单按钮；抽屉里点了链接、窗口变宽时自动关上。
//! - sidebar_collapsible：宽屏时品牌格的结束边有“收起侧栏”按钮，收起后品牌格和侧栏都缩成 3.5rem，品牌格只放展开按钮，
//!   侧栏里的导航变紧凑（NavList 的 compact）。`shell.collapsed` / `setCollapsed` 读写（调用方持久化用）。
//! - fullscreenable（默认开）：顶栏结束边的全屏按钮；全屏时不建顶栏和左侧栏，正文占满，右上角一个淡的退出按钮，Esc 也退出；
//!   焦点在进入 / 退出按钮上时跟到另一个。窗口全屏由宿主做（`fullscreen_changed`）。
//!
//! 和 vue-tsx-pro 的不同（桌面）：整个窗口就是外壳，页面不滚动，两侧栏和正文各自滚动（都是浮层滚动条）；顶栏不盖在正文上，
//! 半透明底色照样用（毛玻璃没有意义）；全屏时顶栏和侧栏不建（对面留在 DOM 里隐藏）；状态在外壳里，不是双向绑定。
//! 页脚是 contentinfo 地标（同对面的 footer）。
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");

pub const Part = enum {
    root,
    header,
    /// 窄屏时顶栏最前面打开侧栏抽屉的按钮
    menu_button,
    brand,
    /// 品牌格里收起 / 展开侧栏的按钮
    collapse_button,
    /// 顶栏里品牌后面的导航（NavBar）
    nav,
    header_content,
    fullscreen_button,
    /// 全屏时右上角的退出按钮
    fullscreen_exit,
    body,
    sidebar,
    /// 正文和页脚那一列（滚动容器）
    column,
    main,
    footer,
    aside,
    pub const component = "app_shell";
};

/// 左侧栏现在的样子（组件按有没有侧栏、窗口宽度、收没收起定，不是参数）
pub const Rail = enum { shown, collapsed, hidden };

pub const Look = struct { rail: Rail = .shown };

pub const Own = struct {
    /// 有左侧栏（品牌格和侧栏同宽、竖线接到顶）
    sidebar: ?bool = null,
    /// 宽屏时品牌格里有“收起侧栏”按钮，收起后只剩图标栏
    sidebar_collapsible: ?bool = null,
    /// 顶栏结束边的全屏按钮（默认有）
    fullscreenable: ?bool = null,
};

pub const docs = .{
    .sidebar = "有没有左侧栏（默认有）：有时品牌格和侧栏同宽、竖线一直接到顶栏顶端，顶栏的内容和正文的起始边对齐；窄屏时收进抽屉",
    .sidebar_collapsible = "宽屏时品牌格里有“收起侧栏”按钮：收起后只剩 3.5rem 的图标栏（导航变紧凑）",
    .fullscreenable = "顶栏结束边的全屏按钮（默认有）：全屏时不显示顶栏和左侧栏，右上角留退出按钮，Esc 退出",
};

const button = @import("../base/button.zig");
pub const sub = .{ .menu_button = button, .collapse_button = button, .fullscreen_button = button, .fullscreen_exit = button };
pub const Props = ui.PropsOf(@This());

/// 一条细边框（只画在某一边）
fn line(comptime sides: ui.Sides) ui.Border {
    return .{ .width = .xxs, .color = .border, .sides = sides };
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 整窗的界面基准文字：md、正文行高
        .root = .{ .layout = .{ .direction = .column, .width = .fill, .height = .fill }, .look = .{ .foreground = .text }, .text = .{ .size = .md, .line_height = .normal } },
        .header = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .md, .height = .bar, .shrink = .off, .padding = .{ .x = .lg } },
            .look = .{ .background = .surface_translucent, .border = line(.bottom) },
            .a11y = .{ .role = .banner },
        },
        .brand = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .shrink = .off, .min_width = .none } },
        .header_content = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .md, .grow = .on, .min_width = .none } },
        // 顶栏的导航：占品牌和右边工具之间的位置；有导航时右边的工具按内容宽、靠结束边（同对面）
        .nav = .{ .layout = .{ .direction = .row, .align_items = .center, .align_self = .stretch, .grow = .on, .min_width = .none } },
        .body = .{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none } },
        .sidebar = .{
            .layout = .{ .direction = .column, .width = .sidebar, .shrink = .off, .overflow = .scroll_y, .padding = .{ .y = .xl, .x = .md } },
            .look = .{ .border = line(.right) },
            .a11y = .{ .role = .navigation },
        },
        // 正文那一列自己滚动；正文撑开，页脚在内容少时也贴着底部
        .column = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .overflow = .scroll_y } },
        .main = .{ .layout = .{ .direction = .column, .grow = .on, .shrink = .off, .min_width = .none, .padding = .{ .all = .xl } }, .a11y = .{ .role = .main } },
        .footer = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .md, .shrink = .off, .padding = .{ .y = .lg, .x = .xl } }, .look = .{ .foreground = .text_muted, .border = .{ .width = .xxs, .color = .border_muted, .sides = .top } }, .text = .{ .size = .sm }, .a11y = .{ .role = .contentinfo } },
        .aside = .{ .layout = .{ .direction = .column, .width = .aside, .shrink = .off, .overflow = .scroll_y, .padding = .{ .y = .xl, .x = .lg } }, .a11y = .{ .role = .complementary } },
        .menu_button = .{ .layout = .{ .shrink = .off } },
        .collapse_button = .{ .layout = .{ .shrink = .off } },
        .fullscreen_button = .{ .layout = .{ .shrink = .off } },
        // 贴窗口右上角，不用时淡一点，不抢正文
        .fullscreen_exit = .{
            .layout = .{ .position = .absolute, .inset = .{ .top = .sm, .right = .lg } },
            // 对面不用时 0.6；这边用档位 muted（0.7），悬停、聚焦时不透明
            .look = .{ .background = .surface_translucent, .opacity = .muted },
            .states = .{ .hover = .{ .opacity = .full }, .focus = .{ .opacity = .full } },
            .raw = .{ .raised = true },
        },
    },
    .variants = .{
        // 有侧栏时：品牌格贴着起始边、和侧栏同宽，结束边的竖线和侧栏的接上；品牌格和顶栏内容之间隔开正文的内边距；
        // 收起时品牌格和侧栏都缩成图标栏宽、左右只留 xs，品牌格里的展开按钮居中
        .rail = .{
            .shown = .{
                .header = .{ .layout = .{ .padding = .{ .left = .none }, .gap = .xl } },
                .brand = .{ .layout = .{ .align_self = .stretch, .width = .sidebar, .padding = .{ .x = .lg } }, .look = .{ .border = line(.right) } },
            },
            .collapsed = .{
                .header = .{ .layout = .{ .padding = .{ .left = .none }, .gap = .xl } },
                .brand = .{ .layout = .{ .align_self = .stretch, .width = .rail, .justify = .center, .padding = .{ .x = .xs } }, .look = .{ .border = line(.right) } },
                .sidebar = .{ .layout = .{ .width = .rail, .padding = .{ .x = .xs } } },
            },
        },
    },
};

/// 跨帧：窄屏的抽屉开没开、侧栏收没收起、全屏没有，和各个按钮上一帧的 id
const State = struct {
    drawer_open: bool = false,
    collapsed: bool = false,
    fullscreen: bool = false,
    menu: u64 = 0,
    collapse: u64 = 0,
    enter: u64 = 0,
    exit: u64 = 0,
    /// 刚进入 / 退出全屏、焦点在点的那个按钮上：焦点跟到另一个按钮
    focus_follow: bool = false,
};

/// 外壳里的一区（品牌格、顶栏内容、侧栏、正文、页脚、右栏）：`defer sec.end()`
pub const Section = struct {
    shell: *Shell,
    kind: enum { brand, nav, header, sidebar, main, footer, aside },
    el: ?ui.El(Self) = null,
    /// 窄屏时侧栏在抽屉里
    drawer: ?kit.drawer.Drawer = null,
    /// 抽屉里第一个节点的下标（关的时候看里面点没点链接）
    first: usize = 0,

    pub fn end(sec: Section) void {
        const s = sec.shell;
        const g = s.g;
        switch (sec.kind) {
            .brand => {
                s.collapseButton();
                sec.el.?.close();
            },
            .header => {
                if (s.fullscreenable) {
                    _ = g.core.key(0xF5);
                    const label = g.t(.shell_fullscreen_enter);
                    s.state.enter = g.iconButton(label, &kit.lucide.maximize, sec.el.?.sub(.fullscreen_button, .{})).id;
                    if (s.state.focus_follow and !s.state.fullscreen) {
                        g.core.requestFocus(s.state.enter);
                        s.state.focus_follow = false;
                    }
                }
                sec.el.?.close();
            },
            .sidebar => if (sec.drawer) |d| {
                // 抽屉里点了链接（通常是换页）：关上（同对面）
                const clicked = g.input().clicked;
                if (clicked != 0) for (g.core.nodes.items[sec.first..]) |n| {
                    if (n.id == clicked and n.props.a11y.role == .link) s.state.drawer_open = false;
                };
                d.end();
            } else sec.el.?.close(),
            .nav, .main, .footer, .aside => sec.el.?.close(),
        }
    }
};

/// 外壳的作用域：各区按顺序打开（`var shell = g.appShell(.{}); defer shell.end();`）
pub const Shell = struct {
    g: *Gui,
    root: ui.El(Self),
    state: *State,
    /// 现在开着的那一层（顶栏或主体）
    open: ?ui.El(Self) = null,
    /// 正文和页脚那一列（main() 开、到右栏或结束关）
    column: ?ui.El(Self) = null,
    stage: enum { start, header, body } = .start,
    /// 侧栏常驻（64rem 以上）
    wide: bool,
    has_sidebar: bool,
    collapsible: bool,
    fullscreenable: bool,
    brand_done: bool = false,
    nav_done: bool = false,
    main_id: u64 = 0,
    /// 侧栏收起成了图标栏（宽屏、可收起时）
    collapsed: bool,
    /// 全屏中；这一帧进入或退出了全屏（宿主据此让窗口全屏 / 还原）
    fullscreen: bool,
    fullscreen_changed: bool,

    /// 顶栏里的品牌格：全屏时、侧栏收起时（格里只有展开按钮）返回 null
    pub fn brand(s: *Shell) ?Section {
        if (s.fullscreen) return null;
        s.brand_done = true;
        const el = s.section(.header, .brand);
        if (s.collapsed) {
            s.collapseButton();
            el.close();
            return null;
        }
        if (s.collapsible and s.wide) el.patchRoot(&.{ .layout = .{ .justify = .between } });
        return .{ .shell = s, .kind = .brand, .el = el };
    }

    /// 顶栏里品牌后面的导航（放 NavBar）：只有它时是顶部导航布局，和侧栏一起时是混合布局（顶栏一级、侧栏二级）；
    /// 要写在 brand() 之后、header() 之前；全屏时返回 null
    pub fn nav(s: *Shell) ?Section {
        if (s.fullscreen) return null;
        s.ensureBrandCell();
        s.nav_done = true;
        return .{ .shell = s, .kind = .nav, .el = s.section(.header, .nav) };
    }

    /// 顶栏的其余内容（占满剩下的宽度，全屏按钮在最后；有导航时按内容宽、靠结束边）；全屏时返回 null
    pub fn header(s: *Shell) ?Section {
        if (s.fullscreen) return null;
        s.ensureBrandCell();
        const el = s.section(.header, .header_content);
        if (s.nav_done) el.patchRoot(&.{ .layout = .{ .grow = .off, .justify = .end } });
        return .{ .shell = s, .kind = .header, .el = el };
    }

    /// 没写品牌、侧栏又能收起：给出品牌格放收起按钮（同对面）
    fn ensureBrandCell(s: *Shell) void {
        if (s.brand_done or !(s.collapsible and s.wide)) return;
        s.brand_done = true;
        const el = s.section(.header, .brand);
        s.collapseButton();
        el.close();
    }

    /// 左侧栏：窄于 64rem 时在从起始边滑出的抽屉里（关着、全屏时返回 null，里面的代码不执行）；
    /// 收起成图标栏时里面的导航是紧凑的
    pub fn sidebar(s: *Shell) ?Section {
        if (!s.has_sidebar or s.fullscreen) return null;
        if (s.wide) {
            const el = s.section(.body, .sidebar);
            if (s.collapsed) s.g.provide(kit.nav_list.Compact, .{ .enabled = true });
            return .{ .shell = s, .kind = .sidebar, .el = el };
        }
        s.toStage(.body);
        _ = s.g.core.key(0xD4A);
        const first = s.g.core.nodes.items.len;
        const d = s.g.drawer(s.g.t(.shell_navigation), &s.state.drawer_open, .{ .side = .start }) orelse return null;
        return .{ .shell = s, .kind = .sidebar, .drawer = d, .first = first };
    }

    /// 正文：和页脚在同一列里滚动
    pub fn main(s: *Shell) Section {
        s.toStage(.body);
        _ = s.g.core.key(@intFromEnum(Part.column));
        const col = s.open.?.child(.column, "");
        s.column = col;
        s.main_id = col.id();
        _ = s.g.core.key(@intFromEnum(Part.main));
        return .{ .shell = s, .kind = .main, .el = col.child(.main, "") };
    }

    /// 页脚（版权、版本）：在正文下面，内容少时也贴着底部；要在 main() 之后写
    pub fn footer(s: *Shell) ?Section {
        const col = s.column orelse return null;
        _ = s.g.core.key(@intFromEnum(Part.footer));
        return .{ .shell = s, .kind = .footer, .el = col.child(.footer, "") };
    }

    /// 正文那一列这个滚动容器的节点 id（本页目录按它算当前节、点了滚它）；`main()` 之后才有
    pub fn mainId(s: *const Shell) u64 {
        return s.main_id;
    }

    /// 右侧栏：窗口窄于 80rem 时不显示，返回 null
    pub fn aside(s: *Shell) ?Section {
        if (!s.g.core.viewportAtLeast(.page_xl)) return null;
        return .{ .shell = s, .kind = .aside, .el = s.section(.body, .aside) };
    }

    /// 收起 / 展开侧栏（调用方恢复保存的状态；下一帧生效）
    pub fn setCollapsed(s: *Shell, on: bool) void {
        s.state.collapsed = on;
    }

    /// 进入 / 退出全屏（下一帧生效）
    pub fn setFullscreen(s: *Shell, on: bool) void {
        s.state.fullscreen = on;
        s.g.core.wakeAt(s.g.input().time);
    }

    pub fn end(s: *Shell) void {
        if (s.column) |c| c.close();
        s.column = null;
        if (s.open) |o| o.close();
        s.open = null;
        s.state.exit = 0;
        if (s.fullscreen) {
            // 右上角的退出按钮（浮在正文上）
            _ = s.g.core.key(0xE817);
            s.state.exit = s.g.iconButton(s.g.t(.shell_fullscreen_exit), &kit.lucide.minimize, s.root.sub(.fullscreen_exit, .{})).id;
            if (s.state.focus_follow) {
                s.g.core.requestFocus(s.state.exit);
                s.state.focus_follow = false;
            }
        }
        s.root.close();
    }

    /// 品牌格里收起 / 展开侧栏的按钮（只在侧栏常驻的宽屏）
    fn collapseButton(s: *Shell) void {
        s.state.collapse = 0;
        if (!(s.collapsible and s.wide)) return;
        const g = s.g;
        _ = g.core.key(0xC011);
        const label = g.t(if (s.collapsed) .shell_sidebar_expand else .shell_sidebar_collapse);
        s.state.collapse = g.iconButton(label, if (s.collapsed) &kit.lucide.panel_left_open else &kit.lucide.panel_left_close, s.root.sub(.collapse_button, .{ .size = .sm, .variant = .ghost })).id;
    }

    /// 切到这一层（顶栏 / 主体，没开就开、开着别的就先关）。开顶栏时，窄屏且有侧栏就先放打开抽屉的菜单按钮
    fn toStage(s: *Shell, comptime stage: @TypeOf(s.stage)) void {
        if (s.stage == stage) return;
        if (s.column) |c| c.close();
        s.column = null;
        if (s.open) |o| o.close();
        _ = s.g.core.key(@intFromEnum(if (stage == .header) Part.header else Part.body));
        s.open = s.root.child(if (stage == .header) .header else .body, "");
        s.stage = stage;
        if (stage == .header) {
            s.state.menu = 0;
            if (s.has_sidebar and !s.wide) {
                const g = s.g;
                _ = g.core.key(0x3E4);
                var p = s.root.sub(.menu_button, .{});
                p.a11y.expanded = if (s.state.drawer_open) .yes else .no;
                s.state.menu = g.iconButton(g.t(.shell_navigation_open), &kit.lucide.menu, p).id;
            }
        }
    }

    /// 在这一层里开部件 p。各区按部件名定 id：前面的区内容变了，后面的区的滚动位置、状态不受影响
    fn section(s: *Shell, comptime stage: @TypeOf(s.stage), comptime p: Part) ui.El(Self) {
        s.toStage(stage);
        if (s.column) |c| c.close();
        s.column = null;
        _ = s.g.core.key(@intFromEnum(p));
        return s.open.?.child(p, "");
    }
};

const Self = @This();

pub fn appShell(g: *Gui, o: Props) Shell {
    const m = g.resolve(@This(), o);
    const has_sidebar = m.sidebar orelse true;
    // 侧栏在 64rem 以上常驻（同 vue-tsx-pro breakpoints.lg）
    const wide = has_sidebar and g.core.viewportAtLeast(.page_lg);
    const collapsible = has_sidebar and (m.sidebar_collapsible orelse false);
    const st = g.state(State, g.core.scopeId(0xA995_4E11), .{});
    const in = g.input();
    const was_fullscreen = st.fullscreen;
    // 上一帧的按钮：打开抽屉、收起 / 展开、进入 / 退出全屏
    if (in.clicked != 0) {
        if (in.clicked == st.menu) st.drawer_open = true;
        if (in.clicked == st.collapse) st.collapsed = !st.collapsed;
        if (in.clicked == st.enter) {
            st.fullscreen = true;
            st.focus_follow = in.focused == st.enter;
        }
        if (in.clicked == st.exit) {
            st.fullscreen = false;
            st.focus_follow = in.focused == st.exit;
        }
    }
    // 变宽后侧栏已经显示出来，抽屉不必再开着；进入全屏时也关上
    if (wide or st.fullscreen) st.drawer_open = false;
    const fullscreenable = m.fullscreenable orelse true;
    if (!fullscreenable) st.fullscreen = false;
    const collapsed = collapsible and wide and st.collapsed;
    const rail: Rail = if (!wide or st.fullscreen) .hidden else if (collapsed) .collapsed else .shown;
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .rail = rail }));
    // 全屏时 Esc 退出（浮层后登记、先拿到 Esc）
    if (st.fullscreen and g.core.takeEscape(el.id())) {
        st.fullscreen = false;
        st.focus_follow = in.focused == st.exit;
    }
    return .{
        .g = g,
        .root = el,
        .state = st,
        .wide = wide,
        .has_sidebar = has_sidebar,
        .collapsible = collapsible,
        .fullscreenable = fullscreenable,
        .collapsed = collapsed,
        .fullscreen = st.fullscreen,
        .fullscreen_changed = st.fullscreen != was_fullscreen,
    };
}

/// 顶栏的品牌：品牌色的标志（装饰）和产品名，点了回首页（返回的 clicked）。放在 AppShell 的品牌格里
pub const Brand = struct {
    pub const Part = enum {
        root,
        mark,
        label,
        pub const component = "app_shell_brand";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(@This().Part, @This().Look) = .{ .base = .{
        .root = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .shrink = .off },
            .look = .{ .foreground = .text, .radius = .{ .all = .sm } },
            .text = .{ .weight = .semibold, .size = .lg, .wrap = .off },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .link },
            .states = .{ .focus = .{ .ring = .accent } },
        },
        .mark = mark: {
            var d = icon_mod.box;
            d.look.foreground = .accent_text;
            break :mark d;
        },
        .label = .{},
    } };
};

pub fn appShellBrand(g: *Gui, name: []const u8, mark: ?*const ui.Vector, o: Brand.Props) ui.Response {
    const m = g.resolve(Brand, o);
    const el = g.open(Brand, name, &m, g.recipeParts(@TypeOf(Brand.recipe), &Brand.recipe, .{}));
    defer el.close();
    const d: ui.KitDiv = .{ .a11y = .{ .label = name } };
    el.patchRoot(&d);
    if (mark) |v| el.vectorLeaf(.mark, v, null);
    el.leaf(.label, name);
    return el.response();
}

// ───────────── 测试 ─────────────

const std = @import("std");
const testing = std.testing;

const Demo = struct {
    /// 外壳这一范围换的基准字号（rem）
    rem: ui.TextSize = .unset,
    collapsible: bool = false,
    fullscreenable: bool = true,
    fullscreen: bool = false,
    visited: u32 = 0,
    with_nav: bool = false,

    fn build(g: *Gui, d: *Demo) void {
        var shell = g.appShell(.{ .text = .{ .rem = d.rem }, .sidebar_collapsible = d.collapsible, .fullscreenable = d.fullscreenable });
        defer shell.end();
        d.fullscreen = shell.fullscreen;
        if (shell.brand()) |b| {
            defer b.end();
            _ = g.appShellBrand("zig-world", &kit.lucide.box, .{});
        }
        if (d.with_nav) if (shell.nav()) |n| {
            defer n.end();
            _ = g.navBar("主导航", &.{ .{ .label = "工作台", .current = true }, .{ .label = "报表" } }, .{});
        };
        if (shell.header()) |h| {
            defer h.end();
            _ = g.text("搜索", .{});
        }
        if (shell.sidebar()) |s| {
            defer s.end();
            const nav = g.navList("文档", .{});
            defer nav.end();
            if (g.navItem("首页", .{ .icon = &kit.lucide.house }).clicked) d.visited += 1;
        }
        {
            const m = shell.main();
            defer m.end();
            _ = g.text("正文", .{});
        }
        if (shell.footer()) |f| {
            defer f.end();
            _ = g.text("© 2026", .{});
        }
        if (shell.aside()) |a| {
            defer a.end();
            _ = g.text("目录", .{});
        }
    }
};

const test_theme: kit.Theme = .{};

test "外壳：顶栏 3rem、侧栏 16rem、右栏 14rem（rem 默认 16px），品牌格和侧栏同宽；窄窗口不显示两侧栏" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1920, .height = 1080 });
    try h.frame();
    try testing.expectEqual(@as(f32, 48), (try h.get(.{ .component = "app_shell", .part = "header" })).box.h);
    const side = try h.get(.{ .component = "app_shell", .part = "sidebar" });
    try testing.expectEqual(@as(f32, 256), side.box.w);
    try testing.expectEqual(@as(f32, 48), side.box.y);
    try testing.expectEqual(@as(f32, 256), (try h.get(.{ .component = "app_shell", .part = "brand" })).box.w);
    const aside = try h.get(.{ .component = "app_shell", .part = "aside" });
    try testing.expectEqual(@as(f32, 224), aside.box.w);
    try testing.expectEqual(@as(f32, 1920 - 224), aside.box.x);
    const main = try h.get(.{ .component = "app_shell", .part = "main" });
    try testing.expectEqual(@as(f32, 256), main.box.x);
    try testing.expectEqual(@as(f32, 1920 - 256 - 224), main.box.w);
    // 顶栏只有下边线、侧栏只有右边线（占位 1px）
    try testing.expectEqual(ui.Sides.bottom, (try h.get(.{ .component = "app_shell", .part = "header" })).node.props.look.border.sides);
    try testing.expectEqual(ui.Sides.right, side.node.props.look.border.sides);

    // 1000 宽（小于 64rem）：两侧栏都不显示，品牌格不再和侧栏同宽
    var h2 = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1000, .height = 700 });
    try h2.frame();
    try h2.frame();
    try testing.expectEqual(@as(usize, 0), h2.count(.{ .component = "app_shell", .part = "sidebar" }));
    try testing.expectEqual(@as(usize, 0), h2.count(.{ .component = "app_shell", .part = "aside" }));
    try testing.expectEqual(@as(f32, 0), (try h2.get(.{ .component = "app_shell", .part = "main" })).box.x);

    // 窄窗口里顶栏最前面有“打开导航”按钮
    try testing.expect(h2.find(.{ .component = "button", .part = "root", .text = "打开导航" }) != null);

    // 外壳这一范围把 rem 换成 md（14px）：顶栏 3rem = 42、侧栏 16rem = 224（响应式的断点仍按根的 rem）
    var d3: Demo = .{ .rem = .md };
    var h3 = ui.Harness(Gui, *Demo).init(&g, &d3, Demo.build, .{ .width = 1920, .height = 1080 });
    // 断点按上一帧的视口（上一帧是窄窗口）：第二帧才显示侧栏
    try h3.frame();
    try h3.frame();
    try testing.expectEqual(@as(f32, 42), (try h3.get(.{ .component = "app_shell", .part = "header" })).box.h);
    try testing.expectEqual(@as(f32, 224), (try h3.get(.{ .component = "app_shell", .part = "sidebar" })).box.w);
}

test "外壳：侧栏收起成 3.5rem 的图标栏、导航变紧凑；窄窗口的抽屉点了链接就关；全屏时没有顶栏和侧栏、Esc 退出；页脚贴底" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{ .collapsible = true };
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 1920, .height = 1080 });
    try h.frame();
    // 页脚在正文下面、贴着窗口底部
    const footer = try h.get(.{ .component = "app_shell", .part = "footer" });
    try testing.expectApproxEqAbs(@as(f32, 1080), footer.box.y + footer.box.h, 1);
    try testing.expectEqual(ui.Role.contentinfo, footer.node.props.a11y.role);
    // 收起：品牌格和侧栏都是 56（3.5rem），品牌不显示，导航项只剩图标
    try h.click(.{ .component = "button", .part = "root", .text = "收起侧栏" });
    try h.frame();
    try testing.expectEqual(@as(f32, 56), (try h.get(.{ .component = "app_shell", .part = "sidebar" })).box.w);
    try testing.expectEqual(@as(f32, 56), (try h.get(.{ .component = "app_shell", .part = "brand" })).box.w);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "app_shell_brand" }));
    try testing.expect(h.find(.{ .component = "button", .part = "root", .text = "展开侧栏" }) != null);
    try h.click(.{ .component = "button", .part = "root", .text = "展开侧栏" });
    try h.frame();
    try testing.expectEqual(@as(f32, 256), (try h.get(.{ .component = "app_shell", .part = "sidebar" })).box.w);

    // 全屏：没有顶栏和侧栏，正文从顶端开始；右上角有退出按钮；Esc 退出
    try h.click(.{ .component = "button", .part = "root", .text = "全屏" });
    try testing.expect(d.fullscreen);
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "app_shell", .part = "header" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "app_shell", .part = "sidebar" }));
    try testing.expectEqual(@as(f32, 0), (try h.get(.{ .component = "app_shell", .part = "column" })).box.y);
    const exit = try h.get(.{ .component = "button", .part = "root", .text = "退出全屏" });
    try testing.expect(exit.box.x > 1800 and exit.box.y < 20);
    try h.press(.escape);
    try h.frame();
    try testing.expect(!d.fullscreen);
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "app_shell", .part = "header" }));

    // 顶栏的导航：在品牌格后面、占中间；右边的工具按内容宽靠结束边
    d.with_nav = true;
    try h.frame();
    try h.frame();
    const nav = try h.get(.{ .component = "app_shell", .part = "nav" });
    const content = try h.get(.{ .component = "app_shell", .part = "header_content" });
    try testing.expect(nav.box.x >= 256 and nav.box.w > content.box.w);
    try testing.expectApproxEqAbs(nav.box.x + nav.box.w, content.box.x - 21, 2);
    d.with_nav = false;

    // 窄窗口：菜单按钮打开抽屉，里面是侧栏的导航；点了链接就关上
    var h2 = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 900, .height = 700 });
    try h2.frame();
    try h2.frame();
    try testing.expectEqual(@as(usize, 0), h2.count(.{ .component = "drawer", .part = "root" }));
    try h2.click(.{ .component = "button", .part = "root", .text = "打开导航" });
    try h2.advance(0.4);
    try testing.expectEqual(@as(usize, 1), h2.count(.{ .component = "drawer", .part = "root" }));
    try h2.click(.{ .component = "nav_item", .text = "首页" });
    try testing.expectEqual(@as(u32, 1), d.visited);
    // 下一帧开始离场（120 ms），滑完就没了
    try h2.frame();
    try h2.advance(0.4);
    try testing.expectEqual(@as(usize, 0), h2.count(.{ .component = "drawer", .part = "root" }));
}
