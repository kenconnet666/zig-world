//! 加载遮罩：盖住一块区域、中间转一个加载指示，内容留在下面（保存、刷新一块已有内容时用；内容还没来时用 Skeleton）。
//! 对照 vue-tsx-pro feedback/LoadingOverlay。
//!
//!   const ov = g.loadingOverlay(saving, .{ .label = "正在保存" });
//!   defer ov.end();
//!   ……被盖住的内容
//!
//! 很快完成的不出现、出现了至少显示一会儿（delayed_loading）；淡入淡出。加载中整块挂 a11y.busy；遮罩（还没出现时是一层透明的）
//! 挡住指针，键盘照常——要禁止编辑就把里面的控件设成不可用（同对面）。遮罩是表面色 70%，
//! 指示是 xl 的 accent 色 Spinner（读屏念 label，默认“加载中”）。
//!
//! blur 时遮罩下的内容模糊 2px（同对面 backdrop-filter: blur(blurs.xs)，内核的 raw.backdrop_blur_px）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const spinner = @import("../base/spinner.zig");
const delayed_loading = @import("../motion/delayed_loading.zig");

pub const Part = enum {
    root,
    overlay,
    spinner,
    pub const component = "loading_overlay";
};

pub const Look = struct {};

pub const Own = struct {
    /// 读屏念的说明，默认是语言包的“加载中”
    label: ?[]const u8 = null,
    /// 遮罩下的内容模糊
    blur: ?bool = null,
};

pub const docs = .{ .label = "读屏念的说明，默认“加载中”", .blur = "遮罩下的内容模糊（2px，还能看出下面是什么），默认 false" };

pub const managed = .{ .root = .{ .a11y = .{.busy} } };
/// 加载指示是 Spinner
pub const sub = .{ .spinner = spinner };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column } },
        .overlay = .{
            .layout = .{ .position = .absolute, .inset = .{ .all = .none }, .direction = .row, .align_items = .center, .justify = .center },
            .look = .{ .background = .surface_veil },
            .motion = .{ .enter = .fade, .duration = .normal, .easing = .enter },
        },
    },
};

/// 淡出的时长（秒）
const fade_out = 0.2;

const State = struct { shown: bool = false, hidden_at: ?f64 = null };

/// 开着的遮罩范围：`defer ov.end()`，中间建被盖住的内容
pub const LoadingOverlay = struct {
    g: *Gui,
    el: ui.El(Self),
    loading: bool,
    label: []const u8,
    blur: bool,

    pub fn end(ov: LoadingOverlay) void {
        const g = ov.g;
        const now = g.input().time;
        const s = g.state(State, ov.el.id() ^ 0x0E_1A, .{});
        const shown = delayed_loading.shown(g, ov.el.id(), ov.loading);
        if (s.shown and !shown) s.hidden_at = now;
        if (shown) s.hidden_at = null;
        s.shown = shown;
        // 淡出中：还画着，不透明度按时间降到 0（不挡指针）
        const leaving: ?f32 = if (s.hidden_at) |t| blk: {
            const k: f32 = @floatCast((now - t) / fade_out);
            if (k >= 1) {
                s.hidden_at = null;
                break :blk null;
            }
            g.core.wakeAt(now + 1.0 / 60.0);
            break :blk 1 - k;
        } else null;
        if (shown or leaving != null) {
            const o = ov.el.child(.overlay, "");
            defer o.close();
            if (ov.blur) o.patchRoot(&.{ .raw = .{ .backdrop_blur_px = 2 } });
            if (leaving) |a| o.patchRoot(&.{ .raw = .{ .opacity = a }, .input = .{ .passthrough = .on } });
            const p = ov.el.sub(.spinner, .{ .size = .xl, .label = ov.label, .look = .{ .foreground = .accent } });
            spinner.spinner(g, p);
        } else if (ov.loading) {
            // 还没出现：一层透明的挡住指针
            ov.el.leafWith(.overlay, "", &.{ .look = .{ .background = .transparent }, .motion = .{ .enter = .none } });
        }
        ov.el.close();
    }
};

const Self = @This();

pub fn loadingOverlay(g: *Gui, loading: bool, o: Props) LoadingOverlay {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .busy = if (loading) .on else .unset } });
    return .{ .g = g, .el = el, .loading = loading, .label = m.label orelse g.t(.loading), .blur = m.blur orelse false };
}

test "加载遮罩：很快完成的不出现（先是透明的挡层），过了延迟出现、盖满内容、读屏念 label；结束后至少显示一会儿再淡出" {
    const D = struct {
        loading: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const ov = g.loadingOverlay(d.loading, .{ .label = "正在保存" });
            defer ov.end();
            _ = g.button("保存", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400 });
    const t = std.testing;
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "loading_overlay", .part = "overlay" }));
    d.loading = true;
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "spinner" }));
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "loading_overlay", .part = "overlay" }));
    try t.expectEqual(ui.Switch.on, (try h.get(.{ .component = "loading_overlay" })).node.props.a11y.busy);
    try h.advance(0.25);
    const root = try h.get(.{ .component = "loading_overlay" });
    const over = try h.get(.{ .component = "loading_overlay", .part = "overlay" });
    try t.expectApproxEqAbs(root.box.w, over.box.w, 0.5);
    try t.expectApproxEqAbs(root.box.h, over.box.h, 0.5);
    try t.expectEqualStrings("正在保存", (try h.get(.{ .component = "spinner" })).node.props.a11y.label.?);
    d.loading = false;
    try h.advance(0.1);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "spinner", .part = "root" }));
    try h.advance(0.5);
    try h.advance(0.3);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "spinner" }));
}
