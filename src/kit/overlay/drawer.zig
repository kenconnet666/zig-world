//! 抽屉：贴着视口一侧滑入的模态面板。内核同 Dialog（dialog.Modal：焦点、Esc、点遮罩、确认 / 取消、关上后焦点回到触发器），
//! 只换外观。对照 vue-tsx-pro overlay/Drawer。
//!
//!   var d = g.drawer("筛选", &app.filtering, .{ .confirm = true, .confirm_text = "查看结果" }) orelse return;
//!   defer d.end();
//!   ...正文...
//!   d.footer();  _ = g.button("重置", .{});   页脚里自己的按钮排在取消 / 确认前面
//!   if (d.confirmed) apply();
//!
//! side 是从哪一侧滑入：start、end（默认）、top、bottom。左右两侧占满视口高度、宽度按 size 档位（同 Dialog，xs 30rem 默认），
//! 上下两侧占满视口宽度、高度随内容。没有圆角，贴着视口的那条边不画描边；进场整块从那一侧滑进来（0.3 秒）。
//! 正文内容长时只滚正文。
//! 左右两侧靠正文的一边默认可以拖宽度（ResizeHandle：也能聚焦后用 ← / →，双击回到初始宽度），能一直拖到只剩 min_width
//!（默认 48）一窄条、让出后面的页面；内容保持最小 20rem，多出的部分被裁掉。拖过的宽度在 `d.width` 里（跨次打开记住）。
//!
//! 和 vue-tsx-pro 的不同：作用域写法（同 Dialog）；宽度不是双向绑定，由组件自己记住（初始值写 width）；不分从右到左排版。
//! 关闭后整块滑回去 120 ms（同 Dialog 的离场，在 dialog.openModal 里）。
//! ask_before_close 同 Dialog（关闭前问调用方）。
//! 未做（记下）：命令式的 useDrawer。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const dialog = @import("dialog.zig");
const button_mod = @import("../base/button.zig");
const resize_handle = @import("../layout/resize_handle.zig");

pub const Part = enum {
    root,
    header,
    title,
    close,
    description,
    body,
    footer,
    cancel,
    confirm,
    resize,
    pub const component = "drawer";
};

pub const Side = enum { start, end, top, bottom };
pub const Size = dialog.Size;
pub const Tone = dialog.Tone;
/// 宽度：按档位，或 custom（给了宽度、拖过，或上下两侧占满）
pub const Width = enum { xs, sm, md, lg, xl, custom };
pub const Look = struct { side: Side = .end, width: Width = .xs, resizable: bool = false };

pub const Own = struct {
    side: ?Side = null,
    /// 左右两侧的宽度档位（同 Dialog），默认 xs
    size: ?Size = null,
    /// 左右两侧的初始宽度（逻辑像素）：写了就不按 size；双击拖动手柄回到它
    width: ?f32 = null,
    /// 靠正文的一边可以拖动调整宽度（左右两侧），默认 true
    resizable: ?bool = null,
    /// 拖动时的最小宽度（逻辑像素），默认 48：只留一窄条，还能拖回来
    min_width: ?f32 = null,
    // 下面同 Dialog
    description: ?[]const u8 = null,
    closable: ?bool = null,
    dismissible: ?bool = null,
    confirm: ?bool = null,
    confirm_text: ?[]const u8 = null,
    cancel_text: ?[]const u8 = null,
    tone: ?Tone = null,
    pending: ?bool = null,
    /// 关闭前问调用方（同 Dialog）：这一帧的 `close_requested` 给出原因，同意就 `d.close()`
    ask_before_close: ?bool = null,
};

