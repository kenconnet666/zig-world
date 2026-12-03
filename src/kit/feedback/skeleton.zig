//! 骨架屏：内容加载时的占位，一道光带从起始边扫过（内核 motion.shimmer）。对照 vue-tsx-pro feedback/Skeleton、SkeletonText。
//!
//!   g.skeleton(.{ .shape = .circle });                         常用形状：文字行、标题、头像、按钮、图片、铺满、圆盘
//!   g.skeleton(.{ .shape = .heading, .delay = kit.skeleton.stagger });   几块骨架依次扫过
//!   g.skeletonText(.{ .lines = 3 });                           多行文字，最后一行短一些
//!   {
//!       const sk = g.skeletonScope(app.loading, .{});            包着真实内容：加载时内容照常排版但看不见、点不到
//!       defer sk.end();
//!       _ = g.text(user.name, .{});
//!   }
//!
//! 外观同对面：底色是正文色的 9%（token skeleton：叠在任何表面上都深一档），光带再叠一层；圆角 sm；
//! 2 秒一轮（1.4 秒扫过、停 0.6 秒），减少动效时不扫。占位对读屏隐藏（整块区域在外层标 busy）。
//! 包着内容时占位正好是内容的大小，加载完换成内容时布局不跳；不在加载时不建节点，内容直接在父节点里。
//!
//! 和 vue-tsx-pro 的不同：包着内容是作用域写法；延迟用秒（对面毫秒），间隔常量 `stagger`（0.12 秒，对面 SHIMMER_STAGGER）。
//! 未做（记下）：从右到左时反向扫、高对比下的 GrayText、骨架换成内容时的淡入（shimmerStyles.reveal）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    content,
    pub const component = "skeleton";
};

/// 常用形状；none 时大小由包着的内容或调用方给
pub const Shape = enum { none, text, heading, circle, button, image, fill, disc };
pub const Look = struct { shape: Shape = .none, wrapping: bool = false };

pub const Own = struct {
    shape: ?Shape = null,
    /// 扫光的延迟（秒）：几块骨架依次扫过、连成一道波，用 `stagger` 的倍数
    delay: ?f32 = null,
};

pub const docs = .{
    .shape = "常用形状：text 一行字（高 1em、占满宽）、heading 标题（高 1.5em、四成宽）、circle 头像（2.5em）、button 按钮（控件高、宽 6em）、image 图片（16:9）、fill 铺满、disc 占满高度的圆；不写时大小由内容或调用方给",
    .delay = "扫光的延迟（秒）：几块骨架依次扫过，用 stagger（0.12 秒）的倍数",
};

pub const Props = ui.PropsOf(@This());

/// 多行骨架相邻两行的扫光间隔（秒）：一屏七八行时整道波约一秒扫完（同对面 SHIMMER_STAGGER）
pub const stagger: f32 = 0.12;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .look = .{ .background = .skeleton, .radius = .{ .all = .sm } },
            .a11y = .{ .hidden = .on },
            // 出现时淡入（同对面 shimmerStyles.reveal：lg 300 ms、enter 缓动），不硬切
            .motion = .{ .shimmer = .on, .enter = .fade, .duration = .slow, .easing = .enter },
        },
        // 包着的内容：照常排版、看不见、点不到也不能聚焦
        .content = .{ .look = .{ .opacity = .hidden }, .input = .{ .inert = .on } },
    },
    .variants = .{
        .shape = .{
            .text = .{ .root = .{ .layout = .{ .width = .fill }, .raw = .{ .height_em = 1 } } },
            .heading = .{ .root = .{ .raw = .{ .width_pct = 40, .height_em = 1.5 } } },
            .circle = .{ .root = .{ .layout = .{ .shrink = .off }, .look = .{ .radius = .{ .all = .full } }, .raw = .{ .width_em = 2.5, .height_em = 2.5 } } },
            .button = .{ .root = .{ .layout = .{ .height = .control, .shrink = .off }, .look = .{ .radius = .{ .all = .md } }, .raw = .{ .width_em = 6, .min_height_px = 24 } } },
            .image = .{ .root = .{ .layout = .{ .width = .fill, .aspect = .video }, .look = .{ .radius = .{ .all = .md } } } },
            .fill = .{ .root = .{ .layout = .{ .width = .fill, .height = .fill } } },
            .disc = .{ .root = .{ .layout = .{ .height = .fill, .aspect = .square, .align_self = .center }, .look = .{ .radius = .{ .all = .full } } } },
        },
    },
};

const Self = @This();

fn delayed(m: Props) ui.KitDiv {
    return .{ .raw = .{ .shimmer_delay = m.delay } };
}

/// 列表加载中的几行骨架（Listbox、下拉、树、命令面板）：一行一个文字条、依次扫过、越往下越短；
/// pad_y 是每条的上下外边距（让骨架行和那个列表的行一样高）
pub fn listRows(g: *Gui, n: usize, pad_y: f32) void {
    for (0..n) |k| {
        const f: f32 = @floatFromInt(k);
        skeleton(g, .{ .shape = .text, .delay = f * stagger, .raw = .{ .width_pct = 85 - f * 15, .margin_px = .{ pad_y, 8, pad_y, 8 } } });
    }
}

