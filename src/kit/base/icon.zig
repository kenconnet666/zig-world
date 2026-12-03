//! 图标：画 lucide 格式的矢量图标（`kit.lucide`），默认 1em 见方、跟随所在文字的大小和颜色。对照 vue-tsx-pro base/Icon。
//!
//!   g.icon(&kit.lucide.search, .{});                                装饰性：读屏看不到
//!   g.icon(&kit.lucide.trash_2, .{ .label = "删除", .tone = .danger }); 有名称：读屏念成图片
//!
//! 描线动画（一笔画出）是 `drawProgress`：组件记下开始的时刻，把进度写进图标叶子的 raw.draw_progress（Checkbox 的对勾、Result 的图标）。
//!
//! 和 vue-tsx-pro 的不同（写法）：图标数据是编译期常量（生成的 `kit.lucide`），不按名字查；
//! 数字像素的 size 不做（组件库里只用档位）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    pub const component = "icon";
};

/// 描线动画的时长（秒）：同对面 Icon 的 draw，主题 xl（500 ms）、enter 缓动
pub const draw_s: f64 = 0.5;

/// 描线动画这一帧的进度：start 是开始的时刻（组件存着，null 是没在画）；画完或减少动效时把 start 清掉、返回 null（画完整的），
/// 画的时候要下一帧。返回值写进图标叶子的 raw.draw_progress
pub fn drawProgress(g: *Gui, start: *?f64) ?f32 {
    const s = start.* orelse return null;
    const now = g.input().time;
    const x: f32 = @floatCast((now - s) / draw_s);
    if (x >= 1 or g.core.reduced_motion) {
        start.* = null;
        return null;
    }
    g.core.wakeAt(now + 1.0 / 120.0);
    return ui.ease(.enter, @max(x, 0));
}

/// 字号档位；inherit 跟着所在文字（vue-tsx-pro 的 1em）
pub const Size = enum { inherit, xs, sm, md, lg, xl, xxl };
/// 色调（同 vue-tsx-pro TextTone）；inherit 跟着文字色
pub const Tone = enum { inherit, neutral, muted, accent, danger, success, warning, info };

pub const Look = struct {
    size: Size = .inherit,
    tone: Tone = .inherit,
    stroke: ui.Stroke = .md,
};

pub const Own = struct {
    size: ?Size = null,
    tone: ?Tone = null,
    stroke: ?ui.Stroke = null,
    /// 读屏念的名称；给了是图片（role image），不给是装饰性的（对读屏隐藏）
    label: ?[]const u8 = null,
};

pub const docs = .{
    .size = "字号档位，不写时 1em、跟随所在文字",
    .tone = "色调（状态图标：成功、警告……）；不写时跟随文字颜色",
    .stroke = "线宽档（图标 24 格画布上的单位：xs 1、sm 1.5、md 2、lg 2.5、xl 3）",
    .label = "读屏念的名称；不给时图标是装饰性的",
};

/// 角色和读屏可见性由组件按 label 管
pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .hidden } } };

pub const Props = ui.PropsOf(@This());

/// 图标部件的盒子：1em 见方、不被挤压（同 vue-tsx-pro iconRecipe：width / height 1em、flex-shrink 0）。
/// 别的组件里的图标部件（按钮的 icon、输入框的清除……）也用它，保证和 Icon 一样大
pub const box: ui.KitDiv = .{
    .layout = .{ .width = .xs, .height = .xs, .shrink = .off },
    .a11y = .{ .hidden = .on },
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = box },
    .variants = .{
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .tone = .{
            .neutral = .{ .root = .{ .look = .{ .foreground = .text } } },
            .muted = .{ .root = .{ .look = .{ .foreground = .text_muted } } },
            .accent = .{ .root = .{ .look = .{ .foreground = .accent_text } } },
            .danger = .{ .root = .{ .look = .{ .foreground = .danger_text } } },
            .success = .{ .root = .{ .look = .{ .foreground = .success_text } } },
            .warning = .{ .root = .{ .look = .{ .foreground = .warning_text } } },
            .info = .{ .root = .{ .look = .{ .foreground = .info_text } } },
        },
        .stroke = ui.axisTable(Part, .root, "look", "stroke", ui.Stroke),
    },
};

const labelled: ui.KitDiv = .{ .a11y = .{ .role = .image, .hidden = .off } };

pub fn icon(g: *Gui, v: *const ui.Vector, o: Props) void {
    const m = g.resolve(@This(), o);
    // label 只给读屏（写在 a11y 上）：图标是叶子，节点的文字会画出来
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.node().vector = v;
    if (m.label) |l| {
        var d = labelled;
        d.a11y.label = l;
        el.patchRoot(&d);
    }
}
