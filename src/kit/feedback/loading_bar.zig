//! 加载条：窗口（或一块区域）顶上的一条细线，换页、整页刷新时表示“在加载”。控制器加显示（同 Toaster）：
//! 对照 vue-tsx-pro feedback/LoadingBar。
//!
//!   var bar: kit.LoadingBar = .{};                 应用里一个（帧外的代码也能调）
//!   bar.start();  bar.finish();  bar.@"error"();
//!   g.loadingBar(&bar, .{});                       放在根节点里：贴着所在区域的顶边、盖在内容上
//!
//! 不知道真实进度，所以先快后慢地涨（每 0.3 秒涨 (90 - p) × 0.12 + 0.5），停在 90% 前等完成；
//! delay（默认 0.2 秒）之内就完成的不显示；finish 走满后淡出，error 变成危险色走满后淡出。
//! 它只是视觉提示：读屏读到的应该是内容区域的 a11y.busy。条高 3px、accent 色，宽度变化有 0.2 秒的过渡。
//!
//! 条上 8px 的 accent 光晕（内核 raw.glow_px），失败时没有。
//!
//! 和 vue-tsx-pro 的不同：控制器的方法不带时间，只记下命令，由显示的那一帧按帧时间推进（没有定时器）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    bar,
    pub const component = "loading_bar";
};

pub const Look = struct { failed: bool = false };
pub const Own = struct {};
pub const docs = .{};
pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .value_text, .busy, .hidden } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .position = .absolute, .inset = .{ .top = .none, .x = .none } }, .input = .{ .passthrough = .on }, .a11y = .{ .role = .progressbar }, .raw = .{ .height_px = 3 } },
        // 8px 的品牌色光晕（同对面 box-shadow: 0 0 8px accent）
        .bar = .{ .layout = .{ .height = .fill }, .look = .{ .background = .accent }, .raw = .{ .glow_px = 8 } },
    },
    // 失败：危险色、没有光晕（同对面）
    .variants = .{ .failed = .{ .true = .{ .bar = .{ .look = .{ .background = .danger }, .raw = .{ .glow_px = 0 } } }, .false = .{} } },
};

/// 加载条的控制器：方法只记下命令，`g.loadingBar` 按帧时间推进
pub const LoadingBar = struct {
    /// 开始后多久才显示（秒）：很快完成的不显示
    delay: f32 = 0.2,
    /// 进度（0～100）
    progress: f32 = 0,
    /// 显示着（开始一会儿之后、结束淡出之前）
    visible: bool = false,
    /// 出错了：危险色
    failed: bool = false,
    phase: Phase = .idle,
    /// 当前阶段开始的时刻（命令刚记下、还没推进时是 null）
    since: ?f64 = null,
    /// 上次涨的时刻
    trickled: f64 = 0,
    /// 画出来的进度和不透明度（朝目标过渡）
    shown: f32 = 0,
    opacity: f32 = 0,
    last_time: ?f64 = null,

    pub const Phase = enum { idle, waiting, running, ending, hiding };

    /// 开始（已经在走时重新计时）
    pub fn start(b: *LoadingBar) void {
        b.failed = false;
        if (!(b.visible and b.progress < 100)) b.progress = 0;
        b.phase = if (b.visible) .running else .waiting;
        b.since = null;
    }

    /// 完成：走满后淡出
    pub fn finish(b: *LoadingBar) void {
        b.end(false);
    }

    /// 出错：变成危险色、走满后淡出
    pub fn @"error"(b: *LoadingBar) void {
        b.end(true);
    }

    fn end(b: *LoadingBar, failed: bool) void {
        if (!b.visible) {
            b.phase = .idle;
            b.progress = 0;
            return;
        }
        b.failed = failed;
        b.progress = 100;
        b.phase = .ending;
        b.since = null;
    }

    /// 按帧时间推进；返回下次要醒的时刻（没事是 null）
    pub fn tick(b: *LoadingBar, now: f64) ?f64 {
        const dt: f32 = if (b.last_time) |l| @floatCast(@max(now - l, 0)) else 0;
        b.last_time = now;
        const since = b.since orelse blk: {
            b.since = now;
            break :blk now;
        };
        var wake: ?f64 = null;
        switch (b.phase) {
            .idle => {},
            .waiting => if (now - since >= b.delay) {
                b.visible = true;
                b.progress = @max(b.progress, 8);
                b.phase = .running;
                b.since = now;
                b.trickled = now;
            } else {
                wake = since + b.delay;
            },
            .running => {
                // 离 90% 越近涨得越慢
                while (now - b.trickled >= trickle_every) {
                    b.trickled += trickle_every;
                    b.progress = @min(b.progress + (90 - b.progress) * 0.12 + 0.5, 90);
                }
                wake = b.trickled + trickle_every;
            },
            .ending => if (now - since >= hold) {
                b.visible = false;
                b.phase = .hiding;
                b.since = now;
            } else {
                wake = since + hold;
            },
            .hiding => if (now - since >= hold) {
                b.progress = 0;
                b.phase = .idle;
            } else {
                wake = since + hold;
            },
        }
        // 画出来的进度、不透明度朝目标走（同对面 0.2 秒的过渡；归零不过渡，是隐藏之后的重置）
        const k = 1 - @exp(-dt / 0.07);
        b.shown = if (b.progress < b.shown) b.progress else b.shown + (b.progress - b.shown) * k;
        const target_opacity: f32 = if (b.visible) 1 else 0;
        b.opacity += std.math.clamp(target_opacity - b.opacity, -dt / transition, dt / transition);
        if (@abs(b.shown - b.progress) > 0.05 or b.opacity != target_opacity) wake = now + 1.0 / 60.0;
        return wake;
    }
};

