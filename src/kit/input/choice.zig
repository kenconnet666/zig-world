//! 勾选类控件（Checkbox、Switch，以后的 Radio）共用的配方和结构，对照 vue-tsx-pro input/choice/choice-styles：
//!
//!   root（整块可点、可聚焦）> control（和第一行文字一样高，竖直居中）> input（方框 / 轨道）> indicator（对勾 / 滑块）
//!                            > label（文字；有说明时文字在上、说明在下）> text、description
//!                            > end（结束边的内容：价格、标记）
//!
//! 方框、轨道、滑块的交互状态跟着根（`input.follow_parent`）：指针停在文字上时轨道也是悬停的样子、键盘聚焦时焦点环画在方框上
//!（同网页里 label 悬停时它的控件也是 :hover）。形状（kind）、勾选、出错是档位，由组件按自己的状态给；色调、字号是参数。
//! 主题里定制写 `choice`（同对面的 components.Choice）。
//!
//! 和 vue-tsx-pro 的不同：没有原生 input，键盘（空格切换）、读屏的角色和勾选状态由内核给；Enter 不切换（同原生）。
//! 卡片外观（card）：整块是一张带边框的卡片，选中时边框换成色调色、底色换成色调的浅底（对面是色调色混 8% 表面色，
//! 这里用 *_soft；自己定的）。卡片组横排时按宽度分列，每张不窄于 14rem（对面是 14em，网格的最小宽现在只有 rem 的档位）。
//! 动画同对面（时长 fast 0.12 秒、标准缓动，组件按时间算，motion/tween.zig）：开关的滑块滑过去（排好之后平移，行程是轨道宽减轨道高，
//! 取上一帧的轨道；对面是 margin-inline-start 的过渡），单选的圆点从 0 放大（对面是 scale 0 → 1，这里改圆点的宽高，中心不动）。
//! 开关的加载中（loading）：滑块里转圈（0.75em、色调色，防闪烁同对面 useDelayedLoading），点击无效、读屏 busy。
//! 开关轨道里的文字或图标（checked_content / unchecked_content、checked_icon / unchecked_icon）：两份都排进轨道、不显示的那份高度为 0，轨道宽取较宽的（切换时宽度不跳），
//! 对读屏隐藏；文字在滑块的另一侧，小一号、半粗，打开时是色调的对比色。对面叠在网格的同一格里，这里滑块在排版流里、文字区撑开
//!（左右位置和对面一样：滑块那侧让出滑块加边距，另一侧 0.3125em）。
//! 未做（记下）：勾上时对勾的描线动画（要虚线 / 描线进度，内核还没有）、结束边放任意内容（现在是一段文字）。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const tween = @import("../motion/tween.zig");
const delayed_loading = @import("../motion/delayed_loading.zig");

pub const Part = enum {
    root,
    control,
    input,
    indicator,
    /// 开关轨道里的文字区（撑开轨道、文字居中）
    content,
    /// 轨道里的一份文字（开、关各一份）
    content_text,
    /// 轨道里的一个图标（开、关各一个）
    content_icon,
    label,
    text,
    description,
    end,
    pub const component = "choice";
};

pub const Kind = enum { checkbox, radio, switch_ };
pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Size = enum { inherit, xs, sm, md, lg, xl };

/// kind、checked、wide 由组件给（不是参数）；wide 是开关的轨道里有文字
pub const Look = struct { kind: Kind = .checkbox, checked: bool = false, tone: Tone = .accent, size: Size = .inherit, invalid: bool = false, card: bool = false, wide: bool = false };

pub const Own = struct {
    tone: ?Tone = null,
    size: ?Size = null,
    invalid: ?bool = null,
    disabled: ?bool = null,
    /// 只读：能聚焦、读屏照常念，勾选状态不能改（查看详情、审批时）；外观照常
    readonly: ?bool = null,
    /// 文字下方的说明（次要颜色、小一号）
    description: ?[]const u8 = null,
    /// 复选框：部分勾选（“全选”下面只选了一部分），显示横线，读屏念“部分选中”
    indeterminate: ?bool = null,
    /// 卡片外观：整块是一张带边框的卡片，选中时边框和底色换成色调色；在组里不写时跟着组
    card: ?bool = null,
    /// 结束边的文字（价格、标记），卡片外观时常用
    end: ?[]const u8 = null,
    /// 开关：切换中（等接口返回），滑块里转圈、点击无效、读屏 busy
    loading: ?bool = null,
    /// 开关：打开时轨道里的文字（“开”）；给了它或 unchecked_content 时轨道随文字加宽
    checked_content: ?[]const u8 = null,
    /// 开关：关着时轨道里的文字（“关”）
    unchecked_content: ?[]const u8 = null,
    /// 开关：打开时轨道里的图标（月亮），写了就不显示 checked_content
    checked_icon: ?*const ui.Vector = null,
    /// 开关：关着时轨道里的图标（太阳）
    unchecked_icon: ?*const ui.Vector = null,
};

