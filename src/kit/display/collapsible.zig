//! 展开收起的区域（WAI-ARIA 的 Disclosure 模式）：触发器先建（同 Popover），点它开关；内容区高度 0.2 秒过渡。
//! 对照 vue-tsx-pro display/disclosure/Collapsible、Collapse。Accordion 的每一项也建在 `collapse` 上。
//!
//!   const r = g.button("高级筛选", .{ .variant = .ghost, .icon_end = &kit.lucide.chevron_down });
//!   if (g.collapsible(r, &app.advanced, .{})) |c| {
//!       defer c.end();
//!       ...内容...
//!   }
//!   if (g.collapse(open, .{})) |c| { defer c.end(); ... }   只要展开收起的区域，开关自己管
//!
//! 收起且动画走完时返回 null：里面的界面代码整段不执行。展开 / 收起的过程中内容照常建，外层按进度限高、裁掉超出的
//!（同对面 grid-template-rows 0fr → 1fr，标准缓动）；展开完不再限高、不裁剪（里面的焦点环、弹层不被切）。
//! 收起过程中内容不能聚焦、点不到（inert）。触发器标上展开状态（读屏的 expanded、配方的 open 样式）。
//! `collapse` 的状态按调用位置记（收起时没有节点）：同一处有几个时先 `g.core.key(...)`；`collapsible` 按触发器自己区分。
//!
//! 和 vue-tsx-pro 的不同：触发器先建、按它的返回值开关（立即模式），不是渲染函数；没有页内搜索命中时自动展开（beforematch）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const placement = @import("../overlay/placement.zig");

pub const Part = enum {
    /// 限高、裁剪的外层
    root,
    /// 内容（自然高度）
    content,
    pub const component = "collapse";
};

pub const Look = struct {};

pub const Own = struct {
    /// 读屏名称：写了内容区是 role region（Accordion 的每一项用标题）
    label: ?[]const u8 = null,
};

pub const docs = .{ .label = "读屏名称：写了内容区是 role region" };

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .min_height = .none } },
        .content = .{ .layout = .{ .direction = .column, .shrink = .off } },
    },
};

/// 展开收起的时长（秒，vue-tsx-pro durations.md）
const duration = 0.2;

/// 跨帧：动画的起点（进度 0 收起 ～ 1 展开）、开始的时刻、目标；内容上一帧的自然高度（逻辑像素）
const State = struct { from: f32, start: f64 = -1, open: bool, natural: f32 = 0, inner: u64 = 0 };

fn progressOf(s: *const State, now: f64) f32 {
    const k: f32 = @floatCast(std.math.clamp((now - s.start) / duration, 0, 1));
    const target: f32 = if (s.open) 1 else 0;
    return s.from + (target - s.from) * ui.ease(.standard, k);
}

const Self = @This();

/// 展开着（或正在展开 / 收起）的区域：`defer c.end()`
pub const Collapse = struct {
    el: ui.El(Self),
    inner: ui.El(Self),

    pub fn end(c: Collapse) void {
        c.inner.close();
        c.el.close();
    }
};

/// open 是要不要展开；收起且动画走完时返回 null
pub fn collapse(g: *Gui, open: bool, o: Props) ?Collapse {
    return collapseSalted(g, open, o, 0xC011_A95E);
}

fn collapseSalted(g: *Gui, open: bool, o: Props, salt: u64) ?Collapse {
    const m = g.resolve(@This(), o);
    const core = &g.core;
    const now = g.input().time;
    const s = g.state(State, core.scopeId(salt), .{ .from = if (open) 1 else 0, .open = open });
    if (open != s.open) s.* = .{ .from = progressOf(s, now), .start = now, .open = open, .natural = s.natural, .inner = s.inner };
    // 内容上一帧的自然高度（限高用）
    if (s.inner != 0) if (core.lastRect(s.inner)) |r| {
        s.natural = r[3] / core.media.scale;
    };
    const p = progressOf(s, now);
    const done = p == @as(f32, if (s.open) 1 else 0);
    if (!s.open and done) {
        // 没建节点：调用方给的 key 不能漏到后面的节点上
        core.next_key = null;
        return null;
    }
    if (!done) core.wakeAt(now + 1.0 / 60.0);
    const el = g.open(@This(), m.label orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    if (m.label) |l| el.patchRoot(&.{ .a11y = .{ .role = .region, .label = l } });
    if (!done) {
        // 过程中：按内容上一帧的自然高度限高、裁掉超出的；收起中的内容不能聚焦、点不到
        el.patchRoot(&.{
            .layout = .{ .overflow = .clip },
            .raw = .{ .height_px = s.natural * p },
            .input = .{ .inert = if (s.open) .unset else .on },
        });
    }
    const inner = el.child(.content, "");
    s.inner = inner.id();
    return .{ .el = el, .inner = inner };
}

/// 触发器 + 展开收起的区域：点触发器开关，触发器标上展开状态；写在触发器后面
pub fn collapsible(g: *Gui, trigger: ui.Response, open: *bool, o: Props) ?Collapse {
    if (trigger.clicked) open.* = !open.*;
    placement.markTrigger(g, trigger.id, open.*);
    // 状态按触发器区分（同一处的几个展开区不串）
    return collapseSalted(g, open.*, o, trigger.id);
}

// ───────────── 测试 ─────────────

test "展开收起：点触发器展开、高度从 0 过渡到内容高度、触发器 expanded；收起过程中还在、走完后不建" {
    const D = struct {
        open: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            const r = g.button("高级选项", .{});
            if (g.collapsible(r, &d.open, .{})) |c| {
                defer c.end();
                g.flex(.{ .raw = .{ .height_px = 100, .width_px = 50 } }).end();
            }
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 400 });
    const t = std.testing;
    try h.frame();
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "collapse" }));
    try h.click(.{ .component = "button", .text = "高级选项" });
    try t.expect(d.open);
    try t.expectEqual(ui.Tri.yes, (try h.get(.{ .component = "button", .text = "高级选项" })).node.props.a11y.expanded);
    try h.advance(0.1);
    const mid = (try h.get(.{ .component = "collapse", .part = "root" })).box.h;
    try t.expect(mid > 5 and mid < 100);
    try h.advance(0.2);
    try t.expectApproxEqAbs(@as(f32, 100), (try h.get(.{ .component = "collapse", .part = "root" })).box.h, 0.5);
    try h.click(.{ .component = "button", .text = "高级选项" });
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "collapse", .part = "root" }));
    try h.advance(0.3);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "collapse", .part = "root" }));
}