/// 多久涨一次、走满后停多久再淡出、淡出多久后归零（秒）
const trickle_every = 0.3;
const hold = 0.3;
const transition = 0.2;

pub fn loadingBar(g: *Gui, b: *LoadingBar, o: Props) void {
    if (b.tick(g.input().time)) |at| g.core.wakeAt(at);
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .failed = b.failed }));
    defer el.close();
    el.patchRoot(&.{
        .a11y = .{ .label = g.t(.loading), .value_text = g.core.fmt("{d}%", .{@round(b.progress)}), .busy = if (b.visible and b.progress < 100) .on else .unset, .hidden = if (b.visible) .unset else .on },
        .raw = .{ .opacity = b.opacity },
    });
    if (b.visible) ui.a11y.setRange(&g.core, el.id(), .{ .value = @round(b.progress), .min = 0, .max = 100, .readonly = true });
    el.leafWith(.bar, "", &.{ .raw = .{ .width_pct = b.shown } });
}

test "加载条：延迟内完成的不显示；显示后先快后慢地涨、停在 90% 前；finish 走满后淡出归零；error 是危险色" {
    const t = std.testing;
    var b: LoadingBar = .{};
    b.start();
    _ = b.tick(0);
    _ = b.tick(0.1);
    b.finish();
    _ = b.tick(0.15);
    try t.expect(!b.visible);
    try t.expectEqual(LoadingBar.Phase.idle, b.phase);

    b.start();
    _ = b.tick(1);
    _ = b.tick(1.25);
    try t.expect(b.visible);
    try t.expectEqual(@as(f32, 8), b.progress);
    _ = b.tick(1.6);
    const p1 = b.progress;
    try t.expect(p1 > 8);
    _ = b.tick(30);
    try t.expectEqual(@as(f32, 90), b.progress);
    b.@"error"();
    _ = b.tick(30.1);
    try t.expect(b.failed);
    try t.expectEqual(@as(f32, 100), b.progress);
    _ = b.tick(30.5);
    try t.expect(!b.visible);
    _ = b.tick(30.9);
    try t.expectEqual(@as(f32, 0), b.progress);
    try t.expectEqual(LoadingBar.Phase.idle, b.phase);
}

test "加载条：条上 8px 的品牌色光晕，失败时没有" {
    const D = struct {
        b: LoadingBar = .{},
        fn build(g: *Gui, d: *@This()) void {
            g.loadingBar(&d.b, .{});
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 100 });
    d.b.start();
    try h.frame();
    try h.advance(0.3);
    try t.expectEqual(@as(f32, 8), (try h.get(.{ .component = "loading_bar", .part = "bar" })).node.props.raw.glow_px.?);
    d.b.@"error"();
    try h.advance(0.05);
    try h.frame();
    try t.expect(d.b.failed);
    try t.expectEqual(@as(f32, 0), (try h.get(.{ .component = "loading_bar", .part = "bar" })).node.props.raw.glow_px.?);
}