pub const docs = .{
    .tone = "勾选 / 打开时的色调（同 Button、Badge 那一套），默认 accent",
    .size = "字号档位（方框、轨道随之缩放）；inherit 跟着上下文",
    .invalid = "校验未通过：方框描边和焦点环变成危险色",
    .disabled = "不可用",
    .readonly = "只读：能聚焦，勾选状态不能改；外观照常",
    .description = "文字下方的说明",
    .indeterminate = "复选框的部分勾选：显示横线",
    .card = "卡片外观：整块是带边框的卡片，选中时边框和底色换成色调色",
    .end = "结束边的文字（价格、标记）",
    .loading = "开关切换中：滑块里转圈，点击无效",
    .checked_content = "开关打开时轨道里的文字；轨道随文字加宽",
    .unchecked_content = "开关关着时轨道里的文字",
    .checked_icon = "开关打开时轨道里的图标（盖过 checked_content）",
    .unchecked_icon = "开关关着时轨道里的图标（盖过 unchecked_content）",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .checked, .busy } } };
pub const Props = ui.PropsOf(@This());

/// 色调 × 形状的勾选样式：方框 / 轨道是色调的实底，对勾用色调的对比色描、圆点和滑块用它填
fn toneCompounds() [@typeInfo(Tone).@"enum".field_names.len * 4]ui.Recipe(Part, Look).Compound {
    @setEvalBranchQuota(10_000);
    var list: [@typeInfo(Tone).@"enum".field_names.len * 4]ui.Recipe(Part, Look).Compound = undefined;
    var i = 0;
    for (@typeInfo(Tone).@"enum".field_names) |name| {
        const tone = @field(Tone, name);
        const fill = @field(ui.Color, name);
        const contrast = @field(ui.Color, name ++ "_contrast");
        const hover = @field(ui.Color, name ++ "_hover");
        const input: ui.KitDiv = .{ .look = .{ .background = fill, .border = .{ .color = fill } } };
        list[i] = .{ .when = .{ .tone = tone, .checked = true, .kind = .checkbox }, .parts = .{ .input = input, .indicator = .{ .look = .{ .foreground = contrast } } } };
        list[i + 1] = .{ .when = .{ .tone = tone, .checked = true, .kind = .radio }, .parts = .{ .input = input, .indicator = .{ .look = .{ .background = contrast } } } };
        // 打开的开关悬停：对面是色调色混 12% 正文色，这里用色调的悬停色（实底按钮的悬停，同样是加深 / 调亮一档；自己定的）
        list[i + 2] = .{ .when = .{ .tone = tone, .checked = true, .kind = .switch_ }, .parts = .{
            .input = .{ .look = .{ .background = fill, .border = .{ .color = .transparent } }, .states = .{ .hover = .{ .background = hover } } },
            .indicator = .{ .look = .{ .background = contrast } },
            .content = .{ .look = .{ .foreground = contrast } },
        } };
        // 卡片选中：边框和浅底换成色调色
        list[i + 3] = .{ .when = .{ .tone = tone, .checked = true, .card = true }, .parts = .{ .root = .{
            .look = .{ .background = @field(ui.Color, name ++ "_soft"), .border = .{ .color = fill } },
            .states = .{ .hover = .{ .border_color = fill } },
        } } };
        i += 4;
    }
    return list;
}