/// 不包内容的占位（形状或调用方给大小）
pub fn skeleton(g: *Gui, o: Props) void {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    if (m.delay != null) el.patchRoot(&delayed(m));
}

/// 包着内容的骨架：`defer sk.end()`；不在加载时不建节点
pub const Scope = struct {
    root: ?ui.El(Self) = null,
    content: ?ui.El(Self) = null,
    pub fn end(s: Scope) void {
        if (s.content) |c| c.close();
        if (s.root) |r| r.close();
    }
};

pub fn skeletonScope(g: *Gui, loading: bool, o: Props) Scope {
    if (!loading) return .{};
    const m = g.resolve(@This(), o);
    var look = ui.lookOf(Look, m);
    look.wrapping = true;
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    if (m.delay != null) el.patchRoot(&delayed(m));
    _ = g.core.key(0x5C);
    return .{ .root = el, .content = el.child(.content, "") };
}

/// 多行文字的骨架：几行 text 形状，最后一行六成宽；行间距 sm（1em 的行加 0.5em，接近正文 1.5 的行高）；
/// 各行的扫光依次错开 `stagger`，像一道波从上往下扫过。主题里单独写 skeleton_text
pub const Text = struct {
    pub const Part = enum {
        root,
        line,
        pub const component = "skeleton_text";
    };
    pub const Look = struct {};
    pub const Own = struct {
        /// 行数，默认 3
        lines: ?u32 = null,
        /// 第一行扫光的延迟（秒），之后每行再晚 stagger
        delay: ?f32 = null,
    };
    pub const docs = .{
        .lines = "行数，默认 3",
        .delay = "第一行扫光的延迟（秒），之后每行再晚 stagger：接在前面的骨架（标题、头像）后面扫",
    };
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Text.Part, Text.Look) = .{ .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .sm }, .a11y = .{ .hidden = .on } },
        .line = Self.recipe.base.root,
    } };
};

pub fn skeletonText(g: *Gui, o: Text.Props) void {
    const m = g.resolve(Text, o);
    const el = g.open(Text, "", &m, g.recipeParts(@TypeOf(Text.recipe), &Text.recipe, .{}));
    defer el.close();
    const n = m.lines orelse 3;
    const d0 = m.delay orelse 0;
    for (0..n) |k| {
        _ = g.core.key(k + 1);
        const last = n > 1 and k == n - 1;
        el.leafWith(.line, "", &.{
            .layout = .{ .width = if (last) .unset else .fill },
            .raw = .{ .height_em = 1, .width_pct = if (last) 60 else null, .shimmer_delay = d0 + @as(f32, @floatFromInt(k)) * stagger },
        });
    }
}

test "骨架：形状的大小；包着内容时和内容一样大、内容看不见也点不到；不在加载时内容照常可点；多行的最后一行六成宽" {
    const D = struct {
        loading: bool = true,
        clicks: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .width = .fill } });
            defer col.end();
            g.skeleton(.{ .shape = .circle });
            g.skeleton(.{ .shape = .text, .delay = stagger });
            g.skeletonText(.{});
            const row = g.flex(.{});
            defer row.end();
            const sk = g.skeletonScope(d.loading, .{});
            defer sk.end();
            if (g.button("保存", .{}).clicked) d.clicks += 1;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 400 });
    try h.frame();
    const t = std.testing;
    const circle = try h.get(.{ .component = "skeleton", .nth = 0 });
    try t.expectApproxEqAbs(@as(f32, 35), circle.box.w, 0.5);
    try t.expectEqual(ui.Color.skeleton, circle.node.props.look.background);
    try t.expectEqual(ui.Switch.on, circle.node.props.motion.shimmer);
    const line = try h.get(.{ .component = "skeleton", .nth = 1 });
    try t.expectApproxEqAbs(@as(f32, 400), line.box.w, 0.5);
    try t.expectEqual(@as(f32, stagger), line.node.props.raw.shimmer_delay.?);
    const lines = try h.all(.{ .component = "skeleton_text", .part = "line" });
    try t.expectEqual(@as(usize, 3), lines.len);
    try t.expectApproxEqAbs(lines[0].box.w * 0.6, lines[2].box.w, 1);
    // 包着按钮：和按钮一样大，点了没反应
    const wrap = try h.get(.{ .component = "skeleton", .nth = 2 });
    const btn = try h.get(.{ .component = "button", .text = "保存" });
    try t.expectApproxEqAbs(btn.box.w, wrap.box.w, 0.5);
    try t.expect(btn.node.flags.inert);
    try h.click(.{ .component = "button", .text = "保存" });
    try t.expectEqual(@as(u32, 0), d.clicks);
    // 加载完：没有骨架节点，按钮可点
    d.loading = false;
    try h.frame();
    try t.expectEqual(@as(usize, 2), h.count(.{ .component = "skeleton" }));
    try h.click(.{ .component = "button", .text = "保存" });
    try t.expectEqual(@as(u32, 1), d.clicks);
}