pub const docs = .{
    .side = "从哪一侧滑入：start、end（默认）、top、bottom",
    .size = "左右两侧的宽度档位：xs 30rem（默认）、sm 40rem、md 48rem、lg 64rem、xl 80rem；上下两侧的高度随内容",
    .width = "左右两侧的初始宽度（逻辑像素）：写了就不按 size",
    .resizable = "靠正文的一边可以拖动调整宽度（左右两侧），默认 true",
    .min_width = "拖动时的最小宽度，默认 48",
    .description = "标题下的说明",
    .closable = "标题行右侧的关闭按钮，默认 true",
    .dismissible = "点遮罩关闭，默认 true",
    .confirm = "页脚放“取消 / 确认”两个按钮；点确认这一帧 confirmed 为真，随后关闭",
    .confirm_text = "确认按钮的文字，默认“确定”",
    .cancel_text = "取消按钮的文字，默认“取消”",
    .tone = "确认按钮的色调，默认 accent",
    .pending = "确认要等接口：确认按钮加载中，这期间关不掉",
    .ask_before_close = "关闭前问调用方：Esc、点遮罩、关闭按钮、取消只在 close_requested 里给出原因，调用方同意就 close()（未保存的改动先确认）",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
pub const sub = .{ .close = button_mod, .cancel = button_mod, .confirm = button_mod, .resize = resize_handle };
pub const Props = ui.PropsOf(@This());

/// 贴着视口的一侧：定位、朝里的那条边画描边、从那一侧滑入
fn side(comptime pl: ui.Placement, comptime inner: ui.Sides, comptime enter: @FieldType(@FieldType(ui.Div, "motion"), "enter"), comptime inline_side: bool) ui.PartDivs(Part) {
    return .{ .root = .{
        .layout = .{ .placement = pl, .height = if (inline_side) .fill else .unset, .overflow = if (inline_side) .clip else .unset },
        .look = .{ .border = .{ .sides = inner } },
        .motion = .{ .enter = enter },
    } };
}

/// 能拖宽时内容保持的最小宽（同对面 min(20rem, 100vw - 3rem) 的 20rem）
const keep: ui.KitDiv = .{ .raw = .{ .min_width_px = 320 } };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = blk: {
        var b = dialog.recipe.base;
        b.root.layout.placement = .unset;
        b.root.look.radius = .{ .all = .none };
        b.root.motion = .{ .duration = .slow, .easing = .enter };
        // 正文长时只滚正文
        b.body.layout.overflow = .scroll_y;
        break :blk .{ .root = b.root, .header = b.header, .title = b.title, .close = b.close, .description = b.description, .body = b.body, .footer = b.footer };
    },
    .variants = .{
        .side = .{
            .start = side(.screen_top_start, .right, .from_start, true),
            .end = side(.screen_top_end, .left, .from_end, true),
            .top = side(.screen_top, .bottom, .from_top, false),
            .bottom = side(.screen_bottom, .top, .from_bottom, false),
        },
        .width = .{
            .xs = .{ .root = .{ .layout = .{ .max_width = .page_xs } } },
            .sm = .{ .root = .{ .layout = .{ .max_width = .page_sm } } },
            .md = .{ .root = .{ .layout = .{ .max_width = .page_md } } },
            .lg = .{ .root = .{ .layout = .{ .max_width = .page_lg } } },
            .xl = .{ .root = .{ .layout = .{ .max_width = .page_xl } } },
            .custom = .{},
        },
        .resizable = .{ .@"true" = .{ .header = keep, .description = keep, .body = keep, .footer = keep }, .@"false" = .{} },
    },
};

const Self = @This();

/// 跨帧：拖过的宽度（null 是没拖过，按 width 或档位）
const State = struct { width: ?f32 = null };

/// 打开着的抽屉：正文写在作用域里，`defer d.end()`
pub const Drawer = struct {
    modal: dialog.Modal(Self),
    /// 这一帧点了确认（随后关闭）
    confirmed: bool,
    /// ask_before_close 时这一帧用户要关闭（没关）：同意就 `close()`
    close_requested: ?dialog.CloseReason,
    /// 当前宽度（拖过或给了 width 时；按档位时是 null）
    width: ?f32,
    s: *State,
    look: Look,

    /// 开页脚（靠结束边排列）；确认 / 取消按钮在 end 里放在页脚最后
    pub fn footer(d: *Drawer) void {
        d.modal.footer();
    }

    /// 从里面关掉
    pub fn close(d: Drawer) void {
        d.modal.close();
    }

    pub fn end(d: Drawer) void {
        d.modal.finish();
        if (d.look.resizable) {
            const g = d.modal.g;
            const m = d.modal.m;
            const md = g.core.media;
            const view_w = md.viewport_px[0] / md.scale;
            _ = g.core.key(0x2E51);
            _ = resize_handle.resizeHandle(g, g.t(.drawer_resize), &d.s.width, d.modal.el.sub(.resize, .{
                .edge = if (d.look.side == .end) .start else .end,
                .min = m.min_width orelse 48,
                .max = if (std.math.isFinite(view_w)) @max(view_w - 48, m.min_width orelse 48) else null,
                .default_width = m.width,
            }));
        }
        d.modal.el.close();
    }
};

