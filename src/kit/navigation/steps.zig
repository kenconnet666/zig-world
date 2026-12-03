//! 步骤条：多步流程里的位置（下单、注册、配置向导、任务的流转）。已完成的步骤显示对勾、出错的显示警示图标，
//! 已完成、未开始、出错另有读屏文字，不只靠颜色。对照 vue-tsx-pro navigation/Steps。
//!
//!   _ = g.steps("下单流程", &app.step, &.{ .{ .title = "购物车" }, .{ .title = "支付" }, .{ .title = "完成" } }, .{ .navigable = true });
//!
//! current 是当前步骤的序号（从 0 开始）；每一步的状态默认按它推出（之前已完成、当前、之后未开始），步骤的 status 可以改
//!（出错的一步）。navigable 时已完成、出错的步骤可以点回去（写回 current，返回 true），disabled 的步骤不能点。
//! 外观同对面：2em 的序号圆圈（字号 0.93em、半粗），已完成是 accent 实底加对勾、当前是 accent 描边、未开始是灰边、出错是危险色浅底；
//! 标题中等粗细、说明小一号次要色；横排时连接线在标题右侧延伸、对齐圆圈中线，竖排时从圆圈下面连到下一步；
//! 已完成之后的连接线是 accent。
//!
//! 和 vue-tsx-pro 的不同：没有 href（没有路由，点回去用 navigable）；当前步的 aria-current 还没有（读屏树还没有这个属性，
//! 当前步也补一句“（当前）”）；圆圈换色没有过渡。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const icon_mod = @import("../base/icon.zig");

pub const Part = enum {
    root,
    item,
    trigger,
    /// 竖排时圆圈和连接线所在的列
    rail,
    indicator,
    indicator_icon,
    number,
    text,
    title,
    description,
    connector,
    pub const component = "steps";
};

pub const Orientation = enum { horizontal, vertical };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const State = enum { complete, current, upcoming, @"error" };
pub const Look = struct { orientation: Orientation = .horizontal, size: Size = .inherit };

pub const Own = struct {
    orientation: ?Orientation = null,
    /// 字号档位：圆圈、文字随之缩放
    size: ?Size = null,
    /// 已完成、出错的步骤可以点回去：点了写回 current
    navigable: ?bool = null,
};

pub const docs = .{
    .orientation = "方向：horizontal 横排（默认），vertical 竖排（步骤多、说明长时）",
    .size = "字号档位：圆圈、文字随之缩放",
    .navigable = "已完成、出错的步骤可以点回去：点了写回 current",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .a11y = .{ .role = .group } },
        .item = .{ .layout = .{ .direction = .row, .align_items = .start, .gap = .sm, .min_width = .none } },
        // 可点回的步骤：整块是按钮，悬停同幽灵按钮
        .trigger = .{
            .layout = .{ .direction = .row, .align_items = .start, .gap = .sm },
            .look = .{ .radius = .{ .all = .sm } },
            .input = .{ .focusable = .on, .cursor = .pointer },
            .a11y = .{ .role = .button },
            .states = .{ .hover = .{ .background = .fill_hover } },
        },
        .indicator = .{
            .layout = .{ .direction = .row, .align_items = .center, .justify = .center, .shrink = .off },
            .look = .{ .radius = .{ .all = .full }, .border = .{ .width = .xxs } },
            .text = .{ .weight = .semibold },
            .a11y = .{ .hidden = .on },
            .raw = .{ .font_scale = 0.93, .width_em = 2, .height_em = 2 },
            // 走到下一步时圆圈的底色、边框、文字色过渡（同对面 md 标准缓动）
            .motion = .{ .transition = .colors, .duration = .normal, .easing = .standard },
        },
        .indicator_icon = icon_mod.box,
        .number = .{ .text = .{ .line_height = .none } },
        .text = .{ .layout = .{ .direction = .column, .gap = .xs, .min_width = .none }, .raw = .{ .padding_px = .{ 4.2, 0, 0, 0 } } },
        .title = .{ .text = .{ .weight = .medium } },
        .description = .{ .look = .{ .foreground = .text_muted }, .raw = .{ .font_scale = 0.93 } },
        .connector = .{ .look = .{ .background = .border }, .a11y = .{ .hidden = .on }, .motion = .{ .transition = .colors, .duration = .normal, .easing = .standard } },
    },
    .variants = .{
        .orientation = .{
            .horizontal = .{
                .root = .{ .layout = .{ .direction = .row, .gap = .sm } },
                .item = .{ .layout = .{ .grow = .on, .width = .none } },
                // 在标题右侧延伸，对齐圆圈的中线
                .connector = .{ .layout = .{ .grow = .on }, .raw = .{ .min_width_em = 1, .height_px = 1, .margin_px = .{ 0.93 * 14 - 0.5, 0, 0, 0 } } },
            },
            .vertical = .{
                .root = .{ .layout = .{ .direction = .column, .gap = .lg } },
                .rail = .{ .layout = .{ .direction = .column, .align_items = .center, .shrink = .off, .height = .fill } },
                // 从圆圈下面（隔 xs）一直连到下一步的圆圈（伸进两项之间的 lg，留 xs）
                .connector = .{ .layout = .{ .grow = .on, .margin = .{ .top = .xs } }, .raw = .{ .width_px = 1 } },
            },
        },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
    },
};