const em = struct {
    fn box(comptime w: f32, comptime h: f32) ui.Raw {
        return .{ .width_em = w, .height_em = h };
    }
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 控件和文字一行，整块可点；点击区域不小于 24px（WCAG 2.5.8）
        .root = .{
            .layout = .{ .direction = .row, .gap = .sm, .align_items = .start },
            .look = .{ .foreground = .text },
            .text = .{ .line_height = .normal },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .states = .{ .disabled = .{ .opacity = .disabled } },
            .raw = .{ .min_height_px = 24 },
        },
        // 和第一行文字一样高（行高 1.5em），方框、轨道在里面竖直居中
        .control = .{ .layout = .{ .direction = .column, .align_items = .center, .justify = .center, .shrink = .off }, .input = .{ .follow_parent = .on }, .raw = .{ .height_em = 1.5 } },
        .input = .{
            .layout = .{ .direction = .column, .align_items = .center, .justify = .center },
            .look = .{ .background = .surface, .border = .{ .width = .xs, .color = .border_strong } },
            .input = .{ .follow_parent = .on },
            .motion = .{ .transition = .colors, .duration = .fast },
            .states = .{ .focus = .{ .ring = .accent } },
        },
        .indicator = .{ .input = .{ .follow_parent = .on }, .a11y = .{ .hidden = .on } },
        // 轨道里的文字区：撑开、文字居中；关着时文字在滑块右边（右边留 0.125em，加上轨道的内边距共 0.3125em）
        .content = .{
            .layout = .{ .direction = .column, .align_items = .center, .justify = .center, .grow = .on },
            .look = .{ .foreground = .text },
            .a11y = .{ .hidden = .on },
            .raw = .{ .padding_right_em = 0.125 },
        },
        // 小一号、半粗、行高 1（对面 relativeFontSizes.xs、semibold）
        .content_text = .{ .text = .{ .weight = .semibold, .line_height = .none, .wrap = .off }, .raw = .{ .font_scale = 0.86 } },
        // 图标 1em（按小一号的字号，同对面 contentText 里的 Icon）
        .content_icon = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .raw = .{ .font_scale = 0.86 } },
        .label = .{ .layout = .{ .direction = .column, .min_width = .none } },
        // 次要颜色、小一号（对面 relativeFontSizes.xs）
        .description = .{ .look = .{ .foreground = .text_muted }, .raw = .{ .font_scale = 0.86 } },
        .end = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .shrink = .off, .push_end = .on } },
    },
    .variants = .{
        .kind = .{
            .checkbox = .{
                .input = .{ .look = .{ .radius = .{ .all = .sm } }, .raw = em.box(1.125, 1.125) },
                .indicator = .{ .look = .{ .stroke = .xl }, .raw = em.box(0.875, 0.875) },
            },
            .radio = .{
                .input = .{ .look = .{ .radius = .{ .all = .full } }, .raw = em.box(1.125, 1.125) },
                .indicator = .{ .look = .{ .radius = .{ .all = .full } }, .raw = em.box(0.45, 0.45) },
            },
            // 轨道：滑块靠起始边，打开后移到结束边（离轨道外边都是 0.1875em：对面的百分比外边距按网格格子算，格子就是整个轨道）。
            // 对面轨道的描边是透明的，这里不画边框；出错时才加上红色描边（滑块往里挪 2px，自己定的）
            .switch_ = .{
                .input = .{
                    .layout = .{ .direction = .row, .justify = .start },
                    .look = .{ .radius = .{ .all = .full }, .background = .border_strong, .border = .{ .width = .none, .color = .transparent } },
                    .states = .{ .hover = .{ .background = .border_strong_hover } },
                    .raw = .{ .height_em = 1.25, .padding_x_em = 0.1875 },
                },
                // 滑块里能放转圈（加载中）
                .indicator = .{
                    .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off },
                    .look = .{ .radius = .{ .all = .full }, .background = .background, .shadow = .sm },
                    .raw = em.box(0.875, 0.875),
                },
            },
        },
        .checked = .{
            .@"false" = .{ .root = .{ .a11y = .{ .checked = .no } } },
            .@"true" = .{ .root = .{ .a11y = .{ .checked = .yes } } },
        },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        // 卡片外观：整块一张带边框的卡片（套餐、配送方式、模板），文字撑开、结束边的内容贴右
        .card = .{ .@"true" = .{
            .root = .{
                .layout = .{ .width = .fill, .padding = .{ .all = .md } },
                .look = .{ .background = .surface, .radius = .{ .all = .md }, .border = .{ .width = .xxs, .color = .border } },
                .motion = .{ .transition = .colors, .duration = .fast },
                .states = .{ .hover = .{ .border_color = .border_strong } },
            },
            // 没有说明时文字直接在根下：两种都撑开
            .label = .{ .layout = .{ .grow = .on } },
            .text = .{ .layout = .{ .grow = .on } },
        } },
    },
    .compound = &(toneCompounds() ++ [_]ui.Recipe(Part, Look).Compound{
        // 没勾上：对勾、圆点不显示
        .{ .when = .{ .kind = .checkbox, .checked = false }, .parts = .{ .indicator = .{ .look = .{ .opacity = .hidden } } } },
        // 轨道宽 2.25em；里面有文字时随文字加宽、至少 2.25em
        .{ .when = .{ .kind = .switch_, .wide = false }, .parts = .{ .input = .{ .raw = .{ .width_em = 2.25 } } } },
        .{ .when = .{ .kind = .switch_, .wide = true }, .parts = .{ .input = .{ .raw = .{ .min_width_em = 2.25 } } } },
        .{ .when = .{ .kind = .switch_, .checked = true }, .parts = .{
            .input = .{ .layout = .{ .justify = .end } },
            // 打开时文字在滑块左边
            .content = .{ .raw = .{ .padding_x_em = 0.125, .padding_right_em = 0 } },
        } },
        // 出错排在最后：开关的轨道描边是透明的，红色描边要盖过它
        .{ .when = .{ .invalid = true }, .parts = .{ .input = .{ .look = .{ .border = .{ .width = .xs, .color = .danger } }, .states = .{ .focus = .{ .ring = .danger } } } } },
    }),
};