pub fn drawer(g: *Gui, title: []const u8, open: *bool, o: Props) ?Drawer {
    const m = g.resolve(@This(), o);
    const s = g.state(State, std.hash.Wyhash.hash(0xD2A3_E2, title) ^ @intFromPtr(open), .{ .width = m.width });
    const sd = m.side orelse .end;
    const inline_side = sd == .start or sd == .end;
    const look: Look = .{
        .side = sd,
        .width = if (!inline_side or s.width != null) .custom else switch (m.size orelse .xs) {
            inline else => |z| @field(Width, @tagName(z)),
        },
        .resizable = inline_side and (m.resizable orelse true),
    };
    var modal = dialog.openModal(Self, g, title, open, m, look, false) orelse return null;
    if (inline_side) if (s.width) |w| modal.el.patchRoot(&.{ .raw = .{ .width_px = w } });
    return .{ .modal = modal, .confirmed = modal.confirmed, .close_requested = modal.close_requested, .width = s.width, .s = s, .look = look };
}

// ───────────── 测试 ─────────────

test "抽屉：贴着结束边、占满高度、宽度按档位；模态、确认关闭、焦点回到触发器；拖动手柄改宽度；顶部的占满宽度" {
    const D = struct {
        open: bool = false,
        top: bool = false,
        applied: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            if (g.button("筛选", .{}).clicked) d.open = true;
            if (g.button("通知", .{}).clicked) d.top = true;
            if (g.drawer("筛选条件", &d.open, .{ .confirm = true, .confirm_text = "查看结果" })) |opened| {
                var dr = opened;
                defer dr.end();
                _ = g.text("正文", .{});
                dr.footer();
                _ = g.button("重置", .{ .variant = .ghost });
                if (dr.confirmed) d.applied += 1;
            }
            if (g.drawer("通知中心", &d.top, .{ .side = .top })) |dr| {
                defer dr.end();
                _ = g.text("没有新通知", .{});
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 1000, .height = 600 });
    const t = std.testing;
    try h.frame();
    try h.click(.{ .component = "button", .text = "筛选" });
    try h.frame();
    const root = try h.get(.{ .component = "drawer", .part = "root" });
    try t.expectEqual(ui.Role.dialog, root.node.props.a11y.role);
    try t.expectApproxEqAbs(@as(f32, 1000), root.box.x + root.box.w, 0.5);
    try t.expectApproxEqAbs(@as(f32, 0), root.box.y, 0.5);
    try t.expectApproxEqAbs(@as(f32, 600), root.box.h, 0.5);
    try t.expectApproxEqAbs(@as(f32, 30 * 16), root.box.w, 0.5);
    // 页脚：自己的“重置”在取消、确认前面
    const reset = try h.get(.{ .component = "button", .text = "重置" });
    const cancel = try h.get(.{ .component = "button", .text = "取消" });
    try t.expect(reset.box.x < cancel.box.x);
    // 拖手柄：在起始边，往左拖是变宽
    const hd = try h.get(.{ .component = "resize_handle" });
    try t.expectApproxEqAbs(root.box.x + 1, hd.box.x, 0.5); // 在 1px 描边里面
    h.pointer.x = hd.box.x + 2;
    h.pointer.y = 300;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x -= 100;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try t.expectApproxEqAbs(@as(f32, 580), (try h.get(.{ .component = "drawer", .part = "root" })).box.w, 0.5);
    try h.click(.{ .component = "button", .text = "查看结果" });
    try t.expectEqual(@as(u32, 1), d.applied);
    try t.expect(!d.open);
    try h.frame();
    try h.frame();
    try t.expectEqual((try h.get(.{ .component = "button", .text = "筛选" })).id(), h.input.focused);
    // 关掉的先滑出去（120 ms），之后没有了
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "drawer", .part = "root" }));
    try h.advance(0.2);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "drawer", .part = "root" }));
    // 顶部的：占满宽度、高度随内容、没有拖动手柄
    try h.click(.{ .component = "button", .text = "通知" });
    try h.frame();
    const top = try h.get(.{ .component = "drawer", .part = "root" });
    try t.expectApproxEqAbs(@as(f32, 1000), top.box.w, 0.5);
    try t.expectApproxEqAbs(@as(f32, 0), top.box.y, 0.5);
    try t.expect(top.box.h < 300);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "resize_handle" }));
}