/// 一个步骤
pub const Step = struct {
    title: []const u8,
    /// 说明（标题下面的小字）
    description: ?[]const u8 = null,
    /// 代替序号的图标；已完成时仍显示对勾，出错时仍显示警示图标
    icon: ?*const ui.Vector = null,
    /// 状态；不写时按 current 推出
    status: ?State = null,
    /// 不可点回
    disabled: bool = false,
};

fn indicatorLook(s: State) ui.KitDiv {
    return switch (s) {
        .complete => .{ .look = .{ .border = .{ .color = .accent }, .background = .accent, .foreground = .accent_contrast } },
        .current => .{ .look = .{ .border = .{ .color = .accent }, .foreground = .accent_text } },
        .upcoming => .{ .look = .{ .border = .{ .color = .border }, .foreground = .text_muted } },
        .@"error" => .{ .look = .{ .border = .{ .color = .danger }, .background = .danger_soft, .foreground = .danger_text } },
    };
}

const Self = @This();

/// 返回这一帧有没有点回某一步（写回了 current）
pub fn steps(g: *Gui, label: []const u8, current: *usize, items: []const Step, o: Props) bool {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const vertical = look.orientation == .vertical;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    var changed = false;
    for (items, 0..) |item, i| {
        _ = g.core.key(@as(u64, i));
        const state: State = item.status orelse if (i < current.*) .complete else if (i == current.*) .current else .upcoming;
        const it = el.child(.item, item.title);
        defer it.close();
        const reachable = (state == .complete or state == .@"error") and !item.disabled and (m.navigable orelse false);
        const host = if (reachable) it.child(.trigger, item.title) else it;
        const last = i + 1 == items.len;
        const line: ui.KitDiv = if (state == .complete) .{ .look = .{ .background = .accent } } else .{};
        // 竖排：圆圈和连接线在同一列，连接线往下伸进两项之间的 lg（留 xs）
        const rail = if (vertical) host.child(.rail, "") else host;
        {
            const ind = rail.child(.indicator, "");
            defer ind.close();
            ind.patchRoot(&indicatorLook(state));
            switch (state) {
                .complete => ind.vectorLeaf(.indicator_icon, &kit.lucide.check, null),
                .@"error" => ind.vectorLeaf(.indicator_icon, &kit.lucide.circle_alert, null),
                else => if (item.icon) |v| ind.vectorLeaf(.indicator_icon, v, null) else ind.leaf(.number, g.core.fmt("{d}", .{i + 1})),
            }
        }
        if (vertical) {
            if (!last) {
                var d = line;
                d.raw.margin_px = .{ 3.5 * fontScale(look.size), 0, -10.5 * fontScale(look.size), 0 };
                rail.leafWith(.connector, "", &d);
            }
            rail.close();
        }
        {
            const tx = host.child(.text, "");
            defer tx.close();
            // 状态补一句读屏文字：不只靠颜色与图标
            const state_text = switch (state) {
                .complete => g.t(.step_complete),
                .current => g.t(.step_current),
                .upcoming => g.t(.step_upcoming),
                .@"error" => g.t(.step_error),
            };
            tx.leafWith(.title, item.title, &.{ .a11y = .{
                .label = if (state == .current) item.title else g.core.fmt("{s}{s}", .{ item.title, state_text }),
                .current = if (state == .current) .step else .unset,
            } });
            if (item.description) |d| tx.leaf(.description, d);
        }
        if (reachable) {
            if (host.response().clicked) {
                current.* = i;
                changed = true;
            }
            host.close();
        }
        if (!last and !vertical) it.leafWith(.connector, "", &line);
    }
    return changed;
}

fn fontScale(s: Size) f32 {
    return switch (s) {
        .inherit, .md => 1,
        .xs => 12.0 / 14.0,
        .sm => 13.0 / 14.0,
        .lg => 16.0 / 14.0,
        .xl => 18.0 / 14.0,
    };
}

test "步骤条：之前的已完成（对勾）、当前、之后未开始（序号）；navigable 时点已完成的写回 current；读屏带状态文字" {
    const D = struct {
        step: usize = 2,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.steps("下单流程", &d.step, &.{ .{ .title = "购物车" }, .{ .title = "地址" }, .{ .title = "支付" }, .{ .title = "完成" } }, .{ .navigable = true });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 800, .height = 200 });
    const t = std.testing;
    try h.frame();
    try t.expectEqual(@as(usize, 2), h.count(.{ .component = "steps", .part = "indicator_icon" }));
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "steps", .part = "number", .text = "3" }));
    // 圆圈换色过渡
    try t.expect((try h.all(.{ .component = "steps", .part = "indicator" }))[0].node.props.motion.transition == .colors);
    try t.expectEqualStrings("购物车（已完成）", (try h.get(.{ .component = "steps", .part = "title", .text = "购物车" })).node.props.a11y.label.?);
    try h.click(.{ .component = "steps", .part = "trigger", .text = "地址" });
    try t.expectEqual(@as(usize, 1), d.step);
    // 未开始的点不了
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "steps", .part = "trigger", .text = "完成" }));
}