/// 复选组、单选组的外层（role group）：竖排间距 xs；横排放不下换行、列间距 lg、至少和单行控件一样高、竖直居中
///（和输入框放一排时文字在一条线上）。组上的 disabled / readonly / invalid 传给组里的每一项。
/// 和 vue-tsx-pro 的不同：主题里单独写 `choice_group`（对面是 components.Choice 的 group 部件）：组和项的档位不同，分开登记更清楚（自己定的）
pub const Group = struct {
    pub const Part = enum {
        root,
        pub const component = "choice_group";
    };
    pub const Orientation = enum { vertical, horizontal };
    pub const Look = struct { orientation: Orientation = .vertical, card: bool = false };
    pub const Own = struct {
        orientation: ?Orientation = null,
        /// 卡片外观：组里每一项都是卡片；横排时按宽度分列（每张不窄于 14rem）
        card: ?bool = null,
        disabled: ?bool = null,
        readonly: ?bool = null,
        invalid: ?bool = null,
    };
    pub const docs = .{
        .orientation = "排列方向：vertical 竖排（默认），horizontal 横排、放不下换行",
        .card = "卡片外观：组里每一项都是卡片；横排时按宽度分列",
        .disabled = "整组不可用",
        .readonly = "整组只读",
        .invalid = "整组校验未通过",
    };
    pub const managed = .{ .root = .{ .a11y = .{.role} } };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Group.Part, Group.Look) = .{
        .base = .{ .root = .{ .a11y = .{ .role = .group } } },
        .variants = .{ .orientation = .{
            .vertical = .{ .root = .{ .layout = .{ .direction = .column, .gap = .xs } } },
            .horizontal = .{ .root = .{ .layout = .{ .direction = .row, .wrap = .on, .align_items = .center, .gap = .lg, .row_gap = .xs, .min_height = .control } } },
        } },
        // 卡片一样高（盖过横排的竖直居中）：竖排一列、横排按宽度分列
        .compound = &.{
            .{ .when = .{ .card = true, .orientation = .vertical }, .parts = .{ .root = .{ .layout = .{ .columns = .of(1), .gap = .sm, .align_items = .stretch } } } },
            .{ .when = .{ .card = true, .orientation = .horizontal }, .parts = .{ .root = .{ .layout = .{ .min_item = .item_md, .gap = .sm, .align_items = .stretch } } } },
        },
    };

    /// 开一组；组上的状态传给里面的勾选类控件（它们自己写了的优先）
    pub fn open(g: *Gui, label: []const u8, o: Group.Props, arrow_nav: ui.ArrowNav) ui.El(Group) {
        const m = g.resolve(Group, o);
        const look = ui.lookOf(Group.Look, m);
        const el = g.open(Group, label, &m, g.recipeParts(@TypeOf(Group.recipe), &Group.recipe, look));
        // 单选组的方向键到头绕回（同原生 radio）
        if (arrow_nav != .unset) el.patchRoot(&.{ .input = .{ .arrow_nav = arrow_nav, .arrow_loop = .on } });
        if (m.disabled != null or m.readonly != null or m.invalid != null or m.card != null)
            g.core.provide(Props_, .{ .disabled = m.disabled, .readonly = m.readonly, .invalid = m.invalid, .card = m.card });
        return el;
    }

    /// 组里的方向键导航顺着排列方向
    pub fn arrowOf(o: Orientation) ui.ArrowNav {
        return if (o == .horizontal) .horizontal else .vertical;
    }
};

const Props_ = Props;

/// 开一个勾选类控件；`indicator` 是方框里画的东西（对勾、横线；圆点和滑块是 null，按配方画成圆）。
/// 点击、空格切换（不可用、只读时不切换），返回值的 changed 表示这一帧切换了
/// 哪一种控件、怎么切换
pub const Spec = struct {
    kind: Kind,
    role: ui.Role,
    /// 方框里画的东西（对勾、横线）；圆点和滑块是 null，按配方画成圆
    indicator: ?*const ui.Vector = null,
    /// select：只会选中不会取消（单选），方向键把焦点移过来时也选中
    mode: enum { toggle, select } = .toggle,
    /// 不进 Tab 顺序（单选组里没选中的项：整组一个 Tab 位置）
    tab_skip: bool = false,
};

/// 对勾描线的时长（秒）：对面 useAnimate 取主题的 md（200 ms）、标准缓动
const draw_s: f64 = 0.2;

pub fn build(g: *Gui, spec: Spec, label: []const u8, checked: *bool, o: Props) ui.Response {
    var m = g.resolve(@This(), o);
    // 在字段里时沿用字段的状态（控件上自己写了的优先）
    const fs = @import("field.zig").stateOf(g);
    if (m.invalid == null) m.invalid = fs.invalid;
    const disabled = m.disabled orelse fs.disabled;
    const readonly = m.readonly orelse fs.readonly;
    var look = ui.lookOf(Look, m);
    look.kind = spec.kind;
    look.wide = spec.kind == .switch_ and (m.checked_content != null or m.unchecked_content != null or m.checked_icon != null or m.unchecked_icon != null);
    // 部分勾选也算勾上（方框是实底）
    look.checked = checked.* or (m.indeterminate orelse false);
    var el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    el.setDisabled(disabled);
    var r = el.response();
    const in = g.input();
    const loading = m.loading orelse false;
    const wants = switch (spec.mode) {
        .toggle => r.clicked,
        .select => !checked.* and (r.clicked or (in.focus_by_arrow and in.focused == r.id and !disabled)),
    };
    // 只读、切换中不切换
    if (wants and !readonly and !loading) {
        checked.* = if (spec.mode == .toggle) !checked.* else true;
        r.changed = true;
        // 这一帧就画新状态：后面要建的部件按新的档位取配方（根在两种状态下只差读屏的 checked，下面单独标）
        look.checked = checked.* or (m.indeterminate orelse false);
        el.parts = g.recipeParts(@TypeOf(recipe), &recipe, look);
    }
    var patch: ui.KitDiv = .{
        .a11y = .{
            .role = spec.role,
            .checked = if (m.indeterminate orelse false) .mixed else if (checked.*) .yes else .no,
            .busy = if (loading) .on else .unset,
        },
        .input = .{ .tab_stop = if (spec.tab_skip) .skip else .unset },
    };
    fs.describe(&patch, m.invalid);
    el.patchRoot(&patch);
    {
        const c = el.child(.control, "");
        defer c.close();
        const box = c.child(.input, "");
        defer box.close();
        // 滑块、圆点这一帧走到哪（0 关 → 1 开）；复选框的对勾不走这个，是下面的描线
        const target: f32 = if (look.checked) 1 else 0;
        const k: f32 = if (spec.kind == .checkbox) target else @floatCast(tween.step(g, g.state(tween.State, el.id() ^ 0x7E3E_0000, .{}), target, .{ .duration = 0.12 }));
        switch (spec.kind) {
            .switch_ => buildTrack(g, el, box, m, look, k, loading),
            .radio => {
                // 圆点从 0 放大到 0.45em（同对面 scale 0 → 1；在方框里居中，宽高变了中心不动）
                const dot: ui.KitDiv = .{ .raw = .{ .width_em = 0.45 * k, .height_em = 0.45 * k } };
                box.leafWith(.indicator, "", if (k < 1) &dot else null);
            },
            .checkbox => if (spec.indicator) |v| {
                // 用户点击勾上时对勾一笔画出（同对面 Icon draw）；初次显示、外部改值、部分勾选不播，减少动效时直接画好
                const drawn = g.state(?f64, el.id() ^ 0xD8A3_0000, null);
                const now = in.time;
                if (r.changed and checked.* and !(m.indeterminate orelse false) and !g.core.reduced_motion) drawn.* = now;
                if (!look.checked) drawn.* = null;
                var p: f32 = 1;
                if (drawn.*) |start| {
                    const x: f32 = @floatCast((now - start) / draw_s);
                    if (x >= 1) drawn.* = null else {
                        p = ui.ease(.standard, x);
                        g.core.wakeAt(now + 1.0 / 120.0);
                    }
                }
                box.vectorLeaf(.indicator, v, if (p < 1) &.{ .raw = .{ .draw_progress = p } } else null);
            } else box.leaf(.indicator, ""),
        }
    }
    if (m.description) |d| {
        const l = el.child(.label, "");
        defer l.close();
        l.leaf(.text, label);
        l.leaf(.description, d);
    } else if (label.len > 0) el.leaf(.text, label);
    if (m.end) |e| {
        const end = el.child(.end, "");
        defer end.close();
        end.leaf(.end, e);
    }
    return r;
}

/// 开关的轨道里面：文字区（有文字时，在滑块的另一侧）和滑块。滑块排在当前状态的位置，过渡中按 k 平移回显示的位置：
/// 行程 = 轨道宽 − 轨道高（滑块 0.875em 加两边各 0.1875em 正好是轨道高 1.25em），取上一帧的轨道。
fn buildTrack(g: *Gui, el: ui.El(@This()), box: ui.El(@This()), m: anytype, look: Look, k: f32, loading: bool) void {
    const content_first = look.wide and look.checked;
    if (content_first) buildContent(g, box, m, look.checked);
    var thumb: ui.KitDiv = .{};
    const target: f32 = if (look.checked) 1 else 0;
    if (k != target) if (g.core.lastRect(box.id())) |rect| {
        const travel = (rect[2] - rect[3]) / g.core.media.scale;
        thumb.raw.translate_px = .{ (k - target) * travel, 0 };
    };
    // 文字区在前在后会换：给 key，滑块的 id 不变
    _ = g.core.key(0x7B0B);
    if (delayed_loading.shown(g, el.id(), loading)) {
        const th = box.childWith(.indicator, "", &thumb);
        defer th.close();
        const fill: ui.Color = switch (look.tone) {
            inline else => |tn| @field(ui.Color, @tagName(tn)),
        };
        _ = g.core.key(0x591);
        g.spinner(.{ .look = .{ .foreground = fill }, .raw = .{ .font_scale = 0.75 } });
    } else box.leafWith(.indicator, "", &thumb);
    if (look.wide and !look.checked) buildContent(g, box, m, look.checked);
}

/// 轨道里的文字或图标：开、关两份都排进去，不显示的那份高 0、透明（只占宽度，轨道取较宽的）
fn buildContent(g: *Gui, box: ui.El(@This()), m: anytype, checked: bool) void {
    _ = g.core.key(0xC047);
    const c = box.child(.content, "");
    defer c.close();
    const hidden: ui.KitDiv = .{ .look = .{ .opacity = .hidden }, .raw = .{ .height_px = 0 } };
    const sides = [2]struct { icon: ?*const ui.Vector, text: ?[]const u8, shown: bool }{
        .{ .icon = m.checked_icon, .text = m.checked_content, .shown = checked },
        .{ .icon = m.unchecked_icon, .text = m.unchecked_content, .shown = !checked },
    };
    for (sides) |s| {
        const extra: ?*const ui.KitDiv = if (s.shown) null else &hidden;
        if (s.icon) |v| c.vectorLeaf(.content_icon, v, extra) else c.leafWith(.content_text, s.text orelse "", extra);
    }
}
